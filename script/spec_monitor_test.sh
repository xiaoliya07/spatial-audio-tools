#!/bin/bash
set -euo pipefail
PROJECT_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP_BUNDLE="${SPATIAL_APP_BUNDLE:-/tmp/SpatialAudioTools-build/Build/Products/Debug/Spatial Audio Tools.app}"
SOURCE="${1:-/Users/lichongxuan/Desktop/MUSIC/Spatial Audio Music/K-POP/LE SSERAFIM/EASY - EP/02. EASY.m4a}"
REFERENCE="${2:-$PROJECT_ROOT/build/SpecJOC/EASY-independent-verified.wav}"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
mkdir -p "$PROJECT_ROOT/build/SpecJOC"
xcrun swiftc -O -parse-as-library -swift-version 6 -target arm64-apple-macosx14.0 \
    "$PROJECT_ROOT/Spatial Audio Tools/ADMObjectTimeline.swift" \
    "$PROJECT_ROOT/Spatial Audio Tools/ADMBWFInput.swift" \
    "$PROJECT_ROOT/Spatial Audio Tools/ADMObjectAudio.swift" \
    "$PROJECT_ROOT/Spatial Audio Tools/ADMVisualizationSession.swift" \
    "$PROJECT_ROOT/Tests/SpecMonitorIntegration.swift" \
    -o "$PROJECT_ROOT/build/SpecJOC/spec-monitor-tests"
"$PROJECT_ROOT/build/SpecJOC/spec-monitor-tests" "$SOURCE" "$APP_BUNDLE/Contents/Resources" "$REFERENCE" "${@:3}"
