"""Read MPEG-H decoder elements and leading single-channel frame syntax."""
from collections import Counter


class Unsupported(Exception):
    """A mode requiring another syntax branch."""


def decoder_elements(bits, cfg):
    if cfg['frame_length_index'] != 1 or 'signal_groups' not in cfg:
        raise Unsupported("unsupported frame size or signal layout")
    read = bits.read
    count = bits.escaped(4, 8, 16) + 1
    if read(1):
        raise Unsupported("explicit element lengths")
    elements = []
    for _ in range(count):
        tag = ('sce', 'cpe', 'lfe', 'ext')[read(2)]
        item = dict(type=tag)
        elements.append(item)
        if tag == 'ext':
            ext = bits.escaped(4, 8, 16)
            length = bits.escaped(4, 8, 16)
            default = bits.escaped(8, 16)+1 if read(1) else 0
            item.update(extension=ext, bytes=length, default_bytes=default,
                        fragmented=bool(read(1)))
            payload = read(length*8).to_bytes(length,'big')
            if ext == 7:
                import hoa
                info = hoa.config(type(bits)(payload))
                info['transport'] = sum(g['count'] for g in cfg['signal_groups'] if g['kind']=='hoa')
                item['hoa'] = info
            if ext == 5:
                field = type(bits)(payload).read
                item['low_delay'] = bool(field(1))
                item['step'] = 1024 if field(1) else 64*(field(6)+1)
                if field(1):
                    item['screen_relative'] = [bool(field(1)) for _ in range(cfg['declared_objects'])]
                item.update(priority=bool(field(1)), uniform=bool(field(1)))
        elif tag in ('sce','cpe'):
            item.update(time_warp=bool(read(1)), full_band_lpd=bool(read(1)),
                        noise_filling=bool(read(1)))
            if read(1):
                item['igf'] = dict(enf=bool(read(1)), high_resolution=bool(read(1)),
                                   whitening=bool(read(1)), after_tns=bool(read(1)),
                                   start=read(5), stop=read(4))
                if tag=='cpe':
                    item['igf']['independent_tiles'] = bool(read(1))
            if tag=='cpe':
                if read(2) or read(1):
                    raise Unsupported("shifted channel pair")
                item['lpd_stereo'] = bool(read(1))
    return elements


def signed(read, width):
    sign = 1 << (width-1)
    return (read(width) ^ sign) - sign


class ObjectDecoder:
    """Predict in integer code space, publishing immutable per-time snapshots."""

    def __init__(self, count, config):
        if not 1 <= count <= 128:
            raise Unsupported("invalid OAM object count")
        self.count = count
        self.step = config.get('step',1024)
        if self.step not in (256,512,1024):
            raise Unsupported("unsupported OAM interval")
        self.uniform = config['uniform']
        # One fixed/common decision covers all axes of the spread parameter.
        self.groups = [(-8,),(-6,),(4,),(-7,),(7,) if self.uniform else (7,5,4)]
        if config['priority']:
            self.groups.append((3,))
        self.widths = tuple(n for group in self.groups for n in group)
        self.fixed = (False,)*len(self.widths)
        self.values = None

    @staticmethod
    def code(read, width):
        return signed(read,-width) if width < 0 else read(width)

    def update(self, read):
        if read(1):
            rows = [[] for _ in range(self.count)]
            fixed = []
            for group in self.groups:
                lock = self.count>1 and bool(read(1))
                shared = lock or self.count==1 or bool(read(1))
                fixed.extend([lock]*len(group))
                for i,row in enumerate(rows):
                    if not i or not shared:
                        vector = [self.code(read,n) for n in group]
                    row.extend(vector)
            self.fixed = tuple(fixed)
        else:
            if self.values is None:
                raise Unsupported("missing object prediction state")
            absolute = read(1)
            rows = [list(row) for row in self.values]
            for row in rows:
                if not read(1):
                    continue
                precision = None if absolute else read(3)+2
                for i,width in enumerate(self.widths):
                    if self.fixed[i]:
                        continue
                    if absolute:
                        row[i] = self.code(read,width)
                    elif read(1):
                        row[i] += signed(read,min(abs(width)+1,precision))
        self.values = tuple(map(tuple,rows))
        return self.values

    def packet(self, bits):
        events = []
        for offset in range(0,1024,self.step):
            if self.step==1024 or bits.read(1):
                events.append((offset,self.update(bits.read)))
        return events


def single_oam(bits, element, previous):
    decoder = ObjectDecoder(1,element)
    if previous is not None:
        decoder.values = (tuple(previous),)
    return list(decoder.update(bits.read)[0])


def coordinates(state, uniform):
    az,el,r,g,w = state[:5]
    # Clip integer codes before exponentiation to bound out-of-range deltas.
    width = min(180,max(0,w)*1.5)
    height = width if uniform else min(90,max(0,state[5])*3)
    depth = 0 if uniform else (2**(min(15,max(0,state[6]))/3)-1)/2
    return (min(180,max(-180,az*1.5)), min(90,max(-90,el*3)),
            2**(min(15,max(0,r))/3-1),
            min(5.957,max(.004,10**((min(63,max(-64,g))-32)/40))),
            int(uniform), width,height,depth)


def extension_payload(read,item):
    if item['fragmented']:
        raise Unsupported("fragmented extension")
    if read(1):
        length = item['default_bytes']
    else:
        length = read(8)
        if length == 255:
            length = 253+read(16)
    return read(length*8).to_bytes(length,'big')


def preroll(bits, configuration):
    """Validate redundant access units on a continuous, fixed-config timeline."""
    size = bits.escaped(4,4,8)
    embedded = bits.read(size*8).to_bytes(size,'big')
    if embedded and configuration != embedded:
        raise Unsupported("AudioPreRoll configuration change")
    crossfade = bits.read(1)
    bits.read(1)  # reserved
    count = bits.escaped(2,4)
    for _ in range(count):
        length = bits.escaped(16,16)
        if not length:
            raise ValueError("empty pre-roll access unit")
        bits.read(length*8)
    if len(bits.data)*8-bits.pos > 7:
        raise ValueError("unexpected AudioPreRoll data")
    return count,crossfade


def frame_prefix(bits, elements, decoder, configuration=None, hoa_history=None):
    events = []
    read = bits.read
    fields = dict(independent=bool(read(1)))
    for item in elements:
        if item['type'] != 'ext':
            break
        if not read(1):
            continue
        data = extension_payload(read,item)
        if item['extension']==3:
            if not fields['independent']:
                raise Unsupported("dependent pre-roll entry")
            count,fade = preroll(type(bits)(data),configuration)
            fields.update(preroll_units=count,crossfade=fade)
        elif item['extension']==7:
            import hoa
            info = item['hoa']
            if info['single_layer']:
                fields['hoa_controls'] = hoa.frame(type(bits)(data),info,hoa_history)
        elif item['extension']==192:
            fields['private_192_bytes'] = len(data)
            fields['sonl'] = data.startswith(b'SONL')
        elif item['extension']==5:
            if decoder is None:
                raise Unsupported("OAM without declared objects")
            events = decoder.packet(type(bits)(data))
    else:
        raise Unsupported("no core element")
    if item['type']=='cpe':
        fields['mode'] = 'cpe'
        return fields,events
    if item['type'] not in ('sce','lfe') or item.get('time_warp'):
        if decoder is None:
            raise Unsupported("unsupported first audio element")
        fields['mode'] = 'unparsed'
        return fields, events
    read_single(read,item,fields)
    return fields, events


def read_single(read,item,fields):
    if item['type']=='lfe':
        # LFE implicitly selects FD and carries neither core_mode nor TNS flags.
        fields.update(mode='fd',lfe=True,tns=False,global_gain=read(8))
        read_window(read,fields)
    elif read(1):
        fields['mode'] = 'lpd'
    else:
        fields.update(mode='fd',tns=bool(read(1)),global_gain=read(8))
        if item['noise_filling']:
            fields['noise'] = read(8)
        read_window(read,fields)


def read_window(read,fields):
    sequence = read(2)
    fields.update(sequence=sequence,shape=read(1),max_sfb=read(4 if sequence==2 else 6))
    if sequence==2:
        fields['grouping'] = read(7)


class Scanner:
    def __init__(self, cfg, configuration=None):
        self.hoa_history = {}
        self.configuration = configuration
        self.elements = cfg['elements']
        oam = [e for e in self.elements if e.get('extension')==5]
        self.decoder = None
        if cfg['declared_objects']:
            if len(oam)!=1 or not oam[0]['low_delay']:
                raise Unsupported("requires a single low-delay OAM element")
            if any(e['type']!='ext' for e in self.elements[:self.elements.index(oam[0])]):
                raise Unsupported("OAM follows coded audio")
            self.decoder = ObjectDecoder(cfg['declared_objects'],oam[0])
        self.counts = Counter()
        self.first = None
        self.frames = 0
        self.events = 0

    def push(self, bits, writer=None):
        fields,events = frame_prefix(bits,self.elements,self.decoder,self.configuration,self.hoa_history)
        if self.first is None:
            self.first = fields
        self.counts[fields['mode']] += 1
        self.counts['independent'] += fields['independent']
        for key in ('preroll_units','crossfade','private_192_bytes','sonl'):
            if key in fields:
                self.counts[key] += fields[key]
        if self.decoder:
            if self.decoder.values is None:
                raise Unsupported("initial OAM absent")
            if self.decoder.step==1024 and not events:
                events = [(0,self.decoder.values)]
            for offset,values in events:
                self.events += len(values)
                if writer is not None:
                    for index,state in enumerate(values,1):
                        writer.writerow((self.frames*1024+offset,index,
                                         *coordinates(state,self.decoder.uniform)))
        self.frames += 1

    def summary(self):
        return dict(frames=self.frames,first=self.first,counts=dict(self.counts),
                    object_metadata=self.decoder is not None,object_events=self.events)
