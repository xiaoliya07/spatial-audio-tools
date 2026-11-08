import AppKit
import SceneKit

// Compile with SpeakerMonitorLayout, SpeakerMonitorViewpoint, MonitorCameraTransition, SpeakerRoomGeometry and SpeakerRoomSceneView.
// The acceptance table is the user's monitor coordinates, not SceneKit/grid coordinates.
@main
struct VerifySpeakerMonitor {
    @MainActor static func main() {
        _ = NSApplication.shared
        let expected: [String: SIMD3<Double>] = [
            "L": [-100, 100, 0], "R": [100, 100, 0], "C": [0, 100, 0],
            "Ls": [-100, 0, 0], "Rs": [100, 0, 0],
            "Lrs": [-100, -100, 0], "Rrs": [100, -100, 0],
            "Lw": [-100, 610.0 / 9.0, 0], "Rw": [100, 610.0 / 9.0, 0],
            "Ltf": [-100, 100, 100], "Rtf": [100, 100, 100],
            "Ltm": [100, 0, 100], "Rtm": [-100, 0, 100],
            "Ltr": [-100, -100, 100], "Rtr": [100, -100, 100]
        ]
        let view = SpeakerRoomSceneCanvas(frame: NSRect(x: 0, y: 0, width: 480, height: 400))
        let root = view.scene!.rootNode
        let full = SpeakerMonitorLayout()
        let snapshotDirectory = CommandLine.arguments.dropFirst().first.map { URL(fileURLWithPath: $0, isDirectory: true) }
        if let snapshotDirectory {
            try! FileManager.default.createDirectory(at: snapshotDirectory, withIntermediateDirectories: true)
        }
        func saveSnapshot(_ name: String) {
            guard let snapshotDirectory else { return }
            let bitmap = NSBitmapImageRep(data: view.snapshot().tiffRepresentation!)!
            try! bitmap.representation(using: .png, properties: [:])!.write(to: snapshotDirectory.appendingPathComponent(name + ".png"))
        }
        func foregroundSamples(_ image: NSImage, threshold: CGFloat = 0.06) -> Int {
            let pixels = NSBitmapImageRep(data: image.tiffRepresentation!)!
            let background = pixels.colorAt(x: 0, y: 0)!.usingColorSpace(.deviceRGB)!
            var count = 0
            for row in 0..<24 {
                for column in 0..<32 {
                    let x = Int((Double(column) + 0.5) / 32 * Double(pixels.pixelsWide))
                    let y = Int((Double(row) + 0.5) / 24 * Double(pixels.pixelsHigh))
                    let color = pixels.colorAt(x: x, y: y)!.usingColorSpace(.deviceRGB)!
                    let difference = abs(color.redComponent - background.redComponent)
                        + abs(color.greenComponent - background.greenComponent)
                        + abs(color.blueComponent - background.blueComponent)
                    if difference > threshold { count += 1 }
                }
            }
            return count
        }
        func pixelColor(at worldPoint: SCNVector3, in image: NSImage) -> SIMD3<Double> {
            let point = view.projectPoint(worldPoint)
            let bitmap = NSBitmapImageRep(data: image.tiffRepresentation!)!
            let x = Int(point.x / view.bounds.width * CGFloat(bitmap.pixelsWide))
            let y = Int((1 - point.y / view.bounds.height) * CGFloat(bitmap.pixelsHigh))
            precondition(x >= 0 && x < bitmap.pixelsWide && y >= 0 && y < bitmap.pixelsHigh)
            let color = bitmap.colorAt(x: x, y: y)!.usingColorSpace(.deviceRGB)!
            return SIMD3(Double(color.redComponent), Double(color.greenComponent), Double(color.blueComponent))
        }
        for input in [-100.0, -0.001, 0, 0.3, Double.pi / 2, 100] {
            let bounded = SpeakerMonitorViewpoint.boundedPitch(input)
            precondition(bounded >= SpeakerMonitorViewpoint.minimumPitch && bounded <= SpeakerMonitorViewpoint.maximumPitch)
            view.pitch = input
            precondition(view.pitch == bounded, "Scene camera must reject negative or excessive elevation")
            view.updateCamera()
        }
        for frame in 0...60 {
            let progress = Double(frame) / 60
            for (startPitch, targetPitch) in [(-0.5, 0.5), (0.5, -0.5), (0.5, Double.pi)] {
                let orbit = SpeakerMonitorViewpoint.interpolate(
                    from: .init(yaw: 0, pitch: startPitch, zoom: 1),
                    to: .init(yaw: 0, pitch: targetPitch, zoom: 1), progress: progress)
                precondition(orbit.pitch >= SpeakerMonitorViewpoint.minimumPitch - 1e-9 && orbit.pitch <= SpeakerMonitorViewpoint.maximumPitch + 1e-9,
                             "Animated transitions must stay within the elevation range")
            }
        }
        precondition(Set(full.configuredSpeakers.map(\.name)) == Set(expected.keys))
        for speaker in full.configuredSpeakers {
            precondition(speaker.position == expected[speaker.name]!, "Incorrect source coordinates: \(speaker.name)")
            let node = root.childNode(withName: speaker.name, recursively: false)!
            let p = node.position
            // Read back the actual node in display units: horizontal extents are ±100,
            // and the ceiling is 100. This catches double conversion and axis swaps.
            let actual = SIMD3(Double(p.x) * 50, -Double(p.z) * 50, Double(p.y) * 40)
            let target = expected[speaker.name]!
            for axis in 0..<3 {
                precondition(abs(actual[axis] - target[axis]) < 0.0001,
                             "Incorrect scene coordinates: \(speaker.name), \(actual)")
            }
        }
        precondition(root.childNode(withName: "LFE", recursively: true) == nil)

        let arrow = root.childNode(withName: "frontDirectionArrow", recursively: false)!
        precondition(arrow.position.x == 0 && arrow.position.y == 0 && arrow.position.z == 0)
        let source = arrow.geometry!.sources(for: .vertex)[0]
        func arrowVertex(_ index: Int) -> SIMD3<Float> {
            source.data.withUnsafeBytes { bytes in
                let offset = source.dataOffset + index * source.dataStride
                func component(_ axis: Int) -> Float {
                    let offset = offset + axis * source.bytesPerComponent
                    if source.bytesPerComponent == 4 { return bytes.loadUnaligned(fromByteOffset: offset, as: Float.self) }
                    return Float(bytes.loadUnaligned(fromByteOffset: offset, as: Double.self))
                }
                return SIMD3(component(0), component(1), component(2))
            }
        }
        let arrowTail = (arrowVertex(0) + arrowVertex(1)) / 2
        let arrowTip = arrowVertex(4)
        let direction = simd_normalize(arrowTip - arrowTail)
        let centerDirection = simd_normalize(root.childNode(withName: "C", recursively: false)!.simdPosition)
        precondition(simd_dot(direction, centerDirection) > 0.999, "Arrow must point toward C")
        let sceneRight = SIMD3<Float>(1, 0, 0)
        precondition(simd_dot(simd_cross(sceneRight, direction), SIMD3(0, 1, 0)) > 0,
                     "Right/forward/up must preserve handedness, not mirror the room")
        view.yaw = SpeakerMonitorViewpoint.overheadYaw
        view.pitch = .pi / 2 - 0.001
        view.updateCamera()
        let tipOnScreen = view.projectPoint(SCNVector3(arrowTip.x, arrowTip.y, arrowTip.z))
        let tailOnScreen = view.projectPoint(SCNVector3(arrowTail.x, arrowTail.y, arrowTail.z))
        precondition(tipOnScreen.y > tailOnScreen.y, "Forward arrow must point up in the overhead view")

        view.updateSpeakers(full)
        let pairs = [("L", "R"), ("Ls", "Rs"), ("Lrs", "Rrs"),
                     ("Lw", "Rw"), ("Ltf", "Rtf"), ("Ltr", "Rtr")]
        for (yaw, pitch) in [(0.0, 0.0), (0.0, 20 * .pi / 180),
                             (SpeakerMonitorViewpoint.angleYaw, SpeakerMonitorViewpoint.anglePitch)] {
            view.yaw = yaw
            view.pitch = pitch
            view.updateCamera()
            precondition(view.pointOfView!.position.z > 0, "0° must stay on the listener/rear side")
            for (left, right) in pairs {
                let l = view.projectPoint(root.childNode(withName: left, recursively: false)!.position)
                let r = view.projectPoint(root.childNode(withName: right, recursively: false)!.position)
                precondition(l.x < r.x, "Reversed 0°/oblique screen positions: \(left), \(right)")
            }
        }
        precondition(SpeakerMonitorViewpoint.degrees(for: SpeakerMonitorViewpoint.frontYaw) == 180)
        precondition(SpeakerMonitorViewpoint.degrees(for: SpeakerMonitorViewpoint.rearYaw) == 0)
        // Keep the user's intentionally reversed Ltm/Rtm pair in the 0° projection.
        view.yaw = 0
        view.pitch = 0
        view.updateCamera()
        let ltm = view.projectPoint(root.childNode(withName: "Ltm", recursively: false)!.position)
        let rtm = view.projectPoint(root.childNode(withName: "Rtm", recursively: false)!.position)
        precondition(rtm.x < ltm.x, "Keep the user's Ltm/Rtm coordinate table")
        for (yaw, axis, sign) in [(SpeakerMonitorViewpoint.frontYaw, 2, -1.0),
                                 (SpeakerMonitorViewpoint.rearYaw, 2, 1.0),
                                 (SpeakerMonitorViewpoint.leftYaw, 0, -1.0),
                                 (SpeakerMonitorViewpoint.rightYaw, 0, 1.0)] {
            view.yaw = yaw
            view.pitch = 0
            view.updateCamera()
            precondition(Double(view.pointOfView!.simdPosition[axis]) * sign > 0, "Incorrect camera side for yaw \(yaw)")
            if axis == 2 {
                // The front camera must stand on the Center speaker side of the room;
                // the rear camera must stand on the opposite side.
                let center = root.childNode(withName: "C", recursively: false)!.simdPosition
                let alignment = simd_dot(view.pointOfView!.simdPosition, center)
                precondition(alignment * Float(-sign) > 0, "Front/rear must agree with Center")
                for (left, right) in pairs {
                    let l = view.projectPoint(root.childNode(withName: left, recursively: false)!.position)
                    let r = view.projectPoint(root.childNode(withName: right, recursively: false)!.position)
                    precondition((r.x - l.x) * CGFloat(sign) > 0, "Camera must reverse screen order when viewed from the opposite side")
                }
            }
        }

        let start = SpeakerMonitorViewpoint.Orbit(yaw: SpeakerMonitorViewpoint.angleYaw,
                                                  pitch: SpeakerMonitorViewpoint.anglePitch, zoom: 1)
        let target = SpeakerMonitorViewpoint.Orbit(yaw: 0, pitch: 0, zoom: 1)
        var previousYaw = start.yaw
        var orbitRadius: Float?
        for frame in 0...60 {
            let orbit = SpeakerMonitorViewpoint.interpolate(from: start, to: target, progress: Double(frame) / 60)
            precondition(orbit.yaw >= previousYaw - 1e-10 && orbit.yaw <= 1e-10)
            previousYaw = orbit.yaw
            view.yaw = orbit.yaw
            view.pitch = orbit.pitch
            view.zoom = orbit.zoom
            view.updateCamera()
            let radius = simd_length(view.pointOfView!.simdPosition - SIMD3(0, 1.25, 0))
            if let orbitRadius { precondition(abs(radius - orbitRadius) < 0.0001, "Camera must follow a drag arc") }
            else { orbitRadius = radius }
            if frame == 30 {
                precondition(orbit.yaw > start.yaw && orbit.yaw < target.yaw, "Midpoint must not jump to the target")
            }
        }
        let acrossZero = SpeakerMonitorViewpoint.interpolate(
            from: .init(yaw: 350 * .pi / 180, pitch: 0, zoom: 1),
            to: .init(yaw: 10 * .pi / 180, pitch: 0, zoom: 1), progress: 0.5)
        precondition(abs(acrossZero.yaw - 2 * .pi) < 0.0001, "Use the short arc across 0°, not a full revolution")

        view.yaw = SpeakerMonitorViewpoint.angleYaw
        view.pitch = SpeakerMonitorViewpoint.anglePitch
        let originalNodes = root.childNodes.map(ObjectIdentifier.init)
        view.viewWillStartLiveResize()
        precondition(view.rendersContinuously, "Live resizing needs a continuous presentation loop")
        for size in [NSSize(width: 480, height: 400), NSSize(width: 440, height: 360),
                     NSSize(width: 380, height: 330), NSSize(width: 320, height: 280),
                     NSSize(width: 480, height: 420), NSSize(width: 800, height: 300)] {
            view.setFrameSize(size)
            precondition(foregroundSamples(view.snapshot()) > 20, "Empty rendered frame during resize at \(size)")
            precondition(root.childNodes.map(ObjectIdentifier.init) == originalNodes, "Resize must retain the scene")
        }
        view.viewDidEndLiveResize()
        precondition(!view.rendersContinuously, "Return to idle rendering after resize")

        let ceiling = root.childNode(withName: "roomCeiling", recursively: false)!
        precondition(abs(Double(ceiling.position.y) - SpeakerRoomGeometry.height) < 0.0001)
        // At eye level the visible underside must match the walls, rather than just
        // exist as an almost invisible translucent plane. Sample actual rendered pixels.
        view.setFrameSize(NSSize(width: 480, height: 400))
        for yaw in stride(from: 0.0, to: 2 * Double.pi, by: Double.pi / 2) {
            view.yaw = yaw
            view.pitch = 0
            view.updateCamera()
            let frame = view.snapshot()
            let roofColor = pixelColor(at: SCNVector3(0, SpeakerRoomGeometry.height, 0), in: frame)
            let wallColor = pixelColor(at: SCNVector3(-2 * sin(yaw), SpeakerRoomGeometry.height / 2, -2 * cos(yaw)), in: frame)
            precondition(simd_length(roofColor - wallColor) < 0.025,
                         "Eye-level ceiling must have the same blue-gray fill as walls: \(roofColor), \(wallColor)")
        }
        // Render the ceiling alone. Nonempty full-room snapshots cannot prove that
        // the top has color; this detects missing geometry and back-face culling.
        let visibility = root.childNodes.map { ($0, $0.isHidden) }
        for node in root.childNodes where node !== view.pointOfView && node !== ceiling { node.isHidden = true }
        var ceilingFrames = 0
        for pitch in [0.0, 0.035, 0.35, 0.8, 1.2, SpeakerMonitorViewpoint.maximumPitch] {
            for yaw in stride(from: 0.0, to: 2 * Double.pi, by: Double.pi / 2) {
                view.yaw = yaw
                view.pitch = pitch
                view.updateCamera()
                precondition(foregroundSamples(view.snapshot(), threshold: 0.03) > 15,
                             "Ceiling lost its color at yaw \(yaw), pitch \(pitch)")
                ceilingFrames += 1
            }
        }
        for (node, hidden) in visibility { node.isHidden = hidden }
        for (name, yaw, pitch) in [("angle", SpeakerMonitorViewpoint.angleYaw, SpeakerMonitorViewpoint.anglePitch),
                                   ("front", SpeakerMonitorViewpoint.frontYaw, 0.0),
                                   ("rear", SpeakerMonitorViewpoint.rearYaw, 0.0),
                                   ("overhead", SpeakerMonitorViewpoint.overheadYaw, SpeakerMonitorViewpoint.maximumPitch),
                                   ("left", SpeakerMonitorViewpoint.leftYaw, 0.0)] {
            view.yaw = yaw
            view.pitch = pitch
            view.updateCamera()
            saveSnapshot(name)
        }

        typealias Group = SpeakerMonitorLayout.Group
        let groundPresets: [Int: Set<Group>] = [
            1: [.center], 2: [.front], 3: [.front, .center],
            5: [.front, .center, .rear], 7: [.front, .center, .surround, .rear],
            9: [.front, .center, .surround, .rear, .wide]
        ]
        let groundNames: [Int: Set<String>] = [
            1: ["C"], 2: ["L", "R"], 3: ["L", "R", "C"],
            5: ["L", "R", "C", "Lrs", "Rrs"],
            7: ["L", "R", "C", "Ls", "Rs", "Lrs", "Rrs"],
            9: ["L", "R", "C", "Ls", "Rs", "Lrs", "Rrs", "Lw", "Rw"]
        ]
        let topPresets: [Int: Set<Group>] = [
            0: [], 2: [.topMiddle], 4: [.topFront, .topRear], 6: [.topFront, .topMiddle, .topRear]
        ]
        let topNames: [Int: Set<String>] = [
            0: [], 2: ["Ltm", "Rtm"], 4: ["Ltf", "Rtf", "Ltr", "Rtr"],
            6: ["Ltf", "Rtf", "Ltm", "Rtm", "Ltr", "Rtr"]
        ]
        let speakerNames = Set(expected.keys)
        func shownNames() -> Set<String> {
            Set(root.childNodes.compactMap { node in
                speakerNames.contains(node.name ?? "") && !node.isHidden ? node.name : nil
            })
        }
        func verifyState(_ layout: SpeakerMonitorLayout) {
            precondition([1, 2, 3, 5, 7, 9].contains(layout.groundCount), "Ground edits must not produce 0/4/6/8 channels")
            precondition([0, 2, 4, 6].contains(layout.topCount))
            precondition(layout.isEnabled(.center) == (layout.groundCount != 2), "Center must be on for mono/multichannel, off for stereo")
            precondition(!layout.canToggle(.center), "Center must always be locked")
            view.updateSpeakers(layout)
            let names = shownNames()
            precondition(names == Set(layout.visibleSpeakers.map(\.name)), "Scene must follow the active configuration")
            precondition(names.count == layout.groundCount + layout.topCount, "Displayed counts must match actual scene nodes")
            precondition(names.contains("C") == (layout.groundCount != 2))
            if layout.groundCount == 1 {
                precondition(names.subtracting(topNames[6]!) == ["C"], "Mono ground output must contain only Center")
            }
            precondition(!names.contains("LFE"))
        }

        precondition(SpeakerMonitorLayout.groundOptions == [1, 2, 3, 5, 7, 9])
        precondition(root.childNode(withName: "Mono", recursively: false) == nil, "Use C for mono, not a separate speaker")
        let shortcutTitles = ["单声道 (1.0)", "立体声 (2.0)", "5.1", "5.1.2", "5.1.4",
                              "7.1", "7.1.2", "7.1.4", "7.1.6", "9.1", "9.1.2", "9.1.4", "9.1.6"]
        let shortcutCounts = [(1, 0, 0), (2, 0, 0), (5, 1, 0), (5, 1, 2), (5, 1, 4),
                              (7, 1, 0), (7, 1, 2), (7, 1, 4), (7, 1, 6),
                              (9, 1, 0), (9, 1, 2), (9, 1, 4), (9, 1, 6)]
        precondition(SpeakerMonitorLayout.presets.map(\.title) == shortcutTitles, "All requested shortcuts must be present, in order")
        for (preset, counts) in zip(SpeakerMonitorLayout.presets, shortcutCounts) {
            var layout = SpeakerMonitorLayout()
            layout.select(preset)
            precondition(layout.groundCount == counts.0 && layout.lfeCount == counts.1 && layout.topCount == counts.2)
            verifyState(layout)
            precondition(shownNames() == groundNames[counts.0]!.union(topNames[counts.2]!), "Wrong scene for shortcut \(preset.title)")
            precondition(SpeakerMonitorLayout.presets.filter { layout.matches($0) }.map(\.id) == [preset.id], "Only the selected canonical shortcut should be highlighted")
            saveSnapshot("preset-" + preset.id)
        }

        var combinations = 0
        var switchEdits = 0
        for ground in [1, 2, 3, 5, 7, 9] {
            for lfe in [0, 1] {
                for top in [0, 2, 4, 6] {
                    let original = SpeakerMonitorLayout(groundCount: ground, lfeCount: lfe, topCount: top)
                    var expectedGroups = groundPresets[ground]!.union(topPresets[top]!)
                    if lfe == 1 { expectedGroups.insert(.lfe) }
                    precondition(Set(Group.allCases.filter { original.isEnabled($0) }) == expectedGroups,
                                 "Count menus must select the corresponding switches")
                    verifyState(original)
                    let originalNames = groundNames[ground]!.union(topNames[top]!)
                    precondition(shownNames() == originalNames, "Wrong scene for count menus \(ground).\(lfe).\(top)")
                    for group in Group.allCases {
                        for enabled in [false, true] {
                            var edited = original
                            edited.setEnabled(enabled, for: group)
                            if !original.canToggle(group) || enabled == original.isEnabled(group) {
                                precondition(edited == original, "Locked and unchanged switches must preserve the layout")
                            } else {
                                precondition(edited.isEnabled(group) == enabled, "An unlocked switch must apply the requested state")
                            }
                            if !Group.groundGroups.contains(group) {
                                precondition(edited.groundCount == ground, "LFE/top changes must preserve ground speakers")
                            }
                            if !Group.topGroups.contains(group) {
                                precondition(edited.topCount == top, "Ground/LFE changes must preserve top speakers")
                            }
                            if group != .lfe { precondition(edited.lfeCount == lfe) }
                            verifyState(edited)
                            switchEdits += 1
                        }
                    }
                    // Count selections must restore the canonical positions after manual edits.
                    var restored = original
                    for group in Group.allCases { restored.setEnabled(false, for: group) }
                    verifyState(restored)
                    restored.groundCount = ground
                    restored.lfeCount = lfe
                    restored.topCount = top
                    precondition(restored == original)
                    combinations += 1
                }
            }
        }

        var custom = SpeakerMonitorLayout(groundCount: 1, lfeCount: 0, topCount: 0)
        custom.setEnabled(true, for: .wide)
        custom.setEnabled(true, for: .front)
        custom.setEnabled(true, for: .topFront)
        custom.setEnabled(true, for: .topMiddle)
        verifyState(custom)
        precondition(custom.groundCount == 5 && custom.topCount == 4)
        precondition(shownNames() == Set(["L", "R", "C", "Lw", "Rw", "Ltf", "Rtf", "Ltm", "Rtm"]))
        precondition(!SpeakerMonitorLayout.presets.contains { custom.matches($0) }, "Custom positions must not highlight a shortcut with different speakers")
        custom.topCount = 4
        verifyState(custom)
        precondition(shownNames() == Set(["L", "R", "C", "Lw", "Rw", "Ltf", "Rtf", "Ltr", "Rtr"]))
        custom.setEnabled(false, for: .front)
        verifyState(custom)
        precondition(custom.groundCount == 3 && shownNames().contains("C") && !shownNames().contains("L"))
        custom.setEnabled(false, for: .wide)
        verifyState(custom)
        precondition(custom.groundCount == 1 && shownNames() == Set(["C", "Ltf", "Rtf", "Ltr", "Rtr"]),
                     "Turning off the last ground pair must leave Center only")
        let preserved = custom
        for invalid in [-1, 0, 4, 6, 8, 10] {
            custom.groundCount = invalid
            precondition(custom == preserved, "Ground menu must reject illegal counts")
        }
        for invalid in [-1, 1, 3, 5, 8] {
            custom.topCount = invalid
            precondition(custom == preserved, "Top menu must reject illegal counts")
        }
        print("PASS: 13 layout shortcuts, \(combinations) count combinations, \(switchEdits) switch edits, 5.x rear-pair mapping, locked Center, legal ground counts, mono Center-only scene; coordinates, camera animation, 6 resize frames and \(ceilingFrames) ceiling renders")
    }
}
