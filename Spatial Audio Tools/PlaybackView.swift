import SwiftUI
import Combine

struct PlaybackView: View {
    @ObservedObject var player: PlaybackModel
    var exportCurrentFile: (URL) -> Void = { _ in }
    var active = true
    // The classified input selects the visualizer, independently of navigation.
    private var usesSpeakerMonitor: Bool { player.isMPEGH || player.isChannelAudio }
    var dolbyOrbit: SpeakerMonitorOrbitState? = nil
    @State private var localRAOrbit = RAMonitorOrbitState()
    var raOrbit: RAMonitorOrbitState? = nil
    var monitorCanvas: MonitorCanvasReference? = nil
    @FocusState private var playbackFocused: Bool
    @State private var outputLogExpanded = false
    @State private var outputSettingsExpanded = true
    @State private var objectMonitorExpanded = true
    @State private var monitorFullscreen = false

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
        if order != moduleOrder { withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) { savedOrder = order.map(\.rawValue).joined(separator: ",") } }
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
        let order = savedOrder.split(separator: ",").compactMap { PlayerModule(rawValue: String($0)) }
        if order.count == 3 && Set(order).count == 3 && !order.contains(.log) {
            return order + [.log]
        }
        return order.count == PlayerModule.allCases.count && Set(order).count == order.count
            ? order : PlayerModule.allCases
    }

    @ViewBuilder private func moduleView(_ module: PlayerModule) -> some View {
        switch module {
        case .monitor: monitorSection(fullscreen: false)
        case .settings: settingsSection
        case .tracks:
            PlaybackWaveforms(file: player.file, channelNames: player.channelAudioInfo?.names ?? [],
                                      objectState: player.objectMonitor, pages: player.trackPages,
                                      pbdePlayer: player.ac4PresentationRoute == .objectDialoguePresentation && player.ac4PresentationCount > 1 ? player : nil,
                                      lfeInObjects: player.isAC4AJOC || player.inputFormat == "E-AC-3 JOC",
                                      decodedSource: player.waveformObjectSession, duration: player.duration,
                                      active: active, playbackRunning: player.playing && !player.paused,
                                      clock: player.clock, seek: player.seek(to:), meters: renderMeters,
                                      coreMeters: coreMeters, meterOnly: player.isTrueHDInput || player.isMPEGH || player.isAC4IMS || player.isAC4ChannelBased,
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
            .opacity(monitorFullscreen ? 0 : 1)
            .allowsHitTesting(!monitorFullscreen)
            .accessibilityHidden(monitorFullscreen)
            .overlay {
                if monitorFullscreen {
                    monitorSection(fullscreen: true)
                        .padding(.bottom, PlaybackTransportView.contentClearance)
                }
            }
        .task(id: RenderWaveformTaskID(session: player.meterWaveformSession.map(ObjectIdentifier.init),
                                       duration: player.duration, names: player.meterNames(for360RA: player.isMPEGH)),
              priority: .background) {
            guard let session = player.meterWaveformSession, player.duration > 0 else { return }
            await player.renderMeterWaveforms.update(session: session, duration: player.duration,
                                                      names: player.meterNames(for360RA: player.isMPEGH))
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
            title.frame(minHeight: 41)
            GeometryReader { viewport in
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
                    .frame(minHeight: max(viewport.size.height,
                                          (moduleFrames[.tracks]?.minY ?? 0) + viewport.size.height),
                           alignment: .topLeading)
                    .padding(.trailing, 2)
                }
                .contentMargins(.bottom, PlaybackTransportView.contentClearance, for: .scrollContent)
            }
        }
    }

    private struct RenderWaveformTaskID: Hashable {
        let session: ObjectIdentifier?
        let duration: Double
        let names: [String]
    }

    private var title: some View {
        HStack(spacing: 16) {
            Text("空间音频播放器").font(.largeTitle.weight(.semibold)).fixedSize()
            Spacer(minLength: 0)
            PlaybackOutputOptions(player: player)
                .font(.callout)
                .controlSize(.small)
        }
    }

    private func monitorSection(fullscreen: Bool) -> some View {
        PlaybackSection(title: usesSpeakerMonitor ? "3D 扬声器监视器" : "3D 对象监视器",
                        expanded: fullscreen ? .constant(true) : $objectMonitorExpanded,
                        fullscreen: fullscreen,
                        toggleFullscreen: { monitorFullscreen.toggle() },
                        reorderGesture: reorderGesture(for: .monitor)) {
            if fullscreen || !monitorFullscreen {
                Group {
                    if usesSpeakerMonitor {
                        speakerMonitor(fullscreen: fullscreen)
                    } else {
                        objectMonitor(fullscreen: fullscreen)
                    }
                }
                .frame(maxHeight: fullscreen ? .infinity : nil)
            } else {
                Color.clear.frame(height: usesSpeakerMonitor ? 420 : 380)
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
                    fixedDecoderTitle: player.isAC4IMS ? "Dolby AC-4 IMS" : nil,
                    meterOptions: meterOptions,
                    active: active && (fullscreen || objectMonitorExpanded),
                    fullscreen: fullscreen, sharedOrbit: dolbyOrbit,
                    drawsWorkspaceSurface: false, canvasReference: monitorCanvas)
    }

    private var settingsSection: some View {
        PlaybackSection(title: "输出设置", expanded: $outputSettingsExpanded,
                        reorderGesture: reorderGesture(for: .settings), moduleVerticalInset: 12) {
            Group {
                if usesSpeakerMonitor { speakerMonitor().workspaceSettings }
                else { objectMonitor().workspaceSettings }
            }.padding(.top, 8)
        }
        .font(.callout)
        .controlSize(.small)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(PlaybackModuleSurface())
    }

    private var coreMeters: AnyView? {
        guard player.trackPages.contains(.core), let file = player.file else { return nil }
        if !player.isAC4AJOC && player.inputFormat != "E-AC-3 JOC" {
            if player.isTrueHDInput || (player.isAudioVivid && player.meterNames.isEmpty) || (player.isMPEGH && player.trackPages.contains(.object)) {
                return AnyView(Text("当前解码器未提供基础层 PCM").foregroundStyle(.secondary))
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
        guard !usesSpeakerMonitor else { return nil }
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
