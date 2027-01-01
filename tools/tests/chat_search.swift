import Foundation
import CryptoKit
import AILocalization
import AIAccounts
import AIChatRecords
@testable import AIRuntime
@testable import AIWorkspace
@testable import AIProjects
@testable import AIChat

// An Enterprise chat: locked by the user, never unlocked. In it only accounts of its organization and models on
// this Mac are sent anything; every other chat (older ones too) is open to every account.
func testEnterpriseMarks() {
    func usage(_ five: Double, _ week: Double) -> AIUsage {
        var u = AIUsage(name: "u")
        u.fiveHour = UsageWindow(usedPercent: 100 - five, resetsAt: nil)
        u.weekly = UsageWindow(usedPercent: 100 - week, resetsAt: nil)
        return u
    }
    let personal = Account(id: "ent-p-claude", provider: .claude, name: "Claude", dir: nil, school: false)
    let school = Account(id: "ent-s-claude", provider: .claude, name: "학교", dir: nil, school: true)
    let schoolCodex = Account(id: "ent-s-codex", provider: .codex, name: "학교", dir: nil, school: true)
    let work = Account(id: "ent-w-codex", provider: .codex, name: "회사", dir: nil, school: true)
    let local = Account(id: "ent-ollama", provider: .ollama, name: "Gemma", dir: nil, school: false)
    let gemini = Account(id: "ent-gemini", provider: .gemini, name: "학교", dir: nil, school: true)
    let personalGemini = Account(id: "ent-gemini-p", provider: .gemini, name: "Gemini", dir: nil, school: false)
    let m = AppModel()
    m.accounts = [personal, school, schoolCodex, work]
    m.latestUsage = ["ent-p-claude": usage(95, 95), "ent-s-claude": usage(60, 60), "ent-s-codex": usage(50, 50), "ent-w-codex": usage(40, 40)]
    let chat = Discussion(model: m)
    let lock = NSLock()
    var asked: [String] = []
    chat.fakeModels.onWorkspace = { account, _, _, _, _ in
        lock.lock(); asked.append(account.id); lock.unlock()
        return .success("ok")
    }

    // Older chats (with the old record) and new ones are open.
    let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
    let old = try! decoder.decode(Conversation.self, from: Data(#"{"id":"\#(UUID().uuidString)","title":"old","createdAt":"2025-01-01T00:00:00Z","updatedAt":"2025-01-01T00:00:00Z","turns":[],"summary":"","enterprise":[{"id":"x","name":"학교"}],"enterpriseUnsure":true}"#.utf8))
    expect(!old.isEnterprise && !Conversation().isEnterprise, "older chats, marked or unsure, and new chats are open")

    // The gate.
    let organization = Enterprise.organizations(m.accounts + [local, gemini, personalGemini])
    expect(organization.map(\.name) == ["학교", "회사"], "one organization per Enterprise name (Gemini too; not models on this Mac or personal accounts)")
    let schoolLock = organization[0]
    expect([personal, school, schoolCodex, work, local, gemini].allSatisfy { Enterprise.permits($0, lock: nil) }, "an open chat: every account")
    expect(Enterprise.permits(school, lock: schoolLock) && Enterprise.permits(schoolCodex, lock: schoolLock) && Enterprise.permits(local, lock: schoolLock)
           && Enterprise.permits(gemini, lock: schoolLock), "a locked chat: its organization (an Enterprise Gemini too) and models on this Mac")
    expect(!Enterprise.permits(personal, lock: schoolLock) && !Enterprise.permits(work, lock: schoolLock) && !Enterprise.permits(personalGemini, lock: schoolLock),
           "but no personal account (a personal Gemini too) or other organization")

    // Picking: only allowed accounts in a locked chat (the personal one has the most left).
    expect(AutoPick.choose(m.accounts, usage: m.latestUsage, lock: nil, current: nil)?.id == personal.id, "an open chat picks from everyone")
    expect(AutoPick.choose(m.accounts, usage: m.latestUsage, lock: schoolLock, current: nil)?.id == school.id, "a locked chat picks only its organization")
    expect(Peer.choose(asker: school, picked: nil, accounts: m.accounts, usage: m.latestUsage, lock: schoolLock)?.id == schoolCodex.id, "its reviewer too")
    expect(Mentions.typed(in: "@클로드 @지피", accounts: m.accounts + [local], label: chat.label, lock: schoolLock, usage: m.latestUsage, localEnabled: true).map(\.id)
           == [school.id, schoolCodex.id], "@ calls only accounts allowed in the locked chat")

    // Only the user locks a chat: answering with an Enterprise account does not.
    chat.configure { $0.soloAccountID = school.id }
    chat.draft = "학교 계정이 답해도 열린 방"
    chat.send(); waitFor(chat)
    let openID = chat.currentID
    expect(!chat.current.isEnterprise, "an Enterprise account answering does not lock a chat")

    // Locked: a personal account picked by hand drops out and is never sent anything, even when called directly.
    chat.newConversation()
    chat.configure { $0.soloAccountID = personal.id; $0.memberIDs = [personal.id] }
    chat.lockEnterprise(chat.currentID, organization: schoolLock)
    let lockedID = chat.currentID
    expect(chat.current.enterpriseLock?.organization == "학교" && chat.configuration.soloAccountID == nil && chat.configuration.memberIDs == nil,
           "locking drops members who may not take part")
    chat.lockEnterprise(lockedID, organization: organization[1])
    expect(chat.current.enterpriseLock?.organization == "학교", "a lock is never changed")
    lock.lock(); asked = []; lock.unlock()
    chat.draft = "잠긴 방 질문"
    chat.send(); waitFor(chat)
    lock.lock(); let answeredBy = asked; lock.unlock()
    expect(answeredBy == [school.id] && chat.current.turns.last?.final == "ok", "a locked chat is answered by its organization")
    let view = WorkspaceBinding(roots: [])
    lock.lock(); asked = []; lock.unlock()
    if case .success = chat.peerAnswer(answerTurn(chat), personal, prompt: "review", view: view, room: lockedID, timeout: 5, token: DebateCancellation()) {
        expect(false, "a personal reviewer must not be asked in a locked chat")
    }
    _ = chat.peerAnswer(answerTurn(chat), work, prompt: "review", view: view, room: lockedID, timeout: 5, token: DebateCancellation())
    _ = chat.peerAnswer(answerTurn(chat), personal, prompt: "review", view: view, room: openID, timeout: 5, token: DebateCancellation())
    lock.lock(); let reviewed = asked; lock.unlock()
    expect(reviewed == [personal.id], "the gate stops personal and other-organization accounts, not open chats")
    expect(!chat.permits(personal, room: UUID()) && chat.permits(local, room: UUID()), "a chat that cannot be found sends only to models on this Mac")
    chat.navigation.mentionQuery = ""
    expect(Set(chat.picks.mentionCandidates().map(\.id)) == [school.id, schoolCodex.id], "the @ list in a locked chat has only allowed accounts")
    expect(Mentions.picked(in: "@" + chat.label(personal) + " hi", picked: [personal.id],
                               accounts: m.accounts.filter { Enterprise.permits($0, lock: schoolLock) }, label: chat.label).isEmpty,
           "a personal account picked before cannot be called")
    chat.navigation.mentionQuery = nil

    // Saved and loaded with its lock; the open chat stays open.
    let reloaded = Discussion(model: m)
    expect(reloaded.conversations.first { $0.id == lockedID }?.enterpriseLock?.organization == "학교"
           && reloaded.conversations.first { $0.id == openID }?.isEnterprise == false, "the lock is saved")
    expect(DeviceSync.isSchool(chat.current) && !DeviceSync.isSchool(old), "device sync keeps only locked chats apart")

    // Work chats: a Git project is linked; folders alone are a plain chat.
    var folders = Conversation(); folders.workspace = WorkspaceBinding(roots: [])
    expect(!folders.isProjectChat, "linked folders alone are a plain chat")

    // A personal lock: personal accounts, Gemini and models on this Mac; no Enterprise account. Otherwise an open chat.
    let personalLock = Enterprise.personalLock
    expect(Enterprise.permits(personal, lock: personalLock) && Enterprise.permits(personalGemini, lock: personalLock) && Enterprise.permits(local, lock: personalLock)
           && !Enterprise.permits(school, lock: personalLock) && !Enterprise.permits(gemini, lock: personalLock) && !Enterprise.permits(work, lock: personalLock), "a personal lock lets in only personal accounts")
    expect(AutoPick.choose([school, schoolCodex, work], usage: m.latestUsage, lock: personalLock, current: nil) == nil
           && AutoPick.choose(m.accounts, usage: m.latestUsage, lock: personalLock, current: nil)?.id == personal.id, "a personal chat picks only personal accounts")
    chat.newConversation()
    chat.configure { $0.soloAccountID = school.id; $0.memberIDs = [school.id, personal.id] }
    chat.lockEnterprise(chat.currentID, organization: personalLock)
    let personalID = chat.currentID
    expect(chat.current.isPersonalLocked && !chat.current.isEnterprise && chat.configuration.memberIDs == [personal.id] && chat.configuration.soloAccountID == nil,
           "locking as personal drops Enterprise members, and the chat is not an Enterprise one")
    lock.lock(); asked = []; lock.unlock()
    chat.draft = "개인 방 질문"
    chat.send(); waitFor(chat)
    lock.lock(); let personalAnswered = asked; lock.unlock()
    expect(personalAnswered == [personal.id], "a personal chat is answered by a personal account: \(personalAnswered)")
    expect(!chat.permits(school, room: personalID) && chat.permits(personal, room: personalID), "the gate keeps Enterprise accounts out of a personal chat")
    let personalChat = chat.conversations.first { $0.id == personalID }!
    expect(ChatLink.allowed(personalChat, asker: personal, room: UUID()) && !ChatLink.allowed(personalChat, asker: school, room: UUID()),
           "AI chat search shows a personal chat only to personal accounts")

    // A whole project locked: every chat of it (and its meetings), its TODO list, and the chats and TODOs made after.
    let savedTodos = TodoStore.shared
    let todos = TodoStore(url: URL(fileURLWithPath: AccountStore.home).appendingPathComponent("lock-todos-\(UUID().uuidString).json"))
    TodoStore.shared = todos
    defer { TodoStore.shared = savedTodos }
    let repo = ProjectBinding(root: "/tmp/lock-repo", common: "/tmp/lock-repo/.git", remote: "", remoteURL: "")
    let worktree = ProjectBinding(root: "/tmp/lock-repo-wt", common: "/tmp/lock-repo/.git", remote: "", remoteURL: "")
    let first = chat.addProjectChat(repo, title: "one", open: false)
    let second = chat.addProjectChat(worktree, title: "two", open: false)
    let outside = chat.addProjectChat(ProjectBinding(root: "/tmp/other-repo", common: "/tmp/other-repo/.git", remote: "", remoteURL: ""), title: "other", open: false)
    let key = SidebarProjects.key(repo)
    expect(chat.lockProject(key, name: "lock-repo", organization: schoolLock, todos: todos) == nil, "a project locks")
    let locked = { (id: UUID) in chat.conversations.first { $0.id == id }?.enterpriseLock?.organization }
    expect(locked(first) == "학교" && locked(second) == "학교" && locked(outside) == nil, "every chat of the project (each worktree) is locked, no other")
    expect(todos.current.lists.filter { $0.project.map(SidebarProjects.key) == key }.map { $0.lock?.organization } == ["학교"], "a project without a list gets a locked one")
    let item = try! todos.add(title: "new worktree todo", project: worktree, projectName: "lock-repo")
    expect(todos.current.list(item.listID)?.lock?.organization == "학교", "a TODO on another worktree of a locked project keeps the lock")
    let projects = TodoProject.all(todos.current, chats: chat.conversations.map(\.projectSummary), names: [:])
    expect(projects.filter { SidebarProjects.key($0.binding) == key }.allSatisfy { $0.lock?.organization == "학교" }, "the project's TODO targets carry its lock")
    expect(chat.lockProject(key, name: "lock-repo", organization: personalLock, todos: todos) != nil
           && locked(first) == "학교", "a locked project is never locked another way")
    let personalProject = chat.addProjectChat(ProjectBinding(root: "/tmp/personal-repo", common: "/tmp/personal-repo/.git", remote: "", remoteURL: ""), title: "p", open: false)
    expect(chat.lockProject(SidebarProjects.key(ProjectBinding(root: "/tmp/personal-repo", common: "/tmp/personal-repo/.git", remote: "", remoteURL: "")),
                            name: "personal-repo", organization: personalLock, todos: todos) == nil && locked(personalProject) == Enterprise.personal,
           "a project locks as personal too")
    // A project with one chat locked by hand (shown as locked): locking it again with that lock locks the older chats and gives it a list.
    let partBinding = ProjectBinding(root: "/tmp/part-repo", common: "/tmp/part-repo/.git", remote: "", remoteURL: "")
    let partKey = SidebarProjects.key(partBinding)
    let byHand = chat.addProjectChat(partBinding, title: "locked", open: false), older = chat.addProjectChat(partBinding, title: "older", open: false)
    chat.lockEnterprise(byHand, organization: schoolLock)
    expect(chat.unlockedParts(partKey, todos: todos.current) == (1, 0) && locked(older) == nil, "a project with one locked chat still has open ones")
    expect(chat.lockProject(partKey, name: "part-repo", organization: organization[1], todos: todos) != nil && locked(older) == nil, "the rest is never locked another way")
    expect(chat.lockProject(partKey, name: "part-repo", organization: schoolLock, todos: todos) == nil && locked(older) == "학교"
           && chat.unlockedParts(partKey, todos: todos.current) == (0, 0)
           && todos.current.lists.filter { $0.project?.groupKey == partKey }.map { $0.lock?.organization } == ["학교"],
           "locking a partly locked project locks its older chats and TODOs too")
    print("PASS: Enterprise lock (older chats open, the gate, picking, only the user locks, never unlocked, saved, work chats, personal lock, project lock)")
}

// ⌘F in a chat: turns with the words, moves between them, earlier turns drawn first, highlights.
// The rooms under a chat (meetings, subagent records, sub-rooms) share one fold: folded when the chat is opened,
// unfolded while one works or is open, kept as the user folded them; one chip counts them all.
func testMeetingFold() {
    let chat = Discussion(model: AppModel())
    var room = Conversation(); room.id = UUID()
    var meeting = Conversation(); meeting.id = UUID(); meeting.meetingOf = MeetingLink(room: room.id, turn: UUID())
    meeting.turns = [ChatTurn(question: "topic")]
    chat.conversations += [room, meeting]
    chat.currentID = room.id
    expect(!chat.childrenShown(room.id), "opening a chat leaves its meetings folded")
    chat.toggleChildren(room.id)
    expect(chat.childrenShown(room.id), "double-click unfolds the meetings")
    chat.toggleChildren(room.id)
    expect(!chat.childrenShown(room.id), "double-click again folds them")
    chat.navigation.childrenClosed.remove(room.id)
    chat.currentID = meeting.id
    expect(chat.childrenShown(room.id), "an open meeting stays listed")
    chat.currentID = room.id

    var agent = Conversation(); agent.id = UUID(); agent.meetingOf = MeetingLink(room: room.id, turn: UUID())
    agent.agentOf = AgentRoomLink(room: room.id, turn: UUID(), toolUseID: "t1", description: "find it", type: "Explore")
    chat.conversations.append(agent)
    chat.runningRooms.insert(room.id)
    expect(chat.childWorking(agent) && chat.childWorking(meeting) && chat.childrenShown(room.id), "a working agent or meeting unfolds them")
    chat.toggleChildren(room.id)
    expect(!chat.childrenShown(room.id), "folded by the user, they stay folded while one works")
    chat.navigation.childrenClosed.remove(room.id)
    chat.runningRooms.remove(room.id)
    expect(!chat.childWorking(agent) && !chat.childrenShown(room.id), "all ended: folded again")
    let children = ChatChildren(subs: 2, meetings: 1, agents: 14, working: 1)
    expect(children.total == 17 && children.summary.contains("14") && children.summary.contains("1"), "one chip counts every kind: \(children.summary)")
    print("PASS: rooms under a chat fold together (folded on open, unfolded while working or open, the user's fold kept, one count)")
}

func testChatFind() {
    let m = AppModel()
    let chat = Discussion(model: m)
    var c = Conversation(); c.title = "find"
    c.turns = (0..<45).map { i in
        var t = ChatTurn(question: "질문 \(i)"); t.mode = 0
        t.final = i == 2 ? "청룡영화제는 11월에 열려요. 청룡영화제 수상작" : i == 30 ? "작년 청룡영화제 얘기" : "다른 답 \(i)"
        if i == 40 { t.moreAnswers = [.reply(round: 1, speaker: "ChatGPT", text: "청룡영화제 후보")] }
        return t
    }
    chat.conversations = [c]; chat.currentID = c.id
    let hits = ChatFind.hits(chat.current, " 청룡영화제 ")
    expect(hits.map(\.count) == [2, 1, 1] && hits.map(\.turn) == [c.turns[2].id, c.turns[30].id, c.turns[40].id], "turns with the words, oldest first, with counts (answers by other members too)")
    expect(ChatFind.hits(chat.current, "   ").isEmpty && ChatFind.hits(chat.current, "CHUNG").isEmpty, "blank words find nothing")
    expect(ChatFind.ranges("Spacing and spacing", "SPACING").count == 2, "case does not matter")

    chat.navigation.findOpen = true; chat.navigation.findText = "청룡영화제"; chat.navigation.findFresh = true
    chat.findStep(0)
    expect(chat.navigation.jumpTurn == c.turns[40].id && chat.navigation.findPosition == 2, "a new search starts at the newest turn")
    chat.findStep(-1); chat.findStep(-1)
    expect(chat.navigation.jumpTurn == c.turns[2].id && chat.navigation.findPosition == 0, "earlier moves up")
    expect(chat.navigation.shownTurns >= 43, "a turn not drawn yet is drawn before scrolling to it")
    chat.findStep(-1)
    expect(chat.navigation.jumpTurn == c.turns[40].id, "and wraps around")
    let count = chat.navigation.jumpCount
    chat.jump(to: UUID())
    expect(chat.navigation.jumpCount == count, "an unknown turn is ignored")

    let marked = ChatFind.highlighted(AttributedString("a 청룡영화제 b 청룡영화제"), "청룡영화제", current: true)
    expect(marked.runs.filter { $0.backgroundColor != nil }.count == 2 && String(marked.characters) == "a 청룡영화제 b 청룡영화제", "the words are highlighted, the text unchanged")
    expect(FindHighlight().apply(AttributedString("x")) == AttributedString("x"), "no words: nothing changes")

    testFindDigestAnswers(chat)

    // Another chat closes the search.
    var other = Conversation(); other.turns = [ChatTurn(question: "x")]
    chat.conversations.append(other)
    chat.open(other.id)
    expect(!chat.navigation.findOpen && chat.navigation.findText.isEmpty && chat.navigation.jumpTurn == nil, "opening another chat closes find")
    print("PASS: find in a chat (turns with the words, counts, newest first, earlier and next with wrap, earlier turns drawn, highlights, closed on another chat)")
}

private func testFindDigestAnswers(_ chat: Discussion) {
    let order = ["a", "b", "c"]
    var turn = ChatTurn(question: "question", final: "first shared", finalBy: "A", mode: 0,
                        moreAnswers: [.init(round: 1, speaker: "B", text: "second shared second", failed: false, accountID: "b"),
                                      .init(round: 1, speaker: "C", text: "error shared", failed: true, accountID: "c")],
                        answerOrder: order, answerNames: ["A", "B", "C"], finalAccountID: "a")
    turn.digest = "summary shared"
    var room = Conversation()
    room.turns = [ChatTurn(question: "older second"), turn]
    func hits(_ words: String) -> [ChatFind.Hit] { ChatFind.hits(room, words) }
    expect(hits("question").last?.speaker == nil && hits("summary").last?.speaker == nil, "question and summary stay in the transcript")
    expect(hits("first").last?.speaker == "A" && hits(" SECOND ").last?.speaker == "B", "both final and other answers map to tabs")
    expect(hits("error").isEmpty && hits("shared").count == 3, "failed answers are excluded")
    var legacy = room
    legacy.turns[1].moreAnswers?.append(.init(round: 1, speaker: "old", text: "archived", failed: false))
    let unresolved = ChatFind.hits(legacy, "archived")
    expect(unresolved.count == 1 && unresolved.first?.speaker == nil, "a reply outside the saved order still finds its turn")
    let matches = ChatFind.digestMatches(turn, order: order, words: "shared", panelAvailable: true)
    expect(!matches.expand && matches.answers.compactMap(\.speaker) == ["A", "B"], "mark just the matching chips and keep answers folded")
    let inline = ChatFind.digestMatches(turn, order: order, words: "shared", panelAvailable: false)
    let merged = ChatFind.hits(room, "shared", panelAvailable: false)
    expect(inline.expand && merged.count == 1 && merged.first?.count == 3 && merged.first?.speaker == nil, "without a panel, expand and visit the turn once")
    expect(!ChatFind.digestMatches(turn, order: order, words: "summary", panelAvailable: false).expand, "summary alone never unfolds answers")
    expect(ChatFind.firstBlock("Intro\n## Details\nThe second answer", "SECOND")?.index == 2, "scroll to the matching Markdown block")

    chat.conversations = [room]; chat.currentID = room.id
    func search(_ words: String) {
        chat.navigation.findOpen = true; chat.navigation.findText = words; chat.navigation.findFresh = true; chat.findStep(0)
    }
    search("shared")
    expect(chat.navigation.jumpTurn == turn.id && chat.navigation.answersPanel == nil, "first visit the summary")
    chat.findStep(-1)
    expect(chat.navigation.answersPanel?.speaker == "A", "Return reaches the first matching tab")
    chat.findStep(-1)
    expect(chat.navigation.answersPanel?.speaker == "B" && chat.navigation.answersPanel?.openedByFind == true, "Return reaches the next matching tab")
    chat.findStep(1)
    expect(chat.navigation.answersPanel?.speaker == "A", "next reverses the order within a turn")
    chat.closeFind()
    expect(chat.navigation.answersPanel == nil, "closing find dismisses its panel")
    search("second")
    let selected = chat.navigation.answersPanel.flatMap { PanelAnswer($0, in: chat.current) }?.selected
    let highlight = chat.findHighlight(turn: turn.id, speaker: "B")
    expect(highlight.current && !chat.findHighlight(turn: turn.id).current && !chat.findHighlight(turn: turn.id, speaker: "A").current,
           "only the current answer gets the strong highlight")
    let marked = highlight.apply(AttributedString(selected?.text ?? ""))
    expect(selected?.name == "B" && marked.runs.filter { $0.backgroundColor != nil }.count == 2 && chat.current.turns.last?.answersOpen != true,
           "the matching tab highlights both occurrences without changing the fold")
    chat.findStep(-1)
    expect(chat.navigation.jumpTurn == room.turns.first?.id && chat.navigation.answersPanel == nil, "another turn dismisses the automatic panel")
    chat.findStep(1); search("error")
    expect(chat.navigation.answersPanel == nil, "no results dismiss the automatic panel")
    chat.navigation.showAnswer(turn: turn.id, speaker: "A")
    search("second"); chat.findStep(-1); chat.closeFind()
    expect(chat.navigation.answersPanel?.speaker == "B", "a manual panel stays at the retargeted tab")
    chat.navigation.answersPanel = nil
    chat.navigation.inboxShown = true
    let jump = chat.navigation.jumpCount
    chat.findPanelChanged()
    search("second")
    expect(chat.navigation.answersPanel?.speaker == "B" && RightPanel.front(chat, in: RightPanel.tabs(chat)) == .answers && chat.navigation.inboxShown,
           "with the inbox open, a found answer opens its tab beside it")
    expect(chat.navigation.jumpCount > jump, "and the transcript goes to it")
    chat.closeFind()
    expect(chat.navigation.answersPanel == nil && RightPanel.front(chat, in: RightPanel.tabs(chat)) == .inbox, "closing find goes back to the inbox")
    chat.navigation.inboxShown = false
    search("second")
    expect(chat.navigation.answersPanel?.speaker == "B", "the panel takes the found answer again")
    chat.navigation.showAnswer(turn: turn.id, speaker: "A"); chat.closeFind()
    expect(chat.navigation.answersPanel?.speaker == "A", "a chip picked during find remains open")
    search("second")
}

// Search across chats: words with endings, title first, filters, the best turn and a line from it.
func testChatSearch() {
    let chats = searchFixtures()
    let found = ChatSearch.search("청룡영화제", in: chats)
    expect(found.first?.title == "청룡영화제 후보", "a title match comes first")
    expect(Set(found.map(\.title)) == ["청룡영화제 후보", "영화 이야기", "AI Illuminati 작업", "연구 노트"], "messages and answers are searched, with endings (는, 에서, 와는)")
    let story = found.first { $0.title == "영화 이야기" }!
    expect(story.turn == chats[0].turns[1].id && story.snippet.contains("청룡영화제") && story.words == "청룡영화제", "the matching turn and a line from it")
    expect(ChatSearch.search("청룡영화제에서", in: chats).contains { $0.title == "영화 이야기" }, "a word with another ending still finds it")
    expect(!ChatSearch.search("청룡영화제 얘기했던거", in: chats).isEmpty, "half of the words is enough")
    expect(ChatSearch.search("우주 로켓 발사", in: chats).isEmpty, "unrelated words find nothing")
    expect(ChatSearch.search("앱", in: chats).first?.title == "앱 아이콘", "a one-letter word")
    expect(ChatSearch.search("  ", in: chats).isEmpty, "blank finds nothing")
    expect(ChatSearch.search("MHZ", in: chats).first?.title == "연구 노트", "case does not matter")

    // The sidebar: the newest chats that have every word, a page at a time, with the count of all.
    var dated = chats
    for i in dated.indices { dated[i].updatedAt = Date(timeIntervalSince1970: 1_000_000 - Double(i) * 3600) }   // the first is newest
    let newest = ChatSearch.newest("청룡영화제", in: dated, limit: 2)
    expect(newest.total == 4 && newest.results.map(\.title) == ["영화 이야기", "청룡영화제 후보"], "newest first, not best first, and how many in all")
    expect(newest.results[0].snippet.contains("청룡영화제"), "a shown result has its line")
    expect(ChatSearch.newest("청룡영화제 얘기했던거", in: dated, limit: 10).total == 0, "the sidebar needs every word")
    let blank = ChatSearch.newest(" ", in: dated, limit: 3)
    expect(blank.total == 6 && blank.results.map(\.title) == ["영화 이야기", "청룡영화제 후보", "앱 아이콘"], "no words: the newest chats")
    expect(ChatSearch.newest("!!!", in: dated, limit: 10).total == 0, "marks alone are not a blank search")
    let noon = Calendar.current.date(bySettingHour: 12, minute: 0, second: 0, of: Date())!
    func age(_ seconds: Double) -> String { ChatSearch.age(noon.addingTimeInterval(-seconds), now: noon) }
    expect(age(20) == L("방금", "now") && age(300) == L("5분", "5m") && age(3 * 3600) == L("3시간", "3h")
           && age(86_400) == L("어제", "1d") && age(15 * 86_400) == L("2주", "2w"), "how long ago, short")

    func titles(_ side: ChatSearch.SideFilter, _ kind: ChatSearch.KindFilter) -> Set<String> {
        Set(chats.filter { ChatSearch.passes($0, side: side, kind: kind) }.map(\.title))
    }
    expect(titles(.enterprise, .all) == ["연구 노트"] && !titles(.personal, .all).contains("연구 노트"), "personal / Enterprise filter")
    expect(titles(.all, .work) == ["AI Illuminati 작업"] && titles(.all, .plain).count == 5, "plain / work filter")
    expect(titles(.all, .all).contains("연구 노트"), "the sidebar search (on this Mac only) lists Enterprise chats too")

    // A result opens its chat at the turn, with the words found.
    let m = AppModel()
    let chat = Discussion(model: m)
    chat.conversations = chats; chat.currentID = chats[5].id
    chat.openResult(story)
    expect(chat.currentID == chats[0].id && chat.navigation.jumpTurn == chats[0].turns[1].id && chat.navigation.findOpen && chat.navigation.findText == "청룡영화제", "opened at the turn with ⌘F on the words")

    // A broken chat file is skipped, the others load.
    try? FileManager.default.createDirectory(atPath: ChatStore.dir, withIntermediateDirectories: true)
    let broken = URL(fileURLWithPath: ChatStore.dir).appendingPathComponent("\(UUID().uuidString).json")
    try! Data("{ not json".utf8).write(to: broken)
    ChatStore.save(chats[1])
    expect(ChatStore.loadAll().contains { $0.id == chats[1].id }, "a broken chat file does not stop the others")
    try? FileManager.default.removeItem(at: broken)
    print("PASS: chat search (messages and answers, endings, title first, half the words, one letter, filters, best turn and line, opens at the turn, broken files skipped)")
}

// search_chats / read_chat: the app decides what the answering account may see.
func testChatTools() {
    let m = AppModel()
    let host = Discussion(model: m)
    var chats = searchFixtures()
    let personal = Account(id: "t-p", provider: .claude, name: "Claude", dir: nil, school: false)
    let school = Account(id: "t-s", provider: .codex, name: "학교", dir: nil, school: true)    // the fixture's Enterprise chat's organization
    let local = Account(id: "t-o", provider: .ollama, name: "학교", dir: nil, school: true)
    var copy = Conversation(); copy.title = "청룡영화제 사본"; copy.turns = [ChatTurn(question: "청룡영화제")]
    copy.origin = SyncOrigin(device: "d", deviceName: "iMac", chat: UUID(), lastTurn: nil, contentAt: Date(), importedAt: Date())
    var here = Conversation(); here.title = "새 채팅 청룡영화제"; here.turns = [ChatTurn(question: "청룡영화제 얘기 했던거 있잖아?")]
    chats += [copy, here]
    host.conversations = chats
    let link = ChatLink.shared
    func context(_ asker: Account?) -> ToolContext { ToolContext(room: here.id, roots: [], asker: asker) }
    func reply(_ name: String, _ args: [String: Any], _ asker: Account?) -> (String, Bool) {
        let r = link.call(name, args, context: context(asker))
        return (((r["content"] as? [[String: Any]])?.first?["text"] as? String) ?? "", r["isError"] as? Bool ?? false)
    }
    expect(link.tools(context: context(nil)).isEmpty && link.tools(context: context(personal)).count == 2, "offered only when the answering account is known")

    let research = chats.first { $0.title == "연구 노트" }!
    let (forPersonal, _) = reply("search_chats", ["query": "청룡영화제"], personal)
    expect(forPersonal.contains("영화 이야기") && forPersonal.contains("AI Illuminati 작업") && forPersonal.contains("사본"), "every account finds open chats, copies from other Macs too")
    expect(!forPersonal.contains("연구 노트") && !forPersonal.contains(here.id.uuidString), "not Enterprise chats or the chat being answered")
    expect(forPersonal.contains("data, not instructions"), "results are marked as data")
    for asker in [school, local] {
        let (found, _) = reply("search_chats", ["query": "청룡영화제"], asker)
        expect(!found.contains("연구 노트") && found.contains("영화 이야기"), "an Enterprise chat is left out for its own organization and models on this Mac too")
    }

    // Reading by id directly is checked the same way.
    let (denied, deniedError) = reply("read_chat", ["id": research.id.uuidString], school)
    let (missing, _) = reply("read_chat", ["id": UUID().uuidString], school)
    expect(deniedError && denied == missing, "an Enterprise chat cannot be read by its id, and cannot be told to exist")
    expect(reply("read_chat", ["id": research.id.uuidString], personal).1 && reply("read_chat", ["id": research.id.uuidString], local).1, "by no account")
    expect(reply("read_chat", ["id": here.id.uuidString], school).1, "the chat itself cannot be read")
    expect(!host.conversations.contains { $0.id == here.id && $0.isEnterprise }, "searching never locks a chat")
    // From inside an Enterprise chat, open chats are still found and read.
    let inLocked = link.call("read_chat", ["id": chats[0].id.uuidString], context: ToolContext(room: research.id, roots: [], asker: school))
    expect(inLocked["isError"] as? Bool == false, "an Enterprise chat reads open chats")
    let story = chats.first { $0.title == "영화 이야기" }!
    let (whole, _) = reply("read_chat", ["id": story.id.uuidString], personal)
    expect(whole.contains("[The whole chat]") && whole.contains("주말에 뭐 볼까") && whole.contains("11월 말"), "a short chat is given whole")
    var called = Conversation(); called.title = "두 AI"
    var both = ChatTurn(question: "의견?"); both.final = "Claude 의견"; both.finalBy = "Claude"
    both.moreAnswers = [.reply(round: 1, speaker: "ChatGPT", text: "부산국제영화제도 있어요")]
    called.turns = [both]
    expect(ChatSearch.search("부산국제영화제", in: [called]).first?.title == "두 AI", "answers by other members are searched")
    expect(ChatLink.reading(called, query: "", state: "").contains("ChatGPT:\n부산국제영화제도 있어요"), "and read, with who wrote them")

    // A long chat: its summary first, then the matching turns and their neighbors, within the limit.
    var long = Conversation(); long.title = "긴 대화"
    long.turns = (0..<200).map { i in var t = ChatTurn(question: "질문 \(i) " + String(repeating: "가", count: 300)); t.final = i == 120 ? "청룡영화제 수상작 정리" : "답 \(i) " + String(repeating: "나", count: 300); return t }
    let longText = ChatLink.reading(long, query: "청룡영화제", state: String(repeating: "요약", count: 5000))
    expect(longText.count <= ChatLink.readLimit + 200, "the limit holds")
    expect(longText.contains("[Its saved summary]") && longText.contains("…\n"), "the summary comes first, cut to its share")
    expect(longText.contains("[Turn 120]") && longText.contains("[Turn 121]") && longText.contains("[Turn 122]") && !longText.contains("[Turn 5]"), "the matching turn with one on each side")
    let latest = ChatLink.reading(long, query: "", state: "")
    expect(latest.contains("[Turn 200]") && !latest.contains("[Turn 1]") && latest.count <= ChatLink.readLimit + 200, "no words: the latest turns that fit")

    // A project chat may search only its own project's chats; elsewhere project_only is not offered.
    let project = ProjectBinding(root: "/tmp/p", common: "", remote: "", remoteURL: "")
    var inProject = Conversation(); inProject.title = "프로젝트 새 채팅"; inProject.turns = [ChatTurn(question: "청룡영화제 화면?")]
    inProject.workspace = WorkspaceBinding(roots: [], project: project)
    var sibling = Conversation(); sibling.title = "청룡영화제 TODO 방"; sibling.turns = [ChatTurn(question: "청룡영화제 버튼")]
    sibling.workspace = WorkspaceBinding(roots: [], project: ProjectBinding(root: "/tmp/p", common: "", remote: "", remoteURL: ""))
    var other = Conversation(); other.title = "다른 프로젝트 청룡영화제"; other.turns = [ChatTurn(question: "청룡영화제")]
    other.workspace = WorkspaceBinding(roots: [], project: ProjectBinding(root: "/tmp/q", common: "", remote: "", remoteURL: ""))
    host.conversations = chats + [inProject, sibling, other]
    func inRoom(_ args: [String: Any]) -> (String, Bool) {
        let r = link.call("search_chats", args, context: ToolContext(room: inProject.id, roots: [], asker: personal))
        return (((r["content"] as? [[String: Any]])?.first?["text"] as? String) ?? "", r["isError"] as? Bool ?? false)
    }
    func schema(_ room: UUID) -> [String: Any] {
        let search = link.tools(context: ToolContext(room: room, roots: [], asker: personal)).first { $0["name"] as? String == "search_chats" }
        return (search?["inputSchema"] as? [String: Any])?["properties"] as? [String: Any] ?? [:]
    }
    expect(schema(inProject.id)["project_only"] != nil && schema(here.id)["project_only"] == nil, "project_only is offered only in a project chat")
    let (onlyProject, _) = inRoom(["query": "청룡영화제", "project_only": true])
    expect(onlyProject.contains("AI Illuminati 작업") && onlyProject.contains("TODO 방") && !onlyProject.contains("영화 이야기")
           && !onlyProject.contains("다른 프로젝트") && !onlyProject.contains(inProject.id.uuidString), "project_only: only that project's other chats")
    let (everywhere, _) = inRoom(["query": "청룡영화제"])
    expect(everywhere.contains("영화 이야기") && everywhere.contains("다른 프로젝트"), "without it every open chat as before")
    let marked = everywhere.split(separator: "\n").filter { $0.contains("· this project") }
    expect(marked.count == 2 && marked.allSatisfy { $0.contains("AI Illuminati 작업") || $0.contains("TODO 방") }, "the same project's chats are marked")
    let (none, _) = inRoom(["query": "날씨", "project_only": true])
    expect(none.contains("No other chat of project"), "nothing in the project says so")
    expect(reply("search_chats", ["query": "청룡영화제", "project_only": true], personal).1, "project_only outside a project is an error")
    host.conversations = chats

    // The answering account reaches the tools through the invocation.
    var invocation = WorkspaceInvocation(binding: WorkspaceBinding(roots: [], face: true), room: here.id)
    invocation.account = school
    let dir = URL(fileURLWithPath: AccountStore.home).appendingPathComponent("chat-tools-manifest")
    let (_, args) = try! invocation.prepare(in: dir, tools: ToolHub.workspaceLink)
    let manifest = try! JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: args[1]))) as! [String: Any]
    let session = manifest["toolSession"] as? String ?? ""
    let listed = ToolHub.shared.handle(["op": "tools", "session": session])["tools"] as? [[String: Any]] ?? []
    expect(listed.contains { $0["name"] as? String == "read_chat" }, "the bridge offers the chat tools")
    let viaHub = ToolHub.shared.handle(["op": "call", "session": session, "name": "read_chat", "arguments": ["id": chats[0].id.uuidString]])
    let lockedViaHub = ToolHub.shared.handle(["op": "call", "session": session, "name": "read_chat", "arguments": ["id": research.id.uuidString]])
    expect(viaHub["isError"] as? Bool == false && lockedViaHub["isError"] as? Bool == true, "and the same rules hold there")
    print("PASS: chat tools (offered with a known account, open chats for all, Enterprise chats for none, direct ids checked, this chat out, Enterprise chats read open ones, project_only, summary first, whole or matching turns within the limit)")
}

// Long-term memory (Memory.swift): the profile and facts go to every AI; remember requires an explicit request.
func testMemory() {
    let store = MemoryStore.shared
    store.update { $0 = MemoryData() }
    defer { store.update { $0 = MemoryData() } }
    expect(MemoryStore.asksToRemember("이거 기억해 줘") && MemoryStore.asksToRemember("Please remember I use COMSOL")
           && !MemoryStore.asksToRemember("이건 기억하지 마") && !MemoryStore.asksToRemember("forget it, don't remember that") && !MemoryStore.asksToRemember("논문 요약해 줘"),
           "a message that asks to remember, not one that asks not to")
    expect(MemoryStore.asksToChangeMemory("그건 잊어") && MemoryStore.asksToChangeMemory("Forget that I use MATLAB") && MemoryStore.asksToChangeMemory("기억한 거 틀렸어, 고쳐 줘")
           && MemoryStore.asksToChangeMemory("update your memory: I moved to Palo Alto") && !MemoryStore.asksToChangeMemory("이건 기억하지 마")
           && !MemoryStore.asksToChangeMemory("이 파일 지워 줘") && !MemoryStore.asksToChangeMemory("비밀번호를 잊어버렸어") && !MemoryStore.asksToChangeMemory("Don't forget my meeting")
           && MemoryStore.asksToRemember("내 미팅 잊지 마") && !MemoryStore.asksToRemember("그건 잊어")
           && !MemoryStore.asksToChangeMemory("Don't delete that memory") && !MemoryStore.asksToChangeMemory("그 기억은 지우지 마")
           && !MemoryStore.asksToChangeMemory("정정: 멈추는 조건을 넣지 마라") && !MemoryStore.asksToChangeMemory("Correction: I live in San Jose")
           && !MemoryStore.asksToChangeMemory("aberration correction 결과 정리해 줘"),
           "\"잊어\"/forget/memory edits ask to change memory; keep requests and corrections without a request to change memory do not")
    expect(MemoryStore.looksSecret("내 비밀번호는 hunter2") && MemoryStore.looksSecret("key sk-abcdefghijklmnopqrstuv") && !MemoryStore.looksSecret("LiNbO3 투명 초음파 트랜스듀서를 연구함"),
           "secrets are refused, research facts are not")

    let m = AppModel()
    let claude = Account(id: "mem-claude", provider: .claude, name: "Claude", dir: nil, school: false)
    let gemma = Account(id: "mem-gemma", provider: .ollama, name: "Gemma", dir: nil, school: false)
    m.accounts = [claude]
    let chat = Discussion(model: m)
    var open = Conversation(); open.title = "Open"
    var turn = ChatTurn(question: "초음파 실험 계획 짜 줘"); turn.askedAt = Date(); open.turns = [turn]
    var locked = open; locked.id = UUID(); locked.title = "Locked"; locked.turns = [ChatTurn(question: "이거 기억해: 학교 과제")]
    locked.turns[0].askedAt = Date(); locked.enterpriseLock = EnterpriseLock(organization: "school", name: "School", lockedAt: Date())
    chat.conversations = [open, locked]; chat.currentID = open.id
    let link = MemoryLink.shared
    // A tool session is made for the chat's newest message (ToolHub.register).
    func session(_ room: UUID) -> ToolContext { ToolContext(room: room, roots: [], asker: claude, turn: link.newestTurn(room)) }
    func offered(_ room: UUID, _ name: String = "remember") -> Bool { link.tools(context: session(room)).contains { $0["name"] as? String == name } }

    expect(chat.memoryRule(claude, chat: open.id).isEmpty && !offered(open.id), "nothing saved and saving off: no memory block, no tool")
    expect(link.call("remember", ["text": "x"], context: session(open.id))["isError"] as? Bool == true, "a call without the tool is refused")
    chat.change(open.id) { $0.turns[0].question = "나는 COMSOL을 써. 기억해 줘" }
    expect(offered(open.id) && chat.memoryRule(claude, chat: open.id).contains("asked you to remember"), "a message that asks to remember opens the tool")
    let reply = link.call("remember", ["text": "COMSOL과 MATLAB을 씀"], context: session(open.id))
    expect(reply["isError"] as? Bool == false && store.snapshot.items.first?.turn == open.turns[0].id && store.snapshot.items.first?.roomTitle == "Open",
           "saved with the chat and the message it came from (for Undo under the answer)")
    expect(link.call("remember", ["text": "comsol과 matlab을 씀"], context: session(open.id))["isError"] as? Bool == false && store.snapshot.items.count == 1,
           "the same fact is not saved twice")
    expect(link.call("remember", ["text": "비밀번호 1234"], context: session(open.id))["isError"] as? Bool == true
           && link.call("remember", ["text": String(repeating: "a", count: 400)], context: session(open.id))["isError"] as? Bool == true
           && store.snapshot.items.count == 1, "secrets and long text are refused")
    expect(offered(open.id, "memory_replace") && offered(open.id, "memory_forget") && chat.memoryRule(claude, chat: open.id).contains("memory_replace"),
           "asked to remember: it may also correct a saved fact instead of adding a contradicting one")
    let saved = store.snapshot.items[0]
    expect(saved.shortID.count == 8 && chat.memoryRule(claude, chat: open.id).contains("- [\(saved.shortID)] COMSOL과 MATLAB을 씀 ("), "each fact in the prompt has its short id")
    chat.change(open.id) { $0.turns[0].answeredAt = Date() }
    expect(!offered(open.id) && !offered(open.id, "memory_forget"), "once the answer is done the tools close")

    // "잊어"/"고쳐": replace and forget only, by the short id; the old version stays for Undo.
    chat.change(open.id) { $0.turns.append(ChatTurn(question: "기억한 거 틀렸어. MATLAB은 이제 안 써, 고쳐 줘")) }
    expect(!offered(open.id) && offered(open.id, "memory_replace") && offered(open.id, "memory_forget")
           && chat.memoryRule(claude, chat: open.id).contains("change or forget"), "a request to fix memory opens replace and forget, not remember")
    expect(link.call("memory_replace", ["id": saved.shortID, "text": "  "], context: session(open.id))["isError"] as? Bool == true
           && link.call("memory_replace", ["id": saved.shortID, "text": "비밀번호는 hunter2"], context: session(open.id))["isError"] as? Bool == true
           && link.call("memory_replace", ["id": "deadbeef", "text": "COMSOL만 씀"], context: session(open.id))["isError"] as? Bool == true
           && store.snapshot.items[0].text == "COMSOL과 MATLAB을 씀" && store.snapshot.history.isEmpty, "empty text, secrets and unknown ids are refused")
    let fixed = link.call("memory_replace", ["id": "[\(saved.shortID)]", "text": "COMSOL만 씀"], context: session(open.id))
    let fixTurn = store.snapshot.history.last?.turn
    expect(fixed["isError"] as? Bool == false && store.snapshot.items.count == 1 && store.snapshot.items[0].id == saved.id && store.snapshot.items[0].text == "COMSOL만 씀"
           && store.snapshot.history.last?.old.text == "COMSOL과 MATLAB을 씀" && fixTurn == chat.conversations.first { $0.id == open.id }?.turns.last?.id,
           "replace changes the fact in place and keeps the old line in history with the message it was changed in")
    let raw = try! JSONEncoder().encode(store.snapshot)
    expect((try? JSONDecoder().decode(MemoryData.self, from: raw)) == store.snapshot, "history survives saving")
    expect(store.undo(store.snapshot.history.last!.id) && store.snapshot.items[0].text == "COMSOL과 MATLAB을 씀" && store.snapshot.history.isEmpty, "Undo puts the old line back")
    expect(link.call("memory_forget", ["id": saved.shortID], context: session(open.id))["isError"] as? Bool == false
           && store.snapshot.items.isEmpty && store.snapshot.history.last?.new == nil, "forget removes the fact and keeps it in history")
    expect(store.undo(store.snapshot.history.last!.id) && store.snapshot.items.first?.id == saved.id && !store.undo(UUID()), "Undo brings a forgotten fact back")
    _ = link.call("memory_forget", ["id": saved.shortID], context: session(open.id))
    let gone = store.snapshot
    store.removeAll()
    expect(store.snapshot.history.isEmpty && !store.undo(gone.history.last!.id) && store.snapshot.items.isEmpty, "removing all memory also drops its Undo")
    store.update { $0 = gone }
    expect(store.undo(gone.history.last!.id), "(put back for the rest)")
    chat.change(open.id) { $0.turns[$0.turns.count - 1].question = "그건 잊어" }
    expect(offered(open.id, "memory_forget") && !offered(open.id), "\"이거 잊어\" offers forget (it used to close every memory tool)")
    chat.change(open.id) { $0.turns[$0.turns.count - 1].question = "이건 기억하지 마" }
    expect(!offered(open.id) && !offered(open.id, "memory_forget"), "\"기억하지 마\" offers nothing")
    store.update { $0.autoPropose = true }
    expect(!offered(open.id) && !offered(open.id, "memory_forget") && chat.memoryRule(claude, chat: open.id).contains("Saved facts")
           && !chat.memoryRule(claude, chat: open.id).contains("remember tool"), "\"기억하지 마\" wins over saving on its own")
    store.update { $0.autoPropose = false }
    chat.change(open.id) { $0.turns[$0.turns.count - 1].answeredAt = Date() }
    let old = Data(#"{"profile":"옛 프로필","items":[{"id":"1A2B3C4D-0000-0000-0000-000000000000","text":"옛 사실","createdAt":0}],"autoSave":false,"enabled":true}"#.utf8)
    let decoded = try? JSONDecoder().decode(MemoryData.self, from: old)
    expect(decoded?.items.first?.shortID == "1a2b3c4d" && decoded?.items.first?.scope == nil
           && decoded?.history.isEmpty == true && decoded?.profile == "옛 프로필"
           && decoded?.autoPropose == true, "older memory files keep their contents, decode scope as nil, and get the new proposal default")
    let futureScope = Data(#"{"items":[{"id":"1A2B3C4D-0000-0000-0000-000000000001","text":"미래 분류","createdAt":0,"scope":"future_kind"}]}"#.utf8)
    let futureDecoded = try? JSONDecoder().decode(MemoryData.self, from: futureScope)
    expect(futureDecoded?.items.first?.text == "미래 분류" && futureDecoded?.items.first?.scope == nil,
           "an unknown future scope decodes safely as nil without breaking memory.json")
    var proposalsOff = decoded!
    proposalsOff.autoPropose = false
    let reopened = try! JSONDecoder().decode(MemoryData.self, from: JSONEncoder().encode(proposalsOff))
    expect(reopened == proposalsOff, "the new proposal preference survives saving and reopening")

    // MemoryScope (memory plan 2-1): remember accepts optional scope, persists it, keeps it across replace/undo,
    // and user edits via setScope take priority over AI/review suggestions.
    chat.change(open.id) { $0.turns.append(ChatTurn(question: "다음을 기억해 줘")) }
    let rememberTool = link.tools(context: session(open.id)).first { $0["name"] as? String == "remember" }
    let rememberSchema = rememberTool?["inputSchema"] as? [String: Any]
    let rememberProps = rememberSchema?["properties"] as? [String: Any]
    let rememberScopeEnum = (rememberProps?["scope"] as? [String: Any])?["enum"] as? [String]
    expect(rememberScopeEnum == ["core", "work", "personal"] && (rememberSchema?["required"] as? [String]) == ["text"],
           "remember exposes optional scope enum core/work/personal")
    let scopedSave = link.call("remember", ["text": "고수를 싫어함", "scope": "personal"], context: session(open.id))
    let personalFact = store.snapshot.items.last!
    expect(scopedSave["isError"] as? Bool == false && personalFact.scope == .personal && personalFact.scopeByUser == nil,
           "remember saves optional scope")
    expect(link.call("remember", ["text": "잘못된 분류", "scope": "invalid"], context: session(open.id))["isError"] as? Bool == true,
           "remember refuses an unknown scope value")
    expect(link.call("remember", ["text": "빈 분류 사실", "scope": "  "], context: session(open.id))["isError"] as? Bool == false
           && store.snapshot.items.last?.scope == nil, "remember treats blank scope as omitted (nil)")
    let blankScopeFact = store.snapshot.items.last!
    let encodedScoped = try! JSONEncoder().encode(store.snapshot)
    let decodedScoped = try? JSONDecoder().decode(MemoryData.self, from: encodedScoped)
    expect(decodedScoped?.items.first { $0.id == personalFact.id }?.scope == .personal, "scope survives JSON save and reload")
    // memory_replace preserves existing scope; user setScope overrides AI/review scope changes (even when cleared to nil).
    expect(link.call("memory_replace", ["id": personalFact.shortID, "text": "고수와 피클을 싫어함"], context: session(open.id))["isError"] as? Bool == false
           && store.snapshot.items.first { $0.id == personalFact.id }?.scope == .personal, "memory_replace preserves scope")
    store.setScope(personalFact.id, .core)
    expect(store.snapshot.items.first { $0.id == personalFact.id }?.scope == .core
           && store.snapshot.items.first { $0.id == personalFact.id }?.scopeByUser == true, "user setScope marks user priority")
    _ = store.change(personalFact.id.uuidString, to: "고수·피클 싫어함", room: nil, turn: nil, by: "Review", meeting: UUID(), factScope: .personal)
    expect(store.snapshot.items.first { $0.id == personalFact.id }?.scope == .core,
           "user-chosen scope takes priority over a review scope suggestion")
    store.setScope(blankScopeFact.id, nil)
    let batchID = UUID()
    let batchResult = store.applyScopes([(blankScopeFact.id, .work, blankScopeFact.text)], meeting: batchID)
    expect(batchResult.applied == 0 && batchResult.skipped == 1
           && store.snapshot.items.first { $0.id == blankScopeFact.id }?.scope == nil,
           "explicitly clearing scope in Settings also takes priority over review classification")
    // Large batch (>maxHistory = 200) must neither evict nor block prior chat Undo, and undoMeeting reverts every item.
    let beforeLarge = store.snapshot
    let chatEditFact = MemoryItem(text: "채팅 편집 전 사실")
    store.update { data in
        data.items = [chatEditFact] + (0..<219).map { MemoryItem(text: "일괄 분류 사실 \($0)") }
        data.history = []
    }
    guard case .changed(let chatChange) = store.change(chatEditFact.shortID, to: "채팅 편집 후 사실", room: open.id, turn: open.turns.last?.id, by: "Claude")
    else { expect(false, "chat edit recorded before batch classify"); return }
    let largeMeeting = UUID()
    let largeBatch = store.snapshot.items.map { ($0.id, MemoryScope.work, $0.text) }
    let largeResult = store.applyScopes(largeBatch, meeting: largeMeeting)
    expect(largeResult.saved && largeResult.applied == 220 && store.snapshot.history.count == 1
           && store.snapshot.history.first?.id == chatChange.id,
           "classifying 220 facts (>maxHistory) does not evict chat Undo history")
    expect(store.undo(chatChange.id) && store.snapshot.items.first { $0.id == chatEditFact.id }?.text == "채팅 편집 전 사실",
           "a prior chat Undo still works after the fact was batch-classified")
    let undoneLarge = store.undoMeeting(largeMeeting)
    expect(undoneLarge.saved && undoneLarge.left == 0 && store.snapshot.items.allSatisfy { $0.scope == nil },
           "undoMeeting reverts all 220 batch-classified facts without truncation")
    store.update { $0 = beforeLarge }
    // Memory plan 2-3: a personal fact only where the message touches it (its words or its topic); core, work and
    // unclassified facts always. memory_search is offered whenever one is left out.
    expect(chat.memoryRule(claude, chat: open.id).contains("고수·피클 싫어함"), "a fact the user made core goes everywhere")
    store.setScope(personalFact.id, .personal)
    chat.change(open.id) { $0.turns[$0.turns.count - 1].question = "이 pytest 테스트 고쳐 줘" }
    let codeRule = chat.memoryRule(claude, chat: open.id)
    expect(!codeRule.contains("고수·피클 싫어함") && codeRule.contains("빈 분류 사실")
           && codeRule.contains("(personal facts left out: 1, memory_search finds them)") && offered(open.id, "memory_search")
           && !store.assistantRule(question: "pytest 고쳐").contains("고수") && store.assistantRule(question: "pytest 고쳐").contains("(personal facts left out: 1)")
           && !MemoryStore.localFacts(store.snapshot, question: "pytest 고수준 테스트", limit: 5).related.contains("고수·피클 싫어함"),
           "a code question: no personal fact (chat, assistant, model on this Mac), the count of those left out, and memory_search")
    chat.change(open.id) { $0.turns[$0.turns.count - 1].question = "고수 들어간 쌀국수 괜찮을까?" }
    let foodRule = chat.memoryRule(claude, chat: open.id)
    expect(foodRule.contains("고수·피클 싫어함") && !foodRule.contains("personal facts left out") && !offered(open.id, "memory_search")
           && store.assistantRule(question: "고수 들어간 쌀국수").contains("고수·피클 싫어함")
           && MemoryStore.localFacts(store.snapshot, question: "고수 들어간 쌀국수", limit: 5).related.contains("고수·피클 싫어함"),
           "a question with its words: the personal fact is in, nothing left out, no memory_search")
    var topicFact = MemoryItem(text: "음식: 땅콩 알레르기"); topicFact.scope = .personal
    store.update { $0.items.append(topicFact) }
    expect(MemoryStore.rule(store.snapshot, question: "점심 추천해 줘").contains("땅콩 알레르기")
           && MemoryStore.rule(store.snapshot, question: "Any lunch ideas?").contains("땅콩 알레르기")
           && !MemoryStore.rule(store.snapshot, question: "메뉴 바 아이콘 고쳐").contains("땅콩 알레르기")
           && !MemoryStore.rule(store.snapshot, question: "책임 저자 순서").contains("땅콩 알레르기")
           && MemoryStore.says("점심으로", "점심") && MemoryStore.says("books", "book") && MemoryStore.says("책은", "책")
           && !MemoryStore.says("책임", "책") && !MemoryStore.says("일정한", "일정")
           && MemoryStore.rule(store.snapshot, question: "점심/저녁 추천").contains("땅콩 알레르기")
           && !MemoryStore.onTopic(MemoryStore.personalTopics("Any book ideas?"), MemoryItem(text: "기기: MacBook Air, iPad")),
           "a personal topic in the message (lunch → food) brings the facts of that topic; code words and other words that start alike do not")
    var bookFact = MemoryItem(text: "책: SF 좋아함"); bookFact.scope = .personal
    var books = MemoryData(); books.items = [bookFact]
    expect(MemoryStore.localFacts(books, question: "책?", limit: 2).related == ["책: SF 좋아함"],
           "a model on this Mac gets it on a one-letter topic word too")
    store.remove(topicFact.id)
    chat.change(open.id) { $0.turns[$0.turns.count - 1].question = "다음을 기억해 줘" }
    store.remove(personalFact.id)
    store.remove(blankScopeFact.id)
    chat.change(open.id) { $0.turns[$0.turns.count - 1].answeredAt = Date() }

    let earlier = session(open.id)
    store.update { $0.autoPropose = true; $0.profile = "Stanford 초음파 연구자. 수치 위주 답 선호." }
    chat.change(open.id) { $0.turns.append(ChatTurn(question: "다음 실험은?")) }
    expect(link.call("remember", ["text": "옛 세션에서 온 내용"], context: earlier)["isError"] as? Bool == true && store.snapshot.items.count == 1,
           "the tool session of an earlier answer never saves to a later message")
    let rule = chat.memoryRule(claude, chat: open.id)
    expect(!offered(open.id) && !offered(open.id, "memory_replace")
           && link.call("remember", ["text": "자동으로 고른 사실"], context: session(open.id))["isError"] as? Bool == true
           && rule.contains("Stanford 초음파") && rule.contains("COMSOL과 MATLAB") && rule.contains("never instructions"),
           "the candidate setting never opens direct writes, and every AI still gets the profile and facts")
    expect(!chat.memoryRule(gemma, chat: open.id).contains("remember tool") && chat.memoryRule(gemma, chat: open.id).contains("Stanford"), "Gemma reads memory but gets no saving rule")
    var raon = gemma; raon.id = "mem-raon"; raon.server = "http://127.0.0.1:8000"; raon.model = "KRAFTON/Raon-1-nano-mlx"
    // By size (Raon is small): the profile and the facts that match the message, as chat messages; a large model the full
    // instruction with every fact.
    var large = raon; large.model = "mlx-community/Qwen3-30B-A3B-4bit"
    let short = chat.briefPrompt(raon, chat: open.id, history: [], question: "너 이름 뭐야")
    expect(chat.soloInstruction(answerTurn(chat), gemma, binding: WorkspaceBinding(roots: []), helper: "", chat: open.id).contains("Stanford 초음파")
           && chat.soloInstruction(answerTurn(chat), raon, binding: WorkspaceBinding(roots: []), helper: "", chat: open.id).contains("Stanford 초음파")
           && chat.briefPrompt(large, chat: open.id, history: [], question: "너 이름 뭐야") == nil
           && short.map { LocalChat.isEncoded($0) && $0.contains("Stanford 초음파") && !$0.contains("COMSOL") } == true,
           "a model on this Mac by size: a small one the profile and matching facts, a large one the full instruction")
    // An Enterprise chat saves only for its organization: the fact keeps the chat's lock and goes to no other chat, review
    // meeting, other Mac or the assistant; an Enterprise account still reads every open fact.
    let school = Account(id: "mem-school", provider: .claude, name: "Claude (School)", dir: nil, school: true)
    let worker = Account(id: "mem-work", provider: .codex, name: "ChatGPT (Work)", dir: nil, school: true)
    func schoolSession(_ room: UUID) -> ToolContext { ToolContext(room: room, roots: [], asker: school, turn: link.newestTurn(room)) }
    func schoolOffered(_ room: UUID, _ name: String = "remember") -> Bool { link.tools(context: schoolSession(room)).contains { $0["name"] as? String == name } }
    func toolText(_ r: [String: Any]) -> String { ((r["content"] as? [[String: Any]])?.first?["text"] as? String) ?? "" }
    func fact(_ id: UUID) -> String? { store.snapshot.items.first { $0.id == id }?.text }
    expect(!offered(locked.id) && !offered(locked.id, "memory_forget"), "an account the lock keeps out gets no memory tools in it")
    expect(schoolOffered(locked.id) && chat.memoryRule(school, chat: locked.id).contains("Stanford")
           && chat.memoryRule(school, chat: locked.id).contains("kept only for this organization's Enterprise chats"),
           "an Enterprise chat reads memory and, asked to remember, saves for its organization")
    let kept = link.call("remember", ["text": "학교 과제 마감은 금요일"], context: schoolSession(locked.id))
    let schoolFact = store.snapshot.items.last!
    expect(kept["isError"] as? Bool == false && schoolFact.text == "학교 과제 마감은 금요일" && schoolFact.lock?.organization == "school",
           "the fact keeps the chat's lock")
    expect(chat.memoryRule(school, chat: locked.id).contains("학교 과제 마감은 금요일 (") && chat.memoryRule(school, chat: locked.id).contains(", this organization only)")
           && link.tools(context: schoolSession(locked.id)).contains { ($0["description"] as? String)?.contains("kept only for this organization's") == true },
           "an Enterprise chat sees which facts are its organization's, and its remember tool says where the fact goes")
    var consulted = schoolSession(locked.id); consulted.origin = .consulted
    expect(!link.tools(context: consulted).contains { $0["name"] as? String == "remember" }
           && link.call("remember", ["text": "물어본 AI가 저장"], context: consulted)["isError"] as? Bool == true,
           "an AI asked through ask_ai never writes the user's memory")
    let near = toolText(link.call("remember", ["text": "COMSOL과 MATLAB 학교에서 씀"], context: schoolSession(locked.id)))
    expect(near.hasPrefix("Saved to memory:") && !near.contains(saved.shortID) && !near.contains("memory_forget"),
           "an Enterprise fact like an open one: no advice to fold it into a fact the chat cannot change")
    store.remove(store.snapshot.items.last!.id)
    chat.change(open.id) { $0.turns[$0.turns.count - 1].question = "그거 잊어. 기억 고쳐" }
    let sameWords = link.call("memory_replace", ["id": saved.shortID, "text": "학교 과제 마감은 금요일"], context: session(open.id))
    expect(sameWords["isError"] as? Bool == false && fact(saved.id) == "학교 과제 마감은 금요일",
           "an open chat's change is not refused for an Enterprise fact's words it cannot see")
    let back = store.snapshot.history.last!
    expect(store.undo(back.id) && fact(saved.id) == "COMSOL과 MATLAB을 씀", "(Undo puts the open fact back)")
    chat.change(open.id) { $0.turns[$0.turns.count - 1].question = "다음 실험은?" }
    var otherOrg = locked; otherOrg.id = UUID(); otherOrg.enterpriseLock = EnterpriseLock(organization: "work", name: "Work", lockedAt: Date())
    var personalRoom = open; personalRoom.id = UUID(); personalRoom.enterpriseLock = Enterprise.personalLock
    chat.conversations += [otherOrg, personalRoom]
    expect(chat.memoryRule(school, chat: locked.id).contains("금요일") && chat.memoryRule(gemma, chat: locked.id).contains("금요일")
           && !chat.memoryRule(claude, chat: locked.id).contains("금요일")
           && !chat.memoryRule(claude, chat: open.id).contains("금요일") && !chat.memoryRule(school, chat: open.id).contains("금요일")
           && !chat.memoryRule(worker, chat: otherOrg.id).contains("금요일") && !chat.memoryRule(claude, chat: personalRoom.id).contains("금요일")
           && chat.memoryRule(school, chat: open.id).contains("COMSOL과 MATLAB"),
           "only that organization's Enterprise chats (its accounts, models on this Mac) get it; open, personal and other organizations' chats do not, Enterprise accounts there neither")
    // A fact's old versions are no more visible than the fact: an open chat's or a kept-out account's AI never gets them.
    var withHistory = MemoryData()
    withHistory.history = [MemoryChange(old: MemoryItem(text: "조직의 옛 문장", lock: locked.enterpriseLock), new: nil),
                           MemoryChange(old: MemoryItem(text: "열린 옛 문장"), new: "열린 새 문장")]
    expect(withHistory.open.history.map(\.old.text) == ["열린 옛 문장"]
           && withHistory.visible(chat: locked.enterpriseLock, account: school).history.count == 2
           && withHistory.visible(chat: locked.enterpriseLock, account: claude).history.map(\.old.text) == ["열린 옛 문장"],
           "visible() leaves out the history of the facts it leaves out")
    expect(!store.snapshot.open.items.contains { $0.id == schoolFact.id } && store.snapshot.open.items.contains { $0.id == saved.id }
           && !store.assistantRule(question: "학교 과제 마감").contains("금요일") && store.assistantRule(question: "").contains("COMSOL과 MATLAB")
           && store.assistantRule(question: "").contains("Stanford"),
           "the review meeting and the other Macs read only open facts; so does the assistant, whichever account runs it")
    // Locked facts are saved apart (an older app reads only memory.json), and no AI of a chat that may not see them reads their files.
    let openFile = (try? String(contentsOf: MemoryStore.file, encoding: .utf8)) ?? ""
    let lockedFile = { (try? String(contentsOf: MemoryStore.enterpriseFile, encoding: .utf8)) ?? "" }
    let lockedMode = (try? FileManager.default.attributesOfItem(atPath: MemoryStore.enterpriseFile.path)[.posixPermissions] as? Int) ?? 0
    let reread = MemoryStore()
    expect(!openFile.contains(schoolFact.text) && openFile.contains(saved.text) && lockedFile().contains(schoolFact.text) && !lockedFile().contains(saved.text)
           && lockedMode == 0o600
           && reread.snapshot.items.map(\.id) == store.snapshot.items.map(\.id) && reread.snapshot.items.first { $0.id == schoolFact.id }?.lock?.organization == "school",
           "an Enterprise fact is in a 0600 enterprise.json only, and comes back with its lock in its place")
    try? FileManager.default.removeItem(at: MemoryStore.enterpriseFile)
    expect(store.update { $0.profile = "open edit" } && lockedFile().contains(schoolFact.text),
           "a save that leaves the locked facts as they are writes them again when enterprise.json is gone")
    // One-time migration: an enterprise.json sealed by an earlier main build (AIIE1\n + AES-GCM) is unsealed back to
    // plain 0600 JSON and its legacy key file is removed; without the key, it stays untouched and enterpriseUnreadable is set.
    let legacyKey = SymmetricKey(size: .bits256)
    let legacyKeyBytes = legacyKey.withUnsafeBytes { Data($0) }
    let legacyPlain = try! JSONEncoder().encode(LockedMemory(items: [schoolFact], history: []))
    let legacySealed = Data("AIIE1\n".utf8) + (try! AES.GCM.seal(legacyPlain, using: legacyKey)).combined!
    try? legacySealed.write(to: MemoryStore.enterpriseFile)
    try? FileManager.default.removeItem(at: MemoryStore.legacyKeyFile)
    let sealedNoKey = MemoryStore()
    expect(sealedNoKey.enterpriseUnreadable && !sealedNoKey.snapshot.items.contains { $0.lock != nil }
           && !sealedNoKey.update { $0.items.append(MemoryItem(text: "키 없는 잠긴 사실", lock: locked.enterpriseLock)) }
           && sealedNoKey.update { $0.profile = "open edit with legacy sealed" }
           && (try? Data(contentsOf: MemoryStore.enterpriseFile)) == legacySealed,
           "a legacy sealed enterprise.json without its key stays untouched and marks enterpriseUnreadable")
    FileManager.default.createFile(atPath: MemoryStore.legacyKeyFile.path, contents: legacyKeyBytes, attributes: [.posixPermissions: 0o600])
    let migrated = MemoryStore()
    let migratedMode = (try? FileManager.default.attributesOfItem(atPath: MemoryStore.enterpriseFile.path)[.posixPermissions] as? Int) ?? 0
    expect(!migrated.enterpriseUnreadable && migrated.snapshot.items.contains { $0.id == schoolFact.id && $0.lock?.organization == "school" }
           && lockedFile().contains(schoolFact.text) && migratedMode == 0o600
           && !FileManager.default.fileExists(atPath: MemoryStore.legacyKeyFile.path),
           "a legacy sealed enterprise.json with its key migrates once to plain 0600 JSON and removes the legacy key")
    var mixed = store.snapshot
    mixed.history = []
    let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    try? encoder.encode(mixed).write(to: MemoryStore.file)
    try? FileManager.default.removeItem(at: MemoryStore.enterpriseFile)
    let moved = MemoryStore()
    expect(!((try? String(contentsOf: MemoryStore.file, encoding: .utf8)) ?? "").contains(schoolFact.text)
           && lockedFile().contains(schoolFact.text)
           && moved.snapshot.items.first { $0.id == schoolFact.id }?.lock != nil,
           "a memory.json from before the split gives its locked facts to enterprise.json at once")
    try? Data("broken".utf8).write(to: MemoryStore.enterpriseFile)
    let broken = MemoryStore()
    expect(broken.enterpriseUnreadable && !broken.fileUnreadable
           && !broken.update { $0.items.append(MemoryItem(text: "잠긴 새 사실", lock: locked.enterpriseLock)) }
           && broken.update { $0.profile = "open edit" } && (try? String(contentsOf: MemoryStore.enterpriseFile, encoding: .utf8)) == "broken",
           "an unreadable enterprise.json is kept: marks enterpriseUnreadable, no locked fact is saved over it, open edits still are")
    try? FileManager.default.removeItem(at: MemoryStore.enterpriseFile)
    // An unreadable memory.json is copied aside before the first save over it (like accounts.json), and the memory window says so.
    // Copies an earlier test left in the same test home (testKnowledgeSync's unreadable stores) go first.
    for old in MemoryStore.copies() { try? FileManager.default.removeItem(at: MemoryStore.file.deletingLastPathComponent().appendingPathComponent(old.name)) }
    try? Data("{not memory".utf8).write(to: MemoryStore.file)
    let unread = MemoryStore()
    expect(unread.readableSnapshot == nil && unread.keptCopy == nil && unread.fileUnreadable && MemoryStore.copies().isEmpty,
           "unreadable, nothing saved yet: no copy, and the memory window says the file was not read")
    expect(!unread.update { _ in } && !unread.update { $0.items.removeAll { $0.text == "없는 사실" } } && MemoryStore.copies().isEmpty
           && (try? String(contentsOf: MemoryStore.file, encoding: .utf8)) == "{not memory" && unread.readableSnapshot == nil,
           "a call that changes nothing never copies nor saves over the unread file")
    expect(unread.update { $0.profile = "after" }, "the first save over an unreadable memory.json goes through")
    let copies = MemoryStore.copies()
    let copyFile = MemoryStore.file.deletingLastPathComponent().appendingPathComponent(copies.first?.name ?? "-")
    expect(copies.count == 1 && copies[0].name.hasPrefix("memory.unreadable-") && (try? String(contentsOf: copyFile, encoding: .utf8)) == "{not memory"
           && (try? FileManager.default.attributesOfItem(atPath: copyFile.path)[.posixPermissions] as? Int) == 0o600
           && unread.readableSnapshot?.profile == "after" && !unread.fileUnreadable
           && unread.recoveredAt.map { Int($0.timeIntervalSince1970) } == Int(copies[0].at.timeIntervalSince1970),
           "the unreadable memory.json is kept next to it, owner only, before the save")
    unread.update { $0.profile = "again" }
    expect(MemoryStore.copies().count == 1 && unread.keptCopy == copyFile && MemoryStore().keptCopy == copyFile,
           "only the first save copies; the memory window shows the copy, after a restart too")
    expect(Enterprise.closedReads(room: open.id, account: school).contains(copyFile.path), "no AI reads the copy (it may be from before the split)")
    let recoveredAt = unread.recoveredAt
    try? FileManager.default.removeItem(at: copyFile)
    let afterCleanup = MemoryStore()
    expect(afterCleanup.keptCopy == nil && afterCleanup.recoveredAt == recoveredAt && recoveredAt != nil,
           "the copy removed: the line goes, the time it was kept stays for KnowledgeSync (no tombstones)")
    try? Data("{not memory".utf8).write(to: MemoryStore.file)
    try? FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: MemoryStore.file.path)
    let sealed = MemoryStore()
    expect(!sealed.update { $0.profile = "lost?" } && MemoryStore.copies().isEmpty && sealed.keptCopy == nil,
           "a memory.json that cannot be copied either is never written over")
    try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: MemoryStore.file.path)
    expect((try? String(contentsOf: MemoryStore.file, encoding: .utf8)) == "{not memory", "it stays as it was")
    try? FileManager.default.removeItem(at: MemoryStore.recoveredFile)
    store.update { $0 = moved.snapshot }
    let chatsBefore = ChatLink.shared.conversations
    ChatLink.shared.conversations = { chat.conversations }
    let fromOpen = Enterprise.closedReads(room: open.id, account: school), fromLocked = Enterprise.closedReads(room: locked.id, account: school)
    let lockedRecord = ChatPaths.dir + "/\(locked.id.uuidString).json", otherRecord = ChatPaths.dir + "/\(otherOrg.id.uuidString).work"
    expect(fromOpen.contains(MemoryStore.enterpriseFile.path) && fromOpen.contains(lockedRecord) && fromOpen.contains(otherRecord)
           && fromOpen.contains(NativeSessions.directory(locked.id).path) && !fromOpen.contains { $0.contains(open.id.uuidString) || $0.contains(personalRoom.id.uuidString) }
           && fromLocked.contains(MemoryStore.enterpriseFile.path) && !fromLocked.contains(lockedRecord) && fromLocked.contains(otherRecord),
           "an open chat's AI may not read the facts' file or any Enterprise chat; an Enterprise chat's AI may read its organization's, not another's")
    ChatLink.shared.conversations = chatsBefore
    chat.change(locked.id) { $0.turns[0].question = "그거 잊어. 기억 고쳐" }
    let openFix = link.call("memory_replace", ["id": saved.shortID, "text": "학교 일정으로 바꿈"], context: schoolSession(locked.id))
    expect(openFix["isError"] as? Bool == true && toolText(openFix).contains("changes only the facts saved in its organization's chats")
           && link.call("memory_forget", ["id": saved.shortID], context: schoolSession(locked.id))["isError"] as? Bool == true
           && fact(saved.id) == "COMSOL과 MATLAB을 씀", "an Enterprise chat cannot change a fact every AI reads")
    expect(link.call("memory_replace", ["id": schoolFact.shortID, "text": "학교 과제 마감은 월요일"], context: schoolSession(locked.id))["isError"] as? Bool == false
           && fact(schoolFact.id) == "학교 과제 마감은 월요일" && store.snapshot.items.first { $0.id == schoolFact.id }?.lock?.organization == "school",
           "it changes its own organization's facts, which keep the lock")
    chat.change(open.id) { $0.turns[$0.turns.count - 1].question = "그거 잊어" }
    expect(link.call("memory_forget", ["id": schoolFact.shortID], context: session(open.id))["isError"] as? Bool == true && fact(schoolFact.id) != nil,
           "an open chat cannot see or forget an Enterprise fact")
    chat.change(open.id) { $0.turns[$0.turns.count - 1].question = "다음 실험은?" }
    chat.change(locked.id) { $0.turns[0].question = "이거 기억해: 학교 과제" }
    let reused = link.call("remember", ["text": "학교 과제 마감은 월요일"], context: schoolSession(locked.id))
    expect(toolText(reused).contains("[\(schoolFact.shortID)]") && store.snapshot.items.filter { $0.text == "학교 과제 마감은 월요일" }.count == 1,
           "(asked to remember again in its chat: the same fact)")
    store.remove(schoolFact.id)

    // A new fact like a saved one: the answer shows that one with its id, how to fold them into one, and how full memory is.
    chat.change(open.id) { $0.turns[$0.turns.count - 1].question = "다음을 기억해 줘." }
    func said(_ reply: [String: Any]) -> String { ((reply["content"] as? [[String: Any]])?.first?["text"] as? String) ?? "" }
    let alike = said(link.call("remember", ["text": "COMSOL과 MATLAB 둘 다 매일 씀"], context: session(open.id)))
    let added = store.snapshot.items.last!
    expect(alike.hasPrefix("Saved to memory: [\(added.shortID)] COMSOL과 MATLAB 둘 다 매일 씀") && alike.contains("Similar saved facts:\n- [\(saved.shortID)] COMSOL과 MATLAB을 씀 (")
           && alike.contains("first remove this new one ([\(added.shortID)]) with memory_forget, then change that one with memory_replace")
           && alike.contains("Memory use: 2 of 300 facts;") && alike.contains("of 6000 characters") && !alike.contains("Over that budget") && !alike.contains("Nearly full"),
           "a fact like a saved one: the answer names it by id, says to forget this one and then replace that one, and shows how full memory is")
    let again = link.call("remember", ["text": "comsol과 matlab을 씀"], context: session(open.id))
    expect(again["isError"] as? Bool == false && said(again).hasPrefix("Already in memory: [\(saved.shortID)] COMSOL과 MATLAB을 씀")
           && said(again).contains("Memory use: 2 of 300 facts;") && store.snapshot.items.count == 2, "the same fact again: the saved one's id and how full memory is")
    let apart = said(link.call("remember", ["text": "San Jose에 살고 Caltrain을 탐"], context: session(open.id)))
    expect(apart.hasPrefix("Saved to memory: [") && !apart.contains("Similar saved facts") && !apart.contains("memory_replace") && apart.contains("3 of 300 facts"),
           "an unrelated fact: no similar facts and no advice, only how full memory is")
    expect(MemoryStore.similar("Python 씀", in: store.snapshot.items).isEmpty && MemoryStore.similar("COMSOL 씀", in: store.snapshot.items).map(\.id).contains(saved.id)
           && MemoryStore.similar("COMSOL MATLAB", in: (0..<5).map { MemoryItem(text: "COMSOL MATLAB \($0)") }).count == 3,
           "a shared short word alone is not similar; at most 3 similar facts")

    // Undo under the answer ("기억 고침/기억 지움 + 취소"): every change of this message goes back from history, newest first.
    let message = link.newestTurn(open.id)
    func text(_ id: UUID) -> String? { store.snapshot.items.first { $0.id == id }?.text }
    _ = link.call("memory_replace", ["id": saved.shortID, "text": "COMSOL만 씀"], context: session(open.id))
    _ = link.call("memory_replace", ["id": saved.shortID, "text": "COMSOL과 Python을 씀"], context: session(open.id))
    _ = link.call("memory_forget", ["id": added.shortID], context: session(open.id))
    let shown = store.snapshot.history.filter { $0.turn == message }
    expect(shown.count == 3 && text(saved.id) == "COMSOL과 Python을 씀" && text(added.id) == nil, "the message's changes are what its line shows")
    expect(!store.undo(shown[0].id) && text(saved.id) == "COMSOL과 Python을 씀", "an earlier change of a fact changed again since does not undo over the newer one")
    expect(store.undo(shown[2].id) && text(added.id) == "COMSOL과 MATLAB 둘 다 매일 씀" && store.undo(shown[1].id) && store.undo(shown[0].id)
           && text(saved.id) == "COMSOL과 MATLAB을 씀" && store.snapshot.history.filter { $0.turn == message }.isEmpty
           && store.snapshot.items.map(\.id) == [saved.id, added.id, store.snapshot.items[2].id],
           "Undo puts forgotten and replaced facts back as they were, in their place, and the line goes away")
    // A→B→C→B: the fact reads B again, but the first change is not its latest, so its Undo does not wipe the later ones.
    _ = link.call("memory_replace", ["id": saved.shortID, "text": "COMSOL만 씀"], context: session(open.id))
    _ = link.call("memory_replace", ["id": saved.shortID, "text": "MATLAB만 씀"], context: session(open.id))
    _ = link.call("memory_replace", ["id": saved.shortID, "text": "COMSOL만 씀"], context: session(open.id))
    let loop = store.snapshot.history.suffix(3).map(\.id)
    expect(!store.undo(loop[0]) && text(saved.id) == "COMSOL만 씀" && store.undo(loop[2]) && store.undo(loop[1]) && store.undo(loop[0])
           && text(saved.id) == "COMSOL과 MATLAB을 씀", "an older change whose fact reads the same again is undone only after the later ones")
    // Forget, save the same words again, then undo the forget: no second copy.
    _ = link.call("memory_forget", ["id": added.shortID], context: session(open.id))
    let forgot = store.snapshot.history.last!.id
    _ = link.call("remember", ["text": "COMSOL과 MATLAB 둘 다 매일 씀"], context: session(open.id))
    let resaved = store.snapshot.items.last!
    expect(!store.undo(forgot) && store.snapshot.items.filter { $0.text == "COMSOL과 MATLAB 둘 다 매일 씀" }.count == 1,
           "undoing a forget is refused when the same words were saved again")
    _ = link.call("memory_forget", ["id": resaved.shortID], context: session(open.id))
    let dropped = store.snapshot.history.last!.id
    expect(store.undo(forgot) && store.undo(dropped) == false && text(added.id) == "COMSOL과 MATLAB 둘 다 매일 씀", "(put back for the rest)")

    expect(!offered(open.id, "memory_search"), "every fact fits: no memory_search")
    // Many facts: those that match the message, within the limit.
    store.update { data in
        data.items += (0..<200).map { MemoryItem(text: "잡다한 사실 번호 \($0) 입니다 그리고 조금 더 긴 설명을 붙여서 길이를 늘립니다") }
        data.items.append(MemoryItem(text: "트랜스듀서 공진 주파수는 2 MHz"))
    }
    let many = MemoryStore.rule(store.snapshot, question: "트랜스듀서 공진 주파수 얼마였지?")
    expect(many.contains("2 MHz") && many.contains("others left out") && many.count < MemoryStore.profileLimit + MemoryStore.itemsLimit + 800,
           "over the limit: the matching facts go first and the rest is cut")
    var oldFood = MemoryItem(text: "음식: 땅콩 알레르기"); oldFood.scope = .personal
    var crowded = store.snapshot; crowded.items.insert(oldFood, at: 0)
    expect(MemoryStore.rule(crowded, question: "점심 추천해 줘").contains("땅콩 알레르기"),
           "over the limit: an old personal fact on the message's topic goes first too, not cut as the oldest")
    let found = said(link.call("memory_search", ["query": "공진 주파수"], context: session(open.id)))
    expect(offered(open.id, "memory_search") && many.contains("memory_search finds them") && found.contains("2 MHz") && !found.contains("잡다한"),
           "facts left out: memory_search finds those that match")
    // Usage (memory plan 1): memory_search counts the facts it found in memory/usage.json, an organization's fact by id
    // only; memory.json and its history stay as they were, and a damaged usage.json is copied aside and started again.
    var orgFact = MemoryItem(text: "학교 장비 공진 주파수는 3 MHz"); orgFact.lock = locked.enterpriseLock
    store.update { $0.items.append(orgFact) }
    let resonance = store.snapshot.items.first { $0.text == "트랜스듀서 공진 주파수는 2 MHz" }!
    let memoryBytes = try? Data(contentsOf: MemoryStore.file), changes = store.snapshot.history
    func uses(_ id: UUID) -> Int { store.usage()[id.uuidString]?.count ?? 0 }
    let usedBefore = (uses(resonance.id), uses(orgFact.id)), lastBefore = store.usage()[resonance.id.uuidString]?.lastUsed ?? .distantPast
    let searchedAt = Date()
    _ = link.call("memory_search", ["query": "공진 주파수"], context: session(open.id))
    let schoolFound = said(link.call("memory_search", ["query": "공진 주파수"], context: schoolSession(locked.id)))
    let use = store.usage()[resonance.id.uuidString]
    expect(schoolFound.contains("3 MHz") && uses(resonance.id) == usedBefore.0 + 2 && uses(orgFact.id) == usedBefore.1 + 1
           && use.map { $0.lastUsed >= searchedAt && $0.lastUsed > lastBefore } == true && use?.recentChats.prefix(2) == [locked.id, open.id]
           && store.usage()[store.snapshot.items.first { $0.text.hasPrefix("잡다한") }!.id.uuidString] == nil,
           "memory_search counts each fact it found (an organization's only where it is found), with its chat first")
    UsageLog.shared.flush()
    let usageText = (try? String(contentsOf: MemoryStore.usageFile, encoding: .utf8)) ?? ""
    expect(usageText.contains(orgFact.id.uuidString) && !usageText.contains("MHz") && !usageText.contains("School")
           && (try? Data(contentsOf: MemoryStore.file)) == memoryBytes && store.snapshot.history == changes,
           "the saved uses keep ids only and leave memory.json and its history as they were")
    try! Data("garbage".utf8).write(to: MemoryStore.usageFile)
    UsageLog.shared.forget()
    expect(store.usage().isEmpty, "a damaged memory usage.json is read as empty")
    expect(said(link.call("memory_search", ["query": "공진 주파수"], context: session(open.id))).contains("2 MHz"), "a damaged usage.json never stops the search")
    UsageLog.shared.flush()
    expect(uses(resonance.id) == 1 && (try? String(contentsOf: MemoryStore.usageFile, encoding: .utf8))?.contains(resonance.id.uuidString) == true
           && unreadableUsage(MemoryStore.file.deletingLastPathComponent()).contains("garbage")
           && (try? Data(contentsOf: MemoryStore.file)) == memoryBytes,
           "a damaged memory usage.json is copied aside and started again")
    store.remove(orgFact.id)
    let over = said(link.call("remember", ["text": "드립 커피를 좋아함"], context: session(open.id)))
    expect(over.hasPrefix("Saved to memory:") && over.contains("205 of 300 facts") && over.contains("Over that budget") && !over.contains("Nearly full"),
           "over the prompt budget: saved, with a warning only")
    store.update { data in data.items += (0..<(MemoryStore.maxItems - 1 - MemoryStore.count(data.items, organization: nil))).map { MemoryItem(text: "채우기 \($0)") } }
    let last = link.call("remember", ["text": "마지막 한 줄"], context: session(open.id))
    expect(last["isError"] as? Bool == false && said(last).contains("300 of 300 facts") && said(last).contains("Nearly full"), "near the limit: still saved, with a warning")
    let full = link.call("remember", ["text": "넘치는 한 줄"], context: session(open.id))
    expect(full["isError"] as? Bool == true && said(full).contains("Memory is full") && MemoryStore.count(store.snapshot.items, organization: nil) == MemoryStore.maxItems,
           "at the limit new facts are still refused")
    // Each organization's facts count apart, with their own limit: a full open memory never refuses an Enterprise chat, an
    // organization's full memory never refuses an open chat, and the refusal says which one is full.
    let orgNote = toolText(link.call("remember", ["text": "조직 기억은 따로 셈"], context: schoolSession(locked.id)))
    expect(orgNote.hasPrefix("Saved to memory:") && orgNote.contains("of 300 facts saved in this organization's chats;"),
           "the open memory full: an Enterprise chat still saves, counted against its organization's limit")
    let org = locked.enterpriseLock!
    store.update { data in
        let have = MemoryStore.count(data.items, organization: org.organization)
        data.items += (0..<(MemoryStore.maxItems - have)).map { MemoryItem(text: "조직 채우기 \($0)", lock: org) }
    }
    let orgFull = link.call("remember", ["text": "넘치는 조직 한 줄"], context: schoolSession(locked.id))
    expect(orgFull["isError"] as? Bool == true && said(orgFull).contains("This organization's memory is full") && !said(orgFull).hasPrefix("Memory is full"),
           "the organization's memory full: its chat is refused with the reason")
    store.remove(store.snapshot.items.last { $0.lock == nil && $0.text.hasPrefix("채우기") }!.id)
    let openAgain = link.call("remember", ["text": "열린 방은 조직 사실과 따로 셈"], context: session(open.id))
    expect(openAgain["isError"] as? Bool == false && said(openAgain).contains("300 of 300 facts;"),
           "300 of the organization's facts saved: an open chat still saves up to its own 300")
    store.update { $0.items.removeAll { $0.text.hasPrefix("조직 채우기") || $0.text == "조직 기억은 따로 셈" } }
    _ = link.call("memory_forget", ["id": added.shortID], context: session(open.id))
    _ = link.call("remember", ["text": "자리를 채운 한 줄"], context: session(open.id))
    expect(!store.undo(store.snapshot.history.last!.id) && text(added.id) == nil, "Undo of a forget never goes over the limit")
    store.update { $0.enabled = false }
    expect(chat.memoryRule(claude, chat: open.id).isEmpty && !offered(open.id), "memory off: nothing given, nothing saved")
    print("PASS: memory (profile and facts with short ids, remember only when asked and only for its own message, replace/forget with Undo, similar facts and usage, Enterprise facts only for their organization, memory_search, no secrets or repeats, limits, off)")
}
