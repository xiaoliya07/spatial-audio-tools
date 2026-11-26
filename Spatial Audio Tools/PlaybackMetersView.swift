import SwiftUI
import Combine

struct DolbyPlaybackMetersView: View {
    @ObservedObject var player: PlaybackModel
    @SceneStorage("dolbyPlayback.meterExpanded") private var expanded = true
    var body: some View {
        PlaybackMetersView(player: player, mode360RA: false, expanded: $expanded)
            .accessibilityIdentifier("dolbyPlaybackMeters")
    }
}

struct RAPlaybackMetersView: View {
    @ObservedObject var player: PlaybackModel
    @SceneStorage("raPlayback.meterExpanded") private var expanded = true
    var body: some View {
        PlaybackMetersView(player: player, mode360RA: true, expanded: $expanded)
            .accessibilityIdentifier("raPlaybackMeters")
    }
}

/// Shared drawing primitives; channel configuration and signal source are
/// explicitly scoped to the Dolby or 360RA module by the containing view.
private struct PlaybackMetersView: View {
    @ObservedObject var player: PlaybackModel
    let mode360RA: Bool
    @Binding var expanded: Bool
    @StateObject private var interaction = PlaybackInteraction()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var meterNames: [String] { player.meterNames(for360RA: mode360RA) }
    private var meterLayout: RenderLayout { player.meterLayout(for360RA: mode360RA) }
    private var sourceMatches: Bool { player.meterSourceMatches(for360RA: mode360RA) }
    var body: some View { monitor }
    private let meterHeight: CGFloat = 170
    private let channelWidth: CGFloat = 32
    private var channelPitch: CGFloat { channelWidth + 4 }
    @State private var ac4PresentationSettingsPresented = false

    private var fixedAC4Engine: RenderEngine? {
        if player.isAC4IMS { return .dolbyAC4IMS }
        if player.isAC4ChannelBased { return .dolbyReferencePlayer }
        if player.isAC4AJOC { return .ac4AJOC }
        return nil
    }

    private var ac4LayoutOptions: [RenderLayout] {
        if player.isAC4ChannelBased { return [meterLayout] }
        return RenderLayout.menuOptions.map { option in
            player.availableSpeakerLayouts.first(where: { $0.name == option.name }) ?? option
        }
    }

    private var ac4DisabledLayouts: Set<RenderLayout> {
        return Set(ac4LayoutOptions.filter { !player.isAC4IMS || $0.name != "2.0" })
    }

    private var ac4SpeakerLayoutControl: some View {
        HStack(spacing: 6) {
            Text("扬声器布局").fixedSize()
            TrailingMenuPicker(title: "扬声器布局",
                               selection: .constant((player.isAC4IMS || player.isAC4ChannelBased) ? meterLayout : player.layout),
                               items: ac4LayoutOptions.map { ($0, $0.name) },
                               disabledValues: ac4DisabledLayouts)
                .fixedSize()
                .help(player.isAC4IMS ? "AC-4 IMS 仅支持 2.0 扬声器布局。" : player.isAC4ChannelBased ? "声道型 AC-4 使用其呈现对应的固定扬声器布局。" : "AC-4 L3/L4 使用 ADM BWF 对象监视器。")
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    init(player: PlaybackModel, mode360RA: Bool, expanded: Binding<Bool>) {
        self.player = player
        self.mode360RA = mode360RA
        self._expanded = expanded
    }

    @ViewBuilder private var configurationBar: some View {
      if mode360RA {
        HStack(spacing: 8) {
            Text("渲染引擎").fixedSize()
            Text("MPEG-H · libmpegh").foregroundStyle(.secondary).fixedSize()
            Text("扬声器布局").fixedSize().padding(.leading, 8)
            Picker("360RA 播放布局", selection: $player.mpegHLayout) {
                ForEach(RASpeakerLayout.all) { Text($0.displayName).tag($0) }
            }.labelsHidden().fixedSize()
        }.font(.callout).controlSize(.small)
      } else {
        HStack(spacing: 10) {
            HStack(spacing: 6) {
                Text("渲染引擎").fixedSize()
                if player.isAC4 {
                    if player.isAC4AJOC {
                        TrailingMenuPicker(title: "AC-4 ADM 解码引擎", selection: .constant(.dolbyAJOC),
                                           items: ADMEngineMenuOption.allCases.map { ($0, $0.rawValue) },
                                           disabledValues: Set(ADMEngineMenuOption.allCases.filter { $0 != .dolbyAJOC }))
                            .fixedSize()
                            .help("AC-4 L3/L4 仅支持 Dolby A-JOC。")
                    } else if let fixedAC4Engine {
                        TrailingMenuPicker(title: "AC-4 解码引擎", selection: .constant(fixedAC4Engine),
                                           items: [fixedAC4Engine].map { ($0, $0.title) },
                                           disabledValues: [fixedAC4Engine])
                            .fixedSize()
                        .help("\(player.ac4PresentationRoute.formatTitle) 仅支持 \(fixedAC4Engine.title)。")
                    } else {
                        Text(player.ac4PresentationRoute.formatTitle).foregroundStyle(.secondary)
                    }
                } else if player.isChannelAudio {
                    Text("普通播放 · FFmpeg").foregroundStyle(.secondary)
                } else if player.isAudioVivid {
                    Text("AV3A · AVS3").foregroundStyle(.secondary)
                } else {
                    Picker("渲染引擎", selection: $player.decoder) {
                        ForEach(RenderEngine.speakerEngines, id: \.self) { engine in
                            Text(engine.title).tag(engine)
                        }
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                    .fixedSize()
                    .frame(minWidth: 190, alignment: .leading)
                    .help("扬声器渲染引擎：Dolby Reference Player、OpenJOC、Cavernize。")
                    .disabled(player.isADMBWF)
                }
            }
            .foregroundStyle(player.isADMBWF ? Color.secondary : Color.primary)
            .fixedSize(horizontal: true, vertical: false)
            if player.isAC4IMS {
                ac4SpeakerLayoutControl
                HStack(spacing: 5) {
                    Text("PCM 输出").fixedSize()
                    Text("2.0 · Dolby AC-4 IMS").foregroundStyle(.secondary)
                }
                .fixedSize(horizontal: true, vertical: false)
            } else if player.isAC4ChannelBased {
                ac4SpeakerLayoutControl
                HStack(spacing: 5) {
                    Text("PCM 输出").fixedSize()
                    Text("\(player.meterLayout.name) · \(player.meterNames.count) 声道").foregroundStyle(.secondary)
                }.fixedSize(horizontal: true, vertical: false)
            } else if player.audioVividHasObjects || player.isAC4AJOC {
                HStack(spacing: 5) {
                    Text("源声道").fixedSize()
                    Text(player.isAC4AJOC ? "A-JOC 对象 PCM" : player.layout.name)
                        .foregroundStyle(.secondary)
                        .frame(width: 180, alignment: .leading)
                }
                .foregroundStyle(player.isADMBWF ? Color.secondary : Color.primary)
                .fixedSize(horizontal: true, vertical: false)
                if player.isAC4AJOC { ac4SpeakerLayoutControl }
            } else if !player.isAC4 {
                HStack(spacing: 5) {
                    Text("扬声器布局").fixedSize()
                    Picker("扬声器布局", selection: Binding(get: { meterLayout }, set: { player.layout = $0 })) {
                    ForEach((player.isADMBWF || player.isAC4AJOC) ? [meterLayout] : player.availableSpeakerLayouts) { Text($0.name).tag($0) }
                    }
                    .labelsHidden()
                    .disabled(player.isClassifyingInput)
                    .frame(width: player.isChannelAudio ? 180 : 68)
                    .disabled(player.isADMBWF || player.isAC4AJOC || player.isChannelAudio)
                }
                .foregroundStyle(player.isADMBWF ? Color.secondary : Color.primary)
                .fixedSize(horizontal: true, vertical: false)
            }
            if player.audioVividHasObjects || player.isAC4AJOC {
                HStack(spacing: 6) {
                    Text("音频输出").fixedSize()
                    Text(player.isAC4AJOC ? "对象 PCM · 立体声监听" : "源声道 · 立体声监听")
                        .foregroundStyle(.secondary).frame(width: 180, alignment: .leading)
                }
                .foregroundStyle(player.isADMBWF ? Color.secondary : Color.primary)
                .fixedSize(horizontal: true, vertical: false)
            } else if !player.isAC4 {
                HStack(spacing: 6) {
                    Text("音频输出").fixedSize()
                    // 三个并排按钮，便于随时切换，不用展开菜单。
                    if player.isADMBWF {
                        Text(PlaybackAudioOutput.admBWF.rawValue).foregroundStyle(.secondary)
                    } else if player.channelAudioInfo?.channels == 2 {
                        outputBadge("立体声直通", selected: true)
                    } else {
                        outputButton(.atmosPassthrough, player: player)
                        outputButton(.speakerLayout, player: player)
                        outputButton(.admBWF, player: player)
                    }
                }
                .fixedSize(horizontal: true, vertical: false)
                .foregroundStyle(player.isADMBWF ? Color.secondary : Color.primary)
                .fixedSize(horizontal: true, vertical: false)
            }
            if player.isAC4 {
                Button {
                    ac4PresentationSettingsPresented.toggle()
                } label: {
                    Label("呈现 #\(player.activeAC4PresentationIndex + 1)",
                          systemImage: player.isAC4AJOC ? "cube.transparent" : "waveform")
                }
                .fixedSize()
                .help(player.isAC4AJOC
                      ? "L3/L4 从 A-JOC 解出独立对象 PCM，并读取 OAMD 位置数据。"
                      : player.isAC4IMS
                        ? "选择 AC-4 IMS presentation；使用 Dolby AC-4 IMS 解出 2.0 PCM。"
                        : player.isAC4ChannelBased
                          ? "选择 AC-4 声道型 presentation；使用 Dolby Reference Player 解出对应的多声道 PCM。"
                        : "选择一个 AC-4 presentation。")
                .popover(isPresented: $ac4PresentationSettingsPresented, arrowEdge: .bottom) {
                    AC4DecoderSettingsView(options: $player.ac4DecoderOptions,
                                           presentationLabels: player.ac4PresentationLabels,
                                           activeIndex: player.activeAC4PresentationIndex)
                }
                .accessibilityIdentifier("ac4AJocPresentationButton")
            }
            if player.isAC4 && !player.isAC4AJOC && !player.isAC4IMS && !player.isAC4ChannelBased {
                Label("\(player.ac4PresentationRoute.title) 解码尚未实现", systemImage: "info.circle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
        }
        .font(.system(size: NSFont.smallSystemFontSize))
        .controlSize(.small)
        .fixedSize(horizontal: false, vertical: true)
      }
    }

    private var speakerMeterWidth: CGFloat {
        // Scale, column spacing and the card's insets are the only margins.
        35 + 6 + CGFloat(meterNames.count) * channelPitch - 4 + 28
    }
    private var deviceMeterWidth: CGFloat { channelWidth * 2 + 4 + 28 }
    private let meterGap: CGFloat = 10
    private var surfaceWidth: CGFloat {
        speakerMeterWidth + (player.isADMBWF ? 0 : meterGap + deviceMeterWidth)
    }

    private var monitor: some View {
        PlaybackSection(title: "电平表", expanded: $expanded) {
            GeometryReader { viewport in
                VStack(spacing: 8) {
                    HStack(spacing: 10) {
                        ScrollView(.horizontal, showsIndicators: false) {
                            configurationBar
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        Button("清除峰值", action: { player.clearMeterPeaks(for360RA: mode360RA) })
                            .controlSize(.small).fixedSize()
                    }
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .frame(height: 28)
                    ScrollView(.horizontal, showsIndicators: false) {
                        meterSurface(width: max(surfaceWidth, viewport.size.width))
                            .opacity(!mode360RA && !player.isADMBWF && !player.isSpeakerOnly && (player.audioOutput == .admBWF || player.audioOutput == .atmosPassthrough) ? 0.5 : 1)
                            .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: player.audioOutput)
                    }
                }
            }
            .frame(height: meterHeight + 174)
            .padding(.top, 8)
        }
        .font(.callout.weight(.medium))
    }

    private func meterSurface(width: CGFloat) -> some View {
        HStack(alignment: .top, spacing: meterGap) {
            meterCard(player.isADMBWF ? "声床电平表" : "输出电平表", width: speakerMeterWidth) {
                HStack(alignment: .top, spacing: 6) {
                    meterScale
                    VStack(spacing: 4) {
                        PlaybackMeterBarsView(state: player.meters, names: meterNames,
                            enabled: meterNames.indices.map { !sourceMatches || player.channelEnabled($0) },
                            matches: sourceMatches, device: false, meterHeight: meterHeight, animates: !reduceMotion)
                        selectionRow(soloMode: true)
                        selectionRow(soloMode: false)
                    }
                }
            }
            if !player.isADMBWF {
                meterCard("设备输出电平表", width: deviceMeterWidth) {
                    VStack(spacing: 4) {
                        PlaybackMeterBarsView(state: player.meters, names: ["左", "右"],
                            enabled: (0..<2).map { !sourceMatches || (!player.outputMuted.contains($0) && (player.outputSolo.isEmpty || player.outputSolo.contains($0))) },
                            matches: sourceMatches, device: true, meterHeight: meterHeight, animates: !reduceMotion)
                        outputSelectionRow(soloMode: true)
                        outputSelectionRow(soloMode: false)
                    }
                }
            }
        }
        .frame(width: width, alignment: .center)
    }

    private func meterCard<Content: View>(_ title: String, width: CGFloat,
                                         @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.caption.weight(.medium)).lineLimit(1).minimumScaleFactor(0.9)
            content().frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 12)
        .padding(.horizontal, 14)
        .frame(width: width)
        .background(WorkspacePanelSurface(fallback: Color(nsColor: .controlBackgroundColor).opacity(0.82), cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.primary.opacity(0.18), lineWidth: 1))
    }

    private var meterScale: some View {
        VStack(spacing: 4) {
            Text("dBFS").font(.caption2).frame(height: 10)
            GeometryReader { geometry in
                ForEach([0, -6, -20, -40, -60], id: \.self) { db in
                    Text("\(db)").font(.caption2.monospacedDigit())
                        .frame(width: geometry.size.width, alignment: .trailing)
                        .position(x: geometry.size.width / 2,
                                  y: CGFloat(-db) / 60 * geometry.size.height)
                }
            }.frame(width: 35, height: meterHeight)
        }
    }
    /// 音频输出的单个切换按钮：选中态用高亮，点击走 switchOutput。
    @ViewBuilder
    private func outputButton(_ option: PlaybackAudioOutput, player: PlaybackModel) -> some View {
        let selected = player.audioOutput == option
        Button {
            player.audioOutput = option
        } label: {
            outputBadge(option.rawValue, selected: selected)
        }
        .buttonStyle(.plain)
        // 不再按音源类型禁用：直通把文件交给系统解码，任何音源都可用；
        // 另外两条路径在不适用的音源上由 switchOutput 自己给出提示，
        // 而不是让按钮变成点不动的灰块。
        .accessibilityLabel(option.rawValue)
        .help(option.helpText)
    }

    private func outputBadge(_ title: String, selected: Bool) -> some View {
        Text(title)
            .font(.caption.weight(selected ? .semibold : .regular))
            .foregroundStyle(selected ? Color.white : Color.secondary)
            .padding(.horizontal, 10)
            .frame(height: 26)
            .background {
                if selected {
                    Capsule().fill(Color.accentColor)
                } else {
                    Capsule().fill(.quaternary.opacity(0.35))
                }
            }
            .contentShape(Capsule())
    }

    private func selectionRow(soloMode: Bool) -> some View {
        HStack(spacing: 4) {
            ForEach(meterNames.indices, id: \.self) { index in
                channelButton(soloMode ? "S" : "M", active: (sourceMatches ? (soloMode ? player.solo : player.muted) : []).contains(index), color: soloMode ? .yellow : .red) { player.toggle(index, soloMode: soloMode) }
                    .frame(width: channelWidth).disabled(!sourceMatches || !player.channelControlsAvailable(index))
            }
        }.contentShape(Rectangle())
        .simultaneousGesture(DragGesture(minimumDistance: 4).onChanged { value in
            let first = Int(value.startLocation.x / channelPitch)
            guard sourceMatches, meterNames.indices.contains(first) else { return }
            if interaction.dragEnabled == nil { interaction.dragEnabled = !(sourceMatches ? (soloMode ? player.solo : player.muted) : []).contains(first); interaction.visited = [] }
            let current = min(max(Int(value.location.x / channelPitch), 0), meterNames.count - 1)
            for index in min(first, current)...max(first, current) where !interaction.visited.contains(index) {
                player.setChannel(index, soloMode: soloMode, enabled: interaction.dragEnabled!)
                interaction.visited.insert(index)
            }
        }.onEnded { _ in interaction.dragEnabled = nil; interaction.visited = [] })
    }

    private func outputSelectionRow(soloMode: Bool) -> some View {
        HStack(spacing: 4) {
            ForEach(0..<2, id: \.self) { index in
                channelButton(soloMode ? "S" : "M", active: sourceMatches && (soloMode ? player.outputSolo : player.outputMuted).contains(index),
                              color: soloMode ? .yellow : .red) { player.toggleOutput(index, soloMode: soloMode) }
                    .frame(width: channelWidth).disabled(!sourceMatches)
            }
        }
        .contentShape(Rectangle())
        .simultaneousGesture(DragGesture(minimumDistance: 4).onChanged { value in
            let first = Int(value.startLocation.x / channelPitch)
            guard sourceMatches, (0..<2).contains(first) else { return }
            if interaction.dragEnabled == nil {
                let selected = soloMode ? player.outputSolo : player.outputMuted
                interaction.dragEnabled = !selected.contains(first)
                interaction.visited = []
            }
            let current = min(max(Int(value.location.x / channelPitch), 0), 1)
            for index in min(first, current)...max(first, current) where !interaction.visited.contains(index) {
                player.setOutput(index, soloMode: soloMode, enabled: interaction.dragEnabled!)
                interaction.visited.insert(index)
            }
        }.onEnded { _ in
            interaction.dragEnabled = nil
            interaction.visited = []
        })
    }

    private func channelButton(_ title: String, active: Bool, color: Color,
                               action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.system(.body, design: .rounded).weight(.medium))
                .foregroundStyle(active ? Color.black : Color.secondary)
                .frame(width: 30, height: 24)
                .background(active ? color : Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 5))
        }
        .buttonStyle(.plain)
        .accessibilityValue(active ? "已启用" : "未启用")
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: active)
    }


}

@MainActor
private final class PlaybackInteraction: ObservableObject {
    var dragEnabled: Bool?
    var visited: Set<Int> = []
}
