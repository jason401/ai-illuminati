import Foundation
import Security

// No password or key travels in a file, environment variable, command line or log.
enum KeychainClient {
    static let requirement = KeychainWire.requirement(for: KeychainWire.service)

    private final class Response {
        let ready = DispatchSemaphore(value: 0)
        private let lock = NSLock()
        private var result: (OSStatus, Data?)?
        func finish(_ status: OSStatus, _ data: Data?) {
            lock.lock(); defer { lock.unlock() }
            guard result == nil else { return }
            result = (status, data)
            ready.signal()
        }
        func wait(_ seconds: Int) -> (OSStatus, Data?) {
            guard ready.wait(timeout: .now() + .seconds(seconds)) == .success else { return (errSecNotAvailable, nil) }
            lock.lock(); defer { lock.unlock() }
            return result ?? (errSecNotAvailable, nil)
        }
    }

    static func send(_ operation: String, _ account: String, _ data: Data? = nil) -> (OSStatus, Data?) {
        guard let requirement else { return (errSecNotAvailable, nil) }
        let connection = NSXPCConnection(serviceName: KeychainWire.service)
        connection.setCodeSigningRequirement(requirement)
        connection.remoteObjectInterface = NSXPCInterface(with: KeychainRequest.self)
        let response = Response()
        connection.interruptionHandler = { response.finish(errSecNotAvailable, nil) }
        connection.invalidationHandler = { response.finish(errSecNotAvailable, nil) }
        connection.resume()
        defer { connection.invalidate() }
        guard let proxy = connection.remoteObjectProxyWithErrorHandler({ _ in response.finish(errSecNotAvailable, nil) })
            as? KeychainRequest else { return (errSecNotAvailable, nil) }
        proxy.perform(operation, account: account, data: data, reply: response.finish)
        return response.wait(operation == "authorize" ? 120 : 3)
    }
}

public enum AppKeychain {
    enum Failure: Error { case unavailable }
    static var memory: [String: Data] = [:]
    static var refuseForTests = false
    private static let lock = NSLock()

    static func request(_ op: String, _ account: String, _ data: Data? = nil) -> (OSStatus, Data?) {
        if AccountStore.usesRealHome { return KeychainClient.send(op, account, data) }
        lock.lock(); defer { lock.unlock() }
        if refuseForTests { return (errSecInteractionNotAllowed, nil) }
        switch op {
        case "read", "authorize":
            guard let value = memory[account] else { return (errSecItemNotFound, nil) }
            return (errSecSuccess, value)
        case "create" where memory[account] != nil: return (errSecDuplicateItem, nil)
        default: memory[account] = data; return (errSecSuccess, nil)
        }
    }

    public static func phoneValue(_ account: String) throws -> String? {
        guard account == KeychainWire.page || account == KeychainWire.permission else { throw Failure.unavailable }
        let (status, data) = request("read", account)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data, let text = String(data: data, encoding: .utf8), !text.isEmpty
        else { throw Failure.unavailable }
        return text
    }

    public static func setPhoneValue(_ value: String?, for account: String, createOnly: Bool) -> Bool {
        guard account == KeychainWire.page || account == KeychainWire.permission else { return false }
        let op = value == nil ? "remove" : (createOnly ? "create" : "save")
        let status = request(op, account, value.map { Data($0.utf8) }).0
        return status == errSecSuccess || (value == nil && status == errSecItemNotFound)
    }

    // Explicit Mac action only. Never wait for human interaction under the settings lock.
    public static func authorize() -> Bool {
        for account in [KeychainWire.seal, KeychainWire.page, KeychainWire.permission] {
            let status = request("read", account).0
            if status == errSecItemNotFound || status == errSecSuccess { continue }
            guard status == errSecInteractionNotAllowed || status == errSecAuthFailed,
                  request("authorize", account).0 == errSecSuccess,
                  request("read", account).0 == errSecSuccess else { return false }
        }
        return true
    }
}
