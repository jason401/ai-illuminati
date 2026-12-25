import Cocoa
import SwiftUI
import AIAccounts
import AILocalization
import AIModels
import AIRuntime
import AIChat

// What the menu shows of the model on this Mac (memory only; the chat window's title chip has the GPU and the
// memory, LocalChip.swift):
// - the panel's block: name, engine, answering or idle, the same bar per Mac (model, other apps, free) and Unload.
// - the engine tag beside each local entry (Ollama, MLX, MLX ×2, Server).
struct EngineTag: View {
    let text: String
    var body: some View {
        Text(text).font(.system(size: 10, weight: .medium)).foregroundColor(.secondary)
            .padding(.horizontal, 6).padding(.vertical, 1)
            .background(Capsule().fill(Color.primary.opacity(0.1)))
            .fixedSize()
    }
}

// The panel's block for the model in memory.
struct LocalFooter {
    let title: String
    let engine: String
    let answering: Bool
    let minutes: Int?
    let here: LocalGauge.Memory?
    let pair: Bool
    let peer: LocalGauge.Memory?
    let peerFailed: Bool
    let peerName: String
}

struct LocalFooterView: View {
    let footer: LocalFooter

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Circle().fill(Color.green).frame(width: 7, height: 7)
                Text(footer.title).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                EngineTag(text: footer.engine)
                Spacer(minLength: 6)
                Text(state).font(.system(size: 11)).foregroundColor(footer.answering ? .green : .secondary).lineLimit(1)
            }
            if let here = footer.here { MemoryRow(name: L("이 Mac", "This Mac"), memory: here) }
            if footer.pair {
                if let peer = footer.peer { MemoryRow(name: L("상대 Mac", "Other Mac") + (footer.peerName.isEmpty ? "" : " · " + footer.peerName), memory: peer) }
                else {
                    Text(footer.peerFailed ? L("상대 Mac 메모리를 읽지 못했어요 (ssh)", "Could not read the other Mac's memory (ssh)")
                                           : L("상대 Mac 메모리 읽는 중…", "Reading the other Mac's memory…"))
                        .font(.system(size: 11)).foregroundColor(.secondary)
                }
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 3)
    }

    private var state: String {
        if footer.answering { return L("생성 중", "Answering") }
        guard let minutes = footer.minutes else { return L("대기", "Idle") }
        return L("대기 · \(minutes)분 뒤 내려감", "Idle · unloads in \(minutes) min")
    }
}

private struct MemoryRow: View {
    let name: String
    let memory: LocalGauge.Memory

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(name).lineLimit(1)
                Spacer()
                Text(L("사용 \(LocalGauge.gb(memory.used)) / \(LocalGauge.wholeGB(memory.total)) GB", "Used \(LocalGauge.gb(memory.used)) / \(LocalGauge.wholeGB(memory.total)) GB")).monospacedDigit()
            }
            .font(.system(size: 11)).foregroundColor(.secondary)
            LocalMemoryBar(memory: bar, height: 7)
            HStack(spacing: 8) {
                key(LocalMemoryBar.modelColor, L("모델 ", "Model ") + LocalGauge.gb(memory.model))
                key(LocalMemoryBar.othersColor, L("다른 앱 ", "Other apps ") + LocalGauge.gb(memory.others))
                key(LocalMemoryBar.freeColor, L("남음 ", "Free ") + LocalGauge.gb(memory.free) + " GB")
                Spacer(minLength: 4)
                if memory.swap >= 107_374_182 { Text("swap \(LocalGauge.gb(memory.swap)) GB").foregroundColor(.orange) }
                Text(LocalMemoryBar.pressureTitle(bar.pressure)).foregroundColor(LocalMemoryBar.color(bar.pressure))
            }
            .font(.system(size: 10).monospacedDigit()).lineLimit(1)
        }
        .help(L("사용 = Activity Monitor의 사용된 메모리(앱 + wired + 압축, 파일 캐시 제외). 다른 앱 = 사용 − 모델.",
                "Used = Activity Monitor's Memory Used (app + wired + compressed, no file cache). Other apps = used − model."))
    }

    // The chat's bar takes ModelHub's reading (LocalLoad, as ModelHub.localLoad makes it).
    private var bar: LocalLoad.Memory {
        LocalLoad.Memory(total: memory.total, used: memory.used, model: memory.model, free: memory.free, swap: memory.swap,
                         pressure: LocalLoad.Pressure(rawValue: memory.pressure.rawValue) ?? .normal)
    }

    private func key(_ color: Color, _ text: String) -> some View {
        HStack(spacing: 3) {
            RoundedRectangle(cornerRadius: 1.5).fill(color).frame(width: 7, height: 7)
            Text(text).foregroundColor(.secondary)
        }
    }
}
