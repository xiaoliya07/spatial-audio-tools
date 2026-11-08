#!/usr/bin/env bash
set -euo pipefail
PROJECT_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TEST_DIR="$(mktemp -d /tmp/AC4DecoderOptions.XXXXXX)"
trap 'rm -rf "$TEST_DIR"' EXIT
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
xcrun swiftc -parse-as-library -swift-version 6 -target arm64-apple-macos14.0 \
    "$PROJECT_ROOT/Spatial Audio Tools/AC4DecoderOptions.swift" \
    "$PROJECT_ROOT/Tests/AC4DecoderOptionsSmoke.swift" -o "$TEST_DIR/ac4-decoder-options-test"
"$TEST_DIR/ac4-decoder-options-test"
