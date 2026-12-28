import SwiftUI
import AIAccounts
import AILocalization
import AIModels
import AIRuntime

// The title bar chip of a chat that a model on this Mac answers: its name and engine, the memory (the model's GB in
// green, used of all, orange or red under pressure) and how long until it leaves memory; while it answers, the Mac's
// GPU use (a number and the last 12 s) before the memory. A click opens the last 60 s and the memory. Not shown for
// cloud AIs, or once the model left memory. The GPU is read only while a chip needs it.

// The model's part, the other apps' part and what is free, as one bar the length of the Mac's memory.
public struct LocalMemoryBar: View {
    let memory: LocalLoad.Memory
    var height: CGFloat = 6
    public init(memory: LocalLoad.Memory, height: CGFloat = 6) { self.memory = memory; self.height = height }

    public static let modelColor = Color.green
    public static let othersColor = Color.secondary.opacity(0.55)
    public static let freeColor = Color.secondary.opacity(0.18)

    public var body: some View {
        GeometryReader { geo in
            let total = CGFloat(memory.total), width = geo.size.width
            HStack(spacing: 0) {
                Rectangle().fill(Self.modelColor).frame(width: width * CGFloat(memory.model) / total)
                Rectangle().fill(Self.othersColor).frame(width: width * CGFloat(Self.others(memory)) / total)
                Rectangle().fill(Self.freeColor)
            }
            .clipShape(RoundedRectangle(cornerRadius: height / 2))
        }
        .frame(height: height)
    }

    // The other apps' part: used less the model's.
    static func others(_ memory: LocalLoad.Memory) -> Int64 { max(0, memory.used - memory.model) }
    // "6.1" (GB, one decimal) and "18" for a whole Mac's memory.
    static func gb(_ bytes: Int64) -> String { String(format: "%.1f", Double(bytes) / 1_073_741_824) }
    static func wholeGB(_ bytes: Int64) -> String { String(Int((Double(bytes) / 1_073_741_824).rounded())) }
    // Minutes until the model leaves memory (rounded up), nil while it stays (answering, or no keep time).
    static func minutesLeft(_ until: Date?, now: Date = Date()) -> Int? {
        until.map { max(0, Int(($0.timeIntervalSince(now) / 60).rounded(.up))) }
    }

    // Normal green, warn orange, critical red.
    public static func color(_ pressure: LocalLoad.Pressure) -> Color {
        switch pressure {
        case .normal: return .green
        case .warn: return .orange
        case .critical: return .red
        }
    }
    public static func pressureTitle(_ pressure: LocalLoad.Pressure) -> String {
        switch pressure {
        case .normal: return L("압박 정상", "Pressure normal")
        case .warn: return L("압박 주의", "Pressure warning")
        case .critical: return L("압박 위험", "Pressure critical")
        }
    }
}

// (An ObservableObject: this Mac's Command Line Tools cannot build SwiftUI's @State macro.)
private final class LocalChipState: ObservableObject {
    @Published var open = false
    let key = UUID().uuidString   // this chip's ask for the GPU
}

// Redraws its view whenever this Mac's model, memory or GPU reading changes (ModelHub.watchLocalLoad).
private final class LocalLoadWatch: ObservableObject {
    private var token: AnyObject?
    init() { token = ModelHub.watchLocalLoad { [weak self] in self?.objectWillChange.send() } }
}

struct LocalChip: View {
    @ObservedObject var discussion: Discussion
    let compact: Bool
    @StateObject private var watch = LocalLoadWatch()
    @StateObject private var state = LocalChipState()

    var body: some View {
        let account = Self.account(in: discussion, discussion.current)
        let loaded = account.flatMap(ModelHub.localLoad(for:))
        let starting = loaded == nil && account != nil && discussion.running
        let answering = discussion.running && loaded?.answering == true
        Group {
            if let account, loaded != nil || starting {
                Button { state.open.toggle() } label: {
                    if !compact { chip(account, loaded, answering: answering, starting: starting) }
                    else { Image(systemName: "cpu").frame(width: 24, height: 22).foregroundColor(starting ? .orange : .green).accessibilityLabel(account.name) }
                }
                    .buttonStyle(.plainHit)
                    .help(L("이 채팅의 로컬 모델 · 메모리: 모델 몫(초록) · 사용/전체. 눌러서 GPU와 메모리 보기",
                            "This chat's local model · memory: its part (green) · used/total. Click for GPU and memory"))
                    .popover(isPresented: $state.open, arrowEdge: .bottom) { LocalChipDetail(account: account, answering: answering) }
            }
        }
        .onAppear { want(answering) }
        .onChange(of: answering) { want($0) }
        .onChange(of: state.open) { _ in want(answering) }
        .onDisappear { ModelHub.wantLocalGPU(false, by: state.key) }
    }

    // The model on this Mac a chat answers with: the last turn's reply when it is a local one (a cloud reply there:
    // none), else the entry picked for the chat or the one that answered last.
    static func account(in discussion: Discussion, _ chat: Conversation) -> Account? {
        let local = discussion.model.accounts.filter { $0.isLocal }
        guard !local.isEmpty else { return nil }
        if let turn = chat.turns.last {
            let speakers = turn.entries.reversed().map { ($0.accountID, $0.speaker) } + (turn.finalBy.map { [(nil, $0)] } ?? [])
            for (id, speaker) in speakers {
                if let found = local.first(where: { account in id.map { account.id == $0 } ?? (discussion.label(account) == speaker) }) { return found }
            }
            if !speakers.isEmpty { return nil }
        }
        let config = chat.configuration
        return [config?.soloAccountID, config?.lastSoloAccountID].compactMap { $0 }.lazy.compactMap { id in local.first { $0.id == id } }.first
    }

    private func want(_ answering: Bool) { ModelHub.wantLocalGPU(answering || state.open, by: state.key) }

    private var separator: some View { Rectangle().fill(Color.secondary.opacity(0.35)).frame(width: 1, height: 11) }

    private func chip(_ account: Account, _ loaded: LocalLoad?, answering: Bool, starting: Bool) -> some View {
        HStack(spacing: 5) {
            Circle().fill(starting ? Color.orange : Color.green).frame(width: 6, height: 6)
            // Illuminati: the model in memory, as the reply names it ("Illuminati · Gemma 4 E4B").
            Text(ModelHub.isLocalAI(account) ? Illuminati.name + " · " + (loaded?.title ?? ModelHub.pinnedLocalTitle(room: discussion.currentID) ?? "")
                                             : ModelHub.localTitle(account))
            if starting {
                Text(L("올리는 중", "loading")).foregroundColor(.secondary)
            } else {
                if answering {
                    separator
                    Text("GPU").foregroundColor(.secondary)
                    GPUGraph(samples: ModelHub.localGPU, seconds: 12, fill: false).frame(width: 44, height: 12)
                    Text(ModelHub.localGPU.last.map { "\(Int($0.percent.rounded()))%" } ?? "—").monospacedDigit().frame(minWidth: 30, alignment: .trailing)
                }
                if let memory = ModelHub.localLoad.memory {
                    separator
                    LocalMemoryBar(memory: memory, height: 5).frame(width: 26)
                    let tint = memory.pressure == .normal ? nil : LocalMemoryBar.color(memory.pressure)
                    (Text(LocalMemoryBar.gb(memory.model)).foregroundColor(tint ?? LocalMemoryBar.modelColor)
                     + Text(" · \(LocalMemoryBar.gb(memory.used))/\(LocalMemoryBar.wholeGB(memory.total))G").foregroundColor(tint ?? .primary))
                        .monospacedDigit()
                }
                if !answering {
                    separator
                    if let minutes = LocalMemoryBar.minutesLeft(loaded?.until) {
                        Text(L("\(minutes)분 뒤 내려감", "unloads in \(minutes) min")).foregroundColor(.secondary).monospacedDigit()
                    } else {
                        Text(L("대기", "idle")).foregroundColor(.secondary)
                    }
                }
            }
        }
        .font(.system(size: 11.5))
        .lineLimit(1)
        .padding(.horizontal, 8).frame(height: 22)
        .background(Capsule().fill(Color.green.opacity(0.12)))
        .fixedSize()
    }
}

// The popover: the GPU over the last 60 s and the memory line.
private struct LocalChipDetail: View {
    let account: Account
    let answering: Bool
    @StateObject private var watch = LocalLoadWatch()

    var body: some View {
        let load = ModelHub.localLoad, gpu = ModelHub.localGPU
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(ModelHub.localTitle(account)).font(.system(size: 13, weight: .semibold))
                Spacer(minLength: 12)
                if answering { Text(L("생성 중", "Answering")).font(.system(size: 11)).foregroundColor(.green) }
                else if let minutes = LocalMemoryBar.minutesLeft(load.until) {
                    Text(L("\(minutes)분 뒤 내려감", "Unloads in \(minutes) min")).font(.system(size: 11)).foregroundColor(.secondary)
                }
            }
            HStack {
                Text(L("GPU · Mac 전체", "GPU · whole Mac")).font(.system(size: 11)).foregroundColor(.secondary)
                Spacer()
                Text(gpu.last.map { "\(Int($0.percent.rounded()))%" } ?? "—").font(.system(size: 12, weight: .semibold).monospacedDigit())
            }
            GPUGraph(samples: gpu, seconds: 60, fill: true)
                .frame(height: 56)
                .background(RoundedRectangle(cornerRadius: 4).fill(Color.secondary.opacity(0.08)))
            HStack {
                Text(L("60초 전", "60 s ago")); Spacer(); Text(L("지금", "now"))
            }.font(.system(size: 10)).foregroundColor(.secondary)
            if let memory = load.memory {
                Divider()
                HStack(spacing: 8) {
                    Text(L("메모리", "Memory")).font(.system(size: 11)).foregroundColor(.secondary)
                    LocalMemoryBar(memory: memory).frame(width: 90)
                    (Text(LocalMemoryBar.gb(memory.model)).foregroundColor(LocalMemoryBar.modelColor)
                     + Text(" · \(LocalMemoryBar.gb(memory.used))/\(LocalMemoryBar.wholeGB(memory.total)) GB"))
                        .font(.system(size: 11).monospacedDigit())
                }
                Text(LocalMemoryBar.pressureTitle(memory.pressure)).font(.system(size: 10)).foregroundColor(LocalMemoryBar.color(memory.pressure))
            }
            Text(L("GPU는 Mac 전체 사용률이라 다른 앱 몫도 들어 있어요. 두 대 실행이면 이 Mac 값이에요.",
                   "The GPU number is the whole Mac's, other apps included. For two Macs it is this Mac's."))
                .font(.system(size: 10)).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .frame(width: 280)
    }
}

// GPU use over the last `seconds`, by time (a gap where nothing was read stays empty).
private struct GPUGraph: View {
    let samples: [(at: Date, percent: Double)]
    let seconds: TimeInterval
    let fill: Bool

    var body: some View {
        GeometryReader { geo in
            let now = Date(), w = geo.size.width, h = geo.size.height
            let points = samples.filter { now.timeIntervalSince($0.at) <= seconds }.map { sample in
                CGPoint(x: w * CGFloat(1 - now.timeIntervalSince(sample.at) / seconds), y: h * CGFloat(1 - sample.percent / 100))
            }
            if points.count > 1 {
                if fill {
                    Path { path in
                        path.move(to: CGPoint(x: points[0].x, y: h))
                        points.forEach { path.addLine(to: $0) }
                        path.addLine(to: CGPoint(x: points[points.count - 1].x, y: h))
                        path.closeSubpath()
                    }.fill(Color.green.opacity(0.25))
                }
                Path { path in path.addLines(points) }.stroke(Color.green, lineWidth: 1.5)
            }
        }
    }
}
