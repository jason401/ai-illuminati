import Foundation
import AIAssistant
import AIWorkspace
import AIAccounts

func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
    if !condition() { fatalError("FAIL: " + message) }
}

guard let support = ProcessInfo.processInfo.environment["AI_ILLUMINATI_TEST_HOME"] else {
    fatalError("Test home required")
}
let root = URL(fileURLWithPath: support).appendingPathComponent("assistant-contract-\(UUID())")
let store = AssistantStore(root: root)
let center = AssistantCenter(store: store)
expect(!center.enabled, "assistant defaults to off")
expect(center.send("off") != nil, "disabled assistant rejects messages")
store.persona = AssistantPersona(name: "Haru", manner: "Quiet", setupDone: true)
let user = LaneMessage(kind: .user, text: "Private input")
store.append(user)
_ = try store.addLedger(kind: .waitingOn, who: "W", what: "Data", due: nil, source: nil, tainted: false,
                        note: nil, fromMessage: user.id)
let wake = try store.scheduleWake(at: Date().addingTimeInterval(700), reason: "Check again")
expect(store.wakes.contains(where: { $0.id == wake.id }), "wake is saved")
expect(store.takeDueWakes(now: wake.at.addingTimeInterval(-1)).isEmpty, "future wake is not consumed")
expect(store.takeDueWakes(now: wake.at).count == 1, "due wake is consumed once")
let prompt = AssistantContext.prompt(store: store, trigger: AssistantTrigger(kind: .user, reason: "test"))
expect(prompt.contains("Haru") && prompt.contains("Private input"), "persona and prior turns are supplied to a fresh engine")
expect(store.forget(user.id), "can forget a single message")
expect(store.recent(1).last?.isForgotten == true && store.openLedger.isEmpty, "forgotten message and linked ledger are removed")
expect(!AssistantContext.prompt(store: store, trigger: AssistantTrigger(kind: .brief, reason: "test")).contains("Private input"),
       "forgotten text stays out of new prompts")
for profile: AssistantProfile in [.user, .background, .tainted] {
    expect(AssistantPolicy.allows("assistant_propose_plan", profile: profile), "assistant can propose")
    for tool in ["git_push", "calendar_add_event", "job_start", "delegate_plan", "run_outside_sandbox", "external__unknown"] {
        expect(!AssistantPolicy.allows(tool, profile: profile), "unapproved action is unavailable: \(tool)")
    }
}
expect(!AssistantPolicy.allows("assistant_propose_plan", profile: .worker), "worker cannot delegate")
let folder = root.appendingPathComponent("files")
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
let inside = folder.appendingPathComponent("readme.txt"), outside = root.appendingPathComponent("outside.txt")
try Data("allowed".utf8).write(to: inside)
try Data("denied".utf8).write(to: outside)
let alias = folder.appendingPathComponent("alias")
try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: outside)
let scope = ToolContext(room: UUID(), roots: [WorkspaceRoot(path: folder.path, directory: true, writable: false)])
expect(AssistantFiles.shared.call("assistant_read_file", ["path": inside.path], context: scope)["isError"] as? Bool == false, "allowed file is read")
expect(AssistantFiles.shared.call("assistant_read_file", ["path": alias.path], context: scope)["isError"] as? Bool == true, "symlink cannot escape scope")
let planJSON: [String: Any] = [
    "id": UUID().uuidString, "created": Date().timeIntervalSinceReferenceDate,
    "goal": "Review files", "done": "One summary", "mode": "chat", "why": "User requested",
    "tainted": false, "state": "proposed", "hash": ""
]
var plan = try JSONDecoder().decode(AssistantPlan.self, from: JSONSerialization.data(withJSONObject: planJSON))
plan.hash = plan.fingerprint
center.enabled = true
var starts = 0
center.startPlan = { _ in starts += 1; return .success("work") }
var modified = plan
modified.goal = "Changed goal"
expect(store.savePlan(modified) && center.approve(modified.id) != nil && starts == 0, "changed plan cannot run")
expect(store.savePlan(plan) && center.approve(plan.id) == nil && starts == 1, "the exact approved plan can run")
expect(center.approve(plan.id) != nil && starts == 1, "an approval cannot be replayed")
center.enabled = false

// A forgotten routine card keeps no content (a Notion page body), on this Mac or the iPhone page.
let routineJSON: [String: Any] = [
    "id": UUID().uuidString, "created": Date().timeIntervalSinceReferenceDate, "goal": "Notes", "done": "One page", "mode": "notion",
    "why": "Routine", "tainted": false, "state": "proposed", "hash": "", "action": ["Content": "Private body", "Target": "To Do"]
]
let routine = try JSONDecoder().decode(AssistantPlan.self, from: JSONSerialization.data(withJSONObject: routineJSON))
let card = LaneMessage(kind: .plan, text: "Notes", plan: routine.id)
expect(store.savePlan(routine), "routine saved")
store.append(card)
expect(store.forget(card.id) && store.plan(routine.id)?.action?["Content"] == "" && store.plan(routine.id)?.state == .rejected,
       "forgetting a routine card clears its content")

// A wake cancelled after it was queued does not run.
let wakeStore = AssistantStore(root: root.appendingPathComponent("wakes"))
wakeStore.persona = AssistantPersona(name: "Haru", setupDone: true)
var quietDay = AssistantSettings(); quietDay.briefOn = false; quietDay.eveningOn = false; quietDay.nightOn = false
wakeStore.settings = quietDay
let waker = AssistantCenter(store: wakeStore)
var clock = Date()
waker.now = { clock }
waker.engines = { [Account(id: "wake-claude", provider: .claude, name: "Wake Claude")] }
waker.runTurn = { _ in .success("ok") }
waker.left = { _ in 100 }
let queued = try wakeStore.scheduleWake(at: clock.addingTimeInterval(700), reason: "Look again", now: clock)
clock = queued.at.addingTimeInterval(1)
wakeStore.changeBudget(now: clock) { $0.lastBackground = clock }   // 10-minute gap: the wake waits in the queue
waker.enabled = true
expect(waker.working == nil, "the wake waits for the gap")
expect(wakeStore.cancelWake(queued.id), "the assistant cancels the queued wake")
clock = clock.addingTimeInterval(700)
waker.tick()
expect(waker.working == nil, "a cancelled wake never runs")
_ = try wakeStore.scheduleWake(at: clock.addingTimeInterval(700), reason: "Real wake", now: clock)
clock = clock.addingTimeInterval(701)
waker.tick()
expect(waker.working == .wake, "a wake still in the file runs")
waker.enabled = false

// Hand-over: the new host waits for the old host's copy (iCloud may bring owner.json first), then starts from it.
let sync = root.appendingPathComponent("sync")
let oldStore = AssistantStore(root: root.appendingPathComponent("old")), newStore = AssistantStore(root: root.appendingPathComponent("new"))
oldStore.persona = AssistantPersona(name: "Haru", setupDone: true)
let oldHost = AssistantCenter(store: oldStore), newHost = AssistantCenter(store: newStore)
oldHost.device = { ("mac-a", "A") }; newHost.device = { ("mac-b", "B") }
oldHost.syncFolder = { sync }; newHost.syncFolder = { sync }
oldHost.enabled = true
oldHost.post(LaneMessage(kind: .user, text: "Before the hand-over"))
oldHost.hand(to: "mac-b", name: "B")
let copy = sync.appendingPathComponent("assistant/mirror.json"), held = root.appendingPathComponent("mirror-held.json")
expect(!oldHost.running && FileManager.default.fileExists(atPath: copy.path), "the old host writes its copy and stops")
try FileManager.default.moveItem(at: copy, to: held)
newHost.enabled = true
newHost.tick()
expect(!newHost.running && !FileManager.default.fileExists(atPath: copy.path), "the new host waits and writes no copy of its own")
try FileManager.default.moveItem(at: held, to: copy)
newHost.tick()
expect(newHost.running && newStore.persona.name == "Haru" && newStore.recent(5).contains { $0.text == "Before the hand-over" },
       "the new host starts from the handed-over copy")
newHost.enabled = false; oldHost.enabled = false
print("PASS: AIAssistant contract")
