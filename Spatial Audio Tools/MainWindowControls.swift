import AppKit
import SwiftUI

/// Position the native controls in their existing titlebar responder hierarchy.
struct MainWindowControls: NSViewRepresentable {
    func makeNSView(context: Context) -> WindowControlsAnchor { WindowControlsAnchor() }
    func updateNSView(_ view: WindowControlsAnchor, context: Context) { view.install() }
    static func dismantleNSView(_ view: WindowControlsAnchor, coordinator: ()) { view.detach() }
}

final class WindowControlsAnchor: NSView {
    private var observers: [NSObjectProtocol] = []
    private var geometryObservers: [NSObjectProtocol] = []
    private var observedGeometry: Set<ObjectIdentifier> = []
    private var originalFrames: [NSButton: NSRect] = [:]
    private var suspendedForFullscreen = false
    private var installing = false
    private var installScheduled = false

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        detach()
        guard let window else { return }
        install()
        DispatchQueue.main.async { [weak self] in self?.install() }
        for name in [NSWindow.didUpdateNotification, NSWindow.didResizeNotification, NSWindow.didEndLiveResizeNotification, NSWindow.didExitFullScreenNotification] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    if name == NSWindow.didExitFullScreenNotification { self?.suspendedForFullscreen = false }
                    self?.install()
                    self?.scheduleInstall()
                }
            })
        }
        observers.append(NotificationCenter.default.addObserver(forName: NSWindow.willEnterFullScreenNotification, object: window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.suspendedForFullscreen = true; self?.restore() }
        })
    }

    private func scheduleInstall() {
        guard !installScheduled else { return }
        installScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.installScheduled = false
            self.install()
        }
    }

    func install() {
        guard !installing, !suspendedForFullscreen, let window, !window.styleMask.contains(.fullScreen),
              let frameView = window.contentView?.superview else { return }
        installing = true
        defer { installing = false }
        let buttons = [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton]
            .compactMap { window.standardWindowButton($0) }
        guard buttons.count == 3 else { return }
        for (index, button) in buttons.enumerated() {
            guard let parent = button.superview else { continue }
            if originalFrames[button] == nil {
                originalFrames[button] = button.frame
                // Native titlebar layout runs after the window resize event.
                // Observe its final geometry as well as the window itself.
                for observed in [parent, button, frameView] {
                    guard observedGeometry.insert(ObjectIdentifier(observed)).inserted else { continue }
                    observed.postsFrameChangedNotifications = true
                    geometryObservers.append(NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification,
                        object: observed, queue: .main) { [weak self] _ in
                        MainActor.assumeIsolated {
                            guard let self, !self.installing else { return }
                            self.install()
                            self.scheduleInstall()
                        }
                    })
                }
            }
            let center = parent.convert(NSPoint(x: 27 + CGFloat(index) * 23,
                y: frameView.bounds.height - 27), from: frameView)
            let origin = NSPoint(x: center.x - button.frame.width / 2,
                y: center.y - button.frame.height / 2)
            if button.frame.origin != origin { button.setFrameOrigin(origin) }
            // Keep the native titlebar above the full-window content sibling.
            var titlebar: NSView = parent
            while let ancestor = titlebar.superview, ancestor !== frameView { titlebar = ancestor }
            if titlebar.superview === frameView, frameView.subviews.last !== titlebar {
                frameView.addSubview(titlebar, positioned: .above, relativeTo: nil)
            }
        }
    }

    private func restore() {
        installing = true
        defer { installing = false }
        geometryObservers.forEach(NotificationCenter.default.removeObserver)
        geometryObservers.removeAll()
        observedGeometry.removeAll()
        for (button, frame) in originalFrames { button.frame = frame }
        originalFrames.removeAll()
    }
    func detach() {
        observers.forEach(NotificationCenter.default.removeObserver)
        observers.removeAll()
        restore()
        suspendedForFullscreen = false
    }
}
