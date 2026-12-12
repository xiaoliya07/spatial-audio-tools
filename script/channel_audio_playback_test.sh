#!/usr/bin/env bash
set -euo pipefail
PROJECT_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
TEST_DIR="$(mktemp -d /tmp/SpatialChannelAudio.XXXXXX)"
trap 'rm -rf "$TEST_DIR"' EXIT
APP_BUNDLE="${SPATIAL_APP_BUNDLE:-$PROJECT_ROOT/build/Spatial Audio Tools.app}"
RESOURCES="$APP_BUNDLE/Contents/Resources"
TEST_APP="$TEST_DIR/ChannelAudio.app"
mkdir -p "$TEST_APP/Contents/MacOS" "$TEST_DIR/fixtures"
ln -s "$RESOURCES" "$TEST_APP/Contents/Resources"
cat > "$TEST_APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict><key>CFBundleExecutable</key><string>ChannelAudio</string><key>CFBundleIdentifier</key><string>com.xiaoliya.spatools.channelaudiotest</string><key>CFBundlePackageType</key><string>APPL</string></dict></plist>
PLIST
if [[ "${1:-}" == "--truehd" ]]; then
    FFMPEG="$RESOURCES/OpenJOC/ffmpeg"
    DECODER="$RESOURCES/eac3dec_helper"
    FIXTURES="$TEST_DIR/fixtures"
    "$FFMPEG" -v error -f lavfi -i 'sine=sample_rate=48000:duration=1' -i "${2:?Provide object-based TrueHD Atmos}" \
        -map 0:a -map 1:a -c:a:0 ac3 -c:a:1 copy -mpegts_m2ts_mode 1 "$FIXTURES/objects.m2ts"
    cp "$2" "$FIXTURES/objects.mlp"
    "$DECODER" --truehd-atmos --stream-pcm --format F32LE "$FIXTURES/objects.mlp" - 7.1.4 > "$FIXTURES/objects.mlp.pcm"
    cp "${3:?Provide CBI TrueHD Atmos}" "$FIXTURES/cbi.thd"
    "$DECODER" --truehd-atmos --stream-pcm --format F32LE --track 1 "$FIXTURES/objects.m2ts" - 7.1.4 > "$FIXTURES/objects.m2ts.pcm"
    "$DECODER" --truehd-atmos --stream-pcm --format F32LE "$FIXTURES/cbi.thd" - 7.1 > "$FIXTURES/cbi.thd.pcm"
    "$FFMPEG" -v error -f lavfi -i 'sine=sample_rate=96000:duration=0.25' -ac 2 \
        -strict -2 -c:a truehd "$FIXTURES/plain.thd"
    "$FFMPEG" -v error -i "$FIXTURES/plain.thd" -c:a pcm_f32le -f f32le "$FIXTURES/plain.pcm"
    mv "$FIXTURES/plain.thd" "$FIXTURES/plain.mlp"
    "$FFMPEG" -v error -f lavfi -i 'sine=sample_rate=48000:duration=0.25' -ac 2 \
        -strict -2 -c:a mlp "$FIXTURES/dvd-audio.mlp"
elif [[ "${1:-}" != "--truehd-monitoring" ]]; then
python3 - "$TEST_DIR/fixtures" <<'PY'
import math, struct, sys
from pathlib import Path
root = Path(sys.argv[1])
for name, count, mask in [('stereo', 2, 3), ('back', 6, 0x3f), ('side', 6, 0x60f),
                          ('seven', 8, 0x63f), ('height', 10, 0x2d60f), ('unknown', 3, 0), ('custom', 3, 0x1003)]:
    rate = 44100
    frames = rate * 2
    pcm = bytearray()
    floats = bytearray()
    for frame in range(frames):
        for channel in range(count):
            value = int(0.125 * 32767 * math.sin(2 * math.pi * (220 + channel * 110) * frame / rate))
            pcm.extend(struct.pack('<h', value))
            floats.extend(struct.pack('<f', value / 32768))
    fmt = struct.pack('<HHIIHHHHI', 0xfffe, count, rate, rate * count * 2, count * 2, 16, 22, 16, mask)
    fmt += bytes.fromhex('0100000000001000800000aa00389b71')
    body = b'fmt ' + struct.pack('<I', len(fmt)) + fmt + b'data' + struct.pack('<I', len(pcm)) + pcm
    (root / (name + '.wav')).write_bytes(b'RIFF' + struct.pack('<I', len(body) + 4) + b'WAVE' + body)
    (root / (name + '.pcm')).write_bytes(floats)
PY
"$RESOURCES/OpenJOC/ffmpeg" -v error -nostdin -y -i "$TEST_DIR/fixtures/stereo.wav" -c:a flac "$TEST_DIR/fixtures/stereo.flac"
"$RESOURCES/OpenJOC/ffmpeg" -v error -nostdin -y -i "$TEST_DIR/fixtures/stereo.wav" -c:a pcm_s16be "$TEST_DIR/fixtures/stereo.aiff"
"$RESOURCES/OpenJOC/ffmpeg" -v error -nostdin -y -i "$TEST_DIR/fixtures/stereo.wav" -c:a pcm_s16le "$TEST_DIR/fixtures/stereo.caf"
"$RESOURCES/OpenJOC/ffmpeg" -v error -nostdin -y -i "$TEST_DIR/fixtures/stereo.wav" -c:a aac -b:a 256k "$TEST_DIR/fixtures/stereo.m4a"
"$RESOURCES/OpenJOC/ffmpeg" -v error -nostdin -y -i "$TEST_DIR/fixtures/stereo.wav" -c:a alac "$TEST_DIR/fixtures/alac.m4a"
"$RESOURCES/OpenJOC/ffmpeg" -v error -nostdin -y -i "$TEST_DIR/fixtures/stereo.wav" -c:a eac3 "$TEST_DIR/fixtures/stereo.ec3"
"$RESOURCES/OpenJOC/ffmpeg" -v error -nostdin -y -i "$TEST_DIR/fixtures/seven.wav" -c:a flac "$TEST_DIR/fixtures/seven.flac"
cp "$PROJECT_ROOT/Tests/Fixtures/AudioVivid/speakers.av3a" "$TEST_DIR/fixtures/transfer.av3a"
cp "$PROJECT_ROOT/EngineSources/Vendor/libmpegh/smoke_test_suite/inp/sine_1khz_cicp6.mhas" "$TEST_DIR/fixtures/transfer.mhas"
# The app only needs MP3 decoding; use the development FFmpeg for this fixture.
ffmpeg -v error -nostdin -y -i "$TEST_DIR/fixtures/stereo.wav" -c:a libmp3lame -b:a 192k "$TEST_DIR/fixtures/stereo.mp3"
fi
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
    "${SOURCES[@]}" "$PROJECT_ROOT/Tests/ChannelAudioPlaybackSmoke.swift" -o "$TEST_APP/Contents/MacOS/ChannelAudio"
if [[ "${1:-}" == "--truehd" ]]; then
    "$TEST_APP/Contents/MacOS/ChannelAudio" --truehd "$TEST_DIR/fixtures"
elif [[ "${1:-}" == "--truehd-monitoring" ]]; then
    "$TEST_APP/Contents/MacOS/ChannelAudio" "$1" "${2:?Provide object-based TrueHD Atmos}"
else
    "$TEST_APP/Contents/MacOS/ChannelAudio" "$TEST_DIR/fixtures" "$@"
fi
