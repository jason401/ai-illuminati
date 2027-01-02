import Cocoa
import PDFKit
import SwiftUI
import WebKit
import AIChatRecords
import AIRemote
import AILocalization
import AIAccounts
import AIWorkspace
import AIRuntime
@testable import AIProjects
@testable import AIChat

// Offscreen fixture rendering only: no real chats, credentials, AI calls or screen capture.
@main struct ChatPreview {
    static func main() throws {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        ChatScreensApp.connect()   // the app's screens in the chat window, as main.swift connects them
        AppLanguage.current = ProcessInfo.processInfo.environment["CHAT_LANGUAGE"] == "ko" ? .korean : .english
        UserDefaults.app.set(["ai-face"], forKey: "mcpOff")
        let output = URL(fileURLWithPath: CommandLine.arguments[1])
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let previewPermissions = CommandLine.arguments.contains("--permission-rules")
        let previewJobs = CommandLine.arguments.contains("--jobs")
        var conversation = Conversation()
        conversation.title = "Window spacing preview"
        if previewJobs {
            // The fixture uses the renderer's PID for recovery. No commands are launched.
            let commands = ["zsh tools/tests/run_mode2.sh --affected app/modules/AIChat/ChatWindow.swift app/modules/AIProjects/Jobs.swift",
                            "comsol batch -inputfile transducer.mph -outputfile sweep.mph", "make", "python3 tools/check_sweep.py"]
            let pid = getpid()
            let jobs = commands.enumerated().map { index, command in
                JobLink.Job(id: "job-\(index)", room: conversation.id, command: command, folder: output.path, log: "",
                            pid: pid, pidStart: JobLink.startTime(pid)!, started: Date().addingTimeInterval(-[4_500, 670, 47, 3][index]))
            }
            try FileManager.default.createDirectory(atPath: AccountStore.supportDir, withIntermediateDirectories: true)
            try JSONEncoder().encode(jobs).write(to: URL(fileURLWithPath: AccountStore.supportDir + "/jobs.json"))
        }
        let model = AppModel(persist: false)
        let chat = Discussion(model: model)
        var turn = ChatTurn(question: "Can we make the top spacing more compact?")
        turn.mode = 0
        turn.final = "The sidebar starts closer to the title bar. The conversation header remains readable, with room to drag the window."
        turn.finalBy = "Preview AI"
        if CommandLine.arguments.contains("--debate") {
            turn.modeVersion = 2; turn.mode = 1
            turn.debateFocus = "How much space should we keep above the first sidebar row?"
            turn.endReason = """
            Both reviewers agreed to align the first row with the conversation header.
            The compact layout still leaves enough room to drag the window.
            Hiding the sidebar keeps the conversation title in the same position.
            No spacing changes remain to discuss.
            """
        }
        if CommandLine.arguments.contains("--markdown") {
            turn.final = "Memory first.\n\n## Models\n\n| Model | Memory | Time |\n|---|---|---|\n| SD 1.5 | 2~4GB | 10~20s |\n| **SDXL** | 7~9GB | 30s~1min |\n\n---\n### Notes\nKeep ~~old~~ text and `a~b` code."
        }
        if CommandLine.arguments.contains("--skills") {
            turn.question = "Save this as a skill. Update the review skill. Delete the obsolete skill."
            turn.final = "I saved the new workflow, updated the review checklist, and deleted the obsolete procedure."
            let store = SkillStore.shared
            _ = store.save(name: "review", description: "Review a checklist", body: "Read the checklist.", by: .user)
            _ = store.save(name: "obsolete", description: "Former procedure", body: "Follow the previous process.", by: .user)
            _ = store.save(name: "workflow", description: "Save a workflow", body: "Record each step.", by: .user, turn: turn.id)
            _ = store.save(name: "review", description: "Review a checklist", body: "Verify each check.", by: .user, turn: turn.id)
            _ = store.delete("obsolete", turn: turn.id)
        }
        if CommandLine.arguments.contains("--pictures") {
            // AI pictures where their markers are: one alone, two on a line, a missing one and one with no place (listed below).
            func picture(_ n: Int, _ color: String, _ w: Int, _ h: Int) -> ChatImage? {
                let svg = "<svg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 \(w) \(h)' width='\(w)' height='\(h)'><rect width='\(w)' height='\(h)' fill='\(color)'/><text x='20' y='60' font-size='48' fill='white'>\(n)</text></svg>"
                return Pictures.render(svg: svg).flatMap { try? ImageStore.importImage($0, name: "picture-\(n).png", conversationID: conversation.id) }
            }
            turn.final = "Here is the layout:\n\n[Picture 1]\n\nAnd the two options side by side:\n\n[Picture 2] [Picture 3]\n\nA lost one: [Picture 9]\n\n[Picture 9]\n\nThat is all."
            turn.finalImages = [picture(1, "#3b6ea5", 800, 450), picture(2, "#a5573b", 400, 400), picture(3, "#3ba56a", 400, 300), picture(4, "#7a3ba5", 300, 300)].compactMap { $0 }
        }
        if CommandLine.arguments.contains("--parallel") {
            // Several AIs at once: one finished, one still writing, one failed (CHAT_STACKED=1: one under the other).
            turn.question = "Which plot style reads better for the paper?"
            turn.answerOrder = ["c", "g", "m"]; turn.answerNames = ["Claude (School)", "ChatGPT (School)", "Gemma 4 E4B"]
            turn.final = "**Line plot** with shared axes.\n\n- Easier to compare the three samples\n- Keeps the 2 MHz peak visible"
            turn.finalBy = "Claude (School)"; turn.finalAccountID = "c"
            turn.partials = ["g": "A small-multiples layout could work, because each sample"]
            var failed = ChatTurn.Entry(round: 1, speaker: "Gemma 4 E4B", text: "Ollama is not running.", failed: true); failed.accountID = "m"
            turn.moreAnswers = [failed]
            turn.status = "ChatGPT (School) answering…"
            if !CommandLine.arguments.contains("--three") { turn.answerOrder = ["c", "g"]; turn.moreAnswers = nil }
            UserDefaults.app.set(ProcessInfo.processInfo.environment["CHAT_STACKED"] != "1", forKey: "answersSideBySide")
        }
        if CommandLine.arguments.contains("--digest") {
            // Views summed up: the summary, one chip per AI with its stance (one failed, one without a stance), one chip picked.
            // CHAT_DIGEST_OPEN=1: "Show all" pressed, the answers below.
            turn.question = "Should the transducer paper go to TUFFC or JASA?"
            turn.answerOrder = ["c", "g", "x", "m"]; turn.answerNames = ["Claude (School)", "ChatGPT (School)", "Gemini", "Gemma 4 E4B"]
            turn.final = "**TUFFC**: the device is the contribution, and the readers build transducers."
            turn.finalBy = "Claude (School)"; turn.finalAccountID = "c"
            turn.moreAnswers = [ChatTurn.Entry(round: 1, speaker: "ChatGPT (School)", text: "TUFFC, but only with the array results added.", failed: false, accountID: "g"),
                                ChatTurn.Entry(round: 1, speaker: "Gemini", text: "JASA reaches the neuromodulation readers.", failed: false, accountID: "x"),
                                ChatTurn.Entry(round: 1, speaker: "Gemma 4 E4B", text: "Ollama is not running.", failed: true, accountID: "m")]
            turn.digest = "**Conclusion:** TUFFC fits better; two of three views point there.\n\n**Split:** Gemini prefers JASA for its audience."
            turn.digestBy = "ChatGPT (School)"
            turn.digestStances = ["Claude (School)": "TUFFC", "ChatGPT (School)": "TUFFC, conditional"]
            turn.answersOpen = ProcessInfo.processInfo.environment["CHAT_DIGEST_OPEN"] == "1" ? true : nil
            if CommandLine.arguments.contains("--answers-panel") {
                turn.question = "어느 학술지에 투고할까?\n두 곳의 독자층도 비교해 줘."
                turn.digest = "**결론**  세 명 중 두 명이 TUFFC를 추천했어.\n\n**갈린 점**  Gemini는 독자층을 고려해 JASA를 골랐어."
                turn.digestStances = ["Claude (School)": "TUFFC", "ChatGPT (School)": "조건부 TUFFC"]
                turn.moreAnswers?[0].text = "**TUFFC**를 추천해. 소자 설계와 측정 결과가 논문의 핵심이라면 이쪽 독자에게 더 잘 맞아.\n\n다만 투고 전에 두 가지를 확인해 봐.\n\n- 기존 소자와 같은 조건에서 비교했는지\n- 측정 오차를 함께 제시했는지"
                if CommandLine.arguments.contains("--find-answer") {
                    let sections = (1...8).map { "### 비교 항목 \($0)\n동일한 조건에서 소자의 특성과 반복 측정 결과를 비교해." }
                    let table = "항목 | 조건\n--- | ---\n온도 | 실온\n\n"
                    turn.moreAnswers?[0].text = table + sections.joined(separator: "\n\n") + "\n\n### 투고 전 확인\n측정 오차를 함께 제시해."
                }
                turn.moreAnswers?[0].model = "GPT-5"
                turn.answeredAt = Date()
            }
        }
        if CommandLine.arguments.contains("--progress") {
            // Project work under way: 12 minutes in, quiet for 3, a plan with a step added after a failing test.
            turn.question = "Add the progress display from the plan."
            turn.final = nil; turn.finalBy = nil
            turn.askedAt = Date().addingTimeInterval(-12 * 60); turn.lastActivityAt = Date().addingTimeInterval(-3 * 60 - 5)
            turn.status = "Claude (School) · working on project"; turn.activity = "Running a command…"
            turn.plan = [WorkStep(text: "Read the status line code", status: .done), WorkStep(text: "Add work_plan tool", status: .done),
                         WorkStep(text: "Fix the failing handoff test", status: .doing), WorkStep(text: "Build the app", status: .todo),
                         WorkStep(text: "Review: ChatGPT (School)", status: .todo)]
            turn.planNote = "a test failed, added a fix step"
            turn.waitingApproval = CommandLine.arguments.contains("--waiting") ? true : nil
        }
        if CommandLine.arguments.contains("--goal") {
            // The goal card above the message box: 7 items in every state, one in progress with a project_run line in its step.
            // CHAT_GOAL_OPEN=1: unfolded; CHAT_GOAL_STATE=error (stopped by an error), blocked (waiting for the user: unfolds by
            // itself) or approval (an approval card in the chat: folds by itself).
            var goal = ChatGoal(title: "Goal card above the message box", items: ChatGoal.parseItems([
                ["text": "Add started/ended to goal items"], ["text": "Make the GoalDock card"], ["text": "Move it above the message box"],
                ["text": "Microphone permission on the real Mac"], ["text": "Old iPhone layout"], ["text": "Render previews"], ["text": "Commit and push"]])!)
            let now = Date()
            func set(_ i: Int, _ state: ChatGoal.Item.State, started: TimeInterval?, ended: TimeInterval? = nil) {
                if let started { goal.items[i].move(to: .doing, now: now.addingTimeInterval(-started)) }
                goal.items[i].move(to: state, now: ended.map { now.addingTimeInterval(-$0) } ?? now)
            }
            set(0, .done, started: 1500, ended: 1260); goal.items[0].evidence = "commit 4d0d467, testChatGoal passes"
            set(1, .done, started: 1250, ended: 400); goal.items[1].evidence = "commit 9a1b2c3"
            set(2, .doing, started: 380)
            set(3, .blocked, started: nil); goal.items[3].reason = "Grant the microphone permission in System Settings"
            set(4, .skipped, started: nil); goal.items[4].reason = "iPhone는 이번에 빼"
            switch ProcessInfo.processInfo.environment["CHAT_GOAL_STATE"] {
            case "error": goal.pausedBy = "error"; goal.pauseReason = "Claude (School): socket closed while answering"
            case "blocked":
                // Every other item done: only the user's part is left.
                for i in [2, 5, 6] { set(i, .done, started: 300, ended: 60) }
                goal.items[2].evidence = "commit 85de65b"; goal.items[5].evidence = "render_chat.sh --goal"; goal.items[6].evidence = "commit 1a2b3c4"
                goal.settle()
            case "approval":
                var request = ProjectApproval(room: conversation.id, run: UUID(), title: "프로젝트 실행 / Run project command",
                                              detail: "Runs outside the AI sandbox as your user.\n/bin/zsh tools/tests/run_mode2.sh")
                request.command = "test: /bin/zsh tools/tests/run_mode2.sh"
                ProjectCenter.shared.requests = [request]
            default: break
            }
            conversation.goal = goal
            if var plan = turn.plan, let i = plan.firstIndex(where: { $0.status == .doing }) {
                plan[i].sub = "[3/7] swift tests"; plan[i].subStarted = now.addingTimeInterval(-47); turn.plan = plan
            }
            GoalDock.startsUnfolded = ProcessInfo.processInfo.environment["CHAT_GOAL_OPEN"] == "1"
            // Goal turns (ChatTurn.goalNote): their steps fold into one line; CHAT_GOAL_TURN_OPEN=1 unfolds them.
            turn.goalNote = "#3 " + L("진행 중", "in progress")
            GoalTurnLine.startsUnfolded = ProcessInfo.processInfo.environment["CHAT_GOAL_TURN_OPEN"] == "1"
        }
        conversation.turns = [turn]
        if CommandLine.arguments.contains("--goal") {
            var earlier = ChatTurn(question: "Goal 카드 1/3 해줘")
            earlier.final = "Done: the goal items keep their times and the GoalDock card is above the message box."
            earlier.finalBy = "Claude (School)"
            earlier.goalNote = "#1 " + L("완료", "done") + " · #2 " + L("완료", "done") + " · #4 " + L("네가 할 일", "for you")
            earlier.plan = [WorkStep(text: "Read ChatGoal and the composer", status: .done), WorkStep(text: "Add started/ended", status: .done),
                            WorkStep(text: "Make GoalDock", status: .done), WorkStep(text: "Review: ChatGPT (School)", status: .done)]
            conversation.turns = [earlier, turn]
        }
        chat.conversations = [conversation]; chat.currentID = conversation.id
        if CommandLine.arguments.contains("--find-answer") {
            chat.navigation.findOpen = true; chat.navigation.findText = "측정 오차"; chat.findStep(0)
        } else if CommandLine.arguments.contains("--digest") {
            chat.navigation.showAnswer(turn: turn.id, speaker: "ChatGPT (School)")
        }
        // --picks: the message box's account, model and thinking picked by hand (else all Auto).
        if CommandLine.arguments.contains("--picks") {
            model.accounts = [Account(id: "preview-claude", provider: .claude, name: "Claude (학교)")]
            chat.configure { $0.mode = 0; $0.soloAccountID = "preview-claude"; $0.memberIDs = ["preview-claude"]; $0.model = "opus"; $0.effort = "high" }
        } else if CommandLine.arguments.contains("--auto") {
            model.accounts = [Account(id: "preview-claude", provider: .claude, name: "Claude (학교)")]
            chat.configure { $0.mode = 0 }
        }
        if CommandLine.arguments.contains("--projects") {
            // The sidebar by project: a repository with a chat, its meeting and a TODO chat; a folded one; a plain chat.
            let repo = ProjectBinding(root: "/tmp/preview/AI Illuminati", common: "/tmp/preview/AI Illuminati/.git", remote: "origin", remoteURL: "")
            if previewPermissions {
                let rules = PermissionRules.shared
                rules.remember(["Bash(make test)", "WebFetch(domain:docs.example.org)"], .project, room: conversation.id, project: repo, card: "Claude (Personal)")
                rules.remember(["Bash(swift test --filter PermissionRulesTests --scratch-path /tmp/preview/swift-tests)", "WebFetch(domain:example.org)"],
                               .chat, room: conversation.id, project: nil, card: nil)
            }
            let face = ProjectBinding(root: "/tmp/preview/AI Face", common: "/tmp/preview/AI Face/.git", remote: "origin", remoteURL: "")
            // A documents project (no Git): its folder has no branch badge.
            let papers = ProjectBinding(root: "/tmp/preview/Papers", common: "/tmp/preview/Papers", remote: "", remoteURL: "", kind: ProjectBinding.documentsKind)
            func linked(_ title: String, _ project: ProjectBinding) -> Conversation {
                var c = Conversation(); c.title = title; c.turns = [ChatTurn(question: title)]
                c.workspace = WorkspaceBinding(roots: [WorkspaceRoot(path: project.root, directory: true, writable: true)], project: project)
                return c
            }
            conversation.workspace = WorkspaceBinding(roots: [WorkspaceRoot(path: repo.root, directory: true, writable: true)], project: repo)
            conversation.pinned = true
            var meeting = Conversation(); meeting.title = "Meeting"; meeting.turns = [ChatTurn(question: "Sidebar structure: folders or chats?")]
            meeting.meetingOf = MeetingLink(room: conversation.id, turn: turn.id)
            let todoRoom = linked("TODO · Drag and drop PDFs", repo)
            let item = CommandLine.arguments.contains("--empty-board") ? nil : try? TodoStore.shared.add(title: "Drag and drop PDFs", project: repo, projectName: "AI Illuminati")
            if let item { try? TodoStore.shared.change(item.id) { $0.room = todoRoom.id; $0.state = .review; $0.result = "PDFs dropped on a chat attach like photos; the full test passed." } }
            if CommandLine.arguments.contains("--inbox") || CommandLine.arguments.contains("--asked") {
                // With the inbox (or --asked, for the project's TODO panel): a TODO waiting for a decision, its answer box in the panel;
                // with --asked also one waiting its turn.
                if CommandLine.arguments.contains("--asked") { _ = try? TodoStore.shared.add(title: "Show the work folder once", project: repo, projectName: "AI Illuminati") }
                let json = #"{"kind":"choice","blocked":false,"reason":"Two ways to keep the order of dropped files.","items":[{"text":"Which order?","options":["As dropped","By name"],"recommended":"As dropped"}]}"#
                if let asked = try? TodoStore.shared.add(title: "Keep the drop order", project: repo, projectName: "AI Illuminati"),
                   let question = try? JSONDecoder().decode(TodoQuestion.self, from: Data(json.utf8)) {
                    try? TodoStore.shared.change(asked.id) { $0.state = .needsYou; $0.question = question; $0.stateSince = Date() }
                }
            }
            var notes = Conversation(); notes.title = "Todo list structure idea"; notes.turns = [ChatTurn(question: "ideas")]; notes.pinned = true
            chat.conversations = [conversation, meeting, todoRoom, linked("Face expressions", face), linked("Lamb wave draft", papers), notes]
            SidebarFold.shared.toggle("project." + face.common)
            // --working: two chats answering (one stopping) listed under Search.
            if CommandLine.arguments.contains("--working") {
                chat.runningRooms = [todoRoom.id, chat.conversations[3].id, notes.id]; chat.stoppingRooms = [notes.id]
            }
            // CHAT_BOARD=todo|info|all opens the project's folder (its whole TODO board, or Project info with the TODO panel) or every project's board.
            if let tab = ProcessInfo.processInfo.environment["CHAT_BOARD"] {
                if tab == "info" {
                    // Project info's folder list: an edited folder, a file, and a Git folder turned off (in the preview home).
                    let home = URL(fileURLWithPath: AccountStore.home), key = SidebarProjects.key(repo)
                    let notes = home.appendingPathComponent("Design notes"), spec = home.appendingPathComponent("spec.pdf"), old = home.appendingPathComponent("AI Illuminati-old")
                    try? FileManager.default.createDirectory(at: notes, withIntermediateDirectories: true)
                    try? FileManager.default.createDirectory(at: old.appendingPathComponent(".git"), withIntermediateDirectories: true)
                    try? Data("%PDF".utf8).write(to: spec)
                    _ = try? ProjectInfoStore.shared.addFolders([notes, spec, old], to: key)
                    let path = { (url: URL) in url.resolvingSymlinksInPath().standardizedFileURL.path }
                    try? ProjectInfoStore.shared.setWritable(path(notes), true, in: key, workRoot: repo.root)
                    try? ProjectInfoStore.shared.setRead(path(old), false, in: key)
                }
                chat.openBoard(project: tab == "all" ? nil : SidebarProjects.key(repo), tab: tab == "info" ? .info : .todo)
            }
        }
        if CommandLine.arguments.contains("--find") {
            // ⌘F: two turns with the words, the newer one moved to.
            var earlier = ChatTurn(question: "Which spacing did we pick for the sidebar?")
            earlier.mode = 0; earlier.final = "We kept 16 pt above the first row."; earlier.finalBy = "Preview AI"
            chat.conversations[0].turns.insert(earlier, at: 0)
            chat.navigation.findOpen = true; chat.navigation.findText = "spacing"; chat.findStep(0)
        }
        if CommandLine.arguments.contains("--search") {
            // Sidebar search: Korean words with endings, a filter menu and results with their lines.
            AppLanguage.current = .korean
            chat.conversations += searchFixtures()
            chat.navigation.sidebarSearching = true; chat.navigation.sidebarSearch = CommandLine.arguments.contains("--search-blank") ? "" : "청룡영화제"
        }
        if CommandLine.arguments.contains("--list") {
            // List marks: a work chat (Git project), an Enterprise chat and open chats.
            func listed(_ title: String, _ edit: (inout Conversation) -> Void) -> Conversation {
                var c = Conversation(); c.title = title; c.turns = [ChatTurn(question: title)]; edit(&c); return c
            }
            chat.conversations += [
                listed("AI Illuminati work") { $0.workspace = WorkspaceBinding(roots: [], project: ProjectBinding(root: "/tmp/p", common: "", remote: "", remoteURL: "")) },
                listed("Grant draft for school") { $0.enterpriseLock = EnterpriseLock(organization: "school", name: "School", lockedAt: Date()) },
                listed("Copied from the iMac") { _ in },
                listed("Weekend trip ideas") { _ in },
            ]
        }
        if CommandLine.arguments.contains("--project-approval") {
            ProjectCenter.shared.requests = [ProjectApproval(room: conversation.id, run: UUID(), title: "Run project command", detail: "Runs outside the AI sandbox as your user.\n/Example/Project\n/bin/zsh tools/tests/run_mode2.sh")]
        }
        if CommandLine.arguments.contains("--inbox") {
            // The Inbox and Unread sidebar (with --projects for a TODO result).
            func ended(_ title: String, final: String?, error: String?) -> Conversation {
                var c = Conversation(); c.title = title; c.turns = [ChatTurn(question: title)]; c.turns[0].final = final; c.turns[0].error = error; return c
            }
            let failed = ended("Weekly report", final: nil, error: "The AI stopped: out of usage")
            let answered = ended("Trip ideas", final: "Three routes along the coast, with times.", error: nil)
            var paper = ended("Lamb wave figures", final: "Which figure should I update?", error: nil)
            paper.turns[0].inputRequest = "Which figure should I update?"; paper.turns[0].answeredAt = Date()
            chat.conversations += [failed, answered, paper]
            chat.unreadRooms = [failed.id: Date(), answered.id: Date().addingTimeInterval(-120)]
            ProjectCenter.shared.requests = [ProjectApproval(room: conversation.id, run: UUID(), title: "Run project command", detail: "fixture", deadline: Date().addingTimeInterval(600))]
            chat.navigation.inboxShown = true
        }
        if ProcessInfo.processInfo.environment["CHAT_KOREAN"] == "1" { AppLanguage.current = .korean }
        if CommandLine.arguments.contains("--subrooms") {
            // Sub-rooms (SubRoomViews.swift), CHAT_SUBROOMS=waiting|running|approval|stopped|done: the split card waiting
            // for approval; two sub-rooms under way (one merged with a warning); a sub-room's command gathered here;
            // stopped (Continue/Discard); ended (folded into one row, ✓ Done).
            let state = ProcessInfo.processInfo.environment["CHAT_SUBROOMS"] ?? "running"
            let repo = ProjectBinding(root: "/tmp/preview/AI Illuminati", common: "/tmp/preview/AI Illuminati/.git", remote: "origin", remoteURL: "")
            var main = Conversation(); main.title = "Sub-room P3: screens"
            var ask = ChatTurn(question: "Do P3: the progress cards, the sidebar's sub-rooms and the gathered approval card.")
            ask.mode = 0; ask.final = state == "done" ? "Both parts are merged, the full test passed and the push is done." : nil
            ask.finalBy = "Claude (Personal)"; ask.status = ["running", "waiting", "approval"].contains(state) ? "Claude (Personal) · working on project" : ""
            ask.askedAt = Date().addingTimeInterval(-15 * 60)
            main.turns = [ask]
            main.workspace = WorkspaceBinding(roots: [WorkspaceRoot(path: repo.root, directory: true, writable: true)], project: repo)
            func part(_ n: Int, _ goal: String, _ owned: [String], _ name: String, _ edit: (inout Split.Part) -> Void) -> Split.Part {
                var p = Split.Part(n: n, room: UUID(), goal: goal, owned: owned, forbidden: [], interfaces: "", done: "tests pass")
                p.name = name; p.tree = SubWork.Tree(path: "/tmp/preview/worktrees/\(n)", branch: "sub/a1b2c3d4/\(n)", base: "")
                p.started = Date().addingTimeInterval(-Double(14 - n * 3) * 60); edit(&p); return p
            }
            let parts = [
                part(1, "Sidebar: sub-room rows and badges", ["app/modules/AIChat/SidebarProjects.swift"], "Claude (School)") { p in
                    switch state {
                    case "running", "approval": p.state = .running; p.live = true; p.sent = ["Name the row view SubRoomRow"]
                    case "stopped": p.state = .cancelled; p.finished = Date().addingTimeInterval(-60)
                    default: p.state = .merged; p.finished = Date().addingTimeInterval(-5 * 60); p.sha = "4f2a9c1e77"; p.tests = "--affected: 12 passed"; p.removed = state == "done"
                    }
                },
                part(2, "Cards: split and progress cards", ["app/modules/AIChat/SubRoomViews.swift"], "ChatGPT (School)") { p in
                    p.finished = Date().addingTimeInterval(-2 * 60); p.sha = "9b1d03aa52"; p.tests = "--affected: 8 passed"
                    switch state {
                    case "stopped": p.state = .reported
                    case "running", "approval": p.state = .merged; p.outside = ["docs/MODULES.md"]
                    default: p.state = .merged; p.removed = state == "done"
                    }
                },
            ]
            var split = Split(id: "a1b2c3d4", room: main.id, repo: repo.root, common: repo.common, auto: state != "stopped", parts: parts)
            split.mine = "Gathered approval card and the command identity"
            split.paused = state == "stopped"; split.closed = state == "done"
            var subs: [Conversation] = []
            if state != "waiting" {
                for p in parts {
                    var room = Conversation(id: p.room); room.title = "Sub-room \(p.n): " + p.goal; room.turns = [ChatTurn(question: p.goal)]
                    room.subOf = SubRoomLink(room: main.id, split: split.id, n: p.n); room.meetingOf = MeetingLink(room: main.id, turn: ask.id)
                    subs.append(room)
                }
                chat.splitRecords[main.id] = [split]
                if ["running", "approval"].contains(state) { chat.runningRooms = Set([main.id] + subs.prefix(1).map(\.id)) }
            } else {
                chat.runningRooms = [main.id]
            }
            var other = Conversation(); other.title = "Face expressions"; other.turns = [ChatTurn(question: "faces")]
            other.workspace = main.workspace
            // With the sub-rooms, a meeting and three subagent records (one working, one done, one failed) under the same chip.
            var attached: [Conversation] = []
            if ["running", "done"].contains(state) {
                var meeting = Conversation(); meeting.title = "Meeting"; meeting.turns = [ChatTurn(question: "When to switch Drive over?")]
                meeting.meetingOf = MeetingLink(room: main.id, turn: ask.id); meeting.createdAt = Date().addingTimeInterval(-40 * 60)
                attached.append(meeting)
                for (i, agent) in [("Explore", "Find the sidebar rows", true, false), ("general-purpose", "Check the API", false, false),
                                   ("Plan", "Split the steps", false, true)].enumerated() {
                    var record = Conversation(); record.title = "Agent: " + agent.1; record.turns = [ChatTurn(question: agent.1)]
                    record.meetingOf = MeetingLink(room: main.id, turn: ask.id); record.createdAt = Date().addingTimeInterval(-Double(3 + i * 4) * 60)
                    record.agentOf = AgentRoomLink(room: main.id, turn: ask.id, toolUseID: "t\(i)", description: agent.1, type: agent.0,
                                                   running: agent.2 && state == "running")
                    if !(agent.2 && state == "running") { record.agentOf?.endedAt = Date(); record.agentOf?.failed = agent.3 }
                    attached.append(record)
                }
            }
            chat.conversations = [main] + subs + attached + [other]; chat.currentID = main.id
            if state == "waiting" {
                var plan = split; plan.id = ""; plan.auto = false; plan.paused = false
                for i in plan.parts.indices { plan.parts[i].state = .creating; plan.parts[i].tree = nil }
                let request = ProjectApproval(room: main.id, run: UUID(), title: "하위방으로 나누기 / Split into sub-rooms", detail: repo.root)
                chat.splitPlans[request.id] = plan
                ProjectCenter.shared.requests = [request]
            }
            if state == "approval", let first = subs.first {
                var request = ProjectApproval(room: first.id, run: UUID(), title: "프로젝트 실행 / Run project command",
                                              detail: "Runs outside the AI sandbox as your user.\n/tmp/preview/worktrees/1\n/bin/zsh tools/tests/run_mode2.sh --affected app/modules/AIChat/SidebarProjects.swift")
                request.command = "test-affected: /bin/zsh tools/tests/run_mode2.sh --affected app/modules/AIChat/SidebarProjects.swift"; request.same = "k"
                ProjectCenter.shared.requests = [request]
            }
        }
        if CommandLine.arguments.contains("--coordinator") || CommandLine.arguments.contains("--sidebar-pages") {
            try coordinatorScene(chat: chat)
        }
        if CommandLine.arguments.contains("--replies") {
            let name = "ChatGPT (개인)"
            let room = UUID(), now = Date()
            func sample(_ question: String, _ answer: String, _ minutes: Double) -> ChatTurn {
                let at = now.addingTimeInterval(-60 * minutes)
                return ChatTurn(question: question, final: answer, finalBy: name, mode: 0, modeVersion: 2, askedAt: at, answeredAt: at.addingTimeInterval(10))
            }
            let first = sample("검색 오류 고쳐줘", "확인해 볼게.", 10)
            let second = sample("백업은 어디에 있어?", "설정에서 확인할 수 있어.", 6)
            var late = sample(CoordinatorBrief.wakeMark + " #31 done (Claude)", "검색 오류를 고쳤어. 이제 한글도 바로 찾아져.", 3)
            late.wake = true
            let order = RoomOrder(id: 31, room: UUID(), coordinator: room, text: "검색", slots: [], state: .done, originRefs: [first.id])
            late.results = [OrderResult(order, turns: [first, second])]
            var last = sample("어느 메뉴야?", "백업 메뉴를 열어 봐. 자동 저장도 켤 수 있어.", 1)
            last.replyTo = second.source("final", in: room)?.reply()
            let sent = CommandLine.arguments.contains("--sent")
            let turns = sent ? [second, last] : [first, second, late]
            var demo = Conversation(id: room, title: "코디네이터", turns: turns, configuration: ChatConfiguration(mode: 0))
            demo.coordinatorOf = "preview"
            chat.conversations = [demo]; chat.currentID = room
            if sent {
                chat.draft = "저장 간격도 바꿀 수 있어?"
                chat.draftReply = last.source("final", in: room)?.reply("자동 저장도 켤 수 있어.")
            }
            try RemotePage.html().write(to: output.appendingPathComponent("phone.html"))
            if let payload = RemoteChats.chat(chat, room, opened: false) {
                try JSONSerialization.data(withJSONObject: payload).write(to: output.appendingPathComponent("phone.json"))
            }
        }
        if CommandLine.arguments.contains("--rooms") { try roomsScene(chat: chat) }
        if let scene = ProcessInfo.processInfo.environment["CHAT_TODO_GOAL"] {
            try todoGoal(scene, chat: chat)
        }
        if CommandLine.arguments.contains("--toolbar") { return try toolbar(chat: chat, model: model, output: output) }
        if CommandLine.arguments.contains("--fullscreen") { return try fullScreen(chat: chat, model: model, output: output) }
        if CommandLine.arguments.contains("--right-panel") { return try rightPanel(chat: chat, model: model, output: output) }
        if CommandLine.arguments.contains("--file-links") { return try fileLinks(chat: chat, model: model, output: output) }
        if CommandLine.arguments.contains("--right-tabs") { return try rightTabs(chat: chat, model: model, output: output) }
        if CommandLine.arguments.contains("--sticky-notes") { return try stickyNotes(chat: chat, model: model, output: output) }
        for appearance in [NSAppearance.Name.darkAqua, .aqua] {
            let host = NSHostingController(rootView: ChatView(discussion: chat, model: model).environment(\.colorScheme, appearance == .darkAqua ? .dark : .light))
            host.sizingOptions = []
            let window = ChatDragWindow(contentViewController: host)
            ChatToolbar.style(window, discussion: chat)
            window.appearance = NSAppearance(named: appearance)
            window.contentMinSize = ChatViewSize.minSize
            // CHAT_WIDTH renders a narrow window (CHAT_HEIGHT a taller one); CHAT_SIDEBAR=1 peeks the sidebar there, 0 unpins it.
            let width = Double(ProcessInfo.processInfo.environment["CHAT_WIDTH"] ?? "") ?? 1040
            SidebarPin.shared.peek = ProcessInfo.processInfo.environment["CHAT_SIDEBAR"] == "1"
            SidebarPin.shared.pinned = ProcessInfo.processInfo.environment["CHAT_SIDEBAR"] != "0"
            let height = Double(ProcessInfo.processInfo.environment["CHAT_HEIGHT"] ?? "") ?? 720
            window.setContentSize(NSSize(width: width, height: height))
            for _ in 0..<5 { host.view.layoutSubtreeIfNeeded(); window.displayIfNeeded(); RunLoop.main.run(until: Date().addingTimeInterval(0.04)) }
            let theme = appearance == .darkAqua ? "dark" : "light"
            try writeBitmap(window.contentView!.superview ?? host.view, to: output.appendingPathComponent("chat-\(theme).png"))
            window.contentView = nil
            if CommandLine.arguments.contains("--tiers") {
                let panel = NSHostingView(rootView: OrderTierPanel(accounts: [])
                    .environment(\.colorScheme, appearance == .darkAqua ? .dark : .light))
                panel.appearance = NSAppearance(named: appearance)
                panel.frame.size = panel.fittingSize
                panel.layoutSubtreeIfNeeded()
                try writeBitmap(panel, to: output.appendingPathComponent("tiers-\(theme).png"))
            }
            if previewPermissions {
                // The native Menu and its popover open in separate windows. Render the popover's actual SwiftUI content.
                let panel = NSHostingView(rootView: ChatPermissionList(room: conversation.id)
                    .background(.regularMaterial).environment(\.colorScheme, appearance == .darkAqua ? .dark : .light))
                panel.appearance = NSAppearance(named: appearance)
                panel.frame.size = panel.fittingSize
                panel.layoutSubtreeIfNeeded()
                try writeBitmap(panel, to: output.appendingPathComponent("chat-permissions-\(theme).png"))
            }
            if previewJobs {
                let jobs = JobLink.shared.running(room: conversation.id)
                precondition(jobs.count == 4, "The job chip fixture did not load")
                let panel = NSHostingView(rootView: ChatJobsPanel(room: conversation.id, jobs: jobs)
                    .background(.regularMaterial).environment(\.colorScheme, appearance == .darkAqua ? .dark : .light))
                panel.appearance = NSAppearance(named: appearance)
                panel.frame.size = panel.fittingSize
                panel.layoutSubtreeIfNeeded()
                try writeBitmap(panel, to: output.appendingPathComponent("chat-jobs-\(theme).png"))
            }
        }
    }

    private static func todoGoal(_ scene: String, chat: Discussion) throws {
        let store = TodoStore.shared
        let repo = ProjectBinding(root: "/tmp/preview/Audio", common: "/tmp/preview/Audio/.git", remote: "origin", remoteURL: "")
        var room = Conversation()
        room.title = "TODO · 녹음 상태 표시"
        var turn = ChatTurn(question: "녹음 상태와 권한 안내를 추가해 줘.")
        turn.mode = 0; turn.finalBy = "Preview AI"
        turn.final = "녹음 상태 표시와 권한 안내를 추가했어."
        room.turns = [turn]
        let item = try store.add(title: "녹음 상태 표시", project: repo, projectName: "Audio")
        var goal = ChatGoal(title: item.title, items: [
            .init(id: 1, text: "메뉴 막대에 녹음 상태 표시", state: .done),
            .init(id: 2, text: "수정 요청: 권한 안내 추가", state: .done),
            .init(id: 3, text: "iPhone 화면 변경", state: .skipped),
            .init(id: 4, text: "완료 기준: 마이크 권한 확인"),
            .init(id: 5, text: "완료 기준: 입력 장치 확인")])
        goal.items[0].evidence = "commit 4d0d467 · 녹음 표시 추가"
        goal.items[1].evidence = "testPermissions 통과"
        goal.items[2].reason = "iPhone은 이번에 빼 줘"
        if scene == "board" || scene == "blocked" {
            goal.items[3].state = .blocked; goal.items[3].reason = "시스템 설정에서 마이크 접근을 허용해 줘"
            if scene == "blocked" {
                goal.items[4].state = .blocked; goal.items[4].reason = "외장 마이크를 연결해 줘"
            }
        } else if scene == "dock" {
            goal.items[3].move(to: .doing)
            goal.todoKey = item.id.uuidString + "#whole"
            room.goal = goal; GoalDock.startsUnfolded = true
        } else {
            goal.items[3].state = .done; goal.items[3].evidence = "권한 허용 및 거부 테스트 통과"
            goal.items[4].state = .done; goal.items[4].evidence = "기본 입력 장치 테스트 통과"
        }
        let lines = goal.items.map { TodoGoalSnapshot.Line(id: $0.id, text: $0.text, state: $0.state.rawValue, evidence: $0.evidence, reason: $0.reason) }
        let snapshot = TodoGoalSnapshot(total: lines.count, done: goal.doneCount, lines: lines, moved: true)
        chat.conversations = [room]; chat.currentID = room.id
        if scene == "board" {
            try store.change(item.id) { $0.state = .running }
            try store.split(item.id, steps: [.init(title: "녹음 상태 및 권한 안내", detail: "Done when: testPermissions 통과", files: [])],
                            estimatedMinutes: 60, reason: "녹음 상태와 설정 분리", finishFiles: [])
            let step = store.current.items.first { $0.piece == .step }!
            try store.change(step.id) { $0.state = .running; $0.room = room.id; $0.goal = snapshot }
            chat.openBoard(project: SidebarProjects.key(repo), tab: .todo)
            return
        }
        try store.change(item.id) { todo in
            todo.room = room.id
            if scene != "legacy" { todo.goal = snapshot }
            if scene == "blocked" {
                todo.state = .needsYou
                todo.question = TodoQuestion(kind: .approval, reason: "나머지는 끝났고, 네가 해야 할 항목만 남았어요",
                                             items: snapshot.blocked.map { .init(text: $0.label, recommended: $0.reason) })
            } else if scene == "dock" {
                todo.state = .running
            } else {
                todo.state = .review; todo.result = "녹음 상태와 권한 안내를 추가하고 마이크 입력 테스트를 마쳤어."
            }
        }
    }

    // The real chat window path (ChatToolbar.style) inside a throwaway .app bundle (render_chat.sh --toolbar): pinned, hidden
    // and peeking, dark and light. Shown at alpha 0 and ignoring the mouse, so the toolbar is installed but nothing shows on screen.
    // The peek comes from SidebarHover's tracking callbacks; leaving it and Esc close it through SidebarPin.
    private static func toolbar(chat: Discussion, model: AppModel, output: URL) throws {
        setvbuf(stdout, nil, _IONBF, 0)
        NSApp.setActivationPolicy(.accessory)
        let pin = SidebarPin.shared
        var spots: Set<String> = []
        for appearance in [NSAppearance.Name.darkAqua, .aqua] {
            let theme = appearance == .darkAqua ? "dark" : "light"
            for state in ["pinned", "hidden", "peek"] {
                pin.close(); pin.floating = false; pin.pinned = state == "pinned"
                let window = chatWindow(chat, model, appearance)
                let hover = try sidebarItem(window)
                func pointer(_ kind: NSEvent.EventType) {
                    let event = NSEvent.enterExitEvent(with: kind, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                                       context: nil, eventNumber: 0, trackingNumber: 0, userData: nil)!
                    kind == .mouseEntered ? hover.mouseEntered(with: event) : hover.mouseExited(with: event)
                    settle(window, 0.45)
                }
                if state == "peek" {
                    pointer(.mouseEntered)
                    precondition(pin.peek, "resting on the toolbar button peeks")
                }
                let button = hover.convert(hover.bounds, to: nil), zoom = window.standardWindowButton(.zoomButton)!
                let lights = zoom.convert(zoom.bounds, to: nil)
                precondition(button.minX > lights.maxX && button.minX - lights.maxX < 40 && abs(button.midY - lights.midY) < 2,
                             "the sidebar button sits right of the traffic lights: \(button) vs \(lights)")
                let header = window.toolbar!.items.last!.view as! ChatHeader
                let title = header.path.convert(header.path.bounds, to: nil)
                let slot = header.convert(header.bounds, to: nil)
                // The title starts 12pt inside the chat column (the peek floats and moves nothing), or after the button.
                checkTitle(window, header)
                if pin.showsPinned {
                    precondition(header.hitTest(NSPoint(x: header.frame.minX + 30, y: header.frame.midY)) == nil, "empty space stays native")
                }
                spots.insert("\(button)")
                try writeBitmap(window.contentView!.superview!, to: output.appendingPathComponent("toolbar-\(state)-\(theme).png"))
                print("\(theme) \(state): button \(button), traffic lights end \(lights.maxX), content top inset \(window.frame.height - window.contentLayoutRect.maxY)")
                if state == "peek" {
                    pointer(.mouseExited)
                    precondition(!pin.peek, "leaving the button closes the peek")
                    pointer(.mouseEntered)
                    precondition(pin.peek, "peeks again")
                    let esc = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                               characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)!
                    NSApp.sendEvent(esc)
                    var queued = 0
                    if pin.peek {   // local monitors may run only for events taken from the queue
                        NSApp.postEvent(esc, atStart: false)
                        while let event = NSApp.nextEvent(matching: .any, until: Date().addingTimeInterval(0.3), inMode: .default, dequeue: true) { queued += 1; NSApp.sendEvent(event) }
                    }
                    precondition(!pin.peek, "Esc closes the peek (queued events: \(queued), window \(esc.window.map { "\($0)" } ?? "nil"), visible chat windows \(NSApp.windows.filter { $0 is ChatDragWindow && $0.isVisible }.count))")
                    pointer(.mouseExited)
                }
                window.orderOut(nil); window.contentView = nil
            }
        }
        // Last (unpinning holds the peek off until the real pointer moves): a click on the toolbar button pins, a second
        // hides again, sent through the window as a real click goes.
        pin.close(); pin.pinned = false
        let window = chatWindow(chat, model, .aqua), hover = try sidebarItem(window)
        let center = hover.convert(NSPoint(x: hover.bounds.midX, y: hover.bounds.midY), to: nil)
        func click() {
            for kind in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                window.sendEvent(NSEvent.mouseEvent(with: kind, location: center, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                                    context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!)
            }
            settle(window, 0.3)
        }
        click(); let pinned = pin.pinned
        click()
        precondition(pinned && !pin.pinned, "clicking the toolbar button pins and hides (pinned after one click: \(pinned))")
        window.orderOut(nil); window.contentView = nil
        precondition(spots.count == 1, "the sidebar button stays in one place: \(spots)")
        print("PASS: toolbar sidebar button beside the traffic lights (pinned, hidden, peek; click, hover, leave and Esc)")
        try chatHeaders(chat, model, output)
    }

    // Switch rooms and resize the same window. A long name must give up width before any control goes to overflow.
    private static func chatHeaders(_ chat: Discussion, _ model: AppModel, _ output: URL) throws {
        var project = chat.current   // --jobs uses this room's id
        project.title = "Window spacing preview and toolbar layout with a long conversation title"
        var plain = Conversation()
        plain.turns = project.turns
        plain.title = project.title
        let repo = ProjectBinding(root: "/tmp/preview/AI Illuminati", common: "/tmp/preview/AI Illuminati/.git", remote: "origin", remoteURL: "")
        project.workspace = WorkspaceBinding(roots: [WorkspaceRoot(path: repo.root, directory: true, writable: true)], project: repo)
        chat.conversations = [plain, project]
        chat.currentID = plain.id
        for appearance in [NSAppearance.Name.darkAqua, .aqua] {
            let theme = appearance == .darkAqua ? "dark" : "light"
            let window = chatWindow(chat, model, appearance)
            let toolbar = window.toolbar!
            let header = toolbar.items.last!.view as! ChatHeader
            let path = header.path, controls = header.controls
            func checkMarksGap(open: Bool) {
                let marks = controls.convert(controls.bounds, to: nil)
                let toggle = header.toggle.convert(header.toggle.bounds, to: nil)
                let edge = ChatLayout.shared.placement(width: window.frame.width).chatRight
                let gap = edge - marks.maxX
                print("width \(window.frame.width), panel \(open), marks end \(marks.maxX), edge \(edge), toggle \(toggle.minX), inset \(gap)")
                precondition(RightPanel.shown(chat) == open && abs(gap - ChatHeaderLayout.marksGap) < 0.01)
            }
            func click(_ view: NSView, x: CGFloat, count: Int = 1, delay: Double = 0.2) {
                let point = view.convert(NSPoint(x: x, y: view.bounds.midY), to: nil)
                for kind in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    window.sendEvent(NSEvent.mouseEvent(with: kind, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                        windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: count, pressure: 1)!)
                }
                settle(window, delay)
            }
            // Stop tracking before an action is chosen. Nothing in these menus should run in a preview.
            func checkMenu(x: CGFloat) {
                var opened = false
                let token = NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil) { note in
                    guard let menu = note.object as? NSMenu else { return }
                    opened = true
                    let escape = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                  windowNumber: window.windowNumber, context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
                                                  isARepeat: false, keyCode: 53)!
                    NSApp.postEvent(escape, atStart: true)
                    // AppKit posts didBeginTracking before it starts its nested event loop.
                    RunLoop.main.perform(inModes: [.eventTracking, .common]) { menu.cancelTracking() }
                }
                click(controls, x: x)
                NotificationCenter.default.removeObserver(token)
                precondition(opened, "menu still opens from its short mark")
                print("menu at \(x): \(opened)")
            }
            for room in [plain, project] {
                chat.currentID = room.id
                chat.showNotesPanel(false, room: room.id)
                settle(window, 0.4)
                print("room change: \(path.convert(path.bounds, to: nil)) \(controls.convert(controls.bounds, to: nil))")
                precondition(controls.convert(controls.bounds, to: nil).maxX <= window.frame.width)
                precondition(abs(controls.frame.width - controls.intrinsicContentSize.width) < 1, "room change updates marks without resize")
                let name = room.workspace == nil ? "plain" : "project"
                var widePath: CGFloat = 0, wideControls: CGFloat = 0
                for width in [1040, ChatViewSize.minSize.width] {
                    window.setContentSize(NSSize(width: width, height: 600))
                    settle(window, 0.3)
                    let stem = "header-\(name)-\(Int(width))-\(theme)"
                    print("\(stem) window \(window.frame.width) path \(path.frame.width) fitting \(path.fittingSize.width) controls \(controls.frame.width) intrinsic \(controls.intrinsicContentSize.width)")
                    try writeBitmap(window.contentView!.superview!, to: output.appendingPathComponent(stem + ".png"))
                    let visible = toolbar.visibleItems?.compactMap(\.view) ?? []
                    precondition(visible.contains(header) && path.window === window && controls.window === window && window.frame.width == width)
                    if width == ChatViewSize.minSize.width {
                        precondition(path.frame.width < widePath && controls.frame.width >= wideControls - 1)
                    } else {
                        widePath = path.frame.width
                        wideControls = controls.frame.width
                    }
                }
                if room.workspace == nil {
                    checkMenu(x: 12)
                    var renamed = false
                    let timer = Timer(timeInterval: 0.02, repeats: true) { _ in
                        guard let modal = NSApp.modalWindow else { return }
                        modal.alphaValue = 0
                        renamed = true
                        NSApp.abortModal()
                    }
                    RunLoop.main.add(timer, forMode: .modalPanel)
                    click(path, x: 40, delay: 0.02)
                    click(path, x: 40, count: 2)
                    timer.invalidate()
                    print("rename dialog: \(renamed)")
                    precondition(renamed, "double click on the title opens Rename")
                } else {
                    checkMenu(x: controls.bounds.maxX - 12)
                }
            }
            let pin = SidebarPin.shared
            chat.conversations[1].title = "Window spacing"
            window.setContentSize(NSSize(width: 1320, height: 600))
            for pinned in [true, false] {
                pin.pinned = pinned
                for open in [false, true] {
                    if open { AutoApproval.start(AutoApproval.forever) } else { AutoApproval.stop() }
                    chat.conversations[1].workspace?.fullAuto = pinned
                    chat.showNotesPanel(open, room: project.id)
                    settle(window, 0.5)
                    let stem = "marks-\(pinned ? "pinned" : "hidden")-\(open ? "notes" : "closed")-\(theme)"
                    let title = path.convert(path.bounds, to: nil), marks = controls.convert(controls.bounds, to: nil)
                    let slot = header.convert(header.bounds, to: nil)
                    print("\(stem) slot \(slot) title \(title) marks \(marks)")
                    checkMarksGap(open: open)
                    try writeBitmap(window.contentView!.superview!, to: output.appendingPathComponent(stem + ".png"))
                    checkTitle(window, header)
                    precondition(slot.maxX > window.frame.width - 40)
                }
            }
            AutoApproval.stop()
            chat.conversations[1] = project
            chat.showNotesPanel(false, room: project.id)
            window.setContentSize(NSSize(width: ChatViewSize.minSize.width, height: 600))
            settle(window, 0.4)
            // Too narrow for the panel: the button widens the window (the screen has room) and opens Notes; again, the rail.
            click(header.toggle, x: 12, delay: 0.6)
            precondition(RightPanel.shown(chat) && RightPanel.front(chat, in: RightPanel.tabs(chat)) == .notes, "the panel opens on Notes: \(window.frame.width)")
            click(header.toggle, x: 12)
            precondition(!RightPanel.shown(chat) && RightPanel.tabs(chat) == [.notes], "the panel folds to its rail, the tab kept")
            chat.showNotesPanel(false, room: project.id)
            window.setContentSize(NSSize(width: ChatViewSize.minSize.width, height: 600))
            settle(window, 0.4)
            click(path, x: 12)
            settle(window, 0.4)
            // Project info: its title and TODO button are in the toolbar too, no header row in the content.
            precondition(chat.viewingBoard && chat.navigation.boardTab == .info && controls.intrinsicContentSize.width > 40)
            try writeBitmap(window.contentView!.superview!, to: output.appendingPathComponent("header-info-\(theme).png"))
            // Shown: the tab is in front of an open panel (the button widens a window too narrow for it).
            func todosShown() -> Bool {
                ChatPanelVisibility.todoProject(chat) != nil && RightPanel.shown(chat) && RightPanel.front(chat, in: RightPanel.tabs(chat)) == .todos
            }
            let todoShown = todosShown()
            click(controls, x: controls.bounds.midX, delay: 0.6)
            precondition(todosShown() != todoShown, "the toolbar's TODO button opens or closes its tab (\(todoShown), window \(window.frame.width))")
            click(controls, x: controls.bounds.midX, delay: 0.6)
            precondition(todosShown() == todoShown, "and back")
            window.setContentSize(NSSize(width: ChatViewSize.minSize.width, height: 600))
            chat.viewingBoard = false
            // A model starting while jobs are running: even its long chip must leave all actions in the toolbar.
            let local = Account(id: "preview-local", provider: .ollama, name: "Preview local model", model: "long-preview-model:latest")
            model.accounts = [local]
            chat.conversations[1].turns[0].finalBy = chat.label(local)
            chat.running = true
            settle(window, 0.5)
            print("busy: \(path.convert(path.bounds, to: nil)) \(controls.convert(controls.bounds, to: nil))")
            try writeBitmap(window.contentView!.superview!, to: output.appendingPathComponent("header-busy-\(theme).png"))
            print("busy path \(path.frame.width) controls \(controls.frame.width) intrinsic \(controls.intrinsicContentSize.width)")
            let closedWidth = controls.frame.width
            checkMarksGap(open: false)
            precondition(toolbar.visibleItems?.contains { $0.view === header } == true && path.window === window)
            precondition(controls.convert(controls.bounds, to: nil).maxX <= window.frame.width)
            click(header.toggle, x: 12, delay: 0.6)
            precondition(RightPanel.shown(chat))
            settle(window, 0.3)
            try writeBitmap(window.contentView!.superview!, to: output.appendingPathComponent("header-busy-notes-\(theme).png"))
            let narrowMarks = controls.convert(controls.bounds, to: nil)
            checkMarksGap(open: true)
            print("narrow marks \(narrowMarks), fitting \(controls.fittingSize), intrinsic \(controls.intrinsicContentSize)")
            let sidebar = try sidebarItem(window)
            precondition(narrowMarks.minX >= sidebar.convert(sidebar.bounds, to: nil).maxX)
            precondition(controls.fittingSize.width <= narrowMarks.width, "the compact row fits without overlapping the sidebar button")
            click(header.toggle, x: 12, delay: 0.4)
            window.setContentSize(NSSize(width: ChatViewSize.minSize.width, height: 600))
            settle(window, 0.4)
            checkMarksGap(open: false)
            precondition(controls.frame.width == closedWidth, "folding the panel restores the original marks")
            chat.running = false
            chat.conversations[1] = project
            model.accounts = []
            chat.currentID = plain.id
            settle(window, 0.2)
            window.orderOut(nil); window.contentView = nil
        }
        print("PASS: chat toolbar at minimum width, notes toggle and Project info")
    }

    // A chat's title: 12pt inside the chat column (PanelLayout's edges), or right after the sidebar button; never over the
    // sidebar or past the controls, which end 12pt inside the column.
    private static func checkTitle(_ window: NSWindow, _ header: ChatHeader) {
        let title = header.path.convert(header.path.bounds, to: nil), marks = header.controls.convert(header.controls.bounds, to: nil)
        let slot = header.convert(header.bounds, to: nil)
        let left = SidebarPin.shared.showsPinned ? ChatViewSize.sidebarWidth + 1 : 0
        let right = ChatLayout.shared.placement(width: window.frame.width).chatRight
        let start = max(slot.minX, left + ChatHeaderLayout.titleInset)
        precondition(abs(title.minX - start) < 1 && title.maxX <= marks.minX - 8 + 0.5 && marks.maxX <= right - ChatHeaderLayout.marksGap + 0.5,
                     "the title starts inside the chat column: \(title) from \(start), marks \(marks), column \(left)–\(right)")
    }

    // The right panel at several widths (render_chat.sh --right-panel): the sidebar pinned or not, the panel open or its
    // rail. Checks what folds at which width against PanelLayout, the chat's minimum, the title and a drag of the border.
    private static func rightPanel(chat: Discussion, model: AppModel, output: URL) throws {
        setvbuf(stdout, nil, _IONBF, 0)
        NSApp.setActivationPolicy(.accessory)
        var room = chat.current
        room.title = L("주간 회의 준비", "Weekly meeting prep")
        let repo = ProjectBinding(root: "/tmp/preview/AI Illuminati", common: "/tmp/preview/AI Illuminati/.git", remote: "origin", remoteURL: "")
        room.workspace = WorkspaceBinding(roots: [WorkspaceRoot(path: repo.root, directory: true, writable: true)], project: repo)
        chat.conversations = [room]; chat.currentID = room.id
        chat.sessionNote = "Claude: session resumed"
        _ = try? NoteStore.modify(room.id) { try $0.create(title: L("메모", "Memo"), text: L("- 실험 결과 검토\n- 다음 실험 일정", "- Review results\n- Next run"), by: nil) }; ChatNotes.shared.open(room.id)
        let pin = SidebarPin.shared, width = PanelWidth.shared
        width.reset()
        let window = chatWindow(chat, model, .darkAqua)
        let header = window.toolbar!.items.last!.view as! ChatHeader
        func border() -> NSView? {
            func find(_ view: NSView) -> NSView? { view is PanelResizeBorder.Handle ? view : view.subviews.lazy.compactMap(find).first }
            return find(window.contentView!)
        }
        let widths = (ProcessInfo.processInfo.environment["CHAT_WIDTHS"] ?? "900 1200 1600").split(separator: " ").compactMap { Double($0) }
        for w in widths {
            for pinned in [true, false] {
                for open in [true, false] {
                    pin.close(); pin.floating = false; pin.pinned = pinned
                    chat.navigation.inboxShown = true
                    chat.showNotesPanel(true, room: room.id)
                    chat.navigation.panelExpanded = open
                    window.setContentSize(NSSize(width: w, height: 720))
                    settle(window, 0.5)
                    let expected = PanelLayout(width: w, pinned: pinned, open: open, preferred: width.preferred)
                    let placed = ChatLayout.shared.placement(width: window.frame.width)
                    precondition(placed == expected && pin.showsPinned == expected.sidebar && RightPanel.shown(chat) == (expected.panel != nil),
                                 "\(w) pinned \(pinned) open \(open): \(placed) vs \(expected), sidebar \(pin.showsPinned) wide \(ChatLayout.shared.wide) \(ChatLayout.shared.widePanel) \(ChatLayout.shared.wideRail) open \(ChatLayout.shared.open) floating \(pin.floating) width \(ChatLayout.shared.width)")
                    precondition(expected.chatRight - expected.chatLeft >= ChatViewSize.chatMin, "the chat keeps its minimum")
                    if expected.panel != nil {
                        let line = border()!.convert(border()!.bounds, to: nil)
                        precondition(abs(line.midX - (expected.chatRight + 0.5)) < 1.5, "the border sits where PanelLayout puts it: \(line) vs \(expected.chatRight)")
                    }
                    checkTitle(window, header)
                    let name = "right-panel-impl-\(Int(w))-\(pinned ? "pinned" : "hidden")-\(open ? "panel" : "rail")"
                    try writeBitmap(window.contentView!.superview!, to: output.appendingPathComponent(name + ".png"))
                    print("\(name): \(expected)")
                }
            }
        }
        // A drag on the border: left widens, never past what leaves the chat its minimum, no window move; a double click resets.
        pin.pinned = false; chat.navigation.panelExpanded = true
        window.setContentSize(NSSize(width: 1400, height: 720)); settle(window, 0.4)
        let handle = border()!, origin = window.frame.origin
        let at = handle.convert(NSPoint(x: handle.bounds.midX, y: handle.bounds.midY), to: nil)
        // The 8pt grab area sits over both sides of the 1pt line, above the chat and the panel.
        let frameView = window.contentView!.superview!
        for dx: CGFloat in [-3, 0, 3] {
            precondition(frameView.hitTest(frameView.convert(NSPoint(x: at.x + dx, y: at.y), from: nil)) === handle, "the border takes the press \(dx)pt off the line")
        }
        // The offscreen window does not route synthesized presses to content views: hand them to the border as AppKit would.
        func mouse(_ kind: NSEvent.EventType, _ x: CGFloat, clicks: Int = 1) {
            let event = NSEvent.mouseEvent(with: kind, location: NSPoint(x: x, y: at.y), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                           windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: clicks, pressure: 1)!
            switch kind { case .leftMouseDown: handle.mouseDown(with: event); case .leftMouseDragged: handle.mouseDragged(with: event); default: handle.mouseUp(with: event) }
        }
        precondition(!handle.mouseDownCanMoveWindow, "a press on the border never moves the window")
        mouse(.leftMouseDown, at.x); mouse(.leftMouseDragged, at.x - 200); mouse(.leftMouseUp, at.x - 200); settle(window, 0.3)
        precondition(width.preferred == ChatViewSize.panelDefault + 200 && window.frame.origin == origin, "dragging widens the panel, the window stays: \(width.preferred)")
        let line = border()!.convert(border()!.bounds, to: nil)
        precondition(abs(line.midX - (ChatLayout.shared.placement(width: 1400).chatRight + 0.5)) < 1.5, "the chat narrows with it: \(line)")
        precondition(UserDefaults.app.double(forKey: width.key) == Double(ChatViewSize.panelDefault + 200), "the dragged width is saved for the window")
        try writeBitmap(window.contentView!.superview!, to: output.appendingPathComponent("right-panel-impl-drag.png"))
        mouse(.leftMouseDown, at.x); mouse(.leftMouseDragged, at.x - 2000); mouse(.leftMouseUp, at.x - 2000); settle(window, 0.3)
        precondition(width.preferred == PanelLayout.widest(width: 1400, sidebar: false), "at most what leaves the chat its minimum: \(width.preferred)")
        mouse(.leftMouseDown, at.x, clicks: 2); mouse(.leftMouseUp, at.x, clicks: 2)
        settle(window, 0.3)
        precondition(width.preferred == ChatViewSize.panelDefault, "a double click resets the width")
        window.orderOut(nil); window.contentView = nil
        print("PASS: right panel at \(widths.map { Int($0) }) pt (sidebar pinned and not, panel and rail), border drag and reset")
    }

    // Full screen for real (render_chat.sh --fullscreen): the toolbar and its sidebar button stay shown. Takes the screen a few seconds.
    private static func fullScreen(chat: Discussion, model: AppModel, output: URL) throws {
        setvbuf(stdout, nil, _IONBF, 0)   // the findings print before a failed check stops the run
        NSApp.setActivationPolicy(.regular)
        NSApp.finishLaunching()
        NSApp.activate(ignoringOtherApps: true)
        NSRunningApplication.current.activate(options: [.activateAllWindows])
        let window = chatWindow(chat, model, .aqua)
        window.alphaValue = 1; window.ignoresMouseEvents = false
        window.makeKeyAndOrderFront(nil)
        settle(window, 0.5)
        window.toggleFullScreen(nil)
        for _ in 0..<100 where !window.styleMask.contains(.fullScreen) { settle(window, 0.1) }
        settle(window, 1.5)
        let full = window.styleMask.contains(.fullScreen)
        let hover = try sidebarItem(window)
        let host = hover.window
        let onScreen = host.map { $0.convertToScreen(hover.convert(hover.bounds, to: nil)) }
        print("active \(NSApp.isActive), key \(window.isKeyWindow), presentation \(NSApp.presentationOptions.rawValue), toolbar auto-hides \(NSApp.presentationOptions.contains(.autoHideToolbar))")
        if let host { print("button window frame \(host.frame), on screen \(host.occlusionState.contains(.visible))") }
        print("full screen \(full), toolbar visible \(window.toolbar?.isVisible == true), button window \(host.map { "\(type(of: $0)) visible \($0.isVisible)" } ?? "none"), button on screen \(onScreen.map { "\($0)" } ?? "-"), screen \(window.screen?.frame ?? .zero)")
        let shown = full && window.toolbar?.isVisible == true && host?.isVisible == true && host?.occlusionState.contains(.visible) == true
            && (window.screen.map { $0.frame.contains(onScreen ?? .zero) } ?? false)
        if let host { try writeBitmap(host.contentView!.superview ?? host.contentView!, to: output.appendingPathComponent("toolbar-fullscreen.png")) }
        try writeBitmap(window.contentView!.superview!, to: output.appendingPathComponent("toolbar-fullscreen-window.png"))
        if full { window.toggleFullScreen(nil); for _ in 0..<100 where window.styleMask.contains(.fullScreen) { settle(window, 0.1) } }
        settle(window, 0.5)
        window.orderOut(nil)
        precondition(shown, "full screen keeps the toolbar and the sidebar button shown")
        print("PASS: full screen keeps the toolbar and its sidebar button")
    }

    // File links (render_chat.sh --file-links): an answer naming a project Markdown file, a PDF, a picture and a table saved
    // in the chat's folder; each opens as its own tab of the right panel, the chat's Files list, the rail, and the phone's
    // read-only sheet. Fixture files in the test home only.
    private static func fileLinks(chat: Discussion, model: AppModel, output: URL) throws {
        setvbuf(stdout, nil, _IONBF, 0)
        NSApp.setActivationPolicy(.accessory)
        let fm = FileManager.default
        var room = Conversation()
        room.title = L("유지보수 로드맵 정리", "Maintenance roadmap")
        let project = URL(fileURLWithPath: AccountStore.home).appendingPathComponent("Projects/AI Illuminati")
        try fm.createDirectory(at: project.appendingPathComponent("docs/images"), withIntermediateDirectories: true)
        let repo = ProjectBinding(root: project.path, common: project.path + "/.git", remote: "origin", remoteURL: "")
        room.workspace = WorkspaceBinding(roots: [WorkspaceRoot(path: project.path, directory: true, writable: true)], project: repo)
        let files = ChatFolders.folder(room.id)
        try fm.createDirectory(at: files.appendingPathComponent("data"), withIntermediateDirectories: true)
        let chart = Pictures.render(svg: """
            <svg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 640 360'><rect width='640' height='360' fill='#1f2530'/>
            <g fill='#4f8df7'><rect x='70' y='180' width='60' height='140'/><rect x='170' y='120' width='60' height='200'/><rect x='270' y='150' width='60' height='170'/>
            <rect x='370' y='80' width='60' height='240'/><rect x='470' y='60' width='60' height='260'/></g>
            <line x1='50' y1='320' x2='590' y2='320' stroke='#8a93a6' stroke-width='2'/>
            <text x='320' y='40' fill='#e6e9ef' font-size='24' text-anchor='middle' font-family='Helvetica'>Weekly tests (min)</text></svg>
            """)!
        let roadmap = project.appendingPathComponent("docs/MAINTENANCE_ROADMAP.md")
        try L("""
            # 유지보수 로드맵

            AIChat 정리 다음 단계와 확인할 일을 모아 둔 문서야. 자세한 구조는 [내부 구조 계획](AICHAT_INTERNAL_PLAN.md)을 봐.

            ## 이번 분기
            - [x] 오른쪽 패널을 탭 하나로 통합
            - [ ] 채팅 속 파일 링크를 패널에서 열기
            - [ ] 테스트 시간 줄이기

            | 단계 | 담당 | 상태 |
            |---|---|---|
            | 1. 링크 인식 | Claude | 완료 |
            | 2. 파일 뷰어 | Claude | 진행 중 |
            | 3. iPhone 시트 | ChatGPT | 대기 |

            ![주간 테스트 시간](images/tests.png)

            ```zsh
            zsh tools/tests/run_mode2.sh --affected app/modules/AIChat/FileLinks.swift
            ```
            """, """
            # Maintenance roadmap

            Next steps after the AIChat cleanup. See [the internal plan](AICHAT_INTERNAL_PLAN.md) for the structure.

            ## This quarter
            - [x] One right panel with tabs
            - [ ] Open file links from the chat in the panel
            - [ ] Shorter test runs

            | Step | Owner | State |
            |---|---|---|
            | 1. Links | Claude | done |
            | 2. Viewer | Claude | working |
            | 3. iPhone sheet | ChatGPT | waiting |

            ![Weekly test time](images/tests.png)

            ```zsh
            zsh tools/tests/run_mode2.sh --affected app/modules/AIChat/FileLinks.swift
            ```
            """).write(to: roadmap, atomically: true, encoding: .utf8)
        try chart.write(to: project.appendingPathComponent("docs/images/tests.png"))
        try "# Internal plan\n".write(to: project.appendingPathComponent("docs/AICHAT_INTERNAL_PLAN.md"), atomically: true, encoding: .utf8)
        // A two-page PDF drawn from text.
        let report = files.appendingPathComponent(L("주간 보고서.pdf", "Weekly report.pdf"))
        let page = NSTextView(frame: NSRect(x: 0, y: 0, width: 612, height: 792))
        page.textContainerInset = NSSize(width: 54, height: 60)
        page.string = L("주간 보고서\n\n1. 파일 링크\n답변 속 링크를 누르면 오른쪽 패널에 탭으로 열린다.\n\n2. 파일 뷰어\nMarkdown, 이미지, PDF, HTML, 코드, CSV.\n\n3. 안전\n채팅 폴더와 프로젝트 폴더 안의 파일만 앱 안에서 연다.",
                        "Weekly report\n\n1. File links\nA link in an answer opens as a tab of the right panel.\n\n2. Viewer\nMarkdown, pictures, PDF, HTML, code, CSV.\n\n3. Safety\nOnly files in the chat's and project's folders open in the app.")
        page.font = .systemFont(ofSize: 18); page.backgroundColor = .white; page.textColor = .black
        let pdf = PDFDocument(data: page.dataWithPDF(inside: page.bounds))!
        pdf.insert(PDFPage(image: NSImage(data: chart)!)!, at: 1)
        pdf.write(to: report)
        let picture = files.appendingPathComponent("schedule.png")
        try chart.write(to: picture)
        let table = files.appendingPathComponent("data/tests.csv")
        try "run,stage,minutes,note\n1,modules,2.1,\"cached, warm\"\n2,app tests,11.4,\n3,screens,3.2,\"offscreen\"\n4,total,16.7,=SUM(C2:C4)\n"
            .write(to: table, atomically: true, encoding: .utf8)
        try "# meeting\n".write(to: files.appendingPathComponent(L("회의록.md", "minutes.md")), atomically: true, encoding: .utf8)
        var turn = ChatTurn(question: L("유지보수 로드맵하고 이번 주 보고서 정리해 줘", "Sum up the maintenance roadmap and this week's report"))
        turn.mode = 0
        turn.finalBy = "Claude"
        turn.final = L("""
            정리했어. 로드맵은 프로젝트 문서에 있고, 보고서와 그림은 이 채팅 폴더에 저장했어.

            - [유지보수 로드맵](<\(roadmap.path)>): 이번 분기 할 일과 담당
            - [주간 보고서](<\(report.path)>): 2쪽, 테스트 시간 그래프 포함
            - 일정 그림: \(picture.path)
            - [테스트 시간 표](<\(table.path)>)
            """, """
            Done. The roadmap is in the project's docs; the report and the chart are saved in this chat's folder.

            - [Maintenance roadmap](<\(roadmap.path)>): this quarter's work and owners
            - [Weekly report](<\(report.path)>): 2 pages, with the test time chart
            - Schedule chart: \(picture.path)
            - [Test time table](<\(table.path)>)
            """)
        turn.workspaceChanges = [report, picture, table].map { WorkspaceChange(path: $0.path, kind: "created") }
        turn.answeredAt = Date()
        room.turns = [turn]
        chat.conversations = [room]; chat.currentID = room.id
        _ = try? NoteStore.modify(room.id) { try $0.create(title: L("메모", "Memo"), text: L("- 로드맵 검토", "- Review the roadmap"), by: nil) }; ChatNotes.shared.open(room.id)
        SidebarPin.shared.pinned = false
        PanelWidth.shared.drag(to: 620, widest: 760)
        let window = chatWindow(chat, model, .darkAqua)
        window.setContentSize(NSSize(width: 1360, height: 820))
        settle(window, 0.6)
        // Drawn afresh at this width, as opening the chat does: a one-turn fixture shown first at another width kept its
        // answer's rows where they were (also without any file link; not from this scene's code).
        chat.navigation.showLatestTurns()
        func shot(_ name: String, _ tab: PanelTab?) throws {
            settle(window, 1.2)
            if let tab { precondition(RightPanel.shown(chat) && RightPanel.front(chat, in: RightPanel.tabs(chat)) == tab, "\(name): \(String(describing: RightPanel.front(chat, in: RightPanel.tabs(chat))))") }
            // Through the layers: cacheDisplay drew the transcript's text views at their old places after the width changed.
            let root = window.contentView!.superview!
            root.wantsLayer = true
            let scale = window.backingScaleFactor
            let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(root.bounds.width * scale), pixelsHigh: Int(root.bounds.height * scale),
                                       bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            let context = NSGraphicsContext(bitmapImageRep: rep)!.cgContext
            context.scaleBy(x: scale, y: scale)
            root.layer!.render(in: context)
            try rep.representation(using: .png, properties: [:])!.write(to: output.appendingPathComponent("file-link-impl-\(name).png"))
            print("file-link-impl-\(name).png")
        }
        func tab(_ url: URL) -> PanelTab { .file(FileTab(room: room.id, path: FileAccess.realPath(url.path)!)) }
        // The answer's links, as the transcript parses them: four files with their kinds.
        let found = FileLinks.paths(in: turn.final!)
        precondition(found.count == 4 && found.allSatisfy { fm.fileExists(atPath: $0) }, "the answer links four files: \(found)")
        FileTabs.open(roadmap.path, in: chat); try shot("01-markdown", tab(roadmap))
        FileTabs.open(report.path, in: chat); try shot("02-pdf", tab(report))
        FileTabs.open(picture.path, in: chat); try shot("03-image", tab(picture))
        FileTabs.open(table.path, in: chat); try shot("04-csv", tab(table))
        chat.openTab(.files); try shot("05-files", .files)
        precondition(RightPanel.tabs(chat).filter { if case .file = $0 { return true } else { return false } }.count == 4, "one tab per file")
        chat.navigation.panelExpanded = false; try shot("06-rail", nil)
        precondition(!RightPanel.shown(chat) && RightPanel.railTabs(chat).count >= 6, "folded, the tabs stay as rail icons")
        window.orderOut(nil); window.contentView = nil
        try phoneFileSheet(chat, room: room, roadmap: roadmap, output: output)
        print("PASS: file links open as right-panel tabs (Markdown, PDF, picture, CSV), the Files list, the rail and the phone sheet")
    }

    // The panel's tab strip (render_chat.sh --right-tabs), cut to the panel's top: one file tab alone, a file, Notes and
    // Files, and eight tabs, at the narrowest and a wide panel. Every tab keeps its x and short titles stay whole.
    private static func rightTabs(chat: Discussion, model: AppModel, output: URL) throws {
        setvbuf(stdout, nil, _IONBF, 0)
        NSApp.setActivationPolicy(.accessory)
        var room = chat.current
        room.title = L("스티키 노트 계획", "Sticky notes plan")
        chat.conversations = [room]; chat.currentID = room.id
        let files = ChatFolders.folder(room.id)
        try FileManager.default.createDirectory(at: files, withIntermediateDirectories: true)
        let names = ["sticky-notes-plan.md", "coordinator-steer-research.md", "iphone-coordinator-clean-room.png",
                     "model-tiers-implementation-notes.md", "file-link-impl-05-files.png"]
        let paths = try names.map { name -> String in
            let url = files.appendingPathComponent(name)
            try "# \(name)\n".write(to: url, atomically: true, encoding: .utf8)
            return url.path
        }
        _ = try? NoteStore.modify(room.id) { try $0.create(title: L("메모", "Memo"), text: "- sticky notes", by: nil) }; ChatNotes.shared.open(room.id)
        SidebarPin.shared.pinned = false
        let window = chatWindow(chat, model, .darkAqua)
        let cases: [(String, [String], Bool)] = [("1-one", [paths[0]], false), ("2-three", [paths[0]], true), ("3-many", paths, true)]
        for panel: CGFloat in [340, 620] {
            for (name, open, more) in cases {
                for tab in RightPanel.tabs(chat) { chat.closeTab(tab) }
                for path in open.prefix(1) { FileTabs.open(path, in: chat) }
                if more { chat.openTab(.notes); chat.openTab(.files) }
                for path in open.dropFirst() { FileTabs.open(path, in: chat) }
                PanelWidth.shared.drag(to: panel, widest: 760)
                window.setContentSize(NSSize(width: ChatViewSize.chatMin + 1 + panel + 1, height: 480))
                settle(window, 0.8)
                precondition(RightPanel.shown(chat), "\(name): the panel is open")
                let root = window.contentView!.superview!
                let bitmap = root.bitmapImageRepForCachingDisplay(in: root.bounds)!
                root.cacheDisplay(in: root.bounds, to: bitmap)
                let scale = CGFloat(bitmap.pixelsWide) / root.bounds.width
                let cut = CGRect(x: (root.bounds.width - panel - 1) * scale, y: 0, width: (panel + 1) * scale, height: 150 * scale)
                let image = NSBitmapImageRep(cgImage: bitmap.cgImage!.cropping(to: cut)!)
                let file = "right-tabs-fix-\(ProcessInfo.processInfo.environment["RIGHT_TABS_STAGE"] ?? "after")-\(Int(panel))-\(name).png"
                try image.representation(using: .png, properties: [:])!.write(to: output.appendingPathComponent(file))
                print(file, RightPanel.tabs(chat).map(\.title))
            }
        }
        window.orderOut(nil); window.contentView = nil
    }

    // The chat's sticky notes (render_chat.sh --sticky-notes): the list, one note open with the AI's lines and the history, the
    // cards an answer's note writes leave in the chat with the card that asks before an AI changes the user's lines, and the
    // phone's list and open note. Saved as sticky-notes-impl-*.png.
    private static func stickyNotes(chat: Discussion, model: AppModel, output: URL) throws {
        setvbuf(stdout, nil, _IONBF, 0)
        NSApp.setActivationPolicy(.accessory)
        AppLanguage.current = .korean
        var room = Conversation()
        room.title = L("코디네이터", "Coordinator")
        let now = Date(), ago = { (minutes: Double) in now.addingTimeInterval(-60 * minutes) }
        let ai = "Claude (학교)"
        // The notes as they would be after a day of work: made by the AI and the user, one plan note, one done, two archived.
        try NoteStore.modify(room.id) { book in
            let decided = try book.create(title: "결정 사항", text: "## 노트 기능\n· 노트는 대화별 목록으로 (최대 20개)", by: nil, at: ago(60 * 3))
            try book.update(decided.note, text: "## 노트 기능\n· 노트는 대화별 목록으로 (최대 20개)\n· iPhone은 목록 + 열기, 편집도 가능", by: nil, at: ago(31), kind: .edit)
            try book.append(decided.note, text: "· AI가 고칠 수 있음 — 고치면 '누가·언제'가 남고 1탭으로 되돌림\n· 코디네이터 계획 메모는 '계획' 핀 노트로 보이게", by: ai, at: ago(1))
            book.arrange(decided.note, pinned: true)
            try book.writePlan("R31 노트 설계 → 시안 → 승인 후 구현\n#58 iPhone 수정은 병행 중", by: ai, at: ago(10))
            let todo = try book.create(title: "할 일 메모", text: "iPhone 노트 화면 확인\n한도(20개·1만 자) 안내 문구", tint: .green, by: nil, at: ago(60 * 20))
            let questions = try book.create(title: "질문 모음", text: "Gemini도 노트를 고칠 수 있게 할까?", tint: .pink, by: nil, at: ago(60 * 22))
            let done = try book.create(title: "끝낸 메모", text: "R28 모델 선택 정리", tint: .gray, by: nil, at: ago(60 * 72))
            try book.setStatus(done.note, .done, by: nil, at: ago(60 * 70))
            for k in 1...2 { let old = try book.create(title: "옛 메모 \(k)", text: "-", by: nil, at: ago(60 * 100)); try book.setStatus(old.note, .archived, by: nil) }
            _ = (todo, questions)
        }
        let book = NoteStore.load(room.id)!
        let decided = book.notes.first { $0.title == "결정 사항" }!, plan = book.plan!
        var turn = ChatTurn(question: "이거 노트에 저장해줘", final: "좋아, 정리해서 노트에 적어 둘게.", finalBy: ai, mode: 0, modeVersion: 2, askedAt: ago(2), answeredAt: ago(1))
        turn.noteWrites = [NoteWrite(note: decided.id, title: decided.title, lines: 2, kind: .appended, change: decided.history.last!.id, by: ai),
                           NoteWrite(note: plan.id, title: plan.title, lines: 2, kind: .plan, change: plan.history.last!.id, by: ai)]
        var second = ChatTurn(question: "질문 모음에서 내가 쓴 줄 정리해줘", final: "", finalBy: ai, mode: 0, modeVersion: 2, askedAt: ago(0.5))
        second.status = L("답하는 중", "Answering")
        room.turns = [turn, second]
        chat.conversations = [room]; chat.currentID = room.id
        SidebarPin.shared.pinned = false
        PanelWidth.shared.drag(to: 520, widest: 760)
        let window = chatWindow(chat, model, .darkAqua)
        window.setContentSize(NSSize(width: 1280, height: 820))
        // The card an AI's change of the user's own lines waits on ([허락] / [새 노트로 저장]), as ChatNoteTools asks it.
        let token = DebateCancellation()
        var request = ProjectApproval(room: room.id, run: UUID(), title: "AI가 내가 쓴 노트를 고치려 해요",
                                      detail: "\(ai) · 「질문 모음」에서 내가 쓴 줄 1개를 고치거나 지워요:\n− Gemini도 노트를 고칠 수 있게 할까?")
        request.allowLabel = "허락"; request.denyLabel = "새 노트로 저장"
        DispatchQueue.global().async { _ = ProjectCenter.shared.approve(request, token: token, deadline: Date().addingTimeInterval(120)) }
        chat.openTab(.notes)
        settle(window, 0.8)
        chat.navigation.showLatestTurns()
        func shot(_ name: String) throws {
            settle(window, 1.2)
            let root = window.contentView!.superview!
            root.wantsLayer = true
            let scale = window.backingScaleFactor
            let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(root.bounds.width * scale), pixelsHigh: Int(root.bounds.height * scale),
                                       bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            let context = NSGraphicsContext(bitmapImageRep: rep)!.cgContext
            context.scaleBy(x: scale, y: scale)
            root.layer!.render(in: context)
            try rep.representation(using: .png, properties: [:])!.write(to: output.appendingPathComponent("sticky-notes-impl-\(name).png"))
            print("sticky-notes-impl-\(name).png")
        }
        precondition(RightPanel.shown(chat) && ChatNotes.shared.book?.live.count == 5, "the Notes tab shows five notes")
        try shot("1-list")
        chat.openNote(decided.id)
        precondition(ChatNotes.shared.opened == decided.id, "the card's Open shows that note")
        try shot("2-open")
        try shot("3-chat")
        token.cancel()
        window.orderOut(nil); window.contentView = nil
        try phoneNotes(chat, room: room.id, output: output)
        print("PASS: sticky notes: the list, an open note with its history, the chat's cards and the phone")
    }

    // The phone page's notes sheet: the list, then one note open, from the Mac's own answers for this chat.
    private static func phoneNotes(_ chat: Discussion, room: UUID, output: URL) throws {
        let list = RemoteChats.noteList(room)
        let first = list.first?["id"] as? Int ?? 1
        let note = RemoteChats.note(chat, room: room, id: first) ?? [:]
        func json(_ value: Any) -> String { String(decoding: try! JSONSerialization.data(withJSONObject: value), as: UTF8.self) }
        for (name, open) in [("4-iphone-list", false), ("5-iphone-open", true)] {
            let html = String(decoding: RemotePage.html(), as: UTF8.self).replacingOccurrences(of: "route();\n</script>", with: """
                document.head.insertAdjacentHTML('beforeend', '<style>#notes, #notesShade { transition: none !important; } #notes { width:100vw !important; }</style>');
                try {
                  api = async (path) => path.includes('/notes/') ? (\(json(note))) : ({});
                  notesFrom({ id: '\(room.uuidString)', noteList: \(json(list)) });
                  notesShow(true);
                  \(open ? "noteOpen(\(first));" : "")
                } catch (e) { document.title = 'ERR ' + e; }
                </script>
                """)
            let config = WKWebViewConfiguration()
            config.websiteDataStore = .nonPersistent()
            config.userContentController.addUserScript(WKUserScript(source: "Object.defineProperty(window, 'localStorage', {value: {getItem: () => null, setItem: () => {}, removeItem: () => {}}});",
                                                                    injectionTime: .atDocumentStart, forMainFrameOnly: true))
            let view = WKWebView(frame: NSRect(x: 0, y: 0, width: 390, height: 844), configuration: config)
            view.appearance = NSAppearance(named: .darkAqua)
            let window = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.contentView = view; window.alphaValue = 0; window.orderFront(nil)
            view.loadHTMLString(html, baseURL: nil)
            let end = Date().addingTimeInterval(3)
            while Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
            var shown: Any?
            let check = open ? "document.querySelectorAll('#noteLines .nline.ai').length > 0 && !!document.querySelector('#noteHistory [data-undo]')"
                             : "document.querySelectorAll('#notesList .ncard').length"
            view.evaluateJavaScript(check) { result, _ in shown = result }
            while shown == nil && Date() < end.addingTimeInterval(3) { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
            precondition(open ? shown as? Bool == true : (shown as? Int) == list.count, "\(name): the phone shows the notes: \(String(describing: shown))")
            var image: NSImage?
            view.takeSnapshot(with: nil) { got, _ in image = got }
            let deadline = Date().addingTimeInterval(5)
            while image == nil && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
            guard let image, let tiff = image.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else {
                throw NSError(domain: "render", code: 3, userInfo: [NSLocalizedDescriptionKey: "no phone snapshot"])
            }
            try png.write(to: output.appendingPathComponent("sticky-notes-impl-\(name).png"))
            window.orderOut(nil)
            print("sticky-notes-impl-\(name).png")
        }
    }

    // The phone page's file sheet over the chat list, in dark mode, with the Mac's answer for the roadmap's id.
    private static func phoneFileSheet(_ chat: Discussion, room: Conversation, roadmap: URL, output: URL) throws {
        let text = RemoteFiles.phoneText("[r](<\(roadmap.path)>)", room: room.id, access: room)
        guard let id = text.range(of: #"[0-9a-f]{24}"#, options: .regularExpression).map({ String(text[$0]) }),
              let info = RemoteFiles.info(chat, room: room.id, id: id) else { throw NSError(domain: "render", code: 2) }
        let json = String(decoding: try JSONSerialization.data(withJSONObject: info), as: UTF8.self)
        let html = String(decoding: RemotePage.html(), as: UTF8.self).replacingOccurrences(of: "route();\n</script>", with: """
            // The snapshot's window is hidden, so the sheet's slide would not finish: shown without it.
            document.head.insertAdjacentHTML('beforeend', '<style>#sheet, #sheetShade { transition: none !important; }</style>');
            try {
              api = async () => (\(json));
              chatId = '\(room.id.uuidString)';
              fileOpen('\(id)');
            } catch (e) { document.title = 'ERR ' + e; }
            </script>
            """)
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.userContentController.addUserScript(WKUserScript(source: "Object.defineProperty(window, 'localStorage', {value: {getItem: () => null, setItem: () => {}, removeItem: () => {}}});",
                                                                injectionTime: .atDocumentStart, forMainFrameOnly: true))
        let view = WKWebView(frame: NSRect(x: 0, y: 0, width: 390, height: 844), configuration: config)
        view.appearance = NSAppearance(named: .darkAqua)
        let window = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = view; window.alphaValue = 0; window.orderFront(nil)
        view.loadHTMLString(html, baseURL: nil)
        var image: NSImage?
        let end = Date().addingTimeInterval(3)
        while Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        var shown: Any?
        view.evaluateJavaScript("document.body.classList.contains('sheet') && !!document.querySelector('#sheet .fview .md h1')") { result, _ in shown = result }
        while shown == nil && Date() < end.addingTimeInterval(3) { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        precondition(shown as? Bool == true, "the phone sheet shows the Markdown file: \(String(describing: shown))")
        view.takeSnapshot(with: nil) { got, _ in image = got }
        let deadline = Date().addingTimeInterval(5)
        while image == nil && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        guard let image, let tiff = image.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else {
            throw NSError(domain: "render", code: 3, userInfo: [NSLocalizedDescriptionKey: "no phone snapshot"])
        }
        try png.write(to: output.appendingPathComponent("file-link-impl-07-iphone.png"))
        window.orderOut(nil)
        print("file-link-impl-07-iphone.png")
    }

    private static func chatWindow(_ chat: Discussion, _ model: AppModel, _ appearance: NSAppearance.Name) -> ChatDragWindow {
        let host = NSHostingController(rootView: ChatView(discussion: chat, model: model).environment(\.colorScheme, appearance == .darkAqua ? .dark : .light))
        host.sizingOptions = []
        let window = ChatDragWindow(contentViewController: host)
        ChatToolbar.style(window, discussion: chat)
        window.appearance = NSAppearance(named: appearance)
        window.minimumContentSize = ChatViewSize.minSize
        window.setContentSize(NSSize(width: 1040, height: 720))
        window.isReleasedWhenClosed = false
        window.center()
        window.alphaValue = 0; window.ignoresMouseEvents = true
        window.orderFront(nil)
        settle(window, 0.3)
        return window
    }

    private static func sidebarItem(_ window: NSWindow) throws -> SidebarHover {
        guard let view = window.toolbar?.items.first(where: { $0.itemIdentifier == ChatToolbar.sidebar })?.view as? SidebarHover else {
            throw NSError(domain: "render", code: 1, userInfo: [NSLocalizedDescriptionKey: "no sidebar item in the chat toolbar"])
        }
        return view
    }

    // Events are taken from the queue too (activation, full screen and the posted Esc arrive as events), as NSApp.run would.
    private static func settle(_ window: NSWindow, _ seconds: Double) {
        let end = Date().addingTimeInterval(seconds)
        repeat {
            window.contentView?.layoutSubtreeIfNeeded(); window.displayIfNeeded()
            if let event = NSApp.nextEvent(matching: .any, until: Date().addingTimeInterval(0.04), inMode: .default, dequeue: true) { NSApp.sendEvent(event) }
        } while Date() < end
    }

    private static func writeBitmap(_ view: NSView, to url: URL) throws {
        let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
        view.cacheDisplay(in: view.bounds, to: bitmap)
        try bitmap.representation(using: .png, properties: [:])!.write(to: url)
    }
}

// --rooms: a blank room with an order, an answer, a failed one and an agent at work; CHAT_ROOMS=lead: the coordinator chat
// with its orders at work and (CHAT_SIDEBAR=1) the room under it.
private func roomsScene(chat: Discussion) throws {
    UserDefaults.app.set(true, forKey: CoordinatorCenter.openRoomsKey)
    let env = ProcessInfo.processInfo.environment
    let repo = ProjectBinding(root: "/tmp/preview/AI Illuminati", common: "/tmp/preview/AI Illuminati/.git", remote: "origin", remoteURL: "")
    var lead = Conversation(title: "Coordinator")
    lead.workspace = WorkspaceBinding(roots: [], project: repo, fullAuto: true); lead.coordinatorOf = repo.groupKey
    lead.turns = [ChatTurn(question: "표 3의 숫자가 이상해. 고쳐줘.", final: "R1에 고치기를 지시했고, 다른 AI가 확인해요.", finalBy: "Claude (School)", mode: 0)]
    var room = Conversation(title: "표 3 고치기"), seat = Conversation(title: "R1 · Claude (School)")
    for i in [0, 1] {
        var c = i == 0 ? room : seat
        c.workspace = WorkspaceBinding(roots: [], project: repo); c.meetingOf = MeetingLink(room: lead.id, turn: lead.turns[0].id)
        if i == 0 { c.openRoom = OpenRoomLink(coordinator: lead.id, number: 1); room = c } else { c.seatOf = SeatLink(room: room.id); seat = c }
    }
    let log = OpenRooms.log(room.id)
    for post in [RoomPost(kind: .order, by: "Coordinator", text: "표 3의 숫자를 results.csv와 맞추세요. 수정까지만 하고 테스트와 commit은 하지 마세요.", order: 1, to: "Claude (School)"),
                 RoomPost(kind: .answer, by: "Claude (School)", text: "두 칸이 틀렸어요.\n\n| 칸 | 전 | 후 |\n|---|---|---|\n| 2행 | 0.41 | 0.14 |\n| 5행 | 1.2 | 1.02 |\n\n`tables/table3.tex`만 고쳤어요.", order: 1, seat: seat.id),
                 RoomPost(kind: .order, by: "Coordinator", text: "방금 수정이 맞는지 보기만 하세요.", order: 2, to: "ChatGPT"),
                 RoomPost(kind: .answer, by: "ChatGPT", text: "사용량이 없어요. 오후 3:00에 풀려요.", order: 2, failed: true),
                 RoomPost(kind: .user, by: "나", text: "캡션도 같이 봐줘.")] { try log.add(post) }
    chat.conversations = [lead, room, seat]; chat.currentID = env["CHAT_ROOMS"] == "lead" ? lead.id : room.id
    var order = RoomOrder(id: 3, room: room.id, coordinator: lead.id, text: "표 3과 캡션이 results.csv와 맞는지 확인하세요.", slots: [.init(account: nil)])
    order.state = .running; order.runs = [.init(seat: seat.id, name: "Gemini")]
    var next = RoomOrder(id: 4, room: room.id, coordinator: lead.id, text: "확인이 끝나면 commit하세요.", slots: [.init(account: nil)]); next.after = [3]
    if CommandLine.arguments.contains("--tiers") {
        order.tier = .hard
        order.runs = [.init(seat: seat.id, model: "opus", effort: "high", tier: .hard, name: "Claude")]
        next.tier = .normal
        OrderDockFold.shared.toggle(lead.id)
    }
    try chat.openRooms.store(repo.groupKey).update { $0.nextOrder = 5; $0.orders = [order, next] }
    if env["CHAT_ROOMS"] == "lead" { chat.toggleChildren(lead.id) }
}

// --coordinator: a project's coordinator chat with its plan panel above the message box, one step in each state, its agent
// chats folded under it (CHAT_SIDEBAR=1 shows them); CHAT_COORDINATOR_OPEN=1 unfolds the plan, CHAT_COORDINATOR_PAUSED=1 pauses it,
// CHAT_COORDINATOR_EMPTY=1: no plan yet, one answer whose record lists the tools it was offered (the app's reminder follows).
private func coordinatorScene(chat: Discussion) throws {
    let env = ProcessInfo.processInfo.environment
    let repo = ProjectBinding(root: "/tmp/preview/AI Illuminati", common: "/tmp/preview/AI Illuminati/.git", remote: "origin", remoteURL: "")
    var coordinator = Conversation(title: "Coordinator")
    coordinator.workspace = WorkspaceBinding(roots: [], project: repo, fullAuto: true)
    coordinator.coordinatorOf = repo.groupKey
    var asked = ChatTurn(question: "Mendeley 논문 폴더 동기화: refs.bib, pdfs, notes를 프로젝트 폴더에 맞춰 줘")
    asked.final = "계획을 S1~S6으로 나눴어. S1부터 에이전트에게 맡길게."; asked.finalBy = "Claude (School)"; asked.answeredAt = Date()
    var woken = ChatTurn(question: CoordinatorBrief.wakeMark + " report S3: done, waits for your review.")
    woken.final = "S3 커밋이 범위 안에 있어. 검토하고 S4를 보낼게."; woken.finalBy = "Claude (School)"; woken.answeredAt = Date()
    asked.route = RouteChoice.one.route; asked.routeOne = true; asked.routeNote = Discussion.coordinatorNote(names: ["Claude (School)"])
    woken.route = asked.route; woken.routeOne = true; woken.routeNote = asked.routeNote
    coordinator.turns = [asked, woken]
    if env["CHAT_COORDINATOR_EMPTY"] == "1" {
        var first = ChatTurn(question: "코덱스가 멈춘 데 확인하고 마무리 짓자")
        first.final = "main에 staged 변경 25개가 있어. 확인해 볼게."; first.finalBy = "Claude (School)"; first.answeredAt = Date()
        first.route = asked.route; first.routeOne = true; first.routeNote = asked.routeNote; first.mode = 0
        first.projectLog = ["coordinator tools listed: agent_status, agent_stop, dispatch, ledger_read, merge, plan_update, read_report, ship, step_diff"]
        coordinator.turns = [first]
        try CoordinatorCenter.shared.store(project: repo.groupKey).update(new: Ledger(project: repo.groupKey, room: coordinator.id)) { _ in }
        var other = Conversation(title: "사이드바 정렬 고치기"); other.workspace = WorkspaceBinding(roots: [], project: repo)
        chat.conversations = [other, coordinator]; chat.currentID = coordinator.id
        return
    }
    var ledger = Ledger(project: repo.groupKey, room: coordinator.id, goal: "Mendeley 논문 폴더 동기화 (refs.bib · pdfs · notes)",
                        doneWhen: ["refs.bib가 Mendeley 폴더와 같음", "PDF 이름 규칙대로 저장", "full test 통과"])
    let titles = ["refs.bib 읽기", "PDF 이름 규칙", "refs.bib 쓰기", "notes 동기화", "폴더 감시", "오래된 PDF 정리"]
    let states: [StepState] = [.done, .done, .review, .running, .failed, .dropped]
    var agents: [Conversation] = []
    for (n, title) in titles.enumerated() {
        var step = LedgerStep(id: "S\(n + 1)", title: title, brief: "b", scope: ["app/Mendeley/"])
        let path: [StepState] = [.done: [.running, .review, .done], .review: [.running, .review], .running: [.running], .failed: [.running, .failed], .dropped: [.dropped]][states[n]] ?? []
        var agent = Conversation(title: "S\(n + 1) " + title)
        agent.workspace = WorkspaceBinding(roots: [], project: repo); agent.updatedAt = Date().addingTimeInterval(-Double(600 - n * 60))
        if states[n] != .dropped { agents.append(agent); step.room = agent.id }
        if [.done, .review].contains(states[n]) { step.commit = ["4d0d467e", "9a1b2c3d", "85de65b1"][n] }
        if states[n] == .failed { step.attempts = 1; step.lastFailure = "reported failed: the watcher needs a permission" }
        ledger.steps.append(step)
        for state in path { try ledger.move(step.id, to: state) }
    }
    ledger.decisions = [LedgerDecision(by: "user", what: "goal: Mendeley 동기화", why: "사용자 요청"),
                        LedgerDecision(by: "Claude (School)", what: "drop S6", why: "notes 형식이 정해진 뒤에 하기로"),
                        LedgerDecision(by: "Claude (School)", what: "S2 → done", why: "커밋이 범위 안, 테스트 통과")]
    if env["CHAT_COORDINATOR_PAUSED"] == "1" { ledger.paused = "no progress" }
    try CoordinatorCenter.shared.store(project: repo.groupKey).update(new: ledger) { _ in }
    CoordinatorDock.startsUnfolded = env["CHAT_COORDINATOR_OPEN"] == "1"
    // The agent chats are this coordinator's (folded under it in the sidebar).
    let linked = agents.enumerated().map { n, a -> Conversation in
        var a = a; a.coordinatorAgent = CoordinatorAgentLink(room: coordinator.id, step: "S\(n + 1)")
        a.meetingOf = MeetingLink(room: coordinator.id, turn: woken.id); return a
    }
    var other = Conversation(title: "사이드바 정렬 고치기"); other.workspace = WorkspaceBinding(roots: [], project: repo)
    other.turns = [ChatTurn(question: "사이드바 정렬이 깨져")]; other.updatedAt = Date()
    // CHAT_COORDINATOR_PINNED=1: pinned too, so Pinned shows "코디네이터 · <project>" above the folder's "코디네이터".
    if env["CHAT_COORDINATOR_PINNED"] == "1" { coordinator.pinned = true }
    chat.conversations = [other, coordinator] + linked; chat.currentID = coordinator.id
    if CommandLine.arguments.contains("--sidebar-pages") {
        // Same brief on every step, with older active steps and enough pins and folders to page.
        for i in chat.conversations.indices where chat.conversations[i].coordinatorAgent != nil {
            chat.conversations[i].title = "Goal of the plan: Sync Mendeley"
        }
        chat.navigation.childrenOpen.insert(coordinator.id)
        for n in 1...6 {
            let root = "/tmp/preview/Project \(n)"
            let project = ProjectBinding(root: root, common: root + "/.git", remote: "origin", remoteURL: "")
            let pin = Conversation(title: "Pinned chat \(n)", updatedAt: coordinator.updatedAt.addingTimeInterval(Double(-n)),
                                   turns: [ChatTurn(question: "Preview")], workspace: WorkspaceBinding(roots: [], project: project), pinned: true)
            chat.conversations.append(pin)
            SidebarFold.shared.toggle("project." + project.groupKey)
        }
        SidebarFold.shared.togglePin(repo.groupKey)
    } else if env["CHAT_COORDINATOR_OPEN"] == "1" { chat.toggleChildren(coordinator.id) }
}
