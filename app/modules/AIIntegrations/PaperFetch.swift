import Foundation
import CryptoKit
import PDFKit
import AIAccounts
import AIWorkspace

// Finding and fetching a paper's free PDF (Mendeley tools 6/7; 7/7 joins it to the save). The app fetches, never the AI,
// and only the user's link or DOI and what the open-access indexes name for that DOI: arXiv, Europe PMC, Crossref's PDF
// links, the landing page's citation_pdf_url and OpenAlex's best_oa_location (one work by DOI needs no key or email:
// help.openalex.org/api/authentication, read 2026-11-29). Unpaywall is not used: it wants the user's email on every request.
// A paywall, a login, a bot check or a page instead of a PDF ends as "no free PDF": nothing is worked around (an honest
// User-Agent, no cookies, no credentials, no browser). Every hop must be https and its host must resolve to public
// addresses only. Each redirect (at most 5) is resolved and pinned before the request, with TLS still verified for its hostname.

/// What a landing page's citation meta tags say.
public struct LandingMeta: Equatable {
    public var doi: String?
    public var title: String?
    public var authors: [String] = []
    public var year: Int?
    public var pdfURL: URL?
    public init(doi: String? = nil, title: String? = nil, authors: [String] = [], year: Int? = nil, pdfURL: URL? = nil) {
        self.doi = doi; self.title = title; self.authors = authors; self.year = year; self.pdfURL = pdfURL
    }
}

/// Why no free PDF came: each ends the try, nothing is retried around it.
public enum FetchFailure: Error, Equatable {
    case notHTTPS, blockedAddress, tooLarge, timeout, notPDF, httpStatus(Int)
    /// 403/429, a bot check (Cloudflare and the like) or a login page.
    case blockedByPublisher
    case tooManyRedirects
    /// The name did not resolve or the connection failed.
    case network(String)
    /// The PDF came but could not be kept in the chat folder.
    case saveFailed(String)
}

public enum PaperFetch {
    /// One answer as the network gave it, no redirect followed.
    struct Hop { var status = 0, headers: [String: String] = [:] }
    /// Host → its addresses (numeric strings).
    typealias Resolver = (String) -> [String]
    /// Sends one request without following redirects; `chunk` gets each piece of the body with the answer's head and
    /// returns false to stop reading. Throws `URLError` when the connection fails or times out.
    typealias Transport = (_ request: URLRequest, _ addresses: [String], _ timeout: TimeInterval, _ chunk: @escaping (Hop, Data) -> Bool) throws -> Hop
    static var resolver: Resolver = systemResolve
    static var transport: Transport = pinnedSend
    static let maxRedirects = 5, maxPDF = 100 << 20, maxPage = 2 << 20
    static var totalTime: TimeInterval = 60   // a var for the test only
    static var userAgent: String {
        "AI-Illuminati/" + ((Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "1")
    }

    /// The chat's own folder among a tool call's roots (chats/<room>.work/files), never a linked or shared one. The app
    /// passes the tool call's room and roots (this module holds no tool provider).
    public static func chatFolder(room: UUID, roots: [WorkspaceRoot]) -> URL? {
        let own = URL(fileURLWithPath: AccountStore.supportDir).appendingPathComponent("chats/\(room.uuidString).work/files").standardizedFileURL.path
        return roots.first { $0.directory && $0.writable == true && URL(fileURLWithPath: $0.path).standardizedFileURL.path == own }
            .map { URL(fileURLWithPath: $0.path, isDirectory: true) }
    }

    // MARK: Landing page

    /// Reads at most 2 MB of the page and only its meta tags (no script runs). A link that is itself a PDF gives it as `pdfURL`.
    public static func meta(_ url: URL) -> Result<LandingMeta, FetchFailure> { meta(url, accepting: { _ in true }) }

    static func meta(_ url: URL, accepting: (URL) -> Bool) -> Result<LandingMeta, FetchFailure> {
        var page = Data()
        let answer = fetch(url, accept: "text/html,application/xhtml+xml;q=0.9,*/*;q=0.5") { data in
            page.append(data.prefix(maxPage - page.count)); return page.count < maxPage
        }
        switch answer {
        case .failure(let failure): return .failure(failure)
        case .success(let got):
            guard accepting(got.url) else { return .failure(.blockedAddress) }
            if hasPDFHeader(page) { return .success(LandingMeta(pdfURL: url)) }
            let text = String(decoding: page, as: UTF8.self), found = parse(text, base: got.url)
            if found == LandingMeta(), isBotCheck(text) { return .failure(.blockedByPublisher) }
            return .success(found)
        }
    }

    static func parse(_ html: String, base: URL) -> LandingMeta {
        // Meta tags only from the markup: a script's or comment's text is no tag.
        let markup = replace(#"<script\b[\s\S]*?</script\s*>|<!--[\s\S]*?-->"#, in: html, with: " ")
        var base = base, tags: [(name: String, content: String)] = []
        for tag in matches(#"<(meta|base)\b(?:[^>"']|"[^"]*"|'[^']*')*>"#, in: markup) {   // a quoted > is no tag end
            let attributes = self.attributes(tag)
            if tag.lowercased().hasPrefix("<base") {
                if let href = attributes["href"], let url = URL(string: href, relativeTo: base)?.absoluteURL { base = url }
                continue
            }
            guard let name = (attributes["name"] ?? attributes["property"])?.lowercased(), let content = attributes["content"] else { continue }
            let value = content.trimmingCharacters(in: .whitespacesAndNewlines)
            if !value.isEmpty { tags.append((name, value)) }
        }
        func first(_ names: String...) -> String? { names.lazy.compactMap { name in tags.first { $0.name == name }?.content }.first }
        var meta = LandingMeta()
        meta.doi = ["citation_doi", "prism.doi", "bepress_citation_doi", "dc.identifier", "citation_identifier"].lazy
            .flatMap { name in tags.filter { $0.name == name }.map(\.content) }.compactMap(doi).first
        meta.title = first("citation_title", "dc.title", "og:title")
        meta.authors = tags.filter { $0.name == "citation_author" }.map(\.content)
        if meta.authors.isEmpty { meta.authors = tags.filter { $0.name == "dc.creator" }.map(\.content) }
        meta.year = first("citation_publication_date", "citation_date", "citation_online_date", "citation_year", "dc.date")
            .flatMap { matches(#"(?<!\d)(1[5-9]|20)\d\d(?!\d)"#, in: $0).first }.flatMap { Int($0) }
        meta.pdfURL = first("citation_pdf_url").flatMap { URL(string: $0.replacingOccurrences(of: " ", with: "%20"), relativeTo: base)?.absoluteURL }
        return meta
    }

    /// name="value", name='value' or name=value, the value's HTML entities decoded.
    static func attributes(_ tag: String) -> [String: String] {
        var found: [String: String] = [:]
        let pattern = try! NSRegularExpression(pattern: #"([A-Za-z_:][-A-Za-z0-9_:.]*)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'>]+))"#)
        let text = tag as NSString
        for match in pattern.matches(in: tag, range: NSRange(location: 0, length: text.length)) {
            let name = text.substring(with: match.range(at: 1)).lowercased()
            let value = (2...4).lazy.map { match.range(at: $0) }.first { $0.location != NSNotFound }.map(text.substring(with:)) ?? ""
            if found[name] == nil { found[name] = entities(value) }
        }
        return found
    }

    static func entities(_ text: String) -> String {
        guard text.contains("&") else { return text }
        let named = ["amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": "\u{a0}"]
        let pattern = try! NSRegularExpression(pattern: #"&(#[0-9]{1,7}|#[xX][0-9a-fA-F]{1,6}|[A-Za-z]+);"#)
        let source = text as NSString
        var out = "", last = 0
        for match in pattern.matches(in: text, range: NSRange(location: 0, length: source.length)) {
            out += source.substring(with: NSRange(location: last, length: match.range.location - last))
            let body = source.substring(with: match.range(at: 1))
            let code = body.hasPrefix("#x") || body.hasPrefix("#X") ? UInt32(body.dropFirst(2), radix: 16) : body.hasPrefix("#") ? UInt32(body.dropFirst()) : nil
            out += code.flatMap { Unicode.Scalar($0) }.map { String(Character($0)) } ?? named[body.lowercased()] ?? source.substring(with: match.range)
            last = match.range.location + match.range.length
        }
        return out + source.substring(from: last)
    }

    /// A DOI from "10.…/…", "doi:10.…" or a doi.org address; anything else is none.
    static func doi(_ text: String) -> String? {
        var value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["https://doi.org/", "http://doi.org/", "https://dx.doi.org/", "http://dx.doi.org/", "doi:", "doi: "] where value.lowercased().hasPrefix(prefix) {
            value = String(value.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
        }
        return value.hasPrefix("10.") && value.contains("/") && !value.contains(where: \.isWhitespace) ? (value.removingPercentEncoding ?? value) : nil
    }

    /// Cloudflare's and other bot checks, and login walls, as the page says them.
    static func isBotCheck(_ text: String) -> Bool {
        let lower = text.prefix(maxPage).lowercased()
        return ["captcha", "cf-chl", "challenge-platform", "just a moment...", "attention required", "verify you are human",
                "are you a robot", "access denied", "datadome", "perimeterx", "please log in", "sign in to continue"].contains { lower.contains($0) }
    }

    // MARK: Candidates

    /// Free PDF addresses for a paper, best first: arXiv, Europe PMC, Crossref, the landing page, OpenAlex, then
    /// Crossref's text-mining links. For a published DOI, arXiv addresses move to the end as preprint fallbacks.
    /// The indexes get only the identifier, and only HTTPS addresses come back.
    public static func candidates(doi: String? = nil, arxiv: String? = nil, pmcid: String? = nil, landing: URL? = nil) -> [URL] {
        candidates(doi: doi, arxiv: arxiv, pmcid: pmcid, landing: landing, page: nil)
    }

    /// `known`: the landing page's tags read already (the reference check read them for the DOI), so the page is not asked twice.
    static func candidates(doi: String?, arxiv: String?, pmcid: String?, landing: URL?, page known: LandingMeta?) -> [URL] {
        // A DOI alone still has its landing page (doi.org sends to the publisher's), for its citation_pdf_url.
        let given = doi.flatMap(self.doi)
        let page = known ?? (landing ?? given.flatMap(doiPath).flatMap { URL(string: "https://doi.org/" + $0) }).flatMap { try? meta($0).get() }
        let doi = given ?? page?.doi
        var found: [URL] = [], mining: [URL] = []
        func add(_ text: String?) { if let url = text.flatMap(secure), !found.contains(url) { found.append(url) } }
        if let id = arxiv.flatMap(arxivID) ?? doi.flatMap(arxivID) { add("https://arxiv.org/pdf/" + id) }
        if let pmc = pmcid.flatMap(pmcID) { add("https://europepmc.org/articles/\(pmc)?pdf=render") }
        if let doi {
            let europe = europePMC(doi)
            if let pmc = europe.pmcid { add("https://europepmc.org/articles/\(pmc)?pdf=render") }
            europe.pdfs.forEach(add)
            let crossref = crossrefLinks(doi)
            crossref.open.forEach(add); mining = crossref.mining.compactMap(secure)
        }
        add(page?.pdfURL?.absoluteString)
        if let doi { add(openAlex(doi)) }
        for url in mining where !found.contains(url) { found.append(url) }
        guard let given, arxivID(given) == nil else { return found }
        return found.filter { !isArxiv($0) } + found.filter(isArxiv)
    }

    static func isArxiv(_ url: URL) -> Bool {
        ["arxiv.org", "export.arxiv.org", "www.arxiv.org"].contains(url.host?.lowercased() ?? "")
    }

    /// An index's http address asked over https instead (the same address, never a downgrade).
    static func secure(_ text: String) -> URL? {
        guard var parts = URLComponents(string: text.trimmingCharacters(in: .whitespacesAndNewlines)), parts.host?.isEmpty == false else { return nil }
        if parts.scheme?.lowercased() == "http" { parts.scheme = "https"; if parts.port == 80 { parts.port = nil } }
        return parts.scheme?.lowercased() == "https" ? parts.url : nil
    }

    /// "2401.12345v2", "arXiv:…", an arXiv link, an old id ("hep-th/9901001") or arXiv's DataCite DOI; another DOI is none.
    static func arxivID(_ text: String) -> String? {
        var value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.lowercased().hasPrefix("10.48550/arxiv.") { value = String(value.dropFirst("10.48550/arxiv.".count)) }
        else if doi(value) != nil { return nil }
        return matches(#"(?<![\d.])\d{4}\.\d{4,5}(v\d+)?(?!\d)|[a-z-]+(\.[a-z]{2})?/\d{7}(v\d+)?"#, in: value).first
    }

    /// "PMC123456", a link holding it, or the bare number.
    static func pmcID(_ text: String) -> String? {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let digits = matches(#"pmc\d{4,9}"#, in: value).first.map { String($0.dropFirst(3)) } ?? value
        return (4...9).contains(digits.count) && digits.allSatisfy(\.isASCII) && digits.allSatisfy(\.isNumber) ? "PMC" + digits : nil
    }

    static func europePMC(_ doi: String) -> (pmcid: String?, pdfs: [String]) {
        var parts = URLComponents(string: "https://www.ebi.ac.uk/europepmc/webservices/rest/search")!
        parts.queryItems = [.init(name: "query", value: "DOI:\"\(doi)\""), .init(name: "resultType", value: "core"),
                            .init(name: "format", value: "json"), .init(name: "pageSize", value: "1")]
        guard let url = parts.url, let root = json(url) as? [String: Any],
              let hit = ((root["resultList"] as? [String: Any])?["result"] as? [[String: Any]])?.first,
              (hit["doi"] as? String)?.lowercased() == doi.lowercased() else { return (nil, []) }
        // Only a paper Europe PMC holds the text of renders as a PDF there.
        let held = hit["inEPMC"] as? String == "Y" || hit["isOpenAccess"] as? String == "Y"
        let pdfs = (((hit["fullTextUrlList"] as? [String: Any])?["fullTextUrl"] as? [[String: Any]]) ?? []).filter {
            ($0["documentStyle"] as? String)?.lowercased() == "pdf" && ["OA", "F"].contains($0["availabilityCode"] as? String ?? "")
        }.compactMap { $0["url"] as? String }
        return (held ? (hit["pmcid"] as? String).flatMap(pmcID) : nil, pdfs)
    }

    static func doiPath(_ doi: String) -> String? { doi.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: ";"))) }

    static func crossrefLinks(_ doi: String) -> (open: [String], mining: [String]) {
        guard let path = doiPath(doi), let url = URL(string: "https://api.crossref.org/works/" + path),
              let links = ((json(url) as? [String: Any])?["message"] as? [String: Any])?["link"] as? [[String: Any]] else { return ([], []) }
        let pdfs = links.filter { ($0["content-type"] as? String)?.lowercased() == "application/pdf" }
        func urls(_ mining: Bool) -> [String] {
            pdfs.filter { ($0["intended-application"] as? String == "text-mining") == mining }.compactMap { $0["URL"] as? String }
        }
        return (urls(false), urls(true))
    }

    static func openAlex(_ doi: String) -> String? {
        guard let path = doiPath(doi), let url = URL(string: "https://api.openalex.org/works/doi:" + path) else { return nil }
        return ((json(url) as? [String: Any])?["best_oa_location"] as? [String: Any])?["pdf_url"] as? String
    }

    static func json(_ url: URL) -> Any? {
        var body = Data()
        guard case .success = fetch(url, accept: "application/json", body: { data in
            body.append(data.prefix(maxPage - body.count)); return body.count < maxPage
        }) else { return nil }
        return try? JSONSerialization.jsonObject(with: body)
    }

    // MARK: Download

    /// Fetches one address into `folder`/downloads/mendeley/<first 12 of SHA-1>.pdf (`folder` is the chat's own folder).
    /// Passes only bytes that start with %PDF- within the first 1 KB and open in PDFKit; the same bytes keep their one
    /// file. `source` is the address the bytes came from, after redirects.
    public static func download(_ url: URL, into folder: URL) -> Result<(file: URL, sha1: String, source: URL), FetchFailure> {
        let manager = FileManager.default, dir = folder.appendingPathComponent("downloads/mendeley", isDirectory: true)
        let part = dir.appendingPathComponent(".part-" + UUID().uuidString)
        do {
            // One level at a time, each a real folder: a symbolic link (an AI may make one here) would put the file elsewhere.
            for level in [folder.appendingPathComponent("downloads", isDirectory: true), dir] {
                if !manager.fileExists(atPath: level.path) { try manager.createDirectory(at: level, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700]) }
                guard (try manager.attributesOfItem(atPath: level.path))[.type] as? FileAttributeType == .typeDirectory else {
                    throw CocoaError(.fileWriteNoPermission, userInfo: [NSFilePathErrorKey: level.path])
                }
            }
            guard manager.createFile(atPath: part.path, contents: nil, attributes: [.posixPermissions: 0o600]) else { throw CocoaError(.fileWriteUnknown) }
        } catch { return .failure(.saveFailed(error.localizedDescription)) }
        defer { try? manager.removeItem(at: part) }
        guard let handle = try? FileHandle(forWritingTo: part) else { return .failure(.saveFailed("cannot write")) }
        var early = Data(), size = 0, isPDF: Bool?, over = false, hash = Insecure.SHA1(), writeFailed = false
        let answer = fetch(url, accept: "application/pdf,*/*;q=0.5") { data in
            if early.count < maxPage { early.append(data.prefix(maxPage - early.count)) }
            size += data.count
            if isPDF == nil, early.count >= 1024 { isPDF = hasPDFHeader(early) }
            // A page instead of a PDF: only its first 2 MB, to tell a bot check from any other page.
            if isPDF == false { return early.count < maxPage }
            if size > maxPDF { over = true; return false }
            do { try handle.write(contentsOf: data) } catch { writeFailed = true; return false }
            hash.update(data: data)
            return true
        }
        try? handle.close()
        let got: URL
        switch answer {
        case .failure(let failure): return .failure(over ? .tooLarge : failure)
        case .success(let fetched): got = fetched.url
        }
        if over { return .failure(.tooLarge) }
        if writeFailed { return .failure(.saveFailed("write failed")) }
        guard hasPDFHeader(early) else { return .failure(isBotCheck(String(decoding: early, as: UTF8.self)) ? .blockedByPublisher : .notPDF) }
        guard PDFDocument(url: part) != nil else { return .failure(.notPDF) }
        let sha1 = hash.finalize().map { String(format: "%02x", $0) }.joined()
        let file = dir.appendingPathComponent(String(sha1.prefix(12)) + ".pdf")
        // The same bytes already here as a plain file stay as they are; anything else under that name (a link, other
        // bytes) is replaced: rename swaps the name itself, never what a link points at.
        if !holds(file, sha1: sha1), rename(part.path, file.path) != 0, !holds(file, sha1: sha1) {
            return .failure(.saveFailed(String(cString: strerror(errno))))
        }
        return .success((file, sha1, got))
    }

    static func holds(_ file: URL, sha1: String) -> Bool {
        guard (try? FileManager.default.attributesOfItem(atPath: file.path))?[.type] as? FileAttributeType == .typeRegular,
              let data = try? Data(contentsOf: file, options: .mappedIfSafe) else { return false }
        return Insecure.SHA1.hash(data: data).map { String(format: "%02x", $0) }.joined() == sha1
    }

    static func hasPDFHeader(_ data: Data) -> Bool { data.prefix(1024).range(of: Data("%PDF-".utf8)) != nil }

    // MARK: Requests

    /// GET `start` with each hop pinned to its verified public addresses. `body` sees only the final 2xx response.
    static func fetch(_ start: URL, accept: String, body: @escaping (Data) -> Bool) -> Result<(url: URL, status: Int), FetchFailure> {
        let deadline = Date().addingTimeInterval(totalTime)
        var url = start
        for hop in 0...maxRedirects {
            let addresses: [String]
            switch verifiedAddresses(url, before: deadline) {
            case .failure(let failure): return .failure(failure)
            case .success(let ips): addresses = ips
            }
            let left = deadline.timeIntervalSinceNow
            guard left > 0 else { return .failure(.timeout) }
            var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: left)
            request.httpShouldHandleCookies = false
            request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
            request.setValue(accept, forHTTPHeaderField: "Accept")
            // An error answer's page (2 MB at most) only tells a bot check from any other failure.
            var page = Data()
            let answer: Hop
            do {
                answer = try transport(request, addresses, left) { head, data in
                    if head.headers["cf-mitigated"] != nil || (300..<400).contains(head.status) { return false }
                    if (200..<300).contains(head.status) { return body(data) }
                    page.append(data.prefix(maxPage - page.count)); return page.count < maxPage
                }
            }
            catch let error as URLError where error.code == .timedOut { return .failure(.timeout) }
            catch { return .failure(.network(error.localizedDescription)) }
            if Date() > deadline { return .failure(.timeout) }
            // Cloudflare marks its challenge so on any status, a 200 too.
            if answer.headers["cf-mitigated"] != nil { return .failure(.blockedByPublisher) }
            switch answer.status {
            case 301, 302, 303, 307, 308:
                guard hop < maxRedirects else { return .failure(.tooManyRedirects) }
                guard let location = answer.headers["location"], let next = URL(string: location, relativeTo: url)?.absoluteURL else {
                    return .failure(.httpStatus(answer.status))
                }
                url = next
            case 200..<300: return .success((url, answer.status))
            case 403, 429: return .failure(.blockedByPublisher)
            default: return .failure(isBotCheck(String(decoding: page, as: UTF8.self)) ? .blockedByPublisher : .httpStatus(answer.status))
            }
        }
        return .failure(.tooManyRedirects)
    }

    /// Resolve once per hop. No request is made unless every returned address is public.
    static func verifiedAddresses(_ url: URL, before deadline: Date) -> Result<[String], FetchFailure> {
        guard url.scheme?.lowercased() == "https" else { return .failure(.notHTTPS) }
        guard url.user == nil, url.password == nil, var host = url.host?.lowercased(), !host.isEmpty else { return .failure(.blockedAddress) }
        host = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        while host.hasSuffix(".") { host.removeLast() }
        if host.isEmpty || host == "localhost" || host.hasSuffix(".localhost") || host.hasSuffix(".local") || host == "local" { return .failure(.blockedAddress) }
        guard let ips = numeric(host) != nil ? [host] : resolve(host, before: deadline) else { return .failure(.timeout) }
        if ips.isEmpty { return .failure(.network("\(host) did not resolve")) }
        guard ips.allSatisfy({ !$0.contains("%") && !blocked(ip: $0) }) else { return .failure(.blockedAddress) }
        return .success(Mendeley.unique(ips))
    }

    /// The address's bytes (4 or 16), nil when it is no numeric address.
    static func numeric(_ ip: String) -> [UInt8]? {
        let plain = ip.split(separator: "%").first.map(String.init) ?? ip   // a zone (fe80::1%en0) names no other address
        var v4 = in_addr(), v6 = in6_addr()
        if inet_pton(AF_INET, plain, &v4) == 1 { return withUnsafeBytes(of: &v4) { Array($0) } }
        if inet_pton(AF_INET6, plain, &v6) == 1 { return withUnsafeBytes(of: &v6) { Array($0) } }
        return nil
    }

    /// Loopback, private, link-local, ULA, unspecified, multicast and reserved addresses; one that does not parse counts too.
    static func blocked(ip: String) -> Bool {
        guard let bytes = numeric(ip) else { return true }
        func v4(_ b: ArraySlice<UInt8>) -> Bool {
            let a = b[b.startIndex], c = b[b.startIndex + 1]
            return a == 0 || a == 10 || a == 127 || a >= 224 || (a == 169 && c == 254) || (a == 172 && (16...31).contains(c))
                || (a == 192 && c == 168) || (a == 100 && (64...127).contains(c)) || (a == 192 && c == 0 && b[b.startIndex + 2] == 0)
                || (a == 198 && (18...19).contains(c))
        }
        if bytes.count == 4 { return v4(bytes[...]) }
        let head = bytes.prefix(12)
        if head.allSatisfy({ $0 == 0 }) { return true }   // ::, ::1 and the old IPv4-compatible form
        if head.prefix(10).allSatisfy({ $0 == 0 }) && bytes[10] == 0xff && bytes[11] == 0xff { return v4(bytes[12...]) }   // ::ffff:a.b.c.d
        if Array(head) == [0, 0x64, 0xff, 0x9b, 0, 0, 0, 0, 0, 0, 0, 0] { return v4(bytes[12...]) }   // NAT64 64:ff9b::/96
        // Only global unicast, excluding the 6to4 and Teredo transition ranges.
        return bytes[0] & 0xe0 != 0x20 || (bytes[0] == 0x20 && bytes[1] == 0x02)
            || (bytes[0] == 0x20 && bytes[1] == 0x01 && bytes[2] == 0 && bytes[3] == 0)
    }

    /// The resolver within the fetch's time (getaddrinfo has no timeout of its own); nil when the time ran out first.
    static func resolve(_ host: String, before deadline: Date) -> [String]? {
        let resolver = self.resolver, done = DispatchSemaphore(value: 0), lock = NSLock()
        var found: [String] = []
        DispatchQueue.global(qos: .userInitiated).async { let ips = resolver(host); lock.lock(); found = ips; lock.unlock(); done.signal() }
        guard done.wait(timeout: .now() + max(0, deadline.timeIntervalSinceNow)) == .success else { return nil }
        lock.lock(); defer { lock.unlock() }
        return found
    }

    static func systemResolve(_ host: String) -> [String] {
        var hints = addrinfo(ai_flags: AI_ADDRCONFIG, ai_family: AF_UNSPEC, ai_socktype: SOCK_STREAM, ai_protocol: 0,
                             ai_addrlen: 0, ai_canonname: nil, ai_addr: nil, ai_next: nil)
        var list: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, "443", &hints, &list) == 0, let first = list else { return [] }
        defer { freeaddrinfo(list) }
        var found: [String] = []
        for info in sequence(first: first, next: { $0.pointee.ai_next }) {
            var name = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(info.pointee.ai_addr, info.pointee.ai_addrlen, &name, socklen_t(name.count), nil, 0, NI_NUMERICHOST) == 0 {
                found.append(String(cString: name))
            }
        }
        return found
    }

    // Curl uses only the pinned addresses for this hop. The URL still supplies the HTTPS hostname and certificate identity.
    static func curlArguments(_ request: URLRequest, _ addresses: [String], _ timeout: TimeInterval) -> [String]? {
        guard let url = request.url, url.scheme?.lowercased() == "https", url.user == nil, url.password == nil,
              !addresses.isEmpty, addresses.allSatisfy({ !$0.contains("%") && !blocked(ip: $0) }) else { return nil }
        let port = url.port ?? 443
        guard (1...65535).contains(port) else { return nil }
        let pins = addresses.map { $0.contains(":") ? "[\($0)]" : $0 }.joined(separator: ",")
        let target = "paper-fetch.invalid"
        let seconds = String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), max(0.001, timeout))
        return ["--disable", "--noproxy", "*", "--globoff", "--proto", "=https",
                "--connect-to", "::\(target):\(port)", "--resolve", "\(target):\(port):\(pins)",
                "--max-time", seconds, "--silent", "--include", "--no-buffer",
                "--user-agent", request.value(forHTTPHeaderField: "User-Agent") ?? userAgent,
                "--header", "Accept: " + (request.value(forHTTPHeaderField: "Accept") ?? "*/*"),
                "--url", url.absoluteString]
    }

    /// One bounded GET. Curl decodes HTTP framing and leaves redirects for fetch() to check and pin separately.
    static func pinnedSend(_ request: URLRequest, _ addresses: [String], _ timeout: TimeInterval,
                           _ chunk: @escaping (Hop, Data) -> Bool) throws -> Hop {
        guard let arguments = curlArguments(request, addresses, timeout) else { throw URLError(.badURL) }
        let task = Process(), pipe = Pipe()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
        task.arguments = arguments
        task.environment = [:]
        task.standardInput = FileHandle.nullDevice
        task.standardOutput = pipe
        task.standardError = FileHandle.nullDevice
        try task.run()
        defer {
            if task.isRunning { task.terminate() }
            task.waitUntilExit()
        }
        var head = Hop(), pending = Data()
        let endOfHead = Data("\r\n\r\n".utf8)
        while let data = try pipe.fileHandleForReading.read(upToCount: 64 * 1024), !data.isEmpty {
            if head.status != 0 {
                if !chunk(head, data) { return head }
                continue
            }
            pending.append(data)
            while let end = pending.range(of: endOfHead) {
                guard pending.distance(from: pending.startIndex, to: end.lowerBound) <= 64 * 1024,
                      let parsed = parseHead(pending.prefix(upTo: end.lowerBound)) else { throw URLError(.badServerResponse) }
                pending.removeSubrange(pending.startIndex..<end.upperBound)
                if (100..<200).contains(parsed.status), parsed.status != 101 { continue }
                head = parsed
                if !chunk(head, pending) { return head }
                pending.removeAll()
                break
            }
            guard pending.count <= 64 * 1024 else { throw URLError(.badServerResponse) }
        }
        task.waitUntilExit()
        if task.terminationStatus == 28 { throw URLError(.timedOut) }
        guard task.terminationStatus == 0 else {
            throw MCPSession.Failure(message: "HTTPS transfer failed (curl \(task.terminationStatus)).")
        }
        guard head.status != 0 else { throw URLError(.badServerResponse) }
        return head
    }

    static func parseHead(_ data: Data) -> Hop? {
        let lines = String(decoding: data, as: UTF8.self).components(separatedBy: "\r\n")
        guard let statusLine = lines.first, statusLine.hasPrefix("HTTP/"),
              let status = statusLine.split(separator: " ").dropFirst().first.flatMap({ Int($0) }),
              (100...599).contains(status) else { return nil }
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        return Hop(status: status, headers: headers)
    }

    static func matches(_ pattern: String, in text: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return [] }
        let source = text as NSString
        return regex.matches(in: text, range: NSRange(location: 0, length: source.length)).map {
            source.substring(with: $0.range)
        }
    }

    static func replace(_ pattern: String, in text: String, with template: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return text }
        return regex.stringByReplacingMatches(in: text, range: NSRange(location: 0, length: (text as NSString).length), withTemplate: template)
    }
}
