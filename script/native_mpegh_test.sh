#!/bin/bash
set -euo pipefail
PROJECT_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP_BUNDLE="${SPATIAL_APP_BUNDLE:-$PROJECT_ROOT/build/Spatial Audio Tools.app}"
TEST_DIR="$(mktemp -d /tmp/native-mpegh.XXXXXX)"
trap 'rm -rf "$TEST_DIR"' EXIT
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
app="$TEST_DIR/Native.app/Contents"
mkdir -p "$app/MacOS" "$TEST_DIR/output"
ln -s "$APP_BUNDLE/Contents/Resources" "$app/Resources"
echo '<plist version="1.0"><dict><key>CFBundleExecutable</key><string>Native</string><key>CFBundleIdentifier</key><string>test.mpegh3ddc</string><key>CFBundlePackageType</key><string>APPL</string></dict></plist>' > "$app/Info.plist"
source "$PROJECT_ROOT/script/compile_app_smoke.sh"
compile_app_smoke "$PROJECT_ROOT/Tests/NativeMPEGHSmoke.swift" "$app/MacOS/Native"
"$app/MacOS/Native" "$PROJECT_ROOT/EngineSources/Vendor/libmpegh/smoke_test_suite/inp/sine_1khz_cicp6.mp4" "$TEST_DIR/output" "$@"
