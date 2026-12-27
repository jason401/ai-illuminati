#!/bin/zsh
# Optional developer check: the Eye's own server check (SignedIlluminatiServer) with real signatures. The client runs as
# an app signed like Eye of Providence; servers: one signed like AI Illuminati (local.aiilluminati), one signed with
# the same certificate but another bundle ID, one plain compiled binary. Only the first may get a hello.
set -euo pipefail
REPO="${0:A:h}/../../../.."   # the AI Illuminati checkout this folder sits in
HERE="${0:A:h}"; EYE="${0:A:h}/../.."
W="$(mktemp -d /tmp/mh-check.XXXXXX)"; trap 'kill $SRV 2>/dev/null || true; rm -rf "$W"' EXIT
export AI_ILLUMINATI_TEST_HOME="$W/home" EYE_TEST_HOME="$W/eye-home"; mkdir -p "$W/home" "$W/eye-home" "$W/s"; chmod 700 "$W/s"
ID=$(security find-identity -v -p codesigning ~/Library/Keychains/login.keychain-db | awk 'index($0, "\"AI Illuminati Local Signing\"") {print $2; exit}')
(cd "$REPO" && zsh tools/build_modules.sh "$W/mods" -enable-testing -module-cache-path "$W/cache" >/dev/null 2>&1)
bundle() {  # bundle <app dir> <bundle id> <executable built elsewhere> [plain: sign without hardened runtime, as build_app.sh does]
  mkdir -p "$1/Contents/MacOS"; cp "$3" "$1/Contents/MacOS/run"
  cat > "$1/Contents/Info.plist" <<P
<?xml version="1.0" encoding="UTF-8"?><!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict><key>CFBundleExecutable</key><string>run</string><key>CFBundleIdentifier</key><string>$2</string>
<key>CFBundlePackageType</key><string>APPL</string><key>CFBundleName</key><string>check</string></dict></plist>
P
  if [[ "${4:-}" == plain ]]; then codesign --force --sign "$ID" "$1" >/dev/null 2>&1
  else codesign --force --options runtime --sign "$ID" "$1" >/dev/null 2>&1; fi
}
xcrun swiftc -swift-version 5 -module-cache-path "$W/cache" -I "$W/mods" -o "$W/server" "$HERE/server_main.swift" "$W/mods"/lib*.a -framework Security 2>&1 | grep error || true
SRCS=("$EYE"/Sources/**/*.swift(N)); SRCS=(${SRCS:#$EYE/Sources/App/main.swift})
mkdir -p "$W/c"; cp "$HERE/check_client_main.swift" "$W/c/main.swift"
xcrun swiftc -swift-version 5 -target "$(uname -m)-apple-macos14.0" -module-cache-path "$W/cache" \
  -framework Cocoa -framework SwiftUI -framework Security -framework UserNotifications -framework ScreenCaptureKit \
  -framework Vision -framework AVFoundation -framework Speech -framework Carbon -o "$W/client" "${SRCS[@]}" "$W/c/main.swift" 2>&1 | grep error || true
bundle "$W/Client.app" local.aiilluminati.eyeofprovidence "$W/client"
bundle "$W/Illuminati.app" local.aiilluminati "$W/server" plain
bundle "$W/Other.app" local.test.other "$W/server"
try() {  # try <label> <server executable>
  rm -f "$W/s/m.sock"; "$2" "$W/s/m.sock" > "$W/server.log" 2>&1 & SRV=$!
  for _ in {1..50}; do [[ -S "$W/s/m.sock" ]] && break; sleep 0.1; done
  print -n "$1: "; "$W/Client.app/Contents/MacOS/run" "$W/s/m.sock"
  kill $SRV 2>/dev/null || true; wait $SRV 2>/dev/null || true
}
try "signed like AI Illuminati" "$W/Illuminati.app/Contents/MacOS/run"
try "same certificate, other bundle" "$W/Other.app/Contents/MacOS/run"
try "plain compiled binary" "$W/server"
