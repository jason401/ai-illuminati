import Foundation
import CryptoKit
import AILocalization

// iPhone notifications (Web Push, docs/IPHONE_PUSH_PLAN.md): the Home Screen page subscribes, the Mac keeps the
// subscriptions and its VAPID key in the folder the App gives, and sends each alert to Apple's push server itself
// (RFC 8291 aes128gcm + RFC 8292 VAPID, CryptoKit only). It knows no chat: the App decides what to send.
// Used on the main queue only (the server answers there; push service replies come back to it).
public final class RemotePush {
    public struct Device: Codable, Equatable {
        public var id: String
        public var name: String
        public var created: Date
        public var on: Bool
    }

    // A device and where its alerts go: the endpoint and the browser's keys (RFC 8291 `p256dh` and `auth`, base64url).
    struct Subscription: Codable, Equatable {
        var device: Device
        var endpoint: String
        var p256dh: String
        var auth: String
    }

    public private(set) var devices: [Device] = []
    // Called on the main queue after `devices` changed (a phone subscribed, Apple said a subscription is gone).
    public var changed: (() -> Void)?

    private(set) var subscriptions: [Subscription] = []
    private let file: URL
    let key: P256.Signing.PrivateKey
    // One POST to a push service and its HTTP status (nil: no answer), on any queue. Tests put a fake one here.
    var post: (URLRequest, @escaping (Int?) -> Void) -> Void = RemotePush.urlSessionPost
    var now: () -> Date = Date.init

    static let maxDevices = 20
    // The encrypted body must stay within the 4096 bytes every push service takes (RFC 8030 7.2): the 86-byte header,
    // the 0x02 delimiter and the 16-byte tag leave 3993 bytes for the JSON.
    static let maxPayload = 4096 - 86 - 1 - 16
    static let ttl = 24 * 3600
    // Apple refuses a VAPID `sub` it cannot read as a contact (localhost-style addresses); no personal address is sent.
    static let subject = "mailto:ai-illuminati@users.noreply.github.com"

    public init(folder: URL) {
        let manager = FileManager.default
        try? manager.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        file = folder.appendingPathComponent("push-devices.json")
        let keyFile = folder.appendingPathComponent("vapid-key")
        if let raw = try? Data(contentsOf: keyFile), let saved = try? P256.Signing.PrivateKey(rawRepresentation: raw) {
            key = saved
            let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
            subscriptions = (try? Data(contentsOf: file)).flatMap { try? decoder.decode([Subscription].self, from: $0) } ?? []
        } else {
            // Made once. Subscriptions made with a lost key cannot be sent to (the phone subscribes again), so none stay.
            key = P256.Signing.PrivateKey()
            Self.write(key.rawRepresentation, to: keyFile)
            Self.write(Data("[]".utf8), to: file)
        }
        devices = subscriptions.map(\.device)
    }

    // One alert to every device that is on. `tag` folds alerts of the same item into one; `open` is the page's
    // fragment to show when it is tapped (`#c=<id>` or `#inbox`); `badge` the Home Screen icon's number.
    public func send(title: String, body: String, tag: String, open: String, badge: Int?) {
        deliver(Self.payload(title: title, body: body, tag: tag, open: open, badge: badge), topic: Self.topic(tag),
                to: subscriptions.filter(\.device.on))
    }

    public func sendTest() { sendTest(to: subscriptions.filter(\.device.on)) }

    public func setOn(_ id: String, _ on: Bool) {
        guard let i = subscriptions.firstIndex(where: { $0.device.id == id }), subscriptions[i].device.on != on else { return }
        var list = subscriptions; list[i].device.on = on
        commit(list)
    }

    public func remove(_ id: String) {
        guard subscriptions.contains(where: { $0.device.id == id }) else { return }
        commit(subscriptions.filter { $0.device.id != id })
    }

    public func removeAll() {
        guard !subscriptions.isEmpty else { return }
        commit([])
    }

    // MARK: Subscriptions

    static func deviceID(_ endpoint: String) -> String {
        SHA256.hash(data: Data(endpoint.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    // A phone's subscription from the page: the same endpoint again keeps its id, date and on/off.
    @discardableResult
    func subscribe(endpoint: String, p256dh: String, auth: String, name: String) -> Device? {
        guard Self.endpointURL(endpoint) != nil,
              let ua = Self.data(b64url: p256dh), (try? P256.KeyAgreement.PublicKey(x963Representation: ua)) != nil,
              let secret = Self.data(b64url: auth), secret.count == 16 else { return nil }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let id = Self.deviceID(endpoint)
        var list = subscriptions
        let old = list.first { $0.device.id == id }?.device
        list.removeAll { $0.device.id == id }
        let device = Device(id: id, name: trimmed.isEmpty ? old?.name ?? "iPhone" : String(trimmed.prefix(60)),
                            created: old?.created ?? Date(timeIntervalSince1970: now().timeIntervalSince1970.rounded(.down)),   // as saved (ISO 8601)
                            on: old?.on ?? true)
        list.append(Subscription(device: device, endpoint: endpoint, p256dh: p256dh, auth: auth))
        if list.count > Self.maxDevices { list.removeFirst(list.count - Self.maxDevices) }   // the oldest go
        commit(list)
        return device
    }

    func unsubscribe(endpoint: String) -> Bool {
        let id = Self.deviceID(endpoint)
        guard subscriptions.contains(where: { $0.device.id == id }) else { return false }
        commit(subscriptions.filter { $0.device.id != id })
        return true
    }

    private func commit(_ list: [Subscription]) {
        subscriptions = list
        devices = list.map(\.device)
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601; encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(list) { Self.write(data, to: file) }
        DispatchQueue.main.async { [weak self] in self?.changed?() }
    }

    // Owner-only from the first byte: the key signs for this Mac, and an endpoint with its keys lets anyone alert the phone.
    static func write(_ data: Data, to url: URL) {
        let temp = url.deletingLastPathComponent().appendingPathComponent("." + url.lastPathComponent + ".tmp")
        try? FileManager.default.removeItem(at: temp)
        guard FileManager.default.createFile(atPath: temp.path, contents: data, attributes: [.posixPermissions: 0o600]) else { return }
        if rename(temp.path, url.path) != 0 { try? FileManager.default.removeItem(at: temp) }
    }

    // Push services have public names on https's port: no address literal (any numeric form ends in digits, so the last
    // label must be letters), no single-label, local or tailnet name, no user info. A public name pointing at a private
    // address is not caught; only the key holder subscribes, and redirects are not followed.
    static func endpointURL(_ text: String) -> URL? {
        guard text.utf8.count <= 2048, let parts = URLComponents(string: text), parts.scheme?.lowercased() == "https",
              parts.user == nil, parts.password == nil, parts.port == nil || parts.port == 443,
              let host = parts.host?.lowercased(), let url = parts.url else { return nil }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2, labels.allSatisfy({ !$0.isEmpty && $0.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") } }),
              let last = labels.last, last.allSatisfy(\.isLetter) || last.hasPrefix("xn--") else { return nil }
        let local: Set<String> = ["localhost", "local", "internal", "lan", "home", "corp", "intranet", "arpa", "test", "invalid", "onion"]
        guard !local.contains(String(last)), !host.hasSuffix(".ts.net"), !host.hasSuffix(".tailscale.net") else { return nil }
        return url
    }

    // MARK: Sending

    static func payload(title: String, body: String, tag: String, open: String, badge: Int?) -> Data {
        func json(_ text: String) -> Data {
            var object: [String: Any] = ["title": String(title.prefix(120)), "body": text, "tag": String(tag.prefix(200)),
                                         "open": String(open.prefix(200))]
            if let badge { object["badge"] = max(0, badge) }
            return (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data("{}".utf8)
        }
        var text = body.count > maxPayload ? String(body.prefix(maxPayload)) : body
        while true {
            let data = json(text)
            let over = data.count - maxPayload
            if over <= 0 || text.isEmpty { return data }
            // Drop the extra bytes as JSON writes them (\n and \" take two, other controls six) and mark the cut.
            var cut = Substring(text.hasSuffix("…") ? String(text.dropLast()) : text)
            var drop = over + "…".utf8.count
            while drop > 0, let last = cut.last {
                drop -= last.unicodeScalars.reduce(0) { sum, u in
                    sum + ("\"\\\n\r\t".unicodeScalars.contains(u) ? 2 : u.value < 0x20 ? 6 : String(u).utf8.count)
                }
                cut.removeLast()
            }
            text = cut.isEmpty ? "" : cut + "…"
        }
    }

    // `Topic` lets the push service replace a waiting alert of the same item: at most 32 base64url characters.
    static func topic(_ tag: String) -> String? {
        tag.isEmpty ? nil : String(b64url(Data(SHA256.hash(data: Data(tag.utf8)))).prefix(32))
    }

    @discardableResult
    func sendTest(to list: [Subscription]) -> Int {
        let payload = Self.payload(title: "AI Illuminati", body: L("테스트 알림이에요. 누르면 페이지가 열려요.", "A test notification. Tap it to open the page."),
                                   tag: "test", open: "", badge: nil)
        deliver(payload, topic: Self.topic("test"), to: list)
        return list.count
    }

    private func deliver(_ payload: Data, topic: String?, to list: [Subscription]) {
        for subscription in list {
            guard let request = request(subscription, payload: payload, topic: topic) else { continue }
            post(request) { [weak self] status in
                // 404/410: the subscription is gone for good (RFC 8030 7.3); anything else may pass.
                guard status == 404 || status == 410 else { return }
                DispatchQueue.main.async { _ = self?.unsubscribe(endpoint: subscription.endpoint) }
            }
        }
    }

    func request(_ subscription: Subscription, payload: Data, topic: String?) -> URLRequest? {
        guard let url = Self.endpointURL(subscription.endpoint), let ua = Self.data(b64url: subscription.p256dh),
              let auth = Self.data(b64url: subscription.auth), let body = try? Self.encrypt(payload, uaPublic: ua, auth: auth),
              let token = vapidToken(audience: Self.origin(url)) else { return nil }
        var request = URLRequest(url: url, timeoutInterval: 30)
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue("vapid t=\(token), k=\(publicKey)", forHTTPHeaderField: "Authorization")
        request.setValue(String(Self.ttl), forHTTPHeaderField: "TTL")
        request.setValue("aes128gcm", forHTTPHeaderField: "Content-Encoding")
        request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        request.setValue("high", forHTTPHeaderField: "Urgency")
        if let topic { request.setValue(topic, forHTTPHeaderField: "Topic") }
        return request
    }

    static func origin(_ url: URL) -> String {
        let parts = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let port = parts?.port.map { $0 == 443 ? "" : ":\($0)" } ?? ""
        return "https://" + (parts?.host?.lowercased() ?? "") + port
    }

    // The application server key the page subscribes with: the uncompressed P-256 point, base64url.
    var publicKey: String { Self.b64url(key.publicKey.x963Representation) }

    // RFC 8292: an ES256 JWT for the push service's origin, valid 12 hours (under its 24-hour limit).
    func vapidToken(audience: String) -> String? {
        let claims: [String: Any] = ["aud": audience, "exp": Int(now().timeIntervalSince1970) + 12 * 3600, "sub": Self.subject]
        guard let body = try? JSONSerialization.data(withJSONObject: claims, options: [.sortedKeys, .withoutEscapingSlashes]) else { return nil }
        let input = Self.b64url(Data(#"{"typ":"JWT","alg":"ES256"}"#.utf8)) + "." + Self.b64url(body)
        guard let signature = try? key.signature(for: Data(input.utf8)) else { return nil }
        return input + "." + Self.b64url(signature.rawRepresentation)
    }

    enum CryptoError: Error { case tooLong }

    // RFC 8291 with one aes128gcm record (RFC 8188): salt(16) | rs(4) | idlen(1) | the server's one-time public key(65),
    // then the payload with its 0x02 delimiter, sealed. Tests give the RFC's salt and key; sending makes fresh ones.
    static func encrypt(_ plain: Data, uaPublic: Data, auth: Data, salt: Data? = nil,
                        serverKey: P256.KeyAgreement.PrivateKey = P256.KeyAgreement.PrivateKey()) throws -> Data {
        let recordSize = 4096
        guard plain.count + 1 + 16 <= recordSize else { throw CryptoError.tooLong }
        let salt = salt ?? Data(SymmetricKey(size: .bits128).withUnsafeBytes { Array($0) })
        let ua = try P256.KeyAgreement.PublicKey(x963Representation: uaPublic)
        let asPublic = serverKey.publicKey.x963Representation
        let shared = try serverKey.sharedSecretFromKeyAgreement(with: ua)
        let ikm = shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: auth,
                                                 sharedInfo: Data("WebPush: info".utf8) + [0] + uaPublic + asPublic, outputByteCount: 32)
        let cek = HKDF<SHA256>.deriveKey(inputKeyMaterial: ikm, salt: salt, info: Data("Content-Encoding: aes128gcm".utf8) + [0], outputByteCount: 16)
        let nonce = HKDF<SHA256>.deriveKey(inputKeyMaterial: ikm, salt: salt, info: Data("Content-Encoding: nonce".utf8) + [0], outputByteCount: 12)
        let sealed = try AES.GCM.seal(plain + [2], using: cek, nonce: AES.GCM.Nonce(data: nonce.withUnsafeBytes { Data($0) }))
        var header = salt
        header += withUnsafeBytes(of: UInt32(recordSize).bigEndian) { Data($0) }
        header.append(UInt8(asPublic.count))
        header += asPublic
        return header + sealed.ciphertext + sealed.tag
    }

    static func b64url(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func data(b64url text: String) -> Data? {
        var s = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        s += String(repeating: "=", count: (4 - s.count % 4) % 4)
        return Data(base64Encoded: s)
    }

    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
    }
    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil; configuration.urlCache = nil
        return URLSession(configuration: configuration, delegate: NoRedirects(), delegateQueue: nil)
    }()
    private static func urlSessionPost(_ request: URLRequest, _ done: @escaping (Int?) -> Void) {
        session.dataTask(with: request) { _, response, _ in done((response as? HTTPURLResponse)?.statusCode) }.resume()
    }

    // MARK: Server

    // The two files the Home Screen app fetches without the key (`RemoteServer`); neither holds a secret.
    static func file(_ path: String) -> RemoteResponse? {
        switch path {
        case "/manifest.json": return RemoteResponse(type: "application/manifest+json; charset=utf-8", body: Data(manifest.utf8))
        case "/sw.js": return RemoteResponse(type: "text/javascript; charset=utf-8", body: Data(worker.utf8))
        default: return nil
        }
    }

    // `/api/push/*`, after the server's key check.
    func respond(_ request: RemoteRequest) -> RemoteResponse {
        let json = request.json ?? [:]
        func info(_ device: Device) -> [String: Any] { ["id": device.id, "name": device.name, "on": device.on] }
        switch (request.method, request.path) {
        case ("GET", "/api/push/key"):
            var answer: [String: Any] = ["key": publicKey]
            if let endpoint = request.query["endpoint"], let device = devices.first(where: { $0.id == Self.deviceID(endpoint) }) {
                answer["device"] = info(device)
            }
            return .json(answer)
        case ("POST", "/api/push/subscribe"):
            let keys = json["keys"] as? [String: Any] ?? [:]
            guard let endpoint = json["endpoint"] as? String, let p256dh = keys["p256dh"] as? String, let auth = keys["auth"] as? String,
                  let device = subscribe(endpoint: endpoint, p256dh: p256dh, auth: auth, name: json["name"] as? String ?? "") else {
                return .error(400, L("이 알림 구독은 받을 수 없어요.", "This notification subscription cannot be used."))
            }
            return .json(["device": info(device)])
        case ("POST", "/api/push/unsubscribe"):
            guard let endpoint = json["endpoint"] as? String else { return .error(400, "endpoint") }
            return .json(["removed": unsubscribe(endpoint: endpoint)])
        case ("POST", "/api/push/test"):
            var list = subscriptions.filter(\.device.on)
            if let endpoint = json["endpoint"] as? String {
                list = list.filter { $0.device.id == Self.deviceID(endpoint) }
            }
            guard !list.isEmpty else {
                return .error(409, L("알림이 켜진 기기가 없어요. Mac의 iPhone 창을 확인해 주세요.", "No device has notifications on. Check the iPhone window on the Mac."))
            }
            return .json(["sent": sendTest(to: list)])
        default:
            return .error(404, "not found")
        }
    }

    // No start_url: the Home Screen app then starts at the address it was added from, which carries `?k=` (the page
    // keeps the key in the URL and in its own storage). "/" would start a newly added app without its key.
    static let manifest = #"""
    {"name":"AI Illuminati","short_name":"AI Illuminati","id":"/","scope":"/","display":"standalone","background_color":"#ffffff","icons":[{"src":"/apple-touch-icon.png","type":"image/png","sizes":"180x180"}]}
    """#

    // Alerts only: no fetch handler, so the page loads as before. A tap shows the alert's page in an open window
    // (the page moves there itself, keeping its drafts) or opens one; the key comes from the app's own storage.
    static let worker = #"""
    self.addEventListener('install', () => self.skipWaiting());
    self.addEventListener('activate', e => e.waitUntil(self.clients.claim()));
    self.addEventListener('push', e => {
      let d = {};
      try { d = e.data ? e.data.json() : {}; } catch (_) { d = { body: e.data ? e.data.text() : '' }; }
      const jobs = [self.registration.showNotification(d.title || 'AI Illuminati',
        { body: d.body || '', tag: d.tag || undefined, data: { open: typeof d.open === 'string' ? d.open : '' } })];
      if (typeof d.badge === 'number' && self.navigator.setAppBadge) {
        jobs.push((d.badge > 0 ? self.navigator.setAppBadge(d.badge) : self.navigator.clearAppBadge()).catch(() => {}));
      }
      e.waitUntil(Promise.all(jobs));
    });
    self.addEventListener('notificationclick', e => {
      e.notification.close();
      const open = (e.notification.data && e.notification.data.open) || '';
      const hash = /^#[A-Za-z0-9=._:%-]*$/.test(open) ? open : '';
      e.waitUntil(self.clients.matchAll({ type: 'window', includeUncontrolled: true }).then(async list => {
        const win = list.find(c => new URL(c.url).origin === self.location.origin);
        if (!win) return self.clients.openWindow('/' + hash);
        try { await win.focus(); } catch (_) {}
        win.postMessage({ open: hash });
      }));
    });
    """#

    // The page's part: `<head>` lines and the script that registers the service worker and subscribes.
    static func pageHead() -> String {
        #"<link rel="manifest" href="/manifest.json">"# + "\n" +
        "<style>#pushRow { cursor:pointer; } #pushRow button { flex:none; border:0; background:none; color:var(--accent); " +
        "font:600 15px -apple-system, system-ui; padding:6px 4px; } #pushRow #pushHide { color:var(--dim); font-size:20px; font-weight:400; }</style>"
    }

    static func pageScript() -> String {
        let strings: [String: String] = [
            "on": L("이 iPhone에서 알림 받기", "Get notifications on this iPhone"),
            "onSub": L("Inbox에 새 항목이 생기면 알려 줘요", "Alerts when something new reaches the Inbox"),
            "done": L("알림을 켰어요", "Notifications are on"),
            "test": L("테스트", "Test"),
            "sent": L("테스트 알림을 보냈어요", "Test notification sent"),
            "denied": L("알림이 허용되지 않았어요. 설정 → 알림에서 켤 수 있어요.", "Notifications are not allowed. Turn them on in Settings → Notifications."),
            "failed": L("알림을 켜지 못했어요", "Could not turn on notifications"),
            "hide": L("닫기", "Close"),
        ]
        let json = String(data: (try? JSONSerialization.data(withJSONObject: strings, options: [.sortedKeys])) ?? Data("{}".utf8), encoding: .utf8) ?? "{}"
        return pageScriptTemplate.replacingOccurrences(of: "__PUSH_STRINGS__", with: json)
    }

    // Runs inside the page's script after KEY, $, esc and api, before its first route(): it only adds a listener and
    // starts its own async work, so the order does not matter. Everything else stays inside the function.
    // Offered only in the Home Screen app (iOS has push nowhere else). Subscribed and known to the Mac: no row.
    // pushOn/pushEnd remember this phone's own choice: a new endpoint (the browser renewed it) is sent again quietly,
    // but the same endpoint unknown to the Mac was removed there, so the row comes back instead of re-adding it.
    static let pageScriptTemplate = #"""
    (function () {
      const P = __PUSH_STRINGS__;
      if (!standalone || !('serviceWorker' in navigator) || !('PushManager' in window) || !window.isSecureContext) return;
      navigator.serviceWorker.addEventListener('message', e => {
        const open = e.data && e.data.open;
        if (typeof open === 'string' && (open === '' || open[0] === '#') && location.hash !== open) location.hash = open;
      });
      let reg = null, key = '';
      const bytes = s => Uint8Array.from(atob(s.replace(/-/g, '+').replace(/_/g, '/') + '='.repeat((4 - s.length % 4) % 4)), c => c.charCodeAt(0));
      const same = (a, b) => !!a && a.byteLength === b.length && new Uint8Array(a).every((x, i) => x === b[i]);
      const deviceName = () => /iPad/.test(navigator.userAgent) ? 'iPad' : /iPhone/.test(navigator.userAgent) ? 'iPhone' : /Mac/.test(navigator.userAgent) ? 'Mac' : 'Browser';
      function row(text, sub, button, keep) {   // keep: the offer's × hides it on this device for good; others only close
        const slot = $('pushSlot');
        if (!text) { slot.innerHTML = ''; return; }
        slot.innerHTML = '<div class="row updrow" id="pushRow"><span class="mark"><span class="dot"></span></span><span class="name"><div>' + esc(text) +
          '</div>' + (sub ? '<div class="sub">' + esc(sub) + '</div>' : '') + '</span>' +
          (button ? '<button id="pushBtn">' + esc(button) + '</button>' : '') + '<button id="pushHide" aria-label="' + esc(P.hide) + '">×</button></div>';
        $('pushHide').onclick = e => { e.stopPropagation(); if (keep) localStorage.setItem('pushHide', '1'); row(''); };
      }
      async function send(sub) {
        const j = sub.toJSON();
        await api('/api/push/subscribe', { endpoint: j.endpoint, keys: j.keys, name: deviceName() });
        localStorage.setItem('pushOn', '1'); localStorage.setItem('pushEnd', j.endpoint); localStorage.removeItem('pushHide');
      }
      function offer() {
        if (localStorage.getItem('pushHide') || Notification.permission === 'denied') return row('');
        row(P.on, P.onSub, '', true);
        $('pushRow').onclick = turnOn;
      }
      async function turnOn() {
        let granted;
        try { granted = (await Notification.requestPermission()) === 'granted'; } catch (_) { granted = false; }   // asked first: iOS asks only inside a tap
        if (!granted) return row(P.denied);
        try {
          const sub = await reg.pushManager.getSubscription() || await reg.pushManager.subscribe({ userVisibleOnly: true, applicationServerKey: bytes(key) });
          await send(sub);
          row(P.done, '', P.test);
          $('pushBtn').onclick = async e => {
            e.stopPropagation();
            try { await api('/api/push/test', { endpoint: sub.endpoint }); row(P.sent); } catch (err) { row(String(err.message || err)); }
          };
        } catch (err) { row(P.failed, String(err.message || err)); }
      }
      (async () => {
        try {
          reg = await navigator.serviceWorker.register('/sw.js', { scope: '/' });
          let sub = await reg.pushManager.getSubscription();
          const state = await api('/api/push/key' + (sub ? '?endpoint=' + encodeURIComponent(sub.endpoint) : ''));
          key = state.key;
          if (sub && !same(sub.options && sub.options.applicationServerKey, bytes(key))) { await sub.unsubscribe(); sub = null; }   // the Mac's key changed
          if (sub && state.device) return;
          const mine = localStorage.getItem('pushOn') && Notification.permission === 'granted';
          if (mine && sub && sub.endpoint !== localStorage.getItem('pushEnd')) return send(sub);
          if (mine && !sub) {
            try { return await send(await reg.pushManager.subscribe({ userVisibleOnly: true, applicationServerKey: bytes(key) })); } catch (_) {}
          }
          localStorage.removeItem('pushOn');
          offer();
        } catch (_) {}
      })();
    })();
    """#
}
