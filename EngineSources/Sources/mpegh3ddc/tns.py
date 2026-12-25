"""Temporal noise shaping on dequantized, ungrouped FD spectra."""
from dataclasses import dataclass
from math import pi, sin
from core import signed


@dataclass(frozen=True)
class Filter:
    start: int
    stop: int
    reverse: bool
    taps: tuple


def predictor(symbols, resolution):
    # Form the prediction polynomial by successively reflecting lower orders.
    poly = (1.0,)
    for code in symbols:
        denominator = (1 << resolution) + (1 if code < 0 else -1)
        reflection = sin(pi * code / denominator)
        poly = tuple(a + reflection*b for a,b in zip(poly+(0.,),(0.,)+poly[::-1]))
    return poly[1:]


def parse(bits, side, frequency_index, limit=None):
    lengths, ends, active, _ = side
    short = sum(lengths)==8
    count_bits, length_bits, order_bits = (1,4,3) if short else (2,6,4)
    if limit is None:
        limit = min(active,14 if short else {3:40,4:42}[frequency_index])
    offsets = (0,)+tuple(ends)
    filters = []
    for window in range(sum(lengths)):
        count = bits.read(count_bits)
        if not count:
            continue
        resolution = 3+bits.read(1)
        top = len(ends)
        for _ in range(count):
            high = top
            top -= bits.read(length_bits)
            if top<0:
                raise ValueError("TNS filter exceeds band grid")
            order = bits.read(order_bits)
            if not order:
                continue
            reverse = bool(bits.read(1))
            width = resolution-bits.read(1)
            codes = [signed(bits.read,width) for _ in range(order)]
            if top<limit and high>top:
                base = window*ends[-1]
                filters.append(Filter(base+offsets[top],base+offsets[min(high,limit)],
                                      reverse,predictor(codes,resolution)))
    return filters


def apply(lines, filters):
    for filt in filters:
        band = lines[filt.start:filt.stop]
        if filt.reverse:
            band = band[::-1]
        # Previously synthesized bins are the filter memory. Each band
        # starts with zero history and cannot reference an adjacent window.
        for i in range(1,len(band)):
            value = float(band[i])
            for lag,weight in enumerate(filt.taps,1):
                if lag>i:
                    break
                value -= weight*float(band[i-lag])
            band[i] = value
