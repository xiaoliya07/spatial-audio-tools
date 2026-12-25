#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
root="$PWD"
src="$root/Spatial Audio Tools/Binaural"
input="${1:?Supply absolute path to JOC mp4}"
out="${2:?Supply absolute path to new output directory}"
mkdir -p "$out"
for file in Focus.wav ReferenceLevel.wav Volume.wav Music.wav HRTFHQ.wav; do test ! -e "$out/$file" || exit 2; done
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cd "$tmp"
xcrun clang -O2 -c "$src"/Sofa/*/*.c
xcrun clang++ -O2 -std=c++17 -c "$src/BinauralDSPEngine.cpp"
xcrun swiftc -O -D BINAURAL_SMOKE -swift-version 6 -import-objc-header "$src/Binaural.h" "$src"/*.swift "$src"/../{ADMObjectTimeline,ADMBWFInput,SpeakerRoomLayout,SpeakerLayoutRoomSceneView}.swift "$root/Tests/JOCMonitorSmoke.swift" *.o -lc++ -lz -framework Accelerate -o monitor
./monitor "$input" "$root/build/Spatial Audio Tools.app/Contents/Resources" "$out"
