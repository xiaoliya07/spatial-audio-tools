"""Evidence-driven Object recovery from decoded Element PCM and ADM metadata."""
from bisect import bisect_right
from collections import Counter, defaultdict
from dataclasses import dataclass, replace
from functools import lru_cache
from hashlib import sha256
import json
from pathlib import Path
import struct
from tempfile import TemporaryDirectory

import numpy as np
import soundfile as sf
from scipy.signal import correlate, correlation_lags

from .adm_rebuild import neutral_object_carriers, rebuild_adm_with_merged_replace
from .dwell_identity import dwell_fingerprints, programme_common_mode
from .io import coincident_fixed_tracks, read_embedded_adm
from .validation import validate_adm_bwf


COMPACT_OBJECT_LIMIT = 50
STATIC_MERGE_DIAMETER = .095
INTEGRATED_MIN_ISOLATED_SECONDS = 4.
# Nominal Object Bed locations on the ADM Cartesian room surface.
# LFE has no panning position.
OBJECT_BED_916 = np.array([(0., 1., 0.)] + [
    (x, y, z) for x in (-1., 1.) for y, z in (
        (1., 0.), (.57735, 0.), (0., 0.), (-1., 0.),
        (1., 1.), (0., 1.), (-1., 1.),
    )
])
OBJECT_BED_RADIUS = .20
OBJECT_BED_MERGE_RADIUS = .13
OBJECT_BED_MAX_GAP_SECONDS = 1.5
OBJECT_BED_BRACKET_SECONDS = 3.


@lru_cache(maxsize=8192)
def object_bed_location(position):
    distances = np.linalg.norm(OBJECT_BED_916 - position, axis=1)
    nearest = int(distances.argmin())
    return nearest, float(distances[nearest])


@lru_cache(maxsize=16384)
def shared_object_bed_position(position, anchor):
    """Allow more displacement close to a common layout point."""
    location, distance = object_bed_location(position)
    anchor_location, anchor_distance = object_bed_location(anchor)
    strength = 1. - max(distance, anchor_distance) / OBJECT_BED_RADIUS
    radius = OBJECT_BED_MERGE_RADIUS + .07 * strength
    return (location == anchor_location and strength >= 0
            and position[0] * anchor[0] >= -1e-12
            and np.linalg.norm(np.subtract(position, anchor)) <= radius)


@dataclass(frozen=True)
class Span:
    carrier: int
    start: int
    end: int
    position: tuple[float, float, float] | None
    end_position: tuple[float, float, float] | None
    end_direction: tuple[float, float, float] = (0., 0., 0.)
    start_direction: tuple[float, float, float] = (0., 0., 0.)
    motion_density: float = 0.
    travelled_distance: float = 0.


def observed_blocks(track, frames, rate):
    points = track.get("trajectory", [])
    for i, point in enumerate(points):
        start = round(point["time_seconds"] * rate)
        default_end = round(points[i + 1]["time_seconds"] * rate) if i + 1 < len(points) else frames
        end = (round((point["time_seconds"] + point["duration_seconds"]) * rate)
               if "duration_seconds" in point else default_end)
        if 0 <= start < min(end, frames):
            yield start, min(end, frames), tuple(round(point[axis], 8) for axis in "xyz")


def merge_runs(spans):
    runs = []
    for span in spans:
        if runs and span[:1] == (runs[-1][1],) and span[2] == runs[-1][2]:
            runs[-1] = runs[-1][0], span[1], span[2]
        else:
            runs.append(span)
    return runs


def spatial_resolution(blocks):
    """Estimate supported lattice increments from repeatedly observed axis steps."""
    increments = []
    for axis in range(3):
        steps = Counter()
        for carrier in blocks:
            xyz = np.asarray([row[2][axis] for row in carrier])
            for value in np.abs(np.diff(xyz)):
                if value > 1e-5:
                    steps[round(float(value), 5)] += 1
        increments.append(next((step for step in sorted(steps) if steps[step] >= 3), 0.))
    return np.array(increments)


def estimate_motion(index, blocks, resolution, rate, *, minimum_seconds=.45, lattice_pause=False):
    """Protect locally continuous changes before considering stationary observations."""
    if len(blocks) < 4:
        return []
    xyz = np.asarray([row[2] for row in blocks])
    boundaries = np.cumsum([0] + [left[1] != right[0] for left, right in zip(blocks, blocks[1:])])
    steps = np.diff(xyz, axis=0)
    lengths = np.linalg.norm(steps, axis=1)
    moving = np.flatnonzero(lengths > 1e-6)
    if len(moving) < 3:
        return []
    # The switch gate is bounded by the observed local step scale. Direction
    # consistency rejects A/B shuttling, including diagonal quantization noise.
    local = float(np.quantile(lengths[moving], .65))
    scale = max(local, float(np.linalg.norm(resolution)), 1e-4)
    maximum_step = min(3 * scale, .30)
    max_pause = round(.25 * rate)
    groups = []
    current = []
    for i in moving:
        if lengths[i] > maximum_step or blocks[i][1] != blocks[i+1][0]:
            if current:
                groups.append(current)
            current = []
            continue
        if current:
            last = current[-1]
            direction = float(steps[last] @ steps[i] / (lengths[last] * lengths[i]))
            pause = max_pause
            if lattice_pause:
                axis = int(np.argmax(np.abs(steps[i])))
                if (np.count_nonzero(np.abs(steps[i]) > 1e-6) == 1
                        and resolution[axis] > 0 and abs(lengths[i] - resolution[axis]) < 2e-5
                        and np.linalg.norm(steps[i] - steps[last]) < 2e-5):
                    pause = round(.40 * rate)
            if (boundaries[i] != boundaries[last+1]
                    or blocks[i+1][0] - blocks[last+1][1] > pause or direction < -.01):
                groups.append(current)
                current = []
        current.append(i)
    if current:
        groups.append(current)
    spans = []
    for run in groups:
        first, last = run[0], run[-1] + 1
        path = xyz[[first] + [step + 1 for step in run]]
        if (len(run) < 3 or len(np.unique(path, axis=0)) < 4
                or blocks[last][1] - blocks[first][0] < round(minimum_seconds * rate)):
            # Very short local bursts are not reliable identities. Unassigned
            # motion stays sample-for-sample in the carrier residual.
            continue
        if max(np.ptp(path, axis=0)) < max(2 * min(lengths[run]), 1e-4):
            continue
        # Include the lead-in and terminal block to preserve boundary motion.
        spans.append(Span(index, blocks[first][0], blocks[last][1], blocks[first][2],
                          blocks[last][2], tuple(steps[last - 1]), tuple(steps[first]),
                          len(run) / (last - first), float(lengths[run].sum())))
    return spans


def periodic_motion(index, blocks, resolution, rate):
    """Identify repeated, wide sweeps along one axis at the observed cadence."""
    if len(blocks) < 12:
        return []
    starts = np.array([block[0] for block in blocks])
    ends = np.array([block[1] for block in blocks])
    xyz = np.asarray([block[2] for block in blocks])
    delta = np.diff(xyz, axis=0)
    contiguous = ends[:-1] == starts[1:]
    candidates = []
    for axis in range(3):
        fixed = np.all(np.abs(np.delete(delta, axis, axis=1)) < 1e-6, axis=1)
        cuts = np.r_[0, np.flatnonzero(~(fixed & contiguous)) + 1, len(blocks)]
        for lo, hi in zip(cuts, cuts[1:]):
            if hi - lo < 12:
                continue
            changes = np.flatnonzero(np.abs(delta[lo:hi-1, axis]) > 1e-6) + lo
            directions = np.sign(delta[changes, axis])
            seams = np.r_[0, np.flatnonzero(
                (directions[1:] != directions[:-1])
                | (np.diff(starts[changes]) > round(.10 * rate))) + 1, len(changes)]
            sweeps = []
            for a, b in zip(seams, seams[1:]):
                if b - a < 3:
                    continue
                left, right = changes[a], changes[b-1] + 1
                excursion = abs(xyz[right, axis] - xyz[left, axis])
                duration = (starts[right] - starts[left]) / rate
                if excursion >= max(.35, 8 * resolution[axis]) and .09 <= duration <= .6:
                    sweeps.append((left, right, excursion, duration))
            chain = []
            for sweep in sweeps + [None]:
                if chain:
                    left, right, excursion, duration = chain[-1]
                    if (sweep is None or not 0 <= starts[sweep[0]] - starts[right] <= round(.065 * rate)
                            or (xyz[right, axis] - xyz[left, axis])
                            * (xyz[sweep[1], axis] - xyz[sweep[0], axis]) >= 0
                            or not .75 <= sweep[2] / excursion <= 4 / 3
                            or not .70 <= sweep[3] / duration <= 1 / .70):
                        if len(chain) >= 4:
                            first, last = chain[0][0], chain[-1][1]
                            candidates.append(Span(index, int(starts[first]), int(ends[last]),
                                                   blocks[first][2], blocks[last][2]))
                        chain = []
                if sweep is not None:
                    chain.append(sweep)

            # Repeated unidirectional sweeps can return in a single abrupt
            # update. Require a second measured sweep with the same direction,
            # step cadence and range before treating the return as motion.
            for first, second in zip(sweeps, sweeps[1:]):
                a, b, distance, duration = first
                c, d, next_distance, next_duration = second
                sign = np.sign(xyz[b, axis] - xyz[a, axis])
                reset = sign * (xyz[b, axis] - xyz[c, axis])
                if (0 < starts[c] - starts[b] <= round(.13 * rate)
                        and sign * (xyz[d, axis] - xyz[c, axis]) > 0
                        and reset >= .75 * min(distance, next_distance)
                        and min(distance, next_distance) >= max(.65, 16 * resolution[axis])
                        and .63 <= next_distance / distance <= 1 / .63
                        and .72 <= next_duration / duration <= 1 / .72):
                    candidates.append(Span(index, int(starts[a]), int(ends[d]),
                                           blocks[a][2], blocks[d][2]))
    return sorted(candidates, key=lambda span: span.start)


def mirrored_motion(candidates, blocks, resolution, rate):
    """Corroborate a sweep with a simultaneous, distinct mirrored sweep."""
    tolerance = float(np.linalg.norm(resolution))
    times = [[row[0] for row in carrier] for carrier in blocks]
    paths = []
    for span in sorted(candidates, key=lambda s: s.start):
        frames = np.linspace(span.start, span.end - 1, 9)
        positions = np.array([blocks[span.carrier][bisect_right(times[span.carrier], t) - 1][2]
                              for t in frames])
        if (np.min(np.abs(positions[:, 0])) >= .35
                and np.all(np.sign(positions[:, 0]) == np.sign(positions[0, 0]))):
            paths.append((span, positions))
    mates = defaultdict(list)
    for i, (left, path) in enumerate(paths):
        for j in range(i + 1, len(paths)):
            right, other = paths[j]
            if right.start - left.start > round(.032 * rate):
                break
            if (left.carrier == right.carrier or abs(left.end - right.end) > round(.032 * rate)
                    or path[0, 0] * other[0, 0] >= 0):
                continue
            distance = np.linalg.norm(path - other * [-1, 1, 1], axis=1)
            if float(distance.max()) <= tolerance + 1e-7:
                mates[i].append(j)
                mates[j].append(i)
    return [(span, paths[mates[i][0]][0]) for i, (span, _) in enumerate(paths)
            if len(mates[i]) == 1 and len(mates[mates[i][0]]) == 1 and i < mates[i][0]]


def subtract(start, end, claimed):
    for left, right in claimed:
        if right <= start:
            continue
        if end <= left:
            break
        if start < left:
            yield start, left
        start = max(start, right)
        if start >= end:
            return
    if start < end:
        yield start, end


def active_intervals(signal, start, end, rate):
    """Remove only exact PCM silence. Keep brief zero crossings inside the span."""
    nonzero = np.flatnonzero(signal[start:end])
    if nonzero.size:
        boundaries = np.flatnonzero(np.diff(nonzero) > round(.10 * rate))
        left = np.r_[0, boundaries + 1]
        right = np.r_[boundaries, len(nonzero) - 1]
        for a, b in zip(nonzero[left], nonzero[right], strict=True):
            yield start + int(a), start + int(b) + 1


def fingerprint(audio, rate, common):
    piece = {"start_seconds": 0., "end_seconds": len(audio) / rate}
    dwell_fingerprints(audio, rate, [piece], common_mode=common)
    return piece["audio_fingerprint"]


def read_controls(source, metadata, frames, rate):
    path = Path(metadata) if metadata else source.with_suffix(".oamd-controls.json")
    if not path.is_file() and metadata is None:
        return {}
    payload = json.loads(path.read_text())
    if not isinstance(payload, dict):
        raise ValueError("OAMD/JOC metadata must be a JSON object")
    for key, expected in (("sampleCount", frames), ("sampleRate", rate)):
        if key in payload and payload[key] != expected:
            raise ValueError(f"OAMD/JOC {key} does not match the PCM")
    for update in payload.get("updates", []):
        if type(update.get("sample")) is not int or not 0 <= update["sample"] <= frames:
            raise ValueError("OAMD/JOC update lies outside the PCM")
    return payload


def overlapping_intervals(intervals):
    """Return the union of half-open ranges claimed by at least two rows."""
    events = Counter()
    for start, end in intervals:
        events[start] += 1
        events[end] -= 1
    depth = 0
    start = None
    for frame, delta in sorted(events.items()):
        old_depth = depth
        depth += delta
        if old_depth < 2 <= depth:
            start = frame
        elif depth < 2 <= old_depth:
            yield start, frame


def confirmed_associations(controls, blocks, frames):
    """Consume explicit, sample-indexed associations when supplied by a decoder."""
    groups = {}
    claimed = defaultdict(list)
    for row in controls.get("objectAssociations", []):
        identifier, kind = row["objectId"], row["kind"]
        start, end, element = (row[key] for key in ("startSample", "endSample", "element"))
        if (not isinstance(identifier, str) or not identifier
                or kind not in ("dynamic", "static")
                or any(type(v) is not int for v in (start, end, element))
                or not (0 <= start < end <= frames and 1 <= element <= len(blocks))):
            raise ValueError("Invalid decoder object association")
        index = element - 1
        position = row.get("position")
        if position is None:
            position = next((p for a, b, p in blocks[index] if a <= start < b), None)
        if position is not None and (len(position) != 3 or not np.isfinite(position).all()):
            raise ValueError("Non-finite decoder object position")
        if kind == "static" and row.get("position") is None:
            kind = "unknown"
        group = groups.setdefault(identifier, {"kind": kind, "identity_source": "decoder_association",
                                                "input_id": identifier, "spans": []})
        if group["kind"] != kind:
            raise ValueError(f"Conflicting kinds for decoder Object {identifier}")
        position = tuple(position) if position is not None else None
        if kind == "static" and group["spans"] and group["spans"][0].position != position:
            raise ValueError(f"Inconsistent fixed coordinate for decoder Object {identifier}")
        group["spans"].append(Span(index, start, end, position, None))
        claimed[index].append((start, end))
    carrier_overlap = {carrier: list(overlapping_intervals(intervals))
                       for carrier, intervals in claimed.items()}
    ambiguities = []
    recovered = []
    for cue, group in groups.items():
        spans = group["spans"]
        object_overlap = list(overlapping_intervals((s.start, s.end) for s in spans))
        separable = []
        for span in spans:
            ambiguous = sorted(carrier_overlap[span.carrier] + object_overlap)
            for start, end in subtract(span.start, span.end, ambiguous):
                position = span.position
                if start != span.start and group["kind"] != "static":
                    position = next((p for lo, hi, p in blocks[span.carrier] if lo <= start < hi), None)
                separable.append(replace(span, start=start, end=end, position=position))
        original_frames = sum(span.end - span.start for span in spans)
        separated_frames = sum(span.end - span.start for span in separable)
        if original_frames > separated_frames:
            ambiguities.append({"decoder_object_id": cue,
                                "carrier_frames_held_in_residual": original_frames - separated_frames})
        if separable:
            recovered.append(dict(group, spans=separable))
    return recovered, claimed, ambiguities


def coherent_motion_handoff(first, second, audio, rate, radius, runs, run_starts):
    """Find one edit in a brief, same-time, proportional PCM overlap."""
    overlap = first.end - second.start
    if (first.carrier == second.carrier or second.end <= first.end
            or not max(6, round(.04 * rate)) <= overlap <= round(.20 * rate)
            or np.dot(first.end_direction, second.start_direction) <= 0):
        return None
    start, end = second.start, first.end
    pcm = audio[start:end, [first.carrier, second.carrier]].astype(np.float64)
    gains, similarities = [], []
    for block in np.array_split(pcm, 3):
        centered = block - block.mean(axis=0)
        aa, bb = np.square(centered).sum(axis=0)
        if min(aa, bb) < len(block) * 1e-8:
            return None
        ab = float(centered[:, 0] @ centered[:, 1])
        gains.append(ab / aa)
        similarities.append(ab / np.sqrt(aa * bb))
    if (min(similarities) < .985 or not .80 <= min(gains) <= max(gains) <= 1.25
            or max(gains) > 1.12 * min(gains)):
        return None
    middle = overlap // 3
    cuts = np.abs(pcm[middle - 1:overlap - middle - 1, 0]) + np.abs(
        pcm[middle:overlap - middle, 1])
    cut = start + middle + int(np.argmin(cuts))

    def position(carrier, frame):
        index = bisect_right(run_starts[carrier], frame) - 1
        if index >= 0 and frame < runs[carrier][index][1]:
            return runs[carrier][index][2]

    outgoing = position(first.carrier, cut - 1)
    incoming = position(second.carrier, cut)
    if outgoing is None or incoming is None:
        return None
    distance = float(np.linalg.norm(np.subtract(outgoing, incoming)))
    if distance > radius + 1e-7:
        return None
    return {"rule": "overlapping_linear_pcm_handoff",
            "from_frame": cut, "to_frame": cut, "position_distance": distance,
            "audio_similarity": float(min(similarities)), "relative_gain": float(np.mean(gains)),
            "same_carrier": False, "outgoing_position": outgoing, "incoming_position": incoming,
            "unassigned_overlap": [(second.carrier, start, cut), (first.carrier, cut, end)]}


def link_motion(spans, audio, rate, common, resolution, stationary_runs, decoder_claims):
    """Join supported handoffs while rejecting ambiguous crossing trajectories."""
    endpoint_radius = float(np.linalg.norm(resolution))
    run_starts = [[row[0] for row in runs] for runs in stationary_runs]
    signatures = []
    for span in spans:
        width = min(span.end - span.start, round(.32 * rate))
        signal = audio[:, span.carrier]
        signatures.append((fingerprint(signal[span.start:span.start + width], rate, common),
                           fingerprint(signal[span.end-width:span.end], rate, common)))
    successors, predecessors = defaultdict(list), defaultdict(list)
    evidence = {}
    for i, first in enumerate(spans):
        for j in range(i + 1, len(spans)):
            second = spans[j]
            gap = second.start - first.end
            if gap > round(.25 * rate):
                break
            if gap < 0:
                decision = coherent_motion_handoff(first, second, audio, rate, endpoint_radius,
                                                   stationary_runs, run_starts)
                if decision is not None:
                    successors[i].append(j)
                    predecessors[j].append(i)
                    evidence[i, j] = decision
                continue
            distance = float(np.linalg.norm(np.subtract(first.end_position, second.position)))
            a, b = signatures[i][1], signatures[j][0]
            if a is None or b is None:
                continue
            similarity = float(a @ b)
            aligned = np.dot(first.end_direction, second.start_direction) > 0
            same_carrier = first.carrier == second.carrier
            rule = "motion_continuation"
            if distance > endpoint_radius + 1e-7:
                # A decoded handoff can miss one position update. Compare
                # the observed separation with two local movement steps.
                # Leave any PCM in the gap in its carrier residual.
                if not 0 < gap <= round(.04 * rate) or not aligned or similarity < .94:
                    continue
                delta = np.subtract(second.position, first.end_position)
                predicted = np.add(first.end_direction, second.start_direction)
                if (np.linalg.norm(delta - predicted) > endpoint_radius + 1e-7
                        or min(delta @ first.end_direction, delta @ second.start_direction) <= 0):
                    continue
                rule = "motion_across_missing_update"
            elif not aligned:
                if not same_carrier or distance > 1e-7 or similarity < .975:
                    continue
                if gap > round(.10 * rate):
                    continue
                rule = "turnaround_at_observed_position"
            elif similarity < .98:
                continue

            if same_carrier and gap and rule != "motion_across_missing_update":
                if any(other.carrier == first.carrier and other.end > first.end
                       for other in spans[i+1:j]):
                    continue
                # A stationary turnaround can contain audible samples. Claim
                # that bridge only if its full position interval is observed.
                carrier = first.carrier
                idx = bisect_right(run_starts[carrier], first.end) - 1
                if idx < 0:
                    continue
                start, stop, position = stationary_runs[carrier][idx]
                if start > first.end or stop < second.start or position != first.end_position:
                    continue
                if any(a < second.start and first.end < b for a, b in decoder_claims[carrier]):
                    continue

            successors[i].append(j)
            predecessors[j].append(i)
            evidence[i, j] = {
                "rule": rule,
                "from_frame": first.end,
                "to_frame": second.start,
                "position_distance": distance,
                "audio_similarity": similarity,
                "same_carrier": same_carrier,
            }
    links = {i: targets[0] for i, targets in successors.items()
             if len(targets) == 1 and len(predecessors[targets[0]]) == 1}
    linked_destinations = set(links.values())
    groups = []
    for i, span in enumerate(spans):
        if i in linked_destinations:
            continue
        visits = [span]
        decisions = []
        while i in links:
            next_index = links[i]
            decision = evidence[i, next_index]
            next_span = spans[next_index]
            if (decision["same_carrier"] and decision["rule"] != "motion_across_missing_update"
                    and visits[-1].end < next_span.start):
                previous = visits[-1]
                visits[-1] = replace(previous, end=next_span.start)
            if decision["rule"] == "overlapping_linear_pcm_handoff":
                cut = decision["to_frame"]
                visits[-1] = replace(visits[-1], end=cut, end_position=decision["outgoing_position"])
                next_span = replace(next_span, start=cut, position=decision["incoming_position"])
            visits.append(next_span)
            decisions.append(decision)
            i = next_index
        groups.append({"kind": "dynamic", "identity_source": "continuous_carrier_motion",
                       "spans": visits, "motion_links": decisions})
    return groups


def jitter_anchors(runs, audio, rate, common, resolution, protected=()):
    """Accept one-step A/B jitter only inside a bracketed, audio-consistent visit."""
    anchors = {}
    for i, (a, b, c) in enumerate(zip(runs, runs[1:], runs[2:])):
        if a[2] != c[2] or a[1] != b[0] or b[1] != c[0]:
            continue
        delta = np.abs(np.subtract(a[2], b[2]))
        axis = np.flatnonzero(delta > 1e-6)
        if len(axis) != 1 or abs(delta[axis[0]] - resolution[axis[0]]) > 2e-5:
            continue
        width = b[1] - b[0]
        if width > min(a[1] - a[0], c[1] - c[0], round(.50 * rate)):
            continue
        if any(lo < c[0] + width and a[1] - width < hi for lo, hi in protected):
            continue
        windows = (audio[a[1]-width:a[1]], audio[b[0]:b[1]], audio[c[0]:c[0]+width])
        signatures = [fingerprint(samples, rate, common) for samples in windows]
        threshold = .99 if width > round(.25 * rate) else .98
        if all(s is not None for s in signatures) and min(
                float(signatures[1] @ signatures[j]) for j in (0, 2)) >= threshold:
            anchors[i + 1] = a[2]
    return anchors


def link_repeated_motion(groups, blocks, audio, rate, common, resolution, *, short=False):
    """Reidentify motion after a reset using a repeated path and repeated PCM."""
    lattice = float(np.linalg.norm(resolution))
    if lattice <= 0:
        return groups
    times = [[entry[0] for entry in carrier] for carrier in blocks]
    observations = {}
    grid = np.linspace(0., 1., 33)
    for index, group in enumerate(groups):
        if len(group["spans"]) != 1:
            continue
        span = group["spans"][0]
        duration = span.end - span.start
        if ((not short and duration < 2 * rate)
                or (short and not .75 * rate <= duration < 2 * rate)
                or span.motion_density < .75):
            continue
        start = bisect_right(times[span.carrier], span.start) - 1
        stop = bisect_right(times[span.carrier], span.end - 1)
        entries = blocks[span.carrier][start:stop]
        if not entries or any(a[1] != b[0] for a, b in zip(entries, entries[1:])):
            continue
        xyz = np.array([row[2] for row in entries] + [entries[-1][2]])
        relative = np.array([row[0] - span.start for row in entries] + [duration]) / duration
        path = np.stack([np.interp(grid, relative, axis) for axis in xyz.T], axis=1)
        if float(np.linalg.norm(np.ptp(path, axis=0))) < 6 * lattice:
            continue
        observations[index] = span, duration, path

    evidence = {}
    fingerprints, waveforms = {}, {}
    decimation = max(1, rate // 6000)
    for i, (first, duration, path) in observations.items():
        for j, (second, next_duration, next_path) in observations.items():
            if j <= i or (first.start < second.end and second.start < first.end):
                continue
            if min(duration, next_duration) < .95 * max(duration, next_duration):
                continue
            distance = np.linalg.norm(path - next_path, axis=1)
            if distance.max() > 1.5 * lattice or distance.mean() > .5 * lattice:
                continue
            for k, span in ((i, first), (j, second)):
                if k not in fingerprints:
                    pcm = audio[span.start:span.end, span.carrier]
                    fingerprints[k] = fingerprint(pcm, rate, common)
                    cropped = pcm[:len(pcm) // decimation * decimation]
                    low_band = cropped.reshape(-1, decimation).mean(axis=1, dtype=np.float64)
                    waveforms[k] = low_band - low_band.mean()
            a, b = fingerprints[i], fingerprints[j]
            if a is None or b is None or (similarity := float(a @ b)) < .99:
                continue
            x, y = waveforms[i], waveforms[j]
            lags = correlation_lags(len(x), len(y))
            valid = np.abs(lags) <= round(.12 * rate / decimation)
            norm = float(np.linalg.norm(x) * np.linalg.norm(y))
            if norm <= 1e-12:
                continue
            correlation = float(correlate(x, y, method="fft")[valid].max() / norm)
            if correlation < (.92 if short else .85):
                continue
            evidence[i, j] = {"rule": "short_repeated_motion_and_pcm" if short else "repeated_motion_and_pcm",
                              "path_mean_distance": float(distance.mean()),
                              "path_max_distance": float(distance.max()),
                              "audio_similarity": similarity, "pcm_correlation": correlation}

    # Complete-link groups prevent a chain of near matches from swapping identities.
    clusters = {i: {i} for i in observations}
    owner = {i: i for i in observations}
    for i, j in sorted(evidence, key=lambda pair: -evidence[pair]["pcm_correlation"]):
        left, right = owner[i], owner[j]
        if left == right or not all(tuple(sorted((a, b))) in evidence
                                    for a in clusters[left] for b in clusters[right]):
            continue
        for entry in clusters[right]:
            owner[entry] = left
        clusters[left].update(clusters.pop(right))
    result = []
    for i, group in enumerate(groups):
        if i in owner and owner[i] != i:
            continue
        members = sorted(clusters.get(i, {i}), key=lambda j: groups[j]["spans"][0].start)
        if len(members) == 1:
            result.append(group)
            continue
        spans = [groups[j]["spans"][0] for j in members]
        links = [evidence[tuple(sorted((a, b)))] | {"from_frame": first.end, "to_frame": second.start}
                 for a, b, first, second in zip(members, members[1:], spans, spans[1:])]
        result.append({"kind": "dynamic", "identity_source": "repeated_carrier_motion_and_pcm",
                       "spans": spans, "motion_links": links})
    return result


def link_truncated_motion_repeats(groups, blocks, audio, rate, common, resolution):
    """Reuse one object when an interrupted sweep restarts with the same PCM and path."""
    by_carrier = defaultdict(list)
    for index, group in enumerate(groups):
        if (group["kind"] != "dynamic" or group.get("input_id")
                or group.get("motion_links") or len(group["spans"]) != 1):
            continue
        span = group["spans"][0]
        by_carrier[span.carrier].append((span.start, index, span))

    width = round(1.6 * rate)
    lattice = float(np.linalg.norm(resolution))
    if lattice <= 0:
        return groups
    removed, replacements = set(), {}
    for carrier, visits in by_carrier.items():
        visits.sort()
        trajectory = blocks[carrier]
        starts = np.asarray([lo for lo, _, _ in trajectory])
        ends = np.asarray([hi for _, hi, _ in trajectory])
        points = np.asarray([p for _, _, p in trajectory])
        offsets = np.linspace(0, width - 1, 51, dtype=int)
        for (_, left, first), (_, right, second) in zip(visits, visits[1:]):
            pause = second.start - first.end
            if (left in removed or not 0 <= pause <= round(.25 * rate)
                    or min(first.motion_density, second.motion_density) < .75
                    or min(first.end - first.start, second.end - second.start) < width):
                continue
            paths = []
            for span in (first, second):
                sample_times = span.start + offsets
                indexes = np.searchsorted(starts, sample_times, side="right") - 1
                if (not len(starts) or np.any(indexes < 0)
                        or np.any(sample_times >= ends[indexes])):
                    break
                paths.append(points[indexes])
            if len(paths) != 2 or np.linalg.norm(np.ptp(paths[0], axis=0)) < 6 * lattice:
                continue
            error = np.linalg.norm(paths[0] - paths[1], axis=1)
            if error.mean() > .5 * lattice or error.max() > 1.5 * lattice:
                continue
            source = audio[:, carrier]
            a = source[first.start:first.start + width]
            b = source[second.start:second.start + width]
            signature_a, signature_b = fingerprint(a, rate, common), fingerprint(b, rate, common)
            if signature_a is None or signature_b is None:
                continue
            similarity = float(signature_a @ signature_b)
            if similarity < .99:
                continue
            a, b = a - a.mean(), b - b.mean()
            norm = float(np.linalg.norm(a) * np.linalg.norm(b))
            if norm <= 1e-12:
                continue
            max_lag = round(.04 * rate)
            correlation = float(correlate(a, b, method="fft")[
                width - 1 - max_lag:width + max_lag].max() / norm)
            if correlation < .85:
                continue
            replacements[left] = dict(groups[left], identity_source="repeated_carrier_motion_and_pcm",
                                      spans=[first, second], motion_links=[{
                                          "rule": "truncated_motion_restart_and_pcm",
                                          "from_frame": first.end, "to_frame": second.start,
                                          "path_mean_distance": float(error.mean()),
                                          "audio_similarity": similarity,
                                          "pcm_correlation": correlation,
                                      }])
            removed.add(right)
    return [replacements.get(i, group) for i, group in enumerate(groups) if i not in removed]


def join_repeated_sweep_sequences(groups, audio, rate):
    """Keep two established sweeps together when they repeatedly border each other."""
    eligible = {i for i, group in enumerate(groups)
                if group["kind"] == "dynamic" and not group.get("input_id")
                and len(group["spans"]) >= 2
                and group.get("motion_links")
                and all(link.get("pcm_correlation", 0.) >= .9 for link in group["motion_links"])}
    by_carrier = defaultdict(list)
    for index, group in enumerate(groups):
        for span in group["spans"]:
            by_carrier[span.carrier].append((index, span))

    boundaries = defaultdict(list)
    linked_visits = defaultdict(set)
    for carrier, visits in by_carrier.items():
        visits.sort(key=lambda row: row[1].start)
        for (left, first), (right, second) in zip(visits, visits[1:]):
            if (left == right or left not in eligible or right not in eligible
                    or not 0 <= second.start - first.end <= round(.10 * rate)):
                continue
            width = min(round(.64 * rate), first.end - first.start, second.end - second.start)
            signal = audio[:, carrier]
            left_signature = fingerprint(signal[first.end-width:first.end], rate, None)
            right_signature = fingerprint(signal[second.start:second.start+width], rate, None)
            if left_signature is None or right_signature is None:
                continue
            similarity = float(left_signature @ right_signature)
            if similarity >= .97:
                pair = tuple(sorted((left, right)))
                linked_visits[pair].update((first, second))
                boundaries[pair].append({
                    "rule": "repeated_same_carrier_sweep_sequence",
                    "from_frame": first.end, "to_frame": second.start,
                    "audio_similarity": similarity,
                })

    candidates = defaultdict(list)
    for (left, right), links in boundaries.items():
        if len(links) < 2:
            continue
        combined = sorted(groups[left]["spans"] + groups[right]["spans"], key=lambda span: span.start)
        if (set(combined) != linked_visits[left, right]
                or any(first.end > second.start for first, second in zip(combined, combined[1:]))):
            continue
        candidates[left].append((right, combined, links))
        candidates[right].append((left, combined, links))

    merged, removed = {}, set()
    for left, options in candidates.items():
        if len(options) != 1:
            continue
        right, spans, links = options[0]
        if left >= right or len(candidates[right]) != 1:
            continue
        motion_links = [*groups[left]["motion_links"], *groups[right]["motion_links"], *links]
        merged[left] = dict(groups[left], spans=spans, identity_source="repeated_sweep_sequence",
                            motion_links=sorted(motion_links, key=lambda link: link["from_frame"]))
        removed.add(right)
    return [merged.get(i, group) for i, group in enumerate(groups) if i not in removed], len(removed)


def join_observed_motion_turnarounds(groups, audio, rate):
    """Keep a same-carrier turnaround together when its audio also matches."""
    visits = defaultdict(list)
    for index, group in enumerate(groups):
        for span in group["spans"]:
            visits[span.carrier].append((index, span))
    merged, removed = {}, set()
    for carrier, entries in visits.items():
        entries.sort(key=lambda item: item[1].start)
        for (left, first), (right, second) in zip(entries, entries[1:]):
            if (left == right or left in removed or right in removed or left in merged or right in merged
                    or first.end != second.start
                    or any(groups[i]["kind"] != "dynamic" or groups[i].get("input_id")
                           or len(groups[i]["spans"]) != 1 for i in (left, right))):
                continue
            distance = float(np.linalg.norm(np.subtract(first.end_position, second.position)))
            # Short sweeps corroborated by a mirrored partner can meet on
            # consecutive decoder positions. Preserve that observed step.
            mirrored_seam = (0 < distance <= .14
                             and all(groups[i]["identity_source"] == "mirrored_short_carrier_motion"
                                     for i in (left, right))
                             and first.end_position[0] * second.position[0] > 0)
            if distance and not mirrored_seam:
                continue
            edge = first.end
            width = min(round(.64 * rate), first.end - first.start, second.end - second.start)
            first_signature = fingerprint(audio[edge-width:edge, carrier], rate, None)
            second_signature = fingerprint(audio[edge:edge+width, carrier], rate, None)
            if first_signature is None or second_signature is None:
                continue
            similarity = float(first_signature @ second_signature)
            if similarity < (.98 if mirrored_seam else .985):
                continue
            merged[left] = dict(groups[left], identity_source="observed_motion_continuation",
                                spans=[first, second], motion_links=[*groups[left].get("motion_links", ()), {
                                    "rule": ("adjacent_mirrored_sweeps" if mirrored_seam
                                             else "same_carrier_turnaround"),
                                    "from_frame": edge, "to_frame": edge,
                                    "position_distance": distance,
                                    "audio_similarity": similarity,
                                }, *groups[right].get("motion_links", ())])
            removed.add(right)
    return [merged.get(i, group) for i, group in enumerate(groups) if i not in removed], len(merged)


def paired_sparse_motion(groups, runs, audio, rate, common, resolution, claimed):
    """Protect slow mirrored movement that looks stationary between lattice updates."""
    tolerance = max(float(np.max(resolution)), 1e-4)
    candidates = []
    for index, group in enumerate(groups):
        if len(group["spans"]) != 1:
            continue
        span = group["spans"][0]
        distance = float(np.linalg.norm(np.subtract(span.end_position, span.position)))
        if (.2 <= span.motion_density < .75 and span.end - span.start >= round(.6 * rate)
                and distance >= 2.5 * tolerance and abs(span.position[0]) >= .35):
            candidates.append((index, span))

    mates = defaultdict(list)
    for i, a in candidates:
        for j, b in candidates:
            if i >= j or a.carrier == b.carrier or a.position[0] * b.position[0] >= 0:
                continue
            if max(abs(a.start - b.start), abs(a.end - b.end)) > round(.065 * rate):
                continue
            if all(np.linalg.norm(np.subtract(p, (-q[0], q[1], q[2]))) <= tolerance + 1e-7
                   for p, q in ((a.position, b.position), (a.end_position, b.end_position))):
                mates[i].append(j)
                mates[j].append(i)

    selected = {}
    protected = [list(claimed[carrier]) for carrier in range(len(runs))]
    for group in groups:
        for span in group["spans"]:
            protected[span.carrier].append((span.start, span.end))
    run_starts = [[visit[0] for visit in carrier] for carrier in runs]
    for i, a in candidates:
        if len(mates[i]) != 1:
            continue
        j = mates[i][0]
        if len(mates[j]) != 1:
            continue
        # A plateau at the beginning of the movement can have real audio while
        # the decoded position stays trapped in one quantization cell.
        visits = runs[a.carrier]
        index = bisect_right(run_starts[a.carrier], a.start) - 1
        if index < 0:
            continue
        onset, end, position = visits[index]
        if (position != a.position or not onset < a.start < end
                or not round(.20 * rate) <= a.start - onset <= round(1.5 * rate)
                or any(lo < a.start and onset < hi for lo, hi in protected[a.carrier])):
            continue
        signal = audio[:, a.carrier]
        width = min(round(.32 * rate), a.start - onset)
        before = fingerprint(signal[a.start-width:a.start], rate, common)
        after = fingerprint(signal[a.start:a.start+width], rate, common)
        if before is not None and after is not None and float(before @ after) >= .93:
            selected[i] = replace(a, start=onset)
    # Both carriers must support the plateau. Similar endpoints alone occur
    # frequently in dense panning and would crowd out usable static objects.
    return {i: span for i, span in selected.items()
            if (mate := selected.get(mates[i][0])) is not None
            and abs(mate.start - span.start) <= round(.065 * rate)}


def static_groups(spans, resolution, rate):
    """Assign nearby stationary visits to fixed, non-overlapping tracks."""
    # Two horizontal lattice steps and one height step are small on the
    # decoded grid. Also bound the full XYZ diameter to prevent drift.
    axis_limit = np.where(resolution > 0, 2 * resolution, .065) + 2e-5
    groups = []
    bounds = []
    for span in sorted(spans, key=lambda row: (row.start, row.end, row.carrier)):
        point = np.asarray(span.position)
        candidates = []
        for index, group in enumerate(groups):
            previous = group["spans"][-1]
            if previous.end > span.start:
                continue
            low, high = bounds[index]
            new_low, new_high = np.minimum(low, point), np.maximum(high, point)
            width = new_high - new_low
            if (new_low[0] < -1e-6 and new_high[0] > 1e-6
                    or np.any(width > axis_limit) or np.linalg.norm(width) > STATIC_MERGE_DIAMETER):
                continue
            gap = span.start - previous.end
            nearby_in_time = gap <= round(.25 * rate)
            score = (not nearby_in_time, previous.carrier != span.carrier if nearby_in_time else False,
                     gap if nearby_in_time else 0,
                     float(np.linalg.norm(point - np.asarray(previous.position))), gap)
            candidates.append((score, index, new_low, new_high))
        if candidates:
            _, index, low, high = min(candidates, key=lambda candidate: candidate[:2])
            groups[index]["spans"].append(span)
            bounds[index] = low, high
        else:
            groups.append({"kind": "static", "spans": [span]})
            bounds.append((point, point))

    result = []
    minimum = round(.35 * rate)
    for group in groups:
        visits = group["spans"]
        # Keep a brief visit as part of an established track, including a
        # run split across several nearby positions. Isolated blips stay
        # in the residual instead of opening a new Object lane.
        episode_start = visits[0].start
        longest = 0
        for index, visit in enumerate(visits):
            if index and visits[index - 1].end != visit.start:
                episode_start = visit.start
            longest = max(longest, visit.end - episode_start)
        if longest < minimum:
            continue
        dwell = Counter()
        for span in visits:
            dwell[span.position] += span.end - span.start
        anchor = dwell.most_common(1)[0][0]
        group["identity_source"] = ("nearby_fixed_position_and_disjoint_time" if len(dwell) > 1
                                    else "observed_position_and_disjoint_time")
        group["spans"] = [replace(span, position=anchor) for span in visits]
        result.append(group)
    return result


def off_bed_support(group):
    """Use observed dwell, before a lane's coordinates are locked to an anchor."""
    spans = group["spans"]
    return sum((span.end - span.start) * min(1., object_bed_location(
        span.end_position or span.position)[1] / OBJECT_BED_RADIUS) for span in spans) / sum(
        span.end - span.start for span in spans)


def prioritize_static_groups(groups, energy, resolution, *, continuity=False, favor_off_bed=False):
    """Prefer spatial coverage while retaining strong adjacent identities."""
    def score(group):
        carriers = {span.carrier for span in group["spans"]}
        value = energy(group) * (1 + .6 * np.log2(len(carriers)))
        if favor_off_bed:
            value *= 1 + off_bed_support(group)
        if not continuity:
            return value
        lengths = []
        previous = None
        for span in group["spans"]:
            if previous is None or previous.end != span.start:
                lengths.append(0)
            lengths[-1] += span.end - span.start
            previous = span
        mean_duration = sum(length ** 2 for length in lengths) / sum(lengths)
        return value * mean_duration ** .35

    if not groups:
        return []
    ranked = sorted(((score(group), group) for group in groups),
                    key=lambda item: item[0], reverse=True)
    positive_steps = resolution[resolution > 0]
    radius = (float(positive_steps.min()) if positive_steps.size else 0.) + 1e-6
    anchors = np.asarray([group["spans"][0].position for _, group in ranked])
    scores = np.asarray([value for value, _ in ranked])
    remaining = scores.copy()
    if favor_off_bed:
        off_bed_weights = np.array([off_bed_support(group) for _, group in ranked])
    result = []
    for _ in ranked:
        index = int(remaining.argmax())
        result.append(ranked[index][1])
        nearby = np.linalg.norm(anchors - anchors[index], axis=1) <= radius
        # Apply once per candidate. A nearby anchor gets a lower priority,
        # but still competes for a slot when its PCM support is much stronger.
        if favor_off_bed:
            # Farther from the bed, close positions alone are weaker evidence
            # that two candidate lanes are interchangeable.
            penalty = .1 + .5 * off_bed_weights[nearby]
        else:
            penalty = .1
        remaining[nearby] = np.minimum(remaining[nearby], scores[nearby] * penalty)
        remaining[index] = -np.inf
    return result


def exact_static_lanes(spans, minimum):
    """Reproduce the static competition for the existing motion budget."""
    lanes = defaultdict(list)
    for span in sorted(spans, key=lambda row: (row.start, row.end, row.position)):
        if span.end - span.start < minimum and span.position == span.end_position:
            continue
        tracks = lanes[span.position]
        lane = next((track for track in tracks if track["spans"][-1].end <= span.start), None)
        if lane is None:
            lane = {"kind": "static", "spans": []}
            tracks.append(lane)
        lane["spans"].append(span)
    return [lane for tracks in lanes.values() for lane in tracks]


def repack_static_lanes(groups, resolution, rate, *, reconnect=False, overflow=(), carrier_runs=False,
                        object_bed=False, audio=None):
    """Move whole episodes into compatible, unoccupied static lanes."""
    axis_limit = np.where(resolution > 0, 2 * resolution, .065) + 2e-5
    candidates = [*groups, *overflow]
    lanes = {i: list(g["spans"]) for i, g in enumerate(candidates)
             if g["kind"] == "static" and not g.get("input_id")}
    anchors = {i: spans[0].position for i, spans in lanes.items()}
    starts = {i: [s.start for s in spans] for i, spans in lanes.items()}

    def bounds(spans):
        xyz = np.asarray([s.end_position for s in spans])
        return xyz.min(axis=0), xyz.max(axis=0)

    extents = {i: bounds(spans) for i, spans in lanes.items()}
    observed = {i: {s.end_position for s in spans} for i, spans in lanes.items()}
    silence_limit = round(.35 * rate)

    def connected(carrier, start, stop):
        return start == stop or (audio is not None and stop - start <= silence_limit
                                 and not np.any(audio[start:stop, carrier]))

    order = sorted((i for i in lanes if not overflow or i >= len(groups)),
                   key=lambda i: sum(s.end - s.start for s in lanes[i]))
    for donor in order:
        point = np.asarray(anchors[donor])
        possible = [i for i in lanes if i < len(groups) and i != donor
                    and (shared_object_bed_position(anchors[donor], anchors[i])
                         if object_bed else (reconnect and not carrier_runs)
                         or np.linalg.norm(np.subtract(anchors[i], point)) <= STATIC_MERGE_DIAMETER)]
        if not possible:
            continue
        staged = {}
        episode_delta = 0
        retained = []
        episodes = []
        for visit in lanes[donor]:
            if (not episodes or episodes[-1][-1].end < visit.start
                    or (carrier_runs and episodes[-1][-1].carrier != visit.carrier)):
                episodes.append([])
            episodes[-1].append(visit)
        for episode in episodes:
            start, end = episode[0].start, episode[-1].end
            episode_low, episode_high = bounds(episode)
            middle = (episode_low + episode_high) * .5
            episode_positions = {s.end_position for s in episode}
            candidates = []
            for i in possible:
                current, times, (low, high), _ = staged.get(i, (lanes[i], starts[i], extents[i], observed[i]))
                index = bisect_right(times, start)
                previous = current[index - 1] if index else None
                following = current[index] if index < len(current) else None
                if ((previous and previous.end > start)
                        or (following and following.start < end)):
                    continue
                low, high = np.minimum(low, episode_low), np.maximum(high, episode_high)
                if reconnect:
                    low, high = np.minimum(low, anchors[i]), np.maximum(high, anchors[i])
                width = high - low
                if low[0] < -1e-6 and high[0] > 1e-6:
                    continue
                if object_bed:
                    # Limit the displacement most tightly at the edges of the
                    # bed neighborhood. Keep the observed position for audit.
                    if not all(shared_object_bed_position(position, anchors[i])
                               for position in episode_positions):
                        continue
                elif np.any(width > axis_limit) or np.linalg.norm(width) > STATIC_MERGE_DIAMETER:
                    if not reconnect:
                        continue
                    # A fixed anchor does not move when observations fall on
                    # either side. Check actual distance to that anchor when
                    # a bounding box overstates the spatial discrepancy.
                    positions = (staged[i][3] if i in staged else observed[i]) | episode_positions
                    offset = np.abs(np.asarray(list(positions)) - anchors[i])
                    if (np.any(offset > axis_limit)
                            or np.any(np.linalg.norm(offset, axis=1) > STATIC_MERGE_DIAMETER)):
                        continue
                neighbors = [n for n in (previous, following) if n is not None]
                gap = min(max(n.start - end, start - n.end) for n in neighbors)
                distance = np.linalg.norm(middle - anchors[i])
                touches = sum(n.end == start or n.start == end for n in neighbors)
                same_carrier_connections = 0
                if reconnect:
                    left = (previous and previous.carrier == episode[0].carrier
                            and connected(previous.carrier, previous.end, start))
                    right = (following and following.carrier == episode[-1].carrier
                             and connected(following.carrier, end, following.start))
                    if not (left or right):
                        continue
                    if object_bed:
                        same_carrier_connections = int(bool(left)) + int(bool(right))
                score = (-same_carrier_connections, -touches, gap > round(.12 * rate), distance, gap, i)
                candidates.append((score, i, index, low, high, 1 - touches))
            if not candidates:
                if reconnect:
                    retained.extend(episode)
                    continue
                break
            _, i, index, low, high, delta = min(candidates, key=lambda row: row[0])
            episode_delta += delta
            if i not in staged:
                staged[i] = (lanes[i].copy(), starts[i].copy(), extents[i], observed[i].copy())
            spans, times, _, points = staged[i]
            spans[index:index] = [replace(visit, position=anchors[i]) for visit in episode]
            times[index:index] = [visit.start for visit in episode]
            staged[i] = spans, times, (low, high), points | episode_positions
        else:
            def episode_count(spans):
                return bool(spans) + sum(a.end != b.start for a, b in zip(spans, spans[1:]))
            if episode_delta + episode_count(retained) > episode_count(lanes[donor]):
                continue
            for i, (spans, times, extent, points) in staged.items():
                lanes[i], starts[i], extents[i], observed[i] = spans, times, extent, points
            if retained:
                lanes[donor] = retained
                starts[donor] = [visit.start for visit in retained]
                # Keep the original anchor in the extent even if its visits moved.
                low, high = bounds(retained)
                extents[donor] = np.minimum(low, point), np.maximum(high, point)
                observed[donor] = {s.end_position for s in retained}
            else:
                del lanes[donor]

    return [dict(group, spans=lanes[i], identity_source="nearby_repacked_static_lane")
            if i in lanes and lanes[i] != group["spans"] else group
            for i, group in enumerate(groups)
            if i in lanes or group["kind"] != "static" or group.get("input_id")]


def merge_disjoint_static_tracks(groups, resolution, *, favor_object_bed=False, bed_only=False):
    """Consolidate nearby static tracks with disjoint visits around an existing anchor."""
    axis_limit = np.where(resolution > 0, 2 * resolution, .065) + 2e-5
    lanes = {}
    for index, group in enumerate(groups):
        if group["kind"] != "static" or group.get("input_id"):
            continue
        spans = group["spans"]
        if bed_only and object_bed_location(spans[0].position)[1] > OBJECT_BED_RADIUS:
            continue
        dwell = Counter()
        for span in spans:
            if span.end_position is not None:
                dwell[span.end_position] += span.end - span.start
        if dwell:
            lanes[index] = (spans, dwell, spans[0].position)
    eligible = set(lanes)
    for donor in sorted(lanes, key=lambda i: lanes[i][1].total()):
        spans, dwell, point = lanes[donor]
        options = []
        for receiver, (other, other_dwell, other_point) in lanes.items():
            if receiver == donor:
                continue
            anchor_distance = np.linalg.norm(np.subtract(point, other_point))
            bed_merge = (favor_object_bed or bed_only) and shared_object_bed_position(point, other_point)
            if bed_only and not bed_merge:
                continue
            if anchor_distance > STATIC_MERGE_DIAMETER and not bed_merge:
                continue
            weights = other_dwell + dwell
            positions = np.asarray(list(weights))
            if positions[:, 0].min() < -1e-6 and positions[:, 0].max() > 1e-6:
                continue
            # Keep the better-supported existing anchor so frequent visits
            # retain their position when a sparse neighboring lane joins them.
            if other_dwell.total() < dwell.total():
                continue
            offset = np.abs(positions - other_point)
            distances = np.linalg.norm(offset, axis=1)
            nearby = np.all(distances <= STATIC_MERGE_DIAMETER) and np.all(offset <= axis_limit)
            if bed_only or (not nearby and bed_merge):
                nearby = all(shared_object_bed_position(position, other_point) for position in weights)
            if not nearby:
                continue
            combined = sorted(other + spans, key=lambda s: s.start)
            if any(a.end > b.start for a, b in zip(combined, combined[1:])):
                continue
            error = float(np.square(distances) @ list(weights.values()) / weights.total())
            options.append((error, receiver, combined, weights, other_point))
        if options:
            _, receiver, combined, weights, anchor = min(options, key=lambda row: row[:2])
            lanes[receiver] = ([replace(s, position=anchor) for s in combined], weights, anchor)
            del lanes[donor]
    return [dict(group, spans=lanes[i][0], identity_source="nearby_disjoint_static_tracks")
            if i in lanes and lanes[i][0] is not group["spans"] else group
            for i, group in enumerate(groups)
            if i in lanes or i not in eligible]


def consolidate_static_seams(groups, resolution):
    """Remove cuts between nearby static lanes sharing uninterrupted carrier PCM."""
    axis_limit = np.where(resolution > 0, 2 * resolution, .065) + 2e-5
    lanes = {i: group["spans"] for i, group in enumerate(groups)
             if group["kind"] == "static" and not group.get("input_id")}
    while True:
        endpoints = {(span.carrier, span.start): owner
                     for owner, spans in lanes.items() for span in spans}
        contacts = Counter()
        for owner, spans in lanes.items():
            for span in spans:
                following = endpoints.get((span.carrier, span.end))
                if following is not None and following != owner:
                    contacts[tuple(sorted((owner, following)))] += 1
        options = []
        for (left, right), seams in contacts.items():
            combined = sorted(lanes[left] + lanes[right], key=lambda span: span.start)
            if any(a.end > b.start for a, b in zip(combined, combined[1:])):
                continue
            dwell = Counter()
            for span in combined:
                dwell[span.end_position] += span.end - span.start
            points = np.asarray(list(dwell))
            if points[:, 0].min() < -1e-6 and points[:, 0].max() > 1e-6:
                continue
            anchors = sorted(set(dwell) | {lanes[left][0].position, lanes[right][0].position})
            left_frames = sum(span.end - span.start for span in lanes[left])
            right_frames = dwell.total() - left_frames
            # A short neighboring lane can join a long established position,
            # but must not move that position for the rest of the programme.
            if max(left_frames, right_frames) >= 4 * min(left_frames, right_frames):
                dominant = left if left_frames >= right_frames else right
                anchors = [lanes[dominant][0].position]
            weights = tuple(dwell.values())
            for anchor in anchors:
                offsets = np.abs(points - anchor)
                distance = np.linalg.norm(offsets, axis=1)
                if np.any(offsets > axis_limit) or np.any(distance > STATIC_MERGE_DIAMETER):
                    continue
                error = float(np.square(distance) @ weights / dwell.total())
                options.append((-seams, error, left, right, anchor, combined))
        if not options:
            break
        _, _, left, right, anchor, merged = min(options, key=lambda row: row[:-1])
        lanes[left] = [replace(span, position=anchor) for span in merged]
        del lanes[right]
    return [dict(group, spans=lanes[i], identity_source="same_carrier_static_continuation")
            if i in lanes and lanes[i] is not group["spans"] else group
            for i, group in enumerate(groups)
            if i in lanes or group["kind"] != "static" or group.get("input_id")]


def has_sound_on_both_sides(signal, frame, window):
    if frame < window or frame + window > len(signal):
        return False
    threshold = window * 10 ** (-55 / 10)
    return all(np.square(samples, dtype=np.float64).sum() >= threshold
               for samples in (signal[frame-window:frame], signal[frame:frame+window]))


def audible_owner_switches(groups, audio, rate):
    """Count transitions between Objects or the residual while source PCM is audible."""
    by_carrier = defaultdict(list)
    for index, group in enumerate(groups):
        for span in group["spans"]:
            by_carrier[span.carrier].append((span.start, span.end, index))
    window = max(1, round(.01 * rate))
    count = 0
    for carrier, spans in by_carrier.items():
        previous_end, previous_owner = 0, None
        signal = audio[:, carrier]
        for start, end, owner in sorted(spans):
            if start > previous_end and previous_owner is not None:
                count += has_sound_on_both_sides(signal, previous_end, window)
                previous_owner = None
            if owner != previous_owner:
                count += has_sound_on_both_sides(signal, start, window)
            previous_end, previous_owner = end, owner
        count += has_sound_on_both_sides(signal, previous_end, window)
    return count


def reduce_static_cut_impulses(groups, audio, rate, neutral_carriers):
    """Move static/residual boundaries a few samples inward to quieter cuts."""
    starts, ends = Counter(), Counter()
    for group in groups:
        for span in group["spans"]:
            starts[span.carrier, span.start] += 1
            ends[span.carrier, span.end] += 1
    maximum_trim = max(1, round(.005 * rate))
    window = max(1, round(.01 * rate))
    improvements = []
    result = []
    for group in groups:
        if (group["kind"] != "static" or group.get("input_id")
                or group.get("sums_coincident_pcm")):
            result.append(group)
            continue
        updated = []
        for span in group["spans"]:
            start, end = span.start, span.end
            trim = min(maximum_trim, (end - start) // 4)
            if span.carrier not in neutral_carriers or trim < max(1, round(.002 * rate)):
                updated.append(span)
                continue
            signal = audio[:, span.carrier]
            for leading, edge, adjacent in ((True, start, ends), (False, end, starts)):
                if (adjacent[span.carrier, edge]
                        or not has_sound_on_both_sides(signal, edge, window)):
                    continue
                # Bound the gating step on both the Object and its residual.
                original = float(max(abs(signal[edge-1]), abs(signal[edge])))
                if original < .001:
                    continue
                direction = 1 if leading else -1
                frames = edge + direction * np.arange(1, trim + 1)
                amplitudes = np.maximum(np.abs(signal[frames-1]), np.abs(signal[frames]))
                index = int(amplitudes.argmin())
                peak = float(amplitudes[index])
                if peak > original * .25:
                    continue
                if leading:
                    start = int(frames[index])
                else:
                    end = int(frames[index])
                improvements.append((original, peak))
            updated.append(replace(span, start=start, end=end))
        result.append(dict(group, spans=updated))
    return result, improvements


def stitch_audible_bed_visits(groups, audio, rate):
    """Join short same-carrier visits to neighboring fixed bed-aligned lanes."""
    lanes = {i: list(group["spans"]) for i, group in enumerate(groups)
             if group["kind"] == "static" and not group.get("input_id")}
    by_carrier = defaultdict(list)
    for i, spans in lanes.items():
        for span in spans:
            by_carrier[span.carrier].append((i, span))

    window = max(1, round(.01 * rate))
    changed = set()
    for carrier, spans in by_carrier.items():
        visits = []
        for owner, span in sorted(spans, key=lambda pair: pair[1].start):
            if visits and visits[-1][0] == owner and visits[-1][1][-1].end == span.start:
                visits[-1][1].append(span)
            else:
                visits.append((owner, [span]))
        signal = audio[:, carrier]
        for i, (owner, visit) in enumerate(visits):
            start, end = visit[0].start, visit[-1].end
            points = {span.end_position for span in visit if span.end_position is not None}
            if not points or end - start > round(4 * rate):
                continue
            options = []
            for j in (i - 1, i + 1):
                if not 0 <= j < len(visits):
                    continue
                target, neighbor = visits[j]
                boundary = start if j < i else end
                if (target == owner
                        or (neighbor[-1].end if j < i else neighbor[0].start) != boundary
                        or neighbor[-1].end - neighbor[0].start < end - start
                        or not has_sound_on_both_sides(signal, boundary, window)):
                    continue
                destination = lanes[target]
                anchor = destination[0].position
                if (not all(shared_object_bed_position(point, anchor) for point in points)
                        or any(span.start < end and start < span.end for span in destination)):
                    continue
                # Leaving a visit cannot create a hole inside a different
                # carrier's continuous playback on the donor lane.
                source = lanes[owner]
                if (any(span.end == start for span in source)
                        and any(span.start == end for span in source)):
                    continue
                error = max(np.linalg.norm(np.subtract(point, anchor)) for point in points)
                options.append((error, target))
            if not options:
                continue
            _, target = min(options)
            moved = set(visit)
            relocated = [replace(span, position=lanes[target][0].position) for span in visit]
            lanes[owner] = [span for span in lanes[owner] if span not in moved]
            lanes[target] = sorted(lanes[target] + relocated, key=lambda span: span.start)
            visits[i] = (target, relocated)
            changed.update((owner, target))
    return [dict(group, spans=lanes[i], identity_source="audible_bed_continuation")
            if i in changed else group for i, group in enumerate(groups)
            if i not in changed or lanes[i]]


def extend_bed_visits_to_quiet_boundaries(groups, runs, claimed, audio, rate, *,
                                         neutral_carriers=()):
    """Move static edits into quiet PCM, optionally allowing safe channel sums."""
    occupied = defaultdict(list, {carrier: list(spans) for carrier, spans in claimed.items()})
    for group in groups:
        for span in group["spans"]:
            occupied[span.carrier].append((span.start, span.end))
    window = max(1, round(.01 * rate))
    step = max(1, window // 2)
    max_extension = round(OBJECT_BED_MAX_GAP_SECONDS * rate)
    run_starts = [[start for start, _, _ in carrier] for carrier in runs]
    result = []
    extensions = 0
    for group in groups:
        if group["kind"] != "static" or group.get("input_id"):
            result.append(group)
            continue
        spans = group["spans"]
        added = []
        mixed = bool(group.get("sums_coincident_pcm"))
        can_sum = bool(neutral_carriers) and all(s.carrier in neutral_carriers for s in spans)
        for index, span in enumerate(spans):
            anchor = span.position
            def compatible(point):
                return point is not None and (shared_object_bed_position(point, anchor)
                                              or (can_sum and point == anchor))

            if not compatible(span.end_position):
                continue
            carrier = span.carrier
            signal = audio[:, carrier]
            for direction in (-1, 1):
                edge = span.start if direction < 0 else span.end
                neighbor = index + direction
                if not can_sum and 0 <= neighbor < len(spans):
                    other = spans[neighbor]
                    if (other.end if direction < 0 else other.start) == edge:
                        continue
                if not has_sound_on_both_sides(signal, edge, window):
                    continue
                lo, hi = (max(0, edge - max_extension), edge) if direction < 0 else (
                    edge, min(len(audio), edge + max_extension))
                free = list(subtract(lo, hi, sorted(occupied[carrier])))
                if not free or (free[-1][1] if direction < 0 else free[0][0]) != edge:
                    continue
                lo, hi = free[-1] if direction < 0 else free[0]
                # A newly added visit must not collide with another carrier
                # already assigned to this output lane.
                if not can_sum:
                    for existing in (*spans, *added):
                        if direction < 0 and lo < existing.end <= edge:
                            lo = existing.end
                        elif direction > 0 and edge <= existing.start < hi:
                            hi = existing.start
                pieces = []
                cursor = edge
                run_index = bisect_right(run_starts[carrier], edge - (direction < 0)) - 1
                while 0 <= run_index < len(runs[carrier]) and lo <= cursor <= hi:
                    start, end, point = runs[carrier][run_index]
                    if (not start <= cursor <= end
                            or not compatible(point)):
                        break
                    bound = max(lo, start) if direction < 0 else min(hi, end)
                    if bound == cursor:
                        break
                    offset = next((frame for frame in range(cursor + direction * step,
                                                            bound + direction, direction * step)
                                   if not has_sound_on_both_sides(signal, frame, window)), None)
                    stop = bound if offset is None else offset
                    pieces.append(Span(carrier, min(cursor, stop), max(cursor, stop), anchor, point))
                    if offset is not None:
                        start, end = min(edge, stop), max(edge, stop)
                        if can_sum:
                            overlaps = [s for s in (*spans, *added)
                                        if s.start < end and start < s.end]
                            if overlaps:
                                total = signal[start:end].astype(np.float64)
                                for s in overlaps:
                                    left, right = max(start, s.start), min(end, s.end)
                                    total[left-start:right-start] += audio[left:right, s.carrier]
                                if np.max(np.abs(total)) >= .9999:
                                    break
                                mixed = True
                        added.extend(pieces)
                        occupied[carrier].append((start, end))
                        extensions += 1
                        break
                    cursor = bound
                    run_index += direction
        result.append(dict(group, spans=sorted(spans + added, key=lambda span: span.start),
                           sums_coincident_pcm=mixed)
                      if added else group)
    return result, extensions


def join_overlapping_static_gaps(groups, runs, claimed, audio, rate, neutral_carriers, *,
                                 same_lane=False):
    """Fill a same-carrier gap even when another carrier supplies the lane."""
    occupied = defaultdict(list, {carrier: list(spans) for carrier, spans in claimed.items()})
    for group in groups:
        for span in group["spans"]:
            occupied[span.carrier].append((span.start, span.end))
    window = max(1, round(.01 * rate))
    starts = [[lo for lo, _, _ in carrier] for carrier in runs]
    max_distance = .13 if same_lane else STATIC_MERGE_DIAMETER
    axis_limit = np.full(3, max_distance)
    result = []
    count = 0
    for group in groups:
        spans = group["spans"]
        anchor = spans[0].position
        if (group["kind"] != "static" or group.get("input_id")
                or (not same_lane and object_bed_location(anchor)[1] > OBJECT_BED_RADIUS)
                or any(span.carrier not in neutral_carriers for span in spans)):
            result.append(group)
            continue
        by_carrier = defaultdict(list)
        for span in spans:
            by_carrier[span.carrier].append(span)
        added = []
        mixed = bool(group.get("sums_coincident_pcm"))
        for carrier, visits in by_carrier.items():
            signal = audio[:, carrier]
            for before, after in zip(visits, visits[1:]):
                lo, hi = before.end, after.start
                points = (before.end_position, after.end_position)
                if None in points or any(a < hi and lo < b for a, b in occupied[carrier]):
                    continue
                if same_lane:
                    # A brief excursion within a fixed lane gets a tighter
                    # time limit and must have PCM on both sides of both cuts.
                    max_gap = round((.35 if points[0] == points[1] else .22) * rate)
                    if np.linalg.norm(np.subtract(*points)) > STATIC_MERGE_DIAMETER:
                        continue
                else:
                    distance = max(object_bed_location(point)[1] for point in (*points, anchor))
                    proximity = max(0., 1. - distance / OBJECT_BED_RADIUS)
                    max_gap = round((.35 + .65 * proximity) * rate)
                if not 0 < hi - lo <= max_gap:
                    continue
                audible_edges = sum(has_sound_on_both_sides(signal, edge, window) for edge in (lo, hi))
                if audible_edges < (2 if same_lane else 1):
                    continue
                run = bisect_right(starts[carrier], lo) - 1
                if run < 0:
                    continue
                bridge = nearby_gap_spans(runs[carrier], run, before, after, axis_limit,
                                          object_bed=not same_lane, max_distance=max_distance)
                if not bridge and not same_lane and hi - lo <= round(.35 * rate):
                    bridge = nearby_gap_spans(runs[carrier], run, before, after, axis_limit)
                if (not bridge and same_lane and hi - lo <= round(.12 * rate)
                        and points[0] == points[1]):
                    # An immediate return to the same observed position is
                    # stronger evidence than two merely nearby endpoints.
                    bridge = nearby_gap_spans(runs[carrier], run, before, after, np.full(3, .16),
                                              max_distance=.16)
                if not bridge:
                    continue
                sum_pcm = signal[lo:hi].astype(np.float64)
                overlap = False
                for span in (*spans, *added):
                    left, right = max(lo, span.start), min(hi, span.end)
                    if left < right:
                        overlap = True
                        sum_pcm[left-lo:right-lo] += audio[left:right, span.carrier]
                if overlap and np.max(np.abs(sum_pcm)) >= .9999:
                    continue
                mixed |= overlap
                added.extend(bridge)
                occupied[carrier].append((lo, hi))
                count += 1
        if added:
            # The same writer handles both disjoint and overlapping source visits.
            group = dict(group, spans=sorted(spans + added, key=lambda span: span.start),
                         sums_coincident_pcm=mixed)
        result.append(group)
    return result, count


def collision_free_quiet_spans(start, end, occupied, signal, rate):
    """Find usable pieces whose cut into the residual lands in a quiet break."""
    window = max(1, round(.01 * rate))
    step = max(1, window // 2)
    max_trim = round(.12 * rate)
    pieces = []
    for left, right in subtract(start, end, occupied):
        if left != start:
            left = next((p for p in range(left, min(right, left + max_trim + 1), step)
                         if not has_sound_on_both_sides(signal, p, window)), right)
        if right != end:
            right = next((p for p in range(right, max(left, right - max_trim - 1), -step)
                          if not has_sound_on_both_sides(signal, p, window)), left)
        if left < right:
            pieces.append((left, right))
    return pieces


def consolidate_coincident_static(groups, rate, *, audio=None):
    """Reuse a bed-aligned lane, leaving brief collisions on the original carrier."""
    def episode_count(spans):
        return 1 + sum(a.end != b.start for a, b in zip(spans, spans[1:]))

    lanes = {
        index: group["spans"] for index, group in enumerate(groups)
        if group["kind"] == "static" and not group.get("input_id")
        and object_bed_location(group["spans"][0].position)[1] <= OBJECT_BED_RADIUS
    }
    eligible = set(lanes)
    collision_frames = 0
    for donor in sorted(lanes, key=lambda index: sum(s.end - s.start for s in lanes[index])):
        spans = lanes[donor]
        anchor = spans[0].position
        duration = sum(s.end - s.start for s in spans)
        episodes = []
        for span in spans:
            if (not episodes or episodes[-1][-1].end != span.start
                    or episodes[-1][-1].carrier != span.carrier):
                episodes.append([])
            episodes[-1].append(span)
        options = []
        for receiver, other in lanes.items():
            if donor == receiver or other[0].position != anchor:
                continue
            intervals = [(s.start, s.end) for s in other]
            overlap = 0
            retained = []
            for episode in episodes:
                start, end = episode[0].start, episode[-1].end
                if not any(lo < end and start < hi for lo, hi in intervals):
                    retained.extend(episode)
                    continue
                if any(span.end_position is not None
                       and not shared_object_bed_position(span.end_position, anchor)
                       for span in episode):
                    break
                # Keep each portion that can end at a quiet boundary. The
                # original carrier retains the other portions without PCM loss.
                if audio is None:
                    available = []
                else:
                    signal = audio[:, episode[0].carrier]
                    available = collision_free_quiet_spans(start, end, intervals, signal, rate)
                for lo, hi in available:
                    retained.extend(replace(span, start=max(lo, span.start), end=min(hi, span.end))
                                    for span in episode if span.start < hi and lo < span.end)
                overlap += end - start - sum(hi - lo for lo, hi in available)
                if overlap > min(round(5 * rate), duration // 20):
                    break
            else:
                combined = sorted(other + retained, key=lambda s: s.start)
                combined_count = episode_count(combined)
                if retained and combined_count <= episode_count(other) + episode_count(spans):
                    options.append((overlap, combined_count, receiver, combined))
        if options:
            overlap, _, receiver, combined = min(options, key=lambda row: row[:3])
            lanes[receiver] = combined
            del lanes[donor]
            collision_frames += overlap
    return ([dict(group, spans=lanes[i], identity_source="coincident_static_lane")
             if i in lanes and lanes[i] is not group["spans"] else group
             for i, group in enumerate(groups) if i in lanes or i not in eligible],
            collision_frames)


def mergeable_static_overlap(first, second, audio, limit):
    """Measure common playback time, rejecting double ownership and clipping."""
    overlap = 0
    i = j = 0
    while i < len(first) and j < len(second):
        left, right = first[i], second[j]
        lo, hi = max(left.start, right.start), min(left.end, right.end)
        if lo < hi:
            overlap += hi - lo
            if left.carrier == right.carrier or overlap > limit:
                return None
            combined = audio[lo:hi, left.carrier].astype(np.float64) + audio[lo:hi, right.carrier]
            if np.max(np.abs(combined)) >= .9999:
                return None
        if left.end <= right.end:
            i += 1
        if right.end <= left.end:
            j += 1
    return overlap


def sum_coincident_bed_lanes(groups, audio, rate, neutral_carriers, *, off_bed=False):
    """Combine briefly overlapping tracks rendered at a common fixed position."""
    buckets = defaultdict(list)
    result = dict(enumerate(groups))
    limit = round(2 * rate)
    for index, group in enumerate(groups):
        if group["kind"] != "static" or group.get("input_id") or group.get("sums_coincident_pcm"):
            continue
        spans = group["spans"]
        anchor = spans[0].position
        near_bed = object_bed_location(anchor)[1] <= OBJECT_BED_RADIUS
        if (near_bed != off_bed
                and all(span.carrier in neutral_carriers for span in spans)):
            buckets[anchor].append(index)
    for indexes in buckets.values():
        for position, i in enumerate(indexes):
            if i not in result:
                continue
            for j in indexes[position + 1:]:
                if j not in result:
                    continue
                left, right = result[i]["spans"], result[j]["spans"]
                if result[i].get("sums_coincident_pcm"):
                    break
                overlap_limit = limit
                if off_bed:
                    shorter_visit_total = min(sum(span.end - span.start for span in lane)
                                              for lane in (left, right))
                    overlap_limit = min(round(.10 * rate), shorter_visit_total // 100)
                overlap = mergeable_static_overlap(left, right, audio, overlap_limit)
                if overlap is not None and (overlap > 0 or off_bed):
                    ordered = sorted(left + right, key=lambda span: span.start)
                    result[i] = dict(result[i], spans=ordered,
                                     identity_source=("coincident_static_continuation" if off_bed
                                                      else "coincident_bed_pcm_sum"),
                                     sums_coincident_pcm=overlap > 0)
                    del result[j]
    if off_bed:
        return list(result.values())
    # Reuse the same PCM path for neighboring static lanes. Keep both sources
    # near the same 9.1.6 point and limit the movement of any existing anchor.
    eligible = {index for indexes in buckets.values() for index in indexes}
    nearby = [index for index in result if index in eligible
              and not result[index].get("sums_coincident_pcm")]
    proposals = []
    for offset, i in enumerate(nearby):
        first = result[i]["spans"]
        original = first[0].position
        for j in nearby[offset + 1:]:
            second = result[j]["spans"]
            other = second[0].position
            separation = float(np.linalg.norm(np.subtract(original, other)))
            if not 1e-6 < separation <= .065 or not shared_object_bed_position(original, other):
                continue
            weights = [sum(np.square(audio[s.start:s.end, s.carrier], dtype=np.float64).sum()
                           for s in spans) for spans in (first, second)]
            if min(weights) <= 0:
                continue
            blend = float(np.clip(weights[1] / sum(weights), .35, .65))
            anchor = tuple(float(x) for x in (1 - blend) * np.asarray(original) + blend * np.asarray(other))
            bed_point, _ = object_bed_location(anchor)
            observed = {span.end_position for span in first + second if span.end_position is not None}
            if any(object_bed_location(point)[0] != bed_point
                   or object_bed_location(point)[1] > OBJECT_BED_RADIUS
                   or np.linalg.norm(np.subtract(point, anchor)) > .18
                   or point[0] * anchor[0] < -1e-12 for point in observed):
                continue
            maximum_overlap = min(round(15 * rate), *(sum(s.end - s.start for s in spans) // 4
                                                      for spans in (first, second)))
            overlap = mergeable_static_overlap(first, second, audio, maximum_overlap)
            if overlap is not None and overlap > 0:
                proposals.append((separation, overlap, i, j, anchor))
    used = set()
    for _, _, i, j, anchor in sorted(proposals):
        if i in used or j in used:
            continue
        ordered = sorted(result[i]["spans"] + result[j]["spans"], key=lambda span: span.start)
        result[i] = dict(result[i], spans=[replace(span, position=anchor) for span in ordered],
                         identity_source="nearby_bed_pcm_sum", sums_coincident_pcm=True)
        del result[j]
        used.update((i, j))
    return list(result.values())


def consolidate_bed_clusters(groups, audio, neutral_carriers):
    """Combine static lanes clustered around the same 9.1.6 position."""
    buckets = defaultdict(list)
    result = dict(enumerate(groups))
    for index, group in result.items():
        if group["kind"] != "static" or group.get("input_id"):
            continue
        spans = group["spans"]
        location, distance = object_bed_location(spans[0].position)
        if (distance <= OBJECT_BED_RADIUS
                and all(span.carrier in neutral_carriers for span in spans)):
            buckets[location].append((distance, index))

    def has_headroom(spans):
        # A lane may already sum several Elements. Verify their total, not
        # just pairs of visits. Reject any repeated use of the same sample.
        active = set()
        edges = sorted((frame, starts, index) for index, span in enumerate(spans)
                       for frame, starts in ((span.start, True), (span.end, False)))
        previous = edges[0][0]
        for frame, starts, index in edges:
            if frame > previous and len(active) > 1:
                for lo in range(previous, frame, 65536):
                    hi = min(lo + 65536, frame)
                    signal = audio[lo:hi, list(active)].sum(axis=1, dtype=np.float64)
                    if np.max(np.abs(signal)) >= .9999:
                        return False
            carrier = spans[index].carrier
            if starts:
                if carrier in active:
                    return False
                active.add(carrier)
            else:
                active.remove(carrier)
            previous = frame
        return True

    def cluster_anchor(spans, bed, anchors):
        weights = Counter()
        for span in spans:
            if span.end_position is not None:
                signal = audio[span.start:span.end, span.carrier]
                weights[span.end_position] += float(np.square(signal, dtype=np.float64).sum())
        if weights.total() <= 0:
            return None
        positions = np.asarray(list(weights))
        energy = np.asarray(list(weights.values()))
        centre = np.average(positions, weights=energy, axis=0)
        # Test positions near the speaker, including points toward the
        # largest offsets. Enforce the displacement limit at the actual
        # exported anchor rather than measuring it from the nominal speaker.
        farthest = positions[np.argsort(np.linalg.norm(positions - bed, axis=1))[-4:]]
        choices = []
        for target in (bed, centre, *anchors, *farthest):
            direction = target - bed
            direction *= min(1., .045 / max(float(np.linalg.norm(direction)), 1e-12))
            for fraction in (1., .75, .5, .25):
                fixed = bed + direction * fraction
                distances = np.linalg.norm(positions - fixed, axis=1)
                if distances.max() <= OBJECT_BED_RADIUS + 1e-8:
                    choices.append((float(np.square(distances) @ energy), tuple(fixed)))
        return min(choices)[1] if choices else None

    for location, lanes in buckets.items():
        lanes.sort()
        distance, receiver = lanes[0]
        if distance > .045:
            continue
        bed = OBJECT_BED_916[location]
        receiver_anchor = result[receiver]["spans"][0].position
        for _, donor in lanes[1:]:
            left = result[receiver]["spans"]
            right = result[donor]["spans"]
            anchors = (left[0].position, right[0].position)
            donor_anchor = right[0].position
            if np.linalg.norm(np.subtract(receiver_anchor, donor_anchor)) > .16:
                continue
            combined = sorted(left + right, key=lambda span: span.start)
            observed = {span.end_position for span in combined if span.end_position is not None}
            if (not observed or (min(point[0] for point in observed) < -1e-6
                                 and max(point[0] for point in observed) > 1e-6)
                    or any(object_bed_location(point)[0] != location for point in observed)):
                continue
            fixed = cluster_anchor(combined, bed, anchors)
            if fixed is None or not has_headroom(combined):
                continue
            result[receiver] = dict(result[receiver],
                                    spans=[replace(span, position=fixed) for span in combined],
                                    identity_source="same_bed_cluster_pcm_sum",
                                    sums_coincident_pcm=True)
            del result[donor]
    return list(result.values())


def reconnect_unallocated_static(groups, stationary, resolution, rate, *, object_bed=False,
                                group_visits=False, audio=None):
    """Keep unallocated stationary visits that continue an existing object."""
    occupied = defaultdict(list)
    for group in groups:
        for span in group["spans"]:
            occupied[span.carrier].append((span.start, span.end))
    for intervals in occupied.values():
        intervals.sort()
    overflow = []
    for span in stationary:
        for start, end in subtract(span.start, span.end, occupied[span.carrier]):
            fragment = replace(span, start=start, end=end)
            previous = overflow[-1]["spans"] if overflow else []
            if (group_visits and previous and previous[-1].carrier == span.carrier
                    and previous[-1].end == start
                    and shared_object_bed_position(span.end_position, previous[0].position)):
                previous.append(fragment)
            else:
                overflow.append({"kind": "static", "spans": [fragment]})
    return (repack_static_lanes(groups, resolution, rate, reconnect=True, overflow=overflow,
                                carrier_runs=object_bed, object_bed=object_bed, audio=audio)
            if overflow else groups)


def reconnect_static_motion_leadins(groups, unresolved, runs, claimed, audio, rate, resolution,
                                    *, object_bed=False):
    """Reconnect fixed plateaus at either edge of an unresolved motion candidate."""
    starts = [[start for start, _, _ in carrier] for carrier in runs]
    static_endpoints, static_starts = defaultdict(set), defaultdict(set)
    for group in groups:
        if group["kind"] != "static" or group.get("input_id"):
            continue
        for span in group["spans"]:
            if span.end_position is not None:
                static_endpoints[span.carrier, span.end].add(span.end_position)
                static_starts[span.carrier, span.start].add(span.end_position)

    def matches(boundaries, key, point):
        positions = boundaries.get(key, ())
        return point in positions or (object_bed and any(
            shared_object_bed_position(position, point) for position in positions))
    leads = {}
    for span in unresolved:
        carrier = span.carrier
        index = bisect_right(starts[carrier], span.start) - 1
        protected = claimed.get(carrier, ())
        if index >= 0:
            start, stop, position = runs[carrier][index]
            interior_start = start < span.start or (object_bed and start == span.start)
            if (interior_start and span.start < stop < span.end and position == span.position
                    and matches(static_endpoints, (carrier, span.start), position)
                    and not any(lo < stop and span.start < hi for lo, hi in protected)):
                for lo, hi in active_intervals(audio[:, carrier], span.start, stop, rate):
                    if lo == span.start:
                        leads[carrier, lo, hi] = Span(carrier, lo, hi, position, position)
                        break
        index = bisect_right(starts[carrier], span.end - 1) - 1
        if index >= 0:
            start, stop, position = runs[carrier][index]
            interior_end = span.end < stop or (object_bed and span.end == stop)
            if (span.start < start < span.end and interior_end and position == span.end_position
                    and matches(static_starts, (carrier, span.end), position)
                    and not any(lo < span.end and start < hi for lo, hi in protected)):
                for lo, hi in active_intervals(audio[:, carrier], start, span.end, rate):
                    if hi == span.end:
                        leads[carrier, lo, hi] = Span(carrier, lo, hi, position, position)
                        break
    return reconnect_unallocated_static(groups, leads.values(), resolution, rate, object_bed=object_bed)


def reconnect_bracketed_static(groups, resolution, rate, *, max_seconds=.25, object_bed=False):
    """Rejoin short runs split across nearby static tracks on one carrier."""
    axis_limit = np.where(resolution > 0, 2 * resolution, .065) + 2e-5
    lanes = {index: list(group["spans"]) for index, group in enumerate(groups)
             if group["kind"] == "static" and not group.get("input_id")}
    by_carrier = defaultdict(list)
    for index, spans in lanes.items():
        for span in spans:
            by_carrier[span.carrier].append((span.start, index, span))

    candidates = []
    for visits in by_carrier.values():
        visits.sort(key=lambda row: row[0])
        runs = []
        for _, index, span in visits:
            if runs and runs[-1][0] == index and runs[-1][1][-1].end == span.start:
                runs[-1][1].append(span)
            else:
                runs.append((index, [span]))
        max_frames = round(max_seconds * rate)
        for i, (receiver, left) in enumerate(runs):
            start = cursor = left[-1].end
            donors = defaultdict(list)
            j = i + 1
            while j < len(runs):
                owner, spans = runs[j]
                if spans[0].start != cursor or cursor - start > max_frames:
                    break
                if owner == receiver:
                    if donors:
                        candidates.append((receiver, dict(donors), left[-1], spans[0]))
                    break
                donors[owner].extend(spans)
                cursor = spans[-1].end
                j += 1

    changed = set()
    def episode_count(spans):
        return bool(spans) + sum(a.end != b.start for a, b in zip(spans, spans[1:]))

    for receiver, donors, left, right in candidates:
        destination = lanes[receiver]
        start, stop = left.end, right.start
        if left not in destination or right not in destination:
            continue
        if any(not set(spans).issubset(lanes[owner]) for owner, spans in donors.items()):
            continue
        if any(s.start < stop and start < s.end for s in destination):
            continue
        anchor = destination[0].position
        middle = [span for spans in donors.values() for span in spans]
        points = [s.end_position for s in destination + middle if s.end_position is not None]
        xyz = np.asarray(points)
        if xyz[:, 0].min() < -1e-6 and xyz[:, 0].max() > 1e-6:
            continue
        offsets = np.abs(xyz - anchor)
        if object_bed:
            if (left.end_position is None or right.end_position is None
                    or not all(shared_object_bed_position(s.end_position, anchor)
                               for s in [left, *middle, right] if s.end_position is not None)):
                continue
        elif np.any(offsets > axis_limit) or np.any(np.linalg.norm(offsets, axis=1) > STATIC_MERGE_DIAMETER):
            continue
        remaining = {}
        for owner, spans in donors.items():
            moved = set(spans)
            remaining[owner] = [span for span in lanes[owner] if span not in moved]
        # The receiver loses one discontinuity. Reject a move that creates
        # enough discontinuities among the donors to offset that gain.
        if sum(episode_count(spans) - episode_count(lanes[owner])
               for owner, spans in remaining.items()) >= 1:
            continue
        lanes.update(remaining)
        lanes[receiver] = sorted(destination + [replace(s, position=anchor) for s in middle],
                                 key=lambda s: s.start)
        changed.add(receiver)
        changed.update(donors)

    return [dict(group, spans=lanes[index], identity_source="bracketed_static_continuation")
            if index in changed else group
            for index, group in enumerate(groups) if index not in changed or lanes[index]]


def nearby_gap_spans(runs, index, previous, following, axis_limit, *, object_bed=False,
                     max_distance=STATIC_MERGE_DIAMETER):
    """Return a sample-aligned bridge only when all observations support the anchor."""
    if previous.end_position is None or following.end_position is None:
        return []
    anchor = following.position
    low_x = min(anchor[0], previous.end_position[0], following.end_position[0])
    high_x = max(anchor[0], previous.end_position[0], following.end_position[0])

    def nearby(point):
        if object_bed:
            return shared_object_bed_position(point, anchor)
        offset = np.abs(np.subtract(point, anchor))
        return (np.all(offset <= axis_limit)
                and np.linalg.norm(offset) <= max_distance)

    if not nearby(previous.end_position) or not nearby(following.end_position):
        return []
    cursor = previous.end
    stop = following.start
    bridge = []
    while index < len(runs):
        run_start, run_end, point = runs[index]
        low_x, high_x = min(low_x, point[0]), max(high_x, point[0])
        if (not run_start <= cursor < run_end or not nearby(point)
                or (low_x < -1e-6 and high_x > 1e-6)):
            break
        end = min(stop, run_end)
        bridge.append(Span(following.carrier, cursor, end, following.position, point))
        if end == stop:
            return bridge
        cursor = end
        index += 1
    return []


def bridge_static_gaps(groups, runs, claimed, rate, *, max_seconds=.25, audio=None,
                       resolution=None, object_bed=False):
    """Keep short pauses on an established lane and preserve carrier ownership."""
    occupied = defaultdict(list)
    for group in groups:
        for span in group["spans"]:
            occupied[span.carrier].append((span.start, span.end))
    run_starts = [[start for start, _, _ in carrier] for carrier in runs]
    axis_limit = (np.where(resolution > 0, 2 * resolution, .065) + 2e-5
                  if resolution is not None else None)
    bridged = 0
    for group in groups:
        if group["kind"] != "static" or group.get("input_id"):
            continue
        contiguous = []
        for span in sorted(group["spans"], key=lambda item: item.start):
            previous = contiguous[-1] if contiguous else None
            carrier = span.carrier
            if previous is None or previous.carrier != carrier:
                contiguous.append(span)
                continue
            lo, hi = previous.end, span.start
            near_bed = (object_bed and previous.end_position is not None
                        and span.end_position is not None
                        and shared_object_bed_position(previous.end_position, span.position)
                        and shared_object_bed_position(span.end_position, span.position))
            maximum_gap = round((OBJECT_BED_MAX_GAP_SECONDS if near_bed else max_seconds) * rate)
            if near_bed and previous.end_position == span.end_position == span.position:
                maximum_gap = round(OBJECT_BED_BRACKET_SECONDS * rate)
            if (0 < hi - lo <= maximum_gap
                    and not any(a < hi and lo < b for a, b in claimed[carrier])
                    and not any(a < hi and lo < b for a, b in occupied[carrier])):
                if audio is not None and not np.any(audio[lo:hi, carrier]):
                    # Keep separate provenance for the two observations. The
                    # intervening interval is exact silence in source PCM.
                    contiguous.append(Span(carrier, lo, hi, span.position, None))
                    contiguous.append(span)
                    occupied[carrier].append((lo, hi))
                    bridged += 1
                    continue
                index = bisect_right(run_starts[carrier], lo) - 1
                if index >= 0:
                    start, end, position = runs[carrier][index]
                    if (start <= lo and hi <= end
                            and position == span.position == span.end_position == previous.end_position):
                        occupied[carrier].append((lo, hi))
                        contiguous[-1] = replace(previous, end=span.end)
                        bridged += 1
                        continue
                    if axis_limit is not None and hi - lo <= round(max_seconds * rate):
                        bridge = nearby_gap_spans(runs[carrier], index, previous, span, axis_limit)
                    else:
                        bridge = []
                    if not bridge and near_bed:
                        bridge = nearby_gap_spans(
                            runs[carrier], index, previous, span, axis_limit, object_bed=True)
                    if bridge:
                        contiguous.extend(bridge)
                        occupied[carrier].append((lo, hi))
                        bridged += 1
            contiguous.append(span)
        group["spans"] = contiguous
    return bridged


def is_short_isolated_object(group, rate, blocks):
    """A brief inferred event can stay on its original carrier in integrated exports."""
    if group.get("input_id") or group.get("motion_links"):
        return False
    if group["kind"] == "dynamic" and group["identity_source"] not in {
        "continuous_carrier_motion", "sustained_carrier_motion",
    }:
        return False
    spans = group["spans"]
    if (spans[-1].end - spans[0].start >= round(INTEGRATED_MIN_ISOLATED_SECONDS * rate)
            or any(a.end != b.start or a.carrier != b.carrier for a, b in zip(spans, spans[1:]))):
        return False
    if group["kind"] == "static":
        return all(s.end_position is not None
                   and shared_object_bed_position(s.end_position, spans[0].position)
                   for s in spans)
    first, last = spans[0], spans[-1]
    observed = [(max(first.start, lo), min(last.end, hi), position)
                for lo, hi, position in blocks[first.carrier]
                if lo < last.end and first.start < hi]
    # A sweep between speakers can stay close to the layout throughout
    # without behaving like a brief visit to one speaker.
    return (sum(hi - lo for lo, hi, _ in observed) == last.end - first.start
            and all(shared_object_bed_position(position, first.position)
                    for _, _, position in observed))


def refine_static_anchors(groups, audio):
    """Choose one observed coordinate that minimizes audible position error."""
    result = []
    for group in groups:
        spans = group["spans"]
        if group["kind"] != "static" or group.get("input_id"):
            result.append(group)
            continue
        anchor = spans[0].position
        positions = list(dict.fromkeys(s.end_position for s in spans if s.end_position is not None))
        if len(positions) < 2:
            result.append(group)
            continue
        original = np.linalg.norm(np.subtract(positions, anchor), axis=1)
        if original.max() <= 1e-6:
            result.append(group)
            continue
        energy = Counter()
        for span in spans:
            if span.end_position is not None:
                pcm = audio[span.start:span.end, span.carrier]
                energy[span.end_position] += float(np.square(pcm, dtype=np.float64).sum())
        weights = np.array([energy[p] for p in positions])
        best_error = float(np.square(original) @ weights)
        best = anchor
        for point in positions:
            if point == anchor:
                continue
            if point[0] * anchor[0] < -1e-12:
                continue
            distance = np.linalg.norm(np.subtract(positions, point), axis=1)
            if distance.max() > original.max() + 1e-8:
                continue
            # Preserve the stricter limits outside the 9.1.6 neighborhood.
            if any(d > max(STATIC_MERGE_DIAMETER, old) + 1e-8
                   and not shared_object_bed_position(position, point)
                   for position, d, old in zip(positions, distance, original)):
                continue
            error = float(np.square(distance) @ weights)
            if error < best_error:
                best, best_error = point, error
        if best != anchor:
            group = dict(group, spans=[replace(span, position=best) for span in spans])
        result.append(group)
    return result


def consolidate_disjoint_bed_edges(groups, audio):
    """Use one fixed anchor where neighboring lanes straddle a bed radius."""
    lanes = {
        index: group for index, group in enumerate(groups)
        if group["kind"] == "static" and not group.get("input_id")
        and not group.get("sums_coincident_pcm")
        and object_bed_location(group["spans"][0].position)[1] <= OBJECT_BED_RADIUS
    }
    removed = set()
    for i, first in lanes.items():
        if i in removed:
            continue
        left = first["spans"]
        a = left[0].position
        speaker, _ = object_bed_location(a)
        for j in range(i + 1, len(groups)):
            if j not in lanes or j in removed:
                continue
            right = lanes[j]["spans"]
            b = right[0].position
            if a == b or not shared_object_bed_position(a, b):
                continue
            combined = sorted(left + right, key=lambda span: span.start)
            if any(s.end > t.start for s, t in zip(combined, combined[1:])):
                continue
            weights = Counter()
            for spans in (left, right):
                lane_energy = Counter()
                for span in spans:
                    signal = audio[span.start:span.end, span.carrier]
                    lane_energy[span.end_position] += float(np.square(signal, dtype=np.float64).sum())
                if (lane_energy.total() <= 0
                        or any(point is None or object_bed_location(point)[0] != speaker
                               for point in lane_energy)
                        or sum(energy for point, energy in lane_energy.items()
                               if object_bed_location(point)[1] <= OBJECT_BED_RADIUS + .02)
                        < .95 * lane_energy.total()):
                    break
                weights.update(lane_energy)
            else:
                points = np.asarray(list(weights))
                if points[:, 0].min() < -1e-6 and points[:, 0].max() > 1e-6:
                    continue
                energy = np.asarray(list(weights.values()))
                options = []
                for fraction in (.25, .375, .5, .625, .75):
                    anchor = (1 - fraction) * np.asarray(a) + fraction * np.asarray(b)
                    distance = np.linalg.norm(points - anchor, axis=1)
                    if distance.max() <= .10:
                        options.append((float(np.square(distance) @ energy), tuple(anchor)))
                if options:
                    _, anchor = min(options)
                    lanes[i] = dict(first, spans=[replace(s, position=anchor) for s in combined],
                                    identity_source="disjoint_bed_edge_continuation")
                    removed.add(j)
                    break
    return [lanes.get(i, group) for i, group in enumerate(groups) if i not in removed]


def spatial_mixture_intervals(blocks, audio, rate):
    """Flag sustained carrier mixtures corroborated by two independent neighbors."""
    if len(blocks) < 3:
        return {}
    window = max(1, round(.128 * rate))
    starts = [[row[0] for row in carrier] for carrier in blocks]
    active = {}
    held = defaultdict(list)
    for start in range(0, len(audio) - window + 1, window):
        stop = start + window
        midpoint = (start + stop) // 2
        positions = {}
        for carrier, rows in enumerate(blocks):
            index = bisect_right(starts[carrier], midpoint) - 1
            if index >= 0 and rows[index][0] <= midpoint < rows[index][1]:
                positions[carrier] = rows[index][2]
        current = {}
        if len(positions) >= 3:
            xyz = np.asarray(list(positions.values()))
            indices = list(positions)
            distances = np.linalg.norm(xyz[:, None] - xyz[None, :], axis=2)
            pcm = audio[start:stop].astype(np.float64, copy=True)
            pcm -= pcm.mean(axis=0)
            gram = pcm.T @ pcm
            energy = np.diag(gram)
            for i, target in enumerate(indices):
                if energy[target] < window * 1e-8:
                    continue
                neighbors = [index for j, index in enumerate(indices)
                             if j != i and distances[i, j] <= .35
                             and energy[index] > window * 1e-8]
                for j, left in enumerate(neighbors):
                    for right in neighbors[j + 1:]:
                        aa, bb = energy[left], energy[right]
                        ab = gram[left, right]
                        ax, bx = gram[left, target], gram[right, target]
                        det = aa * bb - ab * ab
                        if det < .64 * aa * bb or max(ax * ax / aa, bx * bx / bb) > .90 * energy[target]:
                            continue
                        gains = np.array([(bb * ax - ab * bx) / det,
                                          (aa * bx - ab * ax) / det])
                        if (np.any(gains <= 0) or (gains * gains * [aa, bb]).min() < .08 * energy[target]
                                or gains @ [ax, bx] < .98 * energy[target]):
                            continue
                        key = (target, left, right)
                        old_start, old_gains = active.get(key, (start, gains))
                        if np.any(np.abs(gains - old_gains) > .20 * old_gains):
                            if start - old_start >= 3 * window:
                                held[target].append((old_start, start))
                            old_start, old_gains = start, gains
                        current[key] = old_start, old_gains
        for key, (old_start, _) in active.items():
            if key not in current and start - old_start >= 3 * window:
                held[key[0]].append((old_start, start))
        active = current
    stop = len(audio) // window * window
    for key, (old_start, _) in active.items():
        if stop - old_start >= 3 * window:
            held[key[0]].append((old_start, stop))

    # Multiple pairs can explain the same samples. Record each portion once.
    for index, spans in held.items():
        merged = []
        for start, end in sorted(spans):
            if merged and start <= merged[-1][1]:
                merged[-1] = merged[-1][0], max(end, merged[-1][1])
            else:
                merged.append((start, end))
        held[index] = merged
    return held


def _separate_adm_static_groups(groups, tracks, budget):
    """Keep inferred static stems within one source Object, even after late joins."""
    result = []
    available = budget - len(groups)
    for group in groups:
        if group["kind"] != "static" or group.get("input_id"):
            result.append(group)
            continue
        by_object = defaultdict(list)
        for span in group["spans"]:
            by_object[tracks[span.carrier]["original_adm_object_id"]].append(span)
        if len(by_object) == 1:
            result.append(group)
            continue
        if len(by_object) - 1 > available:
            # Unallocated audio stays on its own carrier with its original automation.
            available += 1
            continue
        available -= len(by_object) - 1
        for spans in by_object.values():
            dwell = Counter()
            for span in spans:
                dwell[span.end_position or span.position] += span.end - span.start
            anchor = dwell.most_common(1)[0][0]
            result.append({"kind": "static", "identity_source": "adm_object_position",
                           "spans": [replace(span, position=anchor) for span in spans]})
    return result


def object_plan(tracks, audio, rate, controls, limit, *, integrated=False, neutral_carriers=(),
                preserved_carriers=(), embedded_adm=False):
    frames = len(audio)
    blocks = [list(observed_blocks(track, frames, rate)) for track in tracks]
    confirmed, claimed, ambiguities = confirmed_associations(controls, blocks, frames)
    # Keep original fixed Objects out of all inferred joins, including late PCM sums.
    for index in preserved_carriers:
        blocks[index] = []
    runs = [merge_runs(carrier) for carrier in blocks]
    resolution = spatial_resolution(blocks)
    common = programme_common_mode(audio, rate)
    spatial_mixtures = spatial_mixture_intervals(blocks, audio, rate)
    for carrier, intervals in spatial_mixtures.items():
        claimed[carrier].extend(intervals)
    motion = []
    periodic = []
    unassigned_motion = defaultdict(list)
    for index, carrier in enumerate(blocks):
        ordinary = estimate_motion(index, carrier, resolution, rate)
        accepted = []
        for span in periodic_motion(index, carrier, resolution, rate):
            if (any(lo < span.end and span.start < hi for lo, hi in claimed[index])
                    or any(s.start < span.end and span.start < s.end
                           and not (span.start <= s.start and s.end <= span.end) for s in ordinary)
                    or not np.any(audio[span.start:span.end, index])):
                continue
            accepted.append(span)
            periodic.append({"kind": "dynamic", "identity_source": "periodic_carrier_motion",
                             "spans": [span]})
            claimed[index].append((span.start, span.end))
        for span in ordinary:
            if any(s.start <= span.start and span.end <= s.end for s in accepted):
                continue
            if any(a < span.end and span.start < b for a, b in claimed[index]):
                unassigned_motion[index].extend(
                    subtract(span.start, span.end, sorted(claimed[index]))
                )
                continue
            # Neighboring motion paths can share a boundary block. Assign it once.
            start = max(span.start, motion[-1].end if motion and motion[-1].carrier == index else 0)
            if start < span.end and np.any(audio[start:span.end, index]):
                motion.append(Span(index, start, span.end, span.position, span.end_position,
                                   span.end_direction, span.start_direction,
                                   span.motion_density, span.travelled_distance))
    for carrier, intervals in unassigned_motion.items():
        claimed[carrier].extend(intervals)
    dynamic_candidates = link_motion(sorted(motion, key=lambda row: row.start), audio, rate, common,
                                     resolution, runs, claimed)
    for group in dynamic_candidates:
        for link in group.get("motion_links", []):
            for carrier, start, end in link.get("unassigned_overlap", ()):
                claimed[carrier].append((start, end))
    dynamic_candidates = link_repeated_motion(dynamic_candidates, blocks, audio, rate, common, resolution)
    sparse_motion = paired_sparse_motion(dynamic_candidates, runs, audio, rate, common, resolution, claimed)
    for index, span in sparse_motion.items():
        dynamic_candidates[index].update(spans=[span], identity_source="paired_sparse_motion")
    spatial_step = float(np.linalg.norm(resolution))
    def sustained_motion(span):
        seconds = (span.end - span.start) / rate
        if seconds < 2.5 or span.travelled_distance < 8 * spatial_step:
            return False
        displacement = float(np.linalg.norm(np.subtract(span.position, span.end_position)))
        return ((span.motion_density >= .15 and displacement >= .7 * span.travelled_distance)
                or (span.motion_density >= .45 and span.travelled_distance >= .4 * seconds))

    sustained = [group for group in dynamic_candidates if len(group["spans"]) == 1
                 and sustained_motion(group["spans"][0])]
    sustained_ids = {id(group) for group in sustained}
    for group in sustained:
        if group["identity_source"] == "continuous_carrier_motion":
            group["identity_source"] = "sustained_carrier_motion"
    dynamic = periodic + [group for index, group in enumerate(dynamic_candidates)
               if index in sparse_motion or id(group) in sustained_ids or len(group["spans"]) > 1 or any(
                   span.end - span.start >= round(.75 * rate)
                   and span.motion_density >= .75
                   and span.travelled_distance >= 4 * spatial_step
                   for span in group["spans"])]
    occupied = [list(claimed[index]) for index in range(len(blocks))]
    for group in dynamic:
        for span in group["spans"]:
            occupied[span.carrier].append((span.start, span.end))
    short_sweeps = []
    slow_sweeps = []
    for index, carrier in enumerate(blocks):
        for span in estimate_motion(index, carrier, resolution, rate, minimum_seconds=.30):
            if (.30 * rate <= span.end - span.start < .75 * rate
                    and span.motion_density >= .72
                    and np.linalg.norm(np.subtract(span.end_position, span.position)) >= 4 * spatial_step):
                short_sweeps.append(span)
        for span in estimate_motion(index, carrier, resolution, rate, lattice_pause=True):
            if (span.end - span.start >= 2.5 * rate and span.motion_density < .2
                  and np.linalg.norm(np.subtract(span.end_position, span.position))
                  >= max(.85 * span.travelled_distance, 5 * spatial_step)):
                slow_sweeps.append(span)
    mirrored = []
    pairs = ([(pair, "mirrored_short_carrier_motion")
              for pair in mirrored_motion(short_sweeps, blocks, resolution, rate)]
             + [(pair, "mirrored_slow_carrier_motion")
                for pair in mirrored_motion(slow_sweeps, blocks, resolution, rate)])
    for pair, identity in pairs:
        if any(any(a < s.end and s.start < b for a, b in occupied[s.carrier])
               or not np.any(audio[s.start:s.end, s.carrier]) for s in pair):
            continue
        for span in pair:
            mirrored.append({"kind": "dynamic", "identity_source": identity,
                             "spans": [span]})
            occupied[span.carrier].append((span.start, span.end))
            claimed[span.carrier].append((span.start, span.end))
    dynamic.extend(mirrored)
    accepted_motion = {id(group) for group in dynamic}
    unresolved = []
    for group in dynamic_candidates:
        if id(group) in accepted_motion:
            for span in group["spans"]:
                claimed[span.carrier].append((span.start, span.end))
        else:
            unresolved.extend(group["spans"])
    leadin_protected = {i: tuple(spans) for i, spans in claimed.items()}
    for span in unresolved:
        claimed[span.carrier].append((span.start, span.end))

    stationary = []
    corrected = 0
    for index, carrier in enumerate(runs):
        signal = audio[:, index]
        protected = sorted(claimed[index])
        anchors = jitter_anchors(carrier, signal, rate, common, resolution, protected)
        for i, (lo, hi, position) in enumerate(carrier):
            anchor = anchors.get(i, position)
            for start, end in subtract(lo, hi, protected):
                for onset, offset in active_intervals(signal, start, end, rate):
                    stationary.append(Span(index, onset, offset, anchor, position))
                    corrected += anchor != position

    static = static_groups(stationary, resolution, rate)
    # Residual carriers contain any source audio not allocated above. Reserve
    # space up front and leave overflow in a mixed carrier with full metadata.
    budget = limit - len(tracks)
    if len(confirmed) > budget:
        raise ValueError(f"对象上限为 {limit}，解码器明确识别的对象与残余轨合计需要 "
                         f"{len(confirmed) + len(tracks)} 个名额。")
    def energy(group):
        return sum(float(np.square(audio[s.start:s.end, s.carrier], dtype=np.float64).sum())
                   for s in group["spans"])

    def duration(group):
        return sum(s.end - s.start for s in group["spans"])
    # A chain with identity evidence survives ahead of isolated motion.
    # When slots run out, compare isolated hypotheses with static recoveries
    # by attributable PCM energy. Unselected motion retains its source
    # automation and PCM in the residual and remains protected above.
    separately_supported = sustained_ids | {id(group) for group in periodic + mirrored}
    linked_motion = [g for g in dynamic if g.get("motion_links") or id(g) in separately_supported]
    linked_motion.sort(key=lambda g: (-duration(g), g["spans"][0].start))
    priority = {id(group) for group in linked_motion}
    isolated = [g for g in dynamic if id(g) not in priority]
    original_static = exact_static_lanes(stationary, round(.35 * rate))
    remaining = sorted(isolated + original_static, key=lambda g: (
        -energy(g), g["kind"] != "dynamic", -duration(g), g["spans"][0].start))
    budgeted = (linked_motion + remaining)[:budget - len(confirmed)]
    static_count = sum(g["kind"] == "static" for g in budgeted)
    motion_groups = confirmed + [g for g in budgeted if g["kind"] == "dynamic"]

    def allocate(ranked_static):
        selected = motion_groups + ranked_static[:static_count]
        before_repacking = len(selected)
        selected = repack_static_lanes(selected, resolution, rate)
        selected = repack_static_lanes(selected, resolution, rate, reconnect=True)
        selected = repack_static_lanes(selected, resolution, rate)
        selected_frames = sum(duration(group) for group in selected)
        if ranked_static[static_count:]:
            selected = repack_static_lanes(selected, resolution, rate, reconnect=True,
                                           overflow=ranked_static[static_count:])
        selected = reconnect_unallocated_static(selected, stationary, resolution, rate)
        selected = repack_static_lanes(selected, resolution, rate, reconnect=True, carrier_runs=True)
        overflow_frames_rejoined = sum(duration(group) for group in selected) - selected_frames
        selected = merge_disjoint_static_tracks(selected, resolution)
        selected = reconnect_bracketed_static(
            selected, resolution, rate, max_seconds=.5 if integrated else .25)
        before_leadins = sum(duration(group) for group in selected)
        selected = reconnect_static_motion_leadins(
            selected, unresolved, runs, leadin_protected, audio, rate, resolution)
        leadin_frames = sum(duration(group) for group in selected) - before_leadins
        return selected, before_repacking, overflow_frames_rejoined, leadin_frames

    ranked_static = prioritize_static_groups(static, energy, resolution)
    allocation = allocate(ranked_static)
    compact_motion_rebalanced = False
    if integrated and limit == COMPACT_OBJECT_LIMIT and not static_count and ranked_static:
        original_motion = motion_groups
        # Brief inferred sweeps can fill the entire budget even when a
        # sustained fixed lane contains much more audible PCM. Keep repeated,
        # periodic and mirrored motion ahead of this competition.
        strong = [g for g in linked_motion if duration(g) >= round(5 * rate)
                  or g["identity_source"] not in {
                      "sustained_carrier_motion", "continuous_carrier_motion"}]
        strong_ids = {id(g) for g in strong}
        contested = [g for g in dynamic if id(g) not in strong_ids] + ranked_static
        scored = sorted(contested, key=lambda g: -energy(g))
        alternative = (strong + scored)[:budget - len(confirmed)]
        static_count = sum(g["kind"] == "static" for g in alternative)
        if static_count:
            motion_groups = confirmed + [g for g in alternative if g["kind"] == "dynamic"]
            alternate_rank = [g for g in alternative if g["kind"] == "static"]
            picked = {id(g) for g in alternate_rank}
            alternate_rank += [g for g in ranked_static if id(g) not in picked]
            replacement = allocate(alternate_rank)
            if (sum(energy(g) for g in replacement[0]) >= sum(energy(g) for g in allocation[0])
                    and sum(duration(g) for g in replacement[0]) >= sum(duration(g) for g in allocation[0])):
                allocation, ranked_static = replacement, alternate_rank
                compact_motion_rebalanced = True
            else:
                motion_groups, static_count = original_motion, 0
    continuity_selected = False
    off_bed_selected = False
    if limit == COMPACT_OBJECT_LIMIT:
        alternate_ranks = [(False, prioritize_static_groups(static, energy, resolution, continuity=True))]
        if integrated:
            # Consolidate compatible locations before spending slots. Keep the
            # original pool as a fallback when its PCM coverage is stronger.
            bed_pool = merge_disjoint_static_tracks(static, resolution, bed_only=True)
            alternate_ranks.extend((True, prioritize_static_groups(
                pool, energy, resolution, continuity=continuity, favor_off_bed=True))
                for pool in ([static, bed_pool] if len(bed_pool) < len(static) else [static])
                for continuity in (False, True))
        for favor_off_bed, alternate_rank in alternate_ranks:
            if alternate_rank == ranked_static:
                continue
            alternate = allocate(alternate_rank)

            def quality(groups):
                episodes = sum(
                    1 + sum(a.end != b.start for a, b in zip(group["spans"], group["spans"][1:]))
                    for group in groups if group["kind"] == "static")
                cuts = audible_owner_switches(groups, audio, rate) if integrated else episodes
                return cuts, episodes, sum(energy(g) for g in groups), sum(duration(g) for g in groups)

            cuts, episodes, recovered_energy, recovered_frames = quality(allocation[0])
            new_cuts, new_episodes, new_energy, new_frames = quality(alternate[0])
            improved = ((new_cuts, new_episodes) < (cuts, episodes)
                        and new_energy >= recovered_energy and new_frames >= recovered_frames)
            if favor_off_bed:
                def off_bed_anchors(groups):
                    return {g["spans"][0].position for g in groups if g["kind"] == "static"
                            and object_bed_location(g["spans"][0].position)[1] > OBJECT_BED_RADIUS}

                # More energy at a duplicate position cannot replace an
                # established position elsewhere in the room.
                alternate_anchors = off_bed_anchors(alternate[0])
                if any(not any(anchor[0] * point[0] >= 0
                               and np.linalg.norm(np.subtract(anchor, point)) <= STATIC_MERGE_DIAMETER
                               for point in alternate_anchors)
                       for anchor in off_bed_anchors(allocation[0])):
                    continue

                def off_bed_energy(groups):
                    return sum(energy(g) * off_bed_support(g) for g in groups if g["kind"] == "static")

                spatial_gain = off_bed_energy(alternate[0]) > off_bed_energy(allocation[0])
                similar_coverage = (new_energy >= .99 * recovered_energy
                                    and new_frames >= .99 * recovered_frames)
                smoother = (new_cuts < cuts and new_episodes <= episodes
                            and new_energy >= recovered_energy)
                improved |= (spatial_gain and (new_cuts, new_episodes) <= (cuts, episodes)
                             and (similar_coverage or (smoother and new_frames >= .9 * recovered_frames)))
            if len(alternate[0]) <= len(allocation[0]) and improved:
                allocation, ranked_static = alternate, alternate_rank
                continuity_selected = True
                off_bed_selected = favor_off_bed
    selected, before_repacking, overflow_frames_rejoined, leadin_frames = allocation
    before_consolidation = len(selected)
    selected = consolidate_static_seams(selected, resolution)
    seam_merges = before_consolidation - len(selected)
    bed_merges = 0
    if integrated:
        before_bed = len(selected)
        selected = merge_disjoint_static_tracks(selected, resolution, favor_object_bed=True)
        selected = repack_static_lanes(selected, resolution, rate, carrier_runs=True, object_bed=True)
        selected = repack_static_lanes(selected, resolution, rate, reconnect=True,
                                       carrier_runs=True, object_bed=True)
        before_bed_rejoins = sum(duration(group) for group in selected)
        selected = reconnect_unallocated_static(selected, stationary, resolution, rate, object_bed=True)
        selected = reconnect_unallocated_static(selected, stationary, resolution, rate, object_bed=True,
                                                group_visits=True, audio=audio)
        overflow_frames_rejoined += sum(duration(group) for group in selected) - before_bed_rejoins
        before_leadins = sum(duration(group) for group in selected)
        selected = reconnect_static_motion_leadins(
            selected, unresolved, runs, leadin_protected, audio, rate, resolution, object_bed=True)
        leadin_frames += sum(duration(group) for group in selected) - before_leadins
        bed_merges = before_bed - len(selected)
    consolidated = len(selected)
    static_gaps_bridged = bridge_static_gaps(
        selected, runs, claimed, rate, max_seconds=.5 if integrated else .25, audio=audio,
        resolution=resolution, object_bed=integrated)
    if integrated:
        selected = reconnect_bracketed_static(
            selected, resolution, rate, max_seconds=OBJECT_BED_BRACKET_SECONDS, object_bed=True)
        before_final_merge = len(selected)
        selected = merge_disjoint_static_tracks(selected, resolution, favor_object_bed=True)
        bed_merges += before_final_merge - len(selected)
    brief = []
    collision_frames = 0
    stitched_merges = 0
    quiet_extensions = 0
    motion_restart_merges = 0
    observed_motion_merges = 0
    repeated_sequence_merges = 0
    short_repeat_merges = 0
    coincident_pcm_merges = 0
    overlapping_bed_gaps = 0
    clustered_bed_merges = 0
    short_same_lane_joins = 0
    if integrated:
        selected, observed_motion_merges = join_observed_motion_turnarounds(selected, audio, rate)
        linked = link_truncated_motion_repeats(selected, blocks, audio, rate, common, resolution)
        motion_restart_merges = len(selected) - len(linked)
        selected, repeated_sequence_merges = join_repeated_sweep_sequences(linked, audio, rate)
        short_candidates = [group for group in selected if group["kind"] == "dynamic"
                            and not group.get("input_id") and not group.get("motion_links")]
        short_merged = link_repeated_motion(short_candidates, blocks, audio, rate, common,
                                            resolution, short=True)
        short_repeat_merges = len(short_candidates) - len(short_merged)
        if short_repeat_merges:
            replacements = {span: group for group in short_merged for span in group["spans"]}
            updated, seen = [], set()
            for group in selected:
                if group["kind"] == "dynamic" and len(group["spans"]) == 1:
                    group = replacements.get(group["spans"][0], group)
                if id(group) not in seen:
                    updated.append(group)
                    seen.add(id(group))
            selected = updated
        candidate = stitch_audible_bed_visits(selected, audio, rate)
        if audible_owner_switches(candidate, audio, rate) < audible_owner_switches(selected, audio, rate):
            stitched_merges = len(selected) - len(candidate)
            selected = candidate
        brief = [group for group in selected if is_short_isolated_object(group, rate, blocks)]
        brief_ids = {id(group) for group in brief}
        selected = [group for group in selected if id(group) not in brief_ids]
        selected = refine_static_anchors(selected, audio)
        candidate, extensions = extend_bed_visits_to_quiet_boundaries(
            selected, runs, claimed, audio, rate)
        if extensions and audible_owner_switches(candidate, audio, rate) < (
                audible_owner_switches(selected, audio, rate)):
            selected, quiet_extensions = candidate, extensions
        candidate, candidate_collision = consolidate_coincident_static(selected, rate, audio=audio)
        if len(candidate) < len(selected) and audible_owner_switches(candidate, audio, rate) <= (
                audible_owner_switches(selected, audio, rate)):
            selected, collision_frames = candidate, candidate_collision
        if neutral_carriers:
            candidate = sum_coincident_bed_lanes(selected, audio, rate, neutral_carriers)
            coincident_pcm_merges = len(selected) - len(candidate)
            selected = candidate
            selected, overlapping_bed_gaps = join_overlapping_static_gaps(
                selected, runs, claimed, audio, rate, neutral_carriers)
            selected, short_same_lane_joins = join_overlapping_static_gaps(
                selected, runs, claimed, audio, rate, neutral_carriers, same_lane=True)
            clustered = consolidate_bed_clusters(selected, audio, neutral_carriers)
            clustered_bed_merges = len(selected) - len(clustered)
            if clustered_bed_merges:
                selected, extra_joins = join_overlapping_static_gaps(
                    clustered, runs, claimed, audio, rate, neutral_carriers, same_lane=True)
                short_same_lane_joins += extra_joins
    cut_impulses = []
    coincident_off_bed_merges = 0
    disjoint_bed_edge_merges = 0
    if integrated and neutral_carriers:
        candidate, extensions = extend_bed_visits_to_quiet_boundaries(
            selected, runs, claimed, audio, rate, neutral_carriers=neutral_carriers)
        if extensions and audible_owner_switches(candidate, audio, rate) < (
                audible_owner_switches(selected, audio, rate)):
            selected = candidate
            quiet_extensions += extensions
        selected, cut_impulses = reduce_static_cut_impulses(selected, audio, rate, neutral_carriers)
        merged = sum_coincident_bed_lanes(selected, audio, rate, neutral_carriers, off_bed=True)
        coincident_off_bed_merges = len(selected) - len(merged)
        selected = merged
        merged = consolidate_disjoint_bed_edges(selected, audio)
        disjoint_bed_edge_merges = len(selected) - len(merged)
        selected = merged
    if spatial_mixtures:
        # Consolidation is allowed to reconnect visits, but must never absorb
        # a protected mixture. Explicit decoder associations take precedence.
        guarded = []
        for group in selected:
            if group.get("input_id"):
                guarded.append(group)
                continue
            spans = [replace(span, start=start, end=end)
                     for span in group["spans"]
                     for start, end in subtract(span.start, span.end,
                                                spatial_mixtures.get(span.carrier, ()))]
            if spans:
                guarded.append(dict(group, spans=spans))
        selected = guarded
    if embedded_adm:
        selected = _separate_adm_static_groups(selected, tracks, budget)
    selected_motion_spans = {span for group in selected if group["kind"] == "dynamic"
                             for span in group["spans"]}
    recovered_static = [group for group in selected if group["kind"] == "static"]
    short_visits = sum(span.end - span.start < round(.35 * rate)
                       for group in recovered_static for span in group["spans"])
    nearby_spans = sum(span.end_position is not None and span.position != span.end_position
                       for group in recovered_static for span in group["spans"])
    report = {"motion_hypotheses": len(dynamic_candidates) + len(periodic) + len(mirrored),
              "detected_dynamic_tracks": len(dynamic),
              "periodic_motion_candidates": len(periodic),
              "sustained_motion_candidates": len(sustained),
              "mirrored_short_motion_candidates": sum(
                  group["identity_source"] == "mirrored_short_carrier_motion" for group in mirrored),
              "mirrored_slow_motion_candidates": sum(
                  group["identity_source"] == "mirrored_slow_carrier_motion" for group in mirrored),
              "paired_sparse_motion_candidates": len(sparse_motion),
              "unresolved_motion_kept_in_residual": len(dynamic_candidates) + len(periodic) + len(mirrored) - len(dynamic),
              "protected_unassigned_motion_frames": sum(
                  end - start for intervals in unassigned_motion.values() for start, end in intervals
              ),
              "static_candidates": len(static), "short_static_visits_recovered": short_visits,
              "static_spans_locked_to_nearby_anchor": nearby_spans,
              "static_merge_max_xyz_diameter": STATIC_MERGE_DIAMETER,
              "static_candidates_reduced": len(original_static) - len(static),
              "static_tracks_merged": before_repacking - consolidated,
              "static_tracks_consolidated_at_pcm_seams": seam_merges,
              "static_tracks_consolidated_near_object_bed": bed_merges,
              "static_gaps_bridged": static_gaps_bridged,
              "static_tracks_merged_at_audible_bed_seams": stitched_merges,
              "static_bed_edits_moved_to_quiet_boundaries": quiet_extensions,
              "motion_objects_merged_after_matching_restart": motion_restart_merges,
              "motion_objects_merged_at_turnarounds": observed_motion_merges,
              "motion_objects_merged_in_repeated_sequences": repeated_sequence_merges,
              "short_repeated_motion_objects_merged": short_repeat_merges,
              "coincident_static_collision_frames_kept_on_carrier": collision_frames,
              "coincident_bed_pcm_objects_merged": coincident_pcm_merges,
              "overlapping_bed_gaps_rejoined": overlapping_bed_gaps,
              "clustered_bed_objects_merged": clustered_bed_merges,
              "coincident_off_bed_objects_merged": coincident_off_bed_merges,
              "disjoint_bed_edge_objects_merged": disjoint_bed_edge_merges,
              "short_same_lane_gaps_rejoined": short_same_lane_joins,
              "nearby_bed_pcm_objects_merged": sum(
                  group["identity_source"] == "nearby_bed_pcm_sum"
                  for group in selected if group.get("sums_coincident_pcm")),
              "audible_carrier_owner_switches": audible_owner_switches(selected, audio, rate),
              "static_cuts_moved_to_lower_amplitude": len(cut_impulses),
              "adjusted_static_cut_peak_before": max((before for before, _ in cut_impulses), default=0.),
              "adjusted_static_cut_peak_after": max((after for _, after in cut_impulses), default=0.),
              "short_isolated_objects_kept_on_carrier": dict(Counter(g["kind"] for g in brief)),
              "overflow_static_frames_rejoined": overflow_frames_rejoined,
              "compact_continuity_selected": continuity_selected,
              "compact_off_bed_priority_selected": off_bed_selected,
              "compact_motion_rebalanced": compact_motion_rebalanced,
              "static_motion_leadin_frames_rejoined": leadin_frames,
              "accepted_motion_links": dict(Counter(
                  link["rule"] for group in selected for link in group.get("motion_links", [])
              )),
              "decoder_identified_objects": len(confirmed), "one_step_jitter_corrections": corrected,
              "unresolved_decoder_overlaps": ambiguities,
              "spatial_mixture_protected_frames": sum(
                  end - start for intervals in spatial_mixtures.values() for start, end in intervals
              ),
              "controls_present": sorted(controls), "motion_protection_minimum_seconds": .45,
              "single_visit_motion_gate": {"minimum_seconds": .75, "minimum_change_density": .75,
                                            "minimum_travel_in_lattice_steps": 4},
              "dynamic_budget_overflow": len(dynamic) - sum(all(span in selected_motion_spans for span in g["spans"]) for g in dynamic),
              "measured_axis_steps": resolution.tolist(), "budget_overflow": len(confirmed + dynamic + static) - len(selected),
              "unassigned_audio": "mixed carrier residual with original automation"}
    return selected, report


def make_manifest(groups, rate, frames, report, audio):
    stems = []
    for group in groups:
        spans = sorted(group["spans"], key=lambda span: span.start)
        timing = [[span.start / rate, span.end / rate] for span in spans]
        elements = [f"element_{span.carrier + 1:02d}" for span in spans]
        # Include an audio digest for inferred identities, so coincident
        # independent Objects are distinguished without carrier numbering.
        identity = group.get("input_id") or [group["kind"], spans[0].position,
                                              spans[0].start, spans[-1].end]
        digest = sha256(json.dumps(identity).encode())
        if not group.get("input_id"):
            for span in spans:
                digest.update(np.asarray(audio[span.start:span.end, span.carrier], dtype="<f4").tobytes())
        stable_id = "obj_" + digest.hexdigest()[:20]
        if any(stem["stable_object_id"] == stable_id for stem in stems):
            # Truly indistinguishable simultaneous contributions still retain
            # separate PCM lanes instead of adding or dropping either lane.
            suffix = 2
            while any(stem["stable_object_id"] == f"{stable_id}_{suffix}" for stem in stems):
                suffix += 1
            stable_id = f"{stable_id}_{suffix}"
        stems.append({"stable_object_id": stable_id, "object_kind": group["kind"],
                      "identity_source": group["identity_source"], "input_object_id": group.get("input_id"),
                      "identity_confidence": ("decoder_declared" if group.get("input_id")
                                              else "inferred_from_carrier_evidence"),
                      "motion_links": group.get("motion_links", []),
                      "sums_coincident_pcm": bool(group.get("sums_coincident_pcm")),
                      "audio_provenance": "decoded_carrier_pcm_partition",
                      "size_gain_provenance": "source_adm_when_present_otherwise_unknown",
                      "source_element_ids": list(dict.fromkeys(elements)), "span_elements": elements,
                      "spans": timing, "span_count": len(spans),
                      "spatial_anchor": spans[0].position if group["kind"] == "static" else None,
                      "_span_positions": [[interval, span.position] for interval, span in zip(timing, spans)],
                      "associations": [{"element": el, "start_frame": s.start, "end_frame": s.end,
                                        "observed_position": s.end_position if group["kind"] == "static" else s.position,
                                        "position_status": ("inferred_fixed_anchor"
                                                            if group["kind"] == "static" and s.end_position is not None
                                                            and s.position != s.end_position else "observed_or_unknown")}
                                       for el, s in zip(elements, spans)]})
    return {"format": "jotr-object-recovery-v1", "sample_rate": rate, "frame_count": frames,
            "stems": stems, "recovery": report}


def residual_activity(groups, audio, rate):
    """Locate nonzero residual PCM on each Element after allocating the stems."""
    owned = defaultdict(list)
    for group in groups:
        for span in group["spans"]:
            owned[span.carrier].append((span.start, span.end))
    return {
        f"element_{index + 1:02d}": [
            [a, b]
            for lo, hi in subtract(0, len(audio), sorted(owned[index]))
            for a, b in active_intervals(signal, lo, hi, rate)
        ]
        for index, signal in enumerate(audio.T)
    }


def recover_objects(source, directory, *, metadata=None, object_limit=108, progress=None,
                    integrated=False):
    source, directory = Path(source), Path(directory)
    progress = progress or (lambda stage: None)
    progress("read")
    info = sf.info(source)
    if info.subtype not in ("PCM_16", "PCM_24", "PCM_32"):
        raise ValueError("Recovery requires integer PCM")
    controls = read_controls(source, metadata, info.frames, info.samplerate)
    tracks = read_embedded_adm(source).get("element_tracks", [])
    if tracks:
        return _recover_positioned(source, directory, object_limit, info, controls, tracks,
                                   source, progress, integrated)
    from .recovery_input import wrap_positioned_pcm
    with TemporaryDirectory() as temporary:
        positioned = Path(temporary) / "positioned.wav"
        wrap_positioned_pcm(source, positioned, controls)
        tracks = read_embedded_adm(positioned)["element_tracks"]
        return _recover_positioned(positioned, directory, object_limit, info, controls, tracks,
                                   source, progress, integrated)


def write_recovered_stem(path, pcm, associations, columns):
    """Write the full timeline as PCM, leaving unassigned silence as sparse holes."""
    bits = int(pcm.subtype.split("_")[1])
    width = bits // 8
    data_size = pcm.frames * width
    padded_size = data_size + (data_size & 1)
    if padded_size + 36 > 0xffffffff:
        # libsndfile handles the large-file header and silence in this case.
        with sf.SoundFile(path, "w", samplerate=pcm.samplerate, channels=1,
                          format="RF64", subtype=pcm.subtype) as out:
            cursor = 0
            for item in associations:
                start, stop = item["start_frame"], item["end_frame"]
                column = columns[int(item["element"][-2:]) - 1]
                while cursor < start:
                    length = min(start - cursor, 65536)
                    out.write(np.zeros(length, dtype=np.int32))
                    cursor += length
                pcm.seek(start)
                while cursor < stop:
                    block = pcm.read(min(stop - cursor, 65536), dtype="int32", always_2d=True)
                    if not len(block):
                        raise ValueError("Unexpected end of source PCM")
                    out.write(block[:, column])
                    cursor += len(block)
            while cursor < pcm.frames:
                length = min(pcm.frames - cursor, 65536)
                out.write(np.zeros(length, dtype=np.int32))
                cursor += length
        return

    header = struct.pack("<4sI4s4sIHHIIHH4sI", b"RIFF", padded_size + 36, b"WAVE",
                         b"fmt ", 16, 1, 1, pcm.samplerate, pcm.samplerate * width,
                         width, bits, b"data", data_size)
    with path.open("wb") as out:
        out.write(header)
        for item in associations:
            start, stop = item["start_frame"], item["end_frame"]
            column = columns[int(item["element"][-2:]) - 1]
            pcm.seek(start)
            out.seek(len(header) + start * width)
            for cursor in range(start, stop, 65536):
                count = min(stop - cursor, 65536)
                block = pcm.read(count, dtype="int32", always_2d=True)
                if len(block) != count:
                    raise ValueError("Unexpected end of source PCM")
                samples = block[:, column]
                if bits == 16:
                    out.write((samples >> 16).astype("<i2").tobytes())
                elif bits == 24:
                    packed = np.empty((count, 3), dtype=np.uint8)
                    for byte in range(3):
                        packed[:, byte] = (samples >> (8 * (byte + 1))) & 0xff
                    out.write(packed.tobytes())
                else:
                    out.write(samples.astype("<i4", copy=False).tobytes())
        out.truncate(len(header) + padded_size)


def write_coincident_stem(path, pcm, associations, columns):
    """Write an exact integer sum while preserving per-carrier ownership."""
    bits = int(pcm.subtype.split("_")[1])
    container = "RF64" if pcm.frames * (bits // 8) + 64 >= 0xFFFFFFFF else "WAV"
    minimum, maximum = -(1 << 31), (1 << 31) - (1 << (32 - bits))
    with sf.SoundFile(path, "w", samplerate=pcm.samplerate, channels=1,
                      format=container, subtype=pcm.subtype) as out:
        pcm.seek(0)
        active = []
        next_visit = iter(associations)
        pending = next(next_visit, None)
        for offset in range(0, pcm.frames, 65536):
            source = pcm.read(min(65536, pcm.frames - offset), dtype="int32", always_2d=True)
            stop = offset + len(source)
            active = [span for span in active if span["end_frame"] > offset]
            while pending is not None and pending["start_frame"] < stop:
                active.append(pending)
                pending = next(next_visit, None)
            total = np.zeros(len(source), dtype=np.int64)
            for span in active:
                start = max(offset, span["start_frame"])
                end = min(stop, span["end_frame"])
                column = columns[int(span["element"][-2:]) - 1]
                total[start-offset:end-offset] += source[start-offset:end-offset, column]
            if np.any((total < minimum) | (total > maximum)):
                raise ValueError("Coincident Object PCM would clip")
            out.write(total.astype(np.int32))


def _recover_positioned(source, directory, object_limit, info, controls, tracks, original, progress, integrated):
    if not tracks or len({t["track_index"] for t in tracks}) != len(tracks):
        raise ValueError("Recovery requires discrete Elements mapped by ADM")
    if object_limit is None:
        object_limit = 65535
    if object_limit < len(tracks):
        raise ValueError("Object limit must include all residuals")
    columns = [t["track_index"] - 1 for t in tracks]
    audio = sf.read(source, dtype="float32", always_2d=True)[0][:, columns]
    progress("plan")
    # A PCM sidecar gets synthetic carrier IDs. Only embedded ADM declares Objects.
    fixed = coincident_fixed_tracks(tracks) if source == original else set()
    explicit = {row["element"] - 1 for row in controls.get("objectAssociations", [])}
    preserved = {i for i, track in enumerate(tracks)
                 if track["track_index"] in fixed and i not in explicit}
    neutral = neutral_object_carriers(source, tracks) if integrated else ()
    groups, report = object_plan(tracks, audio, info.samplerate, controls, object_limit,
                                 integrated=integrated, neutral_carriers=neutral,
                                 preserved_carriers=preserved, embedded_adm=source == original)
    manifest = make_manifest(groups, info.samplerate, info.frames, report, audio)
    manifest["preserved_elements"] = [f"element_{i + 1:02d}" for i in sorted(preserved)]
    manifest["export_mode"] = ("compact" if integrated and object_limit == COMPACT_OBJECT_LIMIT
                               else "integrated" if integrated else "detailed")
    manifest["object_limit"] = object_limit
    manifest["residual_activity_frames"] = residual_activity(groups, audio, info.samplerate)
    del audio
    directory.mkdir(parents=True, exist_ok=False)
    stem_dir = directory / "stems"
    stem_dir.mkdir()
    manifest["source"] = str(original.resolve())
    if controls:
        (directory / "oamd-controls.json").write_text(json.dumps(controls, indent=2))
    progress("stems")
    with sf.SoundFile(source) as pcm:
        for element in manifest["preserved_elements"]:
            write_recovered_stem(stem_dir / f"{element}.wav", pcm, [
                {"element": element, "start_frame": 0, "end_frame": info.frames}
            ], columns)
        for group in manifest["stems"]:
            path = stem_dir / f"{group['stable_object_id']}.wav"
            writer = write_coincident_stem if group["sums_coincident_pcm"] else write_recovered_stem
            writer(path, pcm, group["associations"], columns)
            group["audio_path"] = str(path.resolve())
    manifest_path = directory / "trajectory-stems.json"
    manifest_path.write_text(json.dumps(manifest, indent=2))
    output = directory / "重建.adm.wav"
    progress("write")
    result = rebuild_adm_with_merged_replace(source, manifest_path, output)
    from .adm_organize import remove_silent_object_tracks
    removed_silent = remove_silent_object_tracks(output)
    if removed_silent:
        provenance_path = Path(result["provenance_path"])
        provenance = json.loads(provenance_path.read_text())
        removed_rows = [row for row in provenance["objects"] + provenance["residuals"]
                        if row["output_adm_object_id"] in removed_silent]
        provenance["objects"] = [row for row in provenance["objects"]
                                 if row["output_adm_object_id"] not in removed_silent]
        provenance["residuals"] = [row for row in provenance["residuals"]
                                   if row["output_adm_object_id"] not in removed_silent]
        provenance["removed_silent_objects"] = removed_rows
        provenance["extra_object_count"] = len(provenance["objects"])
        provenance["residual_track_count"] = len(provenance["residuals"])
        pruned = validate_adm_bwf(output)
        provenance["channels"] = pruned["channels"]
        provenance["output_object_count"] = pruned["object_count"]
        provenance_path.write_text(json.dumps(provenance, ensure_ascii=False, indent=2))
        result["channels"] = pruned["channels"]
        result["adm_object_count"] = pruned["object_count"]
        result["unmodified_bed_count"] = pruned["bed_track_count"]
        result["merged_object_count"] = len(provenance["objects"])
        result["residual_track_count"] = len(provenance["residuals"])
        result["removed_silent_object_ids"] = removed_silent
    progress("validate")
    validation = validate_adm_bwf(output)
    if validation["valid"] and validation["object_count"] > object_limit:
        validation["valid"] = False
        validation["errors"].append(f"ADM 对象数 {validation['object_count']} 超过上限 {object_limit}。")
    (directory / "ADM结构校验.json").write_text(json.dumps(validation, indent=2))
    if not validation["valid"] or result["residual_clipped_samples"]:
        raise ValueError(f"Rebuilt ADM failed validation: {validation['errors']}")
    return result | {"manifest": str(manifest_path), "recovery": report,
                     "emitted_by_kind": dict(Counter(group["kind"] for group in groups))}
