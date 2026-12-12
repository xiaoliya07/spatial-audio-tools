import SwiftUI

/// Top-down ADM position: X increases to the right; positive Y faces forward.
struct ADMObjectXYView: View {
    let object: ADMObjectPosition
    let color: Color
    var showsPosition = true

    static func point(x: Double, y: Double, in size: CGSize) -> CGPoint {
        let inset: CGFloat = 3
        let x = x.isFinite ? min(1, max(-1, x)) : 0
        let y = y.isFinite ? min(1, max(-1, y)) : 0
        return CGPoint(x: inset + CGFloat((x + 1) / 2) * max(0, size.width - inset * 2),
                       y: inset + CGFloat((1 - y) / 2) * max(0, size.height - inset * 2))
    }

    var body: some View {
        Canvas { context, size in
            var axes = Path()
            axes.move(to: CGPoint(x: size.width / 2, y: 1))
            axes.addLine(to: CGPoint(x: size.width / 2, y: size.height - 1))
            axes.move(to: CGPoint(x: 1, y: size.height / 2))
            axes.addLine(to: CGPoint(x: size.width - 1, y: size.height / 2))
            context.stroke(axes, with: .color(.secondary.opacity(0.22)), lineWidth: 0.5)
            // Coordinate projection remains live independently of audio level.
            guard showsPosition else { return }
            let p = Self.point(x: object.x, y: object.y, in: size)
            context.fill(Path(ellipseIn: CGRect(x: p.x - 2.5, y: p.y - 2.5, width: 5, height: 5)),
                         with: .color(color))
        }
        .frame(width: 24, height: 24)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 2))
        .overlay(RoundedRectangle(cornerRadius: 2).strokeBorder(Color.secondary.opacity(0.35), lineWidth: 0.75))
        .accessibilityHidden(!showsPosition)
        .accessibilityLabel("Object \(object.ordinal) 平面位置，X \(Int(object.x * 100))，Y \(Int(object.y * 100))")
        .help(showsPosition ? "X \(Int(object.x * 100)) · Y \(Int(object.y * 100))" : "此 PCM 槽位尚未与 OAMD 对象配对")
    }
}
