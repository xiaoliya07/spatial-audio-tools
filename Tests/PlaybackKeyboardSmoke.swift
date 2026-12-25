import AppKit
import SwiftUI

@MainActor private final class ArrowReceiver: NSView {
    var received: [UInt16] = []
    override var acceptsFirstResponder: Bool { true }
    override func keyDown(with event: NSEvent) { received.append(event.keyCode) }
}

@main struct PlaybackKeyboardSmoke {
    @MainActor static func main() {
        NSApplication.shared.setActivationPolicy(.regular)
        Task { @MainActor in
            do { try await run(); exit(0) }
            catch { print("FAIL keyboard: \(error)"); exit(1) }
        }
        NSApplication.shared.run()
    }
    @MainActor static func run() async throws {
        let player = PlaybackModel(resources: nil)
        player.file = URL(fileURLWithPath: "/transport-keyboard-fixture.ec3")
        player.playing = true
        let window = NSWindow(contentRect: NSRect(x: 150, y: 150, width: 500, height: 300),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let hosting = NSHostingView(rootView: PlaybackKeyboardBridge(player: player))
        window.contentView = hosting
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        defer { window.close(); player.stop() }
        try await Task.sleep(for: .milliseconds(300))
        func key(_ modifiers: NSEvent.ModifierFlags = [], repeated: Bool = false, code: UInt16 = 49) {
            let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, characters: " ", charactersIgnoringModifiers: " ", isARepeat: repeated, keyCode: code)!
            NSApp.postEvent(event, atStart: false)
        }
        func check(_ condition: Bool, _ message: String) throws {
            if !condition { throw NSError(domain: "Keyboard", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
        }
        let button = NSButton(title: "Focused control", target: nil, action: nil)
        hosting.addSubview(button); window.makeFirstResponder(button)
        key(); try await Task.sleep(for: .milliseconds(80))
        try check(player.paused, "Space must pause from a focused button")
        key(repeated: true); try await Task.sleep(for: .milliseconds(80))
        try check(player.paused, "Key-repeat must not toggle")
        key(); try await Task.sleep(for: .milliseconds(80))
        try check(!player.paused, "Space must resume from a focused button")
        key(.command); try await Task.sleep(for: .milliseconds(80))
        try check(!player.paused, "Modified keys must remain available")
        let editor = NSTextView(frame: NSRect(x: 0, y: 0, width: 150, height: 40))
        hosting.addSubview(editor); window.makeFirstResponder(editor)
        key(); try await Task.sleep(for: .milliseconds(80))
        try check(!player.paused && editor.string == " ", "Text input must keep its space")
        player.playing = false
        player.duration = 60
        player.elapsed = 20
        let slider = NSSlider(value: 0.5, minValue: 0, maxValue: 1, target: nil, action: nil)
        hosting.addSubview(slider); window.makeFirstResponder(slider)
        key(code: 123); try await Task.sleep(for: .milliseconds(80))
        try check(player.elapsed == 15 && slider.doubleValue == 0.5, "Left must only seek, even from a focused slider: elapsed=\(player.elapsed), slider=\(slider.doubleValue), responder=\(String(describing: window.firstResponder))")
        key(repeated: true, code: 124); try await Task.sleep(for: .milliseconds(80))
        try check(player.elapsed == 20 && slider.doubleValue == 0.5, "Right repeat must only seek")
        player.elapsed = 2
        key(code: 123); try await Task.sleep(for: .milliseconds(80))
        try check(player.elapsed == 0, "Backward seek must clamp at the beginning")
        player.elapsed = 59
        key(code: 124); try await Task.sleep(for: .milliseconds(80))
        try check(abs(player.elapsed - 59.95) < 0.001, "Forward seek must clamp at the end")
        key(.command, code: 123); try await Task.sleep(for: .milliseconds(80))
        try check(abs(player.elapsed - 59.95) < 0.001, "Modified arrows must remain available")
        window.makeFirstResponder(editor)
        key(code: 123); try await Task.sleep(for: .milliseconds(80))
        try check(abs(player.elapsed - 59.95) < 0.001, "Text navigation must not seek")
        let receiver = ArrowReceiver(frame: NSRect(x: 0, y: 50, width: 80, height: 40))
        hosting.addSubview(receiver); window.makeFirstResponder(receiver)
        key(code: 125); key(code: 126); key(code: 123); key(code: 124)
        try await Task.sleep(for: .milliseconds(80))
        try check(receiver.received == [125, 126], "Only vertical arrows may reach the focused 3D responder")
        for format in ["FLAC", "ALAC", "Apple Lossless"] {
            try check(PlaybackFormatLogo.resolve(format)?.asset == "SidebarLossless", "Lossless codecs must use the supplied asset")
        }
        try check(PlaybackFormatLogo.resolve("AAC") == nil, "Lossy AAC must not be labeled lossless")
        hosting.removeFromSuperview()
        window.contentView = NSView()
        key(); try await Task.sleep(for: .milliseconds(80))
        try check(!player.playing, "Detached bridge must remove its event monitor")
        print("PASS window shortcut, focused control, repeat, modifiers, text editing and monitor removal")
    }
}
