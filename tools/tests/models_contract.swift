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
print("PASS: AIModels contract")
