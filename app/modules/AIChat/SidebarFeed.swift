import Foundation
import Combine
import AIAccounts
import AIProjects
import AIWorkspace

// The host Discussion publishes on main, before the write. Read it once after the burst of writes.
final class SidebarFeed: ObservableObject {
    @Published private(set) var state: SidebarState
    private var observation: AnyCancellable?
    private var scheduled = false

    init(_ discussion: Discussion, summarize: @escaping (Discussion) -> SidebarState = SidebarState.init) {
        state = SidebarCount.summarized { summarize(discussion) }
        observation = discussion.objectWillChange.merge(with: ProjectCenter.shared.objectWillChange)
            .sink { [weak self, weak discussion] in
                guard let self, !self.scheduled else { return }
                self.scheduled = true
                DispatchQueue.main.async { [weak self, weak discussion] in
                    guard let self, let discussion else { return }
                    self.scheduled = false
                    let next = SidebarCount.summarized { summarize(discussion) }
                    if next != self.state { self.state = next; SidebarCount.changes += 1 }
                }
            }
    }
}

// How often the sidebar redraws, for docs/aichat-split-measure.md (tools/tests/sidebar_redraws.sh). Always only integer
// increments on main; timing and the totals printed at exit only in DEBUG or with AI_ILLUMINATI_SIDEBAR_COUNT=1.
enum SidebarCount {
    #if DEBUG
    static let on = true
    #else
    static let on = ProcessInfo.processInfo.environment["AI_ILLUMINATI_SIDEBAR_COUNT"] == "1"
    #endif
    static var chatView = 0, body = 0, list = 0, summaries = 0, changes = 0, hovers = 0
    static var listNanos: UInt64 = 0, summaryNanos: UInt64 = 0
    static weak var rowHover: SidebarRowHover?   // the newest sidebar's, when on: the harness moves the pointer through it
    static var report: String {
        "sidebar-count chatView=\(chatView) body=\(body) list=\(list) listNanos=\(listNanos) summaries=\(summaries) summaryNanos=\(summaryNanos) changes=\(changes) hovers=\(hovers)"
    }
    // ChatSidebar's list, timed only when on: the view tree it builds, not the rows' own bodies, layout or drawing.
    static func timed<V>(_ build: () -> V) -> V {
        list += 1
        return on ? measure(build, into: &listNanos) : build()
    }
    static func summarized(_ make: () -> SidebarState) -> SidebarState {
        summaries += 1
        return on ? measure(make, into: &summaryNanos) : make()
    }
    private static func measure<V>(_ run: () -> V, into nanos: inout UInt64) -> V {
        if !printsAtExit { printsAtExit = true; atexit { FileHandle.standardError.write(Data((SidebarCount.report + "\n").utf8)) } }
        let start = DispatchTime.now().uptimeNanoseconds
        defer { nanos += DispatchTime.now().uptimeNanoseconds - start }
        return run()
    }
    private static var printsAtExit = false
}

// Holds the feed under ChatView's @StateObject without subscribing ChatView to it (like SidebarRowHoverOwner).
final class SidebarFeedOwner: ObservableObject {
    let feed: SidebarFeed
    init(_ discussion: Discussion) { feed = SidebarFeed(discussion) }
}

// Keep the inputs to the sidebar's labels, badges, menus and ordering. No conversation or turn snapshots.
struct SidebarState: Equatable {
    struct Row: Equatable, Identifiable {
        let id: UUID
        let title: String
        let pinned: Bool
        let project: ProjectBinding?
        let hasContent: Bool
        let turnCount: Int
        let enterpriseLock: EnterpriseLock?
        let shareToDevices: Bool
        let mode: Int
        let updatedMinute: Int
        let answering: Account.Provider?
        let unreadAt: Date?
        let waitingForInput, failed, jobFailed, waitingForApproval: Bool
        let splitBadge: SplitBadge?
        let stoppedSplits: Int
        let children: Children
    }

    struct Child: Equatable {
        enum Kind: Equatable {
            case meeting
            case sub(Int, goal: String?, name: String?, state: Split.State?, started: Date?, live: Bool)
            case agent(type: String?, description: String?, failed: Bool, ended: Bool, tool: String?)
        }
        let id: UUID
        let title: String
        let createdAt: Date
        let enterpriseLock: EnterpriseLock?
        let working: Bool
        let kind: Kind
    }

    struct Children: Equatable {
        var items: [Child] = []
        var subs = 0, meetings = 0, agents = 0, working = 0
        var hasOpenSplit = false

        mutating func add(_ room: Conversation, in d: Discussion) {
            let active = d.childWorking(room)
            let kind: Child.Kind
            if let link = room.agentOf {
                agents += 1
                kind = .agent(type: link.type, description: link.description, failed: link.failed == true,
                              ended: link.endedAt != nil, tool: active ? link.lastTool : nil)
            } else if let link = room.subOf {
                subs += 1
                let part = d.part(link)
                kind = .sub(link.n, goal: part?.goal, name: part?.name, state: part?.state, started: part?.started, live: part?.live == true)
            } else {
                meetings += 1
                kind = .meeting
            }
            if active { working += 1 }
            items.append(Child(id: room.id, title: room.title, createdAt: room.createdAt,
                               enterpriseLock: room.enterpriseLock, working: active, kind: kind))
        }
    }

    let rows: [Row]
    let newestIDs, workingIDs: [UUID]
    let currentID: UUID
    let currentParent, openTodoChat: UUID?
    let remoteID, boardProject, viewingSpace: String?
    let viewingBoard, viewingAssistant, inboxShown: Bool
    let sidebarSearching: Bool
    let sidebarSearch: String
    let searchSide: ChatSearch.SideFilter
    let searchKind: ChatSearch.KindFilter
    let running, importingMaterials, stoppingJobsForDeletion: Bool
    let runningRooms, stoppingRooms, runningTodoRooms: Set<UUID>
    let childrenOpen, childrenClosed, meetingsAll: Set<UUID>

    init(_ d: Discussion) {
        currentID = d.currentID
        currentParent = d.current.meetingOf?.room
        openTodoChat = d.openTodoChat
        remoteID = d.viewingRemote?.chat.id
        boardProject = d.boardProject
        viewingSpace = d.navigation.viewingSpace
        viewingBoard = d.viewingBoard
        viewingAssistant = d.viewingAssistant
        inboxShown = d.navigation.inboxShown
        sidebarSearching = d.navigation.sidebarSearching
        sidebarSearch = d.navigation.sidebarSearch
        searchSide = d.navigation.searchSide
        searchKind = d.navigation.searchKind
        running = d.running
        importingMaterials = d.importingMaterials
        stoppingJobsForDeletion = d.stoppingJobsForDeletion
        runningRooms = d.runningRooms
        stoppingRooms = d.stoppingRooms
        runningTodoRooms = d.runningTodoRooms
        childrenOpen = d.navigation.childrenOpen
        childrenClosed = d.navigation.childrenClosed
        meetingsAll = d.navigation.meetingsAll

        // Same stable partition as listedConversations, indexing all children in the same pass.
        let chats = d.conversations
        var pinned: [Int] = [], rest: [Int] = []
        var families: [UUID: Children] = [:]
        var newest: [(id: UUID, date: Date)] = [], working: [(id: UUID, date: Date)] = []
        for i in chats.indices {
            let chat = chats[i]
            if let parent = chat.meetingOf?.room {
                families[parent, default: Children()].add(chat, in: d)
                continue
            }
            if chat.pinned == true { pinned.append(i) } else { rest.append(i) }
            if chat.hasContent { newest.append((chat.id, chat.updatedAt)) }
            if runningRooms.contains(chat.id) { working.append((chat.id, chat.turns.last?.askedAt ?? chat.updatedAt)) }
        }
        // Preserve reorders within a minute without publishing every timestamp change.
        newestIDs = newest.sorted { $0.date != $1.date ? $0.date > $1.date : $0.id.uuidString < $1.id.uuidString }.map(\.id)
        workingIDs = working.sorted { $0.date != $1.date ? $0.date < $1.date : $0.id.uuidString < $1.id.uuidString }.map(\.id)

        let requests = ProjectCenter.shared.requests
        let approvals = Set(requests.map(\.room))
        var waiting = Set<UUID>()
        for request in requests {
            if let main = d.splitPlans[request.id]?.room { waiting.insert(main) }
            if let main = d.subLink(request.room)?.room { waiting.insert(main) }
        }
        let unread = d.unreadRooms
        let modes = Discussion.availableModes
        rows = (pinned + rest).map { i in
            let chat = chats[i], id = chat.id
            let active = d.runningRooms.contains(id)
            var children = families[id] ?? Children()
            let splits = d.splitRecords[id] ?? []
            children.hasOpenSplit = splits.contains { !$0.closed }
            // In normal use only plain chat is available. Avoid a linear room lookup per menu.
            let mode = modes.count == 1 ? modes[0] : d.configuration(of: id).mode
            return Row(id: id, title: chat.title, pinned: chat.pinned == true, project: chat.workspace?.project,
                       hasContent: chat.hasContent, turnCount: chat.turns.count, enterpriseLock: chat.enterpriseLock,
                       shareToDevices: chat.shareToDevices == true, mode: mode,
                       updatedMinute: Int(floor(chat.updatedAt.timeIntervalSince1970 / 60)),
                       answering: active ? Self.answering(chat, in: d) : nil, unreadAt: unread[id],
                       waitingForInput: !active && ChatInputRequest.pending(in: chat) != nil,
                       failed: !active && unread[id] != nil && Inbox.failure(chat, unread: unread) != nil,
                       jobFailed: !active && chat.turns.last?.jobFailures?.isEmpty == false,
                       waitingForApproval: approvals.contains(id),
                       splitBadge: waiting.contains(id) ? .waiting : d.splitBadge(id, requests: []),
                       stoppedSplits: splits.filter(\.stopped).count, children: children)
        }
    }

    // A chat's row is highlighted only while that chat itself is on screen (no board, Space, assistant or other Mac).
    func selected(_ id: UUID) -> Bool {
        id == currentID && remoteID == nil && !viewingBoard && !viewingAssistant && viewingSpace == nil
    }
    // The chat a shortened list keeps in view: the open one, or the chat of the open meeting.
    var listedOpen: UUID? { remoteID == nil && !viewingBoard ? currentParent ?? currentID : nil }
    func row(_ id: UUID) -> Row? { rows.first { $0.id == id } }

    // Same precedence as ChatSidebar.answering. Only the ring color's provider survives.
    private static func answering(_ chat: Conversation, in d: Discussion) -> Account.Provider? {
        guard let turn = chat.turns.last else { return nil }
        if let by = turn.partialBy, let kind = Account.Provider.of(speaker: by) { return kind }
        if let order = turn.answerOrder {
            let accounts = d.model.accounts
            let kinds = Set(order.compactMap { id in accounts.first { $0.id == id }?.provider })
            return kinds.count == 1 ? kinds.first : nil
        }
        return Account.Provider.of(speaker: turn.status) ?? turn.entries.last.flatMap { Account.Provider.of(speaker: $0.speaker) }
    }
}
