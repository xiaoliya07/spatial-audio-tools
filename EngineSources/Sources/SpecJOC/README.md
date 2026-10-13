# Independent specification implementation

This directory contains a new Swift implementation written from published syntax,
separate from the application's existing decoder engines. It does not invoke or
link OpenJOC, Cavern, Dolby Reference Player, or any installed Dolby application.
It currently inspects bitstreams. It does **not** decode object PCM or export ADM.

## Source references

- [ETSI TS 102 366 V1.4.1](https://www.etsi.org/deliver/etsi_ts/102300_102399/102366/01.04.01_60/ts_102366v010401p.pdf):
  E.1.2.1/E.1.2.2 for E-AC-3 sync and BSI; Annex H for EMDF variable fields,
  payload configuration, bounds and protection-field syntax.
- [ETSI TS 103 420 V1.2.1](https://www.etsi.org/deliver/etsi_ts/103400_103499/103420/01.02.01_60/ts_103420v010201p.pdf):
  6.2.1–6.2.4 for JOC header and per-object side information; 5.5.2 for
  OAMD version/count; 8.2 for JOC/OAMD payload restrictions; 8.3 for `addbsi`;
  Annex C and ISO/IEC 14496-12 for the ordinary BMFF sample-table interface.

The specifications and numerical supplement were read over HTTPS in memory;
no PDF or ZIP is stored in this repository. `StandardTables.swift` contains
only the six normative Huffman trees and 640 QMF window coefficients, generated
by `script/generate_spec_joc_tables.py`. The supplement's SHA-256 and URL are
recorded in that Swift file. No third-party decoder implementation was imported.

## Build and verification

```sh
./script/spec_joc_test.sh
./script/spec_joc_test.sh '/absolute/path/to/02. EASY.m4a'
./build/SpecJOC/specjoc inspect '/absolute/path/to/input.m4a'
```

The fixture-specific test requires the user's EASY recording; the ordinary test
does not require a media file. Outputs and the executable belong in ignored
`build/SpecJOC/`. Production UI is not wired to this incomplete engine.

## Implemented boundaries

- Bounded MSB-first reader, non-byte-aligned payloads and EMDF continuation bias.
- Non-fragmented `ec-3` BMFF track selection, `stsz`, `stsc`, `stco`/`co64`,
  `stts`, `mdat` bounds and non-overlapping sample validation.
- E-AC-3 syncframe lengths, sample rates, block counts, stream types and BSI,
  including `addbsi` extension signaling. Mixing option 4 is explicitly rejected
  until its padding semantics have a dedicated implementation.
- EMDF diagnostic candidate discovery, bounded payload/protection reads,
  JOC/OAMD pairing and independent normative-restriction diagnostics.
- JOC input layout, object count, sequence, quantization, band count,
  sparse/dense mode and temporal-data-point headers.
- JOC coefficient Huffman decoding, differential decoding, dequantization,
  parameter-band mapping and stateful interpolation from clause 6.6.
- Reference QMF analysis/synthesis and complex matrix mixing from clause 7
  and 6.6.6. Silence and matrix arithmetic are tested; this is not yet a
  signal-validated integrated decoder. Phase/clip-gain semantics remain pending.
- OAMD program assignment, bed/ISF/dynamic counts and bounded metadata elements.
  Object-property state, ramps, trim and high-precision updates remain pending.

EMDF syncword discovery is diagnostic: candidates have **not** been anchored to
normative E-AC-3 audio-block skip fields. Frame CRC and implementation-dependent
EMDF authentication are unverified. The CLI therefore always reports
`normative_decode_admitted=false`, `object_pcm_decoded=false` and
`adm_export_available=false`.

## EASY checkpoint

The independent reader observes 5,144 frames, 48 kHz, 7,901,184 coded samples,
complexity index 16, 15 JOC objects and 16 OAMD entities. OAMD program assignment
identifies 15 dynamic objects and an LFE-only bed. All 5,144 JOC coefficient
payloads and OAMD structures parse successfully. Position/audio binding and
actual object PCM reconstruction are still pending.

Captured JOC/OAMD candidates both have `codecdatae=0`, while TS 103 420 V1.2.1
8.2 Table 56 specifies `codecdatae=1`. This mismatch remains explicit in the
report. It does not justify inventing codec data or silently admitting a
compatibility profile. It also does not establish that the recording is corrupt.

## Remaining implementation

1. E-AC-3 audio-block parsing, CRC, exponent/bit allocation, mantissas,
   coupling, spectral processing and PCM synthesis (TS 102 366).
2. Anchored EMDF carrier extraction, dependent-substream assembly and sample timing.
3. JOC/QMF signal reference verification, phase/clip-gain interpretation,
   missing-object policy and complete audio integration.
4. OAMD property/timing state and supported ADM conversion
   (TS 103 420 clause 5/Annex B; ITU-R BS.2076).
5. Real object PCM-to-metadata binding and BWF/RF64 writing with `axml`/`chna`,
   followed by structural, signal and trajectory tests before UI integration.

This implementation is based on Dolby-defined published standards. It is not
Dolby's proprietary implementation, a certified decoder or an original-master
recovery mechanism.
