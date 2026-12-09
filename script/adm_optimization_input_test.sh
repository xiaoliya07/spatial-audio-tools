#!/usr/bin/env bash
set -euo pipefail
PROJECT_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
ADM="${1:?Provide an ADM BWF fixture}"
JOC="${2:?Provide an E-AC-3 JOC fixture}"
L3="${3:?Provide an AC-4 A-JOC L3 fixture}"
L4="${4:?Provide an AC-4 A-JOC L4 fixture}"
IMS="${5:?Provide an AC-4 IMS fixture}"
APP_BUNDLE="${SPATIAL_APP_BUNDLE:-$PROJECT_ROOT/build/Spatial Audio Tools.app}"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
TEST_DIR="$(mktemp -d /tmp/SpatialADMOptimizationInput.XXXXXX)"
trap 'rm -rf "$TEST_DIR"' EXIT
TEST_BUNDLE="$TEST_DIR/InputSmoke.app"
mkdir -p "$TEST_BUNDLE/Contents/MacOS"
ditto "$APP_BUNDLE/Contents/Resources" "$TEST_BUNDLE/Contents/Resources"
cat > "$TEST_BUNDLE/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict><key>CFBundleExecutable</key><string>InputSmoke</string><key>CFBundleIdentifier</key><string>com.xiaoliya.spatools.admoptimizationsmoke</string><key>CFBundlePackageType</key><string>APPL</string></dict></plist>
PLIST
FFMPEG="$TEST_BUNDLE/Contents/Resources/OpenJOC/ffmpeg"
"$FFMPEG" -v error -y -i "$JOC" -t 6 -map 0:a:0 -c:a copy -f mp4 "$TEST_DIR/joc.m4a"
cp "$L3" "$TEST_DIR/l3.ac4"
cp "$L4" "$TEST_DIR/l4.ac4"
"$FFMPEG" -v error -y -f lavfi -i 'sine=frequency=440:duration=1' -ac 2 -c:a pcm_s16le "$TEST_DIR/plain.wav"
xcrun swiftc -O -parse-as-library -swift-version 6 -target arm64-apple-macosx14.0 \
    "$PROJECT_ROOT/Spatial Audio Tools/ConversionModel.swift" \
    "$PROJECT_ROOT/Spatial Audio Tools/OutputLog.swift" \
    "$PROJECT_ROOT/Spatial Audio Tools/AC4DecoderOptions.swift" \
    "$PROJECT_ROOT/Spatial Audio Tools/ADMObjectTimeline.swift" \
    "$PROJECT_ROOT/Spatial Audio Tools/ADMBWFInput.swift" \
    "$PROJECT_ROOT/Spatial Audio Tools/ADMOptimization/ADMOptimizationInput.swift" \
    "$PROJECT_ROOT/Spatial Audio Tools/ADMOptimization/ADMOptimizationRuntime.swift" \
    "$PROJECT_ROOT/Spatial Audio Tools/ADMOptimization/RecoverySession.swift" \
    "$PROJECT_ROOT/Tests/ADMOptimizationInputSmoke.swift" -o "$TEST_BUNDLE/Contents/MacOS/InputSmoke"
"$TEST_BUNDLE/Contents/MacOS/InputSmoke" "$ADM" "$TEST_DIR/joc.m4a" "$TEST_DIR/l3.ac4" "$TEST_DIR/l4.ac4" "$IMS" "$TEST_DIR/plain.wav"
