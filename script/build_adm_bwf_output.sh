#!/bin/bash
set -euo pipefail
PROJECT_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BUILD_DIR="${1:-$PROJECT_ROOT/build/ADMBWFOutput}"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
mkdir -p "$BUILD_DIR"

SHARED="$PROJECT_ROOT/EngineSources/Sources/SpecJOC"
SOURCES=(
    "$PROJECT_ROOT/EngineSources/Sources/ADMBWFOutput/CLI.swift"
    "$SHARED/ADMBWFWriter.swift"
    "$SHARED/BitReader.swift"
    "$SHARED/OAMDState.swift"
    "$SHARED/OAMDStructure.swift"
    "$SHARED/PCM24.swift"
)
BINARIES=()
for arch in ${ARCHS:-$(uname -m)}; do
    binary="$BUILD_DIR/admbwfoutput-$arch"
    dirty=false
    [[ -x "$binary" ]] || dirty=true
    for source in "${SOURCES[@]}" "$0"; do
        [[ "$source" -nt "$binary" ]] && dirty=true
    done
    if $dirty; then
        xcrun --sdk macosx swiftc -O -parse-as-library -swift-version 6 \
            -target "$arch-apple-macosx${MACOSX_DEPLOYMENT_TARGET:-14.0}" \
            "${SOURCES[@]}" -o "$binary"
    fi
    BINARIES+=("$binary")
done
if [[ ${#BINARIES[@]} -eq 1 ]]; then
    cp "${BINARIES[0]}" "$BUILD_DIR/admbwfoutput"
else
    xcrun lipo -create "${BINARIES[@]}" -output "$BUILD_DIR/admbwfoutput"
fi
