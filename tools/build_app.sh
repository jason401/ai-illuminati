#!/bin/zsh
# Build/sign a candidate without touching the running installation.
# --stage: build only. No option: build, then open candidate for one-time migration.
# --install-staged: compatibility bridge for the pre-0.2 updater (idle check done by it).
cd "${0:A:h}/.." || exit 1
APP="AI Illuminati.app"
STAGED="AI Illuminati.update.app"
LOG="app-build.log"
MODE="${1:-}"
SIGNING_NAME="AI Illuminati Local Signing"
KEYCHAIN="$HOME/Library/Keychains/login.keychain-db"

# Build never modifies or terminates the running installation.
if [[ "$MODE" == "--install-staged" ]]; then
  # Keep the old updater working on Macs that have not migrated yet. Its first swap
  # stays at the old path; the new app then migrates itself using its own idle check.
  CANDIDATE="$PWD/$STAGED"
  CURRENT="$PWD/$APP"
  SUPPORT="$HOME/Library/Application Support/AI Illuminati"
  mkdir -p "$SUPPORT/updates"
  nohup /usr/bin/python3 "$CANDIDATE/Contents/Resources/install_app.py" \
    --legacy --staged "$CANDIDATE" --current "$CURRENT" --target "$CURRENT" \
    --support "$SUPPORT" --token "$(uuidgen)" \
    </dev/null >>"$SUPPORT/updates/install.log" 2>&1 &!
  exit 0
fi
if [[ "$MODE" != "" && "$MODE" != "--stage" ]]; then
  echo "Usage: zsh tools/build_app.sh [--stage]"
  exit 1
fi

SIGNING_ID=$(security find-identity -v -p codesigning "$KEYCHAIN" | awk -v name="$SIGNING_NAME" 'index($0, "\"" name "\"") {print $2; exit}')
if [[ -z "$SIGNING_ID" ]]; then
  echo "Local signing identity required."
  echo "Run once: zsh tools/setup_signing.sh"
  echo "The installed app is unchanged. Ad-hoc signing will not be used."
  exit 1
fi

OUT="$STAGED"
rm -rf "$OUT"
# "[n/m] name" before each stage: the app shows it under the current step (project_run).
echo "[1/5] Prepare a candidate (the running app is unchanged)"

echo "[2/5] Compile the app"
python3 -B tools/embed_coordinator_skill.py --check || exit 1
mkdir -p "$OUT/Contents/MacOS"
ARCH="$(uname -m)"
# Modules (app/modules) first, each on its own; the app links them in, so nothing extra goes into the bundle.
MODULES="$(mktemp -d)"
if ! zsh tools/build_modules.sh "$MODULES" -O -target "$ARCH-apple-macos13.0" >"$LOG" 2>&1 \
   || ! xcrun swiftc -swift-version 5 -O -target "$ARCH-apple-macos13.0" \
      -framework Cocoa -framework SwiftUI -framework ServiceManagement -framework Security -framework UserNotifications -framework WebKit \
      -I "$MODULES" -o "$OUT/Contents/MacOS/AIIlluminati.new" app/macos/*.swift "$MODULES"/lib*.a >>"$LOG" 2>&1; then
  rm -rf "$MODULES"
  echo "Build failed (app-build.log):"
  cat "$LOG"
  exit 1
fi
rm -rf "$MODULES"
mkdir -p "$OUT/Contents/Resources"
# One folder per supported language, so macOS lists the app under Language & Region → Applications.
for lang in en ko; do
  mkdir -p "$OUT/Contents/Resources/$lang.lproj"
  printf '"CFBundleDisplayName" = "AI Illuminati";\n' > "$OUT/Contents/Resources/$lang.lproj/InfoPlist.strings"
done
echo "[3/5] Helpers"
# A helper that fails to copy stops the build: a bundle without install_app.py fails at the updater's Prepare.
if ! cp app/resources/workspace_mcp.py app/resources/project_process.py app/resources/local_models.json app/resources/mlx_cluster.py app/resources/mlx_stream.py app/resources/searxng_helper.py tools/install_app.py THIRD_PARTY_NOTICES.md LICENSE "$OUT/Contents/Resources/" \
   || ! rsync -a --exclude __pycache__ app/resources/mlx_image "$OUT/Contents/Resources/" \
   || ! rsync -a --exclude __pycache__ app/resources/mlx_eye "$OUT/Contents/Resources/" \
   || ! cp -R app/resources/skills "$OUT/Contents/Resources/"; then
  echo "Copying the helpers failed."
  exit 1
fi
# mlx_image is the picture engine, mlx_eye the ModelHub screen engine; mlx_cluster.py runs both.
# Paper projects: the template and the scripts create_project copies, and the paper_check the app runs after an answer.
mkdir -p "$OUT/Contents/Resources/paper"
if ! cp -R tools/paper/template "$OUT/Contents/Resources/paper/template" \
   || ! cp tools/paper/paper_check.py tools/paper/cite_evidence.py tools/paper/data_manifest.py tools/paper/ieee_reference.py tools/paper/bib_sync.py "$OUT/Contents/Resources/paper/"; then
  echo "Copying the paper template failed."
  exit 1
fi
if ! xcrun swiftc -swift-version 5 -O -o "$OUT/Contents/Resources/WorkspaceDocument" tools/workspace_document.swift >>"$LOG" 2>&1; then
  cat "$LOG"
  exit 1
fi
if ! xcrun swiftc -swift-version 5 -O -o "$OUT/Contents/Resources/InstallBridge" tools/install_bridge.swift >>"$LOG" 2>&1; then
  cat "$LOG"
  exit 1
fi
echo "[4/5] App icon"
# App icon: the menu bar mark drawn large by app/macos/Icon.swift.
ICON_TMP="$(mktemp -d)"
if ! xcrun swiftc -swift-version 5 -O -o "$ICON_TMP/MakeIcon" app/macos/Icon.swift tools/make_icon.swift >>"$LOG" 2>&1 \
   || ! "$ICON_TMP/MakeIcon" "$ICON_TMP/AppIcon.iconset" >>"$LOG" 2>&1 \
   || ! iconutil -c icns "$ICON_TMP/AppIcon.iconset" -o "$OUT/Contents/Resources/AppIcon.icns" >>"$LOG" 2>&1; then
  rm -rf "$ICON_TMP"
  cat "$LOG"
  exit 1
fi
rm -rf "$ICON_TMP"
mv -f "$OUT/Contents/MacOS/AIIlluminati.new" "$OUT/Contents/MacOS/AIIlluminati"

cat > "$OUT/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>AIIlluminati</string>
<key>CFBundleIdentifier</key><string>local.aiilluminati</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundleName</key><string>AI Illuminati</string>
<key>CFBundleDisplayName</key><string>AI Illuminati</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleVersion</key><string>$(git rev-list --count HEAD)</string>
<key>AISourceRevision</key><string>$(git rev-parse HEAD)</string>
<key>AIUpdateChannel</key><string>$(git rev-parse --abbrev-ref HEAD)</string>
<key>CFBundleShortVersionString</key><string>0.3.0</string>
<key>CFBundleDevelopmentRegion</key><string>en</string>
<key>CFBundleLocalizations</key><array><string>en</string><string>ko</string></array>
<key>LSMinimumSystemVersion</key><string>13.0</string>
<key>LSUIElement</key><true/>
<key>NSLocalNetworkUsageDescription</key><string>Two Macs joined by a Thunderbolt cable run one MLX model together. 두 Mac을 Thunderbolt 케이블로 이어 MLX 모델 하나를 같이 돌려요.</string>
</dict></plist>
PLIST

# The existing updater also enters here. Keep the optional build outside the
# main bundle, binding only its input fingerprint to this signed candidate.
if cp tools/companion.py "$OUT/Contents/Resources/"; then
  AI_SIGNER="$SIGNING_ID" /usr/bin/python3 -IB tools/companion.py stage "$PWD" "$PWD/$OUT" ||
    echo '{"failed":true}' > "$OUT/Contents/Resources/companion.json"
fi

# The same four files install_app.py's verify requires; check here so a bad bundle never reaches Prepare.
for resource in workspace_mcp.py WorkspaceDocument install_app.py InstallBridge; do
  if [[ ! -f "$OUT/Contents/Resources/$resource" ]]; then
    echo "Missing bundled resource: $resource"
    exit 1
  fi
done

echo "[5/5] Sign"
# Pin the designated requirement to a persistent certificate, rather than each build's hash.
REQUIREMENT="=designated => identifier \"local.aiilluminati\" and anchor H\"$SIGNING_ID\""
if ! codesign --force --sign "$SIGNING_ID" --keychain "$KEYCHAIN" \
      --requirements "$REQUIREMENT" "$OUT" >>"$LOG" 2>&1; then
  echo "Signing failed. See app-build.log."
  exit 1
fi
if ! codesign --verify --strict "$OUT" >>"$LOG" 2>&1; then
  echo "Signature verification failed."
  exit 1
fi

echo "Built $(date)" >>"$LOG"
echo "Candidate ready: $OUT"
if [[ -z "$MODE" ]]; then
  echo "Finish active work and quit the existing app first. The candidate migrates to its installation location."
  # Explicit developer action; the prepared app migrates itself on first launch.
  APP_PATH="$(pwd)/$OUT"
  (cd / && env -u PWD -u OLDPWD open -n "$APP_PATH") || exit 1
fi
