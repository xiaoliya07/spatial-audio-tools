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
    private struct ViewTransition {
        var start: SpeakerMonitorViewpoint.Orbit
        let target: SpeakerMonitorViewpoint.Orbit
        let started: TimeInterval
        let duration: TimeInterval
        var nativeStartCaptured = false
    }

    let speakers: SpeakerMonitorLayout
    var highlightedSpeaker: String? = nil
    var showsSpeakers = true
    var objects: [ADMObjectPosition] = []
    var objectFrameProvider: (() -> [ADMObjectPosition])?
    var objectsAnimating = false
    var smoothsObjectMotion = true
    var zoomEnabled = true
    var verticalControls = false
    var monitorStyle: ObjectMonitorStyle = .logicPro
    var drawsChrome = true
    var showsObjectNumbers = false
    var showsObjectColors = false
    var objectSeekRevision = 0
    var objectsPreparingSeek = false
    var sharedOrbit: SpeakerMonitorOrbitState? = nil
    @State private var localOrbit = SpeakerMonitorOrbitState()
    private var orbit: SpeakerMonitorOrbitState { sharedOrbit ?? localOrbit }
    private var yaw: Double { get { orbit.yaw } nonmutating set { orbit.yaw = newValue } }
    private var pitch: Double { get { orbit.pitch } nonmutating set { orbit.pitch = newValue } }
    private var zoom: Double { get { orbit.zoom } nonmutating set { orbit.zoom = newValue } }
    @State private var viewTransition: ViewTransition?
    private var initializedView: Bool { get { orbit.initialized } nonmutating set { orbit.initialized = newValue } }
    @State private var lastOrbitInformationUpdate = 0.0
    private var customOrbit: SpeakerMonitorViewpoint.Orbit {
        get { orbit.custom } nonmutating set { orbit.custom = newValue }
    }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        monitor
            .onAppear {
                guard !initializedView else { return }
                initializedView = true
                let initial = SpeakerMonitorViewpoint.anglePreset(for: monitorStyle)
                apply(initial)
                customOrbit = initial
            }
            .onChange(of: monitorStyle) { _, _ in
                let target = SpeakerMonitorViewpoint.anglePreset(for: monitorStyle)
                setView(yaw: target.yaw, pitch: target.pitch)
            }
            .onDisappear { stopViewTransition() }
    }

    private var monitor: some View {
        Group {
            if verticalControls {
                HStack(spacing: 0) {
                    verticalPositionButtons
                    sceneViewport
                }
            } else {
                VStack(spacing: 0) {
                    sceneViewport
                    monitorFooter
                }
            }
        }
        .background(drawsChrome ? Color(nsColor: SpeakerRoomSceneCanvas.surfaceColor(for: colorScheme, style: monitorStyle)) : .clear,
                    in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(drawsChrome && colorScheme == .light ? Color.gray.opacity(0.32) : .clear, lineWidth: 1)
                .allowsHitTesting(false)
        }
        .overlay(alignment: .top) {
            HStack(alignment: .top) {
                angleInformation
                Spacer(minLength: 0)
                if zoomEnabled { zoomInformation }
            }
            .padding(.horizontal, verticalControls ? 10 : 14)
            .padding(.top, 12)
            .allowsHitTesting(false)
        }
    }

    private var sceneViewport: some View {
        SpeakerRoomSceneView(yaw: yaw, pitch: pitch, zoom: zoom, speakers: speakers,
                                 highlightedSpeaker: highlightedSpeaker, showsSpeakers: showsSpeakers,
                                 objects: objects, roundsBottomCorners: verticalControls,
                                 objectFrameProvider: objectFrameProvider, objectsAnimating: objectsAnimating,
                                 smoothsObjectMotion: smoothsObjectMotion,
                                 monitorStyle: monitorStyle, showsObjectNumbers: showsObjectNumbers,
                                 showsObjectColors: showsObjectColors,
                                 objectSeekRevision: objectSeekRevision, objectsPreparingSeek: objectsPreparingSeek,
                                 onAnimationFrame: animationFrame,
                                 onOrbitChanged: nativeOrbitChanged,
                                 onRotate: { dx, dy in rotate(dx: dx, dy: dy) },
                                 onZoom: zoomEnabled ? { factor in setZoom(zoom * factor) } : nil,
                                 onInteractionBegan: stopViewTransition)
                .contentShape(Rectangle())
                .focusable()
                .onKeyPress(.leftArrow) { rotate(dx: -12.5, dy: 0); return .handled }
                .onKeyPress(.rightArrow) { rotate(dx: 12.5, dy: 0); return .handled }
                .onKeyPress(.upArrow) { rotate(dx: 0, dy: -16.7); return .handled }
                .onKeyPress(.downArrow) { rotate(dx: 0, dy: 16.7); return .handled }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

    }

    private var animationFrame: ((TimeInterval, SpeakerMonitorViewpoint.Orbit) -> SpeakerMonitorViewpoint.Orbit?)? {
        guard viewTransition != nil else { return nil }
        return { timestamp, current in advanceViewTransition(at: timestamp, current: current) }
    }

    private var verticalPositionButtons: some View {
        VStack(spacing: 6) {
            presetButton("角度", .angle)
            presetButton("后侧", .rear)
            presetButton("左侧", .left)
            presetButton("右侧", .right)
            presetButton("俯视", .overhead)
            presetButton("自定义", .custom)
        }
        .controlSize(.small)
        .buttonStyle(.bordered)
        .padding(.leading, 10)
        .padding(.trailing, 6)
        .foregroundStyle(.primary)
    }

    private var monitorFooter: some View {
        VStack(spacing: 10) {
            HStack(spacing: 6) { positionButtons }
            .controlSize(.small)
            .buttonStyle(.bordered)
        }
        .padding(12)
        .foregroundStyle(.primary)
    }

    private var angleInformation: some View {
        Text("角度：水平 \(horizontalDegrees)° · 仰角 \(Int((pitch * 180 / .pi).rounded()))°")
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityLabel("当前视角，水平 \(horizontalDegrees) 度，仰角 \(Int((pitch * 180 / .pi).rounded())) 度")
    }

    private var zoomInformation: some View {
        Text("缩放 \(Int((zoom * 100).rounded()))%")
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
            .fixedSize()
    }

    @ViewBuilder private var positionButtons: some View {
        presetButton("角度", .angle)
        Spacer().frame(width: 12)
        presetButton("后侧", .rear)
        presetButton("左侧", .left)
        presetButton("右侧", .right)
        presetButton("俯视", .overhead)
        Spacer().frame(width: 12)
        presetButton("自定义", .custom)
    }

    private func presetButton(_ title: String, _ preset: ViewPreset) -> some View {
        Button { select(preset) } label: {
            if verticalControls {
                Text(title).frame(width: 44, height: 22, alignment: .center)
            } else {
                Text(title)
            }
        }
            .tint(activePreset == .some(preset) ? Color.accentColor : Color.secondary)
            .accessibilityValue(activePreset == .some(preset) ? "已选择" : "未选择")
    }

    private var horizontalDegrees: Int {
        SpeakerMonitorViewpoint.degrees(for: yaw)
    }

    private func boundedZoom(_ value: Double) -> Double { min(2.2, max(0.6, value)) }

    private func rotate(dx: Double, dy: Double) {
        stopViewTransition()
        yaw -= dx * 0.008
        pitch = SpeakerMonitorViewpoint.boundedPitch(pitch + dy * 0.006)
        customOrbit = .init(yaw: yaw, pitch: pitch, zoom: zoom)
    }

    private func setZoom(_ value: Double) {
        guard zoomEnabled else { return }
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
        zoom = zoomEnabled ? orbit.zoom : 1
    }

    private func nativeOrbitChanged(_ orbit: SpeakerMonitorViewpoint.Orbit, finished: Bool) {
        let now = CACurrentMediaTime()
        guard finished || now - lastOrbitInformationUpdate >= 0.1 else { return }
        lastOrbitInformationUpdate = now
        apply(orbit)
        customOrbit = orbit
    }

    private var activePreset: ViewPreset? {
        guard viewTransition == nil else { return nil }
        let angle = SpeakerMonitorViewpoint.anglePreset(for: monitorStyle)
        if isNear(yaw, angle.yaw) && isNear(pitch, angle.pitch) { return .angle }
        if isNear(yaw, SpeakerMonitorViewpoint.rearYaw) && isNear(pitch, 0) { return .rear }
        if isNear(yaw, SpeakerMonitorViewpoint.leftYaw) && isNear(pitch, 0) { return .left }
        if isNear(yaw, SpeakerMonitorViewpoint.rightYaw) && isNear(pitch, 0) { return .right }
        if isNear(yaw, SpeakerMonitorViewpoint.overheadYaw) && isNear(pitch, SpeakerMonitorViewpoint.maximumPitch) { return .overhead }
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

    private func setView(yaw targetYaw: Double, pitch targetPitch: Double, zoom targetZoom: Double = 1) {
        stopViewTransition()
        let start = SpeakerMonitorViewpoint.Orbit(yaw: yaw, pitch: pitch, zoom: zoom)
        let target = SpeakerMonitorViewpoint.Orbit(yaw: targetYaw, pitch: SpeakerMonitorViewpoint.boundedPitch(targetPitch), zoom: zoomEnabled ? boundedZoom(targetZoom) : 1)
        if reduceMotion {
            apply(target)
            return
        }
        let yawDelta = atan2(sin(targetYaw - yaw), cos(targetYaw - yaw))
        let distance = hypot(yawDelta, target.pitch - pitch)
        let duration = min(0.65, 0.32 + distance / .pi * 0.33)
        viewTransition = ViewTransition(start: start, target: target,
                                        started: CACurrentMediaTime(), duration: duration)
    }

    private func advanceViewTransition(at timestamp: TimeInterval, current: SpeakerMonitorViewpoint.Orbit) -> SpeakerMonitorViewpoint.Orbit? {
        guard var transition = viewTransition else { return nil }
        if !transition.nativeStartCaptured {
            transition.start = current
            transition.nativeStartCaptured = true
            viewTransition = transition
        }
        let progress = min(1, max(0, (timestamp - transition.started) / transition.duration))
        let orbit = SpeakerMonitorViewpoint.interpolate(from: transition.start, to: transition.target, progress: progress)
        // Render every native display frame; publish angle text at 10 Hz only.
        if progress >= 1 || timestamp - lastOrbitInformationUpdate >= 0.1 {
            lastOrbitInformationUpdate = timestamp
            apply(orbit)
        }
        if progress >= 1 { viewTransition = nil }
        return orbit
    }

}
