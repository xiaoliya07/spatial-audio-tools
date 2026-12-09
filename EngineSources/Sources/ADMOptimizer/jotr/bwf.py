"""Bounded RIFF/RF64/BW64 chunk access shared by ADM readers and writers."""
from __future__ import annotations

import struct
from collections import defaultdict, deque
from pathlib import Path


def wave_chunks(path):
    """Return chunk offsets/sizes without reading PCM into memory.

    Resolve every ds64 table entry, including repeated chunk IDs in table order.
    Reject truncated payloads rather than returning a partial ADM mapping.
    """
    path = Path(path)
    length = path.stat().st_size
    result = []
    with path.open("rb") as stream:
        header = stream.read(12)
        if len(header) != 12 or header[:4] not in (b"RIFF", b"RF64", b"BW64") or header[8:] != b"WAVE":
            raise ValueError("Expected RIFF/RF64/BW64 WAVE header")
        large = header[:4] != b"RIFF"
        data_size = None
        table = defaultdict(deque)
        while stream.tell() < length:
            raw = stream.read(8)
            if len(raw) != 8:
                raise ValueError("Truncated WAVE chunk header")
            tag, size = struct.unpack("<4sI", raw)
            offset = stream.tell()
            if size == 0xFFFFFFFF:
                if tag == b"data" and data_size is not None:
                    size, data_size = data_size, None
                elif table[tag]:
                    size = table[tag].popleft()
                else:
                    raise ValueError(f"Missing ds64 size for {tag!r}")
            if offset + size + (size & 1) > length:
                raise ValueError(f"Truncated {tag!r} payload or padding")
            if tag == b"ds64":
                if size < 28:
                    raise ValueError("ds64 must contain its 28-byte header")
                riff_size, data_size, samples, count = struct.unpack("<QQQI", stream.read(28))
                if size != 28 + count * 12:
                    raise ValueError("ds64 table length does not match payload")
                for _ in range(count):
                    key, value = struct.unpack("<4sQ", stream.read(12))
                    table[key].append(value)
            result.append({"id": tag, "offset": offset, "size": size})
            stream.seek(offset + size + (size & 1))
        if large and (not result or result[0]["id"] != b"ds64"):
            raise ValueError("RF64/BW64 requires ds64 as its first chunk")
    return header[:4], result


def read_wave_chunks(path, wanted):
    _, entries = wave_chunks(path)
    result = {}
    with Path(path).open("rb") as stream:
        for entry in entries:
            if entry["id"] in wanted:
                if entry["id"] in result:
                    raise ValueError(f"Duplicate {entry['id']!r} chunk")
                stream.seek(entry["offset"])
                result[entry["id"]] = stream.read(entry["size"])
    return result


def finalize_wave(out, data_start, data_end, frames):
    """Patch sizes, upgrading RIFF using the reserved first JUNK if necessary.

    Include metadata and padding in the 4 GiB decision, not just PCM bytes.
    The first JUNK must reserve at least 40 payload bytes for ds64 + residual JUNK.
    """
    total = out.tell()
    data_size = data_end - data_start
    out.seek(0)
    kind = out.read(4)
    use_bw64 = kind == b"BW64" or total - 8 >= 0xFFFFFFFF or data_size >= 0xFFFFFFFF
    if use_bw64:
        if kind == b"RIFF":
            out.seek(12)
            tag, reserved = struct.unpack("<4sI", out.read(8))
            if tag != b"JUNK" or reserved < 40:
                raise ValueError("Cannot upgrade RIFF without reserved JUNK")
            out.seek(12)
            out.write(struct.pack("<4sIQQQI", b"ds64", 28, total - 8, data_size, frames, 0))
            out.write(struct.pack("<4sI", b"JUNK", reserved - 36))
            out.write(bytes(reserved - 36))
        else:
            out.seek(20)
            out.write(struct.pack("<QQQI", total - 8, data_size, frames, 0))
        out.seek(0)
        out.write(b"BW64" + struct.pack("<I", 0xFFFFFFFF))
    else:
        out.seek(4)
        out.write(struct.pack("<I", total - 8))
    out.seek(data_start - 4)
    out.write(struct.pack("<I", 0xFFFFFFFF if use_bw64 else data_size))
    out.seek(total)
    return "BW64" if use_bw64 else "RIFF"
