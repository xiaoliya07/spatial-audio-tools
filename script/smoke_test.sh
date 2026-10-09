#!/usr/bin/env bash
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
TEST_DIR="$(mktemp -d /tmp/SpatialAudioSmoke.XXXXXX)"
TEST_BUNDLE="$TEST_DIR/Smoke.app"
mkdir -p "$TEST_BUNDLE/Contents/MacOS" "$TEST_BUNDLE/Contents/Resources"
ditto "$ROOT_DIR/EngineRuntime" "$TEST_BUNDLE/Contents/Resources/AudioEngines"
"$ROOT_DIR/EngineRuntime/OpenJOC/ffmpeg" -v error -y -f lavfi -i 'sine=frequency=440:duration=8' -ac 2 -c:a pcm_s16le /tmp/spatial-audio-smoke.wav
rm -rf /tmp/spatial-audio-model-smoke
swiftc -parse-as-library -target arm64-apple-macosx15.6 \
  "$ROOT_DIR/Spatial Audio Tools/AudioEngineService.swift" \
  "$ROOT_DIR/Spatial Audio Tools/AudioWorkspaceModel.swift" \
  "$ROOT_DIR/Tests/CoreSmoke.swift" -o "$TEST_BUNDLE/Contents/MacOS/Smoke"
"$TEST_BUNDLE/Contents/MacOS/Smoke"
