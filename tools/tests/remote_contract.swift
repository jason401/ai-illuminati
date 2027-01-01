import Foundation
import ImageIO
import Network
import AIRemote

// The promises of the AIRemote module, checked from outside it with only its public API (run_mode2.sh).
// Optional markers: `// contract needs: app resources`, `// contract needs: chat fixtures`.
func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
    if !condition() { fatalError("FAIL: " + message) }
}

// A request is read only once its head and Content-Length bytes are all in; the query and path are decoded.
let raw = "POST /api/chat/a%20b/send?open=1&k=xyz HTTP/1.1\r\nHost: x\r\nContent-Type: application/json\r\nContent-Length: 12\r\n\r\n{\"text\":\"h\"}"
if case .more = RemoteHTTP.parse(Data(raw.utf8).dropLast(3)) {} else { expect(false, "a cut body waits for more") }
if case .done(let r) = RemoteHTTP.parse(Data(raw.utf8)) {
    expect(r.method == "POST" && r.path == "/api/chat/a b/send" && r.query == ["open": "1", "k": "xyz"], "method, path, query")
    expect(r.headers["content-type"] == "application/json" && r.json?["text"] as? String == "h", "headers by lowercased name, JSON body")
} else { expect(false, "a whole request is read") }
if case .more = RemoteHTTP.parse(Data("GET / HTTP/1.1\r\nHost: x\r\n".utf8)) {} else { expect(false, "no blank line yet: more") }
if case .bad(400) = RemoteHTTP.parse(Data("NOPE\r\n\r\n".utf8)) {} else { expect(false, "a broken request line is refused") }
if case .bad(400) = RemoteHTTP.parse(Data("POST / HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n".utf8)) {} else { expect(false, "chunked bodies are refused") }
if case .bad(413) = RemoteHTTP.parse(Data("POST / HTTP/1.1\r\nContent-Length: \(RemoteHTTP.maxBody + 1)\r\n\r\n".utf8)) {} else { expect(false, "too big is refused before reading it") }

// The same content is the same bytes, whatever order its dictionaries were built in, so the polling page does not
// redraw (and flicker) when nothing changed.
var built: [String: Any] = [:]
built.reserveCapacity(64)
for (k, v) in [("time", "9:00"), ("text", "hi"), ("mine", true), ("key", "t1"), ("images", ["/p/1"]), ("day", "")] as [(String, Any)] { built[k] = v }
let turn: [String: Any] = ["day": "", "images": ["/p/1"], "key": "t1", "mine": true, "text": "hi", "time": "9:00"]
let one = RemoteResponse.json(["turns": [built], "title": "T", "working": false]).body
let two = RemoteResponse.json(["working": false, "title": "T", "turns": [turn]]).body
expect(one == two && RemoteResponse.json(["turns": [turn], "working": false, "title": "T"]).body == one, "the same content gives the same bytes")
expect(String(decoding: one, as: UTF8.self) == #"{"title":"T","turns":[{"day":"","images":["\/p\/1"],"key":"t1","mine":true,"text":"hi","time":"9:00"}],"working":false}"#,
       "keys are sorted at every level")

// The key: by header or `k`, the whole of it, never an empty one.
let key = RemoteHTTP.newKey()
expect(key.count == 48 && key != RemoteHTTP.newKey(), "keys are long and new each time")
expect(RemoteHTTP.authorized(RemoteRequest(method: "GET", path: "/api/x", headers: ["x-remote-key": key]), key: key), "the header key passes")
expect(RemoteHTTP.authorized(RemoteRequest(method: "GET", path: "/api/x", query: ["k": key]), key: key), "the query key passes (pictures)")
expect(!RemoteHTTP.authorized(RemoteRequest(method: "GET", path: "/api/x", query: ["k": String(key.dropLast())]), key: key), "a part of the key fails")
expect(!RemoteHTTP.authorized(RemoteRequest(method: "GET", path: "/api/x"), key: ""), "no key set lets nothing in")

// The page is one HTML document in the app's language, with the list, the chat and the message box.
let page = String(data: RemotePage.html(), encoding: .utf8) ?? ""
expect(page.hasPrefix("<!doctype html>") && page.contains("id=\"listView\"") && page.contains("id=\"send\"") && !page.contains("__STRINGS__"), "the page")
expect(page.contains("id=\"chatView\"") && page.contains("id=\"compose\"") && page.contains("id=\"q\"") && page.contains("/api/chat/new")
       && page.contains("/api/search"), "the page has the chat, new chat and search")
expect(page.contains("padding:6px 10px max(10px, calc(env(safe-area-inset-bottom) - 6px))")
       && page.contains("body.kbd footer { padding-bottom:6px; }"), "the composer reduces its bottom padding with the keyboard")
// Dropping that padding at blur moved the footer buttons between mousedown and mouseup, so taps missed them.
expect(page.contains("addEventListener('blur', () => setTimeout(updateKeyboard, 300))")
       && !page.contains("addEventListener('blur', () => document.body.classList.remove('kbd'))")
       && page.contains("$('send').addEventListener('mousedown', e => { if (!composing) e.preventDefault(); })")
       && page.contains("addEventListener('compositionstart', () => { composing = true; })")
       && page.contains("addEventListener('compositionend', () => { composing = false; })")
       && page.contains("if ($('text').value.trim() === text) $('text').value = '';"), "a footer tap is not moved by the keyboard padding")
// The assistant reads like a chat: Forget sits in each message's ⋯ menu and the board behind the header's button.
expect(page.contains("function assistantTurn(") && page.contains("class=\"amenu\"") && page.contains("id=\"boardTool\"")
       && !page.contains("<div class=\"approval\">' + meta"), "the assistant page is a chat with cards only for decisions")
expect(page.contains("function assistantWeb(") && page.contains("data-open=\"web-") && page.contains("assistantWebCounts")
       && page.contains("webResearchRunning"), "the assistant page has an expandable web chip and a research status")
// One panel [Routines | Board], opened from the button or the subtitle; routines alone keep it; switches, not buttons.
expect(page.contains("id=\"boardTabs\"") && page.contains("role=\"switch\"") && page.contains("routines.length > 0)")
       && page.contains("$('chatSub').addEventListener('click'"), "the assistant's routines and board share one panel")
// 활동: the clock button opens the record sheet; an answer's ⋯ opens its record; quiet work folds into one line.
expect(page.contains("id=\"activityTool\"") && page.contains("/api/assistant/activity") && page.contains("/api/assistant/run/")
       && page.contains("data-fold-ids") && page.contains("data-run="), "the assistant page shows what it did")
// The page sends the ETag back, the lane redraws only changed messages, and nothing pushes the chat sideways.
expect(page.contains("'If-None-Match'") && page.contains("r.status === 304") && page.contains("el._sig !== sig")
       && page.contains("#chatScroll { padding-bottom:12px; overflow-x:hidden; }") && page.contains(".achips > div > span {"), "the page polls and redraws lightly")
// Coordinator open orders & read-only blank room sheet: collapsed bar above the input, ~60vh orders sheet, and Markdown room sheet.
expect(page.contains("function ordersFrom(data)") && page.contains("function ordersSheet()") && page.contains("max-height:60vh")
       && page.contains("esc(r.tierLabel)") && page.contains("tierOptions(p.tierFloor)") && page.contains("changeTier:p.order")
       && page.contains("function openRoomSheet(") && page.contains("function loadOpenRoom(") && page.contains("'/room/'")
       && !page.contains("__ORDER_STRINGS__"), "the page includes the coordinator orders bar, orders sheet and room sheet")

// A real server on 127.0.0.1: the page and icon without a key, /api/ only with it, answers from the handler on the main queue.
var port: UInt16 = 0
var server: RemoteServer?
for candidate in UInt16(47390)...UInt16(47420) {
    let s = RemoteServer(port: candidate, key: key, page: { Data("<p>page</p>".utf8) }, icon: Data([1, 2, 3])) { request in
        expect(Thread.isMainThread, "the handler runs on the main queue")
        return .json(["path": request.path, "text": request.json?["text"] as? String ?? ""])
    }
    if (try? s.start()) != nil { server = s; port = candidate; break }
}
expect(server?.running == true, "the server starts on a free port")
var lastTag: String?, lastCache: String?
func fetch(_ path: String, key: String? = nil, body: String? = nil, tag: String? = nil) -> (Int, Data) {
    var request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)\(path)")!)
    request.cachePolicy = .reloadIgnoringLocalCacheData
    if let key { request.setValue(key, forHTTPHeaderField: "X-Remote-Key") }
    if let tag { request.setValue(tag, forHTTPHeaderField: "If-None-Match") }
    if let body { request.httpMethod = "POST"; request.httpBody = Data(body.utf8) }
    var result: (Int, Data)?
    URLSession.shared.dataTask(with: request) { data, response, _ in
        lastTag = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "ETag")
        lastCache = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Cache-Control")
        result = ((response as? HTTPURLResponse)?.statusCode ?? 0, data ?? Data())
    }.resume()
    let deadline = Date().addingTimeInterval(10)
    while result == nil && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
    return result ?? (0, Data())
}
// The listener comes up asynchronously; the first answer may take a moment.
var first = fetch("/")
for _ in 0..<20 where first.0 == 0 { first = fetch("/") }
expect(first.0 == 200 && String(data: first.1, encoding: .utf8) == "<p>page</p>", "the page needs no key")
expect(fetch("/apple-touch-icon.png").1 == Data([1, 2, 3]), "the icon")
expect(fetch("/api/chats").0 == 401 && fetch("/api/chats", key: "wrong").0 == 401, "no key or a wrong key: 401")
let answered = fetch("/api/chat/x/send", key: key, body: #"{"text":"안녕"}"#)
let json = (try? JSONSerialization.jsonObject(with: answered.1)) as? [String: String]
expect(answered.0 == 200 && json == ["path": "/api/chat/x/send", "text": "안녕"], "the handler answers with the key")
expect(fetch("/elsewhere").0 == 404, "nothing else is served")
// Polling: a JSON answer carries its ETag; sent back unchanged, only an empty 304 comes. Changed or a POST: the whole answer.
let polled = fetch("/api/chat/x", key: key), tag = lastTag
expect(polled.0 == 200 && tag?.hasPrefix("\"") == true, "a GET answer has an ETag")
let again = fetch("/api/chat/x", key: key, tag: tag)
expect(again.0 == 304 && again.1.isEmpty && lastTag == tag, "the same answer again: an empty 304")
expect(fetch("/api/chat/y", key: key, tag: tag).0 == 200, "another answer: the whole of it")
expect(fetch("/api/chat/x/send", key: key, body: "{}", tag: tag).0 == 200, "a POST is always answered")
expect(lastCache == "no-store", "JSON answers are not kept")
server?.stop()
expect(server?.running == false, "stopped")

// Pictures over a slow link (the iPhone on a bad cell connection): a picture may be kept by the phone, `?w=` gives a small
// JPEG (a picture that uses transparency stays PNG), and a connection is closed only when nothing moves, not after a fixed time.
func png(_ side: Int, clear: Bool) -> Data {
    let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: (clear ? CGImageAlphaInfo.premultipliedLast : .noneSkipLast).rawValue)!
    let bytes = context.data!.bindMemory(to: UInt8.self, capacity: side * side * 4)
    for i in 0..<(side * side * 4) { bytes[i] = UInt8.random(in: 0...255) }
    for p in 0..<(side * side) { bytes[p * 4 + 3] = clear && p < side * side / 2 ? 0 : 255; if bytes[p * 4 + 3] == 0 { bytes[p * 4] = 0; bytes[p * 4 + 1] = 0; bytes[p * 4 + 2] = 0 } }
    let out = NSMutableData(), dest = CGImageDestinationCreateWithData(out, "public.png" as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, context.makeImage()!, nil)
    _ = CGImageDestinationFinalize(dest)
    return out as Data
}
func longSide(_ data: Data) -> Int {
    let p = CGImageSourceCopyPropertiesAtIndex(CGImageSourceCreateWithData(data as CFData, nil)!, 0, nil) as? [CFString: Any] ?? [:]
    return max(p[kCGImagePropertyPixelWidth] as? Int ?? 0, p[kCGImagePropertyPixelHeight] as? Int ?? 0)
}
let photo = png(1200, clear: false), see = png(400, clear: true), blob = Data((0..<(3 << 20)).map { UInt8($0 % 251) })
server = nil
for candidate in UInt16(47421)...UInt16(47450) {
    let s = RemoteServer(port: candidate, key: key, page: { Data() }, idle: 0.6, total: 30) { request in
        switch request.path {
        case "/api/image/photo": return RemoteResponse(type: "image/png", body: photo)
        case "/api/image/clear": return RemoteResponse(type: "image/png", body: see)
        case "/api/blob": return RemoteResponse(type: "application/octet-stream", body: blob)
        default: return .error(404, "no picture")
        }
    }
    if (try? s.start()) != nil { server = s; port = candidate; break }
}
expect(server?.running == true, "the picture server starts")
var whole = fetch("/api/image/photo", key: key)
for _ in 0..<20 where whole.0 == 0 { whole = fetch("/api/image/photo", key: key) }
expect(whole.0 == 200 && whole.1 == photo && photo.count > 256 << 10, "a big picture comes whole, piece by piece")
expect(lastCache?.hasPrefix("private, max-age=") == true, "a picture may be kept by the phone: \(lastCache ?? "-")")
let small = fetch("/api/image/photo?w=300", key: key).1
expect(small.starts(with: [0xFF, 0xD8]) && longSide(small) == 300 && small.count * 4 < photo.count,
       "?w= gives a small JPEG: \(small.count) bytes, \(longSide(small)) px")
let clearSmall = fetch("/api/image/clear?w=100", key: key).1
expect(clearSmall.starts(with: [0x89, 0x50, 0x4E, 0x47]) && longSide(clearSmall) <= 400, "a see-through picture stays PNG")
expect(fetch("/api/image/none?w=100", key: key).0 == 404 && lastCache == "no-store", "a missing picture is not kept")
// A raw client: what came and how long until the server closed.
func slowRead(_ request: String?, pause: TimeInterval) -> (Data, TimeInterval) {
    let started = Date(), q = DispatchQueue(label: "contract.client")
    let client = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
    var got = Data(), done = false
    func next() {
        client.receive(minimumIncompleteLength: 1, maximumLength: 128 << 10) { chunk, _, finished, error in
            if let chunk { got.append(chunk) }
            if finished || error != nil { done = true } else { q.asyncAfter(deadline: .now() + pause) { next() } }
        }
    }
    client.stateUpdateHandler = { state in
        switch state {
        case .ready:
            if let request { client.send(content: Data(request.utf8), completion: .contentProcessed { _ in }) }
            next()
        case .failed, .cancelled: done = true
        default: break
        }
    }
    client.start(queue: q)
    let deadline = Date().addingTimeInterval(20)
    while !done && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
    client.cancel()
    return (got, Date().timeIntervalSince(started))
}
let silent = slowRead(nil, pause: 0)
expect(silent.0.isEmpty && silent.1 > 0.4 && silent.1 < 5, "a connection where nothing moves closes after idle: \(silent.1) s")
let slow = slowRead("GET /api/blob?k=\(key) HTTP/1.1\r\nHost: x\r\n\r\n", pause: 0.05)
expect(slow.0.suffix(blob.count) == blob && slow.1 > 0.6, "a download slower than idle but moving comes whole: \(slow.0.count) bytes in \(slow.1) s")
server?.stop()
print("PASS: AIRemote contract")
