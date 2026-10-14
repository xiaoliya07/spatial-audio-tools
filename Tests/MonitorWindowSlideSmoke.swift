import AppKit
import SwiftUI

// The test isolates the native presentation bridge from the audio pipeline.
struct PlaybackTransportView { static let height: CGFloat = 54 }

@main struct MonitorWindowSlideSmoke {
    @MainActor static func run() async throws {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1000, height: 800),
                              styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.titlebarAppearsTransparent = true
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
        let transportHost = surface.subviews.first { $0 !== surface.monitorClip }!
        let transportFrame = transportHost.frame
        let covered = surface.convert(surface.bounds, to: base)
        precondition(covered == base.bounds && surface.monitorClip.frame == surface.bounds,
                     "The sliding page must cover the complete hosting root, including the top chrome background")
        precondition(surface.subviews.count == 2 && surface.layer?.backgroundColor == nil,
                     "Only the moving page and transport may overlay the original page; no stationary transport mask")
        precondition(surface.isHidden && surface.layer?.mask == nil)
        precondition(surface.movingMonitor.frame.minY == -viewport.height)
        anchor.update(monitor: Color.blue, transport: Text("transport"), presented: true, reduceMotion: false)
        try await Task.sleep(for: .milliseconds(140))
        let layer = surface.movingMonitor.layer!
        let entering = layer.presentation()!.frame.minY
        precondition(entering > -viewport.height && entering < 0,
                     "The whole monitor must move upward through intermediate positions")
        precondition(surface.movingMonitor.bounds == viewport && base.frame == originalFrame && transportHost.frame == transportFrame,
                     "Animation must not resize the renderer, rearrange the base page or move the transport")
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
        print("PASS upward entrance, downward exit, interrupted reversal, fixed scene size and stationary transport")
        for _ in 0..<3 {
            anchor.update(monitor: Color.blue, transport: Text("transport"), presented: true, reduceMotion: true)
            precondition(!surface.isHidden && surface.movingMonitor.frame.minY == 0)
            anchor.update(monitor: Color.blue, transport: Text("transport"), presented: false, reduceMotion: true)
            precondition(surface.isHidden && layer.animation(forKey: "monitorSlide") == nil)
        }
        print("PASS Reduce Motion, repeated cycles and retained overlay hosts")
        anchor.update(monitor: Color.blue, transport: Text("transport"), presented: true, reduceMotion: true)
        try await Task.sleep(for: .milliseconds(120))
        let pageHost = surface.movingMonitor.subviews.first!
        pageHost.layoutSubtreeIfNeeded()
        let bitmap = pageHost.bitmapImageRepForCachingDisplay(in: pageHost.bounds)!
        pageHost.cacheDisplay(in: pageHost.bounds, to: bitmap)
        for x in [4, bitmap.pixelsWide / 2, bitmap.pixelsWide - 5] {
            for y in [4, bitmap.pixelsHigh - 5] {
                precondition(bitmap.colorAt(x: x, y: y)!.alphaComponent > 0.99,
                             "The moving page must paint the titlebar and bottom background without safe-area gaps")
            }
        }
        print("PASS moving page paints an opaque background at the top and bottom window edges")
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
