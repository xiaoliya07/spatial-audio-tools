#!/usr/bin/env bash
set -euo pipefail
PROJECT_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP_BUNDLE="${SPATIAL_APP_BUNDLE:-$PROJECT_ROOT/build/Spatial Audio Tools.app}"
TEST_DIR="$(mktemp -d /tmp/SpatialMPEGHPlayback.XXXXXX)"
trap 'rm -rf "$TEST_DIR"' EXIT
TEST_APP="$TEST_DIR/MPEGHPlayback.app"
mkdir -p "$TEST_APP/Contents/MacOS"
ln -s "$APP_BUNDLE/Contents/Resources" "$TEST_APP/Contents/Resources"
cat > "$TEST_APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict><key>CFBundleExecutable</key><string>MPEGHPlayback</string><key>CFBundleIdentifier</key><string>com.xiaoliya.spatools.mpeghplaybacktest</string><key>CFBundlePackageType</key><string>APPL</string></dict></plist>
PLIST
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
source "$PROJECT_ROOT/script/compile_app_smoke.sh"
compile_app_smoke "$PROJECT_ROOT/Tests/MPEGHPlaybackSmoke.swift" "$TEST_APP/Contents/MacOS/MPEGHPlayback"

"$TEST_APP/Contents/MacOS/MPEGHPlayback" "$PROJECT_ROOT/EngineSources/Vendor/libmpegh/smoke_test_suite"
