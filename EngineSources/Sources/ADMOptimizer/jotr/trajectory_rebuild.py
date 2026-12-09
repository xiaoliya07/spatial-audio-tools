"""Rebuild recurrent spatial trajectories using independent audio corroboration."""
import json
from pathlib import Path

import numpy as np
import soundfile as sf

from .adm_rebuild import rebuild_adm_with_merged_replace
from .dwell_identity import (
    attach_chroma_fingerprints, dwell_fingerprints, fit_latent_tracks,
    programme_common_mode, segment_dwells, split_within_dwell,
)
from .io import read_embedded_adm


def select_trajectory_objects(tracks, audio, rate, *, budget=93, radius=0.20):
    """Fit spatial modes first, then retain recurring, mutually compatible visits."""
    common_mode = programme_common_mode(audio, rate)
    candidates = []
    per_carrier = []
    for index, track in enumerate(tracks):
        signal = audio[:, index]
        element = f"element_{index + 1:02d}"
        segments = segment_dwells(track["trajectory"], end_seconds=len(signal) / rate)
        for visit, segment in enumerate(segments):
            segment["visit"] = visit
        modes = fit_latent_tracks(segments, position_tolerance=radius, require_audio=False)
        per_carrier.append({"element_id": element, "spatial_modes": len(modes),
                            "spatial_dwells": len(segments)})
        for mode in modes:
            visits = [s for s in mode["segments"]
                      if s["duration_seconds"] >= 0.35 and s["position_spread"] <= 2 * radius
                      and np.linalg.norm(np.asarray(s["position"]) - mode["position"]) <= radius]
            if len(visits) < 2:
                continue
            pieces = split_within_dwell(signal, rate, visits, window_seconds=1.0, change_db=8.0)
            pieces = [s for s in pieces if s["end_seconds"] - s["start_seconds"] >= 0.35]
            dwell_fingerprints(signal, rate, pieces, common_mode=common_mode)
            attach_chroma_fingerprints(signal, rate, pieces)
            evidence = [s for s in pieces if s["audio_fingerprint"] is not None
                        and s["audio_coherence"] >= 0.80]
            if len(evidence) < 2:
                continue
            mel = np.stack([s["audio_fingerprint"] for s in evidence])
            cosine = mel @ mel.T
            chroma = np.stack([s["chroma_fingerprint"] if s["chroma_fingerprint"] is not None
                               else np.zeros(12) for s in evidence])
            compatible = (cosine >= .98) | ((cosine >= .90) & (chroma @ chroma.T >= .80))
            np.fill_diagonal(compatible, False)
            # Search from every seed. Require every pair to agree, which
            # prevents A–B and B–C links from silently turning into A–C.
            winner = None
            for seed in range(len(evidence)):
                members = [seed]
                for other in np.argsort(-cosine[seed], kind="stable"):
                    if compatible[other, members].all():
                        members.append(int(other))
                matched = [evidence[i] for i in members]
                visit_count = len({s["visit"] for s in matched})
                if visit_count < 2:
                    continue
                seconds = sum(s["end_seconds"] - s["start_seconds"] for s in matched)
                minimum = float(min(cosine[a, b] for i, a in enumerate(members) for b in members[i+1:]))
                score = (seconds, visit_count, minimum)
                if winner is None or score > winner[0]:
                    winner = score, sorted(matched, key=lambda s: s["start_seconds"])
            if winner is None:
                continue
            score, matched = winner
            spans = [[s["start_seconds"], s["end_seconds"]] for s in matched]
            candidates.append({
                "stable_object_id": f"jotr_{element}_mode_{mode['track_index'] + 1:03d}",
                "source_element_ids": [element], "span_elements": [element] * len(spans),
                "spans": spans, "span_count": len(spans), "spatial_anchor": mode["position"].tolist(),
                "_span_positions": [[span, s["position"]] for span, s in zip(spans, matched)],
                "active_duration_seconds": score[0], "confirmed_visits": score[1],
                "minimum_mel_similarity": score[2],
            })
    selected = []
    suppressed = []
    for candidate in sorted(candidates, key=lambda c: (
            -c["active_duration_seconds"], -c["confirmed_visits"], c["stable_object_id"])):
        collision = next((current for current in selected
                          if np.linalg.norm(np.asarray(current["spatial_anchor"]) -
                                            candidate["spatial_anchor"]) <= radius), None)
        if collision is not None:
            suppressed.append({"id": candidate["stable_object_id"],
                               "retained_id": collision["stable_object_id"]})
        elif len(selected) < budget:
            selected.append(candidate)
    return selected, {"per_carrier": per_carrier, "qualified_candidates": len(candidates),
                      "spatial_conflicts_kept_in_residual": suppressed, "radius": radius}


def rebuild_trajectory_objects(source, directory, *, object_limit=108):
    source, directory = Path(source), Path(directory)
    metadata = read_embedded_adm(source)
    tracks = metadata.get("element_tracks", [])
    if len(tracks) != 15 or len({t["track_index"] for t in tracks}) != 15:
        raise ValueError("Trajectory reconstruction requires 15 discrete decoded Element tracks")
    if object_limit <= len(tracks):
        raise ValueError("Object limit must leave room for candidates and 15 residuals")
    info = sf.info(source)
    if info.subtype not in ("PCM_16", "PCM_24", "PCM_32"):
        raise ValueError("Trajectory reconstruction requires integer PCM")
    columns = [t["track_index"] - 1 for t in tracks]
    audio = sf.read(source, dtype="float32", always_2d=True)[0][:, columns].copy()
    groups, evidence = select_trajectory_objects(tracks, audio, info.samplerate,
                                                budget=object_limit - len(tracks))
    del audio
    if not groups:
        raise ValueError("No recurrent trajectory passed both evidence gates")
    directory.mkdir(parents=True, exist_ok=False)
    stem_dir = directory / "stems"
    stem_dir.mkdir()
    with sf.SoundFile(source) as pcm:
        for group in groups:
            element = group["source_element_ids"][0]
            column = columns[int(element.rsplit("_", 1)[-1]) - 1]
            samples = np.zeros(info.frames, dtype=np.int32)
            for start, end in group["spans"]:
                lo, hi = (round(t * info.samplerate) for t in (start, end))
                pcm.seek(lo)
                samples[lo:hi] = pcm.read(hi - lo, dtype="int32", always_2d=True)[:, column]
            path = stem_dir / f"{group['stable_object_id']}.wav"
            sf.write(path, samples, info.samplerate, subtype=info.subtype)
            group["audio_path"] = str(path.resolve())
    manifest = directory / "trajectory-stems.json"
    manifest.write_text(json.dumps({"sample_rate": info.samplerate,
                                   "frame_count": info.frames, "stems": groups,
                                   "evidence": evidence}, indent=2), encoding="utf-8")
    return rebuild_adm_with_merged_replace(source, manifest, directory / "轨迹与指纹重建.adm.wav")
