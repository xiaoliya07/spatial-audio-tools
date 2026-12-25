"""Classic ISO BMFF sample tables and single-stream MHAS output."""
from struct import unpack_from


def samples(data, tables, media, description=1):
    def table(tag, stride, prefix=8):
        start, end = tables[tag]
        if end-start < prefix or data[start] != 0:
            raise ValueError(f"invalid {tag!r} header")
        count = unpack_from(">I", data, start+prefix-4)[0]
        if end-start-prefix != count*stride:
            raise ValueError(f"invalid {tag!r} length")
        return start+prefix, count

    start, end = tables[b'stsz']
    if end-start < 12:
        raise ValueError("short stsz")
    fixed = unpack_from(">I", data, start+4)[0]
    sizes, count = table(b'stsz', 0 if fixed else 4, 12)
    wide = b'co64' in tables
    width = 8 if wide else 4
    offsets, chunks = table(b'co64' if wide else b'stco', width)
    runs, total = table(b'stsc', 12)
    if not total or not count or not chunks:
        raise ValueError("empty audio table")
    index = 0
    first = unpack_from(">I", data, runs)[0]
    if first != 1:
        raise ValueError("missing first chunk")
    for run in range(total):
        pos = runs + 12*run
        per_chunk, entry = unpack_from(">II", data, pos+4)
        stop = unpack_from(">I", data, pos+12)[0] if run+1 < total else chunks+1
        if not first < stop <= chunks+1 or entry != description or not per_chunk:
            raise ValueError("invalid chunk mapping")
        if index + (stop-first)*per_chunk > count:
            raise ValueError("excess chunk samples")
        for chunk in range(first-1, stop-1):
            offset = unpack_from(">Q" if wide else ">I", data, offsets+width*chunk)[0]
            limit = next((b for a,b in media if a <= offset < b), None)
            if limit is None:
                raise ValueError("chunk outside mdat")
            for _ in range(per_chunk):
                size = fixed or unpack_from(">I", data, sizes+4*index)[0]
                if not size or offset+size > limit:
                    raise ValueError("invalid sample extent")
                yield offset, size
                index += 1
                offset += size
        first = stop
    if index != count:
        raise ValueError("missing chunk samples")


def header(kind, length):
    # Configuration and frame packets share stream label 1.
    if not 0 < length < 2047 + 0xffffff:
        raise ValueError("unsupported MHAS payload size")
    base = ((kind << 13) | 0x800 | min(length, 2047)).to_bytes(2, "big")
    return base if length < 2047 else base + (length-2047).to_bytes(3, "big")


def write_stream(data, output, codec, configuration, extents):
    raw = codec == "mha1"
    if raw:
        output.write(b"\xc0\x01\xa5")
        output.write(header(1, len(configuration)))
        output.write(configuration)
    count = 0
    for offset, size in extents:
        if raw:
            output.write(header(2, size))
        output.write(data[offset:offset+size])
        count += 1
    return count
