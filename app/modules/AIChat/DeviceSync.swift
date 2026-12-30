import Cocoa
import CryptoKit
import IOKit
import AIAccounts
import AIChatRecords
import AILocalization

// Chats from your other Macs, read only, through a folder both Macs see (iCloud Drive by default):
//   <folder>/devices/<deviceID>/device.json         this Mac's name, app version, last write
//   <folder>/devices/<deviceID>/chats/<chatID>.json  one copy per shared chat (SyncSnapshot)
//   <folder>/devices/<deviceID>/remote.json          this Mac's phone page (address with its key), only while the page
//                                                     is on and "Let my other Macs connect" is on
// Each Mac writes only its own folder and only reads the others, so two Macs never write the same file and
// nothing is merged. To go on with a chat from another Mac, "Continue on this Mac" makes a new chat here
// from the copy (Discussion.continueFromDevice): a new session that starts from the copied turns and state.
// Copies leave out this Mac's paths (folders, backups, results, sessions) and pictures.

struct SyncDeviceInfo: Codable {
    var schemaVersion = SyncSnapshot.version
    var id: String
    var name: String
    var app: String
    var writtenAt: Date
}

// Another Mac's phone page as it left it in the sync folder: the other Macs open it like the iPhone does
// (MacConnect.swift). The address carries the key; Tailscale keeps it inside the user's tailnet.
public struct RemoteConnection: Codable, Equatable {
    var address: String   // https://<mac>.ts.net/?k=<key>
    var host: String      // that Mac's MagicDNS name, looked up in Tailscale's list of online Macs
    var app: String
    var writtenAt: Date
    public init(address: String, host: String, app: String, writtenAt: Date = Date()) {
        self.address = address; self.host = host.lowercased(); self.app = app; self.writtenAt = writtenAt
    }
    // Only a tailnet https address of the same host is opened, whatever else a changed file may say.
    var url: URL? {
        guard let url = URL(string: address), url.scheme == "https", let h = url.host?.lowercased(),
              h == host, h.hasSuffix(".ts.net") else { return nil }
        return url
    }
    func sameTarget(_ other: RemoteConnection?) -> Bool { other.map { $0.address == address && $0.host == host && $0.app == app } ?? false }
}

public struct RemoteDevice: Identifiable, Equatable {
    public var id: String
    var name: String
    public var assistantName: String { name }
    public var assistantConnection: URL? { connection?.url }
    var writtenAt: Date?
    var chats: [RemoteChat]
    var connection: RemoteConnection?
}

// Whether another Mac can be opened now: its page is on and Tailscale sees it online.
enum MacReach: Equatable { case ready, offline, pageOff, unknown }

public struct DeviceSyncSettings: Codable, Equatable {
    public var enabled = false
    public var folder: String?          // nil: iCloud Drive/AI Illuminati Sync
    public var deviceName: String?      // nil: this Mac's name
    public var shareAll = false         // false: only chats marked "Show on other Macs"
    public var includeSchool = false    // Enterprise (school/work) chats stay off a personal iCloud unless turned on
    public var shareConnection: Bool?   // "Let my other Macs connect": the phone page's address goes in the folder (nil: off)
    public var sharesConnection: Bool {
        get { shareConnection == true }
        set { shareConnection = newValue ? true : nil }
    }
    public var syncKnowledge: Bool?     // "Sync skills & memory" (KnowledgeSync.swift), apart from chats (nil: off)
    public var syncsKnowledge: Bool {
        get { syncKnowledge == true }
        set { syncKnowledge = newValue ? true : nil }
    }
}

public final class DeviceSync: ObservableObject {
    public static let shared = DeviceSync(deviceID: DeviceSync.hardwareID(), persist: true)

    @Published public var settings: DeviceSyncSettings {
        didSet {
            guard settings != oldValue else { return }
            if persist, let data = try? JSONEncoder().encode(settings) { UserDefaults.app.set(data, forKey: Self.settingsKey) }
            var chats = settings; chats.syncKnowledge = oldValue.syncKnowledge
            guard chats != oldValue else { return }   // only "Sync skills & memory": KnowledgeSync hears it
            // The delayed batch belongs to the previous destination.
            // Reconcile below takes a fresh snapshot of the saved chats when sharing stays on.
            if settings.folder != oldValue.folder || !settings.enabled { pending.removeAll() }
            if settings.folder != oldValue.folder { devices = []; lastChecked = nil; problem = nil }
            if settings.enabled { reconcile(); scan() } else { devices = []; lastChecked = nil }
            writeConnection()
        }
    }
    // The MagicDNS names of the Macs Tailscale sees online (set by the app; nil until it was checked).
    @Published public var onlineHosts: Set<String>?
    @Published public private(set) var devices: [RemoteDevice] = []
    @Published public private(set) var lastChecked: Date?
    @Published public private(set) var problem: String?

    public let deviceID: String
    private let persist: Bool
    // Set by the app: the chats to share (the saved list) and whether a chat is answering right now.
    var conversations: () -> [Conversation] = { [] }
    var unsaved: (UUID) -> Bool = { _ in false }
    var isBusy: (UUID) -> Bool = { _ in false }
    // Whether this Mac still has the chat's own file (one the list could not read, so not deleted).
    var hasLocalFile: (String) -> Bool = { FileManager.default.fileExists(atPath: ChatStore.dir + "/" + $0) }
    // Set by the app: looks at Tailscale again (onlineHosts) when the other Macs are looked at.
    public var checkOnline: () -> Void = {}
    private var connection: RemoteConnection?   // this Mac's phone page, while it is on (the app offers it)

    private var pending: [UUID: Conversation] = [:]
    private var flushScheduled = false
    private var timer: Timer?
    private var activation: NSObjectProtocol?
    private var scanning = false
    private var headers: [String: (Date, RemoteChat)] = [:]   // file path → (modification date, listing)
    private let io = DispatchQueue(label: "device-sync")
    static let settingsKey = "deviceSync"
    static let delay: TimeInterval = 3        // several saves in a row become one write
    static let interval: TimeInterval = 180   // look at the other Macs this often while the app runs

    init(deviceID: String, persist: Bool, settings: DeviceSyncSettings? = nil) {
        self.deviceID = deviceID
        self.persist = persist
        self.settings = settings ?? (persist ? Self.savedSettings : nil) ?? DeviceSyncSettings()
    }

    // MARK: Places

    // Under AccountStore.home: the real iCloud Drive only in the app itself, a throwaway one in tests and previews
    // (a test that set DeviceSync.shared back once took the real remote.json down).
    public static var iCloudDrive: URL {
        URL(fileURLWithPath: AccountStore.home).appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs")
    }
    static var defaultFolder: URL { iCloudDrive.appendingPathComponent("AI Illuminati Sync") }
    private static var savedSettings: DeviceSyncSettings? {
        UserDefaults.app.data(forKey: settingsKey).flatMap { try? JSONDecoder().decode(DeviceSyncSettings.self, from: $0) }
    }
    private static func syncFolder(_ path: String?) -> URL { path.map { URL(fileURLWithPath: $0) } ?? defaultFolder }
    // CLI launches can be prepared off the main thread. Read the persisted value rather than the published UI state.
    public static var configuredFolder: URL { syncFolder(savedSettings?.folder) }
    public var folder: URL { Self.syncFolder(settings.folder) }
    var devicesFolder: URL { folder.appendingPathComponent("devices") }
    var myFolder: URL { devicesFolder.appendingPathComponent(deviceID) }
    var myChats: URL { myFolder.appendingPathComponent("chats") }
    public var deviceName: String {
        let name = settings.deviceName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return name.isEmpty ? (Host.current().localizedName ?? "Mac") : String(name.prefix(60))
    }
    // The folder can be used: iCloud Drive is on (or a folder was chosen that exists).
    public var folderAvailable: Bool {
        settings.folder.map { FileManager.default.fileExists(atPath: $0) } ?? FileManager.default.fileExists(atPath: Self.iCloudDrive.path)
    }

    // This Mac's ID: from the hardware UUID, so a Mac restored or cloned from another gets its own folder
    // (an ID kept in settings would be copied with them). Hashed, so the hardware UUID itself is not shared.
    static func hardwareID() -> String {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPlatformExpertDevice"))
        defer { if service != 0 { IOObjectRelease(service) } }
        let raw = (service != 0 ? IORegistryEntryCreateCFProperty(service, kIOPlatformUUIDKey as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? String : nil) ?? (Host.current().localizedName ?? "mac")
        let digest = SHA256.hash(data: Data(("ai-illuminati-device:" + raw).utf8))
        return digest.prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: Starting (the app only; tests call the methods directly)

    public func start(discussion: Discussion) {
        conversations = { [weak discussion] in discussion?.conversations.filter { $0.hasContent && $0.meetingOf == nil } ?? [] }
        unsaved = { [weak discussion] id in discussion?.store.unsaved.contains(id) == true }
        isBusy = { [weak discussion] id in discussion?.runningRooms.contains(id) ?? false }
        activation = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            self?.scan()
        }
        let ticker = Timer(timeInterval: Self.interval, repeats: true) { [weak self] _ in self?.scan() }
        ticker.tolerance = 30
        RunLoop.main.add(ticker, forMode: .common)
        timer = ticker
        if settings.enabled { reconcile(); scan() }
        writeConnection()
        if self === Self.shared { connectKnowledge(discussion) }
    }

    // Only this bridge needs the chat window's model. The sync engine asks for IDs.
    private func connectKnowledge(_ discussion: Discussion) {
        let knowledge = KnowledgeSync.shared
        KnowledgeReviewLink.isReviewHost = { knowledge.isReviewHost }
        KnowledgeReviewLink.takesSynced = { [weak self] in self?.settings.syncsKnowledge ?? true }
        KnowledgeReviewLink.sharedUsage = { knowledge.sharedUsage() }
        knowledge.start { [weak discussion] in
            guard let discussion else { return [] }
            return Set(KnowledgeReviewLink.eligible(discussion).filter { !$0.inProject && $0.row.origin == nil }.map(\.row.id))
        }
    }

    // MARK: This Mac's phone page for the other Macs

    // The app tells what its phone page offers now: an address while the page is on, nil when it is off.
    // The same address again still writes while connecting is on: a remote.json taken down from outside comes back
    // (writeConnection reads the file and leaves it alone when it matches). Otherwise only a change writes, so a file
    // written by hand is not removed at every check.
    public func offerConnection(_ offered: RemoteConnection?) {
        onMain {
            let same = offered.map { $0.sameTarget(self.connection) } ?? (self.connection == nil)
            if same, offered == nil || !(self.settings.enabled && self.settings.sharesConnection) { return }
            self.connection = offered
            self.writeConnection()
        }
    }

    var connectionFile: URL { myFolder.appendingPathComponent("remote.json") }

    // remote.json is there only while sharing and "Let my other Macs connect" are on and the page is on.
    func writeConnection() {
        let offered = settings.enabled && settings.sharesConnection ? connection : nil
        let file = connectionFile, info = offered == nil ? nil : deviceInfo()
        io.async {
            guard Self.directFolder(file.deletingLastPathComponent(), depth: .device) else { return }
            guard let offered else { _ = Self.removeCopy(file); return }
            info?()   // the name the other Macs list it under
            let old = (try? Data(contentsOf: file)).flatMap { try? Self.decoder().decode(RemoteConnection.self, from: $0) }
            guard !offered.sameTarget(old), let data = try? Self.encoder().encode(offered) else { return }
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: file, options: .atomic)
        }
    }

    func reach(_ device: RemoteDevice) -> MacReach {
        guard let connection = device.connection, connection.url != nil else { return .pageOff }
        guard let online = onlineHosts else { return .unknown }
        return online.contains(connection.host) ? .ready : .offline
    }

    // MARK: What is shared

    // An Enterprise chat: one the user locked (Enterprise.swift). Older chats and older copies are open chats.
    static func isSchool(_ conversation: Conversation) -> Bool { conversation.isEnterprise }

    // A chat was just locked: with Enterprise chats not shared, its copy is taken down now.
    public func chatLocked(_ conversation: Conversation) {
        guard settings.enabled else { return }
        if shares(conversation) { noteSaved(conversation) } else { noteDeleted(conversation.id) }
    }

    func shares(_ conversation: Conversation) -> Bool {
        // A meeting's hidden chat stays on this Mac (Meeting.swift).
        guard conversation.id != Discussion.legacyHistoryRoom, settings.enabled, conversation.hasContent, !conversation.turns.isEmpty, conversation.meetingOf == nil else { return false }
        if !settings.shareAll && conversation.shareToDevices != true { return false }
        if !settings.includeSchool && Self.isSchool(conversation) { return false }
        return true
    }

    // The copy of a chat: finished turns only (the one being answered stays out until it is done), without
    // this Mac's paths, pictures or work in progress.
    static func snapshot(_ conversation: Conversation, school: Bool, busy: Bool, state: String?, stateTurn: UUID?) -> SyncSnapshot {
        var turns = conversation.turns
        if busy, !turns.isEmpty { turns.removeLast() }
        var pictures = 0
        turns = turns.map { SyncSnapshot.portable($0, pictures: &pictures) }
        let state = state?.trimmingCharacters(in: .whitespacesAndNewlines)
        return SyncSnapshot(id: conversation.id, title: conversation.title, createdAt: conversation.createdAt,
                            updatedAt: conversation.updatedAt, school: school, mode: mode(conversation.configuration),
                            summary: conversation.summary, state: state?.isEmpty == false ? state : nil,
                            stateTurn: state?.isEmpty == false && turns.contains { $0.id == stateTurn } ? stateTurn : nil,
                            turns: turns, pictures: pictures, origin: conversation.origin, enterpriseLock: conversation.enterpriseLock)
    }

    // The mode the chat runs in (an unversioned saved mode is an old number: Discussion.configuration).
    static func mode(_ config: ChatConfiguration?) -> Int {
        guard let config else { return 0 }
        return config.modeVersion == 2 ? config.mode : 1
    }

    static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }
    static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    // MARK: Writing this Mac's folder
    // What to write is worked out on the main thread (the chat, its side, whether it is answering); reading
    // the state, encoding and the file work happen on the io queue, in order, so long chats never hold up
    // the window.

    // The selected root may itself be a link. Its app-managed subfolders must not
    // redirect writes or cleanup into an unrelated folder.
    private enum SyncDepth: Int { case device = 2, chats = 3 }
    private static func directFolder(_ folder: URL, depth: SyncDepth) -> Bool {
        var current = folder
        for _ in 0..<depth.rawValue {
            if (try? FileManager.default.destinationOfSymbolicLink(atPath: current.path)) != nil { return false }
            current.deleteLastPathComponent()
        }
        return true
    }

    // A chat was saved (ChatStore.save) or deleted: write or remove its copy a few seconds later.
    public func noteSaved(_ conversation: Conversation) {
        onMain {
            guard self.settings.enabled else { return }
            self.pending[conversation.id] = conversation
            self.scheduleFlush()
        }
    }
    public func noteDeleted(_ id: UUID) {
        onMain {
            guard self.settings.enabled else { return }
            self.pending[id] = nil
            let file = self.myChats.appendingPathComponent(id.uuidString + ".json")
            self.io.async {
                guard Self.directFolder(file.deletingLastPathComponent(), depth: .chats) else { return self.report([.redirected]) }
                self.report([Self.removeCopy(file)])
            }
        }
    }
    // A chat finished answering: its last turn can go out now.
    public func noteFinished(_ conversation: Conversation?) {
        guard let conversation, conversation.hasContent else { return }
        noteSaved(conversation)
    }

    private func onMain(_ work: @escaping () -> Void) {
        if Thread.isMainThread { work() } else { DispatchQueue.main.async(execute: work) }
    }

    private func scheduleFlush() {
        guard !flushScheduled else { return }
        flushScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.delay) { [weak self] in
            self?.flushPending()
        }
    }

    func flushPending() {
        flushScheduled = false
        guard settings.enabled, !pending.isEmpty else { return }
        let copies = pending.values.map { copy($0) }
        pending.removeAll()
        enqueue(copies, reconcile: false)
    }

    private func enqueue(_ copies: [Copy], reconcile: Bool) {
        let folder = myChats, info = deviceInfo(), local = hasLocalFile
        let pendingIDs = Set(copies.filter { unsaved($0.conversation.id) }.map { $0.conversation.id })
        io.async {
            guard Self.directFolder(folder, depth: .chats) else { return self.report([.redirected]) }
            var outcomes = copies.filter { !pendingIDs.contains($0.conversation.id) }.map { Self.write($0, to: folder) }
            if reconcile {
                // A local file that failed to decode may have only one readable copy.
                let listed = Set(copies.map { $0.conversation.id })
                outcomes += Self.cleanCopies(in: folder, keeping: listed, hasLocalFile: local)
            }
            info?()
            self.report(outcomes)
        }
    }

    private static func chatID(_ name: String) -> UUID? {
        guard name.hasSuffix(".json") else { return nil }
        return UUID(uuidString: String(name.dropLast(5)))
    }

    // One chat's copy as worked out on the main thread.
    struct Copy {
        var conversation: Conversation
        var shared: Bool
        var school: Bool
        var busy: Bool
    }
    enum Outcome: Equatable {
        case removed, nothing, saved, failed(String)
        static var redirected: Self {
            .failed(L("동기화 하위 폴더가 다른 위치로 연결됩니다.", "A sync subfolder links to another location."))
        }
    }

    func copy(_ conversation: Conversation) -> Copy {
        Copy(conversation: conversation, shared: shares(conversation),
             school: Self.isSchool(conversation), busy: isBusy(conversation.id))
    }

    // Writes a shared chat's copy (only when it changed), else removes it. Safe off the main thread.
    // With no finished turn yet (the first question still being answered), any copy is left as it is.
    static func write(_ copy: Copy, to folder: URL) -> Outcome {
        let file = folder.appendingPathComponent(copy.conversation.id.uuidString + ".json")
        guard copy.shared else { return removeCopy(file) }
        let id = copy.conversation.id
        let snap = snapshot(copy.conversation, school: copy.school, busy: copy.busy,
                            state: ChatStateFiles.load(id), stateTurn: ChatStateTurn.loadStateTurn(id))
        guard !snap.turns.isEmpty, let data = try? encoder().encode(snap) else { return .nothing }
        if (try? Data(contentsOf: file)) == data { return .saved }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try data.write(to: file, options: .atomic)
            return .saved
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    private func report(_ outcomes: [Outcome]) {
        let failure = outcomes.lazy.compactMap { if case .failed(let why) = $0 { return why } else { return nil } }.first
        let saved = outcomes.contains(.saved)
        guard failure != nil || saved else { return }
        DispatchQueue.main.async {
            self.problem = failure.map { L("동기화 폴더에 쓰지 못했어요: ", "Could not write to the sync folder: ") + $0 }
        }
    }

    // Writes or removes one chat's copy right away (tests). True when the chat's copy is in place.
    @discardableResult
    func publish(_ conversation: Conversation) -> Bool {
        Self.directFolder(myChats, depth: .chats) && Self.write(copy(conversation), to: myChats) == .saved
    }

    // A copy is a single file. Never recursively delete a directory at that path.
    private static func removeCopy(_ file: URL) -> Outcome {
        if unlink(file.path) == 0 || errno == ENOENT { return .removed }
        return .failed(NSError(domain: NSPOSIXErrorDomain, code: Int(errno)).localizedDescription)
    }

    // Writes device.json when run (on the io queue); nil when sharing is off.
    private func deviceInfo() -> (() -> Void)? {
        guard settings.enabled else { return nil }
        let info = SyncDeviceInfo(id: deviceID, name: deviceName,
                                  app: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "", writtenAt: Date())
        let folder = myFolder
        return {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try? Self.encoder().encode(info).write(to: folder.appendingPathComponent("device.json"), options: .atomic)
        }
    }

    // Brings this Mac's folder in line with the settings: copies of shared chats written, every other copy
    // (unshared, deleted while the app was closed, Enterprise after "include" was turned off) removed.
    // A shared chat's copy stays even when it could not be written just now: a passing write error must not
    // look to the other Macs as if the chat was taken away.
    public func reconcile() {
        guard settings.enabled else { return }
        enqueue(conversations().map { copy($0) }, reconcile: true)
    }

    // Both cleanup paths own only canonical chat filenames. During reconciliation
    // leave iCloud placeholders alone until we can tell what is on this Mac.
    private static func cleanCopies(in folder: URL, keeping listed: Set<UUID> = [],
                                    hasLocalFile: ((String) -> Bool)? = nil) -> [Outcome] {
        let names: [String]
        do { names = try FileManager.default.contentsOfDirectory(atPath: folder.path) }
        catch CocoaError.fileReadNoSuchFile { return [] }
        catch { return [.failed(error.localizedDescription)] }
        return names.compactMap { name in
            let real = hasLocalFile == nil && name.hasPrefix(".") && name.hasSuffix(".json.icloud")
                ? String(name.dropFirst().dropLast(".icloud".count)) : name
            guard let id = chatID(real), id.uuidString + ".json" == real,
                  !listed.contains(id), hasLocalFile?(real) != true else { return nil }
            return removeCopy(folder.appendingPathComponent(name))
        }
    }

    // A user can put other files here. Only remove empty directories after the known files.
    public func removeMine() {
        pending.removeAll()
        let folder = myFolder, chats = myChats
        io.async {
            guard Self.directFolder(chats, depth: .chats) else { return self.report([.redirected]) }
            var results = Self.cleanCopies(in: chats)
            for name in ["device.json", "remote.json", ".device.json.icloud", ".remote.json.icloud"] {
                results.append(Self.removeCopy(folder.appendingPathComponent(name)))
            }
            _ = rmdir(chats.path)
            _ = rmdir(folder.path)
            self.report(results)
        }
        writeConnection()   // the page's address stays while connecting is on
    }

    // Waits for the queued file work (tests).
    func waitForWrites() { io.sync {} }

    // MARK: Reading the other Macs

    public func scan() {
        guard settings.enabled, !scanning else { return }
        scanning = true
        let source = devicesFolder
        checkOnline()
        io.async {
            let found = self.scanFolder(source)
            DispatchQueue.main.async {
                self.scanning = false
                guard self.settings.enabled else { return }
                guard source == self.devicesFolder else { self.scan(); return }
                if found != self.devices { self.devices = found }
                self.lastChecked = Date()
            }
        }
    }

    // Lists every other Mac's chats. A file iCloud has not brought down yet is asked for and shown as
    // downloading; a half-written or broken one is skipped this time and read again next time.
    func scanNow() -> [RemoteDevice] { scanFolder(devicesFolder) }

    private func scanFolder(_ devicesFolder: URL) -> [RemoteDevice] {
        let fm = FileManager.default
        var result: [RemoteDevice] = []
        let folders = (try? fm.contentsOfDirectory(at: devicesFolder, includingPropertiesForKeys: nil)) ?? []
        for deviceFolder in folders where deviceFolder.lastPathComponent != deviceID && !deviceFolder.lastPathComponent.hasPrefix(".") {
            let id = deviceFolder.lastPathComponent
            let infoFile = deviceFolder.appendingPathComponent("device.json")
            Self.download(infoFile)
            let info = (try? Data(contentsOf: infoFile)).flatMap { try? Self.decoder().decode(SyncDeviceInfo.self, from: $0) }
            let name = info?.name ?? L("다른 Mac", "Other Mac")
            let remoteFile = deviceFolder.appendingPathComponent("remote.json")
            Self.download(remoteFile)
            let connection = (try? Data(contentsOf: remoteFile)).flatMap { try? Self.decoder().decode(RemoteConnection.self, from: $0) }
            let chatsFolder = deviceFolder.appendingPathComponent("chats")
            var chats: [RemoteChat] = []
            for entry in (try? fm.contentsOfDirectory(atPath: chatsFolder.path)) ?? [] {
                // Not downloaded yet: iCloud keeps a ".<name>.icloud" stand-in.
                if entry.hasPrefix("."), entry.hasSuffix(".json.icloud") {
                    let real = String(entry.dropFirst().dropLast(".icloud".count))
                    guard let chat = Self.chatID(real) else { continue }
                    let file = chatsFolder.appendingPathComponent(real)
                    Self.download(file)
                    chats.append(RemoteChat(device: id, deviceName: name, chat: chat, title: L("받는 중…", "Downloading…"), updatedAt: nil,
                                            school: false, status: .downloading, file: file))
                    continue
                }
                guard let chat = Self.chatID(entry) else { continue }
                let file = chatsFolder.appendingPathComponent(entry)
                if let listed = header(file, device: id, deviceName: name, chat: chat) { chats.append(listed) }
            }
            if chats.isEmpty && info == nil && connection == nil { continue }
            chats.sort { ($0.updatedAt ?? .distantPast) > ($1.updatedAt ?? .distantPast) }
            result.append(RemoteDevice(id: id, name: name, writtenAt: info?.writtenAt, chats: chats, connection: connection))
        }
        return result.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private struct Header: Decodable {
        var schemaVersion: Int
        var title: String?
        var updatedAt: Date?
        var school: Bool?
    }

    private func header(_ file: URL, device: String, deviceName: String, chat: UUID) -> RemoteChat? {
        let modified = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
        if let (date, listed) = headers[file.path], date == modified {
            var copy = listed; copy.deviceName = deviceName; return copy
        }
        guard let data = try? Data(contentsOf: file) else { return nil }
        var listed = RemoteChat(device: device, deviceName: deviceName, chat: chat, title: L("읽을 수 없는 대화", "Unreadable chat"),
                                updatedAt: modified, school: false, status: .unreadable, file: file)
        if let head = try? Self.decoder().decode(Header.self, from: data) {
            if head.schemaVersion > SyncSnapshot.version {
                listed.title = head.title ?? listed.title
                listed.status = .newerVersion
            } else if let snap = try? Self.decoder().decode(SyncSnapshot.self, from: data), snap.id == chat {
                listed.title = head.title ?? ""
                listed.updatedAt = head.updatedAt
                listed.school = head.school ?? false
                listed.status = .ready
            } else { return nil }   // still being written or synced: try again next time
        } else { return nil }
        headers[file.path] = (modified, listed)
        return listed
    }

    static func download(_ file: URL) {
        try? FileManager.default.startDownloadingUbiquitousItem(at: file)
    }

    // The whole copy, read when it is opened.
    public static func load(_ chat: RemoteChat) -> SyncSnapshot? {
        guard chat.status == .ready, let data = try? Data(contentsOf: chat.file),
              let snap = try? decoder().decode(SyncSnapshot.self, from: data), snap.id == chat.chat, snap.schemaVersion <= SyncSnapshot.version else { return nil }
        return snap
    }
}

// A chat from another Mac shown read only in the chat window.
public struct RemoteViewing: Equatable {
    var chat: RemoteChat
    var snapshot: SyncSnapshot?
    var loading = false
}

// The chat state's turn: which turn the saved chat state covers, so a new session reads the later turns in full.
// Run code calls these without a Discussion.
enum ChatStateTurn {
    static func stateTurnFile(_ room: UUID) -> URL { ChatStateFiles.folder(room).appendingPathComponent("state-turn") }
    static func loadStateTurn(_ room: UUID) -> UUID? {
        (try? String(contentsOf: stateTurnFile(room), encoding: .utf8)).flatMap { UUID(uuidString: $0.trimmingCharacters(in: .whitespacesAndNewlines)) }
    }
    // Saves the chat state and which turn it covers (so a new session knows which later turns to read in full).
    static func saveState(_ state: String, room: UUID, index: Int, host: RunHost) {
        ChatStateFiles.save(state, to: ChatStateFiles.stateFile(room))
        // Read on the main thread (the host's list), where the turn's ID is current.
        host.change(room, save: false) { chat in
            if chat.turns.indices.contains(index) { ChatStateFiles.save(chat.turns[index].id.uuidString, to: Self.stateTurnFile(room)) }
        }
    }

    // How many turns at the end a new session reads word for word: the usual few, or every turn after the
    // one the chat state last covered (at most 12).
    static func recentCount(_ history: [ChatTurn], stateTurn: UUID?) -> Int {
        guard let stateTurn, let i = history.firstIndex(where: { $0.id == stateTurn }) else { return ChatStateFiles.recentTurns }
        return min(12, max(ChatStateFiles.recentTurns, history.count - 1 - i))
    }

    // What a chat continued from another Mac tells the AI before its copied turns.
    static func originNote(_ origin: SyncOrigin?) -> String? {
        guard let origin else { return nil }
        return """
            [Continued from another Mac]
            The earlier turns were copied from "\(origin.deviceName)". Its folders, files, sessions and approvals are not on this Mac.
            Treat earlier requests as history: do not carry them out again unless the user asks now.
            """
    }
}

extension Discussion {
    func openRemote(_ chat: RemoteChat) {
        // Read and decoded off the main thread, so a long chat does not hold up the window.
        let shown = viewingRemote?.chat.file == chat.file ? viewingRemote?.snapshot : nil   // a newer copy: keep the old one up meanwhile
        commitComposing()   // the read-only view has no message box: the box keeps the whole text
        navigation.viewingSpace = nil
        viewingRemote = RemoteViewing(chat: chat, snapshot: shown, loading: true)
        DispatchQueue.global(qos: .userInitiated).async {
            let snapshot = ChatStore.links.remote(chat)
            DispatchQueue.main.async {
                guard self.viewingRemote?.chat == chat else { return }
                self.viewingRemote = RemoteViewing(chat: chat, snapshot: snapshot)
            }
        }
    }

    // Chats already continued on this Mac from this copy, newest first.
    func continued(from chat: RemoteChat) -> [Conversation] {
        conversations.filter { $0.origin?.device == chat.device && $0.origin?.chat == chat.chat }.sorted { $0.updatedAt > $1.updatedAt }
    }

    // A new chat on this Mac from another Mac's copy: its turns, summary, chat state and Enterprise/personal
    // side, with no folders, sessions or project. The copy itself is never changed.
    @discardableResult
    func continueFromDevice(_ snap: SyncSnapshot, device: String, deviceName: String) -> UUID {
        stashDraft()   // the box stays with the chat being left (which then is not removed below as blank)
        let chat = snap.localChat(device: device, deviceName: deviceName, modes: Self.availableModes)
        if let state = snap.state {
            ChatStateFiles.save(state, to: ChatStateFiles.stateFile(chat.id))
            if let turn = snap.stateTurn { ChatStateFiles.save(turn.uuidString, to: ChatStateTurn.stateTurnFile(chat.id)) }
        }
        dropBlanks(except: nil)
        store.add(chat, atTop: true)
        viewingRemote = nil
        currentID = chat.id
        restoreDraft()
        sessionNote = L("\(deviceName)에서 가져온 대화예요. 다음 질문은 새 세션에서 시작해요.",
                        "Copied from \(deviceName). The next message starts a new session.")
        return chat.id
    }

    // "Continue on this Mac": asks first when this copy was already continued here.
    func continueRemote(_ viewing: RemoteViewing) {
        guard let snap = viewing.snapshot else { return }
        if let earlier = continued(from: viewing.chat).first {
            let alert = NSAlert()
            alert.messageText = L("이미 이어간 대화가 있어요", "You already continued this chat")
            alert.informativeText = L("‘\(earlier.title)’에서 이어가고 있어요. 그 대화를 열까요, 아니면 지금 사본으로 새로 이어갈까요? 두 대화는 합쳐지지 않아요.",
                                      "You are continuing it in “\(earlier.title)”. Open that chat, or continue again from this copy? The two chats are not merged.")
            alert.addButton(withTitle: L("이어간 대화 열기", "Open that chat"))
            alert.addButton(withTitle: L("새로 이어가기", "Continue again"))
            alert.addButton(withTitle: L("취소", "Cancel"))
            switch alert.runModal() {
            case .alertFirstButtonReturn: viewingRemote = nil; open(earlier.id); return
            case .alertSecondButtonReturn: break
            default: return
            }
        }
        continueFromDevice(snap, device: viewing.chat.device, deviceName: viewing.chat.deviceName)
    }

    func toggleShareToDevices(_ id: UUID) {
        guard let i = conversations.firstIndex(where: { $0.id == id }) else { return }
        conversations[i].shareToDevices = conversations[i].shareToDevices == true ? nil : true
        store.persist(conversations[i])
    }
}

extension DeviceSync {
    // "3 hours ago", in the app's language.
    public static func ago(_ date: Date, now: Date = Date()) -> String {
        if now.timeIntervalSince(date) < 60 { return L("방금", "just now") }
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = Locale(identifier: AppLanguage.current == .korean ? "ko_KR" : "en_US")
        formatter.unitsStyle = .short
        return formatter.localizedString(for: date, relativeTo: now)
    }
}
