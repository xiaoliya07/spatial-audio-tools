#!/usr/bin/env bash
set -euo pipefail
PROJECT_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SOURCE_RESOURCES="${1:-/Users/lichongxuan/Desktop/eac3decode/dist/E-AC-3 JOC Decoder 1.4.0.app/Contents/Resources}"
for name in eac3dec_helper DRPCore CavernRenderer OpenJOC; do
  test -e "$SOURCE_RESOURCES/$name" || { echo "Missing runtime: $SOURCE_RESOURCES/$name" >&2; exit 1; }
  ditto "$SOURCE_RESOURCES/$name" "$PROJECT_ROOT/EngineRuntime/$name"
done
for name in AppIcon.icns Cavern-LICENSE.md Third-Party-Notices.txt; do
  cp "$SOURCE_RESOURCES/$name" "$PROJECT_ROOT/EngineRuntime/$name"
done
