import Cocoa
import PDFKit
import AIChatRecords

// Files the phone may read (GET /api/file/<chat>/<id>, read only): the page never gets a Mac path. Each local link in
// an answer the chat may show in the app (FileAccess) becomes [title](#file:<id>:<KIND>) in the text sent to the phone,
// the id made on this Mac for that chat and file (random, until the app quits). A request names the chat and the id; the
// file is checked against the chat's folders again each time. Links to other files keep only their title.
public enum RemoteFiles {
    struct Entry: Hashable {
        let room: UUID     // the chat the page asks in (a blank room's coordinator chat)
        let access: UUID   // the chat whose folders decide (FileAccess.roots)
        let path: String   // real path
    }
    private static let lock = NSLock()
    private static var entries: [String: Entry] = [:]
    private static var ids: [Entry: String] = [:]
    private static var order: [String] = []
    static let kept = 5_000

    static func id(_ entry: Entry) -> String {
        lock.lock(); defer { lock.unlock() }
        if let id = ids[entry] { return id }
        let id = (0..<3).map { _ in String(format: "%08x", UInt32.random(in: .min ... .max)) }.joined()
        entries[id] = entry; ids[entry] = id; order.append(id)
        if order.count > kept, let old = order.first {
            order.removeFirst()
            if let gone = entries.removeValue(forKey: old) { ids[gone] = nil }
        }
        return id
    }
    static func entry(_ id: String) -> Entry? { lock.lock(); defer { lock.unlock() }; return entries[id] }

    // Markdown links [title](path) and pictures ![alt](path), outside code: the destination as written, and its title.
    // A destination as Pictures.fileImages reads one: in < >, with spaces up to a short extension, or without spaces.
    private static let markdownLink = try! NSRegularExpression(pattern: #"(!?)\[([^\]\n]*)\]\((<[^>\n]+>|[^<>\[\]\n]*?\.[A-Za-z][A-Za-z0-9]{1,4}(?=(?:[ \t]+"[^"\n]*")?\))|[^)\s]+)(?:[ \t]+"[^"\n]*")?\)"#)

    // The text as the phone gets it. `base`: a document's folder, for its relative links.
    static func phoneText(_ written: String, room: UUID, access: Conversation, base: URL? = nil) -> String {
        guard written.contains("/") || base != nil && written.contains("](") else { return written }
        let text = FileLinks.angled(written)
        let roots = FileAccess.roots(access)
        let code = Pictures.codeFences(in: text)
        func inCode(_ range: Range<String.Index>) -> Bool { code.contains { $0.overlaps(range) } }
        func link(_ title: String, _ written: String) -> String? {
            guard var path = Pictures.localPath(written) else { return nil }
            if !path.hasPrefix("/") {
                guard let base else { return nil }
                path = base.appendingPathComponent(path).standardizedFileURL.path
            }
            if case .allowed(let real) = FileAccess.check(path, roots: roots) {
                let id = id(Entry(room: room, access: access.id, path: real))
                return "[\(title)](#file:\(id)" + (FileLinks.badge(real).map { ":" + $0 } ?? "") + ")"
            }
            return title
        }
        var edits: [(Range<String.Index>, String)] = []
        var links: [Range<String.Index>] = []   // every link and picture, kept or not: no bare path inside one
        let ns = text as NSString
        for match in markdownLink.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            guard let range = Range(match.range, in: text), !inCode(range) else { continue }
            links.append(range)
            // An answer's pictures stay as they are (the chat shows them); a document's become links the sheet opens.
            let picture = match.range(at: 1).length > 0
            if picture && base == nil { continue }
            var written = ns.substring(with: match.range(at: 3))
            if written.hasPrefix("<") { written = String(written.dropFirst().dropLast()) }
            if written.contains("://") && !written.lowercased().hasPrefix("file://") { continue }
            let title = ns.substring(with: match.range(at: 2))
            if let made = link(title.isEmpty ? (written as NSString).lastPathComponent : title, written) { edits.append((range, made)) }
        }
        for range in FileLinks.barePaths(text) where !inCode(range) && !links.contains(where: { $0.overlaps(range) }) {
            let written = String(text[range])
            if let made = link((written as NSString).lastPathComponent, written), made.hasPrefix("[") { edits.append((range, made)) }
        }
        var out = text
        for (range, made) in edits.sorted(by: { $0.0.lowerBound > $1.0.lowerBound }) { out.replaceSubrange(range, with: made) }
        return out
    }

    // What the page shows for an id: its name and kind, a Markdown file's text (its links as above), a PDF's page count.
    // nil: no such id in this chat, or the chat may no longer show the file (the page is not told which).
    public static func info(_ d: Discussion, room: UUID, id: String) -> [String: Any]? {
        guard let (entry, access) = allowed(d, room: room, id: id) else { return nil }
        let name = (entry.path as NSString).lastPathComponent
        switch FileLinks.Kind(entry.path) {
        case .markdown, .text:
            guard let handle = try? FileHandle(forReadingFrom: URL(fileURLWithPath: entry.path)) else { return nil }
            defer { try? handle.close() }
            let data = (try? handle.read(upToCount: 1_000_001)) ?? Data()
            let text = String(decoding: data.prefix(1_000_000), as: UTF8.self)
            let kind = FileLinks.Kind(entry.path) == .markdown ? "md" : "text"
            return ["name": name, "kind": kind, "cut": data.count > 1_000_000,
                    "text": kind == "md" ? phoneText(text, room: room, access: access, base: URL(fileURLWithPath: entry.path).deletingLastPathComponent()) : text]
        case .image: return ["name": name, "kind": "image"]
        case .pdf:
            guard let pdf = PDFDocument(url: URL(fileURLWithPath: entry.path)) else { return nil }
            return ["name": name, "kind": "pdf", "pages": pdf.pageCount]
        default: return ["name": name, "kind": "other"]
        }
    }

    // A picture's bytes (PNG for kinds a phone may not show), or one PDF page drawn as PNG (`page` from 1).
    public static func data(_ d: Discussion, room: UUID, id: String, page: Int?) -> (type: String, body: Data)? {
        guard let (entry, _) = allowed(d, room: room, id: id) else { return nil }
        let url = URL(fileURLWithPath: entry.path)
        switch FileLinks.Kind(entry.path) {
        case .image:
            let ext = url.pathExtension.lowercased()
            let types = ["png": "image/png", "jpg": "image/jpeg", "jpeg": "image/jpeg", "gif": "image/gif", "webp": "image/webp"]
            if let type = types[ext], let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size < 40_000_000,
               let body = try? Data(contentsOf: url) { return (type, body) }
            guard let image = NSImage(contentsOf: url), let png = png(image) else { return nil }
            return ("image/png", png)
        case .pdf:
            guard let page, page >= 1, let pdf = PDFDocument(url: url), let sheet = pdf.page(at: page - 1) else { return nil }
            let box = sheet.bounds(for: .mediaBox)
            let scale = min(3, 1100 / max(box.width, 1))
            let drawn = sheet.thumbnail(of: NSSize(width: box.width * scale, height: box.height * scale), for: .mediaBox)
            return png(drawn).map { ("image/png", $0) }
        default:
            return nil
        }
    }

    private static func allowed(_ d: Discussion, room: UUID, id: String) -> (Entry, Conversation)? {
        guard let entry = entry(id), entry.room == room, let access = d.conversations.first(where: { $0.id == entry.access }),
              FileAccess.check(entry.path, roots: FileAccess.roots(access)) == .allowed(entry.path) else { return nil }
        return (entry, access)
    }

    private static func png(_ image: NSImage) -> Data? {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        return NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:])
    }
}
