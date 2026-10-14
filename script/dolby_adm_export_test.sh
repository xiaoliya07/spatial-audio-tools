#!/usr/bin/env bash
set -euo pipefail
PROJECT_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SOURCE="${1:?Provide an E-AC-3 JOC input}"
APP_BUNDLE="${SPATIAL_APP_BUNDLE:-$PROJECT_ROOT/build/Spatial Audio Tools.app}"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
TEST_DIR="$(mktemp -d /tmp/SpatialDolbyADMExport.XXXXXX)"
trap 'rm -rf "$TEST_DIR"' EXIT
TEST_BUNDLE="$TEST_DIR/ExportSmoke.app"
mkdir -p "$TEST_BUNDLE/Contents/MacOS" "$TEST_DIR/output"
ditto "$APP_BUNDLE/Contents/Resources" "$TEST_BUNDLE/Contents/Resources"
cat > "$TEST_BUNDLE/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict><key>CFBundleExecutable</key><string>ExportSmoke</string><key>CFBundleIdentifier</key><string>com.xiaoliya.spatools.exportsmoke</string><key>CFBundlePackageType</key><string>APPL</string></dict></plist>
PLIST
"$TEST_BUNDLE/Contents/Resources/OpenJOC/ffmpeg" -v error -y -i "$SOURCE" -t 6 -map 0:a:0 -c:a copy -f mp4 "$TEST_DIR/input.m4a"
xcrun swiftc -O -parse-as-library -swift-version 6 -target arm64-apple-macosx14.0 \
    "$PROJECT_ROOT/Spatial Audio Tools/ConversionModel.swift" \
    "$PROJECT_ROOT/Spatial Audio Tools/OutputLog.swift" \
    "$PROJECT_ROOT/Spatial Audio Tools/ADMObjectTimeline.swift" \
    "$PROJECT_ROOT/Spatial Audio Tools/ADMBWFInput.swift" \
    "$PROJECT_ROOT/Tests/DolbyADMExportSmoke.swift" -o "$TEST_BUNDLE/Contents/MacOS/ExportSmoke"
"$TEST_BUNDLE/Contents/MacOS/ExportSmoke" "$TEST_DIR/input.m4a" "$TEST_DIR/output"
