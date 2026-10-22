import SwiftUI
import UniformTypeIdentifiers

struct RADecodeView: View {
    @ObservedObject var model: RADecoderModel
    let addToPlaylist: (URL) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    RAExportSettingsView(model: model)
                    RADecodeQueueView(model: model, addToPlaylist: addToPlaylist)
                    DecoderOutputLogView(log: model.outputLog)
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 8)
                .frame(maxWidth: 1100)
                .frame(maxWidth: .infinity)
            }
            HStack(spacing: 16) {
                Spacer()
                Button {
                    if model.isProcessing { model.cancelBatch() } else { model.startBatch() }
                } label: {
                    Label(model.isProcessing ? "取消队列" : "渲染全部任务（\(model.pendingCount)）",
                          systemImage: model.isProcessing ? "stop.fill" : "waveform")
                        .frame(minWidth: 150)
                }
                .buttonStyle(.borderedProminent).controlSize(.large)
                .disabled(!model.isProcessing && (model.isImporting || model.pendingCount == 0 || !model.validOutputSelection))
                .keyboardShortcut(.return, modifiers: .command)
            }
            .padding(.horizontal, 18).padding(.vertical, 8)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(AppMotion.transition(reduceMotion: reduceMotion), value: model.jobs.map(\.id))
        .animation(AppMotion.transition(reduceMotion: reduceMotion), value: model.isProcessing)
        .onDrop(of: [UTType.fileURL], isTargeted: $model.isDropTargeted, perform: model.acceptDrop)
    }
}
