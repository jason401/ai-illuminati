import AppKit
import CryptoKit
import Security
import UserNotifications
import AIAccounts
import AILocalization
import AIProjects
import AIRemote
import AIRuntime
import AIChat
import AIEye

// The phone page's 권한 screen (docs/PHONE_PERMISSIONS.md): one snapshot of what runs without cards, auto-approval, Eye's
// hands, Settings by AI and the macOS permissions (to look at only), and one change at a time from the paired iPhone. Reading
// needs the page's key; changing needs the permission key the phone made and the user confirmed by typing its 6 digits on
// this Mac (an AI that read the page's key can look, not widen). A widening needs the phone's confirm too. Every change of
// a sealed switch, from anywhere, is a line of `logFile`; a widening anywhere is an iPhone push (a Mac one from the phone).
final class PhonePermissions {
    static let shared = PhonePermissions()
    var accounts: () -> [Account] = { [] }   // Settings by AI's list, set at app start
    var macStates: () -> [(Permission, PermissionState)] = {
        [Permission.screen, .accessibility, .microphone, .notifications].map { ($0, Permissions.shared.state($0)) }
    }
    var device: () -> String = { DeviceSync.shared.deviceName }
    var notifyMac: (String, String) -> Void = { title, body in   // tests set their own
        let content = UNMutableNotificationContent()
        content.title = title; content.body = body
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            if granted { center.add(UNNotificationRequest(identifier: "perm-" + UUID().uuidString, content: content, trigger: nil)) }
        }
    }
    var push: (String, String) -> Void = { title, body in
        let server = PhoneServer.shared
        guard server.running else { return }
        server.push.send(title: title, body: body, tag: "perm", open: "#perm", badge: nil)
    }
    var changed: () -> Void = {}   // the menu bar's panel
    private var fromPhone = false
    private var widened: [String] = [], phoneLines: [String] = []
    private struct Pending { let hash: String; let code: String; let at: Date }
    private var pending: [Pending] = []
    static let codeMinutes = 10, maxPending = 3

    // App start: the seal's two hooks.
    func start() {
        SealedSettings.onChange = { [weak self] key, before, after in self?.sealedChanged(key, before, after) }
        SealedSettings.onBroken = { [weak self] key in
            guard let self else { return }
            let what = self.title(key)
            self.notifyMac(L("권한 스위치가 앱 밖에서 바뀌었어요", "A permission switch was changed outside the app"),
                           L("\(what): 꺼진 것으로 봐요. 다시 켜려면 설정에서 켜 주세요.", "\(what) is read as off. Turn it on again in Settings."))
            self.push(L("권한 스위치가 앱 밖에서 바뀌었어요", "A permission switch was changed outside the app"), what)
            self.log(["who": "outside", "what": key, "broken": true])
        }
    }

    // MARK: Routes (PhoneServer.handle: /api/perm...)

    func handle(_ request: RemoteRequest, _ rest: [String], now: Date = Date()) -> RemoteResponse {
        switch (request.method, rest) {
        case ("GET", []): return .json(snapshot(request, now: now))
        case ("POST", []): return change(request, now: now)
        case ("POST", ["pair"]): return pair(request, now: now)
        case ("POST", ["unpair"]):
            guard authorized(request) else { return .json(["error": L("이 iPhone은 권한을 바꿀 수 없어요.", "This iPhone cannot change permissions."), "pair": true], status: 403) }
            return unpair() ? .json(["ok": true]) : .error(409, Self.unpairProblem)
        default: return .error(404, "not found")
        }
    }

    // MARK: Pairing

    // The phone's key waits with 6 digits the user types on this Mac; the digits are this Mac's, not the key's, so another
    // key sent meanwhile (an AI with the page's key) gets other digits and is never the one kept.
    private func pair(_ request: RemoteRequest, now: Date) -> RemoteResponse {
        guard let key = request.json?["key"] as? String, key.count == 64, key.allSatisfy(\.isHexDigit) else { return .error(400, "bad key") }
        pending.removeAll { now.timeIntervalSince($0.at) > TimeInterval(Self.codeMinutes * 60) }
        guard pending.count < Self.maxPending else {
            return .json(["error": L("기다리는 연결이 많아요. 10분 뒤에 다시 해 주세요.", "Too many waiting. Try again in 10 minutes.")], status: 429)
        }
        var code = ""
        repeat { code = Self.digits() } while pending.contains { $0.code == code }
        pending.append(Pending(hash: Self.hash(key.lowercased()), code: code, at: now))
        return .json(["code": code, "minutes": Self.codeMinutes])
    }

    // The Mac's iPhone window: the digits the phone shows. nil: paired; else why not.
    func confirm(_ typed: String, now: Date = Date()) -> String? {
        let code = typed.filter(\.isNumber)
        pending.removeAll { now.timeIntervalSince($0.at) > TimeInterval(Self.codeMinutes * 60) }
        let found = pending.filter { $0.code == code }
        guard found.count == 1, let match = found.first else {
            if found.count > 1 { pending.removeAll() }
            return L("숫자가 맞지 않아요. iPhone의 권한 화면에서 다시 시작해 주세요.", "The digits do not match. Start again on the iPhone's 권한 screen.")
        }
        guard PhoneKeychain.set(PhoneKeychain.permission, match.hash) else {
            return L("키체인에 저장하지 못했어요.", "Could not save it in the Keychain.")
        }
        pending.removeAll()
        log(["who": "mac", "what": "pairing", "after": "paired"])
        return nil
    }
    var paired: Bool { PhoneKeychain.get(PhoneKeychain.permission) != nil }
    // false: the Keychain kept it (the paired phone still may change permissions).
    @discardableResult func unpair() -> Bool {
        pending.removeAll()
        guard PhoneKeychain.set(PhoneKeychain.permission, nil) else { return false }
        log(["who": "mac", "what": "pairing", "after": "unpaired"])
        return true
    }
    static let unpairProblem = L("키체인에서 지우지 못해 연결을 끊지 못했어요.", "Could not disconnect: the Keychain kept the key.")

    private func authorized(_ request: RemoteRequest) -> Bool {
        guard let given = request.headers["x-perm-key"], given.count == 64, let saved = PhoneKeychain.get(PhoneKeychain.permission) else { return false }
        let a = Array(Self.hash(given.lowercased()).utf8), b = Array(saved.utf8)
        return a.count == b.count && zip(a, b).reduce(0) { $0 | ($1.0 ^ $1.1) } == 0
    }
    static func hash(_ key: String) -> String { SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined() }
    static func digits() -> String {
        var n: UInt32 = 0
        _ = SecRandomCopyBytes(kSecRandomDefault, 4, &n)
        return String(format: "%06u", n % 1_000_000)
    }

    // MARK: The snapshot

    private func eyeMode() -> EyeController.HandsMode { MainActor.assumeIsolated { EyeController.shared.handsMode } }
    private static let eyeOrder: [EyeController.HandsMode] = [.off, .askAlways, .risky, .full]
    private static func handsTitle(_ mode: EyeController.HandsMode) -> String { MainActor.assumeIsolated { EyeController.handsTitle(mode) } }
    private static func name(_ account: Account) -> String {
        account.name.hasPrefix(account.provider.title) ? account.name : "\(account.provider.title) (\(account.name))"
    }

    // What the page compares before a change: the values that hold, not their words.
    func version() -> String {
        var parts = ["until=\(AutoApproval.untilSeconds)", "scope=\(AutoApproval.scope.rawValue)", "wait=\(AutoApproval.wait)", "eye=\(eyeMode().rawValue)"]
        for account in accounts() { for c in AICapability.allCases { parts.append("\(account.id).\(c.rawValue)=\(AICapabilities.rule(account, c).rawValue)") } }
        return String(Self.hash(parts.joined(separator: "\n")).prefix(12))
    }

    func snapshot(_ request: RemoteRequest? = nil, now: Date = Date()) -> [String: Any] {
        let mode = eyeMode(), on = AutoApproval.active(now)
        var live: [[String: String]] = []
        if let summary = AutoApproval.summary(now: now) { live.append(["id": "auto", "text": L("자동 승인: ", "Auto-approve: ") + summary]) }
        if EyeHands.fullAccess { live.append(["id": "eye", "text": L("Eye 전권", "Eye full access")]) }
        let iso = ISO8601DateFormatter()
        let recent = ProjectCenter.shared.autoApproved.prefix(8).map { item -> [String: String] in
            let lines = item.detail.split(separator: "\n").map(String.init)
            return ["at": iso.string(from: item.created), "title": item.title, "detail": String((lines.first { $0.hasPrefix("$ ") } ?? lines.first ?? "").prefix(200))]
        }
        let choice = UserDefaults.app.double(forKey: AutoApproval.choiceKey)
        let auto: [String: Any] = [
            "on": on, "left": AutoApproval.shownLeft(AutoApproval.untilSeconds, now: now).map { $0 as Any } ?? NSNull(),
            "length": choice == 0 ? NSNull() as Any : choice as Any,
            "lengths": (AutoApproval.choices + [AutoApproval.forever]).map { ["value": $0, "title": AutoApproval.hours($0)] },
            "scope": AutoApproval.scope.rawValue,
            "scopes": AutoApproval.Scope.allCases.map { ["value": $0.rawValue, "title": AutoApproval.scopeTitle($0)] },
            "wait": AutoApproval.wait, "waits": AutoApproval.waits.map { ["value": $0, "title": AutoApproval.waitTitle($0)] },
            "recent": recent]
        let eye: [String: Any] = ["mode": mode.rawValue, "modes": [EyeController.HandsMode.off, .risky, .full, .askAlways].map { ["value": $0.rawValue, "title": Self.handsTitle($0)] }]
        let ais = accounts().map { account -> [String: Any] in
            let rows = AICapability.allCases.map { c -> [String: Any] in
                let applies = CapabilityRows.applies(c, account), locked = c == .userSettings && account.isSchool
                let enabled = applies && !locked && !(c == .outside && AICapabilities.rule(account, .terminal) == .off)
                return ["capability": c.rawValue, "title": CapabilityRows.title(c), "choices": CapabilityRows.choices(c).map(\.rawValue),
                        "value": CapabilityRows.rule(account, c).rawValue, "applies": applies, "locked": locked, "enabled": enabled,
                        "help": CapabilityRows.enterpriseWarning(c, account).trimmingCharacters(in: .whitespacesAndNewlines)]
            }
            let summary = [(AICapability.screen, L("화면", "Screen")), (.input, L("손", "Hands"))]
                .filter { CapabilityRows.applies($0.0, account) }
                .map { $0.1 + " " + CapabilityRows.ruleTitle(CapabilityRows.rule(account, $0.0)) }
            var notes: [String] = []
            if account.isSchool { notes.append(L("학교·회사 계정: 화면 내용이 그 계정으로 가요.", "School or work account: screen content goes to that account.")) }
            if rows.contains(where: { $0["applies"] as? Bool == false }) { notes.append(L("'—'은 이 AI에 해당 없는 기능이에요.", "'—' is a feature this AI does not have.")) }
            if AICapabilities.rule(account, .terminal) == .off { notes.append(L("터미널이 꺼져 있어서 샌드박스 밖도 꺼져 있어요.", "Terminal is off, so outside the sandbox is off too.")) }
            return ["id": account.id, "name": Self.name(account), "summary": (summary.isEmpty ? [L("인터넷", "Web") + " " + CapabilityRows.ruleTitle(CapabilityRows.rule(account, .web))] : summary).joined(separator: " · "),
                    "notes": notes, "rows": rows]
        }
        let mac = macStates().map { permission, state -> [String: Any] in
            let ok: Any
            switch state { case .allowed: ok = true; case .denied, .notAsked: ok = false; case .other: ok = NSNull() }
            return ["id": "\(permission)", "title": permission.title, "ok": ok]
        }
        return ["version": version(), "device": device(), "paired": paired, "canChange": request.map(authorized) ?? false,
                "sealBroken": SealedSettings.anyBroken(), "live": live, "auto": auto, "eye": eye, "ais": ais, "mac": mac,
                "choiceTitles": Dictionary(uniqueKeysWithValues: CapabilityRule.allCases.map { ($0.rawValue, CapabilityRows.ruleTitle($0)) })]
    }

    // MARK: Changes

    enum Change: Equatable {
        case allOff, autoOff, autoLength(TimeInterval), autoScope(AutoApproval.Scope), autoWait(TimeInterval)
        case eye(EyeController.HandsMode), ai(Account, AICapability, CapabilityRule)
        static func == (a: Change, b: Change) -> Bool { "\(a)" == "\(b)" }
    }

    // A change from the page's body; nil: not one the page offers.
    func parse(_ body: [String: Any]) -> Change? {
        let value = body["value"]
        switch body["what"] as? String {
        case "allOff": return .allOff
        case "autoOff": return .autoOff
        case "autoLength":
            guard let n = (value as? NSNumber)?.doubleValue, (AutoApproval.choices + [AutoApproval.forever]).contains(n) else { return nil }
            return .autoLength(n)
        case "autoScope": return (value as? String).flatMap(AutoApproval.Scope.init(rawValue:)).map(Change.autoScope)
        case "autoWait":
            guard let n = (value as? NSNumber)?.doubleValue, AutoApproval.waits.contains(n) else { return nil }
            return .autoWait(n)
        case "eye": return (value as? String).flatMap(EyeController.HandsMode.init(rawValue:)).map(Change.eye)
        case "ai":
            guard let id = body["account"] as? String, let account = accounts().first(where: { $0.id == id }),
                  let c = (body["capability"] as? String).flatMap(AICapability.init(rawValue:)),
                  let rule = (value as? String).flatMap(CapabilityRule.init(rawValue:)), CapabilityRows.choices(c).contains(rule),
                  CapabilityRows.applies(c, account), !(c == .userSettings && account.isSchool) else { return nil }
            return .ai(account, c, rule)
        default: return nil
        }
    }

    // Whether the change lets more run without the user than now; with the sheet's words when it does.
    func widening(_ change: Change, now: Date = Date()) -> (question: String, detail: String)? {
        switch change {
        case .allOff, .autoOff: return nil
        case .autoLength(let seconds):
            let end = seconds == AutoApproval.forever ? Date.distantFuture : now.addingTimeInterval(seconds)
            guard end > (AutoApproval.until ?? .distantPast).addingTimeInterval(60) else { return nil }
            return (AutoApproval.active(now) ? L("자동 승인을 \(AutoApproval.hours(seconds))로 늘릴까요?", "Extend auto-approve to \(AutoApproval.hours(seconds))?")
                                             : L("자동 승인을 켤까요?", "Turn on auto-approve?"),
                    L("범위: \(AutoApproval.scopeTitle(AutoApproval.scope)) · 기다림: \(AutoApproval.waitTitle(AutoApproval.wait)). 범위 안의 카드는 기다림 뒤 앱이 대신 허용해요. stable·비밀번호·디스크 지우기·권한 스위치는 늘 직접 정해요.",
                      "Scope: \(AutoApproval.scopeTitle(AutoApproval.scope)) · wait: \(AutoApproval.waitTitle(AutoApproval.wait)). Cards in scope are allowed after the wait. Stable, passwords, wiping disks and permission switches always wait for you."))
        case .autoScope(let scope):
            guard scope == .all, AutoApproval.scope != .all else { return nil }
            return (L("자동 승인 범위를 '전부'로 넓힐까요?", "Widen auto-approve to Everything?"),
                    L("맥 조작, 메일·외부 MCP, AI 폴더 밖 파일, git push·osascript 같은 명령까지 자동으로 허용돼요.",
                      "Mac control, mail and outside MCP tools, files outside the AI's folders and commands such as git push or osascript are allowed too."))
        case .autoWait(let seconds):
            guard seconds < AutoApproval.wait else { return nil }
            return (L("기다림을 '\(AutoApproval.waitTitle(seconds))'으로 줄일까요?", "Shorten the wait to \(AutoApproval.waitTitle(seconds))?"),
                    seconds <= 0 ? L("카드를 띄우지 않고 바로 허용해요. 기록만 남아요.", "Cards are allowed at once without showing; only the log keeps them.")
                                 : L("내 답이 없으면 \(AutoApproval.waitTitle(seconds)) 뒤 허용돼요.", "Allowed after \(AutoApproval.waitTitle(seconds)) without your answer."))
        case .eye(let mode):
            let before = eyeMode()
            guard (Self.eyeOrder.firstIndex(of: mode) ?? 0) > (Self.eyeOrder.firstIndex(of: before) ?? 0) else { return nil }
            if mode == .full {
                return (L("Eye 전권을 켤까요?", "Turn on Eye full access?"),
                        L("보내기·삭제·결제·Return·터미널·설정 앱까지 카드 없이 해요. 그래도 비밀번호 칸과 AI Illuminati 창은 막고, 암호 관리 앱은 그때마다 물어요.",
                          "Sends, deletes, pays, presses Return and uses Terminal or Settings without a card. Password fields and AI Illuminati's windows stay refused; password apps are still asked."))
            }
            return (L("Eye 손 권한을 넓힐까요?", "Widen Eye's hands?"), Self.handsTitle(before) + " → " + Self.handsTitle(mode))
        case .ai(let account, let c, let rule):
            let before = CapabilityRows.rule(account, c)
            guard Self.rank(rule) > Self.rank(before) else { return nil }
            return (L("\(Self.name(account))의 '\(CapabilityRows.title(c))'를 넓힐까요?", "Widen \(CapabilityRows.title(c)) for \(Self.name(account))?"),
                    CapabilityRows.ruleTitle(before) + " → " + CapabilityRows.ruleTitle(rule) + CapabilityRows.enterpriseWarning(c, account))
        }
    }
    static func rank(_ rule: CapabilityRule) -> Int { rule == .off ? 0 : rule == .ask ? 1 : 2 }

    func apply(_ change: Change, now: Date = Date()) {
        switch change {
        case .allOff:
            AutoApproval.stop()
            if eyeMode() == .full { MainActor.assumeIsolated { EyeController.shared.setHandsMode(.risky) } }
        case .autoOff: AutoApproval.stop()
        case .autoLength(let seconds): AutoApproval.start(seconds, now: now)
        case .autoScope(let scope): AutoApproval.setScope(scope)
        case .autoWait(let seconds): AutoApproval.setWait(seconds)
        case .eye(let mode): MainActor.assumeIsolated { EyeController.shared.setHandsMode(mode) }
        case .ai(let account, let c, let rule): AICapabilities.set(rule, for: account, c)
        }
    }

    private func change(_ request: RemoteRequest, now: Date) -> RemoteResponse {
        guard authorized(request) else {
            return .json(["error": L("이 iPhone은 권한을 바꿀 수 없어요. 먼저 이 iPhone을 연결해 주세요.", "This iPhone cannot change permissions. Connect it first."), "pair": true], status: 403)
        }
        guard let body = request.json, let raw = body["change"] as? [String: Any], let change = parse(raw) else { return .error(400, "bad change") }
        guard body["version"] as? String == version() else {
            return .json(["error": L("Mac에서 그사이 바뀌었어요. 다시 읽을게요.", "It changed on the Mac meanwhile. Reading again."), "stale": true], status: 409)
        }
        if let wide = widening(change, now: now), body["confirm"] as? Bool != true {
            return .json(["error": wide.question, "confirm": true, "question": wide.question, "detail": wide.detail], status: 409)
        }
        // The seal tells each change at once on the main thread (this handler's), so the flag names who made it.
        fromPhone = true
        apply(change, now: now)
        fromPhone = false
        changed()
        return .json(snapshot(request, now: now))
    }

    // MARK: Every change: the log, the Mac's banner for the phone's, the phone's push for a widening

    func title(_ key: String) -> String {
        switch key {
        case AutoApproval.untilKey: return L("자동 승인 기간", "Auto-approve length")
        case AutoApproval.scopeKey: return L("자동 승인 범위", "Auto-approve scope")
        case AutoApproval.waitKey: return L("자동 승인 기다림", "Auto-approve wait")
        case "eyeHandsFull": return L("Eye 전권", "Eye full access")
        case ModelHubClientsStore.settingsKey: return L("ModelHub 외부 앱", "ModelHub external apps")
        case SealedSettings.sealKey: return L("권한 봉인 (키체인을 읽지 못해 모든 스위치를 꺼진 것으로 봐요)", "The permission seal (the Keychain could not be read: every switch reads off)")
        default:
            let parts = key.split(separator: ".").map(String.init)   // aiCapabilities.<capability>.<account id>
            guard parts.count >= 3, let c = AICapability(rawValue: parts[1]) else { return key }
            let id = parts[2...].joined(separator: ".")
            let who = id == EyeHands.accountID ? "Eye" : accounts().first { $0.id == id }.map(Self.name) ?? id
            return who + " · " + CapabilityRows.title(c)
        }
    }

    // Whether a stored change lets more run: a later end, scope all, a shorter wait, full access, a higher rule.
    static func wider(_ key: String, _ before: Any?, _ after: Any?) -> Bool {
        func number(_ v: Any?) -> Double? { (v as? NSNumber)?.doubleValue }
        switch key {
        case AutoApproval.untilKey: return (number(after) ?? 0) > max(number(before) ?? 0, Date().timeIntervalSince1970) + 60
        case AutoApproval.scopeKey: return after as? String == "all" && before as? String != "all"
        case AutoApproval.waitKey: return (number(after) ?? 300) < (number(before) ?? 300)
        case "eyeHandsFull": return after as? Bool == true && before as? Bool != true
        case ModelHubClientsStore.settingsKey: return ModelHubClientsStore.activeCount(in: after) > ModelHubClientsStore.activeCount(in: before)
        default:
            let parts = key.split(separator: ".")
            guard parts.count >= 3, let c = AICapability(rawValue: String(parts[1])) else { return false }
            let rule = { (v: Any?) in (v as? String).flatMap(CapabilityRule.init(rawValue:)) ?? (c == .terminal || c == .outside || c == .web ? .on : .off) }
            return rank(rule(after)) > rank(rule(before))
        }
    }

    private func sealedChanged(_ key: String, _ before: Any?, _ after: Any?) {
        guard SealedSettings.sealed(key), "\(before ?? "nil")" != "\(after ?? "nil")" else { return }
        let wide = Self.wider(key, before, after), phone = fromPhone
        log(["who": phone ? "phone" : "mac", "what": key, "before": Self.shown(key, before), "after": Self.shown(key, after), "wider": wide])
        changed()
        let line = title(key) + ": " + Self.shown(key, before) + " → " + Self.shown(key, after)
        // One banner or push for the changes of one action (Eye's mode sets three switches).
        if phone {
            phoneLines.append(line)
            if phoneLines.count == 1 {
                DispatchQueue.main.async {
                    let lines = self.phoneLines; self.phoneLines = []
                    self.notifyMac(L("iPhone에서 권한을 바꿨어요", "Permissions changed on the iPhone"), lines.joined(separator: " · "))
                }
            }
        }
        guard wide else { return }   // from the phone too: every phone that gets alerts hears of it
        widened.append(line)
        guard widened.count == 1 else { return }
        DispatchQueue.main.async {
            let lines = self.widened; self.widened = []
            self.push(L("권한이 넓어졌어요", "Permissions widened"), lines.joined(separator: " · "))
        }
    }

    static func shown(_ key: String, _ value: Any?) -> String {
        guard let value else { return "—" }
        if key == ModelHubClientsStore.settingsKey {
            let count = ModelHubClientsStore.activeCount(in: value)
            return L("\(count)개 허용", "\(count) allowed")
        }
        if key == AutoApproval.untilKey, let n = (value as? NSNumber)?.doubleValue {
            return AutoApproval.endless(n) ? "∞" : ISO8601DateFormatter().string(from: Date(timeIntervalSince1970: n))
        }
        if let n = value as? NSNumber { return CFGetTypeID(n) == CFBooleanGetTypeID() ? (n.boolValue ? "on" : "off") : "\(n)" }
        return String(describing: value)
    }

    static var logFile: URL {
        URL(fileURLWithPath: AccountStore.home).appendingPathComponent("Library/Logs/AI Illuminati/permission-changes.jsonl")
    }
    private func log(_ row: [String: Any]) {
        var row = row
        row["at"] = ISO8601DateFormatter().string(from: Date())
        let file = Self.logFile, fm = FileManager.default
        try? fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        if (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0 >= 2_097_152 {
            let old = file.deletingLastPathComponent().appendingPathComponent("permission-changes.previous.jsonl")
            try? fm.removeItem(at: old); try? fm.moveItem(at: file, to: old)
        }
        if !fm.fileExists(atPath: file.path) { fm.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o600]) }
        guard let handle = try? FileHandle(forWritingTo: file), let data = try? JSONSerialization.data(withJSONObject: row, options: [.sortedKeys]) else { return }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: data + Data([10]))
    }
}

// The phone page's key and the paired iPhone's permission key (its SHA-256) in the login Keychain, out of the settings an AI
// can read (2026-12-27). Tests and previews keep them in memory: never the real Keychain.
enum PhoneKeychain {
    static let service = "AI Illuminati phone page"
    static let page = "page key", permission = "permission key"
    private static var memory: [String: String] = [:]
    private static var cache: [String: String] = [:]
    static var usesReal: Bool {
        URL(fileURLWithPath: AccountStore.home).standardizedFileURL.path == FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path
    }

    static func get(_ account: String) -> String? {
        guard usesReal else { return memory[account] }
        if let cached = cache[account] { return cached }
        var out: CFTypeRef?
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account,
                                    kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess, let data = out as? Data,
              let text = String(data: data, encoding: .utf8), !text.isEmpty else { return nil }
        cache[account] = text
        return text
    }

    // nil removes it. false: the Keychain refused (the caller keeps its old place).
    @discardableResult static func set(_ account: String, _ value: String?) -> Bool {
        guard usesReal else { memory[account] = value; return true }
        let item: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
        cache[account] = nil
        guard let value else {
            let status = SecItemDelete(item as CFDictionary)
            return status == errSecSuccess || status == errSecItemNotFound
        }
        let data = Data(value.utf8)
        var status = SecItemUpdate(item as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(item.merging([kSecValueData as String: data, kSecAttrLabel as String: service]) { a, _ in a } as CFDictionary, nil)
        }
        if status == errSecSuccess { cache[account] = value }
        return status == errSecSuccess
    }
}
