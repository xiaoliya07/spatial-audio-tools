#!/usr/bin/env bash
set -euo pipefail
PROJECT_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
VIVID_BUILD="${1:-$PROJECT_ROOT/.build/AudioVivid}"
VENDOR="$PROJECT_ROOT/EngineSources/Vendor/avs3audio"
mkdir -p "$VIVID_BUILD"
SOURCES=("$PROJECT_ROOT/EngineSources/Sources/AudioVivid/vivid.c"
    "$VENDOR/avs3Decoder/src/"*.c "$VENDOR/libavs3_common/"*.c "$VENDOR/libavs3_debug/"*.c)
if [[ -x "$VIVID_BUILD/vivid" ]] && ! find "$VENDOR" "$PROJECT_ROOT/EngineSources/Sources/AudioVivid" -type f -newer "$VIVID_BUILD/vivid" -print -quit | read -r; then
    exit 0
fi
xcrun clang -arch arm64 -O2 -std=c11 -mmacosx-version-min=14.0 \
    -Wno-pointer-sign -Wno-macro-redefined \
    -I"$VENDOR/avs3Decoder/include" -I"$VENDOR/libavs3_common" -I"$VENDOR/libavs3_debug" \
    "${SOURCES[@]}" -o "$VIVID_BUILD/vivid"
