"""Offline level controls shared by decode and replay."""


def parse_trims(parser, pairs):
    trims = {}
    for key,value in pairs or []:
        try:
            index, db = int(key), float(value)
        except ValueError:
            parser.error('expected integer object ID and numeric dB')
        if index in trims or index < 1 or not -120 <= db <= 24:
            parser.error('invalid or duplicate object trim')
        trims[index] = db
    return trims
