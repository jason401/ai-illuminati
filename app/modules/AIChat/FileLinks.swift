import Cocoa
import Darwin
import SwiftUI
import AIChatRecords
import AILocalization
import AIProjects

// Local files named in answers (docs/… in file-links-plan.md): a Markdown link to a path or a file:// URL, or a bare
// absolute path in plain text, is drawn as a blue link with its kind ("MD", "PDF"); a click opens it as a tab of the
// right panel (FileViewer.swift) when it lies in the chat's own folder or its project's folders, else asks first.
enum FileLinks {
    // What a file is drawn as, from its extension (the content is never sniffed to choose a viewer).
    enum Kind: Equatable {
        case markdown, image, pdf, html, csv, text, other

        init(_ path: String) {
            let ext = (path as NSString).pathExtension.lowercased()
            switch ext {
            case "md", "markdown", "mdown": self = .markdown
            case "png", "jpg", "jpeg", "gif", "heic", "webp", "tif", "tiff", "bmp": self = .image
            case "pdf": self = .pdf
            case "html", "htm": self = .html
            case "csv", "tsv": self = .csv
            case _ where FileLinks.textExtensions.contains(ext): self = .text
            default: self = .other
            }
        }

        var icon: String {
            switch self {
            case .markdown: return "doc.richtext"
            case .image: return "photo"
            case .pdf: return "doc.text"
            case .html: return "globe"
            case .csv: return "tablecells"
            case .text: return "doc.plaintext"
            case .other: return "doc"
            }
        }
    }

    static let textExtensions: Set<String> = ["txt", "text", "log", "swift", "py", "js", "ts", "tsx", "jsx", "json", "yaml", "yml", "toml",
                                              "sh", "zsh", "bash", "c", "h", "m", "mm", "cpp", "hpp", "cc", "java", "kt", "go", "rs", "rb",
                                              "php", "css", "scss", "sql", "xml", "plist", "ini", "cfg", "conf", "tex", "bib", "r", "jl",
                                              "lua", "pl", "ipynb", "svg", "gitignore", "env", "mat", "m4"]

    // The small tag after a link: MD, PDF, PNG… (JPEG as JPG); nothing for a path without an extension.
    static func badge(_ path: String) -> String? {
        let ext = (path as NSString).pathExtension
        guard !ext.isEmpty, ext.count <= 5 else { return nil }
        switch ext.lowercased() {
        case "jpeg": return "JPG"
        case "markdown", "mdown": return "MD"
        case "htm": return "HTML"
        default: return ext.uppercased()
        }
    }

    // The local path a link points to: file:// on this Mac, an absolute or ~ path, or (with `base`, a document's folder)
    // a relative one. Web links and other schemes are not files.
    static func local(_ url: URL, base: URL? = nil) -> String? {
        switch url.scheme?.lowercased() {
        case "file":
            guard url.host == nil || url.host == "" || url.host == "localhost" else { return nil }
            return url.path.isEmpty ? nil : url.path
        case nil:
            let path = url.path
            if path.hasPrefix("/") { return path }
            if path.hasPrefix("~/") { return (path as NSString).expandingTildeInPath }
            guard let base, !path.isEmpty else { return nil }
            return base.appendingPathComponent(path).standardizedFileURL.path
        default:
            return nil
        }
    }

    // The link a file path becomes in the drawn text, its #fragment kept (a heading in the document).
    static func url(_ path: String, fragment: String? = nil) -> URL {
        var parts = URLComponents(url: URL(fileURLWithPath: path), resolvingAgainstBaseURL: false)
        parts?.fragment = fragment
        return parts?.url ?? URL(fileURLWithPath: path)
    }

    // Bare absolute paths in plain text: /… or ~/… after a space, line start or an opening bracket, ending in a short
    // ASCII extension. Spaces end a bare path (a path with spaces needs a Markdown link); trailing punctuation and Korean
    // particles after the extension ("…/plan.md에") are not part of it.
    // A path with spaces (a chat's folder is in "Application Support") counts only when it runs to the end of its line and
    // the file is there.
    static func barePaths(_ text: String) -> [Range<String.Index>] {
        let ns = text as NSString
        var found = plainPaths(text)
        for match in lineEndPath.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            guard let range = Range(match.range(at: 1), in: text), text[range].contains(" "),
                  FileManager.default.fileExists(atPath: (String(text[range]) as NSString).expandingTildeInPath) else { continue }
            found.removeAll { $0.overlaps(range) }
            found.append(range)
        }
        return found.sorted { $0.lowerBound < $1.lowerBound }
    }
    private static let lineEndPath = try! NSRegularExpression(pattern: #"(?m)(?:^|(?<=[\s(\[“‘]))(~?/[^\n<>()\[\]`"'*|]*?\.[A-Za-z0-9]{1,8})[.,;:!?)]*[ \t]*$"#)

    private static func plainPaths(_ text: String) -> [Range<String.Index>] {
        let ns = text as NSString
        return barePath.matches(in: text, range: NSRange(location: 0, length: ns.length)).compactMap { match in
            guard var range = Range(match.range(at: 1), in: text) else { return nil }
            var found = String(text[range])
            while let last = found.last, !(last.isASCII && (last.isLetter || last.isNumber)) {
                found.removeLast(); range = range.lowerBound..<text.index(before: range.upperBound)
            }
            let name = (found as NSString).lastPathComponent
            let ext = (name as NSString).pathExtension
            guard !ext.isEmpty, ext.count <= 8, ext.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }),
                  name.count > ext.count + 1, found.dropFirst().contains("/") || found.hasPrefix("~/") else { return nil }
            return range
        }
    }
    private static let barePath = try! NSRegularExpression(pattern: #"(?:^|(?<=[\s(\[“‘]))(~?/[^\s<>()\[\]`"'*|]+)"#)

    // [title](/a path/with spaces.md) as AIs often write it (Markdown wants < > around a path with spaces): given its
    // < >, so it is a link. Only an absolute, ~ or file:// path ending in an extension right before ")", outside code.
    static func angled(_ text: String) -> String {
        guard text.contains("](") else { return text }
        let ns = text as NSString
        let code = Pictures.codeFences(in: text)
        var out = text
        for match in spacedLink.matches(in: text, range: NSRange(location: 0, length: ns.length)).reversed() {
            guard let range = Range(match.range(at: 1), in: text), !code.contains(where: { $0.overlaps(range) }),
                  let inOut = Range(match.range(at: 1), in: out) else { continue }
            out.replaceSubrange(inOut, with: "<" + text[range] + ">")
        }
        return out
    }
    private static let spacedLink = try! NSRegularExpression(pattern: #"(?<!!)\[[^\]\n]*\]\(((?:/|~/|file://)[^<>\[\]()\n]*? [^<>\[\]()\n]*?\.[A-Za-z0-9]{1,8})\)"#)

    // The parsed inline text with its local links made file:// (and relative ones resolved against `base`), bare paths
    // made links, and each local link followed by its kind. Code spans and web links stay as they were.
    static func decorate(_ parsed: AttributedString, base: URL?) -> AttributedString {
        var text = parsed
        var edits: [(range: Range<AttributedString.Index>, url: URL, badge: String?)] = []
        // One link may span several runs (bold inside it): the runs with the same link, one after another, are one.
        var pending: (range: Range<AttributedString.Index>, link: URL)?
        func flush() {
            if let p = pending, let path = local(p.link, base: base) { edits.append((p.range, url(path, fragment: p.link.fragment), badge(path))) }
            pending = nil
        }
        for run in text.runs {
            if let link = run.link {
                if let p = pending, p.link == link, p.range.upperBound == run.range.lowerBound { pending = (p.range.lowerBound..<run.range.upperBound, link) }
                else { flush(); pending = (run.range, link) }
                continue
            }
            flush()
            guard run.inlinePresentationIntent?.contains(.code) != true else { continue }
            let piece = String(text.characters[run.range])
            for found in barePaths(piece) {
                let path = (String(piece[found]) as NSString).expandingTildeInPath
                let start = text.characters.index(run.range.lowerBound, offsetBy: piece.distance(from: piece.startIndex, to: found.lowerBound))
                let stop = text.characters.index(start, offsetBy: piece.distance(from: found.lowerBound, to: found.upperBound))
                edits.append((start..<stop, url(path), badge(path)))
            }
        }
        flush()
        for edit in edits.reversed() {
            text[edit.range].link = edit.url
            guard let badge = edit.badge else { continue }
            var tag = AttributedString("\u{00A0}" + badge)
            tag.link = edit.url
            tag.inlinePresentationIntent = .code
            tag.font = .system(size: 9.5, weight: .semibold, design: .monospaced)
            tag.foregroundColor = .secondary
            text.insert(tag, at: edit.range.upperBound)
        }
        return text
    }

    // The files a text links to (each once, in order): what the phone may ask for (RemoteFiles).
    static func paths(in text: String, base: URL? = nil) -> [String] {
        var seen: [String] = []
        for block in ChatMarkdown.blocks(text) {
            let pieces: [String]
            switch block {
            case .text(let body), .heading(_, let body): pieces = [body]
            case .table(let header, let rows): pieces = header + rows.flatMap { $0 }
            default: pieces = []
            }
            for piece in pieces {
                for run in ChatMarkdown.inline(piece, base: base).runs {
                    if let link = run.link, link.isFileURL, !seen.contains(link.path) { seen.append(link.path) }
                }
            }
        }
        return seen
    }

    // How AIs are asked to name what they saved (Solo, with the copy rule): a link the chat opens on the right.
    static let answerRule = """
        File links: for each finished file you saved for the user (a report, plan, mockup, table or document), put one Markdown link \
        in your reply, outside code blocks, with a short title and its full path in angle brackets: [Plan](</full/path/plan.md>). \
        The user opens it beside the chat. A picture you show keeps its image line.
        """
    static let reportRule = "Report each finished file as a link with its full path: [short title](</full/path>)."

    // Before a file outside the allowed folders opens: the user sees where it is and picks Finder or its app.
    // Tests replace it (no alert).
    static var outside: (String) -> Void = { path in
        let alert = NSAlert()
        alert.messageText = L("이 파일은 채팅 폴더나 프로젝트 폴더 밖에 있어요", "This file is outside the chat's and project's folders")
        alert.informativeText = path + "\n\n" + L("앱 안에서는 열지 않았어요. Finder에서 확인하거나 다른 앱으로 열 수 있어요.",
                                                  "It was not opened in the app. You can check it in Finder or open it in its app.")
        alert.addButton(withTitle: L("Finder에서 보기", "Show in Finder"))
        alert.addButton(withTitle: L("기본 앱으로 열기", "Open in its app"))
        alert.addButton(withTitle: L("취소", "Cancel"))
        switch alert.runModal() {
        case .alertFirstButtonReturn: NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
        case .alertSecondButtonReturn: NSWorkspace.shared.open(URL(fileURLWithPath: path))
        default: break
        }
    }
    static var missing: (String) -> Void = { path in
        let alert = NSAlert()
        alert.messageText = L("파일을 찾을 수 없어요", "File not found")
        alert.informativeText = path
        alert.runModal()
    }
}

// Which files a chat may show in the app: those inside its own folder (a blank room's: its coordinator chat's, where
// the agents save), the folders and files linked to it, and its project's folder and Project info folders. Checked
// on the real path (links followed, .. removed) against each root's real path, one whole path component at a time.
enum FileAccess {
    // The folder the chat's Files tab lists and its AIs save into.
    static func folder(_ chat: Conversation) -> URL {
        ChatFolders.folder(chat.openRoom?.coordinator ?? chat.id)
    }

    static func roots(_ chat: Conversation) -> [String] {
        var roots = [folder(chat).path, ChatFolders.folder(chat.id).path]
        for root in chat.workspace?.roots ?? [] { roots.append(root.path) }
        if let project = chat.workspace?.project {
            if !project.isFolderless { roots.append(project.root) }
            roots += ProjectInfoStore.shared.activeFolders(SidebarProjects.key(project)).map(\.path)
        }
        var seen = Set<String>()
        return roots.filter { seen.insert($0).inserted }
    }

    enum Check: Equatable {
        case allowed(String)   // the real path
        case outside(String)
        case missing(String)
        case folder(String)
    }

    static func check(_ path: String, roots: [String]) -> Check {
        let written = (path as NSString).expandingTildeInPath
        guard let real = realPath(written) else { return .missing(written) }
        var info = stat()
        guard lstat(real, &info) == 0 else { return .missing(written) }
        if info.st_mode & S_IFMT == S_IFDIR { return .folder(real) }
        // Only plain files: no devices, pipes or sockets.
        guard info.st_mode & S_IFMT == S_IFREG else { return .outside(written) }
        for root in roots {
            guard let top = realPath(root) else { continue }
            if real == top || real.hasPrefix(top.hasSuffix("/") ? top : top + "/") { return .allowed(real) }
        }
        return .outside(real)
    }

    // The chat's pictures (ChatStore's <chat>.assets), real path.
    static func pictures(_ room: UUID) -> String {
        let folder = URL(fileURLWithPath: ChatStore.dir).appendingPathComponent(room.uuidString + ".assets").path
        return realPath(folder) ?? folder
    }

    static func realPath(_ path: String) -> String? {
        guard let resolved = Darwin.realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }
}

// A file open in the right panel: the chat it was opened in and its real path (two links to one file are one tab).
struct FileTab: Hashable {
    let room: UUID
    let path: String
    var picture = false   // the chat's own copy of a picture (its .assets), opened by the picture, never by a link
    var name: String { (path as NSString).lastPathComponent }
}

// Opening files as right-panel tabs (the chat window's state in ChatNavigation, the rules in FileAccess).
enum FileTabs {
    // A link in an answer, a button or the Files list: the file's tab in front (made if new) in the panel, opened from
    // its rail when folded; outside the chat's folders it asks first, a folder shows in Finder.
    static func open(_ path: String, in d: Discussion) {
        let roots = d.showingChat ? FileAccess.roots(d.current) : []
        switch FileAccess.check(path, roots: roots) {
        case .allowed(let real): show(FileTab(room: d.currentID, path: real), in: d)
        case .outside(let real): FileLinks.outside(real)
        case .missing(let written): FileLinks.missing(written)
        case .folder(let real): NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: real)])
        }
    }

    // "패널에서 보기" on a picture in the chat: its own copy, by the picture (the pictures folder is not open to links).
    static func openPicture(_ item: ChatImage, in d: Discussion) {
        guard d.showingChat, item.conversationID == d.currentID, let real = FileAccess.realPath(item.url.path),
              real.hasPrefix(FileAccess.pictures(d.currentID) + "/") else { return }
        show(FileTab(room: d.currentID, path: real, picture: true), in: d)
    }

    private static func show(_ tab: FileTab, in d: Discussion) {
        // A second click can target the image tab already in front, without a new view appearing.
        if tab.picture || FileLinks.Kind(tab.path) == .image { ReplyFocus.release(in: tab.room) }
        if !d.navigation.fileTabs.contains(tab) { d.navigation.fileTabs.append(tab) }
        d.navigation.showTab(.file(tab))
        d.widenForPanel()
    }

    // What a file tab may still show: its chat's folders now (a folder unlinked since closes what it showed).
    static func allowed(_ tab: FileTab, in d: Discussion) -> Bool {
        guard let chat = d.conversations.first(where: { $0.id == tab.room }) else { return false }
        if tab.picture { return FileAccess.realPath(tab.path) == tab.path && tab.path.hasPrefix(FileAccess.pictures(tab.room) + "/") }
        return FileAccess.check(tab.path, roots: FileAccess.roots(chat)) == .allowed(tab.path)
    }
}
