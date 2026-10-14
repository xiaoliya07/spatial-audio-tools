# JOC implementation comparison — 2026-10-14

Reference examined: `/Users/lichongxuan/Downloads/Tool-main/src/dolbytool/core/atmos`.
This is a public-spec Python implementation under AGPL-3.0-or-later, not an
official Dolby SDK. Its code is not copied into or bundled with this application.
Only its pure Python numerical modules were run as a local comparison oracle;
FFmpeg and installed decoder applications were not invoked. Product E-AC-3 PCM,
QMF/JOC, OAMD and BWF processing remain independent Swift implementations.

## Changes and deliberate differences

| Area | Finding / action |
| --- | --- |
| Configuration 3 | TS 103 420 Table 47 identifies 5.X with a 90-degree phase shift. The reference compensates Ls/Rs in QMF with `-i` before reconstruction; Swift previously treated configurations 0 and 3 alike. Swift now applies that rotation to configuration 3, including filter flushing. Analytic signals verify the sign; official Dolby vectors remain unavailable. |
| Clip gain | Clause 6.3.3.2 defines `1 + (Y/32) * 2^(X-4)` with range [1, 8.75]. The Python formula `(1 + Y/32) * 2^(X-4)` instead spans [0.0625, 15.75]. Keep Swift's published formula; now apply non-unity gains instead of rejecting them. Gain affects object spectra and their synthesis tail, never the LFE bypass. EASY's X=4, Y=0 is unity in both implementations, so gain does not explain this file's difference. |
| QMF synthesis | Both implementations use the same matrix-N expression; no coefficient or prototype-window change. |
| Trim | Custom/default/disabled trim and valid warp are renderer controls separate from object essence. The object-monitor transport now accepts all parsed legal states, writes their complete timestamped values to `*.wav.trim.json`, and reports that layout trim/warp are not applied. Strict ADM export still rejects unrepresentable controls. |
| Reserved fields | Keep reserved mode, surround/height trim and other syntax errors explicit. Reserved warp 2/3 remain strict errors; the later [monitor correction](RESERVED-TRIM-WARP.md) retains their complete bounded trim body as opaque renderer metadata with a visible notice. Do not adopt Python's silent conversion to no warp or omission of balance values. |
| ADM / renderer | No Python speaker panner, FFmpeg core decoder or AGPL ADM writer is imported. The current Swift writer remains a local ADM graph, not a Dolby Master ADM Profile conforming exporter. |

The Table 47 text does not specify a standalone Hilbert correction algorithm or
fully describe its sign and channel convention. The QMF compensation is an
explicit experimental interpretation corroborated by signal tests and this
comparison, not a claim of official Dolby decoder equivalence.

## Signal checks

`./script/spec_joc_test.sh` verifies:

- Independent sine/cosine inputs at 1, 8 and 20 kHz: configuration-3 surrounds
  return to the front signal phase and sum coherently, residual below -74 dB.
  Configuration 0 still reconstructs the unrotated sum.
- All 256 gain code pairs fall in the published [1, 8.75] range, with the two
  endpoints tested explicitly. A non-unity end-to-end JOC test covers the
  synthesis tail and unchanged LFE samples.
- Actual custom/default/disabled/warp parsing, state reuse and reserved-code
  rejection; legal renderer controls are accepted for the object transport
  while strict export continues to reject them.
- Existing conventional E-AC-3 PCM/CRC, IMDCT, QMF latency/frequency response,
  coefficient interpolation and BWF/XML/CHNA tests.

## EASY comparison

Input: `02. EASY.m4a` previously supplied by the user. Extracted 470 complete
syncframes without decoding: 721,920 samples / 48 kHz = 15.04 seconds. JOC
configuration 3, 15 dynamic objects and one bypassed LFE; unity clip gain.

The Python modules independently parse EMDF, JOC and OAMD and reconstruct
objects using their vectorized QMF/matrix implementation. Conventional channel
PCM is the existing independent Swift float32 decode, so this comparison does
**not** independently validate E-AC-3 decoding. Gain ramps are evaluated at
sample timestamps, then quantized to 24 bits; no speaker renderer is involved.

| Comparison to Python reconstruction | Before correction | After correction |
| --- | --- | --- |
| Object residual energy / reference energy | -3.16 dB | -133.65 dB |
| Maximum absolute PCM difference | 0.287019 | 0.000000119209 |
| Maximum LFE difference | one 24-bit quantization step | one 24-bit quantization step |

Artifacts are under `build/JOCQualityAudit`: before/after BWFs, the independent
comparison script and JSON, and signal-test logs. The existing older output
files are preserved. The large earlier difference is attributable to input
phase preparation for this sample, not the identity response of the QMF bank.
Matching another public implementation does not establish perceived audio
quality, original-master recovery or Dolby conformance. Low-frequency phase
behavior, seven-channel inputs and external conformance vectors remain open.

Sources re-read directly in memory, without retaining PDFs:
[ETSI TS 103 420 V1.2.1](https://www.etsi.org/deliver/etsi_ts/103400_103499/103420/01.02.01_60/ts_103420v010201p.pdf),
clauses 4.3, 6.3.2.2, 6.3.3.2, 6.6.6 and 7.

## Full application verification

The entire EASY file reconstructed to `build/JOCQualityAudit/EASY-corrected.wav`:
7,901,184 samples, 48 kHz, 16 tracks, 77,161 continuous ADM blocks. The separate
RIFF/PCM/XML/CHNA readback validator passed. The Xcode app build succeeded and
includes the newly compiled independent engine.

`./script/spec_monitor_test.sh` passed using that bundled engine alone:
first synchronized object content in 0.70 s, full replay in 52.77 s on this
machine, all 7,901,184 stream samples identical to the corrected BWF, six
seek-time position/identity comparisons, nonzero LFE peak alignment, explicit
strict admission, cancellation and malformed-input checks. These timing values
are one local run, not a performance guarantee. The failing custom-trim source
from the user's earlier report is unidentified; its actual complete playback
has not been verified, although parser/admission branches are tested.

Git rollback baseline: tag `codex/pre-joc-reference-audit-20261014` at `b3fd8d2`.
