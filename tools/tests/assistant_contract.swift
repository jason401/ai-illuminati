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
    // Only its own tools: everything else goes through the user's table (decide, below).
    for tool in ["git_push", "calendar_add_event", "job_start", "delegate_plan", "run_outside_sandbox", "external__unknown", "mail_read"] {
        expect(!AssistantPolicy.allows(tool, profile: profile), "not one of its own tools: \(tool)")
    }
}
expect(!AssistantPolicy.allows("assistant_propose_plan", profile: .worker), "worker cannot delegate")
for tool in ["git_push", "job_start", "delegate_plan", "run_outside_sandbox"] {
    expect(!AssistantPolicy.appReads.contains(tool) && !AssistantPolicy.appWrites.contains(tool), "never in the assistant's table: \(tool)")
}

// The table (AssistantPolicy.decide): every combination of the rule, the solo column, a read, the assistant's line,
// someone watching, outside writing and a grant.
func rank(_ d: AssistantDecision) -> Int { d == .allow ? 0 : d == .ask ? 1 : 2 }
for general: AssistantDecision in [.allow, .ask, .off] {
    for solo: AssistantDecision? in [nil, .ask, .off] {
        for reads in [false, true] { for shown in [false, true] { for present in [false, true] { for outside in [false, true] { for granted in [false, true] {
            let rule = AssistantToolRule(general: general, solo: solo, reads: reads, shown: shown)
            let d = AssistantPolicy.decide(rule, present: present, outside: outside, granted: granted)
            let label = "\(general) solo:\(String(describing: solo)) reads:\(reads) shown:\(shown) present:\(present) outside:\(outside) granted:\(granted) → \(d)"
            if !shown { expect(d == .off, "a server off for the assistant is off: " + label); continue }
            if !granted { expect(rank(d) >= rank(general), "never looser than the rule: " + label) }
            if !granted && !present, let solo { expect(rank(d) >= rank(solo), "alone, never looser than the solo column: " + label) }
            if present && !outside && !granted { expect(d == general, "while the user is there the solo column does nothing: " + label) }
            if outside && !reads { expect(d != .allow, "after outside writing a write never runs alone: " + label) }
            if granted && !(outside && !reads) { expect(d == .allow, "a grant opens off and ask: " + label) }
            if reads && !outside && !granted && !present { expect(d == AssistantPolicy.decide(rule, present: false, outside: true, granted: false), "outside writing leaves reads alone: " + label) }
        } } } } }
    }
}
var looser = AssistantToolRule(general: .ask, solo: .allow, reads: false)
expect(AssistantPolicy.decide(looser, present: false, outside: false, granted: false) == .ask, "a solo value looser than the rule is ignored")
looser.general = .off
expect(AssistantPolicy.decide(looser, present: false, outside: false, granted: false) == .off, "blocked stays off alone")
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

// ① Access cards: one call, today, or always (the App changes the table); irreversible only once, blocked only always.
var alwaysAsked: [String] = []
center.accessInfo = { name in ["work__notion-move-pages": (false, false), "work__danger": (false, true), "work__blocked": (true, false)][name] }
center.grantAlways = { alwaysAsked.append($0); return nil }
func makeCard(_ mode: String, _ action: [String: String], created: Date = Date()) -> AssistantPlan {
    let json: [String: Any] = ["id": UUID().uuidString, "created": created.timeIntervalSinceReferenceDate, "goal": mode + " card", "done": "",
                               "mode": mode, "action": action, "why": "meeting notes", "tainted": false, "state": "proposed", "hash": ""]
    var made = try! JSONDecoder().decode(AssistantPlan.self, from: JSONSerialization.data(withJSONObject: json))
    made.hash = made.fingerprint
    return made
}
func accessCard(_ tool: String) -> AssistantPlan {
    let card = makeCard("access", ["Tool": tool])
    expect(store.savePlan(card), "access card saved")
    return card
}
expect(!center.hasGrant("work__notion-move-pages"), "nothing granted yet")
expect(center.approve(accessCard("work__notion-move-pages").id, grant: .once) == nil && center.hasGrant("work__notion-move-pages"), "this once")
center.useGrant("work__notion-move-pages")
expect(!center.hasGrant("work__notion-move-pages"), "a one-call grant is used up by the call")
expect(center.approve(accessCard("work__notion-move-pages").id, grant: .today) == nil, "today only")
center.useGrant("work__notion-move-pages")
let todayGrant = center.shownGrants.first { $0.tool == "work__notion-move-pages" }
expect(center.hasGrant("work__notion-move-pages") && todayGrant?.scope == .today && todayGrant!.until <= Calendar.current.startOfDay(for: Date()).addingTimeInterval(86_400),
       "today's grant stays until midnight")
center.cancelGrant(todayGrant!.id)
expect(!center.hasGrant("work__notion-move-pages") && center.shownGrants.isEmpty, "the user cancels a grant")
let danger = accessCard("work__danger")
expect(center.approve(danger.id, grant: .today) != nil && center.approve(danger.id, grant: .once) == nil, "an irreversible tool only once")
let blockedCard = accessCard("work__blocked")
expect(center.approve(blockedCard.id, grant: .once) != nil && alwaysAsked.isEmpty, "a blocked tool needs the table changed")
expect(center.approve(blockedCard.id, grant: .always) == nil && alwaysAsked == ["work__blocked"] && !center.hasGrant("work__blocked"), "always changes the table, no grant kept")
expect(center.approve(accessCard("other__x").id, grant: .once) != nil, "a tool it cannot ask for is refused")

// ② Exact-call cards: the values as shown, refused when changed or older than a day.
var toolStarts: [AssistantPlan] = []
center.startPlan = { toolStarts.append($0); return .success("routine:" + $0.id.uuidString) }
func toolCard(_ arguments: String, age: TimeInterval = 0) -> AssistantPlan {
    let card = makeCard("tool", ["Tool": "work__notion-update-page", "Arguments": arguments], created: Date().addingTimeInterval(-age))
    expect(store.savePlan(card), "tool card saved")
    return card
}
var changedCard = toolCard(#"{"page_id":"p-1"}"#)
changedCard.action?["Arguments"] = #"{"page_id":"p-2"}"#
expect(store.savePlan(changedCard) && center.approve(changedCard.id) != nil && toolStarts.isEmpty, "changed values never run")
let old = toolCard(#"{"page_id":"p-1"}"#, age: AssistantCenter.toolCardLife + 60)
expect(center.approve(old.id) != nil && store.plan(old.id)?.state == .failed && toolStarts.isEmpty, "a card older than a day expires")
let fresh = toolCard(#"{"page_id":"p-1"}"#)
expect(center.approve(fresh.id) == nil && toolStarts.first?.action?["Arguments"] == #"{"page_id":"p-1"}"#, "the approved values run as they are")
center.completePlan(fresh.id, ok: true, summary: "updated")
expect(store.plan(fresh.id)?.state == .done, "its result is kept")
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
expect(AssistantPolicy.allows("assistant_request_access", profile: .tainted) && !AssistantPolicy.allows("assistant_request_access", profile: .worker),
       "asking for a tool is its own tool")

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

// One current line per topic (Mem0-style update): same subject and kind replaces, other dates stay, the user's word is kept.
let topicStore = AssistantStore(root: root.appendingPathComponent("topics"))
let t0 = Date()
let draft = try topicStore.addFact(subject: "Eye paper", kind: .progress, text: "draft 1 done", source: "assistant", tainted: false, by: "assistant", now: t0)
let draft2 = try topicStore.addFact(subject: " eye PAPER ", kind: .progress, text: "draft 2 sent to Butrus", source: "assistant", tainted: false, by: "assistant", now: t0.addingTimeInterval(60))
expect(draft2.supersedes == draft.id && topicStore.currentFacts(at: t0.addingTimeInterval(61)).filter { AssistantFact.topic($0.subject) == "eye paper" }.map(\.id) == [draft2.id]
       && topicStore.facts.contains { $0.id == draft.id && $0.validUntil != nil },
       "a new line on the same subject and kind closes the old one (case and spacing ignored), never deletes it")
let otherKind = try topicStore.addFact(subject: "Eye paper", kind: .decision, text: "target TUFFC", source: "assistant", tainted: false, by: "assistant", now: t0.addingTimeInterval(70))
expect(otherKind.supersedes == nil && topicStore.currentFacts(at: t0.addingTimeInterval(71)).contains { $0.id == draft2.id }, "another kind on the subject is its own line")
let mon = t0.addingTimeInterval(86_400), tue = t0.addingTimeInterval(2 * 86_400)
let meetA = try topicStore.addFact(subject: "Retina meeting", kind: .event, text: "Monday 10:00", validFrom: mon, source: "calendar", tainted: true, by: "digest", now: t0)
let meetB = try topicStore.addFact(subject: "Retina meeting", kind: .event, text: "Tuesday 10:00", validFrom: tue, source: "calendar", tainted: true, by: "digest", now: t0)
let meetA2 = try topicStore.addFact(subject: "Retina meeting", kind: .event, text: "Monday 10:00, room 201", validFrom: mon, source: "calendar", tainted: true, by: "digest",
                                    supersedes: meetA.id, now: t0.addingTimeInterval(5))
expect(meetB.supersedes == nil && meetA2.supersedes == meetA.id && topicStore.currentFacts(at: t0.addingTimeInterval(6)).filter { $0.kind == .event }.map(\.id).sorted() == [meetB.id, meetA2.id].sorted(),
       "events at another time stay separate; an event the AI names in supersedes is updated")
let dueA = try topicStore.addFact(subject: "IUS abstract", kind: .deadline, text: "due 12-10", validFrom: mon, source: "user", tainted: false, by: "user", now: t0)
let dueB = try topicStore.addFact(subject: "IUS abstract", kind: .deadline, text: "full paper due 12-11", validFrom: tue, source: "user", tainted: false, by: "user", now: t0)
expect(dueB.supersedes == nil && topicStore.currentFacts(at: t0).contains { $0.id == dueA.id }, "deadlines on other dates stay separate")
let own = try topicStore.addFact(subject: "Trip", kind: .status, text: "booked for 12-20", source: "user", tainted: false, by: "user", now: t0)
let mailed = AssistantDigest.apply(AssistantDigest.parse(#"{"ops":[{"op":"add","subject":"trip","kind":"status","text":"cancelled by the airline"}]}"#)!,
                                   changes: [SourceChange(source: .mail, change: "+", text: "Airline: your trip is cancelled", at: t0)], store: topicStore, now: t0.addingTimeInterval(10))
let tripLines = topicStore.currentFacts(at: t0.addingTimeInterval(11)).filter { AssistantFact.topic($0.subject) == "trip" }
expect(mailed.first?.supersedes == nil && tripLines.count == 2 && tripLines.contains { $0.id == own.id },
       "mail never closes the user's own word on the same topic: both stay current")
expect(topicStore.disagreements(at: t0.addingTimeInterval(11)).contains { group in Set(group.map(\.id)) == Set(tripLines.map(\.id)) }
       && !topicStore.disagreements(at: t0.addingTimeInterval(11)).contains { $0.contains { $0.kind == .event || $0.kind == .deadline } },
       "the kept pair goes to the night turn as facts that disagree; separate dates do not")
let guessTrip = try topicStore.addFact(subject: "Trip", kind: .status, text: "maybe rebooked", source: "lane:x", tainted: false, by: "assistant",
                                       keepUserWord: true, now: t0.addingTimeInterval(15))
expect(guessTrip.rank == 0 && guessTrip.supersedes == nil, "the assistant's own guess ranks below mail and closes nothing above it")
expect(topicStore.expireFact(guessTrip.id, at: t0.addingTimeInterval(16)), "the guess is closed")
let laneTrip = try topicStore.addFact(subject: "Trip", kind: .status, text: "rebooked for 12-21", source: "lane:x", tainted: false, by: "user",
                                      keepUserWord: true, now: t0.addingTimeInterval(20))
expect(laneTrip.rank == 3 && laneTrip.supersedes == mailed.first?.id && topicStore.currentFacts(at: t0.addingTimeInterval(21)).contains { $0.id == own.id },
       "the user's word from the lane replaces the mail line; with keepUserWord the older word stays")
let userTrip = try topicStore.addFact(subject: "Trip", kind: .status, text: "trip off", source: "user", tainted: false, by: "user", now: t0.addingTimeInterval(30))
expect(userTrip.supersedes == laneTrip.id, "the user's own turn replaces the newest line on the topic")
expect(topicStore.removeFact(userTrip.id) && topicStore.currentFacts(at: t0.addingTimeInterval(31)).contains { $0.id == laneTrip.id }, "undoing the chip opens the replaced line again")

// Facts from before 2a1c042 (review A1): a line saved in the user's own turn was by "assistant" with a lane source and ranked 3.
// A pure older store (no lane line by "user") moves all non-tainted lane lines even if saved after the commit date (e.g. a Mac
// still on stable); a store that already wrote a new-format lane+user line keeps post-cutoff guesses as "assistant".
let migrateStore = AssistantStore(root: root.appendingPathComponent("migrate"))
let preCut = ISO8601DateFormatter().date(from: "2026-12-05T09:00:00Z")!, postCut = ISO8601DateFormatter().date(from: "2026-12-06T19:00:00Z")!
let oldWord = try migrateStore.addFact(subject: "Eye paper", kind: .status, text: "figures done", source: "lane:old", tainted: false, by: "assistant", now: preCut)
let oldPostCommit = try migrateStore.addFact(subject: "Lab", kind: .status, text: "calibrated", source: "lane:old-late", tainted: false, by: "assistant", now: postCut)
let oldMailRead = try migrateStore.addFact(subject: "Grant", kind: .status, text: "approved", source: "lane:old", tainted: true, by: "assistant", now: preCut)
expect(oldWord.rank == 0, "an old line written as it was on disk reads as a guess")
migrateStore.setCursor("facts-version", "")   // as on a Mac upgrading from stable
let moved = migrateStore.facts
expect(moved.first { $0.id == oldWord.id }?.by == "user" && moved.first { $0.id == oldWord.id }?.rank == 3
       && moved.first { $0.id == oldPostCommit.id }?.by == "user" && moved.first { $0.id == oldMailRead.id }?.by == "assistant"
       && migrateStore.cursor("facts-version") == "2", "a pure old store moves all non-tainted lane lines (including post-commit); tainted stays")
let mailClose = try migrateStore.addFact(subject: "eye paper", kind: .status, text: "figures pending", source: "mail", tainted: true, by: "digest", now: postCut.addingTimeInterval(60))
expect(mailClose.supersedes == nil && migrateStore.currentFacts(at: postCut.addingTimeInterval(61)).contains { $0.id == oldWord.id },
       "a mail status no longer closes what the user said before the change")
let lateOld = try migrateStore.addFact(subject: "Visa", kind: .status, text: "filed", source: "lane:old2", tainted: false, by: "assistant", now: preCut)
expect(migrateStore.facts.first { $0.id == lateOld.id }?.by == "assistant", "the move runs once per store")
let mixedStore = AssistantStore(root: root.appendingPathComponent("migrate-mixed"))
let mixedOld = try mixedStore.addFact(subject: "Eye paper", kind: .status, text: "drafting", source: "lane:old", tainted: false, by: "assistant", now: preCut)
_ = try mixedStore.addFact(subject: "LW", kind: .status, text: "running", source: "lane:new-user", tainted: false, by: "user", now: postCut)
let mixedGuess = try mixedStore.addFact(subject: "Poster", kind: .status, text: "probably printed", source: "lane:new", tainted: false, by: "assistant", now: postCut.addingTimeInterval(10))
mixedStore.setCursor("facts-version", "")
let mixedMoved = mixedStore.facts
expect(mixedMoved.first { $0.id == mixedOld.id }?.by == "user" && mixedMoved.first { $0.id == mixedGuess.id }?.by == "assistant",
       "a store that already has a new-format lane+user line keeps post-cutoff guesses as assistant")

// Only progress and status close the topic's line by themselves; decisions, people, events and deadlines need supersedes.
let kindStore = AssistantStore(root: root.appendingPathComponent("kinds"))
let k0 = Date()
let localTime = DateFormatter(); localTime.locale = Locale(identifier: "en_US_POSIX"); localTime.dateFormat = "yyyy-MM-dd HH:mm"
let monday = localTime.date(from: "2026-12-07 10:00")!, wednesday = localTime.date(from: "2026-12-09 10:00")!
let twoMeetings = AssistantDigest.apply(AssistantDigest.parse(#"{"ops":[{"op":"add","subject":"Martin","kind":"event","text":"meeting Monday 10:00","valid_from":"2026-12-07 10:00"},{"op":"add","subject":"Martin","kind":"event","text":"meeting Wednesday 10:00","valid_from":"2026-12-09 10:00"}]}"#)!,
                                        changes: [SourceChange(source: .calendar, change: "+", text: "Martin 1:1", at: k0)], store: kindStore, now: k0)
expect(twoMeetings.count == 2 && twoMeetings.allSatisfy { $0.supersedes == nil } && twoMeetings.map(\.validFrom) == [monday, wednesday]
       && kindStore.currentFacts(at: k0.addingTimeInterval(1)).filter { $0.kind == .event }.count == 2,
       "one digest with Monday's and Wednesday's meeting keeps both, each at its own time")
let untimed = AssistantDigest.apply(AssistantDigest.parse(#"{"ops":[{"op":"add","subject":"Martin","kind":"event","text":"meeting sometime"},{"op":"add","subject":"Martin","kind":"event","text":"lunch sometime"}]}"#)!,
                                    changes: [SourceChange(source: .calendar, change: "+", text: "Martin", at: k0)], store: kindStore, now: k0.addingTimeInterval(2))
expect(untimed.count == 2 && untimed.allSatisfy { $0.supersedes == nil } && kindStore.currentFacts(at: k0.addingTimeInterval(3)).filter { $0.kind == .event }.count == 4
       && kindStore.disagreements(at: k0.addingTimeInterval(3)).isEmpty,
       "events without a time close nothing and are not asked about")
let postgres = try kindStore.addFact(subject: "Project X", kind: .decision, text: "use Postgres", source: "user", tainted: false, by: "user", now: k0)
let march = try kindStore.addFact(subject: "project x", kind: .decision, text: "ships in March", source: "user", tainted: false, by: "user", now: k0.addingTimeInterval(10))
let personA = try kindStore.addFact(subject: "Butrus", kind: .person, text: "back from travel", source: "user", tainted: false, by: "user", now: k0)
let personB = try kindStore.addFact(subject: "Butrus", kind: .person, text: "wants the LW draft", source: "user", tainted: false, by: "user", now: k0.addingTimeInterval(10))
expect(march.supersedes == nil && personB.supersedes == nil
       && Set(kindStore.currentFacts(at: k0.addingTimeInterval(11)).map(\.id)).isSuperset(of: [postgres.id, march.id, personA.id, personB.id])
       && kindStore.disagreements(at: k0.addingTimeInterval(11)).isEmpty,
       "two decisions (and two person lines) on one broad subject both stay current and are no night question")
let sqlite = try kindStore.addFact(subject: "Project X", kind: .decision, text: "use SQLite", source: "user", tainted: false, by: "user", supersedes: postgres.id, now: k0.addingTimeInterval(20))
expect(sqlite.supersedes == postgres.id && !kindStore.currentFacts(at: k0.addingTimeInterval(21)).contains { $0.id == postgres.id }
       && kindStore.currentFacts(at: k0.addingTimeInterval(21)).contains { $0.id == march.id },
       "a decision closes when its id is given")
let busy = try kindStore.addFact(subject: "Project X", kind: .status, text: "blocked on review", source: "user", tainted: false, by: "user", now: k0)
let free = try kindStore.addFact(subject: "Project X", kind: .status, text: "review done", source: "user", tainted: false, by: "user", now: k0.addingTimeInterval(30))
expect(free.supersedes == busy.id && !kindStore.currentFacts(at: k0.addingTimeInterval(31)).contains { $0.id == busy.id }, "status still replaces itself")
let sameA = try kindStore.addFact(subject: "Retina meeting", kind: .event, text: "Monday 10:00", validFrom: monday, source: "calendar", tainted: true, by: "digest", now: k0)
let sameB = try kindStore.addFact(subject: "Retina meeting", kind: .event, text: "Monday 10:00, room 201", validFrom: monday, source: "calendar", tainted: true, by: "digest", now: k0.addingTimeInterval(40))
expect(sameB.supersedes == nil && kindStore.disagreements(at: k0.addingTimeInterval(41)).contains { Set($0.map(\.id)) == [sameA.id, sameB.id] },
       "two lines on one event at the same time stay current and go to the night turn")
// A date without a time names a day, not a moment (review A4): two deadlines due the same day are two things, never a
// disagreement; two lines on one subject at the same time of day still are (above).
let sameDay = AssistantDigest.apply(AssistantDigest.parse(#"{"ops":[{"op":"add","subject":"IUS","kind":"deadline","text":"abstract due","valid_from":"2027-02-10"},{"op":"add","subject":"IUS","kind":"deadline","text":"registration due","valid_from":"2027-02-10"}]}"#)!,
                                    changes: [SourceChange(source: .mail, change: "+", text: "IUS dates", at: k0)], store: kindStore, now: k0)
let userDue = try kindStore.addFact(subject: "ius", kind: .deadline, text: "poster due", validFrom: sameDay.first?.validFrom, source: "user", tainted: false, by: "user", now: k0)
expect(sameDay.count == 2 && sameDay.allSatisfy { $0.supersedes == nil && Calendar.current.startOfDay(for: $0.validFrom) == $0.validFrom } && userDue.supersedes == nil
       && !kindStore.disagreements(at: k0.addingTimeInterval(1)).contains { $0.contains { AssistantFact.topic($0.subject) == "ius" } },
       "date-only deadlines on one day stay current and are no morning question")
// Explicit midnight ("2027-02-11 00:00") is NOT date-only, so conflicting deadlines at explicit 00:00 still disagree.
let explicitMidnight = AssistantDigest.apply(AssistantDigest.parse(#"{"ops":[{"op":"add","subject":"MidnightSync","kind":"deadline","text":"submit v1","valid_from":"2027-02-11 00:00"},{"op":"add","subject":"MidnightSync","kind":"deadline","text":"submit v2","valid_from":"2027-02-11 00:00"}]}"#)!,
                                             changes: [SourceChange(source: .mail, change: "+", text: "Midnight", at: k0)], store: kindStore, now: k0)
expect(explicitMidnight.count == 2 && kindStore.disagreements(at: k0.addingTimeInterval(1)).contains { Set($0.map(\.id)) == Set(explicitMidnight.map(\.id)) },
       "explicit midnight deadlines still count as a disagreement")
let orphan = try kindStore.addFact(subject: "Grant", kind: .decision, text: "apply in spring", source: "lane:x", tainted: false, by: "assistant", supersedes: "f_nothere00", now: k0)
expect(orphan.supersedes == nil && kindStore.currentFacts(at: k0.addingTimeInterval(1)).contains { $0.id == orphan.id }
       && ((try? String(contentsOf: root.appendingPathComponent("kinds/audit.jsonl"), encoding: .utf8)) ?? "").contains("f_nothere00"),
       "a supersedes id not on file keeps the new fact and logs the miss")
let orphanDigest = AssistantDigest.apply(AssistantDigest.parse(#"{"ops":[{"op":"add","subject":"Grant","kind":"deadline","text":"due 01-15","valid_from":"2027-01-15","supersedes":"f_gone000000"}]}"#)!,
                                         changes: [SourceChange(source: .mail, change: "+", text: "Grant office", at: k0)], store: kindStore, now: k0)
expect(orphanDigest.count == 1 && orphanDigest[0].supersedes == nil, "the digest keeps a fact whose supersedes id is gone")
let blankA = try kindStore.addFact(subject: "Thesis", kind: .progress, text: "chapter 1", source: "user", tainted: false, by: "user", now: k0)
let blankB = try kindStore.addFact(subject: "Thesis", kind: .progress, text: "chapter 2", source: "user", tainted: false, by: "user", supersedes: " ", now: k0.addingTimeInterval(1))
expect(blankB.supersedes == blankA.id, "a blank supersedes is no id: progress still replaces itself")
let oneOnOne = AssistantDigest.apply(AssistantDigest.parse(#"{"ops":[{"op":"add","subject":"Martin","kind":"event","text":"1:1","valid_from":"2026-12-07 15:00"},{"op":"add","subject":"Martin","kind":"event","text":"1:1","valid_from":"2026-12-09 15:00"}]}"#)!,
                                     changes: [SourceChange(source: .calendar, change: "+", text: "Martin 1:1", at: k0)], store: kindStore, now: k0)
expect(Set(oneOnOne.map(\.id)).count == 2, "the same words at another time are another event")

let notes = try (0..<45).map { try topicStore.addFact(subject: "Note \($0)", kind: .status, text: "x", source: "user", tainted: false, by: "user", now: t0) }
let digestPrompt = AssistantDigest.prompt(changes: [SourceChange(source: .mail, change: "+", text: "Butrus: Re: Eye paper draft", at: t0)],
                                          facts: [draft2] + notes, important: [], waited: [], now: t0)
expect(digestPrompt.contains(draft2.id) && digestPrompt.contains(notes[44].id) && !digestPrompt.contains(notes[5].id),
       "the digest sees the facts on the changed subjects first, then the newest")

// Progress (30 days) and status (14 days) want checking again; saying the line again starts it over. The night closes lines
// from mail, digests, Notion or the calendar and asks the user one question about a line the user said.
let checkStore = AssistantStore(root: root.appendingPathComponent("check"))
let c0 = Date(timeIntervalSince1970: 1_800_000_000), day = 86_400.0
let mailStatus = try checkStore.addFact(subject: "Reviewer", kind: .status, text: "waiting for reply", source: "mail", tainted: true, by: "digest", now: c0)
let userProgress = try checkStore.addFact(subject: "LW paper", kind: .progress, text: "resimulating", source: "user", tainted: false, by: "user", now: c0)
let userStatus = try checkStore.addFact(subject: "Visa", kind: .status, text: "renewal filed", source: "lane:x", tainted: false, by: "assistant", now: c0)
let venue = try checkStore.addFact(subject: "Venue", kind: .decision, text: "TUFFC", source: "user", tainted: false, by: "user", now: c0)
expect(checkStore.dueFacts(at: c0.addingTimeInterval(13 * day)).isEmpty
       && checkStore.dueFacts(at: c0.addingTimeInterval(14 * day + 1)).map(\.id).sorted() == [mailStatus.id, userStatus.id].sorted(),
       "status is due after 14 days, progress not yet, a decision never")
let visaAgain = try checkStore.addFact(subject: "visa", kind: .status, text: "renewal filed", source: "user", tainted: false, by: "user", now: c0.addingTimeInterval(10 * day))
expect(visaAgain.id == userStatus.id && checkStore.dueFacts(at: c0.addingTimeInterval(14 * day + 1)).map(\.id) == [mailStatus.id],
       "the same line said again starts its check date over")
let night = AssistantContext.nightCheck(store: checkStore, now: c0.addingTimeInterval(31 * day))
let nightParts = night.text.components(separatedBy: "\n\n")
expect(nightParts.count == 2 && nightParts[1].contains(mailStatus.id) && nightParts[1].contains("Expire") && !nightParts[1].contains(userStatus.id)
       && nightParts[0].contains(userStatus.id) && nightParts[0].contains("ask in the morning") && !night.text.contains(userProgress.id)
       && !night.text.contains(venue.id) && night.asked == [userStatus.id],
       "outside lines go to the night to close; one line the user said (the most overdue) becomes the morning question")
checkStore.markChecked(night.asked, at: c0.addingTimeInterval(31 * day))
expect(AssistantContext.nightCheck(store: checkStore, now: c0.addingTimeInterval(32 * day)).asked == [userProgress.id], "an asked line waits a new period; the next is asked")
let rival = try checkStore.addFact(subject: "LW paper", kind: .progress, text: "submitted", source: "mail", tainted: true, by: "digest", now: c0.addingTimeInterval(32 * day))
let disputedNight = AssistantContext.nightCheck(store: checkStore, now: c0.addingTimeInterval(32 * day))
expect(rival.supersedes == nil && disputedNight.asked.isEmpty && disputedNight.text.hasPrefix("Facts that disagree")
       && disputedNight.text.components(separatedBy: userProgress.id).count == 2 && Set(disputedNight.disputes) == [userProgress.id, rival.id],
       "a night with a disagreement keeps the one question for it; a disputed line is not listed twice")
// A line with an end date ends by itself: it is never due for a check (review, low).
let endStore = AssistantStore(root: root.appendingPathComponent("ends"))
let onLeave = try endStore.addFact(subject: "Martin", kind: .status, text: "on leave", validUntil: c0.addingTimeInterval(90 * day), source: "user", tainted: false, by: "user", now: c0)
let openLeave = try endStore.addFact(subject: "Emma", kind: .status, text: "on leave", source: "user", tainted: false, by: "user", now: c0)
expect(onLeave.recheckAt == nil && openLeave.recheckAt != nil && endStore.dueFacts(at: c0.addingTimeInterval(60 * day)).map(\.id) == [openLeave.id],
       "a status that ends on its own date is not asked about; one without an end is")

// 잊기: out of the facts at once, back with Undo for 30 days, then gone; erasing early is the user's. The copy for other Macs never has it.
let history = checkStore.root.appendingPathComponent("facts-history.jsonl")
expect(checkStore.forgetFact(venue.id, at: c0.addingTimeInterval(day)) && !checkStore.facts.contains { $0.id == venue.id }
       && checkStore.forgotten(at: c0.addingTimeInterval(day)).map(\.fact) == [venue] && checkStore.lookup("TUFFC").isEmpty,
       "a forgotten fact leaves the facts and lookup and waits in the history")
let checkCopy = checkStore.mirror(device: "x", now: c0.addingTimeInterval(day))
expect(checkCopy.facts?.contains(venue) == false && checkCopy.forgotten?.map(\.fact) == [venue] && FileManager.default.fileExists(atPath: history.path),
       "the hand-over copy carries the forgotten fact only as its Undo line")
expect(checkStore.restoreFact(venue.id, at: c0.addingTimeInterval(30 * day)) && checkStore.currentFacts(at: c0.addingTimeInterval(30 * day)).contains(venue)
       && checkStore.forgotten(at: c0.addingTimeInterval(30 * day)).isEmpty, "Undo within 30 days brings the line back as it was")
expect(checkStore.forgetFact(venue.id, at: c0.addingTimeInterval(31 * day)) && checkStore.forgetFact(mailStatus.id, at: c0.addingTimeInterval(40 * day))
       && checkStore.forgotten(at: c0.addingTimeInterval(61 * day + 1)).map(\.fact.id) == [mailStatus.id]
       && !((try? String(contentsOf: history, encoding: .utf8)) ?? "").contains("TUFFC") && !checkStore.restoreFact(venue.id, at: c0.addingTimeInterval(61 * day + 1)),
       "after 30 days the history line is cleaned up and cannot come back")
let fromMessage = UUID()
checkStore.append(LaneMessage(id: fromMessage, kind: .user, text: "Grant renewal is in"))
let spoken = try checkStore.addFact(subject: "Grant", kind: .status, text: "renewal in", source: "lane:x", tainted: false, by: "assistant", message: fromMessage, now: c0)
expect(checkStore.forgetFact(spoken.id, at: c0.addingTimeInterval(41 * day)) && checkStore.forget(fromMessage)
       && !checkStore.forgotten(at: c0.addingTimeInterval(41 * day)).contains { $0.fact.id == spoken.id }, "forgetting the message takes its forgotten fact out of the history too")
expect(checkStore.eraseForgotten(mailStatus.id, at: c0.addingTimeInterval(41 * day)) && checkStore.forgotten(at: c0.addingTimeInterval(41 * day)).isEmpty
       && !checkStore.restoreFact(mailStatus.id, at: c0.addingTimeInterval(41 * day)), "the user can erase a forgotten line for good")

// Hand-over (review A4): the Undo list goes whole with the copy and replaces the other Mac's, so a fact whose message one Mac
// forgot never comes back from another Mac's older list. A copy from before that keeps only this Mac's lines for facts it lacks.
let macB = AssistantStore(root: root.appendingPathComponent("macB")), macA = AssistantStore(root: root.appendingPathComponent("macA"))
let h0 = Date(timeIntervalSince1970: 1_810_000_000)
let figuresSaid = LaneMessage(at: h0, kind: .user, text: "Eye paper: figures done")
macB.append(figuresSaid)
let figures = try macB.addFact(subject: "Eye paper", kind: .progress, text: "figures done", source: "lane:x", tainted: false, by: "user",
                               message: figuresSaid.id, now: h0)
expect(macB.forgetFact(figures.id, at: h0.addingTimeInterval(60)), "B forgets the fact in the window")
macA.adopt(macB.mirror(device: "B", now: h0.addingTimeInterval(120)))
expect(macA.forgotten(at: h0.addingTimeInterval(120)).map(\.fact.id) == [figures.id], "A takes over with B's Undo list")
expect(macA.forget(figuresSaid.id) && macA.forgotten(at: h0.addingTimeInterval(150)).isEmpty, "A forgets the message, and its fact's Undo with it")
macB.adopt(macA.mirror(device: "A", now: h0.addingTimeInterval(180)))
expect(!macB.restoreFact(figures.id, at: h0.addingTimeInterval(200)) && !macB.facts.contains { $0.id == figures.id }
       && macB.forgotten(at: h0.addingTimeInterval(200)).isEmpty, "back on B, Undo cannot bring back the fact A forgot with its message")
let macC = AssistantStore(root: root.appendingPathComponent("macC"))
let lostVisa = try macC.addFact(subject: "Visa", kind: .status, text: "filed", source: "user", tainted: false, by: "user", now: h0)
let keptVenue = try macC.addFact(subject: "Venue", kind: .decision, text: "TUFFC", source: "user", tainted: false, by: "user", now: h0)
expect(macC.forgetFact(lostVisa.id, at: h0.addingTimeInterval(60)) && macC.forgetFact(keptVenue.id, at: h0.addingTimeInterval(60)), "C forgets two lines")
var olderCopy = macA.mirror(device: "A", now: h0.addingTimeInterval(300))
olderCopy.forgotten = nil; olderCopy.facts = (olderCopy.facts ?? []) + [keptVenue]
macC.adopt(olderCopy)
expect(macC.forgotten(at: h0.addingTimeInterval(300)).map(\.fact.id) == [lostVisa.id] && macC.facts.contains { $0.id == keptVenue.id },
       "an older copy without the Undo list: only the Undo of a fact the copy lacks stays")
// The window reads the history again only when the file changed (here another writer emptied it).
try Data().write(to: macC.root.appendingPathComponent("facts-history.jsonl"))
expect(macC.forgotten(at: h0.addingTimeInterval(300)).isEmpty, "a changed history file is read again")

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

// Only reads of someone else's writing mark the turn: after the calendar, TODOs or a skill the user's word stays theirs (rank 3),
// after a mail it is tainted, and the assistant's own inference is a guess (rank 0).
for name in ["calendar_events", "calendar_list", "todo_list", "skill_read", "project_memory_search", "assistant_lookup", "assistant_fact_add"] {
    expect(!AssistantPolicy.readsOutside(name), "\(name) is the app's own record")
}
for name in ["mail_messages", "mail_read", "messages_read", "messages_search", "read_chat", "assistant_read_file", "web_fetch",
             "work__notion-fetch", "gdrive__read_file_content", "some_new_read", "assistant_search_lane"] {
    expect(AssistantPolicy.readsOutside(name), "\(name) brings outside writing")
}
// A server the user marks as their own pages (Notion, Drive by default) is not outside writing; writing the calendar brings nothing in.
let serverOutside = AssistantPolicy.serverOutside
AssistantPolicy.serverOutside = { $0 != "work" }
expect(!AssistantPolicy.readsOutside("work__notion-fetch") && AssistantPolicy.readsOutside("gmail__search_threads")
       && !AssistantPolicy.readsOutside("calendar_add_event") && !AssistantPolicy.readsOutside("todo_add"), "outside by the server's mark")
AssistantPolicy.serverOutside = serverOutside
var said: [String: String] = [:]
var turnReads: [String] = []
lane.runTurn = { turn in
    for name in turnReads { lane.noteToolCall(name, for: turn.room) }
    let room = ToolContext(room: turn.room, roots: [])
    let call = { (name: String, args: [String: Any]) in text(AssistantTools.shared.call(name, args, context: room)) }
    if turnReads.contains("mail_read") {
        said["mail"] = call("assistant_fact_add", ["subject": "Grant", "kind": "status", "text": "renewal approved", "from_user": true])
    } else {
        said["word"] = call("assistant_fact_add", ["subject": "Retina deck", "kind": "progress", "text": "slides done", "from_user": true])
        said["guess"] = call("assistant_fact_add", ["subject": "Retina deck", "kind": "decision", "text": "probably shown Tuesday"])
    }
    return .success("done")
}
turnReads = ["calendar_events", "todo_list", "skill_read"]
expect(lane.send("Retina deck 슬라이드 다 했어") == nil, "the user writes")
spin { said["guess"] != nil && lane.working == nil }
let deckWord = lane.store.facts.first { $0.subject == "Retina deck" && $0.kind == .progress }
let deckGuess = lane.store.facts.first { $0.subject == "Retina deck" && $0.kind == .decision }
expect(deckWord?.tainted == false && deckWord?.rank == 3 && deckWord?.by == "user" && deckWord?.source.hasPrefix("lane:") == true,
       "a turn that only looked at the calendar, TODOs and a skill keeps the user's word at rank 3")
expect(deckGuess?.by == "assistant" && deckGuess?.rank == 0, "the assistant's own inference is a guess at rank 0")
turnReads = ["calendar_events", "mail_read"]
expect(lane.send("그 메일 보고 정리해줘") == nil, "the user writes")
spin { said["mail"] != nil && lane.working == nil }
let grant = lane.store.facts.first { $0.subject == "Grant" }
expect(grant?.tainted == true && grant?.by == "assistant" && grant?.rank == 0, "a turn that read a mail stays tainted, even for what it calls the user's word")

// A lasting fact about the user is a proposal for the app's memory (the App's knowledge review), never saved here; the
// user's skills are listed so skill_read can be used, within 800 characters, those that match the turn first.
var proposed: [(text: String, evidence: String, turn: UUID, question: String, outside: Bool)] = []
lane.proposeUserFact = { text, evidence, turn, question, outside in
    proposed.append((text, evidence, turn, question, outside)); return proposed.count > 1 ? "one per turn" : nil
}
lane.skills = { [("meeting-result-slides", "Make meeting slides from results."), ("todo-authoring", "Write TODOs.")] }
lane.readSkill = { $0 == "todo-authoring" ? "[Skill: todo-authoring] the body" : nil }
var offered: [String: String] = [:], laneTools: [String] = [], proposePrompt = ""
lane.runTurn = { turn in
    proposePrompt = turn.prompt
    let room = ToolContext(room: turn.room, roots: [])
    laneTools = AssistantTools.shared.tools(context: room).compactMap { $0["name"] as? String }
    let call = { (name: String, args: [String: Any]) in text(AssistantTools.shared.call(name, args, context: room)) }
    offered["propose"] = call("assistant_user_fact_propose", ["text": "회의는 화요일", "evidence": "Subject: 일정 변경 (boss@lab.org) · 회의는 화요일로 해줘"])
    offered["again"] = call("assistant_user_fact_propose", ["text": "회의는 화요일", "evidence": "회의는 화요일로 해줘"])
    offered["read"] = call("skill_read", ["name": "todo-authoring"])
    offered["missing"] = call("skill_read", ["name": "nope"])
    return .success("done")
}
let factsBefore = lane.store.facts.count
expect(lane.send("회의는 화요일로 해줘") == nil, "the user writes")
spin { offered["missing"] != nil && lane.working == nil }
expect(proposed.first?.text == "회의는 화요일" && proposed.first?.question == "회의는 화요일로 해줘" && proposed.first?.outside == false
       && proposed.first?.evidence.hasSuffix(" 회의는 화요일로 해줘") == true && proposed.first?.evidence.contains("boss@") == false
       && proposed.first?.evidence.contains("Subject") == false
       && offered["propose"]?.contains("not saved") == true && offered["again"]?.contains("one per turn") == true
       && lane.store.facts.count == factsBefore, "a user fact goes to the App as a candidate, and nothing is saved in the assistant's or the user's facts")
expect(laneTools.contains("assistant_user_fact_propose") && laneTools.contains("skill_read") && !laneTools.contains("remember")
       && !laneTools.contains("memory_replace"), "the turn may propose a user fact and read skills, never write the user's facts")
expect(proposePrompt.contains("[Skills]") && proposePrompt.contains("- todo-authoring — Write TODOs.")
       && proposePrompt.contains("assistant_user_fact_propose") && proposePrompt.contains("progress, plans and schedules stay in assistant_fact_add"),
       "the prompt lists the skills and says what goes where")
expect(!AssistantPolicy.allows("assistant_user_fact_propose", profile: .tainted) && AssistantPolicy.allows("assistant_user_fact_propose", profile: .background)
       && !AssistantPolicy.allows("assistant_user_fact_propose", profile: .digest), "outside writing cannot propose a user fact")
expect(offered["read"]?.contains("the body") == true && offered["missing"]?.contains("No such") == true, "skill_read reads a listed skill only")
let manySkills = (0..<30).map { (name: "skill-\($0)", description: "Generic procedure number \($0) for routine work.") }
    + [(name: "hydrophone-scan", description: "Process hydrophone scan data into pressure maps. " + String(repeating: "Detail. ", count: 120))]
let skillPrompt = AssistantContext.prompt(store: store, trigger: AssistantTrigger(kind: .user, reason: "test", payload: "hydrophone scan 정리해줘"), skills: manySkills)
let skillBlock = "[Skills]" + (skillPrompt.components(separatedBy: "[Skills]").last ?? "").components(separatedBy: "\n\n")[0]
expect(skillBlock.count <= 800 && skillBlock.contains("- hydrophone-scan") && skillBlock.contains("more not listed"),
       "a long list keeps 800 characters, the matching skill first: \(skillBlock)")
expect(!AssistantContext.prompt(store: store, trigger: AssistantTrigger(kind: .user, reason: "test")).contains("[Skills]"), "no skills, no list")

// A user turn that read a mail never proposes a user fact (review A6): the gateway's list leaves the tool out and a call
// is refused with the reason, before anything reaches the App; the evidence holds only the user's own sentences (A7).
expect(!AssistantPolicy.allows("assistant_user_fact_propose", profile: .user, outside: true)
       && AssistantPolicy.allows("assistant_user_fact_propose", profile: .user)
       && AssistantPolicy.allows("assistant_fact_add", profile: .user, outside: true), "after an outside read the user turn keeps its other tools")
let proposedBefore = proposed.count
offered = [:]
lane.runTurn = { turn in
    lane.noteToolCall("mail_read", for: turn.room)
    let room = ToolContext(room: turn.room, roots: [])
    offered["mail"] = text(AssistantTools.shared.call("assistant_user_fact_propose", ["text": "금요일엔 쉰다", "evidence": "금요일엔 쉬어"], context: room))
    return .success("done")
}
expect(lane.send("메일 보고 금요일엔 쉬어") == nil, "the user writes")
spin { offered["mail"] != nil && lane.working == nil }
expect((offered["mail"]?.contains("메일·외부 글을 읽은 차례에는 사용자 사실 후보를 낼 수 없어요") == true || offered["mail"]?.contains("cannot propose a user fact") == true)
       && proposed.count == proposedBefore, "a turn that read a mail is refused and nothing reaches the candidate inbox: \(offered["mail"] ?? "")")

// The evidence must be the user's own sentence (review A2): a quote under 8 characters, or one that matches no sentence of the
// user's message (a pasted mail the model quotes), is refused with the reason; the whole message is never sent instead.
offered = [:]
lane.runTurn = { turn in
    let room = ToolContext(room: turn.room, roots: [])
    let call = { (name: String, args: [String: Any]) in text(AssistantTools.shared.call(name, args, context: room)) }
    offered["short"] = call("assistant_user_fact_propose", ["text": "커피 좋아함", "evidence": "커피"])
    offered["unmatched"] = call("assistant_user_fact_propose", ["text": "금요일 휴무", "evidence": "Dear all, the lab is closed on Fridays from now on."])
    offered["none"] = call("assistant_user_fact_propose", ["text": "금요일 휴무"])
    return .success("done")
}
expect(lane.send("아래 메일 좀 봐줘\nFrom: admin@lab.org\nThe lab is closed on Fridays.") == nil, "the user writes")
spin { offered["none"] != nil && lane.working == nil }
expect((offered["short"]?.contains("8") == true) && (offered["unmatched"]?.contains("matches no sentence") == true || offered["unmatched"]?.contains("맞지 않아") == true)
       && offered["none"]?.contains("8") == true && proposed.count == proposedBefore,
       "short or unmatched evidence is refused and nothing reaches the candidate inbox: \(offered)")
offered = [:]
lane.runTurn = { turn in
    let room = ToolContext(room: turn.room, roots: [])
    offered["padded"] = text(AssistantTools.shared.call("assistant_user_fact_propose", ["text": "고수 싫어함", "evidence": "네. 저는 고수를 싫어합니다"], context: room))
    return .success("done")
}
expect(lane.send("네.") == nil, "the user writes a short reply")
spin { offered["padded"] != nil && lane.working == nil }
expect((offered["padded"]?.contains("matches no sentence") == true || offered["padded"]?.contains("맞지 않아") == true) && proposed.count == proposedBefore,
       "a model-written long quote wrapping a tiny user sentence ('네.') is refused: \(offered)")

// assistant_lookup brings outside writing only when a line it returns is outside (review A3): the user's own facts leave the turn
// clean; a lane or mail line marks it, and then no user fact is proposed. assistant_search_lane always marks it.
var looked: [String: String] = [:]
lane.runTurn = { turn in
    let room = ToolContext(room: turn.room, roots: [])
    let call = { (name: String, args: [String: Any]) in text(AssistantTools.shared.call(name, args, context: room)) }
    looked["facts"] = call("assistant_lookup", ["query": "Retina deck", "source": "facts"])
    looked["clean"] = lane.outsideInput(for: turn.room) ? "outside" : "clean"
    looked["lane"] = call("assistant_lookup", ["query": "Retina deck", "source": "lane"])
    looked["marked"] = lane.outsideInput(for: turn.room) ? "outside" : "clean"
    looked["propose"] = call("assistant_user_fact_propose", ["text": "슬라이드 끝냄", "evidence": "Retina deck 슬라이드 다 했어"])
    return .success("done")
}
expect(lane.send("Retina deck 슬라이드 다 했어") == nil, "the user writes")
spin { looked["propose"] != nil && lane.working == nil }
expect(looked["facts"]?.contains("slides done") == true && looked["clean"] == "clean" && looked["lane"]?.contains("[lane") == true && looked["marked"] == "outside"
       && (looked["propose"]?.contains("cannot propose a user fact") == true || looked["propose"]?.contains("사용자 사실 후보를 낼 수 없어요") == true),
       "a lookup of the user's facts keeps the turn clean; lane lines mark it outside: \(looked)")
expect(proposed.count == proposedBefore, "nothing reached the candidate inbox after the lane lookup")
lane.proposeUserFact = nil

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

// The morning question (review A5, low): the night picks it; its lines count as asked only once the brief puts it in the lane
// (a quiet brief asks nothing). A disagreement asked about waits 7 days, and meanwhile the most overdue line the user said is asked.
lane.readSource = nil; lane.runDigest = nil; lane.settings.mailWatch = false
let staleWord = try lane.store.addFact(subject: "Grant", kind: .status, text: "draft with Butrus", source: "user", tainted: false, by: "user",
                                       now: laneClock.addingTimeInterval(-15 * 86_400))
let lwMine = try lane.store.addFact(subject: "LW paper", kind: .progress, text: "resimulating", source: "user", tainted: false, by: "user",
                                    now: laneClock.addingTimeInterval(-86_400))
let lwMail = try lane.store.addFact(subject: "LW paper", kind: .progress, text: "submitted", source: "mail", tainted: true, by: "digest", now: laneClock)
var nightPrompts: [String] = [], timedRuns = 0, briefText = "QUIET", nightSummary = "Question: 아직 Butrus와 초안 중이야?", nightAnswer = "QUIET"
lane.runTurn = { turn in
    guard [.night, .brief].contains(turn.trigger.kind) else { return .success("QUIET") }
    if turn.trigger.kind == .night {
        nightPrompts.append(turn.prompt)
        lane.store.setDaySummary(nightSummary, for: laneClock)
    }
    timedRuns += 1
    return .success(turn.trigger.kind == .brief ? briefText : nightAnswer)
}
func runTimed(_ kind: AssistantTrigger.Kind) {
    let minute = Calendar.current.component(.hour, from: laneClock) * 60 + Calendar.current.component(.minute, from: laneClock)
    var s = lane.settings
    s.nightOn = kind == .night; s.briefOn = kind == .brief
    if kind == .night { s.nightTime = minute } else { s.briefTime = minute }
    lane.settings = s
    let before = timedRuns
    lane.tick()
    spin { timedRuns > before && lane.working == nil }
    expect(timedRuns > before, "the \(kind.rawValue) turn ran")
}
func checkedAt(_ id: String) -> Date? { lane.store.facts.first { $0.id == id }?.checked }
func nightWhy() -> String { nightPrompts.last?.components(separatedBy: "[Why you woke]").last ?? "" }   // the board lists every id
func taggedAsked(_ id: String, _ text: String) -> Bool { text.components(separatedBy: "\n").contains { $0.contains(id) && $0.contains("asked lately") } }
runTimed(.night)
expect(nightWhy().contains("Facts that disagree") && nightWhy().contains(lwMail.id) && !nightWhy().contains(staleWord.id),
       "a disagreement takes the night's one question: \(nightWhy())")
laneClock = laneClock.addingTimeInterval(60)
runTimed(.brief)
expect(Set(AssistantContext.nightCheck(store: lane.store, now: laneClock).disputes) == [lwMine.id, lwMail.id] && checkedAt(staleWord.id) == nil,
       "a quiet brief put no question in the lane: nothing counts as asked")
laneClock = laneClock.addingTimeInterval(86_400)
runTimed(.night)
laneClock = laneClock.addingTimeInterval(60)
briefText = "좋은 아침. 질문: LW paper는 아직 재시뮬레이션 중이야, 아니면 제출했어?"
runTimed(.brief)
let askedDay = laneClock
let afterAsk = AssistantContext.nightCheck(store: lane.store, now: askedDay.addingTimeInterval(86_400))
expect(afterAsk.disputes.isEmpty && afterAsk.asked == [staleWord.id] && taggedAsked(lwMail.id, afterAsk.text),
       "the asked disagreement waits (still listed to settle); meanwhile the most overdue line is the question: \(afterAsk.text)")
expect(Set(AssistantContext.nightCheck(store: lane.store, now: askedDay.addingTimeInterval(7 * 86_400 + 60)).disputes) == [lwMine.id, lwMail.id],
       "after 7 days the disagreement is asked again")
laneClock = laneClock.addingTimeInterval(86_400)
runTimed(.night)
expect(nightWhy().contains(staleWord.id) && nightWhy().contains("ask in the morning") && taggedAsked(lwMail.id, nightWhy()) && checkedAt(staleWord.id) == nil,
       "the night asks about the stale line; not checked before the brief")
laneClock = laneClock.addingTimeInterval(60)
briefText = "좋은 아침. 질문: Grant 초안은 아직 Butrus와 작업 중이야?"
runTimed(.brief)
expect(abs((checkedAt(staleWord.id) ?? .distantPast).timeIntervalSince(laneClock)) < 1, "the brief asked it: its check date starts over")
lane.forgetFact(staleWord.id)
expect(lane.forgottenFacts.first?.fact.id == staleWord.id && !lane.board.contains("draft with Butrus")
       && lane.store.mirror(device: "x").facts?.contains { $0.id == staleWord.id } == false, "잊기 leaves the board and the copy, and waits for Undo")
expect(lane.undoForget(staleWord.id) && lane.board.contains("draft with Butrus") && lane.forgottenFacts.isEmpty, "Undo in the window brings it back")

// Which question went out (review A5): only a brief with a "질문:" line asks, only after a night summary with "Question:" (a day
// line under it is not the summary), and only about the disagreement it names; one asked lately stays on the night's list.
let budgetMine = try lane.store.addFact(subject: "Budget", kind: .status, text: "waiting for approval", source: "user", tainted: false, by: "user", now: laneClock.addingTimeInterval(-7_200))
let budgetMail = try lane.store.addFact(subject: "Budget", kind: .status, text: "approved", source: "mail", tainted: true, by: "digest", now: laneClock.addingTimeInterval(-3_600))
let posterMine = try lane.store.addFact(subject: "Poster", kind: .status, text: "printing tomorrow", source: "user", tainted: false, by: "user", now: laneClock.addingTimeInterval(-1_800))
let posterMail = try lane.store.addFact(subject: "Poster", kind: .status, text: "print shop closed", source: "mail", tainted: true, by: "digest", now: laneClock.addingTimeInterval(-60))
func nightNow() -> (text: String, asked: [String], disputes: [String]) { AssistantContext.nightCheck(store: lane.store, now: laneClock) }
expect(Set(nightNow().disputes) == [posterMine.id, posterMail.id], "the newest disagreement is the night's first")
laneClock = laneClock.addingTimeInterval(86_400)
runTimed(.night)
laneClock = laneClock.addingTimeInterval(60)
briefText = "좋은 아침. 오늘은 Budget 회의가 있어."
runTimed(.brief)
expect(!taggedAsked(budgetMine.id, nightNow().text) && !taggedAsked(posterMine.id, nightNow().text), "a brief without a question line asks nothing")
laneClock = laneClock.addingTimeInterval(86_400)
let quietSummaryNight = laneClock
nightSummary = "오늘은 정리만 했어."; nightAnswer = "질문: Poster 인쇄는 내일이야?"
runTimed(.night)
laneClock = laneClock.addingTimeInterval(60)
briefText = "좋은 아침.\n질문: Poster 인쇄는 내일이야?"
runTimed(.brief)
expect(lane.store.day(quietSummaryNight).components(separatedBy: "\n## ").last?.contains("Poster") == false && lane.store.day(quietSummaryNight).contains("Poster")
       && !taggedAsked(posterMine.id, nightNow().text), "the night's lane line goes above its summary and is no question from it")
laneClock = laneClock.addingTimeInterval(86_400)
nightSummary = "Question: Poster 인쇄 일정 확인"; nightAnswer = "QUIET"
runTimed(.night)
laneClock = laneClock.addingTimeInterval(60)
briefText = "좋은 아침.\n**질문:** Budget은 아직 승인 대기야?"
runTimed(.brief)
let afterNamed = nightNow()
expect(taggedAsked(budgetMine.id, afterNamed.text) && afterNamed.text.contains(budgetMail.id) && !taggedAsked(posterMine.id, afterNamed.text)
       && Set(afterNamed.disputes) == [posterMine.id, posterMail.id],
       "the brief asked about Budget, not the night's first line: only Budget waits, still listed to settle: \(afterNamed.text)")
// Even with only one open dispute left (Poster), an unrelated brief question must NOT mark it as asked.
laneClock = laneClock.addingTimeInterval(86_400)
nightSummary = "Question: Poster 인쇄 일정 확인"; nightAnswer = "QUIET"
runTimed(.night)
laneClock = laneClock.addingTimeInterval(60)
briefText = "좋은 아침.\n질문: 오늘 점심 뭐 먹을까?"
runTimed(.brief)
expect(!taggedAsked(posterMine.id, nightNow().text) && Set(nightNow().disputes) == [posterMine.id, posterMail.id],
       "an unrelated brief question marks nothing even when only one open dispute remains")
lane.enabled = false

// 활동: every turn leaves a record (why it woke, what it read, each tool's input and result, the final text, a quiet
// one's too) in runs/<day>/<id>.json (0600); the iPhone reads it through the host; the window can switch it off.
let runStore = AssistantStore(root: root.appendingPathComponent("runs"))
runStore.persona = AssistantPersona(name: "Haru", setupDone: true)
runStore.settings = quietDay
let recorder = AssistantCenter(store: runStore)
var runClock = Calendar.current.date(bySettingHour: 12, minute: 0, second: 0, of: Date())!   // noon: the steps below stay in one day at any hour
recorder.now = { runClock }
recorder.engines = { [Account(id: "run-claude", provider: .claude, name: "Run Claude")] }
recorder.left = { _ in 100 }
var runAnswer = "QUIET"
recorder.runTurn = { turn in
    recorder.recordTool("assistant_self_note", arguments: ["note": "Min moved to 10:00"],
                        result: ["content": [["type": "text", "text": "Saved."]], "isError": false], seconds: 0.2, for: turn.room)
    recorder.recordTool("assistant_propose_plan", arguments: ["goal": "x"], result: ["content": [["type": "text", "text": "Refused."]], "isError": true],
                        seconds: 0.1, for: turn.room)
    return .success(runAnswer)
}
let runWake = try runStore.scheduleWake(at: runClock.addingTimeInterval(700), reason: "Check the calendar again", now: runClock)
runClock = runWake.at.addingTimeInterval(1)
recorder.enabled = true
expect(recorder.liveRun?.reason == "Check the calendar again", "the running turn is shown live")
spin { recorder.working == nil }
let today = AssistantStore.day(runClock)
let quietRuns = recorder.runs(day: today)
expect(quietRuns.count == 1 && quietRuns[0].outcome == .quiet && quietRuns[0].answer == "QUIET" && quietRuns[0].message == nil,
       "a quiet wake is recorded with its answer, though nothing reached the lane: \(quietRuns)")
expect(quietRuns.first?.tools.count == 2 && quietRuns.first?.tools[0].input.contains("Min moved") == true && quietRuns.first?.tools[0].output == "Saved."
       && quietRuns.first?.tools[1].failed == true && quietRuns.first?.refused == 1,
       "each tool call keeps its input and result, a refused card marked")
expect(quietRuns.first?.left.first(where: { $0.count > 0 })?.count == 1 && quietRuns.first?.reads.contains(where: { $0.hasPrefix("Why you woke") }) == true
       && runStore.root.appendingPathComponent("runs/\(today)/\(quietRuns[0].id).prompt.txt").path.isEmpty == false,
       "what it left and what the prompt held are listed")
let runFile = runStore.root.appendingPathComponent("runs/\(today)/\(quietRuns[0].id).json")
let runMode = (try? FileManager.default.attributesOfItem(atPath: runFile.path)[.posixPermissions] as? Int) ?? 0
expect(runMode == 0o600 && recorder.runPrompt(quietRuns[0].id, day: today)?.contains("[Why you woke]") == true,
       "the record and its prompt are the user's alone (0600)")
expect((recorder.remoteActivity(day: nil)["runs"] as? [[String: Any]])?.count == 1
       && (recorder.remoteRunDetail(quietRuns[0].id, day: today)?["calls"] as? [[String: Any]])?.count == 2
       && recorder.remoteRunDetail("../../facts", day: today) == nil && recorder.remoteRunDetail(quietRuns[0].id, day: "../x") == nil,
       "the iPhone reads the day and one record by id, nothing outside runs/")
runAnswer = "**Min** moved to 10:00."
runClock = runClock.addingTimeInterval(60)
expect(recorder.send("When is Min?") == nil, "the user writes")
spin { recorder.working == nil }
let answered = recorder.runs(day: today).first
let reply = recorder.laneMessages.last
expect(answered?.outcome == .answered && answered?.message == reply?.id && reply.map { recorder.runFor(message: $0.id)?.id == answered?.id } == true
       && answered?.asked != nil, "an answer links to its record (어떻게 했는지)")
let laneRows = recorder.remote()["messages"] as? [[String: Any]] ?? []
expect(laneRows.last?["run"] as? String == answered?.id && (recorder.remote()["silent"] as? [[String: Any]])?.count == 1,
       "the iPhone gets the answer's record and the quiet work for the folded line")
// 잊기 takes the records of that message, and the prompt of a later turn that quoted it.
let asked = recorder.laneMessages.first { $0.kind == .user }!
recorder.forget(asked.id)
expect(recorder.runs(day: today).count == 1 && recorder.runFor(message: reply!.id) == nil
       && recorder.runPrompt(recorder.runs(day: today)[0].id, day: today)?.contains("When is Min?") != true,
       "forgetting a message takes its records and every prompt that quoted it")
// A failed answer to the user is linked to its note, not a background task.
recorder.runTurn = { _ in .failure(.failed("boom")) }
runClock = runClock.addingTimeInterval(60)
_ = recorder.send("Fail please")
spin { recorder.working == nil }
let failedRun = recorder.runs(day: today).first
expect(failedRun?.outcome == .failed && failedRun?.message == recorder.laneMessages.last?.id && failedRun?.lane == true,
       "a failed answer to the user links to its note")
// An erase while a turn runs: the turn's record does not come back.
let gate = DispatchSemaphore(value: 0)
recorder.runTurn = { _ in gate.wait(); return .success("late") }
runClock = runClock.addingTimeInterval(60)
_ = recorder.send("Slow one")
recorder.clearActivity()
gate.signal()
spin { recorder.working == nil }
expect(recorder.runs(day: today).isEmpty, "a record erased while its turn ran is not written again")
recorder.runTurn = { _ in .success("ok") }
var noLog = runStore.settings; noLog.activityLog = false; recorder.settings = noLog
runClock = runClock.addingTimeInterval(60)
_ = recorder.send("Again")
spin { recorder.working == nil }
expect(recorder.runs(day: today).isEmpty, "with the activity log off no record is written")
let oldDay = runStore.root.appendingPathComponent("runs/2020-01-01")
try FileManager.default.createDirectory(at: oldDay, withIntermediateDirectories: true)
recorder.loadRecentRuns()
spin { !FileManager.default.fileExists(atPath: oldDay.path) }
expect(!FileManager.default.fileExists(atPath: oldDay.path), "records older than \(AssistantRun.keepDays) days go")
recorder.clearActivity()
expect(recorder.runs(day: today).isEmpty && recorder.recentRuns.isEmpty, "the window erases the records")
recorder.enabled = false
func digestRun(_ facts: [String], at: Double) -> AssistantRun {
    let json: [String: Any] = ["id": UUID().uuidString, "kind": "digest", "started": at, "trigger": "digest", "reason": "", "tainted": true,
                               "reads": [], "tools": [], "outcome": "digest", "facts": facts]
    return try! JSONDecoder().decode(AssistantRun.self, from: JSONSerialization.data(withJSONObject: json))
}
expect(AssistantCenter.flips([digestRun(["Today: day off"], at: 1), digestRun(["today : not a day off"], at: 2), digestRun(["Today: day off"], at: 3),
                              digestRun(["Lunch: 12:00"], at: 4)]) == 2, "the same subject saved differently is counted (판단 바뀜)")
print("PASS: AIAssistant contract")
