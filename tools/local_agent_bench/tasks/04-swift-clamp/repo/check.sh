set -e
out=$(mktemp -d)
cp ClampTests.swift "$out/main.swift"
swiftc -o "$out/t" Clamp.swift "$out/main.swift"
"$out/t"
