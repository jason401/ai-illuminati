#!/bin/zsh
set -eu
cd "${0:A:h}/../.."
PREVIEW_DIR=$(mktemp -d /tmp/ai-chat-render.XXXXXX)
trap 'rm -rf "$PREVIEW_DIR"' EXIT
OUTPUT_DIR="${1:-/tmp/ai-chat-previews}"
SOURCES=()
for SOURCE in app/macos/*.swift; do
  [[ "$SOURCE" == app/macos/main.swift ]] && continue
  SOURCES+=("$SOURCE")
done
zsh tools/build_modules.sh "$PREVIEW_DIR/modules" -enable-testing -target "$(uname -m)-apple-macos13.0" -module-cache-path "$PREVIEW_DIR/cache"
xcrun swiftc -swift-version 5 -target "$(uname -m)-apple-macos13.0" -module-cache-path "$PREVIEW_DIR/cache" -I "$PREVIEW_DIR/modules" -o "$PREVIEW_DIR/render" \
  "$PREVIEW_DIR/modules"/lib*.a "${SOURCES[@]}" tools/tests/render_chat.swift tools/tests/search_fixtures.swift
if [[ ${2-} == --replies ]]; then
  for SCENE in late sent; do
    AI_ILLUMINATI_TEST_HOME="$PREVIEW_DIR/$SCENE" CHAT_WIDTH=820 CHAT_HEIGHT=820 CHAT_SIDEBAR=0 CHAT_LANGUAGE=ko \
      "$PREVIEW_DIR/render" "$OUTPUT_DIR/$SCENE" --replies "--$SCENE"
  done
elif [[ ${2-} == --answers-panel ]]; then
  for WIDTH in 1400 1000; do
    AI_ILLUMINATI_TEST_HOME="$PREVIEW_DIR/answers-$WIDTH" CHAT_WIDTH="$WIDTH" CHAT_SIDEBAR=0 CHAT_LANGUAGE=ko \
      "$PREVIEW_DIR/render" "$OUTPUT_DIR/answers-$WIDTH" --digest --answers-panel
  done
elif [[ ${2-} == --todo-goal ]]; then
  for CASE in board review blocked dock legacy; do
    AI_ILLUMINATI_TEST_HOME="$PREVIEW_DIR/todo-$CASE" CHAT_TODO_GOAL="$CASE" CHAT_WIDTH=840 CHAT_SIDEBAR=0 CHAT_LANGUAGE=ko \
      "$PREVIEW_DIR/render" "$OUTPUT_DIR/$CASE"
  done
  AI_ILLUMINATI_TEST_HOME="$PREVIEW_DIR/todo-narrow" CHAT_TODO_GOAL=board CHAT_WIDTH=560 CHAT_SIDEBAR=0 CHAT_LANGUAGE=ko \
    "$PREVIEW_DIR/render" "$OUTPUT_DIR/narrow"
  AI_ILLUMINATI_TEST_HOME="$PREVIEW_DIR/chat-dock" CHAT_WIDTH=840 CHAT_SIDEBAR=0 CHAT_LANGUAGE=ko \
    "$PREVIEW_DIR/render" "$OUTPUT_DIR/ordinary" --progress --goal
elif [[ ${2-} == --goal ]]; then
  # The goal card above the message box and the Goal turns' one-line steps (one build for all): working folded and unfolded, waiting
  # for the user (unfolds by itself), with an approval card (folds by itself), stopped by an error, unfolded in a 480pt window.
  for CASE in "folded 0 - 720" "open 1 - 720" "waiting 0 blocked 720" "approval 1 approval 720" "error 0 error 720" "short 1 - 480"; do
    read NAME OPEN STATE HEIGHT <<< "$CASE"
    AI_ILLUMINATI_TEST_HOME="$PREVIEW_DIR/goal-$NAME" CHAT_GOAL_OPEN="$OPEN" CHAT_GOAL_TURN_OPEN="$([[ $NAME == open ]] && echo 1 || echo 0)" \
      CHAT_GOAL_STATE="$STATE" CHAT_HEIGHT="$HEIGHT" "$PREVIEW_DIR/render" "$OUTPUT_DIR/goal-$NAME" --progress --goal
  done
elif [[ ${2-} == --side-panels ]]; then
  for WIDTH in 1040 1300; do
    for SIDEBAR in 0 1; do
      LABEL="${WIDTH}-sidebar-${SIDEBAR}"
      AI_ILLUMINATI_TEST_HOME="$PREVIEW_DIR/notes-$LABEL" CHAT_WIDTH="$WIDTH" CHAT_SIDEBAR="$SIDEBAR" \
        "$PREVIEW_DIR/render" "$OUTPUT_DIR/notes-$LABEL"
      AI_ILLUMINATI_TEST_HOME="$PREVIEW_DIR/todo-$LABEL" CHAT_WIDTH="$WIDTH" CHAT_SIDEBAR="$SIDEBAR" CHAT_BOARD=info \
        "$PREVIEW_DIR/render" "$OUTPUT_DIR/todo-$LABEL" --projects
    done
  done
elif [[ ${2-} == --toolbar || ${2-} == --fullscreen || ${2-} == --right-panel || ${2-} == --file-links || ${2-} == --right-tabs || ${2-} == --sticky-notes ]]; then
  # The chat window's toolbar is installed only for an app: run the renderer from a throwaway .app bundle (own bundle ID,
  # test home). --fullscreen really enters full screen for a few seconds.
  APP="$PREVIEW_DIR/ChatToolbarPreview.app"
  mkdir -p "$APP/Contents/MacOS"
  cp "$PREVIEW_DIR/render" "$APP/Contents/MacOS/ChatToolbarPreview"
  cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>local.ai-illuminati.chat-toolbar-preview</string>
<key>CFBundleName</key><string>ChatToolbarPreview</string>
<key>CFBundleExecutable</key><string>ChatToolbarPreview</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>LSMinimumSystemVersion</key><string>13.0</string>
<key>NSPrincipalClass</key><string>NSApplication</string>
</dict></plist>
PLIST
  if [[ ${2-} == --fullscreen ]]; then
    # Opened through LaunchServices so it may become the active app: an inactive app's full screen shows no toolbar.
    open -W -n --env AI_ILLUMINATI_TEST_HOME="$PREVIEW_DIR/toolbar" --stdout "$PREVIEW_DIR/out.txt" --stderr "$PREVIEW_DIR/out.txt" \
      "$APP" --args "$OUTPUT_DIR" --fullscreen
    cat "$PREVIEW_DIR/out.txt"
    grep -q '^PASS' "$PREVIEW_DIR/out.txt"
  else
    AI_ILLUMINATI_TEST_HOME="$PREVIEW_DIR/toolbar" "$APP/Contents/MacOS/ChatToolbarPreview" "$OUTPUT_DIR" "${@:2}"
  fi
else
  AI_ILLUMINATI_TEST_HOME="$PREVIEW_DIR/data" "$PREVIEW_DIR/render" "$OUTPUT_DIR" "${@:2}"
fi
