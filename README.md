# Spatial Audio Tools

Native macOS SwiftUI workspace inspired by the supplied Atmos monitoring reference.

## Run

Open `Spatial Audio Tools.xcodeproj` in Xcode, or run:

```sh
./script/build_and_run.sh
./script/smoke_test.sh
```

Build products are staged in `/tmp/SpatialAudioTools-build`. The target keeps the existing macOS 15.6 deployment setting. Run uses the installed Xcode at `/Applications/Xcode.app` without changing the global developer directory.

## Structure

- `ContentView`: navigation and screen composition.
- `WorkspaceComponents`, `MeterPanel`, `MiniPlayer`, `QueuePanel`: reusable SwiftUI components.
- `PlaybackWorkspace`, `RenderWorkspace`: feature surfaces. ADM screens share the export workflow.
- `AudioWorkspaceModel`: file queue, player state, persisted engine/layout preference, renderer orchestration.
- `AudioEngineService`: cancellable asynchronous subprocess boundary.

OpenJOC and Cavernize binaries were staged from the existing local eac3decode distribution into `EngineRuntime/`. This directory is intentionally outside Git; the Xcode build phase copies it into the application bundle. For a fresh checkout, restore it from the local runtime archive described in `docs/VERIFICATION.md`. License files are included alongside the engines.

Playback currently uses native two-channel monitoring. Raw E-AC-3/AC-3 and movie inputs are decoded through OpenJOC for stereo monitoring; speaker rendering and ADM export can use OpenJOC or Cavernize. The multichannel input monitor is prepared for a future live PCM engine; only L/R have live signal and active monitor controls in this version. Engine selection in the playback header also selects the export engine, while raw playback decoding currently uses OpenJOC.

## Rollback

The original project configuration is committed as `99f8e24` and tagged `codex-ui-baseline-20261009`. UI work lives on `codex/spatial-audio-workspace`. To inspect the baseline without changing the current checkout:

```sh
git worktree add /tmp/SpatialAudioTools-baseline codex-ui-baseline-20261009
```
