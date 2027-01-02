import Foundation
import AIAccounts
import AILocalization
import AIRuntime

// Difficulty is independent of the account picker and of ModelHub's model sizes.
enum OrderTier: Int, Codable, CaseIterable, Comparable {
    case light = 1, normal, hard, highest
    static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
    var label: String { "T\(rawValue)" }
    var next: Self? { Self(rawValue: rawValue + 1) }
    static func parse(_ text: String) -> Self? {
        allCases.first { $0.label == text.uppercased() || String($0.rawValue) == text }
    }

    static func floor(_ text: String) -> Self {
        // "List the paths. Do not edit, commit or push." is still a lookup.
        // Hiding old rows without deleting data is a display change. Keep actual risk clauses intact.
        let s = text.lowercased().replacingOccurrences(
            of: #"\b(?:do not|don't|never|without|no)\s+(?:delet(?:e|ing) (?:all|data)\b|destructive\b|auto[ -]?merge\b)|\bnon[ -]?destructive\b|데이터(?:를|는)?\s*삭제(?:하지\s*(?:마|않)|\s*금지)"#,
            with: "", options: .regularExpression).replacingOccurrences(
            of: #"\b(?:do not|don't|never|no|without)\s+(?:(?:edit|test|commit|merge|ship|push|deploy|release|review)(?:ing)?(?:\s*,\s*|\s+and\s+|\s+or\s+|/|\s+)?)+\b|(?:푸시|push|병합|배포|검토)(?:는|를)?\s*(?:하지\s*마|금지)"#,
            with: "", options: .regularExpression)
        if s.range(of: #"data[ -]?loss|destructive|delete (all|data)|permission (change|rewrite)|change .{0,15}permissions|concurren|concurrent writes|race condition|auto[ -]?(merge|delet)|(?:large|major|full|big|complete|massive|entire|broad)[ -]?(?:scale[ -]?)?(?:rewrite|redesign|refactor|overhaul)|(?:rewrite|redesign) (?:the )?(?:entire|whole)|데이터.{0,6}(손실|유실|삭제)|자동.{0,3}(삭제|병합|합치)|권한.{0,5}(변경|수정|완화)|동시성|동시.{0,4}(쓰기|수정)|대규모|전면.{0,4}(개편|수정|재설계|재작성)"#, options: .regularExpression) != nil { return .highest }
        if s.range(of: #"\b(review|reviewing|merge|merging|ship|shipping|push|deploy|release)\b|git_push|검토|리뷰|병합|합치|배포|푸시|출시"#, options: .regularExpression) != nil { return .hard }
        return .light
    }

    static func suggested(_ text: String) -> Self {
        text.lowercased().range(of: #"read.only|research|investigate|lookup|look up|mockup|list paths|읽기 전용|조사|시안|경로 확인"#, options: .regularExpression) == nil ? .hard : .normal
    }

    static var unavailable: String { L("이 단계에 맞는 모델이 없어 보류했어요.", "Model unavailable for this tier.") }
    static func modelUnavailable(_ message: String) -> Bool {
        let s = message.lowercased().replacingOccurrences(of: #"[_-]+"#, with: " ", options: .regularExpression)
        if ["model not found", "unsupported model", "model is not available",
            "unknown model", "model does not exist", "model not available"].contains(where: s.contains) { return true }
        let model = #"\b(model|fable|opus|sonnet|haiku|gpt|gemini)\b"#
        guard s.range(of: model, options: .regularExpression) != nil else { return false }
        // A paid tool can fail while the model itself still works.
        if s.range(of: model + #"(?:[ .]\d+)* (?:requires|needs) usage credits\b"#, options: .regularExpression) != nil { return true }
        return s.range(of: #"(?:not (?:available|supported|included|enabled)|unavailable|isn't (?:available|supported)) (?:on|for|with|in|when using) (?:\w+ ){0,5}(?:plan|subscription|account)\b"#, options: .regularExpression) != nil
            || s.range(of: #"(?:plan|subscription|account) (?:does not|doesn't) (?:support|include|allow|(?:have|provide) access to) (?:\w+ ){0,2}model\b"#, options: .regularExpression) != nil
    }

    static func qualityFailure(_ message: String) -> Bool {
        guard !modelUnavailable(message) else { return false }
        let s = message.lowercased()
        return !ModelFailures.isOutOfUsage(.failed(s)) && ![
            "permission", "approval", "denied", "not permitted", "forbidden", "authoriz", "authenticat", "not allowed",
            "login", "sign in", "sandbox", "401", "403", "network", "offline", "internet", "connection", "connect to", "no claude/codex/gemini", "sign-in", "limit exceeded",
            "timed out", "timeout", "socket", "transport", "dns", "unreachable", "disconnected", "service unavailable",
            "502", "503", "504", "server error", "network_error", "econn", "fetch failed", "quota", "out of usage", "cancel", "stopped", "usage", "credit", "cli not found", "no space", "model unavailable",
            "모델이 없어", "계정이 필요", "권한", "승인", "거부", "허용", "로그인", "네트워크", "연결", "오프라인", "시간 안에", "한도", "사용량", "취소", "멈춤", "중지"
        ].contains(where: s.contains)
    }
}

// The catalog can keep advertising a model after the plan refused it. Main thread, across rooms and launches.
enum OrderModelAccess {
    static let key = "roomModelRefusals"
    private static var saved: [String: [String: Date]] {
        UserDefaults.app.dictionary(forKey: key) as? [String: [String: Date]] ?? [:]
    }

    static func refused(_ account: String, now: Date = Date()) -> Set<String> {
        Set((saved[account] ?? [:]).compactMap { $0.value > now && $0.key != wholeAccount ? $0.key : nil })
    }

    static func remember(_ model: String, account: String, now: Date = Date(), for time: TimeInterval = 6 * 3600) {
        var entries = saved.mapValues { $0.filter { $0.value > now } }.filter { !$0.value.isEmpty }
        entries[account, default: [:]][model] = now.addingTimeInterval(time)
        UserDefaults.app.set(entries, forKey: key)
    }

    // The account itself refused for lack of credits (ModelFailures.outOfCredits): a few hours out of every automatic pick.
    static let wholeAccount = "*"
    static func blockAccount(_ account: String, now: Date = Date()) { remember(wholeAccount, account: account, now: now, for: 3 * 3600) }
    static func blocked(now: Date = Date()) -> Set<String> {
        Set(saved.compactMap { account, models in models[wholeAccount].map { $0 > now } == true ? account : nil })
    }
}

struct OrderChoice: Codable, Equatable {
    var model: String
    var effort: String?    // Gemini encodes its level in the model itself.
    init(_ model: String, _ effort: String? = nil) { self.model = model; self.effort = effort }
    var label: String {
        if model.hasPrefix("gemini-"), let last = model.split(separator: "-").last, Self.levels.contains(String(last)) {
            return "\(model.dropLast(last.count + 1)) · \(last)"
        }
        return [model, effort].compactMap { $0 }.joined(separator: " · ")
    }
    static let levels = ["low", "medium", "high", "xhigh", "max", "ultra"]
}

struct OrderTierTable: Codable, Equatable {
    static let key = "roomOrderTiers"
    var enabled = true
    var overrides: [String: OrderChoice] = [:]
    static var current: Self {
        get { UserDefaults.app.data(forKey: key).flatMap { try? JSONDecoder().decode(Self.self, from: $0) } ?? Self() }
        set { UserDefaults.app.set(try? JSONEncoder().encode(newValue), forKey: key) }
    }
    static let providers = Account.Provider.allCases.filter { $0.traits.kind == .cloud }
    static let defaults: [ProviderTraits.Catalog: [OrderChoice]] = [
        .fixed: [.init("haiku", "low"), .init("sonnet", "medium"), .init("opus", "high"), .init("fable", "max")],
        .appServer: [.init("gpt-6-luna", "low"), .init("gpt-6.1-terra", "medium"), .init("gpt-6.3-astra", "high"), .init("gpt-6.3-astra", "ultra")],
        .list: [.init("gemini-4-carbon-low"), .init("gemini-4-carbon-medium"), .init("gemini-4-neon-high"), .init("gemini-4-neon-xhigh")]
    ]
    subscript(_ provider: Account.Provider, _ tier: OrderTier) -> OrderChoice {
        get { overrides[provider.rawValue + tier.label] ?? Self.defaults[provider.traits.catalog]![tier.rawValue - 1] }
        set { overrides[provider.rawValue + tier.label] = newValue }
    }

    // A plan refusal is different from an incomplete catalog. Only move down, skipping other
    // known refusals. Gemini's last component is thinking, not a different model family.
    static func lower(than model: String, effort: String?, account: Account,
                      listed: [String], refused: Set<String>) -> OrderChoice? {
        let catalog = account.provider.traits.catalog
        let families: [String]
        switch catalog {
        case .fixed: families = ["fable", "opus", "sonnet", "haiku"]
        case .appServer: families = ["astra", "terra", "sol", "luna"]
        case .list: families = ["neon", "carbon", "hydrogen", "helium"]
        case .disk: return nil
        }
        func matches(_ id: String, _ family: String) -> Bool { id.split(separator: "-").contains(Substring(family)) }
        guard let index = families.firstIndex(where: { matches(model, $0) }) else { return nil }
        let ids = listed.isEmpty ? defaults[catalog]!.map(\.model) : listed
        let candidates = ids.filter { ModelHub.isModelName($0) && !refused.contains($0) }
        for family in families.dropFirst(index + 1) {
            let options = candidates.filter { matches($0, family) }
            guard let first = options.first else { continue }
            if catalog == .list {
                func rank(_ id: String) -> Int? { OrderChoice.levels.firstIndex(of: String(id.split(separator: "-").last ?? "")) }
                let wanted = rank(model) ?? 2
                func distance(_ id: String) -> Int { rank(id).map { abs($0 - wanted) } ?? Int.max }
                return OrderChoice(options.min { distance($0) < distance($1) } ?? first)
            }
            return OrderChoice(first, ModelHub.effortLevel(account, hard: true, picked: effort, model: first))
        }
        return nil
    }

    // An empty list is unknown. Never cross accounts to fill a missing model.
    func resolve(_ tier: OrderTier, account: Account, model: String?, effort: String?,
                 listed: [String]) -> OrderChoice? {
        let provider = account.provider
        guard Self.providers.contains(provider) else { return nil }
        let wanted = self[provider, tier]
        var first = model ?? wanted.model
        if provider.traits.catalog == .list, model == nil, let effort, OrderChoice.levels.contains(effort),
           let suffix = first.split(separator: "-").last, OrderChoice.levels.contains(String(suffix)) {
            first = String(first.dropLast(suffix.count)) + effort
        }
        var ids = [first]
        if model == nil {
            let families: [String]
            switch provider.traits.catalog {
            case .fixed: families = tier >= .hard ? ["opus", "fable"] : ["sonnet", "opus", "fable", "haiku"]
            case .appServer: families = tier >= .hard ? ["astra"] : tier == .normal ? ["terra", "sol", "astra", "luna"] : ["luna", "terra", "sol", "astra"]
            case .list: families = tier >= .hard ? ["neon"] : ["carbon", "neon", "hydrogen", "helium"]
            case .disk: return nil
            }
            for family in families {
                let matches = listed.filter { $0.split(separator: "-").contains(Substring(family)) }
                if provider.traits.catalog == .list {
                    let level = first.split(separator: "-").last
                    ids += matches.filter { $0.split(separator: "-").last == level }
                    let levels = tier == .highest ? ["xhigh"] : tier == .hard ? ["high", "xhigh"] : ["medium", "high", "xhigh", "low"]
                    for value in levels { ids += matches.filter { $0.hasSuffix("-" + value) } }
                } else { ids += matches }
            }
        }
        for id in ids where ModelHub.isModelName(id) && (listed.isEmpty || listed.contains(id) || model != nil) {
            if provider.traits.catalog == .list { return OrderChoice(id) }
            let level = ModelHub.effortLevel(account, hard: true, picked: effort ?? wanted.effort, model: id)
            let weakLevels = ["none", "minimal", "low", "medium"] + (tier == .highest ? ["high"] : [])
            if model == nil, effort == nil, tier >= .hard, !weakLevels.contains(wanted.effort ?? ""),
               level == nil || weakLevels.contains(level ?? "") { continue }
            return OrderChoice(id, level)
        }
        return nil
    }
}

extension RoomOrder {
    // The app's own conflict fix: its text says "merge", but it keeps the tier of the order it fixes.
    var minimum: OrderTier { kind == .correction || byApp == true ? (floor ?? .light) : max(floor ?? .light, OrderTier.floor(text)) }
    var effectiveTier: OrderTier? { runs.compactMap(\.tier).max() ?? tier }
    var tierLabel: String? {
        guard let tier = effectiveTier else { return nil }
        if runs.count > 1 { return tier.label + " · " + L("\(runs.count)명", "\(runs.count) agents") }
        if let run = runs.first, run.tier != nil {
            return run.tierLine + (state.ended && run.actual?.isEmpty != false && run.begun == true ? L(" (요청값)", " (requested)") : "")
        }
        return tier.label + " · " + (slots.first?.account == nil ? L("계정 자동", "Auto account") : L("대기", "Waiting"))
    }
    var tierDetails: String {
        let pins = slots.compactMap(\.model) + [effort].compactMap { $0 }
        var lines = runs.map { run in
            ([run.name + " · " + run.tierLine, run.actual.flatMap { $0.isEmpty ? nil : $0 }.map { L("응답 ", "Reported ") + $0 } ?? L("요청값", "Requested"), run.reason]
                .compactMap { $0 }).joined(separator: " · ")
        }
        if !pins.isEmpty { lines.append(L("단계 변경 시 교체", "Replaced on change") + " · " + pins.joined(separator: ", ")) }
        if minimum > .light { lines.append(L("검토·위험 작업 최소 ", "Review/risk minimum ") + minimum.label) }
        if let nextTier { lines.append(L("다음 시도 ", "Next attempt ") + nextTier.label) }
        return lines.joined(separator: "\n")
    }
}

extension RoomOrder.Run {
    var tierLine: String {
        let prefix = unavailableModel.map { L("\($0) 사용 불가 → ", "\($0) unavailable → ") } ?? ""
        return [tier?.label, model.map { prefix + OrderChoice($0, effort).label }].compactMap { $0 }.joined(separator: " · ")
    }
}
