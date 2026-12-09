import AppKit
import SwiftUI
import AIAssistant
import AILocalization

// SwiftUI's @State macro does not build with this Mac's Command Line Tools (see TokenStats.swift): small models instead.
final class AssistantRoutinesUI: ObservableObject {
    @Published var editing: AssistantRoutine?
    @Published var adding = false
    @Published var important = ""
    @Published var confirmRemove: AssistantRoutine?
}
final class AssistantRoutineDraft: ObservableObject {
    @Published var routine: AssistantRoutine
    @Published var words = ""
    @Published var problem = ""
    @Published var fixedOpen: Set<String> = []   // tools whose fixed-arguments field is shown
    init(_ routine: AssistantRoutine) { self.routine = routine; words = (routine.match ?? []).joined(separator: ", ") }
}
final class AssistantFeedDraft: ObservableObject {
    @Published var feed: AssistantFeed
    @Published var tools: [String: [String]] = [:]
    @Published var ignore = ""
    @Published var problem = ""
    @Published var preview: String?
    @Published var busy = false
    @Published var fields = ""
    init(_ feed: AssistantFeed) { self.feed = feed; ignore = (feed.ignore ?? []).joined(separator: "\n"); fields = (feed.fields ?? []).joined(separator: ", ") }
}
final class AssistantSourcesUI: ObservableObject { @Published var adding: AssistantFeed? }

// The assistant settings window's two lists: Routines (when the assistant wakes by itself and what it does) and Sources
// (what the app reads by itself). The rows, their checks and how often they run are AIAssistant's (AssistantRoutines.swift);
// here they are shown and edited. Another Mac shows the host's copy read only.
struct AssistantRoutinesPage: View {
    @ObservedObject var center: AssistantCenter
    @StateObject private var ui = AssistantRoutinesUI()

    private var shown: AssistantSettings { center.shownSettings }
    private var editable: Bool { center.running }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(L("비서가 혼자 깨어나 하는 일들이야. 행을 눌러 고치고, 직접 만들거나 템플릿에서 골라.",
                       "What the assistant wakes up for by itself. Click a row to edit; make your own or start from a template."))
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Menu(L("템플릿에서…", "From a template…")) {
                    ForEach(AssistantRoutine.templates, id: \.template) { template in
                        Button(template.name + " · " + template.whenText(minEvery: shown.minEvery)) { var copy = template; copy.id = AssistantRoutine.newID(); ui.editing = copy; ui.adding = true }
                    }
                }.fixedSize().disabled(!editable || shown.routineList.count >= AssistantLimits.routines)
                Button(L("+ 루틴 추가", "+ Add routine")) {
                    ui.editing = AssistantRoutine(name: "", instructions: ""); ui.adding = true
                }.disabled(!editable || shown.routineList.count >= AssistantLimits.routines)
            }
            ForEach(shown.routineList) { routine in row(routine) }
            Divider()
            let perDay = shown.routineList.reduce(0) { $0 + $1.perDay(minEvery: shown.minEvery) }
            Text(L("예상 자동 실행: 하루 약 \(Int(perDay.rounded()))회 (변화 루틴 제외) · 하루 상한 \(shown.dailyWakes)회 · 새 게 없으면 건너뛰는 루틴은 실제로 더 적어",
                   "Expected: about \(Int(perDay.rounded())) automatic turns a day (change routines not counted) · limit \(shown.dailyWakes) · routines that skip when nothing is new run fewer"))
                .font(.caption).foregroundStyle(perDay > Double(shown.dailyWakes) ? .orange : .secondary)
            Divider()
            Text(L("변화 루틴 공통", "For change routines")).font(.headline)
            HStack {
                TextField(L("항상 중요한 발신자와 단어, 쉼표로 구분", "Senders and words that always matter, separated by commas"), text: $ui.important)
                Button(L("저장", "Save")) {
                    center.settings.important = ui.important.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                }
            }
            note(L("소화 단계와 단어 규칙이 이 목록을 써. 루틴마다 따로 조건 단어를 줄 수도 있어 (그 단어가 들어간 줄은 소화 판단과 상관없이 깨움).",
                   "The digest and the word rules use this list. Each change routine can also have its own words (a line with one of them always wakes it)."))
            Divider()
            Text(L("앱 알림", "App alerts")).font(.headline)
            Toggle(L("작업 완료 알림", "Watch for finished jobs"), isOn: flag(\.jobWatch))
            Toggle(L("쿼터 리셋 전 작업 제안", "Suggest work before quota resets"), isOn: flag(\.quotaWatch))
        }
        .disabled(!editable)
        .onAppear { ui.important = shown.important.joined(separator: ", ") }
        .onChange(of: shown.important) { ui.important = $0.joined(separator: ", ") }
        .sheet(item: $ui.editing) { routine in
            AssistantRoutineEditor(center: center, routine: routine, isNew: ui.adding) { ui.editing = nil }
        }
        .confirmationDialog(L("이 루틴을 지울까?", "Remove this routine?"), isPresented: Binding(get: { ui.confirmRemove != nil }, set: { if !$0 { ui.confirmRemove = nil } }),
                            presenting: ui.confirmRemove) { routine in
            Button(L("지우기", "Remove"), role: .destructive) { remove(routine) }
        } message: { _ in Text(L("변경 기록에서 되돌릴 수 있어.", "You can undo it in Change history.")) }
    }

    private func row(_ routine: AssistantRoutine) -> some View {
        HStack(alignment: .top, spacing: 10) {
            if routine.isSystem {
                Image(systemName: "lock.fill").foregroundStyle(.secondary).frame(width: 22, height: 22)
                    .help(L("기억이 이 작업에 기대고 있어서 끌 수 없어. 시각은 바꿀 수 있어.", "Memory depends on it, so it cannot be turned off. Its time can change."))
            } else {
                Toggle("", isOn: Binding(get: { routine.on }, set: { on in update(routine.id) { $0.on = on } })).labelsHidden()
            }
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text(routine.name).fontWeight(.semibold).foregroundStyle(routine.on ? .primary : .secondary)
                    if routine.isSystem { Text(L("항상 켜짐", "Always on")).font(.caption).foregroundStyle(.secondary) }
                    if routine.autoWrites?.isEmpty == false { Text(L("카드 없이: ", "No card: ") + (routine.autoWrites ?? []).map(Self.autoTitle).joined(separator: ", ")).font(.caption).foregroundStyle(.orange) }
                    if !routine.toolList.isEmpty { Text(L("도구 \(routine.toolList.count)개", "\(routine.toolList.count) tools")).font(.caption).foregroundStyle(.orange).help(routine.toolList.joined(separator: "\n")) }
                }
                Text(routine.whenText(minEvery: shown.minEvery) + " · " + sourcesText(routine)).font(.caption).foregroundStyle(.secondary)
                if routine.isSystem {
                    Text(L("빠진 기억 넣기, 오래된 진행(\(Int(AssistantLimits.progressRecheck / 86_400))일)·상태(\(Int(AssistantLimits.statusRecheck / 86_400))일) 확인, 아침 질문 하나, 일요일 주간 요약",
                           "Adds what the day left out, checks progress (\(Int(AssistantLimits.progressRecheck / 86_400)) days) and status (\(Int(AssistantLimits.statusRecheck / 86_400)) days), one morning question, a week summary on Sundays"))
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer()
            Text(lastText(routine)).font(.caption).foregroundStyle(.secondary)
            Menu {
                Button(L("고치기", "Edit")) { ui.adding = false; ui.editing = routine }
                if !routine.isSystem {
                    Button(L("지금 한 번 실행", "Run once now")) { center.runNow(routine.id) }
                    Button(L("복제", "Duplicate")) { var copy = routine; copy.id = AssistantRoutine.newID(); copy.name += L(" 사본", " copy"); copy.on = false; ui.adding = true; ui.editing = copy }
                    Divider()
                    Button(L("지우기", "Remove"), role: .destructive) { ui.confirmRemove = routine }
                }
            } label: { Image(systemName: "ellipsis.circle") }
                .menuStyle(.borderlessButton).fixedSize().frame(minWidth: 22, minHeight: 22)
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .onTapGesture { ui.adding = false; ui.editing = routine }
    }

    private func sourcesText(_ routine: AssistantRoutine) -> String {
        let titles = routine.sources.compactMap(AssistantSource.init(rawValue:)).map(shown.title(of:))
        return titles.isEmpty ? L("상황판", "board") : titles.joined(separator: "·")
    }
    private func lastText(_ routine: AssistantRoutine) -> String {
        guard center.isOwner else { return "" }
        let ran = center.lastRun(routine.id), skipped = center.lastSkipped(routine.id)
        if let skipped, skipped > (ran ?? .distantPast) { return AssistantSettingsView.time(skipped) + L(" 건너뜀", " skipped") }
        return ran.map(AssistantSettingsView.time) ?? (routine.on ? "" : L("꺼짐", "off"))
    }
    static func autoTitle(_ kind: String) -> String {
        switch kind {
        case "calendar": return L("캘린더 블록", "calendar block")
        default: return kind
        }
    }
    private func update(_ id: String, _ change: (inout AssistantRoutine) -> Void) {
        var list = center.settings.routineList
        guard let i = list.firstIndex(where: { $0.id == id }) else { return }
        change(&list[i])
        center.settings.routines = list
    }
    private func remove(_ routine: AssistantRoutine) {
        guard !routine.isSystem else { return }
        center.settings.routines = center.settings.routineList.filter { $0.id != routine.id }
    }
    private func flag(_ key: WritableKeyPath<AssistantSettings, Bool?>) -> Binding<Bool> {
        Binding(get: { shown[keyPath: key] == true }, set: { center.settings[keyPath: key] = $0 })
    }
    private func note(_ text: String) -> some View { Text(text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
}

// One labeled line of the assistant's edit sheets. A Form sizes its label column to the longest label, so one long label
// squeezed every field into a thin strip; a fixed column keeps the routine kinds and the source sheet laid out alike.
struct AssistantEditRow<Content: View>: View {
    let label: String
    let top: CGFloat?   // rows whose first line has no text baseline (a text box, a grid of switches): top aligned, label moved down this much
    let content: Content
    init(_ label: String, top: CGFloat? = nil, @ViewBuilder content: () -> Content) { self.label = label; self.top = top; self.content = content() }
    var body: some View {
        HStack(alignment: top == nil ? .firstTextBaseline : .top, spacing: 10) {
            Text(label).frame(width: 84, alignment: .trailing).padding(.top, top ?? 0)
            VStack(alignment: .leading, spacing: 6) { content }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
func assistantEditNote(_ text: String) -> some View { Text(text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
func assistantEditGrid<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
    LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), alignment: .leading)], alignment: .leading, spacing: 6) { content() }
}

// One routine in a sheet. The window is the user's own hand, so saving applies at once (the change log keeps an undo).
struct AssistantRoutineEditor: View {
    @ObservedObject var center: AssistantCenter
    @StateObject private var draft: AssistantRoutineDraft
    let isNew: Bool
    let close: () -> Void
    private let original: AssistantRoutine
    init(center: AssistantCenter, routine: AssistantRoutine, isNew: Bool, close: @escaping () -> Void) {
        self.center = center; self.isNew = isNew; self.close = close; original = routine
        _draft = StateObject(wrappedValue: AssistantRoutineDraft(routine))
    }

    private var s: AssistantSettings { center.settings }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(isNew ? L("새 루틴", "New routine") : L("루틴 고치기", "Edit routine")).font(.title3.weight(.semibold))
            VStack(alignment: .leading, spacing: 10) {
                AssistantEditRow(L("이름", "Name")) { TextField(L("이름", "Name"), text: $draft.routine.name).labelsHidden() }
                if draft.routine.isSystem {
                    AssistantEditRow(L("시각", "Time")) {
                        DatePicker(L("시각", "Time"), selection: minutes(\.time), displayedComponents: .hourAndMinute).labelsHidden().fixedSize()
                        assistantEditNote(L("밤 요약·기억 정리는 앱이 정한 일이라 지시문과 켜기/끄기는 바꿀 수 없어. 그날 대화에서 빠진 기억을 넣고, 안 맞거나 오래 확인 안 된 사실을 정리하고, 아침에 물을 질문 하나를 남기고, 일요일에는 주간 요약을 써.",
                                            "The night pass is the app's own: its instructions and switch are fixed. It adds what the day's talk left out, tidies facts that disagree or nobody confirmed for long, leaves one question for the morning and writes a week summary on Sundays."))
                    }
                } else {
                    AssistantEditRow(L("언제", "When")) {
                        Picker(L("언제", "When"), selection: $draft.routine.when) {
                            Text(L("정해진 시각", "At a time")).tag(AssistantRoutine.When.daily)
                            Text(L("몇 시간마다", "Repeating")).tag(AssistantRoutine.When.every)
                            Text(L("변화가 있을 때", "On a change")).tag(AssistantRoutine.When.change)
                        }.pickerStyle(.segmented).labelsHidden()
                    }
                    whenFields
                    Divider()
                    sourcesField
                    AssistantEditRow(L("지시문", "Instructions"), top: 4) {
                        TextEditor(text: $draft.routine.instructions).font(.body).frame(minHeight: 90, maxHeight: 180)
                            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.primary.opacity(0.15)))
                        assistantEditNote(L("이 글은 네 말(지시)로 다뤄. 메일·메시지 내용은 데이터로만 읽어.", "This text counts as your own words; mail and message text is only data."))
                    }
                    Divider()
                    autoField
                    toolsField
                }
            }
            if !draft.problem.isEmpty { Text(draft.problem).foregroundStyle(.red).font(.caption) }
            HStack {
                if !isNew && !draft.routine.isSystem {
                    Button(L("지금 한 번 실행", "Run once now")) { center.runNow(draft.routine.id) }
                }
                Spacer()
                Button(L("취소", "Cancel"), action: close).keyboardShortcut(.cancelAction)
                Button(L("저장", "Save"), action: save).keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 560)
    }

    // The three kinds keep the same rows and label column; only what sits between When and Sources differs.
    @ViewBuilder private var whenFields: some View {
        switch draft.routine.when {
        case .daily:
            AssistantEditRow(L("시각", "Time")) { DatePicker(L("시각", "Time"), selection: minutes(\.time), displayedComponents: .hourAndMinute).labelsHidden().fixedSize() }
            AssistantEditRow(L("요일", "Days")) { daysField }
        case .every:
            AssistantEditRow(L("간격", "Every")) {
                Stepper(L("\(gapText)마다", "every \(gapText)"), value: Binding(get: { max(draft.routine.interval, s.minEvery) }, set: { draft.routine.every = $0 }),
                        in: s.minEvery...1440, step: s.minEvery >= 60 ? 60 : 10).fixedSize()
            }
            AssistantEditRow(L("시간대", "Hours")) {
                HStack(spacing: 6) {
                    DatePicker(L("시작", "From"), selection: minutes(\.start, { draft.routine.from = $0 }), displayedComponents: .hourAndMinute).labelsHidden().fixedSize()
                    Text("–").foregroundStyle(.secondary)
                    DatePicker(L("끝", "Until"), selection: minutes(\.end, { draft.routine.to = $0 }), displayedComponents: .hourAndMinute).labelsHidden().fixedSize()
                }
            }
            AssistantEditRow(L("요일", "Days")) {
                daysField
                assistantEditNote(L("하루 \(draft.routine.slots(s.minEvery).count)회", "\(draft.routine.slots(s.minEvery).count) runs a day"))
            }
        case .change:
            AssistantEditRow(L("조건 단어", "Words")) {
                TextField(L("예: Martin, deadline", "e.g. Martin, deadline"), text: $draft.words).labelsHidden()
                assistantEditNote(L("쉼표로 구분. 고른 출처에서 바뀐 줄이 이 단어를 담으면 바로 깨워. 비워 두면 소화 단계가 '지금 알릴 만하다'고 할 때만.",
                                    "Comma separated. A changed line in its sources with one of these words wakes it at once; left empty, only when the digest says it matters now."))
            }
        }
    }
    private var gapText: String {
        let step = max(draft.routine.interval, s.minEvery)
        return step % 60 == 0 ? L("\(step / 60)시간", "\(step / 60) h") : L("\(step)분", "\(step) min")
    }
    private var daysField: some View {
        let names = [L("일", "Sun"), L("월", "Mon"), L("화", "Tue"), L("수", "Wed"), L("목", "Thu"), L("금", "Fri"), L("토", "Sat")]
        return HStack(spacing: 4) {
            ForEach([2, 3, 4, 5, 6, 7, 1], id: \.self) { day in
                let on = draft.routine.dayList.contains(day)
                Button(names[day - 1]) {
                    var list = Set(draft.routine.dayList)
                    if on { list.remove(day) } else { list.insert(day) }
                    draft.routine.days = list.count == 7 ? nil : list.sorted()
                }
                .buttonStyle(.plainHit).frame(minWidth: 34, minHeight: 22)
                .background(on ? Color.accentColor : Color.primary.opacity(0.08), in: Capsule())
                .foregroundStyle(on ? Color.white : Color.primary)
            }
        }
    }
    private var sourcesField: some View {
        AssistantEditRow(L("볼 출처", "Sources"), top: 1) {
            // Every source, ready or not: one the app cannot read now is grey with why, and a tick on it waits for it.
            assistantEditGrid {
                ForEach(s.allSources, id: \.self) { source in
                    let state = AssistantApp.sourceState(source, s)
                    Toggle(s.title(of: source), isOn: Binding(get: { draft.routine.sources.contains(source.rawValue) }, set: { on in
                        draft.routine.sources.removeAll { $0 == source.rawValue }
                        if on { draft.routine.sources.append(source.rawValue) }
                    }))
                    .opacity(state.isReady ? 1 : 0.55)
                    .help(state.isReady ? "" : L("지금은 읽지 않음: ", "Not read now: ") + state.why)
                }
            }
            let waiting = draft.routine.sources.compactMap(AssistantSource.init(rawValue:)).filter { !AssistantApp.sourceState($0, s).isReady }
            if !waiting.isEmpty {
                Text(L("지금은 읽지 않음: ", "Not read now: ") + waiting.map { s.title(of: $0) + " (" + AssistantApp.sourceState($0, s).why + ")" }.joined(separator: ", "))
                    .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            assistantEditNote(draft.routine.when == .change ? L("이 출처에서 바뀐 줄만 봐.", "Only changed lines of these sources count.")
                              : L("지난 실행 뒤로 새로 생긴 줄만 턴에 들어가 (상황판은 항상 들어가). 비워 두면 상황판만 봐.",
                                  "Only lines new since the last run go into the turn (the board always does). Leave empty to use the board only."))
            if draft.routine.when != .change && !draft.routine.sources.isEmpty {
                Toggle(L("새 게 없으면 건너뛰기 (쿼터 아낌)", "Skip when they have nothing new (saves quota)"),
                       isOn: Binding(get: { draft.routine.skipQuiet == true }, set: { draft.routine.skipQuiet = $0 }))
            }
        }
    }
    private var autoField: some View {
        AssistantEditRow(L("카드 없이", "No card"), top: 1) {
            assistantEditGrid {
                ForEach(AssistantRoutine.autoOptions, id: \.self) { kind in
                    Toggle(AssistantRoutinesPage.autoTitle(kind), isOn: Binding(get: { draft.routine.autoWrites?.contains(kind) == true }, set: { on in
                        var list = (draft.routine.autoWrites ?? []).filter { $0 != kind }
                        if on { list.append(kind) }
                        draft.routine.autoWrites = list.isEmpty ? nil : list
                    }))
                }
            }
            Label(L("고르지 않은 쓰기는 카드로 와. 메시지 보내기·삭제는 항상 카드야. 고른 것은 메일·메시지를 읽은 턴에서도 바로 해.",
                    "Writes not chosen here come as cards; sending and deleting always do. The chosen ones run at once even in a turn that read mail or messages."),
                  systemImage: "lock.fill").font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    // The tools its turns use without a card: any tool of the table the assistant sees (outside servers, the app's calendar
    // and TODO writes), with why one would still ask (off, destructive and not ticked, changed since the tick), the user's
    // Always allow tick for a destructive one and its fixed arguments.
    private var toolsField: some View {
        let chosen = draft.routine.toolList
        let choices = AssistantApp.routineToolChoices().map { ($0.0, $0.1.filter { !chosen.contains($0) }) }.filter { !$0.1.isEmpty }
        return AssistantEditRow(L("도구", "Tools")) {
            Menu(L("도구 추가", "Add a tool")) {
                ForEach(choices, id: \.0) { group in
                    Menu(group.0) {
                        ForEach(group.1, id: \.self) { name in Button(name) { draft.routine.tools = chosen + [name] } }
                    }
                }
            }
            .fixedSize().disabled(choices.isEmpty || chosen.count >= AssistantRoutine.toolsMax)
            // Up to toolsMax rows: past four they scroll, so the sheet keeps Save on screen.
            let rows = VStack(alignment: .leading, spacing: 2) { ForEach(chosen, id: \.self) { name in toolRow(name, chosen: chosen) } }
            if chosen.count > 4 { ScrollView { rows }.frame(height: 4 * 26) } else { rows }
            assistantEditNote(L("이 루틴이 깨운 턴에서만, 메일을 읽은 뒤에도 묻지 않고 써. 꺼져 있던 도구는 저장할 때 '묻기'로 켜져 (다른 방은 계속 물어). 지우거나 덮어쓰는 도구는 매번 카드인데, '항상 허용'을 체크하면 이 루틴에서만 카드 없이 써 (서버가 도구를 바꾸면 다시 물어). MCP에서 '항상 허용'인 도구는 체크하지 않아도 메일을 안 읽은 턴에서는 바로 돌아. 📌 고정 인자를 적으면 그 값과 다른 호출은 카드로 와.",
                                "Only in turns this routine wakes, without asking even after reading mail. A tool that was off comes on as Ask when you save (other chats still ask). One that removes or overwrites asks each time unless you tick Always allow for this routine (it asks again if the server changes the tool). One set to Always allow in MCP runs at once anyway in a turn that read no mail. 📌 Fixed arguments: a call with other values comes as a card."))
        }
    }
    @ViewBuilder private func toolRow(_ name: String, chosen: [String]) -> some View {
        let option = draft.routine.option(name)
        let ticked = center.routineTrusts(name, option: option)
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text(name).font(.caption.monospaced()).lineLimit(1).truncationMode(.middle)
                if let note = center.routineToolNote(name, opens: !(isNew ? [] : original.toolList).contains(name), option: option) {
                    Text(note).font(.caption).foregroundStyle(ticked ? Color.secondary : Color.orange).lineLimit(1).help(note)
                }
                Spacer()
                // A tool the server marks destructive asks each time; only the user (never the assistant) trusts it here.
                if center.routineToolTrustable(name) {
                    Toggle(L("항상 허용", "Always allow"), isOn: Binding(get: { ticked }, set: { on in
                        draft.routine.setOption(name) { $0.trusted = on ? center.toolIdentity(name) : nil }
                    })).toggleStyle(.checkbox).controlSize(.small).font(.caption)
                        .help(L("이 루틴이 깨운 턴에서는 메일을 읽은 뒤에도 카드 없이 실행해. 다른 방과 다른 루틴은 계속 물어.",
                                "Runs without a card in turns this routine wakes, even after reading mail. Other chats and routines still ask."))
                }
                Button { if draft.fixedOpen.contains(name) { draft.fixedOpen.remove(name) } else { draft.fixedOpen.insert(name) } } label: {
                    Image(systemName: option?.fixedText == nil ? "pin" : "pin.fill").foregroundStyle(.secondary)
                }.buttonStyle(.plainHit).frame(width: 22, height: 22).help(L("고정 인자", "Fixed arguments"))
                Button {
                    let rest = chosen.filter { $0 != name }
                    draft.routine.tools = rest.isEmpty ? nil : rest
                    draft.routine.pruneOptions()
                } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                    .buttonStyle(.plainHit).frame(width: 22, height: 22).help(L("빼기", "Remove"))
            }
            if draft.fixedOpen.contains(name) || option?.fixedText != nil {
                TextField(L("고정 인자 JSON, 예: {\"parent\": {\"data_source_id\": \"…\"}}", "Fixed arguments JSON, e.g. {\"parent\": {\"data_source_id\": \"…\"}}"),
                          text: Binding(get: { option?.fixed ?? "" }, set: { text in draft.routine.setOption(name) { $0.fixed = text } }))
                    .font(.caption.monospaced()).textFieldStyle(.roundedBorder)
            }
        }
    }

    private func minutes(_ key: KeyPath<AssistantRoutine, Int>, _ set: ((Int) -> Void)? = nil) -> Binding<Date> {
        Binding(get: {
            let m = draft.routine[keyPath: key]
            return Calendar.current.date(bySettingHour: m / 60, minute: m % 60, second: 0, of: Date()) ?? Date()
        }, set: { date in
            let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
            let m = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
            if let set { set(m) } else if let writable = key as? WritableKeyPath<AssistantRoutine, Int> { draft.routine[keyPath: writable] = m }
        })
    }

    private func save() {
        var r = draft.routine
        r.name = r.name.trimmingCharacters(in: .whitespacesAndNewlines)
        r.instructions = r.instructions.trimmingCharacters(in: .whitespacesAndNewlines)
        if r.when == .change { r.match = draft.words.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } }
        if r.when == .every && r.every == nil { r.every = max(120, s.minEvery) }
        if r.when == .every { r.every = max(r.interval, s.minEvery) }
        if r.skipQuiet == true && (r.sources.isEmpty || r.when == .change) { r.skipQuiet = nil }
        if let why = r.problem(minEvery: s.minEvery, feeds: s.feedList) { draft.problem = why; return }
        var list = center.settings.routineList
        if let i = list.firstIndex(where: { $0.id == r.id }) { list[i] = r } else { list.append(r) }
        center.settings.routines = list
        center.openRoutineTools(r, old: isNew ? nil : original)
        close()
    }
}

// Sources: the five the app reads itself, and the ones the user added (an MCP server's read tool).
struct AssistantSourcesPage: View {
    @ObservedObject var center: AssistantCenter
    let syncLine: (AssistantSource) -> String
    @StateObject private var ui = AssistantSourcesUI()

    private var shown: AssistantSettings { center.shownSettings }
    private var editable: Bool { center.running }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(L("앱이 직접 읽어 (쿼터 0). 읽은 건 상황판과 루틴이 써.", "The app reads these itself (no quota). The board and routines use them.")).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button(L("지금 읽기", "Read now")) { center.syncNow() }
                Button(L("+ 출처 추가", "+ Add source")) { ui.adding = AssistantFeed(title: "", server: "", tool: "") }
                    .disabled(shown.feedList.count >= AssistantLimits.feeds)
            }
            // Three groups by what each needs: the app alone, AI Face, an outside server the user added. A source that cannot
            // be read now is grey with why and a way there; its tick stays and reading starts once it is ready.
            Text(L("앱 안", "In the app")).font(.headline)
            builtInRow(.todo)
            Text(L("AI Face 필요", "Needs AI Face")).font(.headline)
            ForEach(AssistantSource.builtIn.filter(\.viaFace), id: \.self) { builtInRow($0) }
            // Reads AI Face marks as sources (docs/AI_FACE.md): new ones appear here without an app update. One it no
            // longer lists stays only while ticked (grey, with where to turn it on).
            ForEach(faceRows, id: \.self) { builtInRow($0) }
            Stepper(L("메일 \(shown.mailMinutes)분마다", "Mail every \(shown.mailMinutes) min"),
                    value: Binding(get: { shown.mailMinutes }, set: { center.settings.mailMinutes = $0 }), in: AssistantLimits.mailMinutes, step: 5)
            Text(L("상황판에서 끈 출처라도 켜진 루틴이 고르면 읽어. 회색 줄은 체크해 둔 그대로 두고, 연결되면 그때부터 읽어.",
                   "A source off for the board is still read when a routine that is on uses it. A grey row keeps its tick and is read once it is connected."))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Divider()
            HStack {
                Text(L("직접 추가", "Added by you")).font(.headline)
                Spacer()
                Button(L("비서에게 부탁", "Ask the Assistant")) { askAssistant() }
                    .disabled(!center.enabled || !center.isOwner)
                    .help(L("비서가 연결된 서버에서 읽을 목록(Notion DB 등)을 찾아 출처 추가 카드로 올려.", "The assistant finds what to read on a connected server (a Notion database, …) and posts an add-source card."))
            }
            if shown.feedList.isEmpty {
                Text(L("아직 없어. Notion·Slack 같은 앱은 그 앱의 MCP 서버를 설정 → MCP에 먼저 연결하고 'All AIs + Assistant'로 둬. 그다음 '+ 출처 추가'로 읽기 도구를 고르거나 '비서에게 부탁'을 눌러.",
                       "None yet. For apps like Notion or Slack, connect their MCP server in Settings → MCP and set it to 'All AIs + Assistant'. Then pick its read tool with '+ Add source', or press 'Ask the Assistant'."))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            ForEach(shown.feedList) { feed in
                let state = AssistantApp.sourceState(feed.source, shown)
                HStack {
                    Toggle("", isOn: Binding(get: { feed.on }, set: { on in change(feed.id) { $0.on = on } })).labelsHidden()
                    VStack(alignment: .leading, spacing: 2) {
                        Text(feed.title).fontWeight(.semibold)
                        Text(feed.server + " · " + feed.tool + (feed.source.outside(in: shown) ? "" : L(" · 내 글", " · my own pages")) + (feed.arguments == "{}" ? "" : " · " + feed.arguments))
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    }
                    .opacity(state.isReady ? 1 : 0.55)
                    Spacer()
                    if state.isReady {
                        Stepper(L("\(feed.minutes)분", "\(feed.minutes) min"), value: Binding(get: { feed.minutes }, set: { m in change(feed.id) { $0.minutes = m } }),
                                in: AssistantLimits.feedMinutes, step: 5).fixedSize()
                        Text(syncLine(feed.source)).font(.caption).foregroundStyle(.secondary).lineLimit(1).frame(width: 170, alignment: .trailing)
                    } else {
                        waitingNote(state)
                    }
                    Button { ui.adding = feed } label: { Image(systemName: "pencil") }.buttonStyle(.plainHit).frame(minWidth: 22, minHeight: 22)
                    Button { remove(feed) } label: { Image(systemName: "minus.circle") }.buttonStyle(.plainHit).frame(minWidth: 22, minHeight: 22)
                }
            }
        }
        .disabled(!editable)
        .sheet(item: $ui.adding) { feed in AssistantFeedEditor(center: center, feed: feed, isNew: !shown.feedList.contains { $0.id == feed.id }) { ui.adding = nil } }
    }

    private var faceRows: [AssistantSource] {
        let listed = Set(FaceMarks.current().marks.sources.map(\.id))
        return AssistantSource.faceList().map(\.source).filter { listed.contains($0.faceID ?? "") || shown.synced.contains($0) }
    }
    @ViewBuilder private func builtInRow(_ source: AssistantSource) -> some View {
        let state = AssistantApp.sourceState(source, shown)
        HStack {
            Toggle(source.title + ([.messages, .kakao].contains(source) || source.faceSource?.personal == true ? L(" (사적 대화라 기본 끔)", " (private: off by default)") : ""), isOn: Binding(
                get: { shown.synced.contains(source) },
                set: { on in
                    var list = center.settings.synced.map(\.rawValue).filter { $0 != source.rawValue }
                    if on { list.append(source.rawValue) }
                    center.settings.sources = list
                }))
                .opacity(state.isReady ? 1 : 0.55)
            Spacer()
            if state.isReady {
                Text(period(source)).font(.caption).foregroundStyle(.secondary)
                Text(syncLine(source)).font(.caption).foregroundStyle(.secondary).lineLimit(1).frame(width: 200, alignment: .trailing)
            } else {
                waitingNote(state)
            }
        }
    }
    private func waitingNote(_ state: AssistantSourceState) -> some View {
        HStack(spacing: 6) {
            Text(state.why).font(.caption).foregroundStyle(.orange).lineLimit(1)
            if state != .kakaoOff && state != .faceToolOff {   // that switch is in AI Face's own settings
                Button(L("열기", "Open")) { AssistantApp.openMCPSettings() }.controlSize(.small)
                    .help(L("설정 → MCP", "Settings → MCP"))
            }
        }
    }
    // The user's own turn: the assistant may look around a connected server and post an add-source card (never adds one itself).
    private func askAssistant() {
        center.send(L("연결된 MCP 서버(Notion 같은 노트 앱이나 채팅 앱)에서 내가 상황판에 넣을 만한 목록(데이터베이스·폴더·대화방)을 찾아서, 고를 후보를 짧게 보여 줘. 내가 고르면 assistant_feed_add 카드로 올려 줘.",
                      "Look at my connected MCP servers (a notes app such as Notion, a chat app) for lists worth putting on the board (databases, folders, chats) and show me the candidates briefly. When I pick one, post it as an assistant_feed_add card."))
    }

    private func period(_ source: AssistantSource) -> String {
        switch source {
        case .calendar: return L("\(AssistantLimits.calendarMinutes)분", "\(AssistantLimits.calendarMinutes) min")
        case .mail: return L("\(shown.mailMinutes)분", "\(shown.mailMinutes) min")
        case .todo: return L("5분", "5 min")
        default: let m = source.faceSource?.minutes ?? 30; return L("\(m)분", "\(m) min")
        }
    }
    private func change(_ id: String, _ edit: (inout AssistantFeed) -> Void) {
        var list = center.settings.feedList
        guard let i = list.firstIndex(where: { $0.id == id }) else { return }
        edit(&list[i])
        center.settings.feeds = list
    }
    // Through the registry's write, so routines lose the source with it and one change history line undoes both.
    private func remove(_ feed: AssistantFeed) {
        var s = center.settings
        s.removeFeed(feed.id)
        center.settings = s
    }
}

struct AssistantFeedEditor: View {
    @ObservedObject var center: AssistantCenter
    @StateObject private var draft: AssistantFeedDraft
    let isNew: Bool
    let close: () -> Void
    init(center: AssistantCenter, feed: AssistantFeed, isNew: Bool, close: @escaping () -> Void) {
        self.center = center; self.isNew = isNew; self.close = close
        _draft = StateObject(wrappedValue: AssistantFeedDraft(feed))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(isNew ? L("출처 추가", "Add a source") : L("출처 고치기", "Edit source")).font(.title3.weight(.semibold))
            VStack(alignment: .leading, spacing: 10) {
                AssistantEditRow(L("이름", "Name")) { TextField(L("예: 카톡", "e.g. KakaoTalk"), text: $draft.feed.title).labelsHidden() }
                AssistantEditRow(L("① 서버", "① Server")) {
                    Picker(L("① 서버", "① Server"), selection: $draft.feed.server) {
                        Text(L("고르기", "Pick")).tag("")
                        ForEach(Set(draft.tools.keys + [draft.feed.server].filter { !$0.isEmpty }).sorted(), id: \.self) { Text($0).tag($0) }
                    }.labelsHidden()
                }
                AssistantEditRow(L("② 읽기 도구", "② Read tool")) {
                    Picker(L("② 읽기 도구", "② Read tool"), selection: $draft.feed.tool) {
                        Text(L("고르기", "Pick")).tag("")
                        ForEach(Set((draft.tools[draft.feed.server] ?? []) + [draft.feed.tool].filter { !$0.isEmpty }).sorted(), id: \.self) { Text($0).tag($0) }
                    }.labelsHidden().disabled(draft.feed.server.isEmpty)
                }
                AssistantEditRow(L("③ 인자", "③ Arguments"), top: 4) {
                    TextEditor(text: $draft.feed.arguments).font(.system(.body, design: .monospaced)).frame(minHeight: 50, maxHeight: 90)
                        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.primary.opacity(0.15)))
                    assistantEditNote(L("JSON, 매번 그대로 보냄.", "JSON, sent as is every time."))
                }
                AssistantEditRow(L("④ 미리 읽기", "④ Preview")) {
                    HStack {
                        Button(L("두 번 읽어 비교", "Read twice and compare")) { runPreview() }.disabled(draft.busy || draft.feed.server.isEmpty || draft.feed.tool.isEmpty)
                        if draft.busy { ProgressView().controlSize(.small) }
                    }
                }
                AssistantEditRow(L("뺄 패턴", "Leave out"), top: 4) {
                    TextEditor(text: $draft.ignore).font(.system(.body, design: .monospaced)).frame(minHeight: 40, maxHeight: 70)
                        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.primary.opacity(0.15)))
                    assistantEditNote(L("줄에서 뺄 정규식, 한 줄에 하나.", "Regular expressions to leave out of each line, one per line."))
                }
                AssistantEditRow(L("보일 칸", "Fields")) {
                    TextField(L("예: Name, createdTime (비우면 짧은 칸 전부)", "e.g. Name, createdTime (empty: all short fields)"), text: $draft.fields).labelsHidden()
                    assistantEditNote(L("JSON 답에서 한 줄에 넣을 칸, 이 순서대로. 쉼표로 나눠.", "The fields of a JSON answer each line shows, in this order, comma separated."))
                }
                AssistantEditRow(L("⑤ 주기", "⑤ Every")) {
                    Stepper(L("\(draft.feed.minutes)분마다 읽기", "read every \(draft.feed.minutes) min"), value: $draft.feed.minutes, in: AssistantLimits.feedMinutes, step: 5).fixedSize()
                }
            }
            if let preview = draft.preview { ScrollView { Text(preview).font(.system(.caption, design: .monospaced)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }.frame(maxHeight: 140) }
            if draft.tools.isEmpty {
                Text(L("비서가 볼 수 있는 연결된 서버의 읽기 도구가 없어. 설정 → MCP에서 서버를 연결하고 'All AIs + Assistant'로 둬.",
                       "No read tools of a connected server the assistant can see. Connect one in Settings → MCP and set it to 'All AIs + Assistant'."))
                    .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            if !draft.problem.isEmpty { Text(draft.problem).foregroundStyle(.red).font(.caption) }
            HStack {
                Spacer()
                Button(L("취소", "Cancel"), action: close).keyboardShortcut(.cancelAction)
                Button(L("저장", "Save"), action: save).keyboardShortcut(.defaultAction)
            }
        }
        .padding(20).frame(width: 560)
        .onAppear { draft.tools = AssistantApp.feedTools() }
    }

    private var edited: AssistantFeed {
        var f = draft.feed
        f.title = f.title.trimmingCharacters(in: .whitespaces)
        f.arguments = f.arguments.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "{}" : f.arguments.trimmingCharacters(in: .whitespacesAndNewlines)
        if let object = f.argumentObject, let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) { f.arguments = String(decoding: data, as: UTF8.self) }
        let patterns = draft.ignore.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        f.ignore = patterns.isEmpty ? nil : patterns
        let fields = draft.fields.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        f.fields = fields.isEmpty ? nil : fields
        return f
    }
    private func runPreview() {
        let f = edited
        if let why = f.problem(existing: []) { draft.problem = why; return }
        draft.busy = true; draft.problem = ""; draft.preview = nil
        DispatchQueue.global(qos: .userInitiated).async {
            let result = AssistantApp.previewFeed(f)
            DispatchQueue.main.async {
                draft.busy = false
                switch result {
                case .failure(.failed(let why)): draft.problem = why
                case .failure: draft.problem = L("읽지 못했어.", "Could not read.")
                case .success(let read):
                    var text = L("\(read.items.count)줄 읽음.", "\(read.items.count) lines read.")
                    if read.unstable.isEmpty { text += L(" 두 번 읽어 바뀐 줄 0개: 좋아.", " Two reads, 0 lines differ: good.") }
                    else { text += L(" ⚠ 두 번 읽는 사이 바뀐 줄 \(read.unstable.count)개: 매번 바뀌는 값(시각, 안 읽은 수)이 섞였으면 패턴으로 빼 줘.", " ⚠ \(read.unstable.count) lines differ between two reads: leave out values that change every read (times, unread counts) with a pattern.") }
                    text += "\n\n" + read.items.prefix(8).map { "- " + $0.text }.joined(separator: "\n")
                    if !read.unstable.isEmpty { text += "\n\n" + L("바뀐 줄:", "Differing lines:") + "\n" + read.unstable.prefix(5).map { "~ " + $0 }.joined(separator: "\n") }
                    draft.preview = text
                }
            }
        }
    }
    private func save() {
        let f = edited
        var list = center.settings.feedList
        if let why = f.problem(existing: list) { draft.problem = why; return }
        if let i = list.firstIndex(where: { $0.id == f.id }) { list[i] = f } else { list.append(f) }
        center.settings.feeds = list
        close()
    }
}
