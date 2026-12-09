"""Finalize Dolby metadata on a staged ADM export without copying its PCM."""

from pathlib import Path
import struct
import sys
from xml.etree import ElementTree as XML

from adm_master import CHNA_ROW, dolby_metadata, read_chunk, write_chunk
from wave_adm import read_wave


def read_segments(file, extent):
    if extent is None:
        return None
    data = read_chunk(file, extent)
    if len(data) < 4:
        raise ValueError('truncated dbmd header')
    cursor = 4
    segments = {}
    while cursor < len(data) and data[cursor]:
        kind, size = struct.unpack_from('<BH', data, cursor)
        start = cursor + 3
        end = start + size
        if end >= len(data) or kind in segments:
            raise ValueError('invalid dbmd segment')
        segments[kind] = bytearray(data[start:end])
        cursor = end + 1
    return data[:4], segments


def video_rate_code(fps):
    rates = ((24000/1001, 1), (24, 2), (25, 3), (30000/1001, 5), (30, 6))
    return next((code for rate, code in rates if abs(rate - fps) < 0.005), 0)


def source_rate(path):
    try:
        info = read_wave(path)
        with path.open('rb') as file:
            existing = read_segments(file, info.chunks.get(b'dbmd'))
        segment = existing[1].get(9, b'') if existing else b''
        return (segment[111] & 15) if len(segment) > 111 else 0
    except (OSError, ValueError, struct.error):
        return 0


def lfe_tracks(file, info):
    xml = XML.fromstring(read_chunk(file, info.chunks[b'axml']).rstrip(bytes(1)))
    chna = read_chunk(file, info.chunks[b'chna'])
    count = struct.unpack_from('<H', chna, 2)[0]
    nodes = {value.upper(): node for node in xml.iter() for key, value in node.attrib.items()
             if key in ('UID', 'audioTrackFormatID', 'audioStreamFormatID', 'audioChannelFormatID')}

    def is_lfe(identifier, visited):
        identifier = identifier.strip().upper()
        if identifier in ('AC_00010004', 'AT_00010004_01', 'AC_00010020', 'AT_00010020_01'):
            return True
        node = nodes.get(identifier)
        if node is None or identifier in visited:
            return False
        visited.add(identifier)
        labels = [node.get('audioChannelFormatName', '')]
        labels.extend(el.text or '' for el in node.iter('{*}speakerLabel'))
        if any('lfe' in label.lower() for label in labels):
            return True
        return any(is_lfe(child.text or '', visited) for child in node
                   if child.tag.split('}')[-1] in ('audioTrackFormatIDRef', 'audioStreamFormatIDRef', 'audioChannelFormatIDRef'))

    return {slot for slot, uid, track, _ in CHNA_ROW.iter_unpack(chna[4:4 + count * CHNA_ROW.size])
            if any(is_lfe(value.rstrip(bytes(1)).decode('ascii'), set()) for value in (uid, track))}


def finalize(path, source, version, fps):
    info = read_wave(path)
    rate = source_rate(source) or video_rate_code(fps)
    with path.open('r+b') as file:
        container = file.read(4)
        previous = info.chunks.get(b'dbmd')
        body = dolby_metadata(info.channels, lfe_tracks(file, info), version, rate,
                              read_segments(file, previous))
        if previous and previous[1] == len(body):
            file.seek(previous[0])
            file.write(body)
            return
        end = file.seek(0, 2)
        size = end + (end & 1) + len(body)
        if container == b'RIFF' and size >= 0xffffffff:
            raise ValueError('Dolby metadata would exceed RIFF size limit')
        if end & 1:
            file.write(bytes(1))
        write_chunk(file, b'dbmd', body)
        if previous:
            file.seek(previous[0] - 8)
            file.write(b'JUNK')
        if container == b'RIFF':
            file.seek(4)
            file.write(struct.pack('<I', size))
        else:
            file.seek(info.chunks[b'ds64'][0])
            file.write(struct.pack('<Q', size))


if __name__ == '__main__':
    try:
        output, source, version, fps = sys.argv[1:]
        finalize(Path(output), Path(source), version, float(fps))
    except (OSError, ValueError, KeyError, struct.error, XML.ParseError) as error:
        sys.exit(str(error))
