import Foundation
import AIAccounts
import AILocalization
import AIWorkspace
import AIProjects

// The chat sidebar by project: the chats and TODO chats of one Git repository under one folder (like the
// projects of the desktop apps), and which sections and folders the user folded or pinned.

// One repository in the sidebar. Its worktrees share it (the same git common dir); each chat and TODO keeps
// working in its own root.
public struct ProjectGroup: Identifiable, Equatable {
    public let id: String                     // the repository: ProjectBinding.common (root when unknown)
    public var name: String
    public var bindings: [ProjectBinding]     // every root of it, newest chat first
    public var lists: [UUID]                  // its TODO lists
    public var chats: [Conversation]          // its chats, newest first, each with its meetings under it
    public var todoRooms: [Conversation]      // the chats its TODOs work in
    var pinned: Bool
    var updatedAt: Date
    public static func == (a: ProjectGroup, b: ProjectGroup) -> Bool {
        a.id == b.id && a.name == b.name && a.bindings == b.bindings && a.lists == b.lists && a.pinned == b.pinned
            && a.chats.map(\.id) == b.chats.map(\.id) && a.todoRooms.map(\.id) == b.todoRooms.map(\.id)
    }
}

struct TodoPieceGroup {
    struct Row: Identifiable {
        var id: UUID { chat.id }
        let chat: Conversation
        let state: TodoItem.State
        let number: Int
    }
    let rows: [Row]
    let total: Int
    let finished: Int
}

// A single page for every kind of child, including coordinator steps from earlier work items.
struct SidebarChild: Identifiable {
    var id: UUID { room.id }
    let room: Conversation
    let title: String
    let state: StepState?
    let working: Bool

    init(_ room: Conversation, ledger: Ledger?, working: Bool) {
        self.room = room
        if let id = room.coordinatorAgent?.step, let step = ledger?.stepSummary(id) {
            title = id + " · " + step.title
            state = step.state
        } else {
            title = room.title
            state = nil
        }
        self.working = working || state == .running || state == .review
    }

    static func listed(_ rooms: [Conversation], ledger: Ledger?, working: Set<UUID>, limit: Int, open: UUID?) -> [SidebarChild] {
        let sorted = rooms.map { SidebarChild($0, ledger: ledger, working: working.contains($0.id)) }.sorted {
            if $0.working != $1.working { return $0.working }
            return $0.room.updatedAt > $1.room.updatedAt
        }
        return SidebarFold.listed(sorted, limit: limit, open: open)
    }
}

// A coordinator's blank rooms: the ones with an order running or waiting, or a result nobody has seen yet, stay on top;
// the others fold into one row, newest first.
enum SidebarRooms {
    // Rooms of orders still open, or ended with a result neither the coordinator nor the user (opened) has read.
    // `opened` holds "project#order", as OpenRooms keeps it.
    static func active(_ books: [String: OrderBook], opened: Set<String>) -> Set<UUID> {
        var rooms = Set<UUID>()
        for (project, book) in books {
            for order in book.orders where !order.state.ended || (!order.told && !opened.contains("\(project)#\(order.id)")) { rooms.insert(order.room) }
        }
        return rooms
    }
    // `rooms` minus the finished blank rooms (not active, not the open chat), which come back newest first.
    static func split(_ rooms: [Conversation], active: Set<UUID>, open: UUID?) -> (top: [Conversation], finished: [Conversation]) {
        func isFinished(_ room: Conversation) -> Bool { room.openRoom != nil && !active.contains(room.id) && room.id != open }
        return (rooms.filter { !isFinished($0) }, rooms.filter(isFinished).sorted { $0.updatedAt > $1.updatedAt })
    }
    static func foldKey(_ coordinator: UUID) -> String { "finished-rooms." + coordinator.uuidString }
}

public enum SidebarProjects {
    private static let finishedStates: Set<TodoItem.State> = [.done, .cancelled]

    public static func key(_ project: ProjectBinding) -> String { project.groupKey }
    // One root of one project (two projects may share a folder): what the TODO board's project picker tells apart.
    public static func slot(_ project: ProjectBinding) -> String { project.groupKey + "\n" + project.root }

    // A Git project (code), not a documents or folderless one: its folder gets the branch badge.
    static func isGit(_ group: ProjectGroup) -> Bool { group.bindings.contains { !$0.isDocuments } }

    // "AI Illuminati" for …/AI Illuminati/.git, else the root's folder name.
    static func folderName(_ project: ProjectBinding) -> String {
        if project.isFolderless { return L("새 프로젝트", "New project") }
        let common = project.common as NSString
        if common.lastPathComponent == ".git" { return (common.deletingLastPathComponent as NSString).lastPathComponent }
        return (project.root as NSString).lastPathComponent
    }

    // How a root is named in the project picker: on one project's board by its folder; on the whole board by the
    // project's name, with the folder after it when worktrees of one repository share that name.
    public static func pickerName(_ option: (name: String, binding: ProjectBinding), among options: [(name: String, binding: ProjectBinding)], board: String?) -> String {
        if option.binding.isFolderless { return option.name }
        let folder = (option.binding.root as NSString).lastPathComponent
        guard board == nil else { return folder }
        let shared = options.filter { $0.name == option.name && $0.binding.root != option.binding.root }
        return shared.isEmpty || folder == option.name ? option.name : option.name + " · " + folder
    }

    // Chats with a Git project go under their repository; the rest stay in Pinned and Recents. A project with
    // TODO lists but no chat yet still gets its folder (withLists), so its board is one click away. A name the user
    // gave the folder (names, ProjectInfoStore.names) comes before its TODO list's title and the folder's own name.
    public static func group(_ chats: [Conversation], todo: TodoData, pinned: Set<String>, withLists: Bool = true, names: [String: String] = [:]) -> (projects: [ProjectGroup], loose: [Conversation]) {
        let todoRooms = Set(todo.items.compactMap(\.room))
        var groups: [String: ProjectGroup] = [:]
        var loose: [Conversation] = []
        func add(_ project: ProjectBinding, name: String?, at date: Date) {
            let id = key(project)
            var g = groups[id] ?? ProjectGroup(id: id, name: name ?? folderName(project), bindings: [], lists: [], chats: [], todoRooms: [],
                                               pinned: pinned.contains(id), updatedAt: .distantPast)
            if let name, !name.isEmpty { g.name = name }
            if !g.bindings.contains(where: { $0.root == project.root }) { g.bindings.append(project) }
            g.updatedAt = max(g.updatedAt, date)
            groups[id] = g
        }
        for chat in chats.sorted(by: newerFirst) {
            guard let project = chat.workspace?.project else { loose.append(chat); continue }
            add(project, name: nil, at: chat.updatedAt)
            if todoRooms.contains(chat.id) { groups[key(project)]!.todoRooms.append(chat) } else { groups[key(project)]!.chats.append(chat) }
        }
        for list in todo.lists {
            guard let project = list.project, withLists || groups[key(project)] != nil else { continue }
            let latest = todo.items.filter { $0.listID == list.id }.map(\.updatedAt).max() ?? .distantPast
            add(project, name: list.title, at: latest)
            groups[key(project)]!.lists.append(list.id)
        }
        for (id, name) in names where groups[id] != nil { groups[id]!.name = name }
        // A project's coordinator chat stays first in its project (its agent chats fold under it).
        for id in groups.keys where groups[id]!.chats.contains(where: { $0.coordinatorOf != nil }) {
            let chats = groups[id]!.chats
            groups[id]!.chats = chats.filter { $0.coordinatorOf != nil } + chats.filter { $0.coordinatorOf == nil }
        }
        let projects = groups.values.sorted { a, b in
            if a.pinned != b.pinned { return a.pinned }
            if a.updatedAt != b.updatedAt { return a.updatedAt > b.updatedAt }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending || (a.name == b.name && a.id < b.id)
        }
        let pinnedFirst = loose.filter { $0.pinned == true } + loose.filter { $0.pinned != true }
        return (projects, pinnedFirst)
    }

    // Pinned at the top links to pinned chats, newest first. Each stays in Recents or its project's paged list.
    static func pinned(_ grouped: (projects: [ProjectGroup], loose: [Conversation])) -> [Conversation] {
        (grouped.loose + grouped.projects.flatMap(\.chats)).filter { $0.pinned == true }.sorted(by: newerFirst)
    }

    private static func newerFirst(_ a: Conversation, _ b: Conversation) -> Bool {
        a.updatedAt != b.updatedAt ? a.updatedAt > b.updatedAt : a.id.uuidString < b.id.uuidString
    }

    // A TODO chat is finished only when every TODO linked to it is done or cancelled.
    static func todoRooms(_ rooms: [Conversation], todo: TodoData) -> (going: [Conversation], finished: [Conversation]) {
        var going: [Conversation] = [], finished: [Conversation] = []
        for room in rooms {
            let states = todo.items.filter { $0.room == room.id }.map(\.state)
            if !states.isEmpty && states.allSatisfy(finishedStates.contains) { finished.append(room) } else { going.append(room) }
        }
        return (going, finished)
    }

    static func splitPieces(_ rooms: [Conversation], todo: TodoData)
        -> (top: [Conversation], pieces: [UUID: TodoPieceGroup]) {
        let chats = Dictionary(uniqueKeysWithValues: rooms.map { ($0.id, $0) })
        let linked = todo.items.filter { $0.room.flatMap { chats[$0] } != nil }
        let byItem = Dictionary(uniqueKeysWithValues: linked.compactMap { item in
            item.room.flatMap { chats[$0] }.map { (item.id, $0) }
        })
        var pieces: [UUID: TodoPieceGroup] = [:]
        var nested: Set<UUID> = []
        for item in linked {
            guard let parent = byItem[item.id], let line = todo.splitLine(item), line.isFinish else { continue }
            let planned = line.pieces.filter { !$0.finish }
            let rows = planned.enumerated().compactMap { i, piece -> TodoPieceGroup.Row? in
                guard let chat = byItem[piece.id], chat.id != parent.id else { return nil }
                return TodoPieceGroup.Row(chat: chat, state: piece.state, number: i + 1)
            }
            guard !rows.isEmpty else { continue }
            pieces[parent.id] = TodoPieceGroup(rows: rows, total: planned.count,
                                               finished: planned.filter { finishedStates.contains($0.state) }.count)
            nested.formUnion(rows.map(\.id))
        }
        return (rooms.filter { !nested.contains($0.id) }, pieces)
    }

    // A folder's answering chats come first. The Mac can also lift a finish when one of its nested pieces answers.
    // The board's cleanup uses the individual chats from idle, finished groups.
    static func runningFirst(_ group: ProjectGroup, todo: TodoData, running: Set<UUID>, groupPieces: Bool = false)
        -> (running: [Conversation], going: [Conversation], chats: [Conversation], finished: [Conversation],
            finishedChats: [Conversation], pieces: [UUID: TodoPieceGroup]) {
        let rooms = todoRooms(group.todoRooms, todo: todo)
        let split = groupPieces ? splitPieces(group.todoRooms, todo: todo) : (top: group.todoRooms, pieces: [:])
        let ongoing = Set(rooms.going.map(\.id))
        let active = ongoing.union(split.pieces.filter { $0.value.rows.contains { ongoing.contains($0.id) } }.keys)
        let going = split.top.filter { active.contains($0.id) }
        let finished = split.top.filter { !active.contains($0.id) }
        let answering = running.union(split.pieces.filter { $0.value.rows.contains { running.contains($0.id) } }.keys)
        let lifted = (going + group.chats + finished).filter { answering.contains($0.id) }
        let rest = { (rows: [Conversation]) in rows.filter { !answering.contains($0.id) } }
        let finishedRows = rest(finished)
        let finishedChats = finishedRows.flatMap { room in [room] + (split.pieces[room.id]?.rows.map(\.chat) ?? []) }
        return (lifted, rest(going), rest(group.chats), finishedRows, finishedChats, split.pieces)
    }

    // Search passes in matching rooms. In the project list, keep the finished group containing the open chat.
    static func visibleFinished(_ rooms: [Conversation], pieces: [UUID: TodoPieceGroup], open: UUID?, searching: Bool) -> [Conversation] {
        if searching { return rooms }
        guard let open else { return [] }
        return rooms.filter { $0.id == open || pieces[$0.id]?.rows.contains { $0.id == open } == true }
    }

    static func visiblePieces(_ pieces: TodoPieceGroup, open: UUID?, contextOnly: Bool, expanded: Bool) -> [TodoPieceGroup.Row] {
        if contextOnly { return pieces.rows.filter { $0.id == open } }
        return expanded ? pieces.rows : []
    }

    // Finished TODO chats that may be deleted: every TODO of the chat done or cancelled, not pinned, not protected
    // (running, open, or the parent of the open meeting), and, with a cutoff, nothing in it (the chat, its TODOs'
    // finishing, its meetings) newer than the cutoff. The TODOs stay on the board as the record.
    static func deletable(_ rooms: [Conversation], todo: TodoData, meetings: (UUID) -> [Conversation] = { _ in [] },
                          before cutoff: Date? = nil, protected: Set<UUID> = []) -> [Conversation] {
        return rooms.filter { room in
            let items = todo.items.filter { $0.room == room.id }
            guard !items.isEmpty, items.allSatisfy({ finishedStates.contains($0.state) }), room.pinned != true, !protected.contains(room.id) else { return false }
            guard let cutoff else { return true }
            let last = ([room.updatedAt] + items.map { $0.finishedAt ?? $0.updatedAt } + meetings(room.id).map(\.updatedAt)).max()!
            return last < cutoff
        }
    }
}

// Sidebar folds, project pins and page sizes are kept on this Mac (UserDefaults.app).
public final class SidebarFold: ObservableObject {
    public static let shared = SidebarFold(defaults: .app)
    private let defaults: UserDefaults
    @Published private(set) var folded: Set<String>
    @Published private(set) var pinnedProjects: Set<String>
    @Published private var pieceVisibility: [UUID: Bool] = [:]
    @Published var dropProject: String?             // the project folder a dragged chat is over
    private static let foldedKey = "sidebar.folded", pinnedKey = "sidebar.pinnedProjects", adoptedKey = "sidebar.pinsAdopted"
    // Every long list shows `firstPage` rows and each "Show more" adds `morePage` (Settings → Display → sidebar).
    // The old "sidebar.projectPage" key is simply ignored.
    private static let firstPageKey = "sidebar.firstPage", morePageKey = "sidebar.morePage"
    public static let pageRange = 1...20
    @Published public var firstPage: Int {
        // Lengthened lists start again at the new size.
        didSet { if firstPage != Self.clamped(firstPage) { firstPage = Self.clamped(firstPage) }; defaults.set(firstPage, forKey: Self.firstPageKey); listLimits = [:] }
    }
    @Published public var morePage: Int {
        didSet { if morePage != Self.clamped(morePage) { morePage = Self.clamped(morePage) }; defaults.set(morePage, forKey: Self.morePageKey) }
    }
    private static func clamped(_ page: Int) -> Int { min(max(page, pageRange.lowerBound), pageRange.upperBound) }

    init(defaults: UserDefaults) {
        self.defaults = defaults
        folded = Set(defaults.stringArray(forKey: Self.foldedKey) ?? [])
        pinnedProjects = Set(defaults.stringArray(forKey: Self.pinnedKey) ?? [])
        firstPage = Self.clamped(defaults.object(forKey: Self.firstPageKey) as? Int ?? 3)
        morePage = Self.clamped(defaults.object(forKey: Self.morePageKey) as? Int ?? 5)
    }

    // Long lists start at firstPage and "Show more" adds morePage. Limits reset on restart.
    // A project's own chats share the newest rows, including pins.
    static let projectChatsPrefix = "project-chats."
    @Published private(set) var listLimits: [String: Int] = [:]
    func limit(_ key: String) -> Int { max(listLimits[key] ?? firstPage, firstPage) }
    func showMore(_ key: String) { listLimits[key] = limit(key) + morePage }
    func showLess(_ key: String) { listLimits[key] = nil }

    // The first `limit` rows, plus the open one when it is further down (only it, so "Show less" still shortens).
    static func listed<Row: Identifiable>(_ rows: [Row], limit: Int, open: Row.ID?) -> [Row] {
        rows.enumerated().filter { $0.offset < limit || $0.element.id == open }.map(\.element)
    }
    static func listedChats(_ chats: [Conversation], limit: Int, open: UUID?) -> (rows: [Conversation], total: Int, listed: Int) {
        let rows = Self.listed(chats, limit: limit, open: open)
        return (rows, chats.count, rows.count)
    }

    // The open project has its own place, even when it is among the first folders.
    func listedProjects(_ projects: [ProjectGroup], open: UUID?) -> [ProjectGroup] {
        let count = limit("projects")
        var taken = 0
        return projects.filter { project in
            if let open, project.chats.contains(where: { $0.id == open }) || project.todoRooms.contains(where: { $0.id == open }) {
                return true
            }
            taken += 1
            return taken <= count
        }
    }

    // Running rows fill the first page, even if there are more than fit. Each tap still adds a full page.
    func projectChats(_ key: String, running: [Conversation], rest: [Conversation], open: UUID?) -> [Conversation] {
        let available = limit(key) - min(firstPage, running.count)
        return running + Self.listed(rest, limit: available, open: open)
    }

    func piecesShown(_ parent: UUID, automatically: Bool) -> Bool { pieceVisibility[parent] ?? automatically }
    func togglePieces(_ parent: UUID, automatically: Bool) { pieceVisibility[parent] = !piecesShown(parent, automatically: automatically) }

    public func isFolded(_ key: String) -> Bool { folded.contains(key) }
    // A row that starts closed (finished rooms): its key in the same saved set means it was opened.
    func isOpened(_ key: String) -> Bool { folded.contains(key) }
    func toggle(_ key: String) {
        if folded.contains(key) { folded.remove(key) } else { folded.insert(key) }
        defaults.set(folded.sorted(), forKey: Self.foldedKey)
    }

    func isPinned(_ project: String) -> Bool { pinnedProjects.contains(project) }
    func togglePin(_ project: String) {
        if pinnedProjects.contains(project) { pinnedProjects.remove(project) } else { pinnedProjects.insert(project) }
        defaults.set(pinnedProjects.sorted(), forKey: Self.pinnedKey)
    }

    // A deleted project: its pin and fold are forgotten (a folder linked again starts fresh).
    func forget(_ project: String) {
        pinnedProjects.remove(project); folded.remove("project." + project)
        defaults.set(pinnedProjects.sorted(), forKey: Self.pinnedKey)
        defaults.set(folded.sorted(), forKey: Self.foldedKey)
    }

    // A project that got a new key (its work folder disconnected) keeps its pin and fold.
    func rekey(_ old: String, to new: String) {
        if pinnedProjects.remove(old) != nil { pinnedProjects.insert(new) }
        if folded.remove("project." + old) != nil { folded.insert("project." + new) }
        defaults.set(pinnedProjects.sorted(), forKey: Self.pinnedKey)
        defaults.set(folded.sorted(), forKey: Self.foldedKey)
    }

    // Once, when the sidebar first groups by project: a pinned project chat pins its project's folder (the chat
    // stays pinned too, in Pinned at the top and at the top inside its folder).
    func adoptPins(_ chats: [Conversation]) {
        guard !defaults.bool(forKey: Self.adoptedKey) else { return }
        for chat in chats where chat.pinned == true { if let project = chat.workspace?.project { pinnedProjects.insert(SidebarProjects.key(project)) } }
        defaults.set(pinnedProjects.sorted(), forKey: Self.pinnedKey)
        defaults.set(true, forKey: Self.adoptedKey)
    }
}

extension SidebarProjects {
    // What waits for the user in these lists (the folder's count), like TodoStore.waitingForUser for all.
    static func waiting(_ todo: TodoData, lists: [UUID]) -> Int {
        todo.items.filter { lists.contains($0.listID) && ($0.state == .needsYou || $0.state == .review) }.count
    }
}

extension Discussion {
    private static let closedTodoPanelsKey = "sidebar.closedTodoPanels"

    // The TODO board in place of the chat: one project's (a click on its folder) or every project's. A project's opens
    // on Project info; ChatView opens its TODOs beside it when there is room. `tab: .todo` asks for its whole board.
    public func openBoard(project: String?, tab: BoardTab? = nil) {
        commitComposing()
        if !viewingBoard || boardProject != project { navigation.todoPanelOpened = false }
        viewingRemote = nil; navigation.viewingSpace = nil; boardProject = project; viewingBoard = true
        navigation.boardTab = project == nil ? .todo : tab ?? .info
        // Project info opens on its TODOs (unless closed there before), in front of the chat's tabs.
        if let project, navigation.boardTab == .info, !todoPanelWasClosed(project) { navigation.frontTab(.todos) }
    }
    public func showBoardTab(_ tab: BoardTab) { navigation.boardTab = tab }
    func todoPanelWasClosed(_ project: String) -> Bool {
        UserDefaults.app.stringArray(forKey: Self.closedTodoPanelsKey)?.contains(project) == true
    }

    // Project info's TODOs tab (its closing remembered per project: opened again by hand, it opens by itself again
    // too), or in a project's chat the same tab opened from "+".
    public func showTodoPanel(_ shown: Bool) {
        if showingChat {
            navigation.chatTodos = shown && chatProject != nil
            if navigation.chatTodos { navigation.showTab(.todos) } else { navigation.dropTab(.todos) }
            return
        }
        guard viewingBoard, navigation.boardTab == .info, let project = boardProject else { return }
        let defaults = UserDefaults.app
        var closed = Set(defaults.stringArray(forKey: Self.closedTodoPanelsKey) ?? [])
        if shown {
            if closed.remove(project) != nil { defaults.set(closed.sorted(), forKey: Self.closedTodoPanelsKey) }
            navigation.showTab(.todos)
        } else {
            if closed.insert(project).inserted { defaults.set(closed.sorted(), forKey: Self.closedTodoPanelsKey) }
            navigation.dropTab(.todos)
        }
        navigation.todoPanelOpened = shown
    }

    // The open chat's project (its sidebar parent's for a sub-room), as its title shows it.
    var chatProject: String? {
        WorkingChats.titleProject(current, in: conversations, todo: TodoStore.shared.snapshot, names: ProjectInfoStore.shared.names)?.id
    }
}

// What a project folder shows in place of the chat: Project info (its TODOs in the panel beside it) or its whole TODO board.
public enum BoardTab: String {
    case info, todo
}

// Dragging a chat onto a project folder (or "Move to project" in its menu) links it to that project, like
// "Link folder" does: its other linked files stay, an earlier project's root goes.
extension SidebarProjects {
    static let dragPrefix = "ai-illuminati-chat:"

    // The project's Enterprise lock, if its chats or TODO lists have one (as a new chat in it gets).
    static func lock(of group: ProjectGroup, todo: TodoData) -> EnterpriseLock? {
        (group.chats + group.todoRooms).first { $0.enterpriseLock != nil }?.enterpriseLock
            ?? todo.lists.first { group.lists.contains($0.id) && $0.lock != nil }?.lock
    }

    // A project chat nothing has happened in yet, which the project's new-chat button opens again instead of adding one:
    // no messages, materials, queue or meeting, not answering, not a TODO's chat, not continued from another Mac, locked
    // as a new chat would be.
    static func reusableBlank(_ chat: Conversation, lock: EnterpriseLock?, todoRooms: Set<UUID>, running: Set<UUID>) -> Bool {
        chat.workspace?.project != nil && chat.turns.isEmpty && (chat.documents ?? []).isEmpty && (chat.queued ?? []).isEmpty
            && chat.meetingOf == nil && chat.origin == nil && chat.enterpriseLock == lock
            && !todoRooms.contains(chat.id) && !running.contains(chat.id)
    }
    // An extra blank chat the button may remove: one the user pinned or named is theirs, so it stays.
    static func removableBlank(_ chat: Conversation) -> Bool { chat.pinned != true && ["새 대화", "New chat"].contains(chat.title) }

    // Why this chat cannot go into this project (nil: it can). mode: the chat's mode (project work is plain chat only).
    static func moveRefusal(_ chat: Conversation, into group: ProjectGroup, todo: TodoData, running: Bool, mode: Int) -> String? {
        guard group.bindings.first != nil else { return L("이 프로젝트에는 연결할 폴더가 없어요.", "This project has no folder to link.") }
        if let project = chat.workspace?.project, key(project) == group.id { return L("이미 이 프로젝트에 있어요.", "Already in this project.") }
        if chat.meetingOf != nil { return L("회의 기록은 옮길 수 없어요.", "Meeting records cannot be moved.") }
        if todo.items.contains(where: { $0.room == chat.id }) { return L("TODO 작업방은 그 TODO의 프로젝트에 남아요.", "A TODO chat stays in its TODO's project.") }
        if running { return L("답하는 중에는 옮길 수 없어요. 끝난 뒤 다시 해 주세요.", "Cannot move a chat while it answers. Try again when it is done.") }
        if mode != 0 { return L("프로젝트에는 일반 대화만 넣을 수 있어요.", "Only plain chats can go into a project.") }
        if chat.enterpriseLock?.organization != lock(of: group, todo: todo)?.organization {
            return L("Enterprise 대화와 일반 대화는 서로의 프로젝트로 옮길 수 없어요.", "Enterprise and open chats cannot move into each other's projects.")
        }
        return nil
    }

    // The chat's link after the move: the project's newest root, writable, plus what else it had linked.
    static func moved(_ workspace: WorkspaceBinding?, to project: ProjectBinding) -> WorkspaceBinding { ProjectWork.moving(workspace, to: project) }
}

// The "Working" shortcuts under Search: every chat answering now (a TODO chat answers through runningRooms too,
// and a meeting answers in its parent chat, so the parent is the one listed). In the order they started, so rows
// stay put while answers stream in; a chat not yet loaded is left out. The rows are links, not copies.
struct WorkingChat: Identifiable {
    var id: UUID { conversation.id }
    let conversation: Conversation
    let project: String?     // the project folder's name as the sidebar shows it
    let todo: Bool           // a TODO's own chat
    let stopping: Bool
}

enum WorkingChats {
    static func list(conversations: [Conversation], running: Set<UUID>, stopping: Set<UUID> = [], todo: TodoData,
                            names: [String: String] = [:]) -> [WorkingChat] {
        let todoRooms = Set(todo.items.compactMap(\.room))
        func started(_ c: Conversation) -> Date { c.turns.last?.askedAt ?? c.updatedAt }
        return conversations.filter { running.contains($0.id) && $0.meetingOf == nil }
            .sorted { started($0) != started($1) ? started($0) < started($1) : $0.id.uuidString < $1.id.uuidString }
            .map { chat in
                WorkingChat(conversation: chat, project: projectName(chat, todo: todo, names: names),
                            todo: todoRooms.contains(chat.id), stopping: stopping.contains(chat.id))
            }
    }

    // The project folder's name as the sidebar shows it (also for Unread).
    static func projectName(_ chat: Conversation, todo: TodoData, names: [String: String]) -> String? {
        chat.workspace?.project.map { p -> String in
            let key = SidebarProjects.key(p)
            return names[key] ?? todo.lists.first { $0.project.map(SidebarProjects.key) == key }?.title ?? SidebarProjects.folderName(p)
        }
    }

    // The project the chat window's title line names (its sidebar id and name). A meeting, sub-room or subagent
    // record shows its chat's project: a sub-room's own folder is a work tree, not the project.
    static func titleProject(_ chat: Conversation, in chats: [Conversation], todo: TodoData,
                             names: [String: String]) -> (id: String, name: String)? {
        let owner = chat.sidebarParent.flatMap { id in chats.first { $0.id == id } } ?? chat
        guard let project = owner.workspace?.project, let name = projectName(owner, todo: todo, names: names) else { return nil }
        return (SidebarProjects.key(project), name)
    }
}
