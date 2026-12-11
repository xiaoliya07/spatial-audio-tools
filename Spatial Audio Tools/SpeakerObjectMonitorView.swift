import SwiftUI
import QuartzCore
import Observation

/// Both window presentations share the camera without sharing native drawables.
@Observable
final class SpeakerMonitorOrbitState {
    var yaw = SpeakerMonitorViewpoint.angleYaw
    var pitch = SpeakerMonitorViewpoint.anglePitch
    var zoom = 1.0
    var initialized = false
    var custom = SpeakerMonitorViewpoint.Orbit(yaw: SpeakerMonitorViewpoint.angleYaw,
                                              pitch: SpeakerMonitorViewpoint.anglePitch, zoom: 1)
}

struct SpeakerObjectMonitorView: View {
    private enum ViewPreset {
        case angle, rear, left, right, overhead, custom
    }

    let speakers: SpeakerMonitorLayout
    var highlightedSpeaker: String? = nil
    var showsSpeakers = true
    var objects: [ADMObjectPosition] = []
    var objectFrameProvider: (() -> [ADMObjectPosition])?
    var objectsAnimating = false
    var smoothsObjectMotion = true
    var zoomEnabled = true
    var showsZoomButtons = true
    var verticalControls = false
    var bottomGlassControls = false
    var showsOverheadPreset = true
    var monitorStyle: ObjectMonitorStyle = .logicPro
    var logicScale = SpeakerMonitorViewpoint.logicDefaultScale
    var monitorStyleSelection: Binding<ObjectMonitorStyle>? = nil
    var onSpeakerHover: ((String?) -> Void)? = nil
    var sceneInteractionEnabled = true
    var drawsChrome = true
    var showsObjectNumbers = false
    var showsObjectColors = false
    var objectSeekRevision = 0
    var objectsPreparingSeek = false
    var sharedOrbit: SpeakerMonitorOrbitState? = nil
    var sceneOnly = false
    var fixedViewpoint: SpeakerMonitorViewpoint.Orbit? = nil
    var onObjectClick: ((String) -> Void)? = nil
    var soloObjectIDs: (() -> Set<String>)? = nil
    var onCanvasReady: ((SpeakerRoomSceneCanvas) -> Void)? = nil
    @State private var localOrbit = SpeakerMonitorOrbitState()
    @Namespace private var viewpointSelectionNamespace
    private var orbit: SpeakerMonitorOrbitState { sharedOrbit ?? localOrbit }
    private var allowsZoom: Bool { zoomEnabled }
    private var yaw: Double { get { orbit.yaw } nonmutating set { orbit.yaw = newValue } }
    private var pitch: Double { get { orbit.pitch } nonmutating set { orbit.pitch = newValue } }
    private var zoom: Double { get { orbit.zoom } nonmutating set { orbit.zoom = newValue } }
    @State private var viewTransition: SpeakerMonitorViewpoint.Transition?
    private var initializedView: Bool { get { orbit.initialized } nonmutating set { orbit.initialized = newValue } }
    @State private var lastOrbitInformationUpdate = 0.0
    private var customOrbit: SpeakerMonitorViewpoint.Orbit {
        get { orbit.custom } nonmutating set { orbit.custom = newValue }
    }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage(WorkspacePlaybackBackground.storageKey) private var followsPlaybackBackground = false
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        monitor
            .onAppear {
                if fixedViewpoint == nil { zoom = allowsZoom ? boundedZoom(zoom) : 1 }
                guard fixedViewpoint == nil, !initializedView else { return }
                initializedView = true
                let initial = SpeakerMonitorViewpoint.anglePreset(for: monitorStyle)
                apply(initial)
                customOrbit = initial
            }
            .onChange(of: monitorStyle) { _, _ in
                guard fixedViewpoint == nil else { return }
                if !allowsZoom { zoom = 1 }
                let target = SpeakerMonitorViewpoint.anglePreset(for: monitorStyle)
                setView(yaw: target.yaw, pitch: target.pitch)
            }
            .onDisappear { stopViewTransition() }
    }

    private var monitor: some View {
        Group {
            if fixedViewpoint != nil {
                sceneViewport
            } else if sceneOnly {
                FullWindowMonitorStage(scene: {
                    sceneViewport
                }, controls: {
                    positionButtons
                }, controlsHorizontalOffset: monitorStyle.usesRendererRoom ? -10 : 0)
            } else if bottomGlassControls {
                sceneViewport
                    .modifier(PlaybackMonitorEdgeFade())
                    .offset(y: -27.5)
                    .overlay(alignment: .bottom) {
                        positionButtons.padding(.horizontal, 8).padding(.bottom, 12)
                    }
            } else if verticalControls {
                HStack(spacing: 0) {
                    VStack(spacing: 6) { standardPositionButtons }
                        .controlSize(.small).buttonStyle(.bordered)
                        .padding(.leading, 10).padding(.trailing, 6)
                    sceneViewport
                }
            } else {
                VStack(spacing: 0) {
                    sceneViewport
                    HStack(spacing: 6) { standardPositionButtons }
                        .controlSize(.small).buttonStyle(.bordered).padding(.top, 12)
                }
            }
        }
        .background {
            if drawsChrome {
                WorkspacePanelSurface(
                    fallback: Color(nsColor: SpeakerRoomSceneCanvas.surfaceColor(for: colorScheme, style: monitorStyle)),
                    cornerRadius: 16)
            }
        }
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(drawsChrome && colorScheme == .light ? Color.gray.opacity(0.32) : .clear, lineWidth: 1)
                .allowsHitTesting(false)
        }
        .overlay(alignment: .top) {
            if !sceneOnly && !bottomGlassControls {
                HStack(alignment: .top) {
                    angleInformation
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 14)
                .padding(.top, 12)
                .allowsHitTesting(false)
            }
        }
    }

    private var sceneViewport: some View {
        SpeakerRoomSceneView(yaw: fixedViewpoint?.yaw ?? yaw, pitch: fixedViewpoint?.pitch ?? pitch,
                                 zoom: fixedViewpoint?.zoom ?? (allowsZoom ? zoom : 1), speakers: speakers,
                                 highlightedSpeaker: highlightedSpeaker, showsSpeakers: showsSpeakers,
                                 objects: objects, transparentBackground: sceneOnly || bottomGlassControls || (followsPlaybackBackground && !reduceTransparency), roundsBottomCorners: verticalControls,
                                 objectFrameProvider: objectFrameProvider, objectsAnimating: objectsAnimating,
                                 smoothsObjectMotion: smoothsObjectMotion,
                                 monitorStyle: monitorStyle, logicScale: logicScale,
                                 showsObjectNumbers: showsObjectNumbers,
                                 showsObjectColors: showsObjectColors,
                                 objectSeekRevision: objectSeekRevision, objectsPreparingSeek: objectsPreparingSeek,
                                 orbitTransition: viewTransition,
                                 onOrbitChanged: nativeOrbitChanged,
                                 onRotate: { dx, dy in rotate(dx: dx, dy: dy) },
                                 onZoom: allowsZoom ? { factor in setZoom(zoom * factor) } : nil,
                                 onInteractionBegan: stopViewTransition, cameraInteractionEnabled: fixedViewpoint == nil && sceneInteractionEnabled,
                                 onSpeakerHover: onSpeakerHover, sceneInteractionEnabled: sceneInteractionEnabled,
                                 onObjectClick: onObjectClick, soloObjectIDs: soloObjectIDs,
                                 onCanvasReady: onCanvasReady)
                .contentShape(Rectangle())
                .focusable(fixedViewpoint == nil)
                .onKeyPress(.leftArrow) { rotate(dx: -12.5, dy: 0); return .handled }
                .onKeyPress(.rightArrow) { rotate(dx: 12.5, dy: 0); return .handled }
                .onKeyPress(.upArrow) { rotate(dx: 0, dy: -16.7); return .handled }
                .onKeyPress(.downArrow) { rotate(dx: 0, dy: 16.7); return .handled }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay(alignment: .topTrailing) {
                    if allowsZoom && fixedViewpoint == nil {
                        HStack(spacing: 8) {
                            if let monitorStyleSelection {
                                Picker("监视器样式", selection: monitorStyleSelection) {
                                    Text("Logic Pro").tag(ObjectMonitorStyle.logicPro)
                                    Text("Dolby Atmos Renderer").tag(ObjectMonitorStyle.dolbyAtmosRenderer)
                                }
                                .pickerStyle(.menu)
                                .labelsHidden()
                                .fixedSize()
                                .controlSize(.small)
                                .help("监视器样式")
                                .accessibilityIdentifier("speakerLayoutMonitorStyle")
                            }
                            if showsZoomButtons { MonitorZoomButtons(value: Binding(get: { zoom }, set: setZoom)) }
                        }
                        .padding(12)
                    }
                }

    }

    private var angleInformation: some View {
        Text("角度：水平 \(horizontalDegrees)° · 仰角 \(Int((pitch * 180 / .pi).rounded()))°")
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityLabel("当前视角，水平 \(horizontalDegrees) 度，仰角 \(Int((pitch * 180 / .pi).rounded())) 度")
    }

    private var positionButtons: some View {
        let choices = positionChoices
        return MonitorViewpointPicker(titles: choices.map(\.0),
            selection: choices.first { $0.1 == activePreset }?.0) { title in
            if let preset = choices.first(where: { $0.0 == title })?.1 { select(preset) }
        }
    }

    private var positionChoices: [(String, ViewPreset)] {
        let choices: [(String, ViewPreset)] = [("角度", .angle), ("后侧", .rear), ("左侧", .left),
                                              ("右侧", .right), ("俯视", .overhead), ("自定义", .custom)]
        return showsOverheadPreset ? choices : choices.filter { $0.1 != .overhead }
    }

    private var standardPositionButtons: some View {
        VStack(spacing: 6) {
            ForEach(Array(positionChoices.enumerated()), id: \.offset) { _, choice in
                standardButton(choice.0, choice.1)
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.24), value: activePreset)
    }

    private func standardButton(_ title: String, _ preset: ViewPreset) -> some View {
        Button {
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
            select(preset)
        } label: {
            Text(title)
                .frame(width: verticalControls ? 54 : nil, height: 26)
                .foregroundStyle(activePreset == preset ? Color.white : Color.primary)
                .background {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(activePreset == preset ? Color.accentColor : Color.primary.opacity(0.08))
                }
        }
        .frame(width: verticalControls ? 58 : nil, height: 30)
        .buttonStyle(.plain)
        .tint(activePreset == preset ? Color.accentColor : .secondary)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.24), value: activePreset)
        .accessibilityIdentifier("speakerViewpoint-\(title)")
        .accessibilityValue(activePreset == preset ? "已选择" : "未选择")
    }


    private var horizontalDegrees: Int {
        SpeakerMonitorViewpoint.degrees(for: yaw)
    }

    private func boundedZoom(_ value: Double) -> Double { min(2, max(1, value)) }

    private func rotate(dx: Double, dy: Double) {
        stopViewTransition()
        yaw -= dx * 0.008
        pitch = SpeakerMonitorViewpoint.boundedPitch(pitch + dy * 0.006)
        customOrbit = .init(yaw: yaw, pitch: pitch, zoom: zoom)
    }

    private func setZoom(_ value: Double) {
        guard allowsZoom else { return }
        stopViewTransition()
        zoom = boundedZoom(value)
        customOrbit = .init(yaw: yaw, pitch: pitch, zoom: zoom)
    }

    private func stopViewTransition() {
        viewTransition = nil
    }

    private func apply(_ orbit: SpeakerMonitorViewpoint.Orbit) {
        yaw = orbit.yaw
        pitch = SpeakerMonitorViewpoint.boundedPitch(orbit.pitch)
        zoom = allowsZoom ? boundedZoom(orbit.zoom) : 1
    }

    private func nativeOrbitChanged(_ orbit: SpeakerMonitorViewpoint.Orbit, finished: Bool) {
        let now = CACurrentMediaTime()
        // Sample angle text at 10 Hz, but never skip crossing a preset while
        // dragging: its selection animation must begin on that mouse event.
        let changedPreset = viewTransition == nil && preset(for: orbit) != activePreset
        guard finished || changedPreset || now - lastOrbitInformationUpdate >= 0.1 else { return }
        lastOrbitInformationUpdate = now
        apply(orbit)
        if viewTransition != nil {
            if finished { viewTransition = nil }
        } else { customOrbit = orbit }
    }

    private var activePreset: ViewPreset? {
        preset(for: viewTransition?.target ?? .init(yaw: yaw, pitch: pitch, zoom: zoom))
    }

    private func preset(for orbit: SpeakerMonitorViewpoint.Orbit) -> ViewPreset {
        let yaw = orbit.yaw
        let pitch = orbit.pitch
        let angle = SpeakerMonitorViewpoint.anglePreset(for: monitorStyle)
        if isNear(yaw, angle.yaw) && isNear(pitch, angle.pitch) { return .angle }
        if isNear(yaw, SpeakerMonitorViewpoint.rearYaw) && isNear(pitch, 0) { return .rear }
        if isNear(yaw, SpeakerMonitorViewpoint.leftYaw) && isNear(pitch, 0) { return .left }
        if isNear(yaw, SpeakerMonitorViewpoint.rightYaw) && isNear(pitch, 0) { return .right }
        if showsOverheadPreset && isNear(yaw, SpeakerMonitorViewpoint.overheadYaw) && isNear(pitch, SpeakerMonitorViewpoint.maximumPitch) { return .overhead }
        return .custom
    }

    private func isNear(_ lhs: Double, _ rhs: Double) -> Bool {
        abs(atan2(sin(lhs - rhs), cos(lhs - rhs))) < 0.012
    }

    private func select(_ preset: ViewPreset) {
        switch preset {
        case .angle:
            let angle = SpeakerMonitorViewpoint.anglePreset(for: monitorStyle)
            setView(yaw: angle.yaw, pitch: angle.pitch)
        case .rear:
            setView(yaw: SpeakerMonitorViewpoint.rearYaw, pitch: 0)
        case .left:
            setView(yaw: SpeakerMonitorViewpoint.leftYaw, pitch: 0)
        case .right:
            setView(yaw: SpeakerMonitorViewpoint.rightYaw, pitch: 0)
        case .overhead:
            setView(yaw: SpeakerMonitorViewpoint.overheadYaw, pitch: SpeakerMonitorViewpoint.maximumPitch)
        case .custom:
            let target = customOrbit
            setView(yaw: target.yaw, pitch: target.pitch, zoom: target.zoom)
        }
    }

    private func setView(yaw targetYaw: Double, pitch targetPitch: Double, zoom targetZoom: Double? = nil) {
        stopViewTransition()
        let target = SpeakerMonitorViewpoint.Orbit(yaw: targetYaw, pitch: SpeakerMonitorViewpoint.boundedPitch(targetPitch), zoom: allowsZoom ? boundedZoom(targetZoom ?? zoom) : 1)
        if reduceMotion {
            apply(target)
            return
        }
        let yawDelta = atan2(sin(targetYaw - yaw), cos(targetYaw - yaw))
        let distance = hypot(yawDelta, target.pitch - pitch)
        let duration = min(0.65, 0.32 + distance / .pi * 0.33)
        viewTransition = .init(target: target, duration: duration)
    }

}

/// Shared camera scale control for the room and spherical playback monitors.
struct MonitorZoomButtons: View {
    @Binding var value: Double

    var body: some View {
        HStack(spacing: 6) {
            Button { value = max(1, value - 0.1) } label: {
                Image(systemName: "minus.magnifyingglass")
            }
            .disabled(value <= 1.001)
            .accessibilityLabel("缩小 3D 空间监视器")
            .help("缩小 3D 空间监视器")
            Button { value = min(2, value + 0.1) } label: {
                Image(systemName: "plus.magnifyingglass")
            }
            .disabled(value >= 1.999)
            .accessibilityLabel("放大 3D 空间监视器")
            .help("放大 3D 空间监视器")
        }
        .controlSize(.small)
        .buttonStyle(.bordered)
    }
}
