import AppKit
import SwiftUI
import Combine
import SceneKit

@MainActor private final class MonitorVisibility: ObservableObject {
    @Published var expanded = true
    @Published var pageVisible = true
    @Published var renderer: ADMVisualizationEngine = .openJOC
    @Published var compatibility = true
    @Published var fullscreen = false
    let monitor = ADMMonitorState()
}

private struct MonitorFixture: View {
    @ObservedObject var visibility: MonitorVisibility
    var body: some View {
        VStack {
            PlaybackSection(title: "3D 对象监视器", expanded: $visibility.expanded,
                            fullscreen: visibility.fullscreen,
                            toggleFullscreen: { visibility.fullscreen.toggle() }) {
                PlaybackObjectMonitorView(state: visibility.monitor, renderer: $visibility.renderer,
                                          dolbyResearchCompatibility: $visibility.compatibility,
                                          active: visibility.expanded && visibility.pageVisible,
                                          fullscreen: visibility.fullscreen)
                    .frame(height: visibility.fullscreen ? 420 : nil)
            }
            Spacer()
        }
        .opacity(visibility.pageVisible ? 1 : 0)
        .padding(12)
    }
}

@main struct MonitorLifecycleSmoke {
    @MainActor static func host(in view: NSView) -> SpeakerRoomSceneHost? {
        if let scene = view as? SpeakerRoomSceneHost { return scene }
        return view.subviews.lazy.compactMap { host(in: $0) }.first
    }

    @MainActor static func run() async throws {
        let square = CGSize(width: 24, height: 24)
        precondition(ADMObjectXYView.point(x: 0, y: 0, in: square) == CGPoint(x: 12, y: 12))
        precondition(ADMObjectXYView.point(x: -1, y: 1, in: square) == CGPoint(x: 3, y: 3))
        precondition(ADMObjectXYView.point(x: 1, y: -1, in: square) == CGPoint(x: 21, y: 21))
        precondition(ADMObjectXYView.point(x: 3, y: -3, in: square) == CGPoint(x: 21, y: 21))
        print("PASS XY projections: centered origin, X right, front up, bounded marker")
        let styleKey = "playbackObjectMonitorStyle", revisionKey = "playbackObjectMonitorDefaultsRevision"
        let originalStyle = UserDefaults.standard.object(forKey: styleKey)
        let originalRevision = UserDefaults.standard.object(forKey: revisionKey)
        let smoothingKey = "playbackObjectMonitorSmoothsMotion"
        let originalSmoothing = UserDefaults.standard.object(forKey: smoothingKey)
        UserDefaults.standard.set(ObjectMonitorStyle.logicPro.rawValue, forKey: styleKey)
        // Keep this fixture on Logic Pro so the color assertion below tests
        // its blue default instead of applying the renderer migration.
        UserDefaults.standard.set(2, forKey: revisionKey)
        UserDefaults.standard.set(true, forKey: smoothingKey)
        defer {
            UserDefaults.standard.set(originalStyle, forKey: styleKey)
            UserDefaults.standard.set(originalRevision, forKey: revisionKey)
            UserDefaults.standard.set(originalSmoothing, forKey: smoothingKey)
        }
        let state = MonitorVisibility()
        let bed = ADMObjectPosition(id: "bed", name: "Paused bed", x: -1, y: 1, z: 0, ordinal: 3)
        state.monitor.positions = [bed]
        state.monitor.updateLevels([bed])
        state.monitor.frameProvider = { [weak monitor = state.monitor] in monitor?.applyingControls([bed]) ?? [] }
        let window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 800, height: 470),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let hosting = NSHostingView(rootView: MonitorFixture(visibility: state))
        window.contentView = hosting
        window.orderFront(nil)
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(300))
        guard let original = host(in: hosting), let scene = original.canvas.scene else {
            throw CocoaError(.coderReadCorrupt)
        }
        let nodes = scene.rootNode.childNodes.map(ObjectIdentifier.init)
        let sphereNode = scene.rootNode.childNode(withName: "Paused bed", recursively: false)!
        let marker = sphereNode.childNode(withName: "ADMObjectSphere", recursively: false)!
        state.monitor.muteBedObjects = true
        try await Task.sleep(for: .milliseconds(100))
        let grey = (marker.geometry!.firstMaterial!.diffuse.contents as! NSColor).usingColorSpace(.deviceRGB)!
        precondition(abs(grey.redComponent - grey.greenComponent) < 0.001 &&
                     abs(grey.greenComponent - grey.blueComponent) < 0.001 && !marker.isHidden,
                     "Paused bed toggle must immediately grey the existing sphere")
        state.monitor.muteBedObjects = false
        try await Task.sleep(for: .milliseconds(100))
        let colored = (marker.geometry!.firstMaterial!.diffuse.contents as! NSColor).usingColorSpace(.deviceRGB)!
        precondition(abs(colored.redComponent - colored.blueComponent) > 0.1 &&
                     scene.rootNode.childNode(withName: "Paused bed", recursively: false) === sphereNode,
                     "Paused restoration must recolor the same sphere")
        print("PASS paused bed toggle recolors the existing sphere in its SwiftUI host")
        let canvas = original.canvas
        func rgb() -> NSColor {
            (marker.geometry!.firstMaterial!.diffuse.contents as! NSColor).usingColorSpace(.deviceRGB)!
        }
        func sameColor(_ a: NSColor, _ b: NSColor) -> Bool {
            abs(a.redComponent - b.redComponent) < 0.001 &&
            abs(a.greenComponent - b.greenComponent) < 0.001 &&
            abs(a.blueComponent - b.blueComponent) < 0.001
        }
        canvas.showsObjectColors = false
        let defaultBlue = rgb()
        precondition(defaultBlue.blueComponent > defaultBlue.redComponent && defaultBlue.blueComponent > defaultBlue.greenComponent)
        canvas.showsObjectColors = true
        let rainbow = rgb()
        precondition(!sameColor(defaultBlue, rainbow) && marker.parent === sphereNode,
                     "Color switch must recolor existing geometry while paused")
        canvas.updateMonitorStyle(.dolbyAtmosRenderer)
        var activeObject = bed
        activeObject.level = 0.1; activeObject.signalLevel = 0.1; activeObject.visibility = 1
        canvas.updateObjects([activeObject])
        let rendererRainbow = rgb()
        activeObject.level = 0.3; activeObject.signalLevel = 0.3
        canvas.updateObjects([activeObject])
        precondition(sameColor(rendererRainbow, rgb()), "Rainbow Dolby must not turn yellow with higher level")
        canvas.showsObjectColors = false
        let yellow = rgb()
        precondition(yellow.redComponent > 0.7 && yellow.greenComponent > 0.5 && yellow.blueComponent < 0.2)
        activeObject.level = 0.1; activeObject.signalLevel = 0.1
        canvas.updateObjects([activeObject])
        precondition(rgb().greenComponent > rgb().redComponent && rgb().greenComponent > rgb().blueComponent)
        for style in [ObjectMonitorStyle.dolbyAtmosRenderer, .dolbyReferencePlayerPerson] {
            canvas.updateMonitorStyle(style)
            canvas.showsObjectColors = true
            activeObject.level = 0; activeObject.signalLevel = 0; activeObject.visibility = 0.5
            canvas.updateObjects([activeObject])
            let released = rgb()
            precondition(abs(released.redComponent - released.greenComponent) < 0.001 &&
                         abs(released.greenComponent - released.blueComponent) < 0.001 &&
                         !marker.isHidden && abs(marker.opacity - 0.5) < 0.001,
                         "Silent rainbow object must turn grey during release")
            activeObject.visibility = 0
            canvas.updateObjects([activeObject])
            precondition(marker.isHidden, "Silent rainbow object must disappear after release")
        }
        canvas.showsObjectColors = false
        canvas.updateMonitorStyle(.logicPro)
        canvas.updateObjects(state.monitor.applyingControls([bed]))
        print("PASS default Logic blue, Dolby level colors, paused rainbow switching, both Dolby styles grey/fade/hide without recreating spheres")
        canvas.objectsAnimating = true
        let motionStart = CACurrentMediaTime()
        let moving = ADMObjectPosition(id: "bed", name: "Paused bed", x: 0.5, y: -0.5, z: 0.5, ordinal: 3)
        let beforeMotion = sphereNode.simdPosition
        canvas.updateObjects([moving], at: motionStart)
        precondition(sphereNode.simdPosition == beforeMotion, "A new coordinate must start at the previous rendered point")
        canvas.updateObjects([moving], at: motionStart + 0.025)
        let motionTarget = SIMD3<Float>(1, 1.25, 1)
        precondition(simd_length(sphereNode.simdPosition - (beforeMotion + motionTarget) / 2) < 0.001,
                     "Halfway display frame must show the intermediate coordinate")
        let midpoint = sphereNode.simdPosition
        canvas.updateObjects([moving], at: motionStart + 0.015)
        precondition(sphereNode.simdPosition == midpoint, "SwiftUI/display-link timestamps must never rewind motion")
        canvas.updateObjects([moving], at: motionStart + 0.06)
        precondition(sphereNode.simdPosition == motionTarget, "Coordinate tween must reach the exact ADM target")
        let retarget = ADMObjectPosition(id: "bed", name: "Paused bed", x: 0, y: 0, z: 0.5, ordinal: 3)
        canvas.updateObjects([retarget], at: motionStart + 0.07)
        canvas.updateObjects([retarget], at: motionStart + 0.095)
        let beforeRetarget = sphereNode.simdPosition
        canvas.updateObjects([moving], at: motionStart + 0.095)
        precondition(sphereNode.simdPosition == beforeRetarget, "Changing target during a tween must keep the current rendered coordinate")
        canvas.objectsAnimating = false
        canvas.updateObjects([moving])
        precondition(sphereNode.simdPosition == motionTarget, "Pause must settle at the actual metadata position")
        canvas.updateObjects(state.monitor.applyingControls([bed]))
        print("PASS 50 ms coordinate intermediate frames, exact target, continuous retarget and paused settlement")
        canvas.objectsAnimating = true
        canvas.updateObjects([moving], at: motionStart + 1)
        canvas.updateObjects([moving], at: motionStart + 1.025)
        canvas.smoothsObjectMotion = false
        precondition(sphereNode.simdPosition == motionTarget,
                     "Disabling smoothing mid-tween must immediately settle at the metadata coordinate")
        canvas.updateObjects([retarget], at: motionStart + 1.03)
        precondition(sphereNode.simdPosition == SIMD3<Float>(0, 1.25, 0),
                     "Disabled smoothing must follow new coordinates without interpolation")
        canvas.updateObjectSeek(revision: -1, preparing: false)
        canvas.updateObjects([moving])
        precondition(sphereNode.simdPosition == motionTarget && marker.parent === sphereNode,
                     "Disabled smoothing must skip seek interpolation and retain scene nodes")
        canvas.smoothsObjectMotion = true
        canvas.updateObjects([retarget], at: motionStart + 2)
        precondition(sphereNode.simdPosition == motionTarget,
                     "Re-enabling smoothing must resume transitions from the current rendered coordinate")
        canvas.objectsAnimating = false
        canvas.updateObjects(state.monitor.applyingControls([bed]))
        print("PASS smoothing switch: immediate in-flight settlement, raw coordinates and seeks when off, interpolation resumes when on")
        let originalPosition = sphereNode.simdPosition
        let target = ADMObjectPosition(id: "bed", name: "Paused bed", x: 1, y: -1, z: 1, ordinal: 3)
        state.monitor.beginSeek()
        state.monitor.frameProvider = nil
        try await Task.sleep(for: .milliseconds(80))
        precondition(sphereNode.parent === scene.rootNode && sphereNode.simdPosition == originalPosition,
                     "Preparing a paused seek must keep the existing mesh visible")
        state.monitor.positions = [target]
        state.monitor.updateLevels([target])
        state.monitor.frameProvider = { [weak monitor = state.monitor] in monitor?.applyingControls([target]) ?? [] }
        state.monitor.isPreparingSeek = false
        try await Task.sleep(for: .milliseconds(100))
        let intermediate = sphereNode.simdPosition
        precondition(intermediate.x > originalPosition.x && intermediate.x < 2,
                     "Paused seek must render intermediate positions with its own short display-link animation")
        try await Task.sleep(for: .milliseconds(350))
        precondition(sphereNode.simdPosition == SIMD3<Float>(2, 2.5, 2) &&
                     scene.rootNode.childNode(withName: "Paused bed", recursively: false) === sphereNode,
                     "Paused seek must reach the exact target without recreating nodes")
        print("PASS native paused-seek presentation: hold, intermediate frames, exact target, stable node")
        for cycle in 0..<6 {
            withAnimation(.easeInOut(duration: 0.18)) { state.expanded = false }
            try await Task.sleep(for: .milliseconds(220))
            precondition(host(in: hosting) === original, "Collapse must retain the native view")
            state.pageVisible = false
            try await Task.sleep(for: .milliseconds(30))
            state.pageVisible = true
            withAnimation(.easeInOut(duration: 0.18)) { state.expanded = true }
            try await Task.sleep(for: .milliseconds(220))
            precondition(host(in: hosting) === original && original.canvas.scene === scene,
                         "Reopen must reuse the same SceneKit scene, cycle \(cycle)")
            precondition(scene.rootNode.childNodes.map(ObjectIdentifier.init) == nodes,
                         "Toggling must not recreate scene geometry")
            precondition(!original.isShowingResizeFrame && original.canvas.bounds.height > 200,
                         "No stale resize overlay may survive reopening")
        }
        print("PASS six animated disclosure/page visibility cycles retain one native view and scene")
        let normalHeight = original.canvas.bounds.height
        for _ in 0..<3 {
            state.fullscreen = true
            try await Task.sleep(for: .milliseconds(250))
            precondition(host(in: hosting) === original && original.canvas.scene === scene &&
                         original.canvas.bounds.height > normalHeight &&
                         scene.rootNode.childNodes.map(ObjectIdentifier.init) == nodes,
                         "Fullscreen must enlarge the retained scene without replacing its geometry")
            state.fullscreen = false
            try await Task.sleep(for: .milliseconds(250))
            precondition(host(in: hosting) === original && abs(original.canvas.bounds.height - normalHeight) < 1 &&
                         !original.isShowingResizeFrame,
                         "Exiting fullscreen must restore viewport dimensions without a stale resize frame")
        }
        print("PASS three fullscreen cycles enlarge and restore the same native scene and geometry")
        let orbitStart = SpeakerMonitorViewpoint.Orbit(yaw: canvas.yaw, pitch: canvas.pitch, zoom: canvas.zoom)
        let orbitTarget = SpeakerMonitorViewpoint.Orbit(yaw: 0, pitch: 0, zoom: 1)
        canvas.objectFrameProvider = nil
        // This section issues a native request directly. Do not feed it back
        // through the fixture, whose SwiftUI request is intentionally nil.
        canvas.onOrbitChanged = nil
        canvas.updateOrbitTransition(.init(target: orbitTarget, duration: 0.5))
        try await Task.sleep(for: .milliseconds(250))
        let intermediateYaw = canvas.yaw
        precondition(abs(intermediateYaw - orbitStart.yaw) > 0.01 && abs(intermediateYaw) > 0.01,
                     "SceneKit must advance the native camera between preset endpoints")
        canvas.synchronizeOrbit(yaw: orbitStart.yaw, pitch: orbitStart.pitch, zoom: 1, animating: true)
        precondition(canvas.yaw == intermediateYaw,
                     "Sampled SwiftUI angle text must never rewind an active native camera")
        try await Task.sleep(for: .milliseconds(400))
        precondition(abs(canvas.yaw) < 0.001 && abs(canvas.pitch) < 0.001)
        canvas.updateOrbitTransition(nil)
        canvas.stopDisplayLink()
        print("PASS native orbit frames, stale SwiftUI feedback protection and exact orbit endpoint")
        for style in [ObjectMonitorStyle.logicPro, .dolbyAtmosRenderer] {
            canvas.updateMonitorStyle(style)
            let preset = SpeakerMonitorViewpoint.anglePreset(for: style)
            canvas.yaw = preset.yaw; canvas.pitch = preset.pitch; canvas.updateCamera()
            let pivotHeight = style.usesRendererRoom ? 1
                : SpeakerMonitorViewpoint.logicTargetHeight(pitch: SpeakerMonitorViewpoint.anglePitch)
            let pivot = SCNVector3(0, pivotHeight, 0)
            let anchor = canvas.projectPoint(pivot)
            for yaw in [-Double.pi, -Double.pi / 2, 0, Double.pi / 2, Double.pi] {
                for pitch in [-20.0, 0, 15, 45, 89.9] {
                    canvas.yaw = yaw; canvas.pitch = pitch * .pi / 180; canvas.updateCamera()
                    let projected = canvas.projectPoint(pivot)
                    precondition(abs(projected.x - anchor.x) < 0.001 && abs(projected.y - anchor.y) < 0.001,
                                 "Orbit pivot cannot translate while rotating")
                }
            }
        }
        print("PASS fixed screen orbit pivot at 25 viewpoints in Logic and Dolby styles")

    }

    static func main() {
        NSApplication.shared.setActivationPolicy(.prohibited)
        Task { @MainActor in
            do { try await run(); exit(0) }
            catch { print("FAIL monitor lifecycle: \(error)"); exit(1) }
        }
        NSApplication.shared.run()
    }
}
