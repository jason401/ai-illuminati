import Foundation
import AppKit
import AIAccounts
import AIModels
@testable import AIRuntime

/// ModelHub's run calls (A10) against the paths they wrap, one each: the same reply and the same launch. Claude is
/// tools/tests/fake_claude.py (FakeClaude, Answerer.toolForTests), pictures and Eye pretend servers on 127.0.0.1, and every
/// account folder is inside the test home.
func testModelHubRun() {
    let fm = FileManager.default
    expect(AccountStore.home != NSHomeDirectory() && !AccountStore.home.hasPrefix(NSHomeDirectory() + "/Library/Application Support/AI Illuminati"),
           "the test runs in its own home")
    let fake = FakeClaude()
    let folder = AccountStore.accountsDir + "/hub-run-claude"
    try? fm.createDirectory(atPath: folder, withIntermediateDirectories: true)
    let claude = Account(id: "hub-run-c", provider: .claude, name: "C", dir: folder)
    let gemini = Account(id: "hub-run-g", provider: .gemini, name: "G", dir: AccountStore.home + "/hub-run-gemini")
    ModelHub.update(accounts: [claude, gemini], usage: [:])
    defer { ModelHub.update(accounts: [], usage: [:]) }
    let run = RunConditions()
    func text(_ r: Result<String, ModelFailure>) -> String {
        switch r { case .success(let t): return t; case .failure(let f): return "failure: \(f)" }
    }
    func ids(_ args: [String]) -> [String] {
        args.map { $0.replacingOccurrences(of: #"[0-9A-Fa-f]{8}(-[0-9A-Fa-f]{4}){3}-[0-9A-Fa-f]{12}"#, with: "<id>", options: .regularExpression) }
    }
    // The old call, then the hub's, on the same scenario: the same reply, arguments, prompt and account folder.
    func same(_ what: String, _ steps: [[String: Any]], expect expected: String, old: () -> String, new: () -> String) {
        fake.steps(steps); let a = fake.use(old); let before = fake.calls()
        fake.steps(steps); let b = fake.use(new); let after = fake.calls()
        expect(a == expected && b == a && before.count == 1 && after.map { ids($0.args) } == before.map { ids($0.args) }
               && after.map(\.prompt) == before.map(\.prompt) && after.map(\.configDir) == before.map(\.configDir),
               "\(what) = the old path: \(a) / \(b) \(before.map(\.args)) \(after.map(\.args))")
    }
    let hello: [[String: Any]] = [["reply": "hello", "end": "finish"]]

    same("ask(account)", hello, expect: "hello", old: { text(Answerer.ask(claude, prompt: "Say hello", timeout: 30, run: run)) },
         new: { text(ModelHub.ask(claude, ModelRequest(prompt: "Say hello", timeout: 30, run: run), cancel: nil, progress: nil)) })
    same("ask(account) with progress", hello, expect: "hello",
         old: { text(Answerer.ask(claude, prompt: "Say hello", timeout: 30, run: run, progress: { _ in })) },
         new: { text(ModelHub.ask(claude, ModelRequest(prompt: "Say hello", timeout: 30, run: run), cancel: nil, progress: { _ in })) })
    same("ask(ref) with the pick's model and effort", hello, expect: "hello",
         old: { text(Answerer.ask(claude, prompt: "Say hello", timeout: 30, run: run.picking(model: "haiku", effort: "low"))) },
         new: { text(ModelHub.ask(.cloud(accountID: claude.id, model: "haiku", effort: "low"), ModelRequest(prompt: "Say hello", timeout: 30, run: run), cancel: nil)) })
    expect(fake.calls().first.map { $0.args.contains("haiku") } == true, "the pick's model reaches the CLI")
    let lock = NSLock()
    var oldPieces: [String] = [], newPieces: [String] = []
    same("stream(ref)", [["stream": [["text": "Hel"], ["text": "lo", "pause": 0.2]], "end": "finish"]], expect: "Hello",
         old: { text(Answerer.stream(claude, prompt: "Say hello", timeout: 30, run: run) { t in lock.withLock { oldPieces.append(t) } }) },
         new: { text(ModelHub.stream(.cloud(accountID: claude.id, model: nil, effort: nil), ModelRequest(prompt: "Say hello", timeout: 30, run: run),
                                     cancel: nil) { t in lock.withLock { newPieces.append(t) } }) })
    expect(!oldPieces.isEmpty && newPieces == oldPieces, "stream gives the same pieces: \(oldPieces) / \(newPieces)")
    expect(text(ModelHub.ask(.cloud(accountID: "gone", model: nil, effort: nil), ModelRequest(prompt: "x"), cancel: nil)).hasPrefix("failure"),
           "a reference to a removed account fails")

    // Ephemeral: Claude without a session keeps no transcript, as before; a model or call that would keep one fails unlaunched.
    same("ask(account) ephemeral", hello, expect: "hello", old: { text(Answerer.ask(claude, prompt: "Say hello", timeout: 30, run: run)) },
         new: { text(ModelHub.ask(claude, ModelRequest(prompt: "Say hello", timeout: 30, run: run, ephemeral: true), cancel: nil, progress: nil)) })
    expect(fake.calls().first?.args.contains("--no-session-persistence") == true, "the ephemeral call keeps no session")
    fake.steps(hello)
    let geminiEphemeral = fake.use { text(ModelHub.ask(gemini, ModelRequest(prompt: "Say hello", timeout: 30, run: run, ephemeral: true), cancel: nil, progress: nil)) }
    expect(geminiEphemeral.hasPrefix("failure") && fake.calls().isEmpty, "Gemini keeps every conversation: an ephemeral ask fails, nothing launched: \(geminiEphemeral)")
    var codexRun = RunConditions()
    let codex = Account(id: "hub-run-x", provider: .codex, name: "X", dir: AccountStore.home + "/hub-run-codex")
    expect(ModelHub.keepsRecord(codex, ModelRequest(prompt: "x", run: codexRun, ephemeral: true), watched: false) == nil
           && ModelHub.keepsRecord(codex, ModelRequest(prompt: "x", run: codexRun, ephemeral: true), watched: true) != nil,
           "Codex watched outside the screen keeps its log (no --ephemeral): refused")
    codexRun.screenTools = RunConditions.ScreenTools(finish: {})
    expect(ModelHub.keepsRecord(codex, ModelRequest(prompt: "x", run: codexRun, ephemeral: true), watched: true) == nil
           && ModelHub.keepsRecord(Illuminati.account, ModelRequest(prompt: "x", ephemeral: true), watched: false) != nil,
           "Codex on the screen stays ephemeral; a local model has no ephemeral run")

    // CLIAdapter.unlogged agrees with each CLI's real arguments: the no-transcript flag stays on exactly when it says so.
    for (provider, flag) in [(Account.Provider.claude, "--no-session-persistence"), (.codex, "--ephemeral"), (.gemini, "")] {
        guard let cli = CLIAdapters.adapter(provider) else { expect(false, "no adapter for \(provider)"); continue }
        for watched in [false, true] { for screen in [false, true] { for session in [false, true] {
            var conditions = RunConditions()
            if screen { conditions.screenTools = RunConditions.ScreenTools(finish: {}) }
            let call = CLICall(prompt: "hi", images: [], web: false, searchOnly: false,
                               session: session ? NativeSessionCall(id: UUID().uuidString, resume: false, directory: URL(fileURLWithPath: AccountStore.home)) : nil,
                               run: conditions, model: nil, effort: nil, timeout: 60, chatDir: AccountStore.home, outFile: AccountStore.home + "/out",
                               permissions: .init(terminal: false, web: false, chrome: false), watched: watched, streamed: watched, live: false, workspace: { $0 })
            let args = (try? cli.arguments(call).arguments) ?? []
            let kept = !flag.isEmpty && args.contains(flag)
            expect(!args.isEmpty && cli.unlogged(watched: watched, run: conditions, session: session) == kept,
                   "\(provider) watched \(watched) screen \(screen) session \(session): unlogged = \(flag) kept (\(kept)): \(args)")
        } } }
    }

    // Sessions: the hub's store is NativeSessions for the same account (new rooms, so both start a session).
    let turn = "[Complete transcript]\n[User]\nhi\n[SOLO TURN]\nAnswer the user."
    var oldNotes: [String] = [], newNotes: [String] = []
    same("sessions(account).ask", hello, expect: "hello",
         old: { text(NativeSessions().ask(claude, room: UUID(), prompt: turn, images: [], timeout: 30, token: DebateCancellation(), web: false, speaker: "C",
                                          invoke: { Answerer.ask(claude, prompt: $0, timeout: 30, images: $1, session: $2, run: run) }, note: { oldNotes.append($0) })) },
         new: { text(ModelHub.sessions(claude)!.ask(room: UUID(), prompt: turn, images: [], timeout: 30, token: DebateCancellation(), web: false, speaker: "C",
                                                    invoke: { ModelHub.ask(claude, ModelRequest(prompt: $0, images: $1, session: $2, timeout: 30, run: run), cancel: nil, progress: nil) },
                                                    note: { newNotes.append($0) })) })
    expect(fake.calls().first?.args.contains("--session-id") == true && !oldNotes.isEmpty && newNotes == oldNotes,
           "the turn went on in a session, with the same notes: \(oldNotes) / \(newNotes)")
    fake.steps(hello)
    let sessionEphemeral = fake.use {
        text(ModelHub.sessions(claude)!.ask(room: UUID(), prompt: turn, images: [], timeout: 30, token: DebateCancellation(), web: false, speaker: "C",
                                            invoke: { ModelHub.ask(claude, ModelRequest(prompt: $0, images: $1, session: $2, run: run, ephemeral: true), cancel: nil, progress: nil) },
                                            note: { _ in }))
    }
    expect(sessionEphemeral.hasPrefix("failure") && fake.calls().isEmpty, "an ephemeral turn in a session fails, nothing launched")
    expect((ModelHub.sessions(claude) != nil) == NativeSessions.eligible(claude) && (ModelHub.sessions(gemini) != nil) == NativeSessions.eligible(gemini)
           && ModelHub.sessions(gemini) == nil && SessionStore.turnMarker == NativeSessions.turnMarker
           && SessionStore.directory(UUID(uuidString: "00000000-0000-0000-0000-000000000001")!) == NativeSessions.directory(UUID(uuidString: "00000000-0000-0000-0000-000000000001")!),
           "sessions: eligible, the turn marker and the folder are NativeSessions'")
    // B7: pinnedAccount and reset through SessionStore match NativeSessions on disk.
    let pinRoom = UUID(), speakerTurn = "[Complete transcript]\n[User]\nhi\n[MODE3 SPEECH]\nSpeak.", sid = UUID().uuidString
    _ = ModelHub.sessions(claude)!.ask(room: pinRoom, prompt: speakerTurn, images: [], timeout: 30, token: DebateCancellation(), web: false, speaker: "C",
                                       invoke: { _, _, session in
                                           session?.call.observe(#"{"type":"result","session_id":"\#(sid)","is_error":false}"#)
                                           return .success("ok")
                                       }, note: { _ in })
    expect(SessionStore.pinnedAccount(.claude, room: pinRoom) == claude.id
           && SessionStore.pinnedAccount(.claude, room: pinRoom) == NativeSessions().pinnedAccount(.claude, room: pinRoom),
           "SessionStore.pinnedAccount reads the speaker saved by ask")
    try! SessionStore.reset(pinRoom)
    expect(SessionStore.pinnedAccount(.claude, room: pinRoom) == nil
           && NativeSessions().pinnedAccount(.claude, room: pinRoom) == nil,
           "SessionStore.reset invalidates the room's sessions")
    var ineligiblePrompt = "", ineligibleNote = ""
    _ = SessionStore.ask(gemini, room: pinRoom, prompt: speakerTurn, images: [], timeout: 30, token: DebateCancellation(),
                         web: false, speaker: "G", fresh: "fresh-only",
                         invoke: { p, _, s in ineligiblePrompt = p; expect(s == nil, "ineligible account gets no session"); return .success("ok") },
                         note: { ineligibleNote = $0 })
    expect(ineligiblePrompt == "fresh-only" && ineligibleNote.contains("Gemini"),
           "SessionStore.ask(_:…) falls back with fresh and the NativeSessions note for ineligible accounts")

    // The same names: chromeTools, wholeAnswer, encodeChat.
    let stream = [#"{"type":"assistant","message":{"id":"m1","content":[{"type":"text","text":"Before the tool."}]}}"#,
                  #"{"type":"assistant","message":{"id":"m2","content":[{"type":"text","text":"After it."}]}}"#,
                  #"{"type":"result","result":"After it."}"#].joined(separator: "\n")
    expect(ModelHub.chromeTools == Answerer.chromeTools
           && ModelHub.wholeAnswer("After it.", stream: stream, from: 0, to: 0) == ClaudeCLI.wholeAnswer("After it.", stream: stream, from: 0, to: 0)
           && ModelHub.wholeAnswer("After it.", stream: stream, from: 0, to: 0).contains("Before the tool."),
           "chromeTools and wholeAnswer are the old ones")
    // B8: the assistant's engine rules and the provider questions AssistantApp, ToolHub, AskUser and ProjectRun asked themselves.
    let local = Account(id: "hub-run-l", provider: .ollama, name: "L")
    let confined = Account(id: "hub-run-g-off", provider: .gemini, name: "G off", dir: AccountStore.home + "/hub-run-gemini-off")
    AICapabilities.set(.off, for: confined, .terminal); AICapabilities.set(.off, for: confined, .web)
    for account in [claude, codex, gemini, confined, local] {
        let old = account.provider == .claude || account.provider == .codex
            || (account.provider == .gemini && AICapabilities.rule(account, .terminal) == .off && AICapabilities.rule(account, .web) == .off)
        let listed = account.provider == .codex ? CodexUsage.binary != nil : old
        expect(ModelHub.assistantEngine(account) == old && ModelHub.assistantEngine(account, listed: true) == listed,
               "assistantEngine = the old App rule for \(account.provider)")
        expect(ModelHub.asksOutsideSandbox(account) == (account.provider == .codex)
               && account.provider.traits.searchOnly == [.claude, .codex].contains(account.provider)
               && (ModelHub.assistantPrefix(account, mcpOff: { ["MCP"] }) != nil) == (account.provider == .codex),
               "provider questions = the old ones for \(account.provider)")
    }
    expect(ModelHub.assistantArguments(codex, ["a", "exec", "b"]) == ["a", "exec", "--ignore-user-config", "--ignore-rules", "b"]
           && ModelHub.assistantArguments(claude, ["a", "exec"]) == ["a", "exec"]
           && ModelHub.plainPrefix(codex) == ["-c", "features.shell_tool=false", "-c", "web_search=\"disabled\""]
           && ModelHub.plainPrefix(claude).isEmpty && ModelHub.plainPrefix(gemini).isEmpty && ModelHub.plainPrefix(local).isEmpty
           && ModelHub.unusable(nil, model: "sonnet", usage: [:]) != nil
           && ModelHub.unusable(codex, model: "gpt-image-2", need: [.vision, .ephemeral], usage: [:]) != nil
           && ModelHub.unusable(gemini, model: "gemini-flash", need: [.vision, .ephemeral], usage: [:]) != nil
           && ModelHub.unusable(claude, model: "sonnet", need: [.vision, .ephemeral], usage: [:], broken: ["\(claude.id)|sonnet": "credits"]) == "credits"
           && ModelHub.unusable(claude, model: "sonnet", need: [.vision, .ephemeral], usage: [:], allow: { _ in "blocked" }) == "blocked"
           && ModelHub.assistantPrefix(codex, mcpOff: { ["MCP"] }) == ["MCP", "-a", "never", "-c", "web_search=\"disabled\"",
                "-c", "features.multi_agent=false", "-c", "features.apps=false", "-c", "features.unified_exec=false",
                "-c", "features.shell_snapshot=false", "-c", "allow_login_shell=false"],
           "assistant arguments: Codex leaves the user's config, rules and MCP servers out")
    expect([Account.Provider.claude, .codex, .gemini, .ollama].map(\.traits.toolRules) == [.flags, .config, .plugin, .app],
           "toolRules: one form per CLI")
    for error in ["two-Mac model is busy", "nothing", LocalServer.defaultAddress] {
        expect(ModelHub.pairBusy(error) == LocalServer.isPairBlock(error), "pairBusy = LocalServer.isPairBlock")
    }
    let turns = [ModelTurn(role: "user", text: "Where is Seoul?"), ModelTurn(role: "assistant", text: "In Korea.")]
    // The same messages (a dictionary's key order in the JSON differs between two encodings).
    let encoded = ModelHub.encodeChat(system: "Be brief.", turns: turns, user: "And Busan?", for: Illuminati.account)
    let before = LocalChat.encode(system: "Be brief.", turns: [(user: "Where is Seoul?", assistant: "In Korea.")], user: "And Busan?")
    let messages = LocalChat.messages(encoded)
    expect(LocalChat.isEncoded(encoded) && messages.structured && messages.messages == LocalChat.messages(before).messages
           && messages.messages.map { $0["role"] ?? "" } == ["system", "user", "assistant", "user"], "encodeChat = LocalChat.encode: \(messages.messages)")

    // newPictures: the adapter's (Codex's generated_images).
    let images = codex.codexHome + "/generated_images/thread-9"
    try? fm.createDirectory(atPath: images, withIntermediateDirectories: true)
    try? Data("PNG".utf8).write(to: URL(fileURLWithPath: images + "/a.png"))
    let since = Date().addingTimeInterval(-60)
    expect(!CLIPictures.new(codex, since: since, sessions: nil).isEmpty
           && ModelHub.newPictures(codex, since: since, sessions: nil) == CLIPictures.new(codex, since: since, sessions: nil)
           && ModelHub.newPictures(codex, since: since, sessions: ["other"]) == CLIPictures.new(codex, since: since, sessions: ["other"]),
           "newPictures = the adapter's")

    modelHubDraw()
    modelHubScreen()
    print("PASS: ModelHub run calls = the old paths (ask, stream, ephemeral, sessions, chromeTools, wholeAnswer, encodeChat, newPictures, draw, screen session)")
}

/// draw(ref) = ImageEngine.draw with that model, through a pretend picture server.
private func modelHubDraw() {
    let fm = FileManager.default
    let ollama = LocalModel.server
    LocalModel.server = URL(string: "http://127.0.0.1:9")!
    defer { LocalModel.server = ollama }
    let enabled = UserDefaults.app.object(forKey: "localEnabled")
    UserDefaults.app.removeObject(forKey: "localEnabled")
    defer { UserDefaults.app.set(enabled, forKey: "localEnabled") }
    let folder = AccountStore.home + "/.cache/huggingface/hub/mlx-images"
    try? fm.removeItem(atPath: folder)
    defer { try? fm.removeItem(atPath: folder) }
    try! fm.createDirectory(atPath: folder + "/Tongyi-MAI--Z-Image-Turbo", withIntermediateDirectories: true)
    try! #"{"format": 1, "family": "z-image", "bytes": 1, "source": {"repo": "Tongyi-MAI/Z-Image-Turbo"}, "defaults": {"steps": 8, "size": "768x768"}}"#
        .write(toFile: folder + "/Tongyi-MAI--Z-Image-Turbo/manifest.json", atomically: true, encoding: .utf8)
    let server = AccountStore.home + "/hub_image_server.py"
    try! """
    import base64, json, sys
    from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
    class H(BaseHTTPRequestHandler):
        def log_message(self, *a): pass
        def do_GET(self):
            body = json.dumps({"data": [{"id": "z", "kind": "image"}]}).encode()
            self.send_response(200); self.send_header("Content-Length", str(len(body))); self.end_headers(); self.wfile.write(body)
        def do_POST(self):
            json.loads(self.rfile.read(int(self.headers["Content-Length"])))
            self.send_response(200); self.send_header("Content-Type", "text/event-stream"); self.end_headers()
            for i in (1, 2):
                self.wfile.write(b"data: " + json.dumps({"step": i, "of": 2}).encode() + b"\\n\\n"); self.wfile.flush()
            done = {"done": True, "b64_png": base64.b64encode(b"PNG-BYTES").decode(), "seconds": 1.0}
            self.wfile.write(b"data: " + json.dumps(done).encode() + b"\\n\\n")
    ThreadingHTTPServer(("127.0.0.1", int(sys.argv[1])), H).serve_forever()
    """.write(toFile: server, atomically: true, encoding: .utf8)
    let port = 26_000 + Int.random(in: 0..<2000)
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
    process.arguments = ["-I", server, String(port)]
    try! process.run()
    defer { process.terminate(); process.waitUntilExit() }
    let saved = ImageEngine.port
    ImageEngine.port = port
    defer { ImageEngine.port = saved }
    for _ in 0..<100 where LocalServer.models("http://127.0.0.1:\(port)", timeout: 0.2) == nil { Thread.sleep(forTimeInterval: 0.1) }
    let request = "A red fox in snow\nratio: 4:3\nseed: 7"
    var oldSteps: [Int] = [], newSteps: [Int] = []
    let old = ImageEngine.draw(request, cancellation: DebateCancellation(), progress: nil, steps: { step, _ in oldSteps.append(step) })
    let new = ModelHub.draw(.local(recordID: "image:Tongyi-MAI/Z-Image-Turbo"), prompt: request, edit: nil, cancel: DebateCancellation(),
                            progress: { step, _ in newSteps.append(step) })
    if case .success(let a) = old, case .success(let b) = new {
        expect(a.png == b.png && a.made == b.made && b.made.seed == 7 && oldSteps == [1, 2] && newSteps == oldSteps,
               "draw = ImageEngine.draw: the same PNG, settings and steps: \(a.made) / \(b.made)")
    } else { expect(false, "draw failed: \(old) / \(new)") }
    // The chat's draw (B4): the request picks its model, as ImageEngine.draw did.
    var hubSteps: [Int] = []
    if case .success(let a) = old, case .success(let c) = ModelHub.draw(request, edit: nil, cancel: DebateCancellation(), progress: nil,
                                                                         steps: { step, _ in hubSteps.append(step) }) {
        expect(a.png == c.png && a.made == c.made && hubSteps == oldSteps, "draw(request) = ImageEngine.draw: \(a.made) / \(c.made)")
    } else { expect(false, "draw(request) failed") }
    // What the chat reads about the picture models = ImageEngine's answers.
    let z = ModelHub.pictureModel(.imageDraw)
    expect(ModelHub.pictureModels == ImageEngine.installed().filter(\.supported) && z == ImageEngine.chosen && z?.repo == "Tongyi-MAI/Z-Image-Turbo"
           && ModelHub.pictureModel(.imageEdit) == nil && ImageEngine.model(for: PictureSettings(edit: true)).model == nil
           && ModelHub.pictureModel(named: "z-image") == ImageEngine.model(named: "z-image")
           && ModelHub.pictureModel(for: PictureOptions(model: "nope")) == ImageEngine.model(for: PictureSettings(model: "nope"))
           && ModelHub.pictureOrder == ImageEngine.order && ModelHub.startingPicture("a cat\nfrom: image 2") == "image 2"
           && ModelHub.catalog == ImageEngine.catalog, "picture models through the hub = ImageEngine")
    if case .picked(let info, _) = ModelHub.pick(.imageDraw, ModelAsk()) {
        expect(info.ref == .local(recordID: "image:Tongyi-MAI/Z-Image-Turbo") && info.abilities.contains(.pictures), "pick(.imageDraw): \(info)")
    } else { expect(false, "pick(.imageDraw) found no picture model") }
    expect(ModelHub.pick(.imageDraw, ModelAsk(skip: ["image:Tongyi-MAI/Z-Image-Turbo"])) != ModelHub.pick(.imageDraw, ModelAsk()),
           "a skipped picture model is not picked")
    // A role's model that is gone falls back to the catalog's first, as ImageEngine.chosen.
    let role = ModelStore.model(for: .imageDraw)
    ModelStore.set(.imageDraw, to: "image:gone/model")
    expect(ModelHub.pictureModel(.imageDraw) == ImageEngine.chosen && ImageEngine.chosen != nil, "a gone pick falls back")
    ModelStore.set(.imageDraw, to: role)
    expect(ModelHub.install(.local(recordID: "eye:a/b"), cancel: DebateCancellation(), progress: { _, _ in }) != nil
           && ModelHub.remove(.cloud(accountID: "hub-run-c", model: nil, effort: nil)) != nil, "only picture models are got and deleted here")
    // A second model that edits: drawing stays with the catalog's first, editing goes to it, a skipped one hands over.
    let qwen = "Qwen/Qwen-Image-2.1-Turbo", qwenID = ModelRecord.id(.image, qwen)
    try! fm.createDirectory(atPath: folder + "/Qwen--Qwen-Image-2.1-Turbo", withIntermediateDirectories: true)
    try! #"{"format": 1, "family": "qwen-image-2.1", "bytes": 1, "can": ["draw", "img2img", "edit"], "source": {"repo": "Qwen/Qwen-Image-2.1-Turbo"}}"#
        .write(toFile: folder + "/Qwen--Qwen-Image-2.1-Turbo/manifest.json", atomically: true, encoding: .utf8)
    expect(ModelHub.pictureModel(.imageDraw) == ImageEngine.chosen && ImageEngine.chosen?.repo == "Tongyi-MAI/Z-Image-Turbo"
           && ModelHub.pictureModel(.imageEdit)?.repo == qwen && ImageEngine.model(for: PictureSettings(edit: true)).model?.repo == qwen,
           "two picture models: the same choices as ImageEngine")
    if case .picked(let next, _) = ModelHub.pick(.imageDraw, ModelAsk(skip: ["image:Tongyi-MAI/Z-Image-Turbo"])) {
        expect(next.ref == .local(recordID: qwenID), "a skipped picture model hands over to the next: \(next.ref)")
    } else { expect(false, "no picture model after the skipped one") }
    expect(ModelHub.info(.local(recordID: qwenID))?.abilities.contains(.pictures) == true
           && ModelHub.info(.local(recordID: "image:not/here")) == nil, "info(ref) reads a picture model from its manifest")
    expect(LocalModel.gate.wait(timeout: .now()) == .success, "the local turn is given back")
    LocalModel.gate.signal()
    for ref in [ModelRef.cloud(accountID: "hub-run-c", model: nil, effort: nil), .local(recordID: "image:not/here"), .local(recordID: "eye:a/b")] {
        guard case .failure = ModelHub.draw(ref, prompt: request, edit: nil, cancel: DebateCancellation(), progress: { _, _ in }) else {
            return expect(false, "\(ref) drew")
        }
    }
}

/// Compare the public session with the underlying local screen engine on a loopback fixture.
private func modelHubScreen() {
    let repo = EyeEngine.choices[0]
    let savedModel = ModelHub.screenModel
    expect(savedModel == .local(recordID: ModelRecord.id(.eye, EyeEngine.model))
           && ModelHub.screenIsOn == EyeEngine.isOn
           && ModelHub.screenEngineReady == EyeEngine.engineReady
           && ModelHub.screenModelReady(savedModel) == EyeEngine.modelReady(EyeEngine.model)
           && !ModelHub.screenModelReady(.cloud(accountID: "hub-run-c", model: nil, effort: nil)),
           "screenModel, screenIsOn and ready checks match EyeEngine")
    var tempPath = ""
    let tempOK = (try? ModelHub.withTemporaryImage(Data("PNG".utf8)) { url -> Bool in
        tempPath = url.path
        let fm = FileManager.default
        let fileMode = (try? fm.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int) ?? 0
        let dirMode = (try? fm.attributesOfItem(atPath: url.deletingLastPathComponent().path)[.posixPermissions] as? Int) ?? 0
        return url.path.hasPrefix(Answerer.chatDir + "/eye-") && fileMode == 0o600 && dirMode == 0o700
    }) ?? false
    expect(tempOK && !tempPath.isEmpty && !FileManager.default.fileExists(atPath: (tempPath as NSString).deletingLastPathComponent),
           "withTemporaryImage writes 0600 PNG in 0700 chatDir folder and removes both on exit")
    if EyeEngine.choices.count > 1 {
        let other = ModelRef.local(recordID: ModelRecord.id(.eye, EyeEngine.choices[1]))
        ModelHub.screenModel = other
        expect(EyeEngine.model == EyeEngine.choices[1] && ModelHub.screenModel == other, "setting screenModel updates eye.pointer")
        ModelHub.screenModel = savedModel
    }
    expect(ModelHub.screenSession(.cloud(accountID: "hub-run-c", model: nil, effort: nil)) == nil
           && ModelHub.screenSession(.local(recordID: "image:Tongyi-MAI/Z-Image-Turbo")) == nil, "only an Eye model has a screen session")
    guard let session = ModelHub.screenSession(.local(recordID: ModelRecord.id(.eye, repo))) else { return expect(false, "no screen session") }
    let profile = EyeEngine.profile(repo)
    expect(session.profile == ScreenProfile(budget: profile.budget, contextCrop: profile.contextCrop, rekeyShare: profile.rekeyShare, measured: profile.measured),
           "the profile is the engine's")
    EyeEngine.mark(true)
    expect(session.isOn, "on while the engine is")
    EyeEngine.mark(false)
    expect(!session.isOn, "off with it")
    let ollama = LocalModel.server
    LocalModel.server = URL(string: "http://127.0.0.1:9")!
    defer { LocalModel.server = ollama }
    let startOld = EyeEngine.start(repo: repo, cancellation: DebateCancellation(), progress: nil)
    let startNew = session.start(cancel: DebateCancellation(), progress: nil)
    expect(startOld != nil && startNew == startOld, "start says the same (no engine here): \(startOld ?? "nil")")

    let server = AccountStore.home + "/hub_eye_server.py"
    try! """
    import json, sys
    from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
    class H(BaseHTTPRequestHandler):
        def log_message(self, *a): pass
        def do_POST(self):
            json.loads(self.rfile.read(int(self.headers["Content-Length"])))
            if self.path in ("/eye/keyframe", "/eye/delta"):
                out = {"tokens": 120, "vision_ms": 5, "prefill_ms": 7, "unit_pt": 14.5, "need_keyframe": self.path == "/eye/delta"}
            elif self.path == "/eye/decide":
                out = {"action": {"do": "click", "mark": 3, "x": 500, "y": 250}, "point": [10, 20], "valid": True,
                       "text": "click #3", "prefill_ms": 1, "decode_ms": 2, "total_ms": 3}
            elif self.path == "/eye/restore":
                self.send_response(500); self.end_headers(); self.wfile.write(json.dumps({"error": {"message": "no such checkpoint"}}).encode()); return
            else:
                out = {"tokens": 42}
            body = json.dumps(out).encode()
            self.send_response(200); self.send_header("Content-Length", str(len(body))); self.end_headers(); self.wfile.write(body)
    ThreadingHTTPServer(("127.0.0.1", int(sys.argv[1])), H).serve_forever()
    """.write(toFile: server, atomically: true, encoding: .utf8)
    let port = 28_000 + Int.random(in: 0..<2000)
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
    process.arguments = ["-I", server, String(port)]
    try! process.run()
    defer { process.terminate(); process.waitUntilExit() }
    let saved = EyeEngine.port
    EyeEngine.port = port
    defer { EyeEngine.port = saved }
    for _ in 0..<100 where (try? EyeEngine.checkpoint("probe").get()) == nil { Thread.sleep(forTimeInterval: 0.1) }

    let png = Data("PNG".utf8), screen = CGSize(width: 1512, height: 982)
    func same(_ old: Result<EyeEngine.Fed, EyeEngine.Failure>, _ new: Result<ScreenFeed, ScreenFailure>) -> Bool {
        guard case .success(let a) = old, case .success(let b) = new else { return false }
        return a.tokens == b.tokens && a.visionMS == b.visionMS && a.prefillMS == b.prefillMS && a.unitPoints == b.unitPoints
            && a.needKeyframe == b.needKeyframe && a.skipped == b.skipped && b.tokens == 120
    }
    expect(same(EyeEngine.keyframe(png: png, screen: screen, budget: 960, priority: .appChange, instructions: "", saveCheckpoint: nil),
                session.keyframe(png: png, screen: screen, budget: 960, priority: .appChange, instructions: "", saveCheckpoint: nil)),
           "keyframe = the engine's feed")
    let crops = [(png: png, rect: CGRect(x: 0, y: 0, width: 10, height: 10))]
    expect(same(EyeEngine.delta(crops, priority: .background, budget: 640, allowMulti: false, saveCheckpoint: nil),
                session.delta(crops, priority: .background, budget: 640, allowMulti: false, saveCheckpoint: nil)),
           "delta = the engine's feed")
    let old = EyeEngine.decide(goal: "Click Save", note: "", maxTokens: 64, fromCheckpoint: nil, restoreAfter: false)
    let new = session.decide(goal: "Click Save", note: "", maxTokens: 64, fromCheckpoint: nil, restoreAfter: false)
    let engine = EyeEngine.decide(goal: "Click Save", note: "", maxTokens: 64)
    if case .success(let a) = old, case .success(let b) = new, case .success(let e) = engine {
        expect(a.action == b.action && a.mark == b.mark && a.point == b.point && a.valid == b.valid && a.raw == b.raw
               && a.prefillMS == b.prefillMS && a.decodeMS == b.decodeMS && a.needKeyframe == b.needKeyframe
               && b.x == e.x && b.y == e.y && b.totalMS == e.totalMS && b.action == "click" && b.mark == 3,
               "decide = the engine's answer: \(b)")
    } else { expect(false, "decide failed: \(old) / \(new)") }
    let restoreOld = EyeEngine.restore("clean"), restoreNew = session.restore("clean")
    if case .success(let tokens) = session.checkpoint("clean"), case .failure(let a) = restoreOld, case .failure(let b) = restoreNew {
        expect(tokens == 42 && a.message == b.message && b.message == "no such checkpoint", "checkpoint and restore give the engine's tokens and words")
    } else { expect(false, "checkpoint or restore: \(restoreOld) / \(restoreNew)") }
    session.reset()
}

/// What the chat asks about this Mac's models (B5) against the calls it asked before: Illuminati, LocalModel, LocalHands,
/// MLXCluster and LocalChat.
func testModelHubLocal() {
    // No Ollama answers (the Mac's own may run): sizes and tool support come from the names and the defaults.
    let ollama = LocalModel.server
    LocalModel.server = URL(string: "http://127.0.0.1:9")!
    defer { LocalModel.server = ollama }
    let local = Illuminati.account
    let old = Account(id: "ollama:hub-local-8b", provider: .ollama, name: "Old", model: "qwen3:8b")
    let big = Account(id: "hub-local-big", provider: .ollama, name: "Big", model: "qwen3:30b")
    let tiny = Account(id: "hub-local-tiny", provider: .ollama, name: "Tiny", model: "tiny-test:1b")
    let pair = Account(id: "hub-local-pair", provider: .ollama, name: "Pair", model: "big-mlx", server: "http://127.0.0.1:8130",
                       serverCommand: "\"$AI_ILLUMINATI_MLX\" serve --pair")
    let cloud = Account(id: "hub-local-c", provider: .claude, name: "C", dir: AccountStore.home + "/hub-local-claude")
    expect(ModelHub.isLocalAI(local) && !ModelHub.isLocalAI(old) && !ModelHub.isLocalAI(cloud), "isLocalAI = Illuminati.isIt")
    expect(ModelHub.localOn == LocalModel.enabled, "localOn = LocalModel.enabled")
    expect(ModelHub.localReady(local) == Illuminati.ready() && !ModelHub.localReady(old) && !ModelHub.localReady(cloud),
           "localReady = Illuminati.ready() for the local AI only")
    expect([local, old, cloud].allSatisfy { ModelHub.localTools($0) == LocalHands.enabled($0) }, "localTools = LocalHands.enabled")
    expect(MLXCluster.isPair(pair), "the two-Mac fixture is a pair")
    expect(ModelHub.localFallback([pair, old, local]) == local && ModelHub.localFallback([pair]) == nil
           && ModelHub.localFallback([pair, old]) == old && ModelHub.localFallback([]) == nil,
           "localFallback: the local AI first, a two-Mac model never, else the old entry")
    for account in [local, old, big, tiny, pair, cloud] {
        for hands in [false, true] {
            let resolved = Illuminati.resolve(account, need: Illuminati.Need(tools: LocalHands.enabled(account) && hands)).account
            let hub = ModelHub.localModel(account, hands: hands, probe: false, unknown: .medium)
            expect(hub.tier == ModelHub.modelTier(LocalModel.tier(resolved, probe: false, unknown: .medium))
                   && hub.tools == (LocalHands.usable(resolved) && hands), "localModel(\(account.id), hands: \(hands)) = resolve + tier")
        }
    }
    expect(ModelHub.localModel(big, probe: false).tier == .large && ModelHub.localModel(old, probe: false).tier == .medium
           && ModelHub.localModel(tiny, probe: false).tier == .small, "localModel sizes by the model's name")
    expect(ModelHub.localSize(local) == ModelHub.modelTier(LocalModel.tier(local)), "localSize = LocalModel.tier of the entry itself")
    for tier in [ModelTier.small, .medium, .large] {
        let budget = LocalModel.budget(ModelHub.localTier(tier)), hub = ModelHub.localBudget(tier)
        expect(hub.turns == budget.turns && hub.facts == budget.facts && ModelHub.modelTier(ModelHub.localTier(tier)) == tier,
               "localBudget(\(tier)) = LocalModel.budget")
    }
    let chat = ModelHub.encodeChat(system: "S", turns: [ModelTurn(role: "user", text: "q"), ModelTurn(role: "assistant", text: "a")],
                                   user: "u", for: local)
    let small = ModelHub.encodeChat(system: "s", turns: [], user: "u", for: local)
    // Compared as messages: JSONSerialization does not keep a dictionary's key order from one encoding to the next.
    func read(_ prompt: String, _ tier: LocalModel.Tier) -> [[String: String]] { LocalChat.messages(LocalChat.fitted(prompt, tier: tier)).messages }
    let both = ModelHub.encodeChat(chat, small: small), was = LocalChat.encode(chat, small: small)
    expect(read(chat, .medium) == read(LocalChat.encode(system: "S", turns: [(user: "q", assistant: "a")], user: "u"), .medium)
           && read(chat, .medium).map { $0["role"] ?? "" } == ["system", "user", "assistant", "user"]
           && read(both, .medium) == read(was, .medium) && read(both, .small) == read(was, .small) && read(both, .small) != read(both, .medium),
           "encodeChat = LocalChat.encode, with and without the small prompt")
    // B5b: the rest of the chat's questions, over a list of the local AI's models (the test home has none).
    let keptModels = Illuminati.models
    Illuminati.save([Illuminati.Spec(id: "hub-b5-mid", model: "qwen3:8b", title: "Qwen3 8B", sizeGB: 5),
                     Illuminati.Spec(id: "hub-b5-pair", model: "big-mlx", title: "Big pair", server: "http://127.0.0.1:8130",
                                     serverCommand: "\"$AI_ILLUMINATI_MLX\" serve --pair", sizeGB: 40)])
    Illuminati.roomForTests = Illuminati.Room(total: 64, used: 10, freeable: 0)
    defer { Illuminati.save(keptModels); Illuminati.roomForTests = nil }
    expect(Illuminati.models.count == 2, "the B5b fixture list is saved")
    expect([local, old, pair, cloud].allSatisfy { ModelHub.pairEntry($0) == MLXCluster.isPair($0) } && ModelHub.pairEntry(pair)
           && !ModelHub.pairEntry(local), "pairEntry = MLXCluster.isPair")
    expect(ModelHub.localModelTitles.map(\.id) == Illuminati.models.map(\.id)
           && ModelHub.localModelTitles.map(\.title) == ["Qwen3 8B", "Big pair"], "localModelTitles = Illuminati.models")
    let fit = ModelHub.localFit(), checks = Illuminati.checks()
    expect(fit.checks.keys.sorted() == ["hub-b5-mid", "hub-b5-pair"] && fit.checks == checks.checks && fit.mlx.limit == checks.mlx.limit
           && fit.ollama.limit == checks.ollama.limit, "localFit = Illuminati.checks")
    expect(Illuminati.models.allSatisfy { ModelHub.pairTwin(of: $0.id) == Illuminati.twin($0)?.id } && ModelHub.pairTwin(of: "no-such") == nil,
           "pairTwin = Illuminati.twin")
    expect(ModelHub.peerName == MLXCluster.peerName && ModelHub.peerMemory?.memory == MLXCluster.peerMemorySeen?.memory,
           "peerName, peerMemory = MLXCluster's")
    let ids = ["ollama-local", "ollama:qwen3:8b", "server-x-8080", Illuminati.id, "hub-local-c", "ollama-12b", "hub-b5-mid", "hub-b5-pair"]
    expect(ids.allSatisfy { ModelHub.isOldLocalID($0) == Illuminati.isOld($0) && ModelHub.localID(oldID: $0) == Illuminati.alias($0)
                            && ModelHub.displayName(oldID: $0) == Illuminati.spec(id: $0)?.title }
           && ModelHub.localIDs(oldIDs: ids) == Illuminati.alias(ids) && ModelHub.localIDs(oldIDs: ids).count == 2
           && ModelHub.localID(oldID: "ollama-local") == Illuminati.id && ModelHub.localID(oldID: "hub-local-c") == "hub-local-c"
           && ModelHub.isOldLocalID("hub-b5-mid") && ModelHub.displayName(oldID: "hub-b5-pair") == "Big pair"
           && ModelHub.displayName(oldID: "ollama-local") == nil,
           "old local ids read as Illuminati.alias/isOld")
}

/// B6: the chat window's and the phone page's model and thinking chips, the account's own model, and the local chip, each
/// against the call it wraps.
func testModelHubChat() {
    let claude = Account(id: "hub-chat-c", provider: .claude, name: "C", dir: AccountStore.home + "/hub-chat-claude")
    let codex = Account(id: "hub-chat-x", provider: .codex, name: "X", dir: AccountStore.home + "/hub-chat-codex")
    let gemini = Account(id: "hub-chat-g", provider: .gemini, name: "G", dir: AccountStore.home + "/hub-chat-gemini")
    let local = Illuminati.account
    let old = Account(id: "ollama:hub-chat-8b", provider: .ollama, name: "Old", model: "qwen3:8b")
    defer { for a in [claude, codex, gemini] { CloudModels.set(nil, for: a); CloudEffort.set(nil, for: a) } }

    // The account's own model and level: one entry is one chat member, so it is per account and not a role.
    expect(ModelHub.chatModel(claude) == .cloud(accountID: claude.id, model: nil, effort: nil), "chatModel: nothing saved is Auto")
    ModelHub.setChatModel(claude, .cloud(accountID: claude.id, model: "opus", effort: "high"))
    expect(CloudModels.model(claude) == "opus" && CloudEffort.picked(claude) == "high"
           && ModelHub.chatModel(claude) == .cloud(accountID: claude.id, model: "opus", effort: "high"), "setChatModel saves the model and level")
    ModelHub.setChatModel(claude, .cloud(accountID: codex.id, model: "sonnet", effort: "low"))
    ModelHub.setChatModel(claude, .local(recordID: "hub-chat-none"))
    expect(ModelHub.chatModel(claude) == .cloud(accountID: claude.id, model: "opus", effort: "high"), "another account's ref, or a local one, changes nothing")
    ModelHub.setChatModel(claude, .cloud(accountID: claude.id, model: "--bad", effort: "high"))
    expect(CloudModels.model(claude) == nil && CloudEffort.picked(claude) == "high", "a name that is not a model is Auto, as CloudModels.set")
    ModelHub.setChatModel(claude, .cloud(accountID: claude.id, model: nil, effort: nil))
    expect(ModelHub.chatModel(claude) == .cloud(accountID: claude.id, model: nil, effort: nil), "nil sets both back to Auto")
    expect(ModelHub.chatModel(old) == .local(recordID: old.id), "an old local entry's own model")
    let keptModels = Illuminati.models, keptDefault = Illuminati.defaultModel
    Illuminati.save([Illuminati.Spec(id: "hub-b6-a", model: "qwen3:8b", title: "Qwen3 8B", sizeGB: 5)])
    defer { Illuminati.save(keptModels); Illuminati.defaultModel = keptDefault }
    Illuminati.defaultModel = nil
    expect(ModelHub.chatModel(local) == .local(recordID: local.id), "the local AI on Auto names itself")
    ModelHub.setChatModel(local, .local(recordID: "hub-b6-a"))
    expect(Illuminati.defaultModel == "hub-b6-a" && ModelHub.chatModel(local) == .local(recordID: "hub-b6-a"), "the local AI's Settings pick")
    ModelHub.setChatModel(local, .local(recordID: "hub-b6-gone"))
    ModelHub.setChatModel(old, .local(recordID: "hub-b6-a"))
    expect(Illuminati.defaultModel == "hub-b6-a", "a model it lacks, or an old entry, changes nothing")
    ModelHub.setChatModel(local, .local(recordID: local.id))
    expect(Illuminati.defaultModel == nil, "its own id sets it back to Auto")

    // The list, its status and refresh, and the thinking levels: the same answers as CloudModels and CloudEffort.
    for account in [claude, codex, gemini] {
        let status = ModelHub.modelListStatus(account), was = CloudModels.catalogStatus(account)
        expect(status.message == was.message && status.refreshing == was.refreshing && status.hasList == was.hasList,
               "modelListStatus(\(account.provider)) = catalogStatus")
        let state = ModelHub.modelListState(account)
        expect(state == .ok ? status.message == nil : status.message != nil, "modelListState(\(account.provider)) says what modelListStatus says")
        for id in ["opus", "sonnet", "gpt-terra", "no-such"] {
            expect(ModelHub.modelTitle(account, id) == CloudModels.choiceTitle(account, id: id, fallback: id), "modelTitle(\(account.provider), \(id))")
        }
        for model in [nil, "opus", "gpt-terra", "gemini-pro"] {
            expect(ModelHub.efforts(account, model: model) == CloudEffort.levels(for: account, model: model), "efforts(\(account.provider), \(model ?? "nil"))")
        }
    }
    let signing = Account(id: "hub-b6-login", provider: .codex, name: "L")
    CloudModels.loginChanged(signing, signingIn: true)
    expect(ModelHub.modelListState(signing) == .signingIn && ModelHub.modelListState(claude) == .ok, "signing in is a state; a fixed list is always ok")
    CloudModels.loginChanged(signing, signingIn: false)
    expect(ModelHub.modelListState(signing) != .signingIn, "signed in again")
    expect(!ModelHub.canRefreshModels(claude) && ModelHub.canRefreshModels(codex) && ModelHub.canRefreshModels(gemini),
           "a list read from the CLI can be read again (Codex, Gemini), Claude's fixed one not")
    expect(ModelHub.models(for: claude).map(\.shortTitle) == CloudModels.choices(claude).map(\.title)
           && ModelHub.models(for: claude).map(\.ref) == CloudModels.choices(claude).map { .cloud(accountID: claude.id, model: $0.id, effort: nil) },
           "models(for:) is the account's list, ids and titles in its order")
    expect(ModelHub.efforts(nil, model: "opus") == ["low", "medium", "high", "xhigh", "max"], "no one account: the first five levels")
    expect(([nil] + CloudEffort.all + ["none", "minimal", "odd"]).allSatisfy { ModelHub.effortTitle($0) == CloudEffort.title($0) }, "effortTitle = CloudEffort.title")
    expect(["opus", "gpt-6.1-sol", "opus[1m]", "-x", "", "a b"].allSatisfy { ModelHub.isModelName($0) == CloudModels.valid($0) }, "isModelName = CloudModels.valid")
    expect(ModelHub.modelsChanged == CloudModels.catalogChanged, "modelsChanged is the catalog's notification")

    // The local chip: LocalWatch's reading, for the entry the model in memory is.
    let watch = LocalWatch.shared
    expect(ModelHub.localGPU.map(\.percent) == watch.gpu.map(\.percent) && ModelHub.localGPU.map(\.at) == watch.gpu.map(\.at), "localGPU = LocalWatch.gpu")
    for account in [local, old, claude] {
        let hub = ModelHub.localLoad(for: account)
        let was = watch.loaded.flatMap { $0.isFor(account) ? ModelHub.localLoad($0, watch.memory, answering: watch.answering) : nil }
        expect(hub == was && (hub == nil || hub == ModelHub.localLoad), "localLoad(for: \(account.id)) = LocalWatch.loaded when it is for it")
    }
    var calls = 0
    var token: AnyObject? = ModelHub.watchLocalLoad { calls += 1 }
    watch.objectWillChange.send()
    expect(calls == 1 && token != nil, "watchLocalLoad calls back when LocalWatch changes")
    token = nil
    watch.objectWillChange.send()
    expect(calls == 1, "and stops once its token is gone")
    let key = "hub-chat-gpu"
    ModelHub.wantLocalGPU(true, by: key)
    ModelHub.wantLocalGPU(false, by: key)
    expect(ModelHub.localTitle(old) == LocalModel.shortName(old) + " · " + LocalModel.engine(old), "localTitle = shortName · engine")
    let room = UUID()
    expect(ModelHub.pinnedLocalTitle(room: room) == Illuminati.pin(room.uuidString).flatMap(Illuminati.spec(id:))?.title, "pinnedLocalTitle = Illuminati.pin")

    // B7: effortLevel, paintsByDefault, companyColorID, companyAliases, youtube ability.
    for account in [claude, codex, gemini, local] {
        for hard in [false, true] {
            for picked in [nil, "low", "high"] {
                for model in [nil, "opus", "gemini-pro"] {
                    expect(ModelHub.effortLevel(account, hard: hard, harder: hard, picked: picked, model: model)
                           == CloudEffort.level(account, hard: hard, harder: hard, picked: picked, model: CloudModels.model(account, picked: model)),
                           "effortLevel(\(account.provider), hard: \(hard), picked: \(picked ?? "nil"), model: \(model ?? "nil"))")
                }
            }
        }
    }
    expect(!ModelHub.paintsByDefault(.claude) && ModelHub.paintsByDefault(.codex)
           && !ModelHub.paintsByDefault(.gemini) && !ModelHub.paintsByDefault(.ollama),
           "paintsByDefault: ChatGPT only")
    expect(ModelHub.companyColorID(.claude) == "coral" && ModelHub.companyColorID(.codex) == "green"
           && ModelHub.companyColorID(.gemini) == "blue" && ModelHub.companyColorID(.ollama) == "purple",
           "companyColorID matches AIColors brand presets")
    expect(ModelHub.companyAliases(.claude).contains("claude") && ModelHub.companyAliases(.codex).contains("chatgpt")
           && ModelHub.companyAliases(.gemini).contains("gemini") && ModelHub.companyAliases(.ollama).contains("illuminati"),
           "companyAliases keeps every AI's names")
    expect(ModelHub.info(gemini).abilities.contains(.youtube) && !ModelHub.info(claude).abilities.contains(.youtube)
           && !ModelHub.info(codex).abilities.contains(.youtube) && !ModelHub.info(local).abilities.contains(.youtube),
           "youtube ability is Gemini only")
}

// Loopback CLI fixture owned by the ModelHub tests. The launcher and its logs live in the throwaway home.
private final class FakeClaude {
    struct Call: Decodable {
        let args: [String], prompt: String, configDir: String?
    }
    private let dir = URL(fileURLWithPath: AccountStore.home).appendingPathComponent("cli-\(UUID())")
    private let fm = FileManager.default
    private var binary: URL { dir.appendingPathComponent("claude") }
    init() {
        try! fm.createDirectory(at: dir, withIntermediateDirectories: true)
        try! fm.copyItem(at: URL(fileURLWithPath: "tools/tests/fake_claude.py"), to: dir.appendingPathComponent("fake.py"))
        let script = #"""
        #!/bin/sh
        exec /usr/bin/python3 -I "${0%/*}/fake.py" "${0%/*}" "$@"
        """#
        try! script.write(to: binary, atomically: true, encoding: .utf8)
        try! fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: binary.path)
    }
    func steps(_ rows: [[String: Any]]) {
        try? fm.removeItem(at: dir.appendingPathComponent("calls"))
        try! JSONSerialization.data(withJSONObject: rows).write(to: dir.appendingPathComponent("scenario.json"))
    }
    func use<T>(_ body: () -> T) -> T {
        let saved = Answerer.toolForTests
        Answerer.toolForTests = binary.path
        defer { Answerer.toolForTests = saved }
        return body()
    }
    func calls() -> [Call] {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let files = try? fm.contentsOfDirectory(at: dir.appendingPathComponent("calls"), includingPropertiesForKeys: nil)
        return (files ?? []).sorted { $0.path < $1.path }.map { try! decoder.decode(Call.self, from: Data(contentsOf: $0)) }
    }
}
