import AppKit
import ApplicationServices
import AVFoundation
import CoreGraphics
import Speech
import UserNotifications

// Independent macOS 5-permission status monitor for Eye of Providence:
// Screen Recording, Accessibility, Microphone, Speech Recognition, and Notifications.
enum EyePermissionState: Equatable {
    case allowed, denied, notAsked, other(String)

    var title: String {
        switch self {
        case .allowed: return L("허용됨", "Allowed")
        case .denied: return L("허용 안 됨", "Not allowed")
        case .notAsked: return L("묻지 않음", "Not asked")
        case .other(let text): return text
        }
    }
}

enum EyePermissionKind: CaseIterable, Identifiable {
    case screen, accessibility, microphone, speech, notifications
    var id: String { title }

    var title: String {
        switch self {
        case .screen: return L("화면 기록", "Screen Recording")
        case .accessibility: return L("손쉬운 사용", "Accessibility")
        case .microphone: return L("마이크", "Microphone")
        case .speech: return L("음성 인식", "Speech Recognition")
        case .notifications: return L("알림", "Notifications")
        }
    }

    var summary: String {
        switch self {
        case .screen: return L("화면을 관찰하고 클릭 대상을 찾아요.", "Observes the screen to find targets.")
        case .accessibility: return L("마우스 클릭·키보드 입력·UI 요소 읽기를 해요.", "Reads UI elements and sends mouse/keyboard actions.")
        case .microphone: return L("말로 하는 명령을 이 Mac 안에서 들어요.", "Listens for spoken goals on this Mac only.")
        case .speech: return L("Apple 온디바이스 받아쓰기로 음성을 글자로 바꿔요.", "Turns speech into text with Apple on-device transcription.")
        case .notifications: return L("승인 카드가 뜰 때 알림을 보내요.", "Notifies you when an approval card is waiting.")
        }
    }

    var paneAnchor: String {
        switch self {
        case .screen: return "com.apple.preference.security?Privacy_ScreenCapture"
        case .accessibility: return "com.apple.preference.security?Privacy_Accessibility"
        case .microphone: return "com.apple.preference.security?Privacy_Microphone"
        case .speech: return "com.apple.preference.security?Privacy_SpeechRecognition"
        case .notifications: return "com.apple.Notifications-Settings.extension?id=\(EyeStore.bundleID)"
        }
    }
}

@MainActor final class EyePermissions: ObservableObject {
    static let shared = EyePermissions()
    @Published var screen: EyePermissionState = .other("…")
    @Published var accessibility: EyePermissionState = .other("…")
    @Published var microphone: EyePermissionState = .other("…")
    @Published var speech: EyePermissionState = .other("…")
    @Published var notifications: EyePermissionState = .other("…")
    var fixed = false

    func state(_ kind: EyePermissionKind) -> EyePermissionState {
        switch kind {
        case .screen: return screen
        case .accessibility: return accessibility
        case .microphone: return microphone
        case .speech: return speech
        case .notifications: return notifications
        }
    }

    var coreReady: Bool {
        screen == .allowed && accessibility == .allowed && microphone == .allowed && speech == .allowed
    }

    func refresh() {
        guard !fixed else { return }
        screen = CGPreflightScreenCaptureAccess() ? .allowed : .denied
        accessibility = AXIsProcessTrusted() ? .allowed : .denied
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: microphone = .allowed
        case .denied, .restricted: microphone = .denied
        case .notDetermined: microphone = .notAsked
        @unknown default: microphone = .other("?")
        }
        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized: speech = .allowed
        case .denied, .restricted: speech = .denied
        case .notDetermined: speech = .notAsked
        @unknown default: speech = .other("?")
        }
        // A test or preview binary has no bundle, and the notification center throws without one.
        guard EyeStore.usesRealHome else { return }
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            let next: EyePermissionState
            switch settings.authorizationStatus {
            case .authorized, .provisional, .ephemeral: next = .allowed
            case .denied: next = .denied
            case .notDetermined: next = .notAsked
            @unknown default: next = .other("?")
            }
            DispatchQueue.main.async { self.notifications = next }
        }
    }

    func requestOrOpen(_ kind: EyePermissionKind) {
        switch kind {
        case .screen:
            if screen != .allowed { _ = CGRequestScreenCaptureAccess() }
            openSettings(anchor: kind.paneAnchor)
        case .accessibility:
            if accessibility != .allowed {
                _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
            }
            openSettings(anchor: kind.paneAnchor)
        case .microphone:
            if microphone == .notAsked {
                AVCaptureDevice.requestAccess(for: .audio) { _ in DispatchQueue.main.async { self.refresh() } }
            } else {
                openSettings(anchor: kind.paneAnchor)
            }
        case .speech:
            if speech == .notAsked {
                SFSpeechRecognizer.requestAuthorization { _ in DispatchQueue.main.async { self.refresh() } }
            } else {
                openSettings(anchor: kind.paneAnchor)
            }
        case .notifications:
            if notifications == .notAsked {
                UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in
                    DispatchQueue.main.async { self.refresh() }
                }
            } else {
                openSettings(anchor: kind.paneAnchor)
            }
        }
    }

    private func openSettings(anchor: String) {
        if let url = URL(string: "x-apple.systempreferences:" + anchor) {
            NSWorkspace.shared.open(url)
        }
    }
}
