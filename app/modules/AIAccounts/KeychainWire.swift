import Foundation
import Security
import CryptoKit

// Compiled into both peers. Don't let unrelated app edits change the service's code directory.
@objc(AIKeychainRequest) protocol KeychainRequest {
    func perform(_ operation: String, account: String, data: Data?, reply: @escaping (Int32, Data?) -> Void)
}

enum KeychainWire {
    static let app = "local.aiilluminati"
    static let service = app + ".Keychain"
    static let seal = "seal", page = "page key", permission = "permission key"

    // Pin the peer's identifier AND our own leaf. Never accept a caller-supplied certificate or path.
    static func requirement(for identifier: String) -> String? {
        var code: SecCode?, image: SecStaticCode?, info: CFDictionary?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
              SecCodeCopyStaticCode(code, [], &image) == errSecSuccess, let image,
              SecCodeCopySigningInformation(image, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let certificates = (info as? [String: Any])?[kSecCodeInfoCertificates as String] as? [SecCertificate],
              let leaf = certificates.first else { return nil }
        let hash = Insecure.SHA1.hash(data: SecCertificateCopyData(leaf) as Data).map { String(format: "%02x", $0) }.joined()
        return "identifier \"\(identifier)\" and certificate leaf = H\"\(hash)\""
    }
}
