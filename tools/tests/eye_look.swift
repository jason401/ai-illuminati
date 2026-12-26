import AppKit
import ApplicationServices
import Foundation
@testable import AIEye

#if EYE_LOOK_MAIN
private func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
    if !condition() { fatalError("FAIL: eye_look: " + message) }
}

@main
struct EyeLookMain {
    static func main() {
        testEyeLook()
    }
}
#endif

// H11, V3, V4, V5, V7: notification-based settle, concurrent look, request-word mark ranking & overflow batches,
// front window crop & coordinate conversion, and clean capture exclusion.
func testEyeLook() {
    testEyeSettleH11()
    testEyeConcurrentLookV3()
    testEyeMarkRankingV4()
    testEyeWindowCropV5()
    testEyeCleanCaptureV7()
    print("PASS: Eye look (H11 settle, V3 concurrent look, V4 mark ranking/batches, V5 window crop, V7 clean capture)")
}

// MARK: H11 — Notification-based waiting (AXObserver + screen-change fallback)

private func testEyeSettleH11() {
    let required: Set<String> = [
        kAXValueChangedNotification,
        kAXFocusedUIElementChangedNotification,
        kAXLayoutChangedNotification,
        kAXCreatedNotification,
        kAXUIElementDestroyedNotification,
        kAXTitleChangedNotification,
    ]
    expect(Set(MacAXObserver.notifications) == required, "H11 watches the 6 required AX notifications")

    // Pure decision checks.
    // 1. Idle screen (initialWait = 0, no events, no recent screen changes) settles at 0 ms.
    expect(EyeSettleRule.decide(eventTimes: [], screenChangeTimes: [-5.0], now: 0, started: 0, initialWait: 0) == .settled(.screenQuiet),
           "H11 idle screen settles immediately")

    // 2. Instant AX event at 15 ms, screen change at 20 ms -> waits at 90 ms, settles at 100 ms (80 ms quiet).
    expect(EyeSettleRule.decide(eventTimes: [0.015], screenChangeTimes: [0.020], now: 0.090) == .wait, "H11 still within 80 ms quiet")
    expect(EyeSettleRule.decide(eventTimes: [0.015], screenChangeTimes: [0.020], now: 0.100) == .settled(.axQuiet),
           "H11 settles 80 ms after last AX/screen activity")

    // 3. AX + screen-change combined: AX stops at 15 ms, screen changes at 60 ms -> waits until 140 ms.
    expect(EyeSettleRule.decide(eventTimes: [0.015], screenChangeTimes: [0.060], now: 0.110) == .wait,
           "H11 keeps screen-change detection together with AX")
    expect(EyeSettleRule.decide(eventTimes: [0.015], screenChangeTimes: [0.060], now: 0.140) == .settled(.axQuiet),
           "H11 settles once both AX and screen have been quiet for 80 ms")

    // 4. Never quiet with AX notifications: capped at 600 ms after first AX notification (not 1500 ms).
    let noisyAX = stride(from: 0.020, through: 1.600, by: 0.040).map { $0 }
    let noisyScreen = stride(from: 0.025, through: 1.600, by: 0.050).map { $0 }
    expect(EyeSettleRule.decide(eventTimes: noisyAX, screenChangeTimes: noisyScreen, now: 0.610) == .wait, "H11 before 600 ms AX cap")
    expect(EyeSettleRule.decide(eventTimes: noisyAX, screenChangeTimes: noisyScreen, now: 0.620) == .settled(.axCap),
           "H11 caps noisy AX app at 600 ms after first notification")

    // 5. No AX notifications at all: falls back to screen-change watch, capped at 1.5 s.
    expect(EyeSettleRule.decide(eventTimes: [], screenChangeTimes: [0.040, 0.100, 0.160], now: 0.230) == .wait,
           "H11 no-AX fallback waits while screen changes")
    expect(EyeSettleRule.decide(eventTimes: [], screenChangeTimes: [0.040, 0.100, 0.160], now: 0.240) == .settled(.screenQuiet),
           "H11 no-AX fallback settles 80 ms after last screen change")
    expect(EyeSettleRule.decide(eventTimes: [], screenChangeTimes: noisyScreen, now: 1.490) == .wait,
           "H11 no-AX never-quiet keeps screen watch up to 1.5 s")
    expect(EyeSettleRule.decide(eventTimes: [], screenChangeTimes: noisyScreen, now: 1.500) == .settled(.timeout),
           "H11 no-AX never-quiet caps at 1.5 s")

    // Scripted page behaviors: compare old settle (longer=true 1.5 s / waitForFront 300 ms quiet, 30 ms poll) vs new H11.
    func simNew(ax: [TimeInterval], screen: [TimeInterval]) -> Int {
        var t: TimeInterval = 0
        while t <= 2.0 {
            if case .settled = EyeSettleRule.decide(eventTimes: ax, screenChangeTimes: screen, now: t, started: 0) {
                return Int((t * 1000).rounded())
            }
            t += 0.010
        }
        return 2000
    }
    func simOldCloud(ax: [TimeInterval], screen: [TimeInterval]) -> Int {
        // Old settle(longer: true): 1.5 s cap, 80 ms quiet after lastChange (starts at t = 0 right after EyeAct), 30 ms poll.
        let all = ([0.0] + screen + ax).sorted()
        var t: TimeInterval = 0
        while t < 1.5 {
            let last = all.last(where: { $0 <= t }) ?? 0
            if t - last >= 0.08 { return Int((t * 1000).rounded()) }
            t += 0.030
        }
        return 1500
    }
    func simOldFront(screen: [TimeInterval]) -> Int {
        // Old waitForFront: 1.5 s cap, 300 ms quiet after lastChange (starts at t = 0), 50 ms poll.
        let all = ([0.0] + screen).sorted()
        var t: TimeInterval = 0
        while t < 1.5 {
            let last = all.last(where: { $0 <= t }) ?? 0
            if t - last >= 0.30 { return Int((t * 1000).rounded()) }
            t += 0.050
        }
        return 1500
    }
    func p50(_ xs: [Int]) -> Int { let s = xs.sorted(); return s[s.count / 2] }

    let behaviors: [(name: String, samples: [(ax: [TimeInterval], screen: [TimeInterval])])] = [
        ("instant", (0..<5).map { i in
            let d = Double(i) * 0.005
            return ([0.010 + d], [0.015 + d])
        }),
        ("300ms animation", (0..<5).map { i in
            let end = 0.28 + Double(i) * 0.01
            let ax = stride(from: 0.02, through: end, by: 0.04).map { $0 }
            let sc = stride(from: 0.03, through: end + 0.01, by: 0.05).map { $0 }
            return (ax, sc)
        }),
        ("no AX notifications", (0..<5).map { i in
            let end = 0.16 + Double(i) * 0.02
            let sc = stride(from: 0.04, through: end, by: 0.05).map { $0 }
            return ([], sc)
        }),
        ("never quiet", (0..<5).map { i in
            let start = 0.01 + Double(i) * 0.005
            let ax = stride(from: start, through: 1.6, by: 0.04).map { $0 }
            let sc = stride(from: start + 0.01, through: 1.6, by: 0.05).map { $0 }
            return (ax, sc)
        }),
    ]
    var report: [String] = []
    for b in behaviors {
        let oldCloud = p50(b.samples.map { simOldCloud(ax: $0.ax, screen: $0.screen) })
        let oldFront = p50(b.samples.map { simOldFront(screen: $0.screen) })
        let newWait = p50(b.samples.map { simNew(ax: $0.ax, screen: $0.screen) })
        report.append("\(b.name): old_cloud=\(oldCloud)ms old_front=\(oldFront)ms new=\(newWait)ms")
        if b.name == "never quiet" {
            expect(newWait <= 650 && oldCloud == 1500, "H11 never-quiet caps near 620 ms vs old 1500 ms (\(newWait) ms)")
        }
        if b.name == "instant" {
            expect(newWait <= 120 && newWait < oldFront, "H11 instant settles ~100 ms vs old_front \(oldFront) ms")
        }
        if b.name == "300ms animation" {
            expect(newWait >= 360 && newWait <= 420 && newWait < oldFront, "H11 300ms animation settles after finish (\(newWait) ms)")
        }
    }
    print("  H11 scripted wait p50: " + report.joined(separator: " | "))
}

// MARK: V3 — Concurrent marks + capture + settle

private func testEyeConcurrentLookV3() {
    let settleDelay = 120, captureDelay = 70, marksDelay = 150
    let sumMS = settleDelay + captureDelay + marksDelay
    let maxMS = max(settleDelay, captureDelay, marksDelay)
    var done = false
    var result: EyeRun.ConcurrentLookResult<String, String>?
    var recaptureResult: EyeRun.ConcurrentLookResult<String, String>?

    Task {
        result = await EyeRun.concurrentLook(
            settle: {
                try? await Task.sleep(nanoseconds: UInt64(settleDelay) * 1_000_000)
                return false
            },
            capture: {
                try? await Task.sleep(nanoseconds: UInt64(captureDelay) * 1_000_000)
                return "frame-0"
            },
            collectMarks: {
                try? await Task.sleep(nanoseconds: UInt64(marksDelay) * 1_000_000)
                return "marks-0"
            },
            recapture: { "frame-1" }
        )
        recaptureResult = await EyeRun.concurrentLook(
            settle: {
                try? await Task.sleep(nanoseconds: 40_000_000)
                return true
            },
            capture: {
                try? await Task.sleep(nanoseconds: 20_000_000)
                return "stale"
            },
            collectMarks: {
                try? await Task.sleep(nanoseconds: 30_000_000)
                return "marks"
            },
            recapture: {
                try? await Task.sleep(nanoseconds: 25_000_000)
                return "fresh"
            }
        )
        done = true
    }
    let deadline = Date().addingTimeInterval(5)
    while !done && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
    guard let r = result, let rec = recaptureResult else {
        expect(false, "V3 concurrentLook did not finish")
        return
    }
    expect(r.frame == "frame-0" && r.marks == "marks-0", "V3 returns frame and marks")
    expect(r.settleMS >= 100 && r.captureMS >= 55 && r.marksMS >= 130,
           "V3 each stage keeps its own duration: settle=\(r.settleMS) capture=\(r.captureMS) marks=\(r.marksMS)")
    expect(r.totalMS < sumMS - 80, "V3 concurrent wall time (\(r.totalMS) ms) is close to max (\(maxMS) ms), well below sum (\(sumMS) ms)")
    expect(rec.frame == "fresh" && rec.captureMS >= 40, "V3 recaptures when settle reports screen change (\(rec.frame), \(rec.captureMS) ms)")

    // Look.timing propagates settleMS/captureMS/marksMS into EyeTiming.
    let now = Date()
    let obs = EyeHands.Observation(front: 1, field: nil, display: CGRect(x: 0, y: 0, width: 1000, height: 800))
    var look = EyeRun.Look(looked: now, before: [], observed: obs, since: now)
    look.settleMS = r.settleMS; look.captureMS = r.captureMS; look.marksMS = r.marksMS
    let row = look.timing(EyeTiming(kind: "cloud", visionMS: 0, prefillMS: 0, decodeMS: 10, tokens: 0, decisionMS: r.totalMS))
    expect(row.settleMS == r.settleMS && row.captureMS == r.captureMS && row.marksMS == r.marksMS,
           "V3 EyeTiming preserves settleMS/captureMS/marksMS")
    print("  V3 concurrent look (fake delays \(settleDelay)+\(captureDelay)+\(marksDelay) ms): sum=\(sumMS)ms max=\(maxMS)ms actual=\(r.totalMS)ms (settle=\(r.settleMS) capture=\(r.captureMS) marks=\(r.marksMS))")
}

// MARK: V4 — Request-word mark ranking + overflow batches

private func testEyeMarkRankingV4() {
    let display = CGRect(x: 0, y: 0, width: 1280, height: 900)
    func mk(_ role: String, _ label: String, x: CGFloat = 10, y: CGFloat = 10) -> EyeMark {
        EyeMark(number: 0, role: role, label: label, box: CGRect(x: x, y: y, width: 80, height: 24))
    }

    // Score weights: exact +10, similar +6, stem +3, text field +2, on-screen first.
    let goal = "close receipt"
    let taskWords = Set(EyeMarks.rankTokens(goal))
    let exactBtn = mk("button", "Close")        // exact "close" = +10
    let similarBtn = mk("button", "Dismiss")    // synonym of "close" = +6
    let stemBtn = mk("button", "Receipts")      // stem of "receipt" = +3
    let textField = mk("textfield", "Notes")    // text field = +2
    let plainBtn = mk("button", "Other")        // 0
    let offScreenClose = mk("button", "Close", x: 5000, y: 5000) // exact +10, off-screen

    let ranked = EyeMarks.select([plainBtn, offScreenClose, textField, stemBtn, similarBtn, exactBtn], goal: goal, display: display, limit: 10)
    expect(ranked.map(\.label) == ["Close", "Close", "Dismiss", "Receipts", "Notes", "Other"],
           "V4 ranking order (exact +10 on-screen, exact +10 off-screen, similar +6, stem +3, textfield +2, plain 0): \(ranked.map(\.label))")
    expect(ranked[0].box.minX == 10 && ranked[1].box.minX == 5000, "V4 on-screen comes before off-screen at equal score")
    expect(taskWords.contains("close") && taskWords.contains("receipt"), "V4 tokenization keeps target words")

    // Overflow batches: 250 items with cloud limit 60 -> 1 initial + 3 overflow batches = 4 batches (240 items).
    let many = (1...250).map { i in mk("button", "Control \(i)", x: 10, y: CGFloat((i % 20) * 30)) }
    let batches = EyeMarks.batches(many, goal: "Control 210", display: display, limit: EyePrompt.marks, maxOverflow: EyeMarks.maxOverflowBatches)
    expect(batches.count == 4 && batches.allSatisfy { $0.count == 60 }, "V4 caps at 1 initial + 3 overflow batches of 60")
    expect(batches[0].first?.label == "Control 210" && batches[0].first?.number == 1, "V4 exact match promoted to #1 of batch 0")
    expect(batches[1].first?.number == 1 && batches[3].last?.number == 60, "V4 each batch renumbers #1..#N")

    // Pager steps through 3 overflow batches then stops.
    let snaps = batches.map { EyeMarkSnapshot(appBundle: "com.apple.Safari", appPID: 1, display: display, marks: $0) }
    var pager = EyeMarkPager()
    pager.reset(snaps)
    expect(pager.index == 0 && pager.hasMore && pager.remainingCount == 180, "V4 pager starts at batch 0 with 180 remaining")
    let line0 = EyeMarks.promptLines(pager.current!, frame: nil, batch: pager.index, totalBatches: pager.totalBatches, moreCount: pager.remainingCount)
    expect(line0.contains("more_marks") && line0.contains("Batch 1/4"), "V4 batch 0 offers more_marks")
    expect(pager.advance() != nil && pager.index == 1, "V4 advances to overflow batch 1")
    expect(pager.advance() != nil && pager.index == 2, "V4 advances to overflow batch 2")
    expect(pager.advance() != nil && pager.index == 3 && !pager.hasMore, "V4 advances to overflow batch 3 (last)")
    let lineLast = EyeMarks.promptLines(pager.current!, frame: nil, batch: pager.index, totalBatches: pager.totalBatches, moreCount: pager.remainingCount)
    expect(!lineLast.contains("more_marks"), "V4 final batch omits more_marks")
    expect(pager.advance() == nil, "V4 refuses a 4th overflow batch")

    // EyePrompt recognizes {"action": "more_marks"} and {"action": "none"} as alone.
    let parsedMore = EyePrompt.parse("{\"action\": \"more_marks\"}", screen: display.size)
    let parsedNone = EyePrompt.parse("{\"action\": \"none\"}", screen: display.size)
    expect(parsedMore.valid && parsedMore.action == "more_marks" && parsedNone.valid && parsedNone.action == "more_marks",
           "V4 EyePrompt parses more_marks and none")
    let combo = EyePrompt.parseAll("{\"action\": \"more_marks\"}\n{\"action\": \"click\", \"mark\": 1}", screen: display.size)
    expect(combo.count == 1 && combo[0].action == "more_marks", "V4 more_marks stands alone")
}

// MARK: V5 — Front window crop + coordinate conversion

private func testEyeWindowCropV5() {
    // 2240x1260 display (before scale = 1280/2240 = 0.5714), 900x700 front window (padded 948x748 -> after = 1.0, gain = 1.75 >= 1.25).
    let big = CGRect(x: 1512, y: 0, width: 2240, height: 1260)
    let win = CGRect(x: 1912, y: 200, width: 900, height: 700)
    let crop = EyeScreen.focusArea(display: big, front: win)
    expect(crop == CGRect(x: 1888, y: 176, width: 948, height: 748), "V5 crops small window on large display with 24pt margin: \(String(describing: crop))")

    // Large window on same display: gain < 1.25x -> nil (whole display).
    let wide = CGRect(x: 1550, y: 20, width: 2100, height: 1200)
    expect(EyeScreen.focusArea(display: big, front: wide) == nil, "V5 skips crop when gain < 1.25x")

    // Small 1280x800 display: already 1:1 at longest=1280 -> gain 1.0x -> nil.
    let small = CGRect(x: 0, y: 0, width: 1280, height: 800)
    expect(EyeScreen.focusArea(display: small, front: CGRect(x: 100, y: 100, width: 600, height: 400)) == nil,
           "V5 skips crop when whole display is not shrunk")

    // Tiny window <= 200x150 -> nil.
    expect(EyeScreen.focusArea(display: big, front: CGRect(x: 1700, y: 100, width: 120, height: 80)) == nil, "V5 skips tiny windows")

    // Clamping to display edges (including negative secondary display origin).
    let leftMon = CGRect(x: -2560, y: 0, width: 2560, height: 1440)
    let edgeWin = CGRect(x: -2560, y: 0, width: 800, height: 600)
    let edgeCrop = EyeScreen.focusArea(display: leftMon, front: edgeWin)
    expect(edgeCrop == CGRect(x: -2560, y: 0, width: 824, height: 624), "V5 clamps margin to negative-origin display: \(String(describing: edgeCrop))")

    // Coordinate round-trip: model answers in 0..1000 of crop -> crop-local points -> display-local -> global click/drag.
    guard let crop else { return }
    let clickAns = EyePrompt.parse("{\"action\": \"click\", \"point_2d\": [500, 500]}", screen: crop.size)
    let clickAct = EyeAnswerMap.action(clickAns, screen: big, crop: crop, marks: nil)
    let expectedClick = CGPoint(x: crop.midX, y: crop.midY)
    expect(clickAct == .unverifiedClick(expectedClick, right: false, double: false),
           "V5 crop click maps to global display center: \(String(describing: clickAct)) vs \(expectedClick)")

    let dragAns = EyePrompt.parse("{\"action\": \"drag\", \"point_2d\": [100, 200], \"to\": [900, 800]}", screen: crop.size)
    let translated = EyeAnswerMap.translate(dragAns, crop: crop, display: big)
    let dragAct = EyeAnswerMap.action(translated, screen: big, marks: nil)
    let expFrom = CGPoint(x: crop.minX + (100 * crop.width / 1000 * 10).rounded() / 10,
                          y: crop.minY + (200 * crop.height / 1000 * 10).rounded() / 10)
    let expTo = CGPoint(x: crop.minX + (900 * crop.width / 1000 * 10).rounded() / 10,
                        y: crop.minY + (800 * crop.height / 1000 * 10).rounded() / 10)
    expect(dragAct == .drag(expFrom, to: expTo), "V5 crop drag endpoints map to exact global coordinates: \(String(describing: dragAct))")

    // Marks normalized to cropped frame.
    let btnBox = CGRect(x: crop.minX, y: crop.minY, width: crop.width / 2, height: crop.height / 2)
    let snap = EyeMarkSnapshot(appBundle: "com.apple.Safari", appPID: 1, display: big,
                               marks: [EyeMark(number: 1, role: "button", label: "OK", box: btnBox)])
    let lines = EyeMarks.promptLines(snap, frame: crop)
    expect(lines.contains("[0,0,500,500]"), "V5 marks normalize 0..1000 to cropped frame: \(lines)")

    // Prompt wording and view-change notifications.
    let firstCropNote = EyePrompt.cropNote(crop: crop, previous: nil, display: big)
    let movedCrop = CGRect(x: 2000, y: 200, width: 948, height: 748)
    let changedCropNote = EyePrompt.cropNote(crop: movedCrop, previous: crop, display: big)
    let backToFullNote = EyePrompt.cropNote(crop: nil, previous: movedCrop, display: big)
    let stayFullNote = EyePrompt.cropNote(crop: nil, previous: nil, display: big)
    expect(firstCropNote.hasPrefix(EyePrompt.cropHeader) && changedCropNote.hasPrefix(EyePrompt.cropChangedHeader)
           && backToFullNote.hasPrefix(EyePrompt.fullChangedHeader) && stayFullNote.isEmpty,
           "V5 cropNote announces crop and view switches")
    let croppedPrompt = EyePrompt.prompt(goal: "g", note: firstCropNote, screen: crop.size)
    let fullPrompt = EyePrompt.prompt(goal: "g", note: backToFullNote, screen: big.size)
    expect(croppedPrompt.contains("crop of the front window") && fullPrompt.contains("the whole screen now"),
           "V5 EyePrompt matches view mode")
}

// MARK: V7 — Clean capture (Eye panel and overlay excluded from captures)

private func testEyeCleanCaptureV7() {
    let ownPID = ProcessInfo.processInfo.processIdentifier
    let otherA: pid_t = ownPID == 1 ? 2 : ownPID - 1
    let otherB: pid_t = ownPID + 1
    let plan = EyeScreen.exclusionPlan(ownPID: ownPID,
                                       appPIDs: [otherA, ownPID, otherB],
                                       windows: [(10, otherA), (11, ownPID), (12, ownPID), (13, otherB)])
    expect(plan.appPIDs == [ownPID] && plan.windowIDs == [11, 12],
           "V7 EyeScreen excludes only our own PID and windows: \(plan)")

    // Verify EyePanel and EyeOverlay configure every panel with sharingType == .none.
    MainActor.assumeIsolated {
        let p1 = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: [.borderless, .nonactivatingPanel],
                         backing: .buffered, defer: false)
        let p2 = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: [.borderless, .nonactivatingPanel],
                         backing: .buffered, defer: false)
        EyePanel.configureCleanCapture(p1)
        EyeOverlay.configureCleanCapture(p2)
        expect(p1.sharingType == .none && p2.sharingType == .none,
               "V7 EyePanel and EyeOverlay mark their NSPanels sharingType = .none so they never appear in captures")
        expect(EyePanel.shared.captureWindows.allSatisfy { $0.sharingType == .none }
               && EyeOverlay.shared.captureWindows.allSatisfy { $0.sharingType == .none },
               "V7 any live EyePanel/EyeOverlay windows are capture-excluded")
    }
}
