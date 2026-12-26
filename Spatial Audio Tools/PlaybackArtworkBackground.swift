import AppKit
import SwiftUI

/// Extract artwork colors only when the image changes. Core Animation moves
/// retained color fields without a timer, repeated image blur or lyric redraw.
struct PlaybackArtworkBackground: View {
    let artwork: NSImage?
    var trackID: URL? = nil
    var isEmpty = false
    var playing = false
    var active = true
    var animateMonitorColors = false
    var monitorAppearance: ColorScheme? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        PlaybackArtworkColorField(artwork: artwork, trackID: trackID, isEmpty: isEmpty,
            animating: playing && active && !reduceMotion && !reduceTransparency,
            reduceMotion: reduceMotion, simplified: reduceTransparency,
            increasedContrast: contrast == .increased, monitorAppearance: monitorAppearance,
            animateMonitorColors: animateMonitorColors)
            .ignoresSafeArea()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

private struct PlaybackArtworkColorField: NSViewRepresentable {
    let artwork: NSImage?
    let trackID: URL?
    let isEmpty: Bool
    let animating: Bool
    let reduceMotion: Bool
    let simplified: Bool
    let increasedContrast: Bool
    let monitorAppearance: ColorScheme?
    let animateMonitorColors: Bool

    func makeNSView(context: Context) -> PlaybackArtworkColorFieldView { PlaybackArtworkColorFieldView() }
    func updateNSView(_ view: PlaybackArtworkColorFieldView, context: Context) {
        view.configure(artwork: artwork, trackID: trackID, isEmpty: isEmpty, animating: animating,
            reduceMotion: reduceMotion, simplified: simplified, increasedContrast: increasedContrast,
            monitorAppearance: monitorAppearance, animateMonitorColors: animateMonitorColors)
    }
    static func dismantleNSView(_ view: PlaybackArtworkColorFieldView, coordinator: ()) { view.stop() }
}

final class PlaybackArtworkColorFieldView: NSView {
    private let field = CALayer()
    private let base = CAGradientLayer()
    private let shade = CAGradientLayer()
    private let clouds = (0..<4).map { _ in CAGradientLayer() }
    private var artwork: NSImage?
    private var trackID: URL?
    private var coverFallback: Task<Void, Never>?
    private var configured = false
    private var empty = true
    private var simplified = false
    private var requestedAnimation = false
    private var reduceMotion = false
    private var paused = false
    private var monitorAppearance: ColorScheme?
    private var previousSize = CGSize.zero
    private let motionAnimationKeys = ["artworkDrift", "artworkMorph", "artworkFlow"]

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = true
        layer?.addSublayer(field)
        field.addSublayer(base)
        for cloud in clouds {
            cloud.type = .radial
            cloud.startPoint = CGPoint(x: 0.5, y: 0.5)
            // The transparent edge stays inside the layer even as its center
            // flows, so rotating a cloud never exposes a rectangular seam.
            cloud.endPoint = CGPoint(x: 0.84, y: 0.84)
            cloud.locations = [0, 0.20, 0.65, 1]
            field.addSublayer(cloud)
        }
        shade.startPoint = CGPoint(x: 0, y: 0)
        shade.endPoint = CGPoint(x: 0.95, y: 1)
        layer?.addSublayer(shade)
    }
    convenience init() { self.init(frame: .zero) }
    required init?(coder: NSCoder) { fatalError("Use init(frame:)") }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    private func applyPalette(animateMonitorColors: Bool) {
        let isEmpty = empty
        let palette = isEmpty ? PlaybackArtworkPalette.empty : PlaybackArtworkPalette(image: artwork, fullWindow: monitorAppearance == nil)
        func setColors(_ colors: [CGColor], on gradient: CAGradientLayer) {
            let previousColors = gradient.presentation()?.colors ?? gradient.colors
            gradient.removeAnimation(forKey: "artworkPalette")
            gradient.colors = colors
            if configured && window != nil && !reduceMotion && !simplified
                && (monitorAppearance == nil || animateMonitorColors), let previousColors {
                let transition = CABasicAnimation(keyPath: "colors")
                transition.fromValue = previousColors
                transition.toValue = colors
                transition.duration = 0.65
                transition.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                gradient.add(transition, forKey: "artworkPalette")
            }
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let background = monitorAppearance.map { palette.monitorBackground(for: $0) }
            ?? palette.dynamicBackgroundColor
        setColors([background.cgColor, background.cgColor], on: base)
        base.startPoint = CGPoint(x: 0.2, y: 0)
        base.endPoint = CGPoint(x: 0.8, y: 1)
        // Separate regions retain the cover's secondary color instead of
        // averaging complementary hues into a dull single color.
        let indices = [0, 1, 2, 0]
        for (cloud, index) in zip(clouds, indices) {
            let color = palette.colors[index]
            setColors([color.cgColor, color.withAlphaComponent(0.80).cgColor,
                color.withAlphaComponent(0.26).cgColor, color.withAlphaComponent(0).cgColor], on: cloud)
            cloud.isHidden = isEmpty || simplified || monitorAppearance != nil
        }
        CATransaction.commit()
    }

    func configure(artwork: NSImage?, trackID: URL? = nil, isEmpty: Bool, animating: Bool,
                   reduceMotion: Bool, simplified: Bool, increasedContrast: Bool,
                   monitorAppearance: ColorScheme? = nil, animateMonitorColors: Bool = false) {
        let changed = !configured || self.artwork !== artwork || self.trackID != trackID || empty != isEmpty
        let styleChanged = !configured || self.simplified != simplified || self.monitorAppearance != monitorAppearance
        self.monitorAppearance = monitorAppearance
        self.artwork = artwork
        self.trackID = trackID
        empty = isEmpty
        self.simplified = simplified
        self.reduceMotion = reduceMotion
        requestedAnimation = animating && !isEmpty
        if changed || styleChanged {
            // Metadata arrives after a track switch. Keep the current colors until the cover resolves.
            let awaitingCover = configured && !isEmpty && artwork == nil && !styleChanged && monitorAppearance == nil
            coverFallback?.cancel()
            if awaitingCover {
                coverFallback = Task { [weak self] in
                    try? await Task.sleep(for: .milliseconds(450))
                    guard !Task.isCancelled else { return }
                    self?.applyPalette(animateMonitorColors: false)
                }
            } else {
                applyPalette(animateMonitorColors: animateMonitorColors)
            }
        }
        if reduceMotion || (monitorAppearance != nil && !animateMonitorColors) {
            for gradient in [base] + clouds { gradient.removeAnimation(forKey: "artworkPalette") }
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let darkness: CGFloat = increasedContrast ? 0.38 : 0.08
        shade.colors = [NSColor.black.withAlphaComponent(0.01).cgColor,
                        NSColor.black.withAlphaComponent(darkness).cgColor]
        shade.isHidden = monitorAppearance != nil
        CATransaction.commit()
        configured = true
        needsLayout = true
        updateAnimation()
    }

    override func layout() {
        super.layout()
        guard bounds.width > 0, bounds.height > 0 else { return }
        let resized = previousSize != bounds.size
        previousSize = bounds.size
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        field.frame = bounds
        base.frame = field.bounds
        shade.frame = bounds
        let centers = [CGPoint(x: 0.12, y: 0.20), CGPoint(x: 0.56, y: 0.76),
                       CGPoint(x: 0.85, y: 0.73), CGPoint(x: 0.78, y: 0.10)]
        for (index, cloud) in clouds.enumerated() {
            let diameter = max(bounds.width * 1.35, bounds.height * 1.45)
            cloud.bounds = CGRect(x: 0, y: 0, width: diameter, height: diameter * 0.80)
            cloud.position = CGPoint(x: bounds.width * centers[index].x, y: bounds.height * centers[index].y)
            cloud.opacity = [0.72, 0.62, 0.56, 0.68][index]
        }
        CATransaction.commit()
        if resized {
            // Motion is additive in normalized proportions, so resizing must
            // rebuild its paths as well as the opaque base covering all edges.
            removeMotionAnimations()
        }
        updateAnimation()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { stop() } else { updateAnimation() }
    }

    private func updateAnimation() {
        if empty || simplified || reduceMotion || window == nil || monitorAppearance != nil {
            stop()
            return
        }
        guard bounds.width > 0, bounds.height > 0 else { return }
        if requestedAnimation {
            if paused {
                setMotionPaused(false)
            }
            for (index, cloud) in clouds.enumerated() where cloud.animation(forKey: "artworkDrift") == nil {
                let drift = CAKeyframeAnimation(keyPath: "position")
                // Corner colors travel inward across the content, rather than
                // orbiting outside the window where their motion is invisible.
                let phase = [Double.pi, 0, .pi * 1.5, 0][index]
                drift.values = (0...16).map { step in
                    let angle = Double(step) * .pi / 8 + phase
                    let x = (cos(angle) - cos(phase)) * 0.28
                    let y = (sin(angle) - sin(phase)) * 0.24
                        + (sin(angle * 2) - sin(phase * 2)) * 0.06
                    return NSValue(point: CGPoint(x: x * bounds.width, y: y * bounds.height))
                }
                drift.isAdditive = true
                drift.calculationMode = .cubic
                drift.duration = [24.0, 31, 37, 29][index]
                drift.repeatCount = .infinity
                drift.beginTime = cloud.convertTime(CACurrentMediaTime(), from: nil)
                cloud.add(drift, forKey: "artworkDrift")
                // Different horizontal/vertical stretches and changing radial
                // centers make the boundaries continuously deform and merge.
                let morph = CAKeyframeAnimation(keyPath: "transform")
                let direction = index.isMultiple(of: 2) ? 1.0 : -1.0
                morph.values = [(0.0, 1.0, 1.0), (0.28, 1.24, 0.87),
                                (-0.18, 0.91, 1.20), (-0.30, 1.12, 1.06), (0, 1, 1)].map {
                    let rotation = CATransform3DMakeRotation($0.0 * direction, 0, 0, 1)
                    return NSValue(caTransform3D: CATransform3DScale(rotation, $0.1, $0.2, 1))
                }
                morph.calculationMode = .cubic
                morph.duration = [19.0, 23, 29, 21][index]
                morph.repeatCount = .infinity
                morph.beginTime = cloud.convertTime(CACurrentMediaTime(), from: nil)
                cloud.add(morph, forKey: "artworkMorph")
                let centers = [CGPoint(x: 0.5, y: 0.5), CGPoint(x: 0.43, y: 0.56),
                               CGPoint(x: 0.57, y: 0.44), CGPoint(x: 0.5, y: 0.5)]
                let start = CAKeyframeAnimation(keyPath: "startPoint")
                start.values = centers.map { NSValue(point: $0) }
                start.calculationMode = .cubic
                let end = CAKeyframeAnimation(keyPath: "endPoint")
                end.values = centers.map { NSValue(point: CGPoint(x: $0.x + 0.34, y: $0.y + 0.34)) }
                end.calculationMode = .cubic
                let flow = CAAnimationGroup()
                flow.duration = [17.0, 27, 23, 31][index]
                start.duration = flow.duration; end.duration = flow.duration
                flow.animations = [start, end]
                flow.repeatCount = .infinity
                flow.beginTime = cloud.convertTime(CACurrentMediaTime(), from: nil)
                cloud.add(flow, forKey: "artworkFlow")
            }
        } else if !paused {
            setMotionPaused(true)
        }
    }

    // Pause only the ambient motion. Palette transitions retain a running
    // clock, including when a new track is selected while playback is paused.
    private func setMotionPaused(_ pause: Bool) {
        for cloud in clouds {
            let now = cloud.convertTime(CACurrentMediaTime(), from: nil)
            for key in motionAnimationKeys {
                guard let animation = cloud.animation(forKey: key)?.copy() as? CAAnimation else { continue }
                if pause {
                    animation.timeOffset += max(0, now - animation.beginTime) * Double(animation.speed)
                    animation.beginTime = 0
                    animation.speed = 0
                } else {
                    animation.beginTime = now - animation.timeOffset
                    animation.timeOffset = 0
                    animation.speed = 1
                }
                cloud.add(animation, forKey: key)
            }
        }
        paused = pause
    }

    private func removeMotionAnimations() {
        for cloud in clouds {
            for key in motionAnimationKeys { cloud.removeAnimation(forKey: key) }
        }
        paused = false
    }

    func stop() { removeMotionAnimations() }
}

struct PlaybackArtworkPalette {
    let colors: [NSColor]
    static let fallback = PlaybackArtworkPalette(colors: [NSColor(white: 0.18, alpha: 1),
        NSColor(white: 0.12, alpha: 1), NSColor(white: 0.25, alpha: 1)])
    static let empty = PlaybackArtworkPalette(colors: Array(repeating: NSColor(white: 0.35, alpha: 1), count: 3))
    private let prefersBackground: Bool
    private let dominantColor: NSColor
    private var pastelSurface: NSColor? = nil

    // Keep the original edge hue before the playback palette adjusts it for lyrics.
    func albumSurfaceColor(for appearance: ColorScheme? = nil) -> NSColor {
        let base = dominantColor.usingColorSpace(.sRGB)!
        if appearance == .light {
            if let pastel = pastelSurface?.usingColorSpace(.sRGB) {
                return NSColor(hue: pastel.hueComponent,
                               saturation: min(0.38, pastel.saturationComponent * 1.5),
                               brightness: pastel.brightnessComponent, alpha: 1)
            }
            // Mix the original hue with white before any dark playback toning.
            return base.blended(withFraction: 0.62, of: .white) ?? base
        }
        if appearance == nil, let pastelSurface { return pastelSurface }
        let saturation = base.saturationComponent
        let value = min(0.27, max(0.10, base.brightnessComponent * 0.34))
        let chroma = saturation < 0.08 ? 0 : min(0.63, saturation * 2.15)
        let peak = max(0.001, base.brightnessComponent)
        func channel(_ component: CGFloat) -> CGFloat {
            guard chroma > 0 else { return value }
            return value * (1 - chroma * (1 - component / peak) / saturation)
        }
        return NSColor(srgbRed: channel(base.redComponent), green: channel(base.greenComponent),
                       blue: channel(base.blueComponent), alpha: 1)
    }

    private init(colors: [NSColor]) {
        self.colors = colors
        prefersBackground = false
        dominantColor = colors[0]
    }

    init?(backgroundHex: String) {
        guard backgroundHex.count == 6, let rgb = UInt32(backgroundHex, radix: 16) else { return nil }
        let color = NSColor(srgbRed: CGFloat((rgb >> 16) & 255) / 255,
                            green: CGFloat((rgb >> 8) & 255) / 255,
                            blue: CGFloat(rgb & 255) / 255, alpha: 1)
        self.init(colors: Array(repeating: color, count: 3))
    }

    var dynamicBackgroundColor: NSColor {
        let primary = colors[0].usingColorSpace(.sRGB)!
        let secondary = colors[1].usingColorSpace(.sRGB)!
        let secondaryIsDarkAccent = secondary.saturationComponent >= primary.saturationComponent * 0.85
            && secondary.brightnessComponent < primary.brightnessComponent * 0.78
        return !prefersBackground && secondaryIsDarkAccent ? secondary : primary
    }

    func monitorBackground(for appearance: ColorScheme) -> NSColor {
        let base = colors[0].usingColorSpace(.sRGB)!
        let amount: CGFloat = appearance == .light ? 0.82 : 0.22
        let target: CGFloat = appearance == .light ? 1 : 0
        return NSColor(srgbRed: base.redComponent * (1 - amount) + target * amount,
                       green: base.greenComponent * (1 - amount) + target * amount,
                       blue: base.blueComponent * (1 - amount) + target * amount, alpha: 1)
    }

    init(image: NSImage?, prefersBackground: Bool = false, fullWindow: Bool = false) {
        guard let image, let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            self = Self.fallback; return
        }
        let side = 48
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        let drawn = pixels.withUnsafeMutableBytes { bytes -> Bool in
            guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let context = CGContext(data: bytes.baseAddress, width: side, height: side,
                bitsPerComponent: 8, bytesPerRow: side * 4, space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard drawn else { self = Self.fallback; return }
        // Area is the main signal: pastel regions must not lose to a small
        // saturated patch. Neutral lettering remains a separate bucket.
        struct Cluster {
            var r = 0.0, g = 0.0, b = 0.0, weight = 0.0
            var color: NSColor { NSColor(srgbRed: r / weight, green: g / weight, blue: b / weight, alpha: 1) }
        }
        var buckets = Array(repeating: Cluster(), count: 25)
        var brightEdges = Cluster()
        var edgeArea = 0.0
        var brightNeutralArea = 0.0
        var imageArea = 0.0
        for index in stride(from: 0, to: pixels.count, by: 4) {
            let alpha = Double(pixels[index + 3]) / 255
            guard alpha > 0.1 else { continue }
            let r = Double(pixels[index]) / 255 / alpha
            let g = Double(pixels[index + 1]) / 255 / alpha
            let b = Double(pixels[index + 2]) / 255 / alpha
            let color = NSColor(srgbRed: r, green: g, blue: b, alpha: 1)
            let saturation = color.saturationComponent, brightness = color.brightnessComponent
            imageArea += alpha
            if min(r, g, b) > 0.78 && brightness > 0.78 && saturation < 0.18 {
                brightNeutralArea += alpha
            }
            let bucket = saturation < 0.08 || brightness < 0.10 ? 24 : min(23, Int(color.hueComponent * 24))
            let x = index / 4 % side
            let y = index / 4 / side
            let distanceToEdge = min(x, y, side - 1 - x, side - 1 - y)
            // Bright, softly colored edges can span several hue buckets.
            if prefersBackground && distanceToEdge < side / 5 {
                edgeArea += alpha
                if min(r, g, b) > 0.64 && brightness > 0.82 && saturation < 0.34 {
                    brightEdges.r += r * alpha
                    brightEdges.g += g * alpha
                    brightEdges.b += b * alpha
                    brightEdges.weight += alpha
                }
            }
            let edgeWeight = prefersBackground && distanceToEdge < side / 5 ? 5.0 : 1.0
            // Favor colors that extend to the frame over bright central
            // subjects and white lettering. Preserve grayscale covers.
            let border = 1 - Double(distanceToEdge) / Double(side / 2)
            let spatial = fullWindow ? (1 + 2.4 * border * border) * (bucket == 24 ? 0.38 : 1) : 1
            let weight = spatial * alpha * (0.65 + 0.35 * saturation) * max(0.15, brightness) * edgeWeight
            buckets[bucket].r += r * weight; buckets[bucket].g += g * weight
            buckets[bucket].b += b * weight; buckets[bucket].weight += weight
        }
        let ranked = buckets.enumerated().filter { $0.element.weight > 0 }.sorted {
            $0.element.weight == $1.element.weight ? $0.offset < $1.offset : $0.element.weight > $1.element.weight
        }
        guard let first = ranked.first else { self = Self.fallback; return }
        var chosen = [first.element.color]
        for candidate in ranked.dropFirst() where candidate.element.weight >= first.element.weight * 0.08 {
            let color = candidate.element.color
            guard chosen.allSatisfy({ previous in
                let distance = abs(previous.hueComponent - color.hueComponent)
                return min(distance, 1 - distance) > 0.12
                    || abs(previous.saturationComponent - color.saturationComponent) > 0.65
            }) else { continue }
            chosen.append(color)
            if chosen.count == 3 { break }
        }
        while chosen.count < 3 { chosen.append(chosen[0]) }
        self.prefersBackground = prefersBackground
        dominantColor = first.element.color
        // A mostly white cover should stay white, but pale colored artwork
        // must use its actual dominant hue instead of a near-white edge tint.
        if prefersBackground && brightNeutralArea > imageArea * 0.62 {
            pastelSurface = .white
        } else if prefersBackground && brightEdges.weight > edgeArea * 0.72
                    && brightEdges.color.saturationComponent > 0.12 {
            let tint = brightEdges.color
            let saturation = min(0.28, max(0.12, tint.saturationComponent * 0.55))
            let hue = tint.hueComponent
            pastelSurface = NSColor(hue: hue, saturation: saturation, brightness: 0.97, alpha: 1)
                .usingColorSpace(.sRGB)
        }
        colors = chosen.enumerated().map { index, color in
            let saturation = min(0.60, color.saturationComponent * 0.90)
            // Bright yellows need a warm amber shade under white text;
            // reducing only their value produces an olive cast instead.
            let hue = !fullWindow && (0.10...0.20).contains(color.hueComponent) && saturation > 0.5
                ? color.hueComponent * 0.5 + 0.015 : color.hueComponent
            var brightness = min(0.88, max(0.16, color.brightnessComponent * (index == 0 ? 0.92 : 0.85)))
            func tone() -> NSColor {
                NSColor(hue: hue, saturation: saturation,
                        brightness: brightness, alpha: 1).usingColorSpace(.sRGB)!
            }
            var result = tone()
            // Preserve chroma while bounding luminance for white lyric ink.
            while Self.luminance(result) > (fullWindow ? 0.15 : 0.19) && brightness > 0.1 {
                brightness *= 0.97; result = tone()
            }
            return result
        }
    }

    static func luminance(_ color: NSColor) -> Double {
        let rgb = color.usingColorSpace(.sRGB)!
        func linear(_ value: Double) -> Double { value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4) }
        return 0.2126 * linear(rgb.redComponent) + 0.7152 * linear(rgb.greenComponent) + 0.0722 * linear(rgb.blueComponent)
    }
}
