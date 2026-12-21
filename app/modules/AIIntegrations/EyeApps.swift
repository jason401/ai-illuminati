import AppKit
import Foundation
import AILocalization

// Eye of Providence's installed-app index (W3): scans the standard macOS app folders and running regular apps, skipping
// background helpers (LSUIElement, LSBackgroundOnly) and AI Illuminati itself. Collects English/Korean localized names
// from each bundle plus common spoken aliases, and resolves spoken names in order: exact → alias → prefix/Jamo edit
// distance. Two close matches return `.ambiguous` so Eye asks the user instead of opening the wrong app.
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

    private static func readBundle(at url: URL, ownBundle: String?) -> EyeAppInfo? {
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
