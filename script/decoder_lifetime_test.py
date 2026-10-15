#!/usr/bin/env python3
"""Verify that a demand-limited monitor exits when its owning client exits."""
import json
import os
from pathlib import Path
import signal
import subprocess
import sys
import tempfile
import time

root = Path(__file__).resolve().parent.parent
resources = root / "build/Spatial Audio Tools.app/Contents/Resources"


def alive(pid):
    state = subprocess.run(["/bin/ps", "-p", str(pid), "-o", "stat="],
                           capture_output=True, text=True).stdout.strip()
    return bool(state) and not state.startswith("Z")


with tempfile.TemporaryDirectory(prefix="SpatialDecoderLifetime-") as directory:
    work = Path(directory)
    (work / "playback-demand.json").write_text(json.dumps({"untilSeconds": 0}))
    launcher = """
import subprocess, sys
worker = subprocess.Popen(sys.argv[1:], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
print(worker.pid, flush=True)
sys.stdin.read(1)
"""
    parent = subprocess.Popen([sys.executable, "-c", launcher,
        str(resources / "SpecJOC/specjoc"), "monitor", str(resources / "PlaybackWarmup.ec3"),
        directory, "15"], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
    pid = None
    try:
        pid = int(parent.stdout.readline())
        deadline = time.monotonic() + 5
        while not (work / "objects.admstream").exists() and time.monotonic() < deadline:
            assert alive(pid), "Monitor exited before entering the demand wait"
            time.sleep(0.02)
        assert (work / "objects.admstream").exists(), "Monitor never initialized"
        time.sleep(0.1)
        assert alive(pid), "Monitor must remain alive while its client is alive"
        start = time.monotonic()
        parent.stdin.close()
        parent.wait(timeout=2)
        while alive(pid) and time.monotonic() - start < 3:
            time.sleep(0.02)
        assert not alive(pid), "Demand-limited decoder survived the owning client"
        print(f"PASS demand-wait decoder exits after client termination ({time.monotonic() - start:.3f}s)")
    finally:
        if parent.poll() is None:
            parent.terminate()
            parent.wait(timeout=2)
        if pid is not None and alive(pid):
            os.kill(pid, signal.SIGTERM)
