import Foundation
import AIAccounts
import AILocalization

// Eye of Providence's cloud brain: when the user chose a cloud model (Settings › Eye or the panel's menu: Auto · fast,
// CloudPick's Claude Haiku else a small ChatGPT model; Auto · accurate, Sonnet else Terra or Sol; or one account's model)
// and a personal Claude or ChatGPT account allows the screen, each step sends the whole screen once, with the numbered
// controls, to that model at low effort and reads back up to four actions, one per line, in
// the same JSON the local model writes, so the App's checks and cards stay the same. Offline, or no
// such account, the local model answers (EyeEngine). Nothing is kept: Claude runs with --no-session-persistence and
// Codex with --ephemeral (no session, no progress), and the picture is a 0600 file in a 0700 folder of this call, removed
// when the call ends.
// Gemini is left out: it reads pictures with a tool (two round trips) and has no flag that keeps no transcript.
// It decides no permission: who may be picked is `allowed` (no Enterprise account, the account's screen rule not off).
// What Eye asks, how it reads the reply, the picture's size, the waits and the bench are Eye's (AIIntegrations' EyePrompt
// and EyeBench, 25/40): the calls here take the prompt and the reply's reader from the App until 27/40 removes them.
public enum EyeCloud {

    /// Who may see the screen: a personal account (never Enterprise), its own screen rule in AI Settings not off.
    public static func allowed(_ account: Account) -> Bool {
        account.provider.traits.ephemeral && account.provider.traits.pictures == .inline && !account.isSchool
            && AICapabilities.rule(account, .screen) != .off
    }

    /// The account and model for the next step; nil when offline or no account may (Eye then uses its local model).
    /// Auto · fast is the chat's cheapest pick (Claude Haiku, then a small ChatGPT model); Auto · accurate is Claude
    /// Sonnet, then a mid ChatGPT model (`midModel`: Terra, else Sol), an account without one skipped. Of each kind the
    /// account with the most usage left. `consented`: the accounts the user agreed to send the screen to (the App's).
    public static func pick(_ accounts: [Account], usage: [String: AIUsage], online: Bool = CloudPick.online, accurate: Bool = false,
                            models: (Account) -> [String] = { CloudModels.choices($0).map(\.id) },
                            consented: (Account) -> Bool = { _ in true }) -> CloudPick.Pick? {
        guard online else { return nil }
        return CloudResolver.best(accounts, usage: usage, providers: [.claude, .codex], tier: accurate ? .medium : .small,
                                  allowed: { allowed($0) && consented($0) }, models: models)
    }

    // MARK: The model the user picked (Settings › Eye, the panel's menu)

    /// Name words of mid ChatGPT models for Auto · accurate, in order: both answered all 20 bench steps (2026-12), Terra
    /// (made for screen work) faster.
    public static let midWords = CloudResolver.midWords
    /// The first mid model a catalog lists; nil: none. Whole parts of the name only, as CloudPick.smallModel.
    public static func midModel(_ ids: [String]) -> String? {
        CloudResolver.midModel(ids)
    }
    static func parts(_ id: String) -> [String] { CloudResolver.parts(id) }
    /// Catalog models that cannot read a screen and answer in text (pictures, voice, search): never in Eye's menu.
    static let notForEye = ["image", "audio", "realtime", "tts", "transcribe", "embedding", "search"]
    /// Whether Eye can send the screen to this model of this kind of account (Claude's four, ChatGPT's text models).
    public static func supports(_ provider: Account.Provider, model: String) -> Bool {
        CLIAdapters.adapter(provider)?.readsScreen(model: model) ?? false
    }

    /// Why this account and model cannot take the screen now, in the user's words; nil when it can. The panel's menu,
    /// the settings card and every step of a model the user picked ask this same question, so a model the menu offers is
    /// one the step may call. `broken`: "<account id>|<model>" → why, models that refused a call (usage credits).
    /// It checks no picture: nothing is sent.
    public static func unusable(_ account: Account?, model: String, usage: [String: AIUsage], online: Bool = CloudPick.online,
                                broken: [String: String] = [:],
                                models: (Account) -> [String] = { CloudModels.choices($0).map(\.id) }) -> String? {
        guard let account else { return L("계정이 없어요 (삭제됨)", "The account is gone") }
        if account.isSchool { return L("학교·회사 계정은 화면을 받지 않아요", "School and work accounts never get the screen") }
        guard supports(account.provider, model: model) else {
            return account.provider == .gemini ? L("Gemini는 지원하지 않아요", "Gemini is not supported") : L("화면을 읽지 못하는 모델이에요", "This model cannot read the screen")
        }
        if AICapabilities.rule(account, .screen) == .off { return L("AI별 권한에서 '화면'이 꺼져 있어요", "Screen is off in AI Settings") }
        // The rest is every model's (ModelHub's list asks the same).
        return CloudResolver.unusable(account, model: model, usage: usage, online: online, broken: broken, listed: models(account))
    }
    /// The key of `broken`.
    public static func key(_ account: Account, _ model: String) -> String { CloudResolver.key(account, model) }
    /// A reply or failure that says the model needs usage credits (Claude Fable on a subscription answers this as text).
    public static func needsCredits(_ text: String) -> Bool { text.lowercased().contains("usage credits") }

    /// One model in the menu: its account, id, title and why it cannot be picked now (nil: it can). Its bench tag is
    /// Eye's (EyeBench.tag of the model).
    public struct Entry: Equatable {
        public let account: Account, model: String, title: String, unusable: String?
        public static func == (a: Entry, b: Entry) -> Bool {
            a.account.id == b.account.id && a.model == b.model && a.title == b.title && a.unusable == b.unusable
        }
    }
    /// The menu's cloud models: each personal Claude or ChatGPT account (in the accounts' order) with every model its list
    /// has that Eye supports. School accounts and Gemini have no entries (`excluded` names them).
    public static func entries(_ accounts: [Account], usage: [String: AIUsage], online: Bool = CloudPick.online, broken: [String: String] = [:],
                               choices: (Account) -> [CloudModels.Choice] = CloudModels.choices) -> [Entry] {
        accounts.filter { [.claude, .codex].contains($0.provider) && !$0.isSchool }.flatMap { account -> [Entry] in
            let list = choices(account), ids = list.map(\.id)
            return list.filter { supports(account.provider, model: $0.id) }.map { choice in
                Entry(account: account, model: choice.id, title: choice.title,
                      unusable: unusable(account, model: choice.id, usage: usage, online: online, broken: broken, models: { _ in ids }))
            }
        }
    }
    /// Accounts that never get Eye's screen, with why: school or work, and Gemini (it reads pictures through a tool).
    public static func excluded(_ accounts: [Account]) -> [(account: Account, why: String)] {
        accounts.compactMap { account in
            if account.provider == .ollama { return nil }
            if account.isSchool { return (account, L("학교 계정은 화면을 받지 않음", "School accounts never get the screen")) }
            if account.provider == .gemini { return (account, L("지원 안 함", "Not supported")) }
            return nil
        }
    }

    /// One step: the screen (a PNG, already at the size Eye sends: EyePrompt.shrunk) and `prompt` (EyePrompt.prompt) to
    /// the picked model; the reply read by `lines` (EyePrompt's reader: the answers in order, never empty), or why not. A
    /// reply that says the model needs usage credits and has no answer that `fits` is a failure.
    /// `cancellation` stops the CLI at once (a new request, "멈춰", Off); `wait` is EyePrompt.timeout, shorter only in tests.
    public static func decide<Answer>(_ pick: CloudPick.Pick, png: Data, prompt: String, run: RunConditions, cancellation: DebateCancellation,
                                      wait: TimeInterval, lines: (String) -> [Answer], fits: (String) -> Bool) -> Result<[Answer], EyeEngine.Failure> {
        send(pick, png: png, prompt: prompt, run: run, cancellation: cancellation, wait: wait, fits: fits, onText: nil).map(lines)
    }

    /// 7/9: `decide`, and Claude's reply as it is written (stream-json with partial messages) to `onText`, on a background
    /// thread (Eye's EyePrompt.LineFeed gives each finished line's answers on and reads the whole as `lines`).
    /// ChatGPT (Codex) answers whole: `onText` is never called.
    public static func decideStreaming<Answer>(_ pick: CloudPick.Pick, png: Data, prompt: String, run: RunConditions,
                                               cancellation: DebateCancellation, wait: TimeInterval, lines: (String) -> [Answer],
                                               fits: (String) -> Bool, onText: @escaping (String) -> Void) -> Result<[Answer], EyeEngine.Failure> {
        send(pick, png: png, prompt: prompt, run: run, cancellation: cancellation, wait: wait, fits: fits, onText: onText).map(lines)
    }

    /// One stateless call with the screen: the picture a 0600 file in a 0700 folder of this call, removed when it ends;
    /// the reply's text (streamed to `onText` as it is written when given), or why not.
    private static func send(_ pick: CloudPick.Pick, png: Data, prompt asked: String, run: RunConditions, cancellation: DebateCancellation,
                             wait: TimeInterval, fits: (String) -> Bool, onText: ((String) -> Void)?) -> Result<String, EyeEngine.Failure> {
        let folder = URL(fileURLWithPath: Answerer.chatDir).appendingPathComponent("eye-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("screen.png")
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            guard FileManager.default.createFile(atPath: file.path, contents: png, attributes: [.posixPermissions: 0o600]) else {
                throw CocoaError(.fileWriteUnknown)
            }
        } catch { return .failure(EyeEngine.Failure(message: L("화면을 보낼 준비를 못 했어요.", "Could not prepare the screen to send."))) }
        let conditions = run.tagged("eye").picking(model: pick.model, effort: pick.effort)
        let result = onText.map { onText in
            Answerer.stream(pick.account, prompt: asked, timeout: wait, cancellation: cancellation, images: [file], run: conditions, onText: onText)
        } ?? Answerer.ask(pick.account, prompt: asked, timeout: wait, cancellation: cancellation, images: [file], run: conditions)
        switch result {
        // Fable on a subscription answers this as its reply: a failure, so the App greys the model out.
        case .success(let text) where needsCredits(text) && !fits(text):
            return .failure(EyeEngine.Failure(message: L("이 모델은 usage credits가 필요해요", "This model needs usage credits")))
        case .success(let text): return .success(text)
        case .failure(.timedOut): return .failure(EyeEngine.Failure(message: L("클라우드 답이 늦어요.", "The cloud model did not answer in time.")))
        case .failure(.missingTool): return .failure(EyeEngine.Failure(message: L("\(pick.account.provider.title) 도구가 없어요.", "\(pick.account.provider.title)'s tool is missing.")))
        case .failure(.failed(let why)): return .failure(EyeEngine.Failure(message: why))
        }
    }

    /// 9/9: the model said `done`; is the goal reached on the screen now? The same account, model and picture rules as
    /// a step (`decide`, its `fits` too), its own short prompt (EyePrompt.checkPrompt) and no actions; `read` is
    /// EyePrompt.reached. An unreadable reply is a failure (the loop then believes the done, as it did before the check).
    /// `wait` is EyePrompt.checkTimeout.
    public static func check<Verdict>(_ pick: CloudPick.Pick, png: Data, prompt: String, run: RunConditions, cancellation: DebateCancellation,
                                      wait: TimeInterval, read: (String) -> Verdict?, fits: (String) -> Bool) -> Result<Verdict, EyeEngine.Failure> {
        send(pick, png: png, prompt: prompt, run: run, cancellation: cancellation, wait: wait, fits: fits, onText: nil).flatMap { text in
            read(text).map { .success($0) }
                ?? .failure(EyeEngine.Failure(message: L("확인 답을 읽지 못했어요.", "Could not read the check's answer.")))
        }
    }
}
