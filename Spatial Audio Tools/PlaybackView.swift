import SwiftUI
import Combine
import UniformTypeIdentifiers

struct PlaybackView: View {
    @ObservedObject var player: PlaybackModel
    var exportCurrentFile: (URL) -> Void = { _ in }
    var showLibrary: Bool = true
    var showTransport: Bool = true
    @StateObject private var interaction = PlaybackInteraction()
    @FocusState private var playbackFocused: Bool
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack(spacing: 10) {
                    Picker("引擎", selection: $player.decoder) {
                        Text("Dolby Reference Player").tag(RenderEngine.dolbyReferencePlayer)
                        Text("Cavernize").tag(RenderEngine.cavernRenderer)
                    }
                    .pickerStyle(.menu)
                    .frame(width: 220, alignment: .leading)
                    .help("Dolby Reference Player / Cavernize")
                    .disabled(player.playing)
                    Picker("布局", selection: $player.layout) {
                        ForEach(RenderLayout.supported) { Text($0.name).tag($0) }
                    }.frame(width: 180).disabled(player.playing)
                    Spacer(minLength: 12)
                    Button("去导出", systemImage: "square.and.arrow.up") {
                        if let file = player.file { exportCurrentFile(file) }
                    }
                    .disabled(player.file == nil)
                    Button("清除过载", action: player.clearAlarms)
                    Button("清除峰值", action: player.clearPeaks)
                }
                if showLibrary { librarySection }
                /*
                    HStack {
                        Text("歌曲列表").font(.headline)
                        Spacer()
                    }
                    if player.files.isEmpty {
                        Button(action: player.chooseFile) {
                            Label("点击或拖入音频文件与文件夹", systemImage: "plus.circle")
                                .frame(maxWidth: .infinity, minHeight: 100).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                    ScrollView {
                        LazyVStack(spacing: 4) {
                            ForEach(player.files, id: \.self) { url in
                                HStack {
                                    Button { player.select(url) } label: {
                                        HStack {
                                        Group {
                                            if let image = player.artwork[url] { Image(nsImage: image).resizable().scaledToFill() }
                                            else { Image(systemName: "music.note") }
                                        }.frame(width: 48, height: 48).clipShape(RoundedRectangle(cornerRadius: 7))
                                        Text(url.lastPathComponent).lineLimit(1)
                                        Spacer()
                                        if player.file == url { Text("当前歌曲").font(.caption).foregroundStyle(.secondary) }
                                        }.padding(10)
                                    }.buttonStyle(.plain)
                                    Button { player.remove(url) } label: {
                                        Image(systemName: "trash").frame(width: 30, height: 30)
                                    }
                                    .buttonStyle(.plain)
                                    .foregroundStyle(.secondary)
                                    .help("从播放列表移除，不删除文件")
                                }
                                .background(player.file == url ? Color.accentColor.opacity(0.12) : Color.secondary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
                            }
                        }
                    }.frame(maxHeight: 115)
                .padding(12)
                .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(.secondary.opacity(0.5), style: StrokeStyle(lineWidth: 1.5, dash: [7, 5])))
                .onDrop(of: [.fileURL], isTargeted: nil) { providers in
                    for provider in providers {
                        _ = provider.loadObject(ofClass: URL.self) { url, _ in
                            if let url { Task { @MainActor in player.addFiles([url]) } }
                        }
                    }
                    return !providers.isEmpty
                } */
                if showTransport { VStack(spacing: 8) {
                    Slider(value: Binding(get: { interaction.scrubbing ? interaction.position : player.elapsed }, set: { interaction.position = $0 }), in: 0...max(1, player.duration), onEditingChanged: { editing in
                        if editing { interaction.position = player.elapsed; interaction.scrubbing = true }
                        else { interaction.scrubbing = false; player.seek(to: interaction.position) }
                    }).disabled(player.duration <= 0)
                        .accessibilityLabel("播放进度")
                    HStack {
                        Text(time(player.elapsed)).monospacedDigit()
                        Spacer()
                        Button(player.playing ? (player.paused ? "继续" : "暂停") : "播放", systemImage: player.playing && !player.paused ? "pause.fill" : "play.fill") {
                            if player.playing { player.pause() } else { player.play() }
                        }.disabled(player.file == nil)
                        Button("停止", systemImage: "stop.fill", action: player.stop).disabled(!player.playing)
                        Spacer()
                        Text(player.duration > 0 ? time(player.duration) : "--:--").monospacedDigit()
                    }
                    HStack(spacing: 8) {
                        if player.isDecoding {
                            ProgressView().controlSize(.small)
                            Text("解码中 \(Int(player.decodeProgress * 100))%")
                                .monospacedDigit()
                        }
                        Text(player.status).lineLimit(2).textSelection(.enabled)
                    }.font(.footnote).foregroundStyle(.secondary)
                } }
                monitor
                Text("当前系统设备立体声折叠监听 · M 静音 / S 独奏（可多选，静音优先）· 电平：折叠前的输入峰值 dBFS")
                    .font(.footnote).foregroundStyle(.secondary)
            }.padding(4)
        }
        .focusable()
        .focusEffectDisabled()
        .focused($playbackFocused)
        .onAppear { playbackFocused = true }
        .onKeyPress(.space) {
            guard player.file != nil else { return .ignored }
            if player.playing { player.pause() } else { player.play() }
            return .handled
        }
    }
    private var librarySection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("歌曲列表").font(.headline)
                Spacer()
            }
            if player.files.isEmpty {
                Button(action: player.chooseFile) {
                    Label("点击或拖入音频文件与文件夹", systemImage: "plus.circle")
                        .frame(maxWidth: .infinity, minHeight: 100)
                }.buttonStyle(.plain)
            }
            ScrollView {
                LazyVStack(spacing: 4) {
                    ForEach(player.files, id: \.self) { url in
                        HStack {
                            Button { player.select(url) } label: {
                                HStack {
                                    if let image = player.artwork[url] { Image(nsImage: image).resizable().scaledToFill() }
                                    else { Image(systemName: "music.note") }
                                    Text(url.lastPathComponent).lineLimit(1)
                                    Spacer()
                                }.padding(10)
                            }.buttonStyle(.plain)
                            Button { player.remove(url) } label: { Image(systemName: "trash").frame(width: 30, height: 30) }
                                .buttonStyle(.plain).foregroundStyle(.secondary)
                        }
                        .background(player.file == url ? Color.accentColor.opacity(0.12) : Color.secondary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
                    }
                }
            }.frame(maxHeight: 115)
        }
        .padding(12)
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(.secondary.opacity(0.5), style: StrokeStyle(lineWidth: 1.5, dash: [7, 5])))
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            for provider in providers {
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    if let url { Task { @MainActor in player.addFiles([url]) } }
                }
            }
            return !providers.isEmpty
        }
    }
    private func time(_ seconds: Double) -> String {
        let value = seconds.isFinite ? max(0, Int(seconds)) : 0
        return String(format: "%02d:%02d", value / 60, value % 60)
    }
    private var monitor: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(alignment: .top, spacing: 4) {
                    VStack(spacing: 6) {
                        Text("dBFS").font(.caption2).frame(height: 10)
                        GeometryReader { geometry in
                            ForEach([0, -5, -10, -15, -20, -30, -40, -50, -60], id: \.self) { db in
                                Text("\(db)").font(.caption.monospacedDigit())
                                    .frame(width: geometry.size.width, alignment: .trailing)
                                    .position(x: geometry.size.width / 2,
                                              y: CGFloat(-db) / 60 * geometry.size.height)
                            }
                        }.frame(width: 35, height: 220)
                    }
                    VStack(spacing: 6) {
                        HStack(spacing: 4) {
                            ForEach(Array(player.names.enumerated()), id: \.offset) { index, name in channel(index, name) }
                        }
                        selectionRow(soloMode: true)
                        selectionRow(soloMode: false)
                    }
                    Divider().frame(height: 275).padding(.horizontal, 8)
                    VStack(spacing: 6) {
                        HStack(spacing: 4) {
                            outputChannel(0, "左")
                            outputChannel(1, "右")
                        }
                        outputSelectionRow(soloMode: true)
                        outputSelectionRow(soloMode: false)
                    }
                }
                .padding(.vertical, 8)
                .padding(.horizontal, 18)
                // Keep the border on the content-sized surface so it reaches past the
                // final output channel instead of ending at the scroll viewport.
                .background(Color(nsColor: .controlBackgroundColor).opacity(0.82), in: RoundedRectangle(cornerRadius: 16))
                .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Color.primary.opacity(0.22), lineWidth: 1))
        }
    }
    private func channel(_ index: Int, _ name: String) -> some View {
        let peak = player.levels.indices.contains(index) ? player.levels[index] : 0
        let held = player.heldPeaks.indices.contains(index) ? player.heldPeaks[index] : 0
        let db = peak > 0 ? max(-60, 20 * log10(peak)) : -60
        let heldDB = held > 0 ? max(-60, 20 * log10(held)) : -60
        let enabled = !player.muted.contains(index) && (player.solo.isEmpty || player.solo.contains(index))
        return VStack(spacing: 6) {
            RoundedRectangle(cornerRadius: 3).fill(player.alarms.contains(index) ? Color.red : Color.red.opacity(0.2))
                .frame(width: 16, height: 10).accessibilityLabel("\(name) 过载 \(player.alarms.contains(index) ? "是" : "否")")
            ZStack(alignment: .bottom) {
                meterColors.opacity(enabled ? 0.22 : 0.06)
                meterColors.opacity(enabled ? 1 : 0.18).mask(alignment: .bottom) {
                    Rectangle().frame(height: CGFloat(max(0, min(1, (db + 60) / 60))) * 220)
                }
                Rectangle().fill(enabled ? Color.secondary.opacity(0.85) : Color.secondary.opacity(0.25)).frame(height: 2)
                    .offset(y: -CGFloat(max(0, min(1, (heldDB + 60) / 60))) * 218)
            }.frame(width: 16, height: 220).clipShape(RoundedRectangle(cornerRadius: 3))
                .accessibilityLabel("\(name) 电平 \(db) dBFS")
            Text(name).font(.caption).foregroundStyle(.secondary)
        }.frame(width: 34)
    }
    private func selectionRow(soloMode: Bool) -> some View {
        HStack(spacing: 4) {
            ForEach(player.names.indices, id: \.self) { index in
                channelButton(soloMode ? "S" : "M", active: (soloMode ? player.solo : player.muted).contains(index), color: soloMode ? .yellow : .red) { player.toggle(index, soloMode: soloMode) }.frame(width: 34)
            }
        }.contentShape(Rectangle())
        .highPriorityGesture(DragGesture(minimumDistance: 0).onChanged { value in
            let first = Int(value.startLocation.x / 38)
            guard player.names.indices.contains(first) else { return }
            if interaction.dragEnabled == nil { interaction.dragEnabled = !(soloMode ? player.solo : player.muted).contains(first); interaction.visited = [] }
            let current = min(max(Int(value.location.x / 38), 0), player.names.count - 1)
            for index in min(first, current)...max(first, current) where !interaction.visited.contains(index) {
                player.setChannel(index, soloMode: soloMode, enabled: interaction.dragEnabled!)
                interaction.visited.insert(index)
            }
        }.onEnded { _ in interaction.dragEnabled = nil; interaction.visited = [] })
    }

    private func outputChannel(_ index: Int, _ name: String) -> some View {
        let peak = player.outputLevels[index]
        let held = peak
        let db = peak > 0 ? max(-60, 20 * log10(peak)) : -60
        let heldDB = held > 0 ? max(-60, 20 * log10(held)) : -60
        return VStack(spacing: 6) {
            RoundedRectangle(cornerRadius: 3).fill(Color.red.opacity(0.2))
                .frame(width: 16, height: 10)
            ZStack(alignment: .bottom) {
                meterColors.opacity(0.22)
                meterColors.mask(alignment: .bottom) {
                    Rectangle().frame(height: CGFloat(max(0, min(1, (db + 60) / 60))) * 220)
                }
                Rectangle().fill(Color.secondary.opacity(0.85)).frame(height: 2)
                    .offset(y: -CGFloat(max(0, min(1, (heldDB + 60) / 60))) * 218)
            }
            .frame(width: 16, height: 220)
            .clipShape(RoundedRectangle(cornerRadius: 3))
            .accessibilityLabel("输出\(name) 电平 \(db) dBFS")
            Text(name).font(.caption).foregroundStyle(.secondary)
        }.frame(width: 34)
    }

    private func outputSelectionRow(soloMode: Bool) -> some View {
        HStack(spacing: 4) {
            ForEach(0..<2, id: \.self) { _ in
                channelButton(soloMode ? "S" : "M", active: false,
                              color: soloMode ? .yellow : .red) {}
                    .frame(width: 34)
            }
        }
    }

    private func channelButton(_ title: String, active: Bool, color: Color,
                               action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.system(.body, design: .rounded).weight(.medium))
                .foregroundStyle(active ? Color.black : Color.secondary)
                .frame(width: 30, height: 28)
                .background(active ? color : Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 5))
        }
        .buttonStyle(.plain)
        .accessibilityValue(active ? "已启用" : "未启用")
    }

    private var meterColors: some View {
        VStack(spacing: 0) {
            Color.red.frame(height: 220 * 5 / 60)
            Color.yellow.frame(height: 220 * 15 / 60)
            Color.green
        }
    }
}

@MainActor
private final class PlaybackInteraction: ObservableObject {
    @Published var scrubbing = false
    @Published var position = 0.0
    var dragEnabled: Bool?
    var visited: Set<Int> = []
}
