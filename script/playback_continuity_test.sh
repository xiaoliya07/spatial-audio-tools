#!/bin/bash
set -euo pipefail
PROJECT_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SOURCE="${1:-/Users/lichongxuan/Desktop/MUSIC/Spatial Audio Music/K-POP/LE SSERAFIM/EASY - EP/02. EASY.m4a}"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
mkdir -p "$PROJECT_ROOT/build/SpecJOC"
SPEC_SOURCES=()
for name in AC4DecoderOptions ConversionModel OutputLog ChannelAudioInfo PlaybackTrackMetadata PlaybackSliderValues PlaybackDecodeSession \
    PlaybackEngineWarmup PlaybackPCM PlaybackModel RADecoderModel RASpeakerLayout+Playback ADMObjectTimeline ADMBWFInput ADMVisualizationSession ADMObjectAudio; do
    SPEC_SOURCES+=("$PROJECT_ROOT/Spatial Audio Tools/$name.swift")
done
xcrun swiftc "$PROJECT_ROOT/Spatial Audio Tools/AudioVividDecoder.swift" -O -parse-as-library -swift-version 6 -target arm64-apple-macosx14.0 \
    "${SPEC_SOURCES[@]}" "$PROJECT_ROOT/Tests/PlaybackContinuitySmoke.swift" \
    -o "$PROJECT_ROOT/build/SpecJOC/playback-continuity-tests"
"$PROJECT_ROOT/build/SpecJOC/playback-continuity-tests" "$SOURCE" "$PROJECT_ROOT/build/Spatial Audio Tools.app/Contents/Resources"
