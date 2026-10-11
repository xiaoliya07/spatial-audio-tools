import SwiftUI

struct PlaybackObjectMonitorView: View {
    @ObservedObject var state: ADMMonitorState
    @Binding var renderer: ADMVisualizationEngine

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Text("渲染引擎")
                Picker("对象渲染引擎", selection: $renderer) {
                    ForEach(ADMVisualizationEngine.allCases) { Text($0.rawValue).tag($0) }
                }
                .labelsHidden()
                .frame(width: 115)
                Spacer()
                Text(state.status)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .help(state.status)
            }
            SpeakerObjectMonitorView(speakers: SpeakerMonitorLayout(), showsSpeakers: false,
                                     objects: state.positions)
                .frame(height: 460)
        }
        .padding(.top, 8)
    }
}
