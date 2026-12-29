#!/bin/zsh
# Counts ChatSidebar redraws (SidebarCount) for docs/aichat-split-measure.md: a fake 200-piece answer, 50 typed letters
# and 20 rows under the pointer, with 20 and 700 chats. Built -O like the app; runs only under a throwaway test home.
# Use: zsh tools/tests/sidebar_redraws.sh [swiftc options]   (another tree: run its own copy of this script)
set -euo pipefail
cd "${0:A:h}/../.."
WORK=$(mktemp -d /tmp/ai-sidebar-redraws.XXXXXX)
trap 'rm -rf "$WORK"' EXIT
OPTIONS=(-O -j"$(sysctl -n hw.perflevel0.logicalcpu 2>/dev/null || echo 4)" "$@")
SOURCES=()
for SOURCE in app/macos/*.swift; do
  [[ "$SOURCE" == app/macos/main.swift ]] && continue
  SOURCES+=("$SOURCE")
done
TARGET=(-target "$(uname -m)-apple-macos13.0" -module-cache-path "$WORK/cache")
zsh tools/build_modules.sh "$WORK/modules" -enable-testing "${OPTIONS[@]}" "${TARGET[@]}"
xcrun swiftc -swift-version 5 "${OPTIONS[@]}" "${TARGET[@]}" -I "$WORK/modules" -o "$WORK/redraws" \
  "$WORK/modules"/lib*.a "${SOURCES[@]}" tools/tests/sidebar_redraws.swift
for CHATS in 20 700; do
  for RUN in 1 2 3; do
    HOME_DIR=$(mktemp -d "$WORK/home.XXXXXX")
    AI_ILLUMINATI_TEST_HOME="$HOME_DIR" AI_ILLUMINATI_SIDEBAR_COUNT=1 "$WORK/redraws" "$CHATS" | sed "s/^/run=$RUN /"
  done
done
