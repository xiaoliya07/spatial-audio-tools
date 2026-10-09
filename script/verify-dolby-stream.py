"""Regression check: bundled demux + Dolby PCM, including playback backpressure.
No sound is played; PCM is hashed and discarded. Run with an E-AC-3/M4A path.
"""
import argparse
import hashlib
import json
import os
from pathlib import Path
import struct
import subprocess
import tempfile
import time

parser = argparse.ArgumentParser()
parser.add_argument('input', type=Path)
parser.add_argument('--app', type=Path, default=Path('dist/E-AC-3 JOC Decoder 1.3.1.app'))
parser.add_argument('--runs', type=int, default=3)
parser.add_argument('--pace-seconds', type=float, default=0)
args = parser.parse_args()
resources = args.app.resolve() / 'Contents/Resources'
metadata = json.loads(subprocess.check_output([str(resources / 'OpenJOC/ffprobe'), '-v', 'error', '-show_entries', 'format=duration', '-of', 'json', str(args.input)]))
duration = float(metadata['format']['duration'])
reference = None
for run in range(args.runs):
    with tempfile.TemporaryDirectory(prefix='dolby-regression-') as directory:
        source = Path(directory) / ('input' + args.input.suffix)
        source.symlink_to(args.input.resolve())
        with tempfile.TemporaryFile() as errors:
            process = subprocess.Popen([str(resources / 'eac3dec_helper'), '--stream-pcm', '--dolby-root', str(resources / 'DRPCore'), str(source), '-', '7.1.4'], stdout=subprocess.PIPE, stderr=errors, env={**os.environ, 'TMPDIR': directory})
            try:
                header = process.stdout.read(8)
                assert len(header) == 8, header
                rate, channels = struct.unpack('<ii', header)
                assert (rate, channels) == (48000, 12), (rate, channels)
                count, digest = 0, hashlib.sha256()
                started = time.monotonic()
                paused = False
                while block := process.stdout.read(4096 * channels * 4):
                    count += len(block)
                    digest.update(block)
                    seconds = count / rate / channels / 4
                    if run == 0 and seconds < args.pace_seconds:
                        if seconds > 8 and not paused:
                            time.sleep(2)  # pause reader: pipe and decoder must stall safely
                            started += 2
                            paused = True
                        time.sleep(max(0, seconds - (time.monotonic() - started)))
                code = process.wait(timeout=15)
                errors.seek(0)
                diagnostics = errors.read().decode(errors='replace')
                assert code == 0, (code, diagnostics)
                actual = count / rate / channels / 4
                assert abs(actual - duration) < 0.25, (duration, actual, diagnostics)
                result = (count, digest.hexdigest())
                if reference is None:
                    reference = result
                assert result == reference, 'PCM changed between runs'
                print(json.dumps(dict(run=run+1, source_seconds=duration, pcm_seconds=actual, pcm_bytes=count, sha256=result[1], paced=run == 0 and args.pace_seconds > 0)), flush=True)
            finally:
                if process.poll() is None:
                    process.terminate()
                    process.wait(timeout=15)
