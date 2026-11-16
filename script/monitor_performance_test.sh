#!/usr/bin/env bash
set -euo pipefail
PROJECT_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
TEST_DIR="$(mktemp -d /tmp/SpatialMonitorPerformance.XXXXXX)"
trap 'rm -rf "$TEST_DIR"' EXIT
TEST_APP="$TEST_DIR/MonitorPerformance.app"
mkdir -p "$TEST_APP/Contents/MacOS" "$TEST_APP/Contents/Resources"
cp "$PROJECT_ROOT/Spatial Audio Tools/FBHead.obj" "$TEST_APP/Contents/Resources/"
cat > "$TEST_APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict><key>CFBundleExecutable</key><string>MonitorPerformance</string><key>CFBundleIdentifier</key><string>com.xiaoliya.spatools.monitorperformance</string><key>CFBundlePackageType</key><string>APPL</string></dict></plist>
PLIST
SOURCES=()
for name in AC4DecoderOptions ConversionModel OutputLog ChannelAudioInfo PlaybackTrackMetadata PlaybackSliderValues PlaybackDecodeSession \
    PlaybackEngineWarmup PlaybackPCM PlaybackModel RADecoderModel RASpeakerLayout+Playback \
    ADMObjectTimeline ADMBWFInput ADMVisualizationSession ADMObjectAudio ADMObjectColors \
    SpeakerMonitorLayout SpeakerMonitorViewpoint MonitorCameraTransition SpeakerRoomGeometry MonitorSegmentRenderer SpeakerRoomSceneView RASphericalMonitorSceneView; do
    SOURCES+=("$PROJECT_ROOT/Spatial Audio Tools/$name.swift")
done
xcrun swiftc "$PROJECT_ROOT/Spatial Audio Tools/AudioVividDecoder.swift" -O -parse-as-library -swift-version 6 -target arm64-apple-macosx14.0 \
    "${SOURCES[@]}" "$PROJECT_ROOT/Tests/MonitorPerformanceSmoke.swift" \
    -o "$TEST_APP/Contents/MacOS/MonitorPerformance"
"$TEST_APP/Contents/MacOS/MonitorPerformance" "$@"
