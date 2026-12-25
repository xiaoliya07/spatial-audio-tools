#!/usr/bin/env bash
# Optional macOS arm64 test instrument. Run after script/build_mpegh.sh.
set -euo pipefail
cd "$(dirname "$0")"
v=../../Vendor/libmpegh/decoder
b=../../../.build/libmpegh
cc -std=gnu99 -mmacosx-version-min=14.0 -I"$v/armv8" -I"$v" -I"$v/../test" \
   -DLC_LEVEL_4 -D_ARM_ -Dimpeghd_hoa_ren_block_process=observe \
   -c "$v/impeghd_hoa_decoder.c" -o "$b/observed.o"
cc "$b"/CMakeFiles/ia_mpeghd_testbench.dir/test/*.o \
   "$b"/CMakeFiles/ia_mpeghd_testbench.dir/test/mp4/*.o \
   "$b/observed.o" hoa_probe.c "$b/libia_mpeghd_lib.a" -o "$b/hoa_reference"
