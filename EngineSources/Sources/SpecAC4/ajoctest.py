"""Adapt independent AC-4 object PCM and ADM metadata to the Dolby renderer."""

from array import array
import os
from pathlib import Path
import struct
from xml.etree import ElementTree as XML

from adm_master import CHNA_ROW, read_chunk, sample_from_time
from wave_adm import read_wave

CHANNEL_ORDER = (0, 1, 2, 3, 6, 7, 4, 5, 14, 15, 8, 9, 12, 13, 10, 11)
GAIN = 10 ** (-12 / 20)
BED = ('RC_L', 'RC_R', 'RC_C', 'RC_LFE', 'RC_Ls', 'RC_Rs')


class UnsupportedScene(ValueError):
    pass


def prepare_scene(source, info, scene):
    with source.open('rb') as adm:
        xml = read_chunk(adm, info.chunks[b'axml'])
        chna = read_chunk(adm, info.chunks[b'chna'])
    try:
        root = XML.fromstring(xml.rstrip(b'\0'))
    except XML.ParseError as error:
        raise ValueError(f'invalid AC-4 ADM metadata: {error}') from error
    track_stream = {node.get('audioTrackFormatID'): node.findtext('{*}audioStreamFormatIDRef')
                    for node in root.findall('.//{*}audioTrackFormat')}
    stream_channel = {node.get('audioStreamFormatID'): node.findtext('{*}audioChannelFormatIDRef')
                      for node in root.findall('.//{*}audioStreamFormat')}
    channels = {node.get('audioChannelFormatID'): node
                for node in root.findall('.//{*}audioChannelFormat')}
    rows = sorted(CHNA_ROW.iter_unpack(chna[4:]))
    if [r[0] for r in rows] != list(range(1, info.channels + 1)):
        raise ValueError('ajoctest requires one ADM binding per PCM track')
    bed_slots, objects = [], []
    for _, _, track, _ in rows:
        channel = channels[stream_channel[track_stream[track.decode('ascii')]]]
        if channel.get('typeDefinition') == 'Objects':
            objects.append(list(channel.findall('{*}audioBlockFormat')))
        elif channel.get('typeDefinition') == 'DirectSpeakers' and not objects:
            label = channel.findtext('{*}audioBlockFormat/{*}speakerLabel')
            if label not in BED:
                raise UnsupportedScene(f'unsupported bed speaker {label}')
            bed_slots.append(BED.index(label))
        else:
            raise UnsupportedScene('unsupported PCM track order')
    if bed_slots not in ([], list(range(6))) or not objects or not all(objects):
        raise UnsupportedScene('expected a 5.1 bed or an object-only presentation')
    # Merge object updates across tracks and retain each track's most recent state.
    events = {}
    for track, blocks in enumerate(objects):
        for block in blocks:
            sample = sample_from_time(block.get('rtime', '00:00:00.00000'), 48000)
            aligned = (sample + 16) // 32 * 32
            if aligned >= info.frames:
                continue
            position = {p.get('coordinate'): float(p.text) for p in block.findall('{*}position')}
            dimensions = [float(block.findtext(f'{{*}}{axis}', '0')) for axis in ('width', 'depth', 'height')]
            jump = block.find('{*}jumpPosition')
            seconds = float(jump.get('interpolationLength', '0')) if jump is not None else 0
            ramp = min(2047, round(48000 * seconds))
            elevation = int(block.find('{*}zoneExclusion') is None)
            events.setdefault(aligned, {})[track] = ((position['X'] + 1) / 2, (1 - position['Y']) / 2,
                                                    position['Z'], ramp, elevation, *dimensions)
    states = [(0.5, 0.5, 0, 0, 1, 0, 0, 0)] * len(objects)
    events.setdefault(0, {})
    with scene.open('w') as out:
        print(960 if bed_slots else 0, len(objects), file=out)
        for sample, updates in sorted(events.items()):
            print(sample, file=out)
            for track, state in updates.items():
                states[track] = state
            for track, state in enumerate(states):
                values = state if track in updates else (*state[:3], 0, *state[4:])
                print(*values, file=out)


def render(source, destination, work, run, *, registry=None):
    runtime = Path(__file__).resolve().parent
    dolby = runtime.parent / 'DRPCore' / 'Contents'
    gst = dolby / 'Frameworks/GStreamer.framework/Versions/1_16/Resources'
    plugins = dolby / 'PlugIns'
    env = dict(os.environ, GST_PLUGIN_SYSTEM_PATH_1_0='',
               GST_PLUGIN_PATH_1_0=':'.join(map(str, (plugins / 'gst-plugins', plugins / 'gst-plugins-libs',
                                                     gst / 'lib/gstreamer-1.0'))),
               GST_PLUGIN_SCANNER_1_0=str(gst / 'libexec/gst-plugin-scanner'),
               GST_REGISTRY_1_0=str(registry or work / 'ajoctest-registry.bin'), ORC_CODE='backup')
    info = read_wave(source)
    if (info.encoding, info.bit_depth, info.sample_rate) != (1, 24, 48000) or info.channels > 32:
        raise UnsupportedScene('expected 48 kHz object PCM with at most 32 tracks')
    scene, packets, pcm = (work / name for name in ('scene.txt', 'scene.bin', 'rendered.raw'))
    prepare_scene(source, info, scene)
    run(runtime / 'ajoctest-oamd', scene, packets)
    run(runtime / 'ajoctest', packets, source, pcm, info.channels, info.offset, (info.frames + 31) // 32 * 32,
        20, info.frames, env=env)
    stride = 16 * 4
    size = info.frames * stride
    if pcm.stat().st_size < size or pcm.stat().st_size - size > 31 * stride:
        raise ValueError('ajoctest renderer produced an unexpected number of samples')
    with pcm.open('rb') as inp, destination.open('xb') as out:
        out.write(struct.pack('<4sI4s4sIQQQI', b'RF64', 0xffffffff, b'WAVE', b'ds64', 28,
                              size + 72, size, info.frames, 0))
        out.write(struct.pack('<4sIHHIIHH4sI', b'fmt ', 16, 3, 16, 48000, 48000 * stride,
                              stride, 32, b'data', 0xffffffff))
        remaining = size
        while remaining:
            data = inp.read(min(remaining, 1024 * stride))
            if not data:
                raise ValueError('ajoctest renderer produced truncated PCM')
            samples = array('f')
            samples.frombytes(data)
            ordered = array('f', (samples[frame + channel] * GAIN
                                  for frame in range(0, len(samples), 16) for channel in CHANNEL_ORDER))
            ordered.tofile(out)
            remaining -= len(data)
