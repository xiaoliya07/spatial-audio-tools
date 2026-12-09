from __future__ import annotations

import json
from pathlib import Path
from typing import Any

import numpy as np
import soundfile as sf
from scipy.signal import resample_poly

from .io import read_embedded_adm
from .opke.engine import _position_at


def _read_tracks(path: Path, indices: list[int], start: int, count: int) -> np.ndarray:
    with sf.SoundFile(str(path)) as stream:
        if start < 0 or start + count > len(stream):
            raise ValueError("Requested evaluation window falls outside one of the files")
        stream.seek(start)
        audio = stream.read(count, dtype="float32", always_2d=True)
    if not indices or min(indices) < 0 or max(indices) >= audio.shape[1]:
        raise ValueError(f"ADM track index is outside the channel count in {path}")
    return audio[:, indices].copy()


def _correlation_matrix(reference: np.ndarray, observed: np.ndarray) -> np.ndarray:
    reference = np.asarray(reference, dtype=np.float32)
    observed = np.asarray(observed, dtype=np.float32)
    reference -= reference.mean(axis=0, keepdims=True)
    observed -= observed.mean(axis=0, keepdims=True)
    ref_norm = np.maximum(np.linalg.norm(reference, axis=0), 1e-12)
    obs_norm = np.maximum(np.linalg.norm(observed, axis=0), 1e-12)
    reference /= ref_norm
    observed /= obs_norm
    return reference.T @ observed


def _lag_correlation(reference: np.ndarray, observed: np.ndarray, lag: int) -> float:
    """Pearson correlation; positive lag means observed audio starts later."""
    n = min(len(reference), len(observed))
    if lag >= 0:
        ref = reference[:n - lag or n]
        obs = observed[lag:lag + len(ref)]
    else:
        obs = observed[:n + lag]
        ref = reference[-lag:-lag + len(obs)]
    if len(ref) < 32 or len(ref) != len(obs):
        return 0.0
    ref = np.asarray(ref, dtype=np.float64)
    obs = np.asarray(obs, dtype=np.float64)
    ref -= ref.mean()
    obs -= obs.mean()
    denominator = float(np.linalg.norm(ref) * np.linalg.norm(obs))
    return float(np.dot(ref, obs) / denominator) if denominator > 1e-12 else 0.0


def _trajectory_position_at(track: dict[str, Any], time_seconds: float) -> np.ndarray | None:
    """Interpolate ADM position only inside its declared trajectory support."""
    points = track.get("trajectory")
    if not isinstance(points, list) or not points:
        return _position_at(track, time_seconds)
    parsed = []
    for point in points:
        if not isinstance(point, dict):
            continue
        try:
            point_time = float(point.get("time_seconds", point.get("time", point.get("t", 0.0))))
        except (TypeError, ValueError):
            continue
        raw_position = ([point[key] for key in ("x", "y", "z")]
                        if all(key in point for key in ("x", "y", "z")) else
                        point.get("position", point.get("coordinates", point.get("cartesian"))))
        try:
            position = np.asarray(raw_position, dtype=np.float64).reshape(-1)[:3]
        except (TypeError, ValueError):
            continue
        if position.size == 3 and np.all(np.isfinite(position)) and np.isfinite(point_time):
            parsed.append((point_time, position))
    if not parsed:
        return None
    parsed.sort(key=lambda item: item[0])
    times = np.asarray([item[0] for item in parsed], dtype=np.float64)
    positions = np.stack([item[1] for item in parsed])
    if len(times) == 1:
        return positions[0].astype(np.float32)
    if time_seconds < times[0] or time_seconds > times[-1]:
        return None
    right = int(np.searchsorted(times, time_seconds, side="left"))
    if right == 0:
        return positions[0].astype(np.float32)
    if right >= len(times):
        return positions[-1].astype(np.float32)
    if times[right] == time_seconds:
        return positions[right].astype(np.float32)
    left = right - 1
    duration = times[right] - times[left]
    if duration <= 0:
        return positions[left].astype(np.float32)
    weight = (time_seconds - times[left]) / duration
    return ((1.0 - weight) * positions[left] + weight * positions[right]).astype(np.float32)


def _trajectory_error(decoded_track: dict[str, Any], reference_track: dict[str, Any],
                      start_seconds: float, end_seconds: float,
                      decoded_offset_seconds: float) -> dict[str, Any]:
    times = np.linspace(start_seconds, end_seconds, num=9, endpoint=False)
    errors = []
    for time_value in times:
        decoded_position = _trajectory_position_at(decoded_track, float(time_value + decoded_offset_seconds))
        reference_position = _trajectory_position_at(reference_track, float(time_value))
        if decoded_position is not None and reference_position is not None:
            errors.append(float(np.linalg.norm(decoded_position - reference_position)))
    if not errors:
        return {"position_rmse_xyz": None, "position_median_error_xyz": None,
                "position_sample_count": 0}
    error_array = np.asarray(errors, dtype=np.float64)
    return {"position_rmse_xyz": float(np.sqrt(np.mean(error_array ** 2))),
            "position_median_error_xyz": float(np.median(error_array)),
            "position_sample_count": len(errors)}


def _factor_dominant_position_error(candidate_trajectory: list[dict[str, Any]],
                                    carrier_track: dict[str, Any],
                                    reference_track: dict[str, Any],
                                    start_seconds: float, end_seconds: float,
                                    decoded_offset_seconds: float) -> dict[str, Any]:
    """Compare source-coordinate hints only at factor-dominant samples.

    A whole-window RMSE can penalize coordinates during frames where an NMF
    factor is inactive. This metric evaluates the candidate's actual spatial
    evidence points and compares the carrier at those same decoded times.
    """
    candidate_errors: list[float] = []
    carrier_errors: list[float] = []
    for point in candidate_trajectory:
        try:
            time_value = float(point["time_seconds"])
            dominance = float(point.get("factor_dominance", 1.0))
            position = np.asarray([point[axis] for axis in ("x", "y", "z")], dtype=np.float64)
        except (KeyError, TypeError, ValueError):
            continue
        if (time_value < start_seconds or time_value > end_seconds or dominance < 0.65
                or position.shape != (3,) or not np.all(np.isfinite(position))):
            continue
        reference_position = _trajectory_position_at(
            reference_track, time_value - decoded_offset_seconds)
        if reference_position is None:
            continue
        candidate_errors.append(float(np.linalg.norm(position - reference_position)))
        carrier_position = _trajectory_position_at(carrier_track, time_value)
        if carrier_position is not None:
            carrier_errors.append(float(np.linalg.norm(carrier_position - reference_position)))

    def summary(errors: list[float]) -> tuple[float | None, int]:
        if not errors:
            return None, 0
        values = np.asarray(errors, dtype=np.float64)
        return float(np.sqrt(np.mean(values ** 2))), len(errors)

    candidate_rmse, candidate_count = summary(candidate_errors)
    carrier_rmse, carrier_count = summary(carrier_errors)
    return {"factor_dominant_position_rmse_xyz": candidate_rmse,
            "factor_dominant_position_sample_count": candidate_count,
            "carrier_at_factor_dominant_position_rmse_xyz": carrier_rmse,
            "carrier_at_factor_dominant_position_sample_count": carrier_count}


def estimate_pcm_alignment(reference: np.ndarray, observed: np.ndarray,
                           max_lag_samples: int, coarse_step: int = 32,
                           sample_rate: int = 48000) -> dict[str, Any]:
    """Estimate sample offset for a known-corresponding PCM pair."""
    reference = np.asarray(reference, dtype=np.float32).reshape(-1)
    observed = np.asarray(observed, dtype=np.float32).reshape(-1)
    if len(reference) < 32 or len(observed) < 32 or max_lag_samples < 0:
        raise ValueError("Need nonempty PCM and a nonnegative lag search range")
    step = max(1, int(coarse_step))
    coarse = range(-max_lag_samples, max_lag_samples + 1, step)
    best_lag = max(coarse, key=lambda lag: abs(_lag_correlation(reference, observed, lag)))
    best_score = abs(_lag_correlation(reference, observed, best_lag))
    for lag in range(max(-max_lag_samples, best_lag - step),
                     min(max_lag_samples, best_lag + step) + 1):
        score = abs(_lag_correlation(reference, observed, lag))
        if score > best_score:
            best_lag, best_score = lag, score
    return {"offset_samples": int(best_lag), "offset_seconds": float(best_lag / sample_rate),
            "absolute_correlation": float(best_score),
            "sign_convention": "positive means the decoded/observed signal is delayed relative to the reference"}


def _estimate_adm_alignment(decoded_path: Path, reference_path: Path,
                            decoded_tracks: list[dict[str, Any]],
                            reference_tracks: list[dict[str, Any]], sample_rate: int,
                            decoded_frames: int, reference_frames: int,
                            window_samples: int, max_lag_samples: int,
                            probe_windows: int = 7) -> dict[str, Any]:
    shared_duration = min(decoded_frames, reference_frames) / sample_rate
    first_start = max_lag_samples
    last_start = int(shared_duration * sample_rate) - window_samples - max_lag_samples
    if last_start < first_start:
        return {"offset_samples": 0, "offset_seconds": 0.0,
                "method": "insufficient overlapping duration; defaulted to zero", "evidence": []}
    starts = np.unique(np.linspace(first_start, last_start,
                                   num=max(1, probe_windows), dtype=int))
    pairs = []
    decoded_indices = [int(t["track_index"]) - 1 for t in decoded_tracks]
    reference_indices = [int(t["track_index"]) - 1 for t in reference_tracks]
    for start in starts:
        observed = _read_tracks(decoded_path, decoded_indices,
                                int(start), window_samples)
        reference = _read_tracks(reference_path, reference_indices,
                                 int(start), window_samples)
        correlations = _correlation_matrix(reference, observed)
        flat = int(np.argmax(np.abs(correlations)))
        ref_index, obs_index = np.unravel_index(flat, correlations.shape)
        score = float(correlations[ref_index, obs_index])
        if abs(score) < 0.20:
            continue
        lag = estimate_pcm_alignment(reference[:, ref_index],
                                     observed[:, obs_index], max_lag_samples,
                                     sample_rate=sample_rate)
        pairs.append({"probe_start_seconds": float(start / sample_rate),
                      "reference_object_id": reference_tracks[ref_index].get("original_adm_object_id"),
                      "decoded_object_id": decoded_tracks[obs_index].get("original_adm_object_id"),
                      "zero_lag_correlation": score, **lag})
    if not pairs:
        return {"offset_samples": 0, "offset_seconds": 0.0,
                "method": "no reliable PCM pair; defaulted to zero", "evidence": []}
    # Use the densest offset cluster across time; a highly periodic source can
    # produce a stronger but incorrect correlation peak one cycle away.
    tolerance = max(32, int(round(0.002 * sample_rate)))
    clusters = [[item for item in pairs
                 if abs(item["offset_samples"] - anchor["offset_samples"]) <= tolerance]
                for anchor in pairs]
    selected = max(clusters, key=lambda group: (
        len(group), sum(abs(item["zero_lag_correlation"]) for item in group)))
    offsets = np.asarray([item["offset_samples"] for item in selected], dtype=np.int64)
    offset = int(np.median(offsets))
    return {"offset_samples": offset, "offset_seconds": offset / sample_rate,
            "method": "median of the densest lag cluster across Object PCM matches",
            "lag_cluster_tolerance_samples": tolerance,
            "inlier_count": len(selected), "probe_count": len(pairs),
            "evidence": selected,
            "rejected_lag_peaks": [item for item in pairs if item not in selected]}


def evaluate_adm_ground_truth(decoded_path: str | Path, reference_path: str | Path,
                              output_path: str | Path | None = None, *,
                              alignment_samples: int | None = None,
                              window_seconds: float = 4.0,
                              hop_seconds: float = 4.0,
                              max_alignment_ms: float = 100.0,
                              minimum_strong_correlation: float = 0.50) -> dict[str, Any]:
    """Compare reconstructed ADM Object PCM/positions with a genuine ADM reference.

    This is a Ground Truth evaluation utility. Matched Object IDs are reported
    as evaluation labels only and are never imported into JOTR inference.
    """
    decoded_path, reference_path = Path(decoded_path), Path(reference_path)
    decoded_meta, reference_meta = read_embedded_adm(decoded_path), read_embedded_adm(reference_path)
    decoded_tracks = sorted(decoded_meta.get("element_tracks", []), key=lambda t: int(t["track_index"]))
    reference_tracks = sorted(reference_meta.get("element_tracks", []), key=lambda t: int(t["track_index"]))
    if not decoded_tracks or not reference_tracks:
        raise ValueError("Both files must contain embedded ADM Object mappings")
    decoded_info, reference_info = sf.info(str(decoded_path)), sf.info(str(reference_path))
    if decoded_info.samplerate != reference_info.samplerate:
        raise ValueError("Ground Truth comparison requires matching sample rates")
    sample_rate = int(decoded_info.samplerate)
    window_samples = int(round(window_seconds * sample_rate))
    hop_samples = max(1, int(round(hop_seconds * sample_rate)))
    max_lag = int(round(max_alignment_ms * sample_rate / 1000.0))
    if window_samples < 32:
        raise ValueError("window_seconds is too short")
    if alignment_samples is None:
        alignment = _estimate_adm_alignment(
            decoded_path, reference_path, decoded_tracks, reference_tracks,
            sample_rate, decoded_info.frames, reference_info.frames,
            window_samples, max_lag)
    else:
        alignment = {"offset_samples": int(alignment_samples),
                     "offset_seconds": float(alignment_samples / sample_rate),
                     "method": "user-specified offset"}
    offset = int(alignment["offset_samples"])
    decoded_indices = [int(t["track_index"]) - 1 for t in decoded_tracks]
    reference_indices = [int(t["track_index"]) - 1 for t in reference_tracks]
    shared_duration = min(decoded_info.frames, reference_info.frames) / sample_rate
    windows = []
    start = 0
    while start + window_samples <= int(shared_duration * sample_rate):
        decoded_start = start + offset
        if decoded_start < 0 or decoded_start + window_samples > decoded_info.frames:
            start += hop_samples
            continue
        ref_audio = _read_tracks(reference_path, reference_indices, start, window_samples)
        dec_audio = _read_tracks(decoded_path, decoded_indices, decoded_start, window_samples)
        correlations = _correlation_matrix(ref_audio, dec_audio)
        reference_rms = np.sqrt(np.mean(np.square(ref_audio, dtype=np.float64), axis=0))
        reference_activity_floor = max(float(reference_rms.max(initial=0.0)) * 1e-4, 1e-9)
        active_reference_indices = np.flatnonzero(reference_rms >= reference_activity_floor)
        window = {"start_seconds": start / sample_rate,
                  "decoded_start_seconds": decoded_start / sample_rate,
                  "end_seconds": (start + window_samples) / sample_rate,
                  "elements": []}
        center_reference = (start + window_samples / 2) / sample_rate
        center_decoded = (decoded_start + window_samples / 2) / sample_rate
        for element_index, decoded_track in enumerate(decoded_tracks):
            order = active_reference_indices[
                np.argsort(np.abs(correlations[active_reference_indices, element_index]))[::-1][:5]
            ] if len(active_reference_indices) else np.asarray([], dtype=int)
            matches = []
            for ref_index in order:
                reference_track = reference_tracks[int(ref_index)]
                r = float(correlations[int(ref_index), element_index])
                ref_position = _trajectory_position_at(reference_track, center_reference)
                dec_position = _trajectory_position_at(decoded_track, center_decoded)
                distance = (float(np.linalg.norm(ref_position - dec_position))
                            if ref_position is not None and dec_position is not None else None)
                trajectory_error = _trajectory_error(
                    decoded_track, reference_track,
                    start / sample_rate, (start + window_samples) / sample_rate,
                    offset / sample_rate)
                matches.append({"reference_object_id": reference_track.get("original_adm_object_id"),
                                "correlation": r,
                                "reference_position_xyz": (ref_position.tolist()
                                                            if ref_position is not None else None),
                                "decoded_carrier_position_xyz": (dec_position.tolist()
                                                                  if dec_position is not None else None),
                                "position_distance_xyz": distance,
                                **trajectory_error})
            dec_position = _trajectory_position_at(decoded_track, center_decoded)
            spatial_matches = []
            if dec_position is not None:
                for reference_index in active_reference_indices:
                    reference_track = reference_tracks[int(reference_index)]
                    ref_position = _trajectory_position_at(reference_track, center_reference)
                    if ref_position is None:
                        continue
                    distance = float(np.linalg.norm(ref_position - dec_position))
                    spatial_matches.append({
                        "reference_object_id": reference_track.get("original_adm_object_id"),
                        "position_distance_xyz": distance,
                        "reference_position_xyz": ref_position.tolist(),
                        "decoded_carrier_position_xyz": dec_position.tolist(),
                        "_reference_index": int(reference_index),
                    })
                spatial_matches.sort(key=lambda item: item["position_distance_xyz"])
                spatial_matches = spatial_matches[:5]
                for item in spatial_matches:
                    ref_index = item.pop("_reference_index")
                    item.update(_trajectory_error(
                        decoded_track, reference_tracks[ref_index], start / sample_rate,
                        (start + window_samples) / sample_rate, offset / sample_rate))
            spatial_best = spatial_matches[0] if spatial_matches else None
            audio_best = matches[0] if matches else None
            window["elements"].append({
                "decoded_object_id": decoded_track.get("original_adm_object_id"),
                "top_reference_matches": matches,
                "strong_match": (matches[0]["reference_object_id"]
                                 if matches and abs(matches[0]["correlation"]) >= minimum_strong_correlation
                                 else None),
                "top_spatial_matches": spatial_matches,
                "spatial_best_match": spatial_best["reference_object_id"] if spatial_best else None,
                "audio_best_match_in_spatial_top5": (
                    audio_best["reference_object_id"] in
                    {item["reference_object_id"] for item in spatial_matches}
                    if audio_best and spatial_matches else None),
            })
        windows.append(window)
        start += hop_samples

    stability = []
    for element_index, decoded_track in enumerate(decoded_tracks):
        sequence = [window["elements"][element_index]["strong_match"] for window in windows]
        strong = [item for item in sequence if item is not None]
        switches = sum(left != right for left, right in zip(strong, strong[1:]))
        spatial_sequence = [window["elements"][element_index]["spatial_best_match"]
                            for window in windows]
        spatial_labels = [item for item in spatial_sequence if item is not None]
        spatial_switches = sum(left != right for left, right in zip(spatial_labels, spatial_labels[1:]))
        comparable = [window["elements"][element_index]["audio_best_match_in_spatial_top5"]
                      for window in windows]
        comparable = [item for item in comparable if item is not None]
        stability.append({"decoded_object_id": decoded_track.get("original_adm_object_id"),
                          "strong_match_window_count": len(strong),
                          "matched_reference_object_ids": sorted(set(strong)),
                          "identity_switch_count": switches,
                          "spatial_match_window_count": len(spatial_labels),
                          "spatial_match_reference_object_ids": sorted(set(spatial_labels)),
                          "spatial_identity_switch_count": spatial_switches,
                          "audio_best_in_spatial_top5_fraction": (
                              float(np.mean(comparable)) if comparable else None),
                          "warning": "audio and spatial matches are evaluation-only rankings, not recovered-object claims"})
    report = {
        "method": "windowed PCM correlation and independent nearest-XYZ ranking between ADM Object tracks",
        "decoded_file": str(decoded_path), "ground_truth_file": str(reference_path),
        "decoded_object_count": len(decoded_tracks),
        "ground_truth_object_count": len(reference_tracks),
        "sample_rate": sample_rate,
        "decoded_sample_count": decoded_info.frames,
        "ground_truth_sample_count": reference_info.frames,
        "alignment": alignment,
        "window_seconds": window_seconds, "hop_seconds": hop_seconds,
        "windows": windows, "identity_stability_summary": stability,
        "limitations": [
            "high correlation shows similar PCM, not independent source recovery",
            "nearest carrier position is an independent ranking and does not prove source position recovery",
            "near-identical Ground Truth Objects remain audio-ambiguous; compare position trajectories separately",
            "the Ground Truth IDs in this report are evaluation labels and are not copied into JOTR candidates",
        ],
    }
    if output_path is not None:
        output = Path(output_path)
        output.parent.mkdir(parents=True, exist_ok=True)
        output.write_text(json.dumps(report, ensure_ascii=False, indent=2), encoding="utf-8")
    return report


def evaluate_candidate_stems(decoded_path: str | Path, reference_path: str | Path,
                             manifest_path: str | Path, output_path: str | Path | None = None,
                             *, alignment_samples: int = 0,
                             minimum_identity_correlation: float = 0.40) -> dict[str, Any]:
    """Evaluate candidate-stem identity consistency against optional ADM Ground Truth."""
    decoded_path, reference_path, manifest_path = map(Path, (decoded_path, reference_path, manifest_path))
    decoded_meta, reference_meta = read_embedded_adm(decoded_path), read_embedded_adm(reference_path)
    decoded_tracks = sorted(decoded_meta.get("element_tracks", []), key=lambda t: int(t["track_index"]))
    reference_tracks = sorted(reference_meta.get("element_tracks", []), key=lambda t: int(t["track_index"]))
    decoded_info, reference_info = sf.info(str(decoded_path)), sf.info(str(reference_path))
    if decoded_info.samplerate != reference_info.samplerate:
        raise ValueError("Ground Truth comparison requires matching sample rates")
    sample_rate = int(decoded_info.samplerate)
    manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
    elements = {f"element_{i + 1:02d}": track
                for i, track in enumerate(decoded_tracks)}
    reference_indices = [int(t["track_index"]) - 1 for t in reference_tracks]
    reference_ids = [t.get("original_adm_object_id") for t in reference_tracks]
    candidate_rows: list[dict[str, Any]] = []
    grouped: dict[str, list[dict[str, Any]]] = {}
    for stem in manifest.get("stems", []):
        source_elements = stem.get("source_element_ids", [])
        valid_source_elements = set(source_elements) & set(elements)
        if not valid_source_elements:
            continue
        audio_path = Path(stem["audio_path"])
        if not audio_path.is_absolute():
            audio_path = (manifest_path.parent / audio_path).resolve()
        for window in stem.get("matched_windows", []):
            # A stable inferred Object may legitimately span multiple carrier
            # Elements. Evaluate each observation against the carrier that
            # supplied that window instead of dropping the whole merged stem.
            element_id = window.get("element_id")
            if element_id not in valid_source_elements:
                if len(valid_source_elements) != 1:
                    continue
                element_id = next(iter(valid_source_elements))
            carrier = elements[element_id]
            carrier_index = int(carrier["track_index"]) - 1
            start_seconds = float(window["start_seconds"])
            end_seconds = float(window["end_seconds"])
            decoded_start = int(round(start_seconds * sample_rate))
            reference_start = decoded_start - int(alignment_samples)
            count = int(round((end_seconds - start_seconds) * sample_rate))
            reference_start = max(0, reference_start)
            count = min(count, reference_info.frames - reference_start,
                        decoded_info.frames - decoded_start)
            if count < sample_rate // 2:
                continue
            refs = _read_tracks(reference_path, reference_indices, reference_start, count)
            raw = _read_tracks(decoded_path, [carrier_index], decoded_start, count)[:, 0]
            candidate = _read_tracks(audio_path, [0], decoded_start, count)[:, 0]
            reference_rms = np.sqrt(np.mean(np.square(refs, dtype=np.float64), axis=0))
            activity_floor = max(float(reference_rms.max(initial=0.0)) * 1e-4, 1e-9)
            active_reference_indices = np.flatnonzero(reference_rms >= activity_floor)
            if not len(active_reference_indices):
                continue
            corr = np.abs(_correlation_matrix(
                refs[:, active_reference_indices], candidate[:, None])[:, 0])
            best_index = int(active_reference_indices[int(np.argmax(corr))])
            ref_id = reference_ids[best_index]
            ref_audio = refs[:, best_index]
            raw_corr = abs(_lag_correlation(ref_audio, raw, 0))
            candidate_corr = abs(float(corr[int(np.argmax(corr))]))

            def si_sdr(reference: np.ndarray, estimate: np.ndarray) -> float:
                ref = np.asarray(reference, dtype=np.float64)
                est = np.asarray(estimate, dtype=np.float64)
                ref -= ref.mean(); est -= est.mean()
                scale = float(np.dot(ref, est) / (np.dot(ref, ref) + 1e-12))
                target = scale * ref
                error = est - target
                return float(10.0 * np.log10((np.dot(target, target) + 1e-12) /
                                             (np.dot(error, error) + 1e-12)))

            position = _trajectory_error(carrier, reference_tracks[best_index],
                                         start_seconds, end_seconds, alignment_samples / sample_rate)
            candidate_position = _trajectory_error(
                {"trajectory": stem.get("spatial_trajectory", [])},
                reference_tracks[best_index], start_seconds, end_seconds,
                alignment_samples / sample_rate)
            factor_dominant_position = _factor_dominant_position_error(
                stem.get("spatial_trajectory", []), carrier,
                reference_tracks[best_index], start_seconds, end_seconds,
                alignment_samples / sample_rate)
            row = {
                "stable_object_id": stem.get("stable_object_id"),
                "status": stem.get("status"),
                "evidence_type": stem.get("evidence_type"),
                "element_id": element_id,
                "start_seconds": start_seconds,
                "ground_truth_best_match": ref_id,
                "candidate_correlation": candidate_corr,
                "carrier_correlation_to_same_match": raw_corr,
                "candidate_si_sdr_db": si_sdr(ref_audio, candidate),
                "carrier_si_sdr_db": si_sdr(ref_audio, raw),
                "si_sdr_delta_db": si_sdr(ref_audio, candidate) - si_sdr(ref_audio, raw),
                "candidate_position_rmse_xyz": candidate_position["position_rmse_xyz"],
                "candidate_position_sample_count": candidate_position["position_sample_count"],
                **factor_dominant_position,
                "carrier_position_rmse_xyz": position["position_rmse_xyz"],
                "carrier_position_sample_count": position["position_sample_count"],
                **position,
            }
            candidate_rows.append(row)
            grouped.setdefault(str(stem.get("stable_object_id")), []).append(row)

    per_id = []
    for stable_id, rows in grouped.items():
        ordered = sorted(rows, key=lambda row: row["start_seconds"])
        matched = [r["ground_truth_best_match"] for r in ordered
                   if r["candidate_correlation"] >= minimum_identity_correlation]
        per_id.append({
            "stable_object_id": stable_id,
            "window_count": len(ordered),
            "ground_truth_match_labels": [r["ground_truth_best_match"] for r in ordered],
            "high_correlation_match_labels": matched,
            "evaluation_label_switch_count": sum(a != b for a, b in zip(matched, matched[1:])),
            "median_candidate_correlation": float(np.median([r["candidate_correlation"] for r in ordered])),
            "median_si_sdr_delta_db": float(np.median([r["si_sdr_delta_db"] for r in ordered])),
            "median_candidate_position_error_xyz": (
                float(np.median([r["candidate_position_rmse_xyz"] for r in ordered
                                 if r["candidate_position_rmse_xyz"] is not None]))
                if any(r["candidate_position_rmse_xyz"] is not None for r in ordered) else None),
        })
    deltas = [r["si_sdr_delta_db"] for r in candidate_rows]
    report = {
        "method": "candidate PCM match to best reference Object per window; SI-SDR compares candidate and carrier to that same label",
        "decoded_file": str(decoded_path), "ground_truth_file": str(reference_path),
        "candidate_manifest": str(manifest_path),
        "alignment_samples": int(alignment_samples),
        "ground_truth_object_count": len(reference_tracks),
        "candidate_window_count": len(candidate_rows),
        "candidate_track_count": len(per_id),
        "median_si_sdr_delta_db": float(np.median(deltas)) if deltas else None,
        "mean_si_sdr_delta_db": float(np.mean(deltas)) if deltas else None,
        "candidate_windows_improving_si_sdr": sum(delta > 0.1 for delta in deltas),
        "minimum_identity_correlation": float(minimum_identity_correlation),
        "candidate_identity_summary": per_id,
        "windows": candidate_rows,
        "limitations": [
            "Ground Truth IDs are evaluation labels only and are never copied into JOTR candidates",
            "best per-window match does not prove the candidate is an isolated source",
            "near-identical reference Objects can produce arbitrary label switches",
        ],
    }
    if output_path is not None:
        output = Path(output_path)
        output.parent.mkdir(parents=True, exist_ok=True)
        output.write_text(json.dumps(report, ensure_ascii=False, indent=2), encoding="utf-8")
    return report


def _linear_projection_fit(target: np.ndarray, references: np.ndarray,
                           maximum_components: int = 3) -> list[dict[str, Any]]:
    """Fit top-correlated reference tracks as a diagnostic, not a separator."""
    y = np.asarray(target, dtype=np.float64).reshape(-1)
    x = np.asarray(references, dtype=np.float64)
    if x.ndim != 2 or x.shape[0] != y.size or x.shape[1] == 0:
        raise ValueError("references must have shape (samples, tracks) and match target")
    y = y - y.mean()
    x = x - x.mean(axis=0, keepdims=True)
    y_energy = float(y @ y)
    norms = np.linalg.norm(x, axis=0)
    correlations = (x.T @ y) / np.maximum(norms * np.sqrt(y_energy), 1e-12)
    ranked = np.argsort(np.abs(correlations))[::-1]
    fits = []
    for count in range(1, min(maximum_components, x.shape[1]) + 1):
        indices = ranked[:count]
        basis = x[:, indices]
        coefficients = np.linalg.lstsq(basis, y, rcond=None)[0]
        residual = y - basis @ coefficients
        residual_energy = float(residual @ residual)
        explained = float(np.clip(1.0 - residual_energy / max(y_energy, 1e-12), 0.0, 1.0))
        fits.append({"reference_indices": indices.astype(int).tolist(),
                     "absolute_correlations": np.abs(correlations[indices]).astype(float).tolist(),
                     "coefficients": coefficients.astype(float).tolist(),
                     "explained_energy_fraction": explained,
                     "residual_rms_ratio": float(np.sqrt(residual_energy / max(y_energy, 1e-12)))})
    return fits


def evaluate_linear_mixture_validity(decoded_path: str | Path,
                                     reference_path: str | Path,
                                     output_path: str | Path | None = None, *,
                                     alignment_samples: int = 0,
                                     window_seconds: float = 4.0,
                                     hop_seconds: float = 4.0,
                                     maximum_components: int = 3,
                                     analysis_decimation: int = 4) -> dict[str, Any]:
    """Check whether decoded ADM tracks resemble sparse linear mixtures of reference Objects.

    This is a falsification diagnostic for direct PCM mixing assumptions. It does
    not separate sources or claim that its fitted coefficients are ADM gains.
    """
    decoded_path, reference_path = Path(decoded_path), Path(reference_path)
    decoded_meta, reference_meta = read_embedded_adm(decoded_path), read_embedded_adm(reference_path)
    decoded_tracks = sorted(decoded_meta.get("element_tracks", []), key=lambda t: int(t["track_index"]))
    reference_tracks = sorted(reference_meta.get("element_tracks", []), key=lambda t: int(t["track_index"]))
    decoded_info, reference_info = sf.info(str(decoded_path)), sf.info(str(reference_path))
    if not decoded_tracks or not reference_tracks:
        raise ValueError("Both files must contain embedded ADM Object mappings")
    if decoded_info.samplerate != reference_info.samplerate:
        raise ValueError("Linear mixture diagnostic requires matching sample rates")
    sample_rate = int(decoded_info.samplerate)
    window_samples = int(round(window_seconds * sample_rate))
    hop_samples = max(1, int(round(hop_seconds * sample_rate)))
    if window_samples < 32 or maximum_components < 1 or analysis_decimation < 1:
        raise ValueError("window_seconds, maximum_components and analysis_decimation must be positive")
    decoded_indices = [int(t["track_index"]) - 1 for t in decoded_tracks]
    reference_indices = [int(t["track_index"]) - 1 for t in reference_tracks]
    # Positive offset means decoded PCM is delayed relative to the reference.
    start = max(0, -int(alignment_samples))
    end = min(reference_info.frames, decoded_info.frames - int(alignment_samples))
    starts = list(range(start, end - window_samples + 1, hop_samples))
    rows = []
    for ref_start in starts:
        decoded_start = ref_start + int(alignment_samples)
        refs = _read_tracks(reference_path, reference_indices, ref_start, window_samples)
        decoded = _read_tracks(decoded_path, decoded_indices, decoded_start, window_samples)
        if analysis_decimation > 1:
            refs = resample_poly(refs, up=1, down=analysis_decimation, axis=0)
            decoded = resample_poly(decoded, up=1, down=analysis_decimation, axis=0)
        for column, track in enumerate(decoded_tracks):
            fits = _linear_projection_fit(decoded[:, column], refs, maximum_components)
            for fit in fits:
                fit["reference_object_ids"] = [reference_tracks[i].get("original_adm_object_id")
                                               for i in fit.pop("reference_indices")]
            rows.append({"start_seconds": ref_start / sample_rate,
                         "decoded_object_id": track.get("original_adm_object_id"),
                         "fits": fits})
    summary = {}
    for count in range(1, maximum_components + 1):
        values = [row["fits"][count - 1]["explained_energy_fraction"]
                  for row in rows if len(row["fits"]) >= count]
        summary[str(count)] = {
            "median_explained_energy_fraction": float(np.median(values)) if values else None,
            "mean_explained_energy_fraction": float(np.mean(values)) if values else None,
            "sample_count": len(values),
        }
    report = {
        "method": "top-correlated reference PCM subset least-squares projection",
        "decoded_file": str(decoded_path), "ground_truth_file": str(reference_path),
        "alignment_samples": int(alignment_samples), "sample_rate": sample_rate,
        "window_seconds": window_seconds, "hop_seconds": hop_seconds,
        "analysis_decimation": analysis_decimation,
        "decoded_object_count": len(decoded_tracks),
        "ground_truth_object_count": len(reference_tracks),
        "window_count": len(starts), "fit_count": len(rows),
        "summary_by_component_count": summary, "windows": rows,
        "limitations": [
            "This diagnostic is not a source separator and fitted coefficients are not ADM gains",
            "Low fit can reflect coding, delay, gain automation, spatial rendering, or nonlinearity",
            "Ground Truth Object PCM is used for evaluation only",
        ],
    }
    if output_path is not None:
        output = Path(output_path)
        output.parent.mkdir(parents=True, exist_ok=True)
        output.write_text(json.dumps(report, ensure_ascii=False, indent=2), encoding="utf-8")
    return report


def evaluate_dwell_identity_clips(decoded_path: str | Path, reference_path: str | Path,
                                  manifest_path: str | Path,
                                  output_path: str | Path | None = None, *,
                                  alignment_samples: int = 0,
                                  reliable_correlation: float = 0.5) -> dict[str, Any]:
    """Score exported dwell-identity clips against a reference ADM.

    Two purities are reported because they answer different questions and give
    different numbers. ``label_purity`` groups every clip by identity regardless
    of how well the clip matched, so a clip whose best reference correlation is
    0.21 still contributes a label. ``reliable_label_purity`` keeps only clips at
    or above ``reliable_correlation``, because an arbitrary best-of-108 match at
    0.21 is noise rather than an identity reading. On the supplied programme the
    first is 0.75 and the second is 1.00; quoting only one of them would mislead
    in opposite directions.
    """
    decoded_path, reference_path, manifest_path = map(Path, (decoded_path, reference_path, manifest_path))
    reference_meta = read_embedded_adm(reference_path)
    reference_tracks = sorted(reference_meta.get("element_tracks", []),
                              key=lambda t: int(t["track_index"]))
    reference_indices = [int(t["track_index"]) - 1 for t in reference_tracks]
    reference_ids = [t.get("original_adm_object_id") for t in reference_tracks]
    info = sf.info(str(decoded_path))
    sample_rate = int(info.samplerate)
    reference_info = sf.info(str(reference_path))
    manifest = json.loads(manifest_path.read_text(encoding="utf-8"))

    rows = []
    for clip in manifest.get("clips", []):
        audio_path = Path(clip["path"])
        if not audio_path.is_absolute():
            # The exporter records paths relative to the working directory it
            # ran in, so resolve against that first and only fall back to the
            # manifest directory when the direct path is missing.
            candidate = audio_path.resolve()
            audio_path = (candidate if candidate.is_file()
                          else (manifest_path.parent / audio_path).resolve())
        start = int(round(float(clip["start_seconds"]) * sample_rate))
        count = int(round(float(clip["duration_seconds"]) * sample_rate))
        reference_start = max(0, start - int(alignment_samples))
        # The clip file holds only this dwell, starting at sample 0; the
        # reference is addressed at the dwell's position in the programme.
        clip_info = sf.info(str(audio_path))
        count = min(count, reference_info.frames - reference_start, clip_info.frames)
        if count < sample_rate // 2:
            continue
        reference = _read_tracks(reference_path, reference_indices, reference_start, count)
        clip_audio = _read_tracks(audio_path, [0], 0, count)[:, 0]
        reference_rms = np.sqrt(np.mean(np.square(reference, dtype=np.float64), axis=0))
        active = np.flatnonzero(reference_rms >= max(float(reference_rms.max(initial=0.0)) * 1e-4, 1e-9))
        if not len(active):
            continue
        correlation = np.abs(_correlation_matrix(reference[:, active], clip_audio[:, None])[:, 0])
        best = int(np.argmax(correlation))
        rows.append({
            "jotr_identity": clip.get("jotr_identity"),
            "element_id": clip.get("element_id"),
            "start_seconds": float(clip["start_seconds"]),
            "duration_seconds": float(clip["duration_seconds"]),
            "reference_label": reference_ids[active[best]],
            "reference_correlation": float(correlation[best]),
            "reliable": bool(float(correlation[best]) >= reliable_correlation),
        })

    def purity(entries: list[dict[str, Any]]) -> tuple[float | None, int]:
        grouped: dict[str, list[str]] = {}
        for entry in entries:
            grouped.setdefault(str(entry["jotr_identity"]), []).append(entry["reference_label"])
        comparable = [labels for labels in grouped.values() if len(labels) > 1]
        if not comparable:
            return None, 0
        values = [max(labels.count(x) for x in set(labels)) / len(labels) for labels in comparable]
        return float(np.mean(values)), len(comparable)

    label_purity, label_groups = purity(rows)
    reliable_rows = [row for row in rows if row["reliable"]]
    reliable_purity, reliable_groups = purity(reliable_rows)
    correlations = [row["reference_correlation"] for row in rows]
    report = {
        "method": ("best reference-Object match per exported dwell clip; two purities are reported "
                   "because low-correlation clips contribute noise labels, not identity readings"),
        "decoded_file": str(decoded_path),
        "ground_truth_file": str(reference_path),
        "clip_manifest": str(manifest_path),
        "alignment_samples": int(alignment_samples),
        "clip_count": len(rows),
        "reference_object_count": len(reference_tracks),
        "median_reference_correlation": float(np.median(correlations)) if correlations else None,
        "clips_at_or_above_0_5": sum(1 for value in correlations if value >= 0.5),
        "clips_at_or_above_0_7": sum(1 for value in correlations if value >= 0.7),
        "label_purity": label_purity,
        "label_purity_group_count": label_groups,
        "reliable_correlation_floor": float(reliable_correlation),
        "reliable_label_purity": reliable_purity,
        "reliable_label_purity_group_count": reliable_groups,
        "distinct_reference_labels": len({row["reference_label"] for row in rows
                                          if row["reference_correlation"] >= reliable_correlation}),
        "clips": rows,
        "limitations": [
            "clips are temporal reassignments of carrier PCM, not separated sources",
            "the best-of-many reference match is a label for evaluation only and is never written into the ADM output",
            "a low-correlation clip's label is near-arbitrary, which is why reliable_label_purity is reported separately",
        ],
    }
    if output_path is not None:
        output = Path(output_path)
        output.parent.mkdir(parents=True, exist_ok=True)
        output.write_text(json.dumps(report, ensure_ascii=False, indent=2), encoding="utf-8")
    return report


def check_adm_strict_render(path: str | Path, *, target_system: str = "2+5+0",
                            render_output: str | Path | None = None,
                            timeout_seconds: float = 3600.0) -> dict[str, Any]:
    """Run the EBU ADM Renderer in strict mode over an ADM BWF.

    Sample-exact reconstruction and strict rendering catch different failures:
    reconstruction catches PCM bookkeeping errors, strict render catches metadata
    errors. The supplied decoded carrier file fails strict render with
    ``audioStreamFormat ... has a reference to both an audioPackFormat and an
    audioChannelFormat`` while a reconstructed file passes, so the two checks are
    genuinely independent and both belong in the gate.

    Returns a dict rather than raising when the renderer is absent, because EAR
    is optional and its absence must not look like a pass.
    """
    import shutil
    import subprocess

    path = Path(path)
    executable = shutil.which("ear-render") or str(Path(__file__).resolve().parent.parent
                                                   / ".venv" / "bin" / "ear-render")
    if not Path(executable).is_file() and shutil.which(executable) is None:
        return {"status": "unavailable",
                "reason": "ear-render is not installed; strict render was not verified",
                "verified": False}
    output = Path(render_output) if render_output else None
    if output is None:
        import tempfile
        output = Path(tempfile.mkdtemp(prefix="jotr-ear-")) / "render.wav"
    output.parent.mkdir(parents=True, exist_ok=True)
    command = [executable, "-s", target_system, "--strict", str(path), str(output)]
    try:
        completed = subprocess.run(command, capture_output=True, text=True,
                                   timeout=timeout_seconds)
    except subprocess.TimeoutExpired:
        return {"status": "timeout", "verified": False,
                "reason": f"ear-render exceeded {timeout_seconds}s",
                "command": " ".join(command)}
    lines = [line for line in (completed.stdout + completed.stderr).splitlines()
             if line.strip() and "pkg_resources" not in line and "import pkg_resources" not in line]
    errors = [line for line in lines if line.startswith("ERROR")]
    warnings = [line for line in lines if line.startswith("WARNING")]
    overloads = [line for line in warnings if "overload" in line]
    metadata_warnings = [line for line in warnings if "overload" not in line]
    rendered = output.is_file()
    result = {
        "status": "passed" if completed.returncode == 0 else "failed",
        "verified": completed.returncode == 0,
        "exit_code": completed.returncode,
        "target_system": target_system,
        "input": str(path),
        "render_output": str(output) if rendered else None,
        "render_bytes": output.stat().st_size if rendered else None,
        "error_lines": errors,
        "warning_lines": warnings,
        "overload_channels": overloads,
        "metadata_warnings": metadata_warnings,
        "command": " ".join(command),
        "note": ("overload warnings come from the source material; metadata warnings are "
                 "non-fatal unless they appear in error_lines"),
    }
    if rendered and result["verified"]:
        rendered_info = sf.info(str(output))
        result["render_channels"] = rendered_info.channels
        result["render_frames"] = rendered_info.frames
        result["render_seconds"] = rendered_info.frames / rendered_info.samplerate
    return result
