#!/usr/bin/env bash
set -euo pipefail
PROJECT_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
TEST_DIR="$(mktemp -d /tmp/SpatialPlaybackVisual.XXXXXX)"
trap 'rm -rf "$TEST_DIR"' EXIT
SOURCES=()
for name in PlaybackLyricsDocument PlaybackLyricsIntroIndicator PlaybackLyricsSurface \
    PlaybackLyricsRasterRenderer PlaybackLyricsFrameMetrics PlaybackLyricsTextPreparation PlaybackArtworkBackground; do
    SOURCES+=("$PROJECT_ROOT/Spatial Audio Tools/$name.swift")
done
xcrun swiftc -O -parse-as-library -swift-version 6 -target arm64-apple-macosx14.0 \
    "${SOURCES[@]}" "$PROJECT_ROOT/Tests/PlaybackVisualSmoke.swift" -o "$TEST_DIR/PlaybackVisualTest"
"$TEST_DIR/PlaybackVisualTest"
