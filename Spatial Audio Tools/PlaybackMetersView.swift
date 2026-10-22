import SwiftUI
import Combine

struct DolbyPlaybackMetersView: View {
    @ObservedObject var player: PlaybackModel
    var showLayoutGuide: () -> Void
    @SceneStorage("dolbyPlayback.meterExpanded") private var expanded = true
    var body: some View {
        PlaybackMetersView(player: player, mode360RA: false, expanded: $expanded, showLayoutGuide: showLayoutGuide)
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
    var showLayoutGuide: () -> Void = {}
    @StateObject private var interaction = PlaybackInteraction()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var meterNames: [String] { player.meterNames(for360RA: mode360RA) }
    private var meterLayout: RenderLayout { player.meterLayout(for360RA: mode360RA) }
    private var sourceMatches: Bool { player.meterSourceMatches(for360RA: mode360RA) }
    var body: some View { monitor }
    private let meterHeight: CGFloat = 170
    private let channelWidth: CGFloat = 32
    private var channelPitch: CGFloat { channelWidth + 4 }
    @State private var layoutHelpPresented = false

    init(player: PlaybackModel, mode360RA: Bool, expanded: Binding<Bool>, showLayoutGuide: @escaping () -> Void = {}) {
        self.player = player
        self.mode360RA = mode360RA
        self._expanded = expanded
        self.showLayoutGuide = showLayoutGuide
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
                if player.isChannelAudio {
                    Text("普通播放 · FFmpeg").foregroundStyle(.secondary)
                } else if player.isAudioVivid {
                    Text("AV3A · AVS3").foregroundStyle(.secondary)
                } else {
                    Picker("渲染引擎", selection: $player.decoder) {
                        Text("Dolby Reference Player").tag(RenderEngine.dolbyReferencePlayer)
                        Text("Cavernize").tag(RenderEngine.cavernRenderer)
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .fixedSize(horizontal: true, vertical: false)
                    .frame(minWidth: 190, alignment: .leading)
                    .help("Dolby Reference Player / Cavernize")
                    .disabled(player.isADMBWF)
                }
            }
            .foregroundStyle(player.isADMBWF ? Color.secondary : Color.primary)
            .fixedSize(horizontal: true, vertical: false)
            if player.audioVividHasObjects {
                HStack(spacing: 5) {
                    Text("源声道").fixedSize()
                    Text(player.layout.name)
                        .foregroundStyle(.secondary)
                        .frame(width: 180, alignment: .leading)
                }
                .foregroundStyle(player.isADMBWF ? Color.secondary : Color.primary)
                .fixedSize(horizontal: true, vertical: false)
            } else {
                HStack(spacing: 5) {
                    Text("扬声器布局").fixedSize()
                    Picker("扬声器布局", selection: Binding(get: { meterLayout }, set: { player.layout = $0 })) {
                        ForEach(player.isADMBWF ? [meterLayout] : player.availableSpeakerLayouts) { Text($0.name).tag($0) }
                    }
                    .labelsHidden()
                    .disabled(player.isClassifyingInput)
                    .frame(width: player.isChannelAudio ? 180 : 68)
                    .disabled(player.isADMBWF || player.isChannelAudio)
                    layoutHelpButton
                }
                .foregroundStyle(player.isADMBWF ? Color.secondary : Color.primary)
                .fixedSize(horizontal: true, vertical: false)
            }
            if player.audioVividHasObjects {
                HStack(spacing: 6) {
                    Text("音频输出").fixedSize()
                    Text("源声道 · 立体声监听").foregroundStyle(.secondary).frame(width: 180, alignment: .leading)
                }
                .foregroundStyle(player.isADMBWF ? Color.secondary : Color.primary)
                .fixedSize(horizontal: true, vertical: false)
            } else {
                HStack(spacing: 6) {
                    Text("音频输出").fixedSize()
                    Button {
                        player.audioOutput = player.audioOutput == .speakerLayout ? .admBWF : .speakerLayout
                    } label: {
                        Text(player.isChannelAudio ? "跟随文件声道" : (player.isADMBWF ? PlaybackAudioOutput.admBWF.rawValue : player.audioOutput.rawValue)).frame(width: 130)
                    }
                    .accessibilityLabel("音频输出")
                    .accessibilityValue(player.isChannelAudio ? "跟随文件声道" : (player.isADMBWF ? PlaybackAudioOutput.admBWF.rawValue : player.audioOutput.rawValue))
                    .help("在扬声器布局与 ADM/对象声道之间切换；设备仍按当前硬件输出格式播放")
                    .disabled(player.isADMBWF || player.isChannelAudio)
                }
                .foregroundStyle(player.isADMBWF ? Color.secondary : Color.primary)
                .fixedSize(horizontal: true, vertical: false)
            }
            Spacer(minLength: 8)
        }
        .font(.callout)
        .controlSize(.small)
        .fixedSize(horizontal: false, vertical: true)
      }
    }

    private var layoutHelpButton: some View {
        Button { layoutHelpPresented.toggle() } label: {
            Image(systemName: "questionmark.circle")
                .frame(width: 24, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .help("什么是声道布局？")
        .accessibilityLabel("什么是声道布局？")
        .popover(isPresented: $layoutHelpPresented) {
            VStack(alignment: .leading, spacing: 10) {
                Text("什么是声道布局？").font(.headline)
                Text("声道布局决定空间音频解码后的扬声器声道数量与位置。数字依次表示地面声道、低频声道和高度声道。")
                Text("例如 9.1.6 表示 9 个地面声道、1 个低频声道和 6 个高度声道；5.1 表示 5 个地面声道和 1 个低频声道。")
                Text("电平表按所选布局显示；当前系统设备输出为立体声折叠，9.1.6 不会直接变成 16 个硬件输出声道。")
                    .foregroundStyle(.secondary)
                Button("查看各个扬声器布局长什么样？") {
                    layoutHelpPresented = false
                    showLayoutGuide()
                }
                .buttonStyle(.plain)
                .foregroundStyle(Color.accentColor)
            }
            .font(.callout)
            .padding(18)
            .frame(width: 320)
        }
    }

    private var speakerMeterWidth: CGFloat {
        // Scale, column spacing and the card's insets are the only margins.
        35 + 6 + CGFloat(meterNames.count) * channelPitch - 4 + 28
    }
    private var deviceMeterWidth: CGFloat { channelWidth * 2 + 4 + 28 }
    private let meterGap: CGFloat = 10
    private var surfaceWidth: CGFloat { speakerMeterWidth + meterGap + deviceMeterWidth }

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
                            .opacity(!mode360RA && !player.isADMBWF && !player.isSpeakerOnly && player.audioOutput == .admBWF ? 0.5 : 1)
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
            meterCard("输出电平表", width: speakerMeterWidth) {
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
