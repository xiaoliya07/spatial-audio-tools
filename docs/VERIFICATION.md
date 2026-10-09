# Verification

- Xcode Debug build: passed.
- Xcode Release build: passed. Source compiled without Swift warnings; Xcode's metadata tool reports only that no AppIntents dependency is present.
- Core smoke test: passed import, duplicate filtering, playback, pause, seek, Cavernize 5.1 render, six split mono files, overwrite protection, queue clear.
- Native UI inspection: checked dark-mode playback workspace, imported file state, empty list, meter floor, layout selector and sidebar dimensions.
- OpenJOC version and C ABI self-test checks: passed (0.18.0 / 1.4-experimental).
- OpenJOC ADM self-test: reports a missing self-test resource. No real JOC fixture was provided; JOC/ADM fidelity remains unverified. Failed engine operations report diagnostics and discard staged output.
- Playback meters are real native stereo levels. Other input channels remain at the floor until live multichannel PCM playback is implemented.
- Animation uses brief native transitions and honors Reduce Motion. User retention improvement has not been measured.

Runtime files are stored in the ignored `EngineRuntime/` directory. The reproducible local backup is `runtime-backups/audio-engines-20261009.tar.gz` inside the Git metadata directory. Restore with:

```sh
tar -xzf "$(git rev-parse --git-path runtime-backups/audio-engines-20261009.tar.gz)" -C .
```
