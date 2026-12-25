#!/usr/bin/env bash
set -euo pipefail
PROJECT_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TEST_DIR="$(mktemp -d /tmp/SpatialSliderValues.XXXXXX)"
trap 'rm -rf "$TEST_DIR"' EXIT
swiftc "$PROJECT_ROOT/Spatial Audio Tools/PlaybackSliderValues.swift" \
    "$PROJECT_ROOT/Tests/PlaybackSliderValuesSmoke.swift" \
    -o "$TEST_DIR/playback-slider-values-check"
"$TEST_DIR/playback-slider-values-check"
