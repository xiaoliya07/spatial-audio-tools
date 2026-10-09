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
