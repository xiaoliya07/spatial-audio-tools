import SwiftUI
import AppKit

enum DecoderSettingsPanelMetrics {
  static let settingRowHeight: CGFloat = 24
  static let rowSpacing: CGFloat = 10
  static let contentPadding: CGFloat = 8
  static let contentHeight = settingRowHeight * 3 + rowSpacing * 2 + contentPadding * 2
}

struct AtmosExportSettingsView: View {
  @ObservedObject var model: ConversionModel
  let chooseOutputFolder: () -> Void

  private var speakerMode: Bool {
    model.isAC4IMSInput || (!model.isAC4AJOCInput && model.outputMode == .speakerLayout)
  }
  private var admEngine: Binding<RenderEngine> {
    if model.isAC4AJOCInput { return .constant(.ac4AJOC) }
    return speakerMode ? $model.admEngine : $model.engine
  }
  private var speakerEngine: Binding<RenderEngine> {
    if model.isTrueHDInput { return .constant(.dolbyTrueHD) }
    if model.isAC4IMSInput { return .constant(.dolbyAC4IMS) }
    guard speakerMode, RenderEngine.speakerEngines.contains(model.engine) else {
      return .constant(.dolbyReferencePlayer)
    }
    return $model.engine
  }
    @AppStorage(OtherDecoders.storageKey) private var showsOtherDecoders = false

  private var speakerEngineOptions: [RenderEngine] {
    if model.isTrueHDInput || model.isAC4IMSInput { return model.availableSpeakerEngines }
    return RenderEngine.speakerOptions(showingOtherDecoders: showsOtherDecoders)
  }
  private var admMenuSelection: Binding<ADMEngineMenuOption> {
    Binding(get: {
      if model.isAC4Input { return model.ac4ADMEngine }
      if admEngine.wrappedValue == .dolbyJOC && model.dolbyResearchCompatibility {
        return .dolbyJOCCompatibility
      }
      return ADMEngineMenuOption.allCases.first(where: { !$0.isAC4Engine && $0.renderEngine == admEngine.wrappedValue }) ?? .dolbyJOC
    }, set: { choice in
      if choice.isAC4Engine { model.ac4ADMEngine = choice; return }
      admEngine.wrappedValue = choice.renderEngine
      if choice == .dolbyJOC { model.dolbyResearchCompatibility = false }
      if choice == .dolbyJOCCompatibility { model.dolbyResearchCompatibility = true }
    })
  }
  private var disabledADMMenuOptions: Set<ADMEngineMenuOption> {
    Set(ADMEngineMenuOption.allCases).subtracting(model.availableADMMenuOptions)
  }
  private var selectableLayoutNames: Set<String> {
    model.isAC4AJOCInput || !speakerMode ? [] : Set(model.availableLayouts.map(\.name))
  }
  private var layoutOptions: [RenderLayout] {
    model.availableLayouts.isEmpty && !model.isAC4AJOCInput
      ? RenderLayout.menuOptions
      : RenderLayout.menuOptions.map { option in
          model.availableLayouts.first(where: { $0.name == option.name }) ?? option
        }
  }
  private var layoutSelection: Binding<RenderLayout> {
    Binding(get: { model.layout }, set: { selected in
      guard selectableLayoutNames.contains(selected.name),
            let supported = model.availableLayouts.first(where: { $0.name == selected.name }) else { return }
      model.layout = supported
    })
  }

  private var allMonoChannelsSelected: Bool {
    model.layout.exportChannelNames.allSatisfy(model.monoChannelSelected)
  }

  private var exportToolbar: some View {
    VStack(alignment: .leading, spacing: 6) {
      Toggle(
        "多声道 \(model.speakerOutputExtension.uppercased())",
        isOn: Binding(get: { model.outputMultichannel }, set: { model.setMultichannelOutput($0) })
      )
      .help("将全部 \(model.layout.channels) 个扬声器声道保存到一个多声道文件")
      .protectsWorkspaceLogoPattern()
      Toggle("ADM BWF", isOn: Binding(get: { model.outputADM }, set: { model.setADMOutput($0) }))
        .disabled(model.isTrueHDInput)
        .help("导出重构对象 PCM 和 ADM 空间元数据；不保证符合 Dolby Atmos Master ADM Profile。兼容导出的原始 OAMD 控制另存，普通 ADM 渲染器不会自动应用。")
        .protectsWorkspaceLogoPattern()
      Toggle("全选", isOn: Binding(
        get: { allMonoChannelsSelected },
        set: { model.selectAllMonoChannels($0) }
      ))
      .help("选择或取消选择全部单声道")
      .protectsWorkspaceLogoPattern()
      channelLayerToggle("人耳层", elevated: false)
      channelLayerToggle("空中层", elevated: true)
    }
    .toggleStyle(ExportSelectionToggleStyle())
    .controlSize(.small)
    .font(.system(size: 11))
    .fixedSize(horizontal: true, vertical: false)
  }

  private func channelLayerToggle(_ title: String, elevated: Bool) -> some View {
    let heightNames: Set<String> = ["Ltf", "Rtf", "Ltm", "Rtm", "Ltr", "Rtr"]
    let channels = model.layout.exportChannelNames.filter {
      let ground = model.layout.name == "22.2" && ($0.hasPrefix("Bt") || $0.hasPrefix("LFE"))
      if title == "地面层" { return ground }
      if ground { return false }
      return (heightNames.contains($0) || $0.hasPrefix("Tp")) == elevated
    }
    return Toggle(title, isOn: Binding(
      get: { !channels.isEmpty && channels.allSatisfy(model.monoChannelSelected) },
      set: { selected in
        for channel in channels {
          model.setMonoChannel(channel, selected: selected)
        }
      }
    ))
    .disabled(channels.isEmpty)
    .help("选择或取消选择全部\(title)声道")
    .protectsWorkspaceLogoPattern()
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
  }

  private var decodingSettings: some View {
    GroupBox {
      VStack(alignment: .leading, spacing: DecoderSettingsPanelMetrics.rowSpacing) {
          HStack(spacing: 12) {
            Text("扬声器布局")
            Spacer(minLength: 0)
            TrailingMenuPicker(title: "扬声器布局", selection: layoutSelection,
                               items: layoutOptions.map { ($0, "\($0.name)（\($0.channels) 声道）") },
                               disabledValues: Set(layoutOptions.filter { !selectableLayoutNames.contains($0.name) }) )
              .fixedSize()
          }
          .frame(height: DecoderSettingsPanelMetrics.settingRowHeight)
          .protectsWorkspaceLogoPattern()
          HStack(spacing: 12) {
            Text("扬声器渲染引擎")
            Spacer(minLength: 0)
            TrailingMenuPicker(title: "扬声器渲染引擎", selection: speakerEngine,
                               items: speakerEngineOptions.map { ($0, $0.title) },
                               disabledValues: Set(speakerEngineOptions.filter {
                                 !speakerMode || !model.availableSpeakerEngines.contains($0)
                               }))
              .fixedSize()
          }
          .frame(height: DecoderSettingsPanelMetrics.settingRowHeight)
          .protectsWorkspaceLogoPattern()
        HStack(spacing: 12) {
          Text("ADM BWF 重构引擎")
          Spacer(minLength: 0)
          TrailingMenuPicker(title: "ADM BWF 重构引擎", selection: admMenuSelection,
                             items: ADMEngineMenuOption.menuOptions(showingOtherDecoders: showsOtherDecoders).map { ($0, $0.rawValue) },
                             disabledValues: disabledADMMenuOptions)
            .fixedSize()
        }
        .frame(height: DecoderSettingsPanelMetrics.settingRowHeight)
        .protectsWorkspaceLogoPattern()
      }
      .padding(DecoderSettingsPanelMetrics.contentPadding)
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      .frame(height: DecoderSettingsPanelMetrics.contentHeight, alignment: .topLeading)
    } label: {
      Text("解码设置").font(.headline)
    }
    .disabled(model.isBusy || model.canCancelRender)
  }

  private var exportSettings: some View {
    GroupBox {
      VStack(alignment: .leading, spacing: 14) {
        if model.isAC4IMSInput {
          Label("AC-4 IMS 使用 2.0 扬声器布局。",
                systemImage: "info.circle")
            .font(.footnote).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        } else if model.isAC4AJOCInput {
          Label(model.ac4ADMEngine == .dolbyAJOC
                ? "Dolby A-JOC 支持将 AC-4 L3/L4 导出为 ADM BWF。"
                : "MacindecodeAC4 将 AC-4 L3/L4 解码为 ADM BWF。",
                systemImage: "info.circle")
            .font(.footnote).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        } else if speakerMode {
          HStack(alignment: .top, spacing: 8) {
            exportToolbar
            AtmosExportChannelGrid(model: model)
              .protectsWorkspaceLogoPattern()
          }
          if model.hasRenderableAC4Queue && !model.canRenderAC4Queue {
            Label(model.blockReason ?? "AC-4 L3/L4 需要独立的 A-JOC ADM BWF 解码路径。",
                  systemImage: "info.circle")
              .font(.footnote)
              .foregroundStyle(.secondary)
              .fixedSize(horizontal: false, vertical: true)
          }
          if !model.validOutputSelection {
            Label("至少选择一个导出选项。", systemImage: "exclamationmark.triangle")
              .foregroundStyle(.secondary)
          }
          if model.outputMultichannel && model.speakerOutputExtension == "caf" {
            Text("当前 OpenJOC 布局的多声道文件使用 CAF；单声道文件仍为 WAV。")
              .font(.footnote).foregroundStyle(.secondary)
          }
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
      VStack(alignment: .leading, spacing: DecoderSettingsPanelMetrics.rowSpacing) {
        HStack {
          Text("输出文件夹").foregroundStyle(.secondary)
          Spacer(minLength: 8)
          Button("选择文件夹…", action: chooseOutputFolder)
            .disabled(model.isBusy || model.canCancelRender)
            .protectsWorkspaceLogoPattern()
        }
        .protectsWorkspaceLogoPattern()
        Text(model.outputFolderURL?.path ?? "请选择输出文件夹")
          .font(.footnote).foregroundStyle(.secondary)
          .lineLimit(2).truncationMode(.middle).textSelection(.enabled)
        Spacer(minLength: 8)
        HStack {
          Spacer(minLength: 0)
          Button("打开输出文件夹") {
            guard let folder = model.outputFolderURL else { return }
            NSWorkspace.shared.open(folder)
          }
          .disabled(model.outputFolderURL == nil || model.isBusy || model.canCancelRender)
          .protectsWorkspaceLogoPattern()
        }
        .protectsWorkspaceLogoPattern()
      }
      .padding(DecoderSettingsPanelMetrics.contentPadding)
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      .frame(height: DecoderSettingsPanelMetrics.contentHeight, alignment: .topLeading)
    } label: {
      Text("保存位置").font(.headline)
    }
  }
}
