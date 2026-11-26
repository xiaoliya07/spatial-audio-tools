#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
VENDOR="$ROOT/EngineSources/Vendor/MacinDecode-AC4-Core"
OUTPUT="${1:-$ROOT/EngineRuntime/MacinDecodeAC4}"
SPEC="${MACINDECODE_AC4_SPEC_DIR:-$VENDOR/spec}"
CARGO_BIN="${CARGO_BIN:-$(command -v cargo || true)}"

if [[ -z "$CARGO_BIN" || ! -x "$CARGO_BIN" ]]; then
    echo 'Rust Cargo was not found; set CARGO_BIN to the Rust 1.98 cargo executable.' >&2
    exit 1
fi

for required in \
    "$SPEC/generated/ts103190_pdf_tables.rs" \
    "$SPEC/ts_103190_tables.c" \
    "$SPEC/ts_103190_tables_part2.c"; do
    if [[ ! -s "$required" ]]; then
        cat >&2 <<EOF
Missing local ETSI AC-4 decode tables: $required
Prepare the pinned official standards/tables with:
  cd "$VENDOR"
  python3 -m pip install -r scripts/requirements-spec.txt
  scripts/fetch_specs.py
  scripts/generate_spec_tables.py
The standards and generated tables are local build inputs and are not redistributed.
EOF
        exit 1
    fi
done

PATCH_NAMES=(ac4-raw-window-pcm.patch ac4-channel-pcm.patch ac4-adm-rf64-alignment.patch ac4-adm-dolby-profile.patch ac4-adm-interpolation.patch)
SOURCE="$VENDOR"
for patch_name in "${PATCH_NAMES[@]}"; do
    patch="$ROOT/EngineSources/Patches/$patch_name"
    if git -C "$VENDOR" apply --reverse --check "$patch" 2>/dev/null; then
        continue
    fi
    if [[ "$SOURCE" == "$VENDOR" ]]; then
        WORK="$(mktemp -d)"
        trap 'rm -rf "$WORK"' EXIT
        rsync -a --exclude=/.git --exclude=/target "$VENDOR/" "$WORK/"
        SOURCE="$WORK"
    fi
    (cd "$SOURCE" && git apply "$patch")
done

MACINDECODE_AC4_SPEC_DIR="$SPEC" "$CARGO_BIN" build --locked --release --manifest-path "$SOURCE/Cargo.toml" \
    -p macindecode-ac4-cli --features audio-decode
mkdir -p "$OUTPUT"
cp "$SOURCE/target/release/macinac4" "$OUTPUT/macinac4"
cp "$VENDOR/LICENSE" "$OUTPUT/LICENSE"
cat > "$OUTPUT/UPSTREAM.md" <<EOF
AC-4 A-JOC decoder built from MacinDecode-AC4-Core.
Source: https://github.com/SakuzyPeng/MacinDecode-AC4-Core
Pinned revision: $(git -C "$VENDOR" rev-parse HEAD)
Local patches in EngineSources/Patches: ${PATCH_NAMES[*]}
Build feature: audio-decode
EOF
chmod +x "$OUTPUT/macinac4"
printf 'Built AC-4 A-JOC decoder at %s\n' "$OUTPUT/macinac4"
