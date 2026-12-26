import AppKit
import ApplicationServices
import AILocalization

// H5 lists closed menus. H6 resolves the full, unclipped path independently for a single AXPress.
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

    static func resolve<Node>(_ path: [String], roots: [Node], read: (Node) -> Item<Node>?) -> (Node, Item<Node>)? {
        guard (2...5).contains(path.count) else { return nil }
        var nodes = roots
        for (index, title) in path.enumerated() {
            guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  title.rangeOfCharacter(from: .controlCharacters) == nil, nodes.count <= 60 else { return nil }
            var match: (Node, Item<Node>)?
            for node in nodes {
                guard let item = read(node) else { return nil }  // an unread sibling could be a duplicate
                if item.title == title {
                    guard match == nil else { return nil }
                    match = (node, item)
                }
            }
            guard let match else { return nil }
            if index == path.count - 1 { return match.1.children.isEmpty ? match : nil }
            nodes = match.1.children
        }
        return nil
    }

    static func risk<Node>(_ path: [String], item: Item<Node>) -> String? {
        if let word = path.compactMap(MacControl.risky).first { return word }
        let key = ["\u{7f}": "delete", "\u{8}": "delete", "\r": "return", "\u{1b}": "esc"][item.key] ?? item.key
        let shortcut = (item.modifiers & 8 == 0 ? "cmd+" : "") + (item.modifiers & 1 != 0 ? "shift+" : "")
            + (item.modifiers & 2 != 0 ? "opt+" : "") + key
        return MacControl.riskyKeys(shortcut) ? item.title : nil
    }

    struct Command {
        let node: AXUIElement
        let info: Item<AXUIElement>
    }

    @MainActor static func find(_ path: [String], in app: NSRunningApplication) -> Command? {
        let end = ProcessInfo.processInfo.systemUptime + 0.35
        func ready(_ node: AXUIElement) -> Bool {
            let left = end - ProcessInfo.processInfo.systemUptime
            guard left > 0.001 else { return false }
            AXUIElementSetMessagingTimeout(node, Float(left))
            return true
        }
        func children(_ node: AXUIElement) -> [AXUIElement]? {
            var array: CFArray?
            guard ready(node), AXUIElementCopyAttributeValues(node, kAXChildrenAttribute as CFString, 0, 61, &array) == .success
            else { return nil }
            return array as? [AXUIElement]
        }
        let root = AXUIElementCreateApplication(app.processIdentifier)
        guard ready(root), let bar = MacControl.related(root, kAXMenuBarAttribute), let roots = children(bar) else { return nil }
        let names = ["AXTitle", "AXMenuItemCmdChar", "AXMenuItemCmdModifiers", "AXChildren", "AXRole"]
        let found = resolve(path, roots: roots) { node -> Item<AXUIElement>? in
            var values: CFArray?
            guard ready(node), AXUIElementCopyMultipleAttributeValues(node, names as CFArray, .init(rawValue: 0), &values) == .success,
                  let parts = values as? [Any], parts.count == names.count,
                  let role = parts[4] as? String, ["AXMenuItem", "AXMenuBarItem"].contains(role) else { return nil }
            let title = parts[0] as? String ?? ""  // separator
            var items: [AXUIElement] = []
            if path.contains(title), let menus = parts[3] as? [AXUIElement], !menus.isEmpty {
                guard menus.count == 1, let nested = children(menus[0]), !nested.isEmpty else { return nil }
                items = nested
            }
            return Item(title: title, children: items, key: parts[1] as? String ?? "", modifiers: parts[2] as? Int ?? 0)
        }
        guard let (node, info) = found, ready(node), MacControl.ax(node, kAXEnabledAttribute) as? Bool == true,
              MacControl.ax(node, kAXRoleAttribute) as? String == "AXMenuItem" else { return nil }
        return Command(node: node, info: info)
    }

    @MainActor static func press(_ item: Command, path: [String], in app: NSRunningApplication, session: MacControl.Session) throws {
        guard let now = find(path, in: app), CFEqual(item.node, now.node), item.info.key == now.info.key,
              item.info.modifiers == now.info.modifiers, !MacControl.secureFocus(),
              NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier else {
            throw MacControl.HandError(message: EyeRecovery.targetChanged)
        }
        try Hands.shared.check(session)
        guard AXUIElementPerformAction(now.node, kAXPressAction as CFString) == .success else {
            throw MacControl.HandError(message: L("메뉴 실행 결과를 확인할 수 없어요. 다시 시도하지 말고 화면을 확인하세요.",
                                               "Could not confirm the menu action. Do not retry."))
        }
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
