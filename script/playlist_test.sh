#!/usr/bin/env bash
set -euo pipefail
PROJECT_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP_BUNDLE="${SPATIAL_APP_BUNDLE:-/tmp/SpatialAudioTools-build/Build/Products/Debug/Spatial Audio Tools.app}"
TEST_DIR="$(mktemp -d /tmp/SpatialAudioPlaylistSmoke.XXXXXX)"
TEST_BUNDLE="$TEST_DIR/PlaylistSmoke.app"
SOURCE="${1:-/Users/lichongxuan/Desktop/MUSIC/Spatial Audio Music/K-POP/LE SSERAFIM/EASY - EP/02. EASY.m4a}"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
mkdir -p "$TEST_BUNDLE/Contents/MacOS" "$TEST_BUNDLE/Contents/Resources"
ditto "$APP_BUNDLE/Contents/Resources" "$TEST_BUNDLE/Contents/Resources"
cp "$PROJECT_ROOT/Spatial Audio Tools/PlaybackWarmup.ec3" "$TEST_BUNDLE/Contents/Resources/PlaybackWarmup.ec3"
cp "$SOURCE" "$TEST_DIR/filename is not the track title.m4a"
"$TEST_BUNDLE/Contents/Resources/OpenJOC/ffmpeg" -v error -y -i "$SOURCE" -t 4 -map 0:a:0 -c:a copy -f mp4 "$TEST_DIR/short-a.m4a"
cp "$TEST_DIR/short-a.m4a" "$TEST_DIR/short-b.m4a"
cat > "$TEST_BUNDLE/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict><key>CFBundleExecutable</key><string>PlaylistSmoke</string><key>CFBundleIdentifier</key><string>com.xiaoliya.spatools.playlistsmoke</string><key>CFBundlePackageType</key><string>APPL</string></dict></plist>
PLIST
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
  "$PROJECT_ROOT/Tests/PlaylistSmoke.swift" -o "$TEST_BUNDLE/Contents/MacOS/PlaylistSmoke"
"$TEST_BUNDLE/Contents/MacOS/PlaylistSmoke" "$SOURCE" "$TEST_DIR/filename is not the track title.m4a" "$TEST_DIR/short-a.m4a" "$TEST_DIR/short-b.m4a"
