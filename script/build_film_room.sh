#!/bin/bash
set -euo pipefail
output="$SCRIPT_OUTPUT_FILE_0"
mkdir -p "$(dirname "$output")"
xcrun clang -dynamiclib -arch arm64 -isysroot "$SDKROOT" \
    -mmacosx-version-min="$MACOSX_DEPLOYMENT_TARGET" \
    -install_name '@rpath/libFilmRoom.dylib' -framework AudioToolbox \
    "$SCRIPT_INPUT_FILE_0" -o "$output"
if [[ "${CODE_SIGNING_ALLOWED:-NO}" == YES && -n "${EXPANDED_CODE_SIGN_IDENTITY:-}" ]]; then
    /usr/bin/codesign --force --sign "$EXPANDED_CODE_SIGN_IDENTITY" "$output"
fi
