import Foundation
import Darwin
import AIAccounts
import AILocalization

// Local models Ollama cannot run yet (Raon through MLX, a llama.cpp build, LM Studio…): any server on this Mac that
// speaks the OpenAI chat format (POST /v1/chat/completions, streamed as `data:` lines). Its entry in Accounts is an
// `.ollama` account with `server` set, so it answers wherever an Ollama model does (@, votes, the last resort).
// Only this Mac: the address must be 127.0.0.1 or localhost, and no key is ever sent.
// With a start command the app starts the server when the model is asked, and stops it (with everything it started)
// after the keep-alive time, on Unload, before another local model loads and when the app quits, so one model is in
// memory at a time; the server also stops itself if the app is gone. A server started by hand is never stopped.
public enum LocalServer {
    public static let defaultAddress = "http://127.0.0.1:8000"
    static var startTimeout: TimeInterval = 600   // the first start may set up Python and download the model

    // "localhost:8000", "http://127.0.0.1:8000/v1/" → "http://localhost:8000", "http://127.0.0.1:8000"; nil when
    // the address is not this Mac.
    public static func address(_ text: String) -> String? {
        var text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.contains("://") { text = "http://" + text }
        guard var parts = URLComponents(string: text), parts.scheme == "http", parts.user == nil, parts.password == nil,
              let host = parts.host?.lowercased(), ["127.0.0.1", "localhost", "::1", "[::1]"].contains(host) else { return nil }
        var path = parts.path
        while path.hasSuffix("/") { path.removeLast() }
        if path.hasSuffix("/v1") { path.removeLast(3) }
        parts.path = path; parts.query = nil; parts.fragment = nil
        return parts.string
    }

    public static func isServer(_ account: Account) -> Bool { account.provider == .ollama && account.server != nil }

    // A new entry. The id says the model and the port, so the same model on two servers are two entries.
    public static func account(title: String, address: String, model: String, command: String?) -> Account {
        let port = URLComponents(string: address)?.port.map(String.init) ?? "80"
        let slug = model.lowercased().map { $0.isLetter || $0.isNumber || $0 == "." ? String($0) : "-" }.joined()
        let command = command?.trimmingCharacters(in: .whitespacesAndNewlines)
        return Account(id: "server-\(slug)-\(port)", provider: .ollama, name: L("\(title) (내 Mac)", "\(title) (this Mac)"),
                       model: model, server: address, serverCommand: command?.isEmpty == false ? command : nil)
    }

    // "KRAFTON/Raon-1-nano-mlx" → "Raon-1-nano-mlx".
    public static func title(for model: String) -> String {
        String(model.split(separator: "/").last ?? Substring(model))
    }

    // MARK: Examples (the "servers" list of local_models.json, refreshed with the recommended Ollama list)

    public struct Preset: Codable, Equatable {
        public let title: String
        public let model: String
        public let address: String
        public let command: String
        public var sizeGB: Double?
        var note: String?
        var noteKo: String?
        public var summary: String { L(noteKo ?? note ?? "", note ?? "") }
    }
    private struct PresetFile: Codable { let servers: [Preset]? }
    // An empty "servers" list is an answer too (no examples); only a file without the key falls through.
    static func decodePresets(_ data: Data) -> [Preset]? {
        (try? JSONDecoder().decode(PresetFile.self, from: data))?.servers
    }
    // The last list fetched from GitHub when it has the "servers" key, else the one the app was built with.
    public static var presets: [Preset] {
        for url in [LocalModel.cachedCatalog, LocalModel.bundledCatalog].compactMap({ $0 }) {
            if let data = try? Data(contentsOf: url), let list = decodePresets(data) { return list }
        }
        return []
    }

    // MARK: Talking to the server

    // The models the server offers (GET /v1/models), or nil when nothing answers there.
    public static func models(_ address: String, timeout: TimeInterval = 2) -> [String]? {
        guard let url = URL(string: address + "/v1/models") else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = timeout
        let done = DispatchSemaphore(value: 0)
        var list: [String]?
        URLSession.shared.dataTask(with: request) { data, response, _ in
            defer { done.signal() }
            guard (response as? HTTPURLResponse)?.statusCode == 200, let data,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
            list = (json["data"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? String }
        }.resume()
        _ = done.wait(timeout: .now() + timeout + 1)
        return list
    }

    // MARK: Servers this app started

    private struct Started { let process: Process; let model: String; let account: String; let mlx: Bool; let pair: Bool; var stopAt: Date?; var stop: DispatchWorkItem? }
    private static var started: [String: Started] = [:]   // by address
    private static let lock = NSLock()
    static var folder: String { AccountStore.supportDir + "/local-servers" }
    // By the model's own id (Illuminati's answers all carry Illuminati's id).
    static func entryID(_ account: Account) -> String { Illuminati.spec(of: account)?.id ?? account.id }
    static func logFile(_ account: Account) -> URL { URL(fileURLWithPath: folder + "/\(entryID(account)).log") }

    // Starts the entry's server unless something answers at its address already, and waits until it does.
    // Returns nil when it answers, else why not.
    static func ensure(_ account: Account, cancellation: DebateCancellation?, deadline: Date, progress: ((AnswerProgress) -> Void)?) -> String? {
        guard let address = account.server.flatMap(Self.address) else { return L("이 Mac의 주소(127.0.0.1)가 아니에요.", "Not an address on this Mac (127.0.0.1).") }
        lock.lock(); let ours = started[address]; lock.unlock()
        if let ours, !ours.process.isRunning { forget(address) }
        // Two entries on one address: the server we started for the other model makes way for this one's command.
        if let ours, ours.process.isRunning, ours.model != (account.model ?? ""), account.serverCommand?.isEmpty == false { stop(address) }
        if models(address, timeout: 1) != nil { return nil }
        if let ours, ours.process.isRunning { return wait(address, ours.process, account, cancellation: cancellation, deadline: deadline, progress: progress) }
        guard let command = account.serverCommand, !command.isEmpty else {
            return L("\(address)에 서버가 꺼져 있어요. 터미널에서 켜거나, 설정 → 계정의 ⋯ → 서버 설정에서 시작 명령을 넣어 주세요.",
                     "Nothing answers at \(address). Start the server in Terminal, or add a start command in Settings → Accounts → ⋯ → Server settings.")
        }
        try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        let log = logFile(account)
        FileManager.default.createFile(atPath: log.path, contents: nil)
        guard let output = try? FileHandle(forWritingTo: log) else { return L("기록 파일을 만들지 못했어요.", "Could not create the log file.") }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        // A login shell, so the command finds what Terminal finds (Homebrew's python3). The server runs in the
        // background and is stopped when the app is gone (crash or force quit included).
        process.arguments = ["-lc", """
            eval "$AI_ILLUMINATI_SERVER_COMMAND" &
            child=$!
            while kill -0 $child 2>/dev/null; do
              if ! kill -0 $AI_ILLUMINATI_APP_PID 2>/dev/null; then pkill -TERM -P $child; kill -TERM $child; exit 0; fi
              sleep 2
            done
            wait $child
            """]
        var environment = account.environment.merging(MLXCluster.environment) { $1 }   // an MLX entry's command runs its helper
        environment["AI_ILLUMINATI_SERVER_COMMAND"] = command
        environment["AI_ILLUMINATI_APP_PID"] = String(getpid())
        environment["AI_ILLUMINATI_SERVERS"] = folder   // where a command may keep its Python setup
        process.environment = environment
        process.currentDirectoryURL = URL(fileURLWithPath: folder)
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = output
        guard (try? process.run()) != nil else { return L("시작 명령을 실행하지 못했어요.", "Could not run the start command.") }
        lock.lock(); started[address] = Started(process: process, model: account.model ?? "", account: entryID(account), mlx: MLXCluster.isMLX(account), pair: MLXCluster.isPair(account)); lock.unlock()
        return wait(address, process, account, cancellation: cancellation, deadline: deadline, progress: progress)
    }

    private static func wait(_ address: String, _ process: Process, _ account: Account, cancellation: DebateCancellation?, deadline: Date,
                             progress: ((AnswerProgress) -> Void)?) -> String? {
        progress?(.activity(L("로컬 서버를 켜는 중 (처음에는 설치·다운로드로 몇 분 걸릴 수 있어요)", "Starting the local server (the first start may take minutes to set up and download)")))
        let until = min(deadline, Date().addingTimeInterval(startTimeout))
        while Date() < until {
            if cancellation?.isCancelled == true { stop(address); return "Cancelled" }
            if !process.isRunning {
                forget(address)
                let tail = (try? String(contentsOf: logFile(account), encoding: .utf8)).map { String($0.suffix(400)) } ?? ""
                return L("로컬 서버가 시작하다 멈췄어요.", "The local server stopped while starting.") + (tail.isEmpty ? "" : "\n" + tail)
            }
            if models(address, timeout: 1) != nil {
                // A two-Mac model whose weights go over the cable: mlx_lm's port answers before the model is loaded, so
                // the wait goes on until the helper says it is in, with how far the transfer is.
                // An error ends the helper's run: the stopped process above says why.
                guard let line = streamLine(account), let state = line["state"] as? String, state != "ready" else { return nil }
                if state != "error" { progress?(.activity(streamText(line))) }
            }
            Thread.sleep(forTimeInterval: 0.5)
        }
        stop(address)
        return L("로컬 서버가 제때 켜지지 않았어요.", "The local server did not start in time.")
    }

    // The helper's last line about the weights going over the cable ({"stage": "stream", …}) in this run's log, or nil
    // (a run that reads both Macs' disks has none).
    static func streamLine(_ account: Account) -> [String: Any]? {
        guard MLXCluster.isPair(account), let handle = try? FileHandle(forReadingFrom: logFile(account)) else { return nil }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        try? handle.seek(toOffset: size > 32_768 ? size - 32_768 : 0)
        let text = String(decoding: handle.readDataToEndOfFile(), as: UTF8.self)
        for line in text.split(separator: "\n").reversed() where line.hasPrefix("{\"stage\": \"stream\"") {
            return try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any]
        }
        return nil
    }
    static func streamText(_ line: [String: Any]) -> String {
        let number = { (key: String) in (line[key] as? NSNumber)?.doubleValue ?? 0 }
        let out = line["direction"] as? String != "in"
        switch line["state"] as? String {
        case "waiting"?, "meta"?:
            return out ? L("상대 Mac으로 모델을 보낼 준비 중", "Getting ready to send the model to the other Mac")
                       : L("상대 Mac에서 모델을 받을 준비 중", "Getting ready to receive the model from the other Mac")
        case "loading"?:
            return L("두 Mac에서 모델을 올리는 중", "Loading the model on both Macs")
        default:
            return String(format: out ? L("상대 Mac으로 보내는 중 %.1f / %.1f GB · %.1f GB/s", "Sending to the other Mac %.1f / %.1f GB · %.1f GB/s")
                                      : L("상대 Mac에서 받는 중 %.1f / %.1f GB · %.1f GB/s", "Receiving from the other Mac %.1f / %.1f GB · %.1f GB/s"),
                          number("got_gb"), number("total_gb"), number("gbps"))
        }
    }

    // A failed MLX reply whose server log says its generation died (mostly macOS ending GPU work that waited over ~5 s,
    // kIOGPUCommandBufferCallbackErrorTimeout): the server stays up but answers nothing more, and the reply came back
    // empty, cut or never (the time ran out). Why it failed instead, which Illuminati.startFailure counts as a model that
    // did not run (it sits out, another answers). The helper logs the other Mac's rank stopping with its last error line.
    static func stalled<T>(_ account: Account, _ result: Result<T, Answerer.Failure>) -> String? {
        guard case .failure(let failure) = result, MLXCluster.isMLX(account) else { return nil }
        switch failure {
        case .failed(let why) where why == "Cancelled": return nil
        case .missingTool: return nil
        default: break
        }
        guard let text = try? String(contentsOf: logFile(account), encoding: .utf8) else { return nil }
        return stallReason(String(text.suffix(20_000)), pair: MLXCluster.isPair(account))
    }
    static func stallReason(_ log: String, pair: Bool) -> String? {
        let gpu = log.contains("kIOGPUCommandBufferCallbackErrorTimeout") || log.contains("GPU Timeout")
        let peer = log.contains("The other Mac's rank stopped") || log.contains("상대 Mac의 rank가 멈췄어요")
        guard gpu || peer || log.contains("generation thread died") else { return nil }
        if gpu {
            return pair ? L("두 Mac이 서로를 기다리는 동안 macOS가 GPU 작업을 끊었어요 (GPU Timeout).", "macOS ended the GPU work while the two Macs waited for each other (GPU Timeout).")
                        : L("macOS가 너무 오래 걸린 GPU 작업을 끊었어요 (GPU Timeout).", "macOS ended GPU work that ran too long (GPU Timeout).")
        }
        return peer ? L("상대 Mac의 MLX가 답을 만들다 멈췄어요.", "The other Mac's MLX stopped while answering.")
                    : L("MLX 서버가 답을 만들다 멈췄어요.", "The MLX server stopped while answering.")
    }

    private static func forget(_ address: String) {
        lock.lock(); started[address]?.stop?.cancel(); started[address] = nil; lock.unlock()
    }

    // Ends a server this app started, with everything it started.
    static func stop(_ address: String) { stop(address, quitting: false) }
    private static func stop(_ address: String, quitting: Bool) {
        lock.lock(); let entry = started.removeValue(forKey: address); lock.unlock()
        guard let entry else { return }
        entry.stop?.cancel()
        // The MLX helper ends its run first (on both Macs for two): ending its process tree right away would kill it
        // before it reaches the other Mac. Quitting waits a few seconds only and leaves the helper to finish alone
        // (what it cannot finish, the next start's cleanup does), so the app does not hang on a far-away Mac.
        if entry.mlx {
            MLXCluster.stop(wait: quitting ? 3 : nil)
            if quitting { return }
        }
        DebateCancellation.end(entry.process)
        entry.process.waitUntilExit()
    }

    // Ends every server this app started, but `keep`. `quitting`: the app is about to end (see stop). `keepPair`: a
    // two-Mac model stays (closing the chat window: it follows its own keep time, and an iPhone may go on with it).
    // Eye of Providence's server stays while it is on (it has its own Off) unless quitting or `eye` (the model folder moves).
    public static func stopAll(except keep: String? = nil, quitting: Bool = false, keepPair: Bool = false, eye: Bool = false) {
        let keepEye = EyeEngine.isOn && !quitting && !eye
        lock.lock(); let addresses = started.filter { $0.key != keep && !(keepPair && $0.value.pair) && !(keepEye && $0.key == EyeEngine.address) }.map(\.key); lock.unlock()
        addresses.forEach { stop($0, quitting: quitting) }
    }

    // A two-Mac model in memory (answering or kept) holds both Macs: another local model would make it unload, so the
    // other one waits instead. Also this Mac lending its memory to the other Mac's two-Mac model (its rank 1). Why not,
    // or nil when `account` may run (the same two-Mac model, or nothing in the way). The user's own Unload frees it.
    static func pairBlock(for account: Account?) -> String? {
        if EyeEngine.isOn, !EyeEngine.owns(account) {
            return L("Eye of Providence가 이 Mac의 로컬 모델 자리를 쓰고 있어서 \(pairBlocked[0]) 메뉴에서 Eye of Providence를 끄면 쓸 수 있어요.",
                     "Eye of Providence holds this Mac's local model, so \(pairBlocked[1]) Turn Eye of Providence off in the menu first.")
        }
        if let by = MLXCluster.lentTo {
            return L("이 Mac은 지금 다른 Mac\(by.isEmpty ? "" : "(\(by))")의 두 대 모델에 메모리를 빌려주고 있어서 \(pairBlocked[0]) 그 Mac에서 모델을 내리면 쓸 수 있어요.",
                     "This Mac lends its memory to the other Mac\(by.isEmpty ? "" : " (\(by))")'s two-Mac model, so \(pairBlocked[1]) Unload it on that Mac first.")
        }
        let address = account?.server.flatMap(Self.address), model = account?.model ?? ""
        lock.lock(); let pair = started.first { $0.value.pair && $0.value.process.isRunning && ($0.key != address || $0.value.model != model) }?.value; lock.unlock()
        guard let pair else { return nil }
        let name = title(for: pair.model), minutes = LocalModel.pairKeepAlive
        let left = pair.stopAt.map { max(1, Int(($0.timeIntervalSinceNow / 60).rounded(.up))) }
        return L("두 대 모델(\(name))이 켜져 있어서 \(pairBlocked[0]) ", "The two-Mac model (\(name)) is on, so \(pairBlocked[1]) ")
            + (left.map { L("마지막 답 뒤 \(minutes)분이 지나면(약 \($0)분 남음) 자동으로 내려가요. ", "It unloads \(minutes) min after its last reply (about \($0) min left). ") }
               ?? L("지금 답하는 중이에요. ", "It is answering now. "))
            + L("바로 쓰려면 메뉴에서 [내리기]를 누르세요.", "To use another model now, press Unload in the menu.")
    }

    // The words every pairBlock refusal has (both languages: a refusal saved before the language changed still counts).
    // A TODO waits on it as on a busy folder (ProjectWork.isBusy): it is not the TODO's fault, so no attempt counts.
    static let pairBlocked = ["다른 로컬 모델은 지금 쓸 수 없어요.", "other local models cannot run now."]
    public static func isPairBlock(_ error: String) -> Bool { pairBlocked.contains { error.contains($0) } }

    // After a reply: the server stays for the keep-alive time (0: stops now); a two-Mac model for its own, longer time.
    // A new question cancels the wait, so a model in use never unloads.
    static func keep(_ address: String) {
        lock.lock(); let pair = started[address]?.pair == true; lock.unlock()
        let minutes = pair ? LocalModel.pairKeepAlive : LocalModel.keepAlive
        guard minutes > 0 else { return stop(address) }
        let item = DispatchWorkItem { stop(address) }
        lock.lock()
        guard started[address] != nil else { lock.unlock(); return }
        started[address]?.stop?.cancel()
        started[address]?.stop = item
        started[address]?.stopAt = Date().addingTimeInterval(TimeInterval(minutes * 60))
        lock.unlock()
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + .seconds(minutes * 60), execute: item)
    }
    static func holdOn(_ address: String) {
        lock.lock(); started[address]?.stop?.cancel(); started[address]?.stop = nil; started[address]?.stopAt = nil; lock.unlock()
    }

    // A server this app started and keeps now: its model, memory (the whole process tree, GPU memory included) and
    // when it stops.
    static func loaded() -> LocalModel.Loaded? {
        lock.lock(); let entry = started.values.first { $0.process.isRunning }; lock.unlock()
        guard let entry else { return nil }
        return LocalModel.Loaded(name: entry.model, title: title(for: entry.model), bytes: footprint(entry.process.processIdentifier), until: entry.stopAt,
                                 server: true, mlx: entry.mlx, pair: entry.pair, account: entry.account)
    }
    private static func footprint(_ root: pid_t) -> Int64 {
        var tree: [pid_t] = [root], index = 0
        while index < tree.count {
            let count = proc_listchildpids(tree[index], nil, 0)
            if count > 0 {
                var pids = [pid_t](repeating: 0, count: Int(count) + 8)
                let found = proc_listchildpids(tree[index], &pids, Int32(pids.count * MemoryLayout<pid_t>.size))
                tree += pids.prefix(Int(max(0, found))).filter { $0 > 0 && !tree.contains($0) }
            }
            index += 1
        }
        return tree.reduce(Int64(0)) { sum, pid in
            var info = rusage_info_v2()
            let ok = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V2, $0) } }
            return sum + (ok == 0 ? Int64(info.ri_phys_footprint) : 0)
        }
    }

    // MARK: Asking

    // One reply, streamed. Takes the same turn as Ollama models (`LocalModel.gate`) and empties memory of every
    // other local model first. Pictures go as OpenAI image parts; when that fails it asks once more with the text only
    // (most local servers read no pictures and say so in different ways).
    // `thinking`: LocalThinking.level for this call (MLX only; nil sends nothing).
    static func ask(_ account: Account, prompt: String, images: [URL], timeout: TimeInterval, cancellation: DebateCancellation?,
                    thinking: String? = nil, progress: ((AnswerProgress) -> Void)?) -> Result<String, Answerer.Failure> {
        if cancellation?.isCancelled == true { return .failure(.failed("Cancelled")) }
        let begun = Date()   // LocalStats: the wait for the first word counts the queue and the server's start too
        guard LocalModel.enabled else {
            return .failure(.failed(L("내 Mac 모델이 꺼져 있어요. 메뉴 막대나 설정 → 채팅 → AI별 설정에서 켤 수 있어요.", "Models on this Mac are turned off. Turn them on from the menu bar or Settings → Chat → Settings by AI.")))
        }
        guard let address = account.server.flatMap(Self.address), let model = account.model, !model.isEmpty else {
            return .failure(.failed(L("로컬 서버 주소나 모델 이름이 비어 있거나 이 Mac이 아니에요.", "The local server address or model name is missing or not on this Mac.")))
        }
        ModelSources.touch(account)
        let deadline = Date().addingTimeInterval(timeout)
        var waiting = false
        while LocalModel.gate.wait(timeout: .now() + 0.2) == .timedOut {
            if cancellation?.isCancelled == true { return .failure(.failed("Cancelled")) }
            if !waiting {
                waiting = true
                progress?(.activity(L("다른 대화의 로컬 모델 답이 끝나길 기다리는 중", "Waiting for the local model to finish another chat's reply")))
            }
        }
        defer { LocalModel.gate.signal() }
        if let why = pairBlock(for: account) { return .failure(.failed(why)) }
        LocalModel.answering(true)
        defer { LocalModel.answering(false) }
        LocalModel.unloadOllama()
        stopAll(except: address)
        holdOn(address)
        defer { keep(address) }
        if let why = ensure(account, cancellation: cancellation, deadline: deadline, progress: progress) {
            return .failure(why == "Cancelled" ? .failed(why) : Date() >= deadline ? .timedOut : .failed(why))
        }
        let pictures: [[String: Any]] = images.compactMap { url in
            guard let data = try? Data(contentsOf: url) else { return nil }
            let kind = ["jpg": "jpeg", "jpeg": "jpeg", "gif": "gif", "webp": "webp"][url.pathExtension.lowercased()] ?? "png"
            return ["type": "image_url", "image_url": ["url": "data:image/\(kind);base64," + data.base64EncodedString()]]
        }
        let usage = MLXCluster.isMLX(account)
        let thinking = usage ? thinking : nil
        // The answer limit is the model's size's (LocalTuning.swift); sampling is sent to MLX only, whose own default
        // is greedy, while another server's fields are unknown.
        let call = Call(model: model, limit: LocalModel.budget(LocalModel.tier(account)).answer, usage: usage, thinking: thinking,
                        sampling: usage ? LocalModel.serverSampling(model, thinking: LocalThinking.thinks(thinking)) : nil, begun: begun)
        let chat = LocalChat.messages(prompt)
        var result = send(address, call, messages: chat.messages, pictures: pictures, deadline: deadline, cancellation: cancellation, progress: progress)
        var stall = stalled(account, result)
        // A template that refuses the turns (a system role, say) gets everything as one message; then one without pictures.
        if stall == nil, case .failure(.failed(let why)) = result, chat.structured, why != "Cancelled" {
            result = send(address, call, messages: LocalChat.flattened(chat.messages), pictures: pictures, deadline: deadline, cancellation: cancellation, progress: progress)
            stall = stalled(account, result)
        }
        if stall == nil, case .failure(.failed(let why)) = result, !pictures.isEmpty, why != "Cancelled" {
            result = send(address, call, messages: chat.structured ? LocalChat.flattened(chat.messages) : chat.messages, pictures: [], deadline: deadline, cancellation: cancellation, progress: progress)
            stall = stalled(account, result)
        }
        if let stall { stop(address); result = .failure(.failed(stall)) }
        // Two Macs: a reply that failed, timed out or was cancelled may leave the ranks out of step (a rank waiting on
        // the other), so the run ends; the next question starts it again.
        if case .failure = result, MLXCluster.isPair(account) { stop(address) }
        return result
    }

    // The loop's requests (LocalHands): the same turn, start and keep-alive as a reply, the whole reply at once.
    // Room for a whole file in one write_file; thinking and sampling as for a reply (MLX only).
    static func agentSend(_ account: Account, address: String, thinking: String?) -> LocalAgent.Send {
        { body, timeout, cancellation in
            while LocalModel.gate.wait(timeout: .now() + 0.2) == .timedOut {
                if cancellation?.isCancelled == true { return .failure(.failed("Cancelled")) }
            }
            defer { LocalModel.gate.signal() }
            if let why = pairBlock(for: account) { return .failure(.failed(why)) }
            LocalModel.answering(true)
            defer { LocalModel.answering(false) }
            LocalModel.unloadOllama()
            stopAll(except: address)
            holdOn(address)   // kept running between the loop's requests; LocalHands.answer starts the keep-alive at its end
            let deadline = Date().addingTimeInterval(timeout)
            if let why = ensure(account, cancellation: cancellation, deadline: deadline, progress: nil) {
                return .failure(why == "Cancelled" ? .failed(why) : Date() >= deadline ? .timedOut : .failed(why))
            }
            var body = body
            let mlx = MLXCluster.isMLX(account), thinks = LocalThinking.thinks(mlx ? thinking : nil)
            body["max_tokens"] = thinks ? 32_768 : 16_384
            if mlx {
                body.merge(LocalModel.serverSampling(body["model"] as? String ?? "", thinking: thinks).fields) { $1 }
                if let thinking { body["chat_template_kwargs"] = LocalThinking.steps.contains(thinking) ? ["reasoning_effort": thinking] : ["enable_thinking": thinking == "on"] }
            }
            var result = LocalAgent.http(address: address)(body, max(1, deadline.timeIntervalSinceNow), cancellation)
            if let stall = stalled(account, result) { stop(address); result = .failure(.failed(stall)) }
            // Two Macs: a failed or stopped request may leave the ranks out of step (as for a reply).
            if case .failure = result, MLXCluster.isPair(account) { stop(address) }
            return result
        }
    }

    private struct Call { let model: String; let limit: Int; let usage: Bool; let thinking: String?; let sampling: LocalModel.Sampling?; let begun: Date }
    private static func send(_ address: String, _ call: Call, messages: [[String: String]], pictures: [[String: Any]],
                             deadline: Date, cancellation: DebateCancellation?, progress: ((AnswerProgress) -> Void)?) -> Result<String, Answerer.Failure> {
        let (model, thinking) = (call.model, call.thinking)
        var sent: [[String: Any]] = messages
        if !pictures.isEmpty, let text = messages.last?["content"] { sent[sent.count - 1]["content"] = [["type": "text", "text": text]] + pictures }
        // Thinking takes thousands of tokens before the answer: twice the room then.
        let limit = LocalThinking.thinks(thinking) ? 2 * call.limit : call.limit
        var body: [String: Any] = ["model": model, "messages": sent, "stream": true, "max_tokens": limit]
        if let sampling = call.sampling { body.merge(sampling.fields) { $1 } }
        if call.usage { body["stream_options"] = ["include_usage": true] }   // mlx_lm counts the tokens; other servers may not take it
        // mlx_lm hands these to the chat template: Qwen3.5 reads `enable_thinking` (on by default, minutes before the
        // first word even for "hi"), gpt-oss `reasoning_effort`; templates without them ignore them.
        if let thinking {
            body["chat_template_kwargs"] = LocalThinking.steps.contains(thinking) ? ["reasoning_effort": thinking] : ["enable_thinking": thinking == "on"]
        }
        var request = URLRequest(url: URL(string: address + "/v1/chat/completions")!)
        request.httpMethod = "POST"
        request.timeoutInterval = max(1, deadline.timeIntervalSinceNow)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        let stream = ServerStream(progress: progress)
        let session = URLSession(configuration: .ephemeral, delegate: stream, delegateQueue: nil)
        let task = session.dataTask(with: request)
        task.resume()
        while stream.done.wait(timeout: .now() + 0.1) == .timedOut {
            if cancellation?.isCancelled == true || Date() >= deadline {
                task.cancel(); session.invalidateAndCancel()
                return .failure(cancellation?.isCancelled == true ? .failed("Cancelled") : .timedOut)
            }
        }
        session.finishTasksAndInvalidate()
        if let error = stream.error { return .failure(.failed(error)) }
        if let speed = stream.speed(model: model) { lock.lock(); last = speed; lock.unlock() }
        let text = ServerStream.visible(stream.text).trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty, stream.cutShort {
            return .failure(.failed(L("생각만 하다 답을 쓰기 전에 길이 한도(\(limit) token)에 닿았어요.", "It spent the whole length limit (\(limit) tokens) thinking, before writing an answer.")))
        }
        if text.isEmpty { return .failure(.failed(L("빈 답이 왔어요.", "Empty reply."))) }
        progress?(.stats(stream.stats(since: call.begun)))
        return .success(text)
    }
}

// How fast the last reply came: tokens (the server's count, else streamed pieces), tokens per second after the
// first one, and the wait for the first one (prompt processing included). Shown in the models window.
extension LocalServer {
    public struct Speed: Equatable {
        public let model: String
        public let tokens: Int
        public let perSecond: Double
        public let firstToken: TimeInterval
        public let at: Date
    }
    private static var last: Speed?
    public static var lastSpeed: Speed? { lock.lock(); defer { lock.unlock() }; return last }
}

// One reply of a model on this Mac, kept with the reply and shown beside its model: tokens written and how fast
// (Ollama's own counts and times; a server's token count over the time its pieces came, none without a count), the
// wait until the first word of the answer (waiting for another chat, loading and thinking included) and the whole
// time; Ollama also how fast it read the prompt and how long loading took.
public struct LocalStats: Codable, Equatable {
    public var tokens: Int?
    public var perSecond: Double?
    public var firstText: TimeInterval?
    public var total: TimeInterval
    public var promptPerSecond: Double?
    public var load: TimeInterval?
    public init(tokens: Int?, perSecond: Double?, firstText: TimeInterval?, total: TimeInterval, promptPerSecond: Double? = nil, load: TimeInterval? = nil) {
        self.tokens = tokens; self.perSecond = perSecond; self.firstText = firstText; self.total = total
        self.promptPerSecond = promptPerSecond; self.load = load
    }
    // "24 tok/s · 첫 글자 1.8초": the line under a reply. The details (tooltip, iPhone) add tokens, total, prompt and load.
    public var line: String {
        var parts: [String] = []
        if let perSecond, perSecond > 0 { parts.append(String(format: "%.1f tok/s", perSecond)) }
        if let firstText { parts.append(L("첫 글자 ", "first word ") + Self.seconds(firstText)) }
        if parts.isEmpty { parts.append(L("전체 ", "total ") + Self.seconds(total)) }
        return parts.joined(separator: " · ")
    }
    public var details: String {
        var parts = [line]
        if let tokens { parts.append("\(tokens) token") }
        if firstText != nil || perSecond != nil { parts.append(L("전체 ", "total ") + Self.seconds(total)) }
        if let promptPerSecond, promptPerSecond > 0 { parts.append(L("입력 읽기 ", "prompt ") + String(format: "%.0f tok/s", promptPerSecond)) }
        if let load, load >= 0.1 { parts.append(L("로딩 ", "loading ") + Self.seconds(load)) }
        return parts.joined(separator: " · ")
    }
    static func seconds(_ value: TimeInterval) -> String {
        value < 10 ? String(format: L("%.1f초", "%.1f s"), value) : String(format: L("%.0f초", "%.0f s"), value)
    }
}

// Usage for the menu: no limit. A server that is off and has no start command asks to be started.
extension LocalServer {
    static func usage(_ account: Account, into result: inout AIUsage) {
        let address = account.server.flatMap(Self.address)
        result.detail = L("내 Mac · ", "This Mac · ") + (account.model ?? "") + " · " + (address ?? account.server ?? "")
        guard let address else {
            result.needsLogin = true
            result.note = L("이 Mac의 주소가 아니에요 (설정 → 계정)", "Not an address on this Mac (Settings → Accounts)")
            return
        }
        if models(address, timeout: 0.7) == nil {
            if account.serverCommand == nil {
                result.needsLogin = true
                result.note = L("서버가 꺼져 있어요. 직접 켜거나 시작 명령을 넣어 주세요", "The server is off. Start it, or add a start command")
                return
            }
            result.note = L("서버가 꺼져 있어요. 부르면 켜요", "The server is off; it starts when called")
        }
        result.fiveHour = UsageWindow(usedPercent: 0, resetsAt: nil)
        result.weekly = UsageWindow(usedPercent: 0, resetsAt: nil)
        result.checkedAt = Date()
    }
}

// Reads the server's `data:` lines: each carries the next piece of the answer (`delta.content`) or of its thinking
// (`delta.reasoning`, llama.cpp's `reasoning_content`); `[DONE]` ends it.
final class ServerStream: NSObject, URLSessionDataDelegate {
    let done = DispatchSemaphore(value: 0)
    private(set) var text = ""
    private(set) var error: String?
    private(set) var cutShort = false   // finish_reason "length"
    private var thought = LocalThinking.Clock()
    private var pending = Data()
    private var lastSent = Date.distantPast
    private let progress: ((AnswerProgress) -> Void)?
    private let started = Date()
    private var first: Date?, latest: Date?, shown: Date?   // first and last piece (thinking too), first word of the answer
    private var pieces = 0, counted: Int?   // streamed pieces; the server's own token count (usage), when it sends one

    init(progress: ((AnswerProgress) -> Void)?) { self.progress = progress }

    func speed(model: String) -> LocalServer.Speed? {
        guard let first, let latest else { return nil }
        let tokens = counted ?? pieces
        let span = latest.timeIntervalSince(first)
        return LocalServer.Speed(model: model, tokens: tokens, perSecond: span > 0 && tokens > 1 ? Double(tokens - 1) / span : 0,
                                 firstToken: first.timeIntervalSince(started), at: latest)
    }
    // This reply's LocalStats: a speed only from the server's own count (pieces are not tokens; mlx_lm sends one).
    func stats(since begun: Date, now: Date = Date()) -> LocalStats {
        var rate: Double?
        if let counted, counted > 1, let first, let latest, latest > first { rate = Double(counted - 1) / latest.timeIntervalSince(first) }
        return LocalStats(tokens: counted, perSecond: rate, firstText: shown.map { $0.timeIntervalSince(begun) }, total: now.timeIntervalSince(begun))
    }

    // The answer without its thinking: `<think>…</think>` blocks, an unfinished one, or everything before a lone
    // `</think>` (templates that open the block in the prompt).
    static func visible(_ text: String) -> String {
        var text = text
        if let close = text.range(of: "</think>"), !text[..<close.lowerBound].contains("<think>") { text = String(text[close.upperBound...]) }
        while let open = text.range(of: "<think>") {
            guard let close = text.range(of: "</think>", range: open.upperBound..<text.endIndex) else { text = String(text[..<open.lowerBound]); break }
            text.removeSubrange(open.lowerBound..<close.upperBound)
        }
        return text
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        pending.append(data)
        while let newline = pending.firstIndex(of: 0x0A) {
            let line = pending[pending.startIndex..<newline]
            pending.removeSubrange(pending.startIndex...newline)
            handle(line)
        }
    }

    private func handle(_ raw: Data) {
        var line = String(decoding: raw, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        if line.hasPrefix("data:") { line = String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces) }
        guard !line.isEmpty, line != "[DONE]", let json = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else { return }
        if let message = json["error"] as? String ?? (json["error"] as? [String: Any])?["message"] as? String { error = message; return }
        if let tokens = (json["usage"] as? [String: Any])?["completion_tokens"] as? Int { counted = tokens }
        guard let choice = (json["choices"] as? [[String: Any]])?.first else { return }
        if choice["finish_reason"] as? String == "length" { cutShort = true }
        let delta = choice["delta"] as? [String: Any] ?? choice["message"] as? [String: Any] ?? [:]
        if let piece = delta["content"] as? String {
            text += piece
            if shown == nil, !piece.isEmpty, !Self.visible(text).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { shown = Date() }
        }
        // Thinking apart (`reasoning`) or inline (`<think>` before any answer): only how long it has run is shown.
        let reasoning = (delta["reasoning"] as? String ?? delta["reasoning_content"] as? String)?.isEmpty == false
        if reasoning || text.contains("<think>"), Self.visible(text).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           let note = thought.tick() { progress?(.activity(note)) }
        if (delta["content"] as? String ?? delta["reasoning"] as? String ?? delta["reasoning_content"] as? String)?.isEmpty == false {
            let now = Date()
            if first == nil { first = now }
            latest = now
            pieces += 1
        }
        if choice["finish_reason"] is String || Date().timeIntervalSince(lastSent) > 0.08 {
            lastSent = Date()
            let shown = Self.visible(text).trimmingCharacters(in: .whitespacesAndNewlines)
            if !shown.isEmpty { progress?(.text(shown)) }
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if !pending.isEmpty { handle(pending); pending.removeAll() }
        if let error, (error as NSError).code != NSURLErrorCancelled, self.error == nil { self.error = error.localizedDescription }
        if let status = (task.response as? HTTPURLResponse)?.statusCode, status != 200, self.error == nil { self.error = "HTTP \(status)" }
        done.signal()
    }
}
