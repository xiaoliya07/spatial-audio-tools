import SwiftUI
import Combine

struct PlaybackView: View {
    @ObservedObject var player: PlaybackModel
    var exportCurrentFile: (URL) -> Void = { _ in }
    var active = true
    // The classified input selects the visualizer, independently of navigation.
    private var usesSpeakerMonitor: Bool { player.isMPEGH || player.isChannelAudio }
    var dolbyOrbit: SpeakerMonitorOrbitState? = nil
    var raOrbit: RAMonitorOrbitState? = nil
    var monitorCanvas: MonitorCanvasReference? = nil
    @FocusState private var playbackFocused: Bool
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                PlaybackSection(title: usesSpeakerMonitor ? "3D 扬声器监视器" : "3D 对象监视器", expanded: Binding(
                    get: { objectMonitorExpanded },
                    set: { objectMonitorExpanded = $0 }
                )) {
                    if usesSpeakerMonitor {
                        RAPlaybackMonitorView(player: player, fullscreen: false,
                            active: active && objectMonitorExpanded, sharedOrbit: raOrbit,
                            canvasReference: monitorCanvas)
                    } else {
                        PlaybackObjectMonitorView(state: player.objectMonitor, renderer: player.isAC4AJOC ? $player.ac4ObjectRenderer : $player.objectRenderer,
                            dolbyResearchCompatibility: $player.dolbyResearchCompatibility,
                            directADM: player.isADMBWF, audioVivid: player.isAudioVivid,
                            ac4AJOC: player.isAC4AJOC,
                            fixedDecoderTitle: player.isAC4IMS ? "Dolby AC-4 IMS" : nil,
                            active: active && objectMonitorExpanded,
                            fullscreen: false, sharedOrbit: dolbyOrbit,
                            canvasReference: monitorCanvas)
                    }
                }
                .font(.callout.weight(.medium))
                meterModule.clipped()
                if player.isAudioVivid || player.isChannelAudio {
                    DecoderOutputLogView(log: player.outputLog)
                }
            }
            .padding(.trailing, 2)
        }
        .contentMargins(.bottom, PlaybackTransportView.contentClearance, for: .scrollContent)
        .defaultScrollAnchor(.top)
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
            DolbyPlaybackMetersView(player: player)
        }
    }
}
