#!/usr/bin/env bash
set -euo pipefail
PROJECT_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
SOURCE="${1:-/Users/lichongxuan/Desktop/MUSIC/Spatial Audio Music/K-POP/LE SSERAFIM/EASY - EP/02. EASY.m4a}"
APP_BUNDLE="${SPATIAL_APP_BUNDLE:-$PROJECT_ROOT/build/Spatial Audio Tools.app}"
OUTPUT="${SPATIAL_MONITOR_VIDEO_OUTPUT:-/tmp/SpatialMonitorVideoVerification}"
TEST_DIR="$(mktemp -d /tmp/SpatialMonitorVideoTest.XXXXXX)"
trap 'rm -rf "$TEST_DIR"' EXIT
TEST_APP="$TEST_DIR/MonitorVideoTest.app"
mkdir -p "$TEST_APP/Contents/MacOS" "$TEST_APP/Contents/Resources"
cp "$PROJECT_ROOT/Spatial Audio Tools/FBHead.obj" "$PROJECT_ROOT/Spatial Audio Tools/LogicListener.obj" "$TEST_APP/Contents/Resources/"
cat > "$TEST_APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict><key>CFBundleExecutable</key><string>MonitorVideoTest</string><key>CFBundleIdentifier</key><string>com.xiaoliya.spatools.monitorvideotest</string><key>CFBundlePackageType</key><string>APPL</string></dict></plist>
PLIST
SOURCES=()
for name in AudioVividDecoder AC4DecoderOptions ConversionModel OutputLog ChannelAudioInfo \
    PlaybackTrackMetadata PlaybackSliderValues PlaybackDecodeSession PlaybackEngineWarmup PlaybackPCM \
    PlaybackModel RADecoderModel RASpeakerLayout+Playback ADMObjectTimeline ADMBWFInput \
    ADMVisualizationSession ADMObjectAudio ADMObjectColors SpeakerMonitorLayout SpeakerMonitorViewpoint \
    MonitorCameraTransition SpeakerRoomGeometry SpeakerRoomSceneView MonitorSegmentRenderer AppMotion FileImportDropTarget \
    WorkspaceNavigation WorkspaceModuleLogoPattern WorkspacePlaybackBackground WorkspacePanelSurface \
    DecoderOutputLogView PlaybackArtworkBackground MonitorVideoExportView; do
    SOURCES+=("$PROJECT_ROOT/Spatial Audio Tools/$name.swift")
done
OPTIMIZATION="-O"
if [[ "${SPATIAL_EXPORT_STYLE_ONLY:-0}" == "1" ]]; then OPTIMIZATION="-Onone"; fi
xcrun swiftc "$OPTIMIZATION" -parse-as-library -swift-version 6 \
    -enable-upcoming-feature NonisolatedNonsendingByDefault -target arm64-apple-macosx14.0 \
    "${SOURCES[@]}" "$PROJECT_ROOT/Tests/MonitorVideoExportSmoke.swift" -o "$TEST_APP/Contents/MacOS/MonitorVideoTest"
"$TEST_APP/Contents/MacOS/MonitorVideoTest" "$SOURCE" "$APP_BUNDLE/Contents/Resources" "$OUTPUT"
