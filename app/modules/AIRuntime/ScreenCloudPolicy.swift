import Foundation
import AIAccounts
import AILocalization

// Screen inference requires inline pictures and a provider that can run without a transcript.
enum ScreenCloudPolicy {
    /// Who may see the screen: a personal account (never Enterprise), its own screen rule in AI Settings not off.
    static func allowed(_ account: Account) -> Bool {
        account.provider.traits.ephemeral && account.provider.traits.pictures == .inline && !account.isSchool
            && AICapabilities.rule(account, .screen) != .off
    }

    /// Explain unsupported accounts to external clients.
    static func excluded(_ accounts: [Account]) -> [(account: Account, why: String)] {
        accounts.compactMap { account in
            if account.provider == .ollama { return nil }
            if account.isSchool { return (account, L("학교 계정은 화면을 받지 않음", "School accounts never get the screen")) }
            if account.provider == .gemini { return (account, L("지원 안 함", "Not supported")) }
            return nil
        }
    }
}
