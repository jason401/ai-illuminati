import Foundation
import Darwin
import Security
import CryptoKit

// Who listens on modelhub.sock: the token, the screen and the answers that move the hands go only to AI Illuminati.
// Anything of the same user could bind that path while AI Illuminati is not running, so before `hello` the kernel's
// audit token of the listening process is checked: a valid signature, bundle `local.aiilluminati`, and the same leaf
// certificate this app is signed with (both are built with the Mac's "AI Illuminati Local Signing" identity).
protocol ModelHubServerCheck: Sendable {
    /// nil when the peer on `fd` is AI Illuminati, else why not (said in the panel).
    func refusal(fd: Int32) -> String?
}

/// Tests and previews run unsigned with a fake server of their own; only the real app checks.
struct AnyModelHubServer: ModelHubServerCheck {
    func refusal(fd: Int32) -> String? { nil }
}

struct SignedIlluminatiServer: ModelHubServerCheck {
    static let bundleID = EyeStore.illuminatiBundleID

    func refusal(fd: Int32) -> String? {
        let notIlluminati = L("ModelHub 자리에 AI Illuminati가 아닌 프로그램이 있어요. 연결하지 않았어요.",
                              "Something other than AI Illuminati is on the ModelHub socket. The Eye did not connect.")
        var token = audit_token_t()
        var len = socklen_t(MemoryLayout<audit_token_t>.size)
        let rc = withUnsafeMutablePointer(to: &token) { getsockopt(fd, SOL_LOCAL, LOCAL_PEERTOKEN, $0, &len) }
        guard rc == 0, len == socklen_t(MemoryLayout<audit_token_t>.size), uid_t(token.val.1) == geteuid() else { return notIlluminati }
        let tokenData = Data(bytes: &token, count: MemoryLayout<audit_token_t>.size)
        var codeRef: SecCode?
        guard SecCodeCopyGuestWithAttributes(nil, [kSecGuestAttributeAudit as String: tokenData] as CFDictionary, [], &codeRef) == errSecSuccess,
              let code = codeRef, SecCodeCheckValidity(code, [], nil) == errSecSuccess,
              let peer = Self.signer(of: code), peer.bundleID == Self.bundleID else { return notIlluminati }
        var selfRef: SecCode?
        guard SecCodeCopySelf([], &selfRef) == errSecSuccess, let me = selfRef, let mine = Self.signer(of: me),
              mine.certSHA256 == peer.certSHA256 else { return notIlluminati }
        return nil
    }

    /// Bundle ID and leaf certificate hash of a validly signed, not ad-hoc application.
    static func signer(of code: SecCode) -> (bundleID: String, certSHA256: String)? {
        var staticRef: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticRef) == errSecSuccess, let staticCode = staticRef,
              SecStaticCodeCheckValidity(staticCode, [], nil) == errSecSuccess else { return nil }
        var infoRef: CFDictionary?
        guard SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &infoRef) == errSecSuccess,
              let info = infoRef as? [String: Any] else { return nil }
        let flags = (info[kSecCodeInfoFlags as String] as? NSNumber)?.uint32Value ?? 0
        guard flags & SecCodeSignatureFlags.adhoc.rawValue == 0,
              let leaf = (info[kSecCodeInfoCertificates as String] as? [SecCertificate])?.first,
              let plist = info[kSecCodeInfoPList as String] as? [String: Any],
              let bundleID = plist["CFBundleIdentifier"] as? String, !bundleID.isEmpty else { return nil }
        if let signedID = info[kSecCodeInfoIdentifier as String] as? String, signedID != bundleID { return nil }
        let hash = SHA256.hash(data: SecCertificateCopyData(leaf) as Data).map { String(format: "%02x", $0) }.joined()
        return (bundleID, hash)
    }
}
