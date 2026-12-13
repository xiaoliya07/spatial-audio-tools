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
            let margin = max(32, viewport.size.width * 0.105)
            // The lyrics surface adds its own 24-point inset.
            let lyricsTrailingMargin = max(16, viewport.size.width * 0.055 - 24)
            let gap = max(32, viewport.size.width * 0.085)
            let cover = min(480, (viewport.size.width - margin * 2 - gap) * 0.44,
                            max(160, (viewport.size.height - 150) * 0.64))
            let monitorSize = min(cover * 1.16, max(160, viewport.size.height - 380))
            ZStack {
                PlaybackArtworkBackground(artwork: player.file.flatMap { player.artwork[$0] }, trackID: player.file, isEmpty: player.file == nil,
                    playing: player.playing && !player.paused, active: active)
                    .saturation(1.32)
                    .brightness(-0.045)
                HStack(spacing: gap) {
                    VStack(spacing: controlsSpacing) {
                        ZStack {
                            monitor
                                .frame(width: monitorSize, height: monitorSize)
                                .environment(\.playbackPresentationAngle, showsMonitor ? 0 : 180 * flipDirection)
                                .allowsHitTesting(showsMonitor)
                                .accessibilityHidden(!showsMonitor)
                            artwork(size: cover)
                                .scaleEffect(player.playing && !player.paused ? 1 : 0.735)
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
            .overlay(alignment: .top) { header }
            .overlay(alignment: .bottomTrailing) { paneControls.padding(20) }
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

    @ViewBuilder private func paneContent(_ pane: Pane) -> some View {
        switch pane {
        case .lyrics:
            PlaybackLyricsView(player: player, isPresented: active, immersive: true) { file, annotations in
                lyricsAnnotations = (file, annotations)
            }
            .environment(\.immersiveLyricsCenterOffset, -(controlsHeight + controlsSpacing) / 2)
        case .playlist:
            PlaybackPlaylistView(player: player, isPresented: Binding(
                get: { self.pane == .playlist }, set: { if !$0 { self.pane = nil } }))
                .background(.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 16))
                .clipShape(RoundedRectangle(cornerRadius: 16))
        }
    }

    @ViewBuilder private var monitor: some View {
        if player.isTrueHDBase || player.isTrueHDCBI || player.isMPEGH || player.isChannelAudio || player.isAC4ChannelBased || player.isAC4IMS {
            RAPlaybackMonitorView(player: player, fullscreen: true, active: active && showsMonitor,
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
                active: active && showsMonitor, fullscreen: true,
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

    private func paneButton(_ title: String, symbol: String, selected: Bool,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(selected ? Color(white: 0.18) : .white.opacity(0.9))
                .frame(width: 32, height: 32)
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

    private func artwork(size: CGFloat) -> some View {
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
                if active, !showsMonitor, !reduceMotion, let file = player.file, let video = player.animatedArtwork(for: file) {
                    PlaybackAnimatedArtwork(url: video, playing: active && !showsMonitor && player.playing && !player.paused)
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
