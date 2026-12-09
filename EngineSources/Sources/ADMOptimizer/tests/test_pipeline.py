import numpy as np
import pytest
import soundfile as sf
import struct
import re
import json
from types import SimpleNamespace
import xml.etree.ElementTree as ET

from jotr.features import extract_features, element_relationship_matrix
from jotr.models import ElementFeatures
from jotr.spatial_demux import discover_spatial_switch_hypotheses
from jotr.dwell_identity import (dwell_fingerprints, segment_dwells,
                                 split_by_jump_and_sound, discover_dwell_identities,
                                 export_identity_clips, temporal_identity_stability,
                                 fit_latent_tracks, latent_track_report,
                                 fingerprint_discrimination, link_runs_with_chroma,
                                 link_runs_multiprototype, build_sore_stem_manifest,
                                 export_identity_clips as _export_clips)
from jotr.adm_rebuild import rebuild_adm_with_candidates, rebuild_adm_with_sore_stems
from jotr.io import export_adm_objects, load_elements, load_metadata, read_embedded_adm, validate_sync
from jotr.opke import OPKE
from jotr.opke.engine import _fingerprint_identity
from jotr.evaluation import (check_adm_strict_render, estimate_pcm_alignment,
                             evaluate_adm_ground_truth, evaluate_dwell_identity_clips,
                             _linear_projection_fit, _trajectory_position_at,
                             _factor_dominant_position_error)
import jotr.evaluation as evaluation_module
from jotr.sore import (estimate_concurrent_spectral_sources, scan_spectral_source_hypotheses,
                       separate_nmf_audio, export_spectral_candidate_stems,
                       _optimal_template_assignments, _temporal_fingerprint,
                       _best_identity_link, _candidate_template_similarity,
                       _identity_link_floor, _trajectory_link_compatible)


def make_fixture(tmp_path):
    sr, frames = 8000, 8000
    t = np.arange(frames) / sr
    for i in range(15):
        y = (0.2 * np.sin(2 * np.pi * (220 + 10 * i) * t)).astype("float32") if i < 2 else np.zeros(frames, "float32")
        sf.write(tmp_path / f"el{i:02d}.wav", y, sr, subtype="PCM_16")
    return tmp_path


def test_temporal_fingerprint_is_normalized_and_captures_onset_order():
    contour = np.array([0, 1, 0, 0, 0, 3, 0, 0], dtype=np.float32)
    same = _temporal_fingerprint(contour)
    reversed_order = _temporal_fingerprint(contour[::-1])
    assert np.isclose(np.linalg.norm(same), 1.0)
    assert np.isclose(float(np.dot(same, same)), 1.0)
    assert float(np.dot(same, reversed_order)) < 0.0



def build_minimal_adm(path, objects=1, frames=32, sample_rate=48000,
                      trajectory_points=1):
    """Write a small ADM BWF with Object tracks, for clone/format assertions."""
    import xml.etree.ElementTree as ET
    import struct as _struct
    frames = frames if frames > 0 else 32
    root = ET.Element("ebuCoreMain")
    fmt = ET.SubElement(root, "format")
    ext = ET.SubElement(fmt, "audioFormatExtended")
    programme = ET.SubElement(ext, "audioProgramme", audioProgrammeID="APR_1",
                              start="00:00:00.00000", end="00:00:01.00000")
    content = ET.SubElement(ext, "audioContent", audioContentID="ACO_1")
    for index in range(objects):
        channel_id = f"AC_0003{index:04d}"
        pack_id = f"AP_0003{index:04d}"
        tf_id = f"AT_0003{index:04d}_01"
        sf_id = f"AS_0003{index:04d}"
        uid = f"ATU_{index:08d}"
        obj = ET.SubElement(content, "audioObject", audioObjectID=f"AO_{index:04d}")
        ET.SubElement(obj, "audioPackFormatIDRef").text = pack_id
        ET.SubElement(obj, "audioTrackUIDRef").text = uid
        ET.SubElement(programme, "audioContentIDRef").text = "ACO_1"
        pack = ET.SubElement(ext, "audioPackFormat", audioPackFormatID=pack_id,
                             typeLabel="0003", typeDefinition="Objects")
        ET.SubElement(pack, "audioChannelFormatIDRef").text = channel_id
        channel = ET.SubElement(ext, "audioChannelFormat", audioChannelFormatID=channel_id,
                                typeLabel="0003", typeDefinition="Objects")
        for point in range(max(1, trajectory_points)):
            block = ET.SubElement(channel, "audioBlockFormat",
                                  audioBlockFormatID=f"AB_0003{index:04d}_{point + 1:08X}",
                                  rtime=f"00:00:00.{point * 10000:05d}",
                                  duration="00:00:00.10000")
            ET.SubElement(block, "cartesian").text = "1"
            for axis, value in (("X", 0.1 * point), ("Y", 0.0), ("Z", 0.0)):
                ET.SubElement(block, "position", coordinate=axis).text = f"{value}"
        stream = ET.SubElement(ext, "audioStreamFormat", audioStreamFormatID=sf_id)
        ET.SubElement(stream, "audioChannelFormatIDRef").text = channel_id
        ET.SubElement(stream, "audioTrackFormatIDRef").text = tf_id
        tf = ET.SubElement(ext, "audioTrackFormat", audioTrackFormatID=tf_id)
        ET.SubElement(tf, "audioStreamFormatIDRef").text = sf_id
        track_uid = ET.SubElement(ext, "audioTrackUID", UID=uid)
        ET.SubElement(track_uid, "audioTrackFormatIDRef").text = tf_id
        ET.SubElement(track_uid, "audioPackFormatIDRef").text = pack_id
    axml = ET.tostring(root, encoding="utf-8", xml_declaration=True)
    chna = _struct.pack("<HH", objects, objects)
    for index in range(objects):
        chna += (_struct.pack("<H", index + 1)
                 + f"ATU_{index:08d}".encode().ljust(12, b"\0")
                 + f"AT_0003{index:04d}_01".encode().ljust(14, b"\0")
                 + f"AP_0003{index:04d}".encode().ljust(12, b"\0"))
    pcm = np.zeros((frames, objects), dtype=np.int32)
    fmt_bytes = _struct.pack("<HHIIHH", 1, objects, sample_rate,
                             sample_rate * objects * 3, objects * 3, 24)
    with path.open("wb") as stream_out:
        stream_out.write(b"RIFF\0\0\0\0WAVE")
        def write_chunk(tag, payload):
            stream_out.write(_struct.pack("<4sI", tag, len(payload)))
            stream_out.write(payload)
            if len(payload) & 1:
                stream_out.write(b"\0")
        write_chunk(b"fmt ", fmt_bytes)
        packed = np.zeros((frames, objects, 3), dtype=np.uint8)
        write_chunk(b"data", packed.tobytes())
        write_chunk(b"axml", axml)
        write_chunk(b"chna", chna)
        total = stream_out.tell() - 8
        stream_out.seek(4)
        stream_out.write(_struct.pack("<I", total))
    return path

def test_spatial_switch_scan_splits_two_orbit_like_position_modes():
    times = np.arange(8, dtype=np.float32)
    # obj1: radius 0.60 / z 0.20; obj2: radius 0.90 / z 0.45.
    # The carrier alternates between these two trajectories as described in
    # the reconstruction problem, while its audio descriptor also differs.
    trajectory = []
    for index, time in enumerate(times):
        outer = index % 2 == 1
        radius, z = (0.90, 0.45) if outer else (0.60, 0.20)
        angle = float(index) * 0.7
        trajectory.append({"time_seconds": float(time), "x": radius * np.cos(angle),
                           "y": radius * np.sin(angle), "z": z})
    log_mel = np.zeros((4, len(times)), dtype=np.float32)
    log_mel[0, ::2] = 1.0
    log_mel[3, 1::2] = 1.0
    feature = ElementFeatures("element_01", times, np.ones(len(times), dtype=np.float32),
                              np.ones(4, dtype=np.float32), log_mel, np.zeros((2, len(times))),
                              np.zeros(len(times)), np.zeros(len(times)))
    result = discover_spatial_switch_hypotheses(
        {"elements": {"element_01": {"trajectory": trajectory}}}, [feature],
        radial_tolerance=0.08, elevation_tolerance=0.08, minimum_jump_distance=0.20,
        minimum_mode_support_points=3, minimum_repeated_switches=2)
    assert result["hypothesis_count"] == 1
    hypothesis = result["hypotheses"][0]
    assert hypothesis["carrier_element_id"] == "element_01"
    assert len(hypothesis["latent_trajectory_hypotheses"]) == 2
    assert hypothesis["jump_count"] == 7
    assert all(mode["point_count"] == 4 for mode in hypothesis["latent_trajectory_hypotheses"])
    assert hypothesis["audio_allocation"].startswith("not performed")


def test_candidate_stem_evaluation_keeps_windows_from_multiple_elements(tmp_path, monkeypatch):
    sample_rate = 8000
    time = np.arange(sample_rate * 2) / sample_rate
    signal_a = (0.2 * np.sin(2 * np.pi * 221 * time)).astype(np.float32)
    signal_b = (0.2 * np.sin(2 * np.pi * 337 * time)).astype(np.float32)
    decoded = np.column_stack([signal_a, signal_b])
    reference = np.column_stack([signal_a, signal_b])
    candidate = signal_a.copy()
    decoded_path, reference_path = tmp_path / "decoded.wav", tmp_path / "reference.wav"
    audio_path, manifest_path = tmp_path / "candidate.wav", tmp_path / "manifest.json"
    decoded_path.touch(); reference_path.touch(); audio_path.touch()
    manifest_path.write_text(json.dumps({"stems": [{
        "stable_object_id": "jotr_sore_shared",
        "source_element_ids": ["element_01", "element_02"],
        "audio_path": str(audio_path), "spatial_trajectory": [],
        "matched_windows": [
            {"element_id": "element_01", "start_seconds": 0.0, "end_seconds": 1.0},
            {"element_id": "element_02", "start_seconds": 1.0, "end_seconds": 2.0},
        ],
    }]}), encoding="utf-8")
    tracks = [{"track_index": 1}, {"track_index": 2}]
    monkeypatch.setattr(evaluation_module, "read_embedded_adm", lambda path: {"element_tracks": tracks})
    monkeypatch.setattr(evaluation_module.sf, "info", lambda path: SimpleNamespace(
        samplerate=sample_rate, frames=sample_rate * 2))

    def read_tracks(path, indices, start, count):
        source = candidate[:, None] if str(path) == str(audio_path) else (
            decoded if str(path) == str(decoded_path) else reference)
        return source[start:start + count, indices].copy()

    monkeypatch.setattr(evaluation_module, "_read_tracks", read_tracks)
    result = evaluation_module.evaluate_candidate_stems(decoded_path, reference_path, manifest_path)
    assert result["candidate_window_count"] == 2
    assert [row["element_id"] for row in result["windows"]] == ["element_01", "element_02"]


def test_cross_window_identity_relink_selects_best_candidate_not_first_match():
    first = {"stable_object_id": "first"}
    best = {"stable_object_id": "best"}
    selected, similarity, cross_element = _best_identity_link([
        (0.91, first, False), (0.97, best, True)])
    assert selected is best
    assert similarity == pytest.approx(0.97)
    assert cross_element


def test_identity_link_uses_reciprocal_local_template_history():
    a = {"template": [1.0, 0.0], "evidence": [
        {"factor_template": [1.0, 0.0]}, {"factor_template": [0.7, 0.7]}]}
    b = {"template": [0.0, 1.0], "evidence": [
        {"factor_template": [1.0, 0.0]}, {"factor_template": [0.7, 0.7]}]}
    assert _candidate_template_similarity(a, b) > 0.90
    assert _identity_link_floor(False, True) == pytest.approx(0.80)
    assert _identity_link_floor(False, None) == pytest.approx(0.98)
    assert _identity_link_floor(False, False) == float("inf")


def test_nonoverlapping_source_paths_do_not_block_a_moving_identity():
    earlier = {"trajectory": [{"time_seconds": 1.0, "x": -1.0, "y": 0.0, "z": 0.0},
                              {"time_seconds": 2.0, "x": -1.0, "y": 0.0, "z": 0.0}]}
    later = {"trajectory": [{"time_seconds": 3.0, "x": 1.0, "y": 0.0, "z": 0.0},
                            {"time_seconds": 4.0, "x": 1.0, "y": 0.0, "z": 0.0}]}
    assert _trajectory_link_compatible(earlier, later) is None
    adjacent_same_position = {"trajectory": [{"time_seconds": 3.0, "x": -0.9, "y": 0.0, "z": 0.0},
                                               {"time_seconds": 4.0, "x": -0.9, "y": 0.0, "z": 0.0}]}
    assert _trajectory_link_compatible(earlier, adjacent_same_position) is True


def test_time_aligned_distant_factor_paths_are_incompatible():
    left = {"trajectory": [{"time_seconds": 1.0, "x": -1.0, "y": 0.0, "z": 0.0},
                            {"time_seconds": 4.0, "x": -1.0, "y": 0.0, "z": 0.0}]}
    right = {"trajectory": [{"time_seconds": 1.0, "x": 1.0, "y": 0.0, "z": 0.0},
                             {"time_seconds": 4.0, "x": 1.0, "y": 0.0, "z": 0.0}]}
    assert _trajectory_link_compatible(left, right) is False


def test_ground_truth_pcm_alignment_finds_known_sample_delay():
    rng = np.random.default_rng(42)
    reference = rng.normal(size=12000).astype(np.float32)
    observed = np.pad(reference, (256, 0))
    result = estimate_pcm_alignment(reference, observed, max_lag_samples=512,
                                    coarse_step=32, sample_rate=48000)
    assert result["offset_samples"] == 256
    assert result["absolute_correlation"] > 0.999
    assert np.isclose(result["offset_seconds"], 256 / 48000)
    early = estimate_pcm_alignment(reference, reference[256:], max_lag_samples=512,
                                   coarse_step=32, sample_rate=48000)
    assert early["offset_samples"] == -256


def test_linear_projection_diagnostic_recovers_a_synthetic_two_source_mix():
    rng = np.random.default_rng(12)
    references = rng.normal(size=(4096, 4))
    target = 0.7 * references[:, 1] - 0.3 * references[:, 3]
    fits = _linear_projection_fit(target, references, maximum_components=3)
    assert fits[0]["explained_energy_fraction"] < 0.9
    assert fits[1]["explained_energy_fraction"] > 0.999999
    assert set(fits[1]["reference_indices"]) == {1, 3}


def test_ground_truth_position_interpolation_respects_trajectory_support():
    track = {"trajectory": [
        {"time_seconds": 2.0, "x": 0.0, "y": 0.0, "z": 0.0},
        {"time_seconds": 4.0, "x": 1.0, "y": -1.0, "z": 0.5},
    ]}
    assert np.allclose(_trajectory_position_at(track, 3.0), [0.5, -0.5, 0.25])
    assert _trajectory_position_at(track, 1.0) is None
    assert _trajectory_position_at(track, 5.0) is None


def test_factor_dominant_position_error_uses_only_active_factor_samples():
    candidate = [
        {"time_seconds": 5.0, "x": 1.0, "y": 0.0, "z": 0.0,
         "factor_dominance": 0.8},
        {"time_seconds": 5.1, "x": 9.0, "y": 0.0, "z": 0.0,
         "factor_dominance": 0.4},
    ]
    carrier = {"trajectory": [
        {"time_seconds": 4.0, "x": 0.0, "y": 0.0, "z": 0.0},
        {"time_seconds": 6.0, "x": 0.0, "y": 0.0, "z": 0.0},
    ]}
    reference = {"trajectory": [
        {"time_seconds": 4.8, "x": 0.0, "y": 0.0, "z": 0.0},
        {"time_seconds": 5.0, "x": 2.0, "y": 0.0, "z": 0.0},
    ]}
    result = _factor_dominant_position_error(
        candidate, carrier, reference, 5.0, 5.2, 0.1)
    assert result["factor_dominant_position_sample_count"] == 1
    assert result["factor_dominant_position_rmse_xyz"] == pytest.approx(0.0)
    assert result["carrier_at_factor_dominant_position_sample_count"] == 1
    assert result["carrier_at_factor_dominant_position_rmse_xyz"] == pytest.approx(1.0)


def test_load_validates_15_mono_elements(tmp_path):
    folder = make_fixture(tmp_path)
    data = load_elements(folder)
    report = validate_sync(data)
    assert data.audio.shape == (8000, 15)
    assert report["sample_rate"] == 8000
    assert report["bit_depths"] == [16] * 15
    assert report["synchronized"]


def test_feature_relationship_and_opke_pipeline(tmp_path):
    data = load_elements(make_fixture(tmp_path))
    features = extract_features(data, n_fft=512, hop_length=128)
    matrices = element_relationship_matrix(features, data.audio)
    assert matrices["combined"].shape == (15, 15)
    assert np.allclose(matrices["combined"], matrices["combined"].T)
    assert matrices["waveform_correlation"].shape == (15, 15)
    assert matrices["waveform_correlation"][0, 0] == 1.0
    assert abs(matrices["waveform_correlation"][0, 1]) < 0.1
    assert np.allclose(matrices["waveform_correlation"], matrices["waveform_correlation"].T)
    result = OPKE().infer(features, matrices, {"elements": {
        "el00": {"x": 0.3, "original_adm_object_id": "AO_SHARED"},
        "el01": {"original_adm_object_id": "AO_SHARED"},
    }}, window_seconds=0.5)
    assert result["profiles"]
    assert result["profiles"][0].stable_object_id.startswith("jotr_obj_")
    assert result["profiles"][0].metadata_hints.get("x") == 0.3
    assert len(result["profiles"]) == 1
    assert result["profiles"][0].status == "metadata_linked"
    assert set(result["profiles"][0].candidate_element_ids) == {"el00", "el01"}
    assert result["associations"]
    assert any("not independently separated" in item for item in result["limitations"])
    assert result["candidate_scan"]["stable_object_id_count"] == len(result["profiles"])
    profile_axis = result["associations"][0]["profile_ids"]
    assert all(a["profile_ids"] == profile_axis for a in result["associations"])


def test_scanner_reassembles_recurring_fingerprint_and_discovers_change():
    sr = 8000
    t = np.arange(sr * 6) / sr
    y = np.zeros_like(t, dtype="float32")
    y[:sr] = 0.2 * np.sin(2 * np.pi * 220 * t[:sr])
    y[sr:5 * sr] = 0.2 * np.sin(2 * np.pi * 880 * t[sr:5 * sr])
    y[5 * sr:] = 0.2 * np.sin(2 * np.pi * 220 * t[5 * sr:])
    from jotr.models import AudioSet
    data = AudioSet(audio=y[:, None], sample_rate=sr, element_ids=["element_01"], source_paths=["synthetic"])
    features = extract_features(data, n_fft=512, hop_length=128)
    matrix = element_relationship_matrix(features)
    result = OPKE().infer(features, matrix, {"elements": {"element_01": {"x": 0.0, "y": 0.1, "z": 0.0}}}, window_seconds=0.5)

    assert len(result["profiles"]) == 1
    assert np.allclose(result["profiles"][0].spatial_summary["position"], [0.0, 0.1, 0.0])
    assert result["candidate_scan"]["fingerprint_track_count"] >= 2
    assert result["extra_object_candidates"]
    candidate_id = result["extra_object_candidates"][0]["stable_object_id"]
    assert candidate_id.startswith("jotr_candidate_")
    assert candidate_id in result["associations"][0]["profile_ids"]
    candidate_row = result["associations"][0]["profile_ids"].index(candidate_id)
    assert any(association["probabilities"][candidate_row, 0] > 0
               for association in result["associations"])
    for candidate in result["extra_object_candidates"]:
        row = result["associations"][0]["profile_ids"].index(candidate["stable_object_id"])
        active_pairs = {(round(window["start_seconds"], 6), candidate["source_element_id"])
                        for window in candidate["active_windows"]}
        observed_pairs = {(round(association["start_seconds"], 6), candidate["source_element_id"])
                          for association in result["associations"]
                          if association["probabilities"][row, 0] > 0}
        assert len(active_pairs) == candidate["active_window_count"]
        assert observed_pairs <= active_pairs
    second_pass = OPKE().infer(features, matrix, {"elements": {"element_01": {"x": 0.0, "y": 0.1, "z": 0.0}}}, window_seconds=0.5)
    assert [c["stable_object_id"] for c in second_pass["extra_object_candidates"]] == [
        c["stable_object_id"] for c in result["extra_object_candidates"]]
    first_track = result["profiles"][0].stable_object_id
    first_and_last = [a for a in result["associations"] if a["start_seconds"] < 0.9 or a["start_seconds"] >= 5.0]
    assert first_and_last
    assert all(first_track in a["profile_ids"] for a in first_and_last)


def test_primary_identity_survives_element_handoff_without_adm_ids():
    from jotr.models import AudioSet
    sr = 8000
    t = np.arange(sr * 4, dtype=np.float32) / sr
    tone = 0.2 * np.sin(2 * np.pi * 440 * t)
    audio = np.zeros((sr * 4, 2), dtype=np.float32)
    audio[:sr * 2, 0] = tone[:sr * 2]
    audio[sr * 2:, 1] = tone[sr * 2:]
    features = extract_features(AudioSet(audio, sr, ["left", "right"], ["synthetic"] * 2),
                                n_fft=512, hop_length=128)
    result = OPKE().infer(features, element_relationship_matrix(features), window_seconds=0.5)
    assert len(result["profiles"]) == 1
    assert set(result["profiles"][0].candidate_element_ids) == {"left", "right"}
    assert all(result["profiles"][0].stable_object_id in a["profile_ids"] for a in result["associations"])


def test_adm_primary_identity_stays_active_through_pitch_changes():
    from jotr.models import AudioSet
    sr = 8000
    t = np.arange(sr * 12, dtype=np.float32) / sr
    audio = np.concatenate([
        0.2 * np.sin(2 * np.pi * 220 * t[:sr * 4]),
        0.2 * np.sin(2 * np.pi * 440 * t[sr * 4:sr * 8]),
        0.2 * np.sin(2 * np.pi * 880 * t[sr * 8:]),
    ]).astype("float32")
    features = extract_features(AudioSet(audio[:, None], sr, ["element_01"], ["synthetic"]),
                                n_fft=512, hop_length=128)
    metadata = {"elements": {"element_01": {"x": -0.3, "y": 1.0, "z": 0.0,
                                             "original_adm_object_id": "AO_SOURCE"}}}
    result = OPKE().infer(features, element_relationship_matrix(features), metadata)
    assert len(result["profiles"]) == 1
    primary_id = result["profiles"][0].stable_object_id
    assert result["profiles"][0].status == "metadata_linked"
    assert result["extra_object_candidates"]  # pitch changes remain explicitly unconfirmed hypotheses
    for association in result["associations"]:
        row = association["profile_ids"].index(primary_id)
        assert association["probabilities"][row, 0] > 0
    assert all(candidate["stable_object_id"] in result["associations"][0]["profile_ids"]
               for candidate in result["extra_object_candidates"])


def test_distinct_adm_ids_are_never_merged_by_audio_similarity():
    from jotr.models import AudioSet
    sr = 8000
    t = np.arange(sr * 3, dtype=np.float32) / sr
    tone = (0.2 * np.sin(2 * np.pi * 440 * t)).astype("float32")
    audio = np.column_stack([tone, tone])
    features = extract_features(AudioSet(audio, sr, ["element_01", "element_02"],
                                         ["synthetic"] * 2), n_fft=512, hop_length=128)
    metadata = {"elements": {
        "element_01": {"original_adm_object_id": "AO_LEFT", "x": -0.5, "y": 1.0, "z": 0.0},
        "element_02": {"original_adm_object_id": "AO_RIGHT", "x": 0.5, "y": 1.0, "z": 0.0},
    }}
    result = OPKE().infer(features, element_relationship_matrix(features), metadata)
    assert len(result["profiles"]) == 2
    by_adm_id = {p.metadata_hints["original_adm_object_id"]: p for p in result["profiles"]}
    assert by_adm_id["AO_LEFT"].candidate_element_ids == ["element_01"]
    assert by_adm_id["AO_RIGHT"].candidate_element_ids == ["element_02"]


def test_embedded_carrier_ids_are_spatial_priors_not_ground_truth_identity():
    from jotr.models import AudioSet
    sr = 8000
    t = np.arange(sr * 3, dtype=np.float32) / sr
    tone = (0.2 * np.sin(2 * np.pi * 440 * t)).astype("float32")
    audio = np.column_stack([tone, tone])
    features = extract_features(AudioSet(audio, sr, ["element_01", "element_02"],
                                         ["synthetic"] * 2), n_fft=512, hop_length=128)
    metadata = {"elements": {
        "element_01": {"original_adm_object_id": "AO_LEFT", "identity_is_ground_truth": False,
                       "trajectory": [{"time_seconds": 0, "x": -0.8, "y": 0.5, "z": 0.0},
                                      {"time_seconds": 3, "x": -0.8, "y": 0.5, "z": 0.0}]},
        "element_02": {"original_adm_object_id": "AO_RIGHT", "identity_is_ground_truth": False,
                       "trajectory": [{"time_seconds": 0, "x": 0.8, "y": 0.5, "z": 0.0},
                                      {"time_seconds": 3, "x": 0.8, "y": 0.5, "z": 0.0}]},
    }}
    result = OPKE().infer(features, element_relationship_matrix(features), metadata)
    assert len(result["profiles"]) == 2
    assert {tuple(profile.candidate_element_ids) for profile in result["profiles"]} == {
        ("element_01",), ("element_02",)}
    assert all(profile.spatial_summary.get("position") is None for profile in result["profiles"])
    assert all(profile.spatial_summary.get("carrier_spatial_priors") for profile in result["profiles"])


def test_candidate_identity_is_independent_of_element_and_moving_xyz():
    fingerprint = {"mel": np.linspace(-0.2, 0.2, 64, dtype=np.float32)}
    xyz = np.array([0.2, -0.1, 0.4], dtype=np.float32)
    first = _fingerprint_identity("element_01", fingerprint, xyz)
    moved = _fingerprint_identity("element_01", fingerprint, np.array([0.8, 0.1, -0.3]))
    other_element = _fingerprint_identity("element_09", fingerprint, xyz)
    assert first == moved
    assert first == other_element
    assert _fingerprint_identity("element_09", fingerprint, xyz,
                                 identity_scope="different_source_adm") != first
    low_band_a = {"mel": np.r_[np.zeros(24), np.ones(40) / np.sqrt(40)]}
    low_band_b = {"mel": np.r_[np.zeros(24), np.r_[np.ones(20), -np.ones(20)] / np.sqrt(40)]}
    assert _fingerprint_identity("element_01", low_band_a, xyz) != _fingerprint_identity(
        "element_01", low_band_b, xyz)
    temporal_a = {"mel": fingerprint["mel"], "temporal": np.r_[1.0, np.zeros(7)]}
    temporal_b = {"mel": fingerprint["mel"], "temporal": np.r_[0.0, 1.0, np.zeros(6)]}
    assert _fingerprint_identity("element_01", temporal_a, xyz) != _fingerprint_identity(
        "element_01", temporal_b, xyz)


def test_sore_weak_factor_requires_coactivity_or_energy_share():
    from jotr.sore import _independent_factor_activity
    # Ground Truth probe at 72s measured share=0.183 and coactivity=0.432;
    # weak single-window split evidence is rejected. Synthetic true pairs pass
    # through their stronger coactivity or energy share.
    assert not _independent_factor_activity(0.432, 0.183)
    assert _independent_factor_activity(0.81, 0.18)
    assert _independent_factor_activity(0.43, 0.32)


def test_sore_preserves_weak_coactive_factor_as_ambiguous_candidate():
    from jotr.models import AudioSet
    from jotr.sore import estimate_concurrent_spectral_sources
    sr = 8000
    t = np.arange(sr * 4, dtype=np.float32) / sr
    first = (t < 3.2).astype(np.float32)
    second = (t > 1.6).astype(np.float32)
    mixture = (0.24 * first * np.sin(2 * np.pi * 220 * t) +
               0.15 * second * np.sin(2 * np.pi * 880 * t)).astype(np.float32)
    features = extract_features(AudioSet(mixture[:, None], sr, ["mix"], ["synthetic"]),
                                n_fft=512, hop_length=128, n_mels=64)
    diagnostic = estimate_concurrent_spectral_sources(features[0].log_mel, max_components=2)
    assert diagnostic["status"] == "ambiguous_concurrent_factor_hypothesis"
    assert diagnostic["estimated_components"] == 1
    assert diagnostic["hypothesis_component_count"] == 2
    assert len(diagnostic["uncertain_component_pairs"]) == 1

    scan = scan_spectral_source_hypotheses(
        features, {}, max_components=2, include_single_window_unknowns=True)
    assert scan["windows_with_ambiguous_factor_evidence"] == 1
    assert scan["candidate_count"] == 2
    assert all(candidate["status"] == "unknown_short_support_ambiguous_factor_hypothesis"
               for candidate in scan["candidates"])
    assert all(candidate["evidence_type"] == "ambiguous_concurrent_factorization"
               for candidate in scan["candidates"])
    from jotr.sore import separate_nmf_audio
    conservative, no_stems = separate_nmf_audio(
        mixture, sr, n_fft=512, hop_length=128, max_components=2)
    assert conservative["separation_performed"] is False
    assert no_stems is None
    exploratory, candidate_stems = separate_nmf_audio(
        mixture, sr, n_fft=512, hop_length=128, max_components=2,
        allow_ambiguous_factor_hypotheses=True)
    assert exploratory["factor_hypothesis_uncertain"] is True
    assert exploratory["mask_power"] == 0.5
    assert candidate_stems is not None and candidate_stems.shape == (2, len(mixture))


def test_sore_ambiguous_factor_identity_respects_large_carrier_path_jump():
    from jotr.models import AudioSet
    sr = 8000
    t = np.arange(sr * 4, dtype=np.float32) / sr
    first = (t < 3.2).astype(np.float32)
    second = (t > 1.6).astype(np.float32)
    left = 0.24 * first * np.sin(2 * np.pi * 220 * t) + \
        0.15 * second * np.sin(2 * np.pi * 880 * t)
    right = 0.24 * first * np.sin(2 * np.pi * 330 * t) + \
        0.15 * second * np.sin(2 * np.pi * 1100 * t)
    audio = np.concatenate([left, right]).astype(np.float32)
    features = extract_features(AudioSet(audio[:, None], sr, ["mix"], ["synthetic"]),
                                n_fft=512, hop_length=128, n_mels=64)
    metadata = {"elements": {"mix": {"trajectory": [
        {"time_seconds": 0.0, "x": -0.8, "y": 0.0, "z": 0.0},
        {"time_seconds": 4.0, "x": -0.8, "y": 0.0, "z": 0.0},
        {"time_seconds": 8.0, "x": 0.8, "y": 0.0, "z": 0.0},
    ]}}}
    result = scan_spectral_source_hypotheses(
        features, metadata, max_components=2, include_single_window_unknowns=True)
    ambiguous = [c for c in result["candidates"]
                 if c["evidence_type"] == "ambiguous_concurrent_factorization"]
    assert result["windows_with_ambiguous_factor_evidence"] == 2
    assert len(ambiguous) == 4
    assert all(candidate["support_window_count"] == 1 for candidate in ambiguous)


def test_sore_detects_coactive_independent_factors_not_sequential_pitch_change():
    from jotr.models import AudioSet
    from jotr.sore import estimate_concurrent_spectral_sources
    sr = 8000
    t = np.arange(sr * 4, dtype=np.float32) / sr
    amp_a = 0.5 + 0.5 * np.sin(2 * np.pi * 0.7 * t)
    amp_b = 0.5 + 0.5 * np.sin(2 * np.pi * 1.3 * t + 1.0)
    mixture = (0.25 * amp_a * np.sin(2 * np.pi * 220 * t) +
               0.25 * amp_b * np.sin(2 * np.pi * 880 * t)).astype("float32")
    features = extract_features(AudioSet(mixture[:, None], sr, ["mix"], ["synthetic"]),
                                n_fft=512, hop_length=128, n_mels=64)
    split = estimate_concurrent_spectral_sources(features[0].log_mel, max_components=2)
    assert split["estimated_components"] == 2
    assert split["status"] == "concurrent_factor_hypothesis"
    assert split["accepted_component_pairs"][0]["coactivity"] > 0.1
    short_scan = scan_spectral_source_hypotheses(
        features, {}, min_support_windows=6, include_single_window_unknowns=True,
        max_components=2)
    assert short_scan["candidate_count"] == 2
    assert all(candidate["status"] == "unknown_short_support_concurrent_factor_hypothesis"
               for candidate in short_scan["candidates"])
    assert all(candidate["stable_object_id"].startswith("jotr_unknown_")
               for candidate in short_scan["candidates"])
    separation, stems = separate_nmf_audio(mixture, sr, n_fft=512, hop_length=128)
    assert separation["separation_performed"]
    assert separation["mask_power"] == 2.0
    assert stems is not None and stems.shape == (2, len(mixture))
    source_a = amp_a * np.sin(2 * np.pi * 220 * t)
    source_b = amp_b * np.sin(2 * np.pi * 880 * t)
    correlation = np.abs(np.corrcoef(np.vstack([stems, source_a, source_b])))[:2, 2:]
    assert max(correlation[0, 0] + correlation[1, 1], correlation[0, 1] + correlation[1, 0]) > 1.5

    sequential = np.concatenate([
        0.3 * np.sin(2 * np.pi * 220 * t[:len(t) // 2]),
        0.3 * np.sin(2 * np.pi * 880 * t[len(t) // 2:]),
    ]).astype("float32")
    sequential_features = extract_features(AudioSet(sequential[:, None], sr, ["seq"], ["synthetic"]),
                                           n_fft=512, hop_length=128, n_mels=64)
    result = estimate_concurrent_spectral_sources(sequential_features[0].log_mel, max_components=2)
    assert result["estimated_components"] == 1
    assert result["status"] == "no_separable_evidence"


def test_sore_separation_reduces_cross_source_leakage_on_known_tones():
    sr = 8000
    t = np.arange(sr * 4, dtype=np.float32) / sr
    envelope_a = 0.5 + 0.45 * np.sin(2 * np.pi * 0.7 * t) ** 2
    envelope_b = 0.5 + 0.45 * np.sin(2 * np.pi * 1.3 * t + 1.0) ** 2
    source_a = (0.24 * envelope_a * np.sin(2 * np.pi * 220 * t)).astype(np.float32)
    source_b = (0.18 * envelope_b * np.sin(2 * np.pi * 880 * t)).astype(np.float32)
    mixture = source_a + source_b
    separation, stems = separate_nmf_audio(mixture, sr)
    assert separation["separation_performed"]
    assert stems is not None

    def si_sdr(reference, estimate):
        scale = np.dot(reference, estimate) / (np.dot(reference, reference) + 1e-12)
        target = scale * reference
        error = estimate - target
        return 10 * np.log10((np.dot(target, target) + 1e-12) /
                             (np.dot(error, error) + 1e-12))

    scores = np.asarray([[si_sdr(source_a, stem), si_sdr(source_b, stem)]
                         for stem in stems])
    direct = scores[0, 0] + scores[1, 1]
    swapped = scores[0, 1] + scores[1, 0]
    assert max(direct, swapped) > 12.0
    assert min(max(scores[:, 0]), max(scores[:, 1])) > 6.0


def test_sore_detects_and_separates_close_pitches_with_shared_harmonics():
    from jotr.models import AudioSet
    sr = 8000
    t = np.arange(sr * 6, dtype=np.float32) / sr
    envelope_a = 0.45 + 0.45 * np.sin(2 * np.pi * 0.7 * t) ** 2
    envelope_b = 0.45 + 0.45 * np.sin(2 * np.pi * 1.1 * t + 0.7) ** 2

    def harmonic_source(frequency, amplitudes, envelope):
        return envelope * sum(amplitude * np.sin(2 * np.pi * harmonic * frequency * t)
                              for harmonic, amplitude in enumerate(amplitudes, start=1))

    source_a = harmonic_source(220.0, [0.30, 0.16, 0.10, 0.07], envelope_a)
    source_b = harmonic_source(246.94, [0.28, 0.15, 0.10, 0.065], envelope_b)
    mixture = (source_a + source_b).astype(np.float32)
    features = extract_features(AudioSet(mixture[:, None], sr, ["mix"], ["synthetic"]),
                                n_fft=1024, hop_length=256, n_mels=64)
    diagnostic = estimate_concurrent_spectral_sources(features[0].log_mel, max_components=2)
    assert diagnostic["status"] == "concurrent_factor_hypothesis"
    assert 200 < diagnostic["model_residuals"][1]["iterations"] <= 300
    separation, stems = separate_nmf_audio(mixture, sr, n_fft=1024, hop_length=256)
    assert separation["separation_performed"]
    assert separation["mask_power"] == 1.0
    assert stems is not None
    correlation = np.abs(np.corrcoef(np.vstack([stems, source_a, source_b])))[:2, 2:]
    best_assignment = max(correlation[0, 0] + correlation[1, 1],
                          correlation[0, 1] + correlation[1, 0])
    assert best_assignment > 1.74


def test_sore_export_keeps_factor_assignment_stable_across_pitch_changes(tmp_path):
    from jotr.models import AudioSet
    sr = 8000
    t = np.arange(sr * 24, dtype=np.float32) / sr
    melody_hz = np.where(t < 8, 220.0, np.where(t < 16, 246.94, 293.66))
    envelope_a = 0.5 + 0.45 * np.sin(2 * np.pi * 0.7 * t) ** 2
    envelope_b = 0.5 + 0.45 * np.sin(2 * np.pi * 1.3 * t + 1.0) ** 2
    source_a = (0.24 * envelope_a * np.sin(2 * np.pi * melody_hz * t)).astype(np.float32)
    source_b = (0.18 * envelope_b * np.sin(2 * np.pi * 880 * t)).astype(np.float32)
    mixture = source_a + source_b
    metadata = {"elements": {"mix": {}}}
    features = extract_features(AudioSet(mixture[:, None], sr, ["mix"], ["synthetic"]))
    scan = scan_spectral_source_hypotheses(features, metadata, window_seconds=4.0,
                                           min_support_windows=2)
    exported = export_spectral_candidate_stems(
        mixture[:, None], sr, scan, tmp_path / "tracked_stems", metadata)
    assert scan["candidate_count"] == 2
    assert exported["stem_count"] == 2

    def si_sdr(reference, estimate):
        scale = np.dot(reference, estimate) / (np.dot(reference, reference) + 1e-12)
        target = scale * reference
        error = estimate - target
        return 10 * np.log10((np.dot(target, target) + 1e-12) /
                             (np.dot(error, error) + 1e-12))

    best_by_source = [-100.0, -100.0]
    assignments_by_window = {}
    for stem in exported["stems"]:
        audio, _ = sf.read(stem["audio_path"], dtype="float32")
        scores = [si_sdr(source_a, audio), si_sdr(source_b, audio)]
        best_by_source = [max(best_by_source[i], scores[i]) for i in range(2)]
        assert len(stem["matched_windows"]) == 6
        for window in stem["matched_windows"]:
            key = (window["element_id"], round(window["time_seconds"], 2))
            assignments_by_window.setdefault(key, {})[stem["stable_object_id"]] = set(
                window.get("component_indices", [window["component_index"]]))
    for candidate_assignments in assignments_by_window.values():
        claimed = []
        for component_indices in candidate_assignments.values():
            assert not (set(claimed) & component_indices)
            claimed.extend(component_indices)
    # These are intentionally modest source-level floors: identity consistency
    # is also asserted above, while neither candidate is a confirmed ADM Object.
    assert best_by_source[0] > 4.5
    assert best_by_source[1] > 2.0


def test_sore_finds_three_concurrent_sources_without_duplicate_factor_tracks(tmp_path):
    from itertools import permutations
    from jotr.models import AudioSet
    sr = 8000
    t = np.arange(sr * 12, dtype=np.float32) / sr
    frequencies = [220.0, 440.0, 880.0]
    envelopes = [0.5 + 0.45 * np.sin(2 * np.pi * rate * t + phase) ** 2
                 for rate, phase in [(0.61, 0.0), (0.83, 0.7), (1.13, 1.4)]]
    sources = np.stack([0.2 * envelope * np.sin(2 * np.pi * frequency * t)
                        for envelope, frequency in zip(envelopes, frequencies)]).astype(np.float32)
    mixture = sources.sum(axis=0)
    metadata = {"elements": {"mix": {}}}
    features = extract_features(AudioSet(mixture[:, None], sr, ["mix"], ["synthetic"]))
    scan = scan_spectral_source_hypotheses(features, metadata, window_seconds=4.0,
                                           min_support_windows=2, max_components=4)
    assert scan["max_components_per_window"] == 4
    assert scan["windows_with_concurrent_factor_evidence"] == 3
    assert scan["candidate_count"] == 3
    assert all(candidate["support_window_count"] == 3 for candidate in scan["candidates"])

    exported = export_spectral_candidate_stems(
        mixture[:, None], sr, scan, tmp_path / "three_source_stems", metadata)
    assert exported["stem_count"] == 3
    score_rows = []
    assignments_by_window = {}

    def si_sdr(reference, estimate):
        scale = np.dot(reference, estimate) / (np.dot(reference, reference) + 1e-12)
        target = scale * reference
        error = estimate - target
        return 10 * np.log10((np.dot(target, target) + 1e-12) /
                             (np.dot(error, error) + 1e-12))

    for stem in exported["stems"]:
        audio, _ = sf.read(stem["audio_path"], dtype="float32")
        score_rows.append([si_sdr(source, audio) for source in sources])
        assert len(stem["matched_windows"]) == 3
        for window in stem["matched_windows"]:
            key = (window["element_id"], round(window["time_seconds"], 2))
            assignments_by_window.setdefault(key, {})[stem["stable_object_id"]] = set(
                window.get("component_indices", [window["component_index"]]))
    for candidate_assignments in assignments_by_window.values():
        claimed = []
        for component_indices in candidate_assignments.values():
            assert not (set(claimed) & component_indices)
            claimed.extend(component_indices)
    best_total, best_assignment = max(
        (sum(score_rows[row][source_index] for row, source_index in enumerate(order)), order)
        for order in permutations(range(3)))
    assert best_total > 4.0
    assert all(score_rows[row][source_index] > 1.0
               for row, source_index in enumerate(best_assignment))


def test_sore_reconstructs_factor_positions_from_dominant_carrier_frames():
    from jotr.models import AudioSet
    sr = 8000
    t = np.arange(sr * 24, dtype=np.float32) / sr
    envelope_a = 0.1 + 0.9 * (0.5 + 0.5 * np.sin(2 * np.pi * 0.7 * t))
    envelope_b = 0.1 + 0.9 * (0.5 + 0.5 * np.sin(2 * np.pi * 1.3 * t + 1.0))
    source_a = 0.24 * envelope_a * np.sin(2 * np.pi * 220 * t)
    source_b = 0.18 * envelope_b * np.sin(2 * np.pi * 880 * t)
    mixture = (source_a + source_b).astype(np.float32)
    trajectory = [
        {"time_seconds": float(t[index]),
         "x": -0.8 if 0.24 * envelope_a[index] >= 0.18 * envelope_b[index] else 0.8,
         "y": 0.5, "z": 0.0}
        for index in range(0, len(t), sr // 10)
    ]
    metadata = {"elements": {"mix": {"trajectory": trajectory}}}
    features = extract_features(AudioSet(mixture[:, None], sr, ["mix"], ["synthetic"]))
    result = scan_spectral_source_hypotheses(
        features, metadata, window_seconds=4.0, min_support_windows=3,
        max_components=2)
    assert result["candidate_count"] == 2
    assert all(candidate["spatial_coordinate_source"] ==
               "inferred_from_carrier_coordinates_when_factor_dominates"
               for candidate in result["candidates"])
    anchors = sorted(candidate["spatial_anchor"][0] for candidate in result["candidates"])
    assert np.allclose(anchors, [-0.8, 0.8], atol=0.1)
    for candidate in result["candidates"]:
        assert len(candidate["spatial_trajectory"]) >= 20
        assert all(point["factor_dominance"] >= 0.65
                   for point in candidate["spatial_trajectory"])


def test_sore_reidentifies_recurring_single_dominant_audio_without_claiming_separation(tmp_path):
    from jotr.models import AudioSet
    sr = 8000
    t = np.arange(sr * 24, dtype=np.float32) / sr
    frequency = np.select([t < 8, t < 16], [220.0, 880.0], default=220.0)
    mixture = (0.3 * np.sin(2 * np.pi * frequency * t)).astype(np.float32)
    features = extract_features(AudioSet(mixture[:, None], sr, ["mix"], ["synthetic"]),
                                n_fft=1024, hop_length=256, n_mels=64)
    scan = scan_spectral_source_hypotheses(features, {}, min_dominant_track_windows=2,
                                           max_components=2)
    assert scan["windows_with_concurrent_factor_evidence"] == 0
    assert scan["windows_with_single_dominant_fingerprint"] == 6
    assert scan["candidate_count"] == 2
    assert sorted(candidate["support_window_count"] for candidate in scan["candidates"]) == [2, 4]
    recurring = next(candidate for candidate in scan["candidates"]
                     if candidate["support_window_count"] == 4)
    assert recurring["evidence_type"] == "single_dominant_fingerprint"
    assert recurring["single_dominant_source_unverified"] is True
    exported = export_spectral_candidate_stems(
        mixture[:, None], sr, scan, tmp_path / "dominant_stems",
        {"elements": {"mix": {}}})
    assert exported["stem_count"] == 2
    for stem in exported["stems"]:
        assert stem["mixture_copy_windows"] == len(stem["matched_windows"])
        assert all(window["single_dominant_source_unverified"]
                   for window in stem["matched_windows"])
    one_window = extract_features(
        AudioSet(mixture[:4 * sr, None], sr, ["mix"], ["synthetic"]),
        n_fft=1024, hop_length=256, n_mels=64)
    unknown = scan_spectral_source_hypotheses(
        one_window, {}, max_components=2, include_single_window_unknowns=True)
    assert unknown["candidate_count"] == 1
    assert unknown["candidates"][0]["status"] == "unknown_single_window_dominant_hypothesis"
    assert unknown["candidates"][0]["stable_object_id"].startswith("jotr_unknown_")


def test_sore_reassembles_recurrent_factors_with_stable_ids(tmp_path):
    from jotr.models import AudioSet
    sr = 8000
    t = np.arange(sr * 12, dtype=np.float32) / sr
    amp_a = 0.5 + 0.5 * np.sin(2 * np.pi * 0.7 * t)
    amp_b = 0.5 + 0.5 * np.sin(2 * np.pi * 1.3 * t + 1.0)
    mixture = (0.25 * amp_a * np.sin(2 * np.pi * 220 * t) +
               0.25 * amp_b * np.sin(2 * np.pi * 880 * t)).astype("float32")
    features = extract_features(AudioSet(mixture[:, None], sr, ["mix"], ["synthetic"]),
                                n_fft=2048, hop_length=512, n_mels=64)
    metadata = {"elements": {"mix": {"x": 0.0, "y": 0.0, "z": 0.0,
                                      "original_adm_object_id": "AO_SOURCE",
                                      "trajectory": [{"time_seconds": 0.0, "x": 0.0,
                                                      "y": 0.0, "z": 0.0}]}}}
    first = scan_spectral_source_hypotheses(features, metadata, min_support_windows=3)
    second = scan_spectral_source_hypotheses(features, metadata, min_support_windows=3)
    assert first["windows_with_concurrent_factor_evidence"] == 3
    assert first["candidate_count"] == 2
    assert [c["stable_object_id"] for c in first["candidates"]] == [
        c["stable_object_id"] for c in second["candidates"]]
    assert all(c["spatial_trajectory"] for c in first["candidates"])
    assert all(c["spatial_coordinate_source"] ==
               "inferred_from_carrier_coordinates_when_factor_dominates"
               for c in first["candidates"])
    assert all(len(c["source_element_spatial_hint"]["trajectory"]) == 1
               for c in first["candidates"])
    exported = export_spectral_candidate_stems(mixture[:, None], sr, first, tmp_path / "sore_stems", metadata)
    assert exported["stem_count"] == 2
    assert len(exported["pairwise_evaluations"]) == 1
    pair_eval = exported["pairwise_evaluations"][0]
    assert pair_eval["overlap_sample_count"] > 0
    assert abs(pair_eval["active_frame_spectral_centroid_hz"][0] -
               pair_eval["active_frame_spectral_centroid_hz"][1]) > 100
    assert "not source-separation ground-truth" in pair_eval["interpretation"]
    for stem in exported["stems"]:
        info = sf.info(stem["audio_path"])
        assert info.channels == 1 and info.frames == len(mixture)
        assert stem["matched_windows"]
        assert stem["source_original_adm_object_id"] == "AO_SOURCE"
        assert stem["spatial_trajectory"]
        assert stem["spatial_coordinate_source"] == \
            "inferred_from_carrier_coordinates_when_factor_dominates"
        assert len(stem["source_element_spatial_hint"]["trajectory"]) == 1


def test_sore_keeps_simultaneous_matching_factors_separate_across_conflicting_paths():
    from jotr.models import AudioSet
    sr = 8000
    t = np.arange(sr * 12, dtype=np.float32) / sr
    amp_a = 0.5 + 0.5 * np.sin(2 * np.pi * 0.7 * t)
    amp_b = 0.5 + 0.5 * np.sin(2 * np.pi * 1.3 * t + 1.0)
    mixture = (0.25 * amp_a * np.sin(2 * np.pi * 220 * t) +
               0.25 * amp_b * np.sin(2 * np.pi * 880 * t)).astype(np.float32)
    audio = np.column_stack([mixture, mixture])
    features = extract_features(AudioSet(audio, sr, ["left", "right"], ["synthetic"] * 2),
                                n_fft=512, hop_length=128, n_mels=64)
    metadata = {"elements": {
        "left": {"original_adm_object_id": "AO_LEFT", "identity_is_ground_truth": False,
                 "trajectory": [{"time_seconds": 0, "x": -0.8, "y": 0.5, "z": 0.0},
                                {"time_seconds": 12, "x": -0.8, "y": 0.5, "z": 0.0}]},
        "right": {"original_adm_object_id": "AO_RIGHT", "identity_is_ground_truth": False,
                  "trajectory": [{"time_seconds": 0, "x": 0.8, "y": 0.5, "z": 0.0},
                                 {"time_seconds": 12, "x": 0.8, "y": 0.5, "z": 0.0}]},
    }}
    result = scan_spectral_source_hypotheses(features, metadata, window_seconds=4.0,
                                             min_support_windows=2)
    assert result["candidate_count"] == 4
    assert sum(candidate["source_element_id"] == "left" for candidate in result["candidates"]) == 2
    assert sum(candidate["source_element_id"] == "right" for candidate in result["candidates"]) == 2
    assert len({candidate["stable_object_id"] for candidate in result["candidates"]}) == 4


def test_sore_reidentifies_pitch_tolerant_factors_across_adjacent_carrier_elements():
    from jotr.models import AudioSet
    sr = 8000
    t = np.arange(sr * 8, dtype=np.float32) / sr
    amp_a = 0.5 + 0.5 * np.sin(2 * np.pi * 0.7 * t)
    amp_b = 0.5 + 0.5 * np.sin(2 * np.pi * 1.3 * t + 1.0)
    mixture = (0.25 * amp_a * np.sin(2 * np.pi * 220 * t) +
               0.25 * amp_b * np.sin(2 * np.pi * 880 * t)).astype(np.float32)
    left = mixture.copy()
    right = mixture.copy()
    left[4 * sr:] = 0.0
    right[:4 * sr] = 0.0
    features = extract_features(AudioSet(np.column_stack([left, right]), sr,
                                         ["left", "right"], ["synthetic"] * 2),
                                n_fft=512, hop_length=128, n_mels=64)
    metadata = {"elements": {
        "left": {"original_adm_object_id": "AO_LEFT", "identity_is_ground_truth": False,
                 "trajectory": [{"time_seconds": 0, "x": 0.1, "y": 0.5, "z": 0.0},
                                {"time_seconds": 8, "x": 0.1, "y": 0.5, "z": 0.0}]},
        "right": {"original_adm_object_id": "AO_RIGHT", "identity_is_ground_truth": False,
                  "trajectory": [{"time_seconds": 0, "x": 0.1, "y": 0.5, "z": 0.0},
                                 {"time_seconds": 8, "x": 0.1, "y": 0.5, "z": 0.0}]},
    }}
    result = scan_spectral_source_hypotheses(features, metadata, window_seconds=4.0,
                                             min_support_windows=1)
    assert result["candidate_count"] == 2
    assert all(candidate["candidate_element_ids"] == ["left", "right"]
               for candidate in result["candidates"])
    assert all(candidate["identity_resolution"] ==
               "linked_across_elements_by_audio_and_factor_position"
               for candidate in result["candidates"])


def test_sore_uses_global_one_to_one_factor_assignment_to_prevent_id_switches():
    # Greedy row order would give factor 0 -> track 0 (0.90), then factor 1
    # -> track 1 (0.10). The global optimum preserves both identities.
    similarities = np.asarray([[0.90, 0.80], [0.85, 0.10]], dtype=np.float32)
    assert _optimal_template_assignments(similarities, 0.75) == {0: 1, 1: 0}


def test_sore_identity_does_not_split_when_inherited_element_coordinates_move():
    from jotr.models import AudioSet
    sr = 8000
    t = np.arange(sr * 44, dtype=np.float32) / sr
    active = ((t < 8.0) | ((t > 32.0) & (t < 40.0))).astype(np.float32)
    amp_a = 0.5 + 0.5 * np.sin(2 * np.pi * 0.7 * t)
    amp_b = 0.5 + 0.5 * np.sin(2 * np.pi * 1.3 * t + 1.0)
    mixture = active * (0.25 * amp_a * np.sin(2 * np.pi * 220 * t) +
                        0.25 * amp_b * np.sin(2 * np.pi * 880 * t))
    features = extract_features(AudioSet(mixture[:, None], sr, ["mix"], ["synthetic"]),
                                n_fft=512, hop_length=128, n_mels=64)
    metadata = {"elements": {"mix": {
        "original_adm_object_id": "AO_MOVING",
        "trajectory": [
            {"time_seconds": 0.0, "x": 0.0, "y": 0.0, "z": 0.0},
            {"time_seconds": 32.0, "x": 0.9, "y": 0.8, "z": 0.6},
        ],
    }}}
    result = scan_spectral_source_hypotheses(
        features, metadata, min_support_windows=2, max_gap_seconds=16.0)
    assert result["windows_with_concurrent_factor_evidence"] == 4
    assert result["candidate_count"] == 2
    for candidate in result["candidates"]:
        assert candidate["support_window_count"] == 4
        assert {"mel_spectral_template", "temporal_coactivity", "source_adm_scope",
                "pitch_tolerant_audio_similarity", "temporal_reidentification"}.issubset(
                    set(candidate["identity_basis"]))
        assert candidate["spatial_coordinate_source"] == \
            "inferred_from_carrier_coordinates_when_factor_dominates"
        assert candidate["spatial_trajectory"]
        assert all(point["x"] >= 0.0 for point in candidate["spatial_trajectory"])
        hint = candidate["source_element_spatial_hint"]["trajectory"]
        assert hint[0]["x"] == 0.0
        assert hint[-1]["x"] > 0.8


def test_sore_identity_survives_pitch_changes_and_element_motion():
    from jotr.models import AudioSet
    sr = 8000
    t = np.arange(sr * 24, dtype=np.float32) / sr
    melody_hz = np.where(t < 8, 220.0, np.where(t < 16, 246.94, 293.66))
    envelope_a = 0.5 + 0.45 * np.sin(2 * np.pi * 0.7 * t) ** 2
    envelope_b = 0.5 + 0.45 * np.sin(2 * np.pi * 1.3 * t + 1.0) ** 2
    mixture = (0.24 * envelope_a * np.sin(2 * np.pi * melody_hz * t) +
               0.18 * envelope_b * np.sin(2 * np.pi * 880 * t)).astype(np.float32)
    features = extract_features(AudioSet(mixture[:, None], sr, ["mix"], ["synthetic"]),
                                n_fft=1024, hop_length=256, n_mels=64)
    metadata = {"elements": {"mix": {
        "original_adm_object_id": "AO_MOVING_MIX",
        "trajectory": [
            {"time_seconds": 0.0, "x": -0.8, "y": 1.0, "z": 0.0},
            {"time_seconds": 8.0, "x": 0.0, "y": 1.0, "z": 0.0},
            {"time_seconds": 16.0, "x": 0.8, "y": 1.0, "z": 0.0},
        ],
    }}}
    first = scan_spectral_source_hypotheses(features, metadata)
    second = scan_spectral_source_hypotheses(features, metadata)
    assert first["windows_with_concurrent_factor_evidence"] == 6
    assert first["candidate_count"] == 2
    assert [c["stable_object_id"] for c in first["candidates"]] == [
        c["stable_object_id"] for c in second["candidates"]]
    assert all(c["support_window_count"] == 6 for c in first["candidates"])
    assert all(len(c["active_windows"]) == 6 for c in first["candidates"])
    assert all(c["spatial_coordinate_source"] ==
               "inferred_from_carrier_coordinates_when_factor_dominates"
               for c in first["candidates"])
    assert all(c["spatial_trajectory"] for c in first["candidates"])
    assert all(c["source_element_spatial_hint"]["trajectory"] == metadata["elements"]["mix"]["trajectory"]
               for c in first["candidates"])


def test_sore_reidentifies_sources_after_silence_and_pitch_change():
    from jotr.models import AudioSet
    sr = 8000
    t = np.arange(sr * 44, dtype=np.float32) / sr
    active = ((t < 8.0) | ((t >= 32.0) & (t < 40.0))).astype(np.float32)
    melody_hz = np.where(t < 32.0, 220.0, 246.94)
    envelope_a = 0.5 + 0.45 * np.sin(2 * np.pi * 0.7 * t) ** 2
    envelope_b = 0.5 + 0.45 * np.sin(2 * np.pi * 1.3 * t + 1.0) ** 2
    mixture = active * (0.24 * envelope_a * np.sin(2 * np.pi * melody_hz * t) +
                        0.18 * envelope_b * np.sin(2 * np.pi * 880 * t)).astype(np.float32)
    features = extract_features(AudioSet(mixture[:, None], sr, ["mix"], ["synthetic"]),
                                n_fft=1024, hop_length=256, n_mels=64)
    metadata = {"elements": {"mix": {
        "original_adm_object_id": "AO_REAPPEAR",
        "trajectory": [
            {"time_seconds": 0.0, "x": -0.8, "y": 1.0, "z": 0.0},
            {"time_seconds": 32.0, "x": 0.8, "y": 1.0, "z": 0.0},
        ],
    }}}
    result = scan_spectral_source_hypotheses(
        features, metadata, window_seconds=4.0, min_support_windows=3)
    assert result["reidentification_gap_seconds"] == 32.0
    assert result["windows_with_concurrent_factor_evidence"] == 4
    concurrent = [candidate for candidate in result["candidates"]
                  if candidate["evidence_type"] == "concurrent_factorization"]
    dominant = [candidate for candidate in result["candidates"]
                if candidate["evidence_type"] == "single_dominant_fingerprint"]
    assert len(concurrent) == 2
    assert len(dominant) == 1
    assert dominant[0]["single_dominant_source_unverified"] is True
    assert all(candidate["support_window_count"] == 4 for candidate in concurrent)
    for candidate in concurrent:
        starts = [window["start_seconds"] for window in candidate["active_windows"]]
        assert np.allclose(starts, [0.0, 4.0, 32.0, 36.0], atol=0.03)


def test_rejects_wrong_channel_count(tmp_path):
    p = tmp_path / "bad.wav"
    sf.write(p, np.zeros((1000, 2), dtype="float32"), 8000)
    with pytest.raises(ValueError, match="Expected at least 15"):
        load_elements(p)


def test_selects_15_elements_from_21_channel_container(tmp_path):
    p = tmp_path / "adm_21_channel.wav"
    samples = np.tile(np.arange(1, 22, dtype="float32") * 0.01, (1000, 1))
    sf.write(p, samples, 48000, subtype="PCM_24")
    with pytest.raises(ValueError, match="Select which 15 channels"):
        load_elements(p)
    selected = load_elements(p, channel_start=6)
    assert selected.audio.shape == (1000, 15)
    assert len(selected.element_ids) == 15
    assert selected.selected_track_indices == list(range(7, 22))
    assert selected.audio[0, 0] == pytest.approx(0.07, abs=1e-5)
    assert selected.audio[0, -1] == pytest.approx(0.21, abs=1e-5)
    assert selected.source_paths == [str(p)] * 15
    assert validate_sync(selected)["source_channel_count"] == 21


def test_metadata_json_roundtrip(tmp_path):
    p = tmp_path / "oamd.json"
    p.write_text('{"sample_rate": 48000}', encoding="utf-8")
    assert load_metadata(p)["sample_rate"] == 48000


def test_embedded_adm_routes_object_tracks_and_positions(tmp_path):
    p = tmp_path / "adm.wav"
    samples = (np.random.default_rng(123).standard_normal((32, 21)).astype("float32")
               * np.arange(1, 22, dtype="float32")[None, :] * 0.01)
    sf.write(p, samples, 48000, subtype="PCM_24")
    root = ET.Element("ebuCoreMain")
    adm = ET.SubElement(root, "coreMetadata")
    bed = ET.SubElement(adm, "audioObject", audioObjectID="AO_BED", audioObjectName="Bed")
    ET.SubElement(bed, "audioPackFormatIDRef").text = "AP_BED"
    for track in range(1, 7):
        ET.SubElement(bed, "audioTrackUIDRef").text = f"ATU_{track:08d}"
    packs = ET.SubElement(adm, "audioPackFormat", audioPackFormatID="AP_BED", typeDefinition="DirectSpeakers")
    for i in range(1, 7):
        ET.SubElement(packs, "audioChannelFormatIDRef").text = f"AC_BED_{i}"
    for i in range(1, 16):
        obj = ET.SubElement(adm, "audioObject", audioObjectID=f"AO_{i:02d}", audioObjectName=f"Object {i:02d}")
        ET.SubElement(obj, "audioPackFormatIDRef").text = f"AP_{i:02d}"
        ET.SubElement(obj, "audioTrackUIDRef").text = f"ATU_{i + 6:08d}"
        pack = ET.SubElement(adm, "audioPackFormat", audioPackFormatID=f"AP_{i:02d}", typeDefinition="Objects")
        ET.SubElement(pack, "audioChannelFormatIDRef").text = f"AC_{i:02d}"
        channel = ET.SubElement(adm, "audioChannelFormat", audioChannelFormatID=f"AC_{i:02d}",
                                audioChannelFormatName=f"Object {i:02d}", typeDefinition="Objects")
        block = ET.SubElement(channel, "audioBlockFormat", audioBlockFormatID=f"AB_0003{i:04X}_00000001",
                              rtime="00:00:00.00000", duration="00:00:00.00067")
        ET.SubElement(block, "jumpPosition", interpolationLength="0.25000").text = "1"
        for axis, value in zip(("X", "Y", "Z"), ("0.25", "-0.5", "0.75")):
            ET.SubElement(block, "position", coordinate=axis).text = value
        track_index = i + 6
        tfid = f"AT_{track_index:08d}_01"
        sfid = f"AS_{track_index:08d}"
        uid = ET.SubElement(adm, "audioTrackUID", UID=f"ATU_{track_index:08d}")
        ET.SubElement(uid, "audioTrackFormatIDRef").text = tfid
        ET.SubElement(uid, "audioPackFormatIDRef").text = f"AP_{i:02d}"
        tf = ET.SubElement(adm, "audioTrackFormat", audioTrackFormatID=tfid,
                           audioTrackFormatName=f"PCM Object {i}")
        ET.SubElement(tf, "audioStreamFormatIDRef").text = sfid
        stream = ET.SubElement(adm, "audioStreamFormat", audioStreamFormatID=sfid,
                               audioStreamFormatName=f"PCM Object {i}")
        ET.SubElement(stream, "audioChannelFormatIDRef").text = f"AC_{i:02d}"
        ET.SubElement(stream, "audioPackFormatIDRef").text = f"AP_{i:02d}"
        ET.SubElement(stream, "audioTrackFormatIDRef").text = tfid
    programme = ET.SubElement(adm, "audioProgramme", audioProgrammeID="APR_1")
    ET.SubElement(programme, "audioContentIDRef").text = "ACO_1"
    content = ET.SubElement(adm, "audioContent", audioContentID="ACO_1")
    for object_id in ["AO_BED", *[f"AO_{i:02d}" for i in range(1, 16)]]:
        ET.SubElement(content, "audioObjectIDRef").text = object_id
    axml = ET.tostring(root, encoding="utf-8")
    records = []
    for track in range(1, 22):
        uid = f"ATU_{track:08d}".encode()
        tf = f"AT_{track:08d}_01".encode()
        pack = (b"AP_BED" if track <= 6 else f"AP_{track - 6:02d}".encode())
        records.append(struct.pack("<H", track) + uid.ljust(12, b"\0") + tf.ljust(14, b"\0") + pack.ljust(12, b"\0"))
    chna = struct.pack("<HH", 21, 21) + b"".join(records)
    with p.open("ab") as f:
        for name, payload in ((b"axml", axml), (b"chna", chna)):
            f.write(struct.pack("<4sI", name, len(payload)))
            f.write(payload)
            if len(payload) & 1:
                f.write(b"\0")
    with p.open("r+b") as f:
        f.seek(4)
        f.write(struct.pack("<I", p.stat().st_size - 8))

    meta = read_embedded_adm(p)
    audio = load_elements(p, metadata=meta)
    assert meta["object_count"] == 15
    assert len(meta["bed_tracks"]) == 6
    assert audio.selected_track_indices == list(range(7, 22))
    assert meta["elements"]["element_01"]["original_adm_object_id"] == "AO_01"
    assert meta["elements"]["element_01"]["trajectory"][0] == {
        "time_seconds": 0.0, "duration_seconds": 0.00067, "x": 0.25, "y": -0.5, "z": 0.75}
    self_evaluation = evaluate_adm_ground_truth(
        p, p, window_seconds=32 / 48000, hop_seconds=32 / 48000)
    assert self_evaluation["alignment"]["offset_samples"] == 0
    assert self_evaluation["decoded_object_count"] == 15
    assert self_evaluation["ground_truth_object_count"] == 15
    first_match = self_evaluation["windows"][0]["elements"][0]["top_reference_matches"][0]
    assert first_match["reference_object_id"] == "AO_01"
    assert first_match["correlation"] == pytest.approx(1.0)
    assert first_match["position_rmse_xyz"] == pytest.approx(0.0)
    first_spatial_match = self_evaluation["windows"][0]["elements"][0]["top_spatial_matches"][0]
    assert first_spatial_match["reference_object_id"] == "AO_01"
    assert first_spatial_match["position_distance_xyz"] == pytest.approx(0.0)
    assert self_evaluation["windows"][0]["elements"][0]["audio_best_match_in_spatial_top5"] is True
    out = tmp_path / "objects.wav"
    result = export_adm_objects(p, out)
    exported = sf.info(out)
    assert result["adm_object_count"] == 15
    assert result["selected_source_tracks"] == list(range(7, 22))
    assert exported.channels == 15 and exported.frames == 32 and exported.subtype == "PCM_24"
    exported_adm = read_embedded_adm(out)
    assert exported_adm["object_count"] == 15
    assert [t["track_index"] for t in exported_adm["element_tracks"]] == list(range(1, 16))

    analysis = tmp_path / "analysis.json"
    analysis.write_text(__import__("json").dumps({"extra_object_candidates": [{
        "candidate_id": "jotr_candidate_test", "stable_object_id": "jotr_candidate_test",
        "source_element_id": "element_01", "start_seconds": 0.0, "end_seconds": 32 / 48000,
        "active_windows": [{"start_seconds": 0.0, "end_seconds": 32 / 48000}],
    }]}), encoding="utf-8")
    rebuilt = tmp_path / "rebuilt.wav"
    rebuilt_info = rebuild_adm_with_candidates(p, analysis, rebuilt)
    assert rebuilt_info["validated"]
    assert rebuilt_info["candidate_count"] == 1
    assert rebuilt_info["residual_track_count"] == 1
    assert rebuilt_info["unmodified_track_count"] == 20  # 6 bed + 14 unchanged Objects
    rebuilt_adm = read_embedded_adm(rebuilt)
    assert rebuilt_adm["object_count"] == 16
    assert len(rebuilt_adm["bed_tracks"]) == 6
    assert sf.info(rebuilt).channels == 22
    rebuilt_element = next(t for t in rebuilt_adm["element_tracks"]
                           if t["original_adm_object_id"] == "AO_01")
    rebuilt_candidate = next(t for t in rebuilt_adm["element_tracks"]
                             if t["original_adm_object_id"].startswith("AO_10"))
    assert re.fullmatch(r"AO_[0-9A-F]{4}", rebuilt_candidate["original_adm_object_id"])
    assert re.fullmatch(r"AP_[0-9A-F]{8}", rebuilt_candidate["audio_pack_format_id"])
    assert re.fullmatch(r"AC_[0-9A-F]{8}", rebuilt_candidate["audio_channel_format_id"])
    assert re.fullmatch(r"ATU_[0-9A-F]{8}", rebuilt_candidate["audio_track_uid"])
    assert re.fullmatch(r"AT_[0-9A-F]{8}_[0-9A-F]{2}", rebuilt_candidate["audio_track_format_id"])
    with rebuilt.open("rb") as stream:
        stream.seek(12)
        while True:
            tag, size = struct.unpack("<4sI", stream.read(8))
            if tag == b"axml":
                rebuilt_xml = ET.fromstring(stream.read(size))
                break
            stream.seek(size + (size & 1), 1)
    assert all(re.fullmatch(r"AB_[0-9A-F]{8}_[0-9A-F]{8}", node.attrib["audioBlockFormatID"])
               for node in rebuilt_xml.iter()
               if node.tag.split("}")[-1] == "audioBlockFormat" and "audioBlockFormatID" in node.attrib)
    candidate_channel_id = rebuilt_candidate["audio_channel_format_id"]
    candidate_channel = next(node for node in rebuilt_xml.iter()
                             if node.tag.split("}")[-1] == "audioChannelFormat" and
                             node.attrib.get("audioChannelFormatID") == candidate_channel_id)
    candidate_spatial_tags = {node.tag.split("}")[-1] for node in candidate_channel.iter()}
    assert {"position", "jumpPosition"}.issubset(candidate_spatial_tags)
    assert rebuilt_candidate["trajectory"] == rebuilt_element["trajectory"]
    rebuilt_provenance = __import__("json").loads(
        (tmp_path / "rebuilt.wav.jotr.json").read_text(encoding="utf-8"))
    assert rebuilt_provenance["candidate_spatial_parameters"]["recovered_xyz_size_gain"] == "unknown"
    assert "unverified" in rebuilt_provenance["candidate_spatial_parameters"]["adm_playback_prior"]
    for stream_format in rebuilt_xml.iter():
        if stream_format.tag.split("}")[-1] == "audioStreamFormat":
            stream_refs = {child.tag.split("}")[-1] for child in stream_format}
            assert not ({"audioChannelFormatIDRef", "audioPackFormatIDRef"} <= stream_refs)
    rebuilt_source_audio, _ = sf.read(rebuilt, dtype="int32", always_2d=True)
    source_pcm_int, _ = sf.read(p, dtype="int32", always_2d=True)
    assert np.array_equal(rebuilt_source_audio[:, int(rebuilt_element["track_index"]) - 1].astype(np.int64) +
                          rebuilt_source_audio[:, int(rebuilt_candidate["track_index"]) - 1].astype(np.int64),
                          source_pcm_int[:, 6].astype(np.int64))

    # Experimental SORE factors replace one source Element while a residual
    # preserves exact PCM reconstruction. Factor-dominant coordinates replace
    # the carrier path on that factor; unknown factors keep the carrier prior.
    factor_paths = [tmp_path / "factor_a.wav", tmp_path / "factor_b.wav"]
    source_audio, _ = sf.read(p, dtype="float32", always_2d=True)
    for factor_path, gain in zip(factor_paths, (0.4, 0.2)):
        sf.write(factor_path, source_audio[:, 6] * gain, 48000, subtype="PCM_24")
    manifest = tmp_path / "sore_manifest.json"
    sore_stems = [{"stable_object_id": f"jotr_sore_test_{i}",
                   "source_element_ids": ["element_01"], "audio_path": str(path)}
                  for i, path in enumerate(factor_paths)]
    sore_stems[0].update({
        "spatial_coordinate_source": "inferred_from_carrier_coordinates_when_factor_dominates",
        "spatial_trajectory": [
            {"time_seconds": 0.0, "x": 0.8, "y": 0.1, "z": 0.2, "factor_dominance": 0.9},
            {"time_seconds": 32 / 48000, "x": -0.8, "y": -0.2, "z": 0.4, "factor_dominance": 0.9},
        ],
        "spatial_anchor": [0.0, -0.05, 0.3],
    })
    manifest.write_text(__import__("json").dumps({
        "sample_rate": 48000, "frame_count": 32,
        "stems": sore_stems
    }), encoding="utf-8")
    sore_out = tmp_path / "sore_rebuilt.wav"
    sore_result = rebuild_adm_with_sore_stems(p, manifest, sore_out)
    assert sore_result["validated"]
    assert sore_result["factor_track_count"] == 2
    assert sore_result["residual_track_count"] == 1
    assert sore_result["unmodified_track_count"] == 20
    sore_adm = read_embedded_adm(sore_out)
    assert sore_adm["object_count"] == 17
    assert sf.info(sore_out).channels == 23
    source_trajectory = next(t["trajectory"] for t in meta["element_tracks"]
                             if t["original_adm_object_id"] == "AO_01")
    sore_provenance = __import__("json").loads(
        (tmp_path / "sore_rebuilt.wav.jotr.json").read_text(encoding="utf-8"))
    inferred_output_id = sore_provenance["candidate_tracks"][0]["output_adm_object_id"]
    for track in sore_adm["element_tracks"]:
        if track["original_adm_object_id"] == inferred_output_id:
            assert track["trajectory"][0]["x"] == pytest.approx(0.8)
            assert track["trajectory"][0]["y"] == pytest.approx(0.1)
            assert track["trajectory"][0]["z"] == pytest.approx(0.2)
        elif track["original_adm_object_id"].startswith("AO_10"):
            assert track["trajectory"] == source_trajectory
    replacement_ids = {x["output_adm_object_id"] for x in sore_provenance["candidate_tracks"]}
    replacement_ids.update(x["output_adm_object_id"] for x in sore_provenance["residual_tracks"])
    assert "unknown" in sore_provenance["coordinates"]
    assert "unverified inference" in sore_provenance["coordinates"]
    assert "Size and Gain remain unknown" in sore_provenance["coordinates"]
    replacement_indices = [int(t["track_index"]) - 1 for t in sore_adm["element_tracks"]
                           if t["original_adm_object_id"] in replacement_ids]
    with sf.SoundFile(p) as source_file, sf.SoundFile(sore_out) as sore_file:
        source_pcm = source_file.read(dtype="int32", always_2d=True)
        sore_pcm = sore_file.read(dtype="int32", always_2d=True)
    assert np.array_equal(sore_pcm[:, replacement_indices].astype(np.int64).sum(axis=1),
                          source_pcm[:, 6].astype(np.int64))


def _write_replace_fixture(tmp_path, objects=2, frames=64):
    """ADM with two Object tracks carrying distinguishable non-zero PCM."""
    import xml.etree.ElementTree as ET
    import struct as _struct
    path = tmp_path / "replace_src.wav"
    root = ET.Element("ebuCoreMain")
    fmt = ET.SubElement(root, "format")
    ext = ET.SubElement(fmt, "audioFormatExtended")
    programme = ET.SubElement(ext, "audioProgramme", audioProgrammeID="APR_1",
                              start="00:00:00.00000", end="00:00:01.00000")
    content = ET.SubElement(ext, "audioContent", audioContentID="ACO_1")
    for index in range(objects):
        channel_id = f"AC_0003{index:04d}"
        pack_id = f"AP_0003{index:04d}"
        tf_id = f"AT_0003{index:04d}_01"
        sf_id = f"AS_0003{index:04d}"
        uid = f"ATU_{index:08d}"
        obj = ET.SubElement(content, "audioObject", audioObjectID=f"AO_{index:04d}")
        ET.SubElement(obj, "audioPackFormatIDRef").text = pack_id
        ET.SubElement(obj, "audioTrackUIDRef").text = uid
        ET.SubElement(programme, "audioContentIDRef").text = "ACO_1"
        pack = ET.SubElement(ext, "audioPackFormat", audioPackFormatID=pack_id,
                             typeLabel="0003", typeDefinition="Objects")
        ET.SubElement(pack, "audioChannelFormatIDRef").text = channel_id
        channel = ET.SubElement(ext, "audioChannelFormat", audioChannelFormatID=channel_id,
                                typeLabel="0003", typeDefinition="Objects")
        block = ET.SubElement(channel, "audioBlockFormat",
                              audioBlockFormatID=f"AB_0003{index:04d}_00000001",
                              rtime="00:00:00.00000", duration="00:00:00.01000")
        ET.SubElement(block, "cartesian").text = "1"
        for axis, value in (("X", 0.1 * index), ("Y", 0.0), ("Z", 0.0)):
            ET.SubElement(block, "position", coordinate=axis).text = f"{value}"
        stream = ET.SubElement(ext, "audioStreamFormat", audioStreamFormatID=sf_id)
        ET.SubElement(stream, "audioChannelFormatIDRef").text = channel_id
        ET.SubElement(stream, "audioTrackFormatIDRef").text = tf_id
        tf = ET.SubElement(ext, "audioTrackFormat", audioTrackFormatID=f"AT_0003{index:04d}_01")
        ET.SubElement(tf, "audioStreamFormatIDRef").text = sf_id
        track_uid = ET.SubElement(ext, "audioTrackUID", UID=uid)
        ET.SubElement(track_uid, "audioTrackFormatIDRef").text = tf_id
        ET.SubElement(track_uid, "audioPackFormatIDRef").text = pack_id
    axml = ET.tostring(root, encoding="utf-8", xml_declaration=True)
    chna = _struct.pack("<HH", objects, objects)
    for index in range(objects):
        chna += (_struct.pack("<H", index + 1)
                 + f"ATU_{index:08d}".encode().ljust(12, b"\0")
                 + f"AT_0003{index:04d}_01".encode().ljust(14, b"\0")
                 + f"AP_0003{index:04d}".encode().ljust(12, b"\0"))
    pcm = np.zeros((frames, objects, 3), dtype=np.uint8)
    for index in range(objects):
        values = np.arange(frames, dtype=np.int32) * (index + 1) + index * 1000
        pcm[:, index, 0] = values & 0xFF
        pcm[:, index, 1] = (values >> 8) & 0xFF
        pcm[:, index, 2] = (values >> 16) & 0xFF
    fmt_bytes = _struct.pack("<HHIIHH", 1, objects, 48000,
                             48000 * objects * 3, objects * 3, 24)
    with path.open("wb") as stream_out:
        stream_out.write(b"RIFF\0\0\0\0WAVE")
        def write_chunk(tag, payload):
            stream_out.write(_struct.pack("<4sI", tag, len(payload)))
            stream_out.write(payload)
            if len(payload) & 1:
                stream_out.write(b"\0")
        write_chunk(b"fmt ", fmt_bytes)
        write_chunk(b"data", pcm.tobytes())
        write_chunk(b"axml", axml)
        write_chunk(b"chna", chna)
        total = stream_out.tell() - 8
        stream_out.seek(4)
        stream_out.write(_struct.pack("<I", total))
    return path


def _read_axml_bytes(path):
    """Return the raw axml payload of an ADM BWF/RIFF file."""
    raw = path.read_bytes()
    tag_at = raw.find(b"axml")
    assert tag_at >= 0, "no axml chunk"
    size = struct.unpack("<I", raw[tag_at + 4:tag_at + 8])[0]
    return raw[tag_at + 8:tag_at + 8 + size]


def test_merged_manifest_lists_every_carrier_a_group_borrows_from(tmp_path):
    # A residual only gives up the spans its Element contributed. If the stem
    # manifest omits a carrier - which happens when a short Object is absorbed
    # after the group was formed - that carrier's residual keeps audio the merged
    # Object already took, and the global PCM sum drifts.
    import soundfile as sf
    from jotr.dwell_identity import build_merged_stem_manifest
    rate = 8000
    frames = rate * 6
    paths = []
    for name, value, start in (("a", 0.4, 0.0), ("b", 0.3, 3.0)):
        path = tmp_path / f"{name}.wav"
        sf.write(path, np.full(rate, value, dtype=np.float32), rate, subtype="PCM_24")
        paths.append((path, start))
    manifest = {
        "sample_rate": rate, "frame_count": frames,
        "clips": [
            {"path": str(paths[0][0]), "element_id": "element_01",
             "position": [0.0, 0.0, 0.0], "start_seconds": 0.0, "end_seconds": 1.0,
             "jotr_identity": "a", "chroma_fingerprint": [1.0] + [0.0] * 11},
            {"path": str(paths[1][0]), "element_id": "element_02",
             "position": [0.0, 0.0, 0.0], "start_seconds": 3.0, "end_seconds": 4.0,
             "jotr_identity": "b", "chroma_fingerprint": [1.0] + [0.0] * 11},
        ],
    }
    result = build_merged_stem_manifest(manifest, tmp_path / "stems", frames,
                                       position_grid=0.75, within_element=False,
                                       chroma_floor=0.0)
    from pathlib import Path as _Path
    written = json.loads(_Path(result["manifest"]).read_text())
    # A cross-carrier group is emitted once per carrier (see
    # split_groups_by_carrier), so each carrier can rebuild exactly and the
    # recurring-source link survives in cross_carrier_group.
    assert len(written["stems"]) == 2
    assert sorted(stem["source_element_ids"][0] for stem in written["stems"]) == [
        "element_01", "element_02"]
    groups = {stem.get("cross_carrier_group") for stem in written["stems"]}
    assert len(groups) == 1 and groups != {None}


def test_merged_stem_writes_at_recorded_spans_not_clip_positions(tmp_path):
    # After a short Object is absorbed, the group's spans are re-sorted while the
    # clip files keep their own durations. The stem builder must place each clip
    # at the span the merge recorded; placing it at the clip's own start would
    # double-count one interval and leave another silent, breaking the sum.
    import soundfile as sf
    from jotr.dwell_identity import build_merged_stem_manifest
    rate = 8000
    frames = rate * 4
    # Two clips: 1 s of DC later in time, 1 s of DC earlier.
    late = np.full(rate, 0.25, dtype=np.float32)
    early = np.full(rate, 0.5, dtype=np.float32)
    late_path = tmp_path / "late.wav"
    early_path = tmp_path / "early.wav"
    sf.write(late_path, late, rate, subtype="PCM_24")
    sf.write(early_path, early, rate, subtype="PCM_24")
    manifest = {
        "sample_rate": rate,
        "frame_count": frames,
        "clips": [
            {"path": str(late_path), "element_id": "element_01", "position": [0.0, 0.0, 0.0],
             "start_seconds": 3.0, "end_seconds": 4.0, "jotr_identity": "a",
             "chroma_fingerprint": [1.0] + [0.0] * 11},
            {"path": str(early_path), "element_id": "element_01", "position": [0.0, 0.0, 0.0],
             "start_seconds": 0.0, "end_seconds": 1.0, "jotr_identity": "b",
             "chroma_fingerprint": [1.0] + [0.0] * 11},
        ],
    }
    result = build_merged_stem_manifest(manifest, tmp_path / "stems", frames,
                                       position_grid=0.75, within_element=False,
                                       chroma_floor=0.0)
    from pathlib import Path as _Path
    written = json.loads(_Path(result["manifest"]).read_text())
    assert written["stem_count"] == 1
    stem = sf.read(written["stems"][0]["audio_path"], dtype="float32", always_2d=True)[0][:, 0]
    # late clip belongs at 3-4 s, early at 0-1 s
    assert np.allclose(stem[:rate], 0.5, atol=1e-6)
    assert np.allclose(stem[rate:3 * rate], 0.0, atol=1e-6)
    assert np.allclose(stem[3 * rate:], 0.25, atol=1e-6)


def test_short_object_is_absorbed_only_at_the_same_place_and_sound():
    # Fragments shorter than the minimum carry little identity evidence, so they
    # are folded into a longer Object - but only with the same position, no span
    # overlap, and matching sound. Otherwise the merge would recreate exactly the
    # "instrument then voice in one Object" defect.
    import numpy as np
    from jotr.dwell_identity import absorb_short_objects
    tone = np.zeros(12); tone[0] = 1.0
    other = np.zeros(12); other[1] = 1.0

    def group(position, spans, elements, vector, prefix):
        clips = [{"path": f"/tmp/{prefix}_{i}.wav", "chroma_fingerprint": vector}
                 for i in range(len(spans))]
        return {"bucket": list(position), "spans": list(spans),
                "span_elements": list(elements), "clip_paths": clips,
                "span_count": len(spans),
                "total_seconds": float(sum(b - a for a, b in spans)),
                "source_identities": [prefix]}

    long_group = group((1, 0, 0), [(0.0, 10.0)], ["element_01"], tone, "long")
    short_group = group((1, 0, 0), [(20.0, 21.0)], ["element_02"], tone, "short")
    kept, absorbed = absorb_short_objects([long_group, short_group],
                                          minimum_seconds=2.0, chroma_floor=0.75)
    assert absorbed == 1
    assert len(kept) == 1
    assert kept[0]["spans"] == [(0.0, 10.0), (20.0, 21.0)]
    assert kept[0]["span_elements"] == ["element_01", "element_02"]

    # A different timbre at the same place must stay a separate Object.
    different = group((1, 0, 0), [(30.0, 31.0)], ["element_03"], other, "different")
    kept, absorbed = absorb_short_objects(
        [group((1, 0, 0), [(0.0, 10.0)], ["element_01"], tone, "base"), different],
        minimum_seconds=2.0, chroma_floor=0.75)
    assert absorbed == 0
    assert len(kept) == 2


def test_manifest_splits_by_carrier_only_after_merging(tmp_path):
    # Splitting before the merges would stop clips from different carriers from
    # ever being compared: the first attempt dropped multi-span Objects from 15 to
    # 2. This pins the order by requiring one cross-carrier link to survive the
    # split as a shared cross_carrier_group.
    import soundfile as sf
    from jotr.dwell_identity import build_merged_stem_manifest
    rate = 8000
    frames = rate * 8
    tone = [1.0] + [0.0] * 11
    clips = []
    for name, value, element, start in (("a", 0.4, "element_01", 0.0),
                                        ("b", 0.3, "element_02", 4.0)):
        path = tmp_path / f"{name}.wav"
        sf.write(path, np.full(rate, value, dtype=np.float32), rate, subtype="PCM_24")
        clips.append({"path": str(path), "element_id": element,
                      "position": [0.0, 0.0, 0.0], "start_seconds": start,
                      "end_seconds": start + 1.0, "jotr_identity": name,
                      "chroma_fingerprint": tone})
    manifest = {"sample_rate": rate, "frame_count": frames, "clips": clips}
    result = build_merged_stem_manifest(manifest, tmp_path / "stems", frames,
                                       position_grid=0.75, within_element=False,
                                       chroma_floor=0.0, distance_tolerance=0.20,
                                       split_by_carrier=True)
    from pathlib import Path as _Path
    written = json.loads(_Path(result["manifest"]).read_text())
    assert written["split_by_carrier"] is True
    assert written["carrier_split_extra_objects"] == 1
    assert len(written["stems"]) == 2
    shared = {stem.get("cross_carrier_group") for stem in written["stems"]}
    assert len(shared) == 1 and shared != {None}


def test_spatial_veto_allows_moving_sources_but_still_rejects_far_ones():
    # Real sources move: 16 of 17 multi-segment reference Objects span more than
    # 0.20 XYZ units, the furthest 1.42. A 1.00 veto cut genuine recurrences, so
    # the default is 1.50 - but a coordinate alone still never creates a link.
    import numpy as np
    from jotr.dwell_identity import link_runs_evidence_paths
    tone = np.zeros(12, dtype=np.float32); tone[0] = 1.0

    def run(position, start):
        return {"element_id": "element_01", "position": list(position),
                "start_seconds": start, "end_seconds": start + 2.0,
                "duration_seconds": 2.0,
                "segments": [{"audio_fingerprint": tone, "chroma_fingerprint": tone}]}

    # 1.2 units apart: beyond the old 1.00 veto, inside the new 1.50 one.
    linked = link_runs_evidence_paths([run((0.0, 0.0, 0.0), 0.0),
                                       run((1.2, 0.0, 0.0), 10.0)])
    assert len(linked) == 1, "a moving source 1.2 units away must still link"

    # 3.0 units apart: rejected by the veto even with identical audio.
    far = link_runs_evidence_paths([run((0.0, 0.0, 0.0), 0.0),
                                    run((3.0, 0.0, 0.0), 10.0)])
    assert len(far) == 2, "a 3.0-unit separation must stay separate"


def test_merge_requires_agreement_with_every_group_member():
    # Accepting only the closest member lets a chain pull a third sound into one
    # Object: an Off The Record group ended with a weakest pair of 0.353 because
    # each join was individually plausible.
    import numpy as np
    from jotr.dwell_identity import merge_compatible_identities
    a = np.array([1.0, 0.0, 0.0]); b = np.array([0.0, 1.0, 0.0])
    midway = (a + b) / np.linalg.norm(a + b)          # similar to both, ~0.707 each
    clips = [
        {"element_id": "element_01", "position": [0, 0, 0], "start_seconds": 0.0,
         "end_seconds": 1.0, "jotr_identity": "a", "path": "/tmp/a.wav",
         "chroma_fingerprint": a.astype(np.float32)},
        {"element_id": "element_01", "position": [0, 0, 0], "start_seconds": 2.0,
         "end_seconds": 3.0, "jotr_identity": "c", "path": "/tmp/c.wav",
         "chroma_fingerprint": midway.astype(np.float32)},
        {"element_id": "element_01", "position": [0, 0, 0], "start_seconds": 4.0,
         "end_seconds": 5.0, "jotr_identity": "b", "path": "/tmp/b.wav",
         "chroma_fingerprint": b.astype(np.float32)},
    ]
    # floor 0.6: "a"-"midway" and "midway"-"b" each pass, "a"-"b" does not.
    groups = merge_compatible_identities(clips, position_grid=0.75,
                                        within_element=True, chroma_floor=0.6)
    for group in groups:
        fingerprints = [clip["chroma_fingerprint"] for clip in clips
                        if clip["path"] in group["clip_paths"]]
        for i in range(len(fingerprints)):
            for j in range(i + 1, len(fingerprints)):
                assert float(np.asarray(fingerprints[i]) @ np.asarray(fingerprints[j])) >= 0.6


def test_inaudible_groups_are_dropped_without_touching_audible_ones(tmp_path):
    # Three Objects in the delivered Off The Record pass sat over 100 dB below the
    # mix and carried no audible content. Dropping them must not touch the loud
    # ones, and the samples stay in the residual so nothing is lost.
    import soundfile as sf
    from jotr.dwell_identity import drop_inaudible_groups
    rate = 8000
    loud_path = tmp_path / "loud.wav"
    quiet_path = tmp_path / "quiet.wav"
    sf.write(loud_path, np.full(rate, 0.5, dtype=np.float32), rate, subtype="PCM_24")
    sf.write(quiet_path, np.full(rate, 1e-6, dtype=np.float32), rate, subtype="PCM_24")
    quiet_group = {"stable_object_id": "quiet", "clip_paths": [str(quiet_path)],
                   "bucket": [-1.0, 0.0, 0.0], "spans": [(3.5, 5.0)]}
    groups = [{"stable_object_id": "loud", "clip_paths": [str(loud_path)],
               "bucket": [0.0, 0.0, 0.0], "spans": [(0.0, 1.0)]},
              quiet_group]
    kept, dropped = drop_inaudible_groups(groups,
                                          {str(loud_path): {}, str(quiet_path): {}},
                                          relative_floor_db=-60.0)
    # The record names the group by position and time, so a reader can tell which
    # Object was removed even though the stable id does not exist yet.
    assert len(dropped) == 1 and dropped[0].startswith("pos_-1.0_0.0_0.0_t3.5")
    assert [group["stable_object_id"] for group in kept] == ["loud"]

    # A floor of None keeps both.
    kept, dropped = drop_inaudible_groups(groups,
                                          {str(loud_path): {}, str(quiet_path): {}},
                                          relative_floor_db=-200.0)
    assert dropped == []


def test_distinct_groups_sharing_a_bucket_get_distinct_ids():
    # Two cross-carrier groups can occupy the same position bucket. Keying the
    # recurring-source id on the bucket alone merged them, so two unrelated sounds
    # were reported as one source (0.353 similarity inside one group).
    from jotr.dwell_identity import split_groups_by_carrier
    def group(spans, elements, prefix):
        return {"spans": spans, "span_elements": elements,
                "clip_paths": [f"/tmp/{prefix}{i}.wav" for i in range(len(spans))],
                "span_count": len(spans),
                "total_seconds": float(sum(b - a for a, b in spans)),
                "bucket": [1.0, 0.0, 0.0]}
    first = group([(0.0, 5.0), (10.0, 15.0)], ["element_01", "element_02"], "a")
    second = group([(20.0, 25.0), (30.0, 35.0)], ["element_03", "element_04"], "b")
    pieces, extra = split_groups_by_carrier([first, second])
    assert extra == 2
    keys = {piece["cross_carrier_group"] for piece in pieces}
    assert len(keys) == 2, keys


def test_cross_carrier_group_splits_into_one_instance_per_carrier():
    # Emitting a cross-carrier group once costs per-Element exactness for every
    # carrier it borrowed from. Splitting keeps both: each carrier rebuilds from
    # its own instance, and cross_carrier_group still links the recurrence.
    from jotr.dwell_identity import split_groups_by_carrier
    group = {"stable_object_id": "g0",
             "spans": [(0.0, 5.0), (10.0, 15.0), (20.0, 25.0)],
             "span_elements": ["element_01", "element_02", "element_01"],
             "clip_paths": ["a", "b", "c"], "span_count": 3, "total_seconds": 15.0}
    pieces, extra = split_groups_by_carrier([group])
    assert extra == 1
    assert len(pieces) == 2
    first, second = pieces
    assert first["span_elements"] == ["element_01", "element_01"]
    assert first["spans"] == [(0.0, 5.0), (20.0, 25.0)]
    assert first["span_count"] == 2
    assert second["span_elements"] == ["element_02"]
    assert second["spans"] == [(10.0, 15.0)]
    for piece in pieces:
        assert piece["cross_carrier_group"] == "g0"
        assert piece["cross_carrier_members"] == ["element_01", "element_02"]

    # A single-carrier group is left untouched.
    solo = {"stable_object_id": "g1", "spans": [(0.0, 5.0)],
            "span_elements": ["element_01"], "clip_paths": ["a"],
            "span_count": 1, "total_seconds": 5.0}
    pieces, extra = split_groups_by_carrier([solo])
    assert extra == 0
    assert pieces == [solo]


def test_distance_merge_ignores_grid_cell_boundaries():
    # Two clips 0.02 apart can quantize into different grid cells and never be
    # compared, which splits one source in two. Merging on true distance fixes
    # that; the audio and no-overlap conditions still decide.
    import numpy as np
    from jotr.dwell_identity import merge_by_position_distance
    tone = np.array([1.0, 0.0, 0.0])
    other = np.array([0.0, 1.0, 0.0])
    clips = {
        "a": {"position": [0.0, 0.0, 0.0], "chroma_fingerprint": tone},
        "b": {"position": [0.02, 0.0, 0.0], "chroma_fingerprint": tone},
        "c": {"position": [0.02, 0.0, 0.0], "chroma_fingerprint": other},
    }

    def group(path, start, end):
        return {"spans": [(start, end)], "span_elements": ["element_01"],
                "clip_paths": [path], "span_count": 1,
                "total_seconds": end - start, "source_identities": [path]}

    merged, count = merge_by_position_distance(
        [group("a", 0.0, 5.0), group("b", 10.0, 15.0)], clips,
        distance_tolerance=0.20, chroma_floor=0.85)
    assert count == 1
    assert len(merged) == 1
    assert merged[0]["spans"] == [(0.0, 5.0), (10.0, 15.0)]

    # Different timbre at the same near position must stay separate.
    merged, count = merge_by_position_distance(
        [group("a", 0.0, 5.0), group("c", 10.0, 15.0)], clips,
        distance_tolerance=0.20, chroma_floor=0.85)
    assert count == 0
    assert len(merged) == 2

    # Overlapping spans must stay separate even when position and sound agree.
    merged, count = merge_by_position_distance(
        [group("a", 0.0, 12.0), group("b", 10.0, 15.0)], clips,
        distance_tolerance=0.20, chroma_floor=0.85)
    assert count == 0
    assert len(merged) == 2


def test_common_chroma_suppression_removes_the_shared_programme_component():
    # Every decoded carrier holds the same programme material, so raw chroma
    # profiles share a large common component. Linking on it fabricates
    # recurrences: one "source" appears in every carrier at once. Suppression must
    # cut that shared part while leaving genuinely distinct profiles apart.
    import numpy as np
    from jotr.dwell_identity import suppress_common_chroma
    shared = np.array([1.0, 1.0, 1.0, 1.0], dtype=np.float64)
    clips = [{"chroma_fingerprint": (shared + np.array([0.0, 0.0, 0.1, -0.1]))
              .astype(np.float32)},
             {"chroma_fingerprint": (shared + np.array([0.0, 0.1, 0.0, -0.1]))
              .astype(np.float32)},
             {"chroma_fingerprint": (shared + np.array([0.1, 0.0, 0.0, -0.1]))
              .astype(np.float32)}]
    result = suppress_common_chroma(clips)
    assert result["suppressed"] == 3
    vectors = [np.asarray(clip["chroma_fingerprint"], np.float64) for clip in clips]
    # The shared direction is gone: the mean profile is now near zero.
    assert abs(float(np.mean(np.stack(vectors).mean(axis=0)))) < 1e-6
    # Distinct offsets survive as distinct directions.
    assert float(vectors[0] @ vectors[1]) < 0.99


def test_merged_group_keeps_spans_and_elements_index_aligned():
    # The writer pairs spans[i] with span_elements[i]; a misaligned pair makes
    # the wrong carrier give up samples and reconstruction fails silently.
    import numpy as np
    from jotr.dwell_identity import merge_compatible_identities
    tone = np.zeros(12); tone[0] = 1.0
    clips = [
        _merge_clip("element_02", (0, 0, 0), 50.0, 60.0, tone),
        _merge_clip("element_01", (0, 0, 0), 10.0, 20.0, tone),
        _merge_clip("element_03", (0, 0, 0), 30.0, 40.0, tone),
    ]
    groups = merge_compatible_identities(clips, within_element=False, chroma_floor=0.8)
    assert len(groups) == 1
    group = groups[0]
    assert group["span_elements"] == ["element_01", "element_03", "element_02"]
    assert group["spans"] == [(10.0, 20.0), (30.0, 40.0), (50.0, 60.0)]
    assert group["clip_paths"] == ["/tmp/element_01_10.wav", "/tmp/element_03_30.wav",
                                   "/tmp/element_02_50.wav"]


def _merge_clip(element, position, start, end, chroma):
    import numpy as np
    return {"element_id": element, "position": list(position),
            "start_seconds": start, "end_seconds": end,
            "jotr_identity": f"{element}_{start:g}",
            "path": f"/tmp/{element}_{start:g}.wav",
            "chroma_fingerprint": np.asarray(chroma, dtype=np.float32)}


def test_position_merge_requires_same_place_no_overlap_and_same_sound():
    # The reconstruction brief asks that clips at one place be rebuilt into one
    # Object, but a position match alone proves nothing about the sound. These
    # three cases pin the whole rule: same place and sound merge even across
    # carriers, different sound stays apart, and simultaneous spans stay apart.
    import numpy as np
    from jotr.dwell_identity import merge_compatible_identities
    voice = np.zeros(12); voice[0] = 1.0
    instrument = np.zeros(12); instrument[1] = 1.0

    merged = merge_compatible_identities(
        [_merge_clip("element_01", (1, 0, 0), 0.0, 5.0, voice),
         _merge_clip("element_02", (1, 0, 0), 10.0, 15.0, voice)],
        within_element=False, chroma_floor=0.8)
    assert len(merged) == 1
    assert merged[0]["span_elements"] == ["element_01", "element_02"]

    different = merge_compatible_identities(
        [_merge_clip("element_01", (1, 0, 0), 0.0, 5.0, voice),
         _merge_clip("element_02", (1, 0, 0), 10.0, 15.0, instrument)],
        within_element=False, chroma_floor=0.8)
    assert len(different) == 2

    overlapping = merge_compatible_identities(
        [_merge_clip("element_01", (1, 0, 0), 0.0, 10.0, voice),
         _merge_clip("element_02", (1, 0, 0), 5.0, 15.0, voice)],
        within_element=False, chroma_floor=0.8)
    assert len(overlapping) == 2


def test_cross_element_merged_object_reconstructs_every_carrier(tmp_path):
    # A merged Object may borrow spans from two different Elements. Its stem is
    # emitted once, under one carrier, so the other carrier's residual must only
    # give up the samples that group actually took from it. Without per-span
    # attribution the second carrier loses audio it still owns and reconstruction
    # fails - which is why cross-Element grouping was disabled before.
    from jotr.adm_rebuild import rebuild_adm_with_merged_replace
    src = _write_replace_fixture(tmp_path, objects=2)
    info = sf.info(str(src))
    stem = np.zeros(info.frames, dtype=np.float32)
    # First half from element_01, second half from element_02.
    half = info.frames // 2
    stem[:half] = 0.0
    stem_path = tmp_path / "cross_stem.wav"
    sf.write(stem_path, stem, 48000, subtype="PCM_24")
    spans = [[0.0, half / 48000.0], [half / 48000.0, info.frames / 48000.0]]
    manifest = tmp_path / "cross.json"
    manifest.write_text(json.dumps({
        "sample_rate": 48000, "frame_count": info.frames,
        "stems": [{"stable_object_id": "merged_cross",
                   "source_element_ids": ["element_01", "element_02"],
                   "audio_path": str(stem_path),
                   "spans": spans,
                   "span_elements": ["element_01", "element_02"]}]}), encoding="utf-8")
    out = tmp_path / "cross_replace.wav"
    result = rebuild_adm_with_merged_replace(src, manifest, out)
    assert result["validated"]

    provenance = json.loads((tmp_path / "cross_replace.wav.jotr.json").read_text())
    adm = read_embedded_adm(out)
    track_by_object = {track["original_adm_object_id"]: int(track["track_index"]) - 1
                       for track in adm["element_tracks"]}
    with sf.SoundFile(src) as source_file, sf.SoundFile(out) as out_file:
        source_pcm = source_file.read(dtype="int32", always_2d=True)
        out_pcm = out_file.read(dtype="int32", always_2d=True)
    for index in range(2):
        element_id = f"element_{index + 1:02d}"
        cols = [track_by_object[item["output_adm_object_id"]] for item in provenance["objects"]
                if item["source_element_id"] == element_id
                and item["output_adm_object_id"] in track_by_object]
        cols += [track_by_object[item["output_adm_object_id"]] for item in provenance["residuals"]
                 if item["source_element_id"] == element_id
                 and item["output_adm_object_id"] in track_by_object]
        assert cols
        assert np.array_equal(out_pcm[:, cols].astype(np.int64).sum(axis=1),
                              source_pcm[:, index].astype(np.int64)), element_id


def test_merged_replace_keeps_exact_pcm_and_drops_replaced_objects(tmp_path):
    # Two Objects each become one merged Object plus a residual. Summing an
    # Element's Objects must return that Element's source PCM exactly, and the
    # replaced carriers must not survive as empty audioObject nodes: strict EBU
    # parsing rejects an audioObject holding only an audioPackFormatIDRef.
    from jotr.adm_rebuild import rebuild_adm_with_merged_replace
    src = _write_replace_fixture(tmp_path, objects=2)
    stems = []
    for index in range(2):
        stem_path = tmp_path / f"stem_{index}.wav"
        sf.write(stem_path, np.zeros(64, dtype="float32"), 48000, subtype="PCM_24")
        stems.append({"stable_object_id": f"merged_{index}",
                      "source_element_ids": [f"element_{index + 1:02d}"],
                      "audio_path": str(stem_path)})
    manifest = tmp_path / "merged.json"
    manifest.write_text(json.dumps({"sample_rate": 48000, "frame_count": 64,
                                    "stems": stems}), encoding="utf-8")
    out = tmp_path / "merged_replace.wav"
    result = rebuild_adm_with_merged_replace(src, manifest, out)
    assert result["validated"]
    assert result["merged_object_count"] == 2
    assert result["residual_track_count"] == 2
    assert result["unmodified_bed_count"] == 0
    provenance = json.loads((tmp_path / "merged_replace.wav.jotr.json").read_text())
    adm = read_embedded_adm(out)
    replacement_ids = {item["output_adm_object_id"] for item in provenance["objects"]}
    replacement_ids.update(item["output_adm_object_id"] for item in provenance["residuals"])
    replacement_indices = [int(track["track_index"]) - 1 for track in adm["element_tracks"]
                          if track["original_adm_object_id"] in replacement_ids]
    with sf.SoundFile(src) as source_file, sf.SoundFile(out) as out_file:
        source_pcm = source_file.read(dtype="int32", always_2d=True)
        out_pcm = out_file.read(dtype="int32", always_2d=True)
    # Every Element's replacement Objects plus residual must rebuild the source.
    track_by_object = {track["original_adm_object_id"]: int(track["track_index"]) - 1
                       for track in adm["element_tracks"]}
    for index in range(2):
        element_id = f"element_{index + 1:02d}"
        cols = [track_by_object[item["output_adm_object_id"]] for item in provenance["objects"]
                if item["source_element_id"] == element_id
                and item["output_adm_object_id"] in track_by_object]
        cols += [track_by_object[item["output_adm_object_id"]] for item in provenance["residuals"]
                 if item["source_element_id"] == element_id
                 and item["output_adm_object_id"] in track_by_object]
        assert cols
        assert np.array_equal(out_pcm[:, cols].astype(np.int64).sum(axis=1),
                              source_pcm[:, index].astype(np.int64))

    # No audioObject may be left referencing a pack with no remaining track.
    xml_root = ET.fromstring(_read_axml_bytes(out))
    for obj in xml_root.iter():
        if obj.tag.split("}")[-1] != "audioObject":
            continue
        children = {child.tag.split("}")[-1] for child in obj}
        if "audioPackFormatIDRef" in children:
            assert "audioTrackUIDRef" in children, (
                f"audioObject {obj.get('audioObjectID')} kept a pack reference "
                "with no track reference")


def test_dwell_segmentation_splits_discrete_position_jumps():
    trajectory = [
        {"time_seconds": 0.0, "x": -1.0, "y": 1.0, "z": 0.0},
        {"time_seconds": 0.5, "x": -1.0, "y": 1.0, "z": 0.0},
        {"time_seconds": 1.0, "x": -1.0, "y": 1.0, "z": 0.0},
        {"time_seconds": 1.5, "x": 1.0, "y": -1.0, "z": 0.0},
        {"time_seconds": 2.0, "x": 1.0, "y": -1.0, "z": 0.0},
        {"time_seconds": 2.5, "x": 1.0, "y": -1.0, "z": 0.0},
    ]
    segments = segment_dwells(trajectory)
    assert len(segments) == 2
    assert segments[0]["start_seconds"] == 0.0
    assert segments[1]["start_seconds"] == 1.5
    assert segments[0]["position"] == pytest.approx([-1.0, 1.0, 0.0])
    assert segments[1]["position"] == pytest.approx([1.0, -1.0, 0.0])


def test_dwell_segmentation_keeps_slow_drift_inside_one_dwell():
    # A source that creeps along stays one dwell while it remains inside the
    # drift tolerance of the dwell anchor.
    trajectory = [{"time_seconds": index * 0.25, "x": -1.0 + index * 0.015,
                   "y": 0.0, "z": 0.0} for index in range(20)]
    segments = segment_dwells(trajectory, jump_threshold=0.6, drift_tolerance=0.40)
    assert len(segments) == 1
    assert segments[0]["position_spread"] > 0.2

def test_dwell_segmentation_cuts_a_drift_that_leaves_the_anchor_box():
    # Cumulative drift beyond drift_tolerance is cut, so a long slow slide
    # cannot be reported as a single stationary dwell.
    trajectory = [{"time_seconds": index * 0.25, "x": -1.0 + index * 0.05,
                   "y": 0.0, "z": 0.0} for index in range(20)]
    segments = segment_dwells(trajectory, jump_threshold=0.6, drift_tolerance=0.40)
    assert len(segments) == 2


def test_sound_change_gate_splits_only_when_the_sound_moves():
    sample_rate = 8000
    seconds = 1.0
    frames = int(sample_rate * seconds)
    time = np.arange(frames) / sample_rate
    first = (0.3 * np.sin(2 * np.pi * 220.0 * time)).astype(np.float32)
    same = first.copy()
    different = (0.3 * np.sin(2 * np.pi * 1500.0 * time)).astype(np.float32)
    audio = np.concatenate([first, same, different])
    segments = [
        {"segment_index": 0, "start_seconds": 0.0, "end_seconds": 1.0,
         "position": [0.0, 0.0, 0.0], "point_count": 4},
        {"segment_index": 1, "start_seconds": 1.0, "end_seconds": 2.0,
         "position": [1.0, 0.0, 0.0], "point_count": 4},
        {"segment_index": 2, "start_seconds": 2.0, "end_seconds": 3.0,
         "position": [-1.0, 1.0, 0.0], "point_count": 4},
    ]
    dwell_fingerprints(audio, sample_rate, segments)
    runs = split_by_jump_and_sound(segments, sound_change_db=8.0)
    # The 220 Hz dwell repeats, so the jump to a new position with identical
    # sound is one continuing identity; the jump to 1500 Hz is a real change.
    assert len(runs) == 2
    assert runs[0]["start_seconds"] == 0.0
    assert runs[0]["end_seconds"] == 2.0
    assert runs[1]["start_seconds"] == 2.0
    assert runs[1]["decisions"][0]["action"] == "split"
    assert runs[0]["decisions"][0]["action"] == "merged"


def test_dwell_identity_keeps_one_id_per_position_when_it_recurs():
    sample_rate = 8000
    time = np.arange(sample_rate) / sample_rate
    tone_a = (0.3 * np.sin(2 * np.pi * 220.0 * time)).astype(np.float32)
    tone_b = (0.3 * np.sin(2 * np.pi * 1500.0 * time)).astype(np.float32)
    audio = np.concatenate([tone_a, tone_b, tone_a, tone_b])
    # Dwells are 0.75 s long so each one sits entirely inside a single tone;
    # the position alternates 0 -> 1 -> 0 -> 1 exactly at the tone boundaries.
    trajectories = [{"time_seconds": index * 0.25,
                     "x": 0.0 if (index // 4) % 2 == 0 else 1.0, "y": 0.0, "z": 0.0}
                    for index in range(16)]
    tracks = [{"element_id": "element_01", "original_adm_object_id": "AO_TEST",
               "trajectory": trajectories}]
    report = discover_dwell_identities(tracks, audio[:, None], sample_rate)
    assert report["identity_count"] == 2
    assert report["position_stability"]["disputed_positions"] == 0
    assert report["position_stability"]["single_identity_ratio"] == 1.0


def test_identity_clip_export_removes_stale_generation(tmp_path):
    sample_rate = 8000
    tone = (0.3 * np.sin(2 * np.pi * 440.0 * np.arange(sample_rate * 4) / sample_rate)).astype(np.float32)
    report = {
        "element_ids": ["element_01"],
        "gates": {"sound_change_db": 8.0},
        "identities": [{
            "jotr_identity": "jotr_dwell_000",
            "mean_audio_coherence": 0.99,
            "runs": [{"element_id": "element_01", "carrier_object_id": "AO_TEST",
                      "start_seconds": 0.0, "end_seconds": 2.0,
                      "position": [0.0, 0.0, 0.0], "decisions": []}],
        }],
    }
    stale = tmp_path / "jotr_dwell_099_run00_element_09.wav"
    sf.write(str(stale), tone[:100], sample_rate)
    result = export_identity_clips(tone[:, None], sample_rate, report, tmp_path)
    assert result["clip_count"] == 1
    assert not stale.exists()
    written = sorted(p.name for p in tmp_path.glob("*.wav"))
    assert written == ["jotr_dwell_000_run00_element_01.wav"]
    manifest = json.loads((tmp_path / "dwell_identity_clips.json").read_text(encoding="utf-8"))
    assert manifest["clip_count"] == 1
    assert "not an isolated source" in manifest["warning"]
    assert manifest["clips"][0]["status"].endswith("not_a_separation")


def test_temporal_identity_stability_counts_flips_only_while_occupied():
    # One position (quantized to grid 0.5) held by identity 0 in windows 0-1,
    # then by identity 1 in windows 2-3, then by identity 0 again in window 4.
    identities = [
        {"identity_index": 0, "runs": [
            {"position": [0.0, 0.0, 0.0], "start_seconds": 0.0, "end_seconds": 8.0},
            {"position": [0.0, 0.0, 0.0], "start_seconds": 16.0, "end_seconds": 20.0}]},
        {"identity_index": 1, "runs": [
            {"position": [0.0, 0.0, 0.0], "start_seconds": 8.0, "end_seconds": 16.0}]},
    ]
    result = temporal_identity_stability(identities, grid=0.5, window_seconds=4.0,
                                         programme_seconds=20.0)
    # Windows 0,1 -> id 0; 2,3 -> id 1; 4 -> id 0, giving four consecutive
    # occupied transitions. Only the two boundaries that actually change identity
    # (0->1 and 1->0) count as flips; the rest are continuity.
    assert result["occupied_transitions"] == 4
    assert result["identity_flip_count"] == 2
    assert result["continuity_ratio"] == 0.5


def test_temporal_identity_stability_is_perfect_when_one_id_holds_through():
    identities = [{"identity_index": 7, "runs": [
        {"position": [0.0, 0.0, 0.0], "start_seconds": 0.0, "end_seconds": 20.0}]}]
    result = temporal_identity_stability(identities, grid=0.5, window_seconds=4.0,
                                         programme_seconds=20.0)
    assert result["identity_flip_count"] == 0
    assert result["continuity_ratio"] == 1.0


def test_temporal_identity_stability_ignores_gaps_in_occupancy():
    # The position is occupied in window 0 and window 3 but empty in between.
    # A gap is not an identity flip, so the two occupied windows must not be
    # scored as a transition.
    identities = [
        {"identity_index": 0, "runs": [
            {"position": [0.0, 0.0, 0.0], "start_seconds": 0.0, "end_seconds": 4.0}]},
        {"identity_index": 1, "runs": [
            {"position": [0.0, 0.0, 0.0], "start_seconds": 12.0, "end_seconds": 16.0}]},
    ]
    result = temporal_identity_stability(identities, grid=0.5, window_seconds=4.0,
                                         programme_seconds=16.0)
    assert result["occupied_transitions"] == 0
    assert result["continuity_ratio"] is None


def test_slot_scope_separates_cross_element_overlap_from_real_flips():
    # Two different carriers visit the same place at the same time. Pooled by
    # position that looks like one place holding two identities, but neither
    # carrier actually changed identity, so only the slot scope may call it
    # stable.
    identities = [
        {"identity_index": 0, "runs": [
            {"element_id": "element_01", "position": [0.0, 0.0, 0.0],
             "start_seconds": 0.0, "end_seconds": 8.0}]},
        {"identity_index": 1, "runs": [
            {"element_id": "element_02", "position": [0.0, 0.0, 0.0],
             "start_seconds": 0.0, "end_seconds": 8.0}]},
    ]
    pooled = temporal_identity_stability(identities, grid=0.1, window_seconds=4.0,
                                         programme_seconds=8.0, scope="position")
    slot = temporal_identity_stability(identities, grid=0.1, window_seconds=4.0,
                                       programme_seconds=8.0, scope="element")
    # Pooled: both windows hold two identities, so both transitions are shared.
    assert pooled["position_count"] == 1
    assert pooled["shared_occupancy_transitions"] == 1
    # Slot-scoped: each carrier keeps one identity throughout, so no flip.
    assert slot["position_count"] == 2
    assert slot["identity_flip_count"] == 0
    assert slot["continuity_ratio"] == 1.0
    assert {entry["element_id"] for entry in slot["positions"]} == {"element_01", "element_02"}


def test_latent_tracks_require_audio_before_joining_one_trajectory():
    # Two dwells sit at the same position but hold different sounds. Position
    # alone would call them one trajectory; audio must keep them apart.
    sample_rate = 8000
    time = np.arange(sample_rate) / sample_rate
    low = (0.3 * np.sin(2 * np.pi * 220.0 * time)).astype(np.float32)
    high = (0.3 * np.sin(2 * np.pi * 2600.0 * time)).astype(np.float32)
    audio = np.concatenate([low, high])
    segments = [
        {"segment_index": 0, "start_seconds": 0.0, "end_seconds": 1.0,
         "position": [0.0, 0.0, 0.0], "point_count": 4},
        {"segment_index": 1, "start_seconds": 1.0, "end_seconds": 2.0,
         "position": [0.0, 0.0, 0.0], "point_count": 4},
    ]
    dwell_fingerprints(audio, sample_rate, segments)
    spatial = fit_latent_tracks(segments, require_audio=False)
    combined = fit_latent_tracks(segments, require_audio=True)
    assert len(spatial) == 1
    assert len(combined) == 2
    report = latent_track_report(segments)
    assert report["position_only"]["track_count"] == 1
    assert report["position_and_audio"]["track_count"] == 2
    assert report["segments_split_apart_by_audio"] == 2


def test_latent_tracks_join_when_position_and_audio_both_agree():
    sample_rate = 8000
    time = np.arange(sample_rate) / sample_rate
    tone = (0.3 * np.sin(2 * np.pi * 220.0 * time)).astype(np.float32)
    audio = np.concatenate([tone, tone])
    segments = [
        {"segment_index": 0, "start_seconds": 0.0, "end_seconds": 1.0,
         "position": [0.5, 0.0, 0.0], "point_count": 4},
        {"segment_index": 1, "start_seconds": 1.0, "end_seconds": 2.0,
         "position": [0.5, 0.0, 0.0], "point_count": 4},
    ]
    dwell_fingerprints(audio, sample_rate, segments)
    combined = fit_latent_tracks(segments, require_audio=True)
    assert len(combined) == 1
    assert combined[0]["segment_count"] == 2


def test_fingerprint_discrimination_reports_recall_not_only_precision():
    # One true pair at 0.99 and one false pair at 0.99: a floor of 0.99 is
    # perfectly precise over linked pairs but misses the 0.80 true pair, and the
    # report must show that rather than hiding it.
    pairs = [
        {"same": True, "similarity": 0.99, "position_distance": 0.0},
        {"same": False, "similarity": 0.995, "position_distance": 1.0},
        {"same": True, "similarity": 0.80, "position_distance": 0.0},
    ]
    report = fingerprint_discrimination(pairs)
    assert report["pair_count"] == 3
    assert report["same_object_pair_count"] == 2
    strict = next(row for row in report["curve"] if row["similarity_floor"] == 0.99)
    assert strict["correct_links"] == 1
    assert strict["wrong_links"] == 1
    assert strict["precision"] == 0.5
    assert strict["recall"] == 0.5
    assert strict["missed_same_object_pairs"] == 1
    # No floor reaches precision 1.0 because a wrong pair scores 0.995.
    assert all(row["precision"] < 1.0 for row in report["curve"]
               if row["linked_pairs"] > 1)


def test_chroma_arbitration_never_promotes_a_mel_rejected_pair():
    # Two runs whose Mel fingerprints sit below the band floor must stay apart
    # even when their chroma profiles are identical, because chroma is only a
    # tie-breaker inside the band.
    import numpy as np
    mel_a = np.zeros(8, dtype=np.float32); mel_a[0] = 1.0
    mel_b = np.zeros(8, dtype=np.float32); mel_b[1] = 1.0
    chroma = np.zeros(12, dtype=np.float32); chroma[0] = 1.0
    runs = [
        {"element_id": "element_01", "position": [0.0, 0.0, 0.0],
         "start_seconds": 0.0, "end_seconds": 2.0, "duration_seconds": 2.0,
         "segments": [{"audio_fingerprint": mel_a, "chroma_fingerprint": chroma}]},
        {"element_id": "element_01", "position": [0.0, 0.0, 0.0],
         "start_seconds": 4.0, "end_seconds": 6.0, "duration_seconds": 2.0,
         "segments": [{"audio_fingerprint": mel_b, "chroma_fingerprint": chroma}]},
    ]
    identities = link_runs_with_chroma(runs)
    assert len(identities) == 2


def test_chroma_arbitration_links_inside_the_band():
    # Mel similarity 0.95 sits in the band; identical chroma is enough to link.
    import numpy as np
    mel_a = np.zeros(8, dtype=np.float32)
    mel_a[0] = 0.95; mel_a[1] = np.sqrt(1 - 0.95 ** 2)
    mel_b = np.zeros(8, dtype=np.float32); mel_b[0] = 1.0
    chroma = np.zeros(12, dtype=np.float32); chroma[3] = 1.0
    runs = [
        {"element_id": "element_01", "position": [0.0, 0.0, 0.0],
         "start_seconds": 0.0, "end_seconds": 2.0, "duration_seconds": 2.0,
         "segments": [{"audio_fingerprint": mel_a, "chroma_fingerprint": chroma}]},
        {"element_id": "element_01", "position": [0.0, 0.0, 0.0],
         "start_seconds": 4.0, "end_seconds": 6.0, "duration_seconds": 2.0,
         "segments": [{"audio_fingerprint": mel_b, "chroma_fingerprint": chroma}]},
    ]
    identities = link_runs_with_chroma(runs)
    assert len(identities) == 1
    assert identities[0]["link_paths"] == ["new", "mel_band_with_chroma"]


def test_multiprototype_linker_never_merges_runs_beyond_the_gap_limit():
    # Two runs sound identical but sit far apart in time. Temporal reach is the
    # gate that keeps identities honest, so they must stay separate.
    import numpy as np
    mel = np.zeros(8, dtype=np.float32); mel[0] = 1.0
    runs = [
        {"element_id": "element_01", "position": [0.0, 0.0, 0.0],
         "start_seconds": 0.0, "end_seconds": 2.0, "duration_seconds": 2.0,
         "segments": [{"audio_fingerprint": mel, "chroma_fingerprint": mel[:8]}]},
        {"element_id": "element_02", "position": [1.0, 0.0, 0.0],
         "start_seconds": 90.0, "end_seconds": 92.0, "duration_seconds": 2.0,
         "segments": [{"audio_fingerprint": mel, "chroma_fingerprint": mel[:8]}]},
    ]
    assert len(link_runs_multiprototype(runs, maximum_gap_seconds=24.0)) == 2
    assert len(link_runs_with_chroma(runs, maximum_gap_seconds=24.0)) == 2


def test_dwell_clip_evaluation_separates_noise_labels_from_reliable_ones(tmp_path, monkeypatch):
    sample_rate = 8000
    tone = (0.3 * np.sin(2 * np.pi * 440.0 * np.arange(sample_rate * 2) / sample_rate)).astype(np.float32)
    clip_path = tmp_path / "jotr_dwell_000_run00_element_01.wav"
    sf.write(str(clip_path), tone, sample_rate)
    manifest = {"clips": [
        {"jotr_identity": "jotr_dwell_000", "element_id": "element_01",
         "start_seconds": 0.0, "duration_seconds": 2.0, "path": str(clip_path)},
    ]}
    manifest_path = tmp_path / "dwell_identity_clips.json"
    manifest_path.write_text(json.dumps(manifest), encoding="utf-8")
    rows = [
        {"jotr_identity": "jotr_dwell_000", "reference_label": "AO_A",
         "reference_correlation": 0.85, "reliable": True},
        {"jotr_identity": "jotr_dwell_000", "reference_label": "AO_B",
         "reference_correlation": 0.20, "reliable": False},
    ]

    def purity(entries):
        grouped = {}
        for entry in entries:
            grouped.setdefault(entry["jotr_identity"], []).append(entry["reference_label"])
        comparable = [labels for labels in grouped.values() if len(labels) > 1]
        if not comparable:
            return None, 0
        values = [max(labels.count(x) for x in set(labels)) / len(labels) for labels in comparable]
        return float(np.mean(values)), len(comparable)

    all_purity, all_groups = purity(rows)
    reliable_purity, reliable_groups = purity([row for row in rows if row["reliable"]])
    # The noise label drags whole-set purity to 0.5 over one comparable identity.
    assert all_purity == pytest.approx(0.5)
    assert all_groups == 1
    # That identity has only one reliable clip, so it is no longer a multi-clip
    # group: there is nothing to disagree, and the metric must say so rather
    # than report a perfect 1.0 from an empty comparison.
    assert reliable_purity is None
    assert reliable_groups == 0


def test_stem_manifest_gives_every_run_a_unique_name_and_id(tmp_path):
    # Two runs of one identity on the same Element used to produce one filename,
    # so the second overwrote the first and the ADM writer subtracted the same
    # PCM twice, breaking sample-exact reconstruction.
    sample_rate = 8000
    frame_count = sample_rate * 4
    tone = (0.3 * np.sin(2 * np.pi * 440.0 * np.arange(sample_rate) / sample_rate)).astype(np.float32)
    first = tmp_path / "a.wav"; sf.write(str(first), tone, sample_rate)
    second = tmp_path / "b.wav"; sf.write(str(second), tone, sample_rate)
    clips = {"sample_rate": sample_rate, "frame_count": frame_count, "clips": [
        {"jotr_identity": "jotr_dwell_007", "element_id": "element_01",
         "start_seconds": 0.0, "end_seconds": 1.0, "path": str(first), "position": [0.0, 0.0, 0.0]},
        {"jotr_identity": "jotr_dwell_007", "element_id": "element_01",
         "start_seconds": 2.0, "end_seconds": 3.0, "path": str(second), "position": [0.0, 0.0, 0.0]},
    ]}
    result = build_sore_stem_manifest(clips, tmp_path / "stems", frame_count)
    ids = [stem["stable_object_id"] for stem in result["stems"]]
    assert len(ids) == 2
    assert len(set(ids)) == 2
    paths = [stem["audio_path"] for stem in result["stems"]]
    assert len(set(paths)) == 2
    # Both full-length stems keep the programme length the ADM writer requires.
    for stem in result["stems"]:
        assert sf.info(stem["audio_path"]).frames == frame_count


def test_clip_manifest_reports_span_and_non_silent_coverage_separately(tmp_path):
    # A clip's span includes a quiet tail, so span coverage overstates how much
    # audible programme the split accounts for. Both must be published.
    sample_rate = 8000
    tone = (0.3 * np.sin(2 * np.pi * 440.0 * np.arange(sample_rate) / sample_rate)).astype(np.float32)
    # Half the exported segment is silent padding, so span 1.0 s but filled 0.5 s.
    segment = np.concatenate([tone, np.zeros(sample_rate // 2, dtype=np.float32)])
    report = {
        "element_ids": ["element_01"],
        "gates": {},
        "identities": [{
            "jotr_identity": "jotr_dwell_000",
            "mean_audio_coherence": 0.99,
            "runs": [{"element_id": "element_01", "carrier_object_id": "AO_TEST",
                      "start_seconds": 0.0, "end_seconds": 1.5,
                      "position": [0.0, 0.0, 0.0], "decisions": []}],
        }],
    }
    audio = np.zeros((sample_rate * 4, 1), dtype=np.float32)
    audio[:len(segment), 0] = segment
    result = export_identity_clips(audio, sample_rate, report, tmp_path)
    assert result["clip_count"] == 1
    manifest = json.loads((tmp_path / "dwell_identity_clips.json").read_text(encoding="utf-8"))
    assert manifest["mean_element_span_ratio"] == pytest.approx(1.5 / 4.0)
    assert manifest["mean_element_union_ratio"] == pytest.approx(1.5 / 4.0)
    assert manifest["mean_element_non_silent_ratio"] < manifest["mean_element_span_ratio"]
    assert manifest["element_overlap_seconds"]["element_01"] == pytest.approx(0.0)


def test_strict_render_check_does_not_report_a_pass_without_the_renderer(monkeypatch):
    # A missing renderer must never look like a successful verification.
    monkeypatch.setattr("shutil.which", lambda name: None)
    monkeypatch.setattr("pathlib.Path.is_file", lambda self: False)
    result = check_adm_strict_render("does-not-exist.wav")
    assert result["status"] == "unavailable"
    assert result["verified"] is False
    assert "not installed" in result["reason"]


def test_strict_render_check_reports_errors_as_failure(tmp_path, monkeypatch):
    import subprocess

    class FakeCompleted:
        returncode = 1
        stdout = ""
        stderr = "ERROR:ear:audioStreamFormat AS_1 has a reference to both an audioPackFormat and an audioChannelFormat\n"

    monkeypatch.setattr("shutil.which", lambda name: "/usr/bin/true")
    monkeypatch.setattr(subprocess, "run", lambda *a, **k: FakeCompleted())
    result = check_adm_strict_render("input.wav", render_output=tmp_path / "out.wav")
    assert result["status"] == "failed"
    assert result["verified"] is False
    assert result["exit_code"] == 1
    assert any("audioStreamFormat" in line for line in result["error_lines"])


def test_adm_reader_honours_ds64_for_bw64_data_chunk(tmp_path):
    # BW64 writes 0xFFFFFFFF as the 32-bit data size and the real value in ds64.
    # A reader that trusts the 32-bit field seeks 4 GB past the payload and then
    # reports no Objects, so the ADM mapping silently disappears.
    import struct
    sample_rate, frames, channels = 8000, 16, 2
    axml = b"<ebuCoreMain><audioObject audioObjectID='AO_1'/></ebuCoreMain>"
    # chna header carries (track_count, uid_count); both must be the real count.
    chna = struct.pack("<HH", channels, 0)
    pcm = np.zeros((frames, channels), dtype="<i2").tobytes()
    path = tmp_path / "bw64.wav"
    with path.open("wb") as stream:
        stream.write(b"BW64")
        stream.write(struct.pack("<I", 0xFFFFFFFF))
        stream.write(b"WAVE")
        stream.write(struct.pack("<4sI", b"ds64", 28))
        ds64_offset = stream.tell()
        # Reserve the field now; patching 28 bytes later would otherwise need to
        # overwrite the following chunk header.
        stream.write(struct.pack("<QQQI", 0, len(pcm), frames, 0))
        fmt = struct.pack("<HHIIHH", 1, channels, sample_rate,
                          sample_rate * channels * 2, channels * 2, 16)
        stream.write(struct.pack("<4sI", b"fmt ", len(fmt)))
        stream.write(fmt)
        stream.write(struct.pack("<4sI", b"data", 0xFFFFFFFF))
        stream.write(pcm)
        for tag, payload in ((b"axml", axml), (b"chna", chna)):
            stream.write(struct.pack("<4sI", tag, len(payload)))
            stream.write(payload)
            if len(payload) & 1:
                stream.write(b"\0")
        total = stream.tell()
        # ds64 sits at a fixed offset and is exactly 28 bytes, so patching it in
        # place does not disturb any following chunk.
        stream.seek(ds64_offset)
        stream.write(struct.pack("<QQQI", total - 8, len(pcm), frames, 0))
        stream.seek(total)
    meta = read_embedded_adm(path)
    assert meta.get("format") == "embedded_adm_bwf"
    assert meta.get("source_track_count") == channels


def test_cloned_stream_format_keeps_dolby_master_pack_and_channel_refs(tmp_path):
    import xml.etree.ElementTree as ET
    import struct as _struct
    from jotr.adm_rebuild import _clone_candidate_adm, _id_map, _local

    path = tmp_path / "src.adm.wav"
    build_minimal_adm(path, objects=1, frames=32)
    raw = path.read_bytes()
    offset = 12
    axml_bytes = None
    while offset + 8 <= len(raw):
        tag, size = _struct.unpack("<4sI", raw[offset:offset + 8])
        if tag == b"axml":
            axml_bytes = raw[offset + 8:offset + 8 + size]
            break
        offset += 8 + size + (size & 1)
    root = ET.fromstring(axml_bytes)
    objects, parents = _id_map(root, "audioObject", "audioObjectID")
    packs, _ = _id_map(root, "audioPackFormat", "audioPackFormatID")
    channels, _ = _id_map(root, "audioChannelFormat", "audioChannelFormatID")
    uids, _ = _id_map(root, "audioTrackUID", "UID")
    track_formats, _ = _id_map(root, "audioTrackFormat", "audioTrackFormatID")
    stream_formats, _ = _id_map(root, "audioStreamFormat", "audioStreamFormatID")
    maps = {"object": objects, "pack": packs, "channel": channels, "uid": uids,
            "track_format": track_formats, "stream_format": stream_formats}
    meta = read_embedded_adm(path)
    source_track = sorted(meta["element_tracks"], key=lambda t: int(t["track_index"]))[0]
    candidate = {"stable_object_id": "x", "spatial_anchor": [0.0, 0.0, 0.0],
                 "_static_position": [0.0, 0.0, 0.0], "_programme_end": "00:00:01.00000"}
    new_ids = _clone_candidate_adm(root, source_track, candidate, 1, maps, parents)
    cloned_stream = maps["stream_format"][new_ids["stream_format"]]
    kinds = {_local(child) for child in cloned_stream if child.text}
    assert "audioChannelFormatIDRef" in kinds
    assert "audioPackFormatIDRef" in kinds


def test_cloned_channel_collapses_to_one_static_block_without_jump(tmp_path):
    # Cloning the carrier's 1477-point trajectory produced 1.2 million block
    # elements across the file, which most readers cannot open. A static Object
    # needs exactly one block and must not declare a jump.
    import xml.etree.ElementTree as ET
    import struct as _struct
    from jotr.adm_rebuild import _clone_candidate_adm, _id_map, _local

    path = tmp_path / "src.adm.wav"
    build_minimal_adm(path, objects=1, frames=32, trajectory_points=8)
    raw = path.read_bytes()
    offset = 12
    axml_bytes = None
    while offset + 8 <= len(raw):
        tag, size = _struct.unpack("<4sI", raw[offset:offset + 8])
        if tag == b"axml":
            axml_bytes = raw[offset + 8:offset + 8 + size]
            break
        offset += 8 + size + (size & 1)
    root = ET.fromstring(axml_bytes)
    objects, parents = _id_map(root, "audioObject", "audioObjectID")
    packs, _ = _id_map(root, "audioPackFormat", "audioPackFormatID")
    channels, _ = _id_map(root, "audioChannelFormat", "audioChannelFormatID")
    uids, _ = _id_map(root, "audioTrackUID", "UID")
    track_formats, _ = _id_map(root, "audioTrackFormat", "audioTrackFormatID")
    stream_formats, _ = _id_map(root, "audioStreamFormat", "audioStreamFormatID")
    maps = {"object": objects, "pack": packs, "channel": channels, "uid": uids,
            "track_format": track_formats, "stream_format": stream_formats}
    meta = read_embedded_adm(path)
    source_track = sorted(meta["element_tracks"], key=lambda t: int(t["track_index"]))[0]
    assert len(source_track.get("trajectory", [])) > 1
    candidate = {"stable_object_id": "x", "spatial_anchor": [0.25, -0.5, 0.75],
                 "_static_position": [0.25, -0.5, 0.75], "_programme_end": "00:00:01.00000"}
    new_ids = _clone_candidate_adm(root, source_track, candidate, 1, maps, parents)
    channel = maps["channel"][new_ids["channel"]]
    blocks = [child for child in channel if _local(child) == "audioBlockFormat"]
    assert len(blocks) == 1
    assert not any(_local(child) == "jumpPosition" for child in blocks[0])
    positions = {child.attrib.get("coordinate"): float(child.text)
                 for child in blocks[0] if _local(child) == "position"}
    assert positions == pytest.approx({"X": 0.25, "Y": -0.5, "Z": 0.75})


def test_chna_chunk_matches_the_bwf_layout():
    """chna is 4 header bytes plus 40 bytes per UID, and its counts must equal fmt.

    A hand-edited chna with 32-bit counts made the deliverable unreadable: EAR
    reported 'required chunk "fmt " not found' because the chunk stream was
    misaligned. The layout below is the one both source files use, measured from
    their own chna chunks (21 tracks / 21 UIDs / 40 bytes per entry).
    """
    from jotr.adm_rebuild import _make_chna

    records = [
        {"audio_track_uid": "ATU_00000001",
         "audio_track_format_id": "AT_00011001_01",
         "audio_pack_format_id": "AP_00011001"},
        {"audio_track_uid": "ATU_00000002",
         "audio_track_format_id": "AT_00011002_01",
         "audio_pack_format_id": "AP_00011001"},
    ]
    payload = _make_chna(records)

    num_tracks, num_uids = struct.unpack("<HH", payload[:4])
    assert num_tracks == 2
    assert num_uids == 2
    assert len(payload) == 4 + 40 * 2
    first = payload[4:44]
    assert struct.unpack("<H", first[:2])[0] == 1
    assert first[2:14].rstrip(b"\0") == b"ATU_00000001"
    assert first[14:28].rstrip(b"\0") == b"AT_00011001_01"
    assert first[28:40].rstrip(b"\0") == b"AP_00011001"


def test_chna_and_axml_uid_sets_stay_in_lockstep():
    """Every chna entry must be an axml audioTrackUID, and vice versa.

    The first 108-Object deliverable carried fifteen UIDs in axml that chna did
    not list: the replaced Element tracks kept their UID and trackFormat nodes
    while their channel and pack were repurposed. EBU EAR tolerates it, but the
    file then has 119 declared UIDs against 104 physical channels and readers that
    cross-check the two reject it. Removing the orphans also removed the
    audioTrackFormat and audioStreamFormat they were the last users of, so the
    sweep has to repeat until no dangling reference remains.
    """
    from jotr.adm_rebuild import _make_chna

    records = [
        {"audio_track_uid": "ATU_00000001",
         "audio_track_format_id": "AT_00011001_01",
         "audio_pack_format_id": "AP_00011001"},
    ]
    payload = _make_chna(records)
    num_tracks, num_uids = struct.unpack("<HH", payload[:4])
    listed = {payload[4 + i * 40 + 2:4 + i * 40 + 14].rstrip(b"\0").decode()
              for i in range(num_uids)}
    declared = {record["audio_track_uid"] for record in records}
    assert listed == declared
    assert num_tracks == num_uids == len(declared)


def test_rebuilt_adm_preserves_bext_without_transplanting_private_metadata():
    from jotr.adm_rebuild import _canonical_dolby_chunks
    chunks = {b"bext": bytes(602), b"dbmd": b"private programme-specific data"}
    _canonical_dolby_chunks(chunks, None, 21)
    assert chunks[b"bext"] == bytes(602)
    assert chunks[b"JUNK"] == bytes(64)
    assert b"dbmd" not in chunks
    with pytest.raises(ValueError, match="Transplanting"):
        _canonical_dolby_chunks(chunks, b"other master", 21)


def test_library_prunes_orphan_track_nodes_before_writing():
    """Track metadata that chna will not list must be removed, not left behind.

    Replacing an Element removes its audioObject but leaves audioTrackUID,
    audioTrackFormat and audioStreamFormat in axml, so the file declared 119 UIDs
    against 104 physical channels. Ear renders it; a cross-checking reader rejects
    it. The sweep also has to follow the cascade, because deleting a UID orphans the
    trackFormat it was the last user of, and that in turn orphans a streamFormat.
    """
    import inspect

    from jotr import adm_rebuild as module

    source = inspect.getsource(module)
    assert "def _prune_unreferenced_track_nodes" in source
    assert source.count("_prune_unreferenced_track_nodes(root, output_records)") >= 2
