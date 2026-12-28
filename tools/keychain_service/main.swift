import Foundation
import Security

// The login keychain may remember the client's CDHash. Only this small, independently
// signed XPC service touches the three items, even as the enclosing app changes.
final class KeychainService: NSObject, NSXPCListenerDelegate, KeychainRequest {
    private let queue = DispatchQueue(label: "local.aiilluminati.Keychain.operations")

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        guard connection.effectiveUserIdentifier == geteuid(),
              let requirement = KeychainWire.requirement(for: KeychainWire.app) else { return false }
        connection.setCodeSigningRequirement(requirement)
        connection.exportedInterface = NSXPCInterface(with: KeychainRequest.self)
        connection.exportedObject = self
        connection.resume()
        return true
    }

    func perform(_ operation: String, account: String, data: Data?, reply: @escaping (Int32, Data?) -> Void) {
        queue.async {
            let result = self.run(operation, account, data)
            reply(result.0, result.1)
        }
    }

    private func run(_ op: String, _ account: String, _ data: Data?) -> (OSStatus, Data?) {
        let service: String
        switch account {
        case KeychainWire.seal: service = "AI Illuminati permission seal"
        case KeychainWire.page, KeychainWire.permission: service = "AI Illuminati phone page"
        default: return (errSecParam, nil)
        }
        // The legacy login keychain doesn't always honor kSecUseAuthenticationUIFail.
        // Serialize its interaction switch inside this process, away from other app logins.
        guard SecKeychainSetUserInteractionAllowed(op == "authorize") == errSecSuccess else { return (errSecInteractionNotAllowed, nil) }
        defer { SecKeychainSetUserInteractionAllowed(false) }
        var item: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                  kSecAttrService as String: service, kSecAttrAccount as String: account]
        switch op {
        case "read", "authorize":
            item[kSecReturnData as String] = true
            item[kSecMatchLimit as String] = kSecMatchLimitOne
            var value: CFTypeRef?
            let status = SecItemCopyMatching(item as CFDictionary, &value)
            return (status, op == "read" && status == errSecSuccess ? value as? Data : nil)
        case "remove" where account == KeychainWire.permission:
            return (SecItemDelete(item as CFDictionary), nil)
        case "create", "save":
            guard let data, !data.isEmpty, data.count <= 4096 else { return (errSecParam, nil) }
            if account == KeychainWire.seal && (op != "create" || data.count != 32) { return (errSecParam, nil) }
            if op == "save" {
                let status = SecItemUpdate(item as CFDictionary, [kSecValueData as String: data] as CFDictionary)
                if status != errSecItemNotFound { return (status, nil) }
            }
            item[kSecValueData as String] = data
            item[kSecAttrLabel as String] = service
            return (SecItemAdd(item as CFDictionary, nil), nil)
        default: return (errSecParam, nil)
        }
    }
}

let delegate = KeychainService()
let listener = NSXPCListener.service()
listener.delegate = delegate
listener.resume()
