#!/usr/bin/env bash
set -euo pipefail
PROJECT_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
TEST_DIR="$(mktemp -d /tmp/SpatialMonitorLifecycle.XXXXXX)"
TEST_APP_SOURCE="$TEST_DIR/SpatialAudioToolsAppTestSupport.swift"
sed '/^@main$/d' "$PROJECT_ROOT/Spatial Audio Tools/Spatial_Audio_ToolsApp.swift" > "$TEST_APP_SOURCE"
SOURCES=()
for source in "$PROJECT_ROOT/Spatial Audio Tools/"*.swift; do
  [[ "$source" == */Spatial_Audio_ToolsApp.swift ]] || SOURCES+=("$source")
done
xcrun swiftc -j 6 -parse-as-library -swift-version 6 -target arm64-apple-macosx14.0 \
  "${SOURCES[@]}" "$TEST_APP_SOURCE" "$PROJECT_ROOT/Tests/MonitorLifecycleSmoke.swift" \
  -o "$TEST_DIR/MonitorLifecycleSmoke"
"$TEST_DIR/MonitorLifecycleSmoke"
