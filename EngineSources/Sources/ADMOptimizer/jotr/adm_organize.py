"""Extract stationary audio within each original ADM Object."""
from __future__ import annotations

from bisect import bisect_right
from copy import deepcopy
import math
import os
import struct
import xml.etree.ElementTree as ET
from pathlib import Path

import numpy as np
import soundfile as sf

from .adm_rebuild import (_clone_candidate_adm, _id_map, _make_chna,
                          _prune_unreferenced_track_nodes, _serialize_adm_xml, _time_string)
from .bwf import read_wave_chunks, wave_chunks
from .io import adm_block_position, adm_time_seconds, read_embedded_adm
from .validation import validate_adm_bwf

STATIC_POSITION_TOLERANCE = 0.04
MINIMUM_SHORT_OCCURRENCES = 3
MINIMUM_SWITCH_HOLD_SECONDS = 0.12
MINIMUM_SWITCH_DISTANCE = 0.15
MAXIMUM_SWITCH_RAMP_SECONDS = 0.01
VELOCITY_CHANGE_TOLERANCE = 0.35
ORGANIZATION_OBJECT_LIMIT = 108
ATMOS_PCM_CHANNEL_LIMIT = 128
# Dolby/JOC carriers often leave a very low noise floor on otherwise empty
# Object channels. Treat that floor as silence while keeping normal quiet stems.
SILENT_TRACK_PEAK_DBFS = -72.0
SILENT_TRACK_ACTIVE_RATIO = 1e-4


def _local(node):
    return node.tag.split("}")[-1]


def _renumber_track_uids(root, records):
    """Assign profile UIDs in axml definition order and update all references."""
    old_uids = {record["audio_track_uid"] for record in records}
    uid_map = {}
    for node in root.iter():
        if _local(node) == "audioTrackUID" and node.get("UID") in old_uids:
            uid_map[node.get("UID")] = f"ATU_{len(uid_map) + 1:08X}"
    for node in root.iter():
        if _local(node) == "audioTrackUID" and node.get("UID") in uid_map:
            node.set("UID", uid_map[node.get("UID")])
        elif _local(node) == "audioTrackUIDRef" and (node.text or "").strip() in uid_map:
            node.text = uid_map[node.text.strip()]
    for record in records:
        record["audio_track_uid"] = uid_map[record["audio_track_uid"]]


def _link_object_to_source_content(root, source_object_id, new_object_id):
    for content in root.iter():
        if _local(content) != "audioContent":
            continue
        references = [child for child in content if _local(child) == "audioObjectIDRef"]
        if references and not any((child.text or "").strip() == source_object_id
                                  for child in references) and not any(
                _local(child) == "audioObject" and child.get("audioObjectID") == source_object_id
                for child in content):
            continue
        namespace = content.tag[:content.tag.rfind("}") + 1] if "}" in content.tag else ""
        reference = ET.SubElement(content, f"{namespace}audioObjectIDRef")
        reference.text = new_object_id


def _bed_position_names(root, bed_tracks, tolerance):
    """Index 7.1.6 bed positions with canonical Bed_* names."""
    channels = {node.get("audioChannelFormatID"): node for node in root.iter()
                if _local(node) == "audioChannelFormat"}
    positions = []
    for track in bed_tracks:
        channel = channels.get(track.get("audio_channel_format_id"))
        if channel is None:
            continue
        if channel.get("typeDefinition") not in (None, "DirectSpeakers"):
            continue
        for block in channel:
            if _local(block) != "audioBlockFormat":
                continue
            position = adm_block_position(block)
            if position is not None:
                position = np.asarray(position, dtype=float)
                name = _canonical_bed_name(position)
                if name:
                    positions.append((position, name))
                break
    return positions


def _canonical_bed_name(position):
    x, y, z = map(float, position)
    if z < -0.45:
        return "Bed_LFE"
    top = z > 0.45
    if top:
        if y > 0.45:
            return "Bed_Ltf" if x < 0 else "Bed_Rtf"
        if y < -0.45:
            return "Bed_Ltr" if x < 0 else "Bed_Rtr"
        return "Bed_Ltm" if x < 0 else "Bed_Rtm"
    if abs(x) < 0.35 and y > 0.45:
        return "Bed_C"
    if y > 0.45:
        return "Bed_L" if x < 0 else "Bed_R"
    if y < -0.45:
        return "Bed_Lrs" if x < 0 else "Bed_Rrs"
    return "Bed_Ls" if x < 0 else "Bed_Rs"


def _matching_bed_name(position, bed_positions, tolerance):
    def normalized(value):
        norm = float(np.linalg.norm(value))
        return value / norm if norm > 1e-9 else value
    target = normalized(position)
    matches = [(float(np.linalg.norm(target - normalized(bed_position))), name)
               for bed_position, name in bed_positions
               if np.linalg.norm(target - normalized(bed_position)) <= max(tolerance, 0.18)]
    return min(matches)[1] if matches else None


BED_ORDER = ("Bed_L", "Bed_R", "Bed_C", "Bed_LFE", "Bed_Ls", "Bed_Rs",
             "Bed_Lrs", "Bed_Rrs", "Bed_Ltf", "Bed_Rtf", "Bed_Ltm", "Bed_Rtm",
             "Bed_Ltr", "Bed_Rtr")


def _merge_intervals(intervals, *, gap_tolerance=1e-7):
    merged = []
    for start, end in sorted(intervals):
        if not (np.isfinite(start) and np.isfinite(end) and start < end):
            continue
        if merged and start <= merged[-1][1] + gap_tolerance:
            merged[-1] = (merged[-1][0], max(merged[-1][1], end))
        else:
            merged.append((start, end))
    return merged


def _track_position_spans(track, channel, programme_end, sample_rate, minimum_seconds,
                          fragment_seconds=None, include_fragments=False):
    """Return proven holds, excluding ramps between successive block targets.

    A target coordinate is not a position held throughout its block. With the
    default interpolation the entire changed block is a ramp; jumpPosition can
    shorten that ramp. A tiny tail on each interpolated update is insufficient
    evidence for recurrent stationary notes. On a moving track, only a
    continuous hold of at least minimum_seconds can be extracted.
    """
    blocks = [node for node in channel if _local(node) == "audioBlockFormat"]
    object_start = float(track.get("object_start_seconds", 0.0))
    parsed = []
    previous_position = None
    position_changed = False
    only_abrupt_switches = True
    previous_update = None
    previous_velocity = None
    smooth_steps = 0
    known_position = False
    for index, block in enumerate(blocks):
        start = object_start + adm_time_seconds(block.get("rtime", "00:00:00"))
        next_start = (object_start + adm_time_seconds(blocks[index + 1].get("rtime", "00:00:00"))
                      if index + 1 < len(blocks) else programme_end)
        end = min(next_start, programme_end)
        block_duration = (adm_time_seconds(block.get("duration")) if block.get("duration")
                          else max(0., next_start - start))
        end = min(end, start + block_duration)
        position = adm_block_position(block)
        position = np.asarray(position, dtype=float) if position is not None else None
        changed = (index > 0 and (position is None or previous_position is None
                   or not np.array_equal(position, previous_position)))
        if position is not None:
            known_position = True
        position_changed |= changed
        interpolation = block_duration
        jump = next((node for node in block if _local(node) == "jumpPosition"), None)
        if jump is not None and (jump.text or "").strip() == "1":
            raw = jump.get("interpolationLength", "0")
            try:
                interpolation = adm_time_seconds(raw) if ":" in raw else float(raw)
                # The bundled Dolby JOC writer uses this historical sample count.
                if raw.strip() == "250" and interpolation > block_duration:
                    interpolation = 250 / sample_rate
                if not np.isfinite(interpolation) or interpolation < 0:
                    interpolation = block_duration
            except (ValueError, TypeError):
                interpolation = block_duration
        if changed:
            only_abrupt_switches &= (position is not None and previous_position is not None
                                     and interpolation <= MAXIMUM_SWITCH_RAMP_SECONDS
                                     and np.linalg.norm(position - previous_position) >= MINIMUM_SWITCH_DISTANCE)
            if only_abrupt_switches and previous_update is not None and start > previous_update:
                velocity = (position - previous_position) / (start - previous_update)
                if (previous_velocity is not None and np.linalg.norm(velocity - previous_velocity)
                        <= VELOCITY_CHANGE_TOLERANCE * np.linalg.norm(previous_velocity)):
                    smooth_steps += 1
                    if smooth_steps >= 2:
                        only_abrupt_switches = False
                else:
                    smooth_steps = 0
                previous_velocity = velocity
            previous_update = start
        if position is not None and 0 <= start < end:
            hold_start = start + interpolation if changed else start
            if hold_start < end:
                confirmed = not changed or interpolation <= MAXIMUM_SWITCH_RAMP_SECONDS
                parsed.append((hold_start, end, position, confirmed))
        previous_position = position

    spans = []
    for start, end, position, confirmed in parsed:
        if (spans and start <= spans[-1][1] + 1e-7
                and np.array_equal(position, spans[-1][2])):
            previous = spans[-1]
            spans[-1] = (previous[0], max(previous[1], end), previous[2], previous[3] or confirmed)
        else:
            spans.append((start, end, position, confirmed))
    # Require sustained plateaus on both sides of switches. Rapidly sampled
    # motion can also use jumpPosition with zero interpolation. Medium-length
    # motion fragments may be retained for a later same-position attachment.
    switched_statics = (position_changed and only_abrupt_switches and len(spans) >= 2
                        and all(end - start >= MINIMUM_SWITCH_HOLD_SECONDS - 1e-7
                                for start, end, _, _ in spans))
    has_motion = position_changed and not switched_statics
    # Moving objects are deliberately kept out of the formal position groups
    # unless they hold a coordinate for the full dwell threshold.  Their
    # shorter visits remain available through ``include_fragments`` and can be
    # attached to an existing same-position group later.  Treating every
    # one-second visit as a group seed is what caused the real ADM to expand to
    # more than one hundred output objects.
    retained = [(start, end, position) for start, end, position, confirmed in spans
                if (end - start >= minimum_seconds
                    or (confirmed and not has_motion))]
    if include_fragments:
        return retained, has_motion, known_position, [
            (start, end, position) for start, end, position, _ in spans]
    return retained, has_motion, known_position


def _normalize_block_timing(root, sample_rate):
    """Correct sub-sample overlaps and bound declared ramps to their blocks."""
    count = 0
    for channel in root.iter():
        if _local(channel) != "audioChannelFormat":
            continue
        blocks = [block for block in channel if _local(block) == "audioBlockFormat"]
        for index, block in enumerate(blocks):
            if not block.get("duration"):
                continue
            duration = adm_time_seconds(block.get("duration"))
            if index + 1 < len(blocks):
                start = adm_time_seconds(block.get("rtime", "00:00:00"))
                next_start = adm_time_seconds(blocks[index + 1].get("rtime", "00:00:00"))
                interval = next_start - start
                # Some writers round rtime and duration independently.
                if interval > 0 and 1e-7 < duration - interval <= 1 / sample_rate + 1e-9:
                    duration = interval
                    block.set("duration", _time_string(duration))
            for jump in block:
                raw = jump.get("interpolationLength")
                if _local(jump) != "jumpPosition" or raw is None:
                    continue
                length = float(raw)
                if (jump.text or "").strip() == "1" and raw.strip() == "250" and duration < 250:
                    length = 250 / sample_rate
                    count += 1
                elif length <= duration + 1e-7:
                    continue
                jump.set("interpolationLength", f"{min(duration, length):.9f}")
    return count


def _audible_position_spans(source, track_spans, rate, progress=None):
    """Trim digital silence and discard metadata-only visits in one PCM pass."""
    ranges = {index: [(*_sample_ranges([(start, end)], rate)[0], position)
                      for start, end, position in spans]
              for index, spans in track_spans.items()}
    ends = {index: [end for _, end, _ in spans] for index, spans in ranges.items()}
    audible = {index: {} for index in ranges}
    with sf.SoundFile(source) as pcm:
        while pcm.tell() < pcm.frames:
            start = pcm.tell()
            samples = pcm.read(65536, dtype="int32", always_2d=True)
            if not len(samples):
                raise ValueError("Unexpected end of source PCM")
            stop = start + len(samples)
            if progress:
                progress(f"scan {stop} {pcm.frames}")
            for index, spans in ranges.items():
                for i in range(bisect_right(ends[index], start), len(spans)):
                    lo, hi, _ = spans[i]
                    if lo >= stop:
                        break
                    onset = max(lo, start)
                    values = samples[onset - start:min(hi, stop) - start, index]
                    active = np.flatnonzero(values)
                    if active.size:
                        boundaries = np.flatnonzero(np.diff(active) > max(1, round(rate * 0.02))) + 1
                        runs = np.split(active, boundaries)
                        intervals = audible[index].setdefault(i, [])
                        intervals.extend((onset + int(run[0]), onset + int(run[-1]) + 1) for run in runs)
    return {index: [(lo / rate, hi / rate, ranges[index][i][2])
                    for i, intervals in spans.items()
                    for lo, hi in _merge_intervals(intervals, gap_tolerance=round(rate * 0.02))]
            for index, spans in audible.items()}



def _position_groups(track_spans, tolerance, minimum_seconds, minimum_occurrences=MINIMUM_SHORT_OCCURRENCES,
                     short_fragment_seconds=1.0):
    candidates = [(index, start, end, np.asarray(position))
                  for index, spans in track_spans.items()
                  for start, end, position in spans]
    if not candidates:
        return []
    positions = np.stack([row[3] for row in candidates])
    # Seed with observed long dwells before using any recurrent short positions.
    seed_priority = {}
    for _, start, end, position in candidates:
        duration = end - start
        if duration > 0:
            key = tuple(position)
            seed_priority[key] = max(seed_priority.get(key, (False, 0.0)),
                                     (duration >= minimum_seconds, duration))
    if not seed_priority:
        return []
    anchors = []
    # Use an observed coordinate so continuous drift cannot move a group anchor.
    for key in sorted(seed_priority, key=lambda key: (
            not seed_priority[key][0], -seed_priority[key][1], key)):
        if not anchors or np.min(np.linalg.norm(np.asarray(anchors) - key, axis=1)) > tolerance:
            anchors.append(key)
    anchors = np.asarray(anchors)
    nearby = [np.flatnonzero(np.linalg.norm(anchors - pos, axis=1) <= tolerance + 1e-9)
              for pos in positions]

    def counts(rows):
        long_count = sum(end - start >= minimum_seconds for _, start, end, _ in rows)
        # Overlapping carriers describe one visit, even when they trade off.
        short_count = sum(end - start < short_fragment_seconds for start, end in
                          _merge_intervals((start, end) for _, start, end, _ in rows))
        return long_count, short_count

    neighborhood = [[] for _ in anchors]
    for row, indices in zip(candidates, nearby, strict=True):
        for index in indices:
            neighborhood[index].append(row)
    evidence = [counts(rows) for rows in neighborhood]
    qualified = {i for i, (long_count, short_count) in enumerate(evidence)
                 if neighborhood[i]}
    while qualified:
        assigned = {i: [] for i in qualified}
        for row, indices in zip(candidates, nearby, strict=True):
            owners = [i for i in indices if i in qualified]
            if owners:
                owner = min(owners, key=lambda i: (
                    np.linalg.norm(row[3] - anchors[i]), not evidence[i][0], i))
                assigned[owner].append(row)
        retained = {i: counts(rows) for i, rows in assigned.items()}
        expired = {i for i, (long_count, short_count) in retained.items()
                   if not assigned[i]}
        if not expired:
            break
        qualified -= expired

    groups = []
    for i in sorted(qualified):
        by_track = {}
        for index, start, end, _ in assigned[i]:
            by_track.setdefault(index, []).append((start, end))
        coverage = _merge_intervals(span for spans in by_track.values() for span in spans)
        groups.append({"anchor": anchors[i],
                       "by_track": {index: _merge_intervals(spans)
                                    for index, spans in by_track.items()},
                       "coverage_seconds": sum(end - start for start, end in coverage),
                       "long_dwell_count": retained[i][0],
                       "short_occurrence_count": retained[i][1]})
    return groups


def _group_intervals(group):
    return _merge_intervals(span for spans in group["by_track"].values() for span in spans)


def _intervals_overlap(left, right):
    """Return whether two groups are audible at the same time."""
    left_index = right_index = 0
    while left_index < len(left) and right_index < len(right):
        left_start, left_end = left[left_index]
        right_start, right_end = right[right_index]
        if left_start < right_end - 1e-9 and right_start < left_end - 1e-9:
            return True
        if left_end <= right_end:
            left_index += 1
        else:
            right_index += 1
    return False


def _merge_position_groups(left, right):
    """Combine two already-qualified groups at one position."""
    merged = dict(left)
    by_track = {index: list(spans) for index, spans in left["by_track"].items()}
    for index, spans in right["by_track"].items():
        by_track.setdefault(index, []).extend(spans)
    merged["by_track"] = {index: _merge_intervals(spans)
                           for index, spans in by_track.items()}
    coverage = _group_intervals(merged)
    merged["coverage_seconds"] = sum(end - start for start, end in coverage)
    merged["long_dwell_count"] = (left["long_dwell_count"] + right["long_dwell_count"])
    merged["short_occurrence_count"] = (left["short_occurrence_count"]
                                         + right["short_occurrence_count"])
    if right["coverage_seconds"] > left["coverage_seconds"]:
        merged["anchor"] = np.asarray(right["anchor"], dtype=float).copy()
    else:
        merged["anchor"] = np.asarray(left["anchor"], dtype=float).copy()
    return merged


def _merge_non_overlapping_position_groups(groups, tolerance):
    """Merge same-position visits from different source Objects when they do not overlap."""
    if len(groups) < 2:
        return groups

    ordered = sorted(groups, key=lambda group: (
        tuple(np.asarray(group["anchor"], dtype=float)),
        min((start for start, _ in _group_intervals(group)), default=float("inf"))))
    result = []
    for group in ordered:
        intervals = _group_intervals(group)
        candidates = []
        for index, existing in enumerate(result):
            distance = float(np.linalg.norm(np.asarray(existing["anchor"], dtype=float)
                                             - np.asarray(group["anchor"], dtype=float)))
            if distance <= tolerance + 1e-9 and not _intervals_overlap(
                    _group_intervals(existing), intervals):
                candidates.append((distance, -existing["coverage_seconds"], index))
        if candidates:
            _, _, index = min(candidates)
            result[index] = _merge_position_groups(result[index], group)
        else:
            result.append(group)
    return result


def _attach_unclassified_fragments(groups, fragment_spans, retained_spans, tolerance,
                                   maximum_seconds, source=None, sample_rate=None):
    """Attach short audible visits to an existing same-position group.

    A moving source can briefly visit a coordinate already represented by a
    static group. Those samples are useful residuals, but they must not create
    a new Object by themselves.
    """
    if not groups or not fragment_spans:
        return groups
    retained_by_track = {
        index: [(start, end) for start, end, _ in spans]
        for index, spans in retained_spans.items()
    }
    pcm = sf.SoundFile(str(source), "r") if source is not None else None
    try:
        for index, spans in fragment_spans.items():
            for start, end, position in spans:
                if end - start > maximum_seconds + 1e-9:
                    continue
                if any(start < retained_end - 1e-9 and retained_start < end - 1e-9
                       for retained_start, retained_end in retained_by_track.get(index, ())):
                    continue
                candidates = []
                for group_index, group in enumerate(groups):
                    distance = float(np.linalg.norm(np.asarray(group["anchor"], dtype=float)
                                                     - np.asarray(position, dtype=float)))
                    if distance > tolerance + 1e-9:
                        continue
                    overlaps = _intervals_overlap(_group_intervals(group), [(start, end)])
                    if overlaps and pcm is not None and sample_rate:
                        lo = max(0, math.floor(start * sample_rate))
                        hi = min(pcm.frames, math.ceil(end * sample_rate))
                        if lo < hi:
                            pcm.seek(lo)
                            samples = pcm.read(hi - lo, dtype="int32", always_2d=True)
                            source_indices = [track for track, intervals
                                              in group["by_track"].items()
                                              if any(a < end - 1e-9 and start < b - 1e-9
                                                     for a, b in intervals)]
                            group_peak = max(
                                (int(np.max(np.abs(samples[:, track])))
                                 for track in source_indices), default=0)
                            residual_peak = (int(np.max(np.abs(samples[:, index])))
                                             if len(samples) else 0)
                            overlaps = group_peak > max(1 << 20, residual_peak // 10)
                    if not overlaps:
                        candidates.append((distance, -group["coverage_seconds"], group_index))
                if candidates:
                    _, _, group_index = min(candidates)
                    group = groups[group_index]
                    by_track = {track: list(intervals)
                                for track, intervals in group["by_track"].items()}
                    by_track.setdefault(index, []).append((start, end))
                    group["by_track"] = {track: _merge_intervals(intervals)
                                         for track, intervals in by_track.items()}
                    group["coverage_seconds"] = sum(
                        finish - begin for begin, finish in _group_intervals(group))
                    group["short_occurrence_count"] += 1
    finally:
        if pcm is not None:
            pcm.close()
    return groups


def _waveform_envelopes(source, groups, sample_rate, bits, window_seconds=0.5):
    """Build low-rate RMS envelopes for sorting extracted position stems."""
    if not groups:
        return np.zeros((0, 0), dtype=np.float64)
    window_frames = max(1, round(sample_rate * window_seconds))
    frames = sf.info(source).frames
    envelope = np.zeros((len(groups), (frames + window_frames - 1) // window_frames),
                        dtype=np.float64)
    shift = 32 - bits
    with sf.SoundFile(str(source), "r") as audio:
        frame_offset = 0
        bin_index = 0
        while True:
            samples = audio.read(window_frames, dtype="int32", always_2d=True)
            if not len(samples):
                break
            wide = samples.astype(np.int64)
            for group_index, group in enumerate(groups):
                mixed = _render_channel(wide, group["_pcm_spec"], frame_offset)
                scaled = (mixed >> shift).astype(np.float64)
                envelope[group_index, bin_index] = np.sqrt(np.mean(scaled * scaled))
            frame_offset += len(samples)
            bin_index += 1
    return envelope


def _envelope_similarity(left, right):
    """Compare normalized activity and RMS shape, ignoring absolute level."""
    left_peak, right_peak = float(np.max(left)), float(np.max(right))
    if left_peak <= 0 or right_peak <= 0:
        return 0.0
    left_active = left > max(left_peak * 0.05, 8.0)
    right_active = right > max(right_peak * 0.05, 8.0)
    union = int(np.count_nonzero(left_active | right_active))
    if union == 0:
        return 0.0
    intersection = left_active & right_active
    activity = int(np.count_nonzero(intersection)) / union
    if np.count_nonzero(intersection) < 3:
        return activity
    a = np.log1p(left[intersection])
    b = np.log1p(right[intersection])
    a -= np.mean(a)
    b -= np.mean(b)
    norm = float(np.linalg.norm(a) * np.linalg.norm(b))
    shape = (float(np.dot(a, b) / norm) if norm > 1e-12
             else float(np.allclose(left[intersection] / left_peak,
                                    right[intersection] / right_peak)))
    return 0.65 * max(0.0, shape) + 0.35 * activity


def _order_position_groups(source, groups, sample_rate, bits, tolerance):
    """Place acoustically similar left/right position pairs next to each other."""
    if len(groups) < 2:
        return groups, []
    envelopes = _waveform_envelopes(source, groups, sample_rate, bits)
    position_limit = max(0.12, tolerance * 2.0)
    edges = []
    for left_index, left_group in enumerate(groups):
        left_position = left_group["anchor"]
        if left_position[0] >= -1e-6:
            continue
        for right_index in range(len(groups)):
            right_group = groups[right_index]
            right_position = right_group["anchor"]
            if right_position[0] <= 1e-6:
                continue
            mirrored = left_position.copy()
            mirrored[0] *= -1
            distance = float(np.linalg.norm(mirrored - right_position))
            if distance > position_limit:
                continue
            similarity = _envelope_similarity(envelopes[left_index],
                                              envelopes[right_index])
            if similarity >= 0.60:
                edges.append((similarity, distance, left_index, right_index))

    edges.sort(key=lambda item: (-item[0], item[1], item[2], item[3]))
    paired = {}
    for similarity, distance, left_index, right_index in edges:
        if left_index in paired or right_index in paired:
            continue
        paired[left_index] = (right_index, similarity, distance)
        paired[right_index] = (left_index, similarity, distance)

    entries = []
    consumed = set()
    for index, group in enumerate(groups):
        if index in consumed:
            continue
        if index in paired:
            mate, similarity, distance = paired[index]
            left_index, right_index = sorted(
                (index, mate), key=lambda item: float(groups[item]["anchor"][0]))
            left_group, right_group = groups[left_index], groups[right_index]
            left_group["waveform_pair_similarity"] = similarity
            left_group["mirrored_position_distance"] = distance
            left_group["paired_position"] = right_group["anchor"].tolist()
            left_group["pair_side"] = "left"
            right_group["waveform_pair_similarity"] = similarity
            right_group["mirrored_position_distance"] = distance
            right_group["paired_position"] = left_group["anchor"].tolist()
            right_group["pair_side"] = "right"
            position = (left_group["anchor"] + right_group["anchor"]) / 2.0
            entries.append(((0, -float(position[1]), -float(position[2]),
                             abs(float(position[0])), -similarity),
                            [left_group, right_group]))
            consumed.update((left_index, right_index))
        else:
            group["waveform_pair_similarity"] = None
            group["mirrored_position_distance"] = None
            group["paired_position"] = None
            group["pair_side"] = None
            position = group["anchor"]
            entries.append(((1, -float(position[1]), -float(position[2]),
                             abs(float(position[0])), float(position[0])), [group]))
            consumed.add(index)
    entries.sort(key=lambda item: item[0])
    envelope_by_group = {id(group): envelope for group, envelope in zip(groups, envelopes)}
    remaining = entries[1:]
    units = [entries[0]]
    while remaining:
        def affinity(entry):
            return max(
                _envelope_similarity(envelope_by_group[id(a)], envelope_by_group[id(b)])
                * max(0.0, 1.0 - np.linalg.norm(a["anchor"] - b["anchor"]) / 0.40)
                for a in units[-1][1] for b in entry[1]
            )

        best = max(range(len(remaining)), key=lambda i: affinity(remaining[i]))
        units.append(remaining.pop(best))
    ordered = [group for _, entry_groups in units for group in entry_groups]
    pair_report = []
    for group in ordered:
        if group.get("pair_side") == "left":
            pair_report.append({"left_position": group["anchor"].tolist(),
                                "right_position": group["paired_position"],
                                "waveform_similarity": group["waveform_pair_similarity"],
                                "mirrored_position_distance": group["mirrored_position_distance"]})
    return ordered, pair_report


def _sample_ranges(intervals, rate):
    # Round inwards: a fractional boundary must never move a ramp sample.
    return [(max(0, math.ceil(start * rate - 1e-6)), max(0, math.floor(end * rate + 1e-6)))
            for start, end in intervals]


def _render_channel(wide, spec, frame_start):
    frames = wide.shape[0]
    rendered = np.zeros(frames, dtype=np.int64)
    for source_index, ranges in spec["sources"]:
        values = wide[:, source_index]
        if ranges is None:
            rendered += values
            for start, end in spec.get("mute", ()):
                lo, hi = max(start, frame_start), min(end, frame_start + frames)
                if lo < hi:
                    rendered[lo - frame_start:hi - frame_start] -= values[lo - frame_start:hi - frame_start]
        else:
            for start, end in ranges:
                lo, hi = max(start, frame_start), min(end, frame_start + frames)
                if lo < hi:
                    rendered[lo - frame_start:hi - frame_start] += values[lo - frame_start:hi - frame_start]
    return rendered


def _write_pcm(source, destination, channel_specs, fmt, progress=None):
    _, _, rate, _, _, bits = struct.unpack_from("<HHIIHH", fmt)
    out_channels = len(channel_specs)
    new_fmt = bytearray(fmt)
    struct.pack_into("<HIIH", new_fmt, 2, out_channels, rate, rate * out_channels * (bits // 8),
                     out_channels * (bits // 8))
    scale_limit = (1 << (bits - 1)) - 1
    scale_limit <<= 32 - bits
    peaks = [0] * out_channels
    frame_offset = 0
    with sf.SoundFile(str(source), "r") as audio:
        while True:
            samples = audio.read(65536, dtype="int32", always_2d=True)
            if not len(samples):
                break
            wide = samples.astype(np.int64)
            for index, spec in enumerate(channel_specs):
                mixed = _render_channel(wide, spec, frame_offset)
                peaks[index] = max(peaks[index], int(np.max(np.abs(mixed))))
            frame_offset += len(samples)
            if progress:
                progress(f"levels {frame_offset} {audio.frames}")
    gains = [min(1., scale_limit / peak) if peak else 1. for peak in peaks]
    frame_offset = 0
    with sf.SoundFile(str(source), "r") as audio:
        destination.write(b"data\0\0\0\0")
        data_size_offset = destination.tell() - 4
        data_start = destination.tell()
        while True:
            samples = audio.read(65536, dtype="int32", always_2d=True)
            if not len(samples):
                break
            wide = samples.astype(np.int64)
            columns = []
            for index, spec in enumerate(channel_specs):
                mixed = _render_channel(wide, spec, frame_offset)
                if gains[index] < 1.:
                    mixed = np.rint(mixed * gains[index]).astype(np.int64)
                columns.append(mixed.astype(np.int32))
            interleaved = np.column_stack(columns).reshape(-1)
            if bits == 16:
                destination.write((interleaved >> 16).astype("<i2", copy=False).tobytes())
            elif bits == 24:
                packed_values = (interleaved >> 8).astype(np.int32) & 0xFFFFFF
                packed = np.empty((packed_values.size, 3), dtype=np.uint8)
                packed[:, 0] = packed_values & 0xFF
                packed[:, 1] = (packed_values >> 8) & 0xFF
                packed[:, 2] = (packed_values >> 16) & 0xFF
                destination.write(packed.tobytes())
            else:
                destination.write(interleaved.astype("<i4", copy=False).tobytes())
            frame_offset += len(samples)
            if progress:
                progress(f"pcm {frame_offset} {audio.frames}")
        data_end = destination.tell()
        actual_data = data_end - data_start
        destination.seek(data_size_offset)
        destination.write(struct.pack("<I", actual_data if actual_data < 0xFFFFFFFF else 0xFFFFFFFF))
        destination.seek(data_end)
        return bytes(new_fmt), actual_data, gains


def _write_wave(source, output, axml, chna, groups, progress=None):
    container, entries = wave_chunks(source)
    raw = read_wave_chunks(source, {b"fmt "})[b"fmt "]
    if len(raw) < 16 or struct.unpack_from("<H", raw, 0)[0] not in (1, 0xFFFE):
        raise ValueError("Only integer PCM ADM BWF is supported")
    _, _, sample_rate, _, _, bits = struct.unpack_from("<HHIIHH", raw)
    if bits not in (16, 24, 32):
        raise ValueError("Only 16, 24, or 32 bit PCM is supported")
    info = sf.info(source)
    output_data_size = info.frames * len(groups) * (bits // 8)
    payload_sizes = {b"axml": len(axml), b"chna": len(chna),
                     b"fmt ": len(raw), b"data": output_data_size}
    estimated_size = 12 + sum(
        8 + payload_sizes.get(entry["id"], entry["size"])
        + (payload_sizes.get(entry["id"], entry["size"]) & 1)
        for entry in entries if entry["id"] != b"ds64")
    large_container = (estimated_size - 8 >= 0xFFFFFFFF
                       or output_data_size >= 0xFFFFFFFF)
    output_container = (container if container in (b"RF64", b"BW64") else b"RF64") if large_container else b"RIFF"
    with source.open("rb") as src, output.open("w+b") as dst:
        dst.write(output_container + (b"\xff\xff\xff\xff" if large_container else bytes(4)) + b"WAVE")
        ds64_pos = None
        if large_container:
            ds64_pos = dst.tell()
            dst.write(b"ds64" + struct.pack("<I", 28) + bytes(28))
        output_fmt = None
        output_data_size = 0
        output_data_size_field = None
        for entry in entries:
            tag = entry["id"]
            if tag == b"ds64":
                continue
            if tag == b"data":
                output_data_size_field = dst.tell() + 4
                _, output_data_size, gains = _write_pcm(source, dst, groups, raw, progress)
                if output_data_size & 1:
                    dst.write(b"\0")
                continue
            payload = {b"axml": axml, b"chna": chna, b"fmt ": output_fmt}.get(tag)
            if tag in (b"axml", b"chna"):
                payload = {b"axml": axml, b"chna": chna}[tag]
            if tag == b"fmt ":
                payload = bytearray(raw)
                struct.pack_into("<HIIH", payload, 2, len(groups), sample_rate,
                                 sample_rate * len(groups) * (bits // 8),
                                 len(groups) * (bits // 8))
                payload = bytes(payload)
            if payload is None:
                src.seek(entry["offset"])
                payload = src.read(entry["size"])
            dst.write(tag + struct.pack("<I", len(payload)))
            dst.write(payload)
            if len(payload) & 1:
                dst.write(b"\0")
        final_size = dst.tell()
        if large_container:
            sample_count = output_data_size // (len(groups) * (bits // 8))
            ds64 = struct.pack("<QQQI", final_size - 8, output_data_size, sample_count, 0)
            dst.seek(ds64_pos)
            dst.write(b"ds64" + struct.pack("<I", len(ds64)) + ds64)
            if output_data_size_field is not None:
                dst.seek(output_data_size_field)
                dst.write(b"\xff\xff\xff\xff")
        else:
            if final_size - 8 >= 0xFFFFFFFF or output_data_size >= 0xFFFFFFFF:
                raise ValueError("Output exceeds RIFF limits; source must be BW64")
            dst.seek(4)
            dst.write(struct.pack("<I", final_size - 8))
    return gains


def _compact_residual_objects(source, root, tracks, specs, object_indices, rate):
    """Reuse residual channels with disjoint audible automation blocks."""
    channels = {node.get("audioChannelFormatID"): node for node in root.iter()
                if _local(node) == "audioChannelFormat"}
    objects = {node.get("audioObjectID"): node for node in root.iter()
               if _local(node) == "audioObject"}
    duration = sf.info(source).frames / rate
    candidates = {}
    with sf.SoundFile(source) as pcm:
        offset = 0
        while True:
            samples = pcm.read(65536, dtype="int32", always_2d=True)
            if not len(samples):
                break
            wide = samples.astype(np.int64)
            for index in object_indices:
                active = np.flatnonzero(_render_channel(wide, specs[index], offset))
                if active.size:
                    splits = np.flatnonzero(np.diff(active) > 1) + 1
                    candidates.setdefault(index, []).extend(
                        ((offset + int(run[0])) / rate, (offset + int(run[-1]) + 1) / rate)
                        for run in np.split(active, splits))
            offset += len(samples)
    lanes = []
    removed = set()
    for index in sorted(candidates):
        track = tracks[index]
        channel = channels.get(track.get("audio_channel_format_id"))
        if channel is None or track.get("object_start_seconds", 0):
            continue
        blocks = [block for block in channel if _local(block) == "audioBlockFormat"]
        # Residual compaction only supports one constant metadata block.
        # Moving Objects depend on their complete predecessor/interpolation
        # history, including updates during PCM silence. Keep that history intact.
        if len(blocks) != 1:
            continue
        selected = []
        for serial, block in enumerate(blocks):
            start = adm_time_seconds(block.get("rtime", "00:00:00"))
            end = (adm_time_seconds(blocks[serial + 1].get("rtime", "00:00:00"))
                   if serial + 1 < len(blocks) else duration)
            if block.get("duration"):
                end = min(end, start + adm_time_seconds(block.get("duration")))
            if any(start < b and a < end for a, b in candidates[index]):
                if len(blocks) == 1:
                    for a, b in candidates[index]:
                        clipped = deepcopy(block)
                        clipped.set("rtime", _time_string(a))
                        clipped.set("duration", _time_string(b - a))
                        selected.append((a, b, clipped))
                    continue
                # Keep complete ramps and their predecessor target.
                if serial:
                    previous = blocks[serial - 1]
                    previous_start = adm_time_seconds(previous.get("rtime", "00:00:00"))
                    previous_end = start
                    if previous.get("duration"):
                        previous_end = min(previous_end, previous_start + adm_time_seconds(previous.get("duration")))
                    selected.append((previous_start, previous_end, previous))
                selected.append((start, end, block))
        # A block can be selected both for audible samples and as the next
        # block's predecessor. Use one bounded interval per original block.
        unique_blocks = {}
        for start, end, block in selected:
            key = (start, id(block))
            if key in unique_blocks:
                end = min(end, unique_blocks[key][1])
            unique_blocks[key] = (start, end, block)
        selected = sorted(unique_blocks.values(), key=lambda row: row[0])
        if any(a[1] > b[0] + 1e-7 for a, b in zip(selected, selected[1:])):
            continue
        intervals = _merge_intervals((a, b) for a, b, _ in selected)
        position = adm_block_position(blocks[0]) if blocks else None
        lane = next((lane for lane in lanes
                     if position is not None and lane["position"] is not None
                     and np.linalg.norm(np.asarray(position) - np.asarray(lane["position"])) <= STATIC_POSITION_TOLERANCE
                     and not _intervals_overlap(lane["intervals"], intervals)), None)
        if not intervals:
            continue
        if lane is None:
            lanes.append({"index": index, "intervals": intervals, "blocks": selected, "position": position})
            continue
        destination = lane["index"]
        specs[destination]["sources"] += [
            (source_index, _sample_ranges(candidates[index], rate))
            for source_index, _ in specs[index]["sources"]]
        lane["intervals"] = _merge_intervals(lane["intervals"] + intervals)
        lane["blocks"].extend(selected)
        lane["changed"] = True
        removed.add(index)
    for lane in lanes:
        if not lane.get("changed"):
            continue
        channel = channels[tracks[lane["index"]]["audio_channel_format_id"]]
        for block in list(channel):
            if _local(block) == "audioBlockFormat":
                channel.remove(block)
        seen = set()
        for start, end, block in sorted(lane["blocks"], key=lambda row: row[0]):
            if (start, end) in seen:
                continue
            seen.add((start, end))
            copied = deepcopy(block)
            copied.set("rtime", _time_string(start))
            copied.set("duration", _time_string(end - start))
            copied.set("audioBlockFormatID", "AB_" + channel.get("audioChannelFormatID")[3:] + f"_{len(seen):08X}")
            channel.append(copied)
    for index in removed:
        obj = objects.get(tracks[index]["original_adm_object_id"])
        if obj is not None:
            for child in list(obj):
                if _local(child) == "audioTrackUIDRef" and child.text == tracks[index]["audio_track_uid"]:
                    obj.remove(child)
    retained = [dict(track, track_index=serial + 1) for serial, (index, track)
                in enumerate((row for row in enumerate(tracks) if row[0] not in removed))]
    return retained, [spec for index, spec in enumerate(specs) if index not in removed]


def remove_silent_object_tracks(path):
    """Remove silent Object channels while preserving every Bed channel."""
    path = Path(path)
    metadata = read_embedded_adm(path)
    object_tracks = sorted(metadata.get("element_tracks", []),
                           key=lambda track: int(track["track_index"]))
    bed_tracks = sorted(metadata.get("bed_tracks", []),
                        key=lambda track: int(track["track_index"]))
    tracks = sorted(object_tracks + bed_tracks,
                    key=lambda track: int(track["track_index"]))
    info = sf.info(path)
    mapped = {int(track["track_index"]) - 1: track for track in tracks}
    if (not tracks or len(mapped) != len(tracks)
            or any(index < 0 or index >= info.channels for index in mapped)
            or len(mapped) != info.channels):
        return []
    peak_threshold = (1 << 31) * 10 ** (SILENT_TRACK_PEAK_DBFS / 20.0)
    object_indices = {int(track["track_index"]) - 1 for track in object_tracks}
    active_objects = set()
    active_frames = {index: 0 for index in object_indices}
    total_frames = 0
    with sf.SoundFile(path) as pcm:
        while pcm.tell() < pcm.frames:
            samples = pcm.read(65536, dtype="int32", always_2d=True)
            if not len(samples):
                break
            total_frames += len(samples)
            for index in object_indices - active_objects:
                # Cast before abs so INT32_MIN cannot wrap around.
                magnitude = np.abs(samples[:, index].astype(np.float64))
                active_frames[index] += int(np.count_nonzero(magnitude >= peak_threshold))
                if active_frames[index] >= max(64, int(total_frames * SILENT_TRACK_ACTIVE_RATIO)):
                    active_objects.add(index)
    removed = [track for index, track in mapped.items()
               if index in object_indices and index not in active_objects]
    if not removed:
        return []
    retained_indices = sorted(set(mapped) - {int(track["track_index"]) - 1 for track in removed})
    if not retained_indices:
        raise ValueError("所有 ADM 音轨都没有音频，无法生成至少包含一条音轨的 ADM BWF。")
    retained = [dict(mapped[index], track_index=output_index + 1)
                for output_index, index in enumerate(retained_indices)]
    root = ET.fromstring(read_wave_chunks(path, {b"axml"})[b"axml"])
    _prune_unreferenced_track_nodes(root, retained)
    _renumber_track_uids(root, retained)
    specs = [{"sources": [(index, None)], "mute": ()} for index in retained_indices]
    temporary = path.with_name(f".{path.name}.{os.getpid()}.silent.tmp")
    try:
        _write_wave(path, temporary, _serialize_adm_xml(root), _make_chna(retained), specs)
        validation = validate_adm_bwf(temporary)
        if not validation["valid"]:
            raise ValueError(f"ADM failed validation after removing silent tracks: {validation['errors']}")
        os.replace(temporary, path)
    finally:
        temporary.unlink(missing_ok=True)
    return [track["original_adm_object_id"] for track in removed]


def organize_static_objects(source, output, *, tolerance=STATIC_POSITION_TOLERANCE,
                            minimum_seconds=2.0, minimum_occurrences=MINIMUM_SHORT_OCCURRENCES,
                            short_fragment_seconds=1.0, progress=None):
    """Move audio dwelling at one XYZ position to a new Object, preserving source tracks."""
    source, output = Path(source), Path(output)
    progress = progress or (lambda stage: None)
    progress("read")
    if source.resolve() == output.resolve():
        raise ValueError("Output must differ from source")
    if not np.isfinite(tolerance) or tolerance < 0:
        raise ValueError("Position tolerance must be finite and non-negative")
    if not np.isfinite(minimum_seconds) or minimum_seconds <= 0:
        raise ValueError("Minimum dwell duration must be finite and positive")
    if (not isinstance(minimum_occurrences, int) or isinstance(minimum_occurrences, bool)
            or minimum_occurrences < 1):
        raise ValueError("Minimum short-fragment occurrence count must be a positive integer")
    if not np.isfinite(short_fragment_seconds) or short_fragment_seconds <= 0:
        raise ValueError("Short-fragment duration must be finite and positive")
    metadata = read_embedded_adm(source)
    if metadata.get("format") != "embedded_adm_bwf" or not metadata.get("element_tracks"):
        raise ValueError("Input must be an ADM BWF with mapped Object Elements")
    root = ET.fromstring(read_wave_chunks(source, {b"axml"})[b"axml"])
    programme_end = next((node.get("end") for node in root.iter()
                          if _local(node) == "audioProgramme" and node.get("end")), None)
    info = sf.info(source)
    sample_rate = info.samplerate
    original_channels = {node.get("audioChannelFormatID"): deepcopy(node)
                         for node in root.iter() if _local(node) == "audioChannelFormat"}
    normalized_interpolation_count = _normalize_block_timing(root, sample_rate)
    duration = info.frames / sample_rate
    programme_end_seconds = min(adm_time_seconds(programme_end), duration) if programme_end else duration
    programme_end = _time_string(programme_end_seconds)
    channels = {node.get("audioChannelFormatID"): node for node in root.iter()
                if _local(node) == "audioChannelFormat"}
    tracks = sorted(metadata["element_tracks"], key=lambda t: int(t["track_index"]))
    all_tracks = sorted(metadata["element_tracks"] + metadata["bed_tracks"],
                        key=lambda t: int(t["track_index"]))
    bed_positions = _bed_position_names(root, all_tracks, tolerance)
    input_objects = len({track["original_adm_object_id"] for track in tracks})
    budget = min(ORGANIZATION_OBJECT_LIMIT - input_objects, ATMOS_PCM_CHANNEL_LIMIT - len(all_tracks))
    if budget < 0:
        raise ValueError(f"源 ADM 已有 {input_objects} 个对象、{len(all_tracks)} 条音轨，超过整理上限（108 个对象、128 条音轨）。")
    track_spans, fragment_track_spans = {}, {}
    unknown, dynamic_ids = [], []
    for track in tracks:
        channel = channels.get(track["audio_channel_format_id"])
        if channel is None:
            unknown.append(track["original_adm_object_id"])
            continue
        spans, has_motion, known_position, all_spans = _track_position_spans(
            track, channel, programme_end_seconds, sample_rate, minimum_seconds,
            short_fragment_seconds, include_fragments=True)
        if has_motion:
            dynamic_ids.append(track["original_adm_object_id"])
        if spans:
            track_spans[int(track["track_index"]) - 1] = spans
        if all_spans:
            fragment_track_spans[int(track["track_index"]) - 1] = all_spans
        if not known_position:
            unknown.append(track["original_adm_object_id"])
    # Timing normalization is an analysis concern. Serialize original carrier
    # automation for every retained Object, regardless of its classification.
    # Extraction only changes PCM routing, never the residual's trajectory.
    for channel_id, original in original_channels.items():
        channel = channels[channel_id]
        channel[:] = [deepcopy(child) for child in original]
    progress("plan")
    audible_spans = _audible_position_spans(source, track_spans, sample_rate, progress) if budget and track_spans else {}
    audible_all_spans = (_audible_position_spans(source, fragment_track_spans, sample_rate, progress)
                         if budget and fragment_track_spans else {})
    source_track_by_index = {int(track["track_index"]) - 1: track for track in tracks}
    spans_by_object = {}
    for index, spans in audible_spans.items():
        object_id = source_track_by_index[index]["original_adm_object_id"]
        spans_by_object.setdefault(object_id, {})[index] = spans
    position_groups = []
    for object_spans in spans_by_object.values():
        position_groups.extend(_position_groups(object_spans, tolerance, minimum_seconds,
                                                minimum_occurrences, short_fragment_seconds))
    position_groups = _merge_non_overlapping_position_groups(position_groups, tolerance)
    fragment_by_track = {
        index: spans for index, spans in audible_all_spans.items()
    }
    # A visit shorter than the two-second dwell threshold may still be the
    # missing part of an existing object at the same coordinate.  Let those
    # visits attach to an established group, while never allowing them to seed
    # a new group on their own.
    _attach_unclassified_fragments(position_groups, fragment_by_track, audible_spans,
                                   tolerance, minimum_seconds, source, sample_rate)
    progress("merge")
    skipped_groups = max(0, len(position_groups) - budget)
    if skipped_groups:
        position_groups.sort(key=lambda group: (-group["coverage_seconds"], tuple(group["anchor"])))
        position_groups = position_groups[:budget]
    muted_by_track = {}
    for group in position_groups:
        sources = []
        coverage = []
        source_ids = set()
        for source_index, intervals in sorted(group["by_track"].items()):
            ranges = _sample_ranges(intervals, sample_rate)
            muted_by_track.setdefault(source_index, []).extend(ranges)
            sources.append((source_index, ranges))
            coverage.extend(intervals)
            source_ids.add(source_track_by_index[source_index]["original_adm_object_id"])
        coverage = _merge_intervals(coverage)
        group["_pcm_spec"] = {"sources": sources, "mute": ()}
        group["_report"] = {"position": group["anchor"].tolist(), "objects": sorted(source_ids),
                            "source_intervals": [
                                {"track_index": index + 1, "intervals": [list(span) for span in intervals]}
                                for index, intervals in sorted(group["by_track"].items())],
                            "coverage_seconds": group["coverage_seconds"],
                            "intervals": [list(span) for span in coverage],
                            "long_dwell_count": group["long_dwell_count"],
                            "short_occurrence_count": group["short_occurrence_count"]}

    bits = int(info.subtype.removeprefix("PCM_"))
    position_groups, paired_positions = _order_position_groups(
        source, position_groups, sample_rate, bits, tolerance)
    merged_specs = [group["_pcm_spec"] for group in position_groups]
    report_groups = []
    for group in position_groups:
        report = group["_report"]
        report.update({"pair_side": group.get("pair_side"),
                       "paired_position": group.get("paired_position"),
                       "waveform_pair_similarity": group.get("waveform_pair_similarity"),
                       "mirrored_position_distance": group.get("mirrored_position_distance")})
        report_groups.append(report)

    maps = {}
    parents = {}
    for key, tag, attribute in (
        ("object", "audioObject", "audioObjectID"),
        ("pack", "audioPackFormat", "audioPackFormatID"),
        ("channel", "audioChannelFormat", "audioChannelFormatID"),
        ("uid", "audioTrackUID", "UID"),
        ("track_format", "audioTrackFormat", "audioTrackFormatID"),
        ("stream_format", "audioStreamFormat", "audioStreamFormatID"),
    ):
        maps[key], node_parents = _id_map(root, tag, attribute)
        parents.update(node_parents)

    output_tracks = [dict(track) for track in all_tracks]
    channel_specs = []
    for track in all_tracks:
        source_index = int(track["track_index"]) - 1
        channel_specs.append({"sources": [(source_index, None)],
                              "mute": _merge_intervals(muted_by_track.get(source_index, []))})
    next_object_index = max(0x100A, *(int(identifier[3:], 16)
                                    for identifier in maps["object"])) + 1
    static_serial = 0
    matched_name_counts = {}
    for group, pcm_spec in zip(position_groups, merged_specs, strict=True):
        static_serial += 1
        source_track = source_track_by_index[pcm_spec["sources"][0][0]]
        # One full-length block keeps the anchor fixed through silent gaps.
        candidate = {"spatial_anchor": group["anchor"].tolist(),
                     "_programme_end": programme_end}
        cloned = _clone_candidate_adm(root, source_track, candidate,
                                      static_serial, maps, parents,
                                      first_object_index=next_object_index)
        next_object_index = int(cloned["object"][3:], 16) + 1
        group["_report"].update(adm_object_id=cloned["object"], track_index=len(output_tracks) + 1)
        _link_object_to_source_content(root, source_track["original_adm_object_id"],
                                       cloned["object"])
        cloned_object = maps["object"][cloned["object"]]
        cloned_object.set("start", "00:00:00.00000")
        cloned_object.set("duration", programme_end)
        matched_bed_name = _matching_bed_name(np.asarray(group["anchor"], dtype=float),
                                              bed_positions, tolerance)
        if matched_bed_name:
            count = matched_name_counts.get(matched_bed_name, 0) + 1
            matched_name_counts[matched_bed_name] = count
            if count > 1:
                matched_bed_name = f"{matched_bed_name}_{count}"
            for key, node_name in (("object", "audioObjectName"),
                                   ("pack", "audioPackFormatName"),
                                   ("channel", "audioChannelFormatName"),
                                   ("track_format", "audioTrackFormatName"),
                                   ("stream_format", "audioStreamFormatName")):
                maps[key][cloned[key]].set(node_name, matched_bed_name)
            group["_report"]["matched_bed_name"] = matched_bed_name
        else:
            static_name = f"Static_{static_serial}"
            for key, node_name in (("object", "audioObjectName"),
                                   ("pack", "audioPackFormatName"),
                                   ("channel", "audioChannelFormatName"),
                                   ("track_format", "audioTrackFormatName"),
                                   ("stream_format", "audioStreamFormatName")):
                maps[key][cloned[key]].set(node_name, static_name)
        output_track = dict(source_track)
        output_track.update({
            "original_adm_object_id": cloned["object"],
            "audio_pack_format_id": cloned["pack"],
            "audio_channel_format_id": cloned["channel"],
            "audio_track_uid": cloned["uid"],
            "audio_track_format_id": cloned["track_format"],
            "track_index": len(output_tracks) + 1,
        })
        output_tracks.append(output_track)
        channel_specs.append(pcm_spec)
    progress("write")
    output_tracks, channel_specs = _compact_residual_objects(
        source, root, output_tracks, channel_specs,
        {index for index, track in enumerate(all_tracks) if track in tracks}, sample_rate)
    # Catch any accidental rewrite before PCM output and silent-track cleanup.
    retained_channels = {track["audio_channel_format_id"] for track in output_tracks}
    for channel_id, original in original_channels.items():
        blocks = [node for node in original if _local(node) == "audioBlockFormat"]
        if channel_id in retained_channels and len(blocks) > 1:
            if ET.tostring(channels[channel_id]) != ET.tostring(original):
                raise ValueError(f"Original Object automation changed during output: {channel_id}")
    _prune_unreferenced_track_nodes(root, output_tracks)
    _renumber_track_uids(root, output_tracks)
    chna = _make_chna(output_tracks)
    output.parent.mkdir(parents=True, exist_ok=True)
    temporary = output.with_name(f".{output.name}.{os.getpid()}.tmp")
    try:
        gains = _write_wave(source, temporary, _serialize_adm_xml(root), chna, channel_specs, progress)
        progress("cleanup")
        removed_silent = remove_silent_object_tracks(temporary)
        retained_indexes = {
            track["original_adm_object_id"]: track["track_index"]
            for track in read_embedded_adm(temporary)["element_tracks"]
        }
        for group in report_groups:
            if group.get("adm_object_id") in retained_indexes:
                group["track_index"] = retained_indexes[group["adm_object_id"]]
        progress("validate")
        validation = validate_adm_bwf(temporary)
        if not validation["valid"]:
            raise ValueError(f"Merged ADM failed validation: {validation['errors']}")
        if validation["object_count"] > ORGANIZATION_OBJECT_LIMIT:
            raise ValueError("整理后的 ADM 超过 108 个对象。")
        os.replace(temporary, output)
        progress("validate")
    finally:
        temporary.unlink(missing_ok=True)
    return {"source": str(source), "output": str(output), "input_object_count": input_objects,
            "output_object_count": validation["object_count"], "merged_position_groups": report_groups,
            "dynamic_objects_preserved": dynamic_ids, "unclassified_objects": unknown,
            "extracted_position_count": len(position_groups),
            "removed_silent_object_ids": removed_silent,
            "skipped_position_count": skipped_groups,
            "minimum_dwell_seconds": minimum_seconds,
            "minimum_occurrences": minimum_occurrences,
            "short_fragment_seconds": short_fragment_seconds,
            "normalized_sample_interpolation_count": normalized_interpolation_count,
            "paired_positions": paired_positions,
            "group_linear_gains": gains, "validation": validation}
