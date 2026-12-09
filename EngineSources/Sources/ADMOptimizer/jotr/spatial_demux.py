"""Spatial-switch hypotheses for carrier Elements with jumping automation.

This module deliberately separates a *spatial allocation hypothesis* from
audio separation.  A decoded JOC carrier can jump between positions that look
like different original Objects; those jumps are useful evidence, but they do
not by themselves yield two independent PCM signals.
"""
from __future__ import annotations

from collections import defaultdict
from typing import Any

import numpy as np

from .models import ElementFeatures


def _trajectory_points(hint: dict[str, Any]) -> list[tuple[float, np.ndarray]]:
    raw = hint.get("trajectory", hint.get("positions", []))
    if not isinstance(raw, list):
        return []
    points: list[tuple[float, np.ndarray]] = []
    for point in raw:
        if not isinstance(point, dict):
            continue
        try:
            time = float(point.get("time_seconds", point.get("time", point.get("t"))))
            xyz = np.asarray([point[axis] for axis in ("x", "y", "z")], dtype=np.float32)
        except (KeyError, TypeError, ValueError):
            continue
        if np.isfinite(time) and xyz.shape == (3,) and np.isfinite(xyz).all():
            points.append((time, xyz))
    return sorted(points, key=lambda item: item[0])


def _audio_vector(feature: ElementFeatures | None, time_seconds: float) -> np.ndarray | None:
    if feature is None or not len(feature.frame_times) or not feature.log_mel.size:
        return None
    index = int(np.argmin(np.abs(feature.frame_times - time_seconds)))
    vector = np.asarray(feature.log_mel[:, index], dtype=np.float32)
    vector = vector - float(vector.mean())
    norm = float(np.linalg.norm(vector))
    return vector / norm if norm > 1e-8 else None


def _cosine(left: np.ndarray | None, right: np.ndarray | None) -> float | None:
    if left is None or right is None or left.shape != right.shape:
        return None
    return float(np.clip(np.dot(left, right), -1.0, 1.0))


def discover_spatial_switch_hypotheses(
        metadata: dict[str, Any], features: list[ElementFeatures], *,
        radial_tolerance: float = 0.12, elevation_tolerance: float = 0.12,
        minimum_jump_distance: float = 0.30, minimum_mode_points: int = 2,
        minimum_mode_support_points: int = 32,
        minimum_repeated_switches: int = 3,
        maximum_audio_similarity: float = 0.80,
) -> dict[str, Any]:
    """Find carrier automation that switches between distinct orbit-like modes.

    Modes are clustered by radius in the XY plane and Z elevation. This models
    the user's circular-trajectory example without treating it as a universal
    ADM law. Each returned mode is a proposed latent Object trajectory. Audio
    vectors only report whether its time regions differ; this function never
    claims source PCM recovery or emits a stem.
    """
    feature_by_id = {feature.element_id: feature for feature in features}
    tables = [metadata.get(name) for name in
              ("elements", "element_metadata", "element_parameters", "objects")]
    element_hints: dict[str, dict[str, Any]] = {}
    for table in tables:
        if isinstance(table, dict):
            for element_id, hint in table.items():
                if isinstance(hint, dict) and element_id not in element_hints:
                    element_hints[element_id] = hint

    hypotheses: list[dict[str, Any]] = []
    for element_id, hint in element_hints.items():
        points = _trajectory_points(hint)
        if len(points) < max(2 * minimum_mode_points, 4):
            continue
        observations = []
        for time, xyz in points:
            observations.append({
                "time_seconds": float(time), "position": xyz,
                "radius_xy": float(np.linalg.norm(xyz[:2])), "z": float(xyz[2]),
                "audio": _audio_vector(feature_by_id.get(element_id), time),
            })

        # Greedy deterministic clustering keeps the output stable and makes
        # the spatial assumption visible in the report. It is intentionally
        # conservative: only radius/Z-separated modes form a split proposal.
        modes: list[dict[str, Any]] = []
        assignments: list[int] = []
        for observation in observations:
            compatible = [
                (abs(observation["radius_xy"] - mode["radius_xy"]) / radial_tolerance +
                 abs(observation["z"] - mode["z"]) / elevation_tolerance, index)
                for index, mode in enumerate(modes)
                if abs(observation["radius_xy"] - mode["radius_xy"]) <= radial_tolerance
                and abs(observation["z"] - mode["z"]) <= elevation_tolerance
            ]
            if compatible:
                _, index = min(compatible)
                mode = modes[index]
                count = len(mode["observations"])
                mode["radius_xy"] = (mode["radius_xy"] * count + observation["radius_xy"]) / (count + 1)
                mode["z"] = (mode["z"] * count + observation["z"]) / (count + 1)
            else:
                index = len(modes)
                modes.append({"radius_xy": observation["radius_xy"], "z": observation["z"],
                              "observations": []})
            modes[index]["observations"].append(observation)
            assignments.append(index)

        retained = [index for index, mode in enumerate(modes)
                    if len(mode["observations"]) >= minimum_mode_points]
        if len(retained) < 2:
            continue
        remap = {old: new for new, old in enumerate(retained)}
        jumps = []
        for index in range(1, len(observations)):
            previous, current = observations[index - 1], observations[index]
            if assignments[index - 1] not in remap or assignments[index] not in remap:
                continue
            distance = float(np.linalg.norm(current["position"] - previous["position"]))
            if assignments[index - 1] != assignments[index] and distance >= minimum_jump_distance:
                jumps.append({"time_seconds": current["time_seconds"], "distance_xyz": distance,
                              "from_mode": remap[assignments[index - 1]],
                              "to_mode": remap[assignments[index]]})
        if not jumps:
            continue

        result_modes = []
        for old_index in retained:
            mode = modes[old_index]
            vectors = [item["audio"] for item in mode["observations"] if item["audio"] is not None]
            mean_audio = None
            if vectors:
                mean_audio = np.mean(vectors, axis=0)
                mean_audio /= float(np.linalg.norm(mean_audio) + 1e-9)
            positions = [item["position"] for item in mode["observations"]]
            xy_angles = np.unwrap(np.asarray([np.arctan2(position[1], position[0])
                                               for position in positions], dtype=np.float32))
            result_modes.append({
                "latent_track_id": f"jotr_spatial_{element_id}_{remap[old_index] + 1:02d}",
                "radius_xy": float(mode["radius_xy"]), "z": float(mode["z"]),
                "point_count": len(mode["observations"]),
                "azimuth_span_radians": float(np.ptp(xy_angles)) if len(xy_angles) > 1 else 0.0,
                "trajectory": [
                    {"time_seconds": item["time_seconds"], "x": float(item["position"][0]),
                     "y": float(item["position"][1]), "z": float(item["position"][2])}
                    for item in mode["observations"]
                ],
                "audio_template": mean_audio.tolist() if mean_audio is not None else None,
            })
        pairwise_audio = []
        audio_similarity_by_pair: dict[tuple[int, int], float | None] = {}
        for left in range(len(result_modes)):
            for right in range(left + 1, len(result_modes)):
                left_audio = result_modes[left]["audio_template"]
                right_audio = result_modes[right]["audio_template"]
                similarity = _cosine(
                    np.asarray(left_audio, dtype=np.float32) if left_audio is not None else None,
                    np.asarray(right_audio, dtype=np.float32) if right_audio is not None else None)
                pairwise_audio.append({"left_mode": left, "right_mode": right,
                                       "mean_audio_template_similarity": similarity})
                audio_similarity_by_pair[(left, right)] = similarity

        # The full set of spatial modes describes automation, and is much too
        # broad to equate with hidden Objects. Publish only a pair repeatedly
        # visited by the same carrier, with enough temporal support and audio
        # evidence that differs between its two spatial states.
        pair_events: dict[tuple[int, int], list[dict[str, Any]]] = defaultdict(list)
        for event in jumps:
            pair_events[tuple(sorted((event["from_mode"], event["to_mode"])))].append(event)
        for (left, right), events in pair_events.items():
            left_mode, right_mode = result_modes[left], result_modes[right]
            similarity = audio_similarity_by_pair.get((left, right))
            if (len(events) < minimum_repeated_switches or
                    min(left_mode["point_count"], right_mode["point_count"]) < minimum_mode_support_points or
                    similarity is None or similarity > maximum_audio_similarity):
                continue
            confidence = min(0.95, 0.25 + 0.10 * len(events) +
                             0.002 * (left_mode["point_count"] + right_mode["point_count"]) +
                             0.30 * (1.0 - similarity))
            hypotheses.append({
                "carrier_element_id": element_id,
                "status": "spatial_switch_split_hypothesis",
                "confidence": float(confidence),
                "model": "XY-radius plus Z modes; suitable for orbit-like trajectories only",
                "jump_count": len(events), "switch_events": events,
                "latent_trajectory_hypotheses": [left_mode, right_mode],
                "audio_evidence": [{"left_mode": 0, "right_mode": 1,
                                    "mean_audio_template_similarity": similarity}],
                "audio_allocation": "not performed; source PCM remains inseparable until audio evidence validates an allocation",
                "limitations": [
                    "position modes are inferred hypotheses, not original ADM Object IDs",
                    "a coordinate switch does not prove an audio-source switch",
                    "the model assumes orbit-like paths centered at the ADM Cartesian origin",
                ],
            })
    return {
        "method": "detect carrier automation jumps and group orbit-like positions by XY radius and Z elevation",
        "hypothesis_count": len(hypotheses), "hypotheses": hypotheses,
        "limitations": [
            "only Elements with embedded or supplied position trajectories can be analyzed",
            "does not reconstruct independent PCM without separate audio evidence",
        ],
    }
