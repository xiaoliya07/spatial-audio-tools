# Public-spec decoder audit — 2026-10-14

## Wider regression audit — 2026-10-20

Boundary and state-rollback hardening, deterministic malformed-input tests,
all 64 asymmetric basic/render mask combinations, 1,601-file prefix checks
with real object PCM synthesis, and 20 full-track syntax/metadata/interpolation
checks are recorded in [the regression audit](DECODER-REGRESSION-AUDIT.md).
The report distinguishes these checks from full-track PCM validation and
preserves existing unsupported-profile and renderer-trim limitations.

## Trim presence flag order correction — 2026-10-20

Cruel Summer reproduced `Truncated bitstream at bit 571` in the independent
object monitor. Its audio-block carrier, frame CRC, JOC coefficients, OAMD
structure and complete object element were valid. The failure occurred in the
following bounded trim element, not in the audio payload or object positions.

The parser incorrectly consumed `trim_balance_presence[]` as a five-bit
unsigned integer. It now reads the transmitted flags in array index order,
0 first, then consumes each present field using its index in TS 103 420
5.5.12 / 5.6.5.5 Table 34. For example, the transmitted `00110` flags indicate
surround and height, whose values each occupy four bits. The old integer
interpretation consumed a four-bit height plus a five-bit balance, losing the
next configuration boundary. There is one corrected interpretation, with no
heuristic retry, ignored syntax or decoder fallback.

The first real trim body has 47 bits:
`01001010000110011110001100001100110011011110000`.
It decodes to warp 1, global custom mode, configuration 1 surround −4.5 dB and
height −6 dB, configuration 4 surround/height −3 dB, and default trim for the
other seven configurations. All per-object trim-disable flags are false.
All 5,592 frames now pass property parsing. The monitor preserves this renderer
state and retains its existing notice that raw object monitoring does not
apply layout trim or warp. Strict ADM export still refuses this conversion.

Regression coverage includes all 32 presence combinations (an all-ones mask
cannot reveal reversed order), the exact bounded real trim body, state reuse,
unchanged object gain/position updates and strict-export rejection. The real
application regression removes Cavern and OpenJOC decoder executables from its
resources and validates complete reconstruction, Core Audio playback, pause,
explicit compatibility retry and indexed seek. See [verification](VERIFICATION.md).

This is an independent Swift implementation, not Dolby's implementation, SDK or
certified decoder. The screenshots supplied from a friend's Claude conversation
describe a plausible architecture but do not establish conformance of that code
or this code. No access to that Claude conversation was available. This audit
uses published source documents, read in memory without saving their PDF files.

## Sources examined

1. [ETSI TS 103 420 V1.2.1](https://www.etsi.org/deliver/etsi_ts/103400_103499/103420/01.02.01_60/ts_103420v010201p.pdf),
   clauses 4.3–4.4, 5.2.8, 5.5.12, 5.6.5, 8.1–8.3 and Annex B.
2. [Dolby Atmos Master ADM Profile v1.1, 5 January 2022](https://professionalsupport.dolby.com/s/article/Dolby-Atmos-ADM-Profile-specification?language=en_US),
   the 31-page specification linked and previewed by Dolby's official article;
   sections 2, 5 and 7 were checked directly.

## Reconstruction versus rendering

TS 103 420 clause 4.3 defines channel PCM decoding, QMF analysis, JOC reconstruction,
QMF synthesis, property decoding and delivery of object PCM plus timestamped
metadata. Speaker rendering is a subsequent operation. The native `SpecJOC`
path uses its Swift E-AC-3 decoder rather than FFmpeg, then a 64-band QMF and the
transmitted JOC coefficients. It does not turn rendered speaker channels into
objects. The application has separate existing speaker-playback engines;
the independent monitor branch does not fall back to those or to OpenJOC/Cavern.

JOC reconstruction is not recovery of the original uncompressed master objects.
Synthetic internal tests and consistency checks are not official Dolby
conformance vectors or evidence of identical official decoder output.

## Trim findings and corrections

| Source | Finding | Implementation action |
| --- | --- | --- |
| 5.2.8 / 4.4 | Trim is renderer metadata, separate from object gain. | Keep trim in timestamped extraction; do not replace it with a PCM gain. |
| 5.5.12 / 5.6.5.2–4 | Global custom mode can be overridden to default or disabled per configuration, and disabled per object. | Distinguish all three modes. Accept all-default overrides instead of rejecting every nonempty configuration array. |
| 5.5.12 | Global disabled mode transmits no configuration array. | Remove copying of the previous custom configuration into this mode. An absent trim element still retains the preceding state. |
| Tables 35–37 | Centre codes span +6 to −36 dB; surround and height codes 0–3 are reserved. | Expose decoded values in diagnostics; reject the reserved codes. |
| 5.6.5.9–12 | Balance is sign × (amount code + 1) / 16; negative means towards the front. | Retain signed numerators and report normalized values. |
| Table 32 | Warp 1 multiplies the **OAMD** Y position by 2 before rendering. | Continue rejecting this conversion explicitly; do not double the already converted ADM Y coordinate. |
| Annex B, pp. 72–77 | The informative mapping covers position, size, priority, gain, channel lock, zones and timing. It provides no trim mapping. | Do not invent a custom ADM trim element or silently erase custom/disabled trim. |

Effective custom trim, disabled trim, per-object disabling and position warp
still fail at ADM conversion with a specific timestamp and reason. Parsing and
`positions` extraction no longer fail merely because such metadata exists.
`inspect` reports up to 20 distinct states and the total number of state changes.
The missing-`codecdatae` compatibility option does not admit other unsupported
properties. The original generic error alone cannot identify the file's actual
trim mode, so no claim is made that its particular configuration now succeeds.

### Object-monitor admission correction

Re-reading 5.6.5.4 confirms that `b_disable_trim` disables **trim**, not object
audio. Strict ADM export still refuses to discard this renderer state. The app's
temporary object transport now has a separate admission purpose: it accepts
default/disabled trim, preserves the complete timestamped trim state in a JSON
sidecar, and reports in the UI that layout trim is not applied. Object PCM is
unchanged and never muted because trim is disabled. The subsequent
[reference comparison](JOC-REFERENCE-AUDIT.md) extends object-monitor admission
to parsed custom trim and valid warp as well, preserving the controls in the
sidecar and notifying the user that they are not applied. Strict export still
rejects these controls. No equivalent ADM mapping or Dolby renderer behavior is claimed.

The reported `configuration[1]=disabled; configuration[2]=disabled` is covered
by synthetic admission checks. The user's failing file is unidentified, so its
remaining properties and actual playback are not verified. Reserved warp codes
2/3 now report their raw value and frame sample; both remain rejected.

The later [reserved-warp monitor correction](RESERVED-TRIM-WARP.md) reproduced
code 3 in LOVE DIVE with valid PCM/CRC and element boundaries. Strict parsing
and export still reject it. Only the object-monitor path now preserves that
bounded renderer element uninterpreted and visibly discloses the value, without
changing object PCM or interpreting the reserved code as default warp.

### Audio-quality investigation

TS 102 366 6.9.4 long/short synthesis equations were rechecked. New tests evaluate
long blocks using the defining cosine sum and short blocks using direct complex
DFT sums, including overlap through mixed block transitions. They agree with the
production implementation within 1e-12 for the tested vectors. Eight-tone QMF
analysis/synthesis checks from 100 Hz through 23 kHz show maximum gain error
0.0014 dB and worst reconstruction residual −75.27 dB. The suspected E-AC-3 fast
gain reset matches the explicit defaults in E.1.2.4; it was not changed.

These findings do not establish the cause or correction of the reported muffled
audio. They exclude gross high-frequency attenuation in the tested QMF identity
path and the tested inverse-transform equations only. Complete coefficient,
mantissa and renderer output still lack an independent conformance reference.

The later [JOC reference audit](JOC-REFERENCE-AUDIT.md) identifies a large
configuration-3 reconstruction difference caused by the missing quadrature
surround compensation. Independent sinusoidal tests and a 15.04-second EASY
comparison now verify that correction against the local Python implementation.
The earlier transform identity tests did not exercise this input preparation.

## Dolby Master ADM Profile is a different output contract

The current writer follows selected mappings in TS 103 420 Annex B and produces
a locally defined BS.2076 graph. It does **not** produce a conforming Dolby Master
ADM Profile v1.1 file. Confirmed differences include:

| Profile requirement | Current writer |
| --- | --- |
| 2.1: reject elements/attributes not listed in the profile | Emits `audioPackFormat importance` from ETSI Annex B.2.3, which the profile's Table 2-18 does not allow. Other block elements also need a complete profile audit. |
| Table 2-22: audioObject `start` and `duration` required | Omits these attributes. |
| Table 2-26: audioContent `dialogue` with `mixedContentKind=0` required | Omits this sub-element. |
| Table 2-21: restricted bed configurations and order | Allows an LFE-only bed with a separate pack. |
| Section 5: Dolby metadata `dbmd` chunk | Does not write this chunk. |
| 7.1: `WAVE_FORMAT_PCM` (0x0001) | Writes `WAVE_FORMAT_EXTENSIBLE` (0xFFFE) with a PCM subtype. |
| 7.1 / Table 2-29: 48/96 kHz only | Generic writer also permits other sample rates. |

The Dolby profile contains no public JOC/OAMD custom-trim-to-ADM conversion
algorithm. Its `dbmd` requirement references EBU Tech 3285 Supplement 6; that
reference alone does not establish that JOC trim configurations can be encoded
there. No such mapping is asserted in this implementation.

Other decoder limits, unverified EMDF authentication, the Table 56 codecdatae
discrepancy, and unresolved externally unvalidated QMF/OAMD interpretation choices
remain documented in the engine README. This trim change does not resolve or
reclassify those issues as conforming behavior.

## Verification

Synthetic bitstreams check actual trim decoding, all-default custom overrides,
mode replacement, absent-element reuse, centre/surround/height dB values,
front/back normalized balances, per-object disabling, reserved codes,
transactional rollback and warp rejection. Existing tests check E-AC-3 PCM/CRC,
QMF impulse latency and amplitude, JOC/LFE alignment and BWF/ADM integrity.
These tests establish the tested branches only, not complete Dolby compliance.
