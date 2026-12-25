#!/usr/bin/env bash
set -euo pipefail
PROJECT_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
TEST_DIR="$(mktemp -d /tmp/SpatialTrailingMenu.XXXXXX)"
trap 'rm -rf "$TEST_DIR"' EXIT
TEST_APP="$TEST_DIR/TrailingMenuPicker.app"
mkdir -p "$TEST_APP/Contents/MacOS" "$TEST_DIR/Sources"
cp "$PROJECT_ROOT/Spatial Audio Tools/AppTheme.swift" "$TEST_DIR/Sources/"
cp "$PROJECT_ROOT/Spatial Audio Tools/TrailingMenuPicker.swift" "$TEST_DIR/Sources/"
cp "$PROJECT_ROOT/Tests/TrailingMenuPickerSmoke.swift" "$TEST_DIR/Sources/"
cat > "$TEST_APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict><key>CFBundleExecutable</key><string>TrailingMenuPicker</string><key>CFBundleIdentifier</key><string>com.xiaoliya.spatools.trailingmenupicker</string><key>CFBundlePackageType</key><string>APPL</string></dict></plist>
PLIST
xcrun swiftc -parse-as-library -swift-version 6 -target arm64-apple-macos14.0 \
    "$TEST_DIR/Sources/"*.swift -o "$TEST_APP/Contents/MacOS/TrailingMenuPicker"
"$TEST_APP/Contents/MacOS/TrailingMenuPicker"
