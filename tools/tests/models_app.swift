import Foundation
import AppKit
import AIAccounts
import AIModels
@testable import AIRuntime

// Keep the pre-A8 results as literals too: both compatibility wrappers now call the same resolver.
func testModelHub() {
    let roles: [ModelRole] = [.chatJudge, .eyeStep, .eyePointer]
    let old = ModelStore.choices
    defer {
        ModelStore.change { choices in
            for role in roles { choices.roles[role.id] = old.roles[role.id] }
            choices.migrated = old.migrated
        }
        ModelHub.update(accounts: [], usage: [:])
    }
    let c = Account(id: "hub-c", provider: .claude, name: "C")
    let d = Account(id: "hub-d", provider: .claude, name: "D")
    let x = Account(id: "hub-x", provider: .codex, name: "X")
    let y = Account(id: "hub-y", provider: .codex, name: "Y")
    let g = Account(id: "hub-g", provider: .gemini, name: "G")
    let work = Account(id: "hub-w", provider: .claude, name: "W", school: true)
    let screens = [c, d, x, y, work].map { ($0, AICapabilities.rule($0, .screen)) }
    defer { for (account, rule) in screens { AICapabilities.set(rule, for: account, .screen) } }
    for (account, _) in screens { AICapabilities.set(.ask, for: account, .screen) }
    func models(_ a: Account) -> [String] {
        if a == x { return ["gpt-sol", "gpt-luna", "gpt-terra"] }
        if a == y { return ["gpt-pro"] }
        if a == g { return ["gemini-flash", "gemini-flash-lite"] }
        return ["haiku", "sonnet"]
    }
    func reading(_ left: Double, login: Bool = false) -> AIUsage {
        var u = AIUsage(name: "fixture")
        u.weekly = UsageWindow(usedPercent: 100 - left, resetsAt: nil)
        u.needsLogin = login
        return u
    }
    func pick(_ role: ModelRole, _ accounts: [Account], _ usage: [String: AIUsage] = [:], ask: ModelAsk = ModelAsk(),
              online: Bool = true, google: Bool = true) -> ModelPick {
        ModelHub.pick(role, ask, accounts: accounts, usage: usage, online: online, models: models, googleReachable: { google })
    }
    func ref(_ result: ModelPick) -> ModelRef? {
        if case .picked(let row, _) = result { return row.ref }
        return nil
    }
    func unavailable(_ result: ModelPick) -> Bool {
        if case .unavailable(let why) = result { return !why.isEmpty }
        return false
    }
    func cloud(_ a: Account, _ model: String?) -> ModelRef {
        .cloud(accountID: a.id, model: model, effort: a == g ? nil : "low")
    }
    func legacy(_ p: CloudPick.Pick?) -> ModelRef? {
        p.map { .cloud(accountID: $0.account.id, model: $0.model, effort: $0.effort) }
    }
    ModelHub.set(.chatJudge, .auto(.small))
    let luna = cloud(x, "gpt-luna"), terra = cloud(x, "gpt-terra")
    let rows: [([Account], [String: AIUsage], ModelRef?, ModelRef?)] = [
        ([g, x, c], [c.id: reading(1)], cloud(c, "haiku"), cloud(c, "sonnet")),
        ([c, d], [d.id: reading(90)], cloud(d, "haiku"), cloud(d, "sonnet")),
        ([d, c], [:], cloud(d, "haiku"), cloud(d, "sonnet")),
        ([c, x], [c.id: reading(0)], luna, terra),
        ([c, x], [c.id: reading(90, login: true)], luna, terra),
        ([x, y], [y.id: reading(80)], cloud(y, nil), terra),
        ([x, y], [x.id: reading(51)], luna, terra),
        ([y], [:], cloud(y, nil), nil),
        ([x, g], [x.id: reading(0)], cloud(g, "gemini-flash-lite"), nil),
        ([c], [c.id: reading(0)], nil, nil)
    ]
    for (accounts, usage, small, medium) in rows {
        let fast = CloudPick.best(accounts, usage: usage, providers: [.claude, .codex, .gemini],
                                  allowed: { _ in true }, models: models, googleReachable: { true })
        expect(legacy(fast) == small && ref(pick(.chatJudge, accounts, usage)) == small, "small pick \(accounts.map(\.id))")
        ModelHub.set(.eyeStep, .auto(.small))
        let quick = EyeCloud.pick(accounts, usage: usage, online: true, accurate: false, models: models)
        let eyeSmall = small == cloud(g, "gemini-flash-lite") ? nil : small
        expect(legacy(quick) == eyeSmall && ref(pick(.eyeStep, accounts, usage)) == eyeSmall, "fast Eye \(accounts.map(\.id))")
        ModelHub.set(.eyeStep, .auto(.medium))
        let accurate = EyeCloud.pick(accounts, usage: usage, online: true, accurate: true, models: models)
        expect(legacy(accurate) == medium && ref(pick(.eyeStep, accounts, usage)) == medium, "medium pick \(accounts.map(\.id))")
    }
    expect(ref(pick(.chatJudge, [g], google: false)) == nil, "no browser login when Google is unreachable")
    expect(ref(pick(.chatJudge, [work, x])) == luna && ref(pick(.eyeStep, [work, x])) == terra, "exclude Enterprise")
    let scored = ModelAsk(score: { $0.ref == terra ? 20 : 10 })
    expect(ref(pick(.eyeStep, [c, x], ask: scored)) == terra, "score first")
    expect(ref(pick(.eyeStep, [c, x], ask: ModelAsk(skip: [EyeCloud.key(c, "sonnet")]))) == terra, "skip failed model")
    expect(ref(pick(.chatJudge, [c, x], ask: ModelAsk(allowed: { $0 == x }))) == luna, "respect caller's filter")
    let fixed = ModelRef.cloud(accountID: c.id, model: "sonnet", effort: "high")
    ModelHub.set(.eyeStep, .fixed(fixed))
    expect(ModelHub.choice(.eyeStep) == .fixed(fixed) && ref(pick(.eyeStep, [c, x])) == fixed, "preserve effort")
    let empty = [c.id: reading(0)]
    ModelHub.update(accounts: [c, x], usage: empty)
    expect(unavailable(ModelHub.pick(.eyeStep, ModelAsk())) && unavailable(pick(.eyeStep, [c, x], empty)), "fixed quota zero")
    expect(unavailable(pick(.eyeStep, [c, x], [c.id: reading(90, login: true)])), "fixed signed out")
    expect(unavailable(pick(.eyeStep, [c, x], ask: ModelAsk(skip: [EyeCloud.key(c, "sonnet")]))), "fixed needs credits")
    expect(unavailable(pick(.eyeStep, [x])) && unavailable(pick(.eyeStep, [c, x], online: false)), "fixed deleted or offline")
    let prior = CloudModels.model(c)
    defer { CloudModels.set(prior, for: c) }
    CloudModels.set("sonnet", for: c)
    ModelHub.set(.eyeStep, .fixed(cloud(c, nil)))
    expect(unavailable(pick(.eyeStep, [c, x], ask: ModelAsk(skip: [EyeCloud.key(c, "sonnet")]))), "account default needs credits")
    ModelHub.set(.eyeStep, .fixed(cloud(work, "sonnet")))
    expect(unavailable(pick(.eyeStep, [work, c])), "fixed Enterprise")
    var ask = ModelAsk()
    ask.answerer = Account(id: "ollama:hub-32b", provider: .ollama, name: "Big", model: "hub-32b")
    expect(ref(pick(.chatJudge, [c], ask: ask, online: false)) == .local(recordID: "ollama:hub-32b"), "offline large answerer")
    ask.answerer?.model = "hub-8b"
    expect(ref(pick(.chatJudge, [c], ask: ask, online: false)) == nil, "no medium local judge")
    let repo = "fixture/Eye-2B", folder = ModelSources.hubFolder(repo)
    try! FileManager.default.createDirectory(atPath: folder + "/snapshots/v1", withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(atPath: folder) }
    let pointer = ModelRef.local(recordID: ModelRecord.id(.eye, repo))
    ModelHub.set(.eyePointer, .fixed(pointer))
    ModelHub.set(.eyeStep, .auto(.small))
    expect(unavailable(pick(.eyePointer, [])) && ref(pick(.eyeStep, [c], online: false)) == nil, "Eye needs its engine too")
    let engine = MLXCluster.home + "/eye-venv-hub"
    try! FileManager.default.createDirectory(atPath: engine, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(atPath: engine) }
    try! Data().write(to: URL(fileURLWithPath: engine + "/.ready"))
    expect(ref(pick(.eyeStep, [c], online: false)) == pointer, "offline Eye uses the pointer model")
    ModelHub.set(.eyeStep, .localOnly)
    expect(ref(ModelHub.pick(.eyeStep, ModelAsk())) == pointer, "local-only Eye")
    print("PASS: ModelHub cloud parity, fixed privacy, scores, effort and offline choices")
}

// The one model list through AIRuntime's sources (ModelSources): fake Ollama manifests, a Hugging Face cache with an
// Eye model, a text model and a stopped download, a converted picture model and two venvs, all in the test home.
// models_contract.swift checks the list's own rules with hand-made records.
func testModelSources() {
    let fm = FileManager.default
    func write(_ path: String, _ text: String) {
        try! fm.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try! text.write(toFile: path, atomically: true, encoding: .utf8)
    }
    let ollama = AccountStore.home + "/.ollama/models/manifests"
    let hub = MLXCluster.hub, images = ImageEngine.folder, venvs = MLXCluster.home
    defer { for p in [ollama, hub, venvs] { try? fm.removeItem(atPath: p) } }
    write(ollama + "/registry.ollama.ai/library/gemma4/e4b", #"{"config": {"size": 500}, "layers": [{"size": 4000000000}]}"#)
    func snapshot(_ repo: String, blob: String = "a") {
        let base = hub + "/models--" + repo.replacingOccurrences(of: "/", with: "--")
        write(base + "/snapshots/abc/config.json", "{}")
        write(base + "/blobs/" + blob, String(repeating: "x", count: 4096))
    }
    snapshot("mlx-community/Qwen3.5-2B-4bit")
    snapshot("mlx-community/Qwen3-8B-4bit")
    snapshot("someone/Half-4bit", blob: "b.incomplete")
    snapshot("mlx-community/Qwen3.5-0.8B-4bit", blob: "c.incomplete")   // an Eye download stopped half way
    let server = Account(id: "srv-1", provider: .ollama, name: "My server", model: "my-model", server: "http://127.0.0.1:8123")
    _ = Illuminati.add(Illuminati.spec(server))
    defer { _ = Illuminati.remove(server.id) }
    write(hub + "/models--no-config/snapshots/abc/readme", "")
    write(images + "/Tongyi-MAI--Z-Image-Turbo/manifest.json",
          #"{"format": 1, "family": "z-image", "bytes": 5800000000, "source": {"repo": "Tongyi-MAI/Z-Image-Turbo"}, "can": ["draw", "img2img"]}"#)
    write(venvs + "/venv-0.30-0.28/.ready", #"{"mlx": "0.30", "mlx_lm": "0.28"}"#)
    write(venvs + "/eye-venv-0.3/bin/python", "")
    write(venvs + "/other/.ready", "{}")

    ModelSources.registerAll()
    let list = ModelStore.scan()
    func one(_ id: String) -> ModelRecord? { list.first { $0.id == id } }
    expect(one("ollama:gemma4:e4b").map { $0.installed && $0.bytes == 4_000_000_500 && $0.tasks.contains(.chat) } == true, "Ollama's manifests: \(list.map(\.id))")
    expect(one("eye:mlx-community/Qwen3.5-2B-4bit").map { $0.installed && $0.tasks == [.vision, .eyeAction] && $0.profile["budget"] == 960 && $0.status == .verified } == true,
           "an Eye model of the list is an eye record with its profile")
    expect(one("eye:mlx-community/Qwen3.5-4B-4bit").map { !$0.installed } == true, "Eye models not on disk are listed for the role to get")
    expect(one("mlx:mlx-community/Qwen3.5-2B-4bit") == nil, "a repo shows once")
    expect(one("eye:mlx-community/Qwen3.5-0.8B-4bit").map { !$0.installed } == true && !EyeEngine.modelReady("mlx-community/Qwen3.5-0.8B-4bit"),
           "a stopped Eye download is not installed (Get stays)")
    expect(one("server:my-model").map { $0.installed && !$0.removable && $0.tasks == [.chat] } == true, "a local server the user added is listed, never deleted")
    expect(one("mlx:mlx-community/Qwen3-8B-4bit").map { $0.installed && $0.status == .verified && ($0.bytes ?? 0) > 0 } == true, "an MLX text model of the list")
    expect(one("mlx:someone/Half-4bit").map { !$0.installed && $0.status == .experimental } == true, "a stopped download is not installed")
    expect(!list.contains { $0.name == "no-config" || $0.name.hasPrefix("no/") }, "a cache folder without a config is no model")
    expect(one("image:Tongyi-MAI/Z-Image-Turbo").map { $0.tasks == [.imageDraw] && $0.status == .verified } == true, "a converted picture model draws")
    expect(one("venv:venv-0.30-0.28")?.installed == true && one("venv:eye-venv-0.3")?.installed == false && one("venv:other") == nil,
           "the engines' venvs show, ready or not; other folders do not")
    expect(one("system:apple-speech").map { !$0.removable } == true, "the OS's speech recognition is shown, never deleted")
    expect(ModelStore.candidates(for: .eyePointer, in: list).first?.id == "eye:mlx-community/Qwen3.5-2B-4bit", "the Eye role's choices, installed first")
    expect(ModelStore.candidates(for: .imageEdit, in: list).isEmpty, "Z-Image does not edit")

    // Uses: an answer of a local account, a picture, Eye's start (EyeEngine.start, LocalServer.ask, ImageEngine.draw).
    let mlx = MLXCluster.account(repo: "mlx-community/Qwen3-8B-4bit", title: "Qwen3 8B", pair: false, pipeline: false)
    ModelStore.change { $0.lastUsed["mlx:mlx-community/Qwen3-8B-4bit"] = nil }
    ModelSources.touch(mlx)
    expect(ModelStore.choices.lastUsed["mlx:mlx-community/Qwen3-8B-4bit"] != nil, "an MLX answer is a use of its model")
    expect(ModelStore.usedBy(one("mlx:mlx-community/Qwen3-8B-4bit")!, accounts: [mlx]) == [mlx.name], "the MLX account uses its model")

    let eyeChat = MLXCluster.account(repo: "mlx-community/Qwen3.5-2B-4bit", title: "Qwen3.5 2B", pair: false, pipeline: false)
    expect(ModelStore.accounts(using: one("eye:mlx-community/Qwen3.5-2B-4bit")!, in: [eyeChat]).count == 1, "an MLX account chatting with an Eye model's files uses it")
    expect(ModelStore.unused(list, accounts: [], keep: ["image:Tongyi-MAI/Z-Image-Turbo"], now: Date().addingTimeInterval(40 * 86_400))
        .allSatisfy { $0.id != "image:Tongyi-MAI/Z-Image-Turbo" }, "a model in effect without a saved role is never a clean-up candidate")
    let legacy = Account(id: "ollama-local", provider: .ollama, name: "Gemma", model: "GEMMA4:E4B")
    expect(ModelStore.accounts(using: one("ollama:gemma4:e4b")!, in: [legacy, mlx]).map(\.id) == ["ollama-local"], "Ollama names match by Ollama's rule (case, :latest)")

    // The Eye check (M6b): the bundled screen, drawn at points; a hit is a click in the target's rectangle (12 pt margin).
    guard let fixture = EyeCheck.fixture else { return expect(false, "app resources have mlx_eye/check.json") }
    expect(fixture.goals.count == 5 && fixture.goals.allSatisfy { g in fixture.boxes.contains { $0.label == g.target } }, "every goal names a drawn box")
    let png = EyeModelsStore.picture(fixture)
    let image = png.flatMap { NSBitmapImageRep(data: $0) }
    expect(image?.pixelsWide == 1280 && image?.pixelsHigh == 800, "the check's screen is drawn at points")
    let save = fixture.boxes.first { $0.label == "Save" }!
    func answer(_ action: String, point: CGPoint? = nil, x: Double? = nil, y: Double? = nil) -> EyeEngine.Answer {
        EyeEngine.Answer(action: action, mark: nil, x: x, y: y, point: point, destination: nil, direction: nil, keys: nil, text: nil, valid: true,
                         raw: "", prefillMS: 0, decodeMS: 0, totalMS: 0, needKeyframe: false)
    }
    expect(EyeCheck.hit(answer("click", point: CGPoint(x: save.frame.midX, y: save.frame.midY)), save, screen: fixture.size), "a click on the box hits")
    expect(EyeCheck.hit(answer("click", point: CGPoint(x: save.frame.maxX + 10, y: save.frame.midY)), save, screen: fixture.size), "within the margin hits")
    expect(!EyeCheck.hit(answer("click", point: CGPoint(x: save.frame.maxX + 20, y: save.frame.midY)), save, screen: fixture.size), "beyond the margin misses")
    expect(!EyeCheck.hit(answer("wait", point: CGPoint(x: save.frame.midX, y: save.frame.midY)), save, screen: fixture.size), "a wait never hits")
    expect(EyeCheck.hit(answer("click", x: Double(save.frame.midX) / 1.28, y: Double(save.frame.midY) / 0.8), save, screen: fixture.size), "0…1000 positions are scaled to the screen")
    expect(EyeCheck.Result(hits: 4, total: 5, misses: ["Edit"]).passed && !EyeCheck.Result(hits: 3, total: 5, misses: []).passed, "4 of 5 passes")
}
