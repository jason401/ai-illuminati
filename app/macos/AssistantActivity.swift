import AppKit
import SwiftUI
import AIAssistant
import AILocalization

private final class AssistantWebDisclosure: ObservableObject {
    @Published var expanded: Bool
    init(_ expanded: Bool) { self.expanded = expanded }
}

struct AssistantWebChip: View {
    let web: LaneWebActivity
    @StateObject private var disclosure: AssistantWebDisclosure

    init(web: LaneWebActivity, expanded: Bool = false) {
        self.web = web
        _disclosure = StateObject(wrappedValue: AssistantWebDisclosure(expanded))
    }

    private var expanded: Bool { disclosure.expanded }

    private var label: String {
        var lines: [String] = []
        if web.searchCount > 0 || web.fetchCount > 0 || !web.sources.isEmpty {
            lines.append(L("검색 \(web.searchCount) · 읽음 \(web.fetchCount)", "Searches \(web.searchCount) · Reads \(web.fetchCount)"))
        }
        if web.skippedCount > 0 {
            lines.append(L("못 연 링크 \(web.skippedCount)개", "Links not opened (\(web.skippedCount))"))
        }
        return lines.joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if web.sources.isEmpty && web.skippedURLs.isEmpty {
                chip(disclosure: false)
            } else {
                Button { disclosure.expanded.toggle() } label: { chip(disclosure: true) }
                    .buttonStyle(.plainHit)
                    .accessibilityValue(expanded ? L("펼침", "Expanded") : L("접힘", "Collapsed"))
            }
            if expanded {
                ForEach(Array(web.sources.enumerated()), id: \.offset) { _, source in
                    VStack(alignment: .leading, spacing: 1) {
                        let title = source.title.isEmpty ? source.url : source.title
                        if let url = URL(string: source.url), ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.host?.isEmpty == false {
                            Link(destination: url) { Text(verbatim: title) }.buttonStyle(.link)
                        } else {
                            Text(verbatim: title)
                        }
                        Text(verbatim: source.url).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
                ForEach(Array(web.skippedURLs.enumerated()), id: \.offset) { _, url in
                    Text(verbatim: url).foregroundStyle(.secondary).textSelection(.enabled)
                }
                if web.skippedCount > web.skippedURLs.count { Text("…").foregroundStyle(.secondary) }
            }
        }
        .font(.system(size: 12))
    }

    private func chip(disclosure: Bool) -> some View {
        HStack(spacing: 5) {
            Image(systemName: "magnifyingglass").accessibilityHidden(true)
            Text(label)
            if disclosure {
                Image(systemName: expanded ? "chevron.down" : "chevron.right")
                    .font(.system(size: 9, weight: .semibold)).accessibilityHidden(true)
            }
        }
        .foregroundStyle(.secondary).padding(.horizontal, 8).padding(.vertical, 4).frame(minHeight: 22)
        .background(Color.primary.opacity(0.06), in: Capsule())
    }
}

struct AssistantWebResearchChip: View {
    let number: Int
    let cancel: (() -> Void)?     // nil: not on the host Mac
    var body: some View {
        HStack(spacing: 5) {
            ProgressView().controlSize(.mini)
            Text(L("조사 중", "Researching") + " #\(number)")
            Text("·")
            Button(L("취소", "Cancel")) { cancel?() }.buttonStyle(.plainHit).frame(minHeight: 22).disabled(cancel == nil)
        }
        .font(.system(size: 12)).foregroundStyle(.secondary)
        .padding(.horizontal, 8).frame(minHeight: 22)
        .background(Color.primary.opacity(0.06), in: Capsule())
    }
}

// 활동: the assistant lane's right panel. One row per turn or digest (AIAssistant's runs/), a row opens its whole course:
// why it woke → what it read → the tools it used (input and result) → the result, the quiet ones' unsent answer too.
final class AssistantActivityState: ObservableObject {
    enum Filter: String, CaseIterable { case all, lane, quiet, failed }
    @Published var open = false
    @Published var day = AssistantStore.day(Date())
    @Published var filter = Filter.all
    @Published var hideChecks = true
    @Published var marked: Set<String> = []    // the runs of a folded lane line, lit when it opened the panel
    @Published var prompt: String?
    @Published var list: [AssistantRun] = []
    @Published var openTools: Set<Int> = []    // the detail's opened tool boxes and sections
    @Published var payloadOpen = false
    @Published var readsOpen = false
    @Published var selected: String? { didSet { if selected != oldValue { openTools = []; payloadOpen = false; readsOpen = false } } }

    func show(_ run: AssistantRun) {
        day = AssistantStore.day(run.started); selected = run.id; marked = []; open = true
    }
    func show(group: [AssistantRun]) {
        guard let first = group.first else { return }
        day = AssistantStore.day(first.started); selected = nil; filter = .all; marked = Set(group.map(\.id)); open = true
    }
}

enum AssistantActivityText {
    static func trigger(_ raw: String) -> String {
        switch raw {
        case "user": return L("내가 물어봄", "You asked")
        case "brief": return L("아침 정기", "Morning")
        case "evening": return L("저녁 정기", "Evening")
        case "night": return L("밤 정기", "Night")
        case "routine": return L("루틴", "Routine")
        case "wake": return L("스스로 깨움", "Own wake")
        case "mail": return L("새 메일", "New mail")
        case "todo": return L("작업 끝남", "Job finished")
        case "calendar": return L("일정 변경", "Calendar change")
        case "change": return L("변화 감지", "Change found")
        case "quota": return L("쿼터 리셋 전", "Before quota reset")
        case "digest": return L("메일·캘린더 확인", "Mail and calendar check")
        default: return raw
        }
    }
    static func outcome(_ run: AssistantRun, live: Bool) -> (String, Color) {
        switch run.outcome {
        case .answered: return (L("대답", "Answered"), .blue)
        case .brief: return (L("브리핑", "Brief"), .yellow)
        case .quiet: return (L("조용히 끝남", "Ended quietly"), .gray)
        case .failed: return (L("실패", "Failed"), .red)
        case .digest: return (L("확인", "Checked"), .purple)
        case .running: return live ? (L("진행 중", "Running"), .green) : (L("중단됨", "Interrupted"), .gray)
        }
    }
    static func duration(_ seconds: Double?) -> String? {
        guard let seconds else { return nil }
        if seconds < 1 { return String(format: L("%.1f초", "%.1f s"), seconds) }
        let s = Int(seconds.rounded())
        return s < 60 ? L("\(s)초", "\(s) s") : L("\(s / 60)분 \(s % 60)초", "\(s / 60) min \(s % 60) s")
    }
    static func bytes(_ count: Int) -> String { count < 1024 ? "\(count) B" : String(format: "%.1f KB", Double(count) / 1024) }
    static func firstLine(_ text: String?) -> String? {
        guard let text, !AssistantContext.isQuiet(text) else { return nil }
        return text.replacingOccurrences(of: "**", with: "").split(separator: "\n").first.map { String($0.prefix(80)) }
    }
    static func dayTitle(_ day: String) -> String {
        let today = AssistantStore.day(Date()), yesterday = AssistantStore.day(Date().addingTimeInterval(-86_400))
        let short = day.split(separator: "-").suffix(2).map { String(Int($0) ?? 0) }.joined(separator: "/")
        return day == today ? L("오늘 (\(short))", "Today (\(short))") : day == yesterday ? L("어제 (\(short))", "Yesterday (\(short))") : day
    }
    static let time: DateFormatter = { let f = DateFormatter(); f.dateFormat = "HH:mm"; return f }()
    static let seconds: DateFormatter = { let f = DateFormatter(); f.dateFormat = "HH:mm:ss"; return f }()
}

struct AssistantActivityPanel: View {
    @ObservedObject var center: AssistantCenter
    @ObservedObject var state: AssistantActivityState

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let id = state.selected, let run = state.list.first(where: { $0.id == id }) ?? center.run(id, day: state.day) {
                AssistantRunDetail(center: center, state: state, run: run)
            } else {
                header
                Divider()
                rows
            }
        }
        .frame(width: 340)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Color(nsColor: .underPageBackgroundColor).opacity(0.5))
        .onAppear(perform: reload)
        .onChange(of: state.day) { _ in reload() }
        .onChange(of: center.activityVersion) { _ in reload() }
        .onChange(of: center.liveRun) { _ in reload() }
        .sheet(isPresented: Binding(get: { state.prompt != nil }, set: { if !$0 { state.prompt = nil } })) {
            VStack(alignment: .leading) {
                Text(L("보낸 지시문", "Prompt sent")).font(.headline)
                ScrollView { Text(state.prompt ?? "").font(.system(.caption, design: .monospaced)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
                HStack { Spacer(); Button(L("닫기", "Close")) { state.prompt = nil }.keyboardShortcut(.cancelAction) }
            }
            .padding(16).frame(width: 640, height: 520)
        }
    }

    private func reload() { state.list = center.isOwner ? center.runs(day: state.day) : [] }

    private var checks: [AssistantRun] { state.list.filter { $0.kind == .digest } }
    private var shown: [AssistantRun] {
        state.list.filter { run in
            if state.hideChecks && run.kind == .digest && !state.marked.contains(run.id) { return false }
            switch state.filter {
            case .all: return true
            case .lane: return run.lane
            case .quiet: return run.outcome == .quiet
            case .failed: return run.outcome == .failed
            }
        }
    }
    private func count(_ filter: AssistantActivityState.Filter) -> Int {
        let base = state.list.filter { !(state.hideChecks && $0.kind == .digest) }
        switch filter {
        case .all: return base.count
        case .lane: return base.filter(\.lane).count
        case .quiet: return base.filter { $0.outcome == .quiet }.count
        case .failed: return base.filter { $0.outcome == .failed }.count
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(L("활동", "Activity")).font(.headline)
                Menu(AssistantActivityText.dayTitle(state.day)) {
                    ForEach(center.runDays().prefix(AssistantRun.keepDays + 1), id: \.self) { day in
                        Button(AssistantActivityText.dayTitle(day)) { state.day = day; state.marked = [] }
                    }
                }
                .fixedSize()
                Spacer()
                Button { state.open = false } label: { Image(systemName: "xmark").frame(width: 22, height: 22) }
                    .buttonStyle(.plainHit).help(L("닫기", "Close"))
            }
            HStack(spacing: 6) {
                ForEach(AssistantActivityState.Filter.allCases, id: \.self) { filter in
                    let names: [AssistantActivityState.Filter: String] = [.all: L("전체", "All"), .lane: L("말 건 것", "Spoke"),
                                                                          .quiet: L("조용히 끝남", "Quiet"), .failed: L("실패", "Failed")]
                    Button { state.filter = filter } label: {
                        Text("\(names[filter] ?? "") \(count(filter))").font(.caption)
                            .foregroundStyle(state.filter == filter ? Color.white : filter == .failed ? Color.red : Color.primary)
                            .padding(.horizontal, 9).frame(height: 22)
                            .background(state.filter == filter ? Color.accentColor : Color.secondary.opacity(0.15), in: Capsule())
                    }
                    .buttonStyle(.plainHit)
                }
            }
            if !checks.isEmpty {
                Toggle(isOn: $state.hideChecks) {
                    Text(L("메일·캘린더 확인 숨기기 (\(checks.count)개)", "Hide mail and calendar checks (\(checks.count))")).font(.caption)
                }
                .toggleStyle(.checkbox)
                let flips = AssistantCenter.flips(state.list)
                if flips > 0 {
                    Text(L("⚠ 판단 바뀜 \(flips)번: 같은 주제를 다르게 저장함", "⚠ Changed its mind \(flips) times on one subject"))
                        .font(.caption).foregroundStyle(.orange)
                        .help(L("메일·캘린더 확인이 같은 주제를 하루에 여러 번 다르게 저장했어. 숨겨 둬도 이 줄은 보여.",
                                "The checks saved one subject differently several times today. Shown even while checks are hidden."))
                }
            }
            if !center.shownSettings.logsActivity {
                Text(L("활동 기록이 꺼져 있어 (비서 설정).", "The activity log is off (assistant settings).")).font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(12)
    }

    @ViewBuilder private var rows: some View {
        if !center.isOwner {
            Text(L("기록은 \(center.owner?.name ?? "담당 Mac")에 있어. 그 Mac이나 iPhone에서 볼 수 있어.",
                   "The record is on \(center.owner?.name ?? "the host Mac"). Open it there or on the iPhone."))
                .font(.caption).foregroundStyle(.secondary).padding(12)
            Spacer()
        } else if shown.isEmpty {
            Text(L("이 날 기록이 없어.", "Nothing recorded this day.")).font(.caption).foregroundStyle(.secondary).padding(12)
            Spacer()
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(shown) { run in row(run).id(run.id) }
                        Text(L("한 줄 = 작업 하나 · 누르면 과정이 펼쳐짐 · \(AssistantRun.keepDays)일 보관",
                               "One row per task · click for its course · kept \(AssistantRun.keepDays) days"))
                            .font(.caption2).foregroundStyle(.tertiary).frame(maxWidth: .infinity).padding(.vertical, 12)
                    }
                    .padding(.horizontal, 6).padding(.vertical, 6)
                }
                .onAppear { if let first = shown.first(where: { state.marked.contains($0.id) }) { proxy.scrollTo(first.id, anchor: .top) } }
            }
        }
    }

    private func row(_ run: AssistantRun) -> some View {
        let live = center.liveRun?.id == run.id
        let (label, color) = AssistantActivityText.outcome(run, live: live)
        let title = [label, run.kind == .digest ? run.why.map { String($0.prefix(60)) }
                     : AssistantActivityText.firstLine(run.answer) ?? AssistantActivityText.firstLine(run.why) ?? (run.outcome == .quiet ? L("할 말 없음", "nothing to say") : nil)]
            .compactMap { $0 }.joined(separator: " · ")
        let sub = [AssistantActivityText.trigger(run.trigger), run.engine, run.tools.isEmpty ? nil : L("도구 \(run.tools.count)", "\(run.tools.count) tools"),
                   live ? nil : AssistantActivityText.duration(run.seconds)].compactMap { $0 }.joined(separator: " · ")
        return Button { state.selected = run.id } label: {
            HStack(alignment: .top, spacing: 9) {
                Circle().fill(color).frame(width: 8, height: 8).padding(.top, 5)
                Text(AssistantActivityText.time.string(from: run.started)).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).lineLimit(1).foregroundStyle(run.outcome == .failed ? Color.red : Color.primary)
                    HStack(spacing: 6) {
                        Text(sub).lineLimit(1).foregroundStyle(.secondary)
                        if run.outsideHeld { Text(L("⚠ 외부 입력", "⚠ Outside")).foregroundStyle(.orange) }
                        if run.refused > 0 { Text(L("거절 \(run.refused)", "\(run.refused) refused")).foregroundStyle(.orange) }
                    }
                    .font(.caption)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8).padding(.vertical, 7)
            .background(state.marked.contains(run.id) ? Color.accentColor.opacity(0.14) : Color.clear, in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plainHit)
    }
}

// One record: the four steps, then what it left and the raw record.
struct AssistantRunDetail: View {
    @ObservedObject var center: AssistantCenter
    @ObservedObject var state: AssistantActivityState
    let run: AssistantRun

    var body: some View {
        let live = center.liveRun?.id == run.id
        let (label, color) = AssistantActivityText.outcome(run, live: live)
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Button { state.selected = nil } label: { Label(L("활동", "Activity"), systemImage: "chevron.left") }
                        .buttonStyle(.link)
                    Text(AssistantActivityText.time.string(from: run.started) + " " + AssistantActivityText.trigger(run.trigger) + " → " + label)
                        .font(.headline)
                    tags(live: live)
                    step(1, L("깨어난 이유", "Why it woke"), .purple) {
                        Text(run.reason).textSelection(.enabled)
                        if let attempts = run.attempts, !attempts.isEmpty {
                            ForEach(attempts, id: \.self) { Text(L("먼저 실패: ", "Failed first: ") + $0).font(.caption).foregroundStyle(.red) }
                        }
                        if let payload = run.payload, payload != run.reason {
                            DisclosureGroup(isExpanded: $state.payloadOpen) {
                                Text(payload).font(.caption).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                            } label: { Text(run.trigger == "user" ? L("내가 쓴 말", "What you wrote") : L("받은 내용", "What came in")).font(.caption) }
                        }
                    }
                    step(2, L("읽은 것", "What it read"), .cyan) {
                        let lines = run.kind == .digest ? (run.changes ?? []) : run.reads
                        if lines.isEmpty { Text(L("기록 없음", "Not recorded")).foregroundStyle(.secondary) }
                        box {
                            ForEach(Array((state.readsOpen ? lines : Array(lines.prefix(5))).enumerated()), id: \.offset) { _, line in
                                Text(line).font(.caption).lineLimit(state.readsOpen ? nil : 1).textSelection(.enabled)
                            }
                            if lines.count > 5 {
                                Button(state.readsOpen ? L("접기", "Less") : L("펼치기 (\(lines.count))", "More (\(lines.count))")) { state.readsOpen.toggle() }
                                    .buttonStyle(.link).font(.caption)
                            }
                        }
                    }
                    step(3, L("쓴 도구 (\(run.tools.count))", "Tools used (\(run.tools.count))"), .green) {
                        if run.tools.isEmpty { Text(run.kind == .digest ? L("도구 없이 판단만 함", "No tools: judgment only") : L("없음", "None")).foregroundStyle(.secondary) }
                        ForEach(Array(run.tools.enumerated()), id: \.offset) { index, tool in toolBox(index, tool) }
                    }
                    step(4, L("결과 · ", "Result · ") + label, color, last: true) { result(live: live) }
                }
                .padding(14)
            }
            Divider()
            footer
        }
    }

    private func tags(live: Bool) -> some View {
        HStack(spacing: 6) {
            ForEach([run.engine, AssistantActivityText.seconds.string(from: run.started) + (AssistantActivityText.duration(run.seconds).map { " · " + $0 } ?? "")]
                .compactMap { $0 }, id: \.self) { tag in
                Text(tag).font(.caption).padding(.horizontal, 8).frame(height: 20).background(Color.secondary.opacity(0.15), in: Capsule())
            }
            // Orange only when outside writing held something back (a card, a refused call); a quiet read is a grey tag.
            if run.outsideHeld {
                Text(L("⚠ 외부 입력", "⚠ Outside input")).font(.caption).foregroundStyle(.orange).padding(.horizontal, 8).frame(height: 20)
                    .overlay(Capsule().stroke(Color.orange))
            } else if run.outside {
                Text(L("외부 글 읽음", "Read outside writing")).font(.caption).padding(.horizontal, 8).frame(height: 20)
                    .background(Color.secondary.opacity(0.15), in: Capsule())
            }
        }
    }

    private func step<Content: View>(_ number: Int, _ title: String, _ color: Color, last: Bool = false, @ViewBuilder _ content: () -> Content) -> some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(spacing: 0) {
                Circle().fill(color).frame(width: 12, height: 12).padding(.top, 3)
                if !last { Rectangle().fill(Color.secondary.opacity(0.3)).frame(width: 2).frame(maxHeight: .infinity) }
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("\(number) " + title).fontWeight(.semibold)
                content()
            }
            .padding(.bottom, last ? 0 : 6)
            Spacer(minLength: 0)
        }
    }

    private func box<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 4) { content() }
            .padding(9).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
    }

    private func toolBox(_ index: Int, _ tool: AssistantRun.Tool) -> some View {
        let open = state.openTools.contains(index)
        return box {
            Button { if open { state.openTools.remove(index) } else { state.openTools.insert(index) } } label: {
                HStack(spacing: 6) {
                    Text(tool.name).font(.caption.weight(.semibold))
                    Text(AssistantActivityText.seconds.string(from: tool.at) + " · " + (AssistantActivityText.duration(tool.seconds) ?? "")).font(.caption).foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    Image(systemName: open ? "chevron.up" : "chevron.down").font(.caption2).foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plainHit)
            labeled(L("넣은 값", "Input"), tool.input, open: open)
            labeled(L("결과", "Result"), tool.output.isEmpty ? L("(비어 있음)", "(empty)") : tool.output, open: open, failed: tool.failed)
        }
    }

    private func labeled(_ title: String, _ text: String, open: Bool, failed: Bool = false) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text(title).font(.caption).foregroundStyle(.secondary).frame(width: 44, alignment: .leading)
            Text(text).font(.caption.monospaced()).lineLimit(open ? nil : 2).textSelection(.enabled)
                .foregroundStyle(failed ? Color.red : Color.primary)
        }
    }

    @ViewBuilder private func result(live: Bool) -> some View {
        switch run.outcome {
        case .running:
            Text(live ? L("아직 진행 중이야.", "Still running.") : L("앱이 닫히거나 비서가 멈춰 끝을 기록하지 못했어.", "The app or the assistant stopped before the end was recorded."))
                .foregroundStyle(.secondary)
        case .quiet:
            Text(L("나한테 말 안 함", "Did not message you")).foregroundStyle(.secondary)
            if let answer = run.answer, !AssistantContext.isQuiet(answer) { box { Text(answer).font(.caption).textSelection(.enabled) } }
            else { Text(L("비서가 할 말 없음(QUIET)으로 끝냈어.", "The assistant ended with nothing to say (QUIET).")).font(.caption).foregroundStyle(.secondary) }
        case .failed:
            Text(run.why ?? L("이유 없음", "No reason")).foregroundStyle(.red).textSelection(.enabled)
            if let answer = run.answer { box { Text(answer).font(.caption).textSelection(.enabled) } }
        case .digest:
            if let why = run.why { Text(why).textSelection(.enabled) }
            if let facts = run.facts, !facts.isEmpty {
                box { ForEach(facts, id: \.self) { Text("• " + $0).font(.caption).textSelection(.enabled) } }
            } else { Text(L("저장한 사실 없음", "No facts saved")).font(.caption).foregroundStyle(.secondary) }
        case .answered, .brief:
            if let answer = run.answer { box { Text(answer).font(.caption).lineLimit(8).textSelection(.enabled) } }
            if run.message != nil {
                Button(L("대화에서 이 답 보기 ›", "See this answer in the lane ›")) { state.open = false; state.selected = nil }
                    .buttonStyle(.link).font(.caption)
            }
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 6) {
            let left = run.left.filter { $0.count > 0 }
            Text(L("이 작업이 남긴 것: ", "Left behind: ") + (left.isEmpty ? L("없음", "nothing") : left.map { "\($0.label) \($0.count)" }.joined(separator: " · ")))
                .font(.caption).foregroundStyle(.secondary)
            HStack(spacing: 14) {
                let day = AssistantStore.day(run.started)
                if let bytes = run.promptBytes, center.runPrompt(run.id, day: day) != nil {
                    Button(L("보낸 지시문 보기 (\(AssistantActivityText.bytes(bytes)))", "Prompt sent (\(AssistantActivityText.bytes(bytes)))")) {
                        state.prompt = center.runPrompt(run.id, day: day)
                    }
                }
                Button(L("기록 복사", "Copy record")) {
                    let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]; encoder.dateEncodingStrategy = .iso8601
                    if let data = try? encoder.encode(run) {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(String(decoding: data, as: UTF8.self), forType: .string)
                    }
                }
                Button(L("Finder에서 보기", "Show in Finder")) {
                    let file = center.store.root.appendingPathComponent("runs/\(day)/\(run.id).json")
                    NSWorkspace.shared.activateFileViewerSelecting([file])
                }
            }
            .buttonStyle(.link).font(.caption)
        }
        .padding(12)
    }
}

// The lane's live chip: what the assistant is doing now and for how long; a click opens its record.
struct AssistantLiveChip: View {
    let run: AssistantRun
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                HStack(spacing: 5) {
                    Circle().fill(Color.green).frame(width: 7, height: 7)
                    Text(AssistantActivityText.trigger(run.trigger) + L(" 중 · ", " · ") + (AssistantActivityText.duration(max(0, context.date.timeIntervalSince(run.started))) ?? ""))
                        .font(.caption).monospacedDigit()
                }
                .padding(.horizontal, 9).frame(height: 22)
                .background(Color.secondary.opacity(0.15), in: Capsule())
            }
        }
        .buttonStyle(.plainHit)
        .help(L("지금 하는 작업 보기", "See the running task"))
    }
}
