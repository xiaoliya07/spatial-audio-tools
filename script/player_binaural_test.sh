#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
root="$PWD"
src="$root/Spatial Audio Tools/Binaural"
bundle="$root/build/Spatial Audio Tools.app/Contents"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cd "$tmp"
mkdir -p Test.app/Contents/MacOS
ln -s "$bundle/Resources" Test.app/Contents/Resources
echo '<plist version="1.0"><dict><key>CFBundleIdentifier</key><string>local.binaural.player.test</string><key>CFBundleExecutable</key><string>Test</string></dict></plist>' >Test.app/Contents/Info.plist
xcrun clang -O2 -c "$src"/Sofa/*/*.c
xcrun clang++ -O2 -std=c++17 -c "$src/BinauralDSPEngine.cpp"
sed '/^@main$/d' "$src/../Spatial_Audio_ToolsApp.swift" > App.swift
sources=(App.swift "$src"/../ADMOptimization/*.swift)
for f in "$root/Spatial Audio Tools/"*.swift; do
 case "$f" in */Spatial_Audio_ToolsApp.swift) continue;; esac
 sources+=("$f")
done
xcrun swiftc -j 6 -Onone -D BINAURAL_APP -D BINAURAL_SMOKE -swift-version 6 -target arm64-apple-macosx14.0 -enable-upcoming-feature InferIsolatedConformances -enable-upcoming-feature NonisolatedNonsendingByDefault -import-objc-header "$src/Binaural.h" "$src"/*.swift "${sources[@]}" "$root/Tests/PlayerBinauralSmoke.swift" "$root/Tests/ADMBWFInputSmoke.swift" *.o -lc++ -lz -framework Accelerate -L "$bundle/Frameworks" -lFilmRoom -Xlinker -rpath -Xlinker "$bundle/Frameworks" -o Test.app/Contents/MacOS/Test
Test.app/Contents/MacOS/Test "$src/KEMAR.sofa"
