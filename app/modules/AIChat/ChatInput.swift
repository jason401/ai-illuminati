import Cocoa
import SwiftUI
import AILocalization

// Native editor: Return handling stays with the editor, including Korean IME composition.
final class ChatInputTextView: NSTextView {
    var onSend: (() -> Void)?
    var onKey: ((NSEvent, NSTextView) -> Bool)?   // the @ list: numbers, arrows, Return, Esc, ⌫ on a picked name
    var onPasteImages: ((NSPasteboard) -> Bool)?
    var wantsFocus = false   // asked for the typing before it was in a window

    func takeFocus() {
        guard let window else { wantsFocus = true; return }
        wantsFocus = false
        window.makeFirstResponder(self)
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if wantsFocus { takeFocus() }
    }

    private func hasDraggedImage(_ sender: NSDraggingInfo) -> Bool {
        let board = sender.draggingPasteboard
        return board.types?.contains(.png) == true || board.types?.contains(.tiff) == true || board.types?.contains(.fileURL) == true
    }
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        hasDraggedImage(sender) ? .copy : super.draggingEntered(sender)
    }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        hasDraggedImage(sender) ? .copy : super.draggingUpdated(sender)
    }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        if onPasteImages?(sender.draggingPasteboard) == true { return true }
        return super.performDragOperation(sender)
    }

    override func paste(_ sender: Any?) {
        if onPasteImages?(NSPasteboard.general) == true { return }
        super.paste(sender)
    }

    // A plain-text view does not read PNG/TIFF, so AppKit greys out Paste for a lone screenshot and paste(_:)
    // never runs. Turn it on only for the image types paste(_:) attaches; types only, no data(forType:), since
    // menus validate often and reading can pull a large image, a lazy promise or a Universal Clipboard download.
    func canPasteImages(_ item: NSValidatedUserInterfaceItem, from board: NSPasteboard = .general) -> Bool {
        item.action == #selector(paste(_:)) && isEditable && onPasteImages != nil
            && board.availableType(from: [.png, .tiff]) != nil
    }
    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        canPasteImages(item) || super.validateUserInterfaceItem(item)
    }
    override func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        canPasteImages(menuItem) || super.validateMenuItem(menuItem)
    }

    // Like chat apps: Return sends, Shift+Return (or Option+Return) starts a new line; ⌘Return also
    // sends. While Korean (or other) text is still being composed, Return only finishes the character.
    override func keyDown(with event: NSEvent) {
        if !hasMarkedText(), onKey?(event, self) == true { return }
        if (event.keyCode == 36 || event.keyCode == 76) && !hasMarkedText() {
            let flags = event.modifierFlags
            if flags.contains(.shift) || flags.contains(.option) {
                insertText("\n", replacementRange: selectedRange())
            } else {
                onSend?()
            }
            return
        }
        super.keyDown(with: event)
    }
}

struct MultilineInput: NSViewRepresentable {
    @Binding var text: String
    @Binding var height: CGFloat
    var onSend: () -> Void
    var onPasteImages: (NSPasteboard) -> Bool
    var onKey: ((NSEvent, NSTextView) -> Bool)? = nil
    var onTextChange: ((NSTextView) -> Void)? = nil
    var focusRequest = 0   // a new value (or a new box) takes the typing, so no click is needed

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.drawsBackground = false
        let editor = ChatInputTextView()
        editor.registerForDraggedTypes([.fileURL, .png, .tiff, .string])
        editor.isRichText = false
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.font = .systemFont(ofSize: 14)
        editor.drawsBackground = false
        editor.textContainerInset = NSSize(width: 0, height: 2)
        editor.isVerticallyResizable = true
        editor.isHorizontallyResizable = false
        editor.autoresizingMask = [.width]
        editor.textContainer?.widthTracksTextView = true
        editor.textContainer?.containerSize = NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude)
        editor.delegate = context.coordinator
        editor.onSend = onSend
        editor.onPasteImages = onPasteImages
        editor.onKey = onKey
        editor.string = text
        editor.setAccessibilityLabel(L("질문 입력", "Message"))
        scroll.documentView = editor
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let editor = scroll.documentView as? ChatInputTextView else { return }
        editor.onSend = onSend
        editor.onPasteImages = onPasteImages
        editor.onKey = onKey
        editor.setAccessibilityLabel(L("질문 입력", "Message"))
        if editor.string != text && !editor.hasMarkedText() { editor.string = text; onTextChange?(editor) }
        context.coordinator.measure(editor)
        if context.coordinator.focused != focusRequest {
            context.coordinator.focused = focusRequest
            DispatchQueue.main.async { editor.takeFocus() }
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: MultilineInput
        var focused: Int?
        init(_ parent: MultilineInput) { self.parent = parent }
        func textDidChange(_ notification: Notification) {
            guard let editor = notification.object as? NSTextView else { return }
            parent.text = editor.string
            parent.onTextChange?(editor)
            measure(editor)
        }
        // Grows with the text from one line (at least 40 pt, like the desktop apps) up to about 8 lines.
        func measure(_ editor: NSTextView) {
            guard let layout = editor.layoutManager, let container = editor.textContainer else { return }
            layout.ensureLayout(for: container)
            let lineHeight = layout.defaultLineHeight(for: editor.font ?? .systemFont(ofSize: 14))
            let textHeight = max(lineHeight, ceil(layout.usedRect(for: container).height))
            let measured = min(180, max(40, textHeight + 4))
            DispatchQueue.main.async { [weak self] in
                guard let self, abs(self.parent.height - measured) > 1 else { return }
                self.parent.height = measured
            }
        }
    }
}
