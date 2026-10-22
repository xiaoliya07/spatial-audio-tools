import SwiftUI
import Combine

struct PlaybackObjectMonitorView: View {
    let state: ADMMonitorState
    @Binding var renderer: ADMVisualizationEngine
    @Binding var dolbyResearchCompatibility: Bool
    var directADM = false
    var audioVivid = false
    var active = true
    var fullscreen = false
    var sharedOrbit: SpeakerMonitorOrbitState? = nil
    var sceneOnly = false
    var fixedViewpoint: SpeakerMonitorViewpoint.Orbit? = nil
    @State private var frameProvider: (() -> [ADMObjectPosition])?
    @State private var isPlaying = false
    @State private var objectSeekRevision = 0
    @State private var objectsPreparingSeek = false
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
                    smoothsObjectMotion: smoothsObjectMotion, zoomEnabled: true,
                    monitorStyle: monitorStyle, drawsChrome: false,
                    showsObjectNumbers: showsObjectNumbers, showsObjectColors: showsObjectColors,
                    objectSeekRevision: objectSeekRevision, objectsPreparingSeek: objectsPreparingSeek,
                    sharedOrbit: sharedOrbit, sceneOnly: true, fixedViewpoint: fixedViewpoint)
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
            GeometryReader { viewport in
                HStack(alignment: .top, spacing: 0) {
                    SpeakerObjectMonitorView(speakers: SpeakerMonitorLayout(), showsSpeakers: false,
                                             objectFrameProvider: frameProvider, objectsAnimating: isPlaying && active,
                                             smoothsObjectMotion: smoothsObjectMotion,
                                             zoomEnabled: true, verticalControls: true, monitorStyle: monitorStyle,
                                             drawsChrome: false, showsObjectNumbers: showsObjectNumbers,
                                             showsObjectColors: showsObjectColors,
                                             objectSeekRevision: objectSeekRevision, objectsPreparingSeek: objectsPreparingSeek,
                                             sharedOrbit: sharedOrbit)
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
                Picker("对象渲染引擎", selection: $renderer) {
                    ForEach(ADMVisualizationEngine.allCases) { Text($0.rawValue).tag($0) }
                }.labelsHidden().frame(width: 100).disabled(directADM).help(renderer.help)
                if renderer == .dolby && !directADM {
                    Toggle("兼容模式", isOn: $dolbyResearchCompatibility)
                        .toggleStyle(.switch).fixedSize()
                        .help("公开规范实验实现，非杜比官方 SDK。允许 JOC/OAMD 缺少 codecdatae 的特定差异；关闭兼容模式时严格检查，其余不支持的编码不会回退到其他引擎。")
                    DolbyMonitorStatus(state: state) { dolbyResearchCompatibility = true }
                }
            }
            }
            HStack(spacing: 8) {
                Text("监视器样式").fixedSize()
                Picker("监视器样式", selection: $monitorStyle) {
                    ForEach(ObjectMonitorStyle.allCases) { Text($0.displayName).tag($0) }
                }.labelsHidden().fixedSize()
            }
        }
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
