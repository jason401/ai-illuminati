// iPhone notifications (RemotePush), checked twice: in the app tests (testWebPush: the public API through the real
// server) and by run_mode2 stage 12, compiled with AIRemote's own files and -D WEB_PUSH_INTERNAL, for what only the
// module sees (RFC 8291 Appendix A, the VAPID token, the requests, the endpoint rules, 404/410). Nothing reaches a
// push service: the internal checks replace `post`, the app test never sends to a device that is on.
import Foundation
import CryptoKit

private func pushB64(_ data: Data) -> String {
    data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
}
private func pushData(_ text: String) -> Data {
    var s = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
    s += String(repeating: "=", count: (4 - s.count % 4) % 4)
    return Data(base64Encoded: s)!
}
private func pushFolder() -> URL {
    let folder = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("web-push-\(UUID().uuidString)")
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder
}
private func pushMode(_ url: URL) -> Int {
    ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.posixPermissions] as? NSNumber)?.intValue ?? -1
}
private func pushPump(_ seconds: TimeInterval = 0.2, until done: () -> Bool = { false }) {
    let deadline = Date().addingTimeInterval(seconds)
    while !done() && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
}

#if WEB_PUSH_INTERNAL
import JavaScriptCore

private func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
    if !condition() { fatalError("FAIL: web push: " + message) }
}

// The receiving side of RFC 8291, to read back what the Mac sent.
private func pushDecrypt(_ body: Data, uaKey: P256.KeyAgreement.PrivateKey, auth: Data) -> Data? {
    guard body.count > 86 else { return nil }
    let bytes = [UInt8](body)
    let salt = Data(bytes[0..<16]), idlen = Int(bytes[20]), asPublic = Data(bytes[21..<(21 + idlen)])
    let rs = bytes[16..<20].reduce(0) { $0 << 8 | Int($1) }
    guard rs == 4096, idlen == 65, let server = try? P256.KeyAgreement.PublicKey(x963Representation: asPublic),
          let shared = try? uaKey.sharedSecretFromKeyAgreement(with: server) else { return nil }
    let uaPublic = uaKey.publicKey.x963Representation
    let ikm = shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: auth, sharedInfo: Data("WebPush: info".utf8) + [0] + uaPublic + asPublic, outputByteCount: 32)
    let cek = HKDF<SHA256>.deriveKey(inputKeyMaterial: ikm, salt: salt, info: Data("Content-Encoding: aes128gcm".utf8) + [0], outputByteCount: 16)
    let nonce = HKDF<SHA256>.deriveKey(inputKeyMaterial: ikm, salt: salt, info: Data("Content-Encoding: nonce".utf8) + [0], outputByteCount: 12)
    let sealed = Data(bytes[(21 + idlen)...])
    guard let box = try? AES.GCM.SealedBox(nonce: AES.GCM.Nonce(data: nonce.withUnsafeBytes { Data($0) }), ciphertext: sealed.dropLast(16), tag: sealed.suffix(16)),
          let plain = try? AES.GCM.open(box, using: cek), plain.last == 2 else { return nil }
    return plain.dropLast()
}

private func webPushChecks() {
    // RFC 8291 Appendix A: the same salt and one-time server key give the RFC's message, byte for byte.
    let plain = pushData("V2hlbiBJIGdyb3cgdXAsIEkgd2FudCB0byBiZSBhIHdhdGVybWVsb24")
    expect(String(decoding: plain, as: UTF8.self) == "When I grow up, I want to be a watermelon", "the RFC's plaintext")
    let asKey = try! P256.KeyAgreement.PrivateKey(rawRepresentation: pushData("yfWPiYE-n46HLnH0KqZOF1fJJU3MYrct3AELtAQ-oRw"))
    expect(pushB64(asKey.publicKey.x963Representation) == "BP4z9KsN6nGRTbVYI_c7VJSPQTBtkgcy27mlmlMoZIIgDll6e3vCYLocInmYWAmS6TlzAC8wEqKK6PBru3jl7A8", "the RFC's server key")
    let uaKey = try! P256.KeyAgreement.PrivateKey(rawRepresentation: pushData("q1dXpw3UpT5VOmu_cf_v6ih07Aems3njxI-JWgLcM94"))
    let uaPublic = pushData("BCVxsr7N_eNgVRqvHtD0zTZsEc6-VV-JvLexhqUzORcxaOzi6-AYWXvTBHm4bjyPjs7Vd8pZGH6SRpkNtoIAiw4")
    expect(uaKey.publicKey.x963Representation == uaPublic, "the RFC's browser key")
    let auth = pushData("BTBZMqHH6r4Tts7J_aSIgg")
    let body = try! RemotePush.encrypt(plain, uaPublic: uaPublic, auth: auth, salt: pushData("DGv6ra1nlYgDCS1FRnbzlw"), serverKey: asKey)
    let rfc = "DGv6ra1nlYgDCS1FRnbzlwAAEABBBP4z9KsN6nGRTbVYI_c7VJSPQTBtkgcy27mlmlMoZIIgDll6e3vCYLocInmYWAmS6TlzAC8wEqKK6PBru3jl7A_yl95bQpu6cVPTpK4Mqgkf1CXztLVBSt2Ks3oZwbuwXPXLWyouBWLVWGNWQexSgSxsj_Qulcy4a-fN"
    expect(pushB64(body) == rfc && body.count == 144, "RFC 8291 Appendix A message: \(pushB64(body))")
    expect(pushDecrypt(body, uaKey: uaKey, auth: auth) == plain, "the RFC's message reads back")
    // Fresh salt and key each time: different bytes, the same text.
    let a = try! RemotePush.encrypt(plain, uaPublic: uaPublic, auth: auth), b = try! RemotePush.encrypt(plain, uaPublic: uaPublic, auth: auth)
    expect(a != b && a.prefix(16) != b.prefix(16) && pushDecrypt(a, uaKey: uaKey, auth: auth) == plain && pushDecrypt(b, uaKey: uaKey, auth: auth) == plain,
           "each message has its own salt and key")
    expect((try? RemotePush.encrypt(Data(count: 4080), uaPublic: uaPublic, auth: auth)) == nil, "more than one 4096-byte record is refused")

    // The payload fits one push (4096 bytes encrypted): a long body is cut and marked, the rest stays.
    let long = String(repeating: "답이 끝났어요 \"quote\"\n", count: 600)
    let payload = RemotePush.payload(title: "제목", body: long, tag: "c-1", open: "#c=ABC", badge: 3)
    let object = (try? JSONSerialization.jsonObject(with: payload)) as? [String: Any] ?? [:]
    expect(payload.count <= RemotePush.maxPayload && payload.count > RemotePush.maxPayload - 40, "a long body fills the payload: \(payload.count)")
    expect(object["title"] as? String == "제목" && object["tag"] as? String == "c-1" && object["open"] as? String == "#c=ABC" && object["badge"] as? Int == 3
           && (object["body"] as? String)?.hasSuffix("…") == true && long.hasPrefix(String((object["body"] as? String ?? "").dropLast())), "the cut keeps the rest: \(object.keys)")
    expect((try? RemotePush.encrypt(payload, uaPublic: uaPublic, auth: auth))?.count ?? 9999 <= 4096, "the encrypted payload is at most 4096 bytes")
    let short = (try? JSONSerialization.jsonObject(with: RemotePush.payload(title: "t", body: "b/1", tag: "", open: "#inbox", badge: nil))) as? [String: Any] ?? [:]
    expect(short["body"] as? String == "b/1" && short["badge"] == nil && short["open"] as? String == "#inbox", "a short body is whole, no badge when none")

    // Topic: the same item replaces its waiting alert; at most 32 base64url characters.
    let topic = RemotePush.topic("chat:ABC-123 / answer") ?? ""
    expect(topic.count == 32 && topic.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" } && topic == RemotePush.topic("chat:ABC-123 / answer")
           && topic != RemotePush.topic("chat:ABC-124 / answer") && RemotePush.topic("") == nil, "Topic from the tag: \(topic)")

    // Endpoints: any public https push service; no http, address, local or tailnet name, other port or user info.
    for good in ["https://web.push.apple.com/QGuQyavXutnMH3a6CCbH", "https://fcm.googleapis.com/fcm/send/dX:APA91b",
                 "https://updates.push.services.mozilla.com/wpush/v2/gAAAA", "https://wns2-by3p.notify.windows.com/w/?token=BQYAAA",
                 "https://WEB.push.apple.com:443/x"] {
        expect(RemotePush.endpointURL(good) != nil, "allowed: \(good)")
    }
    for bad in ["http://web.push.apple.com/x", "https://127.0.0.1/x", "https://10.1.2.3/x", "https://192.168.0.2/x", "https://100.101.102.103/x",
                "https://[::1]/x", "https://[fe80::1]/x", "https://localhost/x", "https://mac.local/x", "https://mac.tail1234.ts.net/x",
                "https://2130706433/x", "https://0x7f.1/x", "https://127.1/x", "https://user:pw@web.push.apple.com/x", "https://web.push.apple.com:8443/x",
                "https://intranet/x", "https://push.corp/x", "ftp://web.push.apple.com/x", "", "web.push.apple.com/x",
                "https://web.push.apple.com/" + String(repeating: "a", count: 3000)] {
        expect(RemotePush.endpointURL(bad) == nil, "refused: \(bad.prefix(60))")
    }
    expect(RemotePush.origin(URL(string: "https://WEB.push.apple.com:443/a/b?c")!) == "https://web.push.apple.com", "the audience is the origin")

    // A push: encrypted for that browser, signed for that origin, with RFC 8030/8292's headers.
    let folder = pushFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let push = RemotePush(folder: folder)
    var posted: [URLRequest] = [], answer: [String: Int] = [:], changes = 0
    push.post = { request, done in posted.append(request); done(answer[request.url?.absoluteString ?? ""] ?? 201) }
    push.changed = { changes += 1 }
    let phones = (0..<3).map { _ in (P256.KeyAgreement.PrivateKey(), Data((0..<16).map { _ in UInt8.random(in: 0...255) })) }
    let endpoints = ["https://web.push.apple.com/one", "https://fcm.googleapis.com/fcm/send/two", "https://updates.push.services.mozilla.com/wpush/v2/three"]
    for (i, phone) in phones.enumerated() {
        expect(push.subscribe(endpoint: endpoints[i], p256dh: pushB64(phone.0.publicKey.x963Representation), auth: pushB64(phone.1), name: "Phone \(i)") != nil, "subscribe \(i)")
    }
    pushPump(until: { changes >= 3 })
    expect(push.devices.count == 3 && changes >= 3, "three devices, each change told: \(changes)")
    push.setOn(RemotePush.deviceID(endpoints[2]), false)
    posted = []
    push.send(title: "끝났어요", body: "답이 왔어요", tag: "c=X", open: "#c=X", badge: 2)
    expect(posted.count == 2 && Set(posted.compactMap { $0.url?.absoluteString }) == Set(endpoints.prefix(2)), "only the devices that are on: \(posted.count)")
    let request = posted[0]
    let headers = request.allHTTPHeaderFields ?? [:]
    expect(request.httpMethod == "POST" && headers["TTL"] == String(RemotePush.ttl) && headers["Content-Encoding"] == "aes128gcm"
           && headers["Urgency"] == "high" && headers["Topic"] == RemotePush.topic("c=X") && headers["Content-Type"] == "application/octet-stream",
           "push headers: \(headers)")
    let authorization = headers["Authorization"] ?? ""
    expect(authorization.hasPrefix("vapid t=") && authorization.hasSuffix(", k=" + push.publicKey), "Authorization: vapid t=…, k=<key>")
    let read = pushDecrypt(request.httpBody ?? Data(), uaKey: phones[0].0, auth: phones[0].1)
    let sent = read.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any] ?? [:]
    expect(sent["title"] as? String == "끝났어요" && sent["body"] as? String == "답이 왔어요" && sent["tag"] as? String == "c=X"
           && sent["open"] as? String == "#c=X" && sent["badge"] as? Int == 2, "the phone reads the alert: \(sent)")
    // RFC 8292: ES256 over header.claims, for the endpoint's origin, under 24 hours, a mailto contact; the key is k=.
    let token = String(authorization.dropFirst("vapid t=".count).prefix { $0 != "," })
    let parts = token.split(separator: ".").map(String.init)
    expect(parts.count == 3, "a JWT has three parts")
    let header = (try? JSONSerialization.jsonObject(with: pushData(parts[0]))) as? [String: Any] ?? [:]
    let claims = (try? JSONSerialization.jsonObject(with: pushData(parts[1]))) as? [String: Any] ?? [:]
    let exp = (claims["exp"] as? Int ?? 0) - Int(Date().timeIntervalSince1970)
    expect(header["alg"] as? String == "ES256" && header["typ"] as? String == "JWT", "JWT header \(header)")
    expect(claims["aud"] as? String == "https://web.push.apple.com" && exp > 3600 && exp < 24 * 3600
           && (claims["sub"] as? String)?.hasPrefix("mailto:") == true, "JWT claims \(claims)")
    let signer = try! P256.Signing.PublicKey(x963Representation: pushData(push.publicKey))
    let signature = try? P256.Signing.ECDSASignature(rawRepresentation: pushData(parts[2]))
    expect(signature.map { signer.isValidSignature($0, for: Data((parts[0] + "." + parts[1]).utf8)) } == true, "the JWT is signed by the VAPID key")
    let fcm = posted.first { $0.url?.host == "fcm.googleapis.com" }?.value(forHTTPHeaderField: "Authorization") ?? ""
    let fcmClaims = (try? JSONSerialization.jsonObject(with: pushData(String(fcm.dropFirst(8).prefix { $0 != "," }).split(separator: ".").map(String.init)[1]))) as? [String: Any]
    expect(fcmClaims?["aud"] as? String == "https://fcm.googleapis.com", "each push service gets its own audience")

    // 404/410: that subscription is gone and removed; other answers keep it.
    answer = [endpoints[0]: 410, endpoints[1]: 500]
    pushPump()   // setOn's own news first
    changes = 0
    push.send(title: "t", body: "b", tag: "", open: "", badge: nil)
    pushPump(until: { changes > 0 })
    expect(push.devices.map(\.id) == [RemotePush.deviceID(endpoints[1]), RemotePush.deviceID(endpoints[2])] && changes == 1, "410 removes, 500 keeps: \(push.devices)")
    answer = [endpoints[1]: 404]
    push.sendTest()
    pushPump(until: { push.devices.count == 1 })
    expect(push.devices.map(\.id) == [RemotePush.deviceID(endpoints[2])], "404 removes too")
    expect(push.devices == RemotePush(folder: folder).devices, "removals are saved")

    // The server: manifest and worker without the key, /api/push/* after it and inside the module; no push, as before.
    var handled: [String] = []
    let key = "k-123"
    let server = RemoteServer(port: 1, key: key, page: { Data() }, push: push) { handled.append($0.path); return .json(["app": true]) }
    let bare = RemoteServer(port: 1, key: key, page: { Data() }) { handled.append($0.path); return .error(404, "not found") }
    let manifest = server.respond(RemoteRequest(method: "GET", path: "/manifest.json"))
    let manifestText = String(decoding: manifest.body, as: UTF8.self)
    let manifestJSON = (try? JSONSerialization.jsonObject(with: manifest.body)) as? [String: Any] ?? [:]
    expect(manifest.status == 200 && manifest.type.hasPrefix("application/manifest+json") && manifestJSON["display"] as? String == "standalone"
           && manifestJSON["scope"] as? String == "/" && manifestJSON["start_url"] == nil && !manifestText.contains(key), "manifest: \(manifestText)")
    let worker = server.respond(RemoteRequest(method: "GET", path: "/sw.js"))
    let workerText = String(decoding: worker.body, as: UTF8.self)
    expect(worker.status == 200 && worker.type.hasPrefix("text/javascript") && workerText.contains("showNotification") && workerText.contains("setAppBadge")
           && workerText.contains("clearAppBadge") && workerText.contains("openWindow") && !workerText.contains(key), "sw.js")
    expect(bare.respond(RemoteRequest(method: "GET", path: "/manifest.json")).status == 404 && bare.respond(RemoteRequest(method: "GET", path: "/sw.js")).status == 404,
           "no push: no manifest, no worker")
    expect(server.respond(RemoteRequest(method: "GET", path: "/api/push/key")).status == 401, "/api/push/* needs the key")
    let keyAnswer = server.respond(RemoteRequest(method: "GET", path: "/api/push/key", headers: ["x-remote-key": key])).body
    expect((try? JSONSerialization.jsonObject(with: keyAnswer) as? [String: Any])?["key"] as? String == push.publicKey && handled.isEmpty,
           "the VAPID key, answered by the module")
    _ = bare.respond(RemoteRequest(method: "GET", path: "/api/push/key", headers: ["x-remote-key": key]))
    _ = server.respond(RemoteRequest(method: "GET", path: "/api/chats", headers: ["x-remote-key": key]))
    expect(handled == ["/api/push/key", "/api/chats"], "no push: /api/push/* goes to the App as before; other paths always do: \(handled)")
    func call(_ path: String, _ body: [String: Any], method: String = "POST") -> (Int, [String: Any]) {
        let r = server.respond(RemoteRequest(method: method, path: path, headers: ["x-remote-key": key], body: try! JSONSerialization.data(withJSONObject: body)))
        return (r.status, (try? JSONSerialization.jsonObject(with: r.body)) as? [String: Any] ?? [:])
    }
    expect(call("/api/push/test", [:]).0 == 409, "test with no device on: 409")
    push.setOn(RemotePush.deviceID(endpoints[2]), true)
    posted = []
    let tested = call("/api/push/test", ["endpoint": endpoints[2]])
    expect(tested.0 == 200 && tested.1["sent"] as? Int == 1 && posted.count == 1, "a test alert to the asking phone")
    let testRead = pushDecrypt(posted[0].httpBody ?? Data(), uaKey: phones[2].0, auth: phones[2].1).flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
    expect(testRead?["title"] as? String == "AI Illuminati" && testRead?["tag"] as? String == "test", "the test alert reads")
    expect(call("/api/push/subscribe", ["endpoint": "http://x.example.com/a", "keys": ["p256dh": push.publicKey, "auth": pushB64(Data(count: 16))]]).0 == 400
           && call("/api/push/subscribe", ["endpoint": "https://web.push.apple.com/z", "keys": ["p256dh": "AAAA", "auth": pushB64(Data(count: 16))]]).0 == 400
           && call("/api/push/subscribe", ["endpoint": "https://web.push.apple.com/z", "keys": ["p256dh": push.publicKey, "auth": "AAAA"]]).0 == 400
           && push.devices.count == 1, "bad subscriptions are refused")
    expect(call("/api/push/subscribe", [:], method: "GET").0 == 404 && call("/api/push/other", [:]).0 == 404, "unknown push paths")

    // At most 20 devices: the oldest go. A lost or broken key: a new one, and the old subscriptions go with it.
    for i in 0..<25 {
        push.subscribe(endpoint: "https://web.push.apple.com/many\(i)", p256dh: pushB64(phones[0].0.publicKey.x963Representation), auth: pushB64(phones[0].1), name: "")
    }
    expect(push.devices.count == RemotePush.maxDevices && push.devices.last?.id == RemotePush.deviceID("https://web.push.apple.com/many24")
           && push.devices.last?.name == "iPhone", "at most \(RemotePush.maxDevices) devices")
    try! Data("broken".utf8).write(to: folder.appendingPathComponent("vapid-key"))
    let fresh = RemotePush(folder: folder)
    expect(fresh.publicKey != push.publicKey && fresh.devices.isEmpty && pushMode(folder.appendingPathComponent("vapid-key")) == 0o600, "a broken key is replaced")

    // The page's parts and the worker are valid JavaScript (compiled, not run).
    let js = JSContext()!
    for (name, source) in [("sw.js", RemotePush.worker), ("page script", RemotePush.pageScript())] {
        js.exception = nil
        js.setObject(source, forKeyedSubscript: "src" as NSString)
        js.evaluateScript("new Function(src)")
        expect(js.exception == nil, "\(name) is JavaScript: \(js.exception?.toString() ?? "")")
    }
    expect(!RemotePush.pageScript().contains("__PUSH_STRINGS__") && RemotePush.pageHead().contains(#"<link rel="manifest" href="/manifest.json">"#), "page parts filled")
    print("PASS: web push (RFC 8291 Appendix A, VAPID, headers, endpoints, 404/410, server routes, page parts)")
}
@main private enum WebPushMain { static func main() { webPushChecks() } }

#else
import AIRemote

// The public API through the real server (127.0.0.1): files, subscription, saving, on/off, removal. Sends nothing.
func testWebPush() {
    let folder = pushFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let push = RemotePush(folder: folder)
    var changes = 0
    push.changed = { changes += 1 }
    let keyFile = folder.appendingPathComponent("vapid-key"), listFile = folder.appendingPathComponent("push-devices.json")
    expect(push.devices.isEmpty && pushMode(keyFile) == 0o600 && pushMode(listFile) == 0o600,
           "web push: the key and the list are the owner's only (\(String(pushMode(keyFile), radix: 8)))")
    let savedKey = try? Data(contentsOf: keyFile)
    let key = RemoteHTTP.newKey()
    var port: UInt16 = 0
    var remote: RemoteServer?
    for candidate in UInt16(47470)...UInt16(47500) {
        let s = RemoteServer(port: candidate, key: key, page: { RemotePage.html() }, push: push) { _ in .error(404, "not found") }
        if (try? s.start()) != nil { remote = s; port = candidate; break }
    }
    defer { remote?.stop() }
    expect(remote != nil, "web push: a port for the server")
    func call(_ method: String, _ path: String, key: String?, _ body: [String: Any]? = nil) -> (Int, String, [String: Any]) {
        var request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)\(path)")!)
        request.httpMethod = method
        if let key { request.setValue(key, forHTTPHeaderField: "X-Remote-Key") }
        if let body { request.httpBody = try? JSONSerialization.data(withJSONObject: body) }
        var result: (Int, String, [String: Any])?
        URLSession.shared.dataTask(with: request) { data, response, _ in
            result = ((response as? HTTPURLResponse)?.statusCode ?? 0, String(decoding: data ?? Data(), as: UTF8.self),
                      (data.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]) ?? [:])
        }.resume()
        pushPump(10, until: { result != nil })
        return result ?? (0, "", [:])
    }
    var manifest = call("GET", "/manifest.json", key: nil)
    for _ in 0..<20 where manifest.0 == 0 { manifest = call("GET", "/manifest.json", key: nil) }
    expect(manifest.0 == 200 && manifest.2["display"] as? String == "standalone" && manifest.2["start_url"] == nil && !manifest.1.contains(key),
           "web push: the manifest without the key, holding none: \(manifest.1)")
    let worker = call("GET", "/sw.js", key: nil)
    expect(worker.0 == 200 && worker.1.contains("showNotification") && worker.1.contains("notificationclick") && !worker.1.contains(key), "web push: sw.js without the key")
    let page = call("GET", "/", key: nil).1
    expect(page.contains(#"<link rel="manifest" href="/manifest.json">"#) && page.contains("/api/push/subscribe") && page.contains("pushSlot") && !page.contains(key),
           "web push: the page links the manifest and subscribes")
    expect(call("GET", "/api/push/key", key: nil).0 == 401 && call("POST", "/api/push/subscribe", key: "wrong", [:]).0 == 401, "web push: /api/push/* needs the key")
    let vapid = call("GET", "/api/push/key", key: key).2["key"] as? String ?? ""
    expect(vapid.count == 87 && vapid.hasPrefix("B"), "web push: the VAPID public key (uncompressed P-256): \(vapid)")

    let phone = P256.KeyAgreement.PrivateKey()
    let endpoint = "https://web.push.apple.com/QGuQyavXutnMH3a6CCbHQ"
    let keys: [String: Any] = ["p256dh": pushB64(phone.publicKey.x963Representation), "auth": pushB64(Data((0..<16).map { _ in UInt8.random(in: 0...255) }))]
    let subscribed = call("POST", "/api/push/subscribe", key: key, ["endpoint": endpoint, "keys": keys, "name": "iPhone 15"])
    pushPump(until: { changes > 0 })
    expect(subscribed.0 == 200 && push.devices.count == 1 && push.devices[0].name == "iPhone 15" && push.devices[0].on && changes > 0,
           "web push: a phone subscribes and the App hears it: \(subscribed.1)")
    let device = push.devices[0]
    for bad in ["http://web.push.apple.com/x", "https://192.168.1.5/x", "https://localhost/x", "https://mac.tail1234.ts.net/x"] {
        expect(call("POST", "/api/push/subscribe", key: key, ["endpoint": bad, "keys": keys]).0 == 400, "web push: refused endpoint \(bad)")
    }
    expect(call("POST", "/api/push/subscribe", key: key, ["endpoint": endpoint, "keys": keys, "name": "Mine"]).0 == 200 && push.devices.count == 1
           && push.devices[0].id == device.id && push.devices[0].created == device.created && push.devices[0].name == "Mine",
           "web push: the same endpoint again keeps its device")
    let known = call("GET", "/api/push/key?endpoint=" + endpoint.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!, key: key).2["device"] as? [String: Any]
    expect(known?["id"] as? String == device.id && known?["on"] as? Bool == true, "web push: the page learns the Mac knows it")

    push.setOn(device.id, false)
    let reopened = RemotePush(folder: folder)
    expect(reopened.devices == push.devices && reopened.devices[0].on == false && (try? Data(contentsOf: keyFile)) == savedKey, "web push: saved and read back, the same key")
    expect(call("POST", "/api/push/test", key: key, ["endpoint": endpoint]).0 == 409, "web push: no test alert to a device that is off")
    expect(call("POST", "/api/push/unsubscribe", key: key, ["endpoint": endpoint]).2["removed"] as? Bool == true && push.devices.isEmpty,
           "web push: the page unsubscribes")
    _ = call("POST", "/api/push/subscribe", key: key, ["endpoint": endpoint, "keys": keys])
    _ = call("POST", "/api/push/subscribe", key: key, ["endpoint": endpoint + "2", "keys": keys])
    push.remove(device.id)
    expect(push.devices.count == 1 && push.devices[0].name == "iPhone", "web push: remove one (a nameless phone is \"iPhone\")")
    push.removeAll()
    expect(push.devices.isEmpty && RemotePush(folder: folder).devices.isEmpty, "web push: remove all, saved")
}
#endif
