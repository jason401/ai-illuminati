#!/bin/zsh
# README screenshots (docs/images) from made-up accounts, projects and chats; see tools/render_screenshots.swift.
# Usage: zsh tools/render_screenshots.sh [output folder] [chat|usage|settings|iphone|menubar ...]
set -eu
cd "${0:A:h}/.."
WORK=$(mktemp -d /tmp/ai-screenshots.XXXXXX)
trap 'rm -rf "$WORK"' EXIT
OUTPUT_DIR="${1:-docs/images}"
SOURCES=()
for SOURCE in app/macos/*.swift; do
  [[ "$SOURCE" == app/macos/main.swift ]] && continue
  SOURCES+=("$SOURCE")
done
zsh tools/build_modules.sh "$WORK/modules" -enable-testing -target "$(uname -m)-apple-macos13.0" -module-cache-path "$WORK/cache"
xcrun swiftc -swift-version 5 -target "$(uname -m)-apple-macos13.0" -module-cache-path "$WORK/cache" -I "$WORK/modules" -o "$WORK/render" \
  "$WORK/modules"/lib*.a "${SOURCES[@]}" tools/render_screenshots.swift
mkdir -p "$WORK/data"
AI_ILLUMINATI_TEST_HOME="$WORK/data" "$WORK/render" "${OUTPUT_DIR:A}" "${@:2}"
# Keep only the pixels: drop the PNG's EXIF and the display's color profile (sRGB instead).
/usr/bin/python3 -I - "${OUTPUT_DIR:A}" <<'PY'
import glob, struct, sys, zlib
for path in glob.glob(sys.argv[1] + "/*.png"):
    data = open(path, "rb").read(); out = data[:8]; i = 8
    while i < len(data):
        n, = struct.unpack(">I", data[i:i + 4]); kind = data[i + 4:i + 8]; chunk = data[i:i + 12 + n]
        if kind == b"iCCP": chunk = struct.pack(">I", 1) + b"sRGB\0" + struct.pack(">I", zlib.crc32(b"sRGB\0"))
        elif kind in (b"eXIf", b"tEXt", b"iTXt", b"zTXt", b"tIME", b"cICP"): chunk = b""
        out += chunk; i += 12 + n
    open(path, "wb").write(out)
PY
