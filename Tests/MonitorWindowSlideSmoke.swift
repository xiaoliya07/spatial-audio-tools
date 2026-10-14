import AppKit
import SwiftUI

// The test isolates the native presentation bridge from the audio pipeline.
struct PlaybackTransportView { static let height: CGFloat = 54 }

@main struct MonitorWindowSlideSmoke {
    @MainActor static func run() async throws {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1000, height: 800),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let base = NSView(frame: CGRect(x: 0, y: 0, width: 1000, height: 800))
        window.contentView = base
        let anchor = MonitorRevealAnchor(monitor: Color.blue, transport: Text("transport"))
        anchor.frame = CGRect(x: 240, y: 20, width: 500, height: 54)
        base.addSubview(anchor)
        window.orderFront(nil)
        defer { anchor.detach(); window.close() }
        try await Task.sleep(for: .milliseconds(120))
        let surface = base.superview!.subviews.compactMap { $0 as? MonitorRevealSurface }.first!
        let originalFrame = base.frame
        let viewport = surface.movingMonitor.bounds
        let footer = surface.footer.frame
        precondition(surface.isHidden && surface.layer?.mask == nil)
        precondition(surface.movingMonitor.frame.minY == -viewport.height)
        anchor.update(monitor: Color.blue, transport: Text("transport"), presented: true, reduceMotion: false)
        try await Task.sleep(for: .milliseconds(140))
        let layer = surface.movingMonitor.layer!
        let entering = layer.presentation()!.frame.minY
        precondition(entering > -viewport.height && entering < 0,
                     "The whole monitor must move upward through intermediate positions")
        precondition(surface.movingMonitor.bounds == viewport && base.frame == originalFrame && surface.footer.frame == footer,
                     "Animation must not resize the renderer, rearrange the base page or move the transport footer")
        precondition(layer.animation(forKey: "monitorSlide")?.value(forKey: "keyPath") as? String == "position")
        anchor.update(monitor: Color.blue, transport: Text("transport"), presented: false, reduceMotion: false)
        let reverse = layer.animation(forKey: "monitorSlide") as! CABasicAnimation
        let reverseStart = (reverse.fromValue as! NSValue).pointValue.y - layer.bounds.height * layer.anchorPoint.y
        precondition(abs(reverseStart - entering) < 30, "Reversing must begin at the visible position")
        try await Task.sleep(for: .milliseconds(140))
        let exiting = layer.presentation()!.frame.minY
        precondition(exiting < reverseStart && exiting > -viewport.height,
                     "Exiting moves downward to expose the original page")
        try await Task.sleep(for: .milliseconds(350))
        precondition(surface.isHidden && base.frame == originalFrame)
        print("PASS upward entrance, downward exit, interrupted reversal, fixed scene size and stationary footer")
        for _ in 0..<3 {
            anchor.update(monitor: Color.blue, transport: Text("transport"), presented: true, reduceMotion: true)
            precondition(!surface.isHidden && surface.movingMonitor.frame.minY == 0)
            anchor.update(monitor: Color.blue, transport: Text("transport"), presented: false, reduceMotion: true)
            precondition(surface.isHidden && layer.animation(forKey: "monitorSlide") == nil)
        }
        print("PASS Reduce Motion, repeated cycles and retained overlay hosts")
        anchor.update(monitor: Color.blue, transport: Text("transport"), presented: true, reduceMotion: true)
        window.setContentSize(CGSize(width: 1100, height: 850))
        try await Task.sleep(for: .milliseconds(120))
        precondition(!surface.isHidden && surface.movingMonitor.frame.minY == 0 && surface.frame.width == 1100,
                     "Window resizing must preserve the expanded presentation")
        print("PASS resize keeps the expanded monitor visible without a stale transition")
    }
    static func main() {
        NSApplication.shared.setActivationPolicy(.prohibited)
        Task { @MainActor in
            do { try await run(); exit(0) }
            catch { print("FAIL window slide: \(error)"); exit(1) }
        }
        NSApplication.shared.run()
    }
}
