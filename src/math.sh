# The only linked typesetter is a pinned, offline SwiftMath build.
set -eu
arch=$1
build="$(cd ../build && pwd)"
module="$build/math-$arch"
vendor="$build/SwiftMath"
if [ ! -d "$vendor" ]; then
    git clone --depth 1 --branch 1.8.1 https://github.com/mgriebling/SwiftMath.git "$vendor"
fi
test "$(git -C "$vendor" rev-parse HEAD)" = 404bdc709e43d0940e27969db0d98adc6ff39c4b
src="$vendor/Sources/SwiftMath"
mkdir -p "$module"
if [[ ! -f "$module/libSwiftMath.a" || math.sh -nt "$module/libSwiftMath.a" ]]; then
    echo 'import Foundation; extension Bundle { static var module: Bundle { .main } }' > "$module/Resources.swift"
    find "$src" -name "*.swift" -print0 | xargs -0 swiftc -module-name SwiftMath -target "$arch-apple-macos14.0" \
        -module-cache-path "$module/cache" -parse-as-library -swift-version 5 -O -whole-module-optimization \
        -emit-module -emit-module-path "$module/SwiftMath.swiftmodule" -emit-library -static \
        -o "$module/libSwiftMath.a" "$module/Resources.swift"
fi
if [ "$arch" = arm64 ]; then
    dest="$build/mathFonts.bundle"
    mkdir -p "$dest"
    cp "$src/mathFonts.bundle/"{latinmodern-math.otf,latinmodern-math.plist,LICENSE,GUST-FONT-LICENSE.txt} "$dest/"
    cp "$vendor/LICENSE" "$build/SwiftMath-LICENSE.txt"
fi
