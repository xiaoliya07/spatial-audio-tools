import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers

enum WorkspaceToolbar {
    static let height: CGFloat = 36
    static let top: CGFloat = 9
    static let spacing: CGFloat = 8
    static let collapsedInset: CGFloat = 120
}

struct ContentView: View {
    @ObservedObject private var musicPlayback = MusicPlaybackBridge.shared
    @ObservedObject var model: ConversionModel
    @ObservedObject var windowState: WindowState
    var registerShutdown: (UUID, @escaping () -> Void) -> Void = { _, _ in }
    @State private var shutdownID = UUID()
    // The shell retains playback, while meter/transport children observe it.
    // Audio meter ticks must not rebuild every split-column hosting root.
    @State private var player = PlaybackModel()
    @StateObject private var navigation = WorkspaceNavigation()
    @StateObject private var raDecoder = RADecoderModel()
    @StateObject private var vividDecoder = RADecoderModel(format: .audioVivid)
    @StateObject private var admEncoder = ADMEncodingModel()
    @StateObject private var admOptimization = RecoverySession()
    // 下载器状态提升到这里：切换页面时视图会被销毁重建，模型必须活在更外层，
    // 否则搜索结果与专辑详情会丢失。
    @State private var lightAlbumSurface: Color?
    @StateObject private var musicDownload = AppleMusicDownloadModel()
    @StateObject private var monitorExportQueue = MonitorVideoExportQueue.shared
    @State private var dolbyMonitorOrbit = SpeakerMonitorOrbitState()
    @State private var raMonitorOrbit = RAMonitorOrbitState()
    @State private var speakerLayoutState = SpeakerLayoutWorkspaceState()
    @AppStorage("listeningRoom.layoutID") private var listeningRoomLayoutID = "5.1.2"
    @State private var monitorCanvas = MonitorCanvasReference()
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage(ADMEncodingPagePreference.storageKey) private var showsADMEncoding = false
    @AppStorage(OtherDecoders.storageKey) private var showsOtherDecoders = false
    @AppStorage(AppAppearance.storageKey) private var appAppearance = AppAppearance.system
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @AppStorage("workspace.sidebarCollapsed") private var sidebarCollapsed = false
    @AppStorage(WorkspacePlaybackBackground.storageKey) private var followsPlaybackBackground = false
    @State private var sidebarDrawerOpen = false
    @State private var inspectorDrawerOpen = false
    private let titlebarClearance: CGFloat = 36

    var body: some View {
        GeometryReader { window in
            workspace(width: window.size.width)
        }
            .frame(minWidth: windowState.minimumWidth, minHeight: windowState.minimumHeight)
            .focusedSceneObject(player)
            .focusedSceneValue(\.workspacePage, Binding(get: { selectedSidebarPage }, set: selectSidebarPage))
            .focusedSceneObject(windowState)
            .modifier(FileImportDropTarget(title: "播放列表",
                showsFeedback: false,
                itemCounts: player.$files.map(\.count).eraseToAnyPublisher(), accept: acceptPlaylistDrop))
            .toolbar(.visible, for: .windowToolbar)
            .toolbarBackground(.hidden, for: .windowToolbar)
            .modifier(WorkspacePlaybackBackground(player: player))
            .onReceive(NotificationCenter.default.publisher(for: .openWorkspacePreferences)) { _ in
                navigation.objectMonitorFullscreen = false
                navigation.page = .settings
            }
            .background(MainWindowControls().frame(width: 0, height: 0))
            .onChange(of: windowState.isLeftSidebarVisible, initial: true) { _, visible in
                sidebarCollapsed = !visible
            }
            .onChange(of: windowState.isRightLyricsVisible, initial: true) { _, visible in
                if visible {
                    if navigation.inspector == nil { navigation.inspector = .lyrics }
                } else if navigation.inspector == .lyrics {
                    navigation.inspector = nil
                }
            }
            .onChange(of: showsOtherDecoders, initial: true) { _, enabled in
                guard !enabled else { return }
                restoreStandardDecoders()
            }
            .onChange(of: showsADMEncoding) { _, enabled in
                if !enabled && navigation.page == .admRendering {
                    navigation.page = .settings
                }
            }
            .accessibilityHidden(navigation.objectMonitorFullscreen)
            .modifier(AppThemeModifier())
            .ignoresSafeArea(.container, edges: .top)
    }

    private func restoreStandardDecoders() {
        raDecoder.mpegHEngine = .mpegh3ddc
        player.mpegHEngine = .mpegh3ddc
        if model.ac4ADMEngine.isExperimental { model.ac4ADMEngine = .dolbyAJOC }
    }

    private func playbackInspector(selected: WorkspaceNavigation.Inspector, visible: Bool) -> some View {
        ZStack {
            PlaybackPlaylistView(player: player, isPresented: $navigation.playlistPresented)
                .padding(.top, titlebarClearance + 12)
                .offset(x: reduceMotion || selected == .playlist ? 0 : 18)
                .opacity(selected == .playlist ? 1 : 0)
                .allowsHitTesting(navigation.inspector == .playlist)
                .accessibilityHidden(navigation.inspector != .playlist)
            PlaybackLyricsView(player: player, isPresented: visible && navigation.inspector == .lyrics && !navigation.objectMonitorFullscreen)
                // Let departing lyrics use the titlebar area instead of being
                // cut off at the hosting view's inherited safe-area boundary.
                .ignoresSafeArea(.container, edges: .top)
                .offset(x: reduceMotion || selected == .lyrics ? 0 : 18)
                .opacity(selected == .lyrics ? 1 : 0)
                .allowsHitTesting(navigation.inspector == .lyrics)
                .accessibilityHidden(navigation.inspector != .lyrics)
        }
        .animation(AppMotion.transition(reduceMotion: reduceMotion), value: selected)
        .modifier(FileImportDropTarget(title: "播放列表",
            itemCounts: player.$files.map(\.count).eraseToAnyPublisher(), accept: acceptPlaylistDrop))
    }

    private var isMusicWorkspace: Bool { navigation.page == .appleMusicDownload }

    private func workspace(width: CGFloat) -> some View {
        let panels = WorkspacePanels(width: width, sidebarCollapsed: sidebarCollapsed)
        let inspectorWidth = panels.inspectorWidth
        let sidebarDrawer = !panels.canDockSidebar && sidebarDrawerOpen
        let inspectorDrawer = !panels.canDockInspector && inspectorDrawerOpen && navigation.inspectorPresented
        let sidebarVisible = panels.sidebarInset > 0 || sidebarDrawer
        let inspectorVisible = (panels.canDockInspector && navigation.inspectorPresented) || inspectorDrawer
        let inspectorInset = panels.canDockInspector && inspectorVisible ? inspectorWidth : 0
        let drawerOpen = sidebarDrawer || inspectorDrawer
        let sidebar = Binding(
            get: { sidebarVisible },
            set: { presented in
                windowState.markManualSidebarChange()
                windowState.isLeftSidebarVisible = presented
                if panels.canDockSidebar {
                    sidebarCollapsed = !presented
                } else {
                    if presented { inspectorDrawerOpen = false }
                    sidebarDrawerOpen = presented
                }
            }
        )
        let inspector = Binding(
            get: { inspectorVisible },
            set: { presented in
                windowState.markManualSidebarChange()
                windowState.isRightLyricsVisible = presented
                setInspector(presented ? navigation.lastInspector : nil, docked: panels.canDockInspector)
            }
        )
        let playlist = inspectorPresentation(.playlist, docked: panels.canDockInspector, visible: inspectorVisible)
        let lyrics = inspectorPresentation(.lyrics, docked: panels.canDockInspector, visible: inspectorVisible)
        let toggleLabel = sidebarVisible ? "隐藏边栏" : "显示边栏"
        let dismissDrawer = {
            if sidebarDrawer { sidebar.wrappedValue = false }
            if inspectorDrawer { inspector.wrappedValue = false }
        }

        let targetPosition = WorkspacePanelPosition(
            sidebarInset: panels.sidebarInset,
            inspectorInset: inspectorInset,
            sidebarReveal: sidebarVisible ? WorkspacePanels.sidebarWidth : 0,
            inspectorReveal: inspectorVisible ? inspectorWidth : 0
        )
        return WorkspacePanelTransition(position: targetPosition) { position in
            GeometryReader { viewport in
                detailContent(in: viewport.size, sidebarInset: position.sidebarInset, inspectorInset: position.inspectorInset,
                              playlist: playlist, lyrics: lyrics,
                              drawerOpen: drawerOpen)
            }
            .padding(.top, isMusicWorkspace ? 0 : WorkspaceToolbar.top)
            .background {
                if colorScheme == .light {
                    WorkspaceLightContentBackground(player: player, followsPlayback: followsPlaybackBackground)
                        .ignoresSafeArea(.container, edges: .vertical)
                        .allowsHitTesting(false)
                }
            }
            .padding(.leading, position.sidebarInset)
            .padding(.trailing, position.inspectorInset)
            .overlay {
                if drawerOpen {
                    Button(action: dismissDrawer) {
                        Color.clear
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("关闭浮动面板")
                    .padding(.bottom, PlaybackTransportView.contentClearance)
                }
            }
            .overlay(alignment: .leading) {
                sidebarContent
                    .environment(\.colorScheme, panelColorScheme)
                    .padding(.top, titlebarClearance)
                    .frame(width: WorkspacePanels.sidebarWidth)
                    .frame(maxHeight: .infinity, alignment: .topLeading)
                    .background { workspacePanelBackground(floating: !panels.canDockSidebar) }
                    .padding(.bottom, panels.canDockSidebar ? 0 : PlaybackTransportView.contentClearance)
                    .offset(x: position.sidebarReveal - WorkspacePanels.sidebarWidth)
                    .allowsHitTesting(sidebarVisible)
                    .accessibilityElement(children: .contain)
                    .accessibilityHidden(!sidebarVisible)
            }
            .overlay(alignment: .trailing) {
                playbackInspector(selected: navigation.inspector ?? navigation.lastInspector, visible: inspectorVisible)
                    .environment(\.colorScheme, panelColorScheme)
                    .frame(width: inspectorWidth)
                    .frame(maxHeight: .infinity, alignment: .topLeading)
                    .background {
                        workspacePanelBackground(floating: !panels.canDockInspector, isInspector: true)
                    }
                    .padding(.bottom, panels.canDockInspector ? 0 : PlaybackTransportView.contentClearance)
                    .offset(x: inspectorWidth - position.inspectorReveal)
                    .allowsHitTesting(inspectorVisible)
                    .accessibilityElement(children: .contain)
                    .accessibilityHidden(!inspectorVisible)
            }
            .overlay(alignment: .topLeading) {
                WorkspaceToolbarButton(label: toggleLabel, symbol: "sidebar.left") {
                    sidebar.wrappedValue.toggle()
                }
                .help(Text(LocalizedStringKey(sidebarVisible ? "隐藏边栏 (⌃⌘S)" : "显示边栏 (⌃⌘S)")))
                .environment(\.colorScheme, panelColorScheme)
                .padding(.leading, max(92, position.sidebarInset - WorkspaceToolbar.height - 8))
                .padding(.top, WorkspaceToolbar.top)
            }
            .transaction {
                // Layout already uses the interpolated coordinates for this frame.
                if position != targetPosition { $0.animation = nil }
            }
        }
        .clipped()
        .background(PlaybackKeyboardBridge(player: player, dismissDrawer: drawerOpen ? dismissDrawer : nil)
            .frame(width: 0, height: 0))
        .focusedSceneValue(\.workspaceSidebar, sidebar)
        .focusedSceneValue(\.workspaceInspector, inspector)
        .focusedSceneValue(\.workspacePlaylist, playlist)
        .focusedSceneValue(\.workspaceLyrics, lyrics)
        .animation(AppMotion.panel(reduceMotion: reduceMotion), value: sidebarCollapsed)
        .animation(AppMotion.panel(reduceMotion: reduceMotion), value: sidebarDrawerOpen)
        .animation(AppMotion.panel(reduceMotion: reduceMotion), value: inspectorDrawerOpen)
        .animation(AppMotion.panel(reduceMotion: reduceMotion), value: navigation.inspectorPresented)
        .onChange(of: panels.canDockSidebar) {
            if panels.canDockSidebar { clearDrawerOnResize($sidebarDrawerOpen) }
        }
        .onChange(of: panels.canDockInspector) {
            if panels.canDockInspector {
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) { setInspector(nil, docked: true) }
            }
        }
        .onChange(of: navigation.page) { sidebarDrawerOpen = false }
        .onChange(of: navigation.inspector) { _, selection in
            if !panels.canDockInspector && selection != nil {
                sidebarDrawerOpen = false
                inspectorDrawerOpen = true
            } else {
                inspectorDrawerOpen = false
            }
        }
    }

    private func clearDrawerOnResize(_ drawer: Binding<Bool>) {
        guard drawer.wrappedValue else { return }
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { drawer.wrappedValue = false }
    }

    private func setInspector(_ selection: WorkspaceNavigation.Inspector?, docked: Bool) {
        if selection != nil {
            navigation.objectMonitorFullscreen = false
            if !docked { sidebarDrawerOpen = false }
        }
        inspectorDrawerOpen = !docked && selection != nil
        navigation.inspector = selection
    }

    private var panelSeparator: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.18))
            .frame(width: 1)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    private var albumOpen: Bool {
        isMusicWorkspace && musicDownload.section == .search && (musicDownload.openedAlbum != nil || musicDownload.openedPlaylist != nil)
    }

    private var panelColorScheme: ColorScheme {
        switch appAppearance {
        case .dark: .dark
        case .light: .light
        case .system: colorScheme
        }
    }

    private var immersiveSurfaceNeedsPanelContrast: Bool {
        guard albumOpen else { return false }
        if panelColorScheme == .dark { return lightAlbumSurface != nil }
        return lightAlbumSurface == nil
    }

    @ViewBuilder
    private func workspacePanelBackground(floating: Bool, isInspector: Bool = false) -> some View {
        let surface = workspacePanelSurface(isInspector: isInspector)
            .overlay(alignment: isInspector ? .leading : .trailing) {
                if floating || !isMusicWorkspace { panelSeparator }
            }
        if floating {
            surface.mask {
                VStack(spacing: 0) {
                    Rectangle()
                    LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                        .frame(height: 24)
                }
            }
        } else {
            surface
        }
    }

    private func workspacePanelSurface(isInspector: Bool) -> some View {
        Group {
            if reduceTransparency {
                let isDark = panelColorScheme == .dark
                let base = isDark ? 0.15 : 0.88
                let contrastAdjustment = immersiveSurfaceNeedsPanelContrast ? (isDark ? -0.05 : 0.05) : 0
                Color(white: base + contrastAdjustment)
            } else {
                let isDark = panelColorScheme == .dark
                let baseOpacity = isDark ? (isInspector ? 0.28 : 0.34) : (isInspector ? 0.24 : 0.30)
                let tintColor = isDark ? Color.black : Color.white
                let tint = tintColor.opacity(immersiveSurfaceNeedsPanelContrast ? 0 : baseOpacity)
                let contrastOverlay = immersiveSurfaceNeedsPanelContrast
                    ? tintColor.opacity(0.10)
                    : Color.clear
                Group {
                    if #available(macOS 26.0, *) {
                        Rectangle().fill(.clear)
                            .glassEffect(.regular.tint(tint), in: Rectangle())
                            .overlay(contrastOverlay)
                    } else {
                        Rectangle().fill(.ultraThinMaterial)
                            .overlay(tint)
                            .overlay(contrastOverlay)
                    }
                }
                .environment(\.colorScheme, panelColorScheme)
            }
        }
            .ignoresSafeArea(.container, edges: .vertical)
            .allowsHitTesting(false)
    }

    private func detailContent(in viewport: CGSize, sidebarInset: CGFloat, inspectorInset: CGFloat,
                               playlist: Binding<Bool>, lyrics: Binding<Bool>, drawerOpen: Bool) -> some View {
        let toolbarInset = max(0, WorkspaceToolbar.collapsedInset - sidebarInset)
        let gutter = WorkspacePanels.gutter(for: viewport.width)
        return VStack(alignment: .leading, spacing: 12) {
            if navigation.page == .home {
                Color.clear.frame(height: (WorkspaceToolbar.height + 12)
                    * toolbarInset / WorkspaceToolbar.collapsedInset)
            } else if navigation.page != .speakerLayout && navigation.page != .appleMusicDownload && navigation.page != .spatialPlayback {
                let stackActions = navigation.page.isDecoder && viewport.width - 2 * gutter - toolbarInset < decoderHeaderWidth
                let header = stackActions
                    ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
                    : AnyLayout(HStackLayout(alignment: .center, spacing: WorkspaceToolbar.spacing))
                header {
                    if navigation.page.isDecoder {
                        decoderPicker
                            .padding(.leading, stackActions ? toolbarInset : 0)
                    } else {
                        Text(LocalizedStringKey(pageTitle))
                            .lineLimit(1).minimumScaleFactor(0.72)
                            .font(.largeTitle.weight(.semibold))
                            .contentTransition(.opacity)
                    }
                    if !stackActions { Spacer(minLength: 12) }
                    if navigation.page == .atmosRendering {
                        decodeQueueActions
                    } else if navigation.page == .decode360RA {
                        RADecodeActions(model: raDecoder)
                    } else if navigation.page == .decodeAudioVivid {
                        RADecodeActions(model: vividDecoder)
                    }
                }
                .frame(minHeight: WorkspaceToolbar.height)
                .padding(.leading, stackActions ? 0 : toolbarInset)
                .animation(AppMotion.page(reduceMotion: reduceMotion), value: navigation.page)
            }
            ZStack(alignment: .topLeading) {
                GeometryReader { _ in
                    PlaybackView(toolbarInset: toolbarInset, player: player, exportCurrentFile: exportPlaybackFile,
                             active: !navigation.objectMonitorFullscreen && navigation.page == .spatialPlayback,
                             dolbyOrbit: dolbyMonitorOrbit, raOrbit: raMonitorOrbit,
                             monitorCanvas: monitorCanvas)
                }
                    .opacity(navigation.page == .spatialPlayback ? 1 : 0)
                    .allowsHitTesting(navigation.page == .spatialPlayback)
                    .accessibilityElement(children: .contain)
                    .accessibilityHidden(navigation.page != .spatialPlayback)
                if navigation.page == .home {
                    WorkspaceHomeView { navigation.page = $0.isDecoder ? navigation.lastDecoder : $0 }
                        .transition(AppMotion.pageTransition(reduceMotion: reduceMotion))
                } else if navigation.page == .settings {
                    WorkspaceSettingsView(player: player)
                        .transition(AppMotion.pageTransition(reduceMotion: reduceMotion))
                } else if navigation.page == .speakerLayout {
                    SpeakerLayoutWorkspaceView(toolbarInset: toolbarInset, state: speakerLayoutState)
                        .onAppear { speakerLayoutState.layoutID = listeningRoomLayoutID }
                        .onChange(of: speakerLayoutState.layoutID) { _, id in listeningRoomLayoutID = id }
                        .transition(AppMotion.pageTransition(reduceMotion: reduceMotion))
                } else if navigation.page == .decode360RA {
                    RADecodeView(model: raDecoder, addToPlaylist: { player.addFiles([$0]) })
                        .transition(AppMotion.pageTransition(reduceMotion: reduceMotion))
                } else if navigation.page == .decodeAudioVivid {
                    RADecodeView(model: vividDecoder, addToPlaylist: { player.addFiles([$0]) })
                        .transition(AppMotion.pageTransition(reduceMotion: reduceMotion))
                } else if ADMEncodingPagePreference.isAvailable && showsADMEncoding && navigation.page == .admRendering {
                    ADMEncodingView(model: admEncoder, addToPlaylist: { player.addFiles([$0]) })
                        .transition(AppMotion.pageTransition(reduceMotion: reduceMotion))
                } else if navigation.page == .admOptimization {
                    ADMOptimizationView()
                        .environmentObject(admOptimization)
                        .padding(.bottom, PlaybackTransportView.contentClearance)
                        .transition(AppMotion.pageTransition(reduceMotion: reduceMotion))
                } else if navigation.page == .monitorVideoExport {
                    MonitorVideoExportView(player: player, canvasReference: monitorCanvas,
                                           queue: monitorExportQueue)
                        .transition(AppMotion.pageTransition(reduceMotion: reduceMotion))
                } else if navigation.page == .appleMusicDownload {
                    appleMusicDownloadContent(viewport: viewport, sidebarInset: sidebarInset, inspectorInset: inspectorInset)
                } else if navigation.page == .atmosRendering {
                    decodingContent
                        .transition(AppMotion.pageTransition(reduceMotion: reduceMotion))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            // Crossfade pages while retaining the player's native 3D host.
            .animation(AppMotion.page(reduceMotion: reduceMotion), value: navigation.page)
        }
        .allowsHitTesting(!drawerOpen)
        .accessibilityElement(children: .contain)
        .accessibilityHidden(drawerOpen)
        .modifier(WorkspaceScrollEdgeVisibility(edges: .bottom))
        .padding(.horizontal, isMusicWorkspace ? WorkspacePanels.musicGutter : gutter)
        .frame(width: viewport.width, height: viewport.height, alignment: .topLeading)
        .overlay(alignment: .bottom) {
            GeometryReader { geometry in
                transport(playlist: playlist, lyrics: lyrics,
                          narrow: windowState.selectedLayoutPreset == .narrow ||
                              viewport.width + sidebarInset + inspectorInset < WindowState.narrowLayoutThreshold)
                    .environment(\.colorScheme, albumOpen ? (lightAlbumSurface == nil ? .dark : .light) : colorScheme)
                    .frame(width: min(geometry.size.width, 1100, max(420, geometry.size.width * 0.88)))
                    .frame(width: geometry.size.width, height: PlaybackTransportView.height)
                    .background {
                        MonitorWindowReveal(presented: navigation.objectMonitorFullscreen, reduceMotion: reduceMotion,
                            fillsWindow: true,
                            monitor: fullWindowPlayback.modifier(AppThemeModifier(appliesAppearance: false)),
                            transport: transport(playlist: playlist, lyrics: lyrics).modifier(AppThemeModifier(appliesAppearance: false)))
                    }
            }
            .frame(height: PlaybackTransportView.height)
            .padding(.horizontal, gutter)
            .padding(.bottom, PlaybackTransportView.bottomMargin)
        }
        .alert("Apple Music", isPresented: Binding(
            get: { musicPlayback.failureMessage != nil },
            set: { if !$0 { musicPlayback.dismissFailure() } }
        )) {
            Button("好", role: .cancel) { musicPlayback.dismissFailure() }
        } message: {
            Text(musicPlayback.failureMessage ?? "")
        }
        .onAppear {
            model.usesDecodeProfiles = true
            registerShutdown(shutdownID) { [player, model, raDecoder, vividDecoder, admEncoder, admOptimization] in
                player.stop()
                player.cancelDecodedSessions()
                player.cancelObjectSessions()
                MusicPlaybackBridge.shared.cleanPlaybackCache()
                raDecoder.cancelBatch()
                vividDecoder.cancelBatch()
                admEncoder.cancel()
                admOptimization.cancel()
                admOptimization.stopAudio()
                if model.isBusy || model.canCancelRender { model.cancel() }
            }
            configurePage(navigation.page)
            MusicPlaybackBridge.shared.attach(player: player, navigation: navigation, downloader: musicDownload)
            // 回捞启动早期到达、通知丢失的打开请求。
            let pending = PendingOpenFiles.shared.drain()
            if !pending.isEmpty {
                player.addFiles(pending)
                navigation.page = .spatialPlayback
            }
        }
        // 访达 / open 命令传来的文件：加入播放列表并切到播放器页。
        .onReceive(NotificationCenter.default.publisher(for: .playbackOpenFiles)) { note in
            guard let urls = note.userInfo?["urls"] as? [URL], !urls.isEmpty else { return }
            player.addFiles(urls)
            navigation.page = .spatialPlayback
        }
        .onChange(of: navigation.page) { _, page in configurePage(page) }
        .onChange(of: model.outputMode) { _, _ in model.updateOutputNames() }
        .onChange(of: model.outputMultichannel) { _, _ in model.updateOutputNames() }
        .onChange(of: model.outputMonoFiles) { _, _ in model.updateOutputNames() }
        .onChange(of: model.engine) { _, _ in model.synchronizeEngineLayout() }
        .onChange(of: model.layout) { _, _ in model.updateOutputNames() }
        .onChange(of: model.outputFolderURL) { _, _ in model.updateOutputNames() }
        .onChange(of: model.outputLocation) { _, location in handleOutputLocation(location) }
        .confirmationDialog("替换已有输出文件？", isPresented: $model.showOverwriteConfirmation, titleVisibility: .visible) {
            Button("替换文件", role: .destructive) { model.render(replacingExistingFile: true) }
            Button("取消", role: .cancel) { }
        } message: {
            Text("一个或多个目标文件已存在。替换会覆盖它们的内容。")
        }
    }

    private func appleMusicDownloadContent(viewport: CGSize, sidebarInset: CGFloat, inspectorInset: CGFloat) -> some View {
        AppleMusicDownloadView(
            model: musicDownload,
            browserSize: viewport,
            combinesToolbarActions: windowState.selectedLayoutPreset == .narrow ||
                viewport.width + sidebarInset + inspectorInset < WindowState.narrowLayoutThreshold,
            toolbarInset: max(0, WorkspaceToolbar.collapsedInset - sidebarInset),
            headerOverhang: 12 * min(1, sidebarInset / WorkspacePanels.sidebarWidth),
            transportBottomInset: PlaybackTransportView.contentClearance,
            titlebarClearance: titlebarClearance,
            shelfInsets: EdgeInsets(top: 0, leading: sidebarInset + WorkspacePanels.musicGutter,
                                    bottom: 0, trailing: inspectorInset + WorkspacePanels.musicGutter)
        )
        .onPreferenceChange(LightAlbumSurfaceKey.self) { surface in
            withAnimation(AppMotion.transition(reduceMotion: reduceMotion)) { lightAlbumSurface = surface }
        }
        .transition(AppMotion.pageTransition(reduceMotion: reduceMotion))
    }

    private func inspectorPresentation(_ selection: WorkspaceNavigation.Inspector, docked: Bool,
                                       visible: Bool) -> Binding<Bool> {
        Binding(
            get: { visible && navigation.inspector == selection && !navigation.objectMonitorFullscreen },
            set: {
                windowState.markManualSidebarChange()
                windowState.isRightLyricsVisible = $0
                setInspector($0 ? selection : nil, docked: docked)
            }
        )
    }

    private func transport(playlist: Binding<Bool>, lyrics: Binding<Bool>, narrow: Bool = false) -> some View {
        PlaybackTransportView(player: player, playlistPresented: playlist, lyricsPresented: lyrics, narrow: narrow, showFullscreenMonitor: {
            navigation.presentFullscreenPlayback()
        })
    }

    @ViewBuilder private var fullWindowPlayback: some View {
        FullWindowPlaybackView(player: player, active: navigation.objectMonitorFullscreen,
            exit: { navigation.objectMonitorFullscreen = false },
            dolbyOrbit: dolbyMonitorOrbit, raOrbit: raMonitorOrbit)
    }

    private func configurePage(_ page: WorkspacePage) {
        navigation.objectMonitorFullscreen = false
        if page != .admOptimization { admOptimization.stopAudio() }
        guard !model.canCancelRender else { return }
        switch page {
        case .atmosRendering:
            if model.outputMode != .speakerLayout { model.setOutputMode(.speakerLayout) }
        case .admRendering: break
        default: break
        }
    }

    private func exportPlaybackFile(_ url: URL) {
        if player.isAudioVivid {
            vividDecoder.speakerLayout = RASpeakerLayout.vividLayouts.first { $0.title == player.layout.name } ?? vividDecoder.speakerLayout
            vividDecoder.addDroppedURL(url)
            navigation.page = .decodeAudioVivid
            return
        }
        if player.isMPEGH {
            raDecoder.mpegHEngine = player.mpegHEngine
            raDecoder.speakerLayout = player.mpegHLayout
            raDecoder.addDroppedURL(url)
            navigation.page = .decode360RA
            return
        }
        model.setOutputMode(.speakerLayout)
        model.engine = player.decoder
        model.layout = player.layout
        model.outputMultichannel = true
        model.outputMonoFiles = false
        model.outputADM = false
        model.addInputURLs([url])
        model.ac4ADMEngine = .dolbyAJOC
        navigation.atmosOutputMode = .speakerLayout
        navigation.page = .atmosRendering
    }

    private var sidebarContent: some View {
        VStack(spacing: 0) {
            GeometryReader { area in
                let compact = area.size.height < 566
                ScrollView {
                    VStack(alignment: .leading, spacing: compact ? 8 : 22) {
                        VStack(spacing: 0) {
                            ForEach(WorkspacePage.mainPages) { tab in sidebarButton(tab, compact: compact) }
                        }
                        sidebarSection("音频工具", compact: compact,
                                       pages: WorkspacePage.audioToolPages(showsADMEncoding: showsADMEncoding))
                        sidebarSection("其他", compact: compact, pages: WorkspacePage.otherPages)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .scrollBounceBehavior(.basedOnSize)
            }
            .padding(.bottom, 8)
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                Text(buildInformation)
                Button {
                    navigation.creditTaps = min(5, navigation.creditTaps + 1)
                } label: {
                    Text("制作 @xiaoliya07")
                        .frame(maxWidth: .infinity, alignment: .leading)
                }.buttonStyle(.plain)
                if navigation.creditTaps >= 5 {
                    Text("特别鸣谢\n不归bgi、香菜、Codex、DeepSeek")
                    Text("用到及参考的项目\nDolby Reference Player\nDolby Atmos Renderer\nLogic Pro")
                }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .multilineTextAlignment(.leading)
                .font(.footnote)
                .foregroundStyle(.secondary)
            }
            .frame(height: navigation.creditTaps >= 5 ? 174 : 38)
            .defaultScrollAnchor(.bottom)
            .animation(AppMotion.transition(reduceMotion: reduceMotion), value: navigation.creditTaps >= 5)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 12)
    }

    private func sidebarSection(_ title: String, compact: Bool, pages: [WorkspacePage]) -> some View {
        VStack(alignment: .leading, spacing: compact ? 3 : 6) {
            Text(LocalizedStringKey(title))
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 9)
                .accessibilityAddTraits(.isHeader)
            VStack(spacing: compact ? 1 : 4) {
                ForEach(pages) { tab in sidebarButton(tab, compact: compact) }
            }
        }
    }

    private var selectedSidebarPage: WorkspacePage {
        navigation.page.isDecoder ? .atmosRendering : navigation.page
    }

    private func selectSidebarPage(_ page: WorkspacePage) {
        navigation.objectMonitorFullscreen = false
        navigation.page = page.isDecoder ? navigation.lastDecoder : page
        sidebarDrawerOpen = false
    }

    private func sidebarButton(_ tab: WorkspacePage, compact: Bool) -> some View {
        let selected = selectedSidebarPage == tab
        return Button {
            selectSidebarPage(tab)
        } label: {
            Label {
                Text(LocalizedStringKey(tab.title))
                    .font(.system(size: 14, weight: selected ? .semibold : .regular))
                    .lineLimit(1)
            } icon: {
                WorkspaceSidebarIcon(page: tab)
            }
            .padding(.leading, 12)
            .frame(maxWidth: .infinity, minHeight: compact ? 27 : 34, alignment: .leading)
            .padding(.horizontal, 9)
            .contentShape(Rectangle())
        }
        .buttonStyle(AppPressButtonStyle())
        .background {
            if selected {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(Color.primary.opacity(0.11))
            }
        }
        .animation(AppMotion.feedback(reduceMotion: reduceMotion), value: selected)
    }

    private func acceptPlaylistDrop(_ providers: [NSItemProvider]) -> Bool {
        guard !providers.isEmpty else { return false }
        Task { @MainActor in
            let urls = await FileImportDrop.urls(from: providers)
            guard !urls.isEmpty else { return }
            player.addFiles(urls)
        }
        return true
    }

    private func acceptInputDrop(_ providers: [NSItemProvider]) -> Bool {
        let files = providers.filter { $0.canLoadObject(ofClass: URL.self) }
        guard !files.isEmpty, !model.isBusy else { return false }
        Task { @MainActor in
            let urls = await FileImportDrop.urls(from: files)
            guard !urls.isEmpty, !model.isBusy else { return }
            model.addInputURLs(urls, selectingFirst: true)
        }
        return true
    }

    private func handleOutputLocation(_ location: OutputLocation) {
        switch location {
        case .sourceFolder: model.useSourceFolder()
        case .customFolder: model.useCustomFolder()
        }
    }

    private var decodingContent: some View { exportContent }

    @State private var showsDecoderFormatGuide = false
    @State private var showsDecodeQueue = true
    @State private var showsFullDecodeQueue = false

    private var exportContent: some View {
        DecodeWorkspace {
            DecodeQueueCard(items: model.queueItems, selection: model.selectedQueueItemID,
                completed: model.completedTaskCount, active: model.runningTaskCount,
                pending: model.waitingTaskCount, skipped: model.skippedTaskCount, failed: model.failedTaskCount,
                canClear: model.canClearQueue, canClearFinished: model.canClearCompletedTasks,
                locked: model.isBusy || model.canCancelRender, clear: model.clearQueue,
                clearFinished: model.clearCompletedTasks, choose: chooseInputFiles,
                fullWidth: { $0.isAC4PBDE }, showsDecodeQueue: $showsDecodeQueue,
                showsFullDecodeQueue: $showsFullDecodeQueue, rowContent: decodeQueueRow)
                .modifier(FileImportDropTarget(title: "处理队列", enabled: !model.isBusy && !model.canCancelRender,
                    itemCounts: model.$queueItems.map(\.count).eraseToAnyPublisher(), accept: acceptInputDrop))
            if showsDecodeQueue {
                VStack(alignment: .leading, spacing: 8) {
                    if model.tracks.count > 1 {
                        Picker("音轨", selection: $model.selectedTrack) {
                            ForEach(model.tracks) { track in Text(track.title).tag(track.index) }
                        }
                        .frame(maxWidth: 320)
                        .protectsWorkspaceLogoPattern()
                    }

                    if !model.status.isEmpty {
                        HStack(alignment: .top, spacing: 9) {
                            if model.isBusy { ProgressView().controlSize(.small) }
                            else if case .finished = model.phase { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green) }
                            else if case .failed = model.phase { Image(systemName: "xmark.circle.fill").foregroundStyle(.red) }
                            else { Image(systemName: "info.circle").foregroundStyle(.secondary) }
                            Text(LocalizedStringKey(model.status)).frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                        }
                    }
                    if model.isBusy && model.phase != .inspecting {
                        ProgressView(value: model.progress)
                        Text("总进度 \(Int(model.progress * 100))%")
                            .font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    if case .failed(let details) = model.phase {
                        DisclosureGroup("显示引擎错误详情") {
                            Text(details).font(.system(.footnote, design: .monospaced)).textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 5)
                        }
                        .protectsWorkspaceLogoPattern()
                    }
                    if case .finished = model.phase {
                        HStack {
                            Spacer()
                            Button("在访达中显示") {
                                if let input = model.inputURL {
                                    let outputs = model.plannedExportURLs(for: input)
                                        .filter { FileManager.default.fileExists(atPath: $0.path) }
                                    NSWorkspace.shared.activateFileViewerSelecting(outputs)
                                }
                            }
                            .protectsWorkspaceLogoPattern()
                        }
                    }
                }
            }
            AtmosDecodePanels(model: model, showsOtherDecoders: showsOtherDecoders)
            DecodePanelLayout(minimum: 320, maximumColumns: 2) {
                AtmosOutputSettingsPanel(model: model)
                outputLogPanel
            }
        }
        .animation(AppMotion.transition(reduceMotion: reduceMotion), value: model.outputMode)
        .animation(AppMotion.transition(reduceMotion: reduceMotion), value: model.engine)
        .animation(AppMotion.transition(reduceMotion: reduceMotion), value: model.queueItems.map(\.id))
    }

    private var decoderHeaderWidth: CGFloat {
        let retry: Bool
        switch navigation.page {
        case .decode360RA: retry = raDecoder.failedCount > 0
        case .decodeAudioVivid: retry = vividDecoder.failedCount > 0
        default: retry = model.failedTaskCount > 0
        }
        return retry ? 540 : (navigation.page == .atmosRendering ? 354 : 310)
    }

    private var decoderPicker: some View {
        let formats = WorkspacePage.decoderFormats
        let titles = ["杜比全景声", "360RA", "菁彩声（Audio Vivid）"]
        return WorkspaceModePicker(selection: Binding(
            get: { formats.firstIndex(of: navigation.page) ?? 0 },
            set: { navigation.page = formats[$0] }),
            labels: titles, toolTips: titles,
            accessibilityLabel: "解码格式", identifier: "decoderFormatPicker",
            imageNames: ["SidebarAtmos", "Sidebar360RA", "SidebarAudioVivid"])
            .frame(width: 180, height: WorkspaceToolbar.height)
    }

    private var decodeQueueActions: some View {
        HStack(alignment: .center, spacing: WorkspaceToolbar.spacing) {
            WorkspaceToolbarButton(label: "解码格式说明", symbol: "questionmark") {
                showsDecoderFormatGuide.toggle()
            }
            .help("解码格式说明")
            .popover(isPresented: $showsDecoderFormatGuide, arrowEdge: .bottom) {
                DolbyDecoderGuideView()
            }
            if model.failedTaskCount > 0 {
                Button("仅重试失败项（\(model.failedTaskCount)）", action: model.retryFailedTasks)
                    .disabled(!model.canRender)
                    .protectsWorkspaceLogoPattern()
            }
            DecodeStartButton(cancels: model.canCancelRender, canStart: model.canRender, reason: model.blockReason) {
                if model.canCancelRender { model.cancel() } else { model.requestRender() }
            }
        }
        .protectsWorkspaceLogoPattern()
    }

    private func decodeQueueRow(_ item: AudioQueueItem, height: CGFloat?) -> some View {
        let itemProgress = model.queueItemProgress(item)
        let matches = AtmosQueueFormat.matches(for: item)
        let formats = AtmosQueueFormat.allCases.filter { matches.contains($0) }.flatMap { format -> [String] in
            switch format {
            case .mlpFBA: return ["TrueHD"]
            case .mlpFBA16: return ["TrueHD with Atmos"]
            case .ac4: return ["AC-4 声道型"]
            case .ac4PBDE: return ["AC-4 多呈现"]
            case .ac4L3L4:
                let levels = (item.ac4PresentationLevels + [item.ac4MinimalCompatibilityLevel]).compactMap { $0 }
                return [3, 4].filter { levels.contains($0) }.map { "AC-4 L\($0)" }
            default: return [format.formatName]
            }
        }
        let status = !item.isRenderable && !formats.isEmpty ? "暂不可导出" : item.status
        let formatName = formats.isEmpty ? item.codec : formats.joined(separator: " · ")
        return HStack(spacing: 8) {
            Button { model.selectQueueItem(item.id) } label: {
                HStack(spacing: 8) {
                    queueArtwork(item)
                        .frame(width: 40, height: 40)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.displayTitle)
                            .font(.subheadline.weight(.medium))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Text(item.durationText)
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        if item.status != "待渲染" || !item.isRenderable {
                            Label(LocalizedStringKey(status), systemImage: item.status == "已完成" ? "checkmark.circle.fill" : "circle")
                                .font(.caption)
                                .foregroundStyle(item.status == "已完成" ? Color.green : Color.secondary)
                                .lineLimit(1)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(minHeight: 48)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(item.displayTitle)，\(item.durationText)，\(status)，进度 \(Int(itemProgress * 100))%")
            .disabled(model.isBusy || model.canCancelRender || (!item.isRenderable && matches.isEmpty))
            .help(item.skipReason ?? "\(item.codec) · \(item.durationText)")

            HStack(spacing: 8) {
                if item.isAC4PBDE {
                    ScrollView(.vertical) {
                        VStack(spacing: 4) {
                            ForEach(item.ac4PresentationLevels.indices, id: \.self) { index in
                                let label = item.ac4PresentationLabels[index] ?? "未知语言"
                                let title = "呈现 #\(index + 1) - \(label)"
                                Toggle(isOn: Binding(
                                    get: { item.selectedAC4Presentations.contains(index) },
                                    set: { _ in model.selectAC4Presentation(index, for: item.id) }
                                )) {
                                    Text(title)
                                        .font(.system(size: 11, weight: .medium))
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.8)
                                        .frame(maxWidth: .infinity, minHeight: 20)
                                        .contentShape(Rectangle())
                                }
                                .toggleStyle(DecodeQueueToggleStyle(outlined: true))
                                .help(title)
                            }
                        }
                        .padding(.vertical, 7)
                        .padding(.trailing, 10)
                    }
                    .frame(width: 264, height: 58)
                    .mask {
                        LinearGradient(stops: [
                            .init(color: .clear, location: 0),
                            .init(color: .black, location: 0.15),
                            .init(color: .black, location: 0.85),
                            .init(color: .clear, location: 1)
                        ], startPoint: .top, endPoint: .bottom)
                    }
                    .disabled(model.isBusy || model.canCancelRender)
                }
                VStack(alignment: .trailing, spacing: 4) {
                    Text(formatName)
                        .font(.caption)
                        .lineLimit(1)
                        .multilineTextAlignment(.trailing)
                        .help(formatName)
                    HStack(spacing: 4) {
                        if model.supportsDecodeOutput(.adm, for: item) {
                            queueOutputToggle("ADM", output: .adm, for: item, help: "导出对象解码重构的 ADM BWF")
                        }
                        if model.supportsDecodeOutput(.channels, for: item) {
                            queueOutputToggle(model.decodeLayoutName(for: item), output: .channels, for: item, help: "分别导出渲染布局的各个单声道 WAV")
                        } else if model.supportsDecodeOutput(.wav, for: item) {
                            queueOutputToggle(model.decodeLayoutName(for: item), output: .wav, for: item, help: "导出多声道 WAV")
                        }
                    }
                    .toggleStyle(DecodeQueueToggleStyle())
                    .controlSize(.mini)
                    .fixedSize()
                    if itemProgress > 0 {
                        Text("\(Int(itemProgress * 100))%")
                            .font(.footnote.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(width: item.isAC4PBDE ? 84 : nil, alignment: .trailing)
                HStack(spacing: 2) {
                    Button {
                        NSWorkspace.shared.open(model.outputFolder(for: item))
                    } label: {
                        Image(systemName: "folder")
                            .frame(width: 22, height: 26)
                    }
                    .buttonStyle(.plain)
                    .help("打开输出文件夹")
                    Button(role: .destructive) {
                        model.removeQueueItem(item.id)
                    } label: {
                        Image(systemName: "trash")
                            .frame(width: 22, height: 26)
                    }
                    .buttonStyle(.plain)
                    .help("从处理队列删除")
                    .disabled(model.isBusy)
                }
            }
            .padding(.trailing, 8)
            .modifier(ListReorderControls())
        }
        .padding(.leading, 8)
        .padding(.vertical, 5)
        .frame(height: height)
        .background {
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    WorkspacePanelSurface(fallback: Color(nsColor: .controlBackgroundColor), cornerRadius: 10)
                    Rectangle()
                        .fill(Color.accentColor.opacity(0.24))
                        .frame(width: geometry.size.width * itemProgress, height: geometry.size.height)
                        .animation(reduceMotion ? nil : .linear(duration: 0.3), value: itemProgress)
                }
                .clipShape(RoundedRectangle(cornerRadius: 10))
            }
        }
        .overlay {
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(Color.secondary.opacity(0.15), lineWidth: 1)
                .allowsHitTesting(false)
        }
        .anchorPreference(key: DecodeSelectionBounds<UUID>.self, value: .bounds) { [item.id: $0] }
        .transition(.opacity)
        .opacity(item.isRenderable ? 1 : 0.6)
        .contextMenu {
            QueueReorderMenu(itemID: item.id, orderedIDs: model.queueItems.map(\.id),
                enabled: !model.isBusy && !model.canCancelRender,
                move: { model.moveQueueItem($0, to: $1, afterTarget: $2) })
            Divider()
            Button("添加到播放列表") { player.addFiles([item.url]) }
        }
        .modifier(AtmosQueueReordering(model: model, itemID: item.id, url: item.url,
            enabled: !model.isBusy && !model.canCancelRender,
            select: { model.selectQueueItem(item.id) }))
        .protectsWorkspaceLogoPattern()
    }

    private var pageTitle: String {
        switch navigation.page {
        case .home: return navigation.page.title
        case .appleMusicDownload: return ""
        case .speakerLayout: return navigation.page.title
        case .spatialPlayback: return "空间音频播放器"
        case .atmosRendering:
            return navigation.page.title
        case .admRendering: return "Dolby Atmos 渲染器"
        case .decode360RA, .decodeAudioVivid: return navigation.page.title
        case .monitorVideoExport, .admOptimization, .settings: return navigation.page.title
        }
    }

    private func queueOutputToggle(_ title: String, output: QueueDecodeOutput, for item: AudioQueueItem, help: String) -> some View {
        let supported = model.supportsDecodeOutput(output, for: item)
        return Toggle(isOn: Binding(
            get: { supported && !item.disabledOutputs.contains(output) },
            set: { model.setDecodeOutput(output, enabled: $0, for: item.id) }
        )) {
            Text(title)
                .frame(minWidth: 26)
        }
        .disabled(!supported || model.isBusy || model.canCancelRender)
        .help(supported ? help : "此格式暂不支持该输出")
    }

    private var outputLogPanel: some View {
        DecoderOutputLogPanel(text: model.outputLog, minimumLevel: $model.minimumLogLevel,
                              hasEntries: model.hasOutputLogEntries, clear: model.clearOutputLog,
                              modulePage: .atmosRendering, usesDecodeCardStyle: true, compactHeader: true)
    }

    private func queueArtwork(_ item: AudioQueueItem) -> some View {
        Group {
            if let data = item.artworkData,
               let image = QueueArtworkImageCache.shared.image(for: item.url, data: data) {
                Image(nsImage: image).resizable().scaledToFill()
            } else {
                ZStack {
                    Color.secondary.opacity(0.12)
                    Image(systemName: "waveform")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var buildInformation: LocalizedStringKey {
        let bundle = Bundle.main
        let version = bundle.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.7.2"
        return "版本 \(version)"
    }

    private func chooseInputFiles() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.audio, .mpeg4Audio, .mpeg4Movie, .movie]
            + (["eb3"] + TrueHDInput.rawExtensions).compactMap { UTType(filenameExtension: $0, conformingTo: .audio) }
        panel.allowsOtherFileTypes = true
        panel.allowsMultipleSelection = true; panel.canChooseFiles = true; panel.canChooseDirectories = true
        panel.prompt = "添加"
        if panel.runModal() == .OK { model.addInputURLs(panel.urls) }
    }

}

private extension View {
    func liquidGlassSurface(cornerRadius: CGFloat) -> some View {
        modifier(WorkspaceGlass(shape: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)))
    }
}

@MainActor
private final class QueueArtworkImageCache {
    static let shared = QueueArtworkImageCache()
    private let images = NSCache<NSString, NSImage>()

    func image(for url: URL, data: Data) -> NSImage? {
        let key = url.standardizedFileURL.path as NSString
        if let cached = images.object(forKey: key) { return cached }
        guard let image = NSImage(data: data) else { return nil }
        images.setObject(image, forKey: key)
        return image
    }
}

private struct WorkspacePanelPosition: Equatable {
    var sidebarInset: CGFloat
    var inspectorInset: CGFloat
    var sidebarReveal: CGFloat
    var inspectorReveal: CGFloat
}

private struct WorkspacePanelTransition<Content: View>: View, Animatable {
    var position: WorkspacePanelPosition
    @ViewBuilder var content: (WorkspacePanelPosition) -> Content

    var animatableData: AnimatablePair<AnimatablePair<CGFloat, CGFloat>, AnimatablePair<CGFloat, CGFloat>> {
        get { .init(.init(position.sidebarInset, position.inspectorInset),
                    .init(position.sidebarReveal, position.inspectorReveal)) }
        set {
            position.sidebarInset = newValue.first.first
            position.inspectorInset = newValue.first.second
            position.sidebarReveal = newValue.second.first
            position.inspectorReveal = newValue.second.second
        }
    }

    var body: some View {
        // The page proposal, moving edges and artwork extensions all use this frame's values.
        content(position)
    }
}

private struct WorkspacePanels {
    static let minimumDetailWidth: CGFloat = 460
    static let sidebarWidth: CGFloat = 220
    static let preferredInspectorWidth: CGFloat = 260
    static let minimumInspectorWidth: CGFloat = 220
    static let musicGutter: CGFloat = 24

    let width: CGFloat
    let sidebarCollapsed: Bool

    var canDockSidebar: Bool { width >= Self.minimumDetailWidth + Self.sidebarWidth }
    var sidebarInset: CGFloat { canDockSidebar && !sidebarCollapsed ? Self.sidebarWidth : 0 }
    private var availableInspectorWidth: CGFloat { width - sidebarInset - Self.minimumDetailWidth }
    var canDockInspector: Bool { availableInspectorWidth >= Self.minimumInspectorWidth }
    var inspectorWidth: CGFloat {
        canDockInspector ? min(Self.preferredInspectorWidth, availableInspectorWidth) : Self.minimumInspectorWidth
    }

    static func gutter(for width: CGFloat) -> CGFloat { width < 668 ? 16 : 24 }
}

private struct DecodeQueueToggleStyle: ToggleStyle {
    var outlined = false

    func makeBody(configuration: Configuration) -> some View {
        Button {
            configuration.isOn.toggle()
        } label: {
            configuration.label
        }
        .buttonStyle(DecodeQueueButtonStyle(selected: configuration.isOn, outlined: outlined, compact: true))
        .accessibilityAddTraits(configuration.isOn ? .isSelected : [])
    }
}

struct DecodeQueueButtonStyle: ButtonStyle {
    var selected = false
    var outlined = false
    var compact = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: outlined ? 6 : 4)
        configuration.label
            .font(compact ? .system(size: 10, weight: .bold) : .callout.weight(.medium))
            .foregroundStyle(selected ? Color.white : outlined ? Color.primary : Color.accentColor)
            .padding(.horizontal, compact ? 5 : 8)
            .frame(minHeight: compact ? 17 : 24)
            .background(Color.accentColor.opacity(selected ? 1 : outlined ? 0.10 : 0.06), in: shape)
            .overlay {
                if outlined && !selected {
                    shape.strokeBorder(Color.accentColor.opacity(0.48))
                }
            }
            .contentShape(shape)
            .opacity(isEnabled ? (configuration.isPressed ? 0.74 : 1) : 0.44)
    }
}

private struct AtmosOutputSettingsPanel: View {
    @ObservedObject var model: ConversionModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            AtmosDecodeDisclosureButton(title: "输出设置", isExpanded: expanded) {
                expanded.toggle()
            }
            .protectsWorkspaceLogoPattern()
            DecodeDisclosureBody(expanded: expanded) {
                AtmosDecodeCardDivider()
                VStack(alignment: .leading, spacing: 10) {
                    Picker("保存位置", selection: $model.outputLocation) {
                        ForEach(OutputLocation.allCases) { Text(LocalizedStringKey($0.title)).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    if model.outputLocation == .sourceFolder {
                        Text("每个文件的解码结果保存在对应的原文件夹中。")
                            .font(.footnote).foregroundStyle(.secondary)
                    } else {
                        Text(model.outputFolderURL?.path ?? "请选择输出文件夹")
                            .font(.footnote).foregroundStyle(.secondary)
                            .lineLimit(2).truncationMode(.middle).textSelection(.enabled)
                        HStack {
                            Button("选择文件夹…") {
                                let panel = NSOpenPanel()
                                panel.canChooseFiles = false
                                panel.canChooseDirectories = true
                                panel.canCreateDirectories = true
                                panel.directoryURL = model.outputFolderURL
                                if panel.runModal() == .OK, let url = panel.url {
                                    model.chooseOutputFolder(url)
                                }
                            }
                            Button("打开文件夹") {
                                if let folder = model.outputFolderURL { NSWorkspace.shared.open(folder) }
                            }
                            .disabled(model.outputFolderURL == nil)
                        }
                    }
                }
                .controlSize(.small)
                .disabled(model.isBusy || model.canCancelRender)
                .protectsWorkspaceLogoPattern()
            }
        }
        .atmosDecodeCard()
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .animation(atmosDecodeDisclosureAnimation(reduceMotion: reduceMotion), value: expanded)
    }
}
