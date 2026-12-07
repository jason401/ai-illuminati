import Foundation
import CryptoKit
import AIAccounts
import AILocalization
import AIProjects

// "Sync skills & memory" 2/3: the other Macs' changes come in, and one Mac holds the reviews.
// Each pass first reads the sync folder (io queue), applies on the main thread what this Mac has not applied yet, then
// writes this Mac's own folder (KnowledgeSync.pass). This Mac keeps, in <support>/knowledge-sync.json, how many lines of
// each other Mac it applied, so an old line is never taken for a new change.
// Whether a change goes on top of what this Mac has is decided by the hashes: every line says the hash it was made on
// (base) and the one after it, so all the lines of all Macs form each item's history. A change made on what this Mac has
// (or on an older version of it) applies; one this Mac already went past is skipped; one made beside this Mac's own
// change, both from the same older version, is a conflict:
// - one side by the user, the other by an AI or a review: the user's stays, the other's text goes to the candidate inbox
//   so the next review looks at it again;
// - both by the user, or both not: the latest stays for now and the other goes to the inbox as a "conflict merge"
//   candidate with both versions, for the review to make one of them. The user is not asked to pick.
// Both Macs decide the same way (the same rule on the same two lines) and make the same candidate (its id comes from the
// two hashes), so they end up alike. A tombstone line or this Mac's own delete beats
// any change made beside it (that change's text goes to the inbox), except an AI's or a review's delete beside the user's
// change: the user's change stays (on the Mac that deleted it, a skill comes back under a new id, its old id an alias).
// Undo is an add under the original id. It beats earlier tombstones, and a later delete still beats the Undo.
// On/off goes the same way, the latest switch winning, the user's over an AI's.
// The candidate inbox (global one only) goes to <folder>/knowledge/<deviceID>/candidates.jsonl: the review Mac adds the
// other Macs' pending candidates to its own inbox, and every Mac takes a further state (waiting, applied, dropped) from
// the others, so the review's outcome reaches the Mac that proposed it.
// The review Mac is host.json's (KnowledgeSync.claimHost); when its device.json, read here, says it has not passed for 7
// days or turned sync off, the Mac that turned sync on first among those seen in that week takes over and rewrites
// host.json. Not read is never quiet (reviewHost); a review Mac that turns sync off lets host.json go and marks its
// device.json `left` (KnowledgeSync.releaseHost).
// A file iCloud Drive has not brought down yet (a ".<name>.icloud" stand-in, or one not current) is never taken as no file:
// KnowledgeSync.fetch asks for it and says "not known yet". That Mac's lines then wait with its cursor where it was, no
// review Mac is claimed or taken over on it, and while this Mac's own files are not here it neither applies nor writes.
// While any Mac's lines wait, an AI's or a review's delete waits too: those lines may hold the user's change it loses to.
// Two different skills that want one name (renamed to it on one Mac while another skill had it here) both stay: the name
// goes to the user's over an AI's, else to the older version, else the smaller id (keepsName, the same on both Macs), the
// other takes "<name>-2", "-3"… with its text, author and 🔒 as they were, and a "name conflict merge" candidate asks the
// review whether they are one skill (one name on both Macs is one skill only when the other Mac never had this one and not
// both are the user's different texts). Waiting is only for what cannot be read yet (a file not here, a store this Mac
// cannot read or write): a line refused for good (a newer app's limits, a 🔒 skill's approval) goes to the inbox and the
// cursor moves on, else every later line of that Mac would wait behind it forever.
// A Mac's unread lines apply deletes first (a pass writes adds first), and an item a line deletes is never the one a new
// item of the same name or text is merged into. Two names swapped in one pass: the first to come takes a free name until
// the other has left its name (Merger.settle), so neither ends as "<name>-2".

// This Mac only: <support>/knowledge-sync.json.
struct KnowledgeCursor: Codable, Equatable {
    var read: [String: Int] = [:]      // another Mac → how many of its lines are applied
    var alias: [String: String] = [:]  // "skill:<its id>" → this Mac's item made on both Macs before they synced
    var conflicts: [KnowledgeCandidate]?   // candidates of lines read but not in the inbox yet (written with `read`)
    // A skill here (id) → the other Mac's version it was saved from under another name: its next line goes out on that
    // hash, so the other Mac takes the new name as a change on its own version, not one made beside it.
    var renamed: [String: String]?
    // When this Mac first saw a future lastUsed in another Mac's usage-summary.json ("<mac>|<skill>|<raw unix>"):
    // clamping to the first-seen time instead of each pass's `now` stops a future clock from advancing lastUsed forever.
    var usageClamped: [String: Date]?
}

// <folder>/knowledge/<deviceID>/device.json: the Mac and when it last passed (at most hourly).
struct KnowledgeDevice: Codable, Equatable {
    var name: String
    var since: Date   // first pass: the earliest one takes over a review Mac that went quiet
    var at: Date
    var left: Date?   // when it turned sync off (or moved to another folder); its next pass here clears it
}

// One read of the sync folder: the other Macs' lines and what goes with them, and this Mac's own.
struct KnowledgeRemote {
    struct Mac {
        var id: String
        var name: String
        var lines: [KnowledgeChange?]          // complete lines in order; nil: a line that does not decode
        var skills: [String: String] = [:]     // SKILL.md of the skills its unread lines name
        var candidates: [KnowledgeCandidate] = []
        var info: KnowledgeDevice?
        var pending = false                    // its changes.jsonl or device.json not downloaded yet: its lines wait
    }
    var others: [Mac] = []
    var mine: [KnowledgeChange] = []
    var myState: KnowledgeState?
    var myInfo: KnowledgeDevice?
    var myCandidates: Data?
    var host: String?          // the review Mac (nil: none yet, this pass claims it)
    var takeOver = false       // the review Mac went quiet and this Mac is next
    var hostKnown = true       // false: a host file is not downloaded yet, so neither `host` nor "none yet" is known
    var quiet: KnowledgeHost?  // with `takeOver`: the claim shown quiet, read again right before it is replaced
    var myPending = false      // one of this Mac's own files is not downloaded yet: nothing is applied or written
}

// A file in the sync folder as iCloud Drive has it on this Mac.
enum KnowledgeFile: Equatable {
    case here, missing, pending
}

extension KnowledgeSync {
    static let quiet: TimeInterval = 7 * 86_400   // a review Mac without a pass this long is taken over
    static let heartbeat: TimeInterval = 3_600
    static let syncedMeeting = UUID(uuidString: "5C000000-0000-4000-8000-000000000000")!   // a fact a review made on another Mac

    var cursorFile: URL { local.appendingPathComponent("knowledge-sync.json") }

    func loadCursor() -> KnowledgeCursor {
        (try? Data(contentsOf: cursorFile)).flatMap { try? Self.decoder().decode(KnowledgeCursor.self, from: $0) } ?? KnowledgeCursor()
    }

    @discardableResult
    func saveCursor(_ cursor: KnowledgeCursor) -> Bool {
        try? FileManager.default.createDirectory(at: local, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard let data = try? Self.encoder().encode(cursor) else { return false }
        return (try? data.write(to: cursorFile, options: .atomic)) != nil
    }

    // MARK: Reading (io queue)

    // Every file sync reads goes through here. Not downloaded yet (macOS 13 and earlier show a ".<name>.icloud" stand-in,
    // later ones a dataless file; a copy older than iCloud's is not current either): iCloud is asked for it and the answer
    // is "not known yet, next pass", never "no file".
    static func presence(_ file: URL) -> KnowledgeFile {
        let fm = FileManager.default
        guard fm.fileExists(atPath: file.path) else {
            let stub = placeholder(file)
            guard fm.fileExists(atPath: stub.path) else { return .missing }
            DeviceSync.download(file)
            return .pending
        }
        if let status = (try? file.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey]))?.ubiquitousItemDownloadingStatus,
           status != .current {
            DeviceSync.download(file)
            return .pending
        }
        return .here
    }

    private static func placeholder(_ file: URL) -> URL {
        file.deletingLastPathComponent().appendingPathComponent("." + file.lastPathComponent + ".icloud")
    }

    // A pending usage summary pauses global unused reviews for at most three days by the file's date.
    private static func recentSummary(_ file: URL, now: Date) -> Bool {
        let dates = [file, placeholder(file)].lazy.compactMap {
            try? $0.resourceValues(forKeys: [.contentModificationDateKey, .creationDateKey])
        }.first
        let modified = dates?.contentModificationDate
        guard let date = modified.flatMap({ $0 <= now ? $0 : nil }) ?? dates?.creationDate else { return false }
        let age = now.timeIntervalSince(date)
        return age >= 0 && age < 3 * 86_400
    }

    // The file's data; nil with `.missing` or `.pending` (one that is there but cannot be read yet is pending too).
    static func fetch(_ file: URL) -> (data: Data?, presence: KnowledgeFile) {
        let presence = presence(file)
        guard presence == .here else { return (nil, presence) }
        guard let data = try? Data(contentsOf: file) else { return (nil, .pending) }
        return (data, .here)
    }

    func read(_ target: Target, now: Date) -> KnowledgeRemote {
        let fm = FileManager.default, root = Self.folder(target.folder)
        let cursor = loadCursor()
        var remote = KnowledgeRemote()
        let mine = myFolder(target.folder)
        let own = ["changes.jsonl", "state.json", "device.json", "candidates.jsonl"].map { Self.fetch(mine.appendingPathComponent($0)) }
        remote.myPending = own.contains { $0.presence == .pending }
        remote.mine = Self.lines(own[0].data).compactMap { $0 }
        remote.myState = own[1].data.flatMap { try? Self.decoder().decode(KnowledgeState.self, from: $0) }
        remote.myInfo = own[2].data.flatMap(Self.device)
        remote.myCandidates = own[3].data
        let entries = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey])) ?? []
        let claims = Self.claims(root, entries)
        let hosts = claims ?? []
        remote.hostKnown = claims != nil
        var unsure: Set<String> = []
        var usage: [String: UsageSummary] = [:], usagePending: Set<String> = []
        for entry in entries {
            let name = entry.lastPathComponent
            guard name != deviceID, !name.hasPrefix("."), (try? entry.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true else { continue }
            let changes = Self.fetch(entry.appendingPathComponent("changes.jsonl"))
            let infoFile = Self.fetch(entry.appendingPathComponent("device.json"))
            let shared = Self.fetch(entry.appendingPathComponent("candidates.jsonl"))
            if infoFile.presence == .pending { unsure.insert(name) }
            let info = infoFile.data.flatMap(Self.device)
            var mac = KnowledgeRemote.Mac(id: name, name: info?.name ?? name, lines: Self.lines(changes.data), info: info)
            mac.pending = changes.presence == .pending || infoFile.presence == .pending
            for line in mac.lines.dropFirst(min(cursor.read[name] ?? 0, mac.lines.count)).compactMap({ $0 })
            where line.kind == .skill && line.hash != nil && mac.skills[line.id] == nil {
                let file = entry.appendingPathComponent("skills").appendingPathComponent(line.id).appendingPathComponent("SKILL.md")
                mac.skills[line.id] = Self.fetch(file).data.flatMap { String(data: $0, encoding: .utf8) }
            }
            mac.candidates = (shared.data ?? Data()).split(separator: 10)
                .compactMap { try? Self.decoder().decode(KnowledgeCandidate.self, from: Data($0)) }
            let summary = entry.appendingPathComponent(UsageShare.fileName)
            let uses = Self.fetch(summary)
            if uses.presence == .pending, Self.recentSummary(summary, now: now) { usagePending.insert(name) }
            usage[name] = uses.data.flatMap { try? Self.decoder().decode(UsageSummary.self, from: $0) }
            remote.others.append(mac)
        }
        keepUsage(usage, pending: usagePending, folder: target.folder, now: now)
        var devices = Dictionary(remote.others.compactMap { mac in mac.info.map { (mac.id, $0) } }, uniquingKeysWith: { a, _ in a })
        devices[deviceID] = KnowledgeDevice(name: target.name, since: remote.myInfo?.since ?? now, at: now)
        if remote.hostKnown {
            (remote.host, remote.takeOver) = Self.reviewHost(hosts, devices: devices, me: deviceID, now: now, unsure: unsure)
            if remote.takeOver { remote.quiet = Self.claimed(hosts) }
        }
        return remote
    }

    // host.json, and copies iCloud made of two Macs' writes; nil when one is not downloaded yet (then no host is known).
    static func claims(_ root: URL, _ entries: [URL]? = nil) -> [KnowledgeHost]? {
        let entries = entries ?? (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        var hosts: [KnowledgeHost] = []
        for entry in entries {
            var name = entry.lastPathComponent
            if name.hasPrefix("."), name.hasSuffix(".icloud") { name = String(name.dropFirst().dropLast(".icloud".count)) }
            guard name.hasPrefix("host"), name.hasSuffix(".json") else { continue }
            let file = fetch(root.appendingPathComponent(name))
            if file.presence == .pending { return nil }
            if let host = file.data.flatMap({ try? decoder().decode(KnowledgeHost.self, from: $0) }) { hosts.append(host) }
        }
        return hosts
    }

    // Two Macs that claimed at once: the earlier claim.
    static func claimed(_ hosts: [KnowledgeHost]) -> KnowledgeHost? { hosts.min { ($0.since, $0.device) < ($1.since, $1.device) } }

    // Proof the review Mac went quiet: its device.json, read, says it turned sync off after this claim, or last passed
    // (or the claim was made) over a week ago. No device.json read (none, a stand-in, a broken one) is never proof.
    static func wentQuiet(_ info: KnowledgeDevice?, _ claim: KnowledgeHost, now: Date) -> Bool {
        guard let info else { return false }
        if let left = info.left, left >= claim.since { return true }
        return now.timeIntervalSince(max(info.at, claim.since)) > quiet
    }

    // Complete lines only: a last line still being written is read next time.
    static func lines(_ file: URL) -> [KnowledgeChange?] { lines(try? Data(contentsOf: file)) }

    static func lines(_ data: Data?) -> [KnowledgeChange?] {
        guard let data, !data.isEmpty else { return [] }
        var rows = data.split(separator: 10, omittingEmptySubsequences: false)
        rows.removeLast()   // after the last newline: empty, or a line not ended yet
        return rows.map { $0.isEmpty ? nil : try? decoder().decode(KnowledgeChange.self, from: Data($0)) }
    }

    static func device(_ data: Data) -> KnowledgeDevice? { try? decoder().decode(KnowledgeDevice.self, from: data) }

    // host.json's Mac until it is shown quiet (`wentQuiet`); then the Mac seen in that week that turned sync on first and
    // still syncs (ties: the smaller id), which takes over. Two Macs that claimed at once (iCloud keeps both files): the
    // earlier claim. Quiet only from its device.json read here: one not read (none at all, a stand-in, a broken file) or
    // host.json's `since` alone never lets it go, since a live review Mac whose file is still on its way would lose the
    // reviews to a Mac just turned on, and two Macs would hold them. A folder deleted by hand comes back at the review
    // Mac's next pass; one whose Mac is gone for good waits for the user to remove host.json too (the next Mac claims).
    // `since` only holds a fresh takeover while the new Mac's device.json comes.
    // `unsure`: Macs whose device.json is not downloaded yet; one of them may be the review Mac still passing, or next in line.
    static func reviewHost(_ hosts: [KnowledgeHost], devices: [String: KnowledgeDevice], me: String, now: Date,
                           unsure: Set<String> = []) -> (String?, Bool) {
        guard let claimed = claimed(hosts) else { return (nil, false) }
        guard claimed.device != me, unsure.isEmpty, wentQuiet(devices[claimed.device], claimed, now: now) else { return (claimed.device, false) }
        let next = devices.filter { $0.key == me || $0.value.left == nil && now.timeIntervalSince($0.value.at) <= quiet }
            .min { ($0.value.since, $0.key) < ($1.value.since, $1.key) }?.key ?? me
        return (next, next == me)
    }

    // MARK: Applying (main thread)

    // Applies the other Macs' unread lines and their candidate rows; returns this Mac's inbox rows to share (nil: unreadable)
    // and any fact scopes applied from other Macs so `pass` updates state.memoryScopes without echoing them back.
    func merge(_ remote: KnowledgeRemote, now: Date) -> (shared: [KnowledgeCandidate]?, scopes: [String: String]) {
        guard !remote.myPending else { return (nil, [:]) }   // this Mac's own lines and state are what every decision weighs against
        let cursor = loadCursor()
        var merger = Merger(sync: self, remote: remote, cursor: cursor, now: now)
        // A Mac whose changes.jsonl or device.json is not here yet: its lines wait and its cursor stays (an empty file would
        // reset it).
        for mac in remote.others.sorted(by: { $0.id < $1.id }) where !mac.pending {
            let start = min(cursor.read[mac.id] ?? 0, mac.lines.count)
            // Per item, its unread lines: the last change of its text and the last switch decide.
            var order: [String] = [], first: [String: Int] = [:]
            var content: [String: KnowledgeChange] = [:], toggle: [String: KnowledgeChange] = [:]
            for (i, line) in mac.lines.enumerated().dropFirst(start) {
                guard let line else { continue }
                let key = line.kind.rawValue + ":" + line.id
                if first[key] == nil { first[key] = i; order.append(key) }
                switch line.op {
                case .enable, .disable: toggle[key] = line
                case .add: content[key] = line; toggle[key] = line
                case .modify: content[key] = line
                case .delete: content[key] = line; toggle[key] = nil
                }
            }
            // Deletes first: a pass writes its adds before its deletes, and a skill deleted with another made under its name
            // (or a fact forgotten and saved again) must not have the new one taken for the one going away.
            let ordered = order.filter { content[$0]?.op == .delete } + order.filter { content[$0]?.op != .delete }
            merger.batch = ordered.compactMap { content[$0] }
            var stop = mac.lines.count
            for key in ordered where !merger.apply(content[key], toggle: toggle[key], from: mac) { stop = min(stop, first[key]!) }
            for key in merger.settle(from: mac) { stop = min(stop, first[key]!) }
            merger.cursor.read[mac.id] = stop
        }
        // The candidates go into the cursor file with the lines they came from, then into the inbox: a quit or an inbox that
        // cannot be written in between leaves them there for the next pass, not lost with the lines already read.
        let pending = (cursor.conflicts ?? []) + merger.conflicts.filter { row in !(cursor.conflicts ?? []).contains { $0.id == row.id } }
        merger.cursor.conflicts = pending.isEmpty ? nil : pending
        if merger.cursor != cursor { saveCursor(merger.cursor) }
        if !pending.isEmpty, candidates.merge(pending, adding: true) { merger.cursor.conflicts = nil; saveCursor(merger.cursor) }
        // Other Macs' rows: their state everywhere; their pending ones into the review Mac's inbox.
        let host = remote.hostKnown && (remote.host == nil || remote.host == deviceID)
        let rows = remote.others.flatMap { mac in mac.candidates.map { row -> KnowledgeCandidate in
            var row = row; row.origin = row.origin ?? mac.id; return row
        } }
        if !rows.isEmpty { _ = candidates.merge(rows, adding: host) }
        guard let inbox = candidates.globalRows() else { return (nil, merger.mergedScopes) }
        let before = Set((remote.myCandidates ?? Data()).split(separator: 10)
            .compactMap { try? Self.decoder().decode(KnowledgeCandidate.self, from: Data($0)) }.map(\.id))
        let mine = shareable()
        return (inbox.filter { $0.origin != nil || mine.contains($0.id) || before.contains($0.id) }, merger.mergedScopes)
    }

    // A conflict's candidate: the same id on both Macs, from the item and the two versions.
    static func stableID(_ text: String) -> UUID {
        var b = Array(SHA256.hash(data: Data(text.utf8)).prefix(16))
        b[6] = (b[6] & 0x0f) | 0x50; b[8] = (b[8] & 0x3f) | 0x80
        return UUID(uuid: (b[0], b[1], b[2], b[3], b[4], b[5], b[6], b[7], b[8], b[9], b[10], b[11], b[12], b[13], b[14], b[15]))
    }

    // Which of two versions made from the same older one stays: the user's over an AI's or a review's, else the later,
    // else the smaller Mac id. Both Macs compare the same two, so both keep the same one.
    static func wins(_ a: (by: SkillAuthor, at: Date, device: String), over b: (by: SkillAuthor, at: Date, device: String)) -> Bool {
        if (a.by == .user) != (b.by == .user) { return a.by == .user }
        if a.at != b.at { return a.at > b.at }
        return a.device < b.device
    }

    // Which of two different skills keeps a name both want (the other takes "<name>-2"…): the user's over an AI's or a
    // review's, else the older version, else the smaller id. Both Macs weigh the same two, so both agree.
    static func keepsName(_ a: (by: SkillAuthor, at: Date, id: String), over b: (by: SkillAuthor, at: Date, id: String)) -> Bool {
        if (a.by == .user) != (b.by == .user) { return a.by == .user }
        if a.at != b.at { return a.at < b.at }
        return a.id < b.id
    }
}

// One merge: the history graph of every item, the tombstones, and the changes it makes.
private struct Merger {
    struct Version { var by: SkillAuthor; var at: Date; var device: String; var mac: String; var hash: String
                     var name = "", description = "", body = "", text = ""
                     var tuple: (by: SkillAuthor, at: Date, device: String) { (by, at, device) } }
    let sync: KnowledgeSync
    let remote: KnowledgeRemote
    var cursor: KnowledgeCursor
    let now: Date
    var conflicts: [KnowledgeCandidate] = []
    var mergedScopes: [String: String] = [:]                     // fact id → scope token applied from another Mac (suppress echo)
    var batch: [KnowledgeChange] = []                            // the content lines of the Mac being applied
    // Saved under a free name while the skill holding theirs leaves it in the same batch (two names swapped): settle.
    private var parked: [(id: UUID, version: Version, line: KnowledgeChange)] = []
    private var parents: [String: [String: Set<String>]] = [:]   // item → hash → the hashes it was made on
    private var deleted: Set<String> = []                        // items with a tombstone
    private var restores: [String: KnowledgeChange] = [:]        // latest explicit restoration per item
    private let skillRestores: [String: Date]
    private var made: [String: [String: Date]] = [:]             // item → hash → when its latest line made it
    private var userMade: [String: Set<String>] = [:]            // item → the hashes a user's add or modify made
    private var mineLast: [String: KnowledgeChange] = [:]        // this Mac's last line per item
    private var unsure = false                                   // a Mac's lines not known yet (they wait)
    private var marks: [String: (value: Bool, at: Date)] = [:]   // skill → the latest trial mark any line carries
    // An unreadable memory.json was saved over since this Mac's state.json (MemoryStore.recoveredAt): the facts and profile
    // that state lists and memory lacks were never read here, not removed, so they are no change of this Mac's.
    private let freshRecovery: Bool
    static let none = "-"                                        // the hash of "nothing" (a profile cleared)

    init(sync: KnowledgeSync, remote: KnowledgeRemote, cursor: KnowledgeCursor, now: Date) {
        self.sync = sync; self.remote = remote; self.cursor = cursor; self.now = now
        skillRestores = KnowledgeSync.skillRestores(sync.skills.history())
        unsure = remote.others.contains(where: \.pending)
        freshRecovery = sync.recovered().map { $0.timeIntervalSinceReferenceDate > (remote.myState?.memoryRecovered ?? -.infinity) } ?? false
        for line in remote.mine { mineLast[line.kind.rawValue + ":" + line.id] = line }
        var removed: [String: Date] = [:], added: [String: Date] = [:], kept: Set<String> = []
        let all = (remote.mine.map(Optional.some) + remote.others.flatMap(\.lines)).compactMap { $0 }
        for line in all {
            let key = local(line.kind, line.id)
            guard line.op == .add || line.op == .modify || (line.kind == .profile && line.op == .delete) else { continue }
            let hash = line.hash ?? Self.none
            // A scope-only memory modify carries base == hash: leave the text-version graph untouched.
            if line.kind == .memory, line.op == .modify, line.base == hash { continue }
            made[key, default: [:]][hash] = max(made[key]?[hash] ?? line.changedAt, line.changedAt)
            if line.by == .user, line.kind != .profile { userMade[key, default: []].insert(hash) }
            // A line without a base (an add) has no parent: "nothing" as its parent would make a cleared profile look older.
            if let base = line.base, base != hash { parents[key, default: [:]][hash, default: []].insert(base) }
        }
        for line in all {
            let key = local(line.kind, line.id)
            if line.kind != .profile, line.op == .delete {
                if overruled(line, key) { kept.insert(key) } else { removed[key] = max(removed[key] ?? line.changedAt, line.changedAt) }
            }
            if line.op == .add { added[key] = max(added[key] ?? line.changedAt, line.changedAt) }
            if line.kind == .skill, let mark = line.trial {
                let seen = (value: mark, at: line.trialChangedAt)
                if marks[key].map({ Self.later(seen, $0) }) ?? true { marks[key] = seen }
            }
            if let at = line.restoredAt, at > (restores[key]?.changedAt ?? .distantPast) {
                restores[key] = line
            }
        }
        // Where the log records an Undo, only its timestamp can supersede a tombstone. For old logs use the add date.
        deleted = Set(removed.filter { key, at in (restores[key]?.changedAt ?? added[key] ?? .distantPast) <= at }.keys)
        for t in sync.skills.tombstones() where !kept.contains("skill:" + t.id.uuidString) && !kept.contains(local(.skill, t.id.uuidString)) {
            let key = local(.skill, t.id.uuidString)
            if (restores[key]?.changedAt ?? .distantPast) <= t.changeAt { deleted.insert("skill:" + t.id.uuidString) }
        }
    }

    private func supersededDelete(_ line: KnowledgeChange, _ key: String, localRestore: Date?) -> Bool {
        max(restores[key]?.changedAt ?? .distantPast, localRestore ?? .distantPast) > line.changedAt
    }

    // An AI's or a review's delete made beside the user's change (one it did not see): the user's change stays.
    func overruled(_ line: KnowledgeChange, _ key: String) -> Bool {
        guard line.op == .delete, line.kind != .profile, line.by != .user, let base = line.base else { return false }
        return userMade[key]?.contains { $0 != base && !isAncestor($0, of: base, key) } == true
    }

    func local(_ kind: KnowledgeChange.Kind, _ id: String) -> String {
        let key = kind.rawValue + ":" + id
        return cursor.alias[key] ?? key
    }

    // Whether `a` is `b` or one of the versions `b` was made from.
    func isAncestor(_ a: String, of b: String, _ key: String, extra: [String: String] = [:]) -> Bool {
        var seen: Set<String> = [], queue = [b]
        while let h = queue.popLast() {
            if h == a { return true }
            guard seen.insert(h).inserted else { continue }
            queue += parents[key]?[h] ?? []
            if let e = extra[h] { queue.append(e) }
        }
        return false
    }

    // Whether this Mac already went past `theirs`: it is one of the versions `mine` was made from. An edit undone
    // (X → Y → X) makes each the other's ancestor; then the later of the two decides, so a late X → Y does not undo the undo.
    func behind(_ theirs: String, at: Date, mine: String, mineAt: () -> Date, _ key: String, extra: [String: String]) -> Bool {
        guard isAncestor(theirs, of: mine, key, extra: extra) else { return false }
        guard isAncestor(mine, of: theirs, key, extra: extra) else { return true }
        return max(made[key]?[mine] ?? .distantPast, mineAt()) >= at
    }

    // false: not applied yet (a SKILL.md not here or not matching its line, a store this Mac cannot read or write): read
    // again next time. A line refused for good (Merger.invalid, an approval) is a candidate and true.
    mutating func apply(_ content: KnowledgeChange?, toggle: KnowledgeChange?, from mac: KnowledgeRemote.Mac) -> Bool {
        guard let line = content ?? toggle else { return true }
        switch line.kind {
        case .skill: return skill(content, toggle: toggle, from: mac)
        case .memory: return content.map { fact($0, from: mac) } ?? true
        case .profile: return content.map { profile($0) } ?? true
        }
    }

    // MARK: Skills

    private mutating func skill(_ content: KnowledgeChange?, toggle: KnowledgeChange?, from mac: KnowledgeRemote.Mac) -> Bool {
        let skills = sync.skills
        let id = (content ?? toggle)!.id
        var key = local(.skill, id)
        func current() -> SkillDetail? {
            let wanted = String(key.dropFirst("skill:".count))
            return skills.list().first { $0.id.uuidString == wanted }.flatMap { skills.read($0.name) }
        }
        var detail = current()
        var created = false
        if let line = content {
            if line.op == .delete {
                guard let here = detail, !overruled(line, key),
                      !supersededDelete(line, key, localRestore: skillRestores[here.record.id.uuidString]) else { return true }
                if unsure, line.by != .user { return false }   // the waiting lines may overrule it
                let hash = Self.hash(here)
                if hash != line.base, !isAncestor(hash, of: line.base ?? Self.none, key, extra: unexported(key, hash)) {
                    // Changed here since: the delete still goes (a deleted skill never comes back), the change to the inbox;
                    // unless the user changed it and an AI deleted it (the change's line, once written, overrules it everywhere).
                    let ours = version(here, key)
                    if ours.by == .user, line.by != .user { return true }
                    lost(.skill, key, kept: nil, lost: ours, by: line, from: mac)
                }
                // Refused even as the user's: the store, not the line (it waits).
                return Self.done(skills.delete(here.name, by: line.by, now: line.changedAt)) || Self.done(skills.delete(here.name, by: .user, now: line.changedAt))
            }
            if deleted.contains(key) { return true }
            // This Mac's own delete not written out yet: decided next pass, once its line is there to weigh against this one.
            if detail == nil, remote.myState?.skills[String(key.dropFirst("skill:".count))] != nil { return false }
            if detail == nil, let restore = restores[key], line.changedAt < restore.changedAt { return true }
            guard let text = mac.skills[id], let hash = line.hash, SkillDocument.hash(text) == hash else { return false }
            guard let doc = SkillDocument.parse(text) else { return true }
            if detail == nil, let same = skills.read(doc.name), !known(same.record.id, by: mac),
               !deleted.contains("skill:" + same.id.uuidString),
               Self.hash(same) == hash || line.by != .user || version(same, "skill:" + same.id.uuidString).by != .user {
                // Made on both Macs before they synced: one skill, under this Mac's id. One the other Mac's lines already
                // name is a skill of its own there too, one a line deletes is going away (deleted and made again under its
                // name), and two different ones the user made are never one by a guess (a 🔒 text would lose to the
                // other): two skills that want one name (put).
                cursor.alias["skill:" + id] = "skill:" + same.id.uuidString
                key = "skill:" + same.id.uuidString
                detail = same
            }
            if detail == nil, let restore = restores[key], let tombstone = skills.tombstones().last(where: {
                "skill:" + $0.id.uuidString == key
            }), restore.changedAt > tombstone.changeAt,
               let deletion = skills.history().last(where: { $0.items.contains { $0.tombstone == tombstone } }),
               case .undone = skills.undo(by: restore.by, now: restore.changedAt, change: deletion.id), let restored = current() {
                // This Mac's own delete undone too: the same id, its on/off and the files beside it come back.
                // If that Undo is refused (changed since), the save below brings it back under a new id instead.
                detail = restored
                created = true
            }
            let theirs = Merger.Version(by: line.by, at: line.changedAt, device: mac.id, mac: mac.name, hash: hash,
                                        name: doc.name, description: doc.description, body: doc.body)
            if let here = detail {
                let mine = Self.hash(here)
                let extra = unexported(key, mine)
                if mine == hash || !created && behind(hash, at: line.changedAt, mine: mine, mineAt: { version(here, key).at }, key, extra: extra) {
                    // Already here, or this Mac went past it.
                } else if created || isAncestor(mine, of: hash, key, extra: extra)
                            || cursor.renamed?[here.record.id.uuidString] == hash {
                    // (Renamed: their version, saved here under another name; read again, it tries its name again.)
                    if case .wait = put(theirs, id: here.record.id, over: here, now: theirs.at, line: line, from: mac) { return false }
                } else {
                    let ours = version(here, key)
                    if KnowledgeSync.wins(theirs.tuple, over: ours.tuple) {
                        switch put(theirs, id: here.record.id, over: here, now: theirs.at, line: line, from: mac) {
                        case .wait: return false
                        case .skipped: break
                        case .saved(let record):
                            var kept = theirs; kept.name = record.name
                            lost(.skill, key, kept: kept, lost: ours, by: line, from: mac)
                        }
                    } else {
                        lost(.skill, key, kept: ours, lost: theirs, by: line, from: mac)
                    }
                }
            } else {
                // Deleted here by an AI beside the user's change (else `deleted` skipped it): SkillDirectory does not take a
                // deleted id again, so it comes back under a new one, the old id its alias.
                let gone = skills.tombstones().contains { $0.id.uuidString == id }
                switch put(theirs, id: gone ? nil : UUID(uuidString: id), over: nil, now: line.at, line: line, from: mac) {
                case .wait: return false
                case .skipped: return true
                case .saved(let record):
                    if gone { cursor.alias["skill:" + id] = "skill:" + record.id.uuidString; key = "skill:" + record.id.uuidString }
                }
                created = true
            }
            detail = current()
            if let here = detail, !trial(line, here, key, created: created, from: mac) { return false }
        }
        // On/off: the later switch, the user's over an AI's; a skill just added takes the other Mac's.
        guard let line = toggle, let enabled = line.enabled, let here = detail ?? current(), here.record.enabled != enabled else { return true }
        if !created {
            guard line.op != .add, let summary = skills.list().first(where: { $0.id == here.record.id }) else { return true }
            let (by, at) = KnowledgeSync.author(summary, here.record, skills.history(), toggle: true)
            guard KnowledgeSync.wins((line.by, line.at, mac.id), over: (by, at, sync.deviceID)) else { return true }
        }
        return Self.done(skills.setEnabled(here.name, enabled, by: line.by, now: line.at))
            || Self.done(skills.setEnabled(here.name, enabled, by: .user, now: line.at))
    }

    // The trial mark (memory review S2), apart from the text: a line without it (an older Mac) leaves it; a 🔒 skill or one
    // the user made or saved here stays regular; else the latest change of the mark any Mac's line or this Mac's history
    // knows wins, a tie to regular (a skill just made here takes the line's). The latest of all lines, not this one's alone:
    // a mark this Mac already had at a later time leaves no history here, and a late echo must not beat it. Set by .meeting,
    // like a review's promotion. false: the store waits.
    private func trial(_ line: KnowledgeChange, _ here: SkillDetail, _ key: String, created: Bool, from mac: KnowledgeRemote.Mac) -> Bool {
        guard let mark = line.trial, !here.record.userLocked else { return true }
        var want = (value: mark, at: line.trialChangedAt)
        if let seen = marks[key], Self.later(seen, want) { want = seen }
        guard here.record.trial != want.value else { return true }
        if !created {
            let mine = KnowledgeSync.trialChange(here.record, sync.skills.history())
            if want.value, mine.user { return true }
            guard Self.later(want, (here.record.trial, mine.at)) else { return true }
        }
        if case .refused = sync.skills.setTrial(here.name, want.value, now: want.at) { return false }
        return true
    }

    // Which change of a trial mark is the later one; at the same moment, regular (the same on every Mac).
    static func later(_ a: (value: Bool, at: Date), _ b: (value: Bool, at: Date)) -> Bool {
        a.at != b.at ? a.at > b.at : !a.value && b.value
    }

    private enum Placed { case saved(SkillRecord), skipped, wait }

    // Saves another Mac's version (`here`: its copy on this Mac, nil: new; `id` nil: a new id). A name another skill here
    // has: both stay, the one keepsName picks keeps it and the other moves to a free one, its text, author and 🔒 kept
    // (approved: its own hash); a "name conflict merge" candidate goes to the inbox. Refused on a store this Mac reads and
    // writes: a candidate, and the line counts as read (`.skipped`); else it waits.
    private mutating func put(_ v: Version, id: UUID?, over here: SkillDetail?, now: Date, line: KnowledgeChange,
                              from mac: KnowledgeRemote.Mac, park: Bool = true) -> Placed {
        let skills = sync.skills
        var name = v.name, moved: (kept: Version, moved: Version, other: UUID)?, undoMove: (() -> Void)?, parks = false
        // Refused for good, before anything moves: no other skill gives up its name for a version that cannot be saved.
        if let why = Self.invalid(v) { return unapplied(v, .refused(why), here: here, line: line, from: mac) }
        if let other = skills.read(v.name), other.record.id != id, park, batch.contains(where: {
            $0.kind == .skill && $0.op != .delete && $0.name != v.name && local(.skill, $0.id) == "skill:" + other.id.uuidString
        }) {
            // The other skill leaves this name later in the same batch (two names swapped, or renamed with a new skill
            // in its place): a free name for now, this one once the batch is through (settle). No clash.
            name = freeName(v.name, for: id, keeping: here?.name)
            parks = true
        } else if let other = skills.read(v.name), other.record.id != id {
            // A delete waiting for the lines not here yet: the name frees once it applies, so this waits with it.
            if unsure, deleted.contains("skill:" + other.id.uuidString) { return .wait }
            var ours = version(other, "skill:" + other.id.uuidString)
            if KnowledgeSync.keepsName((v.by, v.at, line.id), over: (ours.by, ours.at, other.id.uuidString)) {
                let to = freeName(v.name, for: other.id, keeping: nil)
                let outcome = skills.save(name: to, description: other.document.description, body: other.document.body, by: ours.by,
                                          id: other.id, now: ours.at, approved: other.record.contentHash)
                guard let record = Self.record(outcome) else { return unapplied(v, outcome, here: here, line: line, from: mac) }
                ours.name = to
                moved = (v, ours, other.id)
                undoMove = { _ = skills.save(name: v.name, description: other.document.description, body: other.document.body,
                                             by: ours.by, id: other.id, now: ours.at, approved: record.contentHash) }
            } else {
                name = freeName(v.name, for: id, keeping: here?.name)
                var theirs = v; theirs.name = name
                moved = (ours, theirs, other.id)
            }
        } else if !free(v.name, for: id) {
            name = freeName(v.name, for: id, keeping: here?.name)   // a folder in the way, not a skill
        }
        let outcome = skills.save(name: name, description: v.description, body: v.body, by: v.by, id: id, now: now,
                                  approved: here?.record.contentHash)
        guard let record = Self.record(outcome) else {
            undoMove?()   // the other skill takes its name back
            return unapplied(v, outcome, here: here, line: line, from: mac)
        }
        if name != v.name { cursor.renamed = (cursor.renamed ?? [:]).merging([record.id.uuidString: v.hash]) { $1 } }
        else if cursor.renamed?[record.id.uuidString] != nil {   // their version as it is, name too: it goes out as usual
            cursor.renamed?[record.id.uuidString] = nil
            if cursor.renamed?.isEmpty == true { cursor.renamed = nil }
        }
        if parks { parked.append((record.id, v, line)) }
        if let moved { clash(v.name, kept: moved.kept, moved: moved.moved, ids: [line.id, moved.other.uuidString], from: mac) }
        return .saved(record)
    }

    // After a Mac's batch: each parked skill takes its name, now free. Still taken (the other's line did not move it): the
    // usual clash. Returns the lines (by the other Mac's key) that wait.
    mutating func settle(from mac: KnowledgeRemote.Mac) -> [String] {
        let waiting = parked
        parked = []
        var wait: [String] = []
        for (id, v, line) in waiting {
            guard let here = sync.skills.list().first(where: { $0.id == id }).flatMap({ sync.skills.read($0.name) }),
                  here.name != v.name, Self.hash(here) == SkillDocument.hash(SkillDocument.render(name: here.name, description: v.description, body: v.body))
            else { continue }   // gone or changed since: nothing to finish
            if case .wait = put(v, id: id, over: here, now: v.at, line: line, from: mac, park: false) { wait.append("skill:" + line.id) }
        }
        batch = []
        return wait
    }

    // `name`, or the first of "<name>-2", "-3"… no other skill or folder here has (one this skill already got that way stays).
    private func freeName(_ name: String, for id: UUID?, keeping current: String?) -> String {
        func suffixed(_ n: Int) -> String {
            let tail = "-\(n)"
            var head = String(name.prefix(SkillDocument.maxSlugLength - tail.count))
            while head.hasSuffix("-") { head.removeLast() }
            return head + tail
        }
        if let current, let dash = current.lastIndex(of: "-"), let n = Int(current[current.index(after: dash)...]), n >= 2,
           suffixed(n) == current { return current }
        return (2...999).lazy.map(suffixed).first { free($0, for: id) } ?? suffixed(1_000)
    }

    private func free(_ name: String, for id: UUID?) -> Bool {
        if let there = sync.skills.read(name) { return there.id == id }
        // As SkillDirectory weighs it: a file there, or a folder it cannot list, is in the way too.
        let folder = sync.skills.root.appendingPathComponent(name).path, fm = FileManager.default
        return !fm.fileExists(atPath: folder) || (try? fm.contentsOfDirectory(atPath: folder).isEmpty) == true
    }

    // The other Mac still has this skill here (its last line for it, under its id or an alias, is not a delete): a skill of
    // its own there too. One it deleted (an AI's delete beside the user's change, brought back there under a new id) is not.
    private func known(_ id: UUID, by mac: KnowledgeRemote.Mac) -> Bool {
        let key = "skill:" + id.uuidString
        guard case let line?? = mac.lines.last(where: { $0.map { $0.kind == .skill && local(.skill, $0.id) == key } ?? false })
        else { return false }
        return line.op != .delete
    }

    // Why this version can never be saved here (SkillDirectory.save's own limits, e.g. a newer app's longer description);
    // nil: valid, so a refusal is the store's (unreadable, a folder it cannot write) and the line waits for it.
    static func invalid(_ v: Version) -> String? {
        let description = v.description.replacingOccurrences(of: "\r\n", with: " ").replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        if !SkillDocument.isValidSlug(v.name) { return L("이름이 이 앱의 규칙에 맞지 않아요.", "Its name breaks this app's rules.") }
        if description.isEmpty || description.count > SkillDocument.maxDescriptionLength {
            return L("설명이 비었거나 너무 길어요 (최대 \(SkillDocument.maxDescriptionLength)자).",
                     "Its description is empty or too long (at most \(SkillDocument.maxDescriptionLength) characters).")
        }
        if v.body.utf8.count > SkillDocument.maxBodyBytes { return L("본문이 너무 길어요.", "Its body is too large.") }
        return nil
    }

    // Refused for good (invalid here, or a 🔒 skill's approval): a candidate, and the line counts as read. Else it waits.
    private mutating func unapplied(_ v: Version, _ outcome: SkillOutcome, here: SkillDetail?, line: KnowledgeChange,
                                    from mac: KnowledgeRemote.Mac) -> Placed {
        if case .refused = outcome, Self.invalid(v) == nil { return .wait }
        let why: String
        switch outcome { case .refused(let m), .needsApproval(_, let m): why = m; default: why = "" }
        var content = ["name": v.name, "description": v.description, "body": v.body, "scope": "global"]
        if let here { content["replaces"] = here.name }
        let where_ = "\(v.mac) (\(v.by.rawValue))"
        inbox(KnowledgeSync.stableID("knowledge-unapplied|" + line.id + "|" + v.hash), .skill, content,
              L("다른 Mac의 이 버전(\(where_))을 이 Mac에 저장하지 못했어요: \(why) 연동은 다음 변경으로 넘어갔어요. 쓸 만한 내용이면 add나 modify로 반영해 주세요.",
                "This version from another Mac (\(where_)) could not be saved here: \(why) Sync moved on to the next change. Add or modify it if it is useful."),
              from: mac)
        return .skipped
    }

    static func done(_ outcome: SkillOutcome) -> Bool {
        switch outcome { case .saved, .updated, .deleted: return true; default: return false }
    }

    static func record(_ outcome: SkillOutcome) -> SkillRecord? {
        switch outcome { case .saved(let r): return r; case .updated(let rs): return rs.first; default: return nil }
    }

    static func hash(_ detail: SkillDetail) -> String { SkillDocument.hash(detail.document.render()) }

    // This Mac's change not written out yet: the version state.json last had → the one here now.
    private func unexported(_ key: String, _ hash: String) -> [String: String] {
        let id = String(key.split(separator: ":", maxSplits: 1).last ?? "")
        let was = key.hasPrefix("skill:") ? remote.myState?.skills[id]?.hash : remote.myState?.memory[id]
        guard let was, was != hash else { return [:] }
        return [hash: was]
    }

    // Who made the version here, and when: this Mac's line for it, else the store's history (as the next pass writes it).
    private func version(_ here: SkillDetail, _ key: String) -> Version {
        let hash = Self.hash(here)
        var by: SkillAuthor, at: Date
        if let line = mineLast[key], line.hash == hash { by = line.by; at = line.changedAt }
        else if let summary = sync.skills.list().first(where: { $0.id == here.record.id }) {
            (by, at) = KnowledgeSync.author(summary, here.record, sync.skills.history(), toggle: false)
        } else { (by, at) = (here.record.createdBy, here.record.updatedAt) }
        return Version(by: by, at: at, device: sync.deviceID, mac: L("이 Mac", "this Mac"), hash: hash,
                       name: here.name, description: here.document.description, body: here.document.body)
    }

    // MARK: Memory

    private mutating func fact(_ line: KnowledgeChange, from mac: KnowledgeRemote.Mac) -> Bool {
        guard let data = sync.memory() else { return false }
        var key = local(.memory, line.id)
        func id(_ key: String) -> String { String(key.dropFirst("memory:".count)) }
        var here = data.items.first { $0.id.uuidString == id(key) }
        let meeting: UUID? = line.by == .meeting ? KnowledgeSync.syncedMeeting : nil
        // A fact this Mac removed and has not written out yet is a tombstone too.
        let pendingDelete = !freshRecovery && here == nil && remote.myState?.memory[id(key)] != nil
        if line.op == .delete {
            guard let item = here, !overruled(line, key),
                  !supersededDelete(line, key, localRestore: item.restoredAt) else { return true }
            if unsure, line.by != .user { return false }
            let hash = SkillDocument.hash(item.text)
            if hash != line.base, !isAncestor(hash, of: line.base ?? Self.none, key, extra: unexported(key, hash)) {
                let ours = factVersion(item, key, data)
                if ours.by == .user, line.by != .user { return true }
                lost(.memory, key, kept: nil, lost: ours, by: line, from: mac)
            }
            return sync.updateMemory { data in
                guard let i = data.items.firstIndex(where: { $0.id == item.id }),
                      (data.items[i].restoredAt ?? .distantPast) <= line.changedAt else { return }
                data.history.append(MemoryChange(old: data.items[i], new: nil, at: line.changedAt, meeting: meeting))
                data.items.remove(at: i)
                Self.trim(&data)
            }
        }
        if pendingDelete, !deleted.contains(key) { return false }   // weighed next pass, against its line
        guard !deleted.contains(key), let text = line.text, let hash = line.hash else { return true }
        if here == nil, let restore = restores[key], line.changedAt < restore.changedAt { return true }
        // The same text made on both Macs before they synced: one fact. Not one a line deletes (forgotten and saved again).
        if here == nil, let same = data.items.first(where: { $0.text.lowercased() == text.lowercased() && !deleted.contains("memory:" + $0.id.uuidString) }) {
            cursor.alias["memory:" + line.id] = "memory:" + same.id.uuidString
            key = "memory:" + same.id.uuidString
            here = same
        }
        let restore = restores[key].flatMap { line.changedAt >= $0.changedAt ? $0 : nil }
        let theirs = Version(by: line.by, at: line.changedAt, device: mac.id, mac: mac.name, hash: hash, text: text)
        guard let item = here else {
            guard let uuid = UUID(uuidString: line.id) else { return true }
            let incoming = Self.incomingScope(line)
            return sync.updateMemory { data in
                guard !data.items.contains(where: { $0.id == uuid }) else { return }
                data.items.append(MemoryItem(id: uuid, text: text, createdAt: restore?.createdAt ?? line.at, meeting: meeting,
                                             restoredAt: restore?.restoredAt, scope: incoming?.scope,
                                             scopeByUser: incoming?.by == .user ? true : nil, scopeAt: incoming?.at,
                                             scopeMeeting: incoming?.by == .meeting ? KnowledgeSync.syncedMeeting : nil))
            }
        }
        let mine = SkillDocument.hash(item.text), extra = unexported(key, mine)
        func put(_ v: Version) -> Bool {
            sync.updateMemory { data in
                guard let i = data.items.firstIndex(where: { $0.id == item.id }) else { return }
                data.history.append(MemoryChange(old: data.items[i], new: v.text, at: v.at, meeting: v.by == .meeting ? KnowledgeSync.syncedMeeting : nil))
                data.items[i].text = v.text
                data.items[i].meeting = v.by == .meeting ? KnowledgeSync.syncedMeeting : nil
                if let at = restore?.restoredAt, at > (data.items[i].restoredAt ?? .distantPast) { data.items[i].restoredAt = at }
                Self.trim(&data)
            }
        }
        if mine == hash, let at = restore?.restoredAt, at > (item.restoredAt ?? .distantPast) {
            guard sync.updateMemory({ data in
                guard let i = data.items.firstIndex(where: { $0.id == item.id }) else { return }
                if at > (data.items[i].restoredAt ?? .distantPast) { data.items[i].restoredAt = at }
            }) else { return false }
            return mergeScope(line, for: item.id, from: mac)
        }
        if mine == hash || behind(hash, at: line.changedAt, mine: mine, mineAt: { factVersion(item, key, data).at }, key, extra: extra) {
            return mergeScope(line, for: item.id, from: mac)
        }
        if isAncestor(mine, of: hash, key, extra: extra) {
            guard put(theirs) else { return false }
            return mergeScope(line, for: item.id, from: mac)
        }
        let ours = factVersion(item, key, data)
        if KnowledgeSync.wins(theirs.tuple, over: ours.tuple) {
            guard put(theirs) else { return false }
            lost(.memory, key, kept: theirs, lost: ours, by: line, from: mac)
        } else {
            lost(.memory, key, kept: ours, lost: theirs, by: line, from: mac)
        }
        return mergeScope(line, for: item.id, from: mac)
    }

    // Decodes a line's optional scope: nil (absent / old Mac) or unknown future value returns nil so local scope stays intact.
    private static func incomingScope(_ line: KnowledgeChange) -> (scope: MemoryScope?, by: SkillAuthor, at: Date)? {
        guard let raw = line.scope else { return nil }
        let parsed: MemoryScope?
        if raw.isEmpty {
            parsed = nil
        } else if let valid = MemoryScope(rawValue: raw) {
            parsed = valid
        } else {
            return nil
        }
        return (parsed, line.scopeBy ?? line.by, line.scopeChangedAt)
    }

    // Merges scope independently of text: user edits beat AI/review classifications, else later timestamp wins.
    private mutating func mergeScope(_ line: KnowledgeChange, for id: UUID, from mac: KnowledgeRemote.Mac) -> Bool {
        guard let incoming = Self.incomingScope(line) else { return true }
        var appliedToken: String?
        let ok = sync.updateMemory { data in
            guard let i = data.items.firstIndex(where: { $0.id == id }) else { return }
            let current = data.items[i]
            let oursByUser = current.scopeByUser == true
            let theirsByUser = incoming.by == .user
            if current.scope == incoming.scope && oursByUser == theirsByUser { return }
            if current.scope == nil && !oursByUser {
                guard incoming.scope != nil || theirsByUser else { return }
                data.items[i].scope = incoming.scope
                data.items[i].scopeByUser = theirsByUser ? true : nil
                data.items[i].scopeAt = incoming.at
                data.items[i].scopeMeeting = incoming.by == .meeting ? KnowledgeSync.syncedMeeting : nil
                appliedToken = incoming.scope?.rawValue ?? ""
                return
            }
            let oursBy: SkillAuthor = oursByUser ? .user : (current.scopeMeeting != nil || current.meeting != nil ? .meeting : .ai)
            let oursAt = current.scopeAt ?? current.createdAt
            guard KnowledgeSync.wins((incoming.by, incoming.at, mac.id), over: (oursBy, oursAt, sync.deviceID)) else { return }
            data.items[i].scope = incoming.scope
            data.items[i].scopeByUser = theirsByUser ? true : nil
            data.items[i].scopeAt = incoming.at
            data.items[i].scopeMeeting = incoming.by == .meeting ? KnowledgeSync.syncedMeeting : nil
            appliedToken = incoming.scope?.rawValue ?? ""
        }
        if ok, let appliedToken { mergedScopes[id.uuidString] = appliedToken }
        return ok
    }

    private func factVersion(_ item: MemoryItem, _ key: String, _ data: MemoryData) -> Version {
        let hash = SkillDocument.hash(item.text)
        let by: SkillAuthor, at: Date
        if let line = mineLast[key], line.hash == hash { by = line.by; at = line.changedAt }
        else {
            by = item.meeting == nil ? .user : .meeting
            at = data.history.last { $0.old.id == item.id && $0.new == item.text && $0.old.text != item.text }?.at ?? item.createdAt
        }
        return Version(by: by, at: max(at, item.restoredAt ?? .distantPast), device: sync.deviceID,
                       mac: L("이 Mac", "this Mac"), hash: hash, text: item.text)
    }

    static func trim(_ data: inout MemoryData) {
        if data.history.count > MemoryStore.maxHistory { data.history.removeFirst(data.history.count - MemoryStore.maxHistory) }
    }

    // The profile: the user's on both Macs, so a conflict keeps the later one (no candidate: a review changes facts only).
    private func profile(_ line: KnowledgeChange) -> Bool {
        guard let data = sync.memory() else { return false }
        let text = data.profile.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : data.profile
        let mine = text.map { SkillDocument.hash($0) } ?? Self.none, theirs = line.hash ?? Self.none
        var extra: [String: String] = [:]
        if !freshRecovery, let was = remote.myState.map({ $0.profile ?? Self.none }), was != mine { extra[mine] = was }
        let key = "profile:profile"
        let at = mineLast[key].flatMap { $0.hash ?? Self.none == mine ? $0.at : nil } ?? now
        if mine == theirs || behind(theirs, at: line.at, mine: mine, mineAt: { at }, key, extra: extra) { return true }
        // Never set here: take it. Cleared here (a line or a clear not written yet) or set: the later one, as on the other Mac.
        let cleared = mine == Self.none && (extra[mine] != nil || mineLast[key].map { $0.hash == nil } == true)
        if mine != Self.none || cleared, !isAncestor(mine, of: theirs, key, extra: extra) {
            guard KnowledgeSync.wins((.user, line.at, line.device), over: (.user, at, sync.deviceID)) else { return true }
        }
        return sync.updateMemory { $0.profile = line.text ?? "" }
    }

    // MARK: Candidates

    // The version that did not stay goes to the inbox for the next review (by `kept`: what is saved now, nil: deleted).
    private mutating func lost(_ kind: KnowledgeCandidate.Kind, _ key: String, kept: Version?, lost: Version,
                               by line: KnowledgeChange, from mac: KnowledgeRemote.Mac) {
        let id = KnowledgeSync.stableID("knowledge-conflict|" + key + "|" + [kept?.hash ?? "deleted", lost.hash].sorted().joined(separator: "|"))
        guard !conflicts.contains(where: { $0.id == id }) else { return }
        let where_ = "\(lost.mac) (\(lost.by.rawValue))"
        let evidence: String
        var content: [String: String]
        switch kind {
        case .skill: content = ["name": lost.name, "description": lost.description, "body": lost.body, "scope": "global"]
        case .memory: content = ["text": lost.text]
        }
        if let kept {
            let keptWhere = "\(kept.mac) (\(kept.by.rawValue))"
            if kind == .skill { content["replaces"] = kept.name } else { content["replaces_id"] = String(key.dropFirst("memory:".count)) }
            let keptText = kind == .skill ? String(kept.body.prefix(1_500)) : kept.text
            if (kept.by == .user) != (lost.by == .user) {
                evidence = L("두 Mac에서 같은 항목이 따로 바뀌었어요. 사용자가 고친 쪽(\(keptWhere))을 적용했고, 이 AI 쪽 내용(\(where_))은 버렸어요. 쓸 만한 부분이 있으면 지금 저장된 것에 합쳐 주세요.",
                             "Both Macs changed this item separately. The user's version (\(keptWhere)) was applied and this AI version (\(where_)) was set aside. Merge anything useful into the saved one.")
            } else {
                evidence = L("충돌 병합: 두 Mac에서 같은 항목이 따로 바뀌어 더 최근 것(\(keptWhere))을 임시로 두었어요. 이 후보(\(where_))와 지금 저장된 버전을 하나로 합쳐 modify해 주세요.\n지금 저장된 버전:\n\(keptText)",
                             "Conflict merge: both Macs changed this item separately; the later one (\(keptWhere)) stays for now. Merge this candidate (\(where_)) and the saved version into one with modify.\nSaved version:\n\(keptText)")
            }
        } else {
            evidence = L("다른 Mac에서 지운 항목을 이 사이 \(where_)에서 고쳤어요. 지운 것은 되살리지 않았어요; 고친 내용이 쓸모 있으면 새로 add해 주세요.",
                         "Another Mac deleted this item while \(where_) changed it. It was not brought back; add the change anew if it is useful.")
        }
        inbox(id, kind, content, evidence, from: mac)
    }

    // Two skills that wanted one name: the one that moved goes to the inbox, for the review to merge them (modify) when they
    // are one skill, or give the moved one a name of its own. Its id comes from the name and both ids, alike on both Macs.
    private mutating func clash(_ name: String, kept: Version, moved: Version, ids: [String], from mac: KnowledgeRemote.Mac) {
        let keptWhere = "\(kept.mac) (\(kept.by.rawValue))", movedWhere = "\(moved.mac) (\(moved.by.rawValue))"
        inbox(KnowledgeSync.stableID("knowledge-name|" + name + "|" + ids.sorted().joined(separator: "|")), .skill,
              ["name": moved.name, "description": moved.description, "body": moved.body, "scope": "global", "replaces": name],
              L("이름 충돌 병합: 두 Mac에서 서로 다른 스킬이 같은 이름 '\(name)'을 쓰게 됐어요. 둘 다 남겨서 '\(name)'(\(keptWhere))은 그대로 두고 이 스킬(\(movedWhere))은 '\(moved.name)'으로 저장했어요. 같은 일을 하는 스킬이면 하나로 합쳐 '\(name)'을 modify하고, 다른 스킬이면 '\(moved.name)'에 맞는 이름을 지어 modify해 주세요.\n'\(name)'의 지금 본문:\n\(String(kept.body.prefix(1_500)))",
                "Name conflict merge: two different skills on two Macs came to use the name '\(name)'. Both were kept: '\(name)' (\(keptWhere)) stays and this skill (\(movedWhere)) was saved as '\(moved.name)'. If they do the same job, merge them into '\(name)' with modify; if not, give '\(moved.name)' a fitting name with modify.\nBody of '\(name)' now:\n\(String(kept.body.prefix(1_500)))"),
              from: mac)
    }

    private mutating func inbox(_ id: UUID, _ kind: KnowledgeCandidate.Kind, _ content: [String: String], _ evidence: String,
                                from mac: KnowledgeRemote.Mac) {
        guard !conflicts.contains(where: { $0.id == id }) else { return }
        let names = [mac.name, L("이 Mac", "this Mac")].joined(separator: " ↔ ")
        conflicts.append(KnowledgeCandidate(id: id, kind: kind, content: content, evidence: evidence, accountID: "sync",
                                            accountName: L("Mac 동기화", "Mac sync") + " (\(names))", chatID: id, turnID: id,
                                            todoID: nil, createdAt: now, state: .pending, origin: "sync"))
    }
}
