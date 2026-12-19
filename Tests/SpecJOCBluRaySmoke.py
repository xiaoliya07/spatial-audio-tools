"""Run with the bundled SpecJOC executable and a 4624-byte packet JOC fixture."""
import json
from pathlib import Path
import subprocess
import sys
import tempfile


def check(tool, source):
    packets = source.read_bytes()
    assert len(packets) % 4624 == 0
    count = len(packets) // 4624
    report = json.loads(subprocess.check_output([tool, 'inspect', source]))
    for name in ('joc_coefficient_frames_decoded', 'oamd_property_frames_decoded',
                 'audio_block_anchored_emdf_frames', 'eac3_pcm_frames_decoded'):
        assert report[name] == count, (name, report[name], count)
    assert report['independent_samples'] == count * 1536
    with tempfile.TemporaryDirectory() as folder:
        folder = Path(folder)
        outputs = []
        for wrapped in (True, False):
            sample = folder / ('short.eb3' if wrapped else 'paired.ec3')
            sample.write_bytes(b''.join(packets[i + (16 if wrapped else 0):i + 4624]
                                        for i in range(0, min(count, 64) * 4624, 4624)))
            wav = sample.with_suffix(sample.suffix + '.wav')
            subprocess.run([tool, 'reconstruct', sample, wav, '--adm-policy',
                            'compatibility-sidecar', '--research-allow-missing-codecdata'], check=True)
            result = json.loads(Path(str(wav) + '.report.json').read_text())
            controls = json.loads(wav.with_suffix('.oamd-controls.json').read_text())
            assert result['pcm_samples'] == controls['sampleCount'] == min(count, 64) * 1536
            assert controls['updates'] and result['dynamic_object_count'] > 0
            outputs.append((controls, result['raw_track_peak_amplitudes']))
        assert outputs[0] == outputs[1]
        for index in (16 + 10, 16 + report['container']['core_bytes'] + 10):
            corrupt = bytearray(packets[:4624])
            corrupt[index] ^= 1
            bad = folder / 'bad.eb3'
            bad.write_bytes(corrupt)
            proc = subprocess.run([tool, 'reconstruct', bad, folder / 'invalid.wav'],
                                  stderr=subprocess.PIPE)
            assert proc.returncode != 0 and b'CRC' in proc.stderr, proc.stderr


if __name__ == '__main__':
    check(Path(sys.argv[1]).resolve(), Path(sys.argv[2]).resolve())
