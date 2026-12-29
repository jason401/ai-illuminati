#!/bin/zsh
# Builds the illuminati-agent terminal command into OUT (default /tmp/illuminati-agent): main.swift with the only
# modules it needs (AIRuntime, AIWorkspace for the file bridge, and what they import, built the way tools/build_modules.sh builds them). main.swift is
# compiled by its absolute path: its #filePath finds app/resources/workspace_mcp.py.
# Use: zsh tools/illuminati_agent/build.sh [OUT]   → OUT/illuminati-agent
set -eu
cd "${0:A:h}/../.."
OUT=${1:-/tmp/illuminati-agent}
mkdir -p "$OUT/modules"; OUT=${OUT:A}
for NAME in AILocalization AIAccounts AIRuntime AIWorkspace; do
  xcrun swiftc -swift-version 5 -O -parse-as-library -module-name $NAME -emit-module -emit-module-path "$OUT/modules/$NAME.swiftmodule" \
    -emit-library -static -o "$OUT/modules/lib$NAME.a" -I "$OUT/modules" app/modules/$NAME/**/*.swift(-.N)
done
xcrun swiftc -swift-version 5 -O -I "$OUT/modules" "$OUT"/modules/lib{AILocalization,AIAccounts,AIModels,AIRuntime,AIWorkspace}.a "$PWD/tools/illuminati_agent/main.swift" -o "$OUT/illuminati-agent"
echo "$OUT/illuminati-agent"
