import Foundation
import AIAccounts
import AIChatRecords
import AISpaces
import AIWorkspace
import AIProjects

// A chat's own folder and the [Folders] block that tells its AI what it may read and change there.
enum ChatFolders {
    // The chat's own folder, where its AI saves what it writes. Deleted with the chat (ChatStore.delete).
    static func folder(_ room: UUID) -> URL {
        URL(fileURLWithPath: ChatStore.dir).appendingPathComponent("\(room.uuidString).work/files")
    }

    static func listing(_ binding: WorkspaceBinding, shared: [String], project: String? = nil) -> String {
        var lines = ["[Folders]"]
        let info = binding.project.map { ProjectInfoStore.shared.info(SidebarProjects.key($0)) } ?? ProjectInfo()
        let projectPaths = Set(info.folders.map(\.path))
        for root in binding.roots {
            let kind = root.path == SpaceStore.root.path && root.writable == true ? "Spaces folder — the user's Spaces (small apps of this app): change or add them here when asked"
                : root.path == project ? (binding.project?.isDocuments == true ? "linked documents project (no Git) — edit files here; backed up before this answer"
                                                                                    : "linked Git project — edit files here; use the git_* tools for Git")
                : projectPaths.contains(root.path) && root.writable != true ? (root.directory ? "project folder, shared by every chat of this project — read only" : "project file — read only")
                : projectPaths.contains(root.path) && binding.project != nil ? "project folder, shared by every chat of this project — you may read, edit, create and delete files here (backed up before this answer; outside Git, so not committed)"
                : shared.contains(root.path)
                ? (root.writable == true ? "shared folder — you may read, edit, create and delete files here (backed up before this answer)" : "shared folder — read only")
                : root.writable != true ? (root.directory ? "linked folder — read only" : "linked file — read only")
                : root.path == binding.roots.first?.path ? "chat folder — you may create, edit and delete files here"
                : "folder linked to this chat — you may read, edit, create and delete files here (backed up before this answer)"
            lines.append("- \(root.path) (\(kind))")
        }
        // The Spaces folder's files (versions, pictures) are not listed: its Spaces are, by name. Shared folders and the
        // project's read-only folders are named only (the AI searches them when it needs to); project work lists only
        // the project and the chat folder (dropped files).
        let spaces = SpaceStore.root.path + "/", resolved = SpaceStore.root.resolvingSymlinksInPath().path + "/"
        var listed = binding
        listed.roots = binding.roots.enumerated().filter { i, root in
            if let project { return root.path == project || i == 0 && root.writable == true && !shared.contains(root.path) }
            return !shared.contains(root.path) && !(projectPaths.contains(root.path) && root.writable != true) && root.path != SpaceStore.root.path
        }.map(\.element)
        let files = listed.inventory().filter { line in
            let path = line.replacingOccurrences(of: #"^root \d+: "#, with: "", options: .regularExpression)
            return !path.hasPrefix(spaces) && !URL(fileURLWithPath: path).resolvingSymlinksInPath().path.hasPrefix(resolved)
        }
        if binding.roots.contains(where: { $0.path == SpaceStore.root.path && $0.writable == true }) {
            let all = SpaceLibrary.all()
            if !all.isEmpty { lines.append("[Spaces: name — folder]"); lines += all.prefix(40).map { "- \($0.name) — \(spaces)\($0.id)" } }
        }
        lines.append("[Some files, contents not read]")
        lines += files.prefix(150).map { $0.replacingOccurrences(of: #"^root \d+: "#, with: "", options: .regularExpression) }
        if files.count > 150 { lines.append("… \(files.count - 150) more: list or search the folders for the rest.") }
        let links = ProjectInfoStore.linksRule(info)
        if !links.isEmpty { lines.append(links) }
        return lines.joined(separator: "\n")
    }
}

// The chat state kept in the chat folder (.illuminati/state.md, history.md) and the <chat-state> block an answer updates it with.
enum ChatStateFiles {
    // Handing a long chat to another AI: instead of every earlier turn, it gets the chat state (a summary the
    // answering AI keeps up to date, like Claude Code's compaction summary), the last few turns word for word,
    // and the path of a file with every earlier turn. The app's saved chat stays the full record.
    static let stateFrom = 12_000      // characters of chat after which each answer also updates the state
    static let compactFrom = 24_000    // characters of chat after which a new session gets the short version
    static let recentTurns = 3

    static func folder(_ room: UUID) -> URL { ChatFolders.folder(room).appendingPathComponent(".illuminati") }
    static func stateFile(_ room: UUID) -> URL { folder(room).appendingPathComponent("state.md") }
    static func historyFile(_ room: UUID) -> URL { folder(room).appendingPathComponent("history.md") }
    static func load(_ room: UUID) -> String {
        ((try? String(contentsOf: stateFile(room), encoding: .utf8)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }
    static func save(_ text: String, to url: URL) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? text.write(to: url, atomically: true, encoding: .utf8)
    }

    // The reply without its trailing <chat-state> block (also while it is still being written), and the block.
    // A Space's <space-build> (SpaceView.swift) and old <space-patch> blocks are hidden too.
    static func extract(_ text: String) -> (reply: String, state: String?) {
        let text = Peer.taken(text).text   // the <ai-taken> tag after an answer that asked other AIs (Peer.swift)
        guard let open = text.range(of: "<chat-state>", options: .backwards) else {
            // A tag still arriving at the end of a streamed reply ("<chat-st…") is not shown either.
            if let partial = text.range(of: "<chat", options: .backwards), "<chat-state>".hasPrefix(String(text[partial.lowerBound...])) {
                return (SpaceBuilder.split(String(text[..<partial.lowerBound])).reply.trimmingCharacters(in: .whitespacesAndNewlines), nil)
            }
            return (SpaceBuilder.split(text).reply, nil)
        }
        let reply = SpaceBuilder.split(String(text[..<open.lowerBound])).reply.trimmingCharacters(in: .whitespacesAndNewlines)
        var body = String(text[open.upperBound...])
        if let close = body.range(of: "</chat-state>") { body = String(body[..<close.lowerBound]) } else { return (reply, nil) }
        let state = body.trimmingCharacters(in: .whitespacesAndNewlines)
        return (reply, state.isEmpty ? nil : state)
    }

    static func rule(current: String) -> String {
        """
        [Chat state]
        After your reply, add a block the user does not see, updating the chat state below for whichever AI continues
        this chat: <chat-state> … </chat-state>. Sections, in the language of the user: Goal (what the user wants and
        why); User instructions (their requests and decisions, in their own words where it matters); Sources and files
        (what was read, what was written, with paths); Current work (what this reply did); Next steps (only what the
        user asked for). At most 1800 characters; keep what still matters from the current state.
        Current state:
        \(current.isEmpty ? "(none yet)" : current)
        """
    }
}
