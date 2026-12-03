import Cocoa
import SwiftUI
import WebKit
import ImageIO
import UniformTypeIdentifiers
import AIChatRecords
import AILocalization
import AIAccounts
import AIWorkspace
import AIProjects
import AIRemote
@testable import AIRuntime
@testable import AIChat

// README screenshots from made-up accounts, projects and chats (tools/render_screenshots.sh).
// Offscreen only: no real chats, accounts, credentials, AI calls or screen capture; the data folder is a temp folder.
@main struct Screenshots {
    static var output = URL(fileURLWithPath: "/tmp")

    static func main() throws {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        ChatScreensApp.connect()
        AppLanguage.current = .english
        UserDefaults.standard.setVolatileDomain(["mcpOff": ["ai-face"]], forName: UserDefaults.argumentDomain)
        output = URL(fileURLWithPath: CommandLine.arguments[1])
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let only = Set(CommandLine.arguments.dropFirst(2))
        let scenes: [(String, () throws -> Void)] = [
            ("chat", chatScreens), ("usage", usagePanel), ("settings", settings),
            ("iphone", iphone), ("menubar", menuBar),
        ]
        for (name, scene) in scenes where only.isEmpty || only.contains(name) { try scene() }
    }

    // MARK: - Made-up data

    static let claude = Account(id: "demo-claude", provider: .claude, name: "Claude (Personal)", school: false)
    static let chatgpt = Account(id: "demo-chatgpt", provider: .codex, name: "ChatGPT (Work)", school: true)
    static let gemini = Account(id: "demo-gemini", provider: .gemini, name: "Gemini (Personal)", school: false)
    static let local = Account(id: "demo-local", provider: .ollama, name: "Gemma 3 12B", model: "gemma3:12b")
    static let weather = ProjectBinding(root: "/tmp/demo/Weather App", common: "/tmp/demo/Weather App/.git", remote: "origin", remoteURL: "")
    static let recipes = ProjectBinding(root: "/tmp/demo/Recipe Site", common: "/tmp/demo/Recipe Site/.git", remote: "origin", remoteURL: "")
    static let notes = ProjectBinding(root: "/tmp/demo/Trip Notes", common: "/tmp/demo/Trip Notes", remote: "", remoteURL: "",
                                      kind: ProjectBinding.documentsKind)

    static func usage(_ account: Account, plan: String, five: Double?, week: Double?, fiveIn: Double, weekIn: Double) -> AIUsage {
        var u = AIUsage(name: account.name, account: account)
        u.detail = plan
        u.fiveHour = five.map { UsageWindow(usedPercent: $0, resetsAt: Date().addingTimeInterval(fiveIn * 60)) }
        u.weekly = week.map { UsageWindow(usedPercent: $0, resetsAt: Date().addingTimeInterval(weekIn * 3600)) }
        u.checkedAt = Date()
        return u
    }

    static func linked(_ title: String, _ project: ProjectBinding, minutesAgo: Double = 30) -> Conversation {
        var c = Conversation(); c.title = title; c.turns = [ChatTurn(question: title)]
        c.createdAt = Date().addingTimeInterval(-minutesAgo * 60)
        c.workspace = WorkspaceBinding(roots: [WorkspaceRoot(path: project.root, directory: true, writable: true)], project: project)
        return c
    }

    static func plain(_ title: String, final: String? = "Done.", minutesAgo: Double = 60) -> Conversation {
        var c = Conversation(); c.title = title; c.turns = [ChatTurn(question: title)]; c.turns[0].final = final
        c.createdAt = Date().addingTimeInterval(-minutesAgo * 60)
        return c
    }

    // MARK: - Chat window

    static func chatScreens() throws {
        // Overview: a project chat where two AIs answer side by side.
        try chatWindow("chat-overview", width: 1200, height: 760) { chat, model in
            var turn = ChatTurn(question: "Should the 7-day forecast be a list or a chart?")
            turn.mode = 0
            turn.answerOrder = [claude.id, chatgpt.id]; turn.answerNames = [claude.name, chatgpt.name]
            turn.final = "**A list, with a small chart on top.**\n\n- Each day reads at a glance: icon, high and low, chance of rain\n- The chart shows the week's trend without crowding the rows\n- On narrow screens the chart folds away and the list stays"
            turn.finalBy = claude.name; turn.finalAccountID = claude.id
            var other = ChatTurn.Entry(round: 1, speaker: chatgpt.name, text: "**A chart first.** People open a forecast to see whether the week gets warmer or colder.\n\n1. Line for highs and lows\n2. Rain as bars under it\n3. Tap a day for its details", failed: false)
            other.accountID = chatgpt.id
            turn.moreAnswers = [other]
            UserDefaults.app.set(true, forKey: "answersSideBySide")
            return sidebar(chat, current: turn, title: "7-day forecast layout")
        }
        // A finished project turn: its steps (folded), the review by another kind of AI and one push.
        try chatWindow("project-work", width: 1200, height: 760) { chat, model in
            var turn = ChatTurn(question: "Add the 7-day forecast list with the chart on top, as we decided.")
            turn.mode = 0
            turn.askedAt = Date().addingTimeInterval(-14 * 60)
            turn.plan = [WorkStep(text: "Read the forecast screen and its data model", status: .done),
                         WorkStep(text: "Add the day rows and the trend chart", status: .done),
                         WorkStep(text: "Fix the failing time zone test", status: .done),
                         WorkStep(text: "Run the full tests", status: .done),
                         WorkStep(text: "Review: \(chatgpt.name)", status: .done),
                         WorkStep(text: "Commit and push once", status: .done)]
            turn.planNote = "a test failed, added a fix step"
            turn.final = "**Done: the forecast list with a trend chart on top.**\n\n- `ForecastList` shows one row per day: icon, high and low, chance of rain\n- `TrendChart` draws the week's highs and lows; it folds away under 400 pt\n- A time zone test failed at first (days cut at UTC midnight); days now follow the city's own time zone\n\n**Review (\(chatgpt.name)):** two fixes, both applied: rain shown as a percent, and an empty state when offline.\n\nFull tests passed (42). Committed `3f9c2a1` and pushed `main` once, after the review."
            turn.finalBy = claude.name; turn.finalAccountID = claude.id
            return sidebar(chat, current: turn, title: "Forecast list")
        }
        // The project's TODO board.
        try chatWindow("todo-board", width: 1200, height: 760) { chat, model in
            var turn = ChatTurn(question: "Plan the next tasks for the app.")
            turn.mode = 0; turn.final = "I added five TODOs to the board."; turn.finalBy = claude.name
            let id = sidebar(chat, current: turn, title: "Next tasks")
            let store = TodoStore.shared
            func add(_ title: String, _ state: TodoItem.State, _ edit: (inout TodoItem) -> Void = { _ in }) {
                guard let item = try? store.add(title: title, project: weather, projectName: "Weather App") else { return }
                try? store.change(item.id) { $0.state = state; $0.stateSince = Date().addingTimeInterval(-600); edit(&$0) }
            }
            add("Offline cache for the last forecast", .done) { $0.result = "Opens with the last forecast when offline; tests pass."; $0.finishedAt = Date() }
            add("Hourly view for today", .running)
            add("Pick the units from the system setting", .needsYou) { item in
                let json = #"{"kind":"choice","blocked":false,"reason":"The system setting and the app setting can disagree.","items":[{"text":"Which one wins?","options":["System","App"],"recommended":"System"}]}"#
                item.question = try? JSONDecoder().decode(TodoQuestion.self, from: Data(json.utf8))
            }
            add("Rain alerts at 8 am", .ready)
            add("Dark mode icons", .ready)
            add("Widget for the home screen", .draft)
            chat.openBoard(project: SidebarProjects.key(weather), tab: .todo)
            return id
        }
        // The sidebar's Inbox and Unread.
        try chatWindow("inbox", width: 1320, height: 720) { chat, model in
            var turn = ChatTurn(question: "Summarize this week's bug reports.")
            turn.mode = 0; turn.final = "Three reports, two about the radar map on iPad. Details below."; turn.finalBy = gemini.name
            let id = sidebar(chat, current: turn, title: "Bug report summary")
            var asked = plain("Packing list for the trip", final: "Will you take the tent, or stay in huts?", minutesAgo: 20)
            asked.turns[0].inputRequest = "Will you take the tent, or stay in huts?"; asked.turns[0].answeredAt = Date()
            let failed = plain("Release notes draft", final: nil, minutesAgo: 50)
            let answered = plain("Book club questions", final: "Six questions, from easy to open-ended.", minutesAgo: 15)
            chat.conversations += [asked, failed, answered]
            if let i = chat.conversations.firstIndex(where: { $0.id == failed.id }) { chat.conversations[i].turns[0].error = "The AI stopped: out of usage" }
            chat.unreadRooms = [failed.id: Date(), answered.id: Date().addingTimeInterval(-120)]
            ProjectCenter.shared.requests = [ProjectApproval(room: id, run: UUID(), title: "Run project command",
                                                             detail: "Runs the project's tests.", deadline: Date().addingTimeInterval(600))]
            chat.inboxShown = true
            return id
        }
        ProjectCenter.shared.requests = []
    }

    /// The sidebar of every chat screen: three made-up projects, a meeting and a TODO chat, pinned and plain chats.
    static func sidebar(_ chat: Discussion, current turn: ChatTurn, title: String) -> UUID {
        var main = linked(title, weather, minutesAgo: 5)
        main.turns = [turn]
        var meeting = Conversation(); meeting.title = "Meeting"; meeting.turns = [ChatTurn(question: "List or chart?")]
        meeting.meetingOf = MeetingLink(room: main.id, turn: turn.id)
        let todo = linked("TODO · Offline cache for the last forecast", weather, minutesAgo: 40)
        var pinned = plain("Weekend hiking plan", minutesAgo: 300); pinned.pinned = true
        chat.conversations = [main, meeting, todo, linked("Ingredient search", recipes, minutesAgo: 90),
                              linked("Day 3 itinerary", notes, minutesAgo: 120), pinned, plain("Gift ideas", minutesAgo: 600)]
        chat.currentID = main.id
        return main.id
    }

    static func chatWindow(_ name: String, width: Double, height: Double, _ build: (Discussion, AppModel) -> UUID) throws {
        let model = AppModel(persist: false)
        model.accounts = [claude, chatgpt, gemini, local]
        let chat = Discussion(model: model)
        _ = build(chat, model)
        let host = NSHostingController(rootView: ChatView(discussion: chat, model: model).environment(\.colorScheme, .light))
        host.sizingOptions = []
        let window = ChatDragWindow(contentViewController: host)
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        window.titlebarSeparatorStyle = .none; window.titleVisibility = .hidden
        window.appearance = NSAppearance(named: .aqua)
        window.contentMinSize = ChatViewSize.minSize
        window.setContentSize(NSSize(width: width, height: height))
        settle(host.view, window)
        try write(window.contentView!.superview ?? host.view, name)
        window.contentView = nil
    }

    // MARK: - Menu, settings and windows

    static func usagePanel() throws {
        let content = UsagePanelContent()
        content.shown = [usage(claude, plan: "max", five: 28, week: 41, fiveIn: 132, weekIn: 70),
                         usage(chatgpt, plan: "business", five: 63, week: 22, fiveIn: 47, weekIn: 110),
                         usage(gemini, plan: "pro", five: nil, week: 12, fiveIn: 0, weekIn: 30)]
        content.style = .cards
        try snap(UsagePanelView(content: content).background(Color(nsColor: .windowBackgroundColor)), "usage-panel")
    }

    static func settings() throws {
        let model = AppModel(persist: false)
        model.accounts = [claude, chatgpt, gemini, local]
        try snap(AccountsSettingsTab(model: model).frame(width: 334, height: 420), "settings-accounts")
    }

    // The iPhone page as Safari shows it, served on 127.0.0.1 from the made-up chats (no Tailscale, no QR, no address).
    static func iphone() throws {
        let model = AppModel(persist: false)
        model.accounts = [claude, chatgpt, gemini, local]
        let chat = Discussion(model: model)
        var turn = ChatTurn(question: "Summarize this week's bug reports.")
        turn.mode = 0; turn.final = "Three reports, two about the radar map on iPad."; turn.finalBy = gemini.name
        let id = sidebar(chat, current: turn, title: "Bug report summary")
        var asked = plain("Packing list for the trip", final: "Will you take the tent, or stay in huts?", minutesAgo: 20)
        asked.turns[0].inputRequest = "Will you take the tent, or stay in huts?"; asked.turns[0].answeredAt = Date()
        chat.conversations.append(asked)
        ProjectCenter.shared.requests = [ProjectApproval(room: id, run: UUID(), title: "Run project command",
                                                         detail: "Runs the project's tests.", deadline: Date().addingTimeInterval(600))]
        let phone = PhoneServer(enabled: false)
        phone.discussion = chat
        phone.deviceName = { "Studio Mac" }
        let key = "demo-key", port: UInt16 = 47391
        let server = RemoteServer(port: port, key: key, page: { RemotePage.html() }) { phone.handle($0) }
        try server.start()
        defer { server.stop(); ProjectCenter.shared.requests = [] }
        let web = WKWebView(frame: NSRect(x: 0, y: 0, width: 390, height: 844), configuration: {
            let config = WKWebViewConfiguration(); config.websiteDataStore = .nonPersistent(); return config   // nothing kept on disk
        }())
        web.customUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"
        let window = NSWindow(contentRect: web.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = web
        // WebKit runs the page's timers only in a window on screen: far off the visible screens, never captured.
        window.setFrameOrigin(NSPoint(x: -20000, y: -20000)); window.orderFrontRegardless()
        web.load(URLRequest(url: URL(string: "http://127.0.0.1:\(port)/?k=\(key)")!))
        RunLoop.main.run(until: Date().addingTimeInterval(6))
        // The page's first list load can come before the window is on screen: load it once more.
        web.callAsyncJavaScript("lastList = ''; await loadList();", arguments: [:], in: nil, in: .page) { _ in }
        RunLoop.main.run(until: Date().addingTimeInterval(2))
        var image: NSImage?
        let config = WKSnapshotConfiguration(); config.rect = web.bounds
        web.takeSnapshot(with: config) { snapshot, _ in image = snapshot }
        let deadline = Date().addingTimeInterval(10)
        while image == nil && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        guard let image, let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:]) else { throw NSError(domain: "iphone", code: 1) }
        try png.write(to: output.appendingPathComponent("iphone.png"))
    }

    // The menu bar meters with the mark: idle eyes, then the working halo, as an animated GIF.
    static func menuBar() throws {
        let levels: [Double?] = [72, 37, 88]
        let colors: [NSColor] = [Account.Provider.claude, .codex, .gemini].map { NSColor($0.color) }
        let scale: CGFloat = 4, size = NSSize(width: 80, height: 26)
        let url = output.appendingPathComponent("menubar.gif") as CFURL
        let fps = 15.0, seconds = 6.0, count = Int(fps * seconds)
        guard let gif = CGImageDestinationCreateWithURL(url, UTType.gif.identifier as CFString, count, nil) else { return }
        CGImageDestinationSetProperties(gif, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
        for i in 0..<count {
            let t = Double(i) / fps
            // First half idle (looking around), second half working (halo and turning eye).
            let working = t >= seconds / 2
            let frame = MenuMarkFrame.at(working ? t - seconds / 2 + 0.5 : t + 3.8, working: working)
            let icon = meterIcon(levels: levels, mark: true, colors: colors, frame: frame)
            let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale),
                                       bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                       colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            rep.size = size
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
            NSColor(white: 0.12, alpha: 1).setFill()   // a dark menu bar; NSRect(origin: .zero, size: size).fill()
            let drawn = NSSize(width: icon.size.width, height: icon.size.height)
            icon.draw(in: NSRect(x: (size.width - drawn.width) / 2, y: (size.height - drawn.height) / 2, width: drawn.width, height: drawn.height))
            NSGraphicsContext.restoreGraphicsState()
            CGImageDestinationAddImage(gif, rep.cgImage!, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 1 / fps]] as CFDictionary)
        }
        CGImageDestinationFinalize(gif)
    }

    // MARK: - Drawing

    static func settle(_ view: NSView, _ window: NSWindow) {
        for _ in 0..<8 { view.layoutSubtreeIfNeeded(); window.displayIfNeeded(); RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
    }

    static func snap<V: View>(_ view: V, _ name: String) throws {
        let host = NSHostingView(rootView: view.environment(\.colorScheme, .light))
        host.frame.size = host.fittingSize
        let window = KeyWindow(contentRect: NSRect(origin: .zero, size: host.fittingSize), styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = host
        settle(host, window)
        try write(host, name)
        window.contentView = nil
    }

    static func write(_ view: NSView, _ name: String) throws {
        let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
        view.cacheDisplay(in: view.bounds, to: bitmap)
        try bitmap.representation(using: .png, properties: [:])!.write(to: output.appendingPathComponent(name + ".png"))
    }
}

// Controls draw as in the front window (switches and buttons in color, not the gray of a window in the back).
final class KeyWindow: NSWindow {
    override var isKeyWindow: Bool { true }
    override var isMainWindow: Bool { true }
}
