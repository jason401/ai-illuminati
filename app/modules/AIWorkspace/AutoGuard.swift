import Foundation
import AIAccounts

// Full auto (the user is away): the AI gets every tool without approval cards, but cannot destroy the backups.
// - No Git or GitHub credentials in its environment: pushes go through git_push (main/feature, never force)
//   and git_publish_stable (always an approval card). A `git` shim refuses push and history rewrites.
// - An `rm` shim moves files to the Trash instead of deleting them (temporary folders are deleted normally).
// - A `security` shim keeps the app's own Keychain logins (Google, remote MCP) out of reach.
// Card-mode shells use the same credential settings and security shim.
// Limits: a deliberate script could still call /bin/rm or /usr/bin/security directly; this guards mistakes and
// injected one-liners, not malice.
enum AutoGuard {
    static let claudeDenied = ["Bash(git push:*)", "Bash(git filter-branch:*)", "Bash(git filter-repo:*)", "Bash(/usr/bin/git push:*)",
                               "Bash(gh repo delete:*)", "Bash(/bin/rm:*)", "Bash(git clean:*)", "Bash(/usr/bin/security:*)"]
    static var folder: URL { URL(fileURLWithPath: AccountStore.supportDir).appendingPathComponent("auto-guard", isDirectory: true) }

    static let gitShim = """
    #!/bin/bash
    # AI Illuminati full auto: Git without push or history rewrites. Use the app's git_push tool.
    i=1; sub=""
    while [ $i -le $# ]; do
      a="${!i}"
      case "$a" in
        -C|-c|--git-dir|--work-tree|--namespace|--exec-path) i=$((i+2)); continue;;
        -*) i=$((i+1)); continue;;
        *) sub="$a"; break;;
      esac
    done
    case "$sub" in
      push|filter-branch|filter-repo|send-pack)
        echo "AI Illuminati full auto: 'git $sub' is blocked here. Use the git_push tool (main or feature branches; stable needs the user's approval)." >&2
        exit 1;;
    esac
    exec /usr/bin/git "$@"
    """

    static let rmShim = """
    #!/bin/bash
    # AI Illuminati full auto: rm moves files to the Trash (recoverable). Temporary folders are deleted normally.
    force=0; ended=0; files=()
    for a in "$@"; do
      if [ $ended -eq 0 ] && [ "$a" = "--" ]; then ended=1; continue; fi
      if [ $ended -eq 0 ] && [ "${a#-}" != "$a" ] && [ "$a" != "-" ]; then case "$a" in *f*) force=1;; esac; continue; fi
      files+=("$a")
    done
    tmp="${TMPDIR:-/tmp}"; status=0
    for f in "${files[@]}"; do
      if [ ! -e "$f" ] && [ ! -L "$f" ]; then
        [ $force -eq 1 ] || { echo "rm: $f: No such file or directory" >&2; status=1; }
        continue
      fi
      full="$(cd "$(dirname "$f")" 2>/dev/null && pwd -P)/$(basename "$f")"
      case "$full" in
        /tmp/*|/private/tmp/*|/var/folders/*|/private/var/folders/*|"${tmp%/}"/*) /bin/rm -rf -- "$f" || status=1; continue;;
      esac
      if [ -x /usr/bin/trash ]; then /usr/bin/trash "$f" >/dev/null 2>&1 || status=1
      else mkdir -p "$HOME/.Trash" && mv -- "$f" "$HOME/.Trash/$(basename "$f").$(date +%s).$$" || status=1; fi
    done
    exit $status
    """

    // The Google and remote MCP logins trust /usr/bin/security (no password prompt after rebuilds), so a plain
    // `security find-generic-password` would hand them to the AI. Only Claude Code's own login items (it calls
    // `security` by name, also with `-i` and commands on stdin) and certificate lookups pass.
    static let securityShim = """
    #!/bin/bash
    # AI Illuminati: Keychain access only for Claude Code's own login and certificate lookups.
    deny() { echo "AI Illuminati: this Keychain access is blocked here (other app logins live in the Keychain)." >&2; exit 1; }
    re='^Claude Code(-credentials)?(-[0-9a-f]+)?$'
    item() {  # one generic-password command with exactly one -s naming a Claude Code item
      case "$1" in find-generic-password|add-generic-password|delete-generic-password) ;; *) return 1;; esac
      shift; local n=0 s="" take=0 a
      for a in "$@"; do
        if [ $take -eq 1 ]; then s="$a"; take=0; continue; fi
        case "$a" in -s) take=1; n=$((n+1));; -*s*) return 1;; esac
      done
      [ $n -eq 1 ] && [[ "$s" =~ $re ]]
    }
    top=()
    while [ $# -gt 0 ]; do
      case "$1" in -i|-q|-v) top+=("$1"); shift;; -*) deny;; *) break;; esac
    done
    if [ $# -eq 0 ]; then
      [ -t 0 ] && deny
      input="$(head -c 65537)"; [ ${#input} -le 65536 ] || deny
      while IFS= read -r line; do
        line="${line%$'\\r'}"
        case "$line" in *\\\\*|*\\'*) deny;; esac
        tokens=(); cur=""; inq=0; have=0
        for ((k = 0; k < ${#line}; k++)); do
          c="${line:k:1}"
          if [ "$c" = '"' ]; then inq=$((1 - inq)); have=1
          elif [ $inq -eq 0 ] && { [ "$c" = " " ] || [ "$c" = $'\\t' ]; }; then [ $have -eq 1 ] && tokens+=("$cur"); cur=""; have=0
          else cur+="$c"; have=1; fi
        done
        [ $inq -eq 0 ] || deny
        [ $have -eq 1 ] && tokens+=("$cur")
        [ ${#tokens[@]} -eq 0 ] && continue
        case "${tokens[0]}" in exit|quit) continue;; esac
        item "${tokens[@]}" || deny
      done <<< "$input"
      printf '%s\\n' "$input" | /usr/bin/security ${top[@]+"${top[@]}"}
      exit $?
    fi
    case "$1" in
      find-identity|find-certificate|verify-cert|show-keychain-info) exec /usr/bin/security ${top[@]+"${top[@]}"} "$@";;
    esac
    item "$@" || deny
    exec /usr/bin/security ${top[@]+"${top[@]}"} "$@"
    """

    private static func install(_ shims: [(String, String)], in bin: URL) {
        let fm = FileManager.default
        try? fm.createDirectory(at: bin, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        for (name, text) in shims {
            let url = bin.appendingPathComponent(name)
            if (try? String(contentsOf: url, encoding: .utf8)) != text {
                try? text.write(to: url, atomically: true, encoding: .utf8)
            }
            try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        }
    }

    private static var credentialsBin: URL { folder.appendingPathComponent("credentials-bin", isDirectory: true) }
    private static var commandsBin: URL { folder.appendingPathComponent("commands-bin", isDirectory: true) }
    private static var ghConfig: URL { folder.appendingPathComponent("gh-empty", isDirectory: true) }
    private static let defaultPath = "/usr/bin:/bin:/usr/sbin:/sbin"
    private static let toolingPaths = ["/opt/homebrew/bin", "/usr/local/bin"]
    private static let removedCredentials = [
        "GH_TOKEN", "GITHUB_TOKEN", "GH_ENTERPRISE_TOKEN", "GITHUB_ENTERPRISE_TOKEN", "SSH_AUTH_SOCK", "GIT_CONFIG_PARAMETERS"
    ]

    // Shared by the launch environment and the reset after zsh startup.
    private static var credentialSettings: [(String, String)] {
        [("GIT_CONFIG_COUNT", "2"),
         ("GIT_CONFIG_KEY_0", "credential.helper"), ("GIT_CONFIG_VALUE_0", ""),
         ("GIT_CONFIG_KEY_1", "credential.https://github.com.helper"), ("GIT_CONFIG_VALUE_1", ""),
         ("GIT_TERMINAL_PROMPT", "0"), ("GIT_ASKPASS", "/usr/bin/false"), ("SSH_ASKPASS", "/usr/bin/false"),
         ("GIT_SSH_COMMAND", "/usr/bin/ssh -F /dev/null -o BatchMode=yes -o IdentityAgent=none -o IdentitiesOnly=yes -i /dev/null"),
         ("GH_CONFIG_DIR", ghConfig.path)]
    }

    static func credentialsOff(_ base: [String: String]) -> [String: String] {
        var env = base
        install([("security", securityShim)], in: credentialsBin)
        try? FileManager.default.createDirectory(at: ghConfig, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        env["PATH"] = credentialsBin.path + ":" + (base["PATH"] ?? defaultPath)
        for (name, value) in credentialSettings { env[name] = value }
        for key in removedCredentials { env.removeValue(forKey: key) }
        return env
    }

    static func environment(_ base: [String: String]) -> [String: String] {
        var env = credentialsOff(base)
        install([("git", gitShim), ("rm", rmShim)], in: commandsBin)
        env["PATH"] = env["PATH"].map { commandsBin.path + ":" + $0 }
        return env
    }

    private static func quote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private static func resetCredentials(guarded: Bool) -> String {
        let shims = guarded ? [commandsBin.path, credentialsBin.path] : [credentialsBin.path]
        let assignments = credentialSettings.map { "\($0)=\(quote($1))" }.joined(separator: " ")
        return """
        builtin unset \(removedCredentials.joined(separator: " ")) || exit 1
        builtin export \(assignments) || exit 1
        builtin typeset -gU path
        path=(\(shims.map(quote).joined(separator: " ")) "${path[@]}" \(toolingPaths.joined(separator: " ")))
        """
    }

    static func guardedLoginArguments(_ command: String) -> [String] {
        // Keep the user's login environment, then restore the settings and shim order before the approved command.
        ["-lc", resetCredentials(guarded: true) + "\n" + command]
    }

    static func codexEnvironment(_ base: [String: String], guarded: Bool) -> [String: String] {
        var env = guarded ? environment(base) : credentialsOff(base)
        let startup = folder.appendingPathComponent(guarded ? "codex-full" : "codex-card", isDirectory: true)
        // Codex's non-login zsh reads this file. Load the user's login environment inside that shell, after
        // Codex has applied the sandbox, so profiles can set up the toolchain without restoring Git access.
        install([(".zshenv", """
        ZDOTDIR=${AI_ILLUMINATI_LOGIN_ZDOTDIR:-$HOME}
        [[ ! -r "$ZDOTDIR/.zshenv" ]] || builtin source "$ZDOTDIR/.zshenv"
        [[ ! -r /etc/zprofile ]] || builtin source /etc/zprofile
        [[ ! -r "${ZDOTDIR:-$HOME}/.zprofile" ]] || builtin source "${ZDOTDIR:-$HOME}/.zprofile"
        [[ ! -r /etc/zlogin ]] || builtin source /etc/zlogin
        [[ ! -r "${ZDOTDIR:-$HOME}/.zlogin" ]] || builtin source "${ZDOTDIR:-$HOME}/.zlogin"
        builtin export ZDOTDIR=\(quote(startup.path))
        \(resetCredentials(guarded: guarded))
        """)], in: startup)
        env["ZDOTDIR"] = startup.path
        env["AI_ILLUMINATI_LOGIN_ZDOTDIR"] = base["ZDOTDIR"]
        // Bash or sh can also be selected in Codex. Give them the normal macOS package manager paths without
        // sourcing a startup file that can overwrite the credential settings.
        env["PATH"] = env["PATH"].map { $0 + ":" + toolingPaths.joined(separator: ":") }
        env.removeValue(forKey: "BASH_ENV")
        env.removeValue(forKey: "ENV")
        return env
    }
}
