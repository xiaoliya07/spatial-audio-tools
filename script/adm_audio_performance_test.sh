#!/usr/bin/env bash
set -euo pipefail
PROJECT_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
mkdir -p "$PROJECT_ROOT/build/ADMPerformance"
# Deliberately unoptimized: locking must stay responsive even in Xcode Debug.
xcrun swiftc -parse-as-library -swift-version 6 \
  "$PROJECT_ROOT/Spatial Audio Tools/ADMObjectTimeline.swift" \
  "$PROJECT_ROOT/Spatial Audio Tools/ADMObjectAudio.swift" \
  "$PROJECT_ROOT/Spatial Audio Tools/PlaybackPCM.swift" \
  "$PROJECT_ROOT/Tests/ADMAudioPerformanceSmoke.swift" \
  -o "$PROJECT_ROOT/build/ADMPerformance/audio-performance-tests"
"$PROJECT_ROOT/build/ADMPerformance/audio-performance-tests"
