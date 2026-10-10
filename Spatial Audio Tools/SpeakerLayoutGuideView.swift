import SwiftUI

struct SpeakerLayoutGuideView: View {
    var goBack: () -> Void
    @State private var yaw = -0.62
    @State private var pitch = 0.38
    @State private var zoom = 1.0
    @State private var lastDrag: CGSize = .zero

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Button("返回", systemImage: "chevron.left", action: goBack)
                Spacer()
                Text("扬声器布局参考").font(.title2.weight(.semibold))
                Spacer()
                Button("重置视角", systemImage: "arrow.counterclockwise") { resetView() }
                    .buttonStyle(.bordered)
            }
            .padding(.horizontal, 4)

            ZStack(alignment: .bottom) {
                SpeakerLayoutScene(yaw: yaw, pitch: pitch, zoom: zoom)
                    .background(Color(nsColor: .windowBackgroundColor))
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay { RoundedRectangle(cornerRadius: 12).stroke(Color.primary.opacity(0.14)) }
                    .gesture(dragGesture)
                    .gesture(MagnifyGesture().onChanged { value in
                        zoom = min(1.6, max(0.7, value.magnification * zoom))
                    })
                    .overlay(alignment: .topLeading) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("4 × 4 × 3 空间网格").font(.headline)
                            Text("长 4 · 宽 4 · 高 3，拖动旋转视角").font(.caption).foregroundStyle(.secondary)
                        }
                        .padding(14)
                    }
                Text("X：左 −100 · 右 +100     Y：后 −100 · 前 +100     Z：底 0 · 顶 100")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .padding(10)
                    .background(.regularMaterial, in: Capsule())
                    .padding(14)
            }
            .frame(minHeight: 420)
        }
        .padding(.vertical, 4)
    }

    private var dragGesture: some Gesture {
        DragGesture()
            .onChanged { value in
                let delta = CGSize(width: value.translation.width - lastDrag.width,
                                   height: value.translation.height - lastDrag.height)
                yaw += delta.width * 0.008
                pitch = min(1.15, max(-0.15, pitch + delta.height * 0.006))
                lastDrag = value.translation
            }
            .onEnded { _ in lastDrag = .zero }
    }

    private func resetView() {
        withAnimation(.easeInOut(duration: 0.25)) {
            yaw = -0.62; pitch = 0.38; zoom = 1
        }
    }
}

private struct SpeakerLayoutScene: View {
    let yaw: Double
    let pitch: Double
    let zoom: Double

    var body: some View {
        Canvas { context, size in
            let center = CGPoint(x: size.width / 2, y: size.height / 2 + 24)
            // Orthographic projection keeps all four vertical edges parallel and
            // prevents the near side from becoming disproportionately large.
            let scale = min(size.width, size.height) * 0.0022 * zoom
            let grid: [Double] = [-100, -33.333, 33.333, 100]
            let lineColor = Color.accentColor.opacity(0.55)
            var floor = Path()
            for x in grid { addLine(&floor, project(Point3(x, -100, 0), center, scale), project(Point3(x, 100, 0), center, scale)) }
            for y in grid { addLine(&floor, project(Point3(-100, y, 0), center, scale), project(Point3(100, y, 0), center, scale)) }
            context.stroke(floor, with: .color(lineColor), lineWidth: 1)
            let corners = [Point3(-100, -100, 0), Point3(100, -100, 0), Point3(100, 100, 0), Point3(-100, 100, 0)]
            var box = Path()
            for height in [0.0, 33.333, 66.667, 100.0] {
                for index in corners.indices {
                    let current = corners[index]
                    let next = corners[(index + 1) % corners.count]
                    addLine(&box,
                            project(Point3(current.x, current.y, height), center, scale),
                            project(Point3(next.x, next.y, height), center, scale))
                }
            }
            for index in corners.indices {
                addLine(&box, project(corners[index], center, scale),
                        project(Point3(corners[index].x, corners[index].y, 100), center, scale))
            }
            context.stroke(box, with: .color(lineColor), lineWidth: 1.4)
        }
    }

    private func project(_ point: Point3, _ center: CGPoint, _ scale: CGFloat) -> CGPoint {
        let cy = cos(yaw), sy = sin(yaw)
        let x = point.x * cy - point.y * sy
        let depth = point.x * sy + point.y * cy
        let cp = cos(pitch), sp = sin(pitch)
        let vertical = point.z * cp - depth * sp
        return CGPoint(x: center.x + x * scale, y: center.y - vertical * scale)
    }

    private func addLine(_ path: inout Path, _ a: CGPoint, _ b: CGPoint) {
        path.move(to: a); path.addLine(to: b)
    }

    private struct Point3 {
        let x: Double; let y: Double; let z: Double
        init(_ x: Double, _ y: Double, _ z: Double) { self.x = x; self.y = y; self.z = z }
    }
}
