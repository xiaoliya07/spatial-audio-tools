#!/usr/bin/env bash
set -euo pipefail
PROJECT_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
SOURCE="${1:-/Users/lichongxuan/Desktop/MUSIC/Spatial Audio Music/K-POP/LE SSERAFIM/EASY - EP/02. EASY.m4a}"
APP_BUNDLE="${SPATIAL_APP_BUNDLE:-$PROJECT_ROOT/build/Spatial Audio Tools.app}"
OUTPUT="${SPATIAL_MONITOR_VIDEO_OUTPUT:-/tmp/SpatialMonitorVideoVerification}"
TEST_DIR="$(mktemp -d /tmp/SpatialMonitorVideoTest.XXXXXX)"
trap 'rm -rf "$TEST_DIR"' EXIT
SOURCES=()
for name in AudioVividDecoder AC4DecoderOptions ConversionModel OutputLog ChannelAudioInfo \
    PlaybackTrackMetadata PlaybackSliderValues PlaybackDecodeSession PlaybackEngineWarmup PlaybackPCM \
    PlaybackModel RADecoderModel RASpeakerLayout+Playback ADMObjectTimeline ADMBWFInput \
    ADMVisualizationSession ADMObjectAudio ADMObjectColors SpeakerMonitorLayout SpeakerMonitorViewpoint \
    MonitorCameraTransition SpeakerRoomGeometry SpeakerRoomSceneView MonitorSegmentRenderer MonitorVideoExportView; do
    SOURCES+=("$PROJECT_ROOT/Spatial Audio Tools/$name.swift")
done
xcrun swiftc -O -parse-as-library -swift-version 6 -target arm64-apple-macosx14.0 \
    "${SOURCES[@]}" "$PROJECT_ROOT/Tests/MonitorVideoExportSmoke.swift" -o "$TEST_DIR/MonitorVideoTest"
"$TEST_DIR/MonitorVideoTest" "$SOURCE" "$APP_BUNDLE/Contents/Resources" "$OUTPUT"
