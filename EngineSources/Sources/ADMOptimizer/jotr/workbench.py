"""Machine-readable entry points for the macOS recovery workspace."""
import argparse
import json
from pathlib import Path
import sys

import numpy as np
import soundfile as sf

from .io import read_embedded_adm
from .adm_organize import MINIMUM_SHORT_OCCURRENCES, organize_static_objects
from .object_recovery import COMPACT_OBJECT_LIMIT, read_controls, recover_objects


def inspect(source, metadata=None):
    info = sf.info(source)
    adm = read_embedded_adm(source)
    controls = read_controls(source, metadata, info.frames, info.samplerate)
    elements = adm.get("element_tracks", [])
    has_adm = bool(elements)
    count = len(elements) if has_adm else info.channels
    reasons = []
    if info.subtype not in ("PCM_16", "PCM_24", "PCM_32"):
        reasons.append("请选择 16、24 或 32 bit 整数 PCM。")
    if has_adm and len({t["track_index"] for t in elements}) != count:
        reasons.append("多个 Element 引用了同一个 PCM 声道。")
    if not has_adm and not isinstance(controls.get("elements"), list):
        reasons.append("普通 PCM 需要包含逐样本位置的 JSON 旁车。")
    elif not has_adm and len(controls["elements"]) != count:
        reasons.append("JSON 中的位置轨数必须与 PCM 声道数一致。")
    return {"elements": count, "beds": len(adm.get("bed_tracks", [])),
            "channels": info.channels, "rate": info.samplerate, "frames": info.frames,
            "bits": int(info.subtype.split("_")[1]) if info.subtype in ("PCM_16", "PCM_24", "PCM_32") else None,
            "hasADM": has_adm, "blockers": reasons}


def continuous_intervals(intervals):
    """Combine touching or overlapping frame intervals without filling gaps."""
    merged = []
    for start, end in sorted(intervals):
        if merged and start <= merged[-1][1]:
            merged[-1][1] = max(merged[-1][1], end)
        else:
            merged.append([start, end])
    return merged


def review(folder):
    def take(name):
        return json.loads((folder / name).read_text())
    manifest = take("trajectory-stems.json")
    provenance = take("重建.adm.wav.jotr.json")
    validation = take("ADM结构校验.json")
    audio = folder / "重建.adm.wav"
    tracks = {t["original_adm_object_id"]: t for t in read_embedded_adm(audio)["element_tracks"]}
    groups = {g["stable_object_id"]: g for g in manifest["stems"]}
    preserved = set(manifest.get("preserved_elements", ()))
    objects = []
    rate = manifest["sample_rate"]
    residual_activity = manifest.get("residual_activity_frames", {})
    for row in provenance["objects"] + provenance["residuals"]:
        track = tracks[row["output_adm_object_id"]]
        group = groups.get(row.get("stable_object_id"))
        original = not group and row["source_element_id"] in preserved
        stem = folder / "stems" / f"{row.get('stable_object_id')}.wav" if group else None
        associations = [(s["start_frame"], s["end_frame"], s["element"])
                        for s in group["associations"]] if group else []
        intervals = ([(start, end) for start, end, _ in associations] if group
                     else residual_activity.get(row["source_element_id"], []))
        if original:
            stem = folder / "stems" / f"{row['source_element_id']}.wav"
            associations = [(start, end, row["source_element_id"]) for start, end in intervals]
        trajectory = []
        for point in track["trajectory"]:
            xyz = [point[k] for k in "xyz"]
            if not trajectory or xyz != trajectory[-1][1:]:
                trajectory.append([point["time_seconds"], *xyz])
        objects.append({
            "id": row.get("stable_object_id", track["original_adm_object_id"]),
            "admID": track["original_adm_object_id"], "channel": track["track_index"],
            "kind": group["object_kind"] if group else "static" if original else "residual",
            "carriers": group["source_element_ids"] if group else [row["source_element_id"]],
            "confidence": group.get("identity_confidence") if group else "adm_declared" if original else None,
            "evidence": group.get("identity_source") if group else None,
            "spanTimes": [[start / rate, end / rate] for start, end, _ in associations],
            "spanCarriers": [element for _, _, element in associations],
            "playbackTimes": [[start / rate, end / rate] for start, end in continuous_intervals(intervals)],
            "held": row.get("held_position_intervals", []),
            "unknown": row.get("unknown_position_intervals", []),
            "path": trajectory, "stem": str(stem) if stem and stem.is_file() else None,
        })
    recovery_report = manifest.get("recovery", {})
    merged = recovery_report.get("static_tracks_merged")
    return {
        "source": manifest.get("source"), "folder": str(folder), "audio": str(audio),
        "frames": manifest["frame_count"], "rate": manifest["sample_rate"], "objects": objects,
        "channels": validation["channels"], "beds": validation["bed_track_count"],
        "bits": validation["bit_depth"], "container": validation["container"],
        "errors": validation["errors"], "valid": validation["valid"],
        "clipped": provenance["residual_clipping_sample_count"],
        "exportMode": manifest.get("export_mode", "detailed"),
        "objectLimit": manifest.get("object_limit"),
        "mergedStaticTracks": (None if merged is None else
                               merged + recovery_report.get("coincident_bed_pcm_objects_merged", 0)
                               + recovery_report.get("clustered_bed_objects_merged", 0)
                               + recovery_report.get("disjoint_bed_edge_objects_merged", 0)
                               + recovery_report.get("coincident_off_bed_objects_merged", 0)),
        "nearbyStaticSpans": manifest.get("recovery", {}).get("static_spans_locked_to_nearby_anchor"),
        "bridgedStaticGaps": manifest.get("recovery", {}).get("static_gaps_bridged"),
    }


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("action", choices=("inspect", "recover", "review", "compare", "organize"))
    parser.add_argument("path", type=Path)
    parser.add_argument("--metadata", type=Path)
    parser.add_argument("--output", type=Path)
    parser.add_argument("--master", type=Path)
    parser.add_argument("--tolerance", type=float, default=0.04)
    parser.add_argument("--minimum-occurrences", type=int, default=MINIMUM_SHORT_OCCURRENCES,
                        help="短片段位置在全曲至少重复多少次才创建汇总 Object")
    parser.add_argument("--short-fragment-seconds", type=float, default=1.0,
                        help="按重复次数归类的单段最大时长")
    parser.add_argument("--export-mode", choices=("detailed", "integrated", "compact"), default="detailed")
    args = parser.parse_args()
    if args.action == "inspect":
        result = inspect(args.path, args.metadata)
    elif args.action == "organize":
        if args.output is None:
            parser.error("--output is required for ADM organization")
        result = organize_static_objects(
            args.path, args.output, tolerance=args.tolerance,
            minimum_occurrences=args.minimum_occurrences,
            short_fragment_seconds=args.short_fragment_seconds,
            progress=lambda stage: print(f"JOTR_STAGE {stage}", file=sys.stderr, flush=True))
    elif args.action == "review":
        result = review(args.path)
    elif args.action == "recover":
        if args.output is None:
            parser.error("--output is required for recovery")
        recover_objects(args.path, args.output, metadata=args.metadata,
                        object_limit=COMPACT_OBJECT_LIMIT if args.export_mode == "compact" else None,
                        integrated=args.export_mode != "detailed",
                        progress=lambda stage: print(f"JOTR_STAGE {stage}", file=sys.stderr, flush=True))
        result = review(args.output)
    else:
        if args.master is None or args.output is None:
            parser.error("--master and --output are required for comparison")
        from .reference_review import compare_reference
        report = compare_reference(args.path, args.master, args.output / "trajectory-stems.json")
        (args.output / "母版对照.json").write_text(json.dumps(report, indent=2))
        result = {key: report[key] for key in ("delay_frames", "strong_windows", "strong_master_coverage_by_kind")}
        result["master_objects"] = len(report["master_tracks"])
    def json_default(value):
        # Reports contain NumPy scalar counters from PCM scans.
        if isinstance(value, np.generic):
            return value.item()
        if isinstance(value, np.ndarray):
            return value.tolist()
        raise TypeError(f"Object of type {type(value).__name__} is not JSON serializable")

    print(json.dumps(result, ensure_ascii=False, allow_nan=False, default=json_default))


if __name__ == "__main__":
    main()
