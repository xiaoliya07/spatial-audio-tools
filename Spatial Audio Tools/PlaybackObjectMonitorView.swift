import SwiftUI
import Combine

struct PlaybackObjectMonitorView: View {
    let state: ADMMonitorState
    @Binding var renderer: ADMVisualizationEngine
    @Binding var dolbyResearchCompatibility: Bool
    var directADM = false
    var audioVivid = false
    var fixedDecoderTitle: String? = nil
    var exportPlayer: PlaybackModel? = nil
    var active = true
    var fullscreen = false
    var sharedOrbit: SpeakerMonitorOrbitState? = nil
    var sceneOnly = false
    var fixedViewpoint: SpeakerMonitorViewpoint.Orbit? = nil
    @State private var frameProvider: (() -> [ADMObjectPosition])?
    @State private var isPlaying = false
    @State private var objectSeekRevision = 0
    @State private var objectsPreparingSeek = false
    @State private var monitorCanvas: SpeakerRoomSceneCanvas?
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage("playbackObjectMonitorStyle") private var monitorStyle: ObjectMonitorStyle = .dolbyAtmosRenderer
    @AppStorage("playbackObjectMonitorShowsNumbers") private var showsObjectNumbers = true
    @AppStorage("playbackObjectMonitorShowsColors") private var showsObjectColors = false
    @AppStorage("playbackObjectMonitorSmoothsMotion") private var smoothsObjectMotion = true
    @AppStorage("playbackObjectMonitorDefaultsRevision") private var defaultsRevision = 0

    var body: some View {
        Group {
            if sceneOnly {
                SpeakerObjectMonitorView(speakers: SpeakerMonitorLayout(), showsSpeakers: false,
                    objectFrameProvider: frameProvider, objectsAnimating: isPlaying && active,
                    smoothsObjectMotion: smoothsObjectMotion, zoomEnabled: !fullscreen,
                    monitorStyle: monitorStyle, drawsChrome: false,
                    showsObjectNumbers: showsObjectNumbers, showsObjectColors: showsObjectColors,
                    objectSeekRevision: objectSeekRevision, objectsPreparingSeek: objectsPreparingSeek,
                    sharedOrbit: sharedOrbit, sceneOnly: true, fixedViewpoint: fixedViewpoint,
                    onCanvasReady: { monitorCanvas = $0 })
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
        VStack(alignment: .leading, spacing: 8) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    monitorOptions
                    objectToggles
                    Spacer(minLength: 0)
                  }
                     VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 12) { monitorOptions; Spacer(minLength: 0) }
                    objectToggles
                  }
              }
            .controlSize(.small)
            .font(.system(size: NSFont.smallSystemFontSize, weight: .regular))
            GeometryReader { viewport in
                HStack(alignment: .top, spacing: 0) {
                    SpeakerObjectMonitorView(speakers: SpeakerMonitorLayout(), showsSpeakers: false,
                                             objectFrameProvider: frameProvider, objectsAnimating: isPlaying && active,
                                             smoothsObjectMotion: smoothsObjectMotion,
                                             zoomEnabled: !fullscreen, verticalControls: true, monitorStyle: monitorStyle,
                                             drawsChrome: false, showsObjectNumbers: showsObjectNumbers,
                                             showsObjectColors: showsObjectColors,
                                             objectSeekRevision: objectSeekRevision, objectsPreparingSeek: objectsPreparingSeek,
                                             sharedOrbit: sharedOrbit,
                                             onCanvasReady: { monitorCanvas = $0 })
                        .frame(width: max(280, viewport.size.width * 0.68))
                        .frame(maxHeight: .infinity)
                    Divider().padding(.vertical, 12)
                    ADMObjectListView(state: state, monitorStyle: monitorStyle, showsObjectColors: showsObjectColors)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                  }
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .background(WorkspacePanelSurface(
                    fallback: Color(nsColor: SpeakerRoomSceneCanvas.surfaceColor(for: colorScheme, style: monitorStyle)),
                    cornerRadius: 16))
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.18), lineWidth: 1)
                    .allowsHitTesting(false))
              }
            .frame(height: fullscreen ? nil : 320)
        }
        .padding(.top, 8)
    }

    private var monitorOptions: some View {
        Group {
            if !audioVivid {
            HStack(spacing: 8) {
                Text("渲染引擎").fixedSize()
                if fixedDecoderTitle == "Dolby AC-4 IMS" {
                    Text("Dolby AC-4 IMS").foregroundStyle(.secondary)
                        .help("AC-4 IMS 仅支持 Dolby AC-4 IMS 扬声器解码。")
                } else if fixedDecoderTitle == "Dolby A-JOC" {
                    Picker("AC-4 ADM 解码引擎", selection: Binding.constant(ADMEngineMenuOption.dolbyAJOC)) {
                        ForEach(ADMEngineMenuOption.allCases) {
                            Text($0.rawValue).tag($0).disabled($0 != .dolbyAJOC)
                        }
                    }
                        .pickerStyle(.menu)
                        .labelsHidden()
                        .fixedSize()
                        .help("AC-4 L3/L4 仅支持 Dolby A-JOC。")
                } else if let fixedDecoderTitle {
                    Text(fixedDecoderTitle).foregroundStyle(.secondary)
                } else {
                    Picker("ADM 对象重构引擎", selection: admRendererChoice) {
                        ForEach(ADMEngineMenuOption.allCases) {
                            Text($0.rawValue).tag($0).disabled($0 == .dolbyAJOC)
                        }
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                    .fixedSize()
                        .disabled(directADM)
                        .help(renderer.help)
                }
                if renderer == .dolby && !directADM && fixedDecoderTitle == nil {
                    DolbyMonitorStatus(state: state) { dolbyResearchCompatibility = true }
                }
            }
            }
            HStack(spacing: 8) {
                Text("监视器样式").fixedSize()
                Picker("监视器样式", selection: $monitorStyle) {
                    ForEach(ObjectMonitorStyle.allCases) { Text($0.displayName).tag($0) }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .fixedSize()
            }
                if !fullscreen, let exportPlayer {
                Button("导出监视器视频") { showsVideoExport = true }
                    .controlSize(.small)
                    .help("导出完整歌曲的监视器视频")
                    .sheet(isPresented: $showsVideoExport) {
                        MonitorVideoExportView(player: exportPlayer, canvas: monitorCanvas, style: RASpatialMonitorStyle(rawValue: monitorStyle.rawValue) ?? .dolbyRoom,
                                               yaw: sharedOrbit?.yaw ?? SpeakerMonitorViewpoint.angleYaw,
                                               pitch: sharedOrbit?.pitch ?? SpeakerMonitorViewpoint.anglePitch,
                                               zoom: sharedOrbit?.zoom ?? 1)
                    }
            }
        }
    }

    @State private var showsVideoExport = false

    private var admRendererChoice: Binding<ADMEngineMenuOption> {
        Binding(get: {
            switch renderer {
            case .cavern: .cavern
            case .openJOC: .openJOC
            case .dolby: dolbyResearchCompatibility ? .dolbyJOCCompatibility : .dolbyJOC
            }
        }, set: { choice in
            switch choice {
            case .cavern: renderer = .cavern
            case .openJOC: renderer = .openJOC
            case .dolbyJOC:
                dolbyResearchCompatibility = false
                renderer = .dolby
            case .dolbyJOCCompatibility:
                dolbyResearchCompatibility = true
                renderer = .dolby
            case .dolbyAJOC: break
            }
        })
    }

    private var objectToggles: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) { displayToggles; motionToggles }
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 12) { displayToggles }
                HStack(spacing: 12) { motionToggles }
            }
        }
    }

    private var displayToggles: some View {
        Group {
            Toggle("显示颜色", isOn: $showsObjectColors)
                .toggleStyle(.switch).fixedSize()
                .help("开启后按 Object 编号分配彩虹颜色；关闭时 Logic Pro 使用蓝色，Dolby 按电平着色。")
            Toggle("显示 Object 编号", isOn: $showsObjectNumbers)
                .toggleStyle(.switch).fixedSize()
        }
    }

    private var motionToggles: some View {
        Group {
            Toggle("Object 流畅化", isOn: $smoothsObjectMotion)
                .toggleStyle(.switch).fixedSize()
                .help("在相邻 Object 坐标间插值，让运动和跳转更平滑。关闭后直接显示解析坐标；此设置会自动保存。")
            ObjectBedMuteToggle(state: state)
        }
    }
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
        Toggle("静音声床位置的 Object", isOn: $state.muteBedObjects)
            .toggleStyle(.switch).fixedSize()
    }
}
