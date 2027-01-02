import Foundation
import Combine
import Darwin
import CryptoKit
import AIAccounts
import AIChatRecords
import AILocalization
import AIModels
@testable import AIRuntime
@testable import AIWorkspace
@testable import AIProjects
@testable import AIChat

func testProjectWork() {
    let base = URL(fileURLWithPath: AccountStore.home).appendingPathComponent("project-fixture-" + UUID().uuidString)
    try! FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
    let root = base.appendingPathComponent("repo"), origin = base.appendingPathComponent("origin.git")
    func git(_ args: [String], at folder: URL? = nil) -> String { try! ProjectProcess.git(args, root: (folder ?? base).path) }
    _ = git(["init", "--bare", origin.path]); _ = git(["init", "-b", "main", root.path])
    _ = git(["config", "user.name", "Fixture"], at: root); _ = git(["config", "user.email", "fixture@example.invalid"], at: root)
    _ = git(["remote", "add", "origin", origin.path], at: root)
    func write(_ name: String, _ text: String) { try! text.write(to: root.appendingPathComponent(name), atomically: true, encoding: .utf8) }
    write("README.md", "First\n"); write("user.txt", "User baseline\n")
    _ = git(["add", "."], at: root); _ = git(["commit", "-m", "Initial"], at: root); _ = git(["push", "-u", "origin", "main"], at: root)
    let selected = try! ProjectProcess.inspect(root.path)
    let binding = WorkspaceBinding(roots: [WorkspaceRoot(path: root.path, directory: true, writable: true)], project: selected)
    let lease = try! ProjectWork.acquire(binding)
    defer { ProjectWork.release(lease) }
    do { _ = try ProjectWork.acquire(binding); expect(false, "concurrent project writer refused") }
    catch { expect(ProjectWork.isBusy(error.localizedDescription), "a busy repository is told apart (TODOs retry without counting)") }
    // While one chat writes, other chats of the project still read it: opinions and meetings take no lock.
    let reading = Route.opinionView(binding, chatFolder: base.appendingPathComponent("chat").path)
    expect((try? ProjectWork.acquire(reading)) == [], "a read-only answer needs no repository lock")
    write("user.txt", "Existing user edit\n"); _ = git(["add", "user.txt"], at: root)
    let outer = DebateCancellation(), run = ProjectRun(room: UUID(), binding: selected, token: outer)
    ProjectWork.register(run); run.nextAttempt()
    defer { ProjectWork.finish(run) }
    var context = ToolContext(room: run.room, roots: binding.roots, projectRun: run.id, projectGeneration: run.generation)
    let provider = GitLink.shared
    var reported: [String] = []
    run.onNote = { reported = $0 }
    func call(_ name: String, _ args: [String: Any] = [:]) -> [String: Any] { provider.call(name, args, context: context) }
    func ok(_ name: String, _ args: [String: Any] = [:]) -> String {
        let reply = call(name, args)
        expect(reply["isError"] as? Bool == false, "project tool succeeds: \(name) \(reply)")
        return (reply["content"] as! [[String: Any]])[0]["text"] as! String
    }
    expect(!provider.tools(context: context).isEmpty && provider.tools().isEmpty, "Git tools are scoped, never global")
    expect(provider.tools(context: ToolContext(room: UUID(), roots: binding.roots, projectRun: run.id, projectGeneration: run.generation)).isEmpty, "another room cannot use project scope")
    expect(call("git_pull")["isError"] as? Bool == true, "dirty pull refused")
    write("README.md", "AI edit\n")
    _ = ok("git_commit", ["message": "AI change", "paths": ["README.md"]])
    expect(git(["diff", "--cached", "--name-only"], at: root) == "user.txt", "commit preserves unrelated user staging")
    _ = ok("git_push")
    expect(run.log.count == 3 && run.log[0] == "git_pull failed" && run.log[1].hasPrefix("git_commit → ") && run.log[2].hasPrefix("git_push → ") && reported == run.log,
           "project tools land in this turn's work log, failures included")
    let pushed = git(["rev-parse", "refs/heads/main"], at: origin)
    expect(pushed == git(["rev-parse", "HEAD"], at: root) && run.committed && run.pushed, "app records real commit and push")
    expect(call("git_commit", ["message": "bad", "paths": ["../outside"]])["isError"] as? Bool == true, "traversal commit refused")
    expect(call("git_switch", ["name": "stable"])["isError"] as? Bool == true, "direct stable switch refused")
    expect(call("git_force_push")["isError"] as? Bool == true, "force push tool not provided")
    let previous = context
    run.nextAttempt(); context.projectGeneration = run.generation
    expect(provider.call("git_status", [:], context: previous)["isError"] as? Bool == true, "handoff revokes previous generation")
    expect(ok("git_status").contains("user.txt"), "next AI inherits dirty worktree")
    // Complete the preserved user change explicitly outside app tools for a clean publishing fixture.
    _ = git(["commit", "-m", "User edit"], at: root)
    func approved(_ name: String, _ args: [String: Any] = [:], allow: Bool = true, onCard: (() -> Void)? = nil) -> [String: Any] {
        let done = DispatchSemaphore(value: 0); var output: [String: Any] = [:]; var acted = false
        DispatchQueue.global().async { output = call(name, args); done.signal() }
        let limit = Date().addingTimeInterval(15)
        while done.wait(timeout: .now()) != .success && Date() < limit {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            if !acted, let request = ProjectCenter.shared.requests.first(where: { $0.run == run.id }) {
                acted = true; onCard?(); ProjectCenter.shared.decide(request.id, allow: allow)
            }
        }
        expect(acted && !output.isEmpty, "approval card and tool complete")
        return output
    }
    let sha = git(["rev-parse", "HEAD"], at: root)
    let published = approved("git_publish_stable", onCard: {
        write("README.md", "Newer main after approval shown\n")
        _ = git(["add", "README.md"], at: root); _ = git(["commit", "-m", "Later main"], at: root)
    })
    expect(published["isError"] as? Bool == false && git(["rev-parse", "refs/heads/stable"], at: origin) == sha, "stable publishes approved SHA, not main changed during approval")
    let denied = approved("git_publish_stable", allow: false)
    expect(denied["isError"] as? Bool == true && git(["rev-parse", "refs/heads/stable"], at: origin) == sha, "denied deployment leaves stable unchanged")
    let config = #"{"version":1,"commands":{"test":{"executable":"/usr/bin/python3","args":["-c","print('fixture command')"]}}}"#
    write(".ai-illuminati.json", config)
    expect(approved("project_run", ["name": "test"])["isError"] as? Bool == false, "named command runs after approval")
    expect(call("project_run", ["name": "not-registered"])["isError"] as? Bool == true, "unknown command cannot run")
    expect(approved("project_run", ["name": "test"], onCard: { write(".ai-illuminati.json", config + " ") })["isError"] as? Bool == true, "command mutation invalidates approval")
    write(".ai-illuminati.json", config)
    expect(approved("project_run", ["name": "test"], allow: false)["isError"] as? Bool == true, "denied command never starts")
    let expired = ProjectCenter.shared.approve(ProjectApproval(room: run.room, run: run.id, title: "Expired", detail: "fixture"), token: run.attempt, deadline: Date())
    expect(!expired, "approval timeout refuses execution")
    RunLoop.main.run(until: Date().addingTimeInterval(0.1))
    let note = ProjectCenter.shared.expired.filter { $0.run == run.id }
    expect(note.map(\.title) == ["Expired"] && note.first?.deadline != nil && ProjectCenter.shared.requests.isEmpty, "timed-out approval leaves one Ask-again note, not a waiting card")
    // The 🔴 count (banner and Dock): waiting approvals and TODOs that need a decision, parked or not.
    var todos = TodoData(), list = UUID()
    for state in [TodoItem.State.needsYou, .needsYou, .review, .ready] { var item = TodoItem(listID: list, title: "Blocked \(state)"); item.state = state; todos.items.append(item) }
    todos.items[1].parked = TodoPark(questionID: UUID(), at: Date(), reason: "fixture")
    let card = ProjectApproval(room: run.room, run: run.id, title: "Waiting", detail: "fixture")
    expect(Blocked.count(requests: [card], todos: todos) == 3 && Blocked.count(requests: [], todos: TodoData()) == 0,
           "the blocked count adds pending approvals and TODO decisions")
    ProjectCenter.shared.dismiss(note.first!.id)
    expect(ProjectCenter.shared.expired.isEmpty, "dismissing the note removes it")
    // Deciding twice (card and approval window at once) counts once; denied requests leave no timeout note.
    let twice = DispatchSemaphore(value: 0); var twiceAnswer: Bool?
    DispatchQueue.global().async { twiceAnswer = ProjectCenter.shared.approve(ProjectApproval(room: run.room, run: run.id, title: "Twice", detail: "fixture"), token: run.attempt, deadline: Date().addingTimeInterval(10)); twice.signal() }
    var twiceAt = Date().addingTimeInterval(5)
    while ProjectCenter.shared.requests.isEmpty && Date() < twiceAt { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
    if let card = ProjectCenter.shared.requests.first { ProjectCenter.shared.decide(card.id, allow: false); ProjectCenter.shared.decide(card.id, allow: true) }
    twiceAt = Date().addingTimeInterval(5)
    while twice.wait(timeout: .now()) != .success && Date() < twiceAt { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
    RunLoop.main.run(until: Date().addingTimeInterval(0.1))
    expect(twiceAnswer == false && ProjectCenter.shared.requests.isEmpty && ProjectCenter.shared.expired.isEmpty, "first decision wins; a second click is ignored")
    // No app-wide off switch (closing the chat window once refused every card unseen): another chat's stop leaves this card
    // waiting for the approval window, inbox and iPhone; only its own chat's stop refuses it.
    let kept = DispatchSemaphore(value: 0); var keptAnswer: AskLink.Outcome?
    DispatchQueue.global().async { keptAnswer = ProjectCenter.shared.decision(ProjectApproval(room: run.room, run: run.id, title: "Kept", detail: "fixture"), token: run.attempt, deadline: Date().addingTimeInterval(10)); kept.signal() }
    var keptAt = Date().addingTimeInterval(5)
    while !ProjectCenter.shared.requests.contains(where: { $0.title == "Kept" }) && Date() < keptAt { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
    ProjectCenter.shared.cancel(room: UUID())
    RunLoop.main.run(until: Date().addingTimeInterval(0.2))
    expect(kept.wait(timeout: .now()) == .timedOut && ProjectCenter.shared.requests.contains { $0.title == "Kept" }, "a card waits in the list; another chat's stop leaves it")
    ProjectCenter.shared.cancel(room: run.room)
    keptAt = Date().addingTimeInterval(5)
    while kept.wait(timeout: .now()) != .success && Date() < keptAt { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
    RunLoop.main.run(until: Date().addingTimeInterval(0.1))
    expect(keptAnswer == .refused && ProjectCenter.shared.requests.isEmpty && ProjectCenter.shared.expired.isEmpty, "its own chat's stop refuses it")
    // Exceed the ordinary bridge limit (15 s in production, 1 s only in this bridge child).
    write(".ai-illuminati.json", #"{"version":1,"commands":{"delayed":{"executable":"/usr/bin/python3","args":["-c","import time; time.sleep(2); print('long command fixture')"]}}}"#)
    let capability = ToolHub.shared.register(room: run.room, roots: binding.roots, projectRun: run.id, generation: run.generation)
    let manifest = base.appendingPathComponent("bridge.json")
    let object: [String: Any] = ["roots": [["path": root.path, "directory": true]], "level": "view", "cache": base.appendingPathComponent("cache").path, "extractor": WorkspaceInvocation.resources.appendingPathComponent("WorkspaceDocument").path, "tools": ToolHub.socketPath, "toolSession": capability]
    try! JSONSerialization.data(withJSONObject: object).write(to: manifest)
    let client = base.appendingPathComponent("client.py")
    try! """
    import subprocess, sys, json, os
    env = dict(os.environ, AI_ILLUMINATI_TEST_BRIDGE_TIMEOUT='1')
    p = subprocess.Popen([sys.executable, sys.argv[1], sys.argv[2]], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True, env=env)
    def request(i, method, params=None):
        p.stdin.write(json.dumps({'jsonrpc':'2.0','id':i,'method':method,'params':params or {}})+'\\n'); p.stdin.flush()
        return json.loads(p.stdout.readline())['result']
    request(1, 'initialize')
    names = [t['name'] for t in request(2, 'tools/list')['tools']]
    assert 'git_status' in names
    result = request(3, 'tools/call', {'name':'project_run','arguments':{'name':'delayed'}})
    print(json.dumps(result))
    p.stdin.close(); p.wait(timeout=5)
    """.write(to: client, atomically: true, encoding: .utf8)
    let bridgeDone = DispatchSemaphore(value: 0); var bridgeResult = ""; var bridgeApproved = false
    DispatchQueue.global().async {
        bridgeResult = (try? ProjectProcess.run("/usr/bin/python3", [client.path, WorkspaceInvocation.resources.appendingPathComponent("workspace_mcp.py").path, manifest.path], cwd: root.path, token: run.attempt, deadline: Date().addingTimeInterval(40)).output) ?? "bridge failed"
        bridgeDone.signal()
    }
    let bridgeDeadline = Date().addingTimeInterval(45)
    while bridgeDone.wait(timeout: .now()) != .success && Date() < bridgeDeadline {
        RunLoop.main.run(until: Date().addingTimeInterval(0.03))
        if let card = ProjectCenter.shared.requests.first(where: { $0.run == run.id }) { bridgeApproved = true; ProjectCenter.shared.decide(card.id, allow: true) }
    }
    expect(bridgeApproved && bridgeResult.contains("long command fixture") && !bridgeResult.contains("timed out"), "long project tool survives Python bridge timeout and approval")
    // Stop must kill background writers, not merely the foreground build process.
    let startedFile = root.appendingPathComponent("process-started"), leakedFile = root.appendingPathComponent("orphan-wrote")
    let childCode = "import os,time,pathlib; pathlib.Path(" + String(reflecting: startedFile.path) + ").write_text(str(os.getpid())); time.sleep(2); pathlib.Path(" + String(reflecting: leakedFile.path) + ").write_text('leaked')"
    let parentCode = "import subprocess,sys,time; subprocess.Popen([sys.executable,'-c'," + String(reflecting: childCode) + "]); time.sleep(30)"
    let longConfig: [String: Any] = ["version": 1, "commands": ["long": ["executable": "/usr/bin/python3", "args": ["-c", parentCode]]]]
    try! JSONSerialization.data(withJSONObject: longConfig).write(to: root.appendingPathComponent(".ai-illuminati.json"))
    let stoppedDone = DispatchSemaphore(value: 0); var stoppedResult: [String: Any] = [:]
    DispatchQueue.global().async { stoppedResult = call("project_run", ["name": "long"]); stoppedDone.signal() }
    func writerPID() -> pid_t? {
        guard let text = try? String(contentsOf: startedFile, encoding: .utf8),
              let pid = pid_t(text), pid > 0 else { return nil }
        return pid
    }
    let stopDeadline = Date().addingTimeInterval(15)
    while writerPID() == nil && Date() < stopDeadline {
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        if let card = ProjectCenter.shared.requests.first(where: { $0.run == run.id }) { ProjectCenter.shared.decide(card.id, allow: true) }
    }
    expect(writerPID() != nil, "approved background-writer fixture started")
    let childPID = writerPID()!
    // Our child is signalable; EPERM can instead refer to a PID reused by another user.
    func writerAlive() -> Bool { kill(childPID, 0) == 0 }
    outer.cancel()
    while stoppedDone.wait(timeout: .now()) != .success && Date() < stopDeadline { RunLoop.main.run(until: Date().addingTimeInterval(0.03)) }
    let verifyUntil = Date().addingTimeInterval(2.2)
    // A dead writer cannot perform the delayed write; keep the old bound for reaping.
    while Date() < verifyUntil && writerAlive() { RunLoop.main.run(until: Date().addingTimeInterval(0.03)) }
    expect(!writerAlive(), "Stop terminates the ready background writer")
    expect(stoppedResult["isError"] as? Bool == true && !FileManager.default.fileExists(atPath: leakedFile.path), "Stop kills foreground and background project writers")
    let stoppedRecord = ((try? JSONSerialization.jsonObject(with: Data(contentsOf: RunTimings.file(root.path)))) as? [String: Any])?["long"] as? [[String: Any]]
    expect(stoppedRecord?.last?["outcome"] as? String == "stopped" && stoppedRecord?.last?["exit"] == nil, "a stopped command is recorded as stopped")
    outer.cancel()
    for _ in 0..<50 where !run.attempt.isCancelled { Thread.sleep(forTimeInterval: 0.02) }
    expect(run.attempt.isCancelled && call("git_status")["isError"] as? Bool == true, "outer Stop cancels current AI and tool capability")
    // A running TODO's chat: git_push only asks; the app pushes the final HEAD once when the turn ends (after the review).
    let todo = ProjectRun(room: UUID(), binding: selected, token: DebateCancellation()); todo.deferPush = true
    ProjectWork.register(todo); todo.nextAttempt()
    defer { ProjectWork.finish(todo) }
    let scoped = ToolContext(room: todo.room, roots: binding.roots, projectRun: todo.id, projectGeneration: todo.generation)
    func todoCall(_ name: String, _ args: [String: Any] = [:]) -> Bool { provider.call(name, args, context: scoped)["isError"] as? Bool == false }
    let remoteBefore = git(["rev-parse", "refs/heads/main"], at: origin)
    expect((try? provider.pushDeferred(todo)) == .some(nil), "nothing asked: the app pushes nothing")
    write("README.md", "TODO work\n")
    expect(todoCall("git_commit", ["message": "TODO work", "paths": ["README.md"]]) && todoCall("git_push"), "a TODO's commit and git_push succeed")
    expect(todo.pushWanted && !todo.pushed && git(["rev-parse", "refs/heads/main"], at: origin) == remoteBefore, "a TODO's git_push only asks; the remote keeps its commit")
    expect(todo.checkpoint("check").contains("push requested"), "the checkpoint tells a next AI the push is asked for")
    write("README.md", "TODO work after the review\n")
    expect(todoCall("git_commit", ["message": "Review fix", "paths": ["README.md"]]) && todoCall("git_push"), "the review fix commits and asks again")
    expect(git(["rev-parse", "refs/heads/main"], at: origin) == remoteBefore, "still nothing on the remote before the turn ends")
    let finalHead = git(["rev-parse", "HEAD"], at: root)
    expect(((try? provider.pushDeferred(todo)) ?? nil)?.contains(finalHead) == true && todo.pushed
           && git(["rev-parse", "refs/heads/main"], at: origin) == finalHead, "the app pushes the final HEAD once")
    expect(!todoCall("git_status"), "the app's push ends the AI's tool sessions")
    print("PASS: plain-chat projects (repo locks, scoped tools, selective commits, push, dirty handoff, exact-SHA approval, named command approval, Stop and a TODO's one push)")
}

func testProjectHandoff() {
    let root = URL(fileURLWithPath: AccountStore.home).appendingPathComponent("handoff-project")
    try! FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    func git(_ args: [String]) { _ = try! ProjectProcess.git(args, root: root.path) }
    git(["init", "-b", "main"]); git(["config", "user.name", "Fixture"]); git(["config", "user.email", "fixture@example.invalid"])
    git(["remote", "add", "origin", root.path + "/unused-origin"])
    try! "Baseline".write(to: root.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
    git(["add", "README.md"]); git(["commit", "-m", "Initial"])
    let project = try! ProjectProcess.inspect(root.path)
    let model = AppModel()
    model.accounts = [Account(id: "project-claude", provider: .claude, name: "Fixture Claude"), Account(id: "project-codex", provider: .codex, name: "Fixture Codex")]
    let chat = Discussion(model: model)
    chat.configure { $0.mode = 0; $0.soloAccountID = "project-claude" }
    chat.change(chat.currentID) { $0.workspace = WorkspaceBinding(roots: [WorkspaceRoot(path: root.path, directory: true)], project: project) }
    let file = root.appendingPathComponent("unfinished.txt")
    var accounts: [String] = [], oldContext: ToolContext?
    chat.fakeModels.onWorkspace = { account, prompt, binding, _, progress in
        accounts.append(account.id)
        if account.id == "project-claude" {
            try! "partial work".write(to: file, atomically: true, encoding: .utf8)
            // Claude's TodoWrite, through the app's parser and project work's own progress, becomes the plan.
            let todo: [String: Any] = ["type": "assistant", "message": ["content": [["type": "tool_use", "name": "TodoWrite", "input": ["todos": [
                ["content": "Look around", "status": "completed"], ["content": "Change it", "status": "in_progress"]]]]]]]
            StreamParser(provider: .claude, report: progress!).feed(try! JSONSerialization.data(withJSONObject: todo) + Data([0x0A]))
            let todoPlan = ProjectWork.get(binding.projectRunID)!.plan
            expect(todoPlan.prefix(2).map(\.text) == ["Look around", "Change it"] && todoPlan.prefix(2).map(\.status) == [.done, .doing], "TodoWrite shows as the project plan: \(todoPlan.map(\.text))")
            oldContext = ToolContext(room: chat.currentID, roots: binding.roots, projectRun: binding.projectRunID, projectGeneration: binding.projectGeneration)
            // The AI shows its steps; a bad list and another room are refused.
            expect(PlanLink.shared.tools(context: oldContext!).first?["name"] as? String == "work_plan" && PlanLink.shared.tools().isEmpty, "work_plan is scoped to the live project attempt")
            expect(PlanLink.shared.call("work_plan", ["steps": [["text": "x", "status": "maybe"]]], context: oldContext!)["isError"] as? Bool == true, "work_plan refuses an unknown status")
            var elsewhere = oldContext!; elsewhere.room = UUID()
            expect(PlanLink.shared.call("work_plan", ["steps": [["text": "x", "status": "todo"]]], context: elsewhere)["isError"] as? Bool == true, "work_plan refuses another chat")
            let shown = PlanLink.shared.call("work_plan", ["steps": [["text": "Read code", "status": "done"], ["text": "Write fix", "status": "doing"], ["text": "Run tests", "status": "todo"]],
                                                           "note": "found a second bug"], context: oldContext!)
            expect(shown["isError"] as? Bool == false, "work_plan accepts the steps: \(shown)")
            // Claude's TodoWrite does not replace a list made with work_plan.
            let run = ProjectWork.get(binding.projectRunID)!
            expect(!run.setPlan([WorkStep(text: "todo list", status: .todo)], note: nil, generation: run.generation, tool: false), "TodoWrite is ignored once work_plan was used")
            do { _ = try ProjectWork.acquire(binding); expect(false, "other writers cannot enter during an AI turn") } catch {}
            return .failure(.failed("usage limit reached (429)"))
        }
        expect((try! String(contentsOf: file, encoding: .utf8)) == "partial work" && prompt.contains("Usage exhausted"), "next AI receives unfinished file and verified checkpoint")
        expect(GitLink.shared.call("git_status", [:], context: oldContext!)["isError"] as? Bool == true, "old AI capability is revoked before next AI starts")
        expect(prompt.contains("[done] Read code\n[doing] Write fix\n[todo] Run tests"), "next AI gets the work plan in the checkpoint")
        expect(PlanLink.shared.call("work_plan", ["steps": [["text": "stale", "status": "done"]]], context: oldContext!)["isError"] as? Bool == true, "the old AI cannot change the plan after the handoff")
        try! "completed work".write(to: file, atomically: true, encoding: .utf8)
        expect(prompt.contains("[Inbox]"), "the project writer can request required input after a handoff")
        return .success("Project continued. Which branch should I use?\n<needs-you>Which branch should I use?</needs-you>")
    }
    chat.draft = "Continue this project."; chat.send()
    let deadline = Date().addingTimeInterval(30)
    while Date() < deadline && (chat.anyRunning || chat.current.turns.last?.projectCommitted == nil) { RunLoop.main.run(until: Date().addingTimeInterval(0.03)) }
    expect(accounts == ["project-claude", "project-codex"] && chat.current.turns.last?.final == "Project continued. Which branch should I use?",
           "plain-chat project hands off Claude to Codex within the same turn")
    expect(Inbox.make(requests: [], todos: TodoData(), conversations: chat.conversations, running: chat.runningRooms).check.map(\.id) == [chat.currentID],
           "the finished project writer's request is listed in Inbox")
    expect((try! String(contentsOf: file, encoding: .utf8)) == "completed work", "working tree survives handoff without forced commit or pull")
    expect(chat.current.turns.last?.plan?.map(\.text) == ["Read code", "Write fix", "Run tests"] && chat.current.turns.last?.planNote == "found a second bug"
           && chat.current.turns.last?.lastActivityAt != nil, "the plan and the last activity stay on the turn being answered")
    expect((try! ProjectProcess.git(["log", "--oneline"], root: root.path)).split(separator: "\n").count == 1, "handoff never fabricates a checkpoint commit")

    // Claude's own wording for its limits is a usage limit too; a refused permission is not handed over.
    expect(["You've hit your session limit · resets 1:40am (America/Los_Angeles)", "5-hour limit reached ∙ resets 3pm", "You've hit your weekly limit"]
            .allSatisfy { ModelFailures.isOutOfUsage(.failed($0)) } && !ModelFailures.isOutOfUsage(.failed("socket closed")), "Claude's session and weekly limits count as usage limits")
    let triage = ModelFailures.errorTriage(by: "Fixture Claude", error: "tool auto-denied", todo: true)
    expect(triage.contains("tool auto-denied") && triage.contains("Before you continue") && triage.contains("task_ask")
           && !ModelFailures.errorTriage(by: "x", error: "y", todo: false).contains("task_ask"), "the next AI judges the error first; in a TODO it stops with task_ask")
    // Any other failure (a crash, the network) hands the work over as well, with what the AI wrote before it stopped.
    accounts = []
    chat.fakeModels.onWorkspace = { account, prompt, _, _, progress in
        accounts.append(account.id)
        if account.id == "project-claude" { progress?(.text("Fallback works. Now the story drawing in PlaceView.")); return .failure(.failed("socket closed")) }
        expect(prompt.contains("Stopped by an error: ") && prompt.contains("socket closed") && prompt.contains("Before you continue")
               && prompt.contains("Now the story drawing in PlaceView."), "the next AI gets the error to judge and what the last one wrote")
        return .success("Continued after the error.")
    }
    chat.draft = "Keep going."; chat.send()
    let errorDeadline = Date().addingTimeInterval(30)
    while Date() < errorDeadline && (chat.anyRunning || chat.current.turns.last?.final == nil && chat.current.turns.last?.error == nil) { RunLoop.main.run(until: Date().addingTimeInterval(0.03)) }
    expect(accounts == ["project-claude", "project-codex"] && chat.current.turns.last?.final == "Continued after the error." && chat.current.turns.last?.error == nil,
           "a failed project answer is continued by another AI: \(accounts) \(chat.current.turns.last?.error ?? "-")")
    // Nobody else: the turn ends with that error, as before.
    accounts = []
    chat.fakeModels.onWorkspace = { account, _, _, _, _ in accounts.append(account.id); return .failure(.failed("socket closed")) }
    chat.draft = "Again."; chat.send()
    let bothDeadline = Date().addingTimeInterval(30)
    while Date() < bothDeadline && (chat.anyRunning || chat.current.turns.last?.final == nil && chat.current.turns.last?.error == nil) { RunLoop.main.run(until: Date().addingTimeInterval(0.03)) }
    expect(accounts == ["project-claude", "project-codex"] && chat.current.turns.last?.error?.contains("socket closed") == true,
           "each AI fails once, then the error stays: \(accounts) \(chat.current.turns.last?.error ?? "-")")

    // Not picked by hand: the same 10% rule as a plain chat. The last account (Codex) has 5% of its 5-hour limit
    // left, so Claude starts; with enough left it keeps going.
    func left(_ five: Double) -> AIUsage { var u = AIUsage(name: "u"); u.fiveHour = UsageWindow(usedPercent: 100 - five, resetsAt: nil); u.weekly = UsageWindow(usedPercent: 20, resetsAt: nil); return u }
    model.latestUsage = ["project-claude": left(70), "project-codex": left(5)]
    chat.configure { $0.soloAccountID = nil; $0.lastSoloAccountID = "project-codex" }
    accounts = []
    chat.fakeModels.onWorkspace = { account, _, _, _, _ in accounts.append(account.id); return .success("Picked.") }
    func run() {
        chat.draft = "Next step."; chat.send()
        let until = Date().addingTimeInterval(30)
        // A usage-limit error is also a completed turn; the assertion below still checks that error.
        while Date() < until && (chat.anyRunning || (chat.current.turns.last?.final == nil && chat.current.turns.last?.error == nil)) { RunLoop.main.run(until: Date().addingTimeInterval(0.03)) }
    }
    run()
    expect(accounts == ["project-claude"], "project work: the last account under 10% is not started")
    model.latestUsage["project-codex"] = left(60)
    chat.configure { $0.lastSoloAccountID = "project-codex" }
    accounts = []; run()
    expect(accounts == ["project-codex"], "project work: the last account keeps going with 10% or more left")

    // A TODO's chat: after a usage limit only the AIs picked for its list (when it started) take over, never the others.
    let savedTodos = TodoStore.shared
    let todos = TodoStore(url: URL(fileURLWithPath: AccountStore.home).appendingPathComponent("handoff-todos-\(UUID().uuidString).json"))
    TodoStore.shared = todos
    defer { TodoStore.shared = savedTodos }
    let todo = try! todos.add(title: "limited", project: project, projectName: "handoff")
    try! todos.change(todo.id) { $0.state = .running; $0.room = chat.currentID; $0.workers = ["project-claude"] }
    expect(todos.current.workers(room: chat.currentID) == ["project-claude"] && todos.current.workers(room: UUID()) == nil, "a chat's workers come from the TODO running in it")
    chat.configure { $0.soloAccountID = "project-claude"; $0.lastSoloAccountID = nil }
    accounts = []
    chat.fakeModels.onWorkspace = { account, _, _, _, _ in accounts.append(account.id); return .failure(.failed("usage limit reached (429)")) }
    run()
    expect(accounts == ["project-claude"] && chat.current.turns.last?.error?.contains(L("이 TODO에 고른 AI", "picked for this TODO")) == true,
           "a TODO's work is not handed to an AI outside its pick: \(accounts) \(chat.current.turns.last?.error ?? "-")")

    // The turn's push (here a TODO's chat; plain chats the same): git_push only asks, the app pushes once when the turn
    // ends well; a failed push is the turn's error.
    let origin = root.deletingLastPathComponent().appendingPathComponent("handoff-origin-\(UUID().uuidString).git")
    git(["init", "--bare", origin.path]); git(["remote", "set-url", "origin", origin.path])
    let pushing = try! ProjectProcess.inspect(root.path)
    chat.change(chat.currentID) { $0.workspace = WorkspaceBinding(roots: [WorkspaceRoot(path: root.path, directory: true)], project: pushing) }
    func remoteMain() -> String? { try? ProjectProcess.git(["rev-parse", "--verify", "--quiet", "refs/heads/main"], root: origin.path) }
    var asked = false, lose = false
    chat.fakeModels.onWorkspace = { _, prompt, binding, _, _ in
        let context = ToolContext(room: chat.currentID, roots: binding.roots, projectRun: binding.projectRunID, projectGeneration: binding.projectGeneration)
        let remoteAtStart = remoteMain()
        try! "TODO change \(UUID())".write(to: root.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
        let commit = GitLink.shared.call("git_commit", ["message": "TODO change", "paths": ["README.md"]], context: context)
        let push = GitLink.shared.call("git_push", [:], context: context)
        asked = prompt.contains("[Push at the end]") && commit["isError"] as? Bool == false && push["isError"] as? Bool == false && remoteMain() == remoteAtStart
        if lose { try! FileManager.default.moveItem(at: origin, to: origin.appendingPathExtension("gone")) }
        return .success("TODO done.")
    }
    // The pushed mark is saved after the turn ends (with the backup): wait for it, as above.
    func runTodo() {
        chat.draft = "TODO step."; chat.send()
        let until = Date().addingTimeInterval(30)
        while Date() < until && (chat.anyRunning || chat.current.turns.last?.projectCommitted == nil) { RunLoop.main.run(until: Date().addingTimeInterval(0.03)) }
    }
    runTodo()
    let head = try! ProjectProcess.git(["rev-parse", "HEAD"], root: root.path)
    expect(asked && remoteMain() == head && chat.current.turns.last?.projectPushed == true && chat.current.turns.last?.error == nil
           && chat.current.turns.last?.plan?.last?.status == .done,
           "a TODO's turn pushes its final HEAD once, at the end: asked \(asked) remote \(remoteMain() ?? "-") head \(head) pushed \(String(describing: chat.current.turns.last?.projectPushed)) plan \(chat.current.turns.last?.plan?.map { "\($0.text) \($0.status)" } ?? []) \(chat.current.turns.last?.error ?? "-")")
    lose = true; runTodo()
    expect(asked && chat.current.turns.last?.error?.contains(L("push하지 못했어요", "the push failed")) == true && chat.current.turns.last?.projectPushed != true
           && chat.current.turns.last?.plan?.last?.status == .blocked, "a failed TODO push is the turn's error; the commits stay local")
    print("PASS: project AI handoff (same plain chat, same dirty files, next AI continuation, old-token revocation and no forced commit, 10% rule at the start, TODO pick kept, a TODO's one push)")
}

func testFullAuto() {
    let base = URL(fileURLWithPath: AccountStore.home).appendingPathComponent("auto-fixture-" + UUID().uuidString)
    try! FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
    let root = base.appendingPathComponent("repo"), origin = base.appendingPathComponent("origin.git")
    func git(_ args: [String], at folder: URL? = nil) -> String { try! ProjectProcess.git(args, root: (folder ?? base).path) }
    _ = git(["init", "--bare", origin.path]); _ = git(["init", "-b", "main", root.path])
    _ = git(["config", "user.name", "Fixture"], at: root); _ = git(["config", "user.email", "fixture@example.invalid"], at: root)
    _ = git(["remote", "add", "origin", origin.path], at: root)
    try! "{\"version\":1,\"commands\":{\"hello\":{\"executable\":\"/bin/echo\",\"args\":[\"hi\"]}}}".write(to: root.appendingPathComponent(".ai-illuminati.json"), atomically: true, encoding: .utf8)
    _ = git(["add", "."], at: root); _ = git(["commit", "-m", "Initial"], at: root); _ = git(["push", "-u", "origin", "main"], at: root)
    let selected = try! ProjectProcess.inspect(root.path)
    var binding = WorkspaceBinding(roots: [WorkspaceRoot(path: root.path, directory: true, writable: true)], project: selected)

    // Environment: shims first on PATH, no Git/GitHub credentials.
    let env = AutoGuard.environment(["PATH": "/usr/bin:/bin", "GH_TOKEN": "x", "SSH_AUTH_SOCK": "/tmp/agent"])
    expect(env["PATH"]!.hasPrefix(AutoGuard.folder.path) && env["GH_TOKEN"] == nil && env["SSH_AUTH_SOCK"] == nil
           && env["GIT_CONFIG_VALUE_0"] == "" && env["GIT_CONFIG_KEY_1"] == "credential.https://github.com.helper" && env["GH_CONFIG_DIR"] != nil,
           "full auto environment drops Git and GitHub credentials")
    func shell(_ command: String) -> ProjectProcess.Reply {
        let p = Process(), out = Pipe(); p.executableURL = URL(fileURLWithPath: "/bin/bash"); p.arguments = ["-c", command]
        p.environment = env; p.currentDirectoryURL = root; p.standardOutput = out; p.standardError = out
        try! p.run(); let data = out.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
        return ProjectProcess.Reply(status: p.terminationStatus, output: String(decoding: data, as: UTF8.self))
    }
    let push = shell("git -C . push --force origin main")
    expect(push.status != 0 && push.output.contains("git_push"), "git shim refuses push (use the app's git_push)")
    expect(shell("git status --short").status == 0, "other git commands still work")
    let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("auto-rm-" + UUID().uuidString)
    try! "x".write(to: scratch, atomically: true, encoding: .utf8)
    expect(shell("rm -f '\(scratch.path)'").status == 0 && !FileManager.default.fileExists(atPath: scratch.path), "rm deletes temporary files normally")
    expect(shell("rm '\(scratch.path)'").status != 0 && shell("rm -f '\(scratch.path)'").status == 0, "rm keeps missing-file and -f semantics")
    // security: the app's own logins stay out of reach; Claude Code's own item still passes (a made-up one, never found).
    for blocked in ["security find-generic-password -s 'AI Illuminati Google' -w", "security dump-keychain",
                    "security find-generic-password -a oauth -w", "security find-generic-password -ws 'Claude Code-credentials'",
                    "printf 'find-generic-password -s \"AI Illuminati MCP\" -w\\n' | security -i",
                    "printf 'find-generic-password -a \"z -s \"Claude Code-credentials\"\" -s \"AI Illuminati Google\" -w\\n' | security -i"] {
        let r = shell(blocked)
        expect(r.status != 0 && r.output.contains("this Keychain access is blocked here"), "security shim blocks: \(blocked)")
    }
    for passed in ["security find-generic-password -s 'Claude Code-credentials-00000000' -a nobody -w",
                   "printf 'find-generic-password -a \"nobody\" -s \"Claude Code-credentials-00000000\"\\n' | security -i"] {
        expect(!shell(passed).output.contains("this Keychain access is blocked here"), "security shim passes Claude Code's own item: \(passed)")
    }
    expect(AutoGuard.claudeDenied.contains("Bash(/usr/bin/security:*)"), "Claude Bash cannot call /usr/bin/security directly")

    // CLI options: no prompts, native knowledge write denies and Git push denied.
    expect(binding.isFullAuto && !binding.fullAccessActive && !WorkspaceBinding(roots: []).isFullAuto, "linked folders are full auto by default; access opens only during a run")
    binding.fullAuto = false; expect(!binding.isFullAuto, "full auto can be turned off per chat")
    binding.fullAuto = nil; binding.level = .execute; binding.projectRunID = UUID()
    let room = UUID()
    let backup = try! WorkspaceBackup.begin(WorkspaceBinding(roots: binding.roots, level: .write), room: room, runID: binding.projectRunID!)
    let invocation = WorkspaceInvocation(binding: binding, room: room, readOnly: false, backupPath: backup.directory)
    let dir = base.appendingPathComponent("session"); try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let claude = try! invocation.arguments(provider: .claude, original: ["-p", "x", "--tools", "", "--mcp-config", "{}"], directory: dir, web: false, tools: ToolHub.workspaceLink)
    let settingsIndex = claude.firstIndex(of: "--settings")!
    let claudeSettings = try! JSONSerialization.jsonObject(with: Data(claude[settingsIndex + 1].utf8)) as! [String: Any]
    let writeDenials = (claudeSettings["permissions"] as? [String: [String]])?["deny"] ?? []
    expect(claude.contains("bypassPermissions") && claude.contains("default") && !claude.contains("--restricted") && claudeSettings["sandbox"] == nil
           && writeDenials.contains("Edit(/\(AccountStore.supportDir)/memory/**)")
           && claude.contains { $0.contains("Bash(git push:*)") }, "Claude full auto: all tools, no prompts, knowledge writes and push denied")
    let codex = try! invocation.arguments(provider: .codex, original: ["exec", "-C", dir.path, "x"], directory: dir, web: false, tools: ToolHub.workspaceLink)
    expect(codex.contains("sandbox_mode=\"danger-full-access\"") && codex.contains("web_search=\"live\"") && !codex.contains { $0.contains("network_access=false") },
           "Codex full auto: full access with network")

    // No approval card for registered commands; stable publishing keeps its card.
    let run = ProjectRun(room: UUID(), binding: selected, token: DebateCancellation(), fullAuto: true)
    expect(run.deadline.timeIntervalSinceNow > 8 * 3600 && run.activeLimit == 8 * 3600, "full auto runs up to 8 hours")
    ProjectWork.register(run); run.nextAttempt()
    defer { ProjectWork.finish(run) }
    let context = ToolContext(room: run.room, roots: binding.roots, projectRun: run.id, projectGeneration: run.generation)
    let reply = GitLink.shared.call("project_run", ["name": "hello"], context: context)
    let text = ((reply["content"] as? [[String: Any]])?.first?["text"] as? String) ?? ""
    expect(reply["isError"] as? Bool == false && text.contains("hi") && ProjectCenter.shared.requests.isEmpty, "full auto runs registered commands without a card")
    let done = DispatchSemaphore(value: 0); var published: [String: Any] = [:]
    DispatchQueue.global().async { published = GitLink.shared.call("git_publish_stable", [:], context: context); done.signal() }
    var carded = false
    let limit = Date().addingTimeInterval(15)
    while done.wait(timeout: .now()) != .success && Date() < limit {
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        if !carded, let request = ProjectCenter.shared.requests.first(where: { $0.run == run.id }) { carded = true; ProjectCenter.shared.decide(request.id, allow: false) }
    }
    expect(carded && published["isError"] as? Bool == true && (try? ProjectProcess.git(["rev-parse", "--verify", "refs/heads/stable"], root: origin.path)) == nil,
           "full auto still asks before publishing stable; refusal publishes nothing")
    let note = Discussion.fullAutoNote
    expect(!note.contains("will not answer") && !note.contains("Do not publish stable") && note.contains("git_publish_stable") && note.contains("card"),
           "full auto lets a requested stable publish reach its card")
    let folders = ChatFolders.listing(WorkspaceBinding(roots: [WorkspaceRoot(path: "/chat", directory: true, writable: true),
                                                                  WorkspaceRoot(path: "/shared", directory: true),
                                                                  WorkspaceRoot(path: "/repo", directory: true, writable: true)]),
                                         shared: ["/shared"], project: "/repo")
    func compose(_ project: SoloRun.ProjectPart?) -> String {
        SoloRun.composeInstruction(name: "Claude", provider: .claude, folders: folders, fullAccess: false,
                                      picture: "[Picture rule]", helper: "", project: project, peer: "[Peer rule]")
    }
    let plain = compose(nil)
    let projectText = compose(.init(root: "/repo", fullAuto: true, rules: "[Project rules: AGENTS.md]\nTabs."))
    expect(["[Folders]", "/shared (shared folder — read only)", "[Picture rule]", "[Peer rule]", "search the web", "language of the user"]
            .allSatisfy { plain.contains($0) && projectText.contains($0) },
           "project work gets everything a plain chat gets (shared folders, web, pictures, other AIs)")
    expect(projectText.contains("/repo (linked Git project") && projectText.contains("git_status") && projectText.contains(Discussion.fullAutoNote)
            && projectText.contains("Tabs.") && !projectText.contains("not code") && !projectText.contains("Do not run commands")
            && !projectText.contains("Markdown file in the chat folder") && !plain.contains("git_status") && plain.contains("Run commands only to look") && !plain.contains("Do not run commands"),
           "only project work adds the Git steps; plain-only lines stay out of it")
    expect(projectText.hasSuffix("[Peer rule]") && !projectText.contains("\n\n"), "the turn's rules end the instruction, without blank lines")
    let parts = projectText.components(separatedBy: "\n" + NativeSessions.turnMarker + "\n")
    expect(parts.count == 2 && parts[0].contains("/repo (linked Git project") && parts[0].contains("git_status") && parts[0].contains("Tabs.")
            && !parts[0].contains("[Some files") && !parts[0].contains(Discussion.fullAutoNote) && !parts[0].contains("[Picture rule]")
            && parts[1].contains("[Some files, contents not read]") && parts[1].contains(Discussion.fullAutoNote) && parts[1].contains("[Picture rule]")
            && !parts[0].contains("approves the exact command") && !parts[0].contains("sandbox has no network") && !parts[1].contains("approves the exact command")
            && compose(.init(root: "/repo", fullAuto: false, rules: "")).components(separatedBy: NativeSessions.turnMarker).last!.contains("the user approves the exact command"),
           "fixed rules (identity, folders, project, safety) come before the turn marker; files, mode and notes after it")
    print("PASS: full auto (no cards for commands, 8 hours, stable still asks, no Git credentials, git push blocked, rm to Trash outside temp)")
}

func testPeerReview() {
    // Who reviews: the other kind of AI (in an Enterprise chat, of its organization); the same kind only when there is no other.
    let claude = Account(id: "peer-claude", provider: .claude, name: "C"), codex = Account(id: "peer-codex", provider: .codex, name: "G")
    var schoolCodex = Account(id: "peer-codex-school", provider: .codex, name: "GS"); schoolCodex.school = true
    let gsLock = EnterpriseLock(organization: "gs", name: "GS", lockedAt: Date())
    let claude2 = Account(id: "peer-claude-2", provider: .claude, name: "C2"), gemini = Account(id: "peer-gemini", provider: .gemini, name: "Gem")
    expect(Peer.choose(asker: claude, picked: nil, accounts: [claude, codex, gemini], usage: [:], lock: nil)?.id == codex.id, "Claude's reviewer is ChatGPT")
    expect(Peer.choose(asker: codex, picked: nil, accounts: [claude, codex], usage: [:], lock: nil)?.id == claude.id, "ChatGPT's reviewer is Claude")
    expect(Peer.choose(asker: claude, picked: nil, accounts: [claude, codex, schoolCodex], usage: [:], lock: gsLock)?.id == schoolCodex.id, "Enterprise chats keep an Enterprise reviewer of their organization")
    expect(Peer.choose(asker: claude, picked: claude2.id, accounts: [claude, claude2, codex], usage: [:], lock: nil)?.id == codex.id, "a picked reviewer of the same kind gives way to the other kind")
    expect(Peer.choose(asker: claude, picked: nil, accounts: [claude, claude2], usage: [:], lock: nil)?.id == claude2.id, "same kind only when there is no other")
    expect(Peer.choose(asker: claude, picked: nil, accounts: [claude, gemini], usage: [:], lock: nil)?.id == gemini.id, "Gemini reviews too")
    expect(Peer.choose(asker: claude, picked: nil, accounts: [claude], usage: [:], lock: nil) == nil, "nobody else: no reviewer")
    expect(Peer.noIssues("No issues.") && Peer.noIssues("**문제 없음**") && !Peer.noIssues("No issues except one: a crash"), "a clean review is recognised")
    // Older chat files and other Macs' copies have none of the new fields.
    let oldConfig = try? JSONDecoder().decode(ChatConfiguration.self, from: Data(#"{"mode":0,"order":["claude"],"participants":["claude"],"leader":"claude"}"#.utf8))
    expect(oldConfig != nil && oldConfig?.memberIDs == nil && oldConfig?.leadID == nil, "older chat settings still load (no members)")
    // A chat that had review on: its worker and its reviewer become the two members.
    var reviewed = ChatConfiguration(); reviewed.soloAccountID = claude.id; reviewed.peerReview = true
    expect(ChatMembers.migrated(reviewed, accounts: [claude, claude2, codex], lock: nil) == [claude.id, codex.id], "review on: the other kind of AI joins as a member")
    reviewed.peerAccountID = claude2.id
    expect(ChatMembers.migrated(reviewed, accounts: [claude, claude2, codex], lock: nil) == [claude.id, claude2.id], "the reviewer picked by hand joins")
    reviewed.memberIDs = [codex.id]
    expect(ChatMembers.migrated(reviewed, accounts: [claude, codex], lock: nil) == [codex.id], "members saved since then win")
    var turn = ChatTurn(question: "q"); turn.peerNotes = [.init(round: 1, speaker: "G", text: "ok", failed: false)]
    let again = try? JSONDecoder().decode(ChatTurn.self, from: JSONEncoder().encode(turn))
    expect(again?.peerNotes?.first?.text == "ok", "review notes are saved with the turn")
    expect(PeerLink.shared.tools(context: ToolContext(room: UUID(), roots: [])).isEmpty && PeerLink.shared.tools().isEmpty, "ask_ai only while a message is answered")

    // A project chat with Claude and ChatGPT as members: Claude leads; ChatGPT gives opinions and reviews changes, read only.
    let root = URL(fileURLWithPath: AccountStore.home).appendingPathComponent("peer-project-" + UUID().uuidString)
    try! FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    func git(_ args: [String]) -> String { try! ProjectProcess.git(args, root: root.path) }
    _ = git(["init", "-b", "main"]); _ = git(["config", "user.name", "Fixture"]); _ = git(["config", "user.email", "fixture@example.invalid"])
    _ = git(["remote", "add", "origin", root.path + "/unused-origin"])
    try! "Baseline\n".write(to: root.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
    _ = git(["add", "README.md"]); _ = git(["commit", "-m", "Initial"])
    // The user's own unfinished file is not part of any answer's changes.
    try! "mine\n".write(to: root.appendingPathComponent("user-notes.txt"), atomically: true, encoding: .utf8)
    let model = AppModel()
    model.accounts = [claude, codex]
    let chat = Discussion(model: model)
    chat.configure { $0.mode = 0; $0.leadID = claude.id }
    chat.toggleMember(claude.id); chat.toggleMember(codex.id)
    chat.change(chat.currentID) { $0.workspace = WorkspaceBinding(roots: [WorkspaceRoot(path: root.path, directory: true)], project: try! ProjectProcess.inspect(root.path)) }
    expect(chat.picks.crew(project: true).map { $0.lead == claude.id && $0.others == [codex.id] } == true, "the lead works, the other member reviews")
    let room = chat.currentID
    var prompts: [String] = [], peerPrompts: [String] = [], peerViews: [WorkspaceBinding] = [], replies: [String] = []
    var step = 0, verdict = "1. README.md:1 says Second; the user asked for Third."
    var judged: [String] = [], nextRoute = RouteChoice.work, opinionViews: [WorkspaceBinding] = [], busyAsked = 0
    var busyWrites: [String] = [], busyWrote: [String: Any]?   // titles the busy answer adds with todo_add, and the tool's reply
    chat.routeJudge = { prompt in judged.append(prompt); return (nextRoute, "Judge") }
    chat.fakeModels.onWorkspace = { account, prompt, binding, _, _ in
        if prompt.contains("[Project busy]") {
            busyAsked += 1
            // The user asked for TODOs: the AI writes them itself while the project is busy.
            if !busyWrites.isEmpty {
                let turn = Thread.isMainThread ? chat.current.turns.last?.id : DispatchQueue.main.sync { chat.current.turns.last?.id }
                let context = ToolContext(room: room, roots: binding.roots, asker: account, turn: turn)
                for title in busyWrites { busyWrote = TodoAddLink.shared.call("todo_add", ["title": title], context: context) }
                return .success("Added \(busyWrites.count) TODOs.")
            }
        }
        if prompt.contains("[VIEWS SUMMARY]") { return .success("Summary of the views.") }   // the digest: testOpinionDigest
        if prompt.contains("[Opinion mode]") && account.id == claude.id { opinionViews.append(binding); return .success("Claude's view: keep it short.") }
        if account.id == codex.id {
            peerPrompts.append(prompt); peerViews.append(binding)
            return .success(prompt.hasPrefix("[REVIEW]") ? verdict : "Plan is fine, but add a test.")
        }
        prompts.append(prompt)
        let context = ToolContext(room: room, roots: binding.roots, asker: account)
        if prompt.contains("[Review of the changes you just made") {
            try! "Third\n".write(to: root.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
            _ = try! ProjectProcess.git(["commit", "-am", "Third"], root: root.path)
            // A re-check of only the fix, by the reviewer, if the lead wants one (nothing runs by itself).
            let recheck = PeerLink.shared.call("ask_ai", ["message": "Fixed: README.md:1 now says Third. Is point 1 solved?", "purpose": "review", "to": chat.label(codex)], context: context)
            replies.append(((recheck["content"] as? [[String: Any]])?.first?["text"] as? String) ?? "")
            return .success("Took point 1: README now says Third.\nReview: taken 1, left 0")
        }
        if step == 0 {
            expect(PeerLink.shared.tools(context: context).contains { $0["name"] as? String == "ask_ai" }, "the lead has ask_ai")
            for _ in 0...Peer.maxAsks {
                let reply = PeerLink.shared.call("ask_ai", ["message": "My plan: edit README.md"], context: context)
                replies.append(((reply["content"] as? [[String: Any]])?.first?["text"] as? String) ?? "")
            }
        } else {
            try! "Second \(step)\n".write(to: root.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
            _ = try! ProjectProcess.git(["commit", "-am", "Second"], root: root.path)
        }
        return .success("Done \(step).")
    }
    func send(_ text: String) {
        let start = ProcessInfo.processInfo.systemUptime
        let baseline = (prompts.count, peerPrompts.count, judged.count)
        chat.draft = text; chat.send()
        let deadline = Date().addingTimeInterval(30)
        while Date() < deadline && (chat.anyRunning || chat.current.turns.last?.final == nil) { RunLoop.main.run(until: Date().addingTimeInterval(0.03)) }
        if (step == 1 || step == 2) && chat.current.turns.last?.route == .work {
            let calls = Array(prompts.dropFirst(baseline.0)) + Array(peerPrompts.dropFirst(baseline.1)) + Array(judged.dropFirst(baseline.2))
            let bytes = calls.reduce(0) { $0 + $1.utf8.count }
            let ms = Int((ProcessInfo.processInfo.systemUptime - start) * 1000)
            let reviewMS = chat.current.turns.last?.plan?.first.flatMap { step -> Int? in
                guard let start = step.started, let end = step.ended else { return nil }
                return Int(end.timeIntervalSince(start) * 1000)
            }
            print("WORK_SAMPLE fixture=after-\(step) lead=\(prompts.count-baseline.0) peer=\(peerPrompts.count-baseline.1) judge=\(judged.count-baseline.2) promptBytes=\(bytes) elapsedMS=\(ms) reviewStepMS=\(reviewMS ?? -1)")
        }
    }
    send("What does the README say?")
    expect(prompts.first?.contains("[Review is on]") == true && prompts.first?.contains("ask_ai") == true && prompts.first?.contains(chat.label(codex)) == true,
           "the instruction names the reviewer and when to ask")
    expect(replies.count == Peer.maxAsks + 1 && replies.prefix(Peer.maxAsks).allSatisfy { $0.contains("Plan is fine") } && replies.last?.contains("already asked") == true
           && peerPrompts.count == Peer.maxAsks, "ask_ai answers four times per answer, then says to continue alone")
    expect(chat.current.turns.last?.peerNotes?.count == Peer.maxAsks && chat.current.turns.last?.peerNotes?.first?.text.contains("Plan is fine") == true, "each opinion shows under the answer")
    expect(peerPrompts.allSatisfy { !$0.hasPrefix("[REVIEW]") } && prompts.count == 1, "a question that changes nothing is not reviewed")
    expect(chat.configuration.lastSoloAccountID == claude.id, "the lead is kept")

    // A change: ChatGPT reviews this answer's commit (not the user's file); Claude fixes what is right, once.
    step = 1
    send("Change README to Second.")
    let review = peerPrompts.last { $0.hasPrefix("[REVIEW]") } ?? ""
    expect(review.hasPrefix("[REVIEW]") && review.contains("+Second 1") && review.contains("Change README to Second.") && !review.contains("user-notes.txt"),
           "the review reads only what this answer changed")
    expect(peerViews.allSatisfy { $0.project == nil && $0.face == false && $0.roots.allSatisfy { $0.writable != true } }, "the reviewer only reads, with no tools of its own")
    let fix = prompts.last ?? ""
    expect(fix.contains("[Review of the changes you just made") && fix.contains("README.md:1 says Second") && fix.contains("Done 1."), "the lead gets the findings and its own reply")
    let last = chat.current.turns.last
    expect(last?.final?.contains("Done 1.") == true && last?.final?.contains("README now says Third") == true && git(["log", "-1", "--format=%s"]) == "Third"
           && last?.final?.contains("Review: taken") == false, "the fix is made in the same turn and shown after the first reply, without the count line")
    expect(fix.contains("ask_ai") && fix.contains("to \"\(chat.label(codex))\"") && !fix.contains("does not review again, so"), "the lead may send its fixes back to the reviewer")
    let card = last?.peerNotes?.first
    expect(card?.headline?.contains(L("지적 1개 → 반영 1개 / 안 반영 0개", "1 point → 1 taken / 0 left")) == true && card?.headline?.contains("README.md:1") == true
           && card?.text.contains(L("지적 1개", "1 point")) == true, "the review card counts the points taken and left")
    let recheck = peerPrompts.last ?? ""
    expect(last?.peerNotes?.count == 2 && peerPrompts.filter { $0.hasPrefix("[REVIEW]") }.count == 1 && recheck.hasPrefix("[SECOND OPINION]")
           && recheck.contains("Fixed: README.md:1") && recheck.contains("check only those fixes") && replies.last?.contains("Plan is fine") == true,
           "no second review by itself; the lead's re-check goes to the reviewer as ask_ai and shows as its own card")
    expect(last?.plan?.map(\.status) == [.done, .done] && last?.plan?.first?.text.contains(chat.label(codex)) == true, "the app's review and fix steps end done")

    // A clean review: no fix pass.
    step = 2; verdict = "No issues"
    let asked = prompts.count
    send("Change README again.")
    expect(prompts.count == asked + 1 && chat.current.turns.last?.final == "Done 2." && chat.current.turns.last?.peerNotes?.first?.failed == false, "no issues: the answer stands")
    expect(chat.current.turns.last?.plan?.map(\.status) == [.done], "a clean review: one done review step, no fix step")

    expect(judged.count == 3 && judged[1].contains("Change README to Second.") && judged[1].contains("What does the README say?")
           && chat.current.turns.last?.route == .work && chat.current.turns.last?.routeNote?.contains("Judge") == true
           && prompts.last?.contains("[Work mode]") == true,
           "every message is sorted first, with the one before it; work is shown with who judged and told it may be wrong")

    // Opinion: both members answer at the same time, the project read only, no review.
    nextRoute = .all
    let opinionBefore = peerPrompts.filter { $0.hasPrefix("[REVIEW]") }.count, head = git(["rev-parse", "HEAD"])
    send("Is splitting the README a good idea? What do you both think?")
    let opinion = chat.current.turns.last
    expect(opinion?.route == .opinion && opinion?.final == "Claude's view: keep it short." && opinion?.moreAnswers?.first?.text.contains("Plan is fine") == true
           && opinion?.routeNote?.contains("2") == true && opinion?.routeChoice == .all, "opinion: every member answers")
    expect(opinionViews.count == 1 && opinionViews[0].project == nil && opinionViews[0].roots.first { $0.path == root.path }?.writable != true
           && peerViews.last?.roots.allSatisfy { $0.writable != true } == true, "opinion: the project is read only for everyone")
    expect(peerPrompts.filter { $0.hasPrefix("[REVIEW]") }.count == opinionBefore && opinion?.peerNotes == nil && git(["rev-parse", "HEAD"]) == head,
           "opinion: no review, nothing changed")

    // "가자" after the opinions: work, and the lead reads both opinions.
    nextRoute = .work; step = 4
    send("가자")
    expect(opinion?.digest == "Summary of the views." && opinion?.answersOpen == nil
           && opinion?.routeNote?.contains(L("가 정리", " · summed up by ")) == true, "opinion: one summary, the answers folded under it")
    expect(chat.current.turns.last?.route == .work && prompts.last?.contains("Summary of the views.") == true && prompts.last?.contains("Plan is fine") == false,
           "go: the lead works with the opinions' summary in the transcript, not every answer")

    // Run again as opinions: the same message, no judging.
    let judgedBefore = judged.count
    let pending = ChatImage(conversationID: chat.currentID, name: "pending.png")
    chat.draft = "half written"; chat.pendingImages = [pending]
    if let goTurn = chat.current.turns.last { chat.rerun(goTurn, as: .all) }
    expect(chat.draft == "half written" && chat.pendingImages.map(\.id) == [pending.id] && chat.current.turns.last?.images == nil,
           "run again keeps the message being written and its pictures in the box")
    chat.pendingImages = []
    let deadline = Date().addingTimeInterval(30)
    while Date() < deadline && (chat.anyRunning || chat.current.turns.last?.final == nil) { RunLoop.main.run(until: Date().addingTimeInterval(0.03)) }
    expect(chat.current.turns.last?.question == "가자" && chat.current.turns.last?.route == .opinion && judged.count == judgedBefore
           && chat.current.turns.last?.routeNote?.contains(L("직접", "by you")) == true, "run again in the other mode: forced, not judged")

    // One: only the lead answers, read only, nothing reviewed; "Ask the others too" sends it again to everyone, with its pictures.
    nextRoute = .one
    let oneViews = opinionViews.count, onePeers = peerPrompts.count, oneHead = git(["rev-parse", "HEAD"])
    let photo = ChatImage(conversationID: chat.currentID, name: "photo.png")
    chat.pendingImages = [photo]
    send("Does the README still say Third?")
    let one = chat.current.turns.last
    expect(one?.routeChoice == .one && one?.route == .opinion && one?.routeOne == true && one?.final == "Claude's view: keep it short." && one?.moreAnswers == nil
           && peerPrompts.count == onePeers && opinionViews.count == oneViews + 1 && opinionViews.last?.project == nil && git(["rev-parse", "HEAD"]) == oneHead
           && one?.routeNote?.contains(chat.label(claude)) == true, "one: only the lead answers, read only, the other member is not asked")
    if let oneTurn = one { chat.rerun(oneTurn, as: .all) }
    let oneDeadline = Date().addingTimeInterval(30)
    while Date() < oneDeadline && (chat.anyRunning || chat.current.turns.last?.final == nil) { RunLoop.main.run(until: Date().addingTimeInterval(0.03)) }
    let everyone = chat.current.turns.last
    expect(everyone?.question == "Does the README still say Third?" && everyone?.routeChoice == .all && everyone?.moreAnswers?.first?.text.contains("Plan is fine") == true
           && everyone?.images?.map(\.id) == [photo.id] && chat.pendingImages.isEmpty, "ask the others too: everyone answers the same message, with its pictures")

    // Another chat or TODO is changing the project: nothing waits. Judged work gets the plan, read only, and a card that
    // asks the user (TODO or later) and does nothing until they pick; the judge is not told. Opinions still answer at once;
    // "Run as work" on an answer hands over that answer with the card alone; work picked with /w gets the plan and the card.
    let savedTodos = TodoStore.shared
    let busyTodos = TodoStore(url: URL(fileURLWithPath: AccountStore.home).appendingPathComponent("busy-todos-\(UUID().uuidString).json"))
    TodoStore.shared = busyTodos
    defer { TodoStore.shared = savedTodos }
    // The turn as it is the moment its chat leaves runningRooms (willSet: before the queue starts the next message and the
    // screen or the phone sees it end): the card or the TODO note must already be there, not written after the end.
    var wasRunning = chat.runningRooms, endedTurns: [ChatTurn] = []
    let runningWatch = chat.$runningRooms.sink { now in
        for left in wasRunning.subtracting(now) { if let t = chat.conversations.first(where: { $0.id == left })?.turns.last { endedTurns.append(t) } }
        wasRunning = now
    }
    defer { runningWatch.cancel() }
    func atEnd(_ turn: ChatTurn?) -> ChatTurn? { endedTurns.last { $0.id == turn?.id } }
    let writing = chat.soloBinding(chat.currentID), held = try! ProjectWork.acquire(writing)
    expect(!held.isEmpty && ProjectWork.busy(writing), "a held project is seen as busy")
    nextRoute = .work; step = 7
    let busyHead = git(["rev-parse", "HEAD"]), busyJudged = judged.count, busyViews = opinionViews.count
    let started = Date()
    send("Change README to six.")
    let planned = chat.current.turns.last
    expect(judged.count == busyJudged + 1 && judged.last?.contains("busy") == false && planned?.route == .opinion && planned?.routeOne == true
           && planned?.final == "Claude's view: keep it short." && busyAsked == 1 && opinionViews.count == busyViews + 1 && opinionViews.last?.project == nil
           && planned?.busyChoice?.state == .pending && planned?.busyChoice?.holder.isEmpty == false && planned?.inputRequest == BusyPlanRun.busyAsk
           && planned?.busyChoice?.detail.contains("Claude's view") == true && planned?.busyChoice?.title == "Change README to six."
           && git(["rev-parse", "HEAD"]) == busyHead && Date().timeIntervalSince(started) < 10 && ProjectWork.busy(writing)
           && planned?.routeNote?.contains(L("계획만", "plan only")) == true,
           "busy project: judged work answers the plan read only at once, with the card: \(planned?.final ?? planned?.error ?? "-")")
    expect(atEnd(planned)?.busyChoice?.state == .pending && atEnd(planned)?.inputRequest == BusyPlanRun.busyAsk,
           "busy project: the card is on the plan before the chat ends: \(atEnd(planned).map { "\($0.busyChoice == nil ? "no card" : "card")" } ?? "never ended")")
    let plannedID = planned?.id ?? UUID()
    chat.busyLater(room: room, turn: plannedID)
    expect(chat.current.turns.last?.busyChoice?.state == .later && chat.current.turns.last?.inputRequest == nil && busyTodos.current.items.isEmpty,
           "later: nothing happens, no TODO")
    expect(chat.busyToTodo(room: room, turn: plannedID) == nil, "put on the TODO list")
    let made = busyTodos.current.items.first
    expect(busyTodos.current.items.count == 1 && made?.state == .ready && made?.originRoom == room && made?.title == "Change README to six."
           && made?.detail.contains("Claude's view") == true && chat.current.turns.last?.busyChoice?.state == .todo
           && chat.current.turns.last?.busyChoice?.todo == made?.id, "TODO: one, ready without Start, from this chat, with the plan")
    chat.busyCancelTodo(room: room, turn: plannedID)
    expect(busyTodos.current.items.first?.state == .cancelled && chat.current.turns.last?.busyChoice?.state == .pending, "the TODO cancelled: the card asks again")
    nextRoute = .all
    send("Should the README be split while that runs?")
    let splitTurn = chat.current.turns.last
    expect(splitTurn?.routeChoice == .all && splitTurn?.error == nil && splitTurn?.busyChoice == nil, "busy project: opinions still work")
    let cardViews = opinionViews.count, cardAsked = busyAsked
    if let splitTurn { chat.rerun(splitTurn, as: .work) }
    let cardDeadline = Date().addingTimeInterval(30)
    while Date() < cardDeadline && (chat.anyRunning || chat.current.turns.last?.final == nil) { RunLoop.main.run(until: Date().addingTimeInterval(0.03)) }
    let cardOnly = chat.current.turns.last
    expect(cardOnly?.busyChoice?.state == .pending && cardOnly?.finalBy == "AI Illuminati" && opinionViews.count == cardViews && busyAsked == cardAsked
           && cardOnly?.busyChoice?.detail.contains("Summary of the views.") == true, "Run as work while busy: the answer it was pressed on goes to the card, no AI asked")
    expect(atEnd(cardOnly)?.busyChoice?.state == .pending, "Run as work while busy: the card is there before the chat ends")
    ProjectWork.release(held)
    expect(chat.busyRunNow(room: room, turn: plannedID) == nil, "run now once the project is free")
    let runDeadline = Date().addingTimeInterval(30)
    while Date() < runDeadline && (chat.anyRunning || chat.current.turns.last?.final == nil) { RunLoop.main.run(until: Date().addingTimeInterval(0.03)) }
    let ran = chat.current.turns.last
    expect(ran?.route == .work && ran?.question == "Change README to six." && ran?.final?.contains("Done 7.") == true && git(["rev-parse", "HEAD"]) != busyHead
           && chat.current.turns.first { $0.id == plannedID }?.busyChoice?.state == .started, "run now: the work is done here, the card says it started")
    let heldAgain = try! ProjectWork.acquire(writing)
    step = 8
    let slashAsked = busyAsked
    send("/w Change README to eight.")
    expect(chat.current.turns.last?.busyChoice?.state == .pending && busyAsked == slashAsked + 1 && chat.current.turns.last?.error == nil,
           "busy project: work picked with /w gets the plan and the card too")
    expect(atEnd(chat.current.turns.last)?.busyChoice?.state == .pending, "busy project, /w: the card is there before the chat ends")
    // Asked for TODOs while busy: the AI adds them itself (the board is not the work tree), and no card offers the answer again.
    let busyNote = Route.busyNote(holder: "chat 'x'"), viewNote = Route.opinionNote(project: root.path, alone: true)
    expect(busyNote.contains("todo_add") && busyNote.contains("cannot edit its files") && busyNote.contains("shows no card")
           && busyNote.contains("do not call todo_add") && viewNote.contains("TODO board is not the project") && viewNote.contains("Do not try to edit files")
           && Route.opinionNote(project: root.path).contains("Leave the TODO board") && !Route.opinionNote(project: root.path).contains("todo_add"),
           "the busy and opinion notes allow the TODO tools and still keep files and Git read only")
    let boardBefore = busyTodos.current.items.count
    busyWrites = ["README 9", "README 10"]; step = 11; nextRoute = .work
    send("TODO로 README 9, 10 추가해")
    busyWrites = []
    let wroteTurn = chat.current.turns.last
    let added = busyTodos.current.items.filter { ["README 9", "README 10"].contains($0.title) }
    expect(busyWrote?["isError"] as? Bool == false && added.count == 2 && busyTodos.current.items.count == boardBefore + 2 && added.allSatisfy { $0.state == .draft }
           && wroteTurn?.busyChoice == nil && wroteTurn?.inputRequest == nil && wroteTurn?.routeNote?.contains(L("TODO 2개 반영", "2 TODOs written")) == true
           && ProjectWork.busy(writing),
           "busy project, TODOs asked for: written by the AI, no card, no inbox ask: \(String(describing: busyWrote)) \(wroteTurn?.routeNote ?? "-")")
    expect(atEnd(wroteTurn)?.routeNote?.contains(L("TODO 2개 반영", "2 TODOs written")) == true && atEnd(wroteTurn)?.busyChoice == nil,
           "busy project, TODOs written: the note is there before the chat ends: \(atEnd(wroteTurn)?.routeNote ?? "never ended")")
    step = 12
    send("/w Change README to twelve.")
    expect(chat.current.turns.last?.busyChoice?.state == .pending && chat.current.turns.last?.inputRequest == BusyPlanRun.busyAsk
           && busyTodos.current.items.count == boardBefore + 2, "busy project, the plan only: the card still comes")
    expect(atEnd(chat.current.turns.last)?.busyChoice?.state == .pending, "busy project, the plan only: the card is there before the chat ends")
    ProjectWork.release(heldAgain)
    expect(!ProjectWork.busy(writing), "free again after release")
    nextRoute = .one

    // @ two members: their opinions, read only, not judged; @ one: that one works, not judged.
    let pickedJudged = judged.count, pickedViews = opinionViews.count, pickedReviews = peerPrompts.filter { $0.hasPrefix("[REVIEW]") }.count, pickedHead = git(["rev-parse", "HEAD"])
    chat.draftMentions = [claude.id, codex.id]
    send("@\(chat.label(claude)) @\(chat.label(codex)) Should the README be split?")
    let picked = chat.current.turns.last
    expect(judged.count == pickedJudged && picked?.route == .opinion && picked?.routeChoice == .all && picked?.mentions == [claude.id, codex.id]
           && picked?.routeNote?.contains("2") == true && picked?.routeNote?.contains(L("직접", "by you")) == true, "@ two: opinions, not judged")
    expect(Set([picked?.final ?? ""] + (picked?.moreAnswers?.map(\.text) ?? [])) == ["Claude's view: keep it short.", "Plan is fine, but add a test."],
           "@ two: both answer")
    expect(opinionViews.count == pickedViews + 1 && opinionViews.last?.project == nil && opinionViews.last?.roots.first { $0.path == root.path }?.writable != true
           && peerViews.last?.roots.allSatisfy { $0.writable != true } == true && peerPrompts.filter { $0.hasPrefix("[REVIEW]") }.count == pickedReviews
           && picked?.peerNotes == nil && git(["rev-parse", "HEAD"]) == pickedHead, "@ two: the project is read only, nothing reviewed or changed")
    step = 5
    chat.draftMentions = [claude.id]
    send("@\(chat.label(claude)) Change README to five.")
    expect(judged.count == pickedJudged && chat.current.turns.last?.route == nil && chat.current.turns.last?.final == "Done 5."
           && git(["log", "-1", "--format=%s"]) == "Second", "@ one: that AI works, not judged")

    // One member left: no review, and the message is still judged (Route.swift).
    let judgedAlone = judged.count
    chat.toggleMember(codex.id)
    step = 3; nextRoute = .work
    let before = peerPrompts.count
    send("Change README once more.")
    let closing = Date().addingTimeInterval(5)   // the worker closes ask_ai just after the answer is shown
    while Date() < closing && PeerLink.shared.session(room) != nil { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
    expect(prompts.last?.contains("[Review is on]") == false && prompts.last?.contains("ask_ai") == true && peerPrompts.count == before
           && chat.current.turns.last?.peerNotes == nil && chat.current.turns.last?.unreviewed == nil
           && PeerLink.shared.tools(context: ToolContext(room: room, roots: [])).isEmpty,
           "one member: no reviews, but ask_ai still reaches the other AI on this Mac")
    expect(judged.count == judgedAlone + 1 && chat.current.turns.last?.route == .work && !judged.last!.contains("ALL —"), "one member: judged too, never offered several views")
    // Ask for opinions again with one member left: that member answers alone, read only, instead of failing.
    let aloneHead = git(["rev-parse", "HEAD"]), aloneViews = opinionViews.count
    if let aloneTurn = chat.current.turns.last { chat.rerun(aloneTurn, as: .all) }
    let aloneDeadline = Date().addingTimeInterval(30)
    while Date() < aloneDeadline && (chat.anyRunning || (chat.current.turns.last?.final == nil && chat.current.turns.last?.error == nil)) { RunLoop.main.run(until: Date().addingTimeInterval(0.03)) }
    let alone = chat.current.turns.last
    expect(alone?.routeChoice == .one && alone?.error == nil && alone?.final == "Claude's view: keep it short." && opinionViews.count == aloneViews + 1
           && git(["rev-parse", "HEAD"]) == aloneHead && peerPrompts.count == before, "opinions again with one member left: it answers alone, read only")
    // One member, another writer holds the project: no waiting, the plan read only and the card; @ one AI too.
    let aloneBusyViews = opinionViews.count, aloneLocks = try! ProjectWork.acquire(chat.soloBinding(chat.currentID))
    step = 9
    send("Change README to seven.")
    expect(chat.current.turns.last?.busyChoice?.state == .pending && chat.current.turns.last?.error == nil && opinionViews.count == aloneBusyViews + 1
           && git(["rev-parse", "HEAD"]) == aloneHead, "one member, busy project: the plan and the card, nothing waits")
    chat.draftMentions = [claude.id]; step = 10
    send("@\(chat.label(claude)) Change README to eight.")
    expect(chat.current.turns.last?.busyChoice?.state == .pending && chat.current.turns.last?.error == nil && opinionViews.count == aloneBusyViews + 2
           && git(["rev-parse", "HEAD"]) == aloneHead, "@ one, busy project: the plan and the card too")
    ProjectWork.release(aloneLocks)
    // No members checked: like a TODO, the app picks the reviewer (another kind than the AI that worked); a question is not reviewed.
    expect(ChatMembers.autoReviewers([claude, codex], usage: [:], picks: [codex.id: false]) { _ in true } == [claude.id]
           && ChatMembers.autoReviewers([claude, codex], usage: [codex.id: { var u = AIUsage(name: "x"); u.needsLogin = true; return u }()], picks: [:]) { _ in true } == [claude.id]
           && ChatMembers.autoReviewers([claude, codex], usage: [:], picks: [:], except: claude.id) { _ in true } == [codex.id],
           "automatic reviewers: switched off, signed out or the AI picked with @ are left out")
    chat.toggleMember(claude.id)
    expect(chat.picks.memberIDs.isEmpty, "members automatic again")
    step = 6
    let autoReviews = peerPrompts.filter { $0.hasPrefix("[REVIEW]") }.count
    send("Change README to six.")
    let autoWork = chat.current.turns.last
    expect(peerPrompts.filter { $0.hasPrefix("[REVIEW]") }.count == autoReviews + 1 && peerPrompts.last?.contains("+Second 6") == true
           && autoWork?.peerNotes?.first?.headline?.contains(L("문제 없음", "no issues")) == true && autoWork?.final == "Done 6.",
           "members automatic: a change is reviewed by an AI the app picks")
    testRoute()
    print("PASS: review (members: lead works, the other opines and reviews read only, four asks per answer, only changes reviewed, one fix in the same turn, older review chats migrate)")
}

func testRequestReview() {
    // request_review: the lead asks for the review during its answer (before its one full test). It waits at most
    // Peer.reviewWait; a reviewer that fails at once gives way to the next member; the review never stops the work.
    let inline = ReviewRequest(), automatic = ReviewRequest()
    expect(inline.begin(.inline) && !inline.begin(.afterAnswer) && inline.waiting,
           "a requested review owns the turn even before it returns")
    expect(inline.finish(.skipped("late")) && !inline.finish(.clean(by: "late")) && !inline.begin(.afterAnswer),
           "a timeout is terminal and never starts another review")
    expect(automatic.begin(.afterAnswer) && !automatic.begin(.inline) && !automatic.waiting,
           "a late tool cannot start a second review during the automatic review")
    let claude = Account(id: "rr-claude", provider: .claude, name: "C"), codex = Account(id: "rr-codex", provider: .codex, name: "G")
    let gemini = Account(id: "rr-gemini", provider: .gemini, name: "Gem")
    let root = URL(fileURLWithPath: AccountStore.home).appendingPathComponent("request-review-" + UUID().uuidString)
    try! FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    func git(_ args: [String]) -> String { try! ProjectProcess.git(args, root: root.path) }
    _ = git(["init", "-b", "main"]); _ = git(["config", "user.name", "Fixture"]); _ = git(["config", "user.email", "fixture@example.invalid"])
    _ = git(["remote", "add", "origin", root.path + "/unused-origin"])
    try! "Baseline\n".write(to: root.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
    _ = git(["add", "README.md"]); _ = git(["commit", "-m", "Initial"])
    let model = AppModel()
    model.accounts = [claude, codex, gemini]
    let chat = Discussion(model: model)
    chat.configure { $0.mode = 0; $0.leadID = claude.id }
    chat.toggleMember(claude.id); chat.toggleMember(codex.id); chat.toggleMember(gemini.id)
    chat.change(chat.currentID) { $0.workspace = WorkspaceBinding(roots: [WorkspaceRoot(path: root.path, directory: true)], project: try! ProjectProcess.inspect(root.path)) }
    var judgments = 0
    chat.routeJudge = { _ in judgments += 1; return (.work, "Judge") }
    let room = chat.currentID, lock = NSLock()
    var leadPrompts: [String] = [], reviewers: [String] = [], replies: [String] = [], again: [String] = [], offered: [String] = []
    var verdict = "No issues", failures = 0, delay: TimeInterval = 0, step = 0, change = true, took: TimeInterval = 0
    var signOutReviewers = false
    func text(_ result: [String: Any]) -> String { ((result["content"] as? [[String: Any]])?.first?["text"] as? String) ?? "" }
    chat.fakeModels.onWorkspace = { account, prompt, binding, _, _ in
        if account.id != claude.id {
            lock.lock(); reviewers.append(account.id); let fail = failures > 0; if fail { failures -= 1 }; let wait = delay; let said = verdict; lock.unlock()
            if wait > 0 { Thread.sleep(forTimeInterval: wait) }
            return fail ? .failure(.failed("usage limit")) : .success(said)
        }
        leadPrompts.append(prompt); step += 1
        let context = ToolContext(room: room, roots: binding.roots, asker: account)
        offered = PeerLink.shared.tools(context: context).compactMap { $0["name"] as? String }
        if change {
            try! "Change \(step)\n".write(to: root.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
            _ = try! ProjectProcess.git(["commit", "-am", "Change \(step)"], root: root.path)
        }
        if signOutReviewers {
            DispatchQueue.main.sync {
                var usage = AIUsage(name: "signed out"); usage.needsLogin = true
                model.latestUsage = [codex.id: usage, gemini.id: usage]
            }
        }
        let asked = Date()
        let reply = text(PeerLink.shared.call("request_review", ["summary": "README now says Change \(step)."], context: context))
        replies.append(reply); took = Date().timeIntervalSince(asked)
        again.append(text(PeerLink.shared.call("request_review", ["summary": "again"], context: context)))
        return .success(reply.contains("[Review of your changes") ? "Fixed README.\nReview: taken 1, left 0" : "Done \(step).")
    }
    var problems: [Any] = []
    let observer = NotificationCenter.default.addObserver(forName: .projectWorkEnded, object: nil, queue: nil) { problems.append($0.userInfo?["problem"] as Any) }
    defer { NotificationCenter.default.removeObserver(observer) }
    func send(_ message: String, sample: String? = nil) {
        let baseline = (leadPrompts.count, reviewCount(), judgments)
        chat.draft = message; chat.send()
        let deadline = Date().addingTimeInterval(30)
        while Date() < deadline && (chat.anyRunning || chat.current.turns.last?.final == nil) { RunLoop.main.run(until: Date().addingTimeInterval(0.03)) }
        if let sample {
            print("WORK_SAMPLE fixture=\(sample) lead=\(leadPrompts.count - baseline.0) peer=\(reviewCount() - baseline.1) judge=\(judgments - baseline.2) reviewWaitMS=\(Int(took * 1000))")
        }
    }
    func reviewCount() -> Int { lock.lock(); defer { lock.unlock() }; return reviewers.count }

    // Findings: they come back to the lead in the same answer; no review and no fix pass after it.
    verdict = "1. README.md:1 should say Third."
    send("Change the README.", sample: "inline")
    let found = chat.current.turns.last
    expect(leadPrompts.first?.contains("request_review") == true && offered.first == "request_review" && offered.contains("ask_ai"),
           "the lead is told to ask for the review itself, before its full test")
    expect(replies.last?.contains("[Review of your changes") == true && replies.last?.contains("README.md:1 should say Third.") == true
           && replies.last?.contains("Review: taken N, left M") == true && replies.last?.contains("full test once") == true, "the findings come back in the tool's reply")
    expect(again.last?.contains("already requested") == true && reviewCount() == 1 && leadPrompts.count == 1, "once per answer: no second review, no fix pass after the answer")
    expect(found?.final == "Fixed README." && found?.peerNotes?.count == 1
           && found?.peerNotes?.first?.headline?.contains(L("지적 1개 → 반영 1개 / 안 반영 0개", "1 point → 1 taken / 0 left")) == true,
           "the lead's count goes to the review card and leaves the reply")

    // The first reviewer fails at once (usage limit): the next member reviews, within the same wait.
    verdict = "No issues"; failures = 1
    let before = reviewCount()
    send("Change the README again.")
    lock.lock(); let pair = Array(reviewers.suffix(2)); lock.unlock()
    expect(reviewCount() == before + 2 && Set(pair).count == 2 && !pair.contains(claude.id) && replies.last?.contains("no issues") == true
           && chat.current.turns.last?.error == nil && chat.current.turns.last?.unreviewed == nil, "a reviewer that fails gives way to the next member once (reviewed: no TODO note)")

    // Both fail: no review, and the work goes on (no problem reported, the step is not blocked).
    failures = 2
    send("Change it a third time.")
    let failed = chat.current.turns.last
    expect(replies.last?.hasPrefix("No review: the review failed") == true && failed?.error == nil && failed?.final == "Done \(step)."
           && failed?.plan?.allSatisfy { $0.status == .done } == true && failed?.unreviewed == true, "nobody could review: go on without it")
    let ended = Date().addingTimeInterval(3)
    while Date() < ended && problems.count < 3 { RunLoop.main.run(until: Date().addingTimeInterval(0.03)) }
    expect(problems.count == 3 && problems.allSatisfy { ($0 as? String) == nil }, "a review that could not be done is no problem for the turn (it pushes, a TODO is not an error)")

    // Too slow: the lead goes on after the wait; the late review only updates its card.
    let wait = Peer.reviewWait
    // `took` also has the snapshot's git calls before the wait: a wide margin under the reviewer's delay.
    Peer.reviewWait = 1; delay = 4
    send("Change it a fourth time.", sample: "delayed")
    let slow = chat.current.turns.last
    expect(replies.last?.contains("no result within") == true && took < 3 && slow?.error == nil && slow?.unreviewed == true
           && slow?.plan?.first?.text.contains(L("검토 없이 진행", "Went on without a review")) == true, "a late review does not hold the lead")
    let late = Date().addingTimeInterval(7)
    while Date() < late && chat.current.turns.last?.peerNotes?.first?.headline?.contains(L("검수 중", "reviewing")) != false { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
    expect(chat.current.turns.last?.peerNotes?.first?.headline?.contains(L("문제 없음", "no issues")) == true && leadPrompts.count == 4,
           "the late result shows on its card; the lead is not called again")
    Peer.reviewWait = wait; delay = 0

    // A clean review without a fallback or a fix.
    let cleanBefore = reviewCount()
    send("Change README with no findings.", sample: "inline-clean")
    expect(reviewCount() == cleanBefore + 1 && replies.last?.contains("no issues") == true
           && leadPrompts.count == 5, "a clean inline review needs no extra calls")

    // Nothing changed yet: nothing to review, and the call is not used up.
    change = false
    send("Look at the README.")
    expect(replies.last?.contains("Nothing changed") == true && again.last?.contains("Nothing changed") == true, "no changes: nothing to review")

    // A nonmember keeps PeerLink reachable when both reviewers sign out after the tool was offered.
    model.accounts.append(Account(id: "rr-other", provider: .codex, name: "Other"))
    let prior = reviewCount()
    change = true; signOutReviewers = true
    send("Change README after sign-out.")
    let alone = chat.current.turns.last
    expect(replies.last?.hasPrefix("No review: \(Peer.noReviewer)") == true, "no member can review: \(replies.last ?? "-")")
    expect(reviewCount() == prior && alone?.peerNotes == nil && alone?.unreviewed == nil && alone?.final == "Done \(step).",
           "no reviewer: the lead finishes without a card or a failed review note")
    if ProcessInfo.processInfo.environment["AI_ILLUMINATI_WORK_SAMPLES"] == "1" {
        measureWorkTurns()
    }
    print("PASS: request_review (findings in the same answer, next member after a failure, late or failed reviews never stop the work)")
}

// Optional timing fixture. Real routing, Git writes and review handoff with fake model replies.
// Compile/test commands are measured separately to avoid recursively starting the suite.
private func measureWorkTurns() {
    let lead = Account(id: "bench-lead", provider: .claude, name: "Writer")
    let peer = Account(id: "bench-peer", provider: .codex, name: "Reader")
    let cases = [("docs", "README.md", "New wording"),
                 ("ui", "app/modules/AIChat/ChatWindow.swift", "let label = \"Send\""),
                 ("store", "app/modules/AIChat/ChatRecords.swift", "try data.write(to: url, options: .atomic)")]
    for n in 1...3 {
        for (name, path, value) in cases {
            let root = URL(fileURLWithPath: AccountStore.home).appendingPathComponent(UUID().uuidString)
            let file = root.appendingPathComponent(path)
            try! FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            func git(_ args: [String]) { _ = try! ProjectProcess.git(args, root: root.path) }
            git(["init", "-b", "main"])
            git(["config", "user.name", "Fixture"])
            git(["config", "user.email", "fixture@example.invalid"])
            try! "Original\n".write(to: file, atomically: true, encoding: .utf8)
            git(["remote", "add", "origin", root.path + "/unused-origin"])
            git(["add", path]); git(["commit", "-m", "Fixture"])
            let model = AppModel(persist: false)
            model.accounts = [lead, peer]
            let chat = Discussion(model: model)
            chat.configure { $0.mode = 0; $0.leadID = lead.id }
            chat.toggleMember(lead.id); chat.toggleMember(peer.id)
            let id = chat.currentID
            chat.change(id) { $0.workspace = WorkspaceBinding(roots: [WorkspaceRoot(path: root.path, directory: true)], project: try! ProjectProcess.inspect(root.path)) }
            var judged = 0, wrote = 0, reviewed = 0
            let clock = { ProcessInfo.processInfo.systemUptime }
            var start = 0.0, first = 0.0, wait = 0.0
            chat.routeJudge = { _ in judged += 1; return (.work, "Judge") }
            chat.fakeModels.onWorkspace = { account, _, binding, _, _ in
                if account.id == peer.id { reviewed += 1; return .success("No issues") }
                first = clock(); wrote += 1
                try! (value + "\n").write(to: file, atomically: true, encoding: .utf8)
                let context = ToolContext(room: id, roots: binding.roots, asker: lead)
                let asked = clock()
                _ = PeerLink.shared.call("request_review", ["summary": "Edited " + path], context: context)
                wait = clock() - asked
                return .success("Done.")
            }
            chat.draft = "Change " + path
            start = clock()
            chat.send()
            while clock() - start < 30 && (chat.anyRunning || chat.current.turns.last?.final == nil) {
                RunLoop.main.run(until: Date().addingTimeInterval(0.01))
            }
            let elapsed = clock() - start
            expect(chat.current.turns.last?.final == "Done." && !chat.anyRunning && judged == 1 && wrote == 1 && reviewed == 1,
                   "one sorted project turn and one review for " + name)
            print("WORK_TIMING case=\(name) run=\(n) judge=\(judged) lead=\(wrote) peer=\(reviewed) toLeadMS=\(Int((first-start)*1000)) reviewMS=\(Int(wait*1000)) totalMS=\(Int(elapsed*1000))")
        }
    }
}

// A project chat with one member is judged too (Route.swift): a question is answered read only, without the project's
// lock; an order to change is work. The judge is offered only the ways this chat can take. No AI judges here: no clear
// verdict, so the expressions decide, as when no AI can judge.
func testRouteJudged() {
    let claude = Account(id: "judged-claude", provider: .claude, name: "C")
    let root = URL(fileURLWithPath: AccountStore.home).appendingPathComponent("judged-project-" + UUID().uuidString)
    try! FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    func git(_ args: [String]) -> String { try! ProjectProcess.git(args, root: root.path) }
    _ = git(["init", "-b", "main"]); _ = git(["config", "user.name", "Fixture"]); _ = git(["config", "user.email", "fixture@example.invalid"])
    _ = git(["remote", "add", "origin", root.path + "/unused-origin"])
    try! "Baseline\n".write(to: root.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
    _ = git(["add", "README.md"]); _ = git(["commit", "-m", "Initial"])
    let model = AppModel()
    model.accounts = [claude]
    let chat = Discussion(model: model)
    chat.configure { $0.mode = 0; $0.leadID = claude.id }
    chat.toggleMember(claude.id)
    chat.change(chat.currentID) { $0.workspace = WorkspaceBinding(roots: [WorkspaceRoot(path: root.path, directory: true)], project: try! ProjectProcess.inspect(root.path)) }
    var asked: [String] = [], views: [WorkspaceBinding] = [], heldWhileAnswering: [Bool] = []
    Discussion.judgeReplyForTests = { judge, prompt in asked.append(prompt); expect(judge.model == "haiku" && judge.effort == "low", "Claude judges with Haiku"); return nil }
    defer { Discussion.judgeReplyForTests = { _, _ in "WORK" } }
    chat.fakeModels.onWorkspace = { _, prompt, binding, _, _ in
        views.append(binding)
        heldWhileAnswering.append(ProjectWork.busy(chat.soloBinding(chat.currentID)))
        if !prompt.contains("[Opinion mode]") {
            try! "Fixed\n".write(to: root.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
            _ = git(["commit", "-am", "Fix"])
        }
        return .success("ok")
    }
    func send(_ text: String) {
        chat.draft = text; chat.send()
        let deadline = Date().addingTimeInterval(30)
        while Date() < deadline && (chat.anyRunning || chat.current.turns.last?.final == nil) { RunLoop.main.run(until: Date().addingTimeInterval(0.03)) }
    }
    send("이게 뭔말이야")
    let question = chat.current.turns.last
    expect(asked.count == 1 && question?.routeChoice == .one && question?.routeOne == true && views.last?.project == nil && heldWhileAnswering.last == false
           && question?.routeNote?.contains(L("규칙", "rules")) == true, "one member, a question: one, read only, the project not held")
    expect(asked[0].contains("WORK —") && asked[0].contains("MEETING —") && !asked[0].contains("ALL —") && asked[0].contains("이게 뭔말이야"),
           "one member: the judge is not offered several views")
    send("이 버그 고쳐줘")
    let fix = chat.current.turns.last
    expect(asked.count == 2 && fix?.route == .work && views.last?.project != nil && git(["log", "-1", "--format=%s"]) == "Fix", "one member, an order to change: work")
    send("좋네!")
    expect(asked.count == 2 && chat.current.turns.last?.routeChoice == .one, "a fixed rule (plain agreement) needs no judge")
    print("PASS: one-member project chats are judged (question → one without the lock, change → work)")
}

// Model pick 3/4: a project chat's message judged an opinion, with nobody checked: Auto answers it like any message (AccountRule),
// so the account it moved to is kept for the next message and the move is noted. Made-up accounts and readings.
func testOpinionAutoPick() {
    let a = Account(id: "opinion-auto-a", provider: .claude, name: "OA"), b = Account(id: "opinion-auto-b", provider: .codex, name: "OB")
    let root = URL(fileURLWithPath: AccountStore.home).appendingPathComponent("opinion-auto-" + UUID().uuidString)
    try! FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    func git(_ args: [String]) -> String { try! ProjectProcess.git(args, root: root.path) }
    _ = git(["init", "-b", "main"]); _ = git(["config", "user.name", "Fixture"]); _ = git(["config", "user.email", "fixture@example.invalid"])
    _ = git(["remote", "add", "origin", root.path + "/unused-origin"])
    try! "Baseline\n".write(to: root.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
    _ = git(["add", "README.md"]); _ = git(["commit", "-m", "Initial"])
    func reading(five: Double, week: Double) -> AIUsage {
        var u = AIUsage(name: "u"); u.checkedAt = Date()
        u.fiveHour = UsageWindow(usedPercent: 100 - five, resetsAt: nil); u.weekly = UsageWindow(usedPercent: 100 - week, resetsAt: nil); return u
    }
    let model = AppModel()
    model.accounts = [a, b]
    model.latestUsage = [a.id: reading(five: 5, week: 50), b.id: reading(five: 100, week: 60)]
    let chat = Discussion(model: model)
    chat.configure { $0.mode = 0; $0.lastSoloAccountID = a.id }
    chat.change(chat.currentID) { $0.workspace = WorkspaceBinding(roots: [WorkspaceRoot(path: root.path, directory: true)], project: try! ProjectProcess.inspect(root.path)) }
    Discussion.judgeReplyForTests = { _, _ in "ONE" }
    defer { Discussion.judgeReplyForTests = { _, _ in "WORK" } }
    var calls: [String] = []
    chat.fakeModels.onWorkspace = { account, prompt, _, _, _ in
        if prompt.contains("[Opinion mode]") { calls.append(account.id) }
        return .success("View from \(account.id).")
    }
    chat.draft = "이 구조 어떻게 생각해?"; chat.send()
    let deadline = Date().addingTimeInterval(30)
    while Date() < deadline && (chat.anyRunning || chat.current.turns.last?.final == nil) { RunLoop.main.run(until: Date().addingTimeInterval(0.03)) }
    let turn = chat.current.turns.last
    expect(turn?.routeChoice == .one && calls == [b.id] && turn?.final == "View from \(b.id).", "A under 10%: B gives the view: \(calls)")
    expect(chat.configuration.lastSoloAccountID == b.id, "the opinion's account is kept for the next message: \(chat.configuration.lastSoloAccountID ?? "-")")
    expect(turn?.orderNote?.contains(chat.label(b)) == true, "the move is noted: \(turn?.orderNote ?? "no note")")
    print("PASS: an opinion answered by Auto is picked, kept and noted like any message")
}

func testRoute() {
    expect(Route.parse("WORK") == .work && Route.parse(" one.") == .one && Route.parse("ALL") == .all && Route.parse("Opinion") == .all
           && Route.parse("ONE, not ALL") == nil && Route.parse("NONE") == nil && Route.parse("음") == nil, "the sorter's word is read, whole words only")
    let prompt = Route.prompt(question: "수정하지 말고 의견만", history: [])
    expect(prompt.contains("수정하지 말고 의견만") && prompt.contains("ONE") && prompt.contains("ALL") && !prompt.contains("WORK —") && !prompt.contains("[Last answer]")
           && prompt.contains("forbids changes"), "the sorter gets the message and the rules; told not to change, it is not offered work")
    var offered = ChatTurn(question: "버튼 고칠 수 있어?"); offered.final = String(repeating: "설명. ", count: 1000) + "괜찮으시면 \"가자\"라고 해 주세요."
    let long = Route.prompt(question: String(repeating: "가", count: 5000) + "끝\n> 예전 지시", history: [ChatTurn(question: "첫 질문"), offered])
    expect(long.contains("- 첫 질문") && long.contains("가자\"라고 해 주세요.") && long.contains("끝") && long.contains("(quoted) 예전 지시") && long.count < 9600,
           "long texts keep their start and end; quotes are marked")
    expect(Route.rule(question: "가자", previous: offered) == .work && Route.rule(question: "가자", previous: ChatTurn(question: "q")) == nil
           && Route.rule(question: "좋네!", previous: offered) == .one && Route.rule(question: "버튼 고쳐줘", previous: offered) == nil, "fixed rules: go after an offer, plain agreement")
    // With the chat's goal open (ChatGoal.swift) a bare go word is work even without an offer; "don't change" still wins.
    expect(Route.rule(question: "수정 ㄱㄱ", previous: offered) == .work && Route.rule(question: "다 해놔", previous: ChatTurn(question: "q")) == nil
           && Route.rule(question: "다 해놔", previous: ChatTurn(question: "q"), goalOpen: true) == .work
           && Route.rule(question: "시작해", previous: nil, goalOpen: true) == .work && Route.rule(question: "고쳐줘", previous: nil, goalOpen: true) == nil,
           "fixed rules: go words with the goal open")
    expect(Route.adjust(.work, question: "읽어만 봐") == .one && Route.adjust(.one, question: "어떻게 생각해?") == .one && Route.adjust(.work, question: "고쳐줘") == .work,
           "after a model judged: no work when told not to change; its ONE stands")
    // Without a model's verdict: views → all, an order to change → work, else one (the answer that does least harm).
    let every: [RouteChoice] = [.one, .all, .work, .meeting]
    expect(Route.regexRoute("어느 쪽이 나아?", offered: every) == .all && Route.regexRoute("어느 쪽이 나아?", offered: [.one, .work]) == .one
           && Route.regexRoute("이 버그 고쳐줘", offered: every) == .work && Route.regexRoute("테스트 돌려줘", offered: every) == .work
           && Route.regexRoute("커밋하고 push 해", offered: every) == .work && Route.regexRoute("fallback을 one으로 바꿔줘", offered: every) == .work,
           "the expressions: views and orders to change")
    expect(Route.regexRoute("이게 뭔말이야", offered: every) == .one && Route.regexRoute("자, 예시 들어서 정리해보자", offered: every) == .one
           && Route.regexRoute("고칠 수 있어?", offered: every) == .one && Route.regexRoute("수정하지 말고 고쳐야 할 곳만 알려줘", offered: every) == .one
           && Route.regexRoute("> 이거 고쳐줘\n이게 무슨 뜻이야", offered: every) == .one && Route.regexRoute("이 버그 고쳐줘", offered: [.one]) == .one,
           "the expressions: questions, plans, quotes and forbidden changes are one")
    expect(Route.regexRoute("Fix the login bug.", offered: every) == .work && Route.regexRoute("Thanks. Please update the README", offered: every) == .work
           && Route.regexRoute("Explain the last commit", offered: every) == .one && Route.regexRoute("git push 사용법 설명해줘", offered: every) == .one
           && Route.regexRoute("Should we push this?", offered: every) == .one, "English orders only as a sentence's first word")
    expect(Route.parse("MEETING") == .meeting && Route.parse("meeting.") == .meeting && Route.parse("ONE or MEETING") == nil, "MEETING is read")
    let four = Route.prompt(question: "q", history: []), two = Route.prompt(question: "q", history: [], offered: [.one, .work], short: true)
    expect(four.contains("MEETING —") && four.contains("ALL —") && !two.contains("MEETING —") && !two.contains("ALL —") && two.contains("WORK —")
           && two.contains("WORK or ONE") && four.contains("unclear whether the user wants changes now, ONE"), "the prompt lists only the ways offered")
    let claude = Account(id: "route-claude", provider: .claude, name: "C")
    var asked = 0
    func decide(_ reply: String?, judge: RouteJudge? = RouteJudge(account: claude, model: "haiku", effort: "low"), offered: [RouteChoice] = every,
                question: String = "q") -> (RouteChoice, String?) {
        let r = Route.decide(question: question, offered: offered, judge: judge, ask: { _ in asked += 1; return reply }, label: { $0.account.name })
        return (r.route, r.by)
    }
    expect(decide("WORK") == (.work, "C") && asked == 1, "the judge's word decides")
    expect(decide("maybe") == (.one, nil) && decide(nil, question: "이 버그 고쳐줘") == (.work, nil), "no clear verdict: the expressions, never everyone")
    expect(decide(nil, judge: nil, question: "어느 쪽이 나아?") == (.all, nil) && asked == 3, "no judge: nobody is asked")
    expect(decide("MEETING", offered: [.one, .work]) == (.one, "C") && decide("ALL", offered: [.one, .work], question: "이 버그 고쳐줘") == (.one, "C")
           && decide("WORK", question: "읽어만 봐") == (.one, "C"),
           "a way not offered is one, still the judge's verdict; never work when told not to change")
    for told in ["수정하지 마", "고치지 마", "건드리지 마세요", "손대지 마", "건들지 마", "코드 수정은 하지 마", "변경하지 마", "변경은 하지 마",
                 "뭘 하지는 마", "수정하지 말고 의견만"] {
        expect(Route.forbidsChanges(told) && Route.adjust(.work, question: told) == .one && decide("WORK", question: told) == (.one, "C"),
               "\(told): forbids changes, also when the judge says WORK")
    }
    expect(!Route.forbidsChanges("이 버그 고쳐줘") && !Route.forbidsChanges("마무리해줘") && !Route.forbidsChanges("> 수정하지 마\n이제 수정해줘"),
           "an order to change does not forbid; a quoted one is old text")
    expect(Route.rule(question: "ㅇㅋ", previous: nil) == .one && Route.rule(question: "ㅇㅋ 좋아!", previous: nil) == .one, "ㅇㅋ is plain agreement")
    expect(Discussion.routeNote(.one, by: "Claude · Haiku", names: ["Claude"]).contains("Haiku") && Discussion.routeNote(.all, by: nil, names: ["A", "B"]).contains("2")
           && Discussion.routeNote(.one, by: nil, names: ["A"]).contains(L("규칙", "rules")), "the label says who answers and who judged")

    // Who judges: Claude with Haiku, then ChatGPT's smallest with low effort, then Gemini's smallest while Google answers,
    // each signed in, with usage left and allowed in the chat; offline or none, a large local model that answers.
    let savedJudgeChoice = ModelHub.choice(.chatJudge)
    defer { ModelHub.set(.chatJudge, savedJudgeChoice) }
    ModelHub.set(.chatJudge, .auto(.small))
    let c1 = Account(id: "j-c1", provider: .claude, name: "C1"), c2 = Account(id: "j-c2", provider: .claude, name: "C2")
    let x = Account(id: "j-x", provider: .codex, name: "X"), g = Account(id: "j-g", provider: .gemini, name: "G")
    let work = Account(id: "j-work", provider: .claude, name: "Claude (학교)", school: true)
    let big = Account(id: "j-big", provider: .ollama, name: "Big", model: "qwen3:32b")
    let small = Account(id: "j-small", provider: .ollama, name: "Small", model: "qwen3:8b")
    func usage(_ left: Double, login: Bool = false) -> AIUsage {
        var u = AIUsage(name: "u"); u.needsLogin = login
        u.fiveHour = UsageWindow(usedPercent: 100 - left, resetsAt: nil); return u
    }
    func pick(_ accounts: [Account], usage: [String: AIUsage] = [:], online: Bool = true, allowed: @escaping (Account) -> Bool = { _ in true },
              google: Bool = true, answerer: Account? = nil) -> RouteJudge? {
        var ask = ModelAsk(allowed: allowed)
        ask.answerer = answerer
        let result = ModelHub.pick(.chatJudge, ask, accounts: accounts, usage: usage, online: online,
                                   models: {
                                       if $0.provider == .claude { return ["haiku", "sonnet"] }
                                       return $0.provider == .codex ? ["gpt-6.3-astra", "gpt-6-luna", "gpt-5.6-luna"] : ["gemini-3-pro", "gemini-3-flash", "gemini-3-flash-lite"]
                                   },
                                   googleReachable: { google })
        return RouteJudge.from(result, accounts: accounts, answerer: answerer)
    }
    let first = pick([x, g, c1])
    expect(first?.account.id == "j-c1" && first?.model == "haiku" && first?.effort == "low", "Claude Haiku first")
    expect(pick([c1, c2], usage: ["j-c1": usage(10), "j-c2": usage(70)])?.account.id == "j-c2", "of a kind, the one with the most usage left")
    let codex = pick([c1, x, g], usage: ["j-c1": usage(0)])
    expect(codex?.account.id == "j-x" && codex?.model == "gpt-6-luna" && codex?.effort == "low", "Claude out of usage: ChatGPT's smallest, low effort")
    expect(pick([c1, x, g], usage: ["j-c1": usage(50, login: true), "j-x": usage(0)])?.model == "gemini-3-flash-lite", "then Gemini's smallest")
    expect(pick([g], google: false) == nil && pick([c1, x], allowed: { $0.id != "j-c1" && $0.id != "j-x" }) == nil, "Gemini only while Google answers; the chat's lock")
    expect(CloudPick.smallModel(["gpt-6.3-astra", "gpt-6.2-sol"]) == nil && pick([x])?.effort == "low", "no small model listed: the account's own, low effort")
    expect(CloudPick.smallModel(["gemini-3-pro", "gemini-3-flash"]) == "gemini-3-flash" && CloudPick.smallModel(["gpt-6", "gpt-6-mini"]) == "gpt-6-mini",
           "whole parts of the name: \"gemini\" is not \"mini\"")
    expect(pick([c1], online: false, answerer: big)?.account.id == "j-big" && pick([c1], online: false, answerer: small) == nil
           && pick([], answerer: big)?.local == true && pick([c1], online: false, answerer: big) != nil, "offline: only a large local model that answers judges")
    expect(pick([], answerer: c1) == nil && pick([c1], online: true, answerer: big)?.account.id == "j-c1", "a cloud judge comes before the local one")
    let otherWork = Account(id: "j-other", provider: .claude, name: "Claude (회사)", school: true)
    let org = Enterprise.organizations([work])[0]
    func permits(_ lock: EnterpriseLock?) -> (Account) -> Bool { { Enterprise.permits($0, lock: lock) } }
    expect(pick([work, c1], allowed: permits(nil))?.account == work
           && pick([work, c1], usage: [c1.id: usage(80)], allowed: permits(nil))?.account == c1,
           "unlocked chats rank both work and personal accounts by usage")
    expect(pick([otherWork, c1, work], allowed: permits(org))?.account == work
           && pick([otherWork, c1], allowed: permits(org)) == nil
           && pick([otherWork, c1], allowed: permits(org), answerer: big)?.account == big,
           "an organization lock allows only its own accounts and an eligible local answerer")
    expect(pick([work, c1], allowed: permits(Enterprise.personalLock))?.account == c1,
           "a personal lock excludes work accounts")
    ModelHub.set(.chatJudge, .fixed(.cloud(accountID: work.id, model: "haiku", effort: "low")))
    expect(pick([c1, work], allowed: permits(nil))?.account == work && pick([work], allowed: permits(org))?.account == work
           && pick([c1, work], allowed: permits(Enterprise.personalLock)) == nil
           && pick([work, otherWork], allowed: permits(Enterprise.organizations([otherWork])[0])) == nil,
           "a fixed work judge respects the lock without switching accounts")
    ModelHub.set(.chatJudge, .auto(.small))
    // Local recordID mismatch never falls back to a different local answerer.
    let otherLocal = ModelInfo(ref: .local(recordID: "ollama:other-32b"), title: "Other 32B", shortTitle: "Other 32B",
                               kind: .local, company: .ollama, tier: .large, abilities: [.streams], personal: true)
    expect(RouteJudge.from(.picked(otherLocal, note: nil), accounts: [big], answerer: big) == nil,
           "a picked local model whose recordID does not match the answerer is not substituted")
    expect(RouteJudge.from(.unavailable("quota"), accounts: [c1], answerer: big) == nil
           && RouteJudge.from(.none("none"), accounts: [c1], answerer: big) == nil, "unavailable and none produce no judge")
    // RouteJudge.pick and RouteJudging.status both go through ModelHub.pick(.chatJudge, ...).
    let statusClaude = RouteJudging.status([c1], usage: [:])
    let statusGemini = RouteJudging.status([g], usage: [:])
    let statusWork = RouteJudging.status([work], usage: [:])
    let statusNone = RouteJudging.status([], usage: [:])
    expect(statusNone.contains(L("규칙으로", "rules decide")), "no cloud judge available")
    if ModelHub.online {
        expect(statusWork.contains(work.name) && statusWork.contains("Haiku"), "Settings names the unlocked work judge")
        expect(RouteJudge.pick([c1], usage: [:], allowed: { _ in true })?.model == "haiku"
               && statusClaude.contains("Haiku") && statusGemini.contains("Google"),
               "RouteJudge.pick and RouteJudging.status share ModelHub.pick(.chatJudge)")
    } else {
        expect(statusClaude.contains(L("규칙으로", "rules decide")) && statusWork.contains(L("규칙으로", "rules decide")),
               "offline status falls back to rules")
    }
    // A fixed judge that cannot answer says so instead of the no-judge line (the rules decide all the same).
    ModelHub.set(.chatJudge, .fixed(.cloud(accountID: "route-gone", model: "haiku", effort: "low")))
    let statusGone = RouteJudging.status([c1], usage: [:])
    expect(statusGone.contains(L("고른 판정 모델을 못 써요", "The picked judge cannot answer")) && statusGone.contains(L("규칙으로", "rules decide")),
           "RouteJudging.status names an unavailable fixed judge")
    ModelHub.set(.chatJudge, .auto(.small))

    // A judged message sent again another way is kept, on this Mac only, the newest 1,000.
    let corrections = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("route-corrections-\(UUID().uuidString).jsonl")
    Route.recordCorrection(text: "이게 뭔말이야", judged: .one, note: "Opinion · judged by C", fixed: .work, project: true, members: 0, file: corrections)
    let saved = (try? String(contentsOf: corrections, encoding: .utf8)) ?? ""
    expect(saved.contains("\"judged\":\"one\"") && saved.contains("\"fixed\":\"work\"") && saved.contains("이게 뭔말이야") && saved.hasSuffix("\n"), "a correction is one line")
    for k in 0..<(Route.correctionsKept + 5) { Route.recordCorrection(text: "m\(k)", judged: .one, note: "n", fixed: .all, project: true, members: 2, file: corrections) }
    let lines = ((try? String(contentsOf: corrections, encoding: .utf8)) ?? "").split(separator: "\n")
    expect(lines.count == Route.correctionsKept && lines.last?.contains("m\(Route.correctionsKept + 4)") == true, "the newest 1,000 kept")
    try? FileManager.default.removeItem(at: corrections)
    let chatFolder = "/chat/files"
    let binding = WorkspaceBinding(roots: [WorkspaceRoot(path: chatFolder, directory: true, writable: true), WorkspaceRoot(path: "/repo", directory: true, writable: true)],
                                   level: .execute, project: nil, face: true)
    let view = Route.opinionView(binding, chatFolder: chatFolder)
    expect(view.roots[0].writable == true && view.roots[1].writable != true && view.level == .view && view.project == nil && view.face == true, "opinion view: only the chat folder is writable")
    var turn = ChatTurn(question: "q"); turn.route = .opinion; turn.routeNote = "Opinion"
    let again = try? JSONDecoder().decode(ChatTurn.self, from: JSONEncoder().encode(turn))
    var plain = ChatTurn(question: "q"); plain.route = nil
    let older = try? JSONDecoder().decode(ChatTurn.self, from: JSONEncoder().encode(plain))
    var single = ChatTurn(question: "q"); single.route = .opinion; single.routeOne = true
    let savedOne = try? JSONDecoder().decode(ChatTurn.self, from: JSONEncoder().encode(single))
    expect(again?.route == .opinion && again?.routeNote == "Opinion" && again?.routeChoice == .all && older != nil && older?.route == nil && older?.routeChoice == nil
           && savedOne?.routeChoice == .one && savedOne?.route == .opinion, "the route is saved with the turn (one as opinion plus routeOne); turns without one still load")
    var carded = ChatTurn(question: "q"); carded.busyChoice = BusyChoice(holder: "TODO \"x\"", title: "q", detail: "d"); carded.busyChoice?.state = .later
    let savedCard = try? JSONDecoder().decode(ChatTurn.self, from: JSONEncoder().encode(carded))
    expect(savedCard?.busyChoice == carded.busyChoice && older?.busyChoice == nil, "the busy card is saved with the turn; older turns have none")
    print("PASS: route (rules, then the cheapest connected model, else the expressions; one, all, work or meeting; opinion view read only)")
}

// The review sees a user's uncommitted change that the answer put back to HEAD.
private func checkReviewDiff() {
    // Raw and numstat paths are authoritative even when Git quotes the patch headers.
    let path = "폴더/눈\t🙂\n.txt"
    let records = [
        ":000000 100644 0000000 1111111 A", path,
        ":100644 000000 1111111 0000000 D", "gone",
        ":100644 100644 1111111 1111111 R100", "old name", "new name",
        ":100644 100644 1111111 2222222 M", "image",
        ":100644 100644 1111111 2222222 M", "edit",
        "2\t0\t" + path, "0\t1\tgone", "0\t0\t", "old name", "new name", "-\t-\timage", "2\t2\tedit", "", ""
    ]
    let patch = """
    diff --git a/quoted b/quoted
    new file mode 100644
    --- /dev/null
    +++ b/quoted
    @@ -0,0 +1,2 @@
    +first\r
    +last
    \\ No newline at end of file
    diff --git a/gone b/gone
    deleted file mode 100644
    --- a/gone
    +++ /dev/null
    @@ -1 +0,0 @@
    -removed
    diff --git a/old name b/new name
    similarity index 100%
    rename from old name
    rename to new name
    diff --git a/image b/image
    Binary files a/image and b/image differ
    diff --git a/edit b/edit
    --- a/edit
    +++ b/edit
    @@ -3,2 +3,2 @@ example
     context\r
    -before\r
    +after\r
    @@ -15 +15 @@
    -old
    \\ No newline at end of file
    +new
    \\ No newline at end of file

    """
    let parser = ReviewDiffParser()
    for byte in (records.joined(separator: "\0") + patch).utf8 { parser.consume(Data([byte])) }
    let review = try! parser.finish()
    let files = review.files
    expect(files.map(\.status) == [.added, .deleted, .renamed, .modified, .modified], "raw status order")
    let added = files[0].hunks[0], deleted = files[1].hunks[0]
    expect(files[0].path == path && files[0].added == 2 && added.oldStart == 0 && added.oldCount == 0 && added.newCount == 2,
           "NUL-delimited Unicode, tab and newline in a path, zero-length old span")
    expect(added.lines.map(\.text) == ["first", "last"] && added.lines[1].newLine == 2 && added.lines[1].oldLine == nil,
           "CRLF, no newline at EOF and addition numbers")
    expect(deleted.lines[0].kind == .del && deleted.lines[0].oldLine == 1 && deleted.lines[0].newLine == nil && files[1].removed == 1,
           "deletion with implicit count one")
    expect(files[2].oldPath == "old name" && files[2].path == "new name" && files[2].hunks.isEmpty, "rename without text")
    expect(files[3].binary && files[3].hunks.isEmpty, "binary has no text hunks")
    let edit = files[4].hunks
    expect(edit[0].header == "@@ -3,2 +3,2 @@ example" && edit[0].lines.map(\.kind) == [.context, .del, .add]
           && edit[0].lines.map(\.oldLine) == [3, 4, nil] && edit[0].lines.map(\.newLine) == [3, nil, 4]
           && edit[1].lines.map(\.text) == ["old", "new"] && edit[1].lines.last?.newLine == 15, "hunks reset counters, EOF markers never increment")
    expect(review.patch(limit: 5000) == patch, "AI patch keeps the original text and EOF markers")

    let root = URL(fileURLWithPath: AccountStore.home).appendingPathComponent(UUID().uuidString)
    try! FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    @discardableResult func git(_ args: [String]) -> String { try! ProjectProcess.git(args, root: root.path) }
    func write(_ path: String, _ text: String) { try! text.write(to: root.appendingPathComponent(path), atomically: true, encoding: .utf8) }
    func load(_ source: DiffSource, _ paths: [String] = []) -> ReviewDiff { try! ReviewDiff.load(source, root: root.path, paths: paths) }
    git(["init", "-b", "main"])
    git(["config", "user.name", "Fixture"])
    git(["config", "user.email", "fixture@example.invalid"])
    write("file", "base\n")
    git(["add", "file"])
    git(["commit", "-m", "First"])
    let base = git(["rev-parse", "HEAD"]), legacy = "refs/ai-illuminati/" + UUID().uuidString
    let run = "refs/ai-illuminati/" + UUID().uuidString
    git(["update-ref", legacy, base])
    git(["update-ref", run + "/start", base])
    write("file", "committed\n")
    git(["commit", "-am", "Second"])
    git(["update-ref", run + "/end", "HEAD"])
    write("file", "staged\n")
    git(["add", "file"])
    write("file", "unstaged\n")
    let start = ProjectSnapshot.take(root: root.path)
    let index = root.appendingPathComponent(".git/index")
    let saved = try! Data(contentsOf: index)
    write("새 파일", "untracked text\n")
    let peer = start.changes(root: root.path) ?? ""
    expect(peer.contains("+untracked text") && !peer.contains("+unstaged"), "peer sees only files touched during the answer")
    let live = load(.turn(start: legacy))
    let context = try! live.files.first { $0.path == "file" }!.context(root: root.path, oldStart: 1, newStart: 7, count: 2)
    expect(context.map(\.text) == ["base"] && context.first?.oldLine == 1 && context.first?.newLine == 7,
           "folds read the original blob and preserve both line numbers despite later edits")
    expect(live.files.count == 2 && live.patch(limit: 5000).contains("+unstaged") && live.files.contains { $0.path == "새 파일" },
           "legacy turn includes working and untracked content")
    for source in [DiffSource.turn(start: run + "/start", end: run + "/end"), .twoTurns(legacy, run + "/end"),
                   .range(base, "HEAD"), .commit("HEAD"), .subRoom(base: base, branch: "main")] {
        let fixed = load(source)
        expect(fixed.files.count == 1 && fixed.files[0].hunks[0].lines.map(\.text) == ["base", "committed"], "fixed endpoints exclude local edits")
    }
    expect(load(.commit(base)).files.first?.status == .added, "root commit compares to the empty tree")
    expect(load(.orderRun(base: base), ["새 파일"]).files.map(\.path) == ["새 파일"], "order paths filter untracked files too")
    expect((try? ReviewDiff.load(.turn(start: "refs/ai-illuminati/missing"), root: root.path)) == nil, "a missing ref is an error")
    write("big", "keep\n" + String(repeating: "x", count: 1_048_577) + "\n")
    write("z", "after cap\n")
    let bounded = load(.workingTree)
    let big = bounded.files.first { $0.path == "big" }
    expect(big?.truncated == true && big?.added == 2 && big?.hunks.first?.lines.map(\.text) == ["keep"]
           && bounded.files.first { $0.path == "z" }?.hunks.first?.lines.first?.text == "after cap", "per-file cap drops partial lines and resumes at next file")
    expect((try! Data(contentsOf: index)) == saved && git(["show", ":file"]) == "staged" && git(["stash", "list"]).isEmpty,
           "review leaves the actual index byte-for-byte identical and the stash empty")
    let room = UUID(), directory = WorkspaceBackup.base.appendingPathComponent(room.uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let backup = directory.appendingPathComponent(UUID().uuidString)
    try! FileManager.default.createDirectory(at: backup, withIntermediateDirectories: true)
    let metadata = ["gitStates": [root.path + ": " + base, "/unlinked: " + base]]
    try! JSONEncoder().encode(metadata).write(to: backup.appendingPathComponent("complete.json"))
    let turn = ChatTurn(question: "First turn", backupPath: backup.path)
    var chat = Conversation(id: room, turns: [turn], workspace: WorkspaceBinding(roots: [WorkspaceRoot(path: root.path, directory: true)]))
    let points = TurnDiff.Input(chat).read()
    expect(points.count == 1 && points.first?.start == base && points.first?.id == turn.id, "turn menu reads the linked project's saved object")
    chat.id = UUID()
    expect(TurnDiff.Input(chat).read().isEmpty, "another chat's backup cannot supply a turn diff")
    // A backup with start/end checkpoints (R10): the turn menu compares those refs, not the recorded object.
    chat.id = room
    let runID = UUID(), checkpointed = directory.appendingPathComponent(runID.uuidString), refs = "refs/ai-illuminati/" + runID.uuidString
    try! FileManager.default.createDirectory(at: checkpointed, withIntermediateDirectories: true)
    try! Data(#"{"directory":"\#(checkpointed.path)","roots":[{"path":"\#(root.path)","directory":true}],"before":{},"changes":[],"gitStates":["\#(root.path): \#(base)"],"restored":false}"#.utf8)
        .write(to: checkpointed.appendingPathComponent("complete.json"))
    git(["update-ref", refs + "/start", base]); git(["update-ref", refs + "/end", "HEAD"])
    chat.turns.append(ChatTurn(question: "Second turn", backupPath: checkpointed.path))
    let both = TurnDiff.Input(chat).read()
    let second = both.first { $0.id == chat.turns[1].id }, first = both.first { $0.id == turn.id }
    expect(second?.start == refs + "/start" && second?.end == refs + "/end" && first?.start == base && first?.end == nil,
           "turn diffs use the checkpoint start/end refs and fall back to the recorded object: \(both)")
    expect(TurnDiffMenu.compare(second!, second!) == .twoTurns(refs + "/end", refs + "/end") && TurnDiffMenu.compare(first!, second!) == .twoTurns(base, refs + "/start"),
           "two turns compare their end states, older ones their starts")
    expect(load(.turn(start: second!.start, end: second!.end)).files.first?.hunks.first?.lines.map(\.text) == ["base", "committed"], "a checkpointed turn shows what it changed")
    print("PASS: review diff fixtures and private Git index")
}

func testProjectSnapshot() {
    checkReviewDiff()
    let root = URL(fileURLWithPath: AccountStore.home).appendingPathComponent("snapshot-project")
    try! FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    func git(_ args: [String]) { _ = try! ProjectProcess.git(args, root: root.path) }
    git(["init", "-b", "main"]); git(["config", "user.name", "Fixture"]); git(["config", "user.email", "fixture@example.invalid"])
    let file = root.appendingPathComponent("notes.txt")
    try! "Baseline".write(to: file, atomically: true, encoding: .utf8)
    git(["add", "notes.txt"]); git(["commit", "-m", "Initial"])
    try! "User edit".write(to: file, atomically: true, encoding: .utf8)
    let start = ProjectSnapshot.take(root: root.path)
    expect(start.changes(root: root.path) == nil, "nothing to review when the answer changed nothing")
    git(["checkout", "--", "notes.txt"])
    let review = start.changes(root: root.path) ?? ""
    expect(review.contains("discarded") && review.contains("notes.txt"), "a user change put back to HEAD is in the review")
    let gone = root.appendingPathComponent("gone.txt")
    try! "Old".write(to: gone, atomically: true, encoding: .utf8)
    git(["add", "gone.txt"]); git(["commit", "-m", "Add gone"])
    try! "User edit".write(to: file, atomically: true, encoding: .utf8)
    try! FileManager.default.removeItem(at: gone)
    let before = ProjectSnapshot.take(root: root.path)
    git(["add", "-A"]); git(["commit", "-m", "Commit the user's edit and deletion"])
    let kept = before.changes(root: root.path) ?? ""
    expect(kept.contains("Commits made") && !kept.contains("discarded"), "a user change committed by the answer is not called discarded")
    try! "*.txt text\n".write(to: root.appendingPathComponent(".gitattributes"), atomically: true, encoding: .utf8)
    git(["add", ".gitattributes"]); git(["commit", "-m", "Normalize line endings"])
    try! "User\r\nedit\r\n".write(to: file, atomically: true, encoding: .utf8)
    let crlf = ProjectSnapshot.take(root: root.path)
    git(["add", "notes.txt"]); git(["commit", "-m", "Commit the CRLF edit"])
    let normalized = crlf.changes(root: root.path) ?? ""
    expect(normalized.contains("Commits made") && !normalized.contains("discarded"), "a CRLF edit committed as LF is not called discarded")
    print("PASS: project snapshot (discarded user changes; committed ones are not)")
}

// Step times (A) and project_run's "[n/m] name" stages with their record (C).
func testWorkTiming() {
    let t0 = Date(timeIntervalSince1970: 1000), t1 = t0.addingTimeInterval(60), t2 = t0.addingTimeInterval(130)
    var steps = WorkStep.timed([WorkStep(text: "Fix", status: .doing), WorkStep(text: "Test", status: .todo)], after: [], now: t0)
    expect(steps[0].started == t0 && steps[0].ended == nil && steps[1].started == nil, "a step starts when it becomes doing")
    steps = WorkStep.timed([WorkStep(text: "Fix", status: .done), WorkStep(text: "Docs", status: .todo), WorkStep(text: "Test", status: .doing)], after: steps, now: t1)
    expect(steps[0].started == t0 && steps[0].ended == t1 && steps[1].started == nil && steps[2].started == t1, "times follow the same text, not the position")
    steps[2].sub = "test [1/2] a"
    steps = WorkStep.timed([WorkStep(text: "Fix", status: .done), WorkStep(text: "Test", status: .blocked)], after: steps, now: t2)
    expect(steps[0].ended == t1 && steps[1].ended == t2 && steps[1].sub == nil, "a finished step keeps its end and loses its stage line")
    steps = WorkStep.timed([WorkStep(text: "Fix", status: .done), WorkStep(text: "Test", status: .doing)], after: steps, now: t2.addingTimeInterval(5))
    expect(steps[1].started == t1 && steps[1].ended == nil, "blocked then doing again counts on")
    let old = try? JSONDecoder().decode(WorkStep.self, from: Data(#"{"text":"x","status":"done"}"#.utf8))
    expect(old == WorkStep(text: "x", status: .done) && old?.started == nil, "steps saved before times decode without times")
    expect(RunProgress.stage("[7/9] Compile app tests")! == (7, 9, "Compile app tests") && RunProgress.stage("[0/3] x") == nil && RunProgress.stage("[4/3] x") == nil
           && RunProgress.stage("[1/3]") == nil && RunProgress.stage("[a/b] x") == nil && RunProgress.stage("1/3 x") == nil && RunProgress.stage("[1/0] x") == nil,
           "only well-formed [n/m] name lines are stages")
    expect(RunProgress.outcome(timedOut: true, stopped: true) == "timeout" && RunProgress.outcome(timedOut: false, stopped: true) == "stopped"
           && RunProgress.outcome(timedOut: false, stopped: false) == "error", "a time limit, a stop and a command that could not run are told apart")

    let base = URL(fileURLWithPath: AccountStore.home).appendingPathComponent("timing-fixture-" + UUID().uuidString)
    let root = base.appendingPathComponent("repo"), origin = base.appendingPathComponent("origin.git")
    try! FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
    func git(_ args: [String], at folder: URL? = nil) -> String { try! ProjectProcess.git(args, root: (folder ?? base).path) }
    _ = git(["init", "--bare", origin.path]); _ = git(["init", "-b", "main", root.path])
    _ = git(["config", "user.name", "Fixture"], at: root); _ = git(["config", "user.email", "fixture@example.invalid"], at: root)
    _ = git(["remote", "add", "origin", origin.path], at: root)
    // Stage lines arrive split across writes and on both pipes; the last line has no newline.
    let script = "import sys,time\nw=sys.stdout.write\nw('[1/2] Com'); sys.stdout.flush(); time.sleep(0.2); w('pile\\nnoise 3/4 x\\n'); sys.stdout.flush(); time.sleep(0.3)\nsys.stderr.write('[2/2] Run\\r\\n'); sys.stderr.flush(); time.sleep(0.3); w('[9/2] bad')"
    let config: [String: Any] = ["version": 1, "commands": ["test": ["executable": "/usr/bin/python3", "args": ["-c", script]], "fail": ["executable": "/bin/sh", "args": ["-c", "echo '[1/1] Only'; exit 3"]]]]
    try! JSONSerialization.data(withJSONObject: config).write(to: root.appendingPathComponent(".ai-illuminati.json"))
    _ = git(["add", "."], at: root); _ = git(["commit", "-m", "Initial"], at: root); _ = git(["push", "-u", "origin", "main"], at: root)
    let selected = try! ProjectProcess.inspect(root.path)
    let binding = WorkspaceBinding(roots: [WorkspaceRoot(path: root.path, directory: true, writable: true)], project: selected)
    let run = ProjectRun(room: UUID(), binding: selected, token: DebateCancellation(), fullAuto: true)
    ProjectWork.register(run); run.nextAttempt()
    defer { ProjectWork.finish(run) }
    let context = ToolContext(room: run.room, roots: binding.roots, projectRun: run.id, projectGeneration: run.generation)
    let lock = NSLock(); var shown: [String?] = [], notes: [String] = []
    run.onPlan = { all, _ in lock.lock(); if shown.last != .some(all[1].sub) { shown.append(all[1].sub) }; lock.unlock() }
    run.onNote = { log in lock.lock(); notes = log; lock.unlock() }
    run.setPlan([WorkStep(text: "Edit", status: .done), WorkStep(text: "Test", status: .doing)], note: nil, generation: run.generation, tool: true)
    let reply = GitLink.shared.call("project_run", ["name": "test"], context: context)
    lock.lock(); let seen = shown; lock.unlock()
    expect(reply["isError"] as? Bool == false && seen == [nil, "test [1/2] Compile", "test [2/2] Run", nil], "stages show under the doing step, then clear: \(seen)")
    var all = (try? JSONSerialization.jsonObject(with: Data(contentsOf: RunTimings.file(root.path)))) as? [String: Any]
    let entry = (all?["test"] as? [[String: Any]])?.last, stages = entry?["stages"] as? [[String: Any]]
    expect(entry?["outcome"] as? String == "ok" && entry?["exit"] as? Int == 0 && stages?.map { $0["name"] as? String } == ["Compile", "Run"]
           && ((stages?[0]["seconds"] as? Double) ?? 0) >= 0.2 && ((entry?["seconds"] as? Double) ?? 0) >= 0.7, "the run and its stages are recorded: \(String(describing: entry))")
    // No doing step: the stage goes to the work log instead.
    run.setPlan([WorkStep(text: "Edit", status: .done), WorkStep(text: "Test", status: .done)], note: nil, generation: run.generation, tool: true)
    _ = GitLink.shared.call("project_run", ["name": "fail"], context: context)
    lock.lock(); let logged = notes; lock.unlock()
    all = (try? JSONSerialization.jsonObject(with: Data(contentsOf: RunTimings.file(root.path)))) as? [String: Any]
    expect(logged.contains("fail [1/1] Only") && (all?["fail"] as? [[String: Any]])?.last?["outcome"] as? String == "failed"
           && (all?["fail"] as? [[String: Any]])?.last?["exit"] as? Int == 3 && (all?["test"] as? [[String: Any]])?.count == 1, "without a doing step the stage is noted; a failure is recorded as failed")
    print("PASS: work timing (step times by text, [n/m] stages under the doing step, split lines, recorded runs and failures)")
}

// A copy's test streamed (SubWork.test events) and its estimate from past runs (RunTimings.estimate): the lines a project's test
// script prints become stage/current/line events, cleaned and cut; the estimate takes only "ok" runs with the same stage count.
func testCopyTestEvents() {
    let big = String(repeating: "x", count: 500)
    expect(CopyTestEvent.parse("[3/12] Compile app tests") == .stage(n: 3, total: 12, name: "Compile app tests"), "[n/m] name is a stage")
    expect(CopyTestEvent.parse("\u{1B}[1m[2/4] \u{1B}[32mRun\u{1B}[0m") == .stage(n: 2, total: 4, name: "Run"), "ANSI codes are removed before parsing")
    expect(CopyTestEvent.parse("▶ testOpenRoomRound") == .current("testOpenRoomRound"), "▶ line is the current test")
    expect(CopyTestEvent.parse("    still running after 240.3 s: shard 1 ▶ testA, shard 2 ▶ testB") == .current("shard 1 ▶ testA, shard 2 ▶ testB"),
           "the heartbeat names the tests running")
    expect(CopyTestEvent.parse("still running after 60 s:") == .line("still running after 60 s:"), "a heartbeat without tests is a plain line")
    expect(CopyTestEvent.parse("\u{1B}[31mFAIL\u{1B}[0m: x") == .line("FAIL: x"), "other lines stay, without ANSI")
    if case .line(let text)? = CopyTestEvent.parse(big) { expect(text.count == 300, "a line is cut at 300 characters") } else { expect(false, "a long line is a line") }
    expect(CopyTestEvent.parse("") == nil && CopyTestEvent.parse("  \u{1B}[0m \n") == nil, "an empty line gives no event")
    expect(CopyTestEvent.parse("[0/3] x") == .line("[0/3] x") && CopyTestEvent.parse("[a/b] x") == .line("[a/b] x") && CopyTestEvent.parse("[1/3]") == .line("[1/3]")
           && CopyTestEvent.parse("▶ ") == .line("▶") && CopyTestEvent.parse("\u{1B}[") == .line("\u{1B}["), "unreadable lines stay plain lines, never a failure")

    // The estimate, in a made-up root (its file is in the test home).
    let root = "/nonexistent/estimate-" + UUID().uuidString
    func run(_ outcome: String, _ seconds: [Double], name: String = "s") -> [String: Any] {
        ["at": "2027-01-01T00:00:00Z", "seconds": seconds.reduce(0, +), "outcome": outcome, "stages": seconds.enumerated().map { ["name": name + String($0.offset + 1), "seconds": $0.element] }]
    }
    expect(RunTimings.estimate(root: root, command: "test") == nil, "no record: no estimate")
    RunTimings.record(root: root, command: "test", run("failed", [1, 1, 1]))
    RunTimings.record(root: root, command: "test", run("timeout", [1, 1, 1]))
    expect(RunTimings.estimate(root: root, command: "test") == nil, "only runs that did not end ok: no estimate")
    RunTimings.record(root: root, command: "test", run("ok", [10, 100]))            // another stage count
    RunTimings.record(root: root, command: "test", run("ok", [10, 20, 30]))
    RunTimings.record(root: root, command: "test", run("ok", [30, 40, 50]))
    RunTimings.record(root: root, command: "test", run("ok", [20, 30, 40]))
    let e = RunTimings.estimate(root: root, command: "test")
    expect(e?.samples == 3 && e?.stages.map(\.seconds) == [20, 30, 40] && e?.p50 == 90 && e?.p90 == 120 && e?.stages.map(\.name) == ["s1", "s2", "s3"], "medians per stage and total p50/p90 of the matching ok runs: \(String(describing: e))")
    expect(RunTimings.estimate(root: root, command: "test", stages: 2)?.samples == 1 && RunTimings.estimate(root: root, command: "test", stages: 5) == nil, "an explicit stage count picks those runs, none: nil")
    expect(RunTimings.estimate(root: root, command: "build") == nil && RunTimings.estimate(root: root + "/other", command: "test") == nil, "another command or root has no estimate")
    for _ in 0..<20 { RunTimings.record(root: root, command: "test", run("failed", [1, 1, 1])) }
    expect(RunTimings.estimate(root: root, command: "test") == nil, "only the newest 20 runs count")
    print("PASS: copy test events and estimate (stage, current, ANSI, 300 characters, fail-soft, ok runs of the same stage count)")
}

// create_project and + → New project: a fake gh (no network) whose "GitHub" is bare repositories in the fixture.
func testProjectCreate() {
    let base = URL(fileURLWithPath: AccountStore.home).appendingPathComponent("project-create-" + UUID().uuidString)
    let fm = FileManager.default, projects = base.appendingPathComponent("Projects"), remotes = base.appendingPathComponent("remotes")
    try! fm.createDirectory(at: projects, withIntermediateDirectories: true); try! fm.createDirectory(at: remotes, withIntermediateDirectories: true)
    try! fm.createDirectory(at: base.appendingPathComponent("Library"), withIntermediateDirectories: true)
    let fake = base.appendingPathComponent("gh")
    try! """
    #!/bin/bash
    F='\(base.path)'
    case "$1 $2" in
      "api user") [ -e "$F/logged-out" ] && { echo "You are not logged into any GitHub hosts. Run gh auth login" >&2; exit 4; }; echo tester;;
      "repo view") [ -e "$F/offline" ] && { echo "error connecting to api.github.com" >&2; exit 1; }
                   n="${3#*/}"; [ -d "$F/remotes/$n.git" ] && { echo '{"name":"'$n'"}'; exit 0; }
                   echo "GraphQL: Could not resolve to a Repository with the name '$3'. (repository)" >&2; exit 1;;
      "repo create") n="${3#*/}"; o="${3%%/*}"
                     /usr/bin/git init -q --bare "$F/remotes/$n.git" && echo "$4" > "$F/remotes/$n.visibility"
                     [ -e "$F/no-remote" ] && { echo "stopped" >&2; exit 1; }
                     /usr/bin/git remote add origin "https://github.com/$o/$n.git"
                     [ -e "$F/push-fails" ] && { echo "push failed: network" >&2; exit 1; }
                     /usr/bin/git push -q -u origin main;;
      *) echo "unexpected gh $*" >&2; exit 2;;
    esac
    """.write(to: fake, atomically: true, encoding: .utf8)
    try! fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fake.path)
    let savedCandidates = ProjectCreator.ghCandidates, savedHome = ProjectCreator.home, savedChats = ChatLink.shared.conversations
    let savedAdd = ProjectMakerLink.shared.addChat, savedTarget = ProjectCreator.pushTarget
    // "GitHub" is the fixture's bare repositories: every git here rewrites github.com/tester/ to them.
    let env = ["GIT_AUTHOR_NAME": "Fixture", "GIT_AUTHOR_EMAIL": "fixture@example.invalid", "GIT_COMMITTER_NAME": "Fixture", "GIT_COMMITTER_EMAIL": "fixture@example.invalid",
               "GIT_CONFIG_COUNT": "1", "GIT_CONFIG_KEY_0": "url.\(remotes.path)/.insteadOf", "GIT_CONFIG_VALUE_0": "https://github.com/tester/"]
    for (key, value) in env { setenv(key, value, 1) }
    ProjectCreator.pushTarget = { target, plan in target.hasPrefix(remotes.path + "/" + plan.repo) }
    defer {
        ProjectCreator.ghCandidates = savedCandidates; ProjectCreator.home = savedHome; ChatLink.shared.conversations = savedChats
        ProjectMakerLink.shared.addChat = savedAdd; ProjectCreator.pushTarget = savedTarget
        for key in env.keys { unsetenv(key) }
        try? fm.removeItem(at: base)
    }
    ProjectCreator.home = base.path
    func fails(_ work: () throws -> Any, _ text: String, _ message: String) {
        do { _ = try work(); expect(false, message) } catch { expect(error.localizedDescription.contains(text), message + ": " + error.localizedDescription) }
    }
    func remoteMain(_ name: String) -> String? { try? ProjectProcess.git(["rev-parse", "refs/heads/main"], root: remotes.appendingPathComponent(name + ".git").path) }

    // Names, places and remotes.
    expect((try? ProjectCreator.name(" my app ")) == "my-app", "spaces become -")
    for bad in ["", "새프로젝트", ".hidden", "-x", "a/b", String(repeating: "a", count: 101)] { expect((try? ProjectCreator.name(bad)) == nil, "bad name refused: \(bad)") }
    fails({ try ProjectCreator.location("/") }, "home", "outside home refused")
    fails({ try ProjectCreator.location(base.appendingPathComponent("Library").path) }, "Library", "Library refused")
    fails({ try ProjectCreator.location(base.appendingPathComponent("missing").path) }, "missing", "missing location refused")
    expect((try? ProjectCreator.location(nil)) == base.resolvingSymlinksInPath().path + "/Documents/Projects", "the default place may be missing (made with the project)")
    try! fm.createSymbolicLink(at: base.appendingPathComponent("escape"), withDestinationURL: URL(fileURLWithPath: "/tmp"))
    fails({ try ProjectCreator.location(base.appendingPathComponent("escape").path) }, "home", "a symlink out of home refused")
    let plan = ProjectCreator.Plan(folder: "/x/app", owner: "Tester", repo: "App", isPrivate: true)
    for remote in ["https://github.com/tester/app.git", "git@github.com:Tester/App.git", "ssh://git@github.com/tester/app", "https://github.com/tester/app/"] {
        expect(ProjectCreator.sameRepo(remote, plan), "same repository: \(remote)")
    }
    for remote in ["https://github.com/evil/app.git", "https://github.com/tester/app2.git", "https://gitlab.com/tester/app.git", "/tmp/app.git"] {
        expect(!ProjectCreator.sameRepo(remote, plan), "another repository: \(remote)")
    }

    // gh missing, logged out, offline: stop before any card, with what to do.
    ProjectCreator.ghCandidates = [base.appendingPathComponent("none").path]
    fails({ try ProjectCreator.prepare(name: "a", location: projects.path, isPrivate: true, token: nil) }, "brew install gh", "no gh: install hint")
    ProjectCreator.ghCandidates = [fake.path]
    fm.createFile(atPath: base.appendingPathComponent("logged-out").path, contents: Data())
    fails({ try ProjectCreator.prepare(name: "a", location: projects.path, isPrivate: true, token: nil) }, "gh auth login", "logged out: login hint")
    try! fm.removeItem(at: base.appendingPathComponent("logged-out"))
    fm.createFile(atPath: base.appendingPathComponent("offline").path, contents: Data())
    fails({ try ProjectCreator.prepare(name: "a", location: projects.path, isPrivate: true, token: nil) }, "api.github.com", "offline is not \"no such repository\"")
    try! fm.removeItem(at: base.appendingPathComponent("offline"))
    let ready = try! ProjectCreator.prepare(name: "fresh", location: projects.path, isPrivate: true, token: nil)
    expect(ready.plan == ProjectCreator.Plan(folder: projects.resolvingSymlinksInPath().path + "/fresh", owner: "tester", repo: "fresh", isPrivate: true) && !ready.resume, "plan: folder, gh account, private")
    expect(ProjectCreator.summary(ready.plan, resume: false).contains("tester/fresh (private)"), "the card shows account, name and visibility")

    // The tool: only for a known AI in an open chat; nothing made before the card is allowed.
    let room = Conversation(), account = Account(id: "maker", provider: .claude, name: "Maker", dir: nil)
    var locked = Conversation(); locked.enterpriseLock = EnterpriseLock(organization: "org", name: "Org", lockedAt: Date())
    ChatLink.shared.conversations = { [room, locked] }
    var added: [(ProjectBinding, String)] = []
    ProjectMakerLink.shared.addChat = { project, title in added.append((project, title)); return title }
    let link = ProjectMakerLink.shared
    let context = ToolContext(room: room.id, roots: [], asker: account)
    expect(link.tools().isEmpty && link.tools(context: ToolContext(room: room.id, roots: [])).isEmpty, "no tool without a known AI")
    expect(link.tools(context: ToolContext(room: locked.id, roots: [], asker: account)).isEmpty, "no tool in an Enterprise chat")
    expect(link.tools(context: context).first?["name"] as? String == "create_project", "offered in an open chat")
    func create(_ args: [String: Any], allow: Bool?) -> [String: Any] {
        let done = DispatchSemaphore(value: 0); var output: [String: Any] = [:]; var acted = false
        DispatchQueue.global().async { output = link.call("create_project", args, context: context); done.signal() }
        let limit = Date().addingTimeInterval(30)
        while done.wait(timeout: .now()) != .success && Date() < limit {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            if !acted, let allow, let card = ProjectCenter.shared.requests.first(where: { $0.room == room.id }) {
                acted = true; expect(card.detail.contains("tester/"), "card names the repository"); ProjectCenter.shared.decide(card.id, allow: allow)
            }
        }
        expect(allow == nil || acted, "a card was shown: \(output)")
        return output
    }
    var reply = create(["name": "denied", "location": projects.path], allow: false)
    expect(reply["isError"] as? Bool == true && !fm.fileExists(atPath: projects.appendingPathComponent("denied").path) && remoteMain("denied") == nil && added.isEmpty,
           "denied: no folder, no repository, no chat")
    reply = create(["name": "My App", "location": projects.path, "private": false], allow: true)
    let made = projects.appendingPathComponent("My-App").path
    expect(reply["isError"] as? Bool == false, "created: \(reply)")
    expect(remoteMain("My-App") == (try? ProjectProcess.git(["rev-parse", "HEAD"], root: made)) && remoteMain("My-App") != nil, "main is pushed")
    expect((try? String(contentsOfFile: remotes.appendingPathComponent("My-App.visibility").path, encoding: .utf8))?.contains("--public") == true, "visibility as asked")
    expect((try? String(contentsOfFile: made + "/README.md", encoding: .utf8)) == "# My-App\n", "README first commit")
    expect(added.count == 1 && added[0].0.root == URL(fileURLWithPath: made).resolvingSymlinksInPath().path && added[0].1 == "My-App", "a chat linked to the new project")
    expect((try? ProjectProcess.git(["status", "--porcelain"], root: made)) == "", "the marker stays out of the commit")
    // Asked again: the folder and the repository exist now, so it stops before a card.
    reply = create(["name": "My App", "location": projects.path, "private": false], allow: nil)
    expect(reply["isError"] as? Bool == true && added.count == 1, "an existing project is not made again")
    _ = try? ProjectProcess.git(["init", "-q", "--bare", remotes.appendingPathComponent("taken.git").path], root: base.path)
    fails({ try ProjectCreator.prepare(name: "taken", location: projects.path, isPrivate: true, token: nil) }, "already exists on GitHub", "an existing GitHub repository refused")

    // The repository was made but the push failed: asking again only pushes.
    fm.createFile(atPath: base.appendingPathComponent("push-fails").path, contents: Data())
    let retry = try! ProjectCreator.prepare(name: "retry", location: projects.path, isPrivate: true, token: nil).plan
    fails({ try ProjectCreator.create(retry, token: nil) }, "Ask again", "push failure reported")
    expect(remoteMain("retry") == nil, "nothing pushed yet")
    try! fm.removeItem(at: base.appendingPathComponent("push-fails"))
    let retryRoot = projects.resolvingSymlinksInPath().path + "/retry"
    // A pushurl to another repository: stop, even with origin itself right.
    _ = try! ProjectProcess.git(["config", "remote.origin.pushurl", "https://github.com/evil/retry.git"], root: retryRoot)
    fails({ try ProjectCreator.create(retry, token: nil) }, "pushurl", "the real push target is checked")
    _ = try! ProjectProcess.git(["config", "--unset", "remote.origin.pushurl"], root: retryRoot)
    // origin changed to another repository meanwhile: stop instead of pushing there.
    _ = try! ProjectProcess.git(["remote", "set-url", "origin", "https://github.com/evil/retry.git"], root: retryRoot)
    fails({ try ProjectCreator.create(retry, token: nil) }, "evil", "a foreign origin is never pushed to")
    _ = try! ProjectProcess.git(["remote", "set-url", "origin", "https://github.com/tester/retry.git"], root: retryRoot)
    let again = try! ProjectCreator.prepare(name: "retry", location: projects.path, isPrivate: true, token: nil)
    expect(again.resume && again.plan == retry, "the same plan continues")
    fails({ try ProjectCreator.prepare(name: "retry", location: projects.path, isPrivate: false, token: nil) }, "already exists", "another visibility is not the same plan")
    let project = try! ProjectCreator.create(again.plan, token: nil)
    expect(remoteMain("retry") == (try? ProjectProcess.git(["rev-parse", "HEAD"], root: project.root)) && (try? ProjectProcess.git(["rev-list", "--count", "HEAD"], root: project.root)) == "1",
           "pushed on retry, one commit")
    fails({ try ProjectCreator.prepare(name: "retry", location: projects.path, isPrivate: true, token: nil) }, "already exists", "once done, it is an existing project")
    // Made on GitHub but stopped before origin was added; the default place did not exist yet.
    fm.createFile(atPath: base.appendingPathComponent("no-remote").path, contents: Data())
    let late = try! ProjectCreator.prepare(name: "late", location: nil, isPrivate: true, token: nil).plan
    fails({ try ProjectCreator.create(late, token: nil) }, "Ask again", "stopped after the repository was made")
    try! fm.removeItem(at: base.appendingPathComponent("no-remote"))
    let lateProject = try! ProjectCreator.create(try! ProjectCreator.prepare(name: "late", location: nil, isPrivate: true, token: nil).plan, token: nil)
    expect(lateProject.root.hasSuffix("/Documents/Projects/late") && remoteMain("late") == (try? ProjectProcess.git(["rev-parse", "HEAD"], root: lateProject.root)),
           "origin added and pushed, default place made")

    // kind "paper" (paper plan ①): the template is the first commit, private; an existing folder gets only what it lacks
    // (raw data stays out); a paper repository already on GitHub is linked as it is, whatever its folder name.
    let savedSource = PaperProject.source, savedCSL = PaperProject.cslURL
    PaperProject.source = URL(fileURLWithPath: fm.currentDirectoryPath).appendingPathComponent("tools/paper"); PaperProject.cslURL = nil
    defer { PaperProject.source = savedSource; PaperProject.cslURL = savedCSL }
    expect(link.tools(context: context).first.flatMap { (($0["inputSchema"] as? [String: Any])?["properties"] as? [String: Any])?["kind"] as? [String: Any] }
        .flatMap { $0["enum"] as? [String] }?.contains("paper") == true, "create_project offers kind paper")
    reply = create(["name": "lw-paper", "location": projects.path, "kind": "paper"], allow: true)
    let paperRoot = projects.resolvingSymlinksInPath().path + "/lw-paper"
    expect(reply["isError"] as? Bool == false && PaperProject.isPaper(paperRoot)
           && ["tools/paper_check.py", "tools/cite_evidence.py", "tools/data_manifest.py", ".ai-illuminati.json", "data/MANIFEST.tsv", "sources/citations.tsv"].allSatisfy { fm.fileExists(atPath: paperRoot + "/" + $0) },
           "paper: the template and the scripts: \(reply)")
    expect(remoteMain("lw-paper") == (try? ProjectProcess.git(["rev-parse", "HEAD"], root: paperRoot)) && (try? ProjectProcess.git(["rev-list", "--count", "HEAD"], root: paperRoot)) == "1"
           && (try? ProjectProcess.git(["status", "--porcelain"], root: paperRoot)) == ""
           && (try? String(contentsOfFile: remotes.appendingPathComponent("lw-paper.visibility").path, encoding: .utf8))?.contains("--private") == true
           && added.last?.1 == "lw-paper", "one template commit, pushed, private by default, a linked chat")
    let draft = projects.appendingPathComponent("old-draft")
    try! fm.createDirectory(at: draft.appendingPathComponent("data/raw"), withIntermediateDirectories: true)
    try! "# My plan\n".write(to: draft.appendingPathComponent("PAPER.md"), atomically: true, encoding: .utf8)
    try! "notes\n".write(to: draft.appendingPathComponent("notes.md"), atomically: true, encoding: .utf8)
    try! "*.log\n".write(to: draft.appendingPathComponent(".gitignore"), atomically: true, encoding: .utf8)   // the author's own: kept, raw-data rules added
    let big = draft.appendingPathComponent("scope.bin")
    fm.createFile(atPath: big.path, contents: nil)
    let handle = try! FileHandle(forWritingTo: big); try! handle.truncate(atOffset: UInt64(60 << 20)); try! handle.close()
    fails({ try ProjectCreator.preparePaper(name: "old-draft", location: projects.path, isPrivate: true, token: nil) }, "scope.bin", "a big file stops before the card")
    try! fm.moveItem(at: big, to: draft.appendingPathComponent("data/raw/scope.bin"))
    let adopted = try! ProjectCreator.preparePaper(name: "old-draft", location: projects.path, isPrivate: true, token: nil)
    expect(adopted.start == .adopt && ProjectCreator.paperSummary(adopted.plan, start: adopted.start).contains("tester/old-draft (private)"), "an existing folder is adopted")
    let draftProject = try! ProjectCreator.createPaper(adopted.plan!, start: adopted.start, token: nil)
    expect((try? String(contentsOfFile: draftProject.root + "/PAPER.md", encoding: .utf8)) == "# My plan\n" && fm.fileExists(atPath: draftProject.root + "/manuscript/main.md")
           && (try? ProjectProcess.git(["ls-files", "notes.md", "data/raw/scope.bin"], root: draftProject.root)) == "notes.md"
           && remoteMain("old-draft") == (try? ProjectProcess.git(["rev-parse", "HEAD"], root: draftProject.root)),
           "only missing template files are added, the author's files are committed, raw data stays out, pushed")
    expect((try? String(contentsOfFile: draftProject.root + "/.gitignore", encoding: .utf8))?.hasPrefix("*.log\n# AI Illuminati paper template") == true, "the author's .gitignore keeps its lines and gets the raw-data rules")
    // A Git folder without origin: the author's staged work stays out of the template commit.
    let staged = projects.appendingPathComponent("staged-draft")
    try! fm.createDirectory(at: staged, withIntermediateDirectories: true)
    _ = try! ProjectProcess.git(["init", "-q", "-b", "main"], root: staged.path)
    try! "base\n".write(to: staged.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
    _ = try! ProjectProcess.git(["add", "a.txt"], root: staged.path); _ = try! ProjectProcess.git(["commit", "-qm", "base"], root: staged.path)
    try! "half done\n".write(to: staged.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
    _ = try! ProjectProcess.git(["add", "a.txt"], root: staged.path)
    let stagedPlan = try! ProjectCreator.preparePaper(name: "staged-draft", location: projects.path, isPrivate: true, token: nil)
    _ = try! ProjectCreator.createPaper(stagedPlan.plan!, start: stagedPlan.start, token: nil)
    expect((try? ProjectProcess.git(["diff", "--cached", "--name-only"], root: staged.path)) == "a.txt"
           && (try? ProjectProcess.git(["show", "--name-only", "--format=", "HEAD"], root: staged.path))?.contains("a.txt") == false
           && fm.fileExists(atPath: staged.path + "/PAPER.md"), "staged work stays staged, out of the template commit")
    // The first push failed: asking again continues that paper (push included), it is not linked as an existing repository.
    fm.createFile(atPath: base.appendingPathComponent("push-fails").path, contents: Data())
    let halfPlan = try! ProjectCreator.preparePaper(name: "half-paper", location: projects.path, isPrivate: true, token: nil)
    fails({ try ProjectCreator.createPaper(halfPlan.plan!, start: halfPlan.start, token: nil) }, "Ask again", "the first push fails")
    try! fm.removeItem(at: base.appendingPathComponent("push-fails"))
    let halfAgain = try! ProjectCreator.preparePaper(name: "half-paper", location: projects.path, isPrivate: true, token: nil)
    expect(halfAgain.start == .resume, "a paper left midway resumes: \(halfAgain.start)")
    let halfProject = try! ProjectCreator.createPaper(halfAgain.plan!, start: halfAgain.start, token: nil)
    expect(remoteMain("half-paper") == (try? ProjectProcess.git(["rev-parse", "HEAD"], root: halfProject.root)), "pushed on retry")
    let onGitHub = projects.appendingPathComponent("논문 LW")
    try! fm.createDirectory(at: onGitHub, withIntermediateDirectories: true)
    _ = try! ProjectProcess.git(["init", "-q", "-b", "main"], root: onGitHub.path)
    _ = try! ProjectProcess.git(["remote", "add", "origin", "https://github.com/tester/lw.git"], root: onGitHub.path)
    let linkedPaper = try! ProjectCreator.preparePaper(name: "논문 LW", location: projects.path, isPrivate: true, token: nil)
    expect(linkedPaper.plan == nil && linkedPaper.start == .link(onGitHub.resolvingSymlinksInPath().path) && !fm.fileExists(atPath: onGitHub.path + "/PAPER.md"),
           "a repository with origin is linked as it is: \(linkedPaper)")
    print("PASS: new project (names and places, gh missing/logged out/offline, card first, deny makes nothing, folder + first commit + GitHub + push + linked chat, retry pushes only, foreign origin refused, Enterprise chats without it; paper: template commit, adopt without overwriting or raw data, link as is)")
}

// startTurn's choice of run (Discussion.runChoice): one line per branch, in the order the rule checks them.
func testRunChoice() {
    func pick(meeting: Bool = false, opinion: Bool = false, solo: Bool = false, sorting: Bool = false, mode: Int = 1) -> Discussion.RunChoice {
        Discussion.runChoice(meeting: meeting, pickedOpinion: opinion, solo: solo, sorting: sorting, mode: mode)
    }
    expect(pick(meeting: true, opinion: true, solo: true, sorting: true, mode: 4) == .meeting, "run choice: a meeting comes first")
    expect(pick(opinion: true, solo: true, sorting: true, mode: 0) == .opinion, "run choice: opinions picked with @ before one AI's answer")
    expect(pick(solo: true, sorting: true, mode: 0) == .sorted, "run choice: one AI's answer sorted by its route")
    expect(pick(solo: true, mode: 0) == .solo && pick(solo: true, mode: 3) == .solo, "run choice: one AI's answer, whatever the mode number")
    expect(pick(sorting: true, mode: 4) == .vote, "run choice: mode 4 votes (sorting is for one AI's answer only)")
    expect(pick(mode: 3) == .collaboration, "run choice: mode 3 collaborates")
    expect(pick(mode: 1) == .debate && pick(mode: 2) == .debate, "run choice: modes 1 and 2 debate (old modes 1 and 2 are gone)")
    let model = AppModel()
    model.accounts = [Account(id: "plan-a", provider: .claude, name: "Claude"),
                      Account(id: "plan-b", provider: .codex, name: "Codex")]
    let chat = Discussion(model: model)
    let room = chat.currentID
    let ids = model.accounts.map(\.id)
    chat.configure { $0.mode = 0; $0.memberIDs = ids; $0.leadID = ids[0] }
    func select(_ text: String, _ mentions: [String] = [], forced: RouteChoice? = nil, todo: TodoItem? = nil) -> TurnPlan? {
        switch TurnPlan.select(chat, room: room, question: text, mentioned: mentions, forced: forced, todo: todo) {
        case .ready(let plan): return plan
        case .rejected(let why): expect(false, "unexpected rejection: " + why); return nil
        }
    }
    let plain = select("hello")
    expect(plain?.choice == .solo && plain?.called == ids && plain?.reviewers.isEmpty == true, "plain members answer together")
    let direct = select("hello", [ids[1]])
    expect(direct?.called == [ids[1]] && direct?.choice == .solo, "a mention overrides the standing team")
    let request = "Let's hold a meeting on it"
    let meeting = select(request)
    expect(meeting?.choice == .meeting && meeting?.meetingTeam.map(\.id) == ids, "the selected members meet in order")
    let root = AccountStore.home + "/turn-plan"
    let project = ProjectBinding(root: root, common: root + "/.git", remote: "origin", remoteURL: "")
    chat.change(room) { $0.workspace = WorkspaceBinding(roots: [], project: project) }
    let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
    let before = try! encoder.encode(chat.conversation(room))
    let work = select("hello")
    expect(work?.choice == .sorted && work?.sorting.judging == true && work?.called == [ids[0]]
           && work?.reviewers == [ids[1]], "a project keeps the lead and reviewer separate")
    expect(select("hello", ids)?.choice == .opinion, "two project mentions request opinions")
    let explicit = select(request, ids, forced: .work)
    expect(explicit?.choice == .sorted && explicit?.sorting.judging == false && explicit?.sorting.doers == [ids[0]]
           && explicit?.sorting.checkers == [ids[1]], "manual work overrides the meeting wording and assigns a reviewer")
    var task = TodoItem(listID: UUID(), title: request)
    task.room = room; task.state = .running
    let todo = select(request, todo: task)
    expect(todo?.choice == .solo && todo?.sorting.judging == false && todo?.called == [ids[0]], "a TODO is work even with meeting wording")
    expect((try? encoder.encode(chat.conversation(room))) == before && !chat.anyRunning, "selection does not start or edit a chat")
    print("PASS: run choice per branch, plain, mentions, meeting, project and TODO selection")
}

// startTurn's .sorted run once the route is known (Discussion.meetingOrRoute, then sortedPlan after the lock): one row per case.
func testSortedPlan() {
    typealias Start = Discussion.SortedStart
    let starts: [(RouteChoice, RouteChoice?, Bool, Start, String)] = [
        (.meeting, nil, true, .meeting, "judged a meeting with AIs that can meet: they meet"),
        (.meeting, nil, false, .route(.one), "judged a meeting, nobody can meet: the lead answers alone"),
        (.meeting, .meeting, true, .route(.one), "a way the user picked is not met here (startTurn's meeting run holds it)"),
        (.work, nil, true, .route(.work), "work stays work (and takes the lock)"),
        (.all, .all, true, .route(.all), "picked views stay views"),
    ]
    for (route, forced, canMeet, want, why) in starts {
        let got = Discussion.meetingOrRoute(route, forced: forced, canMeet: canMeet)
        expect(got == want, "sorted start: \(why): \(got)")
    }
    typealias Plan = Discussion.SortedPlan
    func plan(_ route: RouteChoice, autoAsked: Bool = false, autoTeam: [String] = [], members: [String] = [], team: [String] = ["T"],
              local: String? = nil, called: [String] = []) -> Plan {
        Discussion.sortedPlan(route, autoAsked: autoAsked, autoTeam: autoTeam, opinionMembers: members, team: team, handLocal: local, called: called)
    }
    let plans: [(Plan, Plan, String)] = [
        (plan(.all, members: ["A", "B"]), .answer(route: .all, answering: ["A", "B"], mentions: ["A", "B"]), "two members: both give views"),
        (plan(.all, members: ["A"]), .answer(route: .one, answering: ["A"], mentions: ["A"]), "one member: views become one answer by it"),
        (plan(.all), .answer(route: .one, answering: ["T"], mentions: []), "no member: the team's first answers, unnamed (Solo picks as usual)"),
        (plan(.all, called: ["C"]), .answer(route: .one, answering: ["T"], mentions: ["T"]), "no member but someone called: named"),
        (plan(.all, autoAsked: true), .noViewers, "views the app picks, none can come: no answer"),
        (plan(.all, autoAsked: true, autoTeam: ["X", "Y"], members: ["A"]), .answer(route: .all, answering: ["X", "Y"], mentions: ["X", "Y"]),
         "fewer than two members, the app's picks give views"),
        (plan(.all, autoAsked: true, autoTeam: ["X"]), .answer(route: .one, answering: ["X"], mentions: ["X"]), "one app pick: it answers alone"),
        (plan(.all, autoAsked: true, members: ["A", "B"]), .answer(route: .all, answering: ["A", "B"], mentions: ["A", "B"]),
         "two members ready: the app picks nobody"),
        (plan(.one, members: ["A", "B"], local: "L"), .answer(route: .one, answering: ["L"], mentions: ["L"]), "a local lead answers alone"),
        (plan(.one, members: ["A", "B"]), .answer(route: .one, answering: ["A"], mentions: ["A"]), "one: the first member"),
        (plan(.one, team: []), .noAnswerer, "nobody to answer"),
        (plan(.work, team: []), .answer(route: .work, answering: [], mentions: []), "work goes on with nobody in answering (doers are named apart)"),
    ]
    for (got, want, why) in plans { expect(got == want, "sorted plan: \(why): \(got)") }
    expect(Discussion.sortedLead(handLocal: nil, members: [], team: ["T", "U"]) == ["T"] && Discussion.sortedLead(handLocal: "L", members: ["A"], team: ["T"]) == ["L"],
           "sorted lead: the team's first without members, a local lead first")
    print("PASS: sorted run per case (meeting or route, who answers, who is named)")
}

// startTurn: a turn in a chat that is not open, started without the message box (TODO work and "Ask again"
// use it). The open chat, its draft and its pictures stay as they were; the background chat uses its own
// settings; a busy chat or three answering chats refuse; "Ask again" keeps the user's draft and is sent anyway.
func testStartTurn() {
    let model = AppModel()
    model.accounts = [Account(id: "start-claude", provider: .claude, name: "Start Claude"), Account(id: "start-codex", provider: .codex, name: "Start Codex")]
    let chat = Discussion(model: model)
    chat.configure { $0.mode = 0; $0.soloAccountID = "start-claude" }
    chat.change(chat.currentID, save: true) { $0.turns = [ChatTurn(question: "open chat")] }
    let open = chat.currentID
    chat.newConversation()
    let background = chat.currentID
    chat.configure { $0.mode = 0; $0.soloAccountID = "start-codex" }
    chat.change(background, save: true) { $0.turns = [ChatTurn(question: "earlier")] }
    chat.open(open)
    chat.draft = "half-written message"
    let gate = DispatchSemaphore(value: 0)
    var answered: [String] = []
    chat.fakeModels.onWorkspace = { account, prompt, _, _, _ in
        answered.append(account.id)
        if answered.count == 1 { gate.wait() }   // only the first turn waits (later prompts repeat it in the transcript)
        return .success("Background done.")
    }
    expect(chat.startTurn(room: background, question: "hold on") == nil, "startTurn starts a turn in a chat that is not open")
    expect(chat.currentID == open && chat.draft == "half-written message" && chat.current.turns.count == 1, "the open chat and its draft are untouched")
    expect(chat.startTurn(room: background, question: "again") != nil, "a chat still answering refuses another turn")
    let saved = chat.runningRooms
    chat.runningRooms = saved.union((saved.count..<Discussion.maxRunning).map { _ in UUID() })
    expect(chat.startTurn(room: open, question: "full") != nil, "\(Discussion.maxRunning) chats answering: no more turns")
    chat.runningRooms = saved
    expect(chat.startTurn(room: UUID(), question: "x") != nil, "an unknown chat is refused")
    gate.signal()
    let until = Date().addingTimeInterval(15)
    while Date() < until && (chat.anyRunning || chat.conversation(background).turns.last?.final == nil) { RunLoop.main.run(until: Date().addingTimeInterval(0.03)) }
    let turn = chat.conversation(background).turns.last
    expect(turn?.question == "hold on" && turn?.final == "Background done." && answered == ["start-codex"],
           "the background chat answers with its own account: \(answered)")
    expect(chat.conversation(open).turns.count == 1 && chat.draft == "half-written message", "the open chat got no turn")
    // The snapshot is not an authorization source once its host no longer has the room.
    let disposable = Conversation(title: "temporary", turns: [ChatTurn(question: "test")])
    chat.store.add(disposable, save: false)
    let reader = chat.scheduler.makeWorker(room: disposable.id)
    expect(reader.permits(model.accounts[0], room: disposable.id), "a live unlocked room permits the account")
    chat.conversations.removeAll { $0.id == disposable.id }
    expect(!reader.permits(model.accounts[0], room: disposable.id) && reader.savedConversation(disposable.id) == nil,
           "a deleted room never grants cloud access through a stale worker snapshot")
    // Ask again: sent even with a draft in the box, which stays; the request card goes away.
    let request = ProjectApproval(room: background, run: UUID(), title: "git_push", detail: "")
    ProjectCenter.shared.expired.append(request)
    chat.open(background)
    chat.draft = "my note here"
    chat.askAgain(request)
    expect(!ProjectCenter.shared.expired.contains { $0.id == request.id } && chat.draft == "my note here", "Ask again sends without taking the draft")
    let after = Date().addingTimeInterval(15)
    while Date() < after && (chat.anyRunning || chat.conversation(background).turns.count < 3) { RunLoop.main.run(until: Date().addingTimeInterval(0.03)) }
    expect(chat.conversation(background).turns.count == 3 && chat.conversation(background).turns.last?.final != nil, "Ask again started a turn in its chat")
    // One local model per chat: checking another takes its place, an older chat with two keeps the first (or its
    // local lead), and @ two local models in one message is refused before anything starts.
    let gemma = Account(id: "start-gemma", provider: .ollama, name: "Gemma", dir: nil), qwen = Account(id: "start-qwen", provider: .ollama, name: "Qwen", dir: nil)
    model.accounts += [gemma, qwen]
    chat.newConversation()
    chat.configure { $0.mode = 0 }
    chat.toggleMember("start-claude"); chat.toggleMember(gemma.id); chat.toggleMember(qwen.id)
    expect(chat.picks.memberIDs == ["start-claude", qwen.id], "a second local model takes the first one's place: \(chat.picks.memberIDs)")
    chat.toggleMember(qwen.id)
    expect(chat.picks.memberIDs == ["start-claude"] && chat.configuration.soloAccountID == "start-claude", "unchecking it leaves the cloud AI alone")
    var older = ChatConfiguration(); older.memberIDs = [gemma.id, "start-codex", qwen.id]
    expect(ChatMembers.migrated(older, accounts: model.accounts, lock: nil) == [gemma.id, "start-codex"], "an older chat with two local models keeps the first")
    older.leadID = qwen.id
    expect(ChatMembers.migrated(older, accounts: model.accounts, lock: nil) == ["start-codex", qwen.id], "or its lead, when that is a local one")
    let asked = chat.current.turns.count
    expect(chat.startTurn(room: chat.currentID, question: "both", mentioned: [gemma.id, qwen.id]) != nil && chat.current.turns.count == asked
           && !chat.runningRooms.contains(chat.currentID) && chat.runToken(chat.currentID) == nil,
           "@ two local models in one message is refused")
    // A run that returns without finish still frees its chat (RunScheduler.launch after the run), and a second
    // finish of that answer leaves the chat's next answer running.
    struct Unfinished: ChatRun { func run(_ turn: TurnContext, question: String, history: [ChatTurn], rules: String, host: RunHost) {} }
    let quiet = chat.currentID
    var asking = ChatTurn(question: "no end"); asking.askedAt = Date()
    chat.change(quiet, save: true) { $0.turns.append(asking) }
    let last = chat.conversation(quiet).turns.count - 1
    let context = TurnContext(room: quiet, models: chat.models)
    var endSteps = 0
    context.shared.setBeforeEnd { _, _ in DispatchQueue.main.async { endSteps += 1 } }
    let unfinished = chat.scheduler.launch(context, room: quiet, index: last) { worker in
        Unfinished().run(context, question: "no end", history: [], rules: "", host: worker)
    }
    let freed = Date().addingTimeInterval(5)
    while Date() < freed && chat.runningRooms.contains(quiet) { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
    expect(!chat.runningRooms.contains(quiet) && chat.conversation(quiet).turns[last].answeredAt != nil, "a run that never calls finish still leaves runningRooms")
    let next = chat.scheduler.makeWorker(room: quiet)
    let nextToken = DebateCancellation()
    next.turn = TurnContext(room: quiet, cancellation: nextToken, models: next.models)
    chat.scheduler.register(next, room: quiet)
    // An old UI callback and an old completion may arrive after the room has already changed workers.
    _ = chat.scheduler.stop(quiet, expected: unfinished)
    chat.scheduler.runFinished(quiet, worker: unfinished)
    expect(chat.runToken(quiet) === nextToken && !nextToken.isCancelled && !chat.stoppingRooms.contains(quiet),
           "stale stop and completion leave the current worker and its slot alone")
    var again = false   // set on the main queue after the second finish, behind any end it would have queued
    DispatchQueue.global().async { unfinished.finish(unfinished.turn, quiet, last); DispatchQueue.main.async { again = true } }
    while Date() < freed.addingTimeInterval(5) && !again { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
    expect(chat.runningRooms.contains(quiet), "finishing an ended answer again does not end the chat's next one")
    expect(endSteps == 1 && unfinished.turn.shared.takeBeforeEnd() == nil, "finish consumes the answer's last step once")
    unfinished.host = nil
    expect(chat.isHost && !unfinished.isHost && unfinished.running, "losing the weak host leaves a worker running its own chat")
    // Hold the worker after finish, as a run releasing its project lock does.
    let cleanup = DispatchSemaphore(value: 0)
    var reachedCleanup = false
    next.runAnswer(next.turn, quiet, last) { _ in
        next.finish(next.turn, quiet, last, error: "fixture error")
        DispatchQueue.main.async { reachedCleanup = true }
        _ = cleanup.wait(timeout: .now() + 5)
    }
    let cleanupDeadline = Date().addingTimeInterval(5)
    while !reachedCleanup && Date() < cleanupDeadline { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
    expect(reachedCleanup && chat.runningRooms.contains(quiet) && chat.conversation(quiet).turns[last].error == "fixture error",
           "the answer is saved but its slot remains occupied during cleanup")
    cleanup.signal()
    while Date() < cleanupDeadline && chat.runningRooms.contains(quiet) { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
    expect(!chat.runningRooms.contains(quiet), "an error releases the slot after cleanup")
    print("PASS: startTurn (background chat, own settings, open chat and draft untouched, busy and full refused, Ask again keeps the draft, one local model, a run's end once)")
}

// Messages sent while a chat answers (PendingInputs.swift): queued and sent together when the answer ends (also when the
// other places are taken), kept after Stop until "Send now", and written into the answer when the channel can take them.
func testQueuedMessages() {
    let a = PendingInputs.Ready(question: "a", mentioned: [], picked: nil, images: []), own = PendingInputs.Ready(question: "c", mentioned: ["x"], picked: nil, images: [])
    let picked = PendingInputs.Ready(question: "d", mentioned: [], picked: .work, images: [])
    expect(PendingInputs.batchSize([a, a, own, a]) == 2 && PendingInputs.batchSize([own, a, a]) == 3 && PendingInputs.batchSize([a, picked]) == 1
           && PendingInputs.batchSize([]) == 0, "a message with its own way starts a new batch")
    expect(PendingInputs.merged(["only"]) == "only" && PendingInputs.merged(["x", "y"]).contains("1. x\n\n2. y"), "one message goes as it is, several numbered")
    let model = AppModel()
    model.accounts = [Account(id: "queue-claude", provider: .claude, name: "Queue Claude")]
    let chat = Discussion(model: model)
    chat.configure { $0.mode = 0; $0.soloAccountID = "queue-claude" }
    let room = chat.currentID
    let gate = DispatchSemaphore(value: 0), lock = NSLock()
    var prompts: [String] = [], hold = true
    chat.fakeModels.onWorkspace = { _, prompt, _, _, _ in
        lock.lock(); prompts.append(prompt); let n = prompts.count, wait = hold; lock.unlock()
        if wait { _ = gate.wait(timeout: .now() + 30) }   // never stuck: a missed signal fails the checks below instead
        return .success("done \(n)")
    }
    func turns() -> [ChatTurn] { chat.conversation(room).turns }
    func settle(_ done: () -> Bool) {
        let until = Date().addingTimeInterval(15)
        while Date() < until && !done() { RunLoop.main.run(until: Date().addingTimeInterval(0.03)) }
    }
    // A final reply is visible before the worker returns its slot. Wait for both before the next send.
    func completed(_ count: Int) {
        settle { !chat.runningRooms.contains(room) && turns().count == count && turns().last?.final != nil }
        expect(!chat.runningRooms.contains(room) && turns().count == count && turns().last?.final != nil,
               "turn \(count) finished and handed back its slot")
    }
    func waitForHeldAnswer(_ count: Int) {
        settle { lock.withLock { prompts.count >= count } }
        expect(lock.withLock { prompts.count == count }, "held answer \(count) started before signalling its gate")
    }
    chat.draft = "first"; chat.send()
    expect(chat.running && chat.canSend == false, "answering; an empty box sends nothing")
    chat.draft = "second"; expect(chat.canSend, "a message can be sent while the chat answers")
    chat.send()
    chat.draft = "third"; chat.send()
    expect(chat.current.queued?.map(\.text) == ["second", "third"] && chat.draft.isEmpty && turns().count == 1, "both wait, the box is cleared, no turn yet")
    expect(ChatStore.loadAll().first { $0.id == room }?.queued?.count == 2, "the queue is saved with the chat")
    let others = Set((1..<Discussion.maxRunning).map { _ in UUID() })
    waitForHeldAnswer(1)
    chat.runningRooms.formUnion(others)   // every other place taken: the ending answer hands its own place to the queue
    lock.lock(); hold = false; lock.unlock()
    gate.signal()
    completed(2)
    chat.runningRooms.subtract(others)
    expect(turns().count == 2 && turns()[1].question.contains("1. second") && turns()[1].question.contains("2. third") && chat.current.queued == nil,
           "the queue went as one message when the answer ended: \(turns().map(\.question))")
    lock.lock(); expect(prompts.count == 2, "two answers, not three: \(prompts.count)"); lock.unlock()

    // Stop keeps the queue; "Send now" sends it.
    lock.lock(); hold = true; lock.unlock()
    chat.draft = "fourth"; chat.send()
    chat.draft = "fifth"; chat.send()
    waitForHeldAnswer(3)
    chat.stopDebate()
    gate.signal()
    settle { !chat.runningRooms.contains(room) }
    expect(chat.current.queued?.map(\.text) == ["fifth"] && turns().count == 3, "after Stop the queue waits")
    lock.lock(); hold = false; lock.unlock()
    chat.sendQueueNow()
    completed(4)
    expect(turns().count == 4 && turns()[3].question == "fifth" && chat.current.queued == nil, "Send now sends the waiting message")

    // Steering: with a channel that can take it, the message goes into the answer; read, it is that turn's; not read, it comes back.
    lock.lock(); hold = true; lock.unlock()
    chat.draft = "sixth"; chat.send()
    waitForHeldAnswer(5)
    // The answer starts on its worker: wait for its channel instead of reading it at once (a crash under load).
    settle { chat.scheduler.steeringChannel(for: room) != nil }
    guard let channel = chat.scheduler.steeringChannel(for: room) else { expect(false, "the turn has a steering channel"); return }
    expect(channel.attach(), "the turn has an open channel")
    var written: [String] = []
    channel.tools { written.append($0); return true }
    chat.draft = "steer me"; chat.send()
    chat.draft = "not read"; chat.send()
    expect(chat.current.queued == nil && chat.steering[room]?.count == 2 && written.count == 2, "both went into the answer, nothing queued")
    if let first = written.first { channel.read(first) }
    settle { turns().count > 4 && turns()[4].followUps != nil }
    let steered = turns().count > 4 ? turns()[4].followUps : nil
    expect(steered == ["steer me"], "a read message is that turn's: \(String(describing: steered))")
    channel.detach()
    lock.lock(); hold = false; lock.unlock()
    gate.signal()
    completed(6)
    expect(turns().count == 6 && turns().last?.question == "not read" && chat.steering[room] == nil, "an unread one is sent as the next message")
    print("PASS: queued messages (sent together, keeps its place, saved, Stop keeps them, Send now, batches by way, steering read and unread)")
}

// The reply so far saved while it is written (ConversationStore.changeWriting, known issue A4): timed per chat, the save
// that waits for its time keeps the chat's time and place, and an answer's full save drops the one still waiting.
func testPartialSaves() {
    let every = ConversationStore.partialSaveEvery
    ConversationStore.partialSaveEvery = 0.3
    defer { ConversationStore.partialSaveEvery = every }
    let host = ConversationStore()
    func chat(_ title: String) -> Conversation { var c = Conversation(); c.title = title; c.turns = [ChatTurn(question: title)]; return c }
    let a = chat("A"), b = chat("B"), c = chat("C"), d = chat("D")
    host.conversations = [b, a]
    let worker = ConversationStore(forwardingTo: host)   // as an answer's worker (Discussion), so its saves go to the host
    func ids() -> [UUID] { host.conversations.map(\.id) }
    func updated(_ id: UUID) -> Date? { host.conversations.first { $0.id == id }?.updatedAt }
    func saved(_ id: UUID) -> String? { ChatStore.loadAll().first { $0.id == id }?.turns.first?.partial }
    func settle(_ seconds: TimeInterval) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }
    let file = URL(fileURLWithPath: ChatStore.dir).appendingPathComponent(a.id.uuidString + ".json")

    // A live turn can get a late review card even when a newer answer exists.
    // Replacing that turn at the same index must instead discard the old callbacks.
    do {
        var owner: ConversationStore? = ConversationStore()
        let original = chat("original")
        owner!.conversations = [original]
        let writer = ConversationStore(forwardingTo: owner!, room: original.id)
        owner!.change(original.id) { $0.turns.append(ChatTurn(question: "later")) }
        writer.changeTurn(original.id, 0) { $0.status = "review" }
        expect(owner!.conversations[0].turns[0].status == "review", "late card reaches only the original turn")
        owner!.change(original.id) { $0.turns[0] = ChatTurn(question: "replacement") }
        writer.changeWriting(original.id, 0) { $0.partial = "stale" }
        writer.changeTurn(original.id, 0, save: true) { $0.final = "stale" }
        let replacement = owner!.conversations[0].turns[0]
        expect(replacement.partial == nil && replacement.final == nil, "a replaced turn cannot receive stale output")
        owner = nil
        writer.changeTurn(original.id, 0, save: true) { $0.final = "orphan" }
        expect(!ChatStore.loadAll().contains { $0.id == original.id }, "an orphaned worker never saves its snapshot")
    }

    // A writes; the user sends in B, which goes up; A's waiting save writes its text and leaves B on top.
    worker.changeWriting(a.id, 0) { $0.partial = "x" }   // the first piece is due: saved and moved up
    expect(saved(a.id) == "x" && ids() == [a.id, b.id], "the first piece is saved at once and its chat goes up")
    host.change(b.id, save: true) { $0.turns.append(ChatTurn(question: "B2")) }
    let written = updated(a.id)
    worker.changeWriting(a.id, 0) { $0.partial = "x y" }   // too soon: waits for its time
    expect(saved(a.id) == "x" && ids() == [b.id, a.id], "a piece that comes too soon waits")
    settle(0.6)
    expect(saved(a.id) == "x y", "the waiting save wrote the text so far: \(String(describing: saved(a.id)))")
    expect(ids() == [b.id, a.id] && updated(a.id) == written, "the waiting save kept A's time and place")

    // A writes once more and ends; B goes up again; the save A queued before it ended writes nothing and moves nothing.
    settle(0.35)
    worker.changeWriting(a.id, 0) { $0.partial = "x y z" }   // due again: up, as before
    worker.changeWriting(a.id, 0) { $0.partial = "x y z w" }  // queued
    worker.changeTurn(a.id, 0, save: true) { $0.partial = "done" }   // the answer's full save
    let finished = updated(a.id)
    expect(saved(a.id) == "done" && ids().first == a.id, "the ended answer is saved and up")
    try? FileManager.default.removeItem(at: file)
    host.change(b.id, save: true) { $0.turns.append(ChatTurn(question: "B3")) }
    settle(0.6)
    expect(ids() == [b.id, a.id] && updated(a.id) == finished, "A's dropped save did not move it back up or change its time")
    expect(!FileManager.default.fileExists(atPath: file.path), "the dropped save wrote nothing")

    // A piece written off the main thread is still on its way when a full save of the chat runs on main: it gets its own save.
    settle(0.35)
    let sent = DispatchSemaphore(value: 0)
    DispatchQueue.global().async { worker.changeWriting(a.id, 0) { $0.partial = "late" }; sent.signal() }
    sent.wait()   // its edit now waits for main
    host.change(a.id, save: true) { _ in }
    settle(0.6)
    expect(host.conversations.first { $0.id == a.id }?.turns.first?.partial == "late" && saved(a.id) == "late",
           "a piece on its way during a full save is saved after it: \(String(describing: saved(a.id)))")

    // Two chats answering at once in one store: each has its own time, so both are saved within the window.
    host.conversations += [c, d]
    host.changeWriting(c.id, 0) { $0.partial = "c1" }
    host.changeWriting(d.id, 0) { $0.partial = "d1" }
    expect(saved(c.id) == "c1" && saved(d.id) == "d1", "both chats' first pieces are saved at once")
    host.changeWriting(c.id, 0) { $0.partial = "c2" }
    host.changeWriting(d.id, 0) { $0.partial = "d2" }
    settle(0.6)
    expect(saved(c.id) == "c2" && saved(d.id) == "d2", "both chats' later pieces are saved within the window: \(String(describing: saved(c.id))) \(String(describing: saved(d.id)))")
    print("PASS: partial saves (per chat, the waiting save keeps time and place, an ended answer drops it)")
}

// The way picked before sending (the chip, "/work ") and meetings (Meeting.swift), with fake answers.
func testPickedRoute() {
    let offered = RouteChoice.offered(project: true)
    expect(Route.slash("/work 고쳐줘", offered: offered)! == (.work, "고쳐줘") && Route.slash("/회의\n주제", offered: offered)! == (.meeting, "주제")
           && Route.slash("/Users/me/file 봐줘", offered: offered) == nil && Route.slash("이거 /work 해줘", offered: offered) == nil
           && Route.slash("/work", offered: offered) == nil && Route.slash("/work 고쳐", offered: RouteChoice.offered(project: false)) == nil,
           "slash: only a known word at the start, before a space; only the ways the chat offers")
    expect(RouteChoice.offered(project: false) == [.all, .meeting], "a plain chat offers everyone's views and a meeting")
    expect(Route.slash("/w 고쳐줘", offered: offered)! == (.work, "고쳐줘") && Route.slash("/M 주제", offered: offered)! == (.meeting, "주제")
           && Route.slash("/a 어때?", offered: offered)! == (.all, "어때?") && Route.slash("/opinion 어때?", offered: offered)! == (.all, "어때?")
           && Route.slash("/1 짧게", offered: offered)! == (.one, "짧게") && Route.slash("/x 뭐", offered: offered) == nil,
           "slash: short forms /w /m /a /1 and /opinion")
    expect(Route.slashMenu("/", cursor: 1, offered: offered)!.choices == [.one, .all, .work, .meeting]
           && Route.slashMenu("  /w", cursor: 4, offered: offered)! == (2, "w", [.work])
           && Route.slashMenu("/m", cursor: 2, offered: offered)!.choices == [.meeting]
           && Route.slashMenu("/work 설명", cursor: 2, offered: offered) == nil && Route.slashMenu("/w 설명", cursor: 2, offered: offered)! == (0, "w", [.work])
           && Route.slashMenu("/Users", cursor: 6, offered: offered) == nil && Route.slashMenu("/work 고쳐", cursor: 8, offered: offered) == nil
           && Route.slashMenu("이거 /w", cursor: 5, offered: offered) == nil && Route.slashMenu("/", cursor: 1, offered: []) == nil
           && Route.slashMenu("/w", cursor: 2, offered: RouteChoice.offered(project: false)) == nil
           && Route.slashMenu("/", cursor: 1, offered: RouteChoice.offered(project: false))!.choices == [.all, .meeting],
           "slash list: only while the first word after / is typed, only the ways the chat offers")
    expect(Set(Route.commands.map(\.choice)) == Set(RouteChoice.allCases) && Route.slashes.count == Route.commands.flatMap(\.words).count,
           "every way has slash words, none shared")

    let claude = Account(id: "pick-claude", provider: .claude, name: "PC"), codex = Account(id: "pick-codex", provider: .codex, name: "PG")
    let gemini = Account(id: "pick-gemini", provider: .gemini, name: "PM")
    let root = URL(fileURLWithPath: AccountStore.home).appendingPathComponent("pick-project-" + UUID().uuidString)
    try! FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    func git(_ args: [String]) -> String { try! ProjectProcess.git(args, root: root.path) }
    _ = git(["init", "-b", "main"]); _ = git(["config", "user.name", "Fixture"]); _ = git(["config", "user.email", "fixture@example.invalid"])
    _ = git(["remote", "add", "origin", root.path + "/unused-origin"])
    try! "One\n".write(to: root.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
    _ = git(["add", "README.md"]); _ = git(["commit", "-m", "Initial"])
    let model = AppModel()
    model.accounts = [claude, codex, gemini]
    let chat = Discussion(model: model)
    chat.configure { $0.mode = 0; $0.leadID = claude.id }
    chat.toggleMember(claude.id); chat.toggleMember(codex.id)
    chat.change(chat.currentID) { $0.workspace = WorkspaceBinding(roots: [WorkspaceRoot(path: root.path, directory: true)], project: try! ProjectProcess.inspect(root.path)) }
    let room = chat.currentID
    var judged = 0, asked: [(String, String)] = [], views: [WorkspaceBinding] = [], moderations = 0
    chat.routeJudge = { _ in judged += 1; return (.one, "Judge") }
    chat.fakeModels.onWorkspace = { account, prompt, binding, _, _ in recording {
        asked.append((account.id, prompt)); views.append(binding)
        if prompt.contains("[MEETING RESULT]") { return .success("결론: README는 그대로 두자.\n이견: PG는 나누자고 했어.\n가자라고 하면 README를 정리할게.") }
        if prompt.contains("[MODE3 MODERATION]") {
            moderations += 1
            return .success(moderations == 1 ? #"{"action":"speak","speaker":"codex","focus":"check the README","board":"Agreed: keep"}"# : #"{"action":"finish","reason":"enough","board":"Agreed: keep"}"#)
        }
        if prompt.contains("[MODE3 SPEECH]") { return .success("TL;DR: \(account.name) view\n\n\(account.name) thinks so.") }
        if prompt.hasPrefix("[REVIEW]") { return .success("No issues") }
        if account.id == codex.id { return .success("Codex here.") }
        if !prompt.contains("[Opinion mode]") {
            try! "Two\n".write(to: root.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
            _ = try! ProjectProcess.git(["commit", "-am", "Two"], root: root.path)
        }
        return .success("Claude here.")
    } }
    func wait() {
        let deadline = Date().addingTimeInterval(30)
        while Date() < deadline && (chat.anyRunning || (chat.current.turns.last?.final == nil && chat.current.turns.last?.error == nil)) {
            RunLoop.main.run(until: Date().addingTimeInterval(0.03))
        }
    }

    // The chip: work, even when the message says not to change anything; not judged; back to automatic after sending.
    chat.pickedRoute = .work
    chat.draft = "수정하지 말고 README 봐줘"; chat.send(); wait()
    let work = chat.current.turns.last
    expect(judged == 0 && work?.route == .work && work?.question == "수정하지 말고 README 봐줘" && chat.pickedRoute == nil
           && work?.routeNote?.contains(L("직접", "by you")) == true && git(["log", "-1", "--format=%s"]) == "Two",
           "chip work: works without judging, the no-change rule does not override it, then the chip is automatic again")
    // "/one " at the start: one answer, read only, and the word is not part of the message.
    chat.draft = "/one README 뭐라고 써 있어?"; chat.send(); wait()
    expect(judged == 0 && chat.current.turns.last?.routeChoice == .one && chat.current.turns.last?.question == "README 뭐라고 써 있어?", "slash one: one answer, the word removed")
    // @A @B with work: A works and B reviews (without a way picked, two @ are opinions).
    chat.pickedRoute = .work
    chat.draftMentions = [codex.id, claude.id]
    chat.draft = "@\(chat.label(codex)) @\(chat.label(claude)) README 고쳐"; chat.send(); wait()
    let pair = chat.current.turns.last
    expect(pair?.route == .work && pair?.routeNote?.contains(L("\(chat.label(codex)) 작업", "\(chat.label(codex)) works")) == true
           && pair?.routeNote?.contains(L("\(chat.label(claude)) 검수", "\(chat.label(claude)) reviews")) == true && pair?.final == "Codex here." && judged == 0,
           "@A @B + work: A works, B reviews")

    // @A + work with only B checked: B still reviews.
    chat.toggleMember(codex.id)
    chat.pickedRoute = .work
    chat.draftMentions = [codex.id]
    chat.draft = "@\(chat.label(codex)) README 고쳐"; chat.send(); wait()
    expect(chat.current.turns.last?.routeNote?.contains(L("\(chat.label(claude)) 검수", "\(chat.label(claude)) reviews")) == true && chat.current.turns.last?.final == "Codex here.",
           "@A + work: the one checked member reviews")
    chat.toggleMember(codex.id)

    // A meeting: in its own hidden chat, with the chat's members; the result comes back as the answer.
    chat.toggleMember(gemini.id)
    let turnsBefore = chat.current.turns.count, askedBefore = asked.count
    chat.pickedRoute = .meeting
    chat.draft = "README를 나눌까?"; chat.send(); wait()
    let met = chat.current.turns.last
    let meetingID = met?.meetingRoom
    let meeting = chat.conversations.first { $0.id == meetingID }
    expect(chat.current.turns.count == turnsBefore + 1 && met?.routeChoice == .meeting && met?.route == .opinion && met?.final?.contains("결론") == true
           && met?.finalBy?.contains(L("회의", "Meeting")) == true && met?.entries.isEmpty == true && chat.pickedRoute == nil,
           "meeting: the result is the answer; the speeches are not in this chat")
    expect(meeting?.meetingOf == MeetingLink(room: room, turn: met!.id) && meeting?.turns.first?.entries.filter { !$0.failed }.count == 4
           && !chat.listedConversations.contains { $0.id == meetingID } && !DeviceSync.shared.shares(meeting!)
           && !ChatLink.allowed(meeting!, asker: claude, room: room),
           "meeting: three opening views and one review in the hidden chat, not listed, synced or readable by tools")
    let meetingPrompts = asked[askedBefore...]
    expect(meetingPrompts.allSatisfy { !$0.1.contains("[Opinion mode]") } && meetingPrompts.contains { $0.1.contains("meeting-source.md") }
           && Set(meetingPrompts.map(\.0)) == [claude.id, codex.id, gemini.id]
           && views[askedBefore...].allSatisfy { $0.project == nil && $0.roots.allSatisfy { $0.writable != true || $0.path.contains(meetingID!.uuidString) } },
           "meeting: everyone knows the chat, the folders read only except the meeting's own")
    let source = try? String(contentsOf: ChatFolders.folder(meetingID!).appendingPathComponent(MeetingRun.source), encoding: .utf8)
    expect(source?.contains("README 뭐라고 써 있어?") == true && source?.contains("README를 나눌까?") == true, "meeting: the chat so far is saved for it")
    let after = ChatText.transcript(chat.current.turns)
    expect(after.contains("결론: README는 그대로 두자.") && !after.contains("PM thinks so."), "later prompts carry the result only")
    expect(Route.rule(question: "가자", previous: met) == .work, "the result's offer makes 가자 work")
    let old = try? JSONDecoder().decode(ChatTurn.self, from: JSONEncoder().encode(met!))
    expect(old?.route == .opinion && old?.meetingRoom == meetingID, "a meeting turn is saved as an opinion with its room")

    // Deleting the chat deletes its meeting.
    chat.removeChats([chat.current])
    expect(!chat.conversations.contains { $0.id == meetingID }, "the meeting goes with its chat")

    // An Enterprise chat: the meeting is locked the same, and only AIs of its organization meet.
    var school = Account(id: "pick-school", provider: .claude, name: "Claude (Uni)"); school.school = true
    model.accounts = [school, codex, gemini]
    let locked = Discussion(model: model)
    let lock = Enterprise.organizations([school]).first!
    locked.configure { $0.mode = 0 }
    locked.change(locked.currentID) { $0.enterpriseLock = lock; $0.turns = [ChatTurn(question: "earlier")] }
    locked.toggleMember(school.id); locked.toggleMember(codex.id); locked.toggleMember(gemini.id)
    var lockedAsked: Set<String> = []
    locked.fakeModels.onWorkspace = { account, prompt, _, _, _ in
        lockedAsked.insert(account.id)
        if prompt.contains("[MEETING RESULT]") { return .success("결론: 됐어.") }
        if prompt.contains("[MODE3 MODERATION]") { return .success(#"{"action":"finish","reason":"enough","board":""}"#) }
        return .success("TL;DR: ok\n\nok")
    }
    expect(locked.routeChoices == [.all, .meeting], "a plain chat's chip offers everyone's views and a meeting")
    locked.draft = "/meet 정리해줘"; locked.send()
    let deadline = Date().addingTimeInterval(30)
    while Date() < deadline && (locked.anyRunning || locked.current.turns.last?.final == nil) { RunLoop.main.run(until: Date().addingTimeInterval(0.03)) }
    let lockedMeeting = locked.conversations.first { $0.id == locked.current.turns.last?.meetingRoom }
    expect(lockedMeeting?.enterpriseLock == lock && lockedAsked == [school.id] && locked.current.turns.last?.final == "결론: 됐어.",
           "Enterprise: the meeting keeps the lock and only the organization's AI meets")
    print("PASS: picked way (chip, slash, @ with work) and meetings (hidden chat, chat's context, result back, lock kept, deleted with the chat)")
}

// Members left automatic: a meeting (picked or asked for in words) gets two to four cloud AIs, two of a kind too.
func testAutoMeeting() {
    expect(Route.asksMeeting("이거 회의해줘") && Route.asksMeeting("다 같이 미팅 좀 해봐") && Route.asksMeeting("Let's hold a meeting on it")
           && !Route.asksMeeting("오늘 미팅 노트 정리해줘") && !Route.asksMeeting("회의록 봐줘") && !Route.asksMeeting("어제 회의했던 거 알려줘")
           && !Route.asksMeeting("> 회의해줘\n이건 인용이야"), "asking for a meeting in words: only an order to the AIs")
    let c1 = Account(id: "auto-c1", provider: .claude, name: "C1"), x1 = Account(id: "auto-x1", provider: .codex, name: "X1")
    let g = Account(id: "auto-g", provider: .gemini, name: "G"), c2 = Account(id: "auto-c2", provider: .claude, name: "C2")
    // Illuminati (the models on this Mac as one AI) meets like the others while a model fits in memory, after one of each
    // cloud kind.
    let x2 = Account(id: "auto-x2", provider: .codex, name: "X2"), local = Illuminati.account
    let keptModels = Illuminati.models
    // Only a small model: no seat of its own (it meets when named).
    Illuminati.save([Illuminati.Spec(id: "auto-small", model: "tiny:2b", title: "Tiny", sizeGB: 1.5)])
    Illuminati.roomForTests = Illuminati.Room(total: 64, used: 10, freeable: 0)
    defer { Illuminati.save(keptModels); Illuminati.roomForTests = nil }
    let all = [c1, x1, g, c2, x2, local]
    expect(!MeetingRun.autoTeam(all, usage: [:]) { _ in true }.contains(where: Illuminati.isIt), "auto team: a small model alone takes no seat")
    Illuminati.save([Illuminati.Spec(id: "auto-mid", model: "mid:8b", title: "Mid", sizeGB: 5)])
    expect(MeetingRun.autoTeam(all, usage: [:]) { _ in true }.map(\.id) == [c1.id, x1.id, g.id, local.id],
           "auto team: one of each kind first (Illuminati after the cloud kinds), then a second account, four at most")
    expect(MeetingRun.autoTeam([c1, local], usage: [:]) { _ in true }.map(\.id) == [c1.id, local.id], "auto team: whoever can come")
    expect(MeetingRun.autoTeam(all, usage: [:]) { $0.id != x1.id && $0.id != c2.id }.map(\.id) == [c1.id, g.id, x2.id, local.id], "auto team: only AIs allowed in the chat")
    expect(MeetingRun.autoTeam(all, usage: [:], picks: [x1.id: false, g.id: false, c2.id: false]) { _ in true }.map(\.id) == [c1.id, x2.id, local.id],
           "auto team: AIs switched off in Settings are left out, the others keep the default")
    expect(MeetingRun.autoTeam(all, usage: [:], picks: [local.id: false]) { _ in true }.map(\.id) == [c1.id, x1.id, g.id, c2.id],
           "auto team: Illuminati switched off is left out")
    expect(MeetingRun.autoTeam(all, usage: [:]) { $0.provider != .ollama }.map(\.id) == [c1.id, x1.id, g.id, c2.id],
           "auto team: Illuminati only while it is allowed (local models on)")
    expect(MeetingRun.autoTeam(all, usage: [:], picks: Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0.id == local.id) })) { _ in true }.map(\.id) == [local.id],
           "auto team: only Illuminati")
    Illuminati.roomForTests = Illuminati.Room(total: 8, used: 7.5, freeable: 0)
    expect(MeetingRun.autoTeam([c1, local], usage: [:]) { _ in true }.map(\.id) == [c1.id], "auto team: no model fits in memory, no seat for Illuminati")
    Illuminati.roomForTests = Illuminati.Room(total: 64, used: 10, freeable: 0)
    expect(MeetingRun.autoTeam(all, usage: [:], picks: Dictionary(uniqueKeysWithValues: all.map { ($0.id, false) })) { _ in true }.isEmpty,
           "auto team: everyone switched off, nobody")
    var signedOut = AIUsage(name: "X1"); signedOut.needsLogin = true
    expect(MeetingRun.autoTeam([c1, x1], usage: [x1.id: signedOut], picks: [c1.id: false]) { _ in true }.isEmpty,
           "auto team: the picked AI signed out, nobody else is called")
    let keys = DebateRun.speakerKeys([c1, x1, c2])
    expect(keys == [c1.id: "claude1", x1.id: "codex", c2.id: "claude2"], "speaker keys: numbered when two of a kind meet: \(keys)")
    expect(DebateDecision.parse(#"{"action":"speak","speaker":"Claude2","focus":"x"}"#, team: [c1, x1, c2])?.speaker == "claude2"
           && DebateDecision.parse(#"{"action":"speak","speaker":"claude","focus":"x"}"#, team: [c1, x1, c2]) == nil,
           "two of a kind: the moderator names one by its key")
    expect(DebateRun.leastSpoken([c1], spoken: [:], last: c1.id).id == c1.id
           && DebateRun.leastSpoken([c1, c2], spoken: [c1.id: 1, c2.id: 1], last: c1.id).id == c2.id, "least spoken: by account, never none")

    let model = AppModel()
    model.accounts = all
    model.autoTeamPicks = [local.id: false]   // the cloud AIs' meetings below; Illuminati's seat is checked above
    let chat = Discussion(model: model)
    chat.configure { $0.mode = 0 }
    var asked: [String] = [], moderations = 0
    chat.fakeModels.onWorkspace = { account, prompt, _, _, _ in recording {
        asked.append(account.id)
        if prompt.contains("[MEETING RESULT]") { return .success("결론: 둘 다 괜찮아.") }
        if prompt.contains("[MODE3 MODERATION]") {
            moderations += 1
            return .success(moderations == 1 ? #"{"action":"speak","speaker":"claude2","focus":"check it"}"# : #"{"action":"finish","reason":"enough"}"#)
        }
        return .success("TL;DR: \(account.name)\n\n\(account.name) view.")
    } }
    expect(chat.picks.memberIDs.isEmpty, "the members are automatic")
    // Waits for the answer (at most 60 s). One that does not end fails here by name: the checks after it read what the
    // fake AIs write on their own threads.
    func hold(_ chat: Discussion, _ text: String) -> ChatTurn? {
        chat.draft = text; chat.send()
        let deadline = Date().addingTimeInterval(60)
        func ended() -> Bool { !chat.anyRunning && (chat.current.turns.last?.final != nil || chat.current.turns.last?.error != nil) }
        while Date() < deadline && !ended() { RunLoop.main.run(until: Date().addingTimeInterval(0.03)) }
        expect(ended(), "\(text): answered within 60 s")
        return chat.current.turns.last
    }
    let turn = hold(chat, "이 구조로 갈지 회의해줘")
    let meeting = chat.conversations.first { $0.id == turn?.meetingRoom }
    let speeches = meeting?.turns.first?.entries.filter { !$0.failed } ?? []
    expect(turn?.meetingRoom != nil && turn?.final == "결론: 둘 다 괜찮아." && Set(asked) == [c1.id, x1.id, g.id, c2.id]
           && speeches.count == 5 && speeches.last?.speaker == chat.label(c2),
           "auto members: asked in words, four AIs meet (two Claude accounts apart) and the second Claude speaks when named: \(speeches.map(\.speaker))")
    // Several views asked for in words, in a plain chat: as many as asked, read only; a bare opinion question is one answer.
    expect(Route.askedViewers("2명 의견 들려줘") == 2 && Route.askedViewers("셋이 각자 생각 말해봐") == 3 && Route.askedViewers("2~3명 의견 줘") == 3
           && Route.askedViewers("다들 의견 줘") == MeetingRun.most && Route.askedViewers("What do two of you think?") == 2
           && Route.askedViewers("너희 생각은 어때?") == MeetingRun.most && Route.askedViewers("네 명이 얘기해봐") == 4,
           "asking several AIs for views: the number asked, or as many as can come")
    expect(Route.askedViewers("이거 어떻게 생각해?") == nil && Route.askedViewers("다들 이렇게 측정하던데 맞아?") == nil
           && Route.askedViewers("네 생각은 어때?") == nil && Route.askedViewers("저자 두 명이 쓴 논문 요약해줘") == nil
           && Route.askedViewers("> 2명 의견 줘\n이건 인용이야") == nil, "not several AIs: one AI asked, people, numbers of other things, quotes")
    var viewAsked: [(String, String)] = []
    let views = Discussion(model: model)
    views.configure { $0.mode = 0 }
    views.fakeModels.onWorkspace = { account, prompt, _, _, _ in
        if prompt.contains("[VIEWS SUMMARY]") { return .success("요약.") }   // the digest: testOpinionDigest
        recording { viewAsked.append((account.id, prompt)) }
        return .success("\(account.name) view.")
    }
    let two = hold(views, "2명 의견 들려줘: A냐 B냐")
    expect(two?.routeChoice == .all && two?.meetingRoom == nil && Set(viewAsked.map(\.0)).count == 2
           && viewAsked.allSatisfy { $0.1.contains("[Opinion mode]") && !$0.1.contains("linked to the project") },
           "plain chat, 2명 의견: two AIs give views: \(viewAsked.map(\.0)) \(String(describing: two?.error))")
    viewAsked = []
    let single = hold(views, "이거 어떻게 생각해?")
    expect(single?.routeChoice != .all && viewAsked.count == 1, "plain chat, a bare opinion question: one answer: \(viewAsked.map(\.0))")
    viewAsked = []
    let everyone = hold(views, "/all 어때?")
    expect(everyone?.routeChoice == .all && Set(viewAsked.map(\.0)) == [c1.id, x1.id, g.id, c2.id],
           "plain chat, /all: up to four AIs, no local model: \(viewAsked.map(\.0))")
    // Picked in Settings → Chat: only a local model, so it answers alone; nobody picked, no answer.
    model.autoTeamPicks = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0.id == local.id) })
    viewAsked = []
    let localOnly = hold(views, "2명 의견 들려줘: A냐 B냐")
    expect(localOnly?.error == nil && viewAsked.map(\.0) == [local.id], "views: the one AI picked answers alone: \(viewAsked.map(\.0))")
    model.autoTeamPicks = Dictionary(uniqueKeysWithValues: all.map { ($0.id, false) })
    viewAsked = []
    let nobody = hold(views, "2명 의견 들려줘: A냐 B냐")
    expect(nobody?.error?.contains("자동으로 부르기") == true || nobody?.error?.contains("Picked automatically") == true, "views: nobody picked, a note")
    expect(viewAsked.isEmpty, "views: nobody picked, no AI called: \(viewAsked.map(\.0))")
    model.autoTeamPicks = [local.id: false]

    // One member checked by hand: that one meets, no AI the user did not pick.
    let one = Discussion(model: model)
    one.configure { $0.mode = 0 }
    one.toggleMember(x1.id)
    var oneAsked: Set<String> = []
    one.fakeModels.onWorkspace = { account, prompt, _, _, _ in
        _ = recording { oneAsked.insert(account.id) }
        if prompt.contains("[MEETING RESULT]") { return .success("결론: 혼자.") }
        if prompt.contains("[MODE3 MODERATION]") { return .success(#"{"action":"finish","reason":"enough"}"#) }
        return .success("TL;DR: ok\n\nok")
    }
    let alone = hold(one, "/meet 정리해줘")
    expect(alone?.meetingRoom != nil && oneAsked == [x1.id], "one member checked: only that member meets: \(oneAsked)")

    // A model on this Mac checked by hand (or called with @) meets like any AI, though Settings leaves it out of
    // automatic picks; it is told it has no web search. With Ollama off it is left out.
    let wasLocal = model.localEnabled
    model.localEnabled = true
    model.autoTeamPicks = [local.id: false]
    var localAsked: [String: String] = [:]
    func localChat() -> Discussion {
        let chat = Discussion(model: model)
        chat.configure { $0.mode = 0 }
        chat.fakeModels.onWorkspace = { account, prompt, _, _, _ in
            if prompt.contains("[MEETING RESULT]") { return .success("결론: 같이.") }
            if prompt.contains("[MODE3 MODERATION]") { return .success(#"{"action":"finish","reason":"enough"}"#) }
            recording { localAsked[account.id] = prompt }
            return .success("TL;DR: ok\n\nok")
        }
        return chat
    }
    let checked = localChat()
    checked.toggleMember(c1.id); checked.toggleMember(local.id)
    let localMeeting = hold(checked, "/meet 정리해줘")
    expect(localMeeting?.meetingRoom != nil && Set(localAsked.keys) == [c1.id, local.id],
           "a local model checked by hand meets though switched off for automatic picks: \(localAsked.keys)")
    expect(localAsked[local.id]?.contains("You cannot search the web") == true && localAsked[local.id]?.contains("and search the web") == false
           && localAsked[c1.id]?.contains("You can search the web") == true, "a local model is told it has no web search, the others keep it")
    expect(DebateRun.searchNote([]).contains("can search the web, so") && DebateRun.searchNote(["gemma"]).contains("except gemma (no web search)"),
           "the moderator knows which AI cannot search")
    localAsked = [:]
    let called = localChat()
    _ = hold(called, "@젬마 @클로드 회의해줘")
    expect(localAsked.keys.contains(local.id), "a local model called with @ meets: \(localAsked.keys)")
    expect(checked.meetingMembers(room: checked.currentID, mentioned: [local.id], fallback: []).map(\.id) == [local.id],
           "a local model named for a meeting is a member")
    model.localEnabled = false
    expect(checked.meetingMembers(room: checked.currentID, mentioned: [local.id, c1.id], fallback: []).map(\.id) == [c1.id],
           "Ollama off: the local model is left out of a meeting")
    model.localEnabled = wasLocal
    model.autoTeamPicks = [:]

    // Only Gemini accounts can come (they never answer a plain chat alone): the meeting still starts.
    let g2 = Account(id: "auto-g2", provider: .gemini, name: "G2")
    let geminiModel = AppModel()
    geminiModel.accounts = [g, g2]
    let geminis = Discussion(model: geminiModel)
    geminis.configure { $0.mode = 0 }
    var geminiAsked: Set<String> = []
    geminis.fakeModels.onWorkspace = { account, prompt, _, _, _ in
        _ = recording { geminiAsked.insert(account.id) }
        if prompt.contains("[MEETING RESULT]") { return .success("결론: 제미나이 둘.") }
        if prompt.contains("[MODE3 MODERATION]") { return .success(#"{"action":"finish","reason":"enough"}"#) }
        return .success("TL;DR: ok\n\nok")
    }
    let pair = hold(geminis, "/meet 정리해줘")
    expect(pair?.final == "결론: 제미나이 둘." && geminiAsked == [g.id, g2.id], "Gemini only: two Gemini accounts meet: \(String(describing: pair?.error))")
    print("PASS: automatic meeting members (two to four, two of a kind, asked in words, one checked member kept, Gemini only)")
}

// A documents project: a plain folder (no Git) of papers, slides and figures, worked on like a project with a backup.
func testDocumentsProject() {
    let base = URL(fileURLWithPath: AccountStore.home).appendingPathComponent("documents-fixture-" + UUID().uuidString)
    let paper = base.appendingPathComponent("Lamb Wave Paper"), repo = base.appendingPathComponent("code")
    try! FileManager.default.createDirectory(at: paper.appendingPathComponent("figures"), withIntermediateDirectories: true)
    try! FileManager.default.createDirectory(at: repo.appendingPathComponent("docs"), withIntermediateDirectories: true)
    _ = try! ProjectProcess.git(["init", "-b", "main"], root: repo.path)   // Git without origin
    try! "\\section{Results}\nThe velocity is 3.2 km/s.\n".write(to: paper.appendingPathComponent("main.tex"), atomically: true, encoding: .utf8)
    try! Data([0x50, 0x4b, 3, 4]).write(to: paper.appendingPathComponent("talk.pptx"))

    // Linking: a plain folder yes; a Git folder (also one without origin, or a folder inside it) or a top folder no.
    let project = try! ProjectProcess.documents(paper.path)
    expect(project.isDocuments && project.root == paper.resolvingSymlinksInPath().path && project.common == project.root && project.remoteURL.isEmpty,
           "a plain folder links as a documents project")
    expect((try? ProjectProcess.documents(repo.path)) == nil && (try? ProjectProcess.documents(repo.appendingPathComponent("docs").path)) == nil,
           "a Git folder (no origin) or a folder inside one is not a documents project")
    expect((try? ProjectProcess.inspect(repo.path)) == nil && ProjectProcess.isGitWorkTree(repo.path) && !ProjectProcess.isGitWorkTree(paper.path),
           "a Git folder without origin is told apart from a folder without Git")
    expect((try? ProjectProcess.documents(NSHomeDirectory())) == nil && (try? ProjectProcess.documents("/")) == nil && (try? ProjectProcess.documents(base.appendingPathComponent("missing").path)) == nil,
           "home, / and missing folders are refused")
    expect(project.protectedPaths == [project.root + "/.git"] && ProjectBinding(root: "/r", common: "/r/.git", remote: "origin", remoteURL: "").protectedPaths == ["/r/.git", "/r/.git"],
           "the sandbox protects only .git in a documents project, not the whole folder")
    // Saved chats and TODO lists from before have no kind: they stay Git projects.
    let old = try? JSONDecoder().decode(ProjectBinding.self, from: Data(#"{"root":"/r","common":"/r/.git","remote":"origin","remoteURL":"u"}"#.utf8))
    let again = try? JSONDecoder().decode(ProjectBinding.self, from: JSONEncoder().encode(project))
    expect(old != nil && old?.kind == nil && old?.isDocuments == false && again == project, "older project bindings still load; documents round-trip")

    // One writer per documents folder, also for a folder inside it.
    let binding = WorkspaceBinding(roots: [WorkspaceRoot(path: project.root, directory: true, writable: true)], project: project)
    let lease = try! ProjectWork.acquire(binding)
    expect(lease.first == project.root && ProjectWork.isHeld(project.root) && ProjectWork.isHeld(project.root + "/figures"), "the documents folder is locked while one AI writes")
    do { _ = try ProjectWork.acquire(binding); expect(false, "a second writer is refused") } catch { expect(ProjectWork.isBusy(error.localizedDescription), "a busy documents project is told apart") }
    let inner = try! ProjectProcess.documents(paper.appendingPathComponent("figures").path)
    do { _ = try ProjectWork.acquire(WorkspaceBinding(roots: [WorkspaceRoot(path: inner.root, directory: true, writable: true)], project: inner)); expect(false, "a nested documents project is refused") } catch {}
    // Other writers of the same files: a plain chat with the folder linked ("Link folder"), or a Git repository inside it.
    let plainChat = WorkspaceBinding(roots: [WorkspaceRoot(path: project.root + "/figures", directory: true, writable: true)], level: .execute)
    do { _ = try ProjectWork.acquire(plainChat); expect(false, "a plain chat cannot write inside a documents project being worked on") } catch { expect(ProjectWork.isBusy(error.localizedDescription), "told as busy") }
    let nested = paper.appendingPathComponent("analysis")
    try! FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
    _ = try! ProjectProcess.git(["init", "-b", "main"], root: nested.path)
    do { _ = try ProjectWork.acquire(WorkspaceBinding(roots: [WorkspaceRoot(path: nested.path, directory: true, writable: true)], level: .execute)); expect(false, "a Git repository inside the documents folder is refused") } catch {}
    ProjectWork.release(lease)
    expect(!ProjectWork.isHeld(project.root), "released after the answer")
    try! FileManager.default.removeItem(at: nested)
    // The other way round: while a plain chat writes inside, the documents project waits; plain chats still share a folder.
    let plainLease = try! ProjectWork.acquire(plainChat), plainLease2 = try! ProjectWork.acquire(plainChat)
    expect(ProjectWork.isHeld(project.root), "a plain chat writing inside counts as busy for the TODO board")
    do { _ = try ProjectWork.acquire(binding); expect(false, "a documents project waits for a plain chat writing inside it") } catch {}
    ProjectWork.release(plainLease); ProjectWork.release(plainLease2)
    expect(!ProjectWork.isHeld(project.root), "plain chat locks are released")
    // Another app instance writing below the folder (it holds the shared lock file of every folder above it).
    func lockFile(_ path: String) -> String {
        URL(fileURLWithPath: AccountStore.supportDir).appendingPathComponent("project-locks/" + SHA256.hash(data: Data(path.utf8)).map { String(format: "%02x", $0) }.joined()).path
    }
    let other = open(lockFile(project.root), O_CREAT | O_RDWR, S_IRUSR | S_IWUSR)
    expect(other >= 0 && flock(other, LOCK_SH | LOCK_NB) == 0, "fixture holds another instance's lock")
    do { _ = try ProjectWork.acquire(binding); expect(false, "a writer below in another app instance is seen") } catch {}
    close(other)
    let free = try! ProjectWork.acquire(binding)
    expect(free.first == project.root, "free again once the other instance is done")
    let parent = open(lockFile(base.resolvingSymlinksInPath().path), O_CREAT | O_RDWR, S_IRUSR | S_IWUSR)
    expect(flock(parent, LOCK_EX | LOCK_NB) != 0, "another instance cannot take a folder above it alone")
    close(parent)
    ProjectWork.release(free)

    // No Git tools; project_run stays. The checkpoint says there is no Git.
    let run = ProjectRun(room: UUID(), binding: project, token: DebateCancellation())
    ProjectWork.register(run); run.nextAttempt()
    let context = ToolContext(room: run.room, roots: binding.roots, projectRun: run.id, projectGeneration: run.generation)
    expect(GitLink.shared.tools(context: context).compactMap { $0["name"] as? String } == ["project_run"], "a documents project offers project_run only")
    expect(GitLink.shared.call("git_status", [:], context: context)["isError"] as? Bool == true && GitLink.shared.call("git_commit", ["message": "m", "paths": ["main.tex"]], context: context)["isError"] as? Bool == true,
           "git tools are refused in a documents project")
    expect(run.checkpoint("x").contains("No Git") && !run.checkpoint("x").contains("HEAD:"), "the checkpoint has no Git state")
    ProjectWork.finish(run)

    // Work in a chat: Claude edits, ChatGPT reviews against the backup copy, the instruction is the documents one, Undo works.
    let claude = Account(id: "docs-claude", provider: .claude, name: "C"), codex = Account(id: "docs-codex", provider: .codex, name: "G")
    let model = AppModel(); model.accounts = [claude, codex]
    let chat = Discussion(model: model)
    chat.configure { $0.mode = 0; $0.leadID = claude.id }
    chat.toggleMember(claude.id); chat.toggleMember(codex.id)
    chat.change(chat.currentID) { $0.workspace = binding }
    chat.routeJudge = { _ in (.work, "Judge") }
    var prompts: [String] = [], reviews: [String] = [], reviewRoots: [[WorkspaceRoot]] = []
    chat.fakeModels.onWorkspace = { account, prompt, view, _, _ in
        if account.id == codex.id { reviews.append(prompt); reviewRoots.append(view.roots); return .success("No issues") }
        prompts.append(prompt)
        try! "\\section{Results}\nThe phase velocity is 3.2 km/s.\n".write(to: paper.appendingPathComponent("main.tex"), atomically: true, encoding: .utf8)
        try! "new figure".write(to: paper.appendingPathComponent("figures/fig1.svg"), atomically: true, encoding: .utf8)
        return .success("Edited the Results paragraph.")
    }
    chat.draft = "Results 문단 다듬어 줘"; chat.send()
    let deadline = Date().addingTimeInterval(30)
    while Date() < deadline && (chat.anyRunning || chat.current.turns.last?.final == nil) { RunLoop.main.run(until: Date().addingTimeInterval(0.03)) }
    let prompt = prompts.first ?? ""
    expect(prompt.contains("[Documents project]") && prompt.contains("Never invent references") && prompt.contains("linked documents project (no Git)")
           && !prompt.contains("Start with git_status") && !prompt.contains("git_push"), "the documents instruction replaces the Git one")
    let review = reviews.first ?? ""
    expect(review.hasPrefix("[REVIEW]") && review.contains("documents project") && review.contains("modified: main.tex") && review.contains("added: figures/fig1.svg")
           && review.contains("+The phase velocity is 3.2 km/s.") && review.contains("-The velocity is 3.2 km/s.") && !review.contains("talk.pptx"),
           "the review lists this answer's changes with a text diff against the backup")
    let turn = chat.current.turns.last
    expect(reviewRoots.first?.contains { $0.path.contains("workspace-backups") } == true, "the reviewer may read the backup copy")
    let wantChanges = [paper.appendingPathComponent("figures/fig1.svg").resolvingSymlinksInPath().path, paper.appendingPathComponent("main.tex").resolvingSymlinksInPath().path].sorted()
    let gotChanges = turn?.workspaceChanges?.map(\.path).sorted()
    // On failure: what was expected and seen, whether the run had ended, and what the backup folder held.
    func backupState() -> String {
        guard let path = turn?.backupPath else { return "no backupPath" }
        let files = (FileManager.default.enumerator(atPath: path)?.allObjects as? [String] ?? []).sorted()
        return path + " [" + files.joined(separator: ", ") + "]"
    }
    expect(gotChanges == wantChanges && turn?.backupPath != nil && turn?.projectCommitted == false,
           "the changes are listed with a backup: want \(wantChanges), got \(String(describing: gotChanges)), committed \(String(describing: turn?.projectCommitted)), running \(chat.anyRunning), final \(turn?.final != nil), backup \(backupState())")
    if let turn { chat.undoWorkspace(turn) }
    let until = Date().addingTimeInterval(10)
    while Date() < until && chat.current.turns.last?.undone != true { RunLoop.main.run(until: Date().addingTimeInterval(0.03)) }
    expect((try? String(contentsOf: paper.appendingPathComponent("main.tex"), encoding: .utf8)) == "\\section{Results}\nThe velocity is 3.2 km/s.\n"
           && !FileManager.default.fileExists(atPath: paper.appendingPathComponent("figures/fig1.svg").path), "Undo puts the folder back")

    // TODO text for documents: no commit/push, no git status.
    var item = TodoItem(listID: UUID(), title: "Fig. 2 다시 그리기"); item.interrupted = true
    expect(!TodoScheduler.instruction(item, documents: true).contains("commit and push") && TodoScheduler.instruction(item).contains("commit and push")
           && !TodoScheduler.question(item, documents: true).contains("git status"), "a documents TODO is not told to commit or check git status")

    // create_project kind documents: a folder name with spaces, no Git.
    let savedHome = ProjectCreator.home
    ProjectCreator.home = AccountStore.home
    defer { ProjectCreator.home = savedHome }
    let folder = try! ProjectCreator.documentsFolder(name: "Poster 2026", location: base.path)
    let made = try! ProjectCreator.createDocuments(folder)
    expect(made.isDocuments && !FileManager.default.fileExists(atPath: folder + "/.git") && (try? ProjectCreator.documentsFolder(name: "../x", location: base.path)) == nil,
           "a new documents project is a plain folder")
    // Folderless projects retain their identity without exposing an internal root.
    let empty = try! ProjectCreator.createFolderless(name: "빈 프로젝트")
    let empty2 = try! ProjectCreator.createFolderless(name: "빈 프로젝트")
    let decoded = try! JSONDecoder().decode(ProjectBinding.self, from: JSONEncoder().encode(empty))
    expect(empty.isFolderless && empty.isDocuments && empty.linkedRoots.isEmpty
           && empty.root != empty2.root && decoded == empty
           && (try? ProjectProcess.current(empty)) == empty,
           "folderless projects are distinct, persist and validate without linked folders")
    let folderlessPrompt = SoloRun.composeInstruction(name: "AI", provider: .codex, folders: "", fullAccess: false, picture: "", helper: "", project: SoloRun.ProjectPart(root: empty.root, fullAuto: false, rules: "", folderless: true, documents: true))
    expect(folderlessPrompt.contains("[Folderless project]") && !folderlessPrompt.contains(empty.root),
           "folderless instructions do not expose an internal directory as a linked folder")
    let workspace = SidebarProjects.moved(nil, to: empty)
    expect(workspace.roots.isEmpty && workspace.project == empty,
           "moving into a folderless project does not link its internal directory")
    let key = SidebarProjects.key(empty)
    expect(SidebarProjects.pickerName((name: "빈 프로젝트", binding: empty), among: [], board: key) == "빈 프로젝트",
           "the project picker shows the name instead of the internal UUID")
    try! ProjectInfoStore.shared.addFolders([base], to: key)
    expect(ProjectInfoStore.shared.activeFolders(key).count == 1, "folders can be added later")
    try! ProjectInfoStore.shared.removeFolder(base.resolvingSymlinksInPath().path, from: key)
    expect(ProjectInfoStore.shared.activeFolders(key).isEmpty && SidebarProjects.key(decoded) == key,
           "removing the last folder preserves project identity")
    let emptyRoom = chat.addProjectChat(empty, title: "Folderless", open: true)
    expect(chat.current.workspace?.roots.isEmpty == true, "a new folderless chat starts with no linked roots")
    let artifact = ChatFolders.folder(emptyRoom).appendingPathComponent("result.md")
    prompts = []; reviews = []
    chat.fakeModels.onWorkspace = { account, prompt, view, _, _ in
        expect(!view.roots.contains { $0.path == empty.root }, "internal workspace is not an allowed root")
        if account.id == codex.id { reviews.append(prompt); return .success("No issues") }
        prompts.append(prompt)
        try! "Folderless result".write(to: artifact, atomically: true, encoding: .utf8)
        return .success("Saved result.md")
    }
    chat.configure { $0.mode = 0; $0.leadID = claude.id; $0.memberIDs = [claude.id, codex.id] }
    chat.draft = "Save a result in the chat folder"; chat.send()
    let emptyDeadline = Date().addingTimeInterval(30)
    while Date() < emptyDeadline && (chat.anyRunning || chat.current.turns.last?.final == nil) { RunLoop.main.run(until: Date().addingTimeInterval(0.03)) }
    expect(prompts.first?.contains("[Folderless project]") == true && FileManager.default.fileExists(atPath: artifact.path),
           "a folderless project executes and saves artifacts in the chat folder")
    expect(reviews.first?.contains("added: result.md") == true, "folderless artifacts are reviewed against the chat backup")
    if let resultTurn = chat.current.turns.last { chat.undoWorkspace(resultTurn) }
    let undoDeadline = Date().addingTimeInterval(10)
    while Date() < undoDeadline && chat.current.turns.last?.undone != true { RunLoop.main.run(until: Date().addingTimeInterval(0.03)) }
    expect(!FileManager.default.fileExists(atPath: artifact.path), "Undo removes a new folderless artifact")
    print("PASS: documents project (plain folder, not Git, one writer per folder, no git tools, documents instruction, review against the backup, Undo, TODO text, create, empty project)")
}

// Disconnecting a project's work folder: a folderless project with the same key keeps the chats, TODO lists, name,
// shared folders, links, pin and tab; every worktree root leaves the chats; the folder on disk stays.
func testDisconnectProjectFolder() {
    let base = URL(fileURLWithPath: AccountStore.home).appendingPathComponent("disconnect-fixture-" + UUID().uuidString)
    let main = base.appendingPathComponent("repo"), tree = base.appendingPathComponent("repo-wt"), shared = base.appendingPathComponent("refs"), other = base.appendingPathComponent("other")
    for url in [main, tree, shared, other] { try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
    try! "keep".write(to: main.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
    let common = main.path + "/.git"
    let first = ProjectBinding(root: main.path, common: common, remote: "origin", remoteURL: "https://github.com/x/repo.git")
    let second = ProjectBinding(root: tree.path, common: common, remote: "origin", remoteURL: "https://github.com/x/repo.git")
    let key = SidebarProjects.key(first)
    let savedTodos = TodoStore.shared
    let todos = TodoStore(url: URL(fileURLWithPath: AccountStore.home).appendingPathComponent("disconnect-todos-\(UUID().uuidString).json"))
    TodoStore.shared = todos
    defer { TodoStore.shared = savedTodos }
    let item = try! todos.add(title: "later", project: first, projectName: "repo")
    try! ProjectInfoStore.shared.addFolders([shared], to: key)
    try! ProjectInfoStore.shared.addLink(title: "Docs", url: "https://example.com", to: key)
    if !SidebarFold.shared.isPinned(key) { SidebarFold.shared.togglePin(key) }

    let chat = Discussion(model: AppModel())
    let a = chat.addProjectChat(first, title: "A", open: false), b = chat.addProjectChat(second, title: "B", open: false)
    chat.change(a) { $0.workspace?.roots.append(WorkspaceRoot(path: other.path, directory: true)); $0.workspace?.projectRunID = UUID() }
    let loose = chat.addProjectChat(ProjectBinding(root: other.path, common: other.path, remote: "", remoteURL: "", kind: ProjectBinding.documentsKind), title: "Other", open: false)
    expect(Set(chat.projectRoots(key)) == [main.path, tree.path] && chat.disconnectRefusal(key) == nil, "a linked project can be disconnected")

    // Refused while a chat of it answers or a TODO of it runs.
    chat.runningRooms.insert(b)
    expect(chat.disconnectRefusal(key) != nil && (try? chat.disconnectFolder(key, name: "repo")) == nil, "refused while a chat of the project answers")
    chat.runningRooms.remove(b)
    try! todos.change(item.id) { $0.state = .running }
    expect(chat.disconnectRefusal(key) != nil, "refused while a TODO of the project runs")
    try! todos.change(item.id) { $0.state = .ready }

    let note = ProjectMemoryNote(kind: .decision, text: "Disconnect keeps this note")
    if case .saved = ProjectMemoryStore.shared.add(note, project: key) {} else { expect(false, "a memory note is saved before disconnecting") }
    chat.boardProject = key
    let project = try! chat.disconnectFolder(key, name: "repo", keepReadOnly: false)
    let new = SidebarProjects.key(project)
    let chatA = chat.conversation(a), chatB = chat.conversation(b)
    expect(project.isFolderless && new == key && project.id == key && (try? ProjectProcess.current(project)) == project, "the project becomes a valid folderless one that keeps its key as its id")
    expect(chatA.workspace?.project == project && chatB.workspace?.project == project
           && chatA.workspace?.roots.map(\.path) == [other.path] && chatB.workspace?.roots.isEmpty == true && chatA.workspace?.projectRunID == nil,
           "every worktree root leaves the chats; other linked folders stay")
    expect(chat.conversation(loose).workspace?.project?.root == other.path, "another project's chat is untouched")
    expect(todos.current.lists.first { $0.id == item.listID }?.project == project, "the TODO list moves to the folderless project")
    let info = ProjectInfoStore.shared.info(new)
    expect(info.name == "repo" && info.folders.map(\.path) == [shared.resolvingSymlinksInPath().path] && info.links.map(\.title) == ["Docs"]
           , "name, shared folders and links stay under the key")
    expect(SidebarFold.shared.isPinned(new) && chat.boardProject == new,
           "pin and open board follow the project")
    // Project info opens its TODOs tab by itself. Only closing the tab records a dismissal.
    let oldKeySetting = UserDefaults.app.object(forKey: "sidebar.todoPanelClosed")
    UserDefaults.app.set(true, forKey: "sidebar.todoPanelClosed")
    defer { UserDefaults.app.set(oldKeySetting, forKey: "sidebar.todoPanelClosed") }
    func showsTodo() -> Bool { ChatPanelVisibility.todoProject(chat) != nil && RightPanel.tabs(chat).contains(.todos) }
    func front() -> PanelTab? { RightPanel.front(chat, in: RightPanel.tabs(chat)) }
    chat.openBoard(project: new)
    expect(chat.navigation.boardTab == .info && showsTodo() && front() == .todos, "Project info opens its TODOs tab in front, ignoring the old global preference")
    chat.navigation.inboxShown = true
    expect(showsTodo() && front() == .inbox && RightPanel.tabs(chat) == [.todos, .inbox], "the inbox opens beside the TODOs, in front")
    chat.showTodoPanel(true)
    expect(showsTodo() && chat.navigation.inboxShown && front() == .todos, "the TODO button brings its tab back to the front and leaves the inbox open")
    chat.closeTab(.todos)
    expect(!showsTodo() && front() == .inbox, "closing the tab shows the one before it")
    chat.navigation.inboxShown = false
    chat.openBoard(project: new)
    expect(!showsTodo(), "a closed TODOs tab stays closed in the same project")
    chat.showTodoPanel(true)
    expect(showsTodo(), "opening by hand overrides a dismissed TODOs tab")
    let otherProject = SidebarProjects.key(chat.conversation(loose).workspace!.project!)
    chat.openBoard(project: otherProject); chat.openBoard(project: new)
    expect(!chat.navigation.todoPanelOpened && showsTodo(), "opened again by hand, the tab opens by itself again too")
    chat.openBoard(project: otherProject)
    expect(!chat.navigation.todoPanelOpened && showsTodo(), "dismissing one project's tab leaves the next project's automatic tab enabled")
    chat.openBoard(project: new, tab: .todo)
    expect(chat.navigation.boardTab == .todo && !showsTodo(), "a TODO without a chat opens the whole board without a TODOs tab")
    checkNotesPanel()
    let grouped = SidebarProjects.group(chat.listedConversations, todo: todos.current, pinned: [], names: ProjectInfoStore.shared.names).projects
    expect(grouped.filter { $0.id == new }.count == 1 && grouped.first { $0.id == new }?.bindings.allSatisfy(\.isFolderless) == true && grouped.first { $0.id == new }?.name == "repo",
           "the sidebar shows one folderless project under its old name")
    expect(FileManager.default.fileExists(atPath: main.appendingPathComponent("a.txt").path), "the folder on disk stays")
    expect(chat.disconnectRefusal(new) != nil, "a folderless project has nothing to disconnect")
    expect(ProjectMemoryStore.shared.notes(new).map(\.text) == ["Disconnect keeps this note"], "project memory stays with the project")
    let relinked = chat.identify(ProjectBinding(root: main.path, common: common, remote: "origin", remoteURL: "https://github.com/x/repo.git"), ask: false)!.project
    expect(relinked.id != key && ProjectMemoryStore.shared.notes(SidebarProjects.key(relinked)).isEmpty,
           "the folder linked again is a new project that starts with no memory")

    // Keeping the old folder as a read-only shared folder (opt-in); refused, with nothing moved, when it would not fit.
    let third = ProjectBinding(root: tree.path, common: tree.path, remote: "", remoteURL: "", kind: ProjectBinding.documentsKind)
    let thirdRoom = chat.addProjectChat(third, title: "C", open: false)
    let many = (0..<ProjectInfoStore.maxFolders).map { base.appendingPathComponent("f\($0)") }
    for url in many { try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
    try! ProjectInfoStore.shared.addFolders(many, to: SidebarProjects.key(third))
    expect((try? chat.disconnectFolder(SidebarProjects.key(third), name: "tree", keepReadOnly: true)) == nil
           && chat.conversation(thirdRoom).workspace?.project == third && ProjectInfoStore.shared.info(SidebarProjects.key(third)).folders.count == ProjectInfoStore.maxFolders,
           "keeping the folder over the shared-folder limit is refused and nothing moves")
    for url in many { try! ProjectInfoStore.shared.removeFolder(url.resolvingSymlinksInPath().path, from: SidebarProjects.key(third)) }
    let kept = try! chat.disconnectFolder(SidebarProjects.key(third), name: "tree", keepReadOnly: true)
    expect(ProjectInfoStore.shared.info(SidebarProjects.key(kept)).folders.map(\.path) == [tree.path], "the old folder can stay as a read-only shared folder")
    SidebarFold.shared.togglePin(new)

    // Projects are told apart by id: a folder another project uses can make a second project with its own key, name and
    // TODO list; the check before each tool call keeps the id; a locked project's folder joins that project.
    let same = base.appendingPathComponent("same")
    try! FileManager.default.createDirectory(at: same, withIntermediateDirectories: true)
    let found = try! ProjectProcess.documents(same.path)
    let firstSame = chat.identify(found, ask: false)!.project
    let firstRoom = chat.addProjectChat(firstSame, title: "S1", open: false)
    let secondSame = chat.identify(found, ask: false)!.project
    let secondRoom = chat.addProjectChat(secondSame, title: "S2", open: false)
    expect(firstSame.id != nil && secondSame.id != nil && SidebarProjects.key(firstSame) != SidebarProjects.key(secondSame) && firstSame.root == secondSame.root,
           "the same folder makes two projects with their own ids")
    expect((try? ProjectProcess.current(secondSame)) == secondSame, "the check before each tool call keeps the project's id")
    let sameGroups = SidebarProjects.group(chat.listedConversations, todo: todos.current, pinned: [], names: ProjectInfoStore.shared.names).projects.filter { $0.bindings.first?.root == found.root }
    expect(sameGroups.count == 2 && Set(sameGroups.map(\.name)) == ["same", "same 2"],
           "the sidebar shows both, the second one numbered")
    let todoA = try! todos.add(title: "in first", project: firstSame, projectName: "S1"), todoB = try! todos.add(title: "in second", project: secondSame, projectName: "S2")
    expect(todoA.listID != todoB.listID, "each project of one folder has its own TODO list")
    expect(SidebarProjects.slot(firstSame) != SidebarProjects.slot(secondSame), "the TODO board tells the two apart")
    chat.lockEnterprise(firstRoom, organization: EnterpriseLock(organization: "school.example", name: "School", lockedAt: Date()))
    let locked = chat.identify(found, ask: false)
    expect(locked?.lock?.organization == "school.example" && locked?.project.id != firstSame.id && locked?.project.id != secondSame.id,
           "a locked project's folder can make another project, which gets the same lock")
    let inside = base.appendingPathComponent("same/sub")
    try! FileManager.default.createDirectory(at: inside, withIntermediateDirectories: true)
    expect(chat.identify(try! ProjectProcess.documents(inside.path), ask: false)?.lock?.organization == "school.example", "a folder inside a locked one carries its lock")
    chat.lockEnterprise(secondRoom, organization: EnterpriseLock(organization: "other.example", name: "Other", lockedAt: Date()))
    expect(chat.identify(found, ask: false) == nil && chat.attachmentError != nil, "projects with different locks on one folder refuse another")
    chat.attachmentError = nil

    // Projects saved before ids keep their key as their id when read: the same project, nothing moved.
    let legacy = ProjectBinding(root: "/tmp/legacy-repo", common: "/tmp/legacy-repo/.git", remote: "origin", remoteURL: "")
    expect(ProjectWork.identified(legacy).id == SidebarProjects.key(legacy) && SidebarProjects.key(ProjectWork.identified(legacy)) == SidebarProjects.key(legacy)
           && ProjectWork.identified(secondSame) == secondSame, "an old binding gets its key as its id; one with an id stays")

    // An update over an older app's data: a chat saved without an id, its name, memory and TODO list under the folder key.
    let oldDocs = base.appendingPathComponent("old-docs")
    try! FileManager.default.createDirectory(at: oldDocs, withIntermediateDirectories: true)
    let oldBinding = try! ProjectProcess.documents(oldDocs.path), oldKey = SidebarProjects.key(oldBinding)
    var oldChat = Conversation()
    oldChat.title = "Old project chat"
    oldChat.workspace = WorkspaceBinding(roots: oldBinding.linkedRoots, project: oldBinding)
    ChatStore.save(oldChat)
    let saved = try! JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: ChatStore.dir + "/\(oldChat.id.uuidString).json"))) as! [String: Any]
    let savedProject = (saved["workspace"] as? [String: Any])?["project"] as? [String: Any]
    expect(savedProject?["root"] as? String == oldBinding.root && savedProject?["id"] == nil, "a binding without an id is saved as before (an older app reads it the same)")
    try! ProjectInfoStore.shared.rename(oldKey, to: "Old Papers")
    _ = ProjectMemoryStore.shared.add(ProjectMemoryNote(kind: .decision, text: "Old memory stays"), project: oldKey)
    let oldTodo = try! todos.add(title: "old todo", project: oldBinding, projectName: "Old Papers")
    let reopened = Discussion(model: AppModel())
    let loadedOld = reopened.conversation(oldChat.id).workspace?.project
    expect(loadedOld?.id == oldKey && loadedOld.map(SidebarProjects.key) == oldKey && (try? ProjectProcess.current(loadedOld!)) == loadedOld,
           "after the update the old chat's project keeps its key, now as its id, and passes the check before each tool call")
    let oldGroup = SidebarProjects.group(reopened.listedConversations, todo: todos.current, pinned: [], names: ProjectInfoStore.shared.names).projects.filter { $0.id == oldKey }
    expect(oldGroup.count == 1 && oldGroup[0].name == "Old Papers" && oldGroup[0].lists == [oldTodo.listID] && oldGroup[0].chats.contains { $0.id == oldChat.id },
           "the sidebar shows one project with its name, its chat and its TODO list")
    expect(ProjectMemoryStore.shared.notes(loadedOld.map(SidebarProjects.key) ?? "").map(\.text) == ["Old memory stays"], "its memory is found under the same key")
    expect((try? todos.add(title: "another", project: loadedOld!, projectName: "Old Papers"))?.listID == oldTodo.listID, "a new TODO from the updated chat joins the old list")

    // Work folders: the old project adds another folder and switches to it, keeping its id, name, memory and TODO list;
    // the old folder stays in the list to switch back. Refused while it answers, and for a folder with another lock.
    let newDocs = base.appendingPathComponent("new-docs")
    try! FileManager.default.createDirectory(at: newDocs, withIntermediateDirectories: true)
    let newRoot = newDocs.resolvingSymlinksInPath().path
    try! reopened.addWorkFolder(oldKey, path: newDocs.path)
    expect(reopened.workFolders(oldKey).active == oldBinding.root && reopened.workFolders(oldKey).others == [newRoot], "an added work folder waits in the list")
    expect((try? reopened.addWorkFolder(oldKey, path: same.path)) == nil && reopened.workFolders(oldKey).others == [newRoot], "a folder with another project's lock is refused")
    reopened.runningRooms.insert(oldChat.id)
    expect(reopened.switchRefusal(oldKey) != nil && (try? reopened.switchWorkFolder(oldKey, to: newRoot)) == nil, "no switch while a chat of the project answers")
    reopened.runningRooms.remove(oldChat.id)
    let switched = try! reopened.switchWorkFolder(oldKey, to: newRoot)
    let movedChat = reopened.conversation(oldChat.id).workspace
    expect(switched.id == oldKey && switched.root == newRoot && movedChat?.project == switched && movedChat?.roots.first?.path == newRoot
           && movedChat?.roots.contains { $0.path == oldBinding.root } == false && (try? ProjectProcess.current(switched)) == switched,
           "the chat works in the new folder under the same project id")
    expect(todos.current.lists.first { $0.id == oldTodo.listID }?.project?.root == newRoot && reopened.workFolders(oldKey).active == newRoot && reopened.workFolders(oldKey).others == [oldBinding.root],
           "the TODO list follows; the old folder stays in the list")
    let switchedGroup = SidebarProjects.group(reopened.listedConversations, todo: todos.current, pinned: [], names: ProjectInfoStore.shared.names).projects.filter { $0.id == oldKey }
    expect(switchedGroup.count == 1 && switchedGroup[0].name == "Old Papers" && ProjectMemoryStore.shared.notes(oldKey).map(\.text) == ["Old memory stays"],
           "name and memory stay with the project")
    let fresh = reopened.identify(try! ProjectProcess.documents(oldDocs.path), ask: false)!.project
    expect(fresh.id != oldKey && ProjectInfoStore.shared.info(SidebarProjects.key(fresh)).name == nil, "the old folder linked again is another project, not one sharing it")
    try! reopened.switchWorkFolder(oldKey, to: oldBinding.root)
    expect(reopened.conversation(oldChat.id).workspace?.project?.root == oldBinding.root && reopened.workFolders(oldKey).others == [newRoot], "switching back works")
    print("PASS: disconnect work folder (folderless, keeps its key as id, chats, TODO lists, info, memory, pin and tab kept, worktree roots removed, refusals, keep read only; project ids for one folder)")
}

// The right panel's tabs (RightPanel.swift): Notes open in every chat and take the front when it opens, × keeps them
// closed until another chat opens (the old saved closings are not read); the inbox, another Mac and an answer open
// beside them and bring their tab to the front; closing one brings back the tab before it; the rail keeps the tabs.
private func checkNotesPanel() {
    let previousMac = MacConnect.shared.shown
    defer { MacConnect.shared.shown = previousMac }
    UserDefaults.app.set([UUID().uuidString], forKey: "chat.closedNotesPanels")   // an older version's saved closings
    var a = Conversation(), b = Conversation()
    a.turns = [ChatTurn(question: "First chat")]
    b.turns = [ChatTurn(question: "Second chat")]
    ChatStore.save(a); ChatStore.save(b)
    let chat = Discussion(model: AppModel())
    func tabs() -> [PanelTab] { RightPanel.tabs(chat) }
    func front() -> PanelTab? { RightPanel.front(chat, in: tabs()) }

    chat.open(a.id)
    expect(tabs() == [.notes] && front() == .notes && RightPanel.wanted(chat), "a chat opens with its Notes tab")
    chat.closeTab(.notes)
    expect(tabs().isEmpty && !RightPanel.wanted(chat) && chat.navigation.panelExpanded, "closing the last tab leaves the rail, the user's choice kept")
    chat.open(b.id)
    expect(tabs() == [.notes] && front() == .notes, "the next chat opens its Notes again")
    chat.open(a.id)
    expect(tabs() == [.notes], "coming back, a closed Notes tab opens again (closed only while the chat stays open)")
    chat.navigation.inboxShown = true
    MacConnect.shared.shown = "fixture"
    // "fixture" is no synced Mac, so its tab stays out of the strip; the order and the choice of front are what count here.
    expect(chat.navigation.panelOrder == [.notes, .inbox, .mac] && chat.navigation.panelFront == .mac && tabs() == [.notes, .inbox]
           && chat.navigation.inboxShown, "the inbox and another Mac open beside Notes, the latest in front")
    chat.openTab(.inbox)
    expect(front() == .inbox && MacConnect.shared.shown == "fixture", "opening an open tab brings it to the front, nothing closes")
    chat.toggleInbox()
    expect(!chat.navigation.inboxShown && chat.navigation.panelFront == .mac, "the sidebar's bell with the inbox in front closes it, the tab before it returns")
    chat.navigation.inboxShown = true; chat.openTab(.inbox)
    chat.open(b.id)
    expect(front() == .inbox && tabs().contains(.notes), "another chat keeps the window's inbox in front, its Notes behind")
    chat.closeTab(.mac)
    expect(MacConnect.shared.shown == nil && !chat.navigation.panelOrder.contains(.mac), "closing the Mac tab closes the Mac beside the chat")
    chat.openTab(.notes)
    chat.navigation.panelExpanded = false
    expect(!RightPanel.wanted(chat) && tabs() == [.notes, .inbox] && RightPanel.railTabs(chat) == [.notes, .inbox], "folded to the rail, the tabs stay as its icons")
    chat.togglePanel()
    expect(RightPanel.wanted(chat) && front() == .notes, "the toolbar button opens the panel again on the same tab")
    chat.navigation.inboxShown = false
    chat.closeTab(.notes)
    chat.navigation.panelExpanded = false
    chat.togglePanel()
    expect(tabs() == [.notes] && RightPanel.wanted(chat), "opened with no tab, a chat's panel shows its Notes")
    chat.navigation.panelYield = true
    expect(!RightPanel.wanted(chat), "a sidebar pinned where both do not fit sends the panel to its rail")
    chat.open(a.id)
    expect(RightPanel.wanted(chat), "picking a chat brings the panel back")
    chat.openBoard(project: nil)
    expect(!tabs().contains(.notes), "the board shows no chat's Notes")
    chat.open(a.id)
    ChatNotes.shared.open(a.id)
    ChatNotes.shared.create()
    ChatNotes.shared.text = "Pending notes"
    expect(chat.removeChats([a, b]) == 0, "test chats were deleted")
    ChatNotes.shared.flush()
    expect(!FileManager.default.fileExists(atPath: NoteStore.file(a.id).path), "deleting a chat cancels any pending notes save")
    UserDefaults.app.removeObject(forKey: "chat.closedNotesPanels")
}

// Opinion mode, several answers summed up (Route.swift, OpinionDigest.run): the answerer with the most usage left writes one summary,
// the answers stay as they were under it, and the next message reads the summary. One answer, a failed summary or the
// setting off: the answers as before, no error. Mock answers only; the test home is a temp folder (run_mode2.sh).
func testOpinionDigest() {
    let c = Account(id: "dg-claude", provider: .claude, name: "DC", dir: nil, school: false)
    let x = Account(id: "dg-codex", provider: .codex, name: "DX", dir: nil, school: false)
    let model = AppModel()
    model.accounts = [c, x]
    func left(_ percent: Double) -> AIUsage {
        var u = AIUsage(name: "u"); u.fiveHour = UsageWindow(usedPercent: 100 - percent, resetsAt: nil); u.weekly = UsageWindow(usedPercent: 100 - percent, resetsAt: nil); return u
    }
    model.latestUsage = [c.id: left(30), x.id: left(80)]
    expect(model.opinionDigest, "views are summed up by default")
    expect(OpinionDigest.writer([c, x], usage: model.latestUsage)?.id == x.id
           && OpinionDigest.writer([c, x], usage: [c.id: left(0), x.id: left(0)]) == nil
           && OpinionDigest.writer([c, Account(id: "dg-local", provider: .ollama, name: "L")], usage: [c.id: left(0)]) == nil,
           "the writer: most usage left; nobody with usage (or only a local model) sums up")
    let chat = Discussion(model: model)
    chat.configure { $0.mode = 0 }
    var asked: [(String, String)] = [], digests: [(String, String, WorkspaceBinding)] = []
    var failing: Set<String> = [], digestFailure: ModelFailure?, stopDigest = false
    // The summary ends with the stances block the chips read (digestPrompt); one line names nobody who answered.
    var digestReply = "결론: B가 낫다.\n\n갈린 점: DC는 A, DX는 B.\n\n[stances]\n\(chat.label(c))=A\n\(chat.label(x)) = B\nNobody=C"
    chat.fakeModels.onWorkspace = { account, prompt, view, token, _ in recording {
        if prompt.contains("[VIEWS SUMMARY]") {
            digests.append((account.id, prompt, view))
            if stopDigest { token.cancel() }
            if let digestFailure { return .failure(digestFailure) }
            return .success(digestReply)
        }
        asked.append((account.id, prompt))
        return failing.contains(account.id) ? .failure(.failed("down")) : .success("\(account.name) says \(account.id == c.id ? "A, because it is simpler" : "B, because it is faster").")
    } }
    func hold(_ text: String) -> ChatTurn? {
        chat.draft = text; chat.send()
        let deadline = Date().addingTimeInterval(30)
        while Date() < deadline && (chat.anyRunning || (chat.current.turns.last?.final == nil && chat.current.turns.last?.error == nil)) {
            RunLoop.main.run(until: Date().addingTimeInterval(0.03))
        }
        return chat.current.turns.last
    }

    // Two good answers: one summary by the one with more usage left, the answers kept, folded.
    let note = Discussion.routeNote(.all, by: L("규칙", "rule"), names: [chat.label(c), chat.label(x)])
    let two = hold("2명 의견 줘: A냐 B냐")
    expect(two?.routeChoice == .all && Set(asked.map(\.0)) == [c.id, x.id], "two AIs give views: \(asked.map(\.0))")
    expect(digests.count == 1 && digests[0].0 == x.id && two?.digest == "결론: B가 낫다.\n\n갈린 점: DC는 A, DX는 B." && two?.digestBy == chat.label(x)
           && two?.digestAccountID == x.id && two?.error == nil && two?.status == "", "a summary by the AI with the most usage left")
    expect(two?.digestStances == [chat.label(c): "A", chat.label(x): "B"] && Set(two?.answerNames ?? []) == Set(two?.digestStances?.keys.map { $0 } ?? []),
           "the stances block is taken off the summary and kept by column name: \(String(describing: two?.digestStances))")
    let prompt = digests.first?.1 ?? ""
    expect(prompt.contains("2명 의견 줘: A냐 B냐") && prompt.contains("### \(chat.label(c))\nDC says A, because it is simpler.")
           && prompt.contains("### \(chat.label(x))\nDX says B, because it is faster.") && prompt.contains("Do not settle a split by majority")
           && prompt.contains("For you to decide") && prompt.contains("[stances]\n<name>="), "the summary gets the question and every answer by name")
    expect(digests.first?.2.roots.allSatisfy { $0.writable != true } == true && digests.first?.2.project == nil, "the summary only reads")
    expect(Set([two?.final ?? ""] + (two?.moreAnswers?.map(\.text) ?? [])) == ["DC says A, because it is simpler.", "DX says B, because it is faster."]
           && two?.answersOpen == nil && two?.routeNote == note + L(" · \(chat.label(x))가 정리", " · summed up by \(chat.label(x))"),
           "the answers stay as they were, folded, and the note names who summed up")

    // The next message reads the summary instead of every answer.
    let context = ChatText.transcript([two!])
    expect(context.contains("결론: B가 낫다.") && !context.contains("DC says A") && !context.contains("DX says B") && !context.contains("[stances]"),
           "context: the summary, not the answers nor the stances")
    asked = []
    _ = hold("고마워")
    expect(asked.first?.1.contains("결론: B가 낫다.") == true && asked.first?.1.contains("DC says A") == false
           && asked.first?.1.contains("[stances]") == false, "the next answer reads the summary")

    // Folding is kept with the turn, the chat does not move up.
    let turnID = two!.id
    chat.setAnswersOpen(turnID, true)
    expect(chat.current.turns.first { $0.id == turnID }?.answersOpen == true
           && ChatStore.loadAll().first { $0.id == chat.currentID }?.turns.first { $0.id == turnID }?.answersOpen == true, "unfolded and saved")
    chat.setAnswersOpen(turnID, false)
    expect(chat.current.turns.first { $0.id == turnID }?.answersOpen == nil, "folded again")

    // Only one good answer: nothing to sum up.
    failing = [c.id]; digests = []
    let one = hold("2명 의견 줘: C냐 D냐")
    expect(digests.isEmpty && one?.digest == nil && one?.final == "DX says B, because it is faster." && one?.error == nil
           && one?.routeNote == note + L(" · 정리 안 함: 쓸 만한 답이 1개뿐", " · not summed up: only one usable answer"), "one usable answer")
    failing = []

    // Test after the answers are in: auto-picking would skip accounts already out of usage.
    func withoutWriter(_ answers: [(Account, String)], stopped: Bool = false) -> String? {
        let token = DebateCancellation(), index = chat.current.turns.count
        if stopped { token.cancel() }
        chat.change(chat.currentID) { room in
            var turn = ChatTurn(question: "A or B?"); turn.routeNote = note
            room.turns.append(turn)
        }
        defer { chat.change(chat.currentID, save: true) { $0.turns.remove(at: index) } }
        OpinionDigest.run(answerTurn(chat), question: "A or B?", answers: answers, rules: "", binding: WorkspaceBinding(roots: []),
                          cancellation: token, id: chat.currentID, index: index, host: chat)
        return chat.current.turns.last?.routeNote
    }
    let usage = model.latestUsage
    model.latestUsage = [c.id: left(0), x.id: left(0)]
    expect(withoutWriter([]) == note && withoutWriter([(c, "A")], stopped: true) == note, "no answers or already stopped: unchanged note")
    expect(withoutWriter([(c, "A"), (x, "B")]) == note + L(" · 정리 안 함: 사용량 남은 AI 없음", " · not summed up: no AI with usage left")
           && digests.isEmpty, "no eligible writer")
    model.latestUsage = usage

    // A timeout and a writer error keep the answers, with the reason in the note only.
    digestFailure = .timedOut; digests = []
    let failed = hold("2명 의견 줘: E냐 F냐")
    expect(digests.count == 1 && failed?.digest == nil && failed?.error == nil && failed?.moreAnswers?.count == 1
           && failed?.routeNote == note + L(" · 정리 안 함: 시간 초과", " · not summed up: timed out") && failed?.status == "", "summary timeout")
    expect(ChatText.transcript([failed!]).contains("DC says A"), "no summary: the context keeps the answers")
    let failureNote = note + L(" · 정리 안 함: 정리하던 AI 오류", " · not summed up: the summarizing AI failed")
    digestFailure = .failed("down")
    let error = hold("2명 의견 줘: M냐 N냐")
    expect(error?.routeNote == failureNote && error?.digest == nil && error?.error == nil && error?.status == "", "writer error")
    stopDigest = true; digests = []
    let stopped = hold("2명 의견 줘: O냐 P냐")
    expect(digests.count == 1 && stopped?.routeNote == note && stopped?.digest == nil && stopped?.status == "", "Stop during summary overrides failure")
    stopDigest = false; digestFailure = nil
    digestReply = " \n "
    let empty = hold("2명 의견 줘: Q냐 R냐")
    expect(empty?.routeNote == failureNote && empty?.digest == nil && empty?.status == "", "empty summary")

    // Only the stances block, no summary: no summary at all, as before.
    digestReply = "[stances]\n\(chat.label(c))=A\n\(chat.label(x))=B"; digests = []
    let bare = hold("2명 의견 줘: I냐 J냐")
    expect(digests.count == 1 && bare?.digest == nil && bare?.digestStances == nil && bare?.error == nil && bare?.moreAnswers?.count == 1,
           "only a stances block: no summary")
    expect(bare?.routeNote == failureNote && bare?.status == "", "only a stances block: empty summary after splitting")
    // No block (an older writer, a broken format): the summary as it came, no stances.
    digestReply = "결론: 그대로."; digests = []
    let plain = hold("2명 의견 줘: K냐 L냐")
    expect(plain?.digest == "결론: 그대로." && plain?.digestStances == nil, "no stances block: the summary, no stances")

    // Off in Settings → Chat: no summary.
    model.opinionDigest = false; digests = []
    let off = hold("2명 의견 줘: G냐 H냐")
    expect(digests.isEmpty && off?.digest == nil && off?.moreAnswers?.count == 1 && off?.routeNote == note, "setting off: unchanged note")
    model.opinionDigest = true

    // Several AIs that are not opinion mode (members answering every message): not summed up.
    let members = Discussion(model: model)
    members.configure { $0.mode = 0 }
    members.fakeModels.onWorkspace = chat.fakeModels.onWorkspace
    members.toggleMember(c.id); members.toggleMember(x.id)
    digests = []
    members.draft = "hello both"; members.send()
    let until = Date().addingTimeInterval(30)
    while Date() < until && members.anyRunning { RunLoop.main.run(until: Date().addingTimeInterval(0.03)) }
    expect(digests.isEmpty && members.current.turns.last?.digest == nil && members.current.turns.last?.moreAnswers?.count == 1, "members, not opinion mode: no summary")

    // An older opinion turn (saved before summaries) reads as it was: no summary, the answers in the context.
    let old = #"{"id":"33333333-3333-4333-8333-333333333333","question":"q","status":"","entries":[],"final":"A view","finalBy":"Claude","mode":0,"modeVersion":2,"#
        + #""answerOrder":["a","b"],"answerNames":["Claude","ChatGPT"],"finalAccountID":"a","route":"opinion","routeNote":"의견 · 2명","#
        + #""moreAnswers":[{"id":"33333333-0000-4000-8000-000000000001","round":1,"speaker":"ChatGPT","text":"B view","failed":false,"accountID":"b"}]}"#
    let older = try? JSONDecoder().decode(ChatTurn.self, from: Data(old.utf8))
    expect(older?.digest == nil && older?.answersOpen == nil && older?.columns(["a", "b"]).map(\.text) == ["A view", "B view"]
           && ChatText.transcript([older!]).contains("B view"), "an older opinion turn: both answers, side by side, in the context")
    // A synced copy keeps the summary and the fold.
    var synced = two!; synced.answersOpen = true
    let copy = try? JSONDecoder().decode(ChatTurn.self, from: JSONEncoder().encode(synced))
    expect(copy?.digest == two?.digest && copy?.digestBy == two?.digestBy && copy?.answersOpen == true && copy?.digestStances == two?.digestStances,
           "the summary, its stances and the fold travel with the turn")
    testSplitStances()
    testAnswersPanel(chat, turn: turnID, names: two?.answerNames ?? [])
    print("PASS: opinion digest (writer, folded answers, context, stances, skip reasons, Stop, off, members, older turns, synced copy)")
}

// A summary's chips (ChatWindow.swift DigestChips) open the answer's tab in the right panel beside Notes: the same chip
// again closes it, another chip shows that one instead, and another chat starts with no answer tab.
func testAnswersPanel(_ chat: Discussion, turn: UUID, names: [String]) {
    expect(names.count == 2, "answers panel: two answerers \(names)")
    guard names.count == 2 else { return }
    chat.navigation.answersPanel = nil
    func front() -> PanelTab? { RightPanel.front(chat, in: RightPanel.tabs(chat)) }
    chat.showNotesPanel(true, room: chat.currentID)
    expect(front() == .notes && RightPanel.tabs(chat) == [.notes], "notes before picking a chip")
    chat.navigation.showAnswer(turn: turn, speaker: names[0])
    expect(chat.navigation.answersPanel == ChatNavigation.AnswersPanelTarget(turnID: turn, speaker: names[0]), "answers panel: a chip opens its answer")
    expect(front() == .answers && RightPanel.tabs(chat) == [.notes, .answers], "the answer opens in a tab beside Notes and comes to the front")
    chat.navigation.panelExpanded = false
    chat.navigation.showAnswer(turn: turn, speaker: names[1]); chat.navigation.showAnswer(turn: turn, speaker: names[0])
    expect(chat.navigation.panelExpanded, "a chip opens the panel folded to its rail")
    if let target = chat.navigation.answersPanel {
        let answer = PanelAnswer(target, in: chat.current)
        expect(answer?.columns.map(\.name) == names && answer?.selected.name == names[0] && answer?.selected.text != nil,
               "answers panel: resolve the name in the original turn's account order")
        var room = chat.current
        room.turns.removeAll { $0.id == turn }
        expect(PanelAnswer(target, in: room) == nil, "a deleted turn cannot open a panel")
        var missing = target
        missing.speaker = "missing"
        expect(PanelAnswer(missing, in: chat.current) == nil, "a speaker outside the order cannot open a panel")
    }
    chat.navigation.showAnswer(turn: turn, speaker: names[1])
    expect(chat.navigation.answersPanel == ChatNavigation.AnswersPanelTarget(turnID: turn, speaker: names[1]), "answers panel: another chip shows that one instead")
    chat.navigation.showAnswer(turn: turn, speaker: names[1])
    expect(chat.navigation.answersPanel == nil, "answers panel: the same chip again closes it")
    expect(front() == .notes && RightPanel.tabs(chat) == [.notes], "closing the answer brings back the tab before it")
    let other = UUID()
    chat.navigation.showAnswer(turn: turn, speaker: names[0]); chat.navigation.showAnswer(turn: other, speaker: names[0])
    expect(chat.navigation.answersPanel?.turnID == other, "answers panel: the same AI in another turn is another answer")
    let room = chat.currentID
    chat.newConversation()
    expect(chat.currentID != room && chat.navigation.answersPanel == nil, "answers panel: another chat starts with none")
    chat.navigation.showAnswer(turn: turn, speaker: names[0]); chat.open(room)
    expect(chat.navigation.answersPanel == nil, "answers panel: coming back to a chat starts with none too")
}

// The summary's "[stances]" block (Route.swift, OpinionDigest.splitStances): cut off the text, only known names, spaces evened out.
func testSplitStances() {
    let names = ["Claude (학교)", "Gemini", "ChatGPT (개인)"]
    let good = OpinionDigest.splitStances("요약 본문.\n\n[stances]\nClaude (학교)=찬성\nGemini=반대\nChatGPT (개인)= 조건부 찬성 \n", names: names)
    expect(good.text == "요약 본문." && good.stances == ["Claude (학교)": "찬성", "Gemini": "반대", "ChatGPT (개인)": "조건부 찬성"], "stances: a good block \(good)")
    let none = OpinionDigest.splitStances("요약만.\n[stance] 없음", names: names)
    expect(none.text == "요약만.\n[stance] 없음" && none.stances == nil, "stances: no block, the text as it was")
    let mixed = OpinionDigest.splitStances("본문\n  [STANCES]  \nGrok=찬성\nGemini=\nClaude (학교)=이 입장은 스무 글자를 훌쩍 넘는 아주 긴 설명이다\nChatGPT (개인)=for", names: names)
    expect(mixed.text == "본문" && mixed.stances == ["ChatGPT (개인)": "for"], "stances: unknown names, empty and long stances dropped \(mixed)")
    let spaced = OpinionDigest.splitStances("본문\n[stances]\n Claude  (학교) = 찬성\nChatGPT\t(개인)=반대\n-Gemini=찬성", names: names)
    expect(spaced.stances == ["Claude (학교)": "찬성", "ChatGPT (개인)": "반대"], "stances: spaces evened out, keyed by the given name, nothing else loosened \(spaced)")
    let crlf = OpinionDigest.splitStances("첫 줄\r\n둘째 줄\r\n\r\n[stances]\r\nGemini=반대\r\n", names: names)
    expect(crlf.text == "첫 줄\r\n둘째 줄" && crlf.stances == ["Gemini": "반대"], "stances: CRLF text kept as written \(crlf)")
    let broken = OpinionDigest.splitStances("본문\n[stances]\n찬성 반대", names: names)
    expect(broken.text == "본문" && broken.stances == nil, "stances: nothing readable is nil, the block still cut")
    let last = OpinionDigest.splitStances("[stances] 설명하는 본문\n[stances]\nGemini=x\n\n```text\n[stances]\nGemini=반대\n```", names: names)
    expect(last.text == "[stances] 설명하는 본문\n[stances]\nGemini=x" && last.stances == ["Gemini": "반대"], "stances: the last block, its fence taken off \(last)")
    let code = OpinionDigest.splitStances("```\ncode\n```\n[stances]\nGemini=반대", names: names)
    expect(code.text == "```\ncode\n```", "stances: the summary's own closing fence stays")
    let only = OpinionDigest.splitStances("[stances]\nGemini=반대", names: names)
    expect(only.text.isEmpty && only.stances == ["Gemini": "반대"], "stances: a block alone leaves no text")
}

// Two-layer locks (docs/SUBROOM_PLAN.md 2): one writer per work tree, so two work trees of one repository are written
// at once; Git commands that change shared refs wait for the short refs lock, commits do not; another app instance's
// lock files count; sub/ branches are the app's.
func testWorkTreeLocks() {
    let base = URL(fileURLWithPath: AccountStore.home).appendingPathComponent("worktree-fixture-" + UUID().uuidString).resolvingSymlinksInPath()
    let root = base.appendingPathComponent("repo"), origin = base.appendingPathComponent("origin.git"), other = base.appendingPathComponent("repo-two")
    try! FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
    func git(_ args: [String], at folder: URL) -> String { try! ProjectProcess.git(args, root: folder.path) }
    _ = git(["init", "--bare", origin.path], at: base); _ = git(["init", "-b", "main", root.path], at: base)
    _ = git(["config", "user.name", "Fixture"], at: root); _ = git(["config", "user.email", "fixture@example.invalid"], at: root)
    _ = git(["remote", "add", "origin", origin.path], at: root)
    try! "First\n".write(to: root.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
    try! FileManager.default.createDirectory(at: root.appendingPathComponent("src"), withIntermediateDirectories: true)
    try! "x\n".write(to: root.appendingPathComponent("src/a.txt"), atomically: true, encoding: .utf8)
    _ = git(["add", "."], at: root); _ = git(["commit", "-m", "Initial"], at: root); _ = git(["push", "-u", "origin", "main"], at: root)
    _ = git(["worktree", "add", "-b", "feature/two", other.path], at: root)
    func writing(_ folder: URL) -> WorkspaceBinding { WorkspaceBinding(roots: [WorkspaceRoot(path: folder.path, directory: true, writable: true)], level: .execute) }

    // Work tree lock: the two work trees at once, a second writer of one refused (also through a folder inside it).
    let first = try! ProjectWork.acquire(writing(root))
    let second = try? ProjectWork.acquire(writing(other))
    expect(second != nil, "another work tree of the same repository is written at the same time")
    expect(ProjectWork.isHeld(root.path) && ProjectWork.isHeld(root.appendingPathComponent("src").path) && ProjectWork.isHeld(other.path), "each work tree is held")
    do { _ = try ProjectWork.acquire(writing(root)); expect(false, "a second writer of the same work tree is refused") }
    catch { expect(ProjectWork.isBusy(error.localizedDescription) && error.localizedDescription.contains(L("이 폴더", "this folder")), "refused with the folder busy text: \(error.localizedDescription)") }
    do { _ = try ProjectWork.acquire(writing(root.appendingPathComponent("src"))); expect(false, "a folder inside a held work tree is refused") } catch {}
    ProjectWork.release(second ?? [], notify: false)
    expect(ProjectWork.isHeld(root.path) && !ProjectWork.isHeld(other.path), "a TODO waits only for its own work tree")
    ProjectWork.release(first, notify: false)
    expect(!ProjectWork.isHeld(root.path), "released")
    expect(ProjectWork.isBusy("다른 AI가 지금 이 프로젝트를 고치는 중이에요. 끝나면 다시 시켜 주세요.") && ProjectWork.isBusy("Another AI is changing this project now. Ask again")
           && ProjectWork.isBusy("Repository is busy in another app instance.") && !ProjectWork.isBusy("network down"), "older busy texts still read as busy")

    // Refs lock: while it is held, push and pull wait and then go; a commit goes at once; a short wait gives up.
    let bound = try! ProjectProcess.inspect(other.path)
    let run = ProjectRun(room: UUID(), binding: bound, token: DebateCancellation())
    ProjectWork.register(run); run.nextAttempt()
    defer { ProjectWork.finish(run) }
    let context = ToolContext(room: run.room, roots: [], projectRun: run.id, projectGeneration: run.generation)
    func call(_ name: String, _ args: [String: Any] = [:]) -> [String: Any] { GitLink.shared.call(name, args, context: context) }
    let holding = DispatchSemaphore(value: 0), letGo = DispatchSemaphore(value: 0), heldDone = DispatchSemaphore(value: 0)
    var nested = false
    DispatchQueue.global().async {
        try? ProjectWork.withRefs(root.path) {
            nested = (try? ProjectWork.withRefs(other.path, wait: 0) { true }) == true   // the same repository, the same thread
            holding.signal(); _ = letGo.wait(timeout: .now() + 20)
        }
        heldDone.signal()
    }
    holding.wait()
    expect(nested, "the thread holding the refs lock takes it again without waiting")
    do { try ProjectWork.withRefs(other.path, wait: 0.2) {}; expect(false, "a short wait for the refs lock gives up") }
    catch { expect(error.localizedDescription.contains(L("기다리다", "did not finish in time")), "told why: \(error.localizedDescription)") }
    try! "two\n".write(to: other.appendingPathComponent("two.txt"), atomically: true, encoding: .utf8)
    let commitStart = Date()
    let commit = call("git_commit", ["message": "Two", "paths": ["two.txt"]])
    expect(commit["isError"] as? Bool == false && Date().timeIntervalSince(commitStart) < 5, "a commit needs no refs lock: \(commit)")
    let lock = NSLock()
    var pushed: [String: Any]?, pulled: String?, pullError: String?
    let mainBinding = try! ProjectProcess.inspect(root.path)
    DispatchQueue.global().async { let r = call("git_push"); lock.lock(); pushed = r; lock.unlock() }
    DispatchQueue.global().async {
        do { let r = try GitLink.shared.pullMain(mainBinding); lock.lock(); pulled = r; lock.unlock() }
        catch { lock.lock(); pullError = error.localizedDescription; lock.unlock() }
    }
    Thread.sleep(forTimeInterval: 0.8)
    lock.lock(); let early = pushed == nil && pulled == nil && pullError == nil; lock.unlock()
    expect(early, "push and pull wait while the refs lock is held")
    expect((try? ProjectProcess.git(["ls-remote", "origin", "refs/heads/feature/two"], root: root.path)) == "", "nothing pushed yet")
    letGo.signal(); heldDone.wait()
    let until = Date().addingTimeInterval(20)
    while Date() < until { lock.lock(); let done = pushed != nil && (pulled != nil || pullError != nil); lock.unlock(); if done { break }; Thread.sleep(forTimeInterval: 0.05) }
    lock.lock(); let push = pushed, pull = pulled, pullFailed = pullError; lock.unlock()
    expect(push?["isError"] as? Bool == false && pull != nil && pullFailed == nil, "after the release push and pull go: \(String(describing: push)) \(pullFailed ?? "")")
    let head = git(["rev-parse", "HEAD"], at: other)
    expect((try? ProjectProcess.git(["ls-remote", "origin", "refs/heads/feature/two"], root: root.path))?.hasPrefix(head) == true, "the push reached the remote")

    // sub/ branches are the app's (sub-rooms): neither made nor switched to by a chat.
    for name in ["git_branch", "git_switch"] {
        let refused = call(name, ["name": "sub/split/1"])
        expect(refused["isError"] as? Bool == true && "\(refused)".contains("sub/"), "\(name) refuses sub/: \(refused)")
    }
    expect(git(["branch", "--show-current"], at: other) == "feature/two", "the branch stays")
    // Not through "@{-1}" either: the name Git resolves is checked too.
    _ = git(["switch", "-q", "-c", "sub/split/2"], at: other); _ = git(["switch", "-q", "feature/two"], at: other)
    let previous = call("git_switch", ["name": "@{-1}"])
    expect(previous["isError"] as? Bool == true && "\(previous)".contains("sub/") && git(["branch", "--show-current"], at: other) == "feature/two", "@{-1} to a sub/ branch is refused: \(previous)")

    // Another app instance: its lock files count (a work tree at once, the refs lock after a short wait).
    func otherInstance(_ key: String) -> Process {
        let name = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
        let dir = URL(fileURLWithPath: AccountStore.supportDir).appendingPathComponent("project-locks")
        try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let p = Process(), input = Pipe(), output = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        p.arguments = ["-I", "-c", "import fcntl,sys\nf=open(sys.argv[1],'a')\nfcntl.flock(f,fcntl.LOCK_EX)\nprint('locked',flush=True)\nsys.stdin.read()", dir.appendingPathComponent(name).path]
        p.standardInput = input; p.standardOutput = output
        try! p.run()
        _ = output.fileHandleForReading.availableData   // "locked"
        return p
    }
    func stop(_ p: Process) { (p.standardInput as? Pipe)?.fileHandleForWriting.closeFile(); p.waitUntilExit() }
    let instance = otherInstance("worktree:" + other.path)
    do { _ = try ProjectWork.acquire(writing(other)); expect(false, "a work tree held by another app instance is refused") }
    catch { expect(ProjectWork.isBusy(error.localizedDescription), "told as busy: \(error.localizedDescription)") }
    let mine = try? ProjectWork.acquire(writing(root))
    expect(mine != nil, "the other work tree is still free")
    ProjectWork.release(mine ?? [], notify: false)
    stop(instance)
    let after = try? ProjectWork.acquire(writing(other))
    expect(after != nil, "free once the other instance lets go")
    ProjectWork.release(after ?? [], notify: false)
    let refsInstance = otherInstance("refs:" + ProjectWork.commonDir(root.path)!)
    do { try ProjectWork.withRefs(root.path, wait: 0.3) {}; expect(false, "the refs lock of another instance is waited for") } catch {}
    DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) { stop(refsInstance) }
    expect((try? ProjectWork.withRefs(root.path, wait: 10) { true }) == true, "and taken once it lets go")
    try? FileManager.default.removeItem(at: base)
    print("PASS: work tree locks (two work trees at once, one writer per work tree, refs lock: push/pull wait, commit goes, short wait gives up, sub/ refused, another instance's lock files, older busy texts)")
}

// Sub-room work trees (SUBROOM_PLAN 3, 5): made outside the repository under the test home, merged by the app with a
// conflict check against the main HEAD as it is now, removed only once merged and pushed.
func testSubTrees() {
    let base = URL(fileURLWithPath: AccountStore.home).appendingPathComponent("subtree-fixture-" + UUID().uuidString).resolvingSymlinksInPath()
    let root = base.appendingPathComponent("repo"), origin = base.appendingPathComponent("origin.git")
    try! FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
    func git(_ args: [String], at folder: String) -> String { try! ProjectProcess.git(args, root: folder) }
    func write(_ text: String, _ name: String, in folder: String) { try! text.write(toFile: folder + "/" + name, atomically: true, encoding: .utf8) }
    func commit(_ folder: String, _ message: String) { _ = git(["add", "-A"], at: folder); _ = git(["commit", "-q", "-m", message], at: folder) }
    _ = git(["init", "--bare", origin.path], at: base.path); _ = git(["init", "-b", "main", root.path], at: base.path)
    let main = root.path
    _ = git(["config", "user.name", "Fixture"], at: main); _ = git(["config", "user.email", "fixture@example.invalid"], at: main)
    _ = git(["remote", "add", "origin", origin.path], at: main)
    write("first\n", "a.txt", in: main); commit(main, "First")
    let first = git(["rev-parse", "HEAD"], at: main)
    write("b\n", "b.txt", in: main); write("one\ntwo\nthree\n", "shared.txt", in: main); commit(main, "Second")
    _ = git(["push", "-q", "-u", "origin", "main"], at: main)
    let binding = try! ProjectProcess.inspect(main)
    func failure(_ body: () throws -> Any) -> String? { do { _ = try body(); return nil } catch { return error.localizedDescription } }

    // Made only from a clean main work tree; outside the repository, under the test home, never the real app data.
    write("dirty\n", "a.txt", in: main)
    expect(failure { try SubWork.create(binding, split: "S1", n: 1) } != nil, "no split while main has uncommitted changes")
    _ = git(["checkout", "--", "a.txt"], at: main)
    expect(failure { try SubWork.create(binding, split: "../x", n: 1) } != nil && failure { try SubWork.create(binding, split: "S1", n: 0) } != nil, "split id and number checked")
    let start = git(["rev-parse", "HEAD"], at: main)
    let one = try! SubWork.create(binding, split: "S1", n: 1), two = try! SubWork.create(binding, split: "S1", n: 2)
    let support = URL(fileURLWithPath: AccountStore.supportDir).resolvingSymlinksInPath().path
    let real = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support/AI Illuminati").resolvingSymlinksInPath().path
    expect(one.path.hasPrefix(support + "/worktrees/") && one.path.hasSuffix("/S1-1") && !one.path.hasPrefix(main + "/") && support != real && !one.path.hasPrefix(real + "/"),
           "the work tree is in the test home's app folder, outside the repository: \(one.path)")
    expect(one.branch == "sub/S1/1" && two.branch == "sub/S1/2" && one.base == start && git(["branch", "--show-current"], at: one.path) == "sub/S1/1"
           && git(["rev-parse", "HEAD"], at: two.path) == start, "branch sub/<split>/<n> from the main HEAD")
    expect(failure { try SubWork.create(binding, split: "S1", n: 1) } != nil, "the same sub-room twice is refused")

    // A sub-room cannot push: sub/ is outside the push list.
    let subRun = ProjectRun(room: UUID(), binding: try! ProjectProcess.inspect(one.path), token: DebateCancellation())
    ProjectWork.register(subRun); subRun.nextAttempt()
    let pushed = GitLink.shared.call("git_push", [:], context: ToolContext(room: subRun.room, roots: [], projectRun: subRun.id, projectGeneration: subRun.generation))
    ProjectWork.finish(subRun)
    expect(pushed["isError"] as? Bool == true && "\(pushed)".contains("Push supports"), "a sub/ branch is not pushed: \(pushed)")

    // Two sub-rooms from the same start, no conflict; the second is checked against the HEAD after the first merge.
    write("one changed\n", "a.txt", in: one.path); commit(one.path, "Sub 1")
    write("b changed\n", "b.txt", in: two.path); write("extra\n", "extra.txt", in: two.path); write("odd\n", "odd\tname \"q\".txt", in: two.path); commit(two.path, "Sub 2")
    let sha1 = git(["rev-parse", "HEAD"], at: one.path), sha2 = git(["rev-parse", "HEAD"], at: two.path)
    expect(failure { try SubWork.merge(binding, one, sha: sha1, owned: ["a.txt"], reported: false) } != nil, "not reported: refused")
    expect(failure { try SubWork.merge(binding, one, sha: first, owned: ["a.txt"], reported: true) }?.contains(L("출발 커밋", "start")) == true, "an SHA not after the start is refused")
    expect(failure { try SubWork.merge(binding, one, sha: sha2, owned: ["a.txt"], reported: true) } != nil, "another sub-room's SHA is refused")
    let writing = try! ProjectWork.acquire(WorkspaceBinding(roots: [WorkspaceRoot(path: one.path, directory: true, writable: true)], level: .execute))
    expect(failure { try SubWork.merge(binding, one, sha: sha1, owned: ["a.txt"], reported: true) } != nil, "a sub-room still writing its tree is not merged")
    ProjectWork.release(writing, notify: false)
    write("main dirty\n", "b.txt", in: main)
    expect(failure { try SubWork.merge(binding, one, sha: sha1, owned: ["a.txt"], reported: true) } != nil && git(["rev-parse", "HEAD"], at: main) == start, "a dirty main is not merged into")
    _ = git(["checkout", "--", "b.txt"], at: main)
    let review = try! SubWork.review(binding, one)
    expect(review.commits.contains("Sub 1") && !review.dirty, "the card lists unmerged commits")
    for shared in [true, false] {
        let locks = try! ProjectWork.acquire(WorkspaceBinding(roots: binding.linkedRoots, level: .execute), shared: shared)
        expect(failure { try SubWork.mergeReviewed(binding, one, review: review, owned: []) } != nil, "a running main writer blocks the user merge")
        ProjectWork.release(locks, notify: false)
    }
    write("untracked", "dirty", in: main)
    expect(failure { try SubWork.mergeReviewed(binding, one, review: review, owned: []) } != nil && git(["rev-parse", "HEAD"], at: main) == start,
           "an untracked file in main blocks a card merge")
    try! FileManager.default.removeItem(atPath: main + "/dirty")
    let m1 = try! SubWork.mergeReviewed(binding, one, review: review, owned: ["a.txt"])
    let after1 = git(["rev-parse", "HEAD"], at: main)
    expect(m1.merged == after1 && m1.head == start && m1.conflicts.isEmpty && m1.outside.isEmpty, "merged without warnings: \(m1)")
    expect(git(["rev-list", "--parents", "-n", "1", "HEAD"], at: main).split(separator: " ").count == 3 && git(["log", "-1", "--format=%s"], at: main).contains("sub/S1/1"), "a --no-ff merge commit")
    let m2 = try! SubWork.merge(binding, two, sha: sha2, owned: ["b.txt", "odd\tname \"q\".txt"], reported: true)
    expect(m2.head == after1 && m2.merged == git(["rev-parse", "HEAD"], at: main) && m2.outside == ["extra.txt"] && m2.conflicts.isEmpty,
           "the second is checked against the HEAD after the first; a file outside its own is a warning (a tab or quote in a name read as it is), still merged: \(m2)")
    expect(try! SubWork.merge(binding, two, sha: sha2, owned: ["b.txt"], reported: true).merged == m2.merged, "merging it again changes nothing")

    // Two sub-rooms changing the same line: the first merges, the second's check against the new HEAD finds the conflict.
    let three = try! SubWork.create(binding, split: "S2", n: 1), four = try! SubWork.create(binding, split: "S2", n: 2)
    write("one\nTWO by three\nthree\n", "shared.txt", in: three.path); commit(three.path, "Sub 3")
    write("one\ntwo by four\nthree\n", "shared.txt", in: four.path); write("four\n", "src-four.txt", in: four.path); commit(four.path, "Sub 4")
    let sha3 = git(["rev-parse", "HEAD"], at: three.path)
    expect(try! SubWork.merge(binding, three, sha: sha3, owned: ["shared.txt"], reported: true).merged != nil, "the first of the two merges")
    let before4 = git(["rev-parse", "HEAD"], at: main)
    let m4 = try! SubWork.mergeReviewed(binding, four, review: SubWork.review(binding, four), owned: ["shared.txt", "src-*"])
    expect(m4.merged == nil && m4.conflicts == ["shared.txt"] && m4.head == before4 && m4.outside.isEmpty, "conflict: nothing merged, the files listed: \(m4)")
    expect(git(["rev-parse", "HEAD"], at: main) == before4 && git(["status", "--porcelain"], at: main).isEmpty
           && (try? ProjectProcess.git(["rev-parse", "-q", "--verify", "MERGE_HEAD"], root: main)) == nil, "main untouched by the check")

    let drop = try! SubWork.create(binding, split: "discard", n: 1)
    let before = try! SubWork.review(binding, drop)
    write("keep", "save.txt", in: drop.path); commit(drop.path, "Keep in backup")
    expect(failure { _ = try SubWork.discard(binding, drop, review: before) } != nil, "stale confirmation cannot delete a new tip")
    let confirmed = try! SubWork.review(binding, drop)
    expect(confirmed.commits.contains("Keep in backup") && !confirmed.commits.contains("Sub 3"), "only unmerged commits are listed")
    let saved = try! SubWork.discard(binding, drop, review: confirmed)
    expect(saved == confirmed.tip && !FileManager.default.fileExists(atPath: drop.path)
           && git(["for-each-ref", "refs/heads/" + drop.branch], at: main).isEmpty
           && git(["for-each-ref", "--format=%(objectname)", "refs/ai-illuminati/discard"], at: main).contains(confirmed.tip),
           "discard keeps a durable ref to the unmerged tip after removing worktree and branch")

    // delegate_resync: main goes into the sub-room's branch, the conflict markers stay for the sub-room.
    let resync = try! SubWork.resync(binding, four)
    expect(resync == ["shared.txt"] && (try! String(contentsOfFile: four.path + "/shared.txt", encoding: .utf8)).contains("<<<<<<<")
           && (try? ProjectProcess.git(["rev-parse", "-q", "--verify", "MERGE_HEAD"], root: four.path)) != nil, "resync leaves the conflict: \(resync)")
    write("one\nTWO by three and four\nthree\n", "shared.txt", in: four.path); commit(four.path, "Resolve")
    let m4b = try! SubWork.merge(binding, four, sha: git(["rev-parse", "HEAD"], at: four.path), owned: ["shared.txt", "src-*"], reported: true)
    expect(m4b.merged != nil && m4b.conflicts.isEmpty && m4b.outside.isEmpty, "after the resync it merges; main's own files are not counted as its: \(m4b)")
    expect(try! SubWork.resync(binding, three).isEmpty, "a resync without conflicts merges cleanly")
    expect(String(git(["show", "HEAD:shared.txt"], at: main)).contains("three and four"), "the resolved text is in main")

    // Removed only once merged and pushed, with nothing uncommitted; failure leaves tree and branch.
    expect(failure { try SubWork.remove(binding, one) } != nil && FileManager.default.fileExists(atPath: one.path), "not pushed yet: the tree stays")
    _ = git(["push", "-q", "origin", "main"], at: main)
    write("left\n", "left.txt", in: two.path)
    expect(failure { try SubWork.remove(binding, two) } != nil && FileManager.default.fileExists(atPath: two.path + "/left.txt"), "an uncommitted file keeps the tree")
    try! FileManager.default.removeItem(atPath: two.path + "/left.txt")
    // three took main again in its resync after its merge: that tip is not in main, so it stays.
    expect(failure { try SubWork.remove(binding, three) } != nil && FileManager.default.fileExists(atPath: three.path), "a tip not in the pushed main stays")
    for tree in [one, two, four] { expect(failure { try SubWork.remove(binding, tree) } == nil, "removed \(tree.branch)") }
    expect(!FileManager.default.fileExists(atPath: one.path) && !FileManager.default.fileExists(atPath: four.path), "folders gone")
    let branches = git(["for-each-ref", "--format=%(refname:short)", "refs/heads/sub/"], at: main), trees = git(["worktree", "list", "--porcelain"], at: main)
    expect(branches == "sub/S2/1" && !trees.contains(one.path) && !trees.contains(two.path) && !trees.contains(four.path) && trees.contains(three.path),
           "branches and work trees gone, the unmerged one kept: \(branches) / \(trees)")
    let hash = (one.path as NSString).deletingLastPathComponent
    expect(!FileManager.default.fileExists(atPath: real + "/worktrees/" + (hash as NSString).lastPathComponent), "nothing in the real app data")
    try? FileManager.default.removeItem(at: base)
    print("PASS: sub-room work trees (outside the repo under the test home, clean main, no sub/ push, merge-tree check against the current HEAD, conflicts listed and not merged, outside files warned, SHA after the start, resync markers, removed only when merged and pushed)")
}

// Finished copies already in main (docs/WORKTREES.md "Cleanup"): the state check, the backup ref before the folder and the
// branch go, a dirty copy whose files main already has, the pushed main required, hand-made work trees only inside the app's
// folder, and a Git error that changes nothing.
func testCopyTidy() {
    let base = URL(fileURLWithPath: AccountStore.home).appendingPathComponent("copytidy-fixture-" + UUID().uuidString).resolvingSymlinksInPath()
    let root = base.appendingPathComponent("repo"), origin = base.appendingPathComponent("origin.git")
    try! FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: base) }
    func git(_ args: [String], at folder: String) -> String { try! ProjectProcess.git(args, root: folder) }
    func write(_ text: String, _ name: String, in folder: String) { try! text.write(toFile: folder + "/" + name, atomically: true, encoding: .utf8) }
    func commit(_ folder: String, _ message: String) { _ = git(["add", "-A"], at: folder); _ = git(["commit", "-q", "-m", message], at: folder) }
    func gone(_ tree: SubWork.Tree, _ main: String) -> Bool {
        !FileManager.default.fileExists(atPath: tree.path) && git(["for-each-ref", "refs/heads/" + tree.branch], at: main).isEmpty
            && !git(["worktree", "list", "--porcelain"], at: main).contains(tree.path)
    }
    func kept(_ tree: SubWork.Tree, _ main: String) -> Bool {
        FileManager.default.fileExists(atPath: tree.path) && !git(["for-each-ref", "refs/heads/" + tree.branch], at: main).isEmpty
    }
    func backups(_ main: String) -> [String] { git(["for-each-ref", "--format=%(objectname)", "refs/ai-illuminati/tidy/"], at: main).split(separator: "\n").map(String.init) }
    _ = git(["init", "--bare", origin.path], at: base.path); _ = git(["init", "-b", "main", root.path], at: base.path)
    let main = root.path
    _ = git(["config", "user.name", "Fixture"], at: main); _ = git(["config", "user.email", "fixture@example.invalid"], at: main)
    _ = git(["remote", "add", "origin", origin.path], at: main)
    write("a\n", "a.txt", in: main); write("f1\n", "f.txt", in: main); commit(main, "First")
    _ = git(["push", "-q", "-u", "origin", "main"], at: main)
    let binding = try! ProjectProcess.inspect(main)

    // Merged by hand with plain git and pushed: in main, tidied with a backup ref at its tip.
    let merged = try! SubWork.create(binding, split: "T1", n: 1)
    write("merged\n", "m.txt", in: merged.path); commit(merged.path, "Merged work")
    let mergedTip = git(["rev-parse", "HEAD"], at: merged.path)
    // An unmerged copy, and one with uncommitted real changes.
    let open = try! SubWork.create(binding, split: "T2", n: 1)
    write("not in main\n", "o.txt", in: open.path); commit(open.path, "Unmerged")
    let real = try! SubWork.create(binding, split: "T3", n: 1)
    write("real change\n", "a.txt", in: real.path)
    // Its work is only in main as files: f.txt as a later main commit had it, g.txt new in that commit.
    let dirty = try! SubWork.create(binding, split: "T4", n: 1), clean = try! SubWork.create(binding, split: "T5", n: 1)
    _ = git(["merge", "-q", "--no-ff", "--no-edit", merged.branch], at: main)
    expect(SubWork.state(binding, merged) == .inMain, "merged into main: inMain")
    expect((try? SubWork.tidy(binding, merged)) == nil && kept(merged, main), "in main but not pushed: the copy stays")
    write("f2\n", "f.txt", in: main); write("g\n", "g.txt", in: main); commit(main, "Main has the copy's files")
    let superseding = git(["rev-parse", "HEAD"], at: main)
    write("f3\n", "f.txt", in: main); commit(main, "Main moves on")
    _ = git(["push", "-q", "origin", "main"], at: main)
    write("f2\n", "f.txt", in: dirty.path); write("g\n", "g.txt", in: dirty.path)

    expect(SubWork.state(binding, open) == .open && SubWork.state(binding, real) == .open, "unmerged or really changed: open")
    expect(SubWork.state(binding, dirty) == .superseded(superseding), "dirty files equal a main commit after the base: \(SubWork.state(binding, dirty))")
    write("f3\n", "f.txt", in: clean.path)   // what main's HEAD has now
    expect(SubWork.state(binding, clean) == .superseded(git(["rev-parse", "HEAD"], at: main)), "dirty files equal main's HEAD")

    let writing = try! ProjectWork.acquire(WorkspaceBinding(roots: [WorkspaceRoot(path: merged.path, directory: true, writable: true)], level: .execute))
    expect((try? SubWork.tidy(binding, merged)) == nil && kept(merged, main), "a copy still being written stays")
    ProjectWork.release(writing, notify: false)
    let ref = try! SubWork.tidy(binding, merged)
    expect(ref.hasPrefix("refs/ai-illuminati/tidy/") && git(["rev-parse", ref], at: main) == mergedTip && gone(merged, main), "backup ref at the tip, then folder and branch gone")
    for tree in [open, real] { expect((try? SubWork.tidy(binding, tree)) == nil && kept(tree, main), "\(tree.branch) stays") }
    expect(git(["status", "--porcelain"], at: real.path).contains("a.txt"), "its uncommitted change is untouched")
    let saved = try! SubWork.tidy(binding, dirty)
    expect(gone(dirty, main) && git(["show", saved + ":f.txt"], at: main) == "f2" && git(["show", saved + ":g.txt"], at: main) == "g"
           && git(["rev-parse", saved + "^"], at: main) == dirty.base, "the backup commit holds the dirty files on the copy's HEAD")
    expect((try? SubWork.tidy(binding, clean, dirty: false)) == nil && kept(clean, main), "dirty: false keeps a dirty copy")

    // Hand-made work trees: only inside the app's folder, merged, pushed and clean; never one the user made elsewhere.
    let chats = URL(fileURLWithPath: AccountStore.supportDir).appendingPathComponent("chats/X.work/files").path
    try! FileManager.default.createDirectory(atPath: chats, withIntermediateDirectories: true)
    let inside = chats + "/hand", outside = base.appendingPathComponent("outside").path
    _ = git(["worktree", "add", "-q", "-b", "hand", inside], at: main); _ = git(["worktree", "add", "-q", "-b", "mine", outside], at: main)
    write("hand\n", "h.txt", in: inside); commit(inside, "Hand"); write("mine\n", "u.txt", in: outside); commit(outside, "Mine")
    _ = git(["merge", "-q", "--no-edit", "hand", "mine"], at: main); _ = git(["push", "-q", "origin", "main"], at: main)
    let insidePath = URL(fileURLWithPath: inside).resolvingSymlinksInPath().path
    expect(SubWork.strays(binding, known: []).isEmpty, "a young work tree is never a stray (a copy being made has no record yet)")
    let strays = SubWork.strays(binding, known: [open.path, real.path, clean.path], olderThan: 0)
    expect(strays.map(\.path) == [insidePath] && strays.first?.branch == "hand", "only the unknown one inside the app's folder: \(strays.map(\.path))")
    let outsideTree = SubWork.Tree(path: outside, branch: "mine", base: "")
    expect((try? SubWork.tidy(binding, outsideTree, dirty: false)) == nil && FileManager.default.fileExists(atPath: outside + "/u.txt"), "outside the app's folder: untouched")
    _ = try! SubWork.tidy(binding, strays[0], dirty: false)
    expect(!FileManager.default.fileExists(atPath: inside) && git(["for-each-ref", "refs/heads/hand"], at: main).isEmpty && backups(main).count == 3, "the hand-made one went after its backup")
    expect((try? SubWork.tidy(binding, SubWork.Tree(path: main, branch: "main", base: ""))) == nil, "never the main work tree")

    // A Git error changes nothing: an unknown branch is open and its folder stays.
    let wrong = SubWork.Tree(path: open.path, branch: "sub/none/1", base: open.base)
    let before = git(["for-each-ref"], at: main)
    expect(SubWork.state(binding, wrong) == .open && (try? SubWork.tidy(binding, wrong)) == nil && git(["for-each-ref"], at: main) == before && kept(open, main),
           "a Git error: open, nothing changed")
    print("PASS: copy tidy (in main, superseded by main's files or a later main commit, backup ref first, pushed main only, hand-made only inside the app's folder, Git errors change nothing)")
}

// Auto merge's Git steps (docs/WORKTREES.md "Auto merge"): no test command, main into the copy, the project's test in the
// copy (main's config only), the merge only onto the tested main and tip, the main folder's checks, and Undo as a revert.
func testAutoMergeGit() {
    let base = URL(fileURLWithPath: AccountStore.home).appendingPathComponent("automerge-fixture-" + UUID().uuidString).resolvingSymlinksInPath()
    let root = base.appendingPathComponent("repo")
    try! FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: base) }
    func git(_ args: [String], at folder: String) -> String { try! ProjectProcess.git(args, root: folder) }
    func write(_ text: String, _ name: String, in folder: String) { try! text.write(toFile: folder + "/" + name, atomically: true, encoding: .utf8) }
    func commit(_ folder: String, _ message: String) { _ = git(["add", "-A"], at: folder); _ = git(["commit", "-q", "-m", message], at: folder) }
    let origin = base.appendingPathComponent("origin.git")
    _ = git(["init", "--bare", origin.path], at: base.path); _ = git(["init", "-b", "main", root.path], at: base.path)
    let main = root.path
    _ = git(["config", "user.name", "Fixture"], at: main); _ = git(["config", "user.email", "fixture@example.invalid"], at: main)
    _ = git(["remote", "add", "origin", origin.path], at: main)
    write("a\n", "a.txt", in: main); commit(main, "First")
    _ = git(["push", "-q", "-u", "origin", "main"], at: main)
    let binding = try! ProjectProcess.inspect(main)
    expect(SubWork.untestable(binding) != nil, "no .ai-illuminati.json: no test command")
    // The test fails while fail.txt is there.
    write(#"{"version":1,"commands":{"test":{"executable":"/bin/sh","args":["-c","test ! -e fail.txt"]}}}"#, ".ai-illuminati.json", in: main)
    commit(main, "Config")
    expect(SubWork.untestable(binding) == nil, "a test command")

    let copy = try! SubWork.create(binding, split: "A1", n: 1)
    write("work\n", "w.txt", in: copy.path); commit(copy.path, "Work")
    write("main\n", "m.txt", in: main); commit(main, "Main moves")
    let (taken, conflicts) = try! SubWork.takeMain(binding, copy)
    expect(conflicts.isEmpty && taken == git(["rev-parse", "HEAD"], at: main) && FileManager.default.fileExists(atPath: copy.path + "/m.txt"), "main went into the copy")
    expect(SubWork.test(binding, copy) == .passed, "the project's test passes in the copy")
    let tip = git(["rev-parse", "HEAD"], at: copy.path)
    write("x\n", "dirty.txt", in: main)
    expect((try? SubWork.mergeTested(binding, copy, tip: tip, main: taken, owned: [], strict: false)) == nil && !FileManager.default.fileExists(atPath: main + "/w.txt"),
           "main with uncommitted changes: refused, nothing merged")
    try! FileManager.default.removeItem(atPath: main + "/dirty.txt")
    _ = git(["switch", "-q", "-c", "side"], at: main)
    expect((try? SubWork.mergeTested(binding, copy, tip: tip, main: taken, owned: [], strict: false)) == nil, "main folder not on main: refused")
    _ = git(["switch", "-q", "main"], at: main)
    expect((try? SubWork.mergeTested(binding, copy, tip: "0000000", main: taken, owned: [], strict: false)) == nil, "the copy moved since its test: refused")
    let merge = try! SubWork.mergeTested(binding, copy, tip: tip, main: taken, owned: [], strict: false)
    expect(merge == git(["rev-parse", "HEAD"], at: main) && git(["rev-list", "--parents", "-n", "1", "HEAD"], at: main).split(separator: " ").count == 3
           && FileManager.default.fileExists(atPath: main + "/w.txt"), "merged with one merge commit")

    // Main moved after its test: nothing merged, the caller takes main in again.
    let second = try! SubWork.create(binding, split: "A2", n: 1)
    write("two\n", "t.txt", in: second.path); commit(second.path, "Two")
    let (before, _) = try! SubWork.takeMain(binding, second)
    write("later\n", "l.txt", in: main); commit(main, "Later")
    let secondTip = git(["rev-parse", "HEAD"], at: second.path)
    expect((try! SubWork.mergeTested(binding, second, tip: secondTip, main: before, owned: [], strict: false)) == nil && !FileManager.default.fileExists(atPath: main + "/t.txt"),
           "main moved: nil, nothing merged")

    // A failing test and a copy that changed the config are not merged; a conflict kept or aborted.
    write("fail\n", "fail.txt", in: second.path); commit(second.path, "Fails")
    if case .failed = SubWork.test(binding, second) {} else { expect(false, "a failing test: failed") }
    try! FileManager.default.removeItem(atPath: second.path + "/fail.txt")
    write(#"{"version":1,"commands":{"test":{"executable":"/usr/bin/true","args":[]}}}"#, ".ai-illuminati.json", in: second.path); commit(second.path, "Own config")
    if case .none = SubWork.test(binding, second) {} else { expect(false, "a copy that changed .ai-illuminati.json is not tested") }
    let third = try! SubWork.create(binding, split: "A3", n: 1)
    write("copy\n", "a.txt", in: third.path); commit(third.path, "Copy edits a")
    write("main\n", "a.txt", in: main); commit(main, "Main edits a")
    let aborted = try! SubWork.takeMain(binding, third, keep: false)
    expect(aborted.conflicts == ["a.txt"] && git(["status", "--porcelain"], at: third.path).isEmpty, "keep: false aborts the conflicted merge")
    let kept = try! SubWork.takeMain(binding, third)
    expect(kept.conflicts == ["a.txt"] && !git(["status", "--porcelain"], at: third.path).isEmpty, "kept for the copy's AI to resolve")
    expect((try? SubWork.outside(binding, second, owned: ["t.txt"])) == [".ai-illuminati.json"], "files changed outside the part")

    // Undo: a revert commit, never a reset; main keeps its history.
    let head = git(["rev-parse", "HEAD"], at: main)
    let revert = try! SubWork.revertMerge(binding, merge!)
    expect(revert == git(["rev-parse", "HEAD"], at: main) && git(["rev-parse", "HEAD^"], at: main) == head && !FileManager.default.fileExists(atPath: main + "/w.txt"),
           "Undo made a revert commit on top")
    expect((try? SubWork.revertMerge(binding, git(["rev-parse", "HEAD~2"], at: main))) == nil, "not a merge commit: refused")
    print("PASS: auto merge Git steps (no test command, main into the copy, test in the copy with main's config, merge only onto the tested main and tip, main folder checks, conflicts kept or aborted, Undo as a revert)")
}

// A new agent copy's environment (docs/WORKTREES.md): .worktreeinclude brings in ignored files only, links that leave the
// project are refused, worktreeSetup runs once in the copy, and a failing setup keeps the copy and says why.
func testCopySetup() {
    let base = URL(fileURLWithPath: AccountStore.home).appendingPathComponent("copysetup-fixture-" + UUID().uuidString).resolvingSymlinksInPath()
    let root = base.appendingPathComponent("repo"), outside = base.appendingPathComponent("outside")
    let fm = FileManager.default
    try! fm.createDirectory(at: outside, withIntermediateDirectories: true)
    func git(_ args: [String], at folder: String) -> String { try! ProjectProcess.git(args, root: folder) }
    func write(_ text: String, _ name: String, in folder: String) {
        let path = folder + "/" + name
        try! fm.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try! text.write(toFile: path, atomically: true, encoding: .utf8)
    }
    func read(_ path: String) -> String? { try? String(contentsOfFile: path, encoding: .utf8) }
    func isLink(_ path: String) -> Bool { (try? fm.attributesOfItem(atPath: path))?[.type] as? FileAttributeType == .typeSymbolicLink }
    _ = git(["init", "-b", "main", root.path], at: base.path)
    let main = root.path
    _ = git(["config", "user.name", "Fixture"], at: main); _ = git(["config", "user.email", "fixture@example.invalid"], at: main)
    _ = git(["remote", "add", "origin", base.appendingPathComponent("origin.git").path], at: main)
    write(".env.local\nmodels/\nsecret.txt\nbuild/\n*-link\n", ".gitignore", in: main)
    write("committed\n", "config.json", in: main)
    write(".env.local\nmodels/\nconfig.json\nnotignored.txt\n*-link\n", ".worktreeinclude", in: main)
    _ = git(["add", "-A"], at: main); _ = git(["commit", "-q", "-m", "First"], at: main)
    write("KEY=1\n", ".env.local", in: main); write("weights\n", "models/deep/big.bin", in: main); write("secret\n", "secret.txt", in: main)
    write("not ignored\n", "notignored.txt", in: main); write("main edit\n", "config.json", in: main)
    write("outside\n", "file.txt", in: outside.path)
    try! fm.createSymbolicLink(atPath: main + "/abs-link", withDestinationPath: outside.path + "/file.txt")
    try! fm.createSymbolicLink(atPath: main + "/up-link", withDestinationPath: "../outside/file.txt")
    try! fm.createSymbolicLink(atPath: main + "/env-link", withDestinationPath: ".env.local")
    let binding = try! ProjectProcess.inspect(main)

    // No .ai-illuminati.json: includes only.
    let one = try! SubWork.create(binding, split: "CS1", n: 1, allowDirty: true)
    expect(read(one.path + "/.env.local") == "KEY=1\n" && read(one.path + "/models/deep/big.bin") == "weights\n", "ignored files the patterns name are copied: \((try? fm.contentsOfDirectory(atPath: one.path)) ?? [])")
    expect(read(one.path + "/config.json") == "committed\n", "a tracked file is skipped (the copy keeps what is committed)")
    expect(!fm.fileExists(atPath: one.path + "/notignored.txt") && !fm.fileExists(atPath: one.path + "/secret.txt"), "untracked-not-ignored and unnamed ignored files stay out")
    expect(!isLink(one.path + "/abs-link") && !isLink(one.path + "/up-link") && !fm.fileExists(atPath: one.path + "/up-link"), "links leading out of the project are refused")
    expect(isLink(one.path + "/env-link") && (try? fm.destinationOfSymbolicLink(atPath: one.path + "/env-link")) == ".env.local", "a relative link inside the project is copied as a link")
    let note = one.setupNote ?? ""
    expect(note.contains("abs-link") && note.contains("up-link") && !note.contains("env-link") && !note.contains("failed"), "refused entries are in the note: \(note)")
    expect(git(["status", "--porcelain"], at: one.path).isEmpty, "the copy stays clean (copied files are ignored)")
    expect(CopySetup.include(main: main, copy: one.path, token: nil).copied.isEmpty, "a file already in the copy is not copied again")
    for link in ["abs-link", "up-link"] { try! fm.removeItem(atPath: main + "/" + link) }

    // worktreeSetup runs once, in the copy, with the main root named; its log is in the copy's own Git folder.
    write(#"{"version":1,"worktreeSetup":["mkdir -p build && echo ran > build/ran.txt","printf '%s' \"$AI_ILLUMINATI_PROJECT_ROOT\" > build/root.txt"]}"#, ".ai-illuminati.json", in: main)
    let two = try! SubWork.create(binding, split: "CS2", n: 1, allowDirty: true)
    let gitDir = git(["rev-parse", "--absolute-git-dir"], at: two.path)
    expect(read(two.path + "/build/ran.txt") == "ran\n" && read(two.path + "/build/root.txt") == main && !fm.fileExists(atPath: main + "/build/ran.txt"), "setup runs in the copy")
    expect(two.setupNote == nil && read(gitDir + "/" + CopySetup.logName)?.contains("$ mkdir -p build") == true && !fm.fileExists(atPath: two.path + "/" + CopySetup.logName),
           "a passing setup leaves nothing to tell and logs in the Git folder: \(two.setupNote ?? "")")

    // A failing command stops the list; the copy stays listed and the note carries the log tail.
    write(#"{"version":1,"worktreeSetup":["echo first","echo broken-step >&2; exit 3","mkdir -p build && echo never > build/never.txt"]}"#, ".ai-illuminati.json", in: main)
    let three = try! SubWork.create(binding, split: "CS3", n: 1, allowDirty: true)
    let failed = three.setupNote ?? ""
    expect(failed.contains("[Copy setup failed]") && failed.contains("exit 3") && failed.contains("broken-step") && failed.contains(CopySetup.logName), "setup failure reported with its tail: \(failed)")
    expect(fm.fileExists(atPath: three.path + "/config.json") && !fm.fileExists(atPath: three.path + "/build/never.txt")
           && git(["worktree", "list", "--porcelain"], at: main).contains(three.path), "a failed setup keeps the copy and runs nothing after the failure")
    var part = Split.Part(n: 1, room: UUID(), goal: "Do it.", owned: [], forbidden: [], interfaces: "", done: "")
    part.tree = three
    expect(Split.subQuestion(part).contains("broken-step"), "a sub-room's first question carries the setup failure")

    // A setup that runs too long is stopped at worktreeSetupTimeout.
    write(#"{"version":1,"worktreeSetupTimeout":1,"worktreeSetup":"sleep 20"}"#, ".ai-illuminati.json", in: main)
    let started = Date(), four = try! SubWork.create(binding, split: "CS4", n: 1, allowDirty: true)
    expect(Date().timeIntervalSince(started) < 10 && (four.setupNote ?? "").contains("timed out") && fm.fileExists(atPath: four.path), "a setup past its timeout is stopped and the copy kept: \(four.setupNote ?? "")")

    // The note survives the split record's save (Codable), and an older record without it still reads.
    let saved = try! JSONDecoder().decode(SubWork.Tree.self, from: JSONEncoder().encode(three))
    let old = try! JSONDecoder().decode(SubWork.Tree.self, from: Data(#"{"path":"/x","branch":"sub/a/1","base":"abc"}"#.utf8))
    expect(saved == three && old.setupNote == nil, "setupNote is saved with the tree; old records read")
    for tree in [one, two, three, four] { _ = try? ProjectProcess.git(["worktree", "remove", "--force", tree.path], root: main) }
    try? fm.removeItem(at: base)
    print("PASS: copy setup (.worktreeinclude copies ignored files only, tracked skipped, outside links refused, worktreeSetup runs in the copy, failure and timeout reported with the copy kept)")
}

// A model on this Mac picked by hand in a project chat (the only one checked, or @ it alone) works itself: a cloud AI it did
// not pick checks and commits (a checked one first, else one the app may pick by itself), shown above the answer. With no
// cloud AI it still works and nothing is committed; with hands off it stops with the reason, never quietly a cloud AI.
// A TODO list of local models only gets the same reviewer.
func testLocalLeadPicked() {
    let local = Account(id: "ll-qwen", provider: .ollama, name: "Qwen"), claude = Account(id: "ll-claude", provider: .claude, name: "LC")
    let codex = Account(id: "ll-codex", provider: .codex, name: "LG")
    expect(ChatMembers.handPickedLocal(mentioned: [], members: [local.id], accounts: [local, claude]) == local.id
           && ChatMembers.handPickedLocal(mentioned: [local.id], members: [claude.id], accounts: [local, claude]) == local.id
           && ChatMembers.handPickedLocal(mentioned: [], members: [local.id, claude.id], accounts: [local, claude]) == nil
           && ChatMembers.handPickedLocal(mentioned: [claude.id], members: [local.id], accounts: [local, claude]) == nil,
           "picked by hand: the only one checked, or @ it alone; checked with a cloud AI it is the crew's choice")
    var signedOut = AIUsage(name: "x"); signedOut.needsLogin = true
    expect(ChatMembers.localReviewer(members: [local.id, codex.id], accounts: [local, claude, codex], usage: [:], lock: nil, off: [])?.id == codex.id
           && ChatMembers.localReviewer(members: [local.id], accounts: [local, claude, codex], usage: [:], lock: nil, off: [codex.id])?.id == claude.id
           && ChatMembers.localReviewer(members: [local.id], accounts: [local, claude, codex], usage: [:], lock: nil, off: [claude.id, codex.id]) == nil
           && ChatMembers.localReviewer(members: [codex.id], accounts: [local, claude, codex], usage: [codex.id: signedOut], lock: nil, off: [])?.id == claude.id,
           "the reviewer: a checked cloud AI first, else one picked automatically; signed out or switched off ones never")

    let root = URL(fileURLWithPath: AccountStore.home).appendingPathComponent("local-lead-" + UUID().uuidString)
    try! FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    func git(_ args: [String]) -> String { try! ProjectProcess.git(args, root: root.path) }
    _ = git(["init", "-b", "main"]); _ = git(["config", "user.name", "Fixture"]); _ = git(["config", "user.email", "fixture@example.invalid"])
    _ = git(["remote", "add", "origin", root.path + "/unused-origin"])
    try! "One\n".write(to: root.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
    _ = git(["add", "README.md"]); _ = git(["commit", "-m", "Initial"])
    let initialHead = git(["rev-parse", "HEAD"])
    let model = AppModel()
    model.accounts = [local, claude, codex]
    model.localEnabled = true
    let chat = Discussion(model: model)
    chat.configure { $0.mode = 0 }
    let project = try! ProjectProcess.inspect(root.path)
    chat.change(chat.currentID) { $0.workspace = WorkspaceBinding(roots: [WorkspaceRoot(path: root.path, directory: true)], project: project) }
    let room = chat.currentID
    var asked: [String] = []
    var localFailure: ModelFailure?
    chat.fakeModels.onWorkspace = { account, prompt, _, _, _ in recording {
        if prompt.hasPrefix("[REVIEW]") { return .success("No issues") }
        asked.append(account.id)
        if account.provider == .ollama {
            if let localFailure { return .failure(localFailure) }
            try! "Local edit\n".write(to: root.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
            return .success("Local done.")
        }
        return .success("Checked by \(account.name).")
    } }
    func settle() {
        let deadline = Date().addingTimeInterval(30)
        while Date() < deadline && chat.anyRunning { RunLoop.main.run(until: Date().addingTimeInterval(0.03)) }
        expect(!chat.anyRunning, "the local project turn finished")
    }
    func run(_ mentioned: [String] = [], forced: RouteChoice? = nil) -> ChatTurn? {
        recording { asked = [] }
        let refused = chat.startTurn(room: room, question: "README 고쳐", mentioned: mentioned, forced: forced)
        expect(refused == nil, "the local project turn starts: \(refused ?? "")")
        settle()
        return chat.conversation(room).turns.last
    }
    LocalHands.set(true, for: local)
    defer { LocalHands.set(false, for: local) }

    // Only the local model checked: it works, a cloud AI the app picks checks and commits.
    chat.toggleMember(local.id, room: room)
    let alone = run()
    let auto = recording { asked }
    expect(auto.count == 2 && auto[0] == local.id && [claude.id, codex.id].contains(auto[1]) && alone?.route == .work
           && alone?.routeNote?.contains("Qwen") == true && alone?.routeNote?.contains(L("(자동) 검수", "(auto) reviews")) == true
           && alone?.final?.contains("Local done.") == true && alone?.final?.contains("Checked by") == true,
           "only the local model checked: it works, a cloud AI picked automatically checks: \(auto) \(alone?.routeNote ?? "-") \(alone?.error ?? "")")

    // @ the local model with a cloud AI checked: that one checks, not marked automatic.
    chat.toggleMember(local.id, room: room); chat.toggleMember(codex.id, room: room)
    let mention = run([local.id])
    let byMention = recording { asked }
    expect(byMention == [local.id, codex.id] && mention?.routeNote?.contains("LG") == true && mention?.routeNote?.contains(L("(자동)", "(auto)")) == false,
           "@ the local model: it works, the checked cloud AI checks: \(byMention) \(mention?.routeNote ?? "-")")
    chat.toggleMember(codex.id, room: room); chat.toggleMember(local.id, room: room)
    let forced = run([local.id], forced: .work)
    expect(recording { asked } == auto && forced?.routeNote?.contains(L("(자동)", "(auto)")) == true,
           "/work and @ local: the automatically picked reviewer appears on the work route")

    // No cloud AI can check: the local model still works, nothing is committed, and it says why.
    _ = git(["restore", "README.md"])
    model.latestUsage = [claude.id: signedOut, codex.id: signedOut]
    let unchecked = run()
    expect(recording { asked } == [local.id] && unchecked?.error?.contains("commit") == true
           && unchecked?.routeNote?.contains(L("commit 안 함", "not committed")) == true
           && unchecked?.workspaceChanges?.isEmpty == false && git(["rev-parse", "HEAD"]) == initialHead
           && git(["diff", "--name-only"]) == "README.md",
           "no reviewer: the local model works alone and does not commit: \(recording { asked }) \(unchecked?.error ?? "-")")
    model.latestUsage = [:]

    recording { localFailure = .failed("fixture local server error") }
    let failed = run()
    expect(recording { asked } == [local.id] && failed?.error?.contains("fixture local server error") == true,
           "a local run failure ends the turn: \(recording { asked }) \(failed?.error ?? "-")")
    recording { localFailure = nil }

    // Hands off: nobody answers in its place; the reason is shown.
    LocalHands.set(false, for: local)
    let handless = run()
    expect(recording { asked }.isEmpty && handless?.error?.contains(L("손 (파일 고치기)", "Hands (edit files)")) == true,
           "hands off: stops with the reason, no cloud AI takes over: \(recording { asked }) \(handless?.error ?? "-")")

    // A TODO list of local models only: the local model with hands leads, a cloud AI picked automatically reviews.
    expect(chat.crew(lock: nil, allowed: [local.id], local: false) == nil
           && chat.noCrew([local.id], lock: nil).contains(L("손 (파일 고치기)", "Hands (edit files)")), "local-only list without hands: waits and says why")
    LocalHands.set(true, for: local)
    let todo = chat.crew(lock: nil, allowed: [local.id], local: false)
    expect(todo?.lead.id == local.id && [claude.id, codex.id].contains(todo?.reviewer?.id ?? ""), "local-only list: the local model leads, a cloud AI reviews")
    let savedStore = TodoStore.shared
    let store = TodoStore(url: root.deletingLastPathComponent().appendingPathComponent("local-lead-todo-\(UUID()).json"))
    TodoStore.shared = store
    defer { TodoStore.shared = savedStore }
    let item = try! store.add(title: "local list", project: project, projectName: "Local lead")
    try! store.setList(item.listID, accounts: [local.id])
    let scheduler = TodoScheduler(discussion: chat, store: store)
    recording { asked = [] }
    scheduler.startNow()
    settle()
    let todoTurn = store.current.item(item.id)?.room.flatMap { chat.conversation($0).turns.last }
    expect(recording { asked } == [local.id, todo?.reviewer?.id ?? ""]
           && todoTurn?.route == .work && todoTurn?.routeNote?.contains(L("(자동)", "(auto)")) == true
           && todoTurn?.final?.contains("Checked by") == true,
           "local-only list starts a TODO with its selected local writer and automatic reviewer: \(recording { asked })")
    model.latestUsage = [claude.id: signedOut, codex.id: signedOut]
    expect(chat.crew(lock: nil, allowed: [local.id], local: false) == nil, "local-only list with no cloud AI to check: waits")
    model.latestUsage = [:]
    print("PASS: a local model picked by hand works with a cloud reviewer picked for it (checked or automatic), alone without one, never handed over quietly; TODO lists of local models only")
}

// paper_check after an answer (paper plan ②): the app runs its own copy when the answer changed the manuscript or results;
// errors go back to the same AI once, and the result is kept with the answer.
func testPaperProject() {
    let fm = FileManager.default
    let savedSource = PaperProject.source, savedCSL = PaperProject.cslURL
    PaperProject.source = URL(fileURLWithPath: fm.currentDirectoryPath).appendingPathComponent("tools/paper"); PaperProject.cslURL = nil
    let root = URL(fileURLWithPath: AccountStore.home).appendingPathComponent("paper-project-" + UUID().uuidString)
    defer { PaperProject.source = savedSource; PaperProject.cslURL = savedCSL; try? fm.removeItem(at: root) }
    let report = """
    ERROR manuscript/main.md:3: [[9.9 mm|theory.x]]: text says 9.9, results say 1 (tol 0.05)
    WARN  manuscript/main.md:4: open placeholder [TBD: width]
    WARN  manuscript/main.md:5: interpretation not yet approved by the author ([해석] → [해석✓])
    WARN  manuscript/main.md:6: open placeholder [ref?]
    WARN  manuscript/main.md:7: @kang2020: no supporting quote in sources/citations.tsv (key, page, quote, claim)
    paper_check: 1 errors, 4 warnings, 0 notes
    """
    let parsed = PaperProject.parse(report)
    expect(parsed?.errors == 1 && parsed?.warnings == 4 && parsed?.tbd == 1 && parsed?.interpretations == 1 && parsed?.refs == 1 && parsed?.unquoted == 1
           && parsed?.lines.first?.hasPrefix("manuscript/main.md:3") == true && PaperProject.parse("Traceback (most recent call last)") == nil,
           "the report is counted: \(String(describing: parsed))")

    try! fm.createDirectory(at: root, withIntermediateDirectories: true)
    let added = try! PaperProject.scaffold(root.path)
    expect(added.contains("PAPER.md") && added.contains("tools/paper_check.py") && (try! PaperProject.scaffold(root.path)).isEmpty, "scaffold adds once, never twice")
    func git(_ args: [String]) -> String { try! ProjectProcess.git(args, root: root.path) }
    _ = git(["init", "-b", "main"]); _ = git(["config", "user.name", "Fixture"]); _ = git(["config", "user.email", "fixture@example.invalid"])
    _ = git(["remote", "add", "origin", root.path + "/unused-origin"])
    try! #"{"x": {"value": 1.0, "unit": "mm"}}"#.write(to: root.appendingPathComponent("results/theory.json"), atomically: true, encoding: .utf8)
    _ = git(["add", "-A"]); _ = git(["commit", "-qm", "Template"])
    let head = PaperProject.head(root.path)
    expect(PaperProject.check(root: root.path)?.errors == 0 && !PaperProject.touched(root: root.path, since: head), "the template passes; nothing changed yet")

    let claude = Account(id: "paper-claude", provider: .claude, name: "C")
    let model = AppModel(); model.accounts = [claude]
    let chat = Discussion(model: model)
    chat.configure { $0.mode = 0; $0.soloAccountID = claude.id }
    chat.change(chat.currentID) { $0.workspace = WorkspaceBinding(roots: [WorkspaceRoot(path: root.path, directory: true)], project: try! ProjectProcess.inspect(root.path)) }
    chat.routeJudge = { _ in (.work, "Judge") }
    let main = root.appendingPathComponent("manuscript/main.md")
    var fixPrompts: [String] = []
    chat.fakeModels.onWorkspace = { _, prompt, _, _, _ in
        if prompt.contains("[paper_check found") {
            fixPrompts.append(prompt)
            try! "The width is [[1.0 mm|theory.x]].\n".write(to: main, atomically: true, encoding: .utf8)
            return .success("Fixed the width.")
        }
        if prompt.contains("README ONLY") {
            try! "readme\n".write(to: root.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
            return .success("README done.")
        }
        try! "The width is [[9.9 mm|theory.x]].\n".write(to: main, atomically: true, encoding: .utf8)
        return .success("Wrote the width.")
    }
    func spin(_ seconds: TimeInterval, _ done: () -> Bool) -> Bool {
        let until = Date().addingTimeInterval(seconds)
        while Date() < until && !done() { RunLoop.main.run(until: Date().addingTimeInterval(0.03)) }
        return done()
    }
    chat.draft = "write the width"; chat.send()
    expect(spin(60) { !chat.anyRunning && chat.current.turns.last?.final != nil }, "the paper turn ends within 60 s")
    var turn = chat.current.turns.last
    expect(fixPrompts.count == 1 && fixPrompts[0].contains("theory.x") && fixPrompts[0].contains("Do not report the work as done"),
           "the error goes back to the same AI once: \(fixPrompts.count)")
    expect(turn?.paperCheck?.errors == 0 && turn?.final?.contains("Wrote the width.") == true && turn?.final?.contains("Fixed the width.") == true,
           "after the fix the check is clean and both replies show: \(turn?.final ?? "") \(String(describing: turn?.paperCheck))")
    let saved = try? JSONDecoder().decode(ChatTurn.self, from: JSONEncoder().encode(turn!))
    expect(saved?.paperCheck == turn?.paperCheck, "the check is saved with the turn")
    _ = git(["add", "-A"]); _ = git(["commit", "-qm", "Width"])
    chat.draft = "README ONLY"; chat.send()
    expect(spin(60) { !chat.anyRunning && chat.current.turns.last?.final == "README done." }, "the second turn ends within 60 s")
    turn = chat.current.turns.last
    expect(turn?.paperCheck == nil && fixPrompts.count == 1, "an answer that leaves the manuscript and results alone runs no check")
    // An error the AI does not fix stays visible: the work is not done.
    chat.fakeModels.onWorkspace = { _, _, _, _, _ in
        try! "The width is [[5 mm|theory.x]].\n".write(to: main, atomically: true, encoding: .utf8)
        return .success("Changed it.")
    }
    chat.draft = "break it"; chat.send()
    expect(spin(60) { !chat.anyRunning && chat.current.turns.last?.paperCheck != nil }, "the third turn ends within 60 s")
    expect(chat.current.turns.last?.paperCheck?.errors == 1, "an error left is kept with the answer")
    // The error left reaches the next answer even when it is not the next turn that ran a check, and is checked again first.
    _ = git(["add", "-A"]); _ = git(["commit", "-qm", "Broken"])
    var prompts: [String] = []
    chat.fakeModels.onWorkspace = { _, prompt, _, _, _ in prompts.append(prompt); return .success("Noted.") }
    for _ in 0..<2 {
        chat.draft = "only talk"; chat.send()
        expect(spin(60) { !chat.anyRunning && chat.current.turns.last?.final == "Noted." }, "a talking turn ends within 60 s")
    }
    expect(prompts.count == 2 && prompts.allSatisfy { $0.contains("[paper_check before this answer: 1 errors left") && $0.contains("theory.x") },
           "the errors left reach every next answer until a check is clean: \(prompts.map { $0.contains("[paper_check before") })")
    expect(prompts.allSatisfy { $0.contains("[Paper state from PAPER.md") && $0.contains("Current stage:\n0 start") },
           "every answer gets PAPER.md's status and current stage (⑥)")
    try! "The width is [[1.0 mm|theory.x]].\n".write(to: main, atomically: true, encoding: .utf8)
    _ = git(["add", "-A"]); _ = git(["commit", "-qm", "Fixed by hand"])
    chat.draft = "only talk"; chat.send()
    expect(spin(60) { !chat.anyRunning && prompts.count == 3 && chat.current.turns.last?.final == "Noted." }, "the turn after a hand fix ends within 60 s")
    expect(prompts.count == 3 && !prompts[2].contains("[paper_check before"), "an error the author fixed by hand is not sent again")
    // A saved check from an older app (fewer fields) still reads, so the chat file stays readable.
    let old = try? JSONDecoder().decode(PaperProject.Check.self, from: Data(#"{"errors": 2, "lines": ["x"]}"#.utf8))
    expect(old?.errors == 2 && old?.tbd == 0 && old?.lines == ["x"], "an older saved check reads with defaults: \(String(describing: old))")
    // Linking a Git folder without PAPER.md says it is a plain project.
    let plain = URL(fileURLWithPath: AccountStore.home).appendingPathComponent("plain-" + UUID().uuidString)
    try! fm.createDirectory(at: plain, withIntermediateDirectories: true); defer { try? fm.removeItem(at: plain) }
    expect(ProjectCreator.paperSummary(nil, start: .link(plain.path)).contains("paper_check") && !ProjectCreator.paperSummary(nil, start: .link(root.path)).contains("paper_check"),
           "the link card tells a plain Git folder from a paper one")
    // A linked Git folder that this answer turns into a paper is checked at the end of the same answer.
    let gitPlain = URL(fileURLWithPath: AccountStore.home).appendingPathComponent("plain-git-" + UUID().uuidString)
    try! fm.createDirectory(at: gitPlain, withIntermediateDirectories: true); defer { try? fm.removeItem(at: gitPlain) }
    func git2(_ args: [String]) { _ = try! ProjectProcess.git(args, root: gitPlain.path) }
    git2(["init", "-b", "main"]); git2(["config", "user.name", "Fixture"]); git2(["config", "user.email", "fixture@example.invalid"])
    git2(["remote", "add", "origin", gitPlain.path + "/unused-origin"])
    try! "notes\n".write(to: gitPlain.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
    git2(["add", "-A"]); git2(["commit", "-qm", "Start"])
    let chat2 = Discussion(model: model)
    chat2.configure { $0.mode = 0; $0.soloAccountID = claude.id }
    chat2.change(chat2.currentID) { $0.workspace = WorkspaceBinding(roots: [WorkspaceRoot(path: gitPlain.path, directory: true)], project: try! ProjectProcess.inspect(gitPlain.path)) }
    chat2.routeJudge = { _ in (.work, "Judge") }
    chat2.fakeModels.onWorkspace = { _, prompt, _, _, _ in
        if prompt.contains("[paper_check found") { return .success("Needs the author.\n<needs-you>Which width?</needs-you>") }
        _ = try! PaperProject.scaffold(gitPlain.path)
        try! #"{"x": {"value": 1.0, "unit": "mm"}}"#.write(to: gitPlain.appendingPathComponent("results/theory.json"), atomically: true, encoding: .utf8)
        try! "The width is [[9.9 mm|theory.x]].\n".write(to: gitPlain.appendingPathComponent("manuscript/main.md"), atomically: true, encoding: .utf8)
        return .success("Started the paper.")
    }
    chat2.draft = "make it a paper"; chat2.send()
    expect(spin(60) { !chat2.anyRunning && chat2.current.turns.last?.paperCheck != nil }, "the turn that made the paper is checked within 60 s")
    expect(chat2.current.turns.last?.paperCheck?.errors == 1 && chat2.current.turns.last?.inputRequest == "Which width?",
           "a new paper's errors show at once, and the fix reply's request is kept: \(String(describing: chat2.current.turns.last?.inputRequest))")
    // Stage 2. ⑥ PAPER.md's state: status, current stage and next steps, cut short; nothing for a plain folder or a linked PAPER.md.
    let paperMD = root.appendingPathComponent("PAPER.md")
    var paperText = try! String(contentsOf: paperMD, encoding: .utf8)
    paperText = paperText.replacingOccurrences(of: "## Next steps\n- ", with: "## Next steps\n1. Draw Fig. 2(a)\n2. Author: raw data paths\n- ")
    paperText = paperText.replacingOccurrences(of: "| C1 |  |  | open / supported / dropped |",
                                               with: "| C1 | Width is 0.36 λ | results/theory.json | supported |\n| C2 | Depth law |  | open |")
    paperText = paperText.replacingOccurrences(of: "| fig | shows | made by | data status |\n|---|---|---|---|", with: "| fig | shows | made by | data status |\n|---|---|---|---|\n| 1 | concept | illustrations/fig1.py | done |")
    try! paperText.write(to: paperMD, atomically: true, encoding: .utf8)
    let brief = PaperProject.brief(root.path) ?? ""
    expect(brief.contains("Status: DRAFT v0") && brief.contains("Current stage:\n0 start") && brief.contains("1. Draw Fig. 2(a)") && PaperProject.brief(plain.path) == nil,
           "the brief has the status, stage and next steps: \(brief)")
    let linked = URL(fileURLWithPath: AccountStore.home).appendingPathComponent("paper-linked-" + UUID().uuidString)
    try! fm.createDirectory(at: linked.appendingPathComponent("manuscript"), withIntermediateDirectories: true); defer { try? fm.removeItem(at: linked) }
    try! fm.createSymbolicLink(at: linked.appendingPathComponent("PAPER.md"), withDestinationURL: paperMD)
    expect(PaperProject.brief(linked.path) == nil, "a PAPER.md that is a link is not read")
    // ⑦ The state for project info: stage, next steps, claims with evidence, figures, the check and the open sentences.
    try! "The width is [[1.0 mm|theory.x]]. So the focus is small. [해석]\nIt is deep. [해석] Done.\n".write(to: main, atomically: true, encoding: .utf8)
    _ = git(["add", "-A"]); _ = git(["commit", "-qm", "Interpretations"])
    let status = PaperProject.status(root.path)
    expect(status.stage?.hasPrefix("0 start") == true && status.next.prefix(2) == ["Draw Fig. 2(a)", "Author: raw data paths"]
           && status.claims.map(\.id) == ["C1", "C2"] && status.claims[0].evidence == "results/theory.json" && status.claims[1].evidence.isEmpty
           && status.claims[0].status == "supported" && status.figures.map(\.id) == ["1"] && status.check?.errors == 0 && status.check?.interpretations == 2
           && status.pending.count == 2, "project info's paper state: \(status)")
    // ⑧ Approve marks [해석✓] and commits that file alone; the sentence keeps its id while lines move.
    let found = PaperProject.interpretations(root.path) ?? []
    expect(found.map(\.shown) == ["So the focus is small.", "It is deep."] && found.allSatisfy { $0.root == root.path && $0.file == "manuscript/main.md" },
           "the open sentences are listed: \(found.map(\.shown))")
    expect((try? PaperProject.decide(found[0], approve: true)) == .done(committed: true), "approve is written and committed")
    var text = try! String(contentsOf: main, encoding: .utf8)
    expect(text.contains("So the focus is small. [해석✓]") && text.contains("It is deep. [해석] Done.") && git(["status", "--porcelain"]).isEmpty
           && git(["log", "-1", "--format=%s"]).hasPrefix("Author approves interpretation (manuscript/main.md:1)"), "only that mark changed, committed: \(text)")
    // A sentence edited since the listing is left alone.
    try! "Intro line.\nThe width is [[1.0 mm|theory.x]]. So the focus is small. [해석✓]\nIt was deep. [해석] Done.\n".write(to: main, atomically: true, encoding: .utf8)
    expect((try? PaperProject.decide(found[1], approve: false)) == .changed, "a changed sentence is not marked")
    let moved = PaperProject.interpretations(root.path) ?? []
    // Reject on a dirty file: written, not committed; paper_check reports it as an error until the AI rewrites it.
    expect(moved.count == 1 && moved[0].line == 3, "the new listing follows the edit: \(moved.map(\.line))")
    expect((try? PaperProject.decide(moved[0], approve: false)) == .done(committed: false), "reject on a file with other changes is not committed")
    text = try! String(contentsOf: main, encoding: .utf8)
    let rejected = PaperProject.check(root: root.path)
    let rejectedShown = rejected?.summary.contains("거절된 [해석] 1") == true || rejected?.summary.contains("1 rejected [해석]") == true
    expect(text.contains("It was deep. [해석✗] Done.") && rejected?.rejected == 1 && (rejected?.errors ?? 0) >= 1 && rejectedShown,
           "a rejected sentence is a paper_check error: \(String(describing: rejected))")
    _ = git(["add", "-A"]); _ = git(["commit", "-qm", "Rejected"])
    // The next answer gets the rejected sentence though the last check it ran had no errors, and a file that became a link
    // out of the folder is never marked.
    expect(PaperProject.hasRejected(root.path), "the rejected sentence is seen")
    prompts = []
    chat.fakeModels.onWorkspace = { _, prompt, _, _, _ in prompts.append(prompt); return .success("Noted.") }
    chat.draft = "only talk"; chat.send()
    expect(spin(60) { !chat.anyRunning && prompts.count == 1 && chat.current.turns.last?.final == "Noted." }, "the turn after a rejection ends within 60 s")
    expect(prompts.first?.contains("[paper_check before this answer:") == true && prompts.first?.contains("rejected by the author") == true,
           "the rejected sentence reaches the next answer to rewrite")
    let outside = URL(fileURLWithPath: AccountStore.home).appendingPathComponent("paper-outside-" + UUID().uuidString)
    try! fm.createDirectory(at: outside, withIntermediateDirectories: true); defer { try? fm.removeItem(at: outside) }
    try! "Far away. [해석]\n".write(to: outside.appendingPathComponent("main.md"), atomically: true, encoding: .utf8)
    let farItem = PaperProject.Interpretation(root: root.path, file: "manuscript/far/main.md", line: 1, index: 0, sentence: "Far away.", shown: "Far away.")
    try! fm.createSymbolicLink(at: root.appendingPathComponent("manuscript/far"), withDestinationURL: outside)
    expect((try? PaperProject.decide(farItem, approve: true)) == .changed && (try! String(contentsOf: outside.appendingPathComponent("main.md"), encoding: .utf8)) == "Far away. [해석]\n",
           "a sentence behind a link out of the folder is never marked")
    try! fm.removeItem(at: root.appendingPathComponent("manuscript/far"))
    // The inbox row (Mac and phone): one per paper with its first open sentence; the phone's Allow approves it.
    try! "So the focus is small. [해석]\nIt is deep. [해석]\n".write(to: main, atomically: true, encoding: .utf8)
    _ = git(["add", "-A"]); _ = git(["commit", "-qm", "Two open"])
    var listed = false
    PaperInbox.shared.refresh(root: root.path, room: chat.currentID) { listed = true }
    expect(spin(30) { listed } && PaperInbox.shared.papers.first { $0.root == root.path }?.items.count == 2, "the paper's sentences reach the inbox")
    let paper = PaperInbox.shared.papers.first { $0.root == root.path }!
    let inbox = Inbox.make(requests: [], todos: TodoData(), conversations: [], running: [], papers: PaperInbox.shared.papers)
    expect(inbox.check.contains { if case .interpretation(let p) = $0 { return p.root == root.path }; return false }, "the Mac inbox has the paper's row")
    let row = RemoteChats.inbox(chat).first { $0["approval"] as? String == paper.items[0].id.uuidString }
    expect(row?["kind"] as? String == "knowledge" && (row?["detail"] as? String)?.contains("So the focus is small.") == true, "the phone shows it as an Apply/Reject card: \(String(describing: row))")
    expect(RemoteChats.decide(chat, id: paper.items[0].id, allow: true) == nil && (try! String(contentsOf: main, encoding: .utf8)).contains("small. [해석✓]"),
           "the phone's Allow approves the sentence")
    expect(PaperInbox.shared.papers.first { $0.root == root.path }?.items.first?.shown == "It is deep.", "the next sentence shows at once")
    listed = false
    PaperInbox.shared.refresh(root: root.path, room: chat.currentID) { listed = true }
    _ = spin(30) { listed }
    expect(PaperInbox.shared.decide(PaperInbox.shared.papers.first { $0.root == root.path }!.items[0].id, approve: true, discussion: chat) == ""
           && PaperInbox.shared.papers.first { $0.root == root.path } == nil, "the last approval takes the paper out of the inbox")
    // The test home is shared: a chat left waiting on the user would show in later tests' Inbox checks.
    chat.removeChats([chat.current]); chat2.removeChats([chat2.current])
    print("PASS: paper project (report counts, scaffold once, check after a changed manuscript, one fix round, nothing for other files, errors left are kept and carried, old checks read, link card, a folder made a paper, PAPER.md brief, paper state, [해석] approve/reject, inbox and phone rows)")
}

// A TODO's goal (ChatGoal.todoItems, TODO Goal 1/4): the app reads the checklist from the detail, the steps' numbered lines then
// the done list, never the decisions' or the checked code's lines; the user's change requests come at the end, once each.
func testTodoGoalItems() {
    let done = L("완료 기준: ", "Done when: ")
    // Two real details from the board (Goal 카드 1/3, 의견 요약 칩 1/4).
    let card = #"""
    목표와 이유
    채팅 Goal(8058872, app/modules/AIChat/ChatGoal.swift)이 지금은 헤더 아래 GoalStrip으로 떠 있다. 사용자와 정한 안은 C다.

    확인한 코드 (2026-12-22, HEAD 4d0d467)
    - GoalStrip: ChatGoal.swift:402–453. 헤더 아래에 붙어 있다(ChatWindow.swift:1094–1097).
    - 버튼 동작: pauseGoal / continueGoal / dropGoal (ChatGoal.swift:374–395). 이 동작은 바꾸지 않는다.

    할 일
    1. ChatGoal.Item에 started: Date?, ended: Date?를 추가한다. Codable이므로 예전 채팅은 nil로 읽혀야 한다.
    2. GoalStrip 자리에 GoalDock을 새로 만든다(같은 파일 ChatGoal.swift). 표시 조건은 기존과 같다: goal != nil && finishedAt == nil.
       - 접힘(기본): 한 줄로 [target 아이콘] "Goal d/N" · 진행 중 항목 "#n 짧은 제목" · 경과 시간 · [chevron] [Pause 또는 계속] [… 메뉴].
       - 펼침: 첫 줄은 "Goal d/N · 제목"과 버튼. 항목이 6줄을 넘으면 ScrollView로 높이를 제한한다.
       - ✕는 … 메뉴 안 "Goal 끝내기 (남은 항목은 하지 않아요)"로 옮긴다(dropGoal).
    3. 배치: 헤더 아래 GoalStrip 호출(ChatWindow.swift:1094–1097)을 지운다. GoalDock은 composer 바로 앞에 넣는다.
    4. 진행 줄(sub): Goal 항목에는 sub가 없다. 데이터 연결 필드(step→항목 번호)는 만들지 않는다.

    정해진 결정 (다시 묻지 말 것)
    - 안은 C로 확정. 목록은 하나(Goal 항목), 계층형 아님.
    - ✕는 … 메뉴 안. 기본은 접힘. iPhone은 이번에 하지 않는다.

    건드리지 말 것
    - Goal 엔진 동작(ProjectChat.swift 루프, goal_set/goal_update 규칙, 진전 판정, 자동 재개).
    - iPhone 쪽 코드.

    완료 기준 (확인 방법)
    - Goal이 있는 채팅에서 카드가 입력창 바로 위에 있고, 폭이 입력창과 같으며(760), 헤더 아래에는 아무것도 없다.
    - 접힘/펼침 전환, Pause/계속, … 메뉴의 끝내기가 기존 함수로 동작한다.
    - 예전 채팅 JSON(started/ended 없음)이 그대로 열린다. 디코딩 테스트를 testChatGoal에 추가한다.
    - 상태 전환 시 started/ended가 기록되는지 단위 테스트한다(doing→done, blocked→todo로 돌아가면 ended 지움).
    - AGENTS.md에 등록된 테스트·빌드 명령이 통과한다.
    - commit과 push까지 한다. CHANGELOG Beta에 한 줄을 추가한다.

    참고: 시안 그림과 결정 과정은 chat:A5C3F631-55DE-4DE6-80AD-311AB9CC3FB9(이 채팅)의 마지막 몇 답에 있다.
    """#
    let chips = #"""
    목표와 이유
    Opinion 모드에서 여러 AI가 답하고 요약(digest)이 붙으면, 지금은 요약 아래 각 AI 답이 접혀 있다. UI는 바꾸지 않는다.

    이미 있는 것(확인함)
    - app/modules/AIChat/Route.swift:480-540: digestTimeout, digestWriter, digestPrompt(question:answers:rules:), digestOpinions(...).
    - 테스트: tools/tests/project_work.swift:637, 2194, 2206 근처에 opinion digest 테스트가 있다.

    할 일
    1. digestPrompt 끝에 지시 추가: 요약 본문 뒤 마지막에 정확히 아래 형식의 블록을 붙이게 한다.
       [stances]
       <답 제목에 쓴 이름 그대로>=<입장 1~3단어, 사용자 메시지 언어>
       (답한 AI마다 한 줄. 예: Claude (학교)=찬성, Gemini=반대, ChatGPT (개인)=조건부 찬성.)
    2. Route.swift에 static func splitStances(_ raw: String, names: [String]) -> (text: String, stances: [String: String]?)를 만든다. 규칙:
       - 마지막 "[stances]" 줄 이후를 블록으로 본다(대소문자 무시, 앞뒤 공백 허용).
       - 받은 줄이 하나도 없으면 stances = nil. 블록이 없으면 text 그대로, stances nil.
    3. ChatTurn에 public var digestStances: [String: String]? 추가. Codable 기본 동작으로 옛 기록은 nil.
    4. digestOpinions: ChatStateFiles.extract 뒤의 text에 splitStances를 적용하고, t.digest에는 블록을 뺀 text를 저장한다.
    5. 키 이름 일치 확인: digestPrompt에 넘기는 이름과 DigestedAnswers가 받는 order가 같은 문자열인지 코드에서 확인한다.
    6. 테스트 추가(project_work.swift의 기존 opinion digest 테스트 옆): 정상 블록, 블록 없음, 모르는 이름 섞임.
    7. 테스트: zsh tools/tests/run_mode2.sh --affected <바꾼 파일들>, 통과 후 commit·push.

    결정 사항(묻지 말고 이대로)
    - 형식이 깨지면 조용히 nil로 둔다(에러 표시 없음). 칩은 이름만 보이게 된다.

    건드리지 말 것
    - digestWriter 선택 로직, digestTimeout, opinionDigest 설정, ChatWindow UI, NotesPanel.

    완료 기준
    - 새 테스트 포함 --affected 테스트 통과, digest 텍스트에 [stances] 블록이 남지 않고 digestStances에 저장됨이 테스트로 확인됨, commit·push 완료.
    """#
    let a = ChatGoal.todoItems(detail: card), b = ChatGoal.todoItems(detail: chips)
    expect(a?.count == 10 && a?.first?.text.hasPrefix("ChatGoal.Item에 started: Date?, ended: Date?를 추가한다.") == true
           && a?[3].text.hasPrefix("진행 줄(sub):") == true && a?[4].text == done + "Goal이 있는 채팅에서 카드가 입력창 바로 위에 있고, 폭이 입력창과 같으며(760), 헤더 아래에는 아무것도 없다."
           && a?.last?.text == done + "commit과 push까지 한다. CHANGELOG Beta에 한 줄을 추가한다.", "Goal 카드 1/3: four steps, then six done lines")
    expect(a?.map(\.id) == Array(1...10) && a?.allSatisfy({ $0.origin == "todo" && $0.state == .todo }) == true
           && a?.contains(where: { $0.text.contains("접힘(기본)") || $0.text.contains("안은 C로") || $0.text.contains("GoalStrip: ") }) == false,
           "sub-points, decisions and checked code are not items")
    expect(b?.count == 8 && b?.first?.text == "digestPrompt 끝에 지시 추가: 요약 본문 뒤 마지막에 정확히 아래 형식의 블록을 붙이게 한다."
           && b?[6].text == "테스트: zsh tools/tests/run_mode2.sh --affected <바꾼 파일들>, 통과 후 commit·push."
           && b?.last?.text == done + "새 테스트 포함 --affected 테스트 통과, digest 텍스트에 [stances] 블록이 남지 않고 digestStances에 저장됨이 테스트로 확인됨, commit·push 완료."
           && b?.contains(where: { $0.text.contains("[stances]") && !$0.text.hasPrefix(done) }) == false, "의견 요약 칩 1/4: seven steps and one done line")
    // A split piece's detail (Todo.swift: "…\n\nDone when: X\nFiles: a").
    expect(ChatGoal.todoItems(detail: "Parse the detail.\n\nDone when: swift test passes\nFiles: a.swift, b.swift")?.map(\.text) == [done + "swift test passes"],
           "a split piece: its done line is the one item")
    expect(ChatGoal.todoItems(detail: "그냥 고쳐줘.\n1. 섹션 밖의 번호 줄\n- 섹션 밖의 줄") == nil && ChatGoal.todoItems(detail: "할 일\n\n완료 기준\n") == nil
           && ChatGoal.todoItems(detail: "") == nil, "no section or an empty one: nil (the AI's goal_set)")
    expect(ChatGoal.todoItems(detail: "할 일\n1. a\n   - sub\n  2. indented\n   3) deeper\n2. b\n정해진 결정\n- not an item\n3. not a step\n완료 기준\n- c\n  - c's sub\n- d")?.map(\.text)
           == ["a", "b", done + "c", done + "c's sub", done + "d"], "indented steps and the decisions' lines are dropped; every done line counts")
    expect(ChatGoal.todoItems(detail: "할 일 — 구현\n1. a\n할 일은 이렇게 정했다.\n2. b\n완료 기준 및 검증 방법\n- c\nDone when: src/**/*.swift 검사\n**Done when:** d")?.map(\.text)
           == ["a", "b", done + "c", done + "src/**/*.swift 검사", done + "d"], "a head with a few words of its own; a sentence is not one; the inline line is kept as written")
    expect(ChatGoal.todoItems(detail: "## Steps\n1) a\n2/ b\nTo do this right, read X first.\n3. c\n1.5 GB is not a step\n**Definition of done (checks):**\n* d\n• e\n```\n1. code\n```")?.map(\.text)
           == ["a", "b", "c", done + "d", done + "e"], "English heads, other numberings, a sentence that starts like a head, code blocks")
    let many = ChatGoal.todoItems(detail: "할 일\n" + (1...45).map { "\($0). step \($0)" }.joined(separator: "\n") + "\n완료 기준\n- tests pass")
    expect(many?.count == ChatGoal.maxItems && many?.last?.id == 40 && many?.last?.text == "step 40", "over 40: the first 40")
    // The goal a run starts with: the TODO's key, the app as maker; a split's finish reads its own plan and done line.
    let id = UUID()
    let whole = ChatGoal.forTodo(id: id, piece: nil, title: String(repeating: "제", count: 200), detail: chips, finishDone: nil, finishDetail: nil)
    expect(whole?.todoKey == id.uuidString + "#whole" && whole?.createdBy == "app" && whole?.title.count == 120 && whole?.items == b && whole?.active == true,
           "a whole TODO's goal")
    let finish = ChatGoal.forTodo(id: id, piece: "finish", title: "t", detail: chips, finishDone: "swift test 통과", finishDetail: "할 일\n1. 조각 합치기")
    expect(finish?.todoKey == id.uuidString + "#finish" && finish?.items.map(\.text) == ["조각 합치기", done + "swift test 통과"], "a split's finish")
    expect(ChatGoal.forTodo(id: id, piece: "step", title: "t", detail: "Parse.\n\nDone when: X\nFiles: a", finishDone: "Y", finishDetail: nil)?.items.map(\.text) == [done + "X"]
           && ChatGoal.forTodo(id: id, piece: nil, title: "t", detail: "그냥 고쳐줘", finishDone: nil, finishDetail: nil) == nil
           && ChatGoal.forTodo(id: id, piece: "finish", title: "t", detail: chips, finishDone: nil, finishDetail: nil) == nil,
           "a step reads its detail; no checklist, or a finish with no plan saved: nil")
    // Change requests: once each, at the end; a new one opens a finished or paused goal again.
    var ended = whole!
    for i in ended.items.indices { ended.items[i].move(to: .done) }
    ended.settle()
    let t = Date(timeIntervalSince1970: 1_800_000_000)
    let noted = ChatGoal.noteItems(ended, notes: [(at: t, text: "\n버튼 색을 바꿔 줘\n둘째 줄"), (at: t.addingTimeInterval(60), text: "  ")])
    expect(ended.finishedAt != nil && noted.finishedAt == nil && noted.pausedBy == nil && noted.active && noted.items.count == 9
           && noted.items.last?.id == 9 && noted.items.last?.origin == "note:1800000000" && noted.items.last?.text == L("수정 요청: ", "Change request: ") + "버튼 색을 바꿔 줘",
           "a change request is a new item and opens the goal")
    var settled = noted
    settled.items[8].move(to: .done); settled.settle()
    let again = ChatGoal.noteItems(settled, notes: [(at: t, text: "버튼 색을 바꿔 줘")])
    expect(again == settled && again.finishedAt != nil, "the same request is not added twice")
    let full = ChatGoal.noteItems(ChatGoal(title: "t", items: many!), notes: [(at: t, text: "x")])
    expect(full.items.count == ChatGoal.maxItems, "no request past 40")
    // Saved with the chat; a goal saved before these fields (testChatGoal's old JSON) still decodes.
    var keyed = whole!; keyed = ChatGoal.noteItems(keyed, notes: [(at: t, text: "x")])
    expect((try? JSONDecoder().decode(ChatGoal.self, from: JSONEncoder().encode(keyed))) == keyed, "todoKey and origin are saved")
}

// A chat goal (ChatGoal.swift, 끝까지 일하기): the checklist's rules, then a project chat that does not end its work while an
// item is open: the same AI is sent back, another AI takes over when nothing moved, an item that still does not move waits as
// blocked, every AI out of usage resumes at the reset, Stop pauses, a failure that moved nothing waits, and a restart goes on.
func testChatGoal() {
    let real: (String) -> Bool = { $0 == "abc1234" }
    var goal = ChatGoal(title: "t", items: ChatGoal.parseItems([["text": "a"], ["text": "b", "done_when": "tests pass"], ["text": "c"]])!)
    func refused(_ args: [String: Any], user: String = "") -> String? { goal.apply(args, by: "x", userText: user, commitExists: real) }
    expect(goal.items.map(\.id) == [1, 2, 3] && goal.items[1].doneWhen == "tests pass" && goal.active && ChatGoal.parseItems([]) == nil, "goal_set's checklist")
    expect(refused(["updates": [["id": 1, "state": "done"]]]) != nil && goal.items[0].state == .todo, "done without evidence is refused")
    expect(refused(["updates": [["id": 1, "state": "done", "evidence": "commit dead123 made"]]])?.contains("not in this repository") == true, "a made-up commit is refused")
    expect(refused(["updates": [["id": 1, "state": "done", "evidence": "commit abc1234, tests pass"]]]) == nil && goal.items[0].state == .done, "done with a real commit")
    expect(refused(["updates": [["id": 2, "state": "skipped", "user_quote": "b는 빼줘"]]]) != nil, "a turn the app started cannot skip")
    expect(refused(["updates": [["id": 2, "state": "skipped", "user_quote": "b는 빼줘"]]], user: "다 해놔") != nil, "skipping needs the user's own words")
    expect(refused(["updates": [["id": 2, "state": "skipped", "user_quote": "b는 빼줘"]]], user: "그럼 b는 빼 줘. 나머지는 해") == nil && goal.items[1].state == .skipped, "the user dropped it")
    expect(refused(["updates": [["id": 3, "state": "blocked"]]]) != nil, "blocked needs what the user must do")
    expect(refused(["updates": [["id": 3, "state": "blocked", "reason": "마이크 권한 승인이 필요해"]]]) == nil && goal.pausedBy == "blocked" && goal.finishedAt == nil
           && !goal.active && goal.live, "only the user's item left: it waits for the user")
    expect(refused(["add": [["text": "d"]]]) == nil && goal.items.last?.id == 4 && goal.active && goal.pausedBy == nil, "a new item opens it again; nothing is dropped")
    expect(refused(["updates": [["id": 9, "state": "done", "evidence": "file x.md written"]]])?.contains("Unknown item") == true, "an unknown item is refused")
    expect(ChatGoal.hashes(in: "commit 1a2b3c4d and deadbeef, 12345678 (5f0e2aa1b)") == ["1a2b3c4d", "5f0e2aa1b"], "commit hashes in evidence")
    // Every AI out of usage: when the first can work again (a weekly limit outlasts the 5-hour one; signed out never comes back).
    func reading(five: Double, _ fiveReset: TimeInterval?, week: Double = 50, _ weekReset: TimeInterval? = nil, login: Bool = false, at t0: Date) -> AIUsage {
        var u = AIUsage(name: "u"); u.needsLogin = login
        u.fiveHour = UsageWindow(usedPercent: 100 - five, resetsAt: fiveReset.map { t0.addingTimeInterval($0) })
        u.weekly = UsageWindow(usedPercent: 100 - week, resetsAt: weekReset.map { t0.addingTimeInterval($0) }); return u
    }
    let t0 = Date(), ua = Account(id: "ua", provider: .claude, name: "A"), ub = Account(id: "ub", provider: .codex, name: "B")
    expect(Discussion.usableAgain([ua], usage: ["ua": reading(five: 0, 600, week: 0, 86400, at: t0)], now: t0) == t0.addingTimeInterval(86400)
           && Discussion.usableAgain([ua, ub], usage: ["ua": reading(five: 0, 600, at: t0), "ub": reading(five: 0, 60, login: true, at: t0)], now: t0) == t0.addingTimeInterval(600)
           && Discussion.usableAgain([ua], usage: ["ua": reading(five: 0, 600, login: true, at: t0)], now: t0) == nil
           && Discussion.usableAgain([ua], usage: [:], now: t0) == t0.addingTimeInterval(1800), "when the goal can go on after every AI ran out")
    var saved = Conversation(); saved.goal = goal
    let loaded = try? JSONDecoder().decode(Conversation.self, from: JSONEncoder().encode(saved))
    let older = try? JSONDecoder().decode(Conversation.self, from: JSONEncoder().encode(Conversation()))
    expect(loaded?.goal == goal && older != nil && older?.goal == nil, "the goal is saved with the chat; chats without one still load")
    // The card's times, set by the app: doing starts the clock once, done/blocked/skipped end it, open again clears the end.
    var timed = ChatGoal(title: "t", items: ChatGoal.parseItems([["text": "a"], ["text": "b"]])!)
    let t1 = Date(timeIntervalSince1970: 1_000), t2 = t1.addingTimeInterval(90), t3 = t2.addingTimeInterval(30)
    expect(timed.apply(["updates": [["id": 1, "state": "doing"]]], by: "x", userText: "", commitExists: real, now: t1) == nil
           && timed.items[0].started == t1 && timed.items[0].ended == nil, "doing starts the item's clock")
    _ = timed.apply(["updates": [["id": 1, "state": "doing"]]], by: "x", userText: "", commitExists: real, now: t2)
    expect(timed.items[0].started == t1, "doing again keeps the first start")
    expect(timed.apply(["updates": [["id": 1, "state": "done", "evidence": "commit abc1234"]]], by: "x", userText: "", commitExists: real, now: t3) == nil
           && timed.items[0].started == t1 && timed.items[0].ended == t3 && GoalDock.duration(timed.items[0], now: t3, running: false) == "2:00", "done ends it")
    _ = timed.apply(["updates": [["id": 2, "state": "blocked", "reason": "마이크 권한 승인이 필요해"]]], by: "x", userText: "", commitExists: real, now: t2)
    expect(timed.items[1].started == nil && timed.items[1].ended == t2 && GoalDock.duration(timed.items[1], now: t3, running: true) == nil, "blocked without a start: no time")
    timed.items[1].move(to: .todo, now: t3)
    expect(timed.items[1].state == .todo && timed.items[1].ended == nil, "back to todo (Go on) clears the end")
    timed.items[1].move(to: .doing, now: t1)
    expect(GoalDock.duration(timed.items[1], now: t2, running: true) == "1:30" && GoalDock.duration(timed.items[1], now: t2, running: false) == nil,
           "doing counts up only while a turn runs")
    // A chat saved before the times existed still opens.
    let oldGoal = #"{"id":"6F1C2D3E-0000-4000-8000-000000000001","title":"old","createdAt":700000000,"items":[{"id":1,"text":"a","state":"done","evidence":"commit abc1234","by":"x","updatedAt":700000100},{"id":2,"text":"b","state":"doing"}]}"#
    let decodedOld = try? JSONDecoder().decode(ChatGoal.self, from: Data(oldGoal.utf8))
    expect(decodedOld?.items.count == 2 && decodedOld?.items[0].state == .done && decodedOld?.items.allSatisfy({ $0.started == nil && $0.ended == nil }) == true
           && GoalDock.duration(decodedOld!.items[1], now: Date(), running: true) == nil, "an older goal without times decodes")
    expect(decodedOld?.todoKey == nil && decodedOld?.items.allSatisfy({ $0.origin == nil }) == true, "an older goal is a chat goal with the AI's items")
    testTodoGoalItems()
    // A Goal turn's line (ChatTurn.goalNote): only the items that moved since the turn began; a goal made in the turn starts from nothing.
    var before = ChatGoal(title: "t", items: ChatGoal.parseItems([["text": "a"], ["text": "b"], ["text": "c"], ["text": "d"]])!)
    before.items[3].move(to: .done)
    var after = before
    after.items[0].move(to: .done); after.items[1].move(to: .doing)
    expect(ChatGoal.turnNote(from: before, to: after) == L("#1 완료 · #2 진행 중", "#1 done · #2 in progress"), "the items this turn moved")
    expect(ChatGoal.turnNote(from: before, to: before) == L("변화 없음", "no change"), "nothing moved: still a Goal turn")
    after.items[2].move(to: .blocked); after.items[3].move(to: .skipped)
    expect(ChatGoal.turnNote(from: before, to: after) == L("#1 완료 · #2 진행 중 · #3 네가 할 일 · #4 뺌", "#1 done · #2 in progress · #3 for you · #4 dropped"), "every state word")
    let fresh = ChatGoal(title: "new", items: after.items)
    expect(ChatGoal.turnNote(from: nil, to: fresh) == ChatGoal.turnNote(from: before, to: fresh)
           && ChatGoal.turnNote(from: nil, to: fresh) == L("#1 완료 · #2 진행 중 · #3 네가 할 일 · #4 뺌", "#1 done · #2 in progress · #3 for you · #4 dropped"),
           "a goal set this turn starts from nothing")
    // A goal finished and another set in the same turn: the first one's line stays before the new one's.
    let turnLine = ChatGoal.TurnLine(start: before)
    var newer = ChatGoal(title: "next", items: ChatGoal.parseItems([["text": "x"], ["text": "y"]])!)
    _ = turnLine.line(after)
    newer.items[0].move(to: .doing)
    expect(turnLine.line(newer) == L("#1 완료 · #2 진행 중 · #3 네가 할 일 · #4 뺌 · 새 Goal: #1 진행 중", "#1 done · #2 in progress · #3 for you · #4 dropped · new goal: #1 in progress")
           && ChatGoal.TurnLine(start: nil).line(fresh) == ChatGoal.turnNote(from: nil, to: fresh), "two goals in one turn keep both lines")
    let oldTurn = #"{"id":"6F1C2D3E-0000-4000-8000-000000000002","question":"q","status":"","entries":[],"plan":[{"text":"a","status":"done"}]}"#
    let decodedTurn = try? JSONDecoder().decode(ChatTurn.self, from: Data(oldTurn.utf8))
    expect(decodedTurn != nil && decodedTurn?.goalNote == nil && decodedTurn?.plan?.count == 1, "an older turn without goalNote decodes (its Steps card stays)")
    // What runs in the item now: the running turn's step in progress, its project_run line first; the app's step (review) comes last.
    var step = WorkStep(text: "Run the tests", status: .doing); step.started = t1
    expect(GoalDock.sub([WorkStep(text: "Read", status: .done), step])?.text == "Run the tests" && GoalDock.sub([step])?.since == t1, "the step itself")
    step.sub = "[2/5] swift tests"; step.subStarted = t2
    expect(GoalDock.sub([step])?.text == "[2/5] swift tests" && GoalDock.sub([step])?.since == t2, "its project_run line")
    expect(GoalDock.sub([step, WorkStep(text: "Review: B", status: .doing)])?.text == "Review: B" && GoalDock.sub([WorkStep(text: "x", status: .done)]) == nil
           && GoalDock.sub(nil) == nil, "an app step in progress; nothing in progress: no line")
    // The card folds and unfolds by itself (GoalFoldRule): once on a change, then the user's own fold stays.
    typealias Key = GoalFoldRule.Key
    let working = Key(), oneBlocked = Key(blocked: 1)
    expect(GoalFoldRule.unfolded(false, last: working, now: oneBlocked, others: 0, othersBefore: 0)
           && GoalFoldRule.unfolded(false, last: oneBlocked, now: Key(blocked: 2), others: 0, othersBefore: 0), "more blocked items unfold it")
    expect(GoalFoldRule.unfolded(false, last: working, now: Key(paused: "error"), others: 0, othersBefore: 0)
           && GoalFoldRule.unfolded(false, last: working, now: Key(paused: "user"), others: 0, othersBefore: 0)
           && GoalFoldRule.unfolded(false, last: oneBlocked, now: Key(paused: "blocked", blocked: 1), others: 0, othersBefore: 0), "stopping unfolds it")
    expect(!GoalFoldRule.unfolded(false, last: oneBlocked, now: oneBlocked, others: 0, othersBefore: 0)
           && !GoalFoldRule.unfolded(false, last: Key(paused: "blocked", blocked: 1), now: Key(paused: "error", blocked: 1), others: 0, othersBefore: 0)
           && !GoalFoldRule.unfolded(false, last: Key(blocked: 2), now: oneBlocked, others: 0, othersBefore: 0), "folded again by the user: stays until it changes again")
    expect(!GoalFoldRule.unfolded(true, last: working, now: working, others: 1, othersBefore: 0)
           && GoalFoldRule.unfolded(true, last: working, now: working, others: 1, othersBefore: 1)
           && !GoalFoldRule.unfolded(false, last: working, now: working, others: 0, othersBefore: 1), "another card folds it once; its going away unfolds nothing")
    expect(!GoalFoldRule.unfolded(true, last: working, now: working, others: 2, othersBefore: 1)
           && GoalFoldRule.unfolded(true, last: working, now: working, others: 1, othersBefore: 2), "one more card while another shows folds it again; one fewer does not")
    expect(GoalFoldRule.unfolded(false, last: working, now: Key(paused: "blocked", blocked: 1), others: 1, othersBefore: 0)
           && GoalFoldRule.unfolded(true, last: working, now: oneBlocked, others: 1, othersBefore: 0), "both at once: unfolded, the user's part comes first")
    expect(!GoalFoldRule.unfolded(false, last: working, now: working, others: 0, othersBefore: 0)
           && GoalFoldRule.unfolded(true, last: working, now: working, others: 0, othersBefore: 0), "neither: the fold stays as it was")
    expect(!GoalFoldRule.unfolded(false, last: nil, now: working, others: 0, othersBefore: 0)
           && !GoalFoldRule.unfolded(false, last: nil, now: oneBlocked, others: 0, othersBefore: 0)
           && !GoalFoldRule.unfolded(false, last: nil, now: Key(paused: "user"), others: 0, othersBefore: 0)
           && GoalFoldRule.unfolded(false, last: nil, now: Key(paused: "blocked", blocked: 1), others: 1, othersBefore: 0)
           && GoalFoldRule.unfolded(false, last: nil, now: Key(paused: "error"), others: 0, othersBefore: 0)
           && !GoalFoldRule.unfolded(true, last: nil, now: working, others: 1, othersBefore: 0), "first seen: unfolded only when it waits for the user or stopped by an error")
    // Kept per chat outside the view; a new goal in the chat starts folded again.
    let fold = GoalFold(), foldRoom = UUID(), firstGoal = UUID()
    fold.see(.init(room: foldRoom, goal: firstGoal, key: working, others: 0)); fold.toggle(foldRoom)
    fold.see(.init(room: foldRoom, goal: firstGoal, key: working, others: 0))
    let keptOpen = fold.unfolded(foldRoom)
    fold.see(.init(room: foldRoom, goal: UUID(), key: working, others: 0))
    expect(keptOpen && !fold.unfolded(foldRoom) && !fold.unfolded(UUID()), "the user's fold stays; a new goal starts folded")
    fold.see(.init(room: foldRoom, goal: firstGoal, key: Key(paused: "error"), others: 0))
    expect(fold.unfolded(foldRoom), "a new goal already stopped by an error unfolds")
    expect(GoalDock.shownRows(short: false) == 6 && GoalDock.shownRows(short: true) == 3, "a short window unfolds three rows")
    let layout = ChatLayout()
    layout.measure(height: 480); let short480 = layout.short
    layout.measure(height: 720)
    expect(short480 && !layout.short, "under 600pt is short")
    // The folded line by state.
    var look = ChatGoal(title: "t", items: ChatGoal.parseItems([["text": "a"], ["text": "b"]])!)
    expect(GoalDock.phase(look) == .running && GoalDock.state(look) == nil, "working: the item in progress, no state")
    look.resumeAt = t1
    expect(GoalDock.phase(look) == .resumes && GoalDock.state(look)?.contains(ChatTime.stamp(t1)) == true, "goes on at a time")
    look.items[1].move(to: .blocked); look.items[1].reason = "마이크 권한을 켜 줘\n시스템 설정에서"; look.pausedBy = "blocked"
    expect(GoalDock.phase(look) == .waiting && GoalDock.state(look) == L("네가 할 일 1개 · 마이크 권한을 켜 줘", "1 for you · 마이크 권한을 켜 줘"), "waiting for the user: how many and the first reason")
    look.pausedBy = "error"; look.pauseReason = "socket closed\ntrace"
    expect(GoalDock.phase(look) == .error && GoalDock.state(look) == L("오류: socket closed", "Error: socket closed"), "an error: its reason, one line")
    look.pausedBy = "user"
    expect(GoalDock.phase(look) == .paused && GoalDock.state(look) == L("멈춤", "paused")
           && GoalDock.firstLine(String(repeating: "가", count: 100))?.count == 81 && GoalDock.firstLine("  ") == nil, "paused by the user; a long reason is cut")

    let root = URL(fileURLWithPath: AccountStore.home).appendingPathComponent("goal-project-" + UUID().uuidString)
    try! FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    func git(_ args: [String]) -> String { try! ProjectProcess.git(args, root: root.path) }
    _ = git(["init", "-b", "main"]); _ = git(["config", "user.name", "Fixture"]); _ = git(["config", "user.email", "fixture@example.invalid"])
    _ = git(["remote", "add", "origin", root.path + "/unused-origin"])
    try! "Baseline\n".write(to: root.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
    _ = git(["add", "README.md"]); _ = git(["commit", "-m", "Initial"])
    let claude = Account(id: "goal-claude", provider: .claude, name: "GC"), codex = Account(id: "goal-codex", provider: .codex, name: "GX")
    let model = AppModel()
    model.accounts = [claude, codex]
    let chat = Discussion(model: model)
    chat.configure { $0.mode = 0; $0.soloAccountID = claude.id }
    chat.change(chat.currentID) { $0.workspace = WorkspaceBinding(roots: [WorkspaceRoot(path: root.path, directory: true)], project: try! ProjectProcess.inspect(root.path)) }
    let room = chat.currentID
    let delays = (GoalScheduler.resumeDelay, GoalScheduler.resetMargin, GoalScheduler.launchDelay)
    GoalScheduler.resumeDelay = 0.05; GoalScheduler.resetMargin = 0; GoalScheduler.launchDelay = 0.05
    defer { (GoalScheduler.resumeDelay, GoalScheduler.resetMargin, GoalScheduler.launchDelay) = delays }
    var calls: [String] = [], prompts: [String] = [], n = 0
    var handler: (Account, String, ToolContext, DebateCancellation) -> Result<String, ModelFailure> = { _, _, _, _ in .success("x") }
    let answer: (Account, String, WorkspaceBinding, DebateCancellation, ((AnswerProgress) -> Void)?) -> Result<String, ModelFailure> = { account, prompt, binding, token, _ in
        if prompt.hasPrefix("[REVIEW]") { return .success("No issues.") }
        calls.append(account.id); prompts.append(prompt); n += 1
        return handler(account, prompt, ToolContext(room: room, roots: binding.roots, projectRun: binding.projectRunID, projectGeneration: binding.projectGeneration, asker: account), token)
    }
    chat.fakeModels.onWorkspace = answer
    func tool(_ name: String, _ args: [String: Any], _ context: ToolContext) -> Bool { GoalLink.shared.call(name, args, context: context)["isError"] as? Bool == false }
    var made = 0
    func commit() -> String {
        made += 1
        try! "Change \(made)\n".write(to: root.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
        _ = git(["commit", "-am", "Change \(made)"]); return String(git(["rev-parse", "HEAD"]).prefix(9))
    }
    func settle(_ seconds: TimeInterval = 30, until done: () -> Bool) {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end && !done() { RunLoop.main.run(until: Date().addingTimeInterval(0.03)) }
    }
    func idle() -> Bool { !chat.anyRunning && (chat.current.turns.last.map { $0.final != nil || $0.error != nil } ?? false) }

    // A delayed restart and a completion both refer to the old goal. Neither may wake its replacement.
    chat.change(room) { $0.goal = ChatGoal(title: "previous", items: [.init(id: 1, text: "old")]) }
    chat.goals.resumeAtLaunch()
    chat.goals.afterRun(room, stopped: false)
    chat.change(room) { $0.goal = ChatGoal(title: "replacement", items: [.init(id: 1, text: "new")]) }
    RunLoop.main.run(until: Date().addingTimeInterval(0.2))
    expect(!chat.anyRunning && chat.current.turns.isEmpty && calls.isEmpty, "old timers cannot resume the replacement goal")
    chat.change(room) { $0.goal = nil }

    // An answer that says "all done" with items open is sent back; the review and the end come once the checklist is through.
    handler = { _, prompt, context, _ in
        if n == 1 {
            expect(prompt.contains("call goal_set") && !prompt.contains("[Goal: "), "with no goal the AI is told to set one first")
            expect(tool("goal_set", ["title": "README", "items": [["text": "one"], ["text": "two"], ["text": "three"]]], context), "goal_set")
            expect(tool("goal_update", ["updates": [["id": 1, "state": "done", "evidence": "commit " + commit()]]], context), "item one done")
            expect(!tool("goal_set", ["title": "smaller", "items": [["text": "one"]]], context), "plan lock: no new goal while one is open")
            return .success("Did one. All done!")
        }
        expect(prompt.contains("Goal not finished") && prompt.contains("#2 [todo] two") && prompt.contains("Did one. All done!"), "sent back with the open items and its last reply")
        let sha = commit()
        _ = tool("goal_update", ["updates": [["id": 2, "state": "done", "evidence": "commit " + sha], ["id": 3, "state": "done", "evidence": "commit \(sha), tests pass"]]], context)
        return .success("Did two and three.")
    }
    chat.draft = "계획대로 다 해놔"; chat.send()
    settle { idle() }
    settle(0.3) { false }
    expect(calls == [claude.id, claude.id] && chat.current.goal?.finishedAt != nil && chat.current.goal?.doneCount == 3 && chat.current.turns.count == 1
           && chat.current.turns.last?.final?.contains("Did one. All done!") == true && chat.current.turns.last?.final?.contains("Did two and three.") == true,
           "an early 'done' is sent back once, the goal ends finished, no turn starts by itself: \(calls) \(chat.current.turns.last?.error ?? "-")")
    expect(GoalLink.shared.tools(context: ToolContext(room: room, roots: [])).isEmpty, "goal tools only during the work")
    expect(chat.current.turns.last?.goalNote == L("#1 완료 · #2 완료 · #3 완료", "#1 done · #2 done · #3 done"),
           "the turn records what it did to the goal: \(chat.current.turns.last?.goalNote ?? "nil")")

    // The goal finished before this turn and no new one: not a Goal turn, the Steps card stays.
    calls = []; n = 0
    handler = { _, _, _, _ in .success("Nothing to change.") }
    chat.draft = "상태만 봐줘"; chat.send()
    settle { idle() && chat.current.turns.count == 2 }
    settle(0.3) { false }
    expect(chat.current.turns.count == 2 && chat.current.turns.last?.final == "Nothing to change." && chat.current.turns.last?.goalNote == nil,
           "a turn without a live goal has no goal line: \(chat.current.turns.last?.goalNote ?? "nil")")

    // Nothing moved: another AI takes over; nothing moved again: that item waits as blocked and the rest is finished.
    calls = []; n = 0
    handler = { _, _, context, _ in
        switch n {
        case 1: _ = tool("goal_set", ["title": "Two", "items": [["text": "stuck"], ["text": "easy"]]], context); return .success("Started.")
        case 4: _ = tool("goal_update", ["updates": [["id": 2, "state": "done", "evidence": "commit " + commit()]]], context); return .success("Easy one done.")
        default: return .success("Thinking about it.")
        }
    }
    chat.draft = "다음 계획 시작해"; chat.send()
    settle { idle() }
    settle(0.3) { false }
    let stuck = chat.current.goal
    expect(calls == [claude.id, claude.id, codex.id, codex.id] && stuck?.items[0].state == .blocked && stuck?.items[0].by == "app"
           && stuck?.items[1].state == .done && stuck?.items[0].ended != nil && stuck?.pausedBy == "blocked" && chat.current.turns.count == 3,
           "no progress: another AI, then blocked; only the user's item left waits for the user: \(calls) \(String(describing: stuck?.items.map(\.state)))")
    expect(chat.current.turns.last?.final?.contains("Easy one done.") == true, "the last answer is shown")
    expect(chat.current.turns.last?.goalNote == L("#1 네가 할 일 · #2 완료", "#1 for you · #2 done"), "the app's blocked item is in the line too")

    // Every AI out of usage: the next turn starts by itself at the first reset.
    chat.goals.drop(room)
    // The reading shows the limit only after the picked account's run failed on it: read before, it would not run at all (testChosenSpent).
    calls = []; n = 0
    handler = { _, prompt, context, _ in
        if n == 1 {
            _ = tool("goal_set", ["title": "Quota", "items": [["text": "only"]]], context)
            var limited = AIUsage(name: "u"); limited.fiveHour = UsageWindow(usedPercent: 100, resetsAt: Date().addingTimeInterval(1.5)); limited.weekly = UsageWindow(usedPercent: 10, resetsAt: nil)
            DispatchQueue.main.sync { model.latestUsage = [claude.id: limited] }
            return .failure(.failed("usage limit reached (429)"))
        }
        if n == 2 { return .failure(.failed("usage limit reached (429)")) }
        expect(prompt.contains("[Goal resumed by the app]") && prompt.contains("#1 [todo] only"), "the resumed turn knows why it started")
        _ = tool("goal_update", ["updates": [["id": 1, "state": "done", "evidence": "commit " + commit()]]], context)
        return .success("Resumed and done.")
    }
    chat.draft = "이것도 해놔"; chat.send()
    settle { chat.current.goal?.resumeAt != nil && !chat.anyRunning }
    expect(chat.current.turns.last?.error?.contains(L("자동으로 이어서", "goes on by itself")) == true && chat.current.goal?.active == true, "out of usage: it says when it goes on")
    settle(15) { chat.current.goal?.finishedAt != nil && idle() }
    expect(calls == [claude.id, codex.id, claude.id] && chat.current.turns.count == 5 && chat.current.turns.last?.question.hasPrefix(ChatGoal.resumeMark) == true
           && chat.current.goal?.resumes == 1 && chat.current.turns.last?.final == "Resumed and done.", "at the reset the goal's next turn starts by itself: \(calls)")
    model.latestUsage = [:]

    // Pause pressed while the goal's turn runs: the AI is not sent back, and the turn's own saves keep the pause.
    calls = []; n = 0
    var pressed = false
    handler = { _, _, context, _ in
        guard n == 1 else { return .success("Sent back anyway.") }
        _ = tool("goal_set", ["title": "Pause", "items": [["text": "long"], ["text": "longer"]]], context)
        while !pressed { Thread.sleep(forTimeInterval: 0.02) }
        _ = tool("goal_update", ["updates": [["id": 1, "state": "doing"]]], context)
        return .success("Paused midway.")
    }
    chat.draft = "길게 해놔"; chat.send()
    settle { chat.current.goal?.title == "Pause" }
    chat.goals.pause(room); pressed = true
    settle { idle() }
    settle(0.3) { false }
    expect(calls.count == 1 && chat.current.goal?.pausedBy == "user" && chat.current.goal?.items[0].state == .doing && chat.current.turns.count == 6
           && !chat.anyRunning && chat.current.turns.last?.goalNote == L("#1 진행 중", "#1 in progress"), "Pause during the turn: not sent back, the pause stays: \(calls) \(chat.current.goal?.pausedBy ?? "-")")

    // The user's own message wakes the paused goal (the checklist stays; no new goal_set); Stop pauses it again.
    calls = []; n = 0
    handler = { _, prompt, context, token in
        expect(prompt.contains("[Goal: Pause]") && !tool("goal_set", ["title": "Other", "items": [["text": "x"]]], context), "the paused goal is woken, not replaced")
        while !token.isCancelled { Thread.sleep(forTimeInterval: 0.02) }
        return .failure(.failed("stopped"))
    }
    chat.draft = "이어서 해"; chat.send()
    settle { chat.anyRunning && chat.current.goal?.pausedBy == nil && n == 1 }
    expect(chat.stop(room: room) == nil, "Stop")
    settle { !chat.anyRunning }
    settle(0.3) { false }
    expect(chat.current.goal?.pausedBy == "user" && chat.current.turns.last?.stoppedBy == "user" && chat.current.turns.count == 7 && calls.count == 1
           && chat.current.turns.last?.goalNote == L("변화 없음", "no change"),
           "Stop pauses the goal; nothing starts by itself: \(chat.current.goal?.pausedBy ?? "-") \(chat.current.turns.last?.stoppedBy ?? "-")")

    // Go on (the strip's button): a turn that fails without moving anything pauses it with the error.
    calls = []; n = 0
    handler = { _, _, _, _ in .failure(.failed("socket closed")) }
    chat.goals.goOn(room)
    settle { chat.current.goal?.pausedBy == "error" && !chat.anyRunning }
    expect(chat.current.goal?.pausedBy == "error" && chat.current.goal?.pauseReason?.contains("socket closed") == true && chat.current.turns.count == 8,
           "a failure that moved nothing waits for the user: \(chat.current.goal?.pausedBy ?? "-")")

    // The app starts again with the goal open: it goes on by itself.
    chat.change(room, save: true) { $0.goal?.pausedBy = nil; $0.goal?.pauseReason = nil }
    let again = Discussion(model: model)
    again.fakeModels.onWorkspace = answer
    calls = []; n = 0
    handler = { _, _, context, _ in
        _ = tool("goal_update", ["updates": [["id": 1, "state": "done", "evidence": "commit " + commit()], ["id": 2, "state": "blocked", "reason": "실기기에서 확인해야 해"]]], context)
        return .success("After the restart.")
    }
    settle { again.conversation(room).goal?.pausedBy == "blocked" && !again.anyRunning }
    expect(again.conversation(room).turns.last?.question.hasPrefix(ChatGoal.resumeMark) == true && again.conversation(room).turns.last?.final == "After the restart."
           && again.conversation(room).goal?.items.map(\.state) == [.done, .blocked], "after a restart the open goal goes on by itself")
    // Cards above the goal card in this chat fold it: an approval, a TODO waiting for the user, a waiting message.
    expect(chat.goals.cardsAbove(room, requests: [], todos: []) == 0, "nothing above the goal card")
    let approvalHere = ProjectApproval(room: room, run: UUID(), title: "Run", detail: "fixture")
    expect(chat.goals.cardsAbove(room, requests: [approvalHere], todos: []) == 1
           && chat.goals.cardsAbove(room, requests: [ProjectApproval(room: UUID(), run: UUID(), title: "Run", detail: "fixture")], todos: []) == 0, "an approval card in this chat only")
    var waitingTodo = TodoItem(listID: UUID(), title: "Check"); waitingTodo.state = .review; waitingTodo.originRoom = room
    var readyTodo = waitingTodo; readyTodo.state = .ready
    expect(chat.goals.cardsAbove(room, requests: [], todos: [waitingTodo]) == 1 && chat.goals.cardsAbove(room, requests: [], todos: [readyTodo]) == 0, "a TODO card waiting for the user")
    chat.change(room) { $0.queued = [QueuedMessage(text: "next"), QueuedMessage(text: "and this")] }
    expect(chat.goals.cardsAbove(room, requests: [], todos: []) == 1 && chat.goals.cardsAbove(room, requests: [approvalHere], todos: [waitingTodo]) == 3,
           "the message box's waiting line counts once; cards add up")
    chat.change(room) { $0.queued = nil }
    again.goals.drop(room); chat.goals.drop(room)
    print("PASS: chat goal (checklist rules, sent back while open, another AI then blocked, usage reset, Stop pauses, failure waits, restart goes on)")
}

// Auto account 3/5: before a goal's next item the account Auto picked is checked against 10% of both limits (AccountRule,
// .continuing). Under it, the next account starts the item (no failed try first) with one log line; at 40% it stays even when
// the other has over twice its pace; an account the user named with @ goes on at 8% too. Made-up accounts and readings.
func testGoalAutoNext() {
    let root = URL(fileURLWithPath: AccountStore.home).appendingPathComponent("goal-auto-" + UUID().uuidString)
    try! FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    func git(_ args: [String]) -> String { try! ProjectProcess.git(args, root: root.path) }
    _ = git(["init", "-b", "main"]); _ = git(["config", "user.name", "Fixture"]); _ = git(["config", "user.email", "fixture@example.invalid"])
    _ = git(["remote", "add", "origin", root.path + "/unused-origin"])
    try! "Baseline\n".write(to: root.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
    _ = git(["add", "README.md"]); _ = git(["commit", "-m", "Initial"])
    var made = 0
    func commit() -> String {
        made += 1
        try! "Change \(made)\n".write(to: root.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
        _ = git(["commit", "-am", "Change \(made)"]); return String(git(["rev-parse", "HEAD"]).prefix(9))
    }
    func reading(five: Double, week: Double) -> AIUsage {
        var u = AIUsage(name: "u")
        u.fiveHour = UsageWindow(usedPercent: 100 - five, resetsAt: nil); u.weekly = UsageWindow(usedPercent: 100 - week, resetsAt: nil); return u
    }
    let a = Account(id: "auto-next-a", provider: .claude, name: "A"), b = Account(id: "auto-next-b", provider: .codex, name: "B")
    let c = Account(id: "auto-next-c", provider: .gemini, name: "C")
    func tool(_ name: String, _ args: [String: Any], _ context: ToolContext) -> Bool { GoalLink.shared.call(name, args, context: context)["isError"] as? Bool == false }
    // One goal of two items: A starts (it answered last, B's pace is not twice its own), item 1 is done, then `after` sets the
    // readings the next pick sees. Returns who answered, in order, the turn's log and the line a move shows.
    // `members`: checked in the chat (A works, B reviews), with C outside them and the most left; `lead`: the lead set by hand.
    var reviewedBy: [String] = []
    func run(_ label: String, user: Bool, after: [String: AIUsage], members: Bool = false, lead: String? = nil) -> (calls: [String], log: [String], line: String) {
        reviewedBy = []
        let model = AppModel()
        model.accounts = members ? [a, b, c] : [a, b]
        model.latestUsage = [a.id: reading(five: 100, week: 50), b.id: reading(five: 100, week: 60), c.id: reading(five: 100, week: 100)]
        let chat = Discussion(model: model)
        chat.configure { $0.mode = 0; $0.lastSoloAccountID = a.id; if members { $0.memberIDs = [a.id, b.id]; $0.leadID = lead } }
        chat.change(chat.currentID) { $0.workspace = WorkspaceBinding(roots: [WorkspaceRoot(path: root.path, directory: true)], project: try! ProjectProcess.inspect(root.path)) }
        let room = chat.currentID
        let lock = NSLock()
        var calls: [String] = []
        chat.fakeModels.onWorkspace = { account, prompt, binding, _, _ in
            if prompt.hasPrefix("[REVIEW]") { lock.lock(); reviewedBy.append(account.id); lock.unlock(); return .success("No issues.") }
            lock.lock(); calls.append(account.id); let n = calls.count; lock.unlock()
            let context = ToolContext(room: room, roots: binding.roots, projectRun: binding.projectRunID, projectGeneration: binding.projectGeneration, asker: account)
            if n == 1 {
                _ = tool("goal_set", ["title": label, "items": [["text": "one"], ["text": "two"]]], context)
                _ = tool("goal_update", ["updates": [["id": 1, "state": "done", "evidence": "commit " + commit()]]], context)
                DispatchQueue.main.sync { model.latestUsage = after }
                return .success("One done.")
            }
            _ = tool("goal_update", ["updates": [["id": 2, "state": "done", "evidence": "commit " + commit()]]], context)
            return .success("Two done.")
        }
        chat.draft = (user ? "@\(chat.label(a)) " : "") + "둘 다 해놔"; chat.send()
        let end = Date().addingTimeInterval(30)
        while Date() < end && (chat.anyRunning || chat.current.turns.last.map { $0.final == nil && $0.error == nil } ?? true) {
            RunLoop.main.run(until: Date().addingTimeInterval(0.03))
        }
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        expect(chat.current.goal?.finishedAt != nil, "\(label): the goal finished: \(chat.current.turns.last?.error ?? "-")")
        chat.goals.drop(room)
        let pct = Int(AutoPick.threshold), was = chat.label(a), now = chat.label(b)
        lock.lock(); defer { lock.unlock() }
        return (calls, chat.current.turns.last?.projectLog ?? [], L("\(was) 잔량 \(pct)% 미만 → \(now)가 이어서", "\(was) under \(pct)% left → \(now) takes over"))
    }
    let low = run("Low", user: false, after: [a.id: reading(five: 8, week: 50), b.id: reading(five: 100, week: 60)])
    expect(low.calls == [a.id, b.id] && low.log.contains(low.line), "A at 8% 5-hour: B starts item 2, A never tries it: \(low.calls) \(low.log)")
    let kept = run("Kept", user: false, after: [a.id: reading(five: 40, week: 20), b.id: reading(five: 100, week: 100)])
    expect(kept.calls == [a.id, a.id] && !kept.log.contains(kept.line), "A at 40% stays, B's pace over twice its own does not move a goal: \(kept.calls)")
    let named = run("Named", user: true, after: [a.id: reading(five: 8, week: 50), b.id: reading(five: 100, week: 60)])
    expect(named.calls == [a.id, a.id] && !named.log.contains(named.line), "@A: the user's account goes on at 8%: \(named.calls)")
    // Two members checked and the lead left to the app (PickSource.app): the same 10% check, but only the other member takes
    // over (never C, though it has the most left); a lead set by hand goes on at 8% like an @.
    let crew = run("Crew", user: false, after: [a.id: reading(five: 8, week: 50), b.id: reading(five: 100, week: 60), c.id: reading(five: 100, week: 100)], members: true)
    expect(crew.calls == [a.id, b.id] && crew.log.contains(crew.line), "members, A at 8%: B starts item 2, not C: \(crew.calls) \(crew.log)")
    expect(reviewedBy == [a.id], "members, B took over: A reviews B's work: \(reviewedBy)")
    let set = run("Set lead", user: false, after: [a.id: reading(five: 8, week: 50), b.id: reading(five: 100, week: 60), c.id: reading(five: 100, week: 100)], members: true, lead: a.id)
    expect(set.calls == [a.id, a.id] && !set.log.contains(set.line) && reviewedBy == [b.id], "members, lead A set by hand: it goes on at 8%, B reviews: \(set.calls) \(reviewedBy)")
    // The app's lead for the user's new message may move for twice the pace; a goal's resume or a TODO's run keeps it.
    let paceModel = AppModel()
    paceModel.accounts = [a, b]
    paceModel.latestUsage = [a.id: reading(five: 40, week: 20), b.id: reading(five: 100, week: 100)]
    let paceChat = Discussion(model: paceModel)
    paceChat.configure { $0.mode = 0; $0.memberIDs = [a.id, b.id]; $0.lastSoloAccountID = a.id }
    expect(paceChat.picks.crew(project: true)?.lead == b.id && paceChat.picks.crew(project: true, room: paceChat.currentID, fresh: false)?.lead == a.id,
           "the lead: B for a new message (over twice A's pace), A kept for a resume")
    print("PASS: goal's next item checks Auto's account against 10% (moves before a failure, keeps at 40%, @ named stays, an app-picked lead moves within the members)")
}

// Auto 4/5: an account picked by hand has no 10% floor, but one with a limit at 0% (fresh reading, reset ahead) does not run and
// nobody stands in: the turn ends with a note saying when it resets, not a failure (no Try again, not in the Inbox's failed list).
// A goal with the user's account out waits for that account's reset (resumeAt).
func testChosenSpent() {
    let a = Account(id: "spent-a", provider: .claude, name: "SA"), b = Account(id: "spent-b", provider: .codex, name: "SB")
    let reset = Date().addingTimeInterval(2 * 86400)
    func reading(week: Double, checked: TimeInterval? = 60) -> AIUsage {
        var u = AIUsage(name: "u"); u.fiveHour = UsageWindow(usedPercent: 10, resetsAt: Date().addingTimeInterval(3600))
        u.weekly = UsageWindow(usedPercent: 100 - week, resetsAt: reset); u.checkedAt = checked.map { Date().addingTimeInterval(-$0) }; return u
    }
    func send(_ label: String, a usageA: AIUsage?, mention: [Account]? = nil) -> (calls: [String], turn: ChatTurn?, chat: Conversation) {
        let model = AppModel()
        model.accounts = [a, b]
        model.latestUsage = [b.id: reading(week: 90)]
        if let usageA { model.latestUsage[a.id] = usageA }
        let chat = Discussion(model: model)
        chat.configure { $0.mode = 0; if mention == nil { $0.soloAccountID = a.id; $0.memberIDs = [a.id] } }
        let label = (mention ?? []).map { "@" + chat.label($0) + " " }.joined() + label
        let lock = NSLock()
        var calls: [String] = []
        let answer: (Account) -> Result<String, ModelFailure> = { account in lock.lock(); calls.append(account.id); lock.unlock(); return .success("Answer from \(account.id).") }
        chat.fakeModels.onWorkspace = { account, _, _, _, _ in answer(account) }
        chat.fakeModels.onAnswer = { account, _, _, _, _ in answer(account) }
        chat.draft = "안녕 " + label; chat.send()
        let end = Date().addingTimeInterval(30)
        while Date() < end && (chat.anyRunning || chat.current.turns.last.map { $0.final == nil && $0.error == nil && $0.orderNote == nil } ?? true) {
            RunLoop.main.run(until: Date().addingTimeInterval(0.03))
        }
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        lock.lock(); defer { lock.unlock() }
        return (calls, chat.current.turns.last, chat.current)
    }
    let low = send("3%", a: reading(week: 3))
    expect(low.calls == [a.id] && low.turn?.final == "Answer from \(a.id).", "weekly 3% left: the picked account still answers (no 10% floor): \(low.calls)")
    let out = send("0%", a: reading(week: 0))
    let note = ChosenSpent.note(Discussion(model: AppModel()).label(a), resets: reset, weekly: true)
    expect(out.calls.isEmpty, "weekly 0%: nothing runs, nobody stands in: \(out.calls)")
    expect(out.turn?.orderNote == note && out.turn?.error == nil && out.turn?.final == nil && out.turn?.status == "",
           "weekly 0%: one note with the reset time, not a failure: \(out.turn?.orderNote ?? out.turn?.error ?? "nothing")")
    expect(Inbox.failure(out.chat, unread: [out.chat.id: Date()]) == nil, "weekly 0%: not in the Inbox's failed list")
    let unread = send("none", a: nil)
    expect(unread.calls == [a.id], "no reading: the picked account is tried: \(unread.calls)")
    let stale = send("stale", a: reading(week: 0, checked: 2 * 3600))
    expect(stale.calls == [a.id], "a 2-hour-old 0% reading: the picked account is tried: \(stale.calls)")
    // @ in a plain chat is picked by hand too: alone and out, nothing runs; beside another, only the one out drops.
    let called = send("0% @", a: reading(week: 0), mention: [a])
    expect(called.calls.isEmpty && called.turn?.orderNote == note && called.turn?.error == nil && called.turn?.final == nil,
           "@ at 0%: nothing runs, the reset note: \(called.calls) \(called.turn?.orderNote ?? called.turn?.error ?? "nothing")")
    let two = send("0% @ @", a: reading(week: 0), mention: [a, b])
    expect(two.calls == [b.id] && two.turn?.final == "Answer from \(b.id)." && two.turn?.orderNote?.contains(note) == true
           && (two.turn?.moreAnswers ?? []).isEmpty,
           "@A @B with A at 0%: B answers, A only the note: \(two.calls) \(two.turn?.orderNote ?? "no note")")

    // A goal with the user's @ account: item 1 done, then its weekly limit reads 0%: item 2 does not start, the turn says when it
    // resets (no error) and the goal goes on by itself at that reset.
    let root = URL(fileURLWithPath: AccountStore.home).appendingPathComponent("chosen-spent-" + UUID().uuidString)
    try! FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    func git(_ args: [String]) -> String { try! ProjectProcess.git(args, root: root.path) }
    _ = git(["init", "-b", "main"]); _ = git(["config", "user.name", "Fixture"]); _ = git(["config", "user.email", "fixture@example.invalid"])
    _ = git(["remote", "add", "origin", root.path + "/unused-origin"])
    try! "Baseline\n".write(to: root.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
    _ = git(["add", "README.md"]); _ = git(["commit", "-m", "Initial"])
    let model = AppModel()
    model.accounts = [a, b]
    model.latestUsage = [a.id: reading(week: 50), b.id: reading(week: 90)]
    let chat = Discussion(model: model)
    chat.configure { $0.mode = 0; $0.lastSoloAccountID = a.id }
    chat.change(chat.currentID) { $0.workspace = WorkspaceBinding(roots: [WorkspaceRoot(path: root.path, directory: true)], project: try! ProjectProcess.inspect(root.path)) }
    let room = chat.currentID
    let lock = NSLock()
    var calls: [String] = []
    chat.fakeModels.onWorkspace = { account, prompt, binding, _, _ in
        if prompt.hasPrefix("[REVIEW]") { return .success("No issues.") }
        lock.lock(); calls.append(account.id); lock.unlock()
        let context = ToolContext(room: room, roots: binding.roots, projectRun: binding.projectRunID, projectGeneration: binding.projectGeneration, asker: account)
        _ = GoalLink.shared.call("goal_set", ["title": "Spent", "items": [["text": "one"], ["text": "two"]]], context: context)
        try! "Change 1\n".write(to: root.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
        _ = git(["commit", "-am", "Change 1"])
        _ = GoalLink.shared.call("goal_update", ["updates": [["id": 1, "state": "done", "evidence": "commit " + String(git(["rev-parse", "HEAD"]).prefix(9))]]], context: context)
        DispatchQueue.main.sync { model.latestUsage[a.id] = reading(week: 0) }
        return .success("One done.")
    }
    chat.draft = "@\(chat.label(a)) 둘 다 해놔"; chat.send()
    let end = Date().addingTimeInterval(30)
    while Date() < end && (chat.anyRunning || chat.current.turns.last.map { $0.final == nil && $0.error == nil && $0.orderNote == nil } ?? true) {
        RunLoop.main.run(until: Date().addingTimeInterval(0.03))
    }
    RunLoop.main.run(until: Date().addingTimeInterval(0.3))
    let turn = chat.current.turns.last
    lock.lock(); let made = calls; lock.unlock()
    expect(made == [a.id], "goal: item 2 does not start on the spent @ account, nobody else takes it: \(made)")
    expect(turn?.error == nil && turn?.orderNote?.hasPrefix(ChosenSpent.note(chat.label(a), resets: reset, weekly: true)) == true,
           "goal: the turn says when it resets, not a failure: \(turn?.orderNote ?? turn?.error ?? "nothing")")
    expect(chat.current.goal?.resumeAt == reset && chat.current.goal?.active == true, "goal: goes on by itself at the account's reset: \(String(describing: chat.current.goal?.resumeAt))")
    chat.goals.drop(room)
    print("PASS: a picked account at 0% answers with its reset time (3% runs, no reading and a stale reading run, a goal waits for the reset)")
}

// TODO Goal 2/4: a TODO's run works through the app's checklist from its detail with the chat goal's engine. task_done waits
// while an item is todo or doing, the work loop sends the AI back in the same turn, the next attempt keeps the checklist, the
// user's change request adds an item, and the goal never starts a turn in a TODO's chat (the scheduler does).
func testTodoGoal() {
    // The goal a run starts from (pure): kept by the same TODO and piece, new for another; answers and requests by the user only.
    let listID = UUID()
    var unit = TodoItem(listID: listID, title: "unit", detail: "할 일\n1. 첫째\n2. 둘째\n\n완료 기준\n- 테스트 통과")
    let made = ChatGoal.forTodoRun(saved: nil, todo: unit)!
    expect(made.items.map(\.text) == ["첫째", "둘째", L("완료 기준: ", "Done when: ") + "테스트 통과"] && made.todoKey == unit.id.uuidString + "#whole"
           && made.createdBy == "app" && made.items.allSatisfy { $0.origin == "todo" }, "a TODO run's goal is the app's checklist from its detail")
    var blockedGoal = made
    let t0 = Date().addingTimeInterval(-60)
    blockedGoal.items[0].move(to: .blocked, now: t0); blockedGoal.items[0].reason = "실기기가 필요해요"; blockedGoal.items[0].updatedAt = t0
    blockedGoal.items[1].move(to: .done, now: t0); blockedGoal.items[1].evidence = "fixture test passed"; blockedGoal.items[1].updatedAt = t0
    blockedGoal.items[2].move(to: .done, now: t0); blockedGoal.items[2].evidence = "fixture test passed"; blockedGoal.items[2].updatedAt = t0
    blockedGoal.settle(now: t0)
    expect(ChatGoal.forTodoRun(saved: blockedGoal, todo: unit) == blockedGoal, "the same TODO keeps its goal as it was")
    var other = TodoItem(listID: listID, title: "other", detail: "할 일\n1. 다른 일")
    expect(ChatGoal.forTodoRun(saved: blockedGoal, todo: other)?.items.map(\.text) == ["다른 일"], "another TODO in the same chat gets a new goal")
    other.detail = "그냥 고쳐줘"
    expect(ChatGoal.forTodoRun(saved: blockedGoal, todo: other) == nil, "no steps in the detail: no goal (the AI's goal_set)")
    unit.notes = [TodoNote(at: t0.addingTimeInterval(-10), kind: .answer, text: "예전 답")]
    unit.notes.append(TodoNote(at: Date(), kind: .answer, text: "그냥 빼", by: "Gemini"))
    expect(ChatGoal.forTodoRun(saved: blockedGoal, todo: unit)?.items[0].state == .blocked, "an answer from before, or another AI's, opens nothing")
    unit.notes.append(TodoNote(at: Date(), kind: .answer, text: "기기 연결했어"))
    let reopened = ChatGoal.forTodoRun(saved: blockedGoal, todo: unit)
    expect(reopened?.items[0].state == .todo && reopened?.items[0].reason == nil && reopened?.pausedBy == nil && reopened?.active == true
           && ChatGoal.todoUserText(unit) == "예전 답\n기기 연결했어", "the user's own answer after the goal last moved opens its blocked items again")
    var finished = made
    for i in finished.items.indices { finished.items[i].move(to: .done); finished.items[i].evidence = "fixture test passed" }
    finished.settle()
    unit.notes = [TodoNote(kind: .feedback, text: "버튼 색을 바꿔줘")]
    let asked = ChatGoal.forTodoRun(saved: finished, todo: unit)
    expect(asked?.finishedAt == nil && asked?.items.last?.text == L("수정 요청: ", "Change request: ") + "버튼 색을 바꿔줘" && asked?.items.count == 4
           && asked?.items.last?.origin?.hasPrefix("note:") == true, "the user's change request is an item and opens the finished goal again")
    expect(ChatGoal.note(made, fullAuto: false, todo: true).contains("goal_set is not available") && ChatGoal.note(nil, fullAuto: false, todo: true).contains("task_done is refused without a goal")
           && !ChatGoal.note(made, fullAuto: false).contains("goal_set is not available") && TodoScheduler.instruction(unit).contains("Keep the goal checklist current"),
           "the prompt says how a TODO's goal works")

    // Through the scheduler: a TODO's own chat, fake answers.
    let root = URL(fileURLWithPath: AccountStore.home).appendingPathComponent("todo-goal-project-" + UUID().uuidString)
    try! FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    func git(_ args: [String]) { _ = try! ProjectProcess.git(args, root: root.path) }
    git(["init", "-b", "main"]); git(["config", "user.name", "Fixture"]); git(["config", "user.email", "fixture@example.invalid"])
    git(["remote", "add", "origin", root.path + "/unused-origin"])
    try! "Baseline\n".write(to: root.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
    git(["add", "README.md"]); git(["commit", "-m", "Initial"])
    let project = try! ProjectProcess.inspect(root.path)
    let saved = TodoStore.shared
    let storeURL = URL(fileURLWithPath: AccountStore.home).appendingPathComponent("todo-tests/goal-\(UUID().uuidString).json")
    let store = TodoStore(url: storeURL)
    TodoStore.shared = store
    defer { TodoStore.shared = saved }
    let claude = Account(id: "tgoal-claude", provider: .claude, name: "TG Claude"), codex = Account(id: "tgoal-codex", provider: .codex, name: "TG Codex")
    let model = AppModel()
    model.accounts = [claude, codex]
    var usage = AIUsage(name: "x"); usage.fiveHour = UsageWindow(usedPercent: 20, resetsAt: nil); usage.weekly = UsageWindow(usedPercent: 30, resetsAt: nil)
    model.latestUsage = [claude.id: usage, codex.id: usage]
    let chat = Discussion(model: model)
    let scheduler = TodoScheduler(discussion: chat, store: store)
    var calls: [String] = [], n = 0, reviews: [String] = []
    var handler: (String, ToolContext) -> Result<String, ModelFailure> = { _, _ in .success("x") }
    chat.fakeModels.onWorkspace = { account, prompt, binding, _, _ in
        if prompt.hasPrefix("[REVIEW]") { reviews.append(prompt); return .success("No issues.") }
        calls.append(account.id); n += 1
        let room = store.current.items.first { $0.state == .running }?.room ?? UUID()
        return handler(prompt, ToolContext(room: room, roots: binding.roots, projectRun: binding.projectRunID, projectGeneration: binding.projectGeneration, asker: account))
    }
    func goalTool(_ name: String, _ args: [String: Any], _ context: ToolContext) -> Bool { GoalLink.shared.call(name, args, context: context)["isError"] as? Bool == false }
    func done(_ context: ToolContext) -> (ok: Bool, text: String) {
        let r = TaskLink.shared.call("task_done", ["summary": "fixture"], context: context)
        return (r["isError"] as? Bool == false, ((r["content"] as? [[String: Any]])?.first?["text"] as? String) ?? "")
    }
    func live(_ context: ToolContext) -> ChatGoal? { ProjectWork.run(for: context).flatMap { GoalLink.shared.goal(run: $0.id) } }
    func settle(_ until: () -> Bool) {
        let deadline = Date().addingTimeInterval(30)
        while Date() < deadline && (!until() || chat.anyRunning) { RunLoop.main.run(until: Date().addingTimeInterval(0.03)); scheduler.tick() }
    }
    let evidence = "fixture test passed"

    // The first attempt: the app's checklist, no goal_set; task_done refused while items are open; the AI is sent back in the
    // same turn; blocked items alone let task_done through.
    let a = try! store.add(title: "goal-a", detail: "목표와 이유\n체크리스트 확인\n\n할 일\n1. 첫째 파일\n2. 둘째 파일\n3. 셋째 파일\n\n완료 기준\n- 실기기에서 확인",
                           project: project, projectName: "P")
    handler = { prompt, context in
        if n == 1 {
            let goal = live(context)
            expect(goal.map { $0.items.count >= 3 && $0.createdBy == "app" && $0.items.allSatisfy { $0.origin == "todo" } && $0.todoKey == a.id.uuidString + "#whole" } == true
                   && prompt.contains("goal_set is not available") && prompt.contains("#3 [todo] 셋째 파일"), "the TODO starts with the app's checklist")
            expect(!goalTool("goal_set", ["title": "smaller", "items": [["text": "one"]]], context), "goal_set is refused in a TODO with its checklist")
            let early = done(context)
            expect(!early.ok && early.text.hasPrefix("Not finished: #1 첫째 파일") && early.text.contains("#4"), "task_done with open items fails and lists them: \(early.text)")
            // A real change, so the review after the work runs.
            try! "One\n".write(to: root.appendingPathComponent("One.txt"), atomically: true, encoding: .utf8)
            git(["add", "One.txt"]); git(["commit", "-m", "One"])
            expect(goalTool("goal_update", ["updates": [["id": 1, "state": "done", "evidence": evidence]]], context), "item one done")
            return .success("Did one.")
        }
        expect(prompt.contains("Goal not finished") && prompt.contains("#2 [todo] 둘째 파일"), "sent back in the same turn with the open items")
        _ = goalTool("goal_update", ["updates": [["id": 2, "state": "done", "evidence": evidence], ["id": 3, "state": "done", "evidence": evidence]]], context)
        let still = done(context)
        expect(!still.ok && still.text.contains("#4") && !still.text.contains("#1"), "only the open items are listed: \(still.text)")
        _ = goalTool("goal_update", ["updates": [["id": 4, "state": "blocked", "reason": "실기기에서 사용자가 확인해야 해요"]]], context)
        expect(done(context).ok, "only blocked items left: task_done goes through")
        return .success("Blocked one left.")
    }
    store.startDrafts()
    settle { store.current.item(a.id)?.state == .needsYou }
    let roomA = store.current.item(a.id)!.room!
    let goalA = chat.conversation(roomA).goal
    expect(calls.count == 2 && chat.conversation(roomA).turns.count == 1 && store.current.item(a.id)?.state == .needsYou
           && goalA?.items.map(\.state) == [.done, .done, .done, .blocked] && goalA?.pausedBy == "blocked",
           "one item per answer: the work loop goes on in the same turn: \(calls) \(String(describing: goalA?.items.map(\.state)))")
    expect(reviews.count == 1 && reviews[0].contains("[Goal checklist this work had to finish") && reviews[0].contains("#4 [blocked]"),
           "the review checks the TODO's checklist: \(reviews.count)")

    let waiting = store.current.item(a.id)!
    expect(waiting.question?.kind == .approval && waiting.question?.items.count == 1 && waiting.question?.items.first?.text.hasPrefix("#4 ") == true
           && waiting.question?.items.first?.recommended == "실기기에서 사용자가 확인해야 해요" && waiting.result == "fixture",
           "task_done keeps the report and asks once for the remaining item")
    expect(waiting.goal?.total == 4 && waiting.goal?.done == 3 && waiting.goal?.moved == true && waiting.goal?.blocked.first?.id == 4
           && waiting.goal?.lines.first?.evidence == evidence && chat.ended(roomA).goal == nil, "snapshot saved only for the running TODO")
    // The goal never starts a turn in a TODO's chat: the scheduler opens its next attempt.
    chat.change(roomA) { $0.goal?.items[3].move(to: .todo); $0.goal?.pausedBy = nil }
    let turnsBefore = chat.conversation(roomA).turns.count
    chat.goals.afterRun(roomA, stopped: false); chat.goals.resume(roomA, fresh: true)
    RunLoop.main.run(until: Date().addingTimeInterval(GoalScheduler.resumeDelay + 0.3))
    expect(chat.goals.todoHolds(roomA) && !chat.anyRunning && chat.conversation(roomA).turns.count == turnsBefore, "a TODO's chat: no goal turn starts by itself")
    chat.change(roomA) { $0.goal = goalA }

    calls = []; n = 0
    handler = { _, context in
        let goal = live(context)
        expect(goal?.open.map(\.id) == [4] && goal?.items.last?.state == .todo && goal?.items.last?.reason == nil && goal?.doneCount == 3,
               "answering reopens just the blocked item on the next attempt")
        _ = goalTool("goal_update", ["updates": [["id": 4, "state": "done", "evidence": evidence]]], context)
        expect(done(context).ok, "the answered item can finish")
        return .success("Checked.")
    }
    store.answer(a.id, "실기기를 연결했어")
    expect(store.current.item(a.id)?.state == .ready && store.current.item(a.id)?.question == nil, "the answer makes the TODO ready")
    settle { store.current.item(a.id)?.state == .review }
    expect(calls.count == 1 && store.current.item(a.id)?.goal?.done == 4, "all done goes to review")

    // A change request in the same chat: the checklist kept with its done items, the request added; another
    // AI's answer in the user's place is no quote for skipped.
    try! store.change(a.id) { $0.notes.append(TodoNote(kind: .answer, text: "실기기는 빼도 돼", by: "Gemini")) }
    store.requestChanges(a.id, "버튼 색을 바꿔줘")
    calls = []; n = 0
    handler = { prompt, context in
        let goal = live(context)
        expect(goal?.items.prefix(4).allSatisfy { $0.state == .done } == true && goal?.items.count == 5 && goal?.items[4].text == L("수정 요청: ", "Change request: ") + "버튼 색을 바꿔줘"
               && prompt.contains("#5 [todo]"), "the same TODO keeps its checklist and adds the change request: \(goal?.listing ?? "nil")")
        expect(!goalTool("goal_update", ["updates": [["id": 5, "state": "skipped", "user_quote": "실기기는 빼도 돼"]]], context), "skipped quoting another AI's answer is refused")
        _ = goalTool("goal_update", ["updates": [["id": 5, "state": "done", "evidence": evidence]]], context)
        expect(done(context).ok, "task_done after the request is done")
        return .success("Color changed.")
    }
    settle { store.current.item(a.id)?.state == .review && n > 0 }
    expect(store.current.item(a.id)?.room == roomA && calls.count == 1 && chat.conversation(roomA).goal?.items[4].state == .done
           && chat.conversation(roomA).goal?.items[3].state == .done, "the next attempt finished the request in the same chat")

    // A TODO without steps in its detail: no goal until the AI sets one; task_done says so; the AI's goal is the TODO's.
    let b = try! store.add(title: "goal-b", detail: "README 오타를 고쳐줘", project: project, projectName: "P")
    calls = []; n = 0
    handler = { prompt, context in
        expect(live(context) == nil && prompt.contains("call goal_set with every numbered step"), "no checklist in the detail: the AI is told to set one")
        let refused = done(context)
        expect(!refused.ok && refused.text.contains("goal_set first"), "task_done without a goal: \(refused.text)")
        expect(goalTool("goal_set", ["title": "README", "items": [["text": "오타 수정"]]], context), "goal_set when the TODO has none")
        _ = goalTool("goal_update", ["updates": [["id": 1, "state": "done", "evidence": evidence]]], context)
        expect(done(context).ok, "task_done once the AI's goal is done")
        return .success("Fixed.")
    }
    store.startDrafts()
    settle { store.current.item(b.id)?.state == .review }
    let roomB = store.current.item(b.id)!.room!
    expect(calls.count == 1 && chat.conversation(roomB).goal?.todoKey == b.id.uuidString + "#whole" && chat.conversation(roomB).goal?.finishedAt != nil,
           "the AI's goal in a TODO run is that TODO's")

    // No progress: another AI takes over; again none: that item alone waits as blocked and task_done goes through.
    let stuck = try! store.add(title: "goal-stuck", detail: "할 일\n1. 막히는 일\n2. 쉬운 일", project: project, projectName: "P")
    calls = []; n = 0
    handler = { _, context in
        guard n == 3 else { return .success("Thinking about it.") }
        _ = goalTool("goal_update", ["updates": [["id": 2, "state": "done", "evidence": evidence]]], context)
        expect(done(context).ok, "task_done with the app's blocked item left")
        return .success("Easy one done.")
    }
    store.startDrafts()
    settle { store.current.item(stuck.id)?.state == .needsYou }
    let stuckGoal = store.current.item(stuck.id)?.room.flatMap { chat.conversation($0).goal }
    expect(calls.count == 3 && calls[0] != calls[1] && calls[1] == calls[2] && stuckGoal?.items[0].state == .blocked && stuckGoal?.items[0].by == "app"
           && stuckGoal?.items[1].state == .done, "a TODO's run: no progress, another AI, then that item blocked: \(calls) \(String(describing: stuckGoal?.items.map(\.state)))")

    expect(store.current.item(stuck.id)?.question?.kind == .approval, "an app-blocked item also needs the user")
    try! store.cancel(stuck.id)

    // task_ask ends the attempt though items are open: the user decides first. The user ends the goal; the next attempt's
    // task_done goes through with the open items left.
    let ask = try! store.add(title: "goal-ask", detail: "할 일\n1. 결정이 필요한 일", project: project, projectName: "P")
    calls = []; n = 0
    handler = { _, context in
        _ = TaskLink.shared.call("task_ask", ["kind": "question", "reason": "Which way?", "questions": [["text": "A or B?", "options": ["A", "B"]]]], context: context)
        return .success("I need your decision.")
    }
    store.startDrafts()
    settle { store.current.item(ask.id)?.state == .needsYou }
    let roomAsk = store.current.item(ask.id)!.room!
    expect(calls.count == 1 && chat.conversation(roomAsk).goal?.active == true, "task_ask ends the attempt; the goal is not sent back: \(calls)")
    chat.goals.drop(roomAsk)
    calls = []; n = 0
    handler = { prompt, context in
        expect(prompt.contains("The user ended this TODO's checklist") && done(context).ok, "a goal the user ended does not hold task_done")
        return .success("Left as asked.")
    }
    store.answer(ask.id, "그만해도 돼")
    settle { store.current.item(ask.id)?.state == .review }
    expect(calls.count == 1 && store.current.item(ask.id)?.result == "fixture" && store.current.item(ask.id)?.goal == nil, "the attempt after the user ended the goal reports: \(calls)")
    for id in [a.id, b.id, ask.id] { store.accept(id) }
    expect(!chat.goals.todoHolds(roomA), "a done TODO no longer holds its chat")

    // A goal saved in the chat may belong to a different TODO, or to a previous turn that did use the goal loop.
    let probe = try! store.add(title: "probe", detail: unit.detail, project: project, projectName: "P")
    let probeRoom = chat.addChat(project, title: "probe", lock: nil)
    try! store.change(probe.id) { $0.state = .running; $0.room = probeRoom }
    var turn = ChatTurn(question: "probe")
    turn.goalNote = "progress"
    chat.change(probeRoom) { $0.turns = [turn]; $0.goal = made; $0.goal?.turnMoved = true }
    expect(chat.ended(probeRoom).goal == nil, "another TODO's checklist is ignored")
    chat.change(probeRoom) { $0.goal?.todoKey = ChatGoal.todoKey(probe); $0.turns[0].goalNote = nil }
    expect(chat.ended(probeRoom).goal == nil, "a turn without the goal loop cannot reuse earlier progress")
    chat.change(probeRoom) { $0.turns[0].goalNote = "progress"; $0.turns[0].stoppedBy = "user" }
    expect(chat.ended(probeRoom).goal?.moved == false, "Stop suppresses automatic goal continuation")
    chat.change(probeRoom) { $0.turns[0].stoppedBy = nil }
    chat.goals.pause(probeRoom)
    scheduler.settle()
    expect(store.current.item(probe.id)?.question?.kind == .noReport, "a paused goal cannot resume on progress alone")
    try! store.cancel(probe.id)
    print("PASS: TODO goal (app checklist, goal_set refused, task_done waits for open items, sent back in the turn, kept across attempts, change request item, no stand-in quote, no goal turns in a TODO chat, no-steps TODO sets its own, review checklist, no progress then blocked, task_ask ends, ended goal)")
}

// The chat sidebar: pinned is saved, and a narrow window widens to the left by what the sidebar lacks.
func testSidebarPin() {
    let old = UserDefaults.app.object(forKey: SidebarPin.pinnedKey)
    defer { UserDefaults.app.set(old, forKey: SidebarPin.pinnedKey) }
    UserDefaults.app.removeObject(forKey: SidebarPin.pinnedKey)
    expect(SidebarPin().pinned, "the sidebar starts pinned")
    SidebarPin().pinned = false
    expect(!SidebarPin().pinned, "unpinning is kept for the next start")

    let fits = ChatViewSize.sidebarFits
    let screen = NSRect(x: 0, y: 0, width: 1440, height: 900)
    let narrow = NSRect(x: 600, y: 100, width: 560, height: 600)
    let wider = SidebarPin.widened(narrow, content: 560, visible: screen)
    expect(wider == NSRect(x: 600 - (fits - 560), y: 100, width: fits, height: 600), "widens to the left, the chat stays put")
    let atEdge = SidebarPin.widened(NSRect(x: 0, y: 100, width: 560, height: 600), content: 560, visible: screen)
    expect(atEdge?.minX == 0 && atEdge?.width == fits, "at the screen's left edge it widens to the right")
    expect(SidebarPin.widened(NSRect(x: 0, y: 0, width: 700, height: 600), content: 700, visible: NSRect(x: 0, y: 0, width: 760, height: 900)) == nil,
           "no room on the screen: nil (the sidebar floats)")
    expect(SidebarPin.widened(NSRect(x: 0, y: 0, width: 900, height: 600), content: 900, visible: screen) == NSRect(x: 0, y: 0, width: 900, height: 600),
           "wide enough already: unchanged")
}

// The prompts one AI's answer sends, byte for byte, the way the chat sends them (8-6): a plain chat (first and second
// turn), two AIs called with @, a linked project with full auto on and off, a local model's short prompt in a plain chat
// and a local model's project work with the cloud AI that checks it; then a long chat with its state (one AI, @ two, its
// project) and the prompt for a new session (fresh: what a call without a session sends, Discussion.requestDebate; a
// project call carries it next to the whole one). The fake models take every call; paths, ids
// and the fixture commit are written as names. Compared with solo_prompts.golden, which the code before 8-6 wrote.
// Write a new golden file only on purpose: AI_ILLUMINATI_WRITE_SOLO_GOLDEN=<path> (then compare the diff by hand).
func soloPromptsCapture() -> String {
    let home = AccountStore.home, testRun = (home as NSString).deletingLastPathComponent
    let base = URL(fileURLWithPath: home).appendingPathComponent("solo-prompts")
    try? FileManager.default.removeItem(at: base)
    try! FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: base) }
    func clean(_ text: String) -> String {
        var text = text
        // A listed file's path is the resolved one (/private/var/…), whether or not the test home already starts there.
        for (path, name) in [(home, "$TEST_HOME"), (testRun, "$TEST_RUN")] where !path.isEmpty && path != "/" {
            text = text.replacingOccurrences(of: path, with: name).replacingOccurrences(of: "/private" + name, with: name)
        }
        // A local model's chat messages are JSON (ModelHub.encodeChat), whose key order changes every run: sorted here.
        let open = "<<ai-illuminati-local-chat>>", close = "<</ai-illuminati-local-chat>>"
        text = text.components(separatedBy: "\n").map { line in
            guard line.hasPrefix(open), let end = line.range(of: close),
                  let object = try? JSONSerialization.jsonObject(with: Data(line[line.index(line.startIndex, offsetBy: open.count)..<end.lowerBound].utf8)),
                  let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]) else { return line }
            return open + String(decoding: data, as: UTF8.self) + line[end.lowerBound...]
        }.joined(separator: "\n")
        return text.replacingOccurrences(of: "[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}", with: "<uuid>", options: .regularExpression)
            .replacingOccurrences(of: "\\b[0-9a-f]{40}\\b", with: "<sha>", options: .regularExpression)
    }
    var out = ""
    typealias Call = (account: String, prompt: String, fresh: String?)
    func record(_ chat: Discussion) -> () -> [Call] {
        var asked: [Call] = []
        chat.fakeModels.onCall = { account, call in recording {
            if case .plain = call.kind { asked.append((account.id + " plain", call.prompt, call.sessions?.fresh)) }
            else { asked.append((account.id, call.prompt, call.sessions?.fresh)) }
        } }
        chat.fakeModels.onWorkspace = { account, _, _, _, _ in .success(account.provider == .ollama ? "Local done." : "Done by \(account.name).") }
        chat.fakeModels.onAnswer = { _, _, _, _, _ in .success("Plain.") }
        return { recording { let all = asked; asked = []; return all } }
    }
    func settle(_ chat: Discussion) {
        let deadline = Date().addingTimeInterval(30)
        while Date() < deadline && chat.anyRunning { RunLoop.main.run(until: Date().addingTimeInterval(0.03)) }
        expect(!chat.anyRunning, "the captured turn finished")
    }
    // A whole long transcript is written as its digest and the instruction after it; a new session's prompt in full.
    func ask(_ chat: Discussion, _ name: String, _ question: String, mentioned: [String] = [], taken: () -> [Call]) {
        expect(chat.startTurn(room: chat.currentID, question: question, mentioned: mentioned) == nil, "\(name): the turn starts")
        settle(chat)
        // Several called at once answer in any order: by account, then by prompt.
        for call in taken().sorted(by: { $0.account != $1.account ? $0.account < $1.account : $0.prompt < $1.prompt }) {
            let prompt = clean(call.prompt)
            if prompt.utf8.count > ChatStateFiles.compactFrom, let marker = prompt.range(of: "\n[SOLO TURN]\n") {
                let digest = SHA256.hash(data: Data(prompt.utf8)).map { String(format: "%02x", $0) }.joined()
                out += "== \(name) \(call.account)\nsha256 \(digest), \(prompt.utf8.count) bytes, from [SOLO TURN]:\n" + prompt[marker.upperBound...] + "\n"
            } else {
                out += "== \(name) \(call.account)\n" + prompt + "\n"
            }
            if let fresh = call.fresh { out += "== \(name) \(call.account) fresh\n" + clean(fresh) + "\n" }
        }
    }
    func repository(_ name: String, rules: Bool = false) -> URL {
        let root = base.appendingPathComponent(name)
        try! FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        func git(_ args: [String]) { _ = try! ProjectProcess.git(args, root: root.path) }
        git(["init", "-b", "main"]); git(["config", "user.name", "Fixture"]); git(["config", "user.email", "fixture@example.invalid"])
        git(["remote", "add", "origin", root.path + "/unused-origin"])
        try! "Baseline\n".write(to: root.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
        if rules { try! "Rule: keep it short.\n".write(to: root.appendingPathComponent("AGENTS.md"), atomically: true, encoding: .utf8) }
        git(["add", "."]); git(["commit", "-m", "Initial"])
        return root
    }
    func link(_ chat: Discussion, _ root: URL, fullAuto: Bool? = nil) {
        var binding = WorkspaceBinding(roots: [WorkspaceRoot(path: root.path, directory: true)], project: try! ProjectProcess.inspect(root.path))
        binding.fullAuto = fullAuto
        chat.change(chat.currentID) { $0.workspace = binding }
    }
    let claude = Account(id: "sp-claude", provider: .claude, name: "Claude"), codex = Account(id: "sp-codex", provider: .codex, name: "ChatGPT")
    let local = Account(id: "sp-local", provider: .ollama, name: "Gemma 4 E4B", model: "gemma4:e4b")
    // A plain chat: one AI twice (the second turn has the first in its transcript), then both called with @.
    let model = AppModel()
    model.accounts = [claude, codex]
    model.sharedFolders = []
    let plain = Discussion(model: model)
    plain.configure { $0.mode = 0; $0.soloAccountID = claude.id }
    let plainTaken = record(plain)
    ask(plain, "plain-1", "Say hi.", taken: plainTaken)
    ask(plain, "plain-2", "And once more?", taken: plainTaken)
    ask(plain, "mentions", "What do you both think?", mentioned: [claude.id, codex.id], taken: plainTaken)
    // A linked Git project, full auto on and off.
    for fullAuto in [true, false] {
        let projectModel = AppModel()
        projectModel.accounts = [claude]
        projectModel.sharedFolders = []
        let work = Discussion(model: projectModel)
        work.configure { $0.mode = 0; $0.soloAccountID = claude.id }
        link(work, repository("repo-\(fullAuto)", rules: true), fullAuto: fullAuto)
        ask(work, "project-\(fullAuto ? "on" : "off")", "Say hi.", taken: record(work))
    }
    // A model on this Mac: its short prompt in a plain chat, then project work that a cloud AI checks.
    let localModel = AppModel()
    localModel.accounts = [local, claude]
    localModel.sharedFolders = []
    localModel.localEnabled = true
    let small = Discussion(model: localModel)
    small.configure { $0.mode = 0; $0.soloAccountID = local.id }
    let smallTaken = record(small)
    ask(small, "local-plain", "야 이름 뭐야", taken: smallTaken)
    small.newConversation()
    small.configure { $0.mode = 0 }
    link(small, repository("repo-local"))
    ask(small, "local-project", "README 고쳐", mentioned: [local.id], taken: smallTaken)
    // A long chat (over ChatStateFiles.compactFrom) with its state: every answer keeps the state, and a new session gets
    // the state, the record's path and the last turns instead of the whole transcript.
    func lengthen(_ chat: Discussion) {
        let turns = (0..<26).map { i -> ChatTurn in
            var t = ChatTurn(question: "Earlier question \(i)?"); t.mode = 0; t.modeVersion = 2; t.finalBy = "Claude"
            t.final = "Answer \(i): " + String(repeating: "a long earlier reply line \(i). ", count: 36)
            return t
        }
        chat.change(chat.currentID, save: true) { $0.turns = turns }
        ChatStateFiles.save("Goal: the long fixture chat.\nCurrent work: answering again.", to: ChatStateFiles.stateFile(chat.currentID))
    }
    let longModel = AppModel()
    longModel.accounts = [claude, codex]
    longModel.sharedFolders = []
    let long = Discussion(model: longModel)
    long.configure { $0.mode = 0; $0.soloAccountID = claude.id }
    let longTaken = record(long)
    lengthen(long)
    ask(long, "long-plain", "Go on.", taken: longTaken)
    lengthen(long)
    ask(long, "long-mentions", "Both again?", mentioned: [claude.id, codex.id], taken: longTaken)
    long.newConversation()
    long.configure { $0.mode = 0; $0.soloAccountID = claude.id }
    link(long, repository("repo-long"))
    lengthen(long)
    ask(long, "long-project", "Keep working.", taken: longTaken)
    return out
}

func testSoloPrompts() {
    let captured = soloPromptsCapture()
    if let path = ProcessInfo.processInfo.environment["AI_ILLUMINATI_WRITE_SOLO_GOLDEN"] {
        try! captured.write(toFile: path, atomically: true, encoding: .utf8)
        print("wrote \(path)")
    }
    expect(captured.contains("== plain-1 sp-claude\n") && captured.contains("== mentions sp-codex\n") && captured.contains("== project-on sp-claude\n")
           && captured.contains("== project-off sp-claude\n") && captured.contains("== local-plain sp-local\n") && captured.contains("== local-project sp-local\n")
           && captured.contains("== long-plain sp-claude\n") && captured.contains("== long-mentions sp-codex\n")
           && captured.contains("== long-project sp-claude fresh\n") && captured.contains("sha256 ")
           && captured.components(separatedBy: "[Chat state — a summary of the earlier turns").count == 5,
           "every way of answering was captured, new sessions too (one AI, @ two, the project's)")
    expect(captured.contains("<<ai-illuminati-local-chat>>[{\"content\"") && !captured.contains("<<ai-illuminati-local-chat>>[{\"role\""),
           "a local model's messages are written with sorted keys")
    let golden = (try? String(contentsOfFile: "tools/tests/solo_prompts.golden", encoding: .utf8)) ?? "(missing)"
    // Bytes, not String's ==: that one calls two spellings of the same letters (Unicode normalization) equal.
    if !captured.utf8.elementsEqual(golden.utf8) {
        let mine = captured.components(separatedBy: "\n"), theirs = golden.components(separatedBy: "\n")
        let first = (0..<min(mine.count, theirs.count)).first { !mine[$0].utf8.elementsEqual(theirs[$0].utf8) } ?? min(mine.count, theirs.count)
        expect(false, "prompts differ from solo_prompts.golden at line \(first + 1): got \(mine.indices.contains(first) ? mine[first] : "(end)") / golden \(theirs.indices.contains(first) ? theirs[first] : "(end)")")
    }
    print("PASS: plain, @, project and local prompts match the golden file byte for byte")
}
