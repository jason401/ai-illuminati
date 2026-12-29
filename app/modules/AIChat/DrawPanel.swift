import Cocoa
import SwiftUI
import AILocalization
import AIRuntime

// "/draw " typed first in the message box: the picture options above it, in the place of the "/" list. A first look lists
// every option with its range and examples; while "--s" is typed only the options it may become (Tab fills the name),
// and "지금 읽은 설정" shows what would be drawn, or in red why not, before it is sent. Sending is never blocked: a /draw
// that does not fit says why and stays in the box (Discussion.startDirectPicture). Folded, only the reading line stays.
enum DrawPanel {
    static let foldedKey = "drawPanelFolded"

    // This Mac can draw now: a runnable picture model and local models on.
    static func available(_ d: Discussion) -> Bool { d.model.localEnabled && ModelHub.pictureModel(.imageDraw) != nil }

    // "/", "/d", "/dr"… "/그" as the first word, the cursor at its end: "/draw" may be what is meant.
    static func slash(_ text: String, cursor: Int) -> (location: Int, query: String)? {
        let chars = Array(text.utf16)
        var start = 0
        while start < chars.count && chars[start] == 32 { start += 1 }
        guard start < chars.count, chars[start] == 47, cursor > start, cursor <= chars.count else { return nil }
        if cursor < chars.count, let next = UnicodeScalar(chars[cursor]), !CharacterSet.whitespacesAndNewlines.contains(next) { return nil }
        let query = String(decoding: chars[(start + 1)..<cursor], as: UTF16.self)
        guard !query.contains(where: \.isWhitespace) else { return nil }
        return Pictures.directWords.contains(where: { $0.hasPrefix(query.lowercased()) }) ? (start, query) : nil
    }

    // What follows "/draw " in the box as typed, trailing spaces kept ("--steps " waits for its value); nil when the box
    // does not hold a /draw with something after the word.
    static func typed(_ text: String) -> String? {
        guard Pictures.direct(text) != nil else { return nil }
        let trimmed = text.drop { $0.isWhitespace }
        guard let space = trimmed.firstIndex(where: \.isWhitespace) else { return nil }
        return String(trimmed[space...].drop { $0.isWhitespace })
    }

    // A panel button's settings replace those they would clash with: a ratio takes out the other ratio and an exact size,
    // "↺ the last picture" (an exact size and a seed) the ratio, size and seed already written.
    static func without(_ text: String, names: [String], ratio: Bool, exactOnly: Bool = false) -> String {
        var out = text
        for name in names {
            let value = exactOnly ? #"\d+\s*[x×X*]\s*\d+"# : #"\S+"#
            out = out.replacingOccurrences(of: #"\s(?:--|—|–)(?i:"# + name + #")(?:=|\s+)"# + value, with: "", options: .regularExpression)
        }
        if ratio { out = out.replacingOccurrences(of: #"^(\s*/\S+\s+)\d+:\d+(\s+|$)"#, with: "$1", options: .regularExpression) }
        return out
    }
    static func put(_ token: String, removing names: [String], ratio: Bool, _ editor: NSTextView, exactSize: Bool = false) {
        var new = without(editor.string, names: names, ratio: ratio)
        if exactSize { new = without(new, names: ["size"], ratio: false, exactOnly: true) }
        let old = editor.string
        if new != old { replace(NSRange(location: 0, length: (old as NSString).length), with: new, editor) }
        append(token, editor)
    }

    // What the box holds, read as it will be sent. `partial`: an option name being typed at the very end ("--s" → "s"),
    // left out of the reading so it is not an error yet; `waiting`: an option written with its value still to come.
    struct Reading {
        var typed: PictureOptions.Typed
        var partial: String?
        var completions: [PictureOptions.Option]
        var waiting: PictureOptions.Option?
    }
    static func read(_ text: String) -> Reading {
        var body = text, partial: String?, waiting: PictureOptions.Option?
        let ended = text.last?.isWhitespace ?? true
        if let last = text.split(whereSeparator: \.isWhitespace).last {
            let word = String(last)
            let name = PictureOptions.optionName(word) ?? (["--", "—", "–"].contains(word) ? "" : nil)
            if let name, !name.contains("=") {
                let option = PictureOptions.option(named: name.lowercased())
                if !ended, !(option.map { $0.value.isEmpty } ?? false), !PictureOptions.completions(name).isEmpty {
                    partial = name
                    body = String(text[..<last.startIndex])
                } else if ended, let option, !option.value.isEmpty {
                    waiting = option
                    body = String(text[..<last.startIndex])
                }
            }
        }
        let completions = partial.map(PictureOptions.completions) ?? []
        return Reading(typed: PictureOptions.typed(body), partial: partial, completions: completions, waiting: waiting)
    }

    // A tap on an option or a ratio: it goes at the end of the message, the cursor after it.
    static func append(_ token: String, _ editor: NSTextView) {
        let text = editor.string as NSString
        let space = text.length > 0 && !(CharacterSet.whitespacesAndNewlines.contains(UnicodeScalar(text.character(at: text.length - 1)) ?? " "))
        replace(NSRange(location: text.length, length: 0), with: (space ? " " : "") + token, editor)
    }
    // Tab: the half-typed name at the end becomes the option ("--s" → "--steps ").
    static func complete(_ option: PictureOptions.Option, _ editor: NSTextView) {
        let text = editor.string as NSString
        var start = text.length
        while start > 0, !(CharacterSet.whitespacesAndNewlines.contains(UnicodeScalar(text.character(at: start - 1)) ?? " ")) { start -= 1 }
        replace(NSRange(location: start, length: text.length - start), with: option.typed, editor)
    }
    private static func replace(_ range: NSRange, with token: String, _ editor: NSTextView) {
        if editor.shouldChangeText(in: range, replacementString: token) {
            editor.replaceCharacters(in: range, with: token)
            editor.didChangeText()
        }
        editor.setSelectedRange(NSRange(location: (editor.string as NSString).length, length: 0))
        editor.window?.makeFirstResponder(editor)
    }
}

// Folded or not, kept for the next /draw (UserDefaults).
final class DrawPanelFold: ObservableObject {
    @Published var folded = UserDefaults.app.bool(forKey: DrawPanel.foldedKey) { didSet { UserDefaults.app.set(folded, forKey: DrawPanel.foldedKey) } }
}
struct DrawOptionsPanel: View {
    @ObservedObject var discussion: Discussion
    let text: String
    @StateObject private var fold = DrawPanelFold()

    var body: some View {
        let reading = DrawPanel.read(text)
        let model = ModelHub.pictureModel(.imageDraw)
        let defaults = model?.defaults ?? .init()
        let again = Pictures.lastMade(discussion.current.turns)
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: "paintbrush.pointed").font(.system(size: 11)).frame(width: 18, height: 18)
                Text(L("이 Mac에서 그림", "Draw on this Mac")).font(.system(size: 12, weight: .semibold))
                if let model { Text(model.title).font(.system(size: 11)).foregroundColor(.secondary) }
                Spacer()
                Text(L("기본 ", "Default ") + "1:1 · " + PictureOptions().preview(defaults)).font(.system(size: 10)).foregroundColor(.secondary)
                Button(action: { fold.folded.toggle() }) {
                    Image(systemName: fold.folded ? "chevron.up" : "chevron.down").font(.system(size: 10, weight: .semibold)).frame(width: 22, height: 22)
                }
                .buttonStyle(.plainHit).foregroundColor(.secondary)
                .help(fold.folded ? L("옵션 펼치기", "Show the options") : L("접기: 읽은 설정 한 줄만", "Fold: only the reading line"))
            }
            .padding(.horizontal, 4)
            if !reading.completions.isEmpty {
                ForEach(Array(reading.completions.enumerated()), id: \.element.name) { n, option in
                    row(option, highlighted: n == min(discussion.navigation.drawIndex, reading.completions.count - 1)) { DrawPanel.complete(option, $0) }
                }
            } else if !fold.folded {
                HStack(spacing: 4) {
                    Text(L("비율", "Shape")).font(.system(size: 11)).foregroundColor(.secondary).frame(width: 34, alignment: .leading)
                    ForEach(PictureOptions.ratios, id: \.self) { ratio in
                        let on = (reading.typed.settings.ratio ?? "1:1") == ratio && reading.typed.settings.size?.contains("x") != true
                        Button(action: { if let editor = discussion.navigation.mentionEditor { DrawPanel.put("--ar " + ratio, removing: ["ar", "ratio", "aspect"], ratio: true, editor, exactSize: true) } }) {
                            Text(ratio).font(.system(size: 11).monospacedDigit()).padding(.horizontal, 8).frame(minHeight: 22)
                                .background(on ? Color.accentColor.opacity(0.2) : Color.primary.opacity(0.06), in: Capsule())
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plainHit)
                    }
                }
                .padding(.horizontal, 4)
                ForEach(PictureOptions.options, id: \.name) { option in
                    row(option, highlighted: false) { DrawPanel.append(option.typed.trimmingCharacters(in: .whitespaces) + (option.value.isEmpty ? "" : " "), $0) }
                }
                if let again {
                    Button(action: { if let editor = discussion.navigation.mentionEditor { DrawPanel.put(again.again, removing: ["ar", "ratio", "aspect", "size", "seed"], ratio: true, editor) } }) {
                        HStack(spacing: 6) {
                            Image(systemName: "arrow.counterclockwise").font(.system(size: 11))
                            Text(L("방금 그림 이어서", "Like the last picture")).font(.system(size: 12))
                            Text(again.again).font(.system(size: 11).monospaced()).foregroundColor(.secondary)
                        }
                        .padding(.horizontal, 8).frame(height: 26).contentShape(Rectangle())
                    }
                    .buttonStyle(.plainHit).foregroundColor(.accentColor)
                    .help(L("이 채팅의 마지막 그림과 같은 크기와 seed를 넣어요. 하나만 바꿔 비교할 때 써요.", "Adds the last picture's size and seed, to change one thing and compare."))
                }
                if discussion.pendingImages.isEmpty, !Pictures.ordered(discussion.current.turns).isEmpty {
                    Button(action: { if let editor = discussion.navigation.mentionEditor { DrawPanel.put("--from last", removing: ["from"], ratio: false, editor) } }) {
                        HStack(spacing: 6) {
                            Image(systemName: "photo").font(.system(size: 11))
                            Text(L("마지막 사진·그림을 원본으로", "Start from the latest picture")).font(.system(size: 12))
                            Text("--from last").font(.system(size: 11).monospaced()).foregroundColor(.secondary)
                        }
                        .padding(.horizontal, 8).frame(height: 26).contentShape(Rectangle())
                    }
                    .buttonStyle(.plainHit).foregroundColor(.accentColor)
                    .help(L("이 채팅의 마지막 사진이나 그림에서 다시 그려요. 사진을 첨부해도 돼요. 설명은 결과 그림을 영어로 적어요.",
                            "Redraws the chat's latest photo or picture (attaching a photo works too). Describe the result in English."))
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("/draw 16:9 a lighthouse at dusk --hq")
                    Text("/draw a red fox in snow --draft --seed 7")
                }
                .font(.system(size: 11).monospaced()).foregroundColor(.secondary).textSelection(.enabled)
                .padding(.horizontal, 8).padding(.top, 2)
            }
            reading_(reading, defaults)
            Text(reading.completions.isEmpty
                 ? L("누르면 맨 끝에 넣기 · 이 그림에만 적용 · Esc 닫기 · /draw help", "Click to add at the end · for this picture only · Esc to close · /draw help")
                 : L("Tab으로 채우기 · ↑↓ 고르기 · Esc 닫기", "Tab to fill · ↑↓ to move · Esc to close"))
                .font(.system(size: 10)).foregroundColor(.secondary).padding(.horizontal, 8).padding(.top, 2)
        }
        .padding(4)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10))
    }

    // "지금 읽은 설정": what goes to the picture model, or each reason it would not draw.
    private func reading_(_ reading: DrawPanel.Reading, _ defaults: PictureOptions.Defaults) -> some View {
        var typed = reading.typed
        let attached = discussion.pendingImages
        if typed.errors.isEmpty, let why = Discussion.drawSource(typed.settings, attached: attached, turns: discussion.current.turns).1 { typed.errors.append(why) }
        return VStack(alignment: .leading, spacing: 2) {
            if typed.errors.isEmpty {
                Text(L("지금 읽은 설정: ", "Reading: ") + typed.settings.preview(defaults, attached: !attached.isEmpty)).foregroundColor(.green)
                if let waiting = reading.waiting {
                    Text(L("--\(waiting.name) 값을 적어 줘 (\(waiting.range)). 예: \(waiting.value)", "Write the --\(waiting.name) value (\(waiting.range)). E.g. \(waiting.value)"))
                        .foregroundColor(.secondary)
                } else if typed.prompt.isEmpty {
                    Text(L("그릴 내용을 영어로 적어 줘 (한국어도 돼).", "Write what to draw (English works best).")).foregroundColor(.secondary)
                }
            } else {
                ForEach(typed.errors, id: \.self) { Text($0).foregroundColor(.red) }
            }
        }
        .font(.system(size: 11))
        .padding(.horizontal, 8).padding(.vertical, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background((typed.errors.isEmpty ? Color.green : Color.red).opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
    }

    private func row(_ option: PictureOptions.Option, highlighted: Bool, _ pick: @escaping (NSTextView) -> Void) -> some View {
        Button(action: { if let editor = discussion.navigation.mentionEditor { pick(editor) } }) {
            HStack(spacing: 8) {
                Text("--" + option.name).font(.system(size: 12).monospaced()).foregroundColor(.orange).frame(width: 64, alignment: .leading)
                Text(option.summary).font(.system(size: 12)).lineLimit(1)
                Spacer()
                Text(option.range).font(.system(size: 10)).foregroundColor(.secondary)
            }
            .padding(.horizontal, 8).frame(height: 24)
            .background(highlighted ? Color.accentColor.opacity(0.16) : .clear, in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
