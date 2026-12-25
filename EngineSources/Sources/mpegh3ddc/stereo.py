"""Frequency-domain channel-pair side information and stereo reconstruction."""
from core import read_window
from scalefactors import boundaries, groups
import tns
import tnf
import numpy as np
from stereo_prediction import StereoPrediction


def grid(fields):
    short = fields['sequence']==2
    lengths = groups(fields['grouping']) if short else [1]
    return lengths, boundaries(short), fields['max_sfb'], ()


def pair_header(bits, independent, frequency, predictor, gaps=None):
    read = bits.read
    if read(2):
        raise ValueError("LPD channel pair unsupported")
    active, common = read(1), read(1)
    left = dict(mode='fd', independent=independent, tns=False)
    right = left.copy()
    ranges = []
    if common:
        read_window(read,left)
        right.update(left)
        if not read(1):
            right['max_sfb'] = read(4 if left['sequence']==2 else 6)
        bands = max(left['max_sfb'],right['max_sfb'])
        sizes, ends, _, _ = grid(left)
        if bands>len(ends):
            raise ValueError("stereo bandwidth exceeds grid")
        joint = gaps and not gaps.config['independent_tiles']
        if joint:
            region = gaps.grids[left['sequence']==2]
            bands = min(bands,region.start)
        mask = read(2)
        if mask==3:
            predictor.read(bits,independent,sizes,ends,bands)
            left['prediction'] = True
        first = 0
        for size in sizes:
            for band in range(bands):
                if mask==2 or (mask==1 and read(1)):
                    start = ends[band-1] if band else 0
                    for w in range(first,first+size):
                        base = w*ends[-1]
                        ranges.append(slice(base+start,base+ends[band]))
            first += size
        if joint:
            mode = read(2)
            if mode==3:
                if not hasattr(predictor,'high'):
                    predictor.high = StereoPrediction()
                predictor.high.read(bits,independent,sizes,ends,region.stop,region.start)
                left['joint_prediction'] = predictor.high
            elif hasattr(predictor,'high'):
                predictor.high.coefficients.clear()
            selected = np.zeros((sum(sizes),ends[-1]),dtype=bool)
            stride = 1 if gaps.config['high_resolution'] else 2
            first = 0
            for size in sizes:
                for k in range(region.start,region.stop,stride):
                    if mode==2 or (mode==1 and read(1)):
                        selected[first:first+size,ends[k-1]:ends[min(k+stride,region.stop)-1]] = True
                first += size
            if mode==3:
                selected = predictor.high.enabled.reshape(selected.shape)
            left['joint_mask'] = selected
    if 'joint_mask' not in left and hasattr(predictor,'high'):
        predictor.high.coefficients.clear()
    if not left.get('prediction'):
        predictor.coefficients.clear()
    if read(1):
        if read(1):
            left['ltpf'] = right['ltpf'] = (read(9),read(2))
        left['common_ltpf'] = right['common_ltpf'] = True
    after = True
    if active:
        shared = common and read(1)
        after = True if gaps and not gaps.config['after_tns'] else bool(read(1))
        if shared:
            limit = None
            if gaps:
                region = gaps.grids[left['sequence']==2]
                limit = min(bands,region.start) if gaps.config['after_tns'] else max(bands,region.stop)
            filters = tns.parse(bits,grid(left),frequency,limit)
            left['shared_filters'] = right['shared_filters'] = filters
        elif read(1):
            left['tns'] = right['tns'] = True
        else:
            (left,right)[read(1)]['tns'] = True
    return (left,right),ranges,after


def decode_pair(bits,item,independent,channels):
    if not hasattr(channels[0],'stereo'):
        channels[0].stereo = StereoPrediction()
    predictor = channels[0].stereo
    fields,ranges,after = pair_header(bits,independent,channels[0].frequency_index,predictor,channels[0].gaps)
    mask = fields[0].get('joint_mask')
    joint = mask is not None
    spectra = []
    for i,(channel,info) in enumerate(zip(channels,fields)):
        info['global_gain'] = bits.read(8)
        shared = 'sequence' in info
        if item['noise_filling']:
            info['noise'] = bits.read(8)
            if shared and i and 0<info['noise']<32:
                sign = predictor.sign if fields[0].get('prediction') else 1
                if fields[0].get('prediction') and predictor.complex:
                    raise ValueError('stereo filling requires real prediction')
                history = np.zeros(1024,dtype=np.float32)
                if not independent:
                    width = 128 if info['sequence']==2 else 1024
                    history[:width] = .5*(predictor.saved[0,-width:]+sign*predictor.saved[1,-width:])
                info['stereo_history'] = history
        if not shared:
            read_window(bits.read,info)
        lines,filters = channel.spectrum(bits,info)
        spectra.append((lines,info.get('shared_filters',filters)))
    if after and (ranges or fields[0].get('prediction')):
        # Each enhanced noise realization must follow the same stereo transform.
        count = max((len(ch.tiles) for ch in channels if ch.tiles is not None),default=0)
        for k in range(count):
            a,b = (ch.tiles[k] if ch.tiles is not None else entry[0].copy()
                   for ch,entry in zip(channels,spectra))
            if fields[0].get('prediction'):
                predictor.restore(a,b,fields[0],channels[0].shape)
            for region in ranges:
                a[region],b[region] = a[region]+b[region],a[region]-b[region]
    def filter_pair():
        for channel,(lines,filters),info in zip(channels,spectra,fields):
            if joint:
                tns.apply(lines,filters)
                if channel.tiles is not None and item['igf']['after_tns']:
                    for tile in channel.tiles:
                        tns.apply(tile,filters)
            else:
                channel.shape_spectrum(lines,filters,info)

    if not after:
        filter_pair()
    left,right = (entry[0] for entry in spectra)
    if fields[0].get('prediction'):
        predictor.restore(left,right,fields[0],channels[0].shape)
    for region in ranges:
        mid,side = left[region],right[region]
        left[region],right[region] = mid+side,mid-side
    if joint:
        late = item['igf']['after_tns']
        if late and after:
            filter_pair()
        active = [bool(f.get('igf_active')) for f in fields]
        use = mask.ravel()
        def upmix(a,b):
            if 'joint_prediction' in fields[0]:
                predictor.high.restore(a,b,fields[0],channels[0].shape)
            else:
                a[use],b[use] = a[use]+b[use],a[use]-b[use]

        if any(active):
            patches = []
            for i,ch in enumerate(channels):
                gap = ch.gaps
                if not active[i]:
                    other = channels[1-i].gaps
                    gap.choices = other.choices.copy()
                    gap.whitening = other.whitening.copy()
                    gap.tnf = other.tnf
                patches.append(gap.candidates(spectra[i][0],ch.noise,ch.tiles,joint=True))
            a,b = patches
            a[mask],b[mask] = .5*(a[mask]+b[mask]),.5*(a[mask]-b[mask])
            # A coded component in either M/S channel protects both outputs.
            holes = np.stack((left==0,right==0))
            holes[:,use] = holes[:,use].all(axis=0)
            for i,ch in enumerate(channels):
                if active[i]:
                    ch.gaps.merge(spectra[i][0],patches[i],joint=True)
                else:
                    patches[i].fill(0)
            upmix(a.ravel(),b.ravel())
        upmix(left,right)
        if any(active):
            for i,ch in enumerate(channels):
                if ch.gaps.tnf:
                    grid = ch.gaps.grid
                    span = slice(grid.low,grid.high)
                    filtered = tnf.shape(patches[i].ravel()[span])
                    np.copyto(spectra[i][0][span],filtered,where=holes[i,span])
        if not late:
            filter_pair()
    elif after:
        filter_pair()
    predictor.remember(left,right,fields)
    return [(ch.synthesize(info,entry[0]),info)
            for ch,info,entry in zip(channels,fields,spectra)]
