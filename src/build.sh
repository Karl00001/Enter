#!/bin/bash
set -eu
cd "$(dirname "$0")"
mkdir -p ../build
build="$(cd ../build && pwd)"
flags=(-target arm64-apple-macos14.0 -module-cache-path "$build/arm-cache" -swift-version 5)
source sources.sh
bash math.sh arm64
flags+=(-I "$build/math-arm64" "$build/math-arm64/libSwiftMath.a")

# Draw all icon sizes from one set of curves.
mkdir -p "$build/Curve.iconset"
if [[ ! -f "$build/Curve.icns" || Icon.swift -nt "$build/Curve.icns" || ! -f "$build/Curve.iconset/icon_128x128.png" ]]; then
    cp Icon.swift "$build/main.swift"
    swiftc "${flags[@]}" "$build/main.swift" -o "$build/draw"
    "$build/draw" "$build/Curve.iconset"
fi
bash codec.sh
flags+=(-import-objc-header zstd/Bridge.h "$build/Bridge.o" "$build/zstd.o")

if [[ "${1:-}" == --test ]]; then
    python3 ../tests/Fixtures.py "$build/fixtures"
    mkdir -p "$build/Guides"
    cp Guides/*.txt "$build/Guides/"
    swiftc "${flags[@]}" -D TESTING "${sources[@]}" ../tests/OnboardingTests.swift ../tests/EnterTests.swift -o "$build/Check"
    exit
fi

out="${1:-../Enter.app}"
bin="$out/Contents/MacOS"
res="$out/Contents/Resources"
mkdir -p "$bin" "$res/Guides"
cp "$build/Curve.icns" "$res/WhiteCurve.icns"
cp Page.wav "$res/"
ditto "$build/mathFonts.bundle" "$res/mathFonts.bundle"
cp "$build/SwiftMath-LICENSE.txt" "$res/"
cp Info.plist "$out/Contents/"
cp Guides/*.txt "$res/Guides/"
cp zstd/LICENSE "$res/Zstandard-LICENSE.txt"
swiftc "${flags[@]}" -O -whole-module-optimization "${sources[@]}" -o "$bin/Enter"
codesign --force --sign - "$out"
codesign --verify --strict "$out"
