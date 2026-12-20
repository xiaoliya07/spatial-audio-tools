"""Object PCM demultiplexing and point-source rendering."""
import csv
import wave
from functools import lru_cache
from itertools import combinations, zip_longest
from contextlib import ExitStack
import numpy as np


def direction(az, el):
    a,e = np.radians([az,el])
    return np.array([np.cos(e)*np.cos(a), np.cos(e)*np.sin(a), np.sin(e)])


class Panner:
    def __init__(self, speakers):
        self.axes = np.array([direction(*s) if s is not None else np.zeros(3)
                              for s in speakers])
        live = [i for i,s in enumerate(speakers) if s is not None]
        if not live or len(speakers)>32 or not np.isfinite(self.axes).all():
            raise ValueError("invalid speakers")
        self.live = live
        self.horizontal = np.all(np.abs(self.axes[live,2])<1e-10)
        self.stereo_axis = None
        if self.horizontal and len(live) == 2:
            # The bisector follows a rotated stereo pair. Opposed speakers
            # have no unique front hemisphere.
            bisector = self.axes[live].sum(axis=0)
            length = np.linalg.norm(bisector)
            if length > 1e-6:
                self.stereo_axis = bisector / length
        self.bases = []
        for n in (2,3):
            if n > len(live) or (n == 3 and self.horizontal):
                continue
            indices = np.array(list(combinations(live,n)))
            matrices = self.axes[indices].transpose(0,2,1)
            valid = np.linalg.matrix_rank(matrices,tol=1e-6) == n
            if valid.any():
                bases = matrices[valid]
                self.bases.append((indices[valid], bases, np.linalg.pinv(bases)))

    @lru_cache(maxsize=512)
    def gains(self, az, el):
        # Project onto a horizontal array before solving VBAP. At the poles
        # there is no preferred azimuth, so share energy across live speakers.
        if self.horizontal and abs(el)==90:
            result = np.zeros(len(self.axes))
            result[self.live] = 1/np.sqrt(len(self.live))
            return result
        target = direction(az,0 if self.horizontal else el)
        result = np.zeros(len(self.axes))
        if self.stereo_axis is not None:
            # Fold the rear hemisphere forward, preserving lateral position.
            # This keeps the two sides of the rear seam on the same VBAP arc.
            depth = target @ self.stereo_axis
            if depth < 0:
                target = target - 2 * depth * self.stereo_axis
        nearest = self.live[np.argmax(self.axes[self.live] @ target)]
        result[nearest] = 1
        # Minimize summed nonnegative coefficients to select the outer hull.
        best = np.inf
        for indices, matrices, inverses in self.bases:
            gains = inverses @ target
            feasible = np.flatnonzero((gains >= -1e-8).all(axis=1))
            if not len(feasible):
                continue
            projected = (matrices[feasible] @ gains[feasible,:,None])[:,:,0]
            valid = feasible[np.linalg.norm(projected-target,axis=1) < 1e-7]
            if not len(valid):
                continue
            sums = gains[valid].sum(axis=1)
            choice = sums.argmin()
            if sums[choice] < best:
                best = sums[choice]
                row = valid[choice]
                result.fill(0)
                result[indices[row]] = np.maximum(0,gains[row])
        return result/np.linalg.norm(result)


    @lru_cache(maxsize=512)
    def spread(self, az, el, width, height):
        center = self.gains(az, el)
        if width == 0 and height == 0:
            return center
        # Quadrature on an ellipse in the local tangent plane. Project each
        # point back onto the sphere so that crossing a pole is continuous.
        forward = direction(az, el)
        lateral = direction(az+90, 0)
        up = np.cross(forward, lateral)
        power = center**2 * 4
        for angle in np.arange(8)*np.pi/4:
            tangent = np.radians(width)*np.cos(angle)*lateral + np.radians(height)*np.sin(angle)*up
            distance = np.linalg.norm(tangent)
            v = forward*np.cos(distance) + tangent*np.sinc(distance/np.pi)
            a = np.degrees(np.arctan2(v[1], v[0]))
            e = np.degrees(np.arctan2(v[2], np.hypot(v[0], v[1])))
            power += self.gains(a,e)**2
        return np.sqrt(power / power.sum())


def pcm24(values):
    ints = np.clip(np.rint(values*8388608),-8388608,8388607).astype('<i4')
    return ints.ravel().view('u1').reshape(-1,4)[:,:3].tobytes()


def aligned_rows(captured, direct):
    """Require matching event clocks before using native positions with captured PCM."""
    if not direct.is_file():
        return False
    with captured.open() as left, direct.open() as right:
        a,b = csv.reader(left),csv.reader(right)
        next(a,None)
        next(a,None)
        next(b,None)
        for event,position in zip_longest(a,b):
            if not event or not position or event[:2]!=position[:2]:
                return False
    return True


def shifted_direction(az, el, offset):
    """Canonicalize spherical coordinates, including crossings of either pole."""
    az += offset[0]
    el += offset[1]
    if abs(el)>90:
        az += 180
        el = np.copysign(180-abs(el),el)
    return (az+180)%360-180,el


def extract(folder, speakers, sink=None, trims=None, *, spans=None, export=True, object_gains=None, offsets=None, updates=()):
    trims = trims or {}
    raw = folder/'objects.f32'
    with (folder/'timeline.csv').open() as stream, ExitStack() as stack:
        rows = csv.reader(stream)
        bed = next(rows,None)
        if not bed:
            if trims:
                raise ValueError("no objects to adjust")
            if raw.stat().st_size:
                raise ValueError("missing timeline")
            return dict(objects=0)
        header = next(rows,[])
        if (len(bed)!=2 or bed[0]!='BED' or len(header)!=4 or
                header[0]!='MPEGH-OAM' or header[1] not in ('1','2')):
            raise ValueError("bad capture header")
        rate,count = map(int,header[2:])
        if not 1<=count<=128 or rate<=0:
            raise ValueError("bad object count or sample rate")
        direct = folder/'direct-oam.csv'
        use_direct = speakers is not None and aligned_rows(folder/'timeline.csv',direct)
        if use_direct:
            rows = csv.reader(stack.enter_context(direct.open()))
            next(rows,None)
        extended = use_direct or header[1]=='2'
        if any(not 1<=key<=count or not -120<=db<=24 for key,db in trims.items()):
            raise ValueError("invalid object ID or trim outside -120..24 dB")
        factors = [10**(trims.get(i+1,0)/20) for i in range(count)]
        if object_gains is not None:
            if len(object_gains)!=count:
                raise ValueError("scene and object count mismatch")
            factors = np.asarray(factors)*object_gains
        if offsets is not None and len(offsets)!=count:
            raise ValueError('scene and offset count mismatch')
        spread_events = 0
        samples = np.memmap(raw,mode='r',dtype='<f4').reshape(-1,count)
        if samples.nbytes != raw.stat().st_size:
            raise ValueError("partial PCM frame")

        def writer(name,channels):
            w = stack.enter_context(wave.open(str(folder/name),'wb'))
            w.setparams((channels,3,rate,0,'NONE',''))
            return w

        stems = [writer(f'object-{i+1:03}.wav',1) for i in range(count)] if export else []
        panner = Panner(speakers) if speakers is not None else None
        if panner and export:
            mix = writer('objects-rendered.wav',len(speakers))
        preview = None
        if spans and panner and export:
            from edits import Playback
            preview = Playback(stack,folder,len(speakers),spans,lambda x:mix.writeframesraw(pcm24(x)))
        def emit(values):
            if sink is not None:
                sink(values)
            if preview:
                preview.push(values)
            elif export:
                mix.writeframesraw(pcm24(values))

        changes = iter(updates)
        change = next(changes,None)
        prev = None
        cursor = 0
        for row in rows:
            group = [row]+[next(rows,[]) for _ in range(count-1)]
            start = int(row[0])
            if not cursor<=start<len(samples) or (prev is None and start!=0):
                raise ValueError("invalid timeline position")
            if change and change['sample']<start:
                raise ValueError('scene update does not align with OAM clock')
            switching = change and change['sample']==start
            gains = []
            incoming = []
            for i,event in enumerate(group):
                if len(event)!=(10 if extended else 6) or list(map(int,event[:2]))!=[start,i+1]:
                    raise ValueError("incomplete object group")
                az,el,radius,gain = map(float,event[2:6])
                if not np.isfinite([az,el,radius,gain]).all():
                    raise ValueError("invalid metadata")
                width = height = 0.
                if extended:
                    uniform = int(event[6])
                    width,height,depth = map(float,event[7:])
                    if (uniform not in (0,1) or not 0<=width<=180 or not 0<=height<=180
                            or not np.isfinite(depth) or depth<0
                            or (uniform and (width!=height or depth!=0))):
                        raise ValueError("invalid object spread")
                    spread_events += int(bool(width or height or depth))
                if panner:
                    if switching:
                        a,e = shifted_direction(az,el,change['object_offsets'][i])
                        level = change['linear_gains'][i-count]
                        incoming.append(panner.spread(a,e,width,height)*gain*level)
                    if offsets is not None and any(offsets[i]):
                        az,el = shifted_direction(az,el,offsets[i])
                    gains.append(panner.spread(az,el,width,height)*gain*factors[i])
            current = np.array(gains)
            if panner and prev is not None:
                first = cursor-1
                for pos in range(first,start,8192):
                    block = samples[pos:min(pos+8192,start)]
                    ramp = (np.arange(len(block))[:,None]+pos-first)/(start-first)
                    emit(block@prev + (block@(current-prev))*ramp)
            if switching:
                # Finish the preceding interpolation with its own scene.
                # Apply the new controls only at the declared sample.
                current = np.asarray(incoming)
                factors = change['linear_gains'][-count:]
                offsets = change['object_offsets']
                change = next(changes,None)
            prev,cursor = current,start+1
        if change:
            raise ValueError('missing OAM event at MAE update')
        if prev is None:
            raise ValueError("empty timeline")
        from edits import blocks
        for block in blocks(samples,spans or [dict(source=0,length=len(samples))]):
            if not np.isfinite(block).all():
                raise ValueError("invalid PCM")
            for i,w in enumerate(stems):
                w.writeframesraw(pcm24(block[:,i]))
        if panner:
            for pos in range(cursor-1,len(samples),8192):
                emit(samples[pos:pos+8192]@prev)
        if preview:
            preview.finish()
        return dict(objects=count,bed_channels=int(bed[1]),object_hz=rate,
                    object_samples=len(samples),speakers=speakers,object_trim_db=trims,
                    render_metadata=('direct' if use_direct else 'backend') if panner else None,
                    oam_version=int(header[1]),spread_events=spread_events if extended else None)
