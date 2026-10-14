import SwiftUI
import Combine

struct PlaybackView: View {
    @ObservedObject var player: PlaybackModel
    var exportCurrentFile: (URL) -> Void = { _ in }
    var showLayoutGuide: () -> Void = {}
    var active = true
    var mode360RA = false
    @Binding var objectMonitorFullscreen: Bool
    @StateObject private var interaction = PlaybackInteraction()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var playbackFocused: Bool
    var body: some View {
        GeometryReader { viewport in
            ScrollView {
              VStack(alignment: .leading, spacing: objectMonitorFullscreen ? 0 : 14) {
                  PlaybackSection(title: mode360RA ? "3D 扬声器监视器" : "3D 对象监视器", expanded: Binding(
                      get: { objectMonitorExpanded || objectMonitorFullscreen },
                      set: { objectMonitorExpanded = $0 }
                  ), fullscreen: objectMonitorFullscreen,
                  toggleFullscreen: { objectMonitorFullscreen.toggle() }) {
                      if mode360RA {
                          RAPlaybackMonitorView(player: player, fullscreen: objectMonitorFullscreen)
                              .frame(height: objectMonitorFullscreen ? max(320, viewport.size.height - 28) : nil)
                      } else {
                        PlaybackObjectMonitorView(state: player.objectMonitor, renderer: $player.objectRenderer,
                                                dolbyResearchCompatibility: $player.dolbyResearchCompatibility,
                                                directADM: player.isADMBWF,
                                                active: active && (objectMonitorExpanded || objectMonitorFullscreen),
                                                fullscreen: objectMonitorFullscreen)
                          .frame(height: objectMonitorFullscreen ? max(320, viewport.size.height - 28) : nil)
                      }
                  }
                  .font(.callout.weight(.medium))
                  monitor
                      .frame(height: objectMonitorFullscreen ? 0 : nil)
                      .opacity(objectMonitorFullscreen ? 0 : 1)
                      .clipped()
                      .allowsHitTesting(!objectMonitorFullscreen)
                      .accessibilityHidden(objectMonitorFullscreen)
              }
              .padding(.trailing, 2)
          }
        .defaultScrollAnchor(.top)
        .scrollDisabled(objectMonitorFullscreen)
        }
        .focusable()
        .focusEffectDisabled()
        .focused($playbackFocused)
        .onAppear { playbackFocused = true }

    }
    private let meterHeight: CGFloat = 170
    private let channelWidth: CGFloat = 32
    private var channelPitch: CGFloat { channelWidth + 4 }
    @State private var layoutHelpPresented = false
    @State private var meterExpanded = true
    @State private var objectMonitorExpanded = true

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
            .foregroundStyle(player.isADMBWF ? Color.secondary : Color.primary)
            .fixedSize(horizontal: true, vertical: false)
            HStack(spacing: 5) {
                Text("扬声器布局").fixedSize()
                Picker("扬声器布局", selection: Binding(get: { player.meterLayout }, set: { player.layout = $0 })) {
                    ForEach(player.isADMBWF ? [player.meterLayout] : RenderLayout.supported) { Text($0.name).tag($0) }
                }
                .labelsHidden()
                .frame(width: 68)
                .disabled(player.isADMBWF)
                layoutHelpButton
            }
            .foregroundStyle(player.isADMBWF ? Color.secondary : Color.primary)
            .fixedSize(horizontal: true, vertical: false)
            HStack(spacing: 6) {
                Text("音频输出").fixedSize()
                Button {
                    player.audioOutput = player.audioOutput == .speakerLayout ? .admBWF : .speakerLayout
                } label: {
                    Text(player.isADMBWF ? PlaybackAudioOutput.admBWF.rawValue : player.audioOutput.rawValue).frame(width: 130)
                }
                .accessibilityLabel("音频输出")
                .accessibilityValue(player.isADMBWF ? PlaybackAudioOutput.admBWF.rawValue : player.audioOutput.rawValue)
                .help("跟随 ADM BWF 或跟随扬声器布局")
                .disabled(player.isADMBWF)
            }
            .foregroundStyle(player.isADMBWF ? Color.secondary : Color.primary)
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
                Text("声道布局决定 Dolby Atmos 解码后的扬声器声道数量与位置。数字依次表示地面声道、低频声道和高度声道。")
                Text("例如 9.1.6 表示 9 个地面声道、1 个低频声道和 6 个高度声道；5.1 表示 5 个地面声道和 1 个低频声道。")
                Text("电平表按所选布局显示，当前系统设备使用立体声折叠监听。")
                    .foregroundStyle(.secondary)
                Button("查看各个扬声器布局长什么样？") {
                    layoutHelpPresented = false
                    showLayoutGuide()
                }
                .buttonStyle(.plain)
                .foregroundStyle(.blue)
            }
            .font(.callout)
            .padding(18)
            .frame(width: 320)
        }
    }

    private var speakerMeterWidth: CGFloat {
        // Scale, column spacing and the card's insets are the only margins.
        35 + 6 + CGFloat(player.meterNames.count) * channelPitch - 4 + 28
    }
    private var deviceMeterWidth: CGFloat { channelWidth * 2 + 4 + 28 }
    private let meterGap: CGFloat = 10
    private var surfaceWidth: CGFloat { speakerMeterWidth + meterGap + deviceMeterWidth }

    private var monitor: some View {
        PlaybackSection(title: "电平表", expanded: $meterExpanded) {
            GeometryReader { viewport in
                VStack(spacing: 8) {
                    HStack(spacing: 10) {
                        ScrollView(.horizontal, showsIndicators: false) {
                            configurationBar
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        Button("清除峰值", action: player.clearPeaks)
                            .controlSize(.small).fixedSize()
                    }
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .frame(height: 28)
                    ScrollView(.horizontal, showsIndicators: false) {
                        meterSurface(width: max(surfaceWidth, viewport.size.width))
                            .opacity(!player.isADMBWF && player.audioOutput == .admBWF ? 0.5 : 1)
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
                        HStack(spacing: 4) {
                            ForEach(Array(player.meterNames.enumerated()), id: \.offset) { index, name in channel(index, name) }
                        }
                        selectionRow(soloMode: true)
                        selectionRow(soloMode: false)
                    }
                }
            }
            meterCard("设备输出电平表", width: deviceMeterWidth) {
                VStack(spacing: 4) {
                    HStack(spacing: 4) {
                        outputChannel(0, "左")
                        outputChannel(1, "右")
                    }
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
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.82), in: RoundedRectangle(cornerRadius: 12))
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
    private func channel(_ index: Int, _ name: String) -> some View {
        let peak = player.levels.indices.contains(index) ? player.levels[index] : 0
        let held = player.heldPeaks.indices.contains(index) ? player.heldPeaks[index] : 0
        let db = peak > 0 ? max(-60, 20 * log10(peak)) : -60
        let heldDB = held > 0 ? max(-60, 20 * log10(held)) : -60
        let enabled = player.channelEnabled(index)
        return VStack(spacing: 4) {
            RoundedRectangle(cornerRadius: 3).fill(player.alarms.contains(index) ? Color.red : Color.red.opacity(0.2))
                .frame(width: 16, height: 10).accessibilityLabel("\(name) 过载 \(player.alarms.contains(index) ? "是" : "否")")
            ZStack(alignment: .bottom) {
                meterColors.opacity(enabled ? 0.22 : 0.06)
                meterColors.opacity(enabled ? 1 : 0.18).mask(alignment: .bottom) {
                    Rectangle().frame(height: CGFloat(max(0, min(1, (db + 60) / 60))) * meterHeight)
                }
                Rectangle().fill(enabled ? Color.secondary.opacity(0.85) : Color.secondary.opacity(0.25)).frame(height: 2)
                    .offset(y: -CGFloat(max(0, min(1, (heldDB + 60) / 60))) * (meterHeight - 2))
            }.frame(width: 16, height: meterHeight).clipShape(RoundedRectangle(cornerRadius: 3))
                .accessibilityLabel("\(name) 电平 \(db) dBFS")
            Text(name).font(.caption).foregroundStyle(.secondary)
        }.frame(width: channelWidth)
    }
    private func selectionRow(soloMode: Bool) -> some View {
        HStack(spacing: 4) {
            ForEach(player.meterNames.indices, id: \.self) { index in
                channelButton(soloMode ? "S" : "M", active: (soloMode ? player.solo : player.muted).contains(index), color: soloMode ? .yellow : .red) { player.toggle(index, soloMode: soloMode) }
                    .frame(width: channelWidth).disabled(!player.channelControlsAvailable(index))
            }
        }.contentShape(Rectangle())
        .highPriorityGesture(DragGesture(minimumDistance: 0).onChanged { value in
            let first = Int(value.startLocation.x / channelPitch)
            guard player.meterNames.indices.contains(first) else { return }
            if interaction.dragEnabled == nil { interaction.dragEnabled = !(soloMode ? player.solo : player.muted).contains(first); interaction.visited = [] }
            let current = min(max(Int(value.location.x / channelPitch), 0), player.meterNames.count - 1)
            for index in min(first, current)...max(first, current) where !interaction.visited.contains(index) {
                player.setChannel(index, soloMode: soloMode, enabled: interaction.dragEnabled!)
                interaction.visited.insert(index)
            }
        }.onEnded { _ in interaction.dragEnabled = nil; interaction.visited = [] })
    }

    private func outputChannel(_ index: Int, _ name: String) -> some View {
        let peak = player.outputLevels[index]
        let held = player.outputHeldPeaks[index]
        let enabled = !player.outputMuted.contains(index) && (player.outputSolo.isEmpty || player.outputSolo.contains(index))
        let db = peak > 0 ? max(-60, 20 * log10(peak)) : -60
        let heldDB = held > 0 ? max(-60, 20 * log10(held)) : -60
        return VStack(spacing: 4) {
            RoundedRectangle(cornerRadius: 3).fill(player.outputAlarms.contains(index) ? Color.red : Color.red.opacity(0.2))
                .frame(width: 16, height: 10)
            ZStack(alignment: .bottom) {
                meterColors.opacity(enabled ? 0.22 : 0.06)
                meterColors.opacity(enabled ? 1 : 0.18).mask(alignment: .bottom) {
                    Rectangle().frame(height: CGFloat(max(0, min(1, (db + 60) / 60))) * meterHeight)
                }
                Rectangle().fill(Color.secondary.opacity(0.85)).frame(height: 2)
                    .offset(y: -CGFloat(max(0, min(1, (heldDB + 60) / 60))) * (meterHeight - 2))
            }
            .frame(width: 16, height: meterHeight)
            .clipShape(RoundedRectangle(cornerRadius: 3))
            .accessibilityLabel("输出\(name) 电平 \(db) dBFS")
            Text(name).font(.caption).foregroundStyle(.secondary)
        }.frame(width: channelWidth)
    }

    private func outputSelectionRow(soloMode: Bool) -> some View {
        HStack(spacing: 4) {
            ForEach(0..<2, id: \.self) { index in
                channelButton(soloMode ? "S" : "M", active: (soloMode ? player.outputSolo : player.outputMuted).contains(index),
                              color: soloMode ? .yellow : .red) { player.toggleOutput(index, soloMode: soloMode) }
                    .frame(width: channelWidth)
            }
        }
        .contentShape(Rectangle())
        .highPriorityGesture(DragGesture(minimumDistance: 0).onChanged { value in
            let first = Int(value.startLocation.x / channelPitch)
            guard (0..<2).contains(first) else { return }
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

    private var meterColors: some View {
        VStack(spacing: 0) {
            Color.red.frame(height: meterHeight * 6 / 60)
            Color.yellow.frame(height: meterHeight * 14 / 60)
            Color.green
        }
    }
}

@MainActor
private final class PlaybackInteraction: ObservableObject {
    var dragEnabled: Bool?
    var visited: Set<Int> = []
}
