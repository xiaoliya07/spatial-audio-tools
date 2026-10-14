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
