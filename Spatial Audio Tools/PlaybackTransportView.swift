import SwiftUI

private struct PlaybackTransportGlass: ViewModifier {
    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content.glassEffect(.regular.interactive(), in: Capsule())
        } else {
            content.background(.regularMaterial, in: Capsule())
                .overlay(Capsule().strokeBorder(Color.primary.opacity(0.12)))
        }
    }
}

/// Shared transport for the real decoder; dragging seeks once on release.
struct PlaybackTransportView: View {
    static let height: CGFloat = 54
    @ObservedObject var player: PlaybackModel
    @ObservedObject private var clock: PlaybackClockState
    @Binding var playlistPresented: Bool
    @Binding var lyricsPresented: Bool
    var showFullscreenMonitor: () -> Void = {}
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var volumePresented = false
    @State private var progressHovered = false
    @State private var hoveredPosition: Double?
    @State private var scrubbing = false
    @State private var position = 0.0
    @State private var scrubbedFile: URL?

    init(player: PlaybackModel, playlistPresented: Binding<Bool>, lyricsPresented: Binding<Bool>, showFullscreenMonitor: @escaping () -> Void = {}) {
        self.player = player
        self.clock = player.clock
        self._playlistPresented = playlistPresented
        self._lyricsPresented = lyricsPresented
        self.showFullscreenMonitor = showFullscreenMonitor
    }

    var body: some View {
        HStack(spacing: 14) {
            HStack(spacing: 4) {
                transportButton("上一首", symbol: "backward.fill", action: player.previousTrack)
                    .disabled(player.file == nil)
                Button {
                    if player.playing { player.pause() } else { player.play() }
                } label: {
                    Image(systemName: player.playing && !player.paused ? "pause.fill" : "play.fill")
                        .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
                        .animation(AppMotion.feedback(reduceMotion: reduceMotion), value: player.playing && !player.paused)
                        .font(.system(size: 22, weight: .semibold))
                        .frame(width: 32, height: 34)
                        .contentShape(Rectangle())
                }
                .buttonStyle(AppPressButtonStyle())
                .help(player.playing && !player.paused ? "暂停" : "播放")
                .accessibilityLabel(player.playing && !player.paused ? "暂停" : "播放")
                .disabled(player.file == nil)
                transportButton("下一首", symbol: "forward.fill", action: player.nextTrack)
                    .disabled(!player.canPlayNext)
            }

            HStack(spacing: 14) {
                Button(action: showFullscreenMonitor) { artwork }
                    .buttonStyle(AppPressButtonStyle())
                    .help("全窗口播放")
                    .accessibilityLabel("全窗口播放")
                trackProgress
                    // Keep the transport and seek track geometry independent
                    // of the format label appearing or changing on selection.
                    .padding(.trailing, 88)
                    .frame(maxWidth: .infinity)
                    .overlay(alignment: .trailing) {
                        if let format = player.inputFormat {
                            VStack(spacing: 2) {
                                if let logo = formatLogo {
                                    Image(logo.asset)
                                        .renderingMode(.template)
                                        .resizable().scaledToFit()
                                        .frame(width: 24, height: 18)
                                        .foregroundStyle(.secondary)
                                        .accessibilityLabel(logo.label)
                                }
                                Text(format)
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(.secondary)
                            }
                            .fixedSize()
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel("文件类型")
                            .accessibilityValue([formatLogo?.label, format].compactMap { $0 }.joined(separator: " · "))
                            .allowsHitTesting(false)
                        }
                    }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay(alignment: .bottom) { seekTrack.offset(y: 8) }
            .contentShape(Rectangle())
            .onHover { hovering in
                withAnimation(AppMotion.feedback(reduceMotion: reduceMotion)) { progressHovered = hovering }
            }

            HStack(spacing: 8) {
                Button {
                    withAnimation(AppMotion.transition(reduceMotion: reduceMotion)) {
                        lyricsPresented.toggle()
                    }
                } label: {
                    Image(systemName: "quote.bubble")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(lyricsPresented ? Color.accentColor : Color.primary)
                        .frame(width: 28, height: 30)
                        .contentShape(Rectangle())
                }
                .buttonStyle(AppPressButtonStyle())
                .animation(AppMotion.feedback(reduceMotion: reduceMotion), value: lyricsPresented)
                .help("显示或隐藏歌词")
                .accessibilityLabel("歌词")
                .accessibilityValue(lyricsPresented ? "已展开" : "已隐藏")

                Button {
                    withAnimation(AppMotion.transition(reduceMotion: reduceMotion)) {
                        playlistPresented.toggle()
                    }
                } label: {
                    Image(systemName: "list.bullet")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(playlistPresented ? Color.accentColor : Color.primary)
                        .frame(width: 28, height: 30)
                        .contentShape(Rectangle())
                }
                .buttonStyle(AppPressButtonStyle())
                .animation(AppMotion.feedback(reduceMotion: reduceMotion), value: playlistPresented)
                .help("显示或隐藏播放列表")
                .accessibilityLabel("播放列表")
                .accessibilityValue(playlistPresented ? "已展开" : "已隐藏")
                .keyboardShortcut("l", modifiers: [.command, .option])

                Button { volumePresented.toggle() } label: {
                    Image(systemName: volumeSymbol)
                        .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
                        .animation(AppMotion.feedback(reduceMotion: reduceMotion), value: volumeSymbol)
                        .font(.system(size: 15, weight: .medium))
                        .frame(width: 28, height: 30)
                        .contentShape(Rectangle())
                }
                .buttonStyle(AppPressButtonStyle())
                .help("音量 \(volumePercent)%")
                .accessibilityLabel("音量")
                .accessibilityValue("\(volumePercent)%")
                .popover(isPresented: $volumePresented, arrowEdge: .top) { volumeControl }
            }
        }
        .padding(.horizontal, 18)
        .frame(height: Self.height - 4)
        .padding(.vertical, 2)
        .modifier(PlaybackTransportGlass())
        .onChange(of: player.file) { _, _ in hoveredPosition = nil }
    }

    private var trackProgress: some View {
        Group {
            Group {
                HStack(spacing: 7) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(player.file.map { player.title(for: $0) } ?? "未选择歌曲")
                                .font(.system(size: 14, weight: .semibold))
                                .lineLimit(1)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Text(trackSubtitle)
                                .font(.system(size: 12))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        Spacer(minLength: 0)
                        if player.seeking || player.isDecoding {
                            HStack(spacing: 5) {
                                ProgressView().controlSize(.small)
                                Text("解码中 \(Int((player.decodeProgress * 100).rounded(.down)))%")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            .fixedSize()
                            .accessibilityLabel("解码中 \(Int(player.decodeProgress * 100))%")
                        }
                    }
                    .help(player.status)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: Self.height - 4)
    }

    private var seekTrack: some View {
        PlaybackSeekTrack(value: Binding(
                get: { scrubbing ? position : min(max(0, clock.elapsed), max(1, player.duration)) },
                set: { position = $0 }
            ), maximum: max(1, player.duration), onEditingChanged: { editing in
                if editing {
                    position = clock.elapsed
                    scrubbedFile = player.file
                    scrubbing = true
                } else {
                    scrubbing = false
                    if scrubbedFile == player.file { player.seek(to: position) }
                    scrubbedFile = nil
                }
            }, onHoverPositionChanged: { hoveredPosition = $0 })
            .disabled(player.duration <= 0)
            .accessibilityLabel("播放进度")
            .accessibilityValue("\(time(clock.elapsed))，共 \(time(player.duration))")
    }

    private var artwork: some View {
        Group {
            if let file = player.file, let image = player.artwork[file] {
                Image(nsImage: image).resizable().scaledToFill()
            } else {
                ZStack {
                    Color.secondary.opacity(0.12)
                    Image(systemName: "music.note").foregroundStyle(.secondary)
                }
            }
        }
        .frame(width: 36, height: 36)
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .accessibilityHidden(true)
    }

    private var trackSubtitle: String {
        if player.file != nil && player.duration > 0 && (scrubbing || hoveredPosition != nil || progressHovered) {
            return "\(time(scrubbing ? position : (hoveredPosition ?? clock.elapsed))) / \(time(player.duration))"
        }
        guard let file = player.file else { return "从播放列表添加音频" }
        guard let info = player.metadata[file] else { return "正在读取曲目信息…" }
        return [info.artist, info.album].filter { !$0.isEmpty }.joined(separator: " — ")
    }

    private var formatLogo: (asset: String, label: String)? {
        PlaybackFormatLogo.resolve(player.inputFormat)
    }

    private var volumeControl: some View {
        VStack(spacing: 14) {
            Text("\(volumePercent)%").monospacedDigit()
            Slider(value: Binding(get: { player.volume }, set: { player.volume = PlaybackSliderValues.snappedVolume($0) }),
                   in: 0...PlaybackSliderValues.maximumVolume)
                .accessibilityLabel("音量百分比")
                .accessibilityValue("\(volumePercent)%")
        }
        .padding(18)
        .frame(width: 270)
    }

    private var volumePercent: Int { Int((player.volume * 100).rounded()) }
    private var volumeSymbol: String {
        if player.volume == 0 { return "speaker.slash.fill" }
        return player.volume < 0.5 ? "speaker.wave.1.fill" : "speaker.wave.3.fill"
    }

    private func transportButton(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .semibold))
                .frame(width: 28, height: 30)
                .contentShape(Rectangle())
        }
        .buttonStyle(AppPressButtonStyle())
        .help(title)
        .accessibilityLabel(title)
    }

    private func time(_ seconds: Double) -> String {
        let seconds = seconds.isFinite ? max(0, Int(seconds)) : 0
        if seconds >= 3600 { return String(format: "%d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60) }
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
}
