import Foundation
import AIAccounts

/// What Eye's controller reads from the app around it (C3, 28/40): the accounts and their usage for the cloud pick, a
/// cloud step's run conditions, the chat record, whether a chat answers, the models window and Eye's on/off. One seam,
/// so the controller can leave App with this file (AIEye). `Usage` (usage readings) and `Run` (run conditions) are
/// AIRuntime types, which AIIntegrations does not import.
@MainActor public protocol EyeAppLink<Usage, Run> {
    associatedtype Usage
    associatedtype Run
    /// The app's accounts and their usage, read for each cloud pick and the model menu.
    var eyeSource: (accounts: [Account], usage: Usage) { get }
    /// The app's plain run conditions for one cloud step of this account: no folders, no Mac tools.
    func eyeRun(_ account: Account) -> Run
    /// Writes a line of an Eye turn into its chat record (`goal` starts one); the room it went to.
    func recordEye(_ turn: UUID, goal: String?, line: String) -> UUID?
    /// Whether a chat is answering now, for the main-thread measurement.
    var eyeChatBusy: Bool { get }
    /// Opens the models window: the menu's Manage Models… and the settings card's button.
    func openEyeModels()
    /// Eye turned on or off, or an install or model download ended (`on` is false then).
    func eyeChanged(on: Bool)
}
