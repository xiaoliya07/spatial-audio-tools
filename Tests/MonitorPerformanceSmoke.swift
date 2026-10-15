import AppKit
import SceneKit
import SwiftUI

@main struct MonitorPerformanceSmoke {
    @MainActor static func run() async throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 700),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let canvas = RASphericalMonitorCanvas(top: false)
        window.contentView = canvas
        window.orderFront(nil)
        defer { canvas.isPlaying = false; window.close() }
        let speakers = RASpeakerLayout.standard22Point2.speakerPositions
        var points = speakers.map { speaker in
            var point = speaker
            point.level = 0.1; point.visibility = 1
            return point
        }
        let yaw = -Double.pi / 4, pitch = 15.0 * Double.pi / 180
        canvas.update(points, yaw: yaw, pitch: pitch, revision: 0, animates: false, playing: false)
        try await Task.sleep(for: .milliseconds(100))
        let sceneID = ObjectIdentifier(canvas.scene!)
        let markers = speakers.map { canvas.scene!.rootNode.childNode(withName: $0.id, recursively: false)! }
        var callbacks = 0
        var notified = SIMD2(yaw, pitch)
        canvas.onOrbitChanged = { a, b in callbacks += 1; notified = SIMD2(a, b) }
        let event = NSEvent.mouseEvent(with: .leftMouseDown, location: .zero, modifierFlags: [],
            timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0,
            clickCount: 1, pressure: 1)!
        canvas.mouseDown(with: event)
        let dragStart = canvas.pointOfView!.parent!.eulerAngles
        for step in 1...120 {
            let drag = NSEvent.mouseEvent(with: .leftMouseDragged,
                location: NSPoint(x: Double(step), y: -Double(step) * 0.25), modifierFlags: [],
                timestamp: Double(step) / 1000, windowNumber: window.windowNumber, context: nil,
                eventNumber: step, clickCount: 1, pressure: 1)!
            canvas.mouseDragged(with: drag)
        }
        let native = canvas.pointOfView!.parent!.eulerAngles
        precondition(abs(Double(native.y) - Double(dragStart.y) + 0.96) < 0.0001,
                     "Native orbit must respond to every input without waiting for SwiftUI")
        precondition(callbacks < 10, "High-frequency mouse input must not rebuild SwiftUI on every event")
        canvas.update(points, yaw: yaw, pitch: pitch, revision: 0, animates: true, playing: false)
        precondition(abs(canvas.pointOfView!.parent!.eulerAngles.y - native.y) < 0.0001,
                     "Stale meter/SwiftUI state cannot rewind a live drag")
        canvas.mouseUp(with: event)
        precondition(abs(notified.x - Double(native.y)) < 0.0001,
                     "Mouse-up must publish the exact native orbit")
        canvas.update(points, yaw: notified.x, pitch: notified.y, revision: 0, animates: true, playing: false)
        precondition(!canvas.isPlaying, "Paused monitor must stop continuous rendering after drag")
        print("PASS native drag, throttled SwiftUI notifications, stale feedback protection and exact mouse-up")

        for scheme in [ColorScheme.light, .dark, .light] {
            canvas.updateSurfaceColor(for: scheme)
            let color = canvas.backgroundColor.usingColorSpace(.deviceRGB)!
            precondition(scheme == .light ? color.redComponent > 0.9 : color.redComponent < 0.1)
        }
        var timings: [Double] = []
        for frame in 0..<360 {
            for i in points.indices { points[i].level = Float((sin(Double(frame + i) / 12) + 1) * 0.4) }
            let start = CACurrentMediaTime()
            canvas.update(points, yaw: notified.x, pitch: notified.y, revision: 0, animates: true, playing: false)
            timings.append((CACurrentMediaTime() - start) * 1000)
        }
        timings.sort()
        let p95 = timings[Int(Double(timings.count - 1) * 0.95)]
        precondition(p95 < 16.67, "Monitor CPU update must fit within a 60 fps frame budget")
        precondition(ObjectIdentifier(canvas.scene!) == sceneID)
        for (point, node) in zip(speakers, markers) {
            precondition(canvas.scene!.rootNode.childNode(withName: point.id, recursively: false) === node,
                         "Playback must retain speaker meshes and labels")
            precondition(node.animationKeys.isEmpty, "Each signal sample must not stack opacity animations")
        }
        canvas.update(points, yaw: 0, pitch: 0, revision: 1, animates: true, playing: false)
        precondition(canvas.isPlaying, "Camera preset animation must render while paused")
        try await Task.sleep(for: .milliseconds(450))
        precondition(!canvas.isPlaying && abs(canvas.pointOfView!.parent!.eulerAngles.y) < 0.001)
        print(String(format: "PASS 22 speakers retained; CPU update median %.3f ms, p95 %.3f ms; light/dark and preset settlement", timings[timings.count / 2], p95))
    }

    static func main() {
        NSApplication.shared.setActivationPolicy(.prohibited)
        Task { @MainActor in
            do { try await run(); exit(0) }
            catch { print("FAIL monitor performance: \(error)"); exit(1) }
        }
        NSApplication.shared.run()
    }
}
