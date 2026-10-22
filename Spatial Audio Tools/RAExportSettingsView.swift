import SwiftUI

struct RAExportSettingsView: View {
    @ObservedObject var model: RADecoderModel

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
            VStack(alignment: .leading, spacing: 16) {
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
                            items: model.availableLayouts.map { ($0, "\($0.title)（\($0.channelLabels.count) 声道）") })
                            .fixedSize()
                    }
                }
                if model.format == .audioVivid {
                    HStack(spacing: 12) {
                        Text("包含的音频对象")
                        Spacer(minLength: 0)
                        Text(model.availableLayouts.isEmpty ? "—" : "\(model.speakerLayout.objectCount)")
                            .foregroundStyle(.secondary)
                    }
                }
                HStack(spacing: 12) {
                    Text("解码引擎")
                    Spacer(minLength: 0)
                    Text(model.format == .audioVivid ? "AVS3 Audio" : "MPEG-H 3D Audio")
                        .foregroundStyle(.secondary)
                }
                if model.format != .audioVivid {
                    HStack(spacing: 12) {
                        Text("并行解码")
                        Spacer(minLength: 0)
                        Stepper("\(model.workerCount) 个文件", value: $model.workerCount, in: 1...4)
                            .fixedSize()
                    }
                }
            }
            .padding(8).frame(maxWidth: .infinity, alignment: .leading)
        } label: { Text("解码设置").font(.headline) }
    }

    private var destinationSettings: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("输出文件夹").foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    Button("选择文件夹…", action: model.chooseCustomFolder)
                }
                Text(outputFolderDescription)
                    .font(.footnote).foregroundStyle(.secondary)
                    .lineLimit(2).truncationMode(.middle).textSelection(.enabled)
            }
            .padding(8).frame(maxWidth: .infinity, alignment: .leading)
        } label: { Text("保存位置").font(.headline) }
    }

    private var exportSettings: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 6) {
                    Toggle("多声道 WAV", isOn: Binding(
                        get: { model.exportLayouts.contains(.multichannel) },
                        set: model.setMultichannelOutput))
                    if model.format == .audioVivid {
                        Toggle("音频对象", isOn: Binding(
                            get: { model.exportLayouts.contains(.objects) },
                            set: { model.setObjectOutput($0) }))
                            .disabled(model.speakerLayout.objectCount == 0)
                    }
                    Spacer(minLength: 6)
                    Button(allMonoSelected ? "取消全选" : "全选") {
                        model.selectAllMonoChannels(!allMonoSelected)
                    }
                    .buttonStyle(.bordered).fixedSize()
                    .accessibilityLabel(allMonoSelected ? "取消全选单声道" : "全选单声道")
                }
                .toggleStyle(ExportSelectionToggleStyle())
                .controlSize(.small).font(.system(size: 11))
                if model.format == .audioVivid, model.availableLayouts.isEmpty {
                    Text("导入音频后显示声床声道").foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: 110, alignment: .topLeading)
                } else {
                    ScrollView(.horizontal) {
                        SpeakerExportChannelGrid(pairs: model.speakerLayout.exportChannelPairs,
                            disabled: model.isProcessing, isSelected: model.monoChannelSelected,
                            setSelected: { model.setMonoChannel($0, selected: $1) },
                            displayName: model.speakerLayout.exportDisplayName,
                            groundColumnCount: model.format == .audioVivid ? 3 : 2,
                            fixedAtmosLayout: model.format == .audioVivid,
                            layered22Point2: model.format == .mpegH && model.speakerLayout.cicp == 13)
                    }
                }
                if !model.validOutputSelection {
                    Label("至少选择一个导出选项。", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.secondary)
                }
                Text("每首导出 \(model.format == .audioVivid && model.availableLayouts.isEmpty ? 0 : (model.exportLayouts.contains(.multichannel) ? 1 : 0) + model.selectedMonoIndices.count + model.selectedObjectIndices.count) 个文件")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            .padding(8).frame(maxWidth: .infinity, alignment: .leading)
        } label: { Text("导出选项").font(.headline) }
    }
}
