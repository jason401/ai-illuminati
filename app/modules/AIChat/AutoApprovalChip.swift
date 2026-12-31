import SwiftUI
import AppKit
import AILocalization
import AIAccounts
import AIProjects

// Keep the full timer summary in help and VoiceOver. A waiting card is the moment to switch it on.
struct AutoApprovalChip: View {
    static func shortLeft(_ until: Double, now: Date) -> String? {
        let remaining = until - now.timeIntervalSince1970
        guard remaining > 0 else { return nil }
        if AutoApproval.endless(until) { return "∞" }
        let minutes = Int(ceil(remaining / 60))
        return minutes >= 60 ? "\((minutes + 59) / 60)h" : "\(minutes)m"
    }

    let room: UUID
    @AppStorage(AutoApproval.untilKey, store: .app) private var until: Double = 0
    @AppStorage(AutoApproval.choiceKey, store: .app) private var choice: Double = 0
    @AppStorage(AutoApproval.waitKey, store: .app) private var wait: Double = 300
    @AppStorage(AutoApproval.scopeKey, store: .app) private var scope: String = AutoApproval.Scope.safe.rawValue
    @ObservedObject private var permissions = PermissionRules.shared
    @ObservedObject private var center = ProjectCenter.shared
    @StateObject private var panel = ChatPermissionPanel()

    @ViewBuilder private func mark(_ left: String?) -> some View {
        if let left {
            Label(left, systemImage: "checkmark.shield.fill").font(.system(size: 12))
        } else {
            Image(systemName: "checkmark.shield").font(.system(size: 12))
        }
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            // The stored values redraw it; what it shows is what holds.
            let left = Self.shortLeft(self.until > 0 ? AutoApproval.untilSeconds : 0, now: context.date), on = left != nil
            let scope = self.scope.isEmpty ? "" : AutoApproval.scope.rawValue, wait = self.wait >= 0 ? AutoApproval.wait : 0
            Menu {
                Section(L("범위", "Scope")) {
                    Button((scope == AutoApproval.Scope.all.rawValue ? "✓ " : "") + L("전부 — 남기는 4개 빼고 다", "Everything — all but the 4 kept")) { AutoApproval.setScope(.all) }
                    Button((scope != AutoApproval.Scope.all.rawValue ? "✓ " : "") + L("안전한 것만", "Safe cards only")) { AutoApproval.setScope(.safe) }
                }
                Section(L("기다림", "Wait")) {
                    ForEach(AutoApproval.waits, id: \.self) { seconds in
                        Button((wait == seconds ? "✓ " : "") + AutoApproval.waitTitle(seconds) + (seconds < 1 ? L(" — 카드 없이 기록만", " — no card, only the log") : "")) { AutoApproval.setWait(seconds) }
                    }
                }
                Section(L("기간", "Length")) {
                    Button((on ? "" : "✓ ") + L("끔", "Off")) { AutoApproval.stop() }
                    ForEach(AutoApproval.choices + [AutoApproval.forever], id: \.self) { seconds in
                        Button((on && choice == seconds ? "✓ " : "") + AutoApproval.hours(seconds)) { AutoApproval.start(seconds) }
                    }
                }
                Divider()
                Button(L("최근 자동 승인 보기 (\(center.autoApproved.count))", "Recently auto-approved (\(center.autoApproved.count))")) {
                    DispatchQueue.main.async { panel.recent = true }
                }
                let count = permissions.entries(room: room).count
                Button(L("이 채팅에서 허용한 것 \(count)개", "Allowed in this chat (\(count))")) {
                    DispatchQueue.main.async { panel.open = true }
                }
                Divider()
                Text(L("남기는 4개: stable · 비밀번호 · 자기 창 · 디스크 지우기", "Always yours: stable · passwords · the app's own windows · wiping disks"))
                Text(L("켜면 이미 기다림보다 오래 기다린 카드는 바로 허용돼요 (모든 채팅)", "Switching on allows cards that already waited longer at once (all chats)"))
            } label: {
                mark(left)
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            // AppKit draws a borderless menu label in the toolbar's default color even with foregroundStyle.
            .opacity(0.02)
            .overlay {
                mark(left).foregroundColor(on ? .accentColor : .secondary)
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
            .help(on
                  ? L("자동 승인 켜짐: ", "Auto-approve on: ") + (AutoApproval.summary(now: context.date) ?? "")
                    + L(". 범위 안의 카드는 기다림 동안 내 답이 없으면 앱이 허용해요(바로: 카드 없이). stable 배포, sudo·Keychain 같은 비밀번호, 디스크 지우기는 항상 내가 정해요. 모든 채팅에 같이 적용돼요.",
                        ". A card in scope is allowed when you do not answer within the wait (at once: no card). Stable, passwords such as sudo or the Keychain, and wiping disks always wait for you. Applies to every chat.")
                  : L("자동 승인 정하기: 범위(안전한 것만·전부), 기다림(바로·1분·5분), 기간(1~8시간·끌 때까지). 모든 채팅에 같이 적용돼요.",
                      "Set up auto-approve: scope (safe cards only, everything), wait (at once, 1 or 5 min) and length (1 to 8 h, until turned off). Applies to every chat."))
            .accessibilityLabel(L("자동 승인", "Auto-approve"))
            .accessibilityValue(on ? L("켜짐, ", "On, ") + (AutoApproval.summary(now: context.date) ?? "") : L("끔", "Off"))
        }
        .popover(isPresented: $panel.open, arrowEdge: .bottom) { ChatPermissionList(room: room) }
        .popover(isPresented: $panel.recent, arrowEdge: .bottom) { AutoApprovedList() }
        .onChange(of: room) { _ in panel.open = false; panel.recent = false }
    }
}

// What the timer allowed since the app started, newest first, and the whole log (AutoApproval.logFile).
struct AutoApprovedList: View {
    @ObservedObject private var center = ProjectCenter.shared

    // The command of a command card, else the card's first line (an AI's question).
    static func line(_ detail: String) -> String {
        let lines = detail.split(separator: "\n").map(String.init)
        return lines.first { $0.hasPrefix("$ ") } ?? lines.first ?? ""
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(L("최근 자동 승인", "Recently auto-approved")).font(.headline)
            if center.autoApproved.isEmpty {
                Text(L("앱을 켠 뒤 자동으로 허용한 카드가 없어요.", "Nothing was auto-approved since the app started."))
                    .font(.system(size: 12)).foregroundColor(.secondary)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 5) {
                        ForEach(center.autoApproved) { request in
                            Text(request.created.formatted(date: .omitted, time: .shortened) + " · " + request.title + " · " + Self.line(request.detail))
                                .font(.system(size: 11)).foregroundColor(.secondary).lineLimit(2).truncationMode(.middle)
                                .frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                        }
                    }
                }
                .frame(maxHeight: 260)
            }
            Button(L("전체 기록 열기", "Open the whole log")) { Self.openLog() }
                .disabled(!FileManager.default.fileExists(atPath: AutoApproval.logFile.path))
        }
        .frame(width: 360, alignment: .leading)
        .padding(14)
    }

    static func openLog() {
        let file = AutoApproval.logFile
        guard FileManager.default.fileExists(atPath: file.path) else { return }
        NSWorkspace.shared.activateFileViewerSelecting([file])
    }
}

private final class ChatPermissionPanel: ObservableObject { @Published var open = false; @Published var recent = false }

struct ChatPermissionList: View {
    let room: UUID
    @ObservedObject private var permissions = PermissionRules.shared

    var body: some View {
        let rules = permissions.entries(room: room)
        VStack(alignment: .leading, spacing: 9) {
            Text(L("이 채팅에서 허용한 것", "Allowed in this chat")).font(.headline)
            if rules.isEmpty {
                Text(L("이 채팅에 저장된 허용 규칙이 없어요.", "This chat has no saved permission rules."))
                    .font(.system(size: 12)).foregroundColor(.secondary)
            } else {
                ViewThatFits(in: .vertical) {
                    rows(rules)
                    ScrollView { rows(rules) }
                }
                .frame(maxHeight: 240)
            }
        }
        .frame(width: 320, alignment: .leading)
        .padding(14)
    }

    private func rows(_ rules: [String]) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            ForEach(rules, id: \.self) { rule in
                HStack(alignment: .top, spacing: 8) {
                    Text(verbatim: rule).font(.system(size: 12, design: .monospaced))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    Button { permissions.revoke(rule, room: room) } label: {
                        Image(systemName: "trash").font(.system(size: 12)).frame(width: 22, height: 22)
                    }
                    .buttonStyle(.plainHit).foregroundColor(.secondary)
                    .help(L("규칙 삭제", "Remove rule"))
                    .accessibilityLabel(L("규칙 삭제: \(rule)", "Remove rule: \(rule)"))
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}
