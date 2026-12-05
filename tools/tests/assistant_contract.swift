import Foundation
import AIAssistant
import AIWorkspace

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
print("PASS: AIAssistant contract")
