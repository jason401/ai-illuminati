import Foundation
import AIAccounts
import AILocalization

// 활동: one record per assistant turn and per digest, so the user can see what the assistant did and how, the quiet
// ones too. runs/YYYY-MM-DD/<id>.json (0600, kept AssistantRun.keepDays) and the prompt beside it as <id>.prompt.txt.
// Only what the app itself saw: why it woke, what the prompt held, each tool call (input and result) and the final text.
// The engine's own reasoning inside the CLI is not recorded (the assistant runs Claude and Codex with no session file).
// Like audit.jsonl it stays on the Mac that ran it; the iPhone reads it through that Mac.
public struct AssistantRun: Codable, Identifiable, Equatable {
    public enum Kind: String, Codable { case turn, digest }
    public enum Outcome: String, Codable { case running, answered, brief, quiet, failed, digest }
    public struct Tool: Codable, Equatable {
        public var name: String
        public var at: Date
        public var seconds: Double
        public var input: String
        public var output: String
        public var failed: Bool
    }
    public static let keepDays = 30
    static let cap = 4096

    public var id: String
    public var kind: Kind
    public var started: Date
    public var ended: Date? = nil
    public var trigger: String               // AssistantTrigger.Kind raw value, or "digest"
    public var reason: String
    public var payload: String? = nil        // what it woke for (a mail header, the user's words), capped
    public var engine: String? = nil
    public var attempts: [String]? = nil     // engines that failed first in the same turn ("Claude (개인): usage limit")
    public var tainted = false
    public var reads: [String] = []          // what the turn was given: one line per prompt section
    public var promptBytes: Int? = nil
    public var tools: [Tool] = []
    public var outcome: Outcome = .running
    public var answer: String? = nil         // the final text, a quiet one's too, capped
    public var why: String? = nil            // why it failed, or the digest's reason
    public var message: UUID? = nil          // the lane message it posted
    public var asked: UUID? = nil            // the user's message it answered
    public var changes: [String]? = nil      // a digest's changed lines
    public var facts: [String]? = nil        // a digest's saved facts ("subject: text")
    public var held: [String]? = nil         // after outside writing: calls held (a card, a refusal) and cards the turn made

    static func capped(_ text: String, _ limit: Int = cap) -> String {
        text.count <= limit ? text : String(text.prefix(limit)) + "\n… (" + L("잘림", "cut") + ")"
    }
    public var seconds: Double? { ended.map { $0.timeIntervalSince(started) } }
    public var outside: Bool { tainted || tools.contains { AssistantPolicy.readsOutside($0.name) } }
    public var lane: Bool { message != nil }
    // Outside writing that changed something: a card was made or a call held or refused. Only this is marked orange; a turn
    // that read a mail and ended quietly keeps `outside` (the detail's grey tag) but no warning on its row.
    static let cardTools: Set<String> = ["assistant_propose_plan", "assistant_propose_rule", "assistant_settings_set", "assistant_request_access"]
    // held is filled only once the turn had outside writing (AssistantCenter.heldLocked), also writing a search brought in.
    public var outsideHeld: Bool { !(held ?? []).isEmpty }

    // What the turn left behind, by its successful tool calls (a digest: its facts).
    public var left: [(label: String, count: Int)] {
        if kind == .digest { return [(L("사실", "facts"), facts?.count ?? 0)] }
        let groups: [(String, Set<String>)] = [
            (L("사실", "facts"), ["assistant_fact_add", "assistant_fact_expire"]), (L("메모", "notes"), ["assistant_self_note"]),
            (L("카드", "cards"), ["assistant_propose_plan", "assistant_propose_rule"]),
            (L("설정", "settings"), ["assistant_settings_set"]), (L("깨움", "wakes"), ["assistant_schedule_wake"]),
            (L("할 일", "ledger"), ["assistant_ledger_add", "assistant_ledger_update"])]
        return groups.map { group in (group.0, tools.filter { !$0.failed && group.1.contains($0.name) }.count) }
    }
    // A plan or rule the app refused (the policy said no): shown orange.
    public var refused: Int { tools.filter { $0.failed && $0.name.hasPrefix("assistant_propose") }.count }

    // The prompt's sections, one line each ("Today so far · 12 lines"): what the turn read without a tool.
    static func sections(_ prompt: String) -> [String] {
        var result: [(String, Int)] = []
        for line in prompt.components(separatedBy: "\n") {
            if line.hasPrefix("["), line.hasSuffix("]") || line.contains("] "), let close = line.firstIndex(of: "]"),
               line.distance(from: line.startIndex, to: close) < 90 {
                result.append((String(line[line.index(after: line.startIndex)..<close]), 0))
            } else if !line.trimmingCharacters(in: .whitespaces).isEmpty, !result.isEmpty {
                result[result.count - 1].1 += 1
            }
        }
        return result.filter { !["Who you are", "How you work"].contains($0.0) }
            .map { "\($0.0) · " + L("\($0.1)줄", "\($0.1) lines") }
    }
}

extension AssistantStore {
    private var runsFolder: URL { root.appendingPathComponent("runs") }
    private func runFile(_ id: String, day: String, _ suffix: String = ".json") -> URL? {
        guard id.range(of: #"^[A-Za-z0-9-]{1,64}$"#, options: .regularExpression) != nil,
              day.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil else { return nil }
        return runsFolder.appendingPathComponent(day).appendingPathComponent(id + suffix)
    }
    private func writePrivate(_ data: Data, to file: URL) {
        try? fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard (try? data.write(to: file, options: .atomic)) != nil else { return }
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }

    func saveRun(_ run: AssistantRun, prompt: String? = nil) {
        let day = Self.day(run.started)
        guard let file = runFile(run.id, day: day), let data = try? Self.encoder.encode(run) else { return }
        lock.lock(); defer { lock.unlock() }
        writePrivate(data, to: file)
        if let prompt, let text = runFile(run.id, day: day, ".prompt.txt") { writePrivate(Data(prompt.utf8), to: text) }
    }
    func removeRun(_ run: AssistantRun) {
        let day = Self.day(run.started)
        lock.lock(); defer { lock.unlock() }
        for suffix in [".json", ".prompt.txt"] { if let file = runFile(run.id, day: day, suffix) { try? fm.removeItem(at: file) } }
    }
    func removeRunPrompt(_ run: AssistantRun) {
        guard let file = runFile(run.id, day: Self.day(run.started), ".prompt.txt") else { return }
        lock.lock(); defer { lock.unlock() }
        try? fm.removeItem(at: file)
    }
    // One day's runs, newest first.
    func runs(day: String) -> [AssistantRun] {
        guard let folder = runFile("x", day: day)?.deletingLastPathComponent() else { return [] }
        lock.lock(); defer { lock.unlock() }
        let files = ((try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []).filter { $0.pathExtension == "json" }
        return files.compactMap { try? Self.decoder.decode(AssistantRun.self, from: Data(contentsOf: $0)) }.sorted { $0.started > $1.started }
    }
    func run(_ id: String, day: String) -> AssistantRun? {
        guard let file = runFile(id, day: day) else { return nil }
        lock.lock(); defer { lock.unlock() }
        return (try? Data(contentsOf: file)).flatMap { try? Self.decoder.decode(AssistantRun.self, from: $0) }
    }
    func runPrompt(_ id: String, day: String) -> String? {
        guard let file = runFile(id, day: day, ".prompt.txt") else { return nil }
        lock.lock(); defer { lock.unlock() }
        return try? String(contentsOf: file, encoding: .utf8)
    }
    // Days with records, newest first.
    func runDays() -> [String] {
        lock.lock(); defer { lock.unlock() }
        return ((try? fm.contentsOfDirectory(atPath: runsFolder.path)) ?? [])
            .filter { $0.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil }.sorted(by: >)
    }
    // Days older than keepDays go (to the Trash only through rm; these are removed for good: they may hold mail bodies).
    func pruneRuns(now: Date = Date()) {
        let oldest = Self.day(Calendar.current.startOfDay(for: now).addingTimeInterval(-Double(AssistantRun.keepDays) * 86_400))
        for day in runDays() where day < oldest {
            lock.lock(); try? fm.removeItem(at: runsFolder.appendingPathComponent(day)); lock.unlock()
        }
    }
    func clearRuns() {
        lock.lock(); defer { lock.unlock() }
        try? fm.removeItem(at: runsFolder)
    }
}

extension AssistantCenter {
    // MARK: 활동 (the runs)
    func beginRun(_ trigger: AssistantTrigger, room: UUID, engine: Account?, prompt: String, at: Date, earlier: AssistantRun?) -> AssistantRun? {
        guard settings.logsActivity else { return nil }
        var run = AssistantRun(id: room.uuidString, kind: .turn, started: at, trigger: trigger.kind.rawValue,
                               reason: AssistantRun.capped(trigger.reason, 500))
        run.payload = (trigger.payload?.isEmpty == false) ? AssistantRun.capped(trigger.payload ?? "") : nil
        run.engine = engine.map(Self.label)
        run.attempts = earlier?.attempts
        run.tools = earlier?.tools ?? []
        run.held = earlier?.held
        run.tainted = trigger.tainted
        run.reads = AssistantRun.sections(prompt)
        run.promptBytes = prompt.utf8.count
        run.asked = trigger.message
        store.saveRun(run, prompt: prompt)
        return run
    }

    // A call the gateway answered without running it (a card, a refusal): kept only once outside writing is in the turn,
    // so a card made before the mail was read does not mark the row.
    public func recordHeld(_ name: String, for room: UUID) {
        lock.lock()
        let live = heldLocked(name, room)
        lock.unlock()
        if let live { DispatchQueue.main.async { if self.liveRun?.id == live.id { self.liveRun = live } } }
    }
    private func heldLocked(_ name: String, _ room: UUID) -> AssistantRun? {
        guard rooms[room]?.outside == true || rooms[room]?.profile == .tainted,
              let held = rooms[room]?.run.map({ ($0.held ?? []) + [name] }) else { return nil }
        rooms[room]?.run?.held = held
        return rooms[room]?.run
    }

    // Every tool call of an assistant turn, from the App's gateway (any thread): its input and result, capped.
    public func recordTool(_ name: String, arguments: [String: Any], result: [String: Any], seconds: Double, for room: UUID) {
        let input = (try? JSONSerialization.data(withJSONObject: arguments, options: [.sortedKeys])).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
        let output = (result["content"] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }.joined(separator: "\n")
        let tool = AssistantRun.Tool(name: name, at: now().addingTimeInterval(-seconds), seconds: seconds, input: AssistantRun.capped(input),
                                     output: AssistantRun.capped(output), failed: result["isError"] as? Bool == true)
        lock.lock()
        rooms[room]?.run?.tools.append(tool)
        if AssistantRun.cardTools.contains(name) { _ = heldLocked(name, room) }
        // What the next engine needs to tell a done change from one to retry: the call, its target and its result.
        rooms[room]?.called.append("\(name) \(input.prefix(300)) → " + (tool.failed ? "failed: " : "ok: ") + String(output.prefix(200)))
        // A private read's text, for the clean run's goal check (what only it holds stays out of the goal).
        // Kept whole; past AssistantGoal.privateTotal the turn starts no clean run rather than check part of it.
        if Self.keptForGoal(name), !tool.failed, !output.isEmpty, let total = rooms[room]?.web.privateTexts.reduce(0, { $0 + $1.utf16.count }) {
            if total + output.utf16.count > AssistantGoal.privateTotal { rooms[room]?.web.privateOverflow = true }
            else { rooms[room]?.web.privateTexts.append(output) }
        }
        let live = rooms[room]?.run
        lock.unlock()
        if let live { DispatchQueue.main.async { if self.liveRun?.id == live.id { self.liveRun = live } } }
    }

    func endRun(_ run: AssistantRun?, at: Date, _ change: (inout AssistantRun) -> Void) {
        guard var run else { return }
        if liveRun?.id == run.id { liveRun = nil }
        // Erased (the window's button) while it ran: it does not come back.
        if let cleared = runsCleared, run.started <= cleared { activityVersion += 1; return }
        run.ended = at
        change(&run)
        store.saveRun(run)
        if AssistantStore.day(run.started) == AssistantStore.day(at) || recentRuns.contains(where: { $0.id == run.id }) {
            recentRuns.removeAll { $0.id == run.id }
            recentRuns.insert(run, at: 0)
        }
        activityVersion += 1
    }

    // The last week's records for the lane's folded lines and the answers' "어떻게 했는지"; read off the main thread.
    public func loadRecentRuns() {
        let store = self.store, at = now(), cleared = runsCleared
        DispatchQueue.global(qos: .utility).async { [weak self] in
            store.pruneRuns(now: at)
            let days = store.runDays().prefix(7)
            let runs = days.flatMap { store.runs(day: $0) }
            DispatchQueue.main.async {
                guard let self, self.runsCleared == cleared else { return }   // an erase since: this read is stale
                self.recentRuns = runs; self.activityVersion += 1
            }
        }
    }

    public func runs(day: String) -> [AssistantRun] {
        var list = store.runs(day: day)
        if let live = liveRun, AssistantStore.day(live.started) == day {
            list.removeAll { $0.id == live.id }
            list.insert(live, at: 0)
        }
        return list
    }
    public func run(_ id: String, day: String) -> AssistantRun? { liveRun?.id == id ? liveRun : store.run(id, day: day) }
    public func runPrompt(_ id: String, day: String) -> String? { store.runPrompt(id, day: day) }
    public func runDays() -> [String] {
        let today = AssistantStore.day(now())
        let days = store.runDays()
        return days.contains(today) ? days : [today] + days
    }
    public func runFor(message id: UUID) -> AssistantRun? { recentRuns.first { $0.message == id } }
    public func clearActivity() {
        runsCleared = now()
        store.clearRuns()
        recentRuns = []
        if let live = liveRun { lock.lock(); for key in rooms.keys where rooms[key]?.run?.id == live.id { rooms[key]?.run = nil }; lock.unlock() }
        liveRun = nil
        activityVersion += 1
    }

    // 잊기: the records of that message (the turn it asked, the answer it is) go whole; another record whose prompt, tools
    // or answer quote it loses its prompt file and, when the record itself holds the words, the record.
    func forgetRuns(_ id: UUID, words: String) {
        let needle = words.trimmingCharacters(in: .whitespacesAndNewlines)
        let pieces = ([needle] + needle.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { $0.count >= 12 })
            .filter { $0.count >= 4 }
        func quotes(_ text: String?) -> Bool { guard let text else { return false }; return pieces.contains(where: text.contains) }
        for day in store.runDays() {
            for run in store.runs(day: day) {
                let fields = [run.payload, run.answer, run.why] + run.tools.flatMap { [$0.input, $0.output] } + (run.changes ?? []).map(Optional.some)
                if run.asked == id || run.message == id || fields.contains(where: quotes) {
                    store.removeRun(run)
                    recentRuns.removeAll { $0.id == run.id }
                } else if quotes(store.runPrompt(run.id, day: day)) {
                    store.removeRunPrompt(run)
                }
            }
        }
        activityVersion += 1
    }

    // The same subject saved differently again by the digests of one day ("쉬는 날" → "쉬는 날 아님" → "쉬는 날").
    public static func flips(_ runs: [AssistantRun]) -> Int {
        var last: [String: String] = [:], count = 0
        for run in runs.filter({ $0.kind == .digest }).sorted(by: { $0.started < $1.started }) {
            for line in run.facts ?? [] {
                guard let cut = line.range(of: ": ") else { continue }
                let subject = AssistantFact.topic(String(line[..<cut.lowerBound])), text = String(line[cut.upperBound...])
                if let before = last[subject], before != text { count += 1 }
                last[subject] = text
            }
        }
        return count
    }

    // MARK: the iPhone page's 활동 sheet (GET /api/assistant/activity[?day=], /api/assistant/run/<id>?day=)
    public static func remoteRun(_ run: AssistantRun, detail: Bool) -> [String: Any] {
        let iso = ISO8601DateFormatter()
        var row: [String: Any] = ["id": run.id, "kind": run.kind.rawValue, "at": iso.string(from: run.started), "trigger": run.trigger,
                                  "reason": run.reason, "outcome": run.outcome.rawValue, "engine": run.engine ?? "", "outside": run.outside,
                                  "tools": run.tools.count, "seconds": run.seconds ?? 0, "refused": run.refused, "lane": run.lane,
                                  "held": run.outsideHeld]
        if let answer = run.answer { row["answer"] = String(answer.prefix(detail ? AssistantRun.cap + 40 : 160)) }
        if let why = run.why { row["why"] = why }
        guard detail else { return row }
        row["payload"] = run.payload ?? ""
        row["attempts"] = run.attempts ?? []
        row["reads"] = run.reads
        row["promptBytes"] = run.promptBytes ?? 0
        row["changes"] = run.changes ?? []
        row["facts"] = run.facts ?? []
        row["left"] = run.left.filter { $0.count > 0 }.map { ["label": $0.label, "count": $0.count] }
        row["calls"] = run.tools.map { ["name": $0.name, "at": iso.string(from: $0.at), "seconds": $0.seconds, "input": $0.input, "output": $0.output, "failed": $0.failed] as [String: Any] }
        if let message = run.message { row["message"] = message.uuidString }
        return row
    }
    public func remoteActivity(day: String?) -> [String: Any] {
        guard enabled else { return ["enabled": false, "runs": []] }
        guard isOwner else { return ["enabled": true, "owner": false, "ownerName": owner?.name ?? "", "runs": []] }
        let day = day.flatMap { $0.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil ? $0 : nil } ?? AssistantStore.day(now())
        let list = runs(day: day)
        return ["enabled": true, "owner": true, "day": day, "days": Array(runDays().prefix(AssistantRun.keepDays)), "logging": settings.logsActivity,
                "flips": Self.flips(list), "runs": list.map { Self.remoteRun($0, detail: false) }]
    }
    public func remoteRunDetail(_ id: String, day: String) -> [String: Any]? {
        guard enabled, isOwner, let run = run(id, day: day) else { return nil }
        return Self.remoteRun(run, detail: true)
    }
}
