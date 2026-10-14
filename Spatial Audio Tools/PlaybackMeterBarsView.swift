import AppKit
import QuartzCore
import SwiftUI

/// Only this small consumer observes audio samples. Controls and page layout
/// remain SwiftUI, while all bars in a card share one retained drawing surface.
struct PlaybackMeterBarsView: View {
    @ObservedObject var state: PlaybackMeterState
    let names: [String]
    let enabled: [Bool]
    let matches: Bool
    let device: Bool
    let meterHeight: CGFloat
    let animates: Bool

    var body: some View {
        PlaybackMeterBarsSurface(names: names,
            levels: matches ? (device ? state.outputLevels : state.levels) : [],
            peaks: matches ? (device ? state.outputHeldPeaks : state.heldPeaks) : [],
            alarms: matches ? (device ? state.outputAlarms : state.alarms) : [],
            enabled: enabled, device: device, meterHeight: meterHeight, animates: animates)
            .frame(width: CGFloat(names.count) * 36 - 4, height: meterHeight + 32)
    }
}

private struct PlaybackMeterBarsSurface: NSViewRepresentable {
    let names: [String]
    let levels: [Float]
    let peaks: [Float]
    let alarms: Set<Int>
    let enabled: [Bool]
    let device: Bool
    let meterHeight: CGFloat
    let animates: Bool

    func makeNSView(context: Context) -> PlaybackMeterBarsCanvas { PlaybackMeterBarsCanvas() }
    func updateNSView(_ view: PlaybackMeterBarsCanvas, context: Context) {
        view.update(names: names, levels: levels, peaks: peaks, alarms: alarms,
                    enabled: enabled, device: device, meterHeight: meterHeight, animates: animates)
    }
    static func dismantleNSView(_ view: PlaybackMeterBarsCanvas, coordinator: ()) { view.stopDisplayLink() }
}

@MainActor private final class MeterFrameTarget: NSObject {
    weak var canvas: PlaybackMeterBarsCanvas?
    init(_ canvas: PlaybackMeterBarsCanvas) { self.canvas = canvas }
    @objc func tick(_ link: CADisplayLink) {
        guard let canvas else { link.invalidate(); return }
        canvas.displayFrame(at: link.targetTimestamp)
    }
}

/// No per-column subviews, gradient masks, compositing layers or layout work
/// during animation. Targets use the existing sample clock, interpolated at
/// display refresh rate with a short attack/release rather than 20 Hz jumps.
final class PlaybackMeterBarsCanvas: NSView {
    private var names: [String] = []
    private var targets: [CGFloat] = []
    private var targetPeaks: [CGFloat] = []
    private(set) var displayed: [CGFloat] = []
    private var displayedPeaks: [CGFloat] = []
    private var enabled: [Bool] = []
    private var alarms: Set<Int> = []
    private var labels: [NSAttributedString] = []
    private var accessibilityBars: [NSAccessibilityElement] = []
    private var meterHeight: CGFloat = 170
    private var animates = true
    private var frameLink: CADisplayLink?
    private lazy var frameTarget = MeterFrameTarget(self)
    private var lastTimestamp: TimeInterval = 0

    override var isFlipped: Bool { true }
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        setAccessibilityElement(false)
    }
    convenience init() { self.init(frame: .zero) }
    required init?(coder: NSCoder) { fatalError("Use init(frame:)") }

    static func fraction(_ peak: Float) -> CGFloat {
        guard peak.isFinite, peak > 0.001 else { return 0 }
        return CGFloat(min(1, max(0, (20 * log10(peak) + 60) / 60)))
    }

    func update(names: [String], levels: [Float], peaks: [Float], alarms: Set<Int>,
                enabled: [Bool], device: Bool, meterHeight: CGFloat, animates: Bool) {
        let changedNames = self.names != names
        if changedNames {
            self.names = names
            displayed = Array(repeating: 0, count: names.count)
            displayedPeaks = displayed
            rebuildLabels()
            accessibilityBars = names.map { _ in NSAccessibilityElement() }
            setAccessibilityChildren(accessibilityBars)
        }
        let next = names.indices.map { Self.fraction(levels.indices.contains($0) ? levels[$0] : 0) }
        let nextPeaks = names.indices.map { Self.fraction(peaks.indices.contains($0) ? peaks[$0] : 0) }
        let changed = targets != next || targetPeaks != nextPeaks || self.enabled != enabled || self.alarms != alarms || self.meterHeight != meterHeight
        targets = next; targetPeaks = nextPeaks
        self.enabled = enabled; self.alarms = alarms; self.meterHeight = meterHeight; self.animates = animates
        for index in names.indices {
            let peak = levels.indices.contains(index) ? levels[index] : 0
            let db = peak.isFinite && peak > 0 ? max(-60, 20 * log10(peak)) : -60
            accessibilityBars[index].setAccessibilityRole(.levelIndicator)
            accessibilityBars[index].setAccessibilityParent(self)
            accessibilityBars[index].setAccessibilityLabel("\(device ? "输出" : "")\(names[index]) 电平")
            accessibilityBars[index].setAccessibilityValue(String(format: "%.1f dBFS", db))
            accessibilityBars[index].setAccessibilityHelp("过载 \(alarms.contains(index) ? "是" : "否")")
        }
        if !animates || changedNames {
            displayed = targets; displayedPeaks = targetPeaks
            stopDisplayLink()
        } else if changed { startDisplayLink() }
        if changed || changedNames { needsDisplay = true }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { stopDisplayLink() }
        else if animates && (displayed != targets || displayedPeaks != targetPeaks) { startDisplayLink() }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        rebuildLabels()
        needsDisplay = true
    }

    private func rebuildLabels() {
        labels = names.map { NSAttributedString(string: $0,
            attributes: [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.secondaryLabelColor]) }
    }

    private func startDisplayLink() {
        guard window != nil, !visibleRect.isEmpty, frameLink == nil else { return }
        lastTimestamp = 0
        let rate = Float(min(60, window?.screen?.maximumFramesPerSecond ?? 60))
        let link = displayLink(target: frameTarget, selector: #selector(MeterFrameTarget.tick(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: min(30, rate), maximum: rate, preferred: rate)
        link.add(to: .main, forMode: .common)
        frameLink = link
    }

    func stopDisplayLink() { frameLink?.invalidate(); frameLink = nil; lastTimestamp = 0 }

    func displayFrame(at timestamp: TimeInterval) {
        guard window != nil, !visibleRect.isEmpty else { stopDisplayLink(); return }
        let dt = min(0.1, max(0.001, lastTimestamp == 0 ? 1 / 60 : timestamp - lastTimestamp))
        lastTimestamp = timestamp
        var settling = false
        for index in targets.indices {
            let blend = 1 - exp(-dt / (targets[index] > displayed[index] ? 0.022 : 0.055))
            displayed[index] += (targets[index] - displayed[index]) * blend
            displayedPeaks[index] += (targetPeaks[index] - displayedPeaks[index]) * (1 - exp(-dt / 0.025))
            if abs(targets[index] - displayed[index]) < 0.0001 { displayed[index] = targets[index] } else { settling = true }
            if abs(targetPeaks[index] - displayedPeaks[index]) < 0.0001 { displayedPeaks[index] = targetPeaks[index] } else { settling = true }
        }
        needsDisplay = true
        if !settling { stopDisplayLink() }
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        for index in names.indices {
            let x = CGFloat(index) * 36 + 8
            let active = enabled.indices.contains(index) ? enabled[index] : true
            NSColor.systemRed.withAlphaComponent(alarms.contains(index) ? 1 : 0.2).setFill()
            NSBezierPath(roundedRect: NSRect(x: x, y: 0, width: 16, height: 10), xRadius: 3, yRadius: 3).fill()
            let bar = NSRect(x: x, y: 14, width: 16, height: meterHeight)
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(roundedRect: bar, xRadius: 3, yRadius: 3).addClip()
            fillBands(in: bar, alpha: active ? 0.22 : 0.06)
            NSBezierPath(rect: NSRect(x: x, y: bar.maxY - displayed[index] * meterHeight,
                   width: 16, height: displayed[index] * meterHeight)).addClip()
            fillBands(in: bar, alpha: active ? 1 : 0.18)
            NSGraphicsContext.restoreGraphicsState()
            NSColor.secondaryLabelColor.withAlphaComponent(active ? 0.85 : 0.25).setFill()
            NSRect(x: x, y: bar.maxY - 2 - displayedPeaks[index] * (meterHeight - 2), width: 16, height: 2).fill()
            let label = labels[index], size = label.size()
            label.draw(at: NSPoint(x: CGFloat(index) * 36 + (32 - size.width) / 2, y: bar.maxY + 4))
        }
    }

    private func fillBands(in rect: NSRect, alpha: CGFloat) {
        NSColor.systemRed.withAlphaComponent(alpha).setFill()
        NSRect(x: rect.minX, y: rect.minY, width: rect.width, height: rect.height * 6 / 60).fill()
        NSColor.systemYellow.withAlphaComponent(alpha).setFill()
        NSRect(x: rect.minX, y: rect.minY + rect.height * 6 / 60, width: rect.width, height: rect.height * 14 / 60).fill()
        NSColor.systemGreen.withAlphaComponent(alpha).setFill()
        NSRect(x: rect.minX, y: rect.minY + rect.height * 20 / 60, width: rect.width, height: rect.height * 40 / 60).fill()
    }
}
