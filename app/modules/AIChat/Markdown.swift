import SwiftUI
import AIChatRecords
import AILocalization

// Chat replies in Markdown: headings, tables and rules become their own pieces, the rest stays
// inline text (bold, italics, code, links) with its line breaks. Code fences are left as written.
enum ChatMarkdown {
    enum Block: Equatable {
        case text(String)
        case heading(level: Int, text: String)
        case table(header: [String], rows: [[String]])
        case rule
        // A line of only [그림 N] / [Picture N] markers: the pictures are drawn there. `markers` as written, for a missing picture.
        case pictures([Int], markers: [String])
        // A line of only local image links the chat could not show (Pictures.keptLink): a card with "Load again".
        case missingPictures([MissingPicture])
    }

    // A local image an answer names but the chat could not show: its file name and why (nil: an older answer, not said).
    struct MissingPicture: Equatable {
        var name: String
        var why: String?
    }
    // Loads an answer's missing pictures again (Discussion.reloadPictures) and calls back when done.
    typealias Reload = (@escaping () -> Void) -> Void

    // The local image links a line is made of, when it holds nothing else (web images stay text).
    static func missingPictures(_ line: String) -> [MissingPicture]? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("!["), trimmed.hasSuffix(")") else { return nil }
        let links = Pictures.fileImages(in: trimmed)
        guard !links.isEmpty, links.allSatisfy({ Pictures.localPath($0.path) != nil }) else { return nil }
        var rest = trimmed
        for link in links.reversed() { rest.removeSubrange(link.range) }
        guard rest.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        return links.map { MissingPicture(name: (Pictures.localPath($0.path)! as NSString).lastPathComponent, why: $0.title) }
    }

    // Whether a text has a missing-picture card (outside code fences).
    static func hasMissingPictures(_ text: String) -> Bool {
        text.contains("![") && cachedBlocks(text).contains { if case .missingPictures = $0 { return true } else { return false } }
    }

    static func blocks(_ source: String) -> [Block] {
        let lines = source.components(separatedBy: "\n")
        var blocks: [Block] = []
        var text: [String] = []
        var fence: String?
        func flush() {
            while text.first?.trimmingCharacters(in: .whitespaces).isEmpty == true { text.removeFirst() }
            while text.last?.trimmingCharacters(in: .whitespaces).isEmpty == true { text.removeLast() }
            if !text.isEmpty { blocks.append(.text(text.joined(separator: "\n"))) }
            text = []
        }
        var i = 0
        while i < lines.count {
            let line = lines[i]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if let open = fence {
                text.append(line)
                if trimmed.hasPrefix(open) && trimmed.allSatisfy({ $0 == open.first }) { fence = nil }
                i += 1; continue
            }
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                fence = String(trimmed.prefix(while: { $0 == trimmed.first }))
                text.append(line); i += 1; continue
            }
            if let found = pictureMarkers(line) {
                flush(); blocks.append(.pictures(found.map(\.0), markers: found.map(\.1))); i += 1; continue
            }
            if let missing = missingPictures(line) {
                flush(); blocks.append(.missingPictures(missing)); i += 1; continue
            }
            if let heading = heading(line) {
                flush(); blocks.append(heading); i += 1; continue
            }
            if isRule(line) {
                flush(); blocks.append(.rule); i += 1; continue
            }
            if i + 1 < lines.count, line.contains("|"), let width = separatorWidth(lines[i + 1]) {
                let header = cells(line)
                if header.count == width {
                    var rows: [[String]] = []
                    var j = i + 2
                    while j < lines.count, lines[j].contains("|"), !lines[j].trimmingCharacters(in: .whitespaces).isEmpty {
                        var row = cells(lines[j])
                        if row.count < width { row += Array(repeating: "", count: width - row.count) }
                        rows.append(Array(row.prefix(width)))
                        j += 1
                    }
                    flush(); blocks.append(.table(header: header, rows: rows)); i = j; continue
                }
            }
            text.append(line); i += 1
        }
        flush()
        return blocks
    }

    private static func heading(_ line: String) -> Block? {
        let indent = line.prefix(while: { $0 == " " }).count
        guard indent <= 3 else { return nil }
        let rest = line.dropFirst(indent)
        let level = rest.prefix(while: { $0 == "#" }).count
        guard (1...6).contains(level) else { return nil }
        let after = rest.dropFirst(level)
        guard after.isEmpty || after.first == " " || after.first == "\t" else { return nil }
        var body = after.trimmingCharacters(in: .whitespaces)
        // A closing run of # is decoration.
        let closing = body.reversed().prefix(while: { $0 == "#" }).count
        if closing > 0, closing == body.count || body.dropLast(closing).last == " " {
            body = String(body.dropLast(closing)).trimmingCharacters(in: .whitespaces)
        }
        return .heading(level: level, text: body)
    }

    // The markers Pictures.harvest leaves where a picture was, when they are all the line holds.
    // A marker inside a sentence stays text.
    static func pictureMarkers(_ line: String) -> [(Int, String)]? {
        let ns = line as NSString, all = NSRange(location: 0, length: ns.length)
        guard markerLine.firstMatch(in: line, range: all) != nil else { return nil }
        return marker.matches(in: line, range: all).compactMap { match in
            Int(ns.substring(with: match.range(at: 1))).map { ($0, ns.substring(with: match.range)) }
        }
    }
    private static let marker = try! NSRegularExpression(pattern: "\\[(?:그림|Picture) (\\d+)\\]")
    private static let markerLine = try! NSRegularExpression(pattern: "^[ \\t]*(?:\\[(?:그림|Picture) \\d+\\][ \\t]*)+$")

    // The final answer's own pictures, plus named team pictures using localized [Picture N] markers (the Mac's
    // transcript and the phone page show the same ones).
    static func finalPictures(_ turn: ChatTurn, final: String) -> [ChatImage] {
        var pictures = turn.finalImages ?? []
        let ns = final as NSString
        let named = marker.matches(in: final, range: NSRange(location: 0, length: ns.length)).map { "picture-" + ns.substring(with: $0.range(at: 1)) + ".png" }
        for name in named {
            if let image = turn.entries.flatMap({ $0.images ?? [] }).first(where: { $0.name == name }),
               !pictures.contains(where: { $0.id == image.id }) { pictures.append(image) }
        }
        return pictures
    }

    // Picture file names the text has a place for (picture-N.png, as Pictures.harvest names them).
    static func placedPictures(_ text: String) -> Set<String> {
        Set(cachedBlocks(text).flatMap { block -> [String] in
            if case .pictures(let numbers, _) = block { return numbers.map { "picture-\($0).png" } }
            return []
        })
    }

    private static func isRule(_ line: String) -> Bool {
        let marks = line.filter { $0 != " " && $0 != "\t" }
        guard line.prefix(while: { $0 == " " }).count <= 3, marks.count >= 3, let mark = marks.first, "-*_".contains(mark) else { return false }
        return marks.allSatisfy { $0 == mark }
    }

    // The |---|:---:| line under a table's header; its number of columns.
    private static func separatorWidth(_ line: String) -> Int? {
        guard line.contains("|") else { return nil }
        let parts = cells(line)
        guard !parts.isEmpty else { return nil }
        for part in parts {
            var core = Substring(part)
            if core.first == ":" { core = core.dropFirst() }
            if core.last == ":" { core = core.dropLast() }
            guard !core.isEmpty, core.allSatisfy({ $0 == "-" }) else { return nil }
        }
        return parts.count
    }

    // Splits a table line on | outside code and not escaped.
    static func cells(_ line: String) -> [String] {
        var row = line.trimmingCharacters(in: .whitespaces)
        if row.hasPrefix("|") { row.removeFirst() }
        if row.hasSuffix("|") && !row.hasSuffix("\\|") { row.removeLast() }
        var cells: [String] = [], current = "", code = 0
        var chars = Array(row)[...]
        while let c = chars.popFirst() {
            if c == "\\", chars.first == "|" {
                current.append("|"); chars.removeFirst()
            } else if c == "`" {
                var run = 1
                while chars.first == "`" { run += 1; chars.removeFirst() }
                current += String(repeating: "`", count: run)
                code = code == 0 ? run : (code == run ? 0 : code)
            } else if c == "|" && code == 0 {
                cells.append(current.trimmingCharacters(in: .whitespaces)); current = ""
            } else {
                current.append(c)
            }
        }
        cells.append(current.trimmingCharacters(in: .whitespaces))
        return cells
    }

    // One ~ alone is not strikethrough in a chat reply: "2~4GB … 10~20s" stays as written.
    // ~~ pairs still strike through, and code is left untouched.
    static func escapingSingleTildes(_ text: String) -> String {
        var out = ""
        var chars = Array(text)[...]
        while let c = chars.popFirst() {
            if c == "\\", let next = chars.first {
                out.append(c); out.append(next); chars.removeFirst()
            } else if c == "`" {
                var run = 1
                while chars.first == "`" { run += 1; chars.removeFirst() }
                let ticks = String(repeating: "`", count: run)
                let rest = String(chars)
                if let close = closingTicks(rest, run: run) {
                    out += ticks + rest[..<close.lowerBound] + ticks
                    chars = Array(rest[close.upperBound...])[...]
                } else {
                    out += ticks
                }
            } else if c == "~" {
                var run = 1
                while chars.first == "~" { run += 1; chars.removeFirst() }
                out += run == 1 ? "\\~" : String(repeating: "~", count: run)
            } else {
                out.append(c)
            }
        }
        return out
    }

    // The next run of exactly `run` backticks.
    private static func closingTicks(_ text: String, run: Int) -> Range<String.Index>? {
        var index = text.startIndex
        while index < text.endIndex {
            if text[index] == "`" {
                var end = index
                while end < text.endIndex && text[end] == "`" { end = text.index(after: end) }
                if text.distance(from: index, to: end) == run { return index..<end }
                index = end
            } else {
                index = text.index(after: index)
            }
        }
        return nil
    }

    // Bold, italics, code and links; line breaks are kept.
    static func inline(_ text: String) -> AttributedString {
        if let cached = inlineCache.object(forKey: text as NSString) { return cached.value }
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        let parsed = (try? AttributedString(markdown: escapingSingleTildes(text), options: options)) ?? AttributedString(text)
        inlineCache.setObject(Parsed(parsed), forKey: text as NSString)
        return parsed
    }

    // Parsed replies are kept, so redrawing or resizing a long chat does not parse every reply again.
    // Keyed by the text itself: a reply that changes (while it streams) is simply a new entry.
    static func cachedBlocks(_ text: String) -> [Block] {
        if let cached = blockCache.object(forKey: text as NSString) { return cached.value }
        let parsed = blocks(text)
        blockCache.setObject(Parsed(parsed), forKey: text as NSString)
        return parsed
    }

    private final class Parsed<Value> {
        let value: Value
        init(_ value: Value) { self.value = value }
    }
    private static let blockCache: NSCache<NSString, Parsed<[Block]>> = {
        let cache = NSCache<NSString, Parsed<[Block]>>()
        cache.countLimit = 500
        return cache
    }()
    private static let inlineCache: NSCache<NSString, Parsed<AttributedString>> = {
        let cache = NSCache<NSString, Parsed<AttributedString>>()
        cache.countLimit = 5000
        return cache
    }()
}

// A reply drawn from its Markdown blocks. Font, line spacing and selection come from the caller.
struct MarkdownText: View {
    let text: String
    var size: CGFloat = 13
    var highlight = FindHighlight()   // ⌘F words
    var pictures: [ChatImage] = []    // the reply's pictures, drawn where their markers are
    var reload: ChatMarkdown.Reload?  // "Load again" on missing pictures (nil: no button)

    var body: some View {
        let blocks = ChatMarkdown.cachedBlocks(text)
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                switch block {
                case .text(let body):
                    Text(highlight.apply(ChatMarkdown.inline(body))).frame(maxWidth: .infinity, alignment: .leading)
                case .heading(let level, let body):
                    Text(highlight.apply(ChatMarkdown.inline(body)))
                        .font(.system(size: size + CGFloat(max(0, 4 - level) * 2), weight: level <= 2 ? .bold : .semibold))
                        .padding(.top, level <= 2 ? 6 : 2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                case .table(let header, let rows):
                    table(header, rows)
                case .rule:
                    Divider().padding(.vertical, 4)
                case .pictures(let numbers, let markers):
                    pictureRow(numbers, markers)
                case .missingPictures(let missing):
                    MissingPictures(missing: missing, reload: reload)
                }
            }
        }
    }

    // Found pictures side by side; a marker whose picture is missing or cannot be read stays as written
    // (the picture is still listed under the reply).
    @ViewBuilder private func pictureRow(_ numbers: [Int], _ markers: [String]) -> some View {
        let side: CGFloat = numbers.count == 1 ? 480 : 300
        let found = numbers.map { n in pictures.first { $0.name == "picture-\(n).png" && AttachmentThumbnail.thumbnail($0.url, size: side) != nil } }
        if found.allSatisfy({ $0 == nil }) {
            Text(markers.joined(separator: " ")).frame(maxWidth: .infinity, alignment: .leading)
        } else {
            HStack(alignment: .top, spacing: 8) {
                ForEach(Array(found.enumerated()), id: \.offset) { k, item in
                    if let item { InlinePicture(item: item, maxSide: side) } else { Text(k < markers.count ? markers[k] : "") }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func table(_ header: [String], _ rows: [[String]]) -> some View {
        Grid(alignment: .topLeading, horizontalSpacing: 14, verticalSpacing: 6) {
            GridRow {
                ForEach(Array(header.enumerated()), id: \.offset) { _, cell in
                    Text(ChatMarkdown.inline(cell)).fontWeight(.semibold)
                }
            }
            Divider()
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                GridRow {
                    ForEach(Array(row.enumerated()), id: \.offset) { _, cell in
                        Text(highlight.apply(ChatMarkdown.inline(cell)))
                    }
                }
            }
        }
        .padding(10)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.6))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.25)))
        .cornerRadius(8)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// Local images an answer names that the chat could not show: which and why, and a button that looks for them again
// (the file may exist now, or the folder may have been added). One button loads every missing picture of the answer.
struct MissingPictures: View {
    let missing: [ChatMarkdown.MissingPicture]
    let reload: ChatMarkdown.Reload?
    @StateObject private var state = Loading()   // (no @State: this Mac's Command Line Tools cannot build its macro)
    final class Loading: ObservableObject { @Published var on = false }

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            Image(systemName: "photo").foregroundColor(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                ForEach(Array(missing.enumerated()), id: \.offset) { _, item in
                    Text(Pictures.refusedLine(item.name, item.why)).lineLimit(2)
                }
            }
            .font(.system(size: 12)).foregroundColor(.secondary)
            Spacer(minLength: 8)
            if let reload {
                Button(state.on ? L("불러오는 중…", "Loading…") : L("그림 다시 불러오기", "Load picture again")) {
                    state.on = true
                    reload { [state] in state.on = false }
                }
                .controlSize(.small).disabled(state.on)
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 7)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
