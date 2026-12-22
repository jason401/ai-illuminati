import Foundation
import AppKit
import AIAccounts
import AIModels
@testable import AIRuntime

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
