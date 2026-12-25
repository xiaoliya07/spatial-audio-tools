#!/usr/bin/env bash
set -euo pipefail
PROJECT_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
TEST_DIR="$(mktemp -d /tmp/SpatialLayoutControls.XXXXXX)"
trap 'rm -rf "$TEST_DIR"' EXIT
TEST_APP="$TEST_DIR/SpeakerLayoutControls.app"
mkdir -p "$TEST_APP/Contents/MacOS" "$TEST_APP/Contents/Resources"
cp "$PROJECT_ROOT/Spatial Audio Tools/FBHead.obj" "$TEST_APP/Contents/Resources/"
cat > "$TEST_APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict><key>CFBundleExecutable</key><string>SpeakerLayoutControls</string><key>CFBundleIdentifier</key><string>com.xiaoliya.spatools.speakerlayoutcontrols</string><key>CFBundlePackageType</key><string>APPL</string></dict></plist>
PLIST
SOURCES=()
for source in "$PROJECT_ROOT/Spatial Audio Tools/"*.swift; do
    if [[ "$source" != */Spatial_Audio_ToolsApp.swift ]]; then SOURCES+=("$source"); fi
done
xcrun swiftc -j 8 -Onone -g -parse-as-library -swift-version 6 -target arm64-apple-macos14.0 \
    -enable-upcoming-feature MemberImportVisibility \
    -enable-upcoming-feature InferIsolatedConformances \
    -enable-upcoming-feature NonisolatedNonsendingByDefault \
    "${SOURCES[@]}" "$PROJECT_ROOT/Tests/SpeakerLayoutControlsSmoke.swift" \
    -o "$TEST_APP/Contents/MacOS/SpeakerLayoutControls"
open -W -n --stdout "$TEST_DIR/stdout" --stderr "$TEST_DIR/stderr" "$TEST_APP" --args "$TEST_DIR/result"
cat "$TEST_DIR/stdout" "$TEST_DIR/stderr"
[[ -f "$TEST_DIR/result" ]] && [[ "$(cat "$TEST_DIR/result")" == PASS ]]
