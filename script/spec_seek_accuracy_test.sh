#!/usr/bin/env bash
set -euo pipefail
PROJECT_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SOURCE="${1:-/Users/lichongxuan/Desktop/MUSIC/Spatial Audio Music/K-POP/LE SSERAFIM/EASY - EP/02. EASY.m4a}"
REFERENCE="${2:-$PROJECT_ROOT/build/JOCQualityAudit/EASY-corrected.wav}"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
mkdir -p "$PROJECT_ROOT/build/JOCSeekPerformance"
xcrun swiftc -O -parse-as-library -swift-version 6 -target arm64-apple-macosx14.0 \
    "$PROJECT_ROOT/Spatial Audio Tools/ADMObjectTimeline.swift" \
    "$PROJECT_ROOT/Spatial Audio Tools/ADMBWFInput.swift" \
    "$PROJECT_ROOT/Spatial Audio Tools/ADMObjectAudio.swift" \
    "$PROJECT_ROOT/Spatial Audio Tools/ADMVisualizationSession.swift" \
    "$PROJECT_ROOT/Tests/SpecSeekAccuracySmoke.swift" \
    -o "$PROJECT_ROOT/build/JOCSeekPerformance/spec-seek-accuracy-tests"
"$PROJECT_ROOT/build/JOCSeekPerformance/spec-seek-accuracy-tests" "$SOURCE" "$PROJECT_ROOT/build/Spatial Audio Tools.app/Contents/Resources" "$REFERENCE"
