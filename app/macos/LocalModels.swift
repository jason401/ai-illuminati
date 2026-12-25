import Cocoa
import SwiftUI
import AIAccounts
import AIChat
import AILocalization
import AIRuntime

// The models window (Settings → Accounts → Local Models → Manage Models): one tab per engine — Ollama, MLX
// (MLXModels.swift: one Mac or two over Thunderbolt) and local servers for models Ollama cannot run yet
// (LocalServer.swift). Each tab lists what is on this Mac first, then the models one means to get: found with the
// search (the recommended list first, then ollama.com or Hugging Face) and kept per Mac, so the window no longer
// lists every recommendation. Downloads run inside the app with a progress bar and can be cancelled; deleting frees
// disk. The MLX link card and the storage card live in Settings → Accounts.

// A model put on the "to get" list. Nothing downloads until [Get]; it leaves the list once it is on disk.
struct LocalWanted: Codable, Equatable, Identifiable {
    enum Engine: String, Codable { case ollama, mlx }
    var engine: Engine
    var name: String          // "qwen3:8b", or a Hugging Face repo
    var title: String
    var gb: Double?           // download
    var pair = false          // MLX on two Macs
    var pipeline = true       // two Macs by layers (else by tensors)
    var revision: String?
    var id: String { engine.rawValue + "/" + (engine == .ollama ? LocalModel.normalized(name) : name) + (pair ? "/pair" : "") }

    static let key = "localModels.wanted"
    static func load(_ defaults: UserDefaults = .app) -> [LocalWanted] {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode([LocalWanted].self, from: $0) } ?? []
    }
    static func save(_ list: [LocalWanted], _ defaults: UserDefaults = .app) {
        if let data = try? JSONEncoder().encode(list) { defaults.set(data, forKey: key) }
    }
    // The same model again (same engine, name and Macs) takes its old place with the new facts.
    static func adding(_ item: LocalWanted, to list: [LocalWanted]) -> [LocalWanted] {
        var list = list
        if let at = list.firstIndex(where: { $0.id == item.id }) { list[at] = item } else { list.append(item) }
        return list
    }
}

// One line of Settings → Accounts' "installed" list: every model on this Mac, whichever engine has it.
struct LocalInstalledRow: Equatable, Identifiable {
    let id: String
    let title: String
    let engine: String
    let gb: Double?
    var note: String? = nil
    var warn = false          // a two-Mac model the other Mac does not have
    var loaded = false
    let tab: LocalModelStore.Tab

    // `peer`: the other Mac's MLX models, nil while it has not been asked. `images`: the picture models (ImageEngine),
    // listed and counted like the others; they open the MLX tab, where they are got and deleted.
    static func rows(ollama: [LocalModel.Installed]?, mlx: [MLXCluster.Model], peer: [MLXCluster.Model]?, entries: [Account],
                     loaded: LocalModel.Loaded?, running: String?, images: [ImageEngine.Model] = []) -> [LocalInstalledRow] {
        var rows = (ollama ?? []).map { item in
            LocalInstalledRow(id: "ollama/" + item.name, title: LocalModel.title(for: item.name), engine: "Ollama", gb: Double(item.bytes) / 1e9,
                              note: LocalModel.sortOnly(item.name) ? L("더 이상 안 씀 · 지워도 돼요", "No longer used · safe to delete") : nil,
                              loaded: loaded.map { !$0.server && LocalModel.matches(item.name, $0.name) } ?? false, tab: .ollama)
        }
        let catalog = MLXCluster.catalog
        for item in mlx where item.complete {
            let entry = catalog.first { $0.repo == item.repo }
            let pair = entries.contains { MLXCluster.isPair($0) && $0.model == item.repo } || entry?.pair == true
            let there = peer.map { $0.contains { $0.repo == item.repo && $0.complete } }
            rows.append(LocalInstalledRow(id: "mlx/" + item.repo, title: entry?.title ?? LocalServer.title(for: item.repo), engine: pair ? "MLX ×2" : "MLX",
                                          gb: item.gb, note: pair ? there.map { $0 ? L("두 Mac 모두 있음", "On both Macs") : L("상대 Mac에 없음", "Not on the other Mac") } : nil,
                                          warn: pair && there == false, loaded: running == item.repo, tab: .mlx))
        }
        for entry in entries where LocalServer.isServer(entry) && !MLXCluster.isMLX(entry) {
            rows.append(LocalInstalledRow(id: "server/" + entry.id, title: LocalModel.shortName(entry), engine: L("서버", "Server"), gb: nil,
                                          note: entry.model, loaded: loaded?.isFor(entry) ?? false, tab: .servers))
        }
        for image in images {
            rows.append(LocalInstalledRow(id: "picture/" + image.repo, title: image.title, engine: L("그림", "Picture"), gb: image.gb,
                                          note: image.supported ? nil : L("새 앱이 받은 형식 · 앱 업데이트 필요", "Converted by a newer app · update the app"),
                                          warn: !image.supported, tab: .mlx))
        }
        return rows
    }
}

final class LocalModelStore: ObservableObject {
    static let shared = LocalModelStore()

    struct Pull { var status: String; var fraction: Double?; let cancellation: DebateCancellation }
    enum Tab: String { case roles, cloud, ollama, mlx, servers, eye, engines }   // roles, cloud, eye, engines: ModelsRoles/ModelsCloud/ModelsEngines.swift

    @Published var tab = Tab.ollama

    @Published var catalog = LocalModel.catalog
    @Published var library: [LocalModel.LibraryModel] = []
    @Published var loadingLibrary = false
    @Published var installed: [LocalModel.Installed]?   // nil: Ollama is off or not installed
    @Published var onDisk: [LocalModel.Installed]?      // while Ollama is off: its models read from the manifests
    @Published var checked = false                       // asked Ollama at least once
    @Published var version: String?                      // Ollama's, nil while it is off
    @Published var failures: [String: String] = [:]      // why the last download failed, by normalized model name
    @Published var pulls: [String: Pull] = [:]           // by normalized model name
    @Published var message: String?                      // the last failure, shown at the top
    @Published var query = "" {
        didSet { if !query.trimmingCharacters(in: .whitespaces).isEmpty { loadLibrary() } }
    }
    @Published var wanted = LocalWanted.load() {
        didSet { if wanted != oldValue { LocalWanted.save(wanted) } }
    }
    @Published var checking = false                      // looking up a typed name's size
    @Published var storage: LocalStorage.Status?
    @Published var storageMoving = false
    @Published var storageProgress: LocalStorage.Progress?
    @Published var storageMessage: String?
    @Published var storageError = false
    private var storageCancellation: DebateCancellation?
    @Published var showHidden = false
    // Server examples the user hid (by model name); "Show hidden" lists them again with a button to bring them back.
    @Published var hiddenPresets = UserDefaults.app.stringArray(forKey: "localModels.hiddenServerPresets") ?? [] {
        didSet { UserDefaults.app.set(hiddenPresets, forKey: "localModels.hiddenServerPresets") }
    }

    func refresh(then done: (() -> Void)? = nil) {
        DispatchQueue.global(qos: .userInitiated).async {
            let list = LocalModel.installed(timeout: 2)
            let version = list == nil ? nil : LocalModel.version()
            let storage = LocalStorage.status(ollamaModelCount: list?.count)
            let onDisk = list == nil ? LocalStorage.ollamaOnDisk() : nil
            DispatchQueue.main.async {
                self.installed = list; self.onDisk = onDisk; self.version = version; self.storage = storage; self.checked = true
                done?()
            }
            if LocalModel.refreshCatalog() { DispatchQueue.main.async { self.catalog = LocalModel.catalog } }
        }
    }

    static func quitOllamaApp() -> Bool {
        let apps = NSWorkspace.shared.runningApplications.filter {
            $0.bundleIdentifier?.lowercased().contains("ollama") == true || $0.localizedName == "Ollama"
        }
        guard !apps.isEmpty else { return true }
        apps.forEach { $0.terminate() }
        let until = Date().addingTimeInterval(5)
        while Date() < until && apps.contains(where: { !$0.isTerminated }) { Thread.sleep(forTimeInterval: 0.1) }
        return apps.allSatisfy(\.isTerminated)
    }

    static func relaunchOllama() -> Bool {
        let app = URL(fileURLWithPath: "/Applications/Ollama.app")
        guard FileManager.default.fileExists(atPath: app.path) else { return LocalModel.ensureServer() }
        DispatchQueue.main.async { NSWorkspace.shared.open(app) }
        for _ in 0..<30 {
            Thread.sleep(forTimeInterval: 0.5)
            if LocalModel.installedModels(timeout: 1) != nil { return true }
        }
        return false
    }

    func moveStorage() {
        guard !storageMoving else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = L("여기로 옮기기", "Move Here")
        panel.message = L("Ollama와 MLX 모델을 저장할 폴더를 고르세요 (APFS 또는 HFS+ 디스크만 지원).", "Choose a folder for Ollama and MLX models (APFS or HFS+ disks only).")
        guard panel.runModal() == .OK, let root = panel.url else { return }
        runStorageMove { cancel, report in
            LocalStorage.move(to: root, cancellation: cancel, stopOllamaApp: Self.quitOllamaApp, startOllamaApp: Self.relaunchOllama, progress: report)
        } doneNote: { result in
            let note = L("모델 폴더를 옮겼어요. 동작을 확인한 뒤 [이전 사본 지우기]로 이전 공간을 비우세요.", "Moved the model folders. Check that models work, then press Delete Previous Copy to free the old space.")
            if result.externalBackups.isEmpty { return note }
            return note + L(" 이전 외장 사본: ", " Previous external copies: ") + result.externalBackups.joined(separator: ", ")
        }
    }

    func returnStorageToInternal() {
        guard !storageMoving else { return }
        let alert = NSAlert()
        alert.messageText = L("모델 폴더를 내장 SSD로 되돌릴까요?", "Return models to the internal SSD?")
        alert.informativeText = L("외장 디스크의 모델을 내장 SSD로 복사한 뒤 심볼릭 링크를 해제해요. 외장의 기존 폴더는 .bak 사본으로 남겨 둬요.",
                                  "Copies models back to the internal SSD and removes the symlinks. The external folders are kept as .bak copies.")
        alert.addButton(withTitle: L("되돌리기", "Return"))
        alert.addButton(withTitle: L("취소", "Cancel"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        runStorageMove { cancel, report in
            LocalStorage.returnToInternal(cancellation: cancel, stopOllamaApp: Self.quitOllamaApp, startOllamaApp: Self.relaunchOllama, progress: report)
        } doneNote: { result in
            if result.externalBackups.isEmpty { return L("내장 SSD로 되돌렸어요.", "Returned to the internal SSD.") }
            return L("내장 SSD로 되돌렸어요. 외장 사본은 남겨 두었어요: ", "Returned to the internal SSD. External copies kept at: ")
                + result.externalBackups.map { ($0 as NSString).lastPathComponent }.joined(separator: ", ")
        }
    }

    private func runStorageMove(_ work: @escaping (DebateCancellation, @escaping (LocalStorage.Progress) -> Void) -> LocalStorage.MoveResult,
                                doneNote: @escaping (LocalStorage.MoveResult) -> String) {
        let cancel = DebateCancellation()
        storageCancellation = cancel
        storageMessage = nil
        storageError = false
        storageMoving = true
        storageProgress = nil
        DispatchQueue.global(qos: .userInitiated).async {
            let result = work(cancel) { p in DispatchQueue.main.async { self.storageProgress = p } }
            DispatchQueue.main.async {
                self.storageMoving = false
                self.storageProgress = nil
                self.storageCancellation = nil
                if let err = result.error {
                    self.storageError = !cancel.isCancelled
                    self.storageMessage = err
                } else {
                    self.storageError = false
                    self.storageMessage = doneNote(result)
                }
                self.refresh()
                MLXStore.shared.refresh(deep: false)
            }
        }
    }

    func cancelStorageMove() { storageCancellation?.cancel() }

    func confirmDeleteBackups() {
        guard let current = storage, !current.backups.isEmpty else { return }
        let size = LocalStorage.formatBytes(current.backupBytes)
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = L("이전 사본(\(size))을 완전히 지울까요?", "Permanently delete previous copies (\(size))?")
        alert.informativeText = L("휴지통을 거치지 않고 바로 삭제해 디스크 공간을 비워요. 되돌릴 수 없어요.\n\n",
                                  "Deletes immediately without Trash to free disk space. This cannot be undone.\n\n")
            + current.backups.map(\.path).joined(separator: "\n")
        alert.addButton(withTitle: L("완전히 지우기", "Delete Permanently"))
        alert.addButton(withTitle: L("취소", "Cancel"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        DispatchQueue.global(qos: .userInitiated).async {
            let result = LocalStorage.deleteBackups()
            DispatchQueue.main.async {
                if let err = result.error {
                    self.storageError = true
                    self.storageMessage = err
                } else {
                    self.storageError = false
                    self.storageMessage = L("이전 사본 \(LocalStorage.formatBytes(result.freedBytes))를 지웠어요.", "Deleted \(LocalStorage.formatBytes(result.freedBytes)) of previous copies.")
                }
                self.refresh()
            }
        }
    }

    func loadLibrary() {
        guard library.isEmpty, !loadingLibrary else { return }
        loadingLibrary = true
        DispatchQueue.global(qos: .userInitiated).async {
            let list = LocalModel.fetchLibrary()
            DispatchQueue.main.async {
                self.library = list
                self.loadingLibrary = false
                if list.isEmpty { self.message = L("ollama.com 목록을 읽지 못했어요. 추천 목록과 이름 입력은 그대로 쓸 수 있어요.", "Could not read the ollama.com list. The recommended list and typed names still work.") }
            }
        }
    }

    func want(_ item: LocalWanted) { wanted = LocalWanted.adding(item, to: wanted) }
    func unwant(_ id: String) { wanted.removeAll { $0.id == id } }
    // Downloaded: its line leaves the list. An MLX model got on both Macs also covers its one-Mac line, not the other way.
    func got(_ engine: LocalWanted.Engine, _ name: String, pair: Bool = false) {
        wanted.removeAll { $0.engine == engine && (engine == .ollama ? LocalModel.same($0.name, name) : $0.name == name && (pair || !$0.pair)) }
    }

    // An Ollama model joins the "to get" list: the recommended one as listed, any other after the registry says
    // its size (which also says the name exists).
    func wantOllama(_ name: String) {
        let model = LocalModel.normalized(name)
        guard !model.isEmpty, model != ":latest", !checking else { return }
        if let entry = catalog.first(where: { LocalModel.same($0.name, model) }) {
            want(LocalWanted(engine: .ollama, name: entry.name, title: entry.title, gb: entry.sizeGB))
            query = ""
            return
        }
        checking = true
        DispatchQueue.global(qos: .userInitiated).async {
            let size = LocalModel.downloadGB(model)
            DispatchQueue.main.async {
                self.checking = false
                guard let size else {
                    self.message = L("'\(model)' 모델을 찾지 못했어요. 이름과 크기(예: qwen3:8b)를 확인해 주세요.", "Could not find “\(model)”. Check the name and size (for example qwen3:8b).")
                    return
                }
                self.want(LocalWanted(engine: .ollama, name: model, title: LocalModel.title(for: model), gb: size))
                self.query = ""
            }
        }
    }

    func isInstalled(_ model: String) -> Bool { installed?.contains { LocalModel.matches($0.name, model) } ?? false }
    func pulling(_ model: String) -> Pull? { pulls[LocalModel.normalized(model)] }

    // Asks for the exact size first (the registry also says whether the name exists), then the usual install.
    // A size already checked (the "to get" list keeps it) is not asked again.
    func install(_ name: String, app: AppModel, downloadGB known: Double? = nil) {
        let model = LocalModel.normalized(name)
        guard !model.isEmpty, model != ":latest", pulling(model) == nil else { return }
        if let entry = catalog.first(where: { LocalModel.same($0.name, model) }) { return app.addLocal(model, downloadGB: entry.sizeGB) }
        if let known { return app.addLocal(model, downloadGB: known) }
        checking = true
        DispatchQueue.global(qos: .userInitiated).async {
            let size = LocalModel.downloadGB(model)
            DispatchQueue.main.async {
                self.checking = false
                guard let size else {
                    self.message = L("'\(model)' 모델을 찾지 못했어요. 이름과 크기(예: qwen3:8b)를 확인해 주세요.", "Could not find “\(model)”. Check the name and size (for example qwen3:8b).")
                    return
                }
                app.addLocal(model, downloadGB: size)
            }
        }
    }

    func pull(_ name: String) {
        let model = LocalModel.normalized(name)
        guard pulls[model] == nil else { return }
        let cancellation = DebateCancellation()
        pulls[model] = Pull(status: L("시작하는 중…", "Starting…"), fraction: nil, cancellation: cancellation)
        message = nil
        failures[model] = nil
        DispatchQueue.global(qos: .userInitiated).async {
            let failure = LocalModel.pull(model, cancellation: cancellation) { status, fraction in
                DispatchQueue.main.async { self.pulls[model]?.status = status; self.pulls[model]?.fraction = fraction }
            }
            let list = LocalModel.installed(timeout: 2)
            DispatchQueue.main.async {
                self.pulls[model] = nil
                self.installed = list
                if failure == nil { self.got(.ollama, model) }
                if let failure, !cancellation.isCancelled {
                    self.message = "\(LocalModel.title(for: model)): \(failure)"
                    self.failures[model] = failure
                }
            }
        }
    }

    func cancel(_ model: String) { pulling(model)?.cancellation.cancel() }

    // The local server editor: a new entry (empty, or from an example) or an entry of the list.
    final class ServerDraft: ObservableObject, Identifiable {
        let id = UUID()
        let editing: String?   // the account's id
        @Published var name: String
        @Published var address: String
        @Published var model: String
        @Published var command: String
        @Published var failure: String?
        init(editing: String? = nil, name: String = "", address: String = LocalServer.defaultAddress, model: String = "", command: String = "") {
            self.editing = editing; self.name = name; self.address = address; self.model = model; self.command = command
        }
    }
    @Published var serverDraft: ServerDraft?
    @Published var serverModels: [String] = []   // what the draft's server offers
    @Published var serverCheck: String?
    @Published var serverChecking = false
    func newServer(_ preset: LocalServer.Preset? = nil) {
        serverModels = []; serverCheck = nil
        serverDraft = preset.map { ServerDraft(name: $0.title, address: $0.address, model: $0.model, command: $0.command) } ?? ServerDraft()
    }
    func editServer(_ account: Account) {
        serverModels = []; serverCheck = nil
        serverDraft = ServerDraft(editing: account.id, name: account.name, address: account.server ?? LocalServer.defaultAddress,
                                  model: account.model ?? "", command: account.serverCommand ?? "")
    }
    // Asks the address what it offers (GET /v1/models), without starting anything.
    func checkServer(_ text: String) {
        guard let address = LocalServer.address(text) else {
            serverCheck = L("이 Mac의 주소만 돼요 (127.0.0.1, localhost).", "Only addresses on this Mac work (127.0.0.1, localhost).")
            return
        }
        serverChecking = true
        DispatchQueue.global(qos: .userInitiated).async {
            let list = LocalServer.models(address)
            DispatchQueue.main.async {
                self.serverChecking = false
                self.serverModels = list ?? []
                self.serverCheck = list.map { L("응답해요 · 모델 \($0.count)개", "Answers · \($0.count) models") }
                    ?? L("응답이 없어요. 시작 명령이 있으면 부를 때 켜요.", "No answer. With a start command it starts when called.")
            }
        }
    }

    @Published var starting = false
    @Published var startFailure: String?
    // Turns Ollama on: its app when there is one (it keeps running on its own), else `ollama serve`; waits up to 15 s.
    func start() {
        guard !starting else { return }
        if let missing = LocalStorage.ollamaMissingReason() {
            startFailure = missing
            message = missing
            return
        }
        starting = true
        startFailure = nil
        let app = URL(fileURLWithPath: "/Applications/Ollama.app")
        let hasApp = FileManager.default.fileExists(atPath: app.path)
        if hasApp { NSWorkspace.shared.open(app) }
        DispatchQueue.global(qos: .userInitiated).async {
            var ok = false
            if hasApp {
                for _ in 0..<30 where !ok { Thread.sleep(forTimeInterval: 0.5); ok = LocalModel.installedModels(timeout: 1) != nil }
            } else { ok = LocalModel.ensureServer() }
            DispatchQueue.main.async {
                self.starting = false
                if !ok { self.startFailure = LocalStorage.ollamaMissingReason() ?? L("Ollama를 켜지 못했어요.", "Could not start Ollama.") }
                self.refresh()
            }
        }
    }

    func delete(_ name: String) {
        DispatchQueue.global(qos: .userInitiated).async {
            let ok = LocalModel.delete(name)
            let list = LocalModel.installed(timeout: 2)
            DispatchQueue.main.async {
                self.installed = list
                if !ok { self.message = L("\(name) 파일을 지우지 못했어요. Ollama가 켜져 있는지 확인해 주세요.", "Could not delete \(name). Check that Ollama is running.") }
            }
        }
    }
}

final class LocalModelsWindow {
    static let shared = LocalModelsWindow()
    private var window: NSWindow?

    var isVisible: Bool { window?.isVisible == true }

    func show(model: AppModel, tab: LocalModelStore.Tab? = nil) {
        if window == nil {
            let host = NSHostingController(rootView: LocalModelsView(store: .shared, mlx: .shared, model: model).frame(width: 600, height: 660))
            let w = NSWindow(contentViewController: host)
            w.styleMask = [.titled, .closable, .miniaturizable]
            w.title = L("모델", "Models")
            w.isReleasedWhenClosed = false
            w.center()
            window = w
        }
        if let tab { LocalModelStore.shared.tab = tab }
        LocalModelStore.shared.refresh()
        ModelListStore.shared.refresh()
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        MLXStore.shared.start()
    }

    // Settings → Accounts, where the MLX link card and the storage card are.
    static func openAccounts() {
        SettingsWindow.wantedTab = 2
        ChatApp.screens.openSettings()
    }
}

// A block of a tab: its title and a short note (orange when `warn`), a button on the right, then its rows.
struct LocalBox<Content: View>: View {
    let title: String
    var detail = ""
    var warn = false
    var accessory: AnyView? = nil
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Text(title).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                if !detail.isEmpty { Text(detail).font(.system(size: 10)).foregroundStyle(warn ? AnyShapeStyle(Color.orange) : AnyShapeStyle(.tertiary)).lineLimit(1) }
                Spacer(minLength: 0)
                if let accessory { accessory }
            }
            .padding(.horizontal, 10).padding(.top, 8).padding(.bottom, 2)
            content
        }
        .padding(.bottom, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .controlBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.primary.opacity(0.07)))
    }
}

// The small label beside a name: the engine (the menu's colors), or where a search result comes from.
struct LocalTag: View {
    let text: String
    var body: some View {
        Text(text).font(.system(size: 9, weight: .semibold)).foregroundStyle(Self.color(text))
            .padding(.horizontal, 4).padding(.vertical, 1)
            .background(RoundedRectangle(cornerRadius: 3).fill(Self.color(text).opacity(0.15)))
            .fixedSize()
    }
    static func color(_ text: String) -> Color {
        switch text {
        case "Ollama": return .orange
        case "MLX": return .blue
        case "MLX ×2": return .purple
        case L("추천", "Pick"): return .green
        default: return .secondary
        }
    }
}

// One model line: name with its tag, a detail line, an optional note, and the buttons.
struct LocalRow<Trailing: View>: View {
    let title: String
    var tag: String? = nil
    let detail: String
    var note = ""
    var warn = false
    var vision: Bool? = nil
    var dimmed = false
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    if let tag { LocalTag(text: tag) }
                    Text(title).font(.system(size: 12, weight: .medium)).lineLimit(1)
                    if vision == true {
                        Image(systemName: "photo").font(.system(size: 9)).foregroundStyle(.secondary).help(L("그림을 읽어요", "Reads pictures"))
                    }
                }
                if !detail.isEmpty { Text(detail).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(2) }
                if !note.isEmpty { Text(note).font(.system(size: 10)).foregroundStyle(warn ? Color.orange : Color.secondary).lineLimit(3) }
            }
            .opacity(dimmed ? 0.6 : 1)
            Spacer(minLength: 6)
            trailing
        }
        .controlSize(.small)
        .padding(.horizontal, 10).padding(.vertical, 5)
    }
}

// A line inside a block when it has no rows, or says why not.
struct LocalNote: View {
    let text: String
    var warn = false
    var body: some View {
        Text(text).font(.system(size: 10)).foregroundStyle(warn ? Color.orange : Color.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 10).padding(.vertical, 5)
    }
}

struct LocalModelsView: View {
    @ObservedObject var store: LocalModelStore
    @ObservedObject var mlx: MLXStore
    @ObservedObject var model: AppModel
    @ObservedObject private var watch = LocalWatch.shared
    @ObservedObject private var list = ModelListStore.shared

    private var memory: Double { LocalModel.memoryGB }
    private var filter: String { store.query.trimmingCharacters(in: .whitespaces).lowercased() }
    private func shown(_ text: String...) -> Bool { filter.isEmpty || text.contains { $0.lowercased().contains(filter) } }
    private var servers: [Account] { model.localEntries.filter { LocalServer.isServer($0) && !MLXCluster.isMLX($0) } }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("", selection: $store.tab) {
                Text(L("용도", "Roles")).tag(LocalModelStore.Tab.roles)
                Text(L("클라우드", "Cloud") + " \(model.accounts.filter(\.isCloud).count)").tag(LocalModelStore.Tab.cloud)
                Text("Ollama" + (store.installed.map { " \($0.count)" } ?? "")).tag(LocalModelStore.Tab.ollama)
                Text("MLX \(mlx.installed.filter(\.complete).count)").tag(LocalModelStore.Tab.mlx)
                Text(L("로컬 서버", "Servers") + " \(servers.count)").tag(LocalModelStore.Tab.servers)
                Text("Eye").tag(LocalModelStore.Tab.eye)
                Text(L("엔진", "Engines")).tag(LocalModelStore.Tab.engines)
            }
            .pickerStyle(.segmented).labelsHidden().frame(maxWidth: .infinity)
            if let message = store.message {
                HStack(alignment: .top) {
                    Text(message).font(.system(size: 11)).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button { store.message = nil } label: { Image(systemName: "xmark") }.buttonStyle(.plainHit).foregroundStyle(.secondary)
                }
            }
            switch store.tab {
            case .ollama: ollamaTab
            case .mlx: MLXTab(store: mlx, local: store, model: model)
            case .servers: serversTab
            case .roles: ModelsRolesTab(list: .shared, eye: .shared, model: model)
            case .cloud: ModelsCloudTab(model: model, eye: .shared)
            case .eye: ModelsEyeTab(list: .shared, eye: .shared, model: model)
            case .engines: ModelsEnginesTab(list: .shared, model: model)
            }
            if let message = list.message, [.roles, .eye, .engines].contains(store.tab) {
                Text(message).font(.system(size: 11)).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            // The disk line is about this Mac's models; the cloud tab has none.
            if store.tab != .cloud { storageLine }
        }
        .padding(14)
        .sheet(item: $store.serverDraft) { draft in LocalServerEditor(store: store, model: model, draft: draft) }
        .onChange(of: store.tab) { tab in if [.roles, .eye, .engines].contains(tab) { list.refresh() } }
    }

    // MARK: Ollama

    private var ollamaState: String {
        if LocalModel.binary == nil { return L("Ollama 없음 (처음 받을 때 설치)", "Ollama not installed (installed with the first model)") }
        return store.installed == nil ? L("Ollama 꺼짐", "Ollama off") : L("Ollama 켜짐", "Ollama running")
    }

    @ViewBuilder private var ollamaTab: some View {
        HStack(spacing: 6) {
            Text(L("이 Mac 메모리 \(Int(memory.rounded()))GB · ", "This Mac: \(Int(memory.rounded())) GB memory · ") + ollamaState)
                .font(.system(size: 11)).foregroundStyle(.secondary)
            Spacer()
            if store.starting { ProgressView().controlSize(.small) }
            if LocalModel.binary != nil && store.checked && store.installed == nil {
                Button(L("켜기", "Start")) { store.start() }.controlSize(.small).disabled(store.starting)
            }
        }
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                LocalBox(title: L("설치됨", "Installed"), detail: installedDetail) { installedRows }
                LocalBox(title: L("받을 목록", "To get"), detail: L("찾아서 넣은 모델", "Models you found and put here")) {
                    wantedRows
                    suggestions
                    ollamaSearch
                }
            }
        }
    }

    private var installedDetail: String {
        guard let list = store.installed, !list.isEmpty else { return "" }
        return L("\(list.count)개 · ", "\(list.count) · ") + String(format: "%.1fGB", Double(list.map(\.bytes).reduce(0, +)) / 1e9)
    }

    // What Ollama already has: in the account list or not, with Delete. Ollama off: why the list is empty.
    @ViewBuilder private var installedRows: some View {
        if let list = store.installed {
            if list.isEmpty { LocalNote(text: L("아직 없어요. 아래에서 찾아서 넣고 받아요.", "Nothing yet. Find a model below, put it here and get it.")) }
            ForEach(list, id: \.name) { item in
                LocalRow(title: LocalModel.title(for: item.name), detail: item.name + " · " + String(format: "%.1fGB", Double(item.bytes) / 1e9),
                         vision: item.capabilities?.contains("vision")) {
                    if let loaded = watch.loaded, !loaded.server, LocalModel.matches(item.name, loaded.name) {
                        Image(systemName: "circle.fill").font(.system(size: 7)).foregroundStyle(.green).help(L("지금 메모리에 있어요", "In memory now"))
                    }
                    if LocalModel.sortOnly(item.name) {
                        Text(L("더 이상 안 씀 · 지워도 돼요", "No longer used · safe to delete")).font(.system(size: 11)).foregroundStyle(.secondary)
                            .help(L("메시지 판정은 이제 연결된 AI의 싼 모델이 해요", "Messages are now judged by a cheap model of a connected AI"))
                    } else if model.hasLocal(item.name) {
                        Image(systemName: "checkmark").foregroundStyle(.green).help(L("계정 목록에 있어요", "In the account list"))
                    } else {
                        Button(L("목록에 추가", "Add to List")) { model.addInstalled(item.name) }
                    }
                    Button { confirmDelete(item) } label: { Image(systemName: "trash") }
                        .buttonStyle(.plainHit).foregroundStyle(.secondary).help(L("모델 파일 지우기", "Delete model files"))
                }
            }
        } else if LocalModel.binary == nil {
            LocalNote(text: L("Ollama가 아직 없어요. 처음 받을 때 설치해요.", "Ollama is not installed yet. It is installed with the first model."))
        } else if store.checked {
            LocalNote(text: L("Ollama가 꺼져 있어서 설치된 모델을 읽지 못해요. 위의 [켜기]로 켜요.", "Ollama is off, so its models cannot be read. Turn it on with Start above."), warn: true)
        } else {
            ProgressView().controlSize(.small).padding(10)
        }
        if let failure = store.startFailure { LocalNote(text: failure, warn: true) }
    }

    // The "to get" list, and downloads under way that started elsewhere (the account row, message sorting).
    private var ollamaWanted: [LocalWanted] {
        var list = store.wanted.filter { $0.engine == .ollama && !store.isInstalled($0.name) }
        for name in store.pulls.keys.sorted() where !list.contains(where: { LocalModel.same($0.name, name) }) {
            list.append(LocalWanted(engine: .ollama, name: name, title: LocalModel.title(for: name), gb: store.catalog.first { LocalModel.same($0.name, name) }?.sizeGB))
        }
        return list
    }

    private func sizeLine(_ name: String, _ gb: Double?) -> String {
        name + (gb.map { String(format: L(" · 약 %.1fGB · 메모리 약 %.0fGB", " · about %.1f GB · about %.0f GB memory"), $0, LocalModel.memoryNeed(downloadGB: $0).rounded(.up)) } ?? "")
    }
    private func isPick(_ name: String) -> Bool { store.catalog.contains { LocalModel.same($0.name, name) } }

    @ViewBuilder private var wantedRows: some View {
        ForEach(ollamaWanted) { item in
            let entry = store.catalog.first { LocalModel.same($0.name, item.name) }
            let fit = item.gb.map { LocalModel.fit(downloadGB: $0, memoryGB: memory).title } ?? ""
            let failure = store.failures[LocalModel.normalized(item.name)]
            LocalRow(title: item.title, tag: entry == nil ? nil : L("추천", "Pick"), detail: sizeLine(item.name, item.gb),
                     note: failure ?? [fit, entry?.summary ?? ""].filter { !$0.isEmpty }.joined(separator: " · "), warn: failure != nil, vision: entry?.vision) {
                action(item.name, gb: item.gb)
                if store.wanted.contains(where: { $0.id == item.id }) {
                    Button { store.unwant(item.id) } label: { Image(systemName: "xmark") }.buttonStyle(.plainHit).foregroundStyle(.secondary)
                        .help(L("목록에서 빼기 (받은 파일은 그대로)", "Take off the list (files stay)"))
                }
            }
        }
    }

    // Nothing here yet: three of the recommended list, greyed, to start with.
    @ViewBuilder private var suggestions: some View {
        if store.installed?.isEmpty != false && ollamaWanted.isEmpty && filter.isEmpty {
            LocalNote(text: L("처음이면 이런 모델부터 넣어 보세요.", "New here? Start with one of these."))
            ForEach(store.catalog.filter { LocalModel.fit(downloadGB: $0.sizeGB, memoryGB: memory) == .good }.prefix(3), id: \.name) { entry in
                LocalRow(title: entry.title, tag: L("제안", "Suggested"), detail: sizeLine(entry.name, entry.sizeGB), note: entry.summary, vision: entry.vision, dimmed: true) {
                    Button(L("넣기", "Add")) { store.wantOllama(entry.name) }
                }
            }
        }
    }

    @ViewBuilder private var ollamaSearch: some View {
        Divider().padding(.horizontal, 10).padding(.top, 4)
        HStack(spacing: 6) {
            TextField(L("찾아서 목록에 넣기 (예: qwen3, gemma4:e4b)", "Find and put here (e.g. qwen3, gemma4:e4b)"), text: $store.query)
                .textFieldStyle(.roundedBorder)
                .onSubmit { store.wantOllama(store.query) }
            if store.checking { ProgressView().controlSize(.small) }
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .help(L("추천 목록과 ollama.com에서 찾아요. 이름 그대로(예: qwen3:8b) Enter를 누르면 크기를 확인한 뒤 넣어요.",
                "Searches the recommended list and ollama.com. A full name (e.g. qwen3:8b) and Enter checks its size and puts it here."))
        if !filter.isEmpty { ollamaResults }
    }

    // The recommended list first, then ollama.com (pick a size from the menu), then the name as typed.
    @ViewBuilder private var ollamaResults: some View {
        let listed = Set(store.wanted.filter { $0.engine == .ollama }.map { LocalModel.normalized($0.name) })
        let picks = store.catalog.filter { shown($0.name, $0.title) && !store.isInstalled($0.name) && !listed.contains(LocalModel.normalized($0.name)) }.prefix(5)
        let families = store.library.filter { shown($0.name, $0.summary) }.prefix(6)
        let typed = LocalModel.normalized(store.query)
        ForEach(Array(picks), id: \.name) { entry in
            LocalRow(title: entry.title, tag: L("추천", "Pick"),
                     detail: sizeLine(entry.name, entry.sizeGB) + " · " + LocalModel.fit(downloadGB: entry.sizeGB, memoryGB: memory).title, vision: entry.vision) {
                Button(L("넣기", "Add")) { store.wantOllama(entry.name) }
            }
        }
        ForEach(Array(families), id: \.name) { family in
            LocalRow(title: family.name, tag: "ollama.com", detail: family.sizes.joined(separator: " · "), note: family.summary,
                     vision: family.capabilities.contains("vision")) {
                Menu {
                    ForEach(family.sizes, id: \.self) { size in sizeButton(family.name + ":" + size, tag: size) }
                } label: { Text(L("넣기", "Add")) }
                .fixedSize()
            }
        }
        if store.query.contains(":") && !isPick(typed) {
            LocalRow(title: typed, detail: L("이 이름 그대로 (크기를 확인하고 넣어요)", "This name as typed (its size is checked first)")) {
                Button(L("넣기", "Add")) { store.wantOllama(typed) }.disabled(store.checking)
            }
        }
        if store.loadingLibrary { ProgressView().controlSize(.small).padding(.horizontal, 10).padding(.vertical, 4) }
        if picks.isEmpty && families.isEmpty && !store.loadingLibrary && !store.query.contains(":") {
            LocalNote(text: L("찾은 게 없어요. 이름과 크기(예: qwen3:8b)를 그대로 쓰고 Enter를 누르면 넣어요.", "Nothing found. Type a name with its size (e.g. qwen3:8b) and press Enter to put it here."))
        }
    }

    private func sizeButton(_ name: String, tag: String) -> some View {
        let gb = LocalModel.estimatedGB(tag) ?? 0
        return Button(String(format: "%@ · ~%.1fGB · %@", tag, gb, LocalModel.fit(downloadGB: gb, memoryGB: memory).title)) { store.wantOllama(name) }
            .disabled(store.isInstalled(name) || store.checking)
    }

    // Download, the progress of one under way, or Add to List when the files are here but the entry is not.
    @ViewBuilder private func action(_ name: String, gb: Double?) -> some View {
        if let pull = store.pulling(name) {
            VStack(alignment: .trailing, spacing: 2) {
                if let fraction = pull.fraction { ProgressView(value: fraction).frame(width: 90) } else { ProgressView().controlSize(.small) }
                Text(pull.fraction.map { "\(Int($0 * 100))%" } ?? pull.status).font(.system(size: 9)).foregroundStyle(.secondary).lineLimit(1).frame(maxWidth: 90)
            }
            Button { store.cancel(name) } label: { Image(systemName: "xmark.circle") }.buttonStyle(.plainHit).foregroundStyle(.secondary)
                .help(L("받기 취소", "Cancel download"))
        } else if model.hasLocal(name) && store.isInstalled(name) {
            Image(systemName: "checkmark").foregroundStyle(.green).help(L("받아서 계정 목록에 있어요", "Downloaded and in the account list"))
        } else if store.isInstalled(name) {
            Button(L("목록에 추가", "Add to List")) { model.addInstalled(name) }
        } else {
            Button(L("받기", "Get")) { store.install(name, app: model, downloadGB: gb) }
        }
    }

    private func confirmDelete(_ item: LocalModel.Installed) {
        let alert = NSAlert()
        alert.messageText = L("\(item.name) 파일을 지울까요?", "Delete \(item.name)?")
        alert.informativeText = L("디스크 \(String(format: "%.1f", Double(item.bytes) / 1e9))GB가 비워지고, 이 모델을 쓰는 계정 줄도 목록에서 빠져요. 나중에 다시 받을 수 있어요.",
                                  "Frees \(String(format: "%.1f", Double(item.bytes) / 1e9)) GB of disk and removes its entries from the account list. You can download it again later.")
        alert.addButton(withTitle: L("지우기", "Delete"))
        alert.addButton(withTitle: L("취소", "Cancel"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        model.removeLocalEntries { $0.server == nil && LocalModel.matches(item.name, LocalModel.variant($0).model) }
        store.delete(item.name)
    }

    // MARK: Local servers

    // The servers in the list (MLX models have their own tab), the examples (the editor opens filled in, so the start
    // command is seen before it is saved), and one typed in.
    @ViewBuilder private var serversTab: some View {
        Text(L("OpenAI 호환 서버 (llama.cpp, LM Studio 등) · 이 Mac 주소만", "OpenAI-compatible servers (llama.cpp, LM Studio…) · this Mac's addresses only"))
            .font(.system(size: 11)).foregroundStyle(.secondary)
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                LocalBox(title: L("연결된 서버", "Connected servers"), detail: servers.isEmpty ? "" : "\(servers.count)") {
                    if servers.isEmpty { LocalNote(text: L("아직 없어요. 예시를 고르거나 직접 추가해요.", "None yet. Pick an example or add your own.")) }
                    ForEach(servers, id: \.id) { account in
                        LocalRow(title: account.name, detail: (account.model ?? "") + " · " + (account.server ?? ""),
                                 note: account.serverCommand == nil ? L("직접 켜는 서버", "Started by hand") : L("부르면 앱이 켜고, 유지 시간이 지나면 꺼요", "The app starts it when called and stops it after the keep time")) {
                            if watch.loaded?.isFor(account) == true {
                                Image(systemName: "circle.fill").font(.system(size: 7)).foregroundStyle(.green).help(L("지금 메모리에 있어요", "In memory now"))
                            }
                            Image(systemName: "checkmark").foregroundStyle(.green).help(L("계정 목록에 있어요", "In the account list"))
                            Button(L("설정", "Settings")) { store.editServer(account) }
                        }
                    }
                }
                presetsBox
                LocalBox(title: L("직접 추가", "Your own")) {
                    HStack {
                        Text(L("내 서버를 주소·모델·시작 명령으로 연결해요.", "Connect your server by its address, model and start command."))
                            .font(.system(size: 10)).foregroundStyle(.secondary)
                        Spacer()
                        Button(L("직접 추가…", "Add Your Own…")) { store.newServer() }
                    }
                    .controlSize(.small)
                    .padding(.horizontal, 10).padding(.vertical, 5)
                }
            }
        }
    }

    @ViewBuilder private var presetsBox: some View {
        let open = LocalServer.presets.filter { !model.hasServer($0.model) }
        let hidden = open.filter { store.hiddenPresets.contains($0.model) }
        let list = open.filter { store.showHidden || !store.hiddenPresets.contains($0.model) }
        if !open.isEmpty {
            LocalBox(title: L("예시", "Examples"), detail: L("GitHub 목록", "GitHub list")) {
                ForEach(list, id: \.model) { preset in
                    LocalRow(title: preset.title, detail: preset.model + (preset.sizeGB.map { String(format: L(" · 약 %.1fGB", " · about %.1f GB"), $0) } ?? ""),
                             note: preset.summary) {
                        Button(L("추가…", "Add…")) { store.newServer(preset) }
                        if store.hiddenPresets.contains(preset.model) {
                            Button(L("다시 보이기", "Show Again")) { store.hiddenPresets.removeAll { $0 == preset.model } }
                        } else {
                            Button { store.hiddenPresets.append(preset.model) } label: { Image(systemName: "xmark") }
                                .buttonStyle(.plainHit).foregroundStyle(.secondary).help(L("목록에서 숨기기", "Hide from the list"))
                        }
                    }
                }
                if !hidden.isEmpty {
                    Button(store.showHidden ? L("숨긴 예시 가리기", "Hide hidden examples") : L("숨긴 예시 \(hidden.count)개 보기", "Show \(hidden.count) hidden")) { store.showHidden.toggle() }
                        .buttonStyle(.link).font(.system(size: 10)).padding(.horizontal, 10).padding(.vertical, 4)
                }
            }
        }
    }

    // MARK: Storage (moved in Settings → Accounts)

    @ViewBuilder private var storageLine: some View {
        HStack(spacing: 4) {
            if let status = store.storage {
                Text(L("저장 위치: ", "Storage: ") + status.displayLocation
                     + (status.missingVolume == nil ? (status.freeBytes.map { " · " + LocalStorage.formatBytes($0) + L(" 남음", " free") } ?? "") : L(" · 연결 안 됨", " · not connected")))
                    .foregroundStyle(status.missingVolume != nil ? Color.red : Color.secondary).lineLimit(1)
                if store.storageMoving { ProgressView().controlSize(.mini); Text(L("옮기는 중", "Moving")).foregroundStyle(.secondary) }
            }
            Spacer(minLength: 4)
            Button(L("옮기기는 설정 → 계정", "Move in Settings → Accounts")) { LocalModelsWindow.openAccounts() }.buttonStyle(.link)
        }
        .font(.system(size: 10))
    }
}

// Where Ollama and MLX models live (Settings → Accounts): internal SSD, external symlink, missing disk, or a custom
// Ollama setting; move it, return it, delete the previous copy.
struct LocalStorageCard: View {
    @ObservedObject var store: LocalModelStore

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            if let status = store.storage {
                let detail = LocalStorage.formatBytes(status.totalBytes)
                    + (status.freeBytes.map { L(" · 남은 공간 ", " · ") + LocalStorage.formatBytes($0) + L("", " free") } ?? "")
                let color: Color = status.missingVolume != nil ? .red : status.customReason != nil ? .orange : .primary
                HStack(spacing: 6) {
                    Text(status.displayLocation).font(.system(size: 12, weight: .medium)).foregroundStyle(color).lineLimit(1)
                    if status.missingVolume == nil {
                        Text("· " + detail).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 4)
                }
                if let custom = status.customReason {
                    Text(custom).font(.system(size: 10)).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                } else if let volume = status.missingVolume {
                    Text(L("모델 폴더가 있는 외장 디스크(\(volume))가 연결돼 있지 않아요.", "The external disk (\(volume)) holding your model folder is not connected."))
                        .font(.system(size: 10)).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                }
                if store.storageMoving {
                    let progress = store.storageProgress
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            if let f = progress?.fraction { ProgressView(value: f) } else { ProgressView().controlSize(.small) }
                            Text(progress.map { $0.step + ($0.totalBytes > 0 ? " · \(LocalStorage.formatBytes($0.copiedBytes)) / \(LocalStorage.formatBytes($0.totalBytes))" : "") }
                                 ?? L("준비하는 중…", "Preparing…"))
                                .font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Button(L("취소", "Cancel")) { store.cancelStorageMove() }
                    }
                } else {
                    HStack(spacing: 6) {
                        Button(L("다른 곳으로 옮기기…", "Move…")) { store.moveStorage() }
                            .disabled(status.customReason != nil || status.missingVolume != nil)
                        if status.isExternal && status.missingVolume == nil && status.customReason == nil {
                            Button(L("내장으로 되돌리기", "Return to Internal")) { store.returnStorageToInternal() }
                        }
                        Spacer(minLength: 0)
                    }
                    if !status.backups.isEmpty {
                        Button(L("이전 사본 지우기 (\(LocalStorage.formatBytes(status.backupBytes)))", "Delete Previous Copy (\(LocalStorage.formatBytes(status.backupBytes)))")) {
                            store.confirmDeleteBackups()
                        }
                    }
                }
                if let note = store.storageMessage {
                    HStack(alignment: .top, spacing: 4) {
                        Text(note).font(.system(size: 10)).foregroundStyle(store.storageError ? Color.orange : Color.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 4)
                        Button { store.storageMessage = nil } label: { Image(systemName: "xmark") }.buttonStyle(.plainHit).foregroundStyle(.secondary)
                    }
                }
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .controlSize(.small)
        .padding(.horizontal, 10).padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// One local server entry: name, address (this Mac only), model, and the command that starts it (optional; it runs
// in a login shell, so it finds what Terminal finds). "Check" asks the address what it offers without starting it.
struct LocalServerEditor: View {
    @ObservedObject var store: LocalModelStore
    @ObservedObject var model: AppModel
    @ObservedObject var draft: LocalModelStore.ServerDraft

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(draft.editing == nil ? L("로컬 서버 추가", "Add Local Server") : L("로컬 서버 설정", "Local Server Settings")).font(.headline)
            field(L("이름", "Name")) { TextField(L("비우면 모델 이름", "Empty: the model name"), text: $draft.name).textFieldStyle(.roundedBorder) }
            field(L("주소", "Address")) {
                HStack(spacing: 6) {
                    TextField(LocalServer.defaultAddress, text: $draft.address).textFieldStyle(.roundedBorder)
                    Button(L("연결 확인", "Check")) { store.checkServer(draft.address) }.disabled(store.serverChecking)
                }
            }
            field(L("모델", "Model")) {
                HStack(spacing: 6) {
                    TextField(L("예: mlx-community/Qwen3-8B-4bit", "e.g. mlx-community/Qwen3-8B-4bit"), text: $draft.model).textFieldStyle(.roundedBorder)
                    if !store.serverModels.isEmpty {
                        Menu(L("고르기", "Pick")) { ForEach(store.serverModels, id: \.self) { name in Button(name) { draft.model = name } } }.fixedSize()
                    }
                }
            }
            if let check = store.serverCheck { Text(check).font(.system(size: 11)).foregroundStyle(.secondary) }
            field(L("시작 명령 (선택)", "Start command (optional)")) {
                TextEditor(text: $draft.command)
                    .font(.system(size: 11, design: .monospaced))
                    .frame(height: 90)
                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.secondary.opacity(0.3)))
            }
            Text(L("명령이 있으면 이 모델을 부를 때 앱이 서버를 켜고, 답한 뒤 유지 시간이 지나거나 다른 내 Mac 모델을 부르면 꺼요. 비우면 서버를 직접 켜 두세요. 명령은 터미널과 같은 환경(zsh)에서 돌아가고, $AI_ILLUMINATI_SERVERS 폴더를 설치 장소로 쓸 수 있어요. 기록: 앱 데이터 폴더의 local-servers.",
                   "With a command the app starts the server when this model is called, and stops it after the keep time or when another model on this Mac is called. Without one, keep the server running yourself. The command runs like in Terminal (zsh) and may install into the $AI_ILLUMINATI_SERVERS folder. Logs: local-servers in the app's data folder."))
                .font(.system(size: 10)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let failure = draft.failure { Text(failure).font(.system(size: 11)).foregroundStyle(.orange) }
            HStack {
                Spacer()
                Button(L("취소", "Cancel")) { store.serverDraft = nil }.keyboardShortcut(.cancelAction)
                Button(draft.editing == nil ? L("목록에 추가", "Add to List") : L("저장", "Save")) {
                    draft.failure = model.saveServer(editing: draft.editing, name: draft.name, address: draft.address, model: draft.model, command: draft.command)
                    if draft.failure == nil { store.serverDraft = nil }
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
        .frame(width: 440)
    }

    private func field<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
            content()
        }
    }
}
