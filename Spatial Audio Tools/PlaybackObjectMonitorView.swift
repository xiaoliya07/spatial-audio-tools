import SwiftUI
import Combine

struct PlaybackObjectMonitorView: View {
    let state: ADMMonitorState
    @Binding var renderer: ADMVisualizationEngine
    var directADM = false
    var active = true
    @State private var frameProvider: (() -> [ADMObjectPosition])?
    @State private var isPlaying = false
    @State private var objectSeekRevision = 0
    @State private var objectsPreparingSeek = false
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage("playbackObjectMonitorStyle") private var monitorStyle: ObjectMonitorStyle = .dolbyAtmosRenderer
    @AppStorage("playbackObjectMonitorShowsNumbers") private var showsObjectNumbers = true
    @AppStorage("playbackObjectMonitorDefaultsRevision") private var defaultsRevision = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    monitorOptions
                    objectToggles
                    Spacer(minLength: 0)
                }
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 12) { monitorOptions; Spacer(minLength: 0) }
                    objectToggles
                }
            }
            .controlSize(.small)
            GeometryReader { viewport in
                HStack(alignment: .top, spacing: 0) {
                    SpeakerObjectMonitorView(speakers: SpeakerMonitorLayout(), showsSpeakers: false,
                                             objectFrameProvider: frameProvider, objectsAnimating: isPlaying && active,
                                             zoomEnabled: false, verticalControls: true, monitorStyle: monitorStyle,
                                             drawsChrome: false, showsObjectNumbers: showsObjectNumbers,
                                             objectSeekRevision: objectSeekRevision, objectsPreparingSeek: objectsPreparingSeek)
                        .frame(width: max(280, viewport.size.width * 0.68))
                        .frame(height: 320)
                    Divider().padding(.vertical, 12)
                    ADMObjectListView(state: state)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .background(Color(nsColor: SpeakerRoomSceneCanvas.surfaceColor(for: colorScheme, style: monitorStyle)),
                            in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.18), lineWidth: 1)
                    .allowsHitTesting(false))
            }
            .frame(height: 320)
        }
        .padding(.top, 8)
        .onAppear {
            guard defaultsRevision < 1 else { return }
            monitorStyle = .dolbyAtmosRenderer
            showsObjectNumbers = true
            defaultsRevision = 1
        }
        .onChange(of: monitorStyle) { _, style in
            showsObjectNumbers = style.usesRendererRoom
        }
        .onReceive(state.$frameProvider) { frameProvider = $0 }
        .onReceive(state.$isPlaying.removeDuplicates()) { isPlaying = $0 }
        .onReceive(state.$seekRevision.removeDuplicates()) { objectSeekRevision = $0 }
        .onReceive(state.$isPreparingSeek.removeDuplicates()) { objectsPreparingSeek = $0 }
        .onReceive(state.$muteBedObjects.removeDuplicates()) { _ in
            // Refresh the snapshot even when playback and the display link are paused.
            frameProvider = state.frameProvider.map { provider in { provider() } }
        }
    }

    private var monitorOptions: some View {
        Group {
            HStack(spacing: 8) {
                Text("渲染引擎").fixedSize()
                Picker("对象渲染引擎", selection: $renderer) {
                    ForEach(ADMVisualizationEngine.allCases) { Text($0.rawValue).tag($0) }
                }.labelsHidden().frame(width: 100).disabled(directADM)
            }
            HStack(spacing: 8) {
                Text("监视器样式").fixedSize()
                Picker("监视器样式", selection: $monitorStyle) {
                    ForEach(ObjectMonitorStyle.allCases) { Text($0.displayName).tag($0) }
                }.labelsHidden().fixedSize()
            }
        }
    }

    private var objectToggles: some View {
        HStack(spacing: 12) {
            Toggle("显示 Object 编号", isOn: $showsObjectNumbers)
                .toggleStyle(.switch).fixedSize()
            ObjectBedMuteToggle(state: state)
        }
    }
}

private struct ObjectBedMuteToggle: View {
    @ObservedObject var state: ADMMonitorState
    var body: some View {
        Toggle("静音声床位置的 Object", isOn: $state.muteBedObjects)
            .toggleStyle(.switch).fixedSize()
    }
}
