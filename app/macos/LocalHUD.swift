import Cocoa
import SwiftUI
import AIAccounts
import AILocalization
import AIRuntime
import AIChat

// What the menu shows of the model on this Mac (memory only; the GPU is in the chat window, LocalChip.swift):
// - the menu bar chip while one is in memory: [▮▮▯] 6.1 · 13.3/18G ×2 · 4m — the model's GB in green, then used of all,
//   two Macs, minutes until it leaves memory; orange or red under memory pressure. Settings → Appearance turns it off.
// - the panel's block: name, engine, answering or idle, the same bar per Mac (model, other apps, free) and Unload.
// - the engine tag beside each local entry (Ollama, MLX, MLX ×2, Server).
enum LocalHUD {
    static func menuTitle(_ loaded: LocalModel.Loaded, _ memory: LocalGauge.Memory?, answering: Bool) -> NSAttributedString {
        let font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        let text = NSMutableAttributedString(string: "  ", attributes: [.font: font])
        guard let memory else {
            text.append(NSAttributedString(string: loaded.title, attributes: [.font: font, .foregroundColor: NSColor.secondaryLabelColor]))
            return text
        }
        let tint: NSColor? = memory.pressure == .critical ? .systemRed : memory.pressure == .warn ? .systemOrange : nil
        let bar = NSTextAttachment()
        bar.image = barImage(memory)
        bar.bounds = CGRect(x: 0, y: (font.capHeight - 8) / 2, width: 30, height: 8)
        text.append(NSAttributedString(attachment: bar))
        text.append(NSAttributedString(string: " " + LocalGauge.gb(memory.model), attributes: [.font: font, .foregroundColor: tint ?? .systemGreen]))
        var rest = " · \(LocalGauge.gb(memory.used))/\(LocalGauge.wholeGB(memory.total))G"
        if loaded.pair { rest += " ×2" }
        if !answering, let minutes = LocalGauge.minutesLeft(loaded.until) { rest += " · " + L("\(minutes)분", "\(minutes)m") }
        text.append(NSAttributedString(string: rest, attributes: [.font: font, .foregroundColor: tint ?? .labelColor]))
        return text
    }

    // "Qwen3 8B · MLX — model 6.1 GB · used 13.3 / 18 GB · unloads in 4 min"
    static func tooltip(_ loaded: LocalModel.Loaded, _ memory: LocalGauge.Memory?, answering: Bool) -> String {
        var line = "\(loaded.title) · \(loaded.engine)"
        if let memory {
            line += L(" — 모델 \(LocalGauge.gb(memory.model)) GB · 사용 \(LocalGauge.gb(memory.used)) / \(LocalGauge.wholeGB(memory.total)) GB",
                      " — model \(LocalGauge.gb(memory.model)) GB · used \(LocalGauge.gb(memory.used)) / \(LocalGauge.wholeGB(memory.total)) GB")
            if memory.pressure != .normal { line += " · " + LocalMemoryBar.pressureTitle(memory.pressure) }
        }
        if loaded.pair { line += L(" (이 Mac 몫)", " (this Mac's part)") }
        if answering { line += L(" · 생성 중", " · answering") }
        else if let minutes = LocalGauge.minutesLeft(loaded.until) { line += L(" · \(minutes)분 뒤 내려감", " · unloads in \(minutes) min") }
        return line
    }

    // 30×8: the model (green), other apps (gray), free (light); drawn when shown, so it follows a light or dark menu bar.
    static func barImage(_ memory: LocalGauge.Memory) -> NSImage {
        NSImage(size: NSSize(width: 30, height: 8), flipped: false) { rect in
            let clip = NSBezierPath(roundedRect: rect, xRadius: 2, yRadius: 2)
            clip.addClip()
            NSColor.labelColor.withAlphaComponent(0.18).setFill()
            rect.fill()
            let total = CGFloat(memory.total)
            let model = rect.width * CGFloat(memory.model) / total, others = rect.width * CGFloat(memory.others) / total
            NSColor.labelColor.withAlphaComponent(0.5).setFill()
            NSRect(x: model, y: 0, width: others, height: rect.height).fill()
            NSColor.systemGreen.setFill()
            NSRect(x: 0, y: 0, width: model, height: rect.height).fill()
            return true
        }
    }
}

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
            LocalMemoryBar(memory: memory, height: 7)
            HStack(spacing: 8) {
                key(LocalMemoryBar.modelColor, L("모델 ", "Model ") + LocalGauge.gb(memory.model))
                key(LocalMemoryBar.othersColor, L("다른 앱 ", "Other apps ") + LocalGauge.gb(memory.others))
                key(LocalMemoryBar.freeColor, L("남음 ", "Free ") + LocalGauge.gb(memory.free) + " GB")
                Spacer(minLength: 4)
                if memory.swap >= 107_374_182 { Text("swap \(LocalGauge.gb(memory.swap)) GB").foregroundColor(.orange) }
                Text(LocalMemoryBar.pressureTitle(memory.pressure)).foregroundColor(LocalMemoryBar.color(memory.pressure))
            }
            .font(.system(size: 10).monospacedDigit()).lineLimit(1)
        }
        .help(L("사용 = Activity Monitor의 사용된 메모리(앱 + wired + 압축, 파일 캐시 제외). 다른 앱 = 사용 − 모델.",
                "Used = Activity Monitor's Memory Used (app + wired + compressed, no file cache). Other apps = used − model."))
    }

    private func key(_ color: Color, _ text: String) -> some View {
        HStack(spacing: 3) {
            RoundedRectangle(cornerRadius: 1.5).fill(color).frame(width: 7, height: 7)
            Text(text).foregroundColor(.secondary)
        }
    }
}
