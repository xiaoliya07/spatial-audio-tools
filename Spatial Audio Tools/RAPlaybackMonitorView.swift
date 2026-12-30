import SwiftUI
import Observation

enum RASpatialMonitorStyle: String, CaseIterable, Identifiable {
    case walkMix = "WalkMix Creator"
    case logic = "Logic Pro"
    case dolbyRoom = "Dolby Atmos Renderer - Room"
    case dolbyPerson = "Dolby Atmos Renderer - Person"
    var id: Self { self }
    var displayName: String { objectStyle?.displayName ?? rawValue }
    var objectStyle: ObjectMonitorStyle? {
        switch self {
        case .walkMix: nil
        case .logic: .logicPro
        case .dolbyRoom: .dolbyAtmosRenderer
        case .dolbyPerson: .dolbyReferencePlayerPerson
        }
    }
}

@Observable
final class RAMonitorOrbitState {
    var yaw = 0.0
    var pitch = 6.0 * Double.pi / 180
    var zoom = 1.0
    var revision = 0
    var showUpper = true
    var showMiddle = true
    var showLower = true
    var appliedStyle: RASpatialMonitorStyle? = nil
}

/// MPEG-H OAM with CICP output positions for channel-based sources.
struct RAPlaybackMonitorView: View {
    @ObservedObject var player: PlaybackModel
    var fullscreen = false
    var active = true
    var sharedOrbit: RAMonitorOrbitState? = nil
    var sceneOnly = false
    var fixedViewpoint: SpeakerMonitorViewpoint.Orbit? = nil
    @State private var localOrbit = RAMonitorOrbitState()
    @State private var viewTransition: SpeakerMonitorViewpoint.Transition?
    @AppStorage("raSpatialMonitorStyle") private var monitorStyle = RASpatialMonitorStyle.walkMix
    @State private var localMonitorCanvas = MonitorCanvasReference()
    var canvasReference: MonitorCanvasReference? = nil
    var unifiedWorkspace = false
    private var showsMPEGHObjects: Bool {
        player.isMPEGH && !player.mpegHObjectPositions().isEmpty
    }
    @AppStorage("playbackObjectMonitorStyle") private var channelMonitorStyle: ObjectMonitorStyle = .dolbyAtmosRenderer
    @AppStorage("playbackObjectMonitorShowsNumbers") private var channelShowsNumbers = true
    @AppStorage("playbackObjectMonitorShowsColors") private var channelShowsColors = false

    private var usesDolbyChannelAppearance: Bool {
        player.usesDolbyChannelSettings
    }

    private var style: RASpatialMonitorStyle {
        guard player.isMPEGH else { return .dolbyRoom }
        return showsMPEGHObjects ? monitorStyle : .walkMix
    }
    private var orbit: RAMonitorOrbitState { sharedOrbit ?? localOrbit }
    private var yaw: Double { get { orbit.yaw } nonmutating set { orbit.yaw = newValue } }
    private var pitch: Double { get { orbit.pitch } nonmutating set { orbit.pitch = newValue } }
    private var zoom: Double { get { orbit.zoom } nonmutating set { orbit.zoom = newValue } }
    private var orbitRevision: Int { get { orbit.revision } nonmutating set { orbit.revision = newValue } }
    private var upper: Binding<Bool> { Binding(get: { orbit.showUpper }, set: { orbit.showUpper = $0 }) }
    private var middle: Binding<Bool> { Binding(get: { orbit.showMiddle }, set: { orbit.showMiddle = $0 }) }
    private var lower: Binding<Bool> { Binding(get: { orbit.showLower }, set: { orbit.showLower = $0 }) }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage(WorkspacePlaybackBackground.storageKey) private var followsPlaybackBackground = false
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    private var transparentSurface: Bool { sceneOnly || (followsPlaybackBackground && !reduceTransparency) }

    private var monitorBackground: Color {
        if let roomStyle = style.objectStyle {
            return Color(nsColor: SpeakerRoomSceneCanvas.surfaceColor(for: colorScheme, style: roomStyle))
        }
        return colorScheme == .light
            ? Color(red: 0.94, green: 0.95, blue: 0.97)
            : Color(red: 0.07, green: 0.07, blue: 0.08)
    }

    init(player: PlaybackModel, fullscreen: Bool = false, active: Bool = true, sharedOrbit: RAMonitorOrbitState? = nil,
         sceneOnly: Bool = false, fixedViewpoint: SpeakerMonitorViewpoint.Orbit? = nil,
         canvasReference: MonitorCanvasReference? = nil, unifiedWorkspace: Bool = false) {
        self.player = player
        self.fullscreen = fullscreen
        self.active = active
        self.sharedOrbit = sharedOrbit
        self.sceneOnly = sceneOnly
        self.fixedViewpoint = fixedViewpoint
        self.canvasReference = canvasReference
        self.unifiedWorkspace = unifiedWorkspace
    }

    var body: some View {
        Group {
          if fixedViewpoint != nil {
              scene
          } else if sceneOnly {
              FullWindowMonitorStage {
                  scene
              } controls: {
                  viewpointControls
              }
          } else if unifiedWorkspace {
              workspaceMonitor
          } else {
          VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("监视器样式")
                if showsMPEGHObjects {
                    Picker("监视器样式", selection: $monitorStyle) {
                        ForEach(RASpatialMonitorStyle.allCases) { Text(LocalizedStringKey($0.displayName)).tag($0) }
                    }.labelsHidden().fixedSize()
                } else { Text(LocalizedStringKey(style.displayName)).foregroundStyle(.secondary) }
                Spacer(minLength: 0)
                Text(player.isTrueHDInput ? "Dolby TrueHD · \(player.meterLayout.name)" : player.isChannelAudio ? "\(player.isAC4ChannelBased ? "AC-4 PCM" : "源文件") · \(player.meterLayout.name)" : (player.isAudioVivid ? "AV3A · \(player.layout.name)" : "CICP \(player.mpegHLayout.cicp) · \(player.mpegHLayout.title)"))
                    .foregroundStyle(.secondary)
            }.font(.callout).controlSize(.small)
            monitor
            .frame(height: fullscreen ? nil : 420)
            .background(WorkspacePanelSurface(fallback: monitorBackground, cornerRadius: 14))
            .clipShape(RoundedRectangle(cornerRadius: 14))
            .shadow(color: .black.opacity(MonitorSurfaceShadowStyle.opacity),
                    radius: MonitorSurfaceShadowStyle.radius,
                    y: MonitorSurfaceShadowStyle.verticalOffset)
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Color.primary.opacity(0.18), lineWidth: 1))
          }.padding(.top, 8)
          }
        }
        .onAppear { synchronizeStyle() }
        .onChange(of: style) { _, _ in synchronizeStyle() }
        .onDisappear { viewTransition = nil }
    }

    private var resolvedCanvas: MonitorCanvasReference {
        canvasReference ?? localMonitorCanvas
    }

    private var workspaceMonitor: some View {
        scene
            .modifier(PlaybackMonitorEdgeFade())
            .offset(y: -27.5)
            .overlay(alignment: .bottom) { viewpointControls.padding(.bottom, 12) }
            .frame(height: fullscreen ? nil : PlaybackMonitorMetrics.embeddedHeight)
    }

    var workspaceSettings: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 190), alignment: .topLeading)], alignment: .leading, spacing: 10) {
                        VStack(alignment: .leading, spacing: 5) {
                            Text("监视器样式")
                            if showsMPEGHObjects {
                                Picker("监视器样式", selection: $monitorStyle) {
                                    ForEach(RASpatialMonitorStyle.allCases) { Text(LocalizedStringKey($0.displayName)).tag($0) }
                                }
                                .labelsHidden()
                            } else {
                                Text(LocalizedStringKey(style.displayName)).foregroundStyle(.secondary)
                            }
                        }
                        Text(player.isMPEGH ? "CICP \(player.mpegHLayout.cicp) · \(player.mpegHLayout.title)" : player.meterLayout.name)
                            .foregroundStyle(.secondary)
                        Toggle("显示上层扬声器", isOn: upper)
                        Toggle("显示中层扬声器", isOn: middle)
                        Toggle("显示下层扬声器", isOn: lower)
        }
        .toggleStyle(.switch)
    }

    private var monitor: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                layerButton("上层", isOn: upper)
                layerButton("中层", isOn: middle)
                layerButton("下层", isOn: lower)
                Text("\(SpeakerMonitorViewpoint.degrees(for: yaw))° · \(Int((pitch * 180 / .pi).rounded()))°")
                    .font(.caption.monospacedDigit()).foregroundStyle(.gray)
            }
            .foregroundStyle(colorScheme == .light ? Color.primary : Color.white.opacity(0.8))
            .padding(.horizontal, 12).frame(height: 34)
            scene
                .overlay(alignment: .bottom) { viewpointControls.padding(.bottom, 12) }

        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(transparentSurface ? .clear : monitorBackground)
    }

    @ViewBuilder private var scene: some View {
        if let roomStyle = usesDolbyChannelAppearance ? channelMonitorStyle : style.objectStyle {
            SpeakerRoomSceneView(yaw: fixedViewpoint?.yaw ?? yaw, pitch: fixedViewpoint?.pitch ?? pitch,
                zoom: fixedViewpoint?.zoom ?? (fullscreen ? 1 : zoom),
                speakers: SpeakerMonitorLayout(),
                highlightedSpeaker: nil, showsSpeakers: false, transparentBackground: transparentSurface,
                objectFrameProvider: { roomPositions },
                objectsAnimating: active && player.isSpeakerOnly && player.playing && !player.paused,
                smoothsObjectMotion: false, monitorStyle: roomStyle,
                showsObjectNumbers: !usesDolbyChannelAppearance || channelShowsNumbers,
                showsObjectColors: usesDolbyChannelAppearance && channelShowsColors,
                orbitTransition: viewTransition,
                onOrbitChanged: { current, finished in
                    yaw = current.yaw; pitch = current.pitch
                    if !fullscreen { zoom = min(2, max(1, current.zoom)) }
                    if finished { viewTransition = nil }
                }, onRotate: { dx, dy in
                    viewTransition = nil
                    yaw -= dx * 0.008
                    pitch = SpeakerMonitorViewpoint.boundedPitch(pitch + dy * 0.006)
                }, onZoom: fullscreen ? nil : { setZoom(zoom * $0) },
                onInteractionBegan: { viewTransition = nil }, cameraInteractionEnabled: fixedViewpoint == nil,
                onCanvasReady: { resolvedCanvas.canvas = $0 })
                .accessibilityLabel("空间音频 \(style.displayName) 监视器")
        } else {
        RASphericalMonitorSceneView(positions: [], top: fixedViewpoint?.pitch == .pi / 2,
                yaw: fixedViewpoint?.yaw ?? yaw, pitch: fixedViewpoint?.pitch ?? pitch,
                orbitRevision: orbitRevision, animates: fixedViewpoint == nil && !reduceMotion,
                playing: active && player.isSpeakerOnly && player.playing && !player.paused,
                onRotate: { dx, dy in
                    yaw -= dx * 0.008
                    pitch = SpeakerMonitorViewpoint.boundedPitch(pitch + dy * 0.006)
                }, onOrbitChanged: { currentYaw, currentPitch in
                    yaw = currentYaw
                    pitch = currentPitch
                }, frameProvider: { positions }, transparentBackground: transparentSurface,
                cameraInteractionEnabled: fixedViewpoint == nil,
                zoom: fixedViewpoint?.zoom ?? (fullscreen ? 1 : zoom),
                onZoom: fullscreen ? nil : { setZoom(zoom * $0) })
                .accessibilityLabel(player.isMPEGH ? "360RA 球形 3D 监视器" : "扬声器 3D 监视器")
        }
    }

    private var anglePreset: (Double, Double) {
        if let roomStyle = style.objectStyle {
            let preset = SpeakerMonitorViewpoint.anglePreset(for: roomStyle)
            return (preset.yaw, preset.pitch)
        }
        return (0, 6 * .pi / 180)
    }

    private var viewpoints: [(String, Double, Double)] {
        [("角度", anglePreset.0, anglePreset.1), ("后侧", 0, 0),
         ("左侧", -.pi / 2, 0), ("右侧", .pi / 2, 0), ("俯视", 0, .pi / 2)]
    }

    private var viewpointControls: some View {
        let choices = viewpoints
        let yaw = viewTransition?.target.yaw ?? self.yaw
        let pitch = viewTransition?.target.pitch ?? self.pitch
        let selected = choices.first {
            abs(atan2(sin(yaw - $0.1), cos(yaw - $0.1))) < 0.012 && abs(pitch - $0.2) < 0.012
        }?.0
        return MonitorViewpointPicker(titles: choices.map(\.0), selection: selected) { title in
            if let target = choices.first(where: { $0.0 == title }) {
                setView(yaw: target.1, pitch: target.2)
            }
        }
    }

    private func layerButton(_ title: String, isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) { Text(title).frame(minWidth: 36) }
            .toggleStyle(.button)
            .controlSize(.small)
            .tint(Color.accentColor)
            .accessibilityLabel("显示\(title)扬声器")
            .help("显示或隐藏全部\(title)扬声器")
    }

    private func setView(yaw: Double, pitch: Double) {
        if style.objectStyle != nil && !reduceMotion {
            viewTransition = .init(target: .init(yaw: yaw, pitch: pitch, zoom: zoom), duration: 0.5)
        } else {
            viewTransition = nil
            self.yaw = yaw; self.pitch = pitch; orbitRevision += 1
        }
    }

    private func setZoom(_ value: Double) {
        guard !fullscreen else { return }
        viewTransition = nil
        zoom = min(2, max(1, value))
    }

    private func synchronizeStyle() {
        zoom = min(2, max(1, zoom))
        guard orbit.appliedStyle != style else { return }
        orbit.appliedStyle = style
        // A newly selected native scene starts at its own canonical viewpoint.
        viewTransition = nil
        yaw = anglePreset.0; pitch = anglePreset.1; orbitRevision += 1
    }

    private var channelRoomLayout: SpeakerMonitorLayout? {
        let configuration = player.meterLayout.name.split(separator: "(").first.map(String.init)
        guard usesDolbyChannelAppearance || player.isChannelAudio,
              let preset = SpeakerRoomLayout.rendererPresets.first(where: {
                  $0.configuration == configuration
              }),
              player.isAC4ChannelBased || player.isAC4IMS || player.isTrueHDInput || preset.ground == 5 || player.meterLayout.name == "7.1" else { return nil }
        return .guideRenderer(preset)
    }

    private var roomPositions: [ADMObjectPosition] {
        guard let channelRoomLayout else {
            return positions.map {
                guard $0.id.hasPrefix("mpegH.") else { return RASpeakerMatrix.position($0) }
                return player.mpegHEngine == .mpegh3ddc ? RASpeakerMatrix.objectRoomPosition($0) : $0
            }
        }

        let names = player.isTrueHDBase || player.isChannelAudio ? player.names : player.meterLayout.exportChannelNames
        return channelRoomLayout.configuredSpeakers.compactMap { speaker in
            // The renderer reports the single surround pair as rear channels
            // on some layouts. Match either spelling while keeping the preset label.
            let alias: String? = switch speaker.name {
            case "Ls": channelRoomLayout.groundCount <= 5 ? "Lrs" : nil
            case "Rs": channelRoomLayout.groundCount <= 5 ? "Rrs" : nil
            default: nil
            }
            guard let index = names.firstIndex(of: speaker.name)
                ?? alias.flatMap({ names.firstIndex(of: $0) }) else { return nil }
            let p = speaker.position / 100
            let audible = player.playing && !player.paused && player.channelEnabled(index)
            let level = audible && player.levels.indices.contains(index) ? player.levels[index] : 0
            return ADMObjectPosition(id: "ac4.channel.\(index)", name: speaker.name,
                                     x: p.x, y: p.y, z: p.z,
                                     level: level, signalLevel: level, visibility: 1,
                                     ordinal: index + 1)
        }
    }

    private var positions: [ADMObjectPosition] {
        let objects = player.mpegHObjectPositions()
        if !objects.isEmpty {
            return objects.filter { item in
                item.z > 0.0001 ? orbit.showUpper : item.z < -0.0001 ? orbit.showLower : orbit.showMiddle
            }
        }
        return (player.isMPEGH ? player.mpegHLayout.speakerPositions :
            (player.isAudioVivid ? player.layout.vividSpeakerPositions : player.meterLayout.sourceSpeakerPositions)).map { speaker in
            var item = speaker
            let index = item.ordinal - 1
            let level = player.isSpeakerOnly && player.levels.indices.contains(index) ? player.levels[index] : 0
            let enabled = player.isSpeakerOnly && player.playing && !player.paused && player.channelEnabled(index)
            // Match the meter's -60 dBFS floor. Muted/solo-excluded channels
            // retain source peaks in the meter, but produce no audible output.
            let signal: Float = enabled && level.isFinite && level > 0.001 ? level : 0
            item.level = signal; item.signalLevel = signal
            let height = RASphericalGeometry.position(speaker).y
            let visible = height > 0.0001 ? orbit.showUpper
                : (height < -0.0001 ? orbit.showLower : orbit.showMiddle)
            item.visibility = visible && (player.isMPEGH || signal > 0) ? 1 : 0
            item.bedMuted = player.isSpeakerOnly && !player.channelEnabled(index)
            return item
        }
    }
}
