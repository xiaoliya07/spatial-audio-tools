import AppKit
import CoreImage
import QuartzCore
import SwiftUI

enum PlaybackLyricsTypography {
    static func fontSize(for width: CGFloat) -> CGFloat { min(38, max(28, width * 0.108)) }
}

/// SwiftUI supplies discrete cue changes; native events and cached text layers
/// handle scrolling and the 60 Hz stagger without republishing the audio clock.
struct PlaybackLyricsSurface: NSViewRepresentable {
    let document: PlaybackLyricsDocument
    let activeCue: Int?
    let scrollCue: Int?
    let canSeek: Bool
    let isPresented: Bool
    let reduceMotion: Bool
    let increasedContrast: Bool
    let seek: (Double) -> Void

    func makeNSView(context: Context) -> PlaybackLyricsCanvas { PlaybackLyricsCanvas() }

    func updateNSView(_ view: PlaybackLyricsCanvas, context: Context) {
        view.configure(document: document, activeCue: activeCue, scrollCue: scrollCue,
            canSeek: canSeek, isPresented: isPresented, reduceMotion: reduceMotion,
            increasedContrast: increasedContrast, seek: seek)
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
        let text = CATextLayer()
        let softText = CATextLayer()
        var top: CGFloat = 0
        var height: CGFloat = 0
        var y: CGFloat = 0
        var fromY: CGFloat = 0
        var targetY: CGFloat = 0
        var start: TimeInterval = 0
        var duration: TimeInterval = 0
        var departing = false
        var opacity: CGFloat = 0.4

        init() {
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
    private var reduceMotion = false
    private var increasedContrast = false
    private var seek: (Double) -> Void = { _ in }
    private var layoutSize = CGSize.zero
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

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
        edgeMask.colors = [NSColor.clear.cgColor, NSColor.black.cgColor,
                           NSColor.black.cgColor, NSColor.clear.cgColor]
        edgeMask.locations = [0, 0.06, 0.87, 1]
        edgeMask.startPoint = CGPoint(x: 0.5, y: 0)
        edgeMask.endPoint = CGPoint(x: 0.5, y: 1)
        layer?.mask = edgeMask
        setAccessibilityElement(false)
    }
    convenience init() { self.init(frame: .zero) }
    required init?(coder: NSCoder) { fatalError("Use init(frame:)") }

    func configure(document: PlaybackLyricsDocument, activeCue: Int?, scrollCue: Int?,
                   canSeek: Bool, isPresented: Bool, reduceMotion: Bool,
                   increasedContrast: Bool, seek: @escaping (Double) -> Void) {
        let changedDocument = self.document != document
        let changedScroll = self.scrollCue != scrollCue
        let changedCue = self.activeCue != activeCue || changedScroll
        let changedContrast = self.increasedContrast != increasedContrast
        let changedMotion = self.reduceMotion != reduceMotion
        let becamePresented = !self.isPresented && isPresented
        self.activeCue = activeCue
        self.scrollCue = scrollCue
        self.canSeek = canSeek
        self.reduceMotion = reduceMotion
        self.increasedContrast = increasedContrast
        self.seek = seek
        self.isPresented = isPresented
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
        else if changedCue || changedContrast || changedDocument || becamePresented || changedMotion {
            if becamePresented { browsing = false; manualOffset = 0; displayedManualOffset = 0 }
            if !browsing && (changedScroll || changedDocument || becamePresented || changedMotion) {
                positionRows(animated: !changedDocument && !becamePresented)
            }
            startDisplayLink()
        }
    }

    override func layout() {
        super.layout()
        let nextScale = window?.backingScaleFactor ?? 2
        guard bounds.size != layoutSize || scale != nextScale else { return }
        let needsTextLayout = bounds.width != layoutSize.width || scale != nextScale
        layoutSize = bounds.size
        scale = nextScale
        guard bounds.width > 48, bounds.height > 0 else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        edgeMask.frame = bounds
        let font = NSFont.systemFont(ofSize: PlaybackLyricsTypography.fontSize(for: bounds.width), weight: .bold)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 2
        paragraph.lineBreakMode = .byWordWrapping
        if needsTextLayout {
            effectiveAppearance.performAsCurrentDrawingAppearance {
                var top: CGFloat = 0
                let attributes: [NSAttributedString.Key: Any] = [
                    .font: font, .foregroundColor: NSColor.labelColor.usingColorSpace(.deviceRGB) ?? NSColor.labelColor,
                    .paragraphStyle: paragraph
                ]
                for (index, row) in rows.enumerated() {
                    let text = NSAttributedString(string: document.cues[index].text.isEmpty ? "•••" : document.cues[index].text,
                                                  attributes: attributes)
                    row.top = top
                    row.height = ceil(text.boundingRect(with: CGSize(width: bounds.width - 48, height: .greatestFiniteMagnitude),
                        options: [.usesLineFragmentOrigin, .usesFontLeading]).height) + 3
                    row.layer.bounds = CGRect(x: 0, y: 0, width: bounds.width - 48, height: row.height)
                    row.layer.anchorPoint = .zero
                    for textLayer in [row.text, row.softText] {
                        textLayer.frame = row.layer.bounds
                        textLayer.contentsScale = scale
                        textLayer.rasterizationScale = scale
                        textLayer.string = text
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
            row.targetY = bounds.height * 0.045 + row.top - anchorTop
            let departing = index < positionedAnchor
            row.departing = departing
            let delay = departing ? 0 : min(0.035 + Double(max(0, index - positionedAnchor - 1)) * 0.025, 0.18)
            row.start = now + delay
            let duration = departing ? 0.50 : index == positionedAnchor ? 0.28 : max(0.26, 0.42 - delay * 0.30)
            // Finished lines move immediately with a fast ease-out. Incoming
            // lyrics keep their stagger, while outgoing lines never wait or snap.
            row.duration = animated && !reduceMotion ? duration : 0
            if row.duration == 0 { row.y = row.targetY }
        }
        startDisplayLink()
    }

    private func startDisplayLink() {
        guard isPresented, window != nil, !visibleRect.isEmpty, frameLink == nil else { return }
        lastTimestamp = 0
        let link = displayLink(target: frameTarget, selector: #selector(LyricsFrameTarget.tick(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 60, preferred: 60)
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
        guard isPresented, window != nil else { suspend(); return }
        let dt = min(0.1, max(0.001, lastTimestamp == 0 ? 1 / 60 : timestamp - lastTimestamp))
        lastTimestamp = timestamp
        let manualBlend = reduceMotion ? 1 : 1 - exp(-dt / 0.025)
        displayedManualOffset += (manualOffset - displayedManualOffset) * manualBlend
        var moving = abs(manualOffset - displayedManualOffset) > 0.1
        if !moving { displayedManualOffset = manualOffset }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (index, row) in rows.enumerated() {
            let progress = row.duration == 0 ? 1 : min(1, max(0, (timestamp - row.start) / row.duration))
            let eased = row.departing ? 1 - pow(1 - progress, 3) : progress * progress * (3 - 2 * progress)
            row.y = row.fromY + (row.targetY - row.fromY) * eased
            if progress < 1 && row.fromY != row.targetY { moving = true }
            let desiredOpacity: CGFloat = index == activeCue && scrollCue == activeCue ? 1
                : increasedContrast ? 0.65 : max(0.2, 0.46 - CGFloat(abs(index - (activeCue ?? 0))) * 0.06)
            let fadeTime = index < (scrollCue ?? 0) ? 0.025 : 0.065
            row.opacity += (desiredOpacity - row.opacity) * (reduceMotion ? 1 : 1 - exp(-dt / fadeTime))
            if abs(desiredOpacity - row.opacity) > 0.001 { moving = true }
            let y = row.y + displayedManualOffset
            row.layer.position = CGPoint(x: 24, y: y)
            row.layer.opacity = Float(row.opacity)
            row.layer.isHidden = y + row.height < -4 || y > bounds.height + 4
            let softness = increasedContrast ? 0 : min(1, max(0, (y - bounds.height * 0.40) / max(1, bounds.height * 0.50)))
            row.text.opacity = Float(1 - softness)
            row.softText.opacity = Float(softness)
        }
        CATransaction.commit()
        if !moving { frameLink?.invalidate(); frameLink = nil; lastTimestamp = 0 }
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
        mouseDownPoint = point
        mouseDownOffset = manualOffset
        pressedCue = cue(at: point)
        dragged = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = mouseDownPoint else { return }
        let distance = convert(event.locationInWindow, from: nil).y - start.y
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
