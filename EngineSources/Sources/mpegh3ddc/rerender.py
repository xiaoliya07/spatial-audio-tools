"""Render a saved native capture without recompressing or decoding its audio."""
import argparse
import interaction
from object_controls import parse_trims
import json
from pathlib import Path
from tempfile import TemporaryDirectory
from render import layouts, render, warn_clipping


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('folder',type=Path)
    target = parser.add_mutually_exclusive_group(required=True)
    target.add_argument('--cicp',type=int,choices=sorted(layouts))
    target.add_argument('--speakers',type=Path,help='ordered JSON speaker directions')
    filters = parser.add_mutually_exclusive_group()
    filters.add_argument('--calibration',type=Path,help='speaker distance, latency and gain JSON')
    filters.add_argument('--sofa',type=Path,help='render virtual layout to stereo via measured HRIR')
    filters.add_argument('--brir',type=Path,help='directory of stereo speaker-NNN.wav room responses')
    level = parser.add_mutually_exclusive_group()
    level.add_argument('--target-lufs',type=float,help='normalize final mix, -1 dBFS sample peak ceiling')
    level.add_argument('--gain-db',type=float,default=0)
    parser.add_argument('-o',type=Path,required=True)
    parser.add_argument('--object-trim',action='append',nargs=2,metavar=('ID','DB'),
                        help='adjust a numbered object before spatial rendering')
    select = parser.add_mutually_exclusive_group()
    select.add_argument('--solo-object',type=int,action='append',metavar='ID',
                        help='render only selected objects, repeat for multiple IDs')
    select.add_argument('--mute-object',type=int,action='append',metavar='ID',
                        help='silence selected objects, repeat for multiple IDs')
    interaction.controls(parser)
    args = parser.parse_args()
    info = json.loads((args.folder/'report.json').read_text())
    if info.get('backend')!='mpegh3ddc':
        parser.error('expected a native output directory')
    stream = info.get('stream',info)
    cfg, = stream['configs'].values()
    trims = parse_trims(parser,args.object_trim)
    selected = args.solo_object or args.mute_object or []
    count = cfg['declared_objects']
    if len(set(selected)) != len(selected) or any(i<1 or i>count for i in selected):
        parser.error('invalid or duplicate object selection')
    if any(i>count for i in trims):
        parser.error('object trim ID exceeds object count')
    if args.scene and (selected or trims):
        parser.error('offline object edits cannot be combined with --scene')
    if args.solo_object and any(i not in selected for i in trims):
        parser.error('cannot trim an object outside the solo selection')
    if args.mute_object and set(selected).intersection(trims):
        parser.error('cannot trim a muted object')
    scene = interaction.resolve(stream,args.scene)
    speakers = json.loads(args.speakers.read_text()) if args.speakers else layouts[args.cicp]
    with TemporaryDirectory(dir=args.o.parent) as tmp:
        path = Path(tmp)/'mix.wav'
        result = render(args.folder,cfg,speakers,trims,solo=args.solo_object,mute=args.mute_object,spans=info.get("edit_spans"),scene=scene,calibration=args.calibration,output_path=path,target_lufs=args.target_lufs,gain_db=args.gain_db,sofa=args.sofa,brir=args.brir)
        args.o.hardlink_to(path)
    warn_clipping(result)
    print(json.dumps(dict(result,cicp=args.cicp),indent=2))


if __name__=='__main__':
    main()
