#!/usr/bin/env python3
"""Independent AC-4 development decoder. See README.md for supported stages."""

import argparse
import hashlib
from bisect import bisect_left, bisect_right
import json
import math
import os
import signal
import struct
import tempfile
from collections import Counter
from dataclasses import dataclass
from fractions import Fraction
from pathlib import Path

import ajoctest
from checkpoint import read_document, synthesize
from decode import backend, decode, decode_all, probe, run


class BitReader:
    def __init__(self, payload):
        self.payload = payload
        self.offset = 0

    def read(self, width):
        if self.offset + width > 8 * len(self.payload):
            raise ValueError('truncated TOC')
        value = 0
        for bit in range(self.offset, self.offset + width):
            value = value << 1 | (self.payload[bit // 8] >> (7 - bit % 8) & 1)
        self.offset += width
        return value

    def variable(self, width):
        # TS 103 190-1 V1.4.1 §4.2.2.
        value = 0
        while True:
            value += self.read(width)
            if value > 0xffffffff:
                raise ValueError('TOC integer exceeds 32 bits')
            if not self.read(1):
                return value
            value = (value + 1) << width


@dataclass(frozen=True)
class FrameHeader:
    version: int
    sequence: int
    sample_rate: int
    rate_index: int
    codec_samples: int
    global_iframe: bool
    presentations: int
    payload_base: int


def parse_raw_header(payload):
    """Shared TOC prefix. Part 1 §4.2.3.1/Table 83 and Part 2 §6.2.1.1."""
    bits = BitReader(payload)
    version = bits.read(2)
    if version == 3:
        version += bits.variable(2)
    sequence = bits.read(10)
    if sequence > 1020:
        raise ValueError('reserved sequence counter')
    if bits.read(1) and bits.read(3):
        bits.read(2)  # reserved in Part 1, br_code in Part 2
    rate = 48000 if bits.read(1) else 44100
    index = bits.read(4)
    lengths = (1920, 1920, 2048, 1536, 1536, 960, 960, 1024, 768, 768, 512, 384, 384, 2048)
    if index >= len(lengths) or (rate == 44100 and index != 13):
        raise ValueError('reserved frame rate index for base sampling frequency')
    iframe = bool(bits.read(1))
    presentations = 1 if bits.read(1) else 0
    if presentations == 0 and bits.read(1):
        presentations = 2 + bits.variable(2)
    base = 0
    if bits.read(1):
        base = 1 + bits.read(5)
        if base == 32:
            base += bits.variable(3)
    return FrameHeader(version, sequence, rate, index, lengths[index], iframe, presentations, base)


def crc16(payload, state=0):
    """Part 1 Annex G.4.2. Polynomial 0x8005, no reflection or final XOR."""
    for byte in payload:
        state ^= byte << 8
        for _ in range(8):
            state = ((state << 1) ^ (0x8005 if state & 0x8000 else 0)) & 0xffff
    return state


def read_exact(stream, length):
    data = stream.read(length)
    if len(data) != length:
        raise ValueError('truncated sync frame')
    return data


def sync_frames(stream):
    """Part 1 Annex G. Accept both length encodings. Verify AC41 CRC."""
    while sync := stream.read(2):
        offset = stream.tell() - len(sync)
        try:
            if sync not in (b'\xac\x40', b'\xac\x41'):
                raise ValueError('expected AC40 or AC41 sync word')
            size = read_exact(stream, 2)
            if size == b'\xff\xff':
                size += read_exact(stream, 3)
            data = read_exact(stream, int.from_bytes(size[-3:] if len(size) == 5 else size, 'big'))
            has_crc = sync == b'\xac\x41'
            if has_crc:
                stored = read_exact(stream, 2)
                if crc16(stored, crc16(data, crc16(size))):
                    raise ValueError('AC41 CRC mismatch')
            yield parse_raw_header(data), has_crc
        except ValueError as error:
            raise ValueError(f'frame at byte {offset}: {error}') from error


def inspect(path):
    configs = Counter()
    crc_frames = iframes = 0
    with path.open('rb') as stream:
        for header, has_crc in sync_frames(stream):
            configs[(header.version, header.sample_rate, header.rate_index,
                     header.codec_samples, header.presentations)] += 1
            crc_frames += has_crc
            iframes += header.global_iframe
    if not configs:
        raise ValueError('empty sync stream')
    keys = ('version', 'sample_rate', 'frame_rate_index', 'codec_samples_per_frame', 'presentations', 'frames')
    return dict(frames=sum(configs.values()), crc_frames=crc_frames, global_iframes=iframes,
                configurations=[dict(zip(keys, (*config, count), strict=True))
                                for config, count in sorted(configs.items())])


def playback_index(source, cache):
    # Keep the coded audio timeline, matching full SpecAC4 decode.
    stat = source.stat()
    identity = (str(source), stat.st_dev, stat.st_ino, stat.st_size, stat.st_mtime_ns)
    key = hashlib.sha256(os.fsencode(repr(identity))).hexdigest()
    cache = cache / ('playback-' + key)
    cache.mkdir(exist_ok=True)
    with source.open('rb') as stream:
        elementary = stream.read(2) in (b'\xac\x40', b'\xac\x41')
    if not elementary:
        raw = cache / 'playback.ac4'
        if not raw.exists():
            with tempfile.TemporaryDirectory(dir=cache) as directory:
                pending = Path(directory) / 'input.ac4'
                run(backend(), 'demux', source, pending)
                pending.replace(raw)
        source = raw

    index = cache / 'playback-index.json'
    if index.exists():
        return source, json.loads(index.read_text())
    offsets, times, sync = [], [], []
    clock = Fraction(0)
    # Nominal PCM counts, including fractional counts for 1000/1001 rates.
    lengths = (2002, 2000, 1920, Fraction(8008, 5), 1600, 1001, 1000,
               960, Fraction(4004, 5), 800, 480, Fraction(2002, 5), 400, 2048)
    size = source.stat().st_size
    with source.open('rb') as stream:
        while stream.tell() < size:
            offset = stream.tell()
            word = read_exact(stream, 2)
            if word not in (b'\xac\x40', b'\xac\x41'):
                raise ValueError(f'expected AC-4 sync frame at byte {offset}')
            length = int.from_bytes(read_exact(stream, 2), 'big')
            if length == 0xffff:
                length = int.from_bytes(read_exact(stream, 3), 'big')
            end = stream.tell() + length + (2 if word == b'\xac\x41' else 0)
            if end > size:
                raise ValueError('truncated AC-4 access unit')
            header = parse_raw_header(read_exact(stream, min(32, length)))
            if header.global_iframe:
                sync.append(len(offsets))
            offsets.append(offset)
            times.append(float(clock))
            clock += Fraction(lengths[header.rate_index], header.sample_rate)
            stream.seek(end)
        offsets.append(stream.tell())
    if not sync:
        raise ValueError('AC-4 has no global I-frame')
    times.append(float(clock))
    result = dict(offsets=offsets, times=times, sync=sync)
    # Concurrent windows may finish indexing the same input together.
    with tempfile.TemporaryDirectory(dir=cache) as directory:
        pending = Path(directory) / index.name
        pending.write_text(json.dumps(result))
        pending.replace(index)
    return source, result


def playback_window(source, destination, *, presentation, start, end, preroll, render_speakers=False):
    if not all(math.isfinite(value) for value in (start, end, preroll)) or not 0 <= start < end or preroll < 0:
        raise ValueError('invalid playback window')
    raw, index = playback_index(source.resolve(strict=True), destination.parent)
    offsets, times, sync = (index[key] for key in ('offsets', 'times', 'sync'))
    if start >= times[-1] - 1e-8:
        return dict(eof=True)
    last = max(bisect_left(times, min(end, times[-1])), sync[0] + 1)
    position = bisect_right(times, max(0, start - preroll)) - 1
    sync_index = max(0, bisect_right(sync, position) - 1)
    last_error = None
    # A global I-frame can still lack the selected presentation's history.
    for attempt in range(sync_index, max(-1, sync_index - 8), -1):
        first = sync[attempt]
        with tempfile.TemporaryDirectory(dir=destination.parent) as directory:
            work = Path(directory)
            section = work / 'window.ac4'
            adm = work / 'window.wav' if render_speakers else destination
            with raw.open('rb') as stream, section.open('wb') as output:
                stream.seek(offsets[first])
                remaining = offsets[last] - offsets[first]
                while remaining:
                    data = read_exact(stream, min(remaining, 1 << 20))
                    output.write(data)
                    remaining -= len(data)
            try:
                result = decode(section, adm, output_format='adm', presentation=presentation,
                                layout=None, output_level=None, headroom_db=0)
                rate = result['sample_rate']
                origin = round(times[last] * rate) - result['frames']
                if abs(origin - round(times[first] * rate)) > 1:
                    adm.unlink()
                    raise ValueError('decoded AC-4 samples do not match the indexed range')
            except ValueError as error:
                last_error = error
                continue
            window = dict(origin_seconds=max(0, origin) / rate, eof=last == len(times) - 1,
                          tracks=result['objects'], frames=result['frames'])
            if render_speakers:
                try:
                    rendered = work / 'speakers.wav'
                    ajoctest.render(adm, rendered, work, run,
                                    registry=destination.parent / 'ajoctest-registry.bin')
                    os.link(rendered, destination)
                except ajoctest.UnsupportedScene as error:
                    window['unsupported_scene'] = str(error)
            return window
    raise last_error


def main():
    cli = argparse.ArgumentParser(description=__doc__)
    commands = cli.add_subparsers(dest='command', required=True)
    scan = commands.add_parser('inspect', help='validate and summarize an Annex G sync stream')
    scan.add_argument('input', type=Path)
    core = commands.add_parser('synthesize-asf', help='write Float32 WAV from a decoded ASF checkpoint')
    core.add_argument('input', type=Path)
    core.add_argument('output', type=Path)
    catalogue = commands.add_parser('presentations', help='list presentations in AC-4/MP4/M4A')
    catalogue.add_argument('input', type=Path)
    decode_command = commands.add_parser('decode', help='decode a selected presentation to PCM or ADM')
    decode_command.add_argument('input', type=Path)
    decode_command.add_argument('output', type=Path)
    decode_command.add_argument('--format', choices=('pcm', 'adm'), default='pcm')
    decode_command.add_argument('--presentation', type=int)
    decode_command.add_argument('--layer', choices=('full', 'core'), default='full')
    decode_command.add_argument('--layout', choices=('2.0', '5.1', '5.1.2', '5.1.4', '7.1', '7.1.2', '7.1.4', '9.1.6'))
    decode_command.add_argument('--output-level', type=float, help='optional dialnorm target, -60…0 dBFS')
    decode_command.add_argument('--adm-headroom-db', type=float, default=0,
                                help='fixed attenuation for 24-bit ADM output')
    window = commands.add_parser('playback-window', help='decode an I-frame-aligned ADM playback window')
    window.add_argument('input', type=Path)
    window.add_argument('output', type=Path)
    window.add_argument('--presentation', required=True, type=int)
    window.add_argument('--start', required=True, type=float)
    window.add_argument('--end', required=True, type=float)
    window.add_argument('--preroll', required=True, type=float)
    window.add_argument('--ajoctest', action='store_true', help='render the window to 9.1.6 Float32 WAV')
    batch = commands.add_parser('decode-all', help='export each selectable presentation and its A-JOC core')
    batch.add_argument('input', type=Path)
    batch.add_argument('output', type=Path, help='new output directory')
    batch.add_argument('--format', choices=('pcm', 'adm', 'both'), default='both')
    batch.add_argument('--output-level', type=float)
    batch.add_argument('--adm-headroom-db', type=float, default=0)
    args = cli.parse_args()
    try:
        if args.command == 'inspect':
            result = inspect(args.input)
        elif args.command == 'presentations':
            result = probe(backend(), args.input.resolve(strict=True))
            if args.input.suffix.lower() == '.ac4':
                try:
                    configs = inspect(args.input)['configurations']
                    result['coded_duration_seconds'] = sum(
                        row['frames'] * row['codec_samples_per_frame'] / row['sample_rate']
                        for row in configs
                    )
                except (OSError, ValueError):
                    pass
        elif args.command == 'playback-window':
            os.environ["SPECAC4_PLAYBACK_OBJECT_GAIN"] = "1"
            os.environ.pop("SPECAC4_QUEUE_PROGRESS", None)
            result = playback_window(args.input, args.output, presentation=args.presentation,
                                     start=args.start, end=args.end, preroll=args.preroll,
                                     render_speakers=args.ajoctest)
        elif args.command in ('decode', 'decode-all'):
            if args.output_level is not None and not -60 <= args.output_level <= 0:
                raise ValueError('output level must be between -60 and 0 dBFS')
            if not 0 <= args.adm_headroom_db <= 60:
                raise ValueError('ADM headroom must be between 0 and 60 dB')
            if args.command == 'decode-all':
                result = decode_all(args.input, args.output, output_format=args.format,
                                    output_level=args.output_level, headroom_db=args.adm_headroom_db)
            else:
                result = decode(args.input, args.output, output_format=args.format,
                                presentation=args.presentation, layout=args.layout, layer=args.layer,
                                output_level=args.output_level, headroom_db=args.adm_headroom_db)
        else:
            result = synthesize(read_document(args.input), args.output)
        print(json.dumps(result, indent=2))
    except (OSError, ValueError, KeyError, TypeError, struct.error) as error:
        cli.exit(1, f'specac4: {error}\n')


def interrupt(_signum, _frame):
    raise KeyboardInterrupt


if __name__ == '__main__':
    signal.signal(signal.SIGTERM, interrupt)
    try:
        main()
    except KeyboardInterrupt:
        raise SystemExit(130)
