#!/usr/bin/env python3
"""Vendor a relocatable arm64 Python runtime for the embedded JOTR workbench.
Usage: python3 script/prepare_adm_optimizer_runtime.py /path/to/JOTR/.venv/bin/python
Run explicitly when refreshing dependencies; normal Xcode builds use EngineRuntime.
"""
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys

root = Path(__file__).resolve().parent.parent
python = Path(sys.argv[1]).absolute()
info = json.loads(subprocess.check_output([str(python), '-c',
    'import sys,sysconfig,json; print(json.dumps(dict(prefix=sys.base_prefix,stdlib=sysconfig.get_path("stdlib"),packages=sysconfig.get_path("purelib"))))']))
prefix = Path(info['prefix'])
packages = Path(info['packages'])
version = '.'.join(prefix.name.split('.')[:2])
runtime = root / 'EngineRuntime/ADMOptimizer'
runtime.mkdir(parents=True, exist_ok=True)
python_home = runtime / 'Python'
if python_home.exists():
    shutil.rmtree(python_home)
(python_home / 'bin').mkdir(parents=True)
shutil.copy2(prefix / 'Resources/Python.app/Contents/MacOS/Python', python_home / 'bin/python3')
shutil.copy2(prefix / 'Python', python_home / 'Python')
stdlib = python_home / f'lib/python{version}'
shutil.copytree(info['stdlib'], stdlib, ignore=shutil.ignore_patterns(
    'site-packages', '__pycache__', 'test', 'tests', 'idlelib', 'tkinter', 'turtledemo', 'ensurepip', 'config-*', '_tkinter*'))
for item in (prefix / 'lib').glob('*.dylib'):
    if item.is_symlink():
        continue
    shutil.copy2(item, python_home / 'lib' / item.name)
site = stdlib / 'site-packages'
site.mkdir()
# Include the installed dependency graph, including lazy librosa/Numba imports.
dependency_script = r"""
import importlib.metadata as md, json
from packaging.requirements import Requirement
pending = ["numpy", "scipy", "soundfile", "librosa"]
seen, entries = set(), set()
while pending:
    name = pending.pop()
    dist = md.distribution(name)
    identity = dist.metadata["Name"].lower().replace("_", "-")
    if identity in seen:
        continue
    seen.add(identity)
    for file in dist.files or []:
        top = file.parts[0]
        if top not in ("..", ".") and not top.startswith("__editable__"):
            entries.add(top)
    for specification in dist.requires or []:
        requirement = Requirement(specification)
        if requirement.marker is None or requirement.marker.evaluate({"extra": ""}):
            pending.append(requirement.name)
print(json.dumps(sorted(entries)))
"""
entries = json.loads(subprocess.check_output([str(python), '-c', dependency_script]))
for name in entries:
    item = packages / name
    dest = site / name
    if item.is_dir():
        shutil.copytree(item, dest, ignore=shutil.ignore_patterns('__pycache__', 'tests'))
    elif item.is_file():
        shutil.copy2(item, dest)
# Remove framework absolute load paths so the app can move to another Mac.
for item in python_home.rglob('*'):
    if not item.is_file() or item.is_symlink():
        continue
    magic = item.open('rb').read(4)
    if magic not in (b'\xcf\xfa\xed\xfe', b'\xca\xfe\xba\xbe', b'\xfe\xed\xfa\xcf'):
        continue
    archs = subprocess.check_output(['lipo', '-archs', str(item)], text=True).strip().split()
    if len(archs) > 1:
        subprocess.run(['lipo', str(item), '-thin', 'arm64', '-output', str(item)], check=True)
    links = subprocess.check_output(['otool', '-L', str(item)], text=True).splitlines()[1:]
    for line in links:
        dependency = line.strip().split(' (')[0]
        if dependency.startswith(str(prefix) + '/'):
            relative = Path(dependency).relative_to(prefix)
            target = python_home / relative
            if not target.exists():
                raise SystemExit(f'Missing Python dependency: {dependency}')
            replacement = '@loader_path/' + os.path.relpath(target, item.parent)
            subprocess.run(['install_name_tool', '-change', dependency, replacement, str(item)], check=True)
    subprocess.run(['codesign', '--force', '--sign', '-', str(item)], check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
launcher = runtime / 'run-python'
launcher.write_text('''#!/bin/sh
set -eu
ADM_RUNTIME_DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
export PYTHONHOME="$ADM_RUNTIME_DIR/Python"
export PYTHONPATH="$ADM_RUNTIME_DIR"
export PYTHONDONTWRITEBYTECODE=1
export PYTHONNOUSERSITE=1
export OPENBLAS_NUM_THREADS=1
export OMP_NUM_THREADS=1
ADM_CACHE_ROOT="${TMPDIR:-/tmp}/spatial-audio-adm-optimizer"
mkdir -p "$ADM_CACHE_ROOT/numba"
export NUMBA_CACHE_DIR="$ADM_CACHE_ROOT/numba"
exec "$ADM_RUNTIME_DIR/Python/bin/python3" "$@"
''')
launcher.chmod(0o755)
shutil.copy2(prefix / 'lib/python3.13/LICENSE.txt', runtime / 'Python-LICENSE.txt')
subprocess.run([str(launcher), '-c', 'import numpy, scipy.signal, soundfile, librosa; librosa.feature.melspectrogram(y=numpy.zeros(4096), sr=48000); print("ADM optimization runtime ready")'], check=True)
