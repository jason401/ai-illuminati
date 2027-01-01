import Cocoa
import Darwin
import PDFKit
import SwiftUI
import WebKit
import AILocalization
import AIWorkspace

// A file's tab in the right panel (FileLinks.swift opens it): its path and buttons on top, then the file read only as
// its kind draws it. Read again when the file changes (checked each second while the tab shows), and only while the
// chat may still show it (FileAccess); nothing here writes the file.
struct FileViewer: View {
    let discussion: Discussion   // for opening links and the folders; not observed
    let tab: FileTab
    @StateObject private var document: FileDocument

    // A document's folder, for its relative links and pictures, and the folders its pictures may come from.
    struct Place: Equatable {
        let folder: URL
        let roots: [String]
    }

    init(discussion: Discussion, tab: FileTab) {
        self.discussion = discussion
        self.tab = tab
        _document = StateObject(wrappedValue: FileDocument(tab.path) { [weak discussion] in discussion.map { FileTabs.allowed(tab, in: $0) } ?? false })
    }

    var body: some View {
        let url = URL(fileURLWithPath: tab.path)
        VStack(spacing: 0) {
            FileHeader(document: document, crumbs: Self.crumbs(tab, roots: roots))
            Divider().opacity(0.5)
            content(url).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onAppear { document.watch(true) }
        .onDisappear { document.watch(false) }
    }

    private var roots: [String] {
        discussion.conversations.first { $0.id == tab.room }.map(FileAccess.roots) ?? []
    }

    @ViewBuilder private func content(_ url: URL) -> some View {
        switch document.content {
        case .loading: ProgressView().controlSize(.small)
        case .text(let text, let cut):
            if document.kind == .markdown {
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        if cut { FileNote(text: L("파일이 커서 앞부분만 보여요.", "A large file: only its beginning is shown.")) }
                        MarkdownText(text: text, size: 14, document: Place(folder: url.deletingLastPathComponent(), roots: roots))
                            .textSelection(.enabled)
                    }
                    .padding(.horizontal, 18).padding(.vertical, 14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                CodeText(text: text, ext: url.pathExtension.lowercased(), cut: cut)
            }
        case .table(let rows, let cut): CSVTable(rows: rows, cut: cut)
        case .image(let image): ImagePane(image: image)
        case .pdf(let pdf): PDFPane(pdf: pdf)
        case .html: SafeWebPage(url: url, version: document.version) { FileTabs.open($0.path, in: discussion) }
        case .other: FileMessage(icon: document.kind.icon, title: tab.name, text: L("이 형식은 여기서 보여 주지 않아요.", "This kind of file is not shown here."), document: document)
        case .missing: FileMessage(icon: "questionmark.folder", title: L("파일을 찾을 수 없어요", "File not found"), text: tab.path, document: document)
        case .unreadable: FileMessage(icon: "exclamationmark.triangle", title: L("파일을 읽지 못했어요", "Could not read the file"), text: tab.path, document: document)
        case .refused: FileMessage(icon: "lock", title: L("이 채팅에서 더는 볼 수 없는 파일이에요", "This chat can no longer show this file"),
                                   text: L("채팅 폴더나 프로젝트 폴더 밖이에요.", "It is outside the chat's and project's folders."), document: nil)
        }
    }

    // The path shown on top: from the folder it is in (the chat's files, the project's folder), each folder a step.
    static func crumbs(_ tab: FileTab, roots: [String]) -> [String] {
        let real = roots.compactMap { root in FileAccess.realPath(root).map { (root, $0) } }
        if let (root, top) = real.filter({ tab.path.hasPrefix($0.1 + "/") }).max(by: { $0.1.count < $1.1.count }) {
            let first = root.hasSuffix(".work/files") ? L("채팅 파일", "Chat files") : (root as NSString).lastPathComponent
            return [first] + tab.path.dropFirst(top.count + 1).split(separator: "/").map(String.init)
        }
        if tab.picture { return [L("채팅 그림", "Chat pictures"), tab.name] }
        return Array(tab.path.split(separator: "/").suffix(3).map(String.init))
    }
}

// What a file tab shows, read off the main thread; `version` is bumped at each reading so the views load it again.
final class FileDocument: ObservableObject {
    enum Content {
        case loading, missing, unreadable, refused, other, html
        case text(String, cut: Bool)
        case table([[String]], cut: Bool)
        case image(NSImage)
        case pdf(PDFDocument)
    }
    struct Stamp: Equatable { var device: Int32, inode: UInt64, size: Int64, modified: Double }

    static let textLimit = 2_000_000, tableRows = 5_000

    let path: String
    let kind: FileLinks.Kind
    @Published private(set) var content: Content = .loading
    @Published private(set) var version = 0
    @Published private(set) var apps: [URL] = []   // what "열기 ▾" offers, the default first
    private let allowed: () -> Bool
    private var stamp: Stamp?
    private var timer: Timer?
    private var generation = 0

    init(_ path: String, allowed: @escaping () -> Bool) {
        self.path = path
        self.kind = FileLinks.Kind(path)
        self.allowed = allowed
        load()
    }
    deinit { timer?.invalidate() }

    func load() {
        generation += 1
        let wanted = generation, path = path, kind = kind
        guard allowed() else { content = .refused; stamp = nil; return }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let stamp = Self.stamp(path), read = Self.read(path, kind)
            let apps = NSWorkspace.shared.urlsForApplications(toOpen: URL(fileURLWithPath: path))
            DispatchQueue.main.async {
                guard let self, wanted == self.generation else { return }
                self.stamp = stamp; self.content = read; self.apps = apps; self.version += 1
            }
        }
    }

    // While the tab shows: a change of the file (written in place or replaced by a new one) reads it again; a folder
    // unlinked since hides it.
    func watch(_ on: Bool) {
        timer?.invalidate(); timer = nil
        guard on else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.check() }
        check()
    }

    private func check() {
        guard allowed() else {
            if case .refused = content {} else { generation += 1; content = .refused; stamp = nil }
            return
        }
        if case .refused = content { load(); return }
        if Self.stamp(path) != stamp { load() }
    }

    static func stamp(_ path: String) -> Stamp? {
        var info = stat()
        guard stat(path, &info) == 0 else { return nil }
        return Stamp(device: info.st_dev, inode: info.st_ino, size: info.st_size,
                     modified: Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) / 1e9)
    }

    static func read(_ path: String, _ kind: FileLinks.Kind) -> Content {
        let url = URL(fileURLWithPath: path)
        guard FileManager.default.fileExists(atPath: path) else { return .missing }
        switch kind {
        case .markdown, .text, .csv:
            guard let handle = try? FileHandle(forReadingFrom: url) else { return .unreadable }
            defer { try? handle.close() }
            let data = (try? handle.read(upToCount: textLimit + 1)) ?? Data()
            let cut = data.count > textLimit
            let text = String(decoding: data.prefix(textLimit), as: UTF8.self)
            guard kind == .csv else { return .text(text, cut: cut) }
            let rows = CSVTable.parse(text, separator: url.pathExtension.lowercased() == "tsv" ? "\t" : ",", limit: tableRows + 1)
            return .table(Array(rows.prefix(tableRows)), cut: cut || rows.count > tableRows)
        case .image: return NSImage(contentsOf: url).map(Content.image) ?? .unreadable
        case .pdf: return PDFDocument(url: url).map(Content.pdf) ?? .unreadable
        case .html: return .html
        case .other: return .other
        }
    }
}

// The path (its folders as steps), then Open in ▾, Finder, Copy path and Reload.
private struct FileHeader: View {
    @ObservedObject var document: FileDocument
    let crumbs: [String]

    var body: some View {
        let url = URL(fileURLWithPath: document.path)
        HStack(spacing: 6) {
            Text(crumbs.joined(separator: "  ›  ")).font(.system(size: 11)).foregroundColor(.secondary)
                .lineLimit(1).truncationMode(.head).help(document.path)
                .frame(maxWidth: .infinity, alignment: .leading)
            Menu {
                Button(L("기본 앱으로 열기", "Open in its app")) { NSWorkspace.shared.open(url) }
                if document.apps.count > 1 {
                    Divider()
                    ForEach(document.apps.prefix(10), id: \.self) { app in
                        Button(FileManager.default.displayName(atPath: app.path)) {
                            NSWorkspace.shared.open([url], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
                        }
                    }
                }
            } label: {
                Text(L("열기", "Open")).font(.system(size: 11))
            }
            .menuStyle(.borderlessButton).fixedSize()
            .help(L("다른 앱에서 열기", "Open in another app"))
            tool("folder", L("Finder에서 보기", "Show in Finder")) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            tool("doc.on.doc", L("경로 복사", "Copy path")) {
                NSPasteboard.general.clearContents(); NSPasteboard.general.setString(document.path, forType: .string)
            }
            tool("arrow.clockwise", L("다시 읽기", "Reload")) { document.load() }
        }
        .padding(.horizontal, 12).frame(height: 32)
    }

    private func tool(_ icon: String, _ name: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: icon).font(.system(size: 11)).frame(width: 22, height: 22).contentShape(Rectangle()) }
            .buttonStyle(.plainHit).foregroundColor(.secondary)
            .help(name).accessibilityLabel(name)
    }
}

private struct FileNote: View {
    let text: String
    var body: some View { Text(text).font(.system(size: 11)).foregroundColor(.orange) }
}

// Missing, unreadable or not shown here: what it is, and Finder / its app / look again.
private struct FileMessage: View {
    let icon: String
    let title: String
    let text: String
    let document: FileDocument?

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: icon).font(.system(size: 28)).foregroundColor(.secondary)
            Text(title).font(.system(size: 13, weight: .semibold))
            Text(text).font(.system(size: 11)).foregroundColor(.secondary).multilineTextAlignment(.center).textSelection(.enabled)
            if let document {
                HStack(spacing: 12) {
                    Button(L("다시 확인", "Check again")) { document.load() }
                    if FileManager.default.fileExists(atPath: document.path) {
                        Button(L("기본 앱으로 열기", "Open in its app")) { NSWorkspace.shared.open(URL(fileURLWithPath: document.path)) }
                    }
                }
                .buttonStyle(.link).font(.system(size: 12))
            }
        }
        .padding(24)
    }
}

// A document's picture lines: each local picture the chat may show (relative to the document), as large as fits.
struct DocumentImages: View {
    let paths: [String]
    let place: FileViewer.Place

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            ForEach(paths, id: \.self) { written in
                let path = Pictures.localPath(written).map { $0.hasPrefix("/") ? $0 : place.folder.appendingPathComponent($0).standardizedFileURL.path }
                if let path, case .allowed(let real) = FileAccess.check(path, roots: place.roots),
                   let image = AttachmentThumbnail.thumbnail(URL(fileURLWithPath: real), size: 640) {
                    Image(nsImage: image).resizable().aspectRatio(contentMode: .fit)
                        .frame(maxWidth: min(image.size.width / 2, 640))
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        .help(written)
                } else {
                    Label((written as NSString).lastPathComponent, systemImage: "photo").font(.system(size: 12)).foregroundColor(.secondary)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// Code and plain text: line numbers, a few colors (keywords, strings, comments), long lines scroll sideways or wrap.
private struct CodeText: View {
    let text: String
    let ext: String
    let cut: Bool
    @StateObject private var state = Wrap()
    final class Wrap: ObservableObject { @Published var on = false }
    static let shownLines = 5_000

    var body: some View {
        let lines = text.components(separatedBy: "\n")
        let shown = lines.prefix(Self.shownLines).joined(separator: "\n")
        let more = cut || lines.count > Self.shownLines
        VStack(spacing: 0) {
            HStack {
                if more { FileNote(text: L("처음 \(min(lines.count, Self.shownLines))줄만 보여요.", "Only the first \(min(lines.count, Self.shownLines)) lines are shown.")) }
                Spacer()
                Toggle(L("줄바꿈", "Wrap"), isOn: $state.on).toggleStyle(.checkbox).font(.system(size: 11))
            }
            .padding(.horizontal, 12).padding(.vertical, 4)
            ScrollView(state.on ? [.vertical] : [.vertical, .horizontal]) {
                HStack(alignment: .top, spacing: 10) {
                    if !state.on {
                        Text((1...max(1, min(lines.count, Self.shownLines))).map(String.init).joined(separator: "\n"))
                            .foregroundColor(.secondary.opacity(0.7)).multilineTextAlignment(.trailing)
                    }
                    Text(CodeColors.color(shown, ext: ext)).textSelection(.enabled)
                        .fixedSize(horizontal: !state.on, vertical: false)
                }
                .font(.system(size: 12, design: .monospaced))
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

enum CodeColors {
    static let keywords: Set<String> = ["func", "let", "var", "if", "else", "for", "while", "return", "import", "class", "struct", "enum",
                                        "def", "from", "in", "true", "false", "nil", "null", "None", "True", "False", "const", "function",
                                        "switch", "case", "break", "continue", "try", "catch", "throw", "async", "await", "public", "private",
                                        "static", "self", "this", "new", "package", "interface", "type", "fn", "use", "mut", "impl", "pub",
                                        "do", "then", "fi", "elif", "export", "local", "guard", "lambda", "with", "as", "not", "and", "or"]
    static let hashComments: Set<String> = ["py", "sh", "zsh", "bash", "yaml", "yml", "toml", "rb", "r", "pl", "conf", "cfg", "env", "jl", "gitignore"]

    // Colors only (the text is unchanged); above 300 KB the text stays plain.
    static func color(_ text: String, ext: String) -> AttributedString {
        var out = AttributedString(text)
        guard text.utf16.count < 300_000 else { return out }
        let ns = text as NSString, all = NSRange(location: 0, length: ns.length)
        func paint(_ regex: NSRegularExpression, _ color: Color) {
            for match in regex.matches(in: text, range: all) {
                if let range = Range(match.range, in: out) { out[range].foregroundColor = color }
            }
        }
        paint(word, .purple)
        paint(number, .orange)
        paint(string, .red)
        paint(hashComments.contains(ext) ? hashComment : slashComment, .green)
        return out
    }
    private static let word = try! NSRegularExpression(pattern: "\\b(?:" + keywords.sorted().joined(separator: "|") + ")\\b")
    private static let number = try! NSRegularExpression(pattern: "\\b\\d+(?:\\.\\d+)?\\b")
    private static let string = try! NSRegularExpression(pattern: #""(?:[^"\\\n]|\\.)*"|'(?:[^'\\\n]|\\.)*'"#)
    private static let slashComment = try! NSRegularExpression(pattern: #"//[^\n]*|/\*[\s\S]*?\*/"#)
    private static let hashComment = try! NSRegularExpression(pattern: #"(?m)(?:^|(?<=\s))#[^\n]*"#)
}

// CSV (or TSV) as a table: the first row stays on top, quoted commas, line breaks and "" read as one cell; cells are
// shown as written (a formula is text).
struct CSVTable: View {
    let rows: [[String]]
    let cut: Bool

    static func parse(_ text: String, separator: Character = ",", limit: Int = .max) -> [[String]] {
        var rows: [[String]] = [], row: [String] = [], cell = "", quoted = false, afterQuote = false
        var chars = text.makeIterator()
        while let c = chars.next() {
            if quoted {
                if c == "\"" { quoted = false; afterQuote = true } else { cell.append(c) }
                continue
            }
            if c == "\"" {
                if afterQuote { cell.append("\""); quoted = true; afterQuote = false }   // "" inside quotes
                else if cell.isEmpty { quoted = true }
                else { cell.append(c) }
                continue
            }
            afterQuote = false
            if c == separator { row.append(cell); cell = "" }
            else if c == "\n" || c == "\r\n" || c == "\r" {
                row.append(cell); rows.append(row); row = []; cell = ""
                if rows.count >= limit { return rows }
            } else { cell.append(c) }
        }
        if !cell.isEmpty || !row.isEmpty { row.append(cell); rows.append(row) }
        return rows
    }

    var body: some View {
        let count = rows.map(\.count).max() ?? 0
        let widths = (0..<count).map { column in
            min(280, max(44, CGFloat(rows.prefix(200).map { column < $0.count ? $0[column].count : 0 }.max() ?? 0) * 7 + 16))
        }
        VStack(alignment: .leading, spacing: 0) {
            if cut { FileNote(text: L("앞의 \(rows.count)행만 보여요.", "Only the first \(rows.count) rows are shown.")).padding(8) }
            ScrollView([.vertical, .horizontal]) {
                LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                    Section(header: line(rows.first ?? [], widths, header: true)) {
                        ForEach(Array(rows.dropFirst().enumerated()), id: \.offset) { n, row in
                            line(row, widths, header: false).background(n % 2 == 1 ? Color.primary.opacity(0.03) : Color.clear)
                        }
                    }
                }
            }
        }
    }

    private func line(_ row: [String], _ widths: [CGFloat], header: Bool) -> some View {
        HStack(spacing: 0) {
            ForEach(widths.indices, id: \.self) { i in
                Text(i < row.count ? row[i] : "").font(.system(size: 12, weight: header ? .semibold : .regular))
                    .lineLimit(header ? 1 : 3).textSelection(.enabled)
                    .frame(width: widths[i], alignment: .leading).padding(.vertical, 4).padding(.horizontal, 6)
                Divider().opacity(0.4)
            }
        }
        .background(header ? Color(nsColor: .windowBackgroundColor) : Color.clear)
        .overlay(alignment: .bottom) { Divider().opacity(0.4) }
    }
}

// A picture: fitted at first, then zoomed with the buttons, a pinch or ⌘ and the scroll wheel; scrolled around when larger.
private struct ImagePane: View {
    let image: NSImage
    @StateObject private var zoom = ImageZoom()

    var body: some View {
        VStack(spacing: 0) {
            ZoomableImage(image: image, zoom: zoom).frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider().opacity(0.5)
            HStack(spacing: 10) {
                Text("\(Int(image.size.width))×\(Int(image.size.height)) · \(Int((zoom.scale * 100).rounded()))%")
                    .font(.system(size: 11).monospacedDigit()).foregroundColor(.secondary)
                Spacer()
                Button(L("맞춤", "Fit")) { zoom.fit() }
                Button("100%") { zoom.set(1) }
                Button(action: { zoom.set(zoom.scale / 1.25) }) { Image(systemName: "minus.magnifyingglass") }.help(L("축소", "Zoom out"))
                Button(action: { zoom.set(zoom.scale * 1.25) }) { Image(systemName: "plus.magnifyingglass") }.help(L("확대", "Zoom in"))
            }
            .buttonStyle(.plainHit).font(.system(size: 11)).foregroundColor(.secondary)
            .padding(.horizontal, 12).frame(height: 28)
        }
    }
}

final class ImageZoom: ObservableObject {
    weak var scroll: NSScrollView?
    @Published var scale: CGFloat = 1

    func set(_ value: CGFloat) {
        guard let scroll else { return }
        scroll.magnification = min(max(value, scroll.minMagnification), scroll.maxMagnification)
        scale = scroll.magnification
    }
    func fit() {
        guard let scroll, let size = scroll.documentView?.frame.size, size.width > 0, size.height > 0 else { return }
        let room = scroll.contentSize
        set(min(1, room.width / size.width, room.height / size.height))
    }
}

// A picture smaller than the pane stays in its middle (NSClipView keeps it at the bottom left).
private final class CenteringClip: NSClipView {
    override func constrainBoundsRect(_ proposed: NSRect) -> NSRect {
        var rect = super.constrainBoundsRect(proposed)
        guard let document = documentView else { return rect }
        if rect.width > document.frame.width { rect.origin.x = (document.frame.width - rect.width) / 2 }
        if rect.height > document.frame.height { rect.origin.y = (document.frame.height - rect.height) / 2 }
        return rect
    }
}

private struct ZoomableImage: NSViewRepresentable {
    let image: NSImage
    let zoom: ImageZoom

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true; scroll.hasHorizontalScroller = true; scroll.autohidesScrollers = true
        scroll.allowsMagnification = true; scroll.minMagnification = 0.05; scroll.maxMagnification = 16
        scroll.drawsBackground = false
        scroll.contentView = CenteringClip()
        let view = NSImageView(frame: NSRect(origin: .zero, size: image.size))
        view.image = image; view.imageScaling = .scaleAxesIndependently
        scroll.documentView = view
        zoom.scroll = scroll
        NotificationCenter.default.addObserver(forName: NSScrollView.didEndLiveMagnifyNotification, object: scroll, queue: .main) { [weak zoom] _ in
            zoom?.scale = scroll.magnification
        }
        DispatchQueue.main.async { zoom.fit() }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let view = scroll.documentView as? NSImageView, view.image !== image else { return }
        view.image = image; view.frame = NSRect(origin: .zero, size: image.size)
        DispatchQueue.main.async { zoom.fit() }
    }
}

// A PDF, read only: its pages drawn as pictures one under the other (nothing in it runs: no links, forms or actions),
// the page in view and the count, zoom and fit width. Text is selected in its own app ("열기 ▾").
private struct PDFPane: View {
    let pdf: PDFDocument
    @StateObject private var state = PDFState()

    final class PDFState: ObservableObject {
        @Published var zoom: CGFloat = 1   // 1: the panel's width
        @Published var page = 1
        @Published var jump: Int?
        func go(_ by: Int, count: Int) { let next = min(max(1, page + by), max(1, count)); page = next; jump = next }
        func zoom(_ by: CGFloat) { zoom = min(max(zoom * by, 0.25), 6) }
    }

    var body: some View {
        VStack(spacing: 0) {
            GeometryReader { geometry in
                let width = max(80, (geometry.size.width - 24) * state.zoom)
                ScrollViewReader { proxy in
                    ScrollView(state.zoom > 1 ? [.vertical, .horizontal] : [.vertical]) {
                        LazyVStack(spacing: 10) {
                            ForEach(0..<pdf.pageCount, id: \.self) { index in
                                PDFPageImage(page: pdf.page(at: index), width: width)
                                    .id(index + 1)
                                    .onAppear { if state.jump == nil { state.page = index + 1 } }
                            }
                        }
                        .padding(12)
                    }
                    .onChange(of: state.jump) { target in
                        guard let target else { return }
                        proxy.scrollTo(target, anchor: .top)
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { state.jump = nil }
                    }
                }
            }
            Divider().opacity(0.5)
            HStack(spacing: 10) {
                Button(action: { state.go(-1, count: pdf.pageCount) }) { Image(systemName: "chevron.up") }.help(L("이전 쪽", "Previous page"))
                Text("\(state.page) / \(pdf.pageCount)").font(.system(size: 11).monospacedDigit())
                Button(action: { state.go(1, count: pdf.pageCount) }) { Image(systemName: "chevron.down") }.help(L("다음 쪽", "Next page"))
                Spacer()
                Text("\(Int((state.zoom * 100).rounded()))%").font(.system(size: 11).monospacedDigit())
                Button(L("폭 맞춤", "Fit width")) { state.zoom = 1 }
                Button(action: { state.zoom(1 / 1.25) }) { Image(systemName: "minus.magnifyingglass") }.help(L("축소", "Zoom out"))
                Button(action: { state.zoom(1.25) }) { Image(systemName: "plus.magnifyingglass") }.help(L("확대", "Zoom in"))
            }
            .buttonStyle(.plainHit).font(.system(size: 11)).foregroundColor(.secondary)
            .padding(.horizontal, 12).frame(height: 28)
        }
    }
}

// One page as a picture `width` points wide (drawn at twice that, kept for the same page and width).
private struct PDFPageImage: View {
    let page: PDFPage?
    let width: CGFloat
    private static let cache: NSCache<NSString, NSImage> = { let c = NSCache<NSString, NSImage>(); c.countLimit = 60; return c }()

    var body: some View {
        let box = page?.bounds(for: .mediaBox) ?? CGRect(x: 0, y: 0, width: 612, height: 792)
        let height = width * box.height / max(box.width, 1)
        Group {
            if let page, let image = Self.image(page, width: width, height: height) {
                Image(nsImage: image).resizable().interpolation(.high)
            } else {
                Color.white
            }
        }
        .frame(width: width, height: height)
        .shadow(color: .black.opacity(0.25), radius: 3, y: 1)
    }

    private static func image(_ page: PDFPage, width: CGFloat, height: CGFloat) -> NSImage? {
        let key = "\(ObjectIdentifier(page).hashValue)|\(Int(width))" as NSString
        if let cached = cache.object(forKey: key) { return cached }
        let image = page.thumbnail(of: NSSize(width: width * 2, height: height * 2), for: .mediaBox)
        cache.setObject(image, forKey: key)
        return image
    }
}

// Local HTML: JavaScript off, nothing loaded from the network (only file: URLs pass), no cookies or storage kept.
// A link to a local file opens it as a tab (FileLinks); every other navigation is cancelled.
struct SafeWebPage: NSViewRepresentable {
    let url: URL
    let version: Int
    let open: (URL) -> Void

    static let rules = #"[{"trigger":{"url-filter":".*"},"action":{"type":"block"}},{"trigger":{"url-filter":"^file:"},"action":{"type":"ignore-previous-rules"}}]"#
    // Compiled once into a store in the temporary folder (not the user's WebKit data).
    private static var compiled: WKContentRuleList?
    static func ruleList(_ done: @escaping (WKContentRuleList?) -> Void) {
        if let compiled { return done(compiled) }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ai-illuminati-web-rules", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        guard let store = WKContentRuleListStore(url: folder) else { return done(nil) }
        store.compileContentRuleList(forIdentifier: "local-only", encodedContentRuleList: rules) { list, _ in
            DispatchQueue.main.async { compiled = list; done(list) }
        }
    }

    func makeCoordinator() -> Guard { Guard(open: open) }

    final class Guard: NSObject, WKNavigationDelegate {
        let open: (URL) -> Void
        var version = -1
        init(open: @escaping (URL) -> Void) { self.open = open }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            guard let target = action.request.url else { return decisionHandler(.cancel) }
            if action.navigationType == .linkActivated {
                if target.isFileURL { open(target) }
                return decisionHandler(.cancel)
            }
            decisionHandler(target.isFileURL || target.absoluteString == "about:blank" ? .allow : .cancel)
        }
    }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        let web = WKWebView(frame: .zero, configuration: config)
        web.navigationDelegate = context.coordinator
        return web
    }

    func updateNSView(_ web: WKWebView, context: Context) {
        guard context.coordinator.version != version else { return }
        context.coordinator.version = version
        let url = url
        Self.ruleList { list in
            // No rules, no page: without them it could reach the network.
            guard let list else {
                let source = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
                let escaped = source.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
                web.loadHTMLString("<pre style='white-space:pre-wrap;font:12px monospace'>\(escaped)</pre>", baseURL: nil)
                return
            }
            web.configuration.userContentController.removeAllContentRuleLists()
            web.configuration.userContentController.add(list)
            web.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        }
    }
}

// The chat's Files tab: what is in its folder (subfolders too; hidden, temporary and linked items left out), newest
// first or by name, with a search. A row opens the file as a tab. The folder is never made to show it.
struct ChatFilesPanel: View {
    let discussion: Discussion
    let folder: URL
    @StateObject private var list = ChatFileList()

    var body: some View {
        let shown = list.shown
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text(L("이 채팅의 파일 \(list.items.count)개", "\(list.items.count) files in this chat")).font(.system(size: 13, weight: .semibold))
                Spacer()
                Button(action: { NSWorkspace.shared.activateFileViewerSelecting([folder]) }) { Image(systemName: "folder").font(.system(size: 11)) }
                    .buttonStyle(.plainHit).foregroundColor(.secondary)
                    .help(L("Finder에서 보기", "Show in Finder")).disabled(!FileManager.default.fileExists(atPath: folder.path))
            }
            .padding(.horizontal, 14).padding(.top, 10)
            HStack(spacing: 8) {
                TextField(L("이름 검색", "Search names"), text: $list.search).textFieldStyle(.roundedBorder).font(.system(size: 12))
                Picker("", selection: $list.byName) {
                    Text(L("최근 수정순", "Newest")).tag(false)
                    Text(L("이름순", "Name")).tag(true)
                }
                .labelsHidden().pickerStyle(.menu).fixedSize().font(.system(size: 12))
            }
            .padding(.horizontal, 14).padding(.vertical, 8)
            Divider().opacity(0.5)
            if list.items.isEmpty {
                Text(list.loaded ? L("아직 저장된 파일이 없어요", "No files saved yet") : "")
                    .font(.system(size: 12)).foregroundColor(.secondary).frame(maxWidth: .infinity).padding(.top, 30)
                Spacer()
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(shown) { item in
                            Button(action: { FileTabs.open(item.path, in: discussion) }) { row(item) }
                                .buttonStyle(.plainHit)
                                .contextMenu {
                                    Button(L("Finder에서 보기", "Show in Finder")) { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: item.path)]) }
                                    Button(L("기본 앱으로 열기", "Open in its app")) { NSWorkspace.shared.open(URL(fileURLWithPath: item.path)) }
                                }
                        }
                    }
                }
            }
        }
        .onAppear { list.watch(folder) }
        .onDisappear { list.watch(nil) }
    }

    private func row(_ item: ChatFileList.Item) -> some View {
        HStack(spacing: 10) {
            Image(systemName: FileLinks.Kind(item.path).icon).font(.system(size: 14)).foregroundColor(.accentColor).frame(width: 20)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name).font(.system(size: 12.5)).lineLimit(1).truncationMode(.middle)
                Text([item.folder, ByteCountFormatter.string(fromByteCount: item.size, countStyle: .file), ChatFileList.time(item.modified)]
                        .filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.system(size: 11)).foregroundColor(.secondary).lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 0)
            if let badge = FileLinks.badge(item.path) {
                Text(badge).font(.system(size: 9.5, weight: .semibold, design: .monospaced)).foregroundColor(.secondary)
                    .padding(.horizontal, 5).padding(.vertical, 2).background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 4))
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 7).contentShape(Rectangle())
        .help(item.path)
    }
}

final class ChatFileList: ObservableObject {
    struct Item: Identifiable, Equatable {
        var path: String
        var name: String
        var folder: String   // the subfolder inside the chat's folder ("" at its top)
        var size: Int64
        var modified: Date
        var id: String { path }
    }
    @Published private(set) var items: [Item] = []
    @Published private(set) var loaded = false
    @Published var search = ""
    @Published var byName = false
    private var timer: Timer?
    private var folder: URL?

    var shown: [Item] {
        let words = search.trimmingCharacters(in: .whitespaces)
        let found = words.isEmpty ? items : items.filter { $0.name.localizedCaseInsensitiveContains(words) }
        return byName ? found.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending } : found
    }

    func watch(_ folder: URL?) {
        timer?.invalidate(); timer = nil
        self.folder = folder
        guard folder != nil else { return }
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.refresh() }
    }
    deinit { timer?.invalidate() }

    private func refresh() {
        guard let folder else { return }
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let found = Self.items(in: folder)
            DispatchQueue.main.async {
                guard let self, self.folder == folder else { return }
                if self.items != found { self.items = found }
                self.loaded = true
            }
        }
    }

    // Newest first. Symbolic links are not followed (a link out of the folder is not its file), nor package insides.
    static func items(in folder: URL, limit: Int = 2_000) -> [Item] {
        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey]
        guard let top = FileAccess.realPath(folder.path),
              let walk = FileManager.default.enumerator(at: URL(fileURLWithPath: top), includingPropertiesForKeys: keys,
                                                        options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
        var found: [Item] = []
        for case let url as URL in walk {
            guard let values = try? url.resourceValues(forKeys: Set(keys)), values.isSymbolicLink != true, values.isRegularFile == true else { continue }
            let name = url.lastPathComponent
            guard !name.hasPrefix("~$"), !name.hasSuffix(".tmp"), !name.hasSuffix(".part") else { continue }
            let inside = String(url.deletingLastPathComponent().path.dropFirst(top.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            found.append(Item(path: url.path, name: name, folder: inside, size: Int64(values.fileSize ?? 0), modified: values.contentModificationDate ?? .distantPast))
            if found.count >= limit { break }
        }
        return found.sorted { $0.modified != $1.modified ? $0.modified > $1.modified : $0.path < $1.path }
    }

    static func time(_ date: Date) -> String {
        let format = DateFormatter()
        format.dateFormat = Calendar.current.isDateInToday(date) ? "HH:mm" : "M/d HH:mm"
        return format.string(from: date)
    }
}

// Under an answer that saved files in the chat's folder: "파일 N개", which opens the chat's Files tab.
struct FilesChip: View {
    let count: Int
    let open: () -> Void
    var body: some View {
        Button(action: open) {
            Label(L("파일 \(count)개", count == 1 ? "1 file" : "\(count) files"), systemImage: "folder")
                .font(.system(size: 11)).foregroundColor(.secondary)
                .padding(.horizontal, 10).padding(.vertical, 4)
                .background(Color.primary.opacity(0.06), in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plainHit)
        .help(L("이 채팅 폴더의 파일을 오른쪽에서 봐요", "Shows this chat's folder on the right"))
    }

    // The files an answer saved in the chat's folder that are still there.
    static func saved(_ changes: [WorkspaceChange], folder: String) -> [String] {
        guard !folder.isEmpty else { return [] }
        return changes.filter { !$0.kind.hasSuffix("deleted") && $0.path.hasPrefix(folder + "/") && FileManager.default.fileExists(atPath: $0.path) }.map(\.path)
    }
}
