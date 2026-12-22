import Foundation
import Network
import AIAccounts

// The cheapest connected cloud model for a small, frequent job, shared by the chat's message judge (AIChat's RouteJudge)
// and Eye of Providence's next step (EyeCloud): of each kind in the caller's order, the account with the most usage left
// that is signed in and allowed, with Claude's Haiku or the smallest model its catalog lists, at low effort.
// Who is allowed (a chat's company lock, Eye's screen permission and no Enterprise account) stays with the caller.
public enum CloudPick {
    public struct Pick: Equatable {
        public let account: Account
        public let model: String?        // nil: the account's own model (no small one listed)
        public let effort: String?
        public init(account: Account, model: String?, effort: String?) { self.account = account; self.model = model; self.effort = effort }
        public static func == (a: Pick, b: Pick) -> Bool { a.account.id == b.account.id && a.model == b.model && a.effort == b.effort }
    }

    // Name words of small, cheap models, the cheapest kinds first ("gpt-6-luna", "gemini-3-flash-lite").
    public static let smallWords = ["nano", "mini", "lite", "luna", "flash"]
    // The smallest model a catalog lists (of that kind the first: catalogs list the newest first); nil: none looks small,
    // and the account's own model answers, with low effort. Whole parts of the name only: "gemini" holds "mini".
    public static func smallModel(_ ids: [String]) -> String? {
        func parts(_ id: String) -> [String] { id.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init) }
        for word in smallWords { if let id = ids.first(where: { parts($0).contains(word) }) { return id } }
        return nil
    }

    // The first kind in `providers` with a ready account; Gemini only while `googleReachable` (agy opens a browser
    // sign-in when its login cannot renew), with no effort. nil: none.
    public static func best(_ accounts: [Account], usage: [String: AIUsage], providers: [Account.Provider],
                            allowed: (Account) -> Bool, models: (Account) -> [String],
                            googleReachable: () -> Bool = { false }) -> Pick? {
        func left(_ account: Account) -> Double { usage[account.id]?.leftNow ?? 50 }
        for provider in providers {
            let ready = accounts.filter { $0.provider == provider && allowed($0) && usage[$0.id]?.needsLogin != true && left($0) > 0 }
            guard let best = ready.enumerated().max(by: { left($0.element) != left($1.element) ? left($0.element) < left($1.element) : $0.offset > $1.offset })?.element else { continue }
            switch provider {
            case .claude: return Pick(account: best, model: "haiku", effort: "low")
            case .codex: return Pick(account: best, model: smallModel(models(best)), effort: "low")
            case .gemini: if googleReachable() { return Pick(account: best, model: smallModel(models(best)), effort: nil) }
            case .ollama: continue
            }
        }
        return nil
    }

    // Whether this Mac has a network path now, so an offline Mac goes straight to its local model instead of waiting out
    // a cloud call. Until the first report, online.
    public static var online: Bool { _ = monitor; pathLock.lock(); defer { pathLock.unlock() }; return reachable }
    private static let pathLock = NSLock()
    private static var reachable = true
    private static let monitor: NWPathMonitor = {
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { path in pathLock.lock(); reachable = path.status == .satisfied; pathLock.unlock() }
        monitor.start(queue: DispatchQueue(label: "AIIlluminati.cloudNetwork"))
        return monitor
    }()

    /// "Claude (개인) · Haiku": who answers, as the settings line and Eye's panel name it.
    public static func title(_ pick: Pick) -> String {
        let who = pick.account.name.hasPrefix(pick.account.provider.title) ? pick.account.name : "\(pick.account.provider.title) (\(pick.account.name))"
        let model = pick.model.map { model in CloudModels.choices(pick.account).first { $0.id == model }?.title ?? model }
        return who + (model.map { " · " + $0 } ?? "")
    }
}
