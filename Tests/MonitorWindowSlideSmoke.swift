import AppKit
import SwiftUI

// The test isolates the native presentation bridge from the audio pipeline.
struct PlaybackTransportView { static let height: CGFloat = 54 }

@main struct MonitorWindowSlideSmoke {
    @MainActor static func run() async throws {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1000, height: 800),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.titlebarAppearsTransparent = true
        let base = NSView(frame: CGRect(x: 0, y: 0, width: 1000, height: 800))
        window.contentView = base
        let buttonTypes: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]
        let nativeParents = buttonTypes.map { window.standardWindowButton($0)!.superview! }
        let controls = WindowControlsAnchor(frame: .zero)
        base.addSubview(controls)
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
        for (index, type) in buttonTypes.enumerated() {
            let button = window.standardWindowButton(type)!
            precondition(button.superview === nativeParents[index],
                         "Moving window controls must preserve their native titlebar parents")
        }
        print("PASS native window controls retain their titlebar parents")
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
        for type in buttonTypes {
            let button = window.standardWindowButton(type)!
            let point = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: surface.superview)
            precondition(surface.hitTest(point) === button,
                         "The full-window overlay must pass the actual button hit area to the native control")
        }
        let ordinaryPoint = NSPoint(x: surface.frame.midX, y: surface.frame.midY)
        precondition(!buttonTypes.contains { surface.hitTest(ordinaryPoint) === window.standardWindowButton($0) },
                     "Native button forwarding must not claim ordinary playback controls")
        print("PASS full-window hit testing forwards only the three native window button regions")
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
        anchor.update(monitor: Color.blue, transport: Text("transport"), presented: true, reduceMotion: true, fillsWindow: true)
        precondition(transportHost.isHidden && !surface.isHidden && base.frame.size == CGSize(width: 1100, height: 850),
                     "Listening mode must cover the complete window and hide the separate transport without rearranging the workspace")
        for size in [CGSize(width: 1100, height: 980), CGSize(width: 800, height: 660), CGSize(width: 1200, height: 1000)] {
            window.setContentSize(size)
            try await Task.sleep(for: .milliseconds(150))
            pageHost.layoutSubtreeIfNeeded()
            let snapshot = pageHost.bitmapImageRepForCachingDisplay(in: pageHost.bounds)!
            pageHost.cacheDisplay(in: pageHost.bounds, to: snapshot)
            for y in [12, snapshot.pixelsHigh - 12] {
                let color = snapshot.colorAt(x: snapshot.pixelsWide / 2, y: y)!.usingColorSpace(.deviceRGB)!
                precondition(color.blueComponent > color.redComponent + 0.2,
                    "Listening content itself must resize to fill newly exposed top and bottom pixels")
            }
            let frameView = base.superview!
            for (index, type) in buttonTypes.enumerated() {
                let button = window.standardWindowButton(type)!
                let center = frameView.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), from: button)
                precondition(abs(center.x - (27 + CGFloat(index) * 23)) < 0.5 &&
                    abs(frameView.bounds.maxY - center.y - 27) < 0.5 && !button.isHiddenOrHasHiddenAncestor,
                    "Native window controls must keep their edge offsets after both vertical and horizontal resizing")
            }
        }
        print("PASS vertical/horizontal resize fills new content and preserves native control edge offsets")
        anchor.update(monitor: Color.blue, transport: Text("transport"), presented: true, reduceMotion: true)
        precondition(!transportHost.isHidden && surface.movingMonitor.frame.minY == 0,
                     "Returning to the space view must restore the original transport without closing the presentation")
        anchor.update(monitor: Color.blue, transport: Text("transport"), presented: false, reduceMotion: true, fillsWindow: true)
        precondition(surface.isHidden, "Closing listening mode must expose the original page")
        print("PASS listening/space mode switches, single transport and closing preserve the underlying page")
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
