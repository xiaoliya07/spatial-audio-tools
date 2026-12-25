"""Read PCM WAVE headers and wrap channel presentations in BS.2076 DirectSpeakers."""

from dataclasses import dataclass
import math
import struct
from xml.etree import ElementTree as XML


@dataclass(frozen=True)
class Wave:
    channels: int
    sample_rate: int
    bit_depth: int
    encoding: int
    mask: int
    stride: int
    offset: int
    size: int
    chunks: dict

    @property
    def frames(self):
        return self.size // self.stride


def read_wave(path):
    with path.open('rb') as file:
        container, _, form = struct.unpack('<4sI4s', file.read(12))
        if container not in (b'RIFF', b'BW64', b'RF64') or form != b'WAVE':
            raise ValueError('expected RIFF/BW64/RF64 WAVE')
        length = path.stat().st_size
        chunks = {}
        data64 = None
        while file.tell() + 8 <= length:
            tag, size = struct.unpack('<4sI', file.read(8))
            start = file.tell()
            if tag == b'ds64' and size >= 28:
                _, data64 = struct.unpack('<QQ', file.read(16))
            if tag == b'data' and size == 0xffffffff and data64 is not None:
                size = data64
            if (tag in chunks and tag not in (b'JUNK', b'PAD ')) or start + size > length:
                raise ValueError('invalid WAVE chunk extent or duplicate chunk')
            chunks[tag] = (start, size)
            file.seek(start + size + (size & 1))
        fmt_offset, fmt_size = chunks.get(b'fmt ', (0, 0))
        if fmt_size < 16 or b'data' not in chunks:
            raise ValueError('missing fmt or PCM data')
        file.seek(fmt_offset)
        fmt = file.read(min(40, fmt_size))
    encoding, channels, rate, _, stride, bits = struct.unpack_from('<HHIIHH', fmt)
    mask = 0
    if encoding == 0xfffe:
        if fmt_size < 40 or struct.unpack_from('<H', fmt, 16)[0] < 22:
            raise ValueError('invalid WAVEFORMATEXTENSIBLE')
        mask, encoding = struct.unpack_from('<II', fmt, 20)
        if fmt[28:40] != bytes.fromhex('00001000800000aa00389b71'):
            raise ValueError('unsupported WAVE subformat')
    data_offset, data_size = chunks[b'data']
    if ((encoding, bits) not in ((1, 16), (1, 24), (1, 32), (3, 32)) or not channels
            or not rate or stride != channels * (bits // 8) or not data_size or data_size % stride):
        raise ValueError('invalid PCM WAVE format')
    return Wave(channels, rate, bits, encoding, mask, stride, data_offset, data_size, chunks)


# WAVEFORMATEXTENSIBLE speaker bits in file order, mapped to BS.2051 nominal angles.
SPEAKERS = (
    ('Front Left', 30, 0), ('Front Right', -30, 0), ('Front Centre', 0, 0), ('LFE', 0, 0),
    ('Back Left', 135, 0), ('Back Right', -135, 0), ('Front Left of Centre', 15, 0),
    ('Front Right of Centre', -15, 0), ('Back Centre', 180, 0), ('Side Left', 110, 0),
    ('Side Right', -110, 0), ('Top Centre', 0, 90), ('Top Front Left', 45, 30),
    ('Top Front Centre', 0, 30), ('Top Front Right', -45, 30), ('Top Back Left', 135, 30),
    ('Top Back Centre', 180, 30), ('Top Back Right', -135, 30),
)


def adm_label(azimuth, elevation):
    if elevation == 90:
        label = 'T+000'
    else:
        label = f'{"U" if elevation else "M"}{azimuth:+04d}'
    return f'urn:itu:bs:2051:0:speaker:{label}'


def speaker_layout(info):
    mask = info.mask or {1: 4, 2: 3}.get(info.channels, 0)
    if mask.bit_count() != info.channels or mask >> len(SPEAKERS):
        raise ValueError('PCM has no supported speaker assignment for DirectSpeakers ADM')
    channels = [speaker for index, speaker in enumerate(SPEAKERS) if mask & (1 << index)]
    # A 5.X back pair represents the single surround pair.
    if mask & 0x30 == 0x30 and not mask & 0x600:
        channels = [(name, 110 if azimuth == 135 and elevation == 0 else
                     -110 if azimuth == -135 and elevation == 0 else azimuth, elevation)
                    for name, azimuth, elevation in channels]
    return channels


def direct_speakers_metadata(speakers, sample_rate):
    root = XML.Element('ebuCoreMain', xmlns='urn:ebu:metadata-schema:ebuCore_2017')
    core = XML.SubElement(root, 'coreMetadata')
    metadata = XML.SubElement(core, 'format')
    adm = XML.SubElement(metadata, 'audioFormatExtended', version='ITU-R_BS.2076-2')
    programme = XML.SubElement(adm, 'audioProgramme', audioProgrammeID='APR_1001', audioProgrammeName='AC-4')
    XML.SubElement(programme, 'audioContentIDRef').text = 'ACO_1001'
    content = XML.SubElement(adm, 'audioContent', audioContentID='ACO_1001', audioContentName='AC-4 Presentation')
    XML.SubElement(content, 'audioObjectIDRef').text = 'AO_1001'
    obj = XML.SubElement(adm, 'audioObject', audioObjectID='AO_1001', audioObjectName='DirectSpeakers')
    XML.SubElement(obj, 'audioPackFormatIDRef').text = 'AP_00011001'
    pack = XML.SubElement(adm, 'audioPackFormat', audioPackFormatID='AP_00011001',
                          audioPackFormatName='AC-4 Presentation', typeLabel='0001', typeDefinition='DirectSpeakers')
    chna = bytearray(struct.pack('<HH', len(speakers), len(speakers)))
    for i, (name, azimuth, elevation) in enumerate(speakers, 1):
        suffix = f'{0x1000+i:04X}'
        uid, channel, stream, track = f'ATU_{i:08X}', f'AC_0001{suffix}', f'AS_0001{suffix}', f'AT_0001{suffix}_01'
        XML.SubElement(obj, 'audioTrackUIDRef').text = uid
        XML.SubElement(pack, 'audioChannelFormatIDRef').text = channel
        channel_element = XML.SubElement(adm, 'audioChannelFormat', audioChannelFormatID=channel,
                                         audioChannelFormatName=name, typeLabel='0001', typeDefinition='DirectSpeakers')
        block = XML.SubElement(channel_element, 'audioBlockFormat', audioBlockFormatID=f'AB_0001{suffix}_00000001')
        XML.SubElement(block, 'speakerLabel').text = ('urn:itu:bs:2051:0:speaker:LFE1' if name == 'LFE'
                                                       else adm_label(azimuth, elevation))
        for axis, value in (('azimuth', azimuth), ('elevation', elevation), ('distance', 1)):
            XML.SubElement(block, 'position', coordinate=axis).text = str(value)
        track_element = XML.SubElement(adm, 'audioTrackFormat', audioTrackFormatID=track,
                                       audioTrackFormatName=name, formatLabel='0001', formatDefinition='PCM')
        XML.SubElement(track_element, 'audioStreamFormatIDRef').text = stream
        stream_element = XML.SubElement(adm, 'audioStreamFormat', audioStreamFormatID=stream,
                                        audioStreamFormatName=name, formatLabel='0001', formatDefinition='PCM')
        XML.SubElement(stream_element, 'audioChannelFormatIDRef').text = channel
        XML.SubElement(stream_element, 'audioTrackFormatIDRef').text = track
        uid_element = XML.SubElement(adm, 'audioTrackUID', UID=uid, sampleRate=str(sample_rate), bitDepth='24')
        XML.SubElement(uid_element, 'audioTrackFormatIDRef').text = track
        XML.SubElement(uid_element, 'audioPackFormatIDRef').text = 'AP_00011001'
        chna.extend(struct.pack('<H12s14s11sx', i, uid.encode(), track.encode(), b'AP_00011001'))
    return XML.tostring(root, encoding='utf-8'), bytes(chna)


def pack_s24(data):
    output = bytearray()
    for value, in struct.iter_unpack('<f', data):
        if not math.isfinite(value) or value < -1 or value >= 1:
            raise ValueError('ADM 24-bit conversion would clip; specify --adm-headroom-db')
        sample = min(round(value * 8388608), 8388607)
        output.extend(sample.to_bytes(4, 'little', signed=True)[:3])
    return output


def write_bed_adm(pcm, destination, info, headroom_db):
    if (info.encoding, info.bit_depth) != (3, 32):
        raise ValueError('bed ADM conversion requires Float32 PCM')
    xml, chna = direct_speakers_metadata(speaker_layout(info), info.sample_rate)
    stride = info.channels * 3
    fmt = struct.pack('<HHIIHH', 1, info.channels, info.sample_rate, info.sample_rate * stride, stride, 24)
    chunks = [(b'fmt ', fmt), (b'axml', xml), (b'chna', chna)]
    data_size = info.frames * stride
    riff_size = 4 + 36 + sum(8 + len(payload) + (len(payload) & 1) for _, payload in chunks)
    riff_size += 8 + data_size + (data_size & 1)
    gain = 10 ** (-headroom_db / 20)
    with destination.open('xb') as out, pcm.open('rb') as source:
        out.write(struct.pack('<4sI4s4sIQQQI', b'BW64', 0xffffffff, b'WAVE', b'ds64', 28,
                              riff_size, data_size, 0, 0))
        for tag, data in chunks:
            out.write(struct.pack('<4sI', tag, len(data)))
            out.write(data)
            if len(data) & 1:
                out.write(bytes(1))
        out.write(struct.pack('<4sI', b'data', 0xffffffff))
        source.seek(info.offset)
        remaining = info.size
        while remaining:
            data = source.read(min(remaining, 1 << 18))
            if not data:
                raise ValueError('truncated PCM payload')
            if gain != 1:
                data = struct.pack(f'<{len(data)//4}f', *(value * gain for value, in struct.iter_unpack('<f', data)))
            out.write(pack_s24(data))
            remaining -= len(data)
        if data_size & 1:
            out.write(bytes(1))
