import AppKit
import ApplicationServices
import CoreGraphics
import SwiftUI
import AIAccounts
import AILocalization
import AIChat
import AIRuntime

// Every AI's chat settings in one window: AIs down the side (models on this Mac too), settings across.
final class AISettingsWindow {
    static let shared = AISettingsWindow()
    private var window: NSWindow?

    func show(model: AppModel) {
        if window == nil {
            let host = NSHostingController(rootView: AISettingsGrid(model: model)
                .frame(minWidth: 640, idealWidth: 900, minHeight: 360, idealHeight: 760))
            let w = NSWindow(contentViewController: host)
            w.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            w.title = L("AI별 설정", "Settings by AI")
            w.setContentSize(NSSize(width: 900, height: 760))
            w.isReleasedWhenClosed = false
            w.center()
            window = w
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}

struct AISettingsGrid: View {
    @ObservedObject var model: AppModel
    @StateObject private var permissions = MacPermissionStatus()

    private enum Column: CaseIterable {
        case model, effort, auto, enterprise, pictures, menuBar, hands

        var title: String {
            switch self {
            case .model: return L("모델", "Model")
            case .effort: return L("생각 깊이", "Thinking")
            case .auto: return L("자동으로 부르기", "Picked automatically")
            case .enterprise: return L("엔터프라이즈", "Enterprise")
            case .pictures: return L("그림 담당", "Picture maker")
            case .menuBar: return L("메뉴바", "Menu bar")
            case .hands: return L("손 (파일 고치기)", "Hands (edit files)")
            }
        }
        var help: String {
            switch self {
            case .model: return L("이 AI가 답할 때 쓰는 모델. 자동은 그 CLI의 기본값이에요.", "The model this AI answers with. Auto is the CLI's default.")
            case .effort: return L("답하기 전에 얼마나 생각할지. 자동은 보통 중간, 프로젝트·TODO 작업·검수·회의·여러 의견·ask_ai는 높음, 다시 시도하거나 다른 AI가 도운 TODO와 1시간 넘게 잡고 나눈 TODO의 마무리는 아주 높음이에요. 목록은 이 AI의 모델이 받는 단계뿐이에요. 깊을수록 사용량과 시간이 늘어요. Gemini에서 모델을 고르면 그 모델 이름의 깊이를 따라요. 로컬 모델은 생각 켬·끔이고(gpt-oss는 낮음·중간·높음), 자동은 보통 채팅에선 꺼요.",
                                   "How much this AI thinks before answering. Auto is medium; high for project or TODO work, review, meetings, several views and ask_ai; extra high for a TODO retried or helped by another AI and for the finish of a split planned at an hour or more. The list holds only the levels this AI's model takes. Deeper uses more usage and time. A Gemini model you pick keeps the level in its name. Local models switch thinking on or off (gpt-oss: low, medium, high); Auto keeps it off in plain chats.")
            case .auto: return L("앱이 스스로 AI를 고를 때 후보가 돼요: 자동으로 답할 AI, 회의·여러 의견, ask_ai, 맡을 AI를 정하지 않은 프로젝트·TODO 작업. 꺼도 채팅에서 직접 고르거나 @로 부르면 답해요. Illuminati는 넉넉한 클라우드 AI 다음 순서고, 메모리에 모델이 들어갈 때만 뽑혀요.",
                                 "A candidate when the app picks by itself: who answers an automatic chat, meetings and several views, ask_ai, project or TODO work nobody was picked for. Off: still answers when picked in a chat or called with @. Illuminati comes after the cloud AIs with enough usage left, and only while a model fits in memory.")
            case .enterprise: return L("엔터프라이즈(학교·회사) 계정: 직접 잠근 Enterprise 방에는 이름이 같은 엔터프라이즈 계정과 내 Mac 모델만 참여해요.",
                                       "Enterprise (school or work) account: a chat you lock as Enterprise is answered only by Enterprise accounts of the same name and models on this Mac.")
            case .pictures: return L("켜 둔 AI가 다른 AI 대신 그림을 그려요. ChatGPT·Gemini는 이미지 생성 도구로 그리고(처음엔 켜져 있어요), Claude는 SVG로 그려요(처음엔 꺼져 있어요). 켜 둔 AI 중 사용량이 가장 많이 남은 쪽이 맡고, 못 그리면 다음 AI가 맡아요. 엔터프라이즈 방은 같은 조직의 AI에게만 맡겨요. 숫자가 정확해야 하는 그래프는 각 AI가 직접 그려요.\n\(Self.macPictures.ko)",
                                     "Checked AIs draw pictures for the other AIs. ChatGPT and Gemini use their image tool (checked at first); Claude draws SVG (unchecked at first). The checked AI with the most usage left draws; when it cannot, the next one does. In an Enterprise chat only one of its organization. Charts that must be exact are drawn by each AI.\n\(Self.macPictures.en)")
            case .menuBar: return L("메뉴바 사용량 표시에 이 계정을 보여요.", "Shows this account in the menu bar usage.")
            case .hands: return L("켜면 이 Mac 모델이 Claude·ChatGPT처럼 도구를 써서 일을 끝까지 해요: 파일 읽기·찾기(조건·Spotlight)·고치기, 등록된 테스트, 터미널(작성+실행 폴더에서), 웹 검색·페이지 읽기(웹 켬일 때), 앱의 다른 도구(기억·TODO·연결된 서비스). 같은 폴더 권한과 고치기 전 백업·되돌리기를 써요. 작은 모델(4B쯤)은 파일 읽기·찾기와 웹만 써요. 도구를 못 받는 모델은 답 하나만 해요. 처음부터 켜져 있어요.",
                                  "On: this Mac's model works like Claude and ChatGPT with tools until the task is done: reading, finding (by condition, Spotlight) and editing files, the registered test, a terminal (in Write + execute folders), web search and pages (with web on), and the app's other tools (memory, TODOs, connected services), with the same folder rules, backup and Undo. A small model (about 4B) only reads and finds files and uses the web. A model that takes no tools gives one reply. On at first.")
            }
        }

        // Illuminati's picture maker: where this Mac's picture model stands (ImageEngine.order).
        static let macPictures = (ko: "Illuminati: 이 Mac 그림 모델(Z-Image·Qwen-Image)의 순서. 마지막(기본): 사용량이 넉넉한 클라우드 그림 담당이 먼저, 모두 모자라거나 못 그리면 이 Mac이 그려요(무료, 1~3분, 그림 속 글자는 빠질 수 있어요). 먼저: 이 Mac이 먼저 그리고 못 그리면 클라우드가 그려요. 끔: /draw와 Illuminati 모델 메뉴에서 그림 모델을 고른 방만 이 Mac이 그려요.",
                                  en: "Illuminati: the place of this Mac's picture model (Z-Image, Qwen-Image). Last (default): the cloud picture makers with enough usage left draw first; when they all run low or fail, this Mac draws (free, one to three minutes, words in the picture may be missing). First: this Mac draws first and a cloud maker when it cannot. Off: this Mac draws only for /draw and in chats whose Illuminati model is a picture model.")
    }

    // Only the columns that apply to at least one AI in the list.
    private var columns: [Column] {
        Column.allCases.filter { column in model.accounts.contains { applies(column, $0) } }
    }

    private func applies(_ column: Column, _ account: Account) -> Bool {
        switch column {
        case .model: return account.isCloud || Illuminati.isIt(account)
        case .enterprise: return account.isCloud
        case .effort: return account.provider.traits.effort || !LocalThinking.levels(for: account).isEmpty
        case .auto: return Discussion.meets(account) || account.isLocal
        case .pictures: return true
        case .menuBar: return true
        case .hands: return account.isLocal
        }
    }

    var body: some View {
        ScrollView(.vertical) { content.padding(14) }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L("AI마다 채팅에서 어떻게 쓸지 한 곳에서 켜고 꺼요. 바꾸면 바로 저장돼요. 열 제목에 마우스를 올리면 설명이 나와요.",
                   "Switch how each AI is used in chats, all in one place. Changes save at once. Hover a column title for what it does."))
                .font(.system(size: 11)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if model.accounts.isEmpty {
                Text(L("계정이 없어요. 설정 → 계정에서 추가하세요.", "No accounts. Add one in Settings → Accounts."))
                    .foregroundStyle(.secondary).padding(16)
            } else {
                table {
                    Grid(alignment: .center, horizontalSpacing: 18, verticalSpacing: 8) {
                        GridRow {
                            Text(L("AI", "AI")).font(.system(size: 11, weight: .semibold)).gridColumnAlignment(.leading)
                            ForEach(columns, id: \.self) { column in
                                Text(column.title).font(.system(size: 11, weight: .semibold))
                                    .help(column.help)
                            }
                        }
                        Divider().gridCellUnsizedAxes(.horizontal)
                        ForEach(model.accounts, id: \.id) { account in
                            GridRow {
                                accountLabel(account)
                                ForEach(columns, id: \.self) { column in
                                    cell(column, account)
                                }
                            }
                        }
                    }
                }
            }
            HStack {
                Text(L("계정 추가·이름·순서·로그인은 설정 → 계정에서 해요.", "Add, rename, reorder and sign in under Settings → Accounts."))
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                Spacer()
                if !model.autoTeamPicks.isEmpty {
                    Button(L("자동으로 부르기 기본값으로", "Picked automatically: use default")) { model.autoTeamPicks = [:] }
                        .controlSize(.small)
                }
            }
            Divider().padding(.vertical, 4)
            if !model.accounts.isEmpty { capabilities }
            permissionRows
            if !model.accounts.isEmpty { orderTiers }
            Divider().padding(.vertical, 4)
            Text(L("모든 AI 공통", "For all AIs")).font(.system(size: 13, weight: .semibold))
            AICommonSettings(model: model).frame(maxWidth: 560, alignment: .leading)
        }
    }

    // The coordinator's order tier table (also in Settings → Chat): both follow the same saved value.
    private var orderTiers: some View {
        VStack(alignment: .leading, spacing: 6) {
            Divider().padding(.vertical, 4)
            Text(L("지시 단계표", "Order tiers")).font(.system(size: 13, weight: .semibold))
            Text(L("코디네이터가 지시를 맡길 때 단계(T1~T4)마다 쓸 모델과 thinking이에요. 새 모델이 나오면 칸을 눌러 “직접 입력…”으로 바로 넣을 수 있어요. 바꾸면 바로 저장돼요.",
                   "The model and thinking the coordinator uses for each order tier (T1–T4). When a new model comes out, open a cell and use “Custom…” to enter it. Changes save at once."))
                .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            OrderTierSettings(accounts: model.accounts)
                .background(Color(nsColor: .controlBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.primary.opacity(0.07)))
        }
    }

    private func table<Content: View>(@ViewBuilder _ rows: () -> Content) -> some View {
        ScrollView(.horizontal) { rows().padding(12) }
            .background(Color(nsColor: .controlBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.primary.opacity(0.07)))
    }

    private func accountLabel(_ account: Account) -> some View {
        HStack(spacing: 6) {
            Circle().fill(account.provider.color).frame(width: 8, height: 8)
            VStack(alignment: .leading, spacing: 1) {
                Text(account.name).lineLimit(1)
                Text(account.provider.title)
                    .font(.system(size: 10)).foregroundStyle(.secondary)
            }
        }
        .frame(minWidth: 150, alignment: .leading)
    }

    private var capabilities: some View {
        let columns = AICapability.allCases.filter { capability in model.accounts.contains { applies(capability, $0) } }
        return VStack(alignment: .leading, spacing: 6) {
            Text(L("AI가 쓸 수 있는 기능", "What AIs can use")).font(.system(size: 13, weight: .semibold))
            importedOff
            Text(L("AI마다 쓸 수 있는 기능을 정해요. 칸에 마우스를 올리면 설명이 나와요.",
                   "Choose what each AI can use. Hover over a cell for details."))
                .font(.system(size: 11)).foregroundStyle(.secondary)
            table {
                Grid(alignment: .center, horizontalSpacing: 18, verticalSpacing: 8) {
                    GridRow {
                        Text(L("AI", "AI")).font(.system(size: 11, weight: .semibold)).gridColumnAlignment(.leading)
                        ForEach(columns, id: \.self) { capability in
                            Text(capabilityTitle(capability)).font(.system(size: 11, weight: .semibold))
                                .help(capabilityHelp(capability))
                        }
                    }
                    Divider().gridCellUnsizedAxes(.horizontal)
                    ForEach(model.accounts, id: \.id) { account in
                        GridRow {
                            accountLabel(account)
                            ForEach(columns, id: \.self) { capability in
                                capabilityCell(capability, account)
                            }
                        }
                    }
                }
            }
        }
    }

    // Switches the old models had turned off came over off (Illuminati.migrateSettings): said once, with one switch for all.
    @ViewBuilder private var importedOff: some View {
        let imported = Illuminati.importedOff
        if !imported.isEmpty {
            HStack(spacing: 8) {
                Text(L("옛 모델 설정에서 가져온 끔: ", "Off from the old model settings: ") + imported.joined(separator: ", "))
                    .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Button(L("모두 켜기", "Turn All On")) { Illuminati.clearImportedOff(); model.objectWillChange.send() }
                    .controlSize(.small)
                Button(L("그대로 두기", "Keep Off")) { UserDefaults.app.removeObject(forKey: Illuminati.importedOffKey); model.objectWillChange.send() }
                    .controlSize(.small)
            }
        }
    }

    private func capabilityTitle(_ capability: AICapability) -> String { CapabilityRows.title(capability) }

    // Any Mac tool turns off the CLI's own session for that AI's answers, so screenshots never land in its history files.
    private var sessionNote: String {
        "\n" + L("화면 보기·마우스와 키보드·앱 열기 중 하나라도 쓸 수 있으면, 도구를 안 쓴 답도 CLI 세션을 이어 쓰거나 저장하지 않아요. 채팅은 이어지지만 이전 대화를 다시 보내서 사용량이 늘 수 있어요.",
                  "While View screen, Mouse & keyboard or Open apps is allowed, this AI's answers neither reuse nor save a CLI session, even when no tool is used. The chat goes on, but earlier messages are sent again, which can use more of your limits.")
    }

    private func capabilityHelp(_ capability: AICapability) -> String {
        switch capability {
        case .terminal: return L("실행이 허용된 채팅에서 AI가 터미널 명령을 써요.", "Lets the AI use terminal commands in chats that allow execution.")
        case .outside: return L("켬: 샌드박스 때문에 막히면(설치·네트워크·폴더 밖 쓰기) AI가 승인 카드로 샌드박스 밖 실행(run_outside_sandbox)이나 오래 걸리는 작업(job_start)을 요청해요. 허용하면 앱이 내 계정으로 실행해요(Git 인증 없음, rm은 휴지통). Claude·ChatGPT 자체의 승인 카드(명령·네트워크·폴더 밖 파일)와 기억한 허용 규칙도 이 스위치를 따라요. Claude·Codex가 자체 카드로 허용받은 명령도 Git 인증 없이 실행되고, rm은 실제 삭제예요. 끔: 요청하지 못하고, 이미 떠 있는 카드는 바로 닫혀요(다시 켜도 돌아오지 않아요). 이미 도는 작업은 그대로 보고 멈출 수 있어요. 터미널을 끄면 이것도 꺼져요.",
                                "On: when the sandbox blocks the AI (installs, network, writes outside its folders), it asks with an approval card to run the command outside the sandbox (run_outside_sandbox) or start a long job (job_start); if allowed, the app runs it as your user (no Git credentials, rm to the Trash). Claude's and ChatGPT's own approval cards (commands, network, files outside the folders) and remembered rules follow this switch too. Commands allowed on Claude’s or Codex’s own cards also run without Git credentials, with regular rm behavior. Off: it cannot ask, and a card already waiting closes at once (it does not come back when switched on again). Jobs already running can still be checked and stopped. Turning Terminal off turns this off too.")
        case .web: return L("AI의 웹 검색과 웹페이지 읽기 도구를 써요.", "Lets the AI use its web search and page reading tools.")
        case .screen: return L("이 Mac의 화면이나 창을 봐요.", "Views the screen or a window on this Mac.") + sessionNote
        case .input: return L("이 Mac에서 마우스와 키보드를 써요. ‘물어보기’는 답마다 앱별로 처음 한 번 카드로 물어요. 시스템 설정·키체인·터미널·IDE는 늘 물어보고, AI Illuminati 창과 비밀번호 칸은 늘 막아요. Esc로 멈춰요.",
                              "Uses the mouse and keyboard on this Mac. Ask shows a card the first time per app in each answer. Settings, Keychain, terminals and IDEs are always asked; AI Illuminati's windows and password fields are always refused. Press Esc to stop.")
                              + sessionNote
        case .apps: return L("이 Mac에서 앱이나 웹 주소를 열어요. ‘물어보기’는 답마다 앱별로 처음 한 번 물어요.",
                             "Opens apps or web addresses on this Mac. Ask asks the first time per app in each answer.")
                             + sessionNote
        case .chrome:
            return L("Claude in Chrome 확장으로 크롬을 써요(보이는 답에서만).", "Uses Chrome through the Claude in Chrome extension (in visible answers only).")
                + "\n" + (ChromeExtension.installed ? ChromeExtension.connectHint : ChromeExtension.installHint)
        case .userSettings:
            return L("~/.claude의 hooks·allow 규칙·개인 MCP를 이 Claude에도 써요. 켜면 내 hooks가 모든 도구 호출에 같이 돌고, 개인 MCP는 앱의 보호를 거치지 않아요. Enterprise 계정은 항상 꺼져 있어요.",
                     "Uses hooks, allow rules and personal MCP servers from ~/.claude with this Claude too. When on, your hooks run on every tool call and personal MCP servers bypass the app's protections. Always off for Enterprise accounts.")
        }
    }

    private func applies(_ capability: AICapability, _ account: Account) -> Bool { CapabilityRows.applies(capability, account) }

    @ViewBuilder private func capabilityCell(_ capability: AICapability, _ account: Account) -> some View {
        if applies(capability, account) {
            CapabilityMenu(account: account, capability: capability, title: capabilityTitle(capability),
                           help: capabilityHelp(capability) + enterpriseWarning(capability, account))
        } else {
            Text("—").foregroundStyle(.tertiary)
                .accessibilityLabel(L("해당 없음", "Not applicable"))
                .help(unavailableHelp(capability, account))
        }
    }

    private func enterpriseWarning(_ capability: AICapability, _ account: Account) -> String { CapabilityRows.enterpriseWarning(capability, account) }

    private func unavailableHelp(_ capability: AICapability, _ account: Account) -> String {
        if capability == .chrome { return L("크롬 연결은 Claude에서만 쓸 수 있어요.", "Chrome integration is available only for Claude.") }
        if capability == .userSettings { return L("내 Claude Code 설정은 Claude에서만 쓸 수 있어요.", "My Claude Code settings are available only for Claude.") }
        return L("로컬 모델은 이 기능을 쓸 수 없어요.", "This feature is unavailable for local models.")
    }

    private var permissionRows: some View {
        VStack(alignment: .leading, spacing: 6) {
            permissionRow(L("화면 기록", "Screen Recording"), granted: permissions.screen, pane: "Privacy_ScreenCapture",
                          request: permissions.didRequestScreen ? nil : permissions.requestScreen)
            permissionRow(L("손쉬운 사용", "Accessibility"), granted: permissions.accessibility, pane: "Privacy_Accessibility")
            if !permissions.screen {
                Text(L("화면 기록을 허용한 뒤 앱을 다시 시작해야 할 수 있어요.",
                       "You may need to restart the app after granting Screen Recording access."))
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .onAppear(perform: permissions.refresh)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in permissions.refresh() }
    }

    private func permissionRow(_ title: String, granted: Bool, pane: String,
                               request: (() -> Void)? = nil) -> some View {
        HStack(spacing: 8) {
            Text(title).fontWeight(.semibold)
            Text(granted ? L("허용됨", "Allowed") : L("허용 안 됨", "Not allowed")).foregroundStyle(.secondary)
            if !granted {
                if let request {
                    let requestTitle = L("권한 요청", "Request access")
                    Button(requestTitle, action: request)
                        .controlSize(.small)
                        .accessibilityLabel(title + " · " + requestTitle)
                }
                let buttonTitle = L("시스템 설정 열기", "Open System Settings")
                Button(buttonTitle) {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?\(pane)") {
                        NSWorkspace.shared.open(url)
                    }
                }
                .controlSize(.small)
                .accessibilityLabel(title + " · " + buttonTitle)
            }
        }
        .font(.system(size: 11))
    }

    @ViewBuilder private func cell(_ column: Column, _ account: Account) -> some View {
        if !applies(column, account) {
            Text("—").foregroundStyle(.tertiary)
        } else {
            switch column {
            case .model:
                if Illuminati.isIt(account) { IlluminatiModelMenu(model: model) } else { CloudModelMenu(account: account) }
            case .effort:
                if account.isLocal {
                    LocalThinkingMenu(account: account, small: true).help(LocalThinkingMenu.help)
                } else {
                    CloudEffortMenu(account: account).help(column.help)
                }
            case .auto:
                let off = account.isLocal && !model.localEnabled
                toggle(column, account, Binding(get: { Discussion.autoPicked(account, picks: model.autoTeamPicks) },
                                                set: { model.autoTeamPicks[account.id] = $0 }))
                    .disabled(off)
                    .help(off ? IlluminatiModelMenu.offNote : column.help)
            case .enterprise:
                toggle(column, account, Binding(get: { model.accounts.first { $0.id == account.id }?.isSchool ?? false },
                                                set: { model.setSchool(account.id, $0) }))
            case .pictures:
                if account.isLocal {
                    LocalPictureOrderMenu(title: account.name + " · " + column.title)
                        .disabled(!model.localEnabled)
                        .help(model.localEnabled ? column.help : IlluminatiModelMenu.offNote)
                } else {
                    toggle(column, account, Binding(get: { model.isPictureMaker(account) }, set: { model.setPictureMaker(account, $0) }))
                        .help(column.help)
                }
            case .menuBar:
                toggle(column, account, Binding(get: { !model.menuBarHidden.contains(account.id) },
                                                set: { on in if on { model.menuBarHidden.remove(account.id) } else { model.menuBarHidden.insert(account.id) } }))
            case .hands:
                toggle(column, account, Binding(get: { LocalHands.enabled(account) },
                                                set: { model.objectWillChange.send(); LocalHands.set($0, for: account) }))
                    .disabled(!model.localEnabled)
                    .help(model.localEnabled ? column.help : IlluminatiModelMenu.offNote)
            }
        }
    }

    private func toggle(_ column: Column, _ account: Account, _ isOn: Binding<Bool>) -> some View {
        Toggle(account.name + " · " + column.title, isOn: isOn)
            .labelsHidden().toggleStyle(.switch).controlSize(.small)
    }
}

// Illuminati's picture maker: Off · Last · First side by side, like Mouse & keyboard (ImageEngine.order). Without a picture
// model it still keeps the choice for when one is installed.
private struct LocalPictureOrderMenu: View {
    let title: String
    @StateObject private var state = LocalPictureOrderPick()

    var body: some View {
        Picker(title, selection: Binding(get: { state.order }, set: { state.order = $0; ImageEngine.order = $0 })) {
            ForEach(ImageEngine.Order.allCases, id: \.self) { Text(Self.name($0)).tag($0) }
        }
        .pickerStyle(.segmented).labelsHidden().fixedSize().controlSize(.small)
        .accessibilityLabel(title)
    }

    static func name(_ order: ImageEngine.Order) -> String {
        switch order {
        case .off: return L("끔", "Off")
        case .last: return L("마지막", "Last")
        case .first: return L("먼저", "First")
        }
    }
}

private final class LocalPictureOrderPick: ObservableObject {
    @Published var order = ImageEngine.order
}

private final class MacPermissionStatus: ObservableObject {
    @Published private(set) var screen = false
    @Published private(set) var accessibility = false
    @Published private(set) var didRequestScreen = false

    func requestScreen() {
        didRequestScreen = true
        _ = CGRequestScreenCaptureAccess()
        refresh()
    }

    func refresh() {
        screen = CGPreflightScreenCaptureAccess()
        accessibility = AXIsProcessTrusted()
    }
}

// Settings by AI's words and rules for one capability, shared with the phone's 권한 screen (PhonePermissions).
enum CapabilityRows {
    static func title(_ capability: AICapability) -> String {
        switch capability {
        case .terminal: return L("터미널", "Terminal")
        case .outside: return L("샌드박스 밖", "Outside sandbox")
        case .web: return L("인터넷", "Web")
        case .screen: return L("화면 보기", "View screen")
        case .input: return L("마우스·키보드", "Mouse & keyboard")
        case .apps: return L("앱 열기", "Open apps")
        case .chrome: return L("Claude in Chrome", "Claude in Chrome")   // the extension, not the "chrome" MCP server
        case .userSettings: return L("내 Claude Code 설정", "My Claude Code settings")
        }
    }

    static func applies(_ capability: AICapability, _ account: Account) -> Bool {
        switch capability {
        case .terminal, .outside, .screen, .input, .apps: return account.isCloud || Illuminati.isIt(account)
        case .web: return true
        case .chrome: return account.provider == .claude
        case .userSettings: return account.provider.traits.userSettings
        }
    }

    static func enterpriseWarning(_ capability: AICapability, _ account: Account) -> String {
        guard account.isSchool else { return "" }
        switch capability {
        case .screen:
            return "\n" + L("화면 내용이 학교·회사 계정으로 보내져요.", "Screen content is sent to your school or work account.")
        case .input:
            return "\n" + L("화면을 보며 조작할 때 화면 내용이 학교·회사 계정으로 보내져요.",
                            "When the AI views your screen to control it, screen content is sent to your school or work account.")
        case .chrome:
            return "\n" + L("크롬에서 읽은 페이지 내용이 학교·회사 계정으로 보내져요.",
                            "Page content read in Chrome is sent to your school or work account.")
        case .terminal, .outside, .web, .apps, .userSettings: return ""
        }
    }

    // Chrome has no "ask": the extension asks per site itself. Viewing the screen has none yet (MacControl gives it only on "on").
    static func choices(_ capability: AICapability) -> [CapabilityRule] {
        capability == .input || capability == .apps ? CapabilityRule.allCases : [.off, .on]
    }
    // A saved "ask" for a two-choice capability counts as its effective value (on for the terminal, outside and web; else off).
    static func rule(_ account: Account, _ capability: AICapability) -> CapabilityRule {
        let rule = AICapabilities.rule(account, capability)
        let onOff = capability == .terminal || capability == .outside || capability == .web
        let asks = capability == .input || capability == .apps
        return rule != .ask || asks ? rule : onOff ? .on : .off
    }
    static func ruleTitle(_ rule: CapabilityRule) -> String {
        switch rule {
        case .off: return L("끔", "Off")
        case .ask: return L("물어보기", "Ask")
        case .on: return L("켬", "On")
        }
    }
}

private struct CapabilityMenu: View {
    let account: Account
    let capability: AICapability
    let title: String
    let help: String
    @StateObject private var state: CapabilityPick
    // Chrome has no "ask": the extension asks per site itself. Viewing the screen has none yet (MacControl gives it only on "on").
    // A saved "ask" for either counts as off and shows as off.
    private var choices: [CapabilityRule] { CapabilityRows.choices(capability) }

    init(account: Account, capability: AICapability, title: String, help: String) {
        self.account = account; self.capability = capability; self.title = title; self.help = help
        _state = StateObject(wrappedValue: CapabilityPick(Self.normalized(account, capability)))
    }

    private static func normalized(_ account: Account, _ capability: AICapability) -> CapabilityRule { CapabilityRows.rule(account, capability) }

    // Outside sandbox needs the terminal (AskLink.outsideAllowed): shown off and greyed while it is off, its own choice kept.
    // My Claude Code settings stay off and greyed for Enterprise accounts.
    private var enterpriseLocked: Bool { capability == .userSettings && account.isSchool }
    private var blocked: Bool { (capability == .outside && state.terminalOff) || enterpriseLocked }
    private func readTerminal() { if capability == .outside { state.terminalOff = AICapabilities.rule(account, .terminal) == .off } }

    var body: some View {
        Group {
            if choices.count == 2 {
                Toggle(account.name + " · " + title, isOn: Binding(get: { state.rule == .on && !blocked }, set: { pick($0 ? .on : .off) }))
                    .labelsHidden().toggleStyle(.switch).controlSize(.small)
                    .disabled(blocked)
            } else {
                // Three choices side by side, the picked one lit: seen at a glance like the switches.
                Picker(title, selection: Binding(get: { state.rule }, set: pick)) {
                    ForEach(choices, id: \.self) { Text(ruleTitle($0)).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize().controlSize(.small)
            }
        }
        .help(enterpriseLocked ? L("Enterprise 계정은 내 Claude Code 설정을 켤 수 없어요.", "Enterprise accounts cannot use My Claude Code settings.") + "\n" + help
              : blocked ? L("터미널이 꺼져 있어서 샌드박스 밖 실행도 막혀요.", "Terminal is off, so running outside the sandbox is blocked too.") + "\n" + help : help)
        .accessibilityLabel(account.name + " · " + title)
        .accessibilityValue(enterpriseLocked ? ruleTitle(.off) + ", " + L("엔터프라이즈 잠금", "Enterprise locked")
                            : blocked ? ruleTitle(.off) + ", " + L("터미널 꺼짐", "Terminal off") : ruleTitle(state.rule))
        .onAppear(perform: readTerminal)
        .onChange(of: account.isSchool) { _ in if capability == .userSettings { state.rule = Self.normalized(account, capability) } }
        // A change from elsewhere (the phone's 권한 screen) shows here at once.
        .onReceive(NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification).receive(on: RunLoop.main)) { _ in
            readTerminal()
            let now = Self.normalized(account, capability)
            if state.rule != now { state.rule = now }
        }
    }

    private func pick(_ rule: CapabilityRule) {
        guard !enterpriseLocked else { return }
        AICapabilities.set(rule, for: account, capability)
        state.rule = rule
    }

    private func ruleTitle(_ rule: CapabilityRule) -> String { CapabilityRows.ruleTitle(rule) }
}

private final class CapabilityPick: ObservableObject {
    @Published var rule: CapabilityRule
    @Published var terminalOff = false
    init(_ rule: CapabilityRule) { self.rule = rule }
}

// The Thinking column: Auto (nothing saved) or any level this account's model takes (CloudEffort.levels(for:)).
private struct CloudEffortMenu: View {
    let account: Account
    @StateObject private var state: CloudEffortPick   // @State needs a macro plugin the command line build lacks

    init(account: Account) {
        self.account = account
        _state = StateObject(wrappedValue: CloudEffortPick(CloudEffort.picked(account), CloudEffort.levels(for: account)))
    }

    static func title(_ level: String?) -> String { CloudEffort.title(level) }

    var body: some View {
        Group {
            if state.offered.isEmpty {
                // A Gemini model picked by name ("… (High)") holds its own level.
                Text(L("모델대로", "By model")).font(.system(size: 11)).foregroundStyle(.secondary)
            } else {
                Menu {
                    Picker(L("생각 깊이", "Thinking"), selection: Binding(get: { state.picked ?? "" }, set: { value in
                        state.picked = value.isEmpty ? nil : value
                        CloudEffort.set(state.picked, for: account)
                    })) {
                        ForEach([""] + state.offered, id: \.self) { Text(Self.title($0.isEmpty ? nil : $0)).tag($0) }
                    }
                    .pickerStyle(.inline).labelsHidden()
                } label: {
                    // A pick the model no longer takes runs lowered (CloudEffort.level): show what runs.
                    let runs = state.picked.flatMap { _ in CloudEffort.level(account, hard: false) }
                    Text(Self.title(state.picked) + (runs != nil && runs != state.picked ? " → " + Self.title(runs) : "")).lineLimit(1)
                }
                .menuStyle(.borderlessButton).fixedSize().controlSize(.small)
            }
        }
        .onAppear(perform: read)
        .onReceive(NotificationCenter.default.publisher(for: CloudModels.catalogChanged)) { _ in read() }
        // Picking another model in the Model column changes the levels offered.
        .onReceive(NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification).receive(on: RunLoop.main)) { _ in read() }
    }

    private func read() {
        let picked = CloudEffort.picked(account), offered = CloudEffort.levels(for: account)
        if picked != state.picked { state.picked = picked }
        if offered != state.offered { state.offered = offered }
    }
}

private final class CloudEffortPick: ObservableObject {
    @Published var picked: String?
    @Published var offered: [String]
    init(_ picked: String?, _ offered: [String]) { self.picked = picked; self.offered = offered }
}

// A local model's thinking (LocalThinking): the same value here and on its row in Settings → Accounts.
struct LocalThinkingMenu: View {
    let account: Account
    var small = false
    // Read before the first draw: an empty first draw left Settings by AI's row one cell short, so every switch
    // after it sat one column to the left until something redrew the row.
    @StateObject private var state: CloudEffortPick

    init(account: Account, small: Bool = false) {
        self.account = account; self.small = small
        _state = StateObject(wrappedValue: CloudEffortPick(LocalThinking.picked(account), LocalThinking.levels(for: account)))
    }

    static let help = L("답하기 전에 생각할지. 자동은 보통 채팅에선 끄고(1~2초에 답), 프로젝트·TODO 작업·검수·회의·여러 의견·ask_ai에서만 켜요. 켜면 답이 좋아지지만 이 Mac에선 몇 분 걸릴 수 있어서, 앱이 15분까지 기다리고 \"생각 중… N초\"를 보여 줘요. gpt-oss는 끌 수 없어서 낮음·중간·높음을 골라요.",
                        "Whether it thinks before answering. Auto: off in plain chats (an answer in a second or two), on only for project or TODO work, review, meetings, several views and ask_ai. On answers better but can take minutes on this Mac, so the app waits up to 15 minutes and shows \"Thinking… N s\". gpt-oss cannot switch it off: pick low, medium or high.")

    var body: some View {
        Group {
            if !state.offered.isEmpty {
                Menu {
                    Picker(L("생각", "Thinking"), selection: Binding(get: { state.picked ?? "" }, set: { value in
                        state.picked = value.isEmpty ? nil : value
                        LocalThinking.set(state.picked, for: account)
                    })) {
                        let stepped = state.offered == LocalThinking.steps
                        ForEach([""] + state.offered, id: \.self) { Text(LocalThinking.choice($0.isEmpty ? nil : $0, stepped: stepped)).tag($0) }
                    }
                    .pickerStyle(.inline).labelsHidden()
                } label: {
                    Text((small ? "" : L("생각 ", "Thinking ")) + LocalThinking.title(state.picked)).lineLimit(1)
                }
                .menuStyle(.borderlessButton).fixedSize().controlSize(small ? .small : .mini)
            }
        }
        .onAppear(perform: read)
        .onReceive(NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification).receive(on: RunLoop.main)) { _ in read() }
    }

    private func read() {
        let picked = LocalThinking.picked(account), offered = LocalThinking.levels(for: account)
        if picked != state.picked { state.picked = picked }
        if offered != state.offered { state.offered = offered }
    }
}

// Whether the Claude in Chrome extension is in a Chrome profile on this Mac (the Web Store ID); not whether it is connected.
enum ChromeExtension {
    static let id = "fcoeoabgfenejglbffodgkkbkcdhcgfn"
    static let installHint = L("Chrome에 Claude 확장을 깔아야 해요: chromewebstore.google.com/detail/claude/\(id) (Claude Code와 같은 계정으로 로그인, 처음이면 Chrome 다시 시작)",
                               "Install the Claude extension in Chrome: chromewebstore.google.com/detail/claude/\(id) (sign in with the same account as Claude Code; restart Chrome the first time)")
    // Installed but maybe not connected: the app cannot see the connection, so the help always says how to fix it.
    static let connectHint = L("연결이 안 되면 Chrome에서 Claude 확장이 켜져 있고 Claude Code와 같은 계정으로 로그인돼 있는지 확인한 뒤 Chrome을 다시 시작해 주세요.",
                               "If it does not connect, check in Chrome that the Claude extension is on and signed in with the same account as Claude Code, then restart Chrome.")
    static var installed: Bool {
        let base = URL(fileURLWithPath: AccountStore.home).appendingPathComponent("Library/Application Support/Google/Chrome")
        let profiles = (try? FileManager.default.contentsOfDirectory(atPath: base.path)) ?? []
        return profiles.contains { FileManager.default.fileExists(atPath: base.appendingPathComponent("\($0)/Extensions/\(id)").path) }
    }
}

// Illuminati's model in Settings by AI: Auto (picked by memory, AIRuntime's Illuminati.choose) or one of its models.
private struct IlluminatiModelMenu: View {
    @ObservedObject var model: AppModel
    static let offNote = L("Illuminati가 꺼져 있어요 · 모델 칸에서 켜요", "Illuminati is off · turn it on in the Model column")
    var body: some View {
        let picked = Illuminati.defaultModel
        Menu {
            // Off: no @, votes or stand-in, and its models leave memory (AppModel.localEnabled).
            Toggle(L("Illuminati 쓰기", "Use Illuminati"), isOn: $model.localEnabled)
            Divider()
            Picker(L("모델", "Model"), selection: Binding(get: { picked }, set: { Illuminati.defaultModel = $0; model.objectWillChange.send() })) {
                Text(L("자동 (메모리 보고 고름)", "Auto (by memory)")).tag(String?.none)
                ForEach(model.localEntries, id: \.id) { entry in
                    Text(entry.name + " · " + LocalModel.engine(entry)).tag(Optional(entry.id))
                }
            }
            .pickerStyle(.inline).labelsHidden()
        } label: {
            Text(!model.localEnabled ? L("꺼짐", "Off") : picked.flatMap { id in model.localEntries.first { $0.id == id }?.name } ?? L("자동", "Auto"))
                .foregroundStyle(model.localEnabled ? .primary : .secondary).lineLimit(1)
        }
        .menuStyle(.borderlessButton).fixedSize().controlSize(.small)
        .help(L("Illuminati가 답할 때 쓰는 모델. 자동은 지금 메모리에 들어가는 가장 큰 모델을 고르고, 한 채팅에서는 같은 모델을 계속 써요. ‘Illuminati 쓰기’를 끄면 @·투표·대타에서 빠지고 메모리에서 내려요.",
                "The model Illuminati answers with. Auto picks the biggest that fits in memory now and keeps it for the chat. Turn off \u{2018}Use Illuminati\u{2019} and it gets no @, votes or stand-in, and leaves memory."))
    }
}
