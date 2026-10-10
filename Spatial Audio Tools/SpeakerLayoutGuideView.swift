import SwiftUI

struct SpeakerLayoutGuideView: View {
    var goBack: () -> Void
    @State private var yaw = -0.62
    @State private var pitch = 0.38
    @State private var zoom = 1.0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Button("返回", systemImage: "chevron.left", action: goBack)
                Spacer()
                Text("3D 对象监视器").font(.title2.weight(.semibold))
                Spacer()
                Button("重置视角", systemImage: "arrow.counterclockwise", action: resetView)
                    .buttonStyle(.bordered)
            }
            .padding(.horizontal, 4)

            VStack(spacing: 10) {
                HStack {
                    Text("4 × 4 × 2.5 空间模型").font(.headline)
                    Spacer()
                    Button { zoom = boundedZoom(zoom / 1.15) } label: {
                        Image(systemName: "minus.magnifyingglass")
                    }
                    .accessibilityLabel("缩小模型")
                    Button { zoom = boundedZoom(zoom * 1.15) } label: {
                        Image(systemName: "plus.magnifyingglass")
                    }
                    .accessibilityLabel("放大模型")
                }
                Text("真实透视 · 拖动旋转 · 双指缩放")
                    .font(.caption).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)

                SpeakerRoomSceneView(yaw: yaw, pitch: pitch, zoom: zoom, onRotate: { dx, dy in
                    yaw -= dx * 0.008
                    pitch = boundedPitch(pitch + dy * 0.006)
                }, onZoom: { factor in zoom = boundedZoom(zoom * factor) })
                    .contentShape(Rectangle())
                    .focusable()
                    .onKeyPress(.leftArrow) { yaw += 0.1; return .handled }
                    .onKeyPress(.rightArrow) { yaw -= 0.1; return .handled }
                    .onKeyPress(.upArrow) { pitch = boundedPitch(pitch - 0.1); return .handled }
                    .onKeyPress(.downArrow) { pitch = boundedPitch(pitch + 0.1); return .handled }

                HStack {
                    Button("斜视") { setView(yaw: -0.62, pitch: 0.38) }
                    Button("正面") { setView(yaw: 0, pitch: 0) }
                    Button("左侧") { setView(yaw: -.pi / 2, pitch: 0) }
                    Button("右侧") { setView(yaw: .pi / 2, pitch: 0) }
                    Button("俯视") { setView(yaw: 0, pitch: .pi / 2 - 0.001) }
                }
                .controlSize(.small)
                .frame(maxWidth: .infinity)

                Text("X：左 −100 · 右 +100   Y：后 −100 · 前 +100   Z：底 0 · 顶 100")
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .padding(14)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
            .overlay { RoundedRectangle(cornerRadius: 12).stroke(Color.primary.opacity(0.14)) }
        }
        .padding(.vertical, 4)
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

    private func resetView() {
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.25)) {
            yaw = -0.62
            pitch = 0.38
            zoom = 1
        }
    }
}
