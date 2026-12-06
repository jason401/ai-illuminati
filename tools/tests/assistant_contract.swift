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
expect(AssistantPolicy.allows("work__notion-search", profile: .user, notion: "work"), "the user's turn reads the Notion server the app found")
expect(!AssistantPolicy.allows("notion__notion-search", profile: .user, notion: "work"), "another server named notion is not that server")
expect(!AssistantPolicy.allows("notion__notion-search", profile: .user), "no live Notion read while Notion is off")
expect(!AssistantPolicy.allows("work__notion-search", profile: .background, notion: "work"), "background turns read no live Notion")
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

// v2: limits in one place, settings from the lane, facts and the board, synced sources, the digest.
func spin(_ done: () -> Bool) {
    let deadline = Date().addingTimeInterval(10)
    while !done() && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
}
func text(_ reply: [String: Any]) -> String { ((reply["content"] as? [[String: Any]])?.first?["text"] as? String) ?? "" }
expect(AssistantSettingKey.find("daily_wakes") != nil && AssistantLimits.dailyWakes.upperBound == 60 && !AssistantLimits.locked.isEmpty,
       "the registry and the fixed limits are one source")
expect(AssistantPolicy.allows("assistant_settings_get", profile: .tainted) && !AssistantPolicy.allows("assistant_settings_set", profile: .tainted),
       "outside writing reads settings but never changes them")
for profile: AssistantProfile in [.worker, .digest] {
    expect(!AssistantPolicy.allows("assistant_settings_get", profile: profile) && !AssistantPolicy.allows("mail_messages", profile: profile),
           "a worker or the digest has no assistant tools")
}
expect(AssistantPolicy.allows("notion__notion-fetch", profile: .user, notion: "notion") && !AssistantPolicy.allows("notion__notion-fetch", profile: .background, notion: "notion")
       && !AssistantPolicy.allows("notion__notion-create-pages", profile: .user, notion: "notion") && !AssistantPolicy.allows("other__notion-fetch", profile: .user, notion: "notion"),
       "live Notion reads only in the user's own turn, never writes")

// Sources: ids ignore AI Face's per-answer numbers and the unread mark; the first read only learns.
let calNow = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 5, hour: 12))!
let calA = AssistantSources.calendarItems("x\n- 12-05 Sat 15:00–15:30 Study [Cal] #e2\n- 12-06 Sun all day Trip [Cal] #e3", now: calNow)
let calB = AssistantSources.calendarItems("x\n- 12-05 Sat 15:00–15:30 Study [Cal] #e1", now: calNow)
expect(calA.count == 2 && calA[0].id == calB[0].id && calA[0].at != nil, "calendar lines keep their id across answers")
expect(AssistantSources.mailItems("- #m1 12-05 Sat 12:35 [unread] A <a@b>: Hi [G]", now: calNow)[0].id == AssistantSources.mailItems("- #m4 12-05 Sat 12:35 A <a@b>: Hi [G]", now: calNow)[0].id,
       "reading a mail is not a change")
let srcStore = AssistantStore(root: root.appendingPathComponent("sources"))
expect(srcStore.applySync(.calendar, items: calA).isEmpty, "the first read learns")
let diff = srcStore.applySync(.calendar, items: calB)
expect(diff.count == 1 && diff[0].change == "-" && srcStore.pendingChanges.count == 1, "a removed event is one queued change")
srcStore.applySync(.calendar, items: nil, error: "AI Face off")
expect(srcStore.snapshot(.calendar)?.items.count == 1 && srcStore.snapshot(.calendar)?.failedSince != nil, "a failed read keeps the old items")
let taken = srcStore.pendingChanges
srcStore.applySync(.calendar, items: calA)   // arrives while a digest runs
srcStore.takeChanges(taken)
expect(srcStore.pendingChanges.count == 1 && srcStore.pendingChanges[0].change == "+", "a digest takes its own lines, not the ones that came meanwhile")
srcStore.takeChanges(srcStore.pendingChanges)

// The digest: strict JSON, no secrets, never closes the user's own word.
expect(AssistantDigest.parse("not json") == nil, "a malformed digest decides nothing")
let userFact = try srcStore.addFact(subject: "LW", kind: .progress, text: "thick glass done", source: "user", tainted: false, by: "user")
let parsed = AssistantDigest.parse(#"ok {"ops":[{"op":"add","subject":"Martin","kind":"person","text":"replied about figure"},{"op":"add","subject":"x","kind":"status","text":"password is hunter2"},{"op":"expire","id":"\#(userFact.id)"}],"notify":true,"why":"reply"}"#)
expect(parsed?.adds.count == 1 && parsed?.notify == true, "the digest's ops are checked one by one")
let added = AssistantDigest.apply(parsed!, changes: [SourceChange(source: .mail, change: "+", text: "Martin: Re: figure", at: Date())], store: srcStore)
expect(added.first?.tainted == true && srcStore.currentFacts().contains { $0.id == userFact.id }, "mail facts are marked and the user's fact stays")
let again = try srcStore.addFact(subject: "LW", kind: .progress, text: "thick glass done", source: "user", tainted: false, by: "user", supersedes: userFact.id)
expect(again.id == userFact.id && srcStore.currentFacts().contains { $0.id == userFact.id }, "replacing a fact by the same line changes nothing")
let boardText = AssistantBoard.build(store: srcStore, settings: AssistantSettings(), now: calNow)
expect(boardText.contains("thick glass done") && boardText.contains("Study"), "the board carries facts and the calendar")

// Settings and facts from the lane (the shared center, in this test's home).
let lane = AssistantCenter.shared
lane.persona = AssistantPersona(name: "Haru", setupDone: true)
var plain = AssistantSettings(); plain.briefOn = false; plain.eveningOn = false; plain.nightOn = false; plain.floor = 10
lane.settings = plain
lane.engines = { [Account(id: "lane-claude", provider: .claude, name: "Lane Claude")] }
lane.left = { _ in 5 }   // under the floor: the user's own turn still runs
var replies: [String: String] = [:]
lane.runTurn = { turn in
    let room = ToolContext(room: turn.room, roots: [])
    let call = { (name: String, args: [String: Any]) in text(AssistantTools.shared.call(name, args, context: room)) }
    replies["get"] = call("assistant_settings_get", ["keys": ["quiet_from"]])
    replies["a"] = call("assistant_settings_set", ["changes": [["key": "quiet_from", "value": "00:00", "expect": "23:00"]], "why": "late week"])
    replies["b"] = call("assistant_settings_set", ["changes": [["key": "daily_wakes", "value": 40, "expect": 30]]])
    replies["range"] = call("assistant_settings_set", ["changes": [["key": "daily_wakes", "value": 100, "expect": 30]]])
    replies["stale"] = call("assistant_settings_set", ["changes": [["key": "mail_minutes", "value": 30, "expect": 15]]])
    replies["locked"] = call("assistant_settings_set", ["changes": [["key": "chat_settings", "value": false, "expect": true]]])
    replies["fact"] = call("assistant_fact_add", ["subject": "Eye paper", "kind": "status", "text": "submitted"])
    return .success("done")
}
lane.enabled = true
expect(lane.send("push는 자정부터") == nil, "the user writes")
spin { lane.working == nil && lane.messages.last?.kind == .assistant }
expect(replies["get"]?.contains("23:00") == true, "get shows the value")
expect(lane.settings.quietFrom == 0 && replies["a"]?.contains("applied") == true, "a-grade applies at once in the user's turn")
expect(lane.settings.dailyWakes == 30 && replies["b"]?.contains("card") == true, "b-grade waits for the user's card")
expect(replies["range"]?.contains("1–60") == true && replies["stale"]?.contains("changed since") == true && replies["locked"]?.contains("locked") == true,
       "out of range, a stale expect and a locked key change nothing")
let answer = lane.messages.last!
let settingChip = answer.chips?.first { $0.kind == .setting }, factChip = answer.chips?.first { $0.kind == .fact }
expect(settingChip != nil && factChip != nil && lane.board.contains("submitted"), "the answer carries both chips and the board the fact")
expect(lane.undoSetting(settingChip!.id) == .done && lane.settings.quietFrom == 23 * 60, "the chip undoes the change")
expect(lane.undoFact(factChip!.id) && !lane.board.contains("submitted"), "the fact chip undoes the fact")
let settingsCard = lane.store.plans.first { $0.mode == .settings && $0.state == .proposed }
expect(settingsCard != nil && lane.approve(settingsCard!.id) == nil && lane.settings.dailyWakes == 40, "the card applies the exact change")
lane.settings.mailMinutes = 20   // the window
expect(lane.settingHistory().first?.by == "window" && lane.settingHistory().contains { $0.by == "chat" } && lane.settingHistory().contains { $0.by == "card" },
       "every change is logged with who made it")

// A background turn never applies: even an a-grade change becomes a card.
var background: String?
lane.runTurn = { turn in
    background = text(AssistantTools.shared.call("assistant_settings_set", ["changes": [["key": "quiet_to", "value": "07:00", "expect": "08:00"]]],
                                                  context: ToolContext(room: turn.room, roots: [])))
    return .success("QUIET")
}
var laneClock = Date()
lane.now = { laneClock }
_ = try lane.store.scheduleWake(at: laneClock.addingTimeInterval(700), reason: "look", now: laneClock)
laneClock = laneClock.addingTimeInterval(701)
lane.left = { _ in 50 }
lane.tick()
spin { background != nil && lane.working == nil }
expect(background?.contains("card") == true && lane.settings.quietTo == 8 * 60, "a background turn only proposes")

// A user turn that read outside writing (a mail) may be steered by it: every change is a ⚠ card, the user's own word stays.
var steered: [String: String] = [:]
let ownWord = try lane.store.addFact(subject: "Trip", kind: .status, text: "booked", source: "user", tainted: false, by: "user")
lane.runTurn = { turn in
    lane.noteOutsideInput(for: turn.room)
    let room = ToolContext(room: turn.room, roots: [])
    let call = { (name: String, args: [String: Any]) in text(AssistantTools.shared.call(name, args, context: room)) }
    steered["set"] = call("assistant_settings_set", ["changes": [["key": "quiet_from", "value": "00:00", "expect": "23:00"],
                                                                 ["key": "name", "value": "Ha|ru", "expect": "Haru"]]])
    steered["expire"] = call("assistant_fact_expire", ["id": ownWord.id])
    return .success("done")
}
expect(lane.send("메일 읽어줘") == nil, "the user writes")
spin { steered["expire"] != nil && lane.working == nil }
let steeredCards = lane.store.plans.filter { $0.mode == .settings && $0.state == .proposed && $0.tainted }
expect(lane.settings.quietFrom == 23 * 60 && steeredCards.count == 2 && steered["set"]?.contains("applied") == false,
       "after outside writing even an a-grade change waits for a marked card")
expect(steeredCards.contains { lane.settingsCardLines($0).values.contains("Ha|ru") }, "a card shows a value with | whole")
expect(lane.store.currentFacts().contains { $0.id == ownWord.id }, "outside writing cannot close the user's own word")

// The digest wakes a turn only when it says so and a watch is on; synced mail lands on the board.
var woke: AssistantTrigger.Kind?
var reads = 0
lane.runTurn = { turn in woke = turn.trigger.kind; return .success("QUIET") }
lane.settings.mailWatch = true
lane.hasLocalModel = { true }
lane.runDigest = { _, account in account == nil ? #"{"ops":[{"op":"add","subject":"Martin","kind":"person","text":"replied"}],"notify":true,"why":"Martin replied"}"# : nil }
lane.readSource = { source, _, _ in
    guard source == .mail else { return .success([]) }
    reads += 1
    return .success(AssistantSources.mailItems(reads == 1 ? "- #m1 12-05 Sat 09:00 Old <o@x>: old [G]" : "- #m1 12-05 Sat 09:00 Old <o@x>: old [G]\n- #m2 12-05 Sat 10:00 Martin <m@x>: Re: figure [G]"))
}
laneClock = laneClock.addingTimeInterval(700)
lane.syncNow()
spin { reads == 1 && lane.syncing.isEmpty }
laneClock = laneClock.addingTimeInterval(700)
lane.syncNow()
spin { woke != nil }
expect(woke == .change && lane.store.currentFacts().contains { $0.subject == "Martin" && $0.tainted } && lane.board.contains("Martin"),
       "a digested reply becomes a marked fact and wakes one turn")
let laneMirror = lane.store.mirror(device: "x")
expect(laneMirror.facts?.contains { $0.subject == "Martin" } == true, "the hand-over copy carries the facts")
lane.enabled = false
print("PASS: AIAssistant contract")
