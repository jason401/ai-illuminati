import Foundation
import CoreGraphics
import Darwin

// Persistent NDJSON Unix domain socket client for AI Illuminati's ModelHub API v1 (modelhub.sock).
// Handles handshake/token persistence, automatic reconnect when AI Illuminati is closed/restarted,
// streaming events/chunks/progress, mid-flight cancellation, and 0600 temp-file image handoff.
final class ModelHubClient: ObservableObject, @unchecked Sendable {
    enum ConnectionState: Equatable, Sendable {
        case disconnected(String)
        case connecting
        case waitingApproval
        case connected(clientID: String, scopes: [String])
        case protocolMismatch(String)

        var isConnected: Bool {
            if case .connected = self { return true }
            return false
        }
        var label: String {
            switch self {
            case .disconnected(let why):
                return why.isEmpty ? L("ModelHub 미연결", "ModelHub disconnected") : why
            case .connecting:
                return L("ModelHub 연결 중…", "Connecting to ModelHub…")
            case .waitingApproval:
                return L("AI Illuminati 승인 대기 중…", "Waiting for approval in AI Illuminati…")
            case .connected:
                return L("ModelHub 연결됨", "ModelHub connected")
            case .protocolMismatch:
                return L("업데이트가 필요해요", "Update required")
            }
        }
    }

    struct ModelsSnapshot: Equatable, Sendable {
        var accounts: [Account] = []
        var models: [ModelInfo] = []
        var excluded: [(accountId: String, name: String, why: String)] = []

        static func == (a: ModelsSnapshot, b: ModelsSnapshot) -> Bool {
            a.accounts == b.accounts && a.models == b.models
                && a.excluded.count == b.excluded.count
                && zip(a.excluded, b.excluded).allSatisfy { $0.accountId == $1.accountId && $0.name == $1.name && $0.why == $1.why }
        }
    }

    static let shared = ModelHubClient()

    let socketPath: () -> String
    let appName: String
    let tokenStore: ModelHubTokenStore
    /// Who may be on the other end; nil = AI Illuminati signed like this app in the real app, anyone in tests.
    let serverCheck: ModelHubServerCheck?

    @Published private(set) var connectionState: ConnectionState = .disconnected("")
    @Published private(set) var hubStatus = ModelHubStatus(online: false, screenEngineReady: false, screenIsOn: false, defaultScreenModel: nil)
    @Published private(set) var snapshot = ModelsSnapshot()

    /// Fired whenever connection drops unexpectedly while connected (so EyeController aborts active goals safely).
    var onDisconnect: ((String) -> Void)?
    /// Fired whenever connection + initial status/models refresh succeeds.
    var onConnected: (() -> Void)?

    private final class PendingCall: @unchecked Sendable {
        let sem = DispatchSemaphore(value: 0)
        let onEvent: ((String) -> Void)?
        let onChunk: ((String) -> Void)?
        let onProgress: ((String?, Double?) -> Void)?
        private let lock = NSLock()
        private var finished = false
        private(set) var result: Result<ModelHubJSON, ModelHubClientError> = .failure(
            ModelHubClientError(ModelHubErrorCode.disconnected, L("ModelHub 연결이 끊겼어요", "Disconnected from ModelHub"))
        )

        init(onEvent: ((String) -> Void)? = nil, onChunk: ((String) -> Void)? = nil, onProgress: ((String?, Double?) -> Void)? = nil) {
            self.onEvent = onEvent; self.onChunk = onChunk; self.onProgress = onProgress
        }

        func resolve(_ res: Result<ModelHubJSON, ModelHubClientError>) {
            let shouldSignal: Bool = lock.withLock {
                guard !finished else { return false }
                finished = true
                result = res
                return true
            }
            if shouldSignal { sem.signal() }
        }
    }

    private let stateLock = NSLock()
    private let writeLock = NSLock()
    private var fd: Int32 = -1
    private var connGeneration: Int = 0
    private var currentState: ConnectionState = .disconnected("")
    private var pending: [String: PendingCall] = [:]
    private var seq: Int = 0
    private var autoLoopRunning = false
    private var stopAuto = false
    private var backoffSec: TimeInterval = 1.0
    private var reconnectRequested = false
    private let reconnectCond = NSCondition()

    init(socketPath: @escaping () -> String = { EyeStore.modelHubSocketPath },
         appName: String = "Eye of Providence",
         tokenStore: ModelHubTokenStore = ModelHubTokenStore(),
         serverCheck: ModelHubServerCheck? = nil) {
        self.socketPath = socketPath
        self.appName = appName
        self.tokenStore = tokenStore
        self.serverCheck = serverCheck
    }

    deinit {
        stopAutoConnect()
        disconnect()
    }

    var isConnected: Bool { stateLock.withLock { currentState.isConnected } }
    var stateNow: ConnectionState { stateLock.withLock { currentState } }

    private func setState(_ next: ConnectionState) {
        let changed: Bool = stateLock.withLock {
            guard currentState != next else { return false }
            currentState = next
            return true
        }
        guard changed else { return }
        publishState()
    }

    /// The published state is always the latest one when it lands on the main thread, whatever order the updates came in.
    private func publishState() {
        if Thread.isMainThread { connectionState = stateNow }
        else { DispatchQueue.main.async { self.connectionState = self.stateNow } }
    }

    // MARK: - Auto-connect lifecycle

    func startAutoConnect() {
        let start: Bool = stateLock.withLock {
            stopAuto = false
            guard !autoLoopRunning else { return false }
            autoLoopRunning = true
            return true
        }
        guard start else { triggerReconnect(); return }
        Thread.detachNewThread { [weak self] in self?.autoConnectLoop() }
    }

    func stopAutoConnect() {
        stateLock.withLock { stopAuto = true }
        reconnectCond.lock()
        reconnectRequested = true
        reconnectCond.signal()
        reconnectCond.unlock()
    }

    func triggerReconnect() {
        stateLock.withLock { backoffSec = 1.0 }
        reconnectCond.lock()
        reconnectRequested = true
        reconnectCond.signal()
        reconnectCond.unlock()
    }

    func resetTokenAndReconnect() {
        tokenStore.save(nil)
        disconnect()
        triggerReconnect()
    }

    private func autoConnectLoop() {
        defer { stateLock.withLock { autoLoopRunning = false } }
        while true {
            if stateLock.withLock({ stopAuto }) { return }
            if !isConnected {
                let res = connectNow()
                switch res {
                case .success:
                    stateLock.withLock { backoffSec = 1.0 }
                    _ = refreshAll()
                    let cb = onConnected
                    DispatchQueue.main.async { cb?() }
                case .failure(let err):
                    if err.code == ModelHubErrorCode.protocolMismatch {
                        // Wait for manual retry or app update rather than tight-looping.
                        waitReconnect(seconds: 30)
                        continue
                    }
                    if err.code == ModelHubErrorCode.denied {
                        // The user said no: no new card every few seconds; Reconnect asks again.
                        waitReconnect(seconds: 3600)
                        continue
                    }
                    if err.code == ModelHubErrorCode.timeout || err.code == ModelHubErrorCode.unauthorized {
                        // A card nobody answered, or a signature or seal that needs the user: ask again, but slowly.
                        waitReconnect(seconds: 30)
                        continue
                    }
                    let wait: TimeInterval = stateLock.withLock {
                        let cur = backoffSec
                        backoffSec = min(backoffSec * 1.5, 5.0)
                        return cur
                    }
                    waitReconnect(seconds: wait)
                    continue
                }
            }
            waitReconnect(seconds: 2.0)
        }
    }

    private func waitReconnect(seconds: TimeInterval) {
        reconnectCond.lock()
        defer { reconnectCond.unlock() }
        if reconnectRequested { reconnectRequested = false; return }
        _ = reconnectCond.wait(until: Date().addingTimeInterval(seconds))
        reconnectRequested = false
    }

    // MARK: - Connect / Handshake / Disconnect

    /// Connects to `modelhub.sock`, completes v1 `hello`, persists any newly issued token, and starts the reader thread.
    @discardableResult
    func connectNow(timeout: TimeInterval = 125, dropStaleToken: Bool = true) -> Result<ConnectionState, ModelHubClientError> {
        if isConnected { return .success(stateNow) }
        let path = socketPath()
        guard FileManager.default.fileExists(atPath: path) else {
            let msg = L("AI Illuminati가 꺼져 있어요", "AI Illuminati is not running")
            setState(.disconnected(msg))
            return .failure(ModelHubClientError(ModelHubErrorCode.disconnected, msg))
        }

        setState(.connecting)
        let sock = socket(AF_UNIX, SOCK_STREAM, 0)
        guard sock >= 0 else {
            let msg = L("로컬 소켓을 만들지 못했어요", "Could not create local socket")
            setState(.disconnected(msg))
            return .failure(ModelHubClientError(ModelHubErrorCode.failed, msg))
        }
        var one: Int32 = 1
        _ = setsockopt(sock, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        // A stuck AI Illuminati cannot hold a write (or a cancel from the main thread) for ever: after 5 s the write
        // fails and writeFrame drops the connection, since the frame may be half sent.
        var sendLimit = timeval(tv_sec: 5, tv_usec: 0)
        guard setsockopt(sock, SOL_SOCKET, SO_SNDTIMEO, &sendLimit, socklen_t(MemoryLayout<timeval>.size)) == 0 else {
            close(sock)
            let msg = L("로컬 소켓을 설정하지 못했어요", "Could not set up the local socket")
            setState(.disconnected(msg))
            return .failure(ModelHubClientError(ModelHubErrorCode.failed, msg))
        }
        signal(SIGPIPE, SIG_IGN)

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = Array(path.utf8)
        guard pathBytes.count < MemoryLayout.size(ofValue: addr.sun_path) else {
            close(sock)
            let msg = "ModelHub socket path is too long"
            setState(.disconnected(msg))
            return .failure(ModelHubClientError(ModelHubErrorCode.failed, msg))
        }
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in raw.copyBytes(from: pathBytes); raw[pathBytes.count] = 0 }
        let rc = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(sock, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard rc == 0 else {
            close(sock)
            let msg = L("AI Illuminati ModelHub에 연결할 수 없어요", "Could not connect to AI Illuminati ModelHub")
            setState(.disconnected(msg))
            return .failure(ModelHubClientError(ModelHubErrorCode.disconnected, msg))
        }
        // Before the token or any picture goes out: the listener must be AI Illuminati.
        let check = serverCheck ?? (EyeStore.usesRealHome ? SignedIlluminatiServer() : AnyModelHubServer())
        if let why = check.refusal(fd: sock) {
            close(sock)
            setState(.disconnected(why))
            return .failure(ModelHubClientError(ModelHubErrorCode.unauthorized, why))
        }

        let gen: Int = stateLock.withLock {
            connGeneration += 1
            fd = sock
            return connGeneration
        }
        Thread.detachNewThread { [weak self] in self?.readLoop(sock: sock, generation: gen) }

        let savedToken = tokenStore.load()
        if savedToken == nil { setState(.waitingApproval) }
        var params: [String: ModelHubJSON] = [
            "protocol": .int(1),
            "appName": .string(appName)
        ]
        if let savedToken, !savedToken.isEmpty { params["token"] = .string(savedToken) }

        let helloRes = sendRequest(op: "hello", params: params, timeout: timeout, allowUnauthenticated: true)
        switch helloRes {
        case .success(let data):
            guard let obj = data.objectValue,
                  let clientID = obj["clientId"]?.stringValue, !clientID.isEmpty else {
                disconnect(reason: L("ModelHub 응답 형식이 올바르지 않아요", "Invalid ModelHub handshake response"))
                return .failure(ModelHubClientError(ModelHubErrorCode.failed, "Missing clientId in hello response"))
            }
            if let issued = obj["issuedToken"]?.stringValue, !issued.isEmpty {
                tokenStore.save(issued)
            }
            let scopes = obj["scopes"]?.arrayValue?.compactMap(\.stringValue) ?? []
            let next = ConnectionState.connected(clientID: clientID, scopes: scopes)
            // The reader may have seen the server close meanwhile (and disconnected): then this hello is stale.
            let live: Bool = stateLock.withLock {
                guard connGeneration == gen, fd == sock else { return false }
                currentState = next
                return true
            }
            guard live else {
                return .failure(ModelHubClientError(ModelHubErrorCode.disconnected, L("ModelHub 연결이 끊겼어요", "ModelHub disconnected")))
            }
            publishState()
            return .success(next)
        case .failure(let err):
            if err.code == ModelHubErrorCode.protocolMismatch {
                disconnect(reason: err.message, nextState: .protocolMismatch(err.message))
            } else if dropStaleToken, err.code == ModelHubErrorCode.unauthorized, let savedToken, !savedToken.isEmpty {
                // A token AI Illuminati no longer knows (re-signed, list reset) never passes again: drop it and say hello
                // once more without one, so the app registers again instead of being refused for ever. Once only: a
                // Keychain that kept the token must not loop here.
                tokenStore.save(nil)
                disconnect(reason: err.message)
                return connectNow(timeout: timeout, dropStaleToken: false)
            } else {
                var why = err.message
                if err.code == ModelHubErrorCode.denied && !why.contains(L("다시 연결", "Reconnect")) {
                    why += " " + L("'다시 연결'을 누르면 다시 시도해요.", "Press Reconnect to try again.")
                }
                disconnect(reason: why)
            }
            return .failure(err)
        }
    }

    /// `onlyGeneration`: the reader of that connection ending; a newer connection is left alone (checked under the lock).
    func disconnect(reason: String = "", nextState: ConnectionState? = nil, onlyGeneration: Int? = nil) {
        let taken: (sock: Int32, wasConnected: Bool, pending: [PendingCall])? = stateLock.withLock {
            if let onlyGeneration, onlyGeneration != connGeneration || fd < 0 { return nil }
            let s = fd
            let connected = currentState.isConnected
            if s >= 0 { fd = -1 }
            let list = Array(pending.values)
            pending.removeAll()
            return (s, connected, list)
        }
        guard let (sock, wasConnected, pendingList) = taken else { return }
        if sock >= 0 { _ = Darwin.shutdown(sock, SHUT_RDWR) }
        let err = ModelHubClientError(ModelHubErrorCode.disconnected,
                                      reason.isEmpty ? L("ModelHub 연결이 끊겼어요", "Disconnected from ModelHub") : reason)
        pendingList.forEach { $0.resolve(.failure(err)) }
        setState(nextState ?? .disconnected(reason))
        if wasConnected {
            let cb = onDisconnect
            let msg = err.message
            DispatchQueue.main.async { cb?(msg) }
        }
    }

    // MARK: - Transport & Reader Loop

    private func readLoop(sock: Int32, generation: Int) {
        defer {
            disconnect(reason: L("AI Illuminati와의 연결이 끊겼어요", "Connection to AI Illuminati closed"), onlyGeneration: generation)
            // Barrier until any in-flight write completes before returning sock to the kernel fd table.
            writeLock.withLock {}
            close(sock)
        }
        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 16384)
        let maxFrame = 8 * 1024 * 1024 + 1
        while true {
            let n = read(sock, &chunk, chunk.count)
            if n < 0 {
                if errno == EINTR { continue }
                return
            }
            if n == 0 { return }
            buffer.append(contentsOf: chunk.prefix(n))
            while let nl = buffer.firstIndex(of: 0x0A) {
                var line = Data(buffer[buffer.startIndex..<nl])
                buffer.removeSubrange(buffer.startIndex...nl)
                if line.last == 0x0D { line.removeLast() }
                if line.isEmpty { continue }
                handleServerLine(line)
            }
            if buffer.count > maxFrame { return }
        }
    }

    private func handleServerLine(_ line: Data) {
        guard let msg = try? JSONDecoder().decode(ModelHubServerMessage.self, from: line) else { return }
        if msg.id.isEmpty {
            // Connection-level error (e.g. kernel peer verification rejected on accept).
            if msg.type == "error" {
                let err = ModelHubClientError(msg.code ?? ModelHubErrorCode.unauthorized, msg.message ?? "Unauthorized")
                let all: [PendingCall] = stateLock.withLock {
                    let list = Array(pending.values)
                    pending.removeAll()
                    return list
                }
                all.forEach { $0.resolve(.failure(err)) }
                disconnect(reason: err.message)
            }
            return
        }
        let call = stateLock.withLock { pending[msg.id] }
        guard let call else { return }
        switch msg.type {
        case "event":
            if let name = msg.name { call.onEvent?(name) }
        case "chunk":
            if let text = msg.text { call.onChunk?(text) }
        case "progress":
            call.onProgress?(msg.text, msg.fraction)
        case "ok":
            stateLock.withLock { _ = pending.removeValue(forKey: msg.id) }
            call.resolve(.success(msg.data ?? .object([:])))
        case "error":
            stateLock.withLock { _ = pending.removeValue(forKey: msg.id) }
            call.resolve(.failure(ModelHubClientError(msg.code ?? ModelHubErrorCode.failed, msg.message ?? "Request failed")))
        default:
            break
        }
    }

    private func nextRequestID(prefix: String = "req") -> String {
        stateLock.withLock {
            seq += 1
            return "\(prefix)-\(seq)"
        }
    }

    private func writeFrame(_ req: ModelHubRequest) -> Bool {
        guard var data = try? JSONEncoder().encode(req) else { return false }
        data.append(0x0A)
        let ok: Bool = writeLock.withLock {
            let sock = stateLock.withLock { fd }
            guard sock >= 0 else { return false }
            return data.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return true }
                var sent = 0
                while sent < raw.count {
                    let n = write(sock, base.advanced(by: sent), raw.count - sent)
                    if n < 0 {
                        if errno == EINTR { continue }
                        return false
                    }
                    if n == 0 { return false }
                    sent += n
                }
                return true
            }
        }
        if !ok { disconnect(reason: L("ModelHub 쓰기 실패", "ModelHub socket write failed")) }
        return ok
    }

    func sendRequest(op: String, params: [String: ModelHubJSON]? = nil, timeout: TimeInterval = 30,
                     cancel: RunCancellation? = nil, allowUnauthenticated: Bool = false,
                     onEvent: ((String) -> Void)? = nil, onChunk: ((String) -> Void)? = nil,
                     onProgress: ((String?, Double?) -> Void)? = nil) -> Result<ModelHubJSON, ModelHubClientError> {
        if cancel?.isCancelled == true {
            return .failure(ModelHubClientError(ModelHubErrorCode.cancelled, "Cancelled"))
        }
        if !allowUnauthenticated && !isConnected {
            return .failure(ModelHubClientError(ModelHubErrorCode.disconnected, L("ModelHub가 연결되어 있지 않아요", "ModelHub is not connected")))
        }
        let reqID = nextRequestID()
        let call = PendingCall(onEvent: onEvent, onChunk: onChunk, onProgress: onProgress)
        let registered: Bool = stateLock.withLock {
            guard fd >= 0 else { return false }
            pending[reqID] = call
            return true
        }
        guard registered else {
            return .failure(ModelHubClientError(ModelHubErrorCode.disconnected, L("ModelHub 연결이 끊겼어요", "ModelHub disconnected")))
        }
        guard writeFrame(ModelHubRequest(id: reqID, op: op, params: params)) else {
            stateLock.withLock { _ = pending.removeValue(forKey: reqID) }
            return .failure(ModelHubClientError(ModelHubErrorCode.disconnected, L("ModelHub 연결이 끊겼어요", "ModelHub disconnected")))
        }
        // After the request is written, so a cancel never reaches the server before the request it names.
        cancel?.onCancel { [weak self] in
            self?.sendCancel(targetID: reqID)
        }
        if call.sem.wait(timeout: .now() + timeout) == .timedOut {
            stateLock.withLock { _ = pending.removeValue(forKey: reqID) }
            sendCancel(targetID: reqID)
            return .failure(ModelHubClientError(ModelHubErrorCode.timeout, L("ModelHub 응답 시간이 지났어요", "ModelHub request timed out")))
        }
        return call.result
    }

    private func sendCancel(targetID: String) {
        let cancelReq = ModelHubRequest(id: nextRequestID(prefix: "cancel"), op: "cancel", params: ["target": .string(targetID)])
        // Off the caller's thread: a stop pressed on the main thread never waits on the socket.
        cancelQueue.async { [weak self] in _ = self?.writeFrame(cancelReq) }
    }
    private let cancelQueue = DispatchQueue(label: "eye.modelhub.cancel")

    // MARK: - High-level ModelHub API v1 methods

    @discardableResult
    func refreshAll(purpose: String = "screen", skip: [String] = []) -> Bool {
        let st = fetchStatus()
        let ml = fetchModels(purpose: purpose, need: [.vision, .ephemeral], skip: skip)
        return (try? st.get()) != nil && (try? ml.get()) != nil
    }

    func fetchStatus() -> Result<ModelHubStatus, ModelHubClientError> {
        sendRequest(op: "status", timeout: 10).map { data in
            let obj = data.objectValue ?? [:]
            let online = obj["online"]?.boolValue ?? false
            let engineReady = obj["screenEngineReady"]?.boolValue ?? false
            let isOn = obj["screenIsOn"]?.boolValue ?? false
            let defaultRef = obj["defaultScreenModel"].flatMap { try? $0.decode(ModelRefDTO.self) }?.modelRef
            let status = ModelHubStatus(online: online, screenEngineReady: engineReady, screenIsOn: isOn, defaultScreenModel: defaultRef)
            DispatchQueue.main.async { self.hubStatus = status }
            return status
        }
    }

    func fetchModels(purpose: String = "screen", need: [ModelAbility] = [.vision, .ephemeral],
                     skip: [String] = []) -> Result<ModelsSnapshot, ModelHubClientError> {
        let params: [String: ModelHubJSON] = [
            "purpose": .string(purpose),
            "need": .array(need.map { .string($0.rawValue) }),
            "skip": .array(skip.map { .string($0) })
        ]
        return sendRequest(op: "models.list", params: params, timeout: 15).map { data in
            let obj = data.objectValue ?? [:]
            let accounts = (obj["accounts"].flatMap { try? $0.decode([ModelAccountDTO].self) } ?? []).map(\.account)
            let models = (obj["models"].flatMap { try? $0.decode([ModelInfoDTO].self) } ?? []).compactMap(\.modelInfo)
            let excluded: [(accountId: String, name: String, why: String)] = (obj["excluded"]?.arrayValue ?? []).compactMap { item in
                guard let o = item.objectValue,
                      let aid = o["accountId"]?.stringValue,
                      let name = o["name"]?.stringValue,
                      let why = o["why"]?.stringValue else { return nil }
                return (accountId: aid, name: name, why: why)
            }
            let snap = ModelsSnapshot(accounts: accounts, models: models, excluded: excluded)
            DispatchQueue.main.async { self.snapshot = snap }
            return snap
        }
    }

    func refreshModels(accountId: String? = nil, force: Bool = false) -> Result<Int, ModelHubClientError> {
        var params: [String: ModelHubJSON] = ["force": .bool(force)]
        if let accountId { params["accountId"] = .string(accountId) }
        return sendRequest(op: "models.refresh", params: params, timeout: 15).map { data in
            data.objectValue?["refreshed"]?.intValue ?? 0
        }
    }

    func pickModel(choice: ModelChoice, purpose: String = "screen", need: [ModelAbility] = [.vision, .ephemeral],
                   skip: [String] = [], probe: Bool = false, previous: String? = nil,
                   allowed: [String]? = nil, scores: [String: Double] = [:]) -> Result<ModelPick, ModelHubClientError> {
        guard let choiceJSON = try? ModelHubJSON.from(ModelHubChoiceDTO(choice)) else {
            return .failure(ModelHubClientError(ModelHubErrorCode.invalidRequest, "Failed to encode choice"))
        }
        var params: [String: ModelHubJSON] = [
            "choice": choiceJSON,
            "purpose": .string(purpose),
            "need": .array(need.map { .string($0.rawValue) }),
            "skip": .array(skip.map { .string($0) }),
            "probe": .bool(probe)
        ]
        if let previous { params["previous"] = .string(previous) }
        if let allowed { params["allowed"] = .array(allowed.map(ModelHubJSON.string)) }
        if !scores.isEmpty { params["scores"] = .object(scores.mapValues(ModelHubJSON.double)) }
        return sendRequest(op: "models.pick", params: params, timeout: 15).map { data in
            let obj = data.objectValue ?? [:]
            switch obj["status"]?.stringValue {
            case "picked":
                if let info = obj["picked"].flatMap({ try? $0.decode(ModelInfoDTO.self) })?.modelInfo {
                    return .picked(info, note: obj["note"]?.stringValue)
                }
                return .none(L("모델 응답을 읽지 못했어요", "Could not decode picked model"))
            case "unavailable":
                return .unavailable(obj["unavailable"]?.stringValue ?? L("사용할 수 없어요", "Unavailable"))
            default:
                return .none(obj["unavailable"]?.stringValue ?? L("사용할 수 있는 모델이 없어요", "No available model"))
            }
        }
    }

    // MARK: - Inference

    func inferWarm(callerId: String, ref: ModelRef, purpose: String = "screen") -> Result<Void, ModelHubClientError> {
        guard let refJSON = try? ModelHubJSON.from(ModelRefDTO(ref)) else {
            return .failure(ModelHubClientError(ModelHubErrorCode.invalidRequest, "Invalid ref"))
        }
        return sendRequest(op: "infer.warm", params: [
            "callerId": .string(callerId), "ref": refJSON, "purpose": .string(purpose)
        ], timeout: 15).map { _ in () }
    }

    func inferDropCaller(callerId: String) -> Result<Bool, ModelHubClientError> {
        sendRequest(op: "infer.dropCaller", params: ["callerId": .string(callerId)], timeout: 10).map {
            $0.objectValue?["dropped"]?.boolValue ?? false
        }
    }

    func inferRun(ref: ModelRef, callerId: String? = nil, previous: String? = nil, prompt: String, images: [Data] = [],
                  ephemeral: Bool = true, stream: Bool = true, purpose: String = "screen",
                  timeoutSec: TimeInterval = 120, cancel: RunCancellation? = nil,
                  onEvent: ((String) -> Void)? = nil, onChunk: ((String) -> Void)? = nil) -> Result<String, ModelHubClientError> {
        guard let refJSON = try? ModelHubJSON.from(ModelRefDTO(ref)) else {
            return .failure(ModelHubClientError(ModelHubErrorCode.invalidRequest, "Invalid ref"))
        }
        return withTempImages(images) { inputs in
            var params: [String: ModelHubJSON] = [
                "ref": refJSON,
                "prompt": .string(prompt),
                "ephemeral": .bool(ephemeral),
                "stream": .bool(stream),
                "purpose": .string(purpose),
                "timeoutSec": .double(timeoutSec)
            ]
            if let callerId { params["callerId"] = .string(callerId) }
            if let previous { params["previous"] = .string(previous) }
            if !inputs.isEmpty, let encoded = try? ModelHubJSON.from(inputs) { params["images"] = encoded }
            return self.sendRequest(op: "infer.run", params: params, timeout: timeoutSec + 10,
                                    cancel: cancel, onEvent: onEvent, onChunk: onChunk).flatMap { data in
                guard let text = data.objectValue?["text"]?.stringValue else {
                    return .failure(ModelHubClientError(ModelHubErrorCode.failed, "Missing text in infer.run reply"))
                }
                return .success(text)
            }
        }
    }

    // MARK: - Local Screen Session (mlx_eye over modelhub.sock)

    func screenSessionStart(sessionId: String, ref: ModelRef? = nil, cancel: RunCancellation? = nil,
                            progress: ((String) -> Void)? = nil) -> Result<ScreenProfileDTO, ModelHubClientError> {
        var params: [String: ModelHubJSON] = ["sessionId": .string(sessionId)]
        if let ref, let refJSON = try? ModelHubJSON.from(ModelRefDTO(ref)) { params["ref"] = refJSON }
        return sendRequest(op: "screen.session.start", params: params, timeout: 180, cancel: cancel,
                           onProgress: { text, _ in if let text { progress?(text) } }).flatMap { data in
            guard let profJSON = data.objectValue?["profile"],
                  let profile = try? profJSON.decode(ScreenProfileDTO.self) else {
                return .success(ScreenProfileDTO(budget: 960, contextCrop: true, rekeyShare: 0.35, measured: false))
            }
            return .success(profile)
        }
    }

    @discardableResult
    func screenSessionStop(sessionId: String) -> Result<Bool, ModelHubClientError> {
        sendRequest(op: "screen.session.stop", params: ["sessionId": .string(sessionId)], timeout: 15).map {
            $0.objectValue?["stopped"]?.boolValue ?? false
        }
    }

    func screenSessionKeyframe(sessionId: String, png: Data, screen: CGSize, budget: Int, priority: String,
                               instructions: String, saveCheckpoint: String? = nil,
                               cancel: RunCancellation? = nil) -> Result<ScreenFeedDTO, ModelHubClientError> {
        withTempImages([png]) { inputs in
            guard let img = inputs.first, let imgJSON = try? ModelHubJSON.from(img),
                  let scrJSON = try? ModelHubJSON.from(ScreenSizeDTO(screen)) else {
                return .failure(ModelHubClientError(ModelHubErrorCode.invalidRequest, "Failed to encode keyframe"))
            }
            var params: [String: ModelHubJSON] = [
                "sessionId": .string(sessionId),
                "image": imgJSON,
                "screen": scrJSON,
                "budget": .int(budget),
                "priority": .string(priority),
                "instructions": .string(instructions)
            ]
            if let saveCheckpoint { params["saveCheckpoint"] = .string(saveCheckpoint) }
            return self.sendRequest(op: "screen.session.keyframe", params: params, timeout: 70, cancel: cancel).flatMap { data in
                guard let dto = try? data.decode(ScreenFeedDTO.self) else {
                    return .failure(ModelHubClientError(ModelHubErrorCode.failed, "Invalid keyframe response"))
                }
                return .success(dto)
            }
        }
    }

    func screenSessionDelta(sessionId: String, crops: [(png: Data, rect: CGRect)], priority: String, budget: Int,
                            allowMulti: Bool, saveCheckpoint: String? = nil,
                            cancel: RunCancellation? = nil) -> Result<ScreenFeedDTO, ModelHubClientError> {
        withTempImages(crops.map(\.png)) { inputs in
            let cropInputs = zip(inputs, crops).map { ModelHubCropInput(image: $0, rect: ScreenRectDTO($1.rect)) }
            guard let cropsJSON = try? ModelHubJSON.from(cropInputs) else {
                return .failure(ModelHubClientError(ModelHubErrorCode.invalidRequest, "Failed to encode delta crops"))
            }
            var params: [String: ModelHubJSON] = [
                "sessionId": .string(sessionId),
                "crops": cropsJSON,
                "priority": .string(priority),
                "budget": .int(budget),
                "allowMulti": .bool(allowMulti)
            ]
            if let saveCheckpoint { params["saveCheckpoint"] = .string(saveCheckpoint) }
            return self.sendRequest(op: "screen.session.delta", params: params, timeout: 40, cancel: cancel).flatMap { data in
                guard let dto = try? data.decode(ScreenFeedDTO.self) else {
                    return .failure(ModelHubClientError(ModelHubErrorCode.failed, "Invalid delta response"))
                }
                return .success(dto)
            }
        }
    }

    func screenSessionDecide(sessionId: String, goal: String, note: String, maxTokens: Int,
                             fromCheckpoint: String? = nil, restoreAfter: Bool = false,
                             cancel: RunCancellation? = nil) -> Result<ScreenAnswerDTO, ModelHubClientError> {
        var params: [String: ModelHubJSON] = [
            "sessionId": .string(sessionId),
            "goal": .string(goal),
            "note": .string(note),
            "maxTokens": .int(maxTokens),
            "restoreAfter": .bool(restoreAfter)
        ]
        if let fromCheckpoint { params["fromCheckpoint"] = .string(fromCheckpoint) }
        return sendRequest(op: "screen.session.decide", params: params, timeout: 40, cancel: cancel).flatMap { data in
            guard let dto = try? data.decode(ScreenAnswerDTO.self) else {
                return .failure(ModelHubClientError(ModelHubErrorCode.failed, "Invalid decide response"))
            }
            return .success(dto)
        }
    }

    func screenSessionCheckpoint(sessionId: String, name: String, restore: Bool = false,
                                 cancel: RunCancellation? = nil) -> Result<Int, ModelHubClientError> {
        let op = restore ? "screen.session.restore" : "screen.session.checkpoint"
        return sendRequest(op: op, params: ["sessionId": .string(sessionId), "name": .string(name)],
                           timeout: 15, cancel: cancel).map { $0.objectValue?["tokens"]?.intValue ?? 0 }
    }

    func screenSessionReset(sessionId: String) {
        _ = sendRequest(op: "screen.session.reset", params: ["sessionId": .string(sessionId)], timeout: 10)
    }

    func screenSessionScore(sessionId: String, candidates: [String], question: String, fromCheckpoint: String? = nil,
                            cancel: RunCancellation? = nil) -> Result<ScreenScores, ScreenFailure> {
        var params: [String: ModelHubJSON] = [
            "sessionId": .string(sessionId),
            "candidates": .array(candidates.map { .string($0) }),
            "question": .string(question)
        ]
        if let fromCheckpoint { params["fromCheckpoint"] = .string(fromCheckpoint) }
        switch sendRequest(op: "screen.session.score", params: params, timeout: 35, cancel: cancel) {
        case .failure(let err):
            return .failure(ScreenFailure(err.message, unsupported: err.code == ModelHubErrorCode.unsupported))
        case .success(let data):
            guard let dto = try? data.decode(ScreenScoresDTO.self) else {
                return .failure(ScreenFailure("Invalid score response"))
            }
            return .success(ScreenScores(
                scores: dto.scores.map { ScreenScore(candidate: $0.candidate, logProb: $0.logProb) },
                prefillMS: dto.prefillMS,
                totalMS: dto.totalMS
            ))
        }
    }

    func screenEngineInstall(progress: @escaping (String) -> Void) -> Result<Void, ModelHubClientError> {
        sendRequest(op: "screen.engine.install", timeout: 3600,
                    onProgress: { text, _ in if let text { progress(text) } }).map { _ in () }
    }

    func screenModelPull(ref: ModelRef? = nil, cancel: RunCancellation,
                         progress: @escaping (Double?) -> Void) -> Result<Void, ModelHubClientError> {
        var params: [String: ModelHubJSON] = [:]
        if let ref, let refJSON = try? ModelHubJSON.from(ModelRefDTO(ref)) { params["ref"] = refJSON }
        return sendRequest(op: "screen.model.pull", params: params, timeout: 3600, cancel: cancel,
                           onProgress: { _, fraction in progress(fraction) }).map { _ in () }
    }

    // MARK: - 0600 temp image handoff (with immediate cleanup)

    private func withTempImages<T>(_ images: [Data], _ body: ([ModelHubImageInput]) -> Result<T, ModelHubClientError>) -> Result<T, ModelHubClientError> {
        var files: [String] = []
        var inputs: [ModelHubImageInput] = []
        defer { for f in files { unlink(f) } }
        let dir = EyeStore.tempImageDir
        for (i, png) in images.enumerated() {
            // Small PNGs (<= 256 KB) can travel inline base64 with zero disk I/O; larger frames use 0600 files.
            if png.count <= 256 * 1024 {
                inputs.append(ModelHubImageInput(base64: png.base64EncodedString()))
                continue
            }
            let path = dir + "/eye-\(UUID().uuidString)-\(i).png"
            let fd = open(path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
            guard fd >= 0 else {
                // Fall back to base64 if under 2 MB inline cap.
                if png.count <= 2 * 1024 * 1024 {
                    inputs.append(ModelHubImageInput(base64: png.base64EncodedString()))
                    continue
                }
                return .failure(ModelHubClientError(ModelHubErrorCode.failed, L("임시 화면 파일을 만들지 못했어요", "Could not create temp image file")))
            }
            var written = 0
            let ok: Bool = png.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return true }
                while written < png.count {
                    let n = write(fd, base.advanced(by: written), png.count - written)
                    if n < 0 { if errno == EINTR { continue }; return false }
                    if n == 0 { return false }
                    written += n
                }
                return true
            }
            close(fd)
            files.append(path)
            guard ok else {
                return .failure(ModelHubClientError(ModelHubErrorCode.failed, L("임시 화면 파일을 쓰지 못했어요", "Could not write temp image file")))
            }
            inputs.append(ModelHubImageInput(path: path))
        }
        return body(inputs)
    }
}
