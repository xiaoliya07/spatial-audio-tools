import SwiftUI

struct RADecodeActions: View {
    @ObservedObject var model: RADecoderModel

    var body: some View {
        HStack(spacing: WorkspaceToolbar.spacing) {
            if model.failedCount > 0 {
                Button("仅重试失败项（\(model.failedCount)）") { model.startBatch(failedOnly: true) }
                    .disabled(model.isProcessing || model.startBlockReason != nil)
            }
            DecodeStartButton(cancels: model.isProcessing,
                canStart: model.pendingCount > 0 && model.startBlockReason == nil,
                reason: model.startBlockReason ?? (model.pendingCount == 0 ? "请先添加待解码音频" : nil)) {
                if model.isProcessing { model.cancelBatch() } else { model.startBatch() }
            }
        }
        .protectsWorkspaceLogoPattern()
    }
}

struct RADecodeView: View {
    @ObservedObject var model: RADecoderModel
    let addToPlaylist: (URL) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        DecodeWorkspace {
            RADecodeQueueView(model: model, addToPlaylist: addToPlaylist)
            RAExportSettingsView(model: model)
            DecoderOutputLogView(log: model.outputLog,
                modulePage: model.format == .audioVivid ? .decodeAudioVivid : .decode360RA,
                usesDecodeCardStyle: true)
        }
        .animation(AppMotion.transition(reduceMotion: reduceMotion), value: model.jobs.map(\.id))
        .animation(AppMotion.transition(reduceMotion: reduceMotion), value: model.isProcessing)
    }
}
