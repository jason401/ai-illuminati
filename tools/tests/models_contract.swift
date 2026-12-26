import Foundation
import AIAccounts
import AIModels

// The promises of the AIModels module, checked from outside it with only its public API (run_mode2.sh).
// Run with AI_ILLUMINATI_TEST_HOME set to an empty folder.
func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
    if !condition() { fatalError("FAIL: " + message) }
}
let home = ProcessInfo.processInfo.environment["AI_ILLUMINATI_TEST_HOME"] ?? ""
expect(!home.isEmpty && ModelStore.file.path == AccountStore.supportDir + "/models.json" && ModelStore.file.path.hasPrefix(home),
       "models.json sits in the test home's support folder")
let fm = FileManager.default
func saved() -> [String: Any] {
    (fm.contents(atPath: ModelStore.file.path).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }) ?? [:]
}

// Only the user's part is saved; a scan reads the disk through the registered sources.
let eye = ModelRecord(engine: .eye, name: "mlx-community/Qwen3.5-2B-4bit", tasks: [.vision, .eyeAction], bytes: 1, installed: true)
let draw = ModelRecord(engine: .image, name: "Tongyi-MAI/Z-Image-Turbo", tasks: [.imageDraw], installed: true)
let speech = ModelRecord(engine: .system, name: "apple-speech", tasks: [.stt], installed: true, removable: false)
var disk = [eye, draw, speech]
ModelStore.register("fake", { disk })
let t0 = Date(timeIntervalSince1970: 1_800_000_000)
var list = ModelStore.scan(now: t0)
expect(list.map(\.id) == ["eye:mlx-community/Qwen3.5-2B-4bit", "image:Tongyi-MAI/Z-Image-Turbo", "system:apple-speech"], "scan lists each source's records once")
expect(saved()["added"] as? [Any] == nil || (saved()["added"] as? [Any])?.isEmpty == true, "installed models are not saved")
expect(ModelStore.choices.lastUsed[eye.id] == t0, "a first sighting starts the unused clock")

// Roles: a pick survives a fresh read; an old setting moves in once and never over a pick.
ModelStore.set(.eyePointer, to: eye.id)
expect(ModelStore.model(for: .eyePointer) == eye.id && (saved()["roles"] as? [String: String])?["eye.pointer"] == eye.id, "a role's pick is saved")
ModelStore.migrate(.eyePointer, oldKey: "eyeModel", oldValue: "mlx-community/Qwen3.5-4B-4bit", engine: .eye)
expect(ModelStore.model(for: .eyePointer) == eye.id, "an old setting never replaces a pick")
ModelStore.migrate(.imageDraw, oldKey: "pictureModel", oldValue: "Tongyi-MAI/Z-Image-Turbo", engine: .image)
expect(ModelStore.model(for: .imageDraw) == draw.id, "an old setting fills an empty role")
ModelStore.set(.imageDraw, to: nil)
ModelStore.migrate(.imageDraw, oldKey: "pictureModel", oldValue: "Tongyi-MAI/Z-Image-Turbo", engine: .image)
expect(ModelStore.model(for: .imageDraw) == nil, "an old setting moves in only once")
expect(ModelRole.eyePointer.fits(eye) && !ModelRole.eyePointer.fits(draw) && ModelRole.imageDraw.fits(draw), "a role takes its engine and task only")

// Who uses a model, and the clean-up list.
let local = Account(id: "local-1", provider: .ollama, name: "Local (Gemma)", model: "gemma4:e4b")
let gemma = ModelRecord(engine: .ollama, name: "gemma4:e4b", tasks: [.chat], installed: true)
disk.append(gemma)
_ = ModelStore.scan(now: t0)
expect(ModelStore.usedBy(eye, accounts: []) == [ModelRole.eyePointer.title], "a role is a use")
expect(ModelStore.usedBy(gemma, accounts: [local]) == ["Local (Gemma)"], "a local account is a use")
let later = t0.addingTimeInterval(31 * 86_400)
expect(ModelStore.unused(ModelStore.scan(now: later), accounts: [local], now: later).map(\.id) == [draw.id],
       "unused: not used for 30 days, not used by a role or account, not the OS's")
ModelStore.pin(draw.id, true)
expect(ModelStore.unused(ModelStore.scan(now: later), accounts: [local], now: later).isEmpty, "a pinned model is never suggested")
ModelStore.touch(draw.id, now: later)
ModelStore.pin(draw.id, false)
expect(ModelStore.unused(ModelStore.scan(now: later), accounts: [local], now: later).isEmpty, "a use restarts the clock")

// Added models: experimental, listed before they are on disk, verified after a check, forgotten with their choices.
let added = ModelRecord(engine: .eye, name: "someone/New-VL-4bit", tasks: [.vision, .eyeAction], installed: false, status: .experimental)
ModelStore.add(added)
list = ModelStore.scan(now: later)
expect(list.first { $0.id == added.id }.map { !$0.installed && $0.status == .experimental } == true, "an added model shows as not installed, experimental")
ModelStore.markVerified(added.id, true)
ModelStore.setProfile(added.id, ["budget": 960])
list = ModelStore.scan(now: later)
expect(list.first { $0.id == added.id }.map { $0.status == .verified && $0.profile["budget"] == 960 } == true, "a check and a profile change show")
ModelStore.set(.eyePointer, to: added.id)
ModelStore.forget(added.id)
expect(ModelStore.model(for: .eyePointer) == nil && !ModelStore.scan(now: later).contains { $0.id == added.id }, "forget drops the model and its role pick")

// A file from another app version loads what it knows; an unreadable one is set aside, not overwritten blindly.
try! #"{"roles": {"image.draw": "image:x"}, "future": 1}"#.write(to: ModelStore.file, atomically: true, encoding: .utf8)
let fresh = try! JSONDecoder().decode(ModelChoices.self, from: Data(#"{"roles": {"image.draw": "image:x"}, "future": 1}"#.utf8))
expect(fresh.roles["image.draw"] == "image:x" && fresh.pinned.isEmpty, "unknown keys are ignored, missing ones are empty")

// A7: ModelHub value types, role kinds, and backward-compatible models.json role values.
expect(ModelTier.small < .medium && .medium < .large, "ModelTier orders small < medium < large")
expect(ModelRole.all.contains(.chatJudge) && ModelRole.all.contains(.eyeStep), "chat.judge and eye.step are in ModelRole.all")
expect(ModelRole.chatJudge.id == "chat.judge" && ModelRole.chatJudge.kinds == [.cloud, .local] && ModelRole.chatJudge.defaultChoice == .auto(.small),
       "chat.judge accepts cloud and local and defaults to auto:small")
expect(ModelRole.eyeStep.id == "eye.step" && ModelRole.eyeStep.kinds == [.cloud, .local] && ModelRole.eyeStep.defaultChoice == .localOnly,
       "eye.step accepts cloud and local and defaults to localOnly")
expect([ModelRole.eyePointer, .imageDraw, .imageEdit, .musicGen].allSatisfy { $0.kinds == [.local] && $0.defaultChoice == .localOnly },
       "existing local roles keep kinds == [.local] and default localOnly")

// Value construction: ModelInfo, ModelAsk, ModelPick, ModelTurn, ModelAbility.
let abilities: Set<ModelAbility> = [.vision, .tools, .pictures, .web, .searchOnly, .streams, .sessions, .effort, .ephemeral, .youtube]
let sampleInfo = ModelInfo(ref: .cloud(accountID: "acc-1", model: "claude-sonnet-4-6", effort: "low"),
                           title: "Claude Sonnet", shortTitle: "Sonnet", kind: .cloud, company: .claude,
                           tier: .medium, abilities: abilities, personal: true, pair: false, promptBudget: nil, unusable: nil)
let ask = ModelAsk(need: [.vision, .ephemeral], allowed: { !$0.isSchool }, score: { _ in 20.0 }, skip: ["acc-x|m"])
let picks: [ModelPick] = [.picked(sampleInfo, note: "switched"), .unavailable("quota"), .none("offline")]
let turn = ModelTurn(role: "user", text: "hello")
expect(sampleInfo.abilities.count == 10 && ask.allowed(local) && picks.count == 3 && turn.role == "user",
       "ModelInfo, ModelAsk, ModelPick and ModelTurn carry all A7 fields")

// ① Old models.json (roles only contain eye:/image:) reads cleanly with ModelChoices.choice(for:).
let legacyJSON = #"{"roles": {"eye.pointer": "eye:mlx-community/Qwen3.5-2B-4bit", "image.draw": "image:Tongyi-MAI/Z-Image-Turbo"}}"#
let legacy = try! JSONDecoder().decode(ModelChoices.self, from: Data(legacyJSON.utf8))
expect(legacy.choice(for: .eyePointer) == .fixed(.local(recordID: "eye:mlx-community/Qwen3.5-2B-4bit")), "legacy eye: role reads as fixed local")
expect(legacy.choice(for: .imageDraw) == .fixed(.local(recordID: "image:Tongyi-MAI/Z-Image-Turbo")), "legacy image: role reads as fixed local")
expect(legacy.choice(for: .chatJudge) == .auto(.small) && legacy.choice(for: .eyeStep) == .localOnly, "unset new roles get their defaults")

// ② New role values round-trip through ModelStore and models.json without adding top-level fields.
let roundTrips: [(ModelRole, ModelChoice, String)] = [
    (.chatJudge, .auto(.small), "auto:small"),
    (.chatJudge, .auto(.medium), "auto:medium"),
    (.chatJudge, .auto(.large), "auto:large"),
    (.eyeStep, .fixed(.cloud(accountID: "acc-1", model: "claude-sonnet-4-6", effort: "low")), "cloud:acc-1|claude-sonnet-4-6|low"),
    (.eyeStep, .fixed(.cloud(accountID: "acc-1", model: "claude-sonnet-4-6", effort: nil)), "cloud:acc-1|claude-sonnet-4-6|"),
    (.eyeStep, .fixed(.cloud(accountID: "acc-1", model: nil, effort: nil)), "cloud:acc-1||"),
    (.eyeStep, .localOnly, "local"),
    (.eyePointer, .fixed(.local(recordID: "eye:mlx-community/Qwen3.5-2B-4bit")), "eye:mlx-community/Qwen3.5-2B-4bit"),
]
let allowedKeys: Set<String> = ["roles", "pinned", "lastUsed", "added", "profiles", "verified", "migrated"]
for (role, value, wire) in roundTrips {
    ModelStore.set(role, choice: value)
    expect(ModelStore.choice(for: role) == value, "ModelStore round-trips \(wire)")
    expect((saved()["roles"] as? [String: String])?[role.id] == wire, "models.json stores \(wire) for \(role.id)")
    expect(Set(saved().keys).isSubset(of: allowedKeys), "models.json adds no new top-level fields")
}
// Legacy eyeBrain two-part cloud format ("cloud:<id>|<model>") also decodes with nil effort.
expect(ModelChoice(saved: "cloud:acc-2|claude-haiku-4-5") == .fixed(.cloud(accountID: "acc-2", model: "claude-haiku-4-5", effort: nil)),
       "existing eyeBrain cloud:<id>|<model> format decodes cleanly")
// ModelChoice Codable round-trip.
let encodedChoice = try! JSONEncoder().encode(ModelChoice.fixed(.cloud(accountID: "acc-1", model: "m", effort: "low")))
expect((try? JSONDecoder().decode(ModelChoice.self, from: encodedChoice)) == .fixed(.cloud(accountID: "acc-1", model: "m", effort: "low")),
       "ModelChoice is Codable")

// ③ Unknown, malformed, or disallowed values fall back to the role's defaultChoice.
let badValues = ["", "auto", "auto:", "auto:ultra", "cloud:", "cloud:only-id", "cloud:|m|low", "cloud:a|b|c|d", "eye:", "future:foo", "garbage"]
for bad in badValues {
    expect(ModelChoice(saved: bad) == nil, "unknown value '\(bad)' fails to parse")
    let decoded = try! JSONDecoder().decode(ModelChoices.self, from: Data(#"{"roles": {"chat.judge": "\#(bad)", "eye.step": "\#(bad)", "eye.pointer": "\#(bad)"}}"#.utf8))
    expect(decoded.choice(for: .chatJudge) == .auto(.small) && decoded.choice(for: .eyeStep) == .localOnly && decoded.choice(for: .eyePointer) == .localOnly,
           "unknown value '\(bad)' falls back to each role's default")
}
let wrongKind = try! JSONDecoder().decode(ModelChoices.self, from: Data(#"{"roles": {"eye.pointer": "cloud:acc-1|m|low", "image.draw": "auto:small"}}"#.utf8))
expect(wrongKind.choice(for: .eyePointer) == .localOnly && wrongKind.choice(for: .imageDraw) == .localOnly,
       "cloud/auto choices on local-only roles fall back to localOnly")
let wrongEngine = try! JSONDecoder().decode(ModelChoices.self, from: Data(#"{"roles": {"eye.pointer": "image:x", "image.draw": "eye:y", "chat.judge": "image:z", "eye.step": "ollama:gemma4"}}"#.utf8))
expect(wrongEngine.choice(for: .eyePointer) == .localOnly && wrongEngine.choice(for: .imageDraw) == .localOnly
       && wrongEngine.choice(for: .chatJudge) == .auto(.small) && wrongEngine.choice(for: .eyeStep) == .localOnly,
       "a local model from an engine outside role.engines falls back to the role's default")

// ④ Current decoder (ModelChoices.init(from:)) reads a newly written models.json containing every new format without throwing.
ModelStore.set(.chatJudge, choice: .auto(.medium))
ModelStore.set(.eyeStep, choice: .fixed(.cloud(accountID: "acc-1", model: "claude-sonnet-4-6", effort: "low")))
ModelStore.set(.eyePointer, choice: .fixed(.local(recordID: "eye:mlx-community/Qwen3.5-2B-4bit")))
let writtenData = try! Data(contentsOf: ModelStore.file)
let decodedNew = try! JSONDecoder().decode(ModelChoices.self, from: writtenData)
expect(decodedNew.roles["chat.judge"] == "auto:medium"
       && decodedNew.roles["eye.step"] == "cloud:acc-1|claude-sonnet-4-6|low"
       && decodedNew.roles["eye.pointer"] == "eye:mlx-community/Qwen3.5-2B-4bit",
       "ModelChoices.init(from:) decodes the new models.json without throwing")
expect(decodedNew.choice(for: .chatJudge) == .auto(.medium)
       && decodedNew.choice(for: .eyeStep) == .fixed(.cloud(accountID: "acc-1", model: "claude-sonnet-4-6", effort: "low"))
       && decodedNew.choice(for: .eyePointer) == .fixed(.local(recordID: "eye:mlx-community/Qwen3.5-2B-4bit")),
       "re-decoded choices match what was saved")
// F6: the multiple choice's values. Shares are a softmax of the log-probabilities in the order asked; yes/no answers only
// when sure enough; an unsupported failure is told apart from a failed call.
let scores = ScreenScores(scores: [ScreenScore(candidate: "A", logProb: log(0.2)), ScreenScore(candidate: "B", logProb: log(0.6)),
                                   ScreenScore(candidate: "none", logProb: log(0.2))], prefillMS: 4, totalMS: 11)
expect(zip(scores.shares, [0.2, 0.6, 0.2]).allSatisfy { abs($0 - $1) < 1e-9 } && scores.best?.candidate == "B" && abs((scores.best?.share ?? 0) - 0.6) < 1e-9,
       "shares and the best candidate: \(scores.shares)")
expect(ScreenScores(scores: [], prefillMS: 0, totalMS: 0).shares.isEmpty && ScreenScores(scores: [], prefillMS: 0, totalMS: 0).best == nil, "nothing scored")
let sure = ScreenYesNo(yes: 0.95, prefillMS: 1, totalMS: 2), unsure = ScreenYesNo(yes: 0.5, prefillMS: 1, totalMS: 2)
expect(sure.answer(sure: 0.9) == true && ScreenYesNo(yes: 0.05, prefillMS: 0, totalMS: 0).answer(sure: 0.9) == false && unsure.answer(sure: 0.8) == nil,
       "yes/no answers only when sure")
expect(ScreenFailure("x", unsupported: true).unsupported && !ScreenFailure("x").unsupported && ScreenFailure("x") != ScreenFailure("x", unsupported: true),
       "unsupported is its own failure")
print("PASS: AIModels contract")
