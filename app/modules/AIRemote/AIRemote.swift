import Foundation
import CryptoKit
import ImageIO
import Network
import Security
import AILocalization

// AIRemote: the small web server the iPhone page talks to. It listens on 127.0.0.1 only; `tailscale serve` brings
// https://<mac>.ts.net/ to it, so only the user's tailnet reaches it. It knows no chat: the App answers each request.
// Every /api/ call needs the key from the QR (header or `k`), because any program on this Mac, the AI CLIs included,
// can reach 127.0.0.1 and must not send messages or allow its own approvals.

public struct RemoteRequest {
    public var method: String
    public var path: String                 // without the query, percent-decoded
    public var query: [String: String]
    public var headers: [String: String]    // lowercased names
    public var body: Data
    public init(method: String, path: String, query: [String: String] = [:], headers: [String: String] = [:], body: Data = Data()) {
        self.method = method; self.path = path; self.query = query; self.headers = headers; self.body = body
    }
    public var json: [String: Any]? { (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] }
}

public struct RemoteResponse {
    public var status: Int
    public var type: String
    public var body: Data
    var etag: String?
    var cache: String?      // nil: no-store (the chat JSON changes every poll)
    public init(status: Int = 200, type: String, body: Data) { self.status = status; self.type = type; self.body = body }
    // Sorted keys: the same content is the same bytes, so the polling page sees no change (and does not redraw) when
    // nothing changed. Unsorted, a Swift dictionary's key order differed between answers.
    public static func json(_ object: Any, status: Int = 200) -> RemoteResponse {
        RemoteResponse(status: status, type: "application/json; charset=utf-8",
                       body: (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data("{}".utf8))
    }
    public static func error(_ status: Int, _ message: String) -> RemoteResponse { json(["error": message], status: status) }

    var bytes: Data {
        let reason = [200: "OK", 304: "Not Modified", 400: "Bad Request", 401: "Unauthorized", 403: "Forbidden", 404: "Not Found", 409: "Conflict",
                      413: "Payload Too Large", 429: "Too Many Requests"][status] ?? "Error"
        var head = "HTTP/1.1 \(status) \(reason)\r\nContent-Type: \(type)\r\n" + (status == 304 ? "" : "Content-Length: \(body.count)\r\n")   // a 304 has no body
        if let etag { head += "ETag: \(etag)\r\n" }
        head += "Cache-Control: \(cache ?? "no-store")\r\nX-Content-Type-Options: nosniff\r\nConnection: close\r\n\r\n"
        return Data(head.utf8) + body
    }
}

public enum RemoteHTTP {
    public static let maxBody = 48 << 20     // a few phone photos as base64

    public enum Parsed { case more, bad(Int), done(RemoteRequest) }

    // One HTTP/1.1 request from the bytes read so far: `.more` until the head and Content-Length bytes are in.
    public static func parse(_ data: Data) -> Parsed {
        guard let end = data.range(of: Data("\r\n\r\n".utf8)) else { return data.count > 64 << 10 ? .bad(400) : .more }
        guard let head = String(data: data[data.startIndex..<end.lowerBound], encoding: .utf8) else { return .bad(400) }
        var lines = head.components(separatedBy: "\r\n")
        let first = lines.removeFirst().split(separator: " ")
        guard first.count == 3, first[2].hasPrefix("HTTP/1.") else { return .bad(400) }
        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { return .bad(400) }
            headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        if headers["transfer-encoding"] != nil { return .bad(400) }
        let length = Int(headers["content-length"] ?? "0") ?? -1
        guard length >= 0 else { return .bad(400) }
        guard length <= maxBody else { return .bad(413) }
        let bodyStart = end.upperBound
        guard data.count - (bodyStart - data.startIndex) >= length else { return .more }
        let target = String(first[1])
        let parts = target.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        var query: [String: String] = [:]
        if parts.count == 2 {
            for item in URLComponents(string: "?" + parts[1])?.queryItems ?? [] { query[item.name] = item.value ?? "" }
        }
        let path = String(parts[0]).removingPercentEncoding ?? String(parts[0])
        return .done(RemoteRequest(method: String(first[0]), path: path, query: query, headers: headers,
                                   body: data.subdata(in: bodyStart..<(bodyStart + length))))
    }

    // The QR's key, compared in constant time.
    public static func authorized(_ request: RemoteRequest, key: String) -> Bool {
        guard !key.isEmpty else { return false }
        let given = Array((request.headers["x-remote-key"] ?? request.query["k"] ?? "").utf8), want = Array(key.utf8)
        guard given.count == want.count else { return false }
        return zip(given, want).reduce(0) { $0 | ($1.0 ^ $1.1) } == 0
    }

    public static func newKey() -> String {
        var bytes = [UInt8](repeating: 0, count: 24)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return bytes.map { String(format: "%02x", $0) }.joined()
    }
}

public final class RemoteServer {
    // The App's answer for an /api/ request that passed the key check; called on the main queue.
    public typealias Handler = (RemoteRequest) -> RemoteResponse
    public let port: UInt16
    private let key: String
    private let handler: Handler
    private let page: () -> Data
    private let icon: Data?
    private let push: RemotePush?
    private var listener: NWListener?
    private let queue = DispatchQueue(label: "AIRemote.server")
    private let idle: TimeInterval, total: TimeInterval
    static let chunk = 64 << 10

    // idle: a connection where nothing moves that long is closed; total: the most any one may take.
    public init(port: UInt16, key: String, page: @escaping () -> Data, icon: Data? = nil, push: RemotePush? = nil,
                idle: TimeInterval = 60, total: TimeInterval = 15 * 60, handler: @escaping Handler) {
        self.port = port; self.key = key; self.page = page; self.icon = icon; self.push = push; self.handler = handler
        self.idle = idle; self.total = total
    }

    public var running: Bool { listener != nil }

    public func start() throws {
        guard listener == nil, let port = NWEndpoint.Port(rawValue: port) else { return }
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: port)
        params.allowLocalEndpointReuse = true
        let listener = try NWListener(using: params)
        listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
        listener.stateUpdateHandler = { [weak self] state in
            if case .failed = state { DispatchQueue.main.async { self?.stop() } }
        }
        listener.start(queue: queue)
        self.listener = listener
    }

    public func stop() { listener?.cancel(); listener = nil }

    // One phone connection, used on the server queue. A phone that stops mid-upload or mid-download must not hold it
    // forever, but a slow one that keeps moving must not be cut either (a 1 MB picture over a bad cell link takes minutes):
    // it closes after `idle` with nothing read or sent, or after `total` in all (one trickling a byte a minute).
    final class Link {
        let connection: NWConnection
        private let queue: DispatchQueue, idle: TimeInterval, deadline: DispatchTime
        private var timer: DispatchWorkItem?
        init(_ connection: NWConnection, queue: DispatchQueue, idle: TimeInterval, total: TimeInterval) {
            self.connection = connection; self.queue = queue; self.idle = idle; deadline = .now() + total
        }
        func moved() {
            timer?.cancel()
            let item = DispatchWorkItem { [weak self] in self?.close() }
            timer = item
            queue.asyncAfter(deadline: min(.now() + idle, deadline), execute: item)
        }
        func close() { timer?.cancel(); timer = nil; connection.cancel() }
    }

    private func accept(_ connection: NWConnection) {
        let link = Link(connection, queue: queue, idle: idle, total: total)
        connection.start(queue: queue)
        link.moved()
        read(link, Data())
    }

    private func read(_ link: Link, _ sofar: Data) {
        link.connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self] chunk, _, finished, error in
            guard let self else { link.close(); return }
            var data = sofar
            if let chunk, !chunk.isEmpty { data.append(chunk); link.moved() }
            switch RemoteHTTP.parse(data) {
            case .more:
                if finished || error != nil { link.close() } else { self.read(link, data) }
            case .bad(let status):
                self.send(link, RemoteResponse.error(status, "bad request").bytes, from: 0)
            case .done(let request):
                // The handler on the main queue; making a small picture (decode, re-encode) off it and off the server queue.
                DispatchQueue.main.async {
                    let response = self.respond(request)
                    DispatchQueue.global(qos: .userInitiated).async {
                        let bytes = Self.picture(request, response).bytes
                        self.queue.async { self.send(link, bytes, from: 0) }
                    }
                }
            }
        }
    }

    func respond(_ request: RemoteRequest) -> RemoteResponse {
        switch (request.method, request.path) {
        case ("GET", "/"), ("GET", "/index.html"):
            return RemoteResponse(type: "text/html; charset=utf-8", body: page())
        case ("GET", "/apple-touch-icon.png"), ("GET", "/apple-touch-icon-precomposed.png"), ("GET", "/favicon.ico"):
            return icon.map { RemoteResponse(type: "image/png", body: $0) } ?? .error(404, "no icon")
        case ("GET", "/manifest.json"), ("GET", "/sw.js"):
            // The Home Screen app and its service worker fetch these without the key; they hold none.
            return push == nil ? .error(404, "not found") : RemotePush.file(request.path) ?? .error(404, "not found")
        default:
            guard request.path.hasPrefix("/api/") else { return .error(404, "not found") }
            guard RemoteHTTP.authorized(request, key: key) else { return .error(401, L("QR을 다시 찍어 주세요.", "Scan the QR again.")) }
            if let push, request.path.hasPrefix("/api/push/") { return push.respond(request) }
            return Self.unchanged(request, handler(request))
        }
    }

    // A chat picture never changes under its link (a new or reloaded one gets a new id), so the phone may keep it and
    // not fetch it again. `?w=<px>`: the chat's small JPEG, at most w px on the long side (a 1 MB PNG becomes tens of KB
    // over a slow link); the big view asks without it for the original.
    static func picture(_ request: RemoteRequest, _ response: RemoteResponse) -> RemoteResponse {
        guard request.path.hasPrefix("/api/"), response.status == 200, response.type.hasPrefix("image/") else { return response }
        var response = response
        response.cache = "private, max-age=604800"
        if let w = request.query["w"].flatMap(Int.init), let small = shrink(response.body, side: min(max(w, 64), 4096)),
           small.count < response.body.count {
            response.type = small.starts(with: [0xFF, 0xD8]) ? "image/jpeg" : "image/png"; response.body = small
        }
        return response
    }

    static func shrink(_ data: Data, side: Int, quality: Double = 0.72) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: side] as CFDictionary) else { return nil }
        // JPEG has no transparency (see-through parts would turn black): a picture that uses it stays a smaller PNG.
        let jpeg = opaque(image)
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, (jpeg ? "public.jpeg" : "public.png") as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, jpeg ? [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary : nil)
        return CGImageDestinationFinalize(dest) ? out as Data : nil
    }

    // Many PNGs carry an alpha channel they never use, so the pixels decide, not the format.
    static func opaque(_ image: CGImage) -> Bool {
        if [.none, .noneSkipFirst, .noneSkipLast].contains(image.alphaInfo) { return true }
        let w = image.width, h = image.height
        guard let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let pixels = context.data else { return false }
        context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        let bytes = pixels.bindMemory(to: UInt8.self, capacity: w * h * 4)
        return !stride(from: 3, to: w * h * 4, by: 4).contains { bytes[$0] < 255 }
    }

    // The page polls every 1.5 s and the answer is mostly the same: a JSON answer gets its hash as ETag, and when the
    // page sends that back (If-None-Match) only an empty 304 goes over the network instead of the whole chat again.
    static func unchanged(_ request: RemoteRequest, _ response: RemoteResponse) -> RemoteResponse {
        guard request.method == "GET", response.status == 200, response.type.hasPrefix("application/json") else { return response }
        var response = response
        response.etag = "\"" + SHA256.hash(data: response.body).prefix(12).map { String(format: "%02x", $0) }.joined() + "\""
        guard request.headers["if-none-match"] == response.etag else { return response }
        response.status = 304; response.body = Data()
        return response
    }

    // In 64 KB pieces, each one handed over counting as progress for the idle clock: whole, a slow picture showed none
    // until the end. The phone (through tailscale serve) has to take a piece before the next fits in the send buffer.
    private func send(_ link: Link, _ bytes: Data, from start: Int) {
        let end = min(start + Self.chunk, bytes.count)
        link.connection.send(content: bytes.subdata(in: start..<end), completion: .contentProcessed { [weak self] error in
            guard let self, error == nil, end < bytes.count else { link.close(); return }
            link.moved()
            self.send(link, bytes, from: end)
        })
    }
}
