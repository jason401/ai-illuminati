import Foundation
import AppKit
import AIAccounts
import AIModels
@testable import AIRuntime
@testable import AIEye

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
    expect(ref(pick(.chatJudge, [work, x])) == cloud(work, "haiku"), "an unlocked judge includes Enterprise")
    expect(ref(pick(.eyeStep, [work, x])) == terra, "Eye still excludes Enterprise")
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

// A9: the list and capability rows. Eye's menu (EyeModelSettings) and `candidates(.eyeStep)` list the same accounts,
// models and grey ones; `models(for:)` is CloudModels.choices or Illuminati.models row for row.
func testModelHubList() {
    let c = Account(id: "list-c", provider: .claude, name: "C")
    let d = Account(id: "list-d", provider: .claude, name: "D")
    let x = Account(id: "list-x", provider: .codex, name: "X")
    let off = Account(id: "list-off", provider: .codex, name: "Off")
    let g = Account(id: "list-g", provider: .gemini, name: "G")
    let work = Account(id: "list-w", provider: .claude, name: "W", school: true)
    let local = Illuminati.account
    let all = [c, d, x, off, g, work, local]
    let screens = [c, d, x, off, work].map { ($0, AICapabilities.rule($0, .screen)) }
    defer { for (account, rule) in screens { AICapabilities.set(rule, for: account, .screen) } }
    for (account, _) in screens { AICapabilities.set(.ask, for: account, .screen) }
    AICapabilities.set(.off, for: off, .screen)
    func reading(_ left: Double, login: Bool = false) -> AIUsage {
        var u = AIUsage(name: "fixture")
        u.weekly = UsageWindow(usedPercent: 100 - left, resetsAt: nil)
        u.needsLogin = login
        return u
    }
    let usage = [d.id: reading(50, login: true), x.id: reading(0)]
    func choices(_ a: Account) -> [CloudModels.Choice] {
        if a.provider == .codex { return [.init(id: "gpt-luna", title: "Luna"), .init(id: "gpt-image-2", title: "Image"), .init(id: "gpt-terra", title: "Terra")] }
        if a.provider == .gemini { return [.init(id: "gemini-flash", title: "Flash"), .init(id: "gemini-pro", title: "Pro")] }
        return CloudModels.choices(a)
    }
    // Eye's own rules stay Eye's: it passes the screen rule as `allowed`, failed models as `skip`.
    let broken = [EyeCloud.key(c, "opus"): "This model needs usage credits"]
    let ask = ModelAsk(allowed: { $0.isLocal || AICapabilities.rule($0, .screen) != .off }, skip: Set(broken.keys))
    func key(_ row: ModelInfo) -> String {
        switch row.ref {
        case .cloud(let id, let model, _): return id + "|" + (model ?? "")
        case .local(let id): return id
        }
    }
    func rows(_ list: [ModelInfo]) -> [String] { list.map { key($0) + ($0.unusable == nil ? "" : " grey") } }
    func entryRows(_ entries: [EyeCloud.Entry]) -> [String] {
        entries.map { $0.account.id + "|" + $0.model + ($0.unusable == nil ? "" : " grey") }
    }
    let excluded = EyeCloud.excluded(all).map { $0.account.id + "| grey" }
    for online in [true, false] {
        let hub = ModelHub.candidates(.eyeStep, ask, accounts: all, usage: usage, online: online, choices: choices, local: [])
        let menu = entryRows(EyeCloud.entries(all, usage: usage, online: online, broken: broken, choices: choices)) + excluded
        expect(Set(rows(hub)) == Set(menu) && rows(hub.filter { $0.abilities.isEmpty == false }) == entryRows(EyeCloud.entries(all, usage: usage, online: online, broken: broken, choices: choices)),
               "Eye's cloud rows (online \(online)): \(rows(hub)) vs \(menu)")
    }
    let hub = ModelHub.candidates(.eyeStep, ask, accounts: all, usage: usage, online: true, choices: choices, local: [])
    expect(hub.first { key($0) == x.id + "|gpt-luna" }?.unusable != nil && !hub.contains { key($0).hasPrefix(x.id + "|gpt-image") },
           "no usage left greys; a model that cannot read the screen is left out")
    expect(hub.first { key($0) == g.id + "|" }?.unusable != nil
           && hub.contains { key($0) == work.id + "|" && !$0.personal && $0.unusable != nil },
           "Gemini and school accounts are one grey row each")
    let judges = ModelHub.candidates(.chatJudge, ModelListStore.judgeAsk, accounts: [work, c], usage: [:],
                                     online: true, choices: choices, local: [])
    expect(judges.contains { key($0) == work.id + "|haiku" && !$0.personal && $0.unusable == nil }
           && judges.contains { key($0) == c.id + "|haiku" && $0.unusable == nil }, "both accounts are selectable for chat routing")
    expect(ModelHub.candidates(.chatJudge, ModelAsk(allowed: { $0.isCloud }), accounts: [], usage: [:]).isEmpty,
           "an ask that refuses the local AI lists none of this Mac's models (no disk scan for the routing menu)")
    expect(ModelHub.candidates(.chatJudge, ModelAsk(), accounts: [g], usage: [:], online: true, choices: choices, local: []).map(key)
           == [g.id + "|gemini-flash", g.id + "|gemini-pro"], "the judge lists Gemini's models")

    // The panel's real menu, with the app's own lists (catalogs and this Mac's Eye models).
    let repo = "fixture/List-Eye-2B", folder = ModelSources.hubFolder(repo), engine = MLXCluster.home + "/eye-venv-list"
    try! FileManager.default.createDirectory(atPath: folder + "/snapshots/v1", withIntermediateDirectories: true)
    try! FileManager.default.createDirectory(atPath: engine, withIntermediateDirectories: true)
    try! Data().write(to: URL(fileURLWithPath: engine + "/.ready"))
    defer { for p in [folder, engine] { try? FileManager.default.removeItem(atPath: p) } }
    ModelStore.add(ModelRecord(engine: .eye, name: repo, tasks: [.vision, .eyeAction], installed: true))
    defer { ModelStore.forget(ModelRecord.id(.eye, repo)) }
    MainActor.assumeIsolated {
        let eye = EyeController.shared, saved = eye.link
        defer { eye.link = saved }
        eye.link = TestEyeLink(source: { (all, usage) })
        var menu: [String] = []
        for row in eye.menuRows() {
            switch row.kind {
            case .pick(.fixed(.cloud(let id, let model?, _)), _) where !(row.checked && !row.enabled): menu.append(id + "|" + model + (row.enabled ? "" : " grey"))
            case .pick(.localOnly, let repo?): menu.append(ModelRecord.id(.eye, repo) + (row.enabled ? "" : " grey"))
            case .info where row.id.hasPrefix("x-"): menu.append(String(row.id.dropFirst(2)) + "| grey")
            default: break
            }
        }
        let live = ModelHub.candidates(.eyeStep, ModelAsk(allowed: ask.allowed), accounts: all, usage: usage, online: CloudPick.online,
                                       choices: CloudModels.choices, local: ModelHub.localModels(.eyeStep))
        expect(Set(rows(live)) == Set(menu) && menu.contains(ModelRecord.id(.eye, repo)), "the panel's menu = candidates: \(rows(live)) vs \(menu)")
    }

    // models(for:): the same lists, with tiers by name words and abilities by kind and model.
    for account in [c, x, g] {
        let list = ModelHub.models(for: account, usage: usage, online: true, skip: [], choices: choices)
        expect(list.map(key) == choices(account).map { account.id + "|" + $0.id } && list.map(\.shortTitle) == choices(account).map(\.title),
               "models(for: \(account.provider)) = CloudModels.choices")
    }
    let codex = ModelHub.models(for: x, usage: usage, online: true, skip: [], choices: choices)
    expect(codex.map(\.tier) == [.small, .large, .medium] && codex.allSatisfy { $0.unusable != nil && $0.personal },
           "tiers by smallWords and midWords, no usage left: \(codex.map(\.tier))")
    expect(!codex[1].abilities.contains(.vision) && codex[0].abilities.isSuperset(of: [.vision, .ephemeral, .pictures]), "abilities: kind + model")
    let claude = ModelHub.models(for: c, usage: [:], online: true, skip: [EyeCloud.key(c, "sonnet")], choices: choices)
    expect(claude.first { $0.shortTitle.lowercased().contains("haiku") }?.tier == .small
           && claude.first { key($0) == c.id + "|sonnet" }.map { $0.tier == .medium && $0.unusable != nil } == true,
           "Claude: Haiku small, Sonnet medium; a failed model is grey")
    expect(ModelHub.models(for: work, usage: [:], online: true, skip: [], choices: choices).allSatisfy { !$0.personal }, "school is not personal")
    let gem = ModelHub.models(for: g, usage: [:], online: true, skip: [], choices: choices)
    expect(gem.map(\.tier) == [.small, .large] && gem.allSatisfy { $0.promptBudget == 180_000 && $0.abilities.contains(.youtube) },
           "Gemini: budget and YouTube")
    expect(ModelHub.models(for: c, usage: [:], online: false, skip: [], choices: choices).allSatisfy { $0.unusable != nil }, "offline greys")

    let before = Illuminati.models
    defer { Illuminati.save(before) }
    Illuminati.save([])
    expect(ModelHub.models(for: local).isEmpty && ModelHub.info(local).unusable != nil, "no local model: nothing made up")
    Illuminati.save([Illuminati.Spec(id: "list-big", model: "qwen3:32b", title: "Qwen3 32B", tools: false),
                     Illuminati.Spec(id: "list-eye", model: "gemma3:4b", title: "Gemma3 4B", vision: true)])
    let mine = ModelHub.models(for: local)
    expect(mine.map(\.ref) == Illuminati.models.map { .local(recordID: $0.id) } && mine.map(\.title) == Illuminati.models.map(\.title),
           "models(for: Illuminati) = Illuminati.models")
    expect(mine.map(\.tier) == [.large, .small] && mine[0].abilities == [.streams] && mine[1].abilities == [.streams, .tools, .vision]
           && mine.map(\.promptBudget) == [LocalModel.budget(.large).context, LocalModel.budget(.small).context] && mine.allSatisfy { !$0.pair },
           "local tiers, record values and budgets")
    expect(ModelHub.info(.local(recordID: "list-big"))?.title == "Qwen3 32B" && ModelHub.info(.local(recordID: "list-none")) == nil, "info(ref) local")

    // info, usage and the local load.
    ModelHub.update(accounts: [c, x], usage: usage)
    defer { ModelHub.update(accounts: [], usage: [:]) }
    expect(ModelHub.usage(x)?.leftNow == 0 && ModelHub.usage(c) == nil, "usage is the menu's reading")
    expect(ModelHub.info(.cloud(accountID: c.id, model: "sonnet", effort: "low"))?.ref == .cloud(accountID: c.id, model: "sonnet", effort: "low")
           && ModelHub.info(.cloud(accountID: d.id, model: "sonnet", effort: nil)) == nil, "info(ref) cloud, a gone account nil")
    let prior = CloudModels.model(c)
    defer { CloudModels.set(prior, for: c) }
    CloudModels.set("haiku", for: c)
    expect(ModelHub.info(c).tier == .small && ModelHub.info(c).ref == .cloud(accountID: c.id, model: nil, effort: nil), "info(account): its set model")
    expect(ModelHub.info(x).unusable != nil, "info(account) says why it cannot answer")
    expect(ModelHub.localLoad(nil, nil, answering: false) == LocalLoad(), "nothing in memory")
    var loaded = LocalModel.Loaded(name: "qwen3:32b", title: "Qwen3 32B", bytes: 20, until: nil)
    loaded.server = true; loaded.mlx = true; loaded.pair = true
    let memory = LocalGauge.memory(totalGB: 64, usedGB: 40, modelGB: 20, swapGB: 0, pressure: 2)
    let load = ModelHub.localLoad(loaded, memory, answering: true)
    expect(load.model == "qwen3:32b" && load.engine == "MLX ×2" && load.pair && load.answering && load.memory?.pressure == .warn
           && load.memory?.free == memory.free && load.memory?.model == memory.model, "the local load")
    print("PASS: ModelHub list = Eye's menu, models(for:) = the catalogs, tiers, abilities, info, usage and local load")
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
    func answer(_ action: String, point: CGPoint? = nil, x: Double? = nil, y: Double? = nil) -> ScreenAnswer {
        ScreenAnswer(action: action, mark: nil, x: x, y: y, point: point, destination: nil, direction: nil, keys: nil, text: nil, url: nil,
                     valid: true, raw: "", prefillMS: 0, decodeMS: 0, totalMS: 0, needKeyframe: false)
    }
    expect(EyeCheck.hit(answer("click", point: CGPoint(x: save.frame.midX, y: save.frame.midY)), save, screen: fixture.size), "a click on the box hits")
    expect(EyeCheck.hit(answer("click", point: CGPoint(x: save.frame.maxX + 10, y: save.frame.midY)), save, screen: fixture.size), "within the margin hits")
    expect(!EyeCheck.hit(answer("click", point: CGPoint(x: save.frame.maxX + 20, y: save.frame.midY)), save, screen: fixture.size), "beyond the margin misses")
    expect(!EyeCheck.hit(answer("wait", point: CGPoint(x: save.frame.midX, y: save.frame.midY)), save, screen: fixture.size), "a wait never hits")
    expect(EyeCheck.hit(answer("click", x: Double(save.frame.midX) / 1.28, y: Double(save.frame.midY) / 0.8), save, screen: fixture.size), "0…1000 positions are scaled to the screen")
    expect(EyeCheck.Result(hits: 4, total: 5, misses: ["Edit"]).passed && !EyeCheck.Result(hits: 3, total: 5, misses: []).passed, "4 of 5 passes")
}
