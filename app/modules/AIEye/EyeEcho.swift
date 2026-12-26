import AppKit
import CoreAudio

/// S1: Eye's own spoken answer heard back from the speakers (Kamil K18), on top of the echo cancelling (EyeSpeech's
/// barge-in). With headphones nothing is an echo. Through speakers, while an answer is read only stop, yes and no are
/// taken; afterwards a sentence within 25% of the characters, or sharing 70% of the words, of one of the last four
/// answers is Eye's own voice. Pure but for `headphones()`.
struct EyeEcho {
    private(set) var spoken: [String] = []
    mutating func said(_ text: String) {
        spoken.append(text)
        if spoken.count > 4 { spoken.removeFirst(spoken.count - 4) }
    }
    static let duringSpeech: Set<String> = EyeSpeech.stopWords.union(EyeSpeech.replies)

    func isEcho(_ heard: String, speaking: Bool, headphones: Bool) -> Bool {
        guard !headphones else { return false }
        let key = Self.key(heard)
        guard !key.isEmpty else { return false }
        if speaking { return !Self.duringSpeech.contains(key) }
        return spoken.contains { Self.similar(heard, $0) }
    }

    static func key(_ s: String) -> String { String(s.lowercased().filter { !$0.isWhitespace && !$0.isPunctuation }) }
    static func words(_ s: String) -> [String] {
        s.lowercased().split(whereSeparator: { $0.isWhitespace || $0.isPunctuation }).map(String.init).filter { !$0.isEmpty }
    }
    static func similar(_ heard: String, _ said: String) -> Bool {
        let a = Array(key(heard)), b = Array(key(said))
        guard !a.isEmpty, !b.isEmpty else { return false }
        if Double(distance(a, b)) <= 0.25 * Double(max(a.count, b.count)) { return true }
        let heardWords = words(heard), saidWords = Set(words(said))
        guard heardWords.count >= 2 else { return false }
        return Double(heardWords.filter(saidWords.contains).count) >= 0.7 * Double(heardWords.count)
    }
    /// Levenshtein distance of two character lists.
    static func distance(_ a: [Character], _ b: [Character]) -> Int {
        var row = Array(0...b.count)
        for i in 1...max(a.count, 1) where i <= a.count {
            var previous = row[0]
            row[0] = i
            for j in 1...max(b.count, 1) where j <= b.count {
                let kept = row[j]
                row[j] = a[i - 1] == b[j - 1] ? previous : min(previous, row[j], row[j - 1]) + 1
                previous = kept
            }
        }
        return row[b.count]
    }

    /// Whether the default output is headphones: the built-in jack's headphones data source, or a Bluetooth device.
    static func headphones() -> Bool {
        var device = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                                 mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device) == noErr else { return false }
        var transport = UInt32(0)
        size = UInt32(MemoryLayout<UInt32>.size)
        address.mSelector = kAudioDevicePropertyTransportType
        if AudioObjectGetPropertyData(device, &address, 0, nil, &size, &transport) == noErr,
           [kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE].contains(transport) { return true }
        var source = UInt32(0)
        address.mSelector = kAudioDevicePropertyDataSource
        address.mScope = kAudioDevicePropertyScopeOutput
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &source) == noErr else { return false }
        return source == 0x6864706E   // 'hdpn'
    }
}

/// V8: the transcriber's hints (Kamil K16): the front window's control names of 2-40 characters and at most four
/// words, without filler words, then the apps' names, each once, at most `limit`.
enum EyeHints {
    static let limit = 40
    static let filler: Set<String> = ["the", "a", "an", "and", "or", "of", "to", "button", "icon", "image", "버튼", "아이콘", "이미지", "group", "그룹"]
    /// The regular apps running, the front one first.
    @MainActor static func apps() -> [String] {
        let front = NSWorkspace.shared.frontmostApplication
        return ([front].compactMap { $0 } + NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular && $0 != front })
            .compactMap(\.localizedName)
    }
    static func words(labels: [String], apps: [String]) -> [String] {
        var seen = Set<String>(), out: [String] = []
        func add(_ raw: String) {
            let words = raw.split(whereSeparator: \.isWhitespace).map(String.init).filter { !filler.contains($0.lowercased()) }
            let text = words.joined(separator: " ").trimmingCharacters(in: .punctuationCharacters.union(.whitespaces))
            guard (2...40).contains(text.count), words.count <= 4, text.contains(where: \.isLetter),
                  seen.insert(text.lowercased()).inserted else { return }
            out.append(text)
        }
        for label in labels where out.count < limit - min(apps.count, 10) { add(label) }
        apps.forEach(add)
        return Array(out.prefix(limit))
    }
}
