#!/bin/sh
set -eu
RUNTIME="$SRCROOT/EngineRuntime"
for relative in eac3dec_helper CavernRenderer/CavernRenderer OpenJOC/openjoc OpenJOC/ffmpeg OpenJOC/ffprobe; do
    if [ ! -x "$RUNTIME/$relative" ]; then
        echo "error: Missing executable: EngineRuntime/$relative" >&2
        exit 1
    fi
done
for relative in DRPCore/Contents/Frameworks/GStreamer.framework OpenJOC/lib AppIcon.icns; do
    if [ ! -e "$RUNTIME/$relative" ]; then
        echo "error: Missing runtime resource: EngineRuntime/$relative" >&2
        exit 1
    fi
done
/usr/bin/ditto "$RUNTIME" "$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH"
ADM_OPTIMIZER="$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH/ADMOptimizer"
if [ ! -x "$ADM_OPTIMIZER/run-python" ]; then
    echo "error: Missing ADM optimization runtime; run script/prepare_adm_optimizer_runtime.py" >&2
    exit 1
fi
/usr/bin/rsync -a --delete --delete-excluded --exclude '__pycache__' --exclude '*.pyc' \
    "$SRCROOT/EngineSources/Sources/ADMOptimizer/jotr/" "$ADM_OPTIMIZER/jotr/"
# Bundle the existing amdl core when its source checkout is available. The
# SwiftUI page invokes this binary directly and uses amdl's shared user config.
AMDL_SOURCE_ROOT="${AMDL_SOURCE_ROOT:-$HOME/Downloads/amdl}"
AMDL_BINARY="$AMDL_SOURCE_ROOT/build/Apple Music 下载器.app/Contents/Resources/amdl"
if [ -x "$AMDL_BINARY" ]; then
    AMDL_RESOURCES="$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH/AppleMusic"
    /bin/mkdir -p "$AMDL_RESOURCES"
    /bin/cp "$AMDL_BINARY" "$AMDL_RESOURCES/amdl"
    if [ -f "$AMDL_SOURCE_ROOT/LICENSE" ]; then
        /bin/cp "$AMDL_SOURCE_ROOT/LICENSE" "$AMDL_RESOURCES/LICENSE"
    fi
    /bin/cp "$AMDL_SOURCE_ROOT/cmd/amdl-gui/config.yaml.example" "$AMDL_RESOURCES/config.yaml.example"
    if [ -x /opt/homebrew/bin/ffmpeg ]; then
    /bin/rm -f "$AMDL_RESOURCES/ffmpeg"
    /bin/cp /opt/homebrew/bin/ffmpeg "$AMDL_RESOURCES/ffmpeg"
    elif [ -x /usr/local/bin/ffmpeg ]; then
        /bin/rm -f "$AMDL_RESOURCES/ffmpeg"
        /bin/cp /usr/local/bin/ffmpeg "$AMDL_RESOURCES/ffmpeg"
    fi
fi
# Compile the small wrapper when its source changes; bundled DRP stays pinned.
HELPER_BUILD="$DERIVED_FILE_DIR/DolbyHelper"
/bin/mkdir -p "$HELPER_BUILD"
HELPER_SOURCE="$SRCROOT/EngineSources/Sources/DolbyHelper/eac3dec_helper.c"
GST_RESOURCES="$RUNTIME/DRPCore/Contents/Frameworks/GStreamer.framework/Versions/1_16/Resources"
for name in eac3dec_helper truededecode; do
    HELPER="$HELPER_BUILD/$name"
    set --
    if [ "$name" = truededecode ]; then set -- -DTRUEHD_DECODER; fi
    if [ ! -x "$HELPER" ] || [ "$HELPER_SOURCE" -nt "$HELPER" ] || [ "${HELPER_SOURCE%/*}/truehd_cbi.h" -nt "$HELPER" ] || [ "$0" -nt "$HELPER" ]; then
        xcrun clang -arch x86_64 -O2 -Wall "$@" "$HELPER_SOURCE" -o "$HELPER" \
            -L"$GST_RESOURCES/lib" -lgstreamer-1.0.0 -mmacosx-version-min=14.0 \
            '-Wl,-rpath,@loader_path/DRPCore/Contents/Frameworks/GStreamer.framework/Versions/1_16/Resources' \
            '-Wl,-rpath,@loader_path/DRPCore/Contents/PlugIns/gst-plugins-libs'
    fi
    /bin/cp "$HELPER" "$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH/$name"
done
SPEC_BUILD="$DERIVED_FILE_DIR/SpecJOC"
/bin/bash "$SRCROOT/script/build_spec_joc.sh" "$SPEC_BUILD"
SPEC_RESOURCES="$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH/SpecJOC"
/bin/mkdir -p "$SPEC_RESOURCES"
/bin/cp "$SPEC_BUILD/specjoc" "$SPEC_RESOURCES/specjoc"
/bin/cp "$SRCROOT/EngineSources/Sources/SpecJOC/README.md" "$SPEC_RESOURCES/README.md"

ADM_OUTPUT_BUILD="$DERIVED_FILE_DIR/ADMBWFOutput"
/bin/bash "$SRCROOT/script/build_adm_bwf_output.sh" "$ADM_OUTPUT_BUILD"
/bin/cp "$ADM_OUTPUT_BUILD/admbwfoutput" "$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH/admbwfoutput"

AC4_BUILD="$DERIVED_FILE_DIR/MacinDecodeAC4"
if [ -x "$RUNTIME/MacinDecodeAC4/macinac4" ] \
   && [ -f "$RUNTIME/MacinDecodeAC4/LICENSE" ] \
   && [ -f "$RUNTIME/MacinDecodeAC4/UPSTREAM.md" ]; then
    /bin/mkdir -p "$AC4_BUILD"
    /bin/cp "$RUNTIME/MacinDecodeAC4/macinac4" "$AC4_BUILD/macinac4"
    /bin/cp "$RUNTIME/MacinDecodeAC4/LICENSE" "$AC4_BUILD/LICENSE"
    /bin/cp "$RUNTIME/MacinDecodeAC4/UPSTREAM.md" "$AC4_BUILD/UPSTREAM.md"
else
    /bin/bash "$SRCROOT/script/build_ac4_decoder.sh" "$AC4_BUILD"
fi
AC4_RESOURCES="$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH/MacinDecodeAC4"
/bin/mkdir -p "$AC4_RESOURCES"
/bin/cp "$AC4_BUILD/macinac4" "$AC4_RESOURCES/macinac4"
/bin/cp "$AC4_BUILD/LICENSE" "$AC4_RESOURCES/LICENSE"
/bin/cp "$AC4_BUILD/UPSTREAM.md" "$AC4_RESOURCES/UPSTREAM.md"

SPEC_AC4_BUILD="${SPECAC4_BUILD_DIR:-$SRCROOT/build/specac4}"
SPEC_AC4_SOURCE="$SRCROOT/EngineSources/Sources/SpecAC4"
SPEC_AC4_RESOURCES="$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH/SpecAC4"
/bin/mkdir -p "$SPEC_AC4_RESOURCES"
/bin/cp "$SPEC_AC4_SOURCE"/adm_export_metadata.py "$SPEC_AC4_SOURCE"/adm_master.py "$SPEC_AC4_SOURCE"/wave_adm.py "$SPEC_AC4_RESOURCES/"
if [ -x "$SPEC_AC4_BUILD/forge-build/bin/forge" ] && [ -f "$SPEC_AC4_BUILD/iclforge/LICENSE" ]; then
    /bin/cp "$SPEC_AC4_BUILD/forge-build/bin/forge" "$SPEC_AC4_RESOURCES/forge"
    /bin/cp "$SPEC_AC4_BUILD/iclforge/LICENSE" "$SPEC_AC4_RESOURCES/LICENSE"
    /bin/cp "$SPEC_AC4_SOURCE"/specac4.py "$SPEC_AC4_SOURCE"/decode.py \
        "$SPEC_AC4_SOURCE"/checkpoint.py \
        "$SPEC_AC4_SOURCE"/synthesis.py "$SPEC_AC4_SOURCE"/README.md \
        "$SPEC_AC4_SOURCE"/forge-adm.patch "$SPEC_AC4_SOURCE"/forge-eb3.patch "$SPEC_AC4_RESOURCES/"
else
    echo "warning: SpecAC4 runtime is absent. Run EngineSources/Sources/SpecAC4/build_backend.sh to enable AC-4 decoding."
fi
MPEGH_BUILD="$DERIVED_FILE_DIR/MPEGH"
/bin/bash "$SRCROOT/script/build_mpegh.sh" "$MPEGH_BUILD"
MPEGH_RESOURCES="$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH/MPEGH"
/bin/mkdir -p "$MPEGH_RESOURCES"
/bin/cp "$MPEGH_BUILD/ia_mpeghd_testbench" "$MPEGH_RESOURCES/ia_mpeghd_testbench"
for notice in LICENSE LICENSE2 README.md; do
    /bin/cp "$SRCROOT/EngineSources/Vendor/libmpegh/$notice" "$MPEGH_RESOURCES/$notice"
done

/bin/bash "$SRCROOT/script/build_mpegh3ddc.sh" "$MPEGH_BUILD" "$DERIVED_FILE_DIR/NativeMPEGH" "$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH/MPEGH3DDC"
VIVID_BUILD="$DERIVED_FILE_DIR/AudioVivid"
/bin/bash "$SRCROOT/script/build_vivid.sh" "$VIVID_BUILD"
VIVID_RESOURCES="$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH/AudioVivid"
/bin/mkdir -p "$VIVID_RESOURCES"
/bin/cp "$VIVID_BUILD/vivid" "$VIVID_RESOURCES/vivid"
/bin/cp "$SRCROOT/EngineSources/Vendor/avs3audio/UPSTREAM.md" "$VIVID_RESOURCES/UPSTREAM.md"
