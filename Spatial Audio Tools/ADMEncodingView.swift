import AppKit
import Combine
import SwiftUI

struct ADMEncodingView: View {
    @ObservedObject var model: ADMEncodingModel
    var addToPlaylist: (URL) -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                settings
                    .frame(maxWidth: .infinity, alignment: .leading)
                destination
                    .frame(maxWidth: .infinity, alignment: .leading)
                queue
                    .frame(maxWidth: .infinity, alignment: .leading)
                if !model.log.isEmpty {
                    GroupBox("输出日志") {
                        ScrollView {
                            Text(model.log).font(.system(.caption, design: .monospaced))
                                .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                        }.frame(height: 160).padding(8)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            HStack(spacing: 16) {
                Text(model.status).font(.callout).foregroundStyle(.secondary).lineLimit(2)
                Spacer()
                if model.busy {
                    ProgressView().controlSize(.small)
                    Button(model.cancelling ? "正在取消…" : "取消", action: model.cancel)
                        .disabled(model.cancelling)
                } else {
                    Button("开始编码") { model.start() }
                        .buttonStyle(.borderedProminent).disabled(model.items.isEmpty)
                        .protectsWorkspaceLogoPattern()
                }
            }
            .protectsWorkspaceLogoPattern()
            .padding(.horizontal, 18)
            .padding(.vertical, 8)
            .padding(.bottom, PlaybackTransportView.contentClearance)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .confirmationDialog("替换已有输出文件？", isPresented: $model.confirmOverwrite, titleVisibility: .visible) {
            Button("替换文件", role: .destructive) { model.start(replacing: true) }
            Button("取消", role: .cancel) { }
        } message: {
            Text("编码并校验成功后替换已有文件。")
        }
    }

    private var settings: some View {
        GroupBox {
            VStack(spacing: DecoderSettingsPanelMetrics.rowSpacing) {
                HStack {
                    Text("编码格式")
                    Spacer(minLength: 8)
                    TrailingMenuPicker(title: "编码格式", selection: $model.format,
                        items: ADMEncodingFormat.allCases.map { ($0, $0.displayName) })
                }
                .frame(height: DecoderSettingsPanelMetrics.settingRowHeight)
                .protectsWorkspaceLogoPattern()
                HStack {
                    Text("码率")
                    Spacer()
                    if model.format.dataRates.isEmpty {
                        Text("自动（无损）").foregroundStyle(.secondary)
                    } else {
                        TrailingMenuPicker(title: "码率", selection: $model.rate,
                            items: model.format.dataRates.map { ($0, "\($0) kbps") })
                    }
                }
                .frame(height: DecoderSettingsPanelMetrics.settingRowHeight)
                .protectsWorkspaceLogoPattern()
                HStack {
                    Text(model.format == .trueHD ? "输出声道" : "动态范围")
                    Spacer()
                    if model.format == .trueHD {
                        TrailingMenuPicker(title: "输出声道", selection: $model.presentation,
                            items: [("2ch", "2 声道"), ("6ch", "5.1 声道"), ("8ch", "7.1 声道")])
                    } else if model.format.supportsDRC {
                        TrailingMenuPicker(title: "动态范围", selection: $model.drc,
                            items: [("film_light", "电影 · 轻"), ("film_standard", "电影 · 标准"),
                                    ("music_light", "音乐 · 轻"), ("music_standard", "音乐 · 标准"),
                                    ("speech", "语音"), ("none", "不处理")])
                    } else {
                        Text("不适用").foregroundStyle(.secondary)
                    }
                }
                .frame(height: DecoderSettingsPanelMetrics.settingRowHeight)
                .protectsWorkspaceLogoPattern()
            }
            .padding(DecoderSettingsPanelMetrics.contentPadding)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .frame(height: DecoderSettingsPanelMetrics.contentHeight, alignment: .topLeading)
        } label: { Text("编码设置").font(.headline) }
        .disabled(model.busy)
    }

    private var destination: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: DecoderSettingsPanelMetrics.rowSpacing) {
                HStack {
                    Text("输出文件夹").foregroundStyle(.secondary)
                    Spacer()
                    Button("选择文件夹…", action: model.chooseFolder).disabled(model.busy)
                        .protectsWorkspaceLogoPattern()
                }
                .protectsWorkspaceLogoPattern()
                Text(model.folder?.path ?? "与源文件相同的文件夹")
                    .font(.footnote).foregroundStyle(.secondary).lineLimit(2)
                    .truncationMode(.middle).textSelection(.enabled)
                Spacer(minLength: 8)
                HStack {
                    if model.folder != nil {
                        Button("使用源文件夹") { model.folder = nil }.disabled(model.busy)
                    }
                    Spacer(minLength: 0)
                    Button("打开输出文件夹") {
                        if let folder = model.outputFolder { NSWorkspace.shared.open(folder) }
                    }.disabled(model.outputFolder == nil)
                    .protectsWorkspaceLogoPattern()
                }
                .protectsWorkspaceLogoPattern()
            }
            .buttonStyle(.bordered).controlSize(.regular)
            .padding(DecoderSettingsPanelMetrics.contentPadding)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .frame(height: DecoderSettingsPanelMetrics.contentHeight, alignment: .topLeading)
        } label: { Text("保存位置").font(.headline) }
    }

    private var queue: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                if model.items.isEmpty {
                    Button(action: model.chooseFiles) {
                        Text("点击选择，或拖入 ADM BWF、多声道 WAV、Atmos、MXF 文件")
                            .foregroundStyle(.secondary)
                            .protectsWorkspaceLogoPattern()
                            .frame(maxWidth: .infinity, minHeight: 160)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).disabled(model.busy)
                }
                ForEach(model.items) { item in
                    HStack(spacing: 12) {
                        Image(systemName: item.output == nil ? "waveform" : "checkmark.circle.fill")
                            .foregroundStyle(item.output == nil ? Color.secondary : .green)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(item.url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                            Text(item.status).font(.footnote).foregroundStyle(.secondary)
                            if item.progress > 0 && item.progress < 1 { ProgressView(value: item.progress) }
                        }
                        Spacer(minLength: 8)
                        if let output = item.output {
                            Button { addToPlaylist(output) } label: { Image(systemName: "text.badge.plus") }
                                .help("加入播放列表")
                            Button { NSWorkspace.shared.activateFileViewerSelecting([output]) } label: {
                                Image(systemName: "folder")
                            }.help("在 Finder 中显示")
                        }
                        Button {
                            model.items.removeAll { $0.id == item.id }
                        } label: { Image(systemName: "xmark") }
                        .disabled(model.busy).help("移除")
                    }
                    .padding(8)
                    .protectsWorkspaceLogoPattern()
                }
                HStack {
                    Button("添加文件…", action: model.chooseFiles)
                    Button("清空队列") { model.items.removeAll() }.disabled(model.items.isEmpty)
                    Spacer()
                    Text(model.format.subtitle).font(.footnote).foregroundStyle(.secondary)
                }
                .disabled(model.busy)
                .protectsWorkspaceLogoPattern()
            }
            .padding(8)
            .frame(maxWidth: .infinity, minHeight: 180, alignment: .topLeading)
            .workspaceLogoPatternBackground(page: .admRendering)
        } label: { Text("处理队列").font(.headline) }
        .modifier(FileImportDropTarget(title: "编码队列", enabled: !model.busy,
            itemCounts: model.$items.map(\.count).eraseToAnyPublisher(), accept: { providers in
                guard !model.busy else { return false }
                Task { @MainActor in model.add(await FileImportDrop.urls(from: providers)) }
                return !providers.isEmpty
            }))
    }
}
