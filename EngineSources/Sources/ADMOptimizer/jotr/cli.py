from __future__ import annotations

import argparse
import json
from pathlib import Path

from .features import extract_features, element_relationship_matrix
from .adm_rebuild import (rebuild_adm_with_candidates, rebuild_adm_with_merged_objects,
                          rebuild_adm_with_merged_replace, rebuild_adm_with_sore_stems)
from .io import export_adm_objects, load_elements, load_metadata, read_embedded_adm, validate_sync
from .models import jsonable
from .opke import OPKE
from .sore import export_spectral_candidate_stems, scan_spectral_source_hypotheses
from .spatial_demux import discover_spatial_switch_hypotheses
from .dwell_identity import discover_dwell_identities
from .evaluation import (check_adm_strict_render, evaluate_adm_ground_truth,
                         evaluate_candidate_stems, evaluate_dwell_identity_clips,
                         evaluate_linear_mixture_validity)


def analyze(audio: str, metadata: str | None, output: str, expected_elements: int = 15,
            channel_start: int | None = None, max_source_factors: int = 4) -> None:
    meta = read_embedded_adm(audio)
    sidecar_path = Path(metadata) if metadata else Path(audio).with_name(Path(audio).stem + ".oamd-controls.json")
    sidecar = load_metadata(sidecar_path) if sidecar_path.is_file() else {}
    if sidecar:
        meta["oamd_controls"] = sidecar
        meta["oamd_controls_path"] = str(sidecar_path)
    audio_set = load_elements(audio, expected_elements=expected_elements, channel_start=channel_start, metadata=meta)
    features = extract_features(audio_set)
    relationships = element_relationship_matrix(features, audio_set.audio)
    inference = OPKE().infer(features, relationships, meta)
    spectral_source_scan = scan_spectral_source_hypotheses(
        features, meta, max_components=max_source_factors,
        include_single_window_unknowns=True)
    spatial_switch_scan = discover_spatial_switch_hypotheses(meta, features)
    dwell_identity_scan = discover_dwell_identities(
        [meta.get("elements", {}).get(element_id, {}) | {"element_id": element_id}
         for element_id in audio_set.element_ids],
        audio_set.audio, audio_set.sample_rate)
    out = Path(output)
    out.mkdir(parents=True, exist_ok=True)
    spectral_stems = export_spectral_candidate_stems(
        audio_set.audio, audio_set.sample_rate, spectral_source_scan,
        out / "SORE 谱因子候选音频", meta)
    spectral_source_scan["audio_stem_export"] = {
        key: value for key, value in spectral_stems.items() if key != "stems"}
    pair_by_element = {item["source_element_id"]: item
                       for item in spectral_stems.get("pairwise_evaluations", [])}
    for candidate in spectral_source_scan.get("candidates", []):
        match = next((item for item in spectral_stems.get("stems", [])
                      if item["stable_object_id"] == candidate["stable_object_id"]), None)
        if match:
            candidate["audio_stem_path"] = match["audio_path"]
            candidate["source_original_adm_object_id"] = match.get("source_original_adm_object_id")
            candidate["source_carrier_adm_object_id"] = match.get("source_carrier_adm_object_id")
            similarities = [float(item["template_similarity"]) for item in match.get("matched_windows", [])
                            if "template_similarity" in item]
            residuals = [float(item["mixture_residual"]) for item in match.get("matched_windows", [])
                         if item.get("mixture_residual") is not None]
            candidate["audio_stem_quality_internal"] = {
                "matched_window_count": len(match.get("matched_windows", [])),
                "rejected_window_count": len(match.get("rejected_windows", [])),
                "coverage_ratio": match.get("coverage_ratio", 0.0),
                "mean_template_similarity": sum(similarities) / len(similarities) if similarities else None,
                "min_template_similarity": min(similarities) if similarities else None,
                "mean_local_mixture_residual": sum(residuals) / len(residuals) if residuals else None,
                "meaning": "internal factor-template consistency only; not source-separation ground-truth accuracy",
            }
            pair_evaluation = pair_by_element.get(candidate.get("source_element_id"))
            if pair_evaluation and candidate["stable_object_id"] in pair_evaluation["stable_object_ids"]:
                candidate["factor_pair_evaluation"] = pair_evaluation
    report = {"project": "JOTR", "version": "0.2.0", "validation": validate_sync(audio_set),
              "embedded_adm": {k: v for k, v in meta.items() if k != "elements"},
              "element_ids": audio_set.element_ids, "relationship_matrix": relationships,
              "object_profiles": inference["profiles"], "associations": inference["associations"],
              "extra_object_candidates": inference["extra_object_candidates"],
              "candidate_scan": inference["candidate_scan"],
              "spectral_source_scan": spectral_source_scan,
              "spatial_switch_scan": spatial_switch_scan,
              "dwell_identity_scan": dwell_identity_scan,
              "limitations": inference["limitations"] + [
                  "embedded ADM Object IDs and trajectories describe the input carrier mapping; they are not Ground Truth source identities unless explicitly marked identity_is_ground_truth=true"
              ]}
    controls = meta.get("oamd_controls")
    if isinstance(controls, dict) and controls.get("rendererControlsAppliedToADM") is False:
        disabled_flags = [
            flag
            for update in controls.get("updates", []) if isinstance(update, dict)
            for flag in update.get("trim", {}).get("disabledObjects", [])
        ]
        disabled_count = sum(flag is True for flag in disabled_flags)
        report["metadata_notes"] = [
            f"The OAMD renderer-controls sidecar has {len(disabled_flags)} disabledObjects flags, "
            f"with {disabled_count} marked true; it declares rendererControlsAppliedToADM=false, "
            "so these flags do not establish additional Objects or disabled ADM tracks."
        ]
    (out / "analysis.json").write_text(json.dumps(jsonable(report), indent=2), encoding="utf-8")
    print(f"Wrote {out / 'analysis.json'}")


def main() -> None:
    parser = argparse.ArgumentParser(prog="jotr", description="Analyze decoded JOC Element PCM and optional metadata")
    sub = parser.add_subparsers(dest="command", required=True)
    p = sub.add_parser("analyze", help="extract features, relationships, and cautious OPKE hypotheses")
    p.add_argument("audio", help="15-channel WAV, multichannel WAV with an explicit channel selection, or a directory of 15 synchronized mono WAV files")
    p.add_argument("--metadata", help="optional OAMD/JOC JSON, XML/ADM, or CSV")
    p.add_argument("--output", default="analysis_output")
    p.add_argument("--expected-elements", type=int, default=15)
    p.add_argument("--channel-start", type=int, help="zero-based first channel to read when the WAV has more channels than Elements (for example 6 selects channels 7–21)")
    p.add_argument("--max-source-factors", type=int, choices=range(2, 9), default=4,
                   help="upper bound for concurrent source factors per 4-second window; the scan selects a variable count")
    e = sub.add_parser("export-adm", help="extract embedded ADM Object tracks into a discrete multichannel ADM BWF")
    e.add_argument("audio", help="ADM BWF/WAV containing axml and chna")
    e.add_argument("--output", required=True, help="output ADM BWF/WAV path")
    r = sub.add_parser("rebuild-adm", help="replace candidate source tracks with candidate windows and retain unchanged Objects")
    r.add_argument("audio", help="source ADM BWF/WAV")
    r.add_argument("--analysis", required=True, help="JOTR analysis.json containing extra fingerprint candidates")
    r.add_argument("--output", required=True, help="output reconstructed ADM BWF/WAV path")
    s = sub.add_parser("rebuild-adm-sore", help="replace source Elements with SORE factors and residual tracks")
    s.add_argument("audio", help="source ADM BWF/WAV")
    s.add_argument("--stems", required=True, help="SORE spectral_candidate_stems.json manifest")
    s.add_argument("--output", required=True, help="output experimental SORE ADM BWF/WAV path")
    mr = sub.add_parser("rebuild-adm-merged-replace",
                        help="用合并驻留身份替换 carrier 并补残差，逐采样精确重建")
    mr.add_argument("audio", help="源 ADM BWF/WAV")
    mr.add_argument("--stems", required=True, help="merged_dwell_stems.json")
    mr.add_argument("--output", required=True, help="输出 ADM BWF/WAV 路径")
    mr.add_argument("--retain-carrier-automation", action="store_true",
                    help="活动片段沿用源载体逐块坐标与插值")
    mg = sub.add_parser("rebuild-adm-merged",
                        help="保留全部源轨道，把合并驻留身份作为额外 Object 叠加")
    mg.add_argument("audio", help="源 ADM BWF/WAV")
    mg.add_argument("--stems", required=True, help="merged_dwell_stems.json")
    mg.add_argument("--output", required=True, help="输出 ADM BWF/WAV 路径")
    g = sub.add_parser("evaluate-ground-truth", help="将重建 ADM 与原始 ADM Ground Truth 逐窗对比")
    g.add_argument("decoded", help="由 E-AC-3 解码元素重建的 ADM BWF/WAV")
    g.add_argument("ground_truth", help="原始 ADM BWF/WAV，仅用于对照评估")
    g.add_argument("--output", required=True, help="评估 JSON 报告路径")
    g.add_argument("--alignment-samples", type=int,
                   help="重建音频相对 Ground Truth 的采样偏移；不填时自动估计")
    g.add_argument("--max-alignment-ms", type=float, default=100.0,
                   help="automatic sample-offset search range (default: 100 ms)")
    g.add_argument("--window-seconds", type=float, default=4.0)
    g.add_argument("--hop-seconds", type=float, default=4.0)
    c = sub.add_parser("evaluate-candidate-stems", help="将候选音轨与原始 ADM 对照，评估身份稳定性和 SI-SDR")
    c.add_argument("decoded", help="重建 ADM BWF/WAV")
    c.add_argument("ground_truth", help="原始 ADM BWF/WAV，仅用于评估")
    c.add_argument("manifest", help="SORE spectral_candidate_stems.json")
    c.add_argument("--output", required=True, help="评估 JSON 路径")
    c.add_argument("--alignment-samples", type=int, default=0,
                   help="重建音频相对 Ground Truth 的采样偏移；本例为 256")
    dc = sub.add_parser("evaluate-dwell-clips", help="将驻留身份片段与原始 ADM 对照，评估身份纯度")
    dc.add_argument("decoded", help="解码后的 ADM BWF/WAV")
    dc.add_argument("ground_truth", help="原始 ADM BWF/WAV，仅用于评估")
    dc.add_argument("manifest", help="dwell_identity_clips.json")
    dc.add_argument("--output", required=True, help="评估 JSON 路径")
    dc.add_argument("--alignment-samples", type=int, default=256,
                    help="解码音频相对 Ground Truth 的采样偏移")
    sr = sub.add_parser("check-adm-render", help="用 EBU ADM Renderer 严格校验 ADM BWF 元数据与渲染")
    sr.add_argument("audio", help="待校验的 ADM BWF/WAV")
    sr.add_argument("--output", help="校验 JSON 路径")
    sr.add_argument("--render-output", help="渲染音频输出路径")
    sr.add_argument("--target-system", default="2+5+0",
                    help="ITU-R BS.2051 目标系统，默认 2+5+0")
    lm = sub.add_parser("evaluate-linear-mixture", help="诊断重建轨道是否可由少数原始 Object PCM 线性解释")
    lm.add_argument("decoded", help="从 E-AC-3 JOC Elements 重建的 ADM BWF/WAV")
    lm.add_argument("ground_truth", help="原始 ADM BWF/WAV，仅作 Ground Truth")
    lm.add_argument("--output", required=True, help="诊断 JSON 路径")
    lm.add_argument("--alignment-samples", type=int, default=0,
                    help="重建 PCM 相对 Ground Truth 的采样偏移")
    lm.add_argument("--window-seconds", type=float, default=4.0)
    lm.add_argument("--hop-seconds", type=float, default=4.0)
    lm.add_argument("--maximum-components", type=int, default=3)
    v = sub.add_parser("validate-adm", help="检查 RIFF/BW64、PCM、CHNA、ADM 引用和 block 时序")
    v.add_argument("audio")
    v.add_argument("--output", help="JSON 报告路径")
    trajectory = sub.add_parser("rebuild-adm-trajectories", help="按复现位置与音频指纹重建额外对象")
    trajectory.add_argument("audio")
    trajectory.add_argument("--output", required=True, help="新建输出目录")
    trajectory.add_argument("--object-limit", type=int, default=108)
    recovery = sub.add_parser("recover-objects", help="保护动态对象并按位置和时间恢复静态对象")
    recovery.add_argument("audio", help="包含已解码 Elements 的 ADM WAVE/BW64")
    recovery.add_argument("--metadata", help="可选 OAMD/JOC JSON 旁车文件")
    recovery.add_argument("--output", required=True, help="新建输出目录")
    recovery.add_argument("--object-limit", type=int, default=108)
    args = parser.parse_args()
    if args.command == "recover-objects":
        from .object_recovery import recover_objects
        result = recover_objects(args.audio, args.output, metadata=args.metadata, object_limit=args.object_limit)
        print(json.dumps(result, ensure_ascii=False, indent=2))
    elif args.command == "rebuild-adm-trajectories":
        from .trajectory_rebuild import rebuild_trajectory_objects
        result = rebuild_trajectory_objects(args.audio, args.output, object_limit=args.object_limit)
        print(json.dumps(result, ensure_ascii=False, indent=2))
    elif args.command == "validate-adm":
        from .validation import validate_adm_bwf
        result = validate_adm_bwf(args.audio)
        if args.output:
            Path(args.output).parent.mkdir(parents=True, exist_ok=True)
            Path(args.output).write_text(json.dumps(result, ensure_ascii=False, indent=2), encoding="utf-8")
        print(json.dumps(result, ensure_ascii=False, indent=2))
        if not result["valid"]:
            raise SystemExit(1)
    elif args.command == "analyze":
        analyze(args.audio, args.metadata, args.output, args.expected_elements,
                args.channel_start, args.max_source_factors)
    elif args.command == "export-adm":
        result = export_adm_objects(args.audio, args.output)
        print(json.dumps(result, ensure_ascii=False, indent=2))
    elif args.command == "rebuild-adm":
        result = rebuild_adm_with_candidates(args.audio, args.analysis, args.output)
        print(json.dumps(result, ensure_ascii=False, indent=2))
    elif args.command == "rebuild-adm-sore":
        result = rebuild_adm_with_sore_stems(args.audio, args.stems, args.output)
        print(json.dumps(result, ensure_ascii=False, indent=2))
    elif args.command == "rebuild-adm-merged-replace":
        result = rebuild_adm_with_merged_replace(
            args.audio, args.stems, args.output,
            retain_carrier_automation=args.retain_carrier_automation)
        print(json.dumps(result, ensure_ascii=False, indent=2))
    elif args.command == "rebuild-adm-merged":
        result = rebuild_adm_with_merged_objects(args.audio, args.stems, args.output)
        print(json.dumps(result, ensure_ascii=False, indent=2))
    elif args.command == "evaluate-ground-truth":
        result = evaluate_adm_ground_truth(
            args.decoded, args.ground_truth, args.output,
            alignment_samples=args.alignment_samples,
            window_seconds=args.window_seconds, hop_seconds=args.hop_seconds,
            max_alignment_ms=args.max_alignment_ms)
        print(json.dumps({"report": args.output, "alignment": result["alignment"],
                          "decoded_object_count": result["decoded_object_count"],
                          "ground_truth_object_count": result["ground_truth_object_count"],
                          "window_count": len(result["windows"])}, ensure_ascii=False, indent=2))
    elif args.command == "evaluate-candidate-stems":
        result = evaluate_candidate_stems(
            args.decoded, args.ground_truth, args.manifest, args.output,
            alignment_samples=args.alignment_samples)
        print(json.dumps({"report": args.output,
                          "candidate_window_count": result["candidate_window_count"],
                          "candidate_track_count": result["candidate_track_count"],
                          "median_si_sdr_delta_db": result["median_si_sdr_delta_db"],
                          "candidate_windows_improving_si_sdr": result["candidate_windows_improving_si_sdr"]},
                         ensure_ascii=False, indent=2))
    elif args.command == "evaluate-dwell-clips":
        result = evaluate_dwell_identity_clips(
            args.decoded, args.ground_truth, args.manifest, args.output,
            alignment_samples=args.alignment_samples)
        print(json.dumps({"report": args.output, "clip_count": result["clip_count"],
                          "median_reference_correlation": result["median_reference_correlation"],
                          "label_purity": result["label_purity"],
                          "reliable_label_purity": result["reliable_label_purity"],
                          "distinct_reference_labels": result["distinct_reference_labels"]},
                         ensure_ascii=False, indent=2))
    elif args.command == "check-adm-render":
        result = check_adm_strict_render(args.audio, target_system=args.target_system,
                                         render_output=args.render_output)
        if args.output:
            Path(args.output).parent.mkdir(parents=True, exist_ok=True)
            Path(args.output).write_text(json.dumps(result, ensure_ascii=False, indent=2),
                                         encoding="utf-8")
            result["report"] = args.output
        print(json.dumps({key: result[key] for key in result
                          if key in {"status", "verified", "exit_code", "render_channels",
                                     "render_seconds", "report", "reason"}},
                         ensure_ascii=False, indent=2))
    elif args.command == "evaluate-linear-mixture":
        result = evaluate_linear_mixture_validity(
            args.decoded, args.ground_truth, args.output,
            alignment_samples=args.alignment_samples,
            window_seconds=args.window_seconds, hop_seconds=args.hop_seconds,
            maximum_components=args.maximum_components)
        print(json.dumps({"report": args.output, "window_count": result["window_count"],
                          "decoded_object_count": result["decoded_object_count"],
                          "ground_truth_object_count": result["ground_truth_object_count"],
                          "summary_by_component_count": result["summary_by_component_count"]},
                         ensure_ascii=False, indent=2))


if __name__ == "__main__":
    main()
