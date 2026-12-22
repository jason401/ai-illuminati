import Foundation
import Cocoa
import AIAccounts
import AIChatRecords
import AILocalization
import AISpaces
import AIRuntime
import AIWorkspace
import AIProjects

// The discussion: 1) everyone answers on their own, 2) everyone reads the others and improves
// their answer once, 3) one AI (the one with the most usage left) writes the final answer,
// 4) that AI updates the conversation's short summary, which is the context for the next question.
// The chat rules from Settings go at the top of every message.
public final class Discussion: ObservableObject {
    @Published public var conversations: [Conversation] {
        didSet {
            guard host == nil, conversations.count < oldValue.count else { return }
            let known = Set(conversations.map(\.id))
            pruneClosedNotesPanels(keeping: known)
            if let room = ChatNotes.shared.room, !known.contains(room), oldValue.contains(where: { $0.id == room }) {
                ChatNotes.shared.discard()
            }
        }
    }
    @Published public var currentID: UUID {
        // Coming back to a chat starts again from its latest turns.
        didSet {
            if currentID != oldValue {
                notesPanelOpened = false; answersPanel = nil
                closeFind(); showLatestTurns(); pickedRoute = nil; splitSeen(currentID)
            }
        }
    }
    // The answer shown in the right "Answers" panel: a summed-up turn's chip (ChatWindow.swift DigestChips). Not saved.
    struct AnswersPanelTarget: Equatable {
        let turnID: UUID
        var speaker: String
        var openedByFind = false
    }
    @Published var answersPanel: AnswersPanelTarget?
    // The same chip again closes it; another chip shows that answer instead.
    func showAnswer(turn: UUID, speaker: String) {
        let target = AnswersPanelTarget(turnID: turn, speaker: speaker)
        answersPanel = answersPanel?.turnID == turn && answersPanel?.speaker == speaker ? nil : target
    }
    func showLatestTurns() {
        shownTurns = Self.turnPage; reachedBottom = false; loadingEarlier = false; earlierRowInView = false
        jumpTurn = nil
        transcriptGeneration += 1
    }
    @Published public var importingMaterials = false
    @Published public private(set) var stoppingJobsForDeletion = false
    @Published public var viewingRemote: RemoteViewing?   // a chat from another Mac, shown read only
    @Published public var viewingAssistant = false
    @Published public var viewingBoard = false            // the TODO board in place of the chat (Todo.swift)
    @Published var viewingSpace: String?           // a Space in place of the chat (SpaceView.swift)
    @Published public var boardProject: String?           // the board shows only this project (SidebarProjects.key); nil = all
    @Published var boardTab: BoardTab = .todo       // a project's folder: its Project info (ProjectInfoView.swift) or its whole TODO board
    // Several chats can work at once. Each sent message runs on its own worker (a Discussion with `host`
    // set and only that chat), so the run state below (active…, pictures, cancellation) is per chat; the
    // worker hands every change back to the host, which the window shows.
    static let maxRunning = 5
    public var hasWorkSlot: Bool { host == nil && !importingMaterials && runningRooms.count + subWaiting.count < Self.maxRunning }
    @Published public var runningRooms: Set<UUID> = []
    @Published public var stoppingRooms: Set<UUID> = []
    // Chats whose answer ended while you were elsewhere, not opened since (UnreadChats.swift): room → when it ended.
    @Published var unreadRooms: [UUID: Date] = [:]
    // Messages sent while a chat answers (PendingInputs.swift): written into the running answer when it can read them
    // (steering, one Claude answering alone), else queued in the chat (Conversation.queued) and sent together at the end.
    var steer: SteerChannel?                        // a worker: its answer's channel (nil: nothing can be written into it)
    var steers: [UUID: SteerChannel] = [:]          // the host: each running chat's channel
    @Published var steering: [UUID: [(message: QueuedMessage, text: String)]] = [:]   // offered to the answer, not read yet
    private var sendAfterStop: Set<UUID> = []       // "Send now": the stopped answer's queue goes at once
    // Sub-rooms (Delegate.swift) approved but not answering yet, in order: their places are kept from other chats and TODOs.
    var subWaiting: [(room: UUID, question: String)] = []
    var joinWaiting: Set<UUID> = []                  // main rooms whose join turn found no free place yet
    // The splits as the cards and the sidebar show them (SubRoomViews.swift): read again on each SplitStore change, and
    // a split waiting for the user's card by its approval request.
    @Published var splitRecords: [UUID: [Split]] = [:]
    @Published var splitPlans: [UUID: Split] = [:]
    var agentSavedAt: [UUID: Date] = [:]
    @Published var splitPlanShown: Set<String> = []   // approved split cards unfolded by the user
    var splitWatch: NSObjectProtocol?
    var jobEnded: NSObjectProtocol?   // job_start's end, as a line in the chat (linkChatTools)
    weak var host: Discussion?
    private var workers: [UUID: Discussion] = [:]
    // For the open chat (a worker: always its own chat).
    var running: Bool {
        get { host != nil || runningRooms.contains(currentID) }
        set { if newValue { runningRooms.insert(currentID) } else { runningRooms.remove(currentID) } }
    }
    var stopping: Bool {
        get { stoppingRooms.contains(currentID) }
        set { if newValue { stoppingRooms.insert(currentID) } else { stoppingRooms.remove(currentID) } }
    }
    public var anyRunning: Bool { !runningRooms.isEmpty }
    var runCancellation: DebateCancellation?
    // A worker: when the reply so far was last saved while it was written (changeWriting).
    private var partialSavedAt = Date.distantPast
    private var partialSaveQueued = false
    private let partialSaveLock = NSLock()
    var debateCancellation: DebateCancellation? { host == nil ? workers[currentID]?.runCancellation : runCancellation }
    var collaborationAnswer: ((Account, String, [URL], DebateCancellation) -> Result<String, Answerer.Failure>)?
    var debateAnswer: (Account, String, TimeInterval, DebateCancellation, Bool) -> Result<String, Answerer.Failure> = {
        Answerer.ask($0, prompt: $1, timeout: $2, cancellation: $3, web: $4, run: .app($0).tagged("meeting").thinkingHard(Discussion.thinkingHardHere)
                        .picking(model: Discussion.picksHere.model, effort: Discussion.picksHere.effort))
    }
    // The open chat's message box; every other chat's unsent box waits in roomDrafts (RoomDrafts below).
    @Published var draft = "" { didSet { if draft != oldValue { draftsChanged() } } }
    @Published var pendingImages: [ChatImage] = [] { didSet { if pendingImages != oldValue { draftsChanged() } } }
    @Published var attachmentError: String?
    @Published var sessionNote = "" {
        // A worker's notes show only while its chat is the open one.
        didSet { if let host, host.currentID == currentID { host.sessionNote = sessionNote } }
    }
    let nativeSessions: NativeSessions
    var activeSessionRoom: UUID?
    var activeDocumentText = ""
    var activeMaterials: [RoomDocument] = []
    var activeWorkspace: WorkspaceBinding?
    var activePeerSession: PeerLink.Session?   // mode 0: this message's ask_ai (Peer.swift)
    var activeWorkspaceBackupPath: String?
    var activeAdversarial = false
    var activeMeeting = false   // this answer is a meeting (Meeting.swift): the AIs may read the folders
    var activeHeldBy: String?   // a meeting an answering AI convened (convene_meeting): its name; quick format, result for it
    var activeHeld: Bool { activeHeldBy != nil }
    var activeSpeechLength = SpeechLength.unlimited
    var activeImages: [URL] = []
    var digestViews = false   // a worker answering in opinion mode: several answers are summed up (Route.swift, digestOpinions)
    // Tests only: answers requests that have folders attached (mode 0 always does) without calling the real tools.
    var workspaceAnswer: ((Account, String, WorkspaceBinding, DebateCancellation, ((AnswerProgress) -> Void)?) -> Result<String, Answerer.Failure>)?
    // Tests only: sorts a project chat's message (Route.swift) without calling an AI.
    var routeJudge: ((String) -> (route: RouteChoice, by: String?))?
    // Tests only, every chat: the picked judge's reply to the prompt (nil: no clear verdict), instead of calling it.
    static var judgeReplyForTests: ((RouteJudge, String) -> String?)?
    var forcedRoute: RouteChoice?   // "Run as work / opinion" under the last answer, for the next send only
    @Published var pickedRoute: RouteChoice?   // the way picked in the message box for the next message (nil: the app decides)
    // Tests only: answers requests that carry pictures without calling the real tools.
    var pictureAnswer: ((Account, String, [URL], TimeInterval, DebateCancellation, Bool) -> Result<String, Answerer.Failure>)?
    var imageContext = ""
    var imageNumber = 0   // pictures in the numbered list (activeImages holds only the ones sent)
    // Pictures made during a turn are added to activeImages/imageContext while other calls may be
    // reading them, so both go through this lock; nextPicture numbers pictures across the chat.
    let pictureLock = NSLock()
    var nextPicture = 1

    // The picture makers that draw for `account` (Settings by AI), best first. Empty when
    // none is checked or `account` is one of them (it draws itself). In an Enterprise chat only makers of its organization.
    // `self`: also when `account` is a maker (this Mac draws first and they stand in).
    func pictureMakers(for account: Account, chat id: UUID, excluded: Set<String> = [], self includingSelf: Bool = false) -> [Account] {
        let makers = model.pictureMakers
        guard includingSelf || !makers.contains(where: { $0.id == account.id }) else { return [] }
        let chatLock = lock(of: id)
        var left = makers.filter { !excluded.contains($0.id) && Enterprise.permits($0, lock: chatLock) }, ordered: [Account] = []
        while let best = AutoPick.choose(left, usage: model.latestUsage, lock: nil, current: nil) {
            ordered.append(best); left.removeAll { $0.id == best.id }
        }
        return ordered
    }

    // Who draws the ```picture requests of `account`'s reply, in order: the cloud picture makers by usage left, and this
    // Mac's picture model (nil) where Settings by AI puts it (ImageEngine.order). Last: after the makers with enough usage
    // left, before those running low; first: before them all, even an `account` that paints itself (then every maker
    // stands in). Empty: `account` draws itself (last: a maker answering keeps its own image tool). `excluded` takes
    // account ids and `macDrawer` for this Mac.
    func pictureDrawers(for account: Account, chat id: UUID, excluded: Set<String> = []) -> [Account?] {
        let clouds: [Account?] = pictureMakers(for: account, chat: id, excluded: excluded)
        guard macDraws, !excluded.contains(Self.macDrawer) else { return clouds }
        if ImageEngine.order == .first { return [nil] + pictureMakers(for: account, chat: id, excluded: excluded, self: true) }
        if model.pictureMakers.contains(where: { $0.id == account.id }) { return [] }
        let ample = clouds.prefix { AutoPick.enough(model.latestUsage[$0!.id], purpose: .chat) }
        return Array(ample) + [nil] + clouds.dropFirst(ample.count)
    }
    static let macDrawer = "this-mac-pictures"
    // This Mac's picture model draws for the AIs: Illuminati on, a picture model installed, its picture maker not off.
    var macDraws: Bool { model.localEnabled && ImageEngine.order != .off && ImageEngine.chosen != nil }

    // How `account` makes pictures in this chat (draws itself, or asks a picture maker or this Mac).
    func pictureRule(_ account: Account, chat id: UUID? = nil) -> String {
        let room = id ?? currentID
        let drawers = pictureDrawers(for: account, chat: room)
        guard let first = drawers.first else { return Pictures.rule(for: account.provider, paints: paints(account)) }
        if let maker = first {
            return Pictures.rule(for: account.provider, delegate: true, paints: paints(account), maker: label(maker), macLast: drawers.contains { $0 == nil })
        }
        return Pictures.rule(for: account.provider, paints: paints(account), local: true)
    }
    // Tests only: draws without the picture engine.
    var localDraw: ((String, URL?, DebateCancellation, @escaping (Int, Int) -> Void) -> Result<ImageEngine.Picture, Answerer.Failure>)?

    // `account` draws with its image tool: ChatGPT always, Gemini while it is a picture maker.
    func paints(_ account: Account) -> Bool {
        account.provider == .codex || (account.provider == .gemini && model.pictureMakers.contains { $0.id == account.id })
    }

    // Collects the pictures in one AI reply (numbered in order, stored with the chat). Each ```picture request goes to
    // the first drawer (pictureDrawers); one out of usage or failing hands it to the next, this Mac's picture model too.
    // A request that starts from a chat picture ("from:", "edit:") is drawn only here: a cloud maker cannot see it.
    // `ran`: the call's model notes, which also name the Codex thread / agy conversation its image tool saved into.
    func collectPictures(_ text: String, account: Account, since: Date, id: UUID, index: Int? = nil,
                         cancellation: DebateCancellation? = nil, ran: AnswerModel? = nil) -> Pictures.Harvest {
        let requests = Pictures.requestBlocks(in: text)
        var drawn: [[Data]?] = []
        var failures: [String?] = []
        var made: [PictureMade?] = []
        var stoodIn: [String] = []   // the cloud makers this Mac drew for (out of usage or failed)
        var failedMakers: [String] = []   // the makers that could not draw an earlier picture of this reply (now excluded)
        if !requests.isEmpty, !pictureDrawers(for: account, chat: id).isEmpty {
            let token = cancellation ?? DebateCancellation()
            var excluded: Set<String> = []
            for (n, block) in requests.enumerated() {
                // `skipped`: this request only (a maker that cannot see its starting picture, this Mac failing on it);
                // a maker out of usage or failing stays out for the reply's other pictures (`excluded`).
                var files: [Data]?, why: String?, picture: PictureMade?, tried: [String] = [], skipped: Set<String> = []
                // Drawn only here: it starts from a chat picture, or names a picture model of this Mac (the user asked for a local one).
                let here = ImageEngine.startingPicture(block.request) != nil || Pictures.localModel(block.request) != nil
                let first = pictureDrawers(for: account, chat: id, excluded: excluded)
                while files == nil, !token.isCancelled, let next = pictureDrawers(for: account, chat: id, excluded: excluded.union(skipped)).first {
                    guard let maker = next else {
                        let part = requests.count > 1 ? " \(n + 1)/\(requests.count)" : ""
                        switch drawHere(block.request, label: part, id: id, index: index, token: token) {
                        case .success(let done):
                            files = [done.png]; picture = done.made; why = nil
                            // Last: the makers it stood in for, out of usage or failed (none when it drew first by choice).
                            let low = ImageEngine.order == .last ? first.drop { $0 != nil }.dropFirst().compactMap { $0.map(label) } : []
                            stoodIn += (tried + (here ? [] : low)).filter { !stoodIn.contains($0) }
                        case .failure(let failed):
                            skipped.insert(Self.macDrawer)
                            why = token.isCancelled ? nil : Self.localFailure(failed)
                        }
                        continue
                    }
                    guard !here else { skipped.insert(maker.id); continue }
                    guard permits(maker, room: id) else { excluded.insert(maker.id); continue }
                    if let index { changeTurn(id, index) { $0.status = L("\(self.label(maker))가 그림 그리는 중…", "\(self.label(maker)) is drawing…") } }
                    let started = Date()
                    switch debateAnswer(maker, Pictures.makerPrompt(block.request, paints: Pictures.paints(maker.provider)), 600, token, false) {
                    case .success(let reply):
                        let made = Pictures.made(by: maker, reply: reply, since: started)
                        if made.isEmpty { excluded.insert(maker.id); tried.append(label(maker)) } else { files = made }
                    case .failure:
                        excluded.insert(maker.id); tried.append(label(maker))
                    }
                }
                // Not drawn and this Mac never said why: say who could not, so an empty "could not be made" does not hide it.
                if files == nil, why == nil {
                    if token.isCancelled { why = L("멈춰서 그리지 않았어요", "Stopped before it was drawn") }
                    else if !tried.isEmpty || !failedMakers.isEmpty {
                        let names = (tried.isEmpty ? failedMakers : tried).joined(separator: ", ")
                        why = L("\(names)가 그리지 못했어요", "\(names) could not draw it")
                    }
                    else if here { why = L("이 Mac 그림 모델이 AI 그림을 맡지 않아요 (AI별 설정 → Illuminati)", "This Mac's picture model does not draw for the AIs (Settings by AI → Illuminati)") }
                }
                failedMakers += tried.filter { !failedMakers.contains($0) }
                drawn.append(files); failures.append(files == nil ? why : nil); made.append(picture)
            }
        }
        // Image files the reply shows with show_image or ![…](path): from the chat folder or the folders this answer could see.
        let folders = Self.pictureFolders(id, roots: activeWorkspace?.roots ?? [])
        let shown = PictureLink.shared.take(room: id, asker: account.id, since: since)
        pictureLock.lock(); defer { pictureLock.unlock() }
        let harvest = Pictures.harvest(text, account: account, since: since, conversationID: id, number: nextPicture, drawn: drawn,
                                       paints: paints(account), folders: folders, shown: shown, sessions: ran?.sessions, failures: failures, made: made)
        nextPicture += harvest.images.count
        guard !stoodIn.isEmpty else { return harvest }
        // Slower than the cloud makers and without their words: say why the picture looks different.
        var noted = harvest
        let names = stoodIn.joined(separator: ", ")
        noted.text += "\n\n" + L("_\(names) 사용량이 모자라거나 그리지 못해 이 Mac 그림 모델이 대신 그렸어요 (그림 속 글자는 빠질 수 있어요)._",
                                  "_\(names) ran low on usage or could not draw, so this Mac's picture model drew instead (words in the picture may be missing)._")
        return noted
    }

    // One ```picture request drawn by this Mac's picture model, its steps in the turn's status line. A request written for
    // a cloud maker ("…the sign says \"OPEN\"…") goes to a model that writes words when one is here (Pictures.forMac).
    private func drawHere(_ request: String, label: String, id: UUID, index: Int?, token: DebateCancellation) -> Result<ImageEngine.Picture, Answerer.Failure> {
        if let index { changeTurn(id, index) { $0.status = L("이 Mac이 그림\(label) 그리는 중…", "This Mac is drawing picture\(label)…") } }
        let steps: (Int, Int) -> Void = { step, of in
            if let index { self.changeTurn(id, index) { $0.status = L("이 Mac이 그림\(label) 그리는 중 \(step)/\(of)", "This Mac is drawing picture\(label) \(step)/\(of)") } }
        }
        let request = Pictures.forMac(request)
        // "from: image 2" starts from a picture of this chat; one that is not there draws from the words (ImageEngine says so).
        let source = ImageEngine.startingPicture(request).flatMap { Pictures.source($0, in: conversation(id).turns) }
        let result = localDraw?(request, source?.url, token, steps)
            ?? ImageEngine.draw(request, source: source?.url, cancellation: token, progress: nil, steps: steps)
        guard case .success(var picture) = result, let source else { return result }
        picture.made.from = Pictures.number(source)
        return .success(picture)
    }

    // "/draw …" (Pictures.direct): this Mac's picture model draws the user's own words, no AI answers or rewrites them.
    // Whoever answers the chat; the Stop button ends it between steps. Returns why nothing started.
    // One attached photo, or "--from 3" / "--from last", is the starting picture (img2img); options that do not fit say
    // why: the message stays in the box to fix. "/draw help" answers with the option table, no model run.
    // `model`: the picture model picked as the chat's model (picturePick); a --model in the message still wins.
    func startDirectPicture(room id: UUID, question: String, typed: String, images: [ChatImage] = [], model picked: String? = nil) -> String? {
        if ["help", "?", "도움말"].contains(typed.lowercased()) {
            var turn = ChatTurn(question: question)
            turn.askedAt = Date(); turn.answeredAt = Date()
            turn.mode = configuration(of: id).mode; turn.modeVersion = Self.modernModes ? 2 : nil
            turn.final = PictureSettings.help(ImageEngine.chosen?.defaults ?? .init(), model: ImageEngine.chosen?.title)
            turn.finalBy = L("이 Mac", "This Mac")
            if id == currentID { shownTurns += 1 }
            change(id, save: true) { c in
                if c.turns.isEmpty { c.title = String(question.prefix(40)) }
                c.turns.append(turn)
            }
            return nil
        }
        var parsed = PictureSettings.typed(typed)
        if parsed.settings.model == nil, let picked { parsed.settings.model = ImageEngine.model(named: picked)?.alias ?? picked }
        guard !parsed.prompt.isEmpty else {
            return L("/draw 뒤에 그릴 내용을 적어 주세요. 예: /draw 16:9 an orange cat on the moon --steps 4 (/draw help: 옵션 목록)",
                     "Write what to draw after /draw, e.g. /draw 16:9 an orange cat on the moon --steps 4 (/draw help: the options)")
        }
        if !parsed.errors.isEmpty { return parsed.errors.joined(separator: "\n") }
        let request = parsed.request
        let (source, why) = Self.drawSource(parsed.settings, attached: images, turns: conversation(id).turns)
        if let why { return why }
        let drawer = ImageEngine.model(for: parsed.settings).model
        if source != nil, drawer?.img2img == false {
            return L("그림 모델에 아직 사진 부품이 없어요. 모델 창의 MLX 그림 모델에서 [사진 부품 받기]를 눌러 주세요 (약 170MB).",
                     "The picture model has no photo part yet. Press Get Photo Part in the models window (MLX picture models, about 170 MB).")
        }
        var turn = ChatTurn(question: question)
        turn.askedAt = Date()
        if !images.isEmpty { turn.images = images }      // the starting photo shows in the message, and counts as an Image
        turn.mode = configuration(of: id).mode; turn.modeVersion = Self.modernModes ? 2 : nil
        turn.status = L("이 Mac이 그림 그리는 중…", "This Mac is drawing…")
        if id == currentID { shownTurns += 1 }
        change(id, save: true) { c in
            if c.turns.isEmpty { c.title = String(question.prefix(40)) }
            c.turns.append(turn)
        }
        let index = conversation(id).turns.count - 1
        let number = Pictures.nextNumber(conversation(id).turns)
        let cancellation = DebateCancellation()
        let worker = Discussion(workerFor: self, room: id)
        worker.runCancellation = cancellation
        workers[id] = worker
        runningRooms.insert(id)
        stoppingRooms.remove(id)
        let speaker = L("이 Mac", "This Mac") + (drawer.map { " · " + $0.title } ?? "")
        worker.work.async {
            let steps: (Int, Int) -> Void = { step, of in
                worker.changeTurn(id, index) { $0.status = L("이 Mac이 그림 그리는 중 \(step)/\(of)", "This Mac is drawing \(step)/\(of)") }
            }
            // Waiting for another chat's local model and the first load (6 GB) say so instead of a still line.
            let progress: (AnswerProgress) -> Void = { update in
                if case .activity(let what) = update { worker.changeTurn(id, index) { $0.status = what } }
            }
            let result = worker.localDraw?(request, source?.url, cancellation, steps)
                ?? ImageEngine.draw(request, source: source?.url, cancellation: cancellation, progress: progress, steps: steps)
            if cancellation.isCancelled { return worker.finish(id, index, error: L("그림을 멈췄어요.", "Drawing stopped.")) }
            var picture: ImageEngine.Picture
            switch result {
            case .success(let drawn): picture = drawn
                if let source { picture.made.from = Pictures.number(source) }
            case .failure(let why): return worker.finish(id, index, error: Self.localFailure(why))
            }
            guard let image = try? ImageStore.importImage(picture.png, name: "picture-\(number).png", conversationID: id, made: picture.made) else {
                return worker.finish(id, index, error: L("그린 그림을 저장하지 못했어요.", "Could not save the picture."))
            }
            worker.changeTurn(id, index, save: true) { t in
                t.final = L("[그림 \(number)]", "[Picture \(number)]"); t.finalBy = speaker; t.finalImages = [image]
                t.status = ""
            }
            worker.finish(id, index)
        }
        return nil
    }

    // The starting picture of a /draw: one attached photo, or the chat's picture named by --from; or why not.
    static func drawSource(_ settings: PictureSettings, attached: [ChatImage], turns: [ChatTurn]) -> (ChatImage?, String?) {
        if attached.count > 1 { return (nil, L("원본 사진은 한 장만 붙여 줘.", "Attach only one starting photo.")) }
        if let photo = attached.first {
            if settings.from != nil { return (nil, L("첨부 사진과 --from은 같이 못 써. 하나만 골라 줘.", "An attached photo and --from cannot go together. Pick one.")) }
            return (photo, nil)
        }
        if let from = settings.from {
            if let found = Pictures.source(from, in: turns) { return (found, nil) }
            return (nil, from == "last" ? L("이 채팅에 아직 사진이나 그림이 없어.", "This chat has no photo or picture yet.")
                                        : L("이 채팅에 그림 \(from)이 없어.", "This chat has no picture \(from)."))
        }
        if settings.strength != nil {
            return (nil, L("원본 사진이 없어. 사진을 첨부하거나 --from 3, --from last를 적어 줘.", "No starting picture. Attach a photo or write --from 3 or --from last."))
        }
        return (nil, nil)
    }

    // What the AIs read about a picture drawn on this Mac, so "the last picture with 4 steps" keeps its seed and size.
    static func madeNote(_ image: ChatImage) -> String { image.made.map { " (" + $0.note + ")" } ?? "" }

    static func localFailure(_ failure: Answerer.Failure) -> String {
        switch failure {
        case .failed(let why): return why
        case .timedOut: return L("이 Mac의 그림 모델이 제때 끝내지 못했어요.", "The picture model on this Mac did not finish in time.")
        default: return L("이 Mac의 그림 모델이 그리지 못했어요.", "The picture model on this Mac could not draw it.")
        }
    }

    // Where an answer's image files may be: the chat folder always, then the folders it could see.
    static func pictureFolders(_ room: UUID, roots: [WorkspaceRoot]) -> [URL] {
        let chat = chatFolder(room)
        return [chat] + roots.filter { $0.directory && $0.path != chat.path }.map { URL(fileURLWithPath: $0.path) }
    }

    // "Load again" under an answer's missing pictures (Mac and iPhone): its local image links are looked up again in
    // the chat's folders as they are now. Found ones become pictures in place, saved with the chat (both devices show
    // them); the rest keep their link with the reason now. `done` runs on the main thread.
    public func reloadPictures(_ room: UUID, turn: UUID, done: (() -> Void)? = nil) {
        let owner = host ?? self
        guard let chat = owner.conversations.first(where: { $0.id == room }), let saved = chat.turns.first(where: { $0.id == turn }) else { done?(); return }
        let roots = Self.modernModes && owner.configuration(of: room).mode == 0 ? owner.soloBinding(room).roots : chat.workspace?.roots ?? []
        let folders = Self.pictureFolders(room, roots: roots)
        let first = Pictures.nextNumber(chat.turns)
        DispatchQueue.global(qos: .userInitiated).async {
            var next = first
            func again(_ text: String?) -> Pictures.Harvest? {
                guard let text, ChatMarkdown.hasMissingPictures(text) else { return nil }
                let harvest = Pictures.place(text, conversationID: room, number: next, folders: folders)
                next += harvest.images.count
                return harvest.text == text ? nil : harvest
            }
            let final = again(saved.final)
            let more = (saved.moreAnswers ?? []).filter { !$0.failed }.compactMap { entry in again(entry.text).map { (entry.id, entry.text, $0) } }
            let entries = saved.entries.filter { !$0.failed }.compactMap { entry in again(entry.text).map { (entry.id, entry.text, $0) } }
            DispatchQueue.main.async {
                defer { done?() }
                guard final != nil || !more.isEmpty || !entries.isEmpty else { return }
                func merged(_ old: [ChatImage]?, _ new: [ChatImage]) -> [ChatImage]? { let all = (old ?? []) + new; return all.isEmpty ? nil : all }
                // Each text only while it is still the one that was read (an answer may have changed it meanwhile).
                owner.change(room, save: true) { c in
                    guard let i = c.turns.firstIndex(where: { $0.id == turn }) else { return }
                    var t = c.turns[i]
                    if let final, t.final == saved.final {
                        t.final = final.text; t.finalImages = merged(t.finalImages, final.images)
                    }
                    for (id, text, harvest) in more {
                        if var answers = t.moreAnswers, let k = answers.firstIndex(where: { $0.id == id && $0.text == text }) {
                            answers[k].text = harvest.text; answers[k].images = merged(answers[k].images, harvest.images)
                            t.moreAnswers = answers
                        }
                    }
                    for (id, text, harvest) in entries {
                        if let k = t.entries.firstIndex(where: { $0.id == id && $0.text == text }) {
                            t.entries[k].text = harvest.text; t.entries[k].images = merged(t.entries[k].images, harvest.images)
                        }
                    }
                    c.turns[i] = t
                }
                owner.pictureLock.lock(); owner.nextPicture = max(owner.nextPicture, next); owner.pictureLock.unlock()
            }
        }
    }

    // The reload action the transcript gives an answer's missing-picture cards.
    func pictureReload(_ turn: UUID) -> ChatMarkdown.Reload {
        let room = currentID
        return { [weak self] done in
            guard let self else { done(); return }
            self.reloadPictures(room, turn: turn, done: done)
        }
    }

    // Every AI that speaks after this sees these pictures.
    func sharePictures(_ images: [ChatImage], by speaker: String) {
        guard !images.isEmpty else { return }
        pictureLock.lock(); defer { pictureLock.unlock() }
        for image in images {
            activeImages.append(image.url)
            imageNumber += 1
            imageContext += (imageContext.isEmpty ? "" : "\n") + "Image \(imageNumber): \(image.name.replacingOccurrences(of: ".png", with: "")) drawn by \(speaker)" + Self.madeNote(image)
        }
    }

    // Earlier pictures sent again with a message that has none of its own (a follow-up about them). A message
    // with photos gets only those: the user means the new ones. Others stay in the numbered list, as a line
    // only, unless the message names them ("Image 3", "사진 3").
    static let recentImages = 6
    // Indexes of `pictures` (every picture in the chat, in order; the last `current` belong to this message) to attach.
    static func picturesToSend(_ pictures: [String], current: Int, question: String) -> Set<Int> {
        let earlier = max(0, pictures.count - current)
        var sent = current > 0 ? Set(earlier..<pictures.count) : Set(max(0, earlier - recentImages)..<earlier)
        let pattern = try! NSRegularExpression(pattern: #"(?i)(?:image|picture|photo|사진|그림|이미지)\s*(\d{1,4})"#)
        for match in pattern.matches(in: question, range: NSRange(question.startIndex..., in: question)) {
            if let range = Range(match.range(at: 1), in: question), let n = Int(question[range]), n >= 1, n <= pictures.count { sent.insert(n - 1) }
        }
        return sent
    }
    @Published var inputHeight: CGFloat = 40
    // Chat window only (not saved): sidebar search and which row the pointer is over.
    @Published var sidebarSearching = false
    @Published var sidebarSearch = ""
    @Published var searchSide = ChatSearch.SideFilter.all
    @Published var searchKind = ChatSearch.KindFilter.all
    // Sidebar: hidden by the button in a wide window; in a narrow window it slides over the chat instead.
    @Published var sidebarHidden = false
    @Published var sidebarOverlay = false
    // The transcript's end is out of view: the chat shows a jump-to-bottom button above the message box.
    @Published var awayFromBottom = false
    // Long chats draw only the latest turns; scrolling to the top adds earlier ones. Display only:
    // the saved history and what the AIs receive are untouched.
    @Published var shownTurns = Discussion.turnPage
    // Turns drawn when a chat opens, and how many each scroll to the top adds.
    static let turnPage = 20
    // Earlier turns are added only after the chat has opened at its latest turn, so opening it does not load them all.
    var reachedBottom = false
    var loadingEarlier = false
    var earlierRowInView = false
    @Published var transcriptGeneration = 0   // bumped to open the transcript afresh
    // ⌘F in the open chat (ChatFind.swift), and a turn the transcript is asked to scroll to (also from search results).
    @Published var findOpen = false
    @Published var findText = ""
    @Published var findPosition = 0
    @Published var findFocus = 0
    var findFresh = true
    var findSpeaker: String?
    @Published var jumpTurn: UUID?
    @Published var jumpCount = 0
    @Published public var hoverKey: String?
    // Manual opens belong to the current chat; ChatView decides when notes open automatically.
    @Published var notesPanelOpened = false
    @Published private(set) var notesPanelClosedRooms: Set<UUID> = []
    // The inbox panel (Inbox.swift) in the notes' place; closed at launch, so it is never a window that stays up.
    @Published var inboxShown = false
    // Manual opens belong to the current project; ChatView decides when its TODOs open automatically.
    @Published var todoPanelOpened = false
    @Published var teamSettingsOpen = false   // the team mode settings popover in the message box
    // @ in the message box: the accounts picked so far, and the list while it is open.
    @Published var draftMentions: [String] = [] { didSet { if draftMentions != oldValue { draftsChanged() } } }
    @Published var mentionQuery: String?      // what was typed after @ (the list is open while this is set)
    @Published var mentionIndex = 0
    var mentionLocation = 0
    weak var mentionEditor: NSTextView?      // the message box, for picking from the list with the mouse
    @Published var focusRequest = 0          // bumped when a new chat opens: the message box takes the typing
    @Published var slashMenu: (location: Int, query: String, choices: [RouteChoice])?   // "/" typed first: the ways to pick
    @Published var drawSlash: (location: Int, query: String)?    // "/d…" typed first: "/draw" in that list (DrawPanel)
    @Published var drawText: String?                             // what follows "/draw " in the box, while it is one
    @Published var drawClosed = false                            // Esc closed the panel for this message
    @Published var drawIndex = 0
    @Published var slashIndex = 0
    public func hover(_ key: String, _ inside: Bool) {
        if inside { hoverKey = key } else if hoverKey == key { hoverKey = nil }
    }
    @Published var imageDropActive = false  // a photo is being dragged over the chat window
    @Published var openEntries: Set<UUID> = []  // AI replies unfolded in the chat (not saved)
    // The rooms under a chat in the sidebar (sub-rooms, meetings, subagent records; Meeting.swift), unfolded or folded
    // by the user, and the chats showing all their meetings (not saved).
    @Published var childrenOpen: Set<UUID> = []
    @Published var childrenClosed: Set<UUID> = []
    @Published var meetingsAll: Set<UUID> = []
    @Published var draggingProvider: Account.Provider?
    var draggingConversationID: UUID?
    @Published var useClaude = true
    @Published var useCodex = true
    @Published var useGemini = true

    // Injected in tests so full-history sequencing can be checked without spending usage.
    var answer: (Account, String, TimeInterval) -> Result<String, Answerer.Failure> = {
        Answerer.ask($0, prompt: $1, timeout: $2, run: .app($0))
    }

    // Only plain chat is offered; chats saved in a team mode open as plain chat (their old turns still show
    // as they were). The team engines remain for regression checks, which turn them on explicitly.
    static var availableModes = [0]
    static var modernModes = true

    var configuration: ChatConfiguration { configuration(of: currentID) }
    func configuration(of room: UUID) -> ChatConfiguration {
        // A new chat starts as a plain chat with one AI (mode 0).
        var config = conversation(room).configuration ?? ChatConfiguration(mode: Self.availableModes.contains(0) ? 0 : 1, modeVersion: Self.modernModes ? 2 : nil)
        if Self.modernModes && config.modeVersion != 2 {
            config.mode = 1
            config.modeVersion = 2
        }
        if !Self.availableModes.contains(config.mode) { config.mode = Self.availableModes[0] }
        return config
    }

    func configure(_ edit: (inout ChatConfiguration) -> Void) { configure(room: currentID, edit) }
    func configure(room: UUID, _ edit: (inout ChatConfiguration) -> Void) {
        guard host == nil, !runningRooms.contains(room), !importingMaterials else { return }
        var config = configuration(of: room)
        edit(&config)
        change(room, save: true) { $0.configuration = config }
    }

    // Any time except while answering; applies from the next message (each turn keeps its own mode).
    func setMode(_ mode: Int) {
        configure { $0.mode = mode }
    }

    func moveProvider(_ provider: Account.Provider, to target: Account.Provider) {
        configure { config in
            guard provider != target,
                  let from = config.order.firstIndex(of: provider),
                  let to = config.order.firstIndex(of: target) else { return }
            config.order.remove(at: from)
            config.order.insert(provider, at: to)
        }
    }

    func setParticipation(_ provider: Account.Provider, enabled: Bool) {
        configure { config in
            config.participants.removeAll { $0 == provider }
            if enabled { config.participants.append(provider) }
            if !config.participants.contains(config.leader),
               let first = config.order.first(where: { config.participants.contains($0) }) {
                config.leader = first
            }
        }
    }

    public let model: any ChatSettings
    fileprivate let work = DispatchQueue(label: "discussion")

    public init(model: any ChatSettings) {
        self.model = model
        nativeSessions = NativeSessions()
        // The newest blank chat (settings only) becomes the new chat, so its settings are kept;
        // older blank ones hold nothing and are removed.
        // A blank chat with an unsent message box stays, also one never saved (a new chat typed into before quitting).
        let loaded = ChatStore.loadAll().map(Self.recoverInterrupted).map { chat -> Conversation in
            var chat = chat
            if let project = chat.workspace?.project { chat.workspace?.project = ProjectWork.identified(project) }
            return chat
        }
        let saved = Self.loadDrafts(known: Set(loaded.map(\.id)))
        let blanks = loaded.filter { !$0.hasContent && saved[$0.id] == nil }
        for old in blanks.dropFirst() { try? ChatStore.delete(old) }
        let drafted = loaded.filter { !$0.hasContent && saved[$0.id] != nil }
            + saved.keys.filter { id in !loaded.contains { $0.id == id } }.sorted { $0.uuidString < $1.uuidString }.map { Conversation(id: $0) }
        let fresh = blanks.first ?? drafted.first ?? Conversation()
        conversations = [fresh] + drafted.filter { $0.id != fresh.id } + loaded.filter(\.hasContent)
        currentID = fresh.id
        notesPanelClosedRooms = ChatNotes.closedPanels
        pruneClosedNotesPanels(keeping: Set(conversations.map(\.id)))
        roomDrafts = saved
        unreadRooms = Self.loadUnread(known: Set(loaded.map(\.id)))
        restoreDraft()
        linkChatTools()
        SidebarFold.shared.adoptPins(conversations)
        // Paper projects' [해석] sentences waiting for the author (PaperInbox).
        PaperInbox.shared.start(conversations)
        // Goals left open when the app quit (ChatGoal.swift) go on once the accounts' usage is known.
        resumeGoalsAtLaunch()
        // Splits left from before (Delegate.swift): checked against Git and shown as cards, never continued by themselves.
        watchSplits()
        if !SplitStore.shared.rooms().isEmpty {
            let known = Set(conversations.map(\.id))
            DispatchQueue.global(qos: .utility).async { [weak self] in self?.recoverSplits(known: known) }
        }
    }

    // A worker for one message in one chat: same accounts, sessions and test hooks, only that chat.
    init(workerFor host: Discussion, room: UUID) {
        model = host.model
        nativeSessions = host.nativeSessions
        conversations = host.conversations.filter { $0.id == room }
        currentID = room
        self.host = host
        answer = host.answer
        debateAnswer = host.debateAnswer
        collaborationAnswer = host.collaborationAnswer
        workspaceAnswer = host.workspaceAnswer
        routeJudge = host.routeJudge
        pictureAnswer = host.pictureAnswer
        localDraw = host.localDraw
        useClaude = host.useClaude; useCodex = host.useCodex; useGemini = host.useGemini
    }

    // The app's hidden meeting takes a running slot and stops with the app's other workers.
    func backgroundMeetingWorker(_ room: UUID, cancellation: DebateCancellation) -> Discussion {
        let worker = Discussion(workerFor: self, room: room)
        worker.runCancellation = cancellation
        workers[room] = worker
        runningRooms.insert(room)
        return worker
    }

    // A worker finished (called on the main thread).
    private func runFinished(_ room: UUID) {
        let stopped = stoppingRooms.contains(room)
        let cancelled = workers[room]?.runCancellation?.isCancelled == true   // also a TODO's stop, which marks no stopping
        // Who stopped it, kept with the turn (an unexplained stop was a guess before): the user, or the app (a TODO's stop).
        if stopped || cancelled {
            change(room, save: true) { c in
                if let i = c.turns.indices.last, c.turns[i].stoppedBy == nil { c.turns[i].stoppedBy = stopped ? "user" : "app" }
            }
        }
        goalAfterRun(room, stopped: stopped && !sendAfterStop.contains(room))
        runningRooms.remove(room)
        stoppingRooms.remove(room)
        workers[room] = nil
        model.onAccountsChange?()   // refresh the usage numbers after the answer
        if conversations.first(where: { $0.id == room })?.meetingOf?.room == room {
            removeMeetings(of: room)
        } else {
            ChatStore.links.finished(conversations.first { $0.id == room })
        }
        noteFinished(room, stopped: stopped)
        afterRun(room, stopped: stopped)
        splitTurnEnded(room, stopped: stopped || cancelled)
    }

    // An answer ended (main thread, right after its chat left runningRooms): what it did not read goes back to the front
    // of the queue, and the queue starts the next turn here, in the same main-thread block, so no other chat takes the free
    // place in between. After Stop the queue waits (shown in the message box) unless "Send now" stopped it.
    private func afterRun(_ room: UUID, stopped: Bool) {
        if let channel = steers.removeValue(forKey: room) {
            var left = channel.close()
            let back = (steering[room] ?? []).filter { pair in
                guard let i = left.firstIndex(of: pair.text) else { return false }
                left.remove(at: i); return true
            }.map(\.message)
            if !back.isEmpty { change(room, save: true) { $0.queued = back + ($0.queued ?? []) } }
        }
        steering[room] = nil
        if stopped && sendAfterStop.remove(room) == nil { return }
        if let reason = flushQueue(room), room == currentID { attachmentError = reason }
    }

    // A queued message read the way the message box is read: "/way " at the start, @ names (picked or typed).
    func prepare(_ message: QueuedMessage, room: UUID, forced: Bool = false) -> PendingInputs.Ready {
        // "/draw …" goes to the picture model as typed: no @ names or ways taken out of it.
        if Pictures.direct(message.text) != nil {
            return .init(question: message.text.trimmingCharacters(in: .whitespacesAndNewlines), mentioned: [], picked: nil, images: message.images ?? [])
        }
        let chat = conversation(room)
        let plain = Self.modernModes && configuration(of: room).mode == 0
        var picked = message.route.flatMap(RouteChoice.init(rawValue:))
        var typed = message.text
        let offered = plain && chat.meetingOf == nil ? RouteChoice.offered(project: chat.workspace?.project != nil) : []
        if plain, !forced, let found = Route.slash(typed, offered: offered) { picked = found.route; typed = found.rest }
        let allowed = model.accounts.filter { Enterprise.permits($0, lock: chat.enterpriseLock) }
        var mentioned = plain ? Self.mentions(in: typed, picked: message.mentions ?? [], accounts: allowed, label: label) : []
        for id in mentioned { if let account = model.accounts.first(where: { $0.id == id }) { typed = typed.replacingOccurrences(of: "@" + label(account), with: "") } }
        if plain {
            for found in Self.typedMentions(in: typed, accounts: model.accounts, label: label, lock: chat.enterpriseLock,
                                            usage: model.latestUsage, localEnabled: model.localEnabled) {
                if let range = typed.range(of: found.token) { typed.replaceSubrange(range, with: "") }
                if !mentioned.contains(found.id) { mentioned.append(found.id) }
            }
        }
        typed = typed.replacingOccurrences(of: "  ", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        let images = message.images ?? []
        let question = !typed.isEmpty ? typed : !mentioned.isEmpty || picked != nil ? L("지금까지의 대화에 대해 네 의견을 말해 줘.", "What do you think about this conversation so far?")
            : images.isEmpty ? "" : L("첨부한 이미지를 설명해줘.", "Describe the attached images.")
        return .init(question: question, mentioned: mentioned, picked: picked, images: images)
    }

    // Sent while the chat answers: into the running answer when nothing waits before it and it picks no way of its own,
    // else at the end of the queue.
    func enqueue(_ message: QueuedMessage, room: UUID) {
        let ready = prepare(message, room: room)
        if (conversation(room).queued ?? []).isEmpty, !ready.ownWay, ready.images.isEmpty, let channel = steers[room] {
            let text = PendingInputs.steerText(ready.question)
            if channel.offer(text) { steering[room, default: []].append((message, text)); return }
        }
        change(room, save: true) { $0.queued = ($0.queued ?? []) + [message] }
    }

    // The running answer read a message (background thread): it belongs to that turn now.
    private func steerRead(_ text: String, room: UUID, index: Int) {
        DispatchQueue.main.async {
            guard let i = self.steering[room]?.firstIndex(where: { $0.text == text }), let pair = self.steering[room]?.remove(at: i) else { return }
            let question = self.prepare(pair.message, room: room).question
            self.changeTurn(room, index, save: true) { $0.followUps = ($0.followUps ?? []) + [question] }
        }
    }

    // A call's run conditions with the turn's channel (requestDebate, project work); the runtime uses it only for Claude.
    static func steered(_ run: RunConditions, _ channel: SteerChannel?) -> RunConditions { var run = run; run.steering = channel; return run }

    // The saved model also names the thinking level the call was given ("gpt-6.1-sol · high"), read when it starts;
    // the chat shows it beside the model (TurnView.named). Unknown models ("") stay unknown.
    static func notingEffort(_ progress: ((AnswerProgress) -> Void)?, _ account: Account, hard: Bool, harder: Bool = false,
                             picks: (model: String?, effort: String?) = (nil, nil)) -> ((AnswerProgress) -> Void)? {
        guard let progress, let level = CloudEffort.level(account, hard: hard, harder: harder, picked: picks.effort,
                                                          model: CloudModels.model(account, picked: picks.model)) else { return progress }
        return { update in
            if case .model(let name) = update, !name.isEmpty { progress(.model(name + effortMark + level)) } else { progress(update) }
        }
    }
    static let effortMark = " · "

    // Meetings, votes and several views think hard (CloudEffort). They reach debateAnswer, a hook tests replace, so
    // instead of a new parameter the asking thread is marked while it waits; the default hook reads the mark.
    private static let hardKey = "AIIlluminati.thinkHard"
    static var thinkingHardHere: Bool { Thread.current.threadDictionary[hardKey] as? Bool ?? false }
    static func thinkingHard<T>(_ on: Bool, _ body: () -> T) -> T {
        let dictionary = Thread.current.threadDictionary, before = dictionary[hardKey]
        if on { dictionary[hardKey] = true }
        defer { dictionary[hardKey] = before }
        return body()
    }
    // The chat's own model and thinking (chatPicks) reach debateAnswer the same way.
    private static let picksKey = "AIIlluminati.chatPicks"
    static var picksHere: (model: String?, effort: String?) {
        let saved = Thread.current.threadDictionary[picksKey] as? [String: String] ?? [:]
        return (saved["model"], saved["effort"])
    }
    static func picking<T>(_ picks: (model: String?, effort: String?), _ body: () -> T) -> T {
        let dictionary = Thread.current.threadDictionary, before = dictionary[picksKey]
        var saved: [String: String] = [:]
        saved["model"] = picks.model; saved["effort"] = picks.effort
        dictionary[picksKey] = saved
        defer { dictionary[picksKey] = before }
        return body()
    }

    // Starts the next batch of a chat's queue. Returns why nothing started (the queue stays), nil when it started or was empty.
    @discardableResult
    func flushQueue(_ room: UUID) -> String? {
        guard host == nil, !runningRooms.contains(room), let queue = conversations.first(where: { $0.id == room })?.queued, !queue.isEmpty else { return nil }
        let ready = queue.map { prepare($0, room: room) }
        let batch = Array(ready.prefix(PendingInputs.batchSize(ready)))
        let sent = Set(queue.prefix(batch.count).map(\.id))
        let questions = batch.map(\.question).filter { !$0.isEmpty }
        let merged = PendingInputs.merged(questions.isEmpty ? [L("첨부한 이미지를 설명해줘.", "Describe the attached images.")] : questions)
        // Pictures added while answering could not switch a Gemini leader then (addImage).
        if batch.contains(where: { !$0.images.isEmpty }), configuration(of: room).leader == .gemini {
            configure(room: room) { config in config.leader = config.participants.contains(.claude) ? .claude : .codex }
        }
        var note: String?
        switch sendToTodo(.init(question: merged, mentioned: batch[0].mentioned, picked: batch[0].picked, images: batch.flatMap(\.images)), room: room) {
        case .failed(let reason): return reason
        case .sent(let why): note = why
        case .notTodo:
            if let reason = startTurn(room: room, question: merged, mentioned: batch[0].mentioned, images: batch.flatMap(\.images), forced: batch[0].picked) { return reason }
        }
        change(room, save: true) { c in
            c.queued = (c.queued ?? []).filter { !sent.contains($0.id) }
            if c.queued?.isEmpty == true { c.queued = nil }
        }
        return note
    }

    // [Mark as done] on the board, the sidebar's ⋯ or a card, from any state: a running TODO asks once, as its work stops.
    public func markTodoDone(_ id: UUID) {
        guard let item = TodoStore.shared.current.item(id), item.state != .done, let scheduler = TodoScheduler.shared else { return }
        if item.state == .running {
            let alert = NSAlert()
            alert.messageText = L("작업을 멈추고 완료로 표시할까요?", "Stop the work and mark it as done?")
            alert.informativeText = "TODO · " + item.title
            alert.addButton(withTitle: L("완료로 표시", "Mark as done"))
            alert.addButton(withTitle: L("취소", "Cancel"))
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        do { try scheduler.markDone(id) } catch {
            let failure = NSAlert()
            failure.messageText = L("완료로 표시하지 못했어요", "Could not mark it as done")
            failure.informativeText = error.localizedDescription
            failure.runModal()
        }
    }
    // The TODO a chat's ⋯ marks done: its newest one not done yet (a TODO chat has one).
    static func todoToFinish(room: UUID, in data: TodoData) -> TodoItem? {
        data.items.filter { $0.room == room && $0.state != .done }.max { $0.updatedAt < $1.updatedAt }
    }

    // A message in a TODO's own chat while the TODO does not run goes to the TODO (TodoScheduler.chatMessage): an answer,
    // a change request or a note, and its next attempt starts here with it, so work done for it ends in task_done/task_ask
    // and the TODO never stays ready after the chat finished it. A read-only way picked (one, all, meeting) is a plain answer.
    enum TodoSend: Equatable { case notTodo, sent(String?), failed(String) }
    func sendToTodo(_ ready: PendingInputs.Ready, room: UUID) -> TodoSend {
        guard host == nil, ready.picked == nil || ready.picked == .work, !ready.direct, let scheduler = TodoScheduler.shared else { return .notTodo }
        do {
            guard try scheduler.chatMessage(room: room, text: ready.question, files: ready.images.map(\.url)) else { return .notTodo }
        } catch { return .failed(error.localizedDescription) }
        for image in ready.images { try? ImageStore.remove(image) }   // copied into the TODO's attachments
        if runningRooms.contains(room) { return .sent(nil) }
        // It may not start yet (another TODO, its list paused, no account free): the message waits on the TODO and stays
        // in the chat as a saved turn of its own, answered by that note.
        let note = L("TODO에 전했어요. ", "Sent to the TODO. ") + (scheduler.waiting ?? L("차례가 오면 이 채팅에서 이어서 해요.", "It goes on in this chat when its turn comes."))
        var turn = ChatTurn(question: ready.question)
        turn.askedAt = Date(); turn.answeredAt = turn.askedAt
        turn.mode = configuration(of: room).mode; turn.modeVersion = Self.modernModes ? 2 : nil
        turn.final = note; turn.finalBy = "TODO"
        if room == currentID { shownTurns += 1 }
        change(room, save: true) { $0.turns.append(turn) }
        return .sent(nil)
    }

    // "Send now" in the message box: stops the answer and sends the queue at once; without an answer, sends it.
    func sendQueueNow() {
        let room = currentID
        if running, let cancellation = debateCancellation {
            sendAfterStop.insert(room); stopping = true; cancellation.cancel()
        } else if !running {
            attachmentError = flushQueue(room)
        }
    }
    // The same two for any chat of this Mac by its id (the iPhone page), which need not be open. Return why nothing happened.
    func stop(room: UUID) -> String? {
        guard host == nil, runningRooms.contains(room) else { return nil }   // already finished: nothing to stop
        guard let token = runToken(room) else { return L("이 답은 멈출 수 없어요.", "This answer cannot be stopped.") }
        stoppingRooms.insert(room); token.cancel()
        return nil
    }
    func sendQueueNow(room: UUID) -> String? {
        guard runningRooms.contains(room) else { return flushQueue(room) }
        // Nothing waits any more (sent or removed since the phone looked): the answer goes on.
        guard conversations.first(where: { $0.id == room })?.queued?.isEmpty == false else { return nil }
        if let reason = stop(room: room) { return reason }
        sendAfterStop.insert(room)
        return nil
    }

    // A queued message back into the message box (to change it), or away.
    func editQueued(_ id: UUID) {
        guard let message = current.queued?.first(where: { $0.id == id }) else { return }
        draft = draft.isEmpty ? message.text : message.text + "\n" + draft
        draftMentions += (message.mentions ?? []).filter { !draftMentions.contains($0) }
        removeQueued(id)
    }
    func removeQueued(_ id: UUID) {
        change(currentID, save: true) { c in
            c.queued?.removeAll { $0.id == id }
            if c.queued?.isEmpty == true { c.queued = nil }
        }
    }

    /// Stops every chat that is working (quitting the app).
    // The app is quitting: every answer stops, and what each answering chat holds now (the reply so far) is saved at once,
    // before the app ends; the next launch finds the turn unfinished (recoverInterrupted).
    public func cancelAll() {
        for room in runningRooms { change(room) { c in if let i = c.turns.indices.last { c.turns[i].stoppedBy = "quit" } } }
        for worker in workers.values { worker.runCancellation?.cancel() }
        for room in runningRooms { if let chat = conversations.first(where: { $0.id == room }) { ChatStore.save(chat) } }
    }
    // The stop button of the chat that is answering now (create_project waits on it).
    func runToken(_ room: UUID) -> DebateCancellation? { workers[room]?.runCancellation }

    // Leaving a blank chat: drop it from the list and remove its settings-only file.
    // One with an unsent message box (hasDraft) stays: leaving it keeps what was typed.
    func dropBlanks(except keep: UUID?) {
        let drop = conversations.filter { !$0.hasContent && $0.id != keep && !hasDraft($0.id) }
        for blank in drop { try? ChatStore.delete(blank) }
        conversations.removeAll { chat in drop.contains { $0.id == chat.id } }
    }

    public var current: Conversation { conversation(currentID) }
    public func conversation(_ room: UUID) -> Conversation { conversations.first { $0.id == room } ?? Conversation() }

    func showNotesPanel(_ shown: Bool, room: UUID) {
        guard room == currentID, showingChat else { return }
        // The latest choice is remembered: opened again by hand, it opens by itself again too.
        if shown {
            inboxShown = false
            MacConnect.shared.shown = nil
            if notesPanelClosedRooms.remove(room) != nil { ChatNotes.closedPanels = notesPanelClosedRooms }
        } else if notesPanelClosedRooms.insert(room).inserted {
            ChatNotes.closedPanels = notesPanelClosedRooms
        }
        notesPanelOpened = shown
    }

    private func pruneClosedNotesPanels(keeping known: Set<UUID>) {
        let remaining = notesPanelClosedRooms.intersection(known)
        guard remaining != notesPanelClosedRooms else { return }
        notesPanelClosedRooms = remaining
        ChatNotes.closedPanels = remaining
    }

    // Starts an empty chat (reuses the open one if it is still empty).
    func newConversation() {
        guard !importingMaterials else { return }
        defer { focusRequest += 1 }
        viewingBoard = false
        viewingSpace = nil
        if viewingRemote != nil && current.turns.isEmpty { viewingRemote = nil; return }
        if current.turns.isEmpty && (current.documents ?? []).isEmpty && current.workspace == nil { return }
        // A loose blank chat left with something typed is the new chat again, with its box.
        if let blank = conversations.first(where: { !$0.hasContent && $0.meetingOf == nil && $0.origin == nil && roomDrafts[$0.id] != nil }) {
            open(blank.id); return
        }
        stashDraft()
        viewingRemote = nil
        dropBlanks(except: nil)
        let fresh = Conversation()
        conversations.insert(fresh, at: 0)
        currentID = fresh.id
        restoreDraft()
    }

    // Each goal owns one turn even if an old approval finishes later.
    static let eyeRoom = UUID(uuidString: "6F39DE90-B571-41CC-AE94-65952035EB51")!
    public func recordEye(_ turn: UUID, goal: String?, line: String) -> UUID {
        let room = Self.eyeRoom
        if let goal {
            if !conversations.contains(where: { $0.id == room }) {
                conversations.append(Conversation(id: room, title: "Eye of Providence", shareToDevices: false))
            }
            if let i = conversations.firstIndex(where: { $0.id == room }) {
                conversations[i].turns.append(ChatTurn(id: turn, question: goal, finalBy: "Eye of Providence", mode: 0, modeVersion: 2, askedAt: Date()))
            }
        }
        guard let i = conversations.firstIndex(where: { $0.id == room }),
              let j = conversations[i].turns.lastIndex(where: { $0.id == turn }) else { return room }
        var chat = conversations[i]
        chat.turns[j].final = [chat.turns[j].final ?? "", line].filter { !$0.isEmpty }.joined(separator: "\n\n")
        chat.updatedAt = Date()
        chat.turns[j].answeredAt = chat.updatedAt
        conversations[i] = chat
        ChatStore.save(chat)
        return room
    }

    public func open(_ id: UUID) {
        viewingAssistant = false
        guard !importingMaterials else { return }
        let leaving = currentID != id
        if leaving { stashDraft() }   // the box goes with the chat it was typed in, and comes back with it
        viewingRemote = nil
        viewingBoard = false
        viewingSpace = nil
        dropBlanks(except: id)
        currentID = id
        if leaving { restoreDraft() }
        sessionNote = ""
        markSeen(id)
    }

    // Pinned chats first (in their usual order), then the rest.
    public var listedConversations: [Conversation] {
        let listed = conversations.filter { $0.meetingOf == nil }
        return listed.filter { $0.pinned == true } + listed.filter { $0.pinned != true }
    }

    // Asks for a new name; the list keeps its order (renaming is not new activity).
    func rename(_ id: UUID) {
        guard let i = conversations.firstIndex(where: { $0.id == id }) else { return }
        let alert = NSAlert()
        alert.messageText = L("대화 이름 바꾸기", "Rename chat")
        let field = NSTextField(string: conversations[i].title)
        field.frame = NSRect(x: 0, y: 0, width: 280, height: 24)
        alert.accessoryView = field
        alert.addButton(withTitle: L("바꾸기", "Rename"))
        alert.addButton(withTitle: L("취소", "Cancel"))
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        _ = rename(id, to: field.stringValue)
    }

    // The new name itself (the phone's rename, and the window above): false for an empty name or a chat that is gone.
    func rename(_ id: UUID, to text: String) -> Bool {
        let name = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, let index = conversations.firstIndex(where: { $0.id == id }) else { return false }
        conversations[index].title = String(name.prefix(80))
        ChatStore.save(conversations[index])
        return true
    }

    func togglePin(_ id: UUID) {
        _ = setPinned(id, conversations.first { $0.id == id }?.pinned != true)
    }

    // Pinned or not as asked (the phone sends the state it shows, so a second tap from a stale list does not undo the first).
    func setPinned(_ id: UUID, _ on: Bool) -> Bool {
        guard let i = conversations.firstIndex(where: { $0.id == id }), conversations[i].hasContent, conversations[i].meetingOf == nil else { return false }
        conversations[i].pinned = on ? true : nil
        ChatStore.save(conversations[i])
        return true
    }

    // Deletes every saved chat (or all but the pinned ones), each the same way as deleting one.
    public var canDeleteAll: Bool {
        !stoppingJobsForDeletion && !anyRunning && !importingMaterials && conversations.contains { $0.hasContent && $0.meetingOf == nil }
    }
    public func deleteAll() {
        guard !stoppingJobsForDeletion, !anyRunning, !importingMaterials else { return }
        let saved = conversations.filter { $0.hasContent && $0.meetingOf == nil }
        guard !saved.isEmpty else { return }
        let pinnedCount = saved.filter { $0.pinned == true }.count
        let alert = NSAlert()
        alert.messageText = L("대화 \(saved.count)개를 모두 지울까요?", "Delete all \(saved.count) chats?")
        alert.informativeText = L("각 대화의 질문·답변·그림·첨부 사본·작업 결과, 그 대화들이 만든 세션 기록과 파일 백업까지 지워져요. 되돌릴 수 없어요. 연결한 원본 폴더와 Gemini 자체 기록은 그대로예요.",
                                  "Each chat's messages, pictures, attachment copies, results, and the sessions and file backups they created are deleted. This cannot be undone. Linked original folders and Gemini's own history stay.")
        alert.addButton(withTitle: L("모두 삭제", "Delete all"))
        if pinnedCount > 0 { alert.addButton(withTitle: L("고정한 \(pinnedCount)개는 남기기", "Keep \(pinnedCount) pinned")) }
        alert.addButton(withTitle: L("취소", "Cancel"))
        alert.buttons.first?.hasDestructiveAction = true
        let answer = alert.runModal()
        let keepPinned: Bool
        switch answer {
        case .alertFirstButtonReturn: keepPinned = false
        case .alertSecondButtonReturn where pinnedCount > 0: keepPinned = true
        default: return
        }
        let chosen = saved.filter { !(keepPinned && $0.pinned == true) }
        let ids = Set(chosen.map(\.id))
        confirmJobDeletion(chosen) {
            guard !self.anyRunning, !self.importingMaterials else {
                self.deletionBlocked(L("답변이나 자료 가져오기가 진행 중이에요. 끝난 뒤 다시 시도해 주세요.", "A reply or material import is in progress. Try again when it finishes."))
                return
            }
            let failed = self.removeChats(self.conversations.filter { ids.contains($0.id) })
            if failed > 0 {
                let failure = NSAlert()
                failure.messageText = L("\(failed)개 대화를 지우지 못했어요", "Could not delete \(failed) chats")
                failure.informativeText = L("저장된 파일을 지우지 못한 대화는 그대로 남겨뒀어요.", "Chats whose files could not be deleted were kept.")
                failure.runModal()
            }
        }
    }

    private func deletionRooms(_ chats: [Conversation]) -> Set<UUID> {
        Set(chats.flatMap { [$0.id] + meetings(of: $0.id).map(\.id) })
    }

    private func deletionBlocked(_ reason: String) {
        let alert = NSAlert()
        alert.messageText = L("채팅을 삭제하지 않았어요", "Chats were not deleted")
        alert.informativeText = reason
        alert.runModal()
    }

    private func confirmJobDeletion(_ chats: [Conversation], alert: NSAlert? = nil,
                                    confirm: (NSAlert) -> NSApplication.ModalResponse = { $0.runModal() },
                                    then delete: @escaping () -> Void) {
        guard !stoppingJobsForDeletion else { return }
        func activeJobs() -> [(room: UUID, id: String)] {
            deletionRooms(chats).flatMap { room in JobLink.shared.running(room: room).map { (room, $0.id) } }
        }
        let jobs = activeJobs()
        guard !jobs.isEmpty else {
            guard let alert else { delete(); return }
            alert.addButton(withTitle: L("삭제", "Delete"))
            alert.addButton(withTitle: L("취소", "Cancel"))
            alert.buttons.first?.hasDestructiveAction = true
            guard confirm(alert) == .alertFirstButtonReturn else { return }
            confirmJobDeletion(chats, confirm: confirm, then: delete)
            return
        }
        let prompt = alert ?? NSAlert()
        if alert == nil {
            prompt.messageText = L("지울 채팅에서 작업이 실행 중이에요", "Jobs are running in the chats being deleted")
        } else {
            prompt.informativeText += "\n\n"
        }
        prompt.informativeText += L("실행 중인 작업 \(jobs.count)개가 있어요. 그냥 지우면 작업은 계속되고 채팅 폴더의 로그는 지워져요.",
                                    (jobs.count == 1 ? "One job is running. " : "\(jobs.count) jobs are running. ")
                                    + "If you delete now, the jobs keep running and the logs in the chat folders are deleted.")
        prompt.addButton(withTitle: L("멈추고 지우기", "Stop and Delete"))
        prompt.addButton(withTitle: L("그냥 지우기 (작업은 계속)", "Delete and Keep Jobs Running"))
        prompt.addButton(withTitle: L("취소", "Cancel"))
        prompt.buttons.prefix(2).forEach { $0.hasDestructiveAction = true }
        let answer = confirm(prompt)
        guard !stoppingJobsForDeletion else { return }
        switch answer {
        case .alertFirstButtonReturn:
            let confirmed = activeJobs()
            guard !confirmed.isEmpty else { delete(); return }
            stoppingJobsForDeletion = true
            DispatchQueue.global(qos: .userInitiated).async {
                for job in confirmed { JobLink.shared.stop(id: job.id, room: job.room) }
                DispatchQueue.main.async {
                    defer { self.stoppingJobsForDeletion = false }
                    guard activeJobs().isEmpty else {
                        self.deletionBlocked(L("아직 실행 중인 작업이 있어요. 작업을 확인하고 다시 시도해 주세요.", "Jobs are still running. Check them and try again."))
                        return
                    }
                    delete()
                }
            }
        case .alertSecondButtonReturn: delete()
        default: break
        }
    }

    // Removes these chats (files, sessions, backups) and their list rows; returns how many failed.
    @discardableResult
    func removeChats(_ chats: [Conversation]) -> Int {
        var failed = 0
        for conversation in chats {
            // Its meetings first: a chat whose meeting could not be deleted is kept, so no meeting is left without its chat.
            guard removeMeetings(of: conversation.id) == 0 else { failed += 1; continue }
            do {
                try ChatStore.delete(conversation)   // its waiting pictures go with its .assets folder
                conversations.removeAll { $0.id == conversation.id }
                roomDrafts[conversation.id] = nil
            } catch { failed += 1 }
        }
        // Leave exactly one empty "new chat": the open one if it is empty, else a fresh one.
        dropBlanks(except: currentID)
        if !conversations.contains(where: { $0.id == currentID }) {
            pendingImages = []; attachmentError = nil; draft = ""; draftMentions = []
            let fresh = Conversation()
            conversations.insert(fresh, at: 0)
            currentID = fresh.id
        }
        return failed
    }

    var runningTodoRooms: Set<UUID> {
        guard !runningRooms.isEmpty else { return [] }
        return runningRooms.union(conversations.compactMap { runningRooms.contains($0.id) ? $0.sidebarParent : nil })
    }

    var openTodoChat: UUID? { showingChat ? current.sidebarParent ?? currentID : nil }

    private func finishedTodoCleanupScope(project: String, todo: TodoData) -> (rooms: [Conversation], protected: Set<UUID>) {
        let chats = listedConversations.filter { $0.hasContent && $0.workspace?.project.map(SidebarProjects.key) == project }
        let running = runningTodoRooms
        let protected = running.union([currentID, current.sidebarParent ?? currentID])
        let group = SidebarProjects.group(chats, todo: todo, pinned: [], withLists: false).projects.first
        let rooms = group.map { SidebarProjects.runningFirst($0, todo: todo, running: running, groupPieces: true).finishedChats } ?? []
        return (rooms, protected)
    }

    public func finishedTodoChatCounts(project: String) -> (old: Int, all: Int) {
        let todo = TodoStore.shared.snapshot
        let scope = finishedTodoCleanupScope(project: project, todo: todo)
        let old = SidebarProjects.deletable(scope.rooms, todo: todo, meetings: meetings(of:),
                                            before: Date().addingTimeInterval(-30 * 86400), protected: scope.protected).count
        let all = SidebarProjects.deletable(scope.rooms, todo: todo, protected: scope.protected).count
        return (old, all)
    }

    // The project board uses the same confirmation for either cutoff. The TODO records stay on the board.
    public func deleteFinishedTodoChats(project: String, olderThan days: Int?) {
        deleteFinishedTodoChats(project: project, olderThan: days) { $0.runModal() == .alertFirstButtonReturn }
    }

    func deleteFinishedTodoChats(project: String, olderThan days: Int?, confirm: (NSAlert) -> Bool) {
        func candidates(before cutoff: Date?) -> [Conversation] {
            let todo = TodoStore.shared.current
            let scope = finishedTodoCleanupScope(project: project, todo: todo)
            return SidebarProjects.deletable(scope.rooms, todo: todo, meetings: meetings(of:), before: cutoff, protected: scope.protected)
        }
        guard !stoppingJobsForDeletion, !importingMaterials else { return }
        let cutoff = days.map { Date().addingTimeInterval(-Double($0) * 86400) }
        let chosen = Set(candidates(before: cutoff).map(\.id))
        guard !chosen.isEmpty else { return }
        let alert = NSAlert()
        alert.messageText = L("끝난 TODO 채팅 \(chosen.count)개를 영구 삭제할까요?", "Permanently delete \(chosen.count) finished TODO chats?")
        alert.informativeText = L("채팅의 질문·답변, 회의, 세션 기록, 작업 결과, 파일 되돌리기(Undo) 백업이 지워져요. 되돌릴 수 없어요.\n할 일 보드의 TODO 기록(제목·결과·바뀐 파일·걸린 시간)과 TODO 첨부는 그대로 남아요. 프로젝트 폴더와 Git 기록도 그대로예요.",
                                  "Their messages, meetings, sessions, results and Undo backups are deleted. This cannot be undone.\nThe TODOs on the board (title, result, changed files, time) and their attachments stay, and so do the project folder and its Git history.")
        alert.addButton(withTitle: L("영구 삭제", "Delete"))
        alert.addButton(withTitle: L("취소", "Cancel"))
        alert.buttons.first?.hasDestructiveAction = true
        guard confirm(alert) else { return }
        guard !importingMaterials else {
            deletionBlocked(L("자료를 가져오는 중이에요. 끝난 뒤 다시 시도해 주세요.", "A material import is in progress. Try again when it finishes."))
            return
        }
        // The modal can yield to an update. Keep only confirmed rooms that are still eligible.
        let stillEligible = candidates(before: cutoff).filter { chosen.contains($0.id) }
        guard !stillEligible.isEmpty else {
            deletionBlocked(L("삭제할 수 있는 끝난 TODO 채팅이 없어요.", "There are no finished TODO chats eligible for deletion."))
            return
        }
        confirmJobDeletion(stillEligible) {
            guard !self.importingMaterials else {
                self.deletionBlocked(L("자료를 가져오는 중이에요. 끝난 뒤 다시 시도해 주세요.", "A material import is in progress. Try again when it finishes."))
                return
            }
            let confirmed = Set(stillEligible.map(\.id))
            let eligible = candidates(before: cutoff).filter { confirmed.contains($0.id) }
            guard eligible.count == confirmed.count else {
                self.deletionBlocked(L("삭제할 수 있는 TODO 채팅 목록이 바뀌었어요. 다시 시도해 주세요.", "The list of TODO chats eligible for deletion changed. Try again."))
                return
            }
            let failed = self.removeChats(eligible)
            if failed > 0 {
                let failure = NSAlert()
                failure.messageText = L("\(failed)개 채팅을 지우지 못했어요", "Could not delete \(failed) chats")
                failure.informativeText = L("지우지 못한 채팅은 목록에 남겨뒀어요. 일부 자료는 이미 지워졌을 수 있어요.", "Chats that could not be deleted were kept in the list. Some of their files may already be gone.")
                failure.runModal()
            }
        }
    }

    // Permanently deletes a whole project from the app (SidebarProjects.key): every chat of it (pinned ones, the
    // worktrees' chats and the meetings too), its TODO lists with their TODOs and attachments, and its project info.
    // The folder on disk and its Git history stay. Refused while any of it runs; checked again after asking.
    func deleteProject(_ key: String, name: String) {
        guard !stoppingJobsForDeletion, !importingMaterials else { return }
        func scope() -> (chats: [Conversation], meetings: Int, lists: Set<UUID>, todos: Int) {
            let chats = conversations.filter { $0.meetingOf == nil && $0.workspace?.project.map(SidebarProjects.key) == key }
            let todo = TodoStore.shared.current
            let lists = Set(todo.lists.filter { $0.project.map(SidebarProjects.key) == key }.map(\.id))
            return (chats, chats.map { meetings(of: $0.id).count }.reduce(0, +), lists, todo.items.filter { lists.contains($0.listID) }.count)
        }
        func refusal(_ s: (chats: [Conversation], meetings: Int, lists: Set<UUID>, todos: Int)) -> String? {
            let rooms = s.chats.flatMap { [$0.id] + meetings(of: $0.id).map(\.id) }
            if !runningRooms.isDisjoint(with: rooms) { return L("이 프로젝트의 채팅이 답하는 중이에요. 끝난 뒤 다시 해 주세요.", "A chat of this project is answering. Try again when it is done.") }
            if TodoStore.shared.current.items.contains(where: { s.lists.contains($0.listID) && $0.state == .running }) {
                return L("이 프로젝트의 TODO가 진행 중이에요. 끝나거나 멈춘 뒤 다시 해 주세요.", "A TODO of this project is running. Try again when it is done or stopped.")
            }
            // A held todos.json reads as empty: its lists for this project could be there, so nothing is deleted.
            if let locked = TodoStore.shared.locked { return locked }
            if ProjectInfoStore.shared.isLocked { return L("project-info.json을 읽지 못해서 프로젝트를 지우지 않았어요. 파일을 확인해 주세요.", "project-info.json could not be read, so the project was not deleted. Please check the file.") }
            return nil
        }
        func tell(_ title: String, _ text: String) {
            let alert = NSAlert(); alert.messageText = title; alert.informativeText = text; alert.runModal()
        }
        let cannot = L("프로젝트를 삭제할 수 없어요", "Cannot delete the project")
        let first = scope()
        if let why = refusal(first) { tell(cannot, why); return }
        let alert = NSAlert()
        alert.messageText = L("‘\(name)’ 프로젝트를 삭제할까요?", "Delete the project “\(name)”?")
        alert.informativeText = L("앱에서 이 프로젝트를 통째로 영구 삭제해요. 되돌릴 수 없어요.\n• 채팅 \(first.chats.count)개 (고정한 채팅, 같은 저장소의 다른 작업 폴더 채팅 포함)와 회의 기록 \(first.meetings)개, 그 세션·작업 결과·Undo 백업\n• TODO \(first.todos)개와 그 첨부\n• 프로젝트 정보 (바꾼 이름, 폴더, 링크)\n\n디스크의 프로젝트 폴더와 파일, Git 기록은 그대로예요. 나중에 폴더를 다시 연결하면 새 프로젝트로 시작해요.",
                                  "This permanently deletes the whole project from the app. This cannot be undone.\n• \(first.chats.count) chats (pinned ones and the chats of other worktrees of this repository too) and \(first.meetings) meeting records, with their sessions, results and Undo backups\n• \(first.todos) TODOs and their attachments\n• The project info (its name, folders and links)\n\nThe project folder on disk, its files and its Git history stay. Linking the folder again starts a new project.")
        alert.addButton(withTitle: L("프로젝트 삭제", "Delete Project"))
        alert.addButton(withTitle: L("취소", "Cancel"))
        alert.buttons.first?.hasDestructiveAction = true
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        // Checked again: a chat may have started answering, a TODO started or a chat joined while the alert was up.
        let chosen = scope()
        if let why = refusal(chosen) { tell(cannot, why); return }
        let confirmed = deletionRooms(chosen.chats)
        confirmJobDeletion(chosen.chats) {
            guard !self.importingMaterials else {
                tell(cannot, L("자료를 가져오는 중이에요. 끝난 뒤 다시 시도해 주세요.", "A material import is in progress. Try again when it finishes."))
                return
            }
            let current = scope()
            if let why = refusal(current) { tell(cannot, why); return }
            guard self.deletionRooms(current.chats) == confirmed, current.lists == chosen.lists, current.todos == chosen.todos else {
                tell(cannot, L("프로젝트의 채팅이나 TODO가 바뀌었어요. 다시 시도해 주세요.", "The project's chats or TODOs changed. Try again."))
                return
            }
            // The TODOs first, in one save: if that fails nothing is deleted.
            do { try TodoStore.shared.deleteLists(chosen.lists) } catch { tell(cannot, error.localizedDescription); return }
            if self.viewingBoard && self.boardProject == key { self.viewingBoard = false; self.boardProject = nil }
            let failed = self.removeChats(current.chats)
            if failed > 0 {
                // What is left stays a project, with its name, folders and links.
                tell(L("\(failed)개 채팅을 지우지 못했어요", "Could not delete \(failed) chats"),
                     L("TODO는 지웠고, 지우지 못한 채팅은 프로젝트에 남겨뒀어요. 다시 삭제해 보세요.", "The TODOs are deleted; the chats that could not be deleted stay in the project. Try deleting it again."))
                return
            }
            do { try ProjectInfoStore.shared.forget(key) } catch {
                tell(L("프로젝트 정보를 지우지 못했어요", "Could not delete the project info"),
                     L("채팅과 TODO는 지웠어요. 프로젝트 이름·폴더·링크는 남아 있어서, 폴더를 다시 연결하면 다시 보여요.\n", "The chats and TODOs are deleted. Its name, folders and links are left and show again if the folder is linked again.\n") + error.localizedDescription)
            }
            SidebarFold.shared.forget(key)
        }
    }

    func delete(_ id: UUID, confirm: (NSAlert) -> NSApplication.ModalResponse = { $0.runModal() }) {
        guard !stoppingJobsForDeletion, !runningRooms.contains(id),
              let conversation = conversations.first(where: { $0.id == id }) else { return }
        let alert = NSAlert()
        alert.messageText = L("이 대화를 영구 삭제할까요?", "Permanently delete this chat?")
        alert.informativeText = L("‘\(conversation.title)’의 질문, 답변, 대화 요약을 저장된 파일과 함께 삭제합니다. 되돌릴 수 없어요.", "This deletes all messages, answers, and the summary in “\(conversation.title)”, including its saved file. This cannot be undone.")
        alert.informativeText += L("\n이 방이 만든 세션 기록, 자료·첨부 사본, 작업 결과, 파일 백업도 함께 지워져요. 연결한 원본 폴더와 Gemini 자체 기록은 그대로예요.",
                                   "\nThe sessions, material and attachment copies, results and file backups this chat created are deleted too. Linked original folders and Gemini's own history stay.")
        confirmJobDeletion([conversation], alert: alert, confirm: confirm) {
            guard self.runningRooms.isDisjoint(with: self.deletionRooms([conversation])) else {
                self.deletionBlocked(L("이 채팅이나 하위 채팅에서 답변 중이에요. 끝난 뒤 다시 시도해 주세요.", "This chat or one of its sub-chats is answering. Try again when it finishes."))
                return
            }
            guard let latest = self.conversations.first(where: { $0.id == id }) else {
                self.deletionBlocked(L("선택한 채팅이 목록에서 사라졌어요.", "The selected chat is no longer in the list."))
                return
            }
            self.deleteConfirmed(latest)
        }
    }

    // The phone's delete, after its own confirm: the same checks as delete, but why not instead of a window on this Mac.
    // A chat with jobs still running is left to the Mac, whose window asks whether to stop them.
    func deleteAsked(_ id: UUID) -> String? {
        guard let conversation = conversations.first(where: { $0.id == id }), conversation.meetingOf == nil else {
            return L("대화를 찾지 못했어요.", "Chat not found.")
        }
        guard !stoppingJobsForDeletion, runningRooms.isDisjoint(with: deletionRooms([conversation])) else {
            return L("이 채팅이나 하위 채팅에서 답변 중이에요. 끝난 뒤 다시 시도해 주세요.", "This chat or one of its sub-chats is answering. Try again when it finishes.")
        }
        guard deletionRooms([conversation]).allSatisfy({ JobLink.shared.running(room: $0).isEmpty }) else {
            return L("이 채팅에서 작업이 실행 중이에요. Mac에서 지워 주세요.", "A job is running in this chat. Delete it on the Mac.")
        }
        do { try remove(conversation) } catch {
            return L("저장된 파일을 지우지 못해 대화를 그대로 유지했어요. ", "The saved file could not be deleted. The chat was kept. ") + error.localizedDescription
        }
        return nil
    }

    private func deleteConfirmed(_ conversation: Conversation) {
        do {
            try remove(conversation)
        } catch {
            let failure = NSAlert()
            failure.messageText = L("대화를 삭제하지 못했어요", "Could not delete chat")
            failure.informativeText = L("저장된 파일을 지우지 못해 대화를 그대로 유지했습니다.\n", "The saved file could not be deleted. Your chat has been kept.\n") + error.localizedDescription
            failure.runModal()
        }
    }

    private func remove(_ conversation: Conversation) throws {
        let id = conversation.id
        try ChatStore.delete(conversation)
        conversations.removeAll { $0.id == id }
        roomDrafts[id] = nil
        removeMeetings(of: id)
        if currentID == id {
            pendingImages = []
            attachmentError = nil
            draft = ""
            draftMentions = []
            let fresh = Conversation()
            conversations.insert(fresh, at: 0)
            currentID = fresh.id
        }
    }

    func send() {
        guard currentID != Self.eyeRoom, canSend else { return }
        // Plain chat: "@Name" picked from the list, or typed ("@지피", "@ㅋㄹㄷ"), sends this one message to those accounts;
        // "/work " at the start picks the way for this message, like the chip in the message box (prepare).
        let message = QueuedMessage(text: draft, images: pendingImages.isEmpty ? nil : pendingImages,
                                    mentions: draftMentions.isEmpty ? nil : draftMentions, route: (forcedRoute ?? pickedRoute)?.rawValue)
        if running {
            enqueue(message, room: currentID)
        } else {
            let ready = prepare(message, room: currentID, forced: forcedRoute != nil)
            switch sendToTodo(ready, room: currentID) {
            case .failed(let reason): attachmentError = reason; return
            case .sent(let note): clearDraft(); attachmentError = note; return
            case .notTodo:
                if let reason = startTurn(room: currentID, question: ready.question, mentioned: ready.mentioned, images: ready.images, forced: ready.picked) {
                    attachmentError = reason
                    return
                }
            }
        }
        clearDraft()
        attachmentError = nil
    }
    private func clearDraft() {
        draftMentions = []
        mentionQuery = nil
        slashMenu = nil; drawSlash = nil; drawText = nil; drawClosed = false
        pendingImages = []
        draft = ""
        pickedRoute = nil
    }

    // The ways the message box offers for the open chat (RouteChoice.offered); none in the team modes.
    var routeChoices: [RouteChoice] {
        guard Self.modernModes && configuration.mode == 0, current.meetingOf == nil else { return [] }
        return RouteChoice.offered(project: current.workspace?.project != nil)
    }

    // Starts a turn in any chat, whether it is open or not (send() is the message box's way in): the same
    // members, routes and workers as a typed message. The message box, its pictures and the open chat are
    // left as they are. On the main thread. Returns why nothing started, nil when the turn started.
    @discardableResult
    func startTurn(room id: UUID, question: String, mentioned: [String] = [], images: [ChatImage] = [],
                   forced: RouteChoice? = nil, extra: String = "") -> String? {
        guard host == nil, conversations.contains(where: { $0.id == id }) else { return L("대화를 찾지 못했어요.", "Chat not found.") }
        guard id != Self.eyeRoom else { return L("Eye 기록은 읽기 전용이에요.", "Eye history is read only.") }
        if runningRooms.contains(id) { return L("이 대화는 아직 답하는 중이에요.", "This chat is still answering.") }
        // Places kept for approved sub-rooms count for every other chat; a sub-room only needs a free place.
        let kept = conversation(id).subOf == nil ? subWaiting.count : 0
        guard runningRooms.count + kept < Self.maxRunning, !importingMaterials else {
            return L("동시에 \(Self.maxRunning)개 대화까지 답할 수 있어요. 하나가 끝나면 보낼 수 있어요.",
                     "Up to \(Self.maxRunning) chats can answer at once. Send when one finishes.")
        }
        if extra.isEmpty, let typed = Pictures.direct(question) { return startDirectPicture(room: id, question: question, typed: typed, images: images) }
        // A picture model picked as the chat's model: every message is drawn as written (no @ to another AI).
        if extra.isEmpty, mentioned.isEmpty, let repo = picturePick(id) {
            return startDirectPicture(room: id, question: question, typed: question, images: images, model: repo)
        }
        let plain = Self.modernModes && configuration(of: id).mode == 0
        // Two or more members: in a plain chat they all answer every message (the lead first, the only one that may
        // change files); in a project chat the lead works and the others review (Peer.swift). @ replaces them for
        // this one message.
        if plain { settleMembers(room: id) }
        // @ two local models in one message: they would load in turn (only one fits); the message stays in the box.
        if mentioned.filter({ name in model.accounts.contains { $0.id == name && $0.provider == .ollama } }).count >= 2 {
            return L("로컬 모델은 한 메시지에 하나만 부를 수 있어요. @ 로컬 모델을 하나만 남겨 주세요.",
                     "Only one local model can be called per message. Keep one @ local model.")
        }
        let project = conversation(id).workspace?.project != nil
        let pickedMembers = plain && project ? memberIDs(room: id) : []
        let leadID = configuration(of: id).leadID
        let handLocal = plain && project ? Self.handPickedLocal(mentioned: mentioned, members: pickedMembers, leadID: leadID, accounts: model.accounts) : nil
        let todo = TodoStore.shared.current.items.first { $0.room == id && $0.state == .running }
        let todoRun = todo != nil
        let crew = plain && mentioned.isEmpty ? self.crew(project: project, room: id) : nil
        if let crew, configuration(of: id).lastSoloAccountID != crew.lead { configure(room: id) { $0.lastSoloAccountID = crew.lead } }
        let members = crew.map { project ? [$0.lead] : [$0.lead] + $0.others } ?? []
        let localChecker = handLocal == nil ? nil : Self.localReviewer(members: pickedMembers, accounts: model.accounts,
            usage: model.latestUsage, lock: lock(of: id), off: autoOff, automatic: !todoRun)
        // No members checked in a project chat (alone or with @ one AI): its work is reviewed like a TODO's, by an AI the app picks.
        let autoReview = plain && project && !todoRun && handLocal == nil && mentioned.count <= 1 && memberIDs(room: id).isEmpty
        let autoCheckers = autoReview ? Self.autoReviewers(model.accounts, usage: model.latestUsage, picks: model.autoTeamPicks,
                                                           except: mentioned.first) { self.autoAllowed($0, room: id) } : []
        let reviewers = handLocal != nil ? localChecker.map { [$0.id] } ?? [] : project ? crew?.others ?? autoCheckers : []
        let called = handLocal.map { [$0] } ?? (mentioned.isEmpty ? members : mentioned)
        // A project chat: each message is sorted into one (the lead answers, read only), all (several answer, read only),
        // work (the lead works, the others review) or a meeting before anyone starts (Route.swift), whatever number of
        // members it has. @ skips this: one picked AI handles it, two or more give opinions. A TODO's own run is its task.
        let standing = plain && project && mentioned.isEmpty ? standingMembers(room: id) : []
        // A way picked by the user (the chip, "/work", "Run as work") is not sorted. With @ the picked AIs answer that way:
        // @A @B + work, A works and B reviews; @A + work, A works and the other members review.
        // Members left automatic (none checked): a message that asks for a meeting holds one, one that asks several AIs
        // for views in so many words gets theirs (Route.asksMeeting, Route.askedViewers), each with AIs the app picks
        // (meetingTeam: two to four when that many can come); so does a project chat's message judged all. Not in a
        // TODO's own run: its text is a task, not a way.
        let autoMembers = plain && mentioned.isEmpty && memberIDs(room: id).isEmpty
        let meeting = plain && (forced == .meeting || (forced == nil && !todoRun && Route.asksMeeting(question)))
        // Asking several AIs in so many words ("2명 의견 줘") works in a plain chat too, with as many as asked for.
        let asked = !meeting && autoMembers && forced == nil && !todoRun ? Route.askedViewers(question) : nil
        let autoViews = !meeting && autoMembers && forced == nil && !todoRun && asked != nil
        // Judged (Route.swift): a project chat's message with no way picked, no @ and no rule above that decided it.
        let judging = !meeting && plain && project && mentioned.isEmpty && !todoRun && forced == nil && !autoViews
        let autoAsked = autoMembers && !meeting && (forced == .all || autoViews || judging)
        let autoTeam = autoAsked
            ? Self.meetingTeam(model.accounts, usage: model.latestUsage, most: asked ?? Self.meetingMost,
                                 picks: model.autoTeamPicks) { self.autoAllowed($0, room: id) }.map(\.id) : []
        let sorting = !meeting && (judging || (forced != nil && project && plain) || (forced == .all && autoMembers) || autoViews)
        // Two or more picked with @ in a project chat and no way picked: their opinions, read only, never work.
        let pickedOpinion = plain && project && mentioned.count >= 2 && forced == nil
        let opinionLead = crew?.lead ?? standing.first { id in model.accounts.contains { $0.id == id && [.claude, .codex, .gemini].contains($0.provider) } } ?? standing.first
        let opinionMembers = !mentioned.isEmpty ? mentioned : opinionLead.map { lead in [lead] + standing.filter { $0 != lead } } ?? []
        let doers = mentioned.isEmpty ? called : Array(mentioned.prefix(1))
        let checkers = handLocal != nil || mentioned.isEmpty ? reviewers : mentioned.count >= 2 ? Array(mentioned.dropFirst())
            : autoReview ? autoCheckers : project ? memberIDs(room: id).filter { member in
                member != mentioned[0] && model.accounts.contains { $0.id == member && [.claude, .codex, .gemini].contains($0.provider) && permits($0, room: id) }
                && model.latestUsage[member]?.needsLogin != true && (model.latestUsage[member]?.leftNow ?? 50) > 0
            } : []
        // Who works and who checks, shown above the answer: "Work · Qwen works, Claude (auto) reviews".
        let localNote = handLocal.map { lead -> String in
            let name = { (accountID: String) in self.model.accounts.first { $0.id == accountID }.map(self.label) ?? accountID }
            let checker = localChecker.map { account in
                let automatic = !pickedMembers.contains(account.id) || (todo?.workers.map(onlyLocal) == true)
                return name(account.id) + (automatic ? L(" (자동)", " (auto)") : "")
            }
            return Self.routeNote(.work, by: nil, names: [name(lead)], reviewers: checker.map { [$0] } ?? [], forced: true)
                + (checker == nil ? L(" · 검수할 클라우드 AI 없음 → commit 안 함", " · no cloud AI to check → not committed") : "")
        }
        let team = called.isEmpty ? pickTeam(room: id) : called.compactMap { id in model.accounts.first { $0.id == id } }
        // What the judge may pick: a local lead answers alone or works; several views need two who can give them (or the
        // app's picks); a meeting needs AIs that can meet. Who answers is the judge offline (a large local model).
        let judgedMeeting = judging && handLocal == nil ? meetingMembers(room: id, mentioned: [], fallback: team) : []
        let offered: [RouteChoice] = [.one, .work] + (handLocal == nil && (autoMembers ? autoTeam.count >= 2 : opinionMembers.count >= 2) ? [.all] : [])
            + (judgedMeeting.isEmpty ? [] : [.meeting])
        let answerer = (handLocal ?? opinionLead ?? team.first?.id).flatMap { id in model.accounts.first { $0.id == id } }
        let goalLive = conversation(id).goal?.live == true
        let holder = project && !todoRun ? busyHolder(room: id) : ""
        // A meeting (Meeting.swift): who meets, in a hidden chat of its own.
        let meetingTeam = meeting ? meetingMembers(room: id, mentioned: mentioned, fallback: team) : []
        if meeting && meetingTeam.isEmpty {
            return autoMembers && mentioned.isEmpty
                ? L("회의할 수 있는 AI가 없어요. 설정 → 채팅 → AI별 설정의 \"자동으로 부르기\"에서 로그인된 AI를 켜 주세요.",
                    "No AI can meet. Turn on a signed-in AI under \"Picked automatically\" in Settings → Chat → Settings by AI.")
                : L("회의할 수 있는 AI가 없어요. Claude·ChatGPT·Gemini 중 로그인된 AI를 참여시켜 주세요.", "No AI can meet. Add a signed-in Claude, ChatGPT or Gemini.")
        }
        var turn = ChatTurn(question: question)
        turn.askedAt = Date()
        turn.mentions = mentioned.isEmpty ? nil : mentioned
        let config = configuration(of: id)
        turn.mode = config.mode
        turn.modeVersion = Self.modernModes ? 2 : nil
        turn.images = images.isEmpty ? nil : images
        let perAI = min(10, max(2, config.turnsPerAI ?? 4))
        if (Self.modernModes && (1...2).contains(config.mode)) || (!Self.modernModes && config.mode == 3) {
            turn.turnsPerAI = perAI; turn.maxTurns = perAI * team.count
        }
        // A meeting needs only its own team (it may be Gemini alone, which does not answer this chat by itself).
        guard team.count > 0 || !meetingTeam.isEmpty else {
            turn.error = L("답할 수 있는 AI가 없어요. 참여 AI를 켜고, 설정에서 로그인됐는지 확인해 주세요.", "No AI is available. Enable a participant and check its sign-in in Settings.")
            return turn.error
        }
        activeSessionRoom = config.sessionsOn && (Self.modernModes || config.mode == 3) ? id : nil
        let chat = conversation(id)
        activeMaterials = chat.documents ?? []
        let solo = Self.modernModes && config.mode == 0
        activeWorkspace = solo ? soloBinding(id) : chat.workspace
        if !solo, var readOnly = activeWorkspace, readOnly.project != nil {
            readOnly.project = nil
            readOnly.level = .view
            readOnly.roots = readOnly.roots.map { WorkspaceRoot(path: $0.path, directory: $0.directory) }
            activeWorkspace = readOnly
        }
        activeAdversarial = Self.modernModes && config.mode == 2
        activeSpeechLength = SpeechLength.clamp(config.speechLength)
        // Mode 0 names its folders after the session marker, so a new file does not restart the session.
        activeDocumentText = solo ? MaterialContext.overview(activeMaterials) : activeWorkspace?.description ?? MaterialContext.overview(activeMaterials)
        let history = chat.turns
        // Everything earlier in this chat that the AIs should see: the user's photos and the pictures
        // the AIs drew, in order. New pictures made in this turn are added as they arrive.
        var shared: [(ChatImage, String)] = []
        for t in history + [turn] {
            shared += (t.images ?? []).map { ($0, "attachment \($0.id.uuidString), user message: \(t.question.prefix(160))") }
            for entry in t.entries { shared += (entry.images ?? []).map { ($0, "\($0.name.replacingOccurrences(of: ".png", with: "")) drawn by \(entry.speaker)" + Self.madeNote($0)) } }
            shared += (t.finalImages ?? []).map { ($0, "\($0.name.replacingOccurrences(of: ".png", with: "")) in the final answer by \(t.finalBy ?? "")" + Self.madeNote($0)) }
        }
        let sent = Self.picturesToSend(shared.map(\.1), current: (turn.images ?? []).count, question: question)
        pictureLock.lock()
        activeImages = shared.indices.filter(sent.contains).map { shared[$0].0.url }
        imageNumber = shared.count
        imageContext = shared.enumerated().map {
            "Image \($0.offset + 1): " + (sent.contains($0.offset) ? "" : "(not attached; the user can name \"Image \($0.offset + 1)\" to show it again) ") + $0.element.1
        }.joined(separator: "\n")
        nextPicture = Pictures.nextNumber(history)
        pictureLock.unlock()
        // Mode 1 sends the running summary, which only mode 1 updates. After messages in modes 2/3,
        // add those exchanges in full so mode 1 (and its next summary) knows about them.
        var summary = chat.summary
        if config.mode == 1 {
            let lastSummarized = history.lastIndex { ($0.mode ?? 1) == 1 && $0.final != nil }
            let since = history[(lastSummarized.map { $0 + 1 } ?? 0)...].filter { ($0.mode ?? 1) != 1 }
            if !since.isEmpty {
                summary += (summary.isEmpty ? "" : "\n\n") + "[요약 이후 다른 방식으로 나눈 대화 원문]\n" + Self.transcript(Array(since))
            }
        }
        // One more turn shown, so the oldest shown one does not drop off the top while the
        // view scrolls to the new one (that left the transcript blank until the next scroll).
        if id == currentID { shownTurns += 1 }
        change(id, save: true) { c in
            if c.turns.isEmpty { c.title = String(question.prefix(40)) }
            c.turns.append(turn)
        }
        let index = conversation(id).turns.count - 1
        let meetingID = meeting ? openMeeting(for: id, turn: turn, history: history) : UUID()
        let cancellation = DebateCancellation()
        let worker = Discussion(workerFor: self, room: id)
        worker.runCancellation = (Self.modernModes || config.mode == 3) ? cancellation : nil
        worker.activeSessionRoom = activeSessionRoom
        worker.activeMaterials = activeMaterials
        worker.activeWorkspace = activeWorkspace
        worker.activeAdversarial = activeAdversarial
        worker.activeSpeechLength = activeSpeechLength
        worker.activeDocumentText = activeDocumentText
        pictureLock.lock()
        worker.activeImages = activeImages; worker.imageContext = imageContext; worker.imageNumber = imageNumber; worker.nextPicture = nextPicture
        pictureLock.unlock()
        workers[id] = worker
        // Steering for a plain chat's answer (not a meeting or a TODO's run); only one AI answering alone uses it (Solo).
        if plain && !meeting && !todoRun {
            let channel = SteerChannel()
            channel.onRead = { [weak self] text in self?.steerRead(text, room: id, index: index) }
            worker.steer = channel; steers[id] = channel
        }
        runningRooms.insert(id)
        stoppingRooms.remove(id)
        let usage = model.latestUsage
        let rules = model.chatRules.trimmingCharacters(in: .whitespacesAndNewlines)
        // Work in a project chat while another chat or TODO is changing the project does not wait: the plan is answered read
        // only and a card asks the user (answerBusy). Only the chat's goal, a loop the user set going, waits for its turn
        // (acquireWaiting, naming who it waits for). A TODO's own run still fails as busy: its scheduler tries again without counting.
        let waitBusy = project && !todoRun && goalLive
        let debateLeader = Self.modernModes && !team.isEmpty && !team.contains(where: { $0.provider == config.leader }) ? team[0].provider : config.leader
        worker.work.async {
            // Only work that may write takes the repository lock, once its route is known: meetings, opinions and
            // one-member answers read the project, so other chats can talk while a TODO or chat is changing it.
            var projectLocks: [String] = []
            defer { ProjectWork.release(projectLocks) }
            func lock() -> Bool {
                do { projectLocks = try ProjectWork.acquire(worker.activeWorkspace); return true }
                catch { worker.finish(id, index, error: error.localizedDescription); return false }
            }
            if meeting {
                worker.runMeeting(question: question, history: history, rules: rules, team: meetingTeam, room: meetingID,
                                  cancellation: cancellation, id: id, index: index)
            } else if pickedOpinion {
                // Two or more picked with @ in a project chat: each gives an opinion, read only. "Run as work" sends it again without the @.
                let name = { (accountID: String) in worker.model.accounts.first { $0.id == accountID }.map(worker.label) ?? accountID }
                let note = Self.routeNote(.all, by: nil, names: mentioned.map(name), forced: true)
                worker.changeTurn(id, index, save: true) { $0.route = RouteChoice.all.route; $0.routeNote = note }
                worker.digestViews = true
                let binding = worker.activeWorkspace ?? worker.soloBinding(id)
                worker.activeWorkspace = Route.opinionView(binding, chatFolder: Self.chatFolder(id).path)
                let peer = worker.beginPeer(id: id, index: index, question: question, binding: worker.activeWorkspace ?? binding, cancellation: cancellation)
                worker.runSolo(question: question, history: history, rules: rules, config: config, mentions: mentioned,
                               cancellation: cancellation, id: id, index: index,
                               extra: Route.opinionNote(project: binding.project?.root ?? "", alone: false))
                worker.endPeer(peer)
            } else if solo && sorting {
                var route = forced ?? (autoViews ? .all : .one), by: String? = autoViews ? L("규칙", "rule") : nil, waited = false
                var judgedBy: String?
                if judging {
                    worker.changeTurn(id, index) { $0.status = L("어떻게 답할지 판정하는 중…", "Deciding how to answer…") }
                    (route, by) = worker.decideRoute(question: question, history: history, offered: offered,
                                                     pick: { worker.routeJudgeFor(room: id, answerer: answerer) }, room: id, picked: { judge in
                        guard let judge else { return }
                        worker.changeTurn(id, index) { $0.status = L("\(worker.judgeName(judge))가 어떻게 답할지 판정하는 중…", "\(worker.judgeName(judge)) is deciding how to answer…") }
                    }, cancellation: cancellation)
                    if cancellation.isCancelled { return worker.endSolo(id, index, stopped: true) }
                    if by != nil && by != L("규칙", "rule") { judgedBy = by }
                }
                let name = { (accountID: String) in worker.model.accounts.first { $0.id == accountID }.map(worker.label) ?? accountID }
                // Judged a meeting: the AIs found for it meet in a hidden chat of its own, as when asked for one.
                if route == .meeting && !judgedMeeting.isEmpty && forced == nil {
                    let room = DispatchQueue.main.sync { self.openMeeting(for: id, turn: self.conversation(id).turns[index], history: history) }
                    return worker.runMeeting(question: question, history: history, rules: rules, team: judgedMeeting, room: room,
                                             cancellation: cancellation, id: id, index: index, by: by)
                }
                if route == .meeting { route = .one }
                // Work while another writer holds the project: no waiting (only a goal waits), the plan and the card instead.
                if route == .work {
                    do {
                        guard let got = try worker.acquireWaiting(id, index, wait: waitBusy, holder: holder, cancellation: cancellation) else { return worker.endSolo(id, index, stopped: true) }
                        projectLocks = got.locks; waited = got.waited
                    } catch where ProjectWork.isBusy(error.localizedDescription) && !todoRun {
                        let lead = Array((handLocal.map { [$0] } ?? (opinionMembers.isEmpty ? team.map(\.id) : opinionMembers)).prefix(1))
                        return worker.answerBusy(question: question, history: history, rules: rules, config: config, holder: holder,
                                                 note: Self.routeNote(.work, by: by, names: lead.map(name), forced: forced != nil),
                                                 planned: by == L("규칙", "rule") || (forced == .work && history.last?.question == question),
                                                 answering: lead, cancellation: cancellation, id: id, index: index)
                    } catch { return worker.finish(id, index, error: error.localizedDescription) }
                }
                // Opinions never fall back to work: with fewer than two members ready (or picked by the app), the lead answers alone.
                // Views the app picks for (autoTeamPicks in Settings → Chat): only those AIs, one answers alone, none: no answer.
                let picked = route == .all && opinionMembers.count < 2 && autoAsked
                if picked && autoTeam.isEmpty {
                    worker.changeTurn(id, index, save: true) {
                        $0.error = L("의견을 줄 AI가 없어요. 설정 → 채팅 → AI별 설정의 \"자동으로 부르기\"에서 로그인된 AI를 켜 주세요.",
                                     "No AI can give a view. Turn on a signed-in AI under \"Picked automatically\" in Settings → Chat → Settings by AI.")
                    }
                    return worker.endSolo(id, index, stopped: false)
                }
                let viewers = picked ? autoTeam : opinionMembers
                if route == .all && viewers.count < 2 { route = .one }
                // Run again after members dropped out (none of them standing): whoever answers this chat now. A local lead answers alone.
                let answering = route == .one ? Array((handLocal.map { [$0] } ?? (picked ? autoTeam : opinionMembers.isEmpty ? team.map(\.id) : opinionMembers)).prefix(1)) : viewers
                guard route == .work || !answering.isEmpty else {
                    worker.changeTurn(id, index, save: true) { $0.error = L("답할 수 있는 AI가 없어요.", "No AI is available.") }
                    return worker.endSolo(id, index, stopped: false)
                }
                let note = route == .work
                    ? localNote ?? Self.routeNote(.work, by: by, names: doers.isEmpty ? team.map(worker.label) : doers.map(name),
                                                  reviewers: autoReview && !checkers.isEmpty ? [L("자동으로 고른 AI가", "an AI the app picks")] : checkers.map(name), forced: forced != nil)
                    : Self.routeNote(route, by: by, names: answering.map(name), forced: forced != nil)
                worker.changeTurn(id, index, save: true) { $0.route = route.route; $0.routeOne = route == .one ? true : nil; $0.routeNote = note; $0.routeJudged = judgedBy != nil ? true : nil }
                let binding = worker.activeWorkspace ?? worker.soloBinding(id)
                if route != .work {
                    worker.activeWorkspace = Route.opinionView(binding, chatFolder: Self.chatFolder(id).path)
                    worker.digestViews = route == .all
                    let peer = worker.beginPeer(id: id, index: index, question: question, binding: worker.activeWorkspace ?? binding, cancellation: cancellation)
                    worker.runSolo(question: question, history: history, rules: rules, config: config, mentions: answering,
                                   cancellation: cancellation, id: id, index: index,
                                   extra: Route.opinionNote(project: binding.project?.root ?? "", alone: answering.count == 1))
                    worker.endPeer(peer)
                } else {
                    let peer = worker.beginPeer(id: id, index: index, question: question, reviewers: checkers, binding: binding, cancellation: cancellation)
                    worker.runSolo(question: question, history: history, rules: rules, config: config, mentions: doers,
                                   reviewers: checkers, cancellation: cancellation, id: id, index: index,
                                   extra: (waited ? Route.waitedNote : "") + (forced == nil ? Route.workNote() : "") + extra)
                    worker.endPeer(peer)
                }
            } else if solo {
                var waited = false
                do {
                    guard let got = try worker.acquireWaiting(id, index, wait: waitBusy, holder: holder, cancellation: cancellation) else { return worker.endSolo(id, index, stopped: true) }
                    projectLocks = got.locks; waited = got.waited
                } catch where project && !todoRun && ProjectWork.isBusy(error.localizedDescription) {
                    // Work picked with @ while another job writes the project: the plan and the card, as above.
                    let name = { (accountID: String) in worker.model.accounts.first { $0.id == accountID }.map(worker.label) ?? accountID }
                    return worker.answerBusy(question: question, history: history, rules: rules, config: config, holder: holder,
                                             note: localNote ?? Self.routeNote(.work, by: nil, names: called.prefix(1).map(name), forced: true),
                                             planned: false, answering: Array(called.prefix(1)), cancellation: cancellation, id: id, index: index)
                } catch { return worker.finish(id, index, error: error.localizedDescription) }
                // ask_ai during the answer (Peer.swift); with reviewers (a project chat with two or more members, or none checked) also
                // a review of what changed, and the lead fixes what is right.
                let binding = worker.activeWorkspace ?? worker.soloBinding(id)
                if let localNote { worker.changeTurn(id, index, save: true) { $0.route = RouteChoice.work.route; $0.routeNote = localNote } }
                let peer = worker.beginPeer(id: id, index: index, question: question, reviewers: reviewers, binding: binding, cancellation: cancellation)
                worker.runSolo(question: question, history: history, rules: rules, config: config, mentions: called,
                             reviewers: reviewers, cancellation: cancellation, id: id, index: index, extra: (waited ? Route.waitedNote : "") + extra)
                worker.endPeer(peer)
            } else if !lock() {
                return
            } else if Self.modernModes && config.mode == 4 {
                worker.runVote(question: question, history: history, rules: rules, team: team,
                             leader: team.first { $0.id == config.leaderAccountID } ?? team.first { $0.provider == config.leader } ?? team[0],
                             cancellation: cancellation, id: id, index: index)
            } else if Self.modernModes && config.mode == 3 {
                worker.runCollaboration(question: question, history: history, rules: rules, team: team,
                                      leader: config.leaderAccountID, fallbackLeader: config.leader,
                                      cancellation: cancellation, id: id, index: index)
            } else if Self.modernModes || config.mode == 3 {
                worker.runDebate(question: question, history: history, rules: rules, team: team, leader: debateLeader,
                               perAI: perAI, cancellation: cancellation, id: id, index: index)
            } else if config.mode == 2 {
                worker.runSequential(question: question, history: history, rules: rules, team: team,
                                   leader: config.leader, id: id, index: index)
            } else {
                worker.run(question: question, summary: summary, rules: rules, team: team, usage: usage, id: id, index: index)
            }
        }
        return nil
    }

    // Per AI, the logged-in account with the most usage left (accounts at 0% are skipped).
    func pickTeam() -> [Account] { pickTeam(room: currentID) }
    func pickTeam(room: UUID) -> [Account] {
        let configuration = configuration(of: room)
        var providers: [Account.Provider] = []
        if useClaude { providers.append(.claude) }
        if useCodex { providers.append(.codex) }
        if useGemini { providers.append(.gemini) }
        if Self.modernModes || configuration.mode >= 2 {
            providers = configuration.order.filter { configuration.participants.contains($0) }
        }
        if Self.modernModes && configuration.mode == 0 { return soloNext(room: room).map { [$0] } ?? [] }
        // Vote: every account votes (personal and school ones too), except the ones turned off.
        if Self.modernModes && configuration.mode == 4 {
            let skipped = configuration.voteSkippedIDs ?? []
            // Two-Mac MLX models start only when asked by name: a vote would take the other Mac for one ballot.
            let voters = model.accounts.filter { account in
                !skipped.contains(account.id) && (account.provider != .ollama || model.localEnabled && !MLXCluster.isPair(account))
                && model.latestUsage[account.id]?.needsLogin != true && (model.latestUsage[account.id]?.leftNow ?? 50) > 0
            }
            // One Gemma at most (only one fits in memory): the first one not turned off for this vote.
            let gemma = voters.first { $0.provider == .ollama }
            return voters.filter { $0.provider != .ollama || $0.id == gemma?.id }
        }
        if Self.modernModes && configuration.mode == 3 {
            let picked = model.accounts.filter { account in
                (configuration.accountIDs?.contains(account.id) ?? false)
                && model.latestUsage[account.id]?.needsLogin != true && (model.latestUsage[account.id]?.leftNow ?? 50) > 0
            }
            let kept = Self.oneLocal(picked.map(\.id), accounts: model.accounts, prefer: configuration.leaderAccountID)
            return picked.filter { kept.contains($0.id) }
        }
        return providers.compactMap { provider in
            model.accounts.filter { $0.provider == provider }
                .compactMap { account -> (Account, Double)? in
                    let usage = model.latestUsage[account.id]
                    if usage?.needsLogin == true { return nil }
                    let left = usage?.leftNow ?? 50
                    return left > 0 ? (account, left) : nil
                }
                .max {
                    func score(_ item: (Account, Double)) -> Double {
                        guard configuration.sessionsOn else { return item.1 }
                        if nativeSessions.pinnedAccount(provider, room: room) == item.0.id { return 300 + item.1 }
                        return (NativeSessions.eligible(item.0) ? 200 : 0) + item.1
                    }
                    return score($0) < score($1)
                }?.0
        }
    }

    public func label(_ account: Account) -> String {
        // Illuminati is "Illuminati" (its model shows beside the reply); an entry of the old kind (one model) "Local (Qwen3 8B)".
        if Illuminati.isIt(account) { return account.name.isEmpty ? Illuminati.name : account.name }
        if account.provider == .ollama {
            var name = account.name
            for tail in [" (내 Mac)", " (this Mac)"] where name.hasSuffix(tail) { name = String(name.dropLast(tail.count)) }
            return L("로컬", "Local") + " (\(name))"
        }
        return account.name.hasPrefix(account.provider.title) ? account.name : "\(account.provider.title) (\(account.name))"
    }

    // Turn `index` of chat `room` as a Mac control grant sees it: Esc stops the chat's run, actions go under the reply.
    func screenAnswer(_ account: Account, room: UUID, index: Int) -> ChatApp.ScreenAnswer {
        ChatApp.ScreenAnswer(room: room, speaker: label(account),
                             stop: { [weak self] in
                                 DispatchQueue.main.async {
                                     // Answers run in a worker; its host keeps the room's run (as the Stop button does).
                                     guard let owner = self.map({ $0.host ?? $0 }), let token = owner.runToken(room) else { return }
                                     owner.stoppingRooms.insert(room); token.cancel()
                                 }
                             },
                             note: { [weak self] line in self?.changeTurn(room, index, save: true) { $0.macLog = ($0.macLog ?? []) + [line] } })
    }

    // Changes a conversation (on the main thread), saves it and moves it to the top of the list.
    func change(_ id: UUID, save: Bool = false, _ edit: @escaping (inout Conversation) -> Void) {
        if let host { return host.change(id, save: save, edit) }
        let apply = {
            guard let i = self.conversations.firstIndex(where: { $0.id == id }) else { return }
            edit(&self.conversations[i])
            if save {
                self.conversations[i].updatedAt = Date()
                ChatStore.save(self.conversations[i])
                if i > 0 {
                    // Publish the reorder together so observers never see the moved chat as removed.
                    let reordered = [self.conversations[i]] + self.conversations[..<i]
                    self.conversations.replaceSubrange(0...i, with: reordered)
                }
            }
        }
        if Thread.isMainThread { apply() } else { DispatchQueue.main.async(execute: apply) }
    }

    func changeTurn(_ id: UUID, _ index: Int, save: Bool = false, _ edit: @escaping (inout ChatTurn) -> Void) {
        change(id, save: save) { c in if c.turns.indices.contains(index) { edit(&c.turns[index]) } }
    }

    // The reply so far as it is written: saved every few seconds too, so a crash keeps most of it (a quit keeps all, cancelAll).
    static var partialSaveEvery: TimeInterval = 2
    // Text that comes sooner is saved when the time is up, also when nothing more comes (a tool running, the network waiting).
    func changeWriting(_ id: UUID, _ index: Int, _ edit: @escaping (inout ChatTurn) -> Void) {
        partialSaveLock.lock()
        let wait = Self.partialSaveEvery - Date().timeIntervalSince(partialSavedAt)
        let due = wait <= 0, later = !due && !partialSaveQueued
        if due { partialSavedAt = Date() }
        if later { partialSaveQueued = true }
        partialSaveLock.unlock()
        changeTurn(id, index, save: due, edit)
        guard later else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) {
            self.partialSaveLock.lock(); self.partialSavedAt = Date(); self.partialSaveQueued = false; self.partialSaveLock.unlock()
            self.change(id, save: true) { _ in }
        }
    }

    // Said after a failure: Try again (under the answer) sends the message again and continues the reply so far.
    static func tryAgainNote(cut: Bool) -> String {
        cut ? L(" 받은 부분까지 남겼어요. 다시 시도하면 이어서 답해요.", " The reply so far is kept. Try again to continue it.")
            : L(" 다시 시도할 수 있어요.", " Try again to send it once more.")
    }

    // A reply cut off before its end (the CLI killed, failed or timed out, no account left to take over): what was written
    // stays as the answer, marked unfinished, and the failure says Try again continues it.
    static func keepCutOff(_ t: inout ChatTurn, _ text: String?, by: String?, error: String) {
        if t.final == nil, let text, !text.isEmpty { t.final = text; t.finalBy = by; t.cutOff = true }
        t.error = error + tryAgainNote(cut: t.cutOff == true)
    }

    // A chat that was answering when the app quit or crashed (its turn still says so on disk). Nothing answers at launch,
    // so the turn ends here: the reply so far stays (cut off), the files it changed are worked out from its backup so Undo
    // shows, and the chat says it stopped and can be tried again. Saved at once.
    static func recoverInterrupted(_ chat: Conversation) -> Conversation {
        var chat = chat, changed = false
        for i in chat.turns.indices {
            var t = chat.turns[i]
            guard !t.status.isEmpty || t.partial != nil || t.partials != nil || t.waitingApproval == true else { continue }
            if t.final == nil, let text = t.partial, !text.isEmpty { t.final = text; t.finalBy = t.partialBy; t.cutOff = true }
            if let partials = t.partials, let order = t.answerOrder {
                for (k, accountID) in order.enumerated() {
                    guard let text = partials[accountID], !text.isEmpty else { continue }
                    let name = t.answerNames?.indices.contains(k) == true ? t.answerNames![k] : accountID
                    if t.final == nil { t.final = text; t.finalBy = name; t.finalAccountID = accountID; t.cutOff = true }
                    else { var entry = ChatTurn.Entry(round: 1, speaker: name, text: text, failed: false); entry.accountID = accountID; t.moreAnswers = (t.moreAnswers ?? []) + [entry] }
                }
            }
            t.status = ""; t.activity = nil; t.partial = nil; t.partialBy = nil; t.partials = nil; t.waitingApproval = nil
            t.plan = t.plan?.map { var step = $0; if step.status == .doing { step.status = .blocked }; return step }
            if t.workspaceChanges == nil, let path = t.backupPath, let found = try? WorkspaceBackup.finishLeftOpen(path) {
                let files = found.filter { $0.kind != "directory" }
                t.workspaceChanges = files.isEmpty ? nil : files
            }
            if t.error == nil { t.error = L("앱이 종료되어 답이 중간에 멈췄어요.", "The app quit while it answered.") + tryAgainNote(cut: t.cutOff == true) }
            chat.turns[i] = t; changed = true
        }
        if changed { ChatStore.save(chat) }
        return chat
    }

    // Asks everyone at once and waits for all answers.
    private func askAll(_ team: [Account], round: Int, prompt: (Account) -> String, id: UUID, index: Int) -> [(Account, String)] {
        let lock = NSLock()
        var answers: [(Account, String)] = []
        let group = DispatchGroup()
        for account in team {
            let text = prompt(account)
            group.enter()
            DispatchQueue.global().async {
                let result = self.request(account, prompt: text)
                let entry: ChatTurn.Entry
                switch result {
                case .success(let answer):
                    entry = .reply(round: round, speaker: self.label(account), text: answer)
                    lock.lock(); answers.append((account, entry.text)); lock.unlock()
                case .failure(let failure):
                    entry = .init(round: round, speaker: self.label(account), text: Self.describe(failure), failed: true)
                }
                self.changeTurn(id, index) { $0.entries.append(entry) }
                group.leave()
            }
        }
        group.wait()
        // Keep the team's order (not the order they finished in).
        return team.compactMap { account in answers.first { $0.0.id == account.id } }
    }

    private func run(question: String, summary: String, rules: String, team: [Account],
                     usage: [String: AIUsage], id: UUID, index: Int) {
        let names = team.map(label).joined(separator: ", ")
        let head = (rules.isEmpty ? "" : "[규칙 — 반드시 지킬 것]\n\(rules)\n\n")
            + (summary.isEmpty ? "" : "[지금까지의 대화 요약]\n\(summary)\n\n")

        changeTurn(id, index) { $0.status = L("1/3 각자 답하는 중… (\(names))", "1/3 Getting initial answers… (\(names))") }
        let first = askAll(team, round: 1, prompt: { account in
            """
            \(head)당신은 \(self.label(account))입니다. 여러 AI(\(names))가 함께 사용자의 질문에 답하는 토론의 1단계입니다.
            다른 AI를 신경 쓰지 말고 당신의 가장 좋은 답을 사용자의 이번 질문 언어로 쓰세요. 사용자가 특정 언어를 요청하면 그 요청을 따르세요. 파일을 만들거나 명령을 실행하지 마세요.
            \(Self.headlineRule)

            [질문]
            \(question)
            """
        }, id: id, index: index)
        guard !first.isEmpty else { return finish(id, index, error: L("모든 AI가 답하지 못했어요.", "None of the AIs could respond.")) }

        var current = first
        if first.count > 1 {
            changeTurn(id, index) { $0.status = L("2/3 서로 답을 검토하는 중…", "2/3 Reviewing each other's answers…") }
            let answersText = first.map { "### \(label($0.0))\n\($0.1)" }.joined(separator: "\n\n")
            let second = askAll(first.map(\.0), round: 2, prompt: { account in
                """
                \(head)당신은 \(self.label(account))입니다. 토론의 2단계입니다. 아래는 같은 질문에 대한 1단계 답들입니다(당신의 답 포함).
                다른 답과 비교해 틀린 점, 빠진 점만 짧게 짚고, 그걸 반영해 고친 당신의 답을 사용자의 이번 질문 언어로 쓰세요. 사용자가 특정 언어를 요청하면 그 요청을 따르세요.
                형식: "검토:" 다음에 검토, "고친 답:" 다음에 답. 고친 답은 당신의 1단계 답보다 길게 쓰지 마세요.
                \(Self.headlineRule)

                [질문]
                \(question)

                [1단계 답들]
                \(answersText)
                """
            }, id: id, index: index)
            if !second.isEmpty { current = second }
        }

        // The one with the most usage left writes the final answer and the summary.
        let writer = current.map(\.0).max { (usage[$0.id]?.leftNow ?? 50) < (usage[$1.id]?.leftNow ?? 50) }!
        var final: String
        var finalBy = label(writer)
        if current.count == 1 {
            final = current[0].1
        } else {
            changeTurn(id, index) { $0.status = L("3/3 \(self.label(writer))이(가) 최종 답을 정리하는 중…", "3/3 \(self.label(writer)) is writing the final answer…") }
            let finalPrompt = """
            \(head)당신은 \(label(writer))이고, 여러 AI의 토론을 정리하는 역할입니다. 아래는 각 AI가 서로 검토한 뒤 고친 답입니다.
            이를 종합해 사용자에게 줄 하나의 최종 답을 사용자의 이번 질문 언어로 쓰세요. 사용자가 특정 언어를 요청하면 그 요청을 따르세요. 정확한 내용을 우선하고, 의견이 갈린 부분이 있으면 한 줄로 밝히세요.
            토론 과정이나 "AI들이 말하길" 같은 설명 없이 답만 쓰세요.

            [질문]
            \(question)

            [고친 답들]
            \(current.map { "### \(label($0.0))\n\($0.1)" }.joined(separator: "\n\n"))
            """
            switch request(writer, prompt: finalPrompt) {
            case .success(let text):
                final = text
            case .failure:
                final = current.first { $0.0.id == writer.id }!.1
                finalBy += L(" (정리 실패, 고친 답 그대로)", " (synthesis failed; showing revised answer)")
            }
        }
        changeTurn(id, index, save: true) { t in
            t.final = final
            t.finalBy = finalBy
            t.status = L("대화 요약 중…", "Updating conversation summary…")
        }

        // Short summary of the whole chat so far, for the next question.
        let summaryPrompt = """
        아래 [이전 요약]에 이번 [질문]과 [최종 답]을 합쳐, 이 대화의 요약을 새로 쓰세요.
        다음 질문 때 다른 AI들이 맥락으로 읽을 거예요. 300자 이내로, 결론과 사용자의 관심·선호만 남기세요. 사용자의 이번 질문 언어로 요약만 쓰세요.

        [이전 요약]
        \(summary.isEmpty ? "(없음)" : summary)

        [질문]
        \(question)

        [최종 답]
        \(final)
        """
        let newSummary: String
        switch request(writer, prompt: summaryPrompt, timeout: 120) {
        case .success(let text): newSummary = text
        case .failure: newSummary = (summary.isEmpty ? "" : summary + "\n") + "- 질문: \(question.prefix(80)) → 답: \(final.prefix(160))"
        }
        change(id, save: true) { c in
            c.summary = newSummary
            if c.turns.indices.contains(index) { c.turns[index].status = "" }
        }
        finish(id, index)
    }

    // Full transcript, without summarizing or dropping earlier turns.
    // Asked of every AI reply in all modes, so the chat can show one line and fold the rest.
    static let headlineRule = "Format: the first line must be \"TL;DR: \" followed by your main point in one short sentence (at most 60 characters), in the same language as your reply. Then a blank line, then your full reply."

    static func transcript(_ turns: [ChatTurn]) -> String {
        turns.map { turn in
            // Plain chat: the message, then each reply under the name of the AI that wrote it.
            if turn.mode == 0 && turn.modeVersion == 2 {
                var parts = ["[User]\n" + turn.question]
                parts += (turn.followUps ?? []).map { "[User, while it answered]\n" + $0 }
                if let images = turn.images, !images.isEmpty { parts.append("[Images: " + images.map { $0.id.uuidString }.joined(separator: ", ") + "]") }
                // Views summed up (Route.swift, digestOpinions): the summary stands for every answer, which saves the next AIs' tokens.
                if let digest = turn.digest {
                    parts.append("[\(turn.digestBy ?? "AI") — summary of the views of \((turn.answerNames ?? []).joined(separator: ", "))]\n" + digest)
                    return parts.joined(separator: "\n\n")
                }
                if let final = turn.final {
                    let cut = turn.cutOff == true ? " — unfinished reply, cut off before its end: if the same message comes again, continue from it" : ""
                    parts.append("[\(turn.finalBy ?? "AI")\(cut)]\n" + final)
                }
                parts += (turn.moreAnswers ?? []).filter { !$0.failed }.map { "[\($0.speaker)]\n" + $0.text }
                return parts.joined(separator: "\n\n")
            }
            if let raw = turn.sessionTranscript {
                return raw + (turn.final.map { "\n\n[최종 답]\n" + $0 } ?? "")
            }
            var parts = ["[사용자]\n" + turn.question]
            if let images = turn.images, !images.isEmpty { parts.append("[Images: " + images.map { $0.id.uuidString }.joined(separator: ", ") + "]") }
            parts += turn.entries.filter { !$0.failed }.map {
                ($0.focus.map { "[Moderator focus]\n" + $0 + "\n" } ?? "") + "[" + $0.speaker + "]\n" + $0.text
            }
            if let final = turn.final { parts.append("[최종 답]\n" + final) }
            return parts.joined(separator: "\n\n")
        }.joined(separator: "\n\n")
    }

    static func proposedOrder(_ text: String, team: [Account]) -> [Account.Provider]? {
        let tokens = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        let order = tokens.compactMap(Account.Provider.init(rawValue:))
        let expected = team.map(\.provider)
        guard order.count == expected.count, Set(order) == Set(expected) else { return nil }
        return order
    }

    private func runSequential(question: String, history: [ChatTurn], rules: String,
                               team: [Account], leader: Account.Provider, id: UUID, index: Int) {
        var transcript = Self.transcript(history)
        transcript += "\n\n[사용자]\n" + question
        var successful: [Account] = []
        for (position, account) in team.enumerated() {
            changeTurn(id, index) { $0.status = L("\(position + 1)/\(team.count) \(self.label(account)) 발언 중…", "\(position + 1)/\(team.count) \(self.label(account)) is speaking…") }
            let prompt = """
            [공통 규칙]
            \(rules)
            [모드2 발언 규칙 — 답 길이는 이 규칙 우선]
            당신은 \(label(account))입니다. 아래는 이 방의 전체 대화 원문입니다.
            마지막 사용자 질문과 앞선 AI의 발언을 읽고 자연스럽게 이어 말하세요.
            사용자의 이번 질문 언어로 1~2문장, 200자 이내로 말하세요. 사용자가 특정 언어를 요청하면 그 요청을 따르세요. 인사나 단순 동의, 앞말 반복 없이 새 관점, 반론, 보충 중 하나를 말하세요.
            별도 최종 정리나 요약은 하지 마세요. 파일을 만들거나 명령을 실행하지 마세요.
            \(Self.headlineRule)

            [전체 대화 원문]
            \(transcript)
            """
            let entry: ChatTurn.Entry
            switch request(account, prompt: prompt) {
            case .success(let text):
                entry = .reply(round: 1, speaker: label(account), text: text)
                successful.append(account)
                transcript += "\n\n[\(label(account))]\n\(entry.text)"
            case .failure(let failure):
                entry = .init(round: 1, speaker: label(account), text: Self.describe(failure), failed: true)
            }
            changeTurn(id, index, save: true) { $0.entries.append(entry) }
        }
        guard !successful.isEmpty else { return finish(id, index, error: L("모든 AI가 답하지 못했어요.", "None of the AIs could respond.")) }
        // Only the selected representative schedules. If unavailable, retain the user's order.
        if let moderator = successful.first(where: { $0.provider == leader }), team.count > 1 {
            changeTurn(id, index) { $0.status = L("대표 \(self.label(moderator))이(가) 다음 순서를 정하는 중…", "Moderator \(self.label(moderator)) is setting the next order…") }
            let schedulePrompt = """
            당신은 대화 진행자입니다. 전체 대화를 읽고 다음 사용자 질문에 답할 AI들의 발언 순서를 정하세요.
            참여 AI: \(team.map { $0.provider.rawValue }.joined(separator: ","))
            새 관점을 먼저 제시할 AI, 반론이나 보충할 AI 순서로 판단하세요.
            참여 AI를 각각 정확히 한 번 포함해 쉼표로 구분한 ID만 출력하세요. 설명 금지.
            파일을 만들거나 명령을 실행하지 마세요.

            [전체 대화 원문]
            \(transcript)
            """
            if case .success(let text) = request(moderator, prompt: schedulePrompt, timeout: 120),
               let order = Self.proposedOrder(text, team: team) {
                change(id, save: true) { c in
                    var config = c.configuration ?? ChatConfiguration()
                    config.order = order + config.order.filter { !order.contains($0) }
                    c.configuration = config
                    c.turns[index].orderNote = L("다음 순서: ", "Next order: ") + order.map(\.title).joined(separator: " → ")
                }
            } else {
                changeTurn(id, index, save: true) { $0.orderNote = L("대표의 순서 지정에 실패해 기존 순서를 유지합니다.", "Scheduling failed. Keeping the current order.") }
            }
        } else if team.count > 1 {
            changeTurn(id, index, save: true) { $0.orderNote = L("대표가 발언하지 못해 기존 순서를 유지합니다.", "The moderator was unavailable. Keeping the current order.") }
        }
        changeTurn(id, index, save: true) { $0.status = "" }
        finish(id, index)
    }

    func finish(_ id: UUID, _ index: Int, error: String? = nil) {
        // The message's ask_ai and meeting tools close before the chat shows it ended (the caller's endPeer after this
        // finds nothing left): closed after, an AI could still convene for an answer that looked done.
        endPeer(activePeerSession)
        let cancelled = runCancellation?.isCancelled == true
        changeTurn(id, index, save: true) { t in
            if let error {
                t.error = error
                t.status = ""
            }
            if t.askedAt != nil { t.answeredAt = Date() }
            if cancelled || t.error != nil { t.inputRequest = nil }
        }
        let room = currentID
        DispatchQueue.main.async {
            if let host = self.host { return host.runFinished(room) }
            let stopped = self.stoppingRooms.contains(room)
            self.runningRooms.remove(room)
            self.stoppingRooms.remove(room)
            self.model.onAccountsChange?()   // refresh the usage numbers after the discussion
            ChatStore.links.finished(self.conversations.first { $0.id == room })
            self.afterRun(room, stopped: stopped)
            self.splitTurnEnded(room, stopped: stopped)
        }
    }

    static func describe(_ failure: Answerer.Failure) -> String {
        switch failure {
        case .missingTool: return L("프로그램을 찾지 못했어요.", "CLI not found.")
        case .timedOut: return L("시간 안에 답하지 못했어요.", "The response timed out.")
        case .failed(let why):
            let lower = why.lowercased()
            if lower.contains("auto-denied") || lower.contains("headless mode cannot prompt") {
                // agy names the blocked permission: `a tool required the "command" permission`.
                var tool = L("도구", "tool")
                if let range = why.range(of: #"the "[a-z_]+" permission"#, options: .regularExpression) {
                    let name = why[range].split(separator: "\"")[1]
                    tool = name == "command" ? L("터미널 명령", "terminal command") : name == "read_url" ? L("웹 페이지 열기", "opening a web page")
                        : L("도구(\(name))", "tool (\(name))")
                }
                return L("\(tool) 사용에 승인이 필요하지만 이 실행에서는 승인을 받을 수 없어 답을 멈췄어요. 계정·개인 권한은 바꾸지 않았어요.",
                         "Stopped: \(tool) needs approval, which this run cannot ask for. Account and personal permissions were not changed.")
            }
            return L("답하지 못했어요.", "Could not respond.") + (why.isEmpty ? "" : " (\(why))")
        }
    }

    // MARK: RoomDrafts: each chat's unsent message box (text, @ names, waiting pictures). The open chat's box is
    // draft/draftMentions/pendingImages; leaving a chat moves it here (stashDraft), opening one brings its box back
    // (restoreDraft). Only sending, emptying the box or deleting the chat throws it away. Kept on this Mac only
    // (draftsFile), never synced; the pictures stay in the chat's .assets folder and only their names are written.
    struct RoomDraft: Codable, Equatable {
        var text = ""
        var mentions: [String] = []
        var images: [ChatImage] = []
        var blank: Bool?   // its chat had nothing saved yet (a new chat): it comes back after a restart
        var isEmpty: Bool { text.isEmpty && images.isEmpty }
    }
    /// Where the unsent message boxes are kept between launches; set by the app before the first chat loads.
    /// nil (tests, other programs): in memory only.
    public static var draftsFile: URL?
    var roomDrafts: [UUID: RoomDraft] = [:] { didSet { draftsChanged() } }
    private var draftsSave: DispatchWorkItem?

    func hasDraft(_ room: UUID) -> Bool {
        roomDrafts[room] != nil || (room == currentID && !(draft.isEmpty && pendingImages.isEmpty))
    }

    func stashDraft() {
        commitComposing()
        let box = RoomDraft(text: draft, mentions: draftMentions, images: pendingImages)
        // A meeting chat has no message box: nothing is kept for it.
        if box.isEmpty || current.meetingOf != nil {
            for item in box.images { try? ImageStore.remove(item) }
            roomDrafts[currentID] = nil
        } else {
            roomDrafts[currentID] = box
        }
        draft = ""; draftMentions = []; pendingImages = []
        attachmentError = nil; mentionQuery = nil; slashMenu = nil; drawSlash = nil; drawText = nil; drawClosed = false
    }

    func restoreDraft() {
        let box = roomDrafts.removeValue(forKey: currentID) ?? RoomDraft()
        draft = box.text; draftMentions = box.mentions; pendingImages = box.images
    }

    // A Korean (or other) character still being composed is not in `draft` yet, and the box would not take the next
    // chat's text while it is: finish it first (also before a screen without the box, and before quitting).
    func commitComposing() {
        guard let editor = mentionEditor, editor.hasMarkedText() else { return }
        editor.unmarkText()
        editor.inputContext?.discardMarkedText()
        draft = editor.string
    }

    private func draftsChanged() {
        guard host == nil, Self.draftsFile != nil else { return }
        draftsSave?.cancel()
        let save = DispatchWorkItem { [weak self] in self?.writeDrafts() }
        draftsSave = save
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: save)
    }

    /// Writes the unsent message boxes now, with a character still being composed (quitting the app).
    public func saveDrafts() {
        commitComposing()
        writeDrafts()
    }

    // Half a second after a change: the character being composed is left alone (the user is still typing it).
    private func writeDrafts() {
        draftsSave?.cancel(); draftsSave = nil
        guard host == nil, let file = Self.draftsFile else { return }
        var all = roomDrafts
        all[currentID] = RoomDraft(text: draft, mentions: draftMentions, images: pendingImages)
        var out: [String: RoomDraft] = [:]
        for (room, box) in all where !box.isEmpty && conversation(room).meetingOf == nil {
            var box = box
            box.blank = conversations.contains { $0.id == room && !$0.hasContent } ? true : nil
            out[room.uuidString] = box
        }
        do {
            if out.isEmpty {
                if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
                return
            }
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(out).write(to: file, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        } catch {}
    }

    // The boxes saved last time: pictures whose file is gone are left out; the box of a chat deleted since (not a blank
    // new chat) goes with its pictures.
    static func loadDrafts(known: Set<UUID>) -> [UUID: RoomDraft] {
        guard let file = draftsFile, let data = try? Data(contentsOf: file),
              let saved = try? JSONDecoder().decode([String: RoomDraft].self, from: data) else { return [:] }
        var out: [UUID: RoomDraft] = [:]
        for (key, box) in saved {
            guard let room = UUID(uuidString: key) else { continue }
            guard known.contains(room) || box.blank == true else {
                for item in box.images { try? ImageStore.remove(item) }
                continue
            }
            var box = box
            box.images = box.images.filter { FileManager.default.fileExists(atPath: $0.url.path) }
            box.blank = nil
            if !box.isEmpty { out[room] = box }
        }
        return out
    }

    // Unread: a chat whose answer ended while you were not looking at it stays listed
    // until you open it, so it need not be looked for again. Only this Mac's own chats, kept in `unreadFile` (never
    // synced). Left out: a TODO's chat (its board shows it), a meeting's chat, and an answer you stopped yourself.
    /// Where the list is kept between launches; set by the app before the first chat loads. nil (tests, other programs): in memory only.
    public static var unreadFile: URL?
    // Whether the app is in front; no NSApp (a test program) counts as in front.
    static var appActive: () -> Bool = { NSApp?.isActive ?? true }

    // The open chat is on screen (not the board, a Space or another Mac's chat).
    var showingChat: Bool { !viewingAssistant && viewingRemote == nil && !viewingBoard && viewingSpace == nil }

    func canRequestInput(_ room: UUID) -> Bool {
        let chat = conversation(room)
        return chat.meetingOf == nil && chat.subOf == nil && !TodoStore.shared.current.items.contains { $0.room == room }
    }

    // An answer ended (main thread, from runFinished).
    func noteFinished(_ room: UUID, stopped: Bool) {
        guard host == nil, !stopped, let chat = conversations.first(where: { $0.id == room }), chat.meetingOf == nil, chat.hasContent,
              !TodoStore.shared.snapshot.items.contains(where: { $0.room == room }) else { return }
        if ChatInputRequest.pending(in: chat) != nil { markSeen(room); return }
        // On screen as it ended: already seen.
        if room == currentID && showingChat && Self.appActive() { return }
        unreadRooms[room] = Date()
        writeUnread()
    }

    // Opening a chat is enough to count it as seen.
    func markSeen(_ room: UUID) {
        guard unreadRooms.removeValue(forKey: room) != nil else { return }
        writeUnread()
    }

    // Takes an AI's request out of the inbox without replying (the panel's ✓ or right-click, the phone's swipe): the
    // latest turn's request goes, its answer stays, and the chat counts as read. Saved with the chat, so the Mac and the
    // phone both drop it; the chat keeps its place in the lists. False: no request waits there.
    @discardableResult func dismissInputRequest(_ room: UUID) -> Bool {
        guard host == nil, !runningRooms.contains(room), let i = conversations.firstIndex(where: { $0.id == room }),
              ChatInputRequest.pending(in: conversations[i]) != nil, let last = conversations[i].turns.indices.last,
              let text = conversations[i].turns[last].inputRequest else { return false }
        ChatInputRequest.dismissed[room] = (conversations[i].turns[last].id, text)
        conversations[i].turns[last].inputRequest = nil
        ChatStore.save(conversations[i])
        markSeen(room)
        return true
    }

    // Undo: the request comes back only while that turn is still the chat's latest (a reply since handled it for real).
    @discardableResult func restoreInputRequest(_ room: UUID) -> Bool {
        guard let saved = ChatInputRequest.dismissed.removeValue(forKey: room), host == nil, !runningRooms.contains(room),
              let i = conversations.firstIndex(where: { $0.id == room }), let last = conversations[i].turns.indices.last,
              conversations[i].turns[last].id == saved.turn, conversations[i].turns[last].inputRequest == nil else { return false }
        conversations[i].turns[last].inputRequest = saved.text
        ChatStore.save(conversations[i])
        return true
    }

    // Several at once, one write.
    func markSeen(_ rooms: [UUID]) {
        let before = unreadRooms.count
        for room in rooms { unreadRooms.removeValue(forKey: room) }
        if unreadRooms.count != before { writeUnread() }
    }

    func markAllSeen() {
        guard !unreadRooms.isEmpty else { return }
        unreadRooms = [:]
        writeUnread()
    }

    // The app came to the front, or the chat came back in place of the board/Space: the open chat is seen now.
    func seeOpenChat() { if showingChat && Self.appActive() { markSeen(currentID) } }

    private func writeUnread() {
        guard host == nil, let file = Self.unreadFile else { return }
        var out: [String: Date] = [:]
        for (room, at) in unreadRooms { out[room.uuidString] = at }
        do {
            if out.isEmpty {
                if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
                return
            }
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            try encoder.encode(out).write(to: file, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        } catch {}
    }

    // The list saved last time, without chats deleted since.
    static func loadUnread(known: Set<UUID>) -> [UUID: Date] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let file = unreadFile, let data = try? Data(contentsOf: file),
              let saved = try? decoder.decode([String: Date].self, from: data) else { return [:] }
        var out: [UUID: Date] = [:]
        for (key, at) in saved { if let room = UUID(uuidString: key), known.contains(room) { out[room] = at } }
        return out
    }
}
