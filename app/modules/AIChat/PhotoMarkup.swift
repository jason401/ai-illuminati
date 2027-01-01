import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

// Marks and a crop on a chat picture in the photo viewer, sent back to the AI as a new picture. Everything is kept in
// coordinates of the ORIGINAL picture scaled to 0...1 (x right, y down), never in view points, so a resized window or a
// changed crop never moves a mark. Only CoreGraphics, CoreText and ImageIO: the check (tools/tests/photo_markup.swift)
// compiles this file alone.
struct PhotoMark: Equatable, Identifiable {
    enum Shape: Equatable {
        case pen([CGPoint])
        case rectangle(CGRect)
        case ellipse(CGRect)
        case arrow(from: CGPoint, to: CGPoint)
        // The pill's top left corner; size is the font size as a share of the picture's height.
        case text(at: CGPoint, String, size: CGFloat)
    }
    enum Ink: CaseIterable, Equatable {
        case red, yellow, blue, green, white
        var rgb: (CGFloat, CGFloat, CGFloat) {
            switch self {
            case .red: return (1, 0.23, 0.19)
            case .yellow: return (1, 0.8, 0)
            case .blue: return (0, 0.48, 1)
            case .green: return (0.2, 0.78, 0.35)
            case .white: return (1, 1, 1)
            }
        }
        var color: CGColor { CGColor(srgbRed: rgb.0, green: rgb.1, blue: rgb.2, alpha: 1) }
        // Light inks sit on a dark pill, dark ones on a light pill.
        var pill: CGColor { self == .red || self == .blue ? CGColor(gray: 1, alpha: 0.8) : CGColor(gray: 0, alpha: 0.55) }
    }
    enum Width: CaseIterable, Equatable {
        case thin, medium, thick
        // A share of the picture's shorter side, so a mark looks the same on a small and a large picture.
        var fraction: CGFloat {
            switch self {
            case .thin: return 0.004
            case .medium: return 0.008
            case .thick: return 0.016
            }
        }
    }
    static let textSize: CGFloat = 0.045

    var id = UUID()
    var shape: Shape
    var ink: Ink = .red
    var width: Width = .medium

    // Nothing to draw: no pen points, a shape without size (a click without a drag), a blank label.
    var isEmpty: Bool {
        switch shape {
        case .pen(let points): return points.isEmpty
        case .rectangle(let r), .ellipse(let r): return r.width <= 0 && r.height <= 0
        case .arrow(let a, let b): return a == b
        case .text(_, let text, let size): return text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || size <= 0
        }
    }
}

// What the viewer changed, with undo and redo over marks and crop together. The original file is never touched.
struct PhotoEditState: Equatable {
    private struct Snapshot: Equatable {
        var marks: [PhotoMark]
        var crop: CGRect?
    }
    // A crop side shorter than this share of the picture is taken for a slip of the mouse.
    static let minCrop: CGFloat = 0.02
    static let maxSteps = 100

    private(set) var marks: [PhotoMark] = []
    // nil: the whole picture.
    private(set) var crop: CGRect?
    private var past: [Snapshot] = []
    private var future: [Snapshot] = []

    var isEdited: Bool { !marks.isEmpty || crop != nil }
    var canUndo: Bool { !past.isEmpty }
    var canRedo: Bool { !future.isEmpty }

    private mutating func change(_ body: (inout Snapshot) -> Void) {
        let now = Snapshot(marks: marks, crop: crop)
        var next = now
        body(&next)
        guard next != now else { return }
        past.append(now)
        if past.count > Self.maxSteps { past.removeFirst(past.count - Self.maxSteps) }
        future.removeAll()
        (marks, crop) = (next.marks, next.crop)
    }

    // An empty mark is not added (false).
    @discardableResult mutating func add(_ mark: PhotoMark) -> Bool {
        guard !mark.isEmpty else { return false }
        change { $0.marks.append(mark) }
        return true
    }

    mutating func remove(_ id: PhotoMark.ID) { change { $0.marks.removeAll { $0.id == id } } }

    // The mark with the same id, changed in place (a moved or retyped label); an empty one is not taken (false).
    @discardableResult mutating func replace(_ mark: PhotoMark) -> Bool {
        guard !mark.isEmpty, marks.contains(where: { $0.id == mark.id }) else { return false }
        change { snapshot in snapshot.marks = snapshot.marks.map { $0.id == mark.id ? mark : $0 } }
        return true
    }

    // Kept inside the picture; the whole picture is no crop (nil). A crop thinner than minCrop is refused (false).
    @discardableResult mutating func setCrop(_ rect: CGRect?) -> Bool {
        guard let rect else { change { $0.crop = nil }; return true }
        let cut = rect.standardized.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        guard !cut.isNull, cut.width >= Self.minCrop, cut.height >= Self.minCrop else { return false }
        let whole = cut.width >= 1 && cut.height >= 1
        change { $0.crop = whole ? nil : cut }
        return true
    }

    mutating func undo() {
        guard let last = past.popLast() else { return }
        future.append(Snapshot(marks: marks, crop: crop))
        (marks, crop) = (last.marks, last.crop)
    }

    mutating func redo() {
        guard let next = future.popLast() else { return }
        past.append(Snapshot(marks: marks, crop: crop))
        (marks, crop) = (next.marks, next.crop)
    }

    // Back to the untouched picture, as one step undo can take back.
    mutating func reset() { change { $0 = Snapshot(marks: [], crop: nil) } }
}

// The edited picture at the original's own pixels: crop first, then the marks (mapped through the crop), as PNG.
enum PhotoMarkupRenderer {
    // The original's pixels, turned upright if its file says so (chat pictures are already upright: ImageStore).
    static func image(_ data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(source) > 0 else { return nil }
        let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let orientation = (props?[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        guard orientation != 1 else { return CGImageSourceCreateImageAtIndex(source, 0, nil) }
        let side = max((props?[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0,
                       (props?[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0)
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                                               kCGImageSourceCreateThumbnailWithTransform: true,
                                                               kCGImageSourceThumbnailMaxPixelSize: side] as CFDictionary)
    }

    // The PNG to send. Nothing edited: `original` itself, byte for byte (no new encoding, so nothing to send anew).
    // nil when `original` is no picture or drawing fails.
    static func render(_ original: Data, _ state: PhotoEditState) -> Data? {
        guard state.isEdited else { return original }
        guard let source = image(original), let edited = render(source, state) else { return nil }
        return png(edited)
    }

    // The edited picture: the crop's pixels of `source`, marks on top. Always drawn anew, also with nothing edited.
    static func render(_ source: CGImage, _ state: PhotoEditState) -> CGImage? {
        let size = CGSize(width: source.width, height: source.height)
        let cut = cropPixels(state.crop, size: size)
        guard let ctx = CGContext(data: nil, width: Int(cut.width), height: Int(cut.height), bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        // y down from here on, like the normalized coordinates; the original's top left lies at -cut.origin.
        ctx.translateBy(x: 0, y: cut.height)
        ctx.scaleBy(x: 1, y: -1)
        let whole = CGRect(origin: CGPoint(x: -cut.minX, y: -cut.minY), size: size)
        // A flipped context would draw the picture upside down: flip it back locally.
        ctx.saveGState()
        ctx.translateBy(x: 0, y: whole.maxY + whole.minY)
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(source, in: whole)
        ctx.restoreGState()
        draw(state.marks, in: ctx, imageRect: whole)
        return ctx.makeImage()
    }

    static func png(_ image: CGImage) -> Data? {
        let out = NSMutableData()
        guard let target = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(target, image, nil)
        return CGImageDestinationFinalize(target) ? out as Data : nil
    }

    // The crop in whole pixels (top left origin), at least 1×1: the edited picture's size.
    static func cropPixels(_ crop: CGRect?, size: CGSize) -> CGRect {
        guard let crop else { return CGRect(origin: .zero, size: size) }
        let x0 = min(max((crop.minX * size.width).rounded(), 0), size.width - 1)
        let y0 = min(max((crop.minY * size.height).rounded(), 0), size.height - 1)
        let x1 = min(max((crop.maxX * size.width).rounded(), x0 + 1), size.width)
        let y1 = min(max((crop.maxY * size.height).rounded(), y0 + 1), size.height)
        return CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
    }

    // Draws marks into a y-down context where the whole original picture lies at `imageRect` (the export above, or the
    // viewer's own drawing in view points: PhotoFit.imageRect). Widths and text follow imageRect, so both look the same.
    static func draw(_ marks: [PhotoMark], in ctx: CGContext, imageRect: CGRect) {
        func at(_ p: CGPoint) -> CGPoint {
            CGPoint(x: imageRect.minX + p.x * imageRect.width, y: imageRect.minY + p.y * imageRect.height)
        }
        func rect(_ r: CGRect) -> CGRect {
            let a = at(CGPoint(x: r.minX, y: r.minY)), b = at(CGPoint(x: r.maxX, y: r.maxY))
            return CGRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y)
        }
        for mark in marks where !mark.isEmpty {
            let line = max(1, mark.width.fraction * min(imageRect.width, imageRect.height))
            ctx.saveGState()
            ctx.setStrokeColor(mark.ink.color)
            ctx.setFillColor(mark.ink.color)
            ctx.setLineWidth(line)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            switch mark.shape {
            case .pen(let normalized):
                let points = normalized.map(at)
                if points.count == 1 {
                    ctx.fillEllipse(in: CGRect(x: points[0].x - line / 2, y: points[0].y - line / 2, width: line, height: line))
                } else {
                    // Through the midpoints, so a fast stroke is not a row of corners.
                    ctx.move(to: points[0])
                    for i in 1..<points.count - 1 {
                        let mid = CGPoint(x: (points[i].x + points[i + 1].x) / 2, y: (points[i].y + points[i + 1].y) / 2)
                        ctx.addQuadCurve(to: mid, control: points[i])
                    }
                    ctx.addLine(to: points[points.count - 1])
                    ctx.strokePath()
                }
            case .rectangle(let r):
                ctx.stroke(rect(r.standardized))
            case .ellipse(let r):
                ctx.strokeEllipse(in: rect(r.standardized))
            case .arrow(let from, let to):
                let a = at(from), b = at(to)
                let length = hypot(b.x - a.x, b.y - a.y)
                let head = min(max(line * 4, 10), length * 0.6)
                let angle = atan2(b.y - a.y, b.x - a.x), spread = CGFloat.pi / 7
                // The shaft stops inside the head, so a thick line does not poke out of the tip.
                let base = CGPoint(x: b.x - cos(angle) * head * 0.7, y: b.y - sin(angle) * head * 0.7)
                ctx.move(to: a)
                ctx.addLine(to: base)
                ctx.strokePath()
                ctx.move(to: b)
                ctx.addLine(to: CGPoint(x: b.x - cos(angle - spread) * head, y: b.y - sin(angle - spread) * head))
                ctx.addLine(to: CGPoint(x: b.x - cos(angle + spread) * head, y: b.y - sin(angle + spread) * head))
                ctx.closePath()
                ctx.fillPath()
            case .text(let anchor, let text, let size):
                drawLabel(text, at: at(anchor), fontSize: size * imageRect.height, ink: mark.ink, in: ctx)
            }
            ctx.restoreGState()
        }
    }

    // Where a label's pill lies, in the same units as `corner` and `fontSize` (for picking a label to move).
    static func labelBox(_ text: String, at corner: CGPoint, fontSize: CGFloat) -> CGRect {
        label(text, at: corner, fontSize: fontSize, ink: .white).box
    }

    private static func label(_ text: String, at corner: CGPoint, fontSize: CGFloat, ink: PhotoMark.Ink)
        -> (font: CTFont, lines: [CTLine], box: CGRect, pad: CGFloat, step: CGFloat) {
        let font = CTFontCreateUIFontForLanguage(.emphasizedSystem, fontSize, nil) ?? CTFontCreateWithName("Helvetica-Bold" as CFString, fontSize, nil)
        let attributes: [NSAttributedString.Key: Any] = [kCTFontAttributeName as NSAttributedString.Key: font,
                                                         kCTForegroundColorAttributeName as NSAttributedString.Key: ink.color]
        let lines = text.components(separatedBy: "\n").map {
            CTLineCreateWithAttributedString(NSAttributedString(string: $0, attributes: attributes))
        }
        let step = CTFontGetAscent(font) + CTFontGetDescent(font) + CTFontGetLeading(font)
        let width = lines.map { CGFloat(CTLineGetTypographicBounds($0, nil, nil, nil)) }.max() ?? 0
        let pad = fontSize * 0.35
        let box = CGRect(x: corner.x, y: corner.y, width: width + pad * 2,
                         height: step * CGFloat(lines.count) - CTFontGetLeading(font) + pad * 2)
        return (font, lines, box, pad, step)
    }

    // One line per "\n", on a rounded pill so the words stay readable on any picture.
    private static func drawLabel(_ text: String, at corner: CGPoint, fontSize: CGFloat, ink: PhotoMark.Ink, in ctx: CGContext) {
        let (font, lines, box, pad, step) = label(text, at: corner, fontSize: fontSize, ink: ink)
        ctx.addPath(CGPath(roundedRect: box, cornerWidth: min(box.height / 2, fontSize * 0.6),
                           cornerHeight: min(box.height / 2, fontSize * 0.6), transform: nil))
        ctx.setFillColor(ink.pill)
        ctx.fillPath()
        // y-down context: flip the glyphs back upright.
        ctx.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        for (i, line) in lines.enumerated() {
            ctx.textPosition = CGPoint(x: box.minX + pad, y: box.minY + pad + CTFontGetAscent(font) + step * CGFloat(i))
            CTLineDraw(line, ctx)
        }
    }
}

// The crop tool's eight handles, in normalized picture coordinates like the crop itself.
enum PhotoCropHandle: CaseIterable {
    case topLeft, top, topRight, right, bottomRight, bottom, bottomLeft, left

    // Its place on a rect: 0 the min edge, 0.5 the middle, 1 the max edge.
    var unit: CGPoint {
        switch self {
        case .topLeft: return CGPoint(x: 0, y: 0)
        case .top: return CGPoint(x: 0.5, y: 0)
        case .topRight: return CGPoint(x: 1, y: 0)
        case .right: return CGPoint(x: 1, y: 0.5)
        case .bottomRight: return CGPoint(x: 1, y: 1)
        case .bottom: return CGPoint(x: 0.5, y: 1)
        case .bottomLeft: return CGPoint(x: 0, y: 1)
        case .left: return CGPoint(x: 0, y: 0.5)
        }
    }

    func point(on rect: CGRect) -> CGPoint { CGPoint(x: rect.minX + unit.x * rect.width, y: rect.minY + unit.y * rect.height) }

    // This handle dragged to `p`: its edges follow, the opposite ones stay, never past them (minCrop apart) nor out of the picture.
    func drag(_ rect: CGRect, to p: CGPoint) -> CGRect {
        let m = PhotoEditState.minCrop
        let x = min(max(p.x, 0), 1), y = min(max(p.y, 0), 1)
        var (x0, y0, x1, y1) = (rect.minX, rect.minY, rect.maxX, rect.maxY)
        if unit.x == 0 { x0 = min(x, x1 - m) } else if unit.x == 1 { x1 = max(x, x0 + m) }
        if unit.y == 0 { y0 = min(y, y1 - m) } else if unit.y == 1 { y1 = max(y, y0 + m) }
        return CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
    }

    // The whole crop moved, kept inside the picture at its size.
    static func moved(_ rect: CGRect, by d: CGSize) -> CGRect {
        let x = min(max(rect.minX + d.width, 0), 1 - rect.width), y = min(max(rect.minY + d.height, 0), 1 - rect.height)
        return CGRect(x: x, y: y, width: rect.width, height: rect.height)
    }
}

// Between the viewer's points and normalized picture coordinates. `shown` is where the picture (or its crop, when the
// viewer shows the crop) appears on screen, as fitted(): a point there maps through the crop to the whole original.
enum PhotoFit {
    // Aspect fit, centered; never larger than `size` unless upscale (the viewer keeps small pictures at their own size).
    static func fitted(_ size: CGSize, in bounds: CGRect, upscale: Bool = false) -> CGRect {
        guard size.width > 0, size.height > 0, bounds.width > 0, bounds.height > 0 else { return .zero }
        var scale = min(bounds.width / size.width, bounds.height / size.height)
        if !upscale { scale = min(scale, 1) }
        let w = size.width * scale, h = size.height * scale
        return CGRect(x: bounds.midX - w / 2, y: bounds.midY - h / 2, width: w, height: h)
    }

    // The size the viewer shows: the crop's part of the picture.
    static func shownSize(_ size: CGSize, crop: CGRect?) -> CGSize {
        guard let crop else { return size }
        return CGSize(width: size.width * crop.width, height: size.height * crop.height)
    }

    // Where the whole original lies in view points (beyond `shown` when cropped): for PhotoMarkupRenderer.draw.
    static func imageRect(shown: CGRect, crop: CGRect?) -> CGRect {
        let c = crop ?? CGRect(x: 0, y: 0, width: 1, height: 1)
        guard c.width > 0, c.height > 0 else { return shown }
        let w = shown.width / c.width, h = shown.height / c.height
        return CGRect(x: shown.minX - c.minX * w, y: shown.minY - c.minY * h, width: w, height: h)
    }

    // clamped: a drag past the picture's edge stays on the edge.
    static func normalized(_ point: CGPoint, shown: CGRect, crop: CGRect? = nil, clamped: Bool = true) -> CGPoint {
        let whole = imageRect(shown: shown, crop: crop)
        guard whole.width > 0, whole.height > 0 else { return .zero }
        var p = CGPoint(x: (point.x - whole.minX) / whole.width, y: (point.y - whole.minY) / whole.height)
        if clamped {
            let c = crop ?? CGRect(x: 0, y: 0, width: 1, height: 1)
            p = CGPoint(x: min(max(p.x, c.minX), c.maxX), y: min(max(p.y, c.minY), c.maxY))
        }
        return p
    }

    static func view(_ point: CGPoint, shown: CGRect, crop: CGRect? = nil) -> CGPoint {
        let whole = imageRect(shown: shown, crop: crop)
        return CGPoint(x: whole.minX + point.x * whole.width, y: whole.minY + point.y * whole.height)
    }

    // Two corners of a drag, in either order.
    static func normalized(_ rect: CGRect, shown: CGRect, crop: CGRect? = nil, clamped: Bool = true) -> CGRect {
        let r = rect.standardized
        let a = normalized(CGPoint(x: r.minX, y: r.minY), shown: shown, crop: crop, clamped: clamped)
        let b = normalized(CGPoint(x: r.maxX, y: r.maxY), shown: shown, crop: crop, clamped: clamped)
        return CGRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y)
    }

    static func view(_ rect: CGRect, shown: CGRect, crop: CGRect? = nil) -> CGRect {
        let r = rect.standardized
        let a = view(CGPoint(x: r.minX, y: r.minY), shown: shown, crop: crop)
        let b = view(CGPoint(x: r.maxX, y: r.maxY), shown: shown, crop: crop)
        return CGRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y)
    }
}
