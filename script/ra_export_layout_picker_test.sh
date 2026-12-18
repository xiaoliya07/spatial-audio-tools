#!/usr/bin/env bash
set -euo pipefail
PROJECT_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TEST_DIR="$(mktemp -d /tmp/SpatialLayoutPicker.XXXXXX)"
trap 'rm -rf "$TEST_DIR"' EXIT
TEST_APP="$TEST_DIR/LayoutPicker.app"
mkdir -p "$TEST_APP/Contents/MacOS" "$TEST_DIR/Sources"
APP_BUNDLE="${SPATIAL_APP_BUNDLE:-$PROJECT_ROOT/build/Spatial Audio Tools.app}"
cat > "$TEST_APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict><key>CFBundleExecutable</key><string>LayoutPicker</string><key>CFBundleIdentifier</key><string>com.xiaoliya.spatools.layoutpickersmoke</string><key>CFBundlePackageType</key><string>APPL</string></dict></plist>
PLIST
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
source "$PROJECT_ROOT/script/compile_app_smoke.sh"
compile_app_smoke "$PROJECT_ROOT/Tests/RAExportLayoutPickerSmoke.swift" "$TEST_APP/Contents/MacOS/LayoutPicker"
"$TEST_APP/Contents/MacOS/LayoutPicker"
