"""Stage the arm64 FFmpeg tools and their transitive libraries together."""
from pathlib import Path
import os
import shutil
import subprocess
import sys


def bundle(source, destination):
    destination.mkdir(parents=True, exist_ok=True)
    libraries = destination / "lib"
    if libraries.exists():
        shutil.rmtree(libraries)
    libraries.mkdir()
    pending = [source / name for name in ("ffmpeg", "ffprobe")]
    copied = {}
    while pending:
        original = pending.pop()
        target = (libraries if original.name.endswith(".dylib") else destination) / original.name
        if target in copied:
            if copied[target] != original.resolve():
                raise ValueError(f"Conflicting libraries for {target}")
            continue
        copied[target] = original.resolve()
        shutil.copyfile(original, target)
        target.chmod(0o755)
        edits = []
        links = subprocess.check_output(["otool", "-L", str(original)], text=True).splitlines()[1:]
        if target.parent == libraries:
            edits.extend(["-id", "@loader_path/" + target.name])
            links = links[1:]
        for line in links:
            dependency = line.strip().split(" (compatibility version")[0]
            if dependency.startswith(("/System/", "/usr/lib/")):
                continue
            path = Path(dependency.replace("@loader_path/", str(original.resolve().parent) + "/"))
            if not path.is_absolute() or not path.is_file():
                raise ValueError(f"Unresolved dependency of {original}: {dependency}")
            pending.append(path)
            relative = os.path.relpath(libraries / path.name, target.parent)
            edits.extend(["-change", dependency, "@loader_path/" + relative])
        if edits:
            subprocess.run(["install_name_tool", *edits, str(target)], check=True)
            subprocess.run(["codesign", "--force", "--sign", "-", str(target)], check=True)
    for tool in ("ffmpeg", "ffprobe"):
        subprocess.run([str(destination / tool), "-version"], check=True, stdout=subprocess.DEVNULL)


if __name__ == "__main__":
    bundle(Path(sys.argv[1]).absolute(), Path(sys.argv[2]).absolute())
