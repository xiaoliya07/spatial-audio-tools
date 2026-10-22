import SwiftUI

/// Speaker rendering and object-based ADM reconstruction share one export plan.
struct AtmosExportSettingsView: View {
  @ObservedObject var model: ConversionModel
  let chooseOutputFolder: () -> Void

  private var speakerMode: Bool { model.outputMode == .speakerLayout }
  private var admEngine: Binding<RenderEngine> {
    speakerMode ? $model.admEngine : $model.engine
  }

  private var allMonoChannelsSelected: Bool {
    model.layout.exportChannelNames.allSatisfy(model.monoChannelSelected)
  }

  private var exportToolbar: some View {
    HStack(spacing: 6) {
      Toggle(
        "多声道 \(model.speakerOutputExtension.uppercased())",
        isOn: Binding(get: { model.outputMultichannel }, set: { model.setMultichannelOutput($0) })
      )
      .help("将全部 \(model.layout.channels) 个扬声器声道保存到一个多声道文件")
      Toggle("ADM BWF", isOn: Binding(get: { model.outputADM }, set: { model.setADMOutput($0) }))
        .help("保留声音对象和空间元数据，重构为 ADM BWF 主文档")
      Spacer(minLength: 6)
      monoSelectionButton
    }
    .toggleStyle(ExportSelectionToggleStyle())
    .controlSize(.small)
    .font(.system(size: 11))
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  private var monoSelectionButton: some View {
    Button {
      model.selectAllMonoChannels(!allMonoChannelsSelected)
    } label: {
      Text(allMonoChannelsSelected ? "取消全选" : "全选")
        .lineLimit(1)
    }
    .buttonStyle(.bordered)
    .fixedSize()
    .help("全选时点击清空单声道；部分选择或未选择时点击全选")
    .accessibilityLabel(allMonoChannelsSelected ? "取消全选单声道" : "全选单声道")
    .accessibilityValue("已选 \(model.selectedMonoIndices.count)／\(model.layout.channels) 个声道")
  }

  var body: some View {
    HStack(alignment: .top, spacing: 20) {
      VStack(alignment: .leading, spacing: 16) {
        decodingSettings
        destinationSettings
      }
      .frame(maxWidth: .infinity, alignment: .topLeading)
      exportSettings
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }
  }

  private var decodingSettings: some View {
    GroupBox {
      VStack(alignment: .leading, spacing: 16) {
        if speakerMode {
          HStack(spacing: 12) {
            Text("扬声器布局")
            Spacer(minLength: 0)
            TrailingMenuPicker(title: "扬声器布局", selection: $model.layout,
                               items: model.availableLayouts.map { ($0, "\($0.name)（\($0.channels) 声道）") })
              .fixedSize()
          }
          HStack(spacing: 12) {
            Text("扬声器渲染引擎")
            Spacer(minLength: 0)
            TrailingMenuPicker(title: "扬声器渲染引擎", selection: $model.engine,
                               items: RenderEngine.speakerEngines.map { ($0, $0.title) })
              .fixedSize()
          }
        }
        HStack(spacing: 12) {
          Text("ADM BWF 重构引擎")
          Spacer(minLength: 0)
          TrailingMenuPicker(title: "ADM BWF 重构引擎", selection: admEngine,
                             items: RenderEngine.admEngines.map { ($0, $0.title) })
            .fixedSize()
        }
        if admEngine.wrappedValue == .dolbyJOC {
          Toggle("兼容模式", isOn: $model.dolbyResearchCompatibility)
            .toggleStyle(.switch)
            .help(
              ADMVisualizationEngine.dolby.help
                + "兼容模式仅允许已知 codecdatae 差异；无法映射的 renderer trim 仍会明确报告，不回退到其他引擎。")
        }
      }
      .padding(8).frame(maxWidth: .infinity, alignment: .leading)
    } label: {
      Text("解码设置").font(.headline)
    }
    .disabled(model.isBusy || model.canCancelRender)
  }

  private var exportSettings: some View {
    GroupBox {
      VStack(alignment: .leading, spacing: 14) {
        if speakerMode {
          exportToolbar
          AtmosExportChannelGrid(model: model)
          if !model.validOutputSelection {
            Label("至少选择一个导出选项。", systemImage: "exclamationmark.triangle")
              .foregroundStyle(.secondary)
          }
          if model.outputMultichannel && model.speakerOutputExtension == "caf" {
            Text("当前 OpenJOC 布局的多声道文件使用 CAF；单声道文件仍为 WAV。")
              .font(.footnote).foregroundStyle(.secondary)
          }
        }
        if let input = model.inputURL {
          Text("每首导出 \(model.plannedExportURLs(for: input).count) 个文件")
            .font(.footnote).foregroundStyle(.secondary)
        }
      }
      .padding(8).frame(maxWidth: .infinity, alignment: .leading)
      .disabled(model.isBusy || model.canCancelRender)
    } label: {
      Text("导出选项").font(.headline)
    }
  }

  private var destinationSettings: some View {
    GroupBox {
      VStack(alignment: .leading, spacing: 10) {
        HStack {
          Text("输出文件夹").foregroundStyle(.secondary)
          Spacer(minLength: 8)
          Button("选择文件夹…", action: chooseOutputFolder)
            .disabled(model.isBusy || model.canCancelRender)
        }
        Text(model.outputFolderURL?.path ?? "请选择输出文件夹")
          .font(.footnote).foregroundStyle(.secondary)
          .lineLimit(2).truncationMode(.middle).textSelection(.enabled)
      }
      .padding(8).frame(maxWidth: .infinity, alignment: .leading)
    } label: {
      Text("保存位置").font(.headline)
    }
  }
}
