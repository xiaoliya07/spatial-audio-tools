#!/usr/bin/env bash
set -euo pipefail
PROJECT_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
IMS="${1:-/Users/lichongxuan/Downloads/Exercise_Content_2-3/AC-4 IMS.mp4}"
L3="${2:-/Users/lichongxuan/Downloads/Exercise_Content_2-3/AC4L3.mp4}"
L4="${3:-/Users/lichongxuan/Downloads/Exercise_Content_2-3/AC4L4.mp4}"
APP_BUNDLE="${SPATIAL_APP_BUNDLE:-$PROJECT_ROOT/build/Spatial Audio Tools.app}"
RESOURCES="$APP_BUNDLE/Contents/Resources"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
mkdir -p "$PROJECT_ROOT/build"
TEST_DIR="$(mktemp -d "$PROJECT_ROOT/build/AC4Playback.XXXXXX")"
trap 'rm -rf "$TEST_DIR"' EXIT
TEST_APP="$TEST_DIR/AC4Playback.app"
mkdir -p "$TEST_APP/Contents/MacOS"
ln -s "$RESOURCES" "$TEST_APP/Contents/Resources"
cat > "$TEST_APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict><key>CFBundleExecutable</key><string>AC4Playback</string><key>CFBundleIdentifier</key><string>com.xiaoliya.spatools.ac4playback</string><key>CFBundlePackageType</key><string>APPL</string></dict></plist>
PLIST
source "$PROJECT_ROOT/script/compile_app_smoke.sh"
compile_app_smoke "$PROJECT_ROOT/Tests/AC4PlaybackSmoke.swift" "$TEST_APP/Contents/MacOS/AC4Playback"
"$TEST_APP/Contents/MacOS/AC4Playback" "$IMS" "$L3" "$L4" "$RESOURCES"
