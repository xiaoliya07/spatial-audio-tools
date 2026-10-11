import SwiftUI

struct SpeakerLayoutGuideView: View {
    private enum ViewPreset {
        case angle, rear, left, right, overhead, custom
    }

    var goBack: () -> Void
    @State private var yaw = SpeakerMonitorViewpoint.angleYaw
    @State private var pitch = SpeakerMonitorViewpoint.anglePitch
    @State private var zoom = 1.0
    @State private var speakers = SpeakerMonitorLayout()
    @State private var highlightedSpeaker: String?
    @State private var viewTransition: Task<Void, Never>?
    @State private var customOrbit = SpeakerMonitorViewpoint.Orbit(yaw: SpeakerMonitorViewpoint.angleYaw,
                                                                    pitch: SpeakerMonitorViewpoint.anglePitch,
                                                                    zoom: 1)
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Button("返回", systemImage: "chevron.left", action: goBack)
                Spacer()
                Text("3D 对象监视器").font(.title2.weight(.semibold))
                Spacer()
            }

            GeometryReader { geometry in
                HStack(alignment: .top, spacing: 16) {
                    monitor
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    SpeakerMonitorControls(layout: $speakers, highlightedSpeaker: $highlightedSpeaker)
                        .frame(width: min(340, max(220, geometry.size.width * 0.42)))
                }
            }
        }
        .padding(.vertical, 4)
        .onDisappear { stopViewTransition() }
    }

    private var monitor: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .top) {
                SpeakerRoomSceneView(yaw: yaw, pitch: pitch, zoom: zoom, speakers: speakers,
                                     highlightedSpeaker: highlightedSpeaker, onRotate: { dx, dy in
                    rotate(dx: dx, dy: dy)
                }, onZoom: { factor in setZoom(zoom * factor) }, onInteractionBegan: stopViewTransition)
                    .contentShape(Rectangle())
                    .focusable()
                    .onKeyPress(.leftArrow) { rotate(dx: -12.5, dy: 0); return .handled }
                    .onKeyPress(.rightArrow) { rotate(dx: 12.5, dy: 0); return .handled }
                    .onKeyPress(.upArrow) { rotate(dx: 0, dy: -16.7); return .handled }
                    .onKeyPress(.downArrow) { rotate(dx: 0, dy: 16.7); return .handled }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                HStack(alignment: .top) {
                    angleInformation
                    Spacer(minLength: 0)
                    zoomInformation
                }
                .padding(.horizontal, 14)
                .padding(.top, 12)
                .allowsHitTesting(false)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            monitorFooter
        }
        .background(Color(nsColor: SpeakerRoomSceneCanvas.surfaceColor(for: colorScheme)),
                    in: RoundedRectangle(cornerRadius: 16, style: .continuous))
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
        Button(title) { select(preset) }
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
        stopViewTransition()
        zoom = boundedZoom(value)
        customOrbit = .init(yaw: yaw, pitch: pitch, zoom: zoom)
    }

    private func stopViewTransition() {
        viewTransition?.cancel()
        viewTransition = nil
    }

    private func apply(_ orbit: SpeakerMonitorViewpoint.Orbit) {
        yaw = orbit.yaw
        pitch = SpeakerMonitorViewpoint.boundedPitch(orbit.pitch)
        zoom = orbit.zoom
    }

    private var activePreset: ViewPreset? {
        guard viewTransition == nil else { return nil }
        if isNear(yaw, SpeakerMonitorViewpoint.angleYaw) && isNear(pitch, SpeakerMonitorViewpoint.anglePitch) { return .angle }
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
            setView(yaw: SpeakerMonitorViewpoint.angleYaw, pitch: SpeakerMonitorViewpoint.anglePitch)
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
        let target = SpeakerMonitorViewpoint.Orbit(yaw: targetYaw, pitch: SpeakerMonitorViewpoint.boundedPitch(targetPitch), zoom: boundedZoom(targetZoom))
        if reduceMotion {
            apply(target)
            return
        }
        let yawDelta = atan2(sin(targetYaw - yaw), cos(targetYaw - yaw))
        let distance = hypot(yawDelta, target.pitch - pitch)
        let duration = min(0.65, 0.32 + distance / .pi * 0.33)
        // Updating orbit state each frame uses the same spherical path as manual dragging.
        // A replacement transition starts from the most recently displayed frame.
        viewTransition = Task { @MainActor in
            let started = ProcessInfo.processInfo.systemUptime
            while !Task.isCancelled {
                let progress = min(1, (ProcessInfo.processInfo.systemUptime - started) / duration)
                apply(SpeakerMonitorViewpoint.interpolate(from: start, to: target, progress: progress))
                if progress >= 1 {
                    viewTransition = nil
                    return
                }
                do { try await Task.sleep(for: .milliseconds(16)) }
                catch { return }
            }
        }
    }

}
