import struct
import xml.etree.ElementTree as ET

import numpy as np
import pytest
import soundfile as sf

from jotr.bwf import finalize_wave, read_wave_chunks, wave_chunks
from jotr.dwell_identity import segment_dwells
from jotr.io import adm_time_seconds, export_adm_objects, read_embedded_adm
from jotr.validation import validate_adm_bwf
from test_pipeline import build_minimal_adm


def replace_chunks(path, changes):
    _, entries = wave_chunks(path)
    raw = path.read_bytes()
    out = bytearray(b'RIFF\0\0\0\0WAVE')
    for entry in entries:
        payload = changes.get(entry['id'], raw[entry['offset']:entry['offset'] + entry['size']])
        out += struct.pack('<4sI', entry['id'], len(payload)) + payload + bytes(len(payload) & 1)
    struct.pack_into('<I', out, 4, len(out) - 8)
    path.write_bytes(out)


def test_reader_preserves_short_jump_and_last_block_duration(tmp_path):
    path = build_minimal_adm(tmp_path / 'short.wav', trajectory_points=3)
    root = ET.fromstring(read_wave_chunks(path, {b'axml'})[b'axml'])
    blocks = list(root.iter('audioBlockFormat'))
    for index, block in enumerate(blocks):
        block.set('rtime', f'00:00:00.{index * 3200:05d}')
        block.set('duration', '00:00:00.03200')
        next(p for p in block if p.get('coordinate') == 'X').text = str(index % 2)
    replace_chunks(path, {b'axml': ET.tostring(root)})
    points = read_embedded_adm(path)['element_tracks'][0]['trajectory']
    assert [p['time_seconds'] for p in points] == [0, .032, .064]
    segments = segment_dwells(points)
    assert len(segments) == 3
    assert [s['end_seconds'] for s in segments] == pytest.approx([.032, .064, .096])
    assert all(s['short_dwell'] for s in segments)


def test_static_single_point_covers_programme():
    points = [{'time_seconds': 0, 'x': 0, 'y': 0, 'z': 0}]
    segments = segment_dwells(points, end_seconds=5)
    assert len(segments) == 1
    assert segments[0]['end_seconds'] == 5


def test_dwells_tile_timeline_and_refresh_merged_point_count():
    points = [{'time_seconds': t, 'x': x, 'y': 0, 'z': 0}
              for t, x in [(0, 0), (1, 0), (2, .45), (2.1, .45), (2.2, 1.5)]]
    segments = segment_dwells(points, end_seconds=4)
    assert sum(s['duration_seconds'] for s in segments) == pytest.approx(4)
    assert sum(s['point_count'] for s in segments) == len(points)
    assert all(a['end_seconds'] == b['start_seconds'] for a, b in zip(segments, segments[1:]))


def test_chna_truncation_is_an_error(tmp_path):
    path = build_minimal_adm(tmp_path / 'bad.wav')
    chna = read_wave_chunks(path, {b'chna'})[b'chna']
    replace_chunks(path, {b'chna': chna[:-1]})
    with pytest.raises(ValueError, match='payload length'):
        read_embedded_adm(path)
    assert not validate_adm_bwf(path)['valid']


def test_chna_uid_count_may_differ_from_physical_track_count(tmp_path):
    path = build_minimal_adm(tmp_path / 'sparse.wav', objects=2)
    chna = read_wave_chunks(path, {b'chna'})[b'chna']
    replace_chunks(path, {b'chna': struct.pack('<HH', 2, 1) + chna[4:44]})
    meta = read_embedded_adm(path)
    assert meta['source_track_count'] == 2
    assert len(meta['element_tracks']) == 1


def test_chna_allows_zero_filled_reserved_uid_records(tmp_path):
    path = build_minimal_adm(tmp_path / 'reserved.wav')
    chna = read_wave_chunks(path, {b'chna'})[b'chna']
    replace_chunks(path, {b'chna': chna + bytes(40)})
    assert read_embedded_adm(path)['source_track_count'] == 1
    assert validate_adm_bwf(path)['valid']


def test_chna_rejects_nonzero_reserved_uid_records(tmp_path):
    path = build_minimal_adm(tmp_path / 'bad_reserved.wav')
    chna = read_wave_chunks(path, {b'chna'})[b'chna']
    replace_chunks(path, {b'chna': chna + bytes([1]) + bytes(39)})
    with pytest.raises(ValueError, match='unused chna records must be zero-filled'):
        read_embedded_adm(path)


def test_spherical_and_direct_channel_uid_mapping(tmp_path):
    path = build_minimal_adm(tmp_path / 'spherical.wav')
    root = ET.fromstring(read_wave_chunks(path, {b'axml'})[b'axml'])
    channel = next(root.iter('audioChannelFormat'))
    block = next(root.iter('audioBlockFormat'))
    for child in list(block):
        if child.tag in ('position', 'cartesian'):
            block.remove(child)
    for axis, value in [('azimuth', '90'), ('elevation', '0'), ('distance', '1')]:
        ET.SubElement(block, 'position', coordinate=axis).text = value
    uid = next(root.iter('audioTrackUID'))
    uid.remove(uid.find('audioTrackFormatIDRef'))
    ET.SubElement(uid, 'audioChannelFormatIDRef').text = channel.get('audioChannelFormatID')
    replace_chunks(path, {b'axml': ET.tostring(root)})
    point = read_embedded_adm(path)['element_tracks'][0]['trajectory'][0]
    assert [point[a] for a in 'xyz'] == pytest.approx([-1, 0, 0], abs=1e-8)
    assert adm_time_seconds('00:00:01.1S48000') == pytest.approx(1 + 1/48000)


def test_export_odd_pcm_payload_padding_and_exact_samples(tmp_path):
    source = build_minimal_adm(tmp_path / 'source.wav', frames=33)
    _, chunks = wave_chunks(source)
    data = next(c for c in chunks if c['id'] == b'data')
    with source.open('r+b') as f:
        f.seek(data['offset'])
        f.write(bytes([1, 2, 3]) * 33)
    output = tmp_path / 'out.wav'
    export_adm_objects(source, output)
    assert validate_adm_bwf(output)['valid']
    np.testing.assert_array_equal(sf.read(source, dtype='int32')[0], sf.read(output, dtype='int32')[0])
    assert output.stat().st_size % 2 == 0


def test_ds64_table_resolves_non_data_placeholder(tmp_path):
    path = tmp_path / 'ds64.wav'
    payload = b'abc'
    ds64 = struct.pack('<QQQI4sQ', 0, 0, 0, 1, b'axml', len(payload))
    raw = b'BW64' + struct.pack('<I', 0xFFFFFFFF) + b'WAVE'
    raw += struct.pack('<4sI', b'ds64', len(ds64)) + ds64
    raw += struct.pack('<4sI', b'axml', 0xFFFFFFFF) + payload + bytes(1)
    path.write_bytes(raw)
    assert read_wave_chunks(path, {b'axml'})[b'axml'] == payload


def test_metadata_alone_can_trigger_bw64_upgrade(tmp_path):
    # Sparse file exercises the true boundary without allocating 4 GiB of RAM.
    path = tmp_path / 'large.wav'
    with path.open('w+b') as f:
        f.write(b'RIFF\0\0\0\0WAVE')
        f.write(struct.pack('<4sI', b'JUNK', 64) + bytes(64))
        f.write(struct.pack('<4sI', b'data', 2) + bytes(2))
        data_start, data_end = f.tell() - 2, f.tell()
        f.seek(0xFFFFFFFF + 10)
        f.write(b'X')
        assert finalize_wave(f, data_start, data_end, 1) == 'BW64'
        f.seek(12)
        assert f.read(4) == b'ds64'
        f.seek(20)
        riff, data_size, frames, count = struct.unpack('<QQQI', f.read(28))
        assert riff == path.stat().st_size - 8
        assert (data_size, frames, count) == (2, 1, 0)


def test_multiblock_ids_and_invalid_spans():
    from jotr.adm_rebuild import _write_channel_multi_blocks
    channel = ET.Element('audioChannelFormat', audioChannelFormatID='AC_0003F001')
    ET.SubElement(channel, 'audioBlockFormat')
    _write_channel_multi_blocks(channel, [(0, 1), (2, 3)], [[0, 0, 0], [1, 0, 0]], '00:00:04')
    assert [b.get('audioBlockFormatID') for b in channel] == ['AB_0003F001_00000001', 'AB_0003F001_00000002']
    with pytest.raises(ValueError, match='overlap'):
        _write_channel_multi_blocks(channel, [(0, 2), (1, 3)], [[0, 0, 0]] * 2, '00:00:04')
