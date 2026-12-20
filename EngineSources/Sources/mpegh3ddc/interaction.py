"""Resolve main MAE scenes into transport-order gains and object offsets."""
import json


def controls(parser):
    parser.add_argument('--scene',type=str,metavar='JSON',
                        help='apply MAE settings from file ({} selects defaults)')


def set_direction(group, state, offsets):
    bounds = group.get('position_codes')
    if bounds is None:
        raise ValueError(f"group {group['id']} position not permitted")
    for axis,step,limit in (('azimuth',1.5,180),('elevation',3,90)):
        if axis not in offsets:
            continue
        value = offsets[axis]
        negative,positive = bounds[axis]
        if (type(value) not in (int,float) or not -limit<=value<=limit
                or not -negative*step<=value<=positive*step or value%step):
            raise ValueError(f"group {group['id']} invalid {axis} offset")
        state[axis] = value


def resolve(stream, path):
    if not path:
        return None
    with open(path,encoding='utf-8') as f:
        requested = json.load(f)
    if not isinstance(requested,dict) or requested.keys()-{'preset','groups','switches'}:
        raise ValueError('expected MAE preset, groups or switches')
    configs = stream['configs']
    scenes = stream.get('mae',[])
    if len(configs)!=1 or not scenes or scenes[0]['before_frame']:
        raise ValueError('requires one configuration and an initial MAE scene')
    label,cfg = next(iter(configs.items()))
    states = []
    last = -1
    for scene in scenes:
        frame = scene['before_frame']
        if not scene['main'] or not last<frame<stream['frames']:
            raise ValueError('expected ordered main MAE updates within the program')
        state = resolve_scene(scene,label,cfg,requested)
        if not states or state!=states[-1][1]:
            states.append((frame*1024,state))
        last = frame
    initial = states[0][1]
    if len(states)>1:
        initial['updates'] = [dict(sample=t,**state) for t,state in states[1:]]
    return initial


def resolve_scene(scene,label,cfg,requested):
    if str(scene['label'])!=str(label):
        raise ValueError('MAE stream label mismatch')
    if any(d['type'] in (8,9) for d in scene['datasets']):
        raise ValueError('unsupported MAE preset extension or loudness compensation')
    groups = {g['id']:g for g in scene['groups']}
    switches = {s['id']:s for s in scene['switch_groups']}
    state = {i:dict(on=g['default_on'],gain_db=0,locked=False,azimuth=0,elevation=0,lock_position=False) for i,g in groups.items()}
    owners = {}
    selected = {}
    for sid,s in switches.items():
        if s['default_group'] not in s['group_ids']:
            raise ValueError('invalid default switch member')
        selected[sid] = s['default_group'] if s.get('default_on',True) else None
        for i in s['group_ids']:
            if i not in groups or i in owners:
                raise ValueError('unknown or repeated switch member')
            owners[i] = sid

    pid = requested.get('preset')
    if 'preset' in requested:
        preset = next((p for p in scene['presets'] if p['id']==pid),None)
        if type(pid)!=int or preset is None:
            raise ValueError('unknown MAE preset')
        seen = set()
        chosen = {}
        for c in preset['conditions']:
            i = c['reference_id']
            if i not in groups or i in seen:
                raise ValueError('unsupported MAE condition or duplicate reference')
            seen.add(i)
            v = state[i]
            v['on'] = c['on']
            if i in owners:
                sid = owners[i]
                if c['on']:
                    if sid in chosen:
                        raise ValueError('preset activates multiple switch members')
                    chosen[sid] = i
                elif selected[sid]==i:
                    selected[sid] = None
            if 'gain_code' in c:
                v['gain_db'] = (c['gain_code']-191)/2
            v['locked'] = c.get('lock_gain',False)
            v['lock_position'] = c.get('lock_position',False)
            if 'position_codes' in c:
                az,el,distance = c['position_codes']
                if distance!=12:
                    raise ValueError('non-neutral MAE distance factor unsupported')
                set_direction(groups[i],v,dict(azimuth=(az-128)*1.5,elevation=(el-32)*3))
        selected.update(chosen)

    def entries(key, known):
        items = requested.get(key,{})
        if not isinstance(items,dict):
            raise ValueError(f'expected {key} keyed by MAE ID')
        for name,value in items.items():
            if not name.isdecimal() or str(int(name))!=name or int(name) not in known:
                raise ValueError(f'unknown MAE {key} ID {name}')
            yield int(name),value

    for sid,choice in entries('switches',switches):
        s = switches[sid]
        if choice is None:
            if not s['switchable']:
                raise ValueError('switch group cannot be disabled')
        elif type(choice)!=int or choice not in s['group_ids']:
            raise ValueError('invalid switch selection')
        selected[sid] = choice
    for i,sid in owners.items():
        if selected[sid] is None and not switches[sid]['switchable']:
            raise ValueError('required switch group has no selection')
        state[i]['on'] = selected[sid]==i

    for i,changes in entries('groups',groups):
        if not isinstance(changes,dict) or changes.keys()-{'on','gain_db','azimuth','elevation'}:
            raise ValueError('unexpected MAE group controls')
        g,v = groups[i],state[i]
        if 'azimuth' in changes or 'elevation' in changes:
            if v['lock_position']:
                raise ValueError(f'group {i} position locked by preset')
            set_direction(g,v,changes)
        if 'on' in changes:
            if i in owners or not g['switchable'] or type(changes['on'])!=bool:
                raise ValueError(f'group {i} cannot be toggled directly')
            v['on'] = changes['on']
        if 'gain_db' in changes:
            db = changes['gain_db']
            if type(db) not in (int,float) or v['locked'] or 'gain_codes' not in g:
                raise ValueError(f'group {i} gain not permitted')
            lo,hi = g['gain_codes']
            total = v['gain_db']+db
            if not max(-63,lo-64)<=total<=hi:
                raise ValueError(f'group {i} gain outside allowed range')
            v['gain_db'] = total

    gains = [1.0]*cfg['transport_signals']
    bed = len(gains)-cfg['declared_objects']
    offsets = [[0,0] for _ in range(cfg['declared_objects'])]
    used = set()
    for i,g in groups.items():
        v = state[i]
        for index in g['element_ids']:
            if index in used or not 0<=index<len(gains) or index>scene['max_id']:
                raise ValueError('overlapping or out-of-range MAE element')
            used.add(index)
            if v['azimuth'] or v['elevation']:
                if index<bed:
                    raise ValueError('MAE position requires discrete objects')
                offsets[index-bed] = [v['azimuth'],v['elevation']]
            gains[index] = 10**(v['gain_db']/20) if v['on'] else 0.
    return dict(scene_id=scene['scene_id'],preset=pid,groups=state,switches=selected,
                linear_gains=gains,object_offsets=offsets)
