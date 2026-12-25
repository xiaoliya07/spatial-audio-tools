import AppKit
import SceneKit
import SwiftUI
import Combine

private final class MonitorFrameProbe: NSObject, SCNSceneRendererDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var timestamps: [TimeInterval] = []
    func renderer(_ renderer: any SCNSceneRenderer, didRenderScene scene: SCNScene, atTime time: TimeInterval) {
        lock.withLock { timestamps.append(CACurrentMediaTime()) }
    }
    func reset() { lock.withLock { timestamps.removeAll(keepingCapacity: true) } }
    var intervals: [Double] {
        lock.withLock { zip(timestamps.dropFirst(), timestamps).map { ($0 - $1) * 1000 } }
    }
}

@main struct MonitorPerformanceSmoke {
    static func require(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        guard condition() else { throw NSError(domain: "MonitorPerformanceSmoke", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
    }
    static func report(_ message: String) { FileHandle.standardOutput.write(Data((message + "\n").utf8)) }
    @MainActor static func verifyLogicProjection() throws {
        let canvas = SpeakerRoomSceneCanvas(frame: .zero)
        canvas.updateMonitorStyle(.logicPro)
        let preset = SpeakerMonitorViewpoint.anglePreset(for: .logicPro)
        canvas.yaw = preset.yaw; canvas.pitch = preset.pitch; canvas.zoom = 1
        let expected: [Double] = [-54.56, 20.70, 19.96, 0.7410, 1.0334]
        try require(abs(canvas.yaw * 180 / .pi - expected[0]) < 0.02 &&
                    abs(canvas.pitch * 180 / .pi - expected[1]) < 0.02 &&
                    abs(SpeakerMonitorViewpoint.logicDistance(pitch: canvas.pitch) - expected[2]) < 0.001 &&
                    abs(SpeakerMonitorViewpoint.logicTargetHeight(pitch: canvas.pitch) - expected[3]) < 0.001 &&
                    abs(SpeakerMonitorViewpoint.logicVerticalScale(pitch: canvas.pitch) - expected[4]) < 0.001,
                    "Logic angle must retain the measured reference camera calibration")
        let positions: [SCNVector3] = [
            SCNVector3(-2, 0, -2), SCNVector3(2, 0, -2), SCNVector3(-2, 0, 2), SCNVector3(2, 0, 2),
            SCNVector3(-2, 2.5, -2), SCNVector3(2, 2.5, -2), SCNVector3(-2, 2.5, 2), SCNVector3(2, 2.5, 2)
        ]
        let reference = [CGPoint(x:177.351,y:1048.828),CGPoint(x:855.718,y:721.491),
            CGPoint(x:1121.529,y:1351.022),CGPoint(x:1731.893,y:944.685),CGPoint(x:140.260,y:340.393),
            CGPoint(x:851.077,y:98.281),CGPoint(x:1129.474,y:566.662),CGPoint(x:1765.909,y:263.031)]
        canvas.setExportViewport(CGSize(width: 1910, height: 1394)); canvas.updateCamera()
        let actual = positions.map { p -> CGPoint in
            let projected = canvas.projectPoint(p)
            return CGPoint(x: projected.x, y: 1394 - projected.y)
        }
        let count = CGFloat(actual.count)
        let center = actual.reduce(CGPoint.zero) { CGPoint(x:$0.x+$1.x/count,y:$0.y+$1.y/count) }
        let targetCenter = reference.reduce(CGPoint.zero) { CGPoint(x:$0.x+$1.x/count,y:$0.y+$1.y/count) }
        var numerator = 0.0, denominator = 0.0
        for i in actual.indices {
            numerator += (actual[i].x-center.x)*(reference[i].x-targetCenter.x)+(actual[i].y-center.y)*(reference[i].y-targetCenter.y)
            denominator += pow(actual[i].x-center.x,2)+pow(actual[i].y-center.y,2)
        }
        let scale=numerator/denominator
        var error = 0.0
        for i in actual.indices {
            let dx = (actual[i].x - center.x) * scale + targetCenter.x - reference[i].x
            let dy = (actual[i].y - center.y) * scale + targetCenter.y - reference[i].y
            error = max(error, hypot(dx, dy))
        }
        try require(error < 0.5, "Logic room reference corners must match within 0.5 px: \(error)")
        canvas.setExportViewport(nil)
    }

    @MainActor static func run() async throws {
        verifyFixedCameras()
        let player = PlaybackModel()
        var pageInvalidations = 0, clockUpdates = 0
        let pageObserver = player.objectWillChange.sink { pageInvalidations += 1 }
        let clockObserver = player.clock.$elapsed.dropFirst().sink { _ in clockUpdates += 1 }
        for frame in 1...120 { player.elapsed = Double(frame) / 60 }
        precondition(pageInvalidations == 0 && clockUpdates == 120 && player.elapsed == 2,
                     "PCM clock must update the transport without invalidating the entire playback page")
        player.volume = 1
        precondition(pageInvalidations == 1, "User controls must still notify the playback UI")
        withExtendedLifetime((pageObserver, clockObserver)) {}
        print("PASS 120 transport ticks caused zero playback-page invalidations; user controls remain observable")
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 700),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        try verifyLogicProjection()
        let canvas = RASphericalMonitorCanvas(top: false)
        window.contentView = canvas
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        defer { canvas.stopSignalUpdates(); canvas.isPlaying = false; window.close() }
        let speakers = RASpeakerLayout.standard22Point2.speakerPositions
        let matrix = speakers.map(RASpeakerMatrix.position)
        precondition(matrix.count == speakers.count && Set(matrix.map(\.z)) == Set([0, 0.5, 1]),
                     "22.2 matrix must retain every non-LFE channel and all three height bands")
        let matrixRoom = SpeakerRoomSceneCanvas(frame: CGRect(x: 0, y: 0, width: 600, height: 450))
        matrixRoom.smoothsObjectMotion = false
        matrixRoom.updateSpeakers(SpeakerMonitorLayout(), visible: false)
        for style in ObjectMonitorStyle.allCases {
            matrixRoom.updateMonitorStyle(style)
            matrixRoom.updateObjects(matrix)
            let height: Float = style.usesRendererRoom ? 2 : 2.5
            for (source, mapped) in zip(speakers, matrix) {
                let node = matrixRoom.scene!.rootNode.childNode(withName: mapped.name, recursively: false)!
                let expected: Float = source.z > 0.2001 ? 1 : source.z < 0.1999 ? 0 : 0.5
                precondition(abs(node.simdPosition.y / height - expected) < 0.0001,
                             "Every native room style must place RA floor/listener/ceiling at 0/50/100")
                precondition(mapped.id == source.id && mapped.ordinal == source.ordinal &&
                    mapped.level == source.level && mapped.signalLevel == source.signalLevel,
                    "Matrix projection must preserve channel identity and signal levels")
                let extent = max(abs(mapped.x), abs(mapped.y))
                precondition(extent < 0.0001 || abs(extent - 1) < 0.0001,
                             "Azimuths project to the room perimeter, with zenith at the center")
            }
            var hidden = matrix[0]
            hidden.visibility = 0
            matrixRoom.updateObjects([hidden])
            let node = matrixRoom.scene!.rootNode.childNode(withName: hidden.name, recursively: false)!
            precondition(node.childNode(withName: "ADMObjectSphere", recursively: false)!.isHidden,
                         "Layer visibility must hide RA speakers in every room style")
        }
        let person = ObjectMonitorStyle.dolbyReferencePlayerPerson
        precondition(person.roomZ(0) == 0.5 && person.roomZ(1) == 1,
                     "Atmos Person height mapping must remain unchanged")
        print("PASS native 22.2 matrix in Logic/Room/Person: three exact heights, azimuth perimeter, channel identity, visibility; Atmos mapping retained")
        var points = speakers.map { speaker in
            var point = speaker
            point.level = 0.1; point.visibility = 1
            return point
        }
        let yaw = -Double.pi / 4, pitch = 15.0 * Double.pi / 180
        canvas.update(points, yaw: yaw, pitch: pitch, revision: 0, animates: false, playing: false)
        try await Task.sleep(for: .milliseconds(100))
        // The immersive side pane is taller than it is wide. Check actual
        // SceneKit projection (including label/halo bounds), not the formula.
        for size in [CGSize(width: 530, height: 640), CGSize(width: 320, height: 760),
                     CGSize(width: 700, height: 700), CGSize(width: 1100, height: 340)] {
            window.setContentSize(size)
            canvas.layoutSubtreeIfNeeded()
            for (revision, angles) in [(yaw, pitch), (0.0, 0.0), (0.0, Double.pi / 2)].enumerated() {
                canvas.update(points, yaw: angles.0, pitch: angles.1, revision: revision + 100,
                    animates: false, playing: false)
                SCNTransaction.flush()
                let snapshot = canvas.snapshot()
                if size.width == 530, revision == 0,
                   let path = ProcessInfo.processInfo.environment["MONITOR_SNAPSHOT_PATH"],
                   let tiff = snapshot.tiffRepresentation,
                   let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
                    try png.write(to: URL(fileURLWithPath: path))
                }
                func check(_ point: SCNVector3) {
                    let screen = canvas.projectPoint(point)
                    precondition(screen.x > 1 && screen.x < canvas.bounds.width - 1 &&
                        screen.y > 1 && screen.y < canvas.bounds.height - 1,
                        "Sphere, channel labels and halos must fit inside tall, square and wide monitor panes")
                }
                for axis in [SCNVector3(2,0,0), SCNVector3(-2,0,0), SCNVector3(0,2,0),
                             SCNVector3(0,-2,0), SCNVector3(0,0,2), SCNVector3(0,0,-2)] { check(axis) }
                for speaker in speakers {
                    let marker = canvas.scene!.rootNode.childNode(withName: speaker.id, recursively: false)!
                    marker.enumerateChildNodes { node, _ in
                        guard node.geometry != nil else { return }
                        let box = node.boundingBox
                        for x in [box.min.x, box.max.x] {
                            for y in [box.min.y, box.max.y] {
                                for z in [box.min.z, box.max.z] {
                                    check(node.presentation.convertPosition(SCNVector3(x,y,z), to: nil))
                                }
                            }
                        }
                    }
                }
            }
        }
        window.setContentSize(CGSize(width: 1100, height: 700))
        canvas.update(points, yaw: yaw, pitch: pitch, revision: 0, animates: false, playing: false)
        print("PASS native projection fits sphere, labels and halos across tall/square/wide panes and three viewing angles")
        for size in [CGSize(width: 530, height: 640), CGSize(width: 1100, height: 340)] {
            window.setContentSize(size); canvas.layoutSubtreeIfNeeded()
            let axis = SCNVector3(1, 0, 0), origin = SCNVector3Zero
            func projectedRadius() -> CGFloat {
                let a = canvas.projectPoint(axis), b = canvas.projectPoint(origin)
                return hypot(a.x - b.x, a.y - b.y)
            }
            canvas.zoom = 1; SCNTransaction.flush()
            let baseline = projectedRadius()
            canvas.zoom = 1.5; SCNTransaction.flush()
            precondition(abs(projectedRadius() / baseline - 1.5) < 0.01,
                         "Zoom must scale actual projection without changing camera angles")
            canvas.zoom = 1; SCNTransaction.flush()
        }
        window.setContentSize(CGSize(width: 1100, height: 700)); canvas.layoutSubtreeIfNeeded()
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

        // Measure submitted native frames, not just time spent assigning nodes.
        // Signal refresh samples its provider without a SwiftUI updateNSView tick.
        let probe = MonitorFrameProbe()
        canvas.delegate = probe
        var signalSamples = 0
        canvas.frameProvider = {
            signalSamples += 1
            return points.map { point in
                var point = point
                point.level = Float((sin(CACurrentMediaTime() * 4 + Double(point.ordinal)) + 1) * 0.3)
                return point
            }
        }
        canvas.update(points, yaw: 0, pitch: 0, revision: 1, animates: false, playing: true)
        try await Task.sleep(for: .milliseconds(500))
        probe.reset()
        try await Task.sleep(for: .seconds(2))
        let samples = probe.intervals.sorted()
        report("FRAME PROBE signal samples \(signalSamples), rendered intervals \(samples.count), window visible \(window.occlusionState.contains(.visible))")
        precondition(signalSamples > 30 && samples.count > 30, "Native monitor must sample signals and render without SwiftUI ticks")
        print(String(format: "RENDER %d intervals / 2 s; median %.2f ms, p95 %.2f ms, >25 ms %d; %d native signal samples", samples.count,
                     samples[samples.count / 2], samples[Int(Double(samples.count - 1) * 0.95)],
                     samples.filter { $0 > 25 }.count, signalSamples))
        canvas.update(points, yaw: 0, pitch: 0, revision: 1, animates: false, playing: false)
        let pausedSamples = signalSamples
        try await Task.sleep(for: .milliseconds(100))
        precondition(signalSamples == pausedSamples, "Paused/hidden monitor must stop sampling")
        canvas.delegate = nil
        canvas.frameProvider = nil

        let room = SpeakerRoomSceneCanvas(frame: canvas.bounds)
        window.contentView = room
        room.updateSurfaceColor(for: .light)
        room.updateSpeakers(SpeakerMonitorLayout(), visible: false)
        room.showsObjectNumbers = true
        room.objectsAnimating = true
        room.objectFrameProvider = {
            (1...15).map { index in
                let t = CACurrentMediaTime() * 0.6 + Double(index)
                return ADMObjectPosition(id: "test.\(index)", name: "Object \(index)",
                    x: sin(t) * 0.8, y: cos(t) * 0.8, z: (sin(t * 0.5) + 1) / 2,
                    level: 0.1, ordinal: index)
            }
        }
        room.updateCamera()
        room.updateObjects(room.objectFrameProvider!())
        let sphere = room.scene!.rootNode.childNode(withName: "Object 1", recursively: false)!
            .childNode(withName: "ADMObjectSphere", recursively: false)!
        let material = sphere.geometry!.firstMaterial!
        let tint = (material.diffuse.contents as! NSColor).usingColorSpace(.deviceRGB)!
        precondition(tint.blueComponent > 0.95 && tint.greenComponent > 0.7,
                     "Light Logic spheres must use the brighter blue tint")
        precondition((material.value(forKey: "logicCoreLift") as! NSNumber).doubleValue >= 0.35,
                     "The shaded core must brighten with the light appearance")
        room.delegate = probe
        room.updateDisplayLink()
        try await Task.sleep(for: .milliseconds(500))
        probe.reset()
        try await Task.sleep(for: .seconds(2))
        let roomFrames = probe.intervals.sorted()
        report("LOGIC FRAME PROBE \(roomFrames.count) intervals, 15 moving objects with numbers")
        precondition(roomFrames.count > 30, "Logic scene must keep rendering moving objects")
        report(String(format: "LOGIC RENDER median %.2f ms, p95 %.2f ms, >25 ms %d", roomFrames[roomFrames.count / 2],
                      roomFrames[Int(Double(roomFrames.count - 1) * 0.95)], roomFrames.filter { $0 > 25 }.count))
        // Exercise preset motion independently of the main-run-loop signal
        // sampler. SwiftUI/layout work must not stop the camera render action.
        for style in [ObjectMonitorStyle.logicPro, .dolbyAtmosRenderer, .dolbyReferencePlayerPerson] {
            room.updateMonitorStyle(style)
            room.yaw = -0.8; room.pitch = 0.3; room.updateCamera()
            var orbitCallbacks = 0
            room.onOrbitChanged = { _, _ in orbitCallbacks += 1 }
            let target = SpeakerMonitorViewpoint.Orbit(yaw: 0.7,
                pitch: style == .dolbyReferencePlayerPerson ? .pi / 2 : 0.1, zoom: 1)
            room.updateOrbitTransition(.init(target: target, duration: 0.6))
            try await Task.sleep(for: .milliseconds(100))
            let before = room.pointOfView!.presentation.simdWorldPosition
            let framesBefore = probe.intervals.count
            simulateLayoutWork()
            let after = room.pointOfView!.presentation.simdWorldPosition
            precondition(simd_distance(before, after) > 0.01,
                         "Camera preset must advance even while the main thread is busy")
            precondition(probe.intervals.count > framesBefore + 2,
                         "Camera must submit native rendered frames during main-thread layout work")
            try await Task.sleep(for: .milliseconds(600))
            precondition(abs(room.yaw - target.yaw) < 0.001 && abs(room.pitch - target.pitch) < 0.001,
                         "Native orbit must settle on the exact selected preset")
            precondition(orbitCallbacks < 12, "Angle labels must not invalidate SwiftUI on every camera frame")
            room.updateOrbitTransition(.init(target: .init(yaw: -1, pitch: 0.4, zoom: 1), duration: 0.6))
            try await Task.sleep(for: .milliseconds(120))
            let interrupted = room.pointOfView!.simdWorldPosition
            room.updateOrbitTransition(.init(target: target, duration: 0.4))
            precondition(simd_distance(interrupted, room.pointOfView!.simdWorldPosition) < 0.0001,
                         "Rapid preset changes must start at the current native camera, without jumping")
            let beforeDrag = room.pointOfView!.simdWorldPosition
            room.mouseDown(with: event)
            precondition(simd_distance(beforeDrag, room.pointOfView!.simdWorldPosition) < 0.0001,
                         "Dragging must interrupt an orbit at its current rendered position")
            let drag = NSEvent.mouseEvent(with: .leftMouseDragged,
                location: NSPoint(x: 25, y: 10), modifierFlags: [], timestamp: 1,
                windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
            room.mouseDragged(with: drag)
            precondition(simd_distance(beforeDrag, room.pointOfView!.simdWorldPosition) > 0.01,
                         "Each mouse drag must update the camera immediately without a display callback")
            room.mouseUp(with: drag)
            room.updateOrbitTransition(nil)
            report("PASS \(style.displayName) camera keeps rendering through 120 ms main-thread work; exact preset endpoint")
        }
        room.onOrbitChanged = nil
        room.stopDisplayLink()
        room.objectsAnimating = false
        room.objectFrameProvider = nil
        room.delegate = nil
        try await verifyADMRefresh()
    }

    @MainActor static func verifyFixedCameras() {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 220, height: 150),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let down = NSEvent.mouseEvent(with: .leftMouseDown, location: .zero, modifierFlags: [],
            timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        let drag = NSEvent.mouseEvent(with: .leftMouseDragged, location: CGPoint(x: 70, y: 35), modifierFlags: [],
            timestamp: 1, windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
        for top in [false, true] {
            let room = SpeakerRoomSceneCanvas(frame: .zero)
            window.contentView = room
            room.cameraInteractionEnabled = false
            room.synchronizeOrbit(yaw: top ? 0 : SpeakerMonitorViewpoint.angleYaw,
                                  pitch: top ? .pi / 2 : SpeakerMonitorViewpoint.anglePitch, zoom: 1, animating: false)
            room.updateCamera()
            let yaw = room.yaw, pitch = room.pitch, zoom = room.zoom
            var callbacks = 0
            room.onOrbitChanged = { _, _ in callbacks += 1 }
            room.mouseDown(with: down); room.mouseDragged(with: drag); room.mouseUp(with: drag)
            precondition(room.yaw == yaw && room.pitch == pitch && room.zoom == zoom && callbacks == 0
                         && !room.acceptsFirstResponder, "Fixed room views must ignore camera input")
            room.stopDisplayLink()
            let sphere = RASphericalMonitorCanvas(top: top)
            window.contentView = sphere
            sphere.cameraInteractionEnabled = false
            sphere.update([], yaw: yaw, pitch: pitch, revision: 0, animates: false, playing: false)
            let original = sphere.pointOfView!.parent!.simdTransform
            sphere.mouseDown(with: down); sphere.mouseDragged(with: drag); sphere.mouseUp(with: drag)
            sphere.rotateCamera(dx: 70, dy: 35)
            precondition(sphere.pointOfView!.parent!.simdTransform == original,
                         "Fixed spherical angle and Top views must ignore dragging")
            sphere.stopSignalUpdates()
        }
        report("PASS compact 3D/Top camera locks for room and spherical monitors")
    }

    @MainActor static func simulateLayoutWork() {
        Thread.sleep(forTimeInterval: 0.12)
    }

    @MainActor static func verifyADMRefresh() async throws {
        // A generated three-second ADM fixture exercises the changed timer and
        // sample clock without decoding or copying any of the user's music.
        func word<T: FixedWidthInteger>(_ value: T) -> Data {
            var value = value.littleEndian
            return withUnsafeBytes(of: &value) { Data($0) }
        }
        func chunk(_ id: String, _ data: Data) -> Data {
            Data(id.utf8) + word(UInt32(data.count)) + data + (data.count & 1 == 0 ? Data() : Data([0]))
        }
        func padded(_ text: String, _ count: Int) -> Data { Data(text.utf8) + Data(repeating: 0, count: count - text.utf8.count) }
        let channels = [("AC_00011001", "DirectSpeakers", "RC_L"), ("AC_00031001", "Objects", "Object 1")]
        var xml = "<audioFormatExtended>", chna = word(UInt16(2)) + word(UInt16(2))
        for (i, channel) in channels.enumerated() {
            xml += """
            <audioChannelFormat audioChannelFormatID="\(channel.0)" typeDefinition="\(channel.1)" audioChannelFormatName="\(channel.2)">
              <audioBlockFormat rtime="00:00:00.00000" duration="00:00:03.00000"><cartesian>1</cartesian><position coordinate="X">-0.5</position><position coordinate="Y">1</position><position coordinate="Z">0</position></audioBlockFormat>
            </audioChannelFormat>
            """
            chna += word(UInt16(i + 1)) + padded(String(format: "ATU_%08d", i + 1), 12) + padded(channel.0, 14) + padded("AP_00011001", 11) + Data([0])
        }
        xml += "</audioFormatExtended>"
        var pcm = Data(count: 144_000 * 2 * 4)
        pcm.withUnsafeMutableBytes { raw in
            let samples = raw.bindMemory(to: Float.self)
            for index in samples.indices { samples[index] = Float(sin(Double(index / 2) * 0.02) * 0.01) }
        }
        let format = word(UInt16(3)) + word(UInt16(2)) + word(UInt32(48_000)) + word(UInt32(384_000)) + word(UInt16(8)) + word(UInt16(32))
        let body = chunk("fmt ", format) + chunk("data", pcm) + chunk("axml", Data(xml.utf8)) + chunk("chna", chna)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("monitor-refresh-\(UUID().uuidString).wav")
        try (Data("RIFF".utf8) + word(UInt32(body.count + 4)) + Data("WAVE".utf8) + body).write(to: url)
        let player = PlaybackModel(resources: URL(fileURLWithPath: "/no-external-engines"))
        defer { player.clearPlaylist(); try? FileManager.default.removeItem(at: url) }
        player.volume = 0
        player.select(url)
        let deadline = Date().addingTimeInterval(10)
        while player.elapsed < 0.2 && Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
        precondition(player.isADMBWF && !player.isDecoding && player.objectPositions.count == 1,
                     "Native ADM playback must retain its object and bed metadata")
        player.pause()
        let frozen = player.elapsed
        try await Task.sleep(for: .milliseconds(100))
        precondition(player.elapsed == frozen, "Pausing must freeze the sample clock")
        player.seek(to: 1.5)
        while player.isDecoding && Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
        precondition(player.paused && abs(player.elapsed - 1.5) < 0.01 && player.objectPositions.count == 1)
        player.pause()
        while player.playing && Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
        precondition(!player.playing && player.status == "播放结束", "ADM must finish automatically after a paused seek")
        report("PASS native ADM PCM/object readiness, sample-clock pause, paused seek, resume and automatic end")
    }

    static func main() {
        setbuf(stdout, nil)
        NSApplication.shared.setActivationPolicy(.regular)
        Task { @MainActor in
            do {
                if CommandLine.arguments.contains("--fixed-cameras") { verifyFixedCameras() }
                else { try await run() }
                exit(0)
            }
            catch { print("FAIL monitor performance: \(error)"); exit(1) }
        }
        NSApplication.shared.run()
    }
}
