"""ASF reconstruction and reference IMDCT. Part 1 V1.4.1 §5.1.3, §5.5.2–3."""

import cmath
import math
from functools import cache


FULL_LENGTHS = (2048, 1920, 1536)


def reconstruct_band(quantized, scale_factor):
    """Reconstruct one band from signed ASF indices and the resolved scale factor."""
    if not isinstance(scale_factor, int) or not 0 <= scale_factor <= 255:
        raise ValueError('ASF scale factor is outside 0…255')
    gain = 2.0 ** ((scale_factor - 100) / 4)
    spectrum = []
    for index in quantized:
        if not isinstance(index, int) or abs(index) > 8191:
            raise ValueError('invalid ASF quantized index')
        spectrum.append(math.copysign(gain * abs(index) ** (4 / 3), index))
    return spectrum


def imdct(spectrum):
    """P60–P63. Direct inverse DFT for clarity, with the specified 1/N scaling."""
    n = len(spectrum)
    half, quarter = n // 2, n // 4
    phases = [cmath.rect(-1, math.pi * (8 * k + 1) / (8 * n)) for k in range(half)]
    rotated = [complex(spectrum[n - 2 * k - 1], spectrum[2 * k]) * phases[k]
               for k in range(half)]
    roots = [cmath.rect(1, math.tau * k / half) for k in range(half)]
    transformed = [sum(value * roots[k * sample % half] for k, value in enumerate(rotated))
                   * phases[sample] / n for sample in range(half)]
    block = [0.0] * (2 * n)
    for i in range(quarter):
        near = transformed[i]
        across = transformed[quarter + i]
        before_middle = transformed[quarter - i - 1]
        before_end = transformed[half - i - 1]
        block[2*i:2*i+2] = (across.imag, -before_middle.real)
        block[half+2*i:half+2*i+2] = (near.real, -before_end.imag)
        block[n+2*i:n+2*i+2] = (across.real, -before_middle.imag)
        block[n+half+2*i:n+half+2*i+2] = (-near.imag, before_end.real)
    return block


def bessel_i0(x):
    term = total = 1.0
    for k in range(1, 100):
        term *= (x / (2 * k)) ** 2
        next_total = total + term
        if next_total == total:
            break
        total = next_total
    return total


@cache
def kbd(full_length, length):
    # Table 186. The common I0(pi*alpha) denominator cancels in the ratio.
    alpha = (3, 4, 4.5, 5, 6)[(full_length // length).bit_length() - 1]
    kernel = [bessel_i0(math.pi * alpha * math.sqrt(max(0.0, 1 - (2 * i / length - 1) ** 2)))
              for i in range(length + 1)]
    total = math.fsum(kernel)
    partial = 0.0
    left = []
    for value in kernel[:-1]:
        partial += value
        left.append(math.sqrt(partial / total))
    return tuple(left)


class Synthesis:
    """One channel's overlap state, with P64 scaling and the base-rate KBD windows."""

    def __init__(self, full_length):
        if full_length not in FULL_LENGTHS:
            raise ValueError('expected base-rate full length 2048, 1920 or 1536')
        self.full_length = full_length
        self.previous = full_length
        self.overlap = [0.0] * full_length

    def push(self, spectrum):
        n = len(spectrum)
        if n not in {self.full_length >> i for i in range(5)}:
            raise ValueError('invalid transform length for this channel')
        if not all(math.isfinite(value) for value in spectrum):
            raise ValueError('non-finite spectral line')
        block = imdct(spectrum)
        window_length = min(n, self.previous)
        left = kbd(self.full_length, window_length)
        skip = (self.full_length - window_length) // 2
        for i, weight in enumerate(reversed(left), skip):
            self.overlap[i] *= weight
        self.overlap[skip + window_length:] = [0.0] * skip
        start = (self.full_length - n) // 2
        for i in range(skip - start, n):
            j = start + i
            weight = left[j - skip] if j < skip + window_length else 1.0
            self.overlap[j] += block[i] * weight
        output = self.overlap[:n]
        self.overlap = self.overlap[n:n+start] + block[n:] + [0.0] * start
        self.previous = n
        return output
