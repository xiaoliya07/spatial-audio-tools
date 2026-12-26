#!/usr/bin/env bash
set -euo pipefail

source_dir="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$source_dir/../../.." && pwd)"
work="${SPECAC4_BUILD_DIR:-$root/build/specac4}"
revision=63eec33fa2a919fd59cef8120423201ff2ebf4ca
mkdir -p "$work"
if [[ ! -e "$work/iclforge/.git" ]]; then
    git init "$work/iclforge"
    git -C "$work/iclforge" remote add origin https://github.com/iainchesworthlabs/iclforge.git
fi
if ! git -C "$work/iclforge" cat-file -e "$revision^{commit}" 2>/dev/null; then
    git -C "$work/iclforge" fetch --depth 1 origin "$revision"
fi
if [[ "$(git -C "$work/iclforge" rev-parse --verify HEAD 2>/dev/null || true)" != "$revision" ]]; then
    git -C "$work/iclforge" checkout --detach "$revision"
fi
for patch in "$source_dir/forge-adm.patch" "$source_dir/forge-presentation-gain.patch" "$source_dir/forge-eb3.patch" "$source_dir/forge-ac4-layout.patch"; do
    if ! git -C "$work/iclforge" apply --reverse --check "$patch" 2>/dev/null; then
        git -C "$work/iclforge" apply "$patch"
    fi
done
boost=("-DCMAKE_POLICY_DEFAULT_CMP0167=OLD")
if [[ -n "${BOOST_ROOT:-}" ]]; then
    boost+=("-DCMAKE_PREFIX_PATH=$BOOST_ROOT")
    if [[ -f "$BOOST_ROOT/boost/version.hpp" ]]; then
        boost+=("-DBoost_INCLUDE_DIR=$BOOST_ROOT" -DBoost_NO_BOOST_CMAKE=ON)
    fi
fi
platform=()
if [[ "$(uname -s)" == Darwin ]]; then
    platform=("-DCMAKE_OSX_DEPLOYMENT_TARGET=26.0")
fi
cmake -S "$work/iclforge" -B "$work/forge-build" -DCMAKE_BUILD_TYPE=Release \
    -DICLFORGE_BUILD_GUI=OFF -DICLFORGE_BUILD_HEARTH=OFF -DICLFORGE_BUILD_TESTS=OFF \
    -DICLFORGE_BUILD_EXAMPLES=OFF -DICLFORGE_BUILD_CAPI=OFF -DICLFORGE_BUILD_ADM=ON \
    -DICLFORGE_BUILD_IAMF=OFF "${boost[@]+"${boost[@]}"}" "${platform[@]+"${platform[@]}"}"
cmake --build "$work/forge-build" --target forge --parallel "${SPECAC4_JOBS:-8}"
