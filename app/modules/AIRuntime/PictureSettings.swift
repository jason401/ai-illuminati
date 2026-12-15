import Foundation
import AILocalization

// What one picture drawn on this Mac may change: `/draw a cat --steps 4` typed by the user, a `steps: 4` line in an
// AI's ```picture block. Unset values keep the model's defaults (1:1, its size, its steps, a random seed, its shift),
// and a setting is for that one picture only. One table (`options`) serves the parser, the chat's option panel,
// `/draw help` and the phone page, so they never disagree.
public struct PictureSettings: Codable, Equatable {
    public var ratio: String?
    public var size: String?          // "1024x576" exactly, or "1024": about 1024×1024 pixels in the ratio's shape
    public var steps: Int?
    public var seed: Int?             // 0…4294967295, what the server picks from at random
    public var shift: Double?
    public init(ratio: String? = nil, size: String? = nil, steps: Int? = nil, seed: Int? = nil, shift: Double? = nil) {
        self.ratio = ratio; self.size = size; self.steps = steps; self.seed = seed; self.shift = shift
    }

    public static let ratios = ["1:1", "4:3", "3:4", "16:9", "9:16", "3:2", "2:3"]
    static let maxSeed = 4_294_967_295

    // One option as the user types it ("--steps 4"). `value` is an example value, empty for a word alone (--draft).
    public struct Option: Equatable {
        public let name: String
        public let value: String
        public let range: String
        let ko: String, en: String
        let aliases: [String]
        public var summary: String { L(ko, en) }
        public var typed: String { "--" + name + (value.isEmpty ? "" : " ") }
    }
    public static let options: [Option] = [
        Option(name: "size", value: "1024", range: "256–2048", ko: "크기: N이면 N×N만큼의 픽셀, 1024x576이면 정확히", en: "Size: N is about N×N pixels, 1024x576 is exact", aliases: []),
        Option(name: "steps", value: "4", range: "1–50", ko: "몇 번 다듬을지 (적으면 빠름)", en: "How many steps (fewer is faster)", aliases: ["step"]),
        Option(name: "seed", value: "42", range: "0–4294967295", ko: "같은 그림 다시 그리기 (번호가 같으면 같은 그림)", en: "Same picture again (same number, same picture)", aliases: []),
        Option(name: "draft", value: "", range: "= --steps 4", ko: "빠른 초안", en: "Quick draft", aliases: []),
        Option(name: "hq", value: "", range: "= --size 1024", ko: "크게", en: "Larger", aliases: []),
        Option(name: "ar", value: "16:9", range: "1:1 4:3 3:4 16:9 9:16 3:2 2:3", ko: "비율 (맨 앞에 16:9만 써도 같음)", en: "Shape (or 16:9 first)", aliases: ["ratio", "aspect"]),
        Option(name: "shift", value: "2", range: "0.5–10", ko: "크면 구도·형태 쪽, 작으면 세부 질감 쪽에 힘을 더 씀", en: "Higher: more effort on layout; lower: on fine detail", aliases: [])
    ]
    static let draftSteps = 4, hqSize = "1024"

    // The model's own values, for what is not set.
    public struct Defaults: Equatable {
        public var edge: Int, steps: Int, shift: Double
        public init(edge: Int = 768, steps: Int = 8, shift: Double = 3) { self.edge = edge; self.steps = steps; self.shift = shift }
    }

    // The picture's pixels: an exact size, about size² pixels in the ratio's shape, else the model's own size in that shape.
    // nil when the size does not fit the engine (each side 256–2048).
    public func pixels(_ defaults: Defaults = Defaults()) -> (width: Int, height: Int)? {
        let shaped: (Int, Int)
        if let exact = Self.exact(size) { shaped = exact }
        else { shaped = Self.shape(ratio ?? "1:1", edge: size.flatMap(Int.init) ?? defaults.edge) }
        return (256...2048).contains(shaped.0) && (256...2048).contains(shaped.1) ? shaped : nil
    }
    // mlx_image/schedule.py size_for, rounding the same way (Python's round is to even).
    static func shape(_ ratio: String, edge: Int, multiple: Double = 16) -> (Int, Int) {
        let parts = ratio.split(separator: ":").compactMap { Double($0) }
        let (w, h) = parts.count == 2 && parts.allSatisfy({ $0 > 0 }) ? (parts[0], parts[1]) : (1, 1)
        let scale = (Double(edge * edge) / (w * h)).squareRoot()
        func side(_ v: Double) -> Int { max(Int(multiple), Int((v * scale / multiple).rounded(.toNearestOrEven) * multiple)) }
        return (side(w), side(h))
    }
    static func exact(_ size: String?) -> (Int, Int)? {
        guard let parts = size?.split(separator: "x"), parts.count == 2, let w = Int(parts[0]), let h = Int(parts[1]) else { return nil }
        return (w, h)
    }

    // What the picture server is sent besides the prompt.
    func body(_ defaults: Defaults) -> [String: Any] {
        var body: [String: Any] = [:]
        if size != nil, let (w, h) = pixels(defaults) { body["size"] = "\(w)x\(h)" } else if let ratio { body["ratio"] = ratio }
        if let steps { body["steps"] = steps }
        if let seed { body["seed"] = seed }
        if let shift { body["shift"] = shift }
        return body
    }

    // A request for ImageEngine: the prompt, then one "name: value" line per setting (what parse reads back).
    public func request(_ prompt: String) -> String {
        var lines = [prompt]
        if let ratio { lines.append("ratio: " + ratio) }
        if let size { lines.append("size: " + size) }
        if let steps { lines.append("steps: \(steps)") }
        if let seed { lines.append("seed: \(seed)") }
        if let shift { lines.append("shift: " + Self.number(shift)) }
        return lines.joined(separator: "\n")
    }
    static func number(_ value: Double) -> String { value == value.rounded() ? String(Int(value)) : String(value) }

    // One "name value" checked into the settings; why not, in the user's words, when it does not fit.
    mutating func set(_ name: String, _ raw: String) -> String? {
        let value = raw.trimmingCharacters(in: .whitespaces)
        switch name {
        case "ar":
            guard Self.ratios.contains(value) else {
                return L("비율은 \(Self.ratios.joined(separator: ", ")) 중 하나야. 예: --ar 16:9", "The shape is one of \(Self.ratios.joined(separator: ", ")). E.g. --ar 16:9")
            }
            ratio = value
        case "size":
            let parts = value.lowercased().replacingOccurrences(of: "×", with: "x").replacingOccurrences(of: "*", with: "x")
                .split(separator: "x", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
            let numbers = parts.compactMap { Int($0) }
            guard numbers.count == parts.count, (1...2).contains(numbers.count), numbers.allSatisfy({ (256...2048).contains($0) }) else {
                return L("크기는 256–2048 사이 숫자 하나(1024)나 가로x세로(1024x576)야. 예: --size 1024", "The size is one number from 256 to 2048 (1024) or width x height (1024x576). E.g. --size 1024")
            }
            // The engine takes multiples of 16: an exact size is rounded to the nearest.
            size = numbers.count == 1 ? String(numbers[0]) : numbers.map { String(max(256, min(2048, Int((Double($0) / 16).rounded()) * 16))) }.joined(separator: "x")
        case "steps":
            guard let n = Int(value), (1...50).contains(n) else { return L("steps는 1–50이야. 예: --steps 12", "Steps go from 1 to 50. E.g. --steps 12") }
            steps = n
        case "seed":
            guard let n = Int(value), (0...Self.maxSeed).contains(n) else { return L("seed는 0–\(Self.maxSeed) 사이 정수야. 예: --seed 42", "The seed is a whole number from 0 to \(Self.maxSeed). E.g. --seed 42") }
            seed = n
        case "shift":
            guard let n = Double(value), n.isFinite, (0.5...10).contains(n) else { return L("shift는 0.5–10이야 (기본 3). 예: --shift 2", "Shift goes from 0.5 to 10 (default 3). E.g. --shift 2") }
            shift = n
        default:
            return L("모르는 설정 \(name)", "Unknown setting \(name)")
        }
        return nil
    }

    // Settings that go together: an exact size has its own shape, and a shaped size must still fit.
    func conflicts() -> String? {
        if let ratio, Self.exact(size) != nil {
            return L("비율(\(ratio))과 정확한 크기(\(size!))는 같이 못 써. 하나만 적어 줘.", "A shape (\(ratio)) and an exact size (\(size!)) cannot go together. Write one.")
        }
        if let size, Self.exact(size) == nil, pixels() == nil {
            let (w, h) = Self.shape(ratio ?? "1:1", edge: Int(size) ?? 0)
            if min(w, h) < 256 {
                return L("\(ratio ?? "1:1")에 --size \(size)이면 \(w)×\(h)가 돼서 한 변이 256보다 작아. 더 크게 적어 줘.",
                         "\(ratio ?? "1:1") with --size \(size) makes \(w)×\(h), under 256 on one side. Write a larger size.")
            }
            return L("\(ratio ?? "1:1")에 --size \(size)이면 \(w)×\(h)가 돼서 한 변이 2048을 넘어. 더 작게 적어 줘.",
                     "\(ratio ?? "1:1") with --size \(size) makes \(w)×\(h), over 2048 on one side. Write a smaller size.")
        }
        return nil
    }

    // What the user typed after "/draw": the prompt as typed, then options at the end ("--steps 4", "--steps=4",
    // "—steps 4" from a phone keyboard that turns "--" into a dash). A ratio may come first ("16:9 a cat"). Every
    // problem is listed; nothing is guessed: an unknown name says which one was probably meant.
    public struct Typed: Equatable {
        public var prompt: String
        public var settings: PictureSettings
        public var errors: [String]
        public var request: String { settings.request(prompt) }
    }
    public static func typed(_ text: String) -> Typed {
        var tokens: [(range: Range<String.Index>, text: String)] = []
        var cursor = text.startIndex
        while cursor < text.endIndex {
            guard let start = text[cursor...].firstIndex(where: { !$0.isWhitespace }) else { break }
            let end = text[start...].firstIndex(where: \.isWhitespace) ?? text.endIndex
            tokens.append((start..<end, String(text[start..<end])))
            cursor = end
        }
        let first = tokens.firstIndex { optionName($0.text) != nil }
        var prompt = String(text[..<(first.map { tokens[$0].range.lowerBound } ?? text.endIndex)]).trimmingCharacters(in: .whitespacesAndNewlines)
        var settings = PictureSettings(), errors: [String] = []
        if let word = prompt.split(whereSeparator: \.isWhitespace).first, ratios.contains(String(word)) {
            settings.ratio = String(word)
            prompt = prompt.dropFirst(word.count).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        var draft = false, hq = false, i = first ?? tokens.count
        while i < tokens.count {
            let token = tokens[i].text
            i += 1
            guard let typedName = optionName(token) else {
                errors.append(L("옵션 뒤의 '\(token)'은 읽지 못했어. 그림 설명은 옵션 앞에 적어 줘.", "Could not read '\(token)' after the options. Write the picture's words before them."))
                continue
            }
            var name = typedName, value: String?
            if let eq = name.firstIndex(of: "=") { value = String(name[name.index(after: eq)...]); name = String(name[..<eq]) }
            guard let option = option(named: name.lowercased()) else {
                let near = suggestion(name.lowercased()).map { L(" --\($0) 말이야?", " Did you mean --\($0)?") } ?? ""
                errors.append(L("모르는 옵션 --\(name).", "Unknown option --\(name).") + near)
                continue
            }
            if option.value.isEmpty {
                if option.name == "draft" { draft = true } else { hq = true }
                continue
            }
            if value == nil, i < tokens.count, optionName(tokens[i].text) == nil { value = tokens[i].text; i += 1 }
            guard let value, !value.isEmpty else {
                errors.append(L("--\(option.name) 뒤에 값을 적어 줘. 예: --\(option.name) \(option.value)", "Write a value after --\(option.name). E.g. --\(option.name) \(option.value)"))
                continue
            }
            if let why = settings.set(option.name, value) { errors.append(why) }
        }
        // A value written out wins over a word that stands for it, wherever each one is.
        if draft, settings.steps == nil { settings.steps = draftSteps }
        if hq, settings.size == nil { settings.size = hqSize }
        if errors.isEmpty, let why = settings.conflicts() { errors.append(why) }
        return Typed(prompt: prompt, settings: settings, errors: errors)
    }

    // "--steps", "—steps" or "–steps" → "steps" (also "steps=4"); nil for a word that is not an option, such as a dash alone.
    public static func optionName(_ token: String) -> String? {
        var rest = Substring(token)
        if rest.hasPrefix("--") { rest = rest.dropFirst(2) } else if rest.hasPrefix("—") || rest.hasPrefix("–") { rest = rest.dropFirst() } else { return nil }
        guard let letter = rest.first, letter.isLetter else { return nil }
        return String(rest)
    }
    public static func option(named name: String) -> Option? {
        options.first { $0.name == name || $0.aliases.contains(name) }
    }
    // The options a half-typed name may become ("s" → size, steps, seed).
    public static func completions(_ partial: String) -> [Option] {
        let p = partial.lowercased()
        return options.filter { $0.name.hasPrefix(p) || $0.aliases.contains { $0.hasPrefix(p) } }
    }
    static func suggestion(_ name: String) -> String? {
        func distance(_ a: String, _ b: String) -> Int {
            let a = Array(a), b = Array(b)
            var row = Array(0...b.count)
            for i in 1...max(1, a.count) where !a.isEmpty {
                var previous = row[0]; row[0] = i
                for j in 1...max(1, b.count) where !b.isEmpty {
                    let saved = row[j]
                    row[j] = min(row[j] + 1, row[j - 1] + 1, previous + (a[i - 1] == b[j - 1] ? 0 : 1))
                    previous = saved
                }
            }
            return row[b.count]
        }
        let names = options.flatMap { o in ([o.name] + o.aliases).map { (o.name, $0) } }
        if let prefix = names.first(where: { $0.1.hasPrefix(name) || name.hasPrefix($0.1) }) { return prefix.0 }
        return names.map { ($0.0, distance(name, $0.1)) }.filter { $0.1 <= 2 }.min { $0.1 < $1.1 }?.0
    }

    // "16:9 → 1024×576 · 8 step · seed 42": what would be drawn, before it is sent.
    public func preview(_ defaults: Defaults = Defaults()) -> String {
        var parts: [String] = []
        if let (w, h) = pixels(defaults) { parts.append((size == nil && ratio != nil ? ratio! + " → " : "") + "\(w)×\(h)") }
        parts.append("\(steps ?? defaults.steps) step")
        parts.append(seed.map { "seed \($0)" } ?? L("seed 무작위", "random seed"))
        if let shift { parts.append("shift " + Self.number(shift)) }
        return parts.joined(separator: " · ")
    }

    // `/draw help`, the same table the panel shows.
    public static func help(_ defaults: Defaults = Defaults(), model: String? = nil) -> String {
        let rows = options.map { "| `\($0.typed.trimmingCharacters(in: .whitespaces))\($0.value.isEmpty ? "" : " " + $0.value)` | \($0.summary) | \($0.range) |" }
        return L("""
        **/draw 옵션**\(model.map { " · \($0)" } ?? "") — 기본: 1:1 · \(defaults.edge)×\(defaults.edge) · \(defaults.steps) step · seed 무작위. 적은 옵션은 이 그림 한 장에만 적용돼.

        | 옵션 | 하는 일 | 범위 |
        |---|---|---|
        \(rows.joined(separator: "\n"))

        - 옵션은 그림 설명 뒤, 맨 끝에 써. 같은 옵션을 두 번 쓰면 마지막 값을 써.
        - `--steps 6 --draft`처럼 직접 적은 값이 묶음(--draft, --hq)보다 먼저야.
        - 예: `/draw 16:9 a lighthouse at dusk --hq` · `/draw a red fox in snow --draft --seed 7`
        """, """
        **/draw options**\(model.map { " · \($0)" } ?? "") — default: 1:1 · \(defaults.edge)×\(defaults.edge) · \(defaults.steps) steps · random seed. An option is for this one picture only.

        | Option | What it does | Range |
        |---|---|---|
        \(rows.joined(separator: "\n"))

        - Options go after the picture's words, at the end. The same option twice: the last one counts.
        - A value written out wins over a word that stands for it (`--steps 6 --draft` draws 6 steps).
        - E.g. `/draw 16:9 a lighthouse at dusk --hq` · `/draw a red fox in snow --draft --seed 7`
        """)
    }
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
    public init(prompt: String, width: Int, height: Int, steps: Int, seed: Int, shift: Double? = nil, seconds: Double? = nil,
                model: String? = nil, ignored: [String]? = nil) {
        self.prompt = prompt; self.width = width; self.height = height; self.steps = steps; self.seed = seed
        self.shift = shift; self.seconds = seconds; self.model = model; self.ignored = ignored
    }
    public var line: String {
        var parts = ["\(width)×\(height)", "\(steps) step", "seed \(seed)"]
        if let shift { parts.append("shift " + PictureSettings.number(shift)) }
        if let seconds { parts.append(L("\(Int(seconds.rounded()))초", "\(Int(seconds.rounded()))s")) }
        let line = parts.joined(separator: " · ")
        guard let ignored, !ignored.isEmpty else { return line }
        return line + " · " + ignored.map { L("\($0) → 무시", "\($0) → ignored") }.joined(separator: ", ")
    }
    // Pasted into the message box, it draws the same picture: an exact size, no ratio.
    public var command: String {
        "/draw " + prompt.split(whereSeparator: \.isNewline).joined(separator: " ") + " --size \(width)x\(height) --steps \(steps) --seed \(seed)"
            + (shift.map { " --shift " + PictureSettings.number($0) } ?? "")
    }
    // The settings that draw it again, for "↺ the last picture" in the option panel.
    public var again: String { "--size \(width)x\(height) --seed \(seed)" }
    public var note: String {
        "drawn on this Mac\(model.map { " by " + $0 } ?? ""): size \(width)x\(height), steps \(steps), seed \(seed)"
            + (shift.map { ", shift " + PictureSettings.number($0) } ?? "") + ", prompt: \"\(prompt.prefix(300))\""
    }
}
