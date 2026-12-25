#!/bin/bash
set -euo pipefail
PROJECT_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SOURCE="${1:-/Users/lichongxuan/Desktop/MUSIC/Spatial Audio Music/K-POP/LE SSERAFIM/EASY - EP/02. EASY.m4a}"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
APP_BUNDLE="$PROJECT_ROOT/build/Spatial Audio Tools.app"
TEST_DIR="$(mktemp -d /tmp/PlaybackContinuity.XXXXXX)"
trap 'rm -rf "$TEST_DIR"' EXIT
TEST_APP="$TEST_DIR/PlaybackContinuity.app"
mkdir -p "$TEST_APP/Contents/MacOS"
ln -s "$APP_BUNDLE/Contents/Resources" "$TEST_APP/Contents/Resources"
cat > "$TEST_APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict><key>CFBundleExecutable</key><string>PlaybackContinuity</string><key>CFBundleIdentifier</key><string>com.xiaoliya.spatools.playbackcontinuity</string><key>CFBundlePackageType</key><string>APPL</string></dict></plist>
PLIST
SOURCES=()
for source in "$PROJECT_ROOT/Spatial Audio Tools/"*.swift; do
    case "$source" in
        */Spatial_Audio_ToolsApp.swift|*/ContentView.swift) ;;
        *) SOURCES+=("$source") ;;
    esac
done
xcrun swiftc -Onone -parse-as-library -swift-version 6 -target arm64-apple-macosx14.0 \
    -enable-upcoming-feature InferIsolatedConformances -enable-upcoming-feature NonisolatedNonsendingByDefault \
    -L "$APP_BUNDLE/Contents/Frameworks" -lFilmRoom -Xlinker -rpath -Xlinker "$APP_BUNDLE/Contents/Frameworks" \
    "${SOURCES[@]}" "$PROJECT_ROOT/Tests/PlaybackContinuitySmoke.swift" -o "$TEST_APP/Contents/MacOS/PlaybackContinuity"
"$TEST_APP/Contents/MacOS/PlaybackContinuity" "$SOURCE" "$APP_BUNDLE/Contents/Resources"
