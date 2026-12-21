import Foundation
import Darwin
import AIAccounts
import AILocalization

// Where local models (Ollama and Hugging Face / MLX) live on disk, managed as symlinks from the default folders
// (<home>/.ollama/models, <home>/.cache/huggingface/hub) to one root folder chosen by the user (<root>/ollama,
// <root>/huggingface-hub). No path is saved in UserDefaults: readlink is the source of truth, so Ollama.app,
// `ollama serve`, MLX two-Mac ranks and future downloads all follow it. Model paths are never auto-created outside an
// explicit move or return.
public enum LocalStorage {
    public enum Kind: String, CaseIterable {
        case ollama, hub
        var subname: String { self == .ollama ? "ollama" : "huggingface-hub" }
        var backupPrefix: String { self == .ollama ? "models.bak-" : "hub.bak-" }
        var externalBackupPrefix: String { subname + ".bak-" }
    }

    public enum State: Equatable {
        case `internal`
        case external(target: String, volume: String)
        case missing(target: String, volume: String)
        case custom(reason: String)
    }

    public struct Entry: Equatable {
        public let kind: Kind
        public let state: State
        public let bytes: Int64
        public let freeBytes: Int64?
    }

    public struct Backup: Equatable {
        public let path: String
        public let bytes: Int64
    }

    public struct Status: Equatable {
        public let ollama: Entry
        public let hub: Entry
        public let backups: [Backup]

        public var totalBytes: Int64 { ollama.bytes + hub.bytes }
        public var backupBytes: Int64 { backups.reduce(0) { $0 + $1.bytes } }
        public var isExternal: Bool {
            if case .external = ollama.state { return true }
            if case .external = hub.state { return true }
            return false
        }
        public var missingVolume: String? {
            if case .missing(_, let v) = ollama.state { return v }
            if case .missing(_, let v) = hub.state { return v }
            return nil
        }
        public var customReason: String? {
            if case .custom(let r) = ollama.state { return r }
            if case .custom(let r) = hub.state { return r }
            return nil
        }
        public var freeBytes: Int64? {
            if case .external = ollama.state { return ollama.freeBytes }
            if case .external = hub.state { return hub.freeBytes }
            return ollama.freeBytes ?? hub.freeBytes
        }
        public var displayLocation: String {
            if let v = missingVolume { return L("외장 · 연결 안 됨 (\(v))", "External · not connected (\(v))") }
            if customReason != nil { return L("Ollama 설정에서 지정됨", "Set in Ollama") }
            for entry in [ollama, hub] {
                if case .external(let target, let volume) = entry.state {
                    return LocalStorage.shortExternalPath(target, volume: volume)
                }
            }
            return L("내장 SSD", "Internal SSD")
        }
    }

    public struct Progress: Equatable {
        public let step: String
        public let copiedBytes: Int64
        public let totalBytes: Int64
        public let fraction: Double?
    }

    public struct MoveResult: Equatable {
        public let error: String?
        public let externalBackups: [String]
    }

    static let minFreeMarginBytes: Int64 = 15 * (1 << 30)   // 15 GiB, same as mlx_cluster.py pull

    static var ollamaPath: String { AccountStore.home + "/.ollama/models" }
    static var hubPath: String { MLXCluster.hub }
    static func defaultPath(for kind: Kind) -> String { kind == .ollama ? ollamaPath : hubPath }

    // Internal test hooks (never public; tests access module internals directly).
    static var envForTests: [String: String]?
    static var launchctlForTests: String??   // nil: real lookup (real home only); .some(nil): unset; .some(v): value
    static var freeBytesForTests: ((String) -> Int64?)?
    static var fsTypeForTests: ((String) -> String?)?
    static var isLocalVolumeForTests: ((String) -> Bool?)?
    static var failSwapForTests: ((Kind) -> Bool)?
    static var postSwapVerifyForTests: (() -> String?)?

    private static var isRealHome: Bool {
        URL(fileURLWithPath: AccountStore.home).standardizedFileURL.path
            == FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path
    }
    private static let moveLock = NSLock()
    private static var isMoving = false

    // MARK: Reading state

    public static func status(ollamaModelCount: Int? = nil) -> Status {
        let ollama = entry(for: .ollama, ollamaModelCount: ollamaModelCount)
        let hub = entry(for: .hub, ollamaModelCount: nil)
        return Status(ollama: ollama, hub: hub, backups: findBackups(ollama: ollama.state, hub: hub.state))
    }

    // Fast filesystem-only guard for LocalModel.ensureServer / ask / pull / LocalModelStore.start.
    public static func ollamaMissingReason() -> String? {
        // lstat first: only a dangling link needs the slower OLLAMA_MODELS lookup (launchctl).
        guard let target = symlinkTarget(atPath: ollamaPath) else { return nil }
        let resolved = resolveRelativeSymlink(target, relativeTo: ollamaPath)
        guard !exists(atPath: resolved), ollamaModelsEnv() == nil else { return nil }
        let volume = volumeName(fromTarget: resolved)
        return L("모델 폴더가 있는 외장 디스크(\(volume))가 연결돼 있지 않아요.",
                 "The external disk (\(volume)) holding your model folder is not connected.")
    }

    // True when <home>/.ollama/models/manifests has at least one manifest file (following a live symlink).
    public static func hasOllamaManifests() -> Bool {
        let manifests = ollamaPath + "/manifests"
        guard let resolved = liveDirectory(atPath: manifests) else { return false }
        return hasAnyRegularFile(under: resolved)
    }

    // Ollama's models read from its manifests while it is off (sizes of the layers each one uses), so the installed list
    // still shows them: "registry.ollama.ai/library/qwen3/8b" → "qwen3:8b", another registry keeps its path. nil: no folder.
    public static func ollamaOnDisk() -> [LocalModel.Installed]? {
        guard let root = liveDirectory(atPath: ollamaPath + "/manifests"), let files = regularFiles(under: root) else { return nil }
        return files.sorted().compactMap { file in
            guard let data = FileManager.default.contents(atPath: file),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
            let parts = file.dropFirst(root.count + 1).split(separator: "/").map(String.init)
            guard parts.count >= 3 else { return nil }
            let path = parts[0] == "registry.ollama.ai" && parts[1] == "library" ? parts[2..<(parts.count - 1)] : parts[0..<(parts.count - 1)]
            let layers = (json["layers"] as? [[String: Any]] ?? []) + [json["config"] as? [String: Any] ?? [:]]
            let bytes = layers.reduce(Int64(0)) { $0 + ((($1["size"] as? NSNumber)?.int64Value) ?? 0) }
            return LocalModel.Installed(name: path.joined(separator: "/") + ":" + parts[parts.count - 1], bytes: bytes, capabilities: nil)
        }
    }

    // True when either model path's symlink target sits on the volume mounted at `mountPath`.
    public static func usesVolume(_ mountPath: String) -> Bool {
        let mount = canonicalPath(mountPath)
        guard !mount.isEmpty else { return false }
        let prefix = mount.hasSuffix("/") ? mount : mount + "/"
        for kind in Kind.allCases {
            guard let raw = symlinkTarget(atPath: defaultPath(for: kind)) else { continue }
            let target = canonicalPath(resolveRelativeSymlink(raw, relativeTo: defaultPath(for: kind)))
            if target == mount || target.hasPrefix(prefix) { return true }
        }
        return false
    }

    // After a volume mounts: if Ollama started before the disk appeared (0 models listed, manifests exist), restart it.
    @discardableResult
    public static func restartOllamaIfNeeded(stopOllamaApp: (() -> Bool)? = nil, startOllamaApp: (() -> Bool)? = nil) -> Bool {
        guard ollamaMissingReason() == nil,
              let models = LocalModel.installedModels(timeout: 1), models.isEmpty,
              hasOllamaManifests() else { return false }
        LocalModel.stopManagedServer()
        if let stopOllamaApp, !stopOllamaApp() { return false }
        return startOllamaApp?() ?? LocalModel.ensureServer()
    }

    // Space check before `ollama pull` (model size + 15 GiB on the volume holding Ollama's models).
    static func pullSpaceFailure(model: String) -> String? {
        let sizeGB = LocalModel.catalog.first { LocalModel.same($0.name, model) }?.sizeGB
            ?? LocalModel.downloadGB(model, timeout: 4) ?? 0
        return pullSpaceFailure(downloadGB: sizeGB)
    }

    static func pullSpaceFailure(downloadGB: Double) -> String? {
        guard let free = freeBytes(for: .ollama) else { return nil }
        let modelBytes = Int64((max(0, downloadGB) * 1_073_741_824).rounded(.up))
        let required = modelBytes + minFreeMarginBytes
        if free < required {
            let freeGB = Double(free) / 1_073_741_824
            let needGB = Double(required) / 1_073_741_824
            return L(String(format: "디스크가 모자라요: 받은 뒤 15GB 이상 남아야 해요 (지금 %.0fGB 남음, 필요 %.0fGB).", freeGB, needGB),
                     String(format: "Not enough disk space: at least 15 GB must stay free after downloading (%.0f GB free now, %.0f GB needed).", freeGB, needGB))
        }
        return nil
    }

    static func effectiveVolumePath(for kind: Kind) -> String {
        let path = defaultPath(for: kind)
        if let raw = symlinkTarget(atPath: path) {
            let resolved = resolveRelativeSymlink(raw, relativeTo: path)
            if exists(atPath: resolved) { return resolved }
        }
        return nearestExistingAncestor(of: path) ?? AccountStore.home
    }

    static func freeBytes(for kind: Kind) -> Int64? {
        let path = defaultPath(for: kind)
        if let raw = symlinkTarget(atPath: path) {
            let resolved = resolveRelativeSymlink(raw, relativeTo: path)
            guard exists(atPath: resolved) else { return nil }
            return freeBytes(atPath: resolved)
        }
        return freeBytes(atPath: nearestExistingAncestor(of: path) ?? AccountStore.home)
    }

    static func freeBytes(atPath path: String) -> Int64? {
        if let hook = freeBytesForTests { return hook(path) }
        guard let existing = nearestExistingAncestor(of: path) else { return nil }
        let url = URL(fileURLWithPath: existing)
        guard let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey]) else { return nil }
        if let v = values.volumeAvailableCapacityForImportantUsage { return v }
        return values.volumeAvailableCapacity.map(Int64.init)
    }

    public static func formatBytes(_ bytes: Int64) -> String {
        let tb = 1_000_000_000_000.0, gb = 1_000_000_000.0, mb = 1_000_000.0
        let value = Double(max(0, bytes))
        if value >= tb { return String(format: "%.1fTB", value / tb) }
        if value >= gb { return String(format: "%.1fGB", value / gb) }
        if value >= mb { return String(format: "%.0fMB", value / mb) }
        return value == 0 ? "0GB" : "<1MB"
    }

    private static func entry(for kind: Kind, ollamaModelCount: Int?) -> Entry {
        let path = defaultPath(for: kind)
        if kind == .ollama, let envPath = ollamaModelsEnv() {
            return Entry(kind: kind, state: .custom(reason: L("환경 변수 OLLAMA_MODELS(\(envPath))가 지정돼 있어요.", "OLLAMA_MODELS is set to \(envPath).")),
                         bytes: directoryBytes(atPath: envPath), freeBytes: freeBytes(atPath: envPath))
        }
        if let raw = symlinkTarget(atPath: path) {
            let resolved = resolveRelativeSymlink(raw, relativeTo: path)
            let volume = volumeName(fromTarget: resolved)
            guard exists(atPath: resolved) else {
                return Entry(kind: kind, state: .missing(target: resolved, volume: volume), bytes: 0, freeBytes: nil)
            }
            if kind == .ollama, let count = ollamaModelCount, count > 0, !hasOllamaManifests() {
                return Entry(kind: kind, state: .custom(reason: L("Ollama가 다른 폴더를 쓰는 중이에요 (목록에 모델이 있지만 기본 폴더가 비어 있음).", "Ollama is using another folder (models are listed, but the default folder is empty).")),
                             bytes: directoryBytes(atPath: resolved), freeBytes: freeBytes(atPath: resolved))
            }
            return Entry(kind: kind, state: .external(target: resolved, volume: volume),
                         bytes: directoryBytes(atPath: resolved), freeBytes: freeBytes(atPath: resolved))
        }
        if kind == .ollama, let count = ollamaModelCount, count > 0, !hasOllamaManifests() {
            return Entry(kind: kind, state: .custom(reason: L("Ollama가 다른 폴더를 쓰는 중이에요 (목록에 모델이 있지만 기본 폴더가 비어 있음).", "Ollama is using another folder (models are listed, but the default folder is empty).")),
                         bytes: directoryBytes(atPath: path), freeBytes: freeBytes(atPath: path))
        }
        return Entry(kind: kind, state: .internal, bytes: directoryBytes(atPath: path), freeBytes: freeBytes(atPath: path))
    }

    // MARK: Moving to an external folder

    public static func move(to root: URL, cancellation: DebateCancellation? = nil,
                            stopOllamaApp: (() -> Bool)? = nil, startOllamaApp: (() -> Bool)? = nil,
                            progress: ((Progress) -> Void)? = nil) -> MoveResult {
        guard acquireMoveLock() else {
            return MoveResult(error: L("이미 모델 폴더를 옮기는 중이에요.", "A model folder move is already in progress."), externalBackups: [])
        }
        defer { releaseMoveLock() }

        let before = status(ollamaModelCount: nil)
        if let reason = before.customReason { return MoveResult(error: reason, externalBackups: []) }
        if let volume = before.missingVolume {
            return MoveResult(error: L("외장 디스크(\(volume))가 연결돼 있지 않아요. 먼저 연결해 주세요.", "The external disk (\(volume)) is not connected. Connect it first."), externalBackups: [])
        }
        if let why = activeWorkFailure() { return MoveResult(error: why, externalBackups: []) }

        let rootPath = canonicalPath(root.path)
        let needed = before.totalBytes
        if let why = validateDestination(rootPath: rootPath, neededBytes: needed, current: before) {
            return MoveResult(error: why, externalBackups: [])
        }

        let wasOllamaRunning = isRealHome && LocalModel.installedModels(timeout: 1) != nil
        let beforeOllamaCount = wasOllamaRunning ? (LocalModel.installedModels(timeout: 2)?.count ?? 0) : 0
        progress?(Progress(step: L("실행 중인 모델 정리 중…", "Stopping running models…"), copiedBytes: 0, totalBytes: needed, fraction: nil))
        if let why = stopAllLocalEngines(stopOllamaApp: stopOllamaApp) {
            return MoveResult(error: why, externalBackups: [])
        }
        if cancellation?.isCancelled == true { return MoveResult(error: L("취소했어요.", "Cancelled."), externalBackups: []) }

        // Spotlight exclusion at the chosen root so macOS does not index multi-GB model blobs.
        let neverIndex = rootPath + "/.metadata_never_index"
        if !FileManager.default.fileExists(atPath: neverIndex) {
            FileManager.default.createFile(atPath: neverIndex, contents: Data())
        }

        let targets: [(kind: Kind, src: String?, partial: String, final: String, oldSymlink: String?)] = Kind.allCases.map { kind in
            let def = defaultPath(for: kind)
            let oldLink = symlinkTarget(atPath: def).map { resolveRelativeSymlink($0, relativeTo: def) }
            let srcReal = liveDirectory(atPath: def)
            return (kind, srcReal, rootPath + "/" + kind.subname + ".partial", rootPath + "/" + kind.subname, oldLink)
        }

        // Remove stale .partial folders from an earlier aborted move.
        for t in targets { try? FileManager.default.removeItem(atPath: t.partial) }
        func cleanPartials() { for t in targets { try? FileManager.default.removeItem(atPath: t.partial) } }

        // Copy each existing directory into `<root>/<subname>.partial`, preserving symlinks.
        var completedBytes: Int64 = 0
        for t in targets {
            if cancellation?.isCancelled == true {
                cleanPartials()
                return MoveResult(error: L("취소했어요.", "Cancelled."), externalBackups: [])
            }
            if let src = t.src {
                let itemBytes = directoryBytes(atPath: src)
                let label = t.kind == .ollama ? L("Ollama 모델 복사 중…", "Copying Ollama models…") : L("MLX/Hugging Face 모델 복사 중…", "Copying MLX / Hugging Face models…")
                if let why = copyWithDitto(from: src, to: t.partial, baseBytes: completedBytes, totalBytes: needed, label: label, cancellation: cancellation, progress: progress) {
                    cleanPartials()
                    return MoveResult(error: why, externalBackups: [])
                }
                completedBytes += itemBytes
            } else {
                do { try FileManager.default.createDirectory(atPath: t.partial, withIntermediateDirectories: true) }
                catch {
                    cleanPartials()
                    return MoveResult(error: L("대상 폴더를 만들지 못했어요: \(error.localizedDescription)", "Could not create the destination folder: \(error.localizedDescription)"), externalBackups: [])
                }
            }
        }

        // Verify file counts, bytes, Ollama manifests→blobs and HF snapshot symlinks.
        progress?(Progress(step: L("복사본 검증 중…", "Verifying copy…"), copiedBytes: needed, totalBytes: needed, fraction: 0.99))
        for t in targets {
            if let src = t.src, let why = verifyCopy(source: src, destination: t.partial, kind: t.kind) {
                cleanPartials()
                return MoveResult(error: why, externalBackups: [])
            }
        }

        // Swap with full rollback on any failure.
        progress?(Progress(step: L("폴더 교체 중…", "Switching folders…"), copiedBytes: needed, totalBytes: needed, fraction: 1))
        let stamp = backupStamp()
        var undo: [() -> Void] = []
        var externalBackups: [String] = []
        func rollback() {
            for step in undo.reversed() { step() }
            cleanPartials()
        }

        let fm = FileManager.default
        for t in targets {
            do {
                if exists(atPath: t.final) { try fm.removeItem(atPath: t.final) }
                try fm.moveItem(atPath: t.partial, toPath: t.final)
                undo.append { try? fm.removeItem(atPath: t.final) }

                let def = defaultPath(for: t.kind)
                let parent = (def as NSString).deletingLastPathComponent
                if !fm.fileExists(atPath: parent) {
                    try fm.createDirectory(atPath: parent, withIntermediateDirectories: true)
                }

                if let oldLink = t.oldSymlink {
                    try fm.removeItem(atPath: def)
                    undo.append {
                        try? fm.removeItem(atPath: def)
                        try? fm.createSymbolicLink(atPath: def, withDestinationPath: oldLink)
                    }
                    // Rename old external folder to `.bak-<stamp>` if it was on another location and writable.
                    let oldBak = uniqueBackupPath(base: oldLink + ".bak-" + stamp)
                    if (try? fm.moveItem(atPath: oldLink, toPath: oldBak)) != nil {
                        externalBackups.append(oldBak)
                        undo.append { try? fm.moveItem(atPath: oldBak, toPath: oldLink) }
                    }
                } else if exists(atPath: def) {
                    let bak = uniqueBackupPath(base: parent + "/" + t.kind.backupPrefix + stamp)
                    try fm.moveItem(atPath: def, toPath: bak)
                    undo.append {
                        try? fm.removeItem(atPath: def)
                        try? fm.moveItem(atPath: bak, toPath: def)
                    }
                } else {
                    undo.append { try? fm.removeItem(atPath: def) }
                }

                if failSwapForTests?(t.kind) == true {
                    throw NSError(domain: "LocalStorage", code: 1, userInfo: [NSLocalizedDescriptionKey: L("테스트 교체 실패", "Simulated swap failure")])
                }
                try fm.createSymbolicLink(atPath: def, withDestinationPath: t.final)
            } catch {
                rollback()
                return MoveResult(error: L("폴더 교체에 실패해 원래대로 되돌렸어요: \(error.localizedDescription)", "Could not switch folders and restored the originals: \(error.localizedDescription)"), externalBackups: [])
            }
        }

        if let why = postSwapVerify(wasOllamaRunning: wasOllamaRunning, beforeOllamaCount: beforeOllamaCount, startOllamaApp: startOllamaApp) {
            undoSwap(rollback, wasOllamaRunning: wasOllamaRunning, stopOllamaApp: stopOllamaApp, startOllamaApp: startOllamaApp)
            return MoveResult(error: why, externalBackups: [])
        }

        rememberBackups(externalBackups)
        return MoveResult(error: nil, externalBackups: externalBackups)
    }

    // MARK: Returning to internal SSD

    public static func returnToInternal(cancellation: DebateCancellation? = nil,
                                        stopOllamaApp: (() -> Bool)? = nil, startOllamaApp: (() -> Bool)? = nil,
                                        progress: ((Progress) -> Void)? = nil) -> MoveResult {
        guard acquireMoveLock() else {
            return MoveResult(error: L("이미 모델 폴더를 옮기는 중이에요.", "A model folder move is already in progress."), externalBackups: [])
        }
        defer { releaseMoveLock() }

        let before = status(ollamaModelCount: nil)
        if let reason = before.customReason { return MoveResult(error: reason, externalBackups: []) }
        if let volume = before.missingVolume {
            return MoveResult(error: L("외장 디스크(\(volume))가 연결돼 있지 않아요. 먼저 연결해 주세요.", "The external disk (\(volume)) is not connected. Connect it first."), externalBackups: [])
        }
        guard before.isExternal else {
            return MoveResult(error: L("이미 내장 SSD에 있어요.", "Models are already on the internal SSD."), externalBackups: [])
        }
        if let why = activeWorkFailure() { return MoveResult(error: why, externalBackups: []) }

        var moving: [(kind: Kind, externalTarget: String, bytes: Int64)] = []
        if case .external(let t, _) = before.ollama.state { moving.append((.ollama, t, before.ollama.bytes)) }
        if case .external(let t, _) = before.hub.state { moving.append((.hub, t, before.hub.bytes)) }
        let needed = moving.reduce(Int64(0)) { $0 + $1.bytes }

        if let free = freeBytes(atPath: AccountStore.home), free < needed + minFreeMarginBytes {
            return MoveResult(error: L("내장 SSD 공간이 모자라요 (남은 공간 \(formatBytes(free)), 필요 \(formatBytes(needed + minFreeMarginBytes))).",
                                       "Not enough free space on the internal SSD (\(formatBytes(free)) free, \(formatBytes(needed + minFreeMarginBytes)) needed)."),
                              externalBackups: [])
        }

        let wasOllamaRunning = isRealHome && LocalModel.installedModels(timeout: 1) != nil
        let beforeOllamaCount = wasOllamaRunning ? (LocalModel.installedModels(timeout: 2)?.count ?? 0) : 0
        progress?(Progress(step: L("실행 중인 모델 정리 중…", "Stopping running models…"), copiedBytes: 0, totalBytes: needed, fraction: nil))
        if let why = stopAllLocalEngines(stopOllamaApp: stopOllamaApp) {
            return MoveResult(error: why, externalBackups: [])
        }
        if cancellation?.isCancelled == true { return MoveResult(error: L("취소했어요.", "Cancelled."), externalBackups: []) }

        let partials = moving.map { ($0.kind, $0.externalTarget, defaultPath(for: $0.kind) + ".partial", $0.bytes) }
        func cleanPartials() { for p in partials { try? FileManager.default.removeItem(atPath: p.2) } }
        cleanPartials()

        var completedBytes: Int64 = 0
        for item in partials {
            if cancellation?.isCancelled == true {
                cleanPartials()
                return MoveResult(error: L("취소했어요.", "Cancelled."), externalBackups: [])
            }
            let label = item.0 == .ollama ? L("Ollama 모델 내장으로 복사 중…", "Copying Ollama models back…") : L("MLX/Hugging Face 모델 내장으로 복사 중…", "Copying MLX / Hugging Face models back…")
            if let why = copyWithDitto(from: item.1, to: item.2, baseBytes: completedBytes, totalBytes: needed, label: label, cancellation: cancellation, progress: progress) {
                cleanPartials()
                return MoveResult(error: why, externalBackups: [])
            }
            completedBytes += item.3
        }

        progress?(Progress(step: L("복사본 검증 중…", "Verifying copy…"), copiedBytes: needed, totalBytes: needed, fraction: 0.99))
        for item in partials {
            if let why = verifyCopy(source: item.1, destination: item.2, kind: item.0) {
                cleanPartials()
                return MoveResult(error: why, externalBackups: [])
            }
        }

        progress?(Progress(step: L("내장 폴더로 교체 중…", "Switching back to internal…"), copiedBytes: needed, totalBytes: needed, fraction: 1))
        let stamp = backupStamp()
        let fm = FileManager.default
        var undo: [() -> Void] = []
        var externalBackups: [String] = []
        func rollback() {
            for step in undo.reversed() { step() }
            cleanPartials()
        }

        for item in partials {
            let def = defaultPath(for: item.0)
            do {
                if failSwapForTests?(item.0) == true {
                    throw NSError(domain: "LocalStorage", code: 1, userInfo: [NSLocalizedDescriptionKey: L("테스트 교체 실패", "Simulated swap failure")])
                }
                try fm.removeItem(atPath: def)
                undo.append {
                    try? fm.removeItem(atPath: def)
                    try? fm.createSymbolicLink(atPath: def, withDestinationPath: item.1)
                }
                try fm.moveItem(atPath: item.2, toPath: def)
                let extBak = uniqueBackupPath(base: item.1 + ".bak-" + stamp)
                if (try? fm.moveItem(atPath: item.1, toPath: extBak)) != nil {
                    externalBackups.append(extBak)
                    undo.append { try? fm.moveItem(atPath: extBak, toPath: item.1) }
                }
            } catch {
                rollback()
                return MoveResult(error: L("내장 복원에 실패해 원래대로 되돌렸어요: \(error.localizedDescription)", "Could not switch back and restored the symlinks: \(error.localizedDescription)"), externalBackups: [])
            }
        }

        if let why = postSwapVerify(wasOllamaRunning: wasOllamaRunning, beforeOllamaCount: beforeOllamaCount, startOllamaApp: startOllamaApp) {
            undoSwap(rollback, wasOllamaRunning: wasOllamaRunning, stopOllamaApp: stopOllamaApp, startOllamaApp: startOllamaApp)
            return MoveResult(error: why, externalBackups: [])
        }

        rememberBackups(externalBackups)
        return MoveResult(error: nil, externalBackups: externalBackups)
    }

    // MARK: Deleting previous copies (.bak-*)

    // Permanently deletes `.bak-*` copies (not Trash, so disk space is actually freed).
    public static func deleteBackups() -> (freedBytes: Int64, error: String?) {
        let current = status(ollamaModelCount: nil)
        var freed: Int64 = 0
        for backup in current.backups {
            do {
                try FileManager.default.removeItem(atPath: backup.path)
                freed += backup.bytes
            } catch {
                return (freed, L("이전 사본을 지우지 못했어요: \(error.localizedDescription)", "Could not delete previous copy: \(error.localizedDescription)"))
            }
        }
        return (freed, nil)
    }

    // MARK: Validation, copying and verification (internal for tests)

    static func validateDestination(rootPath: String, neededBytes: Int64, current: Status) -> String? {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: rootPath, isDirectory: &isDir), isDir.boolValue else {
            return L("고른 폴더가 없거나 폴더가 아니에요.", "The chosen path does not exist or is not a folder.")
        }
        for kind in Kind.allCases {
            let def = canonicalPath(defaultPath(for: kind))
            if rootPath == def || rootPath.hasPrefix(def + "/") || def.hasPrefix(rootPath + "/") {
                return L("모델 폴더 자신이나 그 상위·하위 폴더로는 옮길 수 없어요.", "Cannot move into the model folder itself, or its parent or subfolder.")
            }
            if let existingTarget = symlinkTarget(atPath: defaultPath(for: kind)) {
                let target = canonicalPath(resolveRelativeSymlink(existingTarget, relativeTo: defaultPath(for: kind)))
                let destSub = canonicalPath(rootPath + "/" + kind.subname)
                if target == destSub {
                    return L("이미 이 폴더에 저장돼 있어요.", "Models are already stored in this folder.")
                }
            }
            let destSub = rootPath + "/" + kind.subname
            var st = stat()
            if lstat(destSub, &st) == 0 {
                // A file, a link (even a dangling one) or an unreadable folder would be replaced after a long copy.
                let contents = (st.st_mode & S_IFMT) == S_IFDIR
                    ? (try? FileManager.default.contentsOfDirectory(atPath: destSub))?.filter { $0 != ".DS_Store" } : nil
                if contents?.isEmpty != true {
                    return L("고른 폴더 안에 이미 '\(kind.subname)' 폴더가 비어 있지 않아요. 새 폴더를 골라 주세요.",
                             "The chosen folder already has a non-empty “\(kind.subname)” folder. Please choose an empty folder.")
                }
            }
        }
        if let fs = filesystemType(atPath: rootPath)?.lowercased(), !["apfs", "hfs"].contains(fs) {
            return L("APFS 또는 Mac OS 확장(HFS+) 디스크만 쓸 수 있어요 (지금 형식: \(fs)). exFAT은 심볼릭 링크를 지원하지 않아 MLX 모델이 깨져요.",
                     "Only APFS or Mac OS Extended (HFS+) disks are supported (this disk is \(fs)). exFAT does not support symbolic links, which breaks MLX models.")
        }
        if isLocalVolume(atPath: rootPath) == false {
            return L("이 Mac에 직접 연결된 디스크만 쓸 수 있어요 (네트워크 드라이브는 안 돼요).",
                     "Only disks connected directly to this Mac are supported (network drives cannot be used).")
        }
        if !FileManager.default.isWritableFile(atPath: rootPath) {
            return L("고른 폴더에 쓸 권한이 없어요.", "Cannot write to the chosen folder.")
        }
        if let free = freeBytes(atPath: rootPath), free < neededBytes + minFreeMarginBytes {
            return L("대상 디스크의 남은 공간이 모자라요 (남은 공간 \(formatBytes(free)), 필요 \(formatBytes(neededBytes + minFreeMarginBytes))).",
                     "Not enough free space on the destination disk (\(formatBytes(free)) free, \(formatBytes(neededBytes + minFreeMarginBytes)) needed).")
        }
        return nil
    }

    static func activeWorkFailure() -> String? {
        if LocalModel.answering {
            return L("로컬 모델이 답하는 중이에요. 답이 끝난 뒤 다시 시도해 주세요.", "A local model is answering right now. Try again after it finishes.")
        }
        if LocalModel.isPulling {
            return L("Ollama 모델을 받는 중이에요. 받기가 끝나거나 취소한 뒤 옮겨 주세요.", "An Ollama model download is in progress. Finish or cancel it before moving.")
        }
        if hasActiveMLXPull() {
            return L("MLX 모델을 받는 중이에요. 받기가 끝나거나 취소한 뒤 옮겨 주세요.", "An MLX model download is in progress. Finish or cancel it before moving.")
        }
        return nil
    }

    static func hasActiveMLXPull() -> Bool {
        let pullsDir = MLXCluster.home + "/pulls"
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: pullsDir) else { return false }
        for name in names where name.hasSuffix(".json") {
            let path = pullsDir + "/" + name
            guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
            // A stopped or failed pull keeps its "pulling" mark (the model counts as incomplete): only a live helper counts.
            guard (json["state"] as? String) == "pulling", let pid = (json["pid"] as? Int).map(Int32.init), pid > 0 else { continue }
            if let boot = json["boot"] as? Int, boot != bootTime() { continue }
            if kill(pid, 0) == 0 || errno == EPERM { return true }
        }
        return false
    }

    private static func bootTime() -> Int? {
        var tv = timeval(), size = MemoryLayout<timeval>.size
        guard sysctlbyname("kern.boottime", &tv, &size, nil, 0) == 0 else { return nil }
        return Int(tv.tv_sec)
    }

    private static func stopAllLocalEngines(stopOllamaApp: (() -> Bool)?) -> String? {
        if EyeEngine.isOn { EyeEngine.stop() }   // its model files move too
        LocalServer.stopAll(eye: true)
        MLXCluster.stop()
        if isRealHome {
            LocalModel.unload()
        }
        LocalModel.stopManagedServer()
        if isRealHome, let stopOllamaApp, !stopOllamaApp() {
            return L("Ollama 앱을 종료하지 못했어요. Ollama를 직접 종료한 뒤 다시 시도해 주세요.", "Could not quit Ollama. Quit Ollama manually and try again.")
        }
        // An `ollama serve` from Terminal or brew services keeps the folder open.
        if isRealHome, LocalModel.installedModels(timeout: 1) != nil {
            return L("다른 곳에서 켠 Ollama(터미널의 ollama serve, brew services 등)가 아직 돌고 있어요. 그걸 끈 뒤 다시 시도해 주세요.",
                     "An Ollama started elsewhere (ollama serve in Terminal, brew services…) is still running. Stop it and try again.")
        }
        return nil
    }

    private static func postSwapVerify(wasOllamaRunning: Bool, beforeOllamaCount: Int, startOllamaApp: (() -> Bool)?) -> String? {
        if let hook = postSwapVerifyForTests { return hook() }
        guard isRealHome, wasOllamaRunning, beforeOllamaCount > 0 else { return nil }
        let started = startOllamaApp?() ?? LocalModel.ensureServer()
        guard started else {
            return L("옮긴 뒤 Ollama를 다시 켜지 못해 원래대로 되돌렸어요.", "Could not restart Ollama after moving, so the originals were restored.")
        }
        let afterCount = LocalModel.installedModels(timeout: 3)?.count ?? 0
        if afterCount < beforeOllamaCount {
            return L("옮긴 폴더에서 Ollama 모델 목록(\(afterCount)/\(beforeOllamaCount))을 읽지 못해 원래대로 되돌렸어요. macOS 외장 볼륨 접근 권한을 확인해 주세요.",
                     "Ollama could not see all models in the moved folder (\(afterCount)/\(beforeOllamaCount)), so the originals were restored. Check macOS Removable Volumes permission.")
        }
        return nil
    }

    // The Ollama postSwapVerify started holds the new folder: stop it, put the folders back, start it on them again.
    private static func undoSwap(_ rollback: () -> Void, wasOllamaRunning: Bool,
                                 stopOllamaApp: (() -> Bool)?, startOllamaApp: (() -> Bool)?) {
        if isRealHome, wasOllamaRunning {
            LocalModel.stopManagedServer()
            _ = stopOllamaApp?()
        }
        rollback()
        if isRealHome, wasOllamaRunning { _ = startOllamaApp?() ?? LocalModel.ensureServer() }
    }

    // `.bak` copies left on a disk findBackups does not scan (the old external folder after a move elsewhere).
    static var backupListPath: String { AccountStore.home + "/.ai-illuminati/model-backups.json" }

    private static func rememberBackups(_ paths: [String]) {
        guard !paths.isEmpty else { return }
        let all = Array(Set(rememberedBackups() + paths)).sorted()
        try? FileManager.default.createDirectory(atPath: (backupListPath as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        if let data = try? JSONSerialization.data(withJSONObject: all) { try? data.write(to: URL(fileURLWithPath: backupListPath), options: .atomic) }
    }

    private static func rememberedBackups() -> [String] {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: backupListPath)) else { return [] }
        return (try? JSONSerialization.jsonObject(with: data) as? [String]) ?? []
    }

    private static func copyWithDitto(from src: String, to dst: String, baseBytes: Int64, totalBytes: Int64,
                                      label: String, cancellation: DebateCancellation?,
                                      progress: ((Progress) -> Void)?) -> String? {
        do { try FileManager.default.createDirectory(atPath: dst, withIntermediateDirectories: true) }
        catch { return L("임시 폴더를 만들지 못했어요: \(error.localizedDescription)", "Could not create temporary folder: \(error.localizedDescription)") }

        let process = Process(), err = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = [src, dst]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = err
        do { try process.run() }
        catch { return L("복사를 시작하지 못했어요: \(error.localizedDescription)", "Could not start copying: \(error.localizedDescription)") }
        cancellation?.attach(process)
        defer { cancellation?.detach(process) }

        var lastReport = Date.distantPast
        while process.isRunning {
            if cancellation?.isCancelled == true {
                DebateCancellation.end(process)
                process.waitUntilExit()
                return L("취소했어요.", "Cancelled.")
            }
            if Date().timeIntervalSince(lastReport) >= 1.0 {
                lastReport = Date()
                let copied = baseBytes + directoryBytes(atPath: dst)
                let fraction = totalBytes > 0 ? min(0.99, Double(copied) / Double(totalBytes)) : nil
                progress?(Progress(step: label, copiedBytes: copied, totalBytes: totalBytes, fraction: fraction))
            }
            Thread.sleep(forTimeInterval: 0.2)
        }
        process.waitUntilExit()
        if cancellation?.isCancelled == true { return L("취소했어요.", "Cancelled.") }
        guard process.terminationStatus == 0 else {
            let text = String(decoding: (try? err.fileHandleForReading.readToEnd()) ?? Data(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            return L("복사에 실패했어요: ", "Copy failed: ") + (text.isEmpty ? "exit \(process.terminationStatus)" : String(text.suffix(240)))
        }
        return nil
    }

    struct TreeStats: Equatable {
        var regularFiles = 0
        var symlinks = 0
        var uniqueBytes: Int64 = 0
    }

    static func verifyCopy(source: String, destination: String, kind: Kind) -> String? {
        let srcStats = treeStats(atPath: source)
        let dstStats = treeStats(atPath: destination)
        guard srcStats == dstStats else {
            return L("복사본 검증에 실패했어요 (원본 \(srcStats.regularFiles)개·\(srcStats.uniqueBytes)B, 복사본 \(dstStats.regularFiles)개·\(dstStats.uniqueBytes)B).",
                     "Copy verification failed (source \(srcStats.regularFiles) files / \(srcStats.uniqueBytes) B, copy \(dstStats.regularFiles) files / \(dstStats.uniqueBytes) B).")
        }
        if kind == .ollama {
            if let why = verifyOllamaManifests(root: destination) { return why }
        } else {
            if let why = verifyHuggingFaceSnapshots(root: destination) { return why }
        }
        return nil
    }

    private static func verifyOllamaManifests(root: String) -> String? {
        let manifestsDir = root + "/manifests"
        guard exists(atPath: manifestsDir) else { return nil }
        let blobsDir = root + "/blobs"
        guard let files = regularFiles(under: manifestsDir) else { return nil }
        for file in files {
            guard let data = try? Data(contentsOf: URL(fileURLWithPath: file)),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
            var digests: [String] = []
            if let config = json["config"] as? [String: Any], let d = config["digest"] as? String { digests.append(d) }
            if let layers = json["layers"] as? [[String: Any]] {
                for layer in layers { if let d = layer["digest"] as? String { digests.append(d) } }
            }
            for digest in digests {
                let blobName = digest.replacingOccurrences(of: ":", with: "-")
                let blobPath = blobsDir + "/" + blobName
                var st = stat()
                guard stat(blobPath, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else {
                    return L("Ollama 모델 검증 실패: blob(\(blobName))이 복사본에 없어요.",
                             "Ollama verification failed: blob (\(blobName)) is missing from the copy.")
                }
            }
        }
        return nil
    }

    private static func verifyHuggingFaceSnapshots(root: String) -> String? {
        let canonicalRoot = canonicalPath(root)
        let rootPrefix = canonicalRoot.hasSuffix("/") ? canonicalRoot : canonicalRoot + "/"
        guard let entries = try? FileManager.default.contentsOfDirectory(atPath: root) else { return nil }
        for name in entries where name.hasPrefix("models--") {
            let snapshots = root + "/" + name + "/snapshots"
            guard exists(atPath: snapshots) else { continue }
            for symlink in symlinks(under: snapshots) {
                var st = stat()
                guard stat(symlink, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else {
                    return L("MLX 모델 검증 실패: 심볼릭 링크가 깨졌어요 (\((symlink as NSString).lastPathComponent)).",
                             "MLX verification failed: broken symlink (\((symlink as NSString).lastPathComponent)).")
                }
                let resolved = canonicalPath(symlink)
                guard resolved.hasPrefix(rootPrefix) else {
                    return L("MLX 모델 검증 실패: 심볼릭 링크가 새 폴더 밖을 가리켜요 (\((symlink as NSString).lastPathComponent)).",
                             "MLX verification failed: symlink points outside the copied folder (\((symlink as NSString).lastPathComponent)).")
                }
            }
        }
        return nil
    }

    // MARK: Filesystem helpers

    struct FileID: Hashable { let dev: dev_t; let ino: ino_t }

    static func directoryBytes(atPath path: String) -> Int64 {
        treeStats(atPath: path).uniqueBytes
    }

    static func treeStats(atPath root: String) -> TreeStats {
        guard let real = liveDirectory(atPath: root) else { return TreeStats() }
        var stats = TreeStats()
        var seen = Set<FileID>()
        walkDirectory(real, stats: &stats, seen: &seen)
        return stats
    }

    private static func walkDirectory(_ dir: String, stats: inout TreeStats, seen: inout Set<FileID>) {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir) else { return }
        for name in names where name != ".DS_Store" {
            let child = dir + "/" + name
            var lst = stat()
            guard lstat(child, &lst) == 0 else { continue }
            let kind = lst.st_mode & S_IFMT
            if kind == S_IFDIR {
                walkDirectory(child, stats: &stats, seen: &seen)
            } else if kind == S_IFREG {
                stats.regularFiles += 1
                if seen.insert(FileID(dev: lst.st_dev, ino: lst.st_ino)).inserted {
                    stats.uniqueBytes += Int64(lst.st_size)
                }
            } else if kind == S_IFLNK {
                stats.symlinks += 1
                var st = stat()
                if stat(child, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG {
                    if seen.insert(FileID(dev: st.st_dev, ino: st.st_ino)).inserted {
                        stats.uniqueBytes += Int64(st.st_size)
                    }
                }
            }
        }
    }

    private static func regularFiles(under dir: String) -> [String]? {
        var result: [String] = []
        func visit(_ current: String) {
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: current) else { return }
            for name in names where !name.hasPrefix(".") {
                let child = current + "/" + name
                var st = stat()
                guard lstat(child, &st) == 0 else { continue }
                let mode = st.st_mode & S_IFMT
                if mode == S_IFDIR { visit(child) }
                else if mode == S_IFREG { result.append(child) }
            }
        }
        visit(dir)
        return result
    }

    private static func symlinks(under dir: String) -> [String] {
        var result: [String] = []
        func visit(_ current: String) {
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: current) else { return }
            for name in names where name != ".DS_Store" {
                let child = current + "/" + name
                var st = stat()
                guard lstat(child, &st) == 0 else { continue }
                let mode = st.st_mode & S_IFMT
                if mode == S_IFDIR { visit(child) }
                else if mode == S_IFLNK { result.append(child) }
            }
        }
        visit(dir)
        return result
    }

    private static func hasAnyRegularFile(under dir: String) -> Bool {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir) else { return false }
        for name in names where !name.hasPrefix(".") {
            let child = dir + "/" + name
            var st = stat()
            guard lstat(child, &st) == 0 else { continue }
            let mode = st.st_mode & S_IFMT
            if mode == S_IFREG { return true }
            if mode == S_IFDIR, hasAnyRegularFile(under: child) { return true }
        }
        return false
    }

    private static func findBackups(ollama: State, hub: State) -> [Backup] {
        var found: [Backup] = []
        func scan(parent: String, prefix: String) {
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: parent) else { return }
            for name in names.sorted() where name.hasPrefix(prefix) {
                let full = parent + "/" + name
                found.append(Backup(path: full, bytes: directoryBytes(atPath: full)))
            }
        }
        scan(parent: (ollamaPath as NSString).deletingLastPathComponent, prefix: Kind.ollama.backupPrefix)
        scan(parent: (hubPath as NSString).deletingLastPathComponent, prefix: Kind.hub.backupPrefix)
        if case .external(let target, _) = ollama {
            scan(parent: (target as NSString).deletingLastPathComponent, prefix: Kind.ollama.externalBackupPrefix)
        }
        if case .external(let target, _) = hub {
            scan(parent: (target as NSString).deletingLastPathComponent, prefix: Kind.hub.externalBackupPrefix)
        }
        let seen = Set(found.map(\.path))
        for path in rememberedBackups() where !seen.contains(path) && symlinkTarget(atPath: path) == nil && liveDirectory(atPath: path) != nil {
            found.append(Backup(path: path, bytes: directoryBytes(atPath: path)))
        }
        return found
    }

    private static func ollamaModelsEnv() -> String? {
        let env = envForTests ?? ProcessInfo.processInfo.environment
        if let value = env["OLLAMA_MODELS"]?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty {
            return value
        }
        if let override = launchctlForTests {
            let trimmed = override?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return trimmed.isEmpty ? nil : trimmed
        }
        guard isRealHome else { return nil }
        return launchctlGetenv("OLLAMA_MODELS")
    }

    private static func launchctlGetenv(_ name: String) -> String? {
        let process = Process(), out = Pipe()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = ["getenv", name]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        let until = Date().addingTimeInterval(2)
        while process.isRunning && Date() < until { Thread.sleep(forTimeInterval: 0.02) }
        if process.isRunning { process.terminate(); return nil }
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return nil }
        let text = String(decoding: (try? out.fileHandleForReading.readToEnd()) ?? Data(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    static func filesystemType(atPath path: String) -> String? {
        if let hook = fsTypeForTests { return hook(path) }
        var buf = statfs()
        guard statfs(path, &buf) == 0 else { return nil }
        return withUnsafePointer(to: buf.f_fstypename) { ptr in
            ptr.withMemoryRebound(to: CChar.self, capacity: Int(MFSTYPENAMELEN)) { String(cString: $0) }
        }
    }

    static func isLocalVolume(atPath path: String) -> Bool? {
        if let hook = isLocalVolumeForTests { return hook(path) }
        return try? URL(fileURLWithPath: path).resourceValues(forKeys: [.volumeIsLocalKey]).volumeIsLocal
    }

    private static func symlinkTarget(atPath path: String) -> String? {
        var st = stat()
        guard lstat(path, &st) == 0, (st.st_mode & S_IFMT) == S_IFLNK else { return nil }
        return try? FileManager.default.destinationOfSymbolicLink(atPath: path)
    }

    private static func resolveRelativeSymlink(_ target: String, relativeTo linkPath: String) -> String {
        if target.hasPrefix("/") { return URL(fileURLWithPath: target).standardizedFileURL.path }
        let parent = (linkPath as NSString).deletingLastPathComponent
        return URL(fileURLWithPath: parent).appendingPathComponent(target).standardizedFileURL.path
    }

    private static func exists(atPath path: String) -> Bool {
        var st = stat()
        return stat(path, &st) == 0
    }

    private static func liveDirectory(atPath path: String) -> String? {
        var st = stat()
        guard stat(path, &st) == 0, (st.st_mode & S_IFMT) == S_IFDIR else { return nil }
        return canonicalPath(path)
    }

    private static func canonicalPath(_ path: String) -> String {
        URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
    }

    private static func nearestExistingAncestor(of path: String) -> String? {
        var current = URL(fileURLWithPath: path).standardizedFileURL
        while true {
            if exists(atPath: current.path) { return current.path }
            let parent = current.deletingLastPathComponent()
            if parent.path == current.path { return nil }
            current = parent
        }
    }

    static func volumeName(fromTarget path: String) -> String {
        let std = URL(fileURLWithPath: path).standardizedFileURL.path
        if std.hasPrefix("/Volumes/") {
            let rest = std.dropFirst("/Volumes/".count)
            if let name = rest.split(separator: "/").first, !name.isEmpty { return String(name) }
        }
        if exists(atPath: std),
           let name = try? URL(fileURLWithPath: std).resourceValues(forKeys: [.volumeNameKey]).volumeName,
           !name.isEmpty {
            return name
        }
        let parent = (std as NSString).deletingLastPathComponent
        return (parent as NSString).lastPathComponent.isEmpty ? std : (parent as NSString).lastPathComponent
    }

    private static func shortExternalPath(_ target: String, volume: String) -> String {
        let root = (target as NSString).deletingLastPathComponent
        if root.hasPrefix("/Volumes/") { return String(root.dropFirst("/Volumes/".count)) }
        let home = AccountStore.home
        if root.hasPrefix(home + "/") { return "~/" + String(root.dropFirst(home.count + 1)) }
        return root.isEmpty ? volume : root
    }

    private static func backupStamp() -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmm"
        return f.string(from: Date())
    }

    private static func uniqueBackupPath(base: String) -> String {
        if !exists(atPath: base) && symlinkTarget(atPath: base) == nil { return base }
        for n in 2...99 {
            let candidate = "\(base)-\(n)"
            if !exists(atPath: candidate) && symlinkTarget(atPath: candidate) == nil { return candidate }
        }
        return "\(base)-\(UUID().uuidString.prefix(6))"
    }

    private static func acquireMoveLock() -> Bool {
        moveLock.lock(); defer { moveLock.unlock() }
        if isMoving { return false }
        isMoving = true
        return true
    }
    private static func releaseMoveLock() {
        moveLock.lock(); isMoving = false; moveLock.unlock()
    }
}
