import SwiftUI
import UniformTypeIdentifiers

struct RADecodeView: View {
    @ObservedObject var model: RADecoderModel
    let addToPlaylist: (URL) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var moduleLogoPage: WorkspacePage {
        model.format == .audioVivid ? .decodeAudioVivid : .decode360RA
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                RAExportSettingsView(model: model)
                RADecodeQueueView(model: model, addToPlaylist: addToPlaylist)
                DecoderOutputLogView(log: model.outputLog, modulePage: moduleLogoPage)
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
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
                .protectsWorkspaceLogoPattern()
            }
            .protectsWorkspaceLogoPattern()
            .padding(.horizontal, 18).padding(.vertical, 8)
            .padding(.bottom, PlaybackTransportView.contentClearance)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(AppMotion.transition(reduceMotion: reduceMotion), value: model.jobs.map(\.id))
        .animation(AppMotion.transition(reduceMotion: reduceMotion), value: model.isProcessing)
    }
}
