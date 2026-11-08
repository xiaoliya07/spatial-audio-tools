#!/usr/bin/env bash
set -euo pipefail
PROJECT_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SOURCE="${1:?Provide an E-AC-3 JOC input}"
IMS="${2:-/Users/lichongxuan/Downloads/Exercise_Content_2-3/AC4IMS.ac4}"
L3="${3:-/Users/lichongxuan/Downloads/Exercise_Content_2-3/AC4L3.mp4}"
L4="${4:-/Users/lichongxuan/Downloads/Exercise_Content_2-3/AC4L4.mp4}"
APP_BUNDLE="${SPATIAL_APP_BUNDLE:-$PROJECT_ROOT/build/Spatial Audio Tools.app}"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
TEST_DIR="$(mktemp -d /tmp/SpatialAtmosQueue.XXXXXX)"
trap 'rm -rf "$TEST_DIR"' EXIT
TEST_BUNDLE="$TEST_DIR/QueueSmoke.app"
mkdir -p "$TEST_BUNDLE/Contents/MacOS" "$TEST_DIR/input" "$TEST_DIR/output" "$TEST_DIR/ac4samples"
for sample in "$IMS" "$L3" "$L4"; do
    test -f "$sample" || { echo "Missing AC-4 integration sample: $sample" >&2; exit 1; }
done
cp "$IMS" "$TEST_DIR/ac4samples/AC4IMS.ac4"
cp "$L3" "$TEST_DIR/ac4samples/AC4L3.mp4"
cp "$L4" "$TEST_DIR/ac4samples/AC4L4.mp4"
ditto "$APP_BUNDLE/Contents/Resources" "$TEST_BUNDLE/Contents/Resources"
cat > "$TEST_BUNDLE/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict><key>CFBundleExecutable</key><string>QueueSmoke</string><key>CFBundleIdentifier</key><string>com.xiaoliya.spatools.queuesmoke</string><key>CFBundlePackageType</key><string>APPL</string></dict></plist>
PLIST
FFMPEG="$TEST_BUNDLE/Contents/Resources/OpenJOC/ffmpeg"
"$FFMPEG" -v error -y -stream_loop -1 -i "$SOURCE" -t 6 -map 0:a:0 -c:a copy -f mp4 "$TEST_DIR/input/a.m4a"
cp "$TEST_DIR/input/a.m4a" "$TEST_DIR/input/b.m4a"
"$FFMPEG" -v error -y -f lavfi -i 'sine=frequency=440:duration=1.25' -ac 2 -c:a pcm_s16le "$TEST_DIR/input/pcm.wav"
cp "$TEST_DIR/input/pcm.wav" "$TEST_DIR/input/pcm.ac4"
"$FFMPEG" -v error -y -i "$TEST_DIR/input/pcm.wav" -c:a aac "$TEST_DIR/input/aac.m4a"
"$FFMPEG" -v error -y -i "$TEST_DIR/input/pcm.wav" -c:a alac "$TEST_DIR/input/alac.m4a"
"$FFMPEG" -v error -y -i "$TEST_DIR/input/pcm.wav" -c:a truehd -strict -2 -f truehd "$TEST_DIR/input/lossless.thd"
printf 'not an audio file' > "$TEST_DIR/input/broken.m4a"
xcrun swiftc -O -parse-as-library -swift-version 6 -target arm64-apple-macosx14.0 \
    "$PROJECT_ROOT/Spatial Audio Tools/ConversionModel.swift" \
    "$PROJECT_ROOT/Spatial Audio Tools/AtmosQueueReordering.swift" \
    "$PROJECT_ROOT/Spatial Audio Tools/PlaylistTrackDragSource.swift" \
    "$PROJECT_ROOT/Spatial Audio Tools/AppMotion.swift" \
    "$PROJECT_ROOT/Spatial Audio Tools/OutputLog.swift" \
    "$PROJECT_ROOT/Spatial Audio Tools/ADMObjectTimeline.swift" \
    "$PROJECT_ROOT/Spatial Audio Tools/ADMBWFInput.swift" \
    "$PROJECT_ROOT/Spatial Audio Tools/AC4DecoderOptions.swift" \
    "$PROJECT_ROOT/Tests/AtmosQueueSmoke.swift" -o "$TEST_BUNDLE/Contents/MacOS/QueueSmoke"
"$TEST_BUNDLE/Contents/MacOS/QueueSmoke" "$TEST_DIR/input" "$TEST_DIR/output" "$TEST_DIR/ac4samples"
