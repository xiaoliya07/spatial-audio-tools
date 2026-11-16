#!/usr/bin/env bash
set -euo pipefail
PROJECT_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP_BUNDLE="${SPATIAL_APP_BUNDLE:-/tmp/SpatialAudioTools-build/Build/Products/Debug/Spatial Audio Tools.app}"
SOURCE="${1:-/Users/lichongxuan/Desktop/MUSIC/Spatial Audio Music/K-POP/LE SSERAFIM/EASY - EP/02. EASY.m4a}"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
TEST_DIR="$(mktemp -d /tmp/SpatialAudioADMMonitor.XXXXXX)"
TEST_BUNDLE="$TEST_DIR/ADMMonitorSmoke.app"
mkdir -p "$TEST_BUNDLE/Contents/MacOS"
ditto "$APP_BUNDLE/Contents/Resources" "$TEST_BUNDLE/Contents/Resources"
cp "$PROJECT_ROOT/Spatial Audio Tools/LogicListener.obj" "$TEST_BUNDLE/Contents/Resources/"
cat > "$TEST_BUNDLE/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict><key>CFBundleExecutable</key><string>ADMMonitorSmoke</string><key>CFBundleIdentifier</key><string>com.xiaoliya.spatools.admmonitorsmoke</string><key>CFBundlePackageType</key><string>APPL</string></dict></plist>
PLIST
"$TEST_BUNDLE/Contents/Resources/OpenJOC/ffmpeg" -v error -y -f lavfi -i 'sine=frequency=440:duration=6' -ac 2 -c:a pcm_s16le "$TEST_DIR/no-objects.wav"
"$TEST_BUNDLE/Contents/Resources/OpenJOC/ffmpeg" -v error -y -i "$SOURCE" -t 17 -map 0:a:0 -c:a copy -f mp4 "$TEST_DIR/reference-input.m4a"
"$TEST_BUNDLE/Contents/Resources/OpenJOC/openjoc" export-adm "$TEST_DIR/reference-input.m4a" -o "$TEST_DIR/reference.wav" --adm-policy strict --no-progress
xcrun swiftc "$PROJECT_ROOT/Spatial Audio Tools/AudioVividDecoder.swift" -parse-as-library -swift-version 6 -target arm64-apple-macosx14.0 \
  "$PROJECT_ROOT/Spatial Audio Tools/AC4DecoderOptions.swift" \
  "$PROJECT_ROOT/Spatial Audio Tools/ConversionModel.swift" \
  "$PROJECT_ROOT/Spatial Audio Tools/OutputLog.swift" \
  "$PROJECT_ROOT/Spatial Audio Tools/ChannelAudioInfo.swift" \
  "$PROJECT_ROOT/Spatial Audio Tools/PlaybackTrackMetadata.swift" \
  "$PROJECT_ROOT/Spatial Audio Tools/PlaybackSliderValues.swift" \
  "$PROJECT_ROOT/Spatial Audio Tools/PlaybackDecodeSession.swift" \
  "$PROJECT_ROOT/Spatial Audio Tools/PlaybackEngineWarmup.swift" \
  "$PROJECT_ROOT/Spatial Audio Tools/PlaybackPCM.swift" \
  "$PROJECT_ROOT/Spatial Audio Tools/PlaybackModel.swift" \
  "$PROJECT_ROOT/Spatial Audio Tools/RADecoderModel.swift" \
  "$PROJECT_ROOT/Spatial Audio Tools/RASpeakerLayout+Playback.swift" \
  "$PROJECT_ROOT/Spatial Audio Tools/ADMObjectTimeline.swift" \
  "$PROJECT_ROOT/Spatial Audio Tools/ADMBWFInput.swift" \
  "$PROJECT_ROOT/Spatial Audio Tools/ADMVisualizationSession.swift" \
  "$PROJECT_ROOT/Spatial Audio Tools/ADMObjectAudio.swift" \
  "$PROJECT_ROOT/Spatial Audio Tools/ADMObjectColors.swift" \
  "$PROJECT_ROOT/Spatial Audio Tools/SpeakerMonitorLayout.swift" \
  "$PROJECT_ROOT/Spatial Audio Tools/SpeakerMonitorViewpoint.swift" \
  "$PROJECT_ROOT/Spatial Audio Tools/MonitorCameraTransition.swift" \
  "$PROJECT_ROOT/Spatial Audio Tools/SpeakerRoomGeometry.swift" \
  "$PROJECT_ROOT/Spatial Audio Tools/MonitorSegmentRenderer.swift" \
  "$PROJECT_ROOT/Spatial Audio Tools/SpeakerRoomSceneView.swift" \
  "$PROJECT_ROOT/Tests/ADMMonitorSmoke.swift" -o "$TEST_BUNDLE/Contents/MacOS/ADMMonitorSmoke"
"$TEST_BUNDLE/Contents/MacOS/ADMMonitorSmoke" "$SOURCE" "$TEST_BUNDLE/Contents/Resources" "$TEST_DIR/no-objects.wav" "${SPATIAL_MONITOR_SNAPSHOT_DIR:-$TEST_DIR/rendered}" "$TEST_DIR/reference.wav" "$TEST_DIR/reference-input.m4a"
