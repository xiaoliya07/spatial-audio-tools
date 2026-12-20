#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
root="$PWD"
src="$root/Spatial Audio Tools/Binaural"
sofa="${1:-$root/build/kemar.sofa}"
long="${2:-}"
if [[ "$sofa" != /* ]]; then sofa="$root/$sofa"; fi
if [[ -n "$long" && "$long" != /* ]]; then long="$root/$long"; fi
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cd "$tmp"
xcrun clang -O2 -c "$src"/Sofa/*/*.c
xcrun clang++ -O2 -std=c++17 -c "$src/BinauralDSPEngine.cpp"
xcrun clang++ -O2 -std=c++17 -I"$src" "$root/Tests/BinauralReference.cpp" *.o -lz -framework Accelerate -o reference
./reference "$sofa" "$long"
if [[ -f "$src/KEMAR.sofa" ]]; then
    xcrun clang++ -O2 -std=c++17 -I"$src" "$root/Tests/BinauralClarity.cpp" *.o -lz -framework Accelerate -o clarity
    ./clarity "$src/KEMAR.sofa"
fi
xcrun swiftc -O -D BINAURAL_SMOKE -swift-version 6 -import-objc-header "$src/Binaural.h" "$src"/*.swift "$src"/../{ADMObjectTimeline,ADMBWFInput,SpeakerRoomLayout,SpeakerLayoutRoomSceneView}.swift "$root/Tests/BinauralSmoke.swift" "$root/Tests/ADMBWFInputSmoke.swift" *.o -lc++ -lz -framework Accelerate -o smoke
./smoke "$sofa" "$long"
