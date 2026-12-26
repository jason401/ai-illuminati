import AppKit
import ApplicationServices
import AILocalization

// H5 · josh J9 / Kamil K6. Reading never opens a menu, executes an item or feeds a prompt; only H6 below presses one.
enum MacMenus {
    struct Item<Node> {
        var title: String
        var children: [Node] = []
        var key = ""
        var modifiers = 0
        var mark = ""

        var line: String {
            // AXMenuItemCmdModifiers: shift, option, control, no-command.
            let flags = [(4, "⌃"), (2, "⌥"), (1, "⇧")].map { modifiers & $0.0 != 0 ? $0.1 : "" }.joined()
            let shortcut = key.isEmpty ? "" : " " + flags + (modifiers & 8 == 0 ? "⌘" : "") + key.uppercased()
            return (mark.isEmpty ? "" : "✓ ") + MacControl.clip(title) + shortcut
        }
    }

    static func list<Node>(_ roots: [Node], withinBudget: () -> Bool, read: (Node) -> Item<Node>?) -> [String] {
        var lines: [String] = []
        func walk(_ nodes: [Node], depth: Int) {
            guard depth <= 3 else { return }
            for node in nodes.prefix(60) {
                guard lines.count < 240, withinBudget() else { return }
                guard let item = read(node), !item.title.isEmpty else { continue }
                lines.append(String(repeating: "  ", count: depth - 1) + item.line)
                walk(item.children, depth: depth + 1)
            }
        }
        walk(roots, depth: 1)
        return lines
    }

    @MainActor static func frontMenu() -> [String] {
        guard AXIsProcessTrusted(), let app = NSWorkspace.shared.frontmostApplication,
              EyeHands.allowedApp(app.bundleIdentifier) else { return [] }
        let end = ProcessInfo.processInfo.systemUptime + 0.35
        func ready(_ node: AXUIElement) -> Bool {
            let left = end - ProcessInfo.processInfo.systemUptime
            guard left > 0.001 else { return false }
            AXUIElementSetMessagingTimeout(node, Float(left))
            return true
        }
        func children(_ node: AXUIElement) -> [AXUIElement] {
            var array: CFArray?
            guard ready(node), AXUIElementCopyAttributeValues(node, kAXChildrenAttribute as CFString, 0, 60, &array) == .success
            else { return [] }
            return array as? [AXUIElement] ?? []
        }
        let root = AXUIElementCreateApplication(app.processIdentifier)
        var bar: CFTypeRef?
        guard ready(root), AXUIElementCopyAttributeValue(root, kAXMenuBarAttribute as CFString, &bar) == .success,
              let bar, CFGetTypeID(bar) == AXUIElementGetTypeID() else { return [] }
        let names = ["AXTitle", "AXMenuItemCmdChar", "AXMenuItemCmdModifiers", "AXMenuItemMarkChar", "AXChildren"]
        return list(children(bar as! AXUIElement), withinBudget: { ProcessInfo.processInfo.systemUptime < end }) { node in
            var values: CFArray?
            guard ready(node), AXUIElementCopyMultipleAttributeValues(node, names as CFArray, .init(rawValue: 0), &values) == .success,
                  let parts = values as? [Any], parts.count == names.count, let title = parts[0] as? String else { return nil }
            // AXMenuBarItem / AXMenuItem wrap a submenu in an untitled AXMenu.
            let submenu = (parts[4] as? [AXUIElement])?.first
            return Item(title: title, children: submenu.map(children) ?? [], key: parts[1] as? String ?? "",
                        modifiers: parts[2] as? Int ?? 0, mark: parts[3] as? String ?? "")
        }
    }
}

// H6 · Kamil K6 (ClosedMenus.swift), josh J9 (PilotMenus.find/choose). Press one item of a closed menu by its path with
// AXPress: nothing opens on screen, one press, never a second one to find out.
extension MacMenus {
    struct Entry<Ref> {
        var title: String
        var enabled = true
        var children: [Entry<Ref>] = []
        var ref: Ref
    }

    enum Found: Equatable {
        case item(titles: [String], at: [Int])   // the way from the menu bar, and the indices to it
        case missing(near: [String])             // what the level where it stopped offers
        case several([String])                   // the item's name is not one command
        case submenu([String])
        case disabled([String])
    }

    /// "Export…", "Export..." and " export " are one name.
    static func plain(_ title: String) -> String {
        var text = title.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
        for dots in ["…", "..."] where text.hasSuffix(dots) { text.removeLast(dots.count) }
        return text.trimmingCharacters(in: .whitespaces)
    }

    /// path as ["File", "Export…"], or one text "File > Export…" (also › and ▸).
    static func path(_ value: Any?) -> [String]? {
        let parts: [String]
        if let list = value as? [String] { parts = list }
        else if let text = value as? String { parts = text.components(separatedBy: CharacterSet(charactersIn: ">›▸")) }
        else { return nil }
        let clean = parts.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        return clean.isEmpty || clean.count > 6 ? nil : clean
    }

    /// Each name of the path one exact title in turn. A path that stops early (["Format", "Bold"] for Format › Font › Bold,
    /// or just ["Export…"]) finds its last name among the commands below where it stopped, only when exactly one has it.
    static func locate<Ref>(_ path: [String], in menus: [Entry<Ref>]) -> Found {
        let wanted = path.map(plain).filter { !$0.isEmpty }
        guard let last = wanted.last else { return .missing(near: menus.map(\.title)) }
        var level = menus, at: [Int] = [], titles: [String] = []
        func finish(_ entry: Entry<Ref>, _ titles: [String], _ at: [Int]) -> Found {
            if !entry.children.isEmpty { return .submenu(titles) }
            return entry.enabled ? .item(titles: titles, at: at) : .disabled(titles)
        }
        for (index, name) in wanted.enumerated() {
            let hits = level.indices.filter { plain(level[$0].title) == name }
            if hits.count > 1 { return .several(titles + [level[hits[0]].title]) }
            guard let i = hits.first else { break }
            at.append(i); titles.append(level[i].title)
            if index == wanted.count - 1 { return finish(level[i], titles, at) }
            level = level[i].children
        }
        var leaves: [(Entry<Ref>, [String], [Int])] = []
        func collect(_ entries: [Entry<Ref>], _ titles: [String], _ at: [Int]) {
            for (i, entry) in entries.enumerated() {
                if entry.children.isEmpty {
                    if plain(entry.title) == last { leaves.append((entry, titles + [entry.title], at + [i])) }
                } else { collect(entry.children, titles + [entry.title], at + [i]) }
            }
        }
        collect(level, titles, at)
        if leaves.count > 1 { return .several(leaves[0].1) }
        guard let hit = leaves.first else { return .missing(near: Array(level.map(\.title).prefix(40))) }
        return finish(hit.0, hit.1, hit.2)
    }

    // Commands hard to undo besides card ④'s words: quitting, emptying, logging out, reverting.
    static let riskyMenuWords: Set<String> = ["quit", "erase", "revert", "restart"]
    static let riskyMenuPhrases = ["empty trash", "empty bin", "log out", "shut down", "force quit", "종료", "로그아웃", "재시동",
                                   "재시작", "비우기", "복귀"]
    /// The item's name when pressing it is hard to undo, else nil.
    static func risky(_ titles: [String]) -> String? {
        guard let item = titles.last else { return nil }
        if MacControl.risky(item) != nil { return item }
        let lower = item.lowercased()
        if lower.split(whereSeparator: { !$0.isLetter }).contains(where: { riskyMenuWords.contains(String($0)) }) { return item }
        return riskyMenuPhrases.contains(where: lower.contains) ? item : nil
    }

    /// The front app's whole menu bar with its elements, the Apple menu left out (it is the system's). nil when it cannot be
    /// read in time: with a part missing, a name could look like one command when it is not.
    @MainActor static func commands(_ app: NSRunningApplication, budget: TimeInterval = 1.0) -> [Entry<AXUIElement>]? {
        let end = ProcessInfo.processInfo.systemUptime + budget
        var late = false
        func ready(_ node: AXUIElement) -> Bool {
            let left = end - ProcessInfo.processInfo.systemUptime
            guard left > 0.001 else { late = true; return false }
            AXUIElementSetMessagingTimeout(node, Float(min(left, 0.5)))
            return true
        }
        let names = [kAXTitleAttribute, kAXEnabledAttribute, kAXChildrenAttribute] as [String]
        func entries(_ menu: AXUIElement, depth: Int) -> [Entry<AXUIElement>] {
            guard depth < 5, ready(menu), let items = MacControl.ax(menu, kAXChildrenAttribute) as? [AXUIElement] else { return [] }
            // Longer menus (history, bookmarks) are somebody's data, not commands.
            guard items.count <= 60 else { return [] }
            return items.compactMap { node in
                var values: CFArray?
                guard ready(node), AXUIElementCopyMultipleAttributeValues(node, names as CFArray, .init(rawValue: 0), &values) == .success,
                      let parts = values as? [Any], parts.count == names.count, let title = parts[0] as? String, !title.isEmpty else { return nil }
                let submenu = (parts[2] as? [AXUIElement])?.first
                return Entry(title: title, enabled: parts[1] as? Bool ?? true,
                             children: submenu.map { entries($0, depth: depth + 1) } ?? [], ref: node)
            }
        }
        let root = AXUIElementCreateApplication(app.processIdentifier)
        guard ready(root), let bar = MacControl.related(root, kAXMenuBarAttribute),
              let tops = MacControl.ax(bar, kAXChildrenAttribute) as? [AXUIElement] else { return nil }
        let menus: [Entry<AXUIElement>] = tops.dropFirst().compactMap { top in
            guard ready(top), let title = MacControl.ax(top, kAXTitleAttribute) as? String, !title.isEmpty,
                  let menu = (MacControl.ax(top, kAXChildrenAttribute) as? [AXUIElement])?.first else { return nil }
            return Entry(title: title, children: entries(menu, depth: 1), ref: top)
        }
        return late ? nil : menus
    }

    static func element<Ref>(_ at: [Int], in menus: [Entry<Ref>]) -> Ref? {
        var level = menus, ref: Ref?
        for i in at {
            guard level.indices.contains(i) else { return nil }
            ref = level[i].ref
            level = level[i].children
        }
        return ref
    }

    /// perform("mac_menu", ["path": ["File", "Export…"]]): the item pressed once, after a card when it is hard to undo.
    @MainActor static func press(_ arguments: [String: Any], _ session: MacControl.Session) async throws -> [String: Any] {
        guard let path = path(arguments["path"]) else {
            throw MacControl.HandError(message: L("path는 메뉴 이름 목록이에요. 예: [\"File\", \"Export…\"]", "path is a list of menu names, e.g. [\"File\", \"Export…\"]."))
        }
        let front = NSWorkspace.shared.frontmostApplication
        guard let app = front, EyeHands.allowedApp(app.bundleIdentifier) else {
            throw MacControl.HandError(message: L("메뉴를 누를 앱이 앞에 없어요.", "No app in front whose menu could be pressed."))
        }
        func find() throws -> (AXUIElement, [String]) {
            guard let menus = commands(app) else {
                throw MacControl.HandError(message: L("이 앱의 메뉴를 제시간에 읽지 못했어요. 단축키나 클릭을 쓰세요.", "Could not read this app's menus in time. Use a shortcut or a click."))
            }
            let wanted = path.joined(separator: " › ")
            switch locate(path, in: menus) {
            case .item(let titles, let at):
                guard let item = MacMenus.element(at, in: menus) else { throw MacControl.HandError(message: EyeRecovery.targetChanged) }
                return (item, titles)
            case .missing(let near):
                throw MacControl.HandError(message: L("메뉴에 '\(wanted)'이(가) 없어요. 있는 것: ", "There is no '\(wanted)' in the menus. There is: ")
                                           + near.prefix(30).map(MacControl.clip).joined(separator: ", "))
            case .several(let first):
                throw MacControl.HandError(message: L("'\(wanted)' 항목이 여럿이에요. 전체 경로를 주세요(예: ", "Several items are called '\(wanted)'. Give the whole path (e.g. ")
                                           + first.joined(separator: " › ") + ").")
            case .submenu(let titles):
                throw MacControl.HandError(message: L("'\(titles.joined(separator: " › "))'은(는) 하위 메뉴예요. 그 안의 항목까지 주세요.", "'\(titles.joined(separator: " › "))' is a submenu. Name an item in it."))
            case .disabled(let titles):
                throw MacControl.HandError(message: L("'\(titles.joined(separator: " › "))'은(는) 지금 흐리게 꺼져 있어요. 그 일을 할 창 부분을 먼저 클릭하세요.", "'\(titles.joined(separator: " › "))' is greyed out now. Click the part of the window it is for first."))
            }
        }
        let (_, titles) = try find()
        let action = L("메뉴", "Menu") + " " + titles.map(MacControl.clip).joined(separator: " › ")
        let say = session.speaker
        let target = try await MacControl.permit(session, capability: .input, action: action,
                                                 verb: { L(MacControl.subject(say) + " \($0)의 메뉴를 누르려고 해요", "\(say) wants to choose a menu item in \($0)") },
                                                 detail: "", typing: false, risky: risky(titles),
                                                 resolve: { MacControl.target(NSWorkspace.shared.frontmostApplication) })
        try Hands.shared.check(session)
        // The card may have taken a while: the same app in front and the same command, read again.
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier else {
            throw MacControl.HandError(message: EyeRecovery.targetChanged)
        }
        let (element, now) = try find()
        guard now == titles else { throw MacControl.HandError(message: EyeRecovery.targetChanged) }
        AXUIElementSetMessagingTimeout(element, 1)
        switch AXUIElementPerformAction(element, kAXPressAction as CFString) {
        // An app that opens a dialog answers only once it closes.
        case .success, .cannotComplete: break
        default:
            throw MacControl.HandError(message: L("메뉴 누르기 결과를 확인할 수 없어요. 다시 시도하지 말고 화면을 확인하세요.", "Could not confirm the menu press. Do not retry; look at the screen."))
        }
        session.note(action + " · " + target.name)
        return MacControl.done(action + " · " + target.name)
    }
}
