import Foundation
import AILocalization
import AIProjects

// 회의 3/3: a knowledge review's change to a 🔒 skill or to a fact the user made is never applied by the meeting
// (KnowledgeReview.apply keeps it `waiting` with its before and after). Each one is an Inbox item (Mac panel and the
// iPhone page) with the meeting's reason and a diff: [Apply] saves it by the meeting against the content the meeting saw
// (the skill stays 🔒, the fact stays the user's, history records it under the review's batch so its Undo takes it back
// too); [Reject] drops it. A skill or fact changed since is not applied: the item closes.
struct KnowledgeProposal: Codable, Equatable {
    struct ScopeChange: Codable, Equatable {
        var fact: UUID
        var text: String
        var scope: MemoryScope
        var reason: String? = nil
    }
    var name: String? = nil, description: String? = nil, body: String? = nil   // skill: what the meeting would save
    var text: String? = nil                                                    // memory: the fact's new text
    var oldName: String? = nil, oldDescription: String? = nil, oldBody: String? = nil
    var oldText: String? = nil
    var hash: String? = nil   // the skill's content hash when the meeting decided
    var scope: MemoryScope? = nil          // memory modify: optional new scope
    var oldScope: MemoryScope? = nil       // memory modify: scope when the meeting decided
    var scopes: [ScopeChange]? = nil       // batch classification of unclassified facts (1 Inbox item)
}

struct KnowledgeDiffLine: Equatable {
    enum Kind { case same, removed, added }
    let kind: Kind
    let text: String
    var marked: String { (kind == .removed ? "- " : kind == .added ? "+ " : "  ") + text }
}

struct KnowledgeApproval: Identifiable, Equatable {
    let review: UUID
    let at: Date
    let outcome: KnowledgeReviewRecord.Outcome
    var held = false   // no meeting saw it: a candidate from a turn that read outside writing (KnowledgeReview.holdTainted)
    var id: UUID { outcome.candidate }
    var isClassification: Bool { outcome.proposal?.scopes != nil }
    var isSkill: Bool { outcome.proposal?.text == nil && outcome.proposal?.scopes == nil }

    var title: String {
        if let scopes = outcome.proposal?.scopes {
            return L("기억 분류 (\(scopes.count)개)", "Memory categories (\(scopes.count))")
        }
        return isSkill ? L("🔒 스킬 \(outcome.skill ?? outcome.proposal?.oldName ?? "")", "🔒 Skill \(outcome.skill ?? outcome.proposal?.oldName ?? "")")
            : L("내 기억", "My memory")
    }
    var reason: String {
        let why = outcome.decision.reason?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if held { return L("비서 후보 · ", "Assistant candidate · ") + why }
        return L("회의 제안 · ", "Review suggests · ") + (why.isEmpty ? L("바꾸기", "a change") : why)
    }
    var diff: [KnowledgeDiffLine] {
        guard let p = outcome.proposal else { return [] }
        if let scopes = p.scopes {
            return scopes.map { KnowledgeDiffLine(kind: .added, text: "[\($0.scope.title)] \($0.text)") }
        }
        if !isSkill { return p.oldText == nil ? [.init(kind: .added, text: p.text ?? "")] : KnowledgeApproval.diff(p.oldText ?? "", p.text ?? "") }
        func page(_ name: String?, _ description: String?, _ body: String?) -> String {
            [name ?? "", description ?? "", "", body ?? ""].joined(separator: "\n")
        }
        return KnowledgeApproval.diff(page(p.oldName, p.oldDescription, p.oldBody), page(p.name, p.description, p.body))
    }

    // Line diff (Swift's Myers difference): unchanged lines once, removed before added.
    static func diff(_ old: String, _ new: String) -> [KnowledgeDiffLine] {
        let a = old.components(separatedBy: "\n"), b = new.components(separatedBy: "\n")
        let changes = b.difference(from: a)
        var removed = Set<Int>(), added = Set<Int>()
        for change in changes {
            switch change {
            case .remove(let offset, _, _): removed.insert(offset)
            case .insert(let offset, _, _): added.insert(offset)
            }
        }
        var out: [KnowledgeDiffLine] = [], i = 0, j = 0
        while i < a.count || j < b.count {
            if i < a.count, removed.contains(i) { out.append(.init(kind: .removed, text: a[i])); i += 1 }
            else if j < b.count, added.contains(j) { out.append(.init(kind: .added, text: b[j])); j += 1 }
            else if i < a.count, j < b.count { out.append(.init(kind: .same, text: a[i])); i += 1; j += 1 }
            else { break }
        }
        return out
    }

    // Only the changed lines and one line around each, for the closed item.
    static func short(_ lines: [KnowledgeDiffLine]) -> [KnowledgeDiffLine] {
        let near = Set(lines.indices.filter { lines[$0].kind != .same }.flatMap { [$0 - 1, $0, $0 + 1] })
        return lines.indices.filter { near.contains($0) }.map { lines[$0] }
    }

    enum Decision: Equatable { case applied, rejected, changed, failed(String) }

    // Still waiting for the user's answer, with the before and after it is shown and applied with.
    static func awaits(_ outcome: KnowledgeReviewRecord.Outcome) -> Bool {
        outcome.result == .waiting && outcome.decidedAt == nil && outcome.proposal != nil
    }

    // The user's answer (main thread): Apply or Reject one waiting change. `.changed`: the skill or fact is no longer as
    // the meeting saw it, so nothing is applied and the item closes. `.failed`: nothing changed, the item stays.
    // An Apply whose change was saved but whose record was not is finished by the next Apply (found by the review's
    // batch in the skill or memory history) instead of being taken for a change made since.
    static func decide(_ candidate: UUID, apply: Bool, now: Date = Date()) -> Decision {
        precondition(Thread.isMainThread)
        var records = KnowledgeReview.records()
        // The waiting decision itself: an older review may have refused the same candidate, which then stayed pending.
        guard let i = records.lastIndex(where: { $0.undoneAt == nil && $0.outcomes.contains { $0.candidate == candidate && awaits($0) } }),
              let j = records[i].outcomes.firstIndex(where: { $0.candidate == candidate && awaits($0) }),
              let proposal = records[i].outcomes[j].proposal
        else { return .failed(L("이미 처리된 항목이에요.", "This was already decided.")) }
        let review = records[i].id
        var outcome = records[i].outcomes[j]
        func close(_ result: KnowledgeReviewRecord.Result, _ decision: Decision, why: String? = nil) -> Decision {
            outcome.result = result; outcome.decidedAt = now
            if let why { outcome.reason = why }
            records[i].outcomes[j] = outcome
            let state: KnowledgeCandidate.State = result == .applied ? .applied : .dropped
            let settled = KnowledgeCandidates.shared.settle([candidate: state], from: .waiting)
            guard KnowledgeReview.write(records) else { return .failed(L("검토 기록을 저장하지 못했어요.", "The review record could not be saved.")) }
            return settled ? decision : .failed(L("후보함을 갱신하지 못했어요.", "The candidate inbox could not be updated."))
        }
        let changedSince = L("그 사이 바뀌어서 적용하지 않았어요.", "It changed since the review, so it was not applied.")
        guard apply else { return close(.dropped, .rejected, why: L("사용자가 거절함", "Rejected by the user")) }
        let by = L("지식 검토 회의 · 사용자 승인", "Knowledge review · approved by the user")
        if let scopes = proposal.scopes {
            let ids = Set(scopes.map(\.fact))
            if MemoryStore.shared.snapshot.items.contains(where: { $0.scopeMeeting == review && ids.contains($0.id) }) {
                return close(.applied, .applied)
            }
            let result = MemoryStore.shared.applyScopes(scopes.map { ($0.fact, $0.scope, $0.text) }, meeting: review, now: now)
            guard result.saved else { return .failed(L("기억을 저장하지 못했어요.", "Memory could not be saved.")) }
            guard result.applied > 0 else { return close(.refused, .changed, why: changedSince) }
            return close(.applied, .applied)
        }
        if outcome.proposal?.text == nil {
            let project = outcome.project
            func finish(_ name: String) -> Decision {
                outcome.skill = name
                if let project, !records[i].projects.contains(project) { records[i].projects.append(project) }
                return close(.applied, .applied)
            }
            let history = project.map { ProjectSkillStore.shared.history($0) } ?? SkillStore.shared.history()
            if let done = history.last(where: { entry in entry.batch == review && entry.by == .meeting
                && (outcome.skillID.map { entry.skillID == $0 } ?? (entry.name == proposal.name)) }) {
                return finish(done.name ?? proposal.name ?? "")
            }
            let current = proposal.oldName.flatMap { name in project.map { ProjectSkillStore.shared.read(name, project: $0) } ?? SkillStore.shared.read(name) }
            guard let current, let hash = proposal.hash, current.record.contentHash == hash,
                  outcome.skillID.map({ $0 == current.record.id }) ?? true,
                  let name = proposal.name, let description = proposal.description, let body = proposal.body
            else { return close(.refused, .changed, why: changedSince) }
            let result = project.map {
                ProjectSkillStore.shared.save(name: name, description: description, body: body, by: .meeting, project: $0,
                                              id: outcome.skillID, actor: by, isNew: false, now: now, batch: review, approved: hash)
            } ?? SkillStore.shared.save(name: name, description: description, body: body, by: .meeting, id: outcome.skillID,
                                        actor: by, isNew: false, now: now, batch: review, approved: hash)
            switch result {
            case .saved(let skill): return finish(skill.name)
            case .updated(let skills): return finish(skills.first?.name ?? name)
            case .needsApproval: return close(.refused, .changed, why: changedSince)
            case .refused(let why): return .failed(why)
            default: return .failed(L("스킬을 저장하지 못했어요.", "The skill was not saved."))
            }
        }
        // A new fact held for the user (holdTainted): saved only now, under the record so its Undo takes it back.
        if outcome.fact == nil, proposal.oldText == nil, let text = proposal.text {
            if let made = MemoryStore.shared.snapshot.items.first(where: { $0.meeting == review && $0.text == text }) {
                outcome.fact = made.id; return close(.applied, .applied)
            }
            let held = L("비서 후보 · 사용자 승인", "Assistant candidate · approved by the user")
            switch MemoryStore.shared.remember(text, room: nil, turn: nil, roomTitle: nil, by: held, meeting: review, scope: proposal.scope) {
            case .saved(let item): outcome.fact = item.id; return close(.applied, .applied)
            case .duplicate: return close(.refused, .changed, why: L("같은 기억이 이미 있어요.", "The same fact is already saved."))
            case .refused(let why):
                if why.hasPrefix("Not saved: passwords") { return .failed(L("비밀번호나 키처럼 보여서 저장하지 않았어요.", "It looks like a password or key, so it was not saved.")) }
                return .failed(L("기억을 저장하지 못했어요.", "Memory could not be saved."))
            }
        }
        guard let factID = outcome.fact, let text = proposal.text else { return close(.refused, .changed, why: changedSince) }
        if MemoryStore.shared.snapshot.history.contains(where: { $0.meeting == review && $0.old.id == factID }) {
            return close(.applied, .applied)
        }
        // change() keeps the fact the user's (its `meeting` stays nil); the history entry carries the review for its Undo.
        // `expected` compares the fact with what the meeting saw inside the same write.
        switch MemoryStore.shared.change(factID.uuidString, to: text, room: nil, turn: nil, by: by, meeting: review,
                                         expected: proposal.oldText ?? "", factScope: proposal.scope, now: now) {
        case .changed: return close(.applied, .applied)
        case .refused(let why) where why == MemoryStore.changedSince: return close(.refused, .changed, why: changedSince)
        case .refused(let why):
            guard MemoryStore.shared.snapshot.items.contains(where: { $0.id == factID }) else { return close(.refused, .changed, why: changedSince) }
            // MemoryStore's refusals are written for the AI's tools (English only); the Inbox shows the user's language.
            if why.hasPrefix("Another saved fact") { return .failed(L("같은 내용의 기억이 이미 있어서 바꾸지 않았어요.", "Another saved fact already says this, so it was not changed.")) }
            if why.hasPrefix("Too long") { return .failed(L("제안된 기억이 너무 길어서 바꾸지 않았어요.", "The proposed fact is too long, so it was not changed.")) }
            if why.hasPrefix("Not saved: passwords") { return .failed(L("비밀번호나 키처럼 보여서 바꾸지 않았어요.", "It looks like a password or key, so it was not changed.")) }
            return .failed(L("기억을 바꾸지 못했어요.", "The fact was not changed."))
        }
    }

    // 회의 1/3 kept a waiting decision without its before and after: it can be neither shown nor applied safely, so it
    // closes and its candidate goes back to pending for the next review. Run once when the Inbox first loads.
    @discardableResult
    static func releaseLegacy(now: Date = Date()) -> Bool {
        var records = KnowledgeReview.records(), states: [UUID: KnowledgeCandidate.State] = [:]
        for i in records.indices where records[i].undoneAt == nil {
            for j in records[i].outcomes.indices {
                let o = records[i].outcomes[j]
                guard o.result == .waiting, o.decidedAt == nil, o.proposal == nil else { continue }
                records[i].outcomes[j].result = .refused; records[i].outcomes[j].decidedAt = now
                records[i].outcomes[j].reason = "Saved before approvals kept a diff: back to pending for the next review."
                states[o.candidate] = .pending
            }
        }
        guard !states.isEmpty else { return true }
        guard KnowledgeCandidates.shared.settle(states, from: .waiting) else { return false }
        return KnowledgeReview.write(records)
    }
}

// Memory review P3: a project memory cleanup's kind change other than progress → log (a decision becoming a log would
// leave the instructions after 14 days) waits here for the user's Apply or Reject (AIProjects ProjectMemoryCleanup.held).
enum ProjectMemoryKindApproval {
    static func kindName(_ kind: ProjectMemoryNote.Kind) -> String {
        switch kind {
        case .decision: return L("결정", "decision")
        case .progress: return L("진행", "progress")
        case .log: return L("기록", "log")
        }
    }
    static func title(_ change: ProjectMemoryKindChange, names: [String: String]) -> String {
        L("프로젝트 기억 종류 · ", "Project memory kind · ") + (names[change.project] ?? (change.project as NSString).lastPathComponent)
    }
    static func reason(_ change: ProjectMemoryKindChange) -> String {
        let from = Array(NSOrderedSet(array: change.before.map { kindName($0.kind) })) as? [String] ?? []
        return L("정리 회의 제안 · ", "Cleanup suggests · ") + from.joined(separator: ", ") + " → " + kindName(change.note.kind)
    }
    static func diff(_ change: ProjectMemoryKindChange) -> [KnowledgeDiffLine] {
        change.before.map { KnowledgeDiffLine(kind: .removed, text: "[\(kindName($0.kind))] " + $0.text) }
            + [KnowledgeDiffLine(kind: .added, text: "[\(kindName(change.note.kind))] " + change.note.text)]
    }
    // Saved under the cleanup's batch, so the cleanup's Undo takes it back too.
    static func decide(_ change: ProjectMemoryKindChange, apply: Bool) -> KnowledgeApproval.Decision {
        let result = ProjectMemoryCleanup.decideKind(change.id, project: change.project, apply: apply)
        KnowledgeInbox.shared.reload()
        switch result {
        case .applied: return .applied
        case .rejected: return .rejected
        case .changed: return .changed
        case .failed(let why): return .failed(why)
        }
    }
}

// Every change still waiting for the user, newest review first; reloaded whenever the review file is written, or a
// project memory cleanup holds a kind change.
final class KnowledgeInbox: ObservableObject {
    static let shared = KnowledgeInbox()
    @Published private(set) var items: [KnowledgeApproval] = []
    @Published private(set) var kinds: [ProjectMemoryKindChange] = []

    private init() {
        items = Self.waiting(KnowledgeReview.records())
        kinds = ProjectMemoryCleanup.waitingKinds()
        // After init: releasing writes the review file, which reloads `shared`.
        DispatchQueue.main.async { KnowledgeApproval.releaseLegacy() }
    }

    func reload() {
        let next = Self.waiting(KnowledgeReview.records()), held = ProjectMemoryCleanup.waitingKinds()
        func set() { if next != items { items = next }; if held != kinds { kinds = held } }
        if Thread.isMainThread { set() } else { DispatchQueue.main.async(execute: set) }
    }

    static func waiting(_ records: [KnowledgeReviewRecord]) -> [KnowledgeApproval] {
        records.filter { $0.undoneAt == nil }.reversed().flatMap { record in
            record.outcomes.filter(KnowledgeApproval.awaits)
                .map { KnowledgeApproval(review: record.id, at: record.at, outcome: $0, held: record.attendees.isEmpty) }
        }
    }
}
