"""A-JOC coefficient and reconstruction primitives, TS 103 190-2 V1.3.1 §5.7.3."""


def coefficient(index, *, wet, coarse):
    """Uniform coefficient tables 29–32. The zero index is the table midpoint."""
    midpoint = (10 if wet else 25) * (1 if coarse else 2)
    if not isinstance(index, int) or not 0 <= index <= 2 * midpoint:
        raise ValueError('A-JOC coefficient index outside its quantization table')
    step = (1025 / 1024) / (5 if coarse else 10)
    return (index - midpoint) * step


def mix_subband(downmix, decorrelated, dry, wet):
    """Reconstruct one complex QMF bin using interpolated per-object rows.

    The wet input has already passed through the decorrelators. The caller
    owns QMF history, parameter interpolation, and transient ducking.
    """
    if len(dry) != len(wet):
        raise ValueError('A-JOC dry and wet matrices disagree on object count')
    return [sum((gain * signal for gain, signal in zip(dry_row, downmix, strict=True)), 0j)
            + sum((gain * signal for gain, signal in zip(wet_row, decorrelated, strict=True)), 0j)
            for dry_row, wet_row in zip(dry, wet, strict=True)]
