import AppKit
import SwiftUI
import AIAccounts
import AIAssistant
import AIChat
import AILocalization

// The assistant's settings in one large window (Settings → Accounts → 자세히…, or the lane's slider button): sections
// down the side, one at a time on the right. Chat changes land in the same values, so an open window shows them at once.
// Another Mac shows the host's copy read only: only the host's loop reads these, so it is the one place to change them.
final class AssistantSettingsWindow {
    static let shared = AssistantSettingsWindow()
    private var window: NSWindow?
    private let selection = AssistantSettingsSelection()

    func show(model: AppModel, section: AssistantSettingsSection = .overview) {
        selection.section = section
        if window == nil {
            let host = NSHostingController(rootView: AssistantSettingsView(model: model, selection: selection)
                .frame(minWidth: 720, idealWidth: 900, minHeight: 480, idealHeight: 680))
            let w = NSWindow(contentViewController: host)
            w.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            w.title = L("비서 설정", "Assistant Settings")
            w.setContentSize(NSSize(width: 900, height: 680))
            w.isReleasedWhenClosed = false
            w.center()
            window = w
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}

final class AssistantSettingsSelection: ObservableObject { @Published var section: AssistantSettingsSection = .overview }

enum AssistantSettingsSection: String, CaseIterable, Identifiable {
    case overview, persona, engines, routines, sources, connect, limits, memory, history
    var id: String { rawValue }
    var title: String {
        switch self {
        case .overview: return L("개요", "Overview")
        case .persona: return L("자아 (이름·말투)", "Self (name, manner)")
        case .engines: return L("엔진", "Engines")
        case .routines: return L("루틴", "Routines")
        case .sources: return L("출처", "Sources")
        case .connect: return L("연결", "Connections")
        case .limits: return L("제한", "Limits")
        case .memory: return L("기억", "Memory")
        case .history: return L("변경 기록", "Change history")
        }
    }
    var icon: String {
        switch self {
        case .overview: return "person.crop.circle"
        case .persona: return "face.smiling"
        case .engines: return "cpu"
        case .routines: return "clock"
        case .sources: return "tray.full"
        case .connect: return "link"
        case .limits: return "lock.shield"
        case .memory: return "brain"
        case .history: return "list.bullet.rectangle"
        }
    }
}

private final class AssistantWindowState: ObservableObject {
    @Published var clearActivity = false
    @Published var rules = ""
    var rulesShown = ""     // what the editor last took from the lane, to tell an unsaved edit from a stale copy
    @Published var editing: String?
    @Published var editText = ""
    @Published var showExpired = false
    @Published var message = ""
    @Published var undoAgain: (id: String, why: String)?
    @Published var webSites = ""
}

struct AssistantSettingsView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var selection: AssistantSettingsSelection
    @ObservedObject private var center = AssistantCenter.shared
    @ObservedObject private var devices = DeviceSync.shared
    @StateObject private var state = AssistantWindowState()

    // The host's values; on another Mac its last copy (read only).
    private var shown: AssistantSettings { center.shownSettings }
    // Shows the host's value (another Mac's window is read only), writes this Mac's settings.
    private func bind<T>(_ key: WritableKeyPath<AssistantSettings, T>) -> Binding<T> {
        Binding(get: { shown[keyPath: key] }, set: { center.settings[keyPath: key] = $0 })
    }
    private var editable: Bool { center.running }

    var body: some View {
        HStack(spacing: 0) {
            List(AssistantSettingsSection.allCases, selection: Binding(get: { selection.section }, set: { if let s = $0 { selection.section = s } })) { section in
                Label(section.title, systemImage: section.icon).tag(section)
            }
            .listStyle(.sidebar).frame(width: 210)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text(selection.section.title).font(.title2.weight(.semibold))
                    if center.enabled && !center.isOwner {
                        note(L("비서는 \(center.owner?.name ?? "다른 Mac")에 있어. 여기서는 그 Mac의 값을 보기만 해. 바꾸려면 그 Mac에서, 또는 통로 대화로.",
                               "The assistant lives on \(center.owner?.name ?? "another Mac"). These are its values, read only here; change them there or by chatting in the lane."))
                    }
                    if !state.message.isEmpty { Text(state.message).foregroundStyle(.red).font(.caption) }
                    content
                }
                .padding(20).frame(maxWidth: 760, alignment: .leading)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .onAppear { state.rules = center.shownRules; state.rulesShown = center.shownRules }
        .onChange(of: center.shownRules) { new in
            if !center.isOwner || state.rules == state.rulesShown { state.rules = new }
            state.rulesShown = new
        }
        .alert(L("다시 바뀐 설정", "Changed again"), isPresented: Binding(get: { state.undoAgain != nil }, set: { if !$0 { state.undoAgain = nil } }),
               presenting: state.undoAgain) { again in
            Button(L("그래도 되돌리기", "Undo anyway")) { _ = center.undoSetting(again.id, force: true) }
            Button(L("취소", "Cancel"), role: .cancel) {}
        } message: { again in Text(again.why) }
    }

    @ViewBuilder private var content: some View {
        switch selection.section {
        case .overview: overview
        case .persona: persona
        case .engines: engines
        case .routines: group { AssistantRoutinesPage(center: center) }
        case .sources: group { AssistantSourcesPage(center: center, syncLine: syncLine) }
        case .connect:
            web
            connect
        case .limits: limits
        case .memory: memory
        case .history: history
        }
    }

    // MARK: sections
    private var overview: some View {
        group {
            Toggle(L("비서 켜기", "Assistant on"), isOn: $center.enabled)
            if center.enabled {
                HStack {
                    Text(L("담당 Mac", "Host Mac"))
                    Spacer()
                    Menu(center.owner?.name ?? devices.deviceName) {
                        Button(devices.deviceName) { center.takeOver() }
                        ForEach(devices.devices) { mac in
                            Button(mac.assistantName) { center.hand(to: mac.id, name: mac.assistantName) }.disabled(!center.running)
                        }
                    }.fixedSize()
                }
                if !devices.settings.enabled {
                    note(L("다른 Mac에서 쓰려면 채팅 설정의 Mac 간 동기화를 켜 줘.", "Enable sync between Macs in Chat settings to use another Mac."))
                }
                if let problem = center.problem { Text(problem).foregroundStyle(.orange) }
                row(L("상태", "Status"), center.working.map { L("실행 중: ", "Running: ") + $0.rawValue } ?? L("대기", "Idle"))
                row(L("오늘 자동 실행", "Automatic turns today"), "\(center.shownWakesToday)/\(min(shown.dailyWakes, AssistantLimits.dailyWakes.upperBound))")
                if let next = center.nextWake { row(L("다음 깨움", "Next wake"), AssistantSettingsView.time(next.at) + " · " + next.reason) }
                Divider()
                HStack {
                    Text(L("동기화", "Sync")).font(.headline)
                    Spacer()
                    Button(L("지금 동기화", "Sync now")) { center.syncNow() }.disabled(!editable)
                }
                ForEach(shown.allSources, id: \.self) { source in
                    row(shown.title(of: source), syncLine(source))
                }
            }
        }
    }

    private var persona: some View {
        group {
            if editable { AssistantPersonaEditor(center: center) }
            else { row(L("이름", "Name"), center.displayName) }
            note(L("통로에서 \"이름 바꾸자\", \"존댓말로 해\"라고 해도 돼. 비서는 카드를 올리고, 네가 [적용]을 눌러야 바뀌어.",
                   "You can also say \"let's change your name\" in the lane. The assistant posts a card; it changes only when you press Apply."))
        }
    }

    // The order the assistant tries them in, each with its state; it changes while the assistant is off too (only saved).
    private var engines: some View {
        let list = center.allEngines(shown), canEdit = center.enginesEditable
        return group {
            ForEach(Array(list.enumerated()), id: \.element.id) { index, account in
                let on = !shown.isOff(account.id), state = engineState(account)
                HStack(spacing: 8) {
                    Text("\(index + 1). " + AssistantCenter.label(account)).foregroundStyle(on ? .primary : .secondary)
                    Circle().fill(state.color).frame(width: 7, height: 7)
                    Text(state.text).font(.caption).foregroundStyle(.secondary)
                    if state.signIn { Button(L("로그인…", "Sign in…")) { model.login(account) }.controlSize(.small) }
                    Spacer()
                    Toggle(L("사용", "Use"), isOn: Binding(get: { on }, set: { center.setEngine(account.id, on: $0) }))
                        .toggleStyle(.switch).controlSize(.small).labelsHidden().disabled(!canEdit)
                        .help(on ? L("비서가 이 계정을 써", "The assistant uses this account") : L("비서가 이 계정을 안 써", "The assistant never uses this account"))
                    Button { center.moveEngine(account.id, by: -1) } label: { Image(systemName: "chevron.up").frame(width: 22, height: 22) }
                        .buttonStyle(.plainHit).disabled(index == 0 || !canEdit)
                    Button { center.moveEngine(account.id, by: 1) } label: { Image(systemName: "chevron.down").frame(width: 22, height: 22) }
                        .buttonStyle(.plainHit).disabled(index + 1 == list.count || !canEdit)
                }
            }
            if !list.isEmpty && list.allSatisfy({ shown.isOff($0.id) }) {
                Text(L("모든 엔진이 꺼져 있어서 비서가 답할 수 없어.", "Every engine is off, so the assistant cannot answer.")).font(.caption).foregroundStyle(.orange)
            }
            Stepper(L("엔진마다 남겨 둘 사용량 \(Int(shown.floor))%", "Each engine keeps \(Int(shown.floor))%"),
                    value: bind(\.floor), in: AssistantLimits.floor, step: 5).disabled(!canEdit)
            note(L("위에서부터 차례로 써. 로그인이 풀렸거나 한도에 걸리면 바로 다음 엔진이 이어받고, 다른 오류면 한 번에 두 번까지 넘겨.",
                   "Tried top to bottom. A signed-out or used-up engine hands the turn to the next at once; other errors hand it on at most twice."))
            note(L("자동 실행은 하한 아래 계정을 쓰지 않아. 네가 직접 말 건 turn은 하한 위 계정이 없으면 남은 쿼터를 써.",
                   "Automatic turns never use an account under its floor. Your own turn uses what is left when none is above it."))
            note(L("Gemini는 AI별 설정에서 터미널과 웹을 끈 계정만 엔진 목록에 들어와 (비서 도구 밖의 쓰기를 막을 수 없어서).",
                   "Gemini joins the list only on an account with terminal and web turned off in Settings by AI (its own tools cannot otherwise be confined)."))
        }
    }

    private var connect: some View {
        group {
            note(L("캘린더·메일(AI Face 등)은 설정 → MCP의 서버야: 일정 넣기는 그 서버의 도구로, 승인 카드를 거쳐.", "A calendar or mail (AI Face, …) is a server in Settings → MCP: adding events is its tool, through the approval card."))
            note(L("Notion 같은 노트 앱은 출처 화면에서 추가 출처로 넣고, 쓰기는 루틴의 도구로 줘.", "Notes apps such as Notion: add them as sources on Sources, and give a routine their write tool."))
            note(L("상황판에 넣을 출처와 읽는 주기는 출처 화면에 있어.", "Which sources go on the board and how often they are read: Sources."))
            Divider()
            HStack {
                Text(L("비서가 읽을 폴더", "Folders the assistant can read")).font(.headline)
                Spacer()
                Button(L("추가…", "Add…"), action: pickFolder)
            }
            ForEach(shown.readFolders, id: \.self) { path in
                HStack {
                    Text(path).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button { center.settings.readFolders.removeAll { $0 == path } } label: { Image(systemName: "minus.circle") }
                }
            }
        }.disabled(!editable)
    }

    private var web: some View {
        let savedSites = shown.trustedWebSites.joined(separator: "\n")
        let sites = state.webSites.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        var draft = shown
        draft.webTrustedSites = sites
        let validSites = draft.trustedWebSites == sites
        let soloMode = (shown.soloSearches ? 1 : 0) + (shown.soloFetches ? 2 : 0)
        return group {
            Text(L("웹", "Web")).font(.headline)
            Toggle(L("웹 사용", "Use the web"), isOn: Binding(get: { shown.usesWeb }, set: { center.settings.webEnabled = $0 }))
            Group {
                Picker(L("혼자 실행할 때", "When running alone"), selection: Binding(
                    get: { soloMode },
                    set: { mode in
                        var settings = center.settings
                        settings.soloWebSearch = mode == 1 || mode == 3
                        settings.soloWebFetch = mode == 2 || mode == 3
                        center.settings = settings
                    })) {
                    Text(L("검색 + 검색 결과 링크", "Search and open result links")).tag(3)
                    if soloMode == 1 { Text(L("검색만", "Search only")).tag(1) }
                    if soloMode == 2 { Text(L("링크 열기만", "Open links only")).tag(2) }
                    Text(L("끔", "Off")).tag(0)
                }
                Picker(L("검색 방법", "Search method"), selection: Binding(get: { shown.webSearchMode }, set: { center.settings.webSearch = $0 })) {
                    Text(L("자동", "Auto")).tag("auto")
                    Text("SearXNG").tag("searxng")
                    Text(L("AI 계정", "AI account")).tag("ai")
                }
                Stepper(L("AI 검색 하루 한도 \(shown.aiSearchesPerDay)회", "Daily AI search limit: \(shown.aiSearchesPerDay)"),
                        value: Binding(get: { shown.aiSearchesPerDay }, set: { center.settings.webAISearchDaily = $0 }),
                        in: AssistantLimits.webAISearchDaily)
                HStack {
                    Text(L("믿는 사이트", "Trusted sites"))
                    Spacer()
                    Button(L("저장", "Save")) {
                        center.settings.webTrustedSites = sites
                        state.webSites = sites.joined(separator: "\n")
                    }
                    .disabled(!validSites || sites == shown.trustedWebSites)
                }
                TextEditor(text: $state.webSites)
                    .font(.system(.body, design: .monospaced)).frame(height: 72)
                    .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Color.primary.opacity(0.15)))
                    .accessibilityLabel(L("믿는 사이트", "Trusted sites"))
                note(L("줄마다 도메인 하나씩 입력해. 예: example.org. 대화 중 사적인 글을 읽기 전에는 이 도메인의 링크를 바로 열 수 있어.",
                       "Enter one domain per line, such as example.org. In your turns, links on these exact domains can open directly before any private content is read."))
                if !validSites {
                    note(L("도메인 이름만 입력해 줘. 주소, 포트, 와일드카드는 제외해.", "Enter domain names only, without URLs, ports or wildcards."))
                        .foregroundStyle(.red)
                }
            }.disabled(!shown.usesWeb)
        }
        .disabled(!center.enginesEditable)
        .onAppear { state.webSites = savedSites }
        .onChange(of: savedSites) { state.webSites = $0 }
    }

    private var limits: some View {
        group {
            Text(L("내가 정하는 것", "Yours to set")).font(.headline)
            DatePicker(L("푸시 금지 시작", "Mute push from"), selection: time(\.quietFrom), displayedComponents: .hourAndMinute)
            DatePicker(L("푸시 다시 켜기", "Resume push at"), selection: time(\.quietTo), displayedComponents: .hourAndMinute)
            Stepper(L("하루 자동 실행 최대 \(shown.dailyWakes)회", "Up to \(shown.dailyWakes) automatic turns a day"),
                    value: Binding(get: { shown.dailyWakes }, set: { center.settings.dailyWakes = min(max($0, AssistantLimits.dailyWakes.lowerBound), AssistantLimits.dailyWakes.upperBound) }),
                    in: AssistantLimits.dailyWakes, step: 5)
            Stepper(L("반복 루틴 최소 간격 \(shown.minEvery)분", "Repeating routines at least \(shown.minEvery) min apart"),
                    value: Binding(get: { shown.minEvery }, set: { center.settings.everyMinimum = $0 }), in: AssistantLimits.everyMinutes, step: 10)
            Stepper(L("기억 범위: 지난 \(shown.past)일", "Memory: \(shown.past) days back"),
                    value: Binding(get: { shown.past }, set: { center.settings.pastDays = $0 }), in: AssistantLimits.pastDays)
            Stepper(L("기억 범위: 앞으로 \(shown.future)일", "Memory: \(shown.future) days ahead"),
                    value: Binding(get: { shown.future }, set: { center.settings.futureDays = $0 }), in: AssistantLimits.futureDays, step: 7)
            Picker(L("소화 엔진", "Digest engine"), selection: Binding(get: { shown.digestMode }, set: { center.settings.digest = $0 })) {
                Text(L("로컬 우선, 없으면 클라우드", "Local first, else cloud")).tag("auto")
                Text(L("로컬만", "Local only")).tag("local")
                Text(L("클라우드", "Cloud")).tag("cloud")
                Text(L("끄기 (단어 규칙만)", "Off (word rules only)")).tag("off")
            }.fixedSize()
            Stepper(L("소화용 클라우드 하루 \(shown.cloudDigests)회", "Cloud digests \(shown.cloudDigests) a day"),
                    value: Binding(get: { shown.cloudDigests }, set: { center.settings.digestCloud = $0 }), in: AssistantLimits.digestCloudDaily, step: 5)
            Toggle(L("채팅으로 설정 바꾸기 (줄이는 쪽은 바로, 늘리는 쪽은 카드)", "Change settings by chatting (less at once, more by card)"),
                   isOn: Binding(get: { shown.chatCanChange }, set: { center.settings.chatSettings = $0 }))
            HStack {
                Toggle(L("활동 기록 남기기 (작업마다 과정, \(AssistantRun.keepDays)일 보관)", "Keep an activity record (each task's course, \(AssistantRun.keepDays) days)"),
                       isOn: Binding(get: { shown.logsActivity }, set: { center.settings.activityLog = $0 }))
                Spacer()
                Button(L("활동 기록 지우기…", "Erase activity…")) { state.clearActivity = true }
            }
            .confirmationDialog(L("이 Mac의 활동 기록을 모두 지울까?", "Erase all activity records on this Mac?"), isPresented: $state.clearActivity) {
                Button(L("지우기", "Erase"), role: .destructive) { center.clearActivity() }
            } message: { Text(L("메일 본문이 들어 있을 수 있어 휴지통을 거치지 않고 바로 지워.", "They may hold mail text, so they are removed at once, not moved to the Trash.")) }
            Divider()
            Text(L("앱이 지키는 것 (바꿀 수 없음)", "Kept by the app (fixed)")).font(.headline)
            ForEach(AssistantLimits.locked, id: \.self) { line in
                Label(line, systemImage: "lock.fill").foregroundStyle(.secondary)
            }
            if let last = center.settingHistory(limit: 20).first { changeRow(last) }
        }.disabled(!editable)
    }

    private var memory: some View {
        group {
            HStack {
                Text(L("상황판 (매 turn 통째로 들어가는 기억)", "Board (put whole into every turn)")).font(.headline)
                Spacer()
                Button(L("새로 만들기", "Rebuild")) { center.refreshBoard(Date()) }.disabled(!editable)
            }
            Text(center.isOwner ? center.board : center.mirror?.board ?? "").font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                .padding(10).frame(maxWidth: .infinity, alignment: .leading).background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
            Divider()
            HStack {
                Text(L("사실 목록", "Facts")).font(.headline)
                Spacer()
                Toggle(L("만료된 것도", "Expired too"), isOn: $state.showExpired)
            }
            let all = (center.isOwner ? center.store.facts : center.mirror?.facts ?? []).reversed()
            ForEach(Array(all.filter { state.showExpired || $0.current(at: Date()) }.prefix(200)), id: \.id) { fact in factRow(fact) }
            let forgotten = center.forgottenFacts
            if !forgotten.isEmpty {
                Text(L("잊은 사실 (30일 동안 되돌릴 수 있어)", "Forgotten (undo within 30 days)")).font(.subheadline).foregroundStyle(.secondary)
                ForEach(forgotten, id: \.fact.id) { line in
                    HStack(alignment: .top) {
                        Text(line.fact.subject).fontWeight(.semibold).frame(width: 140, alignment: .leading)
                        Text(line.fact.text).foregroundStyle(.secondary)
                        Spacer()
                        Text(AssistantSettingsView.time(line.at)).font(.caption).foregroundStyle(.secondary)
                        Button(L("되돌리기", "Undo")) { center.undoForget(line.fact.id) }.disabled(!editable)
                        Button(L("지금 지우기", "Erase now")) { center.eraseForgotten(line.fact.id) }.disabled(!editable)
                    }
                }
            }
            Divider()
            Text(L("약속 장부", "Ledger")).font(.headline)
            ForEach(center.isOwner ? center.store.openLedger : center.mirror?.ledger.filter { $0.state == .open } ?? []) { item in
                HStack {
                    Text("[\(item.kind.rawValue)] " + [item.who, item.what].filter { !$0.isEmpty }.joined(separator: " · "))
                    Spacer()
                    Button(L("완료", "Done")) { _ = center.store.changeLedger(item.id) { $0.state = .done }; center.reload() }.disabled(!editable)
                }
            }
            Divider()
            Text(L("내 규칙 (나만 고침)", "My rules (only you edit)")).font(.headline)
            TextEditor(text: $state.rules).frame(minHeight: 80).font(.body)
            Button(L("규칙 저장", "Save rules")) { center.store.rules = state.rules; center.memoryChanged() }.disabled(!editable)
            Divider()
            Text(L("비서 메모 (self.md)", "Assistant's notes (self.md)")).font(.headline)
            Text(center.isOwner ? center.store.selfNotes : center.mirror?.selfNotes ?? "").textSelection(.enabled).font(.caption)
            let week = center.store.weekSummary(Date().addingTimeInterval(-7 * 86_400))
            if !week.isEmpty {
                Text(L("지난주 요약", "Last week")).font(.headline)
                Text(week).textSelection(.enabled).font(.caption)
            }
        }
    }

    private func factRow(_ fact: AssistantFact) -> some View {
        let current = fact.current(at: Date())
        return VStack(alignment: .leading, spacing: 3) {
            if state.editing == fact.id {
                HStack {
                    TextField("", text: $state.editText)
                    Button(L("저장", "Save")) { state.message = center.editFact(fact.id, text: state.editText) ?? ""; state.editing = nil }
                    Button(L("취소", "Cancel")) { state.editing = nil }
                }
            } else {
                HStack(alignment: .top) {
                    Text(fact.subject).fontWeight(.semibold).frame(width: 140, alignment: .leading)
                    Text(fact.text).strikethrough(!current).foregroundStyle(current ? .primary : .secondary)
                    Spacer()
                    if current && editable {
                        Button(L("고치기", "Edit")) { state.editing = fact.id; state.editText = fact.text }
                        Button(L("잊기", "Forget")) { center.forgetFact(fact.id) }
                    }
                }
            }
            Text([fact.kind.rawValue, AssistantSettingsView.time(fact.validFrom) + (fact.validUntil.map { " ~ " + AssistantSettingsView.time($0) } ?? " ~"),
                  fact.source.hasPrefix("lane:") ? L("대화", "chat") : fact.source, fact.by, fact.tainted ? L("외부 글", "outside writing") : nil]
                .compactMap { $0 }.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
        }
    }

    private var history: some View {
        group {
            let changes = center.settingHistory(limit: 300)
            if changes.isEmpty { note(L("아직 바뀐 설정이 없어.", "No changes yet.")) }
            ForEach(changes, id: \.id) { changeRow($0) }
        }
    }

    private func changeRow(_ change: AssistantSettingChange) -> some View {
        let by = ["window": L("창", "window"), "chat": L("대화", "chat"), "card": L("카드 승인", "card"), "undo": L("되돌리기", "undo")][change.by] ?? change.by
        return HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text((AssistantSettingKey.find(change.key)?.title ?? change.key) + ": " + change.from.shown + " → " + change.to.shown)
                Text(AssistantSettingsView.time(change.at) + " · " + by).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if editable && change.by != "undo" && !center.chipUndone(LaneChip(kind: .setting, id: change.id, text: "")) {
                Button(L("되돌리기", "Undo")) {
                    switch center.undoSetting(change.id) {
                    case .done: break
                    case .changedSince(let why): state.undoAgain = (change.id, why)
                    case .failed(let why): state.message = why
                    }
                }
            }
        }
    }

    // MARK: pieces
    private func group<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10, content: content)
            .padding(14).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 10))
    }
    private func note(_ text: String) -> some View { Text(text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
    private func row(_ title: String, _ value: String) -> some View {
        HStack(alignment: .top) { Text(title).frame(width: 150, alignment: .leading); Text(value).foregroundStyle(.secondary).textSelection(.enabled); Spacer() }
    }
    static func time(_ date: Date) -> String {
        let f = DateFormatter(); f.dateFormat = "MM-dd HH:mm"; return f.string(from: date)
    }

    private func syncLine(_ source: AssistantSource) -> String {
        let used = shown.routineList.contains { $0.on && $0.sources.contains(source.rawValue) }
        let feedOn = source.feedID.flatMap(shown.feed)?.on
        guard feedOn ?? (shown.synced.contains(source) || used) else { return L("끔", "Off") }
        // Not readable now: not tried, so no failure; the old lines say when they were read.
        let state = AssistantApp.sourceState(source, shown)
        if !state.isReady {
            return state.why + (center.store.snapshot(source)?.synced.map { L(" · 마지막 ", " · last ") + AssistantSettingsView.time($0) } ?? "")
        }
        if center.syncing.contains(source) { return L("읽는 중…", "Reading…") }
        guard center.isOwner else { return L("담당 Mac이 읽어", "Read by the host Mac") }
        guard let snap = center.store.snapshot(source) else { return L("아직 안 읽음", "Not read yet") }
        var parts: [String] = []
        if let at = snap.synced { parts.append(L("\(snap.items.count)개 · ", "\(snap.items.count) items · ") + AssistantSettingsView.time(at)) }
        if let failed = snap.failedSince {
            parts.append(L("⚠ \(Int(Date().timeIntervalSince(failed) / 60))분째 실패", "⚠ failing for \(Int(Date().timeIntervalSince(failed) / 60)) min") + (snap.error.map { ": " + $0 } ?? ""))
        }
        return parts.isEmpty ? L("아직 안 읽음", "Not read yet") : parts.joined(separator: " · ")
    }

    private func text(_ key: WritableKeyPath<AssistantSettings, String?>) -> Binding<String> {
        Binding(get: { shown[keyPath: key] ?? "" }, set: { center.settings[keyPath: key] = $0.isEmpty ? nil : $0 })
    }
    private func time(_ key: WritableKeyPath<AssistantSettings, Int>) -> Binding<Date> {
        Binding(get: {
            let minute = shown[keyPath: key]
            return Calendar.current.date(bySettingHour: minute / 60, minute: minute % 60, second: 0, of: Date()) ?? Date()
        }, set: {
            let parts = Calendar.current.dateComponents([.hour, .minute], from: $0)
            center.settings[keyPath: key] = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
        })
    }
    // 🟢 connected (with % left) / 🟠 sign-in needed / under the floor, from the usage readings.
    private func engineState(_ account: Account) -> (color: Color, text: String, signIn: Bool) {
        if SignedOut.since[account.id] != nil || model.latestUsage[account.id]?.needsLogin == true {
            return (.orange, L("로그인 필요", "Sign-in needed"), true)
        }
        guard let left = model.latestUsage[account.id]?.leftNow else { return (.secondary, L("확인 중…", "Checking…"), false) }
        if left < shown.floor { return (.yellow, L("남은 \(Int(left))% · 하한 아래", "\(Int(left))% left · under the floor"), false) }
        return (.green, L("연결됨 · 남은 \(Int(left))%", "Connected · \(Int(left))% left"), false)
    }
    private func pickFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        if panel.runModal() == .OK, let path = panel.url?.path, !center.settings.readFolders.contains(path) { center.settings.readFolders.append(path) }
    }
}

// Settings → Accounts: the assistant in one card; everything else is in the window.
struct AssistantSummaryCard: View {
    @ObservedObject var model: AppModel
    @ObservedObject private var center = AssistantCenter.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(L("비서", "Assistant")).font(.system(size: 12, weight: .semibold))
                Spacer()
                Toggle("", isOn: $center.enabled).labelsHidden().toggleStyle(.switch).controlSize(.small)
            }
            if center.enabled {
                Text([center.displayName, center.owner?.name, center.orderedEngines.first.map(AssistantCenter.label)].compactMap { $0 }.joined(separator: " · "))
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                Text(L("상태: ", "Status: ") + (center.working == nil ? L("대기", "idle") : L("실행 중", "running"))
                     + L(" · 오늘 자동 실행 \(center.shownWakesToday)/\(center.shownSettings.dailyWakes)", " · automatic turns today \(center.shownWakesToday)/\(center.shownSettings.dailyWakes)"))
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                if let warning = (center.isOwner ? center.board : center.mirror?.board ?? "").split(separator: "\n").first(where: { $0.hasPrefix("⚠") }) {
                    Text(warning).font(.system(size: 11)).foregroundStyle(.orange)
                }
                if let problem = center.problem { Text(problem).font(.system(size: 11)).foregroundStyle(.orange) }
            } else {
                Text(L("캘린더·메일·노트를 외우고 있는 개인 비서. 켜면 사이드바 맨 위에 통로가 생겨.",
                       "A personal assistant that keeps your calendar, mail and notes in mind. Turning it on adds its lane at the top of the sidebar."))
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button(L("자세히…", "Details…")) { AssistantSettingsWindow.shared.show(model: model) }
            }
        }
        .padding(10)
        .background(Color(nsColor: .controlBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.primary.opacity(0.07)))
    }
}
