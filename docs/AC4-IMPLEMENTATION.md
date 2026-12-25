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

## A-JOC decoder and playback route

L3/L4 use a separate A-JOC path and do not go through the Dolby Reference
Player. A small `macinac4` executable is built from the pinned MIT-licensed
[MacinDecode-AC4-Core](https://github.com/SakuzyPeng/MacinDecode-AC4-Core)
submodule. The upstream Rust source remains in that submodule; this application
does not copy its decoder implementation. It is invoked as a process to inspect
the presentation and export a full A-JOC ADM BWF containing per-object PCM,
OAMD positions/timing, compatibility bed and LFE. The existing bounded
`ADMBWFInput` reader validates that file and streams float PCM into the app's
object playback ring; the renderer uses the OAMD timeline to pan and control
each decoded object. This process boundary keeps the AC-4 parser, reconstruction
and metadata source independently updatable and carries its MIT license in the
app bundle.

For playback from the beginning, the app decodes and publishes an initial
0.2-second A-JOC window, then continues in 0.5-second windows while playback
proceeds. Windows overlap at MP4 random-access points; duplicate PCM is
discarded and OAMD blocks are merged onto the source timeline. If a sync sample
marked by the container cannot initialize A-JOC state by itself, the app retries
from an earlier sync point and decodes enough extra audio to cover the overlap.
This also supports startup before the player has learned the file duration.
On the supplied files, measured click-to-first-output was 0.074 seconds for L3
and 0.083 seconds for L4; 20-second continuous-playback and 60-second random
seek checks passed for both. IMS retains Dolby Reference Player's channel
decoder and measured 0.543 seconds to first output on the same test run.

The presentation's `minimal_compatibility_level` determines the route. Values
3 and 4 select A-JOC L3 and L4. The selected profile does not dictate the PCM
track count: the decoder reports the actual scene tracks and object positions.
`script/build_ac4_decoder.sh` rebuilds the pinned CLI with `audio-decode`; it
needs locally prepared ETSI tables and deliberately does not redistribute the
standards tables. Xcode stages the CLI and its license into app resources.

IMS is decoded through the Dolby Reference Player AC-4 decoder, with an explicit
2.0 output configuration. For the supplied sample, Reference Player identifies
the selected presentation as “Immersive stereo Dolby Atmos” with channel layout
`L, R (IMS-Atmos)`, and emits 48 kHz stereo PCM for the full 106.667-second
program. The TOC's `ch_mode = 6` describes coded channel syntax; it is not the
PCM output layout of this IMS presentation. The app's `stream-ims-pcm` adapter
uses the installed Reference Player CLI and converts its RF64 PCM output to the
player's normalized Float32 stream. Set `DOLBY_REFERENCE_PLAYER` if the `drp`
executable is installed outside the standard `/Applications/Dolby` location.
L3/L4 continue to use the independent A-JOC path. The supplied samples report
`mdcompat=0` for IMS, `mdcompat=3` for L3, and `mdcompat=4` for L4.

## Validation

`script/ac4_ajoc_decode_test.sh` checks the exported PCM/metadata for these real
inputs. `script/ac4_ajoc_session_test.sh` then executes the exact bundled decoder
through `ADMVisualizationSession` and the app's `ADMBWFInput` reader:

- `AC-4 IMS.mp4`: inspected and decoded by Dolby Reference Player as 2.0
  `L, R (IMS-Atmos)` PCM; no A-JOC decode is attempted.
- `AC4L3.mp4`: A-JOC L3 (`mdcompat=3`), 25 PCM channels, 15 moving objects and
  9 bed tracks across a 108.67-second timeline.
- `AC4L4.mp4`: A-JOC L4 (`mdcompat=4`), 30 PCM channels, 20 moving objects and
  9 bed tracks across the same 108.67-second timeline.

This verifies decoded object PCM and metadata, rather than treating a speaker
render or a header-only file as success. The player outputs the decoded object
feeds as a stereo monitor mix; it does not connect an Atmos renderer or feed
the AC-4 result into DRP.

ADM export reports reserved OAMD `warp_mode` values (`2`/`3`) as explicit
mapping warnings. ETSI TS 103 190-2 §6.3.9.10.2 defines only `0` and `1`; the
export therefore preserves the decoded object positions and does not guess a
transform for a reserved value. The CLI report includes the warning detail and
the Atmos queue displays it at warning level.

The Atmos queue also identifies each presentation in its row as `AC-4 IMS`,
`AC-4 L3`, or `AC-4 L4`. L3/L4 ADM export uses the independent AC-4 A-JOC engine;
the queue requires ADM BWF as the sole output pass. The settings panel explains
that route when AC-4 is queued, and IMS remains visible with its channel-based
route explicitly marked unsupported. Raw `.ac4` inputs are also admitted to the
playback playlist.

`script/atmos_queue_test.sh <E-AC-3 JOC sample> [IMS] [L3] [L4]` checks those
queue labels and settings, then performs a real L3 ADM BWF export. The dedicated
playback test `script/ac4_playback_test.sh [IMS] [L3] [L4]` checks raw IMS
playlist import, L3/L4 object playback, retained full-duration seeking, and a
60-second random seek.

## 分段播放的 OAMD 时间线修复

MP4 分段解码仍向解码器传入原始 presentation 时间，以保持 A-JOC 状态与
完整解码一致。输出窗口时，PCM 和 OAMD 必须同时以所选随机访问点为零点；
`collect_mp4_full_window` 在裁剪元数据前减去该 presentation origin。
否则后续窗口的绝对时间事件会被本地窗口范围过滤，ADM 只剩默认中心位置，
实时播放和跳转后的 object 自动化随之丢失。

`ac4_ajoc_session_test.sh` 检查跨窗口播放及 60/75 秒跳转后的对象空间分布和运动。
`ac4_ajoc_decode_test.sh` 检查完整导出的精确 PCM 声道数（L3 为 25、L4 为 30）、
object 数（15/20）、9 个非 LFE bed 轨道，以及各 object 自动化块从零到 PCM
结束时间连续、无重叠，且后半段仍有运动。PCM 声道总数还包含一个独立 LFE。
这些检查验证自动化完整性；保留值 `warp_mode=3` 和 trim 的映射限制仍会报告。
