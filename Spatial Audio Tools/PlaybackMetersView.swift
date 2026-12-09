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
        if player.isAC4AJOC { return nil }
        return nil
    }

    private var ac4AJOCSelection: Binding<ADMEngineMenuOption> {
        Binding(get: {
            player.objectRenderer == .macindecodeAC4 ? .macindecodeAC4 : .dolbyAJOC
        }, set: { choice in
            player.objectRenderer = choice == .macindecodeAC4 ? .macindecodeAC4 : .dolbyAJOC
        })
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
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                meterEngineControl
                meterLayoutControl
                outputControl
                ac4PresentationControl
            }
            VStack(alignment: .leading, spacing: 6) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) { meterEngineControl; meterLayoutControl }
                    VStack(alignment: .leading, spacing: 6) { meterEngineControl; meterLayoutControl }
                }
                outputControl
                ac4PresentationControl
            }
        }
        .font(.callout)
        .controlSize(.small)
      }
    }

    private var meterEngineControl: some View {
        HStack(spacing: 6) {
            Text("电平引擎").fixedSize()
            if player.isAC4 {
                if player.isAC4AJOC {
                    TrailingMenuPicker(title: "AC-4 ADM 解码引擎", selection: ac4AJOCSelection,
                                       items: ADMEngineMenuOption.allCases.map { ($0, $0.rawValue) },
                                       disabledValues: Set(ADMEngineMenuOption.allCases.filter { !$0.isAC4Engine }))
                        .fixedSize()
                        .help("选择 AC-4 A-JOC 解码引擎。")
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
                        Text(engine == .dolbyReferencePlayer ? "杜比参考播放器" : engine.title).tag(engine)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .fixedSize()
                .help("扬声器渲染引擎：Dolby Reference Player、OpenJOC、Cavernize。")
                .disabled(player.isADMBWF)
            }
        }
        .foregroundStyle(player.isADMBWF ? Color.secondary : Color.primary)
        .fixedSize(horizontal: true, vertical: false)
    }

    @ViewBuilder private var meterLayoutControl: some View {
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
    }

    @ViewBuilder private var outputControl: some View {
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
                if player.isADMBWF {
                    Text(PlaybackAudioOutput.admBWF.rawValue).foregroundStyle(.secondary)
                } else if player.channelAudioInfo?.channels == 2 {
                    outputBadge("立体声直通", selected: true)
                } else {
                    Picker("音频输出", selection: $player.audioOutput) {
                        ForEach(PlaybackAudioOutput.allCases) { option in
                            Text(option == .admBWF ? "跟随 ADM BWF" : option.rawValue).tag(option)
                        }
                    }
                    .labelsHidden()
                    .accessibilityLabel("音频输出")
                    .help(player.audioOutput.helpText)
                    .fixedSize()
                }
            }
            .fixedSize(horizontal: true, vertical: false)
            .foregroundStyle(player.isADMBWF ? Color.secondary : Color.primary)
            .fixedSize(horizontal: true, vertical: false)
        }
    }

    @ViewBuilder private var ac4PresentationControl: some View {
        Group {
            if player.isAC4 {
                Button {
                    ac4PresentationSettingsPresented.toggle()
                } label: {
                    Label("呈现 \(player.activeAC4PresentationIndex + 1)",
                          systemImage: player.isAC4AJOC ? "cube.transparent" : "waveform")
                }
                .fixedSize()
                .help(player.isAC4AJOC
                      ? "L3/L4 从 A-JOC 解出独立对象 PCM，并读取 OAMD 位置数据。"
                      : player.isAC4IMS
                        ? "选择 AC-4 IMS 呈现；使用 Dolby AC-4 IMS 解出 2.0 PCM。"
                        : player.isAC4ChannelBased
                          ? "选择 AC-4 声道型 呈现；使用 Dolby Reference Player 解出对应的多声道 PCM。"
                        : "选择一个 AC-4 呈现。")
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
        }
    }

    @ViewBuilder private var roomControls: some View {
        if !mode360RA && player.supportsFilmRoomSelection {
            HStack(spacing: 8) {
                Label("房间预设", systemImage: "hifispeaker")
                    .foregroundStyle(.secondary)
                    .fixedSize()
                Picker("房间预设", selection: $player.filmRoomPreset) {
                    ForEach(FilmRoomPreset.available, id: \.self) { room in
                        Text(room.displayName).tag(room)
                    }
                }
                .labelsHidden()
                .fixedSize()
                .help("实验性功能，在系统耳机或内建扬声器混音器上应用预设。切换时从当前进度重新起播。")
                Text(player.playing ? player.filmRoomResult.label : "播放时检查是否生效")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }
            .font(.callout)
            .controlSize(.small)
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
            VStack(alignment: .leading, spacing: 8) {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: 12) {
                        configurationBar
                        Spacer(minLength: 8)
                        clearPeaksButton
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        configurationBar
                        clearPeaksButton.frame(maxWidth: .infinity, alignment: .trailing)
                    }
                }
                roomControls
                GeometryReader { viewport in
                    ScrollView(.horizontal, showsIndicators: false) {
                        meterSurface(width: max(surfaceWidth, viewport.size.width))
                    }
                }
                .frame(height: meterHeight + 138)
            }
            .padding(.top, 8)
        }
        .font(.callout.weight(.medium))
    }

    private var clearPeaksButton: some View {
        Button(action: { player.clearMeterPeaks(for360RA: mode360RA) }) {
            Label("清除峰值", systemImage: "arrow.counterclockwise")
        }
        .controlSize(.small)
        .fixedSize()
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
            Text(title).font(.caption.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.9)
            content().frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 12)
        .padding(.horizontal, 14)
        .frame(width: width)
        .background(WorkspacePanelSurface(fallback: Color(nsColor: .controlBackgroundColor).opacity(0.82), cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
            .allowsHitTesting(false))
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
