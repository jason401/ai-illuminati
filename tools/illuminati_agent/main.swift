import Foundation
import AIRuntime
import AIWorkspace

// illuminati-agent: the Illuminati loop (AIRuntime's LocalAgent) on one folder, from the terminal, so the coding
// benchmark (tools/local_agent_bench) runs it like Hermes. Build: zsh tools/illuminati_agent/build.sh [OUT].
//   illuminati-agent --workdir DIR (--prompt-file FILE | --prompt TEXT) [--check '["python3","-m","unittest"]']
//                    [--base-url http://127.0.0.1:11434] [--model qwen3.5-9b-64k] [--max-calls 40] [--style hermes|basic]
//                    [--context 65536]   (the token budget the loop folds older turns to fit, stage 4)
//                    [--api openai|ollama]   (ollama: Ollama's /api/chat with num_ctx, the way the app sends; default openai /v1)
// The file tools are the app's own bridge (app/resources/workspace_mcp.py, started as an MCP server on DIR only);
// delete is left out. The one command it may run is the --check command (run_check), never a free shell.
// --style hermes (the default, stage 2) shows the model Hermes's tools and brief (LocalAgent.hermesTools/codingBrief);
// basic (stage 1) shows the bridge's own tools with a short brief, kept to compare the two on the benchmark;
// hermes-short (stage 7) has Hermes's tools with that short brief (LocalAgent.shortBrief, what the app's hands use).
// Events go to standard output as JSON lines; the last one is {"type":"final"} or {"type":"failed"}.
// The real data folder is never chosen (AccountStore keeps its throwaway home): nothing of the real app is read or written.

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data(("illuminati-agent: " + message + "\n").utf8)); exit(2)
}
var options: [String: String] = [:]
var rest = Array(CommandLine.arguments.dropFirst())
while !rest.isEmpty {
    let key = rest.removeFirst()
    guard key.hasPrefix("--"), !rest.isEmpty else { fail("usage: --workdir DIR --prompt-file FILE [--check JSON] [--base-url URL] [--model NAME] [--max-calls N] [--style hermes|basic]") }
    options[String(key.dropFirst(2))] = rest.removeFirst()
}
guard let workdirOption = options["workdir"] else { fail("--workdir is needed") }
let workdir = URL(fileURLWithPath: workdirOption).resolvingSymlinksInPath()
guard let task = options["prompt"] ?? options["prompt-file"].flatMap({ try? String(contentsOfFile: $0, encoding: .utf8) }) else { fail("--prompt or --prompt-file is needed") }
let check: [String]? = options["check"].map { text in
    guard let list = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String], !list.isEmpty else { fail("--check must be a JSON list of strings") }
    return list
}
let address = (options["base-url"] ?? "http://127.0.0.1:11434").replacingOccurrences(of: "/v1", with: "").trimmingCharacters(in: CharacterSet(charactersIn: "/"))
let model = options["model"] ?? "qwen3.5-9b-64k"
let style = options["style"] ?? "hermes"
if !["hermes", "basic", "hermes-short"].contains(style) { fail("--style is hermes, basic or hermes-short") }
var limits = LocalAgent.Limits()
if let calls = options["max-calls"].flatMap(Int.init) { limits.calls = calls }
if let context = options["context"].flatMap(Int.init) { limits.contextTokens = context }
let bridgeScript = options["mcp"] ?? URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .appendingPathComponent("../../app/resources/workspace_mcp.py").standardized.path

func emit(_ object: [String: Any]) {
    guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else { return }
    FileHandle.standardOutput.write(data + Data("\n".utf8))
}

// The app's file bridge (AIWorkspace's WorkspaceFileBridge, the one the app gives a local model with hands). The work
// folder is its only root and the run's own folder (no backup needed: the benchmark folder is a throwaway Git copy).
func openBridge(script: String, root: URL) throws -> WorkspaceFileBridge {
    let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("illuminati-agent-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    let manifest: [String: Any] = ["roots": [["path": root.path, "directory": true, "writable": true]], "level": "write",
                                   "backup": "", "cache": scratch.appendingPathComponent("document-cache").path, "extractor": ""]
    let file = scratch.appendingPathComponent("workspace.json")
    try JSONSerialization.data(withJSONObject: manifest).write(to: file)
    return try WorkspaceFileBridge(command: "/usr/bin/python3", arguments: ["-I", script, file.path]) { try? FileManager.default.removeItem(at: scratch) }
}

// The registered check: the task's own command in the work folder, 300 s at most, its exit code and output.
func runCheck(_ command: [String]) -> LocalAgent.Output {
    let process = Process(), pipe = Pipe()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    process.arguments = command
    process.currentDirectoryURL = workdir
    process.standardOutput = pipe; process.standardError = pipe; process.standardInput = FileHandle.nullDevice
    var collected = Data()
    let lock = NSLock()
    pipe.fileHandleForReading.readabilityHandler = { handle in let data = handle.availableData; lock.lock(); collected.append(data); lock.unlock() }
    do { try process.run() } catch { return LocalAgent.Output("{\"error\": \"could not start the check: \(error.localizedDescription)\"}", failed: true) }
    let deadline = Date().addingTimeInterval(300)
    while process.isRunning && Date() < deadline { usleep(100_000) }
    let timedOut = process.isRunning
    if timedOut { process.terminate() }
    process.waitUntilExit()
    pipe.fileHandleForReading.readabilityHandler = nil
    lock.lock(); collected.append(pipe.fileHandleForReading.readDataToEndOfFile()); let text = String(decoding: collected, as: UTF8.self); lock.unlock()
    let code = timedOut ? "timed out after 300 s" : "\(process.terminationStatus)"
    // About 20 KB: a test's failure is usually at the end, so more of the end is kept (stage 4).
    let shown = text.count > 20_000 ? String(text.prefix(8_000)) + "\n[… \(text.count - 20_000) characters cut …]\n" + String(text.suffix(12_000)) : text
    return LocalAgent.Output("exit code: \(code)\n" + shown, failed: timedOut || process.terminationStatus != 0)
}

let bridge: WorkspaceFileBridge
do { bridge = try openBridge(script: bridgeScript, root: workdir) } catch { fail("could not start the file bridge: \(error.localizedDescription)") }
defer { bridge.close() }
let offered = ["list_files", "search_files", "read_document", "write_file", "edit_file"]
let bridged = bridge.listed.filter { offered.contains($0["name"] as? String ?? "") }
if bridged.count != offered.count { fail("the file bridge did not offer its file tools") }
var tools: [LocalAgent.Tool] = style != "basic" ? LocalAgent.hermesTools(folder: workdir.path) { offered.contains($0) ? bridge.call($0, $1) : LocalAgent.Output("{\"error\": \"not offered\"}", failed: true) }
    : bridged.map { tool in
        let name = tool["name"] as? String ?? ""
        return LocalAgent.Tool(name: name, description: tool["description"] as? String ?? "", parameters: tool["inputSchema"] as? [String: Any] ?? ["type": "object"]) { bridge.call(name, $0) }
    }
if let check {
    tools.append(LocalAgent.Tool(name: "run_check", description: "Run the task's check command (\(check.joined(separator: " "))) in the working folder and get its exit code and output. Takes no arguments; no other command can be run.",
                                 parameters: ["type": "object", "properties": [:]], aliases: ["check", "run_tests", "run_test", "test", "terminal", "run_command"]) { _ in runCheck(check) })
}

let system = style == "hermes" ? LocalAgent.codingBrief(folder: workdir.path, check: check?.joined(separator: " "))
    : style == "hermes-short" ? LocalAgent.shortBrief(folder: workdir.path, check: check?.joined(separator: " ")) : """
You are a coding agent working in the folder \(workdir.path). Use the tools to read, search and change files there; \
paths may be relative to that folder. Read a file before you change it, and change files only with the tools \
(edit_file for a small change, write_file for a whole file). \(check == nil ? "" : "Use run_check to check your work and fix what fails. ")\
Do not change tests unless asked. When the task is done, answer with a short report of what you changed.
"""
let begun = Date()
let send = options["api"] == "ollama" ? LocalHands.ollamaSend(model: model, context: limits.contextTokens) : LocalAgent.http(address: address)
let result = LocalAgent.run(model: model, system: system, task: task, tools: tools, send: send, limits: limits) { event in
    switch event {
    case .text(let text): emit(["type": "text", "text": text])
    case .call(let name, let arguments): emit(["type": "tool_call", "name": name, "arguments": arguments])
    case .result(let name, let text, let failed): emit(["type": "tool_result", "name": name, "failed": failed, "text": String(text.prefix(2000))])
    case .compacted(let note): emit(["type": "compacted", "text": note])
    }
}
let seconds = NSDecimalNumber(string: String(format: "%.1f", Date().timeIntervalSince(begun)))
switch result {
case .success(let text):
    emit(["type": "final", "text": text, "seconds": seconds])
case .failure(let failure):
    let reason: String
    switch failure { case .missingTool: reason = "missing tool"; case .timedOut: reason = "timed out"; case .failed(let text): reason = text }
    emit(["type": "failed", "error": reason, "seconds": seconds])
    bridge.close(); exit(1)
}
