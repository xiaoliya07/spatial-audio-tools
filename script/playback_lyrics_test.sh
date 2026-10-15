#!/usr/bin/env bash
set -euo pipefail
PROJECT_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
TEST_DIR="$(mktemp -d /tmp/SpatialLyrics.XXXXXX)"
trap 'rm -rf "$TEST_DIR"' EXIT
# Fixture generation needs an MP3 encoder; the app's minimal FFmpeg omits it.
FIXTURE_FFMPEG="${SPATIAL_FIXTURE_FFMPEG:-$(command -v ffmpeg)}"
TEST_APP="$TEST_DIR/LyricsTest.app"
mkdir -p "$TEST_APP/Contents/MacOS"
ln -s "$PROJECT_ROOT/build/Spatial Audio Tools.app/Contents/Resources" "$TEST_APP/Contents/Resources"
cat > "$TEST_APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict><key>CFBundleExecutable</key><string>LyricsTest</string><key>CFBundleIdentifier</key><string>com.xiaoliya.spatools.lyricstest</string><key>CFBundlePackageType</key><string>APPL</string></dict></plist>
PLIST
SOURCES=()
for source in "$PROJECT_ROOT/Spatial Audio Tools/"*.swift; do
    [[ "$source" == */Spatial_Audio_ToolsApp.swift ]] || SOURCES+=("$source")
done
xcrun swiftc -O -parse-as-library -swift-version 6 -target arm64-apple-macosx14.0 \
    "${SOURCES[@]}" "$PROJECT_ROOT/Tests/PlaybackLyricsSmoke.swift" -o "$TEST_APP/Contents/MacOS/LyricsTest"
"$TEST_APP/Contents/MacOS/LyricsTest" "$TEST_DIR" "$FIXTURE_FFMPEG"
