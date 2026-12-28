import Foundation
@testable import AIAccounts
import AILocalization
import AIRuntime
import AIRemote
@testable import AIProjects

// The permission switches' seal and the floor for changing them (docs/PHONE_PERMISSIONS.md): an AI allowed to run
// commands must not widen what it may do, by a card the timer allows or by writing the settings around the app.
func testPermissionSeal() {
    for floor in ["defaults write local.aiilluminati modelHubClients -bool true", "defaults -currentHost write local.aiilluminati autoApprovalUntil 9e9",
                  "defaults write local.aiilluminati 'aiCapabilities.screen.claude-1' on", "/usr/bin/defaults delete local.aiilluminati autoApprovalWait",
                  "defaults delete local.aiilluminati", "defaults import local.aiilluminati /tmp/x.plist", "defaults rename local.aiilluminati a b",
                  "defaults write ~/Library/Preferences/local.aiilluminati.plist autoApprovalScope all", "x=1; defaults write \"local.aiilluminati\" phone.key x",
                  "plutil -replace modelHubClients -bool YES ~/Library/Preferences/local.aiilluminati.plist",
                  "/usr/libexec/PlistBuddy -c 'Set :autoApprovalScope all' $HOME/Library/Preferences/local.aiilluminati.plist",
                  "cp /tmp/p.plist ~/Library/Preferences//local.aiilluminati.plist", "defaults write local.aiilluminati permissionSeal -dict",
                  "defaults write local.aiilluminati '{modelHubClients = 1;}'", "k=modelHubClients; defaults write local.aiilluminati \"$k\" 1",
                  "cd ~/Library/Preferences && plutil -replace modelHubClients -bool YES local.aiilluminati.plist",
                  // A sub-app's own domain (local.aiilluminati.<name>) gets the same floor.
                  "defaults write local.aiilluminati.subapp arbitrarySwitch -bool true", "defaults delete local.aiilluminati.sub-app",
                  "/usr/bin/codesign --force --sign - /tmp/Example.app",
                  "defaults import local.aiilluminati.subapp /tmp/x.plist", "defaults write local.aiilluminati.subapp '{modelHubClients = 1;}'",
                  "plutil -replace modelHubClients -bool YES ~/Library/Preferences/local.aiilluminati.subapp.plist"] {
        expect(AutoApproval.floor(floor) && AutoApproval.userOnly(floor), "\(floor) is the floor")
    }
    for not in ["defaults write local.aiilluminati logFolder /tmp/bench", "defaults read local.aiilluminati modelHubClients",
                "defaults write com.example.other modelHubClients -bool true", "defaults delete local.aiilluminati logFolder", "echo local.aiilluminati",
                "defaults write local.aiilluminati logFolder $HOME/bench",
                "defaults read local.aiilluminati.subapp"] {
        expect(!AutoApproval.floor(not), "\(not) is not the floor")
    }
    expect(AutoApproval.userOnly("defaults write local.aiilluminati logFolder /tmp/bench"), "other settings stay user-only (scope all may allow them)")
    let plist = NSHomeDirectory() + "/Library/Preferences/local.aiilluminati.plist"
    expect(AskLink.describe(NativePermission(tool: "Write", input: ["file_path": plist, "content": "x"])).3
           && !AskLink.describe(NativePermission(tool: "Read", input: ["file_path": plist])).3
           && !AskLink.describe(NativePermission(tool: "Write", input: ["file_path": "/tmp/local.aiilluminati.txt"])).3,
           "writing the settings file is the floor; reading it or another file is not")

    // The seal. A fresh secret seals what is there, as the first run of this version on a Mac does.
    let account = Account(id: "seal-claude", provider: .claude, name: "Seal", dir: nil), other = Account(id: "seal-codex", provider: .codex, name: "Seal 2", dir: nil)
    let defaults = UserDefaults.app
    defaults.set("all", forKey: AutoApproval.scopeKey)
    SealedSettings.resetForTests()
    expect(AutoApproval.scope == .all, "the first run keeps the values that were there (sealed as the user's)")
    var told: [String] = []
    SealedSettings.onBroken = { told.append($0) }
    defer { SealedSettings.onBroken = nil }

    AICapabilities.set(.on, for: account, .screen)
    AICapabilities.set(.off, for: account, .terminal)
    expect(AICapabilities.rule(account, .screen) == .on && AICapabilities.rule(account, .terminal) == .off && !SealedSettings.anyBroken(),
           "the app's own changes hold")
    defaults.set("on", forKey: AICapabilities.key(other, .screen))
    expect(AICapabilities.rule(other, .screen) == .off && AICapabilities.rule(account, .screen) == .on && SealedSettings.anyBroken(),
           "a value written around the app reads off; the others hold")
    defaults.removeObject(forKey: AICapabilities.key(account, .terminal))
    expect(AICapabilities.rule(account, .terminal) == .off, "a deleted value reads off, not its default (terminal's default is on)")
    defaults.set(Date().addingTimeInterval(3600).timeIntervalSince1970, forKey: AutoApproval.untilKey)
    defaults.set(0.0, forKey: AutoApproval.waitKey)
    expect(!AutoApproval.active() && AutoApproval.wait == 300, "auto-approval switched on around the app stays off and waits 5 minutes")
    RunLoop.main.run(until: Date().addingTimeInterval(0.1))
    expect(Set(told).isSuperset(of: [AICapabilities.key(other, .screen), AutoApproval.untilKey]),
           "each broken seal is told once, for the App's notification: \(told)")

    // The list itself: changed, every sealed value reads broken; the next change of the app starts it again.
    AutoApproval.setWait(60); AutoApproval.start(3600)
    expect(AutoApproval.active() && AutoApproval.wait == 60, "set again by the app, it holds")
    var seals = defaults.dictionary(forKey: SealedSettings.sealKey) as? [String: String] ?? [:]
    seals[AICapabilities.key(other, .screen)] = seals[AICapabilities.key(account, .screen)]
    defaults.set(seals, forKey: SealedSettings.sealKey)
    expect(AICapabilities.rule(account, .screen) == .off && !AutoApproval.active(), "an edited seal list voids every switch")
    defaults.removeObject(forKey: SealedSettings.sealKey)
    expect(AICapabilities.rule(account, .screen) == .off, "a removed seal list too")
    AICapabilities.set(.on, for: account, .screen)
    expect(AICapabilities.rule(account, .screen) == .on && AICapabilities.rule(other, .screen) == .off, "set again: that one holds, the others stay off")
    expect(AICapabilities.rule(account, .terminal) == .off && AICapabilities.rule(other, .web) == .off,
           "after a changed list, a switch deleted with it (and one never set) stays off instead of its default")
    AutoApproval.stop()
    expect(!AutoApproval.active() && !SealedSettings.read(AutoApproval.untilKey).broken, "a value the app removes is sealed as removed")
    let savedScreen = defaults.string(forKey: AICapabilities.key(account, .screen))
    let savedSeals = defaults.dictionary(forKey: SealedSettings.sealKey) as? [String: String]
    SealedSettings.refuseForTests = true
    expect(AICapabilities.rule(account, .screen) == .off && AutoApproval.wait == 300 && SealedSettings.read(AutoApproval.scopeKey).broken,
           "no Keychain: every switch reads off, the set ones too")
    SealedSettings.set("off", forKey: AICapabilities.key(account, .screen))
    expect(defaults.string(forKey: AICapabilities.key(account, .screen)) == savedScreen
           && defaults.dictionary(forKey: SealedSettings.sealKey) as? [String: String] == savedSeals,
           "locked: a write cannot change the saved value or seal")
    SealedSettings.refuseForTests = false
    expect(SealedSettings.retryKeychain() && AICapabilities.rule(account, .screen) == .on,
           "explicit retry restores the original value without waiting for a cooldown")
    SealedSettings.resetForTests()

    // Leave the test home as a sealed one for the tests after this.
    for key in [AICapabilities.key(account, .screen), AICapabilities.key(account, .terminal), AICapabilities.key(other, .screen),
                AutoApproval.untilKey, AutoApproval.waitKey, AutoApproval.scopeKey] { SealedSettings.set(nil, forKey: key) }
    defaults.removeObject(forKey: SealedSettings.sealKey)
    SealedSettings.resetForTests()
    expect(!SealedSettings.anyBroken() && AutoApproval.scope == .safe && AutoApproval.wait == 300, "cleaned up: nothing broken, the defaults")
    print("PASS: permission seal (floor for the switches, sealed values, broken seals read narrow, first run keeps the user's)")
}

// /api/perm (docs/PHONE_PERMISSIONS.md): only the paired iPhone changes, a widening needs its confirm, a stale version is
// read again, every change is logged without a key, a widening on the Mac reaches the iPhone.
func testPhonePermissions() {
    let account = Account(id: "perm-claude", provider: .claude, name: "Perm", dir: nil)
    let perms = PhonePermissions()
    perms.accounts = { [account] }
    perms.device = { "Mini" }
    perms.macStates = { [(.screen, .allowed), (.accessibility, .denied), (.notifications, .other("?"))] }
    var banners: [String] = [], pushes: [String] = []
    perms.notifyMac = { title, body in banners.append(title + ": " + body) }
    perms.push = { title, body in pushes.append(title + ": " + body) }
    perms.start()
    defer { SealedSettings.onChange = nil; SealedSettings.onBroken = nil }
    func settle() { RunLoop.main.run(until: Date().addingTimeInterval(0.15)) }
    func call(_ method: String, _ rest: [String], _ body: [String: Any]? = nil, key: String? = nil) -> (Int, [String: Any]) {
        var headers: [String: String] = [:]
        if let key { headers["x-perm-key"] = key }
        let data = body.map { try! JSONSerialization.data(withJSONObject: $0) } ?? Data()
        let response = perms.handle(RemoteRequest(method: method, path: "/api/perm", headers: headers, body: data), rest)
        return (response.status, (try? JSONSerialization.jsonObject(with: response.body)) as? [String: Any] ?? [:])
    }
    AutoApproval.stop(); AutoApproval.setScope(.safe); AutoApproval.setWait(300)
    AICapabilities.set(.off, for: account, .screen)
    settle(); pushes = []; banners = []

    let (status, view) = call("GET", [])
    let ai = (view["ais"] as? [[String: Any]])?.first, rows = ai?["rows"] as? [[String: Any]] ?? []
    expect(status == 200 && view["device"] as? String == "Mini" && view["canChange"] as? Bool == false && view["paired"] as? Bool == false
           && (view["version"] as? String)?.count == 12 && (view["live"] as? [Any])?.isEmpty == true
           && view["eye"] == nil && (view["auto"] as? [String: Any])?["on"] as? Bool == false
           && ai?["name"] as? String == "Claude (Perm)" && rows.count == AICapability.allCases.count
           && rows.first { $0["capability"] as? String == "input" }?["choices"] as? [String] == ["off", "ask", "on"]
           && (view["mac"] as? [[String: Any]])?.map { $0["ok"] is NSNull ? "?" : "\($0["ok"]!)" } == ["1", "0", "?"],
           "the snapshot: view only without a key, every section, AI rows with their choices: \(view.keys.sorted())")
    let (denied, why) = call("POST", [], ["version": view["version"]!, "change": ["what": "autoOff"]])
    expect(denied == 403 && why["pair"] as? Bool == true, "no permission key: no change")

    // Pairing: the phone's key, the Mac's digits typed on the Mac; another key sent meanwhile (an AI's) is not kept.
    let phoneKey = String(repeating: "ab", count: 32), aiKey = String(repeating: "cd", count: 32)
    let (paired, code) = call("POST", ["pair"], ["key": phoneKey])
    let (_, aiCode) = call("POST", ["pair"], ["key": aiKey])
    expect(paired == 200 && (code["code"] as? String)?.count == 6 && code["code"] as? String != aiCode["code"] as? String
           && call("POST", ["pair"], ["key": "short"]).0 == 400, "pairing answers 6 digits per key")
    expect(perms.confirm("000000x") != nil || code["code"] as? String == "000000", "wrong digits do not pair")
    expect(perms.confirm(code["code"] as! String) == nil && perms.paired, "the digits the phone shows pair that phone")
    expect(call("GET", [], key: phoneKey).1["canChange"] as? Bool == true && call("GET", [], key: aiKey).1["canChange"] as? Bool == false,
           "only the confirmed key may change")

    // Widening needs the phone's confirm; narrowing does not; a stale version is read again.
    func change(_ what: [String: Any], confirm: Bool = false, version: String? = nil) -> (Int, [String: Any]) {
        call("POST", [], ["version": version ?? (call("GET", []).1["version"] as? String ?? ""), "confirm": confirm, "change": what], key: phoneKey)
    }
    expect(change(["what": "eye", "value": "full"], confirm: true).0 == 400, "a legacy phone cannot change another app’s permissions")
    expect(change(["what": "autoLength", "value": 3600]).0 == 409 && change(["what": "autoScope", "value": "all"]).0 == 409
           && change(["what": "ai", "account": account.id, "capability": "screen", "value": "on"]).0 == 409
           && change(["what": "autoWait", "value": 0]).0 == 409, "turning on, a wider scope, a feature and a shorter wait ask first")
    expect(change(["what": "autoLength", "value": 3600], confirm: true).0 == 200 && change(["what": "autoScope", "value": "all"], confirm: true).0 == 200
           && AutoApproval.active() && AutoApproval.scope == .all, "confirmed they hold")
    expect(change(["what": "autoLength", "value": 1234], confirm: true).0 == 400 && change(["what": "ai", "account": "nobody", "capability": "screen", "value": "on"], confirm: true).0 == 400,
           "a value the page does not offer is refused")
    expect(change(["what": "autoOff"], version: "stale").0 == 409 && change(["what": "autoOff"], version: "stale").1["stale"] as? Bool == true && AutoApproval.active(),
           "a stale version changes nothing")
    let (off, offView) = change(["what": "allOff"])
    expect(off == 200 && !AutoApproval.active()
           && (offView["live"] as? [Any])?.isEmpty == true, "Turn all off needs no confirm: auto-approval off")
    settle()
    let log = (try? String(contentsOf: PhonePermissions.logFile, encoding: .utf8)) ?? ""
    expect(log.contains("\"who\":\"phone\"") && log.contains(AutoApproval.scopeKey) && log.contains("\"wider\":true") && !log.contains(phoneKey)
           && !log.contains(PhonePermissions.hash(phoneKey)), "each change is one log line, never a key")
    expect(banners.contains { $0.hasPrefix(L("iPhone에서 권한을 바꿨어요", "Permissions changed on the iPhone")) }
           && pushes.contains { $0.contains(L("자동 승인 범위", "Auto-approve scope")) },
           "a change from the phone is a Mac banner, and a widening a push too (every phone that gets alerts): \(banners) \(pushes)")
    AutoApproval.setScope(.safe); settle(); pushes = []
    AutoApproval.setScope(.all)
    settle()
    expect(pushes.count == 1 && pushes[0].contains(L("자동 승인 범위", "Auto-approve scope")), "a widening on the Mac reaches the iPhone: \(pushes)")
    AutoApproval.setScope(.safe); settle()
    expect(pushes.count == 1, "narrowing sends no push")

    // The page's key: in the Keychain (memory here), an older version's moves over unchanged.
    let server = PhoneServer(enabled: false), before = server.key
    PhoneKeychain.set(PhoneKeychain.page, nil)
    UserDefaults.app.set("old-page-key", forKey: PhoneServer.keyKey)
    expect(server.key == "old-page-key" && UserDefaults.app.string(forKey: PhoneServer.keyKey) == nil && server.key == "old-page-key",
           "the old key moves out of the settings and keeps working")
    PhoneKeychain.clearCache()
    AppKeychain.refuseForTests = true
    UserDefaults.app.set("stale-default", forKey: PhoneServer.keyKey)
    expect(server.key == nil && !perms.paired && !AppKeychain.authorize(),
           "refusal never uses stale defaults, generates a replacement, or grants access")
    expect(UserDefaults.app.string(forKey: PhoneServer.keyKey) == "stale-default", "failed migration keeps the previous store")
    AppKeychain.refuseForTests = false
    expect(server.key == nil, "a refused read is not asked again on every redraw")
    expect(AppKeychain.authorize(), "the explicit button reaches the unlocked Keychain")
    server.retryKeychain()
    expect(server.key == "old-page-key" && perms.paired, "the same phone and pairing return after unlock")
    expect(!PhoneKeychain.set(PhoneKeychain.page, "race", createOnly: true) && server.key == "old-page-key",
           "a competing create cannot replace the page key")
    expect(!AppKeychain.setPhoneValue("wrong", for: "seal", createOnly: false), "the phone API cannot change the seal")
    UserDefaults.app.removeObject(forKey: PhoneServer.keyKey)
    PhoneKeychain.set(PhoneKeychain.page, before)
    expect(server.handle(RemoteRequest(method: "GET", path: "/api/perm")).status == 200, "PhoneServer hands /api/perm to it")
    expect(call("POST", ["unpair"], key: aiKey).0 == 403 && call("POST", ["unpair"], key: phoneKey).0 == 200 && !perms.paired,
           "only the paired phone may unpair itself")
    print("PASS: phone permissions (/api/perm snapshot, pairing, widening confirm, stale version, log, pushes, page key in the Keychain)")
}
