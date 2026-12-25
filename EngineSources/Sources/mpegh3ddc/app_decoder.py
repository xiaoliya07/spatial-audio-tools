"""Application transport for the native MPEG-H engine. PCM clock is zero based."""
import argparse
import csv
from contextlib import ExitStack
from mmap import mmap, ACCESS_READ
from pathlib import Path
import struct
import sys
import tempfile
import wave
import numpy as np
from native import decode_frames
from objects import Panner, pcm24
from render import bed_geometry, bed_matrix, layouts
from transport import config, mp4, packet_spans


def inspect(path, folder):
    with path.open('rb') as f, mmap(f.fileno(),0,access=ACCESS_READ) as data:
        if data[4:8] in (b'ftyp',b'moov',b'free',b'mdat',b'wide'):
            path = folder/'source.mhas'
            with path.open('xb') as out:
                if not mp4(data,out)['native_demux']:
                    raise ValueError('unsupported MPEG-H MP4 track')
    with path.open('rb') as f, mmap(f.fileno(),0,access=ACCESS_READ) as data:
        initial = None
        frames = 0
        for kind,label,a,b in packet_spans(data):
            if kind == 1:
                if initial and initial != (label,data[a:b]):
                    raise ValueError('configuration change')
                initial = label,data[a:b]
            elif kind == 2:
                if not initial or label != initial[0] or a==b:
                    raise ValueError('frame without configuration')
                frames += 1
            elif kind == 6 and data[a:b]!=b'\xa5':
                raise ValueError('invalid sync')
        if not frames:
            raise ValueError('missing MPEG-H frames')
        return path,config(initial[1]),frames


def run(args):
    with ExitStack() as stack:
        folder = Path(stack.enter_context(tempfile.TemporaryDirectory()))
        path,cfg,total = inspect(args.input,folder)
        rate = {3:48000,4:44100}[cfg['frequency_index']]
        speakers = layouts[args.layout]
        live = args.wave is None
        if live and args.layout == 13:
            speakers = [speakers[i] for i in [6,7,2,3,4,5,0,1,*range(8,24)]]
        axes = []
        count = cfg['declared_objects']
        kinds = [g['kind'] for g in cfg['signal_groups']]
        if kinds != sorted(kinds) or set(kinds)-{'channels','objects'}:
            raise ValueError('expected channel bed and discrete objects')
        for group in cfg['signal_groups']:
            if group['kind']=='channels':
                axes.extend(bed_geometry(group.get('layout',cfg),group['count']))
        bed = len(axes)
        if bed+count!=cfg['transport_signals']:
            raise ValueError('signal count mismatch')
        routes = bed_matrix(axes,speakers)
        pan = Panner(speakers)
        if not live:
            print('MPEGH_TOTAL_FRAMES:',total,flush=True)
            if str(args.wave)!='/dev/null':
                wav = stack.enter_context(wave.open(str(args.wave),'wb'))
                wav.setparams((len(speakers),3,rate,0,'NONE',''))
            else:
                wav = None
        if count and args.timeline:
            timeline = stack.enter_context(args.timeline.open('x'))
            writer = csv.writer(timeline,lineterminator='\n')
            if live:
                writer.writerow(['BED',bed])
            writer.writerow(['MPEGH-OAM',3 if live else 2,rate,count])
            pcm = stack.enter_context(args.objects.open('xb'))
            if live:
                gains = stack.enter_context(args.objects.with_suffix('.gains').open('xb'))
                gains.write(struct.pack('<II',count,len(speakers)))
        if live:
            sys.stdout.buffer.write(struct.pack('<ii',rate,len(speakers)))
            sys.stdout.buffer.flush()
        pending = np.empty((0,bed+count),dtype='f4')
        start = 0
        previous = None
        clipped = 0

        def emit(end,current):
            nonlocal pending,start,previous,clipped
            n = end-start
            if n<0 or n>len(pending) or (count and n and previous is None):
                raise ValueError('invalid object time')
            if n:
                data,pending = pending[:n],pending[n:]
                mix = data[:,:bed] @ routes
                if count:
                    signals = data[:,bed:]
                    mix += signals @ previous
                    if not np.array_equal(previous,current):
                        mix += (signals @ (current-previous))*(np.arange(n)[:,None]/n)
                if not np.isfinite(mix).all():
                    raise ValueError('invalid mix')
                if live:
                    sys.stdout.buffer.write(mix.astype('<f4').tobytes())
                elif wav:
                    clipped += int(np.count_nonzero((mix < -1)|(mix >= 1)))
                    wav.writeframesraw(pcm24(mix))
            start,previous = end,current

        for number,(data,events) in enumerate(decode_frames(path,cfg,with_events=True),1):
            pending = np.concatenate((pending,data))
            if count and args.timeline:
                pcm.write(data[:,bed:].tobytes())
                if live:
                    pcm.flush()
            if not count:
                emit(number*1024,None)
            for sample,states in events:
                if len(states)!=count:
                    raise ValueError('object count mismatch')
                matrix = np.array([pan.spread(a,e,w,h)*gain for a,e,r,gain,u,w,h,d in states])
                if args.timeline:
                    if live:
                        peaks = np.max(np.abs(data[:,bed:]),axis=0)
                        writer.writerows((sample,i,*state,float(peaks[i-1])*state[3])
                                         for i,state in enumerate(states,1))
                    else:
                        writer.writerows((sample,i,*state) for i,state in enumerate(states,1))
                    if live:
                        timeline.flush()
                        gains.write(struct.pack('<q',sample)+matrix.astype('<f4').tobytes())
                        gains.flush()
                emit(sample,matrix)
            if len(pending)>65536:
                raise ValueError('missing object updates')
            if not live and (number%32==0 or number==total):
                print(f'Frames Processed: [{number}]',flush=True)
        emit(total*1024,previous)
        if clipped:
            print(f'Clipped channel samples: {clipped}',file=sys.stderr)


if __name__=='__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('input',type=Path)
    parser.add_argument('--layout',type=int,choices=layouts,required=True)
    parser.add_argument('--wave',type=Path)
    parser.add_argument('--timeline',type=Path)
    parser.add_argument('--objects',type=Path)
    args = parser.parse_args()
    if bool(args.timeline)!=bool(args.objects):
        parser.error('timeline and object PCM must be requested together')
    try:
        run(args)
    except (ValueError,KeyError,OSError,IndexError) as error:
        parser.error(str(error))
