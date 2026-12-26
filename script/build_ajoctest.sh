#!/bin/bash
set -euo pipefail
ac4_build="$1"
gst="$2"
dolby_libraries="$3"
destination="$4"
root="$(cd "$(dirname "$0")/.." && pwd)"
source="$root/EngineSources/Sources/SpecAC4"
forge="$ac4_build/forge-build"
xcrun clang++ -std=c++20 -O2 -Wall -mmacosx-version-min=14.0 \
    -I"$ac4_build/iclforge/libs/objects/include" -I"$ac4_build/iclforge/libs/base/include" \
    -I"$forge/libs/objects/generated" -I"$forge/libs/base/generated" \
    "$source/ajoctest_oamd.cpp" "$forge/libs/objects/libiclforge_objects_static.a" \
    "$forge/libs/base/libiclforge_base_static.a" -o "$destination/ajoctest-oamd"
xcrun clang -arch x86_64 -O2 -Wall -mmacosx-version-min=14.0 \
    "$source/ajoctest.c" -o "$destination/ajoctest" \
    -L"$gst/lib" -L"$dolby_libraries" -lgstapp-1.0 -lgstreamer-1.0 -ldlb_metalib \
    '-Wl,-rpath,@loader_path/../DRPCore/Contents/Frameworks/GStreamer.framework/Versions/1_16/Resources' \
    '-Wl,-rpath,@loader_path/../DRPCore/Contents/PlugIns/gst-plugins-libs'
/bin/cp "$source/ajoctest.py" "$destination/"
