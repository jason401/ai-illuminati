import SwiftUI
import AILocalization
import AIProjects
import AIWorkspace

// alreadyInMain, superseded: recorded by the app's tidy (OpenRooms.tidyCopies) for a copy merged outside the app, or whose
// uncommitted files are all in main already (SubWork.CopyState). autoMerged: the app merged it after its tests passed
// (CopyAutoMerge); reverted: the user took that merge back with a revert commit.
enum CopyDecision: Codable, Equatable {
    case requested, merged(String), discarded, alreadyInMain, superseded(String), autoMerged(String), reverted(String)

    var finished: Bool { self != .requested }
    var label: String {
        switch self {
        case .requested: return L("수정 요청함", "Changes requested")
        case .merged(let sha): return L("합쳐짐", "Merged") + " · " + sha.prefix(10)
        case .discarded: return L("버림", "Discarded")
        case .alreadyInMain: return L("이미 main에 있음", "Already in main")
        case .superseded(let sha): return L("main에 이미 반영됨", "Already in main") + " · " + sha.prefix(10)
        case .autoMerged(let sha): return L("테스트 통과 후 자동으로 합쳐짐", "Merged automatically after its tests passed") + " · " + sha.prefix(10)
        case .reverted(let sha): return L("자동 합치기 되돌림", "Automatic merge reverted") + " · " + sha.prefix(10)
        }
    }
}

struct CopyActions: OptionSet {
    let rawValue: Int
    static let view = Self(rawValue: 1), request = Self(rawValue: 2)
    static let merge = Self(rawValue: 4), discard = Self(rawValue: 8)

    static func available(decision: CopyDecision?, running: Bool, dirty: Bool, commits: Bool) -> Self {
        guard decision?.finished != true, dirty || commits else { return [] }
        if running { return [.view, .request] }
        if dirty { return [.view, .request, .discard] }
        return [.view, .request, .merge, .discard]
    }
}

// A card's decision, saved against its source (order run or sub-room part), even if the user switched rooms meanwhile.
struct CopyReviewRecord {
    let discussion: Discussion

    func record(_ decision: CopyDecision, for target: DiffTarget, merge: SubWork.Merge? = nil) throws {
        let openRooms = discussion.openRooms
        if let ref = target.order, let store = openRooms.store(coordinator: ref.coordinator),
           let run = store.book.order(ref.id)?.runs.first(where: { $0.id == ref.run }),
           let branch = run.branch, run.root == target.root {
            if decision == .discarded {
                for seat in discussion.conversations where seat.seatOf?.tree?.path == target.root {
                    discussion.change(seat.id, save: true) { $0.seatOf?.discarded = true }
                }
            }
            try store.update { book in
                for i in book.orders.indices {
                    for j in book.orders[i].runs.indices {
                        let other = book.orders[i].runs[j]
                        guard other.branch == branch, other.root == target.root, other.review?.finished != true,
                              decision.finished || other.id == ref.run else { continue }
                        book.orders[i].runs[j].review = decision
                    }
                }
            }
            if decision.finished, let main = openRooms.project(coordinator: ref.coordinator) {
                openRooms.readMain(main.root)
                // A merge main already had (or one pushed meanwhile) lets its copy go now; else after the next push.
                if case .merged = decision { openRooms.tidyCopies(main, now: true) }
                if case .autoMerged = decision { openRooms.tidyCopies(main, now: true) }
            }
        } else if let link = target.sub {
            SplitStore.shared.change(link.room, link.split) { split in
                guard let i = split.parts.firstIndex(where: { $0.n == link.n && $0.tree?.path == target.root }),
                      !split.parts[i].removed, split.parts[i].state != .merged else { return }
                split.parts[i].review = decision
                switch decision {
                case .merged, .autoMerged:
                    split.parts[i].state = .merged
                    split.parts[i].conflicts = nil
                    split.parts[i].outside = merge?.outside
                case .discarded:
                    split.parts[i].removed = true
                    split.parts[i].state = .cancelled
                    split.parts[i].error = nil
                    split.parts[i].conflicts = nil
                    split.closed = split.parts.allSatisfy(\.removed)
                case .requested, .alreadyInMain, .superseded, .reverted: break
                }
            }
        }
    }
}

// Shared by order rows in both rooms and the sub-room progress card.
struct CopyReview: View {
    let discussion: Discussion
    let project: ProjectBinding
    let tree: SubWork.Tree
    let target: DiffTarget
    let decision: CopyDecision?
    let running: Bool
    var owned: [String] = []
    var name = ""
    var held: String?               // why the app did not merge it by itself (CopyAutoMerge)
    var merging = false             // the app is merging it now: the buttons wait
    var source: CopyAutoMerge.Source?   // for Undo on an automatic merge

    private final class State: ObservableObject {
        @Published var review: SubWork.Review?
        @Published var error: String?
        @Published var writing = false
        @Published var draft = ""
        @Published var confirming = false
        @Published var working = false
    }
    @StateObject private var state = State()

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let decision {
                HStack(spacing: 6) {
                    Text([name, decision.label].filter { !$0.isEmpty }.joined(separator: " · ")).font(.caption).textSelection(.enabled)
                    if case .autoMerged(let sha) = decision, let source { AutoMergeUndo(discussion: discussion, source: source, merge: sha) }
                }
            }
            if merging {
                Text([name, L("자동으로 합치는 중 · 최신 main 넣기, 테스트, 합치기", "Merging by itself · latest main, test, merge")].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary)
            } else if let held, decision?.finished != true {
                Text(L("자동으로 합치지 않음: ", "Not merged by itself: ") + held).font(.caption).foregroundStyle(.orange).lineLimit(4)
                    .textSelection(.enabled).fixedSize(horizontal: false, vertical: true).help(held)
            }
            if decision?.finished != true, let review = state.review {
                let actions = CopyActions.available(decision: decision, running: running, dirty: review.dirty, commits: !review.commits.isEmpty)
                if !actions.isEmpty {
                    if decision == nil && !name.isEmpty { Text(name).font(.caption).foregroundStyle(.secondary) }
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 6) { buttons(actions, review) }.fixedSize()
                        VStack(alignment: .leading) { buttons(actions, review) }
                    }
                    .controlSize(.small).disabled(state.working || merging)
                    if review.dirty {
                        Text(L("사본에 커밋하지 않은 변경이 있어요.", "The copy has uncommitted changes.")).font(.caption).foregroundStyle(.secondary)
                    }
                    if state.writing { request }
                    if state.confirming && actions.contains(.discard) { confirmation(review) }
                }
            }
            if let error = state.error {
                Text(error).font(.caption).foregroundStyle(.red).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
        }
        .task(id: running) {
            guard decision?.finished != true else { return }
            repeat {
                await refresh()
                if !running || Task.isCancelled { break }
                try? await Task.sleep(nanoseconds: 5_000_000_000)
            } while !Task.isCancelled
        }
    }

    @ViewBuilder private func buttons(_ actions: CopyActions, _ review: SubWork.Review) -> some View {
        Button(L("변경 보기", "View changes")) {
            var diff = target
            if review.dirty, target.sub != nil {
                diff = DiffTarget(root: tree.path, source: .orderRun(base: tree.base), label: tree.branch, sub: target.sub)
            }
            discussion.navigation.showDiff(diff)
        }
        Button(L("합치기", "Merge")) { perform(review, discard: false) }
            .disabled(!actions.contains(.merge))
        Button(L("수정 요청", "Request changes")) {
            state.writing.toggle()
            state.confirming = false
        }
        Button(L("버리기", "Discard"), role: .destructive) {
            state.confirming.toggle()
            state.writing = false
        }.disabled(!actions.contains(.discard))
    }

    private var request: some View {
        HStack {
            TextField(L("수정할 내용", "Requested changes"), text: $state.draft, axis: .vertical).lineLimit(1...5)
            Button(L("보내기", "Send")) {
                let delivery = ReviewDelivery(discussion: discussion, room: discussion.currentID, diff: target)
                state.error = delivery.request(tree.branch + "\n" + state.draft, rejectedCopy: true)
                if state.error == nil { state.writing = false; state.draft = "" }
            }.disabled(state.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }

    private func confirmation(_ review: SubWork.Review) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(L("사본과 브랜치를 버릴까요?", "Discard copy and branch?") + " " + tree.branch).bold()
            Text(L("합치지 않은 커밋 (브랜치 백업 후 삭제)", "Unmerged commits (branch backed up before removal)"))
            ScrollView {
                Text(review.commits.isEmpty ? L("없음", "None") : review.commits)
                    .font(.system(.caption, design: .monospaced)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
            }.frame(maxHeight: 112)
            if review.dirty {
                Text(L("커밋하지 않은 변경은 백업되지 않고 사라져요.", "Uncommitted changes will be lost and are excluded from the backup.")).foregroundStyle(.red)
            }
            HStack {
                Button(L("취소", "Cancel")) { state.confirming = false }
                Button(L("사본과 브랜치 삭제", "Remove copy and branch"), role: .destructive) { perform(review, discard: true) }
            }.disabled(state.working)
        }.font(.callout).padding(10).background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
    }

    @MainActor private func refresh() async {
        do {
            let result = try await Task.detached { [project, tree] in try SubWork.review(project, tree) }.value
            if !Task.isCancelled { state.review = result }
        } catch {
            if !Task.isCancelled { state.error = error.localizedDescription }
        }
    }

    private func perform(_ review: SubWork.Review, discard: Bool) {
        guard !running, !merging, !state.working else { return }
        state.working = true
        state.error = nil
        state.confirming = false
        Task { @MainActor in
            defer { state.working = false }
            do {
                let merge = try await Task.detached { [project, tree, owned] () -> SubWork.Merge? in
                    if discard {
                        _ = try SubWork.discard(project, tree, review: review)
                        return nil
                    }
                    return try SubWork.mergeReviewed(project, tree, review: review, owned: owned)
                }.value
                if let merge, merge.merged == nil {
                    state.error = L("충돌 파일", "Conflicting files") + "\n" + merge.conflicts.joined(separator: "\n")
                    return
                }
                state.review = nil
                try CopyReviewRecord(discussion: discussion).record(merge?.merged.map(CopyDecision.merged) ?? .discarded, for: target, merge: merge)
            } catch {
                state.error = error.localizedDescription
                await refresh()
            }
        }
    }
}

// "Undo" on a copy the app merged by itself: asks once, then a revert commit in main (CopyAutoMerge.undo); never a reset.
struct AutoMergeUndo: View {
    let discussion: Discussion
    let source: CopyAutoMerge.Source
    let merge: String

    private final class State: ObservableObject {
        @Published var asking = false
        @Published var working = false
        @Published var error: String?
    }
    @StateObject private var state = State()

    var body: some View {
        HStack(spacing: 6) {
            if state.asking {
                Text(L("main에 취소 커밋을 만들까요?", "Make a revert commit in main?")).font(.caption)
                Button(L("취소", "Cancel")) { state.asking = false }
                Button(L("되돌리기", "Undo"), role: .destructive) {
                    state.asking = false; state.working = true; state.error = nil
                    discussion.openRooms.merges.undo(source, merge: merge) { error in state.working = false; state.error = error }
                }
            } else {
                Button(L("되돌리기", "Undo")) { state.asking = true }.disabled(state.working)
                    .help(L("이 합치기를 취소하는 커밋을 main에 새로 만들어요 (git revert -m 1). push는 하지 않아요.", "Makes a new commit in main that takes this merge back (git revert -m 1). It does not push."))
            }
            if let error = state.error { Text(error).font(.caption).foregroundStyle(.red).lineLimit(3).textSelection(.enabled) }
        }.controlSize(.small)
    }
}
