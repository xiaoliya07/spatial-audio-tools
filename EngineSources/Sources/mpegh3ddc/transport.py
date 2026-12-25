"""Bounded MHAS packet and ISO BMFF audio description readers."""
from mmap import mmap, ACCESS_READ
from struct import unpack_from
from scene import scene
from geometry import flexible
from core import Scanner, Unsupported, decoder_elements
from samples import samples, write_stream


class Bits:
    def __init__(self, data):
        self.data = data
        self.pos = 0

    def read(self, width):
        end = self.pos + width
        if end > len(self.data)*8:
            raise ValueError("truncated bit field")
        value = int.from_bytes(self.data[self.pos//8:(end+7)//8], "big")
        self.pos = end
        return (value >> (-end % 8)) & ((1 << width)-1)

    def escaped(self, *widths):
        value = 0
        for width in widths:
            part = self.read(width)
            value += part
            if part < (1 << width)-1:
                break
        return value


def layout_info(bits):
    kind = bits.read(2)
    info = dict(layout_type=kind, reference_cicp=None)
    if kind == 0:
        info["reference_cicp"] = bits.read(6)
    elif kind in (1,2):
        count = bits.escaped(5, 8, 16) + 1
        if count>128:
            raise ValueError("excessive speaker count")
        if kind==1:
            info["speaker_indices"] = [bits.read(7) for _ in range(count)]
        else:
            info.update(flexible(bits,count))
    return info


def signal_info(bits):
    groups = []
    total = 0
    names = ("channels", "objects", "saoc", "hoa")
    for _ in range(bits.read(5) + 1):
        kind = bits.read(3)
        if kind >= len(names):
            return dict(partial_signal_groups=groups, unsupported_group_type=kind)
        count = bits.escaped(5, 8, 16) + 1
        item = dict(kind=names[kind], count=count, first_signal=total)
        groups.append(item)
        total += count
        if total > 128:
            raise ValueError("more than 128 transport signals")
        if kind == 0 and bits.read(1):
            item["layout"] = layout_info(bits)
            if item["layout"]["layout_type"] >= 3:
                return dict(partial_signal_groups=groups)
        if kind == 2 and bits.read(1):
            item["saoc_downmix_layout_code"] = bits.read(2)
    return dict(signal_groups=groups, transport_signals=total,
                declared_objects=sum(g["count"] for g in groups if g["kind"] == "objects"))


def config_extensions(bits):
    extensions = []
    for _ in range(1+bits.escaped(2,4,8)):
        kind = bits.escaped(4,8,16)
        size = bits.escaped(4,8,16)
        item = dict(type=kind,size=size)
        payload = bits.read(8*size)
        if kind==3:
            item['scene'] = scene(Bits(payload.to_bytes(size,'big')))
        extensions.append(item)
    return extensions


def config(data):
    bits = Bits(data)
    profile = bits.read(8)
    index = bits.read(5)
    rate = bits.read(24) if index == 31 else None
    frame = bits.read(3)
    reserved, delay = bits.read(1), bits.read(1)
    result = dict(profile_level=profile, frequency_index=index, explicit_hz=rate,
                  frame_length_index=frame, receiver_delay=delay, **layout_info(bits))
    if result["layout_type"] < 3:
        result.update(signal_info(bits))
        try:
            result['elements'] = decoder_elements(bits,result)
        except (Unsupported, ValueError) as exc:
            result['element_limit'] = str(exc)
        else:
            if bits.pos<len(data)*8 and bits.read(1):
                result['config_extensions'] = config_extensions(bits)
    return result


def packet_spans(data):
    pos = 0
    while pos < len(data):
        bits = Bits(data[pos:pos+16])
        kind = bits.escaped(3, 8, 8)
        label = bits.escaped(2, 8, 32)
        size = bits.escaped(11, 24, 24)
        start = pos + bits.pos//8
        pos = start + size
        if pos > len(data):
            raise ValueError("truncated MHAS packet")
        yield kind,label,start,pos


def mhas(data, writer=None):
    scanner = limit = None
    initial_config = None
    frames = 0
    configs, packets, scenes = {}, {}, []
    for kind,label,start,pos in packet_spans(data):
        size = pos-start
        packets[kind] = packets.get(kind, 0)+1
        if kind == 6 and (size != 1 or data[start] != 165):
            raise ValueError("bad sync")
        if kind == 1:
            payload = data[start:min(start+65535, pos)]
            configs[label] = config(payload)
            if initial_config is None:
                initial_config = (label,payload)
                for ext in configs[label].get('config_extensions',[]):
                    if 'scene' in ext:
                        scenes.append(dict(label=label,before_frame=frames,source='config',
                                           size=ext['size'],**ext['scene']))
            if (label,payload)!=initial_config:
                limit = "multiple configurations"
            elif not scanner and 'elements' in configs[label]:
                try:
                    scanner = Scanner(configs[label],payload)
                except Unsupported as exc:
                    limit = str(exc)
        if kind == 2:
            if label not in configs or not size:
                raise ValueError("frame without configuration or payload")
            if scanner and not limit:
                try:
                    scanner.push(Bits(data[start:min(pos,start+131072)]),writer)
                except (Unsupported,ValueError) as exc:
                    limit = str(exc)
            frames += 1
        if kind == 3:
            # Maximum 15 data sets of 65535 bytes plus group/preset fields.
            if size > 1024 * 1024:
                raise ValueError("oversized AudioSceneInfo")
            scenes.append(dict(label=label, offset=start, size=size,
                               before_frame=frames, **scene(Bits(data[start:pos]))))
    if not frames:
        raise ValueError("no MHAS frames")
    core = scanner.summary() if scanner and not limit else dict(limit=limit or "unsupported config")
    return dict(container="MHAS", core=core, frames=frames, packets=packets, configs=configs, mae=scenes)


def boxes(data, pos, end):
    while pos < end:
        if pos+8 > end:
            raise ValueError("short MP4 box")
        size, tag = unpack_from(">I4s", data, pos)
        header = 8
        if size == 1:
            if pos+16 > end:
                raise ValueError("short extended size")
            size = unpack_from(">Q", data, pos+8)[0]
            header = 16
        elif not size:
            size = end-pos
        if size < header or pos+size > end:
            raise ValueError("invalid MP4 box bounds")
        yield tag, pos+header, pos+size
        pos += size


def mp4(data, output=None):
    top = list(boxes(data, 0, len(data)))
    media = [(p,q) for tag,p,q in top if tag == b'mdat']
    fragmented = any(tag == b'moof' for tag,_,_ in top)
    spans = [()]
    for name in (b'moov', b'trak', b'mdia', b'minf', b'stbl'):
        spans = [path+((p,q),) for path in spans
                 for tag,p,q in boxes(data,*(path[-1] if path else (0,len(data)))) if tag==name]
    entries = []
    candidates = []
    for path in spans:
        left,right = path[-1]
        tables = {tag:(p,q) for tag,p,q in boxes(data,left,right)}
        if b'stsd' not in tables:
            continue
        a,b = tables[b'stsd']
        if b-a < 8:
            raise ValueError("short stsd")
        descriptions = list(boxes(data,a+8,b))
        if len(descriptions) != unpack_from(">I",data,a+4)[0]:
            raise ValueError("incorrect sample description count")
        for tag,p,q in descriptions:
            configuration = b""
            extra = False
            if tag not in (b'mha1', b'mha2', b'mhm1', b'mhm2'):
                continue
            if p+28 > q:
                raise ValueError("short audio entry")
            item = dict(codec=tag.decode())
            for name,s,t in boxes(data,p+28,q):
                if name not in (b'mhaC', b'btrt', b'm4ds', b'mhaP'):
                    extra = True
                if name == b'mhaC':
                    if t-s < 5:
                        raise ValueError("short mhaC")
                    length = unpack_from(">H",data,s+3)[0]
                    if length > t-s-5:
                        raise ValueError("short decoder config")
                    if length:
                        configuration = data[s+5:s+5+length]
                        item.update(config(configuration))
            entries.append(item)
            if (not fragmented and not extra and len(descriptions) == 1
                    and (tag == b'mhm1' or (tag == b'mha1' and configuration))
                    and {b'stsz', b'stsc'} <= tables.keys()
                    and len({b'stco', b'co64'} & tables.keys()) == 1):
                candidates.append((tables, configuration, path))
    if not entries:
        raise ValueError("no MPEG-H audio entry")
    report = dict(container="MP4", entries=entries, native_demux=False)
    if len(entries) == len(candidates) == 1:
        tables, configuration, path = candidates[0]
        from edits import read_edits
        timing = read_edits(data,*path[:3],tables,boxes)
        if timing:
            report['track_timing'] = timing
        extents = samples(data, tables, media)
        if output is None:
            count = sum(1 for _ in extents)
        else:
            count = write_stream(data, output, entries[0]["codec"], configuration, extents)
        report.update(native_demux=True, access_units=count)
    return report


def demux(source, target):
    with source.open("rb") as f, mmap(f.fileno(), 0, access=ACCESS_READ) as data:
        with target.open("xb") as out:
            if not mp4(data, out)["native_demux"]:
                raise ValueError("unsupported MP4 demux")
    return probe(target)


def probe(path):
    with path.open("rb") as f, mmap(f.fileno(), 0, access=ACCESS_READ) as data:
        return mp4(data) if data[4:8] in (b'ftyp',b'moov',b'free',b'mdat',b'wide') else mhas(data)


def direct_timeline(source, target):
    """Read from the compressed stream, without invoking a PCM decoder."""
    import csv
    with source.open('rb') as f, mmap(f.fileno(),0,access=ACCESS_READ) as data:
        with target.open('x',newline='') as output:
            writer = csv.writer(output,lineterminator='\n')
            writer.writerow(['sample','object','azimuth','elevation','radius','gain',
                             'uniform','width','height','depth'])
            result = mhas(data,writer)
            if not result['core'].get('object_metadata'):
                raise ValueError(result['core'].get('limit','no leading low-delay object'))
    return result['frames']
