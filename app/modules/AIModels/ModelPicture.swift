import Foundation
import AILocalization

// What ModelHub's picture and screen calls give back (A10), as values: features read them without the engines' types
// (ImageEngine, EyeEngine), which move to AILocal in D2 (docs/THREE_PART_PLAN.md 2.3).

/// One picture a model drew: its PNG and what it really used.
public struct ModelPicture {
    public let png: Data
    public var made: PictureMade
    public init(png: Data, made: PictureMade) { self.png = png; self.made = made }
}

// What a picture drawn on this Mac really used, kept with the picture: the line under it, the text to copy that draws
// it again, and what the AIs read next turn ("seed 42"), so "the last picture with 4 steps" keeps everything else.
public struct PictureMade: Codable, Equatable {
    public var prompt: String
    public var width: Int
    public var height: Int
    public var steps: Int
    public var seed: Int
    public var shift: Double?         // only when it was set
    public var seconds: Double?
    public var model: String?
    public var ignored: [String]?     // settings an AI wrote that did not fit, left out ("steps 80")
    // img2img only: the strength, the steps that really ran and how much of the starting picture the first latent kept;
    // `from` is the chat's picture number it started from (nil: an attached photo, which a copied command cannot name).
    public var strength: Double?
    public var ran: Int?
    public var keep: Double?
    public var from: Int?
    public var repo: String?          // the model's alias when this Mac has more than one: a copied command names it
    public var edit: Bool?            // edited by words from picture `from` (or an attached photo)
    public init(prompt: String, width: Int, height: Int, steps: Int, seed: Int, shift: Double? = nil, seconds: Double? = nil,
                model: String? = nil, ignored: [String]? = nil, strength: Double? = nil, ran: Int? = nil, keep: Double? = nil, from: Int? = nil) {
        self.prompt = prompt; self.width = width; self.height = height; self.steps = steps; self.seed = seed
        self.shift = shift; self.seconds = seconds; self.model = model; self.ignored = ignored
        self.strength = strength; self.ran = ran; self.keep = keep; self.from = from
    }
    public var line: String {
        var parts = ["\(width)×\(height)", "\(steps) step", "seed \(seed)"]
        if edit == true {
            parts[1] = Self.editLabel(from.map(String.init)) + " · \(steps) step"
        } else if let strength {
            parts[1] = Self.fromLabel(from.map(String.init)) + " · " + L("강도 ", "strength ") + Self.number(strength)
                + " → \(ran ?? steps)/\(steps) step" + (keep.map { " · " + L("사진 ", "photo ") + Self.percent($0) } ?? "")
        }
        if let shift { parts.append("shift " + Self.number(shift)) }
        if let seconds { parts.append(L("\(Int(seconds.rounded()))초", "\(Int(seconds.rounded()))s")) }
        let line = parts.joined(separator: " · ")
        guard let ignored, !ignored.isEmpty else { return line }
        return line + " · " + ignored.map { L("\($0) → 무시", "\($0) → ignored") }.joined(separator: ", ")
    }
    // Pasted into the message box, it draws the same picture: an exact size, no ratio.
    public var command: String {
        "/draw " + prompt.split(whereSeparator: \.isNewline).joined(separator: " ") + " --size \(width)x\(height) --steps \(steps) --seed \(seed)"
            + (shift.map { " --shift " + Self.number($0) } ?? "")
            + (from.map { (edit == true ? " --edit " : " --from ") + "\($0)" } ?? "") + (strength.map { " --strength " + Self.number($0) } ?? "")
            + (repo.map { " --model " + $0 } ?? "")
    }
    // The settings that draw it again, for "↺ the last picture" in the option panel.
    public var again: String { "--size \(width)x\(height) --seed \(seed)" }
    public var note: String {
        "drawn on this Mac\(model.map { " by " + $0 } ?? ""): size \(width)x\(height), steps \(steps), seed \(seed)"
            + (shift.map { ", shift " + Self.number($0) } ?? "")
            + (strength.map { ", redrawn " + (from.map { "from picture \($0)" } ?? "from an attached photo") + " at strength " + Self.number($0) } ?? "")
            + (edit == true ? ", edited by words " + (from.map { "from picture \($0)" } ?? "from an attached photo") : "")
            + ", prompt: \"\(prompt.prefix(300))\""
    }

    // The words both the line under a picture and the settings panel (PictureSettings) use.
    public static func number(_ value: Double) -> String { value == value.rounded() ? String(Int(value)) : String(value) }
    public static func percent(_ keep: Double) -> String {
        let p = keep * 100
        return p > 0 && p < 9.95 ? String(format: "%.1f%%", p) : "\(Int(p.rounded()))%"
    }
    // How a starting picture is named in the line under it and the panel: "그림 3에서", "방금 그림에서".
    public static func fromLabel(_ ref: String?) -> String {
        guard let ref else { return L("첨부 사진에서", "from the attached photo") }
        if ref == "last" { return L("마지막 그림에서", "from the latest picture") }
        if ref.hasPrefix("image ") { return L("Image \(ref.dropFirst(6))에서", "from Image \(ref.dropFirst(6))") }
        return L("그림 \(ref)에서", "from picture \(ref)")
    }
    // "그림 3 편집", "첨부 사진 편집": an edit by words, in the panel and the line under the picture.
    public static func editLabel(_ ref: String?) -> String {
        guard let ref else { return L("첨부 사진 편집", "attached photo edited") }
        if ref == "last" { return L("마지막 그림 편집", "latest picture edited") }
        if ref.hasPrefix("image ") { return L("Image \(ref.dropFirst(6)) 편집", "Image \(ref.dropFirst(6)) edited") }
        return L("그림 \(ref) 편집", "picture \(ref) edited")
    }
}
