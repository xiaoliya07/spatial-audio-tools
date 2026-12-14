#!/usr/bin/env bash
set -euo pipefail

APP_BUNDLE="${1:?Provide a built Spatial Audio Tools.app}"
ATMOS_SAMPLE="${2:?Provide a TrueHD Atmos sample with signal in the 7.1.4 height channels}"
RESOURCES="$APP_BUNDLE/Contents/Resources"
FFMPEG="$RESOURCES/OpenJOC/ffmpeg"
DECODER="$RESOURCES/truededecode"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

WAVE_PATH="$WORK/"'输出 "TrueHD" \ PCM.wav'
for rate in 48000 96000 192000; do
    "$FFMPEG" -v error -f lavfi -i "sine=sample_rate=$rate:duration=1" -ac 2 \
        -strict -2 -c:a truehd "$WORK/source.thd"
    "$DECODER" --truehd "$WORK/source.thd" "$WAVE_PATH" 2.0
    "$FFMPEG" -v error -i "$WORK/source.thd" -c:a pcm_s32le -f s32le "$WORK/expected.pcm"
    "$FFMPEG" -v error -i "$WAVE_PATH" -c:a pcm_s32le -f s32le "$WORK/result.pcm"
    cmp "$WORK/expected.pcm" "$WORK/result.pcm"
    rm "$WORK/source.thd" "$WAVE_PATH" "$WORK/expected.pcm" "$WORK/result.pcm"
    printf 'PASS TrueHD %s Hz bit-exact PCM\n' "$rate"
done

# Independent tones make silent, duplicated or permuted channels detectable.
"$FFMPEG" -v error -f lavfi -i \
    'aevalsrc=0.125*sin(2*PI*220*t)|0.125*sin(2*PI*330*t)|0.125*sin(2*PI*440*t)|0.125*sin(2*PI*55*t)|0.125*sin(2*PI*550*t)|0.125*sin(2*PI*660*t):s=48000:d=1:c=5.1(side)' \
    -strict -2 -c:a truehd "$WORK/surround.thd"
"$DECODER" --truehd "$WORK/surround.thd" "$WORK/surround.wav" 5.1
"$FFMPEG" -v error -i "$WORK/surround.thd" -c:a pcm_s32le -f s32le "$WORK/surround-expected.pcm"
"$FFMPEG" -v error -i "$WORK/surround.wav" -c:a pcm_s32le -f s32le "$WORK/surround-result.pcm"
cmp "$WORK/surround-expected.pcm" "$WORK/surround-result.pcm"
printf 'PASS TrueHD 5.1 discrete channels, bit-exact PCM\n'

cp "$ATMOS_SAMPLE" "$WORK/atmos.thd"
"$DECODER" --truehd-atmos --stream-pcm "$WORK/atmos.thd" - 7.1.4 > "$WORK/raw.pcm"
"$FFMPEG" -v error -f lavfi -i 'sine=sample_rate=48000:duration=1' -i "$WORK/atmos.thd" \
    -map 0:a -map 1:a -c:a:0 ac3 -c:a:1 copy -mpegts_m2ts_mode 1 "$WORK/atmos.m2ts"
"$DECODER" --truehd-atmos --stream-pcm --track 1 "$WORK/atmos.m2ts" - 7.1.4 > "$WORK/container.pcm"
cmp "$WORK/raw.pcm" "$WORK/container.pcm"
"$FFMPEG" -v error -i "$WORK/atmos.thd" -c:a copy -strict -2 "$WORK/atmos.mp4"
"$DECODER" --truehd-atmos --stream-pcm "$WORK/atmos.mp4" - 7.1.4 > "$WORK/mp4.pcm"
cmp "$WORK/raw.pcm" "$WORK/mp4.pcm"
[[ "$("$DECODER" --truehd-presentation-info "$WORK/atmos.thd" - 2.0)" == "other" ]]
[[ "$("$DECODER" --truehd-presentation-info --track 1 "$WORK/atmos.m2ts" - 2.0)" == "other" ]]
[[ "$("$DECODER" --truehd-presentation-info "$WORK/atmos.mp4" - 2.0)" == "other" ]]

python3 - "$WORK/raw.pcm" <<'PY'
import struct
import sys
from pathlib import Path

stream = Path(sys.argv[1]).read_bytes()
assert struct.unpack_from("<ii", stream) == (48000, 12), "Unexpected PCM stream format"
peaks = [0] * 12
for frame in struct.iter_unpack("<12i", memoryview(stream)[8:]):
    peaks = [max(peak, abs(sample)) for peak, sample in zip(peaks, frame)]
assert all(peaks[8:]), f"Missing height-channel PCM: {peaks[8:]}"
print("PASS TrueHD Atmos 7.1.4 height signal, AC-3-first M2TS selection and MP4 decoding")
PY

# Validate that object capture preserves the speaker render and that the
# reported coordinate updates use the captured PCM's sample timeline.
"$DECODER" --truehd-atmos --stream-pcm --truehd-object-pcm "$WORK/objects.pcm" \
    --truehd-object-metadata "$WORK/objects.txt" "$WORK/atmos.thd" - 7.1.4 > "$WORK/capture.pcm"
cmp "$WORK/raw.pcm" "$WORK/capture.pcm"
"$DECODER" --truehd-atmos --truehd-objects-only --truehd-object-pcm "$WORK/objects-only.pcm" \
    --truehd-object-metadata "$WORK/objects-only.txt" "$WORK/atmos.thd" - 2.0
cmp "$WORK/objects.pcm" "$WORK/objects-only.pcm"
cmp "$WORK/objects.txt" "$WORK/objects-only.txt"
"$RESOURCES/SpecJOC/specjoc" truehd-positions "$WORK/objects.txt" > "$WORK/positions.ndjson"
python3 - "$WORK" <<'PYTEST'
import json
import sys
from pathlib import Path

work = Path(sys.argv[1])
object_bytes = (work / "objects.pcm").stat().st_size
render_bytes = (work / "raw.pcm").stat().st_size - 8
assert object_bytes % (16 * 4) == 0
frame_count = object_bytes // (16 * 4)
# dlboar emits complete 32-frame blocks. Object capture retains the
# final partial block and defines the full metadata timeline.
render_frames = frame_count - frame_count % 32
assert render_frames > 0 and render_frames * 12 * 4 == render_bytes, (frame_count, render_bytes)
records = [json.loads(line) for line in (work / "positions.ndjson").read_text().splitlines()]
assert records
for record in records:
    frame = record["frameSample"]
    assert 0 <= frame < frame_count
    assert len(record["identities"]) == len(record["updates"]) > 0
    assert all(update["sample"] >= frame and update["rampSamples"] >= 0
               for updates in record["updates"] for update in updates)
print("PASS TrueHD Atmos object PCM capture and OAMD timeline")
PYTEST

# Optional FFmpeg FATE truehd/atmos.thd, previously rejected by the decoder bin.
if [[ $# -ge 3 ]]; then
    cp "$3" "$WORK/fate.thd"
    "$DECODER" --truehd-atmos --format F32LE "$WORK/fate.thd" "$WORK/fate.wav" 7.1.4
    "$DECODER" --truehd-atmos --format F32LE --stream-pcm "$WORK/fate.thd" - 7.1.4 > "$WORK/fate.pcm"
    "$FFMPEG" -v error -i "$WORK/fate.wav" -c:a pcm_f32le -f f32le "$WORK/fate-wave.pcm"
    python3 - "$WORK/fate.pcm" "$WORK/fate-wave.pcm" <<'PY'
import math
import struct
import sys
from pathlib import Path

stream, wave = (Path(path).read_bytes() for path in sys.argv[1:])
assert struct.unpack_from("<ii", stream) == (48000, 12)
assert len(wave) == 5120 * 12 * 4
assert stream[8:] == wave
assert all(math.isfinite(value) for (value,) in struct.iter_unpack("<f", wave))
print("PASS FATE Atmos 7.1.4 Float32 streaming and WAV output")
PY
fi

# Optional channel-based immersive TrueHD sample.
if [[ $# -ge 4 ]]; then
    cp "$4" "$WORK/cbi.thd"
    [[ "$("$DECODER" --truehd-presentation-info "$WORK/cbi.thd" - 2.0)" == "cbi" ]]
    "$DECODER" --truehd-cbi --truehd-cbi-layout "$WORK/cbi.json" "$WORK/cbi.thd" "$WORK/cbi.pcm" native 2> "$WORK/cbi-labels"
    "$DECODER" --truehd-cbi "$WORK/cbi.thd" - native > "$WORK/cbi-stream.pcm"
    cmp "$WORK/cbi.pcm" "$WORK/cbi-stream.pcm"
    python3 - "$WORK/cbi.pcm" "$WORK/cbi-labels" "$WORK/cbi.json" <<'PY'
import json
import re
import struct
import sys
from pathlib import Path

pcm = Path(sys.argv[1]).read_bytes()
rate, slots = struct.unpack_from("<II", pcm)
assert rate == 48000 and slots == 16
assert len(pcm) > 8 and (len(pcm) - 8) % (slots * 4) == 0
assert any(pcm[8:]), "Native CBI decoder returned silent PCM"
line = Path(sys.argv[2]).read_text()
assert re.fullmatch(r"CBI mask=[0-9a-f]{8} slots=[0-9a-f]{8}(,[0-9a-f]{8}){15}\n", line)
layout = json.loads(Path(sys.argv[3]).read_text())
mask = line.split()[1]
assert layout == {
    "sampleRate": rate,
    "channels": slots,
    "sampleFormat": "S32LE",
    "decodedSpeakerMask": int(mask.split("=")[1], 16),
    "slotLabels": [int(label, 16) for label in line.split("slots=")[1].strip().split(",")],
}
labels = layout["slotLabels"]
speakers = [label for label in labels if label]
assert len(set(speakers)) == len(speakers)
assert all(label & (label - 1) == 0 for label in speakers)
assert sum(speakers) == layout["decodedSpeakerMask"]
for frame in struct.iter_unpack("<16i", memoryview(pcm)[8:]):
    assert all(label or value == 0 for label, value in zip(labels, frame))
print("PASS native CBI file, stream PCM and channel descriptor")
PY
    "$DECODER" --truehd-cbi-wav --truehd-cbi-layout "$WORK/cbi-native-wave.json" \
        "$WORK/cbi.thd" "$WORK/cbi-native.wav" native
    cmp "$WORK/cbi.json" "$WORK/cbi-native-wave.json"
    python3 - "$WORK/cbi.pcm" "$WORK/cbi-native.wav" <<'PYNATIVE'
import struct
import sys
from pathlib import Path

pcm, wave = (Path(path).read_bytes() for path in sys.argv[1:])
assert wave[:4] == b"RIFF" and wave[8:12] == b"WAVE"
assert struct.unpack_from("<I", wave, 4) == (len(wave) - 8,)
assert struct.unpack_from("<HHI", wave, 20) == (0xfffe, 16, 48000)
assert struct.unpack_from("<I", wave, 40) == (0,)
assert wave[60:64] == b"data"
assert struct.unpack_from("<I", wave, 64) == (len(pcm) - 8,)
assert wave[68:] == pcm[8:]
print("PASS native 16-slot CBI WAV preserves PCM and speaker labels")
PYNATIVE
    for layout in 2.0 3.1 5.1 7.1; do
        "$DECODER" --truehd-cbi --format F32LE "$WORK/cbi.thd" - "$layout" > "$WORK/cbi-$layout.pcm"
    done
    python3 - "$WORK" <<'PYTEST'
import math
import struct
import sys
from pathlib import Path

work = Path(sys.argv[1])
native = (work / "cbi.pcm").stat().st_size
frames = (native - 8) // (16 * 4)
for layout, slots in (("2.0", 2), ("3.1", 4), ("5.1", 6), ("7.1", 8)):
    pcm = (work / f"cbi-{layout}.pcm").read_bytes()
    assert struct.unpack_from("<II", pcm) == (48000, slots)
    assert len(pcm) == 8 + frames * slots * 4
    assert all(math.isfinite(value) for (value,) in struct.iter_unpack("<f", memoryview(pcm)[8:]))
print("PASS CBI speaker layouts and Float32 stream format")
PYTEST
    "$DECODER" --truehd-atmos --stream-pcm --format F32LE "$WORK/cbi.thd" - 7.1 > "$WORK/cbi-auto.pcm"
    cmp "$WORK/cbi-7.1.pcm" "$WORK/cbi-auto.pcm"
    "$FFMPEG" -v error -f lavfi -i 'sine=sample_rate=48000:duration=1' -i "$WORK/cbi.thd" \
        -map 0:a -map 1:a -c:a:0 ac3 -c:a:1 copy -mpegts_m2ts_mode 1 "$WORK/cbi.m2ts"
    "$DECODER" --truehd-atmos --stream-pcm --format F32LE --track 1 "$WORK/cbi.m2ts" - 7.1 > "$WORK/cbi-container.pcm"
    cmp "$WORK/cbi-auto.pcm" "$WORK/cbi-container.pcm"
    "$FFMPEG" -v error -i "$WORK/cbi.thd" -c:a copy -strict -2 "$WORK/cbi.mp4"
    "$DECODER" --truehd-atmos --stream-pcm --format F32LE "$WORK/cbi.mp4" - 7.1 > "$WORK/cbi-mp4.pcm"
    cmp "$WORK/cbi-auto.pcm" "$WORK/cbi-mp4.pcm"
    "$DECODER" --truehd-atmos --format F32LE "$WORK/cbi.mp4" "$WORK/cbi.wav" 7.1
    "$FFMPEG" -v error -i "$WORK/cbi.wav" -c:a pcm_f32le -f f32le "$WORK/cbi-wave.pcm"
    python3 - "$WORK/cbi-auto.pcm" "$WORK/cbi.wav" "$WORK/cbi-wave.pcm" <<'PYWAVE'
import struct
import sys
from pathlib import Path

stream, wave, decoded = (Path(path).read_bytes() for path in sys.argv[1:])
assert wave[:4] == b"RIFF" and wave[8:12] == b"WAVE"
assert struct.unpack_from("<I", wave, 40) == (0x63f,)
assert len(decoded) == len(stream) - 8
for source, result in zip(struct.iter_unpack("<8I", stream[8:]), struct.iter_unpack("<8I", decoded)):
    assert result == source[:4] + source[6:8] + source[4:6]
print("PASS CBI 7.1 Float32 WAV speaker order and PCM")
PYWAVE
    printf 'PASS automatic CBI playback routing for raw, AC-3-first M2TS and MP4 inputs\n'
    if "$DECODER" --truehd-cbi --truehd-cbi-layout "$WORK/rejected.json" "$WORK/atmos.thd" "$WORK/rejected.pcm" native; then
        printf 'CBI mode unexpectedly accepted object audio\n' >&2
        exit 1
    fi
    [[ ! -e "$WORK/rejected.pcm" && ! -e "$WORK/rejected.json" ]]
    cat "$WORK/cbi.thd" "$WORK/atmos.thd" > "$WORK/transition.thd"
    if "$DECODER" --truehd-atmos "$WORK/transition.thd" "$WORK/transition.wav" 7.1 \
        2> "$WORK/transition.log"; then
        printf 'CBI mode silently accepted an object presentation change\n' >&2
        exit 1
    fi
    grep -q '^ERROR TrueHD presentation changed from CBI at decoded frame ' "$WORK/transition.log"
    [[ ! -e "$WORK/transition.wav" ]]
    printf 'PASS CBI-to-object transition is reported and incomplete WAV is removed\n'
    python3 - "$WORK/cbi.thd" "$WORK/bad-assignment.thd" <<'PYASSIGNMENT'
import sys
from pathlib import Path

source, target = map(Path, sys.argv[1:])
data = bytearray(source.read_bytes())
assert data[4:8] == bytes.fromhex("f8726fba")
# Declare one decoded slot while retaining the multichannel assignment.
data[31] &= 0xfe
data[32] &= 0x0f
target.write_bytes(data)
PYASSIGNMENT
    "$DECODER" --truehd-atmos --stream-pcm "$WORK/bad-assignment.thd" - 7.1 \
        > "$WORK/bad-assignment.pcm" 2> "$WORK/bad-assignment.log" || true
    if grep -q '^CBI mask=' "$WORK/bad-assignment.log"; then
        printf 'Malformed speaker assignment was routed to CBI\n' >&2
        exit 1
    fi
    python3 - "$WORK/cbi.thd" "$WORK/truncated.thd" <<'PYTRUNCATE'
import sys
from pathlib import Path

source, target = map(Path, sys.argv[1:])
target.write_bytes(source.read_bytes()[:-1])
PYTRUNCATE
    if "$DECODER" --truehd-cbi --truehd-cbi-layout "$WORK/truncated.json" \
        "$WORK/truncated.thd" "$WORK/truncated.pcm" native; then
        printf 'CBI mode unexpectedly accepted a truncated access unit\n' >&2
        exit 1
    fi
    [[ ! -e "$WORK/truncated.pcm" && ! -e "$WORK/truncated.json" ]]
    printf 'PASS truncated CBI access unit and partial export cleanup\n'
fi
