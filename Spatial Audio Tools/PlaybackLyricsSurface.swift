import AppKit
import CoreImage
import CoreText
import QuartzCore
import SwiftUI

private enum LyricsMotion {
    static func roll(_ t: Double) -> Double {
        let u = min(1, max(0, t))
        let tail = 1 - u
        return 1 - tail * tail * (1 - 0.5 * u + 2.5 * u * exp(-14 * u))
    }

    static let rise: CGFloat = 1.3
    static let subtitleGap: CGFloat = 4
    static let rowGap: CGFloat = 29
    static let subtitleReturn: Double = transitionDuration
    static let subtitleEntrance: Double = 0.34
    static let rowTravelDuration: Double = 0.55
    static let transitionDuration: Double = rowTravelDuration + rowDelay(1)
    static let followDelay: Double = 0.045
    // Reserve time is measured against audio, including presentation advance
    // and the incoming reading row's stagger before its 550 ms travel.
    static let introLead = rowTravelDuration + PlaybackLyricsTiming.arrivalReserve
        - PlaybackLyricsTiming.presentationAdvance
    static let handoffLead = introLead + rowDelay(1)
    static let closelySpacedGap: Double = 0.50
    static let glowRadius: CGFloat = 3
    static let glowLift: CGFloat = 0
    static let glowFadeOut: Double = 0.22
    static let glowOpacity: CGFloat = 0.36
    static let bloomOpacity: CGFloat = 0.30
    static let glowTail: Double = 0.28
    static let glowPreparation: Double = 0.30
    static let lineGlowOpacity: CGFloat = 0.24

    static func rowDelay(_ ordinal: Int) -> TimeInterval {
        max(0, Double(ordinal) * followDelay - 0.010)
    }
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
        let horizontalOffset: CGFloat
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

    init(text: NSAttributedString, width: CGFloat, alignsRight: Bool = false,
         alignedPronunciation: [NSRange] = [], balanceLead: Bool = false) {
        let typesetter = CTTypesetterCreateWithAttributedString(text)
        var lines: [Line] = []
        var location = 0
        var bottom: CGFloat = 4
        while location < text.length {
            var count = max(1, CTTypesetterSuggestLineBreak(typesetter, location, Double(max(1, width))))
            // Avoid a lone trailing word on a two-line lead. Ask Core Text
            // to verify the new break so it cannot overflow the second line.
            if balanceLead, location == 0, alignedPronunciation.isEmpty, count < text.length {
                let source = text.string as NSString
                let end = source.lineRange(for: NSRange(location: 0, length: 0)).length
                if count < end, source.substring(with: NSRange(location: count, length: end - count))
                    .split(whereSeparator: { $0.isWhitespace }).count == 1 {
                    let first = source.substring(to: count).trimmingCharacters(in: .whitespaces) as NSString
                    let space = first.rangeOfCharacter(from: .whitespaces, options: .backwards)
                    if space.location != NSNotFound, space.location > 0,
                       CTTypesetterSuggestLineBreak(typesetter, NSMaxRange(space), Double(width)) >= end - NSMaxRange(space) {
                        count = NSMaxRange(space)
                    }
                }
            }
            let range = NSRange(location: location, length: min(count, text.length - location))
            let line = CTTypesetterCreateLine(typesetter, CFRange(location: range.location, length: range.length))
            var ascent: CGFloat = 0, descent: CGFloat = 0, leading: CGFloat = 0
            let lineWidth = CTLineGetTypographicBounds(line, &ascent, &descent, &leading)
                - CTLineGetTrailingWhitespaceWidth(line)
            let followsOriginalColumns = alignedPronunciation.contains { NSIntersectionRange($0, range).length > 0 }
            let trailingOffset = alignsRight
                ? (followsOriginalColumns ? lines.last?.horizontalOffset ?? 0 : max(0, width - lineWidth))
                : 0
            let baseline = bottom + ascent
            let paragraph = text.attribute(.paragraphStyle, at: range.location, effectiveRange: nil) as? NSParagraphStyle
            let isParagraphStart = range.location == 0
                || (text.string as NSString).character(at: range.location - 1) == 10
            let extraGap = isParagraphStart ? paragraph?.paragraphSpacingBefore ?? 0 : 0
            lines.append(Line(range: range, baseline: baseline + extraGap,
                caretOffsets: (range.location...NSMaxRange(range)).map {
                    CTLineGetOffsetForStringIndex(line, $0, nil)
                }, horizontalOffset: trailingOffset))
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
    static let lyricsEmphasisRange = Self("SpatialLyricsEmphasisRange")
    static let lyricsDepth = Self("SpatialLyricsDepth")
}

private final class LyricsGlyphRaster {
    var image: CGImage?
    var size = CGSize.zero
    var scale: CGFloat = 0
}

final class LyricsTextLayer: CATextLayer {
    fileprivate var sharedRaster: LyricsGlyphRaster?
    var usesPreparedContents = false
    private(set) var paintRevision: UInt64 = 0
    override var string: Any? {
        didSet { sharedRaster?.image = nil; paintRevision &+= 1 }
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

    // Publish the existing bitmap directly. Asking Core Animation to draw
    // a CATextLayer backing store copied the entire raster a second time.
    override func display() {
        guard !usesPreparedContents else { return }
        contents = rasterImage(scale: max(1, contentsScale))
    }

    override func draw(in context: CGContext) {
        let scale = max(1, max(contentsScale, hypot(context.ctm.a, context.ctm.b)))
        guard let image = rasterImage(scale: scale) else { return }
        composite(image, in: context)
    }

    func rasterImage(scale: CGFloat) -> CGImage? {
        if let raster = sharedRaster, raster.size == bounds.size, raster.scale == scale,
           let image = raster.image { return image }
        guard bounds.width > 0, bounds.height > 0,
              let bitmap = CGContext(data: nil, width: Int(ceil(bounds.width * scale)),
                height: Int(ceil(bounds.height * scale)), bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        bitmap.translateBy(x: 0, y: bounds.height * scale)
        bitmap.scaleBy(x: scale, y: -scale)
        drawText(in: bitmap)
        guard let image = bitmap.makeImage() else { return nil }
        if let raster = sharedRaster {
            raster.image = image
            raster.size = bounds.size
            raster.scale = scale
        }
        return image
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
        for fragment in lyricLayout.lines where fragment.range.location < text.length {
            let visible = NSIntersectionRange(fragment.range, NSRange(location: 0, length: text.length))
            context.saveGState()
            context.translateBy(x: fragment.horizontalOffset, y: 0)
            defer { context.restoreGState() }
            let value = NSMutableAttributedString(attributedString: text.attributedSubstring(from: visible))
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
                let range: CFRange
                if let emphasisRange = attributes[NSAttributedString.Key.lyricsEmphasisRange] as? NSValue {
                    let visible = NSIntersectionRange(emphasisRange.rangeValue, fragment.range)
                    range = CFRange(location: visible.location - fragment.range.location, length: visible.length)
                } else {
                    range = CTRunGetStringRange(run)
                }
                let left = CTLineGetOffsetForStringIndex(line, range.location, nil)
                let right = CTLineGetOffsetForStringIndex(line, range.location + range.length, nil)
                let center = (left + right) / 2 + horizontalOffset
                let baseline = bounds.height - fragment.baseline + rise
                // All runs in a held phrase share one center and baseline,
                // including runs separated by font fallback or glow metadata.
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
                        // A held note has two halos per character. Bounding
                        // each temporary surface to its ink avoids clearing
                        // and blurring a whole Retina row for every glyph.
                        let inkBounds = CTRunGetImageBounds(run, nil, CFRange(location: 0, length: 0))
                            .offsetBy(dx: horizontalOffset, dy: bounds.height - fragment.baseline + rise)
                        let haloBounds = inkBounds.union(inkBounds.offsetBy(dx: shadow.shadowOffset.width,
                                                                          dy: shadow.shadowOffset.height))
                            .insetBy(dx: -shadow.shadowBlurRadius * 3 - 4,
                                     dy: -shadow.shadowBlurRadius * 3 - 4)
                        context.beginTransparencyLayer(in: haloBounds, auxiliaryInfo: nil)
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
                    // Read the phrase's leading font so fallback glyphs
                    // share the same brush width even across a wrap.
                    let size = (text.attribute(.font, at: word.location,
                        effectiveRange: nil) as? NSFont)?.pointSize ?? 30
                    let feather = min(total * 0.45, size * 0.40)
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
                        let inkBounds = CTRunGetImageBounds(run, nil, CFRange(location: 0, length: 0))
                            .offsetBy(dx: horizontalOffset, dy: bounds.height - fragment.baseline + rise)
                            .insetBy(dx: -2, dy: -2)
                        context.beginTransparencyLayer(in: inkBounds, auxiliaryInfo: nil)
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

extension EnvironmentValues {
    @Entry var immersiveLyricsCenterOffset: CGFloat = 0
    @Entry var phoneLyricsAnchor: CGFloat? = nil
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
    var immersive = false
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
            isPlaying: isPlaying, immersive: immersive,
            immersiveCenterOffset: context.environment.immersiveLyricsCenterOffset,
            phoneAnchor: context.environment.phoneLyricsAnchor)
    }

    static func dismantleNSView(_ view: PlaybackLyricsCanvas, coordinator: ()) { view.suspend() }
}

@MainActor private final class LyricsFrameTarget: NSObject {
    weak var canvas: PlaybackLyricsCanvas?
    init(_ canvas: PlaybackLyricsCanvas) { self.canvas = canvas }
    @objc func tick(_ link: CADisplayLink) {
        guard let canvas else { link.invalidate(); return }
        canvas.displayLinkedFrame(at: link.targetTimestamp)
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
    @MainActor private final class Row {
        let layer = CALayer()
        let text = LyricsTextLayer()
        let softText = LyricsTextLayer()
        private let raster = LyricsGlyphRaster()
        var top: CGFloat = 0
        var height: CGFloat = 0
        var spacingHeight: CGFloat = 0
        var compactHeight: CGFloat = 0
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
        var needsTextRefresh = false
        var highlightUntil: TimeInterval = 0
        var referenceHandoff = false
        var subtitleSpaceVisible = false
        var subtitleRetracting = false
        var textPreparation: PlaybackLyricsTextPreparation?
        lazy var renderer = PlaybackLyricsRasterRenderer(sharp: text, soft: softText)

        init() {
            layer.isHidden = true
            for textLayer in [text, softText] {
                textLayer.sharedRaster = raster
                textLayer.contentsGravity = .topLeft
                textLayer.isWrapped = true
                textLayer.alignmentMode = .left
                textLayer.truncationMode = .none
                textLayer.shouldRasterize = false
                textLayer.usesPreparedContents = true
                layer.addSublayer(textLayer)
            }
            // Only the soft copy needs offscreen filtering; the sharp bitmap
            // is already cached and must not acquire another raster surface.
            softText.shouldRasterize = true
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
    private var immersive = false
    private var immersiveCenterOffset: CGFloat = 0
    private var phoneAnchor: CGFloat?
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
    private var interludes: [PlaybackLyricsDocument.Interlude] = []
    private let introAccessibility = NSAccessibilityElement()
    private let creditsLayer = CATextLayer()
    private let creditsAccessibility = NSAccessibilityElement()
    private var frameLink: CADisplayLink?
    private lazy var frameTarget = LyricsFrameTarget(self)
    private var lastTimestamp: TimeInterval = 0
    private var frameMetrics = PlaybackLyricsFrameMetrics()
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
    private var lastScrollTimestamp = -TimeInterval.infinity
    private var lastMovingTimestamp = -TimeInterval.infinity
    private var immersiveBlurBlend: CGFloat = 1

    override var isFlipped: Bool { true }
    private var readingAnchor: CGFloat {
        if immersive {
            let anchorIndex = rows.indices.contains(positionedAnchor)
                ? positionedAnchor
                : interludes.first(where: { $0.anchor == positionedAnchor }).map(\.previousIndex)
            // Backing vocals unfold below the lead without lifting it
            // away from the artwork center. Standalone echoes center themselves.
            let height = anchorIndex.flatMap { index -> CGFloat? in
                guard rows.indices.contains(index) else { return nil }
                return document.cues[index].text.isEmpty ? rows[index].height : rows[index].compactHeight
            } ?? 0
            if let phoneAnchor {
                return min(bounds.height * phoneAnchor, max(16, bounds.height - height - 24))
            }
            // Keep tall transport controls from pushing the lead into the top fade.
            let offset = max(immersiveCenterOffset, -bounds.height * 0.115)
            return bounds.midY + offset - height / 2
        }
        let headerInset = min(max(topInset, 42), bounds.height * 0.20)
        return headerInset + (bounds.height - headerInset) * 0.025
    }
    private var firstVocalIndex: Int? {
        document.cues.firstIndex { !$0.text.isEmpty || !$0.subtitle.isEmpty }
    }
    private var lastVocalIndex: Int? {
        document.cues.lastIndex { !$0.text.isEmpty || !$0.subtitle.isEmpty }
    }
    private var introEnd: TimeInterval? {
        guard let index = firstVocalIndex, document.cues[index].time >= 1 else { return nil }
        return document.cues[index].time
    }
    private var introHandoff: TimeInterval? {
        guard let end = introEnd, let index = firstVocalIndex else { return nil }
        return index == 0 ? end - LyricsMotion.introLead : handoffStart(for: index)
    }
    private var hasIntroSpacer: Bool { introEnd != nil && firstVocalIndex == 0 }
    private var lyricFontScale: CGFloat {
        if phoneAnchor != nil { return 1 }
        return immersive ? 1.256 : 1
    }
    private var lyricFontSize: CGFloat { PlaybackLyricsTypography.fontSize(for: bounds.width) * lyricFontScale }
    private var lyricLayoutWidth: CGFloat { immersive ? min(bounds.width, 624) : bounds.width }
    private var introHeight: CGFloat { lyricFontSize * 1.3 + 26 }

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
        creditsLayer.name = "lyricsProductionCredits"
        creditsLayer.anchorPoint = .zero
        creditsLayer.isWrapped = true
        creditsLayer.isHidden = true
        layer?.addSublayer(creditsLayer)
        setAccessibilityElement(false)
        introAccessibility.setAccessibilityParent(self)
        introAccessibility.setAccessibilityRole(.staticText)
        introAccessibility.setAccessibilityLabel("前奏，等待歌词")
        creditsAccessibility.setAccessibilityParent(self)
        creditsAccessibility.setAccessibilityRole(.staticText)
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
                   isPlaying: Bool = false, immersive: Bool = false,
                   immersiveCenterOffset: CGFloat = 0, phoneAnchor: CGFloat? = nil) {
        let changedDocument = self.document != document
        let animatesAnnotations = changedDocument && self.isPresented && isPresented && !reduceMotion
            && !rows.isEmpty
            && self.document.showingAnnotations(translation: false, pronunciation: false)
                == document.showingAnnotations(translation: false, pronunciation: false)
        let previousRows = animatesAnnotations ? rows : []
        let changedScroll = self.scrollCue != scrollCue
        let changedCue = self.activeCue != activeCue || changedScroll
        let changedContrast = self.increasedContrast != increasedContrast
        let changedMotion = self.reduceMotion != reduceMotion
        let changedPlaying = self.isPlaying != isPlaying
        let changedPresentation = self.immersive != immersive || (self.phoneAnchor == nil) != (phoneAnchor == nil)
        let changedCenter = self.immersiveCenterOffset != immersiveCenterOffset || self.phoneAnchor != phoneAnchor
        let becamePresented = !self.isPresented && isPresented
        self.activeCue = activeCue
        self.scrollCue = scrollCue
        self.canSeek = canSeek
        self.reduceMotion = reduceMotion
        self.increasedContrast = increasedContrast
        self.seek = seek
        self.playbackTime = playbackTime
        self.isPlaying = isPlaying
        self.immersive = immersive
        self.immersiveCenterOffset = immersiveCenterOffset
        self.phoneAnchor = phoneAnchor
        if changedPresentation { layoutSize = .zero; needsLayout = true }
        self.isPresented = isPresented
        if changedDocument || becamePresented {
            snapAppearance = true
            lastScrollTimestamp = -TimeInterval.infinity
            lastMovingTimestamp = -TimeInterval.infinity
            immersiveBlurBlend = 1
        }
        if changedDocument {
            suspend()
            self.document = document
            interludes = document.interludes
            rows.filter { !animatesAnnotations || $0.layer.isHidden }
                .forEach { $0.layer.removeFromSuperlayer() }
            rows = document.cues.map { _ in Row() }
            rows.forEach { layer?.addSublayer($0.layer) }
            introIndicator.isHidden = true
            accessibleRows = document.cues.map { LyricsAccessibleCue(canvas: self, index: $0.id, text: [$0.text, $0.pronunciation, $0.translation, $0.subtitle, $0.backgroundPronunciation, $0.backgroundTranslation].filter { !$0.isEmpty }.joined(separator: "，")) }
            setAccessibilityChildren(accessibleRows)
            if !animatesAnnotations {
                manualOffset = 0
                displayedManualOffset = 0
                browsing = false
            }
            layoutSize = .zero
            needsLayout = true
        }
        if changedDocument || changedPresentation {
            for row in rows {
                row.softText.filters = CIFilter(name: "CIGaussianBlur",
                    parameters: [kCIInputRadiusKey: immersive ? 1.6 : 1.1]).map { [$0] }
            }
        }
        for (index, row) in accessibleRows.enumerated() {
            row.setAccessibilityEnabled(canSeek)
            row.setAccessibilityValue(index == activeCue ? "当前歌词" : "")
        }
        if !isPresented { suspend() }
        else if changedCue || changedContrast || changedDocument || becamePresented || changedMotion || changedPlaying || changedPresentation || changedCenter || !isPlaying {
            if becamePresented { browsing = false; manualOffset = 0; displayedManualOffset = 0 }
            if !browsing && (changedDocument || becamePresented || changedMotion || changedCenter
                            || (changedScroll && automaticAnchor(at: playbackTime()) != positionedAnchor)) {
                positionRows(animated: !changedDocument && !becamePresented && !changedCenter)
            }
            // Publish a complete layer tree before SwiftUI reveals the page.
            // A display-link tick can arrive after the inspector crossfade starts.
            layoutSubtreeIfNeeded()
            displayFrame(at: CACurrentMediaTime())
            if animatesAnnotations { animateAnnotationRows(from: previousRows) }
            startDisplayLink()
        }
    }

    private func animateAnnotationRows(from previousRows: [Row]) {
        let duration: CFTimeInterval = 0.26
        let timing = CAMediaTimingFunction(name: .easeInEaseOut)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (previous, current) in zip(previousRows, rows) {
            let outgoing = previous.layer
            let incoming = current.layer
            let wasVisible = outgoing.superlayer != nil
            let isVisible = !incoming.isHidden
            let initialY = outgoing.position.y
            let finalY = incoming.position.y

            func animate(_ target: CALayer, key: String, from: CGFloat, to: CGFloat) {
                let motion = CABasicAnimation(keyPath: key)
                motion.fromValue = from
                motion.toValue = to
                motion.duration = duration
                motion.timingFunction = timing
                target.add(motion, forKey: "lyricsAnnotations." + key)
            }

            func clip(_ target: CALayer, from: CGFloat, to: CGFloat) {
                let mask = CALayer()
                mask.anchorPoint = .zero
                mask.backgroundColor = NSColor.black.cgColor
                mask.bounds.size = CGSize(width: target.bounds.width + 48, height: to)
                mask.position.x = -24
                target.mask = mask
                animate(mask, key: "bounds.size.height", from: from, to: to)
            }

            if isVisible {
                animate(incoming, key: "position.y", from: wasVisible ? initialY : finalY, to: finalY)
                if current.height > previous.height {
                    clip(incoming, from: previous.height, to: current.height + 8)
                }
            }
            if wasVisible {
                outgoing.position.y = finalY
                animate(outgoing, key: "position.y", from: initialY, to: finalY)
                if previous.height > current.height {
                    clip(outgoing, from: previous.height + 8, to: current.height)
                }
                let opacity = outgoing.presentation()?.opacity ?? outgoing.opacity
                outgoing.opacity = 0
                animate(outgoing, key: "opacity", from: CGFloat(opacity), to: 0)
            }
        }
        let outgoingLayers = previousRows.map(\.layer)
        let incomingLayers = rows.map { ($0.layer, $0.layer.mask) }
        CATransaction.setCompletionBlock {
            MainActor.assumeIsolated {
                outgoingLayers.forEach { $0.removeFromSuperlayer() }
                for (layer, mask) in incomingLayers where layer.mask === mask {
                    layer.mask = nil
                }
            }
        }
        CATransaction.commit()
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
        let topFade = immersive ? min(12 / bounds.height, 0.025) : min(max(topInset, 42) / bounds.height, 0.20)
        edgeMask.locations = [0, NSNumber(value: Double(topFade)), 0.87, 1]
        if needsTextLayout {
            effectiveAppearance.performAsCurrentDrawingAppearance {
                let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
                introIndicator.configure(fontSize: lyricFontSize,
                    color: NSColor(srgbRed: dark ? 0.95 : 0.16, green: dark ? 0.95 : 0.16,
                                   blue: dark ? 0.95 : 0.16, alpha: 1))
                let paragraph = NSMutableParagraphStyle()
                paragraph.lineSpacing = 6
                // CATextLayer draws outside the view's current appearance.
                let creditsGray: CGFloat = immersive || dark
                    ? (increasedContrast ? 1 : 0.86)
                    : (increasedContrast ? 0.13 : 0.31)
                let creditsColor = NSColor(srgbRed: creditsGray, green: creditsGray, blue: creditsGray, alpha: 1)
                let credits = NSAttributedString(string: document.productionCredits.joined(separator: "\n"),
                    attributes: [.font: NSFont.systemFont(ofSize: 15, weight: .bold),
                                 .foregroundColor: creditsColor,
                                 .paragraphStyle: paragraph])
                creditsLayer.string = credits
                creditsLayer.contentsScale = scale
                let creditHeight = ceil(credits.boundingRect(with: CGSize(width: bounds.width - 48,
                    height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin, .usesFontLeading]).height)
                creditsLayer.bounds = CGRect(x: 0, y: 0, width: bounds.width - 48, height: creditHeight)
                creditsAccessibility.setAccessibilityLabel(credits.string)
                var top: CGFloat = 0
                for (index, row) in rows.enumerated() {
                    let cue = document.cues[index]
                    let visible = subtitleShouldReserveSpace(for: cue)
                    row.top = top
                    // A backing transition only changes its own ink. Keep the
                    // canvas stable and reuse all other rows' shaped lines.
                    if !preservingSubtitleMotion || visible != row.subtitleSpaceVisible {
                        row.subtitleSpaceVisible = visible
                        let text = cueText(document.cues[index], at: playbackTime(),
                                           revealSubtitle: subtitleShouldShow(for: document.cues[index]),
                                           reserveSubtitle: subtitleShouldReserveSpace(for: document.cues[index]))
                        let textLayout = LyricsTextLayout(text: text, width: lyricLayoutWidth - 48,
                                                          alignsRight: document.cues[index].alignsRight,
                                                          alignedPronunciation: row.textPreparation?.pronunciationRanges ?? [], balanceLead: immersive && phoneAnchor == nil)
                        let rendered = cueText(document.cues[index], at: document.cues[index].words.isEmpty ? nil : playbackTime(),
                                               revealSubtitle: subtitleShouldShow(for: document.cues[index]),
                                               reserveSubtitle: subtitleShouldReserveSpace(for: document.cues[index]),
                                               layout: textLayout, displayOpacity: increasedContrast ? 0.65 : 0.48)
                        row.height = textLayout.height
                        row.compactHeight = row.height
                        if visible, let prepared = row.textPreparation {
                            let lead = prepared.template.attributedSubstring(from:
                                NSRange(location: 0, length: NSMaxRange(prepared.annotationRange)))
                            row.compactHeight = LyricsTextLayout(text: lead, width: lyricLayoutWidth - 48, alignedPronunciation: prepared.pronunciationRanges, balanceLead: immersive && phoneAnchor == nil).height
                        }
                        row.layer.bounds = CGRect(x: 0, y: 0, width: lyricLayoutWidth - 48, height: row.height)
                        row.layer.anchorPoint = .zero
                        let glowPadding = ceil(lyricFontSize * 0.9)
                        for textLayer in [row.text, row.softText] {
                            textLayer.frame = row.layer.bounds.insetBy(dx: -glowPadding, dy: -glowPadding)
                            textLayer.drawingPadding = glowPadding
                            textLayer.contentsScale = scale
                            textLayer.rasterizationScale = scale
                            textLayer.lyricLayout = textLayout
                        }
                        row.setText(rendered)
                    }
                    row.subtitleRetracting = subtitleIsRetracting(cue, at: playbackTime())
                    let subtitleOnly = cue.text.isEmpty && !cue.subtitle.isEmpty
                    row.spacingHeight = subtitleOnly && !visible ? 0
                        : row.subtitleRetracting ? row.compactHeight : row.height
                    // A standalone backing vocal such as "(Ah)" has no main
                    // line. Once hidden, neither its canvas nor its row gap
                    // should leave an empty lyric slot between two verses.
                    let interludeBlank = interludes.contains { index > $0.previousIndex && index < $0.nextIndex }
                    if (!subtitleOnly || row.subtitleSpaceVisible) && !interludeBlank {
                        top += row.spacingHeight + (cue.leadsMainVocal ? LyricsMotion.subtitleGap : (phoneAnchor != nil ? 29 : (immersive ? 42 : LyricsMotion.rowGap)))
                    }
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
        return cue.words.map(\.end).max()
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

    private func subtitleEntranceStart(for cue: PlaybackLyricsDocument.Cue) -> TimeInterval {
        cue.id == 0 ? cue.time - LyricsMotion.handoffLead : handoffStart(for: cue.id)
    }

    private func subtitleRetractionStart(for cue: PlaybackLyricsDocument.Cue) -> TimeInterval? {
        // Keep the final lyric, including its parenthetical, in place.
        if cue.id == lastVocalIndex { return nil }
        if cue.id + 1 < document.cues.count {
            // Backing vocals may overlap the next lead vocal. Keep their
            // canvas and emphasis until their own timed performance finishes.
            let end = cue.words.filter(\.isSublyric).map(\.end).max() ?? 0
            return max(handoffStart(for: cue.id + 1), end)
        }
        return nil
    }

    private func subtitleIsRetracting(_ cue: PlaybackLyricsDocument.Cue, at time: Double) -> Bool {
        guard !cue.text.isEmpty, !cue.subtitle.isEmpty, let start = subtitleRetractionStart(for: cue)
            else { return false }
        return time >= start && time < start + LyricsMotion.subtitleReturn
    }

    private func subtitleShouldReserveSpace(for cue: PlaybackLyricsDocument.Cue) -> Bool {
        subtitleShouldShow(for: cue)
    }

    private func subtitleShouldShow(for cue: PlaybackLyricsDocument.Cue) -> Bool {
        guard !cue.subtitle.isEmpty, playbackTime() >= subtitleEntranceStart(for: cue) else { return false }
        return subtitleRetractionStart(for: cue).map {
            playbackTime() < $0 + LyricsMotion.subtitleReturn
        } ?? true
    }

    private func subtitleIsAnimating(for cue: PlaybackLyricsDocument.Cue, at time: TimeInterval) -> Bool {
        guard !cue.subtitle.isEmpty else { return false }
        let start = subtitleEntranceStart(for: cue)
        let entering = time >= start && time < start + LyricsMotion.subtitleEntrance
        let returning = subtitleRetractionStart(for: cue).map {
            time >= $0 && time < $0 + LyricsMotion.subtitleReturn
        } ?? false
        return entering || returning
    }

    private func handoffStart(for index: Int) -> TimeInterval {
        guard index > 0, document.cues.indices.contains(index) else { return 0 }
        // Use the same preparation lead even when the outgoing voice overlaps.
        let lead = introEnd != nil && index == firstVocalIndex ? LyricsMotion.introLead
            : (immersive && isPlaying && !reduceMotion ? 0.425 : LyricsMotion.handoffLead)
        let incoming = document.cues[index].time
        let interval = incoming - document.cues[index - 1].time
        return incoming - min(lead, max(0, interval * 0.65))
    }

    private func interlude(at time: TimeInterval) -> PlaybackLyricsDocument.Interlude? {
        interludes.first { time >= $0.start && time < handoffStart(for: $0.nextIndex) }
    }

    private func automaticAnchor(at time: TimeInterval) -> Int {
        if let gap = interlude(at: time) { return gap.anchor }
        if let gap = interludes.first(where: {
            time >= document.cues[$0.previousIndex].time && time < $0.start
        }) { return gap.previousIndex }
        if hasIntroSpacer, let handoff = introHandoff, time < handoff { return -1 }
        let centersCurrentCue = immersive && activeCue != nil && (!isPlaying || reduceMotion)
        let readingCue = centersCurrentCue ? activeCue : scrollCue
        var anchor = min(max(0, readingCue ?? 0), lastVocalIndex ?? max(0, rows.count - 1))
        // Early scroll publications must respect the selected handoff lead,
        // even when the next line's voice overlaps the previous line.
        if !centersCurrentCue {
            while anchor > 0 && time < handoffStart(for: anchor) { anchor -= 1 }
            while anchor + 1 <= (lastVocalIndex ?? rows.count - 1)
                && time >= handoffStart(for: anchor + 1) { anchor += 1 }
        }
        // Keep an overlapping backing line visible when both rows fit.
        // An outgoing lead alone must not delay the incoming reading row.
        if anchor > 0, rows.indices.contains(anchor), !browsing {
            let incoming = document.cues[anchor].time
            let bottom = rows[anchor].top + rows[anchor].height
            let available = bounds.height - readingAnchor - 20
            for i in stride(from: anchor - 1, through: 0, by: -1) {
                if bottom - rows[i].top > available { break }
                let cue = document.cues[i]
                guard !cue.subtitle.isEmpty else { continue }
                let end = rows[i].textPreparation?.subtitleEnd
                    ?? cue.words.filter(\.isSublyric).map(\.end).max() ?? cue.end ?? cue.time
                if end > incoming && time < end { anchor = i }
            }
        }
        return min(anchor, lastVocalIndex ?? anchor)
    }

    private func anchorTop(for index: Int) -> CGFloat {
        if index == -1 { return -introHeight }
        if let gap = interludes.first(where: { $0.anchor == index }) {
            return rows[gap.previousIndex].top
        }
        if rows.indices.contains(index) { return rows[index].top }
        // Invalid anchors retain the final row's reading position.
        return lastVocalIndex.map { rows[$0].top } ?? 0
    }

    private func rowTargetY(index: Int, anchorTop: CGFloat) -> CGFloat {
        let gap = interludes.first { $0.anchor == positionedAnchor }
        // Open one slot between the two vocal groups. Keep the incoming
        // voice within the viewport even in a short inspector.
        let retreat = gap.map { interval -> CGFloat in
            let next = rows[interval.nextIndex]
            let room = max(0, bounds.height - readingAnchor - next.top + anchorTop - next.height - 20)
            let lower = reduceMotion ? 0 : min(room, introHeight * 0.32)
            return index < interval.nextIndex ? introHeight - lower : -lower
        } ?? 0
        return readingAnchor + rows[index].top - anchorTop - retreat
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
        let entersInterlude = interludes.contains { $0.anchor == positionedAnchor }
        let leavesIntro = introEnd != nil && positionedAnchor == firstVocalIndex
            && previousAnchor < positionedAnchor
        let leavesInterlude = interludes.contains {
            $0.anchor == previousAnchor && $0.nextIndex == positionedAnchor
        }
        let followsWordTiming = animated && isPlaying && !browsing
            && (positionedAnchor == previousAnchor + 1 || leavesInterlude)
            && (leavesIntro || leavesInterlude || incomingTimed || outgoingEnd != nil || adjacent)
        let incomingTime = document.cues.indices.contains(positionedAnchor)
            ? document.cues[positionedAnchor].time : time
        let incomingLead = max(0, incomingTime - time)
        // Keep the preparation lead independent of the scroll duration.
        // The reading row settles before the voice; lower rows follow later.
        let outgoingStart = now + (adjacent || immersive ? max(0, handoffStart(for: positionedAnchor) - time)
            : max(0, incomingLead - (leavesIntro ? LyricsMotion.introLead : LyricsMotion.handoffLead)))
        // The reading row lands within the handoff; subsequent rows retain
        // the same travel time and settle in sequence instead of catching up.
        let travelDuration: Double
        if followsWordTiming, positionedAnchor > 0, !leavesInterlude, !leavesIntro {
            let available = incomingTime - handoffStart(for: positionedAnchor)
            travelDuration = min(LyricsMotion.rowTravelDuration, max(0.16, available + (immersive ? 0.10 : 0.015)))
        } else {
            travelDuration = LyricsMotion.rowTravelDuration
        }
        let outgoingHighlightEnd = outgoingStart
        let firstVisibleRow = rows.firstIndex { $0.y + $0.height > 0 } ?? 0
        for (index, row) in rows.enumerated() {
            row.fromY = row.y
            // Preserve the reading position below the titlebar while allowing
            // earlier rows to draw all the way to the window's actual edge.
            row.targetY = rowTargetY(index: index, anchorTop: anchorTop)
            let departing = index < positionedAnchor
            row.departing = departing
            // Advance following rows by 10 ms; keep the leading row at zero.
            // Every row retains the same curve and travel time.
            // Older rows can remain barely visible above the reading line.
            // They must not add another delay to the incoming row's arrival.
            let leadingRow = followsWordTiming ? max(firstVisibleRow, previousAnchor) : firstVisibleRow
            let ordinal = max(0, index - leadingRow)
            let delay = LyricsMotion.rowDelay(ordinal)
            // Rows that stay offscreen can settle immediately; a long song
            // must not build up seconds of invisible staggered animations.
            let crossesViewport = max(row.y + row.height, row.targetY + row.height) >= -4
                && min(row.y, row.targetY) <= bounds.height + 4
            let animates = animated && !reduceMotion && crossesViewport
            // Keep a visible soft transition even when the clock update
            // arrives just after the handoff boundary.
            row.referenceHandoff = followsWordTiming
            row.highlightUntil = followsWordTiming && index == previousAnchor ? outgoingHighlightEnd : 0
            if animates && followsWordTiming {
                // The first vocal starts with the dots' exit, without a delay
                // for the virtual spacer or an explicit blank intro row.
                let followOrdinal = (leavesIntro || leavesInterlude) ? max(0, index - positionedAnchor) : ordinal
                row.start = outgoingStart + LyricsMotion.rowDelay(followOrdinal)
                row.duration = travelDuration
            } else if animates && entersInterlude {
                row.start = now
                row.duration = LyricsMotion.rowTravelDuration
            } else {
                row.start = animates ? now + 0.07 + delay : now
                row.duration = animates ? 0.20 : 0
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
        link.preferredFrameRateRange = CAFrameRateRange(minimum: refreshRate,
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

    fileprivate func displayLinkedFrame(at timestamp: TimeInterval) {
        frameMetrics.record(at: CACurrentMediaTime())
        displayFrame(at: timestamp)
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
                || subtitleIsRetracting(document.cues[index], at: lyricTime) != rows[index].subtitleRetracting
        }) {
            let wasLaidOut = layoutSize != .zero
            let oldPositions = rows.map(\.y)
            preservingSubtitleMotion = true
            layoutSize = .zero
            needsLayout = true
            layoutSubtreeIfNeeded()
            preservingSubtitleMotion = false
            // Closing space and changing the reading anchor share this
            // frame, so the normal handoff below absorbs both into one roll.
            // When browsing, retarget only the geometry that actually changed.
            let anchor = anchorTop(for: positionedAnchor)
            for (index, row) in rows.enumerated() where wasLaidOut && index < oldPositions.count {
                let target = rowTargetY(index: index, anchorTop: anchor)
                guard row.targetY != target else { continue }
                row.fromY = oldPositions[index]
                row.y = oldPositions[index]
                row.targetY = target
                row.start = timestamp
                row.duration = reduceMotion ? 0 : (target > row.y ? LyricsMotion.subtitleEntrance : LyricsMotion.subtitleReturn)
                row.referenceHandoff = true
            }
            lastTimestamp = timestamp
        }
        if !browsing && automaticAnchor(at: lyricTime) != positionedAnchor {
            positionRows(animated: true, at: timestamp)
        }
        displayedManualOffset += (manualOffset - displayedManualOffset) * manualBlend
        let activeKaraokeRunning = isPlaying && activeCue.flatMap { completionTime(for: $0) }
            .map { lyricTime < $0 + (immersive ? 0.90 : 0.44) } == true
        // The scroll cue is published early. Keep ticking until its
        // preparation completes, even when the previous line ended in a gap.
        let awaitingCue = isPlaying && scrollCue.map {
            document.cues.indices.contains($0) && lyricTime < document.cues[$0].time
        } == true
        let currentInterlude = interlude(at: lyricTime)
        let waitingForIntro = introEnd.map { lyricTime < $0 } == true || currentInterlude != nil
        let subtitleAnimating = isPlaying && document.cues.contains { subtitleIsAnimating(for: $0, at: lyricTime) }
        var moving = (isPlaying && !browsing && (activeCue ?? -1) > positionedAnchor)
            || abs(manualOffset - displayedManualOffset) > 0.1 || activeKaraokeRunning || awaitingCue
            || subtitleAnimating
            || (isPlaying && waitingForIntro && !browsing)
        if !moving { displayedManualOffset = manualOffset }
        if immersive {
            if dragged || timestamp - lastScrollTimestamp < 0.25
                || (browsing && abs(manualOffset - displayedManualOffset) > 0.1) {
                immersiveBlurBlend = 0
                lastMovingTimestamp = timestamp
            } else {
                immersiveBlurBlend = reduceMotion ? 1
                    : CGFloat(min(1, max(0, (timestamp - lastMovingTimestamp - 0.18) / 0.25)))
            }
            if immersiveBlurBlend < 1 { moving = true }
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (index, row) in rows.enumerated() {
            let progress = row.duration == 0 ? 1 : min(1, max(0, (timestamp - row.start) / row.duration))
            // Ease both ends, including when subtitle layout retargets a row.
            let eased = LyricsMotion.roll(progress)
            row.y = row.fromY + (row.targetY - row.fromY) * eased
            if progress < 1 && row.fromY != row.targetY { moving = true }
            let y = row.y + displayedManualOffset
            let hidden = y + row.height < -4 || y > bounds.height + 4
            if hidden && !snapAppearance {
                if !row.layer.isHidden { row.layer.isHidden = true }
                row.needsTextRefresh = true
                row.hoverActive = false
                continue
            }
            let entering = row.duration == 0 || timestamp >= row.start + row.duration * 0.10
            let hovered = pointerLocation.map {
                bounds.contains($0) && CGRect(x: 24, y: row.y + displayedManualOffset,
                    width: bounds.width - 48, height: row.height).contains($0)
            } ?? false
            let cue = document.cues[index]
            let waitingForVoice = isPlaying && cue.words.isEmpty
                && closelyFollowsPreviousCue(index) && lyricTime < cue.time
            // Keep the outgoing singer clear through an explicitly timed overlap.
            let singing = cue.words.isEmpty
                ? cue.time <= lyricTime && lyricTime < (cue.end ?? cue.time)
                : cue.words.contains { lyricTime >= $0.start && lyricTime < $0.end }
            let highlightIndex = !browsing ? positionedAnchor : activeCue
            let previewing = immersive && isPlaying && !browsing && !reduceMotion
                && index == positionedAnchor + 1 && lyricTime >= handoffStart(for: index) - 0.10
            // Release the outgoing lead as focus moves. Keep a genuine
            // overlapping voice readable until its independent ending.
            let outgoing = immersive && isPlaying && !browsing && !reduceMotion
                && index + 1 < document.cues.count && index <= positionedAnchor
                && lyricTime >= handoffStart(for: index + 1) - 0.10
            let overlaps = outgoing && (cue.vocalEnd ?? cue.time) > document.cues[index + 1].time
            let focusedVoice = singing && (!outgoing || overlaps)
            let highlighted = previewing || (index == highlightIndex && index >= positionedAnchor
                               && (entering || !cue.words.isEmpty) && !waitingForVoice)
                || (isPlaying && currentInterlude == nil && index == activeCue && index >= positionedAnchor
                    && !cue.words.isEmpty && lyricTime >= cue.time)
                || focusedVoice || hovered || (row.targetOpacity == 1 && timestamp < row.highlightUntil)
            let finishing = row.karaokeActive && lyricTime >= cue.time
                && lyricTime < (cue.words.map(\.end).max() ?? cue.time) + (immersive ? 0.90 : 0.44)
            let preparationStart = lineGlowStart(for: cue)
            let preparing = lyricTime >= preparationStart
                && lyricTime < preparationStart + LyricsMotion.glowPreparation + LyricsMotion.glowFadeOut
            let upcoming = lyricTime < cue.time
            let restingOpacity: CGFloat = immersive
                ? (upcoming ? (increasedContrast ? 0.55 : 0.34) : (increasedContrast ? 0.65 : 0.36))
                : increasedContrast ? 0.65 : !cue.words.isEmpty ? 0.48
                : max(0.2, 0.46 - CGFloat(max(1, abs(index - (activeCue ?? 0)))) * 0.06)
            let desiredOpacity: CGFloat = outgoing && !overlaps && !hovered
                ? restingOpacity : (highlighted ? 1 : restingOpacity)
            if snapAppearance || reduceMotion {
                row.opacity = desiredOpacity
                row.targetOpacity = desiredOpacity
                row.opacityDuration = 0
            } else {
                if row.targetOpacity != desiredOpacity {
                    row.fromOpacity = row.opacity
                    row.targetOpacity = desiredOpacity
                    row.opacityStart = row.referenceHandoff ? max(timestamp, row.start) : timestamp
                    let enteringFocus = desiredOpacity > row.opacity
                    if immersive && row.referenceHandoff {
                        row.opacityDuration = enteringFocus ? 0.22 : 0.20
                    } else if row.referenceHandoff {
                        row.opacityDuration = min(row.duration, enteringFocus ? 0.32 : 0.38)
                    } else {
                        row.opacityDuration = enteringFocus ? 0.24 : 0.34
                    }
                }
                let fade = row.opacityDuration == 0 ? 1
                    : min(1, max(0, (timestamp - row.opacityStart) / row.opacityDuration))
                let blend = fade * fade * (3 - 2 * fade)
                row.opacity = row.fromOpacity + (desiredOpacity - row.fromOpacity) * blend
                if fade < 1 { moving = true }
            }
            if row.highlightUntil > timestamp || (progress < 1 && row.referenceHandoff) { moving = true }
            if (!cue.words.isEmpty && (index == activeCue || index == scrollCue || singing || finishing
                                      || row.opacity != desiredOpacity)) || preparing
                || hovered || row.hoverActive || row.needsTextRefresh
                || subtitleIsAnimating(for: cue, at: lyricTime) {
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
                if (singing || finishing || preparing) && isPlaying { moving = true }
            } else if row.karaokeActive {
                let normal = cueText(cue, at: lyricTime,
                                     revealSubtitle: subtitleShouldShow(for: cue),
                                     reserveSubtitle: subtitleShouldReserveSpace(for: cue), layout: row.text.lyricLayout,
                                     displayOpacity: row.opacity)
                row.setText(normal)
                row.karaokeActive = false
            }
            row.needsTextRefresh = false
            row.hoverActive = hovered
            let rightOffset = document.cues[index].alignsRight ? bounds.width - lyricLayoutWidth : 0
            let position = CGPoint(x: 24 + rightOffset, y: y)
            if row.layer.position != position { row.layer.position = position }
            if row.layer.opacity != Float(row.opacity) { row.layer.opacity = Float(row.opacity) }
            if row.layer.isHidden != hidden { row.layer.isHidden = hidden }
            let upperSoftness = min(1, max(0, (readingAnchor - y - row.height) / max(1, readingAnchor)))
            let lowerSoftness = min(1, max(0, (y - bounds.height * 0.40) / max(1, bounds.height * 0.50)))
            let softness: CGFloat
            if immersive {
                // Keep every row sharp while scrolling; once settled, soften
                // previous and upcoming lines while leaving the sung line sharp.
                let focus = min(1, max(0, (row.opacity - restingOpacity) / (1 - restingOpacity)))
                softness = increasedContrast || reduceMotion || hovered || focusedVoice ? 0 : immersiveBlurBlend * (1 - focus) * (upcoming ? 0.64 : 1)
            } else {
                softness = browsing || hovered || singing || increasedContrast || reduceMotion ? 0 : max(upperSoftness, lowerSoftness)
            }
            if row.text.opacity != Float(1 - softness) { row.text.opacity = Float(1 - softness) }
            if row.softText.opacity != Float(softness) { row.softText.opacity = Float(softness) }
            let placeholder = (introEnd != nil && index < (firstVocalIndex ?? 0))
                || index > (lastVocalIndex ?? index)
                || interludes.contains { index > $0.previousIndex && index < $0.nextIndex }
            let hideSharp = placeholder || softness == 1
            let hideSoft = placeholder || softness == 0
            if row.text.isHidden != hideSharp { row.text.isHidden = hideSharp }
            if row.softText.isHidden != hideSoft { row.softText.isHidden = hideSoft }
            if !hidden && !placeholder { row.renderer.prepare() }
        }
        let creditsWereHidden = creditsLayer.isHidden
        if let index = lastVocalIndex, !document.productionCredits.isEmpty {
            let last = rows[index]
            creditsLayer.position = CGPoint(x: 24, y: last.y + displayedManualOffset + last.height + 36)
            creditsLayer.isHidden = false
            if let window {
                creditsAccessibility.setAccessibilityFrame(window.convertToScreen(convert(creditsLayer.frame, to: nil)))
            }
        } else { creditsLayer.isHidden = true }
        let showingIntro = introHandoff.map { lyricTime < $0 } == true
        let introVisible = (showingIntro || currentInterlude != nil) && !browsing && !rows.isEmpty
        if introVisible {
            let gap = currentInterlude
            let row = rows[gap?.nextIndex ?? 0]
            let rowPosition = row.y + displayedManualOffset - (gap != nil || hasIntroSpacer ? introHeight : 0)
            introIndicator.position = CGPoint(x: 24,
                y: phoneAnchor != nil && gap == nil && positionedAnchor == -1
                    ? readingAnchor : rowPosition)
            introIndicator.update(time: lyricTime,
                start: gap?.start ?? (hasIntroSpacer ? 0 : (document.cues.first?.time ?? 0)),
                end: gap?.end ?? introEnd ?? 0,
                handoff: gap.map { handoffStart(for: $0.nextIndex) } ?? introHandoff,
                reduceMotion: reduceMotion, increasedContrast: increasedContrast)
            introAccessibility.setAccessibilityLabel(gap == nil ? "前奏，等待歌词" : "间奏，等待歌词")
            if let window {
                introAccessibility.setAccessibilityFrame(window.convertToScreen(
                    convert(introIndicator.frame, to: nil)))
            }
        }
        let introVisibilityChanged = introIndicator.isHidden == introVisible
        if introVisibilityChanged {
            introIndicator.isHidden = !introVisible
        }
        if introVisibilityChanged || creditsWereHidden != creditsLayer.isHidden || snapAppearance {
            var children: [Any] = accessibleRows
            if introVisible { children.insert(introAccessibility, at: 0) }
            if !creditsLayer.isHidden { children.append(creditsAccessibility) }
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
        let fontSize = lyricFontSize
        let preparation: PlaybackLyricsTextPreparation
        if let cached = rows[cue.id].textPreparation, cached.width == lyricLayoutWidth,
           cached.fontScale == lyricFontScale {
            preparation = cached
        } else {
            preparation = PlaybackLyricsTextPreparation(cue: cue, width: lyricLayoutWidth,
                                                        subtitleGap: LyricsMotion.subtitleGap, fontScale: lyricFontScale,
                                                        immersive: immersive)
            rows[cue.id].textPreparation = preparation
        }
        let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let gray: CGFloat = immersive ? 1 : dark ? 0.95 : 0.16
        let bright = NSColor(srgbRed: gray, green: gray, blue: gray, alpha: 1)
        // Compensate the row fade so unsung glyphs keep their resting brightness.
        let dimOpacity: CGFloat = increasedContrast ? 0.65 : 0.48
        let dim = bright.withAlphaComponent(immersive ? (increasedContrast ? 0.62 : 0.40)
            : min(1, dimOpacity / max(0.01, displayOpacity)))
        let mainText = preparation.mainText
        let showSubtitle = !cue.subtitle.isEmpty
            && (revealSubtitle ?? (time.map { $0 >= cue.time } == true))
        let subtitleRange = preparation.subtitleRange
        let includesSubtitle = !cue.subtitle.isEmpty && (showSubtitle || reserveSubtitle)
        let annotatedLength = NSMaxRange(preparation.annotationRange)
        let length = includesSubtitle ? preparation.template.length : annotatedLength
        let result = NSMutableAttributedString(attributedString:
            preparation.template.attributedSubstring(from: NSRange(location: 0, length: length)))
        result.addAttribute(.foregroundColor, value: preparation.mainPhrases.isEmpty ? bright : dim,
                            range: NSRange(location: 0, length: preparation.mainLength))
        result.addAttribute(.foregroundColor, value: bright.withAlphaComponent(immersive ? 0.77 : 0.62),
                            range: preparation.annotationRange)
        for range in preparation.pronunciationRanges {
            result.addAttribute(.foregroundColor, value: bright.withAlphaComponent(immersive ? 0.77 : 0.62),
                                range: range)
        }
        if includesSubtitle {
            result.addAttribute(.foregroundColor,
                value: showSubtitle ? bright.withAlphaComponent(0.38) : NSColor.clear,
                range: NSRange(location: annotatedLength, length: length - annotatedLength))
        }
        guard let time else { return result }
        func eased(_ value: Double) -> CGFloat {
            let t = CGFloat(min(1, max(0, value)))
            return t * t * (3 - 2 * t)
        }

        // Both main and parenthetical lyrics use the same shaping, brush and
        // phrase-driven motion. Only their size, brightness and return differ.
        func animate(_ phrases: [PlaybackLyricsTextPreparation.Phrase],
                     dim: NSColor, bright: NSColor, returnAmount: CGFloat,
                     retract: CGFloat = 0) {
            func advance(_ range: NSRange) -> Double {
                Double(layout?.advance(in: range) ?? CGFloat(range.length))
            }
            var sustained: [PlaybackLyricsTextPreparation.Phrase] = []
            for phrase in phrases {
                let start = phrase.start
                let duration = max(0.001, phrase.end - start)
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
                for character in phrase.characters {
                    let location = character.location
                    let prefix = advance(NSRange(location: phrase.range.location,
                        length: location - phrase.range.location)) / width
                    // Carry the rise across the following phrase's entrance.
                    // A broad wave and zero acceleration at either end keep
                    // short consecutive words from becoming separate impulses.
                    let onset = start + min(0.18, duration * 0.20) * prefix
                    let riseDuration = immersive ? 0.44 + min(0.38, duration * 0.36)
                        : max(0.36, min(0.85, duration * 1.04))
                    let phase = min(1, max(0, (time - onset) / riseDuration))
                    let rise = eased(phase)
                    result.addAttribute(.baselineOffset,
                        value: reduceMotion ? 0 : LyricsMotion.rise * rise * returnAmount + retract,
                        range: character)
                }
                if phrase.sustained { sustained.append(phrase) }
            }
            for word in sustained {
                let wordDuration = max(0.001, word.end - word.start)
                func softened(_ value: Double) -> CGFloat {
                    let t = CGFloat(min(1, max(0, value)))
                    return t * t * t * (10 + t * (-15 + 6 * t))
                }
                let phraseSize = (result.attribute(.font, at: word.range.location, effectiveRange: nil)
                    as? NSFont)?.pointSize ?? fontSize
                // Short words held over several beats form a traveling crest.
                // Longer, rapidly articulated words retain the ordinary lift.
                // Punctuation follows the wave, but doesn't consume a sung syllable.
                let letters = word.characters.filter {
                    (result.string as NSString).substring(with: $0).rangeOfCharacter(from: .letters) != nil
                }.count
                let density = wordDuration / Double(max(1, letters))
                // Carry the short held-word motion across the two-second
                // timing boundary. Ease into the extended sustain gradually.
                let compact = 1 - eased((wordDuration - 2.60) / 0.40)
                // Playback time already includes the presentation advance. Never
                // move an unsung word, even when the previous line overlaps it.
                let accent = word.parts.first?.word.isSublyric == true ? 0
                    : compact * eased((density - 0.22) / 0.12)
                let travel = min(0.65, wordDuration * 0.32)
                let amplitude = min(immersive ? 2.35 : 1.65, phraseSize * 0.06)
                // Equal character clocks span the lexical word, even when
                // TTML splits it into syllables with very different lengths.
                // Identical curves carry the lift left to right; each
                // character holds its final height after the note ends.
                let cadence = wordDuration / Double(word.characters.count + 1)
                let motionDuration = cadence * 2 + LyricsMotion.glowTail
                let floatApproach = motionDuration * 0.78
                for (index, character) in word.characters.enumerated() {
                    let onset = word.start + cadence * Double(index)
                    let floatPhase = min(1, max(0, (time - onset) / floatApproach))
                    let floatRise = softened(floatPhase)
                    var depth: CGFloat
                    if floatPhase < 0.5 {
                        depth = 2 * softened(floatPhase * 2)
                    } else {
                        // Settle at the same 1.3 pt displacement as an
                        // ordinary lyric's completed rise.
                        depth = 2 - (2 - LyricsMotion.rise) * softened((floatPhase - 0.5) * 2)
                    }
                    // Release perspective after the held note, while retaining
                    // the ordinary completed baseline rise. Otherwise finished
                    // words remain permanently enlarged throughout the song.
                    let releaseStart = max(word.end, onset + floatApproach)
                    depth *= 1 - eased((time - releaseStart) / LyricsMotion.glowTail)
                    // The glyph expands around its baseline. Ease out before
                    // the end of the note so it never snaps back at handoff.
                    let release = eased((word.end - time) / min(0.52, wordDuration * 0.24))
                    let delay = Double(index) * travel / Double(max(1, word.characters.count - 1))
                    let phase = (time - word.start - delay) / wordDuration
                    let crest = eased(phase / 0.52) * (1 - eased((phase - 0.52) / 0.40))
                    let expansion = 0.064 * accent * crest + (1 - accent) * 0.032 * depth
                    let perspective: CGFloat = reduceMotion ? 1 : 1 + expansion * release * returnAmount
                    let ordinary = LyricsMotion.rise * floatRise
                    let emphasized = LyricsMotion.rise * eased(phase / 0.30) + amplitude * crest
                    let animatedLift = ordinary + accent * (emphasized - ordinary)
                    let lift = animatedLift * release + LyricsMotion.rise * (1 - release)
                    result.addAttributes([
                        .lyricsEmphasis: perspective,
                        .lyricsEmphasisRange: NSValue(range: character),
                        .lyricsDepth: reduceMotion ? 0 : depth,
                        .baselineOffset: reduceMotion ? 0
                            : lift * returnAmount + retract,
                        .lyricsHorizontalOffset: 0
                    ], range: character)
                }
                // In the short hold the diffuse light peaks near the first
                // letter's apex, and is gone by the trailing punctuation.
                let onset = word.start
                let peak = word.start + wordDuration * 0.42
                let end = word.end + LyricsMotion.glowTail * (1 - accent)
                if time > onset && time < end {
                    let phase = time < peak ? (time - onset) / (peak - onset)
                        : (end - time) / (end - peak)
                    let depth = eased(phase)
                    let strength = depth * depth * (0.76 + 0.24 * depth)
                    let glow = NSShadow()
                    glow.shadowColor = bright.withAlphaComponent(LyricsMotion.glowOpacity * strength)
                    glow.shadowOffset = CGSize(width: 0, height: LyricsMotion.glowLift)
                    glow.shadowBlurRadius = LyricsMotion.glowRadius
                    result.addAttribute(.shadow, value: glow, range: word.range)
                    if !increasedContrast {
                        let bloom = NSShadow()
                        bloom.shadowColor = bright.withAlphaComponent(LyricsMotion.bloomOpacity
                            * strength * (immersive || dark ? 1 : 0.45))
                        bloom.shadowOffset = .zero
                        bloom.shadowBlurRadius = phraseSize * (0.48 + 0.06 * depth)
                        result.addAttribute(.lyricsBloom, value: bloom, range: word.range)
                    }
                }
            }
        }
        animate(preparation.mainPhrases,
                dim: dim, bright: bright, returnAmount: 1)
        animate(preparation.pronunciationPhrases,
                dim: bright.withAlphaComponent(immersive ? 0.77 : 0.62),
                bright: bright, returnAmount: 1)
        // Untimed LRC has no character motion; begin its halo at the voice.
        // Timed words own their bloom, with no advance whole-line glow.
        let preparationStart = lineGlowStart(for: cue)
        let onsetGlow = min(eased((time - preparationStart) / LyricsMotion.glowPreparation),
                              1 - eased((time - preparationStart - LyricsMotion.glowPreparation)
                                         / LyricsMotion.glowFadeOut))
        if cue.words.isEmpty, onsetGlow > 0, !cue.text.isEmpty {
            let full = NSRange(location: 0, length: mainText.utf16.count)
            let alpha = LyricsMotion.lineGlowOpacity * onsetGlow / max(0.01, displayOpacity)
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
            let retract = subtitleRetractionStart(for: cue).map {
                eased((time - $0) / LyricsMotion.subtitleReturn)
            } ?? 0
            let entrance = reduceMotion ? 1
                : eased((time - subtitleEntranceStart(for: cue)) / LyricsMotion.subtitleEntrance)
            let subtitleLine = layout?.lines.first { NSLocationInRange(subtitleRange.location, $0.range) }
            let mainLine = layout?.lines.last { $0.range.location < mainText.utf16.count }
            let subtitleAbove = cue.leadsMainVocal
            let slideDistance = subtitleLine.flatMap { subtitleLine in
                mainLine.map { subtitleLine.baseline - $0.baseline }
            } ?? (fontSize + LyricsMotion.subtitleGap)
            // Enter from the lead and retract toward it on either side.
            let entranceOffset = min(slideDistance, fontSize * 0.24) * (1 - entrance)
            let returnOffset = min(slideDistance, fontSize * 0.24) * retract
            let direction: CGFloat = subtitleAbove ? -1 : 1
            let offset = direction * (entranceOffset * (1 - retract) + returnOffset)
            let visibility = entrance * (1 - retract)
            let subtitleDim = bright.withAlphaComponent((immersive ? (increasedContrast ? 0.54 : 0.32) : 0.38) * visibility)
            let subtitleBright = bright.withAlphaComponent((immersive ? 0.94 : 0.72) * visibility)
            let backgroundRange = NSRange(location: subtitleRange.location, length: result.length - subtitleRange.location)
            result.addAttribute(.foregroundColor, value: subtitleDim, range: backgroundRange)
            result.addAttribute(.baselineOffset,
                value: reduceMotion ? 0 : offset, range: backgroundRange)
            animate(preparation.backgroundPronunciationPhrases,
                    dim: subtitleDim, bright: subtitleBright, returnAmount: 1 - retract,
                    retract: offset)
            animate(preparation.subtitlePhrases,
                    dim: subtitleDim, bright: subtitleBright, returnAmount: 1 - retract,
                    retract: offset)
        }
        return result
    }

    private func clampedOffset(_ proposed: CGFloat) -> CGFloat {
        guard let last = rows.last else { return 0 }
        let anchorTop = anchorTop(for: positionedAnchor)
        let footer = document.productionCredits.isEmpty ? 0 : last.height + 36 + creditsLayer.bounds.height
        return min(anchorTop + (hasIntroSpacer ? introHeight : 0), max(anchorTop - last.top - footer, proposed))
    }

    func scroll(by delta: CGFloat) {
        guard delta.isFinite, delta != 0 else { return }
        lastScrollTimestamp = CACurrentMediaTime()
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
