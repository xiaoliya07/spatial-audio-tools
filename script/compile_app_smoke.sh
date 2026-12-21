#!/usr/bin/env bash
# Source from a test runner with PROJECT_ROOT, TEST_DIR and APP_BUNDLE set.
compile_app_smoke() {
    local source
    local -a SOURCES
    SOURCES=("$PROJECT_ROOT/Spatial Audio Tools/ADMOptimization/"*.swift)
    sed '/^@main$/d' "$PROJECT_ROOT/Spatial Audio Tools/Spatial_Audio_ToolsApp.swift" > "$TEST_DIR/AppSupport.swift"
    SOURCES+=("$TEST_DIR/AppSupport.swift")
    for source in "$PROJECT_ROOT/Spatial Audio Tools/"*.swift; do
        [[ "$source" == */Spatial_Audio_ToolsApp.swift ]] || SOURCES+=("$source")
    done
    local binaural="$PROJECT_ROOT/Spatial Audio Tools/Binaural"
    mkdir -p "$TEST_DIR/dsp"
    (
        cd "$TEST_DIR/dsp"
        xcrun clang -O2 -c "$binaural"/Sofa/*/*.c
        xcrun clang++ -O2 -std=c++17 -c "$binaural/BinauralDSPEngine.cpp"
    )
    SOURCES+=("$binaural"/*.swift)
    xcrun swiftc -D BINAURAL_APP -import-objc-header "$binaural/Binaural.h" "$TEST_DIR"/dsp/*.o -lc++ -lz -framework Accelerate -j 6 -O -parse-as-library -swift-version 6 -enable-upcoming-feature InferIsolatedConformances -enable-upcoming-feature NonisolatedNonsendingByDefault -enable-upcoming-feature MemberImportVisibility -target arm64-apple-macosx14.0 \
        -L "$APP_BUNDLE/Contents/Frameworks" -lFilmRoom -Xlinker -rpath -Xlinker "$APP_BUNDLE/Contents/Frameworks" \
        "${SOURCES[@]}" "$1" -o "$2"
}
