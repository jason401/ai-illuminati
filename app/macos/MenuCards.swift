import Cocoa
import SwiftUI
import AIAccounts
import AILocalization
import AIRuntime
import AIChat

// The usage panel's account cards (UsagePanel.swift; ideas from CodexBar: usage bars, reset countdowns and an even-use guide).
// Each card: the account name and plan, then one line per limit:
//   5h  [██████████░░░░░|░░]  62%   ◔ Refills in 2h 13m
// - The bar is what is left; it turns orange under 30% and red under 10%.
// - The small tick on the bar is where you would be if you used the window evenly: a bar ending left
//   of the tick means you are using it faster than that pace.
// - The ring fills as the refill time comes closer; the text says when.

extension UsageWindow {
    // Fraction of the window already passed (0…1), from its length and the reset time.
    func elapsed(minutes: Double, now: Date = Date()) -> Double? {
        guard let resetsAt, resetsAt > now else { return nil }
        let remaining = resetsAt.timeIntervalSince(now) / 60
        return min(max(1 - remaining / minutes, 0), 1)
    }
}

enum UsageText {
    // A localized relative countdown, such as "Refills in 2h 13m" or "Refills in 2d 4h".
    static func refill(_ date: Date?, now: Date = Date()) -> String {
        guard let date else { return L("아직 안 씀", "Not used yet") }
        if date <= now { return L("충전됨", "Refilled") }
        let minutes = Int(date.timeIntervalSince(now) / 60)
        if minutes < 60 { return L("\(max(minutes, 1))분 후 충전", "Refills in \(max(minutes, 1))m") }
        if minutes < 24 * 60 {
            let h = minutes / 60, m = minutes % 60
            return m == 0 ? L("\(h)시간 후 충전", "Refills in \(h)h") : L("\(h)시간 \(m)분 후 충전", "Refills in \(h)h \(m)m")
        }
        let d = minutes / (24 * 60), h = (minutes % (24 * 60)) / 60
        return h == 0 ? L("\(d)일 후 충전", "Refills in \(d)d") : L("\(d)일 \(h)시간 후 충전", "Refills in \(d)d \(h)h")
    }

    static func tint(_ left: Double) -> Color {
        if left < 10 { return .red }
        if left < 30 { return .orange }
        return .primary
    }
}

struct UsageCard: View {
    let usage: AIUsage
    let title: String
    var loaded = false   // a local entry in memory now

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                if loaded { Circle().fill(Color.green).frame(width: 7, height: 7) }
                Text(title).font(.system(size: 13, weight: .semibold))
                    .foregroundColor(usage.account.map { $0.provider.color } ?? .primary)
                if let account = usage.account, account.provider == .ollama { EngineTag(text: LocalModel.engine(account)) }
                Spacer(minLength: 8)
                if let plan = planText { Text(plan).font(.caption).foregroundColor(.secondary).lineLimit(1) }
            }
            // Only the limits this plan has (Gemini has no 5-hour one; a school Claude plan no overall weekly one).
            if let w = usage.fiveHour { LimitLine(name: L("5시간", "5h"), window: w, minutes: 300) }
            if let w = usage.weekly { LimitLine(name: L("주간", "Week"), window: w, minutes: 7 * 24 * 60) }
            ForEach(usage.extras, id: \.self) { Text($0).font(.caption).foregroundColor(.secondary) }
            if let note = usage.note {
                Text(note).font(.caption).foregroundColor(usage.needsLogin ? .orange : .secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else if usage.fiveHour == nil && usage.weekly == nil {
                Text(L("확인 중…", "Checking…")).font(.caption).foregroundColor(.secondary)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .frame(width: MenuCardItem.width, alignment: .leading)
    }

    // "plus", "enterprise", … from the account details (never the email).
    private var planText: String? {
        guard let detail = usage.detail, !detail.isEmpty else { return nil }
        let parts = detail.components(separatedBy: " · ")
        return parts.count > 1 ? parts.last : (detail.contains("@") ? nil : detail)
    }
}

private struct LimitLine: View {
    let name: String
    let window: UsageWindow
    let minutes: Double

    var body: some View {
        let left = window.left()
        HStack(spacing: 8) {
            Text(name).font(.system(size: 11, weight: .medium)).foregroundColor(.secondary)
                .frame(width: 34, alignment: .leading)
            LeftBar(left: left, evenLeft: window.elapsed(minutes: minutes).map { 100 * (1 - $0) })
            Text("\(Int(left.rounded()))%")
                .font(.system(size: 11, weight: .semibold).monospacedDigit())
                .foregroundColor(UsageText.tint(left))
                .frame(width: 36, alignment: .trailing)
            RefillRing(progress: window.elapsed(minutes: minutes) ?? (window.resetsAt == nil ? 0 : 1))
            Text(UsageText.refill(window.resetsAt)).font(.system(size: 11)).foregroundColor(.secondary)
                .lineLimit(1).frame(width: 118, alignment: .leading)
        }
        .help(L("남은 양 \(Int(left.rounded()))% · ", "\(Int(left.rounded()))% left · ") + UsageText.refill(window.resetsAt))
    }
}

// What is left, as a rounded bar, with a tick where even use would be.
private struct LeftBar: View {
    let left: Double
    let evenLeft: Double?

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            ZStack(alignment: .leading) {
                Capsule().fill(Color.secondary.opacity(0.18))
                Capsule().fill(UsageText.tint(left).opacity(left < 30 ? 0.9 : 0.75))
                    .frame(width: max(left > 0 ? 4 : 0, width * left / 100))
                if let evenLeft {
                    Rectangle().fill(Color.primary.opacity(0.55))
                        .frame(width: 1.5, height: 10)
                        .offset(x: min(max(width * evenLeft / 100 - 0.75, 0), width - 1.5))
                }
            }
        }
        .frame(height: 6)
        .frame(maxWidth: .infinity)
    }
}

// A small ring that fills as the refill comes closer.
private struct RefillRing: View {
    let progress: Double
    var body: some View {
        ZStack {
            Circle().stroke(Color.secondary.opacity(0.25), lineWidth: 2)
            Circle().trim(from: 0, to: progress).stroke(Color.secondary, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .frame(width: 11, height: 11)
    }
}

enum MenuCardItem {
    static let width: CGFloat = 400   // the panel's width in the cards style
}

// A one-line explanation of the tick and ring, under the cards.
struct UsageLegend: View {
    var body: some View {
        HStack(spacing: 6) {
            Rectangle().fill(Color.primary.opacity(0.55)).frame(width: 1.5, height: 9)
            Text(L("고르게 쓸 때의 위치", "even-use pace")).font(.caption2).foregroundColor(.secondary)
            RefillRing(progress: 0.6).scaleEffect(0.8)
            Text(L("충전까지 지난 시간", "time toward refill")).font(.caption2).foregroundColor(.secondary)
            Spacer()
        }
        .padding(.horizontal, 14).padding(.vertical, 3)
        .frame(width: MenuCardItem.width, alignment: .leading)
    }
}

// Alternative presentations of the same readings; fetching and quota calculations stay unchanged.
// Compact rows: one row per account (resting on a row opens its details to the side),
// with a small column header and an AI title above each group.
enum ComparisonLayout {
    static let nameWidth: CGFloat = 58
    static let cellWidth: CGFloat = 132
    static let barWidth: CGFloat = 22
    static var width: CGFloat { 14 + nameWidth + 8 + cellWidth + 8 + cellWidth + 8 + 8 + 10 }
    static let font = Font.system(size: 11)
}

struct ComparisonHeader: View {
    var body: some View {
        HStack(spacing: 8) {
            Text(L("계정", "Account")).frame(width: ComparisonLayout.nameWidth, alignment: .leading)
            Text(L("5시간", "5h")).frame(width: ComparisonLayout.cellWidth, alignment: .leading)
            Text(L("주간", "Week")).frame(width: ComparisonLayout.cellWidth, alignment: .leading)
        }
        .font(.system(size: 10, weight: .medium)).foregroundColor(.secondary)
        .padding(.leading, 14).padding(.top, 4).padding(.bottom, 1)
        .frame(width: ComparisonLayout.width, alignment: .leading)
    }
}

// An AI's title over its accounts. Resting on it opens its color button to the side.
struct ComparisonGroupTitle: View {
    let provider: Account.Provider
    var body: some View {
        HStack(spacing: 4) {
            // Ollama and local servers share one title: one model is in memory at a time; each row says its engine.
            Text(provider == .ollama ? L("로컬", "Local") : provider.title).font(.system(size: 11, weight: .semibold)).foregroundColor(provider.color)
            Spacer()
            Image(systemName: "paintpalette").font(.system(size: 9)).foregroundColor(.secondary.opacity(0.6))
        }
        .padding(.leading, 14).padding(.trailing, 10).padding(.top, 5).padding(.bottom, 1)
        .frame(width: ComparisonLayout.width, alignment: .leading)
    }
}

struct ComparisonRow: View {
    let usage: AIUsage
    let style: AppModel.UsageMenuStyle
    var loaded = false   // a local entry in memory now

    var body: some View {
        if let account = usage.account, account.provider == .ollama { localRow(account) } else { limitsRow }
    }

    // A local entry has no limits: its name takes the 5h column too, and its engine the Week column.
    private func localRow(_ account: Account) -> some View {
        HStack(spacing: 8) {
            HStack(spacing: 3) {
                Text(accountName).lineLimit(1).truncationMode(.middle)
                if usage.needsLogin || usage.note != nil {
                    Image(systemName: "exclamationmark.circle").foregroundColor(.orange).font(.system(size: 10))
                }
            }
            .overlay(alignment: .leading) { if loaded { Circle().fill(Color.green).frame(width: 6, height: 6).offset(x: -10) } }
            .frame(width: ComparisonLayout.nameWidth + 8 + ComparisonLayout.cellWidth, alignment: .leading)
            EngineTag(text: LocalModel.engine(account)).frame(width: ComparisonLayout.cellWidth, alignment: .leading)
            Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundColor(.secondary)
        }
        .font(ComparisonLayout.font)
        .padding(.leading, 14).padding(.vertical, 3)
        .frame(width: ComparisonLayout.width, alignment: .leading)
    }

    private var limitsRow: some View {
        HStack(spacing: 8) {
            HStack(spacing: 3) {
                Text(accountName).lineLimit(1).truncationMode(.middle)
                if usage.needsLogin || usage.note != nil {
                    Image(systemName: "exclamationmark.circle").foregroundColor(.orange).font(.system(size: 10))
                }
            }
            .frame(width: ComparisonLayout.nameWidth, alignment: .leading)
            metric(usage.fiveHour, minutes: 300)
            metric(usage.weekly, minutes: 7 * 24 * 60)
            Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundColor(.secondary)
        }
        .font(ComparisonLayout.font)
        .padding(.leading, 14).padding(.vertical, 3)
        .frame(width: ComparisonLayout.width, alignment: .leading)
    }

    private var accountName: String {
        let full = usage.account?.name ?? usage.name
        // "Gemma 4 E4B (내 Mac)" → "Gemma 4 E4B", "Qwen3 · 두 대" → "Qwen3": the section says Local, the tag the engine.
        if let account = usage.account, account.provider == .ollama { return LocalModel.shortName(account) }
        guard let provider = usage.account?.provider, full.hasPrefix(provider.title) else { return full }
        let rest = String(full.dropFirst(provider.title.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        if rest.hasPrefix("("), rest.hasSuffix(")") { return String(rest.dropFirst().dropLast()) }
        return rest.isEmpty ? L("기본", "Default") : rest
    }

    @ViewBuilder private func metric(_ window: UsageWindow?, minutes: Double) -> some View {
        Group {
            if let w = window {
                let left = w.left()
                HStack(spacing: 4) {
                    if style != .compact { LeftBar(left: left, evenLeft: nil).frame(width: ComparisonLayout.barWidth) }
                    Text("\(Int(left.rounded()))%")
                        .font(.system(size: 11, weight: .semibold).monospacedDigit())
                        .foregroundColor(UsageText.tint(left))
                        .lineLimit(1).fixedSize()
                        .frame(width: 32, alignment: .trailing)
                    if style == .compact || style == .comparisonRings {
                        RefillRing(progress: w.elapsed(minutes: minutes) ?? (w.resetsAt == nil ? 0 : 1)).scaleEffect(0.85)
                    }
                    Text(Self.shortTime(w.resetsAt))
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundColor(.secondary).lineLimit(1).fixedSize()
                }
            } else {
                Text("—").foregroundColor(.secondary)
            }
        }
        .frame(width: ComparisonLayout.cellWidth, alignment: .leading)
    }

    static func shortTime(_ date: Date?) -> String {
        guard let date else { return "—" }
        let minutes = max(0, Int(ceil(date.timeIntervalSinceNow / 60)))
        if minutes == 0 { return L("곧", "now") }
        if minutes < 60 { return L("\(minutes)분", "\(minutes)m") }
        if minutes < 1440 {
            let h = minutes / 60, m = minutes % 60
            return m == 0 ? L("\(h)시간", "\(h)h") : L("\(h)시간\(m)분", "\(h)h \(m)m")
        }
        let d = minutes / 1440, h = minutes % 1440 / 60
        return h == 0 ? L("\(d)일", "\(d)d") : L("\(d)일\(h)시간", "\(d)d \(h)h")
    }
}

// Everything about one account, for the side panel: plan, each limit with the exact reset time, other limits, problems.
enum UsageDetail {
    static func lines(_ usage: AIUsage) -> [String] {
        let formatter = DateFormatter()
        formatter.locale = AppLanguage.current.locale
        formatter.dateStyle = .medium; formatter.timeStyle = .short
        var lines: [String] = [usage.account?.name ?? usage.name]
        if let detail = usage.detail { lines.append(detail) }
        for (title, window) in [(L("5시간", "5h"), usage.fiveHour), (L("주간", "Week"), usage.weekly)] {
            if let w = window {
                var line = title + L(" 잔여 ", " left ") + "\(Int(w.left().rounded()))%"
                if let date = w.resetsAt { line += L(" · 충전: ", " · Resets: ") + formatter.string(from: date) }
                lines.append(line)
            }
        }
        return lines + usage.extras + (usage.note.map { [$0] } ?? [])
    }
}
