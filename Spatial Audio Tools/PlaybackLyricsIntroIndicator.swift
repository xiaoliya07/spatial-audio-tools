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
        dotSize = fontSize * 0.38
        bounds = CGRect(x: 0, y: 0, width: dotSize * 4.5 * 1.35, height: fontSize * 1.3)
        for dot in dots {
            dot.bounds = CGRect(x: 0, y: 0, width: dotSize, height: dotSize)
            dot.cornerRadius = dotSize / 2
            dot.backgroundColor = color.cgColor
        }
    }

    func update(time: TimeInterval, start: TimeInterval, end: TimeInterval,
                handoff: TimeInterval? = nil, reduceMotion: Bool, increasedContrast: Bool) {
        let exit = max(start, min(end, handoff ?? end))
        let available = max(0.001, exit - start)
        let collapseDuration = min(0.24, available * 0.22)
        let swellDuration = min(1.05, available * 0.28)
        let peakTime = exit - collapseDuration
        let swellStart = peakTime - swellDuration
        let countdownDuration = max(0.001, swellStart - start)
        func smooth(_ value: Double) -> CGFloat {
            let t = CGFloat(min(1, max(0, value)))
            return t * t * t * (10 + t * (-15 + 6 * t))
        }
        // Brightness advances independently from breathing. Each light takes
        // a portion of the intro to brighten, then stays on through dismissal.
        for (index, dot) in dots.enumerated() {
            let onset = start + countdownDuration * (index == 1 ? 0.47 : 0.72)
            let lit = index == 0 ? CGFloat(1)
                : smooth((time - onset) / (countdownDuration * (index == 1 ? 0.25 : 0.28)))
            let resting: CGFloat = increasedContrast ? 0.65 : 0.18
            dot.opacity = Float(resting + (1 - resting) * lit)
        }
        // Long intros breathe again about every five seconds; short intros
        // keep one unhurried contraction. Whole cycles end at the small size
        // so the final swell always joins without a jump in size or velocity.
        let cycleDuration = 4.8
        let cycles = max(1, Int((countdownDuration + 0.8) / cycleDuration))
        let initialDuration = countdownDuration - Double(cycles - 1) * cycleDuration
        let elapsed = max(0, time - start)
        let contractionDuration = min(2.6, initialDuration)
        let contractionStart = cycles == 1 ? initialDuration - contractionDuration : 0
        var expansion = 1 - smooth((elapsed - contractionStart) / contractionDuration)
        if elapsed >= initialDuration && cycles > 1 && time < swellStart {
            let phase = (elapsed - initialDuration).truncatingRemainder(dividingBy: cycleDuration)
            expansion = phase < 2.2 ? smooth(phase / 2.2)
                : 1 - smooth((phase - 2.4) / 2.4)
        }
        var size = 1 + 0.35 * expansion
        if time >= swellStart {
            size = 1 + 0.35 * smooth((time - swellStart) / swellDuration)
        }
        let collapse = time >= exit ? 1 : min(1, max(0, (time - peakTime) / collapseDuration))
        // Return only to the resting circle size; opacity completes dismissal.
        if time >= peakTime { size = 1 + 0.35 * (1 - smooth(collapse)) }
        let entrance = smooth((time - start) / min(0.40, available * 0.18))
        let lift = reduceMotion ? 0 : dotSize * (0.7 * (1 - entrance) - 0.45 * smooth(collapse))
        if reduceMotion { size = 1 }
        opacity = time < start || time >= exit ? 0 : Float(entrance * (1 - smooth(collapse)))
        for (index, dot) in dots.enumerated() {
            // Contract the complete group around its center, not only each
            // circle, so the finish reads as one quick shrink and dismissal.
            dot.position = CGPoint(x: bounds.midX + CGFloat(index - 1) * dotSize * 1.75 * size,
                                   y: bounds.height * 0.52 + lift)
            dot.setAffineTransform(CGAffineTransform(scaleX: size, y: size))
        }
    }
}
