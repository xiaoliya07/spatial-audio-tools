#!/usr/bin/env bash
set -euo pipefail
PROJECT_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TEST_DIR="$(mktemp -d /tmp/SpatialLayoutPicker.XXXXXX)"
trap 'rm -rf "$TEST_DIR"' EXIT
TEST_APP="$TEST_DIR/LayoutPicker.app"
mkdir -p "$TEST_APP/Contents/MacOS" "$TEST_DIR/Sources"
# Freeze the small dependency set so concurrent workspace edits cannot interrupt compilation.
for name in AudioVividDecoder OutputLog RADecoderModel AppTheme TrailingMenuPicker; do
    cp "$PROJECT_ROOT/Spatial Audio Tools/$name.swift" "$TEST_DIR/Sources/"
done
cp "$PROJECT_ROOT/Tests/RAExportLayoutPickerSmoke.swift" "$TEST_DIR/Sources/"
cat > "$TEST_APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict><key>CFBundleExecutable</key><string>LayoutPicker</string><key>CFBundleIdentifier</key><string>com.xiaoliya.spatools.layoutpickersmoke</string><key>CFBundlePackageType</key><string>APPL</string></dict></plist>
PLIST
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
xcrun swiftc -parse-as-library -swift-version 6 -target arm64-apple-macosx14.0 \
    "$TEST_DIR/Sources/"*.swift -o "$TEST_APP/Contents/MacOS/LayoutPicker"
"$TEST_APP/Contents/MacOS/LayoutPicker"
