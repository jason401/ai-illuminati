import Foundation
import AIAccounts
import AIChatRecords
import AIProjects
import AIWorkspace
@testable import AIChat

/// Chats from other Macs: two DeviceSync instances share a throwaway folder as two Macs would share iCloud Drive.
func testDeviceSync() {
    let fm = FileManager.default
    let folder = URL(fileURLWithPath: AccountStore.home).appendingPathComponent("device-sync-" + UUID().uuidString)
    defer { try? fm.removeItem(at: folder) }
    var on = DeviceSyncSettings(); on.enabled = true; on.folder = folder.path; on.deviceName = "Mac mini"
    let a = DeviceSync(deviceID: "mac-a", persist: false, settings: on)
    on.deviceName = "MacBook"
    let b = DeviceSync(deviceID: "mac-b", persist: false, settings: on)
    let personal = Account(id: "ds-claude", provider: .claude, name: "Claude", dir: nil)
    let workLock = EnterpriseLock(organization: "work", name: "Work", lockedAt: Date())
    expect(DeviceSync.shared.settings.enabled == false, "chats from other Macs are off until turned on")
    expect(DeviceSync.hardwareID().count == 16 && DeviceSync.hardwareID() == DeviceSync.hardwareID(), "this Mac's ID is stable")
    // Tests never reach the real iCloud Drive: DeviceSync.shared has this Mac's real ID, so with the default folder
    // (settings put back to folder nil) it would write or take down the real devices/<id>/remote.json.
    let realCloud = fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Mobile Documents").standardizedFileURL.path
    let testHome = URL(fileURLWithPath: AccountStore.home).standardizedFileURL.path
    let shared = DeviceSync.shared.connectionFile.standardizedFileURL.path
    expect(DeviceSync.defaultFolder.standardizedFileURL.path.hasPrefix(testHome + "/") && !DeviceSync.defaultFolder.standardizedFileURL.path.hasPrefix(realCloud)
           && shared.hasPrefix(testHome + "/") && !shared.hasPrefix(realCloud), "the default sync folder is under the test home, not the real iCloud Drive: \(shared)")

    // A chat with this Mac's paths, pictures and a reply still being written.
    var chat = Conversation()
    chat.title = "Lens notes"
    var config = ChatConfiguration(); config.mode = 0; config.modeVersion = 2
    chat.configuration = config
    var done = ChatTurn(question: "FIRST question")
    done.mode = 0; done.modeVersion = 2
    done.final = "FIRST answer"; done.finalBy = "Claude"
    done.images = [ChatImage(conversationID: chat.id, name: "photo.png")]
    done.backupPath = "/Users/someone/backup"; done.artifact = "/Users/someone/result.pdf"
    done.workspaceChanges = [WorkspaceChange(path: "/Users/someone/file.txt", kind: "modified")]
    done.projectLog = ["git_push → main"]
    done.tasks = [CollaborationTask(title: "t", accountID: "x", output: "/Users/someone/out.md", expectedFiles: ["/Users/someone/a"])]
    var writing = ChatTurn(question: "SECOND question")
    writing.partial = "half"; writing.partialBy = "Claude"
    chat.turns = [done, writing]
    ChatStateFiles.save("Goal: lenses", to: ChatStateFiles.stateFile(chat.id))
    ChatStateFiles.save(done.id.uuidString, to: ChatStateTurn.stateTurnFile(chat.id))
    let file = a.myChats.appendingPathComponent(chat.id.uuidString + ".json")

    expect(!a.publish(chat) && !fm.fileExists(atPath: file.path), "with ‘chosen chats’, an unchosen chat is not copied")
    chat.shareToDevices = true
    a.isBusy = { _ in true }
    expect(a.publish(chat), "a chosen chat is copied")
    let text = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
    expect(!text.contains("/Users/someone") && !text.contains("git_push") && !text.contains("photo.png"), "the copy leaves out this Mac's paths, project steps and pictures")
    expect(!text.contains("SECOND question") && !text.contains("half"), "the turn being answered stays out of the copy")
    let snap = DeviceSync.load(RemoteChat(device: "mac-a", deviceName: "", chat: chat.id, title: "", updatedAt: nil, school: false, status: .ready, file: file))!
    expect(snap.turns.count == 1 && snap.pictures == 1 && snap.state == "Goal: lenses" && snap.stateTurn == done.id, "the copy has the finished turns, the chat state and which turn it covers")
    a.isBusy = { _ in false }
    expect(a.publish(chat), "copied again")
    let finished = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
    expect(finished.contains("SECOND question") && !finished.contains("\"half\""), "once answered, the last turn goes out too, without the work in progress")
    let old = Date(timeIntervalSince1970: 1_000_000)
    try! fm.setAttributes([.modificationDate: old], ofItemAtPath: file.path)
    a.publish(chat)
    expect((try? fm.attributesOfItem(atPath: file.path)[.modificationDate] as? Date) == old, "an unchanged chat is not written again")

    // Enterprise (locked) chats stay off unless included; turning that off removes their copies.
    var school = Conversation(); school.title = "Work chat"; school.shareToDevices = true
    school.turns = [ChatTurn(question: "work question")]
    school.enterpriseLock = workLock
    expect(DeviceSync.isSchool(school), "a locked chat is Enterprise")
    var named = Conversation(); var reply = ChatTurn(question: "q"); reply.finalBy = "ChatGPT (Work)"; named.turns = [reply]
    expect(!DeviceSync.isSchool(named), "a chat an Enterprise account answered is not, unless locked")
    expect(!a.publish(school), "Enterprise chats are not copied by default")
    a.settings.includeSchool = true
    a.waitForWrites()   // the reconcile that change starts, before this write
    expect(a.publish(school), "included Enterprise chats are copied")
    let schoolFile = a.myChats.appendingPathComponent(school.id.uuidString + ".json")
    a.conversations = { [chat, school] }
    a.settings.includeSchool = false   // reconciles
    a.waitForWrites()
    expect(!fm.fileExists(atPath: schoolFile.path) && fm.fileExists(atPath: file.path), "turning Enterprise off removes only the Enterprise copies")
    let gone = a.myChats.appendingPathComponent(UUID().uuidString + ".json")
    try! Data("{}".utf8).write(to: gone)
    a.reconcile(); a.waitForWrites()
    expect(!fm.fileExists(atPath: gone.path), "copies of chats deleted while the app was closed are removed")
    let unreadable = UUID().uuidString + ".json"
    let unreadableCopy = a.myChats.appendingPathComponent(unreadable)
    try! Data("{}".utf8).write(to: unreadableCopy)
    a.hasLocalFile = { $0 == unreadable }
    a.reconcile(); a.waitForWrites()
    expect(fm.fileExists(atPath: unreadableCopy.path), "a chat whose own file is here but could not be read keeps its copy")
    a.hasLocalFile = { _ in false }
    try? fm.removeItem(at: unreadableCopy)

    // A write that fails (the folder read only for a moment) keeps a shared chat's existing copy, and so does
    // a chat with nothing finished yet; neither looks to the other Macs as if it was taken away.
    var steady = Conversation(); steady.shareToDevices = true; steady.title = "Steady"
    var answered = ChatTurn(question: "STEADY one"); answered.final = "a"; steady.turns = [answered]
    let steadyFile = a.myChats.appendingPathComponent(steady.id.uuidString + ".json")
    expect(a.publish(steady), "copied")
    let before = try! Data(contentsOf: steadyFile)
    steady.turns.append(ChatTurn(question: "STEADY two"))
    var answering = Conversation(); answering.shareToDevices = true; answering.title = "Answering"
    answering.turns = [ChatTurn(question: "still answering")]
    let answeringFile = a.myChats.appendingPathComponent(answering.id.uuidString + ".json")
    try! Data("{}".utf8).write(to: answeringFile)
    a.conversations = { [chat, steady, answering] }
    a.isBusy = { $0 == answering.id }
    try! fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: a.myChats.path)
    a.reconcile(); a.waitForWrites()
    try! fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: a.myChats.path)
    expect((try? Data(contentsOf: steadyFile)) == before, "a copy that could not be written just now is kept, not removed")
    expect(fm.fileExists(atPath: answeringFile.path), "a chat with nothing finished yet keeps its copy")
    a.reconcile(); a.waitForWrites()
    expect((try? String(contentsOf: steadyFile, encoding: .utf8))?.contains("STEADY two") == true, "once writable, the copy is written again")
    a.isBusy = { _ in false }
    a.conversations = { [chat] }
    a.reconcile(); a.waitForWrites()
    expect(!fm.fileExists(atPath: steadyFile.path) && !fm.fileExists(atPath: answeringFile.path) && fm.fileExists(atPath: file.path), "cleaned up")

    // Locking a shared chat takes its copy down at once.
    var later = Conversation(); later.title = "Locked later"; later.shareToDevices = true
    var laterTurn = ChatTurn(question: "q"); laterTurn.final = "a"; later.turns = [laterTurn]
    let laterFile = a.myChats.appendingPathComponent(later.id.uuidString + ".json")
    expect(a.publish(later) && fm.fileExists(atPath: laterFile.path), "an open chat is copied")
    later.enterpriseLock = workLock
    a.chatLocked(later)
    let removing = Date().addingTimeInterval(5)
    while fm.fileExists(atPath: laterFile.path) && Date() < removing { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
    a.waitForWrites()
    expect(!fm.fileExists(atPath: laterFile.path) && !a.shares(later) && a.shares(chat), "locking removes its copy; open chats stay shared")

    // The other Mac reads them; broken, half-written, newer and not-yet-downloaded files are handled.
    let chats = a.myChats
    try! Data("{\"schemaVersion\": 1, \"title\": \"half".utf8).write(to: chats.appendingPathComponent(UUID().uuidString + ".json"))
    let newer = UUID()
    try! Data("{\"schemaVersion\": 99, \"title\": \"From the future\"}".utf8).write(to: chats.appendingPathComponent(newer.uuidString + ".json"))
    let cloud = UUID()
    try! Data().write(to: chats.appendingPathComponent("." + cloud.uuidString + ".json.icloud"))
    expect(a.scanNow().isEmpty, "a Mac does not list its own chats")
    let seen = b.scanNow()
    expect(seen.count == 1 && seen[0].name == "Mac mini" && seen[0].id == "mac-a", "the other Mac is listed by its name")
    let listed = seen[0].chats
    expect(listed.first { $0.chat == chat.id }?.status == .ready && listed.first { $0.chat == chat.id }?.title == "Lens notes", "a copied chat is listed")
    expect(listed.first { $0.chat == newer }?.status == .newerVersion, "a copy from a newer app is shown as needing an update")
    expect(listed.first { $0.chat == cloud }?.status == .downloading, "a file iCloud has not brought down yet is shown as downloading")
    expect(listed.count == 3, "a half-written copy is skipped until it is complete")
    expect(DeviceSync.load(listed.first { $0.chat == newer }!) == nil, "a newer copy is not guessed at")

    // Continue on this Mac: a new chat with the turns, summary, state and side, but no folders or sessions.
    Discussion.availableModes = [0, 1, 2, 3, 4]
    let m = AppModel()
    m.accounts = [personal]
    m.sharedFolders = []
    let here = Discussion(model: m)
    let remote = listed.first { $0.chat == chat.id }!
    here.openRemote(remote)
    expect(here.viewingRemote?.loading == true, "the copy is read off the main thread")
    let opening = Date().addingTimeInterval(5)
    while here.viewingRemote?.loading == true && Date() < opening { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
    expect(here.viewingRemote?.snapshot?.turns.count == 2, "the copy opens read only")
    let id = here.continueFromDevice(here.viewingRemote!.snapshot!, device: remote.device, deviceName: remote.deviceName)
    let copy = here.current
    expect(id != chat.id && copy.id == id && here.viewingRemote == nil, "continuing makes a new chat and opens it")
    expect(copy.turns.map(\.question) == ["FIRST question", "SECOND question"] && copy.workspace == nil, "the new chat has the turns and no linked folders")
    expect(here.configuration.mode == 0, "a plain chat stays a plain chat")
    expect(!copy.isEnterprise && copy.origin?.device == "mac-a" && copy.origin?.chat == chat.id, "an open chat stays open and keeps where it came from")
    expect(ChatStateFiles.load(id) == "Goal: lenses" && ChatStateTurn.loadStateTurn(id) == done.id, "the chat state comes along")
    expect(here.continued(from: remote).map(\.id) == [id], "a second ‘continue’ finds the chat already continued")
    expect(fm.fileExists(atPath: file.path), "the other Mac's copy is never changed")
    here.openRemote(remote); here.open(id)
    expect(here.viewingRemote == nil, "opening a chat here leaves the read-only view")

    // A locked chat's copy is continued locked; an older copy marked Enterprise (no lock) is open.
    let lockedID = here.continueFromDevice(DeviceSync.snapshot(school, school: true, busy: false, state: nil, stateTurn: nil), device: "mac-a", deviceName: "Mac mini")
    expect(here.conversations.first { $0.id == lockedID }?.enterpriseLock == workLock, "a locked chat stays locked on the other Mac")
    var olderSnap = DeviceSync.snapshot(school, school: true, busy: false, state: nil, stateTurn: nil); olderSnap.enterpriseLock = nil
    let olderID = here.continueFromDevice(olderSnap, device: "mac-a", deviceName: "Mac mini")
    expect(here.conversations.first { $0.id == olderID }?.isEnterprise == false, "an older copy is open")
    here.open(id)

    // The first message: a new session that knows the chat came from another Mac and reads every turn after the state.
    var legacy = ChatConfiguration(); legacy.mode = 0
    expect(DeviceSync.mode(legacy) == 1 && DeviceSync.mode(nil) == 0, "a copy carries the mode the chat really runs in")
    expect(ChatStateTurn.recentCount(Array(repeating: ChatTurn(question: ""), count: 2), stateTurn: nil) == ChatStateFiles.recentTurns, "without a state turn, the usual recent turns")
    var long = Conversation(); long.title = "Long"
    long.configuration = ChatConfiguration(); long.configuration?.mode = 0; long.configuration?.modeVersion = 2
    let words = ["ZERO", "ONE", "TWO", "THREE", "FOUR", "FIVE"]
    long.turns = words.map { w in
        var t = ChatTurn(question: "QUESTION-\(w)"); t.mode = 0; t.modeVersion = 2
        t.final = "ANSWER-\(w) " + String(repeating: "lens ", count: 1100); t.finalBy = "Claude"; return t
    }
    let longSnap = DeviceSync.snapshot(long, school: false, busy: false, state: "Goal: long lenses", stateTurn: long.turns[1].id)
    expect(ChatStateTurn.recentCount(longSnap.turns, stateTurn: longSnap.stateTurn) == 4, "every turn after the state's turn is read in full")
    let longID = here.continueFromDevice(longSnap, device: "mac-a", deviceName: "Mac mini")
    var prompts: [String] = []
    here.fakeModels.onWorkspace = { _, prompt, _, _, _ in prompts.append(prompt); return .success("Next answer") }
    here.draft = "NEXT question"
    here.send(); waitFor(here)
    let first = prompts.last ?? ""
    expect(first.contains("[Continued from another Mac]") && first.contains("Mac mini") && first.contains("do not carry them out again"), "the AI is told the chat came from another Mac")
    expect(first.contains("Goal: long lenses") && first.contains("QUESTION-TWO") && first.contains("QUESTION-FIVE"), "the new session starts from the state and the turns after it")
    expect(!first.contains("QUESTION-ONE") && first.contains(ChatStateFiles.historyFile(longID).path), "earlier turns stay in the history file")
    expect(here.current.turns.last?.final == "Next answer", "the continued chat answers here")
    testSyncCleanup(folder: folder, chat: chat)
    try! testSyncSwitch(base: folder)
    testMacConnection(folder: folder)
    print("PASS: chats from other Macs: own folder only, chosen chats, no paths or pictures, Enterprise kept off, broken/newer/downloading copies, continue as a new chat with state")
}

private func testSyncSwitch(base: URL) throws {
    let fm = FileManager.default
    let a = base.appendingPathComponent("old"), b = base.appendingPathComponent("new")
    for path in [a,b] { try fm.createDirectory(at: path, withIntermediateDirectories: true) }
    var settings = DeviceSyncSettings()
    settings.enabled = true; settings.folder = a.path; settings.shareAll = true
    let writer = DeviceSync(deviceID: "writing", persist: false, settings: settings)
    let reader = DeviceSync(deviceID: "reading", persist: false, settings: settings)
    var chat = Conversation(); chat.title = "before"; chat.turns = [ChatTurn(question: "hello", final: "world")]
    var plan = chat
    plan.coordinatorOf = "local-project"
    plan.turns[0].coordinatorRunID = UUID()
    let copy = DeviceSync.snapshot(plan, school: false, busy: false, state: nil, stateTurn: nil)
        .localChat(device: "mac-a", deviceName: "Test", modes: [0])
    expect(copy.coordinatorOf == nil && copy.coordinatorAgent == nil && copy.workspace == nil &&
           copy.turns.first?.coordinatorRunID == nil && copy.turns.first?.final == "world", "chat text travels without a coordinator or run")
    plan.meetingOf = MeetingLink(room: UUID(), turn: UUID())
    expect(!writer.shares(plan), "coordinator agents stay local even with share all")
    writer.conversations = { [chat] }
    writer.reconcile(); writer.waitForWrites()
    let original = writer.myChats.appendingPathComponent(chat.id.uuidString + ".json")
    let before = try Data(contentsOf: original)
    expect(reader.scanNow().first?.chats.first?.title == "before", "the second device reads the original copy")
    chat.title = "queued"; writer.noteSaved(chat)
    chat.title = "current"; writer.settings.folder = b.path; writer.flushPending(); writer.waitForWrites()
    let moved = writer.myChats.appendingPathComponent(chat.id.uuidString + ".json")
    expect((try? Data(contentsOf: original)) == before, "switching folders leaves the original alone")
    let copied = try DeviceSync.decoder().decode(SyncSnapshot.self, from: Data(contentsOf: moved))
    expect(copied.title == "current", "a queued old version cannot overwrite the new copy")
    let previous = try Data(contentsOf: moved)
    try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: writer.myChats.path)
    chat.title = "recovered"; writer.reconcile(); writer.waitForWrites()
    expect((try? Data(contentsOf: moved)) == previous, "a write failure preserves the last copy")
    try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: writer.myChats.path)
    writer.reconcile(); writer.waitForWrites()
    settings.folder = b.path
    let second = DeviceSync(deviceID: "reading", persist: false, settings: settings)
    expect(second.scanNow().first?.chats.first?.title == "recovered", "reconcile retries once the folder is writable")
    writer.removeMine(); writer.waitForWrites()
    expect(!fm.fileExists(atPath: moved.path) && (try? Data(contentsOf: original)) == before, "remove only in the selected folder")
}

private func testSyncCleanup(folder: URL, chat: Conversation) {
    let fm = FileManager.default
    var settings = DeviceSyncSettings(); settings.enabled = true; settings.folder = folder.path
    let sync = DeviceSync(deviceID: "cleanup", persist: false, settings: settings)
    sync.conversations = { [chat] }
    let file = sync.myChats.appendingPathComponent(chat.id.uuidString + ".json")
    expect(sync.publish(chat), "a chat is present before disabling sharing")
    let original = try! Data(contentsOf: file)
    var legacy = try! DeviceSync.decoder().decode(SyncSnapshot.self, from: original)
    legacy.turns[0].backupPath = "/old-mac/backup"
    legacy.turns[0].peerNotes = [ChatTurn.Entry(round: 1, speaker: "peer", text: "keep", failed: false,
                                               images: [ChatImage(conversationID: chat.id, name: "private.png")])]
    let restored = legacy.localChat(device: "other", deviceName: "", modes: [0])
    expect(restored.turns[0].backupPath == nil && restored.turns[0].peerNotes?.first?.text == "keep"
           && restored.turns[0].peerNotes?.first?.images == nil, "continuing keeps peer text without remote files")
    var newer = chat
    newer.title = "unsaved change"
    sync.unsaved = { $0 == chat.id }
    sync.conversations = { [newer] }
    sync.noteSaved(newer); sync.flushPending(); sync.reconcile(); sync.waitForWrites()
    expect((try? Data(contentsOf: file)) == original, "a pending local save cannot replace or remove the previous shared copy")
    sync.unsaved = { _ in false }; sync.conversations = { [chat] }
    sync.noteSaved(chat)
    sync.settings.enabled = false
    sync.flushPending(); sync.waitForWrites()
    expect((try? Data(contentsOf: file)) == original, "turn off and keep copies cancels delayed cleanup")

    sync.settings.enabled = true
    sync.waitForWrites()
    let other = sync.myChats.appendingPathComponent("notes.json")
    let directory = sync.myChats.appendingPathComponent(UUID().uuidString + ".json")
    try! original.write(to: other)
    try! fm.createDirectory(at: directory, withIntermediateDirectories: true)
    let child = directory.appendingPathComponent("keep.txt")
    try! original.write(to: child)
    sync.reconcile(); sync.waitForWrites()
    expect(fm.fileExists(atPath: other.path) && fm.fileExists(atPath: child.path), "automatic cleanup only removes individual chat files")
    let wrong = RemoteChat(device: "cleanup", deviceName: "", chat: UUID(), title: "", updatedAt: nil, school: false, status: .ready, file: file)
    expect(DeviceSync.load(wrong) == nil, "a different chat at the selected path cannot be opened")

    sync.noteSaved(chat)
    sync.removeMine(); sync.flushPending(); sync.waitForWrites()
    expect(!fm.fileExists(atPath: file.path), "a queued save cannot recreate explicitly removed copies")

    expect(fm.fileExists(atPath: other.path) && fm.fileExists(atPath: child.path), "explicit cleanup leaves unrelated files intact")
    try! fm.removeItem(at: sync.myChats)
    let outside = folder.appendingPathComponent("outside")
    try! fm.createDirectory(at: outside, withIntermediateDirectories: true)
    try! fm.createDirectory(at: sync.myFolder, withIntermediateDirectories: true)
    try! fm.createSymbolicLink(at: sync.myChats, withDestinationURL: outside)
    let protected = outside.appendingPathComponent(file.lastPathComponent)
    try! original.write(to: protected)
    sync.noteDeleted(chat.id); sync.waitForWrites()
    expect((try? Data(contentsOf: protected)) == original, "a linked chats directory cannot redirect deletion")
    sync.conversations = { [] }
    sync.reconcile(); sync.waitForWrites()
    expect((try? Data(contentsOf: protected)) == original, "cleanup skips a redirected directory")
}

/// Other Macs → connect: a Mac with its phone page on leaves remote.json only while "Let my other Macs connect" is on;
/// the other Mac lists it with the address, and only a tailnet https address of that same host is opened.
func testMacConnection(folder: URL) {
    let fm = FileManager.default
    var on = DeviceSyncSettings(); on.enabled = true; on.folder = folder.path; on.deviceName = "Studio"
    let a = DeviceSync(deviceID: "mac-c", persist: false, settings: on)
    on.deviceName = "Air"
    let b = DeviceSync(deviceID: "mac-d", persist: false, settings: on)
    let offered = RemoteConnection(address: "https://studio.tail1.ts.net/?k=KEY", host: "Studio.tail1.ts.net", app: "0.3.0")
    a.offerConnection(offered); a.waitForWrites()
    expect(!fm.fileExists(atPath: a.connectionFile.path), "connect: nothing goes up while ‘Let my other Macs connect’ is off")
    a.settings.sharesConnection = true; a.waitForWrites()
    expect(fm.fileExists(atPath: a.connectionFile.path), "connect: turned on, this Mac's address goes in its folder")
    expect((try? fm.removeItem(at: a.connectionFile)) != nil && !fm.fileExists(atPath: a.connectionFile.path), "connect: remote.json taken down from outside")
    a.offerConnection(offered); a.waitForWrites()
    expect(fm.fileExists(atPath: a.connectionFile.path), "connect: a remote.json taken down from outside comes back at the next offer of the same address")
    let listed = b.scanNow().first { $0.id == "mac-c" }
    expect(listed?.name == "Studio" && listed?.connection?.url?.absoluteString == "https://studio.tail1.ts.net/?k=KEY", "connect: the other Mac lists it with its address")
    expect(listed.map(b.reach) == .unknown, "connect: unknown until Tailscale was checked")
    b.onlineHosts = ["studio.tail1.ts.net"]
    expect(listed.map(b.reach) == .ready, "connect: online on Tailscale means ready")
    b.onlineHosts = []
    expect(listed.map(b.reach) == .offline, "connect: not online means off or asleep")
    let bad = RemoteConnection(address: "https://evil.example.com/?k=KEY", host: "studio.tail1.ts.net", app: "")
    let plain = RemoteConnection(address: "http://studio.tail1.ts.net/?k=KEY", host: "studio.tail1.ts.net", app: "")
    expect(bad.url == nil && plain.url == nil, "connect: only a tailnet https address of its own host is opened")
    a.offerConnection(nil); a.waitForWrites()
    expect(!fm.fileExists(atPath: a.connectionFile.path), "connect: the page turned off takes the address down")
    let byHand = try! JSONEncoder().encode(RemoteConnection(address: "https://studio.tail1.ts.net/?k=HAND", host: "studio.tail1.ts.net", app: ""))
    try? byHand.write(to: a.connectionFile)
    a.offerConnection(nil); a.waitForWrites()
    expect(fm.fileExists(atPath: a.connectionFile.path), "connect: with the page still off, a remote.json written by hand is not taken down again")
    try? fm.removeItem(at: a.connectionFile)
    a.offerConnection(offered); a.waitForWrites()
    a.settings.sharesConnection = false; a.waitForWrites()
    expect(!fm.fileExists(atPath: a.connectionFile.path), "connect: turning connecting off takes the address down")
    try? byHand.write(to: a.connectionFile)
    a.offerConnection(offered); a.waitForWrites()
    expect(fm.fileExists(atPath: a.connectionFile.path), "connect: with connecting off, the same address again leaves a remote.json written by hand")
    try? fm.removeItem(at: a.connectionFile)
    a.settings.sharesConnection = true; a.waitForWrites()
    a.settings.enabled = false; a.waitForWrites()
    expect(!fm.fileExists(atPath: a.connectionFile.path), "connect: turning the sync folder off takes it down too")
    expect(b.scanNow().first { $0.id == "mac-c" }?.connection == nil, "connect: then the other Mac has no address for it")
    var saved = DeviceSyncSettings(); saved.enabled = true
    let old = try! JSONSerialization.data(withJSONObject: ["enabled": true, "shareAll": false, "includeSchool": false])
    expect((try? JSONDecoder().decode(DeviceSyncSettings.self, from: old))?.sharesConnection == false && !saved.sharesConnection, "connect: older settings read as off")
}

/// "Sync skills & memory" (연동 1/3): a throwaway folder stands in for iCloud Drive; skills and memory are test stores.
func testKnowledgeSync() {
    let fm = FileManager.default
    let root = URL(fileURLWithPath: AccountStore.home).appendingPathComponent("knowledge-sync-" + UUID().uuidString)
    defer { try? fm.removeItem(at: root) }
    let folder = root.appendingPathComponent("sync"), skillsDir = root.appendingPathComponent("skills")
    let realCloud = fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Mobile Documents").standardizedFileURL.path
    let shared = KnowledgeSync.folder(DeviceSync.shared.folder).standardizedFileURL.path
    expect(shared.hasPrefix(URL(fileURLWithPath: AccountStore.home).standardizedFileURL.path + "/") && !shared.hasPrefix(realCloud),
           "knowledge sync's default folder is under the test home, not the real iCloud Drive: \(shared)")
    expect(!DeviceSync.shared.settings.syncsKnowledge && KnowledgeSync.shared.syncNow() == nil, "sync skills & memory is off until turned on")

    var on = DeviceSyncSettings(); on.folder = folder.path; on.deviceName = "Mac mini"; on.syncsKnowledge = true
    try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
    let syncA = DeviceSync(deviceID: "mac-a", persist: false, settings: on)
    expect(!syncA.settings.enabled && !syncA.settings.includeSchool, "it is on while chats from other Macs are off, Enterprise chats not included")
    let skills = SkillStore(folder: { skillsDir })
    var memory = MemoryData(), memoryBroken = false, recoveredAt: Date? = nil
    let a = KnowledgeSync(sync: syncA, skills: skills, memory: { memoryBroken ? nil : memory }, updateMemory: { edit in edit(&memory); return true },
                          recovered: { recoveredAt },
                          candidates: KnowledgeCandidates(root: root.appendingPathComponent("local-a")), local: root.appendingPathComponent("local-a"))
    _ = skills.save(name: "lens-cleaning", description: "Clean a lens", body: "1. Blow off dust", by: .user)
    _ = skills.save(name: "school-procedure", description: "Made in an Enterprise chat", body: "Steps", by: .ai)
    _ = skills.save(name: "old-skill", description: "Old", body: "Gone soon", by: .user)
    let reviewID = UUID()
    let mine = MemoryItem(text: "Prefers Word documents", by: "Claude")
    let reviewed = MemoryItem(text: "Uses Caltrain", by: "Claude", meeting: reviewID)
    memory.profile = "Postdoc"
    memory.items = [mine, reviewed]
    let ids = Dictionary(uniqueKeysWithValues: skills.list().map { ($0.name, $0.id.uuidString) })
    let knowledge = KnowledgeSync.folder(folder), myFolder = a.myFolder(folder)
    let changesFile = myFolder.appendingPathComponent("changes.jsonl")
    func lines() -> [KnowledgeChange] {
        ((try? String(contentsOf: changesFile, encoding: .utf8)) ?? "").split(separator: "\n")
            .compactMap { try? DeviceSync.decoder().decode(KnowledgeChange.self, from: Data($0.utf8)) }
    }
    func skillText(_ name: String) -> String? {
        try? String(contentsOf: myFolder.appendingPathComponent("skills/\(ids[name]!)/SKILL.md"), encoding: .utf8)
    }

    // The first pass: everything once, the host claimed.
    expect(a.syncNow() == 6, "the first pass writes all three skills, the profile and both facts")
    let first = lines()
    expect(first.count == 6 && first.allSatisfy { $0.op == .add && $0.initial == true && $0.base == nil && $0.hash != nil && $0.device == "mac-a" },
           "the first pass is all initial adds with a hash and no base")
    let lens = first.first { $0.id == ids["lens-cleaning"] }
    expect(lens?.kind == .skill && lens?.name == "lens-cleaning" && lens?.enabled == true && lens?.by == .user, "a skill line has its name, on/off and author")
    expect(first.first { $0.id == ids["school-procedure"] }?.by == .ai, "a skill an AI saved (an Enterprise chat's too) goes, by ai")
    expect(first.first { $0.id == mine.id.uuidString }?.by == .user && first.first { $0.id == reviewed.id.uuidString }?.by == .meeting
           && first.first { $0.id == reviewed.id.uuidString }?.text == "Uses Caltrain", "facts: the user's (asked for) and a review's, with their text")
    expect(first.first { $0.kind == .profile }?.text == "Postdoc", "the profile goes too")
    expect(skillText("lens-cleaning") == skills.read("lens-cleaning")?.document.render()
           && lens?.hash == SkillDocument.hash(skills.read("lens-cleaning")!.document.render()), "SKILL.md is the skill as written, its hash in the line")
    expect(KnowledgeSync.host(folder)?.device == "mac-a" && KnowledgeSync.host(folder)?.name == "Mac mini", "the first Mac to turn it on holds the meetings")
    expect(!fm.fileExists(atPath: folder.appendingPathComponent("devices").path), "chat copies are not written by it")

    // Nothing changed: nothing written.
    let before = try? Data(contentsOf: changesFile)
    expect(a.syncNow() == 0 && (try? Data(contentsOf: changesFile)) == before, "an unchanged pass writes no line")

    // Another Mac: its own folder; the host stays.
    on.deviceName = "MacBook"
    var memoryB = MemoryData()
    let skillsB = SkillStore(folder: { root.appendingPathComponent("skills-b") })
    let b = KnowledgeSync(sync: DeviceSync(deviceID: "mac-b", persist: false, settings: on), skills: skillsB,
                          memory: { memoryB }, updateMemory: { edit in edit(&memoryB); return true },
                          candidates: KnowledgeCandidates(root: root.appendingPathComponent("local-b")), local: root.appendingPathComponent("local-b"))
    expect(b.syncNow() == 6 && fm.fileExists(atPath: b.myFolder(folder).appendingPathComponent("state.json").path)
           && KnowledgeSync.host(folder)?.device == "mac-a", "another Mac takes the first Mac's six items, writes them in its own folder and leaves host.json as it is")
    expect(skillsB.list().map(\.id.uuidString).sorted() == ids.values.sorted() && memoryB.items.map(\.id) == [mine.id, reviewed.id]
           && memoryB.profile == "Postdoc", "the other Mac has the same skills and facts, under the same ids")

    // Changes: modify, disable, delete (tombstone), a review's change, a fact the user removed, the profile cleared.
    let lensHash = lens!.hash, oldHash = first.first { $0.id == ids["old-skill"] }!.hash
    _ = skills.save(name: "lens-cleaning", description: "Clean a lens", body: "1. Blow off dust\n2. Wipe once", by: .user)
    _ = skills.setEnabled("school-procedure", false)
    _ = skills.delete("old-skill")
    var changed = reviewed; changed.text = "Uses Caltrain and VTA"
    memory.history.append(MemoryChange(old: reviewed, new: changed.text, meeting: reviewID))
    memory.items = [changed]
    memory.profile = ""
    expect(a.syncNow() == 6, "six changes, six lines")
    let next = Array(lines().dropFirst(6))
    let modify = next.first { $0.id == ids["lens-cleaning"] }
    expect(modify?.op == .modify && modify?.base == lensHash && modify?.hash != lensHash && modify?.initial == nil && modify?.by == .user,
           "a modify names the hash it was made on")
    expect(skillText("lens-cleaning")?.contains("Wipe once") == true, "SKILL.md follows the change")
    let off = next.first { $0.id == ids["school-procedure"] }
    expect(off?.op == .disable && off?.enabled == false && off?.by == .user, "turning a skill off is a disable line")
    let gone = next.first { $0.id == ids["old-skill"] }
    expect(gone?.op == .delete && gone?.hash == nil && gone?.base == oldHash && gone?.name == "old-skill"
           && skills.tombstones().contains { $0.id.uuidString == ids["old-skill"] && $0.deletedAt == gone?.at }, "a delete is a tombstone line at the skill's deletion time")
    expect(!fm.fileExists(atPath: myFolder.appendingPathComponent("skills/\(ids["old-skill"]!)").path), "a deleted skill's SKILL.md leaves the folder")
    let fact = next.first { $0.id == reviewed.id.uuidString }
    expect(fact?.op == .modify && fact?.by == .meeting && fact?.text == "Uses Caltrain and VTA" && fact?.base == SkillDocument.hash("Uses Caltrain"),
           "a review's change to a fact is by meeting, on the old text's hash")
    let removed = next.first { $0.id == mine.id.uuidString }
    expect(removed?.op == .delete && removed?.by == .user && removed?.hash == nil && removed?.text == nil, "a fact removed is a tombstone line")
    expect(next.first { $0.kind == .profile }?.op == .delete, "the profile cleared is a delete")
    expect(knowledge.appendingPathComponent("mac-a/changes.jsonl").path == changesFile.path, "lines go to knowledge/<this Mac>/changes.jsonl")

    // An unreadable skills.json lists no skill: that is not every skill deleted.
    let index = skillsDir.appendingPathComponent("skills.json"), saved = try! Data(contentsOf: index)
    try! Data("{broken".utf8).write(to: index)
    expect(skills.list().isEmpty && a.syncNow() == 0 && lines().count == 12, "an unreadable skill index writes no tombstones")
    try! saved.write(to: index)
    expect(a.syncNow() == 0, "readable again: nothing to write")

    // Turning it off writes nothing more; on again, only what changed meanwhile.
    syncA.settings.syncsKnowledge = false
    _ = skills.setEnabled("school-procedure", true)
    expect(a.syncNow() == nil && lines().count == 12, "off: nothing is written")
    syncA.settings.syncsKnowledge = true
    expect(a.syncNow() == 1 && lines().last?.op == .enable && lines().last?.initial == nil, "on again: the change made while off goes out, not everything again")

    // An AI's edit, then the user turning the skill off before the pass: each line keeps its own author.
    _ = skills.save(name: "school-procedure", description: "Made in an Enterprise chat", body: "Steps, revised", by: .ai)
    _ = skills.setEnabled("school-procedure", false)
    expect(a.syncNow() == 2, "an edit and a turn-off: two lines")
    let pair = lines().suffix(2)
    expect(pair.first { $0.op == .modify }?.by == .ai && pair.first { $0.op == .disable }?.by == .user,
           "the edit stays the AI's, the turn-off is the user's")

    // An unreadable memory.json is not every fact deleted.
    let count = lines().count
    memoryBroken = true
    expect(a.syncNow() == 0 && lines().count == count, "an unreadable memory.json writes no tombstones")
    memoryBroken = false
    expect(a.syncNow() == 0, "readable again: nothing to write")
    let memoryFile = MemoryStore.file, keptMemory = try? Data(contentsOf: memoryFile)
    let keptRecovery = try? Data(contentsOf: MemoryStore.recoveredFile)
    let keptCopies = Set(MemoryStore.copies().map(\.name))
    try? fm.createDirectory(at: memoryFile.deletingLastPathComponent(), withIntermediateDirectories: true)
    try! Data("{broken".utf8).write(to: memoryFile)
    let brokenStore = MemoryStore()
    expect(brokenStore.readableSnapshot == nil && brokenStore.snapshot.items.isEmpty, "MemoryStore tells an unreadable file from an empty one")
    expect(brokenStore.update { $0.profile = "New" } && brokenStore.readableSnapshot?.profile == "New", "saved again: readable")
    if let keptMemory { try! keptMemory.write(to: memoryFile) } else { try? fm.removeItem(at: memoryFile) }
    if let keptRecovery { try! keptRecovery.write(to: MemoryStore.recoveredFile) } else { try? fm.removeItem(at: MemoryStore.recoveredFile) }
    for copy in MemoryStore.copies() where !keptCopies.contains(copy.name) {
        try! fm.removeItem(at: memoryFile.deletingLastPathComponent().appendingPathComponent(copy.name))
    }

    // A last line cut short by an earlier write: the next line starts on its own line.
    let handle = try! FileHandle(forWritingTo: changesFile)
    handle.seekToEndOfFile(); handle.write(Data("{\"kind\":\"memory\",\"op\":\"ad".utf8)); handle.closeFile()
    memory.profile = "Postdoc at Stanford"
    let rows = { ((try? String(contentsOf: changesFile, encoding: .utf8)) ?? "").split(separator: "\n") }
    expect(a.syncNow() == 1 && rows().count == lines().count + 1 && lines().last?.kind == .profile && lines().last?.text == "Postdoc at Stanford",
           "after a line cut short, the next line still reads")
    // Memory scope sync (memory plan 2-1): scope goes out on add and scope-only modify (base == hash) without breaking older Macs.
    let scopedFact = MemoryItem(text: "Prefers dark roast", by: "Claude", scope: .personal)
    memory.items.append(scopedFact)
    let beforeScopeRaw = rows().count
    expect(a.syncNow() == 1, "adding a scoped fact writes one line")
    let addedScoped = lines().last
    expect(addedScoped?.kind == .memory && addedScoped?.op == .add && addedScoped?.scope == "personal"
           && addedScoped?.hash == SkillDocument.hash("Prefers dark roast"),
           "memory add carries scope while keeping the text-only hash")
    // Scope-only change (user edit in Settings): emits modify with base == hash so older Macs skip cleanly.
    let scopeIndex = memory.items.firstIndex { $0.id == scopedFact.id }!
    memory.items[scopeIndex].scope = .work
    memory.items[scopeIndex].scopeByUser = true
    memory.items[scopeIndex].scopeAt = Date(timeIntervalSince1970: 1_800_000_500)
    expect(a.syncNow() == 1, "scope-only edit writes one line")
    let scopeOnlyLine = lines().last
    expect(scopeOnlyLine?.kind == .memory && scopeOnlyLine?.op == .modify
           && scopeOnlyLine?.base == SkillDocument.hash("Prefers dark roast")
           && scopeOnlyLine?.hash == SkillDocument.hash("Prefers dark roast")
           && scopeOnlyLine?.scope == "work" && scopeOnlyLine?.scopeBy == .user,
           "scope-only modify keeps base == hash and carries scope + user author")
    // Simulated older Mac decoder (without scope/scopeBy/scopeAt fields) decodes every line cleanly.
    struct LegacyKnowledgeChange: Decodable {
        let kind: String; let op: String; let id: String; let base: String?; let hash: String?; let text: String?
    }
    let rawLines = rows().dropFirst(beforeScopeRaw)
    let legacyDecoded = rawLines.compactMap { try? DeviceSync.decoder().decode(LegacyKnowledgeChange.self, from: Data($0.utf8)) }
    expect(legacyDecoded.count == 2 && legacyDecoded[1].op == "modify" && legacyDecoded[1].base == legacyDecoded[1].hash,
           "older Macs decode new scope lines without error and see base == hash on scope-only updates")
    expect(a.syncNow() == 0, "unchanged scope writes no extra line")

    // memory.json unreadable, then saved over once kept aside (MemoryStore.update): the facts and profile gone with it were
    // never read here, so no tombstone goes out and the other Macs keep theirs; later deletes go out as usual.
    let beforeRecovery = lines().count
    memory = MemoryData(); recoveredAt = Date(timeIntervalSince1970: 1_800_001_000)
    expect(a.syncNow() == 0 && lines().count == beforeRecovery, "a memory.json kept aside unread and saved over writes no tombstones")
    let afterRecovery = MemoryItem(text: "Saved after the recovery", by: "Claude")
    memory.items = [afterRecovery]
    expect(a.syncNow() == 1 && lines().last?.op == .add, "a fact saved after it goes out")
    memory.items = []
    expect(a.syncNow() == 1 && lines().last?.op == .delete && lines().last?.id == afterRecovery.id.uuidString,
           "and so does its delete: only the save over the unread file is taken for unread")

    print("PASS: knowledge sync: own folder, first full export, modify/enable/disable/tombstones with base hashes, scope sync & legacy compatibility, host kept, off writes nothing, unreadable stores and cut lines")
}

/// "Sync skills & memory" 2/3: two throwaway Mac folders and one throwaway sync folder stand in for two Macs and iCloud Drive.
func testKnowledgeSyncMerge() {
    let fm = FileManager.default
    let root = URL(fileURLWithPath: AccountStore.home).appendingPathComponent("knowledge-merge-" + UUID().uuidString)
    defer { try? fm.removeItem(at: root) }
    let folder = root.appendingPathComponent("sync")
    try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
    final class Mac {
        let sync: KnowledgeSync, skills: SkillStore, inbox: KnowledgeCandidates, support: URL
        var memory = MemoryData(), recovered: Date?
        init(_ id: String, _ name: String, root: URL, folder: URL) {
            var on = DeviceSyncSettings(); on.folder = folder.path; on.deviceName = name; on.syncsKnowledge = true
            support = root.appendingPathComponent(id)
            let skillsDir = support.appendingPathComponent("skills")
            skills = SkillStore(folder: { skillsDir })
            inbox = KnowledgeCandidates(root: support)
            var box: Mac?
            sync = KnowledgeSync(sync: DeviceSync(deviceID: id, persist: false, settings: on), skills: skills,
                                 memory: { box?.memory }, updateMemory: { edit in guard let mac = box else { return false }; edit(&mac.memory); return true },
                                 recovered: { box?.recovered }, candidates: inbox, local: support)
            box = self
        }
        func body(_ name: String) -> String? { skills.read(name)?.document.body }
        func rows() -> [KnowledgeCandidate] { inbox.globalRows() ?? [] }
    }
    let mini = Mac("mac-a", "Mac mini", root: root, folder: folder), book = Mac("mac-b", "MacBook", root: root, folder: folder)
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    func at(_ s: TimeInterval) -> Date { t0.addingTimeInterval(s) }

    // The Mac mini syncs first and holds the reviews; the MacBook takes its skills and facts under the same ids.
    _ = mini.skills.save(name: "lens-cleaning", description: "Clean a lens", body: "1. Blow off dust", by: .user, now: at(1))
    _ = mini.skills.save(name: "plot-style", description: "Plot figures", body: "Use 12 pt", by: .ai, now: at(2))
    let fact = MemoryItem(text: "Uses Caltrain", createdAt: at(3))
    mini.memory.items = [fact]
    expect(mini.sync.syncNow(now: at(10)) == 3 && mini.sync.isReviewHost, "the first Mac writes its three items and holds the reviews")
    expect(book.sync.syncNow(now: at(11)) == 3, "the second Mac applies them and writes them as its own first pass")
    let lensID = mini.skills.read("lens-cleaning")!.record.id
    expect(book.skills.read("lens-cleaning")?.record.id == lensID && book.skills.read("lens-cleaning")?.record.createdBy == .user
           && book.skills.read("lens-cleaning")?.record.userLocked == false
           && book.skills.read("plot-style")?.record.createdBy == .ai && book.memory.items.map(\.id) == [fact.id],
           "same ids, the user's skill the user's (its 🔒 is each Mac's own switch), the AI's skill still the AI's")
    expect(!book.sync.isReviewHost && KnowledgeSync.host(folder)?.device == "mac-a", "the other Mac does not hold reviews")
    let miniHistory = mini.skills.history().count
    expect(mini.sync.syncNow(now: at(12)) == 0 && mini.skills.history().count == miniHistory && mini.memory.items == [fact],
           "the other Mac's copy of the same items changes nothing on the first")

    // A change and a switch go across; a SKILL.md that does not match its line yet waits, the rest still applies.
    _ = book.skills.save(name: "lens-cleaning", description: "Clean a lens", body: "1. Blow off dust\n2. Wipe once", by: .user, now: at(100))
    _ = book.skills.setEnabled("plot-style", false, now: at(101))
    expect(book.sync.syncNow(now: at(110)) == 2, "a modify and a disable")
    let lensFile = book.sync.myFolder(folder).appendingPathComponent("skills/\(lensID.uuidString)/SKILL.md")
    let lensText = try! Data(contentsOf: lensFile)
    try! Data("---\nname: lens-cleaning\ndescription: Clean a lens\n---\nsomething newer\n".utf8).write(to: lensFile)
    let bookLines = KnowledgeSync.lines(book.sync.myFolder(folder).appendingPathComponent("changes.jsonl")).count
    _ = mini.sync.syncNow(now: at(120))
    expect(mini.body("lens-cleaning") == "1. Blow off dust" && mini.skills.read("plot-style")?.record.enabled == false
           && (mini.sync.loadCursor().read["mac-b"] ?? 0) < bookLines, "a SKILL.md that does not match waits; the switch is applied")
    try! lensText.write(to: lensFile)
    _ = mini.sync.syncNow(now: at(121))
    expect(mini.body("lens-cleaning") == "1. Blow off dust\n2. Wipe once" && mini.sync.loadCursor().read["mac-b"] == bookLines,
           "then it applies, and this Mac keeps how far it read each Mac")
    expect(mini.skills.read("lens-cleaning")?.record.userLocked == false
           && mini.skills.history().last { $0.skillID == lensID }?.by == .user, "applied as the user's change")
    _ = book.sync.syncNow(now: at(122))

    // A delete wins over a change made beside it, which goes to the inbox; the deleted skill never comes back.
    _ = book.skills.save(name: "plot-style", description: "Plot figures", body: "Use 14 pt", by: .ai, now: at(200))
    expect(book.sync.syncNow(now: at(210)) == 1, "the MacBook's AI edit goes out")
    _ = mini.skills.delete("plot-style", now: at(205))
    _ = mini.sync.syncNow(now: at(220))
    expect(mini.skills.read("plot-style") == nil, "the Mac that deleted it does not take the edit made beside the delete")
    _ = book.sync.syncNow(now: at(230))
    let lostEdit = book.rows().first { $0.origin == "sync" && $0.content["body"] == "Use 14 pt" }
    expect(book.skills.read("plot-style") == nil && book.skills.tombstones().contains { $0.name == "plot-style" } && lostEdit != nil,
           "the other Mac deletes it too and puts its edit in the inbox")
    _ = mini.sync.syncNow(now: at(240))
    expect(mini.skills.read("plot-style") == nil && mini.rows().contains { $0.id == lostEdit?.id && $0.state == .pending },
           "no resurrection, and the review Mac has that candidate")

    // The user's change beats a review's made beside it on the other Mac, on both Macs; the review's text goes to the inbox.
    let lockedHash = mini.skills.read("lens-cleaning")!.record.contentHash
    _ = mini.skills.save(name: "lens-cleaning", description: "Clean a lens", body: "A-meeting", by: .meeting, now: at(300), approved: lockedHash)
    _ = book.skills.save(name: "lens-cleaning", description: "Clean a lens", body: "B-user", by: .user, now: at(310))
    _ = mini.sync.syncNow(now: at(320))
    _ = book.sync.syncNow(now: at(330))
    expect(book.body("lens-cleaning") == "B-user", "the MacBook keeps the user's version")
    _ = mini.sync.syncNow(now: at(340))
    let setAside = mini.rows().filter { $0.content["body"] == "A-meeting" }
    expect(mini.body("lens-cleaning") == "B-user" && setAside.count == 1 && setAside.first?.content["replaces"] == "lens-cleaning"
           && setAside.first?.state == .pending && book.rows().contains { $0.id == setAside.first?.id },
           "the Mac mini takes the user's version; the review's text is one candidate, the same on both Macs")

    // Both by the user: the later stays for now and both versions go to the review as one conflict-merge candidate.
    mini.memory.history.append(MemoryChange(old: mini.memory.items[0], new: "Uses Caltrain and VTA", at: at(400)))
    mini.memory.items[0].text = "Uses Caltrain and VTA"
    book.memory.history.append(MemoryChange(old: book.memory.items[0], new: "Uses Caltrain and BART", at: at(410)))
    book.memory.items[0].text = "Uses Caltrain and BART"
    _ = mini.sync.syncNow(now: at(420))
    _ = book.sync.syncNow(now: at(430))
    _ = mini.sync.syncNow(now: at(440))
    let merge = mini.rows().filter { $0.kind == .memory && $0.origin == "sync" }
    expect(mini.memory.items.map(\.text) == ["Uses Caltrain and BART"] && book.memory.items.map(\.text) == ["Uses Caltrain and BART"],
           "both Macs keep the later fact for now")
    expect(merge.count == 1 && merge.first?.content["text"] == "Uses Caltrain and VTA" && merge.first?.content["replaces_id"] == fact.id.uuidString
           && (merge.first?.evidence.contains("충돌 병합") == true || merge.first?.evidence.contains("Conflict merge") == true)
           && merge.first?.evidence.contains("Uses Caltrain and BART") == true, "one conflict-merge candidate with both versions")

    // An edit undone (X → Y → X) on the Mac mini while the MacBook's own X → Y was still on its way: the late line does not
    // undo the undo, and the MacBook takes the undo too.
    func edit(_ mac: Mac, _ id: UUID, _ text: String, _ s: TimeInterval) {
        let i = mac.memory.items.firstIndex { $0.id == id }!
        mac.memory.history.append(MemoryChange(old: mac.memory.items[i], new: text, at: at(s)))
        mac.memory.items[i].text = text
    }
    let coffee = MemoryItem(text: "Prefers drip coffee", createdAt: at(450))
    mini.memory.items.append(coffee)
    _ = mini.sync.syncNow(now: at(451)); _ = book.sync.syncNow(now: at(452)); _ = mini.sync.syncNow(now: at(453))
    let bookChanges = book.sync.myFolder(folder).appendingPathComponent("changes.jsonl")
    let delivered = try! Data(contentsOf: bookChanges)
    edit(book, coffee.id, "Prefers pour-over", 455)
    _ = book.sync.syncNow(now: at(456))
    let full = try! Data(contentsOf: bookChanges)
    try! delivered.write(to: bookChanges)   // iCloud has not brought the MacBook's line to the Mac mini yet
    edit(mini, coffee.id, "Prefers pour-over", 457); _ = mini.sync.syncNow(now: at(458))
    edit(mini, coffee.id, "Prefers drip coffee", 459); _ = mini.sync.syncNow(now: at(460))
    try! full.write(to: bookChanges)
    _ = mini.sync.syncNow(now: at(461))
    _ = book.sync.syncNow(now: at(462))
    func text(_ mac: Mac, _ id: UUID) -> String? { mac.memory.items.first { $0.id == id }?.text }
    expect(text(mini, coffee.id) == "Prefers drip coffee" && text(book, coffee.id) == "Prefers drip coffee",
           "a late X → Y does not undo an undo; both Macs keep the later X")

    // An AI's delete beside the user's change: the user's change stays on both Macs (on the deleting Mac under a new id).
    _ = mini.skills.save(name: "trip-plan", description: "Plan trips", body: "Caltrain first", by: .ai, now: at(463))
    _ = mini.sync.syncNow(now: at(464)); _ = book.sync.syncNow(now: at(465)); _ = mini.sync.syncNow(now: at(466))
    let tripID = mini.skills.read("trip-plan")!.record.id
    if case .deleted = mini.skills.delete("trip-plan", by: .ai, now: at(470)) {} else { expect(false, "the Mac mini's AI deletes it") }
    _ = book.skills.save(name: "trip-plan", description: "Plan trips", body: "Caltrain first, then VTA", by: .user, now: at(471))
    _ = mini.sync.syncNow(now: at(472))
    _ = book.sync.syncNow(now: at(473))
    _ = mini.sync.syncNow(now: at(474))
    _ = book.sync.syncNow(now: at(475))
    expect(book.body("trip-plan") == "Caltrain first, then VTA" && book.skills.read("trip-plan")?.record.id == tripID,
           "the MacBook keeps the user's change under its id")
    expect(mini.body("trip-plan") == "Caltrain first, then VTA" && mini.skills.read("trip-plan")?.record.id != tripID,
           "the Mac mini brings it back under a new id")
    _ = book.skills.save(name: "trip-plan", description: "Plan trips", body: "Walk to the station", by: .user, now: at(476))
    _ = book.sync.syncNow(now: at(477)); _ = mini.sync.syncNow(now: at(478)); _ = book.sync.syncNow(now: at(479))
    expect(mini.body("trip-plan") == "Walk to the station" && book.skills.read("trip-plan")?.record.id == tripID
           && mini.skills.list().filter { $0.name == "trip-plan" }.count == 1, "later changes still reach it through the alias")

    // A conflict candidate the inbox cannot take yet stays in the cursor file and reaches the inbox on a later pass.
    let bus = MemoryItem(text: "Takes the 22 bus", createdAt: at(480))
    mini.memory.items.append(bus)
    _ = mini.sync.syncNow(now: at(481)); _ = book.sync.syncNow(now: at(482)); _ = mini.sync.syncNow(now: at(483))
    edit(mini, bus.id, "Takes the 22 bus at 8", 484); _ = mini.sync.syncNow(now: at(485))
    edit(book, bus.id, "Takes the 22 bus at 9", 484.5)
    let bookInbox = book.inbox.globalFile, inboxData = try? Data(contentsOf: bookInbox)
    try? fm.removeItem(at: bookInbox); try! fm.createDirectory(at: bookInbox, withIntermediateDirectories: true)
    _ = book.sync.syncNow(now: at(486))
    let held = book.sync.loadCursor().conflicts ?? []
    expect(held.count == 1 && held.first?.content["text"] == "Takes the 22 bus at 8", "the inbox cannot be written: the candidate waits in the cursor file")
    try! fm.removeItem(at: bookInbox); if let inboxData { try! inboxData.write(to: bookInbox) }
    _ = book.sync.syncNow(now: at(487))
    expect(book.sync.loadCursor().conflicts == nil && book.rows().contains { $0.id == held.first?.id }, "then it goes into the inbox")
    _ = mini.sync.syncNow(now: at(488)); _ = book.sync.syncNow(now: at(489))

    // The profile cleared on the Mac mini after the MacBook changed it from the same version: both keep the later clear.
    mini.memory.profile = "Postdoc at Stanford"
    _ = mini.sync.syncNow(now: at(490)); _ = book.sync.syncNow(now: at(491)); _ = mini.sync.syncNow(now: at(492))
    let profileDelivered = try! Data(contentsOf: bookChanges)
    book.memory.profile = "Postdoc at Stanford, Ginzton Lab"; _ = book.sync.syncNow(now: at(493))
    let profileFull = try! Data(contentsOf: bookChanges)
    try! profileDelivered.write(to: bookChanges)
    mini.memory.profile = ""; _ = mini.sync.syncNow(now: at(494))
    try! profileFull.write(to: bookChanges)
    _ = mini.sync.syncNow(now: at(495))
    _ = book.sync.syncNow(now: at(496))
    _ = mini.sync.syncNow(now: at(497))
    expect(mini.memory.profile.isEmpty && book.memory.profile.isEmpty, "both Macs keep the later clear")

    // Candidates: the MacBook only proposes; the review Mac takes its pending rows, and its outcome goes back.
    func candidate(_ name: String) -> KnowledgeCandidate {
        KnowledgeCandidate(kind: .skill, content: ["name": name, "description": "d", "body": "b"], evidence: "seen twice", accountID: "a",
                           accountName: "ChatGPT", chatID: UUID(), turnID: UUID(), todoID: nil)
    }
    let fromBook = candidate("from-book"), fromMini = candidate("from-mini")
    expect(book.inbox.submit(fromBook, project: nil) == nil && mini.inbox.submit(fromMini, project: nil) == nil, "candidates proposed on each Mac")
    book.sync.shareable = { [fromBook.id] }; mini.sync.shareable = { [fromMini.id] }
    _ = book.sync.syncNow(now: at(500))
    _ = mini.sync.syncNow(now: at(510))
    expect(mini.rows().first { $0.id == fromBook.id }?.origin == "mac-b" && mini.rows().first { $0.id == fromBook.id }?.state == .pending,
           "the review Mac adds the other Mac's candidate to its inbox")
    _ = book.sync.syncNow(now: at(520))
    expect(!book.rows().contains { $0.id == fromMini.id }, "a Mac that does not hold reviews does not collect the others' candidates")
    expect(mini.inbox.settle([fromBook.id: .applied]), "the review applies it")
    _ = mini.sync.syncNow(now: at(530))
    _ = book.sync.syncNow(now: at(540))
    expect(book.rows().first { $0.id == fromBook.id }?.state == .applied && book.sync.shareable().contains(fromBook.id),
           "the outcome reaches the Mac that proposed it")

    // The receiver already applied the forget and echoed its tombstone before the sender undoes it.
    func forget(_ mac: Mac, _ id: UUID, at time: Date) -> UUID {
        let i = mac.memory.items.firstIndex { $0.id == id }!
        let change = MemoryChange(old: mac.memory.items.remove(at: i), at: time)
        mac.memory.history.append(change)
        return change.id
    }
    let restoredFact = MemoryItem(text: "Walks to the lab", createdAt: at(541))
    mini.memory.items.append(restoredFact)
    _ = mini.sync.syncNow(now: at(542)); _ = book.sync.syncNow(now: at(543))
    let miniChanges = mini.sync.myFolder(folder).appendingPathComponent("changes.jsonl")
    let firstAdd = KnowledgeSync.lines(miniChanges).compactMap { $0 }.last
    expect(firstAdd?.createdAt == nil && firstAdd?.lifecycleAt == nil && firstAdd?.changedAt == at(541)
           && book.memory.items.first { $0.id == restoredFact.id }?.createdAt == at(541),
           "a legacy add without the new fields uses its line date for creation and comparison")
    let forgotten = forget(mini, restoredFact.id, at: at(548.1))
    _ = mini.sync.syncNow(now: at(548.2)); _ = book.sync.syncNow(now: at(548.3))
    expect(text(book, restoredFact.id) == nil, "the first forget already reached the MacBook")
    expect(mini.memory.undo(forgotten, now: at(548.4)), "undo restores the forgotten fact locally")
    _ = mini.sync.syncNow(now: at(548.5)); _ = book.sync.syncNow(now: at(548.6))
    let restoredAdd = KnowledgeSync.lines(miniChanges).compactMap { $0 }.last
    expect(restoredAdd?.op == .add && restoredAdd?.changedAt == at(548.4) && restoredAdd?.createdAt == at(541),
           "the restore row carries its own change time and the original date")
    expect(text(mini, restoredFact.id) == restoredFact.text && text(book, restoredFact.id) == restoredFact.text
           && mini.memory.items.first { $0.id == restoredFact.id }?.createdAt == at(541)
           && book.memory.items.first { $0.id == restoredFact.id }?.createdAt == at(541),
           "both Macs keep the restored fact at its original creation date")
    _ = forget(book, restoredFact.id, at: at(548.7))
    _ = book.sync.syncNow(now: at(548.8)); _ = mini.sync.syncNow(now: at(548.9))
    expect(text(mini, restoredFact.id) == nil && text(book, restoredFact.id) == nil,
           "a later forget wins even in the same second as the restore")

    let legacyFact = MemoryItem(text: "Takes the stairs", createdAt: at(550))
    mini.memory.items.append(legacyFact)
    _ = mini.sync.syncNow(now: at(551)); _ = book.sync.syncNow(now: at(552))
    _ = forget(book, legacyFact.id, at: at(553))
    _ = book.sync.syncNow(now: at(554))
    var legacyRows = try! Data(contentsOf: bookChanges).split(separator: 10)
    var legacyDelete = try! KnowledgeSync.decoder().decode(KnowledgeChange.self, from: legacyRows.removeLast())
    expect(legacyDelete.id == legacyFact.id.uuidString && legacyDelete.op == .delete, "the last row is the test tombstone")
    legacyDelete.lifecycleAt = nil
    let rowEncoder = KnowledgeSync.encoder(); rowEncoder.outputFormatting = [.sortedKeys]
    legacyRows.append(try! rowEncoder.encode(legacyDelete))
    var legacyLog = Data()
    for row in legacyRows { legacyLog.append(row); legacyLog.append(10) }
    try! legacyLog.write(to: bookChanges)
    _ = mini.sync.syncNow(now: at(555))
    expect(text(mini, legacyFact.id) == nil, "a legacy forget without a lifecycle timestamp still deletes")

    // Skills already dated the Undo in history. The receiver must clear the local tombstone under the same id.
    _ = mini.skills.save(name: "prepare-sample", description: "Prepare a sample", body: "Rinse once", by: .user, now: at(556))
    _ = mini.skills.setEnabled("prepare-sample", false, now: at(557))
    let sampleID = mini.skills.read("prepare-sample")!.record.id
    _ = mini.sync.syncNow(now: at(558)); _ = book.sync.syncNow(now: at(559))
    _ = mini.skills.delete("prepare-sample", now: at(560.2))
    _ = mini.sync.syncNow(now: at(560.3)); _ = book.sync.syncNow(now: at(560.4))
    expect(book.body("prepare-sample") == nil && book.skills.tombstones().contains { $0.id == sampleID },
           "the MacBook already has the deleted skill's local tombstone")
    // The Undo lands in the delete's second: only the exact times tell them apart.
    if case .undone = mini.skills.undo(now: at(560.7), change: mini.skills.history().last?.id) {} else { expect(false, "undo the skill delete") }
    _ = mini.sync.syncNow(now: at(564)); _ = book.sync.syncNow(now: at(565))
    expect(mini.body("prepare-sample") == "Rinse once" && book.body("prepare-sample") == "Rinse once"
           && book.skills.read("prepare-sample")?.record.id == sampleID && book.skills.read("prepare-sample")?.record.enabled == false
           && !book.skills.tombstones().contains { $0.id == sampleID }, "the skill returns with its id and enabled state on the other Mac")
    _ = book.skills.delete("prepare-sample", now: at(566))
    _ = book.sync.syncNow(now: at(567)); _ = mini.sync.syncNow(now: at(568))
    expect(mini.body("prepare-sample") == nil && book.body("prepare-sample") == nil, "the later skill delete reaches both Macs")
    let newMac = Mac("mac-c", "iMac", root: root, folder: folder)
    _ = newMac.sync.syncNow(now: at(569))
    expect(text(newMac, restoredFact.id) == nil && newMac.body("prepare-sample") == nil,
           "a fresh Mac does not revive items with a delete after their restore")

    // The review Mac quiet for over a week: the other Mac takes over, and the old one no longer holds reviews.
    let week = KnowledgeSync.quiet
    expect(book.sync.syncNow(now: at(569 + week - 3_600)) != nil && !book.sync.isReviewHost, "within a week the review Mac stays")
    _ = book.sync.syncNow(now: at(569 + week + 3_600))
    expect(book.sync.isReviewHost && KnowledgeSync.host(folder)?.device == "mac-b", "after a week without a pass the next Mac takes over")
    _ = mini.sync.syncNow(now: at(569 + week + 7_200))
    expect(!mini.sync.isReviewHost && book.sync.isReviewHost, "the old review Mac comes back and leaves the reviews to the new one")
    let early = KnowledgeHost(device: "mac-c", name: "iMac", since: at(0)), late = KnowledgeHost(device: "mac-a", name: "Mac mini", since: at(5))
    let devices = ["mac-c": KnowledgeDevice(name: "iMac", since: at(0), at: at(9))]
    expect(KnowledgeSync.reviewHost([late, early], devices: devices, me: "mac-a", now: at(10)) == ("mac-c", false),
           "two Macs that claimed at once: both take the earlier claim")

    // The review: a row from another Mac is reviewed without its chat; this Mac's own rows still need theirs.
    let shared = KnowledgeCandidates.shared, inboxFile = KnowledgeCandidates.file(nil), kept = try? Data(contentsOf: inboxFile)
    defer { if let kept { try? kept.write(to: inboxFile) } else { try? fm.removeItem(at: inboxFile) } }
    var remoteRow = candidate("from-other-mac"); remoteRow.origin = "mac-b"
    let orphan = candidate("chat-gone")
    expect(shared.merge([remoteRow, orphan], adding: true), "rows in this Mac's inbox")
    let eligible = KnowledgeReviewLink.eligible(Discussion(model: AppModel(persist: false))).map(\.row.id)
    expect(eligible.contains(remoteRow.id) && !eligible.contains(orphan.id), "another Mac's candidate is reviewed here; one whose chat is gone is not")

    // Memory scope merge (memory plan 2-1): scope syncs across Macs, user choice beats AI/review, old Mac text edits
    // preserve local scope, and unknown future scope values are ignored safely.
    let scopedA = MemoryItem(text: "Drinks pour-over coffee", createdAt: at(700), scope: .personal)
    mini.memory.items.append(scopedA)
    _ = mini.sync.syncNow(now: at(701)); _ = book.sync.syncNow(now: at(702)); _ = mini.sync.syncNow(now: at(703))
    func scopeOf(_ mac: Mac, _ id: UUID) -> MemoryScope? { mac.memory.items.first { $0.id == id }?.scope }
    expect(scopeOf(book, scopedA.id) == .personal, "new scoped fact syncs its scope to the other Mac")
    // Mac mini classifies via review (.work at t=710) while MacBook user sets .core (earlier at t=705): user wins on both Macs!
    if let i = mini.memory.items.firstIndex(where: { $0.id == scopedA.id }) {
        mini.memory.items[i].scope = .work; mini.memory.items[i].scopeByUser = nil; mini.memory.items[i].scopeAt = at(710)
    }
    if let i = book.memory.items.firstIndex(where: { $0.id == scopedA.id }) {
        book.memory.items[i].scope = .core; book.memory.items[i].scopeByUser = true; book.memory.items[i].scopeAt = at(705)
    }
    _ = mini.sync.syncNow(now: at(711)); _ = book.sync.syncNow(now: at(712))
    _ = mini.sync.syncNow(now: at(713)); _ = book.sync.syncNow(now: at(714))
    expect(scopeOf(mini, scopedA.id) == .core && scopeOf(book, scopedA.id) == .core
           && mini.memory.items.first { $0.id == scopedA.id }?.scopeByUser == true,
           "user scope choice beats a later AI/review scope change on both Macs")
    // User clearing scope to nil ("") syncs to the other Mac without echoing a redundant scope-only line back.
    if let i = mini.memory.items.firstIndex(where: { $0.id == scopedA.id }) {
        mini.memory.items[i].scope = nil; mini.memory.items[i].scopeByUser = true; mini.memory.items[i].scopeAt = at(720)
    }
    expect(mini.sync.syncNow(now: at(721)) == 1, "clearing scope writes one line on the editing Mac")
    expect(book.sync.syncNow(now: at(722)) == 0, "the receiving Mac applies the scope update without echoing another line")
    expect(scopeOf(book, scopedA.id) == nil && book.memory.items.first { $0.id == scopedA.id }?.scopeByUser == true,
           "user clearing scope syncs to the other Mac")
    // A review-classified scope keeps meeting authorship across Macs and does not echo back.
    let reviewFact = MemoryItem(text: "Likes jazz standards", createdAt: at(723))
    mini.memory.items.append(reviewFact)
    _ = mini.sync.syncNow(now: at(724)); _ = book.sync.syncNow(now: at(725))
    if let i = mini.memory.items.firstIndex(where: { $0.id == reviewFact.id }) {
        mini.memory.items[i].scope = .personal; mini.memory.items[i].scopeAt = at(726); mini.memory.items[i].scopeMeeting = UUID()
    }
    expect(mini.sync.syncNow(now: at(727)) == 1 && book.sync.syncNow(now: at(728)) == 0,
           "review classification writes once on the host Mac and does not echo on the receiving Mac")
    expect(scopeOf(book, reviewFact.id) == .personal && book.memory.items.first { $0.id == reviewFact.id }?.scopeMeeting != nil,
           "receiving Mac preserves review scope and its meeting authorship")
    // Old Mac editing text (line without scope field) preserves the new Mac's existing scope; unknown future scope is ignored.
    if let i = mini.memory.items.firstIndex(where: { $0.id == scopedA.id }) {
        mini.memory.items[i].scope = .personal; mini.memory.items[i].scopeByUser = true; mini.memory.items[i].scopeAt = at(730)
    }
    _ = mini.sync.syncNow(now: at(731)); _ = book.sync.syncNow(now: at(732))
    let oldTextHash = SkillDocument.hash("Drinks pour-over coffee")
    let newTextHash = SkillDocument.hash("Drinks pour-over coffee every morning")
    let legacyTextEdit = KnowledgeChange(kind: .memory, op: .modify, id: scopedA.id.uuidString, at: at(740), by: .user,
                                         base: oldTextHash, hash: newTextHash, text: "Drinks pour-over coffee every morning",
                                         device: "mac-b")
    let futureScopeEdit = KnowledgeChange(kind: .memory, op: .modify, id: scopedA.id.uuidString, at: at(745), by: .user,
                                          base: newTextHash, hash: newTextHash, text: "Drinks pour-over coffee every morning",
                                          device: "mac-b", scope: "future_scope", scopeBy: .user,
                                          scopeAt: at(745).timeIntervalSinceReferenceDate)
    let enc = KnowledgeSync.encoder(); enc.outputFormatting = [.sortedKeys]
    var appended = Data()
    for row in [legacyTextEdit, futureScopeEdit] { appended.append(try! enc.encode(row)); appended.append(10) }
    expect(KnowledgeSync.append(appended, to: bookChanges), "appended legacy text edit and future-scope edit")
    _ = mini.sync.syncNow(now: at(750))
    expect(text(mini, scopedA.id) == "Drinks pour-over coffee every morning"
           && scopeOf(mini, scopedA.id) == .personal,
           "an older Mac's text edit without scope and an unknown future scope both preserve the local scope")

    // memory.json unreadable on one Mac and saved over (MemoryStore.update keeps it aside): what its state.json still lists
    // was never read there, so the profile the other Mac changed meanwhile is taken, and no fact or profile is deleted.
    let recoveryFolder = root.appendingPathComponent("sync-recovery")
    try? fm.createDirectory(at: recoveryFolder, withIntermediateDirectories: true)
    let broke = Mac("mac-r1", "Mac mini", root: root, folder: recoveryFolder), other = Mac("mac-r2", "MacBook", root: root, folder: recoveryFolder)
    let caltrain = MemoryItem(text: "Rides Caltrain", createdAt: at(800))
    broke.memory.profile = "Postdoc"; broke.memory.items = [caltrain]
    _ = broke.sync.syncNow(now: at(801)); _ = other.sync.syncNow(now: at(802)); _ = broke.sync.syncNow(now: at(803))
    other.memory.profile = "Postdoc at Stanford"; _ = other.sync.syncNow(now: at(804))
    let afterUnread = MemoryItem(text: "Saved after the unread file", createdAt: at(805))
    broke.memory = MemoryData(); broke.memory.items = [afterUnread]; broke.recovered = at(805)
    _ = broke.sync.syncNow(now: at(806))
    expect(broke.memory.profile == "Postdoc at Stanford", "the other Mac's profile change is taken, not beaten by a clear never made")
    _ = other.sync.syncNow(now: at(807))
    expect(other.memory.profile == "Postdoc at Stanford" && Set(other.memory.items.map(\.id)) == [caltrain.id, afterUnread.id],
           "the other Mac keeps its facts and profile and gets the new fact")

    print("PASS: knowledge sync 2/3: other Macs' changes applied once, waits for SKILL.md, tombstones, user first (also over an AI delete), undone edits, held conflicts, profile clears, conflict-merge candidates, scope sync & legacy compatibility, review Mac and takeover")
}

/// 연동 A③: a skill renamed on one Mac to a name another skill has here, or a line refused for good, never stops the cursor.
func testKnowledgeSyncNameClash() {
    let fm = FileManager.default
    let root = URL(fileURLWithPath: AccountStore.home).appendingPathComponent("knowledge-names-" + UUID().uuidString)
    defer { try? fm.removeItem(at: root) }
    let folder = root.appendingPathComponent("sync")
    try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
    final class Mac {
        let sync: KnowledgeSync, skills: SkillStore, inbox: KnowledgeCandidates, support: URL
        var memory = MemoryData()
        init(_ id: String, _ name: String, root: URL, folder: URL) {
            var on = DeviceSyncSettings(); on.folder = folder.path; on.deviceName = name; on.syncsKnowledge = true
            support = root.appendingPathComponent(id)
            let skillsDir = support.appendingPathComponent("skills")
            skills = SkillStore(folder: { skillsDir })
            inbox = KnowledgeCandidates(root: support)
            var box: Mac?
            sync = KnowledgeSync(sync: DeviceSync(deviceID: id, persist: false, settings: on), skills: skills,
                                 memory: { box?.memory }, updateMemory: { edit in guard let mac = box else { return false }; edit(&mac.memory); return true },
                                 candidates: inbox, local: support)
            box = self
        }
        func skill(_ name: String) -> SkillDetail? { skills.read(name) }
        func rows() -> [KnowledgeCandidate] { inbox.globalRows() ?? [] }
        func names() -> [String] { skills.list().map(\.name).sorted() }
    }
    let mini = Mac("mac-a", "Mac mini", root: root, folder: folder), book = Mac("mac-b", "MacBook", root: root, folder: folder)
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    func at(_ s: TimeInterval) -> Date { t0.addingTimeInterval(s) }
    func clashes(_ mac: Mac) -> [KnowledgeCandidate] {
        mac.rows().filter { $0.origin == "sync" && ($0.evidence.contains("이름 충돌 병합") || $0.evidence.contains("Name conflict merge")) }
    }
    let bookChanges = book.sync.myFolder(folder).appendingPathComponent("changes.jsonl")

    _ = mini.skills.save(name: "lens-cleaning", description: "Clean a lens", body: "Blow off dust", by: .user, now: at(1))
    _ = mini.sync.syncNow(now: at(10)); _ = book.sync.syncNow(now: at(11)); _ = mini.sync.syncNow(now: at(12))
    let lensID = mini.skill("lens-cleaning")!.record.id

    // The Mac mini's user makes "plot-style" while the MacBook's user renames lens-cleaning to "plot-style"; the MacBook
    // also adds a fact and a skill after it. The Mac mini's cursor stands right at the rename line, as the old code left it.
    _ = mini.skills.save(name: "plot-style", description: "Plot figures", body: "Use 12 pt", by: .user, now: at(50))
    _ = mini.skills.setLocked("plot-style", true)
    let plotID = mini.skill("plot-style")!.record.id
    let renameLine = KnowledgeSync.lines(bookChanges).count
    _ = book.skills.save(name: "plot-style", description: "Clean a lens", body: "Blow off dust", by: .user, id: lensID, now: at(60))
    book.memory.items = [MemoryItem(text: "Uses Caltrain", createdAt: at(61))]
    _ = book.skills.save(name: "trip-plan", description: "Plan trips", body: "Caltrain first", by: .user, now: at(62))
    expect(book.sync.syncNow(now: at(70)) == 3, "the MacBook writes the rename and the two lines after it")
    var stuck = mini.sync.loadCursor(); stuck.read["mac-b"] = renameLine; mini.sync.saveCursor(stuck)
    _ = mini.sync.syncNow(now: at(80))
    let bookLines = KnowledgeSync.lines(bookChanges).count
    expect(mini.sync.loadCursor().read["mac-b"] == bookLines, "the cursor moves past the rename line")
    expect(mini.skill("plot-style")?.record.id == plotID && mini.skill("plot-style")?.document.body == "Use 12 pt"
           && mini.skill("plot-style")?.record.userLocked == true,
           "the user's 🔒 skill that had the name first keeps it, untouched")
    expect(mini.skill("plot-style-2")?.record.id == lensID && mini.skill("plot-style-2")?.document.body == "Blow off dust"
           && mini.skill("lens-cleaning") == nil, "the renamed skill is applied under a free name")
    expect(mini.memory.items.map(\.text) == ["Uses Caltrain"] && mini.skill("trip-plan")?.document.body == "Caltrain first",
           "the lines after it are applied")
    let clash = clashes(mini)
    expect(clash.count == 1 && clash.first?.content["name"] == "plot-style-2" && clash.first?.content["replaces"] == "plot-style"
           && clash.first?.state == .pending && clash.first?.evidence.contains("Use 12 pt") == true,
           "one name-conflict-merge candidate for the review, with both skills")

    // The MacBook takes the new name as a change on its own version: the same two skills, no conflict on top.
    _ = book.sync.syncNow(now: at(90)); _ = mini.sync.syncNow(now: at(91)); _ = book.sync.syncNow(now: at(92))
    expect(book.skill("plot-style")?.record.id == plotID && book.skill("plot-style-2")?.record.id == lensID
           && book.names() == mini.names() && book.names() == ["plot-style", "plot-style-2", "trip-plan"], "both Macs end alike")
    // The MacBook meets no clash (its rename and the new skill come in one batch: settle), so the candidate stays the
    // review Mac's own.
    expect(book.rows().filter { $0.origin == "sync" }.allSatisfy { row in clash.contains { $0.id == row.id } }
           && mini.rows().filter { $0.origin == "sync" }.map(\.id) == clash.map(\.id),
           "only the one candidate, no other on either Mac")
    expect(mini.sync.loadCursor().renamed == nil, "the renamed line went out")

    // Later changes to either skill still go across.
    _ = book.skills.save(name: "plot-style-2", description: "Clean a lens", body: "Blow off dust, then wipe", by: .user, id: lensID, now: at(100))
    _ = book.sync.syncNow(now: at(101)); _ = mini.sync.syncNow(now: at(102))
    expect(mini.skill("plot-style-2")?.document.body == "Blow off dust, then wipe" && mini.sync.loadCursor().read["mac-b"] == KnowledgeSync.lines(bookChanges).count,
           "a later edit of the renamed skill reaches the Mac mini")

    // The user's rename beats an AI's skill that has the name here: the AI's skill moves, its text and author kept.
    _ = book.sync.syncNow(now: at(103))
    _ = mini.skills.save(name: "data-plot", description: "Plot data", body: "AI notes", by: .ai, now: at(200))
    let aiID = mini.skill("data-plot")!.record.id
    let tripID = book.skill("trip-plan")!.record.id
    _ = book.skills.save(name: "data-plot", description: "Plan trips", body: "Caltrain first", by: .user, id: tripID, now: at(210))
    _ = book.sync.syncNow(now: at(220)); _ = mini.sync.syncNow(now: at(221)); _ = book.sync.syncNow(now: at(222)); _ = mini.sync.syncNow(now: at(223))
    for mac in [mini, book] {
        expect(mac.skill("data-plot")?.record.id == tripID && mac.skill("data-plot-2")?.record.id == aiID
               && mac.skill("data-plot-2")?.document.body == "AI notes" && mac.skill("data-plot-2")?.record.createdBy == .ai
               && mac.skill("data-plot-2")?.record.userLocked == false, "the user's rename keeps the name, the AI's skill moves (\(mac.sync.deviceID))")
    }
    expect(clashes(mini).count == 2, "a second name-conflict-merge candidate")

    // Both users made a different "fit-model" before either Mac saw the other's: never merged into one by a guess, so
    // neither 🔒 text is overwritten; the older one keeps the name on both Macs.
    _ = mini.skills.save(name: "fit-model", description: "Fit a model", body: "Least squares", by: .user, now: at(250))
    _ = book.skills.save(name: "fit-model", description: "Fit a model", body: "Bayesian", by: .user, now: at(251))
    let miniFit = mini.skill("fit-model")!.record.id, bookFit = book.skill("fit-model")!.record.id
    _ = book.sync.syncNow(now: at(260)); _ = mini.sync.syncNow(now: at(261)); _ = book.sync.syncNow(now: at(262)); _ = mini.sync.syncNow(now: at(263))
    for mac in [mini, book] {
        expect(mac.skill("fit-model")?.record.id == miniFit && mac.skill("fit-model")?.document.body == "Least squares"
               && mac.skill("fit-model-2")?.record.id == bookFit && mac.skill("fit-model-2")?.document.body == "Bayesian",
               "two users' skills under one name both stay (\(mac.sync.deviceID))")
    }
    expect(clashes(mini).count == 3 && mini.sync.loadCursor().alias["skill:" + bookFit.uuidString] == nil
           && book.sync.loadCursor().alias["skill:" + miniFit.uuidString] == nil, "a name-conflict-merge candidate, no alias")

    // A line refused for good (a newer app's longer description) goes to the inbox; the lines after it still apply. It is
    // the user's and wants the AI's "data-plot-2": that skill keeps its name, as nothing can take it.
    let longID = UUID().uuidString
    let text = SkillDocument(name: "data-plot-2", description: String(repeating: "d", count: SkillDocument.maxDescriptionLength + 10), body: "b").render()
    let skillFile = book.sync.myFolder(folder).appendingPathComponent("skills/\(longID)/SKILL.md")
    try! fm.createDirectory(at: skillFile.deletingLastPathComponent(), withIntermediateDirectories: true)
    try! Data(text.utf8).write(to: skillFile)
    let crafted = KnowledgeChange(kind: .skill, op: .add, id: longID, at: at(300), by: .user, base: nil, hash: SkillDocument.hash(text),
                                  name: "data-plot-2", enabled: true, device: "mac-b")
    let encoder = KnowledgeSync.encoder(); encoder.outputFormatting = [.sortedKeys]
    var row = try! encoder.encode(crafted); row.append(10)
    expect(KnowledgeSync.append(row, to: bookChanges), "a line this Mac's store refuses")
    book.memory.items.append(MemoryItem(text: "Walks to the lab", createdAt: at(301)))
    _ = book.sync.syncNow(now: at(302)); _ = mini.sync.syncNow(now: at(303))
    expect(mini.sync.loadCursor().read["mac-b"] == KnowledgeSync.lines(bookChanges).count && mini.skill("data-plot-2")?.record.id == aiID
           && mini.skill("data-plot-3") == nil && mini.memory.items.contains { $0.text == "Walks to the lab" },
           "the refused line is passed, the skill it wanted the name of not moved, the next one applied")
    expect(mini.rows().contains { $0.origin == "sync" && $0.content["name"] == "data-plot-2" && $0.state == .pending },
           "the refused version waits in the inbox for the review")

    // A store this Mac cannot read waits: nothing is passed.
    _ = book.skills.save(name: "wait-skill", description: "Waits", body: "b", by: .user, now: at(400))
    _ = book.sync.syncNow(now: at(401))
    let index = mini.support.appendingPathComponent("skills/skills.json"), kept = try! Data(contentsOf: index)
    let before = mini.sync.loadCursor().read["mac-b"]
    try! Data("{broken".utf8).write(to: index)
    _ = mini.sync.syncNow(now: at(402))
    expect(mini.sync.loadCursor().read["mac-b"] == before, "an unreadable store keeps the cursor where it was")
    // Valid JSON the store does not take (another shape) is not readable either.
    try! Data(#"{"skills": 5}"#.utf8).write(to: index)
    _ = mini.sync.syncNow(now: at(403))
    expect(mini.sync.loadCursor().read["mac-b"] == before, "a skills.json of another shape keeps the cursor too")
    try! kept.write(to: index)
    _ = mini.sync.syncNow(now: at(404))
    expect(mini.skill("wait-skill") != nil && mini.sync.loadCursor().read["mac-b"] == KnowledgeSync.lines(bookChanges).count,
           "readable again: the line applies")

    // Deleted and made again under its name in one pass (an AI's skill_delete then skill_save; the user's, and a fact
    // forgotten and saved again): the pass writes the adds first, yet the new one is never merged into the one going away.
    _ = book.sync.syncNow(now: at(405)); _ = mini.sync.syncNow(now: at(406))
    _ = book.skills.save(name: "notes", description: "Take notes", body: "Old way", by: .ai, now: at(410))
    _ = book.skills.save(name: "memo-style", description: "Write memos", body: "Short", by: .user, now: at(411))
    let jazz = MemoryItem(text: "Likes jazz", createdAt: at(412))
    book.memory.items.append(jazz)
    _ = book.sync.syncNow(now: at(413)); _ = mini.sync.syncNow(now: at(414)); _ = book.sync.syncNow(now: at(415))
    let oldNotes = book.skill("notes")!.record.id, oldMemo = book.skill("memo-style")!.record.id
    let clashCount = clashes(mini).count
    _ = book.skills.delete("notes", by: .ai, now: at(420))
    _ = book.skills.save(name: "notes", description: "Take notes", body: "New way", by: .ai, now: at(421))
    _ = book.skills.delete("memo-style", now: at(422))
    _ = book.skills.save(name: "memo-style", description: "Write memos", body: "Bullet points", by: .user, now: at(423))
    let jazzAt = book.memory.items.firstIndex { $0.id == jazz.id }!
    book.memory.history.append(MemoryChange(old: book.memory.items.remove(at: jazzAt), at: at(424)))
    let jazzAgain = MemoryItem(text: "Likes jazz", createdAt: at(425))
    book.memory.items.append(jazzAgain)
    _ = book.sync.syncNow(now: at(430)); _ = mini.sync.syncNow(now: at(431)); _ = book.sync.syncNow(now: at(432)); _ = mini.sync.syncNow(now: at(433))
    let newNotes = book.skill("notes")!.record.id, newMemo = book.skill("memo-style")!.record.id
    expect(newNotes != oldNotes && newMemo != oldMemo, "the MacBook has two new skills under the old names")
    for mac in [mini, book] {
        expect(mac.skill("notes")?.record.id == newNotes && mac.skill("notes")?.document.body == "New way"
               && mac.skill("memo-style")?.record.id == newMemo && mac.skill("memo-style")?.document.body == "Bullet points"
               && mac.skill("memo-style-2") == nil && mac.memory.items.filter { $0.text == "Likes jazz" }.map(\.id) == [jazzAgain.id],
               "deleted and made again: the new ones, under their own ids and names (\(mac.sync.deviceID))")
    }
    expect(clashes(mini).count == clashCount && mini.sync.loadCursor().alias["skill:" + newNotes.uuidString] == nil
           && mini.sync.loadCursor().alias["memory:" + jazzAgain.id.uuidString] == nil, "no alias, no name-conflict candidate")
    _ = book.skills.save(name: "notes", description: "Take notes", body: "Newest way", by: .ai, now: at(440))
    _ = book.sync.syncNow(now: at(441)); _ = mini.sync.syncNow(now: at(442))
    expect(mini.skill("notes")?.document.body == "Newest way", "a later edit of the new skill reaches the Mac mini")

    // Two names swapped in one pass: the first to come waits under a free name until the other left its name.
    _ = book.sync.syncNow(now: at(443))
    _ = book.skills.save(name: "alpha", description: "First", body: "A", by: .user, now: at(450))
    _ = book.skills.save(name: "beta", description: "Second", body: "B", by: .user, now: at(451))
    _ = book.sync.syncNow(now: at(452)); _ = mini.sync.syncNow(now: at(453)); _ = book.sync.syncNow(now: at(454))
    let alphaID = book.skill("alpha")!.record.id, betaID = book.skill("beta")!.record.id
    _ = book.skills.save(name: "swap-tmp", description: "First", body: "A", by: .user, id: alphaID, now: at(460))
    _ = book.skills.save(name: "alpha", description: "Second", body: "B", by: .user, id: betaID, now: at(461))
    _ = book.skills.save(name: "beta", description: "First", body: "A", by: .user, id: alphaID, now: at(462))
    _ = book.sync.syncNow(now: at(463)); _ = mini.sync.syncNow(now: at(464)); _ = book.sync.syncNow(now: at(465)); _ = mini.sync.syncNow(now: at(466))
    for mac in [mini, book] {
        expect(mac.skill("beta")?.record.id == alphaID && mac.skill("beta")?.document.body == "A"
               && mac.skill("alpha")?.record.id == betaID && mac.skill("alpha")?.document.body == "B"
               && mac.skill("alpha-2") == nil && mac.skill("beta-2") == nil && mac.names() == book.names(),
               "the names swapped, no -2 (\(mac.sync.deviceID))")
    }
    expect(clashes(mini).count == clashCount && mini.sync.loadCursor().renamed == nil
           && mini.sync.loadCursor().read["mac-b"] == KnowledgeSync.lines(bookChanges).count, "no candidate, nothing left renamed, cursor past it")
    print("PASS: knowledge sync A③: rename onto a taken name applies under a free name, both skills kept, cursor moves on, later lines applied, name-conflict-merge candidate, both Macs alike, refused lines to the inbox, deleted and made again under its name, names swapped")
}

/// Sync files iCloud Drive has not brought down yet (".<name>.icloud" stand-ins) are "not known yet", never "no file".
func testKnowledgeSyncPlaceholders() {
    let fm = FileManager.default
    let root = URL(fileURLWithPath: AccountStore.home).appendingPathComponent("knowledge-icloud-" + UUID().uuidString)
    defer { try? fm.removeItem(at: root) }
    let folder = root.appendingPathComponent("sync")
    try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
    final class Mac {
        let sync: KnowledgeSync
        var memory = MemoryData()
        init(_ id: String, _ name: String, root: URL, folder: URL) {
            var on = DeviceSyncSettings(); on.folder = folder.path; on.deviceName = name; on.syncsKnowledge = true
            let support = root.appendingPathComponent(id)
            var box: Mac?
            sync = KnowledgeSync(sync: DeviceSync(deviceID: id, persist: false, settings: on),
                                 skills: SkillStore(folder: { support.appendingPathComponent("skills") }),
                                 memory: { box?.memory }, updateMemory: { edit in guard let mac = box else { return false }; edit(&mac.memory); return true },
                                 candidates: KnowledgeCandidates(root: support), local: support)
            box = self
        }
        func has(_ text: String) -> Bool { memory.items.contains { $0.text == text } }
    }
    let mini = Mac("mac-a", "Mac mini", root: root, folder: folder), book = Mac("mac-b", "MacBook", root: root, folder: folder)
    let t0 = Date(timeIntervalSince1970: 1_800_000_000), week = KnowledgeSync.quiet
    func at(_ s: TimeInterval) -> Date { t0.addingTimeInterval(s) }
    // What iCloud shows before a file is downloaded: only ".<name>.icloud" beside where it goes.
    func stub(_ file: URL) -> URL { file.deletingLastPathComponent().appendingPathComponent("." + file.lastPathComponent + ".icloud") }
    func hide(_ files: [URL]) { for file in files { try! fm.moveItem(at: file, to: stub(file)) } }
    func bring(_ files: [URL]) { for file in files { try! fm.moveItem(at: stub(file), to: file) } }

    mini.memory.items = [MemoryItem(text: "Uses Caltrain", createdAt: at(1))]
    _ = mini.sync.syncNow(now: at(10)); _ = book.sync.syncNow(now: at(11)); _ = mini.sync.syncNow(now: at(12))
    let read = book.sync.loadCursor().read["mac-a"] ?? 0
    expect(book.has("Uses Caltrain") && read > 0 && KnowledgeSync.host(folder)?.device == "mac-a", "both Macs synced once, the Mac mini holds the reviews")

    // A week later the Mac mini passes again, but only stand-ins of its device.json and changes.jsonl reached the MacBook.
    mini.memory.items.append(MemoryItem(text: "Takes the 22 bus", createdAt: at(week)))
    expect(mini.sync.syncNow(now: at(week + 100)) == 1, "the Mac mini writes its new fact and passes")
    let miniFolder = mini.sync.myFolder(folder), miniChanges = miniFolder.appendingPathComponent("changes.jsonl")
    let miniFiles = [miniFolder.appendingPathComponent("device.json"), miniChanges]
    hide(miniFiles)
    expect(KnowledgeSync.presence(miniChanges) == .pending && KnowledgeSync.fetch(miniChanges).data == nil
           && KnowledgeSync.presence(miniFolder.appendingPathComponent("state.json")) == .here
           && KnowledgeSync.presence(miniFolder.appendingPathComponent("nothing.json")) == .missing, "a stand-in is pending, not missing")
    expect(book.sync.syncNow(now: at(week + 200)) != nil, "the MacBook still passes")
    expect(KnowledgeSync.host(folder)?.device == "mac-a" && !book.sync.isReviewHost,
           "a device.json not downloaded is not a review Mac gone quiet: no takeover")
    expect(book.sync.loadCursor().read["mac-a"] == read && !book.has("Takes the 22 bus"), "its lines wait and the cursor stays where it was")

    // host.json not downloaded either: nobody claims the reviews over it.
    let hostFile = KnowledgeSync.hostFile(folder)
    hide([hostFile])
    expect(book.sync.syncNow(now: at(week + 300)) != nil && !fm.fileExists(atPath: hostFile.path) && !book.sync.isReviewHost,
           "a host.json stand-in is not \"no review Mac yet\"")

    // This Mac's own changes.jsonl evicted: nothing is applied or written over it until it is back.
    let bookChanges = book.sync.myFolder(folder).appendingPathComponent("changes.jsonl")
    let bookLines = KnowledgeSync.lines(bookChanges).count
    hide([bookChanges])
    book.memory.items.append(MemoryItem(text: "Prefers drip coffee", createdAt: at(week + 350)))
    expect(book.sync.syncNow(now: at(week + 400)) == nil && !fm.fileExists(atPath: bookChanges.path), "no pass over its own stand-in")
    bring([bookChanges])

    // The real files arrive: everything goes on as usual.
    bring(miniFiles + [hostFile])
    // Two lines: its own new fact, and the Mac mini's one it just applied (each Mac writes what it has).
    expect(book.sync.syncNow(now: at(week + 500)) == 2 && KnowledgeSync.lines(bookChanges).count == bookLines + 2
           && KnowledgeSync.lines(bookChanges).compactMap { $0 }.contains { $0.text == "Prefers drip coffee" && $0.initial == nil },
           "the MacBook's own fact goes out on its kept history")
    expect(book.has("Takes the 22 bus") && book.sync.loadCursor().read["mac-a"] == KnowledgeSync.lines(miniChanges).count,
           "the Mac mini's line is applied and the cursor moves on")
    _ = mini.sync.syncNow(now: at(week + 600))
    expect(mini.has("Prefers drip coffee") && mini.sync.isReviewHost && !book.sync.isReviewHost
           && KnowledgeSync.host(folder)?.device == "mac-a", "the review Mac stays the Mac mini")

    // Only its device.json not downloaded: its lines wait all the same.
    mini.memory.items.append(MemoryItem(text: "Walks to the lab", createdAt: at(week + 650)))
    _ = mini.sync.syncNow(now: at(week + 700))
    let miniInfo = miniFolder.appendingPathComponent("device.json")
    let readBefore = book.sync.loadCursor().read["mac-a"]
    hide([miniInfo])
    _ = book.sync.syncNow(now: at(week + 800))
    expect(!book.has("Walks to the lab") && book.sync.loadCursor().read["mac-a"] == readBefore, "a device.json stand-in alone holds that Mac's lines")
    bring([miniInfo])
    _ = book.sync.syncNow(now: at(week + 900))
    expect(book.has("Walks to the lab"), "applied once device.json is here")

    // A review deletes a fact on the Mac mini while the user changed it on the iMac. With the iMac's lines not here yet,
    // the MacBook does not apply the delete: those lines are what overrule it.
    let imac = Mac("mac-c", "iMac", root: root, folder: folder)
    _ = imac.sync.syncNow(now: at(week + 1_000))
    guard let fact = mini.memory.items.first(where: { $0.text == "Uses Caltrain" }), imac.has("Uses Caltrain") else {
        return expect(false, "the iMac has the fact")
    }
    mini.memory.history.append(MemoryChange(old: fact, new: nil, at: at(week + 1_100), meeting: UUID()))
    mini.memory.items.removeAll { $0.id == fact.id }
    _ = mini.sync.syncNow(now: at(week + 1_200))
    let i = imac.memory.items.firstIndex { $0.id == fact.id }!
    imac.memory.history.append(MemoryChange(old: imac.memory.items[i], new: "Uses Caltrain daily", at: at(week + 1_250)))
    imac.memory.items[i].text = "Uses Caltrain daily"
    _ = imac.sync.syncNow(now: at(week + 1_300))
    expect(imac.has("Uses Caltrain daily"), "the iMac keeps the user's change over the review's delete")
    let imacChanges = imac.sync.myFolder(folder).appendingPathComponent("changes.jsonl")
    hide([imacChanges])
    _ = book.sync.syncNow(now: at(week + 1_400))
    expect(book.has("Uses Caltrain"), "a review's delete waits while another Mac's lines are not known")
    bring([imacChanges])
    _ = book.sync.syncNow(now: at(week + 1_500))
    expect(book.has("Uses Caltrain daily") && !KnowledgeSync.lines(bookChanges).contains { $0?.id == fact.id.uuidString && $0?.op == .delete },
           "then the user's change stays and the delete never went out from the MacBook")

    // This Mac's own file not downloaded while host.json names another review Mac: it stops holding the reviews anyway.
    let hostData = try! Data(contentsOf: hostFile)
    try! KnowledgeSync.encoder().encode(KnowledgeHost(device: "mac-b", name: "MacBook", since: at(5))).write(to: hostFile)
    hide([miniChanges])
    expect(mini.sync.syncNow(now: at(week + 1_600)) == nil && !mini.sync.isReviewHost, "the new review Mac counts without a pass")
    bring([miniChanges])
    try! hostData.write(to: hostFile)
    print("PASS: knowledge sync: .icloud stand-ins wait (no takeover, no claim, cursor kept, own files not overwritten), then apply")
}

/// The review Mac goes only on proof that it went quiet (its device.json read, a week old), or when it turns sync off.
func testKnowledgeSyncReviewHost() {
    let fm = FileManager.default
    let root = URL(fileURLWithPath: AccountStore.home).appendingPathComponent("knowledge-host-" + UUID().uuidString)
    defer { try? fm.removeItem(at: root) }
    let folder = root.appendingPathComponent("sync")
    try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
    final class Mac {
        let device: DeviceSync
        let sync: KnowledgeSync
        var memory = MemoryData()
        init(_ id: String, _ name: String, root: URL, folder: URL) {
            var on = DeviceSyncSettings(); on.folder = folder.path; on.deviceName = name; on.syncsKnowledge = true
            let support = root.appendingPathComponent(id)
            var box: Mac?
            device = DeviceSync(deviceID: id, persist: false, settings: on)
            sync = KnowledgeSync(sync: device,
                                 skills: SkillStore(folder: { support.appendingPathComponent("skills") }),
                                 memory: { box?.memory }, updateMemory: { edit in guard let mac = box else { return false }; edit(&mac.memory); return true },
                                 candidates: KnowledgeCandidates(root: support), local: support)
            box = self
        }
    }
    let mini = Mac("mac-a", "Mac mini", root: root, folder: folder), book = Mac("mac-b", "MacBook", root: root, folder: folder)
    let t0 = Date(timeIntervalSince1970: 1_800_000_000), day: TimeInterval = 86_400, week = KnowledgeSync.quiet
    func at(_ s: TimeInterval) -> Date { t0.addingTimeInterval(s) }
    let hostFile = KnowledgeSync.hostFile(folder)
    func host() -> String? { KnowledgeSync.host(folder)?.device }

    mini.memory.items = [MemoryItem(text: "Uses Caltrain", createdAt: at(1))]
    mini.sync.leaveIfMoved(); book.sync.leaveIfMoved()   // as the app does at start: sync is on in this folder
    _ = mini.sync.syncNow(now: at(10)); _ = book.sync.syncNow(now: at(11)); _ = mini.sync.syncNow(now: at(12))
    expect(host() == "mac-a" && mini.sync.isReviewHost && !book.sync.isReviewHost, "the Mac mini claimed the reviews")

    // host.json's `since` alone (8 days ago) is no proof: without the review Mac's device.json nobody takes over.
    let claim = KnowledgeHost(device: "mac-a", name: "Mac mini", since: at(0))
    let me = ["mac-b": KnowledgeDevice(name: "MacBook", since: at(0), at: at(8 * day))]
    expect(KnowledgeSync.reviewHost([claim], devices: me, me: "mac-b", now: at(8 * day)) == ("mac-a", false),
           "no device.json, a claim 8 days old: no takeover")
    var both = me; both["mac-a"] = KnowledgeDevice(name: "Mac mini", since: at(0), at: at(0))
    expect(KnowledgeSync.reviewHost([claim], devices: both, me: "mac-b", now: at(8 * day)) == ("mac-b", true),
           "its device.json read with a last pass 8 days ago: takeover")
    var off = me; off["mac-a"] = KnowledgeDevice(name: "Mac mini", since: at(-day), at: at(day), left: at(day))
    off["mac-c"] = KnowledgeDevice(name: "iMac", since: at(-2 * day), at: at(day), left: at(day))
    expect(KnowledgeSync.reviewHost([claim], devices: off, me: "mac-b", now: at(2 * day)) == ("mac-b", true),
           "its device.json says it turned sync off: takeover at once, never by a Mac that left too")

    let miniInfo = mini.sync.myFolder(folder).appendingPathComponent("device.json"), infoData = try! Data(contentsOf: miniInfo)
    try! fm.removeItem(at: miniInfo)
    expect(book.sync.syncNow(now: at(8 * day)) != nil && host() == "mac-a" && !book.sync.isReviewHost,
           "device.json not there and host.json 8 days old: the Mac mini keeps the reviews")
    expect(book.sync.syncNow(now: at(8 * day + 2 * week)) != nil && host() == "mac-a", "nor two weeks on: no file is no proof")
    try! Data("{not json".utf8).write(to: miniInfo)
    expect(book.sync.syncNow(now: at(8 * day + 2 * week + 100)) != nil && host() == "mac-a", "a broken device.json is no proof either")
    try! infoData.write(to: miniInfo)
    let back = 8 * day + 2 * week + 200
    expect(book.sync.syncNow(now: at(back)) != nil && host() == "mac-b" && book.sync.isReviewHost,
           "its device.json read, last pass over a week ago: the MacBook takes over")
    _ = mini.sync.syncNow(now: at(back + 100))
    expect(!mini.sync.isReviewHost, "the Mac mini back leaves the reviews to the MacBook")

    // The review Mac turns sync off in Settings: host.json goes (its own files stay), and the other Mac claims at once.
    let bookFolder = book.sync.myFolder(folder), bookInfo = bookFolder.appendingPathComponent("device.json")
    func left(_ file: URL) -> Date? { (try? Data(contentsOf: file)).flatMap(KnowledgeSync.device)?.left }
    book.device.settings.syncsKnowledge = false
    book.sync.leaveIfMoved(now: at(back + 200)); book.sync.io.sync {}
    expect(!fm.fileExists(atPath: hostFile.path) && fm.fileExists(atPath: bookFolder.appendingPathComponent("changes.jsonl").path)
           && left(bookInfo) == at(back + 200), "turning sync off lets host.json go, marks device.json and leaves the MacBook's files")
    _ = mini.sync.syncNow(now: at(back + 300))
    expect(host() == "mac-a" && mini.sync.isReviewHost, "the Mac mini takes the reviews over on its next pass")
    book.device.settings.syncsKnowledge = true
    book.sync.leaveIfMoved(); _ = book.sync.syncNow(now: at(back + 400))
    expect(left(bookInfo) == nil && !book.sync.isReviewHost, "turned on again: its next pass clears `left`, the Mac mini keeps the reviews")
    book.device.settings.syncsKnowledge = false
    book.sync.leaveIfMoved(now: at(back + 500)); book.sync.io.sync {}
    expect(host() == "mac-a", "a Mac that is not the review Mac leaves host.json as it is")
    book.device.settings.syncsKnowledge = true
    book.sync.leaveIfMoved(); _ = book.sync.syncNow(now: at(back + 600))

    // host.json not downloaded on the review Mac as it turns sync off: left in place, but device.json's `left` hands it over.
    let hostData = try! Data(contentsOf: hostFile), stub = hostFile.deletingLastPathComponent().appendingPathComponent(".host.json.icloud")
    try! fm.removeItem(at: hostFile); try! Data().write(to: stub)
    mini.sync.releaseHost(folder, now: at(back + 700))
    try! fm.removeItem(at: stub); try! hostData.write(to: hostFile)
    expect(host() == "mac-a" && left(miniInfo) == at(back + 700), "a host.json stand-in stays; device.json says the Mac mini left")
    expect(book.sync.syncNow(now: at(back + 800)) != nil && host() == "mac-b" && book.sync.isReviewHost,
           "the MacBook takes over on the Mac mini's `left`")

    // The review Mac's folder deleted by hand: no takeover however long (no file is no proof); the Mac writes it again.
    try! fm.removeItem(at: bookFolder)
    expect(mini.sync.syncNow(now: at(back + 2 * week)) != nil && host() == "mac-b" && !mini.sync.isReviewHost,
           "no folder, two weeks on: the MacBook keeps the reviews")
    expect(book.sync.syncNow(now: at(back + 2 * week + 100)) != nil && fm.fileExists(atPath: bookInfo.path) && book.sync.isReviewHost,
           "the MacBook's next pass writes its device.json again")
    print("PASS: knowledge sync review Mac: no takeover on host.json's age alone or a device.json not read (none, broken, folder gone), takeover on a week-old one or one marked left, released when sync is turned off in Settings")
}

// Memory review S1: each Mac's skill uses travel as a summary (UsageShare.swift), so the review Mac never takes a skill
// read only on another Mac for unused, and with sync off it goes by its own uses alone. usage.json itself stays here.
func testKnowledgeSyncUsage() {
    let fm = FileManager.default
    let root = URL(fileURLWithPath: AccountStore.home).appendingPathComponent("knowledge-usage-" + UUID().uuidString)
    defer { try? fm.removeItem(at: root) }
    let folder = root.appendingPathComponent("sync")
    try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
    final class Mac {
        let device: DeviceSync
        let sync: KnowledgeSync
        let skills: SkillStore
        var memory = MemoryData()
        init(_ id: String, _ name: String, root: URL, folder: URL) {
            var on = DeviceSyncSettings(); on.folder = folder.path; on.deviceName = name; on.syncsKnowledge = true
            let support = root.appendingPathComponent(id)
            var box: Mac?
            device = DeviceSync(deviceID: id, persist: false, settings: on)
            skills = SkillStore(folder: { support.appendingPathComponent("skills") })
            sync = KnowledgeSync(sync: device, skills: skills, memory: { box?.memory },
                                 updateMemory: { edit in guard let mac = box else { return false }; edit(&mac.memory); return true },
                                 candidates: KnowledgeCandidates(root: support), local: support)
            box = self
        }
    }
    let mini = Mac("mac-a", "Mac mini", root: root, folder: folder), book = Mac("mac-b", "MacBook", root: root, folder: folder)
    let t0 = Date(timeIntervalSince1970: 1_800_000_000), day: TimeInterval = 86_400, hour: TimeInterval = 3_600
    func at(_ s: TimeInterval) -> Date { t0.addingTimeInterval(s) }
    _ = mini.skills.save(name: "daily-tool", description: "Used daily on the MacBook", body: "1. Do it", by: .user, now: at(0))
    _ = mini.skills.save(name: "trial-tool", description: "A review's new skill", body: "1. Try it", by: .ai, now: at(0))
    let fact = MemoryItem(text: "Uses Caltrain", createdAt: at(0))
    mini.memory.items = [fact]
    mini.sync.leaveIfMoved(); book.sync.leaveIfMoved()
    _ = mini.sync.syncNow(now: at(10)); _ = book.sync.syncNow(now: at(20)); _ = mini.sync.syncNow(now: at(30))
    let daily = mini.skills.list().first { $0.name == "daily-tool" }!, trial = mini.skills.list().first { $0.name == "trial-tool" }!
    expect(mini.sync.isReviewHost && book.skills.list().map(\.id).contains(daily.id) && trial.record.isTrial,
           "the Mac mini holds the reviews and the MacBook has the same skills")

    // The MacBook reads the skill every day; the Mac mini never does.
    let chatA = UUID(), chatB = UUID()
    for d in 1...49 { book.skills.recordRead(daily.id, chat: chatA, now: at(Double(d) * day)) }
    book.skills.recordRead(trial.id, chat: chatA, now: at(49 * day))
    MemoryStore.shared.recordUse([fact.id], chat: chatA, now: at(49 * day))
    _ = book.sync.syncNow(now: at(50 * day))
    let summaryFile = book.sync.myFolder(folder).appendingPathComponent(UsageShare.fileName)
    let text = (try? String(contentsOf: summaryFile, encoding: .utf8)) ?? ""
    let written = (try? Data(contentsOf: summaryFile)).flatMap { try? DeviceSync.decoder().decode(UsageSummary.self, from: $0) }
    expect(written?.skills[daily.id.uuidString]?.count == 49 && written?.skills[daily.id.uuidString]?.chats == [UsageShare.chat(chatA)],
           "the MacBook's summary has the skill's uses, its chats as short hashes")
    expect(!text.contains(chatA.uuidString) && !text.contains("daily-tool") && !text.contains(fact.id.uuidString)
           && !fm.fileExists(atPath: book.sync.myFolder(folder).appendingPathComponent("usage.json").path),
           "no chat id, skill name or fact id goes, and usage.json itself stays on its Mac")

    _ = mini.sync.syncNow(now: at(70 * day))
    let shared = mini.sync.sharedUsage() ?? []
    func dueHere(_ shared: [UsageSummary]) -> [UUID: Int] {
        SkillReview.due(mini.skills.list(), usage: UsageShare.entries(mini.skills.list(), local: mini.skills.usage(), project: nil, shared: shared),
                        history: mini.skills.history(), now: at(70 * day))
    }
    expect(shared.count == 1 && dueHere(shared)[daily.id] == nil && dueHere([])[daily.id] == 70,
           "a skill read only on another Mac is not up for the unused review on the review Mac (alone, 70 days unused)")
    expect(UsageShare.entries(mini.skills.list(), local: mini.skills.usage(), project: nil, shared: shared)[daily.id.uuidString]?.count == 49,
           "the meeting's tag counts the other Mac's reads")
    let sameName = UsageSummary(at: at(0), skills: [UUID().uuidString: .init(name: UsageShare.short("daily-tool"), lastUsed: at(69 * day), count: 1, chats: [])])
    expect(dueHere([sameName])[daily.id] == 70, "a global skill is the same by id only: one deleted there and made again under its name is new")

    // Trials: two different chats over both Macs; one chat seen on both counts once.
    mini.skills.recordRead(trial.id, chat: chatA, now: at(69 * day))
    func chats() -> Int { UsageShare.combined(mini.skills.list(), local: mini.skills.usage(), project: nil, shared: mini.sync.sharedUsage() ?? [])[trial.id]?.chats.count ?? 0 }
    expect(chats() == 1, "the same chat on two Macs is one chat")
    mini.skills.recordRead(trial.id, chat: chatB, now: at(69 * day + 1))
    expect(chats() == 2, "a chat on each Mac makes two")

    // Sync off: the review Mac by its own uses alone.
    mini.device.settings.syncsKnowledge = false
    expect(mini.sync.sharedUsage()?.isEmpty == true && dueHere(mini.sync.sharedUsage() ?? [])[daily.id] == 70, "sync off: only this Mac's uses decide")
    mini.device.settings.syncsKnowledge = true

    // Made on both Macs before they synced: the other Mac's id is the alias of this Mac's skill.
    let otherID = UUID().uuidString
    var cursor = mini.sync.loadCursor(); cursor.alias["skill:" + otherID] = "skill:" + daily.id.uuidString
    expect(mini.sync.saveCursor(cursor), "the cursor is saved")
    mini.sync.keepUsage(["mac-x": UsageSummary(at: at(0), skills: [otherID: .init(name: "", lastUsed: at(69 * day), count: 1, chats: [])])],
                        pending: [], folder: folder, now: at(70 * day))
    expect(dueHere(mini.sync.sharedUsage() ?? [])[daily.id] == nil, "another Mac's id for a skill made on both counts through the sync's alias")
    mini.sync.keepUsage([:], pending: [], folder: root.appendingPathComponent("other-sync"), now: at(70 * day))
    mini.sync.keepUsage([:], pending: ["mac-x"], folder: folder, now: at(70 * day))
    expect(mini.sync.sharedUsage() == nil, "another folder's summaries are not kept for this one")

    // A summary there but not downloaded yet: no skill is up for the unused review until it is read.
    let macC = KnowledgeSync.folder(folder).appendingPathComponent("mac-c")
    try! fm.createDirectory(at: macC, withIntermediateDirectories: true)
    let stub = macC.appendingPathComponent("." + UsageShare.fileName + ".icloud")
    try! Data().write(to: stub)
    try! fm.setAttributes([.modificationDate: at(69 * day)], ofItemAtPath: stub.path)
    _ = mini.sync.syncNow(now: at(70 * day + 10))
    expect(mini.sync.sharedUsage() == nil && KnowledgeReview.unusedSkills(projects: [], shared: nil).isEmpty,
           "a summary not downloaded yet holds the unused review back")
    try! fm.setAttributes([.modificationDate: at(67 * day)], ofItemAtPath: stub.path)
    _ = mini.sync.syncNow(now: at(70 * day + 20))
    expect(mini.sync.sharedUsage()?.count == 1 && fm.fileExists(atPath: stub.path),
           "a placeholder older than three days no longer holds the review back")
    try! fm.removeItem(at: macC)

    let future = UsageSummary(at: at(90 * day), skills: [daily.id.uuidString: .init(name: "", lastUsed: at(90 * day), count: 1, chats: [])])
    try! KnowledgeSync.encoder().encode(future).write(to: summaryFile)
    _ = mini.sync.syncNow(now: at(70 * day + 30))
    let firstClamped = mini.sync.sharedUsage()?.first?.skills[daily.id.uuidString]?.lastUsed
    _ = mini.sync.syncNow(now: at(75 * day))
    let laterClamped = mini.sync.sharedUsage()?.first?.skills[daily.id.uuidString]?.lastUsed
    let miniRestarted = Mac("mac-a", "Mac mini", root: root, folder: folder)
    _ = miniRestarted.sync.syncNow(now: at(76 * day))
    let afterRestartClamped = miniRestarted.sync.sharedUsage()?.first?.skills[daily.id.uuidString]?.lastUsed
    expect(firstClamped == at(70 * day + 30) && laterClamped == at(70 * day + 30) && afterRestartClamped == at(70 * day + 30),
           "a future date sent by another Mac is clamped once at first sight and never advances on later passes or restarts")
    try! Data(text.utf8).write(to: summaryFile)

    // Written at most hourly when the uses changed, else once a day.
    let first = try? Data(contentsOf: summaryFile)
    _ = book.sync.syncNow(now: at(50 * day + 600))
    expect((try? Data(contentsOf: summaryFile)) == first, "an unchanged summary is not written again")
    book.skills.recordRead(daily.id, chat: chatB, now: at(50 * day + 1200))
    _ = book.sync.syncNow(now: at(50 * day + 1800))
    expect((try? Data(contentsOf: summaryFile)) == first, "a change within the hour waits")
    _ = book.sync.syncNow(now: at(50 * day + hour + 1))
    let changed = (try? Data(contentsOf: summaryFile)).flatMap { try? DeviceSync.decoder().decode(UsageSummary.self, from: $0) }
    expect(changed?.skills[daily.id.uuidString]?.count == 50 && changed?.at == at(50 * day + hour + 1), "an hour after the last write it goes")
    _ = book.sync.syncNow(now: at(51 * day + hour + 2))
    let refreshed = (try? Data(contentsOf: summaryFile)).flatMap { try? DeviceSync.decoder().decode(UsageSummary.self, from: $0) }
    expect(refreshed?.at == at(51 * day + hour + 2) && refreshed?.skills == changed?.skills, "unchanged, it is written again once a day")

    // A legacy summary's project entry must not count for a different Mac's same-name skill.
    let project = root.appendingPathComponent("project").path
    defer { try? fm.removeItem(at: ProjectSkillStore.folder(project).deletingLastPathComponent()) }
    if case .saved(let skill) = ProjectSkillStore.shared.save(name: "project-step", description: "Project", body: "1. Step", by: .user, project: project) {
        ProjectMemoryStore.shared.recordUse([skill.id], project: project, chat: chatA, now: at(52 * day))
        let summary = book.sync.usageSummary(now: at(52 * day))
        let data = try! KnowledgeSync.encoder().encode(summary)
        var legacy = try! JSONSerialization.jsonObject(with: data) as! [String: Any]
        expect((legacy["projects"] as? [String: Any])?.isEmpty == true && summary.skills[skill.id.uuidString] == nil,
               "older Macs can decode the format, with no project usage sent")
        let oldHash = UsageShare.short(project, 16)
        legacy["projects"] = [oldHash: [UUID().uuidString: ["name": UsageShare.short("project-step"), "lastUsed": "2027-03-01T00:00:00Z",
                                                            "count": 10, "chats": [UsageShare.chat(chatB)]]]]
        let previous = try! KnowledgeSync.decoder().decode(UsageSummary.self, from: JSONSerialization.data(withJSONObject: legacy))
        let combined = UsageShare.combined(ProjectSkillStore.shared.list(project), local: ProjectMemoryStore.shared.usage(project),
                                           project: project, shared: [previous])
        expect(combined[skill.id]?.count == 1 && combined[skill.id]?.chats == [UsageShare.chat(chatA)],
               "older summaries decode and only this Mac's project reads count")
    } else { expect(false, "the project skill was saved") }

    // usage.json there but unreadable is never written over; a damaged one is copied aside first.
    let log = UsageLog(), store = root.appendingPathComponent("store"), file = store.appendingPathComponent("usage.json")
    try! fm.createDirectory(at: store, withIntermediateDirectories: true)
    let original = Data("{\"keep\": 1}".utf8)
    try! original.write(to: file)
    try! fm.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path)
    log.record([UUID()], chat: nil, in: file)
    log.flush()
    try! fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    expect((try? Data(contentsOf: file)) == original, "an unreadable usage.json is kept as it was, not written over")
    let fresh = UUID(), again = UsageLog()
    try! Data("{ not json".utf8).write(to: file)
    try! fm.setAttributes([.modificationDate: at(0)], ofItemAtPath: file.path)
    let collision = store.appendingPathComponent("usage.unreadable-1800000000.json")
    try! original.write(to: collision)
    again.record([fresh], chat: nil, in: file)
    again.flush()
    let backup = store.appendingPathComponent("usage.unreadable-1800000000-1.json")
    let mode = (try? fm.attributesOfItem(atPath: backup.path))?[.posixPermissions] as? Int
    expect((try? Data(contentsOf: collision)) == original && (try? Data(contentsOf: backup)) == Data("{ not json".utf8) && mode == 0o600
           && ((try? String(contentsOf: file, encoding: .utf8)) ?? "").contains(fresh.uuidString),
           "a damaged usage.json is copied to a new file without overwriting an earlier backup")
    print("PASS: knowledge sync usage: another Mac's skill reads keep a skill off the unused review and join trial chats, sync off goes by this Mac alone, the summary is hashed and written hourly at most, an unreadable usage.json is kept")
}

/// Trial skills across Macs (memory review S2): a promotion and its Undo go to the other Mac; an older Mac's line leaves the mark.
func testKnowledgeSyncTrial() {
    let fm = FileManager.default
    let root = URL(fileURLWithPath: AccountStore.home).appendingPathComponent("knowledge-trial-" + UUID().uuidString)
    defer { try? fm.removeItem(at: root) }
    let folder = root.appendingPathComponent("sync")
    try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
    final class Mac {
        let sync: KnowledgeSync, skills: SkillStore
        var memory = MemoryData()
        init(_ id: String, _ name: String, root: URL, folder: URL) {
            var on = DeviceSyncSettings(); on.folder = folder.path; on.deviceName = name; on.syncsKnowledge = true
            let support = root.appendingPathComponent(id)
            skills = SkillStore(folder: { support.appendingPathComponent("skills") })
            var box: Mac?
            sync = KnowledgeSync(sync: DeviceSync(deviceID: id, persist: false, settings: on), skills: skills, memory: { box?.memory },
                                 updateMemory: { edit in guard let mac = box else { return false }; edit(&mac.memory); return true },
                                 candidates: KnowledgeCandidates(root: support), local: support)
            box = self
        }
        func trial(_ name: String) -> Bool? { skills.read(name)?.record.trial }
        func lines() -> [KnowledgeChange] { KnowledgeSync.lines(sync.myFolder(sync.target!.folder).appendingPathComponent("changes.jsonl")).compactMap { $0 } }
    }
    let mini = Mac("mac-a", "Mac mini", root: root, folder: folder), book = Mac("mac-b", "MacBook", root: root, folder: folder)
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    func at(_ s: TimeInterval) -> Date { t0.addingTimeInterval(s) }
    func round(_ a: Mac, _ b: Mac, _ s: TimeInterval) { _ = a.sync.syncNow(now: at(s)); _ = b.sync.syncNow(now: at(s + 1)); _ = a.sync.syncNow(now: at(s + 2)) }

    _ = mini.skills.save(name: "trial-tool", description: "A review's new skill", body: "1. Try it", by: .ai, now: at(1))
    _ = mini.skills.save(name: "old-tool", description: "Another new skill", body: "1. Old", by: .ai, now: at(2))
    _ = mini.skills.save(name: "user-tool", description: "One the user will save", body: "1. Mine", by: .ai, now: at(3))
    round(mini, book, 10)
    let trialID = mini.skills.read("trial-tool")!.record.id
    expect(book.trial("trial-tool") == true && book.trial("old-tool") == true && book.lines().allSatisfy { $0.kind != .skill || $0.trial == true },
           "an AI's new skill is a trial on both Macs, and its lines say so")

    // Promoted on the review Mac: one modify line on the same hash, and the other Mac makes it regular too.
    let review = UUID()
    expect(mini.skills.promoteTrials([trialID], now: at(100), batch: review).count == 1, "the review promotes it here")
    let before = mini.lines().count
    expect(mini.sync.syncNow(now: at(110)) == 1, "the promotion alone is one line")
    let promotion = mini.lines().dropFirst(before).first
    expect(promotion?.op == .modify && promotion?.base == promotion?.hash && promotion?.trial == false && promotion?.trialChangedAt == at(100)
           && promotion?.by == .ai, "a modify on the same hash, trial false at the promotion's time, the text still the AI's")
    _ = book.sync.syncNow(now: at(111))
    expect(book.trial("trial-tool") == false && book.skills.read("trial-tool")?.record.isTrial == false
           && book.skills.read("trial-tool")?.document.body == "1. Try it", "promoted on A → regular on B, the text as it was")

    // Undone on the review Mac before it reads the other Mac's echo: the later change of the mark wins on both.
    if case .updated(let back) = mini.skills.undo(batch: review, now: at(200)), back.count == 1 {} else { expect(false, "the review's Undo takes the promotion back") }
    expect(mini.trial("trial-tool") == true, "a trial again here")
    _ = mini.sync.syncNow(now: at(210))
    expect(mini.trial("trial-tool") == true, "the other Mac's earlier echo (regular) does not beat the later Undo")
    _ = book.sync.syncNow(now: at(211)); _ = mini.sync.syncNow(now: at(212))
    expect(book.trial("trial-tool") == true && mini.trial("trial-tool") == true, "Undo on A → a trial again on B")
    expect(book.skills.promoteTrials([trialID], now: at(220)).isEmpty, "a promotion undone on another Mac is not made again here either")

    // A line from an older app (no trial field) leaves the mark as it is.
    let oldID = mini.skills.read("old-tool")!.record.id
    _ = mini.skills.promoteTrials([oldID], now: at(300))
    _ = mini.skills.save(name: "old-tool", description: "Another new skill", body: "1. Old\n2. Newer", by: .ai, now: at(301))
    let file = mini.sync.myFolder(folder).appendingPathComponent("changes.jsonl")
    let kept = (try? Data(contentsOf: file)) ?? Data()
    _ = mini.sync.syncNow(now: at(310))
    let written = ((try? Data(contentsOf: file)) ?? Data()).dropFirst(kept.count)
    var stripped = kept
    for row in written.split(separator: 10) {
        var json = (try? JSONSerialization.jsonObject(with: Data(row))) as? [String: Any] ?? [:]
        json["trial"] = nil; json["trialAt"] = nil
        stripped.append(try! JSONSerialization.data(withJSONObject: json, options: [.sortedKeys])); stripped.append(10)
    }
    try! stripped.write(to: file)
    _ = book.sync.syncNow(now: at(311))
    expect(book.skills.read("old-tool")?.document.body == "1. Old\n2. Newer" && book.trial("old-tool") == true,
           "an older app's line brings the text but never changes the trial mark")

    // The user saved it on B: a later trial line from A does not make it a trial there.
    let userID = mini.skills.read("user-tool")!.record.id
    let second = UUID()
    _ = mini.skills.promoteTrials([userID], now: at(400), batch: second)
    _ = mini.sync.syncNow(now: at(410)); _ = book.sync.syncNow(now: at(411))
    _ = book.skills.save(name: "user-tool", description: "One the user will save", body: "1. Mine, fixed", by: .user, now: at(500))
    if case .updated(let back) = mini.skills.undo(batch: second, now: at(600)), back.count == 1 {} else { expect(false, "the second review is undone") }
    _ = mini.sync.syncNow(now: at(610)); _ = book.sync.syncNow(now: at(611)); _ = mini.sync.syncNow(now: at(612))
    expect(book.trial("user-tool") == false && book.skills.read("user-tool")?.document.body == "1. Mine, fixed",
           "saved by the user, it stays regular whatever comes")
    expect(mini.trial("user-tool") == false && mini.skills.read("user-tool")?.document.body == "1. Mine, fixed",
           "and the user's save makes it regular on A too")

    // An older store could retain trial=true under the user's lock.
    let lockedID = mini.skills.read("trial-tool")!.record.id
    let index = mini.skills.root.appendingPathComponent("skills.json")
    var raw = try! JSONSerialization.jsonObject(with: Data(contentsOf: index)) as! [String: Any]
    raw["skills"] = (raw["skills"] as! [[String: Any]]).map {
        var record = $0
        if record["id"] as? String == lockedID.uuidString { record["userLocked"] = true; record["trial"] = true }
        return record
    }
    try! JSONSerialization.data(withJSONObject: raw).write(to: index, options: .atomic)
    expect(mini.skills.read("trial-tool")?.record.trial == true && mini.skills.read("trial-tool")?.record.isTrial == false,
           "an older store can still contain the raw trial bit under the lock")
    _ = mini.sync.syncNow(now: at(700))
    _ = book.sync.syncNow(now: at(701))
    expect(mini.lines().last { $0.id == lockedID.uuidString }?.trial == false && book.trial("trial-tool") == false,
           "a legacy locked trial is sent as regular, even after the receiving Mac has seen an Undo")

    // Made before the trial mark on C, taken in as a trial on D by an app before these lines: once both update, regular on both.
    let folder2 = root.appendingPathComponent("sync2")
    try? fm.createDirectory(at: folder2, withIntermediateDirectories: true)
    let c = Mac("mac-c", "Mac C", root: root, folder: folder2), d = Mac("mac-d", "Mac D", root: root, folder: folder2)
    _ = c.skills.save(name: "legacy-tool", description: "Made before trials", body: "1. Old way", by: .ai, now: at(1))
    round(c, d, 10)
    func strip(_ value: Any) -> Any {
        if let dict = value as? [String: Any] {
            return dict.filter { $0.key != "trial" && $0.key != "trialAt" }.mapValues(strip)
        }
        if let list = value as? [Any] { return list.map(strip) }
        return value
    }
    for top in [root.appendingPathComponent("mac-c"), folder2] {
        for case let file as URL in fm.enumerator(at: top, includingPropertiesForKeys: nil)! where ["json", "jsonl"].contains(file.pathExtension) {
            guard let data = try? Data(contentsOf: file) else { continue }
            let rows = file.pathExtension == "jsonl" ? data.split(separator: 10).map { Data($0) } : [data]
            var out = Data()
            for row in rows {
                guard let json = try? JSONSerialization.jsonObject(with: row) else { out.append(row); continue }
                out.append(try! JSONSerialization.data(withJSONObject: strip(json), options: [.sortedKeys]))
                if file.pathExtension == "jsonl" { out.append(10) }
            }
            try! out.write(to: file)
        }
    }
    expect(c.trial("legacy-tool") == false && d.trial("legacy-tool") == true, "regular where it was made, a trial where it was taken in")
    round(c, d, 100)
    expect(c.trial("legacy-tool") == false && d.trial("legacy-tool") == false, "after the update both have it regular")
    print("PASS: knowledge sync trial: a promotion and its Undo reach the other Mac (the later change of the mark wins), an older app's line leaves the mark, a skill the user saved stays regular, one made before the mark becomes regular on both")
}
