import Foundation
import Security
import SwiftUI
import AIAccounts
import AILocalization
import AIRuntime
import AIProjects
import AIIntegrations

// App wiring and policy for the local ModelHub API (modelhub.sock):
// - Manages approved external client records sealed in Keychain-backed SealedSettings ("modelHubClients").
// - Shows a `neverAuto` approval card when a newly signed app connects for the first time; the bundled Eye of
//   Providence, signed with this app's own certificate, is registered without one.
// - Exposes a Settings card to view, disconnect, or revoke approved external apps.
final class ModelHubClientsStore: ObservableObject, ModelHubAuthorizer, @unchecked Sendable {
    static let settingsKey = "modelHubClients"
    @Published private(set) var clients: [ModelHubClientRecord] = []

    private let lock = NSRecursiveLock()
    private var cached: [ModelHubClientRecord] = []
    private var loaded = false
    /// Disconnect hook connected to ModelHubServer.disconnect(clientID:).
    var onDisconnect: ((String) -> Void)?
    /// Approval prompt hook; production uses ProjectCenter.shared with neverAuto = true. Tests replace it.
    var askApproval: ((ProjectApproval, RunCancellation, Date) -> AskLink.Outcome)?

    init() { reload() }

    func reload() {
        let records = lock.withLock { () -> [ModelHubClientRecord] in
            let r = readSealedLocked()
            cached = r
            loaded = true
            return r
        }
        publish(records)
    }

    private func readSealedLocked() -> [ModelHubClientRecord] {
        let read = SealedSettings.read(Self.settingsKey)
        guard !read.broken else { return [] }
        guard let json = read.value as? String, let data = json.data(using: .utf8),
              let decoded = try? JSONDecoder().decode([ModelHubClientRecord].self, from: data) else { return [] }
        return decoded
    }

    private func saveSealedLocked(_ records: [ModelHubClientRecord]) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let json = (try? encoder.encode(records)).flatMap { String(data: $0, encoding: .utf8) }
        SealedSettings.set(records.isEmpty ? nil : json, forKey: Self.settingsKey)
        cached = records
        loaded = true
    }

    // Every change of the sealed list runs on the main thread before taking the lock: the seal's write waits for the
    // main thread (SealedSettings.set), so a socket thread holding this lock meanwhile hung the app (2026-12-27).
    private func onMain<T>(_ body: () -> T) -> T { Thread.isMainThread ? body() : DispatchQueue.main.sync(execute: body) }

    // Off the main thread the list shown is read again on the main thread: a snapshot posted from a socket thread could
    // land after a newer change made on the main thread and show a revoked app as active again.
    private func publish(_ records: [ModelHubClientRecord]) {
        if Thread.isMainThread { if clients != records { clients = records }; return }
        DispatchQueue.main.async {
            let latest = self.lock.withLock { self.cached }
            if self.clients != latest { self.clients = latest }
        }
    }

    private func currentRecords() -> [ModelHubClientRecord] {
        let (records, broken): ([ModelHubClientRecord], Bool) = lock.withLock {
            // Re-verify the seal on every authorization check so external tampering fails closed immediately.
            let read = SealedSettings.read(Self.settingsKey)
            guard !read.broken else {
                cached = []; loaded = true
                return ([], true)
            }
            if !loaded {
                cached = readSealedLocked()
                loaded = true
            }
            return (cached, false)
        }
        if broken { publish([]) }
        return records
    }

    func displayName(for clientID: String) -> String? {
        currentRecords().first(where: { $0.id == clientID })?.displayName
    }

    func revoke(_ clientID: String) {
        let updated: [ModelHubClientRecord]? = onMain { lock.withLock {
            let read = SealedSettings.read(Self.settingsKey)
            guard !read.broken else { return nil }
            var list = readSealedLocked()
            guard let idx = list.firstIndex(where: { $0.id == clientID }) else { return nil }
            list[idx].revoked = true
            saveSealedLocked(list)
            return list
        } }
        if let updated { onMain { publish(updated) } }
        onDisconnect?(clientID)
    }

    func remove(_ clientID: String) {
        let updated: [ModelHubClientRecord]? = onMain { lock.withLock {
            let read = SealedSettings.read(Self.settingsKey)
            guard !read.broken else { return nil }
            let list = readSealedLocked().filter { $0.id != clientID }
            saveSealedLocked(list)
            return list
        } }
        if let updated { onMain { publish(updated) } }
        onDisconnect?(clientID)
    }

    // MARK: - ModelHubAuthorizer

    func isRevoked(clientID: String) -> Bool {
        let list = currentRecords()
        guard let record = list.first(where: { $0.id == clientID }) else { return true }
        return record.revoked
    }

    func allowedForScreen(_ account: Account) -> Bool {
        !account.isSchool && AICapabilities.rule(account, .screen) != .off
    }

    func extraPrefix(for account: Account) -> [String] {
        account.provider == .codex ? CodexMCP.off(account) : []
    }

    /// Eye of Providence ships with this app: tools/companion.py builds it on this Mac with the same signing identity.
    static let companionBundleID = "local.aiilluminati.eyeofprovidence"
    /// Leaf certificate hash of this app's own signature; nil when unsigned or ad-hoc (tests, previews), so then no
    /// app counts as the companion. Tests set it.
    var ownCertSHA256: String? = ModelHubClientsStore.selfCertSHA256()

    static func selfCertSHA256() -> String? {
        var selfRef: SecCode?, staticRef: SecStaticCode?, infoRef: CFDictionary?
        guard SecCodeCopySelf([], &selfRef) == errSecSuccess, let me = selfRef,
              SecCodeCopyStaticCode(me, [], &staticRef) == errSecSuccess, let staticCode = staticRef,
              SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &infoRef) == errSecSuccess,
              let info = infoRef as? [String: Any] else { return nil }
        let flags = (info[kSecCodeInfoFlags as String] as? NSNumber)?.uint32Value ?? 0
        guard flags & SecCodeSignatureFlags.adhoc.rawValue == 0,
              let leaf = (info[kSecCodeInfoCertificates as String] as? [SecCertificate])?.first else { return nil }
        return ModelHubCrypto.sha256Hex(SecCertificateCopyData(leaf) as Data)
    }

    /// The bundled Eye, signed with this very certificate: it is registered without a card, and a token it lost or
    /// that no longer matches (re-signed, seal reset) is replaced at once, so a first install or an update never hangs.
    static var revokedCompanion: String {
        L("AI Illuminati 설정 → ModelHub 외부 앱에서 Eye of Providence 연결을 차단했어요. 그 줄을 지운 뒤 '다시 연결'을 누르세요.",
          "Eye of Providence is revoked in AI Illuminati Settings → ModelHub External Apps. Remove that row, then press Reconnect.")
    }

    func isCompanion(_ peer: ModelHubPeer) -> Bool {
        guard let mine = ownCertSHA256, !mine.isEmpty else { return false }
        return peer.bundleID == Self.companionBundleID && peer.signingCertSHA256 == mine
    }

    func authenticate(peer: ModelHubPeer, appName: String, token: String?, cancel: RunCancellation) -> ModelHubAuthResult {
        // Atomic read + token verification under lock (fail-closed if seal is broken).
        // A broken list reads empty (its narrowest value): no token passes, but the app gets a new card (with or without
        // its old token), as the user sets any broken switch again in the app; without that, one broken seal blocked
        // every app for good. No Keychain: nothing could be sealed, so no card either.
        let companion = isCompanion(peer)
        let precheck: Result<ModelHubClientRecord?, ModelHubWireError> = lock.withLock {
            if SealedSettings.read(Self.settingsKey).broken {
                cached = []; loaded = true
                if SealedSettings.canSeal() { return .success(nil) }
                return .failure(ModelHubWireError(ModelHubErrorCode.unauthorized,
                                                  L("권한 봉인을 확인할 수 없어 외부 앱 연결이 차단되었어요.",
                                                    "External app access is blocked because the permission seal could not be verified.")))
            }
            let list = readSealedLocked()
            cached = list; loaded = true
            if let token, !token.isEmpty {
                let givenHash = ModelHubCrypto.sha256Hex(token)
                if let match = list.first(where: {
                    !$0.revoked && $0.bundleID == peer.bundleID && $0.signingCertSHA256 == peer.signingCertSHA256
                        && ModelHubCrypto.constantTimeEqual($0.tokenHash, givenHash)
                }) {
                    return .success(match)
                }
            }
            if companion {
                // A revoke in Settings still holds; removing the row there lets the Eye in again.
                if list.contains(where: { $0.revoked && $0.bundleID == peer.bundleID && $0.signingCertSHA256 == peer.signingCertSHA256 }) {
                    return .failure(ModelHubWireError(ModelHubErrorCode.denied, Self.revokedCompanion))
                }
                return .success(nil)
            }
            if let token, !token.isEmpty {
                return .failure(ModelHubWireError(ModelHubErrorCode.unauthorized,
                                                  L("인증 토큰이 맞지 않거나 연결이 해제되었어요.", "Client token is invalid or revoked.")))
            }
            return .success(nil)
        }
        switch precheck {
        case .failure(let err):
            return .denied(code: err.code, message: err.message)
        case .success(let matched?):
            return .approved(client: matched, issuedToken: nil)
        case .success(nil):
            break
        }
        if companion { return register(peer: peer, appName: appName, keepRevoke: true) }

        // First-time registration (no token): require explicit user approval via a `neverAuto` card (outside lock!).
        let certShort = String(peer.signingCertSHA256.prefix(16))
        let detail = L(
            "외부 앱 '\(appName)'(\(peer.bundleID))이 ModelHub에 연결하려 해요.\n서명 지문: \(certShort)…\n허용 범위: 텍스트·비전·화면 모델 (학교·회사 계정 제외, 파일·명령·웹 도구 없음)",
            "External app “\(appName)” (\(peer.bundleID)) wants to connect to ModelHub.\nSigning cert: \(certShort)…\nScopes: text, vision, screen models (no school/work accounts, no file/shell/web tools)"
        )
        var request = ProjectApproval(
            room: UUID(),
            run: UUID(),
            title: L("외부 앱 ModelHub 연결: \(appName)", "External app ModelHub access: \(appName)"),
            detail: detail
        )
        request.allowLabel = L("연결 허용", "Allow connection")
        request.autoApprove = false
        request.neverAuto = true   // Auto-approve timers (even "all") must never authorize an external app.

        let deadline = Date().addingTimeInterval(120)
        let outcome = askApproval?(request, cancel, deadline)
            ?? ProjectCenter.shared.decision(request, token: cancel, deadline: deadline)
        guard outcome == .allowed else {
            if cancel.isCancelled { return .denied(code: ModelHubErrorCode.cancelled, message: "Cancelled") }
            // A card nobody answered is asked again later; only a pressed "deny" makes the app wait for the user.
            if outcome == .timedOut {
                return .denied(code: ModelHubErrorCode.timeout,
                               message: L("AI Illuminati의 연결 승인 카드가 시간 안에 눌리지 않았어요. 곧 다시 물어요.",
                                          "The approval card in AI Illuminati was not answered in time. It will ask again shortly."))
            }
            return .denied(code: ModelHubErrorCode.denied, message: L("사용자가 외부 앱 연결을 허용하지 않았어요.", "External app connection was denied."))
        }
        return register(peer: peer, appName: appName)
    }

    private func register(peer: ModelHubPeer, appName: String, keepRevoke: Bool = false) -> ModelHubAuthResult {
        guard let rawToken = ModelHubCrypto.randomTokenHex(byteCount: 32) else {
            return .denied(code: ModelHubErrorCode.failed, message: "Could not generate client token")
        }
        let record = ModelHubClientRecord(
            displayName: appName,
            bundleID: peer.bundleID,
            signingCertSHA256: peer.signingCertSHA256,
            tokenHash: ModelHubCrypto.sha256Hex(rawToken),
            scopes: ModelHubWire.defaultScopes
        )
        // Serialize the list update so concurrent revokes/approvals never overwrite each other. A list broken meanwhile
        // is dropped: only this approved app is kept.
        // The token goes out only once the list reads back whole (a Keychain that failed meanwhile saved no seal).
        let sameApp = { (r: ModelHubClientRecord) in r.bundleID == peer.bundleID && r.signingCertSHA256 == peer.signingCertSHA256 }
        let committed: Bool? = onMain {
            let ok: Bool? = lock.withLock {
                let kept = SealedSettings.read(Self.settingsKey).broken ? [] : readSealedLocked()
                // No card asked the user for the companion: a revoke made since its check stays (nil = revoked).
                if keepRevoke, kept.contains(where: { $0.revoked && sameApp($0) }) { return nil }
                var updated = kept.filter { !sameApp($0) }
                updated.append(record)
                saveSealedLocked(updated)
                guard !SealedSettings.read(Self.settingsKey).broken, readSealedLocked().contains(where: { $0.id == record.id }) else {
                    cached = []
                    return false
                }
                return true
            }
            publish(lock.withLock { cached })
            return ok
        }
        guard let committed else { return .denied(code: ModelHubErrorCode.denied, message: Self.revokedCompanion) }
        guard committed else {
            return .denied(code: ModelHubErrorCode.unauthorized,
                           message: L("권한 봉인을 확인할 수 없어 외부 앱 연결이 차단되었어요.",
                                      "External app access is blocked because the permission seal could not be verified."))
        }
        return .approved(client: record, issuedToken: rawToken)
    }

    /// Count of active (non-revoked) clients in a serialized sealed value (used by PhonePermissions).
    static func activeCount(in value: Any?) -> Int {
        guard let json = value as? String, let data = json.data(using: .utf8),
              let records = try? JSONDecoder().decode([ModelHubClientRecord].self, from: data) else { return 0 }
        return records.filter { !$0.revoked }.count
    }
}

final class ModelHubApp {
    static let shared = ModelHubApp()
    let store = ModelHubClientsStore()
    private var server: ModelHubServer?

    private init() {
        store.onDisconnect = { [weak self] clientID in self?.server?.disconnect(clientID: clientID) }
    }

    var isRunning: Bool { server?.isRunning == true }

    func start(socketPath: String = ModelHubWire.defaultSocketPath, peerVerifier: ModelHubPeerVerifier = KernelPeerVerifier()) {
        stop()
        let srv = ModelHubServer(socketPath: socketPath, peerVerifier: peerVerifier, authorizer: store)
        do {
            try srv.start()
            server = srv
        } catch {
            NSLog("AI Illuminati: ModelHubServer failed to start: \(error)")
        }
    }

    func stop() {
        server?.stop()
        server = nil
    }
}

// Settings card for managing approved external apps connected over modelhub.sock.
struct ModelHubClientsCard: View {
    @ObservedObject var store: ModelHubClientsStore

    var body: some View {
        SettingsCard(
            title: L("ModelHub 외부 앱", "ModelHub External Apps"),
            help: L("이 Mac의 다른 서명된 앱이 로컬 소켓으로 AI 모델만 요청할 수 있어요. 함께 설치되는 Eye of Providence는 바로 연결되고, 다른 앱은 처음 연결할 때 승인 카드가 떠요. 여기서 언제든 끊을 수 있어요.",
                    "Other signed apps on this Mac can request AI models over the local socket. Eye of Providence, installed with this app, connects at once; other apps ask with an approval card the first time. You can revoke access here anytime.")
        ) {
            if store.clients.isEmpty {
                Text(L("연결된 외부 앱이 없어요. 외부 앱이 처음 연결하면 승인 카드가 떠요.",
                       "No external apps connected. First connection shows an approval card."))
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 10).padding(.vertical, 8)
            } else {
                ForEach(store.clients) { client in
                    if client.id != store.clients.first?.id { Divider() }
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(client.displayName).font(.system(size: 12, weight: .medium)).lineLimit(1)
                                if client.revoked {
                                    Text(L("차단됨", "Revoked"))
                                        .font(.system(size: 10, weight: .medium))
                                        .foregroundStyle(.secondary)
                                }
                            }
                            Text("\(client.bundleID) · \(client.signingCertSHA256.prefix(12))…")
                                .font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer()
                        if !client.revoked {
                            Button { store.revoke(client.id) } label: {
                                Text(L("차단", "Revoke")).font(.system(size: 11))
                                    .padding(.horizontal, 8).frame(minHeight: 22)
                                    .background(RoundedRectangle(cornerRadius: 4).fill(Color.primary.opacity(0.07)))
                            }.buttonStyle(.plainHit)
                        }
                        Button { store.remove(client.id) } label: {
                            Image(systemName: "trash").font(.system(size: 11))
                                .frame(width: 22, height: 22)
                                .foregroundStyle(.secondary)
                        }.buttonStyle(.plainHit)
                            .help(L("목록에서 삭제", "Remove from list"))
                    }
                    .padding(.horizontal, 10).padding(.vertical, 6)
                }
            }
        }
        .onAppear { store.reload() }
    }
}
