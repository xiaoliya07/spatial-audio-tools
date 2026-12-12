#!/usr/bin/env bash
set -euo pipefail
PROJECT_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SOURCE="${1:?Provide an E-AC-3 JOC input}"
IMS="${2:-/Users/lichongxuan/Downloads/Exercise_Content_2-3/AC4IMS.ac4}"
L3="${3:-/Users/lichongxuan/Downloads/Exercise_Content_2-3/AC4L3.mp4}"
L4="${4:-/Users/lichongxuan/Downloads/Exercise_Content_2-3/AC4L4.mp4}"
APP_BUNDLE="${SPATIAL_APP_BUNDLE:-$PROJECT_ROOT/build/Spatial Audio Tools.app}"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
TEST_DIR="$(mktemp -d /tmp/SpatialAtmosQueue.XXXXXX)"
trap 'rm -rf "$TEST_DIR"' EXIT
TEST_BUNDLE="$TEST_DIR/QueueSmoke.app"
mkdir -p "$TEST_BUNDLE/Contents/MacOS" "$TEST_DIR/input" "$TEST_DIR/output" "$TEST_DIR/ac4samples"
ditto "$APP_BUNDLE/Contents/Resources" "$TEST_BUNDLE/Contents/Resources"
cat > "$TEST_BUNDLE/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict><key>CFBundleExecutable</key><string>QueueSmoke</string><key>CFBundleIdentifier</key><string>com.xiaoliya.spatools.queuesmoke</string><key>CFBundlePackageType</key><string>APPL</string></dict></plist>
PLIST
FFMPEG="$TEST_BUNDLE/Contents/Resources/OpenJOC/ffmpeg"
if [[ "$SOURCE" != "--truehd" ]]; then
    for sample in "$IMS" "$L3" "$L4"; do
        test -f "$sample" || { echo "Missing AC-4 integration sample: $sample" >&2; exit 1; }
    done
    cp "$IMS" "$TEST_DIR/ac4samples/AC4IMS.ac4"
    cp "$L3" "$TEST_DIR/ac4samples/AC4L3.mp4"
    cp "$L4" "$TEST_DIR/ac4samples/AC4L4.mp4"
    "$FFMPEG" -v error -y -stream_loop -1 -i "$SOURCE" -t 6 -map 0:a:0 -c:a copy -f mp4 "$TEST_DIR/input/a.m4a"
    cp "$TEST_DIR/input/a.m4a" "$TEST_DIR/input/b.m4a"
    "$FFMPEG" -v error -y -f lavfi -i 'sine=frequency=440:duration=1.25' -ac 2 -c:a pcm_s16le "$TEST_DIR/input/pcm.wav"
    cp "$TEST_DIR/input/pcm.wav" "$TEST_DIR/input/pcm.ac4"
    "$FFMPEG" -v error -y -i "$TEST_DIR/input/pcm.wav" -c:a aac "$TEST_DIR/input/aac.m4a"
    "$FFMPEG" -v error -y -i "$TEST_DIR/input/pcm.wav" -c:a alac "$TEST_DIR/input/alac.m4a"
    "$FFMPEG" -v error -y -i "$TEST_DIR/input/pcm.wav" -c:a truehd -strict -2 -f truehd "$TEST_DIR/input/lossless.thd"
    printf 'not an audio file' > "$TEST_DIR/input/broken.m4a"
fi
xcrun swiftc -O -parse-as-library -swift-version 6 -target arm64-apple-macosx14.0 \
    "$PROJECT_ROOT/Spatial Audio Tools/ConversionModel.swift" \
    "$PROJECT_ROOT/Spatial Audio Tools/AtmosQueueReordering.swift" \
    "$PROJECT_ROOT/Spatial Audio Tools/PlaylistTrackDragSource.swift" \
    "$PROJECT_ROOT/Spatial Audio Tools/AppMotion.swift" \
    "$PROJECT_ROOT/Spatial Audio Tools/OutputLog.swift" \
    "$PROJECT_ROOT/Spatial Audio Tools/ADMObjectTimeline.swift" \
    "$PROJECT_ROOT/Spatial Audio Tools/ADMBWFInput.swift" \
    "$PROJECT_ROOT/Spatial Audio Tools/ADMExportMetadata.swift" \
    "$PROJECT_ROOT/Spatial Audio Tools/AC4DecoderOptions.swift" \
    "$PROJECT_ROOT/Tests/AtmosQueueSmoke.swift" -o "$TEST_BUNDLE/Contents/MacOS/QueueSmoke"
if [[ "$SOURCE" == "--truehd" ]]; then
    plain="$TEST_DIR/input/plain.thd"
    "$FFMPEG" -v error -f lavfi -i \
        'aevalsrc=0.1*sin(2*PI*220*t)|0.1*sin(2*PI*330*t)|0.1*sin(2*PI*440*t)|0.1*sin(2*PI*55*t)|0.1*sin(2*PI*550*t)|0.1*sin(2*PI*660*t):s=96000:d=1:c=5.1(side)' \
        -strict -2 -c:a truehd "$plain"
    objects="$TEST_DIR/input/objects.mlp"
    cp "${2:?Provide object-based TrueHD Atmos}" "$objects"
    "$TEST_BUNDLE/Contents/MacOS/QueueSmoke" --truehd "$TEST_DIR/output" "$objects" "${3:?Provide CBI TrueHD Atmos}" "$plain"
    helper="$TEST_BUNDLE/Contents/Resources/eac3dec_helper"
    for fixture_index in 2 3; do
        layout=7.1.4
        if [[ "$fixture_index" == 3 ]]; then layout=7.1; fi
        "$helper" --truehd-atmos "${!fixture_index}" "$TEST_DIR/reference.wav" "$layout"
        files=()
        for file in "$TEST_DIR/output/$layout/"*.wav; do
            [[ "$file" =~ _[0-9][0-9]\.[[:alnum:]]+\.wav$ ]] || files+=("$file")
        done
        [[ ${#files[@]} == 1 ]]
        "$FFMPEG" -v error -i "${files[0]}" -c:a pcm_s32le -f s32le "$TEST_DIR/export.pcm"
        "$FFMPEG" -v error -i "$TEST_DIR/reference.wav" -c:a pcm_s32le -f s32le "$TEST_DIR/reference.pcm"
        cmp "$TEST_DIR/export.pcm" "$TEST_DIR/reference.pcm"
        if [[ "$layout" == 7.1 ]]; then
            surround_names=(Ls Rs Lrs Rrs)
            slots=(6 7 4 5)
            for index in 0 1 2 3; do
                mono=("$TEST_DIR/output/$layout/"*".${surround_names[$index]}.wav")
                "$FFMPEG" -v error -y -i "${mono[0]}" -f s32le "$TEST_DIR/mono.pcm"
                "$FFMPEG" -v error -y -i "$TEST_DIR/reference.wav" -af "pan=mono|c0=c${slots[$index]}" -f s32le "$TEST_DIR/mono-reference.pcm"
                cmp "$TEST_DIR/mono.pcm" "$TEST_DIR/mono-reference.pcm"
            done
            printf 'PASS CBI 7.1 mono exports preserve side and rear speaker identity\n'
        fi
        rm "$TEST_DIR/reference.wav" "$TEST_DIR/reference.pcm" "$TEST_DIR/export.pcm"
    done
    files=("$TEST_DIR/output/5.1/"*.wav)
    "$FFMPEG" -v error -i "${files[0]}" -c:a pcm_s32le -f s32le "$TEST_DIR/plain-export.pcm"
    "$FFMPEG" -v error -i "$plain" -c:a pcm_s32le -f s32le "$TEST_DIR/plain-reference.pcm"
    cmp "$TEST_DIR/plain-export.pcm" "$TEST_DIR/plain-reference.pcm"
    printf 'PASS ordinary TrueHD 96 kHz 5.1 queue export preserves PCM\n'
    printf 'PASS queue WAV PCM matches direct Atmos decode\n'
else
    "$TEST_BUNDLE/Contents/MacOS/QueueSmoke" "$TEST_DIR/input" "$TEST_DIR/output" "$TEST_DIR/ac4samples"
fi
