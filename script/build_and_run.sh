#!/usr/bin/env bash
set -euo pipefail
MODE="${1:-run}"
ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
BUILD_DIR="${SPATIAL_BUILD_DIR:-/tmp/SpatialAudioTools-build}"
# Normal launches need optimized PCM/DSP; --debug preserves debugger builds.
DEFAULT_CONFIGURATION="Release"
if [[ "$MODE" == "--debug" ]]; then DEFAULT_CONFIGURATION="Debug"; fi
CONFIGURATION="${SPATIAL_CONFIGURATION:-$DEFAULT_CONFIGURATION}"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
cd "$ROOT_DIR"
case "$MODE" in
  run|--verify|--build|--debug|--logs|--telemetry) ;;
  *) echo 'usage: build_and_run.sh [--build|--verify|--debug|--logs|--telemetry]' >&2; exit 2 ;;
esac
xcodebuild -project 'Spatial Audio Tools.xcodeproj' -scheme 'Spatial Audio Tools' -configuration "$CONFIGURATION" -destination 'platform=macOS,arch=arm64' -derivedDataPath "$BUILD_DIR" CODE_SIGNING_ALLOWED=NO build
BUILD_PRODUCT="$BUILD_DIR/Build/Products/$CONFIGURATION/Spatial Audio Tools.app"
APP_BUNDLE="$ROOT_DIR/build/Spatial Audio Tools.app"
mkdir -p "$ROOT_DIR/build"
if [[ "$MODE" != "--build" ]]; then
    pkill -x 'Spatial Audio Tools' >/dev/null 2>&1 || true
fi
/usr/bin/rsync -a --delete "$BUILD_PRODUCT/" "$APP_BUNDLE/"
case "$MODE" in
  run) open -n "$APP_BUNDLE" ;;
  --verify) open -n "$APP_BUNDLE"; sleep 2; pgrep -x 'Spatial Audio Tools' >/dev/null ;;
  --debug) lldb -- "$APP_BUNDLE/Contents/MacOS/Spatial Audio Tools" ;;
  --logs|--telemetry) open -n "$APP_BUNDLE"; log stream --info --style compact --predicate 'process == "Spatial Audio Tools"' ;;
  --build) ;;
  *) echo 'usage: build_and_run.sh [--build|--verify|--debug|--logs|--telemetry]' >&2; exit 2 ;;
esac
