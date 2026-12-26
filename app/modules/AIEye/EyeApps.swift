import AppKit
import Foundation
import AILocalization

// Eye of Providence's installed-app index (W3, F2): scans the standard macOS app folders and running regular apps, skipping
// background helpers (LSUIElement, LSBackgroundOnly) and AI Illuminati itself. Collects English/Korean localized names
// from each bundle (InfoPlist.loctable of the system apps, InfoPlist.strings of the others) plus common spoken aliases,
// and resolves spoken names in order: exact → alias → prefix/Jamo edit distance. Two close matches return `.ambiguous`
// so Eye asks the user instead of opening the wrong app. `implied` finds the app a request means without naming it
// ("미리 알림에 우유 추가" → Reminders).
public struct EyeAppInfo: Equatable, Hashable, Sendable {
    public let bundleID: String
    public let name: String
    public let names: [String]
    public let path: String

    public init(bundleID: String, name: String, names: [String], path: String = "") {
        self.bundleID = bundleID
        self.name = name
        self.names = names
        self.path = path
    }
}

public enum EyeAppMatch: Equatable, Sendable {
    case one(EyeAppInfo)
    case ambiguous([EyeAppInfo])
    case none
}

public final class EyeApps: @unchecked Sendable {
    public static let shared = EyeApps()

    private let lock = NSLock()
    private var cached: [EyeAppInfo] = []
    private var loaded = false
    private var watching = false

    public init() {}

    public var all: [EyeAppInfo] {
        lock.lock()
        let need = !loaded
        lock.unlock()
        if need { refresh() }
        return lock.withLock { cached }
    }

    /// Re-scans installed GUI apps and subscribes to NSWorkspace launch/terminate events once.
    public func refresh() {
        let apps = Self.scanInstalled()
        lock.withLock {
            cached = apps
            loaded = true
            if !watching {
                watching = true
                let nc = NSWorkspace.shared.notificationCenter
                nc.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: nil) { [weak self] _ in
                    self?.markDirty()
                }
                nc.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: nil) { [weak self] _ in
                    self?.markDirty()
                }
            }
        }
    }

    private func markDirty() { lock.withLock { loaded = false } }

    public func match(_ said: String) -> EyeAppMatch { Self.match(said, in: all) }

    public func app(bundleID: String) -> EyeAppInfo? {
        all.first { $0.bundleID == bundleID }
    }

    public func name(for bundleID: String) -> String {
        app(bundleID: bundleID)?.name ?? bundleID
    }

    /// True if `said` unambiguously or ambiguously names an installed app (used by EyeIntents.parse so "메일 열어" stays
    /// an `.open` clause instead of falling through to `.model`).
    public func knows(_ said: String) -> Bool {
        if case .none = match(said) { return false }
        return true
    }

    /// The installed app a request implies ("미리 알림에 우유 추가" → Reminders, "find the latest email about …" → Mail),
    /// the browser being the Mac's default one; nil when it implies none or that app is not here.
    func implied(_ request: String) -> EyeAppInfo? {
        let browser = NSWorkspace.shared.urlForApplication(toOpen: URL(string: "https://example.com")!)
            .flatMap { Bundle(url: $0)?.bundleIdentifier } ?? "com.apple.Safari"
        return Self.implied(request, in: all, browser: browser)
    }

    /// Formats an ambiguous match as a numbered question ("① 미리보기 ② 미리 알림").
    public static func askChoices(_ choices: [EyeAppInfo]) -> String {
        let marks = ["①", "②", "③", "④", "⑤"]
        let list = choices.prefix(5).enumerated().map { i, app in "\(marks[i]) \(app.name)" }.joined(separator: " ")
        return L("어느 앱을 열까? ", "Which app should I open? ") + list
    }

    // MARK: Pure matching (tested)

    static func compact(_ text: String) -> String {
        var s = text.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasSuffix(".app") { s.removeLast(4) }
        return s.filter { !$0.isWhitespace && !$0.isPunctuation }
    }

    public static func match(_ said: String, in apps: [EyeAppInfo]) -> EyeAppMatch {
        let raw = said.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = compact(raw)
        guard !key.isEmpty else { return .none }

        // 1. Exact bundle ID match.
        if raw.contains("."), let exact = apps.first(where: { $0.bundleID.lowercased() == raw.lowercased() }) {
            return .one(exact)
        }

        // 2. Exact name match (display name, localized name, filename, bundle aliases).
        let exacts = apps.filter { app in
            compact(app.name) == key || app.names.contains { compact($0) == key }
        }
        if exacts.count == 1 { return .one(exacts[0]) }
        if exacts.count > 1 { return .ambiguous(exacts) }

        // 3. Spoken alias table → bundle IDs.
        if let targets = aliasToBundles[key] {
            let hits = apps.filter { targets.contains($0.bundleID) }
            if hits.count == 1 { return .one(hits[0]) }
            if hits.count > 1 { return .ambiguous(hits) }
        }

        // 4. Ambiguous prefix match when the speaker said a short shared stem ("미리" → 미리보기 / 미리 알림).
        if key.count >= 2 {
            let prefixes = apps.filter { app in
                compact(app.name).hasPrefix(key) || app.names.contains { compact($0).hasPrefix(key) }
            }
            if prefixes.count > 1 && prefixes.count <= 5 { return .ambiguous(prefixes) }
        }

        // 5. Closest Korean Jamo / character edit distance within a tight threshold.
        let needle = decompose(key)
        guard needle.count >= 3 else { return .none }
        let limit = min(2, max(1, needle.count / 3))
        var best = Int.max
        var winners: [EyeAppInfo] = []
        for app in apps {
            var d = Int.max
            for candidate in [app.name] + app.names {
                let cKey = compact(candidate)
                guard !cKey.isEmpty else { continue }
                let hay = decompose(cKey)
                guard abs(hay.count - needle.count) <= limit else { continue }
                let dist = editDistance(needle, hay)
                if dist < d { d = dist }
            }
            if d < best {
                best = d
                winners = [app]
            } else if d == best && d <= limit {
                winners.append(app)
            }
        }
        guard best <= limit, !winners.isEmpty else { return .none }
        return winners.count == 1 ? .one(winners[0]) : .ambiguous(winners)
    }

    // MARK: Implied apps (F2)

    // The way of Kamil Skyfall's AppWords (04da3e6, swift/Sources/SkyfallCore/AppWords.swift), not its code: one word list
    // per app, the leftmost word wins, and only a request that acts implies an app (a Korean verb at its end, an English
    // one at its start), so "내 메일" alone stays with the model, which asks. A Korean word counts only as a whole word
    // with its particle ("노트북" is not 노트, "문자열" not 문자). "browser" stands for the Mac's default browser.
    static let impliedWords: [(bundle: String, words: [String])] = [
        ("com.apple.reminders", ["미리 알림", "미리알림", "리마인더", "할 일", "할일", "reminders", "reminder", "remind me", "to-do list", "todo list"]),
        ("com.apple.mail", ["이메일", "메일", "받은 편지함", "메일함", "email", "e-mail", "emails", "mail", "inbox"]),
        ("com.apple.iCal", ["캘린더", "달력", "일정", "calendar", "event", "events"]),
        ("com.apple.Notes", ["메모장", "메모", "노트", "notes", "note"]),
        ("com.apple.MobileSMS", ["아이메시지", "문자", "메시지", "imessage", "messages", "message", "text message"]),
        ("com.apple.Music", ["음악", "노래", "플레이리스트", "music", "song", "songs", "playlist", "album"]),
        ("com.apple.finder", ["파인더", "다운로드 폴더", "다운로드", "폴더", "finder", "downloads", "folder", "files"]),
        ("com.apple.Safari", ["사파리", "safari"]),
        ("com.google.Chrome", ["크롬", "chrome"]),
        ("browser", ["브라우저", "웹사이트", "웹에서", "인터넷에서", "구글에서", "유튜브에서", "네이버에서", "위키피디아에서",
                     "browser", "website", "web", "google", "youtube", "wikipedia"]),
    ]
    static let impliedVerbsKo = ["추가", "추가해", "넣어", "적어", "적어놔", "써", "써놔", "저장해", "만들어", "등록", "등록해", "잡아", "찾아",
                                 "찾아봐", "검색해", "확인해", "보여", "보내", "답장해", "전달해", "틀어", "재생해", "열어", "옮겨", "정리해"]
    static let impliedVerbsEn: Set<String> = ["add", "check", "copy", "create", "draft", "find", "forward", "look", "make", "move", "open",
                                              "play", "put", "remind", "reply", "schedule", "search", "send", "set", "show", "text", "write"]
    static let particlesKo = ["에다가", "에서", "에다", "에게", "한테", "으로", "에", "로", "을", "를", "은", "는", "이", "가", "의", "랑", "앱"]

    /// The app of `apps` a request implies (pure; `browser` is the default browser's bundle ID).
    static func implied(_ request: String, in apps: [EyeAppInfo], browser: String = "com.apple.Safari") -> EyeAppInfo? {
        let lower = request.lowercased().trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        let tokens = lower.split { !($0.isLetter || $0.isNumber || $0 == "-") }.map(String.init)
        let english = tokens.first.map(impliedVerbsEn.contains) == true
        let compactEnd = EyeIntents.compact(lower)
        let korean = impliedVerbsKo.contains { compactEnd.hasSuffix($0) }
        guard english || korean else { return nil }
        var best: (at: Int, bundle: String)?
        for (bundle, words) in impliedWords {
            for word in words {
                guard let at = word.unicodeScalars.contains(where: { $0.value >= 0xAC00 && $0.value <= 0xD7A3 })
                        ? koreanWord(word, in: lower) : englishWord(word, in: tokens) else { continue }
                if best == nil || at < best!.at { best = (at, bundle) }
            }
        }
        guard let best else { return nil }
        let bundle = best.bundle == "browser" ? browser : best.bundle
        return apps.first { $0.bundleID == bundle } ?? (best.bundle == "browser" ? apps.first { $0.bundleID == "com.apple.Safari" } : nil)
    }
    /// Where a Korean word starts as a whole word (after a space or the start, before a space, the end or a particle).
    static func koreanWord(_ word: String, in text: String) -> Int? {
        var from = text.startIndex
        while let r = text.range(of: word, range: from..<text.endIndex) {
            let before = r.lowerBound == text.startIndex || text[text.index(before: r.lowerBound)].isWhitespace
            let rest = text[r.upperBound...]
            let after = rest.isEmpty || rest.first!.isWhitespace || rest.first!.isPunctuation || particlesKo.contains { rest.hasPrefix($0) }
            if before && after { return text.distance(from: text.startIndex, to: r.lowerBound) }
            from = r.upperBound
        }
        return nil
    }
    /// Where an English word (or a run of words) starts, in characters, else nil.
    static func englishWord(_ word: String, in tokens: [String]) -> Int? {
        let run = word.split(separator: " ").map(String.init)
        guard !run.isEmpty, tokens.count >= run.count else { return nil }
        var at = 0
        for i in 0...(tokens.count - run.count) {
            if Array(tokens[i..<(i + run.count)]) == run { return at }
            at += tokens[i].count + 1
        }
        return nil
    }

    // MARK: Korean Jamo & Levenshtein (shared with EyeHearing)

    private static let choseong: [Character] = [
        "ㄱ","ㄲ","ㄴ","ㄷ","ㄸ","ㄹ","ㅁ","ㅂ","ㅃ","ㅅ","ㅆ","ㅇ","ㅈ","ㅉ","ㅊ","ㅋ","ㅌ","ㅍ","ㅎ"
    ]
    private static let jungseong: [Character] = [
        "ㅏ","ㅐ","ㅑ","ㅒ","ㅓ","ㅔ","ㅕ","ㅖ","ㅗ","ㅘ","ㅙ","ㅚ","ㅛ","ㅜ","ㅝ","ㅞ","ㅟ","ㅠ","ㅡ","ㅢ","ㅣ"
    ]
    private static let jongseong: [Character?] = [
        nil,"ㄱ","ㄲ","ㄳ","ㄴ","ㄵ","ㄶ","ㄷ","ㄹ","ㄺ","ㄻ","ㄼ","ㄽ","ㄾ","ㄿ","ㅀ","ㅁ","ㅂ","ㅄ","ㅅ","ㅆ","ㅇ","ㅈ","ㅊ","ㅋ","ㅌ","ㅍ","ㅎ"
    ]

    public static func decompose(_ text: String) -> [Character] {
        var out: [Character] = []
        for scalar in text.lowercased().unicodeScalars {
            let v = scalar.value
            if v >= 0xAC00 && v <= 0xD7A3 {
                let idx = Int(v - 0xAC00)
                out.append(choseong[idx / 588])
                out.append(jungseong[(idx % 588) / 28])
                if let tail = jongseong[idx % 28] { out.append(tail) }
            } else if !scalar.properties.isWhitespace {
                out.append(Character(scalar))
            }
        }
        return out
    }

    public static func jamoDistance(_ a: String, _ b: String) -> Int {
        editDistance(decompose(compact(a)), decompose(compact(b)))
    }

    static func editDistance(_ a: [Character], _ b: [Character]) -> Int {
        let m = a.count, n = b.count
        if m == 0 { return n }
        if n == 0 { return m }
        var prev = Array(0...n)
        var curr = Array(repeating: 0, count: n + 1)
        for i in 1...m {
            curr[0] = i
            for j in 1...n {
                let cost = a[i - 1] == b[j - 1] ? 0 : 1
                curr[j] = min(prev[j] + 1, min(curr[j - 1] + 1, prev[j - 1] + cost))
            }
            swap(&prev, &curr)
        }
        return prev[n]
    }

    // MARK: Scanning the Mac

    private static let bundleAliases: [String: [String]] = [
        "com.apple.Safari": ["사파리", "Safari"],
        "com.google.Chrome": ["크롬", "구글 크롬", "Chrome", "Google Chrome"],
        "com.apple.mail": ["메일", "이메일", "애플 메일", "Mail"],
        "com.apple.MobileSMS": ["메시지", "문자", "아이메시지", "Messages", "iMessage"],
        "com.kakao.KakaoTalkMac": ["카톡", "카카오톡", "KakaoTalk", "Kakao"],
        "com.apple.finder": ["파인더", "파일", "Finder"],
        "com.apple.systempreferences": ["설정", "시스템 설정", "환경설정", "Settings", "System Settings", "System Preferences"],
        "com.apple.Settings": ["설정", "시스템 설정", "Settings", "System Settings"],
        "com.apple.Notes": ["메모", "노트", "Notes"],
        "com.apple.iCal": ["캘린더", "달력", "일정", "Calendar"],
        "com.apple.reminders": ["미리 알림", "리마인더", "Reminders"],
        "com.apple.Photos": ["사진", "포토", "Photos"],
        "com.apple.Music": ["음악", "뮤직", "애플 뮤직", "Music"],
        "com.apple.calculator": ["계산기", "Calculator", "Calc"],
        "com.apple.TextEdit": ["텍스트 편집", "텍스트 편집기", "텍스트 에디트", "TextEdit"],
        "com.apple.Preview": ["미리보기", "프리뷰", "Preview"],
        "com.apple.Terminal": ["터미널", "Terminal"],
        "com.microsoft.VSCode": ["VS코드", "브이에스코드", "비주얼 스튜디오 코드", "VS Code", "Visual Studio Code", "Code"],
        "com.microsoft.Word": ["워드", "MS워드", "Word", "Microsoft Word"],
        "com.microsoft.Excel": ["엑셀", "MS엑셀", "Excel", "Microsoft Excel"],
        "com.microsoft.Powerpoint": ["파워포인트", "피피티", "PPT", "PowerPoint", "Microsoft PowerPoint"],
        "com.tinyspeck.slackmacgap": ["슬랙", "Slack"],
        "notion.id": ["노션", "Notion"],
        "us.zoom.xos": ["줌", "Zoom"],
        "com.apple.dt.Xcode": ["엑스코드", "Xcode"],
        "com.apple.ActivityMonitor": ["활동 모니터", "Activity Monitor"],
        "com.apple.AppStore": ["앱스토어", "앱 스토어", "App Store"],
        "com.apple.FaceTime": ["페이스타임", "FaceTime"],
        "com.apple.Maps": ["지도", "맵", "Maps"],
        "com.apple.weather": ["날씨", "Weather"],
        "com.apple.clock": ["시계", "타이머", "알람", "Clock"],
        "com.apple.freeform": ["프리폼", "Freeform"],
        "com.apple.iWork.Pages": ["페이지스", "Pages"],
        "com.apple.iWork.Numbers": ["넘버스", "Numbers"],
        "com.apple.iWork.Keynote": ["키노트", "Keynote"],
        "com.spotify.client": ["스포티파이", "Spotify"],
        "com.hnc.Discord": ["디스코드", "디코", "Discord"],
        "org.mozilla.firefox": ["파이어폭스", "파폭", "Firefox"],
        "company.thebrowser.Browser": ["아크", "Arc"],
        "com.brave.Browser": ["브레이브", "Brave"],
        "com.googlecode.iterm2": ["아이텀", "iTerm", "iTerm2"],
        "com.apple.Passwords": ["암호", "비밀번호", "패스워드", "Passwords"],
        "com.apple.keychainaccess": ["키체인", "키체인 접근", "Keychain Access"],
        "com.apple.TV": ["티비", "애플 티비", "TV", "Apple TV"],
        "com.apple.podcasts": ["팟캐스트", "Podcasts"],
        "com.apple.iBooksX": ["도서", "책", "Books"],
        "com.apple.VoiceMemos": ["음성 메모", "녹음기", "Voice Memos"],
        "com.apple.QuickTimePlayerX": ["퀵타임", "QuickTime", "QuickTime Player"],
        "com.apple.screenshot.launcher": ["스크린샷", "화면 캡처", "Screenshot"],
        "com.apple.Dictionary": ["사전", "Dictionary"],
        "com.apple.Stickies": ["스티커", "스티커 메모", "Stickies"],
        "com.openai.chat": ["챗지피티", "지피티", "ChatGPT", "GPT"],
        "com.anthropic.claudefordesktop": ["클로드", "Claude"],
        "com.todesktop.230313mzl4w4u92": ["커서", "Cursor"],
        "md.obsidian": ["옵시디언", "Obsidian"],
        "com.apple.AddressBook": ["연락처", "주소록", "Contacts"],
        "com.apple.shortcuts": ["단축어", "Shortcuts"],
        "com.apple.Home": ["홈 앱", "Home"],
        "com.apple.findmy": ["나의 찾기", "Find My"],
        "com.apple.DiskUtility": ["디스크 유틸리티", "Disk Utility"],
        "com.apple.Console": ["콘솔", "Console"],
        "com.apple.FontBook": ["서체 관리자", "Font Book"],
        "com.apple.ScreenSharing": ["화면 공유", "Screen Sharing"],
        "com.apple.ScreenContinuity": ["iPhone 미러링", "아이폰 미러링", "iPhone Mirroring"],
        "com.apple.Image_Capture": ["이미지 캡처", "Image Capture"],
        "com.microsoft.teams2": ["팀즈", "Teams", "Microsoft Teams"],
        "com.microsoft.Outlook": ["아웃룩", "Outlook", "Microsoft Outlook"],
        "com.google.drivefs": ["구글 드라이브", "Google Drive"],
    ]

    private static let aliasToBundles: [String: Set<String>] = {
        var map: [String: Set<String>] = [:]
        for (bundle, list) in bundleAliases {
            for alias in list {
                map[compact(alias), default: []].insert(bundle)
            }
        }
        return map
    }()

    static func scanInstalled() -> [EyeAppInfo] {
        let ownBundle = Bundle.main.bundleIdentifier
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser.path
        let folders = ["/Applications", "/Applications/Utilities", "/System/Applications", "/System/Applications/Utilities", home + "/Applications"]
        var urls: [URL] = []
        for folder in folders {
            guard let items = try? fm.contentsOfDirectory(atPath: folder) else { continue }
            for item in items where item.hasSuffix(".app") {
                urls.append(URL(fileURLWithPath: folder).appendingPathComponent(item))
            }
        }
        let finder = URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app")
        if fm.fileExists(atPath: finder.path) { urls.append(finder) }
        for running in NSWorkspace.shared.runningApplications where running.activationPolicy == .regular {
            if let url = running.bundleURL { urls.append(url) }
        }
        var seen: [String: EyeAppInfo] = [:]
        for url in urls {
            guard let info = readBundle(at: url, ownBundle: ownBundle) else { continue }
            if seen[info.bundleID] == nil { seen[info.bundleID] = info }
        }
        return seen.values.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    static func readBundle(at url: URL, ownBundle: String?) -> EyeAppInfo? {
        guard let bundle = Bundle(url: url), let bundleID = bundle.bundleIdentifier, !bundleID.isEmpty else { return nil }
        if let ownBundle, bundleID == ownBundle { return nil }
        let plist = bundle.infoDictionary ?? [:]
        if isTruthy(plist["LSUIElement"]) || isTruthy(plist["LSBackgroundOnly"]) { return nil }

        let fileName = url.deletingPathExtension().lastPathComponent
        var names: [String] = []
        func add(_ s: String?) {
            guard let s = s?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else { return }
            if !names.contains(s) { names.append(s) }
        }
        add(plist["CFBundleDisplayName"] as? String)
        add(plist["CFBundleName"] as? String)
        add(fileName)
        // System apps keep their names in InfoPlist.loctable ([language: [key: name]]) since macOS 14; the way of Kamil
        // Skyfall's AppIndex.readLocalNames (04da3e6), read here in our own words.
        if let tableURL = bundle.url(forResource: "InfoPlist", withExtension: "loctable"),
           let table = NSDictionary(contentsOf: tableURL) as? [String: Any] {
            for lang in ["ko", "en"] {
                let dict = table[lang] as? [String: Any]
                add(dict?["CFBundleDisplayName"] as? String)
                add(dict?["CFBundleName"] as? String)
            }
        }
        for lang in ["ko", "en", "Base"] {
            if let stringsURL = bundle.url(forResource: "InfoPlist", withExtension: "strings", subdirectory: "\(lang).lproj"),
               let dict = NSDictionary(contentsOf: stringsURL) as? [String: Any] {
                add(dict["CFBundleDisplayName"] as? String)
                add(dict["CFBundleName"] as? String)
            }
        }
        if let extra = bundleAliases[bundleID] {
            for alias in extra { add(alias) }
        }
        let displayName = (plist["CFBundleDisplayName"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            ?? (plist["CFBundleName"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            ?? fileName
        return EyeAppInfo(bundleID: bundleID, name: displayName, names: names, path: url.path)
    }

    private static func isTruthy(_ value: Any?) -> Bool {
        if let b = value as? Bool { return b }
        if let n = value as? NSNumber { return n.boolValue }
        if let s = value as? String { return s == "1" || s.lowercased() == "true" }
        return false
    }
}
