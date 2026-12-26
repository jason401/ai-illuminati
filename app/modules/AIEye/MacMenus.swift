import AppKit
import ApplicationServices

// H5 · josh J9 / Kamil K6. Read only. Never open a menu, execute an item or feed a prompt.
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
