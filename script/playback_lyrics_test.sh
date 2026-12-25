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
APP_BUNDLE="${SPATIAL_APP_BUNDLE:-$PROJECT_ROOT/build/Spatial Audio Tools.app}"
ln -s "$APP_BUNDLE/Contents/Resources" "$TEST_APP/Contents/Resources"
cat > "$TEST_APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict><key>CFBundleExecutable</key><string>LyricsTest</string><key>CFBundleIdentifier</key><string>com.xiaoliya.spatools.lyricstest</string><key>CFBundlePackageType</key><string>APPL</string></dict></plist>
PLIST
SOURCES=("$PROJECT_ROOT/Spatial Audio Tools/ADMOptimization/"*.swift)
sed '/^@main$/d' "$PROJECT_ROOT/Spatial Audio Tools/Spatial_Audio_ToolsApp.swift" > "$TEST_DIR/AppSupport.swift"
SOURCES+=("$TEST_DIR/AppSupport.swift")
for source in "$PROJECT_ROOT/Spatial Audio Tools/"*.swift; do
    [[ "$source" == */Spatial_Audio_ToolsApp.swift ]] || SOURCES+=("$source")
done
xcrun swiftc -j 6 -O -parse-as-library -swift-version 6 -enable-upcoming-feature InferIsolatedConformances -enable-upcoming-feature NonisolatedNonsendingByDefault -enable-upcoming-feature MemberImportVisibility -target arm64-apple-macosx14.0 \
    -L "$APP_BUNDLE/Contents/Frameworks" -lFilmRoom -Xlinker -rpath -Xlinker "$APP_BUNDLE/Contents/Frameworks" \
    "${SOURCES[@]}" "$PROJECT_ROOT/Tests/PlaybackLyricsSmoke.swift" -o "$TEST_APP/Contents/MacOS/LyricsTest"
"$TEST_APP/Contents/MacOS/LyricsTest" "$TEST_DIR" "$FIXTURE_FFMPEG"
