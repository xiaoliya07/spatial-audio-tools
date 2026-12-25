import SwiftUI

struct BinauralScope: View {
  let active: Bool
  @State private var trace = Path()
  @State private var values = "等待双耳播放"
  @Environment(\.accessibilityReduceMotion) private var reduced
  var body: some View {
    VStack(spacing: 6) {
      Canvas { context, size in
        let radius = min(size.width, size.height) * 0.46
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        context.translateBy(x: center.x, y: center.y)
        for step in 1...4 {
          let r = radius * CGFloat(step) / 4
          context.stroke(Path(ellipseIn: CGRect(x: -r, y: -r, width: 2*r, height: 2*r)),
                         with: .color(.white.opacity(0.14)))
        }
        for i in 0..<4 {
          let a = CGFloat(i) * .pi / 4
          var axis = Path()
          axis.move(to: CGPoint(x: -radius*cos(a), y: -radius*sin(a)))
          axis.addLine(to: CGPoint(x: radius*cos(a), y: radius*sin(a)))
          context.stroke(axis, with: .color(.white.opacity(0.18)))
        }
        for side in [-1.0, 1.0] {
          context.draw(Text(side < 0 ? "L" : "R").font(.caption.bold()).foregroundColor(.mint),
                       at: CGPoint(x: side*radius*0.81, y: -radius*0.81))
        }
        let scaled = trace.applying(CGAffineTransform(scaleX: radius, y: radius))
        context.stroke(scaled, with: .color(.cyan.opacity(0.16)), lineWidth: 4)
        context.stroke(scaled, with: .color(.mint.opacity(0.85)), lineWidth: 0.85)
      }
      Text(values).font(.caption.monospacedDigit()).foregroundStyle(.white)
        .lineLimit(1).minimumScaleFactor(0.7)
    }
    .padding(10).background(Color(red: 0.035, green: 0.065, blue: 0.11), in: RoundedRectangle(cornerRadius: 12))
    .help("纵向为同相信号，横向为反相信号。图形自动缩放，峰值单位为 dBFS。直通时无双耳数据。")
    .task(id: active) {
      guard active else { return }
      var pcm = [Float](repeating: 0, count: 4096)
      var last = brScopeRead(&pcm)
      var updated = ContinuousClock.now
      while !Task.isCancelled {
        do { try await Task.sleep(for: .milliseconds(reduced ? 125 : 33)) } catch { return }
        let frame = brScopeRead(&pcm)
        if frame == 0 || frame == last {
          if updated.duration(to: .now) > .milliseconds(250), !trace.isEmpty {
            trace = Path()
            values = "等待双耳播放"
          }
          continue
        }
        last = frame
        updated = .now
        var ll = 0.0, rr = 0.0, lr = 0.0, lp = 0.0, rp = 0.0
        var path = Path()
        for i in stride(from: 0, to: 4096, by: 2) {
          let l = Double(pcm[i]), r = Double(pcm[i+1])
          guard l.isFinite && r.isFinite else { continue }
          ll += l*l
          rr += r*r
          lr += l*r
          lp = max(lp, abs(l))
          rp = max(rp, abs(r))
          let point = CGPoint(x: r-l, y: -l-r)
          if path.isEmpty { path.move(to: point) } else { path.addLine(to: point) }
        }
        let gain = 0.5 / max(0.02, lp, rp)
        trace = path.applying(CGAffineTransform(scaleX: gain, y: gain))
        let corr = ll*rr > 1e-18 ? String(format: "%+.2f", lr/sqrt(ll*rr)) : "—"
        func db(_ peak: Double) -> String {
          peak > 1e-6 ? String(format: "%.1f", 20*log10(peak)) : "−∞"
        }
        values = "L  \(db(lp))    R  \(db(rp)) dBFS     相关度  \(corr)"
      }
    }
  }
}
