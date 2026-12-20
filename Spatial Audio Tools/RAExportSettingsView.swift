import SwiftUI
import AppKit

struct RAExportSettingsView: View {
    @ObservedObject var model: RADecoderModel

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private enum Section: String, CaseIterable {
        case decoder = "解码设置", destination = "保存位置", output = "导出选项"
    }
    @State private var collapsed = Set(Section.allCases)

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
        guard let sourceFolder = sourceFolders.first else { return "分别保存在各源文件夹" }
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
        return model.exportLocation == .besideSource && sourceFolders.count > 1
            ? "打开列表中第一个任务对应的输出文件夹。"
            : "打开当前输出文件夹。"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("解码与输出设置").font(.headline).accessibilityAddTraits(.isHeader)
                Spacer()
                let allCollapsed = collapsed.count == Section.allCases.count
                Button(allCollapsed ? "全部展开" : "全部折叠") {
                    withAnimation(atmosDecodeDisclosureAnimation(reduceMotion: reduceMotion)) {
                        collapsed = allCollapsed ? [] : Set(Section.allCases)
                    }
                }
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 0), spacing: 12, alignment: .top), count: 3),
                      alignment: .leading, spacing: 12) {
                ForEach(Section.allCases, id: \.self) { section in
                    VStack(alignment: .leading, spacing: 0) {
                        AtmosDecodeDisclosureButton(title: section.rawValue, isExpanded: !collapsed.contains(section)) {
                            if !collapsed.insert(section).inserted { collapsed.remove(section) }
                        }
                        DecodeDisclosureBody(expanded: !collapsed.contains(section)) {
                            AtmosDecodeCardDivider()
                            Group {
                                switch section {
                                case .decoder: decodingSettings
                                case .destination: destinationSettings
                                case .output: exportSettings
                                }
                            }
                            .disabled(model.isProcessing)
                        }
                    }
                    .atmosDecodeCard()
                }
            }
            if !model.isProcessing, model.pendingCount + model.failedCount > 0,
               let reason = model.startBlockReason {
                Label(reason, systemImage: "info.circle").foregroundStyle(.secondary)
            }
        }
    }

    private var decodingSettings: some View {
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
                if model.format == .audioVivid {
                    Text("AVS3 Audio").foregroundStyle(.secondary)
                } else {
                    Picker("解码引擎", selection: $model.mpegHEngine) {
                        ForEach(MPEGHEngine.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }.labelsHidden().disabled(model.isProcessing)
                }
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

    }

    private var destinationSettings: some View {
        VStack(alignment: .leading, spacing: DecoderSettingsPanelMetrics.rowSpacing) {
            Picker("保存位置", selection: $model.exportLocation) {
                ForEach(RAExportLocation.allCases) { Text($0.rawValue).tag($0) }
            }
            .labelsHidden().pickerStyle(.segmented)
            HStack {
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

    }

    private var exportSettings: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 8) {
                VStack(alignment: .leading, spacing: 6) {
                    Toggle("多声道 WAV", isOn: Binding(
                        get: { model.exportLayouts.contains(.multichannel) },
                        set: model.setMultichannelOutput))
                    .frame(height: 24, alignment: .leading)
                    Toggle("音频对象", isOn: Binding(
                        get: { model.exportLayouts.contains(.objects) },
                        set: model.setObjectOutput))
                        .disabled(model.format == .audioVivid && model.speakerLayout.objectCount == 0)
                        .help("将每个对象保存为单声道 WAV，360RA 同时导出空间轨迹。")
                        .frame(height: 24, alignment: .leading)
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
                .fixedSize(horizontal: true, vertical: false)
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
