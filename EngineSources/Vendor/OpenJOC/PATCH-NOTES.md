# OpenJOC bundled profile

- Upstream project: https://github.com/chyinan/OpenJOC
- Upstream release API version: 0.18.0
- Source revision used for this binary: `52e68addec99b26321cd0c1bba87a2184085ede8` (OpenJOC master snapshot reviewed on 2026-10-07)
- Binary SHA-256: `f786c156a2807999fd66c92bd9c8a5ea5c868b5348afd973265d37f9ee761dc1`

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

The app's silent object monitor uses `export-adm INPUT -o OUTPUT.xml --adm-policy
strict --metadata-only`. This opt-in mode reconstructs the identical ADM export
plan with the same preflight and binding gate, then writes only AXML. It does
not decode/write object PCM or change ordinary ADM BWF export. Programme metadata
is scanned before publication; normal PCM playback proceeds independently.

Rebuild from the pinned revision by applying `warp0-profile.patch`, then running
`cargo build --release --locked -p openjoc-cli`. The patch applies cleanly to the
pinned source. The bundled executable and `EngineRuntime.sha256.json` must be
updated together.
