// The macOS permissions AI Illuminati uses, gathered for the Permissions card in General settings (the
// same card as AI Face's and Cats in Menubar's). The app never turns one off itself: each row asks for a
// permission nobody has answered yet, or opens the System Settings page where it is turned on or off.
// Calendar, Mail and Messages are an outside MCP server's (AI Face's), which holds those permissions itself.
import AppKit
import ApplicationServices
import AVFoundation
import CoreGraphics
import UserNotifications
import AILocalization

/// Where a permission stands, read without asking the user.
enum PermissionState: Equatable {
    case allowed, denied, notAsked
    /// Not one of the three: a short status word (in Settings).
    case other(String)

    var title: String {
        switch self {
        case .allowed: return L("허용됨", "Allowed")
        case .denied: return L("허용 안 됨", "Not allowed")
        case .notAsked: return L("묻지 않음", "Not asked")
        case .other(let text): return text
        }
    }

    static func notifications(_ status: UNAuthorizationStatus) -> PermissionState {
        switch status {
        case .authorized, .provisional, .ephemeral: return .allowed
        case .denied: return .denied
        case .notDetermined: return .notAsked
        @unknown default: return .other(L("확인 못 함", "Can't check"))
        }
    }

    static func microphone(_ status: AVAuthorizationStatus) -> PermissionState {
        switch status {
        case .authorized: return .allowed
        case .denied, .restricted: return .denied
        case .notDetermined: return .notAsked
        @unknown default: return .other(L("확인 못 함", "Can't check"))
        }
    }
}

enum Permission: CaseIterable {
    case screen, accessibility, microphone, notifications, files

    var title: String {
        switch self {
        case .screen: return L("화면 기록", "Screen recording")
        case .accessibility: return L("손쉬운 사용", "Accessibility")
        case .microphone: return L("마이크", "Microphone")
        case .notifications: return L("알림", "Notifications")
        case .files: return L("파일 및 폴더", "Files & Folders")
        }
    }

    /// The System Settings page, by the anchors it has (the same as AI Face's, checked on macOS 27).
    var pane: String {
        switch self {
        case .screen: return Permissions.privacy + "?Privacy_ScreenCapture"
        case .accessibility: return Permissions.privacy + "?Privacy_Accessibility"
        case .microphone: return Permissions.privacy + "?Privacy_Microphone"
        case .notifications: return "com.apple.Notifications-Settings.extension?id=" + (Bundle.main.bundleIdentifier ?? "")
        case .files: return Permissions.privacy + "?Privacy_FilesAndFolders"
        }
    }

    /// The page's name as System Settings shows it.
    func place(macOS major: Int = ProcessInfo.processInfo.operatingSystemVersion.majorVersion) -> String {
        switch self {
        case .screen:
            return major >= 15 ? L("개인정보 보호 및 보안 › 화면 및 시스템 오디오 녹음", "Privacy & Security › Screen & System Audio Recording")
                               : L("개인정보 보호 및 보안 › 화면 기록", "Privacy & Security › Screen Recording")
        case .accessibility: return L("개인정보 보호 및 보안 › 손쉬운 사용", "Privacy & Security › Accessibility")
        case .microphone: return L("개인정보 보호 및 보안 › 마이크", "Privacy & Security › Microphone")
        case .notifications: return L("알림 › AI Illuminati", "Notifications › AI Illuminati")
        case .files: return L("개인정보 보호 및 보안 › 파일 및 폴더", "Privacy & Security › Files & Folders")
        }
    }

    /// What macOS lets the app do once this is on.
    var allows: String {
        switch self {
        case .screen: return L("AI가 이 Mac의 화면이나 창을 찍어서 봐요. 찍은 화면은 저장하지 않고 그 AI 계정으로만 보내요.",
                               "Lets an AI capture the screen or a window on this Mac. Captures are not saved; they go only to that AI's account.")
        case .accessibility: return L("AI가 이 Mac에서 마우스와 키보드를 써요: 클릭·드래그·스크롤, 글자 입력, 단축키.",
                                      "Lets an AI use the mouse and keyboard on this Mac: click, drag, scroll, type and press shortcuts.")
        case .microphone: return L("Eye of Providence가 말로 받은 할 일을 이 Mac 안에서 받아 적어요. 소리는 보내거나 저장하지 않아요.",
                                   "Lets Eye of Providence write down a goal you say, on this Mac only. Sound is neither sent nor saved.")
        case .notifications: return L("AI Illuminati가 macOS 알림을 띄워요.", "Lets AI Illuminati show macOS notifications.")
        case .files: return L("문서·데스크탑·다운로드·iCloud Drive 같은 보호된 위치를 열어요. macOS가 위치마다 따로 묻고, 상태는 시스템 설정에서만 보여요.",
                              "Lets the app open protected locations such as Documents, Desktop, Downloads and iCloud Drive. macOS asks for each location, and shows the state only in System Settings.")
        }
    }

    /// Each feature that needs it, and what for.
    var features: [(name: String, use: String)] {
        switch self {
        case .screen: return [(L("AI별 설정 › 화면 보기", "Settings by AI › View screen"), L("AI가 화면·창을 보고 다음 동작을 정하기", "let the AI see the screen or a window"))]
        case .accessibility: return [(L("AI별 설정 › 마우스·키보드", "Settings by AI › Mouse & keyboard"), L("AI가 직접 클릭하고 입력하기 (mac_click 등 5개)", "let the AI click and type itself (mac_click and 4 more)"))]
        case .microphone: return [("Eye of Providence", L("⌃Space 패널이 떠 있는 동안 말로 할 일 주기 (마이크 버튼·⌘D로 끔)", "say a goal while the ⌃Space panel is up (off with the mic button or ⌘D)"))]
        case .notifications: return [
            (L("허가 요청", "Approval requests"), L("AI가 허가를 기다릴 때 (설정 › 채팅에서 켜고 끔)", "when an AI waits for your approval (on or off in Settings › Chat)")),
            ("TODO", L("결과 확인이나 내 결정이 필요할 때", "when a result waits to be checked or needs your decision")),
            (L("작업 끝", "Work done"), L("다른 곳을 보는 동안 채팅 답이 끝났을 때", "when a chat finishes while you look elsewhere")),
        ]
        case .files: return [
            (L("공유 폴더", "Shared folders"), L("AI에게 공유한 폴더가 보호된 위치에 있을 때", "when a folder you share with the AIs is in a protected location")),
            (L("프로젝트", "Projects"), L("연결한 Git 프로젝트가 문서 폴더 같은 곳에 있을 때", "when a linked Git project is in Documents or another protected location")),
        ]
        }
    }

    /// Screen recording takes effect only after the app starts again.
    var restart: Bool { self == .screen }

    /// The row's button asks here only for a permission nobody has answered yet; any other is switched in System
    /// Settings, which the button opens at the right page. Screen recording and Accessibility read only as allowed
    /// or not, so until they are on, Allow… both shows the system prompt (once) and opens the page.
    func asks(_ state: PermissionState) -> Bool {
        switch self {
        case .screen, .accessibility: return state != .allowed
        case .microphone, .notifications: return state == .notAsked
        case .files: return false
        }
    }

    var info: String {
        allows + (restart ? " " + L("바꾼 뒤 AI Illuminati를 끄고 다시 열어야 해요.", "After a change, quit and reopen AI Illuminati.") : "")
            + "\n\n" + L("기능", "Features") + "\n" + features.map { "• \($0.name) — \($0.use)" }.joined(separator: "\n")
            + "\n\n" + L("\(place())에서 켜고 꺼요.", "Turn it on or off in \(place()).")
    }
}

/// The states the card shows; reading never asks.
final class Permissions: ObservableObject {
    static let shared = Permissions()
    /// The Privacy & Security page; `?Privacy` brings it back to the top even when a subpage is showing.
    static let privacy = "com.apple.preference.security"
    static let everything = privacy + "?Privacy"

    @Published var screen = PermissionState.other("…")
    @Published var accessibility = PermissionState.other("…")
    @Published var microphone = PermissionState.other("…")
    @Published var notifications = PermissionState.other("…")
    /// Preview renders set fixed states and must not read this Mac's.
    var fixed = false

    func state(_ permission: Permission) -> PermissionState {
        switch permission {
        case .screen: return screen
        case .accessibility: return accessibility
        case .microphone: return microphone
        case .notifications: return notifications
        case .files: return .other(L("설정에서", "In Settings"))
        }
    }

    func refresh() {
        guard !fixed else { return }
        let screen: PermissionState = CGPreflightScreenCaptureAccess() ? .allowed : .denied
        let accessibility: PermissionState = AXIsProcessTrusted() ? .allowed : .denied
        if self.screen != screen { self.screen = screen }
        if self.accessibility != accessibility { self.accessibility = accessibility }
        let microphone = PermissionState.microphone(AVCaptureDevice.authorizationStatus(for: .audio))
        if self.microphone != microphone { self.microphone = microphone }
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            let state = PermissionState.notifications(settings.authorizationStatus)
            DispatchQueue.main.async { if self.notifications != state { self.notifications = state } }
        }
    }

    func act(_ permission: Permission) {
        guard permission.asks(state(permission)) else {
            open(permission.pane)
            return
        }
        switch permission {
        case .screen:
            _ = CGRequestScreenCaptureAccess()   // the system prompt shows once; later asks show nothing, so the page opens too
            open(permission.pane)
        case .accessibility:
            _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
            open(permission.pane)
        case .microphone:
            AVCaptureDevice.requestAccess(for: .audio) { _ in DispatchQueue.main.async { self.refresh() } }
        case .notifications:
            UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in
                DispatchQueue.main.async { self.refresh() }
            }
        case .files: break
        }
    }

    func open(_ pane: String) {
        if let url = URL(string: "x-apple.systempreferences:" + pane) { NSWorkspace.shared.open(url) }
    }
}
