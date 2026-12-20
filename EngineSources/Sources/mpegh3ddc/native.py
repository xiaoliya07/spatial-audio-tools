"""Decode SCE and CPE streams without running the testbench."""
from mmap import mmap, ACCESS_READ
import shutil
import interaction
import hoa
import tns
import numpy as np
from arithmetic import Spectrum
from ltpf import Postfilter
from fdp import Predictor, WIDTH as FDP_WIDTH
from igf import GapFill
from core import Scanner, Unsupported, frame_prefix, read_single, extension_payload
from quantization import NoiseFill, descriptor, reconstruct
from render import layouts, render
from scalefactors import read_scales
from synthesis import Synthesis
from stereo import decode_pair
from transport import Bits, packet_spans


class Channel:
    def __init__(self, frequency_index=3, igf=None):
        self.frequency_index = frequency_index
        self.noise = NoiseFill()
        self.decoder = Spectrum()
        self.bank = Synthesis()
        self.predictor = Predictor()
        self.postfilter = Postfilter({3:48000,4:44100}[frequency_index])
        self.gaps = GapFill(igf,self.postfilter.rate) if igf else None
        self.alias = 0
        self.shape = 0
        self.sequence = 0

    def decode(self,bits,fields):
        lines,filters = self.spectrum(bits,fields)
        self.shape_spectrum(lines,filters,fields)
        return self.synthesize(fields,lines)

    def shape_spectrum(self,lines,filters,fields):
        active = fields.get('igf_active')
        if active and not self.gaps.config['after_tns']:
            self.gaps.apply(lines,self.noise,self.tiles)
        tns.apply(lines,filters)
        if active and self.gaps.config['after_tns']:
            if self.tiles is not None:
                for source in self.tiles:
                    tns.apply(source,filters)
            self.gaps.apply(lines,self.noise,self.tiles)

    def spectrum(self,bits,fields):
        if fields['mode']!='fd':
            raise ValueError("LPD frame unsupported")
        side = read_scales(bits,fields)
        if fields.get('lfe') and (fields.get('previous_alias',self.alias) or fields['alias']):
            raise ValueError("unsupported alias symmetry")
        if self.gaps:
            self.gaps.read(bits,fields,side[0])
        limit = None
        if self.gaps:
            grid = self.gaps.grid
            limit = min(side[2],grid.start) if self.gaps.config['after_tns'] else max(side[2],grid.stop)
        filters = tns.parse(bits,side,self.frequency_index,limit) if fields['tns'] else ()
        codes = self.decoder.frame(bits,fields,side)
        if bits.read(1):
            raise ValueError("FAC unsupported")
        seq = fields['sequence']
        if seq==1 and self.sequence in (1,2,4):
            seq = 4
        lines = reconstruct(descriptor(codes,side),0,seq==2)
        self.tiles = None
        if 'noise' in fields:
            if fields.get('igf_active') and self.gaps.config['enf']:
                if 'stereo_history' in fields:
                    raise ValueError('independent tile noise with stereo filling unsupported')
                self.tiles = np.tile(lines,(len(self.gaps.grid.tiles),1))
            self.noise.apply(lines,side,fields['noise'],seq,fields.get('stereo_history'),
                             self.gaps.grid.start if self.gaps else None,self.tiles)
        self.predictor.restore(lines,codes,side,fields)
        if self.tiles is not None and 'fdp_spacing' in fields:
            # Long-window prediction lies below the independent noise region.
            self.tiles[:,:FDP_WIDTH] = lines[:FDP_WIDTH]
        fields['effective_sequence'] = seq
        return lines,filters

    def synthesize(self,fields,lines):
        seq = fields['effective_sequence']
        kernel = 2*fields.get('previous_alias',self.alias)+fields['alias']
        pcm = self.bank.push(lines,seq,self.shape,fields['shape'],kernel)/32768
        self.alias = fields['alias']
        self.shape,self.sequence = fields['shape'],seq
        return self.postfilter.push(pcm,fields.get('ltpf'))


def decode_frames(source,cfg,stats=None,*,with_events=False):
    info = hoa.profile(cfg)
    ambient = hoa.Ambient(info) if info else None
    elements = cfg.get('elements',[])
    audio = [e for e in elements if e['type']!='ext']
    width = sum(2 if item['type']=='cpe' else 1 for item in audio)
    if not audio or width!=cfg['transport_signals'] or any(
            e['type'] not in ('sce','cpe','lfe') or e.get('time_warp') for e in audio):
        raise ValueError("native mode requires FD SCE, CPE or LFE elements")
    start = elements.index(audio[0])
    if elements[start:start+len(audio)]!=audio or any(
            e['extension'] not in (0,3,5,7,192) for e in elements[:start]) or any(
            e.get('extension') != 0 for e in elements[start+len(audio):]):
        raise ValueError("unsupported extension or element order")
    channels = []
    for item in audio:
        channels.append(Channel(cfg['frequency_index'],item.get('igf')))
        if item['type']=='cpe':
            right = Channel(cfg['frequency_index'],item.get('igf'))
            right.noise.seed = 67890
            channels.append(right)
    try:
        scanner = Scanner(cfg)
        with source.open('rb') as f, mmap(f.fileno(),0,access=ACCESS_READ) as data:
            configuration = None
            number = 0
            for kind,_,a,b in packet_spans(data):
                if kind==1:
                    configuration = data[a:b]
                if kind!=2:
                    continue
                bits = Bits(data[a:b])
                fields,events = frame_prefix(bits,elements,scanner.decoder,configuration,scanner.hoa_history)
                controls = fields.get('hoa_controls')
                if not number and fields.get('preroll_units'):
                    raise ValueError("starting mid-stream requires pre-roll synthesis")
                if 'private_192_bytes' in fields and not fields['sonl']:
                    raise ValueError("unknown private extension 192")
                block = np.empty((1024,width),dtype='<f4')
                i = 0
                for item in audio:
                    try:
                        if item['type']=='cpe':
                            decoded = decode_pair(bits,item,fields['independent'],channels[i:i+2])
                            if stats is not None:
                                stats['cpe_frames'] += 1
                                stats['predicted_pairs'] += int(decoded[0][1].get('prediction',False))
                        else:
                            if i:
                                fields = dict(independent=fields['independent'])
                                read_single(bits.read,item,fields)
                            decoded = [(channels[i].decode(bits,fields),fields)]
                        for pcm,info in decoded:
                            block[:,i] = pcm
                            if stats is not None:
                                if info.get('lfe'):
                                    stats['lfe_frames'] += 1
                                stats['tns_channel_frames'] += int(info['tns'] or 'shared_filters' in info)
                                stats['tnf_channel_frames'] += int(info.get('igf_tnf',False))
                                stats['igf_channel_frames'] += int(info.get('igf_active',False))
                                stats['fdp_channel_frames'] += int('fdp_spacing' in info)
                                stats['ltpf_channel_frames'] += int('ltpf' in info)
                                stats['stereo_fill_frames'] += int('stereo_history' in info)
                                stats['noise_channel_frames'] += int('noise' in info)
                            i += 1
                    except ValueError as exc:
                        raise ValueError(f"frame {number}, channel {i}: {exc}") from exc
                for item in elements[start+len(audio):]:
                    if bits.read(1):
                        extension_payload(bits.read,item)
                if len(bits.data)*8-bits.pos > 7:
                    raise ValueError(f"unexpected data after frame {number}")
                if ambient:
                    coefficients = ambient.decode(block[:,-ambient.width:],controls).astype('<f4')
                    block = np.concatenate((block[:,:-ambient.width],coefficients),axis=1)
                    if not np.isfinite(coefficients).all():
                        raise ValueError('invalid HOA coefficients')
                if with_events:
                    from core import coordinates
                    decoder = scanner.decoder
                    if decoder and not events and decoder.step == 1024 and decoder.values is not None:
                        events = [(0,decoder.values)]
                    yield block, [(number*1024+offset,[coordinates(s,decoder.uniform) for s in values])
                                  for offset,values in events] if decoder else []
                else:
                    yield block
                number += 1
    except Unsupported as exc:
        raise ValueError(str(exc)) from exc


def native_render(source,folder,stream,args):
    if len(stream.get('configs',{}))!=1 or stream.get('core',{}).get('limit'):
        raise ValueError("native mode requires one supported MHAS configuration")
    scene = interaction.resolve(stream,args.scene)
    cfg = next(iter(stream['configs'].values()))
    rate = {3:48000,4:44100}.get(cfg['frequency_index'])
    if not rate:
        raise ValueError("native mode requires 44.1 or 48 kHz")
    speakers = layouts.get(args.cicp)
    if args.speakers:
        import json
        speakers = json.loads(args.speakers.read_text())
    if not speakers:
        raise ValueError("missing native speaker geometry")
    kinds = [g['kind'] for g in cfg['signal_groups']]
    field = hoa.profile(cfg)
    if field and scene:
        raise ValueError('HOA with interactive scene unsupported')
    if field:
        if kinds[-1]!='hoa':
            raise ValueError('expected trailing HOA group')
        kinds = kinds[:-1]
    if any(k not in ('channels','objects') for k in kinds) or kinds!=sorted(kinds):
        raise ValueError("expected bed followed by discrete objects")
    objects = cfg['declared_objects']
    modes = (field['order']+1)**2 if field else 0
    bed = cfg['transport_signals']-objects-(field['transport'] if field else 0)
    with (folder/'timeline.csv').open('w') as timeline:
        if objects:
            timeline.write(f'BED,{bed}\nMPEGH-OAM,2,{rate},{objects}\n')
            with (folder/'direct-oam.csv').open() as metadata:
                next(metadata,None)
                shutil.copyfileobj(metadata,timeline)
    stats = dict(tnf_channel_frames=0,igf_channel_frames=0,stereo_fill_frames=0,predicted_pairs=0,fdp_channel_frames=0,ltpf_channel_frames=0,cpe_frames=0,lfe_frames=0,tns_channel_frames=0,noise_channel_frames=0)
    from contextlib import ExitStack
    with ExitStack() as files:
        channels = files.enter_context((folder/'bed.pcm').open('wb'))
        stems = files.enter_context((folder/'objects.f32').open('wb'))
        if modes:
            soundfield = files.enter_context((folder/'hoa.f32').open('wb'))
        if bed:
            channels.write(f'BED1,{rate},{bed}\n'.encode())
        for block in decode_frames(source,cfg,stats):
            channels.write(block[:,:bed].tobytes())
            stems.write(block[:,bed:bed+objects].tobytes())
            if modes:
                soundfield.write(block[:,bed+objects:].tobytes())
    result = render(folder,cfg,speakers,args.trims,spans=getattr(args,"edit_spans",None),scene=scene,calibration=args.calibration,sofa=args.sofa,brir=args.brir,target_lufs=args.target_lufs,gain_db=args.gain_db)
    result.update(**stats,backend='mpegh3ddc',channels=result["output_channels"],
                  cicp=None if args.speakers else args.cicp,
                  probability_data='libmpegh ROM',spectral_values=stream['frames']*1024*cfg['transport_signals'])
    return result
