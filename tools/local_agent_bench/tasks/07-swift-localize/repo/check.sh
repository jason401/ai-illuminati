set -e
out=$(mktemp -d)
cp BannerTests.swift "$out/main.swift"
swiftc -o "$out/t" Language.swift Banner.swift "$out/main.swift"
"$out/t"
# both texts go through L()
[ $(grep -c 'L(' Banner.swift) -ge 2 ]
