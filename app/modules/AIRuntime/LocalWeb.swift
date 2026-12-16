import Foundation
import AIAccounts
import AILocalization

// Stage 8 of docs/LOCAL_AGENT_PLAN.md: the web for a local model's loop, which has no CLI to search with. `web_fetch`
// reads one page as text; `web_search` asks a SearXNG server on this Mac (free, no key). The app decides whether an
// answer gets them (Settings by AI → web, like the CLIs' own search) and falls back to a cloud AI's search when SearXNG
// is not ready; Runtime decides no permission.
public enum LocalWeb {
    /// web_fetch. Arguments: `url` (http or https only), `max_chars` (default 40 000). An HTML page becomes readable text
    /// (title first, scripts and styles dropped, links kept as "text (url)"); plain text and JSON come back as they are.
    /// Failed, with the reason, for another scheme, an HTTP error status, a binary type or a timeout.
    /// `follow` sees each redirect's next address before it is asked (the assistant's gate decides it again): nil goes on,
    /// an output ends the fetch with it.
    public static func fetch(_ arguments: [String: Any], cancellation: DebateCancellation? = nil,
                             follow: ((URL) -> LocalAgent.Output?)? = nil) -> LocalAgent.Output {
        let given = (arguments["url"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard var url = URL(string: given), web(url) else {
            return LocalAgent.Output(given.isEmpty ? "web_fetch needs a url" : "web_fetch reads only http and https addresses, not \(given)", failed: true)
        }
        let limit = max(1, number(arguments["max_chars"]) ?? 40_000)
        let deadline = Date().addingTimeInterval(30)
        var hops = 0
        while true {
            // Every hop: a page or a model's mistake must not reach this Mac, the LAN or the tailnet through the app.
            if let why = refused(url, before: deadline) { return LocalAgent.Output(why, failed: true) }
            var request = URLRequest(url: url, timeoutInterval: 30)
            request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
            request.setValue("text/html,application/xhtml+xml,text/plain,application/json;q=0.9,*/*;q=0.5", forHTTPHeaderField: "Accept")
            request.setValue("en-US,en;q=0.9,ko;q=0.8", forHTTPHeaderField: "Accept-Language")
            let reply = load(request, until: deadline, cancellation: cancellation, publicOnly: true)
            if cancellation?.isCancelled == true { return LocalAgent.Output("Cancelled", failed: true) }
            guard let reply else { return LocalAgent.Output(Date() >= deadline ? "web_fetch timed out after 30 s: \(url.absoluteString)" : "web_fetch could not connect to \(url.absoluteString)", failed: true) }
            if let error = reply.error { return LocalAgent.Output("web_fetch failed for \(url.absoluteString): \(error)", failed: true) }
            if (300..<400).contains(reply.status), let location = reply.location {
                hops += 1
                guard hops <= 10 else { return LocalAgent.Output("web_fetch stopped after 10 redirects at \(url.absoluteString)", failed: true) }
                guard let next = URL(string: location, relativeTo: url)?.absoluteURL, web(next) else {
                    return LocalAgent.Output("web_fetch does not follow a redirect to \(location)", failed: true)
                }
                if let stop = follow?(next) { return stop }
                url = next
                continue
            }
            if reply.status >= 400 || reply.status < 200 {
                return LocalAgent.Output("HTTP \(reply.status) \(HTTPURLResponse.localizedString(forStatusCode: reply.status)) for \(url.absoluteString)", failed: true)
            }
            if let why = binary(reply) { return LocalAgent.Output("web_fetch reads text pages only: \(url.absoluteString) is \(why). Open it another way.", failed: true) }
            let body = decode(reply)
            let html = reply.type.map { $0.contains("html") } ?? looksLikeHTML(body)
            // Links against the address that answered (URLSession may have moved http to https itself, for HSTS).
            let text = html ? HTMLText.text(body, base: reply.url.flatMap { web($0) ? $0 : nil } ?? url) : body.trimmingCharacters(in: .whitespacesAndNewlines)
            if text.isEmpty { return LocalAgent.Output("[\(url.absoluteString) has no readable text]") }
            guard text.count > limit else { return LocalAgent.Output(text) }
            return LocalAgent.Output(String(text.prefix(limit)) + "\n[cut at \(limit) of \(text.count) characters; ask again with a larger max_chars for more]")
        }
    }

    /// web_search over SearXNG (SearXNG.address, its JSON API). Arguments: `query`, `limit` (default 8, at most 20),
    /// `page` (default 1). One block per result: "N. title\n   url\n   snippet". Failed when SearXNG is not ready
    /// (the reason says why), so the caller can try another way. `found` gets the listed results' titles and addresses as
    /// SearXNG gave them and returns the first one's number (a turn's running source numbers; 1 without it).
    public static func search(_ arguments: [String: Any], cancellation: DebateCancellation? = nil,
                              found: (([(title: String, url: String)]) -> Int)? = nil) -> LocalAgent.Output {
        let query = (arguments["query"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return LocalAgent.Output("web_search needs a query", failed: true) }
        let limit = min(20, max(1, number(arguments["limit"]) ?? 8)), page = max(1, number(arguments["page"]) ?? 1)
        if let why = SearXNG.ensure(cancellation: cancellation) { return LocalAgent.Output(why, failed: true) }
        var parts = URLComponents(string: SearXNG.address + "/search")!
        parts.queryItems = [URLQueryItem(name: "q", value: query), URLQueryItem(name: "format", value: "json"), URLQueryItem(name: "pageno", value: String(page))]
        var request = URLRequest(url: parts.url!, timeoutInterval: 20)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let reply = load(request, until: Date().addingTimeInterval(20), cancellation: cancellation)
        if cancellation?.isCancelled == true { return LocalAgent.Output("Cancelled", failed: true) }
        guard let reply, reply.error == nil, reply.status == 200,
              let json = try? JSONSerialization.jsonObject(with: reply.data) as? [String: Any] else {
            let why = reply.map { $0.error ?? "HTTP \($0.status)" } ?? "no answer"
            return LocalAgent.Output(L("SearXNG 검색이 실패했어요 (\(why)).", "The SearXNG search failed (\(why))."), failed: true)
        }
        let results = (json["results"] as? [[String: Any]] ?? []).prefix(limit)
        guard !results.isEmpty else {
            // [[engine, reason]]: when every engine failed (blocked, a CAPTCHA), another way may still find it.
            let down = (json["unresponsive_engines"] as? [[Any]] ?? []).map { $0.map { "\($0)" }.joined(separator: ": ") }
            if !down.isEmpty { return LocalAgent.Output("No engine answered for “\(query)”: " + down.joined(separator: ", "), failed: true) }
            return LocalAgent.Output("No results for “\(query)”" + (page > 1 ? " on page \(page)" : ""))
        }
        let first = found?(results.map { (title: flat($0["title"] as? String ?? ""), url: $0["url"] as? String ?? "") }) ?? 1
        return LocalAgent.Output(results.enumerated().map { index, result in
            let title = flat(result["title"] as? String ?? ""), link = result["url"] as? String ?? ""
            let snippet = flat(result["content"] as? String ?? "")
            return "\(index + first). \(title.isEmpty ? link : title)\n   \(link)" + (snippet.isEmpty ? "" : "\n   " + String(snippet.prefix(400)))
        }.joined(separator: "\n\n"))
    }

    /// web_search by one AI account's own search, isolated (비서 웹 4/8): its prompt is the query and the reply format only (no
    /// name, memory, conversation or board), and `run` gets `searchOnly` (Claude WebSearch alone, Codex's cached index, no
    /// page reads that could carry the query elsewhere). The reply is read back as results (`aiResults`) and given in
    /// `search`'s shape, through the same `found`. Failed when the account could not answer (no usage left, signed out),
    /// so the caller can try the next one; a reply without results is "No results".
    public static func aiSearch(_ account: Account, query: String, limit: Int = 8, run: RunConditions, cancellation: DebateCancellation? = nil,
                                found: (([(title: String, url: String)]) -> Int)? = nil) -> LocalAgent.Output {
        let query = flat(query)
        guard !query.isEmpty else { return LocalAgent.Output("web_search needs a query", failed: true) }
        let limit = min(20, max(1, limit))
        var run = run
        run.searchOnly = true
        let prompt = """
        Search the web for: \(query)

        Reply only with up to \(limit) results, most useful first, each as:
        N. title
           URL
           one or two lines on what the page says
        Use only results your search returned, with their real URLs. Nothing else.
        """
        let answer = Answerer.ask(account, prompt: prompt, timeout: 180, cancellation: cancellation, web: true, run: run)
        if cancellation?.isCancelled == true { return LocalAgent.Output("Cancelled", failed: true) }
        guard case .success(let text) = answer else {
            let why: String
            switch answer { case .failure(.failed(let reason)): why = reason; case .failure(.timedOut): why = "timed out"; default: why = "no tool" }
            return LocalAgent.Output("The AI search failed (\(String(why.prefix(300)))).", failed: true)
        }
        let results = aiResults(text).prefix(limit)
        guard !results.isEmpty else { return LocalAgent.Output("No results for “\(query)”") }
        let first = found?(results.map { (title: $0.title, url: $0.url) }) ?? 1
        return LocalAgent.Output(results.enumerated().map { index, result in
            "\(index + first). \(result.title.isEmpty ? result.url : result.title)\n   \(result.url)" + (result.snippet.isEmpty ? "" : "\n   " + result.snippet)
        }.joined(separator: "\n\n"))
    }

    /// An AI's search reply as results: each "N. title" (or "N) ", a Markdown link, bold) starts one, its first http(s)
    /// address is the URL and up to two other lines are the summary. Entries without a web address and any other text
    /// (a closing paragraph, a note) are dropped.
    static func aiResults(_ text: String) -> [(title: String, url: String, snippet: String)] {
        var results: [(title: String, url: String, snippet: String)] = []
        var current: (title: String, url: String, lines: [String])?
        func close() {
            if let c = current, !c.url.isEmpty { results.append((c.title, c.url, c.lines.prefix(2).joined(separator: "\n   "))) }
            current = nil
        }
        // "[text](url)" → text and url; a bare address, maybe in <>, without what ends a sentence after it.
        func link(_ line: String) -> (text: String, url: String?) {
            if let open = line.range(of: "]("), let start = line.firstIndex(of: "["), start < open.lowerBound,
               let end = line[open.upperBound...].firstIndex(of: ")") {
                let address = String(line[open.upperBound..<end])
                let rest = (line[..<start] + line[line.index(after: start)..<open.lowerBound] + line[line.index(after: end)...])
                return (String(rest), webAddress(address))
            }
            let words = line.split(whereSeparator: { $0.isWhitespace })
            guard let word = words.first(where: { $0.contains("http://") || $0.contains("https://") }), let url = webAddress(String(word)) else { return (line, nil) }
            return (words.filter { $0 != word }.joined(separator: " "), url)
        }
        func clean(_ text: String) -> String {
            flat(text.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "__", with: "").replacingOccurrences(of: "`", with: ""))
                .trimmingCharacters(in: CharacterSet(charactersIn: " -–—:|"))
        }
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            let digits = line.prefix { $0.isNumber }
            if !digits.isEmpty, digits.count <= 2, let mark = line.dropFirst(digits.count).first, mark == "." || mark == ")" {
                close()
                let found = link(String(line.dropFirst(digits.count + 1)))
                current = (String(clean(found.text).prefix(300)), found.url ?? "", [])
                continue
            }
            guard current != nil else { continue }
            let stripped = line.hasPrefix("- ") || line.hasPrefix("* ") || line.hasPrefix("• ") ? String(line.dropFirst(2)) : line
            let found = link(stripped)
            if current!.url.isEmpty, let url = found.url {
                current!.url = url
                let rest = clean(found.text)
                if !rest.isEmpty && !["url", "link", "source"].contains(rest.lowercased()) { current!.lines.append(String(rest.prefix(300))) }
            } else {
                let summary = clean(stripped)
                if !summary.isEmpty { current!.lines.append(String(summary.prefix(300))) }
            }
        }
        close()
        return results
    }

    // An http(s) address with a host, without the <> or sentence marks around it; nil otherwise. A closing parenthesis
    // stays when the address opened one (https://en.wikipedia.org/wiki/Heat_(film)).
    static func webAddress(_ text: String) -> String? {
        var address = text.trimmingCharacters(in: CharacterSet(charactersIn: " <>[]\"'`*"))
        if let start = address.range(of: "http") { address = String(address[start.lowerBound...]) }
        while let last = address.last {
            let unopened = last == ")" && address.filter({ $0 == "(" }).count < address.filter({ $0 == ")" }).count
            guard ".,;:!?>]\"'`*".contains(last) || unopened else { break }
            address.removeLast()
        }
        guard let url = URL(string: address), web(url) else { return nil }
        return address
    }

    /// Tests: stands in for the network (the request → its body and HTTP status; nil: no connection).
    /// A 3xx status's body is the redirect's Location; the type is read from the body (HTML, JSON, %PDF and so on).
    public static var loadForTests: ((URLRequest) -> (Data, Int)?)?

    // MARK: Loading

    static let userAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"
    static let largest = 8 << 20   // more of a page than any answer reads; the rest is not downloaded

    struct Reply {
        var data = Data(), status = 0, type: String?, charset: String?, location: String?, error: String?, url: URL?
    }

    static func web(_ url: URL) -> Bool { ["http", "https"].contains(url.scheme?.lowercased() ?? "") && !(url.host ?? "").isEmpty }

    // MARK: Addresses (the same rules as PaperFetch's, which Runtime cannot import)

    /// Tests: stands in for the resolver (a host → its numeric addresses).
    public static var resolveForTests: ((String) -> [String])?

    // nil: every address of the host is public. Otherwise why web_fetch does not ask it.
    static func refused(_ url: URL, before deadline: Date) -> String? {
        var host = (url.host ?? "").lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        while host.hasSuffix(".") { host.removeLast() }
        let inside = "web_fetch does not read addresses on this Mac or the local network: \(url.absoluteString)"
        if host.isEmpty || host == "localhost" || host.hasSuffix(".localhost") || host == "local" || host.hasSuffix(".local") { return inside }
        guard let ips = numeric(host) != nil ? [host] : resolve(host, before: deadline) else { return "web_fetch timed out after 30 s: \(url.absoluteString)" }
        if ips.isEmpty { return "web_fetch could not find \(host)" }
        return ips.allSatisfy({ !blocked(ip: $0) }) ? nil : inside
    }

    // The address's bytes (4 or 16), nil when it is no numeric address.
    static func numeric(_ ip: String) -> [UInt8]? {
        let plain = ip.split(separator: "%").first.map(String.init) ?? ip
        var v4 = in_addr(), v6 = in6_addr()
        if inet_pton(AF_INET, plain, &v4) == 1 { return withUnsafeBytes(of: &v4) { Array($0) } }
        if inet_pton(AF_INET6, plain, &v6) == 1 { return withUnsafeBytes(of: &v6) { Array($0) } }
        return nil
    }

    // Loopback, private, CGNAT (Tailscale), link-local, ULA, unspecified, multicast and reserved; one that does not parse
    // or names a zone (fe80::1%en0) too.
    static func blocked(ip: String) -> Bool {
        guard !ip.contains("%"), let bytes = numeric(ip) else { return true }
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

    // getaddrinfo has no timeout of its own; nil when the deadline came first.
    static func resolve(_ host: String, before deadline: Date) -> [String]? {
        if let fake = resolveForTests { return fake(host) }
        let done = DispatchSemaphore(value: 0), lock = NSLock()
        var found: [String] = []
        DispatchQueue.global(qos: .userInitiated).async { let ips = systemResolve(host); lock.lock(); found = ips; lock.unlock(); done.signal() }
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
    static func number(_ value: Any?) -> Int? {
        if let n = value as? Int { return n }
        if let n = value as? Double { return n.isFinite ? Int(min(max(n, -1e15), 1e15)) : nil }   // Int(1e30) traps
        return (value as? String).flatMap { Int($0.trimmingCharacters(in: .whitespaces)) }
    }
    static func flat(_ text: String) -> String { text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ") }

    // One request without following redirects (fetch follows them itself, checking each address). nil: no connection,
    // the deadline or a cancel. `publicOnly`: a reply from an address `blocked(ip:)` refuses is dropped.
    static func load(_ request: URLRequest, until deadline: Date, cancellation: DebateCancellation?, publicOnly: Bool = false) -> Reply? {
        if let fake = loadForTests {
            guard let (data, status) = fake(request) else { return nil }
            return Reply(data: data, status: status, location: (300..<400).contains(status) ? String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) : nil)
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 30
        configuration.httpCookieAcceptPolicy = .never
        let receiver = Receiver()
        let session = URLSession(configuration: configuration, delegate: receiver, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let task = session.dataTask(with: request)
        task.resume()
        while receiver.done.wait(timeout: .now() + 0.1) == .timedOut {
            if cancellation?.isCancelled == true || Date() >= deadline { task.cancel(); return nil }
        }
        guard publicOnly else { return receiver.reply }
        // URLSession resolves the name again, so where it really connected is checked too (a name that changed after
        // `refused`). The GET was sent by then, but its answer does not reach the model.
        _ = receiver.measured.wait(timeout: .now() + 1)
        guard !receiver.inside else { return Reply(error: "the address answered from this Mac or the local network") }
        return receiver.reply
    }

    final class Receiver: NSObject, URLSessionDataDelegate {
        let done = DispatchSemaphore(value: 0), measured = DispatchSemaphore(value: 0)
        private let lock = NSLock()
        private var value: Reply?, reachedInside = false
        var reply: Reply? { lock.lock(); defer { lock.unlock() }; return value }
        var inside: Bool { lock.lock(); defer { lock.unlock() }; return reachedInside }

        func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
            // Through a proxy the address is the proxy's, which may well be on this Mac.
            let found = metrics.transactionMetrics.contains { !$0.isProxyConnection && $0.remoteAddress.map(LocalWeb.blocked(ip:)) == true }
            lock.lock(); reachedInside = found; lock.unlock()
            measured.signal()
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)   // the 3xx comes back as the reply
        }
        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
            let http = response as? HTTPURLResponse
            let status = http?.statusCode ?? 200
            // Location counts only on a redirect: a 200 or 201 that also names one still has its page.
            var reply = Reply(status: status, type: response.mimeType?.lowercased(), charset: response.textEncodingName,
                              location: (300..<400).contains(status) ? http?.value(forHTTPHeaderField: "Location") : nil, url: response.url)
            let binaryType = reply.status < 300 && LocalWeb.binary(reply) != nil
            if binaryType { reply.data = Data() }
            lock.lock(); value = reply; lock.unlock()
            // A PDF or an image is refused by its type: its bytes are not downloaded.
            completionHandler(binaryType || reply.location != nil ? .cancel : .allow)
            if binaryType || reply.location != nil { done.signal() }
        }
        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            lock.lock()
            value?.data.append(data)
            let full = (value?.data.count ?? 0) >= LocalWeb.largest
            lock.unlock()
            if full { dataTask.cancel() }
        }
        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            lock.lock()
            if let error = error as NSError?, !(error.code == NSURLErrorCancelled && value != nil) {
                if value == nil { value = Reply() }
                value?.error = error.localizedDescription
            }
            lock.unlock()
            done.signal()
        }
    }

    // MARK: Types and text

    static let textTypes = ["application/json", "application/ld+json", "application/xml", "application/xhtml+xml", "application/rss+xml",
                            "application/atom+xml", "application/javascript", "application/x-javascript", "application/x-yaml", "application/yaml"]
    // nil: text. Otherwise what it is ("a PDF (application/pdf)").
    static func binary(_ reply: Reply) -> String? {
        let head = [UInt8](reply.data.prefix(1024))
        func starts(_ magic: [UInt8]) -> Bool { head.count >= magic.count && Array(head[0..<magic.count]) == magic }
        if starts(Array("%PDF".utf8)) { return "a PDF" + (reply.type.map { " (\($0))" } ?? "") }
        if let type = reply.type, !type.isEmpty {
            if type.hasPrefix("text/") || textTypes.contains(type) || type.hasSuffix("+json") || type.hasSuffix("+xml") { return nil }
            return type == "application/pdf" ? "a PDF (application/pdf)" : "not text (\(type))"
        }
        if starts([0x89, 0x50, 0x4E, 0x47]) || starts([0xFF, 0xD8, 0xFF]) || starts(Array("GIF8".utf8)) { return "an image" }
        if starts([0x50, 0x4B, 0x03, 0x04]) { return "a ZIP archive or an Office document" }
        if head.contains(0) { return "not text (binary data)" }
        return nil
    }

    static func decode(_ reply: Reply) -> String {
        var name = reply.charset
        if name == nil, let head = String(data: reply.data.prefix(2048), encoding: .isoLatin1)?.lowercased(),
           let range = head.range(of: #"charset=["']?([a-z0-9_\-]+)"#, options: .regularExpression) {
            name = String(head[range]).replacingOccurrences(of: #"charset=["']?"#, with: "", options: .regularExpression)
        }
        if let name {
            let cf = CFStringConvertIANACharSetNameToEncoding(name as CFString)
            if cf != kCFStringEncodingInvalidId, let text = String(data: reply.data, encoding: String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cf))) { return text }
        }
        return String(data: reply.data, encoding: .utf8) ?? String(data: reply.data, encoding: .windowsCP1252) ?? String(decoding: reply.data, as: UTF8.self)
    }

    static func looksLikeHTML(_ body: String) -> Bool {
        let head = body.prefix(2048).lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard head.hasPrefix("<") else { return false }
        return ["<!doctype html", "<html", "<head", "<body", "<title", "<p>", "<p ", "<div", "<h1", "<a "].contains { head.contains($0) }
    }
}

// HTML → readable lines with no parser library: the title first, headings ("# "), paragraphs and list items ("- ") as
// lines, links as "text (url)", entities decoded, whitespace collapsed; scripts, styles and pictures dropped.
enum HTMLText {
    static let dropped: Set<String> = ["script", "style", "noscript", "svg", "template", "iframe", "object", "canvas", "math", "select"]
    static let blocks: Set<String> = ["p", "div", "br", "hr", "section", "article", "header", "footer", "nav", "main", "aside", "ul", "ol", "dl",
                                      "dt", "dd", "table", "tr", "thead", "tbody", "tfoot", "caption", "blockquote", "form", "fieldset", "figure",
                                      "figcaption", "address", "details", "summary", "body", "html", "head", "button", "label", "option"]
    static let cells: Set<String> = ["td", "th"]

    static func text(_ html: String, base: URL?) -> String {
        let s = Array(html.unicodeScalars)
        var lines: [String] = [], line = "", title: String?
        var pre = 0, link: (href: String, text: String)?
        func newLine() {
            let done = pre > 0 ? String(line.reversed().drop { $0 == " " }.reversed()) : line.trimmingCharacters(in: .whitespaces)
            // A list item or heading that opens with a block ("<li><div>…"): its marker waits for its text.
            if done == "-" || (!done.isEmpty && done.allSatisfy { $0 == "#" }) { return }
            if !done.isEmpty { lines.append(done) }
            line = ""
        }
        func add(_ text: String) {
            if pre > 0 {
                let parts = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
                for (i, part) in parts.enumerated() { if i > 0 { newLine() }; line += part }
                link?.text += text
                return
            }
            var piece = ""
            for ch in text { if ch.isWhitespace { if piece.last != " " { piece.append(" ") } } else { piece.append(ch) } }
            if piece.hasPrefix(" "), line.isEmpty || line.hasSuffix(" ") { piece.removeFirst() }
            line += piece
            link?.text += piece
        }
        func starts(_ word: String, at i: Int) -> Bool {
            let w = Array(word.unicodeScalars)
            guard i + w.count <= s.count else { return false }
            for k in 0..<w.count where String(s[i + k]).lowercased() != String(w[k]) { return false }
            return true
        }
        func find(_ word: String, from i: Int) -> Int? {
            var j = i
            while j < s.count { if starts(word, at: j) { return j }; j += 1 }
            return nil
        }
        func after(_ word: String, from i: Int) -> Int { find(word, from: i).map { $0 + word.unicodeScalars.count } ?? s.count }
        func closing(_ name: String, from i: Int) -> (inner: Int, end: Int) {
            guard let at = find("</" + name, from: i) else { return (s.count, s.count) }
            return (at, after(">", from: at))
        }
        func slice(_ a: Int, _ b: Int) -> String { var t = ""; t.unicodeScalars.append(contentsOf: s[a..<min(b, s.count)]); return t }

        var i = 0, textStart = 0
        func flush(_ end: Int) { if end > textStart { add(entities(slice(textStart, end))) } }
        while i < s.count {
            guard s[i] == "<" else { i += 1; continue }
            if starts("<!--", at: i) { flush(i); i = after("-->", from: i + 4); textStart = i; continue }
            guard let tag = parseTag(s, at: i) else { i += 1; continue }
            flush(i)
            i = tag.end; textStart = i
            let name = tag.name
            if !tag.closing, dropped.contains(name) {
                if !tag.selfClosing { i = closing(name, from: i).end; textStart = i }
                continue
            }
            if !tag.closing, name == "title" {
                let close = closing("title", from: i)
                if title == nil, base != nil || lines.isEmpty { title = flatten(entities(slice(i, close.inner))) }
                i = close.end; textStart = i
                continue
            }
            if name.count == 2, name.hasPrefix("h"), let level = Int(name.dropFirst()), (1...6).contains(level) {
                newLine()
                line = tag.closing ? "" : String(repeating: "#", count: level) + " "
            } else if name == "li" {
                newLine()
                line = tag.closing ? "" : "- "
            } else if name == "pre" {
                newLine()
                pre = max(0, pre + (tag.closing ? -1 : 1))
            } else if blocks.contains(name) {
                newLine()
            } else if cells.contains(name) {
                if !tag.closing, !line.isEmpty, !line.hasSuffix(" ") { line += " " }
            } else if name == "a" {
                if tag.closing {
                    if let open = link {
                        let words = flatten(open.text)
                        if !words.isEmpty, words != open.href { add(" (" + open.href + ")") }
                    }
                    link = nil
                } else if let href = tag.attributes["href"].map({ entities($0).trimmingCharacters(in: .whitespacesAndNewlines) }), !href.isEmpty,
                          !href.hasPrefix("#"), !href.lowercased().hasPrefix("javascript:"),
                          let url = URL(string: href, relativeTo: base)?.absoluteURL ?? URL(string: href) {
                    link = (url.absoluteString, "")
                } else {
                    link = nil
                }
            } else if name == "img", !tag.closing, let alt = tag.attributes["alt"].map({ flatten(entities($0)) }), !alt.isEmpty {
                add(" [" + alt + "] ")
            }
        }
        flush(s.count)
        newLine()
        if let title, !title.isEmpty { lines.insert(title, at: 0) }
        return lines.joined(separator: "\n")
    }

    static func flatten(_ text: String) -> String { LocalWeb.flat(text) }

    // A tag at `i` ("<name ...>" or "</name>"), or nil when the "<" is text ("a < b").
    static func parseTag(_ s: [Unicode.Scalar], at i: Int) -> (name: String, closing: Bool, selfClosing: Bool, attributes: [String: String], end: Int)? {
        var j = i + 1
        if j < s.count, s[j] == "!" || s[j] == "?" {   // <!DOCTYPE …>, <?xml …?>
            while j < s.count, s[j] != ">" { j += 1 }
            return ("!", false, true, [:], min(j + 1, s.count))
        }
        let closing = j < s.count && s[j] == "/"
        if closing { j += 1 }
        var name = ""
        while j < s.count, s[j].properties.isAlphabetic || ("0"..."9").contains(s[j]) || s[j] == "-" || s[j] == ":" { name.unicodeScalars.append(s[j]); j += 1 }
        guard !name.isEmpty, name.unicodeScalars.first!.properties.isAlphabetic else { return nil }
        var attributes: [String: String] = [:], selfClosing = false
        while j < s.count, s[j] != ">" {
            if s[j] == "/" { selfClosing = true; j += 1; continue }
            if s[j].properties.isWhitespace { j += 1; continue }
            var key = ""
            while j < s.count, !s[j].properties.isWhitespace, s[j] != "=", s[j] != ">", s[j] != "/" { key.unicodeScalars.append(s[j]); j += 1 }
            if key.isEmpty { j += 1; continue }
            selfClosing = false
            while j < s.count, s[j].properties.isWhitespace { j += 1 }
            var value = ""
            if j < s.count, s[j] == "=" {
                j += 1
                while j < s.count, s[j].properties.isWhitespace { j += 1 }
                if j < s.count, s[j] == "\"" || s[j] == "'" {
                    let quote = s[j]; j += 1
                    while j < s.count, s[j] != quote { value.unicodeScalars.append(s[j]); j += 1 }
                    j += 1
                } else {
                    while j < s.count, !s[j].properties.isWhitespace, s[j] != ">" { value.unicodeScalars.append(s[j]); j += 1 }
                }
            }
            attributes[key.lowercased()] = value
        }
        return (name.lowercased(), closing, selfClosing, attributes, min(j + 1, s.count))
    }

    static let named: [String: String] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": " ", "ensp": " ", "emsp": " ", "thinsp": " ", "shy": "",
        "zwj": "", "zwnj": "", "copy": "©", "reg": "®", "trade": "™", "hellip": "…", "mdash": "—", "ndash": "–", "minus": "−",
        "lsquo": "‘", "rsquo": "’", "sbquo": "‚", "ldquo": "“", "rdquo": "”", "bdquo": "„", "laquo": "«", "raquo": "»", "lsaquo": "‹",
        "rsaquo": "›", "middot": "·", "bull": "•", "deg": "°", "times": "×", "divide": "÷", "plusmn": "±", "micro": "µ", "para": "¶",
        "sect": "§", "euro": "€", "pound": "£", "yen": "¥", "cent": "¢", "dagger": "†", "Dagger": "‡", "prime": "′", "Prime": "″",
        "larr": "←", "rarr": "→", "uarr": "↑", "darr": "↓", "harr": "↔", "le": "≤", "ge": "≥", "ne": "≠", "asymp": "≈", "infin": "∞",
        "alpha": "α", "beta": "β", "gamma": "γ", "delta": "δ", "epsilon": "ε", "lambda": "λ", "mu": "μ", "pi": "π", "sigma": "σ",
        "omega": "ω", "Omega": "Ω", "Delta": "Δ", "iexcl": "¡", "iquest": "¿", "frac12": "½", "frac14": "¼", "frac34": "¾",
        "sup2": "²", "sup3": "³", "eacute": "é", "egrave": "è", "agrave": "à", "aacute": "á", "ouml": "ö", "uuml": "ü", "auml": "ä",
        "szlig": "ß", "ntilde": "ñ", "ccedil": "ç", "oacute": "ó", "iacute": "í", "uacute": "ú", "Eacute": "É", "Ouml": "Ö",
        "Uuml": "Ü", "Auml": "Ä", "hyphen": "‐", "check": "✓", "star": "☆", "hearts": "♥",
    ]
    // &amp; &#233; &#xE9; → their characters; an unknown name stays as written.
    static func entities(_ text: String) -> String {
        guard text.contains("&") else { return text }
        var out = "", rest = Substring(text)
        while let amp = rest.firstIndex(of: "&") {
            out += rest[..<amp]
            let tail = rest[rest.index(after: amp)...]
            guard let semi = tail.prefix(32).firstIndex(of: ";") else { out += "&"; rest = tail; continue }
            let body = tail[..<semi]
            var value: String?
            if body.hasPrefix("#x") || body.hasPrefix("#X") {
                value = UInt32(body.dropFirst(2), radix: 16).flatMap(Unicode.Scalar.init).map { String(Character($0)) }
            } else if body.hasPrefix("#") {
                value = UInt32(body.dropFirst()).flatMap(Unicode.Scalar.init).map { String(Character($0)) }
            } else {
                value = named[String(body)]
            }
            if let value { out += value; rest = tail[tail.index(after: semi)...] } else { out += "&"; rest = tail }
        }
        return out + rest
    }
}

// SearXNG on this Mac (127.0.0.1 only), installed in its own folder under the app's home by `searxng_helper.py`
// (app resources) the first time it is needed, started when a search needs it and stopped after it has been idle.
public enum SearXNG {
    public static var address: String { "http://127.0.0.1:8888" }

    /// nil: installed and answering. Otherwise why not; when it is not installed yet the install starts in the
    /// background (it takes minutes) and this returns at once, so the caller can use another way meanwhile.
    public static func ensure(cancellation: DebateCancellation? = nil) -> String? {
        lock.lock(); defer { lock.unlock() }
        touch()
        if answering() { return nil }
        guard let script else { return L("SearXNG 도우미 파일이 앱에 없어요.", "The SearXNG helper is missing from the app.") }
        if !FileManager.default.fileExists(atPath: home + "/.ready") {
            if installer?.isRunning == true || helperAlive(home + "/install.json") {
                return L("SearXNG를 이 Mac에 설치하는 중이에요 (몇 분 걸려요). 그동안은 다른 방법으로 검색해 주세요.",
                         "SearXNG is being installed on this Mac (it takes a few minutes). Search another way meanwhile.")
            }
            // A failed install is tried again after a while (the network may be back), not on every search.
            let state = json(home + "/install.json")
            if state["state"] as? String == "failed", let since = state["since"] as? Double, Date().timeIntervalSince1970 - since < 600 {
                return L("SearXNG 설치가 실패했어요: ", "Installing SearXNG failed: ") + (state["error"] as? String ?? "")
            }
            installer = launch(script, ["install"])
            return installer == nil ? L("Python을 실행하지 못했어요.", "Could not run Python.")
                : L("SearXNG를 이 Mac에 처음 설치하기 시작했어요 (몇 분 걸려요). 그동안은 다른 방법으로 검색해 주세요.",
                    "Started installing SearXNG on this Mac (it takes a few minutes). Search another way meanwhile.")
        }
        if server?.isRunning != true, !helperAlive(home + "/run.json") {
            server = launch(script, ["serve", "--idle", String(Int(idle))])
            if server == nil { return L("Python을 실행하지 못했어요.", "Could not run Python.") }
        }
        let until = Date().addingTimeInterval(startWait)
        while Date() < until {
            if cancellation?.isCancelled == true { return "Cancelled" }
            if answering() { return nil }
            if server?.isRunning == false { break }
            Thread.sleep(forTimeInterval: 0.25)
        }
        if server?.isRunning == false {
            let why = json(home + "/serve.json")["error"] as? String
            server = nil
            return L("SearXNG가 켜지지 않았어요", "SearXNG did not start") + (why.map { ": " + $0 } ?? ".")
        }
        return L("SearXNG가 아직 켜지는 중이에요. 잠시 뒤에 다시 검색하거나 다른 방법을 써 주세요.",
                 "SearXNG is still starting. Search again in a moment, or another way.")
    }

    /// Stops the server the app started (the app's quit, and tests).
    public static func stop() {
        lock.lock(); defer { lock.unlock() }
        for process in [server, installer].compactMap({ $0 }) where process.isRunning {
            process.terminate()   // the helper ends its own process group (SearXNG, git, pip) on SIGTERM
            let until = Date().addingTimeInterval(5)
            while process.isRunning, Date() < until { Thread.sleep(forTimeInterval: 0.05) }
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        }
        server = nil; installer = nil
    }

    // MARK: Inside

    private static let lock = NSLock()
    private static var server: Process?, installer: Process?
    static var idle: TimeInterval = 15 * 60   // the helper stops SearXNG when no search came for this long
    static var startWait: TimeInterval = 8

    static var home: String { AccountStore.home + "/.ai-illuminati/searxng" }
    static var script: String? {
        let base = ProcessInfo.processInfo.environment["AI_ILLUMINATI_TEST_RESOURCES"].map { URL(fileURLWithPath: $0) } ?? Bundle.main.resourceURL
        return base.map { $0.appendingPathComponent("searxng_helper.py").path }.flatMap { FileManager.default.fileExists(atPath: $0) ? $0 : nil }
    }

    // The helper's idle clock: every search sets it.
    static func touch() {
        try? FileManager.default.createDirectory(atPath: home, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: home + "/used", contents: Data())
    }

    static func answering() -> Bool {
        var request = URLRequest(url: URL(string: address + "/healthz")!, timeoutInterval: 2)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return LocalWeb.load(request, until: Date().addingTimeInterval(2), cancellation: nil)?.status == 200
    }

    static func json(_ path: String) -> [String: Any] {
        (try? Data(contentsOf: URL(fileURLWithPath: path))).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
    }
    // A helper of an earlier app run (a restarted app) that still works: its state file names its process.
    static func helperAlive(_ path: String) -> Bool {
        let state = json(path)
        guard (state["state"] as? String).map({ $0 == "installing" }) ?? true, let pid = (state["pid"] as? NSNumber)?.int32Value, pid > 0 else { return false }
        return kill(pid, 0) == 0
    }

    // The helper in the background; it ends with the app (--parent) and ends what it started when stopped.
    static func launch(_ script: String, _ args: [String]) -> Process? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: MLXCluster.python)
        process.arguments = [script] + args + ["--parent", String(getpid())]
        process.environment = ProcessInfo.processInfo.environment.merging(["SEARXNG_HELPER_HOME": home, "AI_ILLUMINATI_LANG": L("ko", "en")]) { $1 }
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        return (try? process.run()) == nil ? nil : process
    }
}
