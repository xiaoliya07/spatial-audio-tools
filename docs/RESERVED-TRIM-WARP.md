# Reserved trim warp in object monitoring — 2026-10-14

Reproduced the user's `reserved trim warp code 3 at sample 0` in:
`/Users/lichongxuan/Desktop/MUSIC/Spatial Audio Music/K-POP/IVE/LOVE DIVE - Single/01. LOVE DIVE.m4a`.
The other track in the current playlist, `I AM -Japanese ver.-`, has valid warp
0 with configurations 1/2 disabled and does not reproduce this error.

Three complete LOVE DIVE syncframes were extracted without decoding. Native
PCM/CRC checks pass, the EMDF carriers are anchored to parsed audio-block skip
fields, and OAMD structural boundaries pass. Each trim body starts with `11`:
the body is seven bits `1100000` (stored MSB-first as base64 `wA==`). The raw
value is actually 3, not a demonstrated bit-reader offset bug.

TS 103 420 V1.2.1 clause 5.5.12 places warp first as two bits. Table 32 defines
`00` as no adjustment, `01` as Y multiplied by two, and `1X` as reserved. These
pages were re-read from ETSI in memory, without retaining the PDF. The examined
Python project compares warp to 1 and treats other values as false, silently
making 3 indistinguishable from 0. That interpretation is not adopted.

## Handling

- The default OAMD parser, positions extraction, inspector and strict ADM export
  continue to reject reserved warp 2/3 with their exact value and timestamp.
- Only object-monitor reconstruction selects `monitorPreserveReservedWarp` in
  both its metadata and audio passes. It keeps the entire declared trim body,
  including padding, as MSB-first bytes and its exact bit count. The global trim
  mode is unknown (`nil`), not falsely labelled default. Identical raw bodies
  remain one state change; an absent trim element reuses the preceding state.
- The JSON sidecar retains the opaque data with sample-addressed state changes.
  The report sets `uninterpreted_renderer_trim_present`; the application shows
  `warp_mode=3 为保留值；原始 trim 已保存，对象监听未应用布局修剪与位置变形`.
- PCM reconstruction and object gains/positions do not consume this renderer
  control, so they can proceed. There is no guessed coordinate transformation,
  gain replacement, alternate bit-layout retry or decoder fallback.
- Other syntax failures, reserved global mode in a known-warp element, malformed
  boundaries and unsupported PCM features still fail. Metadata parsing remains
  transactional. A valid later trim replaces the opaque state normally.

This does not implement proprietary meanings for code 3 or claim a complete
Dolby ADM conversion. The temporary monitor BWF is object transport; it does
not represent the uninterpreted renderer controls inside its ADM graph.

## Verification

Synthetic tests cover strict rejection of 2/3, monitor-only preservation of
every original body bit, JSON round trips, repeated/absent-element state reuse,
reset to known trim, and transactional failure for other unsupported syntax.
Existing PCM, QMF, JOC phase/gain, OAMD and BWF tests remain enabled.

The first three real LOVE DIVE frames now produce 4,608 real samples across
15 dynamic objects plus LFE, with the original seven-bit trim body retained and
both renderer trim/warp application flags false. The complete monitor transport
also passes independent RIFF/PCM/XML/CHNA validation: 8,507,904 samples at 48 kHz,
177.248 seconds, 16 tracks and 83,086 ADM blocks.

Artifacts: `build/TrimWarpAudit`, including original strict diagnostics, the
three-frame input, test logs, preserved trim JSON and complete monitor output.
Application integration additionally checks a visible reserved-value notice,
prefix/full sample continuity and PCM readback against this validated transport.

The complete application integration passed with the newly bundled native
engine: visible `warp_mode=3` notice, first synchronized content in 0.72 s,
full replay in 59.50 s, all 8,507,904 stream samples identical to the validated
transport, six seek-time position/identity comparisons, LFE alignment, strict
admission, cancellation and malformed-input checks. These are one local run's
timings, not performance guarantees. The final real three-frame readback
retains one unchanged trim state instead of recording a false change each frame;
strict export still rejects code 3 and leaves no output file.

Rollback baseline: `codex/pre-reserved-trim-monitor-20261014` at `1a96b77`.
