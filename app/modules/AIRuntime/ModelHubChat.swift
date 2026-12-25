import Combine
import Foundation
import AIAccounts
import AIModels

// What the chat window's model and thinking chips, the iPhone page's and the local chip ask (B6): thin calls over
// CloudModels, CloudEffort, Illuminati, LocalModel and LocalWatch with the same answers, so AIChat names none of them.
// Tested in testModelHubChat.
extension ModelHub {
    // MARK: An account's own model (Settings by AI)

    /// The model an account answers with when a chat picks none: one entry is one chat member, so this is per account,
    /// not a role. A cloud account's saved model and thinking level (nil: Auto, the CLI's default and Auto's level); the
    /// local AI's Settings pick, its own id when Auto; an old local entry's own id.
    public static func chatModel(_ account: Account) -> ModelRef {
        if account.isLocal {
            return .local(recordID: Illuminati.isIt(account) ? Illuminati.defaultModel ?? account.id : account.id)
        }
        return .cloud(accountID: account.id, model: CloudModels.model(account), effort: CloudEffort.picked(account))
    }

    /// Saves `chatModel`: a cloud ref of this account sets its model and level (nil, or one it does not take: Auto); for
    /// the local AI a `.local` ref of one of its models picks it, its own id is Auto. Any other ref changes nothing.
    public static func setChatModel(_ account: Account, _ ref: ModelRef) {
        switch ref {
        case .cloud(let id, let model, let effort):
            guard !account.isLocal, id == account.id else { return }
            CloudModels.set(model, for: account)
            // Untouched when the same: a saved level the CLI no longer takes stays saved, as before.
            if effort != CloudEffort.picked(account) { CloudEffort.set(effort, for: account) }
        case .local(let id):
            guard Illuminati.isIt(account) else { return }
            if id == account.id { Illuminati.defaultModel = nil }
            else if Illuminati.spec(id: id) != nil { Illuminati.defaultModel = id }
        }
    }

    // MARK: A cloud account's model list

    /// A typed model name the CLIs take as one (CloudModels.valid): never an option.
    public static func isModelName(_ name: String) -> Bool { CloudModels.valid(name) }
    /// What the menu calls a model `id` of this account, also one not listed (CloudModels.choiceTitle; else `id`).
    public static func modelTitle(_ account: Account, _ id: String) -> String { CloudModels.choiceTitle(account, id: id, fallback: id) }
    /// The account's list as the menu says it (CloudModels.catalogStatus): a line to show, being read, a list known.
    public static func modelListStatus(_ account: Account) -> (message: String?, refreshing: Bool, hasList: Bool) {
        CloudModels.catalogStatus(account)
    }
    /// The same list's state as a value (CloudModels.catalogState), so a screen tells signed out, restricted and a
    /// previous list apart without comparing words.
    public static func modelListState(_ account: Account) -> ModelListState { CloudModels.catalogState(account) }
    /// The list is read from the CLI (Codex, Gemini), so it can be read again now.
    public static func canRefreshModels(_ account: Account) -> Bool { [.appServer, .list].contains(account.provider.traits.catalog) }
    /// Reads the account's list again (CloudModels.refreshCatalog); `force` even when it was read lately.
    public static func refreshModels(_ account: Account, force: Bool = false) { CloudModels.refreshCatalog(account, force: force) }
    /// Posted on the main queue when an account's list changed (CloudModels.catalogChanged).
    public static var modelsChanged: Notification.Name { CloudModels.catalogChanged }

    // MARK: Thinking levels

    /// The levels a chat may pick for `account` running `model` (nil: the account's own; CloudEffort.levels); none when
    /// the model decides. No account yet (several, or Auto): the first five of every level.
    public static func efforts(_ account: Account?, model: String?) -> [String] {
        account.map { CloudEffort.levels(for: $0, model: model) } ?? Array(CloudEffort.all.prefix(5))
    }
    /// A level as the menus show it; nil is Auto (CloudEffort.title).
    public static func effortTitle(_ level: String?) -> String { CloudEffort.title(level) }
    /// The thinking level a call runs with (CloudEffort.level for CloudModels.model); nil when the model has none.
    public static func effortLevel(_ account: Account, hard: Bool, harder: Bool = false, picked: String? = nil,
                                   model: String? = nil) -> String? {
        CloudEffort.level(account, hard: hard, harder: harder, picked: picked,
                          model: CloudModels.model(account, picked: model))
    }

    // MARK: Provider display and default image tool (B7)

    /// True when this kind of AI always draws with its own image tool (ChatGPT), even without being toggled as a
    /// picture maker (Gemini's image tool is opt-in as a picture maker).
    public static func paintsByDefault(_ provider: Account.Provider) -> Bool { provider == .codex }
    /// The default brand color preset id for each kind of AI (`AIColors.presets`).
    public static func companyColorID(_ provider: Account.Provider) -> String {
        switch provider {
        case .claude: return "coral"
        case .codex: return "green"
        case .gemini: return "blue"
        case .ollama: return "purple"
        }
    }
    /// Words people use for each AI, in Korean and English (also common misspellings).
    public static func companyAliases(_ provider: Account.Provider) -> [String] {
        switch provider {
        case .claude: return ["claude", "클로드", "클루드"]
        case .codex: return ["chatgpt", "gpt", "지피티", "지피", "챗지피티", "codex", "코덱스"]
        case .gemini: return ["gemini", "제미나이", "재미나이", "제미니"]
        case .ollama: return ["illuminati", "일루미나티", "ollama", "올라마", "gemma", "젬마", "qwen", "큐웬", "로컬", "local"]
        }
    }

    // MARK: The chat's local chip

    /// `localLoad` when the model in memory is this entry's (LocalModel.Loaded.isFor: the local AI with no model picked
    /// owns any); nil when none is or it is another's.
    public static func localLoad(for account: Account) -> LocalLoad? {
        let watch = LocalWatch.shared
        guard let loaded = watch.loaded, loaded.isFor(account) else { return nil }
        return localLoad(loaded, watch.memory, answering: watch.answering)
    }
    /// The Mac's GPU use over the last 60 s, newest last, read only while someone `wantLocalGPU`.
    public static var localGPU: [(at: Date, percent: Double)] { LocalWatch.shared.gpu.map { ($0.at, $0.percent) } }
    /// Asks for (or stops asking for) the GPU readings; `key` names the asker, so each stops only its own.
    public static func wantLocalGPU(_ on: Bool, by key: String) { LocalWatch.shared.wantGPU(on, by: key) }
    /// Calls `changed` on the main thread before `localLoad` or `localGPU` change, while the returned token is kept.
    public static func watchLocalLoad(_ changed: @escaping () -> Void) -> AnyObject {
        LocalWatch.shared.objectWillChange.sink { changed() }
    }
    /// An entry's name and engine as the chip says it ("Qwen3 8B · MLX"; LocalModel.shortName and engine).
    public static func localTitle(_ account: Account) -> String { LocalModel.shortName(account) + " · " + LocalModel.engine(account) }
    /// The title of the local AI's model kept for this chat (Illuminati.pin), nil when none is.
    public static func pinnedLocalTitle(room: UUID) -> String? { Illuminati.pin(room.uuidString).flatMap(Illuminati.spec(id:))?.title }
}
