"""Adapt separate decoded PCM and sample-indexed position JSON to the ADM reader."""
import math
import struct
import xml.etree.ElementTree as ET

import soundfile as sf

from .adm_rebuild import _make_chna, _serialize_adm_xml, _time_string
from .bwf import finalize_wave, read_wave_chunks, wave_chunks


def wrap_positioned_pcm(source, output, controls):
    """Keep PCM bytes intact and describe only positions supplied by the decoder."""
    info = sf.info(source)
    if not 1 <= info.channels <= 15 or info.subtype not in ("PCM_16", "PCM_24", "PCM_32"):
        raise ValueError("Separate decoded PCM requires 1–15 integer WAVE channels")
    entries = controls.get("elements")
    if not isinstance(entries, list) or len(entries) != info.channels:
        raise ValueError("Separate PCM requires an elements array with one row per PCM channel")
    rows = {row["channel"]: row for row in entries}
    if set(rows) != set(range(1, info.channels + 1)):
        raise ValueError("Metadata channels must be unique, one-based PCM channel indices")
    root = ET.Element("{urn:ebu:metadata-schema:ebuCore_2016}ebuCoreMain")
    namespace = root.tag.split("}")[0] + "}"

    def add(parent, tag, text=None, **attrs):
        node = ET.SubElement(parent, namespace + tag, attrs)
        node.text = text
        return node

    extended = add(add(root, "format"), "audioFormatExtended")
    end = _time_string(info.duration)
    programme = add(extended, "audioProgramme", audioProgrammeID="APR_1001",
                    audioProgrammeName="Recovered audio", start=_time_string(0), end=end)
    add(programme, "audioContentIDRef", "ACO_1001")
    content = add(extended, "audioContent", audioContentID="ACO_1001",
                  audioContentName="Decoded audio")
    records = []
    for track in range(1, info.channels + 1):
        index = 0x1000 + track
        name = f"Decoded Element {track}"
        object_id = f"AO_{index:04X}"
        pack_id = f"AP_0003{index:04X}"
        channel_id = f"AC_0003{index:04X}"
        stream_id = f"AS_0003{index:04X}"
        track_id = f"AT_0003{index:04X}_01"
        uid = f"ATU_{track:08X}"
        add(content, "audioObjectIDRef", object_id)
        obj = add(extended, "audioObject", audioObjectID=object_id, audioObjectName=name,
                  start=_time_string(0), duration=end)
        add(obj, "audioPackFormatIDRef", pack_id)
        add(obj, "audioTrackUIDRef", uid)
        pack = add(extended, "audioPackFormat", audioPackFormatID=pack_id, audioPackFormatName=name,
                   typeLabel="0003", typeDefinition="Objects")
        add(pack, "audioChannelFormatIDRef", channel_id)
        channel = add(extended, "audioChannelFormat", audioChannelFormatID=channel_id,
                      audioChannelFormatName=name, typeLabel="0003", typeDefinition="Objects")
        trajectory = rows[track].get("positions", [])
        starts = [point["sample"] for point in trajectory]
        if (not starts or any(type(sample) is not int or not 0 <= sample < info.frames
                              for sample in starts)
                or starts != sorted(set(starts))):
            raise ValueError(f"Invalid position times on Element {track}")
        for ordinal, (start, stop, point) in enumerate(
                zip(starts, starts[1:] + [info.frames], trajectory, strict=True), 1):
            observed_end = point.get("endSample", stop)
            if type(observed_end) is not int or not start < observed_end <= stop:
                raise ValueError(f"Invalid position duration on Element {track}")
            # Preserve source gaps in the timeline. The recovery writer marks
            # any resulting position hold on an allocated Object.
            duration = (observed_end - start) / info.samplerate
            block = add(channel, "audioBlockFormat",
                        audioBlockFormatID=f"AB_0003{index:04X}_{ordinal:08X}",
                        rtime=_time_string(start / info.samplerate),
                        duration=_time_string(duration))
            add(block, "cartesian", "1")
            for axis in "XYZ":
                coordinate = float(point[axis.lower()])
                if not math.isfinite(coordinate):
                    raise ValueError(f"Invalid {axis} coordinate on Element {track}")
                add(block, "position", str(coordinate), coordinate=axis)
            length = point.get("interpolationSamples", 0)
            if type(length) is not int or not 0 <= length <= observed_end - start:
                raise ValueError(f"Invalid interpolation on Element {track}")
            add(block, "jumpPosition", "1", interpolationLength=str(length / info.samplerate))
            for key in ("gain", "width", "height", "depth"):
                if key in point:
                    value = float(point[key])
                    if not math.isfinite(value):
                        raise ValueError(f"Invalid {key} on Element {track}")
                    add(block, key, str(value))
        stream = add(extended, "audioStreamFormat", audioStreamFormatID=stream_id,
                     audioStreamFormatName=name, formatLabel="0001", formatDefinition="PCM")
        add(stream, "audioChannelFormatIDRef", channel_id)
        add(stream, "audioTrackFormatIDRef", track_id)
        tf = add(extended, "audioTrackFormat", audioTrackFormatID=track_id,
                 audioTrackFormatName=name, formatLabel="0001", formatDefinition="PCM")
        add(tf, "audioStreamFormatIDRef", stream_id)
        uid_node = add(extended, "audioTrackUID", UID=uid, sampleRate=str(info.samplerate),
                       bitDepth=info.subtype.split("_")[1])
        add(uid_node, "audioTrackFormatIDRef", track_id)
        add(uid_node, "audioPackFormatIDRef", pack_id)
        records.append({"audio_track_uid": uid, "audio_track_format_id": track_id,
                        "audio_pack_format_id": pack_id})

    _, chunks = wave_chunks(source)
    data = next(entry for entry in chunks if entry["id"] == b"data")
    metadata = read_wave_chunks(source, {b"fmt ", b"bext"})
    with source.open("rb") as src, output.open("w+b") as dst:
        def write_chunk(tag, payload):
            dst.write(struct.pack("<4sI", tag, len(payload)))
            dst.write(payload)
            if len(payload) % 2:
                dst.write(b"\0")

        dst.write(b"RIFF\0\0\0\0WAVE")
        write_chunk(b"JUNK", bytes(64))
        write_chunk(b"fmt ", metadata[b"fmt "])
        write_chunk(b"bext", metadata.get(b"bext", bytes(602)))
        dst.write(struct.pack("<4sI", b"data", min(0xFFFFFFFF, data["size"])))
        data_start = dst.tell()
        src.seek(data["offset"])
        remaining = data["size"]
        while remaining:
            block = src.read(min(8 * 1024 * 1024, remaining))
            if not block:
                raise ValueError("Source PCM ended before its declared data size")
            dst.write(block)
            remaining -= len(block)
        data_end = dst.tell()
        if data["size"] % 2:
            dst.write(b"\0")
        write_chunk(b"axml", _serialize_adm_xml(root))
        write_chunk(b"chna", _make_chna(records))
        finalize_wave(dst, data_start, data_end, info.frames)
