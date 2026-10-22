#!/usr/bin/env bash
set -euo pipefail
PROJECT_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
TEST_DIR="$(mktemp -d /tmp/SpatialMonitorSlide.XXXXXX)"
xcrun swiftc -parse-as-library -swift-version 6 -target arm64-apple-macosx14.0 \
  "$PROJECT_ROOT/Spatial Audio Tools/MonitorWindowReveal.swift" \
  "$PROJECT_ROOT/Spatial Audio Tools/MainWindowControls.swift" \
  "$PROJECT_ROOT/Tests/MonitorWindowSlideSmoke.swift" -o "$TEST_DIR/MonitorWindowSlideSmoke"
"$TEST_DIR/MonitorWindowSlideSmoke"
