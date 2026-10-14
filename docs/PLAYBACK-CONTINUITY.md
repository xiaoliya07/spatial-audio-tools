# Playback continuity and input routing — 2026-10-14

Rollback: `codex/pre-playback-continuity-20261014` (`75dd4d1`).

## Changes

- Window-scoped space handling follows the retained playback model, independently of page, focused button or SceneKit responder. Modified keys, text editing, modal windows and sheets keep normal behavior. Repeated key-down events do not toggle repeatedly; detaching the bridge removes the local event monitor.
- The 3D reconstruction engine now defaults to Dolby; missing-codecdata compatibility defaults on. This remains the independent public-spec implementation, not a certified Dolby SDK. Strict ADM export is unchanged.
- Dolby monitor reconstruction is one continuous E-AC-3 / JOC / OAMD pass. PCM/QMF/OAMD state persists across 15 seconds. Validated metadata windows and gain-applied, 24-bit-quantized PCM are committed incrementally. The live encoder and BWF writer share the same gain-ramp/quantization helper; production export still uses whole-file validation and atomic publication.
- Forward and reverse seeks retain the active reconstruction cache. The previous OpenJOC path restarted admission with progressively longer prefixes when seeking beyond 15 seconds.
- OpenJOC now drains available transport records before sleeping, instead of limiting reads to 256 KiB per 25 ms. Overlapping timelines merge linearly; continuous windows update the final overlapping block without rebuilding history.
- Decoder preparation reports a stalled process after 30 seconds without any PCM or scan progress, with a 180-second overall preparation bound. Errors permit retry instead of leaving preparation indefinitely at 99%. These bounds do not interrupt deliberately paused ring-buffer backpressure.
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
