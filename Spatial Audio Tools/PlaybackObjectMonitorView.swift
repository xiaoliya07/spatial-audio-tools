import SwiftUI

struct PlaybackObjectMonitorView: View {
    @ObservedObject var state: ADMMonitorState
    @Binding var renderer: ADMVisualizationEngine

    var body: some View {
        GeometryReader { viewport in
            // The trailing third is reserved for future object controls.
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Text("渲染引擎").fixedSize()
                    Picker("对象渲染引擎", selection: $renderer) {
                        ForEach(ADMVisualizationEngine.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .labelsHidden()
                    .frame(width: 115)
                    Spacer(minLength: 4)
                    Text(state.status)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(state.status)
                }
                .controlSize(.small)
                SpeakerObjectMonitorView(speakers: SpeakerMonitorLayout(), showsSpeakers: false,
                                         objects: state.positions, zoomEnabled: false, verticalControls: true)
                    .frame(height: 360)
            }
            .frame(width: viewport.size.width * 2 / 3, alignment: .leading)
        }
        .frame(height: 392)
        .padding(.top, 8)
    }
}
