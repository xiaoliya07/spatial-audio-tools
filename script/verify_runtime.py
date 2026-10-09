"""Verify bundled engine bytes against the imported, Git-tracked runtime."""
import argparse
import hashlib
import json
from pathlib import Path

parser = argparse.ArgumentParser()
parser.add_argument('--resources', type=Path)
args = parser.parse_args()
project = Path(__file__).resolve().parent.parent
root = args.resources or project / 'EngineRuntime'
manifest = json.loads((project / 'EngineRuntime.sha256.json').read_text())
for name, expected in manifest.items():
    path = root / name
    if not path.is_file() or hashlib.sha256(path.read_bytes()).hexdigest() != expected:
        raise SystemExit(f'Runtime missing or changed: {path}')
print(f'PASS {len(manifest)} runtime files match imported engine SHA-256 hashes')
