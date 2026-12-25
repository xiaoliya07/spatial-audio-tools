from __future__ import annotations

import hashlib
from typing import Any

import numpy as np

from ..models import ElementFeatures, InferredObjectProfile


def _trusted_adm_identity(hint: dict[str, Any]) -> str | None:
    """Read an ADM identity only when its source explicitly marks it as GT.

    An embedded ADM ID maps the carrier track. That alone does not prove the
    pre-encode Object identity, so carrier IDs must not hard-block re-linking.
    """
    value = hint.get("original_adm_object_id")
    if value is None or hint.get("identity_is_ground_truth") is False:
        return None
    return str(value)


def _unit_vector(value: np.ndarray) -> np.ndarray:
    value = np.asarray(value, dtype=np.float32).reshape(-1)
    value = value - value.mean() if value.size else value
    norm = float(np.linalg.norm(value))
    return value / norm if norm > 1e-8 else np.zeros_like(value)


def _cosine(a: np.ndarray, b: np.ndarray) -> float:
    if a.shape != b.shape or not a.size:
        return 0.0
    return float(np.clip(np.dot(a, b), -1.0, 1.0))


def _xyz(value: Any) -> np.ndarray | None:
    """Read common Cartesian position shapes without assuming a particular exporter."""
    if isinstance(value, dict):
        for keys in (("x", "y", "z"), ("X", "Y", "Z")):
            if all(k in value for k in keys):
                try:
                    point = np.asarray([float(value[k]) for k in keys], dtype=np.float32)
                    return point if np.all(np.isfinite(point)) else None
                except (TypeError, ValueError):
                    return None
        for key in ("position", "coordinates", "cartesian"):
            if key in value:
                point = _xyz(value[key])
                if point is not None:
                    return point
    if isinstance(value, (list, tuple)) and len(value) >= 3:
        try:
            point = np.asarray(value[:3], dtype=np.float32)
            return point if np.all(np.isfinite(point)) else None
        except (TypeError, ValueError):
            return None
    return None


def _position_at(hint: dict[str, Any], time_seconds: float) -> np.ndarray | None:
    for key in ("trajectory", "positions", "automation", "position_trajectory"):
        points = hint.get(key)
        if isinstance(points, list) and points:
            parsed = []
            for item in points:
                if not isinstance(item, dict):
                    continue
                t = item.get("time_seconds", item.get("time", item.get("t", 0.0)))
                try:
                    parsed.append((abs(float(t) - time_seconds), _xyz(item)))
                except (TypeError, ValueError):
                    continue
            parsed = [(d, p) for d, p in parsed if p is not None]
            if parsed:
                return min(parsed, key=lambda item: item[0])[1]
    return _xyz(hint)


def _carrier_trajectories_conflict(a: dict[str, Any], b: dict[str, Any]) -> bool:
    """Return true only for clearly incompatible, time-aligned carrier paths."""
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
            except (TypeError, ValueError):
                continue
            position = _xyz(item)
            if position is not None:
                parsed.append((time_value, position))
        return sorted(parsed, key=lambda item: item[0])

    left, right = points(a), points(b)
    if not left or not right:
        return False
    overlap_start = max(left[0][0], right[0][0])
    overlap_end = min(left[-1][0], right[-1][0])
    if overlap_end - overlap_start >= 2.0:
        sample_times = np.arange(overlap_start, overlap_end + 1e-6, 1.0)
        distances = []
        left_times = np.asarray([item[0] for item in left])
        right_times = np.asarray([item[0] for item in right])
        for time_value in sample_times:
            li = int(np.argmin(np.abs(left_times - time_value)))
            ri = int(np.argmin(np.abs(right_times - time_value)))
            distances.append(float(np.linalg.norm(left[li][1] - right[ri][1])))
        return bool(np.median(distances) > 0.35 and np.quantile(distances, 0.8) > 0.55)

    # For non-overlapping activity, a nearby handoff can support a link. A
    # large teleport between carrier paths is contradictory evidence.
    if left[-1][0] < right[0][0]:
        distance = float(np.linalg.norm(left[-1][1] - right[0][1]))
    elif right[-1][0] < left[0][0]:
        distance = float(np.linalg.norm(right[-1][1] - left[0][1]))
    else:
        return False
    return distance > 0.75


def _fingerprint_identity(element_id: str, fingerprint: dict[str, Any],
                          position: np.ndarray | None = None,
                          identity_scope: str | None = None) -> str:
    """Create a repeatable review ID from audio, independent of Element and XYZ.

    Coordinates help track matching and trajectories, but do not define identity.
    Element IDs also stay out so a source can move between Elements without
    changing its JOTR Stable ID. An explicit ADM scope prevents merging
    candidates from distinct source Object tracks; it is not exposed as the ID.
    """
    signature_parts: list[bytes] = []
    for key in ("mel", "temporal", "mfcc"):
        vector = np.asarray(fingerprint.get(key, []), dtype=np.float32).reshape(-1)
        if vector.size and np.isfinite(vector).all():
            quantized = np.round(np.clip(vector, -1.0, 1.0) * 8.0).astype(np.int8)
            signature_parts.append(key.encode("ascii") + b"\0" + len(quantized).to_bytes(2, "little") + quantized.tobytes())
    # Include high-frequency and temporal/MFCC evidence so different sounds
    # cannot collide simply because their first Mel bands are alike. If no audio
    # fingerprint exists, fall back to an available anchor.
    scope = identity_scope or (element_id if not signature_parts else "")
    payload = (b"fingerprint-v4\0" + scope.encode("utf-8") + b"\0" +
               (b"\0".join(signature_parts) if signature_parts else b"no-audio-fingerprint"))
    return "jotr_candidate_" + hashlib.sha1(payload).hexdigest()[:12]


class OPKE:
    """Scan time windows and reassemble recurring audio/spatial fingerprints.

    A stable ID describes a recurring inferred track. It is not an original ADM
    Object ID, and it does not claim to separate simultaneous sources inside a
    mixed Element.
    """

    def __init__(self, min_activity_db: float = -55.0, ambiguous_band: float = 0.08,
                 match_threshold: float = 0.74, cross_element_threshold: float = 0.96,
                 cross_element_spatial_threshold: float = 0.90,
                 same_element_continuity_threshold: float = 0.42,
                 position_weight: float = 0.30,
                 max_gap_seconds: float = 3600.0):
        self.min_activity_db = min_activity_db
        self.ambiguous_band = ambiguous_band
        self.match_threshold = match_threshold
        self.cross_element_threshold = cross_element_threshold
        self.cross_element_spatial_threshold = cross_element_spatial_threshold
        self.same_element_continuity_threshold = same_element_continuity_threshold
        self.position_weight = position_weight
        self.max_gap_seconds = max_gap_seconds

    @staticmethod
    def _element_hints(metadata: dict[str, Any], element_id: str) -> dict[str, Any]:
        if not metadata:
            return {}
        for key in ("elements", "element_metadata", "element_parameters", "objects"):
            table = metadata.get(key)
            if isinstance(table, dict) and element_id in table:
                return table[element_id] if isinstance(table[element_id], dict) else {"value": table[element_id]}
            if isinstance(table, list):
                for item in table:
                    if isinstance(item, dict) and str(item.get("element_id", item.get("id", ""))) == element_id:
                        return item
        return {}

    @staticmethod
    def _window_fingerprint(feature: ElementFeatures, start: int, end: int) -> dict[str, Any]:
        mel = feature.log_mel[:, start:end]
        mfcc = feature.mfcc[:, start:end]
        temporal_bins = []
        for indices in np.array_split(np.arange(mel.shape[1]), 4):
            if len(indices):
                temporal_bins.append(_unit_vector(np.mean(mel[:, indices], axis=1)))
            else:
                temporal_bins.append(np.zeros(mel.shape[0], dtype=np.float32))
        temporal = _unit_vector(np.concatenate(temporal_bins)) if temporal_bins else np.zeros(0, dtype=np.float32)
        return {
            "mel": _unit_vector(np.mean(mel, axis=1)),
            "temporal": temporal,
            "mfcc": _unit_vector(np.mean(mfcc[1:] if mfcc.shape[0] > 1 else mfcc, axis=1)),
            "harmonicity": float(np.median(feature.harmonicity[start:end])),
            "onset": float(np.mean(feature.onset_strength[start:end])),
            "rms": float(np.sqrt(np.mean(np.square(feature.rms[start:end])))),
        }

    def _fingerprint_similarity(self, a: dict[str, Any], b: dict[str, Any]) -> float:
        mel = max(0.0, _cosine(a["mel"], b["mel"]))
        temporal = max(0.0, _cosine(a["temporal"], b["temporal"]))
        mfcc = max(0.0, _cosine(a["mfcc"], b["mfcc"]))
        harmonic = float(np.exp(-2.0 * abs(a["harmonicity"] - b["harmonicity"])))
        onset = float(np.exp(-2.0 * abs(np.log1p(a["onset"]) - np.log1p(b["onset"]))))
        return 0.40 * mel + 0.25 * temporal + 0.20 * mfcc + 0.10 * harmonic + 0.05 * onset

    def _track_similarity(self, fingerprint: dict[str, Any], position: np.ndarray | None,
                          track: dict[str, Any], time_seconds: float, element_id: str,
                          window_seconds: float) -> float:
        audio_score = self._fingerprint_similarity(fingerprint, track["fingerprint"])
        track_position = track.get("position")
        if position is not None and track_position is not None:
            distance = float(np.linalg.norm(position - track_position))
            spatial_score = float(np.exp(-distance / 0.65))
            position_weight = min(self.position_weight, 0.10) if element_id in track["elements"] else self.position_weight
            score = (1.0 - position_weight) * audio_score + position_weight * spatial_score
        else:
            score = audio_score
        gap = time_seconds - track["last_seen"]
        if gap <= 1.5 * window_seconds and element_id in track["elements"]:
            score += 0.08
        elif gap <= 1.5 * window_seconds:
            score += 0.03
        return float(min(1.0, score))

    def infer(self, features: list[ElementFeatures], relationships: dict[str, Any],
              metadata: dict[str, Any] | None = None, window_seconds: float = 1.0) -> dict[str, Any]:
        metadata = metadata or {}
        ids = [f.element_id for f in features]
        if not features:
            return {"profiles": [], "associations": [], "metadata": metadata,
                    "candidate_scan": {"segment_count": 0, "stable_track_count": 0,
                                       "extra_track_hypotheses_over_15": 0, "max_simultaneous_tracks": 0},
                    "limitations": ["no Element features were provided"]}

        hop_seconds = float(np.median(np.diff(features[0].frame_times))) if len(features[0].frame_times) > 1 else 0.01
        frames_per_window = max(1, int(round(window_seconds / hop_seconds)))
        max_frames = max((len(f.rms) for f in features), default=0)
        tracks: list[dict[str, Any]] = []
        associations: list[dict[str, Any]] = []
        segment_count = 0
        max_simultaneous = 0

        for start in range(0, max_frames, frames_per_window):
            end = min(start + frames_per_window, max_frames)
            time_seconds = start * hop_seconds
            active_segments: list[tuple[int, dict[str, Any], np.ndarray | None,
                                        tuple[float, float]]] = []
            assigned_track_intervals: dict[int, list[tuple[float, float, np.ndarray | None]]] = {}

            for element_index, feature in enumerate(features):
                rms = feature.rms[start:min(end, len(feature.rms))]
                if rms.size == 0 or feature.log_mel.shape[1] <= start:
                    continue
                global_rms = max(float(np.sqrt(np.mean(np.square(feature.rms)))), 1e-12)
                local_rms = float(np.sqrt(np.mean(np.square(rms))))
                if local_rms <= 1e-12 or 20.0 * np.log10(local_rms / global_rms) < self.min_activity_db:
                    continue
                active_frames = np.flatnonzero(rms >= max(float(np.max(rms)) * 0.12, global_rms * 1e-4))
                if len(active_frames):
                    activity_interval = ((start + int(active_frames[0])) * hop_seconds,
                                         (start + int(active_frames[-1]) + 1) * hop_seconds)
                else:
                    activity_interval = (time_seconds, min(end, len(feature.rms)) * hop_seconds)
                local_end = min(end, feature.log_mel.shape[1], feature.mfcc.shape[1], len(feature.harmonicity), len(feature.onset_strength))
                if local_end <= start:
                    continue
                fingerprint = self._window_fingerprint(feature, start, local_end)
                hint = self._element_hints(metadata, feature.element_id)
                position = _position_at(hint, time_seconds + window_seconds * 0.5)
                active_segments.append((element_index, fingerprint, position, activity_interval))

            segment_count += len(active_segments)
            current_matches: list[tuple[int, int, float, np.ndarray | None]] = []
            for element_index, fingerprint, position, activity_interval in active_segments:
                element_id = ids[element_index]
                element_adm_id = _trusted_adm_identity(self._element_hints(metadata, element_id))
                ranked: list[tuple[float, int]] = []
                for track_index, track in enumerate(tracks):
                    track_adm_id = track.get("identity_scope_id")
                    if (element_adm_id is not None and track_adm_id is not None and
                            str(element_adm_id) != str(track_adm_id)):
                        continue
                    if time_seconds - track["last_seen"] > self.max_gap_seconds:
                        continue
                    score = self._track_similarity(fingerprint, position, track, time_seconds, element_id, window_seconds)
                    ranked.append((score, track_index))
                # Do not let simultaneous carrier activity collapse into one
                # identity. Short handoffs inside a coarse analysis window can
                # still reuse the track when their measured activity does not
                # materially overlap.
                def overlaps_distinct_spatial_track(track_index: int) -> bool:
                    for prior_start, prior_end, prior_position in assigned_track_intervals.get(track_index, []):
                        overlap = min(activity_interval[1], prior_end) - max(activity_interval[0], prior_start)
                        if overlap <= max(4.0 * hop_seconds, 0.08):
                            continue
                        # Simultaneous signals at the same location can be one
                        # source carried by multiple Elements. Different known
                        # positions are separate simultaneous source evidence.
                        if (position is not None and prior_position is not None and
                                float(np.linalg.norm(position - prior_position)) > 0.20):
                            return True
                    return False

                ranked = [item for item in ranked if not overlaps_distinct_spatial_track(item[1])]
                ranked.sort(reverse=True)

                if ranked:
                    recent_score, recent_index = ranked[0]
                    recent_track = tracks[recent_index]
                    gap = time_seconds - recent_track["last_seen"]
                    recent_same_element = element_id in recent_track["elements"] and gap <= 1.5 * window_seconds
                    if recent_same_element and recent_score < self.same_element_continuity_threshold:
                        pending = recent_track.get("pending")
                        if pending is not None and self._fingerprint_similarity(pending["fingerprint"], fingerprint) >= 0.78:
                            pending["fingerprint"] = {
                                key: _unit_vector(0.5 * pending["fingerprint"][key] + 0.5 * fingerprint[key])
                                if key in ("mel", "temporal", "mfcc") else 0.5 * pending["fingerprint"][key] + 0.5 * fingerprint[key]
                                for key in fingerprint
                            }
                            pending["items"].append({"association_index": len(associations), "score": recent_score,
                                                      "time_seconds": time_seconds, "element_id": element_id})
                        else:
                            recent_track["pending"] = {"fingerprint": fingerprint, "items": [
                                {"association_index": len(associations), "score": recent_score,
                                 "time_seconds": time_seconds, "element_id": element_id}]}
                            pending = recent_track["pending"]

                        if len(pending["items"]) < 3:
                            recent_track["last_seen"] = time_seconds
                            current_matches.append((recent_index, element_index, max(recent_score, 0.05), position))
                            assigned_track_intervals.setdefault(recent_index, []).append((*activity_interval, position))
                            continue

                        profile = InferredObjectProfile(
                            stable_object_id=f"jotr_obj_{len(tracks) + 1:04d}", confidence=0.45,
                            evidence=["distinct fingerprint persisted for 3 consecutive windows",
                                      "additional within-Element track candidate; source identity unconfirmed"],
                            candidate_element_ids=[element_id],
                            metadata_hints=self._element_hints(metadata, element_id),
                            audio_summary={
                                "median_rms": float(fingerprint["rms"]),
                                "median_harmonicity": float(fingerprint["harmonicity"]),
                                "fingerprint_mel": fingerprint["mel"].tolist(),
                                "fingerprint_mfcc": fingerprint["mfcc"].tolist(),
                                "fingerprint_version": "logmel-mfcc-v1"})
                        if position is not None:
                            profile.spatial_summary = {"position": position.tolist(), "trajectory": [
                                {"time_seconds": time_seconds + window_seconds * 0.5, "x": float(position[0]),
                                 "y": float(position[1]), "z": float(position[2])}]}
                        new_track_index = len(tracks)
                        tracks.append({"profile": profile, "fingerprint": pending["fingerprint"], "position": position,
                                       "first_seen": time_seconds - window_seconds * (len(pending["items"]) - 1),
                                       "last_seen": time_seconds, "elements": {element_id}, "owner_element": element_id,
                                       "identity_scope_id": element_adm_id,
                                       "identity_signature": pending["fingerprint"],
                                       "identity_position": None if position is None else position.copy(),
                                       "windows": ([{"time_seconds": float(item.get("time_seconds", time_seconds)),
                                                     "element_id": item.get("element_id", element_id)} for item in pending["items"]] +
                                                   [{"time_seconds": float(time_seconds), "element_id": element_id}]),
                                       "scores": [0.45] * len(pending["items"]), "pending": None})
                        for item in pending["items"][:-1]:
                            association_index = item["association_index"]
                            if association_index >= len(associations):
                                continue
                            association = associations[association_index]
                            old_rows = association["probabilities"].shape[0]
                            if old_rows <= new_track_index:
                                association["probabilities"] = np.pad(association["probabilities"], ((0, new_track_index + 1 - old_rows), (0, 0)))
                                state_rows = np.full((new_track_index + 1, len(ids)), "unknown", dtype=object)
                                state_rows[:old_rows] = association["states"]
                                association["states"] = state_rows
                            association["probabilities"][recent_index, element_index] = 0.0
                            association["states"][recent_index, element_index] = "unknown"
                            association["probabilities"][new_track_index, element_index] = 1.0
                            association["states"][new_track_index, element_index] = "candidate"
                            row_total = association["probabilities"][recent_index].sum()
                            if row_total > 0:
                                association["probabilities"][recent_index] /= row_total
                        recent_track["pending"] = None
                        current_matches.append((new_track_index, element_index, 0.45, position))
                        continue

                required_score = self.match_threshold
                if ranked:
                    best_track = tracks[ranked[0][1]]
                    has_spatial_pair = position is not None and best_track.get("position") is not None
                    gap = time_seconds - best_track["last_seen"]
                    if element_id in best_track["elements"] and gap <= 1.5 * window_seconds:
                        required_score = self.same_element_continuity_threshold
                    elif element_id not in best_track["elements"]:
                        required_score = (self.cross_element_spatial_threshold if has_spatial_pair
                                          else self.cross_element_threshold)

                if ranked and ranked[0][0] >= required_score:
                    score, track_index = ranked[0]
                    track = tracks[track_index]
                    track["fingerprint"] = {
                        key: _unit_vector(0.75 * track["fingerprint"][key] + 0.25 * fingerprint[key])
                        if key in ("mel", "temporal", "mfcc") else 0.75 * track["fingerprint"][key] + 0.25 * fingerprint[key]
                        for key in fingerprint
                    }
                    track["last_seen"] = time_seconds
                    track.setdefault("windows", []).append({"time_seconds": float(time_seconds), "element_id": element_id})
                    track["pending"] = None
                    track["elements"].add(element_id)
                    track["scores"].append(score)
                    profile = track["profile"]
                    profile.confidence = float(np.mean(track["scores"]))
                    if element_id not in profile.candidate_element_ids:
                        profile.candidate_element_ids.append(element_id)
                    if position is not None:
                        previous = track.get("position")
                        track["position"] = position if previous is None else 0.75 * previous + 0.25 * position
                        profile.spatial_summary["position"] = track["position"].tolist()
                        profile.spatial_summary.setdefault("trajectory", []).append(
                            {"time_seconds": time_seconds + window_seconds * 0.5, "x": float(position[0]),
                             "y": float(position[1]), "z": float(position[2])})
                    profile.audio_summary.update({
                        "median_rms": float(fingerprint["rms"]),
                        "median_harmonicity": float(fingerprint["harmonicity"]),
                        "fingerprint_mel": fingerprint["mel"].tolist(),
                        "fingerprint_mfcc": fingerprint["mfcc"].tolist(),
                        "fingerprint_version": "logmel-mfcc-v1"})
                    current_matches.append((track_index, element_index, score, position))
                    assigned_track_intervals.setdefault(track_index, []).append((*activity_interval, position))
                else:
                    track_number = len(tracks) + 1
                    profile = InferredObjectProfile(
                        stable_object_id=f"jotr_obj_{track_number:04d}", confidence=0.35,
                        evidence=["repeated-window audio fingerprint scan", "stable ID assigned by cross-window matching"],
                        candidate_element_ids=[element_id],
                        metadata_hints=self._element_hints(metadata, element_id),
                        audio_summary={
                            "median_rms": float(fingerprint["rms"]),
                            "median_harmonicity": float(fingerprint["harmonicity"]),
                            "fingerprint_mel": fingerprint["mel"].tolist(),
                            "fingerprint_mfcc": fingerprint["mfcc"].tolist(),
                            "fingerprint_version": "logmel-mfcc-v1"})
                    if position is not None:
                        profile.spatial_summary = {
                            "position": position.tolist(),
                            "trajectory": [{"time_seconds": time_seconds + window_seconds * 0.5,
                                            "x": float(position[0]), "y": float(position[1]), "z": float(position[2])}]}
                    track = {"profile": profile, "fingerprint": fingerprint, "position": position,
                             "first_seen": time_seconds, "last_seen": time_seconds,
                             "elements": {element_id}, "owner_element": element_id,
                             "identity_scope_id": element_adm_id,
                             "identity_signature": fingerprint,
                             "identity_position": None if position is None else position.copy(),
                             "windows": [{"time_seconds": float(time_seconds), "element_id": element_id}],
                             "scores": [0.35], "pending": None}
                    tracks.append(track)
                    current_matches.append((len(tracks) - 1, element_index, 0.35, position))
                    assigned_track_intervals.setdefault(len(tracks) - 1, []).append((*activity_interval, position))

            max_simultaneous = max(max_simultaneous, len(current_matches))
            scores = np.zeros((len(tracks), len(ids)), dtype=np.float32)
            states = np.full((len(tracks), len(ids)), "unknown", dtype=object)
            for track_index, element_index, score, position in current_matches:
                scores[track_index, element_index] = max(scores[track_index, element_index], score)
                states[track_index, element_index] = "candidate"
            row_sums = scores.sum(axis=1, keepdims=True)
            probabilities = np.divide(scores, row_sums, out=np.zeros_like(scores), where=row_sums > 0)
            for track_index in range(len(tracks)):
                active = np.flatnonzero(scores[track_index] > 0)
                if len(active) > 1:
                    vals = probabilities[track_index, active]
                    order = np.argsort(vals)[::-1]
                    if len(order) > 1 and vals[order[0]] - vals[order[1]] < self.ambiguous_band:
                        states[track_index, active[order[:2]]] = "ambiguous"
            associations.append({"start_seconds": time_seconds, "end_seconds": min(end, max_frames) * hop_seconds,
                                 "probabilities": probabilities, "states": states,
                                 "profile_ids": [track["profile"].stable_object_id for track in tracks],
                                 "active_element_ids": [ids[element_index]
                                                        for element_index, _, _, _ in active_segments],
                                 "element_ids": ids})

        for track in tracks:
            profile = track["profile"]
            profile.audio_summary["active_window_count"] = len(track["scores"])
            profile.audio_summary["first_seen_seconds"] = float(track["first_seen"])
            profile.audio_summary["last_seen_seconds"] = float(track["last_seen"])

        owned_track_indices: dict[str, list[int]] = {element_id: [] for element_id in ids}
        for track_index, track in enumerate(tracks):
            owned_track_indices.setdefault(track["owner_element"], []).append(track_index)

        profiles: list[InferredObjectProfile] = []
        owner_profile_index: dict[str, int] = {}
        primary_track_indices: set[int] = set()
        element_group_key: dict[str, str] = {}
        element_hints: dict[str, dict[str, Any]] = {}
        element_primary_track: dict[str, int] = {}
        for element_id in ids:
            hint = self._element_hints(metadata, element_id)
            element_hints[element_id] = hint
            original_adm_id = _trusted_adm_identity(hint)
            element_group_key[element_id] = f"adm:{original_adm_id}" if original_adm_id else f"element:{element_id}"
            owned = owned_track_indices.get(element_id, [])
            if owned:
                primary_index = max(owned, key=lambda index: len(tracks[index]["scores"]))
                element_primary_track[element_id] = primary_index
                primary_track_indices.add(primary_index)

        # Without a trusted ADM Ground Truth ID, join tracks only when the same
        # primary fingerprint was observed in both Elements.
        parent = {key: key for key in element_group_key.values()}
        group_members = {key: set() for key in parent}
        for element_id, key in element_group_key.items():
            group_members[key].add(element_id)

        def find(key: str) -> str:
            while parent[key] != key:
                parent[key] = parent[parent[key]]
                key = parent[key]
            return key

        def union(a: str, b: str) -> None:
            ra, rb = find(a), find(b)
            if ra != rb:
                for left_element in group_members[ra]:
                    left_hint = element_hints[left_element]
                    left_carrier_id = left_hint.get("original_adm_object_id")
                    for right_element in group_members[rb]:
                        right_hint = element_hints[right_element]
                        right_carrier_id = right_hint.get("original_adm_object_id")
                        if (left_carrier_id and right_carrier_id and left_carrier_id != right_carrier_id
                                and _carrier_trajectories_conflict(left_hint, right_hint)):
                            return
                low, high = sorted((ra, rb))
                parent[high] = low
                group_members[low].update(group_members.pop(high))

        adm_elements = {element_id for element_id, hint in element_hints.items()
                        if _trusted_adm_identity(hint)}
        for element_id, primary_index in element_primary_track.items():
            if element_id in adm_elements:
                continue
            for related_id in tracks[primary_index]["elements"]:
                if related_id in element_group_key and related_id not in adm_elements:
                    union(element_group_key[element_id], element_group_key[related_id])

        groups: dict[str, list[str]] = {}
        group_hints: dict[str, dict[str, Any]] = {}
        for element_id, key in element_group_key.items():
            group_key = find(key)
            groups.setdefault(group_key, []).append(element_id)
            group_hints.setdefault(group_key, element_hints[element_id])

        for group_key, group_elements in groups.items():
            element_primaries = [element_primary_track[element_id] for element_id in group_elements
                                 if element_id in element_primary_track]
            if not element_primaries:
                continue
            primary_index = max(element_primaries, key=lambda index: len(tracks[index]["scores"]))
            primary = tracks[primary_index]["profile"]
            hint = group_hints[group_key]
            original_adm_id = _trusted_adm_identity(hint)
            carrier_adm_id = hint.get("original_adm_object_id")
            token = hashlib.sha1(group_key.encode()).hexdigest()[:10]
            related_elements = set(group_elements)
            carrier_spatial_priors = []
            for source_element_id in group_elements:
                source_hint = element_hints[source_element_id]
                source_id = source_hint.get("original_adm_object_id")
                if source_id and source_hint.get("trajectory"):
                    carrier_spatial_priors.append({
                        "element_id": source_element_id,
                        "carrier_adm_object_id": source_id,
                        "trajectory": source_hint["trajectory"],
                    })
            if original_adm_id:
                trajectory = hint.get("trajectory")
                initial_position = _position_at(hint, 0.0)
                spatial_summary = {"position": initial_position.tolist() if initial_position is not None else None,
                                   "trajectory": trajectory if isinstance(trajectory, list) else [],
                                   "source": "embedded_adm_ground_truth"}
            elif carrier_spatial_priors:
                spatial_summary = {"position": None, "trajectory": [], "source": "unknown",
                                   "carrier_spatial_priors": carrier_spatial_priors}
            else:
                spatial_summary = primary.spatial_summary
            stable_profile = InferredObjectProfile(
                stable_object_id=f"jotr_obj_{token}",
                status=("metadata_linked" if original_adm_id else
                        "carrier_metadata_linked" if carrier_adm_id else "stable_element_anchor"),
                confidence=float(primary.confidence),
                evidence=(["JOTR identity linked through explicitly trusted ADM Ground Truth",
                          "JOTR Stable ID is distinct from the original ADM Object ID"] if original_adm_id else
                         ["Embedded ADM Object ID is retained as carrier-track provenance, not treated as recovered source identity",
                          "Embedded ADM position is retained as a spatial prior"] if carrier_adm_id else
                         ["Stable JOTR ID anchored to the input Element",
                          "fingerprint tracks are scanned separately as unconfirmed candidates"]),
                candidate_element_ids=[item for item in ids if item in related_elements],
                spatial_summary=spatial_summary,
                audio_summary=primary.audio_summary,
                metadata_hints=hint)
            profile_index = len(profiles)
            for element_id in group_elements:
                owner_profile_index[element_id] = profile_index
            profiles.append(stable_profile)

        extra_candidates: list[dict[str, Any]] = []
        extra_candidate_ids_by_track: dict[int, str] = {}
        extra_candidate_windows_by_track: dict[int, set[tuple[float, str]]] = {}
        for track_index, track in enumerate(tracks):
            if track_index in primary_track_indices or len(track["scores"]) < 3:
                continue
            profile = track["profile"]
            source_hint = self._element_hints(metadata, track["owner_element"])
            stable_id = _fingerprint_identity(track["owner_element"],
                                              track.get("identity_signature", track["fingerprint"]),
                                              track.get("identity_position"),
                                              identity_scope=track.get("identity_scope_id"))
            extra_candidate_ids_by_track[track_index] = stable_id
            observed_windows = sorted({(round(float(item["time_seconds"]), 6), str(item["element_id"]))
                                       for item in track.get("windows", [])
                                       if isinstance(item, dict) and "time_seconds" in item and "element_id" in item})
            extra_candidate_windows_by_track[track_index] = set(observed_windows)
            owner_times = sorted({time_value for time_value, element_value in observed_windows
                                  if element_value == track["owner_element"]})
            extra_candidates.append({
                "candidate_id": stable_id,
                "stable_object_id": stable_id,
                "identity_basis": (["audio_fingerprint", "source_adm_scope"]
                                   if track.get("identity_scope_id") else ["audio_fingerprint"]),
                "status": "ambiguous_candidate",
                "source_element_id": track["owner_element"],
                "source_original_adm_object_id": (source_hint.get("original_adm_object_id")
                                                    if source_hint.get("identity_is_ground_truth") is not False else None),
                "source_carrier_adm_object_id": source_hint.get("original_adm_object_id"),
                "source_object_name": source_hint.get("object_name"),
                "candidate_element_ids": [element_id for element_id in ids if element_id in track["elements"]],
                "confidence": float(profile.confidence),
                "active_window_count": len(observed_windows),
                "active_element_windows": [{"element_id": element_value, "time_seconds": time_value}
                                           for time_value, element_value in observed_windows],
                "start_seconds": float(track["first_seen"]),
                "end_seconds": float(track["last_seen"] + window_seconds),
                "active_windows": [{"start_seconds": value, "end_seconds": value + window_seconds}
                                   for value in owner_times],
                "spatial_summary": {},
                "spatial_coordinate_source": "unknown",
                "source_element_spatial_hint": profile.spatial_summary,
                "source_spatial_hint_source": ("embedded_adm_ground_truth_automation"
                                               if _trusted_adm_identity(source_hint) and source_hint.get("trajectory")
                                               else "embedded_adm_carrier_spatial_prior"
                                               if source_hint.get("original_adm_object_id") and source_hint.get("trajectory")
                                               else "metadata_position_hint" if profile.spatial_summary else "unknown"),
                "audio_summary": profile.audio_summary,
                "evidence": profile.evidence + ["candidate retained after at least 3 supported windows"],
            })

        stable_profile_ids = [profile.stable_object_id for profile in profiles]
        candidate_profile_ids = list(dict.fromkeys(extra_candidate_ids_by_track.values()))
        candidate_profile_index = {stable_id: len(profiles) + index
                                   for index, stable_id in enumerate(candidate_profile_ids)}
        association_profile_ids = stable_profile_ids + candidate_profile_ids
        stable_associations = []
        for association in associations:
            raw_scores = association["probabilities"]
            raw_states = association["states"]
            scores = np.zeros((len(association_profile_ids), len(ids)), dtype=np.float32)
            states = np.full((len(association_profile_ids), len(ids)), "unknown", dtype=object)
            # The ADM/Element mapping is the primary stable identity. Keep that
            # identity active for the whole audible Element even when a changed
            # fingerprint is being held as a separate, unconfirmed hypothesis.
            for element_id in association.get("active_element_ids", []):
                owner_index = owner_profile_index.get(element_id)
                if owner_index is None or element_id not in ids:
                    continue
                element_index = ids.index(element_id)
                scores[owner_index, element_index] = 1.0
                states[owner_index, element_index] = (
                    "metadata_linked" if profiles[owner_index].status in
                    {"metadata_linked", "carrier_metadata_linked"} else "element_anchor")
            for track_index, track in enumerate(tracks):
                if track_index >= raw_scores.shape[0]:
                    continue
                candidate_id = extra_candidate_ids_by_track.get(track_index)
                if candidate_id is None:
                    continue
                profile_index = candidate_profile_index[candidate_id]
                observed = extra_candidate_windows_by_track.get(track_index, set())
                for element_index in range(len(ids)):
                    window_key = (round(float(association["start_seconds"]), 6), ids[element_index])
                    if window_key not in observed:
                        continue
                    score = float(raw_scores[track_index, element_index])
                    if score > scores[profile_index, element_index]:
                        scores[profile_index, element_index] = score
                        states[profile_index, element_index] = raw_states[track_index, element_index]
            row_sums = scores.sum(axis=1, keepdims=True)
            probabilities = np.divide(scores, row_sums, out=np.zeros_like(scores), where=row_sums > 0)
            stable_associations.append({"start_seconds": association["start_seconds"],
                                        "end_seconds": association["end_seconds"],
                                        "probabilities": probabilities, "states": states,
                                        "profile_ids": association_profile_ids, "element_ids": ids})

        return {
            "profiles": profiles,
            "associations": stable_associations,
            "extra_object_candidates": extra_candidates,
            "metadata": metadata,
            "candidate_scan": {
                "method": "1-second fingerprints tracked over time; primary IDs follow ADM/Element anchors, while extra candidate IDs are audio-fingerprint-derived and independent of Element/XYZ; conflicting source ADM IDs prevent merges",
                "segment_count": segment_count,
                "stable_object_id_count": len(profiles),
                "association_identity_count": len(association_profile_ids),
                "fingerprint_track_count": len(tracks),
                "extra_track_candidate_count": len(extra_candidates),
                "extra_track_candidate_count": len(extra_candidates),
                "minimum_candidate_support_windows": 3,
                "max_simultaneous_tracked_segments": max_simultaneous,
                "spatial_hints_available": any(bool(profile.spatial_summary) for profile in profiles),
                "source_count_is_confirmed": False,
            },
            "limitations": [
                "JOTR Stable IDs are distinct from original ADM Object IDs; known source ADM mappings constrain, but do not define, inferred candidate IDs",
                "extra fingerprint candidates are not confirmed additional Objects and must be reviewed",
                "simultaneous sources mixed inside one Element are not independently separated by this scanner",
                "inferred candidate XYZ/Size/Gain remain unknown; source Element coordinates are retained only as spatial hints",
                "spatial matching is only used when coordinate metadata is available",
                "without XYZ metadata, cross-Element identity matches require a stricter fingerprint threshold",
            ],
        }
