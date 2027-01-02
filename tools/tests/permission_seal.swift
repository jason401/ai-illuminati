import Foundation
@testable import AIAccounts
import AILocalization
import AIRuntime
import AIRemote
@testable import AIProjects

// The permission switches and the floor for changing them (docs/PHONE_PERMISSIONS.md): an AI allowed to run commands
// must not widen what it may do by a card the timer allows.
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
                  "plutil -replace modelHubClients -bool YES ~/Library/Preferences/local.aiilluminati.subapp.plist",
                  // Reading the phone page's key, or the whole domain it sits in.
                  "defaults read local.aiilluminati", "defaults read local.aiilluminati phone.key", "defaults export local.aiilluminati -",
                  "defaults -currentHost read local.aiilluminati 'phone.permissionKey'", "cat ~/Library/Preferences/local.aiilluminati.plist"] {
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

    // The switches are plain settings (the Keychain seal was taken out 2026-12-28): what the app sets holds, every change
    // is told once with what held before, and a value stored by an older version (with a `permissionSeal` beside it) reads as it is.
    let account = Account(id: "seal-claude", provider: .claude, name: "Seal", dir: nil), other = Account(id: "seal-codex", provider: .codex, name: "Seal 2", dir: nil)
    let defaults = UserDefaults.app
    defaults.set(["*": "old"], forKey: "permissionSeal")
    defaults.set("all", forKey: AutoApproval.scopeKey)
    expect(AutoApproval.scope == .all, "a value an older version sealed reads as it is")
    var told: [(String, String, String)] = []
    PermissionSwitches.onChange = { key, before, after in told.append((key, "\(before ?? "nil")", "\(after ?? "nil")")) }
    defer { PermissionSwitches.onChange = nil }

    AICapabilities.set(.ask, .screen)
    AICapabilities.set(.off, .terminal)
    expect(AICapabilities.rule(account, .screen) == .ask && AICapabilities.rule(account, .terminal) == .off && AICapabilities.rule(other, .screen) == .ask
           && AICapabilities.rule(other, .terminal) == .off && AICapabilities.rule(account, .web) == .on, "the app's own changes hold for every AI; the others keep their defaults")
    AutoApproval.setWait(60); AutoApproval.start(3600)
    expect(AutoApproval.active() && AutoApproval.wait == 60, "auto-approval set by the app holds")
    AutoApproval.stop()
    expect(!AutoApproval.active(), "stopped")
    expect(told.count == 5 && told[0].0 == AICapabilities.key(.screen) && told[0].1 == "nil" && told[0].2 == "ask"
           && told[4].0 == AutoApproval.untilKey && told[4].2 == "nil", "each change is told at once on the main thread, with before and after: \(told)")
    var off: [String] = []
    PermissionSwitches.onChange = { key, _, _ in off.append(key) }
    let done = DispatchSemaphore(value: 0)
    Thread { AutoApproval.setScope(.safe); done.signal() }.start()
    done.wait()
    expect(AutoApproval.scope == .safe && off.isEmpty, "a change off the main thread is stored at once and told on the main thread later")
    RunLoop.main.run(until: Date().addingTimeInterval(0.1))
    expect(off == [AutoApproval.scopeKey], "told: \(off)")
    expect(PermissionSwitches.isSwitch(AICapabilities.key(.web)) && PermissionSwitches.isSwitch(AutoApproval.waitKey)
           && AutoApproval.floor("defaults write local.aiilluminati capability.screen on")
           && !PermissionSwitches.isSwitch(AutoApproval.choiceKey), "which keys are switches")

    for key in [AICapabilities.key(.screen), AICapabilities.key(.terminal),
                AutoApproval.untilKey, AutoApproval.waitKey, AutoApproval.scopeKey] { PermissionSwitches.set(nil, forKey: key) }
    defaults.removeObject(forKey: "permissionSeal")
    expect(AutoApproval.scope == .safe && AutoApproval.wait == 300, "cleaned up: the defaults")
    print("PASS: permission switches (floor for the switches, app changes hold and are told, older sealed values read as they are)")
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
    defer { PermissionSwitches.onChange = nil }
    func settle() { RunLoop.main.run(until: Date().addingTimeInterval(0.15)) }
    func call(_ method: String, _ rest: [String], _ body: [String: Any]? = nil, key: String? = nil) -> (Int, [String: Any]) {
        var headers: [String: String] = [:]
        if let key { headers["x-perm-key"] = key }
        let data = body.map { try! JSONSerialization.data(withJSONObject: $0) } ?? Data()
        let response = perms.handle(RemoteRequest(method: method, path: "/api/perm", headers: headers, body: data), rest)
        return (response.status, (try? JSONSerialization.jsonObject(with: response.body)) as? [String: Any] ?? [:])
    }
    AutoApproval.stop(); AutoApproval.setScope(.safe); AutoApproval.setWait(300)
    AICapabilities.set(.off, .screen)
    defer { PermissionSwitches.set(nil, forKey: AICapabilities.key(.screen)) }
    settle(); pushes = []; banners = []

    let (status, view) = call("GET", [])
    let rows = (view["tools"] as? [String: Any])?["rows"] as? [[String: Any]] ?? []
    expect(status == 200 && view["device"] as? String == "Mini" && view["canChange"] as? Bool == false && view["paired"] as? Bool == false
           && (view["version"] as? String)?.count == 12 && (view["live"] as? [Any])?.isEmpty == true
           && view["eye"] == nil && (view["auto"] as? [String: Any])?["on"] as? Bool == false
           && view["ais"] == nil && rows.count == AICapability.allCases.count
           && rows.first { $0["capability"] as? String == "screen" }?["value"] as? String == "off"
           && rows.first { $0["capability"] as? String == "input" }?["choices"] as? [String] == ["off", "ask", "on"]
           && (view["mac"] as? [[String: Any]])?.map { $0["ok"] is NSNull ? "?" : "\($0["ok"]!)" } == ["1", "0", "?"],
           "the snapshot: view only without a key, every section, the app-wide rows with their choices: \(view.keys.sorted())")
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
           && change(["what": "capability", "capability": "screen", "value": "on"]).0 == 409
           && change(["what": "autoWait", "value": 0]).0 == 409, "turning on, a wider scope, a feature and a shorter wait ask first")
    expect(change(["what": "autoLength", "value": 3600], confirm: true).0 == 200 && change(["what": "autoScope", "value": "all"], confirm: true).0 == 200
           && AutoApproval.active() && AutoApproval.scope == .all, "confirmed they hold")
    expect(change(["what": "capability", "capability": "screen", "value": "on"], confirm: true).0 == 200
           && AICapabilities.rule(account, .screen) == .on && perms.title(AICapabilities.key(.screen)).hasPrefix(L("모든 AI", "All AIs")),
           "a confirmed capability holds for every AI, logged as all AIs'")
    expect(change(["what": "autoLength", "value": 1234], confirm: true).0 == 400 && change(["what": "capability", "capability": "screen", "value": "sometimes"], confirm: true).0 == 400
           && change(["what": "capability", "capability": "terminal", "value": "ask"], confirm: true).0 == 400,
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

    // The page's key and the pairing: in the settings (the test home's), the key kept until a new one is made.
    let server = PhoneServer(enabled: false), before = server.key
    UserDefaults.app.set("old-page-key", forKey: PhoneServer.keyKey)
    expect(server.key == "old-page-key" && server.key == "old-page-key", "the key in the settings keeps working")
    UserDefaults.app.removeObject(forKey: PhoneServer.keyKey)
    let made = server.key
    expect(made.count >= 32 && server.key == made && UserDefaults.app.string(forKey: PhoneServer.keyKey) == made, "a missing key is made once and kept")
    expect(perms.paired && UserDefaults.app.string(forKey: PhoneKeys.permission) == PhonePermissions.hash(phoneKey),
           "the pairing keeps only the phone key's hash")
    PhoneKeys.set(PhoneKeys.page, before)
    expect(server.handle(RemoteRequest(method: "GET", path: "/api/perm")).status == 200, "PhoneServer hands /api/perm to it")
    expect(call("POST", ["unpair"], key: aiKey).0 == 403 && call("POST", ["unpair"], key: phoneKey).0 == 200 && !perms.paired,
           "only the paired phone may unpair itself")
    print("PASS: phone permissions (/api/perm snapshot, pairing, widening confirm, stale version, log, pushes, page key in the settings)")
}
