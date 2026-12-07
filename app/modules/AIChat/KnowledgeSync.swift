import Foundation
import Combine
import AIAccounts
import AIProjects

// "Sync skills & memory" (연동 1/3): global skills, user memory and the skills' on/off state go to the folder
// DeviceSync uses (iCloud Drive/AI Illuminati Sync by default), on their own switch (DeviceSyncSettings.syncsKnowledge):
//   <folder>/knowledge/host.json                         the Mac that holds the knowledge review meetings: the first
//                                                        one to turn this on, until it is quiet for a week (KnowledgeMerge.swift)
//                                                        or turns sync off (device.json `left`)
//   <folder>/knowledge/<deviceID>/device.json            this Mac's name, when it started syncing and last passed
//   <folder>/knowledge/<deviceID>/candidates.jsonl       its global candidate inbox, for the review Mac
//   <folder>/knowledge/<deviceID>/changes.jsonl          one KnowledgeChange per add, modify, delete (tombstone),
//                                                        enable and disable, with the hash it was made on
//   <folder>/knowledge/<deviceID>/skills/<id>/SKILL.md   each skill as this Mac last wrote it
//   <folder>/knowledge/<deviceID>/state.json             what the lines add up to: a pass writes only the difference
//   <folder>/knowledge/<deviceID>/usage-summary.json     its skill uses, for the review Mac's unused and trial checks (UsageShare.swift)
// Each Mac writes only its own folder (and host.json); it applies the other Macs' lines itself (KnowledgeMerge.swift). Project skills and project memory stay on their Mac (projects differ per Mac).
// Enterprise skills go too (DeviceSync's includeSchool is for chats); facts saved in Enterprise chats (MemoryItem.lock) stay
// on their Mac like those chats: this side reads only the open facts, so it neither writes nor matches the others.
// Without state.json (the first pass) everything goes out once as `add` lines marked `initial`.
// A pass compares the stores with state.json, so changes made while it was off or the app was closed go out too;
// who made a change comes from the skills' history and from MemoryItem/MemoryChange.meeting. Changes in one pass are
// merged (A→B→C is one A→C line; added and deleted before a pass, no line): the folder carries state, not keystrokes.

struct KnowledgeChange: Codable, Equatable {
    enum Kind: String, Codable { case skill, memory, profile }
    enum Op: String, Codable { case add, modify, delete, enable, disable }
    var kind: Kind
    var op: Op
    var id: String          // the skill's or fact's UUID; "profile" for the profile
    var at: Date
    var by: SkillAuthor
    var base: String?       // the hash it was made on (nil: new)
    var hash: String?       // the hash after it (nil: deleted)
    var name: String?       // a skill's name (its text is skills/<id>/SKILL.md)
    var enabled: Bool?      // a skill's on/off after it
    var text: String?       // a fact's or the profile's text after it
    var initial: Bool?      // part of the first full export
    var device: String
    var createdAt: Date?    // a restored fact's original save date
    var lifecycleAt: Double?  // exact timestamp of a delete or a restored add (ISO dates have whole seconds)
    // Optional memory scope (core/work/personal, or "" when cleared); ignored by older Macs, text hash stays unchanged.
    var scope: String?
    var scopeBy: SkillAuthor?
    var scopeAt: Double?
    // A skill's trial mark after it (memory review S2) and when that last changed; nil (an older Mac): left as it is.
    // A promotion or its Undo alone goes as a modify with base == hash, which older Macs take as nothing new.
    var trial: Bool?
    var trialAt: Double?

    var changedAt: Date { lifecycleAt.map(Date.init(timeIntervalSinceReferenceDate:)) ?? at }
    var restoredAt: Date? { op == .add && lifecycleAt != nil ? changedAt : nil }
    var scopeChangedAt: Date { scopeAt.map(Date.init(timeIntervalSinceReferenceDate:)) ?? changedAt }
    var trialChangedAt: Date { trialAt.map(Date.init(timeIntervalSinceReferenceDate:)) ?? changedAt }
}

struct KnowledgeState: Codable, Equatable {
    struct Skill: Codable, Equatable {
        var name: String; var hash: String; var enabled: Bool; var trial: Bool?
        var trialLockedAt: Date?   // what lock has already been sent
    }
    var skills: [String: Skill] = [:]
    var memory: [String: String] = [:]   // fact id → text hash
    var memoryScopes: [String: String]?  // fact id → scope raw value (or "" when user-cleared); omitted when empty
    var profile: String?                 // nil: no profile
    var memoryRecovered: Double?         // the unreadable memory.json kept aside that the facts were last taken over from
}

struct KnowledgeHost: Codable, Equatable {
    var device: String
    var name: String
    var since: Date
}

final class KnowledgeSync {
    static let shared = KnowledgeSync(sync: DeviceSync.shared)

    // Where a pass writes, worked out on the main thread (DeviceSync's settings live there); nil: off or no folder.
    struct Target { var folder: URL; var name: String }

    let deviceID: String
    private let sync: DeviceSync
    let skills: SkillStore
    let memory: () -> MemoryData?   // nil: memory.json could not be read (not the same as empty)
    let updateMemory: ((inout MemoryData) -> Void) -> Bool
    let recovered: () -> Date?      // when an unreadable memory.json was last kept aside (MemoryStore.recoveredAt)
    let candidates: KnowledgeCandidates
    let local: URL                  // this Mac's own record of what it read (KnowledgeMerge.swift)
    // The global inbox candidates proposed here that may go to the other Macs (set by the app: chat there, not Enterprise).
    var shareable: () -> Set<UUID> = { [] }
    let io = DispatchQueue(label: "knowledge-sync")
    private var subscriptions: [AnyCancellable] = []
    private var timer: Timer?
    private var activation: NSObjectProtocol?
    private var scheduled: DispatchWorkItem?
    private let lock = NSLock()
    private var allowed = false   // the switch as the io queue sees it: turned off, a pass already queued writes nothing
    private var hostCache: String?   // the review Mac as the last pass found it
    private var syncing: URL?        // the sync folder while sync is on (main thread): left, host.json goes
    private var othersUsage: [String: UsageSummary] = [:]   // the other Macs' usage summaries as the last read found them
    private var usageFolder: URL?          // the sync folder they were read in
    private var usageUnknown = false       // one there but never read yet (not downloaded)
    static let delay: TimeInterval = 3   // several changes in a row become one pass
    static let retry: TimeInterval = 60  // iCloud Drive away or a write failed: try again

    init(sync: DeviceSync, skills: SkillStore = .shared, memory: @escaping () -> MemoryData? = { MemoryStore.shared.readableSnapshot?.open },
         updateMemory: @escaping ((inout MemoryData) -> Void) -> Bool = { MemoryStore.shared.update($0) },
         recovered: @escaping () -> Date? = { MemoryStore.shared.recoveredAt },
         candidates: KnowledgeCandidates = .shared, local: URL = URL(fileURLWithPath: AccountStore.supportDir)) {
        self.sync = sync
        self.deviceID = sync.deviceID
        self.skills = skills
        self.memory = memory
        self.updateMemory = updateMemory
        self.recovered = recovered
        self.candidates = candidates
        self.local = local
    }

    static func folder(_ sync: URL) -> URL { sync.appendingPathComponent("knowledge") }
    static func hostFile(_ sync: URL) -> URL { folder(sync).appendingPathComponent("host.json") }
    func myFolder(_ sync: URL) -> URL { Self.folder(sync).appendingPathComponent(deviceID) }

    var target: Target? {
        guard sync.settings.syncsKnowledge, sync.folderAvailable else { return nil }
        return Target(folder: sync.folder, name: sync.deviceName)
    }

    // The app only (DeviceSync.start): a pass after skill, memory or settings changes, at DeviceSync's scan interval and
    // when the app comes forward (the other Macs' changes come in then); only the review Mac holds the reviews.
    func start(discussion: Discussion) {
        guard subscriptions.isEmpty else { return }
        shareable = { [weak discussion] in
            guard let discussion else { return [] }
            return Set(KnowledgeReviewLink.eligible(discussion).filter { !$0.inProject && $0.row.origin == nil }.map(\.row.id))
        }
        KnowledgeReviewLink.isReviewHost = { [weak self] in self?.isReviewHost ?? true }
        KnowledgeReviewLink.takesSynced = { [weak self] in self?.sync.settings.syncsKnowledge ?? true }
        KnowledgeReviewLink.sharedUsage = { [weak self] in
            guard let self else { return [] }
            return self.sharedUsage()
        }
        let ticker = Timer(timeInterval: DeviceSync.interval, repeats: true) { [weak self] _ in self?.wake() }
        ticker.tolerance = 30
        RunLoop.main.add(ticker, forMode: .common)
        timer = ticker
        activation = NotificationCenter.default.addObserver(forName: Notification.Name("NSApplicationDidBecomeActiveNotification"), object: nil, queue: .main) { [weak self] _ in
            self?.wake()
        }
        subscriptions = [
            skills.$revision.dropFirst().sink { [weak self] _ in self?.schedule() },
            MemoryStore.shared.$data.dropFirst().sink { [weak self] _ in self?.schedule() },
            sync.$settings.sink { [weak self] settings in
                if !settings.syncsKnowledge { self?.allow(false) }   // at once, before a queued pass runs
                DispatchQueue.main.async { self?.follow() }          // after didSet
            },
        ]
    }

    // This Mac holds the knowledge reviews: always with sync off; with it on, while host.json names it (or nobody yet).
    // Not known before the first pass: no review until then.
    var isReviewHost: Bool {
        guard sync.settings.syncsKnowledge else { return true }
        lock.lock(); defer { lock.unlock() }
        return hostCache == deviceID
    }

    // The other Macs' skill uses for the review (main thread); none with sync off: then this Mac's alone decide. nil: one
    // is there but not downloaded yet, so a skill may look unused only for lack of it.
    func sharedUsage() -> [UsageSummary]? {
        guard sync.settings.syncsKnowledge else { return [] }
        lock.lock(); defer { lock.unlock() }
        return usageUnknown ? nil : othersUsage.keys.sorted().compactMap { othersUsage[$0] }
    }

    // What a read of `folder` found (io queue): a Mac's summary not downloaded yet stays as the last read there found it.
    // Global skills under this Mac's id: one made on both Macs before they synced is one skill here (the cursor's alias).
    func keepUsage(_ found: [String: UsageSummary], pending: Set<String>, folder: URL, now: Date) {
        var cursor = loadCursor()
        let alias = cursor.alias
        let oldClamped = cursor.usageClamped ?? [:]
        var nextClamped: [String: Date] = [:]
        for (k, v) in oldClamped where pending.contains(where: { k.hasPrefix($0 + "|") }) { nextClamped[k] = v }
        var kept: [String: UsageSummary] = [:]
        for (mac, rawSummary) in found {
            var summary = rawSummary
            summary.skills = Dictionary(summary.skills.map { key, use in
                var use = use
                if use.lastUsed > now {
                    let stampKey = "\(mac)|\(key)|\(Int(use.lastUsed.timeIntervalSince1970))"
                    let seen = oldClamped[stampKey].map { min($0, now) } ?? now
                    nextClamped[stampKey] = seen
                    use.lastUsed = seen
                }
                return (alias["skill:" + key].map { String($0.dropFirst("skill:".count)) } ?? key, use)
            }, uniquingKeysWith: { a, b in a.lastUsed >= b.lastUsed ? a : b })
            kept[mac] = summary
        }
        if nextClamped != oldClamped {
            cursor.usageClamped = nextClamped.isEmpty ? nil : nextClamped
            saveCursor(cursor)
        }
        lock.lock(); defer { lock.unlock() }
        let before = usageFolder == folder ? othersUsage : [:]
        for mac in pending { kept[mac] = before[mac] }
        othersUsage = kept
        usageFolder = folder
        usageUnknown = pending.contains { kept[$0] == nil }
    }

    private func follow() { leaveIfMoved(); schedule() }

    // Sync turned off here or moved to another folder (main thread): the folder left behind gets its host.json back (io,
    // after a pass already running there).
    func leaveIfMoved(now: Date = Date()) {
        let folder = sync.settings.syncsKnowledge ? sync.folder : nil
        if let left = syncing, left != folder { io.async { self.releaseHost(left, now: now) } }
        syncing = folder
    }

    private func wake() { if sync.settings.syncsKnowledge, scheduled == nil { schedule() } }

    private func allow(_ on: Bool) { lock.lock(); allowed = on; lock.unlock() }
    private var isAllowed: Bool { lock.lock(); defer { lock.unlock() }; return allowed }

    private func schedule(after delay: TimeInterval = KnowledgeSync.delay) {
        scheduled?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.scheduled = nil
            guard let target = self.target else { return self.retryLater() }   // on but no folder: iCloud Drive may come back
            self.allow(true)
            // Read the folder (io), apply the other Macs' changes (main: the stores and the inbox live there), write this Mac's.
            self.io.async {
                let remote = self.read(target, now: Date())
                DispatchQueue.main.async {
                    // Still this folder: one left meanwhile has its host.json let go, and this read must not claim it again.
                    guard self.target?.folder == target.folder, self.isAllowed else { return }
                    let merged = self.merge(remote, now: Date())
                    let memory = self.memory(), recovered = self.recovered()   // read now, while it is on
                    let usage = self.usageSummary(now: Date())
                    self.io.async {
                        if self.pass(target, memory: memory, recovered: recovered, remote: remote, shared: merged.shared,
                                     mergedScopes: merged.scopes, usage: usage) == nil { DispatchQueue.main.async { self.retryLater() } }
                    }
                }
            }
        }
        scheduled = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    // Main thread: only while it is on, and never in place of a pass already waiting.
    private func retryLater() {
        guard sync.settings.syncsKnowledge, scheduled == nil else { return }
        schedule(after: Self.retry)
    }

    // One pass now (tests; the app goes through schedule): the number of lines written, nil when off or not all written.
    @discardableResult
    func syncNow(now: Date = Date()) -> Int? {
        guard let target else { return nil }
        allow(true)
        let remote = io.sync { read(target, now: now) }
        let merged = merge(remote, now: now)
        let memory = self.memory(), recovered = self.recovered()
        let usage = usageSummary(now: now)
        return io.sync { pass(target, memory: memory, recovered: recovered, remote: remote, shared: merged.shared, mergedScopes: merged.scopes, usage: usage, now: now) }
    }

    func usageSummary(now: Date) -> UsageSummary {
        UsageSummary(at: now, skills: UsageShare.uses(skills.list(), skills.usage()))
    }

    // This Mac's skill uses for the review Mac: when UsageShare says it is due, never over one not downloaded yet.
    private func shareUsage(_ summary: UsageSummary, to mine: URL, now: Date) {
        let file = mine.appendingPathComponent(UsageShare.fileName)
        let old = Self.fetch(file)
        guard old.presence != .pending else { return }
        var summary = summary
        summary.at = now
        let was = old.data.flatMap { try? Self.decoder().decode(UsageSummary.self, from: $0) }
        guard UsageShare.due(summary, over: was, now: now), let data = try? Self.encoder().encode(summary) else { return }
        try? data.write(to: file, options: .atomic)
    }

    @discardableResult
    private func pass(_ target: Target, memory data: MemoryData?, recovered: Date? = nil, remote: KnowledgeRemote, shared: [KnowledgeCandidate]?,
                      mergedScopes: [String: String] = [:], usage: UsageSummary? = nil, now: Date = Date()) -> Int? {
        guard isAllowed else { return nil }
        let fm = FileManager.default
        let mine = myFolder(target.folder)
        // This Mac's own files not downloaded yet (state.json and changes.jsonl again: they may have gone since `read`):
        // writing now would start its history and state over (KnowledgeMerge.swift). The review Mac host.json names still
        // counts, with no claim or takeover (those write), so not this Mac on a takeover.
        let stateFile = mine.appendingPathComponent("state.json")
        let stateData = Self.fetch(stateFile)
        guard !remote.myPending, stateData.presence != .pending, Self.presence(mine.appendingPathComponent("changes.jsonl")) != .pending else {
            if remote.hostKnown { lock.lock(); hostCache = remote.takeOver ? nil : remote.host; lock.unlock() }
            return nil
        }
        do { try fm.createDirectory(at: mine.appendingPathComponent("skills"), withIntermediateDirectories: true) } catch { return nil }
        // A host file not downloaded yet: no claim, no takeover, and the review Mac stays as the last pass found it.
        if remote.hostKnown {
            if remote.takeOver, let quiet = remote.quiet { takeOver(target, from: quiet, now: now) } else if remote.host == nil { claimHost(target, now: now) }
            // A takeover holds only once host.json says so: else the old review Mac, back, would hold reviews too.
            let host = remote.takeOver ? (Self.host(target.folder)?.device == deviceID ? deviceID : nil) : remote.host ?? Self.host(target.folder)?.device
            lock.lock(); hostCache = host; lock.unlock()
        }
        heartbeat(mine, name: target.name, info: remote.myInfo, now: now)
        if let usage { shareUsage(usage, to: mine, now: now) }
        if let shared { share(shared, to: mine, was: remote.myCandidates) }
        let old = stateData.data.flatMap { try? Self.decoder().decode(KnowledgeState.self, from: $0) }
        let initial: Bool? = old == nil ? true : nil
        let was = old ?? KnowledgeState()
        var state = KnowledgeState()
        var lines: [KnowledgeChange] = []
        func line(_ kind: KnowledgeChange.Kind, _ op: KnowledgeChange.Op, _ id: String, at: Date, by: SkillAuthor, base: String?,
                  hash: String?, name: String? = nil, enabled: Bool? = nil, text: String? = nil, createdAt: Date? = nil,
                  lifecycleAt: Date? = nil, scope: String? = nil, scopeBy: SkillAuthor? = nil, scopeAt: Date? = nil,
                  trial: (value: Bool, at: Date)? = nil) {
            lines.append(KnowledgeChange(kind: kind, op: op, id: id, at: at, by: by, base: base, hash: hash, name: name,
                                         enabled: enabled, text: text, initial: initial, device: deviceID, createdAt: createdAt,
                                         lifecycleAt: lifecycleAt?.timeIntervalSinceReferenceDate,
                                         scope: scope, scopeBy: scopeBy, scopeAt: scopeAt?.timeIntervalSinceReferenceDate,
                                         trial: trial?.value, trialAt: trial?.at.timeIntervalSinceReferenceDate))
        }
        var exportedRestores: [KnowledgeChange.Kind: [String: Date]] = [:]
        for row in remote.mine {
            guard let at = row.restoredAt else { continue }
            exportedRestores[row.kind, default: [:]][row.id] = max(exportedRestores[row.kind]?[row.id] ?? .distantPast, at)
        }
        func newRestore(_ kind: KnowledgeChange.Kind, _ id: String, _ at: Date) -> Bool {
            at > (exportedRestores[kind]?[id] ?? .distantPast)
        }
        func skillFolder(_ id: String) -> URL { mine.appendingPathComponent("skills").appendingPathComponent(id) }
        var incomplete = false

        // Skills: the file first, so a line never names a SKILL.md that is not there.
        let history = skills.history(), listed = skills.list()
        let skillRestores = Self.skillRestores(history)
        let renamed = loadCursor().renamed ?? [:]   // saved from another Mac's version under another name (KnowledgeMerge.swift)
        for summary in listed {
            // One that cannot be read now stays as it was written, not a delete.
            let id = summary.id.uuidString
            guard let detail = skills.read(summary.name) else { state.skills[id] = was.skills[id]; continue }
            let text = detail.document.render()
            let current = KnowledgeState.Skill(name: summary.name, hash: SkillDocument.hash(text), enabled: detail.record.enabled,
                                               trial: detail.record.isTrial, trialLockedAt: detail.record.trialLockedAt)
            let mark = Self.trialChange(detail.record, history)
            // Older locks did not record when the user ended the trial.
            let legacyLock = detail.record.userLocked && detail.record.trialLockedAt == nil
            let trial = (value: detail.record.isTrial, at: legacyLock ? now : mark.at)
            let before = was.skills[id]
            let file = skillFolder(id).appendingPathComponent("SKILL.md")
            if before?.hash != current.hash || Self.presence(file) == .missing {
                do {
                    try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try Data(text.utf8).write(to: file, options: .atomic)
                } catch { if let before { state.skills[id] = before }; incomplete = true; continue }
            }
            state.skills[id] = current
            if let restored = skillRestores[id], before == nil || newRestore(.skill, id, restored) {
                let (by, _) = Self.author(summary, detail.record, history, toggle: false)
                line(.skill, .add, id, at: restored, by: by, base: nil, hash: current.hash, name: current.name, enabled: current.enabled,
                     lifecycleAt: restored, trial: trial)
            } else if before?.hash != current.hash {
                let (by, at) = Self.author(summary, detail.record, history, toggle: false)
                line(.skill, before == nil ? .add : .modify, id, at: at, by: by, base: renamed[id] ?? before?.hash, hash: current.hash,
                     name: current.name, enabled: current.enabled, trial: trial)
            } else if let before, before.trialLockedAt != current.trialLockedAt
                || (before.trial.map { $0 != current.trial } ?? (mark.changed || !detail.record.isTrial)) {
                // Only the trial mark changed (promoted, or its Undo). A state.json from before the mark: once, when the
                // history says it changed or it is regular (a regular skill another Mac took in as a trial before this
                // line existed becomes regular there: a tie goes to regular). The text's author and time as usual, so the
                // line never passes for a new text.
                let (by, at) = Self.author(summary, detail.record, history, toggle: false)
                line(.skill, .modify, id, at: at, by: by, base: before.hash, hash: current.hash, name: current.name,
                     enabled: current.enabled, trial: trial)
            }
            if let before, before.enabled != current.enabled {
                let (by, at) = Self.author(summary, detail.record, history, toggle: true)
                line(.skill, current.enabled ? .enable : .disable, id, at: at, by: by, base: current.hash, hash: current.hash, name: current.name, enabled: current.enabled)
            }
        }
        let tombstones = skills.tombstones()
        for (id, before) in was.skills.sorted(by: { $0.key < $1.key }) where state.skills[id] == nil {
            // An unreadable skills.json lists nothing: without a tombstone, an empty list is not taken as every skill deleted.
            guard !listed.isEmpty || tombstones.contains(where: { $0.id.uuidString == id }) else { state.skills[id] = before; continue }
            let deleted = history.last { entry in entry.items.contains { $0.after == nil && $0.before?.record.id.uuidString == id } }
            let tombstone = tombstones.last { $0.id.uuidString == id }
            let at = tombstone?.deletedAt ?? deleted?.at ?? now
            line(.skill, .delete, id, at: at, by: deleted?.by ?? .user, base: before.hash, hash: nil, name: before.name,
                 lifecycleAt: tombstone?.changeAt ?? deleted?.changeAt ?? now)
            try? fm.removeItem(at: skillFolder(id))
        }

        // Memory: the profile and each fact. A fact without `meeting` is the user's, typed or asked for (Memory.swift).
        // An unreadable memory.json stays as it was written, not every fact deleted. Saved over once kept aside
        // (MemoryStore.update), the facts and profile gone with it were never read here: this Mac stops listing them, with
        // no tombstone, so the other Macs keep theirs.
        let recoveredMark = recovered?.timeIntervalSinceReferenceDate
        let unread = data != nil && recoveredMark.map { $0 > (was.memoryRecovered ?? -.infinity) } == true
        state.memoryRecovered = data == nil ? was.memoryRecovered : [recoveredMark, was.memoryRecovered].compactMap { $0 }.max()
        if let data {
            let profile = data.profile.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : data.profile
            state.profile = profile.map { SkillDocument.hash($0) }
            if state.profile != was.profile && !(unread && profile == nil) {
                line(.profile, profile == nil ? .delete : was.profile == nil ? .add : .modify, "profile", at: now, by: .user,
                     base: was.profile, hash: state.profile, text: profile)
            }
            var scopes: [String: String] = [:]
            for item in data.items {
                let id = item.id.uuidString, hash = SkillDocument.hash(item.text)
                state.memory[id] = hash
                let before = was.memory[id]
                let beforeScope = was.memoryScopes?[id]
                let scopeToken: String? = item.scope?.rawValue ?? (item.scopeByUser == true ? "" : nil)
                if let scopeToken { scopes[id] = scopeToken }
                let scopeChanged = beforeScope != scopeToken
                let outScope: String? = scopeToken ?? (beforeScope != nil ? "" : nil)
                let outScopeBy: SkillAuthor?
                if outScope == nil {
                    outScopeBy = nil
                } else if item.scopeByUser == true {
                    outScopeBy = .user
                } else if scopeToken == nil || item.scopeMeeting != nil || item.meeting != nil {
                    outScopeBy = .meeting
                } else {
                    outScopeBy = .ai
                }
                let outScopeAt: Date? = outScope == nil ? nil : (scopeToken == nil ? (item.scopeAt ?? now) : (item.scopeAt ?? item.createdAt))
                if let restored = item.restoredAt, before == nil || newRestore(.memory, id, restored) {
                    line(.memory, .add, id, at: restored, by: item.meeting == nil ? .user : .meeting, base: nil, hash: hash, text: item.text,
                         createdAt: item.createdAt, lifecycleAt: restored, scope: outScope, scopeBy: outScopeBy, scopeAt: outScopeAt)
                    continue
                }
                guard let before else {
                    line(.memory, .add, id, at: item.createdAt, by: item.meeting == nil ? .user : .meeting, base: nil, hash: hash, text: item.text,
                         scope: outScope, scopeBy: outScopeBy, scopeAt: outScopeAt)
                    continue
                }
                // A scope-only change just received from another Mac updates state.memoryScopes without echoing another line.
                let scopeEcho = before == hash && mergedScopes[id] == (scopeToken ?? "")
                guard before != hash || (scopeChanged && !scopeEcho) else { continue }
                if before != hash {
                    let change = data.history.last { $0.old.id == item.id && $0.new == item.text && $0.old.text != item.text }
                    line(.memory, .modify, id, at: change?.at ?? now, by: change?.meeting == nil ? .user : .meeting, base: before, hash: hash,
                         text: item.text, scope: outScope, scopeBy: outScopeBy, scopeAt: outScopeAt)
                } else {
                    // Scope-only change: base == hash keeps text-hash history untouched and lets older Macs skip it cleanly.
                    let textChange = data.history.last { $0.old.id == item.id && $0.new == item.text && $0.old.text != item.text }
                    line(.memory, .modify, id, at: textChange?.at ?? item.createdAt, by: item.meeting == nil ? .user : .meeting,
                         base: before, hash: hash, text: item.text, scope: outScope, scopeBy: outScopeBy, scopeAt: outScopeAt)
                }
            }
            state.memoryScopes = scopes.isEmpty ? nil : scopes
            for (id, before) in was.memory.sorted(by: { $0.key < $1.key }) where state.memory[id] == nil && !unread {
                let change = data.history.last { $0.old.id.uuidString == id && $0.new == nil }
                let at = change?.at ?? now
                line(.memory, .delete, id, at: at, by: change?.meeting == nil ? .user : .meeting, base: before, hash: nil, lifecycleAt: at)
            }
        } else { state.memory = was.memory; state.memoryScopes = was.memoryScopes; state.profile = was.profile }

        // The lines, then the state they add up to: a pass cut short repeats its lines rather than losing them.
        guard isAllowed else { return nil }
        if !lines.isEmpty {
            let encoder = Self.encoder(); encoder.outputFormatting = [.sortedKeys]
            var chunk = Data()
            for change in lines { guard let row = try? encoder.encode(change) else { continue }; chunk.append(row); chunk.append(10) }
            guard Self.append(chunk, to: mine.appendingPathComponent("changes.jsonl")) else { return nil }
        }
        if old == nil || state != was {
            guard let encoded = try? Self.encoder().encode(state), (try? encoded.write(to: stateFile, options: .atomic)) != nil else { return nil }
        }
        // A renamed skill's line is out: later lines go on the hashes as usual. Not out yet (not readable, its SKILL.md not
        // written, a new one too): kept. Deleted: gone.
        if !renamed.isEmpty {
            var cursor = loadCursor()
            let out = Set(lines.filter { $0.kind == .skill && ($0.op == .add || $0.op == .modify) }.map(\.id))
            let left = (cursor.renamed ?? [:]).filter { id, _ in !out.contains(id) && listed.contains { $0.id.uuidString == id } }
            cursor.renamed = left.isEmpty ? nil : left
            saveCursor(cursor)
        }
        return incomplete ? nil : lines.count
    }

    static func skillRestores(_ history: [SkillHistoryEntry]) -> [String: Date] {
        var result: [String: Date] = [:]
        for entry in history where entry.action == .undo {
            for item in entry.items where item.before == nil {
                if let id = item.after?.record.id.uuidString { result[id] = entry.changeAt }
            }
        }
        return result
    }

    // Who made the skill's text (or its on/off) as it is now: the latest history line that changed that, so an AI's
    // edit stays the AI's when the user then turns the skill off. An edit outside the app is the user's.
    static func author(_ summary: SkillSummary, _ record: SkillRecord, _ history: [SkillHistoryEntry], toggle: Bool) -> (SkillAuthor, Date) {
        if summary.externallyModified && !toggle { return (.user, record.updatedAt) }
        let latest = history.last { entry in entry.items.contains { item in
            guard let after = item.after?.record, after.id == record.id else { return false }
            let before = item.before?.record
            return toggle ? before?.enabled != after.enabled : before?.contentHash != after.contentHash || before?.name != after.name
        } }
        return latest.map { ($0.by, $0.at) } ?? (record.createdBy, record.updatedAt)
    }

    // When the skill's trial mark last changed (its add, a promotion, the user's save, an Undo), the time the other Macs weigh
    // it by; `changed`: by more than its add; `user`: regular since the user's own add or save (never an Undo), also one
    // that found it regular already: the user's skill now.
    static func trialChange(_ record: SkillRecord, _ history: [SkillHistoryEntry]) -> (at: Date, changed: Bool, user: Bool) {
        if let locked = record.trialLockedAt { return (locked, true, true) }
        for entry in history.reversed() {
            for item in entry.items {
                guard let after = item.after?.record, after.id == record.id else { continue }
                let user = entry.by == .user && (entry.action == .add || entry.action == .update) && !after.trial
                guard let before = item.before?.record else { return (entry.changeAt, false, user) }
                if before.trial != after.trial || user {
                    return (entry.changeAt, before.trial != after.trial, user)
                }
            }
        }
        return (record.updatedAt, false, record.createdBy == .user && !record.trial)
    }

    // The first Mac to turn this on holds the review meetings; a host.json already there stays as it is.
    private func claimHost(_ target: Target, now: Date) {
        let file = Self.hostFile(target.folder)
        guard Self.presence(file) == .missing,
              let data = try? Self.encoder().encode(KnowledgeHost(device: deviceID, name: target.name, since: now)) else { return }
        try? data.write(to: file, options: .withoutOverwriting)
    }

    // The review Mac went quiet: this Mac, next in line, holds the reviews from now on. Read again right before: since the
    // pass read, the review Mac may have passed or another Mac taken over, and this write would undo that.
    private func takeOver(_ target: Target, from quiet: KnowledgeHost, now: Date) {
        let root = Self.folder(target.folder)
        guard let claims = Self.claims(root), Self.claimed(claims) == quiet,
              Self.wentQuiet(Self.fetch(root.appendingPathComponent(quiet.device).appendingPathComponent("device.json")).data.flatMap(Self.device),
                             quiet, now: now),
              let data = try? Self.encoder().encode(KnowledgeHost(device: deviceID, name: target.name, since: now)) else { return }
        try? data.write(to: Self.hostFile(target.folder), options: .atomic)
    }

    // This Mac leaves the sync folder: as the review Mac it lets host.json go, and the next Mac to pass there claims the
    // reviews. Its own folder stays (turning sync off leaves the files), so without this the others would wait a week of
    // its old device.json. A host file not downloaded yet (it may name another Mac by now) or not removed is left, so
    // device.json says `left` too: proof enough for the next Mac to take over.
    func releaseHost(_ folder: URL, now: Date = Date()) {
        let fm = FileManager.default
        let infoFile = myFolder(folder).appendingPathComponent("device.json")
        if var info = Self.fetch(infoFile).data.flatMap(Self.device), info.left == nil {
            info.left = now
            if let data = try? Self.encoder().encode(info) { try? data.write(to: infoFile, options: .atomic) }
        }
        for file in (try? fm.contentsOfDirectory(at: Self.folder(folder), includingPropertiesForKeys: nil)) ?? []
        where file.lastPathComponent.hasPrefix("host") && file.pathExtension == "json" {
            guard Self.fetch(file).data.flatMap({ try? Self.decoder().decode(KnowledgeHost.self, from: $0) })?.device == deviceID else { continue }
            try? fm.removeItem(at: file)
        }
        lock.lock(); hostCache = nil; lock.unlock()
    }

    // device.json: when this Mac last passed (hourly at most, so iCloud Drive is not kept busy), and since when it syncs.
    private func heartbeat(_ mine: URL, name: String, info: KnowledgeDevice?, now: Date) {
        if let info, info.name == name, info.left == nil, now.timeIntervalSince(info.at) < Self.heartbeat, info.at <= now { return }
        let next = KnowledgeDevice(name: name, since: info?.since ?? now, at: now)
        if let data = try? Self.encoder().encode(next) { try? data.write(to: mine.appendingPathComponent("device.json"), options: .atomic) }
    }

    // candidates.jsonl: this Mac's global inbox rows the other Macs see, written only when it changed.
    private func share(_ rows: [KnowledgeCandidate], to mine: URL, was: Data?) {
        let encoder = Self.encoder(); encoder.outputFormatting = [.sortedKeys]
        var data = Data()
        for row in rows { guard let line = try? encoder.encode(row) else { continue }; data.append(line); data.append(10) }
        guard data != was ?? Data() else { return }
        try? data.write(to: mine.appendingPathComponent("candidates.jsonl"), options: .atomic)
    }

    static func host(_ sync: URL) -> KnowledgeHost? {
        fetch(hostFile(sync)).data.flatMap { try? decoder().decode(KnowledgeHost.self, from: $0) }
    }

    // A last line cut short by an earlier write is ended first, so the next line is not glued onto it.
    static func append(_ chunk: Data, to file: URL) -> Bool {
        if !FileManager.default.fileExists(atPath: file.path) { return (try? chunk.write(to: file, options: .atomic)) != nil }
        guard let handle = try? FileHandle(forUpdating: file) else { return false }
        defer { try? handle.close() }
        do {
            let end = try handle.seekToEnd()
            var chunk = chunk
            if end > 0 {
                try handle.seek(toOffset: end - 1)
                if try handle.read(upToCount: 1) != Data([10]) { chunk.insert(10, at: 0) }
                try handle.seekToEnd()
            }
            try handle.write(contentsOf: chunk); return true
        } catch { return false }
    }

    static func encoder() -> JSONEncoder { DeviceSync.encoder() }
    static func decoder() -> JSONDecoder { DeviceSync.decoder() }
}
