import AppKit
import Combine
import SwiftUI

struct RADecodeQueueView: View {
    @ObservedObject var model: RADecoderModel
    let addToPlaylist: (URL) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var expanded = true
    @State private var full = false
    @State private var selection: UUID?

    var body: some View {
        DecodeQueueCard(items: model.jobs, selection: selection,
            completed: model.completedCount, active: model.activeCount, pending: model.pendingCount,
            skipped: model.skippedCount, failed: model.failedCount,
            canClear: model.canClearQueue, canClearFinished: !model.isProcessing && model.completedCount > 0,
            locked: model.isProcessing, clear: model.clearQueue, clearFinished: model.clearFinished,
            choose: model.chooseAudioOrFolder, fullWidth: { _ in false },
            showsDecodeQueue: $expanded, showsFullDecodeQueue: $full, rowContent: jobRow)
            .modifier(FileImportDropTarget(title: "处理队列", enabled: !model.isProcessing,
                itemCounts: model.$jobs.map(\.count).eraseToAnyPublisher(), accept: model.acceptDrop))
        if expanded {
            VStack(alignment: .leading, spacing: 8) {
                if let message = model.scanMessage, !message.isEmpty {
                    HStack(alignment: .top, spacing: 9) {
                        if model.isProcessing || model.isImporting { ProgressView().controlSize(.small) }
                        Text(message).frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                    }
                }
                if model.isProcessing {
                    ProgressView(value: model.overallProgress)
                    Text(model.overallProgress.map { "总进度 \(Int($0 * 100))%" } ?? "正在逐帧解码…")
                        .font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func jobRow(_ job: RAAudioJob, height: CGFloat?) -> some View {
        let progress = queueProgress(job)
        return HStack(spacing: 8) {
            artwork(job.artwork)
                .padding(.leading, 8)
            VStack(alignment: .leading, spacing: 4) {
                Text(job.inputURL.lastPathComponent).font(.body.weight(.medium)).lineLimit(1).truncationMode(.middle)
                Label(job.isRenderable ? job.state.title : "已跳过",
                      systemImage: job.state == .completed ? "checkmark.circle.fill" : "circle")
                    .font(.footnote).foregroundStyle(job.state == .completed ? Color.green : .secondary)
                if let detail = job.detail {
                    Text(detail).font(.footnote).foregroundStyle(.red).lineLimit(1).help(detail)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if progress > 0 {
                Text("\(Int(progress * 100))%")
                    .font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
            }
            VStack(alignment: .trailing, spacing: 4) {
                Text(job.skipReason ?? job.codec)
                    .foregroundStyle(job.isRenderable ? Color.secondary : .red)
                    .help(job.skipReason ?? job.codec)
                Text(job.durationText).foregroundStyle(.secondary)
            }
            .font(.system(size: 11)).lineLimit(1).frame(maxWidth: 86, alignment: .trailing)
            HStack(spacing: 2) {
                Button {
                    if job.outputURLs.isEmpty { NSWorkspace.shared.open(model.outputFolder(for: job)) }
                    else { model.reveal(job) }
                } label: { Image(systemName: "folder").frame(width: 26, height: 26) }
                .help("打开输出文件夹").accessibilityLabel("打开输出文件夹")
                if job.canClearRecord {
                    Button { model.requeue(job) } label: { Image(systemName: "arrow.uturn.backward") }
                        .disabled(model.isProcessing)
                        .foregroundStyle(Color.accentColor)
                        .help("清除处理记录并继续解码").accessibilityLabel("继续处理")
                }
                if case .failed = job.state {
                    Button { model.retry(job) } label: {
                        Image(systemName: "arrow.clockwise").frame(width: 26, height: 26)
                    }
                    .disabled(model.isProcessing).help("重新解码").accessibilityLabel("重新解码")
                }
                Button { model.remove(job) } label: { Image(systemName: "trash").frame(width: 26, height: 26) }
                    .disabled(model.isProcessing).help("从队列移除").accessibilityLabel("从队列移除")
            }
            .buttonStyle(.borderless).foregroundStyle(.secondary).padding(.trailing, 6)
            .modifier(ListReorderControls())
        }
        .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
        .padding(.vertical, 4)
        .frame(height: height)
        .anchorPreference(key: DecodeSelectionBounds<UUID>.self, value: .bounds) { [job.id: $0] }
        .background {
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    WorkspacePanelSurface(fallback: Color(nsColor: .controlBackgroundColor), cornerRadius: 10)
                    if progress > 0 {
                        Rectangle().fill(Color(red: 0.70, green: 1.0, blue: 0.68).opacity(0.24))
                            .frame(width: geometry.size.width * progress)
                            .animation(reduceMotion ? nil : .linear(duration: 0.3), value: progress)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 10))
            }
        }
        .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(Color.secondary.opacity(0.15), lineWidth: 1) }
        .opacity(job.isRenderable ? 1 : 0.6)
        .contextMenu {
            QueueReorderMenu(itemID: job.id, orderedIDs: model.jobs.map(\.id), enabled: !model.isProcessing,
                             move: { model.moveJob($0, to: $1, afterTarget: $2) })
            Divider()
            Button("添加到播放列表") { addToPlaylist(job.inputURL) }
            if job.canClearRecord {
                Button("清除记录并重新加入") { model.requeue(job) }.disabled(model.isProcessing)
            }
        }
        .modifier(DecodeQueueReordering(itemID: job.id,
            orderedIDs: model.jobs.map(\.id), url: job.inputURL,
            enabled: !model.isProcessing, select: { selection = job.id }, move: { model.moveJob($0, to: $1, afterTarget: $2) }))
        .protectsWorkspaceLogoPattern()
    }

    @ViewBuilder private func artwork(_ data: Data?) -> some View {
        if let data, let image = NSImage(data: data) {
            Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
                .frame(width: 40, height: 40).clipShape(RoundedRectangle(cornerRadius: 7))
        } else {
            Image(systemName: "waveform").font(.system(size: 17)).foregroundStyle(Color.accentColor)
                .frame(width: 40, height: 40)
                .background(Color.accentColor.opacity(0.1), in: RoundedRectangle(cornerRadius: 7))
        }
    }

    private func queueProgress(_ job: RAAudioJob) -> Double {
        switch job.state {
        case .queued, .failed: 0
        case .decoding: job.progress ?? 0
        case .arranging: 0.95
        case .completed: 1
        }
    }
}
