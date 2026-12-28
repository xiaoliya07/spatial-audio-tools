from dataclasses import replace
import json
import struct
import xml.etree.ElementTree as ET

import numpy as np
import pytest
import soundfile as sf

from jotr.bwf import wave_chunks
from jotr.io import read_embedded_adm
from jotr.object_recovery import recover_objects
from jotr.validation import validate_adm_bwf
from test_pipeline import _write_replace_fixture


def test_recovery_rebuilds_adm_with_repeated_junk_chunks(tmp_path):
    source = _write_replace_fixture(tmp_path, objects=1, frames=480)
    raw = source.read_bytes()
    first_junk = struct.pack("<4sI", b"JUNK", 64) + bytes(64)
    last_junk = struct.pack("<4sI", b"JUNK", 3) + b"pad\0"
    body = raw[8:12] + first_junk + raw[12:] + last_junk
    source.write_bytes(b"RIFF" + struct.pack("<I", len(body)) + body)

    result = recover_objects(source, tmp_path / "result")

    assert validate_adm_bwf(result["path"])["valid"]
    assert [entry["size"] for entry in wave_chunks(result["path"])[1] if entry["id"] == b"JUNK"] == [64]
    source_pcm, _ = sf.read(source, dtype="int32")
    output_pcm, _ = sf.read(result["path"], dtype="int32", always_2d=True)
    np.testing.assert_array_equal(output_pcm.sum(axis=1), source_pcm)


@pytest.mark.parametrize("bits", (16, 24, 32))
def test_sparse_stem_preserves_timing_and_signed_pcm(tmp_path, bits):
    from jotr.object_recovery import write_recovered_stem

    source = tmp_path / "source.wav"
    stem = tmp_path / "stem.wav"
    samples = np.array([[-2147483648, 65536], [-65536, 2147418112]], dtype=np.int32)
    original = np.tile(samples, (4096, 1))[:-1]
    sf.write(source, original, 48000, subtype=f"PCM_{bits}")
    associations = [
        {"start_frame": 2048, "end_frame": 2050, "element": "element_01"},
        {"start_frame": 4096, "end_frame": 4098, "element": "element_02"},
    ]
    with sf.SoundFile(source) as pcm:
        write_recovered_stem(stem, pcm, associations, [0, 1])
    expected = np.zeros(len(original), dtype=np.int32)
    expected[2048:2050] = original[2048:2050, 0]
    expected[4096:4098] = original[4096:4098, 1]
    actual, rate = sf.read(stem, dtype="int32")
    np.testing.assert_array_equal(actual, expected)
    assert rate == 48000
    assert sf.info(stem).subtype == f"PCM_{bits}"


def test_recovery_preserves_decoder_handoff_and_static_cross_carrier_timing(tmp_path):
    rate = 8000
    frames = rate * 4
    source = tmp_path / "pcm.wav"
    original = np.zeros((frames, 2), dtype=np.int32)
    original[:rate, 0] = 256 * np.arange(rate, dtype=np.int32)
    original[rate:2 * rate, 1] = -256 * np.arange(rate, dtype=np.int32)
    original[2 * rate:3 * rate, 0] = 0x01000000
    original[3 * rate:, 1] = -0x1A000000
    original = original[:, ::-1].copy()
    sf.write(source, original, rate, subtype="PCM_24")

    def points(rows):
        return [{"sample": frame, "x": x, "y": 0, "z": 0, "gain": .7} for frame, x in rows]

    metadata = tmp_path / "controls.json"
    metadata.write_text(json.dumps({
        "sampleRate": rate, "sampleCount": frames,
        "elements": [
            {"channel": 2, "positions": points([(0, 0), (rate // 2, .1), (rate, -.4)])},
            {"channel": 1, "positions": points([(0, .2), (rate, .3), (rate * 3 // 2, .4),
                                                (2 * rate, -.4)])},
        ],
        "objectAssociations": [
            {"objectId": "observed-motion", "kind": "dynamic", "element": 2,
             "startSample": 0, "endSample": rate},
            {"objectId": "observed-motion", "kind": "dynamic", "element": 1,
             "startSample": rate, "endSample": 2 * rate},
        ],
    }))
    result = recover_objects(source, tmp_path / "result", metadata=metadata)
    assert result["emitted_by_kind"] == {"dynamic": 1, "static": 1}
    assert result["adm_object_count"] == 2
    assert validate_adm_bwf(result["path"])["valid"]
    manifest = json.loads((tmp_path / "result/trajectory-stems.json").read_text())
    assert {tuple(row["span_elements"]) for row in manifest["stems"]} == {
        ("element_02", "element_01")
    }
    provenance = json.loads(open(result["provenance_path"]).read())
    output, _ = sf.read(result["path"], dtype="int32", always_2d=True)
    tracks = {track["original_adm_object_id"]: track
              for track in read_embedded_adm(result["path"])["element_tracks"]}
    by_kind = {}
    for row in provenance["objects"]:
        track = tracks[row["output_adm_object_id"]]
        by_kind[row["object_kind"]] = track
        expected = original.sum(axis=1)
        start, end = (0, 2 * rate) if row["object_kind"] == "dynamic" else (2 * rate, frames)
        expected[:start] = 0
        expected[end:] = 0
        np.testing.assert_array_equal(output[:, track["track_index"] - 1], expected)
    trajectory = {round(block["time_seconds"] * rate): block["x"]
                  for block in by_kind["dynamic"]["trajectory"]}
    assert [trajectory[n] for n in (0, rate // 2, rate, rate * 3 // 2)] == [0, .1, .3, .4]
    static_blocks = by_kind["static"]["trajectory"]
    assert len(static_blocks) == 1
    assert static_blocks[0]["x"] == -.4
    assert static_blocks[0]["time_seconds"] == 0
    assert static_blocks[0]["duration_seconds"] == 4.
    for row in provenance["residuals"]:
        track = tracks[row["output_adm_object_id"]]
        assert not output[:, track["track_index"] - 1].any()


def test_matching_static_coordinates_do_not_merge_simultaneous_audio(tmp_path):
    rate = 8000
    source = tmp_path / "two.wav"
    samples = np.repeat(np.array([[0x10000000, -0x20000000]], dtype=np.int32), rate, axis=0)
    sf.write(source, samples, rate, subtype="PCM_24")
    metadata = tmp_path / "controls.json"
    metadata.write_text(json.dumps({
        "elements": [{"channel": index, "positions": [{"sample": 0, "x": 0, "y": 1, "z": 0}]}
                     for index in (1, 2)]
    }))
    result = recover_objects(source, tmp_path / "result", metadata=metadata)
    assert result["emitted_by_kind"] == {"static": 2}
    assert result["adm_object_count"] == 2
    manifest = json.loads((tmp_path / "result/trajectory-stems.json").read_text())
    assert len({stem["stable_object_id"] for stem in manifest["stems"]}) == 2


def test_compact_adm_omits_silent_residual_and_removes_unreferenced_source_object(tmp_path):
    rate = 8000
    source = tmp_path / "source.wav"
    samples = np.zeros((5 * rate, 2), dtype=np.int32)
    samples[:, 0] = 0x01000000
    sf.write(source, samples, rate, subtype="PCM_24")
    controls = tmp_path / "controls.json"
    controls.write_text(json.dumps({"elements": [
        {"channel": index, "positions": [{"sample": 0, "x": x, "y": 1, "z": 0}]}
        for index, x in ((1, 1), (2, -1))
    ]}))
    result = recover_objects(source, tmp_path / "result", metadata=controls,
                             integrated=True, object_limit=50)
    assert result["adm_object_count"] == 1
    assert validate_adm_bwf(result["path"])["valid"]
    provenance = json.loads(open(result["provenance_path"]).read())
    assert set(provenance["omitted_silent_residuals"]) == {"element_01", "element_02"}
    decoded, _ = sf.read(result["path"], dtype="int32")
    np.testing.assert_array_equal(decoded, samples[:, 0])


def test_nearby_repack_preserves_contiguous_audio_and_is_all_or_nothing():
    from jotr.object_recovery import Span, repack_static_lanes

    def group(carrier, x, intervals):
        point = (x, 0., 0.)
        return {"kind": "static", "spans": [
            Span(carrier, start, end, point, point) for start, end in intervals
        ]}

    left = group(0, .40, [(0, 1000)])
    right = group(1, .43, [(1000, 1100), (1100, 1200)])
    separate = group(2, -.40, [(0, 2000)])
    resolution = np.array([.03226, .03226, .06667])
    merged = repack_static_lanes([left, right, separate], resolution, 1000)
    assert len(merged) == 2
    assert [(s.carrier, s.start, s.end) for s in merged[0]["spans"]] == [
        (0, 0, 1000), (1, 1000, 1100), (1, 1100, 1200)
    ]
    assert {s.position for s in merged[0]["spans"]} == {(.40, 0., 0.)}

    overlapping = group(1, .43, [(100, 200), (1000, 1200)])
    assert repack_static_lanes([left, overlapping], resolution, 1000) == [left, overlapping]


def test_nearby_reconnect_joins_pcm_without_moving_concurrent_visit_or_opening_lane():
    from jotr.object_recovery import Span, repack_static_lanes

    anchor = (.40, 0., 0.)
    nearby = (.43, 0., 0.)
    left = {"kind": "static", "spans": [Span(0, 0, 1000, anchor, anchor)]}
    bridge = Span(0, 1000, 1300, nearby, nearby)
    overlap = Span(1, 100, 800, nearby, nearby)
    donor = {"kind": "static", "spans": [overlap, bridge]}
    resolution = np.array([.03226, .03226, .06667])

    joined, remaining = repack_static_lanes([left, donor], resolution, 1000, reconnect=True)
    assert joined["spans"] == [*left["spans"], Span(0, 1000, 1300, anchor, nearby)]
    assert remaining["spans"] == [overlap]
    assert repack_static_lanes([left], resolution, 1000, reconnect=True, overflow=[donor]) == [joined]


def test_reconnect_checks_each_observation_against_fixed_anchor():
    from jotr.object_recovery import Span, reconnect_unallocated_static

    anchor = (.4, .5, 0.)
    low = (.4, .44, 0.)
    high = (.4, .56, 0.)
    receiver = {"kind": "static", "spans": [Span(0, 0, 1000, anchor, low)]}
    nearby = Span(0, 900, 1200, high, high)
    too_far = Span(0, 1200, 1400, (.4, .61, 0.), (.4, .61, 0.))
    resolution = np.array([.03226, .03226, .06667])
    [joined] = reconnect_unallocated_static([receiver], [nearby, too_far], resolution, 1000)
    assert joined["spans"] == [*receiver["spans"], Span(0, 1000, 1200, anchor, high)]


def test_unresolved_motion_leadin_keeps_only_unchanged_unprotected_pcm():
    from jotr.object_recovery import Span, reconnect_static_motion_leadins

    position = (-.84, 0., .6)
    moving = (-.6, 0., .6)
    static = {"kind": "static", "spans": [Span(0, 0, 100, position, position)]}
    motion = Span(0, 100, 300, position, moving)
    runs = [[(0, 140, position), (140, 300, moving)]]
    audio = np.ones((300, 1), dtype=np.float32)
    resolution = np.array([.03226, .03226, .06667])
    [joined] = reconnect_static_motion_leadins(
        [static], [motion, motion], runs, {}, audio, 1000, resolution)
    assert joined["spans"] == [*static["spans"], Span(0, 100, 140, position, position)]
    assert reconnect_static_motion_leadins(
        [static], [motion], runs, {0: [(100, 300)]}, audio, 1000, resolution) == [static]

    tail = {"kind": "static", "spans": [Span(0, 300, 400, moving, moving)]}
    runs = [[(0, 240, position), (240, 400, moving)]]
    audio = np.ones((400, 1), dtype=np.float32)
    [joined] = reconnect_static_motion_leadins([tail], [motion], runs, {}, audio, 1000, resolution)
    assert joined["spans"] == [Span(0, 240, 300, moving, moving), *tail["spans"]]
    assert reconnect_static_motion_leadins(
        [tail], [motion], runs, {0: [(250, 275)]}, audio, 1000, resolution) == [tail]


def test_bed_motion_leadin_admits_a_nearby_plateau_but_not_protected_motion():
    from jotr.object_recovery import Span, reconnect_static_motion_leadins

    anchor, plateau, moving = (1., 1., 0.), (1., .89, 0.), (.5, .7, .4)
    group = {"kind": "static", "spans": [Span(0, 0, 100, anchor, anchor)]}
    unresolved = [Span(0, 100, 300, plateau, moving)]
    runs = [[(0, 100, anchor), (100, 160, plateau), (160, 300, moving)]]
    audio = np.ones((300, 1), dtype=np.float32)
    resolution = np.full(3, .03)
    # The stationary block starts at the candidate edge. Only integrated
    # recovery can use a neighboring observation as proof of continuation.
    [joined] = reconnect_static_motion_leadins(
        [group], unresolved, runs, {}, audio, 1000, resolution, object_bed=True)
    assert joined["spans"] == [*group["spans"], Span(0, 100, 160, anchor, plateau)]
    assert reconnect_static_motion_leadins(
        [group], unresolved, runs, {0: [(100, 160)]}, audio, 1000, resolution,
        object_bed=True) == [group]


def test_disjoint_static_merge_keeps_dominant_anchor_and_respects_overlap():
    from jotr.object_recovery import Span, merge_disjoint_static_tracks

    anchor = (.5, .5, 0.)
    neighbor = (.5, .56, 0.)
    far_side = (-.02, .5, 0.)
    def track(*spans):
        return {"kind": "static", "spans": list(spans)}

    dominant = track(Span(0, 0, 100, anchor, anchor), Span(0, 200, 300, anchor, anchor))
    sparse = track(Span(1, 100, 190, neighbor, neighbor))
    simultaneous = track(Span(2, 50, 210, neighbor, neighbor))
    separate = track(Span(3, 100, 190, far_side, far_side))
    result = merge_disjoint_static_tracks(
        [dominant, sparse, simultaneous, separate], np.array([.03226, .03226, .06667]))
    assert result[0]["spans"] == [
        dominant["spans"][0], Span(1, 100, 190, anchor, neighbor), dominant["spans"][1]]
    assert result[1:] == [simultaneous, separate]


def test_static_seam_consolidation_keeps_pcm_timing_and_simultaneous_lane():
    from jotr.object_recovery import Span, consolidate_static_seams

    left, middle, right = (.40, 0., 0.), (.45, 0., 0.), (.50, 0., 0.)
    first = {"kind": "static", "spans": [
        Span(0, 0, 100, left, left), Span(0, 100, 200, left, middle)]}
    second = {"kind": "static", "spans": [Span(0, 200, 300, right, right)]}
    overlap = {"kind": "static", "spans": [Span(1, 150, 250, middle, middle)]}

    joined, independent = consolidate_static_seams(
        [first, second, overlap], np.array([.03226, .03226, .06667]))
    assert joined["spans"] == [
        Span(0, 0, 100, middle, left), Span(0, 100, 200, middle, middle),
        Span(0, 200, 300, middle, right)]
    assert independent is overlap


def test_object_bed_preference_merges_nearby_visits_and_keeps_off_bed_events():
    from jotr.object_recovery import Span, is_short_isolated_object, merge_disjoint_static_tracks

    def lane(carrier, lo, hi, position):
        return {"kind": "static", "spans": [Span(carrier, lo, hi, position, position)]}

    bed = lane(0, 0, 1000, (1., 1., 0.))
    nearby = lane(1, 1000, 1500, (.90, 1., 0.))
    overlap = lane(2, 500, 1250, (.90, 1., 0.))
    off_bed = lane(3, 1000, 1500, (.50, .50, .5))
    resolution = np.array([.03226, .03226, .06667])
    result = merge_disjoint_static_tracks(
        [bed, nearby, overlap, off_bed], resolution, favor_object_bed=True)
    assert len(result) == 3
    assert result[0]["spans"] == [
        bed["spans"][0], Span(1, 1000, 1500, (1., 1., 0.), (.90, 1., 0.))]
    assert result[1:] == [overlap, off_bed]
    assert is_short_isolated_object(nearby, 1000, [])
    assert not is_short_isolated_object(off_bed, 1000, [])


def test_object_bed_repack_can_rejoin_a_seam_without_moving_a_conflicting_visit():
    from jotr.object_recovery import Span, repack_static_lanes

    anchor, neighbor = (1., 1., 0.), (.89, 1., 0.)
    first = Span(0, 0, 1000, anchor, anchor)
    later = Span(2, 2000, 4000, anchor, anchor)
    seam = Span(0, 1000, 1500, neighbor, neighbor)
    overlap = Span(1, 2300, 2500, neighbor, neighbor)
    groups = [{"kind": "static", "spans": [first, later]},
              {"kind": "static", "spans": [seam, overlap]}]
    resolution = np.array([.03226, .03226, .06667])
    joined, independent = repack_static_lanes(
        groups, resolution, 1000, reconnect=True, carrier_runs=True, object_bed=True)
    assert joined["spans"] == [first, Span(0, 1000, 1500, anchor, neighbor), later]
    assert independent["spans"] == [overlap]


def test_coincident_static_tracks_merge_with_only_brief_overlap_returned_to_carrier():
    from jotr.object_recovery import Span, consolidate_coincident_static

    point = (1., 1., 0.)
    left = {"kind": "static", "spans": [Span(0, 0, 11000, point, point)]}
    right = {"kind": "static", "spans": [Span(1, 10900, 11000, point, point), Span(2, 11000, 20000, point, point)]}
    [joined], overlap = consolidate_coincident_static([left, right], 1000)
    assert overlap == 100
    assert joined["spans"] == [left["spans"][0], Span(2, 11000, 20000, point, point)]
    far = replace(right["spans"][0], end_position=(1., .7, 0.))
    separate = [left, dict(right, spans=[far, right["spans"][1]])]
    assert consolidate_coincident_static(separate, 1000) == (separate, 0)


def test_collision_trimming_avoids_splitting_audible_pcm():
    from jotr.object_recovery import Span, audible_owner_switches, consolidate_coincident_static

    rate = 1000
    point = (1., 1., 0.)
    left = {"kind": "static", "spans": [Span(0, 0, 11000, point, point)]}
    right = {"kind": "static", "spans": [Span(1, 10900, 20000, point, point)]}
    audio = np.ones((20000, 2), dtype=np.float32)
    groups = [left, right]
    assert consolidate_coincident_static(groups, rate, audio=audio) == (groups, 0)

    audio[11000:11020, 1] = 0
    merged, overlap = consolidate_coincident_static(groups, rate, audio=audio)
    assert overlap == 100
    assert merged[0]["spans"] == [left["spans"][0], Span(1, 11000, 20000, point, point)]
    assert audible_owner_switches(merged, audio, rate) <= audible_owner_switches(groups, audio, rate)


def test_unassigned_bed_visit_rejoins_across_exact_silence_only():
    from jotr.object_recovery import Span, reconnect_unallocated_static

    position = (1., 1., 0.)
    nearby = (.96, 1., 0.)
    original = Span(0, 0, 1000, position, position)
    visits = [Span(0, 1050, 1400, position, position),
              Span(0, 1400, 1900, nearby, nearby)]
    group = {"kind": "static", "spans": [original]}
    audio = np.ones((1900, 1))
    audio[1000:1050] = 0
    settings = dict(object_bed=True, group_visits=True, audio=audio)
    resolution = np.full(3, .03)
    [joined] = reconnect_unallocated_static([group], visits, resolution, 1000, **settings)
    assert [(span.start, span.end, span.position) for span in joined["spans"]] == [
        (0, 1000, position), (1050, 1400, position), (1400, 1900, position)]
    audio[1025, 0] = .001
    assert reconnect_unallocated_static([group], visits, resolution, 1000, **settings) == [group]


def test_static_anchor_uses_audio_energy_without_extending_coordinate_range():
    from jotr.object_recovery import Span, refine_static_anchors

    original, preferred, edge = (1., 1., 0.), (1., .96, 0.), (1., .9, 0.)
    spans = [Span(0, 0, 100, original, original),
             Span(0, 100, 120, original, preferred),
             Span(0, 120, 220, original, edge)]
    audio = np.full((220, 1), .01)
    audio[100:120] = .8
    group = {"kind": "static", "spans": spans}
    [result] = refine_static_anchors([group], audio)
    assert [(s.start, s.end, s.position, s.end_position) for s in result["spans"]] == [
        (s.start, s.end, preferred, s.end_position) for s in spans]


def test_split_static_excursion_rejoins_from_more_than_one_neighbor():
    from jotr.object_recovery import Span, reconnect_bracketed_static

    anchor, near, nearer = (.80, 0., 0.), (.83, 0., 0.), (.81, 0., 0.)
    left = Span(0, 0, 200, anchor, anchor)
    right = Span(0, 400, 600, anchor, anchor)
    first = Span(0, 200, 300, near, near)
    second = Span(0, 300, 400, nearer, nearer)
    overlap = Span(1, 220, 380, near, near)
    groups = [{"kind": "static", "spans": spans} for spans in
              ([left, right], [first], [second], [overlap])]
    resolution = np.array([.03226, .03226, .06667])
    joined, independent = reconnect_bracketed_static(groups, resolution, 1000)
    assert joined["spans"] == [left, Span(0, 200, 300, anchor, near),
                               Span(0, 300, 400, anchor, nearer), right]
    assert independent is groups[3]


def test_static_gap_rejoins_nearby_residual_without_taking_owned_or_moving_audio():
    from collections import defaultdict
    from jotr.object_recovery import Span, bridge_static_gaps

    anchor, neighbor, far = (.80, 0., 0.), (.83, 0., 0.), (.60, 0., 0.)
    left = Span(0, 0, 100, anchor, anchor)
    right = Span(0, 160, 300, anchor, anchor)
    resolution = np.array([.03226, .03226, .06667])
    for point, protected, expected in (
        (neighbor, [], 1), (neighbor, [(125, 135)], 0), (far, [], 0),
    ):
        lane = {"kind": "static", "spans": [left, right]}
        runs = [[(0, 100, anchor), (100, 160, point), (160, 300, anchor)]]
        claimed = defaultdict(list, {0: protected})
        assert bridge_static_gaps([lane], runs, claimed, 1000, resolution=resolution) == expected
        middle = [Span(0, 100, 160, anchor, neighbor)] if expected else []
        assert lane["spans"] == [left, *middle, right]


def test_object_bed_gap_requires_a_shared_layout_point_and_unclaimed_pcm():
    from jotr.object_recovery import Span, bridge_static_gaps

    anchor, neighbor, other = (1., 1., 0.), (.89, 1., 0.), (1., .57735, 0.)
    left = Span(0, 0, 100, anchor, anchor)
    right = Span(0, 1100, 1300, anchor, anchor)
    resolution = np.array([.03226, .03226, .06667])
    for point, protected, expected in (
        (neighbor, [], 1), (neighbor, [(300, 400)], 0), (other, [], 0),
    ):
        lane = {"kind": "static", "spans": [left, right]}
        runs = [[(0, 100, anchor), (100, 1100, point), (1100, 1300, anchor)]]
        assert bridge_static_gaps([lane], runs, {0: protected}, 1000, resolution=resolution,
                                  object_bed=True) == expected
        middle = [Span(0, 100, 1100, anchor, neighbor)] if expected else []
        assert lane["spans"] == [left, *middle, right]


def test_motion_turnaround_owns_observed_bridge_but_not_an_unobserved_gap():
    from jotr.object_recovery import Span, link_motion

    rate = 8000
    turn = (0., 0., 0.)
    start = (-.3, 0., 0.)
    approach = Span(0, 0, rate, start, turn, end_direction=(.1, 0., 0.))
    departure = Span(0, rate + 400, 2 * rate, turn, start, start_direction=(-.1, 0., 0.))
    samples = np.sin(2 * np.pi * 500 * np.arange(2 * rate) / rate).astype(np.float32)[:, None]
    groups = link_motion([approach, departure], samples, rate, None, np.full(3, .05),
                         [[(rate, rate + 400, turn)]], [[]])
    assert len(groups) == 1
    assert groups[0]["spans"][0].end == departure.start
    assert groups[0]["motion_links"][0]["rule"] == "turnaround_at_observed_position"

    disconnected = link_motion([approach, departure], samples, rate, None, np.full(3, .05),
                               [[(rate, rate + 200, turn)]], [[]])
    assert len(disconnected) == 2


def test_partial_decoder_attribution_does_not_release_motion_to_static():
    from jotr.object_recovery import object_plan

    rate = 8000
    motion = [
        (0., .10, 0.),
        (.10, .10, .05),
        (.20, .40, .10),
        (.60, .10, .15),
        (.70, .10, .20),
    ]
    track = {"trajectory": [{"time_seconds": start, "duration_seconds": duration,
                             "x": x, "y": 0., "z": 0.}
                            for start, duration, x in motion]}
    audio = np.sin(2 * np.pi * 500 * np.arange(int(.8 * rate)) / rate).astype(np.float32)[:, None]
    controls = {"objectAssociations": [{"objectId": "motion", "kind": "dynamic",
                                        "startSample": 0, "endSample": rate // 10, "element": 1}]}
    groups, report = object_plan([track], audio, rate, controls, 108)

    assert [group["kind"] for group in groups] == ["dynamic"]
    assert report["protected_unassigned_motion_frames"] == int(.7 * rate)


def test_motion_handoff_across_missing_update_keeps_gap_outside_object():
    from jotr.object_recovery import Span, link_motion

    rate = 8000
    gap = round(.032 * rate)
    old = Span(0, 0, rate, (-.5, 0., 0.), (0., 0., 0.), end_direction=(.15, 0., 0.))
    new = Span(1, rate + gap, 2 * rate, (.30, 0., 0.), (.6, 0., 0.),
               start_direction=(.15, 0., 0.))
    signal = np.sin(2 * np.pi * 500 * np.arange(2 * rate) / rate).astype(np.float32)
    audio = np.column_stack([signal, signal])
    args = (audio, rate, None, np.full(3, .03), [[], []], [[], []])
    groups = link_motion([old, new], *args)
    assert groups[0]["spans"] == [old, new]
    assert groups[0]["motion_links"][0]["rule"] == "motion_across_missing_update"

    crossing = Span(1, new.start, new.end, (.30, 0., 0.), (-.2, 0., 0.),
                    start_direction=(-.15, 0., 0.))
    assert len(link_motion([old, crossing], *args)) == 2


def test_fast_periodic_motion_does_not_treat_coordinate_switching_as_a_sweep():
    from jotr.object_recovery import periodic_motion

    rate = 8000
    width = round(.032 * rate)
    cycle = [-.9, -.65, -.16, .35, .76, .9, .65, .16, -.35, -.76]

    def blocks(values):
        return [(i * width, (i + 1) * width, (x, .25, .4)) for i, x in enumerate(values)]

    resolution = np.array([.03226, .03226, .06667])
    spans = periodic_motion(0, blocks(cycle * 3 + [cycle[0]]), resolution, rate)
    assert [(s.start, s.end) for s in spans] == [(0, 31 * width)]
    assert periodic_motion(0, blocks([-.9, .9] * 20), resolution, rate) == []


def test_decoder_overlap_preserves_identity_outside_shared_mixture():
    from jotr.object_recovery import confirmed_associations

    position = (0., 0., 0.)
    controls = {"objectAssociations": [
        {"objectId": "a", "kind": "dynamic", "element": 1, "startSample": 0, "endSample": 80},
        {"objectId": "b", "kind": "dynamic", "element": 1, "startSample": 60, "endSample": 100},
    ]}
    recovered, claimed, ambiguities = confirmed_associations(controls, [[(0, 100, position)]], 100)
    assert [(group["input_id"], group["spans"][0].start, group["spans"][0].end)
            for group in recovered] == [("a", 0, 60), ("b", 80, 100)]
    assert claimed[0] == [(0, 80), (60, 100)]
    assert [row["carrier_frames_held_in_residual"] for row in ambiguities] == [20, 20]


def test_position_projection_holds_last_observed_across_carriers_and_preserves_unknown_lead():
    from jotr.adm_rebuild import _recovery_blocks, _source_timed_blocks
    from jotr.io import adm_block_position

    def channel(points):
        root = ET.Element("audioChannelFormat")
        for start, end, x in points:
            block = ET.SubElement(root, "audioBlockFormat", rtime=f"00:00:{start:02}",
                                  duration=f"00:00:{end-start:02}")
            if x is not None:
                ET.SubElement(block, "cartesian").text = "1"
                ET.SubElement(block, "position", coordinate="X").text = str(x)
                ET.SubElement(block, "position", coordinate="Y").text = "1"
        return _source_timed_blocks(root, 0., 6.)

    sources = {"a": channel([(0, 1, None), (1, 2, .1)]),
               "b": channel([(0, 2, -.9), (2, 4, None), (4, 6, .4)])}
    group = {"object_kind": "dynamic", "spans": [[0., 2.], [4., 6.]],
             "_span_elements": ["a", "b"]}
    blocks, held, unknown = _recovery_blocks(group, sources, 6.)
    assert [adm_block_position(node) for node in blocks] == [(.1, 1., 0.), (.1, 1., 0.), (.4, 1., 0.)]
    assert held == [[2., 4.]]
    assert unknown == [[0., 1.]]

    group = {"object_kind": "residual", "spans": [[0., 6.]], "_span_elements": ["b"]}
    blocks, held, unknown = _recovery_blocks(group, sources, 6.)
    assert [adm_block_position(node)[0] for node in blocks] == [-.9, -.9, .4]
    assert held == [[2., 4.]]
    assert unknown == []


def test_recovery_keeps_decoder_interpolation_at_250_samples_and_jumps_after_a_gap():
    from jotr.adm_rebuild import _normalize_interpolation_lengths, _recovery_blocks, _source_timed_blocks
    from jotr.io import adm_time_seconds

    rate = 48000
    channel = ET.Element("audioChannelFormat")
    for start, x in (("00:00:00.000", 0), ("00:00:00.032", .5), ("00:00:00.064", -.5)):
        block = ET.SubElement(channel, "audioBlockFormat", rtime=start, duration="00:00:00.032")
        ET.SubElement(block, "position", coordinate="X").text = str(x)
        ET.SubElement(block, "position", coordinate="Y").text = "0"
        ET.SubElement(block, "jumpPosition", interpolationLength="250").text = "1"
    _normalize_interpolation_lengths(channel, decoder_sample_rate=rate)
    group = {"object_kind": "dynamic", "spans": [[0., .050], [.064, .096]],
             "_span_elements": ["a", "a"]}
    blocks, held, unknown = _recovery_blocks(group, {"a": _source_timed_blocks(channel, 0., .096)}, .096)
    # An ownership split 96 frames into the 250-frame ramp should project
    # exactly the same automation as one uninterrupted source interval.
    split = dict(group, spans=[[0., .034], [.034, .050], [.064, .096]],
                 _span_elements=["a", "a", "a"])
    projected, split_held, split_unknown = _recovery_blocks(
        split, {"a": _source_timed_blocks(channel, 0., .096)}, .096)
    assert [ET.tostring(block) for block in projected] == [ET.tostring(block) for block in blocks]
    assert (split_held, split_unknown) == (held, unknown)
    assert [round(float(b.find("jumpPosition").get("interpolationLength")) * rate) for b in blocks] == [0, 250, 0, 0]
    assert [float(b.find("position[@coordinate='X']").text) for b in blocks] == [0., .5, .5, -.5]
    assert [round(adm_time_seconds(b.get("rtime")) * rate) for b in blocks] == [0, 1536, 2400, 3072]
    assert [(b.get("rtime"), b.get("duration"), b.find("jumpPosition").get("interpolationLength"))
            for b in blocks] == [
        ("00:00:00.00000", "00:00:00.03200", "0.000000"),
        ("00:00:00.03200", "00:00:00.01800", "0.005208"),
        ("00:00:00.05000", "00:00:00.01400", "0.000000"),
        ("00:00:00.06400", "00:00:00.03200", "0.000000"),
    ]
    assert held == [[.050, .064]]
    assert unknown == []

    # Automation importers that use block-start keyframes also need an
    # explicit endpoint on a held plateau, immediately before a jump.
    anchored, _, _ = _recovery_blocks(
        group, {"a": _source_timed_blocks(channel, 0., .096)}, .096, sample_rate=rate)
    starts = [round(adm_time_seconds(b.get("rtime")) * rate) for b in anchored]
    assert starts == [0, 1535, 1536, 2400, 3071, 3072]
    assert [float(b.find("position[@coordinate='X']").text) for b in anchored] == [
        0., 0., .5, .5, .5, -.5]
    assert [round(float(b.find("jumpPosition").get("interpolationLength")) * rate)
            for b in anchored] == [0, 0, 250, 0, 0, 0]
    ends = [round((adm_time_seconds(b.get("rtime")) + adm_time_seconds(b.get("duration"))) * rate)
            for b in anchored]
    assert ends == starts[1:] + [4608]


def test_repeated_motion_links_across_carriers_only_with_repeated_pcm():
    from jotr.object_recovery import Span, link_repeated_motion

    rate = 8000
    window = rate // 10
    samples = np.random.default_rng(71).normal(0, .05, 2 * rate).astype(np.float32)
    audio = np.zeros((9 * rate, 3), dtype=np.float32)
    blocks, groups = [], []
    for carrier, start in enumerate((0, 3 * rate, 6 * rate)):
        visits = [(start + i * window, start + (i + 1) * window, (-.5 + i * .05, 0., 0.))
                  for i in range(20)]
        blocks.append(visits)
        groups.append({"spans": [Span(carrier, start, start + len(samples), visits[0][2],
                                      visits[-1][2], motion_density=1.)]})
        audio[start:start + len(samples), carrier] = samples if carrier < 2 else samples[::-1]

    result = link_repeated_motion(groups, blocks, audio, rate, None, np.array([.05, 0., 0.]))
    assert [[span.carrier for span in group["spans"]] for group in result] == [[0, 1], [2]]
    assert result[0]["motion_links"][0]["pcm_correlation"] > .99


def test_short_motion_repeats_keep_the_original_gap_and_both_paths():
    from jotr.object_recovery import Span, link_repeated_motion

    rate = 8000
    step = rate // 10
    audio = np.zeros((rate * 4, 1), dtype=np.float32)
    repeat = np.random.default_rng(71).normal(0, .05, step * 9)
    path = [(-.5 + i * .1, 0., 0.) for i in range(9)]
    groups, blocks = [], []
    for start, waveform in ((0, repeat), (rate, repeat), (rate * 2, repeat[::-1])):
        end = start + len(repeat)
        audio[start:end, 0] = waveform
        blocks.extend((start + i * step, start + (i + 1) * step, position)
                      for i, position in enumerate(path))
        groups.append({"spans": [Span(0, start, end, path[0], path[-1], motion_density=1.)]})
    merged, unrelated = link_repeated_motion(groups, [blocks], audio, rate, None,
                                              np.array([.05, 0., 0.]), short=True)
    assert merged["spans"] == groups[0]["spans"] + groups[1]["spans"]
    assert unrelated is groups[2]


def test_bed_edit_extends_to_quiet_pcm_without_claiming_protected_motion():
    from jotr.object_recovery import (
        Span, audible_owner_switches, extend_bed_visits_to_quiet_boundaries,
    )

    rate = 1000
    anchor = (1., 1., 0.)
    nearby = (.96, 1., 0.)
    audio = np.ones((1000, 1), dtype=np.float32)
    audio[550:580] = 0
    groups = [{"kind": "static", "spans": [Span(0, 0, 500, anchor, anchor)]}]
    runs = [[(0, 500, anchor), (500, 1000, nearby)]]

    extended, count = extend_bed_visits_to_quiet_boundaries(groups, runs, {}, audio, rate)
    assert count == 1
    extension = extended[0]["spans"][1]
    assert (extension.start, extension.position, extension.end_position) == (500, anchor, nearby)
    assert audible_owner_switches(extended, audio, rate) == 0
    assert extend_bed_visits_to_quiet_boundaries(
        groups, runs, {0: [(520, 900)]}, audio, rate) == (groups, 0)
    off_bed = [[(0, 500, anchor), (500, 1000, (.5, .5, .5))]]
    assert extend_bed_visits_to_quiet_boundaries(groups, off_bed, {}, audio, rate) == (groups, 0)


def test_quiet_extension_checks_pcm_headroom_across_overlapping_carriers():
    from jotr.object_recovery import Span, extend_bed_visits_to_quiet_boundaries

    anchor = (1., 1., 0.)
    rate = 1000
    audio = np.full((1000, 2), .4, dtype=np.float32)
    audio[550:580, 0] = 0
    groups = [{"kind": "static", "spans": [Span(0, 0, 500, anchor, anchor),
                                          Span(1, 510, 1000, anchor, anchor)]}]
    runs = [[(0, 1000, anchor)], [(0, 1000, anchor)]]
    # The second carrier has no quiet boundary to its left.
    extended, count = extend_bed_visits_to_quiet_boundaries(
        groups, runs, {1: [(0, 510)]}, audio, rate, neutral_carriers={0, 1})
    assert count == 1
    assert extended[0]["sums_coincident_pcm"]
    assert any(span.carrier == 0 and span.start == 500 and span.end > 510
               for span in extended[0]["spans"])
    audio[:, 1] *= 2
    assert extend_bed_visits_to_quiet_boundaries(
        groups, runs, {1: [(0, 510)]}, audio, rate, neutral_carriers={0, 1}) == (groups, 0)
    assert extend_bed_visits_to_quiet_boundaries(
        groups, runs, {1: [(0, 510)]}, audio, rate, neutral_carriers={0}) == (groups, 0)


def test_truncated_motion_restart_requires_same_pcm_and_preserves_gap():
    from jotr.object_recovery import Span, link_truncated_motion_repeats

    rate = 8000
    step = rate // 10
    first_start, second_start = 0, 25 * step
    trajectory = [(start + i * step, start + (i + 1) * step, (-.8 + i * .04, 0., 0.))
                  for start, count in ((first_start, 24), (second_start, 19))
                  for i in range(count)]
    first = Span(0, first_start, 24 * step, trajectory[0][2], trajectory[23][2], motion_density=1.)
    second = Span(0, second_start, 44 * step, trajectory[24][2], trajectory[-1][2], motion_density=1.)
    groups = [{"kind": "dynamic", "spans": [visit]} for visit in (first, second)]
    audio = np.random.default_rng(71).normal(0, .05, (44 * step, 1)).astype(np.float32)
    resolution = np.array([.04, 0., 0.])

    assert link_truncated_motion_repeats(groups, [trajectory], audio, rate, None, resolution) == groups
    audio[second_start:second.end] = audio[:second.end - second.start]
    [joined] = link_truncated_motion_repeats(groups, [trajectory], audio, rate, None, resolution)
    assert joined["spans"] == [first, second]
    assert joined["motion_links"][0]["pcm_correlation"] > .99


def test_same_bed_anchor_can_sum_without_clipping_or_losing_carrier_ownership():
    from jotr.object_recovery import Span, sum_coincident_bed_lanes

    rate = 8000
    point = (1., 1., 0.)
    groups = [
        {"kind": "static", "spans": [Span(0, 0, 100, point, point)]},
        {"kind": "static", "spans": [Span(1, 80, 160, point, point)]},
    ]
    audio = np.ones((160, 2), dtype=np.float32) * .75
    assert sum_coincident_bed_lanes(groups, audio, rate, {0, 1}) == groups
    audio *= .5
    assert sum_coincident_bed_lanes(groups, audio, rate, {0}) == groups
    [merged] = sum_coincident_bed_lanes(groups, audio, rate, {0, 1})
    assert merged["sums_coincident_pcm"]
    assert merged["spans"] == [group["spans"][0] for group in groups]


def test_bed_gap_under_second_carrier_keeps_both_contributions():
    from jotr.object_recovery import Span, audible_owner_switches, join_overlapping_static_gaps

    rate = 1000
    anchor = (1., 1., 0.)
    before = Span(0, 100, 300, anchor, anchor)
    after = Span(0, 500, 700, anchor, anchor)
    intervening = Span(1, 300, 500, anchor, anchor)
    groups = [{"kind": "static", "spans": [before, intervening, after]}]
    runs = [[(0, 800, anchor)], [(0, 800, anchor)]]
    audio = np.full((800, 2), .2, dtype=np.float32)
    changed, joins = join_overlapping_static_gaps(groups, runs, {}, audio, rate, {0, 1})
    assert joins == 1
    assert changed[0]["sums_coincident_pcm"]
    assert Span(0, 300, 500, anchor, anchor) in changed[0]["spans"]
    assert audible_owner_switches(changed, audio, rate) == audible_owner_switches(groups, audio, rate) - 2

    assert join_overlapping_static_gaps(
        groups, runs, {0: [(390, 410)]}, audio, rate, {0, 1}) == (groups, 0)
    audio[300:500, :] = .6
    assert join_overlapping_static_gaps(groups, runs, {}, audio, rate, {0, 1}) == (groups, 0)


def test_bed_gap_tolerance_shrinks_away_from_layout_point():
    from jotr.object_recovery import Span, join_overlapping_static_gaps

    rate = 1000
    audio = np.full((1000, 2), .2, dtype=np.float32)
    for anchor, expected_joins in [((1., 1., 0.), 1), ((1., .82, 0.), 0)]:
        before = Span(0, 0, 200, anchor, anchor)
        after = Span(0, 850, 1000, anchor, anchor)
        overlapping = Span(1, 200, 850, anchor, anchor)
        groups = [{"kind": "static", "spans": [before, overlapping, after]}]
        runs = [[(0, 1000, anchor)], [(0, 1000, anchor)]]

        result, joins = join_overlapping_static_gaps(groups, runs, {}, audio, rate, {0, 1})

        assert joins == expected_joins
        if expected_joins:
            assert Span(0, 200, 850, anchor, anchor) in result[0]["spans"]
        else:
            assert result == groups


def test_bed_cluster_checks_combined_headroom_and_preserves_distant_lanes():
    from jotr.object_recovery import Span, consolidate_bed_clusters

    bed = (1., .57735, 0.)
    positions = (bed, (1., .45, 0.), (1., .71, 0.), (1., 0., .55))
    groups = [{"kind": "static", "spans": [Span(i, 0, 20, p, p)]}
              for i, p in enumerate(positions)]
    audio = np.full((20, 4), .4, dtype=np.float32)
    result = consolidate_bed_clusters(groups, audio, {0, 1, 2, 3})
    assert len(result) == 3
    assert sum(len(group["spans"]) for group in result) == 4
    assert result[0]["sums_coincident_pcm"]
    assert result[-1] is groups[-1]

    audio *= .5
    merged, distant = consolidate_bed_clusters(groups, audio, {0, 1, 2, 3})
    assert distant is groups[-1]
    [anchor] = {span.position for span in merged["spans"]}
    assert np.linalg.norm(np.subtract(anchor, bed)) < .045
    observations = np.asarray(positions[:3])
    assert np.square(observations - anchor).sum() < np.square(observations - bed).sum()
    assert {span.end_position for span in merged["spans"]} == set(positions[:3])


def test_bed_candidate_pool_keeps_nearby_off_bed_lanes_separate():
    from jotr.object_recovery import Span, merge_disjoint_static_tracks

    positions = [(1., .57735, 0.), (1., .47, 0.), (.5, .5, .5), (.52, .5, .5)]
    groups = [{"kind": "static", "spans": [Span(0, i * 20, i * 20 + 20, point, point)]}
              for i, point in enumerate(positions)]
    merged, *off_bed = merge_disjoint_static_tracks(groups, np.full(3, .03), bed_only=True)
    assert off_bed == groups[2:]
    assert len({span.position for span in merged["spans"]}) == 1
    assert [span.end_position for span in merged["spans"]] == positions[:2]


def test_disjoint_bed_edge_merge_keeps_off_bed_energy_and_simultaneous_visits_separate():
    from jotr.object_recovery import Span, consolidate_disjoint_bed_edges

    left, right = (1., .3871, 0.), (.9355, .4194, 0.)
    outside = (.871, .3871, 0.)
    audio = np.full((200, 2), .3, np.float32)
    a = {"kind": "static", "spans": [Span(0, 0, 100, left, left)]}
    b = {"kind": "static", "spans": [Span(1, 100, 199, right, right),
                                      Span(1, 199, 200, right, outside)]}
    [merged] = consolidate_disjoint_bed_edges([a, b], audio)
    assert len({span.position for span in merged["spans"]}) == 1
    assert [span.end_position for span in merged["spans"]] == [left, right, outside]

    loud_outside = dict(b, spans=[Span(1, 100, 180, right, right), Span(1, 180, 200, right, outside)])
    concurrent = dict(b, spans=[Span(1, 50, 200, right, right)])
    assert consolidate_disjoint_bed_edges([a, loud_outside], audio) == [a, loud_outside]
    assert consolidate_disjoint_bed_edges([a, concurrent], audio) == [a, concurrent]


def test_bed_short_motion_uses_one_speaker_neighborhood():
    from jotr.object_recovery import Span, is_short_isolated_object

    start = (1., .57735, 0.)
    near = (1., .55, 0.)
    other = (1., 1., 0.)
    group = {"kind": "dynamic", "identity_source": "continuous_carrier_motion",
             "spans": [Span(0, 0, 2000, start, near)]}
    assert is_short_isolated_object(group, 1000, [[(0, 1000, start), (1000, 2000, near)]])
    group["spans"] = [Span(0, 0, 2000, start, other)]
    assert not is_short_isolated_object(group, 1000, [[(0, 1000, start), (1000, 2000, other)]])


def test_short_off_bed_gap_can_rejoin_the_same_object_without_taking_claimed_pcm():
    from jotr.object_recovery import Span, join_overlapping_static_gaps

    rate = 1000
    anchor = (.55, .25, .4)
    close = (.55, .37, .4)
    far = (.55, .43, .4)
    before = Span(0, 100, 300, anchor, anchor)
    after = Span(0, 450, 700, anchor, anchor)
    groups = [{"kind": "static", "spans": [before, after]}]
    audio = np.full((800, 1), .2, dtype=np.float32)

    def join(point, claimed=None):
        runs = [[(0, 300, anchor), (300, 450, point), (450, 800, anchor)]]
        return join_overlapping_static_gaps(
            groups, runs, claimed or {}, audio, rate, {0}, same_lane=True)

    [group], restored = join(close)
    assert restored == 1
    assert group["spans"] == [before, Span(0, 300, 450, anchor, close), after]
    assert join(far) == (groups, 0)
    assert join(close, {0: [(350, 375)]}) == (groups, 0)


def test_static_cut_alignment_preserves_direct_handoffs_and_mixed_lanes():
    from jotr.object_recovery import Span, reduce_static_cut_impulses

    rate = 48000
    position = (1., 1., 0.)
    audio = np.full((3000, 2), .02, dtype=np.float32)
    audio[819:821] = 0.
    audio[1439:1441] = 0.
    static = {"kind": "static", "spans": [Span(0, 800, 1500, position, position)]}
    dynamic = {"kind": "dynamic", "spans": [Span(0, 1500, 2400, position, position)]}
    mixed = {"kind": "static", "sums_coincident_pcm": True,
             "spans": [Span(1, 800, 1500, position, position)]}
    adjusted, measurements = reduce_static_cut_impulses([static, dynamic, mixed], audio, rate, {0, 1})
    assert adjusted[0]["spans"] == [Span(0, 820, 1500, position, position)]
    assert adjusted[1:] == [dynamic, mixed]
    assert len(measurements) == 1
    assert measurements[0][1] == 0.


def test_spatial_mixture_detection_holds_only_the_corroborated_carrier():
    from jotr.object_recovery import object_plan, residual_activity

    rate = 8000
    rng = np.random.default_rng(373)
    reference = rng.normal(0, .04, (rate, 2))
    mixed = reference @ [.6, .8]
    audio = np.column_stack([reference, mixed])
    tracks = [{"trajectory": [{"time_seconds": 0., "x": x, "y": .5, "z": 0.}]}
              for x in (-.1, .15, 0.)]
    before = audio.copy()
    groups, report = object_plan(tracks, audio, rate, {}, 20, integrated=True)
    expected_end = rate // 1024 * 1024
    assert report["spatial_mixture_protected_frames"] == expected_end
    assert residual_activity(groups, audio, rate)["element_03"][0][1] >= expected_end
    assert all(s.carrier != 2 or s.start >= expected_end for group in groups for s in group["spans"])
    np.testing.assert_array_equal(audio, before)

    audio[:, 2] = rng.normal(0, .04, rate)
    assert object_plan(tracks, audio, rate, {}, 20)[1]["spatial_mixture_protected_frames"] == 0


def test_motion_crosses_carriers_once_when_their_pcm_overlap_agrees():
    from jotr.object_recovery import Span, link_motion

    rate = 8000
    pivot = (0., 0., 0.)
    before = Span(0, 0, 8000, (-.5, 0., 0.), pivot, end_direction=(.1, 0., 0.))
    after = Span(1, 7200, 15000, pivot, (.5, 0., 0.), start_direction=(.1, 0., 0.))
    rng = np.random.default_rng(783)
    pcm = rng.normal(0, .03, (15000, 2))
    pcm[7200:8000, 1] = pcm[7200:8000, 0] * 1.05
    runs = [[(7200, 8000, pivot)], [(7200, 8000, pivot)]]
    timing = (rate, None, np.full(3, .03), runs, [[], []])
    groups = link_motion([before, after], pcm, *timing)
    assert len(groups) == 1
    first, second = groups[0]["spans"]
    assert 7200 < first.end == second.start < 8000
    assert groups[0]["motion_links"][0]["rule"] == "overlapping_linear_pcm_handoff"

    pcm[7200:8000, 1] *= -1
    assert len(link_motion([before, after], pcm, *timing)) == 2
