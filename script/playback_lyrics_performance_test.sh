#!/usr/bin/env bash
set -euo pipefail
PROJECT_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
TEST_DIR="$(mktemp -d /tmp/SpatialLyricsPerformance.XXXXXX)"
trap 'rm -rf "$TEST_DIR"' EXIT
SOURCES=(
    "$PROJECT_ROOT/Spatial Audio Tools/PlaybackLyricsDocument.swift"
    "$PROJECT_ROOT/Spatial Audio Tools/PlaybackLyricsIntroIndicator.swift"
    "$PROJECT_ROOT/Spatial Audio Tools/PlaybackLyricsSurface.swift"
    "$PROJECT_ROOT/Spatial Audio Tools/PlaybackLyricsRasterRenderer.swift"
    "$PROJECT_ROOT/Spatial Audio Tools/PlaybackLyricsFrameMetrics.swift"
    "$PROJECT_ROOT/Spatial Audio Tools/PlaybackLyricsTextPreparation.swift"
)
xcrun swiftc -O -parse-as-library -swift-version 6 -target arm64-apple-macosx14.0 \
    "${SOURCES[@]}" "$PROJECT_ROOT/Tests/PlaybackLyricsPerformanceSmoke.swift" -o "$TEST_DIR/LyricsPerformanceTest"
"$TEST_DIR/LyricsPerformanceTest"
xcrun swiftc -O -parse-as-library -swift-version 6 -target arm64-apple-macosx14.0 \
    "${SOURCES[@]}" "$PROJECT_ROOT/Tests/PlaybackLyricsDisplaySmoke.swift" -o "$TEST_DIR/LyricsDisplayTest"
SPATIAL_LYRICS_FRAME_METRICS=1 "$TEST_DIR/LyricsDisplayTest"
