import Foundation
import AIAccounts
import AIRuntime

// @ names in the message box: the ones picked from the list, the ones typed, and who the list offers.
enum Mentions {
    // The accounts named with @ in the draft, in the order they were picked (deleted ones are left out).
    static func picked(in draft: String, picked: [String], accounts: [Account], label: (Account) -> String) -> [String] {
        var seen: Set<String> = []
        return picked.filter { id in
            guard !seen.contains(id), let account = accounts.first(where: { $0.id == id }), draft.contains("@" + label(account)) else { return false }
            seen.insert(id); return true
        }
    }

    // Korean initial consonants: "클로드" → "ㅋㄹㄷ", so "@ㅋㄹㄷ" can call Claude.
    static func initials(_ word: String) -> String {
        let table = Array("ㄱㄲㄴㄷㄸㄹㅁㅂㅃㅅㅆㅇㅈㅉㅊㅋㅌㅍㅎ")
        return String(word.unicodeScalars.map { scalar -> Character in
            let v = Int(scalar.value)
            return (0xAC00...0xD7A3).contains(v) ? table[(v - 0xAC00) / 588] : Character(scalar)
        })
    }

    // "@지피 @ㅋㄹㄷ" typed without picking from the list: each word after @ that names one kind of AI (an
    // account name, an AI name in English or Korean, or its initials, with up to 2 letters after it such as
    // "@클로드야") calls one account of that kind. When the kind has several accounts: one signed in, then
    // Settings order. In an Enterprise chat (`lock`) only accounts of its organization are called.
    // A word that fits no kind or several is left as text. Returns (account, the "@word").
    static func typed(in draft: String, accounts: [Account], label: (Account) -> String, lock: EnterpriseLock?,
                              usage: [String: AIUsage], localEnabled: Bool) -> [(id: String, token: String)] {
        let usable = accounts.filter { ($0.isCloud || localEnabled) && Enterprise.permits($0, lock: lock) }
        var result: [(id: String, token: String)] = []
        let words = draft.split(whereSeparator: \.isWhitespace).map(String.init)
        for (n, word) in words.enumerated() where word.hasPrefix("@") && word.count > 1 {
            let token = word.trimmingCharacters(in: CharacterSet(charactersIn: ",.?!:;~"))
            let name = String(token.dropFirst()).lowercased()
            guard !name.isEmpty else { continue }
            // An account named exactly ("@ChatGPT(학교)", spaces left out; a name two accounts share is not enough).
            let squeezed = { (text: String) in text.lowercased().replacingOccurrences(of: " ", with: "") }
            // "@ChatGPT (학교)" typed with its space: the next word is the side in brackets.
            if n + 1 < words.count, words[n + 1].hasPrefix("("),
               let exact = usable.first(where: { squeezed(label($0)) == name + squeezed(words[n + 1]) }) {
                if !result.contains(where: { $0.id == exact.id }) { result.append((exact.id, token + " " + words[n + 1])) }
                continue
            }
            let named = usable.filter { squeezed(label($0)) == name || squeezed($0.name) == name }
            if named.count == 1, let exact = named.first {
                if !result.contains(where: { $0.id == exact.id }) { result.append((exact.id, token)) }
                continue
            }
            // An exact name wins over one with letters after it ("@ㅈㅁㄴㅇ" is Gemini, not "ㅈㅁ" (젬마) + 2).
            func matching(_ fits: (String) -> Bool) -> Set<Account.Provider> {
                Set(usable.map(\.provider)).filter { kind in (Discussion.aiNames[kind] ?? []).contains { fits($0) || fits(initials($0)) } }
            }
            let exactKinds = matching { name == $0 }
            let kinds = exactKinds.isEmpty ? matching { $0.count >= 2 && name.hasPrefix($0) && name.count - $0.count <= 2 } : exactKinds
            guard kinds.count == 1, let kind = kinds.first else { continue }
            let candidates = usable.filter { $0.provider == kind }
            func rank(_ account: Account) -> Int { usage[account.id]?.needsLogin == true ? 1 : 0 }
            guard let chosen = candidates.enumerated().min(by: { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) })?.element,
                  !result.contains(where: { $0.id == chosen.id }) else { continue }
            result.append((chosen.id, token))
        }
        return result
    }

    // Who the @ list may offer (the iPhone page's too, RemoteChats.picks): Gemma only while it is on, and in an
    // Enterprise chat only the accounts that may take part.
    static func offered(_ accounts: [Account], lock: EnterpriseLock?, localEnabled: Bool) -> [Account] {
        accounts.filter { ($0.isCloud || localEnabled) && Enterprise.permits($0, lock: lock) }
    }
    // `query` lowercased. The page narrows its list the same way (RemotePage mentionMatches).
    static func matches(_ account: Account, query: String, label: String) -> Bool {
        query.isEmpty || label.lowercased().contains(query) || account.name.lowercased().contains(query)
            || (Discussion.aiNames[account.provider] ?? []).contains { $0.hasPrefix(query) || query.hasPrefix($0) }
    }
}
