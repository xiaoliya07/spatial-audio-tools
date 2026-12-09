"""Structural ADM/BWF checks; renderer and Dolby profile validation are separate."""
from pathlib import Path
import struct
import xml.etree.ElementTree as ET

from .bwf import wave_chunks, read_wave_chunks
from .io import read_embedded_adm, adm_time_seconds


def validate_adm_bwf(path):
    path = Path(path)
    errors, warnings = [], []
    report = {"path": str(path), "errors": errors, "warnings": warnings,
              "scope": "container, PCM layout, CHNA, ADM reference and block timing checks",
              "dolby_profile_verified": False, "renderer_verified": False}
    try:
        container, entries = wave_chunks(path)
        report["container"] = container.decode()
        report["chunks"] = [{"id": e["id"].decode("ascii"), "size": e["size"]} for e in entries]
        chunks = read_wave_chunks(path, {b"fmt ", b"chna", b"axml", b"ds64", b"bext"})
        for tag in (b"fmt ", b"chna", b"axml", b"data"):
            if sum(e["id"] == tag for e in entries) != 1:
                errors.append(f"Expected exactly one {tag!r} chunk")
        fmt = chunks[b"fmt "]
        encoding, channels, rate, byte_rate, align, bits = struct.unpack_from("<HHIIHH", fmt)
        if encoding not in (1, 0xFFFE) or bits not in (16, 24, 32):
            errors.append("Supported delivery requires integer PCM 16/24/32")
        if encoding == 0xFFFE:
            pcm_guid = bytes.fromhex("0100000000001000800000aa00389b71")
            if len(fmt) < 40 or fmt[24:40] != pcm_guid:
                errors.append("Extensible fmt must identify PCM subtype")
        if rate <= 0 or align != channels * (bits // 8) or byte_rate != rate * align:
            errors.append("Inconsistent PCM fmt fields")
        data = next(e for e in entries if e["id"] == b"data")
        if not align or data["size"] % align:
            errors.append("PCM data contains an incomplete frame")
        frames = data["size"] // align if align else 0
        report.update(channels=channels, sample_rate=rate, bit_depth=bits, frames=frames)
        with path.open("rb") as stream:
            stream.seek(4)
            size32 = struct.unpack("<I", stream.read(4))[0]
        if container == b"RIFF":
            if size32 != path.stat().st_size - 8:
                errors.append("RIFF size does not match file length")
        else:
            riff_size, data_size, samples, _ = struct.unpack_from("<QQQI", chunks[b"ds64"])
            if size32 != 0xFFFFFFFF or riff_size != path.stat().st_size - 8 or data_size != data["size"]:
                errors.append("ds64 sizes disagree with WAVE layout")
            if samples not in (0, frames):
                errors.append("ds64 sampleCount disagrees with PCM frame count")
        if b"bext" in chunks and len(chunks[b"bext"]) < 602:
            errors.append("bext shorter than its 602-byte fixed section")
        root = ET.fromstring(chunks[b"axml"])
        local = lambda n: n.tag.split("}")[-1]
        by_id = {}
        normalized_ids = {}
        for node in root.iter():
            name = local(node)
            ident = node.get("UID") if name == "audioTrackUID" else node.get(name + "ID")
            if ident:
                normalized = ident.upper()
                if normalized in normalized_ids:
                    errors.append(f"Duplicate ADM ID (case-insensitive) {ident}")
                normalized_ids[normalized] = ident
                by_id[ident] = node
        def common(ident):
            # BS.2094 common definitions are external, not dangling local nodes.
            try:
                return ident[:3] in ("AP_", "AC_", "AS_", "AT_") and int(ident[7:11], 16) < 0x1000
            except ValueError:
                return False
        for node in root.iter():
            name = local(node)
            if name.endswith("IDRef") or name == "audioTrackUIDRef":
                ident = (node.text or "").strip()
                if ident not in by_id and ident != "ATU_00000000" and not common(ident):
                    errors.append(f"Dangling {name}: {ident}")
            if name == "audioStreamFormat":
                refs = {}
                for child in node:
                    tag = local(child)
                    if tag in ("audioChannelFormatIDRef", "audioPackFormatIDRef"):
                        refs.setdefault(tag, []).append((child.text or "").strip())
                channel_refs = refs.get("audioChannelFormatIDRef", [])
                pack_refs = refs.get("audioPackFormatIDRef", [])
                stream_id = node.get("audioStreamFormatID")
                if len(channel_refs) > 1 or len(pack_refs) > 1:
                    errors.append(f"Stream {stream_id} has multiple channel or pack references")
                elif channel_refs and pack_refs:
                    # Dolby Atmos Master ADM includes both references for each stream.
                    channel = by_id.get(channel_refs[0])
                    pack = by_id.get(pack_refs[0])
                    if (channel is None or local(channel) != "audioChannelFormat"
                            or pack is None or local(pack) != "audioPackFormat"
                            or not any(local(child) == "audioChannelFormatIDRef"
                                       and (child.text or "").strip() == channel_refs[0]
                                       for child in pack)):
                        errors.append(f"Stream {stream_id} channel is not in its referenced pack")
            if name == "audioChannelFormat":
                previous_end = None
                for block in node:
                    if local(block) != "audioBlockFormat":
                        continue
                    start = adm_time_seconds(block.get("rtime", "00:00:00"))
                    duration = adm_time_seconds(block.get("duration", "00:00:00")) if block.get("duration") else None
                    if previous_end is not None and start < previous_end - 1e-7:
                        errors.append(f"Overlapping blocks in {node.get('audioChannelFormatID')}")
                    if duration is not None:
                        previous_end = start + duration
                        for child in block:
                            if local(child) == "jumpPosition" and child.get("interpolationLength"):
                                length = float(child.get("interpolationLength"))
                                if not 0 <= length <= duration + 1e-7:
                                    errors.append("jumpPosition interpolationLength exceeds block duration")
        meta = read_embedded_adm(path)
        tracks = meta["element_tracks"] + meta["bed_tracks"]
        listed = {t["audio_track_uid"] for t in tracks}
        declared = {i for i, n in by_id.items() if local(n) == "audioTrackUID"}
        if listed != declared:
            errors.append("CHNA and axml audioTrackUID sets differ "
                          f"(axml-only: {sorted(declared - listed)}, CHNA-only: {sorted(listed - declared)})")
        for track in tracks:
            for key in ("audio_track_format_id", "audio_pack_format_id"):
                ident = track[key]
                if ident and ident not in by_id and not common(ident):
                    errors.append(f"CHNA unresolved {key}: {ident}")
        report.update(object_count=meta["object_count"], element_track_count=len(meta["element_tracks"]),
                      bed_track_count=len(meta["bed_tracks"]))
        if len({t["track_index"] for t in tracks}) != channels or len(tracks) != channels:
            warnings.append("CHNA is not one UID per physical channel; unsupported by JOTR reconstruction profile")
        if any(e["id"] == b"dbmd" for e in entries):
            warnings.append("Private dbmd payload is present but not validated")
    except (ValueError, KeyError, StopIteration, struct.error, ET.ParseError, OSError, ZeroDivisionError) as exc:
        errors.append(str(exc))
    report["valid"] = not errors
    return report
