import Foundation
import AppKit
import PDFKit
import WebKit
import AIAccounts
import AIChatRecords
import AILocalization
import AIRemote
import AIWorkspace
@testable import AIChat

// File links (FileLinks.swift, FileViewer.swift, RemoteFiles.swift): what an answer's text makes a file link, which
// files a chat may show (inside its folders, on the real path), one right-panel tab per file, the chat's Files list,
// and the phone's read-only viewer, which gets ids instead of paths and only for the same files.
func testFileLinks() {
    let fm = FileManager.default
    func links(_ text: String, base: URL? = nil) -> [(String, URL)] {
        let parsed = ChatMarkdown.inline(text, base: base)
        var out: [(String, URL)] = []
        for run in parsed.runs { if let link = run.link { out.append((String(parsed.characters[run.range]), link)) } }
        return out
    }
    func shown(_ text: String) -> String { String(ChatMarkdown.inline(text).characters) }
    func fileIDs(_ text: String) -> [(String, String?)] {
        let ns = text as NSString
        return try! NSRegularExpression(pattern: "#file:([0-9a-f]{24})(?::([A-Z0-9]+))?").matches(in: text, range: NSRange(location: 0, length: ns.length)).map {
            (ns.substring(with: $0.range(at: 1)), $0.range(at: 2).location == NSNotFound ? nil : ns.substring(with: $0.range(at: 2)))
        }
    }

    // Markdown links to paths (with spaces and parentheses in < >), file:// and ~ become file links with their kind after them.
    let spaced = links("[로드맵](</tmp/fl docs/road map (1).md>) 참고")
    expect(spaced.map(\.1.isFileURL) == [true, true] && spaced.first?.1.path == "/tmp/fl docs/road map (1).md" && spaced.last?.0 == "\u{00A0}MD"
           && shown("[로드맵](</tmp/fl docs/road map (1).md>) 참고") == "로드맵\u{00A0}MD 참고", "a Markdown link to a path: a file link, MD after its title: \(spaced)")
    expect(links("[계획](/tmp/fl docs/Application Support/plan v2.md) 끝").first?.1.path == "/tmp/fl docs/Application Support/plan v2.md"
           && shown("[계획](/tmp/fl docs/plan v2.md) 끝") == "계획\u{00A0}MD 끝" && shown("`[c](/tmp/a b.md)`") == "[c](/tmp/a b.md)",
           "a path with spaces written without < > is a link too (not in code)")
    expect(links("[보고서](file:///tmp/fl%20docs/report.pdf)").first?.1.path == "/tmp/fl docs/report.pdf" && shown("[보고서](file:///tmp/a.pdf)") == "보고서\u{00A0}PDF",
           "file:// is decoded once and tagged PDF")
    expect(links("[h](~/Docs/h.md)").first?.1.path == (("~/Docs/h.md") as NSString).expandingTildeInPath, "~ is this Mac's home")
    expect(links("[사진](</tmp/a.JPEG>)").last?.0 == "\u{00A0}JPG" && links("[폴더](</tmp/folder>)").count == 1, "JPEG shows as JPG; a path without an extension has no tag")
    let anchored = links("[절](</tmp/guide.md#setup>)").first?.1
    expect(anchored?.path == "/tmp/guide.md" && anchored?.fragment == "setup", "a #heading stays on the link, not in the path")
    // Bare paths: after a space or bracket, ending at the extension (punctuation and Korean particles are not part of it).
    let bare = links("저장: /Users/me/AI Illuminati/x.md 와 (/tmp/fl/plan.md). 그리고 ~/Downloads/data.csv에 있어요")
    expect(bare.filter { !$0.0.hasPrefix("\u{00A0}") }.map(\.1.path) == ["/tmp/fl/plan.md", (("~/Downloads/data.csv") as NSString).expandingTildeInPath]
           && shown("see /tmp/fl/plan.md.") == "see /tmp/fl/plan.md\u{00A0}MD.", "bare paths: whole paths only, kind after, the full stop kept: \(bare)")
    let spacedFolder = URL(fileURLWithPath: AccountStore.home).appendingPathComponent("file links/Application Support")
    try? FileManager.default.createDirectory(at: spacedFolder, withIntermediateDirectories: true)
    try? Data("x".utf8).write(to: spacedFolder.appendingPathComponent("chart 1.png"))
    let spacedPath = spacedFolder.appendingPathComponent("chart 1.png").path
    expect(links("- 일정 그림: \(spacedPath)").first?.1.path == spacedPath && links("- 없는 그림: \(spacedFolder.path)/nope 2.png").isEmpty
           && links("\(spacedPath) 에 있어").isEmpty, "a path with spaces: only at its line's end and only when the file is there")
    expect(links("`/tmp/fl/plan.md` and TCP/IP.md, a/b.md, https://example.com/a.md, 1/2.5").allSatisfy { $0.1.scheme == "https" }
           && links("[web](https://example.com/a.md)").map(\.1.absoluteString) == ["https://example.com/a.md"],
           "code, words with slashes, relative paths and web links stay as they were")
    expect(links("[rel](images/a.png)").first?.1.isFileURL == false, "a relative link in an answer is not guessed")
    let base = URL(fileURLWithPath: "/tmp/fl/docs")
    expect(links("[그림](images/a.png) [위](../README.md)", base: base).filter { !$0.0.hasPrefix("\u{00A0}") }.map(\.1.path)
           == ["/tmp/fl/docs/images/a.png", "/tmp/fl/README.md"], "in a document, relative links start at its folder")
    expect(FileLinks.paths(in: "[a](</tmp/a.md>) /tmp/b.pdf\n```\n/tmp/c.md\n```\n| x |\n|---|\n| [d](/tmp/d.csv) |") == ["/tmp/a.md", "/tmp/b.pdf", "/tmp/d.csv"],
           "the files a text links to, outside code fences, tables included")
    expect(FileLinks.Kind("a.MD") == .markdown && FileLinks.Kind("b.heic") == .image && FileLinks.Kind("c.swift") == .text && FileLinks.Kind("d.htm") == .html
           && FileLinks.Kind("e.tsv") == .csv && FileLinks.Kind("f.key") == .other, "kinds from the extension")
    expect(CSVTable.parse("a,\"b, c\",\"say \"\"hi\"\"\"\n1,\"two\nlines\",=SUM(A1)\r\nlast") == [["a", "b, c", "say \"hi\""], ["1", "two\nlines", "=SUM(A1)"], ["last"]]
           && CSVTable.parse("x\ty", separator: "\t") == [["x", "y"]], "CSV: quoted commas, line breaks and \"\"; a formula is text")
    expect(ChatMarkdown.blocks("intro\n![a](img/a.png) ![b](</x y/b.png>)\n```\n![c](c.png)\n```", files: true)
           == [.text("intro"), .images(["img/a.png", "/x y/b.png"]), .code(kind: "", label: "", body: "![c](c.png)", closed: true)]
           && !ChatMarkdown.blocks("![a](img/a.png)").contains { if case .images = $0 { return true } else { return false } },
           "a document's picture lines are drawn; an answer's stay as before")

    // Which files a chat may show: its folder and its linked folders, on the real path; .., links out and look-alike
    // folder names stay outside; a folder goes to Finder; a pipe is no file.
    let home = URL(fileURLWithPath: AccountStore.home).appendingPathComponent("file-links")
    let linked = home.appendingPathComponent("project"), outside = home.appendingPathComponent("project2")
    var chat = Conversation(); chat.title = "Files"; chat.turns = [ChatTurn(question: "q")]
    chat.workspace = WorkspaceBinding(roots: [WorkspaceRoot(path: linked.path, directory: true)])
    let files = ChatFolders.folder(chat.id)
    for folder in [files.appendingPathComponent("sub"), linked.appendingPathComponent("docs"), outside] {
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
    }
    func write(_ url: URL, _ text: String = "# Title\n") { try? Data(text.utf8).write(to: url) }
    let plan = files.appendingPathComponent("plan.md"), guide = linked.appendingPathComponent("docs/guide.md"), secret = outside.appendingPathComponent("secret.md")
    write(plan); write(guide, "# Guide\n[plan](../../x.md)\n"); write(secret)
    write(files.appendingPathComponent("sub/data.csv"), "a,b\n1,2\n"); write(files.appendingPathComponent(".hidden.md"))
    try? fm.createDirectory(at: files.appendingPathComponent(".illuminati"), withIntermediateDirectories: true)
    write(files.appendingPathComponent(".illuminati/state.md"))
    try? fm.createSymbolicLink(at: files.appendingPathComponent("escape.md"), withDestinationURL: secret)
    let pipe = files.appendingPathComponent("pipe.md"); mkfifo(pipe.path, 0o600)
    ChatStore.save(chat)
    let roots = FileAccess.roots(chat)
    func real(_ url: URL) -> String { FileAccess.realPath(url.path) ?? url.path }
    expect(roots.first == files.path && roots.contains(linked.path), "roots: the chat's folder first, then its linked folder: \(roots)")
    expect(FileAccess.check(plan.path, roots: roots) == .allowed(real(plan)) && FileAccess.check(guide.path, roots: roots) == .allowed(real(guide)),
           "files in the chat folder and the linked folder are allowed")
    expect(FileAccess.check(secret.path, roots: roots) == .outside(real(secret)), "a folder whose name starts like a root is outside")
    expect(FileAccess.check(linked.appendingPathComponent("docs/../../project2/secret.md").path, roots: roots) == .outside(real(secret)),
           ".. out of a root is outside")
    expect(FileAccess.check(files.appendingPathComponent("escape.md").path, roots: roots) == .outside(real(secret)), "a link out of the chat folder is outside")
    expect(FileAccess.check(pipe.path, roots: roots) == .outside(pipe.path) && FileAccess.check(files.path + "/nope.md", roots: roots) == .missing(files.path + "/nope.md")
           && FileAccess.check(linked.path, roots: roots) == .folder(real(linked)), "a pipe is no file, a missing file is missing, a folder is a folder")
    var room = Conversation(); room.title = "R1"
    room.openRoom = OpenRoomLink(coordinator: chat.id, number: 1)
    expect(FileAccess.folder(room).path == files.path && FileAccess.check(plan.path, roots: FileAccess.roots(room)) == .allowed(real(plan)),
           "a blank room shows its coordinator chat's files, where its agents save")

    // One tab per file: a link, a path with .. and file:// to one file are one tab, in front; another file is another tab;
    // another chat hides them and they come back with their chat; × drops the tab; outside asks and opens no tab.
    var other = Conversation(); other.turns = [ChatTurn(question: "other")]
    ChatStore.save(other)
    let savedOutside = FileLinks.outside, savedMissing = FileLinks.missing
    var asked: [String] = []
    FileLinks.outside = { asked.append($0) }; FileLinks.missing = { asked.append("missing " + $0) }
    defer { FileLinks.outside = savedOutside; FileLinks.missing = savedMissing }
    let d = Discussion(model: AppModel())
    d.open(chat.id)
    func tabs() -> [PanelTab] { RightPanel.tabs(d) }
    func front() -> PanelTab? { RightPanel.front(d, in: tabs()) }
    let planTab = PanelTab.file(FileTab(room: chat.id, path: real(plan)))
    FileTabs.open(plan.path, in: d)
    FileTabs.open(files.appendingPathComponent("sub/../plan.md").path, in: d)
    d.navigation.panelExpanded = false
    FileTabs.open(URL(fileURLWithPath: plan.path).path, in: d)
    expect(tabs() == [.notes, planTab] && front() == planTab && d.navigation.panelExpanded && d.navigation.fileTabs.count == 1,
           "one tab for one file, in front; opening it from the rail unfolds the panel: \(tabs())")
    if case .file(let file)? = front() { expect(PanelTab.file(file).title == "plan.md" && PanelTab.file(file).icon == "doc.richtext", "the tab: the file's name and kind") }
    FileTabs.open(guide.path, in: d)
    let guideTab = PanelTab.file(FileTab(room: chat.id, path: real(guide)))
    expect(tabs() == [.notes, planTab, guideTab] && front() == guideTab, "another file opens beside it")
    FileTabs.open(plan.path, in: d)
    expect(front() == planTab && tabs().count == 3, "an open file comes to the front again")
    FileTabs.open(secret.path, in: d); FileTabs.open(files.appendingPathComponent("escape.md").path, in: d); FileTabs.open(files.path + "/nope.md", in: d)
    expect(asked == [real(secret), real(secret), "missing " + files.path + "/nope.md"] && tabs().count == 3, "outside asks first, a missing file says so; no tab: \(asked)")
    d.open(other.id)
    expect(!tabs().contains(planTab) && !tabs().contains(guideTab), "another chat does not show them")
    FileTabs.open(plan.path, in: d)
    expect(asked.last == real(plan) && !tabs().contains { if case .file = $0 { return true } else { return false } }, "nor may it open the first chat's files")
    d.open(chat.id)
    expect(tabs().contains(planTab) && tabs().contains(guideTab), "back in their chat, the tabs are back")
    FileTabs.open(plan.path, in: d)
    d.closeTab(planTab)
    expect(!tabs().contains(planTab) && tabs().contains(guideTab) && !d.navigation.fileTabs.contains(FileTab(room: chat.id, path: real(plan))), "× closes only that file's tab")
    d.openTab(.files)
    expect(front() == .files && tabs().contains(.files) && PanelTab.files.title == L("파일", "Files"), "+ → Files opens the chat's list")
    d.open(other.id)
    expect(!tabs().contains(.files), "the Files tab is its chat's")
    d.open(chat.id)
    d.closeTab(.files)
    expect(!tabs().contains(.files), "× closes the Files tab")
    // The only tab left keeps its x (the strip no longer cuts it); closed, the panel goes to its rail as with any last tab.
    for tab in tabs() where tab != guideTab { d.closeTab(tab) }
    expect(tabs() == [guideTab] && RightPanel.wanted(d), "one file tab alone: \(tabs())")
    d.closeTab(guideTab)
    expect(tabs().isEmpty && !RightPanel.wanted(d) && RightPanel.railTabs(d).contains(.notes), "the last tab closed, the rail stays with Notes to open")
    FileTabs.open(guide.path, in: d)
    // The strip's widths: own widths while they fit; short of room the longest shrink alike, short titles stay whole;
    // asked for its narrowest (a scroll view), each long tab is `floor` wide.
    let floor = PanelTabRow.floor, gap = PanelTabRow.spacing
    expect(PanelTabRow.widths([180, 66, 60], room: 400) == [180, 66, 60], "tabs that fit keep their own width")
    expect(PanelTabRow.widths([180, 66, 60], room: 250 + 2 * gap) == [124, 66, 60], "short of room only the long one shrinks, Files stays whole")
    expect(PanelTabRow.widths([200, 190, 66], room: 366 + 2 * gap) == [150, 150, 66], "two long tabs shrink to one width")
    expect(PanelTabRow.widths([200, 190, 66], room: nil) == [floor, floor, 66] && PanelTabRow.widths([200, 190, 66], room: 100) == [floor, floor, 66],
           "at most down to the floor: the strip scrolls past it")
    // A file tab shows only while its chat may: the folder unlinked, the tab shows nothing.
    expect(FileTabs.allowed(FileTab(room: chat.id, path: real(guide)), in: d), "the linked folder's file may show")
    d.change(chat.id) { $0.workspace = nil }
    expect(!FileTabs.allowed(FileTab(room: chat.id, path: real(guide)), in: d) && FileTabs.allowed(FileTab(room: chat.id, path: real(plan)), in: d), "unlinked, its files may not")

    // The Files list: the chat folder's files with their subfolder, newest first; hidden, internal, linked and pipes left out.
    try? fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -60)], ofItemAtPath: plan.path)
    let items = ChatFileList.items(in: files)
    expect(items.map(\.name) == ["data.csv", "plan.md"] && items.first?.folder == "sub", "files list: newest first, subfolder shown, the rest left out: \(items.map(\.name))")
    expect(ChatFileList.items(in: home.appendingPathComponent("none")).isEmpty && !fm.fileExists(atPath: home.appendingPathComponent("none").path),
           "a chat without a folder lists nothing and makes none")
    let changes = [WorkspaceChange(path: plan.path, kind: "created"), WorkspaceChange(path: files.path + "/gone.md", kind: "created"),
                   WorkspaceChange(path: files.path + "/old.md", kind: "deleted"), WorkspaceChange(path: guide.path, kind: "modified")]
    expect(FilesChip.saved(changes, folder: files.path) == [plan.path] && FilesChip.saved(changes, folder: "").isEmpty,
           "파일 N개: what the answer saved in the chat folder and is still there")

    // The phone: allowed links become ids (never the path), others keep their title; the ids read only this chat's files,
    // again checked each time; Markdown comes as text, a picture and a PDF page as images.
    d.change(chat.id) { $0.workspace = WorkspaceBinding(roots: [WorkspaceRoot(path: linked.path, directory: true)]) }
    let current = d.conversations.first { $0.id == chat.id }!
    let square = Pictures.render(svg: "<svg viewBox='0 0 10 10'><rect width='10' height='10' fill='green'/></svg>")!
    let picture = files.appendingPathComponent("shot.png"); try? square.write(to: picture)
    let pdfURL = files.appendingPathComponent("doc.pdf")
    let pdf = PDFDocument(); pdf.insert(PDFPage(image: NSImage(data: square)!)!, at: 0); pdf.write(to: pdfURL)
    let phone = RemoteFiles.phoneText("계획: [계획서](<\(plan.path)>) · \(guide.path) · [비밀](\(secret.path)) · [웹](https://x.com/a.md)\n```\n\(plan.path)\n```",
                                      room: chat.id, access: current)
    let ids = fileIDs(phone)
    expect(ids.count == 2 && ids.map(\.1) == ["MD", "MD"] && phone.contains("[계획서](#file:") && phone.contains("· 비밀 ·") && phone.contains("[웹](https://x.com/a.md)")
           && !phone.contains(guide.path) && phone.contains("```\n\(plan.path)\n```"),
           "phone text: ids for allowed files, a title for others, web links and code as written: \(phone)")
    expect(RemoteFiles.phoneText("[계획서](\(plan.path))", room: chat.id, access: current) == RemoteFiles.phoneText("[계획서](\(plan.path))", room: chat.id, access: current),
           "the same link gets the same id (the polling page sees no change)")
    let server = PhoneServer.shared, savedDiscussion = server.discussion
    server.discussion = d
    defer { server.discussion = savedDiscussion }
    func call(_ path: String, _ query: [String: String] = [:]) -> (Int, RemoteResponse) {
        let response = server.handle(RemoteRequest(method: "GET", path: path, query: query, body: Data()))
        return (response.status, response)
    }
    func json(_ r: RemoteResponse) -> [String: Any] { ((try? JSONSerialization.jsonObject(with: r.body)) as? [String: Any]) ?? [:] }
    let planID = ids[0].0
    let read = call("/api/file/\(chat.id.uuidString)/\(planID)")
    expect(read.0 == 200 && json(read.1)["kind"] as? String == "md" && json(read.1)["text"] as? String == "# Title\n" && json(read.1)["name"] as? String == "plan.md",
           "phone: an allowed id reads the Markdown: \(json(read.1))")
    let guideRead = json(call("/api/file/\(chat.id.uuidString)/\(ids[1].0)").1)["text"] as? String ?? ""
    expect(guideRead.hasPrefix("# Guide\n") && !guideRead.contains("x.md"), "phone: a document's own links outside the folders keep only their title: \(guideRead)")
    expect(call("/api/file/\(other.id.uuidString)/\(planID)").0 == 404 && call("/api/file/\(chat.id.uuidString)/\(String(repeating: "0", count: 24))").0 == 404
           && call("/api/file/not-a-chat/\(planID)").0 == 404, "phone: another chat's id, an unknown id and a bad chat are refused")
    let pictureID = fileIDs(RemoteFiles.phoneText("[s](\(picture.path)) [p](\(pdfURL.path))", room: chat.id, access: current)).map(\.0)
    expect(RemoteFiles.phoneText("![그림](shot.png)", room: chat.id, access: current, base: files).hasPrefix("[그림](#file:")
           && RemoteFiles.phoneText("![그림](\(picture.path))", room: chat.id, access: current) == "![그림](\(picture.path))",
           "phone: a document's own pictures become links the sheet opens; an answer's pictures stay as they are")
    let shot = call("/api/file/\(chat.id.uuidString)/\(pictureID[0])/raw"), pdfInfo = json(call("/api/file/\(chat.id.uuidString)/\(pictureID[1])").1)
    let page = call("/api/file/\(chat.id.uuidString)/\(pictureID[1])/raw", ["page": "1"])
    expect(shot.0 == 200 && shot.1.type == "image/png" && shot.1.body == square && pdfInfo["kind"] as? String == "pdf" && pdfInfo["pages"] as? Int == 1
           && page.0 == 200 && page.1.type == "image/png" && NSImage(data: page.1.body) != nil && call("/api/file/\(chat.id.uuidString)/\(pictureID[1])/raw", ["page": "2"]).0 == 404,
           "phone: a picture's bytes, a PDF's page count and its page as PNG; no page 2")
    expect(call("/api/file/\(chat.id.uuidString)/\(planID)/raw").0 == 404, "phone: Markdown has no raw bytes")
    d.change(chat.id) { $0.workspace = nil }
    expect(call("/api/file/\(chat.id.uuidString)/\(ids[1].0)").0 == 404, "phone: checked again, an unlinked folder's id reads nothing")
    try? fm.removeItem(at: plan)
    expect(call("/api/file/\(chat.id.uuidString)/\(planID)").0 == 404, "phone: a deleted file reads nothing")

    // The page draws the ids as file links with their kind; a tap is what opens the viewer.
    let html = String(decoding: RemotePage.html(), as: UTF8.self)
    let probe = FileLinkProbe()
    let config = WKWebViewConfiguration()
    config.websiteDataStore = .nonPersistent()
    config.userContentController.add(probe, name: "fileLinks")
    config.userContentController.addUserScript(WKUserScript(source: """
        Object.defineProperty(window, 'localStorage', {value: {getItem: () => null, removeItem: () => {}}});
        """, injectionTime: .atDocumentStart, forMainFrameOnly: true))
    let exercise = """
        const d = document.createElement('div'); d.innerHTML = markdown('보고서: [계획 <b>](#file:0123456789abcdef01234567:MD) · [웹](https://x.com)', {});
        const a = d.querySelector('a.flink');
        window.webkit.messageHandlers.fileLinks.postMessage([a ? a.dataset.file : '', a ? a.textContent : '', d.querySelectorAll('a').length, !!d.querySelector('b')]);
        """
    let view = WKWebView(frame: NSRect(x: 0, y: 0, width: 400, height: 820), configuration: config)
    view.loadHTMLString(html.replacingOccurrences(of: "route();\n</script>", with: exercise + "\n</script>"), baseURL: nil)
    let deadline = Date().addingTimeInterval(8)
    while probe.results == nil && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.03)) }
    expect(probe.results?[0] as? String == "0123456789abcdef01234567" && probe.results?[1] as? String == "계획 <b>MD"
           && probe.results?[2] as? Int == 2 && probe.results?[3] as? Bool == false,
           "phone page: an id is a file link with its kind, its title escaped: \(String(describing: probe.results))")
}

private final class FileLinkProbe: NSObject, WKScriptMessageHandler {
    var results: [Any]?
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        results = message.body as? [Any]
    }
}
