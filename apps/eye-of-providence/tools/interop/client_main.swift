import Foundation
import CoreGraphics

// Interop harness: the Eye of Providence ModelHubClient against the REAL AI Illuminati ModelHubServer.
setvbuf(stdout, nil, _IOLBF, 0)
var failures = 0
func check(_ ok: Bool, _ what: String) { print((ok ? "PASS " : "FAIL ") + what); if !ok { failures += 1 } }
let sock = CommandLine.arguments[1]
let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 1, 2, 3, 4])
let tokens = ModelHubTokenStore(useRealKeychain: false)
let client = ModelHubClient(socketPath: { sock }, appName: "Eye of Providence", tokenStore: tokens)

let hello = client.connectNow(timeout: 10)
if case .success(.connected(let cid, _)) = hello { check(cid == "cli-eye-1", "hello -> clientId \(cid)") } else { check(false, "hello \(hello)") }
check(tokens.load() == "tok-secret-1234", "issued token saved")

switch client.fetchStatus() {
case .success(let st): check(st.online, "status online=\(st.online) engine=\(st.screenEngineReady) default=\(String(describing: st.defaultScreenModel))")
case .failure(let e): check(false, "status \(e)")
}
switch client.fetchModels(purpose: "screen") {
case .success(let s):
    check(s.excluded.contains { $0.accountId == "mh-school" }, "models.list excludes school: models=\(s.models.count) accounts=\(s.accounts.count) excluded=\(s.excluded.map(\.accountId))")
    check(!s.models.contains { if case .cloud(let a, _, _) = $0.ref { return a == "mh-school" }; return false }, "no school model listed")
    print("  models:", s.models.map { "\($0.ref) \($0.shortTitle)" })
case .failure(let e): check(false, "models.list \(e)")
}
switch client.refreshModels() { case .success(let n): check(true, "models.refresh \(n)"); case .failure(let e): check(false, "models.refresh \(e)") }
switch client.pickModel(choice: .auto(.small)) {
case .success(let p): check(true, "models.pick \(p)")
case .failure(let e): check(false, "models.pick \(e)")
}
let ref = ModelRef.cloud(accountID: "mh-personal", model: "claude-haiku-4-5", effort: nil)
let school = ModelRef.cloud(accountID: "mh-school", model: "claude-haiku-4-5", effort: nil)
switch client.inferRun(ref: school, prompt: "x", images: [png]) {
case .failure(let e): check(e.code == ModelHubErrorCode.forbidden, "school infer.run refused: \(e.code)")
case .success: check(false, "school infer.run must fail")
}
switch client.inferWarm(callerId: "slot-1", ref: ref) { case .success: check(true, "infer.warm"); case .failure(let e): check(false, "infer.warm \(e)") }
var chunks: [String] = [], events: [String] = []
let run = client.inferRun(ref: ref, callerId: "slot-1", prompt: "what is on screen?", images: [png, png],
                          onEvent: { events.append($0) }, onChunk: { chunks.append($0) })
check((try? run.get()) == "Hello world" && chunks.contains("Hel") && events.contains("first"), "infer.run stream: \(run) chunks=\(chunks) events=\(events)")
let tmpLeft = (try? FileManager.default.contentsOfDirectory(atPath: EyeStore.tempImageDir)) ?? []
check(tmpLeft.isEmpty, "temp images deleted after call: \(tmpLeft)")

let cancel = RunCancellation()
DispatchQueue.global().asyncAfter(deadline: .now() + 0.4) { cancel.cancel() }
let t0 = Date()
let slow = client.inferRun(ref: ref, callerId: "slot-1", prompt: "slow", images: [png], cancel: cancel)
let took = Date().timeIntervalSince(t0)
if case .failure(let e) = slow { check(e.code == ModelHubErrorCode.cancelled && took < 3, "cancel mid-stream -> \(e.code) in \(String(format: "%.2f", took))s") }
else { check(false, "slow call should be cancelled") }
switch client.inferDropCaller(callerId: "slot-1") { case .success(let d): check(d, "infer.dropCaller \(d)"); case .failure(let e): check(false, "dropCaller \(e)") }

// Local screen session via RemoteScreenBrain's client calls
switch client.screenSessionStart(sessionId: "s1", progress: { print("  progress", $0) }) {
case .success(let p): check(p.measured && p.budget == 960, "screen.session.start profile \(p)")
case .failure(let e): check(false, "session.start \(e)")
}
switch client.screenSessionKeyframe(sessionId: "s1", png: png, screen: CGSize(width: 1440, height: 900), budget: 960, priority: "normal", instructions: "be careful") {
case .success(let f): check(f.tokens == 100, "keyframe \(f)")
case .failure(let e): check(false, "keyframe \(e)")
}
switch client.screenSessionDelta(sessionId: "s1", crops: [(png, CGRect(x: 1, y: 2, width: 30, height: 40))], priority: "high", budget: 200, allowMulti: true) {
case .success(let f): check(f.tokens == 112, "delta \(f)")
case .failure(let e): check(false, "delta \(e)")
}
switch client.screenSessionDecide(sessionId: "s1", goal: "open settings", note: "n", maxTokens: 64, fromCheckpoint: "clean", restoreAfter: true) {
case .success(let a): check(a.action == "click" && a.mark == 2, "decide \(a.action) mark=\(String(describing: a.mark))")
case .failure(let e): check(false, "decide \(e)")
}
check((try? client.screenSessionCheckpoint(sessionId: "s1", name: "clean").get()) == 101, "checkpoint")
check((try? client.screenSessionCheckpoint(sessionId: "s1", name: "clean", restore: true).get()) == 102, "restore")
switch client.screenSessionScore(sessionId: "s1", candidates: ["yes", "no"], question: "done?") {
case .success(let s): check(s.scores.count == 2 && s.scores[0].candidate == "yes", "score \(s.scores.map(\.logProb))")
case .failure(let e): check(false, "score \(e)")
}
client.screenSessionReset(sessionId: "s1")
check((try? client.screenSessionStop(sessionId: "s1").get()) == true, "session.stop")

// Protocol errors surface as typed codes
switch client.sendRequest(op: "no.such.op") { case .failure(let e): check(!e.code.isEmpty, "unknown op -> \(e.code)"); case .success: check(false, "unknown op must fail") }

// Latency: round trips over the real server (stub backends), median and p95.
func pct(_ xs: [Double], _ p: Double) -> Double { let s = xs.sorted(); return s[min(s.count - 1, Int(Double(s.count - 1) * p + 0.5))] }
var rt: [Double] = []
for _ in 0..<300 { let t = Date(); _ = client.fetchStatus(); rt.append(Date().timeIntervalSince(t) * 1000) }
print(String(format: "LATENCY status n=300 median=%.3fms p95=%.3fms max=%.3fms", pct(rt, 0.5), pct(rt, 0.95), rt.max()!))
var big = Data(count: 300_000); big.replaceSubrange(0..<8, with: png.prefix(8))
var rk: [Double] = []
for _ in 0..<60 { let t = Date(); _ = client.screenSessionKeyframe(sessionId: "s2", png: big, screen: CGSize(width: 1440, height: 900), budget: 960, priority: "normal", instructions: ""); rk.append(Date().timeIntervalSince(t) * 1000) }
print(String(format: "LATENCY keyframe 300KB file handoff n=60 median=%.3fms p95=%.3fms", pct(rk, 0.5), pct(rk, 0.95)))
var ri: [Double] = []
for _ in 0..<60 { let t = Date(); _ = client.inferRun(ref: ref, callerId: "slot-2", prompt: "fast", images: [big]); ri.append(Date().timeIntervalSince(t) * 1000) }
print(String(format: "LATENCY infer.run stream + 300KB image n=60 median=%.3fms p95=%.3fms", pct(ri, 0.5), pct(ri, 0.95)))
check(pct(rt, 0.95) <= 5, "status p95 <= 5 ms")

// Server restart: disconnect detected, reconnect with saved token (no new token)
print("CLIENT ask-restart"); fflush(stdout)
var dropped = false
let dropEnd = Date().addingTimeInterval(5)
while Date() < dropEnd { if !client.isConnected { dropped = true; break }; Thread.sleep(forTimeInterval: 0.05) }
check(dropped, "disconnect detected after server stop")
var back = false
let backEnd = Date().addingTimeInterval(8)
while Date() < backEnd { if case .success = client.connectNow(timeout: 3) { back = true; break }; Thread.sleep(forTimeInterval: 0.2) }
check(back && tokens.load() == "tok-secret-1234", "reconnect with saved token")
check((try? client.fetchStatus().get())?.online == true, "status after reconnect")
client.disconnect()
print(failures == 0 ? "INTEROP PASS" : "INTEROP FAIL \(failures)")
exit(failures == 0 ? 0 : 1)
