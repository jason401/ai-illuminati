import Foundation
import AIAccounts
import AIModels

/// One reply's speed on this Mac (tokens, tok/s, first word), kept with the reply. The name features use (B5); the type
/// becomes an AIModels value under it when the engines move to AILocal (D2).
public typealias AnswerStats = LocalStats
/// How one local model fits in memory now, and this Mac's free memory (the chat's model menu, B5b): Illuminati's values.
public typealias LocalFit = Illuminati.Fit
public typealias LocalFitCheck = Illuminati.Check
public typealias LocalFreeMemory = Illuminati.Free
public typealias LocalPressure = LocalGauge.Pressure
/// The other Mac's memory as its helper last reported it (two-Mac MLX).
public typealias PeerMemory = MLXCluster.Memory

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

    /// A two-Mac MLX entry of the old kind (MLXCluster.isPair): it starts only when asked by name, so votes, reviews
    /// and the last resort skip it. Not `info(account).pair`, which reads the local AI's default model instead.
    public static func pairEntry(_ account: Account) -> Bool { MLXCluster.isPair(account) }
    /// A run's error says a two-Mac model holds both Macs now (LocalServer.isPairBlock): callers wait, as for a busy folder.
    public static func pairBusy(_ error: String) -> Bool { LocalServer.isPairBlock(error) }

    /// The local AI's models, id and title, in its list's order (Illuminati.models); no size is measured.
    public static var localModelTitles: [(id: String, title: String)] { Illuminati.models.map { ($0.id, $0.title) } }
    /// How each local model fits now, by id, with this Mac's free memory (Illuminati.checks).
    public static func localFit() -> (checks: [String: LocalFitCheck], mlx: LocalFreeMemory, ollama: LocalFreeMemory,
                                      pressure: LocalPressure) { Illuminati.checks() }
    /// The two-Mac entry that answers for the model `id` when it does not fit on this Mac alone (Illuminati.twin).
    public static func pairTwin(of id: String) -> String? { Illuminati.spec(id: id).flatMap(Illuminati.twin)?.id }
    /// The other Mac's last memory reading and name; `refreshPeer` reads it again (at most once a minute), then `done`.
    public static var peerMemory: (memory: PeerMemory, at: Date)? { MLXCluster.peerMemorySeen }
    public static var peerName: String { MLXCluster.peerName }
    public static func refreshPeer(done: @escaping () -> Void) { MLXCluster.refreshPeer(done: done) }
    /// Frees the local model's memory once nothing answers and the window stays closed (LocalModel.unloadWhenIdle).
    public static func unloadLocalWhenIdle(busy: @escaping () -> Bool, reopened: @escaping () -> Bool) {
        LocalModel.unloadWhenIdle(busy: busy, reopened: reopened)
    }

    // Chats saved before Illuminati name each local model's own entry. These read such an id as the local AI's
    // (Illuminati.alias/isOld), so old chats keep their members and say which model answered.
    /// An id of an old local entry, or of one of the local AI's models.
    public static func isOldLocalID(_ id: String) -> Bool { Illuminati.isOld(id) }
    /// `id` as it is saved now: the local AI's id for an old local entry, else itself.
    public static func localID(oldID id: String) -> String { Illuminati.alias(id) }
    /// Each id as saved now, without repeats (two old models in one list become the one local AI).
    public static func localIDs(oldIDs ids: [String]) -> [String] { Illuminati.alias(ids) }
    /// The title of the local model an old id named; nil when the local AI has no such model.
    public static func displayName(oldID id: String) -> String? { Illuminati.spec(id: id)?.title }

    static func modelTier(_ tier: LocalModel.Tier) -> ModelTier { tier == .large ? .large : tier == .medium ? .medium : .small }
    static func localTier(_ tier: ModelTier) -> LocalModel.Tier { tier == .large ? .large : tier == .medium ? .medium : .small }
}
