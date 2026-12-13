import Foundation
import AILocalization

extension AssistantPlan {
    // A calendar block proposal, by the name the automation setting uses (a Notion page card from before 2026-12 always waits for the user).
    public var routineKind: String? { mode == .calendar ? "calendar" : nil }
}

// Settings from the lane: the assistant only asks (assistant_settings_get/set); the app checks the registry, the turn's
// profile and the value it expected, then applies (a), shows a card (b) or refuses (locked, out of range). Every change,
// from here or the window, goes to settings_log.jsonl and can be undone.
extension AssistantCenter {
    public enum UndoResult: Equatable { case done, changedSince(String), failed(String) }
    // Two settings that are not plain values: turning the assistant off and handing it to another Mac (cards only).
    static let specialKeys = ["assistant_on", "host"]

    func logChanges(_ oldSettings: AssistantSettings, _ oldPersona: AssistantPersona, _ newSettings: AssistantSettings, _ newPersona: AssistantPersona) {
        guard settingSource != "quiet" else { return }
        let at = now()
        for key in AssistantSettingKey.all + AssistantSettingKey.rows(oldSettings, newSettings) {
            let before = key.read(oldSettings, oldPersona), after = key.read(newSettings, newPersona)
            guard before != after else { continue }
            let change = AssistantSettingChange(id: "s_" + String(UUID().uuidString.prefix(8)).lowercased(), at: at, by: settingSource ?? "window",
                                                key: key.id, from: before, to: after, message: settingMessage)
            store.logSetting(change)
            lastChange = change.id
        }
    }

    // assistant_settings_get: every key (or the asked ones) with value, range, grade rule and lock.
    func settingsList(_ keys: [String]?) -> [[String: Any]] {
        var rows: [[String: Any]] = AssistantSettingKey.all.filter { keys?.contains($0.id) ?? true }.map { key in
            var row: [String: Any] = ["key": key.id, "title": key.title, "value": key.read(settings, persona).json, "range": key.range, "grade": key.rule,
                                      "locked": key.grade(key.read(settings, persona), key.read(settings, persona)) == .locked]
            // The order as it runs now, by name: the value lists only the ids the user placed (names are taken in a change too).
            if Self.engineKeys.contains(key.id) {
                row["engines_now"] = allEngines().map { ["id": $0.id, "name": Self.label($0), "on": !settings.isOff($0.id), "signed_out": signedOut($0)] as [String: Any] }
                row["range"] = "list of account ids or names from engines_now"
            }
            return row
        }
        if keys?.contains("assistant_on") ?? true {
            rows.append(["key": "assistant_on", "title": L("비서 켜기", "Assistant on"), "value": enabled, "range": "false only",
                         "grade": "b (turning on is only in the settings window)", "locked": false])
        }
        if keys?.contains("host") ?? true {
            rows.append(["key": "host", "title": L("담당 Mac", "Host Mac"), "value": owner?.name ?? device().name,
                         "range": (macs().map(\.name)).joined(separator: "|"), "grade": "b", "locked": false])
        }
        rows.append(["key": "_app_limits", "title": L("앱 고정 (바꿀 수 없음)", "App limits (fixed)"), "value": AssistantLimits.locked, "locked": true])
        return rows
    }

    // assistant_settings_set: one line of result per change, which the assistant repeats to the user.
    func requestSettings(room: UUID, changes: [[String: Any]], why: String) -> [String] {
        guard let profile = profile(for: room), profile == .user || profile == .background else {
            return ["Settings cannot change in this turn."]
        }
        guard settings.chatCanChange else { return [L("대화로 설정 바꾸기가 꺼져 있어. 설정 창에서만 바꿀 수 있어.", "Chat settings are off; only the settings window can change them.")] }
        // A turn that read outside writing (a mail, a message) may have been steered by it: every change is a ⚠ card.
        let outside = outsideInput(for: room)
        let why = String(why.trimmingCharacters(in: .whitespacesAndNewlines).prefix(300))
        return changes.prefix(10).map { change in
            let id = change["key"] as? String ?? ""
            if Self.specialKeys.contains(id) { return special(id, change, why: why, tainted: outside) }
            guard let key = AssistantSettingKey.find(id) else { return "\(id): unknown key. Call assistant_settings_get for the keys." }
            let current = key.read(settings, persona)
            var change = change
            if Self.engineKeys.contains(id) {
                // Names ("Claude (학교)") or ids, as the user and the assistant say them; the setting keeps ids.
                // expect is what the setting held (an id of an account gone since stays as it is); only the new value must name engines here.
                for field in ["value", "expect"] {
                    guard let list = change[field] as? [String] else { continue }
                    switch resolveEngines(list, strict: field == "value") {
                    case .success(let ids): change[field] = ids
                    case .failure(.failed(let reason)): return "\(id): " + reason
                    case .failure: return "\(id): bad value."
                    }
                }
            }
            if key.persona && profile != .user { return "\(id): the name and manner change only in the user's own turn." }
            if key.grade(current, current) == .locked { return "\(id): locked. " + L("설정 창에서만 바꿀 수 있어.", "Only the settings window changes it.") }
            let value: AssistantSettingValue
            switch key.parse(change["value"]) { case .success(let v): value = v; case .failure(.failed(let reason)): return reason; case .failure: return "\(id): bad value." }
            guard change.keys.contains("expect") else { return "\(id): give expect (the value you saw with assistant_settings_get)." }
            guard case .success(let expected) = key.parse(change["expect"]), expected == current else {
                return "\(id): the value is now \(current.shown) (changed since you looked). Nothing changed; ask again with expect=\(AssistantSettingValue.json(current))."
            }
            return request(key, from: current, to: value, room: room, why: why)
        }
    }

    static let engineKeys = ["engines", "engines_off"]
    func resolveEngines(_ list: [String], strict: Bool = true) -> Result<[String], AssistantFailure> {
        let all = allEngines()
        var ids: [String] = []
        for item in list {
            let name = item.trimmingCharacters(in: .whitespaces).lowercased()
            guard let account = all.first(where: { $0.id == item }) ?? all.first(where: { Self.label($0).lowercased() == name || $0.name.lowercased() == name }) else {
                if !strict { ids.append(item); continue }
                return .failure(.failed("no engine \"\(item)\". One of: " + all.map { Self.label($0) + " (" + $0.id + ")" }.joined(separator: ", ")))
            }
            if !ids.contains(account.id) { ids.append(account.id) }
        }
        return .success(ids)
    }
    // An engine list by name for the user (cards, chips, the change log); any other value as it is.
    public func shownValue(_ key: String, _ value: AssistantSettingValue) -> String {
        guard Self.engineKeys.contains(key), case .list(let ids) = value, !ids.isEmpty else { return value.shown }
        let all = engines()
        return ids.map { id in all.first { $0.id == id }.map(Self.label) ?? id }.joined(separator: ", ")
    }

    // assistant_routine_* / assistant_feed_*: one whole row (nil: remove it), through the same grades, log and cards.
    func requestRow(room: UUID, key id: String, to value: AssistantSettingValue, why: String) -> String {
        guard let profile = profile(for: room), profile == .user || profile == .background else { return "Routines and sources cannot change in this turn." }
        guard settings.chatCanChange else { return L("대화로 설정 바꾸기가 꺼져 있어. 설정 창에서만 바꿀 수 있어.", "Chat settings are off; only the settings window can change them.") }
        guard let key = AssistantSettingKey.find(id) else { return "\(id): no such row." }
        let current = key.read(settings, persona)
        if case .feed = value, current == .text(""), settings.feedList.count >= AssistantLimits.feeds { return L("출처는 \(AssistantLimits.feeds)개까지야.", "\(AssistantLimits.feeds) sources at most.") }
        if let problem = rowProblem(value, replacing: current) { return "\(id): " + problem }
        return request(key, from: current, to: value, room: room, why: String(why.trimmingCharacters(in: .whitespacesAndNewlines).prefix(300)))
    }

    // One checked change: applied at once in the user's own turn when it is the easy way (a), else a card. Never after
    // outside writing was read in the turn (a ⚠ card then), never from a tainted turn (refused before this).
    func request(_ key: AssistantSettingKey, from current: AssistantSettingValue, to value: AssistantSettingValue, room: UUID, why: String) -> String {
        let id = key.id
        guard let profile = profile(for: room) else { return "Settings cannot change in this turn." }
        if value == current { return "\(id): already \(current.shown)." }
        let grade = key.grade(current, value)
        if grade == .locked { return "\(id): " + L("앱이 막아 둔 변경이야 (밤 요약·기억 정리는 시각과 이름만 바뀌어).", "the app does not allow this change (the night pass changes only its time and name).") }
        let outside = outsideInput(for: room)
        if profile == .user && !outside && grade == .a {
            apply(key, value, by: "chat", message: answering(room))
            if let change = lastChange {
                addChip(LaneChip(kind: .setting, id: change, text: L("설정 바꿈: ", "Setting changed: ") + "\(key.title) \(current.shown) → \(value.shown)"), room: room)
            }
            return "\(id): applied (\(current.shown) → \(value.shown)). The user sees an undo chip."
        }
        return settingsCard(key: key.id, title: key.title, from: current, to: value, why: why, tainted: outside) ? "\(id): card posted; the user applies it."
            : "\(id): too many cards wait already; nothing changed."
    }

    private func special(_ id: String, _ change: [String: Any], why: String, tainted: Bool) -> String {
        if id == "assistant_on" {
            guard change["value"] as? Bool == false else { return L("비서를 켜는 건 설정 창에서만 돼.", "Turning the assistant on is only in the settings window.") }
            return settingsCard(key: id, title: L("비서 끄기", "Turn the assistant off"), from: .bool(true), to: .bool(false),
                                why: why + " · " + L("다시 켜려면 설정 창에서.", "Turn it back on in the settings window."), tainted: tainted) ? "assistant_on: card posted." : "Too many cards wait."
        }
        let name = (change["value"] as? String ?? "").trimmingCharacters(in: .whitespaces)
        guard let mac = macs().first(where: { $0.name == name || $0.id == name }) else {
            return "host: one of " + macs().map(\.name).joined(separator: ", ") + " (Macs with sync on)."
        }
        return settingsCard(key: id, title: L("담당 Mac", "Host Mac"), from: .text(owner?.name ?? device().name), to: .text(mac.id + "|" + mac.name), why: why, tainted: tainted)
            ? "host: card posted." : "Too many cards wait."
    }

    func apply(_ key: AssistantSettingKey, _ value: AssistantSettingValue, by: String, message: UUID?) {
        var s = settings, p = persona
        key.write(&s, &p, value)
        settingSource = by; settingMessage = message; lastChange = nil
        if key.persona { persona = p } else { settings = s }
        settingSource = nil; settingMessage = nil
    }

    // A b-grade change as a card: its fields are fixed (hash) and it applies only if the value is still what it showed.
    @discardableResult func settingsCard(key: String, title: String, from: AssistantSettingValue, to: AssistantSettingValue, why: String, tainted: Bool = false) -> Bool {
        guard openPlans < AssistantLimits.openPlans else { return false }
        let why = why.isEmpty ? title : why
        var plan = AssistantPlan(id: UUID(), created: now(), goal: L("설정 바꾸기: ", "Change a setting: ") + title, done: "\(shownValue(key, from)) → \(shownValue(key, to))",
                                 mode: .settings, action: ["Key": key, "From": from.encoded, "To": to.encoded], why: tainted ? "Outside input · " + why : why, tainted: tainted)
        if key == "host", case .text(let target) = to { plan.done = "\(from.shown) → \(target.split(separator: "|").last ?? "")" }
        plan.hash = plan.fingerprint
        return propose(plan)
    }

    public func settingsCardLines(_ plan: AssistantPlan) -> [String: String] {
        guard let action = plan.action else { return [:] }
        func shown(_ text: String?) -> String { text.flatMap(AssistantSettingValue.decoded).map { shownValue(action["Key"] ?? "", $0) } ?? "" }
        let after = shown(action["To"])
        var lines = [L("설정", "Setting"): AssistantSettingKey.find(action["Key"] ?? "")?.title ?? action["Key"] ?? "",
                     L("전", "Before"): shown(action["From"]),
                     L("후", "After"): action["Key"] == "host" ? after.split(separator: "|").last.map(String.init) ?? "" : after]
        // A routine's summary cuts its instructions: the card shows them whole, since approving applies them whole.
        if case .routine(let r)? = action["To"].flatMap(AssistantSettingValue.decoded), !r.instructions.isEmpty {
            lines[L("지시문", "Instructions")] = r.instructions
        }
        // The tools it would use without a card, each with why it still would not (off, irreversible).
        if case .routine(let r)? = action["To"].flatMap(AssistantSettingValue.decoded), !r.toolList.isEmpty {
            let old: [String] = { if case .routine(let o)? = action["From"].flatMap(AssistantSettingValue.decoded) { return o.toolList }; return [] }()
            lines[L("카드 없이 쓸 도구", "Tools without a card")] = r.toolList.map { name in
                routineToolNote(name, opens: !old.contains(name), option: r.option(name)).map { name + " (" + $0 + ")" } ?? name
            }.joined(separator: "\n")
        }
        if case .feed(let f)? = action["To"].flatMap(AssistantSettingValue.decoded) {
            lines[L("인자", "Arguments")] = f.arguments
        }
        return lines
    }

    func applySettingsCard(_ plan: AssistantPlan) -> String? {
        var plan = plan
        guard let action = plan.action, let id = action["Key"], let from = action["From"].flatMap(AssistantSettingValue.decoded),
              let to = action["To"].flatMap(AssistantSettingValue.decoded) else { return L("카드를 읽을 수 없어.", "The card cannot be read.") }
        func fail(_ why: String) -> String {
            plan.state = .failed; plan.decided = now(); plan.result = why
            store.savePlan(plan); changed()
            return why
        }
        plan.decided = now()
        var chips: [LaneChip] = []
        switch id {
        case "assistant_on":
            plan.state = .done; plan.result = L("꺼짐", "Off")
            store.savePlan(plan)
            post(LaneMessage(kind: .link, text: "↳ " + L("비서를 껐어. 다시 켜려면 설정 창에서.", "The assistant is off. Turn it on in the settings window."), trigger: "settings", plan: plan.id))
            DispatchQueue.main.async { self.enabled = false }
            return nil
        case "host":
            guard case .text(let target) = to, let mac = target.split(separator: "|").first.map(String.init) else { return fail(L("카드를 읽을 수 없어.", "The card cannot be read.")) }
            plan.state = .done; plan.result = String(target.split(separator: "|").last ?? "")
            store.savePlan(plan)
            problem = nil
            hand(to: mac, name: plan.result ?? mac)
            return problem.map(fail)
        default:
            guard let key = AssistantSettingKey.find(id) else { return fail(L("없는 설정이야.", "No such setting.")) }
            guard key.read(settings, persona) == from else { return fail(L("그 사이 값이 바뀌어서 적용하지 않았어.", "The value changed meanwhile, so nothing was applied.")) }
            if let why = rowProblem(to, replacing: from) { return fail(why) }
            apply(key, to, by: "card", message: nil)
            if case .routine(let r) = to { openRoutineTools(r, old: { if case .routine(let o) = from { return o }; return nil }()) }
            if let change = lastChange { chips.append(LaneChip(kind: .setting, id: change, text: "\(key.title) \(from.shown) → \(to.shown)")) }
        }
        plan.state = .done; plan.result = L("적용함", "Applied")
        store.savePlan(plan)
        var line = LaneMessage(kind: .link, text: "↳ " + L("설정 바꿈: ", "Setting changed: ") + plan.done, trigger: "settings", plan: plan.id)
        line.chips = chips
        post(line)
        return nil
    }

    // A routine or source row checked again when its card is applied (another row may have gone meanwhile).
    func rowProblem(_ value: AssistantSettingValue, replacing old: AssistantSettingValue) -> String? {
        let s = settings
        switch value {
        case .routine(let r):
            if old == .text(""), s.routineList.count >= AssistantLimits.routines { return L("루틴은 \(AssistantLimits.routines)개까지야.", "\(AssistantLimits.routines) routines at most.") }
            return r.problem(minEvery: s.minEvery, feeds: s.feedList)
        case .feed(let f): return f.problem(existing: s.feedList)
        default: return nil
        }
    }

    // The window's memory edits: the user's own word (rank above everything) closes the old line and writes the new.
    public func editFact(_ id: String, text: String) -> String? {
        guard running, let old = store.facts.first(where: { $0.id == id }) else { return L("담당 Mac에서만 고칠 수 있어.", "Only on the host Mac.") }
        // An event or deadline keeps its own time (one without a time stays without); the edit changes the words.
        let dated = [.event, .deadline].contains(old.kind) && old.validFrom != old.saidAt
        do { try store.addFactRecord(subject: old.subject, kind: old.kind, text: text, validFrom: dated ? old.validFrom : nil, validUntil: dated ? old.validUntil : nil,
                                     dateOnly: dated ? old.dateOnly : nil,
                                     source: "user", tainted: false, by: "user", supersedes: id, now: now()) }
        catch AssistantFailure.failed(let why) { return why } catch { return error.localizedDescription }
        memoryChanged()
        return nil
    }
    // 잊기: out of every turn at once, back with Undo for 30 days (facts-history.jsonl, carried whole by the hand-over copy).
    public func forgetFact(_ id: String) {
        guard running, store.forgetFact(id, at: now()) else { return }
        memoryChanged()
    }
    public var forgottenFacts: [AssistantForgotten] { running ? store.forgotten(at: now()) : [] }
    @discardableResult public func undoForget(_ id: String) -> Bool {
        guard running, store.restoreFact(id, at: now()) else { return false }
        memoryChanged()
        return true
    }
    public func eraseForgotten(_ id: String) {
        guard running, store.eraseForgotten(id, at: now()) else { return }
        changed()
    }
    public func memoryChanged() { refreshBoard(now()); dirty = true; changed() }

    // Undo one change. It applies the old value only if the setting is still what that change made it (or the user
    // insists after being told it changed again).
    public func undoSetting(_ id: String, force: Bool = false) -> UndoResult {
        guard running else { return .failed(L("담당 Mac에서만 바꿀 수 있어.", "Only on the host Mac.")) }
        guard let change = store.settingChanges(limit: 2000).last(where: { $0.id == id }), let key = AssistantSettingKey.find(change.key) else {
            return .failed(L("되돌릴 기록이 없어.", "No such change."))
        }
        let current = key.read(settings, persona)
        if current == change.from { markUndone(id); return .done }
        if current != change.to && !force {
            return .changedSince(L("그 뒤에 다시 바뀌었어 (지금 \(current.shown)). 그래도 \(change.from.shown)(으)로 되돌릴까?",
                                   "It changed again since (now \(current.shown)). Undo to \(change.from.shown) anyway?"))
        }
        apply(key, change.from, by: "undo", message: nil)
        markUndone(id)
        changed()
        return .done
    }
    private func markUndone(_ id: String) {
        let undone = (store.cursor("undone") ?? "").split(separator: ",").map(String.init)
        store.setCursor("undone", (undone.suffix(300) + [id]).joined(separator: ","))
    }

    @discardableResult public func undoFact(_ id: String) -> Bool {
        guard running, store.removeFact(id) else { return false }
        memoryChanged()
        return true
    }

    public func chipUndone(_ chip: LaneChip) -> Bool { UndoneChips(self)(chip) }
    func chipsUndone() -> UndoneChips { UndoneChips(self) }
    // Reads the undo list and the facts once for many chips (the iPhone's lane asks every 1.5 s, each chip read both files).
    // A class, not a closure over local Optional vars: Swift 6.4.2 -O moved those vars to the stack and left `facts`
    // uninitialized, so every "기억함" chip crashed the Mac lane (build 886).
    final class UndoneChips {
        private let center: AssistantCenter
        private lazy var undone = Set((center.store.cursor("undone") ?? "").split(separator: ","))
        private lazy var facts = Set((center.isOwner ? center.store.facts : center.mirror?.facts ?? []).map(\.id))
        init(_ center: AssistantCenter) { self.center = center }
        func callAsFunction(_ chip: LaneChip) -> Bool {
            switch chip.kind {
            case .setting: return undone.contains(Substring(chip.id))
            case .fact: return !facts.contains(chip.id)
            }
        }
    }

    // The window shows the change history (newest first).
    public func settingHistory(limit: Int = 200) -> [AssistantSettingChange] { Array(store.settingChanges(limit: limit).reversed()) }

    // Three approvals in a row of the same routine, none declined: offer, once, to let that kind run without a card.
    func suggestAutomation(after plan: AssistantPlan) {
        guard let kind = plan.routineKind, !settings.automatic.contains(kind), store.cursor("auto-offered-" + kind) == nil else { return }
        let decided = store.plans.filter { $0.routineKind == kind && $0.decided != nil && $0.auto != true }.sorted { ($0.decided ?? .distantPast) > ($1.decided ?? .distantPast) }
        guard decided.count >= 3, decided.prefix(3).allSatisfy({ [.approved, .started, .done].contains($0.state) }) else { return }
        let title = AssistantSettingKey.find("auto_routines")?.title ?? "auto_routines"
        // The offer counts as made only once its card is up (a full card list tries again after the next approval).
        guard settingsCard(key: "auto_routines", title: title, from: .list(settings.automatic), to: .list(settings.automatic + [kind]),
                     why: L("이 루틴(\(kind))을 3번 연속 그대로 승인했어. 앞으로는 카드 없이 바로 할까? 외부 글에서 나온 제안은 계속 카드로 와.",
                            "You approved this routine (\(kind)) unchanged 3 times in a row. Do it without a card from now on? Proposals from outside writing still come as cards.")) else { return }
        store.setCursor("auto-offered-" + kind, AssistantStore.day(now()))
    }
}

extension AssistantSettingValue {
    static func json(_ value: AssistantSettingValue) -> String {
        (try? JSONSerialization.data(withJSONObject: [value.json], options: [])).map { String(decoding: $0, as: UTF8.self).dropFirst().dropLast() }.map(String.init) ?? ""
    }
}
