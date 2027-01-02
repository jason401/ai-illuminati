import AppKit
import AIAccounts
import AILocalization
import AIChatRecords
import AIProjects
import AIRuntime

// The iPhone page's view of the chats (the App serves it through AIRemote): the sidebar's sections in its order,
// one chat's messages and approval cards, and a message sent the way the message box sends it. Values are plain
// JSON (strings, numbers, arrays), so the page and the server need no chat type.
public enum RemoteChats {
    // CoordinatorCenter publishes each save and lazily reads a plan after launch. A retained
    // plan belongs to its original chat until the Mac explicitly attaches it again. The project's main folder lets the load
    // mark steps merged by hand as done (CoordinatorCenter.reconcile), so the phone needs no Mac screen opened first.
    private static func ledger(_ chat: Conversation) -> Ledger? {
        guard let key = chat.coordinatorOf else { return nil }
        let center = CoordinatorCenter.shared
        center.refresh(project: key, root: chat.workspace?.project?.root)
        guard let ledger = center.ledgers[key], ledger.room == chat.id else { return nil }
        return ledger
    }

    private struct PlanItem {
        let item: WorkItem
        let steps: [LedgerStep]
        let failedShip: Bool
        var done: Int { steps.filter { $0.state == .done }.count }
        var progress: String { "\(done)/\(steps.count)" }

        static func list(_ ledger: Ledger) -> [PlanItem] {
            let steps = Dictionary(grouping: ledger.steps.filter { $0.state != .dropped }, by: \.item)
            return ledger.items.compactMap { item in
                // A refused ship returns to active. The gate event records which item failed.
                let refused = ledger.events.last { $0.kind == .gate && ($0.text == "ship started for " + item.id ||
                    $0.text.hasPrefix("not shipped \(item.id):")) }?.text.hasPrefix("not shipped ") == true
                let rows = steps[item.id] ?? []
                if !refused, item.state != .shipping, !rows.isEmpty, rows.allSatisfy({ $0.state == .done }) { return nil }
                return PlanItem(item: item, steps: rows, failedShip: refused)
            }
        }

        func json(agents: [UUID: String]) -> [String: Any] {
            let rows = steps.filter { $0.state != .done }.map { step -> [String: Any] in
                var row: [String: Any] = ["id": step.id, "title": step.title, "state": step.state.rawValue,
                                          "label": CoordinatorDock.label(step.state)]
                if let room = step.room, agents[room] == step.id { row["room"] = room.uuidString }
                return row
            }
            var result: [String: Any] = ["id": item.id, "goal": item.goal, "done": done, "total": steps.count, "steps": rows]
            if failedShip { result["warning"] = L("검사·푸시 실패", "Ship failed") }
            else if item.state == .shipping { result["warning"] = L("검사·푸시 중", "Shipping") }
            return result
        }
    }

    // Working, Unread, Pinned, Projects (each folder with its newest chats), Recents, like ChatView's sidebar.
    // Long lists start at the sidebar's firstPage; `limits` (the phone's "Show more") lengthens one by its key, never
    // below firstPage. A shortened list carries "more": its key, page (firstPage), step (morePage, what the phone's
    // "Show more" adds), how many it has and how many are left out. The sections the Mac folds and each
    // project folder carry "fold" (the sidebar's key) and "folded": one state with the Mac's sidebar (SidebarFold), so
    // every page of this Mac (Safari, the Home Screen app, another Mac's panel) shows the same and nothing is lost when
    // a browser's storage is.
    // One auto merge of a coordinator for the phone: phase, stage, start and one line of them. Never its log (test output can
    // hold paths and tokens). The running job first, else the first in line.
    static func mergeStatus(_ jobs: [MergeProgress], now: Date = Date()) -> [String: Any]? {
        guard let job = jobs.sorted(by: { ($0.isQueued ? 1 : 0, $0.queuedAt) < ($1.isQueued ? 1 : 0, $1.queuedAt) }).first else { return nil }
        var status: [String: Any] = ["phase": job.phase.key, "startedAt": job.startedAt.timeIntervalSince1970, "line": job.line(now)]
        if let stage = job.stage { status["stage"] = "[\(stage.n)/\(stage.total)] \(stage.name)" }
        return status
    }

    public static func list(_ d: Discussion, limits: [String: Int] = [:]) -> [[String: Any]] {
        let folds = SidebarFold.shared, page = folds.firstPage
        func limit(_ key: String) -> Int { max(limits[key] ?? page, page) }
        func more(_ key: String, total: Int, listed: Int) -> [String: Any]? {
            total > page ? ["key": key, "page": page, "step": folds.morePage, "total": total, "hidden": total - listed] : nil
        }
        let todo = TodoStore.shared.snapshot, names = ProjectInfoStore.shared.names
        let waiting = Dictionary(grouping: ProjectCenter.shared.requests, by: { d.approvalHome($0.room) }).mapValues(\.count)
        var children: [UUID: [Conversation]] = [:]
        var working = d.runningRooms
        // Blank-room work as the Mac's sidebar shows it (ProjectActivity): the coordinator does not answer, its agents do, in seats.
        let blank = d.openRooms.shownActivity
        working.formUnion(blank.coordinators.filter { $0.value.orders > 0 }.keys)
        for chat in d.conversations where chat.seatOf == nil {
            guard let parent = chat.sidebarParent else { continue }
            children[parent, default: []].append(chat)
            if chat.coordinatorAgent != nil && d.runningRooms.contains(chat.id) { working.insert(parent) }
        }
        func row(_ chat: Conversation, depth: Int = 0, detail: String? = nil) -> [String: Any] {
            var row: [String: Any] = ["id": chat.id.uuidString, "title": chat.displayTitle(projectName: detail), "depth": depth,
                                      "working": d.runningRooms.contains(chat.id), "unread": d.unreadRooms[chat.id] != nil]
            if chat.coordinatorOf != nil {
                row["coordinator"] = true
                // "지시 2개 진행 중 · 결과 도착 1" under its name (the Mac sidebar's wording and values), with a ring while running.
                if let merge = mergeStatus(d.openRooms.mergeJobs.values.filter { $0.coordinator == chat.id }) { row["merge"] = merge; row["working"] = true }
                if let a = blank.coordinators[chat.id] {
                    if a.orders > 0 { row["working"] = true; row["activity"] = a.line }
                    if a.arrived > 0 { row["arrived"] = a.arrived; row["arrivedLabel"] = L("결과 도착 \(a.arrived)", "\(a.arrived) result\(a.arrived == 1 ? "" : "s") in") }
                    if !a.subtitle.isEmpty { row["subtitle"] = a.subtitle }
                }
            } else if let detail { row["detail"] = detail }
            if let count = waiting[chat.id] { row["approvals"] = count }
            if chat.pinned == true { row["pinned"] = true }
            if d.runningRooms.contains(chat.id), let by = chat.turns.last?.partialBy ?? chat.turns.last?.finalBy, let c = colors(by) { row["color"] = c }
            return row
        }
        func childRow(_ chat: Conversation, ledger: Ledger?, depth: Int) -> [String: Any] {
            var result = row(chat, depth: depth)
            result["child"] = true
            result["working"] = d.childWorking(chat)
            if let link = chat.openRoom {
                result["title"] = OpenRooms.name(chat)
                result["roomParent"] = link.coordinator.uuidString
            } else if let link = chat.coordinatorAgent {
                let state: StepState? = ledger?.anyStep(link.step) ?? (d.runningRooms.contains(chat.id) ? .running : nil)
                result["step"] = link.step
                result["state"] = state?.rawValue
                result["label"] = state.map(CoordinatorDock.label)
                if let step = ledger?.step(link.step) { result["title"] = "\(step.id) \(step.title)" }
            }
            return result
        }
        func projectRow(_ chat: Conversation) -> [String: Any] {
            var result = row(chat, depth: 1)
            guard chat.coordinatorOf != nil else { return result }
            // Match ChatWindow's OpenRoomDock. Retained steps are history, even before the first room is created.
            if CoordinatorCenter.openRooms {
                guard let family = children[chat.id] else { return result }
                let rooms = family.filter { $0.openRoom != nil }, past = family.filter { $0.openRoom == nil }
                let key = "children." + chat.id.uuidString, history = "history." + chat.id.uuidString
                let active = Set(rooms.filter { d.childWorking($0) }.map(\.id))
                let listed = SidebarChild.listed(rooms, ledger: nil, working: active, limit: limit(key), open: nil)
                result["childCount"] = rooms.count
                result["children"] = listed.map { childRow($0.room, ledger: nil, depth: 2) }
                result["more"] = more(key, total: rooms.count, listed: listed.count)
                if !past.isEmpty {
                    let count = max(0, limits[history] ?? 0)
                    if count > 0 {
                        let plan = ledger(chat)
                        let old = SidebarChild.listed(past, ledger: plan, working: d.runningRooms, limit: count, open: nil)
                        result["history"] = old.map { childRow($0.room, ledger: plan, depth: 2) }
                    }
                    result["historyMore"] = ["key": history, "page": 0, "step": folds.morePage,
                                             "hidden": max(0, past.count - count)] as [String: Any]
                }
                return result
            }
            let plan = ledger(chat)
            if let plan {
                let items = PlanItem.list(plan)
                if items.count > 1 { result["progress"] = L("\(items.count)개 일", "\(items.count) tasks") }
                else if let only = items.first { result["progress"] = "\(only.item.id) \(only.progress)" }
            }
            guard let family = children[chat.id] else { return result }
            let ordered = family.sorted { a, b in
                if (a.coordinatorAgent == nil) != (b.coordinatorAgent == nil) { return a.coordinatorAgent != nil }
                return a.createdAt != b.createdAt ? a.createdAt > b.createdAt : a.id.uuidString < b.id.uuidString
            }
            let key = "children." + chat.id.uuidString, listed = ordered.prefix(limit(key))
            result["childCount"] = family.count
            result["children"] = listed.map { childRow($0, ledger: plan, depth: 2) }
            result["more"] = more(key, total: family.count, listed: listed.count)
            return result
        }
        var sections: [[String: Any]] = []
        func add(_ title: String, _ rows: [[String: Any]], more: [String: Any]? = nil, fold: String? = nil) {
            guard !rows.isEmpty else { return }
            var section: [String: Any] = ["title": title, "chats": rows]
            if let more { section["more"] = more }
            if let fold { section["fold"] = fold; section["folded"] = folds.isFolded(fold) }
            sections.append(section)
        }
        let active = WorkingChats.list(conversations: d.conversations, running: working, stopping: d.stoppingRooms, todo: todo, names: names)
        add(L("작업 중", "Working"), active.flatMap { entry -> [[String: Any]] in
            let chat = entry.conversation
            let parent = row(chat, detail: entry.project)
            guard chat.coordinatorOf != nil else { return [parent] }
            let agents = (children[chat.id] ?? []).filter { $0.coordinatorAgent != nil && d.runningRooms.contains($0.id) }
            guard !agents.isEmpty else { return [parent] }
            let plan = ledger(chat)
            return [parent] + agents.map { childRow($0, ledger: plan, depth: 1) }
        }, fold: "working")
        let unread = UnreadChats.list(conversations: d.conversations, unread: d.unreadRooms, running: d.runningRooms, todo: todo, names: names)
        let unreadListed = unread.prefix(limit("unread"))
        add(L("안 읽음", "Unread"), unreadListed.map {
            var item = row($0.conversation, detail: $0.project)
            if $0.failed { item["failed"] = true }
            return item
        }, more: more("unread", total: unread.count, listed: unreadListed.count), fold: "unread")
        let grouped = SidebarProjects.group(d.listedConversations.filter(\.hasContent), todo: todo, pinned: folds.pinnedProjects, names: names)
        // Pinned project chats show in Pinned too (with their project's name); every pinned chat stays in its own list, as on the Mac.
        let projectOf = Dictionary(grouped.projects.flatMap { g in g.chats.map { ($0.id, g.name) } }, uniquingKeysWith: { a, _ in a })
        add(L("고정됨", "Pinned"), SidebarProjects.pinned(grouped).map { row($0, detail: projectOf[$0.id]) }, fold: "pinned")
        add(L("프로젝트", "Projects"), grouped.projects.flatMap { group -> [[String: Any]] in
            var rest = group
            let coordinators = group.chats.filter { $0.coordinatorOf != nil }
            rest.chats.removeAll { $0.coordinatorOf != nil }
            let rooms = SidebarProjects.runningFirst(rest, todo: todo, running: d.runningRooms)
            let key = "project." + group.id
            let listed = SidebarFold.listedChats(rooms.chats, limit: limit(key), open: nil)
            let chats = coordinators + rooms.running + rooms.going + listed.rows
            var folder: [String: Any] = ["folder": group.name, "id": key, "project": group.id, "fold": key, "folded": folds.isFolded(key)]
            if let more = more(key, total: listed.total, listed: listed.listed) { folder["more"] = more }
            if let a = blank.projects[group.id], !a.isEmpty { folder["activity"] = a.headline; folder["activityAll"] = a.summary }
            let count = group.chats.reduce(0) { $0 + (waiting[$1.id] ?? 0) }
            if count > 0 { folder["approvals"] = count }
            return [folder] + chats.map(projectRow)
        }, fold: "projects")
        let recents = grouped.loose, recentsListed = recents.prefix(limit("recents"))
        add(L("최근", "Recents"), recentsListed.map { row($0) },
            more: more("recents", total: recents.count, listed: recentsListed.count), fold: "recents")
        return sections
    }

    // A chat row's swipe on the phone (the Mac's right-click menu): rename, pin or unpin, delete. nil when done, otherwise
    // why not. Delete has asked on the phone already, so no window opens on this Mac.
    public static func rename(_ d: Discussion, room: UUID, title: String) -> String? {
        guard let chat = d.conversations.first(where: { $0.id == room }) else { return L("대화를 찾지 못했어요.", "Chat not found.") }
        guard chat.meetingOf == nil else { return L("읽기 전용 대화예요.", "This chat is read only.") }
        if chat.coordinatorOf != nil { return L("코디네이터 이름은 고정돼요.", "The coordinator name is fixed.") }
        return d.rename(room, to: title) ? nil : L("이름을 바꾸지 못했어요.", "Could not rename the chat.")
    }
    public static func pin(_ d: Discussion, room: UUID, pinned: Bool) -> String? {
        d.setPinned(room, pinned) ? nil : L("고정하지 못했어요.", "Could not pin the chat.")
    }
    public static func delete(_ d: Discussion, room: UUID) -> String? { d.deleteAsked(room) }

    // Folds or unfolds a section or project folder from the phone, in the Mac's sidebar too. Only the keys `list` gives.
    public static func fold(_ key: String, folded: Bool) -> Bool {
        guard ["working", "unread", "pinned", "projects", "recents"].contains(key) || key.hasPrefix("project.") else { return false }
        if SidebarFold.shared.isFolded(key) != folded { SidebarFold.shared.toggle(key) }
        return true
    }

    // The inbox's 🔴 and 🟡 (Inbox.of, the Mac panel's lists), each with its name, one line, the time left and the chat it
    // opens. Everything the Mac panel can do is done here too: an approval carries its id, detail and buttons (Allow,
    // remembering Allow, Always Allow for an outside tool, Allow during this split for a sub-room's command; POST
    // /api/approval like a chat's card), a TODO its question or result with an answer box, and every other item its
    // buttons as "actions" ({do, label, primary?, text?: "optional"|"required", confirm?}; POST /api/inbox/<id>/<do> {text},
    // inboxAction). A knowledge review's change (회의 3/3) carries its diff and Apply / Reject (decideKnowledge).
    public static func inbox(_ d: Discussion, now: Date = Date()) -> [[String: Any]] {
        let todo = TodoStore.shared.snapshot, names = ProjectInfoStore.shared.names
        let inbox = Inbox.of(d)
        func chat(_ room: UUID?) -> String? { room.flatMap { r in d.conversations.contains { $0.id == r } ? r.uuidString : nil } }
        func entry(_ id: UUID, _ level: String, _ kind: String, name: String, line: String, time: String?, room: String?) -> [String: Any] {
            var row: [String: Any] = ["id": id.uuidString, "level": level, "kind": kind, "name": name.isEmpty ? L("새 대화", "New chat") : name, "line": line]
            if let time { row["time"] = time }
            if let room { row["room"] = room }
            return row
        }
        func action(_ name: String, _ label: String, primary: Bool = false, text: String? = nil, confirm: String? = nil) -> [String: Any] {
            var a: [String: Any] = ["do": name, "label": label]
            if primary { a["primary"] = true }
            if let text { a["text"] = text }
            if let confirm { a["confirm"] = confirm }
            return a
        }
        let blocked = inbox.blocked.map { item -> [String: Any] in
            switch item {
            case .approval(let r):
                let home = d.approvalHome(r.room), inChat = chat(home)
                // An outside tool's card (Always Allow) without a chat to name: the approval window's name.
                let name = r.alwaysAllow != nil && inChat == nil ? L("외부 도구 허가", "Outside tool approval") : d.approvalChatName(home)
                let card = card(d, r)
                let row = entry(r.id, "red", r.alwaysAllow != nil ? "outside" : "approval", name: name,
                                line: L("허가 · ", "Approval · ") + ((card["sub"] as? String) ?? "") + r.title,
                                time: r.deadline == nil ? nil : ApprovalBanner.approvalLeft(r, now: now), room: inChat)
                return row.merging(card) { a, _ in a }
            case .todo(let t):
                let due = TodoScheduler.shared?.standingIn.contains(t.id) == true ? L("다른 AI가 대신 답하는 중", "Another AI is answering")
                    : ApprovalBanner.todoDue(t, data: todo, discussion: d).map { ApprovalBanner.todoLeft($0, now: now) }
                var row = entry(t.id, "red", "todo", name: Inbox.projectName(t, todos: todo, names: names),
                                line: (t.isParked ? L("TODO 결정 필요 · 보류됨 · ", "TODO needs you · parked · ") : L("TODO 결정 필요 · ", "TODO needs you · ")) + t.title,
                                time: due, room: chat(t.room))
                row["todo"] = todoCard(t)
                var buttons = [action("answer", t.question?.kind == .failed ? L("다시 시도 · 답하고 계속", "Try again · Answer and go on") : L("답하고 계속", "Answer and go on"),
                                      primary: true, text: "optional")]
                if t.question?.delegable == true { buttons.insert(action("delegate", L("알아서 해", "Your call")), at: 0) }
                buttons += [action("cancel", L("그만 (취소)", "Stop (cancel)"), confirm: L("이 TODO를 취소할까요?", "Cancel this TODO?") + "\n" + t.title),
                            action("done", L("답 없이 완료", "Done without answering"), confirm: L("답 없이 완료로 표시할까요?", "Mark it done without answering?") + "\n" + t.title)]
                row["actions"] = buttons; row["placeholder"] = L("답이나 바뀐 방향", "Your answer or new direction")
                return row
            }
        }
        let check = inbox.check.map { item -> [String: Any] in
            switch item {
            case .todo(let t):
                var row = entry(t.id, "yellow", "review", name: Inbox.projectName(t, todos: todo, names: names), line: L("TODO 결과 확인 · ", "TODO result · ") + t.title,
                                time: nil, room: chat(t.room))
                row["todo"] = todoCard(t)
                row["actions"] = [action("changes", L("수정 요청", "Request changes"), text: "required"), action("accept", L("완료", "Done"), primary: true)]
                row["placeholder"] = L("수정할 점 (수정 요청)", "What to change")
                return row
            case .request(let room, let name, let text, _):
                var row = entry(room, "yellow", "request", name: name, line: text, time: nil, room: room.uuidString)
                row["dismiss"] = true   // a swipe takes it out (dismissRequest), with Undo
                return row
            case .knowledge(let k):
                var row = entry(k.id, "yellow", "knowledge", name: k.title, line: k.reason, time: nil, room: nil)
                row["approval"] = k.id.uuidString; row["detail"] = k.diff.map(\.marked).joined(separator: "\n")
                row["allowLabel"] = L("적용", "Apply"); row["denyLabel"] = L("거절", "Reject")
                return row
            case .expired(let r):
                let home = d.approvalHome(r.room)
                var row = entry(r.id, "yellow", "expired", name: d.approvalChatName(home), line: L("허가 기한 지남 · ", "Approval timed out · ") + r.title, time: nil, room: chat(home))
                row["actions"] = [action("dismiss", L("닫기", "Dismiss")), action("again", L("다시 요청", "Ask again"), primary: true)]
                return row
            case .split(let split):
                var row = entry(Inbox.splitID(split), "yellow", "split", name: d.conversation(split.room).displayTitle(),
                                line: L("하위 작업 멈춤 · 작업 폴더는 남아 있어요", "Sub-rooms stopped · work trees kept"), time: nil, room: chat(split.room))
                row["actions"] = [action("discard", L("버리기", "Discard"), confirm: L("하위 작업을 버릴까요? 합치지 않은 커밋도 같이 지워져요.", "Discard the sub-rooms' work? Commits not merged go with them.")),
                                  action("resume", L("이어하기", "Continue"), primary: true)]
                return row
            case .copy(let copy):
                // A copy the user decides on (CopyAutoMerge.waiting: a user hold, one card per copy). Retry is the app's own sequence
                // (latest main, the test, the merge); Merge without test is its own button, with a confirmation. While the app works
                // after a press the row says the stage and has no buttons (the page polls, so it follows); a late failure leads the line.
                let head = copy.busy.map { L("합치는 중… · ", "Merging… · ") + $0 }
                    ?? copy.error.map { L("합치지 못했어요 · ", "Not merged · ") + (Inbox.line($0) ?? "") }
                    ?? L("사용자 결정 필요 · ", "Needs your decision · ") + (Inbox.line(copy.why) ?? "")
                var row = entry(copy.id, copy.error == nil ? "yellow" : "red", "copy", name: copy.name, line: head, time: nil, room: chat(copy.room))
                row["detail"] = [copy.error, copy.why].compactMap { $0 }.joined(separator: "\n\n")
                if copy.busy != nil { row["state"] = "merging"; row["actions"] = [] }
                else {
                    row["actions"] = [action("dismiss", L("알림함에서 빼기", "Remove from inbox")),
                                      action("mergeUntested", L("test 없이 합치기", "Merge without test"),
                                             confirm: L("test 없이 main에 합칠까요? 테스트를 통과하지 못한 코드가 들어갈 수 있어요.", "Merge into main without the test? Code that did not pass it can go in.") + "\n" + copy.name),
                                      action("retry", L("다시 시도 (test 후 합치기)", "Retry (test & merge)"), primary: true)]
                }
                return row
            case .failed(let room, let name, let text, _):
                var row = entry(room, "yellow", "failed", name: name, line: L("답변 실패 · ", "Failed · ") + text, time: nil, room: room.uuidString)
                row["actions"] = [action("dismiss", L("빼기", "Remove")), action("retry", L("다시 시도", "Try again"), primary: true)]
                return row
            case .job(let room, let turn, let name, let text, _):
                var row = entry(turn, "yellow", "job", name: name, line: text, time: nil, room: room.uuidString)
                row["actions"] = [action("dismiss", L("빼기", "Remove"))]
                return row
            case .memoryKind(let k):
                var row = entry(k.id, "yellow", "knowledge", name: ProjectMemoryKindApproval.title(k, names: names), line: ProjectMemoryKindApproval.reason(k),
                                time: nil, room: nil)
                row["approval"] = k.id.uuidString; row["detail"] = ProjectMemoryKindApproval.diff(k).map(\.marked).joined(separator: "\n")
                row["allowLabel"] = L("적용", "Apply"); row["denyLabel"] = L("거절", "Reject")
                return row
            case .interpretation(let paper):
                // Shown as a knowledge change: the page's Apply / Reject card, POST /api/approval/<id> (decide below).
                guard let item = paper.items.first else { return entry(paper.id, "yellow", "knowledge", name: paper.name, line: PaperInbox.line(paper), time: nil, room: nil) }
                var row = entry(item.id, "yellow", "knowledge", name: paper.name, line: PaperInbox.line(paper) + " · " + String(item.shown.prefix(120)),
                                time: nil, room: chat(paper.room))
                row["approval"] = item.id.uuidString; row["detail"] = item.file + ":\(item.line)\n\n" + PaperInbox.detail(item)
                row["allowLabel"] = L("승인", "Approve"); row["denyLabel"] = L("거절 (고쳐 쓰기)", "Reject (rewrite)")
                return row
            case .login(let login) where login.account != nil:
                // The sign-in opens Terminal and a browser on the Mac, so from here it can only be taken out.
                var row = entry(login.id, "yellow", "login", name: login.server,
                                line: L("AI 계정 · 로그인 만료 (Mac 설정 → 계정 → ⋯ → 로그인…)", "AI account · sign-in expired (on the Mac: Settings → Accounts → ⋯ → Sign in…)"),
                                time: nil, room: nil)
                row["actions"] = [action("dismiss", L("빼기", "Remove"))]
                return row
            case .login(let login) where login.note != nil:
                var row = entry(login.id, "yellow", "login", name: login.server, line: L("외부 도구 · ", "Outside tool · ") + (login.note ?? "") + L(" (Mac에서)", " (on the Mac)"),
                                time: nil, room: nil)
                row["actions"] = [action("dismiss", L("빼기", "Remove"))]
                return row
            case .login(let login):
                return entry(login.id, "yellow", "login", name: login.server,
                             line: login.oauth ? L("외부 도구 · 다시 로그인 필요 (Mac에서)", "Outside tool · sign in again (on the Mac)")
                                               : L("외부 도구 · API 키 필요 (Mac 설정에서)", "Outside tool · needs an API key (in the Mac's Settings)"), time: nil, room: nil)
            }
        }
        return blocked + check
    }

    // A waiting approval's fields for the page, in the inbox and in its chat: its id, detail and buttons. A sub-room's
    // request is answered in its main room ("Sub-room n:" before its title, Allow during this split for a command); a
    // split waiting for approval carries its parts as a list.
    static func card(_ d: Discussion, _ r: ProjectApproval) -> [String: Any] {
        var card: [String: Any] = ["approval": r.id.uuidString, "detail": r.detail]
        if let label = r.allowLabel { card["allowLabel"] = label }
        if let label = r.denyLabel { card["denyLabel"] = label }
        if !r.scopes.isEmpty { card["scopes"] = Self.scopes(r) }
        if r.alwaysAllow != nil { card["always"] = L("항상 허용", "Always Allow") }
        if let link = d.subLink(r.room) {
            card["sub"] = L("하위방 \(link.n): ", "Sub-room \(link.n): ")
            if r.same != nil { card["split"] = L("이번 분할 동안 허용", "Allow during this split"); card["allowLabel"] = L("한 번만", "Just once") }
        }
        if let plan = d.splitPlans[r.id] {
            card["plan"] = plan.parts.map { p -> [String: Any] in
                ["n": p.n, "name": p.name ?? "", "goal": p.goal, "owned": p.owned.joined(separator: ", ")]
            }
            if let mine = plan.mine { card["mine"] = mine }
        }
        return card
    }

    // A TODO's question (why, each point with its choices and the recommended one) or result, as the board's card shows it.
    static func todoCard(_ t: TodoItem) -> [String: Any] {
        var card: [String: Any] = ["state": t.state == .review ? "review" : "needsYou", "parked": t.isParked]
        if let q = t.question {
            card["kind"] = q.kind.rawValue; card["reason"] = q.reason
            card["items"] = q.items.map { item -> [String: Any] in
                var row: [String: Any] = ["text": item.text, "options": item.options]
                if let recommended = item.recommended { row["recommended"] = recommended }
                return row
            }
        }
        if t.state == .review, let result = t.result { card["result"] = String(result.prefix(6000)) }
        if !t.assumptions.isEmpty { card["assumptions"] = t.assumptions.joined(separator: " · ") }
        if let error = t.lastError { card["error"] = error }
        return card
    }

    // A button of an inbox item from the page (POST /api/inbox/<id>/<do> {text}): the same calls as the Mac panel's.
    // nil when done, otherwise why nothing happened. "restore" is Undo for a request taken out (id: its chat).
    public static func inboxAction(_ d: Discussion, id: UUID, do name: String, text: String = "") -> String? {
        let gone = L("이미 처리됐거나 알림함에 없어요.", "Already handled, or not in the inbox.")
        if name == "restore" { return d.restoreInputRequest(id) ? nil : L("그 사이 답장했거나 대화가 바뀌어서 되돌리지 않았어요.", "Not brought back: the chat was answered or changed since.") }
        let inbox = Inbox.of(d)
        if let item = inbox.blocked.first(where: { $0.id == id }) {
            guard case .todo(let t) = item else { return gone }
            return todoAction(d, t, name, text)
        }
        guard let item = inbox.check.first(where: { $0.id == id }) else { return gone }
        switch (item, name) {
        case (.todo(let t), _): return todoAction(d, t, name, text)
        case (.request(let room, _, _, _), "dismiss"): return d.dismissInputRequest(room) ? nil : gone
        case (.expired(let r), "dismiss"): ProjectCenter.shared.dismiss(r.id); return nil
        case (.expired(let r), "again"): return d.askAgain(r, open: false)
        case (.split(let s), "resume"): d.splits.resumeSplit(s.room, s.id); return nil
        case (.split(let s), "discard"): d.splits.discardSplitLater(s.room, s.id); return nil
        case (.copy(let copy), "retry"), (.copy(let copy), "merge"): return d.openRooms.merges.retry(card: copy)   // "merge": an older page's button: the tested way
        case (.copy(let copy), "mergeUntested"): return d.openRooms.merges.mergeUntested(copy)
        case (.copy(let copy), "dismiss"): d.openRooms.merges.dismiss(copy); return nil
        case (.failed(let room, _, _, _), "dismiss"): d.markSeen(room); return nil
        case (.failed(let room, _, _, _), "retry"): return d.retryAnswer(room)
        case (.job(let room, _, _, _, _), "dismiss"): d.dismissJobFailures(room); return nil
        case (.login(let login), "dismiss"):
            if login.note != nil { InboxOutside.shared.dismissNote?(login.server); return nil }
            guard let account = login.account else { return L("이 항목에 그 버튼은 없어요.", "This item has no such button.") }
            InboxOutside.shared.dismissAccount?(account); return nil
        default: return L("이 항목에 그 버튼은 없어요.", "This item has no such button.")
        }
    }

    // A TODO's buttons, as its card on the board (TodoCard): answer, Your call, Stop, Done without answering; Request
    // changes and Done for a result. Done is refused while it runs (the Mac asks before stopping it).
    static func todoAction(_ d: Discussion, _ t: TodoItem, _ name: String, _ text: String) -> String? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let store = TodoStore.shared, scheduler = TodoScheduler.shared
        switch (t.state, name) {
        case (.needsYou, "answer"): store.answer(t.id, text); scheduler?.wake()
        case (.needsYou, "delegate"):
            guard t.question?.delegable == true else { return L("이 질문은 AI에게 맡길 수 없어요.", "This question cannot be handed to the AI.") }
            scheduler?.delegate(t.id)
        case (.review, "accept"): store.accept(t.id)
        case (.review, "changes"):
            guard !text.isEmpty else { return L("수정할 점을 써 주세요.", "Write what to change.") }
            store.requestChanges(t.id, text); scheduler?.wake()
        case (_, "cancel"): scheduler?.cancel(t.id)
        case (_, "done"):
            guard t.state != .running else { return L("실행 중인 TODO는 Mac에서 완료로 표시해 주세요.", "Mark a running TODO done on the Mac.") }
            do { try scheduler?.markDone(t.id) } catch { return error.localizedDescription }
        default: return L("이 항목에 그 버튼은 없어요.", "This item has no such button.")
        }
        return nil
    }

    // Allow / Deny of a waiting approval from the page (POST /api/approval/<id> {allow, scope?, always?, split?}), as its
    // card's buttons: a remembering scope, Always Allow (an outside tool's rule), Allow during this split. nil: done.
    public static func decide(_ d: Discussion, id: UUID, allow: Bool, scope: String? = nil, always: Bool = false, split: Bool = false) -> String? {
        guard let r = ProjectCenter.shared.requests.first(where: { $0.id == id }) else {
            // A knowledge review's change waiting in the inbox (회의 3/3): Allow applies it, Deny rejects it.
            if let why = decideKnowledge(id, apply: allow) { return why.isEmpty ? nil : why }
            // A paper's [해석] sentence (PaperInbox): Allow approves it, Deny rejects it.
            if let why = PaperInbox.shared.decide(id, approve: allow, discussion: d) { return why.isEmpty ? nil : why }
            return L("이미 처리된 요청이에요.", "This request was already decided.")
        }
        if allow, always, let remember = r.alwaysAllow { remember(); ProjectCenter.shared.decide(id, allow: true); return nil }
        if allow, split, r.same != nil, d.subLink(r.room) != nil { d.allowForSplit(r); return nil }
        ProjectCenter.shared.decide(id, allow: allow, scope: scope.flatMap(ApprovalScope.init(rawValue:)))
        return nil
    }

    // A card's remembering Allow buttons for the page: the scope it sends back with Allow (POST /api/approval {scope}).
    static func scopes(_ r: ProjectApproval) -> [[String: String]] { r.scopes.map { ["scope": $0.rawValue, "label": $0.label] } }

    // The page's swipe on an AI's request (POST /api/inbox/<room>/dismiss) and its Undo (…/restore), the Mac panel's ✓ and
    // Undo (Discussion.dismissInputRequest): only a chat's request, never an approval or a TODO. False: nothing to do.
    public static func dismissRequest(_ d: Discussion, room: UUID) -> Bool { d.dismissInputRequest(room) }
    public static func restoreRequest(_ d: Discussion, room: UUID) -> Bool { d.restoreInputRequest(room) }

    // The page's Apply / Reject on a knowledge review's change (POST /api/approval/<id>). nil: no such waiting change;
    // "": done; otherwise why nothing was applied (changed since: the item closed; a failure: it stays).
    public static func decideKnowledge(_ id: UUID, apply: Bool) -> String? {
        let kind = KnowledgeInbox.shared.kinds.first { $0.id == id }
        guard kind != nil || KnowledgeInbox.shared.items.contains(where: { $0.id == id }) else { return nil }
        switch kind.map({ ProjectMemoryKindApproval.decide($0, apply: apply) }) ?? KnowledgeApproval.decide(id, apply: apply) {
        case .applied, .rejected: return ""
        case .changed: return L("회의 뒤에 바뀌어서 적용하지 않고 닫았어요.", "It changed after the review, so it was closed without applying.")
        case .failed(let why): return why
        }
    }

    // One chat as the page shows it: the user's messages and each AI's answer (the reply so far while it writes),
    // with picture links (/api/image/<chat>/<picture>) and the approval cards waiting in it. Opening it counts as seen.
    public static func chat(_ d: Discussion, _ room: UUID, opened: Bool) -> [String: Any]? {
        guard let chat = d.conversations.first(where: { $0.id == room }) else { return nil }
        if opened { d.markSeen(room) }
        let working = d.runningRooms.contains(room)
        func link(_ image: ChatImage) -> String { "/api/image/\(room.uuidString)/\(image.id.uuidString)" }
        func links(_ images: [ChatImage]?) -> [String] { (images ?? []).map(link) }
        // An answer's pictures as the Mac draws them: those with a marker line in the text go there ("places": N → link),
        // the rest are listed under it ("images").
        func pictures(_ images: [ChatImage]?, _ text: String) -> [String: Any] {
            let placed = ChatMarkdown.placedPictures(text)
            var places: [String: String] = [:], loose: [String] = [], made: [String: [String: String]] = [:]
            for image in images ?? [] {
                let number = image.name.hasPrefix("picture-") && image.name.hasSuffix(".png") ? Int(image.name.dropFirst(8).dropLast(4)) : nil
                if let number, placed.contains(image.name) { places[String(number)] = link(image) } else { loose.append(link(image)) }
                // A picture drawn on this Mac: the settings line under it and the "/draw …" text its Copy button gives.
                if let m = image.made { made[link(image)] = ["line": m.line, "command": m.command] }
            }
            var out: [String: Any] = ["images": loose]
            if !places.isEmpty { out["places"] = places }
            if !made.isEmpty { out["made"] = made }
            return out
        }
        let writable = chat.meetingOf == nil && room != Discussion.legacyHistoryRoom && chat.coordinatorAgent == nil && chat.seatOf == nil
        var turns: [[String: Any]] = []
        var lastDay: Date?
        for (index, turn) in chat.turns.enumerated() {
            let last = index == chat.turns.count - 1
            // The day line above the first message of each day, like the Mac's transcript (ChatView.dayLine).
            var day: String?
            if let when = ChatTime.when(turn, last: last, updatedAt: chat.updatedAt) {
                if lastDay.map({ !Calendar.current.isDate($0, inSameDayAs: when) }) ?? true { day = ChatTime.day(when) }
                lastDay = when
            }
            if !turn.question.isEmpty || !(turn.images ?? []).isEmpty {
                var mine: [String: Any] = ["key": turn.id.uuidString + ".q", "mine": true, "text": turn.question, "images": links(turn.images)]
                if let line = turn.wakeLine, chat.coordinatorOf != nil {
                    mine["wake"] = line; mine["text"] = ""; mine["mine"] = false
                    mine["details"] = turn.wakeDetails(in: chat.turns)
                }
                if let reply = turn.replyTo { mine["quotes"] = [d.line(reply, in: chat).remote] }
                if let asked = turn.askedAt { mine["time"] = ChatTime.stamp(asked) }
                if let line = day { mine["day"] = line; day = nil }
                turns.append(mine)
            }
            var parts: [String] = []
            var answers: [[String: Any]] = []
            if let final = turn.final {
                parts.append("final")
                answers.append(pictures(ChatMarkdown.finalPictures(turn, final: final), final).merging(["name": turn.finalBy ?? "AI", "text": final]) { a, _ in a })
            } else if turn.mode != 0, let last = turn.entries.last(where: { !$0.failed }) {
                parts.append(last.id.uuidString)
                answers.append(pictures(last.images, last.text).merging(["name": last.speaker, "text": last.text]) { a, _ in a })
            }
            for more in turn.mode == 0 ? turn.moreAnswers ?? [] : [] {
                parts.append(more.id.uuidString)
                answers.append(pictures(more.images, more.text).merging(["name": more.speaker, "text": more.text, "error": more.failed ? more.text : NSNull()]) { a, _ in a })
            }
            if let partials = turn.partials, turn.final == nil {
                for name in turn.answerOrder ?? partials.keys.sorted() { if let text = partials[name], !text.isEmpty { answers.append(["name": name, "text": text, "waiting": true]) } }
            } else if let partial = turn.partial, !partial.isEmpty {
                answers.append(["name": turn.partialBy ?? "AI", "text": partial, "waiting": true])
            }
            if answers.isEmpty, last, working {
                answers.append(["name": turn.partialBy ?? (turn.status.isEmpty ? "AI" : turn.status), "text": "", "waiting": true])
            }
            // Local file links: an id the page asks /api/file with, never the Mac's path (RemoteFiles).
            answers = answers.map { answer in
                guard let text = answer["text"] as? String else { return answer }
                return answer.merging(["text": RemoteFiles.phoneText(text, room: room, access: chat)]) { $1 }
            }
            let order = turn.answerOrder ?? []
            let summary = (turn.mode == 0 && order.count > 1 ? turn.digest : nil).map { RemoteFiles.phoneText($0, room: room, access: chat) }
            if summary == nil, let error = turn.error {
                if answers.isEmpty { answers.append(["name": "AI", "text": ""]) }
                answers[answers.count - 1]["error"] = error
            }
            // Each answer: who wrote it in that AI's colors (light, dark), when it finished, and what it does now.
            let answered = (turn.answeredAt ?? (last && turn.askedAt == nil && turn.final != nil ? chat.updatedAt : nil)).map { ChatTime.stamp($0) }
            func addStatus(_ row: inout [String: Any]) {
                guard last, working, !turn.status.isEmpty else { return }
                row["status"] = turn.waitingApproval == true ? L("승인 대기 중 · 아래 카드에서 허용하거나 거절하세요", "Waiting for your approval · allow or deny below")
                    : turn.activity ?? turn.status
                if turn.waitingApproval == true { row["approval"] = true }
                if let asked = turn.askedAt { row["since"] = Int(asked.timeIntervalSince1970) }
            }
            let lines = turn.questions(in: chat.turns)
            let questionQuotes = lines.isEmpty ? nil : lines.map(\.remote)
            var rows = answers.enumerated().map { n, answer in
                var row = answer.merging(["mine": false, "key": turn.id.uuidString + ".a\(n)"]) { a, _ in a }
                if writable, parts.indices.contains(n), let source = turn.source(parts[n], in: room) {
                    row["answer"] = source.remote
                }
                if n == 0, summary == nil, let quotes = questionQuotes { row["quotes"] = quotes }
                if let name = answer["name"] as? String, let c = colors(name) { row["color"] = c }
                if n == 0, turn.final != nil, case let model = [turn.finalModel, turn.finalStats?.line].compactMap({ $0 }).joined(separator: " · "), !model.isEmpty { row["model"] = model }
                if n == answers.count - 1 {
                    if let answered, answer["waiting"] == nil { row["time"] = answered }
                    if summary == nil { addStatus(&row) }
                }
                if n == 0, let line = day { row["day"] = line }   // a turn with no message of its own
                return row
            }
            // The turn's steps (the Mac's WorkPlanView, or GoalTurnLine in a Goal turn) go on its first row; times as GoalDock.remote.
            var work: [String: Any] = [:]
            work["goalNote"] = turn.goalNote
            if let plan = turn.plan, !plan.isEmpty { work["plan"] = steps(plan, running: !turn.status.isEmpty); work["planNote"] = turn.planNote }
            if !turn.status.isEmpty, !work.isEmpty { work["live"] = true }
            if summary == nil, !rows.isEmpty { rows[0].merge(work) { a, _ in a } }
            // Keep the original answer rows (including picture links and keys) for the phone's answer sheet.
            if let text = summary {
                let name = turn.digestBy ?? "AI"
                var digest: [String: Any] = ["name": name, "text": text, "stances": turn.digestStances ?? [:]]
                if writable { digest["answer"] = turn.source("digest", in: room)?.remote }
                digest["quotes"] = questionQuotes
                digest["model"] = turn.digestModel
                digest["color"] = colors(name)
                var row: [String: Any] = ["key": turn.id.uuidString + ".digest", "mine": false, "digest": digest, "answers": rows]
                // The Mac's chips use the names at call time. Answers arrive in completion order.
                if turn.answerNames?.count == order.count {
                    row["chips"] = turn.columns(order).map { column in
                        var chip: [String: Any] = ["name": column.name, "failed": column.failed]
                        chip["color"] = colors(column.name)
                        if column.final { chip["answer"] = 0 }
                        else if let i = turn.moreAnswers?.firstIndex(where: { $0.accountID == column.id || ($0.accountID == nil && $0.speaker == column.name) }) {
                            chip["answer"] = i + (turn.final == nil ? 0 : 1)
                        }
                        return chip
                    }
                }
                row["day"] = day
                row["time"] = answered
                row["error"] = turn.error
                addStatus(&row)
                turns.append(row.merging(work) { a, _ in a })
            } else {
                turns.append(contentsOf: rows)
            }
        }
        for (n, queued) in (chat.queued ?? []).enumerated() {
            let text = queued.includingReview(queued.text)
            var row: [String: Any] = ["key": "queued.\(n).\(text.hashValue)", "mine": true, "text": text, "images": links(queued.images), "waiting": true]
            if let ref = queued.replyTo { row["quotes"] = [d.line(ref, in: chat).remote] }
            turns.append(row)
        }
        // A sub-room's requests wait in its main room (its own chat is hidden), as on the Mac (SubRoomCards).
        let approvals = ProjectCenter.shared.requests.filter { $0.room == room || d.subLink($0.room)?.room == room }.map { r -> [String: Any] in
            card(d, r).merging(["id": r.id.uuidString, "title": r.title]) { $1 }
        }
        var result: [String: Any] = ["id": room.uuidString, "title": chat.displayTitle(), "working": working, "turns": turns, "approvals": approvals,
                                     "readOnly": chat.meetingOf != nil || room == Discussion.legacyHistoryRoom, "stopping": d.stoppingRooms.contains(room),
                                     "queued": chat.queued?.count ?? 0]
        if let project = WorkingChats.projectName(chat, todo: TodoStore.shared.snapshot, names: ProjectInfoStore.shared.names) { result["project"] = project }
        if let link = chat.coordinatorAgent {
            let parent = d.conversations.first { $0.id == link.room }
            let plan = parent.flatMap(ledger)
            let step = plan?.steps.first { $0.id == link.step && $0.room == room }
            result["readOnly"] = true
            result["approvals"] = []
            result["step"] = link.step
            result["parent"] = link.room.uuidString
            result["parentTitle"] = parent?.displayTitle() ?? Conversation.coordinatorTitle
            result["canStop"] = working && step?.state == .running
            result["stopping"] = step?.stopping == true || d.stoppingRooms.contains(room)
            if !working, step?.state != .running {
                // Shipped steps leave the live ledger. Their last answer keeps the report.
                let report = step?.report ?? chat.turns.last?.final.map(AgentReport.parse)
                if let report, report.status != .unknown || report.commit != nil || !report.tests.isEmpty {
                    let status: String
                    switch report.status {
                    case .done: status = L("완료", "Done")
                    case .failed: status = L("실패", "Failed")
                    case .blocked: status = L("진행 불가", "Blocked")
                    case .unknown: status = L("상태 미상", "Unknown")
                    }
                    var summary = [status]
                    if let commit = report.commit { summary.append(String(commit.prefix(9))) }
                    if !report.changed.isEmpty { summary.append(L("파일 \(report.changed.count)개", "\(report.changed.count) files")) }
                    for test in report.tests {
                        summary.append(test.command + (test.passed.map { $0 ? " ✓" : " ✗" } ?? ""))
                    }
                    if let unsure = report.unsure { summary.append(unsure) }
                    if let outside = report.outside { summary.append(outside) }
                    result["report"] = String(summary.joined(separator: " · ").prefix(600))
                }
            }
            return result
        }
        if !CoordinatorCenter.openRooms, let plan = ledger(chat) {
            var agents: [UUID: String] = [:]
            for child in d.conversations where child.coordinatorAgent?.room == room {
                agents[child.id] = child.coordinatorAgent?.step
            }
            result["plan"] = PlanItem.list(plan).map { $0.json(agents: agents) }
        }
        if let key = chat.coordinatorOf {
            let book = d.openRooms.store(coordinator: room)?.book ?? d.openRooms.books[key]
            let plan = MergePlanRows.current(d.openRooms, coordinator: room)
            let rows = OrderDockRows.rows(coordinator: room, book: book, conversations: d.conversations, plan: plan)
            result["mergePlan"] = MergePlanRows.remote(plan, jobs: OpenRoomDock.mergeJobs(d.openRooms.mergeJobs, coordinator: room))
            result["orders"] = (try? JSONEncoder().encode(rows)).flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [[String: Any]] ?? []
        }
        result["notes"] = notes(room)
        result["noteList"] = noteList(room)
        result["goal"] = GoalDock.remote(d, room)
        let config = d.configuration(of: room)
        let plain = config.mode == 0 && chat.meetingOf == nil
        if plain { result["config"] = Self.config(d, members: d.picks.memberIDs(room: room), model: config.model, effort: config.effort) }
        return result.merging(picks(d, plain: plain, project: chat.workspace?.project != nil, lock: chat.enterpriseLock)) { a, _ in a }
    }

    static let openRoomDefaultLast = 20, openRoomMaxLast = 50, openRoomPostLimit = 4000

    // One coordinator blank room, read-only (GET /api/chat/<coordinator>/room/<room>[?last=N]): title, who is working now,
    // and its last N posts (oldest → newest so the newest sits at the bottom), long posts cut with a "more" marker like
    // the coordinator's room_read. nil when the coordinator or room is unknown, or the room does not belong to it.
    public static func openRoom(_ d: Discussion, coordinator: UUID, room key: String, last: Int? = nil, postID: Int? = nil) -> [String: Any]? {
        guard let coord = d.conversations.first(where: { $0.id == coordinator }), let projectKey = coord.coordinatorOf else { return nil }
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let target = d.openRooms.room(trimmed, coordinator: coordinator)
            ?? UUID(uuidString: trimmed).flatMap { id in d.conversations.first { $0.id == id && $0.openRoom?.coordinator == coordinator } }
        guard let target, let link = target.openRoom, link.coordinator == coordinator else { return nil }
        let book = d.openRooms.store(coordinator: coordinator)?.book ?? d.openRooms.books[projectKey]
        var working: [String] = []
        for order in (book?.orders ?? []) where order.coordinator == coordinator && order.room == target.id && order.state == .running {
            for run in order.runs where run.state == .running && !run.name.isEmpty {
                if !working.contains(run.name) { working.append(run.name) }
            }
        }
        let count = min(max(last ?? Self.openRoomDefaultLast, 1), Self.openRoomMaxLast)
        let all = OpenRooms.log(target.id).posts
        let slice = postID.map { id in all.filter { $0.id == id } } ?? Array(all.suffix(count))
        let moreMarker = "\n… (" + L("더 있음", "more") + ")"
        let posts: [[String: Any]] = slice.map { post in
            let cut = postID == nil && post.text.count > Self.openRoomPostLimit
            let text = RemoteFiles.phoneText(cut ? String(post.text.prefix(Self.openRoomPostLimit)) + moreMarker : post.text, room: coordinator, access: target)
            var row: [String: Any] = ["id": post.id, "kind": post.kind.rawValue, "by": post.by, "text": text,
                                      "time": ChatTime.stamp(post.at)]
            row["answer"] = AnswerSource.post(post, in: target.id)?.remote
            if let ref = post.replyTo {
                let original = all.first { $0.id == ref && $0.kind == .answer }
                row["quotes"] = [["target": original == nil ? "" : String(ref), "title": original?.by ?? "AI",
                                  "text": original == nil ? AnswerReply.unavailable : post.excerpt ?? ""]]
            }
            if let to = post.to, !to.isEmpty { row["to"] = to }
            if let number = post.order {
                row["order"] = number
                if post.kind == .order, let order = book?.order(number), order.room == target.id, order.coordinator == coordinator, let label = order.tierLabel {
                    row["tierLabel"] = label; row["tierDetails"] = order.tierDetails
                    if order.state == .waiting { row["tierFloor"] = order.minimum.rawValue }
                }
            }
            if post.failed == true { row["failed"] = true }
            if cut { row["more"] = true }
            if let c = colors(post.by) { row["color"] = c }
            return row
        }
        return ["id": target.id.uuidString, "room": "R\(link.number)", "title": target.title, "name": OpenRooms.name(target),
                "tiers": OrderTierTable.current.enabled, "recipients": d.openRooms.agents(coordinator).map { ["id": $0.id, "name": d.label($0)] },
                "working": working, "total": all.count, "omitted": max(0, all.count - slice.count), "posts": posts]
    }

    // A turn's steps for the phone: an ended step's time as text, the one in progress (only while the turn runs) as its start.
    static func steps(_ plan: [WorkStep], running: Bool) -> [[String: Any]] {
        plan.map { step in
            var row: [String: Any] = ["text": step.text, "status": step.status.rawValue]
            if let started = step.started, let ended = step.ended { row["time"] = GoalDock.clock(ended.timeIntervalSince(started)) }
            else if running, step.status == .doing, let started = step.started { row["since"] = Int(started.timeIntervalSince1970) }
            if running, step.status == .doing, let sub = step.sub { row["sub"] = sub; row["subSince"] = step.subStarted.map { Int($0.timeIntervalSince1970) } }
            return row
        }
    }

    // The message box's three chips (the Mac's accountChip, modelChip and effortChip): who answers, the model (only once
    // one account answers alone, never a local model) and thinking, each Auto or what was picked, with what each list
    // offers. The account list is the @ list ("mentions"); several members (checked on the Mac) come as their names.
    static func config(_ d: Discussion, members: [String], model: String?, effort: String?) -> [String: Any] {
        let accounts = d.model.accounts
        let account = members.count == 1 ? accounts.first { $0.id == members[0] } : nil
        let choices = account.map { ChatModelChoices.shared.choices($0) } ?? []
        let picked = account == nil ? nil : model
        let selected = choices.first { $0.id == picked }
        let levels = ModelHub.efforts(account, model: picked)
        let level = levels.isEmpty ? nil : effort
        var out: [String: Any] = [
            "members": members, "names": members.compactMap { id in accounts.first { $0.id == id }.map { d.label($0) } },
            "model": picked ?? NSNull(), "modelTitle": picked.map { p in selected?.title ?? account.map { ModelHub.modelTitle($0, p) } ?? p } ?? L("자동", "Auto"),
            "models": choices.map { ["id": $0.id, "title": $0.title] }, "modelOff": account == nil || choices.isEmpty && account?.isLocal == true,
            "effort": level ?? NSNull(), "effortTitle": ModelHub.effortTitle(level),
            "efforts": levels.map { ["id": $0, "title": ModelHub.effortTitle($0)] }, "effortOff": levels.isEmpty]
        if let account {
            out["account"] = account.id
            if let c = colors(account.provider) { out["color"] = c }
            let status = ModelHub.modelListStatus(account)
            out["modelStatus"] = status.message
            if status.refreshing { out["modelLoading"] = true }
            if picked != nil, selected == nil, status.hasList {
                out["modelMissing"] = L("현재 목록에 없음", "Not in the current list")
            }
            out["canRefreshModels"] = ModelHub.canRefreshModels(account)
        }
        return out
    }

    // A chip picked on the page (POST /api/chat/<id>/configure {account|model|effort}; "" is Auto), saved in the chat as
    // the Mac's menus save it, so both show it. Checked again here: an account this chat may call (the @ list's rule,
    // Enterprise lock included), a model of the one account answering alone, a level its model takes; not while it
    // answers, nor in a meeting record. Returns why nothing changed.
    public static func configure(_ d: Discussion, room: UUID, _ body: [String: Any]) -> String? {
        guard d.isHost, let chat = d.conversations.first(where: { $0.id == room }) else { return L("대화를 찾지 못했어요.", "Chat not found.") }
        guard chat.meetingOf == nil, d.configuration(of: room).mode == 0 else {
            return L("이 대화에서는 고를 수 없어요.", "This chat has no such choice.")
        }
        guard !d.runningRooms.contains(room), !d.importingMaterials else { return L("답하는 중에는 바꿀 수 없어요.", "Cannot change it while answering.") }
        if let id = body["account"] as? String {
            if id.isEmpty { d.pickAccountAuto(room: room); return nil }
            guard Mentions.offered(d.model.accounts, lock: chat.enterpriseLock, localEnabled: d.model.localEnabled).contains(where: { $0.id == id }) else {
                return L("이 대화에서 부를 수 없는 계정이에요.", "This chat cannot call that account.")
            }
            d.pickAccount(id, room: room)
            return nil
        }
        let members = d.picks.memberIDs(room: room)
        let account = members.count == 1 ? d.model.accounts.first { $0.id == members[0] } : nil
        if let force = body["refreshModels"] as? Bool {
            guard let account, body["modelAccount"] as? String == account.id else {
                return L("계정이 바뀌었어요. 모델 메뉴를 다시 열어 주세요.", "The account changed. Reopen the models menu.")
            }
            ModelHub.refreshModels(account, force: force)
            return nil
        }
        if let pick = body["model"] as? String {
            if let expected = body["modelAccount"] as? String, expected != account?.id {
                return L("계정이 바뀌었어요. 모델 메뉴를 다시 열어 주세요.", "The account changed. Reopen the models menu.")
            }
            guard let account, account.isCloud || ModelHub.isLocalAI(account) else { return L("계정을 하나 고르면 모델을 정할 수 있어요.", "Pick one account to choose its model.") }
            if pick.isEmpty { d.pickModel(nil, room: room); return nil }
            guard ChatModelChoices.shared.choices(account).contains(where: { $0.id == pick }) else { return L("그 계정에 없는 모델이에요.", "That account has no such model.") }
            d.pickModel(pick, room: room)
            return nil
        }
        if let level = body["effort"] as? String {
            if level.isEmpty { d.pickEffort(nil, room: room); return nil }
            let model = account == nil ? nil : d.configuration(of: room).model
            let levels = ModelHub.efforts(account, model: model)
            guard levels.contains(level) else { return L("이 모델이 받지 않는 thinking 단계예요.", "This model does not take that thinking level.") }
            d.pickEffort(level, room: room)
            return nil
        }
        return L("바꿀 것이 없어요.", "Nothing to change.")
    }

    // A project folder's "Project info" as the phone page shows it, only to read (ProjectInfoView on the Mac, which also
    // changes it): the repository and its worktrees, which rules files the AIs get (names only, not their text), the folders and files (★ work folder,
    // read, edited or off), the links, how many project memory notes are in use, the folders linked to one chat only, the lock,
    // and the TODOs left (the panel beside the Mac's tab). nil for an unknown project.
    public static func projectInfo(_ d: Discussion, project: String) -> [String: Any]? {
        guard let group = projectGroups(d).first(where: { $0.id == project }) else { return nil }
        let todo = TodoStore.shared.snapshot, store = ProjectInfoStore.shared
        let info = store.snapshot.projects[project] ?? ProjectInfo()
        let first = group.bindings.first, folderless = first?.isFolderless == true, documents = first?.isDocuments == true
        let fm = FileManager.default
        func path(_ p: String) -> String { (p as NSString).abbreviatingWithTildeInPath }
        var result: [String: Any] = ["id": project, "name": group.name, "chats": group.chats.count,
                                     "kind": folderless ? "folderless" : documents ? "documents" : "git"]
        if !folderless {
            result["repository"] = group.bindings.map { binding -> [String: Any] in
                var row: [String: Any] = ["path": path(binding.root), "worktree": binding.root != first?.root]
                if !binding.remoteURL.isEmpty {
                    row["remote"] = (binding.remote.isEmpty ? "" : binding.remote + " · ") + ProjectInfoStore.shownRemote(binding.remoteURL)
                }
                return row
            }
            result["rules"] = (first.map { ProjectRules.read(root: $0.root).parts } ?? []).map { part -> [String: Any] in
                var row: [String: Any] = ["name": part.file.lastPathComponent, "path": path(part.file.path)]
                if let note = ProjectRules.note(part) { row["note"] = note }
                return row
            }
        }
        // The same rows as the Mac's "Folders and files": the ★ work folder, the folders and files read, those turned off.
        let (active, others) = d.workFolders(project)
        func folder(_ p: String, directory: Bool, kind: String, writable: Bool) -> [String: Any] {
            let exists = fm.fileExists(atPath: p), work = kind == "work"
            let git = work ? !documents : directory && exists && ProjectInfoStore.isGit(p)
            return ["name": (p as NSString).lastPathComponent, "path": path(p), "kind": kind, "exists": exists, "writable": work || writable, "directory": directory,
                    "badge": !directory ? L("파일", "File") : git ? "Git" : work && documents ? L("문서", "Documents") : L("폴더", "Folder")]
        }
        result["folders"] = (active.map { [folder($0, directory: true, kind: "work", writable: true)] } ?? [])
            + info.folders.filter { $0.path != active }.map { folder($0.path, directory: $0.directory, kind: "read", writable: $0.writable == true) }
            + others.filter { p in !info.folders.contains { $0.path == p } }.map { folder($0, directory: true, kind: "off", writable: false) }
        result["links"] = info.links.map { ["title": $0.title, "url": $0.url] }
        // Project memory: how many notes are in use of each kind (the notes themselves stay on the Mac).
        let notes = ProjectMemoryStore.shared.notes(project)
        result["memory"] = ProjectMemoryNote.Kind.allCases.map { kind -> [String: Any] in
            ["kind": kind.rawValue, "total": notes.filter { $0.state == .active && $0.kind == kind }.count]
        }
        result["archived"] = notes.filter { $0.state == .archived }.count
        var chatOnly: [(path: String, directory: Bool, chats: [String])] = []
        let own = Set(group.bindings.map(\.root)).union(info.folders.map(\.path))
        for chat in group.chats + group.todoRooms {
            for root in chat.workspace?.roots ?? [] where !own.contains(root.path) {
                if let i = chatOnly.firstIndex(where: { $0.path == root.path }) { chatOnly[i].chats.append(chat.displayTitle()) }
                else { chatOnly.append((root.path, root.directory, [chat.displayTitle()])) }
            }
        }
        result["chatOnly"] = chatOnly.map { ["name": ($0.path as NSString).lastPathComponent, "path": path($0.path), "exists": fm.fileExists(atPath: $0.path),
                                             "chats": $0.chats.prefix(2).joined(separator: ", ") + ($0.chats.count > 2 ? " …" : "")] }
        if let lock = SidebarProjects.lock(of: group, todo: todo) {
            let left = d.unlockedParts(group.id, todos: todo)
            result["lock"] = ["personal": lock.isPersonal, "name": lock.name, "chatsLeft": left.chats, "listsLeft": left.lists]
        }
        // The TODOs left, yours first (needs you, check), then the rest in the board's order.
        let lists = todo.lists.filter { $0.project.map(SidebarProjects.key) == project }
        let open = lists.flatMap { todo.ordered($0.id) }.filter { $0.state != .done && $0.state != .cancelled }
        let mine = open.filter { $0.state == .needsYou || $0.state == .review }
        result["todos"] = (mine + open.filter { $0.state != .needsYou && $0.state != .review }).map { item -> [String: Any] in
            ["title": item.title, "state": item.state.rawValue, "label": item.state.title, "yours": item.state == .needsYou || item.state == .review]
        }
        return result
    }

    // The chat's notes (the Mac's Notes panel, ChatNotes): the first note's text, for a page of an older version.
    static func notes(_ room: UUID) -> String { ChatNotes.load(room) }

    // The list the page shows (GET /api/chat/<id>/notes, and "noteList" with the chat): the Mac's order, two lines of each.
    public static func noteList(_ room: UUID) -> [[String: Any]] {
        guard let book = NoteStore.load(room) else { return [] }
        return book.ordered.map { note in
            let preview = note.text.components(separatedBy: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.prefix(2).joined(separator: "\n")
            return ["id": note.id, "title": note.title, "preview": String(preview.prefix(200)), "tint": note.tint.rawValue, "pinned": note.pinned,
                    "done": note.status == .done, "plan": note.isPlan, "by": note.updatedBy ?? L("나", "Me"), "ai": note.updatedBy != nil,
                    "at": Int(note.updated.timeIntervalSince1970 * 1000), "version": note.version]
        }
    }

    // One note opened on the page: its text with the lines an AI wrote, and its history with the changes that can be undone.
    public static func note(_ d: Discussion, room: UUID, id: Int) -> [String: Any]? {
        guard d.conversations.contains(where: { $0.id == room }) else { return nil }
        ChatNotes.settle(room)
        guard let note = NoteStore.load(room)?.note(id) else { return nil }
        let lines = note.text.components(separatedBy: "\n").map { line -> [String: Any] in
            var row: [String: Any] = ["text": line]
            if let mark = note.mark(line) { row["by"] = mark.by; row["at"] = Int(mark.at.timeIntervalSince1970 * 1000) }
            return row
        }
        let history = note.history.reversed().map { change -> [String: Any] in
            ["id": change.id, "by": change.by ?? L("나", "Me"), "ai": change.by != nil, "at": Int(change.at.timeIntervalSince1970 * 1000), "summary": change.summary]
        }
        return ["id": note.id, "title": note.title, "text": note.text, "lines": lines, "tint": note.tint.rawValue, "pinned": note.pinned,
                "status": note.status.rawValue, "version": note.version, "by": note.updatedBy ?? L("나", "Me"), "ai": note.updatedBy != nil,
                "at": Int(note.updated.timeIntervalSince1970 * 1000), "history": history, "readOnly": d.conversation(room).coordinatorAgent != nil]
    }

    // A change made on the phone, the user's own: text/title (one change while typing, as on the Mac), done, archive,
    // pin or undo. Written through the Mac's panel when it shows this chat, so its open note follows. Returns why not.
    public static func changeNote(_ d: Discussion, room: UUID, id: Int?, body: [String: Any]) -> (id: Int?, why: String?) {
        guard d.isHost, d.conversations.contains(where: { $0.id == room }) else { return (nil, L("대화를 찾지 못했어요.", "Chat not found.")) }
        if d.conversation(room).coordinatorAgent != nil { return (nil, L("읽기 전용 대화예요.", "This chat is read only.")) }
        ChatNotes.settle(room)
        do {
            let made = try NoteStore.modify(room) { book -> Int in
                guard let id else { return try book.create(title: body["title"] as? String ?? L("새 노트", "New note"), text: body["text"] as? String ?? "", by: nil).note }
                guard book.note(id) != nil else { throw NoteError(L("노트를 찾지 못했어요.", "Note not found.")) }
                if let change = (body["undo"] as? Int) ?? (body["undo"] as? Double).map(Int.init) { return try book.undo(change, by: nil).note }
                if body["text"] != nil || body["title"] != nil {
                    try book.update(id, text: body["text"] as? String, title: body["title"] as? String, by: nil, kind: .edit)
                }
                if let status = (body["status"] as? String).flatMap(ChatNote.Status.init(rawValue:)) { try book.setStatus(id, status, by: nil) }
                if let pinned = body["pinned"] as? Bool { book.arrange(id, pinned: pinned) }
                return id
            }
            ChatNotes.written(room)
            return (made, nil)
        } catch { return (nil, error.localizedDescription) }
    }

    // A page of an older version sends one text: it goes to the first note, or a new 메모 when there is none.
    public static func saveNotes(_ d: Discussion, room: UUID, text: String) -> String? {
        let first = NoteStore.load(room)?.ordered.first?.id
        if first == nil, text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return d.conversations.contains(where: { $0.id == room }) ? nil : L("대화를 찾지 못했어요.", "Chat not found.") }
        return changeNote(d, room: room, id: first, body: first == nil ? ["title": L("메모", "Memo"), "text": text] : ["text": text]).why
    }

    // What the page's message box lists while @ or a first "/" is typed, as the Mac's does: "mentions" the accounts this
    // chat may call (Mentions.offered, narrowed on the page by `keys` and `names` as mentionMatches does) with their
    // colors and usage, "routes" the ways it offers (RouteChoice.offered) with the words that pick them. Empty in a
    // meeting record and the team modes, where the Mac shows neither.
    static func picks(_ d: Discussion, plain: Bool, project: Bool, lock: EnterpriseLock?) -> [String: Any] {
        guard plain else { return ["mentions": [Any](), "routes": [Any]()] }
        let mentions = Mentions.offered(d.model.accounts, lock: lock, localEnabled: d.model.localEnabled).map { account -> [String: Any] in
            let label = d.label(account)
            var row: [String: Any] = ["id": account.id, "label": label, "keys": [label.lowercased(), account.name.lowercased()],
                                      "names": Discussion.aiNames[account.provider] ?? [], "usage": AutoPick.usageLine(d.model.latestUsage[account.id])]
            if let c = colors(account.provider) { row["color"] = c }
            return row
        }
        let routes = RouteChoice.offered(project: project).map { choice -> [String: Any] in
            ["word": Route.words(choice).first ?? "", "words": Route.words(choice), "title": choice.title, "hint": Route.hint(choice)]
        }
        var out: [String: Any] = ["mentions": mentions, "routes": routes]
        if let draw = drawPicks(d) { out["draw"] = draw }
        return out
    }

    // "/draw" in the page's message box, as on the Mac (ChatWindow's option panel): only while this Mac has a picture
    // model. "options" is PictureOptions' one table; the page asks drawCheck what a typed line would draw.
    static func drawPicks(_ d: Discussion) -> [String: Any]? {
        guard let model = ModelHub.pictureModel(.imageDraw), d.model.localEnabled else { return nil }
        let defaults = model.defaults
        return ["model": model.title, "ratios": PictureOptions.ratios, "defaults": PictureOptions().preview(defaults),
                "options": PictureOptions.options.map { ["name": $0.name, "value": $0.value, "range": $0.range, "summary": $0.summary, "typed": $0.typed] },
                "examples": ["/draw 16:9 a lighthouse at dusk --hq", "/draw a red fox in snow --draft --seed 7"],
                "title": L("이 Mac에서 그림", "Draw on this Mac")]
    }

    // POST /api/draw/check {text, room?, attached?}: what "/draw …" would draw ("preview", "1024×576 · 8 step · seed 42") or
    // why it would not ("errors"), read by the same checks that send it (`attached`: photos in the page's box); "again" is
    // the room's last picture drawn here, "fromLast" says the room has a photo or picture to start from.
    public static func drawCheck(_ d: Discussion, text: String, room: UUID?, attached: Int = 0) -> [String: Any] {
        var out: [String: Any] = [:]
        let chat = room.flatMap { id in d.conversations.first { $0.id == id } }
        if let typed = Pictures.direct(text) {
            let parsed = PictureOptions.typed(typed)
            var errors = parsed.errors
            if errors.isEmpty {
                let photos = Array(repeating: ChatImage(conversationID: room ?? UUID(), name: "photo.png"), count: min(max(attached, 0), 2))   // 2: "only one"
                if let why = Discussion.drawSource(parsed.settings, attached: photos, turns: chat?.turns ?? []).1 { errors.append(why) }
            }
            out["preview"] = parsed.settings.preview(ModelHub.pictureModel(.imageDraw)?.defaults ?? .init(), attached: attached > 0)
            out["errors"] = errors
            out["prompt"] = parsed.prompt
        }
        if let chat, let made = Pictures.lastMade(chat.turns) { out["again"] = made.again }
        if let chat, !Pictures.ordered(chat.turns).isEmpty { out["fromLast"] = true }
        return out
    }

    // The lists for a new chat's message box (GET /api/chat/new?project=&account=&model=&effort=): a plain chat, locked like
    // the project's new chat, with its chips as the page picked them so far (kept on the page until the first message
    // takes them to `create`); a pick this chat could not take reads as Auto.
    public static func composer(_ d: Discussion, project: String?, account: String? = nil, model: String? = nil, effort: String? = nil,
                                refreshModels: Bool? = nil) -> [String: Any] {
        let group = project.flatMap { id in projectGroups(d).first { $0.id == id } }
        let lock = group.flatMap { SidebarProjects.lock(of: $0, todo: TodoStore.shared.snapshot) }
        var out = picks(d, plain: true, project: group != nil, lock: lock)
        let chosen = Mentions.offered(d.model.accounts, lock: lock, localEnabled: d.model.localEnabled).first { $0.id == account }
        if let chosen, let refreshModels { ModelHub.refreshModels(chosen, force: refreshModels) }
        let picked = chosen == nil ? nil : model.flatMap { ModelHub.isModelName($0) ? $0 : nil }
        let levels = ModelHub.efforts(chosen, model: picked)
        out["config"] = config(d, members: chosen.map { [$0.id] } ?? [], model: picked, effort: levels.contains(effort ?? "") ? effort : nil)
        return out
    }
    static func projectGroups(_ d: Discussion) -> [ProjectGroup] {
        SidebarProjects.group(d.listedConversations.filter(\.hasContent), todo: TodoStore.shared.snapshot, pinned: SidebarFold.shared.pinnedProjects,
                              names: ProjectInfoStore.shared.names).projects
    }

    // An AI's colors as the Mac shows them (AIColors, which the user may change): ["#light", "#dark"].
    static func colors(_ speaker: String) -> [String]? { Account.Provider.of(speaker: speaker).flatMap(colors) }
    static func colors(_ provider: Account.Provider) -> [String]? {
        let color = AIColors.color(provider)
        return [false, true].map { dark in
            var hex = "#888888"
            NSAppearance(named: dark ? .darkAqua : .aqua)?.performAsCurrentDrawingAppearance {
                if let c = color.usingColorSpace(.sRGB) {
                    hex = String(format: "#%02x%02x%02x", Int(c.redComponent * 255), Int(c.greenComponent * 255), Int(c.blueComponent * 255))
                }
            }
            return hex
        }
    }

    // The sidebar's search (ChatSearch: titles, messages and answers) over the chats the list shows.
    public static func search(_ d: Discussion, _ query: String) -> [[String: Any]] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return [] }
        var chats = d.listedConversations.filter(\.hasContent)
        for i in chats.indices where chats[i].coordinatorOf != nil { chats[i].title = chats[i].displayTitle() }
        return ChatSearch.search(query, in: chats, limit: 40).map { r in
            var row: [String: Any] = ["id": r.id.uuidString, "title": r.title, "snippet": r.snippet, "words": r.words,
                                      "date": ChatTime.stamp(r.updatedAt)]
            if let turn = r.turn { row["turn"] = turn.uuidString }
            return row
        }
    }

    // A new chat from the phone, made only when its first message goes (so leaving before sending leaves nothing behind):
    // a loose chat, or a chat in the project whose sidebar id (ProjectGroup.id) is given. The Mac's open chat stays open.
    // Returns the new chat's id, or why it was not sent.
    // `config`: the chips picked on the new chat's page ("account", "model", "effort"), saved before the first message
    // goes so its answer already uses them (checked like `configure`).
    public static func create(_ d: Discussion, project: String?, text: String, photos: [Data], mentions: [String] = [],
                              config: [String: String] = [:]) -> (id: UUID?, reason: String?) {
        guard d.isHost else { return (nil, L("이 Mac에서는 새 대화를 만들 수 없어요.", "Cannot start a chat on this Mac.")) }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !photos.isEmpty else { return (nil, L("보낼 내용이 없어요.", "Nothing to send.")) }
        guard d.answeringCount < Discussion.maxRunning else {
            return (nil, L("동시에 \(Discussion.maxRunning)개 대화까지 답할 수 있어요. 하나가 끝나면 보낼 수 있어요.",
                           "Up to \(Discussion.maxRunning) chats can answer at once. Send when one finishes."))
        }
        let room: UUID
        if let project, !project.isEmpty {
            let todo = TodoStore.shared.snapshot
            guard let group = projectGroups(d).first(where: { $0.id == project }), let binding = group.bindings.first else {
                return (nil, L("프로젝트를 찾지 못했어요.", "Project not found."))
            }
            room = d.addProjectChat(binding, title: L("새 대화", "New chat"), open: false, lock: SidebarProjects.lock(of: group, todo: todo))
        } else {
            let fresh = Conversation()
            d.store.add(fresh, atTop: true, save: false)
            room = fresh.id
        }
        let picks = ["account", "model", "effort"].compactMap { key in config[key].flatMap { $0.isEmpty ? nil : [key: $0] } }
        if let reason = picks.lazy.compactMap({ configure(d, room: room, $0) }).first ?? send(d, room: room, text: text, photos: photos, mentions: mentions) {
            if let chat = d.conversations.first(where: { $0.id == room }), chat.turns.isEmpty {
                try? ChatStore.delete(chat)
                d.conversations.removeAll { $0.id == room }
            }
            return (nil, reason)
        }
        return (room, nil)
    }

    // A picture of this chat by its id (a message's, an answer's or a queued one's), for the page's <img>.
    public static func image(_ d: Discussion, _ room: UUID, id: UUID) -> URL? {
        guard let chat = d.conversations.first(where: { $0.id == room }) else { return nil }
        var all: [ChatImage] = (chat.queued ?? []).flatMap { $0.images ?? [] }
        for turn in chat.turns {
            all += (turn.images ?? []) + (turn.finalImages ?? [])
            for entry in turn.entries + (turn.moreAnswers ?? []) { all += entry.images ?? [] }
        }
        return all.first { $0.id == id }?.url
    }

    // The Mac's Stop and "Send now" for one chat. A chat that already finished (or the Mac stopped) is no failure, so taps
    // from both devices at once never show an error. Returns why it did not work.
    public static func stop(_ d: Discussion, room: UUID) -> String? {
        if d.isHost, let link = d.conversations.first(where: { $0.id == room })?.coordinatorAgent {
            let center = CoordinatorCenter.shared
            guard let key = d.conversations.first(where: { $0.id == link.room })?.coordinatorOf,
                  let live = center.registered(room: room), live.project == key, live.step == link.step,
                  let token = d.runToken(room) else {
                return L("실행 중인 단계를 찾지 못했어요.", "Running step not found.")
            }
            // Like agent_stop, record the request first. Only settlement can move it back to planned.
            do {
                try center.store(project: key).update { plan in
                    guard plan.room == link.room, let i = plan.steps.firstIndex(where: { $0.id == link.step }),
                          plan.steps[i].room == room, plan.steps[i].run == live.run, plan.steps[i].state == .running else {
                        throw NSError(domain: "RemoteChats", code: 1, userInfo: [NSLocalizedDescriptionKey: L("단계 실행이 바뀌었어요.", "The step's run changed.")])
                    }
                    guard !plan.steps[i].stopping else { return }
                    plan.steps[i].stopping = true
                    plan.events.append(LedgerEvent(kind: .stop, step: link.step, run: live.run, text: "stop asked: iPhone", seen: true))
                }
            } catch { return error.localizedDescription }
            token.cancel()
            center.noteActed(room: link.room)
            return nil
        }
        if let reason = stoppable(d, room) { return reason }
        return d.stoppingRooms.contains(room) ? nil : d.stop(room: room)
    }
    public static func sendQueued(_ d: Discussion, room: UUID) -> String? {
        if let reason = stoppable(d, room) { return reason }
        return d.sendQueueNow(room: room)
    }
    static func stoppable(_ d: Discussion, _ room: UUID) -> String? {
        guard d.isHost, let chat = d.conversations.first(where: { $0.id == room }) else { return L("대화를 찾지 못했어요.", "Chat not found.") }
        return chat.meetingOf == nil ? nil : L("회의 기록은 멈출 수 없어요.", "A meeting record cannot be stopped.")
    }

    // Sent from the phone like the message box sends (send()): into the queue while the chat answers, to its TODO,
    // or a new turn. Photos are imported into the chat (at most 4, like addImage). `mentions`: the accounts picked from
    // the page's @ list, in order; prepare keeps only those this chat may call whose "@name" is still in the text.
    // Returns why it was not sent.
    public static func sendInRoom(_ d: Discussion, coordinator: UUID, room: UUID, body: [String: Any]) -> String? {
        guard d.isHost, CoordinatorCenter.openRooms,
              d.conversations.contains(where: { $0.id == coordinator && $0.coordinatorOf != nil }),
              d.conversations.contains(where: { $0.id == room && $0.openRoom?.coordinator == coordinator })
        else { return L("방을 찾지 못했어요.", "Room not found.") }
        let value = body["tier"] as? String ?? ""
        let tier = OrderTier.parse(value)
        guard value.isEmpty || tier != nil else { return L("단계를 확인해 주세요.", "Check the tier.") }
        if let id = body["changeTier"] as? Int, body["tier"] is String {
            do { try d.openRooms.changeTier(id, room: room, coordinator: coordinator, tier: tier, waitingOnly: true); return nil }
            catch { return error.localizedDescription }
        }
        guard let text = (body["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty,
              text.count <= 20_000, let to = body["to"] as? String,
              to.isEmpty || d.openRooms.agents(coordinator).contains(where: { $0.id == to })
        else { return L("방과 받는 사람, 메시지를 확인해 주세요.", "Check the room, recipient and message.") }
        var reply: AnswerReply?
        if let raw = body["replyTo"] {
            guard let ref = raw as? [String: String], let key = ref["key"],
                  let post = OpenRooms.log(room).posts.first(where: { room.uuidString + "." + String($0.id) == key }),
                  let source = AnswerSource.post(post, in: room), let verified = source.resolve(ref) else { return AnswerReply.unavailable }
            reply = verified
        }
        return d.openRooms.userSays(text, to: to.isEmpty ? nil : to, room: room, replyTo: reply, tier: tier)
    }

    public static func send(_ d: Discussion, room: UUID, text: String, photos: [Data], mentions: [String] = [], replyTo: [String: String]? = nil) -> String? {
        guard d.isHost, let chat = d.conversations.first(where: { $0.id == room }) else { return L("대화를 찾지 못했어요.", "Chat not found.") }
        guard room != Discussion.legacyHistoryRoom else { return L("이전 기록은 읽기 전용이에요.", "Archived history is read only.") }
        guard chat.meetingOf == nil else { return L("회의 기록에는 보낼 수 없어요.", "A meeting record cannot take messages.") }
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty || !photos.isEmpty else { return L("보낼 내용이 없어요.", "Nothing to send.") }
        var reply: AnswerReply?
        if let replyTo {
            let key = (replyTo["key"] ?? "").split(separator: ".")
            guard chat.coordinatorAgent == nil, chat.openRoom == nil, chat.seatOf == nil, key.count == 2,
                  let turn = chat.turns.first(where: { $0.id.uuidString == key[0] }),
                  let source = turn.source(String(key[1]), in: room), let verified = source.resolve(replyTo) else { return AnswerReply.changed }
            reply = verified
            var check = QueuedMessage(text: text, mentions: mentions)
            check.replyTo = reply
            if let error = d.replyError(verified, room: room, ready: d.prepare(check, room: room)) { return error }
        }
        guard photos.count <= 4, chat.turns.flatMap({ $0.images ?? [] }).count + photos.count < 200 else {
            return L("한 메시지에 4장, 한 대화에 200장까지 첨부할 수 있습니다.", "Attach up to 4 images per message and 200 per chat.")
        }
        let running = d.runningRooms.contains(room)
        if !running, d.answeringCount >= Discussion.maxRunning {
            return L("동시에 \(Discussion.maxRunning)개 대화까지 답할 수 있어요. 하나가 끝나면 보낼 수 있어요.",
                     "Up to \(Discussion.maxRunning) chats can answer at once. Send when one finishes.")
        }
        var images: [ChatImage] = []
        for (i, data) in photos.enumerated() {
            do { images.append(try ImageStore.importImage(data, name: L("iPhone 사진 \(i + 1)", "iPhone photo \(i + 1)"), conversationID: room)) } catch {
                for image in images { try? ImageStore.remove(image) }
                return L("사진을 첨부할 수 없습니다.", "Could not attach the photo.")
            }
        }
        // While answering, flushQueue switches the leader.
        if !images.isEmpty, !running { d.selectImageLeader(room: room) }
        var message = QueuedMessage(text: text, images: images.isEmpty ? nil : images, mentions: mentions.isEmpty ? nil : mentions, route: nil)
        message.replyTo = reply
        if running { d.enqueue(message, room: room); return nil }
        let ready = d.prepare(message, room: room)
        switch d.sendToTodo(ready, room: room) {
        case .failed(let reason): for image in images { try? ImageStore.remove(image) }; return reason
        case .sent: return nil
        case .notTodo:
            if let reason = d.startMessage(room: room, question: ready.question, mentioned: ready.mentioned, images: ready.images, forced: ready.picked, replyTo: ready.replyTo) {
                for image in images { try? ImageStore.remove(image) }
                return reason
            }
            return nil
        }
    }
}
