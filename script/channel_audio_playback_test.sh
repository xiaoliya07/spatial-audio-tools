#!/usr/bin/env bash
set -euo pipefail
PROJECT_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
TEST_DIR="$(mktemp -d /tmp/SpatialChannelAudio.XXXXXX)"
trap 'rm -rf "$TEST_DIR"' EXIT
RESOURCES="$PROJECT_ROOT/build/Spatial Audio Tools.app/Contents/Resources"
TEST_APP="$TEST_DIR/ChannelAudio.app"
mkdir -p "$TEST_APP/Contents/MacOS" "$TEST_DIR/fixtures"
ln -s "$RESOURCES" "$TEST_APP/Contents/Resources"
cat > "$TEST_APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict><key>CFBundleExecutable</key><string>ChannelAudio</string><key>CFBundleIdentifier</key><string>com.xiaoliya.spatools.channelaudiotest</string><key>CFBundlePackageType</key><string>APPL</string></dict></plist>
PLIST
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
SOURCES=()
for source in "$PROJECT_ROOT/Spatial Audio Tools/"*.swift; do
    [[ "$source" == */Spatial_Audio_ToolsApp.swift ]] || SOURCES+=("$source")
done
xcrun swiftc -O -parse-as-library -swift-version 6 -target arm64-apple-macosx14.0 \
    "${SOURCES[@]}" "$PROJECT_ROOT/Tests/ChannelAudioPlaybackSmoke.swift" -o "$TEST_APP/Contents/MacOS/ChannelAudio"
"$TEST_APP/Contents/MacOS/ChannelAudio" "$TEST_DIR/fixtures" "$@"
