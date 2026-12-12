import SwiftUI
import Combine

struct PlaybackObjectMonitorView: View {
    let state: ADMMonitorState
    @Binding var renderer: ADMVisualizationEngine
    @Binding var dolbyResearchCompatibility: Bool
    var directADM = false
    var audioVivid = false
    var ac4AJOC = false
    var spatialFrameProvider: (() -> [ADMObjectPosition])? = nil
    var spatialObjectSolo: ((String) -> Void)? = nil
    var spatialSoloIDs: (() -> Set<String>)? = nil
    var fixedDecoderTitle: String? = nil
    var meterOptions: AnyView? = nil
    var active = true
    var fullscreen = false
    var sharedOrbit: SpeakerMonitorOrbitState? = nil
    var sceneOnly = false
    var fixedViewpoint: SpeakerMonitorViewpoint.Orbit? = nil
    @State private var frameProvider: (() -> [ADMObjectPosition])?
    @State private var isPlaying = false
    @State private var objectSeekRevision = 0
    @State private var objectsPreparingSeek = false
    @State private var localMonitorCanvas = MonitorCanvasReference()
    var drawsWorkspaceSurface = true
    var canvasReference: MonitorCanvasReference? = nil
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage("playbackObjectMonitorStyle") private var monitorStyle: ObjectMonitorStyle = .dolbyAtmosRenderer
    @AppStorage("playbackObjectMonitorShowsNumbers") private var showsObjectNumbers = true
    @AppStorage("playbackObjectMonitorShowsColors") private var showsObjectColors = false
    @AppStorage("playbackObjectMonitorSmoothsMotion") private var smoothsObjectMotion = true
    @AppStorage("playbackObjectMonitorDefaultsRevision") private var defaultsRevision = 0

    private func toggleObjectSolo(_ id: String) {
        guard active, fixedViewpoint == nil else { return }
        if spatialFrameProvider != nil, let spatialObjectSolo { spatialObjectSolo(id) }
        else { state.setObject(id, soloMode: true, enabled: !state.controlIsActive(id, soloMode: true)) }
    }

    var body: some View {
        Group {
            if sceneOnly {
                SpeakerObjectMonitorView(speakers: SpeakerMonitorLayout(), showsSpeakers: false,
                    objectFrameProvider: spatialFrameProvider ?? frameProvider, objectsAnimating: isPlaying && active,
                    smoothsObjectMotion: smoothsObjectMotion, zoomEnabled: !fullscreen,
                    monitorStyle: monitorStyle,
                    logicScale: fullscreen ? SpeakerMonitorViewpoint.logicFullscreenScale : SpeakerMonitorViewpoint.logicDefaultScale,
                    drawsChrome: false,
                    showsObjectNumbers: showsObjectNumbers, showsObjectColors: showsObjectColors,
                    objectSeekRevision: objectSeekRevision, objectsPreparingSeek: objectsPreparingSeek,
                    sharedOrbit: sharedOrbit, sceneOnly: true, fixedViewpoint: fixedViewpoint,
                    onObjectClick: { toggleObjectSolo($0) },
                    soloObjectIDs: { spatialFrameProvider == nil ? state.solo : spatialSoloIDs?() ?? [] },
                    onCanvasReady: { resolvedCanvas.canvas = $0 })
            } else {
                workspaceMonitor
            }
        }
        .onAppear {
            guard defaultsRevision < 2 else { return }
            monitorStyle = .dolbyAtmosRenderer
            showsObjectNumbers = true
            defaultsRevision = 2
        }
        .onChange(of: monitorStyle) { _, style in
            showsObjectNumbers = style.usesRendererRoom
        }
        .onReceive(state.$frameProvider) { frameProvider = $0 }
        .onReceive(state.$isPlaying.removeDuplicates()) { isPlaying = $0 }
        .onReceive(state.$seekRevision.removeDuplicates()) { objectSeekRevision = $0 }
        .onReceive(state.$isPreparingSeek.removeDuplicates()) { objectsPreparingSeek = $0 }
        .onReceive(state.$muteBedObjects.removeDuplicates()) { _ in
            // Refresh the snapshot even when playback and the display link are paused.
            frameProvider = state.frameProvider.map { provider in { provider() } }
        }
    }

    private var workspaceMonitor: some View {
                    SpeakerObjectMonitorView(speakers: SpeakerMonitorLayout(), showsSpeakers: false,
                                             objectFrameProvider: spatialFrameProvider ?? frameProvider, objectsAnimating: isPlaying && active,
                                             smoothsObjectMotion: smoothsObjectMotion,
                                             zoomEnabled: !fullscreen, showsZoomButtons: false, bottomGlassControls: true, monitorStyle: monitorStyle,
                                             drawsChrome: false, showsObjectNumbers: showsObjectNumbers,
                                             showsObjectColors: showsObjectColors,
                                             objectSeekRevision: objectSeekRevision, objectsPreparingSeek: objectsPreparingSeek,
                                             sharedOrbit: sharedOrbit,
                                             onObjectClick: { toggleObjectSolo($0) },
                                             soloObjectIDs: { spatialFrameProvider == nil ? state.solo : spatialSoloIDs?() ?? [] },
                                             onCanvasReady: { resolvedCanvas.canvas = $0 })
            .frame(maxWidth: .infinity)
            .frame(height: fullscreen ? nil : PlaybackMonitorMetrics.embeddedHeight)
    }

    func workspaceSettings<Output: View>(channelBased: Bool = false, @ViewBuilder defaultOutput: () -> Output) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            settingsGroup("解码选项") {
                if channelBased {
                    MonitorSettingField("对象解码") {
                        Picker("对象解码", selection: .constant(0)) {
                            Text("不可用").tag(0)
                        }
                        .labelsHidden()
                    }
                    .disabled(true)
                    .opacity(0.5)
                } else {
                    objectEngineControl
                }
                if let meterOptions { meterOptions }
            }
            Divider()
            settingsGroup("监视器选项") {
                monitorStyleControl
                MonitorSettingSwitch(title: "按对象着色", isOn: $showsObjectColors)
                MonitorSettingSwitch(title: "显示对象编号", isOn: $showsObjectNumbers)
                MonitorSettingSwitch(title: "平滑对象运动", isOn: $smoothsObjectMotion)
                    .disabled(channelBased)
                    .opacity(channelBased ? 0.5 : 1)
            }
            Divider()
            settingsGroup("播放选项") {
                defaultOutput()
                ObjectBedMuteToggle(state: state)
                    .disabled(channelBased)
                    .opacity(channelBased ? 0.5 : 1)
            }
        }
    }

    private func settingsGroup<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.callout.weight(.medium)).foregroundStyle(.secondary)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var objectEngineControl: some View {
        if !audioVivid {
            MonitorSettingField("对象解码") {
                if fixedDecoderTitle == "Dolby AC-4 IMS" {
                    Text("Dolby AC-4 IMS").foregroundStyle(.secondary)
                        .help("AC-4 IMS 仅支持 Dolby AC-4 IMS 扬声器解码。")
                } else if ac4AJOC {
                    Picker("AC-4 ADM 解码引擎", selection: admRendererChoice) {
                        ForEach(ADMEngineMenuOption.menuOptions(showingOtherDecoders: showsOtherDecoders).filter(\.isAC4Engine)) {
                            Text($0 == .dolbyJOCCompatibility ? "杜比 JOC（兼容模式）" : $0.rawValue.replacingOccurrences(of: "Dolby", with: "杜比")).tag($0).disabled(!$0.isAC4Engine)
                        }
                    }
                        .pickerStyle(.menu)
                        .labelsHidden()
                        .help("选择 AC-4 L3/L4 的解码引擎。")
                } else if let fixedDecoderTitle {
                    Text(fixedDecoderTitle).foregroundStyle(.secondary)
                } else {
                    Picker("ADM 对象重构引擎", selection: admRendererChoice) {
                        ForEach(ADMEngineMenuOption.menuOptions(showingOtherDecoders: showsOtherDecoders).filter { !$0.isAC4Engine }) {
                            Text($0 == .dolbyJOCCompatibility ? "杜比 JOC（兼容模式）" : $0.rawValue.replacingOccurrences(of: "Dolby", with: "杜比")).tag($0).disabled($0 == .dolbyAJOC)
                        }
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                        .disabled(directADM)
                        .help(renderer.help)
                }
                if renderer == .dolby && !directADM && fixedDecoderTitle == nil && !ac4AJOC {
                    DolbyMonitorStatus(state: state) { dolbyResearchCompatibility = true }
                }
            }
        }
    }

    private var monitorStyleControl: some View {
        MonitorSettingField("监视器样式") {
            Picker("监视器样式", selection: $monitorStyle) {
                ForEach(ObjectMonitorStyle.allCases) { style in
                    let title = switch style {
                    case .logicPro: "Logic Pro"
                    case .dolbyAtmosRenderer: "杜比全景声渲染器 · 房间"
                    case .dolbyReferencePlayerPerson: "杜比全景声渲染器 · 人像"
                    }
                    Text(title).tag(style)
                }
            }
            .pickerStyle(.menu)
            .labelsHidden()
        }
    }

    private var resolvedCanvas: MonitorCanvasReference {
        canvasReference ?? localMonitorCanvas
    }

    private var admRendererChoice: Binding<ADMEngineMenuOption> {
        Binding(get: {
            if ac4AJOC { return renderer == .macindecodeAC4 ? .macindecodeAC4 : .dolbyAJOC }
            switch renderer {
            case .cavern: return ADMEngineMenuOption.cavern
            case .openJOC: return ADMEngineMenuOption.openJOC
            case .dolby: return dolbyResearchCompatibility ? .dolbyJOCCompatibility : .dolbyJOC
            case .macindecodeAC4: return ADMEngineMenuOption.macindecodeAC4
            case .dolbyAJOC: return ADMEngineMenuOption.dolbyAJOC
            }
        }, set: { choice in
            if ac4AJOC {
                switch choice {
                case .macindecodeAC4: renderer = .macindecodeAC4
                case .dolbyAJOC: renderer = .dolbyAJOC
                default: return
                }
                return
            }
            switch choice {
            case .cavern: renderer = .cavern
            case .openJOC: renderer = .openJOC
            case .dolbyJOC:
                dolbyResearchCompatibility = false
                renderer = .dolby
            case .dolbyJOCCompatibility:
                dolbyResearchCompatibility = true
                renderer = .dolby
            case .macindecodeAC4: renderer = .macindecodeAC4
            case .dolbyAJOC: renderer = .dolbyAJOC
            }
        })
    }

    @AppStorage(OtherDecoders.storageKey) private var showsOtherDecoders = false


}

private struct DolbyMonitorStatus: View {
    @ObservedObject var state: ADMMonitorState
    var enableCompatibility: () -> Void
    var body: some View {
        if state.requiresDolbyCompatibility {
            Button("开启兼容模式并重试", action: enableCompatibility)
                .controlSize(.small)
                .help("仅允许缺少 codecdatae 的已知差异，然后重新解码当前歌曲。")
        }
    }
}

private struct ObjectBedMuteToggle: View {
    @ObservedObject var state: ADMMonitorState
    var body: some View {
        MonitorSettingSwitch(title: "静音位于声床位置的对象", isOn: $state.muteBedObjects)
    }
}

private struct MonitorSettingSwitch: View {
    let title: String
    @Binding var isOn: Bool

    var body: some View {
        MonitorSettingField(title) {
            Toggle(title, isOn: $isOn)
                .labelsHidden()
                .toggleStyle(.switch)
        }
    }
}

struct MonitorSettingField<Content: View>: View {
    let title: String
    @ViewBuilder let content: () -> Content
    init(_ title: String, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.content = content
    }
    var body: some View {
        HStack(spacing: 8) {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            content()
        }
        .frame(minHeight: 22)
    }
}
