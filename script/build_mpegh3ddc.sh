#!/bin/bash
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
env="$root/build/mh-app-env"
if [[ ! -x "$env/bin/pyinstaller" ]]; then
    python3 -m venv "$env"
    "$env/bin/python" -m pip install numpy==2.5.5 pyinstaller==6.22.3
fi
mkdir -p "$2"
xcrun clang -O3 -dynamiclib "$root/EngineSources/Sources/mpegh3ddc/fast_window.c" -o "$2/mh_window.dylib"
args=(--add-binary "$2/mh_window.dylib:.")
for model in usac-models fdp igf ltpf mdst hoa hoa-directions; do
    args+=(--add-data "$1/$model.bin:.")
done
"$env/bin/python" -m PyInstaller --noconfirm --log-level WARN --name mpegh3ddc --onedir \
    --specpath "$2" --distpath "$2/dist" --workpath "$2/work" "${args[@]}" \
    "$root/EngineSources/Sources/mpegh3ddc/app_decoder.py"
mkdir -p "$3"
rsync -a --delete "$2/dist/mpegh3ddc/" "$3/"
cp "$root/EngineSources/Vendor/libmpegh/"LICENSE* "$3/"
