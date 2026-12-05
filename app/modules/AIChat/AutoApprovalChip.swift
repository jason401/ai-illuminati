import SwiftUI
import AILocalization
import AIAccounts
import AIProjects

// The approval timer (AutoApproval) in a chat's title bar, left of the linked folders (the user's wish, 2026-12-04): the same
// app-wide timer as Settings › AI settings › Auto-approve, so it can be switched on where a card shows up. Gray "Auto-approve"
// while off, accent with the time left while on. Never disabled while an AI answers: a waiting card is the moment to switch it on.
struct AutoApprovalChip: View {
    let room: UUID
    @AppStorage(AutoApproval.untilKey, store: .app) private var until: Double = 0
    @AppStorage(AutoApproval.choiceKey, store: .app) private var choice: Double = 0
    @ObservedObject private var permissions = PermissionRules.shared
    @StateObject private var panel = ChatPermissionPanel()

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            let remaining = until - context.date.timeIntervalSince1970
            Menu {
                // Same scope as the Settings card; switching on also settles cards that already waited 5 minutes, in any chat.
                Text(L("샌드박스 밖 명령·오래 걸리는 작업·등록된 프로젝트 명령·되돌릴 수 있는 질문·Claude 샌드박스 명령과 네트워크 카드만, 5분 동안 답이 없으면 앱이 허용 (모든 채팅)",
                       "Only cards for commands outside the sandbox, long jobs, registered project commands, undoable questions and Claude's sandbox command and network cards: allowed after 5 minutes without you (all chats)"))
                Text(L("폴더 밖 파일과 Codex가 샌드박스 밖에서 돌리려는 명령은 늘 직접 정해요", "Files outside the folders and commands Codex runs outside its sandbox always wait for you"))
                Text(L("켜면 이미 5분 넘게 기다린 카드는 바로 허용돼요", "Switching on allows cards that already waited 5 minutes at once"))
                Divider()
                Button((remaining > 0 ? "" : "✓ ") + L("끔", "Off")) { AutoApproval.stop() }
                ForEach(AutoApproval.choices, id: \.self) { seconds in
                    Button((remaining > 0 && choice == seconds ? "✓ " : "") + AutoApproval.hours(seconds)) { AutoApproval.start(seconds) }
                }
                Divider()
                let count = permissions.entries(room: room).count
                Button(L("이 채팅에서 허용한 것 \(count)개", "Allowed in this chat (\(count))")) {
                    DispatchQueue.main.async { panel.open = true }
                }
            } label: {
                Label(remaining > 0 ? L("자동 승인 · \(AutoApproval.left(remaining))", "Auto-approve · \(AutoApproval.left(remaining))") : L("자동 승인", "Auto-approve"),
                      systemImage: remaining > 0 ? "checkmark.shield.fill" : "checkmark.shield")
                    .font(.system(size: 12))
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .foregroundColor(remaining > 0 ? .accentColor : .secondary)   // on the menu, as the linked-folders menu
            .help(remaining > 0
                  ? L("자동 승인 켜짐: \(AutoApproval.left(remaining)) 남음. 샌드박스 밖 명령·프로젝트 명령·되돌릴 수 있는 질문 카드는 5분 동안 내 답이 없으면 앱이 허용해요. stable 배포, 메일·외부 MCP, 맥 조작, sudo·Keychain·git push 같은 명령은 항상 내가 정해요. 모든 채팅에 같이 적용돼요.",
                      "Auto-approve on: \(AutoApproval.left(remaining)) left. A card the app may settle is allowed after 5 minutes without you. Stable, mail and outside MCP tools, Mac control and commands like sudo, Keychain or git push always wait for you. Applies to every chat.")
                  : L("자동 승인 시간 정하기: 켜 둔 동안 샌드박스 밖 명령·프로젝트 명령·되돌릴 수 있는 질문 카드는 5분 동안 내 답이 없으면 앱이 허용해요. 켜면 이미 5분 넘게 기다린 카드는 바로 허용돼요. 모든 채팅에 같이 적용돼요.",
                      "Set the auto-approve time: while on, a card the app may settle is allowed after 5 minutes without you; switching on allows cards that already waited 5 minutes at once. Applies to every chat."))
            .accessibilityLabel(L("자동 승인", "Auto-approve"))
            .accessibilityValue(remaining > 0 ? L("켜짐, \(AutoApproval.left(remaining)) 남음", "On, \(AutoApproval.left(remaining)) left") : L("끔", "Off"))
        }
        .popover(isPresented: $panel.open, arrowEdge: .bottom) { ChatPermissionList(room: room) }
        .onChange(of: room) { _ in panel.open = false }
    }
}

private final class ChatPermissionPanel: ObservableObject { @Published var open = false }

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
