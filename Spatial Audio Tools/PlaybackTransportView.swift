import SwiftUI

struct WorkspaceScrollEdgeVisibility: ViewModifier {
    let edges: Edge.Set

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content.scrollEdgeEffectHidden(true, for: edges)
        } else {
            content
        }
    }
}

struct WorkspaceGlass<Surface: Shape>: ViewModifier {
    let shape: Surface
    var interactive = false
    var darkTint = true
    var surfaceTint: Double = 0
    @AppStorage("workspaceGlassBlur") private var blur = 0.5
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    @ViewBuilder func body(content: Content) -> some View {
        if #available(macOS 26.0, *), !reduceTransparency {
            let glass = blur < 0.25 && surfaceTint == 0 ? Glass.clear : Glass.regular
            content.glassEffect(
                surfaceTint == 0 ? glass : glass.tint((colorScheme == .light ? Color.white : Color.black).opacity(surfaceTint)),
                in: shape
            )
        } else {
            fallback(content)
        }
    }

    private func fallback(_ content: Content) -> some View {
        let isLight = colorScheme == .light
        let amount = min(max(blur, 0), 1)
        // Finish the transition from clear glass early so the default
        // never mixes sharp artwork back into the frosted backdrop.
        let materialOpacity = min(1, amount * 4)
        let strongerFrost = min(1, amount * 1.75)
        let tintOpacity = isLight ? 0.34 : (darkTint ? 0.49 : 0)

        return content.background {
            if reduceTransparency {
                shape.fill(Color(white: isLight ? 0.88 : 0.15))
            } else {
                ZStack {
                    shape.fill(.regularMaterial)
                        .opacity(materialOpacity)
                    shape.fill(.thickMaterial)
                        .opacity(strongerFrost)
                    shape.fill(isLight ? Color.white : Color.black)
                        .opacity(max(surfaceTint, tintOpacity * (0.82 + 0.36 * amount)))
                }
            }
        }
    }
}

extension View {
    @ViewBuilder @MainActor func workspaceButton(prominent: Bool = false) -> some View {
        if #available(macOS 26.0, *) {
            if prominent { buttonStyle(.glassProminent).buttonBorderShape(.capsule).allowsWindowActivationEvents(true) }
            else { buttonStyle(.glass).buttonBorderShape(.capsule).tint(nil as Color?).accentColor(nil).allowsWindowActivationEvents(true) }
        } else {
            if prominent { buttonStyle(.borderedProminent) }
            else { buttonStyle(.bordered) }
        }
    }
}

struct WorkspaceGlassCapsule: ViewModifier {
    func body(content: Content) -> some View {
        content.modifier(WorkspaceGlass(shape: Capsule(), interactive: true))
    }
}

/// Shared transport for the real decoder; dragging seeks once on release.
struct PlaybackTransportView: View {
    @Environment(\.locale) private var locale
    static let height: CGFloat = 54
    static let bottomMargin: CGFloat = 20
    static let contentClearance: CGFloat = height + bottomMargin + 12
    @ObservedObject var player: PlaybackModel
    @ObservedObject private var clock: PlaybackClockState
    let inspectorAvailable: Bool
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
    /// 歌名与副标题共用同一条位移曲线。
    @StateObject private var scrollSync = ScrollingTextSync()

    private let narrow: Bool

    init(player: PlaybackModel, inspectorAvailable: Bool = true, playlistPresented: Binding<Bool>, lyricsPresented: Binding<Bool>, narrow: Bool = false, showFullscreenMonitor: @escaping () -> Void = {}) {
        self.player = player
        self.clock = player.clock
        self.inspectorAvailable = inspectorAvailable
        self.narrow = narrow
        self._playlistPresented = playlistPresented
        self._lyricsPresented = lyricsPresented
        self.showFullscreenMonitor = showFullscreenMonitor
    }

    var body: some View {
        GeometryReader { geometry in
            controls(compact: geometry.size.width < 650, narrow: narrow)
                .frame(width: geometry.size.width, height: geometry.size.height)
        }
        .frame(height: Self.height)
    }

    private func controls(compact: Bool, narrow: Bool) -> some View {
        HStack(spacing: narrow ? 4 : (compact ? 8 : 14)) {
            HStack(spacing: narrow ? 2 : 4) {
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
                .help(Text(LocalizedStringKey(player.playing && !player.paused ? "暂停" : "播放")))
                .accessibilityLabel(Text(LocalizedStringKey(player.playing && !player.paused ? "暂停" : "播放")))
                .disabled(player.file == nil)
                transportButton("下一首", symbol: "forward.fill", action: player.nextTrack)
                    .disabled(!player.canPlayNext)
            }

            HStack(spacing: narrow ? 6 : 14) {
                Button(action: showFullscreenMonitor) { artwork }
                    .buttonStyle(AppPressButtonStyle())
                    .help("全窗口播放")
                    .accessibilityLabel("全窗口播放")
                trackProgress(narrow: narrow)
                    // Keep the transport and seek track geometry independent
                    // of the format label appearing or changing on selection.
                    .padding(.trailing, compact ? 0 : 88)
                    .frame(maxWidth: .infinity)
                    .overlay(alignment: .trailing) {
                        if !compact, let format = player.playbackDisplayFormat {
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

            HStack(spacing: narrow ? 2 : 8) {
                Button {
                    lyricsPresented.toggle()
                } label: {
                    Image(systemName: "quote.bubble")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(lyricsPresented ? Color.accentColor : Color.primary)
                        .frame(width: 28, height: 30)
                        .contentShape(Rectangle())
                }
                .buttonStyle(AppPressButtonStyle())
                .animation(AppMotion.feedback(reduceMotion: reduceMotion), value: lyricsPresented)
                .disabled(!inspectorAvailable)
                .help(Text(LocalizedStringKey(inspectorAvailable ? "显示或隐藏歌词" : "拉宽窗口后可显示歌词")))
                .accessibilityLabel("歌词")
                .accessibilityValue(Text(LocalizedStringKey(lyricsPresented ? "已展开" : "已隐藏")))

                Button {
                    playlistPresented.toggle()
                } label: {
                    Image(systemName: "list.bullet")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(playlistPresented ? Color.accentColor : Color.primary)
                        .frame(width: 28, height: 30)
                        .contentShape(Rectangle())
                }
                .buttonStyle(AppPressButtonStyle())
                .animation(AppMotion.feedback(reduceMotion: reduceMotion), value: playlistPresented)
                .disabled(!inspectorAvailable)
                .help(Text(LocalizedStringKey(inspectorAvailable ? "显示或隐藏播放列表" : "拉宽窗口后可显示播放列表")))
                .accessibilityLabel("播放列表")
                .accessibilityValue(Text(LocalizedStringKey(playlistPresented ? "已展开" : "已隐藏")))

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
        .padding(.horizontal, narrow ? 8 : (compact ? 12 : 18))
        .frame(height: Self.height - 4)
        .padding(.vertical, 2)
        .modifier(WorkspaceGlass(shape: Capsule(), interactive: true, darkTint: false, surfaceTint: 0.28))
        .onChange(of: player.file) { _, _ in
            hoveredPosition = nil
            // 换曲时重开滚动周期，新标题从原位开始。
            scrollSync.restart()
        }
    }

    private func trackProgress(narrow: Bool) -> some View {
        Group {
            Group {
                HStack(spacing: 7) {
                        VStack(alignment: .leading, spacing: 2) {
                            // inset 为负：首字符整体向左挪约一个字符宽度。
                            ScrollingText(text: player.isBufferingTrack ? (player.bufferingTitle ?? WorkspaceLanguage.text("未选择歌曲", locale: locale)) : (player.file.map { player.title(for: $0) } ?? WorkspaceLanguage.text("未选择歌曲", locale: locale)),
                                          font: .system(size: 14, weight: .semibold),
                                          inset: -7,
                                          sync: scrollSync)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            ScrollingText(text: player.isBufferingTrack ? " " : trackSubtitle,
                                          font: .system(size: 12),
                                          foreground: .secondary,
                                          inset: -6,
                                          sync: scrollSync)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        Spacer(minLength: 0)
                        if player.isBufferingTrack {
                            HStack(spacing: 5) {
                                ProgressView().controlSize(.small)
                                if !narrow {
                                    Text(LocalizedStringKey(bufferingLabel))
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .fixedSize()
                            .accessibilityLabel(Text(LocalizedStringKey(bufferingLabel)))
                        } else if player.seeking || player.isDecoding {
                            HStack(spacing: 5) {
                                ProgressView().controlSize(.small)
                                if !narrow {
                                    Text("解码中 \(Int((player.decodeProgress * 100).rounded(.down)))%")
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .fixedSize()
                            .accessibilityLabel("解码中 \(Int(player.decodeProgress * 100))%")
                        }
                    }
                    .help(Text(LocalizedStringKey(player.status)))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: Self.height - 4)
    }

    /// 缓冲时优先显示下载器推来的占位标题，避免播放条短暂空着。
    private var displayTitle: String {
        if player.isBufferingTrack, let title = player.bufferingTitle { return title }
        return player.file.map { player.title(for: $0) } ?? WorkspaceLanguage.text("未选择歌曲", locale: locale)
    }

    private var bufferingLabel: String { player.bufferingMessage ?? WorkspaceLanguage.text("正在缓冲…", locale: locale) }

    private var seekTrack: some View {
        Group {
            if player.isBufferingTrack {
                bufferingTrack
            } else {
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
        }
    }

    /// 缓冲期间进度条充当缓冲指示器。
    /// 有百分比画确定进度；没有百分比（例如命中已下载文件时 amdl 不输出进度）画流动条纹，
    /// 两者都必须可见——否则用户会觉得进度条消失了。
    private var bufferingTrack: some View {
        VStack(spacing: 0) {
            if let progress = player.bufferingProgress {
                GeometryReader { geometry in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.primary.opacity(0.18))
                        Capsule()
                            .fill(Color.accentColor)
                            .frame(width: max(2, geometry.size.width * progress))
                    }
                }
                .frame(height: 3)
            } else {
                // 不确定态：一小段高亮沿轨道来回滑动。
                TimelineView(.animation(minimumInterval: 1 / 30)) { context in
                    GeometryReader { geometry in
                        let width = geometry.size.width
                        let segment = max(28, width * 0.24)
                        let cycle = 1.3
                        let phase = context.date.timeIntervalSinceReferenceDate
                            .truncatingRemainder(dividingBy: cycle) / cycle
                        let travel = max(0, width - segment)
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.primary.opacity(0.18))
                            Capsule()
                                .fill(Color.accentColor.opacity(0.8))
                                .frame(width: segment)
                                .offset(x: travel * (phase < 0.5 ? phase * 2 : (1 - phase) * 2))
                        }
                    }
                    .frame(height: 3)
                }
            }
        }
        .frame(height: 20, alignment: .center)
        .allowsHitTesting(false)
        .accessibilityElement()
        .accessibilityLabel("缓冲进度")
        .accessibilityValue(bufferingLabel)
    }

    private var artwork: some View {
        Group {
            if player.isBufferingTrack {
                if let image = player.bufferingArtwork {
                    Image(nsImage: image).resizable().scaledToFill()
                } else {
                    ZStack {
                        Color.secondary.opacity(0.12)
                        ProgressView().controlSize(.mini)
                    }
                }
            } else if let file = player.file, let image = player.artwork[file] {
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
        if player.isBufferingTrack {
            let parts = [player.bufferingArtist, player.bufferingAlbum].compactMap { $0 }.filter { !$0.isEmpty }
            return parts.isEmpty ? WorkspaceLanguage.text("正在获取音源…", locale: locale) : parts.joined(separator: " — ")
        }
        if player.file != nil && (player.duration > 0 && (player.isTrueHDAtmos || scrubbing || hoveredPosition != nil || progressHovered) ||
                                  player.duration <= 0 && player.playing) {
            let current = time(scrubbing ? position : (hoveredPosition ?? clock.elapsed))
            return player.duration > 0 ? "\(current) / \(time(player.duration))" : "\(current) / --:--"
        }
        guard let file = player.file else { return WorkspaceLanguage.text("从播放列表添加音频", locale: locale) }
        guard let info = player.metadata[file] else { return WorkspaceLanguage.text("正在读取曲目信息…", locale: locale) }
        return [info.artist, info.album].filter { !$0.isEmpty }.joined(separator: " — ")
    }

    private var formatLogo: (asset: String, label: String)? {
        PlaybackFormatLogo.resolve(player.playbackDisplayFormat)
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
        .help(Text(LocalizedStringKey(title)))
        .accessibilityLabel(Text(LocalizedStringKey(title)))
    }

    private func time(_ seconds: Double) -> String {
        let seconds = seconds.isFinite ? max(0, Int(seconds)) : 0
        if seconds >= 3600 { return String(format: "%d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60) }
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
}
