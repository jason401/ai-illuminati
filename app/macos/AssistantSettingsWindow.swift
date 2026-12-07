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
    case overview, persona, engines, routines, watch, connect, limits, memory, history
    var id: String { rawValue }
    var title: String {
        switch self {
        case .overview: return L("개요", "Overview")
        case .persona: return L("자아 (이름·말투)", "Self (name, manner)")
        case .engines: return L("엔진", "Engines")
        case .routines: return L("루틴", "Routines")
        case .watch: return L("감시", "Watching")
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
        case .watch: return "eye"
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
    @Published var important = ""
    @Published var editing: String?
    @Published var editText = ""
    @Published var showExpired = false
    @Published var notionQuery = ""
    @Published var notionResults: [(title: String, id: String, kind: String)] = []
    @Published var notionTarget = "meeting"
    @Published var notionBusy = false
    @Published var message = ""
    @Published var undoAgain: (id: String, why: String)?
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
        .onAppear {
            state.rules = center.shownRules; state.rulesShown = center.shownRules
            state.important = shown.important.joined(separator: ", ")
        }
        .onChange(of: shown.important) { state.important = $0.joined(separator: ", ") }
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
        case .routines: routines
        case .watch: watch
        case .connect: connect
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
                ForEach(AssistantSource.allCases, id: \.self) { source in
                    row(source.title, syncLine(source))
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

    private var engines: some View {
        group {
            ForEach(Array(center.orderedEngines.enumerated()), id: \.element.id) { index, account in
                HStack {
                    Text("\(index + 1). " + AssistantCenter.label(account))
                    Spacer()
                    Button { move(index, by: -1) } label: { Image(systemName: "chevron.up") }.disabled(index == 0 || !editable)
                    Button { move(index, by: 1) } label: { Image(systemName: "chevron.down") }.disabled(index + 1 == center.orderedEngines.count || !editable)
                }
            }
            Stepper(L("엔진마다 남겨 둘 사용량 \(Int(shown.floor))%", "Each engine keeps \(Int(shown.floor))%"),
                    value: bind(\.floor), in: AssistantLimits.floor, step: 5).disabled(!editable)
            note(L("자동 실행은 하한 아래 계정을 쓰지 않아. 네가 직접 말 건 turn은 하한 위 계정이 없으면 남은 쿼터를 써.",
                   "Automatic turns never use an account under its floor. Your own turn uses what is left when none is above it."))
            note(L("Gemini는 AI별 설정에서 터미널과 웹을 끈 계정만 엔진 목록에 들어와 (비서 도구 밖의 쓰기를 막을 수 없어서).",
                   "Gemini joins the list only on an account with terminal and web turned off in Settings by AI (its own tools cannot otherwise be confined)."))
        }
    }

    private var routines: some View {
        group {
            Toggle(L("아침 브리프와 일정 배치 제안", "Morning brief and schedule suggestions"), isOn: bind(\.briefOn))
            DatePicker(L("아침", "Morning"), selection: time(\.briefTime), displayedComponents: .hourAndMinute)
            Toggle(L("저녁 Notion 정리 제안", "Evening Notion review"), isOn: bind(\.eveningOn))
            DatePicker(L("저녁", "Evening"), selection: time(\.eveningTime), displayedComponents: .hourAndMinute)
            Toggle(L("밤 요약과 기억 정리", "Night summary and memory tidy"), isOn: bind(\.nightOn))
            DatePicker(L("밤", "Night"), selection: time(\.nightTime), displayedComponents: .hourAndMinute)
            note(L("밤 정리는 그날 대화에서 빠진 기억을 넣고, 안 맞는 사실이나 오래 확인 안 된 진행(\(Int(AssistantLimits.progressRecheck / 86_400))일)·상태(\(Int(AssistantLimits.statusRecheck / 86_400))일)를 정리해. 메일·Notion·캘린더에서 온 건 비서가 닫고, 네가 말한 건 아침에 질문 하나로 물어. 일요일에는 주간 요약을 써.",
                   "The night pass adds what the day's talk left out and tidies facts that disagree or progress (\(Int(AssistantLimits.progressRecheck / 86_400)) days) and status (\(Int(AssistantLimits.statusRecheck / 86_400)) days) nobody confirmed: the assistant closes lines from mail, Notion or the calendar and asks one morning question about what you said. It writes a week summary on Sundays."))
        }.disabled(!editable)
    }

    private var watch: some View {
        group {
            Toggle(L("중요 메일 감시", "Watch for important mail"), isOn: bind(\.mailWatch))
            Stepper(L("메일 확인 주기 \(shown.mailMinutes)분", "Check mail every \(shown.mailMinutes) min"), value: bind(\.mailMinutes), in: AssistantLimits.mailMinutes, step: 5)
            HStack {
                TextField(L("중요 발신자와 단어, 쉼표로 구분", "Important senders and words, separated by commas"), text: $state.important)
                Button(L("저장", "Save")) { center.settings.important = state.important.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } }
            }
            Toggle(L("일정 변경 감시 (오늘·내일)", "Watch calendar changes (today, tomorrow)"), isOn: flag(\.calendarWatch))
            Toggle(L("작업 완료 알림", "Watch for finished jobs"), isOn: flag(\.jobWatch))
            Toggle(L("쿼터 리셋 전 작업 제안", "Suggest work before quota resets"), isOn: flag(\.quotaWatch))
            note(L("메일·일정은 앱이 직접 읽어서 기억해 (쿼터 0). 감시를 켜면 소화 단계가 '지금 알릴 것'이라고 할 때만 비서를 깨워. 메일 감시는 Notion·메시지 변화에도 적용돼.",
                   "The app reads mail and the calendar itself (no quota). With watching on, the assistant wakes only when the digest says it matters now. Mail watching covers Notion and message changes too."))
        }.disabled(!editable)
    }

    private var connect: some View {
        group {
            TextField(L("블록을 넣을 내 캘린더 이름 (AI Face에서 쓰기 허용)", "Personal calendar for blocks (write enabled in AI Face)"), text: text(\.calendarName))
            Divider()
            Text("Notion").font(.headline)
            row("Meeting Notes", [shown.meetingNotesSource, shown.meetingNotesTitle].compactMap { $0 }.joined(separator: " · "))
            row("To Do", [shown.todoSource, shown.todoTitle].compactMap { $0 }.joined(separator: " · "))
            HStack {
                Picker("", selection: $state.notionTarget) {
                    Text("Meeting Notes").tag("meeting")
                    Text("To Do").tag("todo")
                }.labelsHidden().fixedSize()
                TextField(L("Notion에서 찾기 (데이터베이스 이름)", "Search Notion (database name)"), text: $state.notionQuery).onSubmit(searchNotion)
                Button(L("Notion에서 고르기", "Pick from Notion"), action: searchNotion).disabled(state.notionBusy || state.notionQuery.isEmpty)
                if state.notionBusy { ProgressView().controlSize(.small) }
            }
            ForEach(state.notionResults, id: \.id) { result in
                HStack {
                    Text(result.title).lineLimit(1)
                    Text(result.kind).foregroundStyle(.secondary).font(.caption)
                    Spacer()
                    Button(L("이걸로", "Use this")) { pickNotion(result.id) }
                }
            }
            DisclosureGroup(L("ID 직접 입력", "Enter IDs directly")) {
                TextField(L("Meeting Notes 데이터 소스 ID", "Meeting Notes data source ID"), text: text(\.meetingNotesSource))
                TextField(L("Meeting Notes 제목 필드", "Meeting Notes title property"), text: text(\.meetingNotesTitle))
                TextField(L("To Do 데이터 소스 ID", "To Do data source ID"), text: text(\.todoSource))
                TextField(L("To Do 제목 필드", "To Do title property"), text: text(\.todoTitle))
            }
            Stepper(L("Notion 동기화 \(shown.notionEvery)분마다", "Sync Notion every \(shown.notionEvery) min"),
                    value: Binding(get: { shown.notionEvery }, set: { center.settings.notionMinutes = $0 }), in: AssistantLimits.notionMinutes, step: 15)
            Divider()
            Text(L("상황판에 넣을 출처", "Sources on the board")).font(.headline)
            ForEach(AssistantSource.allCases, id: \.self) { source in
                Toggle(source.title + (source == .messages ? L(" (사적 대화라 기본 끔)", " (private: off by default)") : ""), isOn: Binding(
                    get: { shown.synced.contains(source) },
                    set: { on in
                        var list = center.settings.synced.map(\.rawValue).filter { $0 != source.rawValue }
                        if on { list.append(source.rawValue) }
                        center.settings.sources = list
                    }))
            }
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

    private var limits: some View {
        group {
            Text(L("내가 정하는 것", "Yours to set")).font(.headline)
            DatePicker(L("푸시 금지 시작", "Mute push from"), selection: time(\.quietFrom), displayedComponents: .hourAndMinute)
            DatePicker(L("푸시 다시 켜기", "Resume push at"), selection: time(\.quietTo), displayedComponents: .hourAndMinute)
            Stepper(L("하루 자동 실행 최대 \(shown.dailyWakes)회", "Up to \(shown.dailyWakes) automatic turns a day"), value: bind(\.dailyWakes), in: AssistantLimits.dailyWakes)
            Stepper(L("메일 확인 \(shown.mailMinutes)분마다", "Mail every \(shown.mailMinutes) min"), value: bind(\.mailMinutes), in: AssistantLimits.mailMinutes, step: 5)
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
            if !shown.automatic.isEmpty {
                HStack {
                    Text(L("카드 없이 하는 루틴: ", "Routines without a card: ") + shown.automatic.joined(separator: ", "))
                    Spacer()
                    Button(L("모두 끄기", "Turn all off")) { center.settings.autoRoutines = [] }
                }
            }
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
        guard shown.synced.contains(source) || (source == .mail && shown.mailWatch) || (source == .calendar && shown.calendarWatch == true) else { return L("끔", "Off") }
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

    private func flag(_ key: WritableKeyPath<AssistantSettings, Bool?>) -> Binding<Bool> {
        Binding(get: { shown[keyPath: key] == true }, set: { center.settings[keyPath: key] = $0 })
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
    private func move(_ index: Int, by delta: Int) {
        var ids = center.orderedEngines.map(\.id)
        guard ids.indices.contains(index), ids.indices.contains(index + delta) else { return }
        ids.swapAt(index, index + delta)
        center.settings.engines = ids
    }
    private func pickFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        if panel.runModal() == .OK, let path = panel.url?.path, !center.settings.readFolders.contains(path) { center.settings.readFolders.append(path) }
    }

    // "Notion에서 고르기": the user's own search (not an assistant turn), then the picked database's data source and title field.
    private func searchNotion() {
        let query = state.notionQuery, window = state
        window.notionBusy = true; window.message = ""
        DispatchQueue.global(qos: .userInitiated).async {
            let result = AssistantApp.notion("notion-search", ["query": query, "page_size": 10, "max_highlight_length": 0])
            DispatchQueue.main.async {
                window.notionBusy = false
                switch result {
                case .failure: window.message = L("Notion 연결(설정 → MCP)을 확인해 줘.", "Check the Notion connection (Settings → MCP).")
                case .success(let text):
                    let object = AssistantApp.jsonPart(text) as? [String: Any]
                    window.notionResults = (object?["results"] as? [[String: Any]] ?? []).compactMap { row in
                        let title = row["title"] as? String ?? ""
                        if row["type"] as? String == "database", let id = row["id"] as? String { return (title, id, L("데이터베이스", "database")) }
                        if let parent = row["parent_data_source_url"] as? String { return ((row["path"] as? String) ?? title, parent, L("이 페이지의 DB", "this page's database")) }
                        return nil
                    }
                    if window.notionResults.isEmpty { window.message = L("데이터베이스를 찾지 못했어.", "No database found.") }
                }
            }
        }
    }
    private func pickNotion(_ id: String) {
        let window = state, target = state.notionTarget
        window.notionBusy = true
        DispatchQueue.global(qos: .userInitiated).async {
            var text = ""
            if case .success(let fetched) = AssistantApp.notion("notion-fetch", ["id": id]) { text = fetched }
            // A database answers with its data sources; the schema (title field) is on the data source itself.
            var source = text.range(of: #"collection://[0-9a-fA-F-]{36}"#, options: .regularExpression).map { String(text[$0].dropFirst(13)) }
            if let found = source, !text.replacingOccurrences(of: "\\\"", with: "\"").contains(#""type":"title""#), case .success(let schema) = AssistantApp.notion("notion-fetch", ["id": "collection://" + found]) {
                text = schema
            }
            if source == nil, id.hasPrefix("collection://") { source = String(id.dropFirst(13)) }
            let unescaped = text.replacingOccurrences(of: "\\\"", with: "\"")
            let title = unescaped.range(of: #""name":"[^"]+","type":"title""#, options: .regularExpression).map { match -> String in
                let piece = String(unescaped[match]).dropFirst(8)
                return String(piece.prefix { $0 != "\"" })
            }
            DispatchQueue.main.async {
                window.notionBusy = false
                guard let source, UUID(uuidString: source) != nil else { window.message = L("데이터 소스를 읽지 못했어.", "Could not read the data source."); return }
                if target == "meeting" {
                    AssistantCenter.shared.settings.meetingNotesSource = source
                    if let title { AssistantCenter.shared.settings.meetingNotesTitle = title }
                } else {
                    AssistantCenter.shared.settings.todoSource = source
                    if let title { AssistantCenter.shared.settings.todoTitle = title }
                }
                window.notionResults = []
                window.message = title == nil ? L("제목 필드는 직접 입력해 줘.", "Enter the title property yourself.") : ""
            }
        }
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
