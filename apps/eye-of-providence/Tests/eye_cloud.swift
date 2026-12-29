import AppKit
import Darwin

// Ported from AI Illuminati's tools/tests/eye.swift: testEyeCloudCLI with testEyeDoneCheck, testEyeStreaming and
// testEyeLines. There the cloud step ran a fake `claude` CLI (tools/tests/fake_claude.py) through Answerer; in the Eye
// app a cloud step is one `infer.run` to AI Illuminati's ModelHub (EyeController.decideCloud, verifyCloud), so the same
// replies come from the scripted hub (EyeTestHub, eye_hub.swift) and the prompt → reply → action, done check, streaming
// and line scenarios run through the real controller. What the CLI's own run did (its config folder, flags, session
// files, process) is AI Illuminati's now; the Eye's side of it is asserted instead: the picked account by reference, no
// session kept, one picture handed over as a 0600 file and removed after the call, a cancel that ends the request.

/// One cloud step as EyeRun.loop makes it: EyeController.decideCloud's events read to their end. `lines` given: each
/// group of lines as the model writes them (EyeCloudEvent.lines).
@MainActor func eyeCloudDecide(_ eye: EyeController, png: Data, screen: CGSize, goal: String, note: String,
                               lines give: (([EyeAnswer]) -> Void)? = nil) -> Result<[EyeAnswer], EyeFailure> {
    let events = eye.decideCloud(png: png, screen: screen, goal: goal, note: note)
    var end: Result<[EyeAnswer], EyeFailure>?, finished = false
    Task { @MainActor in
        for await event in events {
            switch event {
            case .lines(let lines): give?(lines)
            case .end(let result): end = result
            }
        }
        finished = true
    }
    eyeSpin(EyePrompt.timeout + 15) { finished }
    return end ?? .failure(EyeFailure("no end (cancelled)"))
}

/// The done check as the loop asks it (EyeRunHost.verifyCloud): nil when there is none.
@MainActor func eyeCloudCheck(_ eye: EyeController, png: Data, screen: CGSize, goal: String, done: String) -> Result<EyeReached, EyeFailure>? {
    var out: Result<EyeReached, EyeFailure>?, finished = false
    Task { @MainActor in
        out = await eye.verifyCloud(png: png, screen: screen, goal: goal, done: done)
        finished = true
    }
    eyeSpin(EyePrompt.checkTimeout + 15) { finished }
    return out
}

@MainActor func testEyeCloudCLI() {
    let hub = EyeTestHub()
    let restore = eyeKeepChoice()
    defer { restore(); hub.stop() }
    let home = ProcessInfo.processInfo.environment["EYE_TEST_HOME"] ?? ""
    expect(!home.isEmpty && EyeStore.home == home && !EyeStore.usesRealHome && hub.dir.hasPrefix(home + "/"), "the test runs in its own home")
    let accountID = "eye-cli-\(UUID().uuidString)"
    hub.accounts = [EyeTestHub.account(accountID, "claude", "개인")]
    hub.models = [EyeTestHub.cloud(accountID, "haiku", title: "Haiku 4.5", tier: "small")]
    hub.refresh()
    eyeConsent([accountID: "any"])
    let eye = hub.makeEye()
    defer { eye.setChoice(.localOnly); eye.turnOff() }
    eye.setChoice(.fixed(.cloud(accountID: accountID, model: "haiku", effort: "low")))
    expect(eyeSelectCloud(eye) != nil && eye.usingCloud && eye.cloud?.account.id == accountID, "controller selects the fake Claude account")
    let display = CGRect(x: 0, y: 0, width: 1512, height: 982)
    let marks = EyeMarkSnapshot(appBundle: "com.apple.Safari", appPID: 1, display: display,
                                marks: [EyeMark(number: 7, role: "AXTextField", label: "To", box: CGRect(x: 100, y: 100, width: 200, height: 24))])
    let apps = [EyeAppInfo(bundleID: "com.apple.calculator", name: "Calculator", names: ["Calculator", "계산기"])]
    let png = eyeNoisePNG()
    expect(png.count > 256 * 1024 && EyePrompt.shrunk(png) == png, "the test screen goes as it is, over 256 KB (a file, not inline)")
    // One cloud step as EyeController.decideCloud makes it (its prompt, its picture, its reader).
    func steps(_ goal: String, note: String) -> Result<[EyeAnswer], EyeFailure> {
        eyeCloudDecide(eye, png: png, screen: display.size, goal: goal, note: note)
    }
    func step(_ goal: String, note: String) -> Result<EyeAnswer, EyeFailure> {
        steps(goal, note: note).map { $0[0] }
    }
    // Every call: the picked account and model by reference (ModelHub runs it; the Eye never runs a CLI or names a
    // folder), no session kept, one PNG as a 0600 file in the Eye's 0700 temp folder, removed when the call ends.
    func checkCall(_ call: EyeTestHub.Call?, _ name: String) {
        guard let call else { return expect(false, "\(name): the fake CLI was called") }
        expect(call.accountID == accountID && call.purpose == "screen" && call.callerID?.hasPrefix("eye-slot-") == true,
               "\(name): the account's own folder in the test home, never ~/.claude")
        expect(call.ephemeral == true, "\(name): no session is kept")
        expect(call.model == "haiku" && call.effort == "low" && call.pictures.count == 1, "\(name): the picked small model, the picture on the input")
        let picture = call.pictures.first
        expect(call.pictures.count == 1 && picture?.path != nil && picture?.mode == 0o600 && picture?.folderMode == 0o700 && picture?.bytes == png.count,
               "\(name): one picture, a 0600 file in a 0700 folder: \(call.pictures)")
        let path = picture?.path ?? "/"
        expect(!FileManager.default.fileExists(atPath: path) && (path as NSString).deletingLastPathComponent == EyeStore.tempImageDir,
               "\(name): the picture and its folder are gone after the call")
    }

    testEyeReplay(display: display, marks: marks, scenario: { hub.scenario($0) }, decide: { steps($0, note: $1) })
    // 1. click_type in a fence: one call, the mark clicked, then typed (the 1/9 bug ended here).
    hub.scenario(["Sure.\n```json\n{\"action\": \"click_type\", \"mark\": 7, \"text\": \"San Francisco\"}\n```"])
    let typed = step("To에 San Francisco 입력해", note: EyeMarks.promptLines(marks) + "\n")
    let typedCall = hub.calls()
    checkCall(typedCall.first, "click_type")
    expect(typedCall.count == 1 && typedCall[0].prompt.contains("Goal: To에 San Francisco 입력해") && typedCall[0].prompt.contains("\"To\""),
           "click_type: one call with the goal and the numbered controls")
    if case .success(let a) = typed {
        var tally = EyeGoalState()
        expect(a.action == "click_type" && a.mark == 7 && a.text == "San Francisco" && a.valid, "click_type: the reply read")
        expect(EyeAnswerMap.action(a, screen: display, marks: marks) == .mark(7, label: "To", right: false, double: false)
               && tally.next(a, screen: display, marks: marks, asking: false, pointing: false, cloud: true, limit: 15)
                  == .act(.mark(7, label: "To", right: false, double: false), then: .type("San Francisco")),
               "click_type: the mark clicked, then the text typed")
    } else { expect(false, "click_type: an answer came") }

    // 2. open_app: the named app's bundle.
    hub.scenario(["{\"action\": \"open_app\", \"app\": \"Calculator\"}"])
    let opened = step("계산기 열어", note: "")
    checkCall(hub.calls().first, "open_app")
    if case .success(let a) = opened {
        expect(EyeAnswerMap.action(a, screen: display, marks: nil, apps: { EyeApps.match($0, in: apps) }) == .openApp("com.apple.calculator"),
               "open_app: Calculator's bundle")
    } else { expect(false, "open_app: an answer came") }

    // 3. No JSON: a wait marked invalid, never an action.
    hub.scenario(["I would click the To field first."])
    let prose = step("To 눌러", note: "")
    checkCall(hub.calls().first, "no JSON")
    if case .success(let a) = prose {
        var tally = EyeGoalState()
        expect(a.action == "wait" && !a.valid && EyeAnswerMap.action(a, screen: display, marks: marks) == nil
               && tally.next(a, screen: display, marks: marks, asking: false, pointing: false, cloud: true, limit: 15) == .wait(invalid: true),
               "no JSON: an invalid wait")
    } else { expect(false, "no JSON: still an answer (a wait)") }

    // 3b. "Needs usage credits" (Fable on a subscription) with no answer in it is a failure, so the App greys the model
    // out; an answer that only mentions usage credits is still an answer (EyePrompt.fits handed to the call).
    hub.scenario(["Fable 5.1 requires usage credits. Switch to another model", "{\"action\": \"say\", \"text\": \"No usage credits shown\"}"])
    let credits = step("Fable", note: ""), mentioned = step("Fable", note: "")
    if case .failure(let why) = credits { expect(why.message.contains("usage credits"), "credits: the call failed with why") }
    else { expect(false, "credits: a reply without an answer that needs credits fails") }
    expect((try? mentioned.get())?.action == "say", "credits: an answer that mentions usage credits still runs")
    expect(!EyePrompt.fits("Fable 5.1 requires usage credits.") && EyePrompt.fits("{\"action\": \"wait\"}"), "fits: only a reply with an answer")

    // 4. No reply in time: the server stops the model at the call's time out (EyePrompt.timeout) and says `timeout`;
    // the step says the cloud was late; the picture is gone too.
    hub.scenario([nil])
    let began = Date()
    let late = step("To 눌러", note: "")
    expect(Date().timeIntervalSince(began) < 15 && hub.calls().first?.timeoutSec == EyePrompt.timeout,
           "time out: stopped near its wait, not the fake's 120 s")
    checkCall(hub.calls().first, "time out")
    if case .failure(let f) = late {
        expect(f.message == L("클라우드 답이 늦어요.", "The cloud model did not answer in time."), "time out: the cloud was late (\(f.message))")
    } else { expect(false, "time out: a failure") }

    // The loop's decisions with a fake brain: click_type then done. The second answer reads the steps done so far
    // (the typing first, as the loop records a bundle) and the result; the cloud's 2 waits end a goal on the third.
    let brain = FakeEyeBrain([.success(FakeEyeBrain.answer("click_type", mark: 7, text: "San Francisco")), .success(FakeEyeBrain.answer("done", text: "입력했어"))])
    let (end, ran) = eyeGoal("To에 San Francisco 입력해", marks: marks, cloud: true) { note in
        brain.decide(goal: "To에 San Francisco 입력해", note: note, maxTokens: 64, fromCheckpoint: nil, restoreAfter: false)
    }
    expect(end == .done("입력했어") && ran == [.mark(7, label: "To", right: false, double: false), .type("San Francisco")],
           "fake brain: click_type clicks and types, then done")
    expect(brain.asked.count == 2 && brain.asked[0].note.contains("#7") && !brain.asked[0].note.contains("Done")
           && brain.asked[1].note.contains("Done so far: type; click #7") && brain.asked[1].note.hasSuffix("Done: Done"),
           "fake brain: the second answer reads what was done: \(brain.asked.map(\.note))")
    let idle = FakeEyeBrain([])
    let (idleEnd, _) = eyeGoal("g", marks: nil, cloud: true) { idle.decide(goal: "g", note: $0, maxTokens: 64, fromCheckpoint: nil, restoreAfter: false) }
    expect(idleEnd == .failed(L("할 일을 찾지 못했어.", "Found nothing to do.")) && idle.asked.count == 3, "fake brain: a cloud goal ends on its third wait")
    // 3/9: the same input again is not done; the model hears it was done, and a second time ends the goal.
    let twice = FakeEyeBrain(Array(repeating: .success(FakeEyeBrain.answer("key", text: "cmd+l")), count: 3))
    let (twiceEnd, twiceRan) = eyeGoal("g", marks: nil, cloud: true) { twice.decide(goal: "g", note: $0, maxTokens: 64, fromCheckpoint: nil, restoreAfter: false) }
    expect(twiceEnd == .failed(L("같은 동작을 되풀이하려 해서 멈췄어.", "Stopped before repeating the same input.")) && twiceRan == [.key("cmd+l")]
           && twice.asked.count == 3 && twice.asked[2].note.hasSuffix("You already did key cmd+l; it is done. Choose the next step."),
           "fake brain: the same input again is told once, then stops: \(twice.asked.map(\.note))")
    let refused = FakeEyeBrain([.success(FakeEyeBrain.answer("click_type", mark: 7, text: "x"))])
    let notAllowed = L("허락을 받지 못했어요.", "Not allowed.")
    let (refusedEnd, refusedRan) = eyeGoal("g", marks: marks, cloud: true, answer: { refused.decide(goal: "g", note: $0, maxTokens: 64, fromCheckpoint: nil, restoreAfter: false) },
                                           perform: { _ in (false, notAllowed) })
    expect(refusedEnd == .failed(notAllowed) && refusedRan.count == 1 && refused.asked.count == 1,
           "fake brain: a first half the user refused ends the goal before typing")
    let capped = FakeEyeBrain([.success(FakeEyeBrain.answer("click_type", mark: 7, text: "x"))])
    let (_, cappedRan) = eyeGoal("g", marks: marks, cloud: true, limit: 1) { capped.decide(goal: "g", note: $0, maxTokens: 64, fromCheckpoint: nil, restoreAfter: false) }
    expect(cappedRan == [.mark(7, label: "To", right: false, double: false)], "fake brain: a bundle's second half counts under the same cap")

    // The same loop on cloud steps through the fake hub: the second prompt carries what the first step did.
    hub.scenario(["{\"action\": \"click_type\", \"mark\": 7, \"text\": \"San Francisco\"}", "{\"action\": \"done\", \"text\": \"ok\"}"])
    let (cliEnd, cliRan) = eyeGoal("To에 San Francisco 입력해", marks: marks, cloud: true) { step("To에 San Francisco 입력해", note: $0) }
    let cliCalls = hub.calls()
    cliCalls.enumerated().forEach { checkCall($0.element, "loop call \($0.offset + 1)") }
    expect(cliEnd == .done("ok") && cliRan.count == 2 && cliCalls.count == 2 && cliCalls[1].prompt.contains("Done so far: type; click #7"),
           "fake CLI loop: two calls, the second told what was done")
    testEyeLines(marks: marks)

    // 6/9 through the fake hub: one reply of four lines is four actions from one call (decide hands parseAll on).
    let form = EyeMarkSnapshot(appBundle: "com.apple.Safari", appPID: 1, display: display,
                               marks: [EyeMark(number: 7, role: "AXTextField", label: "From", box: CGRect(x: 100, y: 100, width: 200, height: 24)),
                                       EyeMark(number: 8, role: "AXTextField", label: "To", box: CGRect(x: 100, y: 140, width: 200, height: 24))])
    hub.scenario([["{\"action\": \"click\", \"mark\": 7}", "{\"action\": \"type\", \"text\": \"SFO\"}",
                   "{\"action\": \"click\", \"mark\": 8}", "{\"action\": \"type\", \"text\": \"ICN\"}"].joined(separator: "\n"),
                  "{\"action\": \"done\", \"text\": \"ok\"}"])
    var callsAtAction: [Int] = []
    let (fourEnd, fourRan) = eyeGoalLines("SFO에서 ICN", marks: form, cloud: true, answers: { steps("SFO에서 ICN", note: $0) },
                                          perform: { _ in callsAtAction.append(hub.calls().count); return (true, "Done") })
    let fourCalls = hub.calls()
    fourCalls.enumerated().forEach { checkCall($0.element, "four lines call \($0.offset + 1)") }
    expect(fourEnd == .done("ok") && fourRan.count == 4 && callsAtAction == [1, 1, 1, 1] && fourCalls.count == 2
           && fourCalls[1].prompt.contains("Done so far: click #7; ") && fourCalls[1].prompt.contains("; click #8; "),
           "fake CLI: four lines run from one call, the done on the second: \(fourRan) \(callsAtAction) \(fourCalls.map(\.prompt.count))")
    testEyeStreaming(hub, eye: eye, png: png, form: form, check: checkCall)
    testEyeDoneCheck(hub, eye: eye, png: png, marks: marks, check: checkCall)
    print("PASS: Eye cloud lane through ModelHub infer.run (replay, click_type/open_app/prose/credits/time out, loop, lines, streaming, cancel, done check)")
}

/// 9/9: a cloud `done` after an action is looked at once more on the settled screen (EyeController.verifyCloud, one
/// infer.run without streaming): not reached goes back to the model with "Not done yet: <why>", reached or a failed
/// check ends the goal as done, two checks a goal at most. No check in question mode, before any action, or on the local model.
@MainActor private func testEyeDoneCheck(_ hub: EyeTestHub, eye: EyeController, png: Data, marks: EyeMarkSnapshot,
                                         check checkCall: (EyeTestHub.Call?, String) -> Void) {
    let display = marks.display, goal = "To에 San Francisco 입력해"
    func steps(_ note: String) -> Result<[EyeAnswer], EyeFailure> {
        eyeCloudDecide(eye, png: png, screen: display.size, goal: goal, note: note)
    }
    // As EyeRunHost.verifyCloud: the same account and model, its own short prompt.
    func verify(_ done: String) -> Result<EyeReached, EyeFailure>? {
        eyeCloudCheck(eye, png: png, screen: display.size, goal: goal, done: done)
    }
    let clickType = "{\"action\": \"click_type\", \"mark\": 7, \"text\": \"San Francisco\"}"
    let typedTo: [EyeHands.Action] = [.mark(7, label: "To", right: false, double: false), .type("San Francisco")]

    // done → reached false → the model goes on → done → reached true.
    hub.scenario([clickType, "{\"action\": \"done\", \"text\": \"입력했어\"}",
                  "{\"reached\": false, \"why\": \"The To field still shows SF; the list is open\"}",
                  "{\"action\": \"key\", \"keys\": \"return\"}", "{\"action\": \"done\", \"text\": \"ok\"}",
                  "```json\n{\"reached\": true, \"why\": \"To shows San Francisco\"}\n```"])
    let (end, ran) = eyeGoalLines(goal, marks: marks, cloud: true, answers: steps, check: { verify($0) })
    let calls = hub.calls()
    calls.enumerated().forEach { checkCall($0.element, "done check call \($0.offset + 1)") }
    expect(end == .done("ok") && ran == typedTo + [.key("return")] && calls.count == 6,
           "done check: not reached goes on, the second done is reached: \(end) \(ran) \(calls.count)")
    if calls.count == 6 {
        let checks = [calls[2].prompt, calls[5].prompt]
        expect(checks.allSatisfy { $0.contains("You check another model's work") && $0.hasSuffix("Goal: " + goal) && !$0.contains("\"action\"") }
               && checks[0].contains("It said the goal is done: 입력했어") && checks[1].contains("done: ok"),
               "done check: its own prompt with the goal and what the model said: \(checks)")
        expect(calls[2].stream == false && calls[5].stream == false && calls[2].timeoutSec == EyePrompt.checkTimeout && calls[0].stream == true,
               "done check: one whole reply (no streaming) within EyePrompt.checkTimeout")
        expect(calls[3].prompt.contains("Not done yet: The To field still shows SF; the list is open")
               && calls[3].prompt.contains("Done so far: type; click #7"),
               "done check: the next step reads why it is not done: \(calls[3].prompt.suffix(300))")
    }

    // A timeout or an unreadable reply is never a successful check.
    hub.scenario([clickType, "{\"action\": \"done\", \"text\": \"입력했어\"}", nil])
    let began = Date()
    let (lateEnd, _) = eyeGoalLines(goal, marks: marks, cloud: true, answers: steps, check: { verify($0) })
    let lateCalls = hub.calls()
    expect(lateEnd == .unverified("") && lateCalls.count == 3 && Date().timeIntervalSince(began) < 20,
           "done check: a timed-out check is unverified: \(lateEnd) \(lateCalls.count)")
    checkCall(lateCalls.last, "timed-out check")
    hub.scenario([clickType, "{\"action\": \"done\", \"text\": \"입력했어\"}", "It looks finished to me."])
    let (proseEnd, _) = eyeGoalLines(goal, marks: marks, cloud: true, answers: steps, check: { verify($0) })
    expect(proseEnd == .unverified("") && hub.calls().count == 3, "done check: a reply with no verdict is unverified: \(proseEnd)")

    // Question mode: the answer is said (or done) without a check call.
    hub.scenario(["{\"action\": \"say\", \"text\": \"To is empty\"}"])
    let (sayEnd, _) = eyeGoalLines("To에 뭐 있어?", marks: marks, cloud: true, asking: true, answers: steps, check: { verify($0) })
    expect(sayEnd == .answered("To is empty") && hub.calls().count == 1, "question mode: say, no check call")
    hub.scenario(["{\"action\": \"done\"}"])
    let (askDone, _) = eyeGoalLines("To에 뭐 있어?", marks: marks, cloud: true, asking: true, answers: steps, check: { verify($0) })
    expect(askDone == .done("") && hub.calls().count == 1, "question mode: done, no check call: \(hub.calls().count)")

    // The conditions, on EyeGoalState alone: an action ran, no question or guidance, cloud, two a goal, a call left.
    var tally = EyeGoalState()
    expect(!tally.check(cloud: true, asking: false, pointing: false, limit: 15), "no check before any action ran")
    tally.did(.key("return"), summary: "key return", message: "Done", ran: true, checked: "")
    expect(!tally.check(cloud: true, asking: true, pointing: false, limit: 15) && !tally.check(cloud: true, asking: false, pointing: true, limit: 15)
           && !tally.check(cloud: false, asking: false, pointing: false, limit: 15) && tally.checks == 0 && tally.calls == 0,
           "no check in question or guidance mode, nor on the local model")
    expect(tally.check(cloud: true, asking: false, pointing: false, limit: 15) && tally.check(cloud: true, asking: false, pointing: false, limit: 15)
           && !tally.check(cloud: true, asking: false, pointing: false, limit: 15) && tally.checks == 2 && tally.calls == 2,
           "two checks a goal, each a call under the cap")
    expect(!tally.checked(nil) && !tally.checked(.failure(EyeFailure("late"))) && !tally.checked(.success(EyeReached(reached: true, why: "ok")))
           && tally.checked(.success(EyeReached(reached: false, why: ""))) && tally.note.hasPrefix("Not done yet: "),
           "only a check that says not reached goes on")
    var full = EyeGoalState()
    full.did(.key("return"), summary: "key return", message: "Done", ran: true, checked: "")
    while full.call(cloud: true, limit: 15) == nil {}
    expect(!full.check(cloud: true, asking: false, pointing: false, limit: 15), "no check when the goal's calls are used up")

    // Two not-reached checks, then the third done lacks evidence; the local model never checks.
    let brain = FakeEyeBrain([.success(FakeEyeBrain.answer("key", text: "cmd+l")), .success(FakeEyeBrain.answer("done", text: "1")),
                              .success(FakeEyeBrain.answer("key", text: "return")), .success(FakeEyeBrain.answer("done", text: "2")),
                              .success(FakeEyeBrain.answer("done", text: "3"))])
    var asked: [String] = []
    let (thirdEnd, _) = eyeGoal("g", marks: nil, cloud: true, answer: { brain.decide(goal: "g", note: $0, maxTokens: 64, fromCheckpoint: nil, restoreAfter: false) },
                                check: { asked.append($0); return .success(EyeReached(reached: false, why: "not yet")) })
    expect(thirdEnd == .unverified("") && asked == ["1", "2"] && brain.asked.count == 5 && brain.asked[2].note.hasSuffix("Not done yet: not yet"),
           "two checks a goal, then unverified: \(thirdEnd) \(asked)")
    let local = FakeEyeBrain([.success(FakeEyeBrain.answer("key", text: "cmd+l")), .success(FakeEyeBrain.answer("done", text: "ok"))])
    var localChecks = 0
    let (localEnd, _) = eyeGoal("g", marks: nil, cloud: false, answer: { local.decide(goal: "g", note: $0, maxTokens: 64, fromCheckpoint: nil, restoreAfter: false) },
                                check: { _ in localChecks += 1; return nil })
    expect(localEnd == .done("ok") && localChecks == 0, "the local model's done is not checked")

    // The verdict reader: a line or a fence, a real true or false only.
    expect(EyePrompt.reached("Sure.\n{\"reached\": false, \"why\": \"x\"}") == EyeReached(reached: false, why: "x")
           && EyePrompt.reached("```json\n{\"reached\": true}\n```") == EyeReached(reached: true, why: "")
           && EyePrompt.reached("{\"reached\": \"true\"}") == nil && EyePrompt.reached("{\"reached\": 1}") == nil
           && EyePrompt.reached("{\"action\": \"done\"}") == nil && EyePrompt.reached("yes") == nil,
           "the check's reply: reached as a JSON true or false")
}

/// 7/9: the model's lines as it writes them. The fake hub sends three lines 1.5 s apart as infer.run chunks (Claude's
/// stream-json deltas on the server's side): the first line reaches the caller (EyeController.decideCloud) and is acted
/// on (EyeCloudCall into EyeGoalState's queue, as the loop) before the answer ends, the later ones join the queue as
/// they come; a call stopped while it writes (cancelCloud) leaves no request running.
@MainActor private func testEyeStreaming(_ hub: EyeTestHub, eye: EyeController, png: Data, form: EyeMarkSnapshot,
                                         check: (EyeTestHub.Call?, String) -> Void) {
    let display = form.display
    let pieces: [(text: String, pause: Double)] = [("{\"action\": \"click\", \"mark\": 7}\n", 0),
                                                   ("{\"action\": \"type\", \"text\": \"SFO\"}\n", 1.5),
                                                   ("{\"action\": \"click\", \"mark\": 8}", 1.5)]
    func spin(_ seconds: TimeInterval, until done: () -> Bool) { eyeSpin(seconds, until: done) }

    // decideCloud alone: each line once, as it comes; the result all three, the streamed ones first.
    hub.steps([.init(pieces: pieces, end: .finish)])
    var given: [(at: Date, actions: [String])] = []
    let began = Date()
    let whole = eyeCloudDecide(eye, png: png, screen: display.size, goal: "SFO", note: "") { lines in
        given.append((Date(), lines.map(\.action)))
    }
    let ended = Date()
    let call = hub.calls().first
    check(call, "stream")
    expect(call?.stream == true, "stream: partial messages asked, no Chrome: \(String(describing: call?.stream))")
    expect(given.map(\.actions) == [["click"], ["type"]] && (given.first.map { ended.timeIntervalSince($0.at) > 2.5 } ?? false)
           && (given.first.map { $0.at.timeIntervalSince(began) } ?? 99) < ended.timeIntervalSince(began) - 2.5,
           "stream: the first line came 3 s before the answer ended, each finished line once: \(given.map { ($0.actions, $0.at.timeIntervalSince(began)) }) end \(ended.timeIntervalSince(began))")
    if case .success(let all) = whole {
        expect(all.map(\.action) == ["click", "type", "click"] && all[0].mark == 7 && all[2].mark == 8 && all[0].decodeMS < all[2].decodeMS,
               "stream: the result is every line, the first with its own earlier time: \(all.map { ($0.action, $0.decodeMS) })")
    } else { expect(false, "stream: an answer came") }
    // A reply that comes whole (no chunks: ChatGPT's way, or a server that does not stream) reads the same, all at the end.
    hub.steps([.init(pieces: pieces, end: .whole)])
    var plainLines = 0
    let plain = eyeCloudDecide(eye, png: png, screen: display.size, goal: "SFO", note: "") { _ in plainLines += 1 }
    expect(plainLines == 0 && (try? plain.get().count) == 3, "decide: the whole reply, no partial messages")

    // The loop's way (EyeCloudCall.next for the first line, then nextLine before each later one, as EyeRun.loop): the
    // first action runs while the model still writes.
    let from = EyeHands.Action.mark(7, label: "From", right: false, double: false), to = EyeHands.Action.mark(8, label: "To", right: false, double: false)
    // One goal on one call: each action recorded with whether the call still ran; `acting` is the action itself (it
    // may take long), `fits` what the screen did after it. Ends with the last nextLine's result.
    func run(_ call: EyeCloudCall, acting: @escaping (EyeHands.Action) async -> Void = { _ in },
             fits: @escaping () -> Bool = { true }) -> (acted: [(at: Date, action: EyeHands.Action, running: Bool)], end: String) {
        var acted: [(at: Date, action: EyeHands.Action, running: Bool)] = [], end: String?
        Task { @MainActor in
            var tally = EyeGoalState()
            guard case .lines(let first) = await call.next(), var a = tally.plan(first) else { end = "no line"; return }
            while true {
                if case .act(let action, _) = tally.next(a, screen: display, marks: form, asking: false, pointing: false, cloud: true, limit: 15) {
                    acted.append((Date(), action, call.running))
                    await acting(action)
                    tally.did(action, summary: EyeGoalState.name(action), message: "Done", ran: true, checked: "")
                }
                switch await call.nextLine(&tally, fits: fits, cancel: { eye.cancelCloud() }) {
                case .line(let next): a = next; continue
                case .none: end = "none"
                case .dropped: end = "dropped: " + tally.note
                }
                break
            }
        }
        spin(20) { end != nil }
        return (acted, end ?? "still running")
    }
    hub.steps([.init(pieces: pieces, end: .finish)])
    let goal = run(EyeCloudCall(eye.decideCloud(png: png, screen: display.size, goal: "SFO", note: "")))
    expect(goal.acted.map(\.action) == [from, .type("SFO"), to] && goal.acted.first?.running == true && goal.acted[1].running
           && !goal.acted[2].running && goal.end == "none",
           "loop: the first two actions while the CLI still writes, the third from its end: \(goal.acted.map { ($0.action, $0.running) }) \(goal.end)")
    if let first = goal.acted.first?.at, let last = goal.acted.last?.at {
        expect(last.timeIntervalSince(first) > 2.5, "loop: the first action did not wait for the whole answer (\(last.timeIntervalSince(first)) s)")
    }

    // The call ends while the first action still runs: the lines it wrote last still run (not a new paid call).
    hub.steps([.init(pieces: [pieces[0], (pieces[1].text, 0.3)], end: .finish)])
    let quickCall = EyeCloudCall(eye.decideCloud(png: png, screen: display.size, goal: "SFO", note: ""))
    let slow = run(quickCall, acting: { _ in while quickCall.running { try? await Task.sleep(nanoseconds: 50_000_000) } })
    expect(slow.acted.map(\.action) == [from, .type("SFO")] && slow.acted.first?.running == true && slow.end == "none",
           "loop: a line that came while the first action ran is still done after the call ended: \(slow.acted.map { ($0.action, $0.running) }) \(slow.end)")

    // The screen changes while the next line is still being written: the rest is dropped, the call stopped at once
    // (cancelCloud: the client's cancel reaches the server), its request and picture gone, without waiting for its time out.
    hub.steps([.init(pieces: Array(pieces.prefix(1)), end: .hang, hang: 30)])
    let hung = EyeCloudCall(eye.decideCloud(png: png, screen: display.size, goal: "SFO", note: ""))
    var changedAt = Date.distantFuture
    let dropped = run(hung, acting: { _ in changedAt = Date().addingTimeInterval(0.5) }, fits: { Date() < changedAt })
    spin(5) { !hung.running && hub.calls().first?.ended == true }
    let hungCall = hub.calls().first
    expect(dropped.acted.map(\.action) == [from] && dropped.end == "dropped: Did: click #7; screen changed, rest dropped."
           && Date().timeIntervalSince(changedAt) < 5 && hungCall?.cancelled == true && !hung.running,
           "cancel: a changed screen while the next line is written drops it and stops the call: \(dropped.end)")
    expect(hungCall.map { $0.ended && $0.cancelled } == true && hub.cancelled == 1, "cancel: no fake CLI process is left (the server ended the request)")
    let path = hungCall?.pictures.first?.path ?? "/"
    spin(5) { !FileManager.default.fileExists(atPath: path) }
    expect(!FileManager.default.fileExists(atPath: path), "cancel: the picture's folder is gone")

    // 27/40: EyeController.decideCloud (streaming + cancelCloud on screen change) and verifyCloud directly. (Codex's
    // plainPrefix in cloudRun is the server's run conditions now.)
    hub.steps([.init(pieces: Array(pieces.prefix(1)), end: .hang, hang: 30)])
    let controllerCall = EyeCloudCall(eye.decideCloud(png: png, screen: display.size, goal: "SFO", note: ""))
    var controllerEnd: String?, controllerActed: [(action: EyeHands.Action, running: Bool)] = []
    Task { @MainActor in
        var tally = EyeGoalState()
        guard case .lines(let first) = await controllerCall.next(), let a = tally.plan(first) else { controllerEnd = "no line"; return }
        if case .act(let action, _) = tally.next(a, screen: display, marks: form, asking: false, pointing: false, cloud: true, limit: 15) {
            controllerActed.append((action, controllerCall.running))
            tally.did(action, summary: EyeGoalState.name(action), message: "Done", ran: true, checked: "")
        }
        if case .dropped = await controllerCall.nextLine(&tally, fits: { false }, cancel: { eye.cancelCloud() }) {
            controllerEnd = "dropped: " + tally.note
        } else { controllerEnd = "unexpected" }
    }
    spin(10) { controllerEnd != nil && !controllerCall.running }
    check(hub.calls().first, "EyeController.decideCloud")
    expect(controllerActed.count == 1 && controllerActed[0].action == from && controllerActed[0].running
           && controllerEnd == "dropped: Did: click #7; screen changed, rest dropped." && !controllerCall.running && hub.calls().first?.cancelled == true,
           "EyeController.decideCloud streams first line immediately and cancelCloud drops on screen change: \(controllerActed) \(controllerEnd ?? "nil")")
    // verifyCloud runs through infer.run and parses EyeReached.
    hub.scenario(["{\"reached\": true, \"why\": \"SFO entered\"}"])
    let verified = eyeCloudCheck(eye, png: png, screen: display.size, goal: "SFO", done: "입력했어")
    check(hub.calls().first, "EyeController.verifyCloud")
    expect((try? verified?.get()) == EyeReached(reached: true, why: "SFO entered"),
           "EyeController.verifyCloud parses EyeReached via ModelHub.ask: \(String(describing: verified))")
}

/// 6/9: a cloud call's lines run one by one; the rest is dropped when the screen changed beyond what the line before
/// expected or its check failed; the goal's caps count calls (8) and actions (20). A fake EyeBrain answers several lines
/// per call; what the screen does after an action is injected (`screen`).
@MainActor private func testEyeLines(marks old: EyeMarkSnapshot) {
    let display = old.display
    let form = EyeMarkSnapshot(appBundle: "com.apple.Safari", appPID: 1, display: display,
                               marks: [EyeMark(number: 7, role: "AXTextField", label: "From", box: CGRect(x: 100, y: 100, width: 200, height: 24)),
                                       EyeMark(number: 8, role: "AXTextField", label: "To", box: CGRect(x: 100, y: 140, width: 200, height: 24))])
    typealias A = FakeEyeBrain
    let four = [A.answer("click", mark: 7), A.answer("type", text: "SFO"), A.answer("click", mark: 8), A.answer("type", text: "ICN")]
    let from = EyeHands.Action.mark(7, label: "From", right: false, double: false), to = EyeHands.Action.mark(8, label: "To", right: false, double: false)

    // Four lines: four actions, all from the first call; the second call reads all four done and answers done.
    let brain = A(lines: [four, [A.answer("done", text: "입력했어")]])
    var askedAtAction: [Int] = []
    let (end, ran) = eyeGoalLines("SFO에서 ICN", marks: form, cloud: true, answers: { brain.call(goal: "g", note: $0) },
                                  perform: { _ in askedAtAction.append(brain.asked.count); return (true, "Done") })
    expect(end == .done("입력했어") && ran == [from, .type("SFO"), to, .type("ICN")] && askedAtAction == [1, 1, 1, 1] && brain.asked.count == 2,
           "four lines: four actions from one call: \(ran) \(askedAtAction)")
    expect(brain.asked[1].note.contains("Done so far: click #7; {\"action\": \"type\"}; click #8; {\"action\": \"type\"}") && brain.asked[1].note.hasSuffix("Done: Done"),
           "four lines: the second call reads every line done: \(brain.asked.map(\.note))")

    // The screen changed a lot after the second line: the third and fourth are dropped, the second call reads why.
    let changed = A(lines: [four, [A.answer("done", text: "ok")]])
    var acted = 0
    let (changedEnd, changedRan) = eyeGoalLines("SFO에서 ICN", marks: form, cloud: true, answers: { changed.call(goal: "g", note: $0) },
                                                screen: { _ in acted += 1; return (acted == 2 ? 0.3 : 0, false) })
    expect(changedEnd == .done("ok") && changedRan == [from, .type("SFO")] && changed.asked.count == 2
           && changed.asked[1].note.hasSuffix("Did: click #7, type; screen changed, rest dropped."),
           "a big change after line 2: lines 3 and 4 dropped, a second call: \(changedRan) \(changed.asked.map(\.note))")
    // A change within the expected 2% goes on; an unconfirmed line drops the rest too.
    let small = A(lines: [four, [A.answer("done", text: "ok")]])
    let (_, smallRan) = eyeGoalLines("g", marks: form, cloud: true, answers: { small.call(goal: "g", note: $0) },
                                     screen: { _ in (EyeGoalState.unexpected, false) })
    expect(smallRan.count == 4 && small.asked.count == 2, "a change of 2% or less outside what a line expected goes on")
    let unsure = A(lines: [four, [A.answer("done", text: "ok")]])
    let (_, unsureRan) = eyeGoalLines("g", marks: form, cloud: true, answers: { unsure.call(goal: "g", note: $0) },
                                      screen: { _ in (0, true) })
    expect(unsureRan == [from] && unsure.asked.count == 2 && unsure.asked[1].note.hasSuffix("Did: click #7 (unconfirmed); screen changed, rest dropped."),
           "an unconfirmed line drops the rest: \(unsure.asked.map(\.note))")
    // H12: a click that changed nothing cancels the typing bundled with it (click_type) and the call's other lines.
    let bundled = A(lines: [[A.answer("click_type", mark: 7, text: "SFO"), A.answer("click", mark: 8)], [A.answer("done", text: "ok")]])
    var bundledActed = 0
    let (_, bundledRan) = eyeGoalLines("g", marks: form, cloud: true, answers: { bundled.call(goal: "g", note: $0) },
                                       screen: { _ in bundledActed += 1; return (0, bundledActed == 1) })
    expect(bundledRan == [from] && bundled.asked.count == 2 && bundled.asked[1].note.contains("click #7 (unconfirmed)"),
           "a click with no response types nothing and drops the rest: \(bundledRan) \(bundled.asked.map(\.note))")
    // A line refused on the way goes back to the model (3/9) and its later lines are gone.
    let refused = A(lines: [four, [A.answer("done", text: "ok")]])
    let (refusedEnd, refusedRan) = eyeGoalLines("g", marks: form, cloud: true, answers: { refused.call(goal: "g", note: $0) },
                                                guarded: { $0 == to ? L("앱이나 조작 대상이 바뀌었어요.", "The app or target changed.") : nil })
    expect(refusedEnd == .done("ok") && refusedRan == [from, .type("SFO")] && refused.asked.count == 2
           && refused.asked[1].note.contains("Not done: click #8"), "a refused line drops the rest: \(refusedRan)")

    // Caps: 8 calls a cloud goal (one line each), 20 actions (four lines a call), a setting of 5 caps actions; local unchanged.
    func scroll(_ i: Int) -> EyeAnswer { A.answer("scroll", point: CGPoint(x: 500, y: 300 + i)) }
    let calls = A(lines: (0..<10).map { [scroll($0)] })
    let (callsEnd, callsRan) = eyeGoalLines("g", marks: nil, cloud: true, answers: { calls.call(goal: "g", note: $0) })
    expect(callsEnd == .failed(L("클라우드 호출 8번을 넘어서 멈췄어.", "Stopped after 8 cloud calls.")) && callsRan.count == 8 && calls.asked.count == 8,
           "a cloud goal stops before its ninth call: \(callsEnd) \(callsRan.count)")
    let many = A(lines: (0..<8).map { c in (0..<4).map { scroll(c * 4 + $0) } })
    let (manyEnd, manyRan) = eyeGoalLines("g", marks: nil, cloud: true, answers: { many.call(goal: "g", note: $0) })
    expect(manyEnd == .failed(L("행동 20번을 넘어서 멈췄어.", "Stopped after 20 actions.")) && manyRan.count == 20 && many.asked.count == 6,
           "a cloud goal acts 20 times at most (5 calls of 4, the 6th call's first line stops): \(manyEnd) \(manyRan.count) \(many.asked.count)")
    let low = A(lines: (0..<8).map { c in (0..<4).map { scroll(c * 4 + $0) } })
    let (lowEnd, lowRan) = eyeGoalLines("g", marks: nil, cloud: true, limit: 5, answers: { low.call(goal: "g", note: $0) })
    expect(lowEnd == .failed(L("행동 5번을 넘어서 멈췄어.", "Stopped after 5 actions.")) && lowRan.count == 5 && low.asked.count == 2,
           "a setting of 5 caps a cloud goal's actions: \(lowEnd)")
    let local = A((0..<20).map { .success(scroll($0)) })
    let (localEnd, localRan) = eyeGoal("g", marks: nil, cloud: false) { local.decide(goal: "g", note: $0, maxTokens: 64, fromCheckpoint: nil, restoreAfter: false) }
    expect(localEnd == .failed(L("행동 15번을 넘어서 멈췄어.", "Stopped after 15 actions.")) && localRan.count == 15 && local.asked.count == 16,
           "the local model keeps 15 actions, one call each, calls uncounted")

    // What a line expects to change: 24 pt around its point, its box and a field's focus (display points); a focus over a
    // quarter of the screen is no field.
    let screen = CGRect(x: 1512, y: 0, width: 1000, height: 800)
    let areas = EyeLineCheck.expected(points: [CGPoint(x: 50, y: 60)], box: CGRect(x: 1612, y: 100, width: 200, height: 24),
                                      focus: [CGRect(x: 1612, y: 100, width: 200, height: 24), CGRect(x: 1512, y: 0, width: 1000, height: 700), nil], screen: screen)
    expect(areas == [CGRect(x: 26, y: 36, width: 48, height: 48), CGRect(x: 92, y: 92, width: 216, height: 40), CGRect(x: 92, y: 92, width: 216, height: 40)],
           "expected areas: \(areas)")
    var tiles = EyeTiles(width: 1000, height: 800)
    let before = tiles.versions
    _ = tiles.mark(tiles.indices(in: CGRect(x: 92, y: 92, width: 216, height: 40)))
    expect(tiles.share(since: before, outside: areas) == 0 && tiles.share(since: before) > 0, "a change inside the field is expected")
    _ = tiles.mark(tiles.indices(in: CGRect(x: 0, y: 400, width: 1000, height: 40)))
    expect(abs(tiles.share(since: before, outside: areas) - Double(tiles.indices(in: CGRect(x: 0, y: 400, width: 1000, height: 40)).count) / Double(tiles.count)) < 1e-9
           && tiles.share(since: before, outside: areas) > EyeGoalState.unexpected, "a band of the page outside the field counts: over 2%")
}
