#!/bin/zsh
# Plan step H (Eye as a helper app inside the bundle, like ChatGPT's Skydive): a throwaway probe, apart from the real app
# and its build. Builds "AI Illuminati Probe.app" with "Contents/Helpers/Probe Helper.app" (bundle ids
# com.aiilluminati.probe / .probe.helper), signs both with the same local identity build_app.sh uses (ad hoc when it is
# missing: then question 2 cannot be answered), and optionally opens it.
#   zsh tools/eye_helper_probe.sh [OUT] [--open]     (OUT default /tmp/eye-helper-probe)
# Then look at System Settings › Privacy & Security › Screen Recording and Accessibility: is "Probe Helper" listed on
# its own? Build and open again: does the grant hold? The helper's answers go to ~/Library/Logs/AI Illuminati/eye-helper-probe.json.
# Remove the entries afterwards: tccutil reset ScreenCapture com.aiilluminati.probe.helper (and Accessibility).
set -eu
cd "${0:A:h}/.."
OUT=${1:-/tmp/eye-helper-probe}; [[ $OUT == --open ]] && OUT=/tmp/eye-helper-probe
APP="$OUT/AI Illuminati Probe.app"; HELPER="$APP/Contents/Helpers/Probe Helper.app"
BUILD=$(date +%s)
rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS" "$HELPER/Contents/MacOS"
plist() {  # path id name executable
  cat > "$1/Contents/Info.plist" <<P
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>$2</string><key>CFBundleName</key><string>$3</string>
<key>CFBundleExecutable</key><string>$4</string><key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleVersion</key><string>$BUILD</string><key>LSMinimumSystemVersion</key><string>13.0</string>
<key>NSScreenCaptureUsageDescription</key><string>Probe: does a helper app get its own Screen Recording entry?</string>
</dict></plist>
P
}
plist "$APP" com.aiilluminati.probe "AI Illuminati Probe" Probe
plist "$HELPER" com.aiilluminati.probe.helper "Probe Helper" ProbeHelper
xcrun swiftc -swift-version 5 -O -o "$HELPER/Contents/MacOS/ProbeHelper" tools/eye_helper_probe/Helper.swift
xcrun swiftc -swift-version 5 -O -o "$APP/Contents/MacOS/Probe" tools/eye_helper_probe/Parent.swift
IDENTITY="AI Illuminati Local Signing"
if security find-certificate -c "$IDENTITY" >/dev/null 2>&1; then SIGN=$IDENTITY; else SIGN=-; echo "no '$IDENTITY' identity: ad hoc signing" >&2; fi
codesign --force --sign "$SIGN" "$HELPER"
codesign --force --sign "$SIGN" "$APP"
echo "built $APP (signed: $SIGN, build $BUILD)"
[[ " $* " == *" --open "* ]] && open "$APP"
exit 0
