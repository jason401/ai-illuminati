import AppKit
import SwiftUI

// Independent Settings window for Eye of Providence:
// Hands mode, model selection, action speed, auto-quit (5/15/30/60m/never), voice/audio, overlay colors,
// shortcut, display, action limit, custom instructions, 5-permission macOS card (+ onboarding guide),
// and ModelHub connection card. Zero standalone "Eye" UI strings (always "Eye of Providence" or "The Eye").
@MainActor final class EyeSettingsWindowController {
    static let shared = EyeSettingsWindowController()
    private var window: NSWindow?

    func show() {
        EyePermissions.shared.refresh()
        if let window {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let view = EyeSettingsRootView(eye: EyeController.shared, client: ModelHubClient.shared,
                                       permissions: EyePermissions.shared, autoQuit: EyeController.shared.autoQuit)
        let vc = NSHostingController(rootView: view)
        let w = NSWindow(contentViewController: vc)
        w.title = L("Eye of Providence 설정", "Eye of Providence Settings")
        w.setContentSize(NSSize(width: 560, height: 680))
        w.center()
        w.isReleasedWhenClosed = false
        w.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        window = w
    }
}

@MainActor struct EyeSettingsRootView: View {
    @ObservedObject var eye: EyeController
    @ObservedObject var client: ModelHubClient
    @ObservedObject var permissions: EyePermissions
    @ObservedObject var autoQuit: EyeAutoQuitController

    private let colorChoices: [(id: String, title: String)] = [
        ("yellow", L("노랑", "Yellow")), ("blue", L("파랑", "Blue")), ("green", L("초록", "Green")),
        ("orange", L("주황", "Orange")), ("purple", L("보라", "Purple")), ("red", L("빨강", "Red")),
        ("white", L("흰색", "White")), ("black", L("검정", "Black"))
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if !permissions.coreReady {
                    onboardingBanner
                }
                modelHubCard
                permissionsCard
                modelCard
                behaviorCard
                instructionsCard
            }
            .padding(18)
        }
        .frame(minWidth: 520, minHeight: 580)
        .onAppear { permissions.refresh() }
    }

    private var onboardingBanner: some View {
        card(title: L("처음 시작 안내 (4단계 권한)", "First-Run Setup (4 Permissions)"),
             help: L("Eye of Providence는 AI Illuminati와 분리된 독립 앱이므로, 시스템 설정에서 화면 기록 · 손쉬운 사용 · 마이크 · 음성 인식을 한 번 켜 주세요.",
                     "Eye of Providence is an independent app separate from AI Illuminati. Enable Screen Recording, Accessibility, Microphone, and Speech Recognition once in System Settings.")) {
            VStack(alignment: .leading, spacing: 6) {
                Text(L("1. 화면 기록 허용 → 2. 손쉬운 사용 허용 → 3. 마이크 허용 → 4. 음성 인식 허용. AI Illuminati와는 켜져 있으면 저절로 연결돼요.",
                       "1. Allow Screen Recording → 2. Allow Accessibility → 3. Allow Microphone → 4. Allow Speech Recognition. The Eye connects to AI Illuminati by itself while it runs."))
                    .font(.system(size: 12))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
        }
    }

    private var modelHubCard: some View {
        card(title: L("ModelHub 연결", "ModelHub Connection"),
             help: L("Eye of Providence는 AI Illuminati의 로컬 ModelHub API(modelhub.sock)로 모델 추론만 요청해요. AI Illuminati와 같은 서명으로 함께 설치되니 승인 없이 바로 연결돼요.",
                     "Eye of Providence requests AI model inference from AI Illuminati over the local ModelHub API (modelhub.sock). It is installed with AI Illuminati under the same signature, so it connects without an approval.")) {
            row(L("상태", "Status")) {
                Text(client.isConnected ? client.connectionState.label : L("연결 안 됨", "Not connected"))
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(client.isConnected ? Color.primary : Color.orange)
                Spacer()
                Button(L("다시 연결", "Reconnect")) { client.triggerReconnect() }
                Button(L("AI Illuminati 열기", "Open AI Illuminati")) { eye.openAIIlluminati() }
            }
            // The whole reason, on its own lines: it names what fixes the connection.
            if !client.isConnected {
                Text(client.connectionState.label)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 10).padding(.bottom, 6)
            }
            Divider()
            row(L("인증 토큰", "Auth token")) {
                Text(client.tokenStore.load() == nil ? L("미발급", "Not issued") : L("키체인에 저장됨", "Saved in Keychain"))
                    .font(.system(size: 12)).foregroundStyle(.secondary)
                Spacer()
                Button(L("토큰 초기화 후 다시 연결", "Reset Token & Reconnect")) { client.resetTokenAndReconnect() }
            }
        }
    }

    private var permissionsCard: some View {
        card(title: L("macOS 권한", "macOS Permissions"),
             help: L("Eye of Providence 자체에 부여된 macOS 권한이에요. AI Illuminati의 권한과 완전히 분리돼요.",
                     "macOS permissions granted directly to Eye of Providence, completely separate from AI Illuminati.")) {
            ForEach(Array(EyePermissionKind.allCases.enumerated()), id: \.element.id) { idx, kind in
                if idx > 0 { Divider() }
                let st = permissions.state(kind)
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(kind.title).font(.system(size: 12, weight: .medium))
                        Text(kind.summary).font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(st.title)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(st == .allowed ? Color.green : Color.secondary)
                    Button(st == .allowed ? L("설정 열기", "Open Settings") : L("허용…", "Allow…")) {
                        permissions.requestOrOpen(kind)
                    }
                    .controlSize(.small)
                }
                .padding(.horizontal, 10).padding(.vertical, 6)
            }
        }
    }

    private var modelCard: some View {
        card(title: L("판단 모델", "Model"),
             help: L("자동 · 빠름: Haiku → ChatGPT 소형 → 로컬 화면 모델. 자동 · 정확: Sonnet → Terra(없으면 Sol) → 로컬 화면 모델. 학교·회사 계정은 제외돼요.",
                     "Auto · fast: Haiku → small ChatGPT → local screen model. Auto · accurate: Sonnet → Terra (else Sol) → local screen model. School and work accounts are excluded.")) {
            row(L("모델", "Model")) {
                EyeModelMenuButton(eye: eye)
                Spacer()
                Button(L("새로고침", "Refresh")) { eye.recheck() }.disabled(!client.isConnected)
            }
            Divider()
            row(L("오프라인용 로컬 화면 모델", "Local screen model")) {
                Text(ModelRecord.shortTitle(eye.currentScreenRepo())).foregroundStyle(eye.isAuto ? .primary : .secondary)
                Spacer()
                if client.isConnected && !client.hubStatus.screenEngineReady {
                    Button(L("엔진 설치", "Install Engine")) { eye.installEngine() }.disabled(eye.busy || eye.isOn)
                } else if client.isConnected && !eye.localReady {
                    Button(L("모델 받기", "Get Model")) { eye.pullModel() }.disabled(eye.busy || eye.isOn)
                }
            }
            Divider()
            VStack(alignment: .leading, spacing: 3) {
                Text(eye.brainLine)
                Text(L("목표당 클라우드 호출 최대 \(EyeController.cloudLimit)번", "At most \(EyeController.cloudLimit) cloud calls per goal"))
            }
            .font(.system(size: 11)).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10).padding(.vertical, 6)
        }
    }

    private var behaviorCard: some View {
        card(title: "Eye of Providence", help: nil) {
            row(L("손 권한", "Hands")) {
                Picker("", selection: Binding(get: { eye.handsMode }, set: { eye.setHandsMode($0) })) {
                    ForEach([EyeController.HandsMode.off, .risky, .full, .askAlways], id: \.self) {
                        Text(EyeController.handsTitle($0)).tag($0)
                    }
                }.labelsHidden()
            }
            Divider()
            row(L("동작 속도", "Action speed")) {
                Picker("", selection: $eye.speed) {
                    ForEach(EyeSpeed.allCases, id: \.self) { Text($0.title).tag($0) }
                }.labelsHidden()
            }
            Divider()
            row(L("무작업 자동 종료", "Auto-quit when idle")) {
                Picker("", selection: $autoQuit.duration) {
                    ForEach(EyeAutoQuitPolicy.Duration.allCases, id: \.self) { Text($0.title).tag($0) }
                }.labelsHidden()
            }
            Divider()
            row(L("효과음", "Sound")) {
                Toggle(L("결과가 나오면 짧은 소리", "Play a short sound for each result"), isOn: $eye.sound)
            }
            Divider()
            row(L("듣는 언어", "Listening language")) {
                Picker("", selection: $eye.voiceLanguage) {
                    ForEach(EyeSpeech.languages, id: \.id) { Text($0.title).tag($0.id) }
                }.labelsHidden()
            }
            Divider()
            row(L("음성 답변", "Voice answers")) {
                Toggle(L("말로 물으면 음성으로 답하기", "Speak answers to spoken questions"), isOn: $eye.speakAnswers)
            }
            Divider()
            row(L("패널 닫혀 있어도 듣기", "Listen while panel closed")) {
                Toggle(L("패널이 닫혀 있어도 명령 듣기", "Listen for commands while the panel is closed"), isOn: $eye.listenWhenClosed)
            }
            Divider()
            row(L("오버레이 색", "Overlay colors")) {
                Picker(L("배경", "Background"), selection: Binding(
                    get: { EyeOverlay.shared.style.bgName },
                    set: { v in var st = EyeOverlay.shared.style; st.bgName = v; EyeOverlay.shared.setStyle(st); eye.objectWillChange.send() }
                )) { ForEach(colorChoices, id: \.id) { Text($0.title).tag($0.id) } }
                Picker(L("글자", "Text"), selection: Binding(
                    get: { EyeOverlay.shared.style.fgName },
                    set: { v in var st = EyeOverlay.shared.style; st.fgName = v; EyeOverlay.shared.setStyle(st); eye.objectWillChange.send() }
                )) { ForEach(colorChoices, id: \.id) { Text($0.title).tag($0.id) } }
                Button(L("모두 지우기", "Clear All")) { _ = EyeOverlay.shared.clearAll() }
            }
            Divider()
            row(L("패널 단축키", "Panel shortcut")) {
                Picker("", selection: $eye.shortcut) {
                    Text("⌃Space").tag(0)
                    Text("⌥⌘E").tag(1)
                    Text("⌃⌥Space").tag(2)
                }.labelsHidden()
                Text(L("⌥⌘E도 사용 가능", "⌥⌘E always available")).font(.caption).foregroundStyle(.secondary)
            }
            Divider()
            row(L("대상 화면", "Display")) {
                Picker("", selection: $eye.display) {
                    Text(L("주 화면", "Primary display")).tag(0)
                    ForEach(NSScreen.screens, id: \.self) { screen in
                        if let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber {
                            Text(screen.localizedName + " · \(id)").tag(id.intValue)
                        }
                    }
                }.labelsHidden().disabled(eye.isOn)
            }
            Divider()
            row(L("목표당 행동 수", "Actions per goal")) {
                Stepper("\(eye.limit)", value: $eye.limit, in: 1...15).disabled(eye.state == .working)
                Spacer()
                Button(L("패널 열기", "Open Panel")) { EyeHoverPanelController.shared.show(pinned: true, focus: true) }
            }
        }
    }

    private var instructionsCard: some View {
        card(title: L("The Eye에게 하는 지시", "Instructions for The Eye"),
             help: L("예: 브라우저는 Chrome을 써, 답은 짧게. 위험 카드·시스템 설정 보호·차단 규칙은 지시로 끄지 못해요.",
                     "Example: Use Chrome as default browser, keep answers short. Instructions never weaken safety cards, System Settings protection, or blocks.")) {
            TextEditor(text: $eye.instructions)
                .font(.system(size: 12))
                .frame(minHeight: 72, maxHeight: 110)
                .padding(6)
        }
    }

    private func card<Content: View>(title: String, help: String?, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.system(size: 13, weight: .semibold))
            if let help {
                Text(help).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: 0) { content() }
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.035)))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.primary.opacity(0.1), lineWidth: 1))
        }
    }

    private func row<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 8) {
            Text(title).font(.system(size: 12)).frame(width: 140, alignment: .leading)
            content()
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
    }
}
