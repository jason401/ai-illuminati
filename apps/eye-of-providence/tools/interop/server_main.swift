import Foundation
import Darwin
import CoreGraphics
@testable import AIAccounts
import AIModels
@testable import AIRuntime

// Interop harness: the REAL AI Illuminati ModelHubServer with stubbed peer check, auth and model backends.
final class StubVerifier: ModelHubPeerVerifier, @unchecked Sendable {
    func verify(fd: Int32) -> Result<ModelHubPeer, ModelHubWireError> {
        .success(ModelHubPeer(pid: getpid(), uid: geteuid(), bundleID: "local.aiilluminati.eyeofprovidence", signingCertSHA256: "cert123"))
    }
}
final class StubAuthorizer: ModelHubAuthorizer, @unchecked Sendable {
    let validToken = "tok-secret-1234"
    let client = ModelHubClientRecord(id: "cli-eye-1", displayName: "Eye of Providence", bundleID: "local.aiilluminati.eyeofprovidence",
                                      signingCertSHA256: "cert123", tokenHash: ModelHubCrypto.sha256Hex("tok-secret-1234"))
    func authenticate(peer: ModelHubPeer, appName: String, token: String?, cancel: RunCancellation) -> ModelHubAuthResult {
        if token == validToken { return .approved(client: client, issuedToken: nil) }
        if token == nil { return .approved(client: client, issuedToken: validToken) }
        return .denied(code: ModelHubErrorCode.unauthorized, message: "bad token")
    }
    func isRevoked(clientID: String) -> Bool { false }
    func allowedForScreen(_ account: Account) -> Bool { !account.isSchool }
}
final class Caller: ScreenCloudCall, @unchecked Sendable {
    let ref: ModelRef; let run: RunConditions
    init(ref: ModelRef, run: RunConditions) { self.ref = ref; self.run = run }
    func warm() { print("SERVER warm \(ref)") }
    func send(prompt: String, images: [Data], timeout: TimeInterval, cancel: RunCancellation,
              event: @escaping (String) -> Void, onText: ((String) -> Void)?) throws -> Result<String, ModelFailure> {
        if prompt != "fast" { print("SERVER send prompt=\(prompt.prefix(20)) images=\(images.map(\.count)) usageKind=\(run.usageKind ?? "-")") }
        event("first"); onText?("Hel")
        if prompt == "slow" {
            let end = Date().addingTimeInterval(10)
            while Date() < end { if cancel.isCancelled { return .failure(.failed("Cancelled")) }; Thread.sleep(forTimeInterval: 0.02) }
        }
        onText?("Hello world"); event("result")
        return .success("Hello world")
    }
    func cancel() {}
}
final class Session: ScreenModelSession, @unchecked Sendable {
    var isOn = false
    var profile: ScreenProfile { ScreenProfile(budget: 960, contextCrop: true, rekeyShare: 0.35, measured: true) }
    func start(cancel: RunCancellation?, progress: ((String) -> Void)?) -> String? { progress?("loading"); isOn = true; return nil }
    func stop() { isOn = false; print("SERVER session stop") }
    func keyframe(png: Data, screen: CGSize, budget: Int, priority: ScreenPriority, instructions: String,
                  saveCheckpoint: String?) -> Result<ScreenFeed, ScreenFailure> {
        if png.count < 1000 { print("SERVER keyframe bytes=\(png.count) screen=\(screen) budget=\(budget) priority=\(priority) instr=\(instructions.prefix(10))") }
        return .success(ScreenFeed(tokens: 100, visionMS: 12, prefillMS: 18, unitPoints: 14, needKeyframe: false, skipped: false))
    }
    func delta(_ crops: [(png: Data, rect: CGRect)], priority: ScreenPriority, budget: Int, allowMulti: Bool,
               saveCheckpoint: String?) -> Result<ScreenFeed, ScreenFailure> {
        print("SERVER delta crops=\(crops.map { $0.rect }) allowMulti=\(allowMulti)")
        return .success(ScreenFeed(tokens: 112, visionMS: 4, prefillMS: 6, unitPoints: nil, needKeyframe: false, skipped: false))
    }
    func decide(goal: String, note: String, maxTokens: Int, fromCheckpoint: String?, restoreAfter: Bool) -> Result<ScreenAnswer, ScreenFailure> {
        print("SERVER decide goal=\(goal) note=\(note) max=\(maxTokens) from=\(fromCheckpoint ?? "-") restoreAfter=\(restoreAfter)")
        return .success(ScreenAnswer(action: "click", mark: 2, x: 500, y: 300, point: CGPoint(x: 400, y: 200),
                              destination: nil, direction: nil, keys: nil, text: nil, url: nil, valid: true,
                              raw: "click #2", prefillMS: 5, decodeMS: 7, totalMS: 12, needKeyframe: false))
    }
    func checkpoint(_ name: String) -> Result<Int, ScreenFailure> { .success(101) }
    func restore(_ name: String) -> Result<Int, ScreenFailure> { .success(102) }
    func reset() { print("SERVER reset") }
    func score(_ candidates: [String], question: String, fromCheckpoint: String?) -> Result<ScreenScores, ScreenFailure> {
        .success(ScreenScores(scores: candidates.enumerated().map { ScreenScore(candidate: $1, logProb: $0 == 0 ? -0.1 : -3.0) }, prefillMS: 2, totalMS: 4))
    }
}

setvbuf(stdout, nil, _IOLBF, 0)
let sock = CommandLine.arguments[1]
let personal = Account(id: "mh-personal", provider: .claude, name: "Personal", dir: AccountStore.accountsDir + "/mh-personal", school: false)
let school = Account(id: "mh-school", provider: .claude, name: "Stanford", dir: AccountStore.accountsDir + "/mh-school", school: true)
ModelHub.update(accounts: [personal, school], usage: [:])
final class PrintAuthorizer: ModelHubAuthorizer, @unchecked Sendable {
    func authenticate(peer: ModelHubPeer, appName: String, token: String?, cancel: RunCancellation) -> ModelHubAuthResult {
        print("SERVER verified peer bundle=\(peer.bundleID) cert=\(peer.signingCertSHA256.prefix(12)) pid=\(peer.pid)")
        return .denied(code: ModelHubErrorCode.unauthorized, message: "probe only")
    }
    func isRevoked(clientID: String) -> Bool { false }
    func allowedForScreen(_ account: Account) -> Bool { false }
}
let kernel = CommandLine.arguments.count > 2 && CommandLine.arguments[2] == "kernel"
let server = kernel ? ModelHubServer(socketPath: sock, peerVerifier: KernelPeerVerifier(), authorizer: PrintAuthorizer())
                    : ModelHubServer(socketPath: sock, peerVerifier: StubVerifier(), authorizer: StubAuthorizer())
server.screenCallerFactory = { ref, run in Caller(ref: ref, run: run) }
let session = Session()
server.screenSessionFactory = { _ in session }
try! server.start()
print("SERVER ready \(sock) home=\(AccountStore.supportDir)")
signal(SIGTERM) { _ in exit(0) }
while true { Thread.sleep(forTimeInterval: 1) }
