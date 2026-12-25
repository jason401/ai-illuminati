import Foundation
import AIAccounts
import AIModels

/// One reply's speed on this Mac (tokens, tok/s, first word), kept with the reply. The name features use (B5); the type
/// becomes an AIModels value under it when the engines move to AILocal (D2).
public typealias AnswerStats = LocalStats

/// The model on this Mac that answers one chat turn (`ModelHub.localModel`): its size and whether it answers with the
/// tools loop.
public struct LocalTurnModel {
    public let tier: ModelTier
    let account: Account, hands: Bool
    /// Asked only when read: a model's tool support may be looked up from Ollama (LocalHands.usable).
    public var tools: Bool { LocalHands.usable(account) && hands }
}

// What a chat asks about this Mac's models (B5): thin calls over Illuminati, LocalModel, LocalHands, MLXCluster and
// LocalChat with the same answers, so AIChat names none of them. Tested in testModelHubLocal.
extension ModelHub {
    /// This Mac's local AI: the one entry for all its models (Illuminati). An entry of the old kind (one model each, left
    /// by a list that could not be saved) is local but not it.
    public static func isLocalAI(_ account: Account) -> Bool { Illuminati.isIt(account) }
    /// Settings → models on this Mac are on.
    public static var localOn: Bool { LocalModel.enabled }
    /// The local AI has a model above the small size that fits in memory now (Illuminati.ready); false for any other entry.
    public static func localReady(_ account: Account) -> Bool { Illuminati.isIt(account) && Illuminati.ready() }
    /// The AI's own switch for the tools loop on linked folders (Settings by AI; LocalHands.enabled): false for a cloud AI.
    public static func localTools(_ account: Account) -> Bool { LocalHands.enabled(account) }

    /// The entry that answers when every cloud account is out, of `entries` (local ones the caller allows): the local AI
    /// even when no model fits now; else an old-kind entry, the one in memory, else the first. A two-Mac MLX model starts
    /// only when it is asked by name, so it never answers here.
    public static func localFallback(_ entries: [Account]) -> Account? {
        let ready = entries.filter { !MLXCluster.isPair($0) }
        if let local = ready.first(where: Illuminati.isIt) { return local }
        guard ready.count > 1, let inMemory = LocalModel.loaded() else { return ready.first }
        return ready.first { LocalModel.matches(inMemory.name, LocalModel.variant($0).model) } ?? ready.first
    }

    /// The model that answers `account`'s turn (Illuminati.resolve: the chat's pick `picked`, else the one kept for `room`,
    /// else Settings', else what fits). `hands`: the turn may run the tools loop (a chat's own turn), so the model is chosen
    /// for it while the AI's switch is on. `probe`: false reads only the size already measured; `unknown`: the size of a
    /// model whose size nothing tells. Any other account is sized as it is.
    public static func localModel(_ account: Account, room: UUID? = nil, picked: String? = nil, hands: Bool = false,
                                  probe: Bool = true, unknown: ModelTier = .small) -> LocalTurnModel {
        let resolved = Illuminati.resolve(account, room: room?.uuidString, picked: picked,
                                          need: Illuminati.Need(tools: LocalHands.enabled(account) && hands)).account
        let size = LocalModel.tier(resolved, probe: probe, unknown: localTier(unknown))
        return LocalTurnModel(tier: modelTier(size), account: resolved, hands: hands)
    }

    /// The size `account` itself names, with no model picked (LocalModel.tier): the local AI's own entry reads as the first
    /// model it ever had (small).
    public static func localSize(_ account: Account) -> ModelTier { modelTier(LocalModel.tier(account)) }

    /// What a short prompt for a model of this size keeps (LocalModel.budget): answered turns and facts about the user.
    public static func localBudget(_ tier: ModelTier) -> (turns: Int, facts: Int) {
        let budget = LocalModel.budget(localTier(tier))
        return (budget.turns, budget.facts)
    }

    /// `chat` with `small` (both from `encodeChat`), for when a small model answers instead (LocalChat.encode(_:small:)).
    public static func encodeChat(_ chat: String, small: String) -> String { LocalChat.encode(chat, small: small) }

    static func modelTier(_ tier: LocalModel.Tier) -> ModelTier { tier == .large ? .large : tier == .medium ? .medium : .small }
    static func localTier(_ tier: ModelTier) -> LocalModel.Tier { tier == .large ? .large : tier == .medium ? .medium : .small }
}
