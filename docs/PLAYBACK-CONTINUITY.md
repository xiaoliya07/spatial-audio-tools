# Playback continuity and input routing — 2026-10-14

Rollback: `codex/pre-playback-continuity-20261014` (`75dd4d1`).

## Changes

- Window-scoped space handling follows the retained playback model, independently of page, focused button or SceneKit responder. Modified keys, text editing, modal windows and sheets keep normal behavior. Repeated key-down events do not toggle repeatedly; detaching the bridge removes the local event monitor.
- The 3D reconstruction engine now defaults to Dolby; missing-codecdata compatibility defaults on. This remains the independent public-spec implementation, not a certified Dolby SDK. Strict ADM export is unchanged.
- Dolby monitor reconstruction is one continuous E-AC-3 / JOC / OAMD pass. PCM/QMF/OAMD state persists across 15 seconds. Validated metadata windows and gain-applied, 24-bit-quantized PCM are committed incrementally. The live encoder and BWF writer share the same gain-ramp/quantization helper; production export still uses whole-file validation and atomic publication.
- Forward and reverse seeks retain the active reconstruction cache. The previous OpenJOC path restarted admission with progressively longer prefixes when seeking beyond 15 seconds.
- OpenJOC now drains available transport records before sleeping, instead of limiting reads to 256 KiB per 25 ms. Overlapping timelines merge linearly; continuous windows update the final overlapping block without rebuilding history.
- Decoder preparation reports a stalled process only while awaiting new decoder input after 30 seconds without PCM, scan or playback-delivery progress, with a 180-second overall preparation bound. Completed caches are excluded from the stall check. Errors permit retry instead of leaving preparation indefinitely at 99%. These bounds do not interrupt deliberately paused ring-buffer backpressure.
- Camera lens translation is calibrated at the reference preset and held fixed during rotation. The orbit pivot no longer moves because of per-frame silhouette recentering. Reference perspective, room proportions and zoom are retained.

## Validation

All commands ran against the actual sources and bundled engines on this Mac. Playback tests use volume zero but consume real Core Audio buffers, not a simulated clock.

- `script/spec_joc_test.sh`: parser, OAMD state, reserved trim, QMF, clip gain, BWF and PCM tests passed.
- `script/spec_monitor_test.sh`: EASY, 7,901,184 samples byte-identical to the independently validated reference; six metadata seek positions and LFE verified; cancellation and malformed-file checks passed. First synchronized content 0.06 seconds, complete reconstruction 45.62 seconds in this run.
- LOVE DIVE reserved-warp regression: all 8,507,904 samples identical to the validated reference; reserved controls remain opaque/disclosed, rather than being silently reinterpreted.
- `script/playback_continuity_test.sh`: real playback crossed 15–19 seconds with no clock starvation interval of 0.8 seconds. Immediate 40-second seek passed for Dolby (10.33 s), Cavern (5.48 s), OpenJOC (5.18 s). Reverse cache seeks passed. OpenJOC → Cavern → OpenJOC during early seek recovered in 4.82 seconds. Timings include concurrent regression work and vary with input/hardware; undecoded forward seeks still need reconstruction/preroll.
- `script/spec_playback_test.sh build/JOCQualityAudit/EASY-corrected.wav`: ADM readiness, synchronized pause/seek, actual output clock, object M/S and playlist clearing passed.
- `script/playback_keyboard_test.sh`: native window, focused button, repeat suppression, modified keys, text input and event-monitor removal passed.
- `script/monitor_lifecycle_test.sh`: six disclosure/page visibility cycles preserve the native scene; paused seek animates existing nodes; the projected orbit pivot remains stationary at 25 viewpoints each in Logic and Dolby styles.
- Xcode build passed. The built application window showed default Dolby with compatibility on.

Logs: `build/PlaybackContinuity/`. App: `build/Spatial Audio Tools.app`.

## Follow-up: false playback timeout

User report: playback stops mid-song, objects clear, and pressing Play is required again. The previous stall check tracked only decoder counters. Once the entire file was cached, those counters correctly stopped advancing, but the feeder continued running as it delivered cached audio to Core Audio. After 30 seconds it incorrectly stopped playback and cancelled caches.

The fix counts delivery cursor progress and only applies the inactivity timeout when waiting for more decoder data. It excludes finished caches and intentionally paused ring-buffer backpressure. Genuine decoder failures retain their error handling; no silent fallback or automatic restart loop is added.

Regression `script/playback_watchdog_test.sh` consumes real Core Audio samples at zero device volume, then pauses for 32 seconds and resumes. Running the same test with the pre-fix PlaybackModel stopped at 30.5067 seconds with “解码未继续推进，请重试或切换引擎。” Logs are in `build/PlaybackWatchdog/`.

After the fix, the independently reconstructed EASY ADM played continuously through 36 seconds, survived a 32-second pause, then resumed from cache. The reported HOT SAUCE E-AC-3 JOC source with Dolby + compatibility on played continuously through 90 seconds, survived another 32-second pause, and resumed without another Play/redecode cycle. Native space-key regression and Xcode build/launch passed. Rollback: `codex/pre-playback-watchdog-20261014`.

## Direct ADM BWF performance (2026-10-14)

`NaturesFuryADM.wav` (118 channels, 48 kHz, 24-bit, approximately 1.7 GB) exposed
long main-thread waits: the display-link's `ADMObjectAudio.peaks` was blocked by
PCM sidecar writes and full per-sample peak scans under the same lock. This is a
direct ADM input issue, independent of compressed E-AC-3/JOC reconstruction.

- Serialize appenders with a separate writer lock. Disk writes and vector peak
  scans run outside the snapshot lock; publish only completed writes, their
  sample count and matching 20 ms peak windows in a short critical section.
- Use Accelerate strided absolute maxima for all ADM channels and preserve the
  finite-sample fallback. Preserve replay skips and partial-window boundaries.
- Copy PCM into the fixed ring in at most two contiguous spans, preserving wrap.
- Use Release for regular build/run; `--debug` keeps Debug and
  `SPATIAL_CONFIGURATION` remains an explicit override.

Verification: `script/adm_bwf_test.sh` checks exact PCM normalization and CHNA
remapping for 16/24/32-bit integer and 32-bit float inputs. The unoptimized
`script/adm_audio_performance_test.sh` checks exact PCM bytes, window peaks,
LFE, replay skips, ring wrap and concurrent 118-channel snapshots. Against the
previous audio accumulator the latency test failed at 540.934 ms; after the
change the maximum snapshot latency was 0.006 ms in the same synthetic test.

Actual-file evidence is in `build/ADMPerformance/`: `before.sample.txt` shows
main-thread lock waits in the monitor's peaks lookup; `after.sample.txt` has no
such waits. `playback.log` verifies actual Core Audio playback for 36 seconds,
a 32-second pause and automatic continuation. `clock-test.log` additionally
checks sample-clock lag, forward/reverse seeks and shared pause/resume timing.

## Indexed compressed playback and seeks (2026-10-14)

Rollback: `codex/pre-joc-seek-performance-20261014` (`8a1d989`).

The reported `eras tour 2023.eac3` has 394,510 frames and a duration of
12,624.32 seconds. Raw indexing previously copied the entire remaining file
for every frame, making its cost quadratic. Read the four-byte length field
first and copy only the current syncframe. Store actual sample offsets as well
as byte offsets, so the speaker range pipe also handles shorter syncframes.

Dolby object seeks now locate an OAMD anchor near the requested time, with
explicit trim and no inherited divergence. Absolute block-zero properties are
transmitted every frame; extended divergence and trim are the state that can
cross a frame boundary. Inherited anchors cause a backward search instead of
an invented default. At least 64 metadata frames settle interrupted ramps;
four decoded syncframes warm IMDCT, QMF and JOC before the requested sample.
Retained timeline windows include their actual evaluated starting state.
Audio caches carry an explicit absolute sample origin, and readers subtract
that origin for both waveform reads and meter-window lookup.

The DRP speaker decoder receives indexed original compressed frames through
stdin, without copying a large tail file or re-encoding. Fix shared stderr
descriptor ownership when launching the range producer and decoder. Original
whole-file playback/export remains available. Production independent Dolby
PCM still uses stochastic quantizer dither; no other object engine substitutes
for Dolby. Cavern/OpenJOC retain their own reconstruction and admission paths.

Also vectorize the unchanged normative QMF matrices with Accelerate, prepare
band/exponent/CRC tables once, copy bounded bit payloads in bulk, search only
normative EMDF skip ranges, and sample gain ramps monotonically while packing
preallocated PCM. Strict export checks and public-spec limitations remain.

App sessions request only 20 seconds of decode lookahead. Paused playback
stops advancing this demand; subprocess pipes apply backpressure. Speculative
next-track preparation has the same limit. Standalone full-file validation
still runs to EOF. Interrupted test processes can leave scratch caches; this
turn removed only its identified abandoned 20 GB playback PCM cache.

Validated in `build/JOCSeekPerformance/`:

- `spec-final.log`: syntax/CRC, OAMD trims and divergence dependencies, ramps,
  analytic IMDCT/QMF, quadrature, gain and BWF tests passed.
- `quality-final.log`: all 7,901,184 EASY samples byte-identical to the existing
  independently validated ADM reference; six metadata positions and LFE peaks
  agree. Full reconstruction took 18.06 seconds, compared with the earlier
  45.62-second run. These are observed runs, not a controlled benchmark ratio.
- `long-playback-final.log`: actual zero-volume Core Audio playback crossed
  15–20 seconds with maximum clock lag 56.4 ms; first startup 4.09 seconds.
  Paused cache growth was zero. Immediate seeks to 1,800 / 7,200 / 1,805 / 0
  seconds took 0.26 / 0.28 / 0.25 / 0.22 seconds, each followed by three seconds
  of continuous actual sample consumption and nonempty object positions.
- `short-playback-final.log`: Dolby startup 0.16 seconds; early 40-second seek
  Dolby 0.11, Cavern 1.98, OpenJOC 5.01 seconds. OpenJOC → Cavern → OpenJOC
  during preparation recovered in 4.72 seconds. Other engines still use their
  own full-programme preparation; the fast long-file indexed object path is
  implemented for the independent Dolby engine.
- `seek-accuracy-final.log`: random seeks at 10 / 40 / 80 / 160 seconds match
  reference object identities/positions and nondithered LFE. Stochastic object
  PCM differs from the sequential reference by -33.94 to -49.55 dB residual
  because a new seek starts a new valid dither realization.
- `seek-dsp-final.log`: independently isolate that difference by disabling
  dither only in the DSP test. The coded E-AC-3/JOC signal has exactly zero
  full/seek error after preroll. Production DRP speaker PCM is also exactly
  identical at the tested seek. Neither phase, delay nor gain was relaxed to
  pass the comparison. This is not an official Dolby conformance test.
- `adm-audio-final.log`: concurrent direct-ADM snapshots, exact PCM and peak
  windows, ring-wrap/replay checks passed after adding sample origins.
- Release Xcode build passed. App remains `build/Spatial Audio Tools.app`.

In version 1.5.5, object-list XY points remain visible and follow current parsed
coordinates even when silent. They do not depend on audio level, M/S controls,
or large 3D objects' existing level-driven fade.
