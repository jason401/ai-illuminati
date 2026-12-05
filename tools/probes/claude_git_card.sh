#!/bin/zsh
# Measure Git from Claude's card-mode sandbox. Optionally pass the HTTPS URL of
# a private GitHub repo you own. Uses the default Claude subscription login.
# The only push is a dry-run against a temporary local bare repo.
set -euo pipefail
local_control=false
if [[ "${1:-}" == --local-control ]]; then
  local_control=true
  shift
fi
if (( $# > 1 )) || { (( $# == 1 )) && ! [[ "$1" =~ '^https://github\.com/[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$' ]]; }; then
  print -u2 'Usage: zsh tools/probes/claude_git_card.sh [--local-control] [https://github.com/OWNER/PRIVATE-REPO]'
  exit 2
fi
work=$(mktemp -d)
trap '/bin/rm -rf -- "$work"' EXIT
cd -P -- "$work"
work=$PWD
/usr/bin/git init --quiet --template= source
/usr/bin/git init --quiet --template= --bare remote.git
/usr/bin/git -C source -c user.name=Probe -c user.email=probe@example.invalid -c commit.gpgsign=false \
  -c core.hooksPath=/dev/null commit --quiet --allow-empty -m Probe
print -r -- "${1:-}" > private-url
cat > probe.sh <<'EOF'
#!/bin/bash
report() {
  label=$1; shift
  "$@" >/dev/null 2>probe-error
  status=$?
  if [ "$status" = 0 ]; then
    printf '%s: ok\n' "$label"
  elif /usr/bin/grep -Eqi 'could not read (username|password)|authentication failed|repository not found' probe-error; then
    printf '%s: authentication or repository lookup failed (exit %s)\n' "$label" "$status"
  else
    printf '%s: failed (exit %s)\n' "$label" "$status"
  fi
}
export GIT_TERMINAL_PROMPT=0 GIT_ASKPASS=/usr/bin/false
report public-https /usr/bin/git ls-remote https://github.com/jason401/ai-illuminati HEAD
private_url=$(cat private-url)
if [ -n "$private_url" ]; then
  report private-https /usr/bin/git ls-remote "$private_url" HEAD
else
  echo 'private-https: skipped (no authorized private URL supplied)'
fi
report local-push-dry-run /usr/bin/git -C source push --dry-run --no-verify ../remote.git HEAD:refs/heads/probe
if [ -n "$SSH_AUTH_SOCK" ]; then
  report ssh-agent /usr/bin/ssh-add -l
else
  echo 'ssh-agent: SSH_AUTH_SOCK unset'
fi
EOF

if $local_control; then
  /bin/bash ./probe.sh
else
  # Only Bash is offered. Use execute mode's sandbox for these commands,
  # including the GitHub domain allowlist and the prohibition on unsandboxed commands.
  settings=$(/usr/bin/python3 -c '
import json, sys
print(json.dumps({"sandbox": {"enabled": True, "autoAllowBashIfSandboxed": True,
    "allowUnsandboxedCommands": False, "filesystem": {"allowWrite": [sys.argv[1]]},
    "network": {"allowedDomains": ["github.com"]}}}))
' "$work")
  unset ANTHROPIC_API_KEY ANTHROPIC_AUTH_TOKEN ANTHROPIC_BASE_URL CLAUDECODE CLAUDE_CONFIG_DIR
  claude -p 'Run exactly one Bash tool call with command /bin/bash ./probe.sh. Do not use any other tool or command. Reply DONE.' \
    --restricted --setting-sources '' --strict-mcp-config --disable-slash-commands \
    --permission-mode manual --no-session-persistence --model haiku --tools Bash --allowedTools Bash \
    --settings "$settings" --output-format stream-json --verbose |
    /usr/bin/python3 -c '
import json, sys
seen = False
for line in sys.stdin:
    event = json.loads(line)
    if event.get("type") == "result" and event.get("result", "").startswith("Not logged in"):
        print("Claude CLI has no default subscription login.", file=sys.stderr)
    for item in event.get("message", {}).get("content", []):
        if isinstance(item, dict) and item.get("type") == "tool_result":
            content = item.get("content", [])
            rows = content if isinstance(content, str) else "\n".join(
                part.get("text", "") for part in content if part.get("type") == "text")
            for row in rows.splitlines():
                if row.startswith(("public-https:", "private-https:", "local-push-dry-run:", "ssh-agent:")):
                    print(row)
                    seen |= row.startswith("local-push-dry-run:")
sys.exit(0 if seen else "No sandboxed Bash result was captured.")
'
fi
/usr/bin/git --git-dir=remote.git for-each-ref --format='%(refname)' > refs
[[ ! -s refs ]]
