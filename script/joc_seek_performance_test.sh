#!/usr/bin/env bash
set -euo pipefail
PROJECT_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SOURCE="${1:?Provide an E-AC-3 JOC source}"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
mkdir -p "$PROJECT_ROOT/build/JOCSeekPerformance"
SOURCES=()
for name in AC4DecoderOptions ConversionModel OutputLog ChannelAudioInfo PlaybackTrackMetadata PlaybackSliderValues PlaybackDecodeSession \
    PlaybackEngineWarmup PlaybackPCM PlaybackModel RADecoderModel RASpeakerLayout+Playback ADMObjectTimeline ADMBWFInput ADMVisualizationSession ADMObjectAudio; do
    SOURCES+=("$PROJECT_ROOT/Spatial Audio Tools/$name.swift")
done
xcrun swiftc "$PROJECT_ROOT/Spatial Audio Tools/AudioVividDecoder.swift" -O -parse-as-library -swift-version 6 -target arm64-apple-macosx14.0 \
    "${SOURCES[@]}" "$PROJECT_ROOT/Tests/JOCSeekPerformanceSmoke.swift" \
    -o "$PROJECT_ROOT/build/JOCSeekPerformance/joc-seek-performance-tests"
"$PROJECT_ROOT/build/JOCSeekPerformance/joc-seek-performance-tests" "$SOURCE" "$PROJECT_ROOT/build/Spatial Audio Tools.app/Contents/Resources"
