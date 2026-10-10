import SwiftUI

struct SpeakerLayoutGuideView: View {
    var goBack: () -> Void
    @State private var yaw = -0.62
    @State private var pitch = 0.38
    @State private var zoom = 1.0
    @State private var lastDrag: CGSize = .zero
    @GestureState private var magnification = 1.0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Button("返回", systemImage: "chevron.left", action: goBack)
                Spacer()
                Text("扬声器布局参考").font(.title2.weight(.semibold))
                Spacer()
                Button("重置视角", systemImage: "arrow.counterclockwise", action: resetView)
                    .buttonStyle(.bordered)
            }
            .padding(.horizontal, 4)

            VStack(spacing: 10) {
                HStack {
                    Text("4 × 4 × 3 空间网格").font(.headline)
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
                Text("每格边长一致 · 拖动旋转 · 双指缩放")
                    .font(.caption).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)

                SpeakerLayoutScene(yaw: yaw, pitch: pitch, zoom: boundedZoom(zoom * magnification))
                    .contentShape(Rectangle())
                    .gesture(dragGesture)
                    .simultaneousGesture(MagnifyGesture()
                        .updating($magnification) { value, state, _ in state = value.magnification }
                        .onEnded { zoom = boundedZoom(zoom * $0.magnification) })
                    .focusable()
                    .onKeyPress(.leftArrow) { yaw -= 0.1; return .handled }
                    .onKeyPress(.rightArrow) { yaw += 0.1; return .handled }
                    .onKeyPress(.upArrow) { pitch = boundedPitch(pitch + 0.1); return .handled }
                    .onKeyPress(.downArrow) { pitch = boundedPitch(pitch - 0.1); return .handled }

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

    private var dragGesture: some Gesture {
        DragGesture()
            .onChanged { value in
                let delta = CGSize(width: value.translation.width - lastDrag.width,
                                   height: value.translation.height - lastDrag.height)
                yaw += delta.width * 0.008
                pitch = boundedPitch(pitch + delta.height * 0.006)
                lastDrag = value.translation
            }
            .onEnded { _ in lastDrag = .zero }
    }

    private func boundedZoom(_ value: Double) -> Double { min(2.2, max(0.6, value)) }
    private func boundedPitch(_ value: Double) -> Double { min(.pi / 2, max(-.pi / 2, value)) }

    private func resetView() {
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.25)) {
            yaw = -0.62
            pitch = 0.38
            zoom = 1
            lastDrag = .zero
        }
    }
}

private struct SpeakerLayoutScene: View {
    let yaw: Double
    let pitch: Double
    let zoom: Double

    var body: some View {
        Canvas { context, size in
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            // A bounding sphere fits every orientation without changing scale
            // during rotation. The room occupies most of the available canvas.
            let diameter = sqrt(4 * 4 + 4 * 4 + 3 * 3.0)
            let scale = max(1, min((size.width - 24) / diameter,
                                   (size.height - 24) / diameter)) * zoom
            let surfaces = SpeakerRoomGeometry.surfaces.sorted { a, b in
                a.map { rotated($0).z }.reduce(0, +) < b.map { rotated($0).z }.reduce(0, +)
            }
            for vertices in surfaces {
                var surface = Path()
                for (index, point) in vertices.enumerated() {
                    if index == 0 { surface.move(to: project(point, center, scale)) }
                    else { surface.addLine(to: project(point, center, scale)) }
                }
                surface.closeSubpath()
                context.fill(surface, with: .color(Color.blue.opacity(0.045)))
            }
            var grid = Path()
            for segment in SpeakerRoomGeometry.segments {
                grid.move(to: project(segment.start, center, scale))
                grid.addLine(to: project(segment.end, center, scale))
            }
            context.stroke(grid, with: .color(Color.blue.opacity(0.55)), lineWidth: 1.25)
        }
        .clipped()
        .accessibilityLabel("可旋转的四乘四乘三空间网格，底面十六格，每面墙十二格，无人物模型")
        .accessibilityHint("使用方向键旋转，或使用放大和缩小按钮调整尺寸")
    }

    private func rotated(_ point: SpeakerRoomGeometry.Point) -> SpeakerRoomGeometry.Point {
        SpeakerRoomGeometry.project(point, yaw: yaw, pitch: pitch)
    }

    private func project(_ point: SpeakerRoomGeometry.Point, _ center: CGPoint, _ scale: CGFloat) -> CGPoint {
        let projected = rotated(point)
        return CGPoint(x: center.x + projected.x * scale, y: center.y - projected.y * scale)
    }
}
