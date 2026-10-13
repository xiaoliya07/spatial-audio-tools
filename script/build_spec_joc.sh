#!/bin/bash
set -euo pipefail
PROJECT_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SPEC_BUILD_DIR="${1:-$PROJECT_ROOT/build/SpecJOC}"
mkdir -p "$SPEC_BUILD_DIR"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
SPEC_ARCHS="${ARCHS:-$(uname -m)}"
SPEC_BINARIES=()
for spec_arch in $SPEC_ARCHS; do
    spec_binary="$SPEC_BUILD_DIR/specjoc-$spec_arch"
    spec_dirty=false
    [[ -x "$spec_binary" ]] || spec_dirty=true
    for spec_source in "$PROJECT_ROOT"/EngineSources/Sources/SpecJOC/*.swift "$0"; do
        [[ "$spec_source" -nt "$spec_binary" ]] && spec_dirty=true
    done
    if $spec_dirty; then
        xcrun --sdk macosx swiftc -O -parse-as-library -swift-version 6 \
            -target "$spec_arch-apple-macosx${MACOSX_DEPLOYMENT_TARGET:-14.0}" \
            "$PROJECT_ROOT"/EngineSources/Sources/SpecJOC/*.swift -o "$spec_binary"
    fi
    SPEC_BINARIES+=("$spec_binary")
done
if [[ ${#SPEC_BINARIES[@]} -eq 1 ]]; then
    cp "${SPEC_BINARIES[0]}" "$SPEC_BUILD_DIR/specjoc"
else
    xcrun lipo -create "${SPEC_BINARIES[@]}" -output "$SPEC_BUILD_DIR/specjoc"
fi
chmod +x "$SPEC_BUILD_DIR/specjoc"
