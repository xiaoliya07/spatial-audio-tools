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
SPEC_BUILD="$DERIVED_FILE_DIR/SpecJOC"
/bin/bash "$SRCROOT/script/build_spec_joc.sh" "$SPEC_BUILD"
SPEC_RESOURCES="$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH/SpecJOC"
/bin/mkdir -p "$SPEC_RESOURCES"
/bin/cp "$SPEC_BUILD/specjoc" "$SPEC_RESOURCES/specjoc"
/bin/cp "$SRCROOT/EngineSources/Sources/SpecJOC/README.md" "$SPEC_RESOURCES/README.md"
