import Foundation

// A project's coordinator (docs/COORDINATOR.md): one chat that keeps the project's plan (the ledger), hands one step at a
// time to an agent chat and re-plans from its report. Off by default; off, the app works as before.
public final class CoordinatorCenter {
    public static let shared = CoordinatorCenter()

    // Settings ▸ Collaboration ▸ "Coordinator (experimental)" (Settings.swift writes the key).
    public static let enabledKey = "coordinatorEnabled"
    public static var enabled: Bool { UserDefaults.app.bool(forKey: enabledKey) }
}
