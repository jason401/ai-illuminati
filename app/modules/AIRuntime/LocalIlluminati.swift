import Foundation
import Metal
import AIAccounts
import AILocalization

// Every model on this Mac (Ollama, MLX, other local servers) as one AI, "Illuminati", beside Claude, ChatGPT and Gemini
// (docs/ILLUMINATI_PLAN.md). The account list has one entry, `account`; its models are kept here, in
// illuminati_models.json. Settings (web, terminal, hands, thinking, picked automatically) are that entry's, read by its id;
// one answer's model comes in as a "resolved" account: the same id with the model's name, server and command. The model
// is the chat's or Settings' pick, else the one this chat used before (pins), else picked by memory (choose).
public enum Illuminati {
    public static let id = "illuminati-ai"   // not "illuminati": the app's MCP server and AI Face already use that name
    public static let name = "Illuminati"
    public static var account: Account { Account(id: id, provider: .ollama, name: name) }
    public static func isIt(_ account: Account) -> Bool { account.id == id }

    // One model. `id` is the old account's ("ollama-local", "ollama:qwen3:8b", "server-…-8080", "…-pair"), so old chats
    // and server logs keep it. Measured values fill in as it answers.
    public struct Spec: Codable, Equatable {
        public var id: String
        public var model: String
        public var title: String
        public var server: String?
        public var serverCommand: String?
        var sizeGB: Double?             // the download
        var vision: Bool?               // reads pictures (unknown: no)
        var tools: Bool?                // takes tools (unknown: yes; one without falls back to a single reply)
        var memoryGB: Double?           // the most it took in memory while answering, measured
        var speeds: [Double]?           // the last few answers' tok/s
        init(id: String, model: String, title: String, server: String? = nil, serverCommand: String? = nil, sizeGB: Double? = nil,
             vision: Bool? = nil, tools: Bool? = nil) {
            self.id = id; self.model = model; self.title = title; self.server = server; self.serverCommand = serverCommand
            self.sizeGB = sizeGB; self.vision = vision; self.tools = tools
        }
        var isPair: Bool { MLXCluster.isPair(Illuminati.resolved(self)) }
        var engine: String { LocalModel.engine(Illuminati.resolved(self)) }
        var speed: Double? { speeds.flatMap { $0.isEmpty ? nil : $0.reduce(0, +) / Double($0.count) } }
    }

    // An entry of the old list (one account per model) → its model.
    public static func spec(_ account: Account) -> Spec {
        let variant = LocalModel.variant(account)
        let title = account.server == nil && account.model == nil ? variant.title : LocalModel.shortName(account)
        let entry = LocalModel.catalog.first { LocalModel.same($0.name, variant.model) }
        return Spec(id: account.id, model: variant.model, title: title, server: account.server, serverCommand: account.serverCommand,
                    sizeGB: entry?.sizeGB, vision: entry?.vision)
    }
    // One answer's account: Illuminati's id and name (so its settings apply), the model's name, server and command; a
    // model picked by hand (the chat's or Settings' pick) with an MLX command gets --push (MLXCluster.pushed).
    static func resolved(_ spec: Spec) -> Account {
        Account(id: id, provider: .ollama, name: name, model: spec.model, server: spec.server, serverCommand: spec.serverCommand)
    }
    // Illuminati with no model picked yet (what the account list and the chats hold).
    static func unresolved(_ account: Account) -> Bool { isIt(account) && account.model == nil && account.server == nil }
    // The model a resolved account runs.
    static func spec(of account: Account) -> Spec? {
        guard isIt(account), let model = account.model else { return nil }
        let command = account.serverCommand.map(MLXCluster.unpushed)   // a hand pick's start command carries --push
        return models.first { $0.model == model && $0.server == account.server && $0.serverCommand == command }
            ?? models.first { $0.model == model && $0.server == account.server }
    }

    // An id saved before Illuminati (an old local model account's) → Illuminati's; any other id stays.
    public static func alias(_ id: String) -> String { isOld(id) ? Self.id : id }
    public static func isOld(_ id: String) -> Bool {
        id == "ollama-local" || id == "ollama-12b" || id.hasPrefix("ollama:") || id.hasPrefix("server-") || models.contains { $0.id == id }
    }
    // Ids → aliased, without repeats (two old models in one list become one Illuminati).
    public static func alias(_ ids: [String]) -> [String] {
        var seen = Set<String>()
        return ids.map(alias).filter { seen.insert($0).inserted }
    }

    // MARK: The models (illuminati_models.json)

    static var file: URL { URL(fileURLWithPath: AccountStore.supportDir + "/illuminati_models.json") }
    private static let lock = NSLock()
    private static var cached: [Spec]?
    private struct File: Codable { var version = 1; var models: [Spec] }
    public static var models: [Spec] {
        lock.lock(); defer { lock.unlock() }
        if let cached { return cached }
        let list = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(File.self, from: $0).models } ?? []
        cached = list
        return list
    }
    @discardableResult
    static func save(_ list: [Spec]) -> Bool {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(File(models: list)) else { return false }
        try? FileManager.default.createDirectory(atPath: AccountStore.supportDir, withIntermediateDirectories: true)
        lock.lock(); defer { lock.unlock() }
        do { try data.write(to: file, options: .atomic) } catch { return false }
        cached = list
        NotificationCenter.default.post(name: changed, object: nil)
        return true
    }
    static let changed = Notification.Name("IlluminatiModelsChanged")
    // Tests: forget the list read from disk.
    static func reload() { lock.lock(); cached = nil; lock.unlock() }

    // Adds a model, or replaces the one with its id (measured values kept). False when the file could not be written.
    @discardableResult
    public static func add(_ spec: Spec) -> Bool {
        var list = models
        if let at = list.firstIndex(where: { $0.id == spec.id }) {
            var kept = spec
            kept.memoryGB = list[at].memoryGB; kept.speeds = list[at].speeds
            kept.vision = spec.vision ?? list[at].vision; kept.tools = spec.tools ?? list[at].tools; kept.sizeGB = spec.sizeGB ?? list[at].sizeGB
            list[at] = kept
        } else { list.append(spec) }
        return save(list)
    }
    @discardableResult
    public static func remove(_ specID: String) -> Bool {
        var picks = defaults.dictionary(forKey: pinsKey) as? [String: String] ?? [:]
        picks = picks.filter { !$0.value.hasPrefix(specID + "|") }
        defaults.set(picks, forKey: pinsKey)
        if defaultModel == specID { defaultModel = nil }
        return save(models.filter { $0.id != specID })
    }
    static func update(_ specID: String, _ change: (inout Spec) -> Void) {
        var list = models
        guard let at = list.firstIndex(where: { $0.id == specID }) else { return }
        let before = list[at]
        change(&list[at])
        if list[at] != before { save(list) }
    }
    public static func spec(id specID: String) -> Spec? { models.first { $0.id == specID } }
    // A pick by id, name or title ("qwen3:8b", "Qwen3 8B").
    static func spec(named text: String) -> Spec? {
        let lower = text.lowercased()
        return models.first { $0.id == text } ?? models.first { LocalModel.same($0.model, text) || $0.title.lowercased() == lower }
    }

    // MARK: Picks

    static var defaults: UserDefaults { .app }
    // Settings by AI → Illuminati's model: a model id, nil = Auto.
    static let defaultKey = "illuminatiModel"
    public static var defaultModel: String? {
        get { (defaults.string(forKey: defaultKey)).flatMap { spec(id: $0) == nil ? nil : $0 } }
        set { defaults.set(newValue, forKey: defaultKey) }
    }
    // The model each chat (or TODO) runs on once picked: [room: "spec id|time"]. On this Mac only (a chat synced to
    // another Mac picks from that Mac's models). The oldest go past `keptPins`.
    static let pinsKey = "illuminatiPins", keptPins = 400
    public static func pin(_ room: String) -> String? {
        (defaults.dictionary(forKey: pinsKey) as? [String: String])?[room].flatMap { $0.split(separator: "|").first.map(String.init) }
    }
    public static func setPin(_ room: String, _ specID: String?) {
        var picks = defaults.dictionary(forKey: pinsKey) as? [String: String] ?? [:]
        picks[room] = specID.map { "\($0)|\(Int(Date().timeIntervalSince1970))" }
        if picks.count > keptPins {
            func time(_ value: String) -> Int { Int(value.split(separator: "|").last ?? "") ?? 0 }
            for old in picks.sorted(by: { time($0.value) < time($1.value) }).prefix(picks.count - keptPins) { picks[old.key] = nil }
        }
        defaults.set(picks, forKey: pinsKey)
    }

    // MARK: Picking by memory

    // What one answer needs. `context`: the conversation it sends (LocalModel.budget, or the hands loop's).
    public struct Need: Equatable {
        var pictures = false, tools = false, quick = false
        var context: Int? = nil
        public init(pictures: Bool = false, tools: Bool = false, quick: Bool = false, context: Int? = nil) {
            self.pictures = pictures; self.tools = tools; self.quick = quick; self.context = context
        }
    }
    // The Mac now, in GB. `freeable`: what the app may unload (an Ollama model, a server it started); a server started
    // by hand is not, so it stays in `used`. `swapGrowing`: swap rose since the last look.
    struct Room: Equatable {
        var total: Double, used: Double, freeable: Double
        var pressure: LocalGauge.Pressure = .normal
        var swapGrowing = false
        var loaded: String? = nil   // the model in memory (spec id)
        var ready: Double? = nil    // free, inactive and purgeable pages: what the MLX helper counts (nil: not read)
        var wired: Double? = nil    // iogpu.wired_limit_mb in GB, when someone set it (nil: macOS's own limit)
        var metal: Double? = nil    // Metal's recommendedMaxWorkingSetSize in GB (nil: not read)
        var held: Double? = nil     // wired pages in GB: what no app can push out (nil: not read)
        init(total: Double, used: Double, freeable: Double, pressure: LocalGauge.Pressure = .normal, swapGrowing: Bool = false, loaded: String? = nil,
             ready: Double? = nil, wired: Double? = nil, metal: Double? = nil, held: Double? = nil) {
            self.total = total; self.used = used; self.freeable = freeable; self.pressure = pressure; self.swapGrowing = swapGrowing; self.loaded = loaded
            self.ready = ready; self.wired = wired; self.metal = metal; self.held = held
        }
        // The MLX helper's GPU limit (mlx_cluster.py memory): iogpu.wired_limit_mb when set, else what Metal recommends,
        // else two thirds up to 36 GB and three quarters above; less 0.5 GB as check_memory takes it.
        var mlxLimit: Double { (wired ?? metal ?? total * (total <= 36 ? 0.67 : 0.75)) - 0.5 }
        // What a model picked by hand may take with other apps pushed out (mlx_cluster.py physical_gb): all but wired
        // memory (the app's own model's goes when it unloads) and the floor for macOS.
        var physical: Double? { held.map { total - max(0, $0 - freeable) - Illuminati.floorGB } }
        // What a model may take: what is free once the app's model is out, less a margin for the Mac, and no more than
        // the GPU may use (macOS gives it about two thirds to three quarters, LocalModel.fit).
        var available: Double { min(total * 0.75, total - (used - freeable) - Room.margin) }
        // What the MLX helper lets a model take (mlx_cluster.py memory, check_memory): it unloads Ollama, then counts all
        // that is not in use (the file cache too, as `available`), within a GPU limit of two thirds up to 36 GB. The pick
        // here keeps the margin (1 GB of it may go while pressure is normal and swap is steady), so the app's own pick
        // fits without other apps; the helper itself pushes up to 1 GB further into them for whatever model starts (one
        // picked by hand, or the app's pick when memory shrank before it started or nothing fits and the smallest goes).
        var availableMLX: Double {
            let limit = mlxLimit
            let free = max(ready.map { $0 + freeable } ?? 0, total - (used - freeable))
            return min(limit, free - (pressure == .normal && !swapGrowing ? Room.margin - 1 : Room.margin))
        }
        func available(for spec: Spec) -> Double { MLXCluster.isMLX(Illuminati.resolved(spec)) ? availableMLX : available }
        static let margin = 1.5
    }
    static let slow = 8.0   // tok/s: a model measured slower than this counts one size down

    static func weightGB(_ spec: Spec) -> Double {
        if let gb = spec.sizeGB, gb > 0 { return gb }
        if let entry = LocalModel.catalog.first(where: { LocalModel.same($0.name, spec.model) }) { return entry.sizeGB }
        if let gb = MLXCluster.catalog.first(where: { $0.repo == spec.model })?.sizeGB { return gb }
        if let billions = LocalModel.billions(inName: spec.model) { return billions * 0.6 + 0.3 }
        return 4
    }
    // Memory while answering: the weights plus the conversation's KV cache (rough: a model reserves it when it loads, and
    // newer models with grouped or windowed attention keep far less than older ones). A measured value wins.
    static func needGB(_ spec: Spec, context: Int) -> Double {
        let weight = weightGB(spec)
        let estimate = weight * 1.1 + Double(context) / 32768 * min(3, max(0.3, weight * 0.35))
        return spec.memoryGB.map { max($0, weight) } ?? estimate
    }
    static func tier(_ spec: Spec) -> LocalModel.Tier { LocalModel.tier(resolved(spec), probe: false) }
    // The conversation an answer sends: the hands loop's, else its size's (LocalTuning).
    static func context(_ spec: Spec, need: Need) -> Int {
        need.context ?? (need.tools ? LocalHands.contextTokens : (tier(spec) == .large ? LocalModel.fullContext : LocalModel.budget(tier(spec)).context))
    }

    // The model for one answer, or nil when none fits now. Biggest size that fits (a model in memory first among the same
    // size, then the faster one); one size down under memory pressure, when swap grows or when a model is measured slow.
    // Quick work (sorting, titles) takes the model in memory, else the smallest. Two-Mac models start only by name.
    static func choose(_ specs: [Spec], need: Need, room: Room) -> Spec? {
        var pool = specs.filter { !$0.isPair }
        if need.pictures, pool.contains(where: { $0.vision == true }) { pool = pool.filter { $0.vision == true } }
        var fits = pool.filter { needGB($0, context: context($0, need: need)) <= room.available(for: $0) + ($0.id == room.loaded ? 0.5 : 0) }
        // One that takes no tools answers without them (one reply) only when no other fits.
        if need.tools, fits.contains(where: { $0.tools != false }) { fits = fits.filter { $0.tools != false } }
        guard !fits.isEmpty else { return nil }
        if need.quick { return fits.first { $0.id == room.loaded } ?? fits.min { weightGB($0) < weightGB($1) } }
        func rank(_ spec: Spec) -> Int {
            let size = [LocalModel.Tier.small: 0, .medium: 1, .large: 2][tier(spec)] ?? 0
            return spec.speed.map { $0 < slow } == true ? max(0, size - 1) : size
        }
        var top = fits.map(rank).max() ?? 0
        if room.pressure != .normal || room.swapGrowing, fits.contains(where: { rank($0) < top }) { top = fits.filter { rank($0) < top }.map(rank).max() ?? top }
        let best = fits.filter { rank($0) == top }
        return best.first { $0.id == room.loaded } ?? best.max { ($0.speed ?? 0, -weightGB($0)) < ($1.speed ?? 0, -weightGB($1)) }
    }
    // The smallest model that is not two-Mac: what answers when none fits but the user asked Illuminati itself.
    static func smallest(_ specs: [Spec], need: Need) -> Spec? {
        let pool = specs.filter { !$0.isPair }
        let seeing = need.pictures ? pool.filter { $0.vision == true } : []
        return (seeing.isEmpty ? pool : seeing).min { weightGB($0) < weightGB($1) }
    }

    // The Mac now. `full`: also asks Ollama what is loaded (a background thread); otherwise the last reading of the menu's
    // watch (LocalWatch) is used, so the main thread never waits.
    private static var lastSwap: Int64 = 0
    private static var lastLoaded: LocalModel.Loaded?
    static var roomForTests: Room?   // tests: the Mac's memory as they set it
    static func room(full: Bool = true, look: Bool = true) -> Room {
        if let roomForTests { return roomForTests }
        let loaded: LocalModel.Loaded?
        if full { loaded = LocalModel.loaded() } else if Thread.isMainThread { loaded = LocalWatch.shared.loaded }
        else { lock.lock(); loaded = lastLoaded; lock.unlock() }
        lock.lock(); lastLoaded = loaded; lock.unlock()
        let memory = LocalGauge.memory(model: loaded?.bytes ?? 0)
        let gb = 1_073_741_824.0
        // `look` false (the model menu): reads without moving the mark that swap growth is measured from.
        lock.lock(); let growing = lastSwap > 0 && memory.swap > lastSwap + 256 << 20; if look { lastSwap = memory.swap }; lock.unlock()
        // A server started by hand (`account` nil on a server) is not the app's to unload.
        let freeable = loaded.map { !$0.server || $0.account != nil } == true ? Double(memory.model) / gb : 0
        let specID = loaded.flatMap { loaded in models.first { loaded.isFor(resolved($0)) }?.id }
        return Room(total: Double(memory.total) / gb, used: Double(memory.used) / gb, freeable: freeable, pressure: memory.pressure,
                    swapGrowing: growing, loaded: specID, ready: LocalGauge.ready().map { Double($0) / gb }, wired: wiredLimit(),
                    metal: metalLimit, held: LocalGauge.wired().map { Double($0) / gb })
    }
    // What Metal lets the GPU keep (the 2/3 estimate was 1.7 GB under it on an 18 GB Mac); read once.
    private static let metalLimit: Double? = MTLCreateSystemDefaultDevice().map { Double($0.recommendedMaxWorkingSetSize) / 1_073_741_824 }
    private static func wiredLimit() -> Double? {
        var mb: Int64 = 0, size = MemoryLayout<Int64>.size   // an int32 fills the low half
        guard sysctlbyname("iogpu.wired_limit_mb", &mb, &size, nil, 0) == 0, mb > 0 else { return nil }
        return Double(mb) / 1024
    }

    // MARK: The model menu: what each model needs and whether it fits now

    // As a model picked by hand is judged when it starts: the MLX helper (check_memory --push) wants its weights and
    // KV_GB; with the 1.5 GB spare it just fits, else it pushes other apps out as far as it fits physically (all but
    // wired memory and the floor for macOS), unless memory pressure is critical. A two-Mac model wants half the weights
    // and KV_GB on each Mac. A Mac whose helper does not report wired memory (older) is judged as before: 2.5 GB into
    // other apps while pressure is normal (1 GB when swap grows). Ollama's need is the pick's estimate (needGB), with the
    // margin; without it while pressure is normal, close to the edge. The GPU limit never bends. A rough guide read
    // before the answer: the start itself reads memory again. `tight`: how many GB of other apps go (0: unknown).
    public enum Fit: Equatable { case fits, tight(Double), short(Double), overLimit, unknown }
    public struct Check: Equatable {
        public let need: Double      // GB; a two-Mac model's: each Mac's
        public let fit: Fit          // the worse of the two Macs for a two-Mac model
        public let here: Fit, peer: Fit?
        public let loaded: Bool      // in memory now
        public var mlx = false, pair = false
    }
    public struct Free: Equatable { public let free: Double; public let limit: Double }
    static let mlxKV = 1.0       // mlx_cluster.py KV_GB
    static let pushGB = 2.5      // mlx_cluster.py push_gb(): RESERVE_GB + OTHERS_GB
    static let edgeGB = 1.0      // edge_gb()
    static let floorGB = 2.0     // mlx_cluster.py FLOOR_GB (the other Mac keeps one more)
    // This Mac: what is not in use once the app's model is out, and the GPU limit (MLX's two thirds, Ollama's three quarters).
    static func free(_ room: Room, mlx: Bool) -> Free {
        let free = mlx ? max(room.ready.map { $0 + room.freeable } ?? 0, room.total - (room.used - room.freeable)) : room.total - (room.used - room.freeable)
        return Free(free: max(0, free), limit: mlx ? room.mlxLimit : room.total * 0.75)
    }
    static func mlxFit(need: Double, free: Double, limit: Double, pressure: LocalGauge.Pressure, swapGrowing: Bool, physical: Double?) -> Fit {
        if need > limit { return .overLimit }
        let short = need + Room.margin - free
        if short <= 0 { return .fits }
        if let physical {
            if pressure == .critical { return .short(short) }
            return need <= physical ? .tight(short) : .short(need - physical)
        }
        let pressed = pressure != .normal
        if !pressed, short <= (swapGrowing ? edgeGB : pushGB) { return .tight(short) }
        return .short(short - (pressed ? 0 : swapGrowing ? edgeGB : pushGB))
    }
    static func check(_ spec: Spec, room: Room, peer: MLXCluster.Memory?) -> Check {
        var check = judge(spec, room: room, peer: peer)
        check.mlx = MLXCluster.isMLX(resolved(spec)); check.pair = spec.isPair
        return check
    }
    private static func judge(_ spec: Spec, room: Room, peer: MLXCluster.Memory?) -> Check {
        let loaded = spec.id == room.loaded
        let pressed = room.pressure != .normal
        guard MLXCluster.isMLX(resolved(spec)) else {
            let need = needGB(spec, context: context(spec, need: Need())), mac = free(room, mlx: false)
            let fit: Fit = loaded ? .fits : need > mac.limit ? .overLimit : need + Room.margin <= mac.free ? .fits
                : !pressed && need <= mac.free ? .tight(need + Room.margin - mac.free) : .short(need - mac.free + (pressed ? Room.margin : 0))
            return Check(need: need, fit: fit, here: fit, peer: nil, loaded: loaded)
        }
        let need = weightGB(spec) / (spec.isPair ? 2 : 1) + mlxKV, mac = free(room, mlx: true)
        let here: Fit = loaded ? .fits : mlxFit(need: need, free: mac.free, limit: mac.limit, pressure: room.pressure, swapGrowing: room.swapGrowing,
                                                physical: room.physical)
        guard spec.isPair else { return Check(need: need, fit: here, here: here, peer: nil, loaded: loaded) }
        // The other Mac keeps 1 GB more for its own work (prep's floor).
        let there: Fit = loaded ? .fits : peer.map { mac in
            let level = mac.pressure ?? 1
            return mlxFit(need: need, free: mac.availableGb, limit: mac.gpuLimitGb - 0.5, pressure: level >= 4 ? .critical : level >= 2 ? .warn : .normal,
                          swapGrowing: false, physical: mac.wiredGb.map { mac.totalGb - $0 - floorGB - 1 })
        } ?? .unknown
        // The worse Mac counts; of two short ones, the one further short; of two that push, the one pushing more.
        func rank(_ fit: Fit) -> Double {
            switch fit {
            case .fits: return 0; case .tight(let by): return 1 + min(by, 50) / 100; case .unknown: return 2
            case .short(let by): return 3 + by; case .overLimit: return .infinity
            }
        }
        return Check(need: need, fit: rank(there) > rank(here) ? there : here, here: here, peer: there, loaded: loaded)
    }
    // Every model's check, and this Mac's free memory for MLX and for Ollama, read once (the menu's main thread: no waiting).
    public static func checks() -> (checks: [String: Check], mlx: Free, ollama: Free, pressure: LocalGauge.Pressure) {
        let now = room(full: false, look: false), peer = MLXCluster.peerMemorySeen?.memory
        var all: [String: Check] = [:]
        for spec in models { all[spec.id] = check(spec, room: now, peer: peer) }
        return (all, free(now, mlx: true), free(now, mlx: false), now.pressure)
    }
    // A one-Mac model's two-Mac twin (the same repo, "· two Macs"), while this Mac is paired: what answers first when it
    // does not fit here.
    public static func twin(_ spec: Spec) -> Spec? {
        guard !spec.isPair, MLXCluster.isMLX(resolved(spec)), MLXCluster.hasPeer else { return nil }
        return models.first { $0.isPair && $0.model == spec.model }
    }

    // A model that could not start (no memory for it, or its server stopped while starting) sits out for a few minutes:
    // the answer goes on with another model instead of failing, and the next answers do not try it again at once.
    static let benchTime: TimeInterval = 300
    private static var benched: [String: Date] = [:]
    static func bench(_ specID: String, now: Date = Date()) { lock.lock(); benched[specID] = now; lock.unlock() }
    static func isBenched(_ specID: String, now: Date = Date()) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return benched[specID].map { now.timeIntervalSince($0) < benchTime } == true
    }
    static func unbenchForTests() { lock.lock(); benched = [:]; lock.unlock() }
    // Why a failed answer never got its model running: .memory (the MLX helper or Ollama refused it), .start (its
    // server stopped or never answered while starting, or its command did not run), .stall (it started but its
    // generation died on the first answer, LocalServer.stallReason); nil for any other failure (an answer that timed
    // out, a broken reply).
    enum StartFailure { case memory, start, stall }
    static func startFailure(_ why: String) -> StartFailure? {
        let lower = why.lowercased()
        if ["not enough memory", "메모리가 모자라요", "over the gpu limit", "gpu 한도", "requires more system memory", "out of memory",
            "insufficient memory"].contains(where: lower.contains) { return .memory }
        if ["the local server stopped while starting", "로컬 서버가 시작하다 멈췄어요", "could not run the start command",
            "시작 명령을 실행하지 못했어요", "the local server did not start in time", "로컬 서버가 제때 켜지지 않았어요"].contains(where: lower.contains) { return .start }
        if ["(gpu timeout)", "mlx stopped while answering", "mlx가 답을 만들다 멈췄어요", "the mlx server stopped while answering",
            "mlx 서버가 답을 만들다 멈췄어요"].contains(where: lower.contains) { return .stall }
        return nil
    }
    // The line over an answer another model gave instead, with the refusal's own line (the MLX helper's numbers), so a
    // shortfall can be checked instead of guessed.
    static func movedNote(_ from: Spec, _ to: Spec, _ why: StartFailure, reason: String = "") -> String {
        let line = reason.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            .first { startFailure($0) == why }.map { " " + $0.replacingOccurrences(of: "MLX: ", with: "") } ?? ""
        if why == .memory, to.isPair, to.model == from.model {
            return L("(이 Mac 메모리가 모자라 \(from.title) 모델을 두 대로 나눠 돌렸어요.\(line))", "(\(from.title) did not fit in this Mac's memory, so it ran on two Macs.\(line))")
        }
        if why == .stall {
            return L("(\(from.title) 모델이 답을 만들다 멈춰 \(to.title) 모델이 답했어요.\(line))", "(\(from.title) stopped while answering, so \(to.title) answered.\(line))")
        }
        return why == .memory
            ? L("(메모리가 모자라 \(from.title) 모델 대신 \(to.title) 모델이 답했어요.\(line))", "(\(from.title) did not fit in memory, so \(to.title) answered.\(line))")
            : L("(\(from.title) 모델이 켜지지 않아 \(to.title) 모델이 답했어요.)", "(\(from.title) did not start, so \(to.title) answered.)")
    }

    // Can Illuminati take work the app hands out by itself (auto answers, meetings, ask_ai): on, with a model that fits now
    // and is not small. A small model (about 4B) answers a chat only when asked by name or when every cloud AI is out
    // (Discussion.lastResort), as other apps do: OpenClaw leaves models with a short window out of its automatic pick, and
    // Open WebUI, Aider and Apple give small models titles, summaries and search words, not the chat.
    public static func ready(_ need: Need = Need()) -> Bool {
        guard LocalModel.enabled else { return false }
        let pick = defaultModel.flatMap(spec(id:)).flatMap { isBenched($0.id) ? nil : $0 }
        let pool = pick.map { [$0] } ?? models.filter { !isBenched($0.id) }
        return choose(pool, need: need, room: room(full: false)).map { tier($0) != .small } == true
    }

    // The model to answer with, as a resolved account (any other account comes back as it is). `picked`: the chat's or
    // the caller's pick (a model id or name); `room`: the chat or TODO whose model stays. A pick or pin that no longer
    // exists, cannot read the attached pictures, or no longer fits is picked again. When nothing fits the smallest
    // answers (`squeezed` true: the reply says so). A model that just could not start (bench) is passed over until every
    // model has failed, Settings' default too; one picked by hand for this chat is tried again each answer (the user asked
    // for it, and the MLX helper makes room for it), and only the answer it fails in goes to another.
    public static func resolve(_ account: Account, room key: String? = nil, picked: String? = nil,
                               need: Need = Need()) -> (account: Account, spec: Spec?, squeezed: Bool) {
        guard unresolved(account) else { return (account, spec(of: account), false) }
        let all = models
        guard !all.isEmpty else { return (account, nil, false) }
        let usable = all.filter { !isBenched($0.id) }
        let list = usable.isEmpty ? all : usable
        let hand = picked.flatMap(spec(named:)).flatMap { pick in all.contains { $0.id == pick.id } ? pick : nil }
        if let picked = hand ?? defaultModel.flatMap(spec(id:)).flatMap({ pick in list.contains { $0.id == pick.id } ? pick : nil }) {
            if let key { setPin(key, picked.id) }
            return (MLXCluster.pushed(resolved(picked)), picked, false)
        }
        let now = room()
        if let key, let kept = pin(key).flatMap(spec(id:)), !isBenched(kept.id), !(need.pictures && kept.vision != true && list.contains { $0.vision == true }),
           choose([kept], need: Need(pictures: false, tools: need.tools, quick: false, context: need.context), room: now) != nil {
            return (resolved(kept), kept, false)
        }
        // Without a chat (meetings, votes, ask_ai) the pick of the last minute stays, so a prompt built for one model is
        // answered by it.
        if key == nil, !need.quick, let recent = recentPick(need), !isBenched(recent.id), choose([recent], need: need, room: now) != nil {
            return (resolved(recent), recent, false)
        }
        if let chosen = choose(list, need: need, room: now) {
            if let key, !need.quick { setPin(key, chosen.id) }
            if key == nil, !need.quick { lock.lock(); lastPick = (chosen.id, need, Date()); lock.unlock() }
            return (resolved(chosen), chosen, false)
        }
        guard let small = smallest(list, need: need) else { return (account, nil, false) }
        return (resolved(small), small, true)
    }
    // The app's own short calls (sorting a message): the model in memory, else the smallest; they never pin.
    static let quickKinds: Set<String> = ["routing"]
    private static var lastPick: (id: String, need: Need, at: Date)?
    private static func recentPick(_ need: Need) -> Spec? {
        lock.lock(); let last = lastPick; lock.unlock()
        guard let last, last.need == need, Date().timeIntervalSince(last.at) < 60 else { return nil }
        return spec(id: last.id)
    }
    static let squeezedNote = L("(메모리가 모자라 가장 작은 모델로 답했어요.)", "(Memory was short, so the smallest model answered.)")

    // After an answer: its speed, and what the model took in memory (read while it is still loaded).
    static func measured(_ account: Account, stats: LocalStats?) {
        guard let spec = spec(of: account) else { return }
        let loaded = LocalModel.loaded()
        update(spec.id) { entry in
            if let rate = stats?.perSecond, rate > 0 { entry.speeds = Array(((entry.speeds ?? []) + [(rate * 10).rounded() / 10]).suffix(5)) }
            if let loaded, loaded.isFor(account), loaded.bytes > 0 {
                let gb = (Double(loaded.bytes) / 1_073_741_824 * 10).rounded() / 10
                entry.memoryGB = max(entry.memoryGB ?? 0, gb)
            }
        }
    }

    // MARK: Moving the old list (one account per model) to Illuminati

    // The models of old `.ollama` accounts go to the list (ids kept, nothing replaced); the accounts become one
    // Illuminati entry at the place of the first. No local account: nothing changes. Run again: the same result.
    public static func migrate(_ accounts: [Account]) -> (accounts: [Account], added: [Spec]) {
        let old = accounts.filter { $0.provider == .ollama && !isIt($0) }
        var added: [Spec] = []
        for account in old where !models.contains(where: { $0.id == account.id }) { added.append(spec(account)) }
        guard !old.isEmpty || accounts.contains(where: isIt) else { return (accounts, []) }
        var list: [Account] = []
        for account in accounts {
            if account.provider == .ollama {
                if !list.contains(where: isIt) { list.append(Self.account) }
            } else { list.append(account) }
        }
        return (list, added)
    }

    // The settings saved by the old models' ids become Illuminati's (once, at app start, before the list is saved).
    // Turned off on purpose for any model stays off, so nothing opens by itself; those are returned ("Web (Gemma 4 E4B)")
    // for Settings by AI to show once with a switch to turn them all on. "Picked automatically" starts on, as for the
    // other AIs, unless every old model was turned off; hands, picture maker and the menu bar: on when any was.
    // Thinking and the instructions choice are not moved (by size now). Old keys stay, unread.
    public static let importedOffKey = "illuminatiImportedOff"
    @discardableResult
    public static func migrateSettings(_ old: [Account], defaults: UserDefaults = .app) -> [String] {
        let ids = old.map(\.id)
        guard !ids.isEmpty else { return [] }
        func title(_ oldID: String) -> String { old.first { $0.id == oldID }.map { spec($0).title } ?? oldID }
        var off: [String] = []
        for capability in AICapability.allCases {
            let key = { (who: String) in "aiCapabilities.\(capability.rawValue).\(who)" }
            let saved = ids.compactMap { who in defaults.string(forKey: key(who)).map { (who, $0) } }
            guard defaults.string(forKey: key(id)) == nil, !saved.isEmpty else { continue }
            // The strictest kept: off before ask before on.
            let order = ["off", "ask", "on"]
            guard let strictest = saved.min(by: { (order.firstIndex(of: $0.1) ?? 2) < (order.firstIndex(of: $1.1) ?? 2) }) else { continue }
            PermissionSwitches.set(strictest.1, forKey: key(id), defaults: defaults)
            if strictest.1 == "off", ["terminal", "web"].contains(capability.rawValue) {
                off += saved.filter { $0.1 == "off" }.map { "\(capability.rawValue)|\(title($0.0))" }
            }
        }
        if var servers = defaults.dictionary(forKey: "mcpOffAccounts") as? [String: [String]] {
            for (server, list) in servers where list.contains(where: ids.contains) && !list.contains(id) { servers[server] = list + [id] }
            defaults.set(servers, forKey: "mcpOffAccounts")
        }
        if let list = defaults.stringArray(forKey: "mendeleyOffAccounts"), list.contains(where: ids.contains), !list.contains(id) {
            defaults.set((list + [id]).sorted(), forKey: "mendeleyOffAccounts")
        }
        var auto = defaults.dictionary(forKey: "autoTeamPicks") as? [String: Bool] ?? [:]
        if auto[id] == nil { auto[id] = !ids.allSatisfy { auto[$0] == false }; defaults.set(auto, forKey: "autoTeamPicks") }
        var hands = defaults.dictionary(forKey: LocalHands.key) as? [String: Bool] ?? [:]
        if hands[id] == nil, ids.allSatisfy({ hands[$0] == false }) { hands[id] = false; defaults.set(hands, forKey: LocalHands.key) }
        if let pictures = defaults.stringArray(forKey: "pictureMakersOn"), pictures.contains(where: ids.contains), !pictures.contains(id) {
            defaults.set((pictures + [id]).sorted(), forKey: "pictureMakersOn")
        }
        if let hidden = defaults.stringArray(forKey: "menuBarHidden"), ids.allSatisfy(hidden.contains), !hidden.contains(id) {
            defaults.set((hidden + [id]).sorted(), forKey: "menuBarHidden")
        }
        if !off.isEmpty { defaults.set(Array(Set((defaults.stringArray(forKey: importedOffKey) ?? []) + off)).sorted(), forKey: importedOffKey) }
        return off
    }
    // What came over off from the old models, for Settings by AI: "Web (Gemma 4 E4B)".
    public static var importedOff: [String] {
        (defaults.stringArray(forKey: importedOffKey) ?? []).map { line in
            let parts = line.split(separator: "|", maxSplits: 1).map(String.init)
            let what = parts.first == "web" ? L("인터넷", "Web") : L("터미널", "Terminal")
            return parts.count == 2 ? "\(what) (\(parts[1]))" : line
        }
    }
    // "Turn them on": Illuminati's web and terminal back to on, and the note goes.
    public static func clearImportedOff() {
        for line in defaults.stringArray(forKey: importedOffKey) ?? [] {
            if let what = line.split(separator: "|").first.flatMap({ AICapability(rawValue: String($0)) }) { AICapabilities.set(.on, for: account, what) }
        }
        defaults.removeObject(forKey: importedOffKey)
    }
}
