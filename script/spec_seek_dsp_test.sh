#!/usr/bin/env bash
set -euo pipefail
PROJECT_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SOURCE="${1:-/Users/lichongxuan/Desktop/MUSIC/Spatial Audio Music/K-POP/LE SSERAFIM/EASY - EP/02. EASY.m4a}"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
mkdir -p "$PROJECT_ROOT/build/JOCSeekPerformance"
SOURCES=()
for path in "$PROJECT_ROOT"/EngineSources/Sources/SpecJOC/*.swift; do
    [[ "$(basename "$path")" == CLI.swift ]] || SOURCES+=("$path")
done
xcrun swiftc -O -parse-as-library -swift-version 6 "${SOURCES[@]}" \
    "$PROJECT_ROOT/Tests/SpecSeekDSPSmoke.swift" -o "$PROJECT_ROOT/build/JOCSeekPerformance/spec-seek-dsp-tests"
"$PROJECT_ROOT/build/JOCSeekPerformance/spec-seek-dsp-tests" "$SOURCE"
xcrun swiftc "$PROJECT_ROOT/Spatial Audio Tools/AudioVividDecoder.swift" -O -parse-as-library -swift-version 6 \
    "$PROJECT_ROOT/Spatial Audio Tools/AC4DecoderOptions.swift" \
    "$PROJECT_ROOT/Spatial Audio Tools/ConversionModel.swift" \
    "$PROJECT_ROOT/Spatial Audio Tools/OutputLog.swift" \
    "$PROJECT_ROOT/Spatial Audio Tools/ChannelAudioInfo.swift" \
    "$PROJECT_ROOT/Spatial Audio Tools/ADMObjectTimeline.swift" \
    "$PROJECT_ROOT/Spatial Audio Tools/ADMBWFInput.swift" \
    "$PROJECT_ROOT/Spatial Audio Tools/RASpeakerLayout+Playback.swift" \
    "$PROJECT_ROOT/Spatial Audio Tools/PlaybackDecodeSession.swift" \
    "$PROJECT_ROOT/Spatial Audio Tools/RADecoderModel.swift" \
    "$PROJECT_ROOT/Tests/PCMSpeakerSeekSmoke.swift" -o "$PROJECT_ROOT/build/JOCSeekPerformance/pcm-speaker-seek-tests"
"$PROJECT_ROOT/build/JOCSeekPerformance/pcm-speaker-seek-tests" "$SOURCE" "$PROJECT_ROOT/build/Spatial Audio Tools.app/Contents/Resources"
