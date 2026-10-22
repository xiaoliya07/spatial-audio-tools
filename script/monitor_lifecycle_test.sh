#!/usr/bin/env bash
set -euo pipefail
PROJECT_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
TEST_DIR="$(mktemp -d /tmp/SpatialMonitorLifecycle.XXXXXX)"
xcrun swiftc "$PROJECT_ROOT/Spatial Audio Tools/AudioVividDecoder.swift" -parse-as-library -swift-version 6 -target arm64-apple-macosx14.0 \
  "$PROJECT_ROOT/Spatial Audio Tools/ConversionModel.swift" \
  "$PROJECT_ROOT/Spatial Audio Tools/OutputLog.swift" \
  "$PROJECT_ROOT/Spatial Audio Tools/ChannelAudioInfo.swift" \
  "$PROJECT_ROOT/Spatial Audio Tools/PlaybackTrackMetadata.swift" \
  "$PROJECT_ROOT/Spatial Audio Tools/PlaybackSliderValues.swift" \
  "$PROJECT_ROOT/Spatial Audio Tools/PlaybackDecodeSession.swift" \
  "$PROJECT_ROOT/Spatial Audio Tools/PlaybackEngineWarmup.swift" \
  "$PROJECT_ROOT/Spatial Audio Tools/PlaybackPCM.swift" \
  "$PROJECT_ROOT/Spatial Audio Tools/PlaybackModel.swift" \
  "$PROJECT_ROOT/Spatial Audio Tools/RADecoderModel.swift" \
  "$PROJECT_ROOT/Spatial Audio Tools/RASpeakerLayout+Playback.swift" \
  "$PROJECT_ROOT/Spatial Audio Tools/ADMObjectTimeline.swift" \
  "$PROJECT_ROOT/Spatial Audio Tools/ADMBWFInput.swift" \
  "$PROJECT_ROOT/Spatial Audio Tools/ADMObjectColors.swift" \
  "$PROJECT_ROOT/Spatial Audio Tools/SpeakerMonitorLayout.swift" \
  "$PROJECT_ROOT/Spatial Audio Tools/SpeakerMonitorViewpoint.swift" \
  "$PROJECT_ROOT/Spatial Audio Tools/MonitorCameraTransition.swift" \
  "$PROJECT_ROOT/Spatial Audio Tools/SpeakerRoomGeometry.swift" \
  "$PROJECT_ROOT/Spatial Audio Tools/SpeakerRoomSceneView.swift" \
  "$PROJECT_ROOT/Spatial Audio Tools/SpeakerObjectMonitorView.swift" \
  "$PROJECT_ROOT/Spatial Audio Tools/MonitorViewpointPicker.swift" \
  "$PROJECT_ROOT/Spatial Audio Tools/PlaybackPresentationFlip.swift" \
  "$PROJECT_ROOT/Spatial Audio Tools/PlaybackArtworkBackground.swift" \
  "$PROJECT_ROOT/Spatial Audio Tools/WorkspacePlaybackBackground.swift" \
  "$PROJECT_ROOT/Spatial Audio Tools/WorkspacePanelSurface.swift" \
  "$PROJECT_ROOT/Spatial Audio Tools/ADMObjectAudio.swift" \
  "$PROJECT_ROOT/Spatial Audio Tools/ADMVisualizationSession.swift" \
  "$PROJECT_ROOT/Spatial Audio Tools/ADMObjectListView.swift" \
  "$PROJECT_ROOT/Spatial Audio Tools/ADMObjectXYView.swift" \
  "$PROJECT_ROOT/Spatial Audio Tools/PlaybackObjectMonitorView.swift" \
  "$PROJECT_ROOT/Spatial Audio Tools/AppMotion.swift" \
  "$PROJECT_ROOT/Spatial Audio Tools/PlaybackSection.swift" \
  "$PROJECT_ROOT/Tests/MonitorLifecycleSmoke.swift" -o "$TEST_DIR/MonitorLifecycleSmoke"
"$TEST_DIR/MonitorLifecycleSmoke"
