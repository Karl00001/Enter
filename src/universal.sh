#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
source sources.sh
mkdir -p ../build/intel
out="${1:-../Enter.app}"
buildIntel(){
    bash math.sh x86_64
    local flags=(-target x86_64-apple-macos14.0 -I ../build/math-x86_64 ../build/math-x86_64/libSwiftMath.a)
    for unit in zstd Bridge; do
        local object="../build/intel/$unit.o"
        if [[ ! -f "$object" || "zstd/$unit.c" -nt "$object" || "zstd/$unit.h" -nt "$object" ]]; then
            clang "${flags[@]}" -O2 -c "zstd/$unit.c" -o "$object"
        fi
    done
    swiftc "${flags[@]}" -module-cache-path ../build/intel/cache -swift-version 5 -import-objc-header zstd/Bridge.h ../build/intel/{Bridge,zstd}.o -O -whole-module-optimization "${sources[@]}" -o ../build/intel/Enter
}
bash math.sh arm64
buildIntel &
intel=$!
bash build.sh "$out"
wait "$intel"
bin="$out/Contents/MacOS/Enter"
lipo -create "$bin" ../build/intel/Enter -output "$bin"
codesign --force --sign - "$out"
codesign --verify --deep --strict "$out"
lipo -info "$bin"
