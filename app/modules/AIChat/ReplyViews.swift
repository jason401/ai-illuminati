import Combine
import SwiftUI
import AIChatRecords
import AILocalization

struct QuoteBar: View {
    let title: String
    let text: String
    var fill = false
    var jump: (() -> Void)?
    var cancel: (() -> Void)?

    var body: some View {
        HStack(spacing: 6) {
            Button { jump?() } label: {
                HStack(spacing: 6) {
                    Image(systemName: "arrowshape.turn.up.left")
                    Text(title).fontWeight(.medium).layoutPriority(1)
                    Text(text).foregroundColor(.primary)
                    if fill || cancel != nil { Spacer(minLength: 0) }
                    if jump != nil && cancel == nil { Image(systemName: "chevron.up") }
                }
                .lineLimit(1).contentShape(Rectangle())
            }
            .buttonStyle(.plain).disabled(jump == nil)
            if let cancel {
                Button(action: cancel) { Image(systemName: "xmark.circle.fill").font(.system(size: 16)) }
                    .buttonStyle(.plain).foregroundColor(.secondary).accessibilityLabel(L("답장 취소", "Cancel reply"))
            }
        }
        .font(.system(size: 13)).foregroundColor(.blue)
        .padding(.vertical, 7).padding(.horizontal, 10)
        .background(Color.blue.opacity(0.12))
        .overlay(alignment: .leading) { Color.blue.frame(width: 3) }
        .clipShape(RoundedRectangle(cornerRadius: 6)).help(text)
    }
}

private final class QuoteFold: ObservableObject { @Published var open = false }

struct AnswerQuotes: View {
    let lines: [QuoteLine]
    let discussion: Discussion
    let turn: UUID
    @StateObject private var fold = QuoteFold()

    var body: some View {
        if !lines.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(lines.prefix(fold.open ? lines.count : 2)) { line in
                    QuoteBar(title: line.title, text: line.text, fill: true, jump: line.turn == nil ? nil : {
                        discussion.visit(line, from: turn, part: "final")
                    })
                }
                if lines.count > 2 {
                    Button(fold.open ? L("접기", "Collapse") : L("외 \(lines.count - 2)개", "\(lines.count - 2) more")) { fold.open.toggle() }
                        .buttonStyle(.link).font(.caption)
                }
            }
        }
    }
}

struct ReplyLocation: Equatable {
    let turn: UUID
    let key: String
    var composing = false
}

struct ReplyAction {
    let source: AnswerSource
    let perform: (String?) -> Void
    var label: String { source.part == "digest" ? L("요약에 답장", "Reply to summary") : L("답장", "Reply") }
}

private struct ReplyKey: EnvironmentKey { static let defaultValue: ReplyAction? = nil }
private struct ReplyVisible: EnvironmentKey { static let defaultValue = false }
private struct ReplyHighlight: EnvironmentKey { static let defaultValue: String? = nil }
extension EnvironmentValues {
    var replyAction: ReplyAction? {
        get { self[ReplyKey.self] }
        set { self[ReplyKey.self] = newValue }
    }
    var replyHighlight: String? {
        get { self[ReplyHighlight.self] }
        set { self[ReplyHighlight.self] = newValue }
    }
    fileprivate var replyVisible: Bool {
        get { self[ReplyVisible.self] }
        set { self[ReplyVisible.self] = newValue }
    }
}

// The answer and Reply button use SwiftUI focus, but selected answer text handles ⌘⇧R in AppKit.
enum ReplyFocus {
    static let cleared = PassthroughSubject<UUID, Never>()

    static func release(in room: UUID) {
        if let text = NSApp?.keyWindow?.firstResponder as? QuoteTextView, text.reply?.source.room == room {
            text.window?.makeFirstResponder(nil)
        }
        cleared.send(room)
    }
}

struct ReplyButton: View {
    @Environment(\.replyAction) private var action
    @Environment(\.replyVisible) private var visible
    @FocusState private var focused: Bool
    var body: some View {
        if let action {
            Button { action.perform(nil) } label: {
                Label(action.label, systemImage: "arrowshape.turn.up.left").font(.system(size: 12))
            }
            .buttonStyle(.plain).foregroundColor(visible || focused ? .blue : .secondary)
            .focused($focused).opacity(visible || focused ? 1 : 0)
            .onReceive(ReplyFocus.cleared) { room in
                if focused && action.source.room == room { focused = false }
            }
            .accessibilityLabel(action.source.name + " " + action.label)
        }
    }
}

private final class ReplyHover: ObservableObject { @Published var inside = false }
private struct Replyable: ViewModifier {
    let action: ReplyAction
    @StateObject private var hover = ReplyHover()
    @FocusState private var focused: Bool
    @Environment(\.replyHighlight) private var highlight
    func body(content: Content) -> some View {
        content
            .environment(\.replyAction, action)
            .environment(\.replyVisible, hover.inside || focused)
            .background(Color.blue.opacity(highlight == action.source.key ? 0.18 : 0), in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
            .onHover { hover.inside = $0 }
            .focusable().quietFocus().focused($focused)
            .onReceive(ReplyFocus.cleared) { room in
                guard action.source.room == room else { return }
                if focused { focused = false }
                // The overlay can cover the pointer without an onHover exit.
                if hover.inside { hover.inside = false }
            }
            .contextMenu { Button(action.label) { action.perform(nil) }.keyboardShortcut("r", modifiers: [.command, .shift]) }
            .background {
                if focused || hover.inside {
                    Button(action.label) { action.perform(nil) }.keyboardShortcut("r", modifiers: [.command, .shift])
                        .opacity(0).allowsHitTesting(false).accessibilityHidden(true)
                }
            }
            .id(action.source.key)
    }
}

extension View {
    // The answer takes focus for ⌘⇧R, but the system's blue ring around the whole answer stayed after a click on a picture.
    @ViewBuilder func quietFocus() -> some View {
        if #available(macOS 14, *) { focusEffectDisabled() } else { self }
    }

    @ViewBuilder func replyable(_ turn: ChatTurn, _ part: String, _ discussion: Discussion?) -> some View {
        if let discussion, discussion.current.meetingOf == nil, discussion.current.coordinatorAgent == nil,
           discussion.currentID != Discussion.legacyHistoryRoom, discussion.viewingRemote == nil,
           let source = turn.source(part, in: discussion.currentID) {
            modifier(Replyable(action: ReplyAction(source: source) { discussion.chooseReply(source, selection: $0) }))
        } else { self }
    }

    @ViewBuilder func postReply(_ source: AnswerSource?, perform: @escaping (String?) -> Void) -> some View {
        if let source { modifier(Replyable(action: ReplyAction(source: source, perform: perform))) }
        else { self }
    }
}

// Native selection keeps the exact displayed range, without copying through the user's clipboard.
final class QuoteTextView: NSTextView {
    var reply: ReplyAction?
    private var excerpt: String? {
        guard selectedRange().length > 0, let range = Range(selectedRange(), in: string) else { return nil }
        return String(string[range])
    }
    @objc private func whole() { reply?.perform(nil) }
    @objc private func selected() { if let excerpt { reply?.perform(excerpt) } }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if window?.firstResponder === self, event.modifierFlags.intersection(.deviceIndependentFlagsMask) == [.command, .shift],
           event.charactersIgnoringModifiers?.lowercased() == "r" {
            reply?.perform(excerpt); return true
        }
        return super.performKeyEquivalent(with: event)
    }
    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = super.menu(for: event) ?? NSMenu()
        guard let reply else { return menu }
        menu.addItem(.separator())
        let item = menu.addItem(withTitle: reply.label, action: #selector(whole), keyEquivalent: "r")
        item.target = self; item.keyEquivalentModifierMask = [.command, .shift]
        if excerpt != nil {
            menu.addItem(withTitle: L("이 부분에 답장", "Reply to selection"), action: #selector(selected), keyEquivalent: "").target = self
        }
        return menu
    }
}

struct SelectableAnswer: NSViewRepresentable {
    let value: AttributedString
    let size: CGFloat
    let action: ReplyAction
    var heading = false
    var code = false
    func makeCoordinator() -> Links { Links() }
    // A click on a link goes where SwiftUI's Text sends it (the chat window's openURL: files to the right panel).
    // It also measures: its own layout of the same text, so a width SwiftUI only asks about never touches the drawn one.
    final class Links: NSObject, NSTextViewDelegate {
        var open: OpenURLAction?
        let measure = NSLayoutManager(), container = NSTextContainer(size: .zero)
        override init() {
            super.init()
            container.lineFragmentPadding = 0; container.widthTracksTextView = false
            measure.addTextContainer(container)
        }
        func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
            guard let open, let url = link as? URL ?? (link as? String).flatMap(URL.init(string:)) else { return false }
            open(url); return true
        }
    }
    func makeNSView(context: Context) -> QuoteTextView {
        // TextKit 1, as the measuring layout below: the same line heights. SwiftUI alone sizes the view and its text
        // wraps at the frame's width. Vertically resizable, the view grew itself while measuring, which reset its
        // container and left the layout empty: a 0 high reply on a narrower pane, its text over the next turns.
        let view = QuoteTextView(usingTextLayoutManager: false)
        view.delegate = context.coordinator
        view.linkTextAttributes = [.foregroundColor: NSColor.linkColor, .cursor: NSCursor.pointingHand]
        view.isEditable = false; view.isSelectable = true; view.drawsBackground = false
        view.textContainerInset = .zero; view.textContainer?.lineFragmentPadding = 0
        view.isHorizontallyResizable = false; view.isVerticallyResizable = false
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        view.textStorage?.addLayoutManager(context.coordinator.measure)
        return view
    }
    func updateNSView(_ view: QuoteTextView, context: Context) {
        view.reply = action
        context.coordinator.open = context.environment.openURL
        let text = NSMutableAttributedString(attributedString: NSAttributedString(value))
        let paragraph = NSMutableParagraphStyle(); paragraph.lineSpacing = code ? 2 : 5
        let range = NSRange(location: 0, length: text.length)
        text.addAttributes([.foregroundColor: NSColor.labelColor, .paragraphStyle: paragraph], range: range)
        text.enumerateAttribute(.inlinePresentationIntent, in: range) { intent, run, _ in
            let flags = InlinePresentationIntent(rawValue: (intent as? NSNumber)?.uintValue ?? 0)
            var font = code || flags.contains(.code) ? NSFont.monospacedSystemFont(ofSize: size, weight: .regular) : NSFont.systemFont(ofSize: size)
            if heading || flags.contains(.stronglyEmphasized) { font = NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask) }
            if flags.contains(.emphasized) { font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask) }
            // A file link's kind tag (FileLinks.decorate): small, after the name.
            if flags.contains(.code), (text.attribute(.link, at: run.location, effectiveRange: nil) as? URL)?.isFileURL == true,
               text.attributedSubstring(from: run).string.hasPrefix("\u{00A0}") {
                font = NSFont.monospacedSystemFont(ofSize: max(8, size * 0.68), weight: .semibold)
            }
            text.addAttribute(.font, value: font, range: run)
        }
        if view.attributedString() != text { view.textStorage?.setAttributedString(text) }
    }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: QuoteTextView, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite else { return nil }
        let layout = context.coordinator.measure, container = context.coordinator.container
        container.containerSize = CGSize(width: max(1, width), height: .greatestFiniteMagnitude)
        layout.ensureLayout(for: container)
        return CGSize(width: width, height: ceil(layout.usedRect(for: container).height))
    }
}
