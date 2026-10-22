#!/usr/bin/env bash
set -euo pipefail
PROJECT_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP_BUNDLE="${SPATIAL_APP_BUNDLE:-$PROJECT_ROOT/build/Spatial Audio Tools.app}"
TEST_DIR="$(mktemp -d /tmp/SpatialMPEGHIntegration.XXXXXX)"
trap 'rm -rf "$TEST_DIR"' EXIT
TEST_APP="$TEST_DIR/MPEGHSmoke.app"
mkdir -p "$TEST_APP/Contents/MacOS" "$TEST_DIR/outputs"
ln -s "$APP_BUNDLE/Contents/Resources" "$TEST_APP/Contents/Resources"
cat > "$TEST_APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict><key>CFBundleExecutable</key><string>MPEGHSmoke</string><key>CFBundleIdentifier</key><string>com.xiaoliya.spatools.mpeghsmoke</string><key>CFBundlePackageType</key><string>APPL</string></dict></plist>
PLIST
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
xcrun swiftc "$PROJECT_ROOT/Spatial Audio Tools/AudioVividDecoder.swift" -parse-as-library -swift-version 6 -target arm64-apple-macosx14.0 \
    "$PROJECT_ROOT/Spatial Audio Tools/OutputLog.swift" "$PROJECT_ROOT/Spatial Audio Tools/RADecoderModel.swift" "$PROJECT_ROOT/Tests/MPEGHIntegrationSmoke.swift" \
    -o "$TEST_APP/Contents/MacOS/MPEGHSmoke"
"$TEST_APP/Contents/MacOS/MPEGHSmoke" "$PROJECT_ROOT/EngineSources/Vendor/libmpegh/smoke_test_suite" "$TEST_DIR/outputs" "$@"
