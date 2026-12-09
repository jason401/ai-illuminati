import Foundation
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
// The assistant reads like a chat: Forget sits in each message's ⋯ menu and the board behind the header's button.
expect(page.contains("function assistantTurn(") && page.contains("class=\"amenu\"") && page.contains("id=\"boardTool\"")
       && !page.contains("<div class=\"approval\">' + meta"), "the assistant page is a chat with cards only for decisions")
// One panel [Routines | Board], opened from the button or the subtitle; routines alone keep it; switches, not buttons.
expect(page.contains("id=\"boardTabs\"") && page.contains("role=\"switch\"") && page.contains("routines.length > 0)")
       && page.contains("$('chatSub').addEventListener('click'"), "the assistant's routines and board share one panel")
// 활동: the clock button opens the record sheet; an answer's ⋯ opens its record; quiet work folds into one line.
expect(page.contains("id=\"activityTool\"") && page.contains("/api/assistant/activity") && page.contains("/api/assistant/run/")
       && page.contains("data-fold-ids") && page.contains("data-run="), "the assistant page shows what it did")
// The page sends the ETag back, the lane redraws only changed messages, and nothing pushes the chat sideways.
expect(page.contains("'If-None-Match'") && page.contains("r.status === 304") && page.contains("el._sig !== sig")
       && page.contains("#chatScroll { padding-bottom:12px; overflow-x:hidden; }") && page.contains(".achips > div > span {"), "the page polls and redraws lightly")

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
var lastTag: String?
func fetch(_ path: String, key: String? = nil, body: String? = nil, tag: String? = nil) -> (Int, Data) {
    var request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)\(path)")!)
    request.cachePolicy = .reloadIgnoringLocalCacheData
    if let key { request.setValue(key, forHTTPHeaderField: "X-Remote-Key") }
    if let tag { request.setValue(tag, forHTTPHeaderField: "If-None-Match") }
    if let body { request.httpMethod = "POST"; request.httpBody = Data(body.utf8) }
    var result: (Int, Data)?
    URLSession.shared.dataTask(with: request) { data, response, _ in
        lastTag = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "ETag")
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
server?.stop()
expect(server?.running == false, "stopped")
print("PASS: AIRemote contract")
