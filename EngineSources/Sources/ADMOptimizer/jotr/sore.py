from __future__ import annotations

from typing import Any
import warnings
import json
from pathlib import Path

import numpy as np
import librosa
import soundfile as sf
from sklearn.decomposition import NMF
from sklearn.exceptions import ConvergenceWarning
from scipy.optimize import linear_sum_assignment

from .opke.engine import _fingerprint_identity, _position_at, _trusted_adm_identity
from .models import ElementFeatures


def _pitch_tolerant_template_similarity(a: np.ndarray, b: np.ndarray,
                                        max_mel_shift: int = 2) -> float:
    """Compare NMF templates while allowing small pitch-driven Mel shifts."""
    a = np.asarray(a, dtype=np.float32).reshape(-1)
    b = np.asarray(b, dtype=np.float32).reshape(-1)
    if a.shape != b.shape or not a.size:
        return 0.0
    best = -1.0
    for shift in range(-max_mel_shift, max_mel_shift + 1):
        if shift > 0:
            left, right = a[shift:], b[:-shift]
        elif shift < 0:
            left, right = a[:shift], b[-shift:]
        else:
            left, right = a, b
        denominator = float(np.linalg.norm(left) * np.linalg.norm(right))
        if denominator <= 1e-9:
            continue
        similarity = float(np.dot(left, right) / denominator)
        # Prefer an unshifted match when it is nearly as good.
        best = max(best, similarity - 0.015 * abs(shift))
    return float(np.clip(best, -1.0, 1.0))


def _optimal_template_assignments(similarities: np.ndarray,
                                  minimum_similarity: float) -> dict[int, int]:
    """Assign window factors to prior tracks as a one-to-one global match."""
    scores = np.asarray(similarities, dtype=np.float64)
    if scores.ndim != 2 or not scores.size:
        return {}
    rows, cols = linear_sum_assignment(-scores)
    return {int(row): int(col) for row, col in zip(rows, cols)
            if float(scores[row, col]) >= minimum_similarity}


def _best_identity_link(matches: list[tuple[float, dict[str, Any], bool]]
                        ) -> tuple[dict[str, Any] | None, float, bool]:
    """Choose the strongest eligible identity link, independent of list order."""
    if not matches:
        return None, 0.0, False
    similarity, candidate, cross_element = max(matches, key=lambda entry: entry[0])
    return candidate, float(similarity), bool(cross_element)


def _candidate_template_similarity(a: dict[str, Any], b: dict[str, Any]) -> float:
    """Compare both aggregate fingerprints and their per-window history.

    A single averaged template can hide a recurring source when its carrier
    windows contain different mixture context. Reciprocal nearest-history
    matching rewards a repeated local timbre while penalizing one isolated
    accidental match in a long, diverse candidate history.
    """
    left = [np.asarray(a.get("template", []), dtype=np.float32)]
    right = [np.asarray(b.get("template", []), dtype=np.float32)]
    left.extend(np.asarray(event["factor_template"], dtype=np.float32)
                for event in a.get("evidence", []) if event.get("factor_template") is not None)
    right.extend(np.asarray(event["factor_template"], dtype=np.float32)
                 for event in b.get("evidence", []) if event.get("factor_template") is not None)
    left = [value for value in left if value.size]
    right = [value for value in right if value.size]
    if not left or not right or any(value.shape != left[0].shape for value in left + right):
        return _pitch_tolerant_template_similarity(left[0], right[0]) if left and right else 0.0
    matrix = np.asarray([[_pitch_tolerant_template_similarity(x, y) for y in right]
                         for x in left], dtype=np.float32)
    reciprocal_history = min(float(np.mean(np.max(matrix, axis=1))),
                             float(np.mean(np.max(matrix, axis=0))))
    aggregate = _pitch_tolerant_template_similarity(left[0], right[0])
    return max(aggregate, reciprocal_history)


def _identity_link_floor(same_element: bool, trajectory_compatible: bool | None) -> float:
    """Require stronger audio evidence when source-space evidence conflicts."""
    if same_element:
        return 0.995 if trajectory_compatible is False else 0.90
    if trajectory_compatible is True:
        return 0.80
    if trajectory_compatible is False:
        # Simultaneous, factor-dominant positions that disagree cannot belong
        # to one physical Object, even when their timbres are similar.
        return float("inf")
    # Without time-aligned spatial support, require near-identical audio
    # histories before sharing an ID across carrier Elements.
    return 0.98


def _temporal_fingerprint(values: np.ndarray, bins: int = 32) -> np.ndarray:
    """Compact normalized onset contour for comparing event timing patterns."""
    contour = np.asarray(values, dtype=np.float32).reshape(-1)
    if not contour.size:
        return np.zeros(bins, dtype=np.float32)
    sampled = np.interp(np.linspace(0, contour.size - 1, bins),
                        np.arange(contour.size), contour).astype(np.float32)
    sampled -= float(sampled.mean())
    return sampled / (float(np.linalg.norm(sampled)) + 1e-9)


def _independent_factor_activity(overlap: float, minimum_energy_share: float) -> bool:
    """A weak factor must overlap strongly in time or carry a useful share."""
    return float(overlap) >= 0.55 or float(minimum_energy_share) >= 0.30


def _trajectory_link_compatible(a: dict[str, Any], b: dict[str, Any]) -> bool | None:
    """Use carrier trajectories as a link cue, without claiming source XYZ."""
    def points(hint: dict[str, Any]) -> list[tuple[float, np.ndarray]]:
        raw = hint.get("trajectory")
        if not isinstance(raw, list):
            return []
        parsed = []
        for item in raw:
            if not isinstance(item, dict):
                continue
            try:
                time_value = float(item.get("time_seconds", item.get("time", item.get("t", 0.0))))
                xyz = np.asarray([float(item[key]) for key in ("x", "y", "z")], dtype=np.float32)
            except (KeyError, TypeError, ValueError):
                continue
            if np.isfinite(xyz).all():
                parsed.append((time_value, xyz))
        return sorted(parsed, key=lambda point: point[0])

    left, right = points(a), points(b)
    if not left or not right:
        return None
    left_times = np.asarray([point[0] for point in left])
    right_times = np.asarray([point[0] for point in right])
    start, end = max(left_times[0], right_times[0]), min(left_times[-1], right_times[-1])
    if end - start >= 2.0:
        distances = []
        for time_value in np.arange(start, end + 1e-6, 1.0):
            li = int(np.argmin(np.abs(left_times - time_value)))
            ri = int(np.argmin(np.abs(right_times - time_value)))
            distances.append(float(np.linalg.norm(left[li][1] - right[ri][1])))
        median = float(np.median(distances))
        upper = float(np.quantile(distances, 0.8))
        if median <= 0.20 and upper <= 0.35:
            return True
        if median >= 0.35 and upper >= 0.55:
            return False
        return None
    # Nearby endpoints can support a link across adjacent windows. Distant
    # endpoints cannot establish a conflict because a recurring source may
    # have moved between non-overlapping windows.
    if left_times[-1] < right_times[0]:
        distance = float(np.linalg.norm(left[-1][1] - right[0][1]))
        return True if distance <= 0.35 else None
    if right_times[-1] < left_times[0]:
        distance = float(np.linalg.norm(right[-1][1] - left[0][1]))
        return True if distance <= 0.35 else None
    return None


def _infer_factor_spatial_trajectories(candidates: list[dict[str, Any]]) -> None:
    """Attach carrier coordinates only at times one stable factor dominates."""
    activity_by_frame: dict[tuple[str, float], dict[int, float]] = {}
    for candidate_index, candidate in enumerate(candidates):
        for event in candidate.get("evidence", []):
            element_id = event.get("element_id", candidate.get("source_element_id", ""))
            times = event.get("activity_frame_times", [])
            activity = event.get("factor_activity", [])
            frame_rms = event.get("carrier_frame_rms", [])
            peak_rms = max(frame_rms, default=0.0)
            for frame_index, (time_value, share) in enumerate(zip(times, activity)):
                if (peak_rms > 0 and frame_index < len(frame_rms)
                        and frame_rms[frame_index] < peak_rms * 0.10):
                    continue
                key = (element_id, round(float(time_value), 3))
                activity_by_frame.setdefault(key, {})[candidate_index] = float(share)

    inferred: dict[int, list[dict[str, float]]] = {i: [] for i in range(len(candidates))}
    for (element_id, time_value), shares in activity_by_frame.items():
        ordered = sorted(shares.items(), key=lambda item: item[1], reverse=True)
        if not ordered:
            continue
        top_index, top_share = ordered[0]
        second_share = ordered[1][1] if len(ordered) > 1 else 0.0
        # A position is assigned only when the local NMF evidence identifies
        # one stable audio factor as dominant. Ambiguous mixtures stay unknown.
        if top_share < 0.65 or top_share - second_share < 0.20:
            continue
        candidate = candidates[top_index]
        source_hint = next((hint for hint in candidate.get("source_spatial_hints", [])
                            if hint.get("element_id") == element_id), None)
        if not source_hint:
            source_hint = candidate.get("source_element_spatial_hint", {})
        position = _position_at(source_hint, time_value)
        if position is None:
            continue
        inferred[top_index].append({
            "time_seconds": float(time_value),
            "x": float(position[0]), "y": float(position[1]), "z": float(position[2]),
            "factor_dominance": float(top_share),
        })

    for candidate_index, candidate in enumerate(candidates):
        points = inferred[candidate_index]
        unique = {round(point["time_seconds"], 3): point for point in points}
        points = [unique[key] for key in sorted(unique)]
        if not points:
            continue
        candidate["spatial_trajectory"] = points
        candidate["spatial_coordinate_source"] = "inferred_from_carrier_coordinates_when_factor_dominates"
        candidate["spatial_anchor"] = [
            float(np.median([point[axis] for point in points])) for axis in ("x", "y", "z")
        ]
        candidate["spatial_reconstruction"] = {
            "status": "inferred_from_factor_activity",
            "dominant_sample_count": len(points),
            "minimum_factor_dominance": 0.65,
            "minimum_dominance_margin": 0.20,
            "interpretation": "Carrier ADM coordinates are attributed only to frames where this stable audio factor dominates; inferred positions are not confirmed original ADM coordinates.",
        }


def estimate_concurrent_spectral_sources(log_mel: np.ndarray, max_components: int = 4,
                                         random_state: int = 0,
                                         max_iter: int = 500,
                                         max_envelope_correlation: float = 0.92) -> dict[str, Any]:
    """Conservative NMF screen for simultaneous spectral factors in one window.

    This estimates factors, not ADM Objects. It deliberately rejects rank increases
    explained by non-overlapping timbre changes or highly correlated envelopes.
    """
    values = np.asarray(log_mel, dtype=np.float32)
    if values.ndim != 2 or values.shape[1] < 12 or values.shape[0] < 8:
        return {"status": "insufficient_data", "estimated_components": 1,
                "additional_component_hypotheses": 0, "confidence": 0.0}
    # log_mel is power in dB; use nonnegative relative power for factorization.
    matrix = np.power(10.0, np.clip(values - float(np.max(values)), -60.0, 0.0) / 10.0,
                      dtype=np.float32).T
    matrix = np.ascontiguousarray(matrix, dtype=np.float32)
    if not np.isfinite(matrix).all() or float(np.linalg.norm(matrix)) < 1e-8:
        return {"status": "silent_or_invalid", "estimated_components": 1,
                "additional_component_hypotheses": 0, "confidence": 0.0}

    max_rank = max(1, min(int(max_components), matrix.shape[0] // 4, matrix.shape[1] // 6))
    models: list[dict[str, Any]] = []
    for rank in range(1, max_rank + 1):
        model = NMF(n_components=rank, init="nndsvda", solver="cd", beta_loss="frobenius",
                    max_iter=max_iter, tol=5e-4, random_state=random_state,
                    alpha_W=0.001, alpha_H=0.001, l1_ratio=0.1)
        with warnings.catch_warnings():
            warnings.simplefilter("ignore", ConvergenceWarning)
            activations = model.fit_transform(matrix)
        templates = model.components_.T
        reconstruction = activations @ model.components_
        residual = float(np.linalg.norm(matrix - reconstruction) / (np.linalg.norm(matrix) + 1e-9))
        masses = activations.sum(axis=0) * model.components_.sum(axis=1)
        shares = masses / (masses.sum() + 1e-9)
        templates_unit = templates / (np.linalg.norm(templates, axis=0, keepdims=True) + 1e-9)
        spectral_cosine = templates_unit.T @ templates_unit
        activation_corr = np.eye(rank, dtype=np.float32)
        coactivity = np.eye(rank, dtype=np.float32)
        for i in range(rank):
            for j in range(i + 1, rank):
                a, b = activations[:, i], activations[:, j]
                if np.std(a) > 1e-8 and np.std(b) > 1e-8:
                    corr = float(np.corrcoef(a, b)[0, 1])
                    corr = corr if np.isfinite(corr) else 1.0
                else:
                    corr = 1.0
                active_a = a >= max(float(a.max()) * 0.12, 1e-8)
                active_b = b >= max(float(b.max()) * 0.12, 1e-8)
                active_union = active_a | active_b
                overlap = float(np.count_nonzero(active_a & active_b) / max(1, np.count_nonzero(active_union)))
                activation_corr[i, j] = activation_corr[j, i] = corr
                coactivity[i, j] = coactivity[j, i] = overlap
        models.append({"rank": rank, "residual": residual, "iterations": int(model.n_iter_),
                       "converged": bool(model.n_iter_ < model.max_iter), "shares": shares,
                       "templates": templates_unit, "spectral_cosine": spectral_cosine,
                       "activation_corr": activation_corr, "coactivity": coactivity,
                       "component_mass": model.components_.sum(axis=1),
                       "activations": activations})

    selected = models[0]
    accepted_pairs: list[dict[str, Any]] = []
    rejected_pairs: list[dict[str, Any]] = []
    for model in models[1:]:
        prior = models[model["rank"] - 2]
        improvement = (prior["residual"] - model["residual"]) / max(prior["residual"], 1e-8)
        valid = []
        for i in range(model["rank"]):
            for j in range(i + 1, model["rank"]):
                spectral_similarity = float(model["spectral_cosine"][i, j])
                envelope_similarity = abs(float(model["activation_corr"][i, j]))
                overlap = float(model["coactivity"][i, j])
                balanced = min(float(model["shares"][i]), float(model["shares"][j]))
                pair = {"component_indices": [i, j], "component_rank": int(model["rank"]),
                        "reconstruction_improvement": float(improvement),
                        "energy_share_min": balanced, "spectral_similarity": spectral_similarity,
                        "envelope_correlation": float(model["activation_corr"][i, j]),
                        "coactivity": overlap,
                        "spectral_templates": [model["templates"][:, i].tolist(),
                                               model["templates"][:, j].tolist()]}
                # Require independent temporal activity or a meaningful share.
                # This rejects a real-file false split seen at 72s (share 0.183,
                # activity overlap 0.432) while preserving weak but strongly
                # coactive sources and the known low-pitch synthetic fixtures.
                independent_activity = _independent_factor_activity(overlap, balanced)
                base_evidence = (prior["converged"] and model["converged"] and improvement >= 0.12
                                 and balanced >= 0.12 and spectral_similarity <= 0.92)
                if (base_evidence and independent_activity
                        and envelope_similarity <= max_envelope_correlation):
                    valid.append(pair)
                elif base_evidence and not independent_activity:
                    pair["rejection_reason"] = "factor_activity_or_energy_share_not_independent"
                    rejected_pairs.append(pair)
                elif base_evidence:
                    pair["rejection_reason"] = "factor_envelopes_not_independent"
                    rejected_pairs.append(pair)
        if valid:
            selected = model
            accepted_pairs = valid

    uncertain_pair = None
    ambiguous_pair_candidates = [pair for pair in rejected_pairs
                                 if float(pair["coactivity"]) >= 0.30]
    if not accepted_pairs and ambiguous_pair_candidates:
        uncertain_pair = max(
            ambiguous_pair_candidates,
            key=lambda pair: (pair["reconstruction_improvement"]
                              * np.sqrt(max(pair["energy_share_min"], 0.0))
                              * max(1.0 - pair["spectral_similarity"], 0.0)))
        selected = models[int(uncertain_pair["component_rank"]) - 1]
    hypothesis_pairs = accepted_pairs or ([uncertain_pair] if uncertain_pair else [])
    # Keep the original conservative estimate separate from the uncertain
    # candidate rank; callers can track hypotheses without calling them count.
    estimated = selected["rank"] if accepted_pairs else 1
    supported_indices = sorted({int(index) for pair in hypothesis_pairs
                                for index in pair["component_indices"]})
    # A rank-1 window cannot establish separation, but its fingerprint can
    # support reidentification of a recurring dominant source over time.
    if not hypothesis_pairs:
        supported_indices = [0]
    component_activations = selected["activations"] * selected["component_mass"][None, :]
    activity_total = component_activations.sum(axis=1, keepdims=True) + 1e-9
    factor_activity = component_activations / activity_total
    confidence = 0.0
    if hypothesis_pairs:
        confidence = float(np.clip(min(
            max(pair["reconstruction_improvement"] for pair in hypothesis_pairs),
            2.0 * max(pair["energy_share_min"] for pair in hypothesis_pairs),
            1.0 - min(pair["spectral_similarity"] for pair in hypothesis_pairs),
            1.0 - min(abs(pair["envelope_correlation"]) for pair in hypothesis_pairs),
        ), 0.0, 1.0))
    return {
        "status": ("concurrent_factor_hypothesis" if accepted_pairs else
                   "ambiguous_concurrent_factor_hypothesis" if uncertain_pair else
                   "no_separable_evidence"),
        "estimated_components": int(estimated),
        "additional_component_hypotheses": max(0, int(estimated) - 1),
        "hypothesis_component_count": int(selected["rank"] if hypothesis_pairs else 1),
        "confidence": confidence,
        "model_residuals": [{"rank": int(m["rank"]), "relative_error": float(m["residual"]),
                             "iterations": m["iterations"], "converged": m["converged"]} for m in models],
        "factor_indices": supported_indices,
        "factor_templates": [selected["templates"][:, index].tolist()
                             for index in supported_indices],
        "factor_activity": [factor_activity[:, index].tolist()
                            for index in supported_indices],
        "accepted_component_pairs": accepted_pairs,
        "uncertain_component_pairs": [uncertain_pair] if uncertain_pair else [],
        "rejected_component_pairs": rejected_pairs,
        "max_envelope_correlation": float(max_envelope_correlation),
        "limitations": ["spectral factors are not confirmed ADM Objects",
                        "magnitude-NMF is an approximation and does not establish the JOC mix law",
                        "no independent stem audio is emitted by this diagnostic"],
    }


def scan_spectral_source_hypotheses(features: list[ElementFeatures], metadata: dict[str, Any] | None = None,
                                   window_seconds: float = 4.0, min_support_windows: int = 6,
                                   max_gap_seconds: float = 32.0,
                                   min_factorization_strength: float = 0.18,
                                   min_track_similarity: float = 0.65,
                                   max_components: int = 4,
                                   min_dominant_track_windows: int = 2,
                                   include_single_window_unknowns: bool = False) -> dict[str, Any]:
    """Track concurrent factors and recurring dominant fingerprints as hypotheses."""
    metadata = metadata or {}
    if not features:
        return {"method": "concurrent log-mel NMF with cross-window spectral-template tracking",
                "candidates": [], "windows_scanned": 0, "limitations": ["no features supplied"]}
    hop_seconds = float(np.median(np.diff(features[0].frame_times))) if len(features[0].frame_times) > 1 else 0.01
    frames_per_window = max(12, int(round(window_seconds / max(hop_seconds, 1e-6))))
    tracks: list[dict[str, Any]] = []
    windows_scanned = 0
    accepted_windows = 0
    ambiguous_factor_windows = 0
    dominant_windows = 0
    for feature in features:
        if not len(feature.rms):
            continue
        global_rms = max(float(np.sqrt(np.mean(np.square(feature.rms)))), 1e-12)
        for start in range(0, len(feature.rms), frames_per_window):
            end = min(start + frames_per_window, len(feature.rms), feature.log_mel.shape[1])
            if end - start < 12:
                continue
            rms = float(np.sqrt(np.mean(np.square(feature.rms[start:end]))))
            if rms <= 1e-12 or 20 * np.log10(rms / global_rms) < -50:
                continue
            windows_scanned += 1
            diagnostic = estimate_concurrent_spectral_sources(
                feature.log_mel[:, start:end], max_components=max_components)
            pairs = diagnostic.get("accepted_component_pairs", [])
            uncertain_pairs = diagnostic.get("uncertain_component_pairs", [])
            factor_pairs_for_tracking = pairs or uncertain_pairs
            concurrent_evidence = bool(pairs)
            if concurrent_evidence:
                accepted_windows += 1
            elif uncertain_pairs:
                ambiguous_factor_windows += 1
            else:
                # Avoid turning a quiet tail of a different Element into a new
                # source identity; dominant-fingerprint tracking is meaningful
                # only for windows with substantial carrier activity.
                relative_level_db = 20.0 * np.log10(rms / global_rms)
                if relative_level_db < -30.0:
                    continue
                dominant_windows += 1
            center = float(feature.frame_times[min(start + (end - start) // 2, len(feature.frame_times) - 1)])
            hint = {}
            for table_name in ("elements", "element_metadata", "element_parameters", "objects"):
                table = metadata.get(table_name)
                if isinstance(table, dict) and isinstance(table.get(feature.element_id), dict):
                    hint = table[feature.element_id]
                    break
            activity_step = max(1, int(round(0.1 / max(hop_seconds, 1e-6))))
            window_times = feature.frame_times[start:end:activity_step]
            window_rms = feature.rms[start:end:activity_step]
            position_time = center
            if not factor_pairs_for_tracking and len(window_rms):
                active = np.flatnonzero(window_rms >= max(float(window_rms.max()) * 0.10, 1e-8))
                if len(active):
                    position_time = float(np.median(window_times[active]))
            position = _position_at(hint, position_time)
            factor_indices = diagnostic.get("factor_indices")
            factor_templates = diagnostic.get("factor_templates")
            if not factor_templates:
                factor_indices = sorted({int(i) for pair in pairs
                                         for i in pair.get("component_indices", [])})
                fallback = {}
                for pair in pairs:
                    for idx, template in zip(pair["component_indices"], pair["spectral_templates"]):
                        fallback[int(idx)] = template
                factor_templates = [fallback[index] for index in factor_indices]
            related_pairs = {
                int(factor_index): [pair for pair in factor_pairs_for_tracking
                                   if int(factor_index) in pair.get("component_indices", [])]
                for factor_index in factor_indices
            }
            activity_profiles = diagnostic.get("factor_activity", [])
            vectors = []
            for template in factor_templates:
                vector = np.asarray(template, dtype=np.float32)
                vectors.append(vector / (np.linalg.norm(vector) + 1e-9))
            evidence_mode = ("concurrent" if concurrent_evidence else
                             "ambiguous_concurrent" if uncertain_pairs else "dominant")
            onset_fingerprint = _temporal_fingerprint(feature.onset_strength[start:end])
            eligible_tracks = [
                (index, track) for index, track in enumerate(tracks)
                if track["element_id"] == feature.element_id
                and track.get("evidence_mode", "concurrent") == evidence_mode
                and center - track["last_seen"] <= max_gap_seconds
            ]
            similarities = np.zeros((len(vectors), len(eligible_tracks)), dtype=np.float32)
            for factor_order, vector in enumerate(vectors):
                for track_column, (_, track) in enumerate(eligible_tracks):
                    references = track.get("template_history", [track["template"]])
                    similarity = max(
                        _pitch_tolerant_template_similarity(vector, reference)
                        for reference in references)
                    if evidence_mode in {"dominant", "ambiguous_concurrent"} and position is not None:
                        previous = next((np.asarray(value, dtype=np.float32)
                                         for value in reversed(track.get("positions", []))
                                         if value is not None), None)
                        if previous is not None and np.linalg.norm(previous - position) > 0.55:
                            onset_similarity = float(np.dot(onset_fingerprint,
                                                            track.get("onset_template", onset_fingerprint)))
                            if similarity < 0.995 or onset_similarity < 0.30:
                                similarity = 0.0
                    similarities[factor_order, track_column] = similarity
            assignments = _optimal_template_assignments(similarities, min_track_similarity)
            for factor_order, vector in enumerate(vectors):
                factor_index = int(factor_indices[factor_order])
                factor_pairs = related_pairs.get(factor_index, [])
                if factor_order in assignments:
                    track_column = assignments[factor_order]
                    score = float(similarities[factor_order, track_column])
                    index = eligible_tracks[track_column][0]
                    track = tracks[index]
                    updated = 0.8 * track["template"] + 0.2 * vector
                    track["template"] = updated / (np.linalg.norm(updated) + 1e-9)
                    history = track.setdefault("template_history", [track["template"].copy()])
                    history.append(vector.copy())
                    del history[:-4]
                    track["last_seen"] = center
                    track["positions"].append(position.tolist() if position is not None else None)
                    track["times"].append(center)
                    track["scores"].append(score)
                    if evidence_mode in {"dominant", "ambiguous_concurrent"}:
                        combined_onset = (0.8 * track.get("onset_template", onset_fingerprint)
                                          + 0.2 * onset_fingerprint)
                        track["onset_template"] = combined_onset / (float(np.linalg.norm(combined_onset)) + 1e-9)
                else:
                    tracks.append({"element_id": feature.element_id, "template": vector.copy(),
                                   "evidence_mode": evidence_mode,
                                   "identity_template": vector.copy(),
                                   "onset_template": onset_fingerprint.copy(),
                                   "template_history": [vector.copy()],
                                   "first_seen": center, "last_seen": center, "times": [center],
                                   "positions": [position.tolist() if position is not None else None],
                                   "scores": [1.0], "diagnostics": []})
                    index = len(tracks) - 1
                tracks[index]["diagnostics"].append({
                    "element_id": feature.element_id,
                    "time_seconds": center,
                    "carrier_position": position.tolist() if position is not None else None,
                    "carrier_position_time_seconds": position_time,
                    "factor_template": vector.astype(float).tolist(),
                    "onset_fingerprint": onset_fingerprint.astype(float).tolist(),
                    "activity_frame_times": window_times.astype(float).tolist(),
                    "factor_activity": (np.asarray(activity_profiles[factor_order], dtype=np.float32)
                                        [::activity_step].astype(float).tolist()
                                        if factor_order < len(activity_profiles) else []),
                    "carrier_frame_rms": feature.rms[start:end:activity_step].astype(float).tolist(),
                    "evidence_type": ("concurrent_factorization" if concurrent_evidence else
                                      "ambiguous_concurrent_factorization" if uncertain_pairs else
                                      "single_dominant_fingerprint"),
                    "factor_hypothesis_uncertain": bool(uncertain_pairs),
                    "single_dominant_source_unverified": not bool(factor_pairs),
                    "reconstruction_improvement": (max(
                        float(pair["reconstruction_improvement"]) for pair in factor_pairs)
                        if factor_pairs else 0.0),
                    "rejected_factor_pair_count": len(diagnostic.get("rejected_component_pairs", [])),
                    "rejected_factor_pair_reasons": sorted({
                        pair.get("rejection_reason", "unclassified")
                        for pair in diagnostic.get("rejected_component_pairs", [])}),
                    "energy_share_min": (min(float(pair["energy_share_min"]) for pair in factor_pairs)
                                         if factor_pairs else 1.0),
                    "spectral_similarity": (float(np.mean(
                        [pair["spectral_similarity"] for pair in factor_pairs]))
                        if factor_pairs else None),
                    "envelope_correlation": (float(np.mean(
                        [pair["envelope_correlation"] for pair in factor_pairs]))
                        if factor_pairs else None),
                    "coactivity": (float(np.mean([pair["coactivity"] for pair in factor_pairs]))
                                   if factor_pairs else None),
                })

    candidates = []
    last_time = max((float(feature.frame_times[-1]) for feature in features if len(feature.frame_times)), default=0.0)
    for track in tracks:
        concurrent_count = sum(d.get("evidence_type") == "concurrent_factorization"
                               for d in track["diagnostics"])
        ambiguous_factor_count = sum(d.get("evidence_type") == "ambiguous_concurrent_factorization"
                                     for d in track["diagnostics"])
        dominant_count = sum(d.get("evidence_type") == "single_dominant_fingerprint"
                             for d in track["diagnostics"])
        # Keep short concurrent-factor tracks as explicitly unknown when asked.
        # A real Object may only be active in one or two windows, so requiring
        # six windows silently discarded source evidence in the Ground Truth run.
        minimum_support = (1 if include_single_window_unknowns else min_support_windows
                           if concurrent_count or ambiguous_factor_count else
                           1 if include_single_window_unknowns else min_dominant_track_windows)
        if len(track["times"]) < minimum_support:
            continue
        if ((concurrent_count or ambiguous_factor_count) and dominant_count
                and concurrent_count + ambiguous_factor_count < 2 and dominant_count < 2
                and not include_single_window_unknowns):
            # A lone rank-1 observation adjacent to one concurrent-factor window
            # is too weak to establish a new stable identity; it often duplicates
            # one of the already tracked NMF factors.
            continue
        strength = float(np.mean([d["reconstruction_improvement"] for d in track["diagnostics"]]))
        if ((concurrent_count or ambiguous_factor_count) and strength < min_factorization_strength
                and not (ambiguous_factor_count and include_single_window_unknowns)):
            continue
        template = track["template"]
        positions = [p for p in track["positions"] if p is not None]
        anchor = np.asarray(positions[0], dtype=np.float32) if positions else None
        spatial_trajectory = [
            {"time_seconds": float(time_value), "x": float(position[0]),
             "y": float(position[1]), "z": float(position[2])}
            for time_value, position in zip(track["times"], track["positions"])
            if position is not None
        ]
        source_hint = {}
        for table_name in ("elements", "element_metadata", "element_parameters", "objects"):
            table = metadata.get(table_name)
            if isinstance(table, dict) and isinstance(table.get(track["element_id"]), dict):
                source_hint = table[track["element_id"]]
                break
        coordinate_source = ("embedded_adm_ground_truth_automation"
                             if _trusted_adm_identity(source_hint) and source_hint.get("trajectory")
                             else "embedded_adm_carrier_spatial_prior"
                             if source_hint.get("original_adm_object_id") and source_hint.get("trajectory")
                             else "metadata_position_hint" if spatial_trajectory else "unknown")
        source_trajectory = source_hint.get("trajectory")
        if not isinstance(source_trajectory, list):
            source_trajectory = spatial_trajectory
        identity_template = track.get("identity_template", template)
        fingerprint = {"mel": identity_template}
        # This position is inherited from the mixed Element, not measured for
        # the latent factor. Hashing its first XYZ sample split a moving source
        # into a new identity whenever a recurrence began elsewhere in space.
        support_floor = (min_support_windows if concurrent_count or ambiguous_factor_count
                         else min_dominant_track_windows)
        short_support = len(track["times"]) < support_floor
        stable_id = _fingerprint_identity(
            track["element_id"], fingerprint,
            identity_scope=_trusted_adm_identity(source_hint)).replace(
            "jotr_candidate_", "jotr_unknown_" if short_support else "jotr_sore_", 1)
        candidates.append({
            "stable_object_id": stable_id,
            "_fingerprint_id": stable_id,
            "status": ("unknown_short_support_ambiguous_factor_hypothesis"
                       if ambiguous_factor_count and short_support else
                       "ambiguous_weak_factor_hypothesis" if ambiguous_factor_count else
                       "unknown_short_support_concurrent_factor_hypothesis"
                       if concurrent_count and short_support else
                       "ambiguous_spectral_source_hypothesis" if concurrent_count else
                       "unknown_single_window_dominant_hypothesis"
                       if len(track["times"]) == 1 else
                       "ambiguous_recurring_dominant_fingerprint"),
            "evidence_type": ("mixed_factor_and_dominant" if (concurrent_count or ambiguous_factor_count) and dominant_count else
                              "ambiguous_concurrent_factorization" if ambiguous_factor_count else
                              "concurrent_factorization" if concurrent_count else
                              "single_dominant_fingerprint"),
            "single_dominant_source_unverified": bool(dominant_count),
            "source_element_id": track["element_id"],
            "candidate_element_ids": [track["element_id"]],
            "support_window_count": len(track["times"]),
            "start_seconds": min(track["times"]),
            "end_seconds": max(track["times"]) + window_seconds,
            "active_windows": [{"start_seconds": max(0.0, time - window_seconds / 2),
                                "end_seconds": min(last_time, time + window_seconds / 2),
                                "element_id": track["element_id"]}
                               for time in sorted(set(track["times"]))],
            "identity_basis": (["mel_spectral_template", "temporal_coactivity", "source_adm_scope"]
                               if _trusted_adm_identity(source_hint) else
                               ["mel_spectral_template", "temporal_coactivity"]),
            "spatial_anchor": None,
            "spatial_trajectory": [],
            "spatial_coordinate_source": "unknown",
            "carrier_position_trajectory": [
                {"time_seconds": d.get("carrier_position_time_seconds", d["time_seconds"]),
                 "x": d["carrier_position"][0],
                 "y": d["carrier_position"][1], "z": d["carrier_position"][2]}
                for d in track["diagnostics"] if d.get("carrier_position") is not None
            ],
            "source_element_spatial_hint": {
                "spatial_anchor": anchor.tolist() if anchor is not None else None,
                "trajectory": source_trajectory,
                "carrier_adm_object_id": source_hint.get("original_adm_object_id"),
                "source": coordinate_source,
            },
            "source_spatial_hints": [{"element_id": track["element_id"],
                                      "carrier_adm_object_id": source_hint.get("original_adm_object_id"),
                                      "trajectory": source_trajectory}],
            "template": template.tolist(),
            "onset_template": track.get("onset_template", np.zeros(32, dtype=np.float32)).tolist(),
            "factorization_strength": strength,
            "evidence": track["diagnostics"],
        })
    # Spatial samples are factor-specific only when one NMF factor dominates a
    # frame. Attach them before reidentification so recurring factors can use
    # those observations without treating the whole mixed-carrier path as the
    # source path.
    _infer_factor_spatial_trajectories(candidates)

    # Reidentify recurring factors using aggregate and per-window templates.
    # Position is a soft link cue: carrier trajectories can describe a mixture,
    # and must not by themselves split a moving source or block a strong audio
    # history match when the factor-specific spatial evidence is unavailable.
    merged: list[dict[str, Any]] = []
    for item in candidates:
        peers = []
        eligible_links = []
        for candidate in merged:
            same_element = item["source_element_id"] in candidate["candidate_element_ids"]
            if item.get("evidence_type") != candidate.get("evidence_type"):
                continue
            similarity = _candidate_template_similarity(candidate, item)
            simultaneous = any(
                min(left.get("end_seconds", 0.0), right.get("end_seconds", 0.0)) -
                max(left.get("start_seconds", 0.0), right.get("start_seconds", 0.0)) > 0.0
                for left in candidate["active_windows"] for right in item["active_windows"])
            left_hint = candidate.get("source_element_spatial_hint", {})
            right_hint = item.get("source_element_spatial_hint", {})
            if same_element:
                candidate_path = candidate.get("spatial_trajectory") or candidate.get("carrier_position_trajectory", [])
                item_path = item.get("spatial_trajectory") or item.get("carrier_position_trajectory", [])
                path_compatible = _trajectory_link_compatible(
                    {"trajectory": candidate_path}, {"trajectory": item_path})
            else:
                left_factor_path = candidate.get("spatial_trajectory", [])
                right_factor_path = item.get("spatial_trajectory", [])
                path_compatible = (_trajectory_link_compatible(
                    {"trajectory": left_factor_path}, {"trajectory": right_factor_path})
                    if left_factor_path and right_factor_path else None)
            if not same_element and path_compatible is False:
                # Keep the conflict visible even though it will never be an
                # eligible merge; it also lets the new hypothesis receive a
                # distinct ID when its audio fingerprint collides.
                peers.append(candidate)
                continue
            if similarity < _identity_link_floor(same_element, path_compatible):
                continue
            peers.append(candidate)
            if same_element and simultaneous:
                continue
            if not same_element and item.get("evidence_type") == "single_dominant_fingerprint":
                continue
            if not same_element and simultaneous and path_compatible is False:
                continue
            if not same_element and simultaneous and similarity < 0.96:
                continue
            if (same_element and path_compatible is False
                    and item.get("evidence_type") == "single_dominant_fingerprint"):
                left_onset = np.asarray(candidate.get("onset_template", []), dtype=np.float32)
                right_onset = np.asarray(item.get("onset_template", []), dtype=np.float32)
                onset_similarity = (float(np.dot(left_onset, right_onset))
                                    if left_onset.shape == right_onset.shape and left_onset.size else 1.0)
                if onset_similarity < 0.30:
                    continue
            eligible_links.append((similarity, candidate, not same_element))

        target, target_similarity, cross_element_link = _best_identity_link(eligible_links)
        target_path_compatible = None
        if target is not None and cross_element_link:
            left_path = target.get("spatial_trajectory", [])
            right_path = item.get("spatial_trajectory", [])
            if left_path and right_path:
                target_path_compatible = _trajectory_link_compatible(
                    {"trajectory": left_path}, {"trajectory": right_path})

        if target is None:
            stable_id_collision = any(
                candidate["stable_object_id"] == item["stable_object_id"]
                for candidate in merged)
            if peers or stable_id_collision:
                source_hint = item.get("source_element_spatial_hint", {})
                scope = (source_hint.get("carrier_adm_object_id") or item["source_element_id"])
                scope = (f"{scope}:{round(item['start_seconds'] / max(window_seconds, 1e-6))}"
                         f":{len(peers)}:{item['stable_object_id']}")
                item["stable_object_id"] = _fingerprint_identity(
                    item["source_element_id"], {"mel": np.asarray(item["template"], dtype=np.float32)},
                    identity_scope=str(scope)).replace("jotr_candidate_", "jotr_sore_", 1)
                item["identity_resolution"] = (
                    "kept_separate_due_to_concurrent_or_spatially_conflicting_evidence"
                    if peers else "kept_separate_to_avoid_stable_id_collision")
            else:
                item["identity_resolution"] = "single_recurring_factor_track"
            merged.append(item)
            continue
        current = target
        prior_support = current["support_window_count"]
        new_support = item["support_window_count"]
        total_support = prior_support + new_support
        current["factorization_strength"] = (
            current["factorization_strength"] * prior_support +
            item["factorization_strength"] * new_support) / total_support
        current["support_window_count"] = total_support
        current["start_seconds"] = min(current["start_seconds"], item["start_seconds"])
        current["end_seconds"] = max(current["end_seconds"], item["end_seconds"])
        current["candidate_element_ids"] = sorted(set(current["candidate_element_ids"] + item["candidate_element_ids"]))
        current["active_windows"].extend(item["active_windows"])
        current["spatial_trajectory"].extend(item["spatial_trajectory"])
        current["evidence"].extend(item["evidence"])
        current["carrier_position_trajectory"].extend(item.get("carrier_position_trajectory", []))
        current["carrier_position_trajectory"].sort(key=lambda point: point["time_seconds"])
        current["source_spatial_hints"].extend(item.get("source_spatial_hints", []))
        current["identity_resolution"] = (
            "linked_across_elements_by_audio_and_factor_position"
            if cross_element_link and target_path_compatible is True else
            "linked_across_elements_by_audio_with_spatial_conflict"
            if cross_element_link and target_path_compatible is False else
            "linked_across_elements_by_audio_with_unknown_spatial_relation"
            if cross_element_link else "reidentified_after_temporal_gap")
        current["identity_link_similarity"] = float(target_similarity)
        if cross_element_link:
            spatial_basis = ("factor_dominant_spatial_compatibility"
                             if target_path_compatible is True else
                             "factor_spatial_conflict_overridden_by_strong_audio_history"
                             if target_path_compatible is False else
                             "factor_spatial_evidence_unavailable")
            current["identity_basis"] = sorted(set(current["identity_basis"] + [
                "reciprocal_window_audio_template_similarity", spatial_basis]))
            current.setdefault("identity_link_evidence", []).append({
                "linked_element_id": item["source_element_id"],
                "audio_template_similarity": float(target_similarity),
                "factor_trajectory_compatible": target_path_compatible,
            })
        elif path_compatible is True:
            current["identity_basis"] = sorted(set(current["identity_basis"] + [
                "pitch_tolerant_audio_similarity", "factor_dominant_spatial_compatibility"]))
            current.setdefault("identity_link_evidence", []).append({
                "linked_element_id": item["source_element_id"],
                "audio_template_similarity": float(target_similarity),
                "trajectory_compatible": True,
            })
        else:
            current["identity_basis"] = sorted(set(current["identity_basis"] + [
                "pitch_tolerant_audio_similarity", "temporal_reidentification"]))
    # One observation can bridge two carrier Elements during reidentification,
    # but it is too weak to publish as a standalone stable source hypothesis.
    candidates = [item for item in merged if item["support_window_count"] >= 2 or
                  (include_single_window_unknowns and
                   item["status"].startswith("unknown_short_support_concurrent_factor_hypothesis")) or
                  (include_single_window_unknowns and
                   item["status"].startswith("unknown_short_support_ambiguous_factor_hypothesis")) or
                  (include_single_window_unknowns and
                   item["evidence_type"] == "single_dominant_fingerprint")]
    for item in candidates:
        if item["support_window_count"] == 1:
            item["stable_object_id"] = item["stable_object_id"].replace("jotr_sore_", "jotr_unknown_", 1)
            item["identity_resolution"] = "insufficient_recurrence_for_stable_id"
    for item in candidates:
        item.pop("_fingerprint_id", None)
        item["active_windows"].sort(key=lambda window: window["start_seconds"])
        item["spatial_trajectory"].sort(key=lambda point: point["time_seconds"])
        trajectory_by_time = {round(point["time_seconds"], 3): point for point in item["spatial_trajectory"]}
        item["spatial_trajectory"] = list(trajectory_by_time.values())
        # Deduplicate repeated windows without collapsing adjacent analysis blocks.
        unique_windows = {}
        for window in item["active_windows"]:
            unique_windows[round(window["start_seconds"], 3)] = window
        item["active_windows"] = list(unique_windows.values())
    candidates.sort(key=lambda item: (item["source_element_id"], item["start_seconds"], item["stable_object_id"]))
    return {
        "method": f"{window_seconds:g}-second log-mel scan; concurrent factors require reconstruction gain, spectral diversity, envelope independence, and coactivity; recurring rank-1 dominant fingerprints are tracked as weaker unverified hypotheses; pitch-tolerant one-to-one matching links tracks across windows",
        "windows_scanned": windows_scanned,
        "windows_with_concurrent_factor_evidence": accepted_windows,
        "windows_with_ambiguous_factor_evidence": ambiguous_factor_windows,
        "windows_with_single_dominant_fingerprint": dominant_windows,
        "candidate_count": len(candidates),
        "window_seconds": window_seconds,
        "max_components_per_window": max_components,
        "reidentification_gap_seconds": max_gap_seconds,
        "minimum_track_similarity": min_track_similarity,
        "candidates": candidates,
        "limitations": ["spectral factor candidates are not confirmed ADM Objects",
                        "single-channel spectral factorization cannot uniquely establish source identity",
                        "NMF stems require independent listening and source-level validation",
                        "magnitude additivity is used only as a local diagnostic and is not assumed as the JOC mix law"],
    }


def separate_nmf_audio(y: np.ndarray, sample_rate: int, n_fft: int = 2048,
                       hop_length: int = 512,
                       mask_power_override: float | None = None,
                       max_components: int = 2,
                       allow_ambiguous_factor_hypotheses: bool = False
                       ) -> tuple[dict[str, Any], np.ndarray | None]:
    """Experimental variable-rank STFT masking gated by conservative mel-NMF tests.

    Returns component waveforms only when coactive independent factor evidence passes.
    The mixture phase is retained; this is an approximation, not Dolby JOC inversion.
    """
    signal = np.asarray(y, dtype=np.float32).reshape(-1)
    if signal.size < n_fft * 4 or not np.any(np.abs(signal) > 1e-8):
        return {"status": "insufficient_or_silent", "separation_performed": False}, None
    complex_stft = librosa.stft(signal, n_fft=n_fft, hop_length=hop_length)
    magnitude = np.abs(complex_stft).astype(np.float32)
    mel = librosa.feature.melspectrogram(S=magnitude ** 2, sr=sample_rate, n_fft=n_fft, n_mels=64)
    log_mel = librosa.power_to_db(mel, ref=np.max).astype(np.float32)
    diagnostic = estimate_concurrent_spectral_sources(
        log_mel, max_components=max(2, int(max_components)))
    ambiguous = diagnostic["status"] == "ambiguous_concurrent_factor_hypothesis"
    if (diagnostic["status"] != "concurrent_factor_hypothesis"
            and not (ambiguous and allow_ambiguous_factor_hypotheses)):
        return {"status": diagnostic["status"], "separation_performed": False,
                "diagnostic": diagnostic,
                "reason": "concurrent independent spectral factors did not pass conservative acceptance"}, None

    matrix = np.ascontiguousarray((magnitude / (float(magnitude.max()) + 1e-9)).T, dtype=np.float32)
    # Sparse penalties made the short-window templates collapse onto one
    # factor (one template absorbed both the low and high source while the
    # other duplicated the high source). Unregularized NMF materially reduces
    # that leakage on deterministic source-level validation.
    rank = int(diagnostic.get("hypothesis_component_count", 1) if ambiguous
               else diagnostic.get("estimated_components", 1))
    model = NMF(n_components=rank, init="nndsvd", solver="cd", beta_loss="frobenius",
                max_iter=500, tol=5e-4, random_state=0,
                alpha_W=0.0, alpha_H=0.0, l1_ratio=0.0)
    with warnings.catch_warnings():
        warnings.simplefilter("ignore", ConvergenceWarning)
        activations = model.fit_transform(matrix)
    templates = model.components_.T
    component_magnitudes = [templates[:, k:k + 1] * activations[:, k][None, :]
                            for k in range(rank)]
    accepted_pairs = diagnostic.get("accepted_component_pairs", [])
    template_similarity = (float(np.mean([pair["spectral_similarity"] for pair in accepted_pairs]))
                           if accepted_pairs else 0.0)
    # Closely related timbres (for example two notes from the same instrument)
    # are less smeared by a magnitude-ratio mask. Distinct factors benefit from
    # the sharper Wiener-style squared mask.
    mask_power = (float(mask_power_override) if mask_power_override is not None
                  else 0.5 if ambiguous else
                  1.0 if template_similarity >= 0.55 else 2.0)
    power_masks = [m ** mask_power for m in component_magnitudes]
    denominator = np.sum(power_masks, axis=0) + 1e-10
    masks = [power_masks[k] / denominator for k in range(rank)]
    components = np.stack([
        librosa.istft(complex_stft * masks[k], n_fft=n_fft, hop_length=hop_length,
                      length=signal.size).astype(np.float32)
        for k in range(rank)
    ])
    residual = signal - components.sum(axis=0)
    template_unit = templates / (np.linalg.norm(templates, axis=0, keepdims=True) + 1e-9)
    similarities = template_unit.T @ template_unit
    similarity = (float(np.mean(similarities[np.triu_indices(rank, 1)]))
                  if rank > 1 else 1.0)
    if rank > 1:
        correlations = np.corrcoef(activations.T)
        envelope_corr = float(np.mean(correlations[np.triu_indices(rank, 1)]))
    else:
        envelope_corr = 1.0
    result = {
        "status": ("ambiguous_experimental_stems_created" if ambiguous
                   else "experimental_stems_created"),
        "separation_performed": True,
        "method": f"rank-{rank} magnitude STFT-NMF adaptive ratio/Wiener masks with mixture phase",
        "estimated_components": rank,
        "mask_power": mask_power,
        "mask_strategy": "magnitude ratio for similar spectra (cosine >= 0.55); squared Wiener mask otherwise",
        "diagnostic": diagnostic,
        "factor_hypothesis_uncertain": bool(ambiguous),
        "relative_mixture_residual": float(np.linalg.norm(residual) / (np.linalg.norm(signal) + 1e-9)),
        "stft_template_similarity": similarity,
        "stft_activation_correlation": envelope_corr,
        "component_rms": [float(np.sqrt(np.mean(np.square(component)))) for component in components],
        "warning": "Experimental spectral stems; not confirmed ADM Objects or a JOC mix-law inversion.",
    }
    return result, components


def _evaluate_factor_pairs(stems: list[dict[str, Any]], sample_rate: int) -> list[dict[str, Any]]:
    """Summarize differences between exported factors without treating them as ground truth."""
    groups: dict[str, list[dict[str, Any]]] = {}
    for stem in stems:
        for element_id in stem.get("source_element_ids", []):
            groups.setdefault(element_id, []).append(stem)
    evaluations = []
    for element_id, pair in groups.items():
        if len(pair) != 2:
            continue
        signals = [sf.read(item["audio_path"], dtype="float32")[0].reshape(-1) for item in pair]
        if signals[0].shape != signals[1].shape:
            continue
        active = [(np.abs(signal) > 1e-7) for signal in signals]
        overlap = active[0] & active[1]
        overlap_indices = np.flatnonzero(overlap)
        waveform_correlation = None
        if len(overlap_indices) >= 100:
            # Uniform deterministic subsampling bounds memory on long programmes.
            stride = max(1, len(overlap_indices) // 200_000)
            samples_a = signals[0][overlap_indices[::stride]]
            samples_b = signals[1][overlap_indices[::stride]]
            if np.std(samples_a) > 1e-8 and np.std(samples_b) > 1e-8:
                waveform_correlation = float(np.corrcoef(samples_a, samples_b)[0, 1])
        centroids = []
        envelopes = []
        frame_active = []
        for signal in signals:
            rms = librosa.feature.rms(y=signal, frame_length=2048, hop_length=512)[0]
            centroid = librosa.feature.spectral_centroid(y=signal, sr=sample_rate,
                                                          n_fft=2048, hop_length=512)[0]
            active_frames = rms > max(float(rms.max()) * 0.05, 1e-8)
            frame_active.append(active_frames)
            centroids.append(float(np.mean(centroid[active_frames])) if np.any(active_frames) else 0.0)
            envelopes.append(rms)
        common_length = min(len(envelopes[0]), len(envelopes[1]))
        both_active = frame_active[0][:common_length] | frame_active[1][:common_length]
        envelope_corr = None
        if np.count_nonzero(both_active) >= 3:
            a, b = envelopes[0][:common_length][both_active], envelopes[1][:common_length][both_active]
            if np.std(a) > 1e-8 and np.std(b) > 1e-8:
                envelope_corr = float(np.corrcoef(a, b)[0, 1])
        evaluations.append({
            "source_element_id": element_id,
            "stable_object_ids": [item["stable_object_id"] for item in pair],
            "overlap_sample_count": int(len(overlap_indices)),
            "overlap_waveform_correlation": waveform_correlation,
            "active_frame_spectral_centroid_hz": centroids,
            "active_frame_rms_envelope_correlation": envelope_corr,
            "interpretation": "internal factor distinctness indicators only; not source-separation ground-truth metrics",
        })
    return evaluations


def export_spectral_candidate_stems(audio: np.ndarray, sample_rate: int,
                                    scan: dict[str, Any], output_dir: str | Path,
                                    source_metadata: dict[str, Any] | None = None,
                                    min_template_similarity: float = 0.70,
                                    mask_power_override: float | None = None,
                                    temporal_template_weight: float = 0.40) -> dict[str, Any]:
    """Write experimental separated PCM stems for persistent SORE factor tracks."""
    output_dir = Path(output_dir)
    output_dir.mkdir(parents=True, exist_ok=True)
    audio = np.asarray(audio, dtype=np.float32)
    if audio.ndim != 2:
        raise ValueError("audio must be samples x elements")
    sample_count, element_count = audio.shape
    duration = sample_count / sample_rate
    element_index = {f"element_{i + 1:02d}": i for i in range(element_count)}
    source_metadata = source_metadata or {}
    temporal_template_weight = float(np.clip(temporal_template_weight, 0.0, 0.8))
    metadata_elements = source_metadata.get("elements")
    if isinstance(metadata_elements, dict) and len(metadata_elements) == element_count:
        element_index.update({element_id: index for index, element_id in enumerate(metadata_elements)})
    candidates = [item for item in scan.get("candidates", [])
                  if np.asarray(item.get("template", [])).size]
    states = [{"candidate": candidate,
               "template": np.asarray(candidate["template"], dtype=np.float32),
               "stem": np.zeros(sample_count, dtype=np.float32),
               "output_mask": np.zeros(sample_count, dtype=np.float32),
               "last_fingerprint": None, "last_element_id": None,
               "last_time_seconds": None,
               "matched_windows": [], "rejected_windows": [],
               "element_ids": sorted(set(candidate.get("candidate_element_ids", [])))}
              for candidate in candidates]
    # Separate each carrier window once, then match all active stable tracks to
    # its factors together. Independent per-candidate argmax allowed two IDs to
    # claim one component and let close fingerprints swap between components.
    groups: dict[tuple[str, float], list[tuple[int, dict[str, Any]]]] = {}
    for candidate_index, state in enumerate(states):
        candidate = state["candidate"]
        events = candidate.get("evidence", [])
        matched_elements = set()
        for event in events:
            element_id = event.get("element_id", candidate.get("source_element_id", ""))
            if element_id not in element_index or "time_seconds" not in event:
                continue
            center = float(event["time_seconds"])
            key = (element_id, round(center, 3))
            groups.setdefault(key, []).append((candidate_index, event))
            matched_elements.add(element_id)
        if not events:
            fallback_elements = state["element_ids"] or [candidate.get("source_element_id", "")]
            center = (float(candidate.get("start_seconds", 0.0)) +
                      float(candidate.get("end_seconds", duration))) * 0.5
            for element_id in fallback_elements:
                if element_id in element_index:
                    groups.setdefault((element_id, round(center, 3)), []).append(
                        (candidate_index, {"element_id": element_id, "time_seconds": center}))

    fade_samples = max(1, int(sample_rate * 0.01))
    half = float(scan.get("window_seconds", 4.0)) * 0.5
    for (element_id, center_key), members in sorted(groups.items(), key=lambda item: item[0]):
        center = float(center_key)
        channel = audio[:, element_index[element_id]]
        active_start = max(0.0, center - half)
        active_end = min(duration, center + half)
        active_a = int(round(active_start * sample_rate))
        active_b = min(sample_count, int(round(active_end * sample_rate)))
        if active_b - active_a < int(sample_rate * 0.5):
            continue
        context = channel[active_a:active_b]
        single_dominant_window = all(
            event.get("evidence_type") == "single_dominant_fingerprint"
            for _, event in members)
        if single_dominant_window:
            # No source separation is claimed here. Preserve the observed
            # dominant window as a candidate clip, including its mixture context.
            frame_length = min(2048, max(256, len(context) // 4))
            hop = max(1, frame_length // 4)
            frame_rms = librosa.feature.rms(y=context, frame_length=frame_length,
                                            hop_length=hop, center=True)[0]
            threshold = max(float(frame_rms.max(initial=0.0)) * 0.05, 1e-7)
            active_frames = np.flatnonzero(frame_rms >= threshold)
            if len(active_frames):
                margin = int(sample_rate * 0.03)
                clip_a = max(0, int(active_frames[0]) * hop - margin)
                clip_b = min(len(context), int(active_frames[-1]) * hop + frame_length + margin)
            else:
                clip_a, clip_b = 0, 0
            copied_context = np.zeros_like(context)
            if clip_b > clip_a:
                copied_context[clip_a:clip_b] = context[clip_a:clip_b]
                fade = min(fade_samples, (clip_b - clip_a) // 2)
                if fade:
                    ramp = np.linspace(0.0, 1.0, fade, endpoint=False, dtype=np.float32)
                    copied_context[clip_a:clip_a + fade] *= ramp
                    copied_context[clip_b - fade:clip_b] *= ramp[::-1]
            components = copied_context[None, :]
            separation = {"status": "single_dominant_window_copy",
                          "separation_performed": False}
        else:
            separation, components = separate_nmf_audio(
                context, sample_rate, mask_power_override=mask_power_override,
                max_components=max(2, int(scan.get("max_components_per_window", 4))),
                allow_ambiguous_factor_hypotheses=any(
                    bool(event.get("factor_hypothesis_uncertain")) for _, event in members))
            if components is None:
                for candidate_index, _ in members:
                    states[candidate_index]["rejected_windows"].append({
                        "element_id": element_id, "time_seconds": center,
                        "reason": separation.get("reason", separation.get("status"))})
                continue
        fingerprints = []
        for component in components:
            spec = np.abs(librosa.stft(component, n_fft=2048, hop_length=512)) ** 2
            mel = librosa.feature.melspectrogram(S=spec, sr=sample_rate, n_fft=2048, n_mels=64)
            log_mel = librosa.power_to_db(mel, ref=np.max)
            power = np.power(10.0, np.clip(log_mel - float(log_mel.max()), -60, 0) / 10.0)
            fingerprint = power.mean(axis=1).astype(np.float32)
            fingerprints.append(fingerprint / (np.linalg.norm(fingerprint) + 1e-9))

        references = []
        for candidate_index, event in members:
            state = states[candidate_index]
            event_template = event.get("factor_template")
            reference = (np.asarray(event_template, dtype=np.float32)
                         if event_template is not None else state["template"])
            reference = reference / (np.linalg.norm(reference) + 1e-9)
            references.append(reference)
        similarity_rows = []
        for (candidate_index, _), reference in zip(members, references):
            state = states[candidate_index]
            row = []
            for fingerprint in fingerprints:
                local_similarity = _pitch_tolerant_template_similarity(reference, fingerprint)
                global_similarity = _pitch_tolerant_template_similarity(
                    state["template"], fingerprint)
                temporal_similarity = None
                if (state["last_fingerprint"] is not None
                        and state["last_element_id"] == element_id
                        and center - float(state["last_time_seconds"]) <=
                        float(scan.get("reidentification_gap_seconds", 32.0))):
                    temporal_similarity = _pitch_tolerant_template_similarity(
                        state["last_fingerprint"], fingerprint)
                if temporal_similarity is None:
                    score = 0.85 * local_similarity + 0.15 * global_similarity
                else:
                    score = ((1.0 - temporal_template_weight) *
                             (0.85 * local_similarity + 0.15 * global_similarity) +
                             temporal_template_weight * temporal_similarity)
                row.append(score)
            similarity_rows.append(row)
        similarity_matrix = np.asarray(similarity_rows, dtype=np.float32)
        assignments = ({0: 0} if single_dominant_window and len(members) == 1 else
                       _optimal_template_assignments(similarity_matrix, min_template_similarity))
        if single_dominant_window and len(members) == 1:
            similarity_matrix[0, 0] = 1.0
        component_assignments: dict[int, set[int]] = {
            row: {component_index} for row, component_index in assignments.items()
        }
        claimed_components = {component_index for component_index in assignments.values()}
        # A single stable object may yield several local NMF factors inside one
        # window (for example, one instrument changing pitch). Attach extra
        # factors only when one stable fingerprint wins clearly; all primary
        # factors remain globally one-to-one across distinct stable IDs.
        if len(members) > 1 and similarity_matrix.shape[0] > 1:
            for component_index in range(components.shape[0]):
                if component_index in claimed_components:
                    continue
                ranking = np.argsort(similarity_matrix[:, component_index])[::-1]
                best_row = int(ranking[0])
                best_score = float(similarity_matrix[best_row, component_index])
                second_score = float(similarity_matrix[int(ranking[1]), component_index])
                if (best_row in component_assignments and best_score >= 0.85
                        and best_score - second_score >= 0.10):
                    component_assignments[best_row].add(component_index)
                    claimed_components.add(component_index)

        for member_row, (candidate_index, event) in enumerate(members):
            state = states[candidate_index]
            assigned_components = sorted(component_assignments.get(member_row, set()))
            if not assigned_components:
                state["rejected_windows"].append({
                    "element_id": element_id, "time_seconds": center,
                    "reason": "no confident component assignment passed the stable-factor threshold",
                    "similarities": similarity_matrix[member_row].tolist()})
                continue
            selected = assignments.get(member_row, assigned_components[0])
            segment = np.sum(components[assigned_components], axis=0)
            if len(segment) != active_b - active_a:
                state["rejected_windows"].append({
                    "element_id": element_id, "time_seconds": center,
                    "reason": "separated segment length mismatch"})
                continue
            fade = min(fade_samples, len(segment) // 2)
            if fade:
                ramp = np.linspace(0.0, 1.0, fade, endpoint=False, dtype=np.float32)
                segment[:fade] *= ramp
                segment[-fade:] *= ramp[::-1]
            state["stem"][active_a:active_b] += segment
            state["output_mask"][active_a:active_b] = (np.abs(segment) > 1e-7).astype(np.float32)
            state["last_fingerprint"] = fingerprints[selected].copy()
            state["last_element_id"] = element_id
            state["last_time_seconds"] = center
            state["matched_windows"].append({
                "element_id": element_id, "time_seconds": center,
                "start_seconds": active_start, "end_seconds": active_end,
                "template_similarity": float(similarity_matrix[member_row, selected]),
                "component_index": int(selected),
                "component_indices": assigned_components,
                "evidence_type": event.get("evidence_type", "concurrent_factorization"),
                "factor_hypothesis_uncertain": bool(event.get("factor_hypothesis_uncertain", False)),
                "single_dominant_source_unverified": bool(event.get("single_dominant_source_unverified", False)),
                "component_similarities": similarity_matrix[member_row].tolist(),
                "mask_power": separation.get("mask_power"),
                "mixture_residual": separation.get("relative_mixture_residual")})

    manifests = []
    for state in states:
        candidate = state["candidate"]
        matched_windows = state["matched_windows"]
        if not matched_windows:
            continue
        safe_id = "".join(char if char.isalnum() or char in "-_" else "_"
                          for char in str(candidate["stable_object_id"]))
        path = output_dir / f"{safe_id}.wav"
        sf.write(path, state["stem"], sample_rate, subtype="PCM_24")
        hint = {}
        for element_id in state["element_ids"] or [candidate.get("source_element_id", "")]:
            for table_name in ("elements", "element_metadata", "element_parameters", "objects"):
                table = source_metadata.get(table_name)
                if isinstance(table, dict) and isinstance(table.get(element_id), dict):
                    hint = table[element_id]
                    break
            if hint:
                break
        manifests.append({
            "stable_object_id": candidate["stable_object_id"],
            "status": ("experimental_ambiguous_spectral_factor"
                       if candidate.get("evidence_type") == "ambiguous_concurrent_factorization"
                       else "experimental_separated_spectral_factor"),
            "evidence_type": candidate.get("evidence_type", "concurrent_factorization"),
            "single_dominant_source_unverified": candidate.get("single_dominant_source_unverified", False),
            "audio_path": str(path),
            "source_element_ids": state["element_ids"],
            "source_original_adm_object_id": (hint.get("original_adm_object_id")
                                                if hint.get("identity_is_ground_truth") is not False else None),
            "source_carrier_adm_object_id": hint.get("original_adm_object_id"),
            "spatial_anchor": candidate.get("spatial_anchor"),
            "spatial_trajectory": candidate.get("spatial_trajectory", []),
            "spatial_coordinate_source": candidate.get("spatial_coordinate_source", "unknown"),
            "spatial_reconstruction": candidate.get("spatial_reconstruction"),
            "source_element_spatial_hint": candidate.get("source_element_spatial_hint"),
            "active_duration_seconds": sum(w["end_seconds"] - w["start_seconds"] for w in matched_windows),
            "matched_windows": matched_windows,
            "rejected_windows": state["rejected_windows"],
            "coverage_ratio": float(np.mean(state["output_mask"] > 0)),
            "warning": "Experimental spectral candidate; rank-1 dominant windows are mixture-context copies, not isolated sources.",
            "mixture_copy_windows": sum(bool(w.get("single_dominant_source_unverified"))
                                         for w in matched_windows),
        })
    stem_count = len(manifests)
    pairwise_evaluations = _evaluate_factor_pairs(manifests, sample_rate)
    manifest_path = output_dir / "spectral_candidate_stems.json"
    manifest_path.write_text(json.dumps({
        "format": "JOTR experimental SORE stems",
        "sample_rate": sample_rate,
        "frame_count": sample_count,
        "separation_method": "per-window variable-rank magnitude STFT-NMF adaptive ratio/Wiener masks; mixture phase; 10 ms fades",
        "mask_strategy": "magnitude ratio when template cosine >= 0.55; squared Wiener mask otherwise",
        "stems": manifests,
        "stem_count": stem_count,
        "pairwise_evaluations": pairwise_evaluations,
        "limitations": ["stems cover only windows with recurring NMF factor evidence",
                        "the factorization is not an E-AC-3 JOC decoder or inversion",
                        "source identity and ADM Object status remain unconfirmed",
                        "factor XYZ is inferred from the carrier only during factor-dominant frames and is not original-ADM ground truth; Size and Gain remain unknown"],
    }, ensure_ascii=False, indent=2), encoding="utf-8")
    return {"directory": str(output_dir), "manifest": str(manifest_path),
            "stem_count": stem_count, "stems": manifests,
            "pairwise_evaluations": pairwise_evaluations}
