#!/usr/bin/env bash
set -euo pipefail
PROJECT_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
TEST_DIR="$(mktemp -d /tmp/SpatialSpeakerRoom.XXXXXX)"
trap 'rm -rf "$TEST_DIR"' EXIT
xcrun swiftc -parse-as-library \
  "$PROJECT_ROOT/Spatial Audio Tools/SpeakerRoomLayout.swift" \
  "$PROJECT_ROOT/Spatial Audio Tools/SpeakerLayoutRoomSceneView.swift" \
  "$PROJECT_ROOT/Tests/SpeakerRoomLayoutSmoke.swift" \
  -o "$TEST_DIR/SpeakerRoomLayoutSmoke"
"$TEST_DIR/SpeakerRoomLayoutSmoke"
