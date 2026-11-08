# OpenJOC bundled profile

- Upstream project: https://github.com/chyinan/OpenJOC
- Upstream release API version: 0.18.0
- Source revision used for this binary: `52e68addec99b26321cd0c1bba87a2184085ede8` (OpenJOC master snapshot reviewed on 2026-10-07)
- Binary SHA-256: `1839d182a9197f4c945ed87251aaa0ed3ab97ed60b46e833bf9c58ff69314398`

This binary adds `E_AC_3_JOC_OBSERVED_ORDINARY_COMPAT_WARP0_PROFILE`. It is admitted only when all of the following hold:

- the JOC parser selects the observed vendor compatibility path and the OAMD parser accepts its strict parsed form (the compatibility parser is also allowed);
- the exact seven known EMDF deviations match the OpenJOC compatibility contract;
- OAMD contains exactly one Objects element and one parsed Trim element with warp mode 0;
- the existing OpenJOC admission gate verifies one Base LFE, 15 dynamic objects, 15 reconstruction rows, no bed or ISF, and stable profile across every access unit;
- ADM block `rtime`/`duration` values use the required `HH:MM:SS.fffff` AXML form, which is accepted by Cavern and standard ADM readers.
- AXML validation accepts up to 4 GiB. The previous 64 MiB guard rejected valid
  long-form programmes whose dynamic object timeline legitimately exceeds that
  size; the bound remains in place to prevent unbounded allocations.

The source diff is included as `warp0-profile.patch`. The profile is carrier-local. It does not claim recovery of authored Atmos object identity or the original ADM master. Unsupported profiles continue to fail in strict ADM export.

The object monitor uses strict `--metadata-only` admission with the opt-in
`--monitor-stream PATH` sidecar. XML records have a little-endian UInt32 length;
object PCM records set bit 31 and carry four UInt32 values (sample rate, object
channel count, frame count, LFE flag), followed by float32 interleaved PCM. The
samples are the same decoded reconstruction rows and Base LFE used by ADM BWF.
Ordinary ADM export remains unchanged. `--metadata-progress` reports validated
AU sample counts as `metadata_seconds=SECONDS`, throttled to 100 ms.

The app admits a short 2-second prefix while full-programme admission continues
in parallel. The full stream replaces prefix metadata and skips the already
committed PCM frames. Playback starts only when both speaker PCM and admitted
ADM/object PCM exist at the same source position. Unsupported bindings still
fail explicitly; this does not claim recovery of the original ADM master.

Rebuild from the pinned revision by applying `warp0-profile.patch`, then running
`cargo build --release --locked -p openjoc-cli`. The patch applies cleanly to the
pinned source. The bundled executable and `EngineRuntime.sha256.json` must be
updated together.

## OAMD trim presence parsing correction (2026-10-24)

The five `trim_balance_presence[i]` flags are read in array index order,
0 through 4, rather than as an MSB-first integer. The old reading swapped
surround/height fields with balance fields and falsely reported truncated
OAMD on valid custom trims. Regression coverage includes the affected
48-bit trim element, nine configurations, DoubleY, surround/height values,
and genuine truncation rejection. All 58 OAMD tests pass.

This corrects syntax parsing only. Strict ADM binding admission remains in
place; the affected warp/custom-trim programme is still UNRESOLVED and is
not exported as a verified ADM object scene.
