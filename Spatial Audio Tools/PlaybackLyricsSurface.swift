import AppKit
import CoreImage
import CoreText
import QuartzCore
import SwiftUI

private enum LyricsMotion {
    static let rise: CGFloat = 1.3
    static let subtitleGap: CGFloat = 12
    static let subtitleReturn: Double = 0.18
    static let subtitleEntrance: Double = 0.045
    static let transitionDuration: Double = 0.45
    static let followDelay: Double = 0.06
    static let handoffLead: Double = 0.70
    static let closelySpacedGap: Double = 0.50
    static let glowRadius: CGFloat = 3
    static let glowLift: CGFloat = 0
    static let glowFadeOut: Double = 0.22
    static let glowOpacity: CGFloat = 0.36
    static let bloomOpacity: CGFloat = 0.68
    static let glowTail: Double = 0.28
    static let glowPreparation: Double = 0.30
    static let lineGlowOpacity: CGFloat = 0.24
}

enum PlaybackLyricsTypography {
    static func fontSize(for width: CGFloat) -> CGFloat { min(30, max(22.5, width * 0.088)) }
    static func font(for width: CGFloat, scale: CGFloat = 1) -> NSFont {
        font(pointSize: fontSize(for: width) * scale)
    }
    static func font(pointSize size: CGFloat, weight: Double = 720) -> NSFont {
        let base = NSFont.systemFont(ofSize: size, weight: .bold)
        // systemFont(weight:) rounds intermediate weights to named faces.
        // Set the variable font's wght axis directly: Bold 700, Heavy 860.
        let descriptor = base.fontDescriptor.addingAttributes([
            .variation: [NSNumber(value: 2_003_265_652): NSNumber(value: weight)]
        ])
        return NSFont(descriptor: descriptor, size: size) ?? base
    }
    static func isCJK(_ scalar: Unicode.Scalar) -> Bool {
        let value = scalar.value
        return (0x1100...0x11FF).contains(value) || (0x2E80...0xA4CF).contains(value)
            || (0xA960...0xA97F).contains(value) || (0xAC00...0xD7FF).contains(value)
            || (0xF900...0xFAFF).contains(value) || (0xFE30...0xFE4F).contains(value)
            || (0xFF00...0xFFEF).contains(value) || (0x20000...0x3134F).contains(value)
    }
}

/// Measure unanimated text once. Neither word lift nor glow participates in layout.
struct LyricsTextLayout {
    struct Line: Equatable {
        let range: NSRange
        let baseline: CGFloat
        let caretOffsets: [CGFloat]
    }
    let lines: [Line]
    let height: CGFloat

    func advance(in range: NSRange) -> CGFloat {
        lines.reduce(0) { distance, line in
            let visible = NSIntersectionRange(range, line.range)
            guard visible.length > 0 else { return distance }
            return distance + abs(line.caretOffsets[NSMaxRange(visible) - line.range.location]
                - line.caretOffsets[visible.location - line.range.location])
        }
    }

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
            lines.append(Line(range: range, baseline: baseline + extraGap,
                caretOffsets: (range.location...NSMaxRange(range)).map {
                    CTLineGetOffsetForStringIndex(line, $0, nil)
                }))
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
    static let lyricsHorizontalOffset = Self("SpatialLyricsHorizontalOffset")
    static let lyricsBloom = Self("SpatialLyricsBloom")
    static let lyricsEmphasis = Self("SpatialLyricsEmphasis")
}

private final class LyricsGlyphRaster {
    var image: CGImage?
    var size = CGSize.zero
    var scale: CGFloat = 0
}

final class LyricsTextLayer: CATextLayer {
    fileprivate var sharedRaster: LyricsGlyphRaster?
    override var string: Any? {
        didSet { sharedRaster?.image = nil }
    }
    var lyricLayout: LyricsTextLayout?
    var drawingPadding: CGFloat = 0
    private static let riseKey = NSAttributedString.Key("SpatialLyricsRise")
    private static let horizontalOffsetKey = NSAttributedString.Key("SpatialLyricsHorizontalOffset")
    private static let glowKey = NSAttributedString.Key("SpatialLyricsGlow")
    private static let fillKey = NSAttributedString.Key("SpatialLyricsFill")

    override init() { super.init() }
    override init(layer: Any) {
        super.init(layer: layer)
        lyricLayout = (layer as? LyricsTextLayer)?.lyricLayout
        drawingPadding = (layer as? LyricsTextLayer)?.drawingPadding ?? 0
        sharedRaster = (layer as? LyricsTextLayer)?.sharedRaster
    }
    required init?(coder: NSCoder) { super.init(coder: coder) }

    override func draw(in context: CGContext) {
        // Core Animation can cull off-surface glyphs before generating their
        // shadow. Render in a bounded bitmap first so native presentation uses
        // exactly the same complete halo as the Core Graphics rendering path.
        let scale = max(1, max(contentsScale, hypot(context.ctm.a, context.ctm.b)))
        if let raster = sharedRaster, raster.size == bounds.size, raster.scale == scale,
           let image = raster.image {
            composite(image, in: context)
            return
        }
        guard bounds.width > 0, bounds.height > 0,
              let bitmap = CGContext(data: nil, width: Int(ceil(bounds.width * scale)),
                height: Int(ceil(bounds.height * scale)), bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
        bitmap.translateBy(x: 0, y: bounds.height * scale)
        bitmap.scaleBy(x: scale, y: -scale)
        drawText(in: bitmap)
        guard let image = bitmap.makeImage() else { return }
        if let raster = sharedRaster {
            raster.image = image
            raster.size = bounds.size
            raster.scale = scale
        }
        composite(image, in: context)
    }

    private func composite(_ image: CGImage, in context: CGContext) {
        context.saveGState()
        context.translateBy(x: 0, y: bounds.height)
        context.scaleBy(x: 1, y: -1)
        context.draw(image, in: bounds)
        context.restoreGState()
    }

    private func drawText(in context: CGContext) {
        guard let text = string as? NSAttributedString, let lyricLayout else { return }
        context.saveGState()
        // CATextLayer's drawing context is flipped. Restore Core Text's usual
        // upward glyph coordinates while keeping the cached baselines top-down.
        context.translateBy(x: drawingPadding, y: bounds.height + drawingPadding)
        context.scaleBy(x: 1, y: -1)
        context.textMatrix = .identity
        // Slow, sub-point lifts must not snap to a device-pixel grid.
        context.setAllowsFontSubpixelPositioning(true)
        context.setShouldSubpixelPositionFonts(true)
        context.setAllowsFontSubpixelQuantization(false)
        context.setShouldSubpixelQuantizeFonts(false)
        let sweepGradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceGray(),
            colors: [CGColor(gray: 1, alpha: 1), CGColor(gray: 1, alpha: 0)] as CFArray,
            locations: [0, 1])!
        for fragment in lyricLayout.lines where NSMaxRange(fragment.range) <= text.length {
            let value = NSMutableAttributedString(attributedString: text.attributedSubstring(from: fragment.range))
            let full = NSRange(location: 0, length: value.length)
            value.enumerateAttribute(.baselineOffset, in: full) { offset, range, _ in
                if let offset { value.addAttribute(Self.riseKey, value: offset, range: range) }
            }
            value.removeAttribute(.baselineOffset, range: full)
            // Core Text applies NSShadow itself and would override the broad
            // bloom's CGContext shadow. Keep halo metadata out of glyph drawing.
            value.enumerateAttribute(.shadow, in: full) { shadow, range, _ in
                if let shadow { value.addAttribute(Self.glowKey, value: shadow, range: range) }
            }
            value.removeAttribute(.shadow, range: full)
            // Shape once and draw the same glyphs in either ink color.
            // Re-shaping a second bright CTLine costs a significant fraction
            // of the 120 Hz budget, especially for CJK fallback fonts.
            value.enumerateAttribute(.foregroundColor, in: full) { color, range, _ in
                if let color { value.addAttribute(Self.fillKey, value: color, range: range) }
            }
            value.removeAttribute(.foregroundColor, range: full)
            value.addAttribute(NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String),
                value: true, range: full)
            let line = CTLineCreateWithAttributedString(value)
            let runs = CTLineGetGlyphRuns(line) as! [CTRun]
            func applyEmphasis(to run: CTRun, attributes: NSDictionary,
                               rise: CGFloat, horizontalOffset: CGFloat) {
                guard let emphasis = attributes[NSAttributedString.Key.lyricsEmphasis] as? NSNumber,
                      emphasis.doubleValue > 1 else { return }
                let range = CTRunGetStringRange(run)
                let left = CTLineGetOffsetForStringIndex(line, range.location, nil)
                let right = CTLineGetOffsetForStringIndex(line, range.location + range.length, nil)
                let center = (left + right) / 2 + horizontalOffset
                let baseline = bounds.height - fragment.baseline + rise
                // Grow each held-note glyph around its own baseline, keeping
                // shaping, wrapping and the retained upward position unchanged.
                context.translateBy(x: center, y: baseline)
                context.scaleBy(x: emphasis.doubleValue, y: emphasis.doubleValue)
                context.translateBy(x: -center, y: -baseline)
            }
            // Composite both halo layers behind the entire line, so a later
            // character's bloom cannot wash over an already painted glyph.
            for run in runs {
                let attributes = CTRunGetAttributes(run) as NSDictionary
                let rise = (attributes[Self.riseKey] as? NSNumber)?.doubleValue ?? 0
                let horizontalOffset = (attributes[Self.horizontalOffsetKey] as? NSNumber)?.doubleValue ?? 0
                context.saveGState()
                applyEmphasis(to: run, attributes: attributes, rise: rise, horizontalOffset: horizontalOffset)
                for key in [NSAttributedString.Key.lyricsBloom, Self.glowKey] {
                    guard let shadow = attributes[key] as? NSShadow else { continue }
                    if let bright = (attributes[NSAttributedString.Key.lyricsBright]
                        ?? attributes[Self.fillKey]) as? NSColor {
                        context.setFillColor(bright.cgColor)
                        // Draw the source outside the surface so only its halo
                        // lands here. Erasing a visible antialiased source leaves
                        // a bright fringe around letters that are still unsung.
                        let displacement = bounds.width + shadow.shadowBlurRadius * 4 + 64
                        let shadowDisplacement = context.convertToDeviceSpace(
                            CGSize(width: displacement, height: 0)).width
                        context.beginTransparencyLayer(auxiliaryInfo: nil)
                        context.setShadow(offset: CGSize(width: shadowDisplacement + shadow.shadowOffset.width,
                                                         height: shadow.shadowOffset.height),
                            blur: shadow.shadowBlurRadius,
                            color: shadow.shadowColor?.cgColor)
                        context.textPosition = CGPoint(x: horizontalOffset - displacement,
                                                       y: bounds.height - fragment.baseline + rise)
                        CTRunDraw(run, context, CFRange(location: 0, length: 0))
                        context.setShadow(offset: .zero, blur: 0, color: nil)
                        // Remove only the halo inside the glyph. The gray
                        // karaoke fill keeps its original brightness.
                        context.setBlendMode(.clear)
                        context.textPosition = CGPoint(x: horizontalOffset,
                                                       y: bounds.height - fragment.baseline + rise)
                        CTRunDraw(run, context, CFRange(location: 0, length: 0))
                        context.setBlendMode(.normal)
                        context.endTransparencyLayer()
                    }
                }
                context.restoreGState()
            }
            for run in runs {
                let attributes = CTRunGetAttributes(run) as NSDictionary
                let rise = (attributes[Self.riseKey] as? NSNumber)?.doubleValue ?? 0
                let horizontalOffset = (attributes[Self.horizontalOffsetKey] as? NSNumber)?.doubleValue ?? 0
                context.saveGState()
                let brushTransform = context.ctm
                applyEmphasis(to: run, attributes: attributes, rise: rise, horizontalOffset: horizontalOffset)
                context.textPosition = CGPoint(x: horizontalOffset, y: bounds.height - fragment.baseline + rise)
                context.setFillColor((attributes[Self.fillKey] as? NSColor ?? .clear).cgColor)
                CTRunDraw(run, context, CFRange(location: 0, length: 0))
                if let sweep = attributes[NSAttributedString.Key.lyricsSweep] as? NSNumber,
                   sweep.doubleValue > 0,
                   let wordRange = attributes[NSAttributedString.Key.lyricsSweepRange] as? NSValue,
                   let bright = attributes[NSAttributedString.Key.lyricsBright] as? NSColor {
                    let word = wordRange.rangeValue
                    let visible = NSIntersectionRange(word, fragment.range)
                    let localStart = visible.location - fragment.range.location
                    let left = CTLineGetOffsetForStringIndex(line, localStart, nil)
                    // All glyph runs share one edge measured along the shaped
                    // phrase, including syllables and wrapped fragments.
                    let total = max(0.001, lyricLayout.advance(in: word))
                    let prefix = lyricLayout.advance(in: NSRange(location: word.location,
                        length: visible.location - word.location))
                    let feather: CGFloat = 6
                    let edge = left - feather + CGFloat(sweep.doubleValue) * (total + 2 * feather) - prefix
                    // Draw the bright glyphs through a moving, feathered mask.
                    // The edge can cross the middle of a glyph at any frame.
                    context.setShadow(offset: .zero, blur: 0, color: nil)
                    context.textPosition = CGPoint(x: horizontalOffset, y: bounds.height - fragment.baseline + rise)
                    let runRange = CTRunGetStringRange(run)
                    context.setFillColor(bright.cgColor)
                    let runStart = CTLineGetOffsetForStringIndex(line, runRange.location, nil) + horizontalOffset
                    let runEnd = CTLineGetOffsetForStringIndex(line, runRange.location + runRange.length, nil) + horizontalOffset
                    // Only glyphs near the brush edge need a transparency
                    // layer. Completed glyphs draw directly; future ones stay
                    // dim. Leave a small margin for glyph overhangs.
                    if sweep.doubleValue >= 1 || edge - feather >= max(runStart, runEnd) + 2 {
                        CTRunDraw(run, context, CFRange(location: 0, length: 0))
                    } else if edge + feather > min(runStart, runEnd) - 2 {
                        context.beginTransparencyLayer(auxiliaryInfo: nil)
                        CTRunDraw(run, context, CFRange(location: 0, length: 0))
                        context.setBlendMode(.destinationIn)
                        // The brush stays in line coordinates even while
                        // individual glyphs expand or drift underneath it.
                        context.saveGState()
                        context.concatenate(context.ctm.inverted())
                        context.concatenate(brushTransform)
                        context.drawLinearGradient(sweepGradient,
                            start: CGPoint(x: edge - feather, y: 0), end: CGPoint(x: edge + feather, y: 0),
                            options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
                        context.restoreGState()
                        context.endTransparencyLayer()
                    }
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
        private let raster = LyricsGlyphRaster()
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
        var highlightUntil: TimeInterval = 0
        var referenceHandoff = false
        var subtitleSpaceVisible = false

        init() {
            layer.isHidden = true
            for textLayer in [text, softText] {
                textLayer.sharedRaster = raster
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

        func setText(_ value: NSAttributedString) {
            if let current = text.string as? NSAttributedString, current.isEqual(to: value) { return }
            // Sharp and blurred presentation use identical glyph ink. Shape
            // and rasterize it once per frame, then share it before filtering.
            text.string = value
            softText.string = value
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
    private let introIndicator = PlaybackLyricsIntroIndicator()
    private let introAccessibility = NSAccessibilityElement()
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
    private var preservingSubtitleMotion = false

    override var isFlipped: Bool { true }
    private var readingAnchor: CGFloat { topInset + (bounds.height - topInset) * 0.025 }
    private var firstVocalIndex: Int? {
        document.cues.firstIndex { !$0.text.isEmpty || !$0.subtitle.isEmpty }
    }
    private var introEnd: TimeInterval? {
        guard let index = firstVocalIndex, document.cues[index].time >= 1 else { return nil }
        return document.cues[index].time
    }
    private var hasIntroSpacer: Bool { introEnd != nil && firstVocalIndex == 0 }
    private var introHeight: CGFloat { PlaybackLyricsTypography.fontSize(for: bounds.width) * 1.3 + 26 }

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
        layer?.addSublayer(introIndicator)
        setAccessibilityElement(false)
        introAccessibility.setAccessibilityParent(self)
        introAccessibility.setAccessibilityRole(.staticText)
        introAccessibility.setAccessibilityLabel("前奏，等待歌词")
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
            introIndicator.isHidden = true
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
            if !browsing && (changedDocument || becamePresented || changedMotion
                            || (changedScroll && automaticAnchor(at: playbackTime()) != positionedAnchor)) {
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
                let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
                introIndicator.configure(fontSize: PlaybackLyricsTypography.fontSize(for: bounds.width),
                    color: NSColor(srgbRed: dark ? 0.95 : 0.16, green: dark ? 0.95 : 0.16,
                                   blue: dark ? 0.95 : 0.16, alpha: 1))
                var top: CGFloat = 0
                for (index, row) in rows.enumerated() {
                    row.subtitleSpaceVisible = subtitleShouldReserveSpace(for: document.cues[index])
                    let text = cueText(document.cues[index], at: playbackTime(),
                                       revealSubtitle: subtitleShouldShow(for: document.cues[index]),
                                       reserveSubtitle: subtitleShouldReserveSpace(for: document.cues[index]))
                    let textLayout = LyricsTextLayout(text: text, width: bounds.width - 48)
                    let rendered = cueText(document.cues[index], at: document.cues[index].words.isEmpty ? nil : playbackTime(),
                                           revealSubtitle: subtitleShouldShow(for: document.cues[index]),
                                           reserveSubtitle: subtitleShouldReserveSpace(for: document.cues[index]),
                                           layout: textLayout, displayOpacity: increasedContrast ? 0.65 : 0.48)
                    row.top = top
                    row.height = textLayout.height
                    row.layer.bounds = CGRect(x: 0, y: 0, width: bounds.width - 48, height: row.height)
                    row.layer.anchorPoint = .zero
                    let glowPadding = ceil(PlaybackLyricsTypography.fontSize(for: bounds.width) * 0.9)
                    for textLayer in [row.text, row.softText] {
                        textLayer.frame = row.layer.bounds.insetBy(dx: -glowPadding, dy: -glowPadding)
                        textLayer.drawingPadding = glowPadding
                        textLayer.contentsScale = scale
                        textLayer.rasterizationScale = scale
                        textLayer.lyricLayout = textLayout
                    }
                    row.setText(rendered)
                    top += row.height + 24
                }
            }
        }
        CATransaction.commit()
        if !preservingSubtitleMotion { positionRows(animated: false) }
        manualOffset = clampedOffset(manualOffset)
        displayedManualOffset = manualOffset
        if !preservingSubtitleMotion { displayFrame(at: CACurrentMediaTime()) }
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

    private func completionTime(for index: Int) -> TimeInterval? {
        guard document.cues.indices.contains(index) else { return nil }
        let cue = document.cues[index]
        guard let end = cue.words.map(\.end).max() else { return nil }
        let subtitleEnd = cue.words.filter(\.isSublyric).map(\.end).max()
        return max(end, subtitleEnd.map { $0 + LyricsMotion.subtitleReturn } ?? end)
    }

    private func closelyFollowsPreviousCue(_ index: Int) -> Bool {
        guard index > 0, document.cues.indices.contains(index) else { return false }
        let previous = document.cues[index - 1]
        guard !previous.text.isEmpty, !document.cues[index].text.isEmpty else { return false }
        // LRC has no end timestamps; consecutive nonblank lines share a boundary.
        let end = previous.words.filter { !$0.isSublyric }.map(\.end).max()
            ?? document.cues[index].time
        return document.cues[index].time - end <= LyricsMotion.closelySpacedGap
    }

    private func lineGlowStart(for cue: PlaybackLyricsDocument.Cue) -> TimeInterval {
        cue.time
    }

    private func subtitleShouldReserveSpace(for cue: PlaybackLyricsDocument.Cue) -> Bool {
        guard !cue.subtitle.isEmpty else { return false }
        guard let index = document.cues.firstIndex(where: { $0.id == cue.id }) else { return false }
        let time = playbackTime()
        guard time >= cue.time - LyricsMotion.handoffLead else { return false }
        if index + 1 < document.cues.count {
            let nextTime = document.cues[index + 1].time
            if time >= nextTime - LyricsMotion.handoffLead { return false }
        }
        // Reserve the expanded row at the handoff start. This lets the next
        // lyric travel toward its final position continuously instead of
        // jumping down when the main vocal begins.
        return playbackTime() >= cue.time - LyricsMotion.handoffLead
    }

    private func subtitleShouldShow(for cue: PlaybackLyricsDocument.Cue) -> Bool {
        guard !cue.subtitle.isEmpty else { return false }
        let time = playbackTime()
        // The subtitle enters with the visual lyric handoff, not at the
        // later vocal timestamp. This keeps both parts of the line together.
        guard time >= cue.time - LyricsMotion.handoffLead else { return false }
        guard let index = document.cues.firstIndex(where: { $0.id == cue.id }) else { return false }
        if index + 1 < document.cues.count {
            return time < document.cues[index + 1].time - LyricsMotion.handoffLead
        }
        return true
    }

    private func transitionDuration(for index: Int) -> TimeInterval {
        LyricsMotion.transitionDuration
    }

    private func handoffStart(for index: Int) -> TimeInterval {
        guard index > 0, document.cues.indices.contains(index) else { return 0 }
        // Use the same preparation lead even when the outgoing voice overlaps.
        return max(document.cues[index - 1].time,
                   document.cues[index].time - LyricsMotion.handoffLead)
    }

    private func automaticAnchor(at time: TimeInterval) -> Int {
        if hasIntroSpacer, let end = introEnd, time < end - LyricsMotion.handoffLead { return -1 }
        var anchor = min(max(0, scrollCue ?? 0), max(0, rows.count - 1))
        guard isPlaying else { return anchor }
        // Early scroll publications must respect the selected handoff lead,
        // even when the next line's voice overlaps the previous line.
        while anchor > 0 && time < handoffStart(for: anchor) { anchor -= 1 }
        while anchor + 1 < rows.count && time >= handoffStart(for: anchor + 1) { anchor += 1 }
        if anchor == rows.count - 1, let end = completionTime(for: anchor), time >= end {
            anchor += 1
        }
        return anchor
    }

    private func anchorTop(for index: Int) -> CGFloat {
        if index == -1 { return -introHeight }
        if rows.indices.contains(index) { return rows[index].top }
        // A virtual following row lets the final lyric leave the reading line.
        return rows.last.map { $0.top + $0.height + 24 } ?? 0
    }

    private func positionRows(animated: Bool, at now: TimeInterval = CACurrentMediaTime()) {
        guard !rows.isEmpty, layoutSize.width > 48 else { return }
        let previousAnchor = positionedAnchor
        let time = playbackTime()
        if !browsing { positionedAnchor = automaticAnchor(at: time) }
        let anchorTop = anchorTop(for: positionedAnchor)
        let outgoingEnd = completionTime(for: previousAnchor)
        let incomingTimed = document.cues.indices.contains(positionedAnchor)
            && !document.cues[positionedAnchor].words.isEmpty
        let adjacent = closelyFollowsPreviousCue(positionedAnchor)
        let followsWordTiming = animated && isPlaying && !browsing
            && positionedAnchor == previousAnchor + 1
            && (previousAnchor == -1 || incomingTimed || outgoingEnd != nil || adjacent)
        let incomingTime = document.cues.indices.contains(positionedAnchor)
            ? document.cues[positionedAnchor].time : time
        let incomingLead = max(0, incomingTime - time)
        // Keep the 1000 ms preparation lead independently of the scroll duration.
        // Every line uses the same preparation lead and compact handoff.
        let totalDuration = transitionDuration(for: positionedAnchor)
        let outgoingStart = now + (adjacent ? max(0, handoffStart(for: positionedAnchor) - time)
            : max(0, incomingLead - LyricsMotion.handoffLead))
        // The reading row lands within the handoff; subsequent rows retain
        // the same travel time and settle in sequence instead of catching up.
        let followDelay = LyricsMotion.followDelay
        let incomingStart = outgoingStart + followDelay
        let incomingDuration = totalDuration - followDelay
        // Let the previous line clear a little sooner, while the incoming
        // line keeps the full handoff duration for a gentler entrance.
        let outgoingDuration = min(incomingDuration, totalDuration * 0.72)
        let outgoingHighlightEnd = outgoingStart
        let firstVisibleRow = rows.firstIndex { $0.y + $0.height > 0 } ?? 0
        for (index, row) in rows.enumerated() {
            row.fromY = row.y
            // Preserve the reading position below the titlebar while allowing
            // earlier rows to draw all the way to the window's actual edge.
            row.targetY = readingAnchor + row.top - anchorTop
            let departing = index < positionedAnchor
            row.departing = departing
            // Each visible row starts after the one above it. Smoothly bound
            // the stagger without a hard cap that starts later rows together.
            let leavingDelay = 0.04 * (1 - exp(-Double(max(0, index - firstVisibleRow)) * 0.8))
            let followingDelay = 0.20 * (1 - exp(-Double(max(0, index - positionedAnchor)) * 0.22))
            let delay = departing || index == positionedAnchor ? 0
                : min(0.025 + Double(index - positionedAnchor) * 0.022, 0.135)
            let animates = animated && !reduceMotion
            // Keep a visible soft transition even when the clock update
            // arrives just after the handoff boundary.
            row.referenceHandoff = followsWordTiming
            row.highlightUntil = followsWordTiming && index == previousAnchor ? outgoingHighlightEnd : 0
            if animates && followsWordTiming {
                let leaving = index <= previousAnchor
                let stagger = leaving ? leavingDelay : followingDelay
                row.start = (leaving ? outgoingStart : incomingStart) + stagger
                // Equal travel times preserve the delayed rolling rhythm at
                // both ends; lower rows never accelerate to a shared deadline.
                row.duration = leaving ? outgoingDuration : incomingDuration
            } else {
                row.start = animates ? now + 0.18 + delay : now
                row.duration = animates ? 0.38 : 0
            }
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
        // Rebuild row heights only when a parenthetical reaches its lead-in
        // window. Before that point it contributes no blank space at all.
        if rows.indices.contains(where: { index in
            subtitleShouldReserveSpace(for: document.cues[index]) != rows[index].subtitleSpaceVisible
        }) {
            let wasLaidOut = layoutSize != .zero
            let oldPositions = rows.map(\.y)
            preservingSubtitleMotion = true
            layoutSize = .zero
            needsLayout = true
            layoutSubtreeIfNeeded()
            preservingSubtitleMotion = false
            // Expanding a parenthetical changes every following row's target.
            // Carry the old positions into a short handoff instead of letting
            // layout snap the entire column in one frame.
            for (index, row) in rows.enumerated() where wasLaidOut && index < oldPositions.count {
                row.fromY = oldPositions[index]
                row.y = oldPositions[index]
                row.start = timestamp
                row.duration = 0.22
                row.departing = false
                row.referenceHandoff = true
            }
            lastTimestamp = timestamp
        }
        if isPlaying && !browsing && automaticAnchor(at: lyricTime) != positionedAnchor {
            positionRows(animated: true, at: timestamp)
        }
        displayedManualOffset += (manualOffset - displayedManualOffset) * manualBlend
        let activeKaraokeRunning = isPlaying && activeCue.flatMap { completionTime(for: $0) }
            .map { lyricTime < $0 + 0.44 } == true
        // The scroll cue is published early. Keep ticking until its
        // preparation completes, even when the previous line ended in a gap.
        let awaitingCue = isPlaying && scrollCue.map {
            document.cues.indices.contains($0) && lyricTime < document.cues[$0].time
        } == true
        let waitingForIntro = introEnd.map { lyricTime < $0 } == true
        let subtitleAnimating = document.cues.contains { cue in
            guard !cue.subtitle.isEmpty else { return false }
            let subtitleEnd = cue.words.filter(\.isSublyric).map(\.end).max() ?? cue.time
            let enters = lyricTime >= cue.time - LyricsMotion.handoffLead
                && lyricTime < cue.time - LyricsMotion.handoffLead + LyricsMotion.subtitleEntrance
            let retracts = subtitleEnd > cue.time
                && lyricTime >= subtitleEnd
                && lyricTime < subtitleEnd + LyricsMotion.subtitleReturn
            return enters || retracts
        }
        var moving = abs(manualOffset - displayedManualOffset) > 0.1 || activeKaraokeRunning || awaitingCue
            || subtitleAnimating
            || (isPlaying && waitingForIntro && !browsing)
        if !moving { displayedManualOffset = manualOffset }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (index, row) in rows.enumerated() {
            let progress = row.duration == 0 ? 1 : min(1, max(0, (timestamp - row.start) / row.duration))
            // Use one bounded curve for both directions. Its first two
            // derivatives are zero at the endpoints, so staggered rows do
            // not jerk when starting or snap when reaching their baselines.
            let eased: Double
            if row.referenceHandoff || row.departing {
                eased = progress * progress * progress * (10 + progress * (-15 + 6 * progress))
            } else {
                // Keep non-handoff/manual entrances gently responsive while
                // avoiding the long critically-damped tail for lyric rolls.
                let smooth = progress * progress * progress * (10 + progress * (-15 + 6 * progress))
                eased = smooth
            }
            row.y = row.fromY + (row.targetY - row.fromY) * eased
            if progress < 1 && row.fromY != row.targetY { moving = true }
            let entering = row.duration == 0 || timestamp >= row.start + row.duration * 0.10
            let hovered = pointerLocation.map {
                bounds.contains($0) && CGRect(x: 24, y: row.y + displayedManualOffset,
                    width: bounds.width - 48, height: row.height).contains($0)
            } ?? false
            let cue = document.cues[index]
            let waitingForVoice = isPlaying && cue.words.isEmpty
                && closelyFollowsPreviousCue(index) && lyricTime < cue.time
            let highlightIndex = isPlaying && !browsing ? positionedAnchor : (scrollCue ?? activeCue)
            let highlighted = (index == highlightIndex && index >= positionedAnchor
                               && (entering || !cue.words.isEmpty) && !waitingForVoice)
                || (isPlaying && index == activeCue && index >= positionedAnchor
                    && !cue.words.isEmpty && lyricTime >= cue.time)
                || hovered || (row.targetOpacity == 1 && timestamp < row.highlightUntil)
            let finishing = row.karaokeActive && lyricTime >= cue.time
                && lyricTime < (cue.words.map(\.end).max() ?? cue.time) + 0.44
            let preparationStart = lineGlowStart(for: cue)
            let preparing = lyricTime >= preparationStart
                && lyricTime < preparationStart + LyricsMotion.glowPreparation + LyricsMotion.glowFadeOut
            let restingOpacity: CGFloat = increasedContrast ? 0.65 : !cue.words.isEmpty ? 0.48
                : max(0.2, 0.46 - CGFloat(max(1, abs(index - (activeCue ?? 0)))) * 0.06)
            let desiredOpacity: CGFloat = highlighted ? 1 : restingOpacity
            if snapAppearance || reduceMotion {
                row.opacity = desiredOpacity
                row.targetOpacity = desiredOpacity
                row.opacityDuration = 0
            } else {
                if row.targetOpacity != desiredOpacity {
                    row.fromOpacity = row.opacity
                    row.targetOpacity = desiredOpacity
                    row.opacityStart = row.referenceHandoff ? max(timestamp, row.start) : timestamp
                    row.opacityDuration = row.referenceHandoff ? row.duration
                        : desiredOpacity > row.opacity ? 0.24 : 0.34
                }
                let fade = row.opacityDuration == 0 ? 1
                    : min(1, max(0, (timestamp - row.opacityStart) / row.opacityDuration))
                let blend = fade * fade * (3 - 2 * fade)
                row.opacity = row.fromOpacity + (desiredOpacity - row.fromOpacity) * blend
                if fade < 1 { moving = true }
            }
            if row.highlightUntil > timestamp || (progress < 1 && row.referenceHandoff) { moving = true }
            if (!cue.words.isEmpty && (index == activeCue || index == scrollCue || finishing
                                      || row.opacity != desiredOpacity)) || preparing
                || hovered || row.hoverActive {
                let karaoke = cueText(cue, at: lyricTime,
                                      revealSubtitle: subtitleShouldShow(for: cue),
                                      reserveSubtitle: subtitleShouldReserveSpace(for: cue),
                                      layout: row.text.lyricLayout, displayOpacity: row.opacity)
                if hovered {
                    let preview = NSMutableAttributedString(attributedString: karaoke)
                    let full = NSRange(location: 0, length: preview.length)
                    preview.enumerateAttribute(.foregroundColor, in: full) { value, range, _ in
                        if let color = value as? NSColor, color.alphaComponent > 0 {
                            preview.addAttribute(.foregroundColor, value: color.withAlphaComponent(1), range: range)
                        }
                    }
                    preview.removeAttribute(.lyricsSweep, range: full)
                    row.setText(preview)
                } else {
                    row.setText(karaoke)
                }
                row.karaokeActive = true
                if (finishing || preparing) && isPlaying { moving = true }
            } else if row.karaokeActive {
                let normal = cueText(cue, at: lyricTime,
                                     revealSubtitle: subtitleShouldShow(for: cue),
                                     reserveSubtitle: subtitleShouldReserveSpace(for: cue), layout: row.text.lyricLayout,
                                     displayOpacity: row.opacity)
                row.setText(normal)
                row.karaokeActive = false
            }
            row.hoverActive = hovered
            let y = row.y + displayedManualOffset
            row.layer.position = CGPoint(x: 24, y: y)
            row.layer.opacity = Float(row.opacity)
            row.layer.isHidden = y + row.height < -4 || y > bounds.height + 4
            let upperSoftness = min(1, max(0, (readingAnchor - y - row.height) / max(1, readingAnchor)))
            let lowerSoftness = min(1, max(0, (y - bounds.height * 0.40) / max(1, bounds.height * 0.50)))
            let softness = browsing || hovered || increasedContrast ? 0 : max(upperSoftness, lowerSoftness)
            row.text.opacity = Float(1 - softness)
            row.softText.opacity = Float(softness)
            let introPlaceholder = introEnd != nil && index < (firstVocalIndex ?? 0)
            row.text.isHidden = introPlaceholder
            row.softText.isHidden = introPlaceholder
        }
        let introVisible = waitingForIntro && !browsing && !rows.isEmpty
        if introVisible, let end = introEnd, let first = rows.first {
            introIndicator.position = CGPoint(x: 24,
                y: first.y + displayedManualOffset - (hasIntroSpacer ? introHeight : 0))
            introIndicator.update(time: lyricTime, start: hasIntroSpacer ? 0 : (document.cues.first?.time ?? 0),
                                  end: end, reduceMotion: reduceMotion, increasedContrast: increasedContrast)
            if let window {
                introAccessibility.setAccessibilityFrame(window.convertToScreen(
                    convert(introIndicator.frame, to: nil)))
            }
        }
        if introIndicator.isHidden == introVisible {
            introIndicator.isHidden = !introVisible
            var children: [Any] = accessibleRows
            if introVisible { children.insert(introAccessibility, at: 0) }
            setAccessibilityChildren(children)
        }
        snapAppearance = false
        CATransaction.commit()
        if !isPresented || !moving { frameLink?.invalidate(); frameLink = nil; lastTimestamp = 0 }
    }

    private func cueText(_ cue: PlaybackLyricsDocument.Cue,
                         at time: TimeInterval?, revealSubtitle: Bool? = nil,
                         reserveSubtitle: Bool = false,
                         layout: LyricsTextLayout? = nil, displayOpacity: CGFloat = 1) -> NSAttributedString {
        let fontSize = PlaybackLyricsTypography.fontSize(for: bounds.width)
        let font = PlaybackLyricsTypography.font(for: bounds.width)
        let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let gray: CGFloat = dark ? 0.95 : 0.16
        let bright = NSColor(srgbRed: gray, green: gray, blue: gray, alpha: 1)
        // Keep unsung glyphs at one resting brightness through row fades.
        // Multiplying a dim glyph by a dim row made future lyrics too dark
        // and caused a brightness step when the cue became current.
        let dim = bright.withAlphaComponent(min(1, (increasedContrast ? 0.65 : 0.48) / max(0.01, displayOpacity)))
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 3
        paragraph.lineBreakMode = .byWordWrapping
        let mainText = cue.text.isEmpty && cue.subtitle.isEmpty ? "•••" : cue.text
        let result = NSMutableAttributedString(string: mainText, attributes: [
            .font: font,
            .foregroundColor: cue.words.isEmpty ? bright : dim,
            .paragraphStyle: paragraph
        ])
        func applyCJKFont(_ text: String, offset: Int, pointSize: CGFloat) {
            let source = text as NSString
            source.enumerateSubstrings(in: NSRange(location: 0, length: source.length),
                options: .byComposedCharacterSequences) { substring, range, _, _ in
                    guard let substring,
                          substring.unicodeScalars.contains(where: PlaybackLyricsTypography.isCJK) else { return }
                    result.addAttribute(.font,
                        value: PlaybackLyricsTypography.font(pointSize: pointSize + 1, weight: 780),
                        range: NSRange(location: offset + range.location, length: range.length))
                }
        }
        applyCJKFont(mainText, offset: 0, pointSize: fontSize)
        let showSubtitle = !cue.subtitle.isEmpty
            && (revealSubtitle ?? (time.map { $0 >= cue.time } == true))
        let subtitleWords = cue.words.filter(\.isSublyric)
        let subtitleEnd = subtitleWords.map(\.end).max()
        let subtitleRange = NSRange(location: mainText.utf16.count + 1, length: cue.subtitle.utf16.count)
        if !cue.subtitle.isEmpty && (showSubtitle || reserveSubtitle) {
            let subtitleParagraph = paragraph.mutableCopy() as! NSMutableParagraphStyle
            subtitleParagraph.paragraphSpacingBefore = LyricsMotion.subtitleGap
            result.append(NSAttributedString(string: "\n" + cue.subtitle, attributes: [
                .font: PlaybackLyricsTypography.font(for: bounds.width, scale: 0.68),
                .foregroundColor: showSubtitle ? bright.withAlphaComponent(0.38) : NSColor.clear,
                .paragraphStyle: subtitleParagraph
            ]))
            applyCJKFont(cue.subtitle, offset: subtitleRange.location, pointSize: fontSize * 0.58)
        }
        guard let time else { return result }
        func eased(_ value: Double) -> CGFloat {
            let t = CGFloat(min(1, max(0, value)))
            return t * t * (3 - 2 * t)
        }

        // Both main and parenthetical lyrics use the same shaping, brush and
        // phrase-driven motion. Only their size, brightness and return differ.
        func animate(_ text: String, words: [PlaybackLyricsDocument.Cue.Word], offset: Int,
                     dim: NSColor, bright: NSColor, returnAmount: CGFloat,
                     retract: CGFloat = 0) {
            let source = text as NSString
            var searchLocation = 0
            var timedRanges: [(range: NSRange, word: PlaybackLyricsDocument.Cue.Word)] = []
            for word in words {
                let localRange = source.range(of: word.text, options: [],
                    range: NSRange(location: searchLocation, length: source.length - searchLocation))
                guard localRange.location != NSNotFound else { continue }
                searchLocation = NSMaxRange(localRange)
                timedRanges.append((NSRange(location: offset + localRange.location,
                    length: localRange.length), word))
            }
            // TTML may split a lexical word into syllables (ea + sy). Merge
            // those spans so their brush and lift share the whole word clock.
            let tokens = (try? NSRegularExpression(pattern: #"\S+"#))?
                .matches(in: text, range: NSRange(location: 0, length: source.length)) ?? []
            var phrases: [(range: NSRange, parts: [(range: NSRange, word: PlaybackLyricsDocument.Cue.Word)])] = []
            for part in timedRanges {
                if let last = phrases.last,
                   tokens.contains(where: { token in
                       let tokenRange = NSRange(location: offset + token.range.location, length: token.range.length)
                       return NSIntersectionRange(tokenRange, last.range).length > 0
                           && NSIntersectionRange(tokenRange, part.range).length > 0
                           && !source.substring(with: token.range).unicodeScalars.contains(where: PlaybackLyricsTypography.isCJK)
                   }) {
                    phrases[phrases.count - 1] = (NSUnionRange(last.range, part.range), last.parts + [part])
                } else {
                    phrases.append((part.range, [part]))
                }
            }
            func advance(_ range: NSRange) -> Double {
                Double(layout?.advance(in: range) ?? CGFloat(range.length))
            }
            var sustained: [(range: NSRange, start: Double, end: Double)] = []
            for phrase in phrases {
                guard let start = phrase.parts.map({ $0.word.start }).min(),
                      let end = phrase.parts.map({ $0.word.end }).max() else { continue }
                let duration = max(0.001, end - start)
                let width = max(0.001, advance(phrase.range))
                var swept = 0.0
                for part in phrase.parts {
                    let progress = min(1, max(0, (time - part.word.start)
                        / max(0.001, part.word.end - part.word.start)))
                    swept += advance(part.range) * progress
                }
                result.addAttributes([
                    .foregroundColor: dim, .lyricsSweep: swept / width,
                    .lyricsSweepRange: NSValue(range: phrase.range), .lyricsBright: bright
                ], range: phrase.range)
                var location = phrase.range.location
                for character in source.substring(with: NSRange(location: location - offset, length: phrase.range.length)) {
                    let length = String(character).utf16.count
                    let prefix = advance(NSRange(location: phrase.range.location,
                        length: location - phrase.range.location)) / width
                    // Carry the rise across the following phrase's entrance.
                    // A broad wave and zero acceleration at either end keep
                    // short consecutive words from becoming separate impulses.
                    let onset = start + duration * 0.08 * prefix
                    let phase = min(1, max(0, (time - onset) / max(0.42, duration * 1.08)))
                    let rise = CGFloat(phase * phase * phase * (10 + phase * (-15 + 6 * phase)))
                    result.addAttribute(.baselineOffset,
                        value: reduceMotion ? 0 : LyricsMotion.rise * rise * returnAmount + retract,
                        range: NSRange(location: location, length: length))
                    location += length
                }
                if phrase.parts.contains(where: { $0.word.end - $0.word.start >= 2 }) {
                    sustained.append((phrase.range, start, end))
                }
            }
            for word in sustained {
                let localRange = NSRange(location: word.range.location - offset, length: word.range.length)
                let characters = Array(source.substring(with: localRange))
                let wordDuration = max(0.001, word.end - word.start)
                let glowStart = word.start
                let approachDuration = wordDuration * 0.42
                let phaseSpread = wordDuration * 0.14
                let glowEnd = word.end + LyricsMotion.glowTail
                let preparation = eased((time - glowStart) / min(LyricsMotion.glowPreparation, approachDuration))
                let wordPhase = min(1, max(0, (time - word.start) / approachDuration))
                let restingLift = LyricsMotion.rise * CGFloat(0.5 - 0.5 * cos(.pi * wordPhase))
                // The reference releases the bloom during the tail of the
                // held note, rather than holding a fixed halo until it ends.
                let releaseDuration = min(1.2, wordDuration * 0.25 + LyricsMotion.glowTail)
                let envelope = preparation * eased((glowEnd - time) / releaseDuration)
                let wordWidth = advance(word.range)
                var location = word.range.location
                for (index, character) in characters.enumerated() {
                    let length = String(character).utf16.count
                    // One broad word envelope with a small traveling phase:
                    // all letters approach and settle together, even when
                    // TTML splits the word into separately timed syllables.
                    let onset = word.start + phaseSpread * Double(index) / Double(max(1, characters.count - 1))
                    let phase = min(1, max(0, (time - onset) / approachDuration))
                    let riseProgress = CGFloat(0.5 - 0.5 * cos(.pi * phase))
                    let peakTime = onset + approachDuration
                    let returnDuration = glowEnd - peakTime
                    let returnPhase = min(1, max(0, (time - peakTime) / max(0.001, returnDuration)))
                    let settleProgress = CGFloat(0.5 - 0.5 * cos(.pi * returnPhase))
                    let depth = riseProgress * (1 - settleProgress)
                    let expansion = 0.10 * depth
                    result.addAttribute(.lyricsEmphasis, value: reduceMotion ? 1 : 1 + expansion,
                        range: NSRange(location: location, length: length))
                    // Expand the spacing with the ink so the enlarged word
                    // stays connected without crowding its letters together.
                    let prefixWidth = advance(NSRange(location: word.range.location,
                        length: location - word.range.location))
                    let characterWidth = advance(NSRange(location: location, length: length))
                    let horizontalMotion = CGFloat(prefixWidth + characterWidth / 2 - wordWidth / 2) * expansion
                    let glyphSize = (result.attribute(.font, at: location, effectiveRange: nil)
                        as? NSFont)?.pointSize ?? fontSize
                    result.addAttribute(.baselineOffset,
                        value: reduceMotion ? 0
                            : (restingLift + glyphSize * 0.16 * depth) * returnAmount + retract,
                        range: NSRange(location: location, length: length))
                    result.addAttribute(.lyricsHorizontalOffset,
                        value: reduceMotion ? 0 : horizontalMotion,
                        range: NSRange(location: location, length: length))
                    if envelope > 0, time < glowEnd {
                        let range = NSRange(location: location, length: length)
                        // The halo starts from zero with the first lift and
                        // follows the broad wave across the complete word.
                        let illumination = 0.45 + 0.55 * depth
                        let strength = envelope * illumination
                        let glow = NSShadow()
                        glow.shadowColor = bright.withAlphaComponent(LyricsMotion.glowOpacity * strength)
                        glow.shadowOffset = CGSize(width: 0, height: LyricsMotion.glowLift)
                        glow.shadowBlurRadius = LyricsMotion.glowRadius
                        result.addAttribute(.shadow, value: glow, range: range)
                        if !increasedContrast {
                            let bloom = NSShadow()
                            bloom.shadowColor = bright.withAlphaComponent(LyricsMotion.bloomOpacity
                                * strength * (dark ? 1 : 0.45))
                            bloom.shadowOffset = .zero
                            bloom.shadowBlurRadius = glyphSize * (0.50 + 0.20 * depth)
                            result.addAttribute(.lyricsBloom, value: bloom, range: range)
                        }
                    }
                    location += length
                }
            }
        }
        animate(mainText, words: cue.words.filter { !$0.isSublyric }, offset: 0,
                dim: dim, bright: bright, returnAmount: 1)
        // Untimed LRC has no character motion; begin its halo at the voice.
        // Timed words own their bloom, with no advance whole-line glow.
        let preparationStart = lineGlowStart(for: cue)
        let preparation = min(eased((time - preparationStart) / LyricsMotion.glowPreparation),
                              1 - eased((time - preparationStart - LyricsMotion.glowPreparation)
                                         / LyricsMotion.glowFadeOut))
        if cue.words.isEmpty, preparation > 0, !cue.text.isEmpty {
            let full = NSRange(location: 0, length: mainText.utf16.count)
            let alpha = LyricsMotion.lineGlowOpacity * preparation / max(0.01, displayOpacity)
            result.enumerateAttribute(.shadow, in: full) { value, range, _ in
                let existing = (value as? NSShadow)?.shadowColor?.alphaComponent ?? 0
                guard alpha > existing else { return }
                let glow = NSShadow()
                glow.shadowColor = bright.withAlphaComponent(min(1, alpha))
                glow.shadowOffset = .zero
                glow.shadowBlurRadius = LyricsMotion.glowRadius
                result.addAttribute(.shadow, value: glow, range: range)
            }
        }
        if showSubtitle {
            let retract = subtitleEnd.map { eased((time - $0) / LyricsMotion.subtitleReturn) } ?? 0
            let subtitleStart = cue.time - LyricsMotion.handoffLead
            let entrance = !cue.subtitleFollowsMain || reduceMotion ? 1
                : eased((time - subtitleStart) / LyricsMotion.subtitleEntrance)
            let subtitleLine = layout?.lines.first { NSLocationInRange(subtitleRange.location, $0.range) }
            let mainLine = layout?.lines.last { $0.range.location < mainText.utf16.count }
            let slideDistance = subtitleLine.flatMap { subtitleLine in
                mainLine.map { subtitleLine.baseline - $0.baseline }
            } ?? (fontSize + LyricsMotion.subtitleGap)
            // The subtitle already has a real paragraph position below the
            // main lyric. Only add a short visual lift during entrance;
            // using the full line distance creates a large temporary gap.
            let entranceOffset = min(slideDistance, fontSize * 0.42) * (1 - entrance)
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
        guard let last = rows.last else { return 0 }
        let anchorTop = anchorTop(for: positionedAnchor)
        return min(anchorTop + (hasIntroSpacer ? introHeight : 0), max(anchorTop - last.top, proposed))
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
        // Count inactivity from the input event, even if rendering delays the
        // task's first turn on the main actor.
        let resumeDeadline = ContinuousClock.now.advanced(by: .seconds(4))
        resumeTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(until: resumeDeadline, clock: .continuous) } catch { return }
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
