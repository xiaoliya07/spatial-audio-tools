from __future__ import annotations

import json
import re
import struct
import xml.etree.ElementTree as ET
from pathlib import Path
from typing import Any

import numpy as np
import soundfile as sf

from .models import AudioSet
from .bwf import finalize_wave, read_wave_chunks


def adm_time_seconds(value: str) -> float:
    """Read decimal seconds or ADM fractional seconds HH:MM:SS.numeratorSdenominator."""
    hours, minutes, seconds = str(value).split(":")
    if "S" in seconds:
        whole, fraction = seconds.split(".")
        numerator, denominator = fraction.split("S")
        result = int(hours) * 3600 + int(minutes) * 60 + int(whole) + int(numerator) / int(denominator)
    else:
        result = int(hours) * 3600 + int(minutes) * 60 + float(seconds)
    if not np.isfinite(result) or result < 0:
        raise ValueError(f"Invalid ADM time: {value}")
    return result


def adm_block_position(block: ET.Element) -> tuple[float, float, float] | None:
    coords = {node.get("coordinate", "").lower(): float(node.text)
              for node in block if node.tag.split("}")[-1] == "position" and node.text}
    if "x" in coords and "y" in coords:
        position = coords["x"], coords["y"], coords.get("z", 0.)
    elif "azimuth" in coords and "elevation" in coords:
        az, el = np.deg2rad([coords["azimuth"], coords["elevation"]])
        distance = coords.get("distance", 1.)
        position = tuple(map(float, (-distance * np.cos(el) * np.sin(az),
                                     distance * np.cos(el) * np.cos(az),
                                     distance * np.sin(el))))
    else:
        return None
    if not np.isfinite(position).all():
        raise ValueError(f"Non-finite ADM position in {block.get('audioBlockFormatID')}")
    return position


def coincident_fixed_tracks(tracks):
    """Identify existing fixed Objects by ADM identity, independent of PCM activity."""
    by_position = {}
    for track in tracks:
        positions = {tuple(round(point[axis], 8) for axis in "xyz")
                     for point in track.get("trajectory", [])}
        if len(positions) == 1:
            by_position.setdefault(positions.pop(), []).append(track)
    return {track["track_index"] for group in by_position.values()
            if len({track["original_adm_object_id"] for track in group}) > 1
            for track in group}


def read_embedded_adm(path: str | Path) -> dict[str, Any]:
    """Read ADM axml/chna chunks from a RIFF/WAVE or BW64 file."""
    p = Path(path)
    if p.is_dir():
        return {}
    with p.open("rb") as stream:
        header = stream.read(12)
    if len(header) != 12 or header[8:] != b"WAVE":
        return {}
    chunks = read_wave_chunks(p, {b"axml", b"chna", b"fmt "})
    if b"axml" not in chunks or b"chna" not in chunks:
        return {}

    root = ET.fromstring(chunks[b"axml"])
    local = lambda node: node.tag.split("}")[-1]
    objects: dict[str, dict[str, Any]] = {}
    packs: dict[str, dict[str, Any]] = {}
    channels: dict[str, dict[str, Any]] = {}
    track_stream: dict[str, str] = {}
    stream_channels: dict[str, str] = {}
    uid_channels: dict[str, str] = {}
    uid_track_formats: dict[str, str] = {}
    uid_pack_formats: dict[str, str] = {}
    track_format_ids: set[str] = set()
    pack_ids: set[str] = set()
    for node in root.iter():
        kind = local(node)
        if kind == "audioObject":
            oid = node.attrib.get("audioObjectID")
            if oid:
                objects[oid] = {
                    "original_adm_object_id": oid,
                    # An ADM ID in the supplied carrier file is a valid track
                    # mapping, but does not by itself prove that it is the
                    # pre-encode production Object identity.
                    "identity_is_ground_truth": False,
                    "identity_provenance": "embedded_carrier_adm",
                    "object_name": node.attrib.get("audioObjectName", oid),
                    "object_start_seconds": adm_time_seconds(node.get("start", "00:00:00")),
                    "track_uids": [c.text.strip() for c in node if local(c) == "audioTrackUIDRef" and c.text],
                    "pack_ids": [c.text.strip() for c in node if local(c) == "audioPackFormatIDRef" and c.text],
                }
        elif kind == "audioPackFormat":
            pid = node.attrib.get("audioPackFormatID")
            if pid:
                pack_ids.add(pid)
                packs[pid] = {"channel_ids": [c.text.strip() for c in node if local(c) == "audioChannelFormatIDRef" and c.text],
                              "type_definition": node.attrib.get("typeDefinition")}
        elif kind == "audioTrackUID":
            direct = next((c.text.strip() for c in node if local(c) == "audioChannelFormatIDRef" and c.text), None)
            if direct and node.get("UID"):
                uid_channels[node.get("UID")] = direct
            if node.get("UID"):
                for child in node:
                    if local(child) == "audioTrackFormatIDRef" and child.text:
                        uid_track_formats[node.get("UID")] = child.text.strip()
                    elif local(child) == "audioPackFormatIDRef" and child.text:
                        uid_pack_formats[node.get("UID")] = child.text.strip()
        elif kind == "audioTrackFormat":
            tfid = node.attrib.get("audioTrackFormatID")
            if tfid:
                track_format_ids.add(tfid)
            stream_ref = next((c.text.strip() for c in node if local(c) == "audioStreamFormatIDRef" and c.text), None)
            if tfid and stream_ref:
                track_stream[tfid] = stream_ref
        elif kind == "audioStreamFormat":
            sid = node.attrib.get("audioStreamFormatID")
            channel_ref = next((c.text.strip() for c in node if local(c) == "audioChannelFormatIDRef" and c.text), None)
            if sid and channel_ref:
                stream_channels[sid] = channel_ref
        elif kind == "audioChannelFormat":
            cid = node.attrib.get("audioChannelFormatID")
            if cid:
                trajectory = []
                blocks = [block for block in node if local(block) == "audioBlockFormat"]
                starts = [adm_time_seconds(block.get("rtime", "00:00:00")) for block in blocks]
                for index, block in enumerate(blocks):
                    position = adm_block_position(block)
                    if position is None:
                        continue
                    point: dict[str, Any] = {}
                    point["time_seconds"] = starts[index]
                    if "duration" in block.attrib:
                        point["duration_seconds"] = adm_time_seconds(block.attrib["duration"])
                    elif index + 1 < len(starts):
                        point["duration_seconds"] = starts[index + 1] - starts[index]
                    point.update(zip("xyz", position))
                    trajectory.append(point)
                channels[cid] = {"audio_channel_format_id": cid,
                                 "audio_channel_format_name": node.attrib.get("audioChannelFormatName", cid),
                                 "trajectory": trajectory,
                                 "type_definition": node.get("typeDefinition") or {"0003": "Objects", "0001": "DirectSpeakers"}.get(node.get("typeLabel"))}

    data = chunks[b"chna"]
    if len(data) < 4:
        raise ValueError("Truncated chna header")
    _tracks, uid_count = struct.unpack_from("<HH", data, 0)
    if (len(data) - 4) % 40 or len(data) < 4 + uid_count * 40:
        raise ValueError("chna payload length is inconsistent with numUIDs")
    if b"fmt " not in chunks or len(chunks[b"fmt "]) < 16:
        raise ValueError("Missing or truncated fmt chunk")
    fmt_channels = struct.unpack_from("<H", chunks[b"fmt "], 2)[0]
    if _tracks != fmt_channels:
        raise ValueError("chna numTracks does not match fmt channels")
    uid_map: dict[str, dict[str, Any]] = {}
    for i in range(uid_count):
        offset = 4 + i * 40
        track_index = struct.unpack_from("<H", data, offset)[0]
        fields = [data[offset + 2:offset + 14].split(b"\0", 1)[0].decode("ascii"),
                  data[offset + 14:offset + 28].split(b"\0", 1)[0].decode("ascii"),
                  data[offset + 28:offset + 39].split(b"\0", 1)[0].decode("ascii")]
        if not 1 <= track_index <= _tracks or not fields[0] or fields[0] in uid_map:
            raise ValueError("Invalid chna track index or duplicate/empty UID")
        if data[offset + 39] != 0:
            raise ValueError("chna record pad byte must be zero")
        uid_map[fields[0]] = {"track_index": track_index, "audio_track_uid": fields[0],
                              "audio_track_format_id": fields[1], "audio_pack_format_id": fields[2]}
    for i in range(uid_count, (len(data) - 4) // 40):
        offset = 4 + i * 40
        if any(data[offset:offset + 40]):
            raise ValueError("unused chna records must be zero-filled")

    object_by_uid = {uid: obj for obj in objects.values() for uid in obj["track_uids"]}
    object_by_pack = {pid: obj for obj in objects.values() for pid in obj["pack_ids"]}
    # CHNA's UID and pack references are authoritative. Resolve each audio track to its ADM object.
    element_tracks = []
    bed_tracks = []
    for uid, track in sorted(uid_map.items(), key=lambda item: item[1]["track_index"]):
        obj = object_by_uid.get(uid) or object_by_pack.get(track["audio_pack_format_id"])
        record = dict(track)
        xml_track_format = uid_track_formats.get(uid)
        if xml_track_format in track_format_ids:
            record["audio_track_format_id"] = xml_track_format
        xml_pack = uid_pack_formats.get(uid)
        if xml_pack in pack_ids:
            record["audio_pack_format_id"] = xml_pack
        elif obj:
            xml_object_pack = next((pid for pid in obj["pack_ids"] if pid in pack_ids), None)
            if xml_object_pack:
                record["audio_pack_format_id"] = xml_object_pack
        if obj:
            record.update({k: v for k, v in obj.items() if k not in ("track_uids", "pack_ids")})
            # CHNA duplicates these ADM references. Prefer resolvable axml references
            # so a stale CHNA field is repaired when the file is rewritten.
            channel_ids = [cid for pid in obj["pack_ids"] for cid in packs.get(pid, {}).get("channel_ids", [])]
            is_object = any(packs.get(pid, {}).get("type_definition") == "Objects" for pid in obj["pack_ids"])
            stream = track_stream.get(track["audio_track_format_id"])
            channel_id = uid_channels.get(uid) or stream_channels.get(stream, "")
            if not channel_id and track["audio_track_format_id"].startswith("AC_"):
                channel_id = track["audio_track_format_id"]
            channel = channels.get(channel_id)
            if channel is None and len(channel_ids) == 1:
                channel = channels.get(channel_ids[0])
            if channel_id and channel is None:
                raise ValueError(f"Unresolved ADM channel {channel_id} for {uid}")
            if channel:
                record.update(channel)
                if obj["object_start_seconds"]:
                    record["trajectory"] = [
                        dict(point, time_seconds=point["time_seconds"] + obj["object_start_seconds"])
                        for point in channel["trajectory"]
                    ]
            is_object = channel.get("type_definition") == "Objects" if channel else is_object
            if is_object and channel is None:
                raise ValueError(f"Ambiguous Objects channel mapping for {uid}")
            if record.get("original_adm_object_id") and is_object:
                element_tracks.append(record)
            else:
                bed_tracks.append(record)
        else:
            bed_tracks.append(record)
    return {"format": "embedded_adm_bwf", "element_tracks": element_tracks,
            "bed_tracks": bed_tracks, "source_track_count": _tracks,
            "object_count": len({t["original_adm_object_id"] for t in element_tracks}),
            "trajectory_sampling": "all ADM block boundaries"}


def export_adm_objects(source: str | Path, output: str | Path) -> dict[str, Any]:
    """Export ADM Objects as a discrete multichannel ADM BWF without the bed."""
    source, output = Path(source), Path(output)
    metadata = read_embedded_adm(source)
    tracks = sorted(metadata.get("element_tracks", []), key=lambda t: int(t["track_index"]))
    if metadata.get("format") != "embedded_adm_bwf" or not tracks:
        raise ValueError("Input must contain embedded ADM axml/chna Object mappings")
    info = sf.info(str(source))
    if info.subtype not in {"PCM_16", "PCM_24", "PCM_32"}:
        raise ValueError(f"ADM Object export currently requires integer PCM; found {info.subtype}")
    indices = [int(t["track_index"]) - 1 for t in tracks]
    if max(indices) >= info.channels:
        raise ValueError("ADM chna track index exceeds the source channel count")
    if len(set(indices)) != len(indices):
        raise ValueError("Multiple Object UIDs share a PCM track; discrete Object export is ambiguous")

    if source.resolve() == output.resolve():
        raise ValueError("Output must differ from source")
    chunks = read_wave_chunks(source, {b"axml", b"bext"})
    xml_root = ET.fromstring(chunks[b"axml"])
    local = lambda node: node.tag.split("}")[-1]
    retained_ids = {t["original_adm_object_id"] for t in tracks}
    retained_uids = {t["audio_track_uid"] for t in tracks}
    for parent in xml_root.iter():
        for child in list(parent):
            if local(child) == "audioObject" and child.attrib.get("audioObjectID") not in retained_ids:
                parent.remove(child)
            elif local(child) == "audioTrackUID" and child.attrib.get("UID") not in retained_uids:
                parent.remove(child)
            elif local(child) == "audioObjectIDRef" and (child.text or "").strip() not in retained_ids:
                parent.remove(child)
    from .adm_rebuild import (_prune_unreferenced_track_nodes, _normalize_stream_format_references,
                              _serialize_adm_xml, _normalize_interpolation_lengths)
    _prune_unreferenced_track_nodes(xml_root, tracks)
    _normalize_stream_format_references(xml_root)
    _normalize_interpolation_lengths(xml_root)
    axml = _serialize_adm_xml(xml_root)

    chna = bytearray(struct.pack("<HH", len(tracks), len(tracks)))
    for out_index, track in enumerate(tracks, start=1):
        uid = track["audio_track_uid"].encode("ascii")
        tf = track["audio_track_format_id"].encode("ascii")
        pack = track["audio_pack_format_id"].encode("ascii")
        if len(uid) > 12 or len(tf) > 14 or len(pack) > 11:
            raise ValueError(f"ADM identifier is too long for chna: {track}")
        chna += struct.pack("<H", out_index) + uid.ljust(12, b"\0") + tf.ljust(14, b"\0") + pack.ljust(12, b"\0")

    channels, sr = len(tracks), info.samplerate
    bits = {"PCM_16": 16, "PCM_24": 24, "PCM_32": 32}[info.subtype]
    bytes_per_sample = bits // 8
    block_align = channels * bytes_per_sample
    fmt = struct.pack("<HHIIHH", 1, channels, sr, sr * block_align, block_align, bits)
    output.parent.mkdir(parents=True, exist_ok=True)
    with output.open("w+b") as out, sf.SoundFile(str(source), "r") as audio:
        # RIFF size is patched after writing; reserve the standard 44-byte header and fmt later.
        out.write(b"RIFF\0\0\0\0WAVE")
        def write_chunk(tag: bytes, payload: bytes) -> None:
            out.write(struct.pack("<4sI", tag, len(payload)))
            out.write(payload)
            if len(payload) & 1:
                out.write(b"\0")
        write_chunk(b"JUNK", bytes(64))
        write_chunk(b"fmt ", fmt)
        if b"bext" in chunks:
            write_chunk(b"bext", chunks[b"bext"])
        out.write(struct.pack("<4sI", b"data", 0))
        data_start = out.tell()
        audio.seek(0)
        while True:
            block = audio.read(65536, dtype="int32", always_2d=True)
            if not len(block):
                break
            selected = np.ascontiguousarray(block[:, indices], dtype=np.int32).reshape(-1)
            if bits == 16:
                out.write((selected >> 16).astype("<i2", copy=False).tobytes())
            elif bits == 24:
                values = (selected >> 8).astype(np.int32, copy=False) & 0xFFFFFF
                packed = np.empty((values.size, 3), dtype=np.uint8)
                packed[:, 0] = values & 0xFF
                packed[:, 1] = (values >> 8) & 0xFF
                packed[:, 2] = (values >> 16) & 0xFF
                out.write(packed.tobytes())
            else:
                out.write(selected.astype("<i4", copy=False).tobytes())
        data_end = out.tell()
        data_size = data_end - data_start
        out.seek(data_start - 4)
        out.write(struct.pack("<I", min(data_size, 0xFFFFFFFF)))
        out.seek(data_end)
        if data_size & 1:
            out.write(b"\0")
        write_chunk(b"axml", axml)
        write_chunk(b"chna", bytes(chna))
        container = finalize_wave(out, data_start, data_end, info.frames)
    verify = sf.info(str(output))
    if verify.channels != channels or verify.frames != info.frames or verify.samplerate != sr:
        output.unlink(missing_ok=True)
        raise ValueError("Exported ADM BWF failed PCM format verification")
    return {"path": str(output), "channels": channels, "frames": verify.frames,
            "sample_rate": sr, "bit_depth": bits, "adm_object_count": len(retained_ids),
            "selected_source_tracks": [i + 1 for i in indices], "container": container}


def _audio_info(path: Path) -> tuple[int, int, int, int | None]:
    info = sf.info(str(path))
    subtype_bits = {"PCM_U8": 8, "PCM_16": 16, "PCM_24": 24, "PCM_32": 32, "FLOAT": 32, "DOUBLE": 64}
    return info.samplerate, info.channels, info.frames, subtype_bits.get(info.subtype)


def load_elements(path: str | Path, expected_elements: int = 15, element_ids: list[str] | None = None,
                  channel_start: int | None = None, metadata: dict[str, Any] | None = None) -> AudioSet:
    """Load a multichannel file or a directory of synchronized mono files."""
    p = Path(path)
    if p.is_file():
        sr, channels, frames, bits = _audio_info(p)
        audio, read_sr = sf.read(str(p), dtype="float32", always_2d=True)
        if read_sr != sr or len(audio) != frames:
            raise ValueError(f"Audio read mismatch for {p}")
        if channels < expected_elements:
            raise ValueError(f"Expected at least {expected_elements} channels/elements, found {channels} in {p}")
        embedded_tracks = (metadata or {}).get("element_tracks", [])
        mapped = sorted((t for t in embedded_tracks if isinstance(t, dict) and "track_index" in t),
                        key=lambda t: int(t["track_index"]))
        if len(mapped) == expected_elements and max(int(t["track_index"]) for t in mapped) <= channels:
            indices = [int(t["track_index"]) - 1 for t in mapped]
            audio = audio[:, indices].copy()
            ids = [f"element_{i + 1:02d}" for i in range(expected_elements)]
            for i, track in enumerate(mapped):
                track["element_id"] = ids[i]
                if metadata is not None:
                    metadata.setdefault("elements", {})[ids[i]] = track
        elif channels > expected_elements:
            if channel_start is None:
                raise ValueError(f"Found {channels} channels but expected {expected_elements} Elements. Select which {expected_elements} channels to analyze with --channel-start (zero-based).")
            if channel_start < 0 or channel_start + expected_elements > channels:
                raise ValueError(f"Channel range {channel_start}..{channel_start + expected_elements - 1} exceeds the {channels} available channels")
            audio = audio[:, channel_start:channel_start + expected_elements].copy()
        else:
            channel_start = 0
        if not mapped or len(mapped) != expected_elements:
            ids = element_ids or [f"element_{i + 1:02d}" for i in range(expected_elements)]
        if len(ids) != expected_elements:
            raise ValueError("element_ids length must match expected_elements")
        selected_indices = indices if len(mapped) == expected_elements and max(int(t["track_index"]) for t in mapped) <= channels else list(range(channel_start, channel_start + expected_elements))
        return AudioSet(audio=audio, sample_rate=sr, element_ids=ids, source_paths=[str(p)] * expected_elements,
                        bit_depths=[bits] * expected_elements, channel_layout=f"{expected_elements} selected from {channels}-channel input",
                        source_channel_count=channels,
                        selected_track_indices=[i + 1 for i in selected_indices],
                        sync_report={"aligned": True, "frames": frames})

    if not p.is_dir():
        raise FileNotFoundError(p)
    if channel_start not in (None, 0):
        raise ValueError("--channel-start applies only to multichannel files, not a folder of mono files")
    paths = sorted([*p.glob("*.wav"), *p.glob("*.WAV")])
    if len(paths) != expected_elements:
        raise ValueError(f"Expected {expected_elements} mono WAV files in {p}, found {len(paths)}")
    records = [_audio_info(q) for q in paths]
    rates = {r[0] for r in records}
    channels = {r[1] for r in records}
    frames = {r[2] for r in records}
    if len(rates) != 1 or channels != {1} or len(frames) != 1:
        raise ValueError(f"Mono element files must have identical sample rate, channel count, and frames: {records}")
    arrays = [sf.read(str(q), dtype="float32", always_2d=True)[0][:, 0] for q in paths]
    audio = np.column_stack(arrays)
    ids = element_ids or [q.stem for q in paths]
    if len(ids) != expected_elements:
        raise ValueError("element_ids length must match expected_elements")
    return AudioSet(audio=audio, sample_rate=records[0][0], element_ids=ids, source_paths=[str(q) for q in paths],
                    bit_depths=[r[3] for r in records], channel_layout="15 synchronized mono files", source_channel_count=expected_elements,
                    selected_track_indices=list(range(1, expected_elements + 1)),
                    sync_report={"aligned": True, "frames": records[0][2]})


def load_metadata(path: str | Path) -> dict[str, Any]:
    """Read JSON, XML, or key/value CSV metadata without claiming format-specific semantics."""
    p = Path(path)
    suffix = p.suffix.lower()
    if suffix == ".json":
        return json.loads(p.read_text(encoding="utf-8"))
    if suffix in {".xml", ".adm"}:
        root = ET.parse(p).getroot()
        def node(n: ET.Element) -> dict[str, Any]:
            out: dict[str, Any] = {"tag": n.tag.split("}")[-1], "attributes": dict(n.attrib)}
            text = (n.text or "").strip()
            if text:
                out["text"] = text
            children = [node(c) for c in n]
            if children:
                out["children"] = children
            return out
        return {"format": "xml", "root": node(root)}
    if suffix == ".csv":
        import pandas as pd
        return {"format": "csv", "records": pd.read_csv(p).to_dict(orient="records")}
    raise ValueError(f"Unsupported metadata format: {suffix}; use JSON, XML/ADM, or CSV")


def validate_sync(audio_set: AudioSet, expected_duration: float | None = None, tolerance_seconds: float = 0.01) -> dict[str, Any]:
    durations = [len(audio_set.audio) / audio_set.sample_rate]
    duration = durations[0]
    return {"sample_rate": audio_set.sample_rate, "element_count": audio_set.audio.shape[1],
            "sample_count": audio_set.audio.shape[0], "duration_seconds": duration,
            "source_channel_count": audio_set.source_channel_count,
            "selected_track_indices": audio_set.selected_track_indices,
            "bit_depths": audio_set.bit_depths, "channel_layout": audio_set.channel_layout,
            "synchronized": bool(audio_set.sync_report.get("aligned", False)),
            "duration_matches_expected": None if expected_duration is None else abs(duration - expected_duration) <= tolerance_seconds,
            "expected_duration_seconds": expected_duration}
