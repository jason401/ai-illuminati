#!/bin/zsh
# Independent build & sign script for Eye of Providence (/Applications/Eye of Providence.app).
# Zero references to AI Illuminati's app/ or tools/build_modules.sh.
# Usage: zsh apps/eye-of-providence/tools/build.sh [--stage | --install]
set -euo pipefail
cd "${0:A:h}/.."

MODE="${1:---stage}"
if [[ "$MODE" != "--stage" && "$MODE" != "--install" ]]; then
  echo "Usage: zsh apps/eye-of-providence/tools/build.sh [--stage | --install]" >&2
  exit 1
fi

APP_NAME="Eye of Providence.app"
BUNDLE_ID="local.aiilluminati.eyeofprovidence"
EXECUTABLE="EyeOfProvidence"
SIGNING_NAME="AI Illuminati Local Signing"
KEYCHAIN="$HOME/Library/Keychains/login.keychain-db"
BUILD_DIR="$PWD/build"
OUT="$BUILD_DIR/$APP_NAME"
LOG="$BUILD_DIR/build.log"
mkdir -p "$BUILD_DIR"

SIGNING_ID=$(security find-identity -v -p codesigning "$KEYCHAIN" | awk -v name="$SIGNING_NAME" 'index($0, "\"" name "\"") {print $2; exit}')
if [[ -z "$SIGNING_ID" ]]; then
  echo "Local signing identity \"$SIGNING_NAME\" required in login keychain." >&2
  echo "Ad-hoc signing will not be used (breaks macOS TCC persistence and ModelHub peer verification)." >&2
  exit 1
fi

rm -rf "$OUT"
mkdir -p "$OUT/Contents/MacOS" "$OUT/Contents/Resources"

echo "[1/4] Compile Eye of Providence"
ARCH="$(uname -m)"
SOURCES=(Sources/**/*.swift(N))
if (( ${#SOURCES} == 0 )); then
  echo "No Swift sources found under Sources/" >&2
  exit 1
fi
if ! xcrun swiftc -swift-version 5 -O -target "$ARCH-apple-macos14.0" \
    -framework Cocoa -framework SwiftUI -framework Security -framework UserNotifications \
    -framework ScreenCaptureKit -framework Vision -framework AVFoundation -framework Speech -framework Carbon \
    -o "$OUT/Contents/MacOS/$EXECUTABLE" "${SOURCES[@]}" >"$LOG" 2>&1; then
  echo "Build failed (see $LOG):" >&2
  cat "$LOG" >&2
  exit 1
fi

echo "[2/4] Bundle resources & localizations"
cp Resources/eye_keymap.json "$OUT/Contents/Resources/"
for lang in en ko; do
  mkdir -p "$OUT/Contents/Resources/$lang.lproj"
  printf '"CFBundleDisplayName" = "Eye of Providence";\n"CFBundleName" = "The Eye";\n' \
    > "$OUT/Contents/Resources/$lang.lproj/InfoPlist.strings"
done

echo "[3/4] Render app icon"
ICON_TMP="$(mktemp -d)"
if ! xcrun swiftc -swift-version 5 -O -o "$ICON_TMP/MakeEyeIcon" Sources/App/EyeIcon.swift tools/make_icon.swift >>"$LOG" 2>&1 \
   || ! "$ICON_TMP/MakeEyeIcon" "$ICON_TMP/AppIcon.iconset" >>"$LOG" 2>&1 \
   || ! iconutil -c icns "$ICON_TMP/AppIcon.iconset" -o "$OUT/Contents/Resources/AppIcon.icns" >>"$LOG" 2>&1; then
  rm -rf "$ICON_TMP"
  echo "Icon build failed (see $LOG):" >&2
  cat "$LOG" >&2
  exit 1
fi
rm -rf "$ICON_TMP"

BUILD_VER="$(git rev-list --count HEAD 2>/dev/null || echo 1)"
REV="$(git rev-parse HEAD 2>/dev/null || echo dev)"

INPUTS="${EYE_BUILD_INPUTS:-}"
if [[ -n "$INPUTS" && ! "$INPUTS" =~ '^[0-9a-f]{64}$' ]]; then exit 1; fi
cat > "$OUT/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>$EXECUTABLE</string>
<key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundleName</key><string>The Eye</string>
<key>CFBundleDisplayName</key><string>Eye of Providence</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleVersion</key><string>$BUILD_VER</string>
<key>EyeSourceRevision</key><string>$REV</string>
<key>EyeBuildInputs</key><string>$INPUTS</string>
<key>CFBundleShortVersionString</key><string>0.1.0</string>
<key>CFBundleDevelopmentRegion</key><string>en</string>
<key>CFBundleLocalizations</key><array><string>en</string><string>ko</string></array>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>LSUIElement</key><true/>
<key>NSMicrophoneUsageDescription</key><string>Eye of Providence writes down a goal you say, on this Mac only. Eye of Providence가 말로 받은 할 일을 이 Mac 안에서 받아 적어요.</string>
<key>NSSpeechRecognitionUsageDescription</key><string>Eye of Providence turns what you say into a goal with Apple's on-device transcription. Eye of Providence가 Mac 안의 받아쓰기로 말을 할 일로 바꿔요.</string>
</dict></plist>
PLIST

echo "[4/4] Sign (Hardened Runtime + pinned certificate)"
REQUIREMENT="=designated => identifier \"$BUNDLE_ID\" and anchor H\"$SIGNING_ID\""
# The hardened runtime blocks the microphone unless the app asks for it here (speech goals need it).
ENTITLEMENTS="$BUILD_DIR/entitlements.plist"
cat > "$ENTITLEMENTS" <<ENT
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>com.apple.security.device.audio-input</key><true/>
</dict></plist>
ENT
if ! codesign --force --options runtime --entitlements "$ENTITLEMENTS" --sign "$SIGNING_ID" --keychain "$KEYCHAIN" \
      --requirements "$REQUIREMENT" "$OUT" >>"$LOG" 2>&1; then
  echo "Signing failed (see $LOG):" >&2
  cat "$LOG" >&2
  exit 1
fi
if ! codesign --verify --strict --deep "$OUT" >>"$LOG" 2>&1; then
  echo "Signature verification failed (see $LOG):" >&2
  cat "$LOG" >&2
  exit 1
fi

echo "Built & signed: $OUT"
codesign -dr - "$OUT" 2>&1 | head -n 5

if [[ "$MODE" == "--install" ]]; then
  DEST="/Applications"
  if [[ -d "$HOME/Applications/$APP_NAME" && ! -e "$DEST/$APP_NAME" ]]; then
    DEST="$HOME/Applications"
  fi
  TARGET="$DEST/$APP_NAME"
  STAGING="$DEST/.Eye of Providence.staging.$$.app"
  if pgrep -x "$EXECUTABLE" >/dev/null 2>&1; then
    echo "Stopping running Eye of Providence before atomic install..."
    pkill -TERM -x "$EXECUTABLE" || true
    for _ in {1..30}; do
      pgrep -x "$EXECUTABLE" >/dev/null 2>&1 || break
      sleep 0.1
    done
  fi
  rm -rf "$STAGING"
  ditto "$OUT" "$STAGING"
  # Check the copy before it replaces anything; the old app is kept until the new one checks out in place.
  if ! codesign --verify --strict --deep "$STAGING"; then
    rm -rf "$STAGING"
    echo "Install failed: the staged copy does not verify; the installed app is unchanged." >&2
    exit 1
  fi
  BACKUP=""
  # Put the old app back first, whatever else fails (also on Ctrl-C between the two moves).
  restore() {
    if [[ -n "$BACKUP" && -d "$BACKUP" ]]; then
      rm -rf "$TARGET" 2>/dev/null || true
      mv "$BACKUP" "$TARGET" || echo "Could not put the old app back; it is at $BACKUP" >&2
    fi
    rm -rf "$STAGING" 2>/dev/null || true
  }
  trap 'restore; exit 130' INT TERM HUP
  if [[ -d "$TARGET" ]]; then
    BACKUP="$DEST/.Eye of Providence.backup.$$.app"
    rm -rf "$BACKUP"
    mv "$TARGET" "$BACKUP"
  fi
  if mv "$STAGING" "$TARGET" && codesign --verify --strict --deep "$TARGET"; then
    trap - INT TERM HUP
    if [[ -n "$BACKUP" ]]; then rm -rf "$BACKUP" || true; fi
  else
    restore
    trap - INT TERM HUP
    echo "Install failed; the previous app is back in place." >&2
    exit 1
  fi
  echo "Installed: $TARGET"
  # The Eye talks only to an AI Illuminati signed with this very certificate: say so now, not when it fails to connect.
  for MAIN in "/Applications/AI Illuminati.app" "$HOME/Applications/AI Illuminati.app"; do
    [[ -d "$MAIN" ]] || continue
    MAIN_ANCHOR=$(codesign -d -r- "$MAIN" 2>&1 | sed -nE 's/.*identifier "local\.aiilluminati" and (anchor|certificate root =) H"([0-9a-fA-F]{40})".*/\2/p' | head -n 1 || true)
    if [[ "${MAIN_ANCHOR:u}" != "${SIGNING_ID:u}" ]]; then
      echo "Warning: $MAIN is not signed with this \"$SIGNING_NAME\" certificate; the Eye will not connect to it." >&2
      echo "Install AI Illuminati again from this Mac so both apps share one signature." >&2
    fi
    break
  done
fi
