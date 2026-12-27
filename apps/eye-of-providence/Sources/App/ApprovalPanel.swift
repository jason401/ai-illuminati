import AppKit
import SwiftUI
import UserNotifications

// Independent approval card window & macOS notification coordinator for Eye of Providence.
// Non-activating floating panel with a 60-second countdown; never relies on AI Illuminati's approval queue.
final class ApprovalCoordinator: @unchecked Sendable {
    static let shared = ApprovalCoordinator()

    private let lock = NSLock()
    private var pendingCount = 0
    var hasPending: Bool { lock.withLock { pendingCount > 0 } }
    /// Test hook to override UI card without opening a window.
    var testDecider: ((MacControl.Approval) -> Bool)?

    func approve(_ request: MacControl.Approval) -> Bool {
        if let testDecider { return testDecider(request) }
        lock.withLock { pendingCount += 1 }
        defer { lock.withLock { pendingCount = max(0, pendingCount - 1) } }

        let sem = DispatchSemaphore(value: 0)
        let box = ResultBox()
        let timeout = max(5, MacControl.approvalWait)
        let deadline = Date().addingTimeInterval(timeout)

        DispatchQueue.main.async {
            ApprovalPanelPresenter.shared.present(request: request, deadline: deadline) { allowed in
                box.set(allowed)
                sem.signal()
            }
        }
        postNotification(title: request.title, body: request.detail)

        while true {
            if sem.wait(timeout: .now() + 0.2) == .success { break }
            if request.ended() || Date() >= deadline {
                DispatchQueue.main.async { ApprovalPanelPresenter.shared.dismissCurrent() }
                break
            }
        }
        // An Allow counts only when it came before the deadline and the request still waits for it (a click that lands
        // in the last poll interval, or after the action was stopped, is a no).
        return box.allowed(before: deadline) && !request.ended()
    }

    private func postNotification(title: String, body: String) {
        guard EyeStore.usesRealHome else { return }
        let content = UNMutableNotificationContent()
        content.title = "Eye of Providence · " + title
        content.body = String(body.prefix(180))
        content.sound = .default
        let req = UNNotificationRequest(identifier: "eye-approval-" + UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(req)
    }

    private final class ResultBox: @unchecked Sendable {
        private let lock = NSLock()
        private var resolved = false
        private var answer = false
        private var decidedAt = Date.distantFuture
        func allowed(before deadline: Date) -> Bool { lock.withLock { resolved && answer && decidedAt < deadline } }
        func set(_ v: Bool) {
            lock.withLock {
                guard !resolved else { return }
                resolved = true
                answer = v
                decidedAt = Date()
            }
        }
    }
}

@MainActor private final class ApprovalPanelPresenter: ObservableObject {
    static let shared = ApprovalPanelPresenter()

    private var panel: NSPanel?
    private var completion: ((Bool) -> Void)?
    private var countdownTimer: Timer?
    @Published var title = ""
    @Published var detail = ""
    @Published var remainingSeconds = 60

    func present(request: MacControl.Approval, deadline: Date, completion: @escaping (Bool) -> Void) {
        dismissCurrent()
        self.title = request.title
        self.detail = request.detail
        self.completion = completion
        self.remainingSeconds = max(1, Int(ceil(deadline.timeIntervalSinceNow)))

        let view = ApprovalCardView(presenter: self, onAllow: { [weak self] in self?.finish(true) },
                                    onDeny: { [weak self] in self?.finish(false) })
        let hosting = NSHostingController(rootView: view)
        let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 380, height: 220),
                        styleMask: [.titled, .nonactivatingPanel, .utilityWindow],
                        backing: .buffered, defer: false)
        p.title = "Eye of Providence"
        p.level = .statusBar
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.contentViewController = hosting

        if let screen = NSScreen.main ?? NSScreen.screens.first {
            let vf = screen.visibleFrame
            let size = hosting.view.fittingSize
            let w = max(380, size.width), h = max(180, size.height)
            p.setFrame(NSRect(x: vf.maxX - w - 20, y: vf.maxY - h - 20, width: w, height: h), display: true)
        }
        p.orderFrontRegardless()
        panel = p

        countdownTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                let left = Int(ceil(deadline.timeIntervalSinceNow))
                self.remainingSeconds = max(0, left)
                if left <= 0 || request.ended() { self.finish(false) }
            }
        }
    }

    func dismissCurrent() {
        finish(false)
    }

    private func finish(_ allowed: Bool) {
        countdownTimer?.invalidate()
        countdownTimer = nil
        panel?.orderOut(nil)
        panel = nil
        let cb = completion
        completion = nil
        cb?(allowed)
    }
}

private struct ApprovalCardView: View {
    @ObservedObject var presenter: ApprovalPanelPresenter
    let onAllow: () -> Void
    let onDeny: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Image(systemName: "hand.raised.fill").foregroundStyle(.orange)
                Text(presenter.title).font(.system(size: 13, weight: .semibold)).lineLimit(2)
                Spacer()
                Text("\(presenter.remainingSeconds)s").font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary)
            }
            ScrollView {
                Text(presenter.detail)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxHeight: 110)
            HStack {
                Spacer()
                Button(L("거절", "Deny"), action: onDeny).keyboardShortcut(.cancelAction)
                Button(L("허용", "Allow"), action: onAllow).keyboardShortcut(.defaultAction)
            }
        }
        .padding(14)
        .frame(width: 380)
    }
}
