# AC-4 IMS / L3 / L4 implementation notes

This note separates the AC-4 bitstream contract from the APIs exposed by the
Dolby Reference Player runtime currently bundled with this app. The standards
describe how to build a decoder; they do not provide Dolby's proprietary core
decoder source or make its internal A-JOC object buses public.

## Official references

- Dolby, *AC-4 Online Delivery Specification*, v1.6, 1 June 2026, section 6.3
  (codec strings / `mdcompat`):
  <https://professionalsupport.dolby.com/s/article/Dolby-AC-4-Streams-Within-the-ISO-Base-Media-File-Format>
- Dolby, *AC-4 DASH for Broadcast Specification*:
  <https://media.developer.dolby.com/AC4/AC4_DASH_for_BROADCAST_SPEC.pdf>
- ETSI TS 103 190-2 V1.3.1 (2025-07), especially clause 4.7 (decoding
  modes), clause 5.7 (A-JOC algorithm), clause 6.2.5.3 (`ajoc_data()` syntax),
  clauses 6.3.2.8 and 6.3.6.3-6.3.6.5, clause 6.3.9 and Annex E:
  <https://www.etsi.org/deliver/etsi_ts/103100_103199/10319002/01.03.01_60/ts_10319002v010301p.pdf>
- ETSI TS 103 190-1, AC-4 core transforms and QMF tools:
  <https://www.etsi.org/deliver/etsi_ts/103100_103199/10319001/01.04.01_60/ts_10319001v010401p.pdf>

## Profile signaling is not the decoder output layout

Dolby's codec string is `ac-4.<bitstream_version>.<presentation_version>.<mdcompat>`.
`presentation_version=2` signals immersive stereo. `mdcompat` is the
compatibility level: 00 includes immersive stereo, 01 is multichannel, 02
supports up to 15.1 objects, 03 up to 17.1 objects, and 04 up to 20.1 objects.
The 15.1 and 17.1 figures are content/profile capacities, not a promise that a
particular decoder exposes that many independent PCM outputs. L3/L4 are commonly
identified from `mdcompat=03/04`; they must not be inferred from the
`presentation_version` field.

## Required object-decoding path

1. Demultiplex the selected presentation and preserve its `ac4_dsi` from the
   ISO BMFF `dac4` sample-entry box. ETSI Annex E says the DSI summarizes the
   referenced samples and is used for presentation selection. Flattening an MP4
   into raw AC-4 packets can therefore lose information needed by the decoder.
2. Parse the AC-4 TOC, presentation/substream configuration, bed/object
   assignment, A-JOC signal counts, and OAMD substream/timing signals. The A-JOC
   input count (`num_dmx_signals`) and reconstructed count
   (`num_umx_signals`) are distinct values.
3. Decode the coded AC-4 signals and transform them to the QMF domain using the
   core decoder tools in TS 103 190-1/2.
4. Decode A-JOC Huffman side information; apply differential decoding,
   dequantization, time interpolation and parameter-band-to-QMF mapping. Run the
   specified decorrelators and compute each reconstructed object from the dry
   matrix times coded inputs plus the wet matrix times decorrelator outputs
   (TS 103 190-2 clause 5.7). QMF synthesis then yields one PCM stream per
   reconstructed signal. Clause 4.7 describes decoding modes; it is not a
   substitute for implementing the A-JOC syntax and reconstruction tools.
5. Parse and time-align OAMD with the reconstructed signals, retaining object
   identity, position, size and timing. Only this paired object-PCM/OAMD output
   can feed object monitoring or strict ADM export. A speaker render cannot be
   inverted into the authored objects.

IMS uses the channel-based presentation path (which may be stereo or
multichannel, according to the presentation's channel configuration); it should
not be forced through A-JOC or expanded into synthetic objects. L3/L4 A-JOC
object output requires the complete A-JOC and OAMD path.

## Playback and export

IMS uses the SpecAC4 backend for stereo playback and WAV export. Channel-based presentations use the same backend for PCM. Supported A-JOC presentations use SpecAC4 to reconstruct ADM BWF and play object audio. See the [SpecAC4 build and usage guide](../EngineSources/Sources/SpecAC4/README.md).
