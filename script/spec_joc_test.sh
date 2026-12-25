#!/usr/bin/env bash
set -euo pipefail
PROJECT_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
ENGINE_BUILD="$PROJECT_ROOT/build/SpecJOC"
mkdir -p "$ENGINE_BUILD"
SOURCES=()
for path in "$PROJECT_ROOT"/EngineSources/Sources/SpecJOC/*.swift; do
    [[ "$(basename "$path")" == CLI.swift ]] || SOURCES+=("$path")
done
xcrun swiftc -O -parse-as-library -swift-version 6 "${SOURCES[@]}" \
    "$PROJECT_ROOT/Tests/SpecJOCSmoke.swift" "$PROJECT_ROOT/Tests/SpecPipelineChecks.swift" "$PROJECT_ROOT/Tests/SpecAudioChecks.swift" \
    "$PROJECT_ROOT/Tests/SpecDecoderBoundaryChecks.swift" -o "$ENGINE_BUILD/specjoc-tests"
"$ENGINE_BUILD/specjoc-tests" "$@"
xcrun swiftc -O -parse-as-library -swift-version 6 "${SOURCES[@]}" \
    "$PROJECT_ROOT/EngineSources/Sources/SpecJOC/CLI.swift" -o "$ENGINE_BUILD/specjoc"
