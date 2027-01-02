import Foundation
import AIAccounts
@testable import AIChat

/// Stable and Beta (main) in a throwaway pair of repositories: switching, going back, never downgrading.
/// The fixture "GitHub" commits directly instead of receiving a push, so this also runs where git push is blocked.
func testUpdateChannels() {
    expect(UpdateChannel.valid(nil) == "stable" && UpdateChannel.valid("beta") == "stable" && UpdateChannel.valid("main") == "main",
           "unknown update channels fall back to stable")
    let pending = ["lastCompanion": "running", "lastCompanionRevision": "one"]
    expect(Updater.mayFinishCompanion(pending, revision: "one") && !Updater.mayFinishCompanion(pending, revision: "two")
           && !Updater.mayFinishCompanion([:], revision: "one"), "only a previously requested swap can finish on a check")
    expect(Updater.companionStatus("warning\ninstalled") == "failed" && Updater.companionStatus("foreign") == "foreign",
           "unknown helper output is never success")
    let chat = UUID(), cleanup = UUID(), userMeeting = UUID(), unknown = UUID()
    let links = [cleanup: cleanup, userMeeting: chat]
    expect(Updater.blockingWork([chat, cleanup, userMeeting, unknown]) { links[$0] } == 3 && Updater.blockingWork([cleanup]) { links[$0] } == 0,
           "the app's own hidden meetings do not hold the update back; chats and meetings the user called do")
    // Blank-room orders between chats (ProjectActivity): each gap alone holds the swap and names itself on the wait line.
    let gaps: [(String, ProjectActivity)] = [("A folder", ProjectActivity(folders: 1)), ("B wake", ProjectActivity(wakes: 1)),
                                             ("C after", ProjectActivity(waiting: 1)), ("D results", ProjectActivity(results: 1))]
    for (gap, activity) in gaps {
        let held = Updater.held(chats: 0, activity: activity)
        expect(held.count == 1 && !held.reason.isEmpty && held.reason == activity.summary, "\(gap): an order in no chat holds the update: \(held)")
    }
    let merging = Updater.held(chats: 0, activity: ProjectActivity(merges: 1))
    expect(merging.count == 1 && (merging.reason.contains("자동 merge 1") || merging.reason.contains("Auto merge 1")), "E auto merge: a copy being merged holds the update: \(merging)")
    expect(Updater.held(chats: 0, activity: ProjectActivity()) == (0, ""), "nothing left: the update goes on")
    let mixed = Updater.held(chats: 3, activity: ProjectActivity(agents: 2, folders: 1, results: 1), other: 1)
    expect(mixed.count == 6 && mixed.reason.split(separator: "·").count == 5, "agents are seat chats and count once; the reason lists each kind: \(mixed)")
    let base = URL(fileURLWithPath: AccountStore.home).appendingPathComponent("illuminati-channels-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: base) }
    let origin = base.appendingPathComponent("origin"), checkout = base.appendingPathComponent("source")
    try! FileManager.default.createDirectory(at: origin, withIntermediateDirectories: true)
    func run(_ folder: URL, _ arguments: [String]) throws -> String {
        let process = Process(), out = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["-C", folder.path, "-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid", "-c", "commit.gpgsign=false"] + arguments
        process.environment = ["PATH": "/usr/bin:/bin", "HOME": base.path, "GIT_CONFIG_NOSYSTEM": "1", "GIT_TERMINAL_PROMPT": "0"]
        process.standardOutput = out; process.standardError = out
        try process.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard process.terminationStatus == 0 else { throw Updater.Failure(description: "git \(arguments.first ?? ""): \(text)") }
        return text
    }
    func github(_ arguments: String...) -> String { try! run(origin, arguments) }
    func commit(_ text: String) -> String {
        try! text.write(to: origin.appendingPathComponent("file.txt"), atomically: true, encoding: .utf8)
        _ = github("add", "file.txt"); _ = github("commit", "-q", "-m", text)
        return github("rev-parse", "HEAD")
    }
    let git: ChannelStep.Git = { arguments, _ in try run(checkout, arguments) }
    func branch() -> String { try! git(["rev-parse", "--abbrev-ref", "HEAD"], 60) }
    func look(_ channel: String, _ revision: String) -> ChannelStep { try! ChannelStep.look(branch: channel, revision: revision, git: git) }

    _ = github("init", "-q", "-b", "stable")
    let a = commit("A")
    _ = github("branch", "main")
    _ = github("checkout", "-q", "main")
    let b = commit("B")
    _ = try! run(base, ["clone", "-q", "--branch", "stable", "--single-branch", origin.path, checkout.path])

    expect(look("stable", a).outcome == .current, "stable app on stable: up to date")
    // A local build GitHub does not have is never compared, so never "updated" to an older version.
    expect(look("stable", String(repeating: "0", count: 40)).outcome == .localBuild, "an unpushed local build waits instead of installing stable")
    expect(UpdateChannel.proceeds(started: "main", now: "main") && UpdateChannel.proceeds(started: nil, now: "stable")
           && !UpdateChannel.proceeds(started: "main", now: "stable"), "an install stops when the channel changed before the swap")
    let beta = look("main", a)
    expect(beta.outcome == .newer && beta.new == b && beta.switching, "Beta finds main from a single-branch stable checkout")
    expect(!beta.mainUnchanged(revision: a, git: git), "main changes require the main build")
    try! beta.advance(git)
    expect(branch() == "main" && (try! git(["rev-parse", "HEAD"], 60)) == b, "the checkout follows the chosen channel")
    beta.restore(git)
    expect(branch() == "stable" && (try! git(["rev-parse", "HEAD"], 60)) == a, "failed tests or build put the checkout back")
    try! beta.advance(git)
    expect(look("main", b).outcome == .current, "beta app on main: up to date")
    expect(look("stable", b).outcome == .ahead, "back to Stable never installs an older version")
    _ = github("checkout", "-q", "stable"); _ = github("merge", "-q", "--ff-only", "main")
    let c = commit("C")
    let caught = look("stable", b)
    expect(caught.outcome == .newer && caught.new == c && caught.switching, "Stable updates once it catches up")
    try! caught.advance(git)
    expect(branch() == "stable" && look("stable", c).outcome == .current, "the checkout is back on stable")
    _ = github("checkout", "-q", "main")
    expect(look("main", c).outcome == .ahead, "Beta behind the running app waits too")
    _ = github("merge", "-q", "--ff-only", "stable")
    let apps = origin.appendingPathComponent("apps/fixture")
    try! FileManager.default.createDirectory(at: apps, withIntermediateDirectories: true)
    try! "companion".write(to: apps.appendingPathComponent("source"), atomically: true, encoding: .utf8)
    _ = github("add", "apps"); _ = github("commit", "-qm", "only a companion changed")
    let companion = look("main", c)
    expect(companion.mainUnchanged(revision: c, git: git), "companion alone needs no main build")
    try! companion.advance(git)
    let again = look("main", c)
    expect(again.old == again.new && again.mainUnchanged(revision: c, git: git),
           "after a companion update only installed inputs need checking")
    expect(look("main", again.new).mainUnchanged(revision: again.new, git: git),
           "same revision can repair a missing companion")
    _ = commit("main changed again")
    expect(!look("main", c).mainUnchanged(revision: c, git: git), "a later main change still updates the binary")
    _ = try! git(["checkout", "-q", "-b", "local"], 60)
    expect(look("stable", c).outcome == .otherBranch, "a checkout on another branch is left alone")
    let now = Date()
    var progress = UpdateProgress()
    progress.move(to: 3, at: now)
    progress.waitForWork(at: now, retry: Updater.retry)
    expect(Updater.retry == 10 && progress.waiting && progress.stage == 3, "prepared updates wait only at the app replacement step")
    expect(progress.waitNextAt!.timeIntervalSince(now) == 10, "waiting publishes a ten-second next check time")
    expect(progress.summary(at: now.addingTimeInterval(2)).contains("8"), "prepared update shows a live countdown")
    progress.waitForWork(at: now.addingTimeInterval(10), retry: Updater.retry)
    expect(progress.waitCheckedAt == now.addingTimeInterval(10) && progress.stage == 3, "rechecking preserves prepared progress")
    progress.waitForWork(at: now, retry: Updater.retry, reason: mixed.reason)
    expect(progress.summary(at: now).hasSuffix(" · " + mixed.reason), "the wait line says what it waits for: \(progress.summary(at: now))")
    expect(Updater.describe(["status": "waiting", "reason": mixed.reason]).contains(mixed.reason), "so does the status line")
    print("PASS: update channels (Stable and Beta from a single-branch checkout, switching, restore after failure, never downgrading, unpushed local builds wait, a changed channel stops the install)")
}
