#!/usr/bin/env bash
# Optional native-engine rebuild. Ordinary Xcode builds use the pinned runtime.
set -euo pipefail
PROJECT_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
ENGINE_BUILD="$PROJECT_ROOT/build/engines"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
mkdir -p "$ENGINE_BUILD"
GST_RESOURCES="$PROJECT_ROOT/EngineRuntime/DRPCore/Contents/Frameworks/GStreamer.framework/Versions/1_16/Resources"
for name in eac3dec_helper truededecode; do
    FLAGS=()
    if [ "$name" = truededecode ]; then FLAGS+=(-DTRUEHD_DECODER); fi
    xcrun clang -arch x86_64 -O2 -Wall "${FLAGS[@]}" \
        "$PROJECT_ROOT/EngineSources/Sources/DolbyHelper/eac3dec_helper.c" \
        -o "$ENGINE_BUILD/$name" -L"$GST_RESOURCES/lib" -lgstreamer-1.0.0 \
        -mmacosx-version-min=14.0 \
        '-Wl,-rpath,@loader_path/DRPCore/Contents/Frameworks/GStreamer.framework/Versions/1_16/Resources' \
        '-Wl,-rpath,@loader_path/DRPCore/Contents/PlugIns/gst-plugins-libs'
done
/usr/bin/ditto "$PROJECT_ROOT/EngineRuntime/DRPCore" "$ENGINE_BUILD/DRPCore"
printf 'Rebuilt engines: %s\n' "$ENGINE_BUILD"
