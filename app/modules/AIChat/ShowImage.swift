import Foundation
import AIAccounts
import AIChatRecords
import AILocalization
import AIWorkspace

// show_image: an AI shows an image file from its folders (a plot, a slide preview, a mockup) in its reply. The app
// checks the file at once (inside the chat folder or the answer's folders, at most 25 MB, really an image) and says why
// when it cannot, so the AI can fix the path; a good one waits here until the reply ends, when Pictures.harvest copies
// it into the chat at the marker the AI wrote (else at the end). Pictures are numbered only then, so answers running at
// the same time never share a number; files of an answer that stopped are dropped by the next one of that AI (take).
// Markdown ![name](path) stays as the fallback for AIs without the tool.
public final class PictureLink: ToolProvider {
    public static let shared = PictureLink()
    static let perAnswer = 20

    private struct Waiting {
        let room: UUID
        let asker: String
        let shown: Pictures.Shown
        var at: Date
    }
    private let lock = NSLock()
    private var waiting: [Waiting] = []
    private var count = 0

    public var active: Bool { true }
    public func tools() -> [[String: Any]] { [] }
    // Only an AI answering the chat (not one asked by another AI, whose reply the chat never shows).
    public func tools(context: ToolContext) -> [[String: Any]] {
        guard context.asker != nil, context.origin == .member else { return [] }
        return [["name": "show_image",
                 "description": "Show an image file from your folders (PNG, JPEG, GIF, WebP, HEIC…, at most 25 MB) in your reply, e.g. a plot or slide preview you made. Returns a marker: write it on its own line where the picture belongs. A file that cannot be shown returns why.",
                 "inputSchema": ["type": "object", "properties": ["path": ["type": "string", "description": "Absolute path, or relative to the chat folder or one of your folders"]],
                                 "required": ["path"], "additionalProperties": false]]]
    }

    public func call(_ name: String, _ arguments: [String: Any], context: ToolContext) -> [String: Any] {
        guard name == "show_image", let asker = context.asker?.id else { return toolFailure("Unknown tool: " + name) }
        let written = (arguments["path"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !written.isEmpty else { return toolFailure("Give the image file's path.") }
        switch Pictures.imageFile(written, folders: Discussion.pictureFolders(context.room, roots: context.roots)) {
        case .web:
            return toolFailure("Only image files in your folders can be shown. Save the picture into the chat folder first, then show that file.")
        case .refused(let file, let why):
            return toolFailure("Cannot show \(file): \(why). Check the path (absolute, or relative to the chat folder or one of your folders).")
        case .image(_, let url):
            lock.lock(); defer { lock.unlock() }
            let now = Date()
            waiting.removeAll { now.timeIntervalSince($0.at) > 3 * 3600 }
            let mine = waiting.filter { $0.room == context.room && $0.asker == asker }
            if let k = waiting.firstIndex(where: { $0.room == context.room && $0.asker == asker && $0.shown.path == url.path }) {
                waiting[k].at = now   // shown again in a later reply: it belongs to this one
                let same = waiting[k]
                return ["content": [["type": "text", "text": "Already shown. Write \(same.shown.marker) on its own line where the picture belongs."]], "isError": false]
            }
            guard mine.count < Self.perAnswer else { return toolFailure("At most \(Self.perAnswer) pictures per reply.") }
            count += 1
            let marker = "[[image \(count)]]"
            waiting.append(Waiting(room: context.room, asker: asker, shown: Pictures.Shown(marker: marker, path: url.path), at: now))
            return ["content": [["type": "text", "text": "Ready: \(url.lastPathComponent). Write \(marker) on its own line in your reply where the picture belongs; the app puts the picture there (without the marker it goes at the end)."]],
                    "isError": false]
        }
    }

    // The files `asker` showed in `room` since its reply started, in order. Older ones (a reply that stopped) are dropped.
    func take(room: UUID, asker: String, since: Date) -> [Pictures.Shown] {
        lock.lock(); defer { lock.unlock() }
        let mine = waiting.filter { $0.room == room && $0.asker == asker }
        waiting.removeAll { $0.room == room && $0.asker == asker }
        return mine.filter { $0.at >= since.addingTimeInterval(-1) }.map(\.shown)
    }
}
