import Foundation
import AIAccounts
import AIChatRecords
import AILocalization
import AIProjects
import AIRuntime
import AIWorkspace

// How a split's sub-rooms run (docs/AICHAT_INTERNAL_PLAN.md 7, E5d): their hidden chats, their places in line, the join
// turn and Stop going down to them, the cards, Continue and Discard, the clean-up after a push and the check on start.
// It coordinates several runs, so it sits beside RunScheduler on the host Discussion (`splits`, made on first use; a
// worker never has one: what a worker needs is static). The records stay in SplitStore; `splitRecords` and `splitPlans`
// stay on Discussion for the screens (E5d). What it needs of the chat comes through `SplitSchedulerHost`.
protocol SplitSchedulerHost: AnyObject {
    var conversations: [Conversation] { get }
    var navigation: ChatNavigation { get }
    var runningRooms: Set<UUID> { get }
    var hasSubRoomSlot: Bool { get }
    func conversation(_ room: UUID) -> Conversation
    func addChat(_ chat: Conversation)
    func change(_ id: UUID, save: Bool, _ edit: @escaping (inout Conversation) -> Void)
    func startTurn(room id: UUID, question: String, mentioned: [String], images: [ChatImage], forced: RouteChoice?, extra: String) -> String?
    func stop(room: UUID) -> String?
    func changeTurn(_ id: UUID, _ index: Int, save: Bool, _ edit: @escaping (inout ChatTurn) -> Void)
    func enqueue(_ message: QueuedMessage, room: UUID)
}

final class SplitScheduler {
    private weak var host: (any SplitSchedulerHost)?   // weak: blocks that hold the scheduler (splitCard's apply, discardSplitLater) can outlive the host
    // Sub-rooms approved but not answering yet, in order: their places are kept from other chats and TODOs.
    var subWaiting: [(room: UUID, question: String)] = []
    var joinWaiting: Set<UUID> = []                  // main rooms whose join turn found no free place yet
    // A part reported and its turn ended (CopyAutoMerge.partReported), and the copies the app is merging now: the join
    // turn waits for those. Set by the host Discussion.
    var reported: (SubRoomLink) -> Void = { _ in }
    var merging: () -> Set<String> = { [] }

    init(host: any SplitSchedulerHost) { self.host = host }

    // A hidden chat for part `part` of split `split` (on the main thread): attached to the main room like a meeting, with
    // the main room's lock and full auto setting; it writes only its own work tree, the main repository is read only.
    func openSubRoom(_ part: Split.Part, split: Split, turn: UUID) {
        guard let host, let tree = part.tree, var project = try? ProjectProcess.inspect(tree.path) else { return }
        let main = host.conversation(split.room)
        project.id = main.workspace?.project?.id   // the work tree belongs to the main room's project
        var room = Conversation(id: part.room)
        room.title = L("하위방 \(part.n): ", "Sub-room \(part.n): ") + String(part.goal.prefix(40))
        room.meetingOf = MeetingLink(room: split.room, turn: turn)
        room.subOf = SubRoomLink(room: split.room, split: split.id, n: part.n)
        room.enterpriseLock = main.enterpriseLock
        room.workspace = WorkspaceBinding(roots: [WorkspaceRoot(path: tree.path, directory: true, writable: true), WorkspaceRoot(path: split.repo, directory: true)],
                                          project: project, fullAuto: main.workspace?.fullAuto)
        var config = ChatConfiguration()
        config.mode = 0; config.modeVersion = 2; config.soloAccountID = part.account
        room.configuration = config
        host.addChat(room)
        host.navigation.childrenClosed.remove(split.room)
    }

    // A sub-room's turn, or a place in line for one (main thread). Sub-rooms keep the places they were approved with:
    // waiting ones count against other chats and TODOs (startTurn, maxAnswering), never against each other.
    func queueSub(_ room: UUID, question: String) {
        subWaiting.removeAll { $0.room == room }
        subWaiting.append((room, question))
        drainSubs()
    }
    func drainSubs() {
        guard let host else { return }
        while let next = subWaiting.first, host.hasSubRoomSlot {
            subWaiting.removeFirst()
            guard let link = host.conversation(next.room).subOf, host.conversations.contains(where: { $0.id == next.room }) else { continue }
            let account = host.conversation(next.room).configuration?.soloAccountID
            if let reason = host.startTurn(room: next.room, question: next.question, mentioned: account.map { [$0] } ?? [], images: [], forced: .work, extra: "") {
                SplitStore.shared.changePart(link) { $0.state = .failed; $0.error = reason; $0.live = false }
            } else {
                SplitStore.shared.changePart(link) { $0.state = .running; $0.live = true; $0.question = nil; $0.error = nil; $0.started = Date(); $0.finished = nil }
            }
        }
    }

    // A chat's turn ended (main thread, after its queue had its go): a sub-room's part ends with it, a main room
    // stopped stops its sub-rooms, and a main room whose sub-rooms all ended gets its join turn.
    func splitTurnEnded(_ room: UUID, stopped: Bool) {
        guard let host else { return }
        let parent = host.conversation(room).subOf
        if let link = parent {
            if !host.runningRooms.contains(room) {
                let error = host.conversation(room).turns.last?.error
                SplitStore.shared.changePart(link) { part in
                    part.live = false
                    part.finished = part.finished ?? Date()
                    if part.state == .running {
                        if stopped { part.state = .cancelled }
                        else { part.state = .failed; part.error = error ?? "The sub-room's turn ended without sub_report." }
                    }
                }
                if !stopped { reported(link) }
            }
            checkJoin(link.room)
        } else if stopped {
            stopSplits(of: room, why: L("메인방을 멈춰서 하위방도 멈췄어요.", "The main room was stopped, so its sub-rooms stopped too."))
        } else {
            checkJoin(room)
        }
        drainSubs()
        // The parent just tried to join. If the slot was taken, retry on the next release.
        for waiting in joinWaiting where waiting != room && waiting != parent?.room { checkJoin(waiting) }
    }

    // Stop goes down to the sub-rooms: each running or waiting one stops, its work tree stays, and the split waits for the
    // user (Continue or Discard on the card; no join turn meanwhile).
    func stopSplits(of main: UUID, why: String) {
        var stoppedAny = false
        for split in SplitStore.shared.splits(main) where split.active {
            for part in split.parts {
                stopSub(part.room)
                if !part.ended { stoppedAny = true }
            }
            SplitStore.shared.change(main, split.id) { s in
                s.paused = true
                for i in s.parts.indices where !s.parts[i].ended { s.parts[i].state = .cancelled }
            }
        }
        if stoppedAny {
            splitCard(main, headline: L("하위방 멈춤 · 작업 폴더는 남김", "Sub-rooms stopped · work trees kept"),
                       text: why + "\n\n" + L("작업 폴더와 브랜치는 그대로 있어요. 이어하기 또는 버리기를 고를 수 있어요.", "Their work trees and branches stay. You can continue or discard them."),
                       failed: false)
        }
    }
    func stopSub(_ room: UUID) {
        subWaiting.removeAll { $0.room == room }
        guard let host else { return }
        host.change(room, save: true) { $0.queued = nil }
        _ = host.stop(room: room)
    }

    // Once per split: every part ended (reported, blocked, failed, cancelled), no sub-room answering, none being merged
    // by the app (CopyAutoMerge), the main room not answering and its AI not told yet (delegate_result). Marked in the
    // record before the turn starts, so a second report or a restart never adds another; without a free place it is
    // tried again when one frees. Parts the app merged count as news: the main room runs the full test and pushes.
    func checkJoin(_ main: UUID) {
        guard let host, host.conversations.contains(where: { $0.id == main }) else { joinWaiting.remove(main); return }
        guard !host.runningRooms.contains(main) else { return }
        let merging = merging()
        for split in SplitStore.shared.splits(main) where !split.closed && !split.joinAdded && !split.delivered && !split.paused && split.finished {
            guard split.parts.contains(where: { part in
                      if case .autoMerged = part.review { return true }
                      return part.state != .merged
                  }),
                  !split.parts.contains(where: { part in host.runningRooms.contains(part.room) || subWaiting.contains { $0.room == part.room } || part.tree.map { merging.contains($0.path) } == true }) else { continue }
            SplitStore.shared.change(main, split.id) { $0.joinAdded = true }
            let question = L("하위 작업 결과가 도착했어요. 검토해 주세요.", "The sub-rooms' results have arrived. Please review them.")
            let extra = "[Sub-rooms ended]\n" + split.report() + "\nSummarize the results. The app merged the parts marked auto-merged into main after their tests passed;"
                + " the others wait on their cards for the user. Do not merge into main yourself. If main got merges, run the full test, then git_push. delegate_result gives the same."
            if host.startTurn(room: main, question: question, mentioned: [], images: [], forced: .work, extra: extra) != nil {
                SplitStore.shared.change(main, split.id) { $0.joinAdded = false }
                joinWaiting.insert(main)
            } else {
                SplitStore.shared.change(main, split.id) { $0.delivered = true }
                joinWaiting.remove(main)
            }
            return
        }
        joinWaiting.remove(main)
    }

    // The AIs for the parts: Claude/Codex/Gemini accounts the app may pick here (MeetingRun.autoTeam's AutoPick rule: most usage left,
    // one of each kind first), with at least AutoPick.threshold of the 5-hour limit left; others than the main room's AI
    // first. Fewer AIs than parts: they take the parts in turn.
    static func subTeam(_ count: Int, asker: String?, model: any ChatSettings, allowed: (Account) -> Bool) -> [Account] {
        let able = model.accounts.filter { $0.isCloud }
        func pick(_ from: [Account]) -> [Account] {
            MeetingRun.autoTeam(from, usage: model.latestUsage, most: count, picks: model.autoTeamPicks, allowed: allowed)
                .filter { AutoPick.fiveHour(model.latestUsage[$0.id]) >= AutoPick.threshold }
        }
        var team = pick(able.filter { $0.id != asker })
        if team.count < count { team += pick(able).filter { account in !team.contains { $0.id == account.id } } }
        return Array(team.prefix(count))
    }

    // After delegate_plan was approved and the work trees made (main thread): the hidden chats, the card on the main room
    // saying how it was approved, then their turns in line.
    func openSplit(_ made: Split, plan: String, turn: UUID?) {
        guard let host else { return }
        let turnID = turn ?? host.conversation(made.room).turns.last?.id ?? UUID()
        for part in made.parts where part.state == .ready { openSubRoom(part, split: made, turn: turnID) }
        splitCard(made.room, headline: L("하위 작업 나눔 · ", "Work split · ") + (made.auto ? L("자동 승인됨", "approved automatically") : L("승인됨", "approved")),
                  text: plan + (made.auto ? "\n\n" + L("완전 자동이라 자동 승인됐어요.", "Approved automatically (full auto).") : ""))
        for part in made.parts where part.state == .ready { queueSub(part.room, question: Split.subQuestion(part)) }
    }

    // A note on the main room's latest message (main thread or not): the split's card, stops, restart findings.
    func splitCard(_ main: UUID, headline: String, text: String, failed: Bool = false) {
        guard let host else { return }   // held until the card is saved on the main thread
        let apply = {
            guard let index = host.conversations.first(where: { $0.id == main })?.turns.indices.last else { return }
            var card = ChatTurn.Entry(round: 1, speaker: L("하위방", "Sub-rooms"), text: text, failed: failed)
            card.headline = headline
            host.changeTurn(main, index, save: true) { $0.peerNotes = ($0.peerNotes ?? []) + [card] }
        }
        if Thread.isMainThread { apply() } else { DispatchQueue.main.async(execute: apply) }
    }

    // A message for a sub-room (main thread), from its main room's AI or the user's card: read in its running answer, or
    // it starts again with it. Kept on the card as "→ sent to part n". nil: no work left there to steer.
    func messageSub(_ link: SubRoomLink, _ message: String, from: String, review: Bool = false) -> String? {
        guard let host, let part = SplitStore.shared.split(link.room, link.split)?.parts.first(where: { $0.n == link.n }),
              part.tree != nil, !part.removed, part.state != .merged else { return nil }
        if review && host.conversations.first(where: { $0.id == part.room })?.subOf != link { return nil }
        let said = from + message
        SplitStore.shared.changePart(link) { $0.sent = Array((($0.sent ?? []) + [String(message.prefix(300))]).suffix(20)) }
        if host.runningRooms.contains(part.room) {
            host.enqueue(review ? .review(said) : QueuedMessage(text: said), room: part.room)
            return "Sent; sub-room \(link.n) reads it in its answer or its next turn."
        }
        SplitStore.shared.changePart(link) { $0.state = .ready; $0.question = nil }
        SplitStore.shared.change(link.room, link.split) { $0.paused = false; $0.delivered = false }
        // A part waiting for a slot still needs its original instructions and earlier reviews.
        if review, let i = subWaiting.firstIndex(where: { $0.room == part.room }) {
            subWaiting[i].question += "\n\n" + said
        } else {
            queueSub(part.room, question: said)
        }
        if review && !host.runningRooms.contains(part.room) && !subWaiting.contains(where: { $0.room == part.room }) {
            return nil
        }
        return "Sub-room \(link.n) starts again with your message."
    }
    // Stops one sub-room (main thread); its work tree stays.
    func cancelSub(_ link: SubRoomLink) {
        guard let part = SplitStore.shared.split(link.room, link.split)?.parts.first(where: { $0.n == link.n }) else { return }
        stopSub(part.room)
        SplitStore.shared.changePart(link) { if !$0.ended { $0.state = .cancelled } }
    }

    // "Continue" on the card: the stopped or failed parts run again in their work trees (a turn each, places as when approved).
    // A failed part may come after its join turn was already put in (a failure does not pause the split), so the join
    // mark is cleared too, else the parts' new reports never get one; nothing to run again changes nothing.
    func resumeSplit(_ main: UUID, _ id: String) {
        guard let split = SplitStore.shared.split(main, id), !split.closed else { return }
        let parts = split.parts.filter(canRestart)
        guard !parts.isEmpty else { return }
        SplitStore.shared.change(main, id) { $0.paused = false; $0.delivered = false; $0.joinAdded = false }
        for part in parts {
            SplitStore.shared.changePart(SubRoomLink(room: main, split: id, n: part.n)) { $0.state = .ready }
            queueSub(part.room, question: part.state == .failed
                ? L("끝나지 않은 하위 작업을 이어서 하고, 끝나면 sub_report로 보고해 주세요.", "Please continue the sub-room's unfinished work and end with sub_report.")
                : L("멈췄던 하위 작업을 이어서 해 주세요.", "Please continue the sub-room's work that was stopped."))
        }
        checkJoin(main)
    }
    func canRestart(_ part: Split.Part) -> Bool { part.restartable && host?.conversations.contains { $0.id == part.room } == true }
    func canResume(_ split: Split) -> Bool { split.parts.contains(where: canRestart) }
    // "Discard" on the card or in the inbox: off the main thread, problems as a card in the main room.
    func discardSplitLater(_ main: UUID, _ id: String) {
        DispatchQueue.global(qos: .userInitiated).async {
            let problems = Self.discardSplit(main, id)
            if !problems.isEmpty {
                self.splitCard(main, headline: L("버리지 못한 작업 폴더", "Work trees not discarded"), text: problems.joined(separator: "\n"), failed: true)
            }
        }
    }
    // "Discard" on the card (call off the main thread): the work trees and branches of parts not merged go (SubWork.discard).
    // Returns the problems; their trees stay.
    static func discardSplit(_ main: UUID, _ id: String) -> [String] {
        guard let split = SplitStore.shared.split(main, id), let binding = try? ProjectProcess.inspect(split.repo) else { return ["The repository was not found."] }
        var problems: [String] = []
        for part in split.parts where !part.removed && !part.live {
            let link = SubRoomLink(room: main, split: id, n: part.n)
            // No tree saved (the app quit right after making it): what Git and the folder show is discarded too.
            let left = part.tree == nil ? try? SubWork.leftover(binding, split: id, n: part.n) : nil
            let found = left.flatMap { l in l.exists || l.listed != nil || l.branch ? SubWork.Tree(path: l.listed ?? l.path, branch: SubRoomLink.branch(id, part.n), base: "") : nil }
            guard let tree = part.tree ?? found else { SplitStore.shared.changePart(link) { $0.removed = true; if !$0.ended { $0.state = .cancelled } }; continue }
            do {
                let tip = try SubWork.discard(binding, tree)
                SplitStore.shared.changePart(link) { $0.removed = true; if $0.state != .merged { $0.state = .cancelled }; $0.error = tip.map { "discarded; last commit \($0)" } }
            } catch { problems.append("sub-room \(part.n): " + error.localizedDescription) }
        }
        SplitStore.shared.change(main, id) { $0.closed = $0.parts.allSatisfy(\.removed) }
        return problems
    }

    // After the main room's turn pushed: the parts merged into what was pushed lose their work trees and branches
    // (SubWork.remove checks merged, pushed and clean itself). On the worker, off the main thread, so static.
    static func cleanupSplits(_ main: UUID, binding: ProjectBinding) {
        for split in SplitStore.shared.splits(main) where !split.closed {
            for part in split.parts where !part.removed && !part.live && [.merged, .reported, .conflict].contains(part.state) {
                guard let tree = part.tree, (try? SubWork.remove(binding, tree)) != nil else { continue }
                SplitStore.shared.changePart(SubRoomLink(room: main, split: split.id, n: part.n)) { $0.removed = true; $0.state = .merged }
            }
            SplitStore.shared.change(main, split.id) { $0.closed = $0.parts.allSatisfy(\.removed) }
        }
    }

    // On start (docs/SUBROOM_PLAN.md 6): no split goes on by itself. Each record of a known chat is checked against Git:
    // the repository moved, a merge left half done, a work tree whose folder is gone or a folder Git does not list, parts
    // that were running (now stopped), parts merged and pushed but not cleaned up (cleaned now), and splits left over a day.
    // Each finding is a card on the main room, once. Off the main thread; returns the cards' texts (tests).
    @discardableResult
    func recoverSplits(known: Set<UUID>, now: Date = Date()) -> [String] {
        var cards: [String] = []
        for main in SplitStore.shared.rooms() where known.contains(main) {
            for split in SplitStore.shared.splits(main) where !split.closed {
                var found: [(key: String, text: String)] = []
                let binding = try? ProjectProcess.inspect(split.repo)
                guard let binding, binding.common == split.common else {
                    found.append(("lost", L("하위 작업의 저장소를 찾을 수 없어요(옮겨졌거나 지워짐): \(split.repo). 기록과 작업 폴더는 그대로 두었어요.",
                                            "The split's repository was not found (moved or deleted): \(split.repo). The record and work trees stay as they are.")))
                    note(main, split, found, into: &cards); continue
                }
                if SubWork.halfMerged(binding) {
                    found.append(("merge", L("메인 작업 폴더에 끝나지 않은 merge가 있어요(MERGE_HEAD). 직접 끝내거나(git merge --continue) 되돌려(git merge --abort) 주세요.",
                                             "The main work tree has a merge left half done (MERGE_HEAD). Finish it (git merge --continue) or abort it (git merge --abort).")))
                }
                for part in split.parts where !part.removed {
                    let link = SubRoomLink(room: main, split: split.id, n: part.n)
                    if let tree = part.tree, [.merged, .reported, .conflict].contains(part.state), (try? SubWork.remove(binding, tree)) != nil {
                        SplitStore.shared.changePart(link) { $0.removed = true; $0.state = .merged; $0.live = false }
                        found.append(("cleaned-\(part.n)", L("하위방 \(part.n)은 합쳐져 push까지 됐는데 정리 전에 앱이 꺼졌어요. 작업 폴더와 브랜치를 정리했어요.",
                                                           "Sub-room \(part.n) was merged and pushed, but the app quit before cleaning up. Its work tree and branch are removed now.")))
                        continue
                    }
                    let left = try? SubWork.leftover(binding, split: split.id, n: part.n)
                    let interrupted = !part.ended || part.live
                    if interrupted { SplitStore.shared.changePart(link) { $0.live = false; if !$0.ended { $0.state = .cancelled } } }
                    guard let left else { continue }
                    if !left.exists && (part.tree != nil || left.listed != nil || left.branch) {
                        found.append(("gone-\(part.n)", L("하위방 \(part.n)의 작업 폴더가 사라졌어요\(left.branch ? " (브랜치 \(SubRoomLink.branch(split.id, part.n))는 남아 있음)" : ""). 버리기로 기록을 정리할 수 있어요.",
                                                        "Sub-room \(part.n)'s work tree folder is gone\(left.branch ? " (branch \(SubRoomLink.branch(split.id, part.n)) remains)" : ""). Discard clears the record.")))
                        SplitStore.shared.changePart(link) { $0.error = "work tree folder gone" }
                    } else if left.exists && left.listed == nil {
                        found.append(("folder-\(part.n)", L("하위방 \(part.n)의 폴더는 있는데 Git이 작업 폴더로 알지 못해요: \(left.path). 그 안의 파일을 확인한 뒤 버리기를 골라 주세요.",
                                                          "Sub-room \(part.n)'s folder exists but Git does not list it as a work tree: \(left.path). Check its files, then pick Discard.")))
                    } else if left.merging {
                        found.append(("submerge-\(part.n)", L("하위방 \(part.n)의 작업 폴더에 끝나지 않은 merge가 있어요(최신 메인 넣기 중 멈춤). 이어하면 그 AI가 충돌을 풀어요.",
                                                            "Sub-room \(part.n)'s work tree has a merge left half done (taking in main). Continue lets its AI resolve it.")))
                    } else if interrupted && left.exists {
                        found.append(("stopped-\(part.n)", L("앱이 다시 시작해서 하위방 \(part.n)이 멈췄어요. 작업 폴더는 남아 있어요. 이어하기 또는 버리기를 고를 수 있어요.",
                                                           "The app restarted, so sub-room \(part.n) stopped. Its work tree stays. You can continue or discard it.")))
                    }
                }
                let after = SplitStore.shared.split(main, split.id) ?? split
                if after.parts.contains(where: { $0.state == .cancelled && !$0.removed }) { SplitStore.shared.change(main, split.id) { $0.paused = true } }
                SplitStore.shared.change(main, split.id) { $0.closed = $0.parts.allSatisfy(\.removed) }
                if !(SplitStore.shared.split(main, split.id)?.closed ?? true), now.timeIntervalSince(split.created) > 86_400 {
                    found.append(("stale", L("하루 넘게 정리되지 않은 하위 작업이 있어요(분할 \(split.id)). 합치거나 버려 주세요.",
                                             "A split has been left unfinished for over a day (split \(split.id)). Merge or discard it.")))
                }
                note(main, split, found, into: &cards)
            }
        }
        return cards
    }
    private func note(_ main: UUID, _ split: Split, _ found: [(key: String, text: String)], into cards: inout [String]) {
        let fresh = found.filter { !split.noticed.contains($0.key) }
        guard !fresh.isEmpty else { return }
        SplitStore.shared.change(main, split.id) { $0.noticed += fresh.map(\.key) }
        let text = fresh.map { "- " + $0.text }.joined(separator: "\n")
        cards.append(text)
        splitCard(main, headline: L("하위 작업 확인 · 분할 ", "Sub-room check · split ") + split.id, text: text)
    }
}
