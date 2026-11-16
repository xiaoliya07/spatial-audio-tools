import SwiftUI
import AppKit

struct RAExportSettingsView: View {
    @ObservedObject var model: RADecoderModel

    private var moduleLogoPage: WorkspacePage {
        model.format == .audioVivid ? .decodeAudioVivid : .decode360RA
    }

    private var allMonoSelected: Bool {
        model.speakerLayout.exportChannelPairs.flatMap { $0 }.allSatisfy(model.monoChannelSelected)
    }

    private var outputFolderDescription: String {
        if model.exportLocation == .custom {
            return model.customFolder?.path ?? "请选择输出文件夹"
        }

        let sourceFolders = Set(model.jobs.map {
            $0.inputURL.deletingLastPathComponent().standardizedFileURL.path
        })
        guard let sourceFolder = sourceFolders.first else { return "请选择输出文件夹" }
        return sourceFolders.count == 1 ? sourceFolder : "分别保存在各源文件夹"
    }

    private var outputFolderToOpen: URL? {
        if model.exportLocation == .custom { return model.customFolder }
        return model.jobs.first?.inputURL.deletingLastPathComponent()
    }

    private var outputFolderHelp: String {
        let sourceFolders = Set(model.jobs.map {
            $0.inputURL.deletingLastPathComponent().standardizedFileURL.path
        })
        return sourceFolders.count > 1
            ? "打开列表中第一个任务对应的输出文件夹。"
            : "打开当前输出文件夹。"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 20) {
                decodingSettings
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                destinationSettings
                    .frame(maxWidth: .infinity, alignment: .topLeading)
            }
            exportSettings
                .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .disabled(model.isProcessing)
    }

    private var decodingSettings: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: DecoderSettingsPanelMetrics.rowSpacing) {
                HStack(spacing: 12) {
                    Text("扬声器布局")
                    Spacer(minLength: 0)
                    if model.format == .audioVivid {
                        if !model.renderableJobs.isEmpty, model.isWaitingForSourceLayout {
                            Text("正在读取源结构…").foregroundStyle(.secondary)
                        } else if !model.renderableJobs.isEmpty, model.availableLayouts.isEmpty {
                            Text("源结构不一致，请分批解码").foregroundStyle(.secondary)
                                .help("Audio Vivid 对象声道按源结构保留；队列中声床／对象声道结构不一致，请分批处理。")
                        } else {
                            TrailingMenuPicker(title: "扬声器布局", selection: $model.speakerLayout,
                                items: model.availableLayouts.map {
                                    ($0, "\($0.title)（\($0.channelLabels.count - $0.objectCount) 声道）")
                                })
                                .fixedSize()
                        }
                    } else {
                        TrailingMenuPicker(title: "扬声器布局", selection: $model.speakerLayout,
                            items: model.availableLayouts.map {
                                let title = $0.cicp == 17 || $0.cicp == 18
                                    ? "\($0.title) · CICP \($0.cicp)" : $0.title
                                return ($0, "\(title)（\($0.channelLabels.count) 声道）")
                            })
                            .fixedSize()
                            .help(model.speakerLayout.cicp == 17 || model.speakerLayout.cicp == 18
                                ? "此 MPEG-H 布局的六个高度声道为前左、前右、前中（TpFC）、后左、后右和顶中（TpC）；不含左右高度中置（Ltm／Rtm）。"
                                : "选择 MPEG-H CICP 扬声器布局")
                    }
                }
                .frame(height: DecoderSettingsPanelMetrics.settingRowHeight)
                .protectsWorkspaceLogoPattern()
                if model.format == .audioVivid {
                    HStack(spacing: 12) {
                        Text("包含的音频对象")
                        Spacer(minLength: 0)
                        Text(model.availableLayouts.isEmpty ? "—" : "\(model.speakerLayout.objectCount)")
                            .foregroundStyle(.secondary)
                    }
                    .frame(height: DecoderSettingsPanelMetrics.settingRowHeight)
                    .protectsWorkspaceLogoPattern()
                }
                HStack(spacing: 12) {
                    Text("解码引擎")
                    Spacer(minLength: 0)
                    Text(model.format == .audioVivid ? "AVS3 Audio" : "libmpegh")
                        .foregroundStyle(.secondary)
                }
                .frame(height: DecoderSettingsPanelMetrics.settingRowHeight)
                .protectsWorkspaceLogoPattern()
                if model.format != .audioVivid {
                    HStack(spacing: 12) {
                        Text("并行解码")
                        Spacer(minLength: 0)
                        Stepper("\(model.workerCount) 个文件", value: $model.workerCount, in: 1...4)
                            .fixedSize()
                    }
                    .frame(height: DecoderSettingsPanelMetrics.settingRowHeight)
                    .protectsWorkspaceLogoPattern()
                }
            }
            .padding(DecoderSettingsPanelMetrics.contentPadding)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .frame(height: DecoderSettingsPanelMetrics.contentHeight, alignment: .topLeading)
        } label: { Text("解码设置").font(.headline) }
    }

    private var destinationSettings: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: DecoderSettingsPanelMetrics.rowSpacing) {
                HStack {
                    Text("输出文件夹").foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    Button("选择文件夹…", action: model.chooseCustomFolder)
                        .protectsWorkspaceLogoPattern()
                }
                .protectsWorkspaceLogoPattern()
                Text(outputFolderDescription)
                    .font(.footnote).foregroundStyle(.secondary)
                    .lineLimit(2).truncationMode(.middle).textSelection(.enabled)
                Spacer(minLength: 8)
                HStack {
                    Spacer(minLength: 0)
                    Button("打开输出文件夹") {
                        guard let folder = outputFolderToOpen else { return }
                        NSWorkspace.shared.open(folder)
                    }
                    .help(outputFolderHelp)
                    .disabled(outputFolderToOpen == nil)
                    .protectsWorkspaceLogoPattern()
                }
                .protectsWorkspaceLogoPattern()
            }
            .padding(DecoderSettingsPanelMetrics.contentPadding)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .frame(height: DecoderSettingsPanelMetrics.contentHeight, alignment: .topLeading)
        } label: { Text("保存位置").font(.headline) }
    }

    private var exportSettings: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .top, spacing: 28) {
                    VStack(alignment: .leading, spacing: 6) {
                        Toggle("多声道 WAV", isOn: Binding(
                            get: { model.exportLayouts.contains(.multichannel) },
                            set: model.setMultichannelOutput))
                        .frame(height: 24, alignment: .leading)
                        if model.format == .audioVivid {
                            Toggle("音频对象", isOn: Binding(
                                get: { model.exportLayouts.contains(.objects) },
                                set: { model.setObjectOutput($0) }))
                                .disabled(model.speakerLayout.objectCount == 0)
                                .frame(height: 24, alignment: .leading)
                        }
                        Toggle("全选", isOn: Binding(
                            get: { allMonoSelected },
                            set: { model.selectAllMonoChannels($0) }))
                            .help("选择或取消选择全部单声道")
                            .frame(height: 24, alignment: .leading)
                        if model.format != .audioVivid {
                            channelLayerToggle("地面层")
                                .frame(height: 24, alignment: .leading)
                        }
                        channelLayerToggle("人耳层")
                            .frame(height: 24, alignment: .leading)
                        channelLayerToggle("空中层")
                            .frame(height: 24, alignment: .leading)
                    }
                    .toggleStyle(ExportSelectionToggleStyle())
                    .controlSize(.small).font(.system(size: 11))
                    .frame(width: 104, alignment: .leading)
                    .protectsWorkspaceLogoPattern()
                    if model.format == .audioVivid, model.availableLayouts.isEmpty {
                        Text("导入音频后显示声床声道").foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, minHeight: 110, alignment: .topLeading)
                    } else {
                        ScrollView(.horizontal) {
                            SpeakerExportChannelGrid(pairs: model.speakerLayout.exportChannelPairs,
                                disabled: model.isProcessing, isSelected: model.monoChannelSelected,
                                setSelected: { model.setMonoChannel($0, selected: $1) },
                                displayName: channelDisplayName,
                                template: model.format == .audioVivid ? .audioVivid
                                    : (usesGroundLayer ? .mpegH22Point2 : .mpegH),
                                layoutCICP: model.format == .mpegH ? model.speakerLayout.cicp : nil)
                        }
                        .protectsWorkspaceLogoPattern()
                    }
                }
                if !model.validOutputSelection {
                    Label("至少选择一个导出选项。", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.secondary)
                }
            }
            .padding(8).frame(maxWidth: .infinity, alignment: .leading)
        } label: { Text("导出选项").font(.headline) }
    }

    private var usesGroundLayer: Bool {
        model.format == .mpegH && model.speakerLayout.cicp == 13
    }

    private func channelDisplayName(_ name: String) -> String {
        if model.format == .mpegH && model.speakerLayout.cicp == 15 {
            if name == "LFE2" { return "LFE1" }
            if name == "LFE3" { return "LFE2" }
        }
        if model.format == .mpegH && model.speakerLayout.cicp == 20 {
            if name == "SiL_screen" { return "FLc" }
            if name == "SiR_screen" { return "RLc" }
        }
        let cicpNames = [
            "FL": "L", "FR": "R", "FC": "C", "BL": "Ls", "BR": "Rs",
            "BLc": "Lrs", "BRc": "Rrs", "SiL_screen": "Lc", "SiR_screen": "Rc"
        ]
        if let label = cicpNames[name] { return label }
        if name == "LFE1" {
            let lfeChannels = model.speakerLayout.exportChannelPairs.flatMap { $0 }
                .filter { $0.hasPrefix("LFE") }
            if lfeChannels.count == 1 { return "LFE" }
        }
        return name
    }

    private func channelLayerToggle(_ title: String) -> some View {
        let heightNames: Set<String> = ["Ltf", "Rtf", "Ltm", "Rtm", "Ltr", "Rtr"]
        let channels = model.speakerLayout.exportChannelPairs.flatMap { $0 }.filter {
            let displayName = model.speakerLayout.exportDisplayName($0)
            if usesGroundLayer && ($0.hasPrefix("Bt") || $0.hasPrefix("LFE")) {
                return title == "地面层"
            }
            let elevated = heightNames.contains(displayName) || displayName.hasPrefix("Tp")
            return title == (elevated ? "空中层" : "人耳层")
        }
        return Toggle(title, isOn: Binding(
            get: { !channels.isEmpty && channels.allSatisfy(model.monoChannelSelected) },
            set: { selected in
                for channel in channels {
                    model.setMonoChannel(channel, selected: selected)
                }
            }))
            .disabled(channels.isEmpty)
            .help("选择或取消选择全部\(title)声道")
            .protectsWorkspaceLogoPattern()
    }
}
