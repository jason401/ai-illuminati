import Foundation
import AIAccounts
import AILocalization
import AIModels

// What AIRuntime's engines have on disk, as records of the one model list (AIModels). Each source reads the files the
// engine itself reads (Ollama manifests, the Hugging Face cache, picture manifests, the venv folders) without
// starting anything, so a scan is safe while a model runs. The App registers them at start (`registerAll`).
public enum ModelSources {
    public static func registerAll() {
        ModelStore.register("ollama", ollama)
        ModelStore.register("mlx", huggingFace)
        ModelStore.register("image", images)
        ModelStore.register("server", servers)
        ModelStore.register("venv", venvs)
        ModelStore.register("system", system)
    }

    /// Notes a use of the model a local account runs (Ollama or an MLX server; other servers are not in the list).
    static func touch(_ account: Account) {
        guard account.provider == .ollama, let model = account.model, !model.isEmpty else { return }
        if account.server == nil { ModelStore.touch(ModelRecord.id(.ollama, model)) }
        else if MLXCluster.isMLX(account) { ModelStore.touch(ModelRecord.id(.mlx, model)) }
    }

    /// Deletes a model's files with its engine's own way (Ollama, `hf cache rm`, the picture folder, the venv helper).
    /// nil when gone, else why not. The list entry stays for a model the user added (it can be got again).
    public static func remove(_ record: ModelRecord) -> String? {
        switch record.engine {
        case .ollama: return LocalModel.delete(record.name) ? nil : L("Ollama가 지우지 못했어요. Ollama가 켜져 있는지 확인해 주세요.", "Ollama could not delete it. Check that Ollama is running.")
        case .mlx: return MLXCluster.remove(record.name, pair: false)
        case .eye:
            if EyeEngine.isOn && EyeEngine.model == record.name { return L("Eye가 이 모델로 켜져 있어요. 먼저 꺼 주세요.", "Eye is on with this model; turn it off first.") }
            return MLXCluster.remove(record.name, pair: false)
        case .image: return ImageEngine.remove(record.name)
        case .venv: return MLXCluster.removeVenv(record.name)
        case .server, .system, .audio: return L("이 앱이 지우는 모델이 아니에요.", "This app does not delete this model.")
        }
    }

    static func ollama() -> [ModelRecord] {
        (LocalStorage.ollamaOnDisk() ?? []).map { m in
            let vision = m.capabilities?.contains("vision") ?? LocalModel.catalog.first { LocalModel.same($0.name, m.name) }?.vision ?? false
            return ModelRecord(engine: .ollama, name: m.name, title: LocalModel.title(for: m.name), tasks: vision ? [.chat, .vision] : [.chat],
                               bytes: m.bytes, path: LocalStorage.ollamaPath, installed: true)
        }
    }

    /// The Hugging Face cache: Eye's models (the eye list, installed or not, so a role can pick one to get) and every
    /// other repo with a config as an MLX text model. Picture originals are removed after conversion, so none show.
    static func huggingFace() -> [ModelRecord] {
        let eye = EyeEngine.choices
        var list = eye.map { repo -> ModelRecord in
            let p = EyeEngine.profile(repo)
            return ModelRecord(engine: .eye, name: repo, title: LocalServer.title(for: repo), tasks: [.vision, .eyeAction],
                               bytes: hubBytes(repo), path: hubFolder(repo), installed: EyeEngine.modelReady(repo),
                               status: p.measured ? .verified : .experimental, profile: p.values)
        }
        let catalog = Set(MLXCluster.catalog.map(\.repo))
        for repo in hubRepos() where !eye.contains(repo) {
            list.append(ModelRecord(engine: .mlx, name: repo, title: LocalServer.title(for: repo), tasks: [.chat], bytes: hubBytes(repo),
                                    path: hubFolder(repo), installed: hubComplete(repo),
                                    status: catalog.contains(repo) ? .verified : .experimental))
        }
        return list
    }

    static func images() -> [ModelRecord] {
        ImageEngine.installed().map { m in
            var tasks: Set<ModelRecord.Task> = [.imageDraw]
            if m.edits { tasks.insert(.imageEdit) }
            return ModelRecord(engine: .image, name: m.repo, title: m.title, tasks: tasks, bytes: Int64(m.gb * 1e9),
                               path: ImageEngine.folder + "/" + m.repo.replacingOccurrences(of: "/", with: "--"), installed: true,
                               status: m.supported ? .verified : .unsupported)
        }
    }

    /// Local servers the user added to Illuminati (not MLX): their files are the server's own, so they are listed with
    /// what uses them and never deleted here.
    static func servers() -> [ModelRecord] {
        var seen = Set<String>()
        return Illuminati.models.filter { $0.server != nil && !MLXCluster.isMLX(Illuminati.resolved($0)) && seen.insert($0.model).inserted }.map { spec in
            ModelRecord(engine: .server, name: spec.model, title: spec.title, tasks: [.chat], path: spec.server, installed: true, removable: false)
        }
    }

    /// The Python environments the engines run in (mlx_cluster.py makes them): disk that no model row showed before.
    static func venvs() -> [ModelRecord] {
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: MLXCluster.home)) ?? []).sorted()
        return names.filter { $0.hasPrefix("venv-") || $0.hasPrefix("eye-venv-") }.map { name in
            let path = MLXCluster.home + "/" + name
            return ModelRecord(engine: .venv, name: name, title: MLXCluster.versionName(name), tasks: [.runtime], bytes: folderBytes(path),
                               path: path, installed: FileManager.default.fileExists(atPath: path + "/.ready"))
        }
    }

    /// Apple's speech recognition (Eye's ears): the OS owns it, so it is shown and never deleted here.
    static func system() -> [ModelRecord] {
        [ModelRecord(engine: .system, name: "apple-speech", title: L("Apple 음성 인식", "Apple speech recognition"), tasks: [.stt],
                     installed: true, removable: false)]
    }

    // MARK: Disk

    static func hubFolder(_ repo: String) -> String { MLXCluster.hub + "/models--" + repo.replacingOccurrences(of: "/", with: "--") }
    /// Repos with a config in a snapshot (mlx_cluster.py `models()` reads the same).
    static func hubRepos() -> [String] {
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: MLXCluster.hub)) ?? []).sorted()
        return names.filter { $0.hasPrefix("models--") }.compactMap { name in
            let snapshots = MLXCluster.hub + "/" + name + "/snapshots"
            let found = ((try? FileManager.default.contentsOfDirectory(atPath: snapshots)) ?? [])
                .contains { FileManager.default.fileExists(atPath: snapshots + "/" + $0 + "/config.json") }
            guard found else { return nil }
            let rest = String(name.dropFirst("models--".count))
            guard let cut = rest.range(of: "--") else { return rest }
            return rest.replacingCharacters(in: cut, with: "/")
        }
    }
    static func hubBytes(_ repo: String) -> Int64? {
        let blobs = hubFolder(repo) + "/blobs"
        return FileManager.default.fileExists(atPath: blobs) ? folderBytes(blobs) : nil
    }
    /// A download that stopped leaves `.incomplete` blobs.
    static func hubComplete(_ repo: String) -> Bool {
        let blobs = (try? FileManager.default.contentsOfDirectory(atPath: hubFolder(repo) + "/blobs")) ?? []
        return !blobs.contains { $0.hasSuffix(".incomplete") }
    }
    static func folderBytes(_ path: String) -> Int64 {
        guard let e = FileManager.default.enumerator(at: URL(fileURLWithPath: path), includingPropertiesForKeys: [.totalFileAllocatedSizeKey, .isSymbolicLinkKey]) else { return 0 }
        var total: Int64 = 0
        for case let url as URL in e {
            guard let v = try? url.resourceValues(forKeys: [.totalFileAllocatedSizeKey, .isSymbolicLinkKey]), v.isSymbolicLink != true else { continue }
            total += Int64(v.totalFileAllocatedSize ?? 0)
        }
        return total
    }
}
