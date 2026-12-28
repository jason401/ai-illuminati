import Foundation
import CryptoKit
import Darwin
import Security
import AIAccounts
import AIModels

// Local Unix domain socket server for ModelHub API v1 (modelhub.sock).
// AIRuntime owns transport, kernel peer verification (LOCAL_PEERTOKEN + SecCode), and ModelHub execution;
// App owns authorization policy, the client list's storage, and approval cards via ModelHubAuthorizer.

public struct ModelHubPeer: Equatable, Sendable {
    public let pid: pid_t
    public let uid: uid_t
    public let bundleID: String
    public let signingCertSHA256: String

    public init(pid: pid_t, uid: uid_t, bundleID: String, signingCertSHA256: String) {
        self.pid = pid; self.uid = uid; self.bundleID = bundleID; self.signingCertSHA256 = signingCertSHA256
    }
}

public protocol ModelHubPeerVerifier: Sendable {
    func verify(fd: Int32) -> Result<ModelHubPeer, ModelHubWireError>
}

/// Production verifier: reads the kernel audit token via LOCAL_PEERTOKEN (no PID reuse TOCTOU), checks same UID,
/// validates live dynamic & static SecCode signatures, rejects ad-hoc/unsigned/Apple CLI tools, and pins the leaf
/// signing certificate SHA-256 + signed Info.plist CFBundleIdentifier.
public struct KernelPeerVerifier: ModelHubPeerVerifier {
    public init() {}

    public static func readAuditToken(fd: Int32) -> (pid: pid_t, euid: uid_t, token: audit_token_t)? {
        var token = audit_token_t()
        var len = socklen_t(MemoryLayout<audit_token_t>.size)
        let rc = withUnsafeMutablePointer(to: &token) { ptr in
            getsockopt(fd, SOL_LOCAL, LOCAL_PEERTOKEN, ptr, &len)
        }
        guard rc == 0, len == socklen_t(MemoryLayout<audit_token_t>.size) else { return nil }
        return (pid: pid_t(token.val.5), euid: uid_t(token.val.1), token: token)
    }

    public func verify(fd: Int32) -> Result<ModelHubPeer, ModelHubWireError> {
        guard let peer = Self.readAuditToken(fd: fd) else {
            return .failure(ModelHubWireError(ModelHubErrorCode.unauthorized, "Could not read peer audit token"))
        }
        guard peer.euid == geteuid() else {
            return .failure(ModelHubWireError(ModelHubErrorCode.unauthorized, "Peer user does not match"))
        }
        var token = peer.token
        let tokenData = Data(bytes: &token, count: MemoryLayout<audit_token_t>.size)
        let attrs: [String: Any] = [kSecGuestAttributeAudit as String: tokenData]
        var codeRef: SecCode?
        guard SecCodeCopyGuestWithAttributes(nil, attrs as CFDictionary, [], &codeRef) == errSecSuccess,
              let code = codeRef else {
            return .failure(ModelHubWireError(ModelHubErrorCode.unauthorized, "Could not locate peer code signature"))
        }
        guard SecCodeCheckValidity(code, [], nil) == errSecSuccess else {
            return .failure(ModelHubWireError(ModelHubErrorCode.unauthorized, "Peer dynamic code signature is invalid"))
        }
        var staticRef: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticRef) == errSecSuccess, let staticCode = staticRef else {
            return .failure(ModelHubWireError(ModelHubErrorCode.unauthorized, "Could not read peer static code"))
        }
        guard SecStaticCodeCheckValidity(staticCode, [], nil) == errSecSuccess else {
            return .failure(ModelHubWireError(ModelHubErrorCode.unauthorized, "Peer static code signature is invalid"))
        }
        var infoRef: CFDictionary?
        guard SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &infoRef) == errSecSuccess,
              let info = infoRef as? [String: Any] else {
            return .failure(ModelHubWireError(ModelHubErrorCode.unauthorized, "Could not inspect peer signing info"))
        }
        // Reject ad-hoc / linker-signed binaries (e.g. locally compiled C/Swift scripts).
        let flags = (info[kSecCodeInfoFlags as String] as? NSNumber)?.uint32Value ?? 0
        if (flags & SecCodeSignatureFlags.adhoc.rawValue) != 0 {
            return .failure(ModelHubWireError(ModelHubErrorCode.unauthorized, "Ad-hoc signed peers are not allowed"))
        }
        guard let certs = info[kSecCodeInfoCertificates as String] as? [SecCertificate], let leaf = certs.first else {
            return .failure(ModelHubWireError(ModelHubErrorCode.unauthorized, "Peer has no signing certificate"))
        }
        guard let plist = info[kSecCodeInfoPList as String] as? [String: Any],
              let bundleID = plist["CFBundleIdentifier"] as? String, !bundleID.isEmpty,
              let packageType = plist["CFBundlePackageType"] as? String, packageType == "APPL",
              !bundleID.hasPrefix("com.apple.") else {
            return .failure(ModelHubWireError(ModelHubErrorCode.unauthorized, "Peer must be a signed application bundle"))
        }
        if let signedID = info[kSecCodeInfoIdentifier as String] as? String, signedID != bundleID {
            return .failure(ModelHubWireError(ModelHubErrorCode.unauthorized, "Peer signing identifier mismatches bundle ID"))
        }
        let leafData = SecCertificateCopyData(leaf) as Data
        let certHash = ModelHubCrypto.sha256Hex(leafData)
        return .success(ModelHubPeer(pid: peer.pid, uid: peer.euid, bundleID: bundleID, signingCertSHA256: certHash))
    }
}

public enum ModelHubCrypto {
    public static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
    public static func sha256Hex(_ text: String) -> String { sha256Hex(Data(text.utf8)) }
    public static func constantTimeEqual(_ a: String, _ b: String) -> Bool {
        let ab = Array(a.utf8), bb = Array(b.utf8)
        guard ab.count == bb.count, !ab.isEmpty else { return false }
        return zip(ab, bb).reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) } == 0
    }
    public static func randomTokenHex(byteCount: Int = 32) -> String? {
        var bytes = [UInt8](repeating: 0, count: byteCount)
        guard SecRandomCopyBytes(kSecRandomDefault, byteCount, &bytes) == errSecSuccess else { return nil }
        return bytes.map { String(format: "%02x", $0) }.joined()
    }
}

/// Approved external client record (stored in the App's settings; raw token is never persisted server-side).
public struct ModelHubClientRecord: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var displayName: String
    public var bundleID: String
    public var signingCertSHA256: String
    public var tokenHash: String
    public var scopes: [String]
    public var createdAt: Date
    public var revoked: Bool

    public init(id: String = UUID().uuidString, displayName: String, bundleID: String, signingCertSHA256: String,
                tokenHash: String, scopes: [String] = ModelHubWire.defaultScopes, createdAt: Date = Date(), revoked: Bool = false) {
        self.id = id; self.displayName = displayName; self.bundleID = bundleID
        self.signingCertSHA256 = signingCertSHA256; self.tokenHash = tokenHash
        self.scopes = scopes; self.createdAt = createdAt; self.revoked = revoked
    }
}

public enum ModelHubAuthResult: Sendable {
    case approved(client: ModelHubClientRecord, issuedToken: String?)
    case denied(code: String, message: String)
}

/// Policy delegate implemented by App (AIRuntime decides no permission).
public protocol ModelHubAuthorizer: AnyObject, Sendable {
    func authenticate(peer: ModelHubPeer, appName: String, token: String?, cancel: RunCancellation) -> ModelHubAuthResult
    func isRevoked(clientID: String) -> Bool
    func allowedForScreen(_ account: Account) -> Bool
    func extraPrefix(for account: Account) -> [String]
}

extension ModelHubAuthorizer {
    public func allowedForScreen(_ account: Account) -> Bool {
        !account.isSchool && AICapabilities.rule(account, .screen) != .off
    }
    public func extraPrefix(for account: Account) -> [String] { [] }
}

/// Generic local NDJSON ModelHub server on `modelhub.sock`.
public final class ModelHubServer: @unchecked Sendable {
    public let socketPath: String
    let peerVerifier: ModelHubPeerVerifier
    let authorizer: ModelHubAuthorizer
    /// Injectable seam for tests to supply a fake ScreenModelSession without launching Python/MLX.
    public var screenSessionFactory: ((ModelRef) -> ScreenModelSession?)?
    /// Injectable seam for tests to supply a custom ScreenCloudCall (defaults to ModelHub.screenCaller).
    public var screenCallerFactory: ((ModelRef, RunConditions) -> any ScreenCloudCall)?

    private let lock = NSLock()
    private var listenFD: Int32 = -1
    private var running = false
    private var connections: [ObjectIdentifier: Connection] = [:]

    public init(socketPath: String = ModelHubWire.defaultSocketPath,
                peerVerifier: ModelHubPeerVerifier = KernelPeerVerifier(),
                authorizer: ModelHubAuthorizer) {
        self.socketPath = socketPath
        self.peerVerifier = peerVerifier
        self.authorizer = authorizer
    }

    deinit { stop() }

    public var isRunning: Bool { lock.withLock { running } }

    public func start() throws {
        lock.lock()
        defer { lock.unlock() }
        if running { return }
        let parent = (socketPath as NSString).deletingLastPathComponent
        var isDir: ObjCBool = false
        if !FileManager.default.fileExists(atPath: parent, isDirectory: &isDir) {
            try FileManager.default.createDirectory(atPath: parent, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        } else if !isDir.boolValue {
            throw ModelHubWireError(ModelHubErrorCode.failed, "Socket parent path is not a directory")
        }
        var pst = stat()
        // Never chmod shared sticky directories such as /tmp; only tighten private user-owned directories.
        if stat(parent, &pst) == 0, pst.st_uid == geteuid(), (pst.st_mode & S_ISVTX) == 0 {
            _ = chmod(parent, 0o700)
        }

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(socketPath.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: addr.sun_path) else {
            throw ModelHubWireError(ModelHubErrorCode.failed, "Socket path exceeds AF_UNIX sun_path limit")
        }
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in raw.copyBytes(from: bytes); raw[bytes.count] = 0 }

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw ModelHubWireError(ModelHubErrorCode.failed, "socket() failed (errno=\(errno))")
        }
        var one: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        unlink(socketPath)
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bound == 0 else {
            let err = errno; close(fd)
            throw ModelHubWireError(ModelHubErrorCode.failed, "bind() failed (errno=\(err))")
        }
        guard chmod(socketPath, 0o600) == 0, Darwin.listen(fd, 16) == 0 else {
            let err = errno; close(fd); unlink(socketPath)
            throw ModelHubWireError(ModelHubErrorCode.failed, "chmod/listen failed (errno=\(err))")
        }
        signal(SIGPIPE, SIG_IGN)
        listenFD = fd
        running = true

        Thread.detachNewThread { [weak self] in self?.acceptLoop(fd) }
    }

    public func stop() {
        lock.lock()
        let wasRunning = running
        running = false
        let fd = listenFD
        listenFD = -1
        let active = Array(connections.values)
        connections.removeAll()
        lock.unlock()

        if fd >= 0 {
            _ = shutdown(fd, SHUT_RDWR)
            close(fd)
        }
        if wasRunning { unlink(socketPath) }
        for conn in active { conn.closeNow() }
    }

    /// Immediately severs all active connections belonging to `clientID` and cancels their work.
    public func disconnect(clientID: String) {
        let targets: [Connection] = lock.withLock {
            connections.values.filter { $0.clientID == clientID }
        }
        for conn in targets { conn.closeNow() }
    }

    public var activeConnectionCount: Int { lock.withLock { connections.count } }

    private func acceptLoop(_ fd: Int32) {
        while true {
            let clientFD = accept(fd, nil, nil)
            if clientFD < 0 {
                if !isRunning { return }
                let err = errno
                if err == EINTR { continue }
                if err == EBADF || err == EINVAL { return }
                Thread.sleep(forTimeInterval: 0.05)
                continue
            }
            var one: Int32 = 1
            _ = setsockopt(clientFD, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))

            // Fail-closed: verify kernel peer identity before reading any bytes from the socket.
            switch peerVerifier.verify(fd: clientFD) {
            case .failure(let err):
                if let payload = try? ModelHubWire.encodeMessage(.error(id: "", code: err.code, message: err.message)) {
                    _ = Connection.writeAll(fd: clientFD, data: payload)
                }
                close(clientFD)
            case .success(let peer):
                let conn = Connection(fd: clientFD, peer: peer, server: self)
                let key = ObjectIdentifier(conn)
                let acceptIt: Bool = lock.withLock {
                    guard running else { return false }
                    connections[key] = conn
                    return true
                }
                guard acceptIt else { close(clientFD); return }
                Thread.detachNewThread { conn.readLoop() }
            }
        }
    }

    func removeConnection(_ conn: Connection) {
        lock.withLock { _ = connections.removeValue(forKey: ObjectIdentifier(conn)) }
    }

    // MARK: - Persistent Connection

    final class Connection: @unchecked Sendable {
        let fd: Int32
        let peer: ModelHubPeer
        weak var server: ModelHubServer?

        private let stateLock = NSLock()
        private let writeLock = NSLock()
        private var closed = false
        private var clientRecord: ModelHubClientRecord?
        private var activeRequests: [String: RunCancellation] = [:]
        private var callers: [String: any ScreenCloudCall] = [:]
        private var sessions: [String: ScreenModelSession] = [:]

        init(fd: Int32, peer: ModelHubPeer, server: ModelHubServer) {
            self.fd = fd; self.peer = peer; self.server = server
        }

        var client: ModelHubClientRecord? { stateLock.withLock { clientRecord } }
        var clientID: String? { stateLock.withLock { clientRecord?.id } }

        func setClient(_ record: ModelHubClientRecord) {
            stateLock.withLock { clientRecord = record }
        }

        func registerRequest(_ id: String, cancel: RunCancellation) -> Bool {
            stateLock.withLock {
                guard !closed, activeRequests[id] == nil else { return false }
                activeRequests[id] = cancel
                return true
            }
        }

        func finishRequest(_ id: String) {
            stateLock.withLock { _ = activeRequests.removeValue(forKey: id) }
        }

        func cancelRequest(_ targetID: String) -> Bool {
            let token = stateLock.withLock { activeRequests[targetID] }
            token?.cancel()
            return token != nil
        }

        func storeCaller(_ callerId: String, _ caller: any ScreenCloudCall) {
            let old: (any ScreenCloudCall)? = stateLock.withLock {
                guard !closed else { return caller }
                let prev = callers[callerId]
                callers[callerId] = caller
                return prev
            }
            old?.cancel()
        }

        func caller(_ callerId: String) -> (any ScreenCloudCall)? {
            stateLock.withLock { callers[callerId] }
        }

        func dropCaller(_ callerId: String) -> Bool {
            let old = stateLock.withLock { callers.removeValue(forKey: callerId) }
            old?.cancel()
            return old != nil
        }

        func storeSession(_ sessionId: String, _ session: ScreenModelSession) {
            let old: ScreenModelSession? = stateLock.withLock {
                guard !closed else { return session }
                let prev = sessions[sessionId]
                sessions[sessionId] = session
                return prev
            }
            old?.stop()
        }

        func session(_ sessionId: String) -> ScreenModelSession? {
            stateLock.withLock { sessions[sessionId] }
        }

        func dropSession(_ sessionId: String) -> Bool {
            let old = stateLock.withLock { sessions.removeValue(forKey: sessionId) }
            old?.stop()
            return old != nil
        }

        @discardableResult
        func send(_ message: ModelHubServerMessage) -> Bool {
            let payload: Data
            do { payload = try ModelHubWire.encodeMessage(message) }
            catch let err as ModelHubWireError {
                guard let fallback = try? ModelHubWire.encodeMessage(.error(id: message.id, code: err.code, message: err.message)) else { return false }
                payload = fallback
            } catch { return false }

            let ok: Bool = writeLock.withLock {
                if stateLock.withLock({ closed }) { return false }
                return Self.writeAll(fd: fd, data: payload)
            }
            if !ok { closeNow() }
            return ok
        }

        static func writeAll(fd: Int32, data: Data) -> Bool {
            data.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return true }
                var sent = 0
                while sent < raw.count {
                    let n = write(fd, base.advanced(by: sent), raw.count - sent)
                    if n < 0 {
                        if errno == EINTR { continue }
                        return false
                    }
                    if n == 0 { return false }
                    sent += n
                }
                return true
            }
        }

        /// Initiates shutdown and releases resources without closing `fd` under an active reader/writer.
        /// `readLoop()`'s defer drains `writeLock` and performs the sole `close(fd)` so the fd number cannot be reused mid-I/O.
        func closeNow() {
            let resources: ([RunCancellation], [any ScreenCloudCall], [ScreenModelSession])? = stateLock.withLock {
                guard !closed else { return nil }
                closed = true
                let r = (Array(activeRequests.values), Array(callers.values), Array(sessions.values))
                activeRequests.removeAll(); callers.removeAll(); sessions.removeAll()
                return r
            }
            guard let (tokens, activeCallers, activeSessions) = resources else { return }
            _ = shutdown(fd, SHUT_RDWR)
            server?.removeConnection(self)
            // Release all server resources immediately on EOF / disconnect / revoke.
            tokens.forEach { $0.cancel() }
            activeCallers.forEach { $0.cancel() }
            activeSessions.forEach { $0.stop() }
        }

        func readLoop() {
            defer {
                closeNow()
                // Drain any in-flight write before returning `fd` to the kernel descriptor table.
                writeLock.withLock {}
                close(fd)
            }
            var buffer = Data()
            var chunk = [UInt8](repeating: 0, count: 16384)
            let limit = ModelHubWire.maxRequestBytes + 1
            while true {
                let n = read(fd, &chunk, chunk.count)
                if n < 0 {
                    if errno == EINTR { continue }
                    return
                }
                if n == 0 { return }
                buffer.append(contentsOf: chunk.prefix(n))
                while let nl = buffer.firstIndex(of: 0x0A) {
                    var line = Data(buffer[buffer.startIndex..<nl])
                    buffer.removeSubrange(buffer.startIndex...nl)
                    if line.last == 0x0D { line.removeLast() }
                    if line.isEmpty { continue }
                    handleLine(line)
                    if stateLock.withLock({ closed }) { return }
                }
                if buffer.count > limit {
                    _ = send(.error(id: "", code: ModelHubErrorCode.frameTooLarge,
                                    message: "Request frame exceeds \(ModelHubWire.maxRequestBytes) bytes"))
                    return
                }
            }
        }

        private func handleLine(_ line: Data) {
            guard let server else { return }
            switch ModelHubWire.decodeRequest(line) {
            case .failure(let err):
                _ = send(.error(id: "", code: err.code, message: err.message))
            case .success(let req):
                // `cancel` runs inline on the reader thread so it interrupts in-flight requests with zero queueing delay.
                if req.op == "cancel" {
                    let target = req.params?["target"]?.stringValue ?? ""
                    let cancelled = !target.isEmpty && cancelRequest(target)
                    _ = send(.ok(id: req.id, data: .object(["cancelled": .bool(cancelled)])))
                    return
                }
                let cancel = RunCancellation()
                guard registerRequest(req.id, cancel: cancel) else {
                    _ = send(.error(id: req.id, code: ModelHubErrorCode.invalidRequest, message: "Duplicate active request id"))
                    return
                }
                DispatchQueue.global(qos: .userInitiated).async { [weak self, weak server] in
                    guard let self, let server else { return }
                    defer { self.finishRequest(req.id) }
                    server.dispatch(req, on: self, cancel: cancel)
                }
            }
        }
    }
}
