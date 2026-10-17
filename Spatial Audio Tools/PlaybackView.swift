import SwiftUI
import Combine

struct PlaybackView: View {
    @ObservedObject var player: PlaybackModel
    var exportCurrentFile: (URL) -> Void = { _ in }
    var showLayoutGuide: () -> Void = {}
    var active = true
    // The classified input selects the visualizer, independently of navigation.
    private var usesSpeakerMonitor: Bool { player.isSpeakerOnly }
    var dolbyOrbit: SpeakerMonitorOrbitState? = nil
    var raOrbit: RAMonitorOrbitState? = nil
    @Binding var objectMonitorFullscreen: Bool
    @FocusState private var playbackFocused: Bool
    var body: some View {
        GeometryReader { viewport in
            ScrollView {
              VStack(alignment: .leading, spacing: objectMonitorFullscreen ? 0 : 14) {
                  PlaybackSection(title: usesSpeakerMonitor ? "3D 扬声器监视器" : "3D 对象监视器", expanded: Binding(
                      get: { objectMonitorExpanded || objectMonitorFullscreen },
                      set: { objectMonitorExpanded = $0 }
                  ), fullscreen: objectMonitorFullscreen,
                  toggleFullscreen: { objectMonitorFullscreen.toggle() }) {
                      if usesSpeakerMonitor {
                          RAPlaybackMonitorView(player: player, fullscreen: objectMonitorFullscreen,
                                                active: active && (objectMonitorExpanded || objectMonitorFullscreen), sharedOrbit: raOrbit)
                              .frame(height: objectMonitorFullscreen ? max(320, viewport.size.height - 28) : nil)
                      } else {
                        PlaybackObjectMonitorView(state: player.objectMonitor, renderer: $player.objectRenderer,
                                                dolbyResearchCompatibility: $player.dolbyResearchCompatibility,
                                                directADM: player.isADMBWF,
                                                active: active && (objectMonitorExpanded || objectMonitorFullscreen),
                                                fullscreen: objectMonitorFullscreen, sharedOrbit: dolbyOrbit)
                          .frame(height: objectMonitorFullscreen ? max(320, viewport.size.height - 28) : nil)
                      }
                  }
                  .font(.callout.weight(.medium))
                  meterModule
                      .frame(height: objectMonitorFullscreen ? 0 : nil)
                      .opacity(objectMonitorFullscreen ? 0 : 1)
                      .clipped()
                      .allowsHitTesting(!objectMonitorFullscreen)
                      .accessibilityHidden(objectMonitorFullscreen)
                  if player.isAudioVivid, !objectMonitorFullscreen {
                      DecoderOutputLogView(log: player.outputLog)
                  }
              }
              .padding(.trailing, 2)
          }
        .defaultScrollAnchor(.top)
        .scrollDisabled(objectMonitorFullscreen)
        }
        .focusable()
        .focusEffectDisabled()
        .focused($playbackFocused)
        .onAppear { playbackFocused = true }

    }
    @State private var objectMonitorExpanded = true

    @ViewBuilder private var meterModule: some View {
        if player.isMPEGH {
            RAPlaybackMetersView(player: player)
        } else {
            DolbyPlaybackMetersView(player: player, showLayoutGuide: showLayoutGuide)
        }
    }
}

/// The expanded presentation keeps a fixed layout while its native layer slides.
/// Metal never resizes on individual animation frames.
struct FullWindowPlaybackMonitorView: View {
    @ObservedObject var player: PlaybackModel
    private var usesSpeakerMonitor: Bool { player.isSpeakerOnly }
    var active: Bool
    var dolbyOrbit: SpeakerMonitorOrbitState
    var raOrbit: RAMonitorOrbitState
    var exit: () -> Void

    var body: some View {
        PlaybackSection(title: usesSpeakerMonitor ? "3D 扬声器监视器" : "3D 对象监视器",
                        expanded: .constant(true), fullscreen: true, toggleFullscreen: exit) {
            if usesSpeakerMonitor {
                RAPlaybackMonitorView(player: player, fullscreen: true, active: active, sharedOrbit: raOrbit)
            } else {
                PlaybackObjectMonitorView(state: player.objectMonitor, renderer: $player.objectRenderer,
                    dolbyResearchCompatibility: $player.dolbyResearchCompatibility,
                    directADM: player.isADMBWF, active: active, fullscreen: true, sharedOrbit: dolbyOrbit)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(12)
    }
}
