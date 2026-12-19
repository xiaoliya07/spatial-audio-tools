# Independent public-spec implementation

For 48 kHz Blu-ray JOC with a legacy AC-3 core and a dependent
5.1.2 extension (channel map 0xa010), SpecJOC accepts 4624-byte EB3 packets
or the corresponding raw paired frames. It uses the bundled FFmpeg binary
at `../OpenJOC/ffmpeg` for conventional eight-channel PCM only. SpecJOC
checks both frame CRCs, joins skip fragments within each dependent frame,
reconstructs objects and writes ADM plus the compatibility control file.
The PCM stage temporarily uses 32 bytes per sample frame on disk.

This Swift engine implements a conventional E-AC-3 PCM decoder, stateful OAMD
property decoding, JOC QMF reconstruction and a streaming 24-bit ADM BWF writer.
It does not invoke or link OpenJOC, Cavern, Dolby Reference Player, system audio
codec services, or installed Dolby applications. This is a public-spec research
implementation, not Dolby's proprietary or certified decoder. It is separate
from the application's existing speaker-playback engines. The 3D monitor exposes
it as `Dolby`, with explicit public-spec/experimental attribution. This label
does not mean an official Dolby SDK, proprietary implementation or certification.

## Build and use

```sh
./script/spec_joc_test.sh
./script/spec_joc_test.sh '/absolute/path/to/02. EASY.m4a'
./build/SpecJOC/specjoc inspect '/absolute/path/to/input.m4a'
./build/SpecJOC/specjoc decode-pcm '/absolute/path/to/input.m4a' '/new/channels.wav'
./build/SpecJOC/specjoc positions '/absolute/path/to/input.m4a' '/new/output.json'
./build/SpecJOC/specjoc reconstruct '/absolute/path/to/input.m4a' '/new/output.wav'
```

`decode-pcm` writes conventional E-AC-3 channels as float32 WAVE/RF64, with
explicit channel order in the side report; it does not claim to contain objects.
Existing output files are never overwritten. Failed/incomplete BWF writes leave
no destination file. `positions` exports actual sample-addressed metadata, not
an audio file. `reconstruct` writes audio and `output.wav.report.json`.

EASY carries `codecdatae=0` for JOC/OAMD, while TS 103 420 V1.2.1 Table 56
specifies 1. Default reconstruction explicitly refuses that configuration.
The following research option admits only this specific discrepancy, retains it
in the output report and does not assert normative admission:

```sh
./build/SpecJOC/specjoc reconstruct '/absolute/path/to/02. EASY.m4a' \
  '/new/EASY-independent.wav' --research-allow-missing-codecdata
python3 script/validate_spec_adm.py '/new/EASY-independent.wav'
```

The validator needs NumPy. It independently reads RIFF/RF64, sample count, chunk
sizes/padding, ADM XML references, CHNA mappings, continuous block timing and
per-track nonzero audio/peak/RMS statistics. It does not use any decoder app.

## Application monitor integration

Select `Dolby` under the 3D object monitor's rendering engine. Strict admission
is the default. For EASY, explicitly enable `兼容模式` to allow only the missing
`codecdatae` discrepancy described above; unsupported codec features still fail
without invoking Cavern or OpenJOC. The speaker PCM rendering engine remains a
separate selection, as with the other monitor engines.

A strict rejection caused only by missing `codecdatae` shows a concise Chinese
message and `开启兼容模式并重试`. Explicitly enabling compatibility retries the
stopped source at its existing position/pause state; enabling it without this
rejection does not start playback. Other configuration errors do not offer this
compatibility retry. `script/spec_monitor_test.sh <input> <reference> --admission-only`
checks strict admission and classification without repeating the full replay.

Xcode's Stage Audio Engines phase compiles all independent Swift sources with
`script/build_spec_joc.sh` and bundles `Resources/SpecJOC/specjoc`. No prebuilt
copy in `build/` or installed decoder app is required for this monitor engine.

The internal `monitor <input> <work-directory> <priority-seconds>` command writes
priority/full ADM BWFs, diagnostic reports and length-prefixed XML/PCM streams.
It prepares the first 15 seconds before the full replay. Stream PCM is taken
after OAMD gain and 24-bit quantization, reordered to dynamic objects then LFE.
The short pass decodes extra context and excludes its zero-input QMF flush;
otherwise its final 577 samples would differ from the true song continuation.
The full replay replaces duplicate metadata and skips already published PCM.
The app starts playback only when both selected speaker PCM and admitted ADM
object PCM cover the same consumed-sample clock. M/S and levels use the existing
real object PCM path. Seeking beyond the priority range waits for that range in
the full decode; it does not change engines or invent positions.

`script/spec_monitor_test.sh` uses only the new bundled executable and compares
the entire monitor PCM stream and six timeline positions against the previously
independently validated EASY BWF. Its default reference is
`build/JOCQualityAudit/EASY-corrected.wav`; a second argument overrides it. Old
references from before the quadrature-surround correction are not interchangeable.

## Implemented

- Bounded MSB reader, variable-length fields and ordinary non-fragmented BMFF
  `ec-3` sample tables; raw syncframe input is also supported.
- E-AC-3 CRC, BSI, frame and block strategy parsing, exponent reuse/expansion,
  integer masking/bit allocation including delta segments, shared grouped
  mantissas, independent dither, standard coupling/phase flags and rematrixing.
- Long/short IMDCT synthesis using a radix-2 unnormalised inverse FFT, the
  published window and per-channel overlap history. PCM is raw full-dynamic-range
  essence; playback dialnorm/DRC is not applied to reconstruction.
- EMDF carriers are extracted from bit ranges actually parsed as audio-block
  skip fields. Diagnostic syncword scans remain separately available in `inspect`.
- JOC Huffman/differential/dequantized coefficients, temporal interpolation,
  complex QMF analysis/matrix/synthesis and LFE bypass.
- OAMD identity ordering (bed, ISF, dynamic), sample timestamps, full/differential/
  reused/default/mixed properties, copied gains, precision/divergence and trim
  fields. Parsing is transactional; seeking requires reset and preroll.
- Trim configuration default/custom/disabled modes remain distinct. The global
  custom mode is admitted for ADM only when all configurations override it to
  default, without warp or per-object disabling. Reserved surround/height codes
  fail explicitly. Signed balance numerators decode to values divided by 16.
  `positions` retains all changed trim states with sample timestamps, even when
  ADM conversion cannot represent them. `inspect` shows the first 20 states,
  their decoded configuration descriptions and conversion admission reasons.
- The app's object-monitor transport admits all valid trim modes as
  **untrimmed object essence**. It keeps all timestamped trim changes in
  `*.wav.trim.json` beside the temporary transport and displays a notice when
  custom/disabled trim or warp is present. Disabled trim does not mute object PCM.
  Custom trim and warp are renderer controls, not a prerequisite for rebuilding
  object essence. The transport uses unwarped positions and keeps these controls
  in its sidecar; strict `reconstruct` export remains unchanged. The
  temporary ADM transport does not encode renderer trim and is not a lossless
  substitute for a strict export.
- Reserved warp codes 2/3 remain unsupported in strict parsing/export. For the
  object-monitor purpose only, the bounded trim body is preserved uninterpreted
  (base64 bytes + exact bit count + diagnostic), with no assumed global trim
  mode and no position adjustment. The UI discloses the reserved value. Object
  PCM, gains and raw positions can continue because they do not consume this
  renderer control. Other malformed/unsupported syntax still fails. See the
  [reserved-warp audit](../../../docs/RESERVED-TRIM-WARP.md).
- Sample-addressed ramps interpolate from the preceding ramp's evaluated value,
  including when ramps overlap. Random lookup uses binary search.
- Local ADM graph with room Cartesian positions, size, channel lock, zone
  exclusions, speaker-anchored beds, generated track names and pack importance.
  Object gain is applied once to PCM, not also duplicated in XML.
- Streaming interleaved 24-bit integer PCM ADM BWF with the 16-byte
  `WAVE_FORMAT_PCM` `fmt ` payload, `bext`, `data`, `axml`, `chna`, and the
  public six-byte DBMD envelope. Dolby-reserved authoring/provenance segments
  are not synthesized. Bed audio is one complete 5.1 DirectSpeakers object;
  dynamic object IDs use the Dolby-reserved `AO_100B` range, with explicit
  PCM stream/track/pack references and object start/duration. Position blocks
  use the profile's first-event `0` / subsequent-event `250` interpolation
  values. RF64 `ds64` is used for large output. QMF's 577-sample delay is
  flushed/removed and LFE uses the same delay. PCM and metadata share one timeline.

## EASY verification

The independent implementation decodes all 5,144 E-AC-3 frames, checks every CRC,
anchors every JOC/OAMD carrier to a parsed skip field, and decodes all 82,304 OAMD
entity updates. The coded duration is 7,901,184 samples / 48 kHz = 164.608 s
(container duration is 164.5805625 s; container edit-list trimming is not applied).

File export produces 15 dynamic objects plus one complete 5.1 bed,
21 PCM tracks, 24-bit / 48 kHz. The original LFE signal is retained; the five
missing bed speakers have physical, silent PCM tracks. Bed tracks share one
DirectSpeakers pack and audioObject. No speaker rendering is substituted for
the reconstructed objects. Object-monitor transport retains its original 16-track order. Names such as
`Object 01` are generated identities, not recovered original authoring names.
The file export has 77,166 ADM blocks and structurally passes the independent reader.
Synthetic tests cover complete nonzero E-AC-3 input, CRC corruption, mantissa
packing, inverse FFT versus its defining DFT, QMF impulse identity/latency, LFE
alignment, OAMD differential/default/reuse/precision and interrupted ramps,
RIFF/RF64 PCM bytes, XML/CHNA references and incomplete-write cleanup.
Additional tests compare long/short IMDCT and mixed block overlap with direct
equations. QMF identity on eight tones from 100 Hz to 23 kHz has maximum gain
error below 0.002 dB and reconstruction residual below −74 dB. These narrow
transform checks do not validate the complete JOC output's perceived quality.

These tests are not an external Dolby golden-vector comparison and do not
establish Dolby Atmos ADM profile compliance or recovery of the original master.

Configuration 3 now compensates the quadrature-shifted Ls/Rs with a complex
QMF rotation before the real JOC matrix. Configuration 0 is unchanged. Analytic
1/8/20 kHz signals verify the rotation sign and coherent summation; non-unity
clip gain is applied to objects, including the final synthesis tail, while LFE
remains bypassed. All 256 gain codes follow clause 6.3.3.2's [1, 8.75] range.
An independent Python QMF/JOC/OAMD comparison of EASY's first 15.04 seconds
agrees within one 24-bit PCM quantization step using shared conventional PCM.
See [the comparison audit](../../../Docs/JOC-REFERENCE-AUDIT.md) for scope,
measurements and differences that were intentionally not adopted.

## Explicit limits

- E-AC-3 AHT, enhanced coupling, spectral extension, transient pre-noise,
  half-rate allocation and other dependent/multiple substream layouts are unsupported.
  Their signalled flags fail explicitly; no substitute decoder is used.
- JOC admits five-channel configurations 0/3 and seven-channel configurations
  2/4 with Tfl/Tfr. Configuration 1 (Lb/Rb) remains unsupported. Absent JOC coefficients are allowed
  only for inactive OAMD entities. Splices beyond the coefficient reset need further
  filter-history validation. Quadrature compensation is performed in QMF, without
  a separate time-domain Hilbert filter; official phase conformance vectors are
  still outstanding, especially at filter-bank band edges and low frequencies.
- ADM writing rejects ISF, screen coordinates, non-unit/infinite distance,
  nonzero divergence, effective non-default trims and time-varying active pack
  importance. These properties remain in metadata extraction, not silently lost
  in export. Trim diagnostics identify the sample, configuration, dB/balance
  values and overrides; missing-codecdata compatibility never bypasses them.
- EMDF implementation-dependent authentication is unverified. Configuration
  discrepancies stay explicit; `inspect` never equates parsing with conformity.
- External conformance vectors and full Dolby ADM-profile checks remain
  outstanding. App integration is experimental, with the limits above.

## Specification conflicts recorded

- OAMD Table 31 explicitly places position in mask bit 3, zones in bit 2, size
  in bit 1, screen in bit 0. Clause 5.5.11 pseudocode labels indices in reverse.
  The implementation uses Table 31 and never heuristically retries another order.
- QMF synthesis clause 7.3 matrix N specifies `(j-2*n+.5)`. Pseudocode 14 instead
  prints `(2*j-2*n-1)`. That pseudocode gives two large impulse peaks; the matrix
  equation reconstructs a unit impulse (577-sample delay, residual <0.0002).
  This implementation uses the matrix equation and records the choice.
- Sparse JOC indices follow the literal clause 6.6.2 expression referring to the
  preceding coded index. No different decoder's index policy is imported.

## Sources

- [ETSI TS 102 366 V1.4.1](https://www.etsi.org/deliver/etsi_ts/102300_102399/102366/01.04.01_60/ts_102366v010401p.pdf):
  E.1.2, clause 6 and Annex H.
- [ETSI TS 103 420 V1.2.1](https://www.etsi.org/deliver/etsi_ts/103400_103499/103420/01.02.01_60/ts_103420v010201p.pdf):
  clauses 5–8, Annex B ADM conversion and Annex C BMFF.
- ITU-R BS.2076 ADM graph and BWF `axml`/`chna` representation.
- [Dolby Atmos Master ADM Profile v1.1](https://professionalsupport.dolby.com/s/article/Dolby-Atmos-ADM-Profile-specification?language=en_US):
  independently audited; the current writer does **not** conform to this profile.
  See [the source audit](../../../Docs/DOLBY-SPEC-AUDIT.md) for exact differences
  and the limits of public trim conversion guidance.

PDF/ZIP documents are fetched and read in memory, not retained. Only published
numerical tables are generated into Swift by `script/generate_spec_joc_tables.py`
and `script/generate_spec_eac3_tables.py`; source URLs and SHA-256 hashes are
recorded in the generated files. No third-party decoder implementation is imported.

### TrueHD Atmos object positions

`eac3dec_helper --truehd-atmos --truehd-object-pcm objects.pcm --truehd-object-metadata objects.txt input.thd rendered.wav 7.1.4`
exports the decoder's 16 interleaved S32LE slots and metadata records alongside
the speaker render. Each metadata record contains a PCM frame index, payload
type and hex payload.

`specjoc truehd-positions objects.txt > positions.ndjson` decodes type-4 records
to one JSON object per line. Each line carries the metadata frame index, entity
identities, per-entity position updates with sample indices and ramp lengths,
and trim data where available. Indices are relative to the start of the
captured PCM. The identities describe the metadata's entity order. The raw
PCM slots are exposed in the decoder's own order.
The object capture preserves presentation output order. A 12-entity TrueHD
Atmos sample was checked against an independent decoder, with matching signal
order in slots 0–11 and silent padding in slots 12–15. The player projects
metadata entities in that order and leaves padding slots without position dots.

### TrueHD channel-based immersive PCM

`eac3dec_helper --truehd-cbi input.thd output.pcm native` exports the
channel-based Presentation 3 directly through the bundled Dolby core. Use
`-` as the output path to stream the same bytes to stdout. The stream
starts with the sample rate and slot count as two little-endian unsigned
32-bit integers, followed by interleaved PCM. S32LE is the default. Pass
`--format F32LE` for Float32 output. Select `2.0`, `3.1`, `5.1` or `7.1`
to request the core's conventional speaker configurations. The decoder
reports its speaker mask and output slot identifiers on stderr.
Pass `--truehd-cbi-layout layout.json` to save the PCM format, decoded speaker
mask and ordered slot labels alongside a native or conventional CBI export.

Use `--truehd-cbi-wav --truehd-cbi-layout layout.json input.thd output.wav native`
to save the 16 native slots as WAVE_FORMAT_EXTENSIBLE. The WAV channel mask
is unspecified because the native Dolby labels cannot all be represented by
the WAV mask. The JSON records the original channel identities in PCM order.

For playback and speaker WAV export, CBI supports the conventional layouts
listed above. Use native export to preserve immersive slots. CBI height
mapping to named speaker layouts still needs validation with active height
channels. If a stream changes from CBI to a different presentation at a
major sync, the helper reports an error and removes the incomplete WAV.
