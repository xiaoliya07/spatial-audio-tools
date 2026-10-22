#!/bin/bash
set -euo pipefail
PROJECT_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
mkdir -p "$PROJECT_ROOT/build/SpecJOC"
SPEC_SOURCES=()
for name in ConversionModel OutputLog ChannelAudioInfo PlaybackTrackMetadata PlaybackSliderValues PlaybackDecodeSession \
    PlaybackEngineWarmup PlaybackPCM PlaybackModel RADecoderModel RASpeakerLayout+Playback ADMObjectTimeline ADMBWFInput ADMVisualizationSession ADMObjectAudio; do
    SPEC_SOURCES+=("$PROJECT_ROOT/Spatial Audio Tools/$name.swift")
done
xcrun swiftc "$PROJECT_ROOT/Spatial Audio Tools/AudioVividDecoder.swift" -O -parse-as-library -swift-version 6 -target arm64-apple-macosx14.0 \
    "$PROJECT_ROOT/Spatial Audio Tools/PlaybackKeyboardBridge.swift" "${SPEC_SOURCES[@]}" "$PROJECT_ROOT/Tests/PlaybackKeyboardSmoke.swift" \
    -o "$PROJECT_ROOT/build/SpecJOC/playback-keyboard-tests"
"$PROJECT_ROOT/build/SpecJOC/playback-keyboard-tests"
