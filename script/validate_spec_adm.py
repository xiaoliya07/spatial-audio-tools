#!/usr/bin/env python3
"""Independent structural/signal readback of SpecJOC BWF output, no decoder apps."""
import argparse
import json
import mmap
import struct
import xml.etree.ElementTree as ET
import numpy as np

parser = argparse.ArgumentParser()
parser.add_argument("file")
args = parser.parse_args()
with open(args.file, "rb") as file:
    data = mmap.mmap(file.fileno(), 0, access=mmap.ACCESS_READ)
    form = data[:4]
    assert form in [b"RIFF", b"RF64"] and data[8:12] == b"WAVE"
    chunks = {}
    offset = 12
    rf64_data = None
    while offset < len(data):
        name = data[offset:offset + 4].decode("ascii")
        size = struct.unpack_from("<I", data, offset + 4)[0]
        if name == "ds64":
            riff_size, rf64_data, rf64_samples = struct.unpack_from("<QQQ", data, offset + 8)
            assert riff_size == len(data) - 8
        if name == "data" and size == 0xffffffff:
            assert rf64_data is not None
            size = rf64_data
        assert offset + 8 + size <= len(data) and name not in chunks
        chunks[name] = (offset + 8, size)
        offset += 8 + size + size % 2
    assert offset == len(data)
    if form == b"RIFF":
        assert struct.unpack_from("<I", data, 4)[0] == len(data) - 8
    fmt = chunks["fmt "][0]
    tag, channels, rate, byte_rate, block_align, bits = struct.unpack_from("<HHIIHH", data, fmt)
    assert tag == 0xfffe and bits == 24 and block_align == 3 * channels and byte_rate == rate * block_align
    audio_offset, audio_bytes = chunks["data"]
    assert audio_bytes % block_align == 0
    sample_count = audio_bytes // block_align
    if form == b"RF64":
        assert rf64_samples == sample_count
    xml_offset, xml_bytes = chunks["axml"]
    root = ET.fromstring(data[xml_offset:xml_offset + xml_bytes])
    # Compare local element names independently of namespace URI/prefix.
    for element in root.iter():
        element.tag = element.tag.split("}")[-1]
    formats = {e.attrib["audioChannelFormatID"]: e for e in root.iter("audioChannelFormat")}
    packs = {e.attrib["audioPackFormatID"]: e for e in root.iter("audioPackFormat")}
    streams = {e.attrib["audioStreamFormatID"]: e for e in root.iter("audioStreamFormat")}
    tracks = {e.attrib["audioTrackFormatID"]: e for e in root.iter("audioTrackFormat")}
    uids = {e.attrib["UID"]: e for e in root.iter("audioTrackUID")}
    assert all(len(x) == channels for x in [formats, packs, streams, tracks, uids])
    chna_offset, chna_size = chunks["chna"]
    total_tracks, total_uids = struct.unpack_from("<HH", data, chna_offset)
    assert total_tracks == total_uids == channels and chna_size == 4 + 40 * channels
    labels = []
    ids = set()
    positions = []
    blocks = 0

    def samples(time):
        h, m, s = time.split(":")
        return round((int(h) * 3600 + int(m) * 60 + float(s)) * rate)

    for index in range(channels):
        entry = chna_offset + 4 + 40 * index
        track_index = struct.unpack_from("<H", data, entry)[0]
        uid = data[entry + 2:entry + 14].decode("ascii")
        track = data[entry + 14:entry + 28].decode("ascii")
        pack = data[entry + 28:entry + 39].decode("ascii")
        assert track_index == index + 1 and uid in uids and track in tracks and pack in packs
        assert uids[uid].findtext("audioTrackFormatIDRef") == track and uids[uid].findtext("audioPackFormatIDRef") == pack
        stream = streams[tracks[track].findtext("audioStreamFormatIDRef")]
        channel_id = stream.findtext("audioChannelFormatIDRef")
        assert packs[pack].findtext("audioChannelFormatIDRef") == channel_id
        channel = formats[channel_id]
        labels.append(channel.attrib["audioChannelFormatName"])
        end = 0
        unique = set()
        for block in channel.findall("audioBlockFormat"):
            identifier = block.attrib["audioBlockFormatID"]
            assert identifier not in ids
            ids.add(identifier)
            start = samples(block.attrib["rtime"])
            duration = samples(block.attrib["duration"])
            assert start == end and duration > 0
            end = start + duration
            coordinates = {e.attrib["coordinate"]: float(e.text) for e in block.findall("position")}
            assert set(coordinates) == {"X", "Y", "Z"} and all(-1 <= v <= 1 for v in coordinates.values())
            unique.add(tuple(coordinates[k] for k in ["X", "Y", "Z"]))
            blocks += 1
        assert end == sample_count
        positions.append(len(unique))

    peaks = np.zeros(channels)
    squared = np.zeros(channels)
    nonzero = np.zeros(channels, dtype=np.int64)
    for first in range(0, sample_count, 65536):
        count = min(65536, sample_count - first)
        raw = np.frombuffer(data, dtype=np.uint8, count=count * block_align, offset=audio_offset + first * block_align).reshape(count, channels, 3).astype(np.int32)
        signed = raw[:,:,0] | (raw[:,:,1] << 8) | (raw[:,:,2] << 16)
        signed = (signed ^ 0x800000) - 0x800000
        pcm = signed / 8388608
        peaks = np.maximum(peaks, abs(pcm).max(axis=0))
        squared += np.square(pcm).sum(axis=0)
        nonzero += np.count_nonzero(signed, axis=0)
    assert all(nonzero > 0), "A reconstructed track is entirely silent"
    result = {"validated": True, "format": form.decode(), "sample_rate": rate, "sample_count": sample_count,
              "duration_seconds": sample_count / rate, "channels": channels, "adm_blocks": blocks,
              "tracks": [{"name": labels[i], "peak": float(peaks[i]), "rms": float(np.sqrt(squared[i] / sample_count)),
                          "nonzero_samples": int(nonzero[i]), "unique_positions": positions[i]} for i in range(channels)]}
    print(json.dumps(result, indent=2))
