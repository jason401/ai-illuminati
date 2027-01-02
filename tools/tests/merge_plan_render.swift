import Cocoa
import SwiftUI
import WebKit
import AIChatRecords
import AILocalization
import AIAccounts
@testable import AIProjects
@testable import AIChat
@testable import AIRemote

// Offscreen render of the merge plan (test-flow plan, part 4) from fixtures only: the Orders dock with two batches (one testing,
// one open with a serial chain) and a plan-change line, and the phone's lines through the page's own script. No real data.
@main struct MergePlanPreview {
    static func main() throws {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        AppLanguage.current = ProcessInfo.processInfo.environment["CHAT_LANGUAGE"] == "en" ? .english : .korean
        let out = URL(fileURLWithPath: CommandLine.arguments[1])
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let now = Date(), lead = UUID(), room = UUID()
        func at(_ minutes: Double) -> Date { now.addingTimeInterval(minutes * 60) }

        // Orders: #1 #2 #3 are in batch 1 (testing), #4→#5 go on in one copy and #6 in batch 2 (open).
        var orders: [RoomOrder] = []
        for id in 1...6 {
            var o = RoomOrder(id: id, room: room, coordinator: lead, text: "Order \(id)", slots: [.init()])
            o.place = .copy; o.at = at(-40)
            o.state = id <= 3 || id == 4 ? .done : .running
            if o.state == .done { o.ended = at(-5) }
            if id == 5 { o.continues = 4; o.state = .running; o.after = [4] }
            orders.append(o)
        }
        var plan = MergePlan(nextBatch: 3)
        plan.batches = [MergeBatch(id: 1, state: .testing, chains: [[1], [2], [3]], ready: [1, 2, 3], etaEnd: at(-5), tempBranch: "sub/batch1-x/1"),
                        MergeBatch(id: 2, state: .open, chains: [[4, 5], [6]], ready: [], etaEnd: at(22))]
        plan.revisions = [PlanChange(time: at(-40), text: L("묶음1 새로 엶: #1", "batch 1 opened: #1")),
                          PlanChange(time: at(-12), text: L("묶음1 닫힘 · 전체 테스트 1회: #1, #2, #3", "batch 1 closed · one full test: #1, #2, #3")),
                          PlanChange(time: at(-3), text: L("#5 #4 사본에서 이어서 · 묶음2 (+5분)", "#5 goes on in #4's copy · batch 2 (+5 min)"))]
        // Batch 1's test at stage 4 of 9, with a past run to forecast from.
        let estimate = RunTimings.Estimate(stages: (1...9).map { .init(name: "s\($0)", seconds: 60) }, p50: 540, p90: 700, samples: 5)
        let job = MergeProgress(path: "/tmp/preview-batch1", project: "p", source: .order(coordinator: lead, id: 1, run: UUID()), phase: .checking, estimate: estimate, now: at(-4))
        job.set(.testing, now: at(-3.5))
        job.apply(.stage(n: 4, total: 9, name: "screens"), now: at(-0.5))

        let rows = MergePlanRows.rows(plan, jobs: [job], now: now)
        precondition(rows.map(\.id) == [1, 2] && rows[0].state == .testing && rows[0].test?.n == 4 && rows[1].state == .open, "rows: \(rows)")
        let header = MergePlanRows.header(rows) ?? ""
        precondition(header.contains(L("묶음 2 · 전체 테스트 2회 예정 · 끝 ~", "2 batches · 2 full tests planned · ends ~")), "header: \(header)")
        precondition(MergePlanRows.change(plan, now: now)?.contains(L("계획 바뀜 ", "Plan changed ")) == true, "the change line shows for ten minutes")
        precondition(MergePlanRows.change(plan, now: at(8)) == nil, "and is gone after")
        precondition(MergePlanRows.history(plan).count == 3, "the menu keeps the whole history")
        let dock = OrderDockRows.rows(orders, rooms: [room: .init(number: 9, title: "Dock")], seats: [:], plan: plan, now: now)
        precondition(dock.map(\.chip) == [L("#4 사본 이어서", "continues #4's copy"), L("묶음2", "batch 2")].reversed() || dock.map(\.chip).contains(L("#4 사본 이어서", "continues #4's copy")), "chips: \(dock.map(\.chip))")
        let ended = OrderDockRows.ended(orders, rooms: [:], plan: plan, preview: { _ in "ok" })
        print("chips:", dock.map { "#\($0.id) \($0.chip ?? "-")" }, ended.map { "#\($0.id) \($0.chip ?? "-")" })

        // The Mac dock: the plan card above the orders card, both unfolded.
        let discussion = Discussion(model: AppModel(persist: false))
        OrderDockFold.shared.toggle(lead)
        let view = VStack(alignment: .leading, spacing: 4) {
            MergePlanDock(room: lead, plan: { plan }, jobs: { [job] in [job] })
            OrderDockCard(discussion: discussion, coordinator: lead, rows: dock, ended: ended, orders: orders)
        }.padding(10).frame(width: 760).background(Color(nsColor: .windowBackgroundColor))
        let host = NSHostingView(rootView: view)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 420), styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        settle(window, 1.0)
        host.frame.size = host.fittingSize
        window.setContentSize(host.fittingSize)
        settle(window, 0.6)
        try write(host, to: out.appendingPathComponent("merge-plan-dock-impl.png"))
        // Folded: one line.
        CoordinatorFold.shared.toggle(lead, MergePlanDock.item, standard: true)
        settle(window, 0.6)
        precondition(host.fittingSize.height < 200, "folded plan is a line")
        CoordinatorFold.shared.toggle(lead, MergePlanDock.item, standard: true)

        // The phone: the page's own script, fed what RemoteChats sends.
        var payload: [String: Any] = ["orders": (try JSONSerialization.jsonObject(with: JSONEncoder().encode(dock))) as? [[String: Any]] ?? []]
        payload["mergePlan"] = MergePlanRows.remote(plan, jobs: [job], now: now)
        let lines = (payload["mergePlan"] as? [String: Any])?["lines"] as? [String] ?? []
        precondition(lines.count == 2 && lines[0].hasPrefix(L("묶음1 · 테스트 중 4/9 · ~", "batch 1 · testing 4/9 · ~")), "phone lines: \(lines)")
        try phone(payload, to: out.appendingPathComponent("merge-plan-iphone-impl.png"))
        print("PASS: merge plan dock and phone lines", header, lines)
    }

    static func settle(_ window: NSWindow, _ seconds: Double) {
        let end = Date().addingTimeInterval(seconds)
        repeat {
            window.contentView?.layoutSubtreeIfNeeded(); window.displayIfNeeded()
            if let event = NSApp.nextEvent(matching: .any, until: Date().addingTimeInterval(0.04), inMode: .default, dequeue: true) { NSApp.sendEvent(event) }
        } while Date() < end
    }
    static func write(_ view: NSView, to url: URL) throws {
        let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
        view.cacheDisplay(in: view.bounds, to: bitmap)
        try bitmap.representation(using: .png, properties: [:])!.write(to: url)
    }

    // A bare page with stubs for what RemotePage gives the orders script, the script itself, then the sheet opened.
    static func phone(_ payload: [String: Any], to url: URL) throws {
        let json = String(data: try JSONSerialization.data(withJSONObject: payload), encoding: .utf8)!
        let html = """
        <html><head><meta name="viewport" content="width=390"><style>:root{--line:#3a3a3c;--accent:#0a84ff;--box:#1c1c1e;--dim:#8e8e93;--press:#2c2c2e;--text:#fff;--fill:#2c2c2e;--red:#ff453a}
        body{margin:0;background:#000;color:#fff;font:15px -apple-system;width:390px} .hidden{display:none} #sheet{background:var(--box);padding:14px 16px;border-radius:18px 18px 0 0;margin-top:8px}
        h3{margin:0}</style>\(RemoteOrders.pageHead())</head><body>
        <div id="chat" style="height:60px;padding:14px;color:#8e8e93">…</div><div id="goalBar"></div><div id="queueBar"></div>
        <div id="sheet"><div id="sheetBody"></div></div>
        <script>
        const $ = id => document.getElementById(id), esc = s => String(s).replace(/[&<>"]/g, c => ({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;'}[c]));
        const stable = v => JSON.stringify(v); let sheetOpen = false, sheetItem, sheetMenu, opinion, chatId = 'x'; const S = {};
        function sheetShow(on) { sheetOpen = on; }
        \(RemoteOrders.pageScript())
        ordersFrom(\(json)); ordersSheet();
        </script></body></html>
        """
        let web = WKWebView(frame: NSRect(x: 0, y: 0, width: 390, height: 640))
        web.loadHTMLString(html, baseURL: nil)
        var done = false
        let end = Date().addingTimeInterval(8)
        while Date() < end && !done {
            RunLoop.main.run(until: Date().addingTimeInterval(0.2))
            if !web.isLoading {
                RunLoop.main.run(until: Date().addingTimeInterval(0.5))
                web.takeSnapshot(with: nil) { image, _ in
                    if let tiff = image?.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff), let png = rep.representation(using: .png, properties: [:]) { try? png.write(to: url) }
                    done = true
                }
                while !done && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) }
            }
        }
        precondition(done && FileManager.default.fileExists(atPath: url.path), "phone snapshot")
    }
}
