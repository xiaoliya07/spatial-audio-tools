import AppKit
import SwiftUI

/// Window-scoped shortcuts shared by the workspace and the native 3D view.
/// Text editors and file panels retain their normal text-navigation behavior.
struct PlaybackKeyboardBridge: NSViewRepresentable {
    let player: PlaybackModel
    var dismissDrawer: (() -> Void)?

    func makeNSView(context: Context) -> KeyView {
        let view = KeyView()
        updateNSView(view, context: context)
        return view
    }

    func updateNSView(_ view: KeyView, context: Context) {
        view.player = player
        view.dismissDrawer = dismissDrawer
    }

    @MainActor final class KeyView: NSView {
        weak var player: PlaybackModel?
        var dismissDrawer: (() -> Void)?
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, let window = self.window, event.window === window,
                      window.isKeyWindow, NSApp.modalWindow == nil, window.attachedSheet == nil,
                      event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty,
                      !(window.firstResponder is NSTextView) else { return event }
                if event.keyCode == 53, let dismissDrawer = self.dismissDrawer {
                    if !event.isARepeat { dismissDrawer() }
                    return nil
                }
                guard [49, 123, 124].contains(event.keyCode),
                      let player = self.player else { return event }
                if event.keyCode == 49 {
                    guard player.file != nil else { return event }
                    // Holding space must not repeatedly toggle playback.
                    if !event.isARepeat {
                        if player.playing { player.pause() } else { player.play() }
                    }
                } else {
                    // Consume horizontal arrows before focused sliders or
                    // native 3D canvases can also change volume or camera yaw.
                    player.seek(to: player.elapsed + (event.keyCode == 123 ? -5 : 5))
                }
                return nil
            }
        }

        static func dismantle(_ view: KeyView) {
            if let monitor = view.monitor { NSEvent.removeMonitor(monitor); view.monitor = nil }
        }
    }

    static func dismantleNSView(_ view: KeyView, coordinator: ()) { KeyView.dismantle(view) }
}
