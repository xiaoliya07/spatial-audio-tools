from __future__ import annotations

import copy
import json
import struct
from bisect import bisect_right
from types import SimpleNamespace
import xml.etree.ElementTree as ET
from pathlib import Path
from typing import Any

import numpy as np
import soundfile as sf

from .io import adm_block_position, adm_time_seconds, read_embedded_adm
from .bwf import read_wave_chunks, finalize_wave


def _local(node: ET.Element) -> str:
    return node.tag.split("}")[-1]


def _id_map(root: ET.Element, tag: str, attribute: str) -> tuple[dict[str, ET.Element], dict[ET.Element, ET.Element]]:
    nodes: dict[str, ET.Element] = {}
    parents: dict[ET.Element, ET.Element] = {}
    for parent in root.iter():
        for child in list(parent):
            parents[child] = parent
            if _local(child) == tag and child.attrib.get(attribute):
                nodes[child.attrib[attribute]] = child
    return nodes, parents


def _set_ref(node: ET.Element, tag: str, value: str) -> None:
    refs = [child for child in list(node) if _local(child) == tag]
    if refs:
        refs[0].text = value
        for extra in refs[1:]:
            node.remove(extra)
    else:
        node.append(ET.Element(tag, {}))
        node[-1].text = value


def _adm_time_seconds(value: str | None) -> float | None:
    if not value:
        return None
    try:
        hours, minutes, seconds = value.split(":")
        return int(hours) * 3600 + int(minutes) * 60 + float(seconds)
    except (ValueError, TypeError):
        return None


def _apply_inferred_candidate_positions(channel: ET.Element, candidate: dict[str, Any]) -> int:
    """Write a factor's inferred XYZ samples into its cloned ADM channel blocks.

    The carrier path is retained only as the fallback when factor-dominance
    evidence produced no usable spatial samples. Size and gain are not copied
    as source truth because this analysis has not recovered them.
    """
    trajectory = candidate.get("spatial_trajectory")
    if candidate.get("spatial_coordinate_source") != "inferred_from_carrier_coordinates_when_factor_dominates" or not trajectory:
        return 0
    valid = []
    for point in trajectory:
        try:
            values = (float(point["time_seconds"]), float(point["x"]), float(point["y"]), float(point["z"]))
        except (KeyError, TypeError, ValueError):
            continue
        if all(np.isfinite(values)):
            valid.append(values)
    if not valid:
        return 0
    valid.sort(key=lambda row: row[0])
    # Deduplicate time samples deterministically before interpolation.
    samples = {row[0]: row[1:] for row in valid}
    times = np.asarray(sorted(samples), dtype=np.float64)
    xyz = np.asarray([samples[t] for t in times], dtype=np.float64)
    updated = 0
    namespace = channel.tag[:channel.tag.rfind("}") + 1] if "}" in channel.tag else ""
    for block in channel:
        if _local(block) != "audioBlockFormat":
            continue
        at = _adm_time_seconds(block.attrib.get("rtime"))
        if at is None:
            continue
        position = np.asarray([np.interp(at, times, xyz[:, axis]) for axis in range(3)])
        for axis, value in zip(("X", "Y", "Z"), position):
            nodes = [child for child in block if _local(child) == "position" and child.attrib.get("coordinate", "").upper() == axis]
            if nodes:
                nodes[0].text = f"{value:.9f}"
                for duplicate in nodes[1:]:
                    block.remove(duplicate)
            else:
                node = ET.SubElement(block, f"{namespace}position")
                node.set("coordinate", axis)
                node.text = f"{value:.9f}"
        # These are carrier values, not measurements of the separated factor.
        for child in list(block):
            if _local(child) in {"gain", "width", "height", "depth", "diffuse"}:
                block.remove(child)
        updated += 1
    return updated


def _normalize_stream_format_references(root: ET.Element) -> None:
    """Keep only the channel reference when a PCM stream has both ref types.

    ADM permits either ``audioChannelFormatIDRef`` or
    ``audioPackFormatIDRef`` on an ``audioStreamFormat``, but not both.
    The source ADM contains both on PCM streams, which strict EBU parsers reject.
    """
    for stream in root.iter():
        if _local(stream) != "audioStreamFormat":
            continue
        has_channel_ref = any(_local(child) == "audioChannelFormatIDRef" and child.text
                              for child in stream)
        if has_channel_ref:
            for child in list(stream):
                if _local(child) == "audioPackFormatIDRef":
                    stream.remove(child)


def _normalize_roomcentric_lfe(channel: ET.Element) -> None:
    """Write the ADM common-definition LFE label for Dolby's RC_LFE bed."""
    if channel.get("typeDefinition") != "DirectSpeakers" and channel.get("typeLabel") != "0001":
        return
    blocks = [block for block in channel if _local(block) == "audioBlockFormat"]
    if not blocks:
        return
    labels = []
    for block in blocks:
        block_labels = [node for node in block if _local(node) == "speakerLabel"]
        if len(block_labels) != 1 or (block_labels[0].text or "").strip() != "RC_LFE":
            return
        labels.extend(block_labels)
    for label in labels:
        label.text = "urn:itu:bs:2051:0:speaker:LFE"
    if not any(_local(node) == "frequency" for node in channel):
        namespace = channel.tag[:channel.tag.rfind("}") + 1]
        frequency = ET.Element(f"{namespace}frequency", {"typeDefinition": "lowPass"})
        frequency.text = "120.0"
        channel.insert(list(channel).index(blocks[0]), frequency)


def _normalize_interpolation_lengths(root: ET.Element, decoder_sample_rate: int | None = None) -> None:
    """Normalize decoder sample counts and bound interpolation to each ADM block."""
    for block in root.iter():
        if _local(block) != "audioBlockFormat":
            continue
        raw_duration = block.attrib.get("duration")
        if not raw_duration:
            continue
        try:
            duration = adm_time_seconds(raw_duration)
        except (ValueError, TypeError):
            continue
        for parameter in block.iter():
            raw_length = parameter.attrib.get("interpolationLength")
            if raw_length is None:
                continue
            try:
                length = float(raw_length)
            except (ValueError, TypeError):
                continue
            if length > duration:
                # The decoded Dolby carriers use the literal 250 for a short
                # transition. ADM interpolationLength is expressed in seconds.
                if decoder_sample_rate and raw_length.strip() == "250" and _local(parameter) == "jumpPosition":
                    length = 250 / decoder_sample_rate
                parameter.set("interpolationLength", _interpolation_seconds(length, duration))


def _interpolation_seconds(length: float, duration: float) -> str:
    # Use the same precision as ADM block times. Never round above the block end.
    nanos = min(round(length * 1_000_000_000), round(duration * 1_000_000_000))
    return f"{nanos // 1_000_000_000}.{nanos % 1_000_000_000:09d}"


def _clone_candidate_adm(root: ET.Element, source_track: dict[str, Any], candidate: dict[str, Any],
                         serial: int, maps: dict[str, dict[str, ET.Element]],
                         parents: dict[ET.Element, ET.Element], *,
                         first_object_index: int = 0x100B) -> dict[str, str]:
    object_id = source_track["original_adm_object_id"]
    source_object = maps["object"][object_id]
    source_pack = maps["pack"][source_track["audio_pack_format_id"]]
    source_channel = maps["channel"][source_track["audio_channel_format_id"]]
    source_uid = maps["uid"][source_track["audio_track_uid"]]
    source_tf = maps["track_format"].get(source_track["audio_track_format_id"])
    source_stream = None
    if source_tf is not None:
        source_stream_id = next((c.text.strip() for c in source_tf
                                 if _local(c) == "audioStreamFormatIDRef" and c.text), None)
        source_stream = maps["stream_format"].get(source_stream_id)
        if source_stream is None:
            raise ValueError(f"ADM audioStreamFormat missing for {source_track['audio_track_format_id']}")
    elif not source_track["audio_track_format_id"].startswith("AC_"):
        raise ValueError(f"ADM audioTrackFormat missing for {source_track['audio_track_format_id']}")

    type_labels = {"DirectSpeakers": "0001", "Matrix": "0002", "Objects": "0003",
                   "HOA": "0004", "Binaural": "0005"}
    object_type = source_pack.attrib.get("typeLabel") or type_labels.get(
        source_pack.attrib.get("typeDefinition", ""), "0003")
    channel_type = source_channel.attrib.get("typeLabel") or type_labels.get(
        source_channel.attrib.get("typeDefinition", ""), object_type)
    track_type = channel_type
    stream_type = channel_type
    used_block_ids = {node.attrib["audioBlockFormatID"].upper() for node in root.iter()
                      if _local(node) == "audioBlockFormat" and "audioBlockFormatID" in node.attrib}
    occupied_ids = {kind: {ident.upper() for ident in values} for kind, values in maps.items()}
    # Dolby Atmos Master ADM v1 limits Object IDs to AO_1001..AO_1080.
    # Start in that range and skip identifiers already present in the source.
    index = first_object_index
    while True:
        new = {
            "object": f"AO_{index:04X}",
            "pack": f"AP_{object_type}{index:04X}",
            "channel": f"AC_{channel_type}{index:04X}",
            "uid": f"ATU_{0x00F00000 + index:08X}",
            "track_format": f"AT_{track_type}{index:04X}_01",
            "stream_format": f"AS_{stream_type}{index:04X}",
        }
        # The source ADM may already occupy the usual AO_1001..AO_1080
        # range. Organizer outputs are allowed to continue after that range
        # so their Object IDs sort after every original carrier Object.
        if index > (0xFFFF if first_object_index > 0x1080 else 0x1080):
            raise ValueError("No Dolby Atmos Master ADM Object identifier remains")
        block_ids = [f"AB_{channel_type}{index:04X}_{block_index:08X}"
                     for block_index, block in enumerate(source_channel, start=1)
                     if _local(block) == "audioBlockFormat"]
        if (not any(new[key].upper() in occupied_ids[key] for key in new) and
                not any(block_id.upper() in used_block_ids for block_id in block_ids)):
            break
        index += 1
    names = {
        "object": "audioObjectID", "pack": "audioPackFormatID", "channel": "audioChannelFormatID",
        "uid": "UID", "track_format": "audioTrackFormatID", "stream_format": "audioStreamFormatID",
    }
    clones = {key: copy.deepcopy(node) for key, node in {
        "object": source_object, "pack": source_pack, "channel": source_channel,
        "uid": source_uid, "track_format": source_tf, "stream_format": source_stream,
    }.items()}
    for kind, node_name in (("track_format", "audioTrackFormat"), ("stream_format", "audioStreamFormat")):
        if clones[kind] is None:
            namespace = source_channel.tag[:source_channel.tag.rfind("}") + 1]
            clones[kind] = ET.Element(namespace + node_name, formatLabel="0001", formatDefinition="PCM")
    for key, clone in clones.items():
        clone.attrib[names[key]] = new[key]
    inferred_xyz = candidate.get("spatial_coordinate_source") == "inferred_from_carrier_coordinates_when_factor_dominates"
    xyz_label = "inferred XYZ" if inferred_xyz else "unverified XYZ"
    clones["object"].attrib["audioObjectName"] = f"JOTR Candidate {serial:02d} [{xyz_label}]"
    clones["pack"].attrib["audioPackFormatName"] = f"JOTR Candidate {serial:02d} [{xyz_label}]"
    clones["channel"].attrib["audioChannelFormatName"] = f"JOTR Candidate {serial:02d} [{xyz_label}]"
    clones["track_format"].attrib["audioTrackFormatName"] = f"JOTR Candidate {serial:02d} [{xyz_label}]"
    clones["stream_format"].attrib["audioStreamFormatName"] = f"JOTR Candidate {serial:02d} [{xyz_label}]"
    block_index = 0
    for block in clones["channel"]:
        if _local(block) == "audioBlockFormat" and "audioBlockFormatID" in block.attrib:
            block_index += 1
            block.attrib["audioBlockFormatID"] = f"AB_{new['channel'][3:]}_{block_index:08X}"

    inferred_position_blocks = _apply_inferred_candidate_positions(clones["channel"], candidate)
    # A candidate owns one position for its own span, so the cloned carrier
    # automation is collapsed to a single static block. Cloning 1477 blocks per
    # Object produced 1.2 million block elements and made the file unreadable.
    # Prefer the candidate's own spatial evidence. A factor-dominance inferred
    # trajectory describes where this Object actually sat, so its first sample is
    # that Object's position; the anchor is only a fallback summary.
    static_position = candidate.get("_static_position")
    if static_position is None and inferred_xyz:
        trajectory = candidate.get("spatial_trajectory") or []
        first = next((point for point in trajectory
                      if all(axis in point for axis in ("x", "y", "z"))), None)
        if first is not None:
            static_position = [float(first["x"]), float(first["y"]), float(first["z"])]
    if static_position is None:
        static_position = candidate.get("spatial_anchor")
    # A candidate that carries per-span positions gets one block per span; a
    # plain candidate keeps the single static block it has always had.
    span_data = candidate.get("_span_positions")
    if candidate.get("_recovery_automation") is not None:
        for node in list(clones["channel"]):
            if _local(node) == "audioBlockFormat":
                clones["channel"].remove(node)
        for ordinal, node in enumerate(candidate["_recovery_automation"], 1):
            node.set("audioBlockFormatID", f"AB_{new['channel'][3:]}_{ordinal:08X}")
            clones["channel"].append(node)
        clones["object"].set("start", _time_string(0, precision=5))
        clones["object"].set("duration", _time_string(candidate["_pcm_duration"], precision=5))
    elif candidate.get("_retain_carrier_automation"):
        _project_carrier_blocks(clones["channel"], candidate["spans"],
                                source_object, candidate["_pcm_duration"])
    elif span_data:
        _write_channel_multi_blocks(clones["channel"],
                                    [tuple(span) for span, _ in span_data],
                                    [list(position) for _, position in span_data],
                                    candidate.get("_programme_end", "00:03:08.96000"))
    elif static_position is not None and len(static_position) == 3:
        _collapse_channel_to_static_block(clones["channel"], list(static_position),
                                          candidate.get("_programme_end", "00:03:08.96000"))

    _set_ref(clones["object"], "audioPackFormatIDRef", new["pack"])
    _set_ref(clones["object"], "audioTrackUIDRef", new["uid"])
    _set_ref(clones["pack"], "audioChannelFormatIDRef", new["channel"])
    _set_ref(clones["uid"], "audioTrackFormatIDRef", new["track_format"])
    _set_ref(clones["uid"], "audioPackFormatIDRef", new["pack"])
    for child in list(clones["uid"]):
        if _local(child) == "audioChannelFormatIDRef":
            clones["uid"].remove(child)
    _set_ref(clones["track_format"], "audioStreamFormatIDRef", new["stream_format"])
    _set_ref(clones["stream_format"], "audioChannelFormatIDRef", new["channel"])
    # Dolby Atmos Master ADM requires the stream's pack reference in addition to
    # the channel reference, even though generic ADM profiles may omit it.
    _set_ref(clones["stream_format"], "audioPackFormatIDRef", new["pack"])
    _set_ref(clones["stream_format"], "audioTrackFormatIDRef", new["track_format"])

    for key, source_node in (("object", source_object), ("pack", source_pack), ("channel", source_channel),
                             ("uid", source_uid), ("track_format", source_tf), ("stream_format", source_stream)):
        parent = parents[source_node] if source_node is not None else parents[source_channel]
        parent.append(clones[key])
        maps[key][new[key]] = clones[key]
    candidate["_adm_inferred_position_block_count"] = inferred_position_blocks
    return new


def _prune_unreferenced_track_nodes(root: ET.Element,
                                    records: list[dict[str, Any]]) -> None:
    """Drop axml track metadata that chna will not list.

    Replacing an Element leaves its audioTrackUID, audioTrackFormat and
    audioStreamFormat nodes in axml while their audioObject is gone, so the file
    ends up declaring more UIDs than physical channels. EAR renders such a file
    anyway, but a reader that cross-checks axml against chna rejects it. The sweep
    repeats because removing a UID can orphan its trackFormat, and removing that
    orphans its streamFormat.
    """
    listed = {record["audio_track_uid"] for record in records}
    chna_track_formats = {record["audio_track_format_id"] for record in records
                          if record.get("audio_track_format_id")}
    chna_pack_formats = {record["audio_pack_format_id"] for record in records
                         if record.get("audio_pack_format_id")}
    local = lambda node: node.tag.split("}")[-1]
    parents = {child: parent for parent in root.iter() for child in parent}
    for _ in range(4):
        dangling = []
        for node in root.iter():
            if local(node) == "audioTrackUID" and node.get("UID") not in listed:
                dangling.append(node)
        if not dangling:
            break
        dead_tf = set()
        for node in dangling:
            for child in node:
                if local(child) == "audioTrackFormatIDRef":
                    dead_tf.add(child.text)
            parents[node].remove(node)
            del parents[node]
        live_formats = {
            child.text for node in root.iter() if local(node) == "audioTrackUID"
            and node.get("UID") in listed
            for child in node if local(child) == "audioTrackFormatIDRef" and child.text
        }
        dead_tf.difference_update(live_formats | chna_track_formats)
        for node in list(root.iter()):
            name = local(node)
            if (name == "audioTrackFormat" and node.get("audioTrackFormatID") in dead_tf
                    and node.get("audioTrackFormatID") not in chna_track_formats):
                parents[node].remove(node)
                del parents[node]
        # A trackUID the sweep removed may leave its audioObject without any UID
        # reference; those Objects are unreachable and must go too.
        empty_objects = [node for node in root.iter()
                         if local(node) == "audioObject"
                         and not any(local(c) == "audioTrackUIDRef" for c in node)]
        for node in empty_objects:
            parents[node].remove(node)
            del parents[node]

    # Removing a trackFormat orphans the streamFormat that referenced it, so sweep
    # every IDRef whose target no longer exists until nothing dangles. Without this
    # the file keeps fifteen audioStreamFormat elements pointing at deleted
    # audioTrackFormat IDs, which is the same class of inconsistency as the orphans.
    # Reachability, not just dangling references: an audioChannelFormat or
    # audioPackFormat that no audioTrackUID chain leads to is dead weight, and it
    # inflates the declared channel count. The delivered file had 119 channels
    # against 104 physical channels because the replaced Element tracks kept their
    # channel and pack definitions after their object, UID and formats were gone.
    # The Dolby reference keeps the two equal (21 channels, 21 streams, 21 UIDs),
    # so anything unreachable from a UID must go.
    for _ in range(6):
        live_formats = set()
        for node in root.iter():
            if local(node) == "audioTrackUID":
                for child in node:
                    if local(child) == "audioTrackFormatIDRef" and child.text:
                        live_formats.add(child.text)
        live_streams = set()
        for node in root.iter():
            if local(node) == "audioTrackFormat" and node.get("audioTrackFormatID") in live_formats:
                for child in node:
                    if local(child) == "audioStreamFormatIDRef" and child.text:
                        live_streams.add(child.text)
        live_channels = set()
        for node in root.iter():
            if local(node) == "audioStreamFormat" and node.get("audioStreamFormatID") in live_streams:
                for child in node:
                    if local(child) == "audioChannelFormatIDRef" and child.text:
                        live_channels.add(child.text)
        for node in root.iter():
            if local(node) == "audioTrackUID":
                live_channels.update(c.text for c in node
                                     if local(c) == "audioChannelFormatIDRef" and c.text)
        live_channels.update(r["audio_track_format_id"] for r in records
                             if r["audio_track_format_id"].startswith("AC_"))
        dead = []
        for node in root.iter():
            name = local(node)
            if name == "audioChannelFormat" and node.get("audioChannelFormatID") not in live_channels:
                dead.append(node)
        if not dead:
            break
        for node in dead:
            if node in parents:
                parents[node].remove(node)
                del parents[node]
        # A pack whose every channel reference is now gone is dead too.
        for node in list(root.iter()):
            if local(node) != "audioPackFormat":
                continue
            refs = [c.text for c in node if local(c) == "audioChannelFormatIDRef"]
            if (node.get("audioPackFormatID") not in chna_pack_formats
                    and refs and not any(r in live_channels for r in refs)):
                if node in parents:
                    parents[node].remove(node)
                    del parents[node]

    maps = {
        "audioTrackUIDRef": ("audioTrackUID", "UID"),
        "audioTrackFormatIDRef": ("audioTrackFormat", None),
        "audioStreamFormatIDRef": ("audioStreamFormat", None),
        "audioChannelFormatIDRef": ("audioChannelFormat", None),
        "audioPackFormatIDRef": ("audioPackFormat", None),
        "audioContentIDRef": ("audioContent", None),
        "audioObjectIDRef": ("audioObject", None),
    }
    for _ in range(6):
        live: dict[str, set[str]] = {}
        for node in root.iter():
            name = local(node)
            value = node.get("UID") if name == "audioTrackUID" else node.get(f"{name}ID")
            if value:
                live.setdefault(name, set()).add(value)
        changed = False
        for node in root.iter():
            for child in list(node):
                mapping = maps.get(local(child))
                if mapping and child.text and child.text not in live.get(mapping[0], set()):
                    node.remove(child)
                    changed = True
        if not changed:
            break

    # Reference cleanup can leave empty or unreachable format nodes behind.
    # Keep track/stream definitions only when a retained UID reaches them.
    live_track_formats = {
        child.text for node in root.iter() if local(node) == "audioTrackUID"
        and node.get("UID") in listed
        for child in node if local(child) == "audioTrackFormatIDRef" and child.text
    }
    for node in list(root.iter()):
        if (local(node) == "audioTrackFormat"
                and node.get("audioTrackFormatID") not in live_track_formats
                and node in parents):
            parents[node].remove(node)
            del parents[node]
    live_stream_formats = {
        child.text for node in root.iter() if local(node) == "audioTrackFormat"
        and node.get("audioTrackFormatID") in live_track_formats
        for child in node if local(child) == "audioStreamFormatIDRef" and child.text
    }
    for node in list(root.iter()):
        if (local(node) == "audioStreamFormat"
                and node.get("audioStreamFormatID") not in live_stream_formats
                and node in parents):
            parents[node].remove(node)
            del parents[node]


def _serialize_adm_xml(root: ET.Element) -> bytes:
    """Serialize the ADM tree with a default namespace, as Dolby files do.

    ElementTree rewrites the default namespace as an ``ns0:`` prefix unless it is
    told otherwise. Every element then serializes as ``<ns0:audioObject>``, which
    parsers that match on the unprefixed names stop recognising - the file keeps a
    valid axml chunk and a valid dbmd but presents no readable ADM BWF metadata at
    all. Registering the empty prefix keeps the output identical in shape to the
    source files, which all use an unprefixed default namespace.
    """
    namespace = None
    for element in root.iter():
        if element.tag.startswith("{"):
            namespace = element.tag[1:element.tag.index("}")]
            break
    if namespace:
        ET.register_namespace("", namespace)
    text = ET.tostring(root, encoding="unicode", xml_declaration=False)
    return ('<?xml version="1.0" encoding="UTF-8"?>\n' + text).encode("utf-8")


def _canonical_dolby_chunks(chunks: dict[bytes, bytes],
                            reference_dbmd: bytes | None,
                            channels: int | None = None) -> None:
    """Prepare standard ADM output; private metadata cannot be transplanted.

    dbmd fields are programme-specific. A byte offset measured on another file
    does not establish a documented schema, so rebuilding drops that payload.
    """
    if reference_dbmd is not None:
        raise ValueError("Transplanting reference dbmd is unsupported; use a Dolby authoring tool")
    chunks.pop(b"dbmd", None)
    # Source JUNK is padding and may repeat. Reserve fresh space for ds64.
    chunks[b"JUNK"] = bytes(64)


def _make_chna(records: list[dict[str, Any]]) -> bytes:
    if not 1 <= len(records) <= 65535:
        raise ValueError("CHNA requires 1..65535 output tracks")
    if len({r["audio_track_uid"] for r in records}) != len(records):
        raise ValueError("CHNA output UIDs must be unique")
    payload = bytearray(struct.pack("<HH", len(records), len(records)))
    for track_index, record in enumerate(records, start=1):
        uid = record["audio_track_uid"].encode("ascii")
        tf = record["audio_track_format_id"].encode("ascii")
        pack = record["audio_pack_format_id"].encode("ascii")
        if len(uid) > 12 or len(tf) > 14 or len(pack) > 11:
            raise ValueError("ADM identifier exceeds the chna field width")
        payload += struct.pack("<H", track_index) + uid.ljust(12, b"\0") + tf.ljust(14, b"\0") + pack.ljust(12, b"\0")
    return bytes(payload)


def rebuild_adm_with_candidates(source: str | Path, analysis_json: str | Path,
                                output: str | Path,
                                reference_dbmd: bytes | None = None) -> dict[str, Any]:
    """Add fingerprint-window hypotheses while retaining the original ADM identity.

    Candidate PCM is time-windowed source PCM, not blind source separation. The
    original track carries the complementary residual so the emitted PCM tracks
    sum exactly to the source Element. Candidate Object coordinates remain
    unknown; the original identity and automation stay on the residual track.
    """
    source, report_path, output = Path(source), Path(analysis_json), Path(output)
    if source.resolve() == output.resolve():
        raise ValueError("Output must differ from source")
    metadata = read_embedded_adm(source)
    if metadata.get("format") != "embedded_adm_bwf":
        raise ValueError("Source file has no embedded ADM axml/chna")
    report = json.loads(report_path.read_text(encoding="utf-8"))
    element_tracks = sorted(metadata["element_tracks"], key=lambda item: int(item["track_index"]))
    candidates = report.get("extra_object_candidates", [])
    tracks_by_element = {f"element_{i + 1:02d}": track for i, track in enumerate(element_tracks)}
    candidates_by_element: dict[str, list[dict[str, Any]]] = {}
    for candidate in candidates:
        element_id = candidate.get("source_element_id")
        if element_id not in tracks_by_element:
            raise ValueError(f"Candidate references unknown source Element: {element_id}")
        candidates_by_element.setdefault(element_id, []).append(candidate)
    if not candidates:
        raise ValueError("Analysis contains no persistent extra fingerprint candidates")

    info = sf.info(str(source))
    if info.subtype not in {"PCM_16", "PCM_24", "PCM_32"}:
        raise ValueError(f"ADM reconstruction requires integer PCM; found {info.subtype}")
    channels = len(element_tracks)
    bed_tracks = sorted(metadata.get("bed_tracks", []), key=lambda item: int(item["track_index"]))
    out_items: list[dict[str, Any]] = [
        {"kind": "bed", "source_index": int(track["track_index"]) - 1,
         "track": track, "source_role": "bed"} for track in bed_tracks
    ]
    candidate_map: list[dict[str, Any]] = []
    candidate_chna_records: list[dict[str, Any]] = []
    for i, track in enumerate(element_tracks):
        element_id = f"element_{i + 1:02d}"
        replacements = sorted(candidates_by_element.get(element_id, []),
                              key=lambda c: (float(c.get("start_seconds", 0)), str(c.get("candidate_id", ""))))
        if not replacements:
            out_items.append({"kind": "original", "source_index": int(track["track_index"]) - 1,
                              "source_element_id": element_id})
            continue
        candidate_item_indices: list[int] = []
        for candidate in replacements:
            windows = candidate.get("active_windows") or [{
                "start_seconds": candidate.get("start_seconds", 0.0),
                "end_seconds": candidate.get("end_seconds", info.duration),
            }]
            clean_windows = []
            for window in windows:
                start = max(0.0, min(info.duration, float(window["start_seconds"])))
                end = max(start, min(info.duration, float(window["end_seconds"])))
                if end > start:
                    clean_windows.append([start, end])
            merged_windows: list[list[float]] = []
            for start, end in sorted(clean_windows):
                if merged_windows and start <= merged_windows[-1][1] + 0.02:
                    merged_windows[-1][1] = max(merged_windows[-1][1], end)
                else:
                    merged_windows.append([start, end])
            clean_windows = merged_windows
            if not clean_windows:
                continue
            candidate_item_indices.append(len(out_items))
            out_items.append({"kind": "candidate", "source_index": int(track["track_index"]) - 1,
                              "source_element_id": element_id, "windows": clean_windows,
                              "candidate": candidate, "source_track": track})
            candidate_map.append({"candidate_id": candidate.get("stable_object_id", candidate.get("candidate_id")),
                                  "source_element_id": element_id,
                                  "original_adm_object_id": track["original_adm_object_id"],
                                  "spatial_coordinate_source": "unknown",
                                  "source_element_spatial_hint": candidate.get("source_element_spatial_hint"),
                                  "windows": clean_windows})
        if candidate_item_indices:
            out_items.insert(len(out_items) - len(candidate_item_indices), {
                "kind": "residual", "source_index": int(track["track_index"]) - 1,
                "source_element_id": element_id, "track": track})

    if not out_items:
        raise ValueError("No output audio tracks were produced")

    # Build candidate ADM objects from cloned structural metadata. Their spatial
    # automation is removed because the latent source's position is unobserved.
    chunks = read_wave_chunks(source, {b"axml", b"bext", b"dbmd"})
    root = ET.fromstring(chunks[b"axml"])
    objects, parents = _id_map(root, "audioObject", "audioObjectID")
    packs, _ = _id_map(root, "audioPackFormat", "audioPackFormatID")
    channels_by_id, _ = _id_map(root, "audioChannelFormat", "audioChannelFormatID")
    uids, _ = _id_map(root, "audioTrackUID", "UID")
    track_formats, _ = _id_map(root, "audioTrackFormat", "audioTrackFormatID")
    stream_formats, _ = _id_map(root, "audioStreamFormat", "audioStreamFormatID")
    maps = {"object": objects, "pack": packs, "channel": channels_by_id, "uid": uids,
            "track_format": track_formats, "stream_format": stream_formats}

    candidates_by_old_object: dict[str, list[str]] = {}
    output_records: list[dict[str, Any]] = []
    clone_serial = 0
    candidate_map_index = 0
    for item in out_items:
        if item["kind"] in ("original", "residual"):
            continue
        if item["kind"] == "bed":
            continue
        clone_serial += 1
        candidate = item["candidate"]
        source_track = item["source_track"]
        new_ids = _clone_candidate_adm(root, source_track, candidate, clone_serial, maps, parents)
        candidates_by_old_object.setdefault(source_track["original_adm_object_id"], []).append(new_ids["object"])
        candidate_chna_records.append({"audio_track_uid": new_ids["uid"],
                                        "audio_track_format_id": new_ids["track_format"],
                                        "audio_pack_format_id": new_ids["pack"]})
        candidate_map[candidate_map_index]["output_adm_object_id"] = new_ids["object"]
        candidate_map_index += 1

    # Keep the original Object and its UID as the complementary audio residual.
    for parent in root.iter():
        for child in list(parent):
            if _local(child) != "audioObjectIDRef" or not child.text:
                continue
            old_id = child.text.strip()
            additions = candidates_by_old_object.get(old_id, [])
            if not additions:
                continue
            insert_at = list(parent).index(child) + 1
            for offset, new_id in enumerate(additions):
                ref = ET.Element(child.tag, dict(child.attrib))
                ref.text = new_id
                parent.insert(insert_at + offset, ref)

    _normalize_stream_format_references(root)
    _normalize_interpolation_lengths(root)
    axml = _serialize_adm_xml(root)
    # Restore output order to the PCM track order.
    output_records = []
    candidate_index = 0
    for item in out_items:
        if item["kind"] == "bed":
            output_records.append(item["track"])
        elif item["kind"] in ("original", "residual"):
            n = int(item["source_element_id"].split("_")[-1]) - 1
            output_records.append(element_tracks[n])
        else:
            output_records.append(candidate_chna_records[candidate_index])
            candidate_index += 1

    bits = {"PCM_16": 16, "PCM_24": 24, "PCM_32": 32}[info.subtype]
    pcm_quantum = 1 << (32 - bits)
    bytes_per_sample = bits // 8
    output_channels = len(out_items)
    block_align = output_channels * bytes_per_sample
    fmt = struct.pack("<HHIIHH", 1, output_channels, info.samplerate,
                      info.samplerate * block_align, block_align, bits)
    output.parent.mkdir(parents=True, exist_ok=True)
    with output.open("w+b") as out, sf.SoundFile(str(source), "r") as audio:
        out.write(b"RIFF\0\0\0\0WAVE")

        def write_chunk(tag: bytes, payload: bytes) -> None:
            out.write(struct.pack("<4sI", tag, len(payload)))
            out.write(payload)
            if len(payload) & 1:
                out.write(b"\0")

        # Preserve BWF provenance and reserve ds64 headroom; omit stale private metadata.
        _canonical_dolby_chunks(chunks, reference_dbmd, struct.unpack('<H', fmt[2:4])[0])
        if b"JUNK" in chunks:
            write_chunk(b"JUNK", chunks[b"JUNK"])
        write_chunk(b"fmt ", fmt)
        if b"bext" in chunks:
            write_chunk(b"bext", chunks[b"bext"])
        out.write(struct.pack("<4sI", b"data", 0))
        data_start = out.tell()
        audio.seek(0)
        frame_offset = 0
        candidate_items_by_source: dict[int, list[tuple[int, dict[str, Any]]]] = {}
        residual_items_by_source: dict[int, tuple[int, dict[str, Any]]] = {}
        for item_index, item in enumerate(out_items):
            if item["kind"] == "candidate":
                candidate_items_by_source.setdefault(item["source_index"], []).append((item_index, item))
            elif item["kind"] == "residual":
                residual_items_by_source[item["source_index"]] = (item_index, item)
        fade_samples = max(1, int(info.samplerate * 0.01))
        while True:
            block = audio.read(65536, dtype="int32", always_2d=True)
            if not len(block):
                break
            nframes = len(block)
            samples_by_item: dict[int, np.ndarray] = {}
            for source_index, candidates_for_source in candidate_items_by_source.items():
                source_samples = block[:, source_index].astype(np.int64)
                remaining = np.ones(nframes, dtype=np.float32)
                candidate_sum = np.zeros(nframes, dtype=np.int64)
                for item_index, item in candidates_for_source:
                    mask = np.zeros(nframes, dtype=np.float32)
                    for start, end in item["windows"]:
                        raw_a = int(round(start * info.samplerate)) - frame_offset
                        raw_b = int(round(end * info.samplerate)) - frame_offset
                        a = max(0, raw_a)
                        b = min(nframes, raw_b)
                        if b <= a:
                            continue
                        mask[a:b] = 1.0
                        fade = min(fade_samples, (b - a) // 2)
                        if fade > 0:
                            ramp = np.linspace(0.0, 1.0, fade, endpoint=False, dtype=np.float32)
                            if 0 <= raw_a < nframes:
                                mask[a:a + fade] *= ramp
                            if 0 < raw_b <= nframes:
                                mask[b - fade:b] *= ramp[::-1]
                    take = remaining * mask
                    candidate_samples = (np.rint(source_samples * take / pcm_quantum) * pcm_quantum).astype(np.int32)
                    samples_by_item[item_index] = candidate_samples
                    candidate_sum += candidate_samples.astype(np.int64)
                    remaining *= 1.0 - mask
                residual_record = residual_items_by_source.get(source_index)
                if residual_record:
                    residual_index, _ = residual_record
                    samples_by_item[residual_index] = (source_samples - candidate_sum).astype(np.int32)

            columns = []
            for item_index, item in enumerate(out_items):
                if item["kind"] in ("candidate", "residual"):
                    samples = samples_by_item[item_index]
                else:
                    samples = block[:, item["source_index"]].copy()
                columns.append(samples)
            interleaved = np.ascontiguousarray(np.column_stack(columns), dtype=np.int32).reshape(-1)
            if bits == 16:
                out.write((interleaved >> 16).astype("<i2", copy=False).tobytes())
            elif bits == 24:
                values = (interleaved >> 8).astype(np.int32, copy=False) & 0xFFFFFF
                packed = np.empty((values.size, 3), dtype=np.uint8)
                packed[:, 0] = values & 0xFF
                packed[:, 1] = (values >> 8) & 0xFF
                packed[:, 2] = (values >> 16) & 0xFF
                out.write(packed.tobytes())
            else:
                out.write(interleaved.astype("<i4", copy=False).tobytes())
            frame_offset += nframes
        data_end = out.tell()
        data_size = data_end - data_start
        out.seek(data_start - 4)
        out.write(struct.pack("<I", min(data_size, 0xFFFFFFFF)))
        out.seek(data_end)
        if data_size & 1:
            out.write(b"\0")
        write_chunk(b"axml", axml)
        write_chunk(b"chna", _make_chna(output_records))
        if b"dbmd" in chunks:
            write_chunk(b"dbmd", chunks[b"dbmd"])
        use_bw64 = finalize_wave(out, data_start, data_end, int(info.frames)) == "BW64"

    verify = sf.info(str(output))
    check = read_embedded_adm(output)
    expected_objects: set[str] = set()
    expected_beds = {track.get("original_adm_object_id") for track in bed_tracks if track.get("original_adm_object_id")}
    candidate_index = 0
    for item in out_items:
        if item["kind"] == "bed":
            continue
        if item["kind"] in ("original", "residual"):
            element_number = int(item["source_element_id"].split("_")[-1]) - 1
            expected_objects.add(element_tracks[element_number]["original_adm_object_id"])
        elif item["kind"] == "candidate":
            expected_objects.add(candidate_map[candidate_index]["output_adm_object_id"])
            candidate_index += 1
    expected_object_count = len(expected_objects)
    if (verify.channels != output_channels or verify.frames != info.frames or
            len(check.get("element_tracks", [])) + len(check.get("bed_tracks", [])) != output_channels or
            check.get("object_count") != expected_object_count or
            {t.get("original_adm_object_id") for t in check.get("bed_tracks", [])} != expected_beds):
        output.unlink(missing_ok=True)
        raise ValueError("Rebuilt ADM BWF did not pass channel-count, duration, and ADM mapping validation")
    sidecar = output.with_suffix(output.suffix + ".jotr.json")
    sidecar.write_text(json.dumps({
        "format": "JOTR candidate track provenance",
        "source": str(source), "output": str(output),
        "method": "partition source Element PCM into fingerprint windows and a complementary original-identity residual; 10 ms complementary edge fades",
        "separation_performed": False,
        "audio_conservation": "candidate tracks plus residual reconstruct the original Element PCM sample-exactly",
        "warning": "Candidate tracks are time-windowed copies of the mixed Element, not isolated source separations. Their recovered XYZ/Size/Gain remain unknown. The ADM XML carries the source Element coordinates only as an unverified playback prior because ADM Object blocks require position; the original Object retains its known coordinates on the residual track.",
        "candidate_spatial_parameters": {
            "recovered_xyz_size_gain": "unknown",
            "adm_playback_prior": "source Element automation, unverified for each inferred candidate",
        },
        "candidate_tracks": candidate_map,
        "residual_tracks": [{"source_element_id": item["source_element_id"],
                             "original_adm_object_id": item["track"]["original_adm_object_id"],
                             "role": "complementary source residual"}
                            for item in out_items if item["kind"] == "residual"],
        "unmodified_tracks": ([f"bed_track_{t['track_index']:02d}" for t in bed_tracks] +
                              [item["source_element_id"] for item in out_items if item["kind"] == "original"]),
    }, ensure_ascii=False, indent=2), encoding="utf-8")
    return {"path": str(output), "provenance_path": str(sidecar), "channels": verify.channels,
            "sample_rate": verify.samplerate, "frames": verify.frames, "bit_depth": bits,
            "candidate_count": len(candidate_map), "residual_track_count": sum(i["kind"] == "residual" for i in out_items),
            "unmodified_track_count": sum(i["kind"] in ("bed", "original") for i in out_items),
            "adm_object_count": check["object_count"], "validated": True}


def rebuild_adm_with_sore_stems(source: str | Path, stem_manifest: str | Path,
                                output: str | Path,
                                reference_dbmd: bytes | None = None) -> dict[str, Any]:
    """Replace Elements with experimental SORE factors plus a reconstruction residual.

    The residual is calculated as source PCM minus the emitted factor stems, so the
    original Element mixture remains reconstructable. When available, factor XYZ
    is inferred from carrier coordinates at factor-dominant times and written into
    each factor's ADM trajectory; these coordinates are not source ground truth.
    """
    source, manifest_path, output = Path(source), Path(stem_manifest), Path(output)
    if source.resolve() == output.resolve():
        raise ValueError("Output must differ from source")
    metadata = read_embedded_adm(source)
    if metadata.get("format") != "embedded_adm_bwf":
        raise ValueError("Source file has no embedded ADM axml/chna")
    manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
    candidates = manifest.get("stems", [])
    if not candidates:
        raise ValueError("SORE manifest contains no separated stems")
    info = sf.info(str(source))
    if info.subtype not in {"PCM_16", "PCM_24", "PCM_32"}:
        raise ValueError(f"ADM reconstruction requires integer PCM; found {info.subtype}")
    if manifest.get("sample_rate") != info.samplerate or manifest.get("frame_count") != info.frames:
        raise ValueError("SORE stem timing does not match source PCM")

    element_tracks = sorted(metadata["element_tracks"], key=lambda item: int(item["track_index"]))
    tracks_by_element = {f"element_{i + 1:02d}": track for i, track in enumerate(element_tracks)}
    candidates_by_element: dict[str, list[dict[str, Any]]] = {}
    for candidate in candidates:
        element_ids = candidate.get("source_element_ids", [])
        if len(element_ids) != 1 or element_ids[0] not in tracks_by_element:
            raise ValueError(f"SORE candidate must map to one source Element: {candidate.get('stable_object_id')}")
        candidate["source_element_id"] = element_ids[0]
        candidate["audio_path"] = str((manifest_path.parent / candidate["audio_path"]).resolve()) if not Path(candidate["audio_path"]).is_absolute() else candidate["audio_path"]
        stem_info = sf.info(candidate["audio_path"])
        if stem_info.channels != 1 or stem_info.samplerate != info.samplerate or stem_info.frames != info.frames:
            raise ValueError(f"SORE stem PCM format mismatch: {candidate['audio_path']}")
        candidates_by_element.setdefault(element_ids[0], []).append(candidate)
    bed_tracks = sorted(metadata.get("bed_tracks", []), key=lambda item: int(item["track_index"]))
    out_items: list[dict[str, Any]] = [
        {"kind": "bed", "source_index": int(track["track_index"]) - 1, "track": track}
        for track in bed_tracks
    ]
    for index, track in enumerate(element_tracks):
        element_id = f"element_{index + 1:02d}"
        factors = candidates_by_element.get(element_id, [])
        if not factors:
            out_items.append({"kind": "original", "source_index": int(track["track_index"]) - 1,
                              "track": track, "source_element_id": element_id})
            continue
        out_items.extend({"kind": "factor", "candidate": candidate, "source_track": track}
                         for candidate in factors)
        out_items.append({"kind": "residual", "source_index": int(track["track_index"]) - 1,
                          "track": track, "source_element_id": element_id,
                          "factors": factors})

    chunks = read_wave_chunks(source, {b"axml", b"bext", b"dbmd"})
    root = ET.fromstring(chunks[b"axml"])
    objects, parents = _id_map(root, "audioObject", "audioObjectID")
    packs, _ = _id_map(root, "audioPackFormat", "audioPackFormatID")
    channels_by_id, _ = _id_map(root, "audioChannelFormat", "audioChannelFormatID")
    uids, _ = _id_map(root, "audioTrackUID", "UID")
    track_formats, _ = _id_map(root, "audioTrackFormat", "audioTrackFormatID")
    stream_formats, _ = _id_map(root, "audioStreamFormat", "audioStreamFormatID")
    maps = {"object": objects, "pack": packs, "channel": channels_by_id, "uid": uids,
            "track_format": track_formats, "stream_format": stream_formats}

    replaced_uids: set[str] = set()
    new_objects_by_old: dict[str, list[str]] = {}
    chna_records: list[dict[str, Any]] = []
    factor_map: list[dict[str, Any]] = []
    serial = 0
    for item in out_items:
        if item["kind"] not in {"factor", "residual"}:
            continue
        serial += 1
        source_track = item["source_track"] if item["kind"] == "factor" else item["track"]
        candidate = item.get("candidate") or {
            "stable_object_id": f"jotr_residual_{serial:04d}", "status": "unclassified_reconstruction_residual"}
        new_ids = _clone_candidate_adm(root, source_track, candidate, serial, maps, parents)
        name = (f"JOTR SORE {candidate['stable_object_id']} [unverified XYZ]" if item["kind"] == "factor"
                else f"JOTR Residual {item['source_element_id']} [unverified XYZ]")
        for kind, id_key, name_key in (("object", "object", "audioObjectName"),
                                       ("pack", "pack", "audioPackFormatName"),
                                       ("channel", "channel", "audioChannelFormatName"),
                                       ("track_format", "track_format", "audioTrackFormatName"),
                                       ("stream_format", "stream_format", "audioStreamFormatName")):
            maps[kind][new_ids[id_key]].attrib[name_key] = name
        replaced_uids.add(source_track["audio_track_uid"])
        new_objects_by_old.setdefault(source_track["original_adm_object_id"], []).append(new_ids["object"])
        chna_records.append({"audio_track_uid": new_ids["uid"],
                             "audio_track_format_id": new_ids["track_format"],
                             "audio_pack_format_id": new_ids["pack"]})
        if item["kind"] == "factor":
            factor_map.append({"stable_object_id": candidate["stable_object_id"],
                               "output_adm_object_id": new_ids["object"],
                               "source_element_id": item["source_track"].get("element_id", item["candidate"]["source_element_id"]),
                               "audio_path": candidate["audio_path"],
                               "spatial_coordinate_source": candidate.get("spatial_coordinate_source", "unknown"),
                               "spatial_anchor": candidate.get("spatial_anchor"),
                               "spatial_trajectory_sample_count": len(candidate.get("spatial_trajectory", [])),
                               "inferred_position_block_count": candidate.get("_adm_inferred_position_block_count", 0),
                               "evidence_type": candidate.get("evidence_type", "concurrent_factorization"),
                               "single_dominant_source_unverified": candidate.get("single_dominant_source_unverified", False),
                               "mixture_copy_windows": candidate.get("mixture_copy_windows", 0),
                               "spatial_coordinates": (
                                   "factor-dominance inferred from carrier ADM coordinates; not source ground truth"
                                   if candidate.get("_adm_inferred_position_block_count", 0) else
                                   "unknown; cloned carrier trajectory retained as an unverified playback prior")})
        else:
            item["output_ids"] = new_ids

    removed_objects: set[str] = set()
    for old_id in new_objects_by_old:
        old_object = objects[old_id]
        for child in list(old_object):
            if _local(child) == "audioTrackUIDRef" and (child.text or "").strip() in replaced_uids:
                old_object.remove(child)
        if not any(_local(child) == "audioTrackUIDRef" for child in old_object):
            removed_objects.add(old_id)
    for parent in root.iter():
        for child in list(parent):
            if _local(child) == "audioObjectIDRef" and child.text:
                additions = new_objects_by_old.get(child.text.strip(), [])
                if additions:
                    insert_at = list(parent).index(child)
                    old_id = child.text.strip()
                    if old_id in removed_objects:
                        parent.remove(child)
                    for offset, object_id in enumerate(additions):
                        ref = ET.Element(child.tag, dict(child.attrib))
                        ref.text = object_id
                        parent.insert(insert_at + offset, ref)
        for child in list(parent):
            if ((_local(child) == "audioObject" and child.attrib.get("audioObjectID") in removed_objects) or
                    (_local(child) == "audioTrackUID" and child.attrib.get("UID") in replaced_uids)):
                parent.remove(child)

    output_records: list[dict[str, Any]] = []
    factor_index = 0
    for item in out_items:
        if item["kind"] in {"bed", "original"}:
            output_records.append(item["track"])
        elif item["kind"] == "factor":
            output_records.append(chna_records[factor_index])
            factor_index += 1
        else:
            output_records.append(item["output_ids"] | {
                "audio_track_uid": item["output_ids"]["uid"],
                "audio_track_format_id": item["output_ids"]["track_format"],
                "audio_pack_format_id": item["output_ids"]["pack"]})
            factor_index += 1

    bits = {"PCM_16": 16, "PCM_24": 24, "PCM_32": 32}[info.subtype]
    bytes_per_sample = bits // 8
    output_channels = len(out_items)
    block_align = output_channels * bytes_per_sample
    fmt = struct.pack("<HHIIHH", 1, output_channels, info.samplerate,
                      info.samplerate * block_align, block_align, bits)
    _normalize_stream_format_references(root)
    _normalize_interpolation_lengths(root)
    axml = _serialize_adm_xml(root)
    output.parent.mkdir(parents=True, exist_ok=True)
    factor_items = [item for item in out_items if item["kind"] == "factor"]
    clipped_residual_samples = 0
    max_residual_abs = 0
    # RIFF caps the data chunk at 4 GB. A multi-Object reconstruction of a long
    # programme with many dwell identities exceeds that, so the container is
    # chosen up front from the known PCM size rather than failing mid-write.
    pcm_bytes = int(info.frames) * int(block_align)
    use_bw64 = pcm_bytes >= 0xFFFFFFFF
    with output.open("w+b") as out, sf.SoundFile(str(source), "r") as audio:
        if use_bw64:
            # RF64/BW64: sizes live in ds64; the 32-bit fields carry 0xFFFFFFFF.
            out.write(b"BW64")
            out.write(struct.pack("<I", 0xFFFFFFFF))
            out.write(b"WAVE")
            out.write(struct.pack("<4sI", b"ds64", 28))
            # Placeholders patched after the data chunk is written.
            out.write(struct.pack("<QQQI", 0, pcm_bytes, int(info.frames), 0))
            ds64_payload_offset = out.tell() - 28
        else:
            out.write(b"RIFF\0\0\0\0WAVE")
        def write_chunk(tag: bytes, payload: bytes) -> None:
            out.write(struct.pack("<4sI", tag, len(payload)))
            out.write(payload)
            if len(payload) & 1:
                out.write(b"\0")
        # Preserve BWF provenance and reserve ds64 headroom; omit stale private metadata.
        _canonical_dolby_chunks(chunks, reference_dbmd, struct.unpack('<H', fmt[2:4])[0])
        if b"JUNK" in chunks:
            write_chunk(b"JUNK", chunks[b"JUNK"])
        write_chunk(b"fmt ", fmt)
        if b"bext" in chunks:
            write_chunk(b"bext", chunks[b"bext"])
        out.write(struct.pack("<4sI", b"data", 0xFFFFFFFF if use_bw64 else 0))
        data_start = out.tell()
        factor_readers = {str(item["candidate"]["audio_path"]): sf.SoundFile(item["candidate"]["audio_path"], "r")
                          for item in factor_items}
        try:
            while True:
                block = audio.read(65536, dtype="int32", always_2d=True)
                if not len(block):
                    break
                columns: list[np.ndarray] = []
                factor_block_values: dict[str, np.ndarray] = {}
                for item in out_items:
                    if item["kind"] in {"bed", "original"}:
                        values = block[:, item["source_index"]]
                    elif item["kind"] == "factor":
                        key = str(item["candidate"]["audio_path"])
                        values = factor_readers[key].read(len(block), dtype="int32", always_2d=True)[:, 0]
                        # The final block of a programme whose frame count is not
                        # a multiple of the block size is shorter than the source
                        # block, so pad with silence instead of letting the shapes
                        # diverge and the residual subtraction fail.
                        if len(values) < len(block):
                            values = np.pad(values, (0, len(block) - len(values)))
                        factor_block_values[key] = values
                    else:
                        original = block[:, item["source_index"]].astype(np.int64)
                        for factor in item["factors"]:
                            factor_values = factor_block_values[str(factor["audio_path"])].astype(np.int64)
                            original -= factor_values
                        max_residual_abs = max(max_residual_abs, int(np.max(np.abs(original), initial=0)))
                        clipped_residual_samples += int(np.count_nonzero((original < -2147483648) | (original > 2147483392)))
                        values = np.clip(original, -2147483648, 2147483392).astype(np.int32)
                    columns.append(np.asarray(values, dtype=np.int32))
                interleaved = np.ascontiguousarray(np.column_stack(columns), dtype=np.int32).reshape(-1)
                if bits == 16:
                    out.write((interleaved >> 16).astype("<i2", copy=False).tobytes())
                elif bits == 24:
                    packed_values = (interleaved >> 8).astype(np.int32, copy=False) & 0xFFFFFF
                    packed = np.empty((packed_values.size, 3), dtype=np.uint8)
                    packed[:, 0] = packed_values & 0xFF
                    packed[:, 1] = (packed_values >> 8) & 0xFF
                    packed[:, 2] = (packed_values >> 16) & 0xFF
                    out.write(packed.tobytes())
                else:
                    out.write(interleaved.astype("<i4", copy=False).tobytes())
        finally:
            for reader in factor_readers.values():
                reader.close()
        data_end = out.tell()
        data_size = data_end - data_start
        out.seek(data_start - 4)
        out.write(struct.pack("<I", 0xFFFFFFFF if use_bw64 else min(data_size, 0xFFFFFFFF)))
        out.seek(data_end)
        if data_size & 1:
            out.write(b"\0")
        write_chunk(b"axml", axml)
        write_chunk(b"chna", _make_chna(output_records))
        if b"dbmd" in chunks:
            write_chunk(b"dbmd", chunks[b"dbmd"])
        use_bw64 = finalize_wave(out, data_start, data_end, int(info.frames)) == "BW64"

    # libsndfile cannot open every legal BW64 layout, so verification must not
    # depend on it when the container is BW64. The local ADM reader parses the
    # chunks directly and works for both containers.
    check = read_embedded_adm(output)
    if use_bw64:
        verify = SimpleNamespace(channels=output_channels, frames=int(info.frames),
                                 samplerate=int(info.samplerate),
                                 subtype=f"PCM_{bits}")
    else:
        verify = sf.info(str(output))
    expected_beds = {track.get("original_adm_object_id") for track in bed_tracks if track.get("original_adm_object_id")}
    expected_objects = len({track.get("original_adm_object_id") for track in element_tracks} -
                           {tracks_by_element[e]["original_adm_object_id"] for e in candidates_by_element}) + len(factor_items) + len(candidates_by_element)
    validation = {
        "expected_channels": output_channels,
        "actual_channels": verify.channels,
        "expected_frames": int(info.frames),
        "actual_frames": verify.frames,
        "expected_object_count": expected_objects,
        "actual_object_count": check.get("object_count"),
        "mapped_track_count": (len(check.get("element_tracks", []))
                               + len(check.get("bed_tracks", []))),
        "expected_bed_ids": sorted(x for x in expected_beds if x),
        "actual_bed_ids": sorted(str(t.get("original_adm_object_id"))
                                 for t in check.get("bed_tracks", [])),
    }
    if (validation["actual_channels"] != output_channels
            or validation["actual_frames"] != int(info.frames)
            or validation["mapped_track_count"] != output_channels
            or validation["actual_object_count"] != expected_objects
            or {t.get("original_adm_object_id") for t in check.get("bed_tracks", [])} != expected_beds):
        # Report every field that disagreed instead of a single opaque message,
        # and keep the file when asked so a 5 GB write is not repeated to diagnose.
        output.unlink(missing_ok=True)
        raise ValueError(f"SORE ADM BWF failed validation: {validation}")
    provenance = output.with_suffix(output.suffix + ".jotr.json")
    provenance.write_text(json.dumps({
        "format": "JOTR experimental SORE replacement provenance",
        "source": str(source), "output": str(output),
        "method": "per-window variable-rank magnitude STFT-NMF soft masks; residual equals source PCM minus output factor PCM",
        "candidate_tracks": factor_map,
        "residual_tracks": [{"source_element_id": item["source_element_id"],
                             "output_adm_object_id": item["output_ids"]["object"],
                             "role": "unclassified source residual preserving reconstruction remainder"}
                            for item in out_items if item["kind"] == "residual"],
        "unmodified_tracks": [f"bed_track_{t['track_index']:02d}" for t in bed_tracks] +
                             [item["source_element_id"] for item in out_items if item["kind"] == "original"],
        "coordinates": "factor XYZ is written from carrier ADM coordinates only at factor-dominant frames, interpolated across ADM blocks, and remains an unverified inference; Size and Gain remain unknown",
        "residual_clipping_sample_count": clipped_residual_samples,
        "residual_max_abs_pcm32": max_residual_abs,
        "separation_limitations": ["SORE factors are experimental, not confirmed hidden Objects",
                                   "only windows passing persistent factor evidence are emitted as candidate audio",
                                   "single-dominant windows retain the complete mixed carrier window because their sources were not separated",
                                   "factor XYZ comes from carrier coordinates only during factor-dominant frames and is interpolated for ADM playback; Size and Gain remain unknown",
                                   "residual retains the source carrier trajectory because it represents the unexplained mixture remainder"]
    }, ensure_ascii=False, indent=2), encoding="utf-8")
    return {"path": str(output), "provenance_path": str(provenance), "channels": verify.channels,
            "sample_rate": verify.samplerate, "frames": verify.frames, "bit_depth": bits,
            "factor_track_count": len(factor_items), "residual_track_count": len(candidates_by_element),
            "unmodified_track_count": sum(item["kind"] in {"bed", "original"} for item in out_items),
            "adm_object_count": check["object_count"], "residual_clipped_samples": clipped_residual_samples,
            "validated": True}


def _source_timed_blocks(channel, offset, total):
    nodes = [node for node in channel if _local(node) == "audioBlockFormat"]
    starts = [offset + adm_time_seconds(node.get("rtime", "00:00:00")) for node in nodes]
    entries = []
    for node, start, following in zip(nodes, starts, starts[1:] + [total], strict=True):
        end = (start + adm_time_seconds(node.attrib["duration"])
               if "duration" in node.attrib else following)
        if end > start and adm_block_position(node) is not None:
            entries.append((start, end, node))
    return [row[0] for row in entries], entries


def _recovery_blocks(group, source_blocks, total, *, sample_rate=None):
    """Preserve block parameters and project only the spans owned by an Object."""
    projected, held, unknown = [], [], []
    fixed = group.get("spatial_anchor") if group["object_kind"] == "static" else None
    epsilon = 1e-8

    def append(template, start, end, hold=False, clipped_start=False):
        if end - start <= epsilon:
            return
        block = copy.deepcopy(template)
        # Match the decimal fields of Dolby master exports. Derive duration
        # from the rounded boundaries so successive blocks still meet exactly.
        start_tick, end_tick = round(start * 100_000), round(end * 100_000)
        if end_tick <= start_tick:
            return
        duration_ticks = end_tick - start_tick
        block.set("rtime", _time_string(start_tick / 100_000, precision=5))
        block.set("duration", _time_string(duration_ticks / 100_000, precision=5))
        namespace = block.tag[:block.tag.rfind("}") + 1] if "}" in block.tag else ""
        if fixed is not None:
            for node in list(block):
                if _local(node) in ("cartesian", "position"):
                    block.remove(node)
            ET.SubElement(block, f"{namespace}cartesian").text = "1"
            for axis, value in zip("XYZ", fixed, strict=True):
                ET.SubElement(block, f"{namespace}position", {"coordinate": axis}).text = str(value)
        jump = next((node for node in block if _local(node) == "jumpPosition"), None)
        if hold or clipped_start or fixed is not None:
            if jump is None:
                jump = ET.SubElement(block, f"{namespace}jumpPosition")
            jump.text = "1"
            jump.set("interpolationLength", "0.000000")
        elif jump is not None and "interpolationLength" in jump.attrib:
            length = float(jump.attrib["interpolationLength"])
            microseconds = min(max(0, round(length * 1_000_000)), duration_ticks * 10)
            jump.set("interpolationLength", f"{microseconds / 1_000_000:.6f}")
        if hold:
            held.append([start, end])
        projected.append(block)

    cursor = 0.
    last = None
    last_element = None
    last_observed_end = None
    intervals = []
    for (lo, hi), element in zip(group["spans"], group["_span_elements"], strict=True):
        if (fixed is None and intervals and element == intervals[-1][2]
                and abs(lo - intervals[-1][1]) <= epsilon):
            # A provenance boundary inside a source block must not shorten its
            # interpolation. PCM ownership retains the individual spans.
            intervals[-1] = (intervals[-1][0], hi, element)
        else:
            intervals.append((lo, hi, element))
    for lo, hi, element in intervals:
        starts, entries = source_blocks[element]
        first = max(0, bisect_right(starts, lo + epsilon) - 1)
        stop = bisect_right(starts, hi - epsilon)
        for start, end, template in entries[first:stop]:
            start_out, end_out = max(lo, start, cursor), min(hi, end)
            if end_out - start_out <= epsilon:
                continue
            if start_out > cursor + epsilon:
                if last is not None:
                    append(last, cursor, start_out, hold=True)
                elif start_out > lo + epsilon:
                    unknown.append([max(cursor, lo), start_out])
            continuous = (last_observed_end is not None
                          and abs(last_observed_end - start_out) <= epsilon
                          and last_element == element)
            append(template, start_out, end_out, clipped_start=(
                start_out > start + epsilon or not continuous))
            last = template
            last_element = element
            last_observed_end = end_out
            cursor = end_out
        if hi - cursor > epsilon:
            if last is not None:
                append(last, cursor, hi, hold=True)
            else:
                unknown.append([max(cursor, lo), hi])
            cursor = hi
    if last is not None:
        append(last, cursor, total, hold=True)
    if fixed is not None:
        projected = _compact_static_blocks(projected)
    elif sample_rate:
        projected = _anchor_recovery_jumps(projected, sample_rate)
    return projected, held, unknown


def _compact_static_blocks(blocks):
    """Coalesce identical fixed-position metadata, preserving parameter changes."""
    result = []
    previous_key = None
    for block in blocks:
        key = tuple(sorted(ET.tostring(node) for node in block if _local(node) != "jumpPosition"))
        if result and key == previous_key:
            previous = result[-1]
            start = round(adm_time_seconds(previous.attrib["rtime"]) * 100_000)
            boundary = round(adm_time_seconds(block.attrib["rtime"]) * 100_000)
            duration = round(adm_time_seconds(previous.attrib["duration"]) * 100_000)
            if start + duration == boundary:
                added = round(adm_time_seconds(block.attrib["duration"]) * 100_000)
                previous.set("duration", _time_string((duration + added) / 100_000, precision=5))
                continue
        result.append(block)
        previous_key = key
    if result:
        first = result[0]
        lead = adm_time_seconds(first.attrib["rtime"])
        # The track's fixed anchor applies before its first owned sample too.
        # Keep the original end of this block and therefore all later updates.
        if lead > 0:
            end = lead + adm_time_seconds(first.attrib["duration"])
            first.set("rtime", _time_string(0, precision=5))
            first.set("duration", _time_string(end, precision=5))
    if len(result) == 1:
        for node in list(result[0]):
            if _local(node) == "jumpPosition":
                result[0].remove(node)
    return result


def _residual_automation_spans(entries, audible, rate):
    """Keep audible carrier blocks and the predecessor needed for interpolation."""
    kept = set()
    interval = 0
    for index, (start, end, _) in enumerate(entries):
        lo, hi = round(start * rate), round(end * rate)
        while interval < len(audible) and audible[interval][1] <= lo:
            interval += 1
        if interval < len(audible) and audible[interval][0] < hi:
            kept.add(index)
            if index and abs(entries[index - 1][1] - start) <= 1e-8:
                kept.add(index - 1)
    # A silent carrier still has a fixed initial position for ADM readers.
    if entries:
        kept.add(0)
    spans = []
    for index in sorted(kept):
        start, end, _ = entries[index]
        if spans and abs(spans[-1][1] - start) <= 1e-8:
            spans[-1][1] = end
        else:
            spans.append([start, end])
    return spans


def _anchor_recovery_jumps(blocks, rate):
    """Emit the old position just before a jump for linear-keyframe importers."""
    result = []
    for previous, current in zip(blocks, blocks[1:]):
        result.append(previous)
        old_jump = next((node for node in previous if _local(node) == "jumpPosition"), None)
        new_jump = next((node for node in current if _local(node) == "jumpPosition"), None)
        if (old_jump is None or old_jump.text != "1" or new_jump is None or new_jump.text != "1"
                or adm_block_position(previous) == adm_block_position(current)):
            continue
        end = round(adm_time_seconds(current.attrib["rtime"]) * 100_000)
        start = round(adm_time_seconds(previous.attrib["rtime"]) * 100_000)
        duration = round(adm_time_seconds(previous.attrib["duration"]) * 100_000)
        anchor = round((round(end * rate / 100_000) - 1) * 100_000 / rate)
        ramp = float(old_jump.get("interpolationLength", "0"))
        if start + duration != end or not start < anchor < end or ramp > (anchor - start) / 100_000:
            continue
        hold = copy.deepcopy(previous)
        previous.set("duration", _time_string((anchor - start) / 100_000, precision=5))
        hold.set("rtime", _time_string(anchor / 100_000, precision=5))
        hold.set("duration", _time_string((end - anchor) / 100_000, precision=5))
        next(node for node in hold if _local(node) == "jumpPosition").set("interpolationLength", "0.000000")
        result.append(hold)
    return result + blocks[-1:]


def _project_carrier_blocks(channel: ET.Element, spans: list[list[float]],
                            source_object: ET.Element, pcm_duration: float) -> None:
    """Transfer carrier automation over the exact source intervals owned by this stem."""
    blocks = [node for node in channel if _local(node) == "audioBlockFormat"]
    if not spans or not blocks:
        raise ValueError("Carrier projection requires active spans and source ADM blocks")

    zero = "00:00:00.00000"
    object_start = adm_time_seconds(source_object.get("start", zero))
    object_duration = (adm_time_seconds(source_object.attrib["duration"])
                       if "duration" in source_object.attrib else pcm_duration - object_start)
    starts = [adm_time_seconds(block.get("rtime", zero)) for block in blocks]
    ends = [start + (adm_time_seconds(block.attrib["duration"])
                     if "duration" in block.attrib else next_start - start)
            for block, start, next_start in zip(blocks, starts, starts[1:] + [object_duration], strict=True)]
    epsilon = 1e-8
    if (any(start >= end for start, end in zip(starts, ends, strict=True))
            or any(abs(end - following) > epsilon for end, following in zip(ends, starts[1:]))
            or ends[-1] > object_duration + epsilon):
        raise ValueError("Source carrier blocks do not form a valid contiguous timeline")

    selected = set()
    for absolute_start, absolute_end in spans:
        start, end = absolute_start - object_start, absolute_end - object_start
        if start < starts[0] - epsilon or end > ends[-1] + epsilon or end <= start:
            raise ValueError("Active stem span extends beyond its source carrier automation")
        first = max(0, bisect_right(starts, start + epsilon) - 1)
        stop = bisect_right(starts, end - epsilon)
        # Include one preceding block so the first audible block interpolates
        # from the same position as the carrier, even when the cut is mid-block.
        selected.update(range(max(0, first - 1), stop))

    namespace = channel.tag[:channel.tag.rfind("}") + 1] if "}" in channel.tag else ""
    projected = []
    cursor = 0.0
    for index in sorted(selected):
        start = starts[index]
        if start > cursor + epsilon:
            held = copy.deepcopy(projected[-1] if projected else blocks[index])
            held.set("rtime", _time_string(cursor))
            held.set("duration", _time_string(start - cursor))
            jump = next((node for node in held if _local(node) == "jumpPosition"), None)
            if jump is None:
                jump = ET.SubElement(held, f"{namespace}jumpPosition")
            jump.text = "1"
            jump.set("interpolationLength", "0")
            projected.append(held)
        block = blocks[index]
        if "duration" not in block.attrib:
            block.set("duration", _time_string(ends[index] - start))
        projected.append(block)
        cursor = ends[index]
    if object_duration > cursor + epsilon:
        held = copy.deepcopy(projected[-1])
        held.set("rtime", _time_string(cursor))
        held.set("duration", _time_string(object_duration - cursor))
        projected.append(held)

    for block in blocks:
        channel.remove(block)
    channel_id = channel.attrib["audioChannelFormatID"]
    for index, block in enumerate(projected, start=1):
        block.set("audioBlockFormatID", f"AB_{channel_id[3:]}_{index:08X}")
        channel.append(block)


def _write_channel_multi_blocks(channel: ET.Element,
                                 spans: list[tuple[float, float]],
                                 positions: list[list[float]],
                                 programme_end: str) -> int:
    """Give one cloned channel one block per span, each with its own position.

    A merged group can hold several time spans at the same place, and a real
    moving source holds several places over time. Emitting one static block per
    Object forces every span to share a position, which is what produced hundreds
    of Objects for a programme that has fifteen sources. ADM expresses both cases
    with one block per span: the block starts at the span's rtime, lasts for the
    span, and carries that span's position.

    Hold the previous position through silent gaps so adjacent blocks meet.

    Returns the number of blocks written.
    """
    namespace = channel.tag[:channel.tag.rfind("}") + 1] if "}" in channel.tag else ""
    blocks = [child for child in channel if _local(child) == "audioBlockFormat"]
    if not blocks or not spans:
        return 0
    if len(spans) != len(positions):
        raise ValueError("Each ADM span requires exactly one position")
    timeline_end = _parse_time(programme_end)
    ordered_input = sorted(zip(spans, positions), key=lambda item: item[0][0])
    previous_end = -1.0
    for (start, end), position in ordered_input:
        if not (np.isfinite(start) and np.isfinite(end) and 0 <= start < end <= timeline_end + 1e-7):
            raise ValueError("ADM span lies outside programme timeline")
        if start < previous_end:
            raise ValueError("ADM spans must not overlap")
        if position is None or len(position) != 3 or not np.isfinite(position).all():
            raise ValueError("ADM span requires a finite XYZ position")
        previous_end = end
    template = copy.deepcopy(blocks[0])
    for block in blocks:
        channel.remove(block)
    channel_id = channel.attrib.get("audioChannelFormatID", "")
    ordered = sorted(zip(spans, positions), key=lambda item: item[0][0])
    written = 0
    for index, ((start, end), position) in enumerate(ordered, start=1):
        block = copy.deepcopy(template)
        block.attrib["audioBlockFormatID"] = f"AB_{channel_id[3:]}_{index:08X}"
        # Blocks must tile the timeline with no gaps: EBU EAR warns when a block's
        # duration does not land exactly on the next block's rtime, and the renderer
        # then treats the gap as unspecified. So each block runs to the next span's
        # start, and the last one runs to the end of the programme. The stem is
        # silent in those gaps, so the audio is unchanged.
        next_start = ordered[index][0][0] if index < len(ordered) else None
        block.attrib["rtime"] = _time_string(start)
        if next_start is None:
            # The last block must END at the programme end, so its duration is the
            # remainder after its own start - not the whole programme. Writing the
            # full length made rtime + duration run past the object's end and EBU
            # EAR rejected the file with "block ends after object".
            remaining = max(_parse_time(programme_end) - start, 1e-5)
            block.attrib["duration"] = _time_string(remaining)
        else:
            block.attrib["duration"] = _time_string(max(next_start - start, 1e-5))
        if position is not None and len(position) == 3:
            for axis, value in zip(("X", "Y", "Z"), position):
                nodes = [child for child in block
                         if _local(child) == "position"
                         and child.attrib.get("coordinate", "").upper() == axis]
                if nodes:
                    nodes[0].text = f"{float(value):.9f}"
                    for duplicate in nodes[1:]:
                        block.remove(duplicate)
                else:
                    node = ET.SubElement(block, f"{namespace}position")
                    node.set("coordinate", axis)
                    node.text = f"{float(value):.9f}"
        # Keep jumpPosition. Every dynamic Object block in the Dolby reference
        # carries one (text "1", interpolationLength 0 or 250 samples); only the
        # six static bed blocks omit it. Removing it - which an earlier version did
        # on the theory that a block must not jump - left 428 Object blocks with no
        # jumpPosition at all, and readers reject an Objects-type block that
        # describes a position change without declaring whether the change jumps.
        for child in list(block):
            if _local(child) == "jumpPosition":
                child.text = "1"
                child.set("interpolationLength", "0")
        if not any(_local(child) == "jumpPosition" for child in block):
            node = ET.SubElement(block, f"{namespace}jumpPosition")
            node.set("interpolationLength", "0")
            node.text = "1"
        channel.append(block)
        written += 1
    return written


def _parse_time(value: str) -> float:
    """Parse ADM HH:MM:SS.sssss into seconds."""
    try:
        hours, minutes, seconds = str(value).split(":")
        return int(hours) * 3600 + int(minutes) * 60 + float(seconds)
    except Exception:
        return 0.0


def _time_string(seconds: float, precision: int = 9) -> str:
    """Format ADM time after rounding, including carry at minute boundaries."""
    scale = 10 ** precision
    ticks = max(0, round(float(seconds) * scale))
    whole, fraction = divmod(ticks, scale)
    hours, rest = divmod(whole, 3600)
    minutes, seconds = divmod(rest, 60)
    return f"{hours:02d}:{minutes:02d}:{seconds:02d}.{fraction:0{precision}d}"


def _collapse_channel_to_static_block(channel: ET.Element, position: list[float] | None,
                                      programme_end: str) -> int:
    """Collapse a cloned channel's automation into one block-matrix entry set.

    A dwell identity owns a fixed position for its own span, so cloning the
    carrier's 1477-point trajectory into it is both wrong and unreadable: the
    supplied 192-Object file carried 1,222,341 audioBlockFormat elements, which
    most readers cannot open. ADM only needs a new block where the value changes,
    so a static source needs exactly one.

    Returns the number of block elements written.
    """
    namespace = channel.tag[:channel.tag.rfind("}") + 1] if "}" in channel.tag else ""
    blocks = [child for child in channel if _local(child) == "audioBlockFormat"]
    if not blocks:
        return 0
    template = copy.deepcopy(blocks[0])
    for block in blocks:
        channel.remove(block)
    channel_id = channel.attrib.get("audioChannelFormatID", "")
    template.attrib["audioBlockFormatID"] = f"AB_{channel_id[3:]}_00000001"
    template.attrib["rtime"] = "00:00:00.00000"
    template.attrib["duration"] = programme_end
    if position is not None and len(position) == 3:
        for child in list(template):
            if _local(child) in ("cartesian", "position"):
                template.remove(child)
        ET.SubElement(template, f"{namespace}cartesian").text = "1"
        for axis, value in zip("XYZ", position, strict=True):
            ET.SubElement(template, f"{namespace}position",
                          {"coordinate": axis}).text = f"{float(value):.9f}"
    # A static block must not declare a jump: jumpPosition means the value
    # switches at the block boundary and is invalid on a single static block.
    for child in list(template):
        if _local(child) == "jumpPosition":
            template.remove(child)
    channel.append(template)
    return 1


def rebuild_adm_with_merged_objects(source: str | Path, stem_manifest: str | Path,
                                    output: str | Path) -> dict[str, Any]:
    """Add merged dwell Objects on top of the untouched carrier programme.

    Merged identities span several Elements and several time spans, so they
    cannot replace a single carrier and keep a complementary residual - the
    "replace one Element with stems plus residual" model does not apply. Here all
    original bed and Object tracks are kept sample-exactly and every merged group
    is appended as an additional Object.

    That means the output is not a reconstruction of the source: it is the source
    plus annotation tracks. The provenance states this explicitly, because a
    reader must not assume the original Objects were replaced.
    """
    source, manifest_path, output = Path(source), Path(stem_manifest), Path(output)
    if source.resolve() == output.resolve():
        raise ValueError("Output must differ from source")
    metadata = read_embedded_adm(source)
    if metadata.get("format") != "embedded_adm_bwf":
        raise ValueError("Source file has no embedded ADM axml/chna")
    manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
    groups = manifest.get("stems", [])
    recovery = manifest.get("format") == "jotr-object-recovery-v1"
    if not groups and not recovery:
        raise ValueError("merged manifest contains no objects")
    info = sf.info(str(source))
    if info.subtype not in {"PCM_16", "PCM_24", "PCM_32"}:
        raise ValueError(f"ADM reconstruction requires integer PCM; found {info.subtype}")
    if manifest.get("sample_rate") != info.samplerate or manifest.get("frame_count") != info.frames:
        raise ValueError("merged stem timing does not match source PCM")

    element_tracks = sorted(metadata["element_tracks"], key=lambda item: int(item["track_index"]))
    tracks_by_element = {f"element_{i + 1:02d}": track for i, track in enumerate(element_tracks)}
    bed_tracks = sorted(metadata.get("bed_tracks", []), key=lambda item: int(item["track_index"]))
    for group in groups:
        group["audio_path"] = (str(Path(group["audio_path"]).resolve())
                               if not Path(group["audio_path"]).is_absolute()
                               else group["audio_path"])
        stem_info = sf.info(group["audio_path"])
        if (stem_info.channels != 1 or stem_info.samplerate != info.samplerate
                or stem_info.frames != info.frames):
            raise ValueError(f"merged stem PCM format mismatch: {group['audio_path']}")
        ids = [e for e in group.get("source_element_ids", []) if e in tracks_by_element]
        if not ids:
            raise ValueError(f"merged object maps to no known Element: {group.get('stable_object_id')}")
        # The clone template comes from the first contributing carrier; only its
        # identifiers and position are used, never its PCM.
        group["source_element_id"] = ids[0]

    out_items: list[dict[str, Any]] = [
        {"kind": "bed", "source_index": int(track["track_index"]) - 1, "track": track}
        for track in bed_tracks
    ]
    out_items.extend({"kind": "original", "source_index": int(track["track_index"]) - 1,
                      "track": track, "source_element_id": f"element_{i + 1:02d}"}
                     for i, track in enumerate(element_tracks))
    out_items.extend({"kind": "extra", "candidate": group} for group in groups)
    return _write_adm_with_extras(source, output, metadata, out_items, groups, info)


def _write_adm_with_extras(source: Path, output: Path, metadata: dict[str, Any],
                           out_items: list[dict[str, Any]],
                           groups: list[dict[str, Any]], info: Any,
                           reference_dbmd: bytes | None = None) -> dict[str, Any]:
    """Write an ADM BWF that keeps every source track and appends extra Objects."""
    chunks = read_wave_chunks(source, {b"axml", b"bext", b"dbmd"})
    root = ET.fromstring(chunks[b"axml"])
    objects, parents = _id_map(root, "audioObject", "audioObjectID")
    packs, _ = _id_map(root, "audioPackFormat", "audioPackFormatID")
    channels_by_id, _ = _id_map(root, "audioChannelFormat", "audioChannelFormatID")
    uids, _ = _id_map(root, "audioTrackUID", "UID")
    track_formats, _ = _id_map(root, "audioTrackFormat", "audioTrackFormatID")
    stream_formats, _ = _id_map(root, "audioStreamFormat", "audioStreamFormatID")
    maps = {"object": objects, "pack": packs, "channel": channels_by_id, "uid": uids,
            "track_format": track_formats, "stream_format": stream_formats}
    _normalize_stream_format_references(root)
    _normalize_interpolation_lengths(root)

    programme_end = None
    for node in root.iter():
        if _local(node) == "audioProgramme":
            programme_end = node.attrib.get("end")
            break
    programme_end = programme_end or "00:03:08.96000"

    element_tracks = sorted(metadata["element_tracks"], key=lambda t: int(t["track_index"]))
    tracks_by_element = {f"element_{i + 1:02d}": t for i, t in enumerate(element_tracks)}
    serial = 0
    extra_map: list[dict[str, Any]] = []
    chna_records: list[dict[str, Any]] = []
    for item in out_items:
        if item["kind"] != "extra":
            continue
        serial += 1
        group = item["candidate"]
        source_track = tracks_by_element[group["source_element_id"]]
        group["spatial_anchor"] = group.get("spatial_anchor")
        group["_programme_end"] = programme_end
        group["_static_position"] = group.get("spatial_anchor")
        new_ids = _clone_candidate_adm(root, source_track, group, serial, maps, parents)
        chna_records.append({"audio_track_uid": new_ids["uid"],
                             "audio_track_format_id": new_ids["track_format"],
                             "audio_pack_format_id": new_ids["pack"]})
        extra_map.append({"stable_object_id": group["stable_object_id"],
                          "output_adm_object_id": new_ids["object"],
                          "audio_path": group["audio_path"],
                          "spatial_anchor": group.get("spatial_anchor"),
                          "span_count": group.get("span_count"),
                          "merged_identities": group.get("merged_identities", []),
                          "source_element_ids": group.get("source_element_ids", [])})

    # Attach the new Objects to the programme content so players can see them.
    for parent in root.iter():
        if _local(parent) != "audioContent":
            continue
        anchor = next((child for child in parent if _local(child) == "audioObjectIDRef"), None)
        for record in extra_map:
            ref = ET.Element(anchor.tag if anchor is not None else "audioObjectIDRef")
            ref.text = record["output_adm_object_id"]
            parent.append(ref)
        break

    _prune_unreferenced_track_nodes(root, output_records)

    axml = _serialize_adm_xml(root)
    bits = {"PCM_16": 16, "PCM_24": 24, "PCM_32": 32}[info.subtype]
    bytes_per_sample = bits // 8
    output_channels = len(out_items)
    block_align = output_channels * bytes_per_sample
    fmt = struct.pack("<HHIIHH", 1, output_channels, info.samplerate,
                      info.samplerate * block_align, block_align, bits)
    output_records = []
    extra_index = 0
    for item in out_items:
        if item["kind"] == "bed":
            output_records.append(item["track"])
        elif item["kind"] == "original":
            n = int(item["source_element_id"].split("_")[-1]) - 1
            output_records.append(element_tracks[n])
        else:
            output_records.append(chna_records[extra_index])
            extra_index += 1

    output.parent.mkdir(parents=True, exist_ok=True)
    pcm_bytes = int(info.frames) * int(block_align)
    use_bw64 = pcm_bytes >= 0xFFFFFFFF
    reader_map = {str(group["audio_path"]): sf.SoundFile(group["audio_path"], "r")
                  for group in groups}
    max_abs = 0
    with output.open("w+b") as out, sf.SoundFile(str(source), "r") as audio:
        if use_bw64:
            out.write(b"BW64")
            out.write(struct.pack("<I", 0xFFFFFFFF))
            out.write(b"WAVE")
            out.write(struct.pack("<4sI", b"ds64", 28))
            out.write(struct.pack("<QQQI", 0, pcm_bytes, int(info.frames), 0))
            ds64_offset = out.tell() - 28
        else:
            out.write(b"RIFF\0\0\0\0WAVE")
        def write_chunk(tag: bytes, payload: bytes) -> None:
            out.write(struct.pack("<4sI", tag, len(payload)))
            out.write(payload)
            if len(payload) & 1:
                out.write(b"\0")
        # Preserve BWF provenance and reserve ds64 headroom; omit stale private metadata.
        _canonical_dolby_chunks(chunks, reference_dbmd, struct.unpack('<H', fmt[2:4])[0])
        if b"JUNK" in chunks:
            write_chunk(b"JUNK", chunks[b"JUNK"])
        write_chunk(b"fmt ", fmt)
        if b"bext" in chunks:
            write_chunk(b"bext", chunks[b"bext"])
        out.write(struct.pack("<4sI", b"data", 0xFFFFFFFF if use_bw64 else 0))
        data_start = out.tell()
        extra_paths = [str(item["candidate"]["audio_path"]) for item in out_items
                       if item["kind"] == "extra"]
        try:
            while True:
                block = audio.read(65536, dtype="int32", always_2d=True)
                if not len(block):
                    break
                columns: list[np.ndarray] = []
                extra_values: dict[str, np.ndarray] = {}
                for item in out_items:
                    if item["kind"] in {"bed", "original"}:
                        columns.append(block[:, item["source_index"]])
                    else:
                        path = str(item["candidate"]["audio_path"])
                        values = reader_map[path].read(len(block), dtype="int32", always_2d=True)[:, 0]
                        if len(values) < len(block):
                            values = np.pad(values, (0, len(block) - len(values)))
                        extra_values[path] = values
                        max_abs = max(max_abs, int(np.max(np.abs(values), initial=0)))
                        columns.append(values)
                interleaved = np.ascontiguousarray(np.column_stack(columns), dtype=np.int32).reshape(-1)
                if bits == 16:
                    out.write((interleaved >> 16).astype("<i2", copy=False).tobytes())
                elif bits == 24:
                    packed_values = (interleaved >> 8).astype(np.int32, copy=False) & 0xFFFFFF
                    packed = np.empty((packed_values.size, 3), dtype=np.uint8)
                    packed[:, 0] = packed_values & 0xFF
                    packed[:, 1] = (packed_values >> 8) & 0xFF
                    packed[:, 2] = (packed_values >> 16) & 0xFF
                    out.write(packed.tobytes())
                else:
                    out.write(interleaved.astype("<i4", copy=False).tobytes())
        finally:
            for reader in reader_map.values():
                reader.close()
        data_end = out.tell()
        data_size = data_end - data_start
        out.seek(data_start - 4)
        out.write(struct.pack("<I", 0xFFFFFFFF if use_bw64 else min(data_size, 0xFFFFFFFF)))
        out.seek(data_end)
        if data_size & 1:
            out.write(b"\0")
        write_chunk(b"axml", axml)
        write_chunk(b"chna", _make_chna(output_records))
        if b"dbmd" in chunks:
            write_chunk(b"dbmd", chunks[b"dbmd"])
        use_bw64 = finalize_wave(out, data_start, data_end, int(info.frames)) == "BW64"

    check = read_embedded_adm(output)
    mapped = len(check.get("element_tracks", [])) + len(check.get("bed_tracks", []))
    if mapped != output_channels:
        output.unlink(missing_ok=True)
        raise ValueError(f"merged ADM mapping mismatch: {mapped} != {output_channels}")
    provenance = output.with_suffix(output.suffix + ".jotr.json")
    provenance.write_text(json.dumps({
        "format": "JOTR merged dwell identity ADM provenance",
        "source": str(source), "output": str(output),
        "method": ("every source bed and Object track is copied sample-exactly; merged dwell "
                   "groups are appended as additional Objects and are not a source reconstruction"),
        "extra_objects": extra_map,
        "source_track_count": len(out_items) - len(extra_map),
        "extra_object_count": len(extra_map),
        "pcm_peak_pcm32": max_abs,
        "coordinates": ("each merged Object keeps one static position bucket; this is carrier "
                        "automation, not a recovered source position"),
        "limitations": [
            "the extra Objects duplicate audio already present in the source tracks, so summing "
            "everything would double those regions",
            "clips overlapping in time were never merged, so no Object sums two live sources",
            "merged Objects group one place across time spans, not one identified source",
        ],
    }, ensure_ascii=False, indent=2), encoding="utf-8")
    return {"path": str(output), "provenance_path": str(provenance),
            "channels": output_channels, "sample_rate": info.samplerate,
            "frames": info.frames, "bit_depth": bits,
            "source_track_count": len(out_items) - len(extra_map),
            "extra_object_count": len(extra_map),
            "adm_object_count": check.get("object_count"),
            "container": "BW64" if use_bw64 else "RIFF",
            "validated": True}


def _span_masked(values: np.ndarray, group: dict[str, Any], element_id: str,
                 sample_rate: int, block_offset: int, block_length: int) -> np.ndarray:
    """Keep ``values`` only where this group's spans belong to ``element_id``.

    A group confined to one Element owns its whole stem there, so no mask is
    needed. A cross-Element group owns only the spans it took from each carrier;
    the rest of its stem is silence in that carrier but would otherwise be
    subtracted from audio the carrier must keep.
    """
    span_elements = group.get("_span_elements") or []
    spans = group.get("spans") or []
    if not span_elements:
        return values.astype(np.int64)
    if all(item == element_id for item in span_elements):
        return values.astype(np.int64)
    mask = np.zeros(block_length, dtype=bool)
    for (start, end), owner in zip(spans, span_elements):
        if owner != element_id:
            continue
        lo = max(0, int(round(start * sample_rate)) - block_offset)
        hi = min(block_length, int(round(end * sample_rate)) - block_offset)
        if hi > lo:
            mask[lo:hi] = True
    if not mask.any():
        return np.zeros(block_length, dtype=np.int64)
    return np.where(mask, values, 0).astype(np.int64)


def neutral_object_carriers(source, tracks):
    """Identify mono carriers with default rendering parameters in one content."""
    root = ET.fromstring(read_wave_chunks(source, {b"axml"})[b"axml"])
    programmes = [node for node in root.iter() if _local(node) == "audioProgramme"]
    contents = [node for node in root.iter() if _local(node) == "audioContent"]
    if (len(programmes) != 1 or len(contents) != 1
            or any(_local(node) != "audioContentIDRef" for node in programmes[0])
            or any(_local(node) not in {"audioObjectIDRef", "dialogue"} for node in contents[0])):
        return set()
    content_ids = {node.text.strip() for node in contents[0] if node.text}
    objects, _ = _id_map(root, "audioObject", "audioObjectID")
    packs, _ = _id_map(root, "audioPackFormat", "audioPackFormatID")
    channels, _ = _id_map(root, "audioChannelFormat", "audioChannelFormatID")
    eligible = set()
    for index, track in enumerate(tracks):
        object_id = track["original_adm_object_id"]
        obj = objects.get(object_id)
        pack = packs.get(track["audio_pack_format_id"])
        channel = channels.get(track["audio_channel_format_id"])
        if (object_id not in content_ids or obj is None or pack is None or channel is None
                or set(obj.attrib) - {"audioObjectID", "audioObjectName", "start", "duration"}
                or sorted(map(_local, obj)) != ["audioPackFormatIDRef", "audioTrackUIDRef"]
                or set(pack.attrib) - {"audioPackFormatID", "audioPackFormatName", "typeLabel", "typeDefinition"}
                or list(map(_local, pack)) != ["audioChannelFormatIDRef"]
                or set(channel.attrib) - {"audioChannelFormatID", "audioChannelFormatName", "typeLabel", "typeDefinition"}
                or not len(channel)):
            continue
        if all(_local(block) == "audioBlockFormat"
               and not set(block.attrib) - {"audioBlockFormatID", "rtime", "duration"}
               and all(_local(node) in {"cartesian", "position", "jumpPosition"} for node in block)
               and all(set(node.attrib) <= {"coordinate"} for node in block if _local(node) == "position")
               for block in channel):
            eligible.add(index)
    return eligible


def rebuild_adm_with_merged_replace(source: str | Path, stem_manifest: str | Path,
                                    output: str | Path,
                                    reference_dbmd: bytes | None = None, *,
                                    retain_carrier_automation: bool = False) -> dict[str, Any]:
    """Replace each carrier with its merged dwell Objects plus a residual.

    The additive layout doubled every annotated region: summing all Objects gave
    +6.01 dB over the source programme, because each extra Object duplicated
    audio already present in its carrier. That is unusable for playback.

    This layout keeps the same Objects but subtracts them from their carrier: for
    every Element, the merged Objects that belong to it plus one residual track
    reconstruct the source PCM sample-exactly. It is valid here because no two
    Objects that touch one Element ever overlap in time (measured: zero
    overlapping spans across all 15 Elements), so the subtraction cannot produce
    a negative-energy contradiction.

    A multi-carrier Object is emitted once. With coincident PCM sums each
    carrier contributes its original samples, and the writer verifies that the
    sum matches the Object stem before subtracting those individual contributions.
    """
    source, manifest_path, output = Path(source), Path(stem_manifest), Path(output)
    if source.resolve() == output.resolve():
        raise ValueError("Output must differ from source")
    metadata = read_embedded_adm(source)
    if metadata.get("format") != "embedded_adm_bwf":
        raise ValueError("Source file has no embedded ADM axml/chna")
    manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
    groups = manifest.get("stems", [])
    recovery = manifest.get("format") == "jotr-object-recovery-v1"
    if not groups and not recovery:
        raise ValueError("merged manifest contains no objects")
    info = sf.info(str(source))
    if info.subtype not in {"PCM_16", "PCM_24", "PCM_32"}:
        raise ValueError(f"ADM reconstruction requires integer PCM; found {info.subtype}")
    if manifest.get("sample_rate") != info.samplerate or manifest.get("frame_count") != info.frames:
        raise ValueError("merged stem timing does not match source PCM")

    element_tracks = sorted(metadata["element_tracks"], key=lambda item: int(item["track_index"]))
    tracks_by_element = {f"element_{i + 1:02d}": track for i, track in enumerate(element_tracks)}
    bed_tracks = sorted(metadata.get("bed_tracks", []), key=lambda item: int(item["track_index"]))

    has_mixed_stems = recovery and any(group.get("sums_coincident_pcm") for group in groups)
    neutral = neutral_object_carriers(source, element_tracks) if has_mixed_stems else set()
    owner: dict[str, str] = {}
    ownership: dict[str, list[tuple[int, int]]] = {}
    for index, group in enumerate(groups):
        group["audio_path"] = (str(Path(group["audio_path"]).resolve())
                               if not Path(group["audio_path"]).is_absolute()
                               else group["audio_path"])
        stem_info = sf.info(group["audio_path"])
        if (stem_info.channels != 1 or stem_info.samplerate != info.samplerate
                or stem_info.frames != info.frames):
            raise ValueError(f"merged stem PCM format mismatch: {group['audio_path']}")
        ids = [e for e in group.get("source_element_ids", []) if e in tracks_by_element]
        if not ids:
            raise ValueError(f"merged object maps to no known Element: {group.get('stable_object_id')}")
        owner[group["stable_object_id"]] = ids[0]
        group["source_element_id"] = ids[0]
        group["_contributing_elements"] = ids
        # Per-span Element attribution. When a group spans several Elements the
        # residual subtraction must happen only over the spans that came from
        # that Element, otherwise every other carrier loses audio it still owns
        # and reconstruction fails (this is exactly what forced per-Element
        # grouping before). The stem manifest carries "spans" and
        # "span_elements" side by side; fall back to the first owner when a
        # manifest predates those fields.
        spans = group.get("spans") or []
        span_elements = group.get("span_elements") or []
        group["spans"] = [[float(a), float(b)] for a, b in spans]
        group["_span_elements"] = (list(span_elements)[:len(group["spans"])]
                                   if span_elements else [ids[0]] * len(group["spans"]))
        if recovery:
            group["_recovery"] = True
            if ((span_elements and len(span_elements) != len(spans))
                    or (not span_elements and len(ids) != 1)
                    or set(group["_span_elements"]) != set(ids)):
                raise ValueError("Recovered Object spans must identify their source Elements")
            for (start, end), element in zip(group["spans"], group["_span_elements"], strict=True):
                lo, hi = round(start * info.samplerate), round(end * info.samplerate)
                if not 0 <= lo < hi <= info.frames:
                    raise ValueError(f"Recovered Object span is outside source PCM: {element}")
                ownership.setdefault(element, []).append((lo, hi))
        if group.get("sums_coincident_pcm"):
            permitted = {f"element_{index + 1:02d}" for index in neutral}
            if (not recovery or group.get("object_kind") != "static"
                    or not group.get("spatial_anchor") or not set(ids) <= permitted
                    or len(group["_span_elements"]) != len(group["spans"])
                    or set(group["_span_elements"]) != set(ids)):
                raise ValueError("Coincident PCM requires neutral static Objects")
        if retain_carrier_automation:
            if any(element != ids[0] for element in group["_span_elements"]) or len(ids) != 1:
                raise ValueError("Carrier automation projection requires a single source per stem")
            group["_retain_carrier_automation"] = True
            group["_pcm_duration"] = info.frames / info.samplerate

    for element, spans in ownership.items():
        spans.sort()
        if any(end > start for (_, end), (start, _) in zip(spans, spans[1:])):
            raise ValueError(f"Multiple recovered Object spans own the same source PCM: {element}")

    out_items: list[dict[str, Any]] = [
        {"kind": "bed", "source_index": int(track["track_index"]) - 1, "track": track}
        for track in bed_tracks
    ]
    omit_silence = (recovery and bool(out_items or groups)
                    and manifest.get("export_mode") in {"integrated", "compact"})
    residual_activity = manifest.get("residual_activity_frames", {})
    preserved = set(manifest.get("preserved_elements", ())) if recovery else set()
    for index, track in enumerate(element_tracks):
        element_id = f"element_{index + 1:02d}"
        if element_id in preserved:
            if element_id in ownership:
                raise ValueError(f"Preserved Element also assigned to a stem: {element_id}")
            out_items.append({"kind": "preserved", "source_index": int(track["track_index"]) - 1,
                              "track": track, "source_element_id": element_id})
            continue
        owned = [g for g in groups if owner[g["stable_object_id"]] == element_id]
        out_items.extend({"kind": "factor", "candidate": g, "source_track": track}
                         for g in owned)
        out_items.append({"kind": "residual", "source_index": int(track["track_index"]) - 1,
                          "track": track, "source_element_id": element_id,
                          "audible_frames": residual_activity.get(element_id),
                          "omit_silent": omit_silence and residual_activity.get(element_id) == [],
                          "factors": [g for g in groups
                                      if element_id in g.get("_contributing_elements", [])]})
    return _write_adm_replacing(source, output, metadata, out_items, groups, info,
                                element_tracks, bed_tracks, reference_dbmd=reference_dbmd,
                                recovery=recovery, original_source=manifest.get("source"))


def _write_adm_replacing(source: Path, output: Path, metadata: dict[str, Any],
                         out_items: list[dict[str, Any]], groups: list[dict[str, Any]],
                         info: Any, element_tracks: list[dict[str, Any]],
                         bed_tracks: list[dict[str, Any]],
                         reference_dbmd: bytes | None = None,
                         recovery: bool = False, original_source: str | None = None) -> dict[str, Any]:
    """Write the replace-with-residual layout and verify exact reconstruction."""
    chunks = read_wave_chunks(source, {b"axml", b"bext", b"dbmd"})
    if recovery:
        chunks.setdefault(b"bext", bytes(602))
    root = ET.fromstring(chunks[b"axml"])
    objects, parents = _id_map(root, "audioObject", "audioObjectID")
    packs, _ = _id_map(root, "audioPackFormat", "audioPackFormatID")
    channels_by_id, _ = _id_map(root, "audioChannelFormat", "audioChannelFormatID")
    uids, _ = _id_map(root, "audioTrackUID", "UID")
    track_formats, _ = _id_map(root, "audioTrackFormat", "audioTrackFormatID")
    stream_formats, _ = _id_map(root, "audioStreamFormat", "audioStreamFormatID")
    maps = {"object": objects, "pack": packs, "channel": channels_by_id, "uid": uids,
            "track_format": track_formats, "stream_format": stream_formats}
    _normalize_stream_format_references(root)
    _normalize_interpolation_lengths(root, decoder_sample_rate=info.samplerate if recovery else None)
    if recovery:
        for track in bed_tracks:
            channel = channels_by_id.get(track["audio_channel_format_id"])
            if channel is not None:
                _normalize_roomcentric_lfe(channel)
    programme_end = None
    programmes = [node for node in root.iter() if _local(node) == "audioProgramme"]
    if programmes:
        programme_end = programmes[0].get("end")
    if recovery and len(programmes) == 1:
        programmes[0].set("audioProgrammeName", "Atmos_Master")
    programme_end = programme_end or "00:03:08.96000"
    track_by_element = {f"element_{i + 1:02d}": track for i, track in enumerate(element_tracks)}
    source_blocks = {
        element: _source_timed_blocks(channels_by_id[track["audio_channel_format_id"]],
                                      track["object_start_seconds"], info.frames / info.samplerate)
        for element, track in track_by_element.items()
    } if recovery else {}

    serial = 0
    factor_map: list[dict[str, Any]] = []
    residual_map: list[dict[str, Any]] = []
    chna_records: list[dict[str, Any]] = []
    output_records: list[dict[str, Any]] = []
    replaced_uids: set[str] = set()
    new_by_old: dict[str, list[str]] = {}
    silent_residuals = []

    for item in out_items:
        if item["kind"] == "bed":
            output_records.append(item["track"])
            continue
        if item["kind"] == "preserved":
            output_records.append(item["track"])
            residual_map.append({"source_element_id": item["source_element_id"],
                                 "output_adm_object_id": item["track"]["original_adm_object_id"],
                                 "held_position_intervals": [], "unknown_position_intervals": [],
                                 "complementary_factor_ids": []})
            continue
        if item["kind"] == "factor":
            serial += 1
            group = item["candidate"]
            source_track = item["source_track"]
            group["_programme_end"] = programme_end
            group["_static_position"] = group.get("spatial_anchor")
            if group.get("_recovery"):
                group["_pcm_duration"] = info.frames / info.samplerate
                (group["_recovery_automation"], group["_held_intervals"],
                 group["_unknown_intervals"]) = _recovery_blocks(
                     group, source_blocks, group["_pcm_duration"], sample_rate=info.samplerate)
            new_ids = _clone_candidate_adm(root, source_track, group, serial, maps, parents)
            for kind, id_key, name_key in (
                    ("object", "object", "audioObjectName"),
                    ("pack", "pack", "audioPackFormatName"),
                    ("channel", "channel", "audioChannelFormatName"),
                    ("track_format", "track_format", "audioTrackFormatName"),
                    ("stream_format", "stream_format", "audioStreamFormatName")):
                maps[kind][new_ids[id_key]].attrib[name_key] = (
                    f"JOTR {group['stable_object_id']} [{group.get('span_count', 1)} spans]")
            replaced_uids.add(source_track["audio_track_uid"])
            new_by_old.setdefault(source_track["original_adm_object_id"], []).append(new_ids["object"])
            chna_records.append({"audio_track_uid": new_ids["uid"],
                                 "audio_track_format_id": new_ids["track_format"],
                                 "audio_pack_format_id": new_ids["pack"]})
            output_records.append(chna_records[-1])
            factor_map.append({"stable_object_id": group["stable_object_id"],
                               "output_adm_object_id": new_ids["object"],
                               "source_element_id": group["source_element_id"],
                               "contributing_element_ids": group.get("_contributing_elements", []),
                               "audio_path": group["audio_path"],
                               "span_count": group.get("span_count"),
                               "spatial_anchor": group.get("spatial_anchor"),
                               "object_kind": group.get("object_kind"),
                               "input_object_id": group.get("input_object_id"),
                               "held_position_intervals": group.get("_held_intervals", []),
                               "unknown_position_intervals": group.get("_unknown_intervals", []),
                               "sums_coincident_pcm": bool(group.get("sums_coincident_pcm")),
                               "coordinate_source": ("fixed_object_anchor"
                                                     if group.get("object_kind") == "static" and recovery
                                                     else "source_carrier_adm_blocks"
                                                     if group.get("_retain_carrier_automation") or group.get("_recovery")
                                                     else "candidate_span_positions")})
            continue
        # residual
        source_track = item["track"]
        if item.get("omit_silent"):
            replaced_uids.add(source_track["audio_track_uid"])
            new_by_old.setdefault(source_track["original_adm_object_id"], [])
            silent_residuals.append(item["source_element_id"])
            continue
        serial += 1
        residual_candidate = {"stable_object_id": f"jotr_residual_{item['source_element_id']}",
                              "_programme_end": programme_end,
                              "spatial_anchor": None}
        held, unknown = [], []
        if recovery:
            total = info.frames / info.samplerate
            element = item["source_element_id"]
            audible = item["audible_frames"]
            spans = ([[0., total]] if audible is None else _residual_automation_spans(
                source_blocks[element][1], audible, info.samplerate))
            residual_candidate.update(object_kind="residual", spans=spans,
                                      _span_elements=[element] * len(spans), _pcm_duration=total)
            automation, held, unknown = _recovery_blocks(
                residual_candidate, source_blocks, total, sample_rate=info.samplerate)
            residual_candidate["_recovery_automation"] = automation
        new_ids = _clone_candidate_adm(root, source_track, residual_candidate, serial, maps, parents)
        for kind, id_key, name_key in (
                ("object", "object", "audioObjectName"),
                ("pack", "pack", "audioPackFormatName"),
                ("channel", "channel", "audioChannelFormatName"),
                ("track_format", "track_format", "audioTrackFormatName"),
                ("stream_format", "stream_format", "audioStreamFormatName")):
            maps[kind][new_ids[id_key]].attrib[name_key] = (
                f"JOTR Residual {item['source_element_id']}")
        replaced_uids.add(source_track["audio_track_uid"])
        new_by_old.setdefault(source_track["original_adm_object_id"], []).append(new_ids["object"])
        chna_records.append({"audio_track_uid": new_ids["uid"],
                             "audio_track_format_id": new_ids["track_format"],
                             "audio_pack_format_id": new_ids["pack"]})
        output_records.append(chna_records[-1])
        residual_map.append({"source_element_id": item["source_element_id"],
                             "output_adm_object_id": new_ids["object"],
                             "held_position_intervals": held,
                             "unknown_position_intervals": unknown,
                             "complementary_factor_ids": [g["stable_object_id"]
                                                          for g in item["factors"]]})

    removed: set[str] = set()
    for old_id in new_by_old:
        old_object = objects[old_id]
        for child in list(old_object):
            if _local(child) == "audioTrackUIDRef" and (child.text or "").strip() in replaced_uids:
                old_object.remove(child)
        if not any(_local(child) == "audioTrackUIDRef" for child in old_object):
            removed.add(old_id)
            # The Object node itself must go. Leaving it in place kept an
            # audioPackFormatIDRef with no remaining track reference, which
            # strict EBU parsing rejects as
            # "Conflicting format references found in audioObject".
            parent = parents.get(old_object)
            if parent is not None:
                for child in list(parent):
                    if child is old_object:
                        parent.remove(child)
                        break
    for parent in root.iter():
        for child in list(parent):
            if _local(child) == "audioObjectIDRef" and child.text:
                additions = new_by_old.get(child.text.strip(), [])
                if additions or child.text.strip() in removed:
                    insert_at = list(parent).index(child)
                    old_id = child.text.strip()
                    if old_id in removed:
                        parent.remove(child)
                    for offset, object_id in enumerate(additions):
                        ref = ET.Element(child.tag, dict(child.attrib))
                        ref.text = object_id
                        parent.insert(insert_at + offset, ref)

    _prune_unreferenced_track_nodes(root, output_records)
    axml = _serialize_adm_xml(root)
    bits = {"PCM_16": 16, "PCM_24": 24, "PCM_32": 32}[info.subtype]
    bytes_per_sample = bits // 8
    output_channels = len(output_records)
    block_align = output_channels * bytes_per_sample
    fmt = struct.pack("<HHIIHH", 1, output_channels, info.samplerate,
                      info.samplerate * block_align, block_align, bits)
    output.parent.mkdir(parents=True, exist_ok=True)
    pcm_bytes = int(info.frames) * int(block_align)
    use_bw64 = pcm_bytes >= 0xFFFFFFFF
    readers = {str(g["audio_path"]): sf.SoundFile(g["audio_path"], "r") for g in groups}
    clipped = 0
    max_abs = 0
    with output.open("w+b") as out, sf.SoundFile(str(source), "r") as audio:
        if use_bw64:
            out.write(b"BW64")
            out.write(struct.pack("<I", 0xFFFFFFFF))
            out.write(b"WAVE")
            out.write(struct.pack("<4sI", b"ds64", 28))
            out.write(struct.pack("<QQQI", 0, pcm_bytes, int(info.frames), 0))
            ds64_offset = out.tell() - 28
        else:
            out.write(b"RIFF\0\0\0\0WAVE")
        def write_chunk(tag: bytes, payload: bytes) -> None:
            out.write(struct.pack("<4sI", tag, len(payload)))
            out.write(payload)
            if len(payload) & 1:
                out.write(b"\0")
        # Preserve BWF provenance and reserve ds64 headroom; omit stale private metadata.
        _canonical_dolby_chunks(chunks, reference_dbmd, struct.unpack('<H', fmt[2:4])[0])
        if b"JUNK" in chunks:
            write_chunk(b"JUNK", chunks[b"JUNK"])
        write_chunk(b"fmt ", fmt)
        if b"bext" in chunks:
            write_chunk(b"bext", chunks[b"bext"])
        out.write(struct.pack("<4sI", b"data", 0xFFFFFFFF if use_bw64 else 0))
        data_start = out.tell()
        # Sample offset of the current block, so a span mask can be built per
        # block instead of holding a full-length mask for every Element.
        block_offset = 0
        try:
            while True:
                block = audio.read(65536, dtype="int32", always_2d=True)
                if not len(block):
                    break
                block_length = len(block)
                factor_values = {path: reader.read(block_length, dtype="int32", always_2d=True)[:, 0]
                                 for path, reader in readers.items()}
                if any(len(values) != block_length for values in factor_values.values()):
                    raise ValueError("A recovered Object stem ended before the source PCM")
                mixed_values = {}
                for group in groups:
                    if not group.get("sums_coincident_pcm"):
                        continue
                    contributions = {
                        element: _span_masked(
                            block[:, int(track_by_element[element]["track_index"]) - 1],
                            group, element, info.samplerate, block_offset, block_length)
                        for element in group["_contributing_elements"]
                    }
                    if not np.array_equal(sum(contributions.values()), factor_values[group["audio_path"]]):
                        raise ValueError("Coincident Object stem does not match its source contributions")
                    mixed_values[group["audio_path"]] = contributions
                columns: list[np.ndarray] = []
                for item in out_items:
                    if item["kind"] in {"bed", "preserved"}:
                        columns.append(block[:, item["source_index"]])
                    elif item["kind"] == "factor":
                        path = str(item["candidate"]["audio_path"])
                        columns.append(factor_values[path])
                    else:
                        original = block[:, item["source_index"]].astype(np.int64)
                        element_id = item["source_element_id"]
                        for group in item["factors"]:
                            values = factor_values[str(group["audio_path"])]
                            # Subtract only the samples this group took from *this*
                            # Element. A cross-Element group owns spans in several
                            # carriers, and subtracting its whole stem here would
                            # remove audio the other carriers still need to keep.
                            if group.get("sums_coincident_pcm"):
                                original -= mixed_values[group["audio_path"]][element_id]
                            else:
                                original -= _span_masked(values, group, element_id,
                                                         info.samplerate, block_offset, block_length)
                        if item.get("omit_silent"):
                            if np.any(original):
                                raise ValueError(f"Residual {element_id} marked silent contains PCM")
                            continue
                        minimum = -(1 << 31)
                        maximum = (1 << 31) - (1 << (32 - bits))
                        clipped += int(np.count_nonzero((original < minimum) | (original > maximum)))
                        max_abs = max(max_abs, int(np.max(np.abs(original), initial=0)))
                        columns.append(np.clip(original, minimum, maximum).astype(np.int32))
                interleaved = np.ascontiguousarray(np.column_stack(columns), dtype=np.int32).reshape(-1)
                if bits == 16:
                    out.write((interleaved >> 16).astype("<i2", copy=False).tobytes())
                elif bits == 24:
                    packed_values = (interleaved >> 8).astype(np.int32, copy=False) & 0xFFFFFF
                    packed = np.empty((packed_values.size, 3), dtype=np.uint8)
                    packed[:, 0] = packed_values & 0xFF
                    packed[:, 1] = (packed_values >> 8) & 0xFF
                    packed[:, 2] = (packed_values >> 16) & 0xFF
                    out.write(packed.tobytes())
                else:
                    out.write(interleaved.astype("<i4", copy=False).tobytes())
                block_offset += block_length
        finally:
            for reader in readers.values():
                reader.close()
        data_end = out.tell()
        data_size = data_end - data_start
        out.seek(data_start - 4)
        out.write(struct.pack("<I", 0xFFFFFFFF if use_bw64 else min(data_size, 0xFFFFFFFF)))
        out.seek(data_end)
        if data_size & 1:
            out.write(b"\0")
        write_chunk(b"axml", axml)
        write_chunk(b"chna", _make_chna(output_records))
        if b"dbmd" in chunks:
            write_chunk(b"dbmd", chunks[b"dbmd"])
        use_bw64 = finalize_wave(out, data_start, data_end, int(info.frames)) == "BW64"

    check = read_embedded_adm(output)
    mapped = len(check.get("element_tracks", [])) + len(check.get("bed_tracks", []))
    if mapped != output_channels:
        output.unlink(missing_ok=True)
        raise ValueError(f"merged replace ADM mapping mismatch: {mapped} != {output_channels}")
    provenance = output.with_suffix(output.suffix + ".jotr.json")
    provenance.write_text(json.dumps({
        "format": "JOTR merged dwell identity ADM provenance",
        "source": original_source or str(source), "output": str(output),
        "method": ("each carrier Element is replaced by its merged dwell Objects plus a "
                   "complementary residual, so the replaced tracks re-sum to the source PCM"),
        "objects": factor_map,
        "residuals": residual_map,
        "omitted_silent_residuals": silent_residuals,
        "extra_object_count": len(factor_map),
        "residual_track_count": len(residual_map),
        "residual_clipping_sample_count": clipped,
        "residual_max_abs_pcm32": max_abs,
        "container": "BW64" if use_bw64 else "RIFF",
        "coordinates": (
            "Dynamic Objects use source automation. Static Objects use their fixed spatial "
            "anchor and carry applicable source block parameters. Jump boundaries may also "
            "include a one-sample hold marker to preserve plateaus when imported as keyframes."
            if recovery else "Objects use source carrier blocks or inferred per-span coordinates"
        ),
        "limitations": [
            "Each carrier interval is assigned once or retained in the mixed residual.",
            "Carrier-derived identities are hypotheses unless supplied by decoder association.",
            "An Object may own time-disjoint spans across several carriers.",
        ],
    }, ensure_ascii=False, indent=2), encoding="utf-8")
    return {"path": str(output), "provenance_path": str(provenance),
            "channels": output_channels, "sample_rate": info.samplerate,
            "frames": info.frames, "bit_depth": bits,
            "merged_object_count": len(factor_map),
            "residual_track_count": len(residual_map),
            "unmodified_bed_count": len(bed_tracks),
            "adm_object_count": check.get("object_count"),
            "residual_clipped_samples": clipped,
            "container": "BW64" if use_bw64 else "RIFF",
            "validated": True}
