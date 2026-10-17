import AppKit
import QuartzCore

/// A playback-clock-driven wait indicator; pause and seek need no CA animations.
final class PlaybackLyricsIntroIndicator: CALayer {
    private var dots: [CALayer] = []
    private var dotSize: CGFloat = 8

    override init() {
        super.init()
        name = "lyricsIntro"
        anchorPoint = .zero
        isHidden = true
        for _ in 0..<3 {
            let dot = CALayer()
            addSublayer(dot)
            dots.append(dot)
        }
    }

    override init(layer: Any) {
        super.init(layer: layer)
        dotSize = (layer as? PlaybackLyricsIntroIndicator)?.dotSize ?? 8
        dots = sublayers ?? []
    }

    required init?(coder: NSCoder) { fatalError("Use init()") }

    func configure(fontSize: CGFloat, color: NSColor) {
        dotSize = fontSize * 0.32
        bounds = CGRect(x: 0, y: 0, width: dotSize * 5.6, height: fontSize * 1.3)
        for dot in dots {
            dot.bounds = CGRect(x: 0, y: 0, width: dotSize, height: dotSize)
            dot.cornerRadius = dotSize / 2
            dot.backgroundColor = color.cgColor
        }
    }

    func update(time: TimeInterval, start: TimeInterval, end: TimeInterval,
                reduceMotion: Bool, increasedContrast: Bool) {
        let fade = min(1, max(0, (end - time) / 0.5))
        opacity = Float(fade * fade * (3 - 2 * fade))
        for (index, dot) in dots.enumerated() {
            let phase = (max(0, time - start) / 1.4 - Double(index) * 0.18) * 2 * Double.pi
            let pulse = reduceMotion ? 0 : pow(max(0, sin(phase)), 2)
            dot.opacity = Float((increasedContrast ? 0.65 : 0.35) + (increasedContrast ? 0.35 : 0.65) * pulse)
            dot.position = CGPoint(x: dotSize / 2 + CGFloat(index) * dotSize * 2.3,
                                   y: bounds.height * 0.52 - CGFloat(pulse) * dotSize * 0.22)
            let scale = 1 + CGFloat(pulse) * 0.18
            dot.setAffineTransform(CGAffineTransform(scaleX: scale, y: scale))
        }
    }
}
