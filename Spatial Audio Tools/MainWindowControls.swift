import AppKit
import SwiftUI

/// Position the native controls in their existing titlebar responder hierarchy.
struct MainWindowControls: NSViewRepresentable {
    var onAttach: ((NSWindow) -> Void)?
    func makeNSView(context: Context) -> WindowControlsAnchor {
        let anchor = WindowControlsAnchor()
        anchor.onAttach = onAttach
        return anchor
    }
    func updateNSView(_ view: WindowControlsAnchor, context: Context) { view.install() }
    static func dismantleNSView(_ view: WindowControlsAnchor, coordinator: ()) { view.detach() }
}

final class WindowControlsAnchor: NSView {
    var onAttach: ((NSWindow) -> Void)?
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
        DispatchQueue.main.async { [weak self, weak window] in
            guard let self, let window, self.window === window else { return }
            self.install()
            self.onAttach?(window)
        }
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

/// Keep titlebar clicks in AppKit's button tracking loop, including the
/// click that activates the window. Empty titlebar space remains draggable.
struct WorkspaceToolbarButton: NSViewRepresentable {
    let label: String
    var symbol: String? = nil
    var symbolColor: NSColor? = nil
    var selected = false
    var shortcut = ""
    var modifiers: NSEvent.ModifierFlags = []
    let action: () -> Void

    final class Control: NSButton {
        var invoke: (() -> Void)?
        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        @objc func activateButton() { invoke?() }
    }

    func makeNSView(context: Context) -> Control {
        let button = Control()
        button.setButtonType(.momentaryPushIn)
        button.controlSize = .large
        if #available(macOS 26, *) {
            button.bezelStyle = .glass
            button.borderShape = symbol == nil ? .capsule : .circle
        } else {
            button.bezelStyle = .flexiblePush
        }
        button.target = button
        button.action = #selector(Control.activateButton)
        button.imagePosition = symbol == nil ? .noImage : .imageOnly
        button.symbolConfiguration = .init(pointSize: 15, weight: .medium)
        return button
    }

    func updateNSView(_ button: Control, context: Context) {
        button.invoke = action
        button.isEnabled = context.environment.isEnabled
        button.title = symbol == nil ? label : ""
        button.image = symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: label) }
        button.contentTintColor = symbolColor
        button.bezelColor = selected ? NSColor(Color.accentColor) : nil
        button.setAccessibilityLabel(label)
        button.setAccessibilitySelected(selected)
        button.keyEquivalent = shortcut
        button.keyEquivalentModifierMask = modifiers
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: Control, context: Context) -> CGSize? {
        CGSize(width: symbol == nil ? max(58, nsView.intrinsicContentSize.width) : WorkspaceToolbar.height,
               height: WorkspaceToolbar.height)
    }
}
