import AppKit
import CoreImage
import CoreText
import QuartzCore
import SwiftUI

private enum LyricsMotion {
    static let rise: CGFloat = 1.5
    static let subtitleGap: CGFloat = 5
    static let subtitleReturn: Double = 0.13
    static let subtitleEntrance: Double = 0.24
}

enum PlaybackLyricsTypography {
    static func fontSize(for width: CGFloat) -> CGFloat { min(31, max(24, width * 0.092)) }
    static func font(for width: CGFloat, scale: CGFloat = 1) -> NSFont {
        let size = fontSize(for: width) * scale
        let base = NSFont.systemFont(ofSize: size, weight: .bold)
        // systemFont(weight:) rounds intermediate weights to named faces.
        // Set the variable font's wght axis directly: Bold 700, Heavy 860.
        let descriptor = base.fontDescriptor.addingAttributes([
            .variation: [NSNumber(value: 2_003_265_652): NSNumber(value: 780)]
        ])
        return NSFont(descriptor: descriptor, size: size) ?? base
    }
}

/// Measure unanimated text once. Neither word lift nor glow participates in layout.
struct LyricsTextLayout {
    struct Line: Equatable {
        let range: NSRange
        let baseline: CGFloat
    }
    let lines: [Line]
    let height: CGFloat

    init(text: NSAttributedString, width: CGFloat) {
        let typesetter = CTTypesetterCreateWithAttributedString(text)
        var lines: [Line] = []
        var location = 0
        var bottom: CGFloat = 4
        while location < text.length {
            let count = max(1, CTTypesetterSuggestLineBreak(typesetter, location, Double(max(1, width))))
            let range = NSRange(location: location, length: min(count, text.length - location))
            let line = CTTypesetterCreateLine(typesetter, CFRange(location: range.location, length: range.length))
            var ascent: CGFloat = 0, descent: CGFloat = 0, leading: CGFloat = 0
            CTLineGetTypographicBounds(line, &ascent, &descent, &leading)
            let baseline = bottom + ascent
            let paragraph = text.attribute(.paragraphStyle, at: range.location, effectiveRange: nil) as? NSParagraphStyle
            let isParagraphStart = range.location == 0
                || (text.string as NSString).character(at: range.location - 1) == 10
            let extraGap = isParagraphStart ? paragraph?.paragraphSpacingBefore ?? 0 : 0
            lines.append(Line(range: range, baseline: baseline + extraGap))
            bottom = baseline + extraGap + descent + max(3, leading)
            location = NSMaxRange(range)
        }
        self.lines = lines
        height = ceil(bottom + 4)
    }
}

private extension NSAttributedString.Key {
    static let lyricsSweep = Self("SpatialLyricsSweep")
    static let lyricsSweepRange = Self("SpatialLyricsSweepRange")
    static let lyricsBright = Self("SpatialLyricsBright")
}

final class LyricsTextLayer: CATextLayer {
    var lyricLayout: LyricsTextLayout?
    private static let riseKey = NSAttributedString.Key("SpatialLyricsRise")

    override init() { super.init() }
    override init(layer: Any) {
        super.init(layer: layer)
        lyricLayout = (layer as? LyricsTextLayer)?.lyricLayout
    }
    required init?(coder: NSCoder) { super.init(coder: coder) }

    override func draw(in context: CGContext) {
        guard let text = string as? NSAttributedString, let lyricLayout else { return }
        context.saveGState()
        // CATextLayer's drawing context is flipped. Restore Core Text's usual
        // upward glyph coordinates while keeping the cached baselines top-down.
        context.translateBy(x: 0, y: bounds.height)
        context.scaleBy(x: 1, y: -1)
        context.textMatrix = .identity
        // Slow, sub-point lifts must not snap to a device-pixel grid.
        context.setAllowsFontSubpixelPositioning(true)
        context.setShouldSubpixelPositionFonts(true)
        context.setAllowsFontSubpixelQuantization(false)
        context.setShouldSubpixelQuantizeFonts(false)
        for fragment in lyricLayout.lines where NSMaxRange(fragment.range) <= text.length {
            let value = NSMutableAttributedString(attributedString: text.attributedSubstring(from: fragment.range))
            let full = NSRange(location: 0, length: value.length)
            value.enumerateAttribute(.baselineOffset, in: full) { offset, range, _ in
                if let offset { value.addAttribute(Self.riseKey, value: offset, range: range) }
            }
            value.removeAttribute(.baselineOffset, range: full)
            let line = CTLineCreateWithAttributedString(value)
            let brightText = NSMutableAttributedString(attributedString: value)
            value.enumerateAttribute(.lyricsBright, in: full) { color, range, _ in
                if let color { brightText.addAttribute(.foregroundColor, value: color, range: range) }
            }
            let brightLine = CTLineCreateWithAttributedString(brightText)
            let brightRuns = CTLineGetGlyphRuns(brightLine) as! [CTRun]
            for run in CTLineGetGlyphRuns(line) as! [CTRun] {
                let attributes = CTRunGetAttributes(run) as NSDictionary
                let rise = (attributes[Self.riseKey] as? NSNumber)?.doubleValue ?? 0
                context.saveGState()
                if let shadow = attributes[NSAttributedString.Key.shadow] as? NSShadow {
                    context.setShadow(offset: shadow.shadowOffset, blur: shadow.shadowBlurRadius,
                        color: shadow.shadowColor?.cgColor)
                }
                context.textPosition = CGPoint(x: 0, y: bounds.height - fragment.baseline + rise)
                CTRunDraw(run, context, CFRange(location: 0, length: 0))
                if let sweep = attributes[NSAttributedString.Key.lyricsSweep] as? NSNumber,
                   let wordRange = attributes[NSAttributedString.Key.lyricsSweepRange] as? NSValue,
                   attributes[NSAttributedString.Key.lyricsBright] is NSColor {
                    let word = wordRange.rangeValue
                    let visible = NSIntersectionRange(word, fragment.range)
                    let localStart = visible.location - fragment.range.location
                    let localEnd = NSMaxRange(visible) - fragment.range.location
                    let left = CTLineGetOffsetForStringIndex(line, localStart, nil)
                    let right = CTLineGetOffsetForStringIndex(line, localEnd, nil)
                    let localProgress = (sweep.doubleValue * Double(word.length)
                        - Double(visible.location - word.location)) / Double(max(1, visible.length))
                    let feather: CGFloat = 6
                    let edge = left - feather + CGFloat(localProgress) * (right - left + 2 * feather)
                    // Draw the bright glyphs through a moving, feathered mask.
                    // The edge can cross the middle of a glyph at any frame.
                    context.setShadow(offset: .zero, blur: 0, color: nil)
                    context.beginTransparencyLayer(auxiliaryInfo: nil)
                    context.textPosition = CGPoint(x: 0, y: bounds.height - fragment.baseline + rise)
                    let runRange = CTRunGetStringRange(run)
                    for brightRun in brightRuns {
                        let candidate = CTRunGetStringRange(brightRun)
                        if candidate.location == runRange.location && candidate.length == runRange.length {
                            CTRunDraw(brightRun, context, CFRange(location: 0, length: 0))
                        }
                    }
                    context.setBlendMode(.destinationIn)
                    let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceGray(),
                        colors: [CGColor(gray: 1, alpha: 1), CGColor(gray: 1, alpha: 0)] as CFArray,
                        locations: [0, 1])!
                    context.drawLinearGradient(gradient,
                        start: CGPoint(x: edge - feather, y: 0), end: CGPoint(x: edge + feather, y: 0),
                        options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
                    context.endTransparencyLayer()
                }
                context.restoreGState()
            }
        }
        context.restoreGState()
    }
}

/// SwiftUI supplies discrete cue changes; native events and cached text layers
/// handle scrolling at the display's refresh rate without republishing the audio clock.
struct PlaybackLyricsSurface: NSViewRepresentable {
    let document: PlaybackLyricsDocument
    let activeCue: Int?
    let scrollCue: Int?
    let canSeek: Bool
    let isPresented: Bool
    var isPlaying = false
    let reduceMotion: Bool
    let increasedContrast: Bool
    var playbackTime: () -> TimeInterval = { 0 }
    let seek: (Double) -> Void

    func makeNSView(context: Context) -> PlaybackLyricsCanvas { PlaybackLyricsCanvas() }

    func updateNSView(_ view: PlaybackLyricsCanvas, context: Context) {
        let appearance = context.environment.colorScheme == .dark ? NSAppearance.Name.darkAqua : .aqua
        if view.appearance?.name != appearance { view.appearance = NSAppearance(named: appearance) }
        view.configure(document: document, activeCue: activeCue, scrollCue: scrollCue,
            canSeek: canSeek, isPresented: isPresented, reduceMotion: reduceMotion,
            increasedContrast: increasedContrast, seek: seek, playbackTime: playbackTime,
            isPlaying: isPlaying)
    }

    static func dismantleNSView(_ view: PlaybackLyricsCanvas, coordinator: ()) { view.suspend() }
}

@MainActor private final class LyricsFrameTarget: NSObject {
    weak var canvas: PlaybackLyricsCanvas?
    init(_ canvas: PlaybackLyricsCanvas) { self.canvas = canvas }
    @objc func tick(_ link: CADisplayLink) {
        guard let canvas else { link.invalidate(); return }
        canvas.displayFrame(at: link.targetTimestamp)
    }
}

// AppKit may query accessibility off the main thread. Sendable callbacks keep
// the view access on the main actor without sending an accessibility object.
private final class LyricsAccessibleCue: NSAccessibilityElement {
    private let press: @MainActor @Sendable () -> Bool
    private let frame: @MainActor @Sendable () -> NSRect
    @MainActor
    init(canvas: PlaybackLyricsCanvas, index: Int, text: String) {
        press = { [weak canvas] in canvas?.activateCue(index) ?? false }
        frame = { [weak canvas] in canvas?.screenFrame(for: index) ?? .zero }
        super.init()
        setAccessibilityParent(canvas)
        setAccessibilityRole(.button)
        setAccessibilityLabel(text.isEmpty ? "间奏" : text)
        setAccessibilityHelp("从这句歌词开始播放")
    }
    override nonisolated func accessibilityPerformPress() -> Bool {
        let action = press
        if Thread.isMainThread { return MainActor.assumeIsolated { action() } }
        return DispatchQueue.main.sync { action() }
    }
    override nonisolated func accessibilityFrame() -> NSRect {
        let getFrame = frame
        if Thread.isMainThread { return MainActor.assumeIsolated { getFrame() } }
        return DispatchQueue.main.sync { getFrame() }
    }
}

final class PlaybackLyricsCanvas: NSView {
    private final class Row {
        let layer = CALayer()
        let text = LyricsTextLayer()
        let softText = LyricsTextLayer()
        var top: CGFloat = 0
        var height: CGFloat = 0
        var y: CGFloat = 0
        var fromY: CGFloat = 0
        var targetY: CGFloat = 0
        var start: TimeInterval = 0
        var duration: TimeInterval = 0
        var departing = false
        var opacity: CGFloat = 0.4
        var fromOpacity: CGFloat = 0.4
        var targetOpacity: CGFloat?
        var opacityStart: TimeInterval = 0
        var opacityDuration: TimeInterval = 0
        var karaokeActive = false
        var hoverActive = false

        init() {
            layer.isHidden = true
            for textLayer in [text, softText] {
                textLayer.isWrapped = true
                textLayer.alignmentMode = .left
                textLayer.truncationMode = .none
                textLayer.shouldRasterize = true
                layer.addSublayer(textLayer)
            }
            // The filter is cached with the glyph layer. Movement only blends
            // sharp/soft textures; it never re-blurs or re-lays out each frame.
            if let blur = CIFilter(name: "CIGaussianBlur", parameters: [kCIInputRadiusKey: 1.1]) {
                softText.filters = [blur]
            }
        }
    }

    private var document = PlaybackLyricsDocument("")
    private var rows: [Row] = []
    private var accessibleRows: [LyricsAccessibleCue] = []
    private var activeCue: Int?
    private var scrollCue: Int?
    private var positionedAnchor = 0
    private var canSeek = false
    private var isPresented = false
    private var isPlaying = false
    private var reduceMotion = false
    private var increasedContrast = false
    private var seek: (Double) -> Void = { _ in }
    private var playbackTime: () -> TimeInterval = { 0 }
    private var layoutSize = CGSize.zero
    private var topInset: CGFloat = 0
    private var snapAppearance = true
    private var scale: CGFloat = 0
    private let edgeMask = CAGradientLayer()
    private var frameLink: CADisplayLink?
    private lazy var frameTarget = LyricsFrameTarget(self)
    private var lastTimestamp: TimeInterval = 0
    private(set) var browsing = false
    private(set) var manualOffset: CGFloat = 0
    private var displayedManualOffset: CGFloat = 0
    private var resumeTask: Task<Void, Never>?
    private var mouseDownPoint: NSPoint?
    private var mouseDownOffset: CGFloat = 0
    private var pressedCue: Int?
    private var dragged = false
    private var pointerLocation: NSPoint?
    private var pointerTracking: NSTrackingArea?

    override var isFlipped: Bool { true }
    private var readingAnchor: CGFloat { topInset + (bounds.height - topInset) * 0.045 }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
        edgeMask.colors = [NSColor.clear.cgColor, NSColor.black.cgColor,
                           NSColor.black.cgColor, NSColor.clear.cgColor]
        edgeMask.locations = [0, 0.02, 0.87, 1]
        edgeMask.startPoint = CGPoint(x: 0.5, y: 0)
        edgeMask.endPoint = CGPoint(x: 0.5, y: 1)
        layer?.mask = edgeMask
        setAccessibilityElement(false)
    }
    convenience init() { self.init(frame: .zero) }
    required init?(coder: NSCoder) { fatalError("Use init(frame:)") }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let pointerTracking { removeTrackingArea(pointerTracking) }
        let tracking = NSTrackingArea(rect: .zero,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self, userInfo: nil)
        addTrackingArea(tracking)
        pointerTracking = tracking
    }

    override func mouseMoved(with event: NSEvent) {
        pointerLocation = convert(event.locationInWindow, from: nil)
        startDisplayLink()
    }

    override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }

    override func mouseExited(with event: NSEvent) {
        pointerLocation = nil
        startDisplayLink()
    }

    func configure(document: PlaybackLyricsDocument, activeCue: Int?, scrollCue: Int?,
                   canSeek: Bool, isPresented: Bool, reduceMotion: Bool,
                   increasedContrast: Bool, seek: @escaping (Double) -> Void,
                   playbackTime: @escaping () -> TimeInterval = { 0 },
                   isPlaying: Bool = false) {
        let changedDocument = self.document != document
        let changedScroll = self.scrollCue != scrollCue
        let changedCue = self.activeCue != activeCue || changedScroll
        let changedContrast = self.increasedContrast != increasedContrast
        let changedMotion = self.reduceMotion != reduceMotion
        let changedPlaying = self.isPlaying != isPlaying
        let becamePresented = !self.isPresented && isPresented
        self.activeCue = activeCue
        self.scrollCue = scrollCue
        self.canSeek = canSeek
        self.reduceMotion = reduceMotion
        self.increasedContrast = increasedContrast
        self.seek = seek
        self.playbackTime = playbackTime
        self.isPlaying = isPlaying
        self.isPresented = isPresented
        if changedDocument || becamePresented { snapAppearance = true }
        if changedDocument {
            suspend()
            self.document = document
            rows.forEach { $0.layer.removeFromSuperlayer() }
            rows = document.cues.map { _ in Row() }
            rows.forEach { layer?.addSublayer($0.layer) }
            accessibleRows = document.cues.map { LyricsAccessibleCue(canvas: self, index: $0.id, text: $0.text) }
            setAccessibilityChildren(accessibleRows)
            manualOffset = 0
            displayedManualOffset = 0
            browsing = false
            layoutSize = .zero
            needsLayout = true
        }
        for (index, row) in accessibleRows.enumerated() {
            row.setAccessibilityEnabled(canSeek)
            row.setAccessibilityValue(index == activeCue ? "当前歌词" : "")
        }
        if !isPresented { suspend() }
        else if changedCue || changedContrast || changedDocument || becamePresented || changedMotion || changedPlaying {
            if becamePresented { browsing = false; manualOffset = 0; displayedManualOffset = 0 }
            if !browsing && (changedScroll || changedDocument || becamePresented || changedMotion) {
                positionRows(animated: !changedDocument && !becamePresented)
            }
            // Publish a complete layer tree before SwiftUI reveals the page.
            // A display-link tick can arrive after the inspector crossfade starts.
            layoutSubtreeIfNeeded()
            displayFrame(at: CACurrentMediaTime())
            startDisplayLink()
        }
    }

    override func layout() {
        super.layout()
        let nextScale = window?.backingScaleFactor ?? 2
        let nextTopInset = safeAreaInsets.top
        guard bounds.size != layoutSize || scale != nextScale || topInset != nextTopInset else { return }
        let needsTextLayout = bounds.width != layoutSize.width || scale != nextScale
        layoutSize = bounds.size
        scale = nextScale
        topInset = nextTopInset
        guard bounds.width > 48, bounds.height > 0 else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        edgeMask.frame = bounds
        // Only soften the physical window edge; keep the rest of the previous
        // lyric fully uncovered, including the former titlebar boundary.
        edgeMask.locations = [0, NSNumber(value: Double(min(12 / bounds.height, 0.025))), 0.87, 1]
        if needsTextLayout {
            effectiveAppearance.performAsCurrentDrawingAppearance {
                var top: CGFloat = 0
                for (index, row) in rows.enumerated() {
                    let text = cueText(document.cues[index], at: nil)
                    let textLayout = LyricsTextLayout(text: text, width: bounds.width - 48)
                    let rendered = cueText(document.cues[index], at: document.cues[index].words.isEmpty ? nil : playbackTime(),
                                           layout: textLayout)
                    row.top = top
                    row.height = textLayout.height
                    row.layer.bounds = CGRect(x: 0, y: 0, width: bounds.width - 48, height: row.height)
                    row.layer.anchorPoint = .zero
                    for textLayer in [row.text, row.softText] {
                        textLayer.frame = row.layer.bounds
                        textLayer.contentsScale = scale
                        textLayer.rasterizationScale = scale
                        textLayer.lyricLayout = textLayout
                        textLayer.string = rendered
                    }
                    top += row.height + 26
                }
            }
        }
        CATransaction.commit()
        positionRows(animated: false)
        manualOffset = clampedOffset(manualOffset)
        displayedManualOffset = manualOffset
        displayFrame(at: CACurrentMediaTime())
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { suspend() }
        else { needsLayout = true; startDisplayLink() }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        layoutSize = .zero
        needsLayout = true
    }

    private func positionRows(animated: Bool) {
        guard !rows.isEmpty, layoutSize.width > 48 else { return }
        if !browsing { positionedAnchor = min(max(0, scrollCue ?? 0), rows.count - 1) }
        let anchorTop = rows[positionedAnchor].top
        let now = CACurrentMediaTime()
        for (index, row) in rows.enumerated() {
            row.fromY = row.y
            // Preserve the reading position below the titlebar while allowing
            // earlier rows to draw all the way to the window's actual edge.
            row.targetY = readingAnchor + row.top - anchorTop
            let departing = index < positionedAnchor
            row.departing = departing
            let delay = departing ? 0 : min(0.025 + Double(index - positionedAnchor) * 0.022, 0.135)
            let animates = animated && !reduceMotion
            // Fade the old cue first, then lift the rows. With the 0.60 s
            // pre-roll, the incoming cue settles just before its timestamp.
            row.start = now + (animates ? 0.18 + delay : 0)
            row.duration = animates ? 0.38 : 0
            if row.duration == 0 { row.y = row.targetY }
        }
        startDisplayLink()
    }

    private func startDisplayLink() {
        guard isPresented, window != nil, !visibleRect.isEmpty, frameLink == nil else { return }
        lastTimestamp = 0
        let link = displayLink(target: frameTarget, selector: #selector(LyricsFrameTarget.tick(_:)))
        let refreshRate = Float(max(1, window?.screen?.maximumFramesPerSecond ?? 60))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: min(60, refreshRate),
                                                        maximum: refreshRate,
                                                        preferred: refreshRate)
        link.add(to: .main, forMode: .common)
        frameLink = link
    }

    func suspend() {
        frameLink?.invalidate()
        frameLink = nil
        lastTimestamp = 0
        resumeTask?.cancel()
        resumeTask = nil
    }

    func displayFrame(at timestamp: TimeInterval) {
        guard window != nil, layoutSize == bounds.size, layoutSize.width > 48,
              layoutSize.height > 0 else { suspend(); return }
        let dt = min(0.1, max(0.001, lastTimestamp == 0 ? 1 / 60 : timestamp - lastTimestamp))
        lastTimestamp = timestamp
        let manualBlend = reduceMotion ? 1 : 1 - exp(-dt / 0.025)
        let lyricTime = playbackTime()
        displayedManualOffset += (manualOffset - displayedManualOffset) * manualBlend
        var moving = abs(manualOffset - displayedManualOffset) > 0.1
            || (isPlaying && activeCue.map { !document.cues[$0].words.isEmpty } == true)
        if !moving { displayedManualOffset = manualOffset }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (index, row) in rows.enumerated() {
            let progress = row.duration == 0 ? 1 : min(1, max(0, (timestamp - row.start) / row.duration))
            // A critically damped response gives incoming lines a brief
            // acceleration and a soft tail without bouncing past the anchor.
            let eased: Double
            if row.departing {
                eased = 1 - pow(1 - progress, 3)
            } else {
                let decay = 8.0
                let phase = decay * progress
                eased = (1 - (1 + phase) * exp(-phase)) / (1 - (1 + decay) * exp(-decay))
            }
            row.y = row.fromY + (row.targetY - row.fromY) * eased
            if progress < 1 && row.fromY != row.targetY { moving = true }
            let entering = row.duration == 0 || timestamp >= row.start + row.duration * 0.10
            let hovered = pointerLocation.map {
                bounds.contains($0) && CGRect(x: 24, y: row.y + displayedManualOffset,
                    width: bounds.width - 48, height: row.height).contains($0)
            } ?? false
            let highlighted = (index == (scrollCue ?? activeCue) && entering) || hovered
            let cue = document.cues[index]
            let finishing = row.karaokeActive && lyricTime >= cue.time
                && lyricTime < (cue.words.map(\.end).max() ?? cue.time) + 0.44
            if (!cue.words.isEmpty && (index == activeCue || index == scrollCue || finishing))
                || hovered || row.hoverActive {
                let karaoke = cueText(cue, at: lyricTime, layout: row.text.lyricLayout)
                if hovered {
                    let preview = NSMutableAttributedString(attributedString: karaoke)
                    let full = NSRange(location: 0, length: preview.length)
                    preview.enumerateAttribute(.foregroundColor, in: full) { value, range, _ in
                        if let color = value as? NSColor, color.alphaComponent > 0 {
                            preview.addAttribute(.foregroundColor, value: color.withAlphaComponent(1), range: range)
                        }
                    }
                    preview.removeAttribute(.lyricsSweep, range: full)
                    row.text.string = preview
                    row.softText.string = preview
                } else {
                    row.text.string = karaoke
                    row.softText.string = karaoke
                }
                row.karaokeActive = true
                if finishing && isPlaying { moving = true }
            } else if row.karaokeActive {
                let normal = cueText(cue, at: lyricTime, revealSubtitle: false, layout: row.text.lyricLayout)
                row.text.string = normal
                row.softText.string = normal
                row.karaokeActive = false
            }
            row.hoverActive = hovered
            let desiredOpacity: CGFloat = highlighted ? 1
                : increasedContrast ? 0.65 : max(0.2, 0.46 - CGFloat(max(1, abs(index - (activeCue ?? 0)))) * 0.06)
            if snapAppearance || reduceMotion {
                row.opacity = desiredOpacity
                row.targetOpacity = desiredOpacity
                row.opacityDuration = 0
            } else {
                if row.targetOpacity != desiredOpacity {
                    row.fromOpacity = row.opacity
                    row.targetOpacity = desiredOpacity
                    row.opacityStart = timestamp
                    row.opacityDuration = desiredOpacity > row.opacity ? 0.24 : 0.34
                }
                let fade = row.opacityDuration == 0 ? 1
                    : min(1, max(0, (timestamp - row.opacityStart) / row.opacityDuration))
                let blend = fade * fade * (3 - 2 * fade)
                row.opacity = row.fromOpacity + (desiredOpacity - row.fromOpacity) * blend
                if fade < 1 { moving = true }
            }
            let y = row.y + displayedManualOffset
            row.layer.position = CGPoint(x: 24, y: y)
            row.layer.opacity = Float(row.opacity)
            row.layer.isHidden = y + row.height < -4 || y > bounds.height + 4
            let upperSoftness = min(1, max(0, (readingAnchor - y - row.height) / max(1, readingAnchor)))
            let lowerSoftness = min(1, max(0, (y - bounds.height * 0.40) / max(1, bounds.height * 0.50)))
            let softness = browsing || hovered || increasedContrast ? 0 : max(upperSoftness, lowerSoftness)
            row.text.opacity = Float(1 - softness)
            row.softText.opacity = Float(softness)
        }
        snapAppearance = false
        CATransaction.commit()
        if !isPresented || !moving { frameLink?.invalidate(); frameLink = nil; lastTimestamp = 0 }
    }

    private func cueText(_ cue: PlaybackLyricsDocument.Cue,
                         at time: TimeInterval?, revealSubtitle: Bool? = nil,
                         layout: LyricsTextLayout? = nil) -> NSAttributedString {
        let fontSize = PlaybackLyricsTypography.fontSize(for: bounds.width)
        let font = PlaybackLyricsTypography.font(for: bounds.width)
        let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let gray: CGFloat = dark ? 0.95 : 0.16
        let bright = NSColor(srgbRed: gray, green: gray, blue: gray, alpha: 1)
        let dim = bright.withAlphaComponent(0.48)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 3
        paragraph.lineBreakMode = .byWordWrapping
        let mainText = cue.text.isEmpty && cue.subtitle.isEmpty ? "•••" : cue.text
        let result = NSMutableAttributedString(string: mainText, attributes: [
            .font: font,
            .foregroundColor: cue.words.isEmpty ? bright : dim,
            .paragraphStyle: paragraph
        ])
        let showSubtitle = !cue.subtitle.isEmpty
            && (revealSubtitle ?? (time.map { $0 >= cue.time } == true))
        let subtitleWords = cue.words.filter(\.isSublyric)
        let subtitleEnd = subtitleWords.map(\.end).max()
        let mainReturnStart = subtitleEnd.map { max($0 + LyricsMotion.subtitleReturn, cue.words.map(\.end).max() ?? $0) }
        let subtitleRange = NSRange(location: mainText.utf16.count + 1, length: cue.subtitle.utf16.count)
        if !cue.subtitle.isEmpty {
            let subtitleParagraph = paragraph.mutableCopy() as! NSMutableParagraphStyle
            subtitleParagraph.paragraphSpacingBefore = LyricsMotion.subtitleGap
            result.append(NSAttributedString(string: "\n" + cue.subtitle, attributes: [
                .font: PlaybackLyricsTypography.font(for: bounds.width, scale: 0.58),
                .foregroundColor: showSubtitle ? bright.withAlphaComponent(0.38) : NSColor.clear,
                .paragraphStyle: subtitleParagraph
            ]))
        }
        guard let time else { return result }
        func eased(_ value: Double) -> CGFloat {
            let t = CGFloat(min(1, max(0, value)))
            return t * t * (3 - 2 * t)
        }
        let mainEnd = cue.words.filter { !$0.isSublyric }.map(\.end).max() ?? cue.time
        let returnStart = max(mainEnd, mainReturnStart ?? mainEnd)
        let returnAmount = 1 - eased((time - returnStart) / 0.22)

        // Both main and parenthetical lyrics use the same shaping, brush and
        // per-character motion. Only their size, brightness and return differ.
        func animate(_ text: String, words: [PlaybackLyricsDocument.Cue.Word], offset: Int,
                     dim: NSColor, bright: NSColor, returnAmount: CGFloat,
                     retract: CGFloat = 0) {
            let source = text as NSString
            let textRange = NSRange(location: offset, length: source.length)
            var searchLocation = 0
            var timedRanges: [(range: NSRange, word: PlaybackLyricsDocument.Cue.Word)] = []
            var timedCharacters: [(range: NSRange, start: Double, end: Double)] = []
            for word in words {
                let localRange = source.range(of: word.text, options: [],
                    range: NSRange(location: searchLocation, length: source.length - searchLocation))
                guard localRange.location != NSNotFound else { continue }
                searchLocation = NSMaxRange(localRange)
                let range = NSRange(location: offset + localRange.location, length: localRange.length)
                timedRanges.append((range, word))
                let characters = Array(word.text)
                let duration = max(0.001, word.end - word.start)
                var location = range.location
                for (index, character) in characters.enumerated() {
                    let length = String(character).utf16.count
                    timedCharacters.append((NSRange(location: location, length: length),
                        word.start + duration * Double(index) / Double(characters.count),
                        word.start + duration * Double(index + 1) / Double(characters.count)))
                    location += length
                }
                result.addAttribute(.foregroundColor, value: dim, range: range)
                result.addAttribute(.lyricsSweep, value: min(1, max(0, (time - word.start) / duration)), range: range)
                result.addAttribute(.lyricsSweepRange, value: NSValue(range: range), range: range)
                result.addAttribute(.lyricsBright, value: bright, range: range)
            }
            // A lexical word can span TTML syllables (ea + sy). Detect it once
            // so its entire interval is excluded from the ordinary line clock.
            let tokens = (try? NSRegularExpression(pattern: #"\S+"#))?
                .matches(in: text, range: NSRange(location: 0, length: source.length)) ?? []
            let sustained = tokens.compactMap { token -> (range: NSRange, start: Double, end: Double)? in
                let range = NSRange(location: offset + token.range.location, length: token.range.length)
                let parts = timedRanges.filter { NSIntersectionRange($0.range, range).length > 0 }
                guard let start = parts.map({ $0.word.start }).min(),
                      let end = parts.map({ $0.word.end }).max(),
                      parts.contains(where: { $0.word.end - $0.word.start >= 2.0 }) else { return nil }
                return (range, start, end)
            }
            let fragments = layout?.lines.map(\.range) ?? [textRange]
            for fragment in fragments {
                let range = NSIntersectionRange(fragment, textRange)
                guard range.length > 0 else { continue }
                let parts = timedCharacters.filter { character in
                    NSIntersectionRange(character.range, range).length > 0
                        && !sustained.contains { NSIntersectionRange($0.range, character.range).length > 0 }
                }
                guard let start = parts.map(\.start).min(), let end = parts.map(\.end).max() else { continue }
                // Remove the union of held-word intervals, including interior
                // words, so normal characters pause rather than drifting during glow.
                var excluded: [(start: Double, end: Double)] = []
                for word in sustained.sorted(by: { $0.start < $1.start }) {
                    let interval = (start: max(start, word.start), end: min(end, word.end))
                    guard interval.end > interval.start else { continue }
                    if let last = excluded.last, interval.start <= last.end {
                        excluded[excluded.count - 1].end = max(last.end, interval.end)
                    } else { excluded.append(interval) }
                }
                func elapsed(_ instant: Double) -> Double {
                    let clamped = min(end, max(start, instant))
                    return clamped - start - excluded.reduce(0) {
                        $0 + max(0, min(clamped, $1.end) - $1.start)
                    }
                }
                let duration = max(0.001, elapsed(end))
                var location = range.location
                var characters: [NSRange] = []
                let localRange = NSRange(location: range.location - offset, length: range.length)
                for character in source.substring(with: localRange) {
                    let characterRange = NSRange(location: location, length: String(character).utf16.count)
                    if !character.isWhitespace,
                       !sustained.contains(where: { NSIntersectionRange($0.range, characterRange).length > 0 }) {
                        characters.append(characterRange)
                    }
                    location = NSMaxRange(characterRange)
                }
                // The visual-line clock drives most of the slow wave. Each
                // character's singing contributes a smaller local lift.
                let settlingDuration = max(0.12, min(0.28, duration * 2 / Double(max(1, characters.count))))
                let stagger = characters.count > 1 ? duration * 0.12 : 0
                for (index, characterRange) in characters.enumerated() {
                    let timing = parts.first { NSIntersectionRange($0.range, characterRange).length > 0 }
                    let ownStart = timing.map { elapsed($0.start) }
                        ?? duration * Double(index) / Double(max(1, characters.count))
                    let ownEnd = min(duration, max(timing.map { elapsed($0.end) } ?? ownStart,
                                                  ownStart + settlingDuration))
                    let ownProgress = eased((elapsed(time) - ownStart) / max(0.001, ownEnd - ownStart))
                    let delay = stagger * Double(index) / Double(max(1, characters.count - 1))
                    let lineProgress = eased((elapsed(time) - delay) / (duration - stagger))
                    let lift = 0.8 * lineProgress + 0.2 * ownProgress
                    result.addAttribute(.baselineOffset,
                        value: reduceMotion ? 0 : LyricsMotion.rise * lift * returnAmount + retract, range: characterRange)
                }
            }
            for word in sustained {
                let localRange = NSRange(location: word.range.location - offset, length: word.range.length)
                let characters = Array(source.substring(with: localRange))
                let stagger = min(0.18, (word.end - word.start) * 0.08)
                let liftDuration = 0.12
                var location = word.range.location
                for (index, character) in characters.enumerated() {
                    let length = String(character).utf16.count
                    let delay = stagger * Double(index) / Double(max(1, characters.count - 1))
                    let lift = eased((time - word.start - delay) / liftDuration)
                    result.addAttribute(.baselineOffset,
                        value: reduceMotion ? 0 : LyricsMotion.rise * lift * returnAmount + retract,
                        range: NSRange(location: location, length: length))
                    location += length
                }
                let glowStart = word.start + stagger + liftDuration
                guard time > glowStart, time < word.end else { continue }
                let glow = NSShadow()
                glow.shadowColor = bright.withAlphaComponent(bright.alphaComponent * 0.5
                    * min(eased((time - glowStart) / 0.09), eased((word.end - time) / 0.12)))
                glow.shadowOffset = .zero
                glow.shadowBlurRadius = 2.5
                result.addAttribute(.shadow, value: glow, range: word.range)
            }
        }
        animate(mainText, words: cue.words.filter { !$0.isSublyric }, offset: 0,
                dim: dim, bright: bright, returnAmount: returnAmount)
        if showSubtitle {
            let retract = subtitleEnd.map { eased((time - $0) / LyricsMotion.subtitleReturn) } ?? 0
            let entrance = !cue.subtitleFollowsMain || reduceMotion ? 1
                : eased((time - cue.time) / LyricsMotion.subtitleEntrance)
            let subtitleLine = layout?.lines.first { NSLocationInRange(subtitleRange.location, $0.range) }
            let mainLine = layout?.lines.last { $0.range.location < mainText.utf16.count }
            let slideDistance = subtitleLine.flatMap { subtitleLine in
                mainLine.map { subtitleLine.baseline - $0.baseline }
            } ?? (fontSize + LyricsMotion.subtitleGap)
            let entranceOffset = slideDistance * (1 - entrance)
            let returnOffset = (fontSize + LyricsMotion.subtitleGap + LyricsMotion.rise) * retract
            let offset = entranceOffset * (1 - retract) + returnOffset
            let visibility = entrance * (1 - retract)
            let subtitleDim = bright.withAlphaComponent(0.38 * visibility)
            let subtitleBright = bright.withAlphaComponent(0.72 * visibility)
            result.addAttribute(.foregroundColor, value: subtitleDim, range: subtitleRange)
            result.addAttribute(.baselineOffset,
                value: reduceMotion ? 0 : offset, range: subtitleRange)
            animate(cue.subtitle, words: subtitleWords, offset: subtitleRange.location,
                    dim: subtitleDim, bright: subtitleBright, returnAmount: 1 - retract,
                    retract: offset)
        }
        return result
    }

    private func clampedOffset(_ proposed: CGFloat) -> CGFloat {
        guard let last = rows.last, rows.indices.contains(positionedAnchor) else { return 0 }
        let anchorTop = rows[positionedAnchor].top
        return min(anchorTop, max(anchorTop - last.top, proposed))
    }

    func scroll(by delta: CGFloat) {
        guard delta.isFinite, delta != 0 else { return }
        browsing = true
        manualOffset = clampedOffset(manualOffset + delta)
        if reduceMotion { displayedManualOffset = manualOffset }
        startDisplayLink()
        scheduleResume()
    }

    override func scrollWheel(with event: NSEvent) {
        pointerLocation = convert(event.locationInWindow, from: nil)
        scroll(by: event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 1 : 24))
    }

    private func scheduleResume() {
        resumeTask?.cancel()
        resumeTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(4)) } catch { return }
            guard let self else { return }
            if mouseDownPoint != nil { scheduleResume() }
            else { resumeFollowing() }
        }
    }

    private func resumeFollowing() {
        resumeTask?.cancel()
        resumeTask = nil
        browsing = false
        // Bake the manual position into each row before returning to playback,
        // so returning and seeking both start exactly where the user left them.
        for row in rows { row.y += displayedManualOffset }
        manualOffset = 0
        displayedManualOffset = 0
        positionRows(animated: true)
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        pointerLocation = point
        startDisplayLink()
        mouseDownPoint = point
        mouseDownOffset = manualOffset
        pressedCue = cue(at: point)
        dragged = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = mouseDownPoint else { return }
        let point = convert(event.locationInWindow, from: nil)
        pointerLocation = point
        let distance = point.y - start.y
        guard dragged || abs(distance) > 5 else { return }
        dragged = true
        scroll(by: mouseDownOffset + distance - manualOffset)
    }

    override func mouseUp(with event: NSEvent) {
        defer { mouseDownPoint = nil; pressedCue = nil; dragged = false }
        if !dragged, let pressedCue, cue(at: convert(event.locationInWindow, from: nil)) == pressedCue {
            _ = activateCue(pressedCue)
        }
    }

    private func cue(at point: NSPoint) -> Int? {
        guard bounds.contains(point) else { return nil }
        return rows.indices.first { index in
            let row = rows[index]
            return CGRect(x: 24, y: row.y + displayedManualOffset, width: bounds.width - 48, height: row.height).contains(point)
        }
    }

    @discardableResult func activateCue(_ index: Int) -> Bool {
        guard canSeek, document.cues.indices.contains(index) else { return false }
        scrollCue = index
        resumeFollowing()
        seek(max(0, document.cues[index].time))
        return true
    }

    func screenFrame(for index: Int) -> NSRect {
        guard rows.indices.contains(index), let window else { return .zero }
        let row = rows[index]
        let rect = CGRect(x: 24, y: row.y + displayedManualOffset, width: bounds.width - 48, height: row.height)
        return window.convertToScreen(convert(rect, to: nil))
    }
}
