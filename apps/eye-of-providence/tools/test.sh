#!/bin/zsh
# Independent isolated test runner for Eye of Providence.
# Uses a throwaway EYE_TEST_HOME and NEVER touches real app data, real UserDefaults, real Keychain, or real AI Illuminati.
set -euo pipefail
cd "${0:A:h}/.."

TMP_ROOT="$(mktemp -d /tmp/eye-app-test.XXXXXX)"
trap 'rm -rf "$TMP_ROOT"' EXIT
export EYE_TEST_HOME="$TMP_ROOT/home"
mkdir -p "$EYE_TEST_HOME"
chmod 700 "$EYE_TEST_HOME"

# Guard: only Sources/App/main.swift may call EyeStore.useRealHome().
BAD_HOME=$(grep -rn "EyeStore\.useRealHome(" Sources Tests 2>/dev/null | grep -v "^Sources/App/main\.swift:" | grep -v ":[[:space:]]*//" || true)
if [[ -n "$BAD_HOME" ]]; then
  echo "FAIL: EyeStore.useRealHome() called outside Sources/App/main.swift:" >&2
  echo "$BAD_HOME" >&2
  exit 1
fi

# Guard: zero compile-time or source references to AI Illuminati's app/ or modules.
BAD_IMPORT=$(grep -rnE "^(@preconcurrency )?import (AIAccounts|AILocalization|AIModels|AIRuntime|AIEye|AIMacControl|AIChat|AIProjects|AIWorkspace|AIIntegrations|AIRemote|AIAssistant|AISpaces)\b" Sources Tests 2>/dev/null || true)
if [[ -n "$BAD_IMPORT" ]]; then
  echo "FAIL: Eye of Providence must not import AI Illuminati modules:" >&2
  echo "$BAD_IMPORT" >&2
  exit 1
fi

# Collect all Sources except Sources/App/main.swift, plus all Tests/*.swift.
APP_SOURCES=(Sources/**/*.swift(N))
APP_SOURCES=(${APP_SOURCES:#Sources/App/main.swift})
TEST_SOURCES=(Tests/*.swift(N))

if (( ${#TEST_SOURCES} == 0 )); then
  echo "FAIL: no test files under Tests/" >&2
  exit 1
fi

ARCH="$(uname -m)"
echo "[1/2] Compile Eye of Providence tests"
xcrun swiftc -swift-version 5 -target "$ARCH-apple-macos14.0" \
  -framework Cocoa -framework SwiftUI -framework Security -framework UserNotifications \
  -framework ScreenCaptureKit -framework Vision -framework AVFoundation -framework Speech -framework Carbon \
  -o "$TMP_ROOT/eye-tests" "${APP_SOURCES[@]}" "${TEST_SOURCES[@]}"

echo "[2/2] Run Eye of Providence tests (isolated home: $EYE_TEST_HOME)"
"$TMP_ROOT/eye-tests"

if [[ -f "Tests/test_eye_bench.py" ]]; then
  echo "[bonus] Python bench tests"
  /usr/bin/python3 Tests/test_eye_bench.py
fi

# Guard: zero standalone "Eye" in user-facing L() strings (always use "The Eye" or "Eye of Providence").
/usr/bin/python3 - <<'PY'
import pathlib, re, sys
root = pathlib.Path("Sources")
str_re = re.compile(r'L\((?:"""[\s\S]*?"""|"[^"]*")\s*,\s*(?:"""[\s\S]*?"""|"[^"]*")\)')
standalone_re = re.compile(r'(?<!The )(?<!the )\bEye\b(?! of Providence)')
hits = []
for p in sorted(root.rglob("*.swift")):
    txt = p.read_text(encoding="utf-8")
    for m in str_re.finditer(txt):
        if standalone_re.search(m.group(0)):
            line = txt[:m.start()].count("\n") + 1
            hits.append(f"{p}:{line}: {m.group(0)[:100]}")
if hits:
    print("FAIL: standalone 'Eye' found in UI strings:", file=sys.stderr)
    print("\n".join(hits), file=sys.stderr)
    sys.exit(1)
PY

echo "PASS: Eye of Providence independent tests"
