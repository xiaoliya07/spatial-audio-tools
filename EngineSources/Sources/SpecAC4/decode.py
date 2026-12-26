"""SpecAC4's ICLForge adapter. It also writes DirectSpeakers ADM for channel audio."""

import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile

import ajoctest
from adm_export_metadata import finalize
from adm_master import write_adm_master
from wave_adm import read_wave, write_bed_adm


def backend():
    configured = os.environ.get('SPECAC4_FORGE')
    if configured:
        return str(Path(configured).expanduser().resolve(strict=True))
    root = Path(__file__).resolve().parents[3]
    work = Path(os.environ.get('SPECAC4_BUILD_DIR', root / 'build/specac4')).expanduser()
    built = work / 'forge-build/bin/forge'
    if built.is_file():
        return str(built.resolve())
    raise ValueError('ICLForge backend missing; run build_backend.sh or set SPECAC4_FORGE')


def progress(percent):
    if os.environ.get('SPECAC4_QUEUE_PROGRESS') == '1':
        print(f'progress={percent}', flush=True)


def run(tool, *args, env=None):
    if args[0] == 'decode' and os.environ.get('SPECAC4_QUEUE_PROGRESS') == '1':
        # Forge writes carriage-return progress on stderr. Spool stdout so
        # object mapping reports cannot block the decoder while reading it.
        with tempfile.TemporaryFile(mode='w+t') as report, subprocess.Popen(
                [tool, *map(str, args)], stdout=report, stderr=subprocess.PIPE,
                text=True, env=env) as process:
            try:
                for line in process.stderr:
                    match = re.search(r'decoding\s+(\d+) / (\d+) units', line)
                    if match and int(match[2]):
                        progress(min(85, int(match[1]) * 85 // int(match[2])))
                    elif line.strip():
                        print(line.rstrip(), file=sys.stderr, flush=True)
                if process.wait():
                    raise ValueError(f'ICLForge failed ({process.returncode})')
                report.seek(0)
                return report.read()
            except BaseException:
                process.terminate()
                raise
    with subprocess.Popen([tool, *map(str, args)], stdout=subprocess.PIPE,
                          stderr=subprocess.PIPE, text=True, env=env) as process:
        try:
            stdout, stderr = process.communicate()
        except KeyboardInterrupt:
            process.terminate()
            raise
        if process.returncode != 0:
            detail = (stderr or stdout).strip()
            raise ValueError(f'ICLForge failed ({process.returncode}): {detail}')
    if stderr:
        print(stderr.rstrip(), file=sys.stderr)
    return stdout


def probe(tool, source):
    report = json.loads(run(tool, 'probe', source, 'json=1'))
    stream = report.get('stream', {})
    if stream.get('codec') != 'ac4' or not stream.get('ac4'):
        raise ValueError('input has no decodable AC-4 TOC')
    toc = stream['ac4']
    presentations = toc['presentations_v1'] or [item['decoded'] for item in toc['presentations_v0']
                                                   if 'decoded' in item]
    groups = toc['substream_groups']
    for item in presentations:
        item['has_core'] = any(sub['kind'] == 'ajoc' for index in item['substream_groups']
                               if 0 <= index < len(groups) for sub in groups[index]['substreams'])
    return dict(container=report['container'], access_units=stream['access_units'],
                presentations=presentations, default_presentation=toc['selected_presentation'],
                bitstream_version=toc['bitstream_version'], sample_rate=toc['sample_rate_hz'],
                groups=groups)


def choose(report, requested):
    selections = {item['index']: item for item in report['presentations']}
    selected = report['default_presentation'] if requested is None else requested
    if selected not in selections:
        if requested is not None or len(selections) != 1:
            raise ValueError('unknown or ambiguous presentation; use presentations and --presentation INDEX')
        selected = next(iter(selections))
    item = selections[selected]
    if not item['selectable']:
        raise ValueError(f'presentation {selected} is disabled or unsupported')
    return item


def object_presentation(item, groups):
    indices = item['substream_groups']
    if any(index < 0 or index >= len(groups) for index in indices):
        raise ValueError('presentation references an undefined substream group')
    return any(not groups[index]['b_channel_coded'] for index in indices)


def decode(source, destination, *, output_format, presentation, layout, output_level, headroom_db,
           layer='full', catalogue=None):
    source = source.resolve(strict=True)
    destination = destination.absolute()
    tool = backend()
    report = probe(tool, source) if catalogue is None else catalogue
    item = choose(report, presentation)
    index = item['index']
    objects = object_presentation(item, report['groups'])
    if layer == 'core' and not item['has_core']:
        raise ValueError(f'presentation {index} does not contain an A-JOC core')
    if output_format == 'adm' and layout:
        raise ValueError('ADM uses the selected presentation layout; omit --layout')
    if headroom_db and output_format != 'adm':
        raise ValueError('--adm-headroom-db applies to ADM only')
    if os.path.lexists(destination):
        raise FileExistsError(destination)
    container = report['container'] or {}
    mp4_edits = (container.get('mp4') or {}).get('edits', 0)
    if mp4_edits:
        print('specac4: MP4 edit list is present; output follows the coded audio timeline',
              file=sys.stderr)
    options = [f'presentation={index}', 'strict', 'drcmode=off']
    if item['has_core']:
        # A-JOC can share a presentation with separately coded dialogue.
        # Decode the complete selection together, including its side data.
        options.append(f'decoding={layer}')
        if os.environ.get('SPECAC4_QUEUE_PROGRESS') == '1':
            print(f'呈现 #{index + 1} · A-JOC · {layer}', file=sys.stderr, flush=True)
    if output_level is not None:
        options.append(f'output-level={output_level}')
    if layout == '2.0':
        options.append('channels=2')
    elif layout:
        options.append(f'speakers={layout}')
    # Same filesystem as destination. Publish only after all checks succeed.
    object_tracks = []
    with tempfile.TemporaryDirectory(prefix='.specac4-', dir=destination.parent) as directory:
        temp = Path(directory)
        pcm = temp / 'pcm.wav'
        product = pcm
        use_ajoctest = (output_format == 'pcm' and layout == '9.1.6' and layer == 'full'
                        and item['has_core'] and objects and os.environ.get('SPECAC4_AJOCTEST') == '1')
        if use_ajoctest:
            scene = temp / 'scene.wav'
            scene_options = [option for option in options if not option.startswith('speakers=')]
            status = run(tool, 'decode', source, pcm, '', scene, *scene_options,
                         env=dict(os.environ, SPECAC4_ADM_HEADROOM_DB='0'))
            if 'SpecAC4: verified ADM sample range' not in status:
                raise ValueError('ajoctest requires the patched AC-4 object decoder')
            progress(87)
            print('ajoctest · Dolby object rendering · 9.1.6 · -12 dB', file=sys.stderr, flush=True)
            rendered = temp / 'ajoctest.wav'
            master = temp / 'render-scene.wav'
            write_adm_master(scene, master, multi_presentation=len(report['presentations']) > 1)
            try:
                ajoctest.render(master, rendered, temp, run)
            except ajoctest.UnsupportedScene as error:
                print(f'ajoctest: {error}. Using the default AC-4 renderer.', file=sys.stderr, flush=True)
                product = temp / 'fallback.wav'
                run(tool, 'decode', source, product, *options)
                use_ajoctest = False
            else:
                product = rendered
            progress(95)
        elif output_format == 'adm' and objects:
            product = temp / 'scene.wav'
            env = dict(os.environ, SPECAC4_ADM_HEADROOM_DB=str(headroom_db))
            status = run(tool, 'decode', source, pcm, '', product, *options, env=env)
            if 'SpecAC4: verified ADM sample range' not in status:
                raise ValueError('object ADM requires the patched backend from build_backend.sh')
            if read_wave(product).frames != read_wave(pcm).frames:
                raise ValueError('object ADM and rendered PCM timelines differ')
            pattern = r'^SpecAC4: object ([0-9]+) source ([0-9]+) ([0-9]+)$'
            source_groups = {member['substream']: member['group'] for member in item['members']}
            for number, substream, signal in re.findall(pattern, status, re.MULTILINE):
                substream = int(substream)
                object_tracks.append(dict(name=f'Object {number}', substream=substream, signal=int(signal) + 1,
                                          group=source_groups.get(substream)))
        else:
            run(tool, 'decode', source, pcm, *options)
            if output_format == 'adm':
                product = temp / 'bed.wav'
                write_bed_adm(pcm, product, read_wave(pcm), headroom_db)
        if output_format == 'adm':
            master = temp / 'master.wav'
            progress(87)
            write_adm_master(product, master, multi_presentation=len(report['presentations']) > 1)
            progress(95)
            if version := os.environ.get('SPECAC4_APP_VERSION'):
                finalize(master, source, version, float(os.environ.get('SPECAC4_VIDEO_FPS', '0')))
            product = master
        info = read_wave(product)
        if output_format == 'adm' and not {b'axml', b'chna'} <= info.chunks.keys():
            raise ValueError('ADM output is missing track bindings or XML')
        if output_format == 'pcm' and (info.encoding, info.bit_depth) != (3, 32):
            raise ValueError('backend did not produce Float32 PCM')
        os.link(product, destination)
    # WAVEFORMATEXTENSIBLE: front, rear and side pairs, centre, LFE, four height speakers.
    channel_layout = '7.1.4' if output_format == 'pcm' and info.mask == 0x2D63F and info.channels == 12 else None
    return dict(output=str(destination), format=output_format, presentation=index, layer=layer, objects=object_tracks,
                renderer='ajoctest' if use_ajoctest else None,
                presentation_version=item['presentation_version'], channels=info.channels,
                channel_layout=channel_layout, bit_depth=info.bit_depth, sample_rate=info.sample_rate, frames=info.frames,
                output_level_dbfs=output_level, mp4_edit_entries=mp4_edits,
                adm_headroom_db=headroom_db if output_format == 'adm' else None,
                adm_type=('objects' if objects else 'DirectSpeakers') if output_format == 'adm' else None)




def decode_all(source, directory, *, output_format, output_level, headroom_db):
    source = source.resolve(strict=True)
    report = probe(backend(), source)
    presentations = [item for item in report['presentations'] if item['selectable']]
    if not presentations:
        raise ValueError('input has no selectable AC-4 presentation')
    formats = ('adm', 'pcm') if output_format == 'both' else (output_format,)
    manifest = directory / 'Presentations.json'
    outputs, failures = [], []
    directory.mkdir()
    for item in presentations:
        index = item['index']
        for layer in ('full', 'core') if item['has_core'] else ('full',):
            for fmt in formats:
                path = directory / f'{source.stem}_P{index}_{layer.upper()}_{fmt.upper()}.wav'
                try:
                    outputs.append(decode(source, path, output_format=fmt, presentation=index, layout=None,
                                          output_level=output_level, headroom_db=headroom_db if fmt == 'adm' else 0,
                                          layer=layer, catalogue=report))
                except (OSError, ValueError, KeyError, TypeError) as error:
                    failures.append(dict(presentation=index, layer=layer, format=fmt, error=str(error)))
    result = dict(catalogue=report, outputs=outputs, failures=failures, shared_objects=shared_objects(outputs))
    with manifest.open('x', encoding='utf-8') as file:
        json.dump(result, file, indent=2, ensure_ascii=False)
    return result


def shared_objects(outputs):
    references = {}
    for output in outputs:
        for obj in output['objects']:
            key = (output['layer'], obj['substream'], obj['signal'])
            references.setdefault(key, []).append(dict(presentation=output['presentation'], name=obj['name'],
                                                     group=obj.get('group')))
    return [dict(layer=layer, substream=substream, signal=signal, references=uses)
            for (layer, substream, signal), uses in references.items()
            if len({use['presentation'] for use in uses}) > 1]
