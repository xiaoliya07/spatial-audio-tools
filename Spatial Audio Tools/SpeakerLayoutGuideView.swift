import SwiftUI

struct SpeakerLayoutGuideView: View {
    var goBack: () -> Void
    @State private var yaw = SpeakerMonitorViewpoint.angleYaw
    @State private var pitch = SpeakerMonitorViewpoint.anglePitch
    @State private var zoom = 1.0
    @State private var speakers = SpeakerMonitorLayout()

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Button("返回", systemImage: "chevron.left", action: goBack)
                Spacer()
                Text("3D 对象监视器").font(.title2.weight(.semibold))
                Spacer()
                Button("重置视角", systemImage: "arrow.counterclockwise") {
                    setView(yaw: SpeakerMonitorViewpoint.angleYaw, pitch: SpeakerMonitorViewpoint.anglePitch)
                }
                .buttonStyle(.bordered)
            }

            GeometryReader { geometry in
                HStack(alignment: .top, spacing: 16) {
                    monitor
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    SpeakerMonitorControls(layout: $speakers)
                        .frame(width: min(280, geometry.size.width * 0.48))
                }
            }
        }
        .padding(.vertical, 4)
    }

    private var monitor: some View {
        VStack(spacing: 12) {
            SpeakerRoomSceneView(yaw: yaw, pitch: pitch, zoom: zoom, speakers: speakers, onRotate: { dx, dy in
                yaw -= dx * 0.008
                pitch = boundedPitch(pitch + dy * 0.006)
            }, onZoom: { factor in zoom = boundedZoom(zoom * factor) })
                .contentShape(Rectangle())
                .focusable()
                .onKeyPress(.leftArrow) { yaw += 0.1; return .handled }
                .onKeyPress(.rightArrow) { yaw -= 0.1; return .handled }
                .onKeyPress(.upArrow) { pitch = boundedPitch(pitch - 0.1); return .handled }
                .onKeyPress(.downArrow) { pitch = boundedPitch(pitch + 0.1); return .handled }

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    angleInformation
                    Spacer(minLength: 0)
                    zoomButtons
                }
                VStack(spacing: 8) {
                    angleInformation
                    zoomButtons
                }
            }

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) { positionButtons }
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 3), spacing: 6) {
                    positionButtons
                }
            }
            .controlSize(.small)
            .buttonStyle(.bordered)
        }
    }

    private var angleInformation: some View {
        Text("角度：水平 \(horizontalDegrees)° · 仰角 \(Int((pitch * 180 / .pi).rounded()))°")
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
            .fixedSize()
            .accessibilityLabel("当前视角，水平 \(horizontalDegrees) 度，仰角 \(Int((pitch * 180 / .pi).rounded())) 度")
    }

    private var zoomButtons: some View {
        HStack(spacing: 6) {
            Button { zoom = boundedZoom(zoom / 1.15) } label: {
                Image(systemName: "minus.magnifyingglass")
            }
            .accessibilityLabel("缩小模型")
            Button { zoom = boundedZoom(zoom * 1.15) } label: {
                Image(systemName: "plus.magnifyingglass")
            }
            .accessibilityLabel("放大模型")
        }
        .controlSize(.small)
    }

    @ViewBuilder private var positionButtons: some View {
        Button("角度") { setView(yaw: SpeakerMonitorViewpoint.angleYaw, pitch: SpeakerMonitorViewpoint.anglePitch) }
        Button("正面") { setView(yaw: SpeakerMonitorViewpoint.frontYaw, pitch: 0) }
        Button("后侧") { setView(yaw: SpeakerMonitorViewpoint.rearYaw, pitch: 0) }
        Button("左侧") { setView(yaw: SpeakerMonitorViewpoint.leftYaw, pitch: 0) }
        Button("右侧") { setView(yaw: SpeakerMonitorViewpoint.rightYaw, pitch: 0) }
        Button("俯视") { setView(yaw: SpeakerMonitorViewpoint.frontYaw, pitch: .pi / 2 - 0.001) }
    }

    private var horizontalDegrees: Int {
        SpeakerMonitorViewpoint.degrees(for: yaw)
    }

    private func boundedZoom(_ value: Double) -> Double { min(2.2, max(0.6, value)) }
    private func boundedPitch(_ value: Double) -> Double {
        min(.pi / 2 - 0.001, max(-.pi / 2 + 0.001, value))
    }

    private func setView(yaw: Double, pitch: Double) {
        self.yaw = yaw
        self.pitch = pitch
        zoom = 1
    }

}
