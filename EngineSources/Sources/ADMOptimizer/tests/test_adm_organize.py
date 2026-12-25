import struct
import xml.etree.ElementTree as ET

import numpy as np
import pytest
import soundfile as sf

from jotr.adm_organize import organize_static_objects
from jotr.adm_rebuild import _serialize_adm_xml
from jotr.bwf import read_wave_chunks, wave_chunks
from jotr.io import read_embedded_adm
from jotr.validation import validate_adm_bwf
from test_pipeline import _write_replace_fixture


def _replace_axml(source, output, payload):
    _, entries = wave_chunks(source)
    with source.open("rb") as src, output.open("wb") as dst:
        dst.write(b"RIFF\0\0\0\0WAVE")
        for entry in entries:
            if entry["id"] == b"ds64":
                continue
            data = payload if entry["id"] == b"axml" else None
            size = len(data) if data is not None else entry["size"]
            dst.write(entry["id"] + struct.pack("<I", size))
            if data is not None:
                dst.write(data)
            else:
                src.seek(entry["offset"])
                dst.write(src.read(size))
            if size & 1:
                dst.write(b"\0")
        end = dst.tell()
        dst.seek(4)
        dst.write(struct.pack("<I", end - 8))


def _replace_chna_ids(source, output, track_format_id, pack_format_id, record_index=0):
    chna = bytearray(read_wave_chunks(source, {b"chna"})[b"chna"])
    offset = 4 + record_index * 40
    chna[offset + 14:offset + 28] = track_format_id.encode("ascii").ljust(14, b"\0")
    chna[offset + 28:offset + 40] = pack_format_id.encode("ascii").ljust(12, b"\0")
    _, entries = wave_chunks(source)
    with source.open("rb") as src, output.open("wb") as dst:
        dst.write(b"RIFF\0\0\0\0WAVE")
        for entry in entries:
            if entry["id"] == b"ds64":
                continue
            payload = chna if entry["id"] == b"chna" else None
            size = len(payload) if payload is not None else entry["size"]
            dst.write(entry["id"] + struct.pack("<I", size))
            if payload is not None:
                dst.write(payload)
            else:
                src.seek(entry["offset"])
                dst.write(src.read(size))
            if size & 1:
                dst.write(b"\0")
        end = dst.tell()
        dst.seek(4)
        dst.write(struct.pack("<I", end - 8))


def _as_rf64(source, output):
    _, entries = wave_chunks(source)
    chunks = read_wave_chunks(source, {b"data"})
    frames = sf.info(source).frames
    with source.open("rb") as src, output.open("wb") as dst:
        dst.write(b"RF64\xff\xff\xff\xffWAVE")
        dst.write(b"ds64" + struct.pack("<I", 28)
                  + struct.pack("<QQQI", source.stat().st_size + 28, len(chunks[b"data"]), frames, 0))
        for entry in entries:
            size = 0xFFFFFFFF if entry["id"] == b"data" else entry["size"]
            dst.write(entry["id"] + struct.pack("<I", size))
            src.seek(entry["offset"])
            dst.write(src.read(entry["size"]))
            if entry["size"] & 1:
                dst.write(b"\0")


def _set_channel_spans(channel, spans, *, interpolation=0):
    for block in list(channel):
        if block.tag.split("}")[-1] == "audioBlockFormat":
            channel.remove(block)
    for ordinal, (start, end, xyz) in enumerate(spans, 1):
        block = ET.SubElement(channel, "audioBlockFormat",
                              audioBlockFormatID=f"AB_{channel.get('audioChannelFormatID')[3:]}_{ordinal:08X}",
                              rtime=f"00:00:{float(start):08.5f}",
                              duration=f"00:00:{float(end - start):08.5f}")
        ET.SubElement(block, "cartesian").text = "1"
        for axis, value in zip("XYZ", xyz):
            ET.SubElement(block, "position", coordinate=axis).text = str(value)
        if interpolation is not None:
            ET.SubElement(block, "jumpPosition", interpolationLength=str(interpolation)).text = "1"


def test_organize_extracts_position_audio_and_keeps_original_tracks(tmp_path):
    sample_rate = 48000
    source = _write_replace_fixture(tmp_path, objects=3, frames=sample_rate * 5)
    _, entries = wave_chunks(source)
    with source.open("rb") as stream:
        axml_entry = next(entry for entry in entries if entry["id"] == b"axml")
        stream.seek(axml_entry["offset"])
        root = ET.fromstring(stream.read(axml_entry["size"]))
    channels = [node for node in root.iter() if node.tag.split("}")[-1] == "audioChannelFormat"]
    programme = next(node for node in root.iter() if node.tag.split("}")[-1] == "audioProgramme")
    programme.set("end", "00:00:05.00000")
    target = (-100.0, -18.8, 33.3)
    other = (22.0, 15.0, -4.0)
    _set_channel_spans(channels[0], [(0, 5, target)])
    _set_channel_spans(channels[1], [(0, 1, other), (1, 5, target)])
    _set_channel_spans(channels[2], [(second, second + 1,
                                      (22.0 + second * 0.2, 15.0, -4.0))
                                     for second in range(5)], interpolation=None)
    source_with_automation = tmp_path / "twenty_automated.wav"
    _replace_axml(source, source_with_automation, _serialize_adm_xml(root))

    before = read_embedded_adm(source_with_automation)
    output = tmp_path / "organized.wav"
    report = organize_static_objects(source_with_automation, output)
    after = read_embedded_adm(output)

    assert report["input_object_count"] == 3
    assert report["output_object_count"] == 4
    assert report["extracted_position_count"] == 1
    assert len(report["merged_position_groups"]) == 1
    by_id_before = {track["original_adm_object_id"]: track for track in before["element_tracks"]}
    by_id_after = {track["original_adm_object_id"]: track for track in after["element_tracks"]}
    assert set(by_id_before).issubset(by_id_after)
    new_id = (set(by_id_after) - set(by_id_before)).pop()
    _, out_chunks = wave_chunks(output)
    with output.open("rb") as stream:
        axml = next(entry for entry in out_chunks if entry["id"] == b"axml")
        stream.seek(axml["offset"])
        out_root = ET.fromstring(stream.read(axml["size"]))
    assert any((node.text or "").strip() == new_id for node in out_root.iter()
               if node.tag.split("}")[-1] == "audioObjectIDRef")
    new_trajectory = by_id_after[new_id]["trajectory"]
    assert new_trajectory[0]["x"] == -100.0
    assert new_trajectory[0]["y"] == -18.8
    assert new_trajectory[0]["z"] == 33.3
    assert new_trajectory[0]["time_seconds"] == 0.0
    assert new_trajectory[0]["duration_seconds"] == 5.0

    input_pcm, _ = sf.read(source_with_automation, dtype="int32", always_2d=True)
    output_pcm, _ = sf.read(output, dtype="int32", always_2d=True)
    np.testing.assert_array_equal(output_pcm[:, 0], np.zeros(len(input_pcm), dtype=np.int32))
    np.testing.assert_array_equal(output_pcm[:sample_rate, 1], input_pcm[:sample_rate, 1])
    np.testing.assert_array_equal(output_pcm[sample_rate:, 1], 0)
    np.testing.assert_array_equal(output_pcm[:, 2], input_pcm[:, 2])
    expected_mix = input_pcm[:, 0].astype(np.int64)
    expected_mix[sample_rate:] += input_pcm[sample_rate:, 1].astype(np.int64)
    np.testing.assert_array_equal(output_pcm[:, 3], expected_mix.astype(np.int32))
    assert report["dynamic_objects_preserved"] == [before["element_tracks"][2]["original_adm_object_id"]]
    assert sf.info(output).channels == 4
    assert validate_adm_bwf(output)["valid"]
    _, output_chunks = wave_chunks(output)
    with output.open("rb") as stream:
        axml_entry = next(entry for entry in output_chunks if entry["id"] == b"axml")
        stream.seek(axml_entry["offset"])
        output_root = ET.fromstring(stream.read(axml_entry["size"]))
    uid_order = [node.get("UID") for node in output_root.iter()
                 if node.tag.split("}")[-1] == "audioTrackUID"]
    assert uid_order == [f"ATU_{index:08X}" for index in range(1, 5)]


def test_organize_creates_separate_tracks_for_mirrored_static_positions(tmp_path):
    sample_rate = 48000
    source = _write_replace_fixture(tmp_path, objects=3, frames=sample_rate * 5)
    _, entries = wave_chunks(source)
    with source.open("rb") as stream:
        entry = next(item for item in entries if item["id"] == b"axml")
        stream.seek(entry["offset"])
        root = ET.fromstring(stream.read(entry["size"]))
    channels = [node for node in root.iter()
                if node.tag.split("}")[-1] == "audioChannelFormat"]
    programme = next(node for node in root.iter()
                     if node.tag.split("}")[-1] == "audioProgramme")
    programme.set("end", "00:00:05.00000")
    left, right, elsewhere = (-1.0, 0.2, 0.3), (1.0, 0.2, 0.3), (0.0, 0.2, 0.3)
    _set_channel_spans(channels[0], [(0, 5, left)])
    _set_channel_spans(channels[1], [(0, 5, right)])
    _set_channel_spans(channels[2], [(0, 1, left), (1, 2, right), (2, 5, elsewhere)])
    automated = tmp_path / "mirrored_positions.wav"
    _replace_axml(source, automated, _serialize_adm_xml(root))
    output = tmp_path / "mirrored_positions_organized.wav"

    report = organize_static_objects(automated, output)
    after = read_embedded_adm(output)

    assert report["extracted_position_count"] == 2
    assert report["output_object_count"] == 5
    positions = {tuple(round(value, 5) for value in group["position"])
                 for group in report["merged_position_groups"]}
    assert positions == {left, right}
    new_tracks = after["element_tracks"][-2:]
    assert [(track["trajectory"][0]["x"], track["trajectory"][0]["y"],
             track["trajectory"][0]["z"]) for track in new_tracks] == [left, right]
    assert validate_adm_bwf(output)["valid"]


def test_organize_extracts_recurrent_holds_from_abrupt_switches(tmp_path):
    sample_rate = 48000
    source = _write_replace_fixture(tmp_path, objects=1, frames=sample_rate * 5)
    _, entries = wave_chunks(source)
    with source.open("rb") as stream:
        entry = next(item for item in entries if item["id"] == b"axml")
        stream.seek(entry["offset"])
        root = ET.fromstring(stream.read(entry["size"]))
    channel = next(node for node in root.iter()
                   if node.tag.split("}")[-1] == "audioChannelFormat")
    programme = next(node for node in root.iter()
                     if node.tag.split("}")[-1] == "audioProgramme")
    programme.set("end", "00:00:05.00000")
    target = (-0.7, 0.2, 0.3)
    spans = []
    occurrence_count = 20
    for index in range(occurrence_count):
        start = index * 5.0 / occurrence_count
        midpoint = start + 2.5 / occurrence_count
        end = (index + 1) * 5.0 / occurrence_count
        spans.append((start, midpoint, target))
        # Actual step reassignment, with a different intervening position on
        # every visit. No metadata gaps can create artificial recurrence.
        spans.append((midpoint, end, (10. + index, .5, .1)))
    _set_channel_spans(channel, spans)
    automated = tmp_path / "repeated_short_fragments.wav"
    _replace_axml(source, automated, _serialize_adm_xml(root))
    output = tmp_path / "repeated_short_fragments_organized.wav"

    report = organize_static_objects(automated, output)
    assert report["extracted_position_count"] == 1
    assert report["output_object_count"] == 2
    assert report["dynamic_objects_preserved"] == []
    assert report["merged_position_groups"][0]["position"] == list(target)
    input_pcm, _ = sf.read(automated, dtype="int32", always_2d=True)
    output_pcm, _ = sf.read(output, dtype="int32", always_2d=True)
    np.testing.assert_array_equal(output_pcm.astype(np.int64).sum(axis=1), input_pcm[:, 0])


def test_organize_sorts_similar_mirrored_positions_as_adjacent_pairs(tmp_path):
    sample_rate = 48000
    source = _write_replace_fixture(tmp_path, objects=4, frames=sample_rate * 5)
    _, entries = wave_chunks(source)
    with source.open("rb") as stream:
        entry = next(item for item in entries if item["id"] == b"axml")
        stream.seek(entry["offset"])
        root = ET.fromstring(stream.read(entry["size"]))
    channels = [node for node in root.iter()
                if node.tag.split("}")[-1] == "audioChannelFormat"]
    programme = next(node for node in root.iter()
                     if node.tag.split("}")[-1] == "audioProgramme")
    programme.set("end", "00:00:05.00000")
    back_left, back_right = (-1.0, -0.4, 0.2), (1.0, -0.4, 0.2)
    front_left, front_right = (-1.0, 0.4, 0.2), (1.0, 0.4, 0.2)
    for channel, position in zip(channels, (back_left, front_right, front_left, back_right)):
        _set_channel_spans(channel, [(0, 5, position)])
    automated = tmp_path / "sortable_mirrored_positions.wav"
    _replace_axml(source, automated, _serialize_adm_xml(root))
    output = tmp_path / "sortable_mirrored_positions_organized.wav"

    report = organize_static_objects(automated, output)
    after = read_embedded_adm(output)

    generated = after["element_tracks"][-4:]
    generated_positions = [tuple(round(track["trajectory"][0][axis], 5)
                                 for axis in ("x", "y", "z"))
                           for track in generated]
    assert generated_positions == [front_left, front_right, back_left, back_right]
    assert len(report["paired_positions"]) == 2
    assert [group["pair_side"] for group in report["merged_position_groups"]] == [
        "left", "right", "left", "right"]
    assert all(group["waveform_pair_similarity"] >= 0.60
               for group in report["merged_position_groups"])
    assert validate_adm_bwf(output)["valid"]


def test_organize_caps_objects_without_muting_skipped_tracks(tmp_path, monkeypatch):
    from jotr import adm_organize

    monkeypatch.setattr(adm_organize, "ORGANIZATION_OBJECT_LIMIT", 3)
    rate = 48000
    source = _write_replace_fixture(tmp_path, objects=2, frames=rate * 5)
    root = ET.fromstring(read_wave_chunks(source, {b"axml"})[b"axml"])
    programme = next(node for node in root.iter() if _local_test(node) == "audioProgramme")
    programme.set("end", "00:00:05.00000")
    channels = [node for node in root.iter() if _local_test(node) == "audioChannelFormat"]
    for channel, x, duration in zip(channels, (-.5, .5), (5, 4.5), strict=True):
        _set_channel_spans(channel, [(0, duration, (x, .2, .3))])
    staged = tmp_path / "capacity-input.wav"
    _replace_axml(source, staged, _serialize_adm_xml(root))
    output = tmp_path / "capacity-output.wav"

    report = organize_static_objects(staged, output)

    assert report["output_object_count"] == 3
    assert report["skipped_position_count"] == 1
    original, _ = sf.read(staged, dtype="int32", always_2d=True)
    result, _ = sf.read(output, dtype="int32", always_2d=True)
    np.testing.assert_array_equal(result[:, 1], original[:, 1])
    np.testing.assert_array_equal(result[:, 0].astype(np.int64) + result[:, 2], original[:, 0])


def test_organize_repairs_stale_chna_format_references(tmp_path):
    source = _write_replace_fixture(tmp_path, objects=2, frames=64)
    mismatched = tmp_path / "mismatched_chna.wav"
    _replace_chna_ids(source, mismatched, "AT_00011001_01", "AP_00011001")
    output = tmp_path / "organized_repaired.wav"

    organize_static_objects(mismatched, output)

    result = validate_adm_bwf(output)
    assert result["valid"], result["errors"]
    assert "AT_00011001_01" not in str(result["errors"])
    assert "AP_00011001" not in str(result["errors"])


def test_small_rf64_input_is_rewritten_as_compatible_riff(tmp_path):
    riff = _write_replace_fixture(tmp_path, objects=2, frames=64)
    source = tmp_path / "rf64_source.wav"
    _as_rf64(riff, source)
    output = tmp_path / "rf64_organized.wav"

    organize_static_objects(source, output)

    kind, entries = wave_chunks(output)
    data_entry = next(entry for entry in entries if entry["id"] == b"data")
    with output.open("rb") as stream:
        stream.seek(data_entry["offset"] - 4)
        assert struct.unpack("<I", stream.read(4))[0] == data_entry["size"]
    assert kind == b"RIFF"
    with sf.SoundFile(output) as audio:
        assert audio.read(dtype="int32", always_2d=True).shape == (64, 2)


def test_validator_rejects_case_insensitive_adm_id_collisions(tmp_path):
    source = _write_replace_fixture(tmp_path, objects=2, frames=64)
    _, entries = wave_chunks(source)
    with source.open("rb") as stream:
        entry = next(item for item in entries if item["id"] == b"axml")
        stream.seek(entry["offset"])
        root = ET.fromstring(stream.read(entry["size"]))
    packs = [node for node in root.iter() if node.tag.split("}")[-1] == "audioPackFormat"]
    packs[1].set("audioPackFormatID", packs[0].get("audioPackFormatID").swapcase())
    malformed = tmp_path / "case_collision.wav"
    _replace_axml(source, malformed, _serialize_adm_xml(root))

    result = validate_adm_bwf(malformed)

    assert not result["valid"]
    assert any("Duplicate ADM ID (case-insensitive)" in error for error in result["errors"])


def test_organize_preserves_channels_when_bed_uids_share_one_object(tmp_path):
    source = _write_replace_fixture(tmp_path, objects=3, frames=64)
    _, entries = wave_chunks(source)
    with source.open("rb") as stream:
        entry = next(item for item in entries if item["id"] == b"axml")
        stream.seek(entry["offset"])
        root = ET.fromstring(stream.read(entry["size"]))
    local = lambda node: node.tag.split("}")[-1]
    objects = [node for node in root.iter() if local(node) == "audioObject"]
    packs = [node for node in root.iter() if local(node) == "audioPackFormat"]
    channels = [node for node in root.iter() if local(node) == "audioChannelFormat"]
    uids = [node for node in root.iter() if local(node) == "audioTrackUID"]
    objects[0].append(ET.Element("audioTrackUIDRef"))
    objects[0][-1].text = uids[1].get("UID")
    # ElementTree has no parent pointers; remove the second Object from its owner.
    for parent in root.iter():
        if objects[1] in list(parent):
            parent.remove(objects[1])
    packs[0].set("typeLabel", "0001")
    packs[0].set("typeDefinition", "DirectSpeakers")
    ET.SubElement(packs[0], "audioChannelFormatIDRef").text = channels[1].get("audioChannelFormatID")
    for channel in channels[:2]:
        channel.set("typeLabel", "0001")
        channel.set("typeDefinition", "DirectSpeakers")
    for child in list(uids[1]):
        if local(child) == "audioPackFormatIDRef":
            child.text = packs[0].get("audioPackFormatID")
    intermediate = tmp_path / "shared_bed_object.wav"
    _replace_axml(source, intermediate, _serialize_adm_xml(root))
    mismatched = tmp_path / "shared_bed_object_chna.wav"
    _replace_chna_ids(intermediate, mismatched, "AT_00030001_01", "AP_00030000", record_index=1)
    output = tmp_path / "shared_bed_organized.wav"

    organize_static_objects(mismatched, output)

    assert sf.info(output).channels == 3
    assert len(read_embedded_adm(output)["bed_tracks"]) == 2
    assert validate_adm_bwf(output)["valid"]


def test_recurrence_counts_unique_audible_visits_and_assigns_each_span_once(tmp_path):
    from jotr.adm_organize import _audible_position_spans, _position_groups

    source = tmp_path / "visits.wav"
    samples = np.zeros((6000, 3), dtype=np.int16)
    samples[:100, :2] = 300
    samples[200:300, 0] = 300
    samples[1000:5500, 2] = 300
    sf.write(source, samples, 1000, subtype="PCM_16")
    left, right, shared = np.array([[0, 0, 0], [.06, 0, 0], [.03, 0, 0]])
    spans = {
        0: [(0., .10, left), (.20, .30, shared)],
        1: [(0., .10, left), (.40, .50, left)],
        2: [(1., 5.5, right)],
    }
    audible = _audible_position_spans(source, spans, 1000)
    groups = _position_groups(audible, .04, 4., minimum_occurrences=2)
    assert len(groups) == 1
    assert tuple(groups[0]["anchor"]) == tuple(right)
    assert groups[0]["by_track"][0] == [(.20, .30)]

    groups = _position_groups({**audible, 0: [*audible[0], (5.6, 5.7, left)]},
                              .04, 4., minimum_occurrences=2)
    assert len(groups) == 2
    assert sum((.20, .30) in group["by_track"].get(0, []) for group in groups) == 1
    assert next(group for group in groups if tuple(group["anchor"]) == tuple(left))[
        "short_occurrence_count"] == 2


def test_nearby_and_waveform_similar_single_tracks_are_adjacent(monkeypatch):
    import jotr.adm_organize as organizer

    groups = [{"anchor": np.array(position)} for position in
              ((0., .5, 0.), (0., .4, .2), (0., .35, 0.))]
    monkeypatch.setattr(organizer, "_waveform_envelopes", lambda *_: np.array([
        [200, 400, 600, 200, 400, 600, 0, 0],
        [0, 0, 0, 0, 0, 0, 600, 200],
        [100, 200, 300, 100, 200, 300, 0, 0],
    ]))
    ordered, pairs = organizer._order_position_groups(None, groups, 48000, 24, .04)
    assert [id(g) for g in ordered] == [id(groups[i]) for i in (0, 2, 1)]
    assert not pairs


def test_static_clone_serializes_cartesian_position_from_polar_template():
    from jotr.adm_rebuild import _collapse_channel_to_static_block

    channel = ET.fromstring("""
        <audioChannelFormat audioChannelFormatID="AC_00031001">
            <audioBlockFormat>
                <cartesian>0</cartesian>
                <position coordinate="azimuth">90</position>
                <position coordinate="elevation">0</position>
            </audioBlockFormat>
        </audioChannelFormat>
    """)
    _collapse_channel_to_static_block(channel, [-1, 0, 0], "00:00:05.00000")
    block = channel.find("audioBlockFormat")
    assert block.findtext("cartesian") == "1"
    assert {node.get("coordinate"): float(node.text) for node in block.findall("position")} == {
        "X": -1, "Y": 0, "Z": 0,
    }


@pytest.mark.parametrize("motion", ["cyclic", "jump_cyclic", "uniform_steps", "slow_drift", "tiny_drift", "long_pause"])
def test_organize_preserves_moving_pcm_and_extracts_real_holds(tmp_path, motion):
    """Repeated motion stays moving; a true plateau remains useful to organize."""
    rate = 48000
    source = _write_replace_fixture(tmp_path, objects=1, frames=rate * 8)
    root = ET.fromstring(read_wave_chunks(source, {b"axml"})[b"axml"])
    channel = next(node for node in root.iter() if _local_test(node) == "audioChannelFormat")
    programme = next(node for node in root.iter() if _local_test(node) == "audioProgramme")
    programme.set("end", "00:00:08.00000")
    if motion in {"cyclic", "jump_cyclic"}:
        # The same arc is visited repeatedly: old recurrence grouping created
        # separate static Objects along the entire motion path.
        spans = [(i * .02, (i + 1) * .02,
                  (float(np.sin(i * np.pi / 20)), float(np.cos(i * np.pi / 20)), .2))
                 for i in range(400)]
    elif motion == "uniform_steps":
        spans = [(i * .5, (i + 1) * .5, (i * .18, .2, .3)) for i in range(16)]
    elif motion in {"slow_drift", "tiny_drift"}:
        # All coordinates fit inside the old .04 static grouping tolerance.
        step = .00005 if motion == "slow_drift" else .0000001
        spans = [(i * .02, (i + 1) * .02, (i * step, .2, .3)) for i in range(400)]
    else:
        spans = [(0., 5., (-.8, .1, .2)), (5., 6., (0., .5, .2)),
                 (6., 7., (-.8, .1, .2)), (7., 8., (.8, .1, .2))]
    _set_channel_spans(channel, spans, interpolation=0 if motion in {"jump_cyclic", "uniform_steps"} else None)
    automated = tmp_path / f"{motion}.wav"
    _replace_axml(source, automated, _serialize_adm_xml(root))
    output = tmp_path / f"{motion}-organized.wav"
    before = read_embedded_adm(automated)

    report = organize_static_objects(automated, output)

    assert report["input_object_count"] == 1
    assert report["output_object_count"] == (2 if motion == "long_pause" else 1)
    assert report["extracted_position_count"] == (1 if motion == "long_pause" else 0)
    assert report["dynamic_objects_preserved"] == [before["element_tracks"][0]["original_adm_object_id"]]
    input_pcm, _ = sf.read(automated, dtype="int32", always_2d=True)
    output_pcm, _ = sf.read(output, dtype="int32", always_2d=True)
    if motion == "long_pause":
        np.testing.assert_array_equal(output_pcm[:rate * 5, 0], 0)
        np.testing.assert_array_equal(output_pcm[rate * 5:, 0], input_pcm[rate * 5:, 0])
        np.testing.assert_array_equal(output_pcm[:, 0].astype(np.int64)
                                      + output_pcm[:, 1].astype(np.int64), input_pcm[:, 0])
    else:
        np.testing.assert_array_equal(output_pcm, input_pcm)
    out_root = ET.fromstring(read_wave_chunks(output, {b"axml"})[b"axml"])
    out_channel = next(node for node in out_root.iter() if _local_test(node) == "audioChannelFormat")
    in_root = ET.fromstring(read_wave_chunks(automated, {b"axml"})[b"axml"])
    in_channel = next(node for node in in_root.iter() if _local_test(node) == "audioChannelFormat")
    assert ET.tostring(out_channel) == ET.tostring(in_channel)
    assert validate_adm_bwf(output)["valid"]


def _local_test(node):
    return node.tag.split("}")[-1]


@pytest.mark.parametrize("interpolation", [None, .005, "250"])
def test_interpolated_recurrent_path_does_not_become_static_objects(tmp_path, interpolation):
    rate = 48000
    source = _write_replace_fixture(tmp_path, objects=2, frames=rate * 8)
    root = ET.fromstring(read_wave_chunks(source, {b"axml"})[b"axml"])
    channels = [node for node in root.iter() if _local_test(node) == "audioChannelFormat"]
    programme = next(node for node in root.iter() if _local_test(node) == "audioProgramme")
    programme.set("end", "00:00:08.00000")
    # The entire moving path is within .04 of an already qualified static
    # anchor. Proximity must not steal any samples from its ramps or tiny tails.
    _set_channel_spans(channels[0], [(0, 8, (0., .2, .3))])
    _set_channel_spans(channels[1], [
        (i * .02, (i + 1) * .02,
         (.01 * float(np.sin(i * np.pi / 20)), .2, .3)) for i in range(400)
    ], interpolation=interpolation)
    automated = tmp_path / "moving-near-static.wav"
    _replace_axml(source, automated, _serialize_adm_xml(root))
    output = tmp_path / "organized.wav"

    report = organize_static_objects(automated, output)

    assert report["extracted_position_count"] == 1
    original, _ = sf.read(automated, dtype="int32", always_2d=True)
    result, _ = sf.read(output, dtype="int32", always_2d=True)
    np.testing.assert_array_equal(result[960:, 1], original[960:, 1])
    np.testing.assert_array_equal(result.astype(np.int64).sum(axis=1),
                                  original.astype(np.int64).sum(axis=1))


@pytest.mark.parametrize("kind", ["partial_ramp", "following_plateau"])
def test_only_proven_hold_samples_move_after_interpolation(tmp_path, kind):
    rate = 48000
    source = _write_replace_fixture(tmp_path, objects=1, frames=rate * 8)
    root = ET.fromstring(read_wave_chunks(source, {b"axml"})[b"axml"])
    channel = next(node for node in root.iter() if _local_test(node) == "audioChannelFormat")
    programme = next(node for node in root.iter() if _local_test(node) == "audioProgramme")
    programme.set("end", "00:00:08.00000")
    a, b = (-.8, .1, .2), (.8, .1, .2)
    if kind == "partial_ramp":
        _set_channel_spans(channel, [(0., 1., a), (1., 8., b)], interpolation=.5000104166667)
        first_hold_sample = 72001  # half a sample past 1.5 seconds: round inwards
    else:
        _set_channel_spans(channel, [(0., .5, a), (.5, 1., b), (1., 8., b)], interpolation=None)
        first_hold_sample = rate
    automated = tmp_path / f"{kind}.wav"
    _replace_axml(source, automated, _serialize_adm_xml(root))
    output = tmp_path / "organized.wav"

    report = organize_static_objects(automated, output)

    assert report["extracted_position_count"] == 1
    assert report["merged_position_groups"][0]["position"] == list(b)
    original, _ = sf.read(automated, dtype="int32", always_2d=True)
    result, _ = sf.read(output, dtype="int32", always_2d=True)
    np.testing.assert_array_equal(result[:first_hold_sample, 0], original[:first_hold_sample, 0])
    np.testing.assert_array_equal(result[first_hold_sample:, 0], 0)
    np.testing.assert_array_equal(result[:first_hold_sample, 1], 0)
    np.testing.assert_array_equal(result[:, 0].astype(np.int64) + result[:, 1], original[:, 0])
    out_root = ET.fromstring(read_wave_chunks(output, {b"axml"})[b"axml"])
    out_channel = next(node for node in out_root.iter() if _local_test(node) == "audioChannelFormat")
    assert ET.tostring(out_channel) == ET.tostring(channel)
    assert validate_adm_bwf(output)["valid"]


def test_missing_duration_object_offset_and_metadata_gaps_do_not_hide_motion():
    from jotr.adm_organize import _track_position_spans

    channel = ET.Element("audioChannelFormat", audioChannelFormatID="AC_00031001")
    a, b = (-.8, .1, .2), (.8, .1, .2)
    _set_channel_spans(channel, [(0., 1., a), (1., 2., b), (2., 7., b),
                                 (8., 9., b)], interpolation=None)
    for block in list(channel)[:2]:
        del block.attrib["duration"]
    holds, moving, known = _track_position_spans(
        {"object_start_seconds": 2.}, channel, 12., 48000, 4.)
    assert moving and known
    assert [(start, end) for start, end, _ in holds] == [(4., 9.)]
