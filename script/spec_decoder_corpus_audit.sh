#!/usr/bin/env bash
set -euo pipefail
PROJECT_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
mkdir -p "$PROJECT_ROOT/build/SpecJOC"
SOURCES=()
for path in "$PROJECT_ROOT"/EngineSources/Sources/SpecJOC/*.swift; do
    [[ "$(basename "$path")" == CLI.swift ]] || SOURCES+=("$path")
done
xcrun swiftc -O -parse-as-library -swift-version 6 "${SOURCES[@]}" \
    "$PROJECT_ROOT/Tests/SpecDecoderCorpusAudit.swift" -o "$PROJECT_ROOT/build/SpecJOC/corpus-audit"
"$PROJECT_ROOT/build/SpecJOC/corpus-audit" "$@"
