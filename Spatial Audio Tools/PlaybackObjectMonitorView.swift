import SwiftUI

struct PlaybackObjectMonitorView: View {
    @ObservedObject var state: ADMMonitorState
    @Binding var renderer: ADMVisualizationEngine
    @AppStorage("playbackObjectMonitorStyle") private var monitorStyle: ObjectMonitorStyle = .logicPro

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
                    .frame(width: 100)
                    Text("监视器样式").fixedSize().padding(.leading, 8)
                    Picker("监视器样式", selection: $monitorStyle) {
                        ForEach(ObjectMonitorStyle.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .labelsHidden()
                    .frame(width: 170)
                    Spacer(minLength: 4)
                }
                .controlSize(.small)
                SpeakerObjectMonitorView(speakers: SpeakerMonitorLayout(), showsSpeakers: false,
                                         objectFrameProvider: state.frameProvider, objectsAnimating: state.isPlaying,
                                         zoomEnabled: false, verticalControls: true, monitorStyle: monitorStyle)
                    .frame(height: 360)
            }
            .frame(width: viewport.size.width * 2 / 3, alignment: .leading)
        }
        .frame(height: 392)
        .padding(.top, 8)
    }
}
