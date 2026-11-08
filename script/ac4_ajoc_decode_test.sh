#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DECODER="${AC4_DECODER_BIN:-$ROOT/EngineRuntime/MacinDecodeAC4/macinac4}"
IMS="${1:-/Users/lichongxuan/Downloads/Exercise_Content_2-3/AC4IMS.ac4}"
L3="${2:-/Users/lichongxuan/Downloads/Exercise_Content_2-3/AC4L3.mp4}"
L4="${3:-/Users/lichongxuan/Downloads/Exercise_Content_2-3/AC4L4.mp4}"
TEST_DIR="$(mktemp -d /tmp/AC4AJOCDecode.XXXXXX)"
trap 'rm -rf "$TEST_DIR"' EXIT

test -x "$DECODER" || { echo "Missing A-JOC decoder: $DECODER" >&2; exit 1; }
for input in "$IMS" "$L3" "$L4"; do test -r "$input" || { echo "Missing AC-4 sample: $input" >&2; exit 1; }; done
xcrun swiftc -parse-as-library -swift-version 6 \
    "$ROOT/Spatial Audio Tools/ADMObjectTimeline.swift" \
    "$ROOT/Spatial Audio Tools/ADMBWFInput.swift" \
    "$ROOT/Tests/AC4AJOCDecodeSmoke.swift" -o "$TEST_DIR/AC4AJOCDecodeSmoke"

for spec in "IMS:$IMS:0:0:0" "L3:$L3:3:25:15" "L4:$L4:4:30:20"; do
    IFS=: read -r name input level minimum_channels minimum_objects <<< "$spec"
    report="$TEST_DIR/$name.json"
    "$DECODER" inspect --format json "$input" > "$report"
    python3 - "$report" "$level" <<'PY'
import json, sys
root = json.load(open(sys.argv[1], encoding="utf-8"))
inspection = root["result"]["inspectResult"]
presentations = inspection["presentations"]
assert len(presentations) == 1, f"expected one selected presentation, got {len(presentations)}"
compatibility = presentations[0]["minimal_compatibility_level"]
assert compatibility["status"] == "present", compatibility
assert compatibility["value"] == int(sys.argv[2]), compatibility
print(f"PASS {presentations[0]['summary']['value']}: mdcompat={compatibility['value']}")
PY
    if [[ "$minimum_channels" == 0 ]]; then
        continue
    fi
    output="$TEST_DIR/$name-adm.wav"
    if ! "$DECODER" export-full-adm-bwf --output "$output" "$input" > "$TEST_DIR/$name-export.log" 2>&1; then
        cat "$TEST_DIR/$name-export.log" >&2
        exit 1
    fi
    "$TEST_DIR/AC4AJOCDecodeSmoke" "$output" "$minimum_channels" "$minimum_objects"
done
