import Foundation

// Idle auto-quit timer for independent Eye of Providence (default: 15 minutes).
// Active work, incoming voice words, pinned panel, typed draft, pending approval card, or active bench inbox
// pauses/resets the timer. Silent microphone standby counts as idle so The Eye safely quits after 15 minutes.
struct EyeAutoQuitPolicy: Equatable, Sendable {
    enum Duration: Int, CaseIterable, Sendable {
        case min5 = 5
        case min15 = 15
        case min30 = 30
        case min60 = 60
        case never = 0

        var seconds: TimeInterval? { self == .never ? nil : TimeInterval(rawValue * 60) }
        var title: String {
            switch self {
            case .min5: return L("5분", "5 min")
            case .min15: return L("15분 (기본)", "15 min (default)")
            case .min30: return L("30분", "30 min")
            case .min60: return L("60분", "60 min")
            case .never: return L("끄지 않음", "Never")
            }
        }
    }

    struct ActivitySnapshot: Equatable, Sendable {
        var working: Bool = false
        var speaking: Bool = false        // non-empty volatile voice words (silent standby = false!)
        var panelPinned: Bool = false
        var hasDraft: Bool = false
        var approvalOpen: Bool = false
        var benchWatching: Bool = false

        var isActive: Bool { working || speaking || panelPinned || hasDraft || approvalOpen || benchWatching }
    }

    var duration: Duration
    private(set) var lastActiveAt: TimeInterval

    init(duration: Duration = .min15, now: TimeInterval = 0) {
        self.duration = duration
        self.lastActiveAt = now
    }

    mutating func touch(now: TimeInterval) {
        lastActiveAt = now
    }

    /// Evaluates whether The Eye should quit now; refreshes `lastActiveAt` whenever any active condition holds.
    mutating func shouldQuit(now: TimeInterval, activity: ActivitySnapshot) -> Bool {
        if activity.isActive {
            lastActiveAt = now
            return false
        }
        guard let limit = duration.seconds else { return false }
        return now - lastActiveAt >= limit - 1e-6
    }

    func remaining(now: TimeInterval, activity: ActivitySnapshot) -> TimeInterval? {
        guard let limit = duration.seconds else { return nil }
        if activity.isActive { return limit }
        return max(0, limit - (now - lastActiveAt))
    }
}

@MainActor final class EyeAutoQuitController: ObservableObject {
    static let defaultsKey = "eyeAutoQuitMinutes"
    @Published var duration: EyeAutoQuitPolicy.Duration {
        didSet {
            UserDefaults.app.set(duration.rawValue, forKey: Self.defaultsKey)
            policy.duration = duration
            policy.touch(now: clock())
        }
    }

    private var policy: EyeAutoQuitPolicy
    private let clock: () -> TimeInterval
    private var timer: Timer?
    var activityProvider: (() -> EyeAutoQuitPolicy.ActivitySnapshot)?
    var onQuit: (() -> Void)?

    init(clock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.clock = clock
        let saved: EyeAutoQuitPolicy.Duration
        if let raw = UserDefaults.app.object(forKey: Self.defaultsKey) as? Int,
           let parsed = EyeAutoQuitPolicy.Duration(rawValue: raw) {
            saved = parsed
        } else {
            saved = .min15
        }
        self.duration = saved
        self.policy = EyeAutoQuitPolicy(duration: saved, now: clock())
    }

    func touch() { policy.touch(now: clock()) }

    func start() {
        stop()
        policy.touch(now: clock())
        timer = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    @discardableResult
    func tick() -> Bool {
        let activity = activityProvider?() ?? EyeAutoQuitPolicy.ActivitySnapshot()
        if policy.shouldQuit(now: clock(), activity: activity) {
            stop()
            onQuit?()
            return true
        }
        return false
    }
}
