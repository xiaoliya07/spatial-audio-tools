#!/usr/bin/env bash
set -euo pipefail
PROJECT_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP_BUNDLE="${SPATIAL_APP_BUNDLE:-/tmp/SpatialAudioTools-build/Build/Products/Debug/Spatial Audio Tools.app}"
SOURCE_FILE="${1:-/Users/lichongxuan/Desktop/MUSIC/Spatial Audio Music/K-POP/LE SSERAFIM/EASY - EP/02. EASY.m4a}"
TEST_DIR="$(mktemp -d /tmp/SpatialAudioOriginalSmoke.XXXXXX)"
TEST_BUNDLE="$TEST_DIR/Smoke.app"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
test -f "$SOURCE_FILE" || { echo "Provide a real E-AC-3 JOC input as the first argument." >&2; exit 1; }
test -d "$APP_BUNDLE/Contents/Resources/DRPCore" || { echo "Build the Xcode app first." >&2; exit 1; }
mkdir -p "$TEST_BUNDLE/Contents/MacOS" "$TEST_BUNDLE/Contents/Resources"
ditto "$APP_BUNDLE/Contents/Resources" "$TEST_BUNDLE/Contents/Resources"
cat > "$TEST_BUNDLE/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict><key>CFBundleExecutable</key><string>Smoke</string><key>CFBundleIdentifier</key><string>com.xiaoliya.spatools.smoke</string><key>CFBundlePackageType</key><string>APPL</string></dict></plist>
PLIST
FFMPEG="$TEST_BUNDLE/Contents/Resources/OpenJOC/ffmpeg"
"$FFMPEG" -v error -y -i "$SOURCE_FILE" -t 12 -map 0:a:0 -c:a copy -f mp4 "$TEST_DIR/真实 Atmos sample.m4a"
"$FFMPEG" -v error -y -f lavfi -i 'sine=frequency=440:duration=1' -ac 2 -c:a pcm_s16le "$TEST_DIR/rejected.wav"
xcrun swiftc "$PROJECT_ROOT/Spatial Audio Tools/AudioVividDecoder.swift" -parse-as-library -swift-version 6 -target arm64-apple-macosx14.0 \
  "$PROJECT_ROOT/Spatial Audio Tools/ConversionModel.swift" \
  "$PROJECT_ROOT/Spatial Audio Tools/AC4DecoderOptions.swift" \
  "$PROJECT_ROOT/Spatial Audio Tools/PlaybackDecodeSession.swift" \
  "$PROJECT_ROOT/Spatial Audio Tools/PlaybackPCM.swift" \
  "$PROJECT_ROOT/Spatial Audio Tools/PlaybackModel.swift" \
  "$PROJECT_ROOT/Spatial Audio Tools/RADecoderModel.swift" \
  "$PROJECT_ROOT/Spatial Audio Tools/RASpeakerLayout+Playback.swift" \
  "$PROJECT_ROOT/Spatial Audio Tools/PlaybackSliderValues.swift" \
  "$PROJECT_ROOT/Spatial Audio Tools/PlaybackEngineWarmup.swift" \
  "$PROJECT_ROOT/Spatial Audio Tools/ADMObjectTimeline.swift" \
  "$PROJECT_ROOT/Spatial Audio Tools/ADMBWFInput.swift" \
  "$PROJECT_ROOT/Spatial Audio Tools/ADMVisualizationSession.swift" \
  "$PROJECT_ROOT/Spatial Audio Tools/ADMObjectAudio.swift" \
  "$PROJECT_ROOT/Spatial Audio Tools/ChannelAudioInfo.swift" \
  "$PROJECT_ROOT/Spatial Audio Tools/PlaybackTrackMetadata.swift" \
  "$PROJECT_ROOT/Spatial Audio Tools/OutputLog.swift" \
  "$PROJECT_ROOT/Tests/CoreSmoke.swift" -o "$TEST_BUNDLE/Contents/MacOS/Smoke"
"$TEST_BUNDLE/Contents/MacOS/Smoke" "$TEST_DIR/真实 Atmos sample.m4a" "$TEST_DIR/outputs" "$TEST_DIR/rejected.wav"
python3 "$PROJECT_ROOT/script/verify-dolby-stream.py" "$SOURCE_FILE" --app "$APP_BUNDLE" --runs 3 --pace-seconds 10
printf 'Verification outputs: %s\n' "$TEST_DIR/outputs"
