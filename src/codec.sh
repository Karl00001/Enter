#!/bin/bash
set -eu
cd "$(dirname "$0")"
mkdir -p ../build
for unit in zstd Bridge; do
    object="../build/$unit.o"
    if [[ ! -f "$object" || "zstd/$unit.c" -nt "$object" || "zstd/$unit.h" -nt "$object" ]]; then
        clang -target arm64-apple-macos14.0 -O2 -c "zstd/$unit.c" -o "$object"
    fi
done
