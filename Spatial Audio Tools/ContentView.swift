import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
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
    @State private var decodeSidebarDropTargeted = false
    @State private var columnVisibility: NavigationSplitViewVisibility = .all
    @State private var dolbyMonitorOrbit = SpeakerMonitorOrbitState()
    @State private var raMonitorOrbit = RAMonitorOrbitState()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            SplitColumnHost(content: sidebarContent, idealSize: CGSize(width: 220, height: 680))
                .frame(minWidth: 150, minHeight: 540)
                .navigationSplitViewColumnWidth(min: 150, ideal: 220, max: 220)
                .toolbar(removing: .sidebarToggle)
        } detail: {
            SplitColumnHost(content: detailContent, idealSize: CGSize(width: 760, height: 680))
                .frame(minWidth: 480, minHeight: 540)
        }
            // An empty toolbar is discarded after removing the sidebar toggle.
            // Keep its native titlebar spacing with a noninteractive layout item.
            .toolbar {
                titlebarSpacing
            }
            .toolbar(.visible, for: .windowToolbar)
            .background(PlaybackKeyboardBridge(player: player).frame(width: 0, height: 0))
            .inspector(isPresented: Binding(
                get: { navigation.inspectorPresented },
                set: { navigation.inspectorPresented = $0 }
            )) {
                SplitColumnHost(content: playbackInspector, idealSize: CGSize(width: 260, height: 680))
                    .ignoresSafeArea(.container, edges: .top)
                    .inspectorColumnWidth(min: 230, ideal: 260, max: 380)
            }
            .animation(AppMotion.transition(reduceMotion: reduceMotion), value: navigation.inspectorPresented)
            .onReceive(player.filesImported) {
                navigation.presentImportedAudio()
            }
            .accessibilityHidden(navigation.objectMonitorFullscreen)
    }

    @ToolbarContentBuilder private var titlebarSpacing: some ToolbarContent {
        if #available(macOS 26.0, *) {
            ToolbarItem(placement: .principal) { titlebarSpacer }
                .sharedBackgroundVisibility(.hidden)
        } else {
            ToolbarItem(placement: .principal) { titlebarSpacer }
        }
    }

    private var titlebarSpacer: some View {
        Color.clear.frame(width: 1, height: 1)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    @ViewBuilder private var playbackInspector: some View {
        ZStack {
            PlaybackPlaylistView(player: player, isPresented: $navigation.playlistPresented)
                .opacity(navigation.inspector == .playlist ? 1 : 0)
                .allowsHitTesting(navigation.inspector == .playlist)
                .accessibilityHidden(navigation.inspector != .playlist)
            PlaybackLyricsView(player: player, isPresented: navigation.inspector == .lyrics && !navigation.objectMonitorFullscreen)
                // Let departing lyrics use the titlebar area instead of being
                // cut off at the hosting view's inherited safe-area boundary.
                .ignoresSafeArea(.container, edges: .top)
                .opacity(navigation.inspector == .lyrics ? 1 : 0)
                .allowsHitTesting(navigation.inspector == .lyrics)
                .accessibilityHidden(navigation.inspector != .lyrics)
        }
        .animation(AppMotion.transition(reduceMotion: reduceMotion), value: navigation.inspector)
    }

    private var detailContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top) {
                if navigation.layoutGuidePresented || navigation.page != .home {
                    Text(navigation.layoutGuidePresented ? "扬声器布局" : pageTitle)
                        .font(.largeTitle.weight(.semibold))
                        .contentTransition(.opacity)
                        .transition(.opacity)
                }
                Spacer(minLength: 12)
            }
            .frame(minHeight: 41)
            .animation(AppMotion.transition(reduceMotion: reduceMotion), value: navigation.page)
            .animation(AppMotion.transition(reduceMotion: reduceMotion), value: navigation.layoutGuidePresented)
            ZStack(alignment: .topLeading) {
                PlaybackView(player: player, exportCurrentFile: exportPlaybackFile,
                             showLayoutGuide: { navigation.layoutGuidePresented = true },
                             active: !navigation.objectMonitorFullscreen && !navigation.layoutGuidePresented && navigation.page == .spatialPlayback,
                             dolbyOrbit: dolbyMonitorOrbit, raOrbit: raMonitorOrbit,
                             objectMonitorFullscreen: Binding(get: { false }, set: { navigation.objectMonitorFullscreen = $0 }))
                    .opacity(!navigation.layoutGuidePresented && navigation.page == .spatialPlayback ? 1 : 0)
                    .allowsHitTesting(!navigation.layoutGuidePresented && navigation.page == .spatialPlayback)
                    .accessibilityHidden(navigation.layoutGuidePresented || navigation.page != .spatialPlayback)
                if navigation.layoutGuidePresented {
                    SpeakerLayoutGuideView { navigation.layoutGuidePresented = false }
                        .transition(.opacity)
                } else if navigation.page == .home {
                    WorkspaceHomeView()
                        .transition(.opacity)
                } else if navigation.page == .decode360RA {
                    RADecodeView(model: raDecoder)
                        .transition(.opacity)
                } else if navigation.page == .decodeAudioVivid {
                    RADecodeView(model: vividDecoder)
                        .transition(.opacity)
                } else if navigation.page != .spatialPlayback {
                    exportContent
                        .id(navigation.page)
                        .transition(.opacity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            // Crossfade pages while retaining the player's native 3D host.
            .animation(AppMotion.transition(reduceMotion: reduceMotion), value: navigation.page)
            .animation(AppMotion.transition(reduceMotion: reduceMotion), value: navigation.layoutGuidePresented)
            GeometryReader { geometry in
                transport
                    .frame(width: min(geometry.size.width, max(420, geometry.size.width * 0.88)))
                    .frame(width: geometry.size.width, height: PlaybackTransportView.height)
                    .background {
                        MonitorWindowReveal(presented: navigation.objectMonitorFullscreen, reduceMotion: reduceMotion,
                            monitor: FullWindowPlaybackMonitorView(player: player,
                                active: navigation.objectMonitorFullscreen,
                                dolbyOrbit: dolbyMonitorOrbit, raOrbit: raMonitorOrbit,
                                exit: { navigation.objectMonitorFullscreen = false }), transport: transport)
                    }
            }
            .frame(height: PlaybackTransportView.height)
        }
        .padding(.top, -12)
        .padding(.bottom, 20)
        .padding(.horizontal, 24)
        .onAppear {
            registerShutdown(shutdownID) { [player, model, raDecoder, vividDecoder] in
                player.stop()
                player.cancelDecodedSessions()
                player.cancelObjectSessions()
                raDecoder.cancelBatch()
                vividDecoder.cancelBatch()
                if model.isBusy || model.canCancelRender { model.cancel() }
            }
            configurePage(navigation.page)
        }
        .onChange(of: navigation.page) { _, page in configurePage(page) }
        .onChange(of: model.outputMode) { _, _ in model.updateOutputNames() }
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
            navigation.toggleFullscreenMonitor()
        })
    }

    private func configurePage(_ page: WorkspacePage) {
        navigation.objectMonitorFullscreen = false
        navigation.layoutGuidePresented = false
        switch page {
        case .atmosRendering: model.setOutputMode(navigation.atmosOutputMode)
        case .admRendering: model.setOutputMode(.admBWFAtmos)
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
        model.addInputURLs([url])
        navigation.atmosOutputMode = .speakerLayout
        navigation.page = .atmosRendering
    }

    private var sidebarContent: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 22) {
                sidebarButton(.home)
                sidebarSection("播放器", pages: [.spatialPlayback])
                sidebarSection("解码", pages: [.atmosRendering, .decode360RA, .decodeAudioVivid])
                sidebarSection("渲染", pages: [.admRendering])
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
                Image(systemName: tab.symbol)
                    .font(.system(size: 16, weight: .regular))
                    .foregroundStyle(.pink)
                    .frame(width: 20)
            }
            .padding(.leading, 12)
            .frame(maxWidth: .infinity, minHeight: 34, alignment: .leading)
            .padding(.horizontal, 9)
            .contentShape(Rectangle())
        }
        .buttonStyle(AppPressButtonStyle())
        .background {
            if navigation.page == tab || (tab == .atmosRendering && decodeSidebarDropTargeted) {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(Color.primary.opacity(0.11))
            }
        }
        .animation(AppMotion.feedback(reduceMotion: reduceMotion), value: navigation.page == tab)
        .animation(AppMotion.feedback(reduceMotion: reduceMotion), value: decodeSidebarDropTargeted)
        .onDrop(of: tab == .atmosRendering ? [UTType.fileURL] : [],
                isTargeted: tab == .atmosRendering ? $decodeSidebarDropTargeted : nil) { providers in
            acceptInputDrop(providers, navigateToDecode: true)
        }
    }

    private func acceptInputDrop(_ providers: [NSItemProvider], navigateToDecode: Bool = false) -> Bool {
        let files = providers.filter { $0.canLoadObject(ofClass: URL.self) }
        guard !files.isEmpty, !model.isBusy else { return false }
        Task { @MainActor in
            var urls: [URL] = []
            for provider in files {
                let url: URL? = await withCheckedContinuation { continuation in
                    _ = provider.loadObject(ofClass: URL.self) { url, _ in
                        continuation.resume(returning: url)
                    }
                }
                if let url, url.isFileURL { urls.append(url) }
            }
            guard !urls.isEmpty, !model.isBusy else { return }
            if navigateToDecode {
                navigation.layoutGuidePresented = false
                navigation.objectMonitorFullscreen = false
                navigation.page = .atmosRendering
            }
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

    private var exportContent: some View {
        VStack {
            if navigation.page == .atmosRendering {
                Picker("输出方式", selection: Binding(
                    get: { navigation.atmosOutputMode },
                    set: { mode in
                        navigation.atmosOutputMode = mode
                        model.setOutputMode(mode)
                    }
                )) {
                    Text("扬声器布局").tag(RenderOutputMode.speakerLayout)
                    Text("重构 ADM").tag(RenderOutputMode.admBWFAtmos)
                }
                .pickerStyle(.segmented)
                .disabled(model.isBusy)
                .padding(.horizontal, 18)
            }
            Form {
                Section("渲染设置") {
                    Text(model.outputMode == .speakerLayout ? "Upmix / Downmix" : "ADM BWF")
                        .font(.headline)
                        .foregroundStyle(.secondary)

                    if model.outputMode == .speakerLayout {
                        Picker("扬声器布局", selection: $model.layout) {
                            ForEach(model.availableLayouts) { layout in
                                Text("\(layout.name) (\(layout.channels)声道)  \(layout.channelOrder)").tag(layout)
                            }
                        }
                        .disabled(model.isBusy)

                        HStack {
                            Text("渲染引擎")
                            Spacer()
                            Picker("渲染引擎", selection: $model.engine) {
                                ForEach(RenderEngine.speakerEngines) { engine in Text(engine.title).tag(engine) }
                            }
                            .pickerStyle(.menu)
                            .labelsHidden()
                            .disabled(model.isBusy)
                        }

                        if !model.outputMultichannel && !model.outputMonoFiles {
                            Label("至少选择一种音频输出。", systemImage: "exclamationmark.triangle.fill").font(.footnote).foregroundStyle(.orange)
                        }
                    } else {
                        HStack {
                            Text("ADM BWF 引擎")
                            Spacer()
                            Picker("ADM BWF 引擎", selection: $model.engine) {
                                ForEach(RenderEngine.admEngines) { engine in Text(engine.title).tag(engine) }
                            }
                            .pickerStyle(.menu)
                            .labelsHidden()
                            .disabled(model.isBusy)
                        }
                        if model.engine == .dolbyJOC {
                            Toggle("兼容模式", isOn: $model.dolbyResearchCompatibility)
                                .toggleStyle(.switch).disabled(model.isBusy)
                                .help(ADMVisualizationEngine.dolby.help + "兼容模式仅允许已知 codecdatae 差异；无法映射的 renderer trim 仍会明确报告，不回退到其他引擎。")
                        }
                    }
                }

                Section("导出设置") {
                    HStack(alignment: .top, spacing: 28) {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("保存位置").foregroundStyle(.secondary)
                            HStack(alignment: .top, spacing: 12) {
                                Button("选择自定义文件夹", action: chooseOutputFolder)
                                    .frame(maxWidth: .infinity)
                                    .buttonStyle(.bordered)
                                    .tint(model.outputLocation == .customFolder ? .accentColor : .secondary)
                                    .disabled(model.isBusy)
                                .frame(maxWidth: .infinity)
                            }
                            Text(model.outputFolderURL?.path ?? "请选择自定义文件夹")
                                .font(.footnote).foregroundStyle(.secondary).lineLimit(2).truncationMode(.middle)
                                .textSelection(.enabled)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)

                        if model.outputMode == .speakerLayout {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("音频输出（可多选）").foregroundStyle(.secondary)
                                Toggle("\(model.layout.name) 多声道 \(model.speakerOutputExtension.uppercased())", isOn: $model.outputMultichannel)
                                Toggle("\(model.layout.name) 拆分为单声道 WAV", isOn: $model.outputMonoFiles)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .disabled(model.isBusy)
                        } else {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("输出文件").foregroundStyle(.secondary)
                                Text("ADM BWF (Dolby Atmos)")
                                Text(model.outputURL?.lastPathComponent ?? "等待选择源音频")
                                    .font(.footnote).foregroundStyle(.secondary).lineLimit(2).truncationMode(.middle)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    if model.outputMode == .speakerLayout {
                        Text(outputSummary).font(.footnote).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                }

                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        if model.queueItems.isEmpty {
                            Button(action: chooseInputFiles) {
                            Text(model.isFilteringInputs
                                 ? "正在检查音轨编码，只会把含 E-AC-3 JOC 音轨的文件加入列表…"
                                 : "拖入音频文件或文件夹；列表只保留含 E-AC-3 JOC 音轨的文件。")
                                .font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.vertical, 10)
                                .frame(minHeight: 80)
                                .contentShape(Rectangle())
                            }.buttonStyle(.plain).disabled(model.isBusy)
                        }
                        ForEach(model.queueItems) { item in
                            let itemProgress = model.queueItemProgress(item)
                            HStack(spacing: 8) {
                                Button { model.selectQueueItem(item.id) } label: {
                                    HStack(spacing: 12) {
                                        queueArtwork(item)
                                            .frame(width: 40, height: 40)
                                            .clipShape(RoundedRectangle(cornerRadius: 7))
                                        VStack(alignment: .leading, spacing: 4) {
                                            Text(item.url.lastPathComponent)
                                                .font(.body.weight(.medium))
                                                .lineLimit(1)
                                                .truncationMode(.middle)
                                            Label(item.status, systemImage: item.status == "已完成" ? "checkmark.circle.fill" : "circle")
                                                .font(.footnote)
                                                .foregroundStyle(item.status == "已完成" ? Color.green : Color.secondary)
                                        }
                                        Spacer(minLength: 8)
                                        if itemProgress > 0 {
                                            Text("\(Int(itemProgress * 100))%")
                                                .font(.footnote.monospacedDigit())
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                    .padding(.leading, 8)
                                    .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("\(item.url.lastPathComponent)，\(item.status)，进度 \(Int(itemProgress * 100))%")
                                .disabled(model.isBusy)
                                HStack(spacing: 2) {
                                    Button {
                                        NSWorkspace.shared.open(model.outputFolder(for: item))
                                    } label: {
                                        Image(systemName: "folder")
                                            .frame(width: 26, height: 26)
                                    }
                                    .buttonStyle(.plain)
                                    .help("打开输出文件夹")
                                    Button(role: .destructive) {
                                        model.removeQueueItem(item.id)
                                    } label: {
                                        Image(systemName: "trash")
                                            .frame(width: 26, height: 26)
                                    }
                                    .buttonStyle(.plain)
                                    .help("从处理队列删除")
                                    .disabled(model.isBusy)
                                }
                                .padding(.trailing, 5)
                            }
                            .padding(.vertical, 2)
                            .background {
                                GeometryReader { geometry in
                                    ZStack(alignment: .leading) {
                                        RoundedRectangle(cornerRadius: 10)
                                            .fill(Color(nsColor: .controlBackgroundColor))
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
                                    .strokeBorder(item.id == model.selectedQueueItemID ? Color.accentColor.opacity(0.5) : Color.secondary.opacity(0.15), lineWidth: 1)
                            }
                            .animation(AppMotion.feedback(reduceMotion: reduceMotion), value: item.id == model.selectedQueueItemID)
                            .transition(.opacity)
                        }
                        if model.tracks.count > 1 {
                            Picker("音轨", selection: $model.selectedTrack) {
                                ForEach(model.tracks) { track in Text(track.title).tag(track.index) }
                            }
                        }
                        Divider().padding(.vertical, 2)
                        HStack(alignment: .top, spacing: 9) {
                            if model.isBusy { ProgressView().controlSize(.small) }
                            else if case .finished = model.phase { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green) }
                            else if case .failed = model.phase { Image(systemName: "xmark.circle.fill").foregroundStyle(.red) }
                            else { Image(systemName: "info.circle").foregroundStyle(.secondary) }
                            Text(model.status).frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                        }
                        if model.isBusy && model.phase != .inspecting {
                            ProgressView(value: model.progress)
                            Text("总进度 \(Int(model.progress * 100))%")
                                .font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
                        }
                        if let reason = model.blockReason {
                            Label(reason, systemImage: "arrow.turn.down.right").font(.footnote).foregroundStyle(.secondary)
                        }
                        if case .failed(let details) = model.phase {
                            DisclosureGroup("显示引擎错误详情") {
                                Text(details).font(.system(.footnote, design: .monospaced)).textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 5)
                            }
                        }
                        if case .finished = model.phase {
                            HStack { Spacer(); Button("在访达中显示") { if let outputURL = model.outputURL { NSWorkspace.shared.activateFileViewerSelecting([outputURL]) } } }
                        }
                    }
                    .background(windowState.isDropTargeted ? Color.accentColor.opacity(0.08) : .clear,
                                in: RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.secondary.opacity(0.5), style: StrokeStyle(lineWidth: 1, dash: [7, 5])))
                } header: {
                    HStack {
                        Text("处理队列")
                        Spacer()
                        Text("完成 \(model.completedTaskCount) · 进行中 \(model.runningTaskCount) · 等待 \(model.waitingTaskCount)")
                            .foregroundStyle(.secondary)
                        if model.failedTaskCount > 0 {
                            Text("失败 \(model.failedTaskCount)")
                                .foregroundStyle(.red)
                        }
                        Button("清除已完成", action: model.clearCompletedTasks)
                            .disabled(!model.canClearCompletedTasks)
                    }
                }

            }
            .formStyle(.grouped)
            .frame(maxWidth: .infinity)
            .scrollContentBackground(.hidden)
            .animation(AppMotion.transition(reduceMotion: reduceMotion), value: model.outputMode)
            .animation(AppMotion.transition(reduceMotion: reduceMotion), value: model.engine)
            .animation(AppMotion.transition(reduceMotion: reduceMotion), value: model.queueItems.map(\.id))
            .animation(AppMotion.feedback(reduceMotion: reduceMotion), value: windowState.isDropTargeted)
            outputLogPanel
            HStack(alignment: .center, spacing: 16) {
                Spacer()
                if model.failedTaskCount > 0 {
                    Button("仅重试失败项（\(model.failedTaskCount)）", action: model.retryFailedTasks)
                        .disabled(!model.canRender)
                }
                Button {
                    if model.canCancelRender { model.cancel() } else { model.requestRender() }
                } label: {
                    Label(model.canCancelRender ? "取消队列" : "渲染全部任务（\(model.queueItems.count)）", systemImage: model.canCancelRender ? "stop.fill" : "waveform")
                        .frame(minWidth: 150)
                }
                .buttonStyle(.borderedProminent).controlSize(.large)
                .disabled(model.phase == .inspecting || (!model.canCancelRender && !model.canRender))
                .help(model.canCancelRender ? "停止当前任务并取消后续队列" : (model.blockReason ?? "按列表顺序渲染全部音频任务"))
                .keyboardShortcut(.return, modifiers: .command)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 8)
        }
        .onDrop(of: [.fileURL], isTargeted: $windowState.isDropTargeted) { providers in
            acceptInputDrop(providers)
        }
    }

    private var pageTitle: String {
        switch navigation.page {
        case .home: return navigation.page.title
        case .spatialPlayback: return "空间音频播放器"
        case .atmosRendering:
            return "Dolby Atmos 解码"
        case .admRendering: return "将 ADM BWF 编码为空间音频"
        case .decode360RA, .decodeAudioVivid: return navigation.page.title
        }
    }

    private var outputLogPanel: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text("输出日志").font(.footnote.weight(.medium)).foregroundStyle(.secondary)
                Spacer()
                Picker("最低等级", selection: $model.minimumLogLevel) {
                    ForEach(OutputLogLevel.allCases) { level in Text(level.rawValue).tag(level) }
                }.pickerStyle(.menu).fixedSize()
            }
            ScrollView {
                Text(model.outputLog.isEmpty ? "暂无符合当前等级的日志" : model.outputLog)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: 90)
            .padding(7)
            .background(Color(nsColor: .textBackgroundColor).opacity(0.65), in: RoundedRectangle(cornerRadius: 6))
        }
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

    private var outputSummary: String {
        var parts: [String] = []
        if model.outputMultichannel, let url = model.outputURL { parts.append("多声道 \(model.speakerOutputExtension.uppercased())：\(url.lastPathComponent)") }
        return parts.joined(separator: "  ·  ")
    }

    private var buildInformation: String {
        let bundle = Bundle.main
        let version = bundle.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.6.2"
        return "版本 \(version)"
    }

    private func chooseInputFiles() {
        let panel = NSOpenPanel(); panel.allowedContentTypes = [.audio, .mpeg4Audio, .mpeg4Movie, .movie]
        panel.allowsMultipleSelection = true; panel.canChooseFiles = true; panel.canChooseDirectories = true
        panel.prompt = "添加"
        if panel.runModal() == .OK { model.addInputURLs(panel.urls) }
    }

    private func chooseOutputFolder() {
        let panel = NSOpenPanel(); panel.canChooseFiles = false; panel.canChooseDirectories = true
        panel.canCreateDirectories = true; panel.allowsMultipleSelection = false; panel.prompt = "选择自定义文件夹"
        if panel.runModal() == .OK, let url = panel.url { model.chooseOutputFolder(url) }
    }
}

private extension View {
    @ViewBuilder
    func liquidGlassSurface(cornerRadius: CGFloat) -> some View {
        if #available(macOS 26.0, *) {
            self.glassEffect(.regular, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        } else {
            self.background(.ultraThinMaterial,
                            in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        }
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
