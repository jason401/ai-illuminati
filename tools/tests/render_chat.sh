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
if [[ ${2-} == --answers-panel ]]; then
  for WIDTH in 1400 1000; do
    AI_ILLUMINATI_TEST_HOME="$PREVIEW_DIR/answers-$WIDTH" CHAT_WIDTH="$WIDTH" CHAT_SIDEBAR=0 CHAT_LANGUAGE=ko \
      "$PREVIEW_DIR/render" "$OUTPUT_DIR/answers-$WIDTH" --digest --answers-panel
  done
elif [[ ${2-} == --goal ]]; then
  # The goal card above the message box and the Goal turns' one-line steps, folded and unfolded, working and paused (one build for all four).
  for OPEN in 0 1; do
    for PAUSED in 0 1; do
      AI_ILLUMINATI_TEST_HOME="$PREVIEW_DIR/goal-$OPEN-$PAUSED" CHAT_GOAL_OPEN="$OPEN" CHAT_GOAL_TURN_OPEN="$OPEN" CHAT_GOAL_PAUSED="$PAUSED" \
        "$PREVIEW_DIR/render" "$OUTPUT_DIR/goal-open$OPEN-paused$PAUSED" --progress --goal
    done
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
else
  AI_ILLUMINATI_TEST_HOME="$PREVIEW_DIR/data" "$PREVIEW_DIR/render" "$OUTPUT_DIR" "${@:2}"
fi
