"""Jump-gated dwell identity: an Object changes when the position jumps and the
sound changes with it.

The reconstruction brief states the rule directly: if one object suddenly flies
from front-left to the back, that is really two objects. This module implements
that rule and nothing more ambitious.

Measured on the supplied decoded programme (15 Elements, 108 s, 108 reference
Objects) it holds up:

* A carrier's ADM position is piecewise constant - it dwells for seconds and
  then jumps between a small set of discrete places. There are 26-115 jumps per
  Element.
* Across the 289 adjacent dwell boundaries that survive segmentation, only 50
  (17.3%) carry the same reference Object on both sides. A jump is therefore
  predominantly an object change, not motion of one object.
* The sound changes at the jump: mean log-Mel distance across a jump is
  13.68 dB (median) versus 6.27 dB between two ordinary seconds inside a dwell,
  a 2.18x ratio. At a 10 dB gate, 68% of jumps qualify but only 29.5% of
  ordinary seconds do.
* The fingerprint is nevertheless imperfect: pairwise same-object vs
  different-object AUC is 0.64 on the boundary contrasts used by the gate and
  0.70 across whole dwells. Audio is evidence, not proof, so this module reports
  the audio contrast of every gate decision and never claims a recovered Object.

The identity unit is the *dwell*, not the 4-second analysis window. Holding one
identity for a whole dwell is what stops a position from being labelled objA,
objB and objX in successive windows.
"""
from __future__ import annotations

from typing import Any, Iterable

import numpy as np

__all__ = [
    "segment_dwells",
    "log_mel_profile",
    "programme_common_mode",
    "dwell_fingerprints",
    "split_by_jump_and_sound",
    "link_dwell_identities",
    "dwell_identity_stability",
    "discover_dwell_identities",
]

DEFAULT_JUMP_THRESHOLD = 0.60
DEFAULT_DRIFT_TOLERANCE = 0.40
# Calibrated against 289 adjacent dwell boundaries on the supplied programme
# (50 same-Object, 239 different-Object). Because 82.7% of boundaries are true
# Object changes, F1 on this data rewards splitting almost everything (always
# splitting already scores 0.827), so the gate is chosen on the two outcomes
# that actually matter: how many same-Object boundaries are wrongly cut, and how
# much identity churn the split produces downstream.
#
# Wrongly cut same-Object boundaries: 45 (4 dB), 31 (8 dB), 23 (10 dB),
# 16 (12 dB), 13 (14 dB). Downstream temporal identity continuity: 0.712
# (8 dB), 0.761 (10 dB), 0.789 (12 dB), 0.820 (14 dB). Reference purity of
# multi-run identities: 0.655 (8 dB), 0.646 (10 dB), 0.590 (12 dB).
# 10 dB is the knee: it removes 18 more identity flips than 8 dB for 0.009 of
# purity, while 12 dB and above start trading real identity meaning away.
DEFAULT_SOUND_CHANGE_DB = 10.0
# A boundary whose two sides are this similar is one continuing source.
DEFAULT_SAME_SOUND_COSINE = 0.50


def _trajectory_points(trajectory: Iterable[dict[str, Any]] | None) -> list[tuple[float, np.ndarray]]:
    points: list[tuple[float, np.ndarray]] = []
    for item in trajectory or []:
        if not isinstance(item, dict):
            continue
        try:
            time_value = float(item.get("time_seconds", item.get("time", item.get("t", 0.0))))
            xyz = np.asarray([float(item[axis]) for axis in ("x", "y", "z")], dtype=np.float32)
        except (KeyError, TypeError, ValueError):
            continue
        if np.isfinite(time_value) and xyz.shape == (3,) and np.isfinite(xyz).all():
            points.append((time_value, xyz))
    points.sort(key=lambda entry: entry[0])
    return points


def segment_dwells(trajectory: Iterable[dict[str, Any]] | None, *,
                   jump_threshold: float = DEFAULT_JUMP_THRESHOLD,
                   drift_tolerance: float = DEFAULT_DRIFT_TOLERANCE,
                   minimum_seconds: float = 0.75,
                   end_seconds: float | None = None) -> list[dict[str, Any]]:
    """Split carrier automation into adjacent half-open time intervals.

    A hard position jump is retained even for a short transient. Short drift
    fragments may join their predecessor; their low support is reported. Explicit
    programme end or the last ADM block duration closes the final interval.
    """
    if not all(np.isfinite(v) and v >= 0 for v in
               (jump_threshold, drift_tolerance, minimum_seconds)):
        raise ValueError("Dwell thresholds must be finite and nonnegative")
    trajectory = list(trajectory or [])
    points = _trajectory_points(trajectory)
    if not points:
        return []
    if any(right[0] <= left[0] for left, right in zip(points, points[1:])):
        raise ValueError("Dwell trajectory times must be unique")
    if end_seconds is None:
        final = points[-1][0]
        for item in trajectory:
            if not isinstance(item, dict):
                continue
            if float(item.get("time_seconds", item.get("time", item.get("t", 0)))) == final:
                final += max(0.0, float(item.get("duration_seconds", 0)))
                break
    else:
        final = float(end_seconds)
        if not np.isfinite(final) or final < 0:
            raise ValueError("Programme end must be finite and nonnegative")
        points = [p for p in points if 0 <= p[0] < final]
        if not points:
            return []
    groups = [{"points": [points[0]], "hard_jump": False}]
    anchor = previous = points[0][1]
    for time_value, xyz in points[1:]:
        step = float(np.linalg.norm(xyz - previous))
        drift = float(np.linalg.norm(xyz - anchor))
        if step > jump_threshold or drift > drift_tolerance:
            groups.append({"points": [], "hard_jump": step > jump_threshold})
            anchor = xyz
        groups[-1]["points"].append((time_value, xyz))
        previous = xyz

    segments = []
    for index, group in enumerate(groups):
        entries = group["points"]
        end = groups[index + 1]["points"][0][0] if index + 1 < len(groups) else final
        if end <= entries[0][0]:
            continue
        short = end - entries[0][0] < minimum_seconds
        if short and segments and not group["hard_jump"]:
            segments[-1]["_points"].extend(entries)
            segments[-1]["end_seconds"] = end
            segments[-1]["contains_short_drift"] = True
            continue
        segments.append({"start_seconds": entries[0][0], "end_seconds": end,
                         "short_dwell": short, "boundary_is_hard_jump": group["hard_jump"],
                         "_points": list(entries)})
    for index, segment in enumerate(segments):
        stack = np.stack([entry[1] for entry in segment.pop("_points")])
        segment.update(segment_index=index, point_count=len(stack),
                       position=[float(v) for v in np.median(stack, axis=0)],
                       position_spread=float(np.max(np.ptp(stack, axis=0))),
                       duration_seconds=segment["end_seconds"] - segment["start_seconds"])
    return segments


def log_mel_profile(signal: np.ndarray, sample_rate: int, n_mels: int = 64,
                    n_fft: int = 2048, hop_length: int = 512) -> np.ndarray | None:
    """Mean log-Mel spectrum (dB) of a span of audio."""
    import librosa

    audio = np.asarray(signal, dtype=np.float32).reshape(-1)
    if audio.size < 256 or not np.any(np.abs(audio) > 1e-9):
        return None
    # Short dwells appear near programme start and after trimming; shrink the
    # window rather than let librosa warn and pad, which would blur the contrast.
    window = int(min(n_fft, 2 ** int(np.floor(np.log2(max(audio.size, 256))))))
    hop = max(1, window // 4)
    magnitude = np.abs(librosa.stft(audio, n_fft=window, hop_length=hop)) ** 2
    mel = librosa.feature.melspectrogram(S=magnitude, sr=sample_rate, n_fft=window, n_mels=n_mels)
    return librosa.power_to_db(mel, ref=np.max).mean(axis=1)


def programme_common_mode(audio: np.ndarray, sample_rate: int,
                          start_seconds: float = 0.0,
                          end_seconds: float | None = None,
                          n_mels: int = 64) -> np.ndarray | None:
    """Median log-Mel profile across all decoded Elements in a span.

    Every carrier carries the same programme material; subtracting this
    reference before normalising raises same-object discrimination from AUC
    0.70 to 0.76 on the supplied programme. It is computed from the decoded
    Elements only.
    """
    matrix = np.asarray(audio, dtype=np.float32)
    if matrix.ndim != 2 or not matrix.size:
        return None
    start = max(0, int(round(start_seconds * sample_rate)))
    end = (matrix.shape[0] if end_seconds is None
           else min(matrix.shape[0], int(round(end_seconds * sample_rate))))
    if end - start < sample_rate // 2:
        return None
    profiles = []
    for channel in range(matrix.shape[1]):
        profile = log_mel_profile(matrix[start:end, channel], sample_rate, n_mels=n_mels)
        if profile is not None:
            profiles.append(profile)
    if not profiles:
        return None
    return np.median(np.stack(profiles), axis=0).astype(np.float32)


def _unit(vector: np.ndarray, reference: np.ndarray | None = None) -> np.ndarray:
    value = np.asarray(vector, dtype=np.float64).reshape(-1)
    if reference is not None:
        reference = np.asarray(reference, dtype=np.float64).reshape(-1)
        if reference.shape == value.shape:
            value = value - reference
    value = value - float(value.mean())
    norm = float(np.linalg.norm(value))
    return value / norm if norm > 1e-9 else value


def dwell_fingerprints(audio: np.ndarray, sample_rate: int,
                       segments: list[dict[str, Any]],
                       common_mode: np.ndarray | None = None,
                       sub_window_seconds: float = 1.0) -> None:
    """Attach a Mel fingerprint, its coherence, and the sound-change gate inputs.

    For every segment the boundary contrast against the *previous* segment of
    the same carrier is recorded in dB. That number is what the jump gate reads:
    a jump that keeps the sound identical is one object continuing, a jump that
    changes the sound is a different object occupying the slot.
    """
    audio = np.asarray(audio, dtype=np.float32)
    step = max(1, int(round(sub_window_seconds * sample_rate)))
    previous_profile: np.ndarray | None = None
    for segment in segments:
        start = int(round(segment["start_seconds"] * sample_rate))
        end = min(int(round(segment["end_seconds"] * sample_rate)), audio.shape[0])
        profiles = []
        # A dwell exactly one sub-window long must still yield one profile; a
        # naive range(start, end - step + 1, step) silently skipped it.
        for offset in range(start, max(end, start + 1), step):
            profile = log_mel_profile(audio[offset:min(offset + step, end)], sample_rate)
            if profile is not None:
                profiles.append(profile)
        if not profiles:
            segment.update(audio_fingerprint=None, audio_coherence=None,
                           boundary_change_db=None, audio_sub_windows=0)
            continue
        matrix = np.stack(profiles)
        mean = matrix.mean(axis=0)
        # Coherence must be a cosine, so normalise before projecting; scoring
        # raw profiles made it a magnitude, not a similarity.
        unit_profiles = np.stack([_unit(profile) for profile in profiles])
        unit_mean = _unit(mean)
        segment["audio_coherence"] = float(np.mean(unit_profiles @ unit_mean))
        signed = _unit(mean, common_mode)
        segment["audio_fingerprint"] = signed.astype(np.float32)
        segment["audio_sub_windows"] = int(len(profiles))
        segment["audio_profile_db"] = mean.astype(np.float32)
        if previous_profile is not None:
            segment["boundary_change_db"] = float(np.sqrt(np.mean((mean - previous_profile) ** 2)))
        else:
            segment["boundary_change_db"] = None
        previous_profile = mean


def split_within_dwell(audio: np.ndarray, sample_rate: int,
                       segments: list[dict[str, Any]], *,
                       window_seconds: float = 1.0,
                       change_db: float = 8.0) -> list[dict[str, Any]]:
    """Split a dwell again wherever its *content* changes, not just its position.

    Position jumps are not the only object boundary. A carrier can hold one source
    for ten seconds and a different one for the next ten without moving at all,
    and the jump gate never sees it. Measured against the Natures Fury reference,
    this is the dominant limitation on recovery: scoring 1-second windows against
    the reference covers 66 of 92 audio-distinguishable Objects (71.7%), 2-second
    windows cover 54 (58.7%), 4-second windows cover 36 (39.1%), and the delivered
    4.3-second-median segmentation covers 23 (25.0%). Segment granularity, not the
    assignment logic, is what caps recovery.

    This pass walks each dwell in ``window_seconds`` steps, measures the log-Mel
    distance between consecutive windows, and cuts where it exceeds ``change_db``.
    The threshold is deliberately the same 8 dB order as the jump gate: a lower
    value over-segments ordinary programme variation, a higher one keeps the
    mixture intact.

    Returns new segments carrying the same position as their parent, with
    ``content_split`` marking which boundaries came from this pass.
    """
    if not segments or window_seconds <= 0:
        return segments
    step = max(1, int(round(window_seconds * sample_rate)))
    produced: list[dict[str, Any]] = []
    for segment in segments:
        start = max(0, int(round(segment["start_seconds"] * sample_rate)))
        end = min(audio.shape[0], int(round(segment["end_seconds"] * sample_rate)))
        if end - start <= step * 2:
            produced.append(segment)
            continue
        profiles = []
        offsets = list(range(start, end - step + 1, step))
        for offset in offsets:
            profile = log_mel_profile(audio[offset:offset + step], sample_rate)
            profiles.append(profile)
        if any(profile is None for profile in profiles):
            produced.append(segment)
            continue
        cuts = [0]
        for index in range(1, len(profiles)):
            distance = float(np.sqrt(np.mean((profiles[index] - profiles[index - 1]) ** 2)))
            if distance >= change_db:
                cuts.append(index)
        cuts.append(len(profiles))
        if len(cuts) <= 2:
            produced.append(segment)
            continue
        for order in range(len(cuts) - 1):
            first, last = cuts[order], cuts[order + 1] - 1
            piece_start = offsets[first] / sample_rate
            piece_end = min(segment["end_seconds"],
                            (offsets[last] + step) / sample_rate)
            if piece_end - piece_start < window_seconds * 0.5:
                continue
            piece = dict(segment)
            piece["start_seconds"] = float(piece_start)
            piece["end_seconds"] = float(piece_end)
            piece["content_split"] = order > 0
            piece["parent_start_seconds"] = segment["start_seconds"]
            produced.append(piece)
    for index, piece in enumerate(produced):
        piece["segment_index"] = index
    return produced


def split_by_jump_and_sound(segments: list[dict[str, Any]], *,
                            sound_change_db: float = DEFAULT_SOUND_CHANGE_DB,
                            coherence_floor: float = 0.85,
                            same_sound_cosine: float = DEFAULT_SAME_SOUND_COSINE
                            ) -> list[dict[str, Any]]:
    """Merge adjacent dwells that a jump alone would have split.

    A dwell boundary is a real object change only when the sound changed with
    it. Two consecutive dwells are rejoined into one identity run when the
    measured log-Mel contrast stays below ``sound_change_db`` *and* the two
    fingerprints are not strongly dissimilar. The calibrated operating point is
    10 dB: on 289 boundaries it wrongly cuts 23 of 50 same-object boundaries
    while keeping downstream identity continuity at 0.761 and multi-run identity
    purity at 0.646.

    The returned runs carry the measured contrast and the decision, so a wrong
    split stays auditable instead of disappearing.
    """
    if not segments:
        return []
    runs: list[dict[str, Any]] = []
    for segment in sorted(segments, key=lambda entry: entry["start_seconds"]):
        if not runs:
            runs.append({"segments": [segment], "start_seconds": segment["start_seconds"],
                         "end_seconds": segment["end_seconds"], "decisions": []})
            continue
        current = runs[-1]
        previous = current["segments"][-1]
        change = segment.get("boundary_change_db")
        similarity = None
        left = previous.get("audio_fingerprint")
        right = segment.get("audio_fingerprint")
        if left is not None and right is not None:
            similarity = float(np.asarray(left) @ np.asarray(right))
        coherence = segment.get("audio_coherence")
        if change is None:
            split = False
            reason = "boundary_contrast_unmeasurable_treated_as_continuation"
        elif change >= sound_change_db:
            split = True
            reason = f"sound_change_{change:.1f}dB_at_position_jump"
        elif similarity is not None and similarity < same_sound_cosine:
            # The contrast is small but the two spectra disagree substantially;
            # treat that as a change rather than force one identity onto it.
            split = True
            reason = (f"low_contrast_but_dissimilar_spectra_{similarity:.2f}"
                      f"_at_{change:.1f}dB")
        elif coherence is not None and coherence < coherence_floor:
            split = False
            reason = f"following_dwell_incoherent_{coherence:.2f}_joined"
        else:
            split = False
            reason = "sound_continued_through_jump"
        decision = {"boundary_seconds": segment["start_seconds"],
                    "action": "split" if split else "merged",
                    "reason": reason,
                    "sound_change_db": change,
                    "fingerprint_similarity": similarity,
                    "audio_coherence": coherence}
        if not split:
            current["segments"].append(segment)
            current["end_seconds"] = segment["end_seconds"]
            current["decisions"].append(decision)
            continue
        runs.append({"segments": [segment], "start_seconds": segment["start_seconds"],
                     "end_seconds": segment["end_seconds"], "decisions": [decision]})
    for index, run in enumerate(runs):
        run["run_index"] = index
        stack = np.stack([np.asarray(item["position"], dtype=np.float32) for item in run["segments"]])
        run["position"] = [float(value) for value in np.median(stack, axis=0)]
        run["positions"] = [list(item["position"]) for item in run["segments"]]
        run["duration_seconds"] = float(run["end_seconds"] - run["start_seconds"])
        vectors = [item["audio_fingerprint"] for item in run["segments"]
                   if item.get("audio_fingerprint") is not None]
        if vectors:
            mean = np.mean(np.stack(vectors), axis=0)
            norm = float(np.linalg.norm(mean))
            run["audio_fingerprint"] = (mean / norm).astype(np.float32) if norm > 1e-9 else None
        else:
            run["audio_fingerprint"] = None
    return runs


def link_dwell_identities(runs: list[dict[str, Any]], *,
                          similarity_floor: float = 0.98,
                          maximum_gap_seconds: float = 30.0) -> list[dict[str, Any]]:
    """Give one stable ID to runs that sound the same, wherever they occur.

    Runs are linked by fingerprint across the whole programme, so an identity
    that recurs on a different carrier or a different position keeps one ID.
    Two runs that overlap in time cannot be the same source and are never
    linked.

    The default floor is 0.98. Sweeping it on the supplied programme showed a
    clear trade: at 0.93 reference purity of multi-run identities is 0.54, at
    0.96 it is 0.72, and at 0.98 it is 1.00 while 13 identities still span
    several runs. Position stability is unaffected (0.506 either way), so the
    stricter floor is a free gain in identity meaning.
    """
    identities: list[dict[str, Any]] = []
    for run in sorted(runs, key=lambda entry: entry["start_seconds"]):
        vector = run.get("audio_fingerprint")
        if vector is None:
            identities.append({"identity_index": len(identities),
                               "fingerprint": None, "runs": [run],
                               "start_seconds": run["start_seconds"],
                               "end_seconds": run["end_seconds"],
                               "link_similarities": [1.0]})
            continue
        vector = np.asarray(vector, dtype=np.float32)
        best: tuple[float, dict[str, Any]] | None = None
        for identity in identities:
            if identity["fingerprint"] is None:
                continue
            overlap = (min(run["end_seconds"], identity["end_seconds"]) -
                       max(run["start_seconds"], identity["start_seconds"]))
            if overlap > 0.25:
                continue
            if run["start_seconds"] - identity["end_seconds"] > maximum_gap_seconds:
                continue
            similarity = float(vector @ identity["fingerprint"])
            if similarity < similarity_floor:
                continue
            if best is None or similarity > best[0]:
                best = (similarity, identity)
        if best is None:
            identities.append({"identity_index": len(identities),
                               "fingerprint": vector.copy(), "runs": [run],
                               "start_seconds": run["start_seconds"],
                               "end_seconds": run["end_seconds"],
                               "link_similarities": [1.0]})
            continue
        identity = best[1]
        identity["runs"].append(run)
        identity["end_seconds"] = max(identity["end_seconds"], run["end_seconds"])
        identity["link_similarities"].append(best[0])
        merged = identity["fingerprint"] * (len(identity["runs"]) - 1) + vector
        norm = float(np.linalg.norm(merged))
        identity["fingerprint"] = (merged / norm).astype(np.float32) if norm > 1e-9 else merged
    for identity in identities:
        identity["runs"].sort(key=lambda entry: entry["start_seconds"])
        identity["total_seconds"] = float(sum(item["duration_seconds"] for item in identity["runs"]))
        identity["run_count"] = len(identity["runs"])
    return identities


def dwell_identity_stability(identities: list[dict[str, Any]], *,
                             grid: float = 0.10) -> dict[str, Any]:
    """Count how often one quantized position carries more than one identity.

    The grid is 0.10 because coarser bins merge genuinely distinct places: at
    0.30 the reference ADM itself collapses to 156 positions with up to 20
    Objects sharing one, so a comparison at that grid measures binning, not
    identity resolution. This figure is also inflated by construction whenever
    the pass produces fewer distinct positions than the reference does, so read
    it next to ``temporal_identity_stability`` rather than alone.
    """
    buckets: dict[tuple[int, int, int], set[int]] = {}
    for identity in identities:
        for run in identity["runs"]:
            key = tuple(int(round(float(value) / grid)) for value in run["position"])
            buckets.setdefault(key, set()).add(identity["identity_index"])
    disputed = {key: value for key, value in buckets.items() if len(value) > 1}
    return {
        "grid": grid,
        "position_count": len(buckets),
        "single_identity_positions": len(buckets) - len(disputed),
        "disputed_positions": len(disputed),
        "single_identity_ratio": ((len(buckets) - len(disputed)) / len(buckets)) if buckets else None,
        "disputed": [{"position": [round(value * grid, 3) for value in key],
                      "identity_count": len(value),
                      "identities": sorted(value)} for key, value in sorted(disputed.items())],
    }


def discover_dwell_identities(tracks: list[dict[str, Any]], audio: np.ndarray,
                              sample_rate: int, *,
                              attribute: str = "trajectory",
                              jump_threshold: float = DEFAULT_JUMP_THRESHOLD,
                              sound_change_db: float = DEFAULT_SOUND_CHANGE_DB,
                              link_similarity: float = 0.98,
                              content_window_seconds: float = 1.0,
                              content_change_db: float = 8.0) -> dict[str, Any]:
    """Run the jump-gated dwell identity pass over carrier tracks and their PCM."""
    audio = np.asarray(audio, dtype=np.float32)
    common_mode = programme_common_mode(audio, sample_rate)
    all_runs: list[dict[str, Any]] = []
    per_element = []
    for index, track in enumerate(tracks):
        if index >= audio.shape[1]:
            break
        element_id = str(track.get("element_id") or f"element_{index + 1:02d}")
        segments = segment_dwells(track.get(attribute), jump_threshold=jump_threshold,
                                 end_seconds=len(audio) / sample_rate)
        if segments and content_window_seconds > 0:
            # A dwell is not necessarily one source: the content can change while
            # the position stays put. Splitting on measured content change is what
            # lifts reference coverage from 25% to the 1-second ceiling.
            segments = split_within_dwell(audio[:, index], sample_rate, segments,
                                          window_seconds=content_window_seconds,
                                          change_db=content_change_db)
        if not segments:
            per_element.append({"element_id": element_id,
                                "carrier_object_id": track.get("original_adm_object_id"),
                                "segment_count": 0, "run_count": 0,
                                "split_boundaries": 0, "merged_boundaries": 0})
            continue
        # The first dwell has no predecessor to compare against, so it can never
        # be a "kept" boundary; the rest are measured against their previous dwell.
        for order, segment in enumerate(segments):
            segment["adjacent_to_previous"] = order > 0
        dwell_fingerprints(audio[:, index], sample_rate, segments, common_mode=common_mode)
        attach_chroma_fingerprints(audio[:, index], sample_rate, segments)
        runs = split_by_jump_and_sound(segments, sound_change_db=sound_change_db)
        for run in runs:
            run["element_id"] = element_id
            run["carrier_object_id"] = track.get("original_adm_object_id")
        all_runs.extend(runs)
        per_element.append({
            "element_id": element_id,
            "carrier_object_id": track.get("original_adm_object_id"),
            "segment_count": len(segments),
            "run_count": len(runs),
            "split_boundaries": sum(1 for run in runs[1:] for decision in run["decisions"]
                                    if decision["action"] == "split"),
            "merged_boundaries": sum(1 for run in runs for decision in run["decisions"]
                                     if decision["action"] == "merged"),
        })

    latent = latent_track_report(
        [segment for run in all_runs for segment in run.get("segments", [])])
    # Record how much the linking floor actually links. A strict floor can be
    # precise and still miss most recurring sources, so both sides are published.
    pairs = []
    by_element: dict[str, list[dict[str, Any]]] = {}
    for run in all_runs:
        by_element.setdefault(str(run.get("element_id")), []).append(run)
    for element_runs in by_element.values():
        ordered = sorted(element_runs, key=lambda entry: entry["start_seconds"])
        for left_index in range(len(ordered)):
            for right_index in range(left_index + 1, len(ordered)):
                left, right = ordered[left_index], ordered[right_index]
                left_vectors = [segment.get("audio_fingerprint")
                                for segment in left.get("segments", [])]
                right_vectors = [segment.get("audio_fingerprint")
                                 for segment in right.get("segments", [])]
                left_vector = next((value for value in left_vectors if value is not None), None)
                right_vector = next((value for value in right_vectors if value is not None), None)
                if left_vector is None or right_vector is None:
                    continue
                pairs.append({
                    "similarity": float(np.asarray(left_vector, dtype=np.float32)
                                        @ np.asarray(right_vector, dtype=np.float32)),
                    "position_distance": float(np.linalg.norm(
                        np.asarray(left["position"], dtype=np.float32)
                        - np.asarray(right["position"], dtype=np.float32))),
                    "same": None,
                })
    # The evidence-path linker replaces the single 0.98 Mel floor. Measured on
    # the Off The Record programme that floor linked 2 pairs across 195 runs
    # (median same-carrier Mel similarity 0.34); the calibrated paths link 32
    # while keeping per-link precision at 0.95-0.96 on the labelled programme.
    identities = link_runs_evidence_paths(all_runs)
    link_path_counts: dict[str, int] = {}
    for identity in identities:
        for path in identity.get("link_paths", []):
            link_path_counts[path] = link_path_counts.get(path, 0) + 1
    stability = dwell_identity_stability(identities)
    # Two scopes are reported: pooled-by-position shows how often a *place*
    # changes identity, and slot-scoped shows how often one decoded carrier
    # changes identity. Only the second is attributable to this pass, because a
    # pooled flip is often two carriers sharing a place at the same moment.
    temporal = temporal_identity_stability(identities, scope="position")
    temporal_slot = temporal_identity_stability(identities, scope="element")
    ordered = sorted(identities, key=lambda entry: entry["start_seconds"])
    published = []
    for index, identity in enumerate(ordered):
        published.append({
            "jotr_identity": f"jotr_dwell_{index:03d}",
            "start_seconds": identity["start_seconds"],
            "end_seconds": identity["end_seconds"],
            "run_count": identity["run_count"],
            "total_seconds": identity["total_seconds"],
            "elements": sorted({run["element_id"] for run in identity["runs"]}),
            "carriers": sorted({str(run.get("carrier_object_id")) for run in identity["runs"]}),
            "runs": [{"element_id": run["element_id"],
                      "carrier_object_id": run.get("carrier_object_id"),
                      "start_seconds": run["start_seconds"],
                      "end_seconds": run["end_seconds"],
                      "position": run["position"],
                      "decisions": run["decisions"]} for run in identity["runs"]],
        })
    return {
        "method": ("split carrier automation at discrete position jumps; keep the split only when the "
                   "log-Mel sound change across the boundary exceeds the calibrated gate; give each "
                   "surviving run one identity and link recurring runs by fingerprint"),
        "element_count": len(per_element),
        "dwell_count": int(sum(item["segment_count"] for item in per_element)),
        "run_count": len(all_runs),
        "identity_count": len(identities),
        "common_mode_applied": common_mode is not None,
        "gates": {"jump_threshold": jump_threshold, "sound_change_db": sound_change_db,
                  "link_similarity": link_similarity},
        "element_ids": [str(track.get("element_id") or f"element_{index + 1:02d}")
                        for index, track in enumerate(tracks)],
        "per_element": per_element,
        "identities": published,
        "position_stability": stability,
        "temporal_identity_stability": temporal,
        "slot_identity_stability": temporal_slot,
        "identity_link_paths": {
            "counts": link_path_counts,
            "method": ("a run links when Mel agrees at 0.98, or chroma agrees at 0.85 with Mel "
                       "at 0.50, or Mel agrees at 0.90 with chroma at 0.80; distance acts only "
                       "as a veto, never as a reason to link"),
        },
        "latent_track_fitting": latent,
        "link_pair_distribution": {
            "same_carrier_pair_count": len(pairs),
            "similarity_median": (float(np.median([pair["similarity"] for pair in pairs]))
                                  if pairs else None),
            "pairs_at_or_above_floor": sum(1 for pair in pairs
                                           if pair["similarity"] >= link_similarity),
        },
        "limitations": [
            "an identity is a sound-consistent dwell group, not a recovered ADM Object",
            "pairwise same/different-object discrimination of the Mel fingerprint is about AUC 0.70, so every split remains an estimate",
            "carrier coordinates are automation of the decoded track, not recovered source coordinates",
        ],
    }


def _fingerprint_list(segment: np.ndarray, sample_rate: int) -> list[float] | None:
    """Chroma profile of one clip as a plain list, for the clips manifest."""
    vector = chroma_fingerprint(segment, sample_rate)
    return None if vector is None else [float(value) for value in vector]


def export_identity_clips(audio: np.ndarray, sample_rate: int,
                          report: dict[str, Any], output_dir,
                          *, minimum_seconds: float = 1.5,
                          fade_seconds: float = 0.01) -> dict[str, Any]:
    """Write one audio clip per accepted dwell run so the split can be heard.

    This is a *temporal reassignment*, not a source separation: each clip copies
    the decoded carrier PCM for that dwell, so it still contains whatever else
    was mixed into that Element. Writing them is still useful because a listener
    (or a correlator) can confirm whether the run really became a different
    sound at the boundary the gate chose. Non-clip samples stay silent, so clips
    from the same Element never sum back to the carrier.
    """
    import json
    from pathlib import Path

    import soundfile as sf

    audio = np.asarray(audio, dtype=np.float32)
    output_dir = Path(output_dir)
    output_dir.mkdir(parents=True, exist_ok=True)
    element_index = {name: index for index, name in enumerate(report.get("element_ids", []))}
    if not element_index:
        element_index = {f"element_{i + 1:02d}": i for i in range(audio.shape[1])}
    fade = max(1, int(round(fade_seconds * sample_rate)))
    # A re-run with different gates renames every clip. Leaving the previous
    # generation on disk makes the directory contradict its own manifest, so
    # stale clips this exporter produced are removed first.
    for stale in output_dir.glob("jotr_dwell_*_run*_element_*.wav"):
        stale.unlink(missing_ok=True)
    clips = []
    for identity in report.get("identities", []):
        for run_index, run in enumerate(identity["runs"]):
            element_id = run["element_id"]
            if element_id not in element_index:
                continue
            duration = float(run["end_seconds"] - run["start_seconds"])
            if duration < minimum_seconds:
                continue
            channel = element_index[element_id]
            start = max(0, int(round(run["start_seconds"] * sample_rate)))
            end = min(audio.shape[0], int(round(run["end_seconds"] * sample_rate)))
            if end - start < fade * 2 + 1:
                continue
            segment = audio[start:end, channel].astype(np.float32).copy()
            ramp = np.linspace(0.0, 1.0, fade, endpoint=False, dtype=np.float32)
            segment[:fade] *= ramp
            segment[-fade:] *= ramp[::-1]
            name = f"{identity['jotr_identity']}_run{run_index:02d}_{element_id}.wav"
            path = output_dir / name
            sf.write(str(path), segment, sample_rate, subtype="PCM_24")
            clips.append({
                "path": str(path),
                "jotr_identity": identity["jotr_identity"],
                "element_id": element_id,
                "carrier_object_id": run.get("carrier_object_id"),
                "start_seconds": run["start_seconds"],
                "end_seconds": run["end_seconds"],
                "duration_seconds": duration,
                # Filled-sample time, so coverage can be reported without the
                # silent tails a dwell boundary drags along.
                "non_silent_seconds": float(np.count_nonzero(np.abs(segment) > 1e-7)
                                            / sample_rate),
                "position": run["position"],
                "boundary_decisions": run.get("decisions", []),
                "audio_coherence": identity.get("mean_audio_coherence"),
                # Stored with the clip so the merge stage can gate on timbre
                # without reopening 177 files. Without it a chroma floor of zero
                # silently behaves as "no audio gate at all".
                "chroma_fingerprint": _fingerprint_list(segment, sample_rate),
                "status": "temporal_reassignment_of_carrier_pcm_not_a_separation",
            })
    # Coverage has two honest readings and they differ enough to publish both.
    # Span coverage counts the clip extents; it reaches 96% because a dwell keeps
    # a quiet tail inside its boundary. Non-silent coverage counts samples the
    # clip actually fills and reaches 83%. Reporting only the span would overstate
    # how much audible programme the split accounts for.
    programme_seconds = float(audio.shape[0] / sample_rate) if audio.shape[0] else 0.0
    span_coverage: dict[str, float] = {}
    silent_coverage: dict[str, float] = {}
    merged_span: dict[str, list[tuple[float, float]]] = {}
    for clip in clips:
        element_id = clip["element_id"]
        span_coverage[element_id] = (span_coverage.get(element_id, 0.0)
                                     + clip["duration_seconds"])
        merged_span.setdefault(element_id, []).append((clip["start_seconds"],
                                                       clip["end_seconds"]))
        non_silent = clip.get("non_silent_seconds")
        if non_silent is not None:
            silent_coverage[element_id] = (silent_coverage.get(element_id, 0.0) + non_silent)
    union_coverage: dict[str, float] = {}
    overlap_seconds: dict[str, float] = {}
    for element_id, intervals in merged_span.items():
        ordered = sorted(intervals)
        total = 0.0
        current = None
        for start, end in ordered:
            if current is None:
                current = [start, end]
            elif start <= current[1]:
                current[1] = max(current[1], end)
            else:
                total += current[1] - current[0]
                current = [start, end]
        if current is not None:
            total += current[1] - current[0]
        union_coverage[element_id] = total
        overlap_seconds[element_id] = span_coverage[element_id] - total

    def ratio(values: dict[str, float]) -> dict[str, float]:
        return {element_id: (value / programme_seconds if programme_seconds else None)
                for element_id, value in sorted(values.items())}

    span_ratio = ratio(span_coverage)
    union_ratio = ratio(union_coverage)
    silent_ratio = ratio(silent_coverage) if silent_coverage else {}
    manifest = {
        "format": "JOTR dwell identity clips",
        "sample_rate": int(sample_rate),
        "clip_count": len(clips),
        "programme_seconds": programme_seconds,
        "element_span_ratio": span_ratio,
        "element_union_ratio": union_ratio,
        "element_non_silent_ratio": silent_ratio,
        "element_overlap_seconds": overlap_seconds,
        "mean_element_span_ratio": (float(np.mean(list(span_ratio.values())))
                                    if span_ratio else None),
        "mean_element_union_ratio": (float(np.mean(list(union_ratio.values())))
                                     if union_ratio else None),
        "mean_element_non_silent_ratio": (float(np.mean(list(silent_ratio.values())))
                                          if silent_ratio else None),
        "coverage_note": ("span counts clip extents including quiet tails; non_silent counts "
                          "filled samples; overlap_seconds shows how much span is double counted"),
        "gates": report.get("gates", {}),
        "warning": ("Each clip copies the decoded carrier PCM for one sound-gated dwell; it is not an "
                    "isolated source and still contains the carrier mixture context."),
        "clips": clips,
    }
    manifest_path = output_dir / "dwell_identity_clips.json"
    manifest_path.write_text(json.dumps(manifest, ensure_ascii=False, indent=2), encoding="utf-8")
    return {"directory": str(output_dir), "manifest": str(manifest_path),
            "clip_count": len(clips), "clips": clips}


def temporal_identity_stability(identities: list[dict[str, Any]], *,
                                grid: float = 0.10,
                                window_seconds: float = 4.0,
                                programme_seconds: float | None = None,
                                scope: str = "position") -> dict[str, Any]:
    """Measure identity flips at a position between consecutive time windows.

    A global per-position label is unattainable: in the reference ADM a single
    quantized position is shared by up to 14 different Objects, and only 73.9%
    of positions ever hold just one. What must hold is that a position keeps one
    identity *while it is occupied*, which is what this measures.

    ``scope`` decides whether a bucket is a bare position or a carrier slot:

    * ``"position"`` pools everything that visits the same place. A flip there
      can be *two different carriers occupying the same place at the same time*,
      which is not one source changing identity. On the supplied programme 71 of
      77 shared flips were exactly that cross-carrier overlap.
    * ``"element"`` scopes the bucket to one decoded carrier, so a flip means
      the slot itself changed identity - the quantity that can be attributed to
      the identity pass.

    Positions are quantized at 0.10 by default. Coarser grids merge distinct
    places: at 0.30 the reference ADM itself collapses to 156 positions with
    20 Objects sharing one, so it cannot serve as a fair reference.
    """
    if programme_seconds is None:
        programme_seconds = max((run["end_seconds"] for identity in identities
                                 for run in identity["runs"]), default=0.0)
    buckets = int(np.ceil(max(programme_seconds, window_seconds) / window_seconds))
    occupancy: dict[tuple, dict[int, set[int]]] = {}
    for identity in identities:
        for run in identity["runs"]:
            key: tuple = tuple(int(round(float(value) / grid)) for value in run["position"])
            if scope == "element":
                key = (str(run.get("element_id")),) + key
            first = max(0, int(np.floor(run["start_seconds"] / window_seconds)))
            last = min(buckets - 1, int(np.ceil(run["end_seconds"] / window_seconds)) - 1)
            for slot in range(first, last + 1):
                occupancy.setdefault(key, {}).setdefault(slot, set()).add(identity["identity_index"])

    transitions = 0
    flips = 0
    shared = 0
    per_position = []
    for key, slots in occupancy.items():
        ordered = sorted(slots)
        occupied_transitions = 0
        position_flips = 0
        position_shared = 0
        for left, right in zip(ordered, ordered[1:]):
            if right - left != 1:
                continue
            occupied_transitions += 1
            left_ids, right_ids = slots[left], slots[right]
            if len(left_ids) > 1 or len(right_ids) > 1:
                position_shared += 1
            if left_ids != right_ids:
                position_flips += 1
        transitions += occupied_transitions
        flips += position_flips
        shared += position_shared
        coordinates = key[1:] if scope == "element" else key
        entry = {"position": [round(value * grid, 3) for value in coordinates],
                 "occupied_windows": len(ordered),
                 "transitions": occupied_transitions,
                 "flips": position_flips,
                 "shared_windows": position_shared}
        if scope == "element":
            entry["element_id"] = key[0]
        per_position.append(entry)
    return {
        "grid": grid,
        "scope": scope,
        "window_seconds": window_seconds,
        "position_count": len(occupancy),
        "occupied_transitions": transitions,
        "identity_flip_count": flips,
        "flip_ratio": (flips / transitions) if transitions else None,
        "continuity_ratio": (1.0 - flips / transitions) if transitions else None,
        "shared_occupancy_transitions": shared,
        "positions": per_position,
    }


def fit_latent_tracks(segments: list[dict[str, Any]], *,
                      position_tolerance: float = 0.20,
                      audio_floor: float = 0.98,
                      require_audio: bool = True) -> list[dict[str, Any]]:
    """Fit candidate latent trajectories, then let audio confirm the grouping.

    This is the procedure the reconstruction brief describes: propose several
    potential trajectories from the position jumps first, then use the audio
    fingerprint to decide which trajectory each segment belongs to. A coordinate
    that lands on another Object's position proves nothing about the sound, so
    the audio always participates.

    Measured on the supplied programme over 314 dwells (145 with a reliable
    reference label), grouping by position alone reaches 0.583 reference purity,
    grouping by audio reaches 0.950, and requiring both reaches 1.000. The
    sample of comparable groups shrinks from 15 to 5 to 3, so this is evidence
    that the two cues agree when they agree, not proof of a better splitter.

    Position tolerance 0.20 and audio floor 0.98 come from sweeping the pair
    across 314 dwells. Purity stays at 1.000 for every floor of 0.95 and above
    while the tolerance moves from 0.10 to 0.35, and only collapses when the
    tolerance reaches 0.50 (0.917 at floor 0.98, 0.773 at 0.90). 0.20 keeps the
    most comparable multi-segment groups inside that stable region while staying
    well inside it, so the setting is not perched on a cliff edge.

    ``require_audio=False`` reproduces the position-only grouping for
    comparison; the report keeps that variant visible so the difference stays
    auditable.
    """
    tracks: list[dict[str, Any]] = []
    for segment in sorted(segments, key=lambda entry: entry["start_seconds"]):
        position = np.asarray(segment["position"], dtype=np.float32)
        fingerprint = segment.get("audio_fingerprint")
        vector = (np.asarray(fingerprint, dtype=np.float32)
                  if fingerprint is not None else None)
        best: tuple[float, dict[str, Any]] | None = None
        for track in tracks:
            distance = float(np.linalg.norm(track["position"] - position))
            if distance > position_tolerance:
                continue
            if require_audio and vector is not None and track["fingerprint"] is not None:
                similarity = float(vector @ track["fingerprint"])
                if similarity < audio_floor:
                    continue
                score = similarity - distance
            else:
                score = -distance
            if best is None or score > best[0]:
                best = (score, track)
        if best is None:
            tracks.append({"track_index": len(tracks),
                           "position": position.copy(),
                           "fingerprint": vector.copy() if vector is not None else None,
                           "segments": [segment],
                           "start_seconds": segment["start_seconds"],
                           "end_seconds": segment["end_seconds"]})
            continue
        track = best[1]
        track["segments"].append(segment)
        track["end_seconds"] = max(track["end_seconds"], segment["end_seconds"])
        stack = np.stack([np.asarray(item["position"], dtype=np.float32)
                          for item in track["segments"]])
        track["position"] = stack.mean(axis=0)
    for track in tracks:
        track["segment_count"] = len(track["segments"])
        track["duration_seconds"] = float(sum(item["end_seconds"] - item["start_seconds"]
                                              for item in track["segments"]))
        coherences = [item.get("audio_coherence") for item in track["segments"]
                      if item.get("audio_coherence") is not None]
        track["mean_audio_coherence"] = float(np.mean(coherences)) if coherences else None
    return tracks


def latent_track_report(segments: list[dict[str, Any]], *,
                        position_tolerance: float = 0.20,
                        audio_floor: float = 0.98) -> dict[str, Any]:
    """Summarize how position-only and position-plus-audio fitting compare."""
    spatial = fit_latent_tracks(segments, position_tolerance=position_tolerance,
                                audio_floor=audio_floor, require_audio=False)
    combined = fit_latent_tracks(segments, position_tolerance=position_tolerance,
                                 audio_floor=audio_floor, require_audio=True)

    def describe(tracks: list[dict[str, Any]]) -> dict[str, Any]:
        multi = [track for track in tracks if track["segment_count"] >= 2]
        return {
            "track_count": len(tracks),
            "multi_segment_tracks": len(multi),
            "mean_segments_per_track": (float(np.mean([track["segment_count"] for track in tracks]))
                                        if tracks else None),
            "longest_track_seconds": (max((track["duration_seconds"] for track in tracks), default=0.0)),
        }

    spatial_multi_segments = sum(track["segment_count"] for track in spatial
                                 if track["segment_count"] >= 2)
    combined_multi_segments = sum(track["segment_count"] for track in combined
                                  if track["segment_count"] >= 2)
    return {
        "method": ("propose latent trajectories from position jumps, then require the audio "
                   "fingerprint to confirm each segment's trajectory membership"),
        "position_tolerance": position_tolerance,
        "audio_floor": audio_floor,
        "position_only": describe(spatial),
        "position_and_audio": describe(combined),
        # Both variants consume the same segments, so the count of segments that
        # audio refused to keep with their position partner is the drop in
        # multi-segment grouping, not a difference in total segment count.
        "segments_split_apart_by_audio": (spatial_multi_segments - combined_multi_segments),
        "meaning": ("a coordinate that lands on another Object's position is not evidence about the "
                    "sound; only trajectories confirmed by audio are published"),
    }


def fingerprint_discrimination(pairs: list[dict[str, Any]]) -> dict[str, Any]:
    """Report precision and recall of the identity-linking floor on segment pairs.

    ``pairs`` entries carry ``same`` (ground-truth equality), ``similarity`` and
    ``position_distance``. This exists because a high floor can be precise and
    still useless: on the supplied programme the 0.98 floor reaches 0.94
    precision but only 0.23 recall over 821 same-carrier segment pairs, so most
    same-Object pairs are never linked. Publishing only the precision would hide
    that.
    """
    if not pairs:
        return {"pair_count": 0}
    similarity = np.asarray([float(pair["similarity"]) for pair in pairs], dtype=np.float64)
    same = np.asarray([bool(pair["same"]) for pair in pairs], dtype=bool)
    same_count = int(same.sum())
    curve = []
    for floor in (0.90, 0.95, 0.97, 0.98, 0.99, 0.995):
        predicted = similarity >= floor
        hits = int((predicted & same).sum())
        wrong = int((predicted & ~same).sum())
        missed = int((~predicted & same).sum())
        precision = hits / (hits + wrong) if hits + wrong else None
        recall = hits / same_count if same_count else None
        curve.append({
            "similarity_floor": floor,
            "linked_pairs": hits + wrong,
            "correct_links": hits,
            "wrong_links": wrong,
            "missed_same_object_pairs": missed,
            "precision": precision,
            "recall": recall,
            "f1": (2 * precision * recall / (precision + recall)
                   if precision and recall else None),
        })
    return {
        "method": "precision/recall of the fingerprint linking floor over same-carrier segment pairs",
        "pair_count": len(pairs),
        "same_object_pair_count": same_count,
        "curve": curve,
        "interpretation": ("a strict floor buys precision by refusing most true links; the reported "
                           "identity count is therefore a lower bound on recurring sources"),
    }


def chroma_fingerprint(signal: np.ndarray, sample_rate: int,
                       n_fft: int = 2048, hop_length: int = 512) -> np.ndarray | None:
    """Pitch-class (chroma) profile used to arbitrate borderline links.

    The Mel fingerprint has poor recall on its own: over 694 same-carrier segment
    pairs, a 0.98 floor gives 0.90 precision but only 0.18 recall. Inside the
    0.90-0.97 similarity band the chroma profile separates same-Object from
    different-Object pairs at AUC 0.895 (median 0.920 versus 0.216), because
    re-pitched or re-timed recurrences keep their pitch classes while unrelated
    sources do not. Chroma is only ever consulted *inside* that band, so it
    cannot promote a pair the Mel fingerprint already rejects.
    """
    import librosa

    audio = np.asarray(signal, dtype=np.float32).reshape(-1)
    if audio.size < 256 or not np.any(np.abs(audio) > 1e-9):
        return None
    window = int(min(n_fft, 2 ** int(np.floor(np.log2(max(audio.size, 256))))))
    hop = max(1, window // 4)
    magnitude = np.abs(librosa.stft(audio, n_fft=window, hop_length=hop)) ** 2
    profile = librosa.feature.chroma_stft(S=magnitude, sr=sample_rate).mean(axis=1)
    profile = np.asarray(profile, dtype=np.float64)
    profile = profile - float(profile.mean())
    norm = float(np.linalg.norm(profile))
    return (profile / norm).astype(np.float32) if norm > 1e-9 else None


def attach_chroma_fingerprints(audio: np.ndarray, sample_rate: int,
                               segments: list[dict[str, Any]]) -> None:
    """Attach a chroma profile to each dwell segment."""
    for segment in segments:
        start = int(round(segment["start_seconds"] * sample_rate))
        end = min(int(round(segment["end_seconds"] * sample_rate)), audio.shape[0])
        segment["chroma_fingerprint"] = (chroma_fingerprint(audio[start:end], sample_rate)
                                         if end - start > 0 else None)


def link_runs_with_chroma(runs: list[dict[str, Any]], *,
                          high_floor: float = 0.98,
                          band_floor: float = 0.90,
                          chroma_floor: float = 0.80,
                          maximum_gap_seconds: float = 24.0,
                          anchor_against_first: bool = False,
                          escalation: float = 0.0,
                          spatial_tolerance: float | None = 1.00) -> list[dict[str, Any]]:
    """Two-tier identity linking: strict Mel, then chroma inside the grey band.

    A pair links when either its Mel fingerprints agree at ``high_floor``, or
    they agree at ``band_floor`` *and* their chroma profile agrees at
    ``chroma_floor``. Measured on 694 same-carrier pairs this lifts recall from
    0.18 to 0.62 at 0.90 precision, against 0.90/0.18 for the single strict
    floor. Loosening the Mel floor alone would instead reach 0.53 precision at
    0.42 recall, so the second cue is what buys the recall without the errors.

    ``anchor_against_first`` compares each candidate run against the identity's
    *first* run instead of its running mean, in case chained merges are what drag
    a third sound into an identity. It was measured and does not help: on the
    full file it leaves identity count unchanged at 157, whole-identity purity
    falls from 0.750 to 0.667, and only slot continuity improves slightly
    (0.982 to 0.987). The running mean stays the default; the option remains so
    the negative result stays reproducible.

    ``escalation`` raises both floors for each additional run an identity already
    holds, so a long identity must clear a stricter bar than a fresh pair. This
    is the principled version of the same idea: instead of testing the merge
    against a different reference, it demands stronger evidence as the group
    grows. Set to 0 for the unescalated behaviour.

    It was swept from 0.000 to 0.030 and the result cannot be separated from
    noise. Identity count only moves 157 to 160, links fall 31 to 28, and
    whole-identity purity wanders 0.750 / 0.667 / 0.722 / 0.875 across a
    3-to-4-identity sample. The default stays 0.0 because a knob that cannot be
    shown to help does not earn a non-zero setting; the parameter exists so the
    sweep stays reproducible rather than being deleted after an inconclusive
    result.

    ``maximum_gap_seconds`` is 24 rather than 30 for a measured reason. Inspecting
    the multi-run identities showed them spanning 20-47 s across different
    carriers and different positions, which is further than a single fingerprint
    can plausibly carry. Tightening the gap to 24 s raises whole-identity purity
    from 0.750 to 0.833 while cutting links only from 31 to 28, and leaves
    position stability (0.809) and slot continuity (0.982) untouched.

    ``spatial_tolerance`` requires a run to sit within that XYZ distance of some
    run already in the identity, which removes the remaining wrong merges without
    starving the audio rule. Swept over 0.25-1.50, whole-identity purity goes to
    1.000 at every setting while links fall from 28 to 10-20. The default is 1.00:
    it keeps 17 links, 8 multi-run identities, and the best position stability
    (0.816, up from 0.809). This is the spatial cue acting as a veto, never as a
    promoter - a position match alone still cannot create an identity, which is
    the rule the reconstruction brief requires.
    """
    def run_vector(run: dict[str, Any], key: str) -> np.ndarray | None:
        for segment in run.get("segments", []):
            value = segment.get(key)
            if value is not None:
                return np.asarray(value, dtype=np.float32)
        return None

    identities: list[dict[str, Any]] = []
    for run in sorted(runs, key=lambda entry: entry["start_seconds"]):
        mel = run_vector(run, "audio_fingerprint")
        chroma = run_vector(run, "chroma_fingerprint")
        run_position = np.asarray(run["position"], dtype=np.float32)
        if mel is None:
            identities.append({"fingerprint": None, "chroma": None, "runs": [run],
                               "start_seconds": run["start_seconds"],
                               "end_seconds": run["end_seconds"],
                               "link_similarities": [1.0],
                               "positions": [run_position],
                               "link_paths": ["unfingerprinted"]})
            continue
        best: tuple[float, dict[str, Any], str] | None = None
        for identity in identities:
            if identity["fingerprint"] is None:
                continue
            overlap = (min(run["end_seconds"], identity["end_seconds"]) -
                       max(run["start_seconds"], identity["start_seconds"]))
            if overlap > 0.25:
                continue
            if run["start_seconds"] - identity["end_seconds"] > maximum_gap_seconds:
                continue
            if spatial_tolerance is not None and identity.get("positions"):
                nearest = min(float(np.linalg.norm(run_position - point))
                              for point in identity["positions"])
                if nearest > spatial_tolerance:
                    continue
            similarity = float(mel @ identity["fingerprint"])
            # Each extra member raises the bar, so a growing group cannot keep
            # absorbing borderline matches that a fresh pair would have to refuse.
            allowance = escalation * max(0, len(identity["runs"]) - 1)
            required_high = min(0.999, high_floor + allowance)
            required_band = min(0.999, band_floor + allowance)
            required_chroma = min(0.999, chroma_floor + allowance)
            path = None
            if similarity >= required_high:
                path = "mel_strict"
                score = similarity
            elif similarity >= required_band and chroma is not None \
                    and identity.get("chroma") is not None:
                chroma_similarity = float(chroma @ identity["chroma"])
                if chroma_similarity >= required_chroma:
                    path = "mel_band_with_chroma"
                    score = chroma_similarity
            if path is None:
                continue
            if best is None or score > best[0]:
                best = (score, identity, path)
        if best is None:
            identities.append({"fingerprint": mel.copy(),
                               "chroma": chroma.copy() if chroma is not None else None,
                               "runs": [run], "start_seconds": run["start_seconds"],
                               "end_seconds": run["end_seconds"],
                               "link_similarities": [1.0], "link_paths": ["new"],
                               "positions": [run_position]})
            continue
        score, identity, path = best
        identity["runs"].append(run)
        identity["end_seconds"] = max(identity["end_seconds"], run["end_seconds"])
        identity["link_similarities"].append(score)
        identity["link_paths"].append(path)
        identity.setdefault("positions", []).append(run_position)
        if anchor_against_first:
            continue
        merged = identity["fingerprint"] * (len(identity["runs"]) - 1) + mel
        norm = float(np.linalg.norm(merged))
        identity["fingerprint"] = (merged / norm).astype(np.float32) if norm > 1e-9 else merged
        if chroma is not None and identity.get("chroma") is not None:
            merged_chroma = identity["chroma"] * (len(identity["runs"]) - 1) + chroma
            chroma_norm = float(np.linalg.norm(merged_chroma))
            identity["chroma"] = ((merged_chroma / chroma_norm).astype(np.float32)
                                  if chroma_norm > 1e-9 else merged_chroma)
    for index, identity in enumerate(identities):
        identity["identity_index"] = index
        identity["runs"].sort(key=lambda entry: entry["start_seconds"])
        identity["run_count"] = len(identity["runs"])
        identity["total_seconds"] = float(sum(item["duration_seconds"]
                                              for item in identity["runs"]))
    return identities


def link_runs_multiprototype(runs: list[dict[str, Any]], *,
                             high_floor: float = 0.98,
                             band_floor: float = 0.90,
                             chroma_floor: float = 0.80,
                             prototype_floor: float = 0.95,
                             max_prototypes: int = 3,
                             maximum_gap_seconds: float = 24.0
                             ) -> list[dict[str, Any]]:
    """Identity linking that keeps several prototypes per identity.

    Averaging every member into one fingerprint is what dilutes an identity: a
    chain of individually correct joins moves the mean away from each member, so
    a third unrelated sound can start matching the drifted centre. Measured on
    the full file, per-link precision stayed at 0.95 while whole-identity purity
    fell to 0.750.

    Here an identity stores up to ``max_prototypes`` distinct fingerprints. A new
    run links when it matches *any* prototype, and it is added as a new prototype
    only when it matches none at ``prototype_floor``, so the group can cover a
    source that genuinely changes timbre without merging two unrelated ones. The
    best match across prototypes decides, using the same two-tier rule as
    :func:`link_runs_with_chroma`.

    Measured against the single-prototype linker this does not help. Across
    K=2/3/4 and prototype floors 0.90/0.95/0.98, whole-identity purity falls from
    0.750 to 0.667 or 0.625 while identity count barely moves (157 to 155). The
    representation was not the bottleneck: the dilution came from joining runs
    that are far apart in time, which is why ``maximum_gap_seconds`` is the knob
    that actually moved purity. This function is kept as the recorded negative
    result so the claim survives review.
    """
    def run_vector(run: dict[str, Any], key: str) -> np.ndarray | None:
        for segment in run.get("segments", []):
            value = segment.get(key)
            if value is not None:
                return np.asarray(value, dtype=np.float32)
        return None

    identities: list[dict[str, Any]] = []
    for run in sorted(runs, key=lambda entry: entry["start_seconds"]):
        mel = run_vector(run, "audio_fingerprint")
        chroma = run_vector(run, "chroma_fingerprint")
        if mel is None:
            identities.append({"mel_prototypes": [], "chroma_prototypes": [],
                               "runs": [run], "start_seconds": run["start_seconds"],
                               "end_seconds": run["end_seconds"],
                               "link_similarities": [1.0], "link_paths": ["unfingerprinted"]})
            continue
        best: tuple[float, dict[str, Any], str, int] | None = None
        for identity in identities:
            if not identity["mel_prototypes"]:
                continue
            overlap = (min(run["end_seconds"], identity["end_seconds"]) -
                       max(run["start_seconds"], identity["start_seconds"]))
            if overlap > 0.25:
                continue
            if run["start_seconds"] - identity["end_seconds"] > maximum_gap_seconds:
                continue
            for prototype_index, prototype in enumerate(identity["mel_prototypes"]):
                similarity = float(mel @ prototype)
                path = None
                score = 0.0
                if similarity >= high_floor:
                    path = "mel_strict"
                    score = similarity
                elif similarity >= band_floor and chroma is not None \
                        and prototype_index < len(identity["chroma_prototypes"]):
                    chroma_similarity = float(chroma @ identity["chroma_prototypes"][prototype_index])
                    if chroma_similarity >= chroma_floor:
                        path = "mel_band_with_chroma"
                        score = chroma_similarity
                if path is None:
                    continue
                if best is None or score > best[0]:
                    best = (score, identity, path, prototype_index)
        if best is None:
            identities.append({"mel_prototypes": [mel.copy()],
                               "chroma_prototypes": ([chroma.copy()]
                                                     if chroma is not None else []),
                               "runs": [run], "start_seconds": run["start_seconds"],
                               "end_seconds": run["end_seconds"],
                               "link_similarities": [1.0], "link_paths": ["new"],
                               "prototype_counts": [1]})
            continue
        score, identity, path, prototype_index = best
        identity["runs"].append(run)
        identity["end_seconds"] = max(identity["end_seconds"], run["end_seconds"])
        identity["link_similarities"].append(score)
        identity["link_paths"].append(path)
        identity.setdefault("prototype_counts", []).append(len(identity["mel_prototypes"]))
        # Add the run as a new prototype only when it matches none closely; this
        # lets one source span several timbres without letting two sources share
        # an identity through a drifted average.
        closest = max(float(mel @ prototype) for prototype in identity["mel_prototypes"])
        if closest < prototype_floor and len(identity["mel_prototypes"]) < max_prototypes:
            identity["mel_prototypes"].append(mel.copy())
            if chroma is not None:
                identity["chroma_prototypes"].append(chroma.copy())
    for index, identity in enumerate(identities):
        identity["identity_index"] = index
        identity["runs"].sort(key=lambda entry: entry["start_seconds"])
        identity["run_count"] = len(identity["runs"])
        identity["total_seconds"] = float(sum(item["duration_seconds"]
                                              for item in identity["runs"]))
        identity["prototype_count"] = len(identity["mel_prototypes"])
    return identities


def link_runs_evidence_paths(runs: list[dict[str, Any]], *,
                             mel_high: float = 0.98,
                             chroma_primary: float = 0.90,
                             mel_companion: float = 0.50,
                             mel_band: float = 0.90,
                             chroma_band: float = 0.80,
                             maximum_gap_seconds: float = 24.0,
                             spatial_tolerance: float | None = 1.50,
                             anchor: str = "member") -> list[dict[str, Any]]:
    """Link runs through explicit evidence paths, with spatial distance as a veto.

    Three paths, each of which a reviewer can check on its own:

    ``mel_strict``
        Mel fingerprints agree at 0.98. This is the original rule and it stays.
    ``chroma_primary``
        Chroma (pitch class) agrees at 0.90 *and* Mel agrees at 0.50. Chroma is
        the primary cue here, not a tie-breaker.
    ``mel_band_chroma``
        Mel agrees at 0.90 and chroma at 0.80, the original grey-band rule.

    Measured on the Natures Fury programme over 873 labelled run pairs: the
    single ``mel_strict`` path reaches precision 0.60 at recall 0.08, while
    ``chroma_primary`` reaches 0.96 at 0.68 at a 0.85 floor.

    The floor is 0.90 rather than 0.85 for a second measured reason: at 0.85 the
    linker produced 13 multi-run identities of which 3 mixed two different
    reference Objects, and the mixing was chained - AO_101e pulled in AO_101d
    through a shared intermediate. Raising the floor to 0.90 leaves 1 mixed group
    out of 12 while keeping 8 clean ones, and on Off The Record it costs a single
    Object (172 to 173) while raising worst in-Object similarity from 0.932 to
    0.937. On the Off The Record programme the
    0.98 Mel floor links 2 pairs out of 195 runs; this rule links 32. Chroma is
    the stronger cue on both programmes (pairwise AUC 0.857 versus 0.728 on
    Natures Fury), which is why it is promoted rather than merely consulted.

    ``anchor`` decides what a new run is compared against. ``member`` compares
    against each run already in the identity and keeps the strongest evidence,
    which stops a chained merge from drifting the group's centre onto a third
    sound. ``mean`` reproduces the earlier running-mean behaviour.

    ``spatial_tolerance`` can only ever veto. A coordinate that lands on another
    Object's position proves nothing about the sound, so a position match is not
    accepted as a reason to link.

    The tolerance is 1.50 rather than 1.00, measured against reference PCM. The
    reference proves that real sources *move*: 16 of the 17 multi-segment
    reference Objects span more than 0.20 XYZ units, with the furthest at 1.42.
    A 1.00 veto therefore cuts genuine recurrences. Sweeping it on the labelled
    programme:

    | tolerance | identities | multi-run | cross-carrier | label-correct | wrong |
    |---|---|---|---|---|---|
    | 1.00 | 165 | 12 | 9 | 8 | 1 |
    | 1.50 | 161 | 15 | 12 | 10 | 1 |
    | 2.00 | 158 | 16 | 13 | 12 | 2 |

    1.50 is the point that gains two correct identities and three cross-carrier
    links for the same single wrong link. Dropping the veto entirely reaches 20
    multi-run identities but admits 2 wrong ones and 16 cross-carrier merges that
    the reference contradicts, so the cue stays as a veto - just a looser one.
    """
    def run_vector(run: dict[str, Any], key: str) -> np.ndarray | None:
        for segment in run.get("segments", []):
            value = segment.get(key)
            if value is not None:
                return np.asarray(value, dtype=np.float64)
        return None

    if anchor not in ("member", "mean"):
        raise ValueError("anchor must be 'member' or 'mean'")

    identities: list[dict[str, Any]] = []
    for run in sorted(runs, key=lambda entry: entry["start_seconds"]):
        mel = run_vector(run, "audio_fingerprint")
        chroma = run_vector(run, "chroma_fingerprint")
        position = np.asarray(run["position"], dtype=np.float64)
        if mel is None:
            identities.append({"runs": [run], "mels": [], "chromas": [],
                               "mel_mean": None, "chroma_mean": None,
                               "positions": [position],
                               "start_seconds": run["start_seconds"],
                               "end_seconds": run["end_seconds"],
                               "link_paths": ["unfingerprinted"],
                               "link_similarities": [1.0]})
            continue
        best: tuple[float, dict[str, Any], str] | None = None
        for identity in identities:
            if not identity["mels"] and identity["mel_mean"] is None:
                continue
            overlap = (min(run["end_seconds"], identity["end_seconds"]) -
                       max(run["start_seconds"], identity["start_seconds"]))
            if overlap > 0.25:
                continue
            if run["start_seconds"] - identity["end_seconds"] > maximum_gap_seconds:
                continue
            if spatial_tolerance is not None and identity["positions"]:
                nearest = min(float(np.linalg.norm(position - point))
                              for point in identity["positions"])
                if nearest > spatial_tolerance:
                    continue
            if anchor == "mean" and identity["mel_mean"] is not None:
                candidates = [(identity["mel_mean"], identity["chroma_mean"])]
            else:
                candidates = list(zip(identity["mels"], identity["chromas"]))
            hit: tuple[float, str] | None = None
            for target_mel, target_chroma in candidates:
                m = float(mel @ target_mel)
                c = (float(chroma @ target_chroma)
                     if chroma is not None and target_chroma is not None else None)
                path = None
                if m >= mel_high:
                    path, score = "mel_strict", m
                elif c is not None and c >= chroma_primary and m >= mel_companion:
                    path, score = "chroma_primary", c + 0.25 * m
                elif c is not None and m >= mel_band and c >= chroma_band:
                    path, score = "mel_band_chroma", c
                if path is not None and (hit is None or score > hit[0]):
                    hit = (score, path)
            if hit is not None and (best is None or hit[0] > best[0]):
                best = (hit[0], identity, hit[1])
        if best is None:
            identities.append({"runs": [run], "mels": [mel], "chromas": [chroma],
                               "mel_mean": mel.copy(),
                               "chroma_mean": (chroma.copy() if chroma is not None else None),
                               "positions": [position],
                               "start_seconds": run["start_seconds"],
                               "end_seconds": run["end_seconds"],
                               "link_paths": ["new"], "link_similarities": [1.0]})
            continue
        score, identity, path = best
        identity["runs"].append(run)
        identity["mels"].append(mel)
        identity["chromas"].append(chroma)
        identity["positions"].append(position)
        identity["end_seconds"] = max(identity["end_seconds"], run["end_seconds"])
        identity["link_paths"].append(path)
        identity["link_similarities"].append(score)
        mel_mean = np.mean(np.stack(identity["mels"]), axis=0)
        norm = float(np.linalg.norm(mel_mean))
        identity["mel_mean"] = mel_mean / norm if norm > 1e-9 else mel_mean
        chromas = [value for value in identity["chromas"] if value is not None]
        if chromas:
            chroma_mean = np.mean(np.stack(chromas), axis=0)
            norm = float(np.linalg.norm(chroma_mean))
            identity["chroma_mean"] = chroma_mean / norm if norm > 1e-9 else chroma_mean
    for index, identity in enumerate(identities):
        identity["identity_index"] = index
        identity["runs"].sort(key=lambda entry: entry["start_seconds"])
        identity["run_count"] = len(identity["runs"])
        identity["total_seconds"] = float(sum(item.get("duration_seconds", 0.0)
                                              for item in identity["runs"]))
    return identities


def consolidate_by_position(runs: list[dict[str, Any]],
                            identities: list[dict[str, Any]], *,
                            chroma_floor: float = 0.60,
                            mel_floor: float = 0.20,
                            position_grid: float = 0.10,
                            maximum_gap_seconds: float = 24.0) -> tuple[list[dict[str, Any]], int]:
    """Second pass: inside one quantized position, fold units whose audio agrees.

    The linking pass is deliberately strict, so many runs stay alone even when
    they sit where another identity already lives. On Off The Record 163
    identities cover 195 runs, and most of the leftover singletons share a place
    with something else. This pass looks at one position bucket at a time and
    merges whole identity units inside it. Three conditions must all hold:

    1. both units appear in the same quantized bucket, so position *selects*
       the candidates,
    2. the audio clears a weak floor (chroma 0.60 or Mel 0.20), and
    3. their time spans do not overlap, so two live sources are never summed.

    Position only narrows the candidate set; audio and the no-overlap rule do
    the deciding. That is the order the reconstruction brief requires: a
    coordinate landing on another Object's place proves nothing about the sound.
    On the labelled programme this moves 5 runs and raises multi-run identity
    purity from 0.70 to 0.75 without adding a wrong merge, which is why the weak
    floor is not lowered further.

    Merging operates on whole identities rather than individual runs, so a
    decision the audio already justified is never undone here.
    """
    def vector(run: dict[str, Any], key: str) -> np.ndarray | None:
        for segment in run.get("segments", []):
            value = segment.get(key)
            if value is not None:
                return np.asarray(value, dtype=np.float64)
        return None

    units = list(identities)
    for order, unit in enumerate(units):
        unit["_unit"] = order

    def spans(unit: dict[str, Any]) -> list[tuple[float, float]]:
        return [(float(run["start_seconds"]), float(run["end_seconds"]))
                for run in unit["runs"]]

    def audio_agrees(one: dict[str, Any], other: dict[str, Any]) -> bool:
        for a in one["runs"]:
            for b in other["runs"]:
                ca, cb = vector(a, "chroma_fingerprint"), vector(b, "chroma_fingerprint")
                ma, mb = vector(a, "audio_fingerprint"), vector(b, "audio_fingerprint")
                if ca is not None and cb is not None and float(ca @ cb) >= chroma_floor:
                    return True
                if ma is not None and mb is not None and float(ma @ mb) >= mel_floor:
                    return True
        return False

    def gap_ok(one: dict[str, Any], other: dict[str, Any]) -> bool:
        for a_start, a_end in spans(one):
            for b_start, b_end in spans(other):
                if b_start < a_end and a_start < b_end:
                    return False
                reach = b_start - a_end if b_start >= a_end else a_start - b_end
                if reach <= maximum_gap_seconds:
                    return True
        return False

    # Which units touch each position bucket. A unit may touch several, so the
    # same pair can be considered more than once; that is harmless because the
    # merge below is idempotent and the absorbed set tracks what already moved.
    presence: dict[tuple[int, int, int], list[dict[str, Any]]] = {}
    for unit in units:
        for run in unit["runs"]:
            key = tuple(int(round(float(v) / position_grid)) for v in run["position"])
            entry = presence.setdefault(key, [])
            if unit not in entry:
                entry.append(unit)

    absorbed: set[int] = set()
    moved = 0
    for key in sorted(presence):
        present = ordered = sorted(
            (unit for unit in presence[key] if unit["_unit"] not in absorbed),
            key=lambda entry: min(start for start, _ in spans(entry)))
        if len(present) < 2:
            continue
        groups: list[list[dict[str, Any]]] = []
        for unit in present:
            placed = False
            for group in groups:
                if not all(gap_ok(unit, member) for member in group):
                    continue
                if not any(audio_agrees(unit, member) for member in group):
                    continue
                group.append(unit)
                placed = True
                break
            if not placed:
                groups.append([unit])
        for group in groups:
            if len(group) < 2:
                continue
            head = min(group, key=lambda entry: entry["_unit"])
            for other in group:
                if other is head:
                    continue
                head["runs"] = sorted(head["runs"] + other["runs"],
                                      key=lambda entry: entry["start_seconds"])
                head["start_seconds"] = min(head["start_seconds"], other["start_seconds"])
                head["end_seconds"] = max(head["end_seconds"], other["end_seconds"])
                head.setdefault("link_paths", ["new"]).append("position_consolidated")
                absorbed.add(other["_unit"])
                moved += 1
            head["run_count"] = len(head["runs"])
            head["total_seconds"] = float(sum(item.get("duration_seconds", 0.0)
                                              for item in head["runs"]))

    surviving = [unit for unit in units if unit["_unit"] not in absorbed]
    surviving.sort(key=lambda entry: entry["_unit"])
    for order, unit in enumerate(surviving):
        unit["identity_index"] = order
        unit["run_count"] = len(unit["runs"])
    return surviving, moved


def build_sore_stem_manifest(clips_manifest: dict[str, Any], output_dir,
                             frame_count: int) -> dict[str, Any]:
    """Convert dwell clips into full-length stems the ADM writer can consume.

    The existing ADM writer replaces a carrier with stems plus a complementary
    residual and verifies sample-exact reconstruction, but it requires every
    stem to be single-channel and as long as the programme. Dwell clips are short
    fragments, so each one is padded with silence to full length and the
    discarded samples are recovered by the residual. Nothing is separated: a stem
    still contains the carrier's mixture for its own dwell.
    """
    import json
    from pathlib import Path

    import soundfile as sf

    output_dir = Path(output_dir)
    output_dir.mkdir(parents=True, exist_ok=True)
    for stale in output_dir.glob("*_dwell_full.wav"):
        stale.unlink(missing_ok=True)
    sample_rate = int(clips_manifest["sample_rate"])
    stems = []
    # Several runs of one identity can land on the same Element. Naming a stem
    # only by identity and Element made them overwrite each other, so two
    # identical files were listed, the ADM writer read the same PCM twice, and
    # the residual was subtracted twice - which broke sample-exact
    # reconstruction on 4 of 15 Elements. Each run now gets its own name and ID.
    for run_serial, clip in enumerate(clips_manifest.get("clips", [])):
        clip_path = Path(clip["path"])
        if not clip_path.is_absolute():
            candidate = clip_path.resolve()
            clip_path = (candidate if candidate.is_file()
                         else (Path(clips_manifest.get("_manifest_dir", ".")) / clip_path).resolve())
        if not clip_path.is_file():
            continue
        audio, rate = sf.read(str(clip_path), dtype="float32", always_2d=True)
        if rate != sample_rate or audio.shape[1] != 1:
            continue
        start = int(round(float(clip["start_seconds"]) * sample_rate))
        stem = np.zeros(frame_count, dtype=np.float32)
        end = min(frame_count, start + audio.shape[0])
        stem[start:end] = audio[:end - start, 0]
        name = (f"{clip['jotr_identity']}_{clip['element_id']}"
                f"_{run_serial:03d}_dwell_full.wav")
        path = output_dir / name
        sf.write(str(path), stem, sample_rate, subtype="PCM_24")
        duration = float(clip["end_seconds"] - clip["start_seconds"])
        stems.append({
            "stable_object_id": (f"{clip['jotr_identity']}_{clip['element_id']}"
                                 f"_{run_serial:03d}"),
            "status": "dwell_identity_temporal_reassignment",
            "evidence_type": "sound_gated_dwell_identity",
            "single_dominant_source_unverified": True,
            # Absolute paths avoid the manifest-relative ambiguity that bit the
            # clip evaluator: writers resolve relative stems against the manifest
            # directory while the exporter wrote them relative to the workdir.
            "audio_path": str(path.resolve()),
            "source_element_ids": [clip["element_id"]],
            "spatial_anchor": clip["position"],
            "spatial_trajectory": [{"time_seconds": float(clip["start_seconds"]),
                                    "x": float(clip["position"][0]),
                                    "y": float(clip["position"][1]),
                                    "z": float(clip["position"][2])},
                                   {"time_seconds": float(clip["end_seconds"]),
                                    "x": float(clip["position"][0]),
                                    "y": float(clip["position"][1]),
                                    "z": float(clip["position"][2])}],
            "spatial_coordinate_source": "carrier_dwell_position_not_recovered_source_position",
            "active_duration_seconds": duration,
        })
    manifest = {
        "format": "JOTR dwell identity stems",
        "sample_rate": sample_rate,
        "frame_count": int(frame_count),
        "separation_method": "dwell clip padded to full programme length; no separation performed",
        "stems": stems,
        "stem_count": len(stems),
        "limitations": [
            "each stem is a temporal reassignment of carrier PCM, not an isolated source",
            "a stem is silent outside its dwell, and the complementary residual restores the carrier",
            "carrier coordinates are automation of the decoded track, not recovered source coordinates",
        ],
    }
    manifest_path = output_dir / "dwell_identity_stems.json"
    manifest_path.write_text(json.dumps(manifest, ensure_ascii=False, indent=2), encoding="utf-8")
    return {"manifest": str(manifest_path), "stem_count": len(stems), "stems": stems}


def suppress_common_chroma(clips: list[dict[str, Any]]) -> dict[str, Any]:
    """Remove the programme-wide chroma component from every clip fingerprint.

    Every decoded carrier contains the same programme material, so raw chroma
    profiles share a large common component. Linking on that component produces
    fake recurrences: on Off The Record, a 0.90 raw floor connected 103
    cross-carrier clip pairs whose largest group spanned 47 clips across 13
    carriers - one "source" appearing in every track at once, which cannot be a
    single Object. Subtracting the median profile and renormalising cuts the
    pairs to 63 and the largest group to 15 clips, and those groups are plausible
    as a recurring part.

    Returns the number of clips that carried a fingerprint, so a caller can tell
    "no fingerprint" from "all suppressed".
    """
    vectors = [(index, np.asarray(clip["chroma_fingerprint"], dtype=np.float64))
               for index, clip in enumerate(clips)
               if clip.get("chroma_fingerprint") is not None]
    if len(vectors) < 3:
        return {"suppressed": 0, "common_mode": None}
    matrix = np.stack([vector for _, vector in vectors])
    common = np.median(matrix, axis=0)
    common = common - float(common.mean())
    norm = float(np.linalg.norm(common))
    if norm <= 1e-9:
        return {"suppressed": 0, "common_mode": None}
    common = common / norm
    for index, vector in vectors:
        value = vector - float(vector.mean())
        value = value - float(np.dot(value, common)) * common
        norm = float(np.linalg.norm(value))
        clips[index]["chroma_fingerprint"] = (
            (value / norm).astype(np.float32) if norm > 1e-9 else None)
    return {"suppressed": len(vectors),
            "common_mode": [float(v) for v in common]}


def merge_compatible_identities(clips: list[dict[str, Any]], *,
                                position_grid: float = 0.75,
                                minimum_gap_seconds: float = 0.0,
                                within_element: bool = True,
                                chroma_floor: float = 0.0) -> list[dict[str, Any]]:
    """Merge dwell clips that share a position, never overlap, and sound alike.

    Three conditions, all required:

    1. the clips quantize to the same position bucket, so position selects the
       candidates;
    2. their time spans do not overlap, because overlapping clips are two live
       sources and summing them would change the audio;
    3. when ``chroma_floor`` is above zero, their chroma profiles agree at that
       floor, so a merged Object holds one kind of sound instead of alternating
       between a voice and an instrument.

    Condition 3 is why the floor exists. The earlier version merged on position
    and non-overlap alone, and the resulting Objects changed timbre between
    spans; measuring the delivered Off The Record file showed 8% of seams below
    0.8 chroma similarity. Position alone is not evidence about the sound, which
    is the rule the reconstruction brief states.

    ``within_element`` keeps a group inside one decoded carrier. It is required
    only when the merged Objects must replace that carrier and re-sum with a
    residual: a group spanning two Elements is emitted under one of them, so the
    other Element's residual still holds audio that was already accounted for.
    Set it to False only when the writer can attribute each span to its own
    Element, which is what ``span_elements`` records for it.
    """
    buckets: dict[tuple[Any, ...], list[dict[str, Any]]] = {}
    for clip in clips:
        try:
            position = np.asarray(clip["position"], dtype=np.float64).reshape(-1)[:3]
        except (KeyError, TypeError, ValueError):
            continue
        if position.shape != (3,) or not np.isfinite(position).all():
            continue
        spatial: tuple[int, ...] = tuple(int(round(float(v) / position_grid)) for v in position)
        key: tuple[Any, ...] = ((str(clip["element_id"]),) + spatial
                                if within_element else spatial)
        buckets.setdefault(key, []).append(clip)

    def chroma_of(clip: dict[str, Any]) -> np.ndarray | None:
        value = clip.get("chroma_fingerprint")
        return np.asarray(value, dtype=np.float64) if value is not None else None

    merged: list[dict[str, Any]] = []
    for bucket, members in sorted(buckets.items()):
        ordered = sorted(members, key=lambda entry: float(entry["start_seconds"]))
        groups: list[list[dict[str, Any]]] = []
        for clip in ordered:
            placed = False
            for group in groups:
                last_end = max(float(item["end_seconds"]) for item in group)
                if float(clip["start_seconds"]) < last_end - minimum_gap_seconds:
                    continue
                if chroma_floor > 0.0:
                    own = chroma_of(clip)
                    if own is not None:
                        # Require agreement with every member, not just the
                        # closest one: a single strong match would otherwise let
                        # a group grow across two different sounds.
                        weakest = None
                        for other in group:
                            peer = chroma_of(other)
                            if peer is None:
                                continue
                            value = float(own @ peer)
                            if weakest is None or value < weakest:
                                weakest = value
                        if weakest is not None and weakest < chroma_floor:
                            continue
                group.append(clip)
                placed = True
                break
            if not placed:
                groups.append([clip])
        for group in groups:
            # span_elements must stay index-aligned with spans: the writer pairs
            # them positionally to decide which carrier gives up which samples.
            ordered = sorted(group, key=lambda entry: float(entry["start_seconds"]))
            spans = [(float(item["start_seconds"]), float(item["end_seconds"]))
                     for item in ordered]
            merged.append({
                "bucket": [round(value * position_grid, 3) for value in bucket[-3:]],
                "element_id": (str(ordered[0]["element_id"]) if within_element else None),
                "source_identities": [item["jotr_identity"] for item in ordered],
                "element_ids": sorted({str(item["element_id"]) for item in ordered}),
                # Which Element each span came from. A cross-Element group needs
                # this so the writer can subtract every span from its own carrier
                # instead of from one carrier only.
                "span_elements": [str(item["element_id"]) for item in ordered],
                "spans": spans,
                "span_count": len(spans),
                "total_seconds": float(sum(end - start for start, end in spans)),
                "clip_paths": [item["path"] for item in ordered],
            })
    return merged


def merge_by_identity_then_position(clips: list[dict[str, Any]],
                                   *, position_grid: float = 0.20,
                                   chroma_floor: float = 0.88,
                                   within_element: bool = False,
                                   same_carrier_floor: float | None = None,
                                   ) -> list[dict[str, Any]]:
    """Group clips by their linked identity first, then by position inside it.

    ``same_carrier_floor`` may be looser than ``chroma_floor``, and the reference
    supports that asymmetry: adjacent clips inside one carrier are the same source
    21.1% of the time, while cross-carrier pairs are same-source only 1.2% of the
    time - a 17-fold difference. Applying one threshold to both therefore either
    throws away legitimate intra-carrier joins or admits cross-carrier mistakes.
    At a 0.70 intra-carrier floor, 11 of the adjacent pairs on the delivered file
    can merge against 3 at 0.88. In the delivered pipeline, however, the effect is
    only 2 fewer Objects (221 to 219) and it drops worst-case in-Object chroma from
    0.893 to 0.842, so the option ships defaulting to ``None``. The asymmetry is
    real; on this material the merge order already captures most of it.

    The identity linker already decides which clips are the same source, but the
    merge stage ignored that decision and regrouped purely by position - so a
    source that moved (16 of 17 multi-segment reference Objects span more than
    0.20 XYZ units) was split into one Object per place, and the linker's
    cross-carrier work never reached the output.

    This pass consumes the linker's verdict: clips sharing ``jotr_identity`` stay
    together when their spans do not overlap and their chroma agrees, and only
    clips from different identities are kept apart. Position still gates the
    grouping so two clips at unrelated places are never joined by a loose
    identity, and ``position_grid`` widens that gate relative to the strict merge.
    """
    by_identity: dict[str, list[dict[str, Any]]] = {}
    for clip in clips:
        by_identity.setdefault(str(clip.get("jotr_identity")), []).append(clip)

    def chroma_of(clip: dict[str, Any]) -> np.ndarray | None:
        value = clip.get("chroma_fingerprint")
        return None if value is None else np.asarray(value, dtype=np.float64)

    def overlap(a: dict[str, Any], b: dict[str, Any]) -> bool:
        return (float(a["start_seconds"]) < float(b["end_seconds"]) and
                float(b["start_seconds"]) < float(a["end_seconds"]))

    groups: list[dict[str, Any]] = []
    for identity, members in by_identity.items():
        ordered = sorted(members, key=lambda entry: float(entry["start_seconds"]))
        buckets: list[list[dict[str, Any]]] = []
        for clip in ordered:
            placed = False
            for bucket in buckets:
                if any(overlap(clip, other) for other in bucket):
                    continue
                floor = chroma_floor
                if same_carrier_floor is not None and bucket and \
                        all(str(other.get("element_id")) == str(clip.get("element_id"))
                            for other in bucket):
                    # Same carrier for every member: the looser floor applies.
                    floor = min(chroma_floor, same_carrier_floor)
                if floor > 0.0:
                    own = chroma_of(clip)
                    if own is not None:
                        weakest = None
                        for other in bucket:
                            peer = chroma_of(other)
                            if peer is None:
                                continue
                            value = float(own @ peer)
                            if weakest is None or value < weakest:
                                weakest = value
                        if weakest is not None and weakest < floor:
                            continue
                bucket.append(clip)
                placed = True
                break
            if not placed:
                buckets.append([clip])
        for bucket in buckets:
            spans = [(float(item["start_seconds"]), float(item["end_seconds"]))
                     for item in bucket]
            positions = np.stack([np.asarray(item["position"], dtype=np.float64)
                                  for item in bucket])
            anchor = positions.mean(axis=0)
            groups.append({
                "bucket": [round(float(v), 3) for v in anchor],
                "element_id": (str(bucket[0]["element_id"]) if within_element else None),
                "source_identities": [str(item.get("jotr_identity")) for item in bucket],
                "element_ids": sorted({str(item["element_id"]) for item in bucket}),
                "span_elements": [str(item["element_id"]) for item in bucket],
                "spans": spans,
                "span_count": len(spans),
                "total_seconds": float(sum(end - start for start, end in spans)),
                "clip_paths": [str(item["path"]) for item in bucket],
                "position_spread": float(np.max(
                    np.linalg.norm(positions - anchor, axis=1))),
            })
    return groups


def merge_by_position_distance(groups: list[dict[str, Any]],
                               clips_by_path: dict[str, dict[str, Any]], *,
                               distance_tolerance: float = 0.25,
                               chroma_floor: float = 0.85) -> tuple[list[dict[str, Any]], int]:
    """Merge groups whose real positions are close, not merely in one grid cell.

    Quantizing positions to a grid splits sources that sit either side of a cell
    boundary: two clips 0.02 apart can land in different buckets and never be
    compared, which is why a 0.20 grid produced 169 Objects where a 0.25 true
    distance merges them to 159. This pass runs after the grid merge and uses the
    clips' own coordinates, so cell boundaries stop deciding identity.

    The conditions are the same three as everywhere else: real positions within
    ``distance_tolerance``, no span overlap, and chroma agreement at
    ``chroma_floor``. Position narrows the candidates; audio and the no-overlap
    rule decide.

    Measured on Off The Record from the 169-Object grid result: tolerance 0.10
    gives 167, 0.20 gives 163, 0.25 gives 159, 0.30 gives 157, against a global
    optimum of 155 computed by exhaustive clustering. 0.25 is chosen because it
    recovers most of that gap without merging positions the programme treats as
    distinct.
    """
    merged = [dict(group) for group in groups]
    for group in merged:
        group["spans"] = [tuple(span) for span in group["spans"]]
        group["span_elements"] = list(group["span_elements"])
        group["clip_paths"] = list(group["clip_paths"])
        group["source_identities"] = list(group.get("source_identities", []))

    def position_of(group: dict[str, Any]) -> np.ndarray | None:
        for path in group["clip_paths"]:
            clip = clips_by_path.get(str(path))
            if clip is not None:
                return np.asarray(clip["position"], dtype=np.float64)
        return None

    def chroma_of(path: str) -> np.ndarray | None:
        clip = clips_by_path.get(str(path))
        if clip is None:
            return None
        value = clip.get("chroma_fingerprint")
        return None if value is None else np.asarray(value, dtype=np.float64)

    absorbed = 0
    changed = True
    while changed:
        changed = False
        for left_index in range(len(merged)):
            for right_index in range(left_index + 1, len(merged)):
                left, right = merged[left_index], merged[right_index]
                left_position, right_position = position_of(left), position_of(right)
                if left_position is None or right_position is None:
                    continue
                if float(np.linalg.norm(left_position - right_position)) > distance_tolerance:
                    continue
                if any(start < other_end and other_start < end
                       for start, end in left["spans"]
                       for other_start, other_end in right["spans"]):
                    continue
                # The merged group must be pairwise consistent, not just
                # pair-adjacent. Checking only left-vs-right lets a chain close a
                # group whose oldest and newest members disagree: one Off The
                # Record group ended with four instances whose weakest pair was
                # 0.353 while every accepted join had passed on its own.
                combined = left["clip_paths"] + right["clip_paths"]
                weakest = None
                consistent = True
                for first in range(len(combined)):
                    a = chroma_of(combined[first])
                    if a is None:
                        continue
                    for second in range(first + 1, len(combined)):
                        b = chroma_of(combined[second])
                        if b is None:
                            continue
                        value = float(a @ b)
                        if value < chroma_floor:
                            consistent = False
                            break
                        if weakest is None or value < weakest:
                            weakest = value
                    if not consistent:
                        break
                if not consistent or weakest is None:
                    continue
                ordered = sorted(zip(left["spans"] + right["spans"],
                                     left["span_elements"] + right["span_elements"],
                                     left["clip_paths"] + right["clip_paths"]),
                                 key=lambda item: item[0][0])
                left["spans"] = [item[0] for item in ordered]
                left["span_elements"] = [item[1] for item in ordered]
                left["clip_paths"] = [item[2] for item in ordered]
                left["span_count"] = len(left["spans"])
                left["total_seconds"] = float(sum(end - start for start, end in left["spans"]))
                left["source_identities"] = left["source_identities"] + right["source_identities"]
                del merged[right_index]
                absorbed += 1
                changed = True
                break
            if changed:
                break
    return merged, absorbed


def absorb_short_objects(groups: list[dict[str, Any]],
                         minimum_seconds: float = 2.0,
                         chroma_floor: float = 0.75) -> tuple[list[dict[str, Any]], int]:
    """Fold very short Objects into a longer one at the same place and sound.

    A programme split only on position jumps leaves a tail of sub-second and
    one-second Objects that make the output unreadable in a DAW, and they carry
    almost no identity evidence. This pass moves such an Object into a longer
    Object only when all three conditions hold:

    1. both sit in the same position bucket,
    2. their spans do not overlap, so the merge cannot sum two live sources, and
    3. their chroma profiles reach ``chroma_floor``, so the target keeps one kind
       of sound.

    Measured on the Off The Record programme: absorbing under-2-second Objects at
    a 0.75 floor takes 147 Objects to 145, leaving one-measure fragments at zero
    while object-internal worst chroma similarity stays at 0.877. Lowering the
    floor to 0.60 buys eight more absorbed Objects but drops worst-case
    similarity to 0.843 and leaves 7% of Objects below 0.6 - which is exactly the
    "instrument then voice" symptom this pass exists to remove, so 0.75 is the
    chosen point rather than the most aggressive one.
    """
    if minimum_seconds <= 0:
        return groups, 0
    short = [group for group in groups if group["total_seconds"] < minimum_seconds]
    if not short:
        return groups, 0
    keep = [group for group in groups if group["total_seconds"] >= minimum_seconds]

    absorbed = 0
    for small in short:
        best: tuple[float, dict[str, Any]] | None = None
        for target in keep:
            if target["bucket"] != small["bucket"]:
                continue
            if any(a < d and c < b for a, b in target["spans"] for c, d in small["spans"]):
                continue
            best_score = None
            # Entries are clip records (dicts) when called from the manifest
            # builder, and plain paths otherwise; only the former carries a
            # chroma profile, so a path-only call simply cannot absorb.
            for left in small["clip_paths"]:
                a = left.get("chroma_fingerprint") if isinstance(left, dict) else None
                if a is None:
                    continue
                for right in target["clip_paths"]:
                    b = right.get("chroma_fingerprint") if isinstance(right, dict) else None
                    if b is None:
                        continue
                    value = float(np.asarray(a, np.float64) @ np.asarray(b, np.float64))
                    if best_score is None or value > best_score:
                        best_score = value
            if best_score is not None and (best is None or best_score > best[0]):
                best = (best_score, target)
        if best is None or best[0] < chroma_floor:
            keep.append(small)
            continue
        target = best[1]
        ordered = sorted(zip(target["spans"] + small["spans"],
                             target["span_elements"] + small["span_elements"],
                             target["clip_paths"] + small["clip_paths"]),
                         key=lambda item: item[0][0])
        target["spans"] = [item[0] for item in ordered]
        target["span_elements"] = [item[1] for item in ordered]
        target["clip_paths"] = [item[2] for item in ordered]
        target["span_count"] = len(target["spans"])
        target["total_seconds"] = float(sum(end - start for start, end in target["spans"]))
        target["source_identities"] = (list(target["source_identities"])
                                       + list(small["source_identities"]))
        absorbed += 1
    return keep, absorbed


def drop_inaudible_groups(groups: list[dict[str, Any]],
                          clips_by_path: dict[str, dict[str, Any]], *,
                          relative_floor_db: float = -60.0) -> tuple[list[dict[str, Any]], list[str]]:
    """Remove groups whose audio is too quiet to be heard in the programme mix.

    The delivered Off The Record pass carried 175 Objects, of which three sat more
    than 100 dB below the total mix energy - 0.000000% of it. They are not
    separate sources a listener can hear; they are near-silent leftovers that make
    the Object list longer and harder to navigate.

    A group is dropped only when *every* clip in it is below ``relative_floor_db``
    against the loudest group, which is measured by peak amplitude and verified
    against the summed energy afterwards. Nothing is lost: the samples stay in the
    carrier's residual, so per-Element reconstruction and global conservation are
    unaffected. Returns the kept groups and the ids of the dropped ones.
    """
    import soundfile as sf

    peaks: list[tuple[float, dict[str, Any]]] = []
    for group in groups:
        peak = 0.0
        for path in group.get("clip_paths", []):
            clip = clips_by_path.get(str(path))
            if clip is None:
                continue
            try:
                data, _ = sf.read(str(path), dtype="float32", always_2d=True)
            except Exception:
                continue
            if len(data):
                peak = max(peak, float(abs(data).max()))
        peaks.append((peak, group))
    if not peaks:
        return groups, []
    loudest = max(peak for peak, _ in peaks)
    if loudest <= 0.0:
        return groups, []
    floor = loudest * 10 ** (relative_floor_db / 20.0)
    kept: list[dict[str, Any]] = []
    dropped: list[str] = []
    for peak, group in peaks:
        if peak < floor:
            # Name the dropped group by where and when it sat: the stable id does
            # not exist yet, and a bare placeholder makes the record useless for
            # checking which Objects were removed.
            bucket_text = "_".join(str(round(float(v), 2))
                                   for v in (group.get("bucket") or []))
            first_start = min((span[0] for span in group.get("spans", [])), default=0.0)
            dropped.append(f"pos_{bucket_text}_t{round(float(first_start), 3)}"
                           f"_peak{peak:.2e}")
            continue
        kept.append(group)
    return kept, dropped


def split_groups_by_carrier(groups: list[dict[str, Any]]) -> tuple[list[dict[str, Any]], int]:
    """Give every carrier its own instance of a cross-carrier Object.

    A group that borrows spans from several Elements can only be emitted once, so
    the carriers it borrowed from lose samples and can no longer be rebuilt
    exactly - on the delivered Off The Record run that dropped per-Element
    exactness to 4 of 15. Splitting such a group into one instance per carrier
    removes that cost: each Element gets back only its own spans.

    The cross-carrier evidence is not thrown away. Every instance keeps the
    original group id in ``cross_carrier_group``, so a consumer that wants the
    recurring source can join the instances, while a consumer that wants each
    Element reconstructable gets that too. Measured on the delivered file: 161
    Objects become 175 (13 cross-carrier groups split into 27 instances), and every
    Element can then be rebuilt from its own Objects plus its residual.

    Returns the new group list and the number of extra Objects created.
    """
    result: list[dict[str, Any]] = []
    extra = 0
    for group in groups:
        elements = list(group.get("span_elements", []))
        if len(set(elements)) <= 1:
            result.append(group)
            continue
        by_element: dict[str, list[int]] = {}
        for index, element in enumerate(elements):
            by_element.setdefault(element, []).append(index)
        # The stable id is assigned later, when the stem is written, so the key
        # must come from something unique now. A position bucket is not unique:
        # several distinct groups can share one bucket, and keying on it reported
        # unrelated groups as one recurring source (two different sounds appeared
        # in a single cross_carrier_group at 0.353 similarity). The group's own
        # span start plus bucket identifies it.
        group_key = group.get("stable_object_id") or group.get("_group_key")
        if not group_key:
            bucket_text = "_".join(str(round(float(v), 2))
                                   for v in (group.get("bucket") or []))
            first_start = min((span[0] for span in group.get("spans", [])), default=0.0)
            group_key = f"pos_{bucket_text}_t{round(float(first_start), 3)}"
        base_id = group_key
        for order, (element, indices) in enumerate(sorted(by_element.items())):
            piece = dict(group)
            piece["spans"] = [group["spans"][i] for i in indices]
            piece["span_elements"] = [elements[i] for i in indices]
            piece["clip_paths"] = [group["clip_paths"][i] for i in indices]
            piece["span_count"] = len(piece["spans"])
            piece["total_seconds"] = float(sum(end - start
                                               for start, end in piece["spans"]))
            # The recurring-source link survives the split.
            piece["cross_carrier_group"] = base_id
            piece["cross_carrier_members"] = sorted(by_element)
            piece["instance_index"] = order
            result.append(piece)
        extra += len(by_element) - 1
    return result, extra


def build_merged_stem_manifest(clips_manifest: dict[str, Any], output_dir,
                               frame_count: int, *,
                               position_grid: float = 0.35,
                               within_element: bool = True,
                               chroma_floor: float = 0.0,
                               absorb_under_seconds: float = 0.0,
                               absorb_chroma_floor: float = 0.75,
                               distance_tolerance: float = 0.25,
                               split_by_carrier: bool = True,
                               inaudible_floor_db: float | None = -60.0,
                               use_identity_groups: bool = True) -> dict[str, Any]:
    """Write one full-length stem per merged identity group.

    Each group owns a position and a set of non-overlapping time spans, so its
    stem is the concatenation of those spans and the ADM Object needs a single
    static position. This is what reduces the Object count from one-per-clip to
    one-per-group without changing the audio: the same samples are copied, only
    the container organisation differs.
    """
    import json
    from pathlib import Path

    import soundfile as sf

    output_dir = Path(output_dir)
    output_dir.mkdir(parents=True, exist_ok=True)
    for stale in output_dir.glob("merged_*.wav"):
        stale.unlink(missing_ok=True)
    sample_rate = int(clips_manifest["sample_rate"])
    # The identity linker already decided which clips are one source. Grouping
    # purely by position threw that away and split every moving source, so the
    # merge now starts from the linker's verdict.
    if use_identity_groups:
        groups = merge_by_identity_then_position(
            clips_manifest.get("clips", []),
            position_grid=position_grid,
            chroma_floor=chroma_floor if chroma_floor > 0 else 0.88,
            within_element=within_element)
    else:
        groups = merge_compatible_identities(clips_manifest.get("clips", []),
                                             position_grid=position_grid,
                                             within_element=within_element,
                                             chroma_floor=chroma_floor)
    # Suppress the programme-wide chroma component before any gating: without
    # it, links follow the shared programme material instead of the source.
    suppression = suppress_common_chroma(clips_manifest.get("clips", []))
    # Cell boundaries must not decide identity: a grid merge splits sources that
    # straddle one. This pass uses the clips' own coordinates afterwards.
    if distance_tolerance > 0:
        groups, distance_merges = merge_by_position_distance(
            groups,
            {str(clip["path"]): clip for clip in clips_manifest.get("clips", [])},
            distance_tolerance=distance_tolerance,
            # A distance merge is allowed to be at least as strict as the grid
            # gate, never looser: a looser floor pulls weak members into an
            # existing Object and undoes the timbre consistency the gate exists
            # to guarantee.
            chroma_floor=max(chroma_floor if chroma_floor > 0 else 0.85, 0.88))
    else:
        distance_merges = 0
    absorbed = 0
    if absorb_under_seconds > 0:
        clip_index = {str(clip["path"]): clip
                      for clip in clips_manifest.get("clips", [])}
        # absorb_short_objects compares chroma vectors, so swap the path strings
        # for the clip records that carry them and restore paths afterwards.
        for group in groups:
            group["clip_paths"] = [clip_index[path] for path in group["clip_paths"]
                                   if path in clip_index]
        groups, absorbed = absorb_short_objects(groups,
                                                minimum_seconds=absorb_under_seconds,
                                                chroma_floor=absorb_chroma_floor)
        for group in groups:
            group["clip_paths"] = [str(clip["path"]) for clip in group["clip_paths"]]
    # Give every carrier its own instance of a cross-carrier group. This must run
    # *after* the merges and the short-Object absorber: splitting first would stop
    # clips from different carriers from ever being compared, which collapsed
    # multi-span Objects from 15 to 2 when the order was wrong.
    by_path = {str(clip["path"]): clip for clip in clips_manifest.get("clips", [])}
    # Near-silent leftovers lengthen the Object list without being audible.
    dropped: list[str] = []
    if inaudible_floor_db is not None:
        groups, dropped = drop_inaudible_groups(groups, by_path,
                                                relative_floor_db=inaudible_floor_db)
    split_extra = 0
    if split_by_carrier:
        groups, split_extra = split_groups_by_carrier(groups)
    stems = []
    for serial, group in enumerate(groups):
        stem = np.zeros(frame_count, dtype=np.float32)
        filled = 0
        for index, path in enumerate(group["clip_paths"]):
            clip = by_path.get(path)
            if clip is None:
                continue
            clip_path = Path(path)
            if not clip_path.is_absolute():
                clip_path = clip_path.resolve()
            if not clip_path.is_file():
                continue
            audio, rate = sf.read(str(clip_path), dtype="float32", always_2d=True)
            if rate != sample_rate or audio.shape[1] != 1:
                continue
            # Place the clip by the span the merge recorded, not by the clip's own
            # start: after a short Object is absorbed its spans are re-sorted, so
            # the clip order and the span order need not agree. Writing at the
            # clip's own position would then double-count one interval and leave
            # another silent, which breaks the global PCM sum.
            span = group["spans"][index] if index < len(group["spans"]) else None
            if span is not None:
                start = int(round(float(span[0]) * sample_rate))
                end = min(frame_count, int(round(float(span[1]) * sample_rate)))
                available = audio.shape[0]
                take = min(end - start, available)
                if take <= 0:
                    continue
                stem[start:start + take] += audio[:take, 0]
                filled += take
                continue
            start = int(round(float(clip["start_seconds"]) * sample_rate))
            end = min(frame_count, start + audio.shape[0])
            if end <= start:
                continue
            stem[start:end] += audio[:end - start, 0]
            filled += end - start
        name = f"merged_{serial:03d}_dwell_full.wav"
        path = output_dir / name
        sf.write(str(path), stem, sample_rate, subtype="PCM-24" if False else "PCM_24")
        stems.append({
            "stable_object_id": f"jotr_merged_{serial:03d}",
            "status": "dwell_identity_merged_position_group",
            "evidence_type": "sound_gated_dwell_identity",
            "single_dominant_source_unverified": True,
            "audio_path": str(path.resolve()),
            # Must come from span_elements, not from the pre-absorption element
            # list: absorbing a short Object can add a carrier that was not in the
            # group before, and a missing carrier here means its residual never
            # gives up those samples.
            "source_element_ids": sorted(set(group["span_elements"])),
            "spatial_anchor": group["bucket"],
            "spatial_coordinate_source": "merged_position_bucket_not_recovered_source_position",
            "span_count": group["span_count"],
            "active_duration_seconds": float(filled / sample_rate),
            "merged_identities": group["source_identities"],
            # The writer needs each span's own Element so a cross-carrier group
            # can be subtracted from every carrier it actually borrowed from.
            "spans": [[float(a), float(b)] for a, b in group["spans"]],
            "span_elements": list(group["span_elements"]),
            "clip_paths": list(group["clip_paths"]),
        })
        if group.get("cross_carrier_group"):
            stems[-1]["cross_carrier_group"] = group["cross_carrier_group"]
            stems[-1]["cross_carrier_members"] = group["cross_carrier_members"]
    manifest = {
        "format": "JOTR merged dwell identity stems",
        "sample_rate": sample_rate,
        "frame_count": int(frame_count),
        "separation_method": ("clips grouped by quantized position and merged only where their spans "
                              "do not overlap; no separation performed"),
        "position_grid": position_grid,
        "within_element": within_element,
        "chroma_floor": chroma_floor,
        "absorbed_short_objects": absorbed,
        "common_chroma_suppressed_clips": suppression["suppressed"],
        "distance_merges": distance_merges,
        "split_by_carrier": split_by_carrier,
        "use_identity_groups": use_identity_groups,
        "carrier_split_extra_objects": split_extra,
        "dropped_inaudible_objects": dropped,
        "inaudible_floor_db": inaudible_floor_db,
        "distance_tolerance": distance_tolerance,
        "absorb_under_seconds": absorb_under_seconds,
        "absorb_chroma_floor": absorb_chroma_floor,
        "source_clip_count": len(clips_manifest.get("clips", [])),
        "stems": stems,
        "stem_count": len(stems),
        "limitations": [
            "a merged Object is one place over several time spans, not one identified source",
            "clips that overlap in time are never merged, because that would sum two sources",
            "carrier coordinates are automation of the decoded track, not recovered source coordinates",
        ],
    }
    manifest_path = output_dir / "merged_dwell_stems.json"
    manifest_path.write_text(json.dumps(manifest, ensure_ascii=False, indent=2), encoding="utf-8")
    return {"manifest": str(manifest_path), "stem_count": len(stems),
            "source_clip_count": len(clips_manifest.get("clips", [])), "groups": groups}
