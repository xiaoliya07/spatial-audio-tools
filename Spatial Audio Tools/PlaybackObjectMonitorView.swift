import SwiftUI
import Combine

struct PlaybackObjectMonitorView: View {
    let state: ADMMonitorState
    @Binding var renderer: ADMVisualizationEngine
    var directADM = false
    var active = true
    @State private var frameProvider: (() -> [ADMObjectPosition])?
    @State private var isPlaying = false
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage("playbackObjectMonitorStyle") private var monitorStyle: ObjectMonitorStyle = .logicPro
    @AppStorage("playbackObjectMonitorShowsNumbers") private var showsObjectNumbers = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    monitorOptions
                    numberToggle
                    Spacer(minLength: 0)
                }
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 12) { monitorOptions; Spacer(minLength: 0) }
                    numberToggle
                }
            }
            .controlSize(.small)
            GeometryReader { viewport in
                HStack(spacing: 0) {
                    SpeakerObjectMonitorView(speakers: SpeakerMonitorLayout(), showsSpeakers: false,
                                             objectFrameProvider: frameProvider, objectsAnimating: isPlaying && active,
                                             zoomEnabled: false, verticalControls: true, monitorStyle: monitorStyle,
                                             drawsChrome: false, showsObjectNumbers: showsObjectNumbers)
                        .frame(width: max(280, viewport.size.width * 0.68))
                    Divider().padding(.vertical, 12)
                    ADMObjectListView(state: state)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .background(Color(nsColor: SpeakerRoomSceneCanvas.surfaceColor(for: colorScheme)),
                            in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.18), lineWidth: 1)
                    .allowsHitTesting(false))
            }
            .frame(height: 360)
        }
        .padding(.top, 8)
        .onReceive(state.$frameProvider) { frameProvider = $0 }
        .onReceive(state.$isPlaying.removeDuplicates()) { isPlaying = $0 }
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
                    ForEach(ObjectMonitorStyle.allCases) { Text($0.rawValue).tag($0) }
                }.labelsHidden().frame(width: 170)
            }
        }
    }

    private var numberToggle: some View {
        Toggle("显示 object 编号", isOn: $showsObjectNumbers)
            .toggleStyle(.switch).fixedSize()
    }
}
