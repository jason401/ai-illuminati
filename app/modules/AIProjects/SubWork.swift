import Foundation
import CryptoKit
import Darwin
import AIAccounts
import AILocalization
import AIRuntime
import AIWorkspace

// A sub-room's Git work (docs/SUBROOM_PLAN.md 3 and 5): the app makes its work tree outside the repository, merges what
// it reported into the main work tree and removes the tree once that is pushed. Every step that changes refs or the work
// tree list runs inside the repository's refs lock. Never stash, reset or force: a step that cannot go safely stops and
// says why, and only a merge the app itself has just started is aborted. The one exception is the user's own Discard.
public enum SubWork {
    // One sub-room's work tree: its folder, its local branch sub/<split>/<n> and the main HEAD it started from.
    // `setupNote`: what the copy's preparation (CopySetup) left the agent to be told: a failed worktreeSetup with its log
    // tail, .worktreeinclude entries refused. nil: it went well or there was nothing to do.
    public struct Tree: Codable, Equatable {
        public var path: String, branch: String, base: String
        public var setupNote: String?
        public init(path: String, branch: String, base: String, setupNote: String? = nil) {
            self.path = path; self.branch = branch; self.base = base; self.setupNote = setupNote
        }
    }
    // What a merge found: `merged` is the new main HEAD (nil: conflicts, nothing merged), `conflicts` the files the check
    // found against `head` (the main HEAD it checked), `outside` the changed files outside the sub-room's owned ones (a warning).
    public struct Merge: Equatable {
        public var merged: String?
        public var conflicts: [String], outside: [String], head: String
    }
    // …/AI Illuminati/worktrees/<repo hash>/<split>-<n>: outside the repository, so the main room's writable root never
    // contains a sub-room's files. Under a test home in tests (AccountStore.supportDir).
    static func folder(common: String, split: String, n: Int) -> String {
        let hash = SHA256.hash(data: Data(common.utf8)).map { String(format: "%02x", $0) }.joined().prefix(16)
        return URL(fileURLWithPath: AccountStore.supportDir).appendingPathComponent("worktrees").appendingPathComponent(String(hash))
            .appendingPathComponent("\(split)-\(n)").path
    }
    static func branch(split: String, n: Int) -> String { "sub/\(split)/\(n)" }

    private static func fail(_ korean: String, _ english: String) -> Error { ProjectError.make(L(korean, english)) }
    private static func git(_ args: [String], _ root: String, _ token: DebateCancellation?, timeout: TimeInterval = 120) throws -> String {
        try ProjectProcess.git(["-c", "core.quotePath=false"] + args, root: root, token: token, timeout: timeout)
    }
    private static func reply(_ args: [String], _ root: String, _ token: DebateCancellation?, timeout: TimeInterval = 120) throws -> ProjectProcess.Reply {
        try ProjectProcess.gitReply(["-c", "core.quotePath=false"] + args, root: root, token: token, timeout: timeout)
    }
    // Paths from -z output: NUL apart, as they are (a tab, newline or quote in a name is not escaped).
    private static func paths(_ text: String) -> [String] { text.split(separator: "\0").map(String.init).filter { !$0.isEmpty } }
    private static func isAncestor(_ a: String, _ b: String, _ root: String, _ token: DebateCancellation?) throws -> Bool {
        let r = try reply(["merge-base", "--is-ancestor", a, b], root, token)
        guard r.status <= 1 else { throw ProjectError.make("git merge-base failed: " + r.output) }
        return r.status == 0
    }
    private static func merging(_ root: String, _ token: DebateCancellation?) throws -> Bool {
        try reply(["rev-parse", "-q", "--verify", "MERGE_HEAD"], root, token).status == 0
    }
    // A merge the app starts (no merge was in progress: `clean` checked). Stopped or timed out midway, the merge it may have
    // left is aborted without the token, which is cancelled by then; the error still goes back.
    private static func started(_ args: [String], _ root: String, _ token: DebateCancellation?) throws -> ProjectProcess.Reply {
        do { return try reply(args, root, token) }
        catch { if (try? merging(root, nil)) == true { _ = try? git(["merge", "--abort"], root, nil) }; throw error }
    }
    private static func clean(_ root: String, _ token: DebateCancellation?, _ korean: String, _ english: String) throws {
        guard try git(["status", "--porcelain", "--untracked-files=normal", "--ignore-submodules=none"], root, token).isEmpty, try !merging(root, token) else { throw fail(korean, english) }
    }
    private static func project(_ binding: ProjectBinding) throws -> String {
        guard !binding.isDocuments, !binding.isFolderless, let common = ProjectWork.commonDir(binding.root) else { throw ProjectError.make("A Git project is required.") }
        return common
    }
    // The sub-room's work tree lock, held while the app changes that tree: a sub-room still writing (here or in another
    // app instance) makes the step stop instead.
    private static func holding<T>(_ tree: Tree, _ body: () throws -> T) throws -> T {
        let held: [String]
        do { held = try ProjectWork.acquire(WorkspaceBinding(roots: [WorkspaceRoot(path: tree.path, directory: true, writable: true)], level: .execute)) }
        catch where ProjectWork.isBusy(error.localizedDescription) { throw fail("하위방이 아직 이 작업 폴더를 쓰고 있어요. 끝난 뒤 다시 해 주세요.", "The sub-room is still writing its work tree; try again once it ends.") }
        defer { ProjectWork.release(held, notify: false) }
        return try body()
    }

    // A new work tree for sub-room n of a split, on branch sub/<split>/<n> from the main HEAD. Only from a clean main work
    // tree (the start must be exactly what is committed). The caller holds the main work tree (its turn).
    // `allowDirty` (a blank room's agent): also while main has uncommitted changes; the coordinator is told they are not in the copy.
    // The one path every agent copy is made by (blank rooms, sub-rooms, coordinator steps): once made, outside the refs lock,
    // CopySetup brings in .worktreeinclude's files and runs worktreeSetup; its problems come back in `setupNote`.
    public static func create(_ binding: ProjectBinding, split: String, n: Int, allowDirty: Bool = false, token: DebateCancellation? = nil) throws -> Tree {
        guard split.range(of: "^[A-Za-z0-9][A-Za-z0-9_-]{0,63}$", options: .regularExpression) != nil, (1...9).contains(n) else {
            throw ProjectError.make("Invalid split id or sub-room number.")
        }
        let common = try project(binding), path = folder(common: common, split: split, n: n), name = branch(split: split, n: n)
        var tree = try ProjectWork.withRefs(binding.root, token: token) {
            if !allowDirty {
                try clean(binding.root, token, "메인 작업 폴더에 커밋하지 않은 변경이 있어 나누지 않았어요. 먼저 커밋해 주세요.",
                          "The main work tree has uncommitted changes; commit them before splitting.")
            }
            guard !FileManager.default.fileExists(atPath: path) else { throw ProjectError.make("The sub-room's work tree folder already exists: " + path) }
            guard try reply(["rev-parse", "-q", "--verify", "refs/heads/" + name], binding.root, token).status != 0 else { throw ProjectError.make("The branch already exists: " + name) }
            let base = try git(["rev-parse", "--verify", "HEAD^{commit}"], binding.root, token)
            try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            _ = try git(["worktree", "add", "-b", name, path, base], binding.root, token, timeout: 300)
            return Tree(path: URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path, branch: name, base: base)
        }
        tree.setupNote = CopySetup.prepare(main: binding.root, copy: tree.path, token: token).note
        return tree
    }

    // Removes the work tree and its branch, only once its work is in the main HEAD and pushed (the remote-tracking ref of the
    // main work tree's branch contains the branch's tip) and the tree has nothing uncommitted. Otherwise both stay.
    public static func remove(_ binding: ProjectBinding, _ tree: Tree, token: DebateCancellation? = nil) throws {
        _ = try project(binding)
        guard tree.branch.hasPrefix("sub/") else { throw ProjectError.make("Not a sub-room branch: " + tree.branch) }
        try holding(tree) {
            try ProjectWork.withRefs(binding.root, token: token) {
                let tip = try git(["rev-parse", "--verify", "refs/heads/" + tree.branch + "^{commit}"], binding.root, token)
                let current = try git(["branch", "--show-current"], binding.root, token)
                guard !current.isEmpty, !binding.remote.isEmpty,
                      try reply(["rev-parse", "-q", "--verify", "refs/remotes/\(binding.remote)/\(current)"], binding.root, token).status == 0,
                      try isAncestor(tip, "HEAD", binding.root, token), try isAncestor(tip, "refs/remotes/\(binding.remote)/\(current)", binding.root, token) else {
                    throw fail("하위 작업이 아직 합쳐지거나 push되지 않아 작업 폴더를 남겨 뒀어요.", "The sub-room's work is not merged and pushed yet; its work tree stays.")
                }
                if FileManager.default.fileExists(atPath: tree.path) {
                    try clean(tree.path, token, "하위 작업 폴더에 커밋하지 않은 변경이 있어 남겨 뒀어요.", "The sub-room's work tree has uncommitted changes; it stays.")
                    _ = try git(["worktree", "remove", tree.path], binding.root, token)
                } else { _ = try git(["worktree", "prune"], binding.root, token) }
                _ = try git(["branch", "-d", tree.branch], binding.root, token)
                // The repository's folder under worktrees/ goes with its last tree (rmdir: only when empty).
                _ = rmdir((tree.path as NSString).deletingLastPathComponent)
            }
        }
    }

    // What an ended copy still holds against main (docs/WORKTREES.md "Cleanup"): `inMain` its branch tip is in main and the
    // copy is clean (or its folder is gone); `superseded(commit)` the tip is in main and every uncommitted or untracked file
    // equals main's content or a main commit after the copy's base (`commit`: main's HEAD when all equal it, else the newest
    // such commit); `open` anything else, also any Git error, so nothing is changed on a doubt.
    public enum CopyState: Equatable { case inMain, superseded(String), open }
    public static func state(_ binding: ProjectBinding, _ tree: Tree) -> CopyState {
        (try? state(binding, tree, against: "HEAD", nil)) ?? .open
    }

    // A copy with neither its folder nor its branch left: nothing is there to keep or delete. A Git error is never "gone".
    public static func isGone(_ binding: ProjectBinding, _ tree: Tree) -> Bool {
        guard !FileManager.default.fileExists(atPath: standardized(tree.path)), !tree.branch.isEmpty,
              let head = try? reply(["rev-parse", "-q", "--verify", "HEAD^{commit}"], binding.root, nil), head.status == 0,
              let branch = try? reply(["rev-parse", "-q", "--verify", "refs/heads/" + tree.branch + "^{commit}"], binding.root, nil) else { return false }
        return branch.status == 1
    }

    private static func state(_ binding: ProjectBinding, _ tree: Tree, against target: String, _ token: DebateCancellation?) throws -> CopyState {
        let root = binding.root, path = standardized(tree.path)
        let main = try git(["rev-parse", "--verify", target + "^{commit}"], root, token)
        let tip = try git(["rev-parse", "--verify", "refs/heads/" + tree.branch + "^{commit}"], root, token)
        guard try isAncestor(tip, main, root, token) else { return .open }
        guard FileManager.default.fileExists(atPath: path) else { return .inMain }
        guard try git(["branch", "--show-current"], path, token) == tree.branch, try !merging(path, token) else { return .open }
        let status = try reply(["status", "--porcelain", "-z", "--no-renames", "--untracked-files=all", "--ignore-submodules=none"], path, token)
        // Output is capped well below 60,000 characters' worth: a cut list could hide a real change.
        guard status.status == 0, status.output.count < 50_000 else { return .open }
        let files = paths(status.output).map { String($0.dropFirst(3)) }
        if files.isEmpty { return .inMain }
        // The copy's side as Git would store it, "<mode> <blob>"; nil: deleted. A link, folder or submodule is never matched.
        var mine: [String: String?] = [:], present: [String] = []
        for file in files {
            guard !file.isEmpty, let kind = try? FileManager.default.attributesOfItem(atPath: path + "/" + file)[.type] as? FileAttributeType else { mine[file] = .some(nil); continue }
            guard kind == .typeRegular else { return .open }
            present.append(file)
        }
        for chunk in stride(from: 0, to: present.count, by: 100).map({ Array(present[$0..<min($0 + 100, present.count)]) }) {
            let blobs = try git(["hash-object", "--"] + chunk, path, token).split(separator: "\n").map(String.init)
            guard blobs.count == chunk.count else { return .open }
            for (file, blob) in zip(chunk, blobs) {
                mine[file] = .some((FileManager.default.isExecutableFile(atPath: path + "/" + file) ? "100755 " : "100644 ") + blob)
            }
        }
        func theirs(_ commit: String, _ wanted: [String]) throws -> [String: String] {
            var found: [String: String] = [:]
            for chunk in stride(from: 0, to: wanted.count, by: 100).map({ Array(wanted[$0..<min($0 + 100, wanted.count)]) }) {
                for entry in paths(try git(["ls-tree", "-r", "-z", commit, "--"] + chunk, root, token)) {
                    guard let tab = entry.firstIndex(of: "\t") else { continue }
                    let head = entry[..<tab].split(separator: " ")
                    if head.count == 3, head[1] == "blob" { found[String(entry[entry.index(after: tab)...])] = head[0] + " " + head[2] }
                }
            }
            return found
        }
        var left = Set(files)
        let atMain = try theirs(main, files)
        left = left.filter { mine[$0]! != atMain[$0] }
        if left.isEmpty { return .superseded(main) }
        let base = tree.base.isEmpty ? try git(["merge-base", tip, main], root, token) : tree.base
        var newest: String?
        for commit in try git(["rev-list", "--max-count=300", base + ".." + main, "--"] + left.sorted(), root, token).split(separator: "\n").map(String.init) {
            let there = try theirs(commit, left.sorted())
            let matched = left.filter { mine[$0]! == there[$0] }
            if !matched.isEmpty { newest = newest ?? commit; left.subtract(matched) }
            if left.isEmpty { return .superseded(newest!) }
        }
        return .open
    }

    private static func standardized(_ path: String) -> String { URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path }
    // Inside the app's data folder (AccountStore.supportDir: worktrees/, a chat's files folder): the only copies the app cleans up.
    static func inAppFolder(_ path: String) -> Bool { standardized(path).hasPrefix(standardized(AccountStore.supportDir) + "/") }
    // `git worktree list`: each work tree's folder and branch (nil: detached), the main work tree first.
    private static func listed(_ root: String, _ token: DebateCancellation?) throws -> [(path: String, branch: String?, prunable: Bool)] {
        var found: [(path: String, branch: String?, prunable: Bool)] = []
        for field in paths(try git(["worktree", "list", "--porcelain", "-z"], root, token)) {
            if field.hasPrefix("worktree ") { found.append((standardized(String(field.dropFirst(9))), nil, false)) }
            else if field.hasPrefix("branch refs/heads/"), !found.isEmpty { found[found.count - 1].branch = String(field.dropFirst(18)) }
            else if field.hasPrefix("prunable"), !found.isEmpty { found[found.count - 1].prunable = true }
        }
        return found
    }

    // Removes a copy whose work is already in main (CopyTidy in AIChat; hand-made work trees through `strays`). Only inside
    // the app's folder, never the main work tree or its branch, not being written and no job in it, and its state not `open`
    // against the main HEAD and against the pushed main. `dirty` false: only a clean copy. As Discard: a backup ref first
    // (refs/ai-illuminati/tidy/…, the tip, or for a dirty copy a commit of its whole folder made through a temporary index,
    // as WorkspaceBackup's checkpoints), then the folder, then the branch. Returns the backup ref.
    @discardableResult
    public static func tidy(_ binding: ProjectBinding, _ tree: Tree, dirty: Bool = true, token: DebateCancellation? = nil) throws -> String {
        let common = try project(binding), path = standardized(tree.path)
        let exists = FileManager.default.fileExists(atPath: path)
        guard inAppFolder(path), path != standardized(binding.root), !tree.branch.isEmpty, !exists || ProjectWork.commonDir(path) == common else {
            throw ProjectError.make("Not a copy in the app's folder: " + path)
        }
        if JobLink.shared.working(in: path) { throw fail("사본에서 작업 중이에요.", "A job is running in the copy.") }
        return try holding(tree) {
            try ProjectWork.withRefs(binding.root, token: token) {
                let current = try git(["branch", "--show-current"], binding.root, token)
                guard try listed(binding.root, token).first?.path == standardized(binding.root), !current.isEmpty, current != tree.branch,
                      !["main", "stable"].contains(tree.branch), !binding.remote.isEmpty,
                      try reply(["rev-parse", "-q", "--verify", "refs/remotes/\(binding.remote)/\(current)"], binding.root, token).status == 0 else {
                    throw ProjectError.make("Not the main work tree, or its branch has no pushed copy.")
                }
                let here = try state(binding, tree, against: "HEAD", token), pushed = try state(binding, tree, against: "refs/remotes/\(binding.remote)/\(current)", token)
                guard here != .open, pushed != .open, dirty || here == .inMain else {
                    throw fail("사본의 작업이 아직 main에 없거나 push되지 않아 남겨 뒀어요.", "The copy's work is not in the pushed main yet; it stays.")
                }
                let tip = try git(["rev-parse", "--verify", "refs/heads/" + tree.branch + "^{commit}"], binding.root, token)
                let saved = exists && here != .inMain ? try snapshot(path, token) : tip
                let backup = "refs/ai-illuminati/tidy/" + UUID().uuidString
                _ = try git(["update-ref", backup, saved, ""], binding.root, token)
                if exists { _ = try git(["worktree", "remove"] + (saved == tip ? [] : ["--force"]) + [path], binding.root, token) }
                else { _ = try git(["worktree", "prune"], binding.root, token) }
                _ = try git(["update-ref", "-d", "refs/heads/" + tree.branch, tip], binding.root, token)
                if path.hasPrefix(standardized(AccountStore.supportDir) + "/worktrees/") { _ = rmdir((path as NSString).deletingLastPathComponent) }
                return backup
            }
        }
    }
    // A commit of the copy's whole folder (tracked and untracked, .gitignore respected) on its HEAD; its index never changes.
    private static func snapshot(_ path: String, _ token: DebateCancellation?) throws -> String {
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("ai-illuminati-tidy-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let who = "AI Illuminati", mail = "checkpoint@ai-illuminati.invalid"
        let env = ["GIT_INDEX_FILE": scratch.appendingPathComponent("index").path, "GIT_OPTIONAL_LOCKS": "0", "GIT_AUTHOR_NAME": who,
                   "GIT_AUTHOR_EMAIL": mail, "GIT_COMMITTER_NAME": who, "GIT_COMMITTER_EMAIL": mail]
        func run(_ args: [String]) throws -> String {
            let r = try ProjectProcess.gitReply(["-c", "core.quotePath=false"] + args, root: path, token: token, timeout: 300, extra: env)
            guard r.status == 0 else { throw ProjectError.make("git failed (\(r.status)): \(r.output)") }
            return r.output.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        _ = try run(["read-tree", "HEAD"]); _ = try run(["add", "-A"])
        let tree = try run(["write-tree"])
        return try run(["commit-tree", "--no-gpg-sign", tree, "-p", "HEAD", "-m", "AI Illuminati: a copy's uncommitted changes before cleanup"])
    }

    // Work trees Git lists for the repository inside the app's folder that no app record names (`known`: folders), e.g. one
    // made by hand in a chat's files folder or left by a lost record. Never the main work tree or one outside the app's folder,
    // only with a branch and a folder, and only older than `olderThan` (a copy being made now has no record yet). Each goes
    // only through `tidy(dirty: false)`. A Git error: none.
    public static func strays(_ binding: ProjectBinding, known: Set<String>, olderThan: TimeInterval = 3600) -> [Tree] {
        guard (try? project(binding)) != nil, let all = try? listed(binding.root, nil), all.first?.path == standardized(binding.root) else { return [] }
        let known = Set(known.map(standardized))
        return all.dropFirst().compactMap { found in
            guard let branch = found.branch, !found.prunable, inAppFolder(found.path), !known.contains(found.path),
                  let made = (try? FileManager.default.attributesOfItem(atPath: found.path))?[.creationDate] as? Date,
                  Date().timeIntervalSince(made) >= olderThan else { return nil }
            return Tree(path: found.path, branch: branch, base: "")
        }
    }

    // A card is a snapshot. Recheck the selected copy under both locks before acting on it.
    public struct Review: Equatable {
        public let tip: String, commits: String, dirty: Bool
        fileprivate let main: String, status: String
    }

    public static func review(_ binding: ProjectBinding, _ tree: Tree) throws -> Review {
        let main = try git(["rev-parse", "--verify", "refs/heads/main"], binding.root, nil)
        let tip = try git(["rev-parse", "--verify", "refs/heads/" + tree.branch], binding.root, nil)
        let status = try git(["status", "--porcelain", "--untracked-files=all", "--ignore-submodules=none"], tree.path, nil)
        let commits = try git(["log", "--oneline", "--no-color", main + ".." + tip, "--"], binding.root, nil)
        return Review(tip: tip, commits: commits, dirty: !status.isEmpty, main: main, status: status)
    }

    private static func verify(_ binding: ProjectBinding, _ tree: Tree, _ review: Review) throws {
        guard tree.branch.hasPrefix("sub/"), tree.path != binding.root,
              ProjectWork.commonDir(tree.path) == (try project(binding)),
              try git(["branch", "--show-current"], tree.path, nil) == tree.branch,
              try self.review(binding, tree) == review else {
            throw fail("사본이나 main이 바뀌었어요. 다시 검토해 주세요.", "The copy or main changed. Review again.")
        }
        if JobLink.shared.working(in: tree.path) { throw fail("사본에서 작업 중이에요.", "A job is running in the copy.") }
    }

    // A user click has no project turn holding the main work tree. Acquire it exclusively, including
    // against blank-room seats that share the main folder with each other.
    public static func mergeReviewed(_ binding: ProjectBinding, _ tree: Tree, review: Review, owned: [String]) throws -> Merge {
        let held = try ProjectWork.acquire(WorkspaceBinding(roots: binding.linkedRoots, level: .execute))
        defer { ProjectWork.release(held) }
        return try merge(binding, tree, sha: review.tip, owned: owned, reported: true, strict: false, token: nil, review: review)
    }

    // Merges what a sub-room reported (`sha`, recorded at sub_report) into the main work tree. `reported`: the split record
    // says the sub-room reported and its turn ended. Refuses an SHA that does not descend from the tree's start or is not on
    // its branch, a sub-room still writing, a main work tree that is not clean. Checks conflicts against the main HEAD as it
    // is now (`merge-tree --write-tree`, nothing touched), so a second sub-room is checked after the first was merged; with
    // conflicts nothing is merged and the files are returned. Files changed outside `owned` (paths, folders or globs) are
    // only reported; `strict` (a coordinator's step) refuses them instead, before anything is merged. The caller holds the main work tree.
    public static func merge(_ binding: ProjectBinding, _ tree: Tree, sha asked: String, owned: [String], reported: Bool,
                             strict: Bool = false, token: DebateCancellation? = nil) throws -> Merge {
        try merge(binding, tree, sha: asked, owned: owned, reported: reported, strict: strict, token: token, review: nil)
    }

    // `onto` (auto merge): only onto that main HEAD, on branch main, the copy clean on its branch; else nothing is merged.
    private static func merge(_ binding: ProjectBinding, _ tree: Tree, sha asked: String, owned: [String], reported: Bool,
                              strict: Bool, token: DebateCancellation?, review: Review?, onto: String? = nil) throws -> Merge {
        _ = try project(binding)
        guard reported else { throw fail("하위방이 아직 보고하지 않았어요.", "The sub-room has not reported yet.") }
        guard asked.range(of: "^[0-9a-f]{7,64}$", options: .regularExpression) != nil else { throw ProjectError.make("Give the reported commit SHA.") }
        return try holding(tree) {
            try ProjectWork.withRefs(binding.root, token: token) {
                guard let sha = try? git(["rev-parse", "--verify", asked + "^{commit}"], binding.root, token) else { throw ProjectError.make("Unknown commit: " + asked) }
                guard sha != tree.base, try isAncestor(tree.base, sha, binding.root, token) else {
                    throw fail("보고한 커밋이 하위방의 출발 커밋 뒤에 이어지지 않아 합치지 않았어요.", "The reported commit does not descend from the sub-room's start; not merged.")
                }
                guard try isAncestor(sha, "refs/heads/" + tree.branch, binding.root, token) else {
                    throw fail("보고한 커밋이 하위방 브랜치에 없어 합치지 않았어요.", "The reported commit is not on the sub-room's branch; not merged.")
                }
                if let review {
                    try verify(binding, tree, review)
                    guard !review.dirty, !review.commits.isEmpty, sha == review.tip,
                          try git(["branch", "--show-current"], binding.root, token) == "main",
                          !JobLink.shared.working(in: binding.root) else {
                        throw fail("main과 사본의 작업 상태를 확인해 주세요.", "Check the main branch, running jobs and uncommitted copy changes.")
                    }
                }
                if onto != nil {
                    guard try git(["branch", "--show-current"], binding.root, token) == "main" else { throw fail("main 폴더가 main 브랜치가 아니에요.", "The main folder is not on branch main.") }
                    try clean(tree.path, token, "사본에 커밋하지 않은 변경이 있어요.", "The copy has uncommitted changes.")
                    guard try git(["branch", "--show-current"], tree.path, token) == tree.branch else { throw ProjectError.make("The copy is not on " + tree.branch) }
                }
                try clean(binding.root, token, "메인 작업 폴더에 커밋하지 않은 변경이 있어 합치지 않았어요. 먼저 커밋해 주세요.",
                          "The main work tree has uncommitted changes; commit them before merging.")
                let head = try git(["rev-parse", "HEAD"], binding.root, token)
                if let onto, head != onto { return Merge(merged: nil, conflicts: [], outside: [], head: head) }
                // Only the sub-room's own changes: from where it meets the main HEAD (after a resync, the main it took in).
                let changed = paths(try git(["diff", "-z", "--name-only", "--no-renames", head + "..." + sha], binding.root, token))
                let outside = changed.filter { path in !owned.contains { owns($0, path) } }
                if strict && !outside.isEmpty {
                    throw fail("범위 밖 파일을 바꿔서 합치지 않았어요: " + outside.prefix(20).joined(separator: ", "),
                               "Not merged: it changed files outside its scope: " + outside.prefix(20).joined(separator: ", "))
                }
                if try isAncestor(sha, head, binding.root, token) { return Merge(merged: head, conflicts: [], outside: outside, head: head) }
                let check = try reply(["merge-tree", "--write-tree", "-z", "--name-only", "--no-messages", head, sha], binding.root, token)
                guard check.status <= 1 else { throw ProjectError.make("git merge-tree failed: " + check.output) }
                if check.status == 1 {
                    var seen = Set<String>()
                    let files = paths(check.output).dropFirst().filter { seen.insert($0).inserted }
                    return Merge(merged: nil, conflicts: Array(files), outside: outside, head: head)
                }
                // Strict: also what the merge would change in main (Git may carry the step's edit to a file main renamed
                // outside the scope), from the tree merge-tree wrote.
                if strict, let written = paths(check.output).first {
                    let landing = paths(try git(["diff", "-z", "--name-only", "--no-renames", head, written], binding.root, token))
                    let carried = landing.filter { path in !owned.contains { owns($0, path) } }
                    if !carried.isEmpty {
                        throw fail("합치면 범위 밖 파일이 바뀌어서 합치지 않았어요: " + carried.prefix(20).joined(separator: ", "),
                                   "Not merged: merging would change files outside its scope: " + carried.prefix(20).joined(separator: ", "))
                    }
                }
                let message = "Merge \(tree.branch) (\(sha.prefix(10)))"
                let result = try started(["merge", "--no-ff", "--no-edit", "-m", message, sha], binding.root, token)
                if result.status != 0 {
                    // The check passed but Git did not: undo only the merge just started (no reset, no stash).
                    if try merging(binding.root, token) { _ = try? git(["merge", "--abort"], binding.root, token) }
                    throw ProjectError.make(L("합치기가 예상과 달리 실패해 방금 시작한 merge만 되돌렸어요: ", "The merge failed unexpectedly; only the merge just started was aborted: ") + result.output)
                }
                return Merge(merged: try git(["rev-parse", "HEAD"], binding.root, token), conflicts: [], outside: outside, head: head)
            }
        }
    }
    static func owns(_ owned: String, _ path: String) -> Bool {
        let pattern = owned.hasPrefix("./") ? String(owned.dropFirst(2)) : owned
        if pattern.isEmpty { return false }
        if pattern.hasSuffix("/") { return path.hasPrefix(pattern) }
        return path == pattern || path.hasPrefix(pattern + "/") || (pattern.contains("*") && fnmatch(pattern, path, 0) == 0)
    }

    // sub_report: what the sub-room reports is its work tree's HEAD, only when everything is committed (no merge left half
    // done) on its own branch after its start. Returns that SHA and the files it changed since the start.
    public static func report(_ tree: Tree, token: DebateCancellation? = nil) throws -> (sha: String, changed: [String]) {
        try clean(tree.path, token, "커밋하지 않은 변경이 있어요. git_commit으로 먼저 커밋한 뒤 보고해 주세요.",
                  "There are uncommitted changes; commit them with git_commit, then report.")
        guard try git(["branch", "--show-current"], tree.path, token) == tree.branch else { throw ProjectError.make("The sub-room's work tree is not on " + tree.branch) }
        let head = try git(["rev-parse", "HEAD"], tree.path, token)
        guard head != tree.base, try isAncestor(tree.base, head, tree.path, token) else {
            throw fail("출발 커밋 뒤에 새 커밋이 없어요. 먼저 커밋해 주세요.", "No commit after the start yet; commit first.")
        }
        return (head, paths(try git(["diff", "-z", "--name-only", "--no-renames", tree.base + "..." + head], tree.path, token)))
    }

    // What is left of sub-room n of a split, for the app's check after a restart: its folder, where Git lists a work tree on
    // its branch (nil: none), whether the folder and the branch are there and a merge was left half done in it.
    public struct Leftover: Equatable {
        public var path: String, listed: String?, exists: Bool, branch: Bool, merging: Bool
    }
    public static func leftover(_ binding: ProjectBinding, split: String, n: Int) throws -> Leftover {
        let common = try project(binding), name = branch(split: split, n: n)
        let path = URL(fileURLWithPath: folder(common: common, split: split, n: n)).resolvingSymlinksInPath().standardizedFileURL.path
        var listed: String?, current: String?
        for field in paths(try git(["worktree", "list", "--porcelain", "-z"], binding.root, nil)) {
            if field.hasPrefix("worktree ") { current = String(field.dropFirst(9)) }
            else if field == "branch refs/heads/" + name { listed = current }
        }
        let exists = FileManager.default.fileExists(atPath: path)
        let branch = try reply(["rev-parse", "-q", "--verify", "refs/heads/" + name], binding.root, nil).status == 0
        return Leftover(path: path, listed: listed, exists: exists, branch: branch, merging: exists && (try? merging(path, nil)) == true)
    }
    // A merge left half done in the main work tree (MERGE_HEAD): the user finishes or aborts it, never the app on its own.
    public static func halfMerged(_ binding: ProjectBinding) -> Bool { (try? merging(binding.root, nil)) == true }

    // "Discard" on the user's card: the sub-room's work tree and branch go, also with work never merged (only when it is
    // not being written). Back up the branch before touching the work tree, including during restart cleanup.
    public static func discard(_ binding: ProjectBinding, _ tree: Tree, token: DebateCancellation? = nil, review: Review? = nil) throws -> String? {
        _ = try project(binding)
        guard tree.branch.hasPrefix("sub/") else { throw ProjectError.make("Not a sub-room branch: " + tree.branch) }
        return try holding(tree) {
            try ProjectWork.withRefs(binding.root, token: token) {
                if let review { try verify(binding, tree, review) }
                let ref = "refs/heads/" + tree.branch
                let check = try reply(["rev-parse", "-q", "--verify", ref], binding.root, token)
                guard check.status == 0 || (check.status == 1 && review == nil) else { throw fail("브랜치를 확인할 수 없어요.", "Could not verify the branch.") }
                let tip = check.status == 0 ? check.output.trimmingCharacters(in: .newlines) : nil
                if let tip {
                    let backup = "refs/ai-illuminati/discard/" + UUID().uuidString
                    _ = try git(["update-ref", backup, tip, ""], binding.root, token)
                }
                if FileManager.default.fileExists(atPath: tree.path) { _ = try git(["worktree", "remove", "--force", tree.path], binding.root, token) }
                else { _ = try git(["worktree", "prune"], binding.root, token) }
                if let tip { _ = try git(["update-ref", "-d", ref, tip], binding.root, token) }
                _ = rmdir((tree.path as NSString).deletingLastPathComponent)
                return tip
            }
        }
    }

    // delegate_resync: merges the main HEAD into the sub-room's branch in its work tree, so it can resolve conflicts itself
    // (it has no pull or switch). Conflict markers stay for the sub-room; returns the conflicted files (empty: merged
    // cleanly or already up to date). The sub-room's tree must be clean and not being written.
    public static func resync(_ binding: ProjectBinding, _ tree: Tree, token: DebateCancellation? = nil) throws -> [String] {
        try takeMain(binding, tree, token: token).conflicts
    }
    // resync, also saying which main HEAD went in (auto merge lands only onto that same HEAD). `keep` false: with conflicts
    // the merge is aborted, so the copy stays as it was (the conflicts are only reported).
    public static func takeMain(_ binding: ProjectBinding, _ tree: Tree, keep: Bool = true, token: DebateCancellation? = nil) throws -> (main: String, conflicts: [String]) {
        _ = try project(binding)
        return try holding(tree) {
            try ProjectWork.withRefs(binding.root, token: token) {
                try clean(tree.path, token, "하위 작업 폴더에 커밋하지 않은 변경이 있어 최신 메인을 넣지 않았어요.",
                          "The sub-room's work tree has uncommitted changes; main was not merged into it.")
                guard try git(["branch", "--show-current"], tree.path, token) == tree.branch else { throw ProjectError.make("The sub-room's work tree is not on " + tree.branch) }
                let main = try git(["rev-parse", "HEAD"], binding.root, token)
                let result = try started(["merge", "--no-ff", "--no-edit", "-m", "Merge main (\(main.prefix(10))) into \(tree.branch)", main], tree.path, token)
                if result.status == 0 { return (main, []) }
                let conflicts = paths(try git(["diff", "-z", "--name-only", "--diff-filter=U"], tree.path, token))
                if conflicts.isEmpty {
                    if try merging(tree.path, token) { _ = try? git(["merge", "--abort"], tree.path, token) }
                    throw ProjectError.make(L("최신 메인을 넣다가 예상과 달리 실패해 방금 시작한 merge만 되돌렸어요: ", "Merging main into the sub-room failed unexpectedly; only that merge was aborted: ") + result.output)
                }
                if !keep, try merging(tree.path, token) { _ = try? git(["merge", "--abort"], tree.path, token) }
                return (main, conflicts)
            }
        }
    }

    // MARK: Auto merge (docs/WORKTREES.md "Auto merge"): the app's fixed steps for a finished copy, no AI in between.

    // Files the copy changed since it meets main (main...tip) outside `owned` (paths, folders or globs).
    public static func outside(_ binding: ProjectBinding, _ tree: Tree, owned: [String]) throws -> [String] {
        _ = try project(binding)
        let changed = paths(try git(["diff", "-z", "--name-only", "--no-renames", "HEAD...refs/heads/" + tree.branch], binding.root, nil))
        return changed.filter { path in !owned.contains { owns($0, path) } }
    }

    // The project's `test` command run in the copy, as project_run runs it (ProjectCommands: one at a time per repository,
    // the guarded environment). Only when the copy's .ai-illuminati.json is byte for byte main's: a copy never picks the
    // command the app runs for it. `none`: it could not run (no command, a changed config); `failed`: the output's end.
    public enum CopyTest: Equatable { case passed, failed(String), none(String) }
    // Why the project cannot test a copy at all (no `test` in main's .ai-illuminati.json); nil: it has one. Checked before
    // anything touches the copy.
    public static func untestable(_ binding: ProjectBinding) -> String? {
        let why = L("프로젝트에 테스트 명령(.ai-illuminati.json의 test)이 없어요.", "The project has no test command (test in .ai-illuminati.json).")
        guard let data = FileManager.default.contents(atPath: binding.root + "/.ai-illuminati.json"), data.count < 64_000,
              let config = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let commands = config["commands"] as? [String: Any],
              let test = commands["test"] as? [String: Any], (test["executable"] as? String)?.hasPrefix("/") == true, test["args"] is [String] else { return why }
        return nil
    }
    // `events`: the test's output line by line while it runs (CopyTestEvent), from the output pipes' threads, one at a time and in
    // order. Its time and stages are recorded under main's root, as project_run records them, for later estimates.
    public static func test(_ binding: ProjectBinding, _ tree: Tree, token: DebateCancellation? = nil, timeout: TimeInterval = 2700,
                            events: ((CopyTestEvent) -> Void)? = nil) -> CopyTest {
        let name = ".ai-illuminati.json"
        guard let mine = FileManager.default.contents(atPath: binding.root + "/" + name) else {
            return .none(L("프로젝트에 테스트 명령(.ai-illuminati.json의 test)이 없어요.", "The project has no test command (test in .ai-illuminati.json)."))
        }
        guard FileManager.default.contents(atPath: tree.path + "/" + name) == mine else {
            return .none(L("사본이 .ai-illuminati.json을 바꿔서 자동으로 테스트하지 않았어요.", "The copy changed .ai-illuminati.json, so it was not tested automatically."))
        }
        let prepared: ProjectCommands.Prepared
        do { prepared = try ProjectCommands.prepare("test", root: tree.path) }
        catch { return .none(L("프로젝트에 테스트 명령(.ai-illuminati.json의 test)이 없어요.", "The project has no test command (test in .ai-illuminati.json).")) }
        let progress = RunProgress(command: "test") { _ in }, gate = NSLock()
        let deadline = Date().addingTimeInterval(timeout)
        do {
            let reply = try ProjectCommands.run(prepared, token: token, deadline: deadline, guarded: true, onLine: { raw in
                gate.lock(); defer { gate.unlock() }   // both pipes call this: one line at a time, in the order it came
                if let text = CopyTestEvent.clean(raw) { progress.line(text) }
                if let events, let event = CopyTestEvent.parse(raw) { events(event) }
            })
            RunTimings.record(root: binding.root, command: "test", progress.finish(reply.status == 0 ? "ok" : "failed", exit: reply.status))
            return reply.status == 0 ? .passed : .failed(String(reply.output.suffix(1500)))
        } catch {
            RunTimings.record(root: binding.root, command: "test", progress.finish(RunProgress.outcome(timedOut: Date() >= deadline, stopped: token?.isCancelled == true), exit: nil))
            return .failed(error.localizedDescription)
        }
    }

    // Merges a tested copy into main: its branch tip still `tip` (what was tested; else it throws), only onto `main` (the
    // main HEAD takeMain put into it); nil: main moved since. As mergeReviewed: the main work tree held, on branch main,
    // clean, no job in it, the copy clean on its branch and not written, inside the refs lock. The tip then descends from main, so it cannot conflict; --no-ff keeps one merge
    // commit that revert can take back. Returns that commit. A busy main (another job writes it, a job runs in main or the copy)
    // waits up to `wait`, tried again every `every` as a chat's seat waits for its folder (`waiting` once, when it starts to);
    // still busy then, or `wait` 0, it throws. Main moving meanwhile is the nil above: the caller takes it in and tests again.
    public static func mergeTested(_ binding: ProjectBinding, _ tree: Tree, tip tested: String, main: String, owned: [String], strict: Bool,
                                   wait: TimeInterval = 0, every: TimeInterval = 5, token: DebateCancellation? = nil, waiting: (() -> Void)? = nil) throws -> String? {
        _ = try project(binding)
        let until = Date().addingTimeInterval(wait)
        var told = false
        while true {
            let busy: Error
            do {
                let held = try ProjectWork.acquire(WorkspaceBinding(roots: binding.linkedRoots, level: .execute))
                defer { ProjectWork.release(held) }
                if JobLink.shared.working(in: binding.root) || JobLink.shared.working(in: tree.path) { busy = fail("main이나 사본에서 작업이 돌고 있어요.", "A job is running in main or in the copy.") }
                else {
                    let tip = try git(["rev-parse", "--verify", "refs/heads/" + tree.branch + "^{commit}"], binding.root, nil)
                    guard tip == tested else { throw fail("테스트하는 동안 사본이 바뀌었어요.", "The copy changed while it was tested.") }
                    guard try isAncestor(main, tip, binding.root, nil) else { return nil }
                    return try merge(binding, tree, sha: tip, owned: owned, reported: true, strict: strict, token: nil, review: nil, onto: main).merged
                }
            } catch where ProjectWork.isBusy(error.localizedDescription) { busy = fail("다른 작업이 main 폴더를 쓰고 있어요.", "Another job is writing the main folder.") }
            guard wait > 0 else { throw busy }
            guard Date() < until, token?.isCancelled != true else {
                let minutes = max(1, Int((wait / 60).rounded()))
                throw fail("main 폴더가 \(minutes)분 동안 계속 바빠서 합치지 못했어요.", "The main folder stayed busy for \(minutes) min, so the copy was not merged.")
            }
            if !told { told = true; waiting?() }
            let next = min(until, Date().addingTimeInterval(every))
            while Date() < next, token?.isCancelled != true { Thread.sleep(forTimeInterval: min(0.2, max(0.01, next.timeIntervalSinceNow))) }
        }
    }

    // "Undo" on an auto-merged card: a new commit that takes the merge back (`git revert -m 1`), never a reset. Only on
    // branch main, clean, with the merge in its history; a revert that does not apply cleanly is aborted. Returns it.
    public static func revertMerge(_ binding: ProjectBinding, _ merge: String) throws -> String {
        _ = try project(binding)
        guard merge.range(of: "^[0-9a-f]{7,64}$", options: .regularExpression) != nil else { throw ProjectError.make("Give the merge commit.") }
        let held = try ProjectWork.acquire(WorkspaceBinding(roots: binding.linkedRoots, level: .execute))
        defer { ProjectWork.release(held) }
        if JobLink.shared.working(in: binding.root) { throw fail("main에서 작업이 돌고 있어요.", "A job is running in main.") }
        return try ProjectWork.withRefs(binding.root) {
            guard try git(["branch", "--show-current"], binding.root, nil) == "main" else { throw fail("main 폴더가 main 브랜치가 아니에요.", "The main folder is not on branch main.") }
            try clean(binding.root, nil, "main 폴더에 커밋하지 않은 변경이 있어 되돌리지 않았어요.", "The main folder has uncommitted changes; nothing was reverted.")
            guard try isAncestor(merge, "HEAD", binding.root, nil),
                  try git(["rev-list", "--parents", "-n", "1", merge], binding.root, nil).split(separator: " ").count == 3 else {
                throw fail("그 합치기 커밋이 main에 없어요.", "That merge commit is not in main.")
            }
            let result = try reply(["revert", "-m", "1", "--no-edit", merge], binding.root, nil)
            if result.status != 0 {
                if try reply(["rev-parse", "-q", "--verify", "REVERT_HEAD"], binding.root, nil).status == 0 { _ = try? git(["revert", "--abort"], binding.root, nil) }
                throw ProjectError.make(L("되돌리기가 main의 뒤 변경과 겹쳐서 하지 않았어요: ", "The revert conflicts with later changes in main; nothing was changed: ") + result.output)
            }
            return try git(["rev-parse", "HEAD"], binding.root, nil)
        }
    }
}
