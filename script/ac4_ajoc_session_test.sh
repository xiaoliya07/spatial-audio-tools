#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP_RESOURCES="${AC4_APP_RESOURCES:-$ROOT/build/Spatial Audio Tools.app/Contents/Resources}"
DECODER="$APP_RESOURCES/MacinDecodeAC4/macinac4"
IMS="${1:-/Users/lichongxuan/Downloads/Exercise_Content_2-3/AC4IMS.ac4}"
L3="${2:-/Users/lichongxuan/Downloads/Exercise_Content_2-3/AC4L3.mp4}"
L4="${3:-/Users/lichongxuan/Downloads/Exercise_Content_2-3/AC4L4.mp4}"
TEST_DIR="$(mktemp -d /tmp/AC4AJOCSession.XXXXXX)"
trap 'rm -rf "$TEST_DIR"' EXIT

test -x "$DECODER" || { echo "Missing app-bundled A-JOC decoder: $DECODER" >&2; exit 1; }
xcrun swiftc -parse-as-library -swift-version 6 \
    "$ROOT/Spatial Audio Tools/ADMObjectTimeline.swift" \
    "$ROOT/Spatial Audio Tools/ADMObjectAudio.swift" \
    "$ROOT/Spatial Audio Tools/ADMBWFInput.swift" \
    "$ROOT/Spatial Audio Tools/ADMVisualizationSession.swift" \
    "$ROOT/Tests/AC4AJOCSessionSmoke.swift" -o "$TEST_DIR/AC4AJOCSessionSmoke"

"$DECODER" inspect --format json "$IMS" > "$TEST_DIR/IMS.json"
python3 - "$TEST_DIR/IMS.json" <<'PY'
import json, sys
root = json.load(open(sys.argv[1], encoding="utf-8"))
presentation = root["result"]["inspectResult"]["presentations"][0]
assert presentation["minimal_compatibility_level"]["value"] == 0
assert presentation["summary"]["value"].startswith("Stereo / IMS")
print("PASS IMS identified as channel-based; A-JOC session is not selected")
PY

for spec in "L3|$L3|3|25|15" "L4|$L4|4|30|20"; do
    IFS='|' read -r name input level channels objects <<< "$spec"
    "$DECODER" inspect --format json "$input" > "$TEST_DIR/$name.json"
    python3 - "$TEST_DIR/$name.json" "$level" <<'PY'
import json, sys
root = json.load(open(sys.argv[1], encoding="utf-8"))
presentation = root["result"]["inspectResult"]["presentations"][0]
actual = presentation["minimal_compatibility_level"]["value"]
assert actual == int(sys.argv[2]), f"expected mdcompat {sys.argv[2]}, got {actual}"
PY
    "$TEST_DIR/AC4AJOCSessionSmoke" "$input" "$channels" "$objects" "$APP_RESOURCES"
done
