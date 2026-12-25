"""Frequency-domain SCE side information and differential scale factors."""
from itertools import accumulate

# ISO/IEC 14496-3 scale-factor alphabet, grouped by canonical prefix length.
# Entries are signed deltas, not indices into a decoder-specific VLC table.
ALPHABET = (
    (0,), (), (-1,), (1,-2,2), (-3,3), (-4,4,-5,5), (6,-6,7),
    (-7,8,-8,9,-9), (10,-10,-11,11), (12,-12,13,-13,14,-14),
    (16,15,17,18,-15,-17), (-16,19,-18,-19,20,-20),
    (21,-21,22,-22,23), (-23,-25,25,-27,-24,-26,24,-28),
    (27,29,-30,-29), (26,-31,-34,-33,-32,-36,28),
    (-35,-38,-37), (30,-39,-41,-57,-59,-58,-60),
    (38,39,40,41,42,57,37,31,32,33,34,35,36,44,51,52,53,54,55,56,
     50,45,46,47,48,49,58,-54,-52,-51,-50,-55,43,60,59,-56,-53,
     -45,-44,-42,-40,-43,-49,-48,-46,-47)
)


def difference(bits):
    # Rank among prefixes that did not terminate at a shallower level.
    rank = 0
    for symbols in ALPHABET:
        rank = (rank << 1) | bits.read(1)
        if rank < len(symbols):
            return symbols[rank]
        rank -= len(symbols)
    raise ValueError("invalid scale factor prefix")


def groups(mask):
    lengths = [1]
    for shift in reversed(range(7)):
        if mask & (1 << shift):
            lengths[-1] += 1
        else:
            lengths.append(1)
    return lengths


def boundaries(short):
    # Band widths in spectral lines for 44.1 and 48 kHz.
    if short:
        widths = [4]*5+[8]*3+[12]*3+[16]*3
    else:
        widths = [4]*10+[8]*7+[12]*4+[16]*2+[20]*2+[24]*2+[28]*2+[32]*19+[96]
    return tuple(accumulate(widths))


def read_scales(bits, fields):
    short = fields['sequence']==2
    lengths = groups(fields['grouping']) if short else [1]
    ends = boundaries(short)
    active = fields['max_sfb']
    if active > len(ends):
        raise ValueError("scale factor band exceeds sampling grid")
    if not fields.get('common_ltpf') and bits.read(1):
        fields['ltpf'] = (bits.read(9),bits.read(2))
    if not short and not fields['independent'] and bits.read(1):
        fields['fdp_spacing'] = bits.read(8)
    if fields['independent']:
        fields['previous_alias'] = bits.read(1)
    fields['alias'] = bits.read(1)
    value = fields['global_gain']
    values = []
    for i in range(len(lengths)*active):
        if i:
            value += difference(bits)
        if not 0 <= value <= 255:
            raise ValueError("scale factor outside 8-bit range")
        values.append(value)
    return lengths, ends, active, values


def supported(cfg):
    audio = [e for e in cfg.get('elements',[]) if e['type']!='ext']
    return (cfg['frequency_index'] in (3,4) and cfg['transport_signals']==1
            and len(audio)==1 and audio[0]['type']=='sce' and not audio[0]['time_warp'])


def scale_frames(source, cfg):
    from core import Scanner, Unsupported, frame_prefix
    from transport import Bits, packet_spans
    from mmap import ACCESS_READ, mmap

    try:
        scanner = Scanner(cfg)
        with source.open('rb') as stream, mmap(stream.fileno(),0,access=ACCESS_READ) as data:
            for kind,_,start,end in packet_spans(data):
                if kind != 2:
                    continue
                bits = Bits(data[start:min(end,start+131072)])
                fields,_ = frame_prefix(bits,scanner.elements,scanner.decoder,hoa_history=scanner.hoa_history)
                if fields['mode']!='fd':
                    raise ValueError("expected SCE frequency-domain frame")
                yield read_scales(bits,fields)
    except Unsupported as exc:
        raise ValueError(str(exc)) from exc
