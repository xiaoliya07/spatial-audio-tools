"""Write a mono ASF synthesis checkpoint as IEEE Float32 RIFF/WAVE."""

import json
import math
import struct

from synthesis import Synthesis, reconstruct_band


def synthesize(document, output):
    rate = document['sample_rate']
    full_length = document['full_length']
    if (rate, full_length) not in ((44100, 2048), (48000, 2048), (48000, 1920), (48000, 1536)):
        raise ValueError('unsupported base sample rate and transform length')
    synthesis = Synthesis(full_length)
    pcm = bytearray()
    for block in document['blocks']:
        spectrum = []
        for band in block:
            spectrum.extend(reconstruct_band(band['indices'], band['scale_factor']))
        samples = synthesis.push(spectrum)
        # Explicit unit conversion. Input checkpoint uses signed 16-bit PCM units.
        # Float32 permits overs without a signal-dependent gain or clipping.
        pcm.extend(struct.pack(f'<{len(samples)}f', *(value / 32768 for value in samples)))
    if not pcm or len(pcm) > 0xffffffff - 48:
        raise ValueError('expected nonempty PCM within the RIFF size limit')
    frames = len(pcm) // 4
    header = struct.pack('<4sI4s4sIHHIIHH4sII4sI', b'RIFF', 48 + len(pcm), b'WAVE',
                         b'fmt ', 16, 3, 1, rate, rate * 4, 4, 32, b'fact', 4, frames,
                         b'data', len(pcm))
    with output.open('xb') as stream:
        stream.write(header)
        stream.write(pcm)
    floats = (value for value, in struct.iter_unpack('<f', pcm))
    peak = max(map(abs, floats))
    return dict(frames=frames, sample_rate=rate, peak=peak,
                peak_dbfs=20 * math.log10(peak) if peak else None)


def read_document(path):
    with path.open(encoding='utf-8') as stream:
        return json.load(stream)
