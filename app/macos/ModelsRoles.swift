import SwiftUI
import AppKit
import AIAccounts
import AIEye
import AILocalization
import AIModels
import AIRuntime

// The models window's Roles tab: which model each feature uses (AIModels roles; chat routing and Eye's step model also
// take cloud models), every model on this Mac in one list with what uses it, and the clean-up list. The list is AIModels' scan of the engines' files (ModelSources), so a
// model added or removed outside the app shows as it is the next time the window looks.
final class ModelListStore: ObservableObject {
    static let shared = ModelListStore()
    @Published var records: [ModelRecord] = []
    @Published var scanning = false
    @Published var message: String?
    @Published var busy: String?               // a model id being deleted, got or checked
    @Published var progress = ""
    @Published var showUnused = false
    private var token: DebateCancellation?

    func refresh() {
        guard !scanning else { return }
        scanning = true
        DispatchQueue.global(qos: .userInitiated).async {
            let list = ModelStore.scan()
            DispatchQueue.main.async { self.records = list; self.scanning = false }
        }
    }

    func pick(_ role: ModelRole, _ record: ModelRecord?) {
        switch role {
        case .eyePointer: if let record { EyeEngine.model = record.name }
        case .imageDraw: ImageEngine.preferred = record?.name
        case .imageEdit: ImageEngine.preferredEdit = record?.name
        default: ModelStore.set(role, to: record?.id)
        }
        objectWillChange.send()
    }
    func picked(_ role: ModelRole) -> String? {
        switch role {
        case .eyePointer: return ModelRecord.id(.eye, EyeEngine.model)
        case .imageDraw: return (ImageEngine.preferred ?? ImageEngine.chosen?.repo).map { ModelRecord.id(.image, $0) }
        default: return ModelStore.model(for: role)
        }
    }

    // Deleting: a model a role or an account uses asks first; a role gets the model picked instead, accounts lose their
    // entries (as the Ollama tab's delete did). Shared files go with the engine's own command (`hf cache rm`, Ollama).
    func confirmDelete(_ record: ModelRecord, model: AppModel) {
        guard record.removable, busy == nil else { return }
        let users = ModelStore.usedBy(record, accounts: ModelListStore.entries(model))
        let roles = ModelRole.all.filter { picked($0) == record.id }
        let alert = NSAlert()
        alert.messageText = L("\(record.title) 파일을 지울까요?", "Delete \(record.title)?")
        var info = record.bytes.map { L("디스크 \(LocalStorage.formatBytes($0))가 비워져요. ", "Frees \(LocalStorage.formatBytes($0)) of disk. ") } ?? ""
        if !users.isEmpty { info += L("쓰는 곳: ", "Used by: ") + users.joined(separator: ", ") + ". " }
        let replacements = roles.first.map { role in ModelStore.candidates(for: role, in: records).filter { $0.id != record.id && $0.installed } } ?? []
        var menu: NSPopUpButton?
        if !roles.isEmpty, !replacements.isEmpty {
            info += L("대신 쓸 모델을 골라 주세요.", "Pick the model to use instead.")
            let popup = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 260, height: 26))
            popup.addItems(withTitles: replacements.map(\.title))
            alert.accessoryView = popup
            menu = popup
        } else if !roles.isEmpty {
            info += L("대신 쓸 모델이 없어서 그 기능은 다시 받기 전까지 못 써요.", "No other model can take its place, so that feature stops until you get one again.")
        }
        let entries = ModelStore.accounts(using: record, in: ModelListStore.entries(model))
        if !entries.isEmpty { info += L(" 이 모델을 쓰는 계정 줄도 목록에서 빠져요.", " Its account entries leave the list too.") }
        alert.informativeText = info + L(" 나중에 다시 받을 수 있어요.", " You can get it again later.")
        alert.addButton(withTitle: users.isEmpty ? L("지우기", "Delete") : L("바꾸고 지우기", "Replace and Delete"))
        alert.addButton(withTitle: L("취소", "Cancel"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let replacement = menu.flatMap { replacements.indices.contains($0.indexOfSelectedItem) ? replacements[$0.indexOfSelectedItem] : nil }
        let ids = Set(entries.map(\.id))
        busy = record.id
        // Roles and entries change only once the files are gone: a refused delete (Ollama off, Eye running on it) keeps them.
        DispatchQueue.global(qos: .userInitiated).async {
            let why = ModelSources.remove(record)
            DispatchQueue.main.async {
                self.busy = nil
                if let why { self.message = L("\(record.title): ", "\(record.title): ") + why; return self.refresh() }
                self.message = nil
                // Each role takes the replacement only if it fits that role (an edit role needs a model that edits).
                for role in roles where role != .eyePointer || replacement != nil {
                    self.pick(role, replacement.flatMap { role.fits($0) ? $0 : nil })
                }
                if !ids.isEmpty { model.removeLocalEntries { ids.contains($0.id) } }
                self.refresh()
            }
        }
    }

    func pin(_ record: ModelRecord) {
        ModelStore.pin(record.id, !ModelStore.choices.pinned.contains(record.id))
        objectWillChange.send()
    }

    // Getting a model the list knows but this Mac does not have (an Eye model; others are got in their engine's tab).
    func get(_ record: ModelRecord) {
        guard busy == nil, record.engine == .eye else { return }
        let t = DebateCancellation()
        token = t; busy = record.id; progress = L("받는 중", "Getting")
        DispatchQueue.global(qos: .userInitiated).async {
            let why = EyeEngine.pull(record.name, cancellation: t) { fraction in
                DispatchQueue.main.async { self.progress = L("받는 중 ", "Getting ") + "\(Int((fraction ?? 0) * 100))%" }
            }
            DispatchQueue.main.async {
                self.busy = nil; self.token = nil; self.progress = ""
                if let why, why != "Cancelled" { self.message = why }
                self.refresh()
            }
        }
    }
    func cancel() { token?.cancel() }

    // Models in effect though no role names them: the automatic Eye and picture models and the venv of each kind that runs
    // (the newest ready one, as mlx_cluster.py picks it). Never clean-up candidates.
    var inEffect: Set<String> {
        var keep = Set(ModelRole.all.compactMap(picked))
        if let edit = ImageEngine.model(for: .init(edit: true)).model { keep.insert(ModelRecord.id(.image, edit.repo)) }
        keep.formUnion(Self.currentVenvs(records).map { ModelRecord.id(.venv, $0) })
        return keep
    }
    static func currentVenvs(_ records: [ModelRecord]) -> Set<String> {
        let ready = records.filter { $0.engine == .venv && $0.installed }
        let kinds = Dictionary(grouping: ready) { $0.name.hasPrefix("eye-") }
        return Set(kinds.values.compactMap { $0.max { $0.name.localizedStandardCompare($1.name) == .orderedAscending }?.name })
    }

    // Illuminati's models as entries (AppModel.localEntries), an Ollama entry with the name it runs (the first two Gemma
    // entries have none; their ids say), so AIModels can tell which entry uses which model.
    static func entries(_ model: AppModel) -> [Account] {
        model.localEntries.map { e in
            var e = e
            if e.server == nil { e.model = LocalModel.variant(e).model }
            return e
        }
    }

    // MARK: Chat routing

    // As Settings' "Judging now" line asks: cloud accounts only, the large local model answering is `.localOnly`.
    static let judgeAsk = ModelAsk(allowed: { $0.isCloud })

    // Saved for the router and Settings by AI › Message sorting, which redraws with the app model.
    func setJudge(_ choice: ModelChoice, model: AppModel) {
        ModelHub.set(.chatJudge, choice)
        model.objectWillChange.send()
        objectWillChange.send()
    }
    // A fixed cloud judge runs at "low" thinking when the model takes levels (nil would mean the chat's own level).
    static func judgeChoice(_ account: Account, _ id: String) -> ModelChoice {
        .fixed(.cloud(accountID: account.id, model: id, effort: ModelHub.efforts(account, model: id).contains("low") ? "low" : nil))
    }

    // MARK: Words

    /// "Claude (개인)": an account as Eye's menu names it.
    static func who(_ account: Account) -> String {
        account.name.hasPrefix(account.provider.title) ? account.name : "\(account.provider.title) (\(account.name))"
    }
    /// "Haiku": a model id as the account's list names it (one not listed: its menu title).
    static func modelTitle(_ account: Account, _ id: String) -> String {
        ModelHub.models(for: account).first { if case .cloud(_, let m, _) = $0.ref { return m == id }; return false }?.shortTitle
            ?? ModelHub.modelTitle(account, id)
    }
    static func autoTitle(_ tier: ModelTier) -> String { tier == .medium ? L("자동 · 정확", "Auto · accurate") : L("자동 · 빠름", "Auto · fast") }

    static func size(_ record: ModelRecord) -> String { record.bytes.map { String(format: "%.1fGB", Double($0) / 1e9) } ?? "" }
    static func used(_ record: ModelRecord) -> String {
        guard let date = record.lastUsed else { return "" }
        let days = Int(Date().timeIntervalSince(date) / 86_400)
        return days < 1 ? L("오늘", "today") : L("\(days)일 전", "\(days) days ago")
    }
    static func detail(_ record: ModelRecord, users: [String]) -> String {
        var parts = [size(record)].filter { !$0.isEmpty }
        if !record.installed { parts.append(L("받지 않음", "not on this Mac")) }
        else if !used(record).isEmpty, record.engine != .venv, record.engine != .system { parts.append(L("마지막 사용 ", "last used ") + used(record)) }
        if record.engine == .system { parts.append(L("OS가 관리 · 지울 수 없음", "kept by macOS · not deleted here")) }
        if !users.isEmpty { parts.append(L("쓰는 곳: ", "used by: ") + users.joined(separator: ", ")) }
        return parts.joined(separator: " · ")
    }
    static func status(_ record: ModelRecord) -> String? {
        switch record.status {
        case .verified: return nil
        case .experimental: return L("측정 안 됨", "Not measured")
        case .unsupported: return L("새 앱 형식", "Newer format")
        }
    }
}

struct ModelsRolesTab: View {
    @ObservedObject var list: ModelListStore
    @ObservedObject var eye: EyeController     // eye.step and eye.pointer share the local Eye model: both rows redraw
    @ObservedObject var model: AppModel

    private var installed: [ModelRecord] { list.records.filter(\.installed) }
    private var unused: [ModelRecord] { ModelStore.unused(list.records, accounts: ModelListStore.entries(model), keep: list.inEffect) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                LocalBox(title: L("용도", "Roles"), detail: L("기능이 쓰는 모델을 여기서 정해요", "Pick the model each feature uses")) {
                    ForEach(ModelRole.all) { role in roleRow(role) }
                }
                LocalBox(title: L("이 Mac의 모든 모델", "Every model on this Mac"), detail: totalDetail) {
                    if list.records.isEmpty { LocalNote(text: list.scanning ? L("디스크를 읽는 중…", "Reading the disk…") : L("아직 없어요.", "Nothing yet.")) }
                    ForEach(installed.filter { !unusedIDs.contains($0.id) }) { record in row(record) }
                    unusedSection
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: ModelHub.modelsChanged)) { _ in list.objectWillChange.send() }
    }

    private var unusedIDs: Set<String> { Set(unused.map(\.id)) }
    private var totalDetail: String {
        let bytes = installed.compactMap(\.bytes).reduce(0, +)
        return L("\(installed.count)개 · ", "\(installed.count) · ") + String(format: "%.1fGB", Double(bytes) / 1e9)
    }

    @ViewBuilder private func roleRow(_ role: ModelRole) -> some View {
        if role == .eyeStep {
            EyeModelRoleRow(eye: eye) { title, detail, note, menu in
                LocalRow(title: title, detail: detail, note: note) { menu.frame(width: 210, alignment: .leading) }
            }
        } else if role == .chatJudge {
            ModelsJudgeRow(list: list, model: model)
        } else {
            localRoleRow(role)
        }
    }

    @ViewBuilder private func localRoleRow(_ role: ModelRole) -> some View {
        let choices = ModelStore.candidates(for: role, in: list.records)
        let current = list.picked(role)
        let record = list.records.first { $0.id == current }
        LocalRow(title: role.title, detail: record.map { $0.name + ($0.installed ? "" : L(" · 받지 않음", " · not on this Mac")) } ?? "",
                 note: record.flatMap(ModelListStore.status) ?? "", warn: record?.status == .experimental, dimmed: choices.isEmpty) {
            if choices.isEmpty {
                Text(role == .musicGen ? L("아직 엔진 없음", "No engine yet") : L("이 Mac에 맞는 모델 없음", "No model here fits"))
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            } else {
                Picker("", selection: Binding(get: { current ?? "" }, set: { id in
                    list.pick(role, choices.first { $0.id == id })
                    if role == .eyePointer { eye.objectWillChange.send() }   // Eye's menus name this model when local
                })) {
                    if role != .eyePointer { Text(role == .imageEdit ? L("자동 (고칠 수 있는 모델)", "Automatic (one that edits)") : L("자동", "Automatic")).tag("") }
                    ForEach(choices) { r in Text(r.title + (r.installed ? "" : L(" (받지 않음)", " (not here)"))).tag(r.id) }
                }
                .labelsHidden().frame(width: 210)
                .disabled(role == .eyePointer && EyeEngine.isOn)
                if let record, !record.installed, record.engine == .eye {
                    if list.busy == record.id { ProgressView().controlSize(.small); Text(list.progress).font(.system(size: 10)) }
                    else { Button(L("받기", "Get")) { list.get(record) }.disabled(list.busy != nil || !EyeEngine.engineReady) }
                }
            }
        }
    }

    @ViewBuilder private func row(_ record: ModelRecord) -> some View {
        let users = ModelStore.usedBy(record, accounts: ModelListStore.entries(model))
        let pinned = ModelStore.choices.pinned.contains(record.id)
        LocalRow(title: record.title, tag: record.engine.title, detail: ModelListStore.detail(record, users: users),
                 note: ModelListStore.status(record) ?? "", warn: record.status != .verified) {
            if list.busy == record.id { ProgressView().controlSize(.small) }
            if record.removable && record.engine != .venv {
                Button { list.pin(record) } label: { Image(systemName: pinned ? "pin.fill" : "pin") }
                    .buttonStyle(.plainHit).foregroundStyle(pinned ? Color.accentColor : .secondary)
                    .help(L("고정: 제거 후보에 안 올라가요", "Pinned: never suggested for clean-up"))
            }
            if record.removable {
                Button { list.confirmDelete(record, model: model) } label: { Image(systemName: "trash") }
                    .buttonStyle(.plainHit).foregroundStyle(.secondary).disabled(list.busy != nil)
                    .help(L("모델 파일 지우기", "Delete model files"))
            }
        }
    }

    @ViewBuilder private var unusedSection: some View {
        if !unused.isEmpty {
            let bytes = unused.compactMap(\.bytes).reduce(0, +)
            Button { list.showUnused.toggle() } label: {
                HStack(spacing: 4) {
                    Image(systemName: list.showUnused ? "chevron.down" : "chevron.right").font(.system(size: 9))
                    Text(L("제거 후보 \(unused.count)개 (\(ModelStore.unusedDays)일 넘게 안 씀) · ", "\(unused.count) to clean up (unused for \(ModelStore.unusedDays)+ days) · ")
                         + String(format: "%.1fGB", Double(bytes) / 1e9))
                }.font(.system(size: 11)).foregroundStyle(Color.accentColor)
            }
            .buttonStyle(.plain).padding(.horizontal, 10).padding(.top, 6)
            if list.showUnused {
                LocalNote(text: L("자동으로 지우지 않아요. 📌 고정한 모델은 후보에서 빠져요.", "Nothing is deleted by itself. A 📌 pinned model is never suggested."))
                ForEach(unused) { record in row(record) }
            }
        }
    }
}

// Chat routing's row: who judges each project-chat message. Auto (fast or accurate), a personal account's cloud model,
// or "Local only" (the large local model answering judges; RouteJudge takes no other local model). School and work
// accounts are grey. The same choice Settings by AI › Message sorting reads ("Judging now").
struct ModelsJudgeRow: View {
    @ObservedObject var list: ModelListStore
    @ObservedObject var model: AppModel

    private struct Group: Identifiable { let account: Account; let rows: [ModelInfo]; var id: String { account.id } }

    var body: some View {
        let choice = ModelHub.choice(.chatJudge), rulesOnly = model.routeRulesOnly
        LocalRow(title: ModelRole.chatJudge.title, detail: detail(choice),
                 note: rulesOnly ? L("'규칙만'이라 지금은 안 써요", "Not used now: Rules only")
                     : L("AI별 설정 › 메시지 판정의 '지금 판정'과 같은 선택", "The same judge as 'Judging now' in Settings by AI › Message sorting"),
                 dimmed: rulesOnly) {
            Menu { menu(choice) } label: { Text(title(choice)).lineLimit(1).truncationMode(.middle) }.frame(width: 210, alignment: .leading)
        }
    }

    private func account(_ id: String) -> Account? { model.accounts.first { $0.id == id } }
    private func modelID(_ row: ModelInfo) -> String? { if case .cloud(_, let m, _) = row.ref { return m }; return nil }
    private func accountID(_ row: ModelInfo) -> String? { if case .cloud(let id, _, _) = row.ref { return id }; return nil }
    private func fixedCloud(_ choice: ModelChoice) -> (id: String, model: String)? {
        if case .fixed(.cloud(let id, let m, _)) = choice { return (id, m ?? "") }
        return nil
    }

    private func title(_ choice: ModelChoice) -> String {
        switch choice {
        case .auto(let tier): return ModelListStore.autoTitle(tier)
        case .localOnly, .fixed(.local): return L("로컬만", "Local only")
        case .fixed(.cloud(let id, let m, _)):
            let m = m ?? ""
            return "☁︎ " + (account(id).map { ModelListStore.who($0) + " · " + ModelListStore.modelTitle($0, m) } ?? m)
        }
    }

    // Auto names who judges now; a fixed cloud model says why it cannot (the rules decide then).
    private func detail(_ choice: ModelChoice) -> String {
        if case .localOnly = choice { return L("로컬만 — 답하는 큰 로컬 모델이 판정", "Local only — the large local model answering judges") }
        let pick = ModelHub.pick(.chatJudge, ModelListStore.judgeAsk, accounts: model.accounts, usage: model.latestUsage, probe: false)
        guard case .auto(let tier) = choice else {
            if case .unavailable(let why) = pick { return title(choice) + " — " + why }
            return title(choice)
        }
        let now: String
        if case .picked(let info, _) = pick {
            let named = accountID(info).flatMap(account).map { a in
                "☁︎ " + ModelListStore.who(a) + (modelID(info).map { " · " + ModelListStore.modelTitle(a, $0) } ?? "")
            }
            now = L("지금 ", "now ") + (named ?? info.shortTitle)
        } else {
            now = L("지금은 규칙으로 정해요", "the rules decide now")
        }
        return ModelListStore.autoTitle(tier) + " — " + now
    }

    @ViewBuilder private func menu(_ choice: ModelChoice) -> some View {
        // Read as Eye's menu reads its own: the app's accounts and usage now (the ask skips this Mac's disk).
        let rows = ModelHub.candidates(.chatJudge, ModelListStore.judgeAsk, accounts: model.accounts, usage: model.latestUsage)
            .filter { $0.kind == .cloud }
        let fixed = fixedCloud(choice)
        let groups = groups(rows.filter { modelID($0) != nil }), excluded = rows.filter { modelID($0) == nil }
        ForEach([ModelTier.small, .medium], id: \.self) { tier in
            Button { list.setJudge(.auto(tier), model: model) } label: {
                if choice == .auto(tier) { Image(systemName: "checkmark") }
                Text(ModelListStore.autoTitle(tier) + "   " + (tier == .medium ? L("Sonnet → Terra → 로컬", "Sonnet → Terra → local")
                                                              : L("Haiku → ChatGPT 소형 → Gemini → 로컬", "Haiku → small ChatGPT → Gemini → local")))
            }
        }
        ForEach(groups) { group in
            Divider()
            Text(ModelListStore.who(group.account))
            ForEach(group.rows, id: \.ref) { row in
                let id = modelID(row) ?? ""
                Button { list.setJudge(ModelListStore.judgeChoice(group.account, id), model: model) } label: {
                    if fixed?.id == group.account.id && fixed?.model == id { Image(systemName: "checkmark") }
                    Text(row.shortTitle + (row.unusable.map { "   " + $0 } ?? ""))
                }.disabled(row.unusable != nil)
            }
        }
        // A picked model no longer listed (account removed, model gone): shown checked, never swapped for another.
        if let fixed, !rows.contains(where: { accountID($0) == fixed.id && modelID($0) == fixed.model }) {
            Divider()
            Button {} label: { Image(systemName: "checkmark"); Text(title(choice) + "   " + L("사용 불가", "Unavailable")) }.disabled(true)
        }
        Divider()
        Text(L("이 Mac", "This Mac"))
        Button { list.setJudge(.localOnly, model: model) } label: {
            if choice == .localOnly { Image(systemName: "checkmark") }
            Text(L("로컬만", "Local only") + "   " + L("답하는 큰 로컬 모델이 판정", "the large local model answering judges"))
        }
        if !excluded.isEmpty {
            Divider()
            Text(L("쓸 수 없음", "Not available"))
            ForEach(excluded, id: \.ref) { row in
                let name = accountID(row).flatMap(account).map(ModelListStore.who) ?? row.shortTitle
                Button {} label: { Text(name + (row.unusable.map { "   " + $0 } ?? "")) }.disabled(true)
            }
        }
    }

    // The candidates' cloud models by account, in the accounts' order.
    private func groups(_ rows: [ModelInfo]) -> [Group] {
        var out: [Group] = []
        for row in rows {
            guard let id = accountID(row), let account = account(id) else { continue }
            if let last = out.last, last.account.id == id { out[out.count - 1] = Group(account: account, rows: last.rows + [row]) }
            else { out.append(Group(account: account, rows: [row])) }
        }
        return out
    }
}
