#!/bin/zsh
# Optional developer check, not part of tools/test.sh: Eye of Providence's ModelHubClient against AI Illuminati's real
# ModelHubServer (stub peer check, accounts and model backends), every endpoint, cancel, reconnect and latency.
# Needs the AI Illuminati checkout this folder sits in; throwaway homes only.
set -euo pipefail
REPO="${0:A:h}/../../../.."   # the AI Illuminati checkout this folder sits in
HERE="${0:A:h}"
W="$(mktemp -d /tmp/mh-interop.XXXXXX)"
trap 'kill $SRV 2>/dev/null || true; rm -rf "$W"' EXIT
export AI_ILLUMINATI_TEST_HOME="$W/ill-home" EYE_TEST_HOME="$W/eye-home"
mkdir -p "$AI_ILLUMINATI_TEST_HOME" "$EYE_TEST_HOME" "$W/s"; chmod 700 "$W/s"
ARCH="$(uname -m)"
(cd "$REPO" && zsh tools/build_modules.sh "$W/mods" -enable-testing -module-cache-path "$W/cache" >/dev/null)
xcrun swiftc -swift-version 5 -module-cache-path "$W/cache" -I "$W/mods" -o "$W/server" "$HERE/server_main.swift" "$W/mods"/lib*.a -framework Security 2>&1 | grep -E "error" || true
EYE="${0:A:h}/../.."
SRCS=("$EYE"/Sources/**/*.swift(N)); SRCS=(${SRCS:#$EYE/Sources/App/main.swift})
mkdir -p "$W/c"; cp "$HERE/client_main.swift" "$W/c/main.swift"
xcrun swiftc -swift-version 5 -target "$ARCH-apple-macos14.0" -module-cache-path "$W/cache" \
  -framework Cocoa -framework SwiftUI -framework Security -framework UserNotifications -framework ScreenCaptureKit \
  -framework Vision -framework AVFoundation -framework Speech -framework Carbon \
  -o "$W/client" "${SRCS[@]}" "$W/c/main.swift" 2>&1 | grep -E "error" || true
SOCK="$W/s/modelhub.sock"
"$W/server" "$SOCK" > "$W/server.log" 2>&1 & SRV=$!
for _ in {1..50}; do [[ -S "$SOCK" ]] && break; sleep 0.1; done
"$W/client" "$SOCK" > "$W/client.log" 2>&1 & CLI=$!
for _ in {1..300}; do grep -q "CLIENT ask-restart" "$W/client.log" 2>/dev/null && break; sleep 0.1; done
kill $SRV; wait $SRV 2>/dev/null || true; sleep 0.5
"$W/server" "$SOCK" >> "$W/server.log" 2>&1 & SRV=$!
RC=0; wait $CLI || RC=$?
echo "== client"; cat "$W/client.log"; echo "== server"; cat "$W/server.log"
exit $RC
