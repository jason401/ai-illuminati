import Foundation
import AIChatRecords
import AILocalization
import AIProjects
import AIRuntime
import AIWorkspace

// How a split's sub-rooms run (docs/AICHAT_INTERNAL_PLAN.md 7, E5d): their hidden chats, their places in line, the join
// turn and Stop going down to them. It coordinates several runs, so it sits beside RunScheduler on the host Discussion
// (`splits`, made on first use; a worker never has one). The records stay in SplitStore; `splitRecords` and `splitPlans`
// stay on Discussion for the screens (E5d (1/2)). What it needs of the chat comes through `SplitSchedulerHost`.
protocol SplitSchedulerHost: AnyObject {
    var conversations: [Conversation] { get set }
    var navigation: ChatNavigation { get }
    var runningRooms: Set<UUID> { get }
    var stoppingRooms: Set<UUID> { get set }
    var importingMaterials: Bool { get }
    func conversation(_ room: UUID) -> Conversation
    func change(_ id: UUID, save: Bool, _ edit: @escaping (inout Conversation) -> Void)
    func startTurn(room id: UUID, question: String, mentioned: [String], images: [ChatImage], forced: RouteChoice?, extra: String) -> String?
    func runToken(_ room: UUID) -> DebateCancellation?
    func splitCard(_ main: UUID, headline: String, text: String, failed: Bool)
}

final class SplitScheduler {
    private weak var host: (any SplitSchedulerHost)?
    // Sub-rooms approved but not answering yet, in order: their places are kept from other chats and TODOs.
    var subWaiting: [(room: UUID, question: String)] = []
    var joinWaiting: Set<UUID> = []                  // main rooms whose join turn found no free place yet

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
        host.conversations.append(room)
        ChatStore.save(room)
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
        while let next = subWaiting.first, host.runningRooms.count < Discussion.maxRunning, !host.importingMaterials {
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
        if let link = host.conversation(room).subOf {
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
            }
            checkJoin(link.room)
        } else if stopped {
            stopSplits(of: room, why: L("메인방을 멈춰서 하위방도 멈췄어요.", "The main room was stopped, so its sub-rooms stopped too."))
        } else {
            checkJoin(room)
        }
        drainSubs()
        for waiting in joinWaiting where waiting != room { checkJoin(waiting) }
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
            host?.splitCard(main, headline: L("하위방 멈춤 · 작업 폴더는 남김", "Sub-rooms stopped · work trees kept"),
                            text: why + "\n\n" + L("작업 폴더와 브랜치는 그대로 있어요. 이어하기 또는 버리기를 고를 수 있어요.", "Their work trees and branches stay. You can continue or discard them."),
                            failed: false)
        }
    }
    func stopSub(_ room: UUID) {
        subWaiting.removeAll { $0.room == room }
        guard let host else { return }
        host.change(room, save: true) { $0.queued = nil }
        if host.runningRooms.contains(room), let token = host.runToken(room) { host.stoppingRooms.insert(room); token.cancel() }
    }

    // Once per split: every part ended (reported, blocked, failed, cancelled), no sub-room answering, the main room not
    // answering and its AI not told yet (delegate_result). Marked in the record before the turn starts, so a second
    // report or a restart never adds another; without a free place it is tried again when one frees.
    func checkJoin(_ main: UUID) {
        guard let host, host.conversations.contains(where: { $0.id == main }) else { joinWaiting.remove(main); return }
        guard !host.runningRooms.contains(main) else { return }
        for split in SplitStore.shared.splits(main) where !split.closed && !split.joinAdded && !split.delivered && !split.paused && split.finished {
            guard split.parts.contains(where: { $0.state != .merged }),
                  !split.parts.contains(where: { part in host.runningRooms.contains(part.room) || subWaiting.contains { $0.room == part.room } }) else { continue }
            SplitStore.shared.change(main, split.id) { $0.joinAdded = true }
            let question = L("하위 작업 결과가 도착했어요. 합쳐 주세요.", "The sub-rooms' results have arrived. Please merge them.")
            let extra = "[Sub-rooms ended]\n" + split.report() + "\nMerge each reported part with git_merge_sub, run the full test, then git_push. delegate_result gives the same."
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
}
