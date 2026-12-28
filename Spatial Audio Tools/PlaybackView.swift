import SwiftUI
import Combine

struct PlaybackView: View {
    var toolbarInset: CGFloat = 0
    @AppStorage(OtherDecoders.storageKey) private var showsOtherDecoders = false
    @ObservedObject var player: PlaybackModel
    var exportCurrentFile: (URL) -> Void = { _ in }
    var active = true
    // The classified input selects the visualizer, independently of navigation.
    private var usesAC4ChannelSettings: Bool { player.isAC4ChannelBased || player.isAC4IMS }
    private var usesSpeakerMonitor: Bool { !player.isTrueHDAtmos && (player.isTrueHDInput || player.isMPEGH || player.isChannelAudio || usesAC4ChannelSettings) }
    var dolbyOrbit: SpeakerMonitorOrbitState? = nil
    @State private var localRAOrbit = RAMonitorOrbitState()
    var raOrbit: RAMonitorOrbitState? = nil
    var monitorCanvas: MonitorCanvasReference? = nil
    @FocusState private var playbackFocused: Bool
    @State private var outputLogExpanded = false
    @State private var objectMonitorExpanded = true
    @State private var showsRoom = false
    @State private var monitorFullscreen = false
    @State private var topFadeProgress = 0.0
    private let topFadeHeight: CGFloat = 22

    @AppStorage("playbackModuleOrder") private var savedOrder = "monitor,settings,tracks,log"
    @State private var moduleFrames: [PlayerModule: CGRect] = [:]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @GestureState private var dragTranslation: CGFloat = 0
    @GestureState private var dragPoint: CGPoint?
    @GestureState private var dragging: PlayerModule?
    private func destination(for source: PlayerModule, at point: CGPoint) -> Int {
        moduleOrder.filter { $0 != source }.filter { module in
            guard let frame = moduleFrames[module] else { return false }
            return point.y > frame.midY
        }.count
    }
    private func insert(_ module: PlayerModule, at index: Int) {
        var order = moduleOrder.filter { $0 != module }
        order.insert(module, at: index)
        guard order != moduleOrder else { return }
        let savedModules = order.flatMap { $0 == .monitor ? [PlayerModule.monitor, .settings] : [$0] }
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
            savedOrder = savedModules.map(\.rawValue).joined(separator: ",")
        }
    }
    private func neighborOffset(_ module: PlayerModule) -> CGFloat {
        guard let dragging, dragging != module, let dragPoint,
              let source = moduleOrder.firstIndex(of: dragging),
              let index = moduleOrder.firstIndex(of: module),
              let frame = moduleFrames[dragging] else { return 0 }
        let target = destination(for: dragging, at: dragPoint)
        let distance = frame.height + 16
        if source < index && index <= target { return -distance }
        if target <= index && index < source { return distance }
        return 0
    }
    private var moduleOrder: [PlayerModule] {
        var order = savedOrder.split(separator: ",").compactMap { PlayerModule(rawValue: String($0)) }
        if order.count == 3 && Set(order).count == 3 && !order.contains(.log) {
            order.append(.log)
        }
        if order.count != PlayerModule.allCases.count || Set(order).count != order.count {
            order = PlayerModule.allCases
        }
        // Keep the paired row at the earlier of the two saved positions.
        if let first = order.firstIndex(where: { $0 == .monitor || $0 == .settings }),
           let second = order.lastIndex(where: { $0 == .monitor || $0 == .settings }) {
            order[first] = .monitor
            order.remove(at: second)
        }
        return order
    }

    @ViewBuilder private func moduleView(_ module: PlayerModule) -> some View {
        switch module {
        case .monitor:
            PlaybackMonitorSettingsLayout {
                monitorSection(fullscreen: false)
                settingsSection
            }
        case .settings: EmptyView()
        case .tracks:
            PlaybackWaveforms(file: player.file, channelNames: player.channelAudioInfo?.names ?? [],
                                      objectState: player.objectMonitor, pages: player.trackPages,
                                      pbdePlayer: player.isAC4MultiPresentation ? player : nil,
                                      spatialElements: player.isTrueHDAtmos ? AnyView(
                                        TrueHDElementRows(player: player, active: active)) : nil,
                                      lfeInObjects: player.isAC4AJOC || player.inputFormat == "E-AC-3 JOC",
                                      decodedSource: player.waveformObjectSession, duration: player.duration,
                                      active: active, playbackRunning: player.playing && !player.paused,
                                      clock: player.clock, seek: player.seek(to:), meters: renderMeters,
                                      coreMeters: coreMeters, meterOnly: player.isTrueHDInput || player.isMPEGH || player.isAC4IMS || player.isAC4ChannelBased,
                                      showsWaveformProgress: player.isADMBWF,
                                      prefersStereoMeters: usesAC4ChannelSettings && player.meterLayout.channels == 2,
                                      reorderGesture: reorderGesture(for: .tracks))
        case .log:
            PlaybackSection(title: "输出日志", expanded: $outputLogExpanded,
                            reorderGesture: reorderGesture(for: .log), moduleVerticalInset: 12) {
                if outputLogExpanded {
                    DecoderOutputLogView(log: player.outputLog, showsTitle: false)
                }
            }
            .modifier(PlaybackModuleSurface())
        }
    }

    var body: some View {
        modules
        .task(id: RenderWaveformTaskID(active: active,
                                       session: active ? player.meterWaveformSession.map(ObjectIdentifier.init) : nil,
                                       duration: player.duration, names: player.meterNames(for360RA: player.isMPEGH)),
              priority: .background) {
            guard active, let session = player.meterWaveformSession, player.duration > 0 else { return }
            await player.renderMeterWaveforms.update(session: session, duration: player.duration,
                                                      names: player.meterNames(for360RA: player.isMPEGH))
        }
        .task(id: player.isAC4MultiPresentation ? player.file : nil) {
            guard player.isAC4MultiPresentation, let file = player.file else { return }
            await player.loadPBDECatalogue(for: file)
        }
        .task(id: TrueHDWaveformSource(file: player.isTrueHDInput && active ? player.file : nil,
                                       track: player.classifiedAudioTrackIndex,
                                       layout: player.meterLayout, duration: player.duration)) {
            guard active else { return }
            await player.prepareTrueHDMeterWaveforms()
        }
        .task(id: TrueHDCaptureSource(file: player.isTrueHDAtmos && active ? player.file : nil,
                                     track: player.classifiedAudioTrackIndex)) {
            guard active else { return }
            await player.loadTrueHDSpatialCapture()
        }
        .focusable()
        .focusEffectDisabled()
        .focused($playbackFocused)
        .onAppear { playbackFocused = true }
    }

    private func reorderGesture(for module: PlayerModule) -> AnyGesture<DragGesture.Value> {
        AnyGesture(
            DragGesture(minimumDistance: 4, coordinateSpace: .named("playbackModules"))
                .updating($dragging) { _, state, _ in state = module }
                .updating($dragTranslation) { value, state, _ in state = value.translation.height }
                .updating($dragPoint) { value, state, _ in state = value.location }
                .onEnded { value in insert(module, at: destination(for: module, at: value.location)) }
        )
    }

    private var modules: some View {
        VStack(alignment: .leading, spacing: 12) {
            title.frame(minHeight: WorkspaceToolbar.height)
                .padding(.leading, toolbarInset)
            GeometryReader { _ in
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        ForEach(moduleOrder, id: \.self) { module in
                            moduleView(module)
                                .opacity(dragging == module ? 0.94 : 1)
                                .offset(y: neighborOffset(module))
                                .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: neighborOffset(module))
                                .offset(y: dragging == module ? dragTranslation : 0)
                                .zIndex(dragging == module ? 1 : 0)
                                // Measure the layout slot outside the animated offsets.
                                .background {
                                    Color.clear.onGeometryChange(for: CGRect.self) {
                                        $0.frame(in: .named("playbackModules"))
                                    } action: { moduleFrames[module] = $0 }
                                }
                        }
                    }
                    .coordinateSpace(name: "playbackModules")
                    .padding(.trailing, 2)
                    .onGeometryChange(for: Double.self) { geometry in
                        let offset = -geometry.frame(in: .named("playbackViewport")).minY
                        return min(1, max(0, offset / topFadeHeight))
                    } action: { progress in
                        topFadeProgress = progress
                    }
                }
                .contentMargins(.bottom, PlaybackTransportView.contentClearance, for: .scrollContent)
                .modifier(WorkspaceScrollEdgeVisibility(edges: .top))
                .coordinateSpace(name: "playbackViewport")
                .mask(alignment: .top) {
                    VStack(spacing: 0) {
                        LinearGradient(colors: [.black.opacity(1 - topFadeProgress), .black],
                                       startPoint: .top, endPoint: .bottom)
                            .frame(height: topFadeHeight)
                        Color.black
                    }
                }
                .opacity(monitorFullscreen ? 0 : 1)
                .allowsHitTesting(!monitorFullscreen)
                .accessibilityHidden(monitorFullscreen)
                .overlay(alignment: .topLeading) {
                    if monitorFullscreen {
                        monitorSection(fullscreen: true)
                            .padding(.trailing, 2)
                            .padding(.bottom, PlaybackTransportView.contentClearance + 6)
                    }
                }
            }
        }
    }

    private struct TrueHDCaptureSource: Equatable {
        let file: URL?
        let track: Int
    }

    private struct TrueHDWaveformSource: Equatable {
        let file: URL?
        let track: Int
        let layout: RenderLayout
        let duration: Double
    }

    private struct RenderWaveformTaskID: Hashable {
        let active: Bool
        let session: ObjectIdentifier?
        let duration: Double
        let names: [String]
    }

    private var title: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: WorkspaceToolbar.spacing) {
                playbackTitle
                Spacer(minLength: 0)
                outputOptions
            }
            VStack(alignment: .leading, spacing: 6) {
                playbackTitle
                outputOptions
            }
        }
    }

    private var playbackTitle: some View {
        Text("空间音频播放器").font(.largeTitle.weight(.semibold)).fixedSize()
    }

    private var outputOptions: some View {
        PlaybackOutputOptions(player: player).font(.callout).controlSize(.small)
    }

    private func monitorSection(fullscreen: Bool) -> some View {
        PlaybackSection(title: showsRoom ? "虚拟房间" : usesSpeakerMonitor ? "3D 扬声器监视器" : "3D 对象监视器",
                        expanded: fullscreen ? .constant(true) : $objectMonitorExpanded,
                        fullscreen: fullscreen,
                        toggleFullscreen: { monitorFullscreen.toggle() },
                        reorderGesture: reorderGesture(for: .monitor),
                        trailingAccessory: AnyView(Button {
                            showsRoom.toggle()
                        } label: {
                            Label(showsRoom ? "返回监视器" : "虚拟房间", systemImage: showsRoom ? "cube" : "house")
                        }.buttonStyle(.borderless).fixedSize()), contentTopOverflow: 30) {
            if fullscreen || !monitorFullscreen {
                Group {
                    if showsRoom {
                        ListeningRoomView(active: active && (fullscreen || objectMonitorExpanded))
                            .frame(height: fullscreen ? nil : PlaybackMonitorMetrics.embeddedHeight)
                    } else if usesSpeakerMonitor {
                        speakerMonitor(fullscreen: fullscreen)
                    } else {
                        objectMonitor(fullscreen: fullscreen)
                    }
                }
                .frame(maxHeight: fullscreen ? .infinity : nil)
            } else {
                Color.clear.frame(height: PlaybackMonitorMetrics.embeddedHeight)
            }
        }
        .modifier(PlaybackModuleSurface())
    }

    private func speakerMonitor(fullscreen: Bool = false) -> RAPlaybackMonitorView {
        RAPlaybackMonitorView(player: player, fullscreen: fullscreen,
                    active: active && (fullscreen || objectMonitorExpanded), sharedOrbit: raOrbit ?? localRAOrbit,
                    canvasReference: monitorCanvas, unifiedWorkspace: true)
    }

    private func objectMonitor(fullscreen: Bool = false) -> PlaybackObjectMonitorView {
        PlaybackObjectMonitorView(state: player.objectMonitor, renderer: player.isAC4AJOC ? $player.ac4ObjectRenderer : $player.objectRenderer,
                    dolbyResearchCompatibility: $player.dolbyResearchCompatibility,
                    directADM: player.isADMBWF, audioVivid: player.isAudioVivid,
                    ac4AJOC: player.isAC4AJOC,
                    spatialFrameProvider: player.isTrueHDAtmos ? { player.trueHDMonitorFrame() } : nil,
                    spatialObjectSolo: { player.toggleTrueHDMonitorSolo($0) },
                    spatialSoloIDs: { player.trueHDMonitorSoloIDs },
                    fixedDecoderTitle: player.isTrueHDAtmos ? "Dolby TrueHD" : player.isAC4IMS ? "Dolby AC-4 IMS" : nil,
                    meterOptions: meterOptions,
                    active: active && (fullscreen || objectMonitorExpanded),
                    fullscreen: fullscreen, sharedOrbit: dolbyOrbit,
                    drawsWorkspaceSurface: false, canvasReference: monitorCanvas)
    }

    private var settingsSection: some View {
        PlaybackSection(title: "输出设置", expanded: $objectMonitorExpanded,
                        reorderGesture: reorderGesture(for: .monitor)) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if player.isMPEGH {
                        Picker("解码引擎", selection: $player.mpegHEngine) {
                            ForEach(MPEGHEngine.menuOptions(showingOtherDecoders: showsOtherDecoders), id: \.self) { Text($0.title).tag($0) }
                        }
                        Picker("扬声器布局", selection: $player.mpegHLayout) {
                            ForEach(RASpeakerLayout.all, id: \.cicp) { Text($0.title).tag($0) }
                        }
                    }
                    if player.offersAC4SpeakerRenderer {
                        MonitorSettingField("扬声器渲染") {
                            Picker("扬声器渲染", selection: $player.ac4SpeakerRenderer) {
                                Text(AC4SpeakerRenderer.ajoctest.rawValue).tag(AC4SpeakerRenderer.ajoctest)
                                Text(AC4SpeakerRenderer.dolbyAC4.rawValue).tag(AC4SpeakerRenderer.dolbyAC4)
                            }
                            .labelsHidden()
                            .pickerStyle(.segmented)
                        }
                        #if !BINAURAL_APP
                        MonitorSettingField("输出设备") {
                            Picker("输出设备", selection: $player.ac4SpeakerDevice) {
                                Text("系统默认").tag(UInt32(0))
                                ForEach(BinauralDevice.outputs()) { device in
                                    Text(device.name).tag(device.id)
                                }
                            }
                            .labelsHidden()
                        }
                        if !player.outputLayoutNote.isEmpty {
                            Text(player.outputLayoutNote)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        #endif
                    }
                    if usesSpeakerMonitor && !player.usesDolbyChannelSettings {
                        let monitor = speakerMonitor()
                        Text("监视器选项").font(.callout.weight(.medium)).foregroundStyle(.secondary)
                        monitor.workspaceSettings
                        Divider()
                        Text("播放选项").font(.callout.weight(.medium)).foregroundStyle(.secondary)
                        defaultOutputSetting
                    } else {
                        objectMonitor().workspaceSettings(channelBased: usesSpeakerMonitor) {
                            defaultOutputSetting
                                .disabled(!player.supportsAtmosPassthrough && !player.isAudioVivid && !player.usesSystemALACPlayback)
                                .opacity(player.supportsAtmosPassthrough || player.isAudioVivid || player.usesSystemALACPlayback ? 1 : 0.5)
                        }
                    }
                }
                .padding(.top, 8)
            }
            .defaultScrollAnchor(.top)
        }
        .font(.callout)
        .controlSize(.small)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .modifier(PlaybackModuleSurface())
    }

    private var trueHDBaseLayoutPicker: some View {
        MonitorSettingField("基础层布局") {
            Picker("基础层布局", selection: $player.layout) {
                ForEach(player.availableSpeakerLayouts) { Text($0.name).tag($0) }
            }
            .labelsHidden()
            .pickerStyle(.segmented)
        }
    }

    private var defaultOutputSetting: some View {
        MonitorSettingField("默认输出") {
            Picker("默认输出", selection: $player.defaultAudioOutput) {
                ForEach(PlaybackOutputOptions.outputs, id: \.self) { output in
                    Text(output.title).tag(output)
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
        }
    }

    private var coreMeters: AnyView? {
        guard player.trackPages.contains(.core), let file = player.file else { return nil }
        if player.isTrueHDAtmos {
            return AnyView(PlaybackCoreMeters(player: player, file: file, presentation: nil,
                                              clock: player.clock, seek: player.seek(to:),
                                              active: active, objectState: player.objectMonitor))
        }
        if !player.isAC4AJOC && player.inputFormat != "E-AC-3 JOC" {
            if (player.isAudioVivid && player.meterNames.isEmpty) || (player.isMPEGH && player.trackPages.contains(.object)) {
                return AnyView(Text("当前解码器未提供基础层 PCM").foregroundStyle(.secondary))
            }
            if player.isTrueHDBase {
                return AnyView(VStack {
                    trueHDBaseLayoutPicker
                    channelMeterModule
                })
            }
            return AnyView(channelMeterModule)
        }
        return AnyView(PlaybackCoreMeters(player: player, file: file, presentation: player.isAC4AJOC ? player.activeAC4PresentationIndex : nil,
                                          clock: player.clock, seek: player.seek(to:), active: active, objectState: player.objectMonitor))
    }

    private var channelMeterModule: some View {
        DecodedMeterWaveforms(session: player.meterWaveformSession, duration: player.duration,
                              names: player.meterNames(for360RA: player.isMPEGH), active: active,
                              clock: player.clock, seek: player.seek(to:), cache: player.renderMeterWaveforms) { meterModule }
    }

    private var renderMeters: AnyView {
        if player.renderMeterUnavailable {
            return AnyView(Text("渲染电平表暂不可用").foregroundStyle(.secondary))
        }
        return AnyView(channelMeterModule)
    }

    private var meterOptions: AnyView? {
        guard !player.isMPEGH else { return nil }
        return AnyView(DolbyPlaybackMeterOptionsView(player: player))
    }

    @ViewBuilder private var meterModule: some View {
        if player.isMPEGH {
            RAPlaybackMetersView(player: player)
        } else {
            DolbyPlaybackMetersView(player: player)
        }
    }
}

enum PlaybackMonitorMetrics {
    static let embeddedHeight: CGFloat = 380
}

private struct PlaybackMonitorSettingsLayout: Layout {
    private let spacing: CGFloat = 16

    private func frames(width: CGFloat, subviews: Subviews) -> (monitor: CGRect, settings: CGRect) {
        let stacked = width < 700
        let settingsWidth = stacked ? width : max(260, (width - spacing) / 3)
        let monitorWidth = stacked ? width : width - spacing - settingsWidth
        let height = subviews[0].sizeThatFits(.init(width: monitorWidth, height: nil)).height
        let monitor = CGRect(x: 0, y: 0, width: monitorWidth, height: height)
        let settings = stacked
            ? CGRect(x: 0, y: height + spacing, width: width, height: min(280, height))
            : CGRect(x: monitorWidth + spacing, y: 0, width: settingsWidth, height: height)
        return (monitor, settings)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? 900
        return CGSize(width: width, height: frames(width: width, subviews: subviews).settings.maxY)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let slots = frames(width: bounds.width, subviews: subviews)
        for (view, frame) in zip(subviews, [slots.monitor, slots.settings]) {
            view.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                       anchor: .topLeading, proposal: ProposedViewSize(frame.size))
        }
    }
}

struct PlaybackModuleSurface: ViewModifier {
    func body(content: Content) -> some View {
        content
            .background(WorkspacePanelSurface(fallback: Color(nsColor: .controlBackgroundColor).opacity(0.82),
                                              cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
                .allowsHitTesting(false))
    }
}

struct PlaybackTrackModePicker: View {
    @Binding var selection: Int
    let labels: [String]

    var body: some View {
        MonitorViewpointPicker(titles: labels,
            selection: labels.indices.contains(selection) ? labels[selection] : nil,
            accessibilityTitle: "通道列表视图", identifier: "playbackTrackModePicker",
            tip: { "切换到" + $0 }) { title in
                if let index = labels.firstIndex(of: title) { selection = index }
            }
    }
}

private enum PlayerModule: String, CaseIterable {
    case monitor, settings, tracks, log
}
