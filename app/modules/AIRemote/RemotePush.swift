import Foundation
import AILocalization

// iPhone notifications (Web Push, docs/IPHONE_PUSH_PLAN.md): the Home Screen page subscribes, the Mac keeps the
// subscriptions and its VAPID key in the folder the App gives, and sends each alert to Apple's push server itself
// (RFC 8291 aes128gcm + RFC 8292 VAPID, CryptoKit only). It knows no chat: the App decides what to send.
public final class RemotePush {
    public struct Device: Codable, Equatable {
        public var id: String
        public var name: String
        public var created: Date
        public var on: Bool
    }

    public private(set) var devices: [Device] = []
    // Called on the main queue after `devices` changed (a phone subscribed, Apple said a subscription is gone).
    public var changed: (() -> Void)?

    public init(folder: URL) {}

    // One alert to every device that is on. `tag` folds alerts of the same item into one; `open` is the page's
    // fragment to show when it is tapped (`#c=<id>` or `#inbox`); `badge` the Home Screen icon's number.
    public func send(title: String, body: String, tag: String, open: String, badge: Int?) {}
    public func sendTest() {}
    public func setOn(_ id: String, _ on: Bool) {}
    public func remove(_ id: String) {}
    public func removeAll() {}

    // The page's part: `<head>` lines and the script that registers the service worker and subscribes.
    static func pageHead() -> String { "" }
    static func pageScript() -> String { "" }
}
