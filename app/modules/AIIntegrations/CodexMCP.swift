import Foundation
import AIAccounts

// MCP servers in an account's Codex config.toml (AI Face's Codex Connect adds one, other tools add theirs). Codex loads
// them in AI Illuminati's runs too, past the app's tool gateway and its rules, so each run switches every one of them
// off, the way Claude runs get --strict-mcp-config. Only configured names: switching off an unknown name makes Codex fail to start.
public enum CodexMCP {
    static func servers(config path: String) -> [String] {
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return [] }
        var found: [String] = []
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard line.hasPrefix("[mcp_servers."), let close = line.firstIndex(of: "]") else { continue }
            // A quoted key ("ai-face" or 'ai-face') names the same server as the bare one; [mcp_servers.x.env] is x's.
            let key = line[line.index(line.startIndex, offsetBy: 13)..<close]
            let name: String
            if let quote = key.first, quote == "\"" || quote == "'" {
                name = key.dropFirst().prefix { $0 != quote }.description
            } else { name = key.split(separator: ".").first.map(String.init) ?? "" }
            // "illuminati" is the app's own bridge, added per run.
            if !name.isEmpty, name != "illuminati", !found.contains(name),
               name.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") }) { found.append(name) }
        }
        return found
    }

    /// Codex options that switch those servers off for one run of this account.
    public static func off(_ account: Account) -> [String] {
        let home = account.dir ?? AccountStore.home + "/.codex"
        return servers(config: home + "/config.toml").flatMap { ["-c", "mcp_servers.\($0).enabled=false"] }
    }
}
