"""Direct bed and object rendering on the core sample clock."""
import wave
from contextlib import ExitStack
from tempfile import TemporaryFile
import numpy as np
from objects import Panner, extract, pcm24
from geometry import geometry, layouts


def bed_geometry(layout, count):
    if layout.get('layout_type')==1:
        indices = layout['speaker_indices']
        try:
            positions = [geometry[i] for i in indices]
        except KeyError as exc:
            raise ValueError(f'unsupported loudspeaker geometry index {exc.args[0]}') from exc
    elif layout.get('layout_type')==2:
        positions = [None if sp['lfe'] else [sp['azimuth'],sp['elevation']]
                     for sp in layout['flexible_speakers']]
    else:
        positions = layouts.get(layout.get('reference_cicp'))
    if positions is None or len(positions)!=count:
        raise ValueError("unsupported bed geometry or channel count mismatch")
    return positions


def bed_matrix(source, speakers):
    panner = Panner(speakers)
    matrix = np.zeros((len(source),len(speakers)))
    subs = [j for j,s in enumerate(speakers) if s is None]
    inputs = [j for j,s in enumerate(source) if s is None]
    for i, axis in enumerate(source):
        if axis is None:
            if len(inputs)==len(subs):
                matrix[i,subs[inputs.index(i)]] = 1
            elif subs:
                matrix[i,subs] = 1/np.sqrt(len(subs))
        else:
            if axis in speakers:
                matrix[i,speakers.index(axis)] = 1
            else:
                matrix[i] = panner.gains(*axis)
    return matrix


def bed_stream(path, channels):
    if not path.exists() or not path.stat().st_size:
        if channels:
            raise ValueError("missing bed capture, rebuild with script/build_mpegh.sh")
        return None, None
    with path.open('rb') as f:
        header = f.readline(64)
    fields = header.rstrip(b'\n').split(b',')
    if len(fields)!=3 or fields[0]!=b'BED1' or not header.endswith(b'\n'):
        raise ValueError("invalid bed header")
    rate, width = map(int,fields[1:])
    if width!=channels or width<1 or rate<=0:
        raise ValueError("unexpected bed format")
    pcm = np.memmap(path,dtype='<f4',mode='r',offset=len(header)).reshape(-1,width)
    return pcm, rate


def render(folder, cfg, speakers, trims=None, *, solo=None, mute=None, spans=None, output_path=None, gain_db=0, sofa=None, brir=None, calibration=None, scene=None, target_lufs=None):
    import hoa
    field = hoa.profile(cfg)
    groups = cfg.get("signal_groups",[])
    if not groups or any(g['kind'] not in ('channels','objects','hoa') for g in groups):
        raise ValueError("core rendering requires channel or discrete object groups")
    source = []
    for group in groups:
        if group['kind']=='channels':
            source.extend(bed_geometry(group.get('layout',cfg),group['count']))
    bed, hz = bed_stream(folder/'bed.pcm',len(source))
    objects = cfg['declared_objects']
    if objects:
        with (folder/'timeline.csv').open() as timeline:
            if timeline.readline().strip()!=f'BED,{len(source)}':
                raise ValueError("inconsistent OAM bed count")
            info = timeline.readline().strip().split(',')
            if len(info)!=4 or int(info[3])!=objects:
                raise ValueError("missing declared objects")
            if hz is not None and hz!=int(info[2]):
                raise ValueError("bed and object sample rates differ")
            hz = int(info[2])
    coefficients = None
    if field:
        if scene or groups[-1]['kind']!='hoa':
            raise ValueError('expected trailing HOA without scene interaction')
        rate = {3:48000,4:44100}.get(cfg['frequency_index'])
        if not rate or hz not in (None,rate):
            raise ValueError('inconsistent HOA clock')
        hz = rate
        decoder = hoa.speaker_matrix(field['order'],speakers)
        capture = folder/'hoa.f32'
        if not capture.exists() or capture.stat().st_size%(4096*len(decoder)):
            raise ValueError('missing or partial HOA capture')
        coefficients = np.memmap(capture,dtype='<f4',mode='r').reshape(-1,len(decoder))
    matrix = bed_matrix(source,speakers)
    updates = scene.get('updates',[]) if scene else []
    bed_updates = iter(updates)
    pending = next(bed_updates,None)
    object_gains = None
    if solo or mute:
        if scene is not None or (solo and mute):
            raise ValueError('conflicting object controls')
        ids = set(solo or mute)
        if not ids.issubset(range(1,objects+1)):
            raise ValueError('invalid object selection')
        object_gains = [float((i in ids) == bool(solo)) for i in range(1,objects+1)]
    if scene is not None:
        gains = scene['linear_gains']
        if len(gains)!=len(source)+objects:
            raise ValueError('scene and transport width mismatch')
        bed_levels = np.asarray(gains[:len(source)])
        object_gains = gains[len(source):]
    cursor = clipped = 0
    peak = 0.0
    if not -120 <= gain_db <= 24:
        raise ValueError('invalid mix gain')
    gain = 10**(gain_db/20)
    ears = None
    details = {'interaction':scene} if scene is not None else {}
    if solo or mute:
        details['solo_objects' if solo else 'muted_objects'] = sorted(ids)
    if field:
        details.update(hoa_order=field['order'],hoa_coefficients=len(decoder),hoa_format='ACN/N3D')
    if sum(bool(v) for v in (sofa,brir,calibration))>1:
        raise ValueError('choose headphone filters or speaker calibration')
    if sofa or brir:
        from binaural import Ears, sofa_filters, brir_filters
        try:
            bank,filter_info = (sofa_filters(sofa,speakers,hz) if sofa else brir_filters(brir,speakers,hz))
        except KeyError as exc:
            raise ValueError(f'incomplete SOFA file: {exc}') from exc
        details.update(filter_info)
        ears = Ears(bank)
    processor = ears
    if calibration:
        from calibration import Calibration
        processor = Calibration(calibration,len(speakers),hz)
        details['calibration'] = processor.report
    width = 2 if ears else len(speakers)
    with ExitStack() as stack:
        meter = None
        if target_lufs is not None:
            from loudness import Programme
            if gain_db:
                raise ValueError('choose either target loudness or manual gain')
            scratch = stack.enter_context(TemporaryFile(dir=folder if output_path is None else output_path.parent))
            meter = Programme(scratch,hz,layouts[2] if ears else speakers,target_lufs)
        output = stack.enter_context(wave.open(str(output_path or folder/'core-mix.wav'),'wb'))
        output.setparams((width,3,hz,0,'NONE',''))

        def write(values):
            nonlocal clipped, peak
            values = values * gain
            if not np.isfinite(values).all():
                raise ValueError("nonfinite core mix")
            peak = max(peak, float(np.max(np.abs(values), initial=0)))
            clipped += int(np.count_nonzero((values < -1) | (values >= 1)))
            output.writeframesraw(pcm24(values))

        collect = meter.push if meter else write

        def process(values):
            collect(processor.push(values) if processor else values)

        playback = None
        if spans:
            from edits import Playback
            duration = sum(span['length'] for span in spans)
            if duration*3*max(width,len(speakers))>0xffffffff-36:
                raise ValueError('edited output exceeds WAV capacity')
            playback = Playback(stack,folder if output_path is None else output_path.parent,
                                len(speakers),spans,process)
            details['presentation_samples'] = duration

        def mix(values):
            nonlocal cursor, pending, bed_levels
            end = cursor + len(values)
            if bed is not None:
                if end > len(bed):
                    raise ValueError("short bed")
                if scene is None and not solo:
                    values = values + bed[cursor:end] @ matrix
                elif scene is not None:
                    start = cursor
                    while start<end:
                        if pending and pending['sample']==start:
                            bed_levels = np.asarray(pending['linear_gains'][:len(source)])
                            pending = next(bed_updates,None)
                        stop = min(end,pending['sample']) if pending else end
                        if stop<=start:
                            raise ValueError('invalid MAE update clock')
                        values[start-cursor:stop-cursor] += (bed[start:stop]*bed_levels) @ matrix
                        start = stop
            if coefficients is not None:
                if end>len(coefficients):
                    raise ValueError('short HOA capture')
                if not solo:
                    values = values+coefficients[cursor:end]@decoder
            (playback.push if playback else process)(values)
            cursor = end

        result = extract(folder,speakers,mix,trims,spans=spans,object_gains=object_gains,
                         updates=updates,offsets=scene.get('object_offsets') if scene else None,
                         export=output_path is None)
        if result['objects']!=objects:
            raise ValueError("object count mismatch")
        if not objects:
            length = len(bed) if bed is not None else len(coefficients)
            for start in range(0,length,8192):
                mix(np.zeros((min(8192,length-start),len(speakers))))
        if coefficients is not None and cursor!=len(coefficients):
            raise ValueError('HOA length mismatch')
        if bed is not None and cursor!=len(bed):
            raise ValueError("bed and object sample lengths differ")
        if playback:
            playback.finish()
        if processor and cursor:
            collect(processor.tail)
        if meter:
            details['loudness'] = meter.finish(write)
            gain_db = details['loudness']['gain_db']
        result.update(output_samples=output.getnframes(),output_channels=width,**details)
    result.update(bed_channels=len(source),core_samples=cursor,core_hz=hz,
                  core_peak=peak,mix_gain_db=gain_db,core_clipped_values=clipped,speakers=speakers)
    return result


def warn_clipping(report):
    import math
    import sys
    count = report.get('core_clipped_values', 0)
    if count:
        gain = report['mix_gain_db'] - 20 * math.log10(report['core_peak']) - 1
        print(f"Warning: {count} clipped channel samples in mix. "
              f"For 1 dB sample headroom use --gain-db {math.floor(gain*10)/10:.1f} "
              "with the same layout and settings.", file=sys.stderr)
