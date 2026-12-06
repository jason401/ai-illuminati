import Cocoa
import SwiftUI
import AIAccounts
import AILocalization
import AIRuntime

// The Ollama models window (Settings → Accounts → Add account → Ollama models): the recommended list grouped by how
// well each model fits this Mac's memory, every model on ollama.com on request, a name typed in, and the models
// already on this Mac. Downloads run inside the app with a progress bar and can be cancelled; deleting frees disk.
// Below them, MLX (MLXModels.swift: one Mac or two over Thunderbolt), then local servers for models Ollama cannot run
// yet (LocalServer.swift): examples from the list, or any server typed in, with its address on this Mac, model name and
// an optional start command.
final class LocalModelStore: ObservableObject {
    static let shared = LocalModelStore()

    struct Pull { var status: String; var fraction: Double?; let cancellation: DebateCancellation }

    @Published var catalog = LocalModel.catalog
    @Published var library: [LocalModel.LibraryModel] = []
    @Published var loadingLibrary = false
    @Published var installed: [LocalModel.Installed]?   // nil: Ollama is off or not installed
    @Published var checked = false                       // asked Ollama at least once
    @Published var version: String?                      // Ollama's, nil while it is off
    @Published var failures: [String: String] = [:]      // why the last download failed, by normalized model name
    @Published var pulls: [String: Pull] = [:]           // by normalized model name
    @Published var message: String?                      // the last failure, shown at the top
    @Published var query = ""
    @Published var showAll = false {
        didSet { if showAll { loadLibrary() } }
    }
    @Published var checking = false                      // looking up a typed name's size
    @Published var storage: LocalStorage.Status?
    @Published var storageMoving = false
    @Published var storageProgress: LocalStorage.Progress?
    @Published var storageMessage: String?
    @Published var storageError = false
    private var storageCancellation: DebateCancellation?
    // Server examples the user hid (by model name); "Show all" lists them again with a button to bring them back.
    @Published var hiddenPresets = UserDefaults.app.stringArray(forKey: "localModels.hiddenServerPresets") ?? [] {
        didSet { UserDefaults.app.set(hiddenPresets, forKey: "localModels.hiddenServerPresets") }
    }

    func refresh(then done: (() -> Void)? = nil) {
        DispatchQueue.global(qos: .userInitiated).async {
            let list = LocalModel.installed(timeout: 2)
            let version = list == nil ? nil : LocalModel.version()
            let storage = LocalStorage.status(ollamaModelCount: list?.count)
            DispatchQueue.main.async {
                self.installed = list; self.version = version; self.storage = storage; self.checked = true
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

    func isInstalled(_ model: String) -> Bool { installed?.contains { LocalModel.matches($0.name, model) } ?? false }
    func pulling(_ model: String) -> Pull? { pulls[LocalModel.normalized(model)] }

    // Asks for the exact size first (the registry also says whether the name exists), then the usual install.
    func install(_ name: String, app: AppModel) {
        let model = LocalModel.normalized(name)
        guard !model.isEmpty, model != ":latest", pulling(model) == nil else { return }
        if let entry = catalog.first(where: { LocalModel.same($0.name, model) }) { return app.addLocal(model, downloadGB: entry.sizeGB) }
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

    func show(model: AppModel) {
        if window == nil {
            let host = NSHostingController(rootView: LocalModelsView(store: .shared, model: model).frame(width: 480, height: 640))
            let w = NSWindow(contentViewController: host)
            w.styleMask = [.titled, .closable, .miniaturizable]
            w.title = L("내 Mac 모델 (Ollama · MLX · 로컬 서버)", "Models on This Mac (Ollama · MLX · Local Servers)")
            w.isReleasedWhenClosed = false
            w.center()
            window = w
        }
        LocalModelStore.shared.refresh()
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        MLXStore.shared.start()
    }
}

struct LocalModelsView: View {
    @ObservedObject var store: LocalModelStore
    @ObservedObject var model: AppModel

    private var memory: Double { LocalModel.memoryGB }
    private var filter: String { store.query.trimmingCharacters(in: .whitespaces).lowercased() }
    private func shown(_ text: String...) -> Bool { filter.isEmpty || text.contains { $0.lowercased().contains(filter) } }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L("이 Mac: 메모리 \(Int(memory.rounded()))GB · ", "This Mac: \(Int(memory.rounded())) GB memory · ") + ollamaState)
                .font(.system(size: 11)).foregroundStyle(.secondary)
            HStack(spacing: 6) {
                TextField(L("찾기, 또는 이름으로 받기 (예: qwen3:8b)", "Search, or download by name (e.g. qwen3:8b)"), text: $store.query)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { store.install(store.query, app: model) }
                Button(L("이름으로 받기", "Download")) { store.install(store.query, app: model) }
                    .disabled(filter.isEmpty || store.checking)
            }
            Toggle(L("모두 보기 (ollama.com 전체, 이 Mac에 너무 큰 모델 포함)", "Show all (everything on ollama.com, including models too big for this Mac)"), isOn: $store.showAll)
                .toggleStyle(.checkbox).font(.system(size: 11))
            if let message = store.message {
                HStack(alignment: .top) {
                    Text(message).font(.system(size: 11)).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button { store.message = nil } label: { Image(systemName: "xmark") }.buttonStyle(.plainHit).foregroundStyle(.secondary)
                }
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    storageSection
                    installedSection
                    ForEach([LocalModel.Fit.good, .tight, .tooBig], id: \.rawValue) { fit in
                        if fit != .tooBig || store.showAll { recommended(fit) }
                    }
                    MLXSection(store: .shared, model: model, filter: filter)
                    serverSection
                    if store.showAll { librarySection }
                }
            }
            .background(Color(nsColor: .controlBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 8))
            Text(L("크기와 메모리는 대략이에요. 메모리에는 한 번에 한 모델만 올라가요.", "Sizes and memory are approximate. Only one model is in memory at a time."))
                .font(.system(size: 10)).foregroundStyle(.secondary)
        }
        .padding(14)
        .sheet(item: $store.serverDraft) { draft in LocalServerEditor(store: store, model: model, draft: draft) }
    }

    private var ollamaState: String {
        if LocalModel.binary == nil { return L("Ollama 없음 (처음 받을 때 설치)", "Ollama not installed (installed with the first model)") }
        return store.installed == nil ? L("Ollama 꺼짐 (받을 때 켜요)", "Ollama off (starts when downloading)") : L("Ollama 켜짐", "Ollama running")
    }

    private func header(_ title: String) -> some View {
        Text(title).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
            .padding(.horizontal, 10).padding(.top, 10).padding(.bottom, 4)
    }

    // Where Ollama and MLX models live: internal SSD, external symlink, missing disk, or custom Ollama setting.
    @ViewBuilder private var storageSection: some View {
        if let status = store.storage {
            let detail = LocalStorage.formatBytes(status.totalBytes)
                + (status.freeBytes.map { L(" · 남은 공간 ", " · ") + LocalStorage.formatBytes($0) + L("", " free") } ?? "")
            let color: Color = status.missingVolume != nil ? .red : status.customReason != nil ? .orange : .primary
            header(L("모델 저장 위치", "Model storage"))
            VStack(alignment: .leading, spacing: 5) {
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
                        if !status.backups.isEmpty {
                            Button(L("이전 사본 지우기 (\(LocalStorage.formatBytes(status.backupBytes)))", "Delete Previous Copy (\(LocalStorage.formatBytes(status.backupBytes)))")) {
                                store.confirmDeleteBackups()
                            }
                        }
                        Spacer(minLength: 0)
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
            }
            .controlSize(.small)
            .padding(8)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.08)))
            .padding(.horizontal, 10).padding(.vertical, 4)
        }
    }

    // What Ollama already has: in the list or not, with Delete.
    @ViewBuilder private var installedSection: some View {
        let list = (store.installed ?? []).filter { shown($0.name, LocalModel.title(for: $0.name)) }
        if !list.isEmpty {
            header(L("이 Mac에 있음", "On this Mac"))
            // Own ids: the same name also shows under Recommended, and a shared id in one LazyVStack makes SwiftUI draw the wrong row.
            ForEach(list.map { (id: "installed/" + $0.name, item: $0) }, id: \.id) { pair in
                let item = pair.item
                row(title: LocalModel.title(for: item.name), detail: item.name + " · " + String(format: "%.1fGB", Double(item.bytes) / 1e9),
                    vision: item.capabilities?.contains("vision")) {
                    if LocalModel.sortOnly(item.name) {
                        Text(L("메시지 판정용", "Sorts messages")).font(.system(size: 11)).foregroundStyle(.secondary)
                            .help(L("설정 → 채팅 → AI별 설정의 메시지 판정에서 써요", "Used in Message sorting, Settings → Chat → Settings by AI"))
                    } else if model.hasLocal(item.name) {
                        Image(systemName: "checkmark").foregroundStyle(.green).help(L("계정 목록에 있어요", "In the account list"))
                    } else {
                        Button(L("목록에 추가", "Add to List")) { model.addInstalled(item.name) }
                    }
                    Button { confirmDelete(item) } label: { Image(systemName: "trash") }
                        .buttonStyle(.plainHit).foregroundStyle(.secondary).help(L("모델 파일 지우기", "Delete model files"))
                }
            }
        }
    }

    @ViewBuilder private func recommended(_ fit: LocalModel.Fit) -> some View {
        let list = store.catalog.filter { LocalModel.fit(downloadGB: $0.sizeGB, memoryGB: memory) == fit && shown($0.name, $0.title) }
        if !list.isEmpty {
            header(L("추천 · ", "Recommended · ") + fit.title)
            ForEach(list, id: \.name) { entry in
                row(title: entry.title,
                    detail: entry.name + String(format: L(" · 약 %.1fGB · 메모리 약 %.0fGB", " · about %.1f GB · about %.0f GB memory"), entry.sizeGB, LocalModel.memoryNeed(downloadGB: entry.sizeGB).rounded(.up)),
                    note: entry.summary, vision: entry.vision) { action(entry.name) }
            }
        }
    }

    // Local servers: the entries in the list (their settings), the examples (the editor opens filled in, so the start
    // command is seen before it is saved), and one typed in.
    @ViewBuilder private var serverSection: some View {
        header(L("로컬 서버 · Ollama에 아직 없는 모델 (OpenAI 호환)", "Local servers · models Ollama cannot run yet (OpenAI-compatible)"))
        ForEach(model.localEntries.filter { LocalServer.isServer($0) && shown($0.name, $0.model ?? "") }, id: \.id) { account in
            row(title: account.name, detail: (account.model ?? "") + " · " + (account.server ?? ""),
                note: account.serverCommand == nil ? L("직접 켜는 서버", "Started by hand") : L("부르면 앱이 켜고, 유지 시간이 지나면 꺼요", "The app starts it when called and stops it after the keep time"), vision: nil) {
                Image(systemName: "checkmark").foregroundStyle(.green).help(L("계정 목록에 있어요", "In the account list"))
                Button(L("설정", "Settings")) { store.editServer(account) }
            }
        }
        ForEach(LocalServer.presets.filter { !model.hasServer($0.model) && shown($0.title, $0.model) && (store.showAll || !store.hiddenPresets.contains($0.model)) }, id: \.model) { preset in
            row(title: preset.title, detail: preset.model + (preset.sizeGB.map { String(format: L(" · 약 %.1fGB", " · about %.1f GB"), $0) } ?? ""),
                note: preset.summary, vision: nil) {
                Button(L("추가…", "Add…")) { store.newServer(preset) }
                if store.hiddenPresets.contains(preset.model) {
                    Button(L("다시 보이기", "Show Again")) { store.hiddenPresets.removeAll { $0 == preset.model } }
                } else {
                    Button { store.hiddenPresets.append(preset.model) } label: { Image(systemName: "xmark") }
                        .buttonStyle(.plainHit).foregroundStyle(.secondary)
                        .help(L("목록에서 숨기기 (모두 보기를 켜면 다시 보여요)", "Hide from the list (Show all brings it back)"))
                }
            }
        }
        HStack {
            Text(L("MLX, llama.cpp, LM Studio 같은 서버를 이 Mac에서 띄워 연결해요.", "Connect a server on this Mac such as MLX, llama.cpp or LM Studio."))
                .font(.system(size: 10)).foregroundStyle(.secondary)
            Spacer()
            Button(L("직접 추가…", "Add Your Own…")) { store.newServer() }
        }
        .controlSize(.small)
        .padding(.horizontal, 10).padding(.vertical, 5)
    }

    // Every model family on ollama.com: pick a size from the menu (the exact size is checked before downloading).
    @ViewBuilder private var librarySection: some View {
        header(L("ollama.com 전체", "Everything on ollama.com"))
        if store.loadingLibrary {
            ProgressView().controlSize(.small).padding(10)
        }
        ForEach(store.library.filter { shown($0.name, $0.summary) }, id: \.name) { family in
            row(title: family.name, detail: family.capabilities.joined(separator: " · "), note: family.summary, vision: family.capabilities.contains("vision")) {
                Menu {
                    ForEach(family.sizes, id: \.self) { size in sizeButton(family.name + ":" + size, tag: size) }
                } label: { Text(L("받기", "Get")) }
                .fixedSize()
            }
        }
    }

    private func sizeButton(_ name: String, tag: String) -> some View {
        let gb = LocalModel.estimatedGB(tag) ?? 0
        return Button(String(format: "%@ · ~%.1fGB · %@", tag, gb, LocalModel.fit(downloadGB: gb, memoryGB: memory).title)) { store.install(name, app: model) }
            .disabled(model.hasLocal(name) || store.pulling(name) != nil)
    }

    // Download, the progress of one under way, or a check when it is already in the list.
    @ViewBuilder private func action(_ name: String) -> some View {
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
            Button(L("받기", "Get")) { store.install(name, app: model) }
        }
    }

    private func row<Trailing: View>(title: String, detail: String, note: String = "", vision: Bool?, @ViewBuilder trailing: () -> Trailing) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    Text(title).font(.system(size: 12, weight: .medium)).lineLimit(1)
                    if vision == true {
                        Image(systemName: "photo").font(.system(size: 9)).foregroundStyle(.secondary).help(L("그림을 읽어요", "Reads pictures"))
                    }
                }
                Text(detail).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1)
                if !note.isEmpty { Text(note).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(2) }
            }
            Spacer(minLength: 6)
            trailing()
        }
        .controlSize(.small)
        .padding(.horizontal, 10).padding(.vertical, 5)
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
