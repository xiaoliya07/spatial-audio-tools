"""Build a single ADM bed and bind each decoded track to its physical PCM slot."""

from fractions import Fraction
import struct
from xml.etree import ElementTree as XML

from wave_adm import read_wave


# Bed order is shared by PCM, CHNA, the bed pack and its audioObject.
BED = (
    ('L', 'RoomCentricLeft', 'RC_L', (-1, 1, 0)),
    ('R', 'RoomCentricRight', 'RC_R', (1, 1, 0)),
    ('C', 'RoomCentricCenter', 'RC_C', (0, 1, 0)),
    ('LFE', 'RoomCentricLFE', 'RC_LFE', (-1, 1, -1)),
    ('Ls', 'RoomCentricLeftSurround', 'RC_Ls', (-1, -1, 0)),
    ('Rs', 'RoomCentricRightSurround', 'RC_Rs', (1, -1, 0)),
)
BED_ORDER = [speaker[0] for speaker in BED] + [
    'Lb', 'Rb', 'Lw', 'Rw', 'Tfl', 'Tfr', 'Tsl', 'Tsr', 'Tbl', 'Tbr', 'LFE2',
]
SPEAKER_ALIASES = {
    'Front Left': 'L', 'Front Right': 'R', 'Front Centre': 'C', 'LFE': 'LFE',
    'Side Left': 'Ls', 'Side Right': 'Rs',
    'Back Left': 'Lb', 'Back Right': 'Rb', 'Top Front Left': 'Tfl', 'Top Front Right': 'Tfr',
    'Top Back Left': 'Tbl', 'Top Back Right': 'Tbr',
}
CHNA_ROW = struct.Struct('<H12s14s11sx')


TIME_UNITS = 100_000  # Five fractional digits, as used by Dolby ADM masters.


def timecode(ticks):
    seconds, fraction = divmod(ticks, TIME_UNITS)
    return f'{seconds // 3600:02d}:{seconds // 60 % 60:02d}:{seconds % 60:02d}.{fraction:05d}'


def sample_time(samples, rate):
    return round(Fraction(samples * TIME_UNITS, rate))


def sample_from_time(value, rate):
    hours, minutes, seconds = value.split(':')
    return round((int(hours) * 3600 + int(minutes) * 60 + Fraction(seconds)) * rate)


def ref(node, tag, value):
    XML.SubElement(node, tag).text = value


def read_chunk(source, extent):
    offset, size = extent
    source.seek(offset)
    return source.read(size)


def split_presentation_bed(speakers):
    # Keep only complete 5.1, 7.1 or 7.1.2 beds. Move the original PCM
    # slots to individual stationary objects without summing their samples.
    keep = set(BED_ORDER[:6])
    if {'Lb', 'Rb'} <= speakers.keys():
        keep.update(('Lb', 'Rb'))
        if {'Tsl', 'Tsr'} <= speakers.keys():
            keep.update(('Tsl', 'Tsr'))
    positions = {
        'Tfl': (-1, 1, 1), 'Tfr': (1, 1, 1), 'Tbl': (-1, -1, 1), 'Tbr': (1, -1, 1),
        'Tsl': (-1, 0, 1), 'Tsr': (1, 0, 1), 'Lw': (-1, .5, 0), 'Rw': (1, .5, 0),
        'Lb': (-1, -1, 0), 'Rb': (1, -1, 0),
    }
    extra = []
    for label in list(speakers):
        if label in keep:
            continue
        index, channel = speakers.pop(label)
        channel.set('typeDefinition', 'Objects')
        channel.set('typeLabel', '0003')
        for block in channel.findall('audioBlockFormat'):
            for child in list(block):
                if child.tag == 'speakerLabel':
                    block.remove(child)
                elif label in positions and child.tag in ('cartesian', 'position'):
                    block.remove(child)
            if label in positions:
                ref(block, 'cartesian', '1')
                for axis, value in zip('XYZ', positions[label]):
                    XML.SubElement(block, 'position', coordinate=axis).text = str(value)
        extra.append((index, channel))
    return extra


def make_graph(source, info, *, multi_presentation=False):
    try:
        root = XML.fromstring(read_chunk(source, info.chunks[b'axml']).rstrip(bytes(1)))
    except XML.ParseError as error:
        raise ValueError(f'invalid staged ADM XML: {error}') from error
    adm = root.find('.//{*}audioFormatExtended')
    if adm is None:
        raise ValueError('missing audioFormatExtended')
    # Build a self-contained Atmos master graph, preserving source blocks.
    for node in adm.iter():
        node.tag = node.tag.split('}')[-1]
    channels = {el.get('audioChannelFormatID'): el for el in adm.findall('audioChannelFormat')}
    streams = {el.get('audioStreamFormatID'): el for el in adm.findall('audioStreamFormat')}
    tracks = {el.get('audioTrackFormatID'): el for el in adm.findall('audioTrackFormat')}
    uids = {el.get('UID'): el for el in adm.findall('audioTrackUID')}
    packs = {el.get('audioPackFormatID'): el for el in adm.findall('audioPackFormat')}
    chna = read_chunk(source, info.chunks[b'chna'])
    if len(chna) != 4 + CHNA_ROW.size * info.channels or struct.unpack_from('<HH', chna) != (info.channels,) * 2:
        raise ValueError('expected one ADM binding per PCM track')
    rows = sorted(CHNA_ROW.iter_unpack(chna[4:]))
    if len({row[1] for row in rows}) != info.channels:
        raise ValueError('duplicate ADM track UID')
    speakers, objects = {}, []
    for index, (slot, uid_id, track_id, pack_id) in enumerate(rows):
        uid_id, track_id, pack_id = (key.decode('ascii') for key in (uid_id, track_id, pack_id))
        uid = uids[uid_id]
        if (slot != index + 1 or uid.findtext('audioTrackFormatIDRef') != track_id
                or uid.findtext('audioPackFormatIDRef') != pack_id):
            raise ValueError('CHNA does not match ADM track references')
        channel = channels[streams[tracks[track_id].findtext('audioStreamFormatIDRef')]
                           .findtext('audioChannelFormatIDRef')]
        if channel.get('audioChannelFormatID') not in [el.text for el in packs[pack_id].findall('audioChannelFormatIDRef')]:
            raise ValueError('ADM pack does not contain the referenced channel')
        if channel.get('typeDefinition') == 'DirectSpeakers':
            label = channel.findtext('audioBlockFormat/speakerLabel')
            name = channel.get('audioChannelFormatName')
            label = label if label in BED_ORDER else SPEAKER_ALIASES.get(name, name)
            # WAVE uses the back pair bits for the single 5.1 surround pair.
            for back, side, azimuth in [('Lb', 'Ls', 110), ('Rb', 'Rs', -110)]:
                if label == back and channel.findtext(f'audioBlockFormat/position[@coordinate="azimuth"]') == str(azimuth):
                    label = side
            if label in speakers:
                raise ValueError(f'duplicate ADM bed speaker {label}')
            speakers[label] = (index, channel)
        elif channel.get('typeDefinition') == 'Objects':
            objects.append((index, channel))
        else:
            raise ValueError('unsupported AC-4 ADM channel type')

    if multi_presentation:
        objects = split_presentation_bed(speakers) + objects

    root = XML.Element('ebuCoreMain', {
        'xmlns': 'urn:ebu:metadata-schema:ebuCore_2016',
        'xmlns:xsi': 'http://www.w3.org/2001/XMLSchema-instance',
        'xsi:schemaLocation': 'urn:ebu:metadata-schema:ebuCore_2016 ebucore.xsd',
        'xml:lang': 'en',
    })
    metadata = XML.SubElement(XML.SubElement(root, 'coreMetadata'), 'format')
    adm = XML.SubElement(metadata, 'audioFormatExtended')
    start = timecode(0)
    end = timecode(sample_time(info.frames, info.sample_rate))
    programme = XML.SubElement(adm, 'audioProgramme', audioProgrammeID='APR_1001',
                               audioProgrammeName='Atmos_Master', start=start, end=end)
    ref(programme, 'audioContentIDRef', 'ACO_1001')
    content = XML.SubElement(adm, 'audioContent', audioContentID='ACO_1001', audioContentName='Atmos_Master_Content')
    XML.SubElement(content, 'dialogue', mixedContentKind='0').text = '2'
    bed_obj, bed_pack = add_object(adm, content, '1001', 'Bed', '0001', 'DirectSpeakers', start, end)
    slots = []
    bindings = bytearray()
    for label in BED_ORDER + [label for label in speakers if label not in BED_ORDER]:
        silence = label not in speakers
        if silence and label not in BED_ORDER[:6]:
            continue
        index, channel = speakers.get(label, (None, None))
        # Use consistent positions and labels for the base bed speakers.
        if label in BED_ORDER[:6]:
            channel = bed_channel(label, has_rear_pair='Lb' in speakers or 'Rb' in speakers)
        slots.append(index)
        add_track(adm, bed_obj, bed_pack, channel, label, len(slots), info, bindings)
    for number, (index, channel) in enumerate(objects, 1):
        name = f'Object {number}'
        obj, pack = add_object(adm, content, f'{0x100A + number:04X}', name, '0003', 'Objects', start, end)
        channel.set('audioChannelFormatName', name)
        normalize_blocks(channel, info.frames, info.sample_rate)
        slots.append(index)
        add_track(adm, obj, pack, channel, name, len(slots), info, bindings)
    order = ('audioProgramme', 'audioContent', 'audioObject', 'audioPackFormat',
             'audioChannelFormat', 'audioStreamFormat', 'audioTrackFormat', 'audioTrackUID')
    adm[:] = sorted(adm, key=lambda node: order.index(node.tag))
    return slots, XML.tostring(root, encoding='utf-8', xml_declaration=True), struct.pack('<HH', len(slots), len(slots)) + bindings


def bed_channel(label, has_rear_pair):
    _, name, speaker, coordinates = next(item for item in BED if item[0] == label)
    if has_rear_pair and label in ('Ls', 'Rs'):
        name = name.replace('Surround', 'SideSurround')
        speaker += 's'
        coordinates = (coordinates[0], 0, 0)
    channel = XML.Element('audioChannelFormat', audioChannelFormatName=name, typeDefinition='DirectSpeakers', typeLabel='0001')
    block = XML.SubElement(channel, 'audioBlockFormat')
    ref(block, 'speakerLabel', speaker)
    ref(block, 'cartesian', '1')
    for axis, position in zip('XYZ', coordinates):
        XML.SubElement(block, 'position', coordinate=axis).text = str(position)
    return channel


def add_object(adm, content, suffix, name, type_label, type_name, start, end):
    object_id, pack_id = f'AO_{suffix}', f'AP_{type_label}{suffix}'
    ref(content, 'audioObjectIDRef', object_id)
    obj = XML.SubElement(adm, 'audioObject', audioObjectID=object_id, audioObjectName=name, start=start, duration=end)
    ref(obj, 'audioPackFormatIDRef', pack_id)
    pack = XML.SubElement(adm, 'audioPackFormat', audioPackFormatID=pack_id, audioPackFormatName=name,
                          typeLabel=type_label, typeDefinition=type_name)
    return obj, pack


def add_track(adm, obj, pack, channel, name, slot, info, bindings):
    suffix = f'{pack.get("typeLabel")}{0x1000 + slot:04X}'
    track, stream, channel_id = f'AT_{suffix}_01', f'AS_{suffix}', f'AC_{suffix}'
    uid, pack_id = f'ATU_{slot:08X}', pack.get('audioPackFormatID')
    ref(obj, 'audioTrackUIDRef', uid)
    ref(pack, 'audioChannelFormatIDRef', channel_id)
    channel.set('audioChannelFormatID', channel_id)
    for sequence, block in enumerate(channel.findall('audioBlockFormat'), 1):
        block.set('audioBlockFormatID', f'AB_{suffix}_{sequence:08X}')
    adm.append(channel)
    audio_stream = XML.SubElement(adm, 'audioStreamFormat', audioStreamFormatID=stream, audioStreamFormatName=name,
                                  formatLabel='0001', formatDefinition='PCM')
    ref(audio_stream, 'audioChannelFormatIDRef', channel_id)
    ref(audio_stream, 'audioPackFormatIDRef', pack_id)
    ref(audio_stream, 'audioTrackFormatIDRef', track)
    audio_track = XML.SubElement(adm, 'audioTrackFormat', audioTrackFormatID=track, audioTrackFormatName=name,
                                 formatLabel='0001', formatDefinition='PCM')
    ref(audio_track, 'audioStreamFormatIDRef', stream)
    audio_uid = XML.SubElement(adm, 'audioTrackUID', UID=uid, sampleRate=str(info.sample_rate), bitDepth='24')
    ref(audio_uid, 'audioTrackFormatIDRef', track)
    ref(audio_uid, 'audioPackFormatIDRef', pack_id)
    bindings.extend(CHNA_ROW.pack(slot, uid.encode(), track.encode(), pack_id.encode()))


def normalize_blocks(channel, frames, rate):
    blocks = channel.findall('audioBlockFormat')
    if not blocks:
        raise ValueError('ADM object has no position blocks')
    starts = [sample_from_time(block.get('rtime', '00:00:00.0'), rate) for block in blocks]
    if starts[0] != 0 or starts[-1] > frames or any(a >= b for a, b in zip(starts, starts[1:])):
        raise ValueError('ADM object has an invalid block timeline')
    for block, start, end in zip(blocks, starts, starts[1:] + [frames]):
        if start == frames:  # A terminal update carries no audio.
            channel.remove(block)
            continue
        start_tick = sample_time(start, rate)
        duration = sample_time(end, rate) - start_tick
        block.set('rtime', timecode(start_tick))
        block.set('duration', timecode(duration))
        for zone in block.findall('zoneExclusion/zone'):
            if zone.text == 'ZU' and tuple(float(zone.get(axis, 'nan')) for axis in
                                           ('minX', 'maxX', 'minY', 'maxY', 'minZ', 'maxZ')) == (-1, 1, -1, 1, 0.4995, 1):
                zone.text = 'ZT'
        jump = block.find('jumpPosition')
        if jump is not None and jump.text == '1':
            ramp = round(Fraction(jump.get('interpolationLength', '0')) * rate)
            length = min(duration * 10, round(Fraction(ramp * 1_000_000, rate)))
            jump.set('interpolationLength', f'{length // 1_000_000}.{length % 1_000_000:06d}')


def copy_audio(source, out, info, slots):
    source.seek(info.offset)
    remaining = info.frames
    new_stride = 3 * len(slots)
    reorder = slots != list(range(info.channels))
    while remaining:
        count = min(remaining, 8192)
        samples = source.read(count * info.stride)
        if len(samples) != count * info.stride:
            raise ValueError('truncated staged ADM PCM payload')
        if reorder:
            rearranged = bytearray(count * new_stride)
            for destination, original in enumerate(slots):
                if original is not None:
                    for byte in range(3):
                        rearranged[3 * destination + byte::new_stride] = samples[3 * original + byte::info.stride]
            samples = rearranged
        out.write(samples)
        remaining -= count


def dolby_metadata(channels, lfe_tracks, version, rate_code, existing=None):
    if not 1 <= channels <= 128:
        raise ValueError('Dolby ADM metadata supports 1–128 tracks')
    # Generate the compatibility segments per export, using the layout
    # documented by the bundled MacinDecode AC-4 dbmd writer (MIT).
    ddplus = bytearray(96)
    for offset, value in ((1, 0x47), (5, 0x60), (8, 0x24), (9, 0x24), (14, 2), (15, 2)):
        ddplus[offset] = value
    atmos = bytearray(248)
    name = b'Spatial Audio Tools'
    atmos[32:32 + len(name)] = name
    atmos[96:99] = bytes(int(part) for part in (version.split(".") + ['0', '0'])[:3])
    # An unset First Frame of Action uses 0xff in the hours field.
    for offset, value in ((111, 0x20 | rate_code), (112, 0xff), (118, 0x10), (134, 0xf0),
                          (135, 8), (139, 0x10), (152, 0x83), (168, 0xf0),
                          (170, 8), (184, 0xf0), (186, 8), (200, 0xf0), (202, 8)):
        atmos[offset] = value
    # Automatic trim for all nine configurations.
    supplemental = struct.pack('<4sHB', bytes.fromhex('bd6f72f8'), channels, 0)
    supplemental += (b'\x01' + bytes(14)) * 9 + bytes(channels)
    supplemental += bytes(0x40 if index in lfe_tracks else 0x44 for index in range(1, channels + 1))
    header, segments = existing or (bytes.fromhex('06000001'), {})
    old = segments.get(9)
    if old is not None and len(old) >= 168:
        old[32:99] = atmos[32:99]
        old[111] = (old[111] & 0xf0) | rate_code
        old[139] = (old[139] & 0x8c) | (atmos[139] & 0x73)
        old[152] = (old[152] & 0xf8) | (atmos[152] & 7)
        atmos = old
    segments[9] = atmos
    segments.setdefault(7, ddplus)
    segments.setdefault(10, supplemental)
    payload = bytearray(header)
    for kind, body in sorted(segments.items()):
        payload.extend(struct.pack('<BH', kind, len(body)))
        payload.extend(body)
        payload.append((-len(body) - sum(body)) & 0xff)
    payload.append(0)
    if len(payload) & 1:
        payload.append(0)
    return payload


def write_adm_master(staged, destination, *, multi_presentation=False):
    info = read_wave(staged)
    if (info.encoding, info.bit_depth) != (1, 24):
        raise ValueError('ADM requires 24-bit integer PCM')
    with staged.open('rb') as source:
        slots, axml, chna = make_graph(source, info, multi_presentation=multi_presentation)
        channels = len(slots)
        stride = channels * 3
        pcm_size = stride * info.frames
        fmt = struct.pack('<HHIIHH', 1, channels, info.sample_rate, info.sample_rate * stride, stride, 24)
        before_data = [(b'JUNK', bytes(64)), (b'fmt ', fmt)]
        after_data = [(b'axml', axml), (b'chna', chna)]
        riff_size = 4 + 8 + pcm_size + (pcm_size & 1) + sum(
            8 + len(body) + (len(body) & 1) for _, body in before_data + after_data)
        large = riff_size >= 0xffffffff
        if large:
            before_data[0] = (b'ds64', struct.pack('<QQQI', riff_size - 36, pcm_size, info.frames, 0))
        with destination.open('xb') as out:
            out.write(struct.pack('<4sI4s', b'BW64' if large else b'RIFF', 0xffffffff if large else riff_size, b'WAVE'))
            for tag, body in before_data:
                write_chunk(out, tag, body)
            out.write(struct.pack('<4sI', b'data', 0xffffffff if large else pcm_size))
            copy_audio(source, out, info, slots)
            if pcm_size & 1:
                out.write(b'\0')
            for tag, body in after_data:
                write_chunk(out, tag, body)


def write_chunk(out, tag, body):
    out.write(struct.pack('<4sI', tag, len(body)))
    out.write(body)
    if len(body) & 1:
        out.write(b'\0')
