import Cocoa
import SwiftUI
import AIChatRecords
import AILocalization

// What the photo viewer's Send and Attach do in the open chat (ChatView wires them; ChatPanels' PhotoOverlay shows them).
// Each gets the picture to add and its file name and returns why it could not, or nil when done (the viewer then closes).
// No actions: a record or another Mac's chat, where only Save is offered.
struct PhotoActions {
    var send: ((Data, String, String) -> String?)?   // + the instruction typed in the viewer; nil: no Send (a waiting attachment)
    var attach: (Data, String) -> String?
    var replaces = false                              // the picture waits in the message box: Attach puts the edit in its place
}

// The photo viewer's editing: tool, ink, width, the mark being dragged and PhotoEditState (PhotoMarkup.swift). An object,
// not @State (see ChatLayout in ChatWindow.swift); PhotoViewer keeps one, and another picture or closing starts it over.
final class PhotoEditor: ObservableObject {
    enum Tool: CaseIterable {
        case pen, rectangle, ellipse, arrow, text, crop
        var symbol: String {
            switch self {
            case .pen: return "scribble"
            case .rectangle: return "rectangle"
            case .ellipse: return "circle"
            case .arrow: return "arrow.up.right"
            case .text: return "textformat"
            case .crop: return "crop"
            }
        }
        var name: String {
            switch self {
            case .pen: return L("펜", "Pen")
            case .rectangle: return L("사각형", "Rectangle")
            case .ellipse: return L("타원", "Ellipse")
            case .arrow: return L("화살표", "Arrow")
            case .text: return L("글자", "Text")
            case .crop: return L("자르기", "Crop")
            }
        }
    }
    // The label being typed: a new one (id nil) or a placed one being retyped.
    struct Label: Equatable {
        var id: PhotoMark.ID?
        var at: CGPoint
        var text: String
        var key = UUID()   // a new field takes the typing
    }
    private enum Grab {
        case draw, label(PhotoMark, CGPoint), handle(PhotoCropHandle), moveCrop(CGRect), newCrop, ignored
    }

    @Published var state = PhotoEditState()
    @Published var tool: Tool?           // nil: just viewing
    @Published var ink: PhotoMark.Ink = .red
    @Published var width: PhotoMark.Width = .medium
    @Published private(set) var drawing: PhotoMark?   // the mark under the mouse, not in state yet
    @Published private(set) var cropDrag: CGRect?     // the crop while a handle is dragged
    @Published var label: Label?
    @Published var instruction = ""
    @Published var error: String?
    private(set) var item: ChatImage?
    private(set) var original: Data?
    private(set) var picture: NSImage?
    private var grab: Grab?

    // Another picture (or none): everything starts over; the file is read once here, not on every redraw.
    func open(_ item: ChatImage?) {
        self.item = item
        original = item.flatMap { try? Data(contentsOf: $0.url) }
        picture = original.flatMap { NSImage(data: $0) }
        state = PhotoEditState()
        (tool, drawing, cropDrag, label, grab, error, instruction) = (nil, nil, nil, nil, nil, nil, "")
    }

    // Typed words count too, so a half-written label is not lost to a stray click.
    var hasEdits: Bool { state.isEdited || !(label?.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true) }

    // The picture's aspect, in its own points (only the ratio matters to the normalized marks).
    var size: CGSize { picture?.size ?? .zero }

    // What the canvas draws: the placed marks, the one under the mouse in its place, the one being retyped left out.
    var shownMarks: [PhotoMark] {
        var marks = state.marks.filter { $0.id != label?.id }
        if let drawing {
            if let i = marks.firstIndex(where: { $0.id == drawing.id }) { marks[i] = drawing } else { marks.append(drawing) }
        }
        return marks
    }

    // The crop tool's rect: the one being dragged, else the crop, else the whole picture.
    var cropRect: CGRect { cropDrag ?? state.crop ?? CGRect(x: 0, y: 0, width: 1, height: 1) }

    // The same tool again leaves it.
    func choose(_ next: Tool) {
        commitLabel()
        tool = tool == next ? nil : next
        error = nil
    }

    // Esc: first the typing, then the tool; false when nothing was left (the viewer asks to close).
    func escape() -> Bool {
        if label != nil { label = nil; return true }
        if tool != nil { tool = nil; return true }
        return false
    }

    func undo() { label = nil; state.undo() }
    func redo() { label = nil; state.redo() }
    func reset() { label = nil; drawing = nil; cropDrag = nil; state.reset() }

    // Font size per width, so the width buttons size labels too.
    func textSize(_ width: PhotoMark.Width) -> CGFloat {
        switch width {
        case .thin: return PhotoMark.textSize * 0.7
        case .medium: return PhotoMark.textSize
        case .thick: return PhotoMark.textSize * 1.5
        }
    }

    // The typed label into the marks: a new one added, a retyped one changed, a cleared one removed.
    func commitLabel() {
        guard let label else { return }
        self.label = nil
        let text = label.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let id = label.id, let old = state.marks.first(where: { $0.id == id }), case .text(let at, _, let size) = old.shape {
            if text.isEmpty { state.remove(id) } else { var mark = old; mark.shape = .text(at: at, text, size: size); state.replace(mark) }
        } else if !text.isEmpty {
            state.add(PhotoMark(shape: .text(at: label.at, text, size: textSize(width)), ink: ink, width: width))
        }
    }

    // A drag on the canvas, in normalized picture coordinates (clamped to what is shown). `slop`: the handle size
    // in the same units; `inside`: the drag began on the picture (a drag from beside it does nothing).
    func drag(from start: CGPoint, to now: CGPoint, slop: CGSize, inside: Bool) {
        guard let tool else { return }
        if grab == nil { grab = inside ? grabbing(tool, at: start, slop: slop) : .ignored }
        switch grab {
        case .draw:
            let shape: PhotoMark.Shape
            switch tool {
            case .pen:
                var points: [CGPoint] = [start]
                if case .pen(let drawn)? = drawing?.shape { points = drawn }
                if points.last != now { points.append(now) }
                shape = .pen(points)
            case .rectangle: shape = .rectangle(Self.rect(start, now))
            case .ellipse: shape = .ellipse(Self.rect(start, now))
            case .arrow: shape = .arrow(from: start, to: now)
            case .text, .crop: return
            }
            drawing = PhotoMark(id: drawing?.id ?? UUID(), shape: shape, ink: ink, width: width)
        case .label(var mark, let at):
            guard case .text(_, let text, let size) = mark.shape else { return }
            mark.shape = .text(at: CGPoint(x: min(max(at.x + now.x - start.x, 0), 0.98), y: min(max(at.y + now.y - start.y, 0), 0.98)), text, size: size)
            drawing = mark
        case .handle(let handle): cropDrag = handle.drag(state.crop ?? CGRect(x: 0, y: 0, width: 1, height: 1), to: now)
        case .moveCrop(let from): cropDrag = PhotoCropHandle.moved(from, by: CGSize(width: now.x - start.x, height: now.y - start.y))
        case .newCrop: cropDrag = Self.rect(start, now)
        case .ignored, nil: break
        }
    }

    // The drag let go. `moved`: it went farther than a click.
    func end(at point: CGPoint, moved: Bool) {
        let grabbed = grab
        defer { grab = nil; drawing = nil; cropDrag = nil }
        guard let tool else { return }
        switch grabbed {
        case .draw where tool == .text:
            commitLabel()
            label = Label(id: nil, at: point, text: "")
        case .draw:
            // A shape needs a drag; a click of the pen leaves a dot.
            if let drawing, moved || tool == .pen { state.add(drawing) }
        case .label(let mark, _):
            if moved, let drawing { state.replace(drawing); return }
            guard case .text(let at, let text, _) = mark.shape else { return }
            commitLabel()
            label = Label(id: mark.id, at: at, text: text)
        case .handle, .moveCrop, .newCrop:
            if moved, let cropDrag { state.setCrop(cropDrag) }
        case .ignored, nil: break
        }
    }

    private func grabbing(_ tool: Tool, at p: CGPoint, slop: CGSize) -> Grab {
        switch tool {
        case .text:
            return labelAt(p).map { mark -> Grab in
                if case .text(let at, _, _) = mark.shape { return .label(mark, at) }
                return .draw
            } ?? .draw
        case .crop:
            let r = cropRect
            if let handle = PhotoCropHandle.allCases.first(where: {
                let q = $0.point(on: r); return abs(q.x - p.x) <= slop.width && abs(q.y - p.y) <= slop.height
            }) { return .handle(handle) }
            // Inside a crop it moves; on the whole picture (no crop yet) a drag draws a new one.
            return state.crop != nil && r.contains(p) ? .moveCrop(r) : .newCrop
        default: return .draw
        }
    }

    // The topmost label under a point (labels are the only marks that move).
    private func labelAt(_ p: CGPoint) -> PhotoMark? {
        let size = self.size
        guard size.width > 0, size.height > 0 else { return nil }
        return state.marks.reversed().first { mark in
            guard case .text(let at, let text, let s) = mark.shape else { return false }
            return PhotoMarkupRenderer.labelBox(text, at: CGPoint(x: at.x * size.width, y: at.y * size.height), fontSize: s * size.height)
                .contains(CGPoint(x: p.x * size.width, y: p.y * size.height))
        }
    }

    private static func rect(_ a: CGPoint, _ b: CGPoint) -> CGRect {
        CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y))
    }

    // The picture to send or save: the edit as PNG, or the original file as it is when nothing changed (PhotoMarkupRenderer).
    func output() -> (data: Data, name: String)? {
        commitLabel()
        guard let item, let original, let data = PhotoMarkupRenderer.render(original, state) else { return nil }
        return (data, state.isEdited ? Self.editedName(item.name) : item.name)
    }

    // The edit (or the untouched file) handed to Send or Attach. false: it could not, the reason shows and the edits stay.
    func finish(_ action: (Data, String) -> String?) -> Bool {
        error = nil
        guard let output = output() else { error = L("편집한 그림을 만들지 못했어요.", "Could not make the edited picture."); return false }
        if let reason = action(output.data, output.name) { error = reason; return false }
        return true
    }

    // "photo.jpg" → "edited-photo.png"; an edit of an edit keeps one prefix.
    static func editedName(_ name: String) -> String {
        let stem = (name as NSString).deletingPathExtension
        return (stem.hasPrefix("edited-") ? stem : "edited-" + stem) + ".png"
    }
}

// The picture as large as the viewer allows with its marks drawn live over it, and the crop tool's frame. Everything is
// worked out from the size it gets each time, so a resized window, sidebar or notes panel never moves a mark.
struct PhotoMarkupCanvas: View {
    @ObservedObject var editor: PhotoEditor
    let picture: NSImage
    let openInPreview: () -> Void
    @FocusState private var typing: Bool

    var body: some View {
        GeometryReader { geometry in
            let bounds = CGRect(origin: .zero, size: geometry.size)
            // The crop tool shows the whole picture with the crop framed; otherwise only the crop is shown (its preview).
            let crop = editor.tool == .crop ? nil : editor.state.crop
            let shown = PhotoFit.fitted(PhotoFit.shownSize(editor.size, crop: crop), in: bounds)
            let whole = PhotoFit.imageRect(shown: shown, crop: crop)
            let marks = editor.shownMarks
            let frame = editor.tool == .crop ? PhotoFit.view(editor.cropRect, shown: shown) : nil
            let base = ZStack(alignment: .topLeading) {
                PhotoBackdrop(picture: picture, shown: shown, whole: whole).equatable()
                Canvas { context, _ in
                    var inside = context
                    inside.clip(to: Path(roundedRect: shown, cornerRadius: 8))
                    inside.withCGContext { PhotoMarkupRenderer.draw(marks, in: $0, imageRect: whole) }
                    // Unclipped, so the corner handles are not cut off by the rounded corners.
                    if let frame {
                        var outside = Path(shown)
                        outside.addRect(frame)
                        context.fill(outside, with: .color(.black.opacity(0.5)), style: FillStyle(eoFill: true))
                        context.stroke(Path(frame), with: .color(.white), lineWidth: 1.5)
                        for handle in PhotoCropHandle.allCases {
                            let p = handle.point(on: frame)
                            context.fill(Path(CGRect(x: p.x - 4, y: p.y - 4, width: 8, height: 8)), with: .color(.white))
                        }
                    }
                }
                if let label = editor.label { field(label, whole: whole) }
            }
            .frame(width: bounds.width, height: bounds.height)
            if editor.tool == nil {
                // Just viewing: a click beside the picture reaches the dimmed background (it closes), double-click opens Preview.
                base.contentShape(Path(shown)).onTapGesture(count: 2, perform: openInPreview)
            } else {
                base.contentShape(Rectangle()).gesture(drag(shown: shown, crop: crop, whole: whole))
            }
        }
    }

    private func drag(shown: CGRect, crop: CGRect?, whole: CGRect) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .local)
            .onChanged { value in
                let slop = CGSize(width: 10 / max(whole.width, 1), height: 10 / max(whole.height, 1))
                editor.drag(from: PhotoFit.normalized(value.startLocation, shown: shown, crop: crop),
                            to: PhotoFit.normalized(value.location, shown: shown, crop: crop),
                            slop: slop, inside: shown.insetBy(dx: -12, dy: -12).contains(value.startLocation))
            }
            .onEnded { value in
                editor.end(at: PhotoFit.normalized(value.startLocation, shown: shown, crop: crop),
                           moved: hypot(value.translation.width, value.translation.height) > 3)
            }
    }

    // The label being typed, where its pill will be, at the size it will have.
    private func field(_ label: PhotoEditor.Label, whole: CGRect) -> some View {
        let id = label.id
        let mark = id.flatMap { id in editor.state.marks.first { $0.id == id } }
        let ink = mark?.ink ?? editor.ink
        var size = editor.textSize(editor.width)
        if case .text(_, _, let s)? = mark?.shape { size = s }
        let fontSize = max(10, size * whole.height)
        let at = PhotoFit.view(label.at, shown: whole)
        return TextField("", text: Binding(get: { editor.label?.text ?? "" }, set: { editor.label?.text = $0 }))
            .textFieldStyle(.plain)
            .font(.system(size: fontSize, weight: .semibold))
            .foregroundColor(Color(cgColor: ink.color))
            .focused($typing)
            .onSubmit { editor.commitLabel() }
            .frame(minWidth: fontSize * 4)
            .fixedSize()
            .padding(fontSize * 0.35)
            .background(RoundedRectangle(cornerRadius: fontSize * 0.6).fill(Color(cgColor: ink.pill)))
            .overlay(RoundedRectangle(cornerRadius: fontSize * 0.6).strokeBorder(Color.white.opacity(0.6), style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
            .offset(x: at.x, y: at.y)
            .onAppear { DispatchQueue.main.async { typing = true } }
            .onChange(of: label.key) { _ in DispatchQueue.main.async { typing = true } }
            .accessibilityLabel(L("그림에 넣을 글자", "Text on the picture"))
    }
}

// The picture and its shadow, drawn again only when its place changes (.equatable()), not on every mouse move of a drag:
// the shadow's blur and the whole picture cost far more than the marks.
private struct PhotoBackdrop: View, Equatable {
    let picture: NSImage
    let shown: CGRect
    let whole: CGRect

    var body: some View {
        Canvas { context, _ in
            var shadow = context
            shadow.addFilter(.shadow(color: .black.opacity(0.4), radius: 16))
            shadow.fill(Path(roundedRect: shown, cornerRadius: 8), with: .color(.black))
            context.clip(to: Path(roundedRect: shown, cornerRadius: 8))
            context.draw(Image(nsImage: picture), in: whole)
        }
    }

    static func == (a: Self, b: Self) -> Bool { a.picture === b.picture && a.shown == b.shown && a.whole == b.whole }
}

// The floating bar under the picture: the tools, then (while editing) ink, width, Undo, Redo and Reset.
// `shortcuts`: off while the viewer's instruction field is typed in, so ⌘Z undoes the typing there.
struct PhotoEditBar: View {
    @ObservedObject var editor: PhotoEditor
    let shortcuts: Bool

    var body: some View {
        let editing = editor.tool != nil
        let history = editing || editor.state.isEdited
        // One row when it fits, else the tools above the rest.
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 4) {
                tools
                if editing { divider; inks; divider; widths }
                if history { divider; steps }
            }
            .modifier(BarBackground())
            VStack(spacing: 4) {
                HStack(spacing: 4) { tools; if history { divider; steps } }
                if editing { HStack(spacing: 4) { inks; divider; widths } }
            }
            .modifier(BarBackground())
        }
    }

    private struct BarBackground: ViewModifier {
        func body(content: Content) -> some View {
            content.padding(.horizontal, 8).padding(.vertical, 4)
                .background(Capsule().fill(Color.black.opacity(0.6)))
                .overlay(Capsule().strokeBorder(Color.white.opacity(0.12)))
                .fixedSize()
        }
    }

    private var divider: some View { Rectangle().fill(Color.white.opacity(0.2)).frame(width: 1, height: 18).padding(.horizontal, 2) }

    private var tools: some View {
        ForEach(PhotoEditor.Tool.allCases, id: \.self) { tool in
            button(tool.symbol, selected: editor.tool == tool, help: tool.name) { editor.choose(tool) }
        }
    }

    private var inks: some View {
        ForEach(PhotoMark.Ink.allCases, id: \.self) { ink in
            Button(action: { editor.ink = ink }) {
                Circle().fill(Color(cgColor: ink.color)).frame(width: 14, height: 14)
                    .overlay(Circle().strokeBorder(Color.white, lineWidth: editor.ink == ink ? 2 : 0).padding(-3))
                    .frame(width: 26, height: 26).contentShape(Rectangle())
            }
            .buttonStyle(.plainHit)
            .help(Self.inkName(ink))
            .accessibilityLabel(Self.inkName(ink))
        }
    }

    private var widths: some View {
        ForEach(PhotoMark.Width.allCases, id: \.self) { width in
            Button(action: { editor.width = width }) {
                Capsule().fill(Color.white).frame(width: 14, height: width == .thin ? 1.5 : width == .medium ? 3 : 6)
                    .frame(width: 26, height: 26)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Color.white.opacity(editor.width == width ? 0.22 : 0)))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plainHit)
            .help(Self.widthName(width))
            .accessibilityLabel(Self.widthName(width))
        }
    }

    @ViewBuilder private var steps: some View {
        // Off while a label is typed: ⌘Z then undoes the typing.
        let keys = shortcuts && editor.label == nil
        button("arrow.uturn.backward", help: L("실행 취소 (⌘Z)", "Undo (⌘Z)"), action: editor.undo)
            .disabled(!editor.state.canUndo)
            .keyboardShortcut(keys ? KeyboardShortcut("z", modifiers: .command) : nil)
        button("arrow.uturn.forward", help: L("다시 실행 (⇧⌘Z)", "Redo (⇧⌘Z)"), action: editor.redo)
            .disabled(!editor.state.canRedo)
            .keyboardShortcut(keys ? KeyboardShortcut("z", modifiers: [.command, .shift]) : nil)
        button("arrow.counterclockwise", help: L("원래대로 (표시와 자르기 모두 지워요)", "Reset (removes every mark and the crop)"), action: editor.reset)
            .disabled(!editor.state.isEdited)
    }

    private func button(_ symbol: String, selected: Bool = false, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 13)).frame(width: 26, height: 26)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.white.opacity(selected ? 0.22 : 0)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plainHit).foregroundColor(.white.opacity(0.9))
        .help(help)
        .accessibilityLabel(help)
    }

    static func inkName(_ ink: PhotoMark.Ink) -> String {
        switch ink {
        case .red: return L("빨강", "Red")
        case .yellow: return L("노랑", "Yellow")
        case .blue: return L("파랑", "Blue")
        case .green: return L("초록", "Green")
        case .white: return L("흰색", "White")
        }
    }

    static func widthName(_ width: PhotoMark.Width) -> String {
        switch width {
        case .thin: return L("얇게", "Thin")
        case .medium: return L("보통", "Medium")
        case .thick: return L("굵게", "Thick")
        }
    }
}
