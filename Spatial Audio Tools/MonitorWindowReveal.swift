import AppKit
import QuartzCore
import SwiftUI

/// Anchored to the existing transport slot. The overlay is a window-content
/// sibling so it covers both sidebars without changing the split view's layout.
struct MonitorWindowReveal<Monitor: View, Transport: View>: NSViewRepresentable {
    var presented: Bool
    var reduceMotion: Bool
    var monitor: Monitor
    var transport: Transport

    func makeNSView(context: Context) -> MonitorRevealAnchor<Monitor, Transport> {
        MonitorRevealAnchor(monitor: monitor, transport: transport)
    }
    func updateNSView(_ anchor: MonitorRevealAnchor<Monitor, Transport>, context: Context) {
        anchor.update(monitor: monitor, transport: transport, presented: presented, reduceMotion: reduceMotion)
    }
    static func dismantleNSView(_ anchor: MonitorRevealAnchor<Monitor, Transport>, coordinator: ()) {
        anchor.detach()
    }
}

private struct MonitorTransportContent<Transport: View>: View {
    var transport: Transport
    var width: CGFloat
    var body: some View {
        transport
            .frame(width: min(width, max(420, width * 0.88)), height: PlaybackTransportView.height)
            .frame(width: width, height: PlaybackTransportView.height)
    }
}

@MainActor
final class MonitorRevealAnchor<Monitor: View, Transport: View>: NSView {
    private let overlay = MonitorRevealSurface()
    private let monitorHost: NSHostingView<Monitor>
    private let transportHost: NSHostingView<MonitorTransportContent<Transport>>
    private var monitor: Monitor
    private var transport: Transport
    private var presented = false
    private var lastTransportFrame: CGRect?
    private var resizeObserver: NSObjectProtocol?

    init(monitor: Monitor, transport: Transport) {
        self.monitor = monitor
        self.transport = transport
        monitorHost = NSHostingView(rootView: monitor)
        transportHost = NSHostingView(rootView: MonitorTransportContent(transport: transport, width: 0))
        super.init(frame: .zero)
        monitorHost.sizingOptions = []
        transportHost.sizingOptions = []
        monitorHost.autoresizingMask = [.width, .height]
        overlay.movingMonitor.addSubview(monitorHost)
        overlay.addSubview(transportHost)
        setAccessibilityVisible(false)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        detach()
        guard let window, let content = window.contentView else { return }
        // NSHostingView owns its render-layer order; attach outside it so a
        // subsequent SwiftUI update cannot paint over the moving presentation.
        let attachment = content.superview ?? content
        attachment.addSubview(overlay, positioned: .above, relativeTo: content)
        overlay.layer?.zPosition = 1000
        resizeObserver = NotificationCenter.default.addObserver(forName: NSWindow.didResizeNotification,
            object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.updateLayout() }
            }
        updateLayout(refreshContent: true)
        setAccessibilityVisible(presented)
        overlay.setPresented(presented, reduceMotion: true)
    }
    override func layout() {
        super.layout()
        updateLayout()
    }

    func update(monitor: Monitor, transport: Transport, presented: Bool, reduceMotion: Bool) {
        self.monitor = monitor
        self.transport = transport
        updateLayout(refreshContent: true)
        guard self.presented != presented else { return }
        self.presented = presented
        setAccessibilityVisible(presented)
        overlay.setPresented(presented, reduceMotion: reduceMotion)
    }

    private func setAccessibilityVisible(_ visible: Bool) {
        monitorHost.setAccessibilityHidden(!visible)
        transportHost.setAccessibilityHidden(!visible)
    }

    private func updateLayout(refreshContent: Bool = false) {
        guard let window, let content = window.contentView else { return }
        let attachment = content.superview ?? content
        let frame = attachment.convert(window.contentLayoutRect, from: nil)
        let nativeTransport = convert(bounds, to: attachment)
        let sizeChanged = overlay.frame.size != frame.size
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        overlay.frame = frame
        // AppKit conversion crosses the split columns' independent hosting
        // roots and keeps the transport at precisely its original coordinates.
        let local = overlay.convert(nativeTransport, from: attachment)
        let monitorBottom = min(frame.height, max(0, local.maxY + 12))
        let monitorFrame = CGRect(x: 0, y: monitorBottom, width: frame.width,
                                  height: max(0, frame.height - monitorBottom))
        let monitorSizeChanged = overlay.monitorClip.frame.size != monitorFrame.size
        overlay.monitorClip.frame = monitorFrame
        overlay.movingMonitor.setFrameSize(overlay.monitorClip.bounds.size)
        monitorHost.frame = overlay.movingMonitor.bounds
        overlay.footer.frame = CGRect(x: 0, y: 0, width: frame.width, height: monitorBottom)
        transportHost.frame = local
        if sizeChanged || monitorSizeChanged { overlay.resizeSlide() }
        CATransaction.commit()
        if refreshContent || lastTransportFrame != local {
            lastTransportFrame = local
            monitorHost.rootView = monitor
            transportHost.rootView = MonitorTransportContent(transport: transport, width: local.width)
        }
    }

    func detach() {
        if let resizeObserver { NotificationCenter.default.removeObserver(resizeObserver) }
        resizeObserver = nil
        overlay.removeFromSuperview()
    }
}

/// The whole monitor translates vertically over an untouched original page.
/// Its background is uniform, and the footer/transport stay stationary. Moving
/// a compositing layer keeps every Metal drawable at a constant size.
@MainActor
final class MonitorRevealSurface: NSView, CAAnimationDelegate {
    let monitorClip = NSView()
    let movingMonitor = NSView()
    let footer = NSView()
    private(set) var presented = false
    private var generation = 0

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        monitorClip.wantsLayer = true
        monitorClip.layer?.masksToBounds = true
        movingMonitor.wantsLayer = true
        footer.wantsLayer = true
        addSubview(monitorClip)
        monitorClip.addSubview(movingMonitor)
        addSubview(footer)
        updateColors()
        isHidden = true
    }
    convenience init() { self.init(frame: .zero) }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override var isFlipped: Bool { false }
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
    }
    private func updateColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            movingMonitor.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
            footer.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        }
    }

    private var hiddenOrigin: NSPoint {
        NSPoint(x: 0, y: -monitorClip.bounds.height)
    }

    func resizeSlide() {
        movingMonitor.layer?.removeAnimation(forKey: "monitorSlide")
        movingMonitor.setFrameOrigin(presented ? .zero : hiddenOrigin)
        isHidden = !presented
    }

    func setPresented(_ value: Bool, reduceMotion: Bool) {
        guard let movingLayer = movingMonitor.layer else { return }
        generation += 1
        presented = value
        let from = movingLayer.presentation()?.position ?? movingLayer.position
        movingLayer.removeAnimation(forKey: "monitorSlide")
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        movingMonitor.setFrameOrigin(value ? .zero : hiddenOrigin)
        let to = movingLayer.position
        CATransaction.commit()
        if reduceMotion || monitorClip.bounds.isEmpty {
            isHidden = !value
            return
        }
        isHidden = false
        let animation = CABasicAnimation(keyPath: "position")
        animation.fromValue = NSValue(point: from)
        animation.toValue = NSValue(point: to)
        animation.duration = 0.42
        animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        animation.delegate = self
        animation.setValue(generation, forKey: "generation")
        movingLayer.add(animation, forKey: "monitorSlide")
    }

    nonisolated func animationDidStop(_ anim: CAAnimation, finished flag: Bool) {
        let completedGeneration = anim.value(forKey: "generation") as? Int
        Task { @MainActor [weak self] in
            guard let self, flag, completedGeneration == self.generation else { return }
            self.isHidden = !self.presented
        }
    }
}
