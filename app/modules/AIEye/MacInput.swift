import AppKit
import ApplicationServices
import Carbon.HIToolbox
import AILocalization

// H2 · Kamil K8. Keep the full field local. Neither the text nor the selection goes to logs/cards.
enum MacInput {
    struct Field: Equatable {
        var value: String?
        var selection: NSRange?

        var replaceable: Bool {
            guard let value else { return false }
            return value.isEmpty || selection == NSRange(location: 0, length: value.utf16.count)
        }
        func replacing(with text: String) -> String? {
            guard let value, let selection, let range = Range(selection, in: value) else { return nil }
            return value.replacingCharacters(in: range, with: text)
        }
    }

    // Keep graphemes intact within the event's UTF-16 budget. Only an oversized
    // grapheme (e.g. many combining marks) needs splitting at scalar boundaries.
    static func chunks(_ text: String) -> [String] {
        var chunks: [String] = [], current = ""
        for character in text {
            let part = String(character)
            if !current.isEmpty && current.utf16.count + part.utf16.count > 20 {
                chunks.append(current)
                current = ""
            }
            for scalar in part.unicodeScalars {
                if current.utf16.count + scalar.utf16.count > 20 {
                    chunks.append(current)
                    current = ""
                }
                current.unicodeScalars.append(scalar)
            }
        }
        if !current.isEmpty { chunks.append(current) }
        return chunks
    }

    enum Write { case selected, value }
    /// axWrites false (H3): the field ignores AX writes as it ignores Unicode events, so only keys go; nothing was written
    /// that could not be read back.
    @MainActor static func insert(_ text: String, secure: Bool, axWrites: Bool = true, read: () -> Field,
                                  write: (Write) throws -> Bool?, pause: () async throws -> Void,
                                  keys: (Field, [String]) async throws -> Void) async throws {
        guard !secure else { throw MacControl.HandError(message: L("비밀번호 칸에는 입력할 수 없어요.", "Cannot type into a password field.")) }
        let before = read()
        guard axWrites else { return try await keys(before, chunks(text)) }
        let changed = MacControl.HandError(message: L("입력 결과를 확인할 수 없어요. 다시 시도하지 말고 입력칸을 확인하세요.", "Could not verify the edit. Do not retry."))
        func confirmed(_ method: Write, expected: String?) async throws -> Bool {
            // nil: the field does not take it, nothing was sent. A timeout can arrive even after a successful edit.
            guard let accepted = try write(method) else { return false }
            for _ in 0..<4 {
                try await pause()
                let now = read()
                if let expected, now.value == expected, accepted || now.value != before.value { return true }
                if now.value != before.value {
                    if expected == nil, let value = now.value, value.contains(text) { return true }
                    throw changed
                }
            }
            // Sent, but the field cannot be read back: it may have taken it, so never type over it.
            guard before.value != nil else { throw changed }
            return false
        }
        if try await confirmed(.selected, expected: before.replacing(with: text)) { return }
        guard read() == before else { throw changed }
        if before.replaceable, try await confirmed(.value, expected: text) { return }
        guard read() == before else { throw changed }
        try await keys(before, chunks(text))
    }

    static func field(_ element: AXUIElement) -> Field {
        var range: NSRange?
        if let ref = MacControl.ax(element, kAXSelectedTextRangeAttribute), CFGetTypeID(ref) == AXValueGetTypeID() {
            var raw = CFRange()
            if AXValueGetValue(ref as! AXValue, .cfRange, &raw), raw.location >= 0, raw.length >= 0,
               raw.location < Int.max - raw.length { range = NSRange(location: raw.location, length: raw.length) }
        }
        return Field(value: MacControl.ax(element, kAXValueAttribute) as? String, selection: range)
    }

    static func setRange(_ range: NSRange, on element: AXUIElement) -> Bool {
        var raw = CFRange(location: range.location, length: range.length)
        guard let value = AXValueCreate(.cfRange, &raw) else { return false }
        return AXUIElementSetAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, value) == .success
    }

    @MainActor static func type(_ text: String, _ session: MacControl.Session) async throws {
        let stale = MacControl.HandError(message: EyeRecovery.targetChanged)
        guard let focus = EyeHands.target(nil), focus.enabled != false else { throw stale }
        let element = focus.element
        func check() throws {
            try Task.checkCancellation()
            try Hands.shared.check(session)
            guard !MacControl.secureFocus(), focus.pid == NSWorkspace.shared.frontmostApplication?.processIdentifier,
                  focus.matches(EyeHands.target(nil)) else { throw stale }
        }
        try check()
        let role = MacControl.ax(element, kAXRoleAttribute) as? String ?? ""
        let subrole = MacControl.ax(element, kAXSubroleAttribute) as? String
        guard role != "AXSecureTextField", subrole != "AXSecureTextField" else { throw stale }
        let explicit = session.selectedField.map { CFEqual($0, element) } == true
        session.selectedField = nil
        defer { session.posting = false }
        let web = MacControl.inWebArea(element)
        let editable = web && MacControl.ax(element, "AXEditableAncestor") != nil
        let real = session.realKeys && wantsRealKeys(bundle: NSWorkspace.shared.frontmostApplication?.bundleIdentifier,
                                                     url: web ? MacControl.webURL(element) : nil, role: role, editable: editable)
        // Web focus can select the original contents without a select-all action.
        if !explicit && web, let range = field(element).selection, range.length > 0 {
            try check()
            let caret = NSRange(location: NSMaxRange(range), length: 0)
            session.posting = true
            guard setRange(caret, on: element), field(element).selection == caret else { throw stale }
        }
        try await insert(text, secure: MacControl.secureFocus(), axWrites: !real, read: { field(element) }, write: { method in
            try check()
            let key = method == .selected ? kAXSelectedTextAttribute : kAXValueAttribute
            var writable: DarwinBoolean = false
            guard AXUIElementIsAttributeSettable(element, key as CFString, &writable) == .success, writable.boolValue else { return nil }
            session.posting = true
            return AXUIElementSetAttributeValue(element, key as CFString, text as CFString) == .success
        }, pause: {
            try await Task.sleep(nanoseconds: 40_000_000)
            try check()
        }, keys: { old, chunks in
            // Don't turn typing into an unapproved click on a focused button. A page's own editor (contenteditable) is
            // no text control but takes real keys.
            guard textRoles.contains(role) || (real && editable) else { throw stale }
            // A click moves the caret: only when the selection can be put back afterwards. An unreadable selection
            // types where the focused field's caret already is, as the plain typing did.
            if let range = old.selection {
                guard let box = MacControl.frame(element), !box.isEmpty else { throw stale }
                let point = CGPoint(x: box.midX, y: box.midY)
                try check()
                try MacControl.requireUncovered(point, in: session, expected: element)
                guard MacControl.hits(element, at: point), field(element) == old else { throw stale }
                session.posting = true
                Hands.click(point, right: false, count: 1)
                try await Task.sleep(nanoseconds: 40_000_000)
                try check()
                let afterClick = field(element)
                guard afterClick.value == old.value else { throw stale }
                if range != afterClick.selection {
                    guard setRange(range, on: element), field(element).selection == range else { throw stale }
                }
            }
            var how = MacInput.keys(text, real: real)
            if how == .paste {
                try await Hands.shared.waitForQuiet(session)
                try check()
                // Right before the board is saved, after the wait: a password copied meanwhile counts too.
                how = MacInput.keys(text, real: real, secretOnBoard: Board.holdsSecret())
            }
            switch how {
            case .unicode:
                for chunk in chunks {
                    try await Hands.shared.waitForQuiet(session)
                    try check()
                    Hands.unicode(chunk)
                    try await Task.sleep(nanoseconds: 8_000_000)
                }
            case .real:
                for stroke in strokes(text, map: typingMap()) {
                    try await Hands.shared.waitForQuiet(session)
                    try check()
                    session.posting = true
                    Hands.stroke(stroke)
                    try await Task.sleep(nanoseconds: UInt64(max(0.008, session.typeInterval) * 1_000_000_000))
                }
            case .paste:
                session.posting = true
                try paste(text, board: .general, press: {
                    try check()
                    Hands.press(CGKeyCode(kVK_ANSI_V), flags: .maskCommand)
                })
                try await Task.sleep(nanoseconds: 120_000_000)
            }
        })
    }

    // MARK: H3 · josh PilotInput.swift:310-375. Web editors that read key codes, not Unicode events or AX writes.

    static let textRoles: Set<String> = ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"]
    static let realKeyApps: Set<String> = ["notion.id", "com.figma.Desktop"]
    static let realKeyHosts = ["docs.google.com", "sheets.google.com", "slides.google.com", "notion.so", "notion.site",
                               "coda.io", "airtable.com", "figma.com", "canva.com", "officeapps.live.com"]

    /// By the front app, the page's address, or a page editor that is no text control (a contenteditable canvas).
    static func wantsRealKeys(bundle: String?, url: String?, role: String, editable: Bool) -> Bool {
        if let bundle, realKeyApps.contains(bundle) { return true }
        if let host = url.flatMap({ URL(string: $0)?.host?.lowercased() }),
           realKeyHosts.contains(where: { host == $0 || host.hasSuffix("." + $0) }) { return true }
        return editable && !textRoles.contains(role)
    }

    enum Keys: Equatable { case unicode, real, paste }
    static let longestTyped = 120
    /// Long text is pasted. Tabs are typed (they move between cells) and so is text that ends by pressing Return.
    /// A password manager's item on the pasteboard is never taken off and put back (the copy put back is no longer the
    /// manager's, so its timed clearing may skip it): long text is typed then.
    static func keys(_ text: String, real: Bool, secretOnBoard: Bool = false) -> Keys {
        guard real else { return .unicode }
        let ends = text.hasSuffix("\n") || text.hasSuffix("\r")
        return text.count > longestTyped && !text.contains("\t") && !ends && !secretOnBoard ? .paste : .real
    }

    enum Stroke: Equatable { case key(CGKeyCode, CGEventFlags, String), unicode(String), returnKey, tab }
    /// One real key press per character, with Shift/Option where the layout needs them; what the layout cannot type
    /// (emoji, other scripts) as one Unicode character.
    static func strokes(_ text: String, map: [Character: (code: Int, flags: CGEventFlags)]) -> [Stroke] {
        text.map { character in
            switch character {
            case "\n", "\r", "\r\n": return .returnKey
            case "\t": return .tab
            default:
                guard let key = map[character] else { return .unicode(String(character)) }
                return .key(CGKeyCode(key.code), key.flags, String(character))
            }
        }
    }

    /// Carbon's modifier state of UCKeyTranslate (modifiers >> 8) as the flags the key event carries.
    static func layoutFlags(_ state: UInt32) -> CGEventFlags {
        var flags: CGEventFlags = []
        if state & UInt32((shiftKey >> 8) & 0xFF) != 0 { flags.insert(.maskShift) }
        if state & UInt32((optionKey >> 8) & 0xFF) != 0 { flags.insert(.maskAlternate) }
        return flags
    }

    @MainActor private static var typing: (id: String, map: [Character: (code: Int, flags: CGEventFlags)])?
    /// Every character the current keyboard layout types with one key, and its modifiers ("A" → A with Shift on US).
    @MainActor static func typingMap() -> [Character: (code: Int, flags: CGEventFlags)] {
        var map: [Character: (code: Int, flags: CGEventFlags)] = [" ": (kVK_Space, [])]
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let idPointer = TISGetInputSourceProperty(source, kTISPropertyInputSourceID),
              let layoutPointer = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return map }
        let id = Unmanaged<CFString>.fromOpaque(idPointer).takeUnretainedValue() as String
        if let typing, typing.id == id { return typing.map }
        let data = Unmanaged<CFData>.fromOpaque(layoutPointer).takeUnretainedValue() as Data
        let states: [UInt32] = [0, UInt32((shiftKey >> 8) & 0xFF), UInt32((optionKey >> 8) & 0xFF), UInt32(((shiftKey | optionKey) >> 8) & 0xFF)]
        let skipped: Set<Int> = [kVK_Return, kVK_Tab, kVK_Space, kVK_Delete, kVK_Escape, kVK_ForwardDelete, kVK_ANSI_KeypadEnter]
        data.withUnsafeBytes { raw in
            guard let layout = raw.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else { return }
            for state in states {
                for code in 0..<128 where !skipped.contains(code) {
                    var dead: UInt32 = 0, length = 0
                    var chars = [UniChar](repeating: 0, count: 4)
                    guard UCKeyTranslate(layout, UInt16(code), UInt16(kUCKeyActionDown), state, UInt32(LMGetKbdType()),
                                         OptionBits(kUCKeyTranslateNoDeadKeysBit), &dead, chars.count, &length, &chars) == noErr,
                          length == 1, dead == 0, let scalar = UnicodeScalar(chars[0]), scalar.value >= 0x20, scalar.value != 0x7F else { continue }
                    // The simplest way first; keypad keys come later in the code order.
                    if map[Character(scalar)] == nil { map[Character(scalar)] = (code, layoutFlags(state)) }
                }
            }
        }
        typing = (id, map)
        return map
    }

    /// The pasteboard as the paste needs it; tests pass a fake one (the real pasteboard is never touched there).
    struct Board {
        var count: () -> Int
        var save: () -> [[String: Data]]
        /// Puts the text on and returns the change count after it.
        var put: (String) -> Int
        var restore: ([[String: Data]]) -> Void

        /// nspasteboard.org's mark for a password copied from a password manager.
        static let secretType = "org.nspasteboard.ConcealedType"
        @MainActor static func holdsSecret(_ board: NSPasteboard = .general) -> Bool {
            board.types?.contains { $0.rawValue == secretType } == true
        }

        @MainActor static var general: Board {
            let board = NSPasteboard.general
            return Board(count: { board.changeCount }, save: {
                (board.pasteboardItems ?? []).map { item in
                    var copy: [String: Data] = [:]
                    for type in item.types { if let data = item.data(forType: type) { copy[type.rawValue] = data } }
                    return copy
                }
            }, put: { text in
                board.clearContents()
                board.setString(text, forType: .string)
                // Spreadsheets read tab-separated text as cells; clipboard managers skip a transient item.
                if text.contains("\t") { board.setString(text, forType: .init("public.utf8-tab-separated-values-text")) }
                board.setData(Data(), forType: .init("org.nspasteboard.TransientType"))
                return board.changeCount
            }, restore: { saved in
                board.clearContents()
                let items = saved.map { entries -> NSPasteboardItem in
                    let item = NSPasteboardItem()
                    for (type, data) in entries { item.setData(data, forType: .init(type)) }
                    return item
                }
                if !items.isEmpty { board.writeObjects(items) }
            })
        }
    }

    static let restoreDelay: TimeInterval = 0.6
    /// The user's contents come back only if nobody (the user, another app) has put something on since our paste.
    static func restores(now: Int, ours: Int) -> Bool { now == ours }

    /// ⌘V with the text, then the user's pasteboard back about 600 ms later (the target reads it after the key).
    @MainActor static func paste(_ text: String, board: Board, press: () throws -> Void,
                                 later: (TimeInterval, @escaping @MainActor () -> Void) -> Void = { delay, work in
                                     Task { @MainActor in
                                         try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                                         work()
                                     }
                                 }) throws {
        let saved = board.save()
        let ours = board.put(text)
        do { try press() } catch {
            if restores(now: board.count(), ours: ours) { board.restore(saved) }
            throw error
        }
        later(restoreDelay) { if restores(now: board.count(), ours: ours) { board.restore(saved) } }
    }
}
