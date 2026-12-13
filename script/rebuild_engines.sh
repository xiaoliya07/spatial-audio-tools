#!/usr/bin/env bash
# Optional native-engine rebuild. Ordinary Xcode builds use the pinned runtime.
set -euo pipefail
PROJECT_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DOTNET_BIN="${DOTNET_BIN:-$HOME/.dotnet/dotnet}"
ENGINE_BUILD="$PROJECT_ROOT/build/engines"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
test -x "$DOTNET_BIN" || { echo 'Set DOTNET_BIN to a .NET SDK with NativeAOT support.' >&2; exit 1; }
mkdir -p "$ENGINE_BUILD/CavernRenderer"
"$DOTNET_BIN" publish "$PROJECT_ROOT/EngineSources/Sources/CavernRenderer/CavernRenderer.csproj" \
    -c Release -r osx-arm64 --self-contained true -o "$ENGINE_BUILD/CavernRenderer"
SDK_VERSION="$(xcrun --show-sdk-version)"
RENDERER="$ENGINE_BUILD/CavernRenderer/CavernRenderer"
xcrun vtool -set-build-version macos 14.0 "$SDK_VERSION" -replace -output "$RENDERER.minos" "$RENDERER"
mv "$RENDERER.minos" "$RENDERER"
chmod +x "$RENDERER"
codesign --force --sign - "$RENDERER"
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
/usr/bin/ditto "$PROJECT_ROOT/EngineRuntime/OpenJOC" "$ENGINE_BUILD/OpenJOC"
printf 'Rebuilt engines: %s\n' "$ENGINE_BUILD"
