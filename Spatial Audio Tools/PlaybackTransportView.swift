import SwiftUI

/// Shared transport for the real decoder; dragging seeks once on release.
struct PlaybackTransportView: View {
    @ObservedObject var player: PlaybackModel
    @Binding var playlistPresented: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var volumePresented = false
    @State private var progressHovered = false
    @State private var scrubbing = false
    @State private var position = 0.0
    @State private var scrubbedFile: URL?

    var body: some View {
        HStack(spacing: 14) {
            HStack(spacing: 4) {
                transportButton("上一首", symbol: "backward.fill", action: player.previousTrack)
                    .disabled(player.file == nil)
                Button {
                    if player.playing { player.pause() } else { player.play() }
                } label: {
                    Image(systemName: player.playing && !player.paused ? "pause.fill" : "play.fill")
                        .font(.system(size: 22, weight: .semibold))
                        .frame(width: 32, height: 34)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(player.playing && !player.paused ? "暂停" : "播放")
                .accessibilityLabel(player.playing && !player.paused ? "暂停" : "播放")
                .disabled(player.file == nil)
                transportButton("下一首", symbol: "forward.fill", action: player.nextTrack)
                    .disabled(!player.canPlayNext)
            }

            trackProgress
                .frame(maxWidth: .infinity)

            HStack(spacing: 8) {
                Button {
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.22)) {
                        playlistPresented.toggle()
                    }
                } label: {
                    Image(systemName: "list.bullet")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(playlistPresented ? Color.accentColor : Color.primary)
                        .frame(width: 28, height: 30)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("显示或隐藏播放列表")
                .accessibilityLabel("播放列表")
                .accessibilityValue(playlistPresented ? "已展开" : "已隐藏")

                Button { volumePresented.toggle() } label: {
                    Image(systemName: volumeSymbol)
                        .font(.system(size: 15, weight: .medium))
                        .frame(width: 28, height: 30)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("音量 \(volumePercent)%")
                .accessibilityLabel("音量")
                .accessibilityValue("\(volumePercent)%")
                .popover(isPresented: $volumePresented, arrowEdge: .top) { volumeControl }
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 6)
        .background(.regularMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(Color.primary.opacity(0.12)))
    }

    private var trackProgress: some View {
        VStack(spacing: 2) {
            Group {
                if progressHovered || scrubbing {
                    HStack {
                        Text(time(scrubbing ? position : player.elapsed))
                        Spacer()
                        Text(player.duration > 0 ? "−" + time(max(0, player.duration - (scrubbing ? position : player.elapsed))) : "--:--")
                    }
                    .font(.system(size: 12, weight: .medium).monospacedDigit())
                } else {
                    HStack(spacing: 7) {
                        artwork
                        VStack(alignment: .leading, spacing: 2) {
                            Text(player.file.map { player.title(for: $0) } ?? "未选择歌曲")
                                .font(.system(size: 12, weight: .semibold))
                                .lineLimit(1)
                            Text(trackSubtitle)
                                .font(.system(size: 10))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 0)
                        if player.seeking || player.isDecoding {
                            ProgressView().controlSize(.small)
                                .accessibilityLabel("正在解码")
                        }
                    }
                    .help(player.status)
                }
            }
            .frame(height: 30)

            PlaybackSeekTrack(value: Binding(
                get: { scrubbing ? position : min(max(0, player.elapsed), max(1, player.duration)) },
                set: { position = $0 }
            ), maximum: max(1, player.duration), onEditingChanged: { editing in
                if editing {
                    position = player.elapsed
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
            .accessibilityValue("\(time(player.elapsed))，共 \(time(player.duration))")
        }
        .contentShape(Rectangle())
        .onHover { progressHovered = $0 }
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
        .frame(width: 30, height: 30)
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .accessibilityHidden(true)
    }

    private var trackSubtitle: String {
        guard let file = player.file else { return "从播放列表添加音频" }
        guard let info = player.metadata[file] else { return "正在读取曲目信息…" }
        return [info.artist, info.album].filter { !$0.isEmpty }.joined(separator: " — ")
    }

    private var volumeControl: some View {
        VStack(spacing: 14) {
            HStack {
                Text("音量").font(.headline)
                Spacer()
                Text("\(volumePercent)%").monospacedDigit()
            }
            Slider(value: Binding(get: { player.volume }, set: { player.volume = PlaybackSliderValues.snappedVolume($0) }),
                   in: 0...4, step: 0.01)
                .accessibilityLabel("音量百分比")
                .accessibilityValue("\(volumePercent)%")
            GeometryReader { geometry in
                ForEach(PlaybackSliderValues.volumeDetents, id: \.self) { detent in
                    Button("\(Int(detent * 100))%") { player.volume = detent }
                        .buttonStyle(.plain)
                        .position(x: min(max(14, geometry.size.width * detent / 4), geometry.size.width - 20), y: 9)
                }
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
            .frame(height: 18)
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
        .buttonStyle(.plain)
        .help(title)
        .accessibilityLabel(title)
    }

    private func time(_ seconds: Double) -> String {
        let seconds = seconds.isFinite ? max(0, Int(seconds)) : 0
        if seconds >= 3600 { return String(format: "%d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60) }
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
}
