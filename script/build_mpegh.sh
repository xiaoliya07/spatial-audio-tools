#!/usr/bin/env bash
set -euo pipefail
PROJECT_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
MPEGH_BUILD="${1:-$PROJECT_ROOT/.build/libmpegh}"
CMAKE_BIN="$(command -v cmake || true)"
if [[ -z "$CMAKE_BIN" ]]; then
    for candidate in /opt/homebrew/bin/cmake /usr/local/bin/cmake; do
        if [[ -x "$candidate" ]]; then CMAKE_BIN="$candidate"; break; fi
    done
fi
if [[ -z "$CMAKE_BIN" ]]; then
    echo 'error: CMake is required to build the bundled MPEG-H decoder.' >&2
    exit 1
fi
"$CMAKE_BIN" -S "$PROJECT_ROOT/EngineSources/Vendor/libmpegh" -B "$MPEGH_BUILD" \
    -DCMAKE_BUILD_TYPE=Release -DLC_LEVEL_4=ON -DCMAKE_OSX_DEPLOYMENT_TARGET=14.0
"$CMAKE_BIN" --build "$MPEGH_BUILD" --target ia_mpeghd_testbench --parallel 8

# Data-only dependency for the independent frequency-domain reader.
cc "$PROJECT_ROOT/EngineSources/Sources/mpegh3ddc/model_data.c" \
    "$MPEGH_BUILD/libia_mpeghd_lib.a" -o "$MPEGH_BUILD/export_models"
"$MPEGH_BUILD/export_models" > "$MPEGH_BUILD/usac-models.tmp"
mv "$MPEGH_BUILD/usac-models.tmp" "$MPEGH_BUILD/usac-models.bin"
"$MPEGH_BUILD/export_models" filters > "$MPEGH_BUILD/ltpf.tmp"
mv "$MPEGH_BUILD/ltpf.tmp" "$MPEGH_BUILD/ltpf.bin"
"$MPEGH_BUILD/export_models" prediction > "$MPEGH_BUILD/fdp.tmp"
mv "$MPEGH_BUILD/fdp.tmp" "$MPEGH_BUILD/fdp.bin"
"$MPEGH_BUILD/export_models" mdst > "$MPEGH_BUILD/mdst.tmp"
mv "$MPEGH_BUILD/mdst.tmp" "$MPEGH_BUILD/mdst.bin"
"$MPEGH_BUILD/export_models" igf > "$MPEGH_BUILD/igf.tmp"
mv "$MPEGH_BUILD/igf.tmp" "$MPEGH_BUILD/igf.bin"
"$MPEGH_BUILD/export_models" hoa > "$MPEGH_BUILD/hoa.tmp"
mv "$MPEGH_BUILD/hoa.tmp" "$MPEGH_BUILD/hoa.bin"
"$MPEGH_BUILD/export_models" directions > "$MPEGH_BUILD/hoa-directions.tmp"
mv "$MPEGH_BUILD/hoa-directions.tmp" "$MPEGH_BUILD/hoa-directions.bin"
