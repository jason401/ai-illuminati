import Foundation
import AIAccounts
import AILocalization

// MLX models on this Mac, or on two Macs joined by a Thunderbolt cable, through the official `mlx_lm server` (and
// `mlx.launch` for two). The app adds no server or proxy: `mlx_cluster.py` (app resources, Python standard library)
// installs and updates MLX, gets and deletes models, checks the link to the other Mac and starts and stops a run.
// Each MLX model is a local server entry (LocalServer.swift) whose start command runs that helper, so it starts when
// the model is asked and stops after the keep time, like every local server. Two Macs reach each other through the
// helper's `listen`, which the app keeps running while this Mac is paired or [Connect] is pressed (signed requests over
// the cable only; the other Mac's rank ends itself when the beats stop), or over ssh when the advanced settings name
// the other Mac. A killed app's run is cleaned at the next start.
public enum MLXCluster {
    public static let port = 8080
    public static let address = "http://127.0.0.1:\(port)"

    static var script: String? {
        let base = ProcessInfo.processInfo.environment["AI_ILLUMINATI_TEST_RESOURCES"].map { URL(fileURLWithPath: $0) } ?? Bundle.main.resourceURL
        return base.map { $0.appendingPathComponent("mlx_cluster.py").path }.flatMap { FileManager.default.fileExists(atPath: $0) ? $0 : nil }
    }
    // The helper's own place (venvs, settings, the running run) and the Hugging Face cache, both under the app's home.
    static var home: String { AccountStore.home + "/.ai-illuminati/mlx" }
    static var hub: String { AccountStore.home + "/.cache/huggingface/hub" }
    // The helper needs only Python 3.9 (macOS's own); MLX itself gets a newer one in its venv.
    static var python: String {
        ["/opt/homebrew/bin/python3", "/usr/local/bin/python3", "/usr/bin/python3"].first { FileManager.default.isExecutableFile(atPath: $0) } ?? "/usr/bin/python3"
    }
    // For the helper and for a start command that runs it (`"$AI_ILLUMINATI_PYTHON" "$AI_ILLUMINATI_MLX" serve …`).
    static var environment: [String: String] {
        var env = ["MLX_CLUSTER_HOME": home, "HF_HUB_CACHE": hub, "AI_ILLUMINATI_PYTHON": python, "AI_ILLUMINATI_LANG": L("ko", "en")]
        if let script { env["AI_ILLUMINATI_MLX"] = script }
        return env
    }

    // MARK: Entries

    // The "mlx" list of local_models.json: models checked to exist as MLX on Hugging Face, for one Mac or two.
    public struct Entry: Codable, Equatable {
        public let title: String
        public let repo: String
        public let sizeGB: Double
        public let pair: Bool                  // too big for one Mac: shared by two
        public let pipeline: Bool?             // two Macs split it by layers (else by tensors)
        public let revision: String?           // a Hugging Face commit, so both Macs get the same files
        public let measured: Bool?             // speed checked on these Macs
        let note: String?
        let noteKo: String?
        public var summary: String { L(noteKo ?? note ?? "", note ?? "") }
    }
    private struct CatalogFile: Codable { let mlx: [Entry]? }
    static func decodeCatalog(_ data: Data) -> [Entry]? {
        guard let list = (try? JSONDecoder().decode(CatalogFile.self, from: data))?.mlx, !list.isEmpty else { return nil }
        return list
    }
    public static var catalog: [Entry] {
        for url in [LocalModel.cachedCatalog, LocalModel.bundledCatalog].compactMap({ $0 }) {
            if let data = try? Data(contentsOf: url), let list = decodeCatalog(data) { return list }
        }
        return []
    }

    public static func isMLX(_ account: Account) -> Bool { account.serverCommand?.contains("$AI_ILLUMINATI_MLX") == true }
    public static func isPair(_ account: Account) -> Bool { isMLX(account) && account.serverCommand?.contains(" --pair") == true }
    // A model picked by hand starts with --push: as far as it fits physically, pushing other apps out (mlx_cluster.py
    // check_memory). Carried by that answer's own account, so no other answer's pick changes how it starts.
    static let pushFlag = " --push"
    static func pushed(_ account: Account) -> Account {
        guard isMLX(account), let command = account.serverCommand, !command.hasSuffix(pushFlag) else { return account }
        var account = account; account.serverCommand = command + pushFlag
        return account
    }
    static func isPushed(_ account: Account) -> Bool { isMLX(account) && account.serverCommand?.hasSuffix(pushFlag) == true }
    static func unpushed(_ command: String) -> String { command.hasSuffix(pushFlag) ? String(command.dropLast(pushFlag.count)) : command }

    // The start command of an MLX entry: the helper serves the model here, or on both Macs.
    public static func command(repo: String, pair: Bool, pipeline: Bool) -> String {
        let quoted = "'" + repo.replacingOccurrences(of: "'", with: "") + "'"
        return "exec \"$AI_ILLUMINATI_PYTHON\" \"$AI_ILLUMINATI_MLX\" serve --model \(quoted) --port \(port)" + (pair ? " --pair" + (pipeline ? " --pipeline" : "") : "")
    }
    public static func account(repo: String, title: String, pair: Bool, pipeline: Bool) -> Account {
        var account = LocalServer.account(title: title + (pair ? L(" · 두 대", " · two Macs") : ""), address: address, model: repo,
                                          command: command(repo: repo, pair: pair, pipeline: pipeline))
        if pair { account.id += "-pair" }
        return account
    }

    // MARK: Finding models on Hugging Face (the models window's search)

    // An mlx-community model that writes text (some read pictures too), most downloaded first. Speech, picture-making
    // and embedding models are left out: mlx_lm cannot chat with them. `gb` is a guess from the parameter counts.
    public struct Found: Equatable {
        public let repo: String
        public let gb: Double?
        public let downloads: Int
        public let vision: Bool
    }
    static let writes = ["text-generation", "image-text-to-text"]
    static func parseSearch(_ data: Data) -> [Found] {
        guard let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [] }
        return list.compactMap { item in
            guard let repo = item["id"] as? String, repo.contains("/"), let tag = item["pipeline_tag"] as? String, writes.contains(tag) else { return nil }
            let counts = ((item["safetensors"] as? [String: Any])?["parameters"] as? [String: Any])?.compactMapValues { ($0 as? NSNumber)?.doubleValue } ?? [:]
            return Found(repo: repo, gb: estimatedGB(repo: repo, parameters: counts), downloads: (item["downloads"] as? NSNumber)?.intValue ?? 0,
                         vision: tag == "image-text-to-text")
        }
    }
    // Hugging Face counts packed weights (U32) as the parameters they hold: the bits come from the name ("4bit",
    // "8bit", "mxfp4"; 4 when it says none) plus a 16-bit scale and bias per 64; the rest at their own width.
    static func estimatedGB(repo: String, parameters: [String: Double]) -> Double? {
        guard !parameters.isEmpty else { return nil }
        let name = repo.lowercased()
        let bits = name.range(of: #"\d+-?bit"#, options: .regularExpression).flatMap { Double(name[$0].filter(\.isNumber)) } ?? 4
        let width: [String: Double] = ["F32": 4, "BF16": 2, "F16": 2, "U8": 1, "I8": 1, "F8_E4M3": 1]
        let bytes = parameters.reduce(0.0) { sum, p in sum + p.value * (p.key == "U32" ? bits / 8 + 4.0 / 64 : width[p.key] ?? 2) }
        return (bytes / 1e8).rounded() / 10
    }
    // "owner/name" as Hugging Face allows it; no part starts with a dot, so the name cannot climb out of the API path.
    public static func validRepo(_ repo: String) -> Bool {
        repo.range(of: #"^[A-Za-z0-9_-][A-Za-z0-9._-]*/[A-Za-z0-9_-][A-Za-z0-9._-]*$"#, options: .regularExpression) != nil
    }

    // Up to 12 models matching the words, or nil when Hugging Face does not answer.
    public static func search(_ text: String, timeout: TimeInterval = 8) -> [Found]? {
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty, var parts = URLComponents(string: "https://huggingface.co/api/models") else { return [] }
        parts.queryItems = [("author", "mlx-community"), ("search", words), ("sort", "downloads"), ("limit", "40"),
                            ("expand[]", "pipeline_tag"), ("expand[]", "safetensors"), ("expand[]", "downloads")].map(URLQueryItem.init)
        guard let url = parts.url, let data = LocalModel.fetch(URLRequest(url: url), timeout: timeout) else { return nil }
        return Array(parseSearch(data).prefix(12))
    }

    // The download: every .safetensors file of the repo. nil when the name does not exist (or nothing answers).
    public static func downloadGB(_ repo: String, timeout: TimeInterval = 8) -> Double? {
        guard validRepo(repo), let url = URL(string: "https://huggingface.co/api/models/\(repo)/tree/main"),
              let data = LocalModel.fetch(URLRequest(url: url), timeout: timeout) else { return nil }
        return parseFiles(data)
    }
    static func parseFiles(_ data: Data) -> Double? {
        guard let files = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return nil }
        let bytes = files.filter { ($0["path"] as? String)?.hasSuffix(".safetensors") == true }.compactMap { ($0["size"] as? NSNumber)?.doubleValue }.reduce(0, +)
        return bytes > 0 ? bytes / 1e9 : nil
    }

    // MARK: State (the helper's JSON)

    public struct Venv: Codable, Equatable { public let name: String; public let mlx: String; public let mlxLm: String }
    public struct Memory: Codable, Equatable {
        public let totalGb: Double; public let availableGb: Double; public let gpuLimitGb: Double; public let swapUsedGb: Double
        public var pressure: Int? = nil   // kern.memorystatus_vm_pressure_level: 1 normal, 2 warn, 4 critical
        public var wiredGb: Double? = nil   // wired pages (nil: an older helper, judged by the old rule)
    }
    public struct Model: Codable, Equatable { public let repo: String; public let gb: Double; public let complete: Bool }
    public struct Running: Codable, Equatable { public let model: String; public let pair: Bool; public let since: Double }
    public struct Busy: Codable, Equatable { public let by: String?; public let model: String?; public let beatS: Double? }
    public struct Facts: Codable, Equatable {
        public let venvs: [Venv]
        public let memory: Memory?
        public let diskFreeGb: Double?
        public let models: [Model]
        public let busy: Busy?
        public let running: Running?
        public let python: String?
        public let hubOk: Bool?                // false: the external disk with the model folder is not connected
        public var stream: Int? = nil          // ≥ 1: takes (and sends) a two-Mac model's part over the cable (mlx_stream.py)
    }
    // Stages: 0 no cable, 1 cable in, 2 the other Mac found and answers over the cable, 3 it answers commands, 4 ready,
    // 5 two Macs running. `mode` "pair" (the app's own link) or "ssh" (the advanced settings); the rest is the pair's.
    public struct Link: Codable, Equatable {
        public let stage: Int
        public let cable: Bool
        public let ipSet: Bool
        public let rttMs: Double?
        public let ssh: Bool?
        public let peer: String?
        public let myIp: String?
        public let peerIp: String?
        public let common: String?
        public let why: String?
        public let remote: Facts?
        public var mode: String? = nil
        public var paired: Bool? = nil
        public var pairing: Double? = nil      // seconds of [Connect] left
        public var code: String? = nil         // the 4 digits both Macs show
        public var pairedSince: Double? = nil
        public var listening: Bool? = nil
        public var seenS: Double? = nil        // the other Mac's last hello, seconds ago
        public var found: String? = nil        // a Mac heard before pairing
        public var log: [String]? = nil
        public var badSig: Bool? = nil         // the other Mac's hello is signed with another key: pair again
    }
    public struct Status: Codable, Equatable { public let here: Facts; public let link: Link }

    static func decode<T: Decodable>(_ type: T.Type, _ object: [String: Any]) -> T? {
        guard let data = try? JSONSerialization.data(withJSONObject: object) else { return nil }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try? decoder.decode(type, from: data)
    }

    // MARK: Running the helper

    // Runs one command; every JSON line goes to `line`, the last one is returned with the helper's last message.
    @discardableResult
    static func run(_ args: [String], timeout: TimeInterval, cancellation: DebateCancellation? = nil,
                    line: (([String: Any]) -> Void)? = nil) -> (last: [String: Any]?, error: String?) {
        guard let script else { return (nil, L("MLX 도우미 파일이 앱에 없어요.", "The MLX helper is missing from the app.")) }
        let process = Process(), out = Pipe(), err = Pipe()
        process.executableURL = URL(fileURLWithPath: python)
        process.arguments = [script] + args + ["--json"]
        process.environment = ProcessInfo.processInfo.environment.merging(environment) { $1 }
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = out
        process.standardError = err
        var last: [String: Any]?
        var pending = Data()
        let lock = NSLock()
        out.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            lock.lock(); defer { lock.unlock() }
            pending.append(chunk)
            while let newline = pending.firstIndex(of: 0x0A) {
                let text = pending[pending.startIndex..<newline]
                pending.removeSubrange(pending.startIndex...newline)
                if let json = try? JSONSerialization.jsonObject(with: Data(text)) as? [String: Any] { last = json; line?(json) }
            }
        }
        var message = Data()
        err.fileHandleForReading.readabilityHandler = { handle in lock.lock(); message.append(handle.availableData); lock.unlock() }
        guard (try? process.run()) != nil else { return (nil, L("Python을 실행하지 못했어요.", "Could not run Python.")) }
        cancellation?.attach(process)
        let until = Date().addingTimeInterval(timeout)
        while process.isRunning {
            if Date() > until || cancellation?.isCancelled == true { process.terminate(); break }
            Thread.sleep(forTimeInterval: 0.05)
        }
        process.waitUntilExit()
        cancellation?.detach(process)
        out.fileHandleForReading.readabilityHandler = nil
        err.fileHandleForReading.readabilityHandler = nil
        lock.lock(); defer { lock.unlock() }
        pending.append((try? out.fileHandleForReading.readToEnd()) ?? Data())
        for text in pending.split(separator: 0x0A) {
            if let json = try? JSONSerialization.jsonObject(with: Data(text)) as? [String: Any] { last = json; line?(json) }
        }
        let said = String(decoding: message, as: UTF8.self).split(separator: "\n").last { $0.hasPrefix("MLX: ") }.map { String($0.dropFirst(5)) }
        return (last, (last?["error"] as? String) ?? (process.terminationStatus == 0 ? nil : said ?? L("MLX 도우미가 실패했어요.", "The MLX helper failed.")))
    }

    // This Mac and the link. `deep` also asks the other Mac over ssh (a few seconds); without it, only the cable
    // and a ping, cheap enough to poll every few seconds while the models window is open.
    // A quick check keeps what the last full one (`after`) learned from the other Mac while the cable still answers.
    public static func status(deep: Bool, after previous: Status? = nil) -> Status? {
        let result = run(["status"] + (deep ? ["--deep"] : []), timeout: deep ? 30 : 10)
        guard let fresh = result.last.flatMap({ decode(Status.self, $0) }) else { return nil }
        // A full look that no longer reaches the other Mac forgets what it had, so the menu shows no old numbers.
        if deep { peerLock.lock(); peerSeen = fresh.link.remote?.memory.map { (memory: $0, at: Date()) }; peerLock.unlock() }
        guard !deep, let old = previous?.link, old.remote != nil, old.ssh == true, fresh.link.stage == 2,
              old.mode == fresh.link.mode, old.paired == fresh.link.paired, fresh.link.badSig != true else { return fresh }
        var link = fresh.link
        let ready = old.common != nil && old.remote?.hubOk != false && fresh.here.hubOk != false
        link = Link(stage: ready ? 4 : 3, cable: link.cable, ipSet: link.ipSet, rttMs: link.rttMs, ssh: old.ssh, peer: link.peer,
                    myIp: link.myIp, peerIp: link.peerIp, common: old.common, why: old.why, remote: old.remote, mode: link.mode, paired: link.paired,
                    pairing: link.pairing, code: link.code, pairedSince: link.pairedSince, listening: link.listening, seenS: link.seenS,
                    found: link.found, log: link.log, badSig: link.badSig)
        return Status(here: fresh.here, link: link)
    }

    // The other Mac's memory as a full status last read it (the models window's, or the chat's model menu asking), for
    // the menu to say whether a two-Mac model fits there too. `refreshPeer` reads it again in the background when it is
    // older than a minute and this Mac is paired; `done` runs on the main thread when it changed (also when it is gone).
    // The minute counts from the last try, so an unplugged or sleeping Mac is not asked again on every hover.
    private static let peerLock = NSLock()
    private static var peerSeen: (memory: Memory, at: Date)?
    private static var peerAsking = false
    private static var peerTried: Date?
    public static var peerMemorySeen: (memory: Memory, at: Date)? { peerLock.lock(); defer { peerLock.unlock() }; return peerSeen }
    static func setPeerMemoryForTests(_ memory: Memory?) { peerLock.lock(); peerSeen = memory.map { ($0, Date()) }; peerLock.unlock() }
    public static func refreshPeer(done: @escaping () -> Void) {
        peerLock.lock()
        let due = hasPeer && !peerAsking && peerTried.map { Date().timeIntervalSince($0) > 60 } != false
        if due { peerAsking = true; peerTried = Date() }
        let had = peerSeen != nil
        peerLock.unlock()
        guard due else { return }
        DispatchQueue.global(qos: .utility).async {
            if status(deep: true) == nil { peerLock.lock(); peerSeen = nil; peerLock.unlock() }
            peerLock.lock(); peerAsking = false; let has = peerSeen != nil; peerLock.unlock()
            if has || had { DispatchQueue.main.async(execute: done) }
        }
    }

    // The two-Mac settings: the other Mac's ssh name (Tailscale) and both Thunderbolt IPs. Returns why not, or nil.
    public static func configure(peer: String, myIP: String, peerIP: String) -> String? {
        run(["config", "--peer", peer, "--my-ip", myIP, "--peer-ip", peerIP], timeout: 10).error
    }
    public static func settings() -> (peer: String, myIP: String, peerIP: String) {
        let saved = (try? Data(contentsOf: URL(fileURLWithPath: home + "/cluster.json"))).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: String] } ?? [:]
        return (saved["peer"] ?? "", saved["my_ip"] ?? "10.77.0.1", saved["peer_ip"] ?? "10.77.0.2")
    }
    // The other Mac's name for the menu: the ssh name when one is set, else the paired Mac's.
    public static var peerName: String {
        let ssh = settings().peer
        guard ssh.isEmpty else { return ssh }
        let pair = (try? Data(contentsOf: URL(fileURLWithPath: home + "/pair.json"))).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        return pair?["peer_name"] as? String ?? ""
    }

    // MARK: Pairing (the app's own link over the cable)

    static var hasPair: Bool { FileManager.default.fileExists(atPath: home + "/pair.json") }
    // Paired, or set up over ssh (cluster.json's peer): the helper reaches the other Mac either way (peer_target).
    static var hasPeer: Bool { hasPair || !settings().peer.isEmpty }
    private static let listenLock = NSLock()
    private static var listener: Process?
    private static var watching = false

    // Keeps the helper's `listen` running while this Mac is paired or pairing; it ends with the app (it watches its
    // parent), and a second one ends at once (a lock), so asking again is harmless. Checked every 15 s.
    static func keepListening() {
        listenLock.lock()
        defer { listenLock.unlock() }
        if listener?.isRunning != true, hasPair || FileManager.default.fileExists(atPath: home + "/pairing.json"), let script {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: python)
            process.arguments = [script, "listen", "--parent", String(ProcessInfo.processInfo.processIdentifier)]
            process.environment = ProcessInfo.processInfo.environment.merging(environment) { $1 }
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            if (try? process.run()) != nil { listener = process }
        }
        guard !watching else { return }
        watching = true
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 15) {
            listenLock.lock(); watching = false; listenLock.unlock()
            keepListening()
        }
    }

    // [Connect]: two minutes for the other Mac to press it too; the helpers make the shared key over the cable.
    public static func pair() -> String? {
        let failure = run(["pair", "--start", "--wait", "120"], timeout: 10).error
        if failure == nil { keepListening() }
        return failure
    }
    public static func cancelPair() { run(["pair", "--cancel"], timeout: 10) }
    // Forgets the other Mac here and, when it is there, there too.
    public static func unpair() {
        run(["unpair"], timeout: 15)
        peerLock.lock(); peerSeen = nil; peerTried = nil; peerLock.unlock()
    }
    // The other Mac's name while this Mac runs the rank 1 of its two-Mac model ("" when it has no name), else nil. A
    // busy.json left by a crash does not count: its watcher is gone (or, just prepared, it is older than two minutes).
    static var lentTo: String? {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: home + "/busy.json")),
              let info = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let live: Bool
        if let watch = (info["watch"] as? NSNumber)?.int32Value, watch > 0 { live = kill(watch, 0) == 0 || errno == EPERM }
        else { live = Date().timeIntervalSince1970 - ((info["since"] as? NSNumber)?.doubleValue ?? 0) < 120 }
        return live ? info["by"] as? String ?? "" : nil
    }
    // The lent Mac's [Clean Up Now]: ends the rank the other Mac started here and lets this Mac sleep again.
    public static func releaseHere() { run(["release", "--force"], timeout: 30) }

    // Newest MLX from PyPI on this Mac, and on the other Mac when ssh reaches it. `progress` gets short lines.
    // Returns the summary: what each Mac has now, or why not.
    public static func update(progress: @escaping (String) -> Void) -> (done: Bool, summary: String) {
        let result = run(["update"], timeout: 3600) { line in
            let side = line["side"] as? String == "peer" ? L("상대 Mac", "Other Mac") : L("이 Mac", "This Mac")
            switch line["step"] as? String {
            case "venv"?: progress(side + L(": 새 venv 만드는 중", ": making a new venv"))
            case "pip"?: progress(side + L(": MLX 받는 중 (1~3분)", ": downloading MLX (1–3 min)"))
            case "test"?: progress(side + L(": 자가 시험 중", ": self test"))
            default: break
            }
        }
        guard let last = result.last, last["here"] != nil || last["here_error"] != nil else { return (false, result.error ?? "") }
        var lines = [L("이 Mac: ", "This Mac: ") + ((last["here"] as? String).map(versionName) ?? (last["here_error"] as? String ?? ""))]
        if let peer = last["peer"] as? String { lines.append(L("상대 Mac: ", "Other Mac: ") + versionName(peer)) }
        if let why = last["peer_error"] as? String { lines.append(L("상대 Mac: ", "Other Mac: ") + why) }
        return (last["here"] is String, lines.joined(separator: "\n"))
    }
    // "venv-0.32.5-0.32.2" → "MLX 0.32.5 · mlx-lm 0.32.2"
    public static func versionName(_ venv: String) -> String {
        let parts = venv.split(separator: "-").dropFirst()
        return parts.count == 2 ? "MLX \(parts.first!) · mlx-lm \(parts.last!)" : venv
    }

    // Gets a model with the official `hf download` (on both Macs for a two-Mac model). `progress` gets the side
    // ("here"/"peer") and the fraction. Returns nil when done, else why not.
    public static func pull(_ repo: String, revision: String?, pair: Bool, cancellation: DebateCancellation,
                            progress: @escaping (_ peer: Bool, _ fraction: Double?) -> Void) -> String? {
        var args = ["pull", repo]
        if let revision, !revision.isEmpty { args += ["--revision", revision] }
        if pair { args.append("--pair") }
        let result = run(args, timeout: 86400, cancellation: cancellation) { line in
            guard let bytes = (line["bytes"] as? NSNumber)?.doubleValue, let total = (line["total"] as? NSNumber)?.doubleValue, total > 0 else { return }
            progress(line["side"] as? String == "peer", min(1, bytes / total))
        }
        if cancellation.isCancelled { return "Cancelled" }
        if let why = result.last?["here_error"] as? String { return why }
        if let why = result.last?["peer_error"] as? String { return L("이 Mac에는 받았지만 상대 Mac은 실패: ", "On this Mac, but the other Mac failed: ") + why }
        return result.last?["here"] as? String == "ok" ? nil : result.error ?? L("받지 못했어요.", "Could not download.")
    }

    // Deletes a model's files (on both Macs for a two-Mac model) with the official `hf cache rm`.
    public static func remove(_ repo: String, pair: Bool) -> String? {
        let result = run(["rm", repo] + (pair ? ["--pair"] : []), timeout: 120)
        return result.last?["here_error"] as? String ?? result.last?["peer_error"] as? String ?? result.error
    }

    // Deletes an old engine folder (venv-*, eye-venv-*); the helper keeps the newest of each kind and one a server runs from.
    public static func removeVenv(_ name: String) -> String? {
        let result = run(["venv-remove", name], timeout: 120)
        return result.last?["here_error"] as? String ?? result.error
    }

    // Ends the run on both Macs and frees their memory (before the cable is pulled, Unload). `wait` (quitting): asks
    // the run to end and waits that many seconds at most; the helper finishes on its own, the next start does the rest.
    public static func stop(wait: TimeInterval? = nil) {
        guard FileManager.default.fileExists(atPath: home + "/run.json") || FileManager.default.fileExists(atPath: home + "/pending.json") else { return }
        if let wait { run(["stop", "--wait", String(wait)], timeout: wait + 5) } else { run(["stop"], timeout: 90) }
    }

    // The other Mac's memory while two Macs run a model: used (as Activity Monitor counts it), the model's part (the
    // rank processes' footprint) and memory pressure, over ssh. nil when the other Mac does not answer.
    private struct PeerUsage: Codable { let totalGb: Double; let usedGb: Double; let modelGb: Double; let swapUsedGb: Double; let pressure: Int }
    static func peerMemory() -> LocalGauge.Memory? {
        guard let last = run(["peer-usage"], timeout: 20).last, let usage = decode(PeerUsage.self, last) else { return nil }
        return LocalGauge.memory(totalGB: usage.totalGb, usedGB: usage.usedGb, modelGB: usage.modelGb, swapGB: usage.swapUsedGb, pressure: usage.pressure)
    }

    // At app start: a run left by a killed app is ended on both Macs, and a paired Mac starts listening. Nothing to do
    // (no helper started) otherwise.
    public static func cleanup() {
        keepListening()
        guard FileManager.default.fileExists(atPath: home + "/run.json") || FileManager.default.fileExists(atPath: home + "/pending.json")
                || FileManager.default.fileExists(atPath: home + "/busy.json") else { return }
        run(["cleanup"], timeout: 90)
    }
}
