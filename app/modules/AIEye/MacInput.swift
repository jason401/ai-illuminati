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
    @MainActor static func insert(_ text: String, secure: Bool, read: () -> Field,
                                  write: (Write) throws -> Bool?, pause: () async throws -> Void,
                                  keys: (Field, [String]) async throws -> Void) async throws {
        guard !secure else { throw MacControl.HandError(message: L("비밀번호 칸에는 입력할 수 없어요.", "Cannot type into a password field.")) }
        let before = read()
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

    // H3. A web editor may listen to KeyboardEvent.code. Keep the Unicode payload for
    // input sources other than US English. Never synthesize Return, Tab or a shortcut.
    struct Key: Equatable {
        var code: CGKeyCode
        var shift: Bool
    }
    private static let shifted = Dictionary(uniqueKeysWithValues: zip(
        Array("~!@#$%^&*()_+{}|:\"<>?"), Array("\u{60}1234567890-=[]\\;',./")))
    static func key(_ c: Character) -> Key? {
        guard c.isASCII else { return nil }
        let base = shifted[c] ?? c
        guard let code = Hands.keyCodes[base == " " ? "space" : base.lowercased()] else { return nil }
        return Key(code: CGKeyCode(code), shift: c.isUppercase || base != c)
    }

    @MainActor protocol Clipboard {
        associatedtype Snapshot
        var revision: Int { get }
        func save() -> Snapshot?
        func prepare() -> Int
        func write(_ text: String) -> Bool
        func restore(_ snapshot: Snapshot) -> Bool
    }

    @MainActor private struct SystemClipboard: Clipboard {
        let board: NSPasteboard
        var revision: Int { board.changeCount }
        func save() -> [NSPasteboardItem]? {
            guard let items = board.pasteboardItems else { return nil }
            var copies: [NSPasteboardItem] = [], bytes = 0
            for item in items {
                let copy = NSPasteboardItem()
                guard !item.types.isEmpty, !item.types.contains(where: {
                    ["org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType"].contains($0.rawValue)
                }) else { return nil }
                for type in item.types {
                    guard let data = item.data(forType: type), data.count <= 16_777_216 - bytes,
                          copy.setData(data, forType: type) else { return nil }
                    bytes += data.count
                }
                copies.append(copy)
            }
            return copies
        }
        func prepare() -> Int { board.prepareForNewContents(with: .currentHostOnly) }
        func write(_ text: String) -> Bool { board.setString(text, forType: .string) }
        func restore(_ snapshot: [NSPasteboardItem]) -> Bool {
            board.clearContents()
            return snapshot.isEmpty || board.writeObjects(snapshot)
        }
    }

    // No fallback after a paste event, even if cancelled. Don't overwrite a newer user copy.
    @MainActor static func paste<B: Clipboard>(_ text: String, board: B, check: () throws -> Void,
                                              send: () -> Void, pause: () async throws -> Void) async throws -> Bool {
        guard text.count > 120 else { return false }
        let initial = board.revision
        guard let saved = board.save(), board.revision == initial else { return false }
        try check()
        guard board.revision == initial else { return false }
        let failure = MacControl.HandError(message: L("클립보드 변경을 확인할 수 없어요. 다시 시도하지 말고 확인하세요.",
                                                    "Could not verify the clipboard change. Do not retry."))
        let change = board.prepare()
        do {
            guard board.revision == change, board.write(text) else { throw failure }
            try check()
            guard board.revision == change else { throw failure }
            send()
            try await pause()
        } catch {
            if board.revision == change { _ = board.restore(saved) }
            throw error
        }
        if board.revision == change, !board.restore(saved) { throw failure }
        return true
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
        // Web focus can select the original contents without a select-all action.
        let web = MacControl.inWebArea(element)
        if !explicit && web, let range = field(element).selection, range.length > 0 {
            try check()
            let caret = NSRange(location: NSMaxRange(range), length: 0)
            session.posting = true
            guard setRange(caret, on: element), field(element).selection == caret else { throw stale }
        }
        try await insert(text, secure: MacControl.secureFocus(), read: { field(element) }, write: { method in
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
            // Don't turn typing into an unapproved click on a focused button.
            guard ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"].contains(role) else { throw stale }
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
            if session.eyeHands && text.count > 120 {
                try await Hands.shared.waitForQuiet(session)
                try check()
                if try await paste(text, board: SystemClipboard(board: .general), check: check, send: {
                    session.posting = true
                    Hands.press(CGKeyCode(kVK_ANSI_V), flags: .maskCommand)
                }, pause: { try await Task.sleep(nanoseconds: 600_000_000) }) { return }
            }
            let physical = session.eyeHands && web
            for chunk in physical ? text.flatMap({ MacInput.chunks(String($0)) }) : chunks {
                try await Hands.shared.waitForQuiet(session)
                try check()
                session.posting = true
                Hands.unicode(chunk, key: physical ? chunk.first.flatMap(key) : nil)
                try await Task.sleep(nanoseconds: 8_000_000)
            }
        })
    }

}
