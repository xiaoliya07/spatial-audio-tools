import AppKit
import QuartzCore
import SwiftUI

extension EnvironmentValues {
    @Entry var monitorTitlebarInset: CGFloat = 0
}

/// Anchored to the existing transport slot. The overlay is a window-content
/// sibling so it covers both sidebars without changing the split view's layout.
struct MonitorWindowReveal<Monitor: View, Transport: View>: NSViewRepresentable {
    var presented: Bool
    var reduceMotion: Bool
    var fillsWindow = false
    var monitor: Monitor
    var transport: Transport

    func makeNSView(context: Context) -> MonitorRevealAnchor<Monitor, Transport> {
        MonitorRevealAnchor(monitor: monitor, transport: transport, fillsWindow: fillsWindow)
    }
    func updateNSView(_ anchor: MonitorRevealAnchor<Monitor, Transport>, context: Context) {
        anchor.update(monitor: monitor, transport: transport, presented: presented, reduceMotion: reduceMotion, fillsWindow: fillsWindow)
    }
    static func dismantleNSView(_ anchor: MonitorRevealAnchor<Monitor, Transport>, coordinator: ()) {
        anchor.detach()
    }
}

private struct MonitorPageContent<Monitor: View>: View {
    var monitor: Monitor
    var monitorHeight: CGFloat
    var topInset: CGFloat
    var titlebarInset: CGFloat = 0

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color(nsColor: .windowBackgroundColor)
            monitor
                .environment(\.monitorTitlebarInset, titlebarInset)
                .frame(maxWidth: .infinity)
                .frame(height: monitorHeight, alignment: .top)
                .padding(.top, topInset)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        // A detached NSHostingView still inherits the window titlebar safe area.
        // We supply the measured inset once, while the background covers it.
        .ignoresSafeArea()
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
    private let monitorHost: NSHostingView<MonitorPageContent<Monitor>>
    private let transportHost: NSHostingView<MonitorTransportContent<Transport>>
    private var monitor: Monitor
    private var transport: Transport
    private var fillsWindow: Bool
    private var presented = false
    private var lastTransportFrame: CGRect?
    private var lastMonitorHeight: CGFloat?
    private var lastTopInset: CGFloat?
    private var resizeObserver: NSObjectProtocol?

    init(monitor: Monitor, transport: Transport, fillsWindow: Bool = false) {
        self.monitor = monitor
        self.transport = transport
        self.fillsWindow = fillsWindow
        monitorHost = NSHostingView(rootView: MonitorPageContent(monitor: monitor, monitorHeight: 0, topInset: 0))
        transportHost = NSHostingView(rootView: MonitorTransportContent(transport: transport, width: 0))
        super.init(frame: .zero)
        monitorHost.appearance = NSAppearance(named: .darkAqua)
        transportHost.appearance = NSAppearance(named: .darkAqua)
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

    func update(monitor: Monitor, transport: Transport, presented: Bool, reduceMotion: Bool, fillsWindow: Bool = false) {
        self.monitor = monitor
        self.transport = transport
        self.fillsWindow = fillsWindow
        transportHost.isHidden = fillsWindow
        updateLayout(refreshContent: true)
        setAccessibilityVisible(presented)
        guard self.presented != presented else { return }
        self.presented = presented
        overlay.setPresented(presented, reduceMotion: reduceMotion)
    }

    private func setAccessibilityVisible(_ visible: Bool) {
        monitorHost.setAccessibilityHidden(!visible)
        transportHost.setAccessibilityHidden(!visible || fillsWindow)
    }

    private func updateLayout(refreshContent: Bool = false) {
        guard let window, let content = window.contentView else { return }
        let attachment = content.superview ?? content
        // Cover the hosting root, including the titlebar's background. The
        // native titlebar controls remain above this sibling in AppKit order.
        let frame = attachment.convert(content.bounds, from: content)
        let usableFrame = attachment.convert(window.contentLayoutRect, from: nil)
        let titlebarInset = max(0, frame.maxY - usableFrame.maxY)
        let topInset = fillsWindow ? 0 : titlebarInset
        let nativeTransport = convert(bounds, to: attachment)
        let sizeChanged = overlay.frame.size != frame.size
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        overlay.frame = frame
        // AppKit conversion crosses the split columns' independent hosting
        // roots and keeps the transport at precisely its original coordinates.
        let local = overlay.convert(nativeTransport, from: attachment)
        let monitorBottom = min(frame.height, max(0, local.maxY + 12))
        let monitorHeight = max(0, frame.height - topInset - (fillsWindow ? 0 : monitorBottom))
        overlay.monitorClip.frame = overlay.bounds
        overlay.movingMonitor.setFrameSize(overlay.monitorClip.bounds.size)
        monitorHost.frame = overlay.movingMonitor.bounds
        transportHost.frame = local
        if sizeChanged { overlay.resizeSlide() }
        CATransaction.commit()
        if refreshContent || sizeChanged || lastTransportFrame != local || lastMonitorHeight != monitorHeight || lastTopInset != titlebarInset {
            lastMonitorHeight = monitorHeight
            lastTopInset = titlebarInset
            lastTransportFrame = local
            monitorHost.rootView = MonitorPageContent(monitor: monitor, monitorHeight: monitorHeight,
                                                      topInset: topInset, titlebarInset: titlebarInset)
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
/// Its background moves with the page; only the transport stays stationary. Moving
/// a compositing layer keeps every Metal drawable at a constant size.
@MainActor
final class MonitorRevealSurface: NSView, CAAnimationDelegate {
    let monitorClip = NSView()
    let movingMonitor = NSView()
    private(set) var presented = false
    private var generation = 0

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        monitorClip.wantsLayer = true
        monitorClip.layer?.masksToBounds = true
        movingMonitor.wantsLayer = true
        addSubview(monitorClip)
        monitorClip.addSubview(movingMonitor)
        isHidden = true
    }
    convenience init() { self.init(frame: .zero) }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override var isFlipped: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden, let window else { return nil }
        // This surface covers the titlebar visually. Leave the three system
        // controls in their native hierarchy and route their exact hit areas
        // before asking the full-window hosting view to handle the pointer.
        for type in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            guard let button = window.standardWindowButton(type),
                  !button.isHiddenOrHasHiddenAncestor else { continue }
            let local = button.convert(point, from: superview)
            if button.bounds.contains(local) { return button }
        }
        return super.hitTest(point)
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
