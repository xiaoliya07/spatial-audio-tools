import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers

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
    @StateObject private var musicDownload = AppleMusicDownloadModel()
    @StateObject private var monitorExportQueue = MonitorVideoExportQueue.shared
    @State private var dolbyMonitorOrbit = SpeakerMonitorOrbitState()
    @State private var raMonitorOrbit = RAMonitorOrbitState()
    @State private var speakerLayoutState = SpeakerLayoutWorkspaceState()
    @State private var monitorCanvas = MonitorCanvasReference()
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage(OtherDecoders.storageKey) private var showsOtherDecoders = false
    @AppStorage(AppAppearance.storageKey) private var appAppearance = AppAppearance.system
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        SplitColumnHost(content: workspace.modifier(AppThemeModifier()),
                        idealSize: CGSize(width: 980, height: 680),
                        extendsUnderTitlebar: true)
            .frame(minWidth: sidebarWidth + 480 + visibleInspectorWidth, minHeight: 540)
            .ignoresSafeArea(.container, edges: .top)
            .modifier(FileImportDropTarget(title: "播放列表",
                showsFeedback: false,
                itemCounts: player.$files.map(\.count).eraseToAnyPublisher(), accept: acceptPlaylistDrop))
            .toolbar(.visible, for: .windowToolbar)
            .toolbarBackground(.automatic, for: .windowToolbar)
            .modifier(WorkspacePlaybackBackground(player: player))
            .background(PlaybackKeyboardBridge(player: player).frame(width: 0, height: 0))
            .background(MainWindowControls().frame(width: 0, height: 0))
            .onChange(of: showsOtherDecoders, initial: true) { _, enabled in
                guard !enabled else { return }
                restoreStandardDecoders()
            }
            .accessibilityHidden(navigation.objectMonitorFullscreen)
            .modifier(AppThemeModifier())
    }

    private func restoreStandardDecoders() {
        if model.engine == .cavernRenderer || model.engine == .openJOC {
            model.engine = .dolbyReferencePlayer
        }
        if model.admEngine == .cavernRenderer || model.admEngine == .openJOC {
            model.admEngine = .dolbyJOC
        }
        if model.ac4ADMEngine.isExperimental { model.ac4ADMEngine = .dolbyAJOC }
        if player.decoder == .cavernRenderer || player.decoder == .openJOC {
            player.decoder = .dolbyReferencePlayer
        }
        if player.objectRenderer == .cavern || player.objectRenderer == .openJOC {
            player.objectRenderer = .dolby
        }
        if player.ac4ObjectRenderer == .macindecodeAC4 { player.ac4ObjectRenderer = .dolbyAJOC }
    }

    private func playbackInspector(selected: WorkspaceNavigation.Inspector) -> some View {
        ZStack {
            PlaybackPlaylistView(player: player, isPresented: $navigation.playlistPresented)
                .padding(.top, titlebarClearance + 12)
                .offset(x: reduceMotion || selected == .playlist ? 0 : 18)
                .opacity(selected == .playlist ? 1 : 0)
                .allowsHitTesting(navigation.inspector == .playlist)
                .accessibilityHidden(navigation.inspector != .playlist)
            PlaybackLyricsView(player: player, isPresented: navigation.inspector == .lyrics && !navigation.objectMonitorFullscreen)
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

    private let titlebarClearance: CGFloat = 36
    private let sidebarWidth: CGFloat = 220
    private let inspectorWidth: CGFloat = 260

    private var isMusicWorkspace: Bool { navigation.page == .appleMusicDownload }
    @AppStorage(WorkspacePlaybackBackground.storageKey) private var followsPlaybackBackground = false

    private var visibleInspectorWidth: CGFloat { navigation.inspectorPresented ? inspectorWidth : 0 }

    private var sidebarColorScheme: ColorScheme {
        switch appAppearance {
        case .dark: .dark
        case .light: .light
        case .system: colorScheme
        }
    }

    private var workspace: some View {
        WorkspaceInspectorAnimation(
            width: visibleInspectorWidth,
            inspector: navigation.inspector,
            animation: reduceMotion ? nil : .easeInOut(duration: 0.3)
        ) { width, selected in
            workspaceContent(inspectorWidth: width, selected: selected)
        }
    }

    private func workspaceContent(inspectorWidth visibleWidth: CGFloat, selected: WorkspaceNavigation.Inspector) -> some View {
        detailContent
            .padding(.top, isMusicWorkspace ? 0 : titlebarClearance)
            .background {
                if colorScheme == .light {
                    WorkspaceLightContentBackground(player: player, followsPlayback: followsPlaybackBackground)
                        .ignoresSafeArea(.container, edges: .vertical)
                        .allowsHitTesting(false)
                }
            }
            .padding(.leading, sidebarWidth)
            .padding(.trailing, visibleWidth)
            .overlay(alignment: .leading) {
                sidebarContent
                    .padding(.top, titlebarClearance)
                    .frame(width: sidebarWidth)
                    .frame(maxHeight: .infinity, alignment: .topLeading)
                    .background { workspacePanelBackground() }
                    .overlay(alignment: .trailing) { if !isMusicWorkspace { panelSeparator } }
            }
            .overlay(alignment: .trailing) {
                playbackInspector(selected: selected)
                    .frame(width: inspectorWidth)
                    .frame(maxHeight: .infinity, alignment: .topLeading)
                    .background { workspacePanelBackground(isInspector: true) }
                    .overlay(alignment: .leading) { if !isMusicWorkspace { panelSeparator } }
                    .offset(x: inspectorWidth - visibleWidth)
                    .allowsHitTesting(navigation.inspectorPresented)
                    .accessibilityHidden(!navigation.inspectorPresented)
            }
    }

    private var panelSeparator: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.18))
            .frame(width: 1)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    private func workspacePanelBackground(isInspector: Bool = false) -> some View {
        Group {
            if reduceTransparency {
                Color(white: sidebarColorScheme == .dark ? 0.15 : 0.88)
            } else {
                WorkspaceSidebarMaterial(colorScheme: sidebarColorScheme)
                    .overlay {
                        if sidebarColorScheme == .dark {
                            Color.black.opacity(isInspector ? 0.17 : 0.15)
                        } else {
                            Color.white.opacity(isInspector ? 0.30 : 0.34)
                        }
                    }
            }
        }
            .ignoresSafeArea(.container, edges: .vertical)
            .allowsHitTesting(false)
    }

    private var detailContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            if navigation.page != .speakerLayout && navigation.page != .appleMusicDownload && navigation.page != .spatialPlayback {
                HStack(alignment: .top) {
                    if navigation.page != .home && navigation.page != .appleMusicDownload {
                        Text(pageTitle)
                            .font(.largeTitle.weight(.semibold))
                            .contentTransition(.opacity)
                            .transition(.opacity)
                    }
                    Spacer(minLength: 12)
                    if navigation.page == .atmosRendering {
                        decodeQueueActions
                    }
                }
                .frame(minHeight: 41)
                .animation(AppMotion.transition(reduceMotion: reduceMotion), value: navigation.page)
            }
            ZStack(alignment: .topLeading) {
                PlaybackView(player: player, exportCurrentFile: exportPlaybackFile,
                             active: !navigation.objectMonitorFullscreen && navigation.page == .spatialPlayback,
                             dolbyOrbit: dolbyMonitorOrbit, raOrbit: raMonitorOrbit,
                             monitorCanvas: monitorCanvas)
                    .opacity(navigation.page == .spatialPlayback ? 1 : 0)
                    .allowsHitTesting(navigation.page == .spatialPlayback)
                    .accessibilityHidden(navigation.page != .spatialPlayback)
                if navigation.page == .home {
                    WorkspaceHomeView { navigation.page = $0 }
                        .transition(AppMotion.pageTransition(reduceMotion: reduceMotion))
                } else if navigation.page == .settings {
                    WorkspaceSettingsView()
                        .transition(AppMotion.pageTransition(reduceMotion: reduceMotion))
                } else if navigation.page == .speakerLayout {
                    SpeakerLayoutWorkspaceView(state: speakerLayoutState)
                        .transition(AppMotion.pageTransition(reduceMotion: reduceMotion))
                } else if navigation.page == .decode360RA {
                    RADecodeView(model: raDecoder, addToPlaylist: { player.addFiles([$0]) })
                        .transition(AppMotion.pageTransition(reduceMotion: reduceMotion))
                } else if navigation.page == .decodeAudioVivid {
                    RADecodeView(model: vividDecoder, addToPlaylist: { player.addFiles([$0]) })
                        .transition(AppMotion.pageTransition(reduceMotion: reduceMotion))
                } else if navigation.page == .admRendering {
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
                    appleMusicDownloadContent(inspectorWidth: visibleInspectorWidth)
                } else if navigation.page == .atmosRendering {
                    decodingContent
                        .transition(AppMotion.pageTransition(reduceMotion: reduceMotion))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            // Crossfade pages while retaining the player's native 3D host.
            .animation(AppMotion.transition(reduceMotion: reduceMotion), value: navigation.page)
        }
        .padding(.top, isMusicWorkspace ? 0 : -12)
        .modifier(WorkspaceScrollEdgeVisibility(edges: .bottom))
        .padding(.horizontal, 24)
        .overlay(alignment: .bottom) {
            GeometryReader { geometry in
                transport
                    .frame(width: min(geometry.size.width, max(420, geometry.size.width * 0.88)))
                    .frame(width: geometry.size.width, height: PlaybackTransportView.height)
                    .background {
                        MonitorWindowReveal(presented: navigation.objectMonitorFullscreen, reduceMotion: reduceMotion,
                            fillsWindow: true,
                            monitor: fullWindowPlayback.modifier(AppThemeModifier(appliesAppearance: false)),
                            transport: transport.modifier(AppThemeModifier(appliesAppearance: false)))
                    }
            }
            .frame(height: PlaybackTransportView.height)
            .padding(.horizontal, 24)
            .padding(.bottom, 20)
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

    private func appleMusicDownloadContent(inspectorWidth: CGFloat) -> some View {
        AppleMusicDownloadView(
            model: musicDownload,
            transportBottomInset: PlaybackTransportView.contentClearance,
            titlebarClearance: titlebarClearance,
            shelfInsets: EdgeInsets(top: 0, leading: sidebarWidth + 24,
                                    bottom: 0, trailing: inspectorWidth + 24)
        )
        .transition(AppMotion.pageTransition(reduceMotion: reduceMotion))
    }

    private var transport: some View {
        PlaybackTransportView(player: player, playlistPresented: Binding(
            get: { navigation.playlistPresented && !navigation.objectMonitorFullscreen },
            set: { presented in
                if presented { navigation.objectMonitorFullscreen = false }
                navigation.playlistPresented = presented
            }
        ), lyricsPresented: Binding(
            get: { navigation.lyricsPresented && !navigation.objectMonitorFullscreen },
            set: { presented in
                if presented { navigation.objectMonitorFullscreen = false }
                navigation.lyricsPresented = presented
            }
        ), showFullscreenMonitor: {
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
            VStack(alignment: .leading, spacing: 22) {
                VStack(spacing: 0) {
                    sidebarButton(.home)
                    sidebarButton(.appleMusicDownload)
                }
                sidebarSection("播放器", pages: [.spatialPlayback])
                sidebarSection("解码", pages: [.atmosRendering, .decode360RA, .decodeAudioVivid])
                sidebarSection("渲染", pages: [.admRendering])
                sidebarSection("其他", pages: [.admOptimization, .monitorVideoExport, .speakerLayout, .settings])
            }
            Spacer()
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
                    Text("用到及参考的项目\nDolby Reference Player\nDolby Atmos Renderer\nCavern · OpenJOC\nIttiam libmpegh\nLogic Pro")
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

    private func sidebarSection(_ title: String, pages: [WorkspacePage]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 9)
                .accessibilityAddTraits(.isHeader)
            VStack(spacing: 4) {
                ForEach(pages) { tab in sidebarButton(tab) }
            }
        }
    }

    private func sidebarButton(_ tab: WorkspacePage) -> some View {
        Button {
            navigation.page = tab
        } label: {
            Label {
                Text(tab.title)
                    .font(.system(size: 14, weight: navigation.page == tab ? .semibold : .regular))
                    .lineLimit(1)
            } icon: {
                WorkspaceSidebarIcon(page: tab)
            }
            .padding(.leading, 12)
            .frame(maxWidth: .infinity, minHeight: 34, alignment: .leading)
            .padding(.horizontal, 9)
            .contentShape(Rectangle())
        }
        .buttonStyle(AppPressButtonStyle())
        .background {
            if navigation.page == tab {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(Color.primary.opacity(0.11))
            }
        }
        .animation(AppMotion.feedback(reduceMotion: reduceMotion), value: navigation.page == tab)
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
    @State private var decodeQueueColumns = 2

    private var exportContent: some View {
        let previewRows = 4
        let cardHeight: CGFloat = 60
        let rowSpacing: CGFloat = 8
        let previewHeight = CGFloat(previewRows) * cardHeight + CGFloat(previewRows - 1) * rowSpacing
        return ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 0) {
                    HStack {
                        AtmosDecodeDisclosureButton(title: "处理队列", isExpanded: showsDecodeQueue) {
                            showsDecodeQueue.toggle()
                        }
                        Spacer()
                        Text("完成 \(model.completedTaskCount) · 进行中 \(model.runningTaskCount) · 等待 \(model.waitingTaskCount)")
                            .foregroundStyle(.secondary)
                        if model.skippedTaskCount > 0 {
                            Text("跳过 \(model.skippedTaskCount)").foregroundStyle(.secondary)
                        }
                        if model.failedTaskCount > 0 {
                            Text("失败 \(model.failedTaskCount)")
                                .foregroundStyle(.red)
                        }
                        Button("清除列表", action: model.clearQueue)
                            .buttonStyle(DecodeQueueButtonStyle())
                            .disabled(!model.canClearQueue)
                        Button("清除已完成", action: model.clearCompletedTasks)
                            .buttonStyle(DecodeQueueButtonStyle())
                            .disabled(!model.canClearCompletedTasks)
                        Button(showsFullDecodeQueue && showsDecodeQueue ? "收起列表" : "展开列表") {
                            withAnimation(atmosDecodeDisclosureAnimation(reduceMotion: reduceMotion)) {
                                showsFullDecodeQueue = !showsDecodeQueue || !showsFullDecodeQueue
                                showsDecodeQueue = true
                            }
                        }
                        .buttonStyle(DecodeQueueButtonStyle())
                        .disabled(model.queueItems.isEmpty)
                        .transaction { $0.animation = nil }
                    }
                    .controlSize(.small)
                    .protectsWorkspaceLogoPattern()
                    DecodeQueueReveal(progress: showsDecodeQueue ? 1 : 0) {
                        VStack(alignment: .leading, spacing: 0) {
                            AtmosDecodeCardDivider()
                            Group {
                                if model.queueItems.isEmpty {
                                    Button(action: chooseInputFiles) {
                                        VStack(spacing: 8) {
                                            Text("拖入文件或文件夹，或点击此处添加")
                                                .font(.title3.weight(.medium))
                                            Text("自动识别音频格式")
                                                .foregroundStyle(.secondary)
                                        }
                                        .multilineTextAlignment(.center)
                                        .frame(maxWidth: .infinity)
                                        .frame(height: previewHeight)
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    .disabled(model.isBusy || model.canCancelRender)
                                } else {
                                    let columns = showsFullDecodeQueue ? decodeQueueColumns : 2
                                    let rows = decodeQueueRows(columns: columns)
                                    let grid = Grid(horizontalSpacing: 8, verticalSpacing: rowSpacing) {
                                        ForEach(rows) { queueRow in
                                            let row = queueRow.items
                                            GridRow {
                                                ForEach(row) { item in
                                                    decodeQueueRow(item, height: showsFullDecodeQueue || item.isAC4PBDE ? nil : cardHeight)
                                                        .gridCellColumns(item.isAC4PBDE ? columns : 1)
                                                        .transition(.opacity)
                                                }
                                                if row.count == 1 && !row[0].isAC4PBDE {
                                                    Color.clear.gridCellColumns(columns - 1)
                                                }
                                            }
                                        }
                                    }
                                    .modifier(ReorderableList())
                                    .decodeSelectionOutline(model.selectedQueueItemID, radius: 10, lineWidth: 1,
                                                            reduceMotion: reduceMotion)
                                    if showsFullDecodeQueue {
                                        grid
                                    } else if rows.count > previewRows || model.queueItems.contains(where: \.isAC4PBDE) {
                                        ScrollView {
                                            grid
                                        }
                                        .frame(height: previewHeight)
                                    } else {
                                        grid.frame(height: previewHeight, alignment: .top)
                                    }
                                }
                            }
                            .onGeometryChange(for: Bool.self) { $0.size.width >= 900 } action: {
                                decodeQueueColumns = $0 ? 3 : 2
                            }
                        }
                    }
                    .clipped()
                    .allowsHitTesting(showsDecodeQueue)
                    .accessibilityHidden(!showsDecodeQueue)
                }
                .atmosDecodeCard()
                .clipShape(RoundedRectangle(cornerRadius: 16))
                .animation(atmosDecodeDisclosureAnimation(reduceMotion: reduceMotion), value: showsDecodeQueue)
                .animation(atmosDecodeDisclosureAnimation(reduceMotion: reduceMotion), value: showsFullDecodeQueue)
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
                                Text(model.status).frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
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
                outputLogPanel
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 8)
            .padding(.bottom, PlaybackTransportView.contentClearance)
        }
        .frame(maxWidth: .infinity)
        .animation(AppMotion.transition(reduceMotion: reduceMotion), value: model.outputMode)
        .animation(AppMotion.transition(reduceMotion: reduceMotion), value: model.engine)
        .animation(AppMotion.transition(reduceMotion: reduceMotion), value: model.queueItems.map(\.id))
    }

    private var decodeQueueActions: some View {
        HStack(alignment: .center, spacing: 16) {
            Button("这些格式都是什么东东") {
                showsDecoderFormatGuide.toggle()
            }
            .buttonStyle(DecodeQueueButtonStyle())
            .popover(isPresented: $showsDecoderFormatGuide, arrowEdge: .bottom) {
                DolbyDecoderGuideView()
            }
            if model.failedTaskCount > 0 {
                Button("仅重试失败项（\(model.failedTaskCount)）", action: model.retryFailedTasks)
                    .disabled(!model.canRender)
                    .protectsWorkspaceLogoPattern()
            }
            Button {
                if model.canCancelRender { model.cancel() } else { model.requestRender() }
            } label: {
                Label(model.canCancelRender ? "取消队列" : "开始解码", systemImage: model.canCancelRender ? "stop.fill" : "waveform")
            }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.capsule)
            .tint(decodeButtonAccent)
            .controlSize(.large)
            .disabled(!model.canCancelRender && !model.canRender)
            .help(model.canCancelRender ? "停止当前任务并取消后续队列" : (model.blockReason ?? "按列表顺序解码全部音频任务"))
            .keyboardShortcut(.return, modifiers: .command)
            .protectsWorkspaceLogoPattern()
        }
        .protectsWorkspaceLogoPattern()
    }

    private struct DecodeQueueGridRow: Identifiable {
        let id: UUID
        var items: [AudioQueueItem]
    }

    private func decodeQueueRows(columns: Int) -> [DecodeQueueGridRow] {
        var rows: [DecodeQueueGridRow] = []
        for item in model.queueItems {
            if !item.isAC4PBDE, let last = rows.indices.last,
               rows[last].items.count < columns, rows[last].items.first?.isAC4PBDE == false {
                rows[last].items.append(item)
            } else {
                rows.append(DecodeQueueGridRow(id: item.id, items: [item]))
            }
        }
        return rows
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
                            .lineLimit(showsFullDecodeQueue ? nil : 1)
                            .fixedSize(horizontal: false, vertical: showsFullDecodeQueue)
                            .truncationMode(.middle)
                        Text(item.durationText)
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        if item.status != "待渲染" || !item.isRenderable {
                            Label(status, systemImage: item.status == "已完成" ? "checkmark.circle.fill" : "circle")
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
                    ScrollView(.horizontal) {
                        LazyHGrid(rows: Array(repeating: GridItem(.fixed(17), spacing: 3), count: 2), spacing: 4) {
                            ForEach(item.ac4PresentationLevels.indices, id: \.self) { index in
                                Toggle("呈现 #\(index + 1)", isOn: Binding(
                                    get: { item.selectedAC4Presentations.contains(index) },
                                    set: { _ in model.selectAC4Presentation(index, for: item.id) }
                                ))
                                .toggleStyle(DecodeQueueToggleStyle(outlined: true))
                            }
                        }
                        .controlSize(.mini)
                    }
                    .frame(width: 148, height: 37)
                    .disabled(model.isBusy || model.canCancelRender)
                }
                VStack(alignment: .trailing, spacing: 4) {
                    Text(formatName)
                        .font(.caption)
                        .lineLimit(showsFullDecodeQueue ? nil : 1)
                        .fixedSize(horizontal: false, vertical: showsFullDecodeQueue)
                        .multilineTextAlignment(.trailing)
                        .help(formatName)
                    HStack(spacing: 4) {
                        if model.supportsDecodeOutput(.adm, for: item) {
                            queueOutputToggle("ADM", output: .adm, for: item, help: "导出对象解码重构的 ADM BWF")
                        }
                        queueOutputToggle(model.decodeLayoutName(for: item), output: .channels, for: item, help: "分别导出渲染布局的各个单声道 WAV")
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
                        .fill(Color(red: 0.70, green: 1.0, blue: 0.68).opacity(0.24))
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
                              modulePage: .atmosRendering, usesDecodeCardStyle: true)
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

    private var buildInformation: String {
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

/// Keep the animated state inside the hosting view's SwiftUI transaction.
private struct WorkspaceInspectorAnimation<Content: View>: View {
    let width: CGFloat
    let inspector: WorkspaceNavigation.Inspector?
    let animation: Animation?
    @ViewBuilder let content: (CGFloat, WorkspaceNavigation.Inspector) -> Content

    @State private var displayedWidth: CGFloat?
    @State private var lastInspector: WorkspaceNavigation.Inspector = .playlist

    var body: some View {
        content(displayedWidth ?? width, inspector ?? lastInspector)
            .onChange(of: inspector, initial: true) { _, selection in
                if let selection { lastInspector = selection }
            }
            .onChange(of: width, initial: true) { _, target in
                withAnimation(displayedWidth == nil ? nil : animation) {
                    displayedWidth = target
                }
            }
    }
}


private struct WorkspaceSidebarMaterial: NSViewRepresentable {
    let colorScheme: ColorScheme

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .hudWindow
        view.blendingMode = .withinWindow
        view.state = .active
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {
        view.appearance = NSAppearance(named: colorScheme == .dark ? .darkAqua : .aqua)
    }
}

private struct DecodeQueueReveal: Layout {
    var progress: CGFloat

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let content = subviews.first else { return .zero }
        let size = content.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        return CGSize(width: size.width, height: size.height * min(1, max(0, progress)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, anchor: .topLeading,
                              proposal: ProposedViewSize(width: bounds.width, height: nil))
    }
}

private let decodeButtonAccent = Color(red: 0.92, green: 0.18, blue: 0.15)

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

private struct DecodeQueueButtonStyle: ButtonStyle {
    var selected = false
    var outlined = false
    var compact = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorScheme) private var colorScheme

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: outlined ? 5 : 4)
        let foreground = colorScheme == .dark ? Color(red: 1, green: 0.36, blue: 0.32) : decodeButtonAccent
        configuration.label
            .font(compact ? .system(size: 10, weight: .bold) : .callout.weight(.medium))
            .foregroundStyle(selected ? Color.white : outlined ? Color.primary : foreground)
            .padding(.horizontal, compact ? 5 : 8)
            .frame(minHeight: compact ? 17 : 24)
            .background(selected ? decodeButtonAccent : decodeButtonAccent.opacity(outlined ? 0.10 : 0.06), in: shape)
            .overlay {
                if outlined && !selected {
                    shape.strokeBorder(decodeButtonAccent.opacity(0.28))
                }
            }
            .contentShape(shape)
            .opacity(isEnabled ? (configuration.isPressed ? 0.74 : 1) : 0.44)
    }
}
