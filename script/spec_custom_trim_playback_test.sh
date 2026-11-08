#!/usr/bin/env bash
set -euo pipefail
PROJECT_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SOURCE="${1:-/Users/lichongxuan/Desktop/MUSIC/Spatial Audio Music/POP/Taylor Swift/Lover/02. Cruel Summer.m4a}"
APP_BUNDLE="${SPATIAL_APP_BUNDLE:-$PROJECT_ROOT/build/Spatial Audio Tools.app}"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
TEST_DIR="$(mktemp -d /tmp/SpatialCustomTrimPlayback.XXXXXX)"
trap 'rm -rf "$TEST_DIR"' EXIT
TEST_APP="$TEST_DIR/CustomTrimPlayback.app"
TEST_RESOURCES="$TEST_APP/Contents/Resources"
mkdir -p "$TEST_APP/Contents/MacOS" "$TEST_RESOURCES/OpenJOC"
# Only the independent object decoder and speaker/metadata dependencies exist.
# In particular, neither CavernRenderer nor OpenJOC/openjoc can be launched.
for resource in SpecJOC DRPCore; do
    ln -s "$APP_BUNDLE/Contents/Resources/$resource" "$TEST_RESOURCES/$resource"
done
cp "$APP_BUNDLE/Contents/Resources/eac3dec_helper" "$TEST_RESOURCES/"
for binary in ffmpeg ffprobe; do
    ln -s "$APP_BUNDLE/Contents/Resources/OpenJOC/$binary" "$TEST_RESOURCES/OpenJOC/$binary"
done
cat > "$TEST_APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict><key>CFBundleExecutable</key><string>CustomTrimPlayback</string><key>CFBundleIdentifier</key><string>com.xiaoliya.spatools.customtrimtest</string><key>CFBundlePackageType</key><string>APPL</string></dict></plist>
PLIST
SOURCES=()
for name in AudioVividDecoder AC4DecoderOptions ConversionModel OutputLog ChannelAudioInfo PlaybackTrackMetadata PlaybackSliderValues \
    PlaybackDecodeSession PlaybackEngineWarmup PlaybackPCM PlaybackModel RADecoderModel RASpeakerLayout+Playback \
    ADMObjectTimeline ADMBWFInput ADMVisualizationSession ADMObjectAudio ADMObjectColors; do
    SOURCES+=("$PROJECT_ROOT/Spatial Audio Tools/$name.swift")
done
xcrun swiftc -O -parse-as-library -swift-version 6 -target arm64-apple-macosx14.0 \
    "${SOURCES[@]}" "$PROJECT_ROOT/Tests/SpecCustomTrimPlaybackSmoke.swift" \
    -o "$TEST_APP/Contents/MacOS/CustomTrimPlayback"
"$TEST_APP/Contents/MacOS/CustomTrimPlayback" "$SOURCE"
