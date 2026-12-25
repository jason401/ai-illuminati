import Cocoa
import SwiftUI
import AIAccounts
import AILocalization
import AIModels
import AIRuntime

// MLX (LocalMLXCluster.swift). Settings → Accounts holds MLX itself (install, update on both Macs) and the link to the other
// Mac (stages 0–5, [Connect] on both Macs, ping, memory of both, "prepare to unplug"); the models window's MLX tab
// holds the models for one Mac or two: what is here, the "to get" list and the Hugging Face search, with install,
// delete and progress. A model joins the account list when it is installed; asking it starts the helper's server.
// The ssh settings stay behind the ⋯ menu for those who set them up before.
final class MLXStore: ObservableObject {
    static let shared = MLXStore()

    struct Pull { var peer = false; var fraction: Double?; let cancellation = DebateCancellation() }

    @Published var status: MLXCluster.Status?
    @Published var checking = false
    @Published var updating: String?        // the step under way
    @Published var updateResult: String?
    @Published var pulls: [String: Pull] = [:]   // by repo
    @Published var message: String?
    @Published var detaching = false
    @Published var detached = false          // both Macs are cleaned up: the cable may go
    @Published var editingLink = false
    @Published var typed = "" {   // the MLX tab's search
        didSet { if typed != oldValue { search() } }
    }
    @Published var found: [MLXCluster.Found] = []
    @Published var searching = false
    @Published var searchFailed = false
    @Published var checkingName = false
    private var searchWork: DispatchWorkItem?
    @Published var speed: LocalServer.Speed?
    // Picture models (ImageEngine): converted ones here, and gets under way (download, then conversion).
    struct ImagePull { var step = "download"; var fraction: Double?; let cancellation = DebateCancellation() }
    @Published var images: [ImageEngine.Model] = []
    @Published var imagePulls: [String: ImagePull] = [:]
    @Published var pairFailure: String?
    private var timer: Timer?
    private var lastDeep = Date.distantPast
    private var reading = false
    private var matched = false              // the MLX of both Macs was matched once this session

    // While the models window or Settings → Accounts is open: the cable and a ping every 3 s, the other Mac every 20 s
    // while a cable is in. Both call it; a timer already running keeps going.
    func start() {
        guard timer == nil else { return refresh(deep: false) }
        refresh(deep: true)
        timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] timer in
            guard let self else { return timer.invalidate() }
            guard LocalModelsWindow.shared.isVisible || SettingsWindow.accountsShown else { timer.invalidate(); self.timer = nil; return }
            self.refresh(deep: self.status?.link.cable == true && Date().timeIntervalSince(self.lastDeep) > 20)
        }
    }

    func refresh(deep: Bool) {
        guard !reading else { return }
        reading = true
        if deep { checking = true; lastDeep = Date() }
        DispatchQueue.global(qos: .userInitiated).async {
            let fresh = MLXCluster.status(deep: deep, after: self.status)
            let images = ImageEngine.installed()
            DispatchQueue.main.async {
                self.reading = false
                self.checking = false
                self.speed = LocalServer.lastSpeed
                self.images = images
                guard let fresh else { return }
                if fresh.here.running != nil { self.detached = false }
                let justPaired = fresh.link.paired == true && self.status?.link.paired != true && self.status != nil
                self.status = fresh
                if justPaired { self.lastDeep = .distantPast }   // the next tick asks the other Mac at once
                // Paired and the other Mac answers, but no MLX in common: both get the newest, once a session.
                if deep, fresh.link.mode == "pair", fresh.link.stage == 3, fresh.link.common == nil, fresh.here.venvs.isEmpty == false,
                   fresh.link.remote != nil, self.updating == nil, !self.matched {
                    self.matched = true
                    self.update()
                }
            }
        }
    }

    var installed: [MLXCluster.Model] { status?.here.models ?? [] }
    func has(_ repo: String) -> Bool { installed.contains { $0.repo == repo && $0.complete } }
    // nil while the other Mac has not been asked.
    func peerHas(_ repo: String) -> Bool? { status?.link.remote.map { $0.models.contains { $0.repo == repo && $0.complete } } }
    // Paired and split by layers, a model on one Mac only runs on both: the other part goes over the cable as it
    // starts (mlx_cluster.py, mlx_stream.py), when the other Mac's app can take it.
    var peerStreams: Bool { status?.link.mode == "pair" && (status?.link.remote?.stream ?? 0) >= 1 }
    // Ready for two Macs: on the other Mac too, or it can come over the cable. nil while the other Mac has not been asked.
    func peerReady(_ repo: String, pipeline: Bool) -> Bool? { peerHas(repo).map { $0 || (pipeline && peerStreams) } }
    // Models on the other Mac only (whole there): they run on both Macs, this Mac's part coming over the cable.
    var peerOnly: [MLXCluster.Model] {
        guard peerStreams else { return [] }
        return (status?.link.remote?.models ?? []).filter { $0.complete && !has($0.repo) }
    }

    func update() {
        guard updating == nil else { return }
        updating = L("확인하는 중…", "Checking…")
        updateResult = nil
        DispatchQueue.global(qos: .userInitiated).async {
            let result = MLXCluster.update { line in DispatchQueue.main.async { self.updating = line } }
            DispatchQueue.main.async {
                self.updating = nil
                self.updateResult = result.summary
                self.refresh(deep: true)
            }
        }
    }

    func pull(_ repo: String, title: String, pair: Bool, pipeline: Bool, revision: String?, app: AppModel) {
        guard pulls[repo] == nil else { return }
        let pull = Pull()
        pulls[repo] = pull
        message = nil
        DispatchQueue.global(qos: .userInitiated).async {
            let failure = MLXCluster.pull(repo, revision: revision, pair: pair, cancellation: pull.cancellation) { peer, fraction in
                DispatchQueue.main.async { self.pulls[repo]?.peer = peer; self.pulls[repo]?.fraction = fraction }
            }
            DispatchQueue.main.async {
                self.pulls[repo] = nil
                if let failure, failure != "Cancelled" { self.message = "\(title): \(failure)" }
                if failure == nil {
                    self.add(repo, title: title, pair: pair, pipeline: pipeline, app: app)
                    LocalModelStore.shared.got(.mlx, repo, pair: pair)
                }
                self.refresh(deep: pair)
            }
        }
    }
    func cancel(_ repo: String) { pulls[repo]?.cancellation.cancel() }

    func pullImage(_ repo: String, title: String) {
        guard imagePulls[repo] == nil else { return }
        let pull = ImagePull()
        imagePulls[repo] = pull
        message = nil
        DispatchQueue.global(qos: .userInitiated).async {
            let failure = ModelHub.install(.local(recordID: ModelRecord.id(.image, repo)), cancel: pull.cancellation) { step, fraction in
                DispatchQueue.main.async { self.imagePulls[repo]?.step = step; self.imagePulls[repo]?.fraction = fraction }
            }
            DispatchQueue.main.async {
                self.imagePulls[repo] = nil
                if let failure, failure != "Cancelled" { self.message = "\(title): \(failure)" }
                self.refresh(deep: false)
            }
        }
    }
    func deleteImage(_ repo: String, title: String) {
        DispatchQueue.global(qos: .userInitiated).async {
            let failure = ModelHub.remove(.local(recordID: ModelRecord.id(.image, repo)))
            DispatchQueue.main.async {
                if let failure { self.message = "\(title): \(failure)" }
                self.refresh(deep: false)
            }
        }
    }

    // Hugging Face, half a second after the typing stops. A name with "/" is also looked up as typed.
    private func search() {
        searchWork?.cancel()
        let words = typed.trimmingCharacters(in: .whitespaces)
        guard !words.isEmpty else { found = []; searching = false; searchFailed = false; return }
        let work = DispatchWorkItem { [weak self] in
            let list = MLXCluster.search(words)
            DispatchQueue.main.async {
                guard let self, self.typed.trimmingCharacters(in: .whitespaces) == words else { return }
                self.searching = false
                self.searchFailed = list == nil
                self.found = list ?? []
            }
        }
        searching = true
        searchWork = work
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 0.5, execute: work)
    }

    // One Mac when it fits under this Mac's GPU limit with room to answer, else two by layers.
    func fitsHere(_ gb: Double) -> Bool {
        gb * 1.1 + 1 <= status?.here.memory?.gpuLimitGb ?? LocalModel.memoryGB * 0.7
    }

    // Onto the "to get" list. A guessed size is replaced by the files' own once Hugging Face says it; `suggested`
    // (one Mac or two picked from the guess) is picked again from the real size.
    func want(_ repo: String, title: String, gb: Double?, pair: Bool, pipeline: Bool, revision: String? = nil, exact: Bool = false, suggested: Bool = false) {
        let item = LocalWanted(engine: .mlx, name: repo, title: title, gb: gb, pair: pair, pipeline: pipeline, revision: revision)
        LocalModelStore.shared.want(item)
        typed = ""
        guard !exact else { return }
        DispatchQueue.global(qos: .utility).async {
            guard let size = MLXCluster.downloadGB(repo) else { return }
            DispatchQueue.main.async {
                let store = LocalModelStore.shared
                guard let at = store.wanted.firstIndex(where: { $0.id == item.id }) else { return }
                var fixed = store.wanted[at]
                fixed.gb = size
                if suggested { fixed.pair = !self.fitsHere(size); fixed.pipeline = true }
                var list = store.wanted
                list.remove(at: at)
                if let same = list.firstIndex(where: { $0.id == fixed.id }) { list[same] = fixed } else { list.insert(fixed, at: at) }
                store.wanted = list
            }
        }
    }

    // A full name typed in: it must exist (its file list answers) before it joins the list.
    func wantTyped(_ repo: String) {
        guard !checkingName else { return }
        checkingName = true
        DispatchQueue.global(qos: .userInitiated).async {
            let size = MLXCluster.downloadGB(repo)
            DispatchQueue.main.async {
                self.checkingName = false
                guard let size else {
                    self.message = L("Hugging Face에서 '\(repo)'를 찾지 못했어요. 이름(예: mlx-community/Qwen3-8B-4bit)을 확인해 주세요.",
                                     "Could not find “\(repo)” on Hugging Face. Check the name (for example mlx-community/Qwen3-8B-4bit).")
                    return
                }
                let one = self.fitsHere(size)
                self.want(repo, title: LocalServer.title(for: repo), gb: size, pair: !one, pipeline: true, exact: true)
            }
        }
    }

    func entryExists(_ repo: String, pair: Bool, app: AppModel) -> Bool {
        app.localEntries.contains { MLXCluster.isMLX($0) && $0.model == repo && MLXCluster.isPair($0) == pair }
    }
    func add(_ repo: String, title: String, pair: Bool, pipeline: Bool, app: AppModel) {
        guard !entryExists(repo, pair: pair, app: app) else { return }
        var entry = MLXCluster.account(repo: repo, title: title, pair: pair, pipeline: pipeline)
        entry.name = LocalModel.shortName(entry)
        app.addLocalEntry(entry)
    }

    func delete(_ repo: String, pair: Bool, app: AppModel) {
        let alert = NSAlert()
        alert.messageText = L("\(LocalServer.title(for: repo)) 파일을 지울까요?", "Delete \(LocalServer.title(for: repo))?")
        alert.informativeText = pair ? L("이 Mac과 상대 Mac에서 모두 지우고, 이 모델의 계정 줄도 목록에서 빠져요. 나중에 다시 받을 수 있어요.",
                                         "Deletes it on this Mac and the other Mac and removes its entries from the account list. You can download it again later.")
                                     : L("디스크가 비워지고, 이 모델의 계정 줄도 목록에서 빠져요. 나중에 다시 받을 수 있어요.",
                                         "Frees the disk and removes its entries from the account list. You can download it again later.")
        alert.addButton(withTitle: L("지우기", "Delete"))
        alert.addButton(withTitle: L("취소", "Cancel"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let entries = app.localEntries.filter { MLXCluster.isMLX($0) && $0.model == repo }
        app.removeLocalEntries { MLXCluster.isMLX($0) && $0.model == repo }
        DispatchQueue.global(qos: .userInitiated).async {
            if MLXCluster.status(deep: false)?.here.running?.model == repo { LocalServer.stopAll() }
            let failure = MLXCluster.remove(repo, pair: pair)
            // Refused here (the other Mac lends this Mac for it, say): the files stay, so their entries come back.
            let kept = failure != nil && MLXCluster.status(deep: false)?.here.models.contains { $0.repo == repo } == true
            DispatchQueue.main.async {
                if let failure { self.message = failure }
                if kept { entries.filter { entry in !app.localEntries.contains { $0.id == entry.id } }.forEach(app.addLocalEntry) }
                self.refresh(deep: pair)
            }
        }
    }

    // Before unplugging: the reply under way ends, every local server stops, both Macs free their memory.
    func detach() {
        detaching = true
        DispatchQueue.global(qos: .userInitiated).async {
            LocalServer.stopAll()
            MLXCluster.stop()
            DispatchQueue.main.async {
                self.detaching = false
                self.detached = true
                self.refresh(deep: true)
            }
        }
    }

    // [Connect] / [Cancel] / unpair / the lent Mac's [Clean Up Now]: the helper, off the main thread.
    func pair() {
        pairFailure = nil
        DispatchQueue.global(qos: .userInitiated).async {
            let failure = MLXCluster.pair()
            DispatchQueue.main.async { self.pairFailure = failure; self.refresh(deep: false) }
        }
    }
    func cancelPair() { background { MLXCluster.cancelPair() } }
    func unpair() {
        let alert = NSAlert()
        alert.messageText = L("짝을 풀까요?", "Unpair?")
        alert.informativeText = L("두 Mac 모두 짝을 잊어요. 다시 쓰려면 두 Mac에서 [연결]을 눌러요.", "Both Macs forget the pairing. To use two Macs again, press Connect on both.")
        alert.addButton(withTitle: L("짝 풀기", "Unpair"))
        alert.addButton(withTitle: L("취소", "Cancel"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        background { MLXCluster.unpair() }
    }
    func releaseHere() { background { MLXCluster.releaseHere() } }
    private func background(_ work: @escaping () -> Void) {
        DispatchQueue.global(qos: .userInitiated).async { work(); DispatchQueue.main.async { self.refresh(deep: false) } }
    }

    // Off the main thread (the helper is a Python process); `done` gets why not, or nil.
    func saveLink(peer: String, myIP: String, peerIP: String, done: @escaping (String?) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let failure = MLXCluster.configure(peer: peer, myIP: myIP, peerIP: peerIP)
            DispatchQueue.main.async {
                if failure == nil { self.refresh(deep: true) }
                done(failure)
            }
        }
    }
}

// The models window's MLX tab: one line on MLX and the link (the cards are in Settings → Accounts), the models here,
// then the "to get" list with the search: the recommended list first, then Hugging Face's mlx-community.
struct MLXTab: View {
    @ObservedObject var store: MLXStore
    @ObservedObject var local: LocalModelStore
    @ObservedObject var model: AppModel

    private var here: MLXCluster.Facts? { store.status?.here }
    private var link: MLXCluster.Link? { store.status?.link }
    private var noMLX: Bool { here?.venvs.isEmpty != false }
    private var query: String { store.typed.trimmingCharacters(in: .whitespaces) }
    private func shown(_ text: String...) -> Bool { query.isEmpty || text.contains { $0.lowercased().contains(query.lowercased()) } }
    private var catalog: [MLXCluster.Entry] { MLXCluster.catalog }

    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            Text(statusLine).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            if store.updating != nil { ProgressView().controlSize(.small) }
            if store.status != nil && noMLX {
                Button(L("MLX 설치", "Install MLX")) { store.update() }.controlSize(.small).disabled(store.updating != nil)
                    .help(L("처음 설치는 1~3분 걸려요 (Python 패키지).", "The first install takes 1–3 minutes (Python packages)."))
            } else {
                Button(L("연결·업데이트는 설정 → 계정", "Link and update: Settings → Accounts")) { LocalModelsWindow.openAccounts() }
                    .buttonStyle(.link).font(.system(size: 10)).fixedSize()
            }
        }
        if let line = store.updating ?? store.updateResult { Text(line).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(2) }
        if let message = store.message {
            HStack(alignment: .top) {
                Text(message).font(.system(size: 11)).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button { store.message = nil } label: { Image(systemName: "xmark") }.buttonStyle(.plainHit).foregroundStyle(.secondary)
            }
        }
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                LocalBox(title: L("설치됨", "Installed"), detail: installedDetail) { installedRows }
                LocalBox(title: L("받을 목록", "To get"), detail: L("찾아서 넣은 모델", "Models you found and put here")) {
                    wantedRows
                    suggestions
                    search
                }
                LocalBox(title: L("그림 모델", "Picture models"), detail: L("채팅의 그림을 이 Mac이 그려요", "This Mac draws the chat's pictures")) { imageRows }
            }
        }
    }

    private var statusLine: String {
        guard store.status != nil else { return L("MLX 확인하는 중…", "Checking MLX…") }
        let version = here?.venvs.first.map { MLXCluster.versionName($0.name) } ?? L("MLX 없음", "MLX not installed")
        let stage = link?.stage ?? 0
        return version + L(" · 두 대: ", " · two Macs: ") + "\(stage) · " + MLXLinkPanel.stageNames[min(stage, 5)]
    }

    // MARK: Here

    private var complete: [MLXCluster.Model] { store.installed.filter(\.complete) }
    // The picture models below count too: they take the same disk.
    private var installedDetail: String {
        let count = complete.count + store.images.count, gb = complete.map(\.gb).reduce(0, +) + store.images.map(\.gb).reduce(0, +)
        guard count > 0 else { return "" }
        return L("\(count)개 · ", "\(count) · ") + String(format: "%.1fGB", gb) + (store.images.isEmpty ? "" : L(" (그림 모델 포함)", " (picture models included)"))
    }

    // How a repo on disk runs: its entry in the account list says, else the recommended list, else the "to get" list.
    private func plan(_ repo: String) -> (title: String, pair: Bool, pipeline: Bool, revision: String?) {
        let entry = catalog.first { $0.repo == repo }
        let wanted = local.wanted.first { $0.engine == .mlx && $0.name == repo }
        let account = model.localEntries.first { MLXCluster.isMLX($0) && $0.model == repo }
        let pair = account.map(MLXCluster.isPair) ?? entry?.pair ?? wanted?.pair ?? false
        let pipeline = account.map { $0.serverCommand?.contains("--pipeline") == true } ?? entry?.pipeline ?? wanted?.pipeline ?? true
        return (entry?.title ?? wanted?.title ?? LocalServer.title(for: repo), pair, pipeline, entry?.revision ?? wanted?.revision)
    }

    private func kind(_ pair: Bool, _ gb: Double?, measured: Bool? = nil) -> String {
        let size = gb.map { pair ? String(format: L(" · 약 %.1fGB · 대당 약 %.1fGB", " · about %.1f GB · about %.1f GB each"), $0, $0 / 2)
                                 : String(format: L(" · 약 %.1fGB", " · about %.1f GB"), $0) } ?? ""
        return (pair ? L("두 대", "Two Macs") + (measured == true || measured == nil ? "" : L(" · 실측 전", " · not measured yet")) : L("한 대", "One Mac")) + size
    }

    @ViewBuilder private var installedRows: some View {
        if store.status == nil {
            ProgressView().controlSize(.small).padding(10)
        } else if complete.isEmpty {
            LocalNote(text: noMLX ? L("MLX가 아직 없어요. 위의 [MLX 설치]를 먼저 눌러요.", "MLX is not installed yet. Press Install MLX above first.")
                                  : L("아직 없어요. 아래에서 찾아서 넣고 받아요.", "Nothing yet. Find a model below, put it here and get it."))
        }
        ForEach(complete, id: \.repo) { item in
            let p = plan(item.repo)
            let there = store.peerHas(item.repo), streams = p.pair && p.pipeline && there == false && store.peerStreams
            LocalRow(title: p.title, tag: p.pair ? "MLX ×2" : "MLX", detail: kind(p.pair, item.gb),
                     note: p.pair ? (there.map { $0 ? L("상대 Mac에도 있음", "Also on the other Mac")
                                                 : streams ? String(format: L("상대 Mac에 없음 · 켤 때 케이블로 보내요 (약 %.1fGB)", "Not on the other Mac · goes over the cable as it starts (about %.1f GB)"), item.gb / 2)
                                                 : L("상대 Mac에 없음 · [상대 Mac에 받기]", "Not on the other Mac · Get on Other Mac") } ?? "") : "",
                     warn: p.pair && there == false && !streams) {
                if here?.running?.model == item.repo {
                    Image(systemName: "circle.fill").font(.system(size: 7)).foregroundStyle(.green).help(L("지금 실행 중이에요", "Running now"))
                }
                actions(item.repo, title: p.title, pair: p.pair, pipeline: p.pipeline, revision: p.revision)
            }
        }
        // On the other Mac only: listed as a two-Mac model split by layers; this Mac's part comes over the cable.
        ForEach(store.peerOnly, id: \.repo) { item in
            let title = plan(item.repo).title
            LocalRow(title: title, tag: "MLX ×2", detail: kind(true, item.gb),
                     note: String(format: L("상대 Mac에만 있음 · 켤 때 케이블로 받아요 (약 %.1fGB)", "On the other Mac only · comes over the cable as it starts (about %.1f GB)"), item.gb / 2)) {
                if store.entryExists(item.repo, pair: true, app: model) {
                    Image(systemName: "checkmark").foregroundStyle(.green).help(L("계정 목록에 있어요. 켤 때 상대 Mac에서 받아요", "In the account list; it comes from the other Mac as it starts"))
                } else {
                    Button(L("목록에 추가", "Add to List")) { store.add(item.repo, title: title, pair: true, pipeline: true, app: model) }
                }
            }
        }
    }

    // MARK: To get

    // The list, a download stopped half way (it goes on from there) and downloads under way.
    private var wanted: [LocalWanted] {
        // A two-Mac line stays until the other Mac is known to have the files too.
        var list = local.wanted.filter { $0.engine == .mlx && !(store.has($0.name) && (!$0.pair || store.peerReady($0.name, pipeline: $0.pipeline) == true)) }
        for item in store.installed where !item.complete && !list.contains(where: { $0.name == item.repo }) {
            let p = plan(item.repo)
            list.append(LocalWanted(engine: .mlx, name: item.repo, title: p.title, gb: catalog.first { $0.repo == item.repo }?.sizeGB, pair: p.pair, pipeline: p.pipeline, revision: p.revision))
        }
        for repo in store.pulls.keys.sorted() where !list.contains(where: { $0.name == repo }) && !store.has(repo) {
            let p = plan(repo)
            list.append(LocalWanted(engine: .mlx, name: repo, title: p.title, gb: nil, pair: p.pair, pipeline: p.pipeline, revision: p.revision))
        }
        return list
    }

    @ViewBuilder private var wantedRows: some View {
        ForEach(wanted) { item in
            let entry = catalog.first { $0.repo == item.name }
            let partial = store.installed.contains { $0.repo == item.name && !$0.complete }
            LocalRow(title: item.title, tag: entry == nil ? nil : L("추천", "Pick"), detail: kind(item.pair, item.gb ?? entry?.sizeGB, measured: entry?.measured ?? (item.pair ? false : nil)),
                     note: [partial && store.pulls[item.name] == nil ? L("받다 멈춤 · [받기]로 이어 받아요", "Stopped half way · Get goes on") : "",
                            entry?.summary ?? (entry == nil ? item.name : "")].filter { !$0.isEmpty }.joined(separator: " · ")) {
                actions(item.name, title: item.title, pair: item.pair, pipeline: item.pipeline, revision: item.revision)
                if local.wanted.contains(where: { $0.id == item.id }) {
                    Button { local.unwant(item.id) } label: { Image(systemName: "xmark") }.buttonStyle(.plainHit).foregroundStyle(.secondary)
                        .help(L("목록에서 빼기 (받은 파일은 그대로)", "Take off the list (files stay)"))
                }
            }
        }
    }

    @ViewBuilder private var suggestions: some View {
        if store.status != nil && complete.isEmpty && wanted.isEmpty && query.isEmpty {
            LocalNote(text: L("처음이면 이런 모델부터 넣어 보세요.", "New here? Start with one of these."))
            ForEach(catalog.filter { !$0.pair }.prefix(3), id: \.repo) { entry in
                LocalRow(title: entry.title, tag: L("제안", "Suggested"), detail: kind(false, entry.sizeGB), note: entry.summary, dimmed: true) {
                    Button(L("넣기", "Add")) { store.want(entry.repo, title: entry.title, gb: entry.sizeGB, pair: false, pipeline: entry.pipeline ?? true, revision: entry.revision, exact: true) }
                }
            }
        }
    }

    @ViewBuilder private var search: some View {
        Divider().padding(.horizontal, 10).padding(.top, 4)
        HStack(spacing: 6) {
            TextField(L("찾아서 목록에 넣기 (Hugging Face 이름도 돼요)", "Find and put here (Hugging Face names work too)"), text: $store.typed)
                .textFieldStyle(.roundedBorder)
                .onSubmit { if MLXCluster.validRepo(query) { store.wantTyped(query) } }
            if store.searching || store.checkingName { ProgressView().controlSize(.small) }
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .help(L("추천 목록과 Hugging Face mlx-community에서 글을 쓰는 모델을 찾아요. 이름 그대로(예: mlx-community/Qwen3-8B-4bit) Enter를 누르면 넣어요.",
                "Searches the recommended list and Hugging Face's mlx-community for models that write text. A full name (e.g. mlx-community/Qwen3-8B-4bit) and Enter puts it here."))
        if !query.isEmpty { results }
    }

    @ViewBuilder private var results: some View {
        let listed = Set(local.wanted.filter { $0.engine == .mlx }.map(\.name))
        let picks = catalog.filter { shown($0.title, $0.repo) && !store.has($0.repo) && !listed.contains($0.repo) }.prefix(5)
        let others = store.found.filter { f in !catalog.contains { $0.repo == f.repo } && !store.has(f.repo) && !listed.contains(f.repo) }.prefix(8)
        ForEach(Array(picks), id: \.repo) { entry in
            LocalRow(title: entry.title, tag: L("추천", "Pick"), detail: kind(entry.pair, entry.sizeGB, measured: entry.measured)) {
                Button(L("넣기", "Add")) { store.want(entry.repo, title: entry.title, gb: entry.sizeGB, pair: entry.pair, pipeline: entry.pipeline ?? true, revision: entry.revision, exact: true) }
            }
        }
        ForEach(Array(others), id: \.repo) { found in
            let one = found.gb.map(store.fitsHere) ?? true
            LocalRow(title: LocalServer.title(for: found.repo), tag: "Hugging Face",
                     detail: (found.gb.map { String(format: L("약 %.1fGB → ", "about %.1f GB → "), $0) } ?? "") + (one ? L("한 대 제안", "one Mac") : L("두 대 제안", "two Macs"))
                        + " · " + L("받은 수 ", "downloads ") + "\(found.downloads)",
                     vision: found.vision) {
                addMenu(found.repo, gb: found.gb, one: one)
            }
        }
        if MLXCluster.validRepo(query) && !picks.contains(where: { $0.repo == query }) && !others.contains(where: { $0.repo == query }) && !store.has(query) && !listed.contains(query) {
            LocalRow(title: query, detail: L("이 이름 그대로 (Hugging Face에 있는지 확인하고 넣어요)", "This name as typed (checked on Hugging Face first)")) {
                Button(L("넣기", "Add")) { store.wantTyped(query) }.disabled(store.checkingName)
            }
        }
        if store.searchFailed { LocalNote(text: L("Hugging Face에 닿지 못했어요. 추천 목록과 이름 그대로 넣기는 돼요.", "Could not reach Hugging Face. The recommended list and full names still work."), warn: true) }
        if picks.isEmpty && others.isEmpty && !store.searching && !store.searchFailed && !MLXCluster.validRepo(query) {
            LocalNote(text: L("찾은 게 없어요. 다른 낱말이나 Hugging Face 이름(예: mlx-community/Qwen3-8B-4bit)으로 찾아요.", "Nothing found. Try other words or a Hugging Face name (e.g. mlx-community/Qwen3-8B-4bit)."))
        }
    }

    // MARK: Pictures

    // The recommended picture models and any other converted one, each with get (download, conversion, the original
    // removed) or delete. They draw for /draw, for a chat whose Illuminati model is one of them, and for the AIs as
    // Settings by AI orders (Illuminati's picture maker).
    @ViewBuilder private var imageRows: some View {
        let entries = ModelHub.catalog
        let others = store.images.filter { m in !entries.contains { $0.repo == m.repo } }
        ForEach(entries, id: \.repo) { entry in
            let have = store.images.first { $0.repo == entry.repo }
            LocalRow(title: entry.title, tag: L("그림", "Picture"),
                     detail: have.map { String(format: L("이 Mac · %.1fGB", "This Mac · %.1f GB"), $0.gb) }
                        ?? String(format: L("받기 약 %.0fGB → 변환 후 약 %.1fGB", "download about %.0f GB → about %.1f GB after conversion"), entry.downloadGB, entry.sizeGB),
                     note: have?.supported == false ? L("새 앱이 받은 형식이에요. 앱을 업데이트해 주세요.", "Converted by a newer app. Update the app.") : entry.summary,
                     warn: have?.supported == false) {
                imageActions(entry.repo, title: entry.title, have: have != nil, part: have.map { $0.supported && !$0.img2img } ?? false)
            }
        }
        ForEach(others, id: \.repo) { m in
            LocalRow(title: m.title, tag: L("그림", "Picture"), detail: String(format: L("이 Mac · %.1fGB", "This Mac · %.1f GB"), m.gb),
                     note: m.supported ? "" : L("새 앱이 받은 형식이에요. 앱을 업데이트해 주세요.", "Converted by a newer app. Update the app."), warn: !m.supported) {
                imageActions(m.repo, title: m.title, have: true, part: m.supported && !m.img2img)
            }
        }
        if !store.images.isEmpty {
            LocalNote(text: L("어느 채팅에서든 /draw 프롬프트로 바로 그리거나, Illuminati 모델 메뉴에서 그림 모델을 고르면 그 방 메시지를 그대로 그려요. AI가 그림을 부탁할 때 이 Mac의 순서는 AI별 설정의 Illuminati 그림 담당(끔·마지막·먼저)에서 정해요. 그리는 동안은 다른 로컬 모델이 내려가요.",
                              "Draw at once with /draw prompt in any chat, or pick a picture model in Illuminati's model menu and that chat's messages are drawn as written. When an AI asks for a picture, this Mac's place is Illuminati's picture maker in Settings by AI (Off, Last, First). Other local models leave memory while it draws."))
            if store.images.filter(\.supported).count > 1 {
                LocalNote(text: L("그림 모델이 여럿이면 [기본]이 그려요. 한 장만 다른 모델로: /draw … --model qwen. 메모리에는 한 번에 하나만 올라가고, 바꿀 때 내렸다 다시 올려요.",
                                  "With several picture models the [Default] one draws. Another one for one picture: /draw … --model qwen. Only one is in memory at a time; switching unloads it and loads the other."))
            }
        }
    }

    // `part`: converted before img2img, so "Get Photo Part" adds the encoder (its vae/ folder only, about 170 MB).
    @ViewBuilder private func imageActions(_ repo: String, title: String, have: Bool, part: Bool = false) -> some View {
        if let pull = store.imagePulls[repo] {
            VStack(alignment: .trailing, spacing: 2) {
                if let fraction = pull.fraction { ProgressView(value: fraction).frame(width: 90) } else { ProgressView().controlSize(.small) }
                Text((pull.step == "convert" ? L("변환 ", "Converting ") : L("받는 중 ", "Downloading ")) + (pull.fraction.map { "\(Int($0 * 100))%" } ?? ""))
                    .font(.system(size: 9)).foregroundStyle(.secondary).lineLimit(1).frame(maxWidth: 110)
            }
            Button { store.imagePulls[repo]?.cancellation.cancel() } label: { Image(systemName: "xmark.circle") }.buttonStyle(.plainHit).foregroundStyle(.secondary)
                .help(L("받기 취소", "Cancel download"))
        } else if have {
            // ● the default picture model, when there are two or more: /draw and the AIs' blocks use it unless they name another.
            let runnable = store.images.filter(\.supported)
            if runnable.count > 1, runnable.contains(where: { $0.repo == repo }) {
                if ImageEngine.chosen?.repo == repo {
                    Label(L("기본", "Default"), systemImage: "largecircle.fill.circle").font(.system(size: 10)).foregroundStyle(.green)
                        .help(L("그냥 /draw 하거나 AI가 그림을 부탁할 때 이 모델이 그려요. 한 장만 다른 모델: --model", "Draws for /draw and the AIs' pictures. Another model for one picture: --model"))
                } else {
                    Button(L("기본으로", "Make Default")) { ImageEngine.preferred = repo; store.objectWillChange.send() }
                        .help(L("그냥 /draw 하거나 AI가 그림을 부탁할 때 이 모델로 그려요", "Use this model for /draw and the AIs' pictures"))
                }
            }
            if part {
                Button(L("사진 부품 받기", "Get Photo Part")) { store.pullImage(repo, title: title) }
                    .disabled(noMLX)
                    .help(L("사진에서 다시 그리기(/draw에 사진 첨부, --from)에 필요한 부품만 받아요 (약 170MB)",
                            "Downloads only the part that redraws a photo (/draw with a photo, --from), about 170 MB"))
            }
            Button { store.deleteImage(repo, title: title) } label: { Image(systemName: "trash") }
                .buttonStyle(.plainHit).foregroundStyle(.secondary).help(L("모델 파일 지우기", "Delete model files"))
        } else {
            Button(L("받기", "Get")) { store.pullImage(repo, title: title) }
                .disabled(noMLX)
                .help(noMLX ? L("MLX를 먼저 설치해 주세요", "Install MLX first")
                      : L("원본을 받아 이 Mac에서 4-bit로 바꾸고, 원본은 지워요", "Downloads the original, converts it to 4-bit on this Mac and removes the original"))
        }
    }

    // [Add] takes the suggested way; its menu offers the other ones.
    private func addMenu(_ repo: String, gb: Double?, one: Bool) -> some View {
        let title = LocalServer.title(for: repo)
        return Menu {
            Button(L("한 대로", "One Mac")) { store.want(repo, title: title, gb: gb, pair: false, pipeline: false) }
            Button(L("두 대로 (레이어 분할)", "Two Macs (by layers)")) { store.want(repo, title: title, gb: gb, pair: true, pipeline: true) }
            Button(L("두 대로 (텐서 분할)", "Two Macs (by tensors)")) { store.want(repo, title: title, gb: gb, pair: true, pipeline: false) }
        } label: { Text(L("넣기", "Add")) } primaryAction: {
            store.want(repo, title: title, gb: gb, pair: !one, pipeline: true, suggested: true)
        }
        .fixedSize()
    }

    @ViewBuilder private func actions(_ repo: String, title: String, pair: Bool, pipeline: Bool, revision: String?) -> some View {
        if let pull = store.pulls[repo] {
            VStack(alignment: .trailing, spacing: 2) {
                if let fraction = pull.fraction { ProgressView(value: fraction).frame(width: 90) } else { ProgressView().controlSize(.small) }
                Text((pull.peer ? L("상대 Mac ", "Other Mac ") : pair ? L("이 Mac ", "This Mac ") : "") + (pull.fraction.map { "\(Int($0 * 100))%" } ?? L("시작하는 중", "Starting")))
                    .font(.system(size: 9)).foregroundStyle(.secondary).lineLimit(1).frame(maxWidth: 110)
            }
            Button { store.cancel(repo) } label: { Image(systemName: "xmark.circle") }.buttonStyle(.plainHit).foregroundStyle(.secondary)
                .help(L("받기 취소", "Cancel download"))
        } else if store.has(repo) && (!pair || store.peerReady(repo, pipeline: pipeline) != false) {
            if store.entryExists(repo, pair: pair, app: model) {
                Image(systemName: "checkmark").foregroundStyle(.green).help(L("받아서 계정 목록에 있어요", "Downloaded and in the account list"))
            } else {
                Button(L("목록에 추가", "Add to List")) { store.add(repo, title: title, pair: pair, pipeline: pipeline, app: model) }
            }
            if pair && store.peerHas(repo) == false {
                // It runs as it is (over the cable); a copy there only makes the start quicker.
                Button(L("상대 Mac에도 받기", "Also on Other Mac")) { store.pull(repo, title: title, pair: pair, pipeline: pipeline, revision: revision, app: model) }
                    .disabled(noMLX)
                    .help(L("지금도 켤 때 케이블로 보내서 돌아가요. 상대 Mac에도 받으면 켜는 게 조금 빨라져요.",
                            "It already runs, sending its part over the cable as it starts. A copy on the other Mac only makes starting a little quicker."))
            }
            Button { store.delete(repo, pair: pair, app: model) } label: { Image(systemName: "trash") }
                .buttonStyle(.plainHit).foregroundStyle(.secondary).help(L("모델 파일 지우기", "Delete model files"))
        } else {
            Button(store.has(repo) ? L("상대 Mac에 받기", "Get on Other Mac") : L("받기", "Get")) {
                store.pull(repo, title: title, pair: pair, pipeline: pipeline, revision: revision, app: model)
            }
            .disabled(noMLX)
            .help(noMLX ? L("MLX를 먼저 설치해 주세요", "Install MLX first")
                  : pair ? L("이 Mac과 상대 Mac에 모두 받아요", "Downloads on this Mac and the other Mac") : L("이 Mac에 받아요", "Downloads on this Mac"))
            // Here (whole, waiting for the other Mac) or half downloaded: its files can go.
            if store.installed.contains(where: { $0.repo == repo }) {
                Button { store.delete(repo, pair: pair, app: model) } label: { Image(systemName: "trash") }
                    .buttonStyle(.plainHit).foregroundStyle(.secondary).help(L("모델 파일 지우기", "Delete model files"))
            }
        }
    }
}

// Settings → Accounts' MLX card: MLX itself (install, update), the link to the other Mac (how far it goes, 0–5, and
// why not further), both Macs' memory, what runs, unplugging safely and the last reply's speed.
struct MLXLinkPanel: View {
    @ObservedObject var store: MLXStore

    private var here: MLXCluster.Facts? { store.status?.here }
    private var link: MLXCluster.Link? { store.status?.link }

    static let stageNames = [L("케이블 없음", "No cable"), L("케이블 연결됨", "Cable in"), L("상대 Mac 찾음", "Other Mac found"),
                             L("상대 앱 응답 OK", "Other app answers"), L("두 대 준비됨", "Two Macs ready"), L("두 대 실행 중", "Two Macs running")]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            mlxRow
            Divider()
            linkCard
        }
        .controlSize(.small)
        .sheet(isPresented: $store.editingLink) { MLXLinkEditor(store: store, draft: MLXLinkDraft()) }
    }

    // MLX itself: the version on this Mac (and the other Mac's after a full check), install or update.
    private var mlxRow: some View {
        let version = here?.venvs.first.map { MLXCluster.versionName($0.name) }
        let peer = link?.remote.map { $0.venvs.first.map { L("상대 Mac ", "Other Mac ") + MLXCluster.versionName($0.name) } ?? L("상대 Mac에 MLX 없음", "No MLX on the other Mac") }
        let detail = [peer, store.updating ?? store.updateResult].compactMap { $0 }.joined(separator: " · ")
        return HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(store.status == nil ? L("확인하는 중…", "Checking…") : version ?? L("MLX 없음", "MLX not installed")).font(.system(size: 12, weight: .medium)).lineLimit(1)
                if !detail.isEmpty { Text(detail).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(2) }
                if store.status != nil && version == nil {
                    Text(L("처음 설치는 1~3분 걸려요 (Python 패키지). 업데이트는 케이블 없이도 돼요.", "The first install takes 1–3 minutes (Python packages). Updating needs no cable."))
                        .font(.system(size: 10)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 6)
            if store.updating != nil { ProgressView().controlSize(.small) }
            Button(version == nil ? L("MLX 설치", "Install MLX") : L("업데이트", "Update")) { store.update() }
                .disabled(store.updating != nil || store.status == nil)
                .help(L("PyPI의 최신 mlx·mlx-lm을 새 venv에 받고 자가 시험을 통과하면 바꿔요. 상대 Mac에 닿으면 같이 해요.",
                        "Gets the newest mlx and mlx-lm from PyPI into a new venv and switches after a self test; the other Mac too when it can be reached."))
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
    }

    private var linkCard: some View {
        let stage = link?.stage ?? 0
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                ForEach(1..<6) { i in
                    Capsule().fill(i <= stage ? (i == 5 ? Color.green : Color.accentColor) : Color.secondary.opacity(0.25)).frame(height: 4)
                        .help(Self.stageNames[i])
                }
            }
            HStack(spacing: 4) {
                Text("\(stage) · " + Self.stageNames[min(stage, 5)]).font(.system(size: 12, weight: .medium)).lineLimit(1)
                if let rtt = link?.rttMs { Text(String(format: "· %.2f ms", rtt)).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1) }
                if store.checking { ProgressView().controlSize(.mini) }
                Spacer(minLength: 4)
                linkButtons
            }
            if let why = link?.why {
                Text(why + (link?.pairing.map { String(format: L(" · %d:%02d 남음", " · %d:%02d left"), Int($0) / 60, Int($0) % 60) } ?? ""))
                    .font(.system(size: 10)).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            if let failure = store.pairFailure { Text(failure).font(.system(size: 10)).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) }
            pairLines
            if let memory = here?.memory { small(L("이 Mac", "This Mac") + memoryLine(memory)) }
            if let memory = link?.remote?.memory { small(L("상대 Mac", "Other Mac") + memoryLine(memory)) }
            if let busy = here?.busy {
                VStack(alignment: .leading, spacing: 3) {
                    Text(L("\(busy.by ?? "다른 Mac")이(가) 이 Mac을 두 대 모드로 쓰는 중이에요. 이 Mac의 MLX 모델은 그동안 켜지지 않아요.",
                           "\(busy.by ?? "The other Mac") is using this Mac in two-Mac mode; this Mac's MLX models do not start meanwhile.")
                         + (busy.beatS.map { String(format: L(" 신호 %.0f초 전 · 10초 끊기면 이 Mac이 스스로 정리해요.", " Last signal %.0f s ago; after 10 s without one this Mac cleans up by itself."), $0) } ?? ""))
                        .font(.system(size: 10)).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                    Button(L("지금 정리", "Clean Up Now")) { store.releaseHere() }
                        .help(L("상대 Mac이 이 Mac에서 켠 rank를 끄고 메모리를 비워요.", "Ends the rank the other Mac started here and frees its memory."))
                }
            }
            if let running = here?.running {
                HStack {
                    Text(L("실행 중: ", "Running: ") + LocalServer.title(for: running.model) + (running.pair ? L(" (두 대)", " (two Macs)") : ""))
                        .font(.system(size: 11)).lineLimit(2)
                    Spacer()
                    if store.detaching { ProgressView().controlSize(.small) }
                    Button(running.pair ? L("분리 준비", "Prepare to Unplug") : L("끄기", "Stop")) { store.detach() }
                        .disabled(store.detaching)
                        .help(L("답을 끝내고 두 Mac의 서버를 모두 꺼서 메모리를 비워요.", "Ends the reply and stops the server on both Macs, freeing their memory."))
                }
            } else if store.detached {
                Label(L("분리해도 돼요. 두 Mac의 메모리를 비웠어요.", "Safe to unplug. Both Macs' memory is free."), systemImage: "checkmark.circle.fill")
                    .font(.system(size: 11)).foregroundStyle(.green)
            }
            if let speed = store.speed {
                small(String(format: L("마지막 답 (%@): %.1f tok/s · 첫 토큰 %.1f초 · %d token", "Last reply (%@): %.1f tok/s · first token %.1f s · %d tokens"),
                             LocalServer.title(for: speed.model), speed.perSecond, speed.firstToken, speed.tokens))
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
    }

    private func small(_ text: String) -> some View {
        Text(text).font(.system(size: 10)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    // Not paired: [Connect] (or [Cancel] while it waits for the other Mac). Paired, or set up over ssh: [Check] and a
    // menu with unpairing and the ssh settings.
    @ViewBuilder private var linkButtons: some View {
        // A key the other Mac no longer has (it unpaired) also needs [Connect]: pairing again replaces it.
        if link?.mode == "pair" && (link?.paired != true || link?.badSig == true || link?.pairing != nil) {
            if link?.pairing != nil {
                Button(L("취소", "Cancel")) { store.cancelPair() }
            } else {
                Button(L("연결", "Connect")) { store.pair() }
                    .help(L("두 Mac에서 2분 안에 누르면 케이블로 서로 찾아 짝을 맺어요. 처음 한 번만 하면 돼요.",
                            "Press it on both Macs within 2 minutes: they find each other over the cable and pair. Only once."))
            }
        } else {
            Button(L("다시 확인", "Check")) { store.refresh(deep: true) }.disabled(store.checking)
        }
        Menu {
            if link?.paired == true { Button(L("짝 풀기…", "Unpair…")) { store.unpair() } }
            Button(L("ssh로 직접 설정 (고급)…", "Set Up over ssh (Advanced)…")) { store.editingLink = true }
        } label: { Image(systemName: "ellipsis") }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
    }

    // The pair: who, both cable addresses, the code both screens show for the first ten minutes, the last events.
    @ViewBuilder private var pairLines: some View {
        if let link, link.mode == "pair", link.paired == true, let peer = link.peer {
            let fresh = (link.pairedSince ?? 0) > Date().timeIntervalSince1970 - 600
            if fresh, let code = link.code {
                Label(L("짝 맺음: \(peer) · 코드 \(code) — 두 Mac 화면의 숫자가 같으면 정상이에요", "Paired: \(peer) · code \(code) — the same number on both Macs means all is well"),
                      systemImage: "checkmark.circle.fill").font(.system(size: 10)).foregroundStyle(.green).fixedSize(horizontal: false, vertical: true)
            } else {
                small(L("짝: ", "Pair: ") + peer + ((link.myIp != nil && link.peerIp != nil) ? " · \(link.myIp!) ↔ \(link.peerIp!)" : ""))
            }
        } else if let link, link.mode == "pair", link.paired != true, let found = link.found, !found.isEmpty {
            small(L("케이블 건너편: ", "Across the cable: ") + found)
        }
        if let log = link?.log, !log.isEmpty, link?.mode == "pair" {
            Text(L("기록  ", "Log  ") + log.joined(separator: " · ")).font(.system(size: 9)).foregroundStyle(.tertiary).lineLimit(3)
        }
    }

    private func memoryLine(_ m: MLXCluster.Memory) -> String {
        String(format: L(": 쓸 수 있는 메모리 %.1f / %.0fGB · GPU 한도 약 %.1fGB", ": %.1f of %.0f GB memory free · GPU limit about %.1f GB"),
               m.availableGb, m.totalGb, m.gpuLimitGb) + (m.swapUsedGb > 0.5 ? String(format: L(" · swap %.1fGB", " · swap %.1f GB"), m.swapUsedGb) : "")
    }
}

// The two-Mac settings, and what to do once on both Macs before the first two-Mac run.
final class MLXLinkDraft: ObservableObject {
    @Published var peer: String
    @Published var myIP: String
    @Published var peerIP: String
    @Published var failure: String?
    @Published var saving = false
    init() { (peer, myIP, peerIP) = MLXCluster.settings() }
}

struct MLXLinkEditor: View {
    @ObservedObject var store: MLXStore
    @ObservedObject var draft: MLXLinkDraft

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L("ssh로 두 대 설정 (고급)", "Two Macs over ssh (Advanced)")).font(.headline)
            Text(L("보통은 필요 없어요: 두 Mac에서 [연결]을 누르면 케이블로 알아서 이어져요. 이름을 저장하면 ssh 방식을 쓰고, 비우고 저장하면 [연결] 방식으로 돌아가요.",
                   "Usually not needed: pressing Connect on both Macs links them over the cable. Saving a name uses ssh instead; saving it empty goes back to Connect."))
                .font(.system(size: 10)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            field(L("상대 Mac의 ssh 이름 (Tailscale 이름, 예: younghuns-macbook-pro 또는 user@이름)", "The other Mac's ssh name (its Tailscale name, e.g. my-macbook or user@name)")) {
                TextField("younghuns-macbook-pro", text: $draft.peer).textFieldStyle(.roundedBorder)
            }
            HStack {
                field(L("이 Mac의 Thunderbolt IP", "This Mac's Thunderbolt IP")) { TextField("10.77.0.1", text: $draft.myIP).textFieldStyle(.roundedBorder) }
                field(L("상대 Mac의 Thunderbolt IP", "The other Mac's Thunderbolt IP")) { TextField("10.77.0.2", text: $draft.peerIP).textFieldStyle(.roundedBorder) }
            }
            Text(L("""
                처음 한 번 (두 Mac 모두):
                1. 시스템 설정 → 일반 → 공유 → 원격 로그인 켜기
                2. 시스템 설정 → 네트워크 → Thunderbolt Bridge → 세부사항 → TCP/IP → IPv4 구성 "수동": 위 IP, 서브넷 255.255.255.0, 라우터 비움
                3. 이 Mac의 터미널: ssh-keygen -t ed25519 (이미 있으면 건너뜀) 후 ssh-copy-id <상대 Mac 이름>
                4. 상대 Mac에도 이 앱을 설치하고 [MLX 설치], 두 대 모델은 [받기]가 양쪽에 받아요
                두 대 모드는 이 Mac이 HTTP를 열고(127.0.0.1만), 계산은 케이블로, 켜고 끄기는 ssh(Tailscale)로 해요. 상대 Mac은 덮개를 연 채 전원에 연결해 두세요(덮개를 닫으면 잠들어 끊겨요).
                """, """
                Once, on both Macs:
                1. System Settings → General → Sharing → turn on Remote Login
                2. System Settings → Network → Thunderbolt Bridge → Details → TCP/IP → Configure IPv4 "Manually": the IPs above, subnet 255.255.255.0, no router
                3. In this Mac's Terminal: ssh-keygen -t ed25519 (skip if you have a key), then ssh-copy-id <other Mac's name>
                4. Install this app on the other Mac too and press Install MLX; Get on a two-Mac model downloads on both
                In two-Mac mode this Mac opens HTTP (127.0.0.1 only), the work goes over the cable and starting and stopping over ssh (Tailscale). Keep the other Mac's lid open and on power (a closed lid sleeps and drops the link).
                """))
                .font(.system(size: 10)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            if let failure = draft.failure { Text(failure).font(.system(size: 11)).foregroundStyle(.orange) }
            HStack {
                Spacer()
                Button(L("취소", "Cancel")) { store.editingLink = false }.keyboardShortcut(.cancelAction)
                Button(L("저장", "Save")) {
                    draft.saving = true
                    store.saveLink(peer: draft.peer, myIP: draft.myIP, peerIP: draft.peerIP) { failure in
                        draft.saving = false
                        draft.failure = failure
                        if failure == nil { store.editingLink = false }
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(draft.saving)
            }
        }
        .padding(16)
        .frame(width: 460)
    }

    private func field<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
            content()
        }
    }
}
