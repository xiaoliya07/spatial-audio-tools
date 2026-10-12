#!/usr/bin/env bash
set -euo pipefail
PROJECT_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
TEST_DIR="$(mktemp -d /tmp/SpatialADMBWFInput.XXXXXX)"
xcrun swiftc -parse-as-library -swift-version 6 \
  "$PROJECT_ROOT/Spatial Audio Tools/ADMObjectTimeline.swift" \
  "$PROJECT_ROOT/Spatial Audio Tools/ADMBWFInput.swift" \
  "$PROJECT_ROOT/Tests/ADMBWFInputSmoke.swift" -o "$TEST_DIR/ADMBWFInputSmoke"
"$TEST_DIR/ADMBWFInputSmoke"
