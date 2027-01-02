import SwiftUI

struct FullWindowPlaybackControls: View {
    @ObservedObject var player: PlaybackModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var compact = false
    var spacing: CGFloat = 16

    var body: some View {
        VStack(spacing: spacing) {
            if !compact { FullWindowTrackInfo(player: player, compact: false) }
            progress
            transport
        }
    }

    var transportWidth: CGFloat?

    var progress: some View {
        FullWindowPlaybackProgress(player: player, clock: player.clock, compact: compact,
                                   phoneLayout: transportWidth != nil)
    }

    var transport: some View {
        HStack(spacing: transportWidth.map { max(0, $0 / 3 - 44) } ?? (compact ? 72 : 32)) {
            playbackButton("上一首", symbol: "backward.fill", size: compact ? 27 : 25, action: player.previousTrack)
                .disabled(player.file == nil)
            playbackButton(player.playing && !player.paused ? "暂停" : "播放",
                symbol: player.playing && !player.paused ? "pause.fill" : "play.fill", size: compact ? 35 : 30) {
                    if player.playing { player.pause() } else { player.play() }
                }
                .disabled(player.file == nil)
            playbackButton("下一首", symbol: "forward.fill", size: compact ? 27 : 25, action: player.nextTrack)
                .disabled(!player.canPlayNext)
        }
        .opacity(player.file == nil ? 0.4 : 1)
        .frame(maxWidth: .infinity)
        .overlay(alignment: .bottom) {
            if player.isDecoding || player.seeking {
                ProgressView().controlSize(.mini).offset(y: 20)
                    .accessibilityLabel("正在解码")
            }
        }
    }

    private func playbackButton(_ title: String, symbol: String, size: CGFloat,
                                action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .semibold))
                .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
                .frame(width: 44, height: 44)
                .foregroundStyle(.white.opacity(0.88))
                .contentShape(Rectangle())
        }
        .buttonStyle(AppPressButtonStyle())
        .help(title)
        .accessibilityLabel(title)
    }
}

/// Only the progress readout observes the audio clock at display frequency.
private struct FullWindowPlaybackProgress: View {
    @ObservedObject var player: PlaybackModel
    @ObservedObject var clock: PlaybackClockState
    var compact = false
    var phoneLayout = false
    @State private var scrubbing = false
    @State private var position = 0.0
    @State private var scrubbedFile: URL?

    var body: some View {
        VStack(spacing: 0) {
            PlaybackSeekTrack(value: Binding(
                get: { scrubbing ? position : clock.elapsed }, set: { position = $0 }),
                maximum: max(1, player.duration), trackHeight: phoneLayout ? 7 : 6, onEditingChanged: { editing in
                    if editing {
                        position = clock.elapsed
                        scrubbedFile = player.file
                        scrubbing = true
                    } else {
                        scrubbing = false
                        if scrubbedFile == player.file { player.seek(to: position) }
                        scrubbedFile = nil
                    }
                })
                .disabled(player.duration <= 0)
                .accessibilityLabel("播放进度")
                .accessibilityValue("\(time(scrubbing ? position : clock.elapsed))，共 \(time(player.duration))")
            HStack {
                Text(player.file == nil ? "--:--" : time(scrubbing ? position : clock.elapsed))
                Spacer()
                Text(player.file == nil ? "--:--" : "−" + time(max(0, player.duration - (scrubbing ? position : clock.elapsed))))
            }
            .font(.system(size: compact ? 12 : 10, weight: .medium).monospacedDigit())
            .foregroundStyle(.white.opacity(compact ? 0.74 : 0.5))
            .frame(height: 18)
            .padding(.top, phoneLayout ? 3 : 0)
            .overlay(alignment: .bottom) {
                if let format = player.playbackDisplayFormat {
                    HStack(spacing: 1) {
                        if let logo = PlaybackFormatLogo.resolve(format) {
                            Image(logo.asset).renderingMode(.template)
                                .resizable().scaledToFit().frame(width: 22, height: 15)
                        }
                        Text(format)
                            .font(.system(size: compact ? 12 : 10, weight: .medium))
                    }
                    .frame(height: 18)
                    .foregroundStyle(.white.opacity(compact ? 0.76 : 0.55))
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("文件类型 \(format)")
                }
            }
        }
    }

    private func time(_ seconds: Double) -> String {
        let value = seconds.isFinite ? max(0, Int(seconds)) : 0
        if value >= 3600 { return String(format: "%d:%02d:%02d", value / 3600, value / 60 % 60, value % 60) }
        return String(format: "%d:%02d", value / 60, value % 60)
    }
}

struct FullWindowVolumeControl: View {
    @ObservedObject var player: PlaybackModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var volumeSymbol: String {
        switch player.volume {
        case 0: "speaker.slash.fill"
        case ..<0.5: "speaker.wave.1.fill"
        case ..<1: "speaker.wave.2.fill"
        default: "speaker.wave.3.fill"
        }
    }

    var body: some View {
        HStack(spacing: 10) {
            Slider(value: Binding(
                get: { player.volume },
                set: { player.volume = PlaybackSliderValues.snappedVolume($0) }
            ), in: 0...PlaybackSliderValues.maximumVolume) {
                Text("音量")
            }
                .labelsHidden()
                .accessibilityLabel("音量")
                .accessibilityValue("\(Int((player.volume * 100).rounded()))%")
                .frame(width: 110, height: 24)
            Button(action: player.toggleMute) {
                Image(systemName: volumeSymbol)
                    .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
                    .font(.system(size: 13))
                    .foregroundStyle(.white.opacity(0.8))
                    .frame(width: 26, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(AppPressButtonStyle())
            .help(player.volume == 0 ? "恢复音量" : "静音")
            .accessibilityLabel(player.volume == 0 ? "恢复音量" : "静音")
            .accessibilityValue("\(Int((player.volume * 100).rounded()))%")
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: volumeSymbol)
        }
        .padding(.horizontal, 13)
        .frame(height: 34)
        .background {
            Color.clear
                .modifier(PlaybackListeningGlass(interactive: false))
                .allowsHitTesting(false)
        }
    }
}

struct PlaybackListeningGlass: ViewModifier {
    var interactive = true
    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content.glassEffect(.regular.interactive(interactive), in: Capsule())
        } else {
            content.background(.regularMaterial, in: Capsule())
        }
    }
}


/// 全屏播放的三点菜单：前往专辑 / 下载杜比全景声 / 下载无损（或 Hi-Res）/ 下载歌词。
private struct FullWindowTrackActions: View {
    @ObservedObject var player: PlaybackModel
    @ObservedObject private var bridge = MusicPlaybackBridge.shared
    private var traits: [String] {
        (bridge.origin?.audioTraits ?? []).map { $0.lowercased() }
    }

    private var supportsAtmos: Bool {
        traits.contains { $0.contains("atmos") || $0.contains("spatial") }
    }

    private var supportsHiRes: Bool {
        traits.contains { $0.contains("hi-res") || $0.contains("hires") }
    }

    private var supportsLossless: Bool {
        supportsHiRes || traits.contains { $0.contains("lossless") }
    }

    var body: some View {
        if let file = player.file, file.standardizedFileURL == bridge.originFile,
           let origin = bridge.origin {
            Menu {
                if origin.albumID != nil {
                    Button("前往专辑", systemImage: "square.stack") { bridge.goToAlbum() }
                    Divider()
                }
                if supportsAtmos {
                    Button("下载杜比全景声", systemImage: "hifispeaker.2") {
                        bridge.downloadCurrent(kind: .atmos)
                    }
                }
                if supportsLossless {
                    Button(supportsHiRes ? "下载高解析度无损" : "下载无损", systemImage: "waveform") {
                        bridge.downloadCurrent(kind: .alac)
                    }
                }
                Button("下载歌词", systemImage: "text.quote") {
                    bridge.downloadCurrent(kind: .lyricsWord)
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.85))
                    .frame(width: 32, height: 32)
                    .contentShape(Circle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .frame(width: 32, height: 32)
            .modifier(PlaybackListeningGlass(interactive: true))
            .help("更多操作")
            .accessibilityLabel("更多操作")
        }
    }
}


struct FullWindowTrackInfo: View {
    @ObservedObject var player: PlaybackModel
    var compact: Bool
    var thumbnail = false
    var phoneLyrics = false
    @StateObject private var scrollSync = ScrollingTextSync()

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: phoneLyrics ? 0 : 3) {
                ScrollingText(text: player.file.map { player.title(for: $0) } ?? "未在播放",
                              font: .system(size: phoneLyrics ? 14 : (compact && !thumbnail ? 22 : 18), weight: .semibold),
                              foreground: .white.opacity(0.95),
                              sync: scrollSync)
                    .frame(maxWidth: .infinity, alignment: .leading)
                ScrollingText(text: player.file == nil ? " " : subtitle,
                              font: .system(size: phoneLyrics ? 12 : (compact ? (thumbnail ? 15 : 17) : 13)),
                              foreground: .white.opacity(compact ? 0.76 : 0.6),
                              sync: scrollSync)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            // 歌名与专辑右侧、进度条右侧的更多操作入口。
            FullWindowTrackActions(player: player)
        }
        .onChange(of: player.file) { _, _ in
            scrollSync.restart()
        }
    }

    private var subtitle: String {
        guard let file = player.file, let info = player.metadata[file] else { return "正在读取曲目信息…" }
        if compact && !info.artist.isEmpty { return info.artist }
        return [info.artist, info.album].filter { !$0.isEmpty }.joined(separator: " — ")
    }

}
