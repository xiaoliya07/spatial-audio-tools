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
                            Text("4 × 4 网格 · 400 × 400 × 100").font(.headline)
                            Text("拖动旋转视角，双指或滚轮缩放").font(.caption).foregroundStyle(.secondary)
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
            let scale = min(size.width, size.height) * 0.00225 * zoom
            let grid: [Double] = [-100, -33.333, 33.333, 100]
            let lineColor = Color.accentColor.opacity(0.55)
            var floor = Path()
            for x in grid { addLine(&floor, project(Point3(x, -100, 0), center, scale), project(Point3(x, 100, 0), center, scale)) }
            for y in grid { addLine(&floor, project(Point3(-100, y, 0), center, scale), project(Point3(100, y, 0), center, scale)) }
            context.stroke(floor, with: .color(lineColor), lineWidth: 1)
            let corners = [Point3(-100, -100, 0), Point3(100, -100, 0), Point3(100, 100, 0), Point3(-100, 100, 0)]
            var box = Path()
            for index in corners.indices { addLine(&box, project(corners[index], center, scale), project(Point3(corners[index].x, corners[index].y, 100), center, scale)) }
            for index in corners.indices { addLine(&box, project(Point3(corners[index].x, corners[index].y, 100), center, scale), project(Point3(corners[(index + 1) % corners.count].x, corners[(index + 1) % corners.count].y, 100), center, scale)) }
            context.stroke(box, with: .color(lineColor), lineWidth: 1.4)
            drawPerson(in: &context, center: center, scale: scale)
        }
    }

    private func drawPerson(in context: inout GraphicsContext, center: CGPoint, scale: CGFloat) {
        let base = project(Point3(0, 0, 0), center, scale)
        let shoulder = project(Point3(0, 0, 37), center, scale)
        let head = project(Point3(0, 0, 72), center, scale)
        let radius = max(8, scale * 15)
        var torso = Path()
        torso.move(to: CGPoint(x: shoulder.x - scale * 19, y: shoulder.y))
        torso.addQuadCurve(to: CGPoint(x: base.x - scale * 12, y: base.y), control: CGPoint(x: base.x - scale * 23, y: base.y - scale * 18))
        torso.addLine(to: CGPoint(x: base.x + scale * 12, y: base.y))
        torso.addQuadCurve(to: CGPoint(x: shoulder.x + scale * 19, y: shoulder.y), control: CGPoint(x: base.x + scale * 23, y: base.y - scale * 18))
        torso.closeSubpath()
        context.fill(torso, with: .color(Color.cyan.opacity(0.58)))
        context.stroke(torso, with: .color(Color.cyan.opacity(0.95)), lineWidth: 1.5)
        let headPath = Path(ellipseIn: CGRect(x: head.x - radius, y: head.y - radius, width: radius * 2, height: radius * 2))
        context.fill(headPath, with: .color(Color.cyan.opacity(0.7)))
        context.stroke(headPath, with: .color(Color.cyan.opacity(0.95)), lineWidth: 1.5)
    }

    private func project(_ point: Point3, _ center: CGPoint, _ scale: CGFloat) -> CGPoint {
        let cy = cos(yaw), sy = sin(yaw)
        let x = point.x * cy - point.y * sy
        let depth = point.x * sy + point.y * cy
        let cp = cos(pitch), sp = sin(pitch)
        let vertical = point.z * cp - depth * sp
        let depthAdjusted = point.z * sp + depth * cp
        let perspective = 1 / max(0.58, 1 + depthAdjusted / 700)
        return CGPoint(x: center.x + x * scale * perspective, y: center.y - vertical * scale * perspective)
    }

    private func addLine(_ path: inout Path, _ a: CGPoint, _ b: CGPoint) {
        path.move(to: a); path.addLine(to: b)
    }

    private struct Point3 {
        let x: Double; let y: Double; let z: Double
        init(_ x: Double, _ y: Double, _ z: Double) { self.x = x; self.y = y; self.z = z }
    }
}
