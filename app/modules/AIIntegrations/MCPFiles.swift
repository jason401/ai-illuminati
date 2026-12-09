import Foundation
import CryptoKit

// A file an outside MCP tool returns inline as base64 (Drive's download_file_content: {"content": "<base64>", "mimeType",
// "title"}; an MCP embedded resource's "blob") is kept in the chat's own folder and the result names the file instead, so a
// deck exported to PDF or PPTX reaches read_document (pages, slides, pictures) without base64 filling the model's context.
// Only the chat's own folder (PaperFetch.chatFolder); without it the result stays as it came. Small bodies stay inline.
public enum MCPFiles {
    static let minBytes = 16 << 10, maxBytes = 200 << 20
    static let fields = ["content", "data", "blob"]
    static let extensions = ["application/pdf": "pdf", "application/vnd.openxmlformats-officedocument.presentationml.presentation": "pptx",
                             "application/vnd.openxmlformats-officedocument.wordprocessingml.document": "docx",
                             "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet": "xlsx", "text/csv": "csv",
                             "text/plain": "txt", "image/png": "png", "image/jpeg": "jpg", "image/svg+xml": "svg", "application/zip": "zip"]

    public static func keep(_ result: [String: Any], in folder: URL?) -> [String: Any] {
        guard let folder, var content = result["content"] as? [[String: Any]] else { return result }
        var changed = false
        for (i, item) in content.enumerated() {
            if item["type"] as? String == "text", let text = item["text"] as? String, text.count > minBytes,
               let data = text.data(using: .utf8), var object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
               object["mimeType"] is String,   // a file answer names its type; a long number list or prose is no file
               let field = fields.first(where: { ((object[$0] as? String)?.count ?? 0) > minBytes }),
               let saved = save(object[field] as! String, title: object["title"] as? String ?? object["name"] as? String,
                                mime: object["mimeType"] as? String, in: folder) {
                object[field] = nil
                object.merge(saved) { _, new in new }
                if let out = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) {
                    content[i]["text"] = String(decoding: out, as: UTF8.self); changed = true
                }
            } else if item["type"] as? String == "resource", var resource = item["resource"] as? [String: Any],
                      let blob = resource["blob"] as? String, blob.count > minBytes,
                      let saved = save(blob, title: (resource["uri"] as? String).map { URL(string: $0)?.lastPathComponent ?? $0 },
                                       mime: resource["mimeType"] as? String, in: folder) {
                resource["blob"] = nil
                resource.merge(saved) { _, new in new }
                content[i]["resource"] = resource; changed = true
            }
        }
        guard changed else { return result }
        var copy = result
        copy["content"] = content
        return copy
    }

    /// Writes the bytes once as downloads/mcp/<title>-<first 8 of SHA-1>.<ext> (owner only) and says where.
    static func save(_ base64: String, title: String?, mime: String?, in folder: URL) -> [String: Any]? {
        // Strict base64 (only line breaks and spaces dropped): long prose is never mistaken for a file.
        guard let bytes = Data(base64Encoded: base64.filter { !$0.isWhitespace }), bytes.count >= minBytes / 2,
              bytes.count <= maxBytes else { return nil }
        let hash = Insecure.SHA1.hash(data: bytes).map { String(format: "%02x", $0) }.joined().prefix(8)
        var stem = safeName(title ?? "file"), ext = mime.flatMap { extensions[$0.lowercased()] } ?? ""
        let given = (stem as NSString).pathExtension.lowercased()
        if ext.isEmpty || given == ext { ext = given.isEmpty ? "bin" : given; stem = (stem as NSString).deletingPathExtension }
        if stem.isEmpty { stem = "file" }
        let dir = folder.appendingPathComponent("downloads/mcp", isDirectory: true)
        let file = dir.appendingPathComponent("\(stem)-\(hash).\(ext)")
        let manager = FileManager.default
        do {
            try manager.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            // A symlinked downloads, mcp or file would lead outside the chat folder: refuse rather than follow it.
            let inside = folder.resolvingSymlinksInPath().path + "/downloads/mcp"
            guard dir.resolvingSymlinksInPath().path == inside,
                  (try? manager.destinationOfSymbolicLink(atPath: file.path)) == nil else { return nil }
            if (try? Data(contentsOf: file)) != bytes {
                try bytes.write(to: file, options: .atomic)
                try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
            }
        } catch { return nil }
        return ["savedTo": file.path, "bytes": bytes.count,
                "note": "The app saved this file in the chat folder instead of returning base64; open it with read_document or your file tools."]
    }

    /// Letters, digits, spaces, . - _ ( ) only, no leading dot, at most 80 characters: never a path.
    static func safeName(_ raw: String) -> String {
        let kept = raw.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) || " .-_()".unicodeScalars.contains($0) ? Character($0) : "_" }
        var name = String(kept).trimmingCharacters(in: .whitespaces)
        while name.hasPrefix(".") { name.removeFirst() }
        return String(name.prefix(80)).trimmingCharacters(in: .whitespaces)
    }
}
