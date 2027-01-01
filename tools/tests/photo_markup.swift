import CoreGraphics
import Foundation

// The photo viewer's marks and crop (app/modules/AIChat/PhotoMarkup.swift), compiled alone with this check: the edit
// steps, the pixels the renderer writes and the view <-> picture mapping. Files only in a fresh temporary folder.
@main
struct PhotoMarkupCheck {
    static func expect(_ ok: Bool, _ what: String) {
        guard ok else { print("FAIL: photo markup: \(what)"); exit(1) }
    }

    // 1000×500 mid gray with a green block at x 750..<800, y 100..<150 (top left origin).
    static func picture() -> CGImage {
        let ctx = CGContext(data: nil, width: 1000, height: 500, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(srgbRed: 0.5, green: 0.5, blue: 0.5, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 1000, height: 500))
        ctx.setFillColor(CGColor(srgbRed: 0, green: 1, blue: 0, alpha: 1))
        ctx.fill(CGRect(x: 750, y: 500 - 150, width: 50, height: 50))   // CG's y up
        return ctx.makeImage()!
    }

    // An image's RGBA bytes, row 0 at the top.
    struct Pixels {
        let width: Int, height: Int
        var bytes: [UInt8]
        init(_ image: CGImage) {
            width = image.width
            height = image.height
            bytes = [UInt8](repeating: 0, count: width * height * 4)
            let ctx = CGContext(data: &bytes, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        subscript(_ x: Int, _ y: Int) -> (r: Int, g: Int, b: Int) {
            let i = (y * width + x) * 4
            return (Int(bytes[i]), Int(bytes[i + 1]), Int(bytes[i + 2]))
        }
    }
    static func isRed(_ p: (r: Int, g: Int, b: Int)) -> Bool { p.r > 220 && p.g < 90 && p.b < 90 }
    static func isGray(_ p: (r: Int, g: Int, b: Int)) -> Bool { abs(p.r - 128) < 6 && abs(p.g - 128) < 6 && abs(p.b - 128) < 6 }
    static func isGreen(_ p: (r: Int, g: Int, b: Int)) -> Bool { p.g > 240 && p.r < 20 && p.b < 20 }

    static func main() {
        typealias R = PhotoMarkupRenderer
        let source = picture()
        let original = R.png(source)!

        // Edit steps: undo and redo cover marks and crop; reset is one step back.
        var s = PhotoEditState()
        expect(!s.isEdited && !s.canUndo && !s.canRedo, "a fresh state is unedited")
        expect(!s.add(PhotoMark(shape: .pen([]))) && !s.add(PhotoMark(shape: .text(at: .zero, "  ", size: 0.05)))
               && !s.add(PhotoMark(shape: .rectangle(CGRect(x: 0.3, y: 0.3, width: 0, height: 0)))) && !s.canUndo,
               "empty marks are not added and leave no step")
        let a = PhotoMark(shape: .arrow(from: CGPoint(x: 0.1, y: 0.1), to: CGPoint(x: 0.5, y: 0.5)))
        let b = PhotoMark(shape: .ellipse(CGRect(x: 0.2, y: 0.2, width: 0.3, height: 0.2)), ink: .blue, width: .thick)
        expect(s.add(a) && s.add(b) && s.marks == [a, b] && s.isEdited, "marks are added in order")
        expect(s.setCrop(CGRect(x: 0.9, y: 0.6, width: -0.5, height: 0.6)) && s.crop == CGRect(x: 0.4, y: 0.6, width: 0.5, height: 0.4),
               "a crop dragged backwards is straightened and kept inside the picture")
        expect(!s.setCrop(CGRect(x: 0.1, y: 0.1, width: 0.01, height: 0.5)) && s.crop?.minX == 0.4, "a too thin crop is refused")
        s.undo()
        expect(s.crop == nil && s.marks == [a, b], "undo takes the crop back first")
        s.undo()
        expect(s.marks == [a] && s.canRedo, "then the last mark")
        s.redo()
        s.redo()
        expect(s.marks == [a, b] && s.crop?.minX == 0.4 && !s.canRedo, "redo puts both back")
        s.undo()
        s.remove(a.id)
        expect(s.marks == [b] && !s.canRedo, "a new change drops what redo had")
        s.reset()
        expect(!s.isEdited && s.marks.isEmpty && s.crop == nil && s.canUndo, "reset clears marks and crop")
        s.undo()
        expect(s.marks == [b], "reset can be undone")
        expect(s.setCrop(CGRect(x: -0.2, y: -0.1, width: 1.5, height: 1.3)) && s.crop == nil, "a crop over the whole picture is none")
        var steps = PhotoEditState()
        for i in 0..<(PhotoEditState.maxSteps + 20) {
            steps.add(PhotoMark(shape: .pen([CGPoint(x: CGFloat(i) / 200, y: 0.5)])))
        }
        var undone = 0
        while steps.canUndo { steps.undo(); undone += 1 }
        expect(undone == PhotoEditState.maxSteps && steps.marks.count == 20, "undo keeps the last \(PhotoEditState.maxSteps) steps")

        // Nothing edited: the original bytes come back as they are.
        expect(R.render(original, PhotoEditState()) == original, "unedited render returns the original data itself")
        expect(R.render(Data("no picture".utf8), s) == nil, "data that is no picture gives nil")

        // Crop: the output has the crop's pixels, the original's resolution.
        var crop = PhotoEditState()
        crop.setCrop(CGRect(x: 0.5, y: 0, width: 0.5, height: 0.5))
        let cropped = Pixels(R.image(R.render(original, crop)!)!)
        expect(cropped.width == 500 && cropped.height == 250, "crop of half by half of 1000×500 is 500×250 (\(cropped.width)×\(cropped.height))")
        expect(isGreen(cropped[275, 125]) && isGray(cropped[150, 125]), "the crop keeps the right part of the picture")
        expect(R.cropPixels(CGRect(x: 0.3333, y: 0.5, width: 0.0001, height: 0.5), size: CGSize(width: 200, height: 100))
               == CGRect(x: 67, y: 50, width: 1, height: 50), "a crop is at least one pixel")
        expect(R.render(source, PhotoEditState())!.width == 1000, "the image form always draws, also unedited")

        // A mark lands on the pixel it names, without and with a crop.
        var dot = PhotoEditState()
        dot.add(PhotoMark(shape: .pen([CGPoint(x: 0.25, y: 0.5)]), ink: .red, width: .thick))
        let whole = Pixels(R.image(R.render(original, dot)!)!)
        expect(whole.width == 1000 && whole.height == 500, "marks alone keep the size")
        expect(isRed(whole[250, 250]) && isGray(whole[250, 258]) && isGray(whole[750, 250]),
               "a thick dot at (0.25, 0.5) is at pixel (250, 250) and only there")
        expect(isGreen(whole[775, 125]) && isGray(whole[775, 375]), "the picture itself is not flipped")
        dot.setCrop(CGRect(x: 0.2, y: 0.4, width: 0.5, height: 0.5))
        let inCrop = Pixels(R.image(R.render(original, dot)!)!)
        expect(inCrop.width == 500 && inCrop.height == 250 && isRed(inCrop[50, 50]) && isGray(inCrop[150, 150]),
               "with a crop from (200, 200) the same dot is at (50, 50)")
        var box = PhotoEditState()
        box.add(PhotoMark(shape: .rectangle(CGRect(x: 0.1, y: 0.2, width: 0.5, height: 0.6)), ink: .red, width: .thin))
        let framed = Pixels(R.image(R.render(original, box)!)!)
        expect(isRed(framed[100, 250]) && isRed(framed[300, 100]) && isRed(framed[600, 250]) && isGray(framed[300, 250]),
               "a rectangle draws its edges, not its inside")
        var ring = PhotoEditState()
        ring.add(PhotoMark(shape: .ellipse(CGRect(x: 0.2, y: 0.2, width: 0.4, height: 0.6)), ink: .red, width: .thick))
        let ringed = Pixels(R.image(R.render(original, ring)!)!)
        expect(isRed(ringed[200, 250]) && isRed(ringed[400, 100]) && isGray(ringed[400, 250]) && isGray(ringed[210, 110]),
               "an ellipse touches its box's sides, not its corners")
        var arrow = PhotoEditState()
        arrow.add(PhotoMark(shape: .arrow(from: CGPoint(x: 0.1, y: 0.5), to: CGPoint(x: 0.9, y: 0.5)), ink: .red, width: .medium))
        let pointed = Pixels(R.image(R.render(original, arrow)!)!)
        expect(isRed(pointed[500, 250]) && isRed(pointed[895, 250]) && isGray(pointed[905, 250]) && isGray(pointed[500, 260]),
               "an arrow runs to its tip and stops there")
        expect(isRed(pointed[888, 254]) && isGray(pointed[500, 254]), "the head is wider than the shaft")

        // A label sits on its pill, top left corner at its anchor.
        var label = PhotoEditState()
        label.add(PhotoMark(shape: .text(at: CGPoint(x: 0.1, y: 0.2), "Hi", size: 0.1), ink: .white))
        let labeled = Pixels(R.image(R.render(original, label)!)!)
        let pill = labeled[140, 104]
        expect(pill.r < 80 && abs(pill.r - pill.g) < 4, "the label's pill darkens the picture behind it (\(pill))")
        expect(isGray(labeled[95, 95]), "nothing above or left of the anchor")
        var bright = 0
        for y in 100..<200 { for x in 100..<300 where labeled[x, y].r > 230 { bright += 1 } }
        expect(bright > 100, "the words are drawn in white on the pill (\(bright) bright pixels)")

        // The original file is never changed by rendering from it.
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("photo-markup-\(UUID().uuidString)")
        try! FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("original.png")
        try! original.write(to: file)
        var edits = dot
        edits.add(PhotoMark(shape: .text(at: CGPoint(x: 0.5, y: 0.5), "check", size: 0.1)))
        let edited = R.render(try! Data(contentsOf: file), edits)!
        expect(edited != original && (try! Data(contentsOf: file)) == original, "the original file keeps its bytes")
        expect(isGray(Pixels(R.image(original)!)[250, 250]), "the original has no marks")

        // View <-> normalized: aspect fit, crop, clamping, round trips.
        let bounds = CGRect(x: 0, y: 0, width: 800, height: 800)
        let shown = PhotoFit.fitted(CGSize(width: 1600, height: 900), in: bounds)
        expect(shown == CGRect(x: 0, y: 175, width: 800, height: 450), "a wide picture fits the width, centered (\(shown))")
        expect(PhotoFit.fitted(CGSize(width: 100, height: 50), in: bounds) == CGRect(x: 350, y: 375, width: 100, height: 50),
               "a small picture is not blown up")
        expect(PhotoFit.fitted(CGSize(width: 100, height: 50), in: bounds, upscale: true).width == 800, "unless asked")
        let p = CGPoint(x: 0.3, y: 0.7)
        let v = PhotoFit.view(p, shown: shown)
        expect(v == CGPoint(x: 240, y: 175 + 315), "normalized to view")
        let back = PhotoFit.normalized(v, shown: shown)
        expect(abs(back.x - p.x) < 1e-9 && abs(back.y - p.y) < 1e-9, "view to normalized and back")
        expect(PhotoFit.normalized(CGPoint(x: -50, y: 900), shown: shown) == CGPoint(x: 0, y: 1), "a drag past the edge stays on it")
        expect(PhotoFit.normalized(CGPoint(x: -80, y: 175), shown: shown, clamped: false).x == -0.1, "unclamped when asked")
        let c = CGRect(x: 0.25, y: 0.5, width: 0.5, height: 0.25)
        let cropShown = PhotoFit.fitted(PhotoFit.shownSize(CGSize(width: 1600, height: 900), crop: c), in: bounds)
        expect(cropShown.width == 800 && abs(cropShown.height - 225) < 1e-9, "the crop is shown at its own aspect")
        expect(PhotoFit.normalized(CGPoint(x: cropShown.minX, y: cropShown.minY), shown: cropShown, crop: c) == CGPoint(x: 0.25, y: 0.5)
               && PhotoFit.normalized(CGPoint(x: cropShown.maxX, y: cropShown.maxY), shown: cropShown, crop: c) == CGPoint(x: 0.75, y: 0.75),
               "the crop's corners on screen are its corners in the picture")
        let q = CGPoint(x: 0.4, y: 0.6)
        let qBack = PhotoFit.normalized(PhotoFit.view(q, shown: cropShown, crop: c), shown: cropShown, crop: c)
        expect(abs(qBack.x - q.x) < 1e-9 && abs(qBack.y - q.y) < 1e-9, "round trip through a crop")
        expect(PhotoFit.normalized(CGPoint(x: 0, y: 0), shown: cropShown, crop: c) == CGPoint(x: 0.25, y: 0.5), "clamped to the crop")
        let whole2 = PhotoFit.imageRect(shown: cropShown, crop: c)
        expect(whole2 == CGRect(x: -400, y: cropShown.minY - 450, width: 1600, height: 900), "the whole picture behind a crop (\(whole2))")
        expect(PhotoFit.imageRect(shown: shown, crop: nil) == shown, "no crop: the shown rect is the picture")
        let r = CGRect(x: 0.1, y: 0.2, width: 0.3, height: 0.4)
        let rBack = PhotoFit.normalized(PhotoFit.view(r, shown: shown), shown: shown)
        expect(abs(rBack.minX - r.minX) < 1e-9 && abs(rBack.maxY - r.maxY) < 1e-9, "rect round trip")
        expect(PhotoFit.normalized(CGRect(x: 400, y: 400, width: -200, height: -100), shown: shown).width == 0.25, "a drag in either direction")
        expect(PhotoFit.normalized(p, shown: .zero) == .zero && PhotoFit.fitted(.zero, in: bounds) == .zero, "no size gives zero")
        // A moved or retyped label changes in place, as one step; an unknown or empty one is refused.
        var labels = PhotoEditState()
        let placed = PhotoMark(shape: .text(at: CGPoint(x: 0.1, y: 0.1), "hi", size: 0.05))
        labels.add(placed)
        var movedLabel = placed
        movedLabel.shape = .text(at: CGPoint(x: 0.5, y: 0.5), "hi", size: 0.05)
        expect(labels.replace(movedLabel) && labels.marks == [movedLabel], "replace keeps the mark's place and id")
        labels.undo()
        expect(labels.marks == [placed], "a replace is one undo step")
        expect(!labels.replace(PhotoMark(shape: .arrow(from: .zero, to: CGPoint(x: 1, y: 1)))), "an unknown mark is not replaced")
        var blank = placed
        blank.shape = .text(at: .zero, " ", size: 0.05)
        expect(!labels.replace(blank) && labels.marks == [placed], "a blank label does not replace")
        // The label's pill, for picking it up: at its corner, wider for longer words, taller for two lines.
        let labelPill = PhotoMarkupRenderer.labelBox("hi", at: CGPoint(x: 10, y: 20), fontSize: 20)
        expect(labelPill.minX == 10 && labelPill.minY == 20 && labelPill.width > 20 && labelPill.height > 20, "label box (\(labelPill))")
        expect(PhotoMarkupRenderer.labelBox("hi there", at: .zero, fontSize: 20).width > labelPill.width
               && PhotoMarkupRenderer.labelBox("hi\nthere", at: .zero, fontSize: 20).height > labelPill.height * 1.5, "label box grows with the words")

        // Crop handles: a corner moves its two edges, a side one, never past the opposite edge nor out of the picture.
        let frame = CGRect(x: 0.2, y: 0.2, width: 0.6, height: 0.6)
        expect(PhotoCropHandle.topLeft.point(on: frame) == CGPoint(x: 0.2, y: 0.2) && PhotoCropHandle.bottom.point(on: frame) == CGPoint(x: 0.5, y: 0.8),
               "handle places")
        let corner = PhotoCropHandle.topLeft.drag(frame, to: CGPoint(x: 0.1, y: 0.3))
        expect(corner.minX == 0.1 && corner.minY == 0.3 && abs(corner.maxX - 0.8) < 1e-9 && abs(corner.maxY - 0.8) < 1e-9, "corner drag (\(corner))")
        let side = PhotoCropHandle.right.drag(frame, to: CGPoint(x: 0.5, y: 0.9))
        expect(abs(side.maxX - 0.5) < 1e-9 && side.minY == 0.2 && abs(side.height - 0.6) < 1e-9, "a side handle moves only its edge")
        let crossed = PhotoCropHandle.left.drag(frame, to: CGPoint(x: 0.95, y: 0.5))
        expect(abs(crossed.width - PhotoEditState.minCrop) < 1e-9 && abs(crossed.maxX - 0.8) < 1e-9, "never past the opposite edge (\(crossed))")
        expect(PhotoCropHandle.bottomRight.drag(frame, to: CGPoint(x: 1.4, y: 1.2)).maxX == 1, "never out of the picture")
        let slid = PhotoCropHandle.moved(frame, by: CGSize(width: 0.5, height: -0.5))
        expect(abs(slid.minX - 0.4) < 1e-9 && slid.minY == 0 && abs(slid.width - 0.6) < 1e-9, "a moved crop stays inside at its size (\(slid))")
        print("ok: photo markup")
    }
}
