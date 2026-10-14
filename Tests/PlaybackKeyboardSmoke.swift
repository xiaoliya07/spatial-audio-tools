import AppKit
import SwiftUI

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
        func key(_ modifiers: NSEvent.ModifierFlags = [], repeated: Bool = false) {
            let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, characters: " ", charactersIgnoringModifiers: " ", isARepeat: repeated, keyCode: 49)!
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
        hosting.removeFromSuperview()
        window.contentView = NSView()
        key(); try await Task.sleep(for: .milliseconds(80))
        try check(!player.paused, "Detached bridge must remove its event monitor")
        print("PASS window shortcut, focused control, repeat, modifiers, text editing and monitor removal")
    }
}
