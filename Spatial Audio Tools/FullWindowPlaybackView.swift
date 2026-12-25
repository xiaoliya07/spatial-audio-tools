import SwiftUI

/// Listening presentation shares the transport and lyric clock with the workspace.
/// Its local pane never changes the page or inspector waiting underneath it.
struct FullWindowPlaybackView: View {
    @ObservedObject var player: PlaybackModel
    var active: Bool
    var exit: () -> Void
    var dolbyOrbit: SpeakerMonitorOrbitState
    var raOrbit: RAMonitorOrbitState
    enum Pane { case lyrics, playlist }
    @State private var compactPane: Pane?
    @State private var portraitVideo: (source: URL, playback: URL)?
    @Namespace private var compactTransition
    @State private var lastInteraction = Date()
    @State private var lyricsFocused = false
    @State private var hoveringControls = false
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @State private var compactMonitor = false
    @State private var pane: Pane? = .lyrics
    @State private var lyricsAnnotations: (file: URL, value: PlaybackLyricsAnnotations)?
    @State private var monitorOverride: Bool?
    private var isStereo: Bool { player.channelAudioInfo?.channels == 2 }
    private var showsMonitor: Bool { monitorOverride ?? !isStereo }
    @State private var controlsHeight: CGFloat = 0
    private let controlsSpacing: CGFloat = 18
    @State private var flipDirection = 1.0
    @State private var flipVertical = false
    @Namespace private var paneSelection
    @FocusState private var focused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { viewport in
            let compact = viewport.size.width < 760
            let margin = max(32, viewport.size.width * 0.105)
            // The lyrics surface adds its own 24-point inset.
            let lyricsTrailingMargin = max(16, viewport.size.width * 0.055 - 24)
            let gap = max(32, viewport.size.width * 0.085)
            let focusedCover = pane == nil && !showsMonitor
            let cover = focusedCover
                ? min(560, viewport.size.width - 2 * margin, max(160, viewport.size.height - 340))
                : min(480, (viewport.size.width - margin * 2 - gap) * 0.44,
                            max(160, (viewport.size.height - 150) * 0.64))
            let monitorSize = min(cover * 1.16, max(160, viewport.size.height - 380))
            ZStack {
                PlaybackArtworkBackground(artwork: player.file.flatMap { player.artwork[$0] }, trackID: player.file, isEmpty: player.file == nil,
                    playing: player.playing && !player.paused, active: active)
                    .saturation(1.32)
                    .brightness(-0.045)
                if compact {
                    compactPlayer(viewport.size)
                } else {
                    HStack(spacing: gap) {
                        VStack(spacing: controlsSpacing) {
                            ZStack {
                                monitor
                                    .frame(width: monitorSize, height: monitorSize)
                                    .environment(\.playbackPresentationAngle, showsMonitor ? 0 : 180 * flipDirection)
                                    .allowsHitTesting(showsMonitor)
                                    .accessibilityHidden(!showsMonitor)
                                Group {
                                    if pane != nil {
                                        Button {
                                            pane = nil
                                            lyricsAnnotations = nil
                                        } label: {
                                            artwork(size: cover)
                                        }
                                        .buttonStyle(.plain)
                                        .help("显示完整专辑封面")
                                        .accessibilityLabel("显示完整专辑封面")
                                    } else {
                                        artwork(size: cover)
                                    }
                                }
                                    .scaleEffect(focusedCover || (player.playing && !player.paused) ? 1 : 0.735)
                                    .animation(reduceMotion ? nil : .spring(response: 0.45, dampingFraction: 0.88),
                                               value: player.playing && !player.paused)
                                    .modifier(PlaybackFlipSurface())
                                    .environment(\.playbackPresentationAngle, showsMonitor ? -180 * flipDirection : 0)
                                    .allowsHitTesting(!showsMonitor)
                                    .accessibilityHidden(showsMonitor)
                            }
                            .frame(width: cover, height: cover)
                            .environment(\.playbackFlipVertical, flipVertical)
                            .animation(reduceMotion ? .easeInOut(duration: 0.18) : .easeInOut(duration: 0.64),
                                       value: showsMonitor)
                            FullWindowPlaybackControls(player: player)
                                .fixedSize(horizontal: false, vertical: true)
                                .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) {
                                    controlsHeight = $0
                                }
                        }
                        .frame(width: cover)
                        .frame(maxHeight: .infinity)
                        if let pane {
                            paneContent(pane)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(.leading, margin)
                    .padding(.trailing, pane == .lyrics ? lyricsTrailingMargin : margin)
                    .padding(.top, 80)
                    .padding(.bottom, 80)
                }
            }
            .overlay(alignment: .top) { if !compact { header } }
            .overlay(alignment: .bottomTrailing) { if !compact { paneControls.padding(20) } }
        }
        .tint(.white.opacity(0.85))
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onAppear { focused = active }
        .onChange(of: active) { _, value in
            focused = value
            if !value { monitorOverride = nil }
        }
        .onChange(of: isStereo) { _, _ in monitorOverride = nil }
        .onExitCommand(perform: exit)
        .animation(AppMotion.transition(reduceMotion: reduceMotion), value: pane)
    }

    private func compactPlayer(_ size: CGSize) -> some View {
        let gap = min(44, max(14, (size.height - 540) * 0.10))
        let width = min(480, size.width * 0.84, size.height * 0.54)
        let thumbnail = min(72, max(54, width * 0.16))
        let portrait = player.file.flatMap { player.portraitArtwork[$0.standardizedFileURL] }
        let immersive = portrait?.poster != nil || (!reduceMotion && portrait?.video != nil)
        let portraitHeight = size.height - 162 - gap * 4.4
        let canFocus = active && compactPane == .lyrics && player.playing && !player.paused
            && !voiceOver && !hoveringControls
        let hideControls = canFocus && lyricsFocused
        return ZStack(alignment: .top) {
            Color.black.opacity(0.24)
            if compactPane == nil, !compactMonitor, immersive, let portrait {
                portraitCover(portrait, size: size, height: portraitHeight)
            }
            VStack(spacing: 0) {
                Button(action: exit) {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.white)
                        .shadow(color: .black.opacity(0.45), radius: 3, y: 1)
                        .frame(width: 64, height: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("收起全窗口播放")
                .accessibilityLabel("收起全窗口播放")
                if let compactPane {
                    HStack(spacing: 14) {
                        Button {
                            self.compactPane = nil
                            compactMonitor = false
                            lyricsAnnotations = nil
                        } label: {
                            artwork(size: thumbnail, compact: true, thumbnail: true)
                                .modifier(CoverTransition(namespace: compactTransition, enabled: !reduceMotion, size: CGSize(width: thumbnail, height: thumbnail)))
                        }
                        .buttonStyle(.plain)
                        .help("显示完整专辑封面")
                        .accessibilityLabel("显示完整专辑封面")
                        FullWindowTrackInfo(player: player, compact: true, thumbnail: true)
                    }
                    .frame(width: width)
                    .padding(.top, 8)
                    paneContent(compactPane, compact: true)
                        .frame(width: compactPane == .lyrics ? width + 48 : width)
                        .frame(maxHeight: .infinity)
                        .clipped()
                        .padding(.vertical, 12)
                    if compactPane == .lyrics && !hideControls {
                        PlaybackLyricsLanguageButton(
                            annotations: lyricsAnnotations?.file == player.file ? lyricsAnnotations?.value ?? .init() : .init(),
                            immersive: true)
                            .padding(3)
                            .modifier(PlaybackListeningGlass(interactive: true))
                            .frame(width: width, alignment: .leading)
                            .padding(.bottom, gap)
                    }
                } else {
                    GeometryReader { area in
                        let side = min(width, max(1, area.size.height - gap - 12))
                        ZStack {
                            if compactMonitor {
                                monitorScene(visible: true).frame(width: side, height: side)
                            } else if !immersive {
                                artwork(size: side, compact: true)
                                    .modifier(CoverTransition(namespace: compactTransition, enabled: !reduceMotion, size: CGSize(width: side, height: side)))
                            }
                        }
                        .frame(width: area.size.width, height: area.size.height)
                    }
                }
                if compactPane == nil {
                    FullWindowTrackInfo(player: player, compact: true)
                        .frame(width: width, height: 54)
                        .padding(.bottom, gap)
                }
                if !hideControls {
                    VStack(spacing: 0) {
                        FullWindowPlaybackControls(player: player, compact: true, spacing: gap)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(width: width)
                        HStack(spacing: 6) {
                            iconButton("静音或恢复音量", symbol: player.volume == 0 ? "speaker.slash.fill" : "speaker.fill",
                                       action: player.toggleMute)
                            PlaybackVolumeSlider(volume: $player.volume, reduceMotion: reduceMotion)
                                .frame(maxWidth: .infinity).frame(height: 24)
                            Image(systemName: "speaker.wave.3.fill")
                                .font(.system(size: 15, weight: .medium))
                                .foregroundStyle(.white.opacity(0.75))
                                .frame(width: 38)
                                .accessibilityHidden(true)
                        }
                        .frame(width: width)
                        .padding(.top, gap * 1.45)
                        compactButtons.frame(width: min(390, width)).padding(.top, max(10, gap * 0.55))
                    }
                    .onHover { hoveringControls = $0 }
                    .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                }
            }
            .padding(.bottom, max(24, gap * 1.4))
        }
        .environment(\.colorScheme, .dark)
        .onContinuousHover { phase in
            if case .active = phase { revealControls() }
        }
        .simultaneousGesture(TapGesture().onEnded { revealControls() })
        .onChange(of: canFocus) { _, enabled in
            if !enabled { revealControls() }
        }
        .task(id: canFocus && !lyricsFocused) {
            guard canFocus else { revealControls(); return }
            guard !lyricsFocused else { return }
            lastInteraction = Date()
            while !Task.isCancelled {
                let remaining = 3 + lastInteraction.timeIntervalSinceNow
                if remaining <= 0 {
                    lyricsFocused = true
                    return
                }
                do { try await Task.sleep(for: .seconds(remaining)) } catch { return }
            }
        }
        .animation(reduceMotion ? .easeOut(duration: 0.15) : .spring(response: 0.46, dampingFraction: 0.9), value: compactPane)
        .animation(AppMotion.transition(reduceMotion: reduceMotion), value: hideControls)
    }

    private func revealControls() {
        lastInteraction = Date()
        lyricsFocused = false
    }

    private struct CoverTransition: ViewModifier {
        let namespace: Namespace.ID
        let enabled: Bool
        let size: CGSize

        @ViewBuilder func body(content: Content) -> some View {
            if enabled {
                // Match a flexible surface so fixed-size artwork scales with its frame.
                GeometryReader { target in
                    content
                        .frame(width: size.width, height: size.height)
                        .scaleEffect(x: target.size.width / max(1, size.width),
                                     y: target.size.height / max(1, size.height),
                                     anchor: .topLeading)
                }
                .matchedGeometryEffect(id: "cover", in: namespace, anchor: .topLeading)
                .frame(width: size.width, height: size.height)
                .transition(.opacity)
            } else {
                content
            }
        }
    }

    private func portraitCover(_ artwork: PlaybackModel.PortraitArtwork, size: CGSize, height: CGFloat) -> some View {
        let frame = CGSize(width: size.width, height: height)
        let source = active && !reduceMotion ? artwork.video : nil
        return Color.clear
            .frame(width: frame.width, height: frame.height)
            .overlay {
                if let file = player.file, let image = player.artwork[file] {
                    Image(nsImage: image).resizable().scaledToFill()
                }
            }
            .overlay {
                if let poster = artwork.poster {
                    AsyncImage(url: poster) { image in
                        image.resizable().scaledToFill()
                    } placeholder: { Color.clear }
                }
            }
            .clipped()
            .modifier(CoverTransition(namespace: compactTransition, enabled: !reduceMotion, size: frame))
            // Keep the native video surface outside the thumbnail's transform.
            .overlay {
                if let source, let portraitVideo, portraitVideo.source == source {
                    PlaybackAnimatedArtwork(url: portraitVideo.playback, playing: player.playing && !player.paused,
                                            waitForFrame: true)
                        .frame(width: frame.width, height: frame.height)
                }
            }
            .task(id: source) {
                portraitVideo = nil
                guard let source else { return }
                async let resolved = ArtworkVideoSource.best(for: source)
                do { try await Task.sleep(for: .milliseconds(460)) } catch { return }
                let playback = (try? await resolved) ?? source
                guard !Task.isCancelled else { return }
                portraitVideo = (source, playback)
            }
            .onDisappear { portraitVideo = nil }
            .clipped()
            .mask(LinearGradient(stops: [.init(color: .white, location: 0.68),
                                     .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom))
        .allowsHitTesting(false)
    }

    private var compactButtons: some View {
        HStack {
            paneButton("显示歌词", symbol: compactPane == .lyrics ? "quote.bubble.fill" : "quote.bubble",
                       selected: compactPane == .lyrics, compact: true) {
                compactPane = compactPane == .lyrics ? nil : .lyrics
                compactMonitor = false
            }
            Spacer()
            paneButton("空间监视器", symbol: "cube.transparent", selected: compactMonitor, compact: true) {
                compactPane = nil
                compactMonitor.toggle()
            }
            Spacer()
            paneButton("显示播放列表", symbol: "list.bullet", selected: compactPane == .playlist, compact: true) {
                compactPane = compactPane == .playlist ? nil : .playlist
                compactMonitor = false
            }
        }
        .padding(.horizontal, 32)
    }

    @ViewBuilder private func paneContent(_ pane: Pane, compact: Bool = false) -> some View {
        switch pane {
        case .lyrics:
            PlaybackLyricsView(player: player, isPresented: active, immersive: true) { file, annotations in
                lyricsAnnotations = (file, annotations)
            }
            .environment(\.immersiveLyricsCenterOffset, compact ? 0 : -(controlsHeight + controlsSpacing) / 2)
        case .playlist:
            PlaybackPlaylistView(player: player, isPresented: Binding(
                get: { (compact ? compactPane : self.pane) == .playlist }, set: { visible in
                    if !visible {
                        if compact { compactPane = nil } else { self.pane = nil }
                    }
                }))
                .background(.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 16))
                .clipShape(RoundedRectangle(cornerRadius: 16))
        }
    }

    @ViewBuilder private var monitor: some View { monitorScene(visible: showsMonitor) }

    @ViewBuilder private func monitorScene(visible: Bool) -> some View {
        if player.isTrueHDBase || player.isTrueHDCBI || player.isMPEGH || player.isChannelAudio || player.isAC4ChannelBased || player.isAC4IMS {
            RAPlaybackMonitorView(player: player, fullscreen: true, active: active && visible,
                                  sharedOrbit: raOrbit, sceneOnly: true)
        } else {
            PlaybackObjectMonitorView(state: player.objectMonitor, renderer: player.isAC4AJOC ? $player.ac4ObjectRenderer : $player.objectRenderer,
                dolbyResearchCompatibility: $player.dolbyResearchCompatibility,
                directADM: player.isADMBWF, audioVivid: player.isAudioVivid,
                ac4AJOC: player.isAC4AJOC,
                spatialFrameProvider: player.isTrueHDAtmos ? { player.trueHDMonitorFrame() } : nil,
                spatialObjectSolo: { player.toggleTrueHDMonitorSolo($0) },
                spatialSoloIDs: { player.trueHDMonitorSoloIDs },
                fixedDecoderTitle: player.isTrueHDAtmos ? "Dolby TrueHD" : player.isAC4IMS ? "Dolby AC-4 IMS" : nil,
                active: active && visible, fullscreen: true,
                sharedOrbit: dolbyOrbit, sceneOnly: true)
        }
    }

    private var header: some View {
        HStack {
            iconButton("收起全窗口播放", symbol: "xmark", action: exit)
            .modifier(PlaybackListeningGlass())
            Spacer()
            FullWindowVolumeControl(player: player)
        }
        .padding(.leading, 100)
        .padding(.trailing, 20)
        .padding(.top, 10)
    }

    @ViewBuilder private var paneControls: some View {
        if #available(macOS 26.0, *) {
            GlassEffectContainer(spacing: 4) {
                paneControlButtons
            }
        } else {
            paneControlButtons
        }
    }

    private var paneControlButtons: some View {
        HStack(spacing: 10) {
            paneButton("空间监视器", symbol: "cube.transparent", selected: showsMonitor) {
                flipDirection = Bool.random() ? 1 : -1
                flipVertical = Bool.random()
                monitorOverride = !showsMonitor
            }
            .padding(3)
            .modifier(PlaybackListeningGlass(interactive: true))
            if pane == .lyrics {
                PlaybackLyricsLanguageButton(
                    annotations: lyricsAnnotations?.file == player.file ? lyricsAnnotations?.value ?? .init() : .init(),
                    immersive: true
                )
                .padding(3)
                .modifier(PlaybackListeningGlass(interactive: true))
            }
            HStack(spacing: 0) {
                paneButton("显示歌词", symbol: pane == .lyrics ? "quote.bubble.fill" : "quote.bubble", selected: pane == .lyrics) { toggle(.lyrics) }
                paneButton("显示播放列表", symbol: "list.bullet", selected: pane == .playlist) { toggle(.playlist) }
            }
            .padding(3)
            .modifier(PlaybackListeningGlass())
        }
    }

    private func toggle(_ requested: Pane) {
        lyricsAnnotations = nil
        pane = pane == requested ? nil : requested
    }

    private func paneButton(_ title: String, symbol: String, selected: Bool, compact: Bool = false,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: compact ? 20 : 16, weight: .semibold))
                .foregroundStyle(selected ? Color(white: 0.18) : .white.opacity(0.9))
                .frame(width: compact ? 40 : 32, height: compact ? 40 : 32)
                .background {
                    if selected {
                        Circle().fill(.white.opacity(0.85))
                            .matchedGeometryEffect(id: symbol == "cube.transparent" ? "monitorSelection" : "paneSelection", in: paneSelection)
                    }
                }
                .contentShape(Circle())
                .padding(.horizontal, 2)
        }
        .buttonStyle(AppPressButtonStyle())
        .help(title)
        .accessibilityLabel(title)
        .accessibilityValue(selected ? "已选择" : "未选择")
    }

    private func artwork(size: CGFloat, compact: Bool = false, thumbnail: Bool = false) -> some View {
        Group {
            ZStack {
                if let file = player.file, let image = player.artwork[file] {
                    Image(nsImage: image).resizable().scaledToFill()
                        .frame(width: size, height: size).clipped()
                } else {
                    Color(white: 0.15)
                    Image(systemName: "music.note").font(.system(size: size * 0.40))
                        .foregroundStyle(.white.opacity(0.28))
                }
                if active, !thumbnail, compact || !showsMonitor, !reduceMotion, let file = player.file, let video = player.animatedArtwork(for: file) {
                    PlaybackAnimatedArtwork(url: video, playing: active && player.playing && !player.paused)
                        .frame(width: size, height: size)
                        .allowsHitTesting(false)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .shadow(color: .black.opacity(MonitorSurfaceShadowStyle.opacity),
                radius: MonitorSurfaceShadowStyle.radius,
                y: MonitorSurfaceShadowStyle.verticalOffset)
        .shadow(color: .black.opacity(0.12), radius: 5, y: 3)
        .accessibilityLabel("专辑封面")
    }

    private func iconButton(_ title: String, symbol: String, selected: Bool = false,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(.white.opacity(selected ? 1 : 0.7))
                .frame(width: 38, height: 34)
                .contentShape(Rectangle())
        }
        .buttonStyle(AppPressButtonStyle())
        .help(title)
        .accessibilityLabel(title)
        .accessibilityValue(selected ? "已选择" : "")
    }
}
