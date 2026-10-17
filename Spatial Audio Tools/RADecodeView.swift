import AppKit
import SwiftUI
import UniformTypeIdentifiers

private struct RAQueueProgressFill: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let progress: Double?

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 10)
                    .fill(Color(nsColor: .textBackgroundColor))
                if let progress, progress > 0 {
                    Rectangle()
                        .fill(Color(red: 0.70, green: 1.0, blue: 0.68).opacity(0.24))
                        .frame(width: geometry.size.width * clamped(progress), height: geometry.size.height)
                        .animation(reduceMotion ? nil : .linear(duration: 0.3), value: progress)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 10))
        }
        .accessibilityHidden(true)
    }

    private func clamped(_ value: Double) -> Double { min(1, max(0, value)) }
}

struct RADecodeView: View {
    @ObservedObject var model: RADecoderModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    exportPanel
                    queuePanel
                    DecoderOutputLogView(log: model.outputLog)
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 8)
                .frame(maxWidth: 1000)
                .frame(maxWidth: .infinity)
            }

            bottomBar
                .padding(.horizontal, 18)
                .padding(.top, 12)
                .padding(.bottom, 8)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(AppMotion.transition(reduceMotion: reduceMotion), value: model.jobs.map(\.id))
        .animation(AppMotion.transition(reduceMotion: reduceMotion), value: model.isProcessing)
        .onDrop(of: [UTType.fileURL], isTargeted: $model.isDropTargeted, perform: model.acceptDrop)
        .sheet(isPresented: $model.showsSkippedImportList) { skippedImportsSheet }
    }

    private var exportPanel: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("导出设置")
                .font(.system(size: 15, weight: .semibold))
                .padding(.bottom, 6)

            exportSettingRow("扬声器布局") {
                Picker("目标声道布局", selection: $model.speakerLayout) {
                    ForEach(model.availableLayouts) { layout in
                        Text(model.format == .audioVivid ? "\(layout.title)（\(layout.channelLabels.count) 声道）" : layout.displayName).tag(layout)
                    }
                }
                .labelsHidden()
                .accessibilityLabel("\(model.format.title) 扬声器布局")
                .frame(maxWidth: .infinity, alignment: .trailing)
                .disabled(model.isProcessing)
            }

            Divider()
            exportSettingRow("WAV 输出") {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 24) {
                        ForEach(RAExportLayout.allCases) { outputToggle($0) }
                    }.fixedSize()
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(RAExportLayout.allCases) { outputToggle($0) }
                    }
                }
            }

            Divider()
            exportSettingRow("保存位置") {
                Picker("保存位置", selection: $model.exportLocation) {
                    ForEach(RAExportLocation.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(maxWidth: 250)
                .disabled(model.isProcessing)
            }
            Divider()
            exportSettingRow("并行解码") {
                Stepper("\(model.workerCount) 个文件", value: $model.workerCount, in: 1...4)
                    .fixedSize(horizontal: true, vertical: false)
                    .disabled(model.isProcessing)
            }

            if model.exportLocation == .custom {
                Divider()
                HStack(spacing: 14) {
                    Text("导出文件夹")
                        .font(.system(size: 13, weight: .medium))
                    Spacer(minLength: 12)
                    Text(model.customFolder?.path ?? "尚未选择导出文件夹")
                        .foregroundStyle(model.customFolder == nil ? .secondary : .primary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Button("选择…", action: model.chooseCustomFolder)
                        .buttonStyle(.bordered)
                        .disabled(model.isProcessing)
                }
                .padding(.vertical, 11)
            }

            VStack(alignment: .leading, spacing: 5) {
                Text(exportDescription)
                    .foregroundStyle(.secondary)
                if model.format == .audioVivid {
                    Text("支持 48 kHz AV3A 裸流和 TS／M2TS 中的声道编码。添加文件后可选择原始布局或下混布局；多个文件仅显示共同可用的布局。对象与 HOA 编码暂不支持。")
                        .foregroundStyle(.secondary)
                }
                Text("两种 WAV 可同时导出；拆分声道使用同一次解码结果。已成功处理的源文件会自动跳过。")
                    .foregroundStyle(.tertiary)
            }
            .font(.system(size: 12))
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, 10)
        }
        .padding(18)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 11))
    }

    private func outputToggle(_ layout: RAExportLayout) -> some View {
        Toggle(layout.rawValue, isOn: Binding(
            get: { model.exportLayouts.contains(layout) },
            set: { isSelected in
                if isSelected { model.exportLayouts.insert(layout) }
                else { model.exportLayouts.remove(layout) }
            }
        ))
        .toggleStyle(.checkbox)
        .disabled(model.isProcessing)
    }

    private func exportSettingRow<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(alignment: .center, spacing: 18) {
            Text(title)
                .font(.system(size: 13, weight: .medium))
                .frame(width: 120, alignment: .leading)
            content()
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(.vertical, 11)
    }

    private var exportDescription: String {
        let multi = model.exportLayouts.contains(.multichannel)
        let split = model.exportLayouts.contains(.splitChannels)
        let layout = model.speakerLayout
        let count = layout.channelLabels.count
        let order = model.format == .audioVivid ? "\(layout.channelLabels.joined(separator: "、")) 顺序" : layout.cicp == 13 ? "FL、FR、FC…的 22.2 顺序" : "CICP 原生顺序"
        return switch (multi, split) {
        case (true, true): "同时导出 \(count) 声道 \(layout.title) WAV 和 \(count) 个单声道 WAV（\(order)）。"
        case (true, false): "导出 \(count) 声道 \(layout.title) WAV（\(order)）。"
        case (false, true): "从 \(count) 声道解码结果提取 \(count) 个带位置名称的单声道 WAV。"
        case (false, false): "至少勾选一种 WAV 输出方式。"
        }
    }

    private var queuePanel: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Text("处理队列").font(.system(size: 13, weight: .semibold))
                Spacer()
                if !model.jobs.isEmpty {
                    Text("完成 \(model.completedCount) · 进行中 \(model.activeCount) · 等待 \(model.pendingCount)")
                        .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                    Button("清除已完成") { model.clearFinished() }
                        .buttonStyle(.bordered).controlSize(.small)
                        .disabled(model.isProcessing || model.completedCount == 0)
                }
                Button(action: model.chooseAudioOrFolder) {
                    Label("添加音频或文件夹", systemImage: "plus")
                        .font(.system(size: 12, weight: .medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(model.isProcessing)
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            Divider()
            if model.jobs.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "rectangle.stack.badge.plus").font(.system(size: 25)).foregroundStyle(.tertiary)
                    Text("添加文件或文件夹开始处理").font(.system(size: 13)).foregroundStyle(.secondary)
                    Text("也可拖入文件或文件夹；按音轨内容识别 \(model.format.title)，不依赖扩展名")
                        .font(.system(size: 11)).foregroundStyle(.tertiary)
                }
                .frame(maxWidth: .infinity, minHeight: 180)
            } else {
                ScrollView {
                    LazyVStack(spacing: 9) {
                        ForEach(model.jobs) { job in jobRow(job) }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 12)
                .frame(minHeight: 108, maxHeight: 310)
            }

            if model.isProcessing {
                Divider().padding(.horizontal, 12)
                VStack(alignment: .leading, spacing: 9) {
                    HStack(spacing: 9) {
                        ProgressView().controlSize(.small)
                        Text(processingStatus)
                            .font(.system(size: 13, weight: .medium))
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    ProgressView(value: model.overallProgress)
                        .progressViewStyle(.linear)
                        .accessibilityLabel("批量解码进度")
                    Text(model.overallProgress.map { "总进度 \(Int($0 * 100))%" } ?? "正在逐帧解码…")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
                .padding(14)
            }

            if let message = model.scanMessage {
                HStack(alignment: .top, spacing: 10) {
                    Text(message)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                    if !model.skippedImports.isEmpty {
                        Button("查看跳过文件（\(model.skippedImports.count)）") {
                            model.showsSkippedImportList = true
                        }
                        .buttonStyle(.link)
                        .font(.system(size: 11))
                    }
                }
                .padding(.horizontal, 14)
                .padding(.bottom, 12)
            }
        }
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 11))
        .clipShape(RoundedRectangle(cornerRadius: 11))
        .overlay(RoundedRectangle(cornerRadius: 11).strokeBorder(Color(nsColor: .separatorColor).opacity(0.55), lineWidth: 1))
    }

    private func jobRow(_ job: RAAudioJob) -> some View {
        let progress = queueProgress(for: job)
        let percentText: String = {
            if let progress { return "\(Int(progress * 100))%" }
            if case .queued = job.state { return "0%" }
            return "—"
        }()

        return HStack(spacing: 12) {
            artwork(job.artwork)
            VStack(alignment: .leading, spacing: 5) {
                Text(job.inputURL.lastPathComponent)
                    .font(.system(size: 13, weight: .medium)).lineLimit(1).truncationMode(.middle)
                HStack(spacing: 6) {
                    stateIcon(job.state)
                    Text(job.state.title)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                    if job.framesProcessed > 0, case .decoding = job.state {
                        Text(job.totalFrames > 0
                             ? "· \(job.framesProcessed.formatted()) / \(job.totalFrames.formatted()) 帧"
                             : "· 已解码 \(job.framesProcessed.formatted()) 帧")
                            .font(.system(size: 10, design: .monospaced)).foregroundStyle(.secondary)
                    }
                    if case .failed = job.state, let detail = job.detail {
                        Text(detail).font(.system(size: 10)).foregroundStyle(.red).lineLimit(1)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 4) {
                Text(percentText)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .frame(width: 40, alignment: .leading)
                    .accessibilityLabel("进度 \(percentText)")

                if !job.outputURLs.isEmpty {
                    Button { model.reveal(job) } label: {
                        Image(systemName: "folder").frame(width: 26, height: 30)
                    }
                    .buttonStyle(.borderless)
                    .help("在 Finder 中显示导出结果")
                } else {
                    Color.clear.frame(width: 26, height: 30).accessibilityHidden(true)
                }

                if case .failed = job.state {
                    Button { model.retry(job) } label: {
                        Image(systemName: "arrow.clockwise").frame(width: 26, height: 30)
                    }
                    .buttonStyle(.borderless)
                    .help("重新解码")
                    .disabled(model.isProcessing)
                }

                Button { model.remove(job) } label: {
                    Image(systemName: "trash").frame(width: 26, height: 30)
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .help("从队列移除；不会删除音频或导出文件")
                .disabled(model.isProcessing)
            }
            .fixedSize(horizontal: true, vertical: false)
        }
        .padding(6)
        .frame(maxWidth: .infinity, minHeight: 58, alignment: .leading)
        .background { RAQueueProgressFill(progress: progress) }
        .overlay {
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(Color.secondary.opacity(0.15), lineWidth: 1)
        }
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    private var processingStatus: String {
        if let job = model.jobs.first(where: { if case .arranging = $0.state { true } else { false } }) {
            return "正在渲染 \(job.inputURL.lastPathComponent)…"
        }
        if let job = model.jobs.first(where: { if case .decoding = $0.state { true } else { false } }) {
            return "正在解码 \(job.inputURL.lastPathComponent)…"
        }
        return "正在处理队列…"
    }

    private func queueProgress(for job: RAAudioJob) -> Double? {
        switch job.state {
        case .queued, .failed: nil
        case .decoding: job.progress
        case .arranging: 0.95
        case .completed: 1
        }
    }

    @ViewBuilder private func artwork(_ data: Data?) -> some View {
        if let data, let image = NSImage(data: data) {
            Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
                .frame(width: 42, height: 42).clipShape(RoundedRectangle(cornerRadius: 6))
                .accessibilityLabel("音频封面")
        } else {
            Image(systemName: "waveform")
                .font(.system(size: 17)).foregroundStyle(Color.accentColor)
                .frame(width: 42, height: 42)
                .background(Color.accentColor.opacity(0.1), in: RoundedRectangle(cornerRadius: 6))
                .accessibilityLabel("无封面")
        }
    }

    @ViewBuilder private func stateIcon(_ state: RAJobState) -> some View {
        switch state {
        case .queued: Image(systemName: "circle.dashed").foregroundStyle(.secondary)
        case .decoding, .arranging: Image(systemName: "arrow.trianglehead.2.clockwise").foregroundStyle(Color.accentColor)
        case .completed: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .failed: Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.red)
        }
    }

    private var bottomBar: some View {
        HStack(spacing: 16) {
            Spacer()
            Button {
                if model.isProcessing { model.cancelBatch() }
                else { model.startBatch() }
            } label: {
                Label(model.isProcessing ? "取消队列" : "开始解码",
                      systemImage: model.isProcessing ? "stop.fill" : "arrow.down.to.line")
                    .frame(width: 170, height: 42)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(!model.isProcessing && model.pendingCount == 0)
        }
    }

    private var skippedImportsSheet: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 5) {
                    Text("跳过的文件")
                        .font(.system(size: 18, weight: .semibold))
                    Text("此前处理过的文件可清除记录并重新加入；已有 WAV 会保留，新结果会另存。")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                }
                Spacer()
                Button("完成") { model.showsSkippedImportList = false }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(18)
            Divider()
            List(model.skippedImports) { item in
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 10) {
                        Text(item.url.lastPathComponent)
                            .font(.system(size: 12, weight: .medium))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer(minLength: 8)
                        Text(item.reason)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    HStack(alignment: .top, spacing: 10) {
                        Text(item.url.path)
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.tertiary)
                            .lineLimit(2)
                            .textSelection(.enabled)
                        Spacer(minLength: 6)
                        if item.canClearRecord {
                            Button("清除记录并重新加入") {
                                model.clearRecordAndRequeue(item)
                            }
                            .buttonStyle(.borderless)
                            .font(.system(size: 11))
                        }
                    }
                }
                .padding(.vertical, 4)
            }
            .listStyle(.plain)
        }
        .frame(minWidth: 560, minHeight: 360)
    }
}
