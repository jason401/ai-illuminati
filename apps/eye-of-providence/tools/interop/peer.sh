#!/bin/zsh
# Optional developer check: AI Illuminati's real KernelPeerVerifier against (a) a hardened-runtime app bundle signed with the local identity, (b) the same binary unsigned.
set -euo pipefail
REPO="${0:A:h}/../../../.."   # the AI Illuminati checkout this folder sits in
HERE="${0:A:h}"
W="$(mktemp -d /tmp/mh-peer.XXXXXX)"; trap 'kill $SRV 2>/dev/null || true; rm -rf "$W"' EXIT
export AI_ILLUMINATI_TEST_HOME="$W/home"; mkdir -p "$W/home" "$W/s"; chmod 700 "$W/s"
(cd "$REPO" && zsh tools/build_modules.sh "$W/mods" -enable-testing -module-cache-path "$W/cache" >/dev/null 2>&1)
xcrun swiftc -swift-version 5 -module-cache-path "$W/cache" -I "$W/mods" -o "$W/server" "$HERE/server_main.swift" "$W/mods"/lib*.a -framework Security 2>&1 | grep error || true
APP="$W/Probe.app"; mkdir -p "$APP/Contents/MacOS"
xcrun swiftc -swift-version 5 -o "$APP/Contents/MacOS/probe" "$HERE/probe_main.swift"
cp "$APP/Contents/MacOS/probe" "$W/probe-unsigned"; codesign --remove-signature "$W/probe-unsigned" 2>/dev/null || true
cat > "$APP/Contents/Info.plist" <<P
<?xml version="1.0" encoding="UTF-8"?><!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict><key>CFBundleExecutable</key><string>probe</string><key>CFBundleIdentifier</key><string>local.test.peerprobe</string>
<key>CFBundlePackageType</key><string>APPL</string><key>CFBundleName</key><string>Probe</string></dict></plist>
P
ID=$(security find-identity -v -p codesigning ~/Library/Keychains/login.keychain-db | awk 'index($0, "\"AI Illuminati Local Signing\"") {print $2; exit}')
codesign --force --options runtime --sign "$ID" "$APP" >/dev/null 2>&1
SOCK="$W/s/m.sock"; "$W/server" "$SOCK" kernel > "$W/server.log" 2>&1 & SRV=$!
for _ in {1..50}; do [[ -S "$SOCK" ]] && break; sleep 0.1; done
echo "== signed hardened app bundle"; "$APP/Contents/MacOS/probe" "$SOCK"
echo "== same code, signature removed (arm64 refuses to run it)"; "$W/probe-unsigned" "$SOCK" || echo "exit=$? (not runnable)"
echo "== linker-signed plain binary"; xcrun swiftc -swift-version 5 -o "$W/probe-plain" "$HERE/probe_main.swift"; "$W/probe-plain" "$SOCK"
sleep 0.3; echo "== server"; cat "$W/server.log"
