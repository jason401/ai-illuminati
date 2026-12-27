import Foundation

// Eye of Providence's intent reader: a said or typed request becomes clauses ("사파리 열고 애플 닷컴 들어가 줘" → open
// Safari, then apple.com) and each clause one intent. Rules handle what they surely understand (open, address, search,
// type, keys, scroll, named click, stop); everything else is `.model` for the vision model. It tolerates spacing, polite
// endings (줘, 봐, 요, 주세요, 좀, 한번), negation to the clause's end ("열지 마" does nothing; "메일 말고 사파리" is
// Safari) and quotes ("…라고 써" is never split). Pure: tested with a fixed 120-sentence table in mode2 testEyeIntent.
public enum EyeIntent: Equatable {
    case open(String)               // an app, as said; AIEye's app index (EyeApps) resolves it
    case switchTo(String)
    case closeWindow
    case quit(String?)              // nil: the front app
    case url(String)                // https://…
    case search(String)
    case siteSearch(String, site: String) // F4: "유튜브에서 고양이 영상 찾아줘": that site's own search
    case toggle(String, on: Bool)   // F3: a switch of the Mac ("wifi"), not a window's
    case again                      // F3: "한 번 더": the last rule request, within a minute
    case answer(String)
    case newTab, back, forward, reload
    case type(String)
    case key(String)                // MacControl's names: "return", "cmd+c"
    case scroll(up: Bool, edge: Bool)
    case click(String)              // a visible label, lowercased
    case locate(String)             // "where is …": point, never press
    case ask(String)                // a question about the screen
    case clear                      // remove what Eye drew
    case styleOverlay(String)       // W5: change overlay text/background color by voice
    case stop
    case declined(String)           // negated: nothing to do
    case model(String)              // for the vision model

    /// A short code for tests and the timing log: "open:safari", "url:https://apple.com".
    public var code: String {
        switch self {
        case .open(let s): return "open:" + s.lowercased()
        case .switchTo(let s): return "switch:" + s.lowercased()
        case .closeWindow: return "close"
        case .quit(let s): return "quit" + (s.map { ":" + $0.lowercased() } ?? "")
        case .url(let s): return "url:" + s
        case .search(let s): return "search:" + s
        case .siteSearch(let s, let site): return "search:" + s + "@" + site
        case .toggle(let name, let on): return "switch:" + name + (on ? ":on" : ":off")
        case .again: return "again"
        case .answer(let s): return "answer:" + s
        case .newTab: return "newtab"
        case .back: return "back"
        case .forward: return "forward"
        case .reload: return "reload"
        case .type(let s): return "type:" + s
        case .key(let s): return "key:" + s
        case .scroll(let up, let edge): return "scroll:" + (edge ? (up ? "top" : "bottom") : (up ? "up" : "down"))
        case .click(let s): return "click:" + s
        case .locate(let s): return "locate:" + s
        case .ask: return "ask"
        case .clear: return "clear"
        case .styleOverlay(let s): return "style:" + s
        case .stop: return "stop"
        case .declined: return "declined"
        case .model: return "model"
        }
    }

    /// Rules can do it without looking at the screen.
    public var byRule: Bool {
        switch self {
        case .locate, .ask, .model, .click: return false
        default: return true
        }
    }
}

public enum EyeIntents {
    /// The request's clauses, each with its intent, in order. `isApp`: whether a said name is an installed app (an
    /// "open" of anything else is for the model). From the first clause only the model can do, the model gets the rest of
    /// the request as one goal: a later rule clause may depend on what it does. A negation covers only its sentence
    /// ("다른 앱은 열지 마. 다크 모드를 켜"); it does nothing itself but is a limit the rules cannot check, so what follows
    /// it goes to the model with the limit in its goal.
    public static func parse(_ text: String, isApp: (String) -> Bool) -> [(text: String, intent: EyeIntent)] {
        if let pair = EyeKeymap.apps(text, isApp: isApp) { return pair.map { ($0, .open($0)) } }
        var clauses = split(text)
        if clauses.count == 2, clauses[1].hasPrefix("아니 "), case .open = intent(clauses[0]),
           case .open(let app) = intent(String(clauses[1].dropFirst(3))), isApp(app) {
            clauses = [String(clauses[1].dropFirst(3))]
        }
        clauses = clauses.flatMap { clause -> [String] in
            guard case .declined = intent(clause) else { return [clause] }
            return sentences(clause)
        }
        var out: [(text: String, intent: EyeIntent)] = []
        var limits: [String] = []
        for (i, clause) in clauses.enumerated() {
            var found = intent(clause)
            if !limits.isEmpty, found.code != "declined" { found = .model(clause) }
            if case .answer = found, clauses.count > 1 { found = .model(clause) }
            if case .key("cmd+option+l") = found { out.append(("Finder", .open("Finder"))) }
            switch found {
            case .open(let name), .switchTo(let name), .quit(.some(let name)): if !isApp(name) { found = .model(clause) }
            case .declined: if clauses.count > 1 { limits.append(clause); continue }
            default: break
            }
            if case .model = found {
                out.append((clause, .model((limits + clauses[i...]).joined(separator: " "))))
                break
            }
            out.append((clause, found))
        }
        if out.isEmpty, !limits.isEmpty { return [(text, .declined(text))] }
        return out
    }

    // MARK: Clauses

    // A clause ends at a connector word or a verb in its connecting form; the verb then takes its plain form so the
    // clause reads alone ("열고" → "열어").
    static let connectors: Set<String> = ["그리고", "그다음", "그다음에", "다음에", "그리고나서", "그러고", "그런다음", "then", "andthen", "and", "after", "afterthat"]
    static let joined: [String: String] = [
        "열고": "열어", "켜고": "켜", "띄우고": "띄워", "들어가고": "들어가", "가고": "가", "검색하고": "검색해", "찾고": "찾아서",
        "누르고": "눌러", "클릭하고": "클릭해", "쓰고": "써", "입력하고": "입력해", "치고": "쳐", "닫고": "닫아", "내리고": "내려",
        "올리고": "올려", "선택하고": "선택해", "복사하고": "복사해", "붙여넣고": "붙여넣어", "저장하고": "저장해", "실행하고": "실행해",
        "열어서": "열어", "켜서": "켜", "띄워서": "띄워", "들어가서": "들어가", "가서": "가", "검색해서": "검색해", "찾아서": "찾아서",
        "눌러서": "눌러", "클릭해서": "클릭해", "선택해서": "선택해", "복사해서": "복사해", "실행해서": "실행해", "이동해서": "이동해",
        "이동하고": "이동해", "접속해서": "접속해", "접속하고": "접속해",
    ]

    /// A clause's sentences: a word ending in . ? ! ends one, unless the word has a dot inside (apple.com., U.S.).
    static func sentences(_ clause: String) -> [String] {
        var out: [String] = [], current: [String] = []
        for word in clause.split(separator: " ").map(String.init) {
            current.append(word)
            if word.count > 1, let last = word.last, ".?!".contains(last), !word.dropLast().contains(".") {
                out.append(current.joined(separator: " ")); current = []
            }
        }
        if !current.isEmpty { out.append(current.joined(separator: " ")) }
        return out.isEmpty ? [clause] : out
    }

    public static func split(_ text: String) -> [String] {
        var clauses: [String] = [], current: [String] = []
        var quoted = false
        func close() {
            let clause = current.joined(separator: " ").trimmingCharacters(in: .whitespaces)
            if !clause.isEmpty { clauses.append(clause) }
            current = []
        }
        let cleaned = text.replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: ",", with: " , ")
        for raw in cleaned.split(separator: " ", omittingEmptySubsequences: true).map(String.init) {
            let quotes = raw.filter { "\"“”'‘’「」".contains($0) }.count
            if quoted { current.append(raw); if quotes % 2 == 1 { quoted = false }; continue }
            if quotes % 2 == 1 { quoted = true; current.append(raw); continue }
            let word = raw.lowercased().trimmingCharacters(in: .punctuationCharacters)
            if raw == "," { close(); continue }
            if connectors.contains(word) { close(); continue }
            if let plain = joined[word], !current.isEmpty { current.append(plain); close(); continue }
            current.append(raw)
        }
        close()
        // "then" glued: "그다음에" said apart: "그 다음에" leaves "그" alone.
        return clauses.filter { !["그", "and", "그리고"].contains($0.lowercased()) }
    }

    // MARK: One clause

    static let endings = ["주실래요", "주세요", "줄래", "줘봐", "해봐", "줘요", "봐요", "줘", "봐", "요", "좀", "한번", "please", "pls"]
    /// The clause without spaces, case, end marks and polite endings: "사파리 좀 열어 주세요." → "사파리열어".
    public static func compact(_ text: String) -> String {
        var s = text.lowercased().filter { !$0.isWhitespace && !".!?~。".contains($0) }
        for word in ["좀", "한번", "please"] { s = s.replacingOccurrences(of: word, with: "") }
        var changed = true
        while changed {
            changed = false
            for e in endings where s.hasSuffix(e) && s.count > e.count + 1 {
                // keep the verb's own last syllable: "열어줘" → "열어", "해봐" → "해"
                s.removeLast(e.count)
                if e == "해봐" { s += "해" }
                changed = true
                break
            }
        }
        return s
    }

    static let stopWords: Set<String> = ["멈춰", "그만", "그만해", "정지", "스톱", "stop", "stopit", "멈춰라", "중지", "중지해", "취소", "취소해", "cancel"]
    static let clearWords: Set<String> = ["지워", "다지워", "전부지워", "표시지워", "그림지워", "메모지워", "clear", "clearall", "지워버려"]
    static let openVerbs = ["열어", "열기", "켜", "띄워", "실행해", "실행시켜", "실행", "시작해", "시작", "열어봐"]
    static let quitVerbs = ["꺼", "종료해", "종료", "끝내", "닫아"]
    static let goVerbs = ["들어가", "가", "접속해", "이동해", "열어", "띄워", "켜", "가줘"]
    static let searchVerbs = ["검색해", "검색", "찾아와", "찾아", "찾아봐", "구글링해", "알아봐"]
    static let clickVerbs = ["눌러", "클릭해", "클릭", "선택해", "선택", "탭해", "골라", "눌러봐"]
    static let typeVerbs = ["써", "입력해", "입력", "쳐", "타이핑해", "적어"]
    static let questionMarks = ["뭐야", "뭐지", "뭐에대한", "무슨내용", "요약해", "읽어", "알려", "몇개", "몇시", "얼마야", "어때", "what", "summarize", "readit", "readthis", "tellme", "howmany", "why"]

    public static func intent(_ clause: String) -> EyeIntent {
        let original = clause.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = original.lowercased()
        let c = compact(original)
        if stopWords.contains(c) { return .stop }
        if clearWords.contains(c) { return .clear }

        // W5: "그거 눌러" / "저거 눌러" / "click that" acts on the last pointed guidance target.
        if ["그거눌러", "저거눌러", "그거클릭", "그거클릭해", "방금가리킨거눌러", "clickthat", "pressthat", "tapthat"].contains(c) {
            return .click("__pointed__")
        }
        // W5: overlay color changes ("메모 배경 노랗게", "오버레이 글자 색 검정으로").
        if (c.contains("메모배경") || c.contains("오버레이") || c.contains("표시색") || c.contains("글자색") || lower.contains("overlay color"))
            && ["노랑", "노랗", "노란", "파랑", "파랗", "파란", "초록", "녹색", "빨강", "빨갛", "빨간", "주황", "보라", "하양", "흰", "검정", "검은",
                "yellow", "blue", "green", "red", "orange", "purple", "white", "black"].contains(where: { c.contains($0) }) {
            return .styleOverlay(original)
        }

        // Quoted text to type is read before anything else: its words never count as commands.
        if let text = typed(original) { return .type(text) }

        // Negation to the clause's end.
        if let range = original.range(of: "말고") {
            let rest = String(original[range.upperBound...]).trimmingCharacters(in: .whitespaces)
            return rest.isEmpty ? .declined(original) : intent(rest)
        }
        if ["지마", "지말아", "지않아도", "안해도", "하지마", "don't", "dont", "donot", "never"].contains(where: { c.contains($0) })
            || lower.hasPrefix("no ") || c.hasPrefix("안열") || c.hasPrefix("안켜") { return .declined(original) }

        if let entry = EyeKeymap.lookup(c) { return .key(entry.key) }
        if let toggle = toggle(c, lower: lower) { return toggle }
        if ["더", "더해", "다시해", "또", "또해", "again", "onceagain", "oncemore", "doitagain"].contains(c) { return .again }
        if let answer = EyeKeymap.answer(original) { return .answer(answer) }
        // Where something is, and questions: guidance and answers, never a press.
        for tail in ["어디있어", "어딨어", "어디야", "어디에있어", "어디있지", "어디지", "어디", "보여"] where c.hasSuffix(tail) && c.count > tail.count {
            return .locate(label(String(c.dropLast(tail.count))))
        }
        for lead in ["where is ", "where's ", "show me ", "where are "] where lower.hasPrefix(lead) {
            return .locate(label(String(lower.dropFirst(lead.count)).trimmingCharacters(in: .punctuationCharacters)))
        }
        if questionMarks.contains(where: { c.contains($0) }) { return .ask(original) }

        // Browser moves.
        if ["새탭", "새탭열어", "새탭만들어", "newtab", "opennewtab", "openanewtab"].contains(c) { return .newTab }
        if ["뒤로", "뒤로가", "이전페이지", "이전페이지로", "back", "goback"].contains(c) { return .back }
        if ["앞으로", "앞으로가", "다음페이지", "forward", "goforward"].contains(c) { return .forward }
        if ["새로고침", "새로고침해", "리프레시", "refresh", "reload", "다시불러와"].contains(c) { return .reload }
        if ["창닫아", "탭닫아", "이창닫아", "이탭닫아", "닫아", "closewindow", "closetab", "closethis", "close"].contains(c) { return .closeWindow }

        // Keys.
        if let key = keys[c] { return .key(key) }

        // Scrolling.
        if ["맨위로", "맨위로가", "맨위", "꼭대기로", "top", "scrolltotop", "gototop"].contains(c) { return .scroll(up: true, edge: true) }
        if ["맨아래로", "맨아래로가", "맨아래", "맨밑으로", "bottom", "scrolltobottom", "gotobottom"].contains(c) { return .scroll(up: false, edge: true) }
        if ["내려", "아래로", "아래로내려", "아래로스크롤", "아래로스크롤해", "스크롤내려", "스크롤다운", "페이지다운", "scrolldown", "down"].contains(c) { return .scroll(up: false, edge: false) }
        if ["올려", "위로", "위로올려", "위로스크롤", "위로스크롤해", "스크롤올려", "스크롤업", "페이지업", "scrollup", "up"].contains(c) { return .scroll(up: true, edge: false) }

        // An address: "apple.com", "애플 닷컴", "go to github.com".
        if let address = address(original) {
            return .url(address)
        }

        // Search: "날씨 검색해", "search for cats", "애플 찾아와".
        if let what = searchWords(original) {
            if what.lowercased().hasSuffix("버튼") { return .locate(label(what)) }
            return site(what) ?? .search(what)
        }
        for verb in searchVerbs where c.hasSuffix(verb) && c.count > verb.count {
            let what = stripParticle(stripTail(original, words: searchVerbs), ["를", "을", "에서", "로", "으로"])
            if what.lowercased().hasSuffix("버튼") { return .locate(label(what)) }
            return what.isEmpty ? .model(original) : site(what) ?? .search(what)
        }
        for lead in ["search for ", "search ", "google ", "look up "] where lower.hasPrefix(lead) {
            let what = String(original.dropFirst(lead.count)).trimmingCharacters(in: .whitespaces)
            return what.isEmpty ? .model(original) : site(what) ?? .search(what)
        }

        // Quit or close an app: "사파리 꺼", "quit Safari".
        for verb in quitVerbs where c.hasSuffix(verb) && c.count > verb.count {
            let app = stripParticle(stripTail(original, words: quitVerbs), ["를", "을", "앱"])
            return app.isEmpty ? .quit(nil) : .quit(app)
        }
        if lower.hasPrefix("quit ") { return .quit(String(original.dropFirst(5)).trimmingCharacters(in: .whitespaces)) }

        // Switching: "크롬으로 가", "switch to Chrome".
        for verb in ["로가", "로전환해", "로바꿔", "로전환", "로넘어가", "로이동해", "로가자"] where c.hasSuffix(verb) && c.count > verb.count {
            var app = String(c.dropLast(verb.count))
            if app.hasSuffix("으") { app.removeLast() }
            return .switchTo(name(app, from: original))
        }
        for lead in ["switch to ", "go to ", "move to "] where lower.hasPrefix(lead) {
            return .switchTo(String(original.dropFirst(lead.count)).trimmingCharacters(in: .whitespaces))
        }

        // Opening an app: "사파리 열어", "텍스트 편집 띄워", "open Safari".
        for verb in openVerbs.sorted(by: { $0.count > $1.count }) where c.hasSuffix(verb) && c.count > verb.count {
            let app = stripParticle(stripTail(original, words: openVerbs + ["열어봐"]), ["를", "을", "앱", "좀"])
            if !app.isEmpty { return .open(app) }
        }
        for lead in ["open ", "launch ", "start "] where lower.hasPrefix(lead) {
            let app = String(original.dropFirst(lead.count)).trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
            if !app.isEmpty, !app.contains(" ") || app.split(separator: " ").count <= 3 { return .open(app) }
        }

        // A named click: "저장 버튼 눌러", "click Send".
        if let what = clickLabel(original) { return .click(what) }
        for verb in clickVerbs where c.hasSuffix(verb) && c.count > verb.count {
            let what = stripParticle(stripTail(original, words: clickVerbs), ["를", "을"])
            return what.isEmpty ? .model(original) : .click(label(what))
        }
        for lead in ["click ", "press ", "tap ", "select "] where lower.hasPrefix(lead) {
            return .click(label(String(lower.dropFirst(lead.count))))
        }
        // A question mark only when no command matched ("사파리 띄워 줄래?" opens it).
        return original.hasSuffix("?") ? .ask(original) : .model(original)
    }

    /// F3: the Mac's own switches the rules turn without a window; others ("블루투스 꺼") the model finds on screen,
    /// where pressing a switch first reads its state (MacControl.checkSwitch).
    static let switches: [String: String] = ["와이파이": "wifi", "wifi": "wifi", "wi-fi": "wifi", "무선랜": "wifi"]
    static func toggle(_ c: String, lower: String) -> EyeIntent? {
        for (verb, on) in [("켜", true), ("꺼", false), ("켜기", true), ("끄기", false), ("on", true), ("off", false)] where c.hasSuffix(verb) {
            var name = String(c.dropLast(verb.count))
            if name.hasPrefix("turn") { name.removeFirst(4) }
            for particle in ["를", "을", "좀"] where name.hasSuffix(particle) { name.removeLast(particle.count) }
            if let key = switches[name] { return .toggle(key, on: on) }
        }
        for (lead, on) in [("turn on ", true), ("turn off ", false), ("enable ", true), ("disable ", false)] where lower.hasPrefix(lead) {
            if let key = switches[String(lower.dropFirst(lead.count)).trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))] {
                return .toggle(key, on: on)
            }
        }
        return nil
    }
    /// F4: a search on a named site ("유튜브에서 고양이 영상", "cats on youtube"): that site's search page.
    static let sites: [String: String] = ["유튜브": "youtube", "youtube": "youtube", "네이버": "naver", "naver": "naver",
                                          "위키백과": "wikipedia", "위키피디아": "wikipedia", "wikipedia": "wikipedia",
                                          "아마존": "amazon", "amazon": "amazon", "깃허브": "github", "github": "github"]
    static func site(_ what: String) -> EyeIntent? {
        let words = what.split(separator: " ").map(String.init)
        guard words.count >= 2 else { return nil }
        for suffix in ["에서", "에"] where words[0].hasSuffix(suffix) {
            if let site = sites[String(words[0].dropLast(suffix.count)).lowercased()] {
                return .siteSearch(words.dropFirst().joined(separator: " "), site: site)
            }
        }
        if words.count >= 3, ["on", "in"].contains(words[words.count - 2].lowercased()), let site = sites[words[words.count - 1].lowercased()] {
            return .siteSearch(words.dropLast(2).joined(separator: " "), site: site)
        }
        return nil
    }
    /// The search page of a site for `what`.
    static func searchURL(_ what: String, site: String) -> String? {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&+=?#")
        guard let q = what.addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
        switch site {
        case "youtube": return "https://www.youtube.com/results?search_query=" + q
        case "naver": return "https://search.naver.com/search.naver?query=" + q
        case "wikipedia": return "https://\(what.unicodeScalars.contains { $0.value >= 0xAC00 && $0.value <= 0xD7A3 } ? "ko" : "en").wikipedia.org/w/index.php?search=" + q
        case "amazon": return "https://www.amazon.com/s?k=" + q
        case "github": return "https://github.com/search?q=" + q
        default: return nil
        }
    }

    static let keys: [String: String] = [
        "볼륨낮춰": "volume-down", "볼륨내려": "volume-down", "소리줄여": "volume-down", "소리낮춰": "volume-down", "소리작게": "volume-down",
        "volumedown": "volume-down", "turndownthevolume": "volume-down", "turnthevolumedown": "volume-down",
        "볼륨올려": "volume-up", "볼륨높여": "volume-up", "소리키워": "volume-up", "소리올려": "volume-up", "소리크게": "volume-up",
        "volumeup": "volume-up", "turnupthevolume": "volume-up", "turnthevolumeup": "volume-up",
        "음소거": "mute", "음소거해": "mute", "소리꺼": "mute", "mute": "mute",
        "엔터": "return", "엔터쳐": "return", "엔터눌러": "return", "리턴": "return", "리턴눌러": "return", "enter": "return", "pressenter": "return",
        "return": "return", "pressreturn": "return",
        "탭키": "tab", "탭키눌러": "tab", "presstab": "tab", "tabkey": "tab",
        "esc": "escape", "esc눌러": "escape", "이에스씨": "escape", "escape": "escape", "pressescape": "escape", "이스케이프": "escape",
        "스페이스": "space", "스페이스바": "space", "스페이스눌러": "space", "pressspace": "space",
        "복사": "cmd+c", "복사해": "cmd+c", "copy": "cmd+c", "copythis": "cmd+c",
        "붙여넣기": "cmd+v", "붙여넣어": "cmd+v", "붙여넣기해": "cmd+v", "paste": "cmd+v", "pasteit": "cmd+v",
        "잘라내기": "cmd+x", "잘라내": "cmd+x", "잘라": "cmd+x", "cut": "cmd+x",
        "실행취소": "cmd+z", "실행취소해": "cmd+z", "되돌려": "cmd+z", "되돌리기": "cmd+z", "undo": "cmd+z",
        "전체선택": "cmd+a", "전체선택해": "cmd+a", "다선택해": "cmd+a", "모두선택": "cmd+a", "모두선택해": "cmd+a", "selectall": "cmd+a",
        "저장": "cmd+s", "저장해": "cmd+s", "save": "cmd+s", "savethis": "cmd+s",
        "주소창": "cmd+l", "주소창선택": "cmd+l", "주소창클릭해": "cmd+l", "주소창으로": "cmd+l", "commandl눌러": "cmd+l",
        "찾기": "cmd+f", "찾기창": "cmd+f", "찾기열어": "cmd+f", "find": "cmd+f",
    ]

    // MARK: Pieces

    /// The label in "click the Refresh button", "검색 버튼 눌러": lowercased, its words as said.
    public static func clickLabel(_ words: String) -> String? {
        var text = words.lowercased().trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".!")))
        if text.hasPrefix("click ") {
            text.removeFirst(6)
            if text.hasPrefix("the ") { text.removeFirst(4) }
            if text.hasSuffix(" in the popup") { text.removeLast(" in the popup".count) }
            if text.hasSuffix(" button") { text.removeLast(7) }
        } else if let suffix = [" 클릭해줘", " 클릭해", " 눌러줘", " 눌러", " 클릭"].first(where: { text.hasSuffix($0) }) {
            text.removeLast(suffix.count)
            text = stripParticle(text, ["를", "을"])
            if text.hasSuffix(" 버튼") { text.removeLast(3) }
        } else { return nil }
        text = text.trimmingCharacters(in: .whitespaces)
        return text.isEmpty ? nil : text
    }

    /// The text in `"…"라고 써`, `type …`, `'…' 입력해`; nil when the clause types nothing.
    static func typed(_ s: String) -> String? {
        let trimmed = s.trimmingCharacters(in: .whitespaces)
        let lower = trimmed.lowercased()
        for lead in ["type ", "write ", "enter text "] where lower.hasPrefix(lead) {
            let text = unquote(String(trimmed.dropFirst(lead.count)))
            return valid(text)
        }
        let opens: [Character] = ["\"", "“", "'", "‘", "「"], closes: [Character] = ["\"", "”", "'", "’", "」"]
        if let first = trimmed.firstIndex(where: { opens.contains($0) }),
           let last = trimmed.lastIndex(where: { closes.contains($0) }), first < last {
            let inside = String(trimmed[trimmed.index(after: first)..<last])
            let after = compact(String(trimmed[trimmed.index(after: last)...]))
            if typeVerbs.contains(where: { after.hasSuffix($0) }) { return valid(inside) }
        }
        for tail in ["이라고써", "라고써", "이라고입력해", "라고입력해", "이라고쳐", "라고쳐", "이라고적어", "라고적어", "이라고입력", "라고입력"] {
            let c = compact(trimmed)
            guard c.hasSuffix(tail) else { continue }
            // Cut the spoken words at "라고"/"이라고", keeping the text's own spacing.
            if let r = trimmed.range(of: tail.hasPrefix("이") ? "이라고" : "라고", options: .backwards) {
                return valid(String(trimmed[..<r.lowerBound]).trimmingCharacters(in: .whitespaces))
            }
        }
        return nil
    }
    static func unquote(_ s: String) -> String {
        s.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "\"“”'‘’「」"))
    }
    static func valid(_ text: String) -> String? {
        text.isEmpty || text.count > 200 || text.rangeOfCharacter(from: .controlCharacters.union(.newlines)) != nil ? nil : text
    }

    static let siteWords = ["애플": "apple", "구글": "google", "네이버": "naver", "유튜브": "youtube", "아마존": "amazon", "깃허브": "github",
                            "넷플릭스": "netflix", "다음": "daum", "위키피디아": "wikipedia", "카카오": "kakao", "쿠팡": "coupang", "트위터": "twitter",
                            "페이스북": "facebook", "인스타그램": "instagram", "레딧": "reddit", "링크드인": "linkedin", "오픈에이아이": "openai"]
    static let tlds = ["닷컴": ".com", "닷넷": ".net", "닷오알지": ".org", "닷케이알": ".kr", "닷코닷케이알": ".co.kr", "닷아이오": ".io", "닷에이아이": ".ai"]

    /// An http(s) address said or written in the clause, else nil.
    static func address(_ s: String) -> String? {
        let pattern = #"(?i)\b((https?://)?([a-z0-9-]+\.)+(com|net|org|io|ai|app|dev|edu|gov|kr|co\.kr|jp|uk|de|me|tv|so)(/[^\s]*)?)"#
        if let r = s.range(of: pattern, options: .regularExpression) {
            let found = String(s[r]).trimmingCharacters(in: .punctuationCharacters.subtracting(CharacterSet(charactersIn: "/")))
            return found.lowercased().hasPrefix("http") ? found : "https://" + found.lowercased()
        }
        let c = s.lowercased().filter { !$0.isWhitespace }
        for (word, tld) in tlds.sorted(by: { $0.key.count > $1.key.count }) {
            guard let r = c.range(of: word) else { continue }
            var head = String(c[..<r.lowerBound])
            for v in ["주소로", "사이트", "웹사이트", "에서"] where head.hasSuffix(v) { head.removeLast(v.count) }
            // the site's name: the last word before the ending, in Latin letters or a known Korean name
            if let known = siteWords.sorted(by: { $0.key.count > $1.key.count }).first(where: { head.hasSuffix($0.key) }) {
                return "https://" + known.value + tld
            }
            let latin = String(head.reversed().prefix { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }.reversed())
            if !latin.isEmpty { return "https://" + latin + tld }
        }
        return nil
    }

    // The spoken command after the search words, however it is spaced or glued: "(좀/한 번) 검색(을) (좀) 해/해봐/해 줘/해주세요/하기".
    static let searchTail = #"(?:\s*(?:좀|한\s*번))*\s*검색\s*(?:을|를)?\s*(?:좀|한\s*번)?\s*(?:해\s*(?:주실래요|주세요|줄래|줘요|줘봐|줘|봐요|봐|요)?|하기|하자|해라)?\s*(?:좀)?$"#
    /// The words to search for when the clause ends in "검색…": "오늘 뉴스 검색 좀 해봐" → "오늘 뉴스". The last "검색" is
    /// the command, so a query that names 검색 itself keeps it ("검색 기록 검색해" → "검색 기록"); words inside the query
    /// stay as said ("\"나 좀 봐\" 검색해" → 나 좀 봐). nil otherwise.
    static func searchWords(_ s: String) -> String? {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".!?~")))
        guard let r = t.range(of: searchTail, options: .regularExpression), r.lowerBound > t.startIndex else { return nil }
        let what = unquote(stripParticle(String(t[..<r.lowerBound]), ["를", "을", "에서", "로", "으로"]))
        return what.isEmpty ? nil : what
    }

    static func stripTail(_ s: String, words: [String]) -> String {
        var t = s.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".!?~")))
        let polite = ["주실래요", "주세요", "줄래", "줘봐", "줘요", "줘", "봐요", "봐", "요"]
        func dropEnd(_ list: [String]) -> Bool {
            for w in list.sorted(by: { $0.count > $1.count }) {
                let squeezed = t.filter { !$0.isWhitespace }
                guard squeezed.lowercased().hasSuffix(w) else { continue }
                // remove w's characters from the end, skipping spaces
                var left = w.count
                while left > 0, let last = t.last {
                    t.removeLast()
                    if !last.isWhitespace { left -= 1 }
                }
                t = t.trimmingCharacters(in: .whitespaces)
                return true
            }
            return false
        }
        while dropEnd(polite + ["좀", "한번"]) {}
        _ = dropEnd(words)
        while dropEnd(["좀", "한번"]) {}
        return t
    }
    static func stripParticle(_ s: String, _ particles: [String]) -> String {
        var t = s.trimmingCharacters(in: .whitespaces)
        var changed = true
        while changed {
            changed = false
            for p in particles.sorted(by: { $0.count > $1.count }) where t.hasSuffix(p) && t.count > p.count {
                t.removeLast(p.count)
                t = t.trimmingCharacters(in: .whitespaces)
                changed = true
            }
        }
        return t
    }
    /// A label to look for on screen: lowercased, "버튼"/"button" and particles dropped.
    static func label(_ s: String) -> String {
        var t = stripParticle(s.lowercased(), ["를", "을", "는", "은", "이", "가"])
        for w in [" 버튼", "버튼", " button", " 아이콘", "아이콘"] where t.hasSuffix(w) { t.removeLast(w.count) }
        for w in ["the "] where t.hasPrefix(w) { t.removeFirst(w.count) }
        return t.trimmingCharacters(in: .whitespaces)
    }
    /// The said app name with its own spacing back, when the compact form came from it.
    static func name(_ compact: String, from original: String) -> String {
        var kept = "", left = compact.count
        for ch in original where left > 0 {
            kept.append(ch)
            if !ch.isWhitespace { left -= 1 }
        }
        return kept.trimmingCharacters(in: .whitespaces)
    }
}
