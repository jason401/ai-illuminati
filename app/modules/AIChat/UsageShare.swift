import Foundation
import CryptoKit
import AIProjects

// Skill uses shared between Macs (memory review S1). usage.json stays on its Mac (Usage.swift); with "Sync skills &
// memory" on, each Mac also writes a summary of its skill reads to <sync folder>/knowledge/<deviceID>/usage-summary.json,
// and the review Mac adds the other Macs' to its own before it decides which skills went unused and which trials are
// ready: a skill read every day only on the MacBook is not turned off (on every Mac, through sync) because the Mac mini
// never read it. Skills only, global ones by id and project ones under their project's folder name; never facts or notes
// (the user's or Enterprise ones), and names and chats only as short hashes. With sync off, this Mac's uses alone.
struct UsageSummary: Codable, Equatable {
    struct Use: Codable, Equatable {
        var name: String      // sha256 of the skill's name, 12 hex: one made on two Macs before they synced has two ids
        var lastUsed: Date
        var count: Int
        var chats: [String]   // the chats it was read in (usage.json's recentChats), sha256 of the chat id, 12 hex
    }
    var at: Date
    var skills: [String: Use] = [:]                 // global skill id → its uses on that Mac
    var projects: [String: [String: Use]] = [:]     // project folder name (ProjectMemoryStore's) → project skill id → uses
}

// A skill's uses on every Mac that shares them.
struct SharedUse: Equatable {
    var lastUsed: Date
    var count: Int
    var chats: Set<String>
}

enum UsageShare {
    static let fileName = "usage-summary.json"
    // Written when the uses changed and the last write is nearly an hour old (the next pass then still comes within the
    // hour), else once a day: few iCloud writes.
    static let soon: TimeInterval = 3_600 - DeviceSync.interval - 60, refresh: TimeInterval = 86_400
    static let countLimit = 1 << 40   // as UsageLog: more is damage, and a sum over a few Macs never traps

    static func short(_ text: String, _ length: Int = 12) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined().prefix(length).description
    }
    static func chat(_ id: UUID) -> String { short(id.uuidString) }
    static func project(_ key: String) -> String { short(key, 16) }

    // This Mac's uses of `skills`, in whole seconds as the file keeps them (so an unchanged summary reads back equal).
    static func uses(_ skills: [SkillSummary], _ usage: [String: UsageEntry]) -> [String: UsageSummary.Use] {
        var out: [String: UsageSummary.Use] = [:]
        for skill in skills {
            guard let entry = usage[skill.id.uuidString], entry.count > 0 else { continue }
            out[skill.id.uuidString] = UsageSummary.Use(name: short(skill.name), lastUsed: Date(timeIntervalSince1970: entry.lastUsed.timeIntervalSince1970.rounded(.down)),
                                                        count: entry.count, chats: entry.recentChats.map(chat))
        }
        return out
    }

    // `projects`: the projects whose skills may go (not those with an Enterprise audience).
    static func summary(skills: [SkillSummary], usage: [String: UsageEntry], projects: [String], now: Date) -> UsageSummary {
        var summary = UsageSummary(at: now, skills: uses(skills, usage))
        for key in projects {
            let found = uses(ProjectSkillStore.shared.list(key), ProjectMemoryStore.shared.usage(key))
            if !found.isEmpty { summary.projects[project(key)] = found }
        }
        return summary
    }

    // Whether `new` goes out now over the one written before (nil: none yet).
    static func due(_ new: UsageSummary, over old: UsageSummary?, now: Date) -> Bool {
        guard let old else { return true }
        let age = now.timeIntervalSince(old.at)
        if age >= refresh || age < 0 { return true }
        return age >= soon && (old.skills != new.skills || old.projects != new.projects)
    }

    // One store's skills (project nil: the global ones) with their uses here and on the other Macs: the latest use,
    // the counts added, the chats together. Another Mac's global skill is this one by id (KnowledgeSync.keepUsage maps
    // the sync's aliases), never by name: a skill deleted there and made again here under its name is a new one. Project
    // skills never sync, so theirs are matched by name within the same project.
    static func combined(_ skills: [SkillSummary], local: [String: UsageEntry], project: String?,
                         shared: [UsageSummary]) -> [UUID: SharedUse] {
        var out: [UUID: SharedUse] = [:]
        func add(_ id: UUID, _ lastUsed: Date, _ count: Int, _ chats: [String]) {
            var use = out[id] ?? SharedUse(lastUsed: .distantPast, count: 0, chats: [])
            use.lastUsed = max(use.lastUsed, lastUsed)
            use.count += min(max(count, 0), countLimit)
            use.chats.formUnion(chats)
            out[id] = use
        }
        for skill in skills {
            if let entry = local[skill.id.uuidString], entry.count > 0 { add(skill.id, entry.lastUsed, entry.count, entry.recentChats.map(chat)) }
        }
        let byID = Dictionary(skills.map { ($0.id.uuidString, $0.id) }, uniquingKeysWith: { first, _ in first })
        let byName = Dictionary(skills.map { (short($0.name), $0.id) }, uniquingKeysWith: { first, _ in first })
        for summary in shared {
            let uses = project.map { summary.projects[Self.project($0)] ?? [:] } ?? summary.skills
            for (key, use) in uses where use.count > 0 {
                if let id = project == nil ? byID[key] : byID[key] ?? byName[use.name] { add(id, use.lastUsed, use.count, use.chats) }
            }
        }
        return out
    }

    // `local` (a store's usage.json, a project's notes too) with its skills' uses on every Mac, for SkillReview.due and
    // the meeting's "(used n×, last …)" tags.
    static func entries(_ skills: [SkillSummary], local: [String: UsageEntry], project: String?,
                        shared: [UsageSummary]) -> [String: UsageEntry] {
        var out = local
        for (id, use) in combined(skills, local: local, project: project, shared: shared) {
            out[id.uuidString] = UsageEntry(count: use.count, lastUsed: use.lastUsed, recentChats: local[id.uuidString]?.recentChats ?? [])
        }
        return out
    }
}
