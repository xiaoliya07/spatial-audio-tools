"""Measure decoded-only recovery against a separately supplied ADM master."""
import argparse
from bisect import bisect_right
from collections import Counter
import json
from pathlib import Path

import numpy as np
from scipy.signal import correlate
import soundfile as sf

from jotr.io import read_embedded_adm
from jotr.object_recovery import subtract


def residual_associations(associations, elements, frames):
    """Map residual PCM back to the unassigned intervals of each Element."""
    owned = {}
    for span in associations:
        owned.setdefault(span["element"], []).append((span["start_frame"], span["end_frame"]))
    return [
        {"element": element, "object": element, "kind": "residual", "anchor": None,
         "start_frame": start, "end_frame": end}
        for i in range(elements)
        for element in (f"element_{i + 1:02d}",)
        for start, end in subtract(0, frames, sorted(owned.get(element, ())))
    ]


def _lag_scores(signal, reference):
    signal = signal.astype(np.float64)
    reference = reference.astype(np.float64)
    reference -= reference.mean()
    n = len(reference)
    power = np.r_[0., np.cumsum(signal * signal)]
    sums = np.r_[0., np.cumsum(signal)]
    variance = power[n:] - power[:-n] - (sums[n:] - sums[:-n]) ** 2 / n
    denominator = np.sqrt(np.maximum(variance, 1e-16)) * max(np.linalg.norm(reference), 1e-8)
    return np.abs(correlate(signal, reference, mode="valid", method="fft")) / denominator


def measured_delay(decoded, master, bed_pairs):
    votes = Counter()
    radius = 8192
    for fraction in (.1, .3, .5, .7, .9):
        start = round(fraction * min(decoded.frames, master.frames))
        decoded.seek(start - radius)
        master.seek(start)
        a = decoded.read(24576 + 2 * radius, dtype="float32", always_2d=True)
        b = master.read(24576, dtype="float32", always_2d=True)
        for i, j in bed_pairs:
            scores = _lag_scores(a[:, i], b[:, j])
            pick = int(scores.argmax())
            if scores[pick] >= .65:
                votes[pick - radius] += 1
    delays = np.repeat(list(votes), list(votes.values()))
    if len(delays) < 3:
        raise ValueError(f"No repeatable programme alignment: {votes}")
    median = int(np.median(delays))
    inliers = delays[np.abs(delays - median) <= 64]
    if len(inliers) < 3 or len(inliers) * 2 <= len(delays):
        raise ValueError(f"No consistent alignment window: {votes}")
    return int(np.median(inliers)), votes


def measured_object_delay(decoded, master, source_columns, master_columns):
    """Align an Object-only master using repeatable PCM matches across the programme."""
    radius, width = 8192, 16384
    last = min(master.frames - width, decoded.frames - width - radius)
    votes = Counter()
    if last >= radius:
        for start in np.unique(np.linspace(radius, last, 9, dtype=int)):
            decoded.seek(int(start) - radius)
            master.seek(int(start))
            source = decoded.read(width + 2 * radius, dtype="float32", always_2d=True)[:, source_columns]
            reference = master.read(width, dtype="float32", always_2d=True)[:, master_columns]
            audible = reference[:, np.std(reference, axis=0) > 1e-5]
            window_votes = Counter()
            for carrier in source.T:
                if np.std(carrier) <= 1e-5:
                    continue
                for target in audible.T:
                    scores = _lag_scores(carrier, target)
                    peak = int(scores.argmax())
                    if scores[peak] >= .70:
                        window_votes[peak - radius] += 1
            if window_votes:
                lag, _ = window_votes.most_common(1)[0]
                votes[lag] += 1
    if votes:
        lag, count = votes.most_common(1)[0]
        if count >= 3 and count * 2 > votes.total():
            return lag, votes
    raise ValueError(f"No repeatable Object PCM alignment: {votes}")


def refine_delay(decoded, master, source_columns, master_columns, delay):
    """Refine bed alignment using a common integer lag across matched Objects."""
    radius = 64
    width = max(1, decoded.samplerate // 2)
    total = min(decoded.frames - delay - radius, master.frames)
    start = max(0, radius - delay)
    votes = Counter()
    for centre in np.linspace(start, total - width, 32, dtype=int):
        if centre < start:
            continue
        decoded.seek(int(centre) + delay - radius)
        master.seek(int(centre))
        a = decoded.read(width + 2 * radius, dtype="float32", always_2d=True)[:, source_columns]
        b = master.read(width, dtype="float32", always_2d=True)[:, master_columns]
        if len(a) != width + 2 * radius or len(b) != width:
            continue
        x = a[radius:-radius].copy()
        x -= x.mean(axis=0)
        b -= b.mean(axis=0)
        norms = np.linalg.norm(x, axis=0)[:, None] * np.linalg.norm(b, axis=0)
        candidates = np.abs(x.T @ b) / np.maximum(norms, 1e-8)
        locations = set()
        for i, row in enumerate(candidates):
            j = int(row.argmax())
            if row[j] < .25:
                continue
            scores = _lag_scores(a[:, i], b[:, j])
            index = int(scores.argmax())
            if scores[index] >= .7:
                locations.add(index + delay - radius)
        votes.update(locations)
    if votes:
        ranked = votes.most_common(2)
        best, count = ranked[0]
        if count >= 4 and (len(ranked) == 1 or count >= 2 * ranked[1][1]):
            return best, votes
    return delay, votes


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("decoded", type=Path)
    parser.add_argument("master", type=Path)
    parser.add_argument("manifest", type=Path)
    parser.add_argument("report", type=Path)
    args = parser.parse_args()
    report = compare_reference(args.decoded, args.master, args.manifest)
    args.report.write_text(json.dumps(report, indent=2))
    print({key: report[key] for key in ("delay_frames", "strong_windows", "strong_window_kind_pairs",
                                        "strong_master_coverage_by_kind")}, flush=True)


def compare_reference(decoded_path, master_path, manifest_path):
    decoded_meta, master_meta = map(read_embedded_adm, (decoded_path, master_path))
    source_tracks, refs = decoded_meta["element_tracks"], master_meta["element_tracks"]
    if not source_tracks or not refs:
        raise ValueError("母版复核需要解码输入与母版都包含 ADM Objects 映射")
    source_columns = [t["track_index"] - 1 for t in source_tracks]
    master_columns = [t["track_index"] - 1 for t in refs]
    source_beds = {t["audio_channel_format_name"]: t["track_index"] - 1
                   for t in decoded_meta["bed_tracks"] if t.get("audio_channel_format_name")}
    bed_pairs = [(source_beds[t["audio_channel_format_name"]], t["track_index"] - 1)
                 for t in master_meta["bed_tracks"] if t.get("audio_channel_format_name") in source_beds]
    manifest = json.loads(manifest_path.read_text())
    groups = manifest["stems"]
    master_times = [[p["time_seconds"] for p in t["trajectory"]] for t in refs]
    decoded_times = [[p["time_seconds"] for p in t["trajectory"]] for t in source_tracks]
    associations = [{**span, "object": group["stable_object_id"], "kind": group["object_kind"],
                     "anchor": group["spatial_anchor"]}
                    for group in groups for span in group["associations"]]
    rows = []
    residual_rows = []
    spatial_disambiguations = []
    with sf.SoundFile(decoded_path) as decoded, sf.SoundFile(master_path) as master:
        rate = decoded.samplerate
        if master.samplerate != rate:
            raise ValueError("Reference must have the same sample rate")
        try:
            alignment_seed, votes = measured_delay(decoded, master, bed_pairs)
        except ValueError:
            alignment_seed, votes = measured_object_delay(decoded, master, source_columns, master_columns)
            delay, object_votes = alignment_seed, votes
            bed_delay = None
        else:
            bed_delay = alignment_seed
            delay, object_votes = refine_delay(decoded, master, source_columns, master_columns, alignment_seed)
        total = min(decoded.frames, master.frames + delay)
        residual = residual_associations(associations, len(source_tracks), decoded.frames)
        timeline = sorted(associations + residual, key=lambda span: span["start_frame"])
        active = []
        next_span = 0
        ref_energy = np.zeros(len(refs))
        width = rate // 4
        for start in range(max(delay, 0), total, width):
            decoded.seek(start)
            master.seek(start - delay)
            length = min(width, total - start)
            a = decoded.read(length, dtype="float32", always_2d=True)[:, source_columns]
            b = master.read(length, dtype="float32", always_2d=True)[:, master_columns]
            ref_energy += np.einsum("ij,ij->j", b, b)
            end = start + length
            active = [span for span in active if span["end_frame"] > start]
            while next_span < len(timeline) and timeline[next_span]["start_frame"] < end:
                span = timeline[next_span]
                if span["end_frame"] > start:
                    active.append(span)
                next_span += 1
            for span in active:
                lo, hi = max(start, span["start_frame"]), min(end, span["end_frame"])
                if hi - lo < rate // 10:
                    continue
                carrier = int(span["element"].split("_")[-1]) - 1
                x = a[lo-start:hi-start, carrier].copy()
                y = b[lo-start:hi-start].copy(order="C")
                x -= x.mean()
                y -= y.mean(axis=0)
                power = float(x @ x)
                if power < 1e-6:
                    continue
                denominator = np.sqrt(power * np.einsum("ij,ij->j", y, y))
                corr = np.abs(y.T @ x) / np.maximum(denominator, 1e-12)
                order = np.argsort(corr)[::-1]
                best = order[0]
                second_score = float(corr[order[1]]) if len(order) > 1 else 0.
                centre = (lo + hi) / 2
                master_point = bisect_right(master_times[best], (centre - delay) / rate) - 1
                decoded_point = bisect_right(decoded_times[carrier], centre / rate) - 1
                position = (span["anchor"] if span["kind"] == "static" else
                            [source_tracks[carrier]["trajectory"][decoded_point][k] for k in "xyz"]
                            if decoded_point >= 0 else None)
                master_position = ([refs[best]["trajectory"][master_point][k] for k in "xyz"]
                                   if master_point >= 0 else None)
                matches = residual_rows if span["kind"] == "residual" else rows
                matches.append({"object": span["object"], "kind": span["kind"],
                             "start_frame": lo, "end_frame": hi, "master_track": int(best),
                             "correlation": float(corr[best]), "runner_up": second_score,
                             "xyz_distance": float(np.linalg.norm(np.subtract(position, master_position)))
                             if position is not None and master_position is not None else None})
                if (span["kind"] != "dynamic" or position is None
                        or corr[best] - second_score >= .1 or second_score < .75):
                    continue
                # Record spatial corroboration separately from audio-only
                # coverage. Require every plausible audio alternative to have
                # observed coordinates so an unknown rival cannot be ruled out.
                rivals = []
                for index in order[corr[order] >= max(.75, corr[best] - .10)]:
                    point_index = bisect_right(master_times[index], (centre - delay) / rate) - 1
                    if point_index < 0:
                        rivals = []
                        break
                    xyz = [refs[index]["trajectory"][point_index][key] for key in "xyz"]
                    rivals.append((float(np.linalg.norm(np.subtract(position, xyz))), int(index)))
                rivals.sort()
                if len(rivals) >= 2 and rivals[0][0] <= .05 and rivals[1][0] >= .50:
                    distance, index = rivals[0]
                    spatial_disambiguations.append({
                        "object": span["object"], "start_frame": lo, "end_frame": hi,
                        "master_track": index, "correlation": float(corr[index]),
                        "xyz_distance": distance, "nearest_rival_xyz_distance": rivals[1][0],
                    })
    master_tracks = []
    for track, energy in zip(refs, ref_energy, strict=True):
        positions = {tuple(p[k] for k in "xyz") for p in track["trajectory"]}
        master_tracks.append({"id": track["original_adm_object_id"], "name": track["object_name"],
                              "kind": "dynamic" if len(positions) > 1 else "static" if positions else "unknown",
                              "anchor": next(iter(positions)) if len(positions) == 1 else None,
                              "pcm_energy": float(energy)})
    strong = [r for r in rows if r["correlation"] >= .7 and r["correlation"] - r["runner_up"] >= .1]
    strong_residual = [r for r in residual_rows
                       if r["correlation"] >= .7 and r["correlation"] - r["runner_up"] >= .1]
    independent_dynamic = {r["master_track"] for r in strong if r["kind"] == "dynamic"}
    dynamic_only_in_residual = sorted(
        {r["master_track"] for r in strong_residual
         if master_tracks[r["master_track"]]["kind"] == "dynamic"} - independent_dynamic)
    by_object = {}
    for row in strong:
        by_object.setdefault(row["object"], []).append(row)
    links = []
    for group in groups:
        windows = by_object.get(group["stable_object_id"], [])
        for link in group.get("motion_links", []):
            lo, hi = link["from_frame"], link["to_frame"]
            left = next((s for s in group["associations"] if s["end_frame"] == lo), None)
            right = next((s for s in group["associations"] if s["start_frame"] == hi), None)
            if left is None or right is None:
                continue
            def master_votes(span):
                return Counter(master_tracks[r["master_track"]]["id"] for r in windows
                               if span["start_frame"] <= r["start_frame"] < span["end_frame"])
            links.append({**link, "object": group["stable_object_id"],
                          "left_master_votes": master_votes(left), "right_master_votes": master_votes(right)})
    report = {"delay_frames": delay, "bed_delay_frames": bed_delay, "alignment_votes": votes,
              "object_alignment_votes": object_votes,
              "master_tracks": master_tracks, "windows": rows,
              "spatially_disambiguated_dynamic_windows": spatial_disambiguations,
              "strong_residual_windows": strong_residual,
              "dynamic_without_independent_match_but_detected_in_residual": [
                  master_tracks[i]["id"] for i in dynamic_only_in_residual],
              "strong_windows": len(strong),
              "strong_window_kind_pairs": Counter(
                  r["kind"] + "→" + master_tracks[r["master_track"]]["kind"] for r in strong),
              "motion_link_checks": links,
              "strong_master_coverage_by_kind": Counter(master_tracks[i]["kind"]
                                                       for i in {r["master_track"] for r in strong})}
    return report


if __name__ == "__main__":
    main()
