import SwiftUI
import Combine

struct DolbyPlaybackMetersView: View {
    @ObservedObject var player: PlaybackModel
    var body: some View {
        PlaybackMetersView(player: player, mode360RA: false)
            .accessibilityIdentifier("dolbyPlaybackMeters")
    }
}

struct RAPlaybackMetersView: View {
    @ObservedObject var player: PlaybackModel
    var body: some View {
        PlaybackMetersView(player: player, mode360RA: true)
            .accessibilityIdentifier("raPlaybackMeters")
    }
}

struct DolbyPlaybackMeterOptionsView: View {
    @ObservedObject var player: PlaybackModel

    var body: some View {
        PlaybackMetersView(player: player, mode360RA: false, optionsOnly: true)
    }
}

/// Shared drawing primitives; channel configuration and signal source are
/// explicitly scoped to the Dolby or 360RA module by the containing view.
private struct PlaybackMetersView: View {
    @ObservedObject var player: PlaybackModel
    let mode360RA: Bool
    let optionsOnly: Bool
    private var meterNames: [String] { player.meterNames(for360RA: mode360RA) }
    private var meterLayout: RenderLayout { player.meterLayout(for360RA: mode360RA) }
    private var sourceMatches: Bool { player.meterSourceMatches(for360RA: mode360RA) }
    var body: some View { monitor }

    private var fixedAC4Engine: RenderEngine? {
        if player.isAC4IMS { return .dolbyAC4IMS }
        if player.isAC4ChannelBased { return .dolbyReferencePlayer }
        if player.isAC4AJOC { return nil }
        return nil
    }

    private var ac4AJOCSelection: Binding<ADMEngineMenuOption> {
        Binding(get: {
            player.ac4ObjectRenderer == .macindecodeAC4 ? .macindecodeAC4 : .dolbyAJOC
        }, set: { choice in
            player.ac4ObjectRenderer = choice == .macindecodeAC4 ? .macindecodeAC4 : .dolbyAJOC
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
        MonitorSettingField("扬声器布局") {
            Picker("扬声器布局", selection: .constant((player.isAC4IMS || player.isAC4ChannelBased) ? meterLayout : player.layout)) {
                ForEach(ac4LayoutOptions, id: \.self) { option in
                    Text(option.name).tag(option).disabled(ac4DisabledLayouts.contains(option))
                }
            }
            .labelsHidden()
        }
    }

    init(player: PlaybackModel, mode360RA: Bool, optionsOnly: Bool = false) {
        self.player = player
        self.mode360RA = mode360RA
        self.optionsOnly = optionsOnly
    }

    @ViewBuilder private var configurationBar: some View {
        meterEngineControl
        meterLayoutControl
    }

    private var meterEngineControl: some View {
        MonitorSettingField("电平引擎") {
            if player.isAC4 {
                if player.isAC4AJOC {
                    Picker("电平引擎", selection: ac4AJOCSelection) {
                        ForEach(ADMEngineMenuOption.allCases.filter(\.isAC4Engine)) { option in
                            Text(option.rawValue.replacingOccurrences(of: "Dolby", with: "杜比")).tag(option)
                        }
                    }
                    .labelsHidden()
                } else if let fixedAC4Engine {
                    Text(fixedAC4Engine.title).foregroundStyle(.secondary)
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

                .help("扬声器渲染引擎：Dolby Reference Player、OpenJOC、Cavernize。")
                .disabled(player.isADMBWF)
            }
        }
        .foregroundStyle(player.isADMBWF ? Color.secondary : Color.primary)

    }

    @ViewBuilder private var meterLayoutControl: some View {
        if player.isAC4IMS {
            ac4SpeakerLayoutControl
            MonitorSettingField("PCM 输出") {
                Text("2.0 · Dolby AC-4 IMS").foregroundStyle(.secondary)
            }

        } else if player.isAC4ChannelBased {
            ac4SpeakerLayoutControl
            MonitorSettingField("PCM 输出") {
                Text("\(player.meterLayout.name) · \(player.meterNames.count) 声道").foregroundStyle(.secondary)
            }
        } else if player.audioVividHasObjects || player.isAC4AJOC {
            MonitorSettingField("源声道") {
                Text(player.isAC4AJOC ? "A-JOC 对象 PCM" : player.layout.name)
                    .foregroundStyle(.secondary)

            }
            .foregroundStyle(player.isADMBWF ? Color.secondary : Color.primary)

            if player.isAC4AJOC { ac4SpeakerLayoutControl }
        } else if !player.isAC4 {
            MonitorSettingField("扬声器布局") {
                Picker("扬声器布局", selection: Binding(get: { meterLayout }, set: { player.layout = $0 })) {
                ForEach((player.isADMBWF || player.isAC4AJOC) ? [meterLayout] : player.availableSpeakerLayouts) { Text($0.name).tag($0) }
                }
                .labelsHidden()
                .disabled(player.isClassifyingInput)

                .disabled(player.isADMBWF || player.isAC4AJOC || player.isChannelAudio)
            }
            .foregroundStyle(player.isADMBWF ? Color.secondary : Color.primary)

        }
    }

    private var monitor: some View {
        Group {
            if optionsOnly {
                VStack(alignment: .leading, spacing: 10) {
                    configurationBar
                    clearPeaksButton
                }
                .pickerStyle(.menu)
                .font(.callout)
                .controlSize(.small)
            } else {
                meterRows
                .font(.callout.weight(.medium))
            }
        }
    }

    private var clearPeaksButton: some View {
        Button(action: { player.clearMeterPeaks(for360RA: mode360RA) }) {
            Label("清除峰值", systemImage: "arrow.counterclockwise")
        }
        .controlSize(.small)
        .fixedSize()
    }

    private var meterRows: some View {
        PlaybackMeterBarsView(state: player.meters, names: meterNames,
                enabled: meterNames.indices.map { !sourceMatches || player.channelEnabled($0) },
                matches: sourceMatches, device: false,
                muted: sourceMatches ? player.muted : [], solo: sourceMatches ? player.solo : [],
                controlsDisabled: Set(meterNames.indices.filter { !player.channelControlsAvailable($0) }),
                controlsEnabled: sourceMatches,
                onMute: { player.toggle($0, soloMode: false) },
                onSolo: { player.toggle($0, soloMode: true) },
                speakerPositions: player.isMPEGH ? player.mpegHLayout.speakerPositions : meterLayout.vividSpeakerPositions)
    }

}

struct PlaybackOutputOptions: View {
    @ObservedObject var player: PlaybackModel
    @State private var ac4PresentationSettingsPresented = false

    var body: some View {
        HStack(spacing: 8) {
            accessories
            outputSelector
        }
    }

    @ViewBuilder private var accessories: some View {
        if player.supportsFilmRoomSelection {
            roomControls
        }
        ac4PresentationControl
    }

    private var outputSelector: some View {
        let selection = Binding(
            get: { Self.outputs.firstIndex(of: player.audioOutput) ?? 1 },
            set: { player.audioOutput = Self.outputs[$0] }
        )
        let enabled = [player.supportsAtmosPassthrough, !player.isADMBWF,
                       !player.isChannelAudio && !player.isMPEGH]
        let help = ["仅 E-AC-3 JOC 支持直通。", Self.outputs[1].helpText, Self.outputs[2].helpText]
        return Group {
            if #available(macOS 26.0, *) {
                PlaybackOutputCapsule(selection: selection, outputs: Self.outputs, enabled: enabled, help: help)
            } else {
                WorkspaceModePicker(
                    selection: selection, labels: Self.outputs.map { $0.title }, toolTips: help,
                    accessibilityLabel: "音频输出", identifier: "playbackOutputModePicker",
                    enabledSegments: enabled, compact: true
                )
            }
        }
        .frame(width: 300, height: 28)
    }

    private static let outputs: [PlaybackAudioOutput] = [.atmosPassthrough, .speakerLayout, .admBWF]

    @ViewBuilder private var ac4PresentationControl: some View {
        Group {
            if player.isAC4 {
                let labels = player.ac4PresentationLabels
                let index = player.activeAC4PresentationIndex
                Button("形式 \(index + 1)") {
                    ac4PresentationSettingsPresented.toggle()
                }
                .fixedSize()
                .help(player.isAC4AJOC
                      ? "L3/L4 从 A-JOC 解出独立对象 PCM，并读取 OAMD 位置数据。"
                      : player.isAC4IMS
                        ? "选择 AC-4 IMS 形式；使用 Dolby AC-4 IMS 解出 2.0 PCM。"
                        : player.isAC4ChannelBased
                          ? "选择 AC-4 声道型 形式；使用 Dolby Reference Player 解出对应的多声道 PCM。"
                        : "选择一个 AC-4 形式。")
                .popover(isPresented: $ac4PresentationSettingsPresented, arrowEdge: .bottom) {
                    AC4DecoderSettingsView(options: $player.ac4DecoderOptions,
                                           presentationLabels: labels,
                                           activeIndex: player.activeAC4PresentationIndex,
                                           file: player.file)
                }
                .accessibilityIdentifier("ac4AJocPresentationButton")
            }
        }
    }

    private var roomControls: some View {
        HStack(spacing: 4) {
            Text("房间预设")
            Picker("房间预设", selection: $player.filmRoomPreset) {
                ForEach(FilmRoomPreset.available, id: \.self) { room in
                    Text(room.displayName).tag(room)
                }
            }
            .labelsHidden()
        }
        .fixedSize()
        .help(player.playing ? player.filmRoomResult.label : "播放时检查是否生效")
    }

}

@available(macOS 26.0, *)
private struct PlaybackOutputCapsule: View {
    @Binding var selection: Int
    let outputs: [PlaybackAudioOutput]
    let enabled: [Bool]
    let help: [String]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @GestureState private var dragX: CGFloat?

    var body: some View {
        GeometryReader { geometry in
            let segmentWidth = geometry.size.width / CGFloat(outputs.count)
            let center = segmentWidth * (CGFloat(selection) + 0.5)
            let position = dragX.map {
                min(max($0, segmentWidth / 2), geometry.size.width - segmentWidth / 2)
            } ?? center
            HStack(spacing: 0) {
                ForEach(outputs.indices, id: \.self) { index in
                    Button {
                        selection = index
                    } label: {
                        Text(outputs[index].title)
                            .lineLimit(1)
                            .font(.system(size: 12, weight: .medium))
                            .frame(width: segmentWidth, height: geometry.size.height)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!enabled[index])
                    .accessibilityAddTraits(selection == index ? .isSelected : [])
                    .help(help[index])
                }
            }
            .background(alignment: .leading) {
                Color.clear
                    .frame(width: segmentWidth - 4, height: geometry.size.height - 4)
                    .glassEffect(.regular, in: Capsule())
                    .offset(x: position - segmentWidth / 2 + 2)
                    .animation(reduceMotion || dragX != nil ? nil : .smooth(duration: 0.26), value: position)
                    .allowsHitTesting(false)
            }
            .background(.primary.opacity(0.08), in: Capsule())
            .contentShape(Capsule())
            .simultaneousGesture(
                DragGesture(minimumDistance: 5)
                    .updating($dragX) { value, location, _ in
                        guard abs(value.startLocation.x - center) <= segmentWidth / 2 else { return }
                        location = center + value.translation.width
                    }
                    .onEnded { value in
                        guard abs(value.startLocation.x - center) <= segmentWidth / 2 else { return }
                        let x = center + value.translation.width
                        let index = Int(max(0, min(x / segmentWidth, CGFloat(outputs.count - 1))))
                        if enabled[index] { selection = index }
                    }
            )
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("音频输出")
        .accessibilityIdentifier("playbackOutputModePicker")
    }
}
