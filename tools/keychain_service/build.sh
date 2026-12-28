#!/bin/zsh
# Inputs deliberately independent of main's revision, checkout location and build time.
# (No -no_uuid: dyld refuses a binary without LC_UUID; the linker derives it from the content, so it stays the same.)
set -eu
out="$1/Contents/XPCServices/local.aiilluminati.Keychain.xpc"
mkdir -p "$out/Contents/MacOS"
cp tools/keychain_service/Info.plist "$out/Contents/"
xcrun swiftc -swift-version 5 -O -module-name IlluminatiKeychain -target "$(uname -m)-apple-macos13.0" \
  app/modules/AIAccounts/KeychainWire.swift tools/keychain_service/main.swift \
  -o "$out/Contents/MacOS/IlluminatiKeychain"
codesign --force --options runtime --sign "$2" --keychain "$3" \
  --requirements "=designated => identifier \"local.aiilluminati.Keychain\" and anchor H\"$2\"" "$out"
codesign --verify --strict "$out"
