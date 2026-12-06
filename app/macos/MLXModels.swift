import Cocoa
import SwiftUI
import AIAccounts
import AILocalization
import AIRuntime

// The MLX part of the models window (MLXCluster.swift): MLX itself (install, update on both Macs), the link to the
// other Mac (stages 0–5, [Connect] on both Macs, ping, memory of both, "prepare to unplug"), and MLX models for one Mac
// or two with install, delete and progress. A model joins the account list when it is installed; asking it starts the
// helper's server. The ssh settings stay behind the ⋯ menu for those who set them up before.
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
    @Published var typed = ""
    @Published var speed: LocalServer.Speed?
    @Published var pairFailure: String?
    private var timer: Timer?
    private var lastDeep = Date.distantPast
    private var reading = false
    private var matched = false              // the MLX of both Macs was matched once this session

    // While the window is open: the cable and a ping every 3 s, the other Mac every 20 s while a cable is in.
    func start() {
        refresh(deep: true)
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] timer in
            guard let self else { return timer.invalidate() }
            guard LocalModelsWindow.shared.isVisible else { timer.invalidate(); self.timer = nil; return }
            self.refresh(deep: self.status?.link.cable == true && Date().timeIntervalSince(self.lastDeep) > 20)
        }
    }

    func refresh(deep: Bool) {
        guard !reading else { return }
        reading = true
        if deep { checking = true; lastDeep = Date() }
        DispatchQueue.global(qos: .userInitiated).async {
            let fresh = MLXCluster.status(deep: deep, after: self.status)
            DispatchQueue.main.async {
                self.reading = false
                self.checking = false
                self.speed = LocalServer.lastSpeed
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
                if failure == nil { self.add(repo, title: title, pair: pair, pipeline: pipeline, app: app) }
                self.refresh(deep: pair)
            }
        }
    }
    func cancel(_ repo: String) { pulls[repo]?.cancellation.cancel() }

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

struct MLXSection: View {
    @ObservedObject var store: MLXStore
    @ObservedObject var model: AppModel
    let filter: String

    private var here: MLXCluster.Facts? { store.status?.here }
    private var link: MLXCluster.Link? { store.status?.link }
    private func shown(_ text: String...) -> Bool { filter.isEmpty || text.contains { $0.lowercased().contains(filter) } }

    var body: some View {
        header(L("MLX · 한 대, 또는 Thunderbolt로 두 대", "MLX · one Mac, or two over Thunderbolt"))
        mlxRow
        linkCard
        let catalog = MLXCluster.catalog
        ForEach(catalog.filter { shown($0.title, $0.repo) }, id: \.repo) { entry in entryRow(entry) }
        ForEach(store.installed.filter { model in !catalog.contains { $0.repo == model.repo } && shown(model.repo) }, id: \.repo) { item in
            otherRow(item)
        }
        typedRow
    }

    private func header(_ title: String) -> some View {
        Text(title).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
            .padding(.horizontal, 10).padding(.top, 10).padding(.bottom, 4)
    }

    // MLX itself: the version on this Mac (and the other Mac's after a full check), install or update.
    private var mlxRow: some View {
        let version = here?.venvs.first.map { MLXCluster.versionName($0.name) }
        let peer = link?.remote.map { $0.venvs.first.map { L("상대 Mac ", "Other Mac ") + MLXCluster.versionName($0.name) } ?? L("상대 Mac에 MLX 없음", "No MLX on the other Mac") }
        return row(title: version ?? L("MLX 없음", "MLX not installed"),
                   detail: [peer, store.updating ?? store.updateResult].compactMap { $0 }.joined(separator: " · "),
                   note: version == nil ? L("처음 설치는 1~3분 걸려요 (Python 패키지). 업데이트는 케이블 없이도 돼요.", "The first install takes 1–3 minutes (Python packages). Updating needs no cable.") : "") {
            if store.updating != nil { ProgressView().controlSize(.small) }
            Button(version == nil ? L("MLX 설치", "Install MLX") : L("MLX 업데이트", "Update MLX")) { store.update() }
                .disabled(store.updating != nil)
                .help(L("PyPI의 최신 mlx·mlx-lm을 새 venv에 받고 자가 시험을 통과하면 바꿔요. 상대 Mac에 닿으면 같이 해요.",
                        "Gets the newest mlx and mlx-lm from PyPI into a new venv and switches after a self test; the other Mac too when it can be reached."))
        }
    }

    private static let stageNames = [L("케이블 없음", "No cable"), L("케이블 연결됨", "Cable in"), L("상대 Mac 찾음", "Other Mac found"),
                                     L("상대 앱 응답 OK", "Other app answers"), L("두 대 준비됨", "Two Macs ready"), L("두 대 실행 중", "Two Macs running")]

    // The link to the other Mac: how far it goes (0–5), why not further, both Macs' memory, and unplugging safely.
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
                Text("\(stage) · " + Self.stageNames[min(stage, 5)]).font(.system(size: 12, weight: .medium))
                if let rtt = link?.rttMs { Text(String(format: "· %.2f ms", rtt)).font(.system(size: 11)).foregroundStyle(.secondary) }
                if store.checking { ProgressView().controlSize(.mini) }
                Spacer()
                linkButtons
            }
            if let why = link?.why {
                Text(why + (link?.pairing.map { String(format: L(" · %d:%02d 남음", " · %d:%02d left"), Int($0) / 60, Int($0) % 60) } ?? ""))
                    .font(.system(size: 10)).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            if let failure = store.pairFailure { Text(failure).font(.system(size: 10)).foregroundStyle(.orange) }
            pairLines
            if let memory = here?.memory { Text(L("이 Mac", "This Mac") + memoryLine(memory)).font(.system(size: 10)).foregroundStyle(.secondary) }
            if let memory = link?.remote?.memory { Text(L("상대 Mac", "Other Mac") + memoryLine(memory)).font(.system(size: 10)).foregroundStyle(.secondary) }
            if let busy = here?.busy {
                HStack(alignment: .top) {
                    Text(L("\(busy.by ?? "다른 Mac")이(가) 이 Mac을 두 대 모드로 쓰는 중이에요. 이 Mac의 MLX 모델은 그동안 켜지지 않아요.",
                           "\(busy.by ?? "The other Mac") is using this Mac in two-Mac mode; this Mac's MLX models do not start meanwhile.")
                         + (busy.beatS.map { String(format: L(" 신호 %.0f초 전 · 10초 끊기면 이 Mac이 스스로 정리해요.", " Last signal %.0f s ago; after 10 s without one this Mac cleans up by itself."), $0) } ?? ""))
                        .font(.system(size: 10)).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button(L("지금 정리", "Clean Up Now")) { store.releaseHere() }
                        .help(L("상대 Mac이 이 Mac에서 켠 rank를 끄고 메모리를 비워요.", "Ends the rank the other Mac started here and frees its memory."))
                }
            }
            if let running = here?.running {
                HStack {
                    Text(L("실행 중: ", "Running: ") + LocalServer.title(for: running.model) + (running.pair ? L(" (두 대)", " (two Macs)") : ""))
                        .font(.system(size: 11))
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
                Text(String(format: L("마지막 답 (%@): %.1f tok/s · 첫 토큰 %.1f초 · %d token", "Last reply (%@): %.1f tok/s · first token %.1f s · %d tokens"),
                            LocalServer.title(for: speed.model), speed.perSecond, speed.firstToken, speed.tokens))
                    .font(.system(size: 10)).foregroundStyle(.secondary)
            }
        }
        .controlSize(.small)
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.08)))
        .padding(.horizontal, 10).padding(.vertical, 4)
        .sheet(isPresented: $store.editingLink) { MLXLinkEditor(store: store, draft: MLXLinkDraft()) }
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
                      systemImage: "checkmark.circle.fill").font(.system(size: 10)).foregroundStyle(.green)
            } else {
                Text(L("짝: ", "Pair: ") + peer + ((link.myIp != nil && link.peerIp != nil) ? " · \(link.myIp!) ↔ \(link.peerIp!)" : ""))
                    .font(.system(size: 10)).foregroundStyle(.secondary)
            }
        } else if let link, link.mode == "pair", link.paired != true, let found = link.found, !found.isEmpty {
            Text(L("케이블 건너편: ", "Across the cable: ") + found).font(.system(size: 10)).foregroundStyle(.secondary)
        }
        if let log = link?.log, !log.isEmpty, link?.mode == "pair" {
            Text(L("기록  ", "Log  ") + log.joined(separator: " · ")).font(.system(size: 9)).foregroundStyle(.tertiary).lineLimit(2)
        }
    }

    private func memoryLine(_ m: MLXCluster.Memory) -> String {
        String(format: L(": 쓸 수 있는 메모리 %.1f / %.0fGB · GPU 한도 약 %.1fGB", ": %.1f of %.0f GB memory free · GPU limit about %.1f GB"),
               m.availableGb, m.totalGb, m.gpuLimitGb) + (m.swapUsedGb > 0.5 ? String(format: L(" · swap %.1fGB", " · swap %.1f GB"), m.swapUsedGb) : "")
    }

    private func entryRow(_ entry: MLXCluster.Entry) -> some View {
        let size = entry.pair ? String(format: L(" · 약 %.1fGB · 대당 약 %.1fGB", " · about %.1f GB · about %.1f GB each"), entry.sizeGB, entry.sizeGB / 2)
                              : String(format: L(" · 약 %.1fGB", " · about %.1f GB"), entry.sizeGB)
        let kind = entry.pair ? L("두 대", "Two Macs") + (entry.measured == true ? "" : L(" · 실측 전", " · not measured yet")) : L("한 대", "One Mac")
        return row(title: entry.title, detail: kind + size, note: entry.summary) {
            actions(entry.repo, title: entry.title, pair: entry.pair, pipeline: entry.pipeline ?? true, revision: entry.revision)
        }
    }

    // A model in the cache that is not in the list (typed in earlier, or another tool's): one Mac.
    private func otherRow(_ item: MLXCluster.Model) -> some View {
        row(title: LocalServer.title(for: item.repo), detail: item.repo + String(format: L(" · %.1fGB · 한 대", " · %.1f GB · one Mac"), item.gb), note: "") {
            actions(item.repo, title: LocalServer.title(for: item.repo), pair: false, pipeline: false, revision: nil)
        }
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
        } else if store.has(repo) && (!pair || store.peerHas(repo) != false) {
            if store.entryExists(repo, pair: pair, app: model) {
                Image(systemName: "checkmark").foregroundStyle(.green).help(L("받아서 계정 목록에 있어요", "Downloaded and in the account list"))
            } else {
                Button(L("목록에 추가", "Add to List")) { store.add(repo, title: title, pair: pair, pipeline: pipeline, app: model) }
            }
            Button { store.delete(repo, pair: pair, app: model) } label: { Image(systemName: "trash") }
                .buttonStyle(.plainHit).foregroundStyle(.secondary).help(L("모델 파일 지우기", "Delete model files"))
        } else {
            Button(store.has(repo) ? L("상대 Mac에 받기", "Get on Other Mac") : L("받기", "Get")) {
                store.pull(repo, title: title, pair: pair, pipeline: pipeline, revision: revision, app: model)
            }
            .disabled(here?.venvs.isEmpty != false)
            .help(here?.venvs.isEmpty != false ? L("MLX를 먼저 설치해 주세요", "Install MLX first")
                  : pair ? L("이 Mac과 상대 Mac에 모두 받아요", "Downloads on this Mac and the other Mac") : L("이 Mac에 받아요", "Downloads on this Mac"))
        }
    }

    // Any MLX model on Hugging Face by its name.
    private var typedRow: some View {
        let repo = store.typed.trimmingCharacters(in: .whitespaces)
        return HStack(spacing: 6) {
            TextField(L("Hugging Face 이름으로 받기 (예: mlx-community/Qwen3-8B-4bit)", "Get by Hugging Face name (e.g. mlx-community/Qwen3-8B-4bit)"), text: $store.typed)
                .textFieldStyle(.roundedBorder)
            Menu(L("받기", "Get")) {
                Button(L("한 대로", "One Mac")) { store.pull(repo, title: LocalServer.title(for: repo), pair: false, pipeline: false, revision: nil, app: model) }
                Button(L("두 대로 (레이어 분할)", "Two Macs (by layers)")) { store.pull(repo, title: LocalServer.title(for: repo), pair: true, pipeline: true, revision: nil, app: model) }
                Button(L("두 대로 (텐서 분할)", "Two Macs (by tensors)")) { store.pull(repo, title: LocalServer.title(for: repo), pair: true, pipeline: false, revision: nil, app: model) }
            }
            .fixedSize()
            .disabled(!repo.contains("/") || here?.venvs.isEmpty != false)
        }
        .controlSize(.small)
        .padding(.horizontal, 10).padding(.vertical, 5)
    }

    private func row<Trailing: View>(title: String, detail: String, note: String, @ViewBuilder trailing: () -> Trailing) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 12, weight: .medium)).lineLimit(1)
                if !detail.isEmpty { Text(detail).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(2) }
                if !note.isEmpty { Text(note).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(3) }
            }
            Spacer(minLength: 6)
            trailing()
        }
        .controlSize(.small)
        .padding(.horizontal, 10).padding(.vertical, 5)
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
