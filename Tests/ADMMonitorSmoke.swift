import Foundation
import AppKit
import AVFoundation
import SceneKit
import SwiftUI
import simd

@main struct ADMMonitorSmoke {
    static func require(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        if !condition() { throw NSError(domain: "ADMMonitorSmoke", code: 1,
                                         userInfo: [NSLocalizedDescriptionKey: message]) }
    }

    static func orientationMatches(_ lhs: simd_quatf, _ rhs: simd_quatf) -> Bool {
        abs(simd_dot(lhs.vector, rhs.vector)) > 0.99999
    }

    static func main() {
        NSApplication.shared.setActivationPolicy(.prohibited)
        DispatchQueue.global().asyncAfter(deadline: .now() + 240) {
            FileHandle.standardError.write(Data("FAIL test watchdog: 240s timeout\n".utf8))
            exit(2)
        }
        Task { @MainActor in
            do { try await run(); exit(0) }
            catch { print("FAIL \(error)"); exit(1) }
        }
        NSApplication.shared.run()
    }

    static func changedPixels(_ a: NSImage, _ b: NSImage) -> Int {
        let first = NSBitmapImageRep(data: a.tiffRepresentation!)!
        let second = NSBitmapImageRep(data: b.tiffRepresentation!)!
        var changed = 0
        for y in 0..<first.pixelsHigh {
            for x in 0..<first.pixelsWide {
                let lhs = first.colorAt(x: x, y: y)!.usingColorSpace(.deviceRGB)!
                let rhs = second.colorAt(x: x, y: y)!.usingColorSpace(.deviceRGB)!
                if max(abs(lhs.redComponent - rhs.redComponent), abs(lhs.greenComponent - rhs.greenComponent),
                       abs(lhs.blueComponent - rhs.blueComponent)) > 0.04 { changed += 1 }
            }
        }
        return changed
    }

    static func changesInsideHead(open: NSImage, head: NSImage, grid: NSImage) -> Int {
        let images = [open, head, grid].map { NSBitmapImageRep(data: $0.tiffRepresentation!)! }
        let width = images[0].pixelsWide, height = images[0].pixelsHigh
        func difference(_ a: Int, _ b: Int, _ x: Int, _ y: Int) -> CGFloat {
            let lhs = images[a].colorAt(x: x, y: y)!.usingColorSpace(.deviceRGB)!
            let rhs = images[b].colorAt(x: x, y: y)!.usingColorSpace(.deviceRGB)!
            return max(abs(lhs.redComponent - rhs.redComponent), abs(lhs.greenComponent - rhs.greenComponent),
                       abs(lhs.blueComponent - rhs.blueComponent))
        }
        var changed = 0
        // Erode the head silhouette to exclude antialiasing at its outer edge.
        for y in 2..<(height - 2) {
            for x in 2..<(width - 2) {
                guard (-2...2).allSatisfy({ dy in (-2...2).allSatisfy { dx in difference(0, 1, x + dx, y + dy) > 0.04 } }) else { continue }
                if difference(1, 2, x, y) > 0.02 { changed += 1 }
            }
        }
        return changed
    }

    @MainActor static func checkRoomMeasurements(_ scene: SpeakerRoomSceneCanvas, screen: SCNNode) throws {
        let points: [String: SCNVector3] = [
            "L": SCNVector3(-1.5, 0, -2), "R": SCNVector3(1.5, 0, -2),
            "Lrs": SCNVector3(-1.5, 0, 2), "Rrs": SCNVector3(1.5, 0, 2),
            "Ltf": SCNVector3(-1.5, 2, -2), "Rtf": SCNVector3(1.5, 2, -2),
            "Ltr": SCNVector3(-1.5, 2, 2), "Rtr": SCNVector3(1.5, 2, 2)
        ]
        // Centerlines of the user's red overlay, extracted at the 1888×1342
        // comparison size. Test every room corner so no edge group gets ignored.
        let reference: [String: CGPoint] = [
            "L": CGPoint(x: 100.75, y: 811.57), "R": CGPoint(x: 774.45, y: 622.29),
            "Lrs": CGPoint(x: 1029.38, y: 1304.12), "Rrs": CGPoint(x: 1695.33, y: 899.92),
            "Ltf": CGPoint(x: 45.15, y: 193.66), "Rtf": CGPoint(x: 770.12, y: 129.74),
            "Ltr": CGPoint(x: 1048.15, y: 370.90), "Rtr": CGPoint(x: 1761.97, y: 226.05)
        ]
        let originalSize = scene.frame.size
        defer { scene.setFrameSize(originalSize); scene.updateCamera() }
        var maximumError = 0.0
        for size in [NSSize(width: 600, height: 400), NSSize(width: 900, height: 400), NSSize(width: 420, height: 500)] {
            scene.setFrameSize(size); scene.updateCamera()
            func project(_ position: SCNVector3) -> CGPoint {
                let p = scene.projectPoint(position)
                return CGPoint(x: p.x, y: scene.bounds.height - p.y)
            }
            let projected = points.mapValues(project)
            let count = CGFloat(reference.count)
            let center = reference.keys.reduce(CGPoint.zero) { total, key in
                CGPoint(x: total.x + projected[key]!.x / count, y: total.y + projected[key]!.y / count)
            }
            let referenceCenter = reference.values.reduce(CGPoint.zero) { total, p in
                CGPoint(x: total.x + p.x / count, y: total.y + p.y / count)
            }
            var numerator = 0.0, denominator = 0.0
            for (key, expected) in reference {
                let actual = projected[key]!
                numerator += (actual.x - center.x) * (expected.x - referenceCenter.x) +
                    (actual.y - center.y) * (expected.y - referenceCenter.y)
                denominator += pow(actual.x - center.x, 2) + pow(actual.y - center.y, 2)
            }
            let scale = numerator / denominator
            func aligned(_ p: CGPoint) -> CGPoint {
                CGPoint(x: (p.x - center.x) * scale + referenceCenter.x,
                        y: (p.y - center.y) * scale + referenceCenter.y)
            }
            let alignedPoints = projected.mapValues(aligned)
            for (key, expected) in reference {
                let actual = alignedPoints[key]!
                let error = hypot(actual.x - expected.x, actual.y - expected.y)
                maximumError = max(maximumError, error)
                try require(error < 12, "Reference silhouette corner \(key) differs by \(error) px")
            }
            let plane = screen.geometry as! SCNPlane
            func corner(_ x: Double, _ y: Double) -> CGPoint {
                aligned(project(screen.convertPosition(SCNVector3(x * Double(plane.width), y * Double(plane.height), 0),
                                                       to: scene.scene!.rootNode)))
            }
            let screenCorners = [corner(0.5, 0.5), corner(-0.5, 0.5), corner(0.5, -0.5), corner(-0.5, -0.5)]
            // The screen now lies on the front wall. Map its approved physical
            // bounds through the reference wall's homography, rather than using
            // the old screenshot coordinates of a screen floating 0.02 inward.
            let p00 = reference["Ltf"]!, p10 = reference["Rtf"]!
            let p11 = reference["R"]!, p01 = reference["L"]!
            let dx1 = p10.x - p11.x, dx2 = p01.x - p11.x
            let dy1 = p10.y - p11.y, dy2 = p01.y - p11.y
            let dx3 = p00.x - p10.x + p11.x - p01.x
            let dy3 = p00.y - p10.y + p11.y - p01.y
            let homographyDenominator = dx1 * dy2 - dx2 * dy1
            let g = (dx3 * dy2 - dx2 * dy3) / homographyDenominator
            let h = (dx1 * dy3 - dx3 * dy1) / homographyDenominator
            func referenceScreenCorner(x: Double, y: Double) -> CGPoint {
                let u = (x + 1.5) / 3, v = (2 - y) / 2
                let w = g * u + h * v + 1
                return CGPoint(x: ((p10.x - p00.x + g * p10.x) * u +
                                    (p01.x - p00.x + h * p01.x) * v + p00.x) / w,
                               y: ((p10.y - p00.y + g * p10.y) * u +
                                    (p01.y - p00.y + h * p01.y) * v + p00.y) / w)
            }
            let expectedScreen = [(-0.74951, 1.446335), (0.72511, 1.446335),
                                  (-0.74951, 0.573405), (0.72511, 0.573405)]
                .map { referenceScreenCorner(x: $0.0, y: $0.1) }
            for (actual, expected) in zip(screenCorners, expectedScreen) {
                try require(hypot(actual.x - expected.x, actual.y - expected.y) < 2,
                            "Reference screen corner must align with the underlying image: actual=\(actual), expected=\(expected), viewport=\(size)")
            }
            if size == originalSize, let path = ProcessInfo.processInfo.environment["SPATIAL_MONITOR_SNAPSHOT_DIR"] {
                let directory = URL(fileURLWithPath: path, isDirectory: true)
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                let data: [String: Any] = [
                    "corners": alignedPoints.mapValues { [$0.x, $0.y] },
                    "screen": screenCorners.map { [$0.x, $0.y] }
                ]
                try JSONSerialization.data(withJSONObject: data, options: [.prettyPrinted, .sortedKeys])
                    .write(to: directory.appendingPathComponent("room-aligned-points.json"))
            }
        }
        try require(maximumError < 2.5, "All Room corners must closely match the red overlay, maximum error \(maximumError) px")
        print("PASS red-overlay Room silhouette and screen in three viewport sizes: maximum corner error \(maximumError) px at 1888×1342")
    }

    static func checkObjectLayering(_ scene: SpeakerRoomSceneCanvas) throws {
        let root = scene.scene!.rootNode
        scene.yaw = 0; scene.pitch = 0; scene.updateCamera()
        var quiet = ADMObjectPosition(id: "quiet", name: "QuietLayer", x: 0.6, y: 0.18, z: 0.5, level: 0.1, ordinal: 1)
        var loud = ADMObjectPosition(id: "loud", name: "LoudLayer", x: 0.6, y: 0.2, z: 0.5, level: 0.8, ordinal: 7)
        let far = ADMObjectPosition(id: "far", name: "FarLayer", x: 0.6, y: 0.8, z: 0.5, level: 1, ordinal: 9)
        scene.updateObjects([quiet, loud, far])
        func sphere(_ name: String) -> SCNNode {
            root.childNode(withName: name, recursively: false)!.childNode(withName: "ADMObjectSphere", recursively: false)!
        }
        let quietSphere = sphere(quiet.name), loudSphere = sphere(loud.name), farSphere = sphere(far.name)
        try require(farSphere.renderingOrder < quietSphere.renderingOrder && quietSphere.renderingOrder < loudSphere.renderingOrder,
                    "Nearby objects stack by level while distant objects retain perspective")
        let positions = [quietSphere.simdWorldPosition, loudSphere.simdWorldPosition]
        // Use distinct constant colors to measure actual overlap compositing,
        // including the case where the louder sphere is geometrically farther.
        for (node, color) in [(quietSphere, NSColor.red), (loudSphere, NSColor.green)] {
            let material = node.geometry!.firstMaterial!
            material.lightingModel = .constant
            material.shaderModifiers = nil
            material.diffuse.contents = color
            material.specular.contents = NSColor.clear
        }
        func centerColor() -> NSColor {
            let projected = scene.projectPoint(loudSphere.worldPosition)
            let bitmap = NSBitmapImageRep(data: scene.snapshot().tiffRepresentation!)!
            let x = Int(projected.x / scene.bounds.width * CGFloat(bitmap.pixelsWide))
            let y = bitmap.pixelsHigh - 1 - Int(projected.y / scene.bounds.height * CGFloat(bitmap.pixelsHigh))
            return bitmap.colorAt(x: x, y: y)!.usingColorSpace(.deviceRGB)!
        }
        let green = centerColor()
        try require(green.greenComponent > 0.8 && green.redComponent < 0.2,
                    "Rendered overlap must show the louder rear sphere instead of the quieter foreground sphere")
        let stableOrder = [quietSphere.renderingOrder, loudSphere.renderingOrder, farSphere.renderingOrder]
        scene.updateObjects([far, loud, quiet])
        try require(stableOrder == [quietSphere.renderingOrder, loudSphere.renderingOrder, farSphere.renderingOrder],
                    "Overlap order must not depend on metadata array order")
        quiet.signalLevel = 0.9; loud.signalLevel = 0.01
        scene.updateObjects([far, quiet, loud])
        let red = centerColor()
        try require(quietSphere.renderingOrder > loudSphere.renderingOrder && red.redComponent > 0.8 && red.greenComponent < 0.2,
                    "Control-adjusted level changes must update both the layer and actual rendered pixel")
        try require(positions == [quietSphere.simdWorldPosition, loudSphere.simdWorldPosition],
                    "Layering must not change ADM coordinates or sphere clearance")
        scene.yaw = .pi; scene.updateCamera()
        try require(farSphere.renderingOrder > quietSphere.renderingOrder,
                    "Camera rotation must reorder separate groups even when metadata is unchanged")
        scene.updateObjects([])
        print("PASS nearby object layers: rendered louder priority, PCM controls, stable ties, unchanged coordinates, camera depth")
    }

    @MainActor static func checkObjectNumberLayout() throws {
        let scene = SpeakerRoomSceneCanvas(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
        scene.updateMonitorStyle(.dolbyAtmosRenderer)
        scene.showsObjectNumbers = true
        let objects = [
            ADMObjectPosition(id: "number-a", name: "Number A", x: 0.5, y: 0.5, z: 0.5, ordinal: 4),
            ADMObjectPosition(id: "number-b", name: "Number B", x: 0.5, y: 0.5, z: 0.5, ordinal: 9)
        ]
        scene.updateObjects(objects)
        scene.updateCamera()
        SCNTransaction.flush()
        let root = scene.scene!.rootNode
        let first = root.childNode(withName: "Number A", recursively: false)!
            .childNode(withName: "ADMObjectNumber", recursively: false)!
        let second = root.childNode(withName: "Number B", recursively: false)!
            .childNode(withName: "ADMObjectNumber", recursively: false)!
        try require(first.geometry?.firstMaterial?.readsFromDepthBuffer == false &&
                    second.geometry?.firstMaterial?.readsFromDepthBuffer == false,
                    "Object numbers must render in front of their spheres without changing their original scale")
        let a = scene.projectPoint(first.worldPosition)
        let b = scene.projectPoint(second.worldPosition)
        try require(hypot(a.x - b.x, a.y - b.y) >= 25,
                    "Coincident object numbers must remain separately readable in the projected monitor")
        print("PASS coincident Object numbers stay separated in the monitor projection")
    }

    static func bed712Fixture() -> Data {
        func word<T: FixedWidthInteger>(_ value: T) -> Data {
            var value = value.littleEndian
            return withUnsafeBytes(of: &value) { Data($0) }
        }
        func chunk(_ id: String, _ data: Data) -> Data {
            Data(id.utf8) + word(UInt32(data.count)) + data + (data.count & 1 == 0 ? Data() : Data([0]))
        }
        func padded(_ text: String, _ count: Int) -> Data {
            Data(text.utf8) + Data(repeating: 0, count: count - text.utf8.count)
        }
        // Deliberately shuffled source channels and legacy speaker aliases.
        let source: [(String, Double, Double, Double)] = [
            ("Rts", 1, 0, 1), ("Lss", -1, 0, 0), ("C", 0, 1, 0), ("LFE", 0, 0, 0),
            ("Rss", 1, 0, 0), ("L", -1, 1, 0), ("R", 1, 1, 0),
            ("Rrs", 1, -1, 0), ("Lrs", -1, -1, 0), ("Lts", -1, 0, 1)
        ]
        var xml = "<audioFormatExtended>", chna = word(UInt16(10)) + word(UInt16(10))
        for (index, speaker) in source.enumerated() {
            let channel = String(format: "AC_0001%04d", 1001 + index)
            xml += """
            <audioChannelFormat audioChannelFormatID="\(channel)" typeDefinition="DirectSpeakers" audioChannelFormatName="RC_\(speaker.0)">
              <audioBlockFormat><position coordinate="X">\(speaker.1)</position><position coordinate="Y">\(speaker.2)</position><position coordinate="Z">\(speaker.3)</position></audioBlockFormat>
            </audioChannelFormat>
            """
            chna += word(UInt16(index + 1)) + padded(String(format: "ATU_%08d", index + 1), 12) +
                padded(channel, 14) + padded("AP_00011001", 11) + Data([0])
        }
        xml += "</audioFormatExtended>"
        var pcm = Data(count: 96_000 * 10 * 4)
        pcm.withUnsafeMutableBytes { bytes in
            for frame in 0..<96_000 {
                for channel in source.indices {
                    bytes.storeBytes(of: Float(channel + 1) * 0.01, toByteOffset: (frame * 10 + channel) * 4, as: Float.self)
                }
            }
        }
        let format = word(UInt16(3)) + word(UInt16(10)) + word(UInt32(48_000)) + word(UInt32(1_920_000)) + word(UInt16(40)) + word(UInt16(32))
        let body = chunk("fmt ", format) + chunk("data", pcm) + chunk("axml", Data(xml.utf8)) + chunk("chna", chna)
        return Data("RIFF".utf8) + word(UInt32(body.count + 4)) + Data("WAVE".utf8) + body
    }

    @MainActor static func checkLogicRoomMeasurements(_ scene: SpeakerRoomSceneCanvas) throws {
        let originalSize = scene.frame.size
        defer { scene.setFrameSize(originalSize); scene.updateCamera() }
        scene.updateMonitorStyle(.logicPro)
        let preset = SpeakerMonitorViewpoint.anglePreset(for: .logicPro)
        scene.yaw = preset.yaw; scene.pitch = preset.pitch
        let points: [String: SCNVector3] = [
            "L": SCNVector3(-2, 0, -2), "R": SCNVector3(2, 0, -2),
            "Lrs": SCNVector3(-2, 0, 2), "Rrs": SCNVector3(2, 0, 2),
            "Ltf": SCNVector3(-2, 2.5, -2), "Rtf": SCNVector3(2, 2.5, -2),
            "Ltr": SCNVector3(-2, 2.5, 2), "Rtr": SCNVector3(2, 2.5, 2)
        ]
        // Centerlines sampled from the supplied 1910×1394 Logic reference.
        let reference: [String: CGPoint] = [
            "L": CGPoint(x: 177.351, y: 1048.828), "R": CGPoint(x: 855.718, y: 721.491),
            "Lrs": CGPoint(x: 1121.529, y: 1351.022), "Rrs": CGPoint(x: 1731.893, y: 944.685),
            "Ltf": CGPoint(x: 140.260, y: 340.393), "Rtf": CGPoint(x: 851.077, y: 98.281),
            "Ltr": CGPoint(x: 1129.474, y: 566.662), "Rtr": CGPoint(x: 1765.909, y: 263.031)
        ]
        var maximumError = 0.0
        for size in [NSSize(width: 600, height: 400), NSSize(width: 900, height: 400), NSSize(width: 420, height: 500)] {
            scene.setFrameSize(size); scene.updateCamera()
            let projected = points.mapValues { position in
                let p = scene.projectPoint(position)
                return CGPoint(x: p.x, y: scene.bounds.height - p.y)
            }
            let count = CGFloat(points.count)
            let center = projected.values.reduce(CGPoint.zero) { CGPoint(x: $0.x + $1.x / count, y: $0.y + $1.y / count) }
            let referenceCenter = reference.values.reduce(CGPoint.zero) { CGPoint(x: $0.x + $1.x / count, y: $0.y + $1.y / count) }
            var numerator = 0.0, denominator = 0.0
            for (key, expected) in reference {
                let p = projected[key]!
                numerator += (p.x - center.x) * (expected.x - referenceCenter.x) + (p.y - center.y) * (expected.y - referenceCenter.y)
                denominator += pow(p.x - center.x, 2) + pow(p.y - center.y, 2)
            }
            let scale = numerator / denominator
            let aligned = projected.mapValues { CGPoint(x: ($0.x - center.x) * scale + referenceCenter.x,
                                                        y: ($0.y - center.y) * scale + referenceCenter.y) }
            for (key, expected) in reference {
                let actual = aligned[key]!
                maximumError = max(maximumError, hypot(actual.x - expected.x, actual.y - expected.y))
            }
            if size == originalSize, let path = ProcessInfo.processInfo.environment["SPATIAL_MONITOR_SNAPSHOT_DIR"] {
                let directory = URL(fileURLWithPath: path, isDirectory: true)
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                let data: [String: Any] = ["corners": aligned.mapValues { [$0.x, $0.y] }, "scale": scale,
                                          "translation": [referenceCenter.x - center.x * scale, referenceCenter.y - center.y * scale]]
                try JSONSerialization.data(withJSONObject: data, options: [.prettyPrinted, .sortedKeys])
                    .write(to: directory.appendingPathComponent("logic-aligned-points.json"))
                let bitmap = NSBitmapImageRep(data: scene.snapshot().tiffRepresentation!)!
                try bitmap.representation(using: .png, properties: [:])!.write(to: directory.appendingPathComponent("logic-perspective.png"))
            }
        }
        try require(maximumError < 2, "Logic reference corners must remain within 2 px at all viewport aspect ratios: \(maximumError)")
        print("PASS Logic red-frame perspective in three viewport sizes: maximum corner error \(maximumError) px at 1910×1394")
    }

    @MainActor static func checkPersonStyle(_ scene: SpeakerRoomSceneCanvas) throws {
        scene.updateMonitorStyle(.dolbyAtmosRenderer)
        let root = scene.scene!.rootNode
        let head = root.childNode(withName: "FBHead", recursively: false)!
        let grid = root.childNode(withName: "roomFloorGrid", recursively: false)!
        let screen = root.childNode(withName: "rendererScreenGroup", recursively: true)!
        let floor = root.childNode(withName: "roomFloor", recursively: false)!
        let illumination = floor.geometry!.firstMaterial!.diffuse.contents as! NSImage
        let person = ObjectMonitorStyle.dolbyReferencePlayerPerson
        try require(ObjectMonitorStyle.allCases.contains(person) && person.displayName == "Dolby Atmos Renderer - Person",
                    "Person must be a selectable, persistent monitor style")
        scene.updateMonitorStyle(person)
        try require(!head.isHidden && head.simdPosition == SIMD3<Float>(0, 1, 0) && screen.isHidden && grid.isHidden,
                    "Person must center the listener and remove the screen without restoring Logic's floor grid")
        try require(head.childNode(withName: "FBHeadBottomCap", recursively: true) == nil,
                    "Listener must not have the extra circular cylinder below its neck")
        for appearance in [ColorScheme.light, .dark] {
            scene.updateSurfaceColor(for: appearance)
            let color = head.childNodes.first!.geometry!.firstMaterial!.diffuse.contents as! NSColor
            let rgb = color.usingColorSpace(.deviceRGB)!
            try require(abs(rgb.redComponent - rgb.greenComponent) < 0.001 && abs(rgb.greenComponent - rgb.blueComponent) < 0.001,
                        "Person listener must stay neutral grey in both appearances")
        }
        try require(floor.geometry!.firstMaterial!.diffuse.contents as! NSImage === illumination,
                    "Person must retain the Room's cached screen illumination")
        let preset = SpeakerMonitorViewpoint.anglePreset(for: person)
        scene.yaw = preset.yaw; scene.pitch = preset.pitch; scene.updateCamera()
        let positions = [0.0, 0.5, 1.0].enumerated().map { index, z in
            ADMObjectPosition(id: "person-\(index)", name: "PersonHeight\(index)", x: 0.7, y: 0, z: z, level: 0.1, ordinal: index + 1)
        }
        scene.updateObjects(positions)
        let nodes = positions.map { root.childNode(withName: $0.name, recursively: false)! }
        try require(nodes.map { $0.simdPosition.y } == [1, 1.5, 2] && nodes.allSatisfy { $0.simdPosition.x == 1.05 && $0.simdPosition.z == 0 },
                    "Person must map Z 0/50/100 to 50/75/100 while preserving X/Y")
        if let path = ProcessInfo.processInfo.environment["SPATIAL_MONITOR_SNAPSHOT_DIR"] {
            let data = NSBitmapImageRep(data: scene.snapshot().tiffRepresentation!)!.representation(using: .png, properties: [:])!
            try data.write(to: URL(fileURLWithPath: path).appendingPathComponent("reference-player-person.png"))
        }
        scene.updateMonitorStyle(.dolbyAtmosRenderer)
        try require(head.isHidden && !screen.isHidden && nodes.map { $0.simdPosition.y } == [0, 1, 2],
                    "Room must restore the screen and full-height coordinates")
        scene.updateMonitorStyle(person)
        try require(nodes.enumerated().allSatisfy { root.childNode(withName: positions[$0.offset].name, recursively: false) === $0.element },
                    "Style switching must reuse the object meshes")
        scene.updateMonitorStyle(.logicPro)
        try require(!head.isHidden && !grid.isHidden && screen.isHidden && abs(head.position.y - 0.375) < 0.00001,
                    "Logic must restore its original listener position and grid")
        scene.updateMonitorStyle(.dolbyAtmosRenderer)
        print("PASS Person style: centered head, screen removed, lighting retained, upper-half coordinates, stable meshes and restoration")
    }

    @MainActor static func checkObjectExtent(_ scene: SpeakerRoomSceneCanvas) throws {
        scene.updateMonitorStyle(.dolbyAtmosRenderer)
        scene.updateSurfaceColor(for: .dark)
        scene.showsObjectColors = false
        scene.showsObjectNumbers = true
        scene.updateSpeakers(SpeakerMonitorLayout(), visible: false)
        scene.yaw = SpeakerMonitorViewpoint.anglePreset(for: .dolbyAtmosRenderer).yaw
        scene.pitch = SpeakerMonitorViewpoint.anglePreset(for: .dolbyAtmosRenderer).pitch
        scene.updateCamera()
        var object = ADMObjectPosition(id: "size", name: "Size100", x: 0, y: 0, z: 0.5, level: 0.3, ordinal: 11)
        scene.updateObjects([object])
        let point = scene.snapshot()
        object.extent = SIMD3(repeating: 1)
        scene.updateObjects([object])
        let parent = scene.scene!.rootNode.childNode(withName: "Size100", recursively: false)!
        let overlay = parent.childNode(withName: "ADMObjectExtentOverlay", recursively: false)!
        let volume = overlay.childNode(withName: "ADMObjectExtent", recursively: false)!
        let rim = overlay.childNode(withName: "ADMObjectExtentRim", recursively: false)!
        let rimGeometry = rim.geometry as! SCNTorus
        let extentDisc = volume.geometry!
        let marker = parent.childNode(withName: "ADMObjectSphere", recursively: false)!
        let snapshot = scene.snapshot()
        try require(changedPixels(point, snapshot) > 1000, "Size 100 must produce a visible translucent volume around the small marker")
        // The fill is translucent: the room's own lighting gradient can reverse
        // the final pixel ordering. Check the fill gradient over a uniform
        // backdrop, while the snapshot above still checks the composed room.
        let backdropNodes = scene.scene!.rootNode.childNodes.filter {
            $0 !== parent && $0.camera == nil && $0.light == nil
        }.map { ($0, $0.isHidden) }
        for (node, _) in backdropNodes { node.isHidden = true }
        let rendered = NSBitmapImageRep(data: scene.snapshot().tiffRepresentation!)!
        for (node, hidden) in backdropNodes { node.isHidden = hidden }
        func extentPixel(_ radius: Float) -> NSColor {
            let position = volume.convertPosition(SCNVector3(radius, 0, 0), to: scene.scene!.rootNode)
            let projected = scene.projectPoint(position)
            let x = Int(projected.x / scene.bounds.width * CGFloat(rendered.pixelsWide))
            let y = rendered.pixelsHigh - 1 - Int(projected.y / scene.bounds.height * CGFloat(rendered.pixelsHigh))
            return rendered.colorAt(x: x, y: y)!.usingColorSpace(.deviceRGB)!
        }
        let innerFill = extentPixel(0.25), outerFill = extentPixel(0.8)
        try require(outerFill.redComponent + outerFill.greenComponent >
                    innerFill.redComponent + innerFill.greenComponent + 0.01,
                    "Extent fill must render subtly darker at the center than near the rim")
        try require(overlay.simdScale == SIMD3(repeating: 1) && volume.simdScale == SIMD3(repeating: 1) &&
                    rim.simdScale == SIMD3(repeating: 1) && marker.simdScale == SIMD3(repeating: 1) &&
                    abs((marker.geometry as! SCNSphere).radius - 0.098) < 0.00001 &&
                    (volume.geometry?.firstMaterial?.transparency ?? 1) < 0.16 &&
                    (volume.geometry?.firstMaterial?.transparency ?? 0) > (rimGeometry.firstMaterial?.transparency ?? 1) &&
                    extentDisc.sources(for: .vertex).first?.vectorCount == 97 &&
                    extentDisc.sources(for: .texcoord).first?.vectorCount == 97 &&
                    extentDisc.firstMaterial?.shaderModifiers?[.surface] != nil &&
                    extentDisc.elements.first?.primitiveCount == 96 &&
                    CGFloat(extentDisc.boundingSphere.radius) >= rimGeometry.ringRadius + rimGeometry.pipeRadius &&
                    rimGeometry.ringRadius + rimGeometry.pipeRadius <= 1,
                    "ADM extent must be a flat 96-segment circle with an edge-to-center gradient that reaches beneath the rim")
        try require(volume.geometry?.firstMaterial?.readsFromDepthBuffer == false &&
                    rimGeometry.firstMaterial?.readsFromDepthBuffer == false &&
                    volume.geometry?.firstMaterial?.writesToDepthBuffer == false &&
                    rimGeometry.firstMaterial?.writesToDepthBuffer == false,
                    "Extent fill and rim must share overlay depth settings")
        try require(volume.parent === overlay && rim.parent === overlay,
                    "Extent fill and rim must share one parent overlay")
        try require(orientationMatches(overlay.simdWorldOrientation, scene.pointOfView!.simdWorldOrientation) &&
                    orientationMatches(volume.simdWorldOrientation, scene.pointOfView!.simdWorldOrientation),
                    "Extent fill must face the camera")
        try require(orientationMatches(rim.simdWorldOrientation, scene.pointOfView!.simdWorldOrientation *
                        simd_quatf(angle: .pi / 2, axis: SIMD3<Float>(1, 0, 0))),
                    "Extent rim must be aligned with the camera-facing fill")
        if let path = ProcessInfo.processInfo.environment["SPATIAL_MONITOR_SNAPSHOT_DIR"] {
            let directory = URL(fileURLWithPath: path, isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try NSBitmapImageRep(data: snapshot.tiffRepresentation!)!.representation(using: .png, properties: [:])!
                .write(to: directory.appendingPathComponent("adm-size-100.png"))
        }
        scene.yaw += 0.7
        scene.pitch = SpeakerMonitorViewpoint.boundedPitch(scene.pitch + 0.35)
        scene.updateCamera()
        try require(orientationMatches(overlay.simdWorldOrientation, scene.pointOfView!.simdWorldOrientation) &&
                    orientationMatches(volume.simdWorldOrientation, scene.pointOfView!.simdWorldOrientation) &&
                    orientationMatches(rim.simdWorldOrientation, scene.pointOfView!.simdWorldOrientation *
                        simd_quatf(angle: .pi / 2, axis: SIMD3<Float>(1, 0, 0))),
                    "Extent fill and rim must remain camera-facing circles at every orbit angle")
        let orbitSnapshot = scene.snapshot()
        if let path = ProcessInfo.processInfo.environment["SPATIAL_MONITOR_SNAPSHOT_DIR"] {
            let directory = URL(fileURLWithPath: path, isDirectory: true)
            try NSBitmapImageRep(data: orbitSnapshot.tiffRepresentation!)!.representation(using: .png, properties: [:])!
                .write(to: directory.appendingPathComponent("adm-size-100-orbit.png"))
        }
        scene.yaw = SpeakerMonitorViewpoint.anglePreset(for: .dolbyAtmosRenderer).yaw
        scene.pitch = SpeakerMonitorViewpoint.anglePreset(for: .dolbyAtmosRenderer).pitch
        scene.updateCamera()
        for (level, expected) in [(Float(0.2), "green"), (Float(0.3), "yellow"),
                                  (Float(pow(10, -6.0 / 20)), "yellow"), (Float(0.8), "red")] {
            object.level = level
            scene.updateObjects([object])
            let red = (marker.geometry!.firstMaterial!.diffuse.contents as! NSColor).usingColorSpace(.deviceRGB)!
            try require(expected == "green" ? red.greenComponent > red.redComponent && red.greenComponent > red.blueComponent :
                        expected == "yellow" ? red.redComponent > 0.8 && red.greenComponent > 0.6 && red.blueComponent < 0.2 :
                        red.redComponent > 0.8 && red.greenComponent < 0.2 && red.blueComponent < 0.2,
                        "Renderer PCM threshold must tint the marker \(expected)")
        }
        let red = (volume.geometry!.firstMaterial!.diffuse.contents as! NSColor).usingColorSpace(.deviceRGB)!
        try require(red.redComponent > 0.8 && red.greenComponent < 0.2,
                    "Extent and rim must follow the object's red PCM level tint")
        object.extent = SIMD3(0.5, 0.25, 0.75)
        scene.updateObjects([object])
        try require(parent.childNode(withName: "ADMObjectExtentOverlay", recursively: false) === overlay &&
                    overlay.childNode(withName: "ADMObjectExtent", recursively: false) === volume &&
                    overlay.childNode(withName: "ADMObjectExtentRim", recursively: false) === rim &&
                    overlay.simdScale == SIMD3(repeating: 0.75) &&
                    volume.simdScale == SIMD3(repeating: 1) && rim.simdScale == SIMD3(repeating: 1),
                    "Changing ADM size must reuse both circular meshes and scale uniformly to the largest axis")
        scene.updateMonitorStyle(.logicPro)
        try require(overlay.isHidden, "Dolby size overlay must hide when switching to Logic")
        scene.updateMonitorStyle(.dolbyAtmosRenderer)
        try require(!overlay.isHidden, "Switching back to Dolby must restore the extent")
        object.extent = .zero
        scene.updateObjects([object])
        try require(overlay.isHidden && !marker.isHidden, "Size zero must restore the point source")
        object.extent = SIMD3(repeating: 1); object.level = 0
        scene.updateObjects([object])
        try require(overlay.isHidden && marker.isHidden, "Silent point and extent must share visibility")
        scene.updateObjects([])
        try require(parent.parent == nil, "Removing an ADM track must release its extent with the marker")
        print("PASS ADM extent: rendered size 100, unchanged marker, dynamic dimensions, level tint, style switching, silence and removal")
    }

    @MainActor static func checkGuideRenderer() throws {
        let scene = SpeakerRoomSceneCanvas(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
        let root = scene.scene!.rootNode
        let fullLayout = SpeakerMonitorLayout()
        let guideSpeakers = fullLayout.configuredSpeakers + [
            SpeakerMonitorLayout.Speaker(name: "Ls1", group: .rear, position: .init(-65, -45, 0)),
            SpeakerMonitorLayout.Speaker(name: "Rs1", group: .rear, position: .init(65, -45, 0)),
            SpeakerMonitorLayout.Speaker(name: "Lfh", group: .topFront, position: .init(-45, 78, 100)),
            SpeakerMonitorLayout.Speaker(name: "Rfh", group: .topFront, position: .init(45, 78, 100)),
            SpeakerMonitorLayout.Speaker(name: "LFE", group: .lfe, position: .init(-30, 95, 0))
        ]
        let guideLayout = SpeakerMonitorLayout(referenceSpeakers: guideSpeakers, lfeCount: 1)
        try require(guideLayout.groundCount == 11 && guideLayout.topCount == 8,
                    "Guide must preserve 11.1.8 instead of clamping to 9.1.6")
        scene.updateSpeakers(guideLayout)
        for speaker in guideSpeakers {
            try require(root.childNode(withName: speaker.name, recursively: false)?.isHidden == false,
                        "Guide must create every selected speaker, including \(speaker.name)")
        }
        scene.updateMonitorStyle(.dolbyAtmosRenderer)
        try require(root.childNode(withName: "Ls1", recursively: false)!.simdPosition.x < 0,
                    "Guide coordinates must survive style changes")
        scene.updateMonitorStyle(.logicPro)
        scene.updateSpeakers(fullLayout)
        try require(root.childNode(withName: "Ls1", recursively: false)!.isHidden &&
                    root.childNode(withName: "Lfh", recursively: false)!.isHidden,
                    "Returning to playback must hide preview-only channels")
        try require(root.childNode(withName: "L", recursively: false)!.simdPosition == SIMD3<Float>(-2, 0.375, -2),
                    "Returning to playback must restore its original monitor coordinates")
        print("PASS guide Renderer: 11.1.8 channels, extra markers, style changes and original playback placement restored")
    }

    @MainActor static func run() async throws {
        if ProcessInfo.processInfo.environment["SPATIAL_NUMBER_LAYOUT_ONLY"] == "1" {
            try checkObjectNumberLayout()
            return
        }
        if ProcessInfo.processInfo.environment["SPATIAL_GUIDE_RENDERER_ONLY"] == "1" {
            try checkGuideRenderer()
            return
        }
        FileHandle.standardOutput.write(Data("START ADM monitor regression\n".utf8))
        let arguments = CommandLine.arguments
        let input = URL(fileURLWithPath: arguments[1])
        let resources = URL(fileURLWithPath: arguments[2])
        if ProcessInfo.processInfo.environment["SPATIAL_EXTENT_ONLY"] == "1" {
            let extentScene = SpeakerRoomSceneCanvas(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
            try checkObjectExtent(extentScene)
            return
        }
        let xml = """
        <audioFormatExtended xmlns="urn:test">
          <audioChannelFormat audioChannelFormatID="bed" typeDefinition="DirectSpeakers">
            <audioBlockFormat><position coordinate="X">-1</position><position coordinate="Y">1</position></audioBlockFormat>
          </audioChannelFormat>
          <audioChannelFormat audioChannelFormatID="object" audioChannelFormatName="Moving" typeDefinition="Objects">
            <audioBlockFormat rtime="00:00:00.00000" duration="00:00:01.00000">
              <position coordinate="X">-1</position><position coordinate="Y">1</position><position coordinate="Z">0</position>
            </audioBlockFormat>
            <audioBlockFormat rtime="00:00:01.00000" duration="00:00:01.00000">
              <position coordinate="X">1</position><position coordinate="Y">-1</position><position coordinate="Z">1</position>
              <jumpPosition interpolationLength="0.5">1</jumpPosition>
            </audioBlockFormat>
          </audioChannelFormat>
        </audioFormatExtended>
        """
        let parsed = try ADMObjectTimeline.read(data: Data(xml.utf8))
        try require(parsed.tracks.count == 1, "Static bed must be excluded")
        let point = parsed.tracks[0].position(at: 1.25)!
        try require(abs(point.x) < 0.000001 && abs(point.y) < 0.000001 && point.z == 0.5,
                    "ADM interpolation/coordinate conversion")
        try require(parsed.tracks[0].position(at: 0.1)!.x == -1, "Reverse seek")
        try require(parsed.tracks[0].position(at: 3) == nil, "Expired metadata must not remain visible")
        do {
            _ = try ADMObjectTimeline.read(data: Data(xml.replacingOccurrences(of: "duration=\"00:00:01.00000\"", with: "duration=\"invalid\"").utf8))
            try require(false, "Invalid timestamps must be rejected")
        } catch is CocoaError { }
        catch let error as NSError where error.domain == "ADM" { }

        let scene = SpeakerRoomSceneCanvas(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
        FileHandle.standardOutput.write(Data("START scene checks\n".utf8))
        let fullLayout = SpeakerMonitorLayout()
        for speaker in fullLayout.visibleSpeakers {
            let point = speaker.position / 100
            try require(ADMObjectPosition(id: speaker.name, name: speaker.name, x: point.x, y: point.y, z: point.z).matchesSpeakerBed,
                        "Bed mute must recognize every 9.1.6 position: \(speaker.name)")
        }
        try require(!ADMObjectPosition(id: "moving", name: "Moving", x: -1, y: 0.67, z: 0).matchesSpeakerBed &&
                    !ADMObjectPosition(id: "center", name: "Center", x: 0, y: 0, z: 0).matchesSpeakerBed,
                    "Bed mute must reject nearby moving objects and the listener origin")
        try require(["Lss", "Rss", "Lts", "Rts", "RC_Lss", "RC_Rts"].map(ADMObjectPosition.speakerAbbreviation) ==
                    ["Ls", "Rs", "Ltm", "Rtm", "Ls", "Rtm"], "Speaker aliases must use requested abbreviations")
        scene.updateSpeakers(fullLayout, visible: false)
        let root = scene.scene!.rootNode
        for speaker in fullLayout.visibleSpeakers {
            try require(root.childNode(withName: speaker.name, recursively: false)?.isHidden == true,
                        "Decode monitor must hide fixed speaker \(speaker.name)")
        }
        scene.updateObjects([ADMObjectPosition(id: "coordinate", name: "Coordinate", x: -1, y: 1, z: 1)])
        let object = root.childNode(withName: "Coordinate", recursively: false)!
        try require(object.simdPosition == SIMD3<Float>(-2, 2.5, -2), "ADM axes must map to the defined monitor coordinates")
        let marker = object.childNode(withName: "ADMObjectSphere", recursively: false)!
        let sphere = marker.geometry as! SCNSphere
        try require(abs(sphere.radius - 0.098 * 1.05 * 1.03) < 0.00001 && sphere.segmentCount >= 32 &&
                    sphere.firstMaterial?.lightingModel == .constant && sphere.firstMaterial?.shaderModifiers?[.surface] != nil,
                    "Logic objects must retain the rim material with the successive 5% and 3% size increases")
        let colored = ADMObjectPosition(id: "coordinate", name: "Coordinate", x: -1, y: 1, z: 1, ordinal: 3)
        var grey = colored; grey.bedMuted = true
        scene.updateObjects([grey])
        for appearance in [ColorScheme.light, .dark] {
            scene.updateSurfaceColor(for: appearance)
            let color = (sphere.firstMaterial!.diffuse.contents as! NSColor).usingColorSpace(.deviceRGB)!
            try require(abs(color.redComponent - color.greenComponent) < 0.001 &&
                        abs(color.greenComponent - color.blueComponent) < 0.001 && !marker.isHidden,
                        "Muted bed objects must remain visible and neutral grey in both appearances")
        }
        scene.updateObjects([colored])
        let restored = (sphere.firstMaterial!.diffuse.contents as! NSColor).usingColorSpace(.deviceRGB)!
        let blue = ADMObjectColors.monitorColor(3, rendererRoom: false, rainbow: false, level: colored.level, dark: true)
            .usingColorSpace(.deviceRGB)!
        try require(abs(restored.redComponent - blue.redComponent) < 0.001 &&
                    abs(restored.greenComponent - blue.greenComponent) < 0.001 &&
                    abs(restored.blueComponent - blue.blueComponent) < 0.001,
                    "Disabling bed mute must restore the default blue material without replacing the sphere")
        scene.updateObjects([ADMObjectPosition(id: "coordinate", name: "Coordinate", x: -1, y: 1, z: 1)])
        try require(sphere.firstMaterial?.readsFromDepthBuffer == true && sphere.firstMaterial?.writesToDepthBuffer == false,
                    "Object spheres must respect listener depth while their own overlap uses explicit draw ordering")
        let center = object.simdPosition + marker.simdPosition
        try require(simd_length(center - object.simdPosition) <= Float(sphere.radius) * sqrt(3) + 0.00001,
                    "Corner containment must not add the line radius to each room face")
        let faceContact = SpeakerRoomSceneCanvas.clearanceCenter(SIMD3<Float>(2, 1.25, 0))
        try require(abs(faceContact.x - (2 - Float(sphere.radius))) < 0.00001 &&
                    faceContact.y == 1.25 && faceContact.z == 0,
                    "At a plain wall the sphere must touch the boundary without extra frame padding")
        let gridContact = SpeakerRoomSceneCanvas.clearanceCenter(SIMD3<Float>(0, 0, 0.5))
        try require(abs(gridContact.y - Float(sphere.radius) - 0.009) < 0.00002 &&
                    gridContact.x == 0 && gridContact.z == 0.5,
                    "The floor grid must be tangent with only its actual cylinder radius")
        let interior = SIMD3<Float>(0.5, 1.25, 0.5)
        try require(SpeakerRoomSceneCanvas.clearanceCenter(interior) == interior,
                    "Interior object positions must remain unchanged")
        for x: Float in [-2, -1.95, 0, 1.95, 2] {
            for y: Float in [0, 0.02, 1.25, 2.48, 2.5] {
                for z: Float in [-2, -1.95, 0, 1.95, 2] {
                    let safe = SpeakerRoomSceneCanvas.clearanceCenter(SIMD3(x, y, z))
                    let radius = Float(sphere.radius)
                    try require(abs(safe.x) + radius <= 2 && abs(safe.z) + radius <= 2 &&
                                safe.y - radius >= 0 && safe.y + radius <= 2.5,
                                "The whole sphere must remain inside every room face at every corner")
                    for segment in SpeakerRoomGeometry.segments {
                        let a = SIMD3<Float>(Float(segment.start.x), Float(segment.start.z), Float(-segment.start.y))
                        let b = SIMD3<Float>(Float(segment.end.x), Float(segment.end.z), Float(-segment.end.y))
                        let axis = b - a
                        let t = min(1, max(0, simd_dot(safe - a, axis) / simd_length_squared(axis)))
                        try require(simd_length(safe - a - axis * t) >= radius + 0.009 - 0.00001,
                                    "Sphere center must clear every finite frame/grid segment")
                    }
                }
            }
        }
        scene.updateSurfaceColor(for: .light)
        let lightSurface = (scene.scene!.background.contents as! NSColor).usingColorSpace(.deviceRGB)!
        try require(lightSurface.redComponent > 0.8, "Light surface must resolve independently of the system's current dark appearance")
        let lightColor = (sphere.firstMaterial!.diffuse.contents as! NSColor).usingColorSpace(.deviceRGB)!
        try require(lightColor.blueComponent > lightColor.redComponent && lightColor.blueComponent > lightColor.greenComponent,
                    "Light mode Logic objects must use the default blue tint")
        scene.updateSurfaceColor(for: .dark)
        let darkSurface = (scene.scene!.background.contents as! NSColor).usingColorSpace(.deviceRGB)!
        try require(darkSurface.redComponent < 0.2, "Dark viewport surface")
        let darkColor = (sphere.firstMaterial!.diffuse.contents as! NSColor).usingColorSpace(.deviceRGB)!
        try require(darkColor.blueComponent > darkColor.redComponent &&
                    darkColor.redComponent < lightColor.redComponent && darkColor.greenComponent < lightColor.greenComponent,
                    "Dark mode object spheres must be a deeper blue")
        scene.updateMonitorStyle(.dolbyAtmosRenderer)
        try require(abs(sphere.radius - 0.098) < 0.00001 && sphere.firstMaterial?.lightingModel == .blinn &&
                    sphere.firstMaterial?.shaderModifiers == nil,
                    "Switching to Dolby must restore its existing size and material on the same mesh")
        let frameEdges = root.childNodes.filter { $0.name == "roomFrameEdge" }
        try require(frameEdges.count == 12 && frameEdges.allSatisfy {
            abs(($0.geometry as! SCNCylinder).radius - 0.004) < 0.000001
        }, "Renderer must use thin frame edges")
        let frontWall = root.childNode(withName: "roomFrontWall", recursively: false)!
        try require(!frontWall.isHidden && root.childNode(withName: "FBHead", recursively: false)!.isHidden &&
                    root.childNode(withName: "roomFloorGrid", recursively: false)!.isHidden,
                    "Renderer style must show a filled grey room without head or floor subdivisions")
        try require(object.simdPosition == SIMD3<Float>(-1.5, 2, -2) &&
                    abs(frontWall.convertPosition(SCNVector3(2, 0, 0), to: root).x + 1.5) < 0.00001 &&
                    root.childNode(withName: "roomRearWall", recursively: false)!.position.z - frontWall.position.z == 4 &&
                    root.childNode(withName: "roomCeiling", recursively: false)!.position.y == 2,
                    "Renderer room must have exact 3 x 4 x 2 proportions with unchanged object sphere radius")
        let rendererFront = frontWall.convertPosition(SCNVector3(0, 0, 0), to: root)
        let rendererRear = root.childNode(withName: "roomRearWall", recursively: false)!.convertPosition(SCNVector3(0, 0, 0), to: root)
        let rendererFloorCenter = root.childNode(withName: "roomFloor", recursively: false)!.convertPosition(SCNVector3(0, 0, 0), to: root)
        let rendererCeiling = root.childNode(withName: "roomCeiling", recursively: false)!.convertPosition(SCNVector3(0, 0, 0), to: root)
        try require(abs(rendererRear.z - rendererFront.z) == 4 && abs(rendererCeiling.y - rendererFloorCenter.y) == 2,
                    "Renderer dimensions must preserve X:Y = 3:4 and X:Z = 3:2")
        try require(frontWall.geometry!.firstMaterial!.diffuse.contents is NSImage,
                    "Renderer surfaces must use cached screen illumination")
        let roomPreset = SpeakerMonitorViewpoint.anglePreset(for: .dolbyAtmosRenderer)
        try require(SpeakerMonitorViewpoint.degrees(for: roomPreset.yaw) == 315 &&
                    abs(roomPreset.pitch * 180 / .pi - 15) < 0.00001 && roomPreset.zoom == 1,
                    "Room angle must be 315 degrees / 15 degrees without zooming")
        scene.updateSpeakers(fullLayout, visible: false)
        object.isHidden = true
        scene.yaw = roomPreset.yaw; scene.pitch = roomPreset.pitch; scene.updateCamera()
        let screen = frontWall.childNode(withName: "rendererScreen", recursively: true)!
        let screenGroup = frontWall.childNode(withName: "rendererScreenGroup", recursively: false)!
        try require(abs(screen.convertPosition(SCNVector3(0, 0, 0), to: root).z - frontWall.position.z) < 0.00001 &&
                    screenGroup.isHidden == false,
                    "The screen must stay flush with the front wall and visible from inside the room")
        let screenMaterial = screen.geometry!.firstMaterial!
        let screenImage = screenMaterial.diffuse.contents as! NSImage
        let screenBitmap = NSBitmapImageRep(cgImage: screenImage.cgImage(forProposedRect: nil, context: nil, hints: nil)!)
        let screenColor = screenBitmap.colorAt(x: 64, y: 64)!.usingColorSpace(.sRGB)!
        let screenExterior = screenGroup.childNode(withName: "rendererScreenExterior", recursively: false)!
        let exteriorMaterial = screenExterior.geometry!.firstMaterial!
        try require(screenMaterial.cullMode == .front && screenMaterial.transparency == 1 &&
                    exteriorMaterial.cullMode == .back && abs(exteriorMaterial.transparency - 0.10) < 0.0001 &&
                    screenBitmap.pixelsWide == 128 && screenBitmap.pixelsHigh == 128 &&
                    screenColor.redComponent > 0.45 && screenColor.redComponent < 0.65 &&
                    abs(screenColor.redComponent - screenColor.greenComponent) < 0.02 &&
                    abs(screenColor.blueComponent - screenColor.greenComponent) < 0.03,
                    "The screen must use a subtle gray falloff texture inside and 10% opacity outside")
        let screenCenter = screen.convertPosition(SCNVector3(0, 0, 0), to: root)
        try require(abs(screenCenter.x + 0.0122) < 0.0001 && abs(screenCenter.y - 1.00987) < 0.0001 &&
                    frontWall.childNode(withName: "rendererScreenBezel", recursively: true) == nil,
                    "The borderless gray screen must match the red reference placement")
        try checkRoomMeasurements(scene, screen: screen)
        let roomLit = scene.snapshot()
        let rendered = NSBitmapImageRep(data: roomLit.tiffRepresentation!)!
        func luminance(at position: SCNVector3) -> CGFloat {
            let projected = scene.projectPoint(position)
            let x = Int(projected.x / scene.bounds.width * CGFloat(rendered.pixelsWide))
            let y = rendered.pixelsHigh - 1 - Int(projected.y / scene.bounds.height * CGFloat(rendered.pixelsHigh))
            let color = rendered.colorAt(x: x, y: y)!.usingColorSpace(.deviceRGB)!
            return (color.redComponent + color.greenComponent + color.blueComponent) / 3
        }
        try require(luminance(at: SCNVector3(-0.0122, 0, -1.3)) > luminance(at: SCNVector3(-0.0122, 0, 1.3)) + 0.04,
                    "Actual floor pixels must be brighter near the front screen than the room rear")
        let edgeOpacities = frameEdges.map(\.opacity)
        let edgeColor = ((frameEdges.first!.geometry as! SCNCylinder).firstMaterial!.diffuse.contents as! NSColor)
            .usingColorSpace(.sRGB)!
        try require(edgeOpacities.min()! >= 0.239 && edgeOpacities.min()! < 0.25 &&
                    edgeOpacities.max()! > 0.89 && edgeOpacities.max()! <= 0.901 &&
                    abs(edgeColor.redComponent - 0.10) < 0.001 &&
                    abs(edgeColor.greenComponent - 0.10) < 0.001 &&
                    abs(edgeColor.blueComponent - 0.115) < 0.001,
                    "Renderer lines must preserve the reference charcoal tint and 24–90% depth fade")
        scene.yaw = SpeakerMonitorViewpoint.frontYaw
        scene.pitch = 0
        scene.updateCamera()
        let frontSnapshot = NSBitmapImageRep(data: scene.snapshot().tiffRepresentation!)!
        let screenPoint = scene.projectPoint(screen.convertPosition(SCNVector3(0, 0, 0), to: root))
        let screenX = Int(screenPoint.x / scene.bounds.width * CGFloat(frontSnapshot.pixelsWide))
        let screenY = frontSnapshot.pixelsHigh - 1 - Int(screenPoint.y / scene.bounds.height * CGFloat(frontSnapshot.pixelsHigh))
        let frontPixel = frontSnapshot.colorAt(x: screenX, y: screenY)!.usingColorSpace(.deviceRGB)!
        screenGroup.isHidden = true
        let hiddenSnapshot = NSBitmapImageRep(data: scene.snapshot().tiffRepresentation!)!
        let hiddenPixel = hiddenSnapshot.colorAt(x: screenX, y: screenY)!.usingColorSpace(.deviceRGB)!
        screenGroup.isHidden = false
        try require(frontPixel.redComponent > hiddenPixel.redComponent + 0.03,
                    "The semi-transparent screen must visibly affect actual front-view pixels")
        if let path = ProcessInfo.processInfo.environment["SPATIAL_MONITOR_SNAPSHOT_DIR"] {
            let directory = URL(fileURLWithPath: path, isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try frontSnapshot.representation(using: .png, properties: [:])!.write(to: directory.appendingPathComponent("renderer-room-front.png"))
            let bitmap = NSBitmapImageRep(data: roomLit.tiffRepresentation!)!
            try bitmap.representation(using: .png, properties: [:])!.write(to: directory.appendingPathComponent("renderer-room.png"))
        }
        scene.yaw = roomPreset.yaw; scene.pitch = roomPreset.pitch; scene.updateCamera()
        scene.updateMonitorStyle(.logicPro)
        try require(abs(sphere.radius - 0.098 * 1.05 * 1.03) < 0.00001 && sphere.firstMaterial?.shaderModifiers?[.surface] != nil,
                    "Switching back must restore the larger Logic sphere and rim material")
        try require(screenGroup.isHidden && frameEdges.allSatisfy { $0.opacity == 1 },
                    "Switching to Logic must remove the screen and illumination and restore frame opacity")
        scene.updateMonitorStyle(.dolbyAtmosRenderer)
        object.isHidden = false
        scene.updateObjects([colored])
        print("PASS Room: 315/15 preset, front screen, rendered light falloff, near-edge fade, Logic restoration")
        let rendererFace = SpeakerRoomSceneCanvas.clearanceCenter(SIMD3<Float>(1.5, 1.25, 0), style: .dolbyAtmosRenderer)
        let rendererFloor = SpeakerRoomSceneCanvas.clearanceCenter(SIMD3<Float>(0, 0, 0.5), style: .dolbyAtmosRenderer)
        try require(rendererFace == SIMD3<Float>(1.5, 1.25, 0) && rendererFloor == SIMD3<Float>(0, 0, 0.5) &&
                    marker.simdPosition == .zero,
                    "Renderer must preserve exact boundary coordinates, allowing spheres to overlap the frame")
        for x: Float in [-1.5, 0, 1.5] {
            for y: Float in [0, 1, 2] {
                for z: Float in [-2, 0, 2] {
                    let safe = SpeakerRoomSceneCanvas.clearanceCenter(SIMD3(x, y, z), style: .dolbyAtmosRenderer)
                    try require(safe == SIMD3(x, y, z),
                                "Renderer must never move an object away from its original boundary center")
                }
            }
        }
        for appearance in [ColorScheme.light, .dark] {
            scene.updateSurfaceColor(for: appearance)
            for (level, expected) in [(Float(0.2), "green"), (Float(pow(10, -12.0 / 20)), "green"),
                                      (Float(pow(10, -11.99 / 20)), "yellow"), (Float(pow(10, -6.0 / 20)), "yellow"),
                                      (Float(pow(10, -5.99 / 20)), "red"), (Float(0.8), "red"),
                                      (Float(0.3), "yellow"), (Float(0.2), "green"), (Float(0), "grey")] {
                var signalObject = colored
                signalObject.level = 0.2; signalObject.signalLevel = level; signalObject.visibility = 0.8
                scene.updateObjects([signalObject])
                let color = (sphere.firstMaterial!.diffuse.contents as! NSColor).usingColorSpace(.deviceRGB)!
                try require(expected == "green" ? color.greenComponent > color.redComponent && color.greenComponent > color.blueComponent :
                            expected == "yellow" ? color.redComponent > 0.8 && color.greenComponent > 0.6 && color.blueComponent < 0.2 :
                            expected == "red" ? color.redComponent > 0.8 && color.greenComponent < 0.2 && color.blueComponent < 0.2 :
                            abs(color.redComponent - color.greenComponent) < 0.001 && abs(color.greenComponent - color.blueComponent) < 0.001,
                            "Renderer PCM level color must be \(expected), appearance \(appearance)")
                try require(!marker.isHidden && abs(marker.opacity - 0.8) < 0.001,
                            "Grey silence must preserve its decaying visibility instead of disappearing immediately")
            }
        }
        let fadeState = ADMMonitorState()
        var silentObject = colored; silentObject.level = 0
        for residue: Float in [0, 0.0000001, 0.0009, ADMMonitorState.objectSignalFloor] {
            silentObject.level = residue
            fadeState.updateLevels([silentObject])
            let silentPresentation = fadeState.applyingControls([silentObject])[0]
            scene.updateObjects([silentPresentation])
            try require(silentPresentation.visibility == 0 && silentPresentation.signalLevel == 0 && marker.isHidden,
                        "Initial silence and below-meter-floor residue must never reveal an object")
        }
        var signalObject = colored; signalObject.level = 0.2
        fadeState.updateLevels([signalObject])
        let startingVisibility = fadeState.applyingControls([signalObject])[0].visibility!
        try await Task.sleep(for: .milliseconds(60))
        fadeState.updateLevels([signalObject])
        let fullVisibility = fadeState.applyingControls([signalObject])[0].visibility!
        signalObject.level = 0
        try await Task.sleep(for: .milliseconds(40))
        fadeState.updateLevels([signalObject])
        let release = fadeState.applyingControls([signalObject])[0]
        try require(fullVisibility > startingVisibility && release.signalLevel == 0 &&
                    release.visibility! > 0 && release.visibility! < fullVisibility,
                    "Renderer objects must fade in on signal and fade grey on silence using PCM-gated visibility")
        scene.updateObjects([release])
        let releasedColor = (sphere.firstMaterial!.diffuse.contents as! NSColor).usingColorSpace(.deviceRGB)!
        try require(!marker.isHidden && marker.opacity > 0 && marker.opacity < CGFloat(fullVisibility) &&
                    abs(releasedColor.redComponent - releasedColor.greenComponent) < 0.001 &&
                    abs(releasedColor.greenComponent - releasedColor.blueComponent) < 0.001,
                    "Previously audible objects must retain a grey sphere during the gradual release")
        for _ in 0..<44 {
            try await Task.sleep(for: .milliseconds(40))
            fadeState.updateLevels([signalObject])
        }
        scene.updateObjects(fadeState.applyingControls([signalObject]))
        try require(marker.isHidden, "Released Renderer objects must eventually disappear")
        scene.updateMonitorStyle(.logicPro)
        try require(frameEdges.allSatisfy { abs(($0.geometry as! SCNCylinder).radius - 0.009) < 0.000001 },
                    "Logic frame thickness and collision radius must be restored after style switching")
        try require(!root.childNode(withName: "roomFrontWall", recursively: false)!.isHidden &&
                    !root.childNode(withName: "FBHead", recursively: false)!.isHidden &&
                    root.childNode(withName: "roomCeiling", recursively: false)!.position.y == 2.5,
                    "Logic style must restore the room and listener")
        scene.updateObjects([ADMObjectPosition(id: "coordinate", name: "Coordinate", x: 1, y: -1, z: 0)])
        try require(root.childNode(withName: "Coordinate", recursively: false) === object &&
                    object.simdPosition == SIMD3<Float>(2, 0.375, 2),
                    "Motion must reuse scene nodes and preserve handedness")
        scene.updateObjects([])
        try require(root.childNode(withName: "Coordinate", recursively: false) == nil, "Removed objects must leave the scene")
        try checkObjectLayering(scene)
        let numbered = ADMObjectPosition(id: "numbered", name: "Numbered", x: 0.7, y: -0.8, z: 0.5, ordinal: 7)
        scene.updateObjects([numbered])
        scene.updateCamera()
        let numberedNode = root.childNode(withName: "Numbered", recursively: false)!
        let numberedSphere = numberedNode.childNode(withName: "ADMObjectSphere", recursively: false)!
        try require(!scene.showsObjectNumbers && numberedNode.childNode(withName: "ADMObjectNumber", recursively: false) == nil,
                    "Object numbering must default off without allocating labels")
        scene.showsObjectNumbers = true
        let number = numberedNode.childNode(withName: "ADMObjectNumber", recursively: false)!
        var views: [(Double, Double)] = [
            (SpeakerMonitorViewpoint.angleYaw, SpeakerMonitorViewpoint.anglePitch),
            (SpeakerMonitorViewpoint.rearYaw, 0), (SpeakerMonitorViewpoint.leftYaw, 0),
            (SpeakerMonitorViewpoint.rightYaw, 0), (SpeakerMonitorViewpoint.overheadYaw, .pi / 2),
            (0.7, SpeakerMonitorViewpoint.minimumPitch)
        ]
        for step in 0...12 {
            let orbit = SpeakerMonitorViewpoint.interpolate(from: .init(yaw: -0.9, pitch: 0.3, zoom: 1),
                to: .init(yaw: .pi / 2, pitch: .pi / 2, zoom: 1), progress: Double(step) / 12)
            views.append((orbit.yaw, orbit.pitch))
            try require(abs(orbit.zoom - 1) < 0.000001,
                        "Changing viewpoint must not animate monitor zoom")
            try require(abs(SpeakerMonitorViewpoint.logicDistance(pitch: orbit.pitch) -
                            SpeakerMonitorViewpoint.logicDistance(pitch: SpeakerMonitorViewpoint.anglePitch)) < 0.000001,
                        "Logic viewpoint changes must keep a fixed camera radius")
        }
        let belowOverheadThreshold = SCNNode()
        let aboveOverheadThreshold = SCNNode()
        MonitorCameraTransition.placeCamera(belowOverheadThreshold,
            orbit: .init(yaw: 0.4, pitch: 79.9 * .pi / 180, zoom: 1), distance: 20, height: 0.74)
        MonitorCameraTransition.placeCamera(aboveOverheadThreshold,
            orbit: .init(yaw: 0.4, pitch: 80.1 * .pi / 180, zoom: 1), distance: 20, height: 0.74)
        try require(abs(simd_dot(belowOverheadThreshold.simdOrientation.vector,
                                 aboveOverheadThreshold.simdOrientation.vector)) > 0.999,
                    "Camera orientation must remain continuous through overhead pitches")
        for (yaw, pitch) in views {
            scene.yaw = yaw; scene.pitch = pitch; scene.updateCamera()
            let center = scene.projectPoint(numberedSphere.worldPosition)
            let caption = scene.projectPoint(number.worldPosition)
            let top = scene.projectPoint(number.convertPosition(SCNVector3(0, 0.06, 0), to: root))
            let up = scene.pointOfView!.simdWorldTransform.columns.1
            let edge = scene.projectPoint(SCNVector3(numberedSphere.simdWorldPosition + SIMD3(up.x, up.y, up.z) * Float(sphere.radius)))
            try require(!number.isHidden && abs(caption.x - center.x) < 0.05 &&
                        caption.y > center.y + abs(edge.y - center.y) + 5 &&
                        caption.y < center.y + abs(edge.y - center.y) + 10 && top.y > caption.y,
                        "Object number must stay upright and above the ball: yaw \(yaw), pitch \(pitch), center \(center), caption \(caption), top \(top), edge \(edge)")
        }
        scene.updateMonitorStyle(.dolbyAtmosRenderer)
        try require(SpeakerRoomSceneCanvas.objectNumber(7, style: .dolbyAtmosRenderer) == "０７" &&
                    SpeakerRoomSceneCanvas.objectNumber(15, style: .dolbyAtmosRenderer) == "１５",
                    "Renderer numbering must use full-width digits")
        for (yaw, pitch) in views {
            scene.yaw = yaw; scene.pitch = pitch; scene.updateCamera()
            let center = scene.projectPoint(numberedSphere.worldPosition)
            let caption = scene.projectPoint(number.worldPosition)
            let top = scene.projectPoint(number.convertPosition(SCNVector3(0, 0.06, 0), to: root))
            let up = scene.pointOfView!.simdWorldTransform.columns.1
            let edge = scene.projectPoint(SCNVector3(numberedSphere.simdWorldPosition - SIMD3(up.x, up.y, up.z) * Float(sphere.radius)))
            try require(!number.isHidden && abs(caption.x - center.x) < 0.05 &&
                        caption.y < edge.y - 5 && caption.y > edge.y - 10 && top.y > caption.y,
                        "Renderer number must stay upright and below the ball through every orbit")
        }
        try require(numberedNode.childNode(withName: "ADMObjectNumber", recursively: false) === number,
                    "Style switching must reuse label and sphere geometry")
        let coincident = ADMObjectPosition(id: "coincident-number", name: "Coincident Number",
            x: numbered.x, y: numbered.y, z: numbered.z, ordinal: 8)
        scene.updateObjects([numbered, coincident])
        let coincidentNode = root.childNode(withName: "Coincident Number", recursively: false)!
        let coincidentLabel = coincidentNode.childNode(withName: "ADMObjectNumber", recursively: false)!
        let firstLabelPoint = scene.projectPoint(number.worldPosition)
        let secondLabelPoint = scene.projectPoint(coincidentLabel.worldPosition)
        try require(hypot(firstLabelPoint.x - secondLabelPoint.x, firstLabelPoint.y - secondLabelPoint.y) >= 25,
                    "Coincident object numbers must remain separately readable in the projected monitor")
        scene.updateObjects([numbered])
        scene.updateMonitorStyle(.logicPro)
        scene.showsObjectNumbers = false
        try require(number.isHidden && !numberedSphere.isHidden, "Disabling numbers must preserve visible balls")
        scene.showsObjectNumbers = true
        try require(numberedNode.childNode(withName: "ADMObjectNumber", recursively: false) === number,
                    "Toggling numbering must reuse the label geometry")
        var silent = numbered; silent.level = 0
        scene.updateObjects([silent])
        try require(number.isHidden, "Numbers must follow object mute/fade visibility")
        scene.showsObjectNumbers = false
        scene.updateObjects([])
        print("PASS object numbering: default off, upright above spheres across presets and animation, mute and geometry reuse")
        scene.updateSpeakers(fullLayout)
        try require(root.childNode(withName: "L", recursively: false)?.isHidden == false,
                    "Layout guide must retain fixed speaker balls")
        try checkGuideRenderer()
        var framePositions = [ADMObjectPosition(id: "frame", name: "Frame", x: 0, y: 0, z: 0.5)]
        scene.objectFrameProvider = { framePositions }
        scene.displayFrame(at: 0)
        let frameObject = root.childNode(withName: "Frame", recursively: false)!
        framePositions = [ADMObjectPosition(id: "frame", name: "Frame", x: 0.5, y: 0.5, z: 0.75)]
        scene.displayFrame(at: 1)
        try require(frameObject.simdPosition == SIMD3<Float>(1, 1.875, -1), "Each display frame must read the current PCM-clock provider")
        let frozenFrame = frameObject.simdPosition
        scene.displayFrame(at: 100)
        try require(frameObject.simdPosition == frozenFrame, "Display time must never advance object metadata independently")
        scene.objectFrameProvider = nil
        for (index, style) in [ObjectMonitorStyle.logicPro, .dolbyAtmosRenderer].enumerated() {
            scene.updateMonitorStyle(style)
            let start = ADMObjectPosition(id: "frame", name: "Frame", x: -1, y: 1, z: 0.2)
            let target = ADMObjectPosition(id: "frame", name: "Frame", x: 1, y: -1, z: 0.8)
            scene.updateObjects([start])
            let origin = frameObject.simdPosition
            let unchangedNode = ObjectIdentifier(frameObject)
            let t = 200.0 + Double(index)
            scene.updateObjectSeek(revision: index * 2 + 1, preparing: true)
            scene.updateObjects([], at: t)
            try require(frameObject.parent === root && frameObject.simdPosition == origin,
                        "Seek preparation must retain the pre-seek object instead of flashing empty")
            scene.updateObjectSeek(revision: index * 2 + 1, preparing: false)
            scene.updateObjects([target], at: t)
            try require(frameObject.simdPosition == origin, "First admitted seek frame must begin at the old position")
            scene.updateObjects([target], at: t + 0.15)
            let destination = SIMD3<Float>(style == .logicPro ? 2 : 1.5, style == .logicPro ? 2 : 1.6, 2)
            try require(simd_length(frameObject.simdPosition - (origin + destination) / 2) < 0.00001,
                        "Halfway seek must interpolate instead of teleporting")
            let interrupted = frameObject.simdPosition
            scene.updateObjectSeek(revision: index * 2 + 2, preparing: false)
            scene.updateObjects([start], at: t + 0.16)
            try require(frameObject.simdPosition == interrupted, "Repeated seeks must retarget from the currently displayed position")
            scene.updateObjects([start], at: t + 0.47)
            try require(frameObject.simdPosition == origin && ObjectIdentifier(frameObject) == unchangedNode,
                        "Seek must reach the exact target and reuse the same mesh even when paused")
        }
        scene.updateMonitorStyle(.logicPro)
        scene.updateObjectSeek(revision: 5, preparing: false)
        scene.updateObjects([])
        try require(frameObject.parent == nil, "Clearing the queue during a seek must remove objects immediately")
        print("PASS seek motion: hold during preparation, smooth midpoint, repeated retarget, exact end, queue clear")
        // Compare real rendered pixels, not just material flags: an object
        // behind the skull disappears, and becomes visible when the head hides.
        scene.updateSpeakers(fullLayout, visible: false)
        scene.updateSurfaceColor(for: .light)
        scene.updateMonitorStyle(.logicPro)
        scene.yaw = 0; scene.pitch = 0; scene.zoom = 1
        scene.updateCamera()
        let head = root.childNode(withName: "FBHead", recursively: false)!
        let skull = head.convertPosition(SCNVector3(0, 0.65, 0), to: root)
        let behind = ADMObjectPosition(id: "behind", name: "Behind", x: Double(skull.x) / 2,
                                       y: 0.4, z: Double(skull.y) / SpeakerRoomGeometry.height)
        let headBaseline = scene.snapshot()
        scene.updateObjects([behind])
        let headOccluded = scene.snapshot()
        scene.updateObjects([])
        head.isHidden = true
        let openBaseline = scene.snapshot()
        scene.updateObjects([behind])
        let visible = scene.snapshot()
        let occludedPixels = changedPixels(headBaseline, headOccluded)
        let visiblePixels = changedPixels(openBaseline, visible)
        print("Head occlusion pixels: hidden=\(occludedPixels), visible=\(visiblePixels)")
        try require(occludedPixels < 10 && visiblePixels > 15,
                    "The listener must occlude an actual rendered sphere")
        head.isHidden = false
        scene.updateObjects([])
        let grid = root.childNode(withName: "roomFloorGrid", recursively: false)!
        let gridMaterial = grid.childNodes.first!.geometry!.firstMaterial!
        let floorMaterial = root.childNode(withName: "roomFloor", recursively: false)!.geometry!.firstMaterial!
        let floorTexture = floorMaterial.diffuse.contents
        floorMaterial.diffuse.contents = NSColor(calibratedRed: 0.92, green: 0.94, blue: 0.96, alpha: 1)
        scene.yaw = 0; scene.pitch = 20 * .pi / 180; scene.updateCamera()
        grid.isHidden = true
        head.isHidden = true
        let gridOpen = scene.snapshot()
        head.isHidden = false
        let gridHead = scene.snapshot()
        grid.isHidden = false
        let gridProtected = scene.snapshot()
        gridMaterial.readsFromDepthBuffer = false
        let gridPiercing = scene.snapshot()
        gridMaterial.readsFromDepthBuffer = true
        let protectedPixels = changesInsideHead(open: gridOpen, head: gridHead, grid: gridProtected)
        let piercingPixels = changesInsideHead(open: gridOpen, head: gridHead, grid: gridPiercing)
        print("Floor-grid occlusion pixels: protected=\(protectedPixels), disabled-depth=\(piercingPixels)")
        try require(protectedPixels < 3 && piercingPixels > protectedPixels + 3,
                    "Actual floor-grid pixels must be occluded by the listener, and the fixture must expose disabled depth")
        floorMaterial.diffuse.contents = floorTexture
        for appearance in [ColorScheme.light, .dark] {
            scene.updateSurfaceColor(for: appearance)
            for degrees in [-20.0, 1, 20, 60, 90] {
                scene.yaw = SpeakerMonitorViewpoint.angleYaw; scene.pitch = degrees * .pi / 180
                scene.updateCamera()
                grid.isHidden = false
                let withLines = scene.snapshot()
                grid.isHidden = true
                let withoutLines = scene.snapshot()
                grid.isHidden = false
                let visiblePixels = changedPixels(withLines, withoutLines)
                try require(visiblePixels > 30,
                            "Logic grid must remain visible at pitch \(degrees), appearance \(appearance): \(visiblePixels) pixels")
                if let path = ProcessInfo.processInfo.environment["SPATIAL_GRID_SNAPSHOT_DIR"] {
                    let directory = URL(fileURLWithPath: path, isDirectory: true)
                    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                    let bitmap = NSBitmapImageRep(data: withLines.tiffRepresentation!)!
                    try bitmap.representation(using: .png, properties: [:])!.write(to:
                        directory.appendingPathComponent("logic-\(appearance)-\(Int(degrees)).png"))
                }
            }
        }
        print("PASS Logic floor-grid visibility: light/dark at -20, 1, 20, 60 and 90 degrees; depth occlusion retained")
        scene.yaw = SpeakerMonitorViewpoint.angleYaw; scene.pitch = SpeakerMonitorViewpoint.anglePitch
        scene.updateCamera()
        let host = SpeakerRoomSceneHost(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
        FileHandle.standardOutput.write(Data("START host lifecycle checks\n".utf8))
        host.setFrameSize(NSSize(width: 450, height: 360))
        try require(!host.isShowingResizeFrame, "Ordinary page layout must not capture a stale Metal frame")
        host.canvas.objectFrameProvider = { framePositions }
        host.tearDown()
        try require(host.canvas.scene == nil && host.canvas.objectFrameProvider == nil,
                    "Page removal must release its native scene and pending callbacks")
        print("PASS scene: separate object/speaker modes, coordinate axes, stable nodes, removal")
        try checkLogicRoomMeasurements(scene)
        try checkPersonStyle(scene)
        try checkObjectExtent(scene)
        if ProcessInfo.processInfo.environment["SPATIAL_SCENE_ONLY"] == "1" { return }

        for renderer in ADMVisualizationEngine.allCases {
            // The regression fixture omits codecdatae. Strict rejection is
            // covered by SpecMonitorIntegration; exercise Dolby rendering here
            // through its explicit research compatibility path.
            let session = ADMVisualizationSession(file: input, renderer: renderer, resources: resources,
                researchCompatibility: renderer == .dolby)
            defer { session.cancel() }
            let deadline = Date().addingTimeInterval(60)
            var snapshot = session.snapshot(at: 1.0)
            var sawIncrementalAudio = false
            var previousProgress = 0.0
            var initialNames: [String]?
            var sawPriorityAudio = false
            while !snapshot.finished, snapshot.error == nil, Date() < deadline {
                try await Task.sleep(for: .milliseconds(50))
                snapshot = session.snapshot(at: 1.0)
                try require(snapshot.processedUntil >= previousProgress, "Actual parsed progress must not go backward")
                previousProgress = snapshot.processedUntil
                if !snapshot.finished && !snapshot.positions.isEmpty && session.audio.snapshot.frames > 0 { sawIncrementalAudio = true }
                if !snapshot.positions.isEmpty, initialNames == nil { initialNames = snapshot.positions.map(\.name) }
                let audio = session.audio.snapshot
                if !snapshot.finished && audio.rate > 0 && Double(audio.frames) / audio.rate >= ADMVisualizationSession.priorityDuration {
                    sawPriorityAudio = true
                }
            }
            if renderer == .openJOC {
                try require(sawIncrementalAudio, "OpenJOC must publish real prefix PCM and ADM before full programme completion")
                try require(sawPriorityAudio, "OpenJOC must prioritize 15 seconds of actual object PCM")
                try require(initialNames == snapshot.positions.map(\.name) && snapshot.positions.allSatisfy { $0.name.hasPrefix("OpenJOC") },
                            "OpenJOC prefix and full replay must preserve OpenJOC object names without a Cavern substitution")
            }
            try require(snapshot.error == nil, "\(renderer): \(snapshot.error ?? "")")
            print("\(renderer) finished=\(snapshot.finished) count=\(snapshot.objectCount) visible=\(snapshot.positions.count) until=\(snapshot.availableUntil)")
            try require(snapshot.finished && snapshot.objectCount == 15 && snapshot.positions.count == 15,
                        "\(renderer): real JOC must contain 15 dynamic objects, not static speaker balls")
            let audio = session.audio.snapshot
            try require(audio.channels == 16 && audio.hasLFE && abs(Double(audio.frames) / audio.rate - snapshot.availableUntil) < 0.03,
                        "\(renderer): real object PCM plus LFE must cover the admitted ADM programme")
            let objectPeaks = session.audioPeaks(at: 1.0)
            try require(objectPeaks.count == 15 && objectPeaks.contains { $0 > 0.0001 },
                        "\(renderer): object levels must contain actual decoded signal")
            let observed = session.audio.peaks(at: 1.0, includingLFE: true)
            try require(observed.count == 16 && session.snapshot(at: 1.0).lfe?.level == observed.last,
                        "\(renderer): LFE must expose its own decoded PCM peak separately from visible objects")
            let audioReader = try FileHandle(forReadingFrom: session.audio.url)
            let first = Int64(1.0 * audio.rate) / Int64(audio.rate / 50) * Int64(audio.rate / 50)
            try audioReader.seek(toOffset: UInt64(first * Int64(audio.channels) * 4))
            let audioData = try audioReader.read(upToCount: Int(audio.rate / 50) * audio.channels * 4)!
            try audioReader.close()
            var measured = Array(repeating: Float(0), count: audio.channels)
            audioData.withUnsafeBytes { raw in
                for frame in 0..<(audioData.count / (audio.channels * 4)) {
                    for channel in measured.indices {
                        measured[channel] = max(measured[channel], abs(raw.loadUnaligned(fromByteOffset: (frame * audio.channels + channel) * 4, as: Float.self)))
                    }
                }
            }
            try require(measured == observed, "\(renderer): peak windows must match PCM samples exactly, not speaker meters")
            let later = session.snapshot(at: min(4, snapshot.availableUntil - 0.1))
            try require(later.positions.count == 15 && later.positions != snapshot.positions,
                        "\(renderer): objects must follow file movement")
            if arguments.count > 4 {
                let directory = URL(fileURLWithPath: arguments[4], isDirectory: true)
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                scene.updateSpeakers(fullLayout, visible: false)
                scene.updateObjects(later.positions)
                scene.updateCamera()
                scene.showsObjectNumbers = true
                for style in ObjectMonitorStyle.allCases {
                    scene.updateMonitorStyle(style)
                    for (name, scheme) in [("light", ColorScheme.light), ("dark", .dark)] {
                        scene.updateSurfaceColor(for: scheme)
                        let bitmap = NSBitmapImageRep(data: scene.snapshot().tiffRepresentation!)!
                        try bitmap.representation(using: .png, properties: [:])!.write(to:
                            directory.appendingPathComponent("\(renderer.rawValue)-\(style.rawValue)-\(name).png"))
                    }
                }
                scene.showsObjectNumbers = false
            }
            let repeated = session.snapshot(at: 1.0)
            try require(repeated.positions == snapshot.positions, "\(renderer): metadata must not run on wall time")
            try require(session.snapshot(at: snapshot.availableUntil + 1).positions.isEmpty,
                        "\(renderer): no fabricated positions past available metadata")
            print("PASS \(renderer): \(snapshot.objectCount) real ADM objects, \(snapshot.availableUntil)s timeline, reversible seek")
        }

        // Prove the monitored object samples are the same signals written to
        // an actual ADM BWF, including track ordering and the LFE channel.
        let reference = try Data(contentsOf: URL(fileURLWithPath: arguments[5]))
        var offset = 12, bwfChannels = 0, dataOffset = 0
        while offset + 8 <= reference.count {
            let id = String(decoding: reference[offset..<(offset + 4)], as: UTF8.self)
            let length = reference.withUnsafeBytes { Int(UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: offset + 4, as: UInt32.self))) }
            if id == "fmt " {
                bwfChannels = reference.withUnsafeBytes { Int(UInt16(littleEndian: $0.loadUnaligned(fromByteOffset: offset + 10, as: UInt16.self))) }
            }
            if id == "data" { dataOffset = offset + 8; break }
            offset += 8 + length + (length & 1)
        }
        try require(bwfChannels == 21 && dataOffset > 0, "Real BWF reference must include six bed tracks and 15 bound object tracks")
        let referenceSession = ADMVisualizationSession(file: URL(fileURLWithPath: arguments[6]), renderer: .openJOC, resources: resources)
        let referenceDeadline = Date().addingTimeInterval(20)
        while !referenceSession.snapshot(at: 0).finished, Date() < referenceDeadline { try await Task.sleep(for: .milliseconds(50)) }
        try require(referenceSession.snapshot(at: 0).error == nil, "Reference object stream decode")
        let objectSamples = try Data(contentsOf: referenceSession.audio.url)
        let totalFrames = objectSamples.count / (16 * 4)
        let seam = Int(ADMVisualizationSession.priorityDuration * referenceSession.audio.snapshot.rate)
        let sampleRanges = [0..<min(8192, totalFrames), (seam - 4096)..<min(seam + 4096, totalFrames)]
        var difference: Float = 0
        objectSamples.withUnsafeBytes { raw in
            reference.withUnsafeBytes { wav in
                for frame in sampleRanges.flatMap({ Array($0) }) {
                    for object in 0..<16 {
                        let track = object == 15 ? 3 : object + 6
                        let byte = dataOffset + (frame * bwfChannels + track) * 3
                        let packed = UInt32(wav[byte]) | UInt32(wav[byte + 1]) << 8 | UInt32(wav[byte + 2]) << 16
                        let signed = Int32(bitPattern: packed << 8) >> 8
                        let pcm = raw.loadUnaligned(fromByteOffset: (frame * 16 + object) * 4, as: Float.self)
                        difference = max(difference, abs(pcm - Float(signed) / 8_388_608))
                    }
                }
            }
        }
        let referenceObjectNames = referenceSession.snapshot(at: 1).positions.map(\.name)
        referenceSession.cancel()
        try require(totalFrames > seam + 4096 && difference < 0.0000003, "Monitor PCM must match real ADM BWF across the 15-second handover within 24-bit quantization: \(difference)")
        print("PASS monitored PCM matches actual ADM BWF object tracks and LFE across 15-second handover")

        let bwfURL = URL(fileURLWithPath: arguments[5])
        try require(ADMBWFInput.containsADM(bwfURL) && !ADMBWFInput.containsADM(URL(fileURLWithPath: arguments[3])),
                    "ADM detection must inspect axml/chna, not treat every WAV as ADM")
        let native = ADMVisualizationSession(file: bwfURL, renderer: .openJOC,
                                              resources: URL(fileURLWithPath: "/no-decoding-engines"))
        let nativeDeadline = Date().addingTimeInterval(15)
        while !native.snapshot(at: 1).finished, Date() < nativeDeadline { try await Task.sleep(for: .milliseconds(25)) }
        let nativeSnapshot = native.snapshot(at: 1), nativeAudio = native.audio.snapshot
        try require(nativeSnapshot.finished && nativeSnapshot.error == nil && nativeSnapshot.positions.count == 15 &&
                    nativeSnapshot.mixPositions.count == 20 && nativeAudio.channels == 21 && nativeAudio.hasLFE,
                    "Native BWF must read bound objects, all bed PCM and LFE without running OpenJOC or Cavern: \(nativeSnapshot.error ?? "")")
        try require(!FileManager.default.fileExists(atPath: native.audio.url.path),
                    "Native BWF playback must read source PCM directly without a duplicate sidecar")
        let nativeSamples = try native.admBWFPlaybackSource!.readFrames(startFrame: 0, count: 8192)
        let sourceOrder = Array(6..<21) + [0, 1, 2, 4, 5, 3]
        var nativeDifference: Float = 0
        reference.withUnsafeBytes { wav in
            for frame in 0..<8192 {
                for (output, track) in sourceOrder.enumerated() {
                    let byte = dataOffset + (frame * bwfChannels + track) * 3
                    let word = UInt32(wav[byte]) | UInt32(wav[byte + 1]) << 8 | UInt32(wav[byte + 2]) << 16
                    let actual = nativeSamples[frame * 21 + output]
                    nativeDifference = max(nativeDifference, abs(actual - Float(Int32(bitPattern: word << 8) >> 8) / 8_388_608))
                }
            }
        }
        try require(nativeDifference == 0 && nativeSnapshot.positions.map(\.name) == referenceObjectNames,
                    "Native BWF must preserve original names and every object/bed/LFE sample exactly")
        // The source has silent bed tracks. Distinct known bed signals prove
        // that the meters use consumed bed PCM rather than moving object audio.
        var meterFixture = reference
        meterFixture.withUnsafeMutableBytes { bytes in
            for frame in 0..<144_000 {
                for channel in 0..<6 {
                    let sample = UInt32((channel + 1) * 83_886)
                    let byte = dataOffset + (frame * bwfChannels + channel) * 3
                    bytes[byte] = UInt8(truncatingIfNeeded: sample)
                    bytes[byte + 1] = UInt8(truncatingIfNeeded: sample >> 8)
                    bytes[byte + 2] = UInt8(truncatingIfNeeded: sample >> 16)
                }
            }
        }
        let meterURL = bwfURL.deletingLastPathComponent().appendingPathComponent("bed-meters.wav")
        try meterFixture.write(to: meterURL)
        let nativePlayer = PlaybackModel(resources: URL(fileURLWithPath: "/no-decoding-engines"))
        nativePlayer.volume = 0; nativePlayer.files = [meterURL]; nativePlayer.select(meterURL)
        let nativePlayDeadline = Date().addingTimeInterval(15)
        while nativePlayer.elapsed < 0.25 && Date() < nativePlayDeadline { try await Task.sleep(for: .milliseconds(25)) }
        try require(nativePlayer.isADMBWF && nativePlayer.playing && !nativePlayer.isDecoding && nativePlayer.objectPositions.count == 15,
                    "BWF must start actual PCM-clock playback and its object monitor: \(nativePlayer.status)")
        try require(nativePlayer.meterNames == ["L", "R", "C", "LFE", "Ls", "Rs"] &&
                    nativePlayer.meterLayout.name == "5.1" && nativePlayer.meterLayout.channels == 6 &&
                    nativePlayer.layout.name == "9.1.6" && nativePlayer.heldPeaks.count == 6,
                    "ADM meters must match the real bed without overwriting the compressed speaker-layout preference")
        try require(nativePlayer.objectMonitor.bedRows.map(\.name) == nativePlayer.meterNames,
                    "Bed group must include LFE and the same abbreviated bound tracks as the ADM meters")
        let bedMeterDeadline = Date().addingTimeInterval(3)
        while !nativePlayer.levels.contains(where: { $0 > 0.0001 }), Date() < bedMeterDeadline {
            try await Task.sleep(for: .milliseconds(25))
        }
        try require(nativePlayer.levels.count == 6 && nativePlayer.levels.enumerated().allSatisfy {
            abs($0.element - Float(($0.offset + 1) * 83_886) / 8_388_608) < 0.000001
        }, "Every ADM bed meter, including LFE, must show its own consumed PCM signal")
        let bedIDs = Set(nativePlayer.objectMonitor.bedRows.map(\.id))
        nativePlayer.objectMonitor.setObject(nativePlayer.admBedChannels[0].id, soloMode: false, enabled: true)
        nativePlayer.objectMonitor.setObject(nativePlayer.admBedChannels[1].id, soloMode: true, enabled: true)
        let manualMute = nativePlayer.objectMonitor.muted, manualSolo = nativePlayer.objectMonitor.solo
        nativePlayer.objectMonitor.muteBedObjects = true
        try require(nativePlayer.muted == Set(0..<6) && nativePlayer.solo.isEmpty &&
                    nativePlayer.meterNames.indices.allSatisfy { !nativePlayer.channelEnabled($0) && !nativePlayer.channelControlsAvailable($0) } &&
                    nativePlayer.objectMonitor.bedRows.allSatisfy {
                        nativePlayer.objectMonitor.controlIsActive($0.id, soloMode: false) &&
                        !nativePlayer.objectMonitor.controlIsActive($0.id, soloMode: true)
                    } && nativePlayer.objectMonitor.effectiveMuted(in: nativeSnapshot.mixPositions).isSuperset(of: bedIDs),
                    "ADM bed mute must include every bound bed and LFE, showing M only in list and meters")
        nativePlayer.setChannel(3, soloMode: true, enabled: true)
        nativePlayer.objectMonitor.setObject(ADMObjectPosition.lfeID, soloMode: false, enabled: false)
        try require(nativePlayer.objectMonitor.muted == manualMute && nativePlayer.objectMonitor.solo == manualSolo && nativePlayer.muted == Set(0..<6),
                    "Global bed mute must retain its M overlay without changing manual selections")
        nativePlayer.objectMonitor.muteBedObjects = false
        try require(nativePlayer.muted == [0] && nativePlayer.solo == [1] &&
                    nativePlayer.objectMonitor.muted == manualMute && nativePlayer.objectMonitor.solo == manualSolo,
                    "Disabling global bed mute must restore the prior manual M/S state")
        nativePlayer.objectMonitor.setObject(nativePlayer.admBedChannels[0].id, soloMode: false, enabled: false)
        nativePlayer.objectMonitor.setObject(nativePlayer.admBedChannels[1].id, soloMode: true, enabled: false)
        let dynamicObject = nativePlayer.objectPositions[0].id
        nativePlayer.objectMonitor.setObject(dynamicObject, soloMode: true, enabled: true)
        try require(nativePlayer.admHasSolo && nativePlayer.solo.isEmpty &&
                    nativePlayer.meterNames.indices.allSatisfy { !nativePlayer.channelEnabled($0) },
                    "A dynamic object solo must suppress every bed meter without selecting a bed solo button")
        nativePlayer.objectMonitor.setObject(dynamicObject, soloMode: true, enabled: false)
        nativePlayer.setChannel(0, soloMode: false, enabled: true)
        let firstBed = nativePlayer.admBedChannels[0].id
        try require(nativePlayer.objectMonitor.muted.contains(firstBed) && nativePlayer.muted == [0] &&
                    nativePlayer.audioOutput == .admBWF && !nativePlayer.channelEnabled(0),
                    "ADM meter mute must control the bound bed and keep ADM output")
        nativePlayer.objectMonitor.setObject(firstBed, soloMode: true, enabled: true)
        try require(nativePlayer.solo == [0] && nativePlayer.muted.isEmpty && nativePlayer.channelEnabled(0) && !nativePlayer.channelEnabled(1),
                    "ADM list controls must synchronize meter S/M and solo gating")
        nativePlayer.setChannel(0, soloMode: true, enabled: false)
        nativePlayer.setChannel(3, soloMode: true, enabled: true)
        try require(nativePlayer.objectMonitor.solo == [ADMObjectPosition.lfeID] && nativePlayer.solo == [3],
                    "ADM LFE meter must map to the real final PCM channel, not the fourth object")
        nativePlayer.objectMonitor.setObject(ADMObjectPosition.lfeID, soloMode: true, enabled: false)
        for index in nativePlayer.meterNames.indices { nativePlayer.setChannel(index, soloMode: true, enabled: true) }
        try require(nativePlayer.solo.isEmpty && nativePlayer.objectMonitor.solo.isEmpty,
                    "Soloing every ADM bed meter must clear the bed solo selection")
        for index in nativePlayer.meterNames.indices { nativePlayer.setChannel(index, soloMode: false, enabled: true) }
        try require(nativePlayer.muted.isEmpty && nativePlayer.objectMonitor.muted.isEmpty,
                    "Muting every ADM bed meter must clear the bed mute selection")
        nativePlayer.setOutput(0, soloMode: true, enabled: true)
        try require(nativePlayer.audioOutput == .admBWF, "Device controls must preserve ADM playback for ADM inputs")
        nativePlayer.setOutput(0, soloMode: true, enabled: false)
        nativePlayer.pause()
        let nativeTime = nativePlayer.elapsed, nativePositions = nativePlayer.objectPositions
        try await Task.sleep(for: .milliseconds(200))
        try require(nativePlayer.elapsed == nativeTime && nativePlayer.objectPositions == nativePositions,
                    "Pausing BWF must freeze both the consumed audio clock and object positions")
        nativePlayer.seek(to: 16)
        try require(nativePlayer.objectPositions == nativePositions && nativePlayer.objectMonitor.isPreparingSeek &&
                    nativePlayer.objectMonitor.seekRevision == 1,
                    "Real paused ADM seeking must retain old objects until admission and publish an explicit visual transition")
        let nativeSeekDeadline = Date().addingTimeInterval(10)
        while nativePlayer.isDecoding && Date() < nativeSeekDeadline { try await Task.sleep(for: .milliseconds(25)) }
        try require(nativePlayer.paused && !nativePlayer.isDecoding && !nativePlayer.objectMonitor.isPreparingSeek && abs(nativePlayer.elapsed - 16) < 0.01 &&
                    nativePlayer.objectPositions.count == 15, "Native BWF forward seek must remain synchronized")
        nativePlayer.play()
        let nativeEndDeadline = Date().addingTimeInterval(5)
        while nativePlayer.playing && Date() < nativeEndDeadline { try await Task.sleep(for: .milliseconds(25)) }
        try require(!nativePlayer.playing && nativePlayer.status == "播放结束", "Native BWF must drain and end normally")
        nativePlayer.select(input, autoplay: false)
        try require(!nativePlayer.isADMBWF && nativePlayer.meterNames == nativePlayer.names && nativePlayer.meterLayout == nativePlayer.layout &&
                    nativePlayer.heldPeaks.count == nativePlayer.names.count && nativePlayer.levels.allSatisfy { $0 == 0 },
                    "Changing to compressed Atmos must restore rendered meter layout and channels")
        nativePlayer.clearPlaylist(); native.cancel()
        try require(!nativePlayer.admHasSolo && nativePlayer.admBedChannels.isEmpty &&
                    nativePlayer.heldPeaks.count == nativePlayer.names.count && nativePlayer.heldPeaks.allSatisfy { $0 == 0 },
                    "Clearing native ADM must reset the bed layout and peaks")
        print("PASS native ADM BWF: exact 21-channel PCM binding, original object names, engine-free playback, pause, seek, end and input transition")

        let bed712URL = bwfURL.deletingLastPathComponent().appendingPathComponent("bed-7.1.2.wav")
        try bed712Fixture().write(to: bed712URL)
        let bedPlayer = PlaybackModel(resources: URL(fileURLWithPath: "/no-decoding-engines"))
        bedPlayer.volume = 0; bedPlayer.files = [bed712URL]; bedPlayer.select(bed712URL)
        let bed712Deadline = Date().addingTimeInterval(10)
        while bedPlayer.elapsed < 0.15, Date() < bed712Deadline { try await Task.sleep(for: .milliseconds(25)) }
        let expected712 = ["L", "R", "C", "LFE", "Ls", "Rs", "Lrs", "Rrs", "Ltm", "Rtm"]
        try require(bedPlayer.playing && !bedPlayer.isDecoding && bedPlayer.meterLayout.name == "7.1.2" &&
                    bedPlayer.meterNames == expected712 && bedPlayer.objectMonitor.bedRows.map(\.name) == expected712,
                    "Shuffled native 7.1.2 bed must show the requested order in both meters and list")
        let sourceIndices = [5, 6, 2, 3, 1, 4, 8, 7, 9, 0]
        try require(bedPlayer.levels.enumerated().allSatisfy {
            abs($0.element - Float(sourceIndices[$0.offset] + 1) * 0.01) < 0.00001
        }, "Sorting 7.1.2 labels must preserve each original PCM binding, including LFE and top middle tracks")
        bedPlayer.objectMonitor.muteBedObjects = true
        try require(bedPlayer.muted == Set(0..<10) && bedPlayer.solo.isEmpty &&
                    bedPlayer.objectMonitor.bedRows.allSatisfy { bedPlayer.objectMonitor.controlIsActive($0.id, soloMode: false) },
                    "Native 7.1.2 global bed mute must illuminate all ten M buttons, including LFE")
        bedPlayer.clearPlaylist()
        print("PASS 7.1.2 native ADM: requested order, shuffled exact PCM bindings and all ten bed M controls")

        let player = PlaybackModel()
        try require(player.objectRenderer == .dolby, "Default object engine must be Dolby JOC")
        try require(player.audioOutput == .speakerLayout, "Default audio output must follow the speaker layout")
        player.setChannel(0, soloMode: false, enabled: true)
        try require(player.audioOutput == .speakerLayout, "Speaker mute must select speaker-layout output")
        player.audioOutput = .admBWF
        player.setOutput(0, soloMode: true, enabled: true)
        try require(player.audioOutput == .speakerLayout, "Device meter controls must select speaker-layout output")
        player.audioOutput = .admBWF
        player.volume = 0
        player.files = [input]
        player.select(input)
        let deadline = Date().addingTimeInterval(30)
        while (player.elapsed < 0.3 || player.objectPositions.isEmpty), Date() < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        try require(player.playing && player.elapsed >= 0.3, "PCM playback must start after ADM is ready")
        try require(player.startupTimings["engineReady"]! >= player.startupTimings["firstADM"]! &&
                    player.startupTimings["engineReady"]! >= player.startupTimings["firstPCM"]!,
                    "Core Audio must start after both PCM and ADM are ready")
        try require(player.objectPositions.count == 15, "Monitor must display parsed objects during PCM playback")
        try require(player.objectMonitor.controlRows.count == 16 &&
                    player.objectMonitor.bedRows.map(\.id) == [ADMObjectPosition.lfeID] &&
                    !player.objectPositions.contains { $0.id == ADMObjectPosition.lfeID },
                    "LFE must belong to the bed group without becoming a monitored sphere")
        player.pause()
        try await Task.sleep(for: .milliseconds(100))
        let frozen = player.objectPositions, frozenTime = player.elapsed
        try await Task.sleep(for: .milliseconds(250))
        try require(player.objectPositions == frozen && player.elapsed == frozenTime, "Pause must freeze both PCM clock and objects")
        try require(player.objectMonitor.frameProvider?().map { [$0.x, $0.y, $0.z] } == frozen.map { [$0.x, $0.y, $0.z] }, "Visible frame provider must use the same paused PCM clock")
        player.seek(to: 1.5)
        try await Task.sleep(for: .milliseconds(300))
        try require(abs(player.elapsed - 1.5) < 0.1 && player.paused && !player.objectPositions.isEmpty,
                    "Paused seek must select matching ADM time")
        player.audioOutput = .speakerLayout
        player.objectMonitor.setObject(ADMObjectPosition.lfeID, soloMode: true, enabled: true)
        try require(player.audioOutput == .admBWF && player.objectMonitor.solo == [ADMObjectPosition.lfeID],
                    "LFE solo must select ADM output using the same controls as objects")
        player.objectMonitor.setObject(ADMObjectPosition.lfeID, soloMode: false, enabled: true)
        try require(player.objectMonitor.solo.isEmpty && player.objectMonitor.muted == [ADMObjectPosition.lfeID],
                    "LFE M/S must be mutually exclusive")
        player.objectMonitor.setObject(ADMObjectPosition.lfeID, soloMode: false, enabled: false)
        player.audioOutput = .speakerLayout
        let ids = Set(player.objectPositions.map(\.id))
        for id in ids { player.objectMonitor.setObject(id, soloMode: false, enabled: true) }
        try require(player.audioOutput == .admBWF, "Object M must automatically select ADM output")
        for _ in 0..<35 {
            player.refreshObjects(at: player.elapsed)
            try await Task.sleep(for: .milliseconds(50))
        }
        try require(player.objectMonitor.frameProvider?().allSatisfy { $0.level < 0.0001 } == true,
                    "Object mute must decay to invisible instead of leaving static full-color balls")
        let firstID = player.objectPositions[0].id
        player.audioOutput = .speakerLayout
        player.objectMonitor.setObject(firstID, soloMode: true, enabled: true)
        try require(player.audioOutput == .admBWF, "Object S must automatically select ADM output")
        try require(player.objectMonitor.solo == [firstID] && !player.objectMonitor.muted.contains(firstID),
                    "Object S/M must be mutually exclusive")
        for id in ids { player.objectMonitor.setObject(id, soloMode: false, enabled: false) }
        for _ in 0..<10 {
            player.refreshObjects(at: player.elapsed)
            try await Task.sleep(for: .milliseconds(50))
        }
        try require(player.objectMonitor.frameProvider?().filter { $0.id != firstID }.allSatisfy { $0.level == 0 } == true,
                    "Solo must retain only selected objects after release fade")
        player.objectMonitor.setObject(firstID, soloMode: true, enabled: false)
        let queued = player.files, originalSource = player.file
        player.layout = RenderLayout.supported.first { $0.name == "7.1.4" }!
        let layoutDeadline = Date().addingTimeInterval(15)
        while player.isDecoding, Date() < layoutDeadline { try await Task.sleep(for: .milliseconds(50)) }
        try require(!player.isDecoding && player.paused && abs(player.elapsed - 1.5) < 0.1 && player.names.count == 12 &&
                    player.files == queued && player.file == originalSource && player.objectPositions.count == 15,
                    "Changing speaker layout must re-decode without clearing the song or moving its paused position")
        player.pause()
        let currentTime = player.elapsed
        player.layout = RenderLayout.supported.first { $0.name == "5.1" }!
        while player.isDecoding, Date() < layoutDeadline { try await Task.sleep(for: .milliseconds(50)) }
        try require(player.playing && !player.paused && player.names.count == 6 && player.elapsed >= currentTime && player.file == originalSource,
                    "Changing layout during playback must resume the same song")
        player.pause()
        player.seek(to: 1.5)
        while player.isDecoding, Date() < layoutDeadline { try await Task.sleep(for: .milliseconds(50)) }
        player.audioOutput = .speakerLayout
        player.objectRenderer = .cavern
        while player.objectPositions.isEmpty, Date() < deadline { try await Task.sleep(for: .milliseconds(50)) }
        try require(player.paused && abs(player.elapsed - 1.5) < 0.1 && player.objectPositions.count == 15,
                    "Changing ADM engine must preserve PCM transport")
        player.clearPlaylist()
        try require(player.objectPositions.isEmpty && !player.playing, "Queue removal clears object scene and PCM")
        try require(player.objectMonitor.frameProvider == nil && !player.objectMonitor.isPlaying,
                    "Queue removal must release the native frame provider")
        print("Startup times: \(player.startupTimings)")
        print("PASS PCM playback + ADM monitor: joint readiness, pause, seek, gated engine switch, queue clear")

        let continuous = PlaybackModel(resources: resources)
        continuous.objectRenderer = .openJOC
        continuous.volume = 0; continuous.files = [input]; continuous.select(input)
        let continuityDeadline = Date().addingTimeInterval(40)
        var lastElapsed = 0.0, lastAdvance = Date(), longestStall = 0.0
        while continuous.elapsed < 17, Date() < continuityDeadline {
            try await Task.sleep(for: .milliseconds(50))
            if continuous.elapsed > lastElapsed {
                if lastElapsed > 0.1 { longestStall = max(longestStall, Date().timeIntervalSince(lastAdvance)) }
                lastAdvance = Date(); lastElapsed = continuous.elapsed
            }
        }
        try require(continuous.elapsed >= 17 && longestStall < 0.5,
                    "Uncached OpenJOC playback must continue past 2s and the 15s handover without starvation: \(continuous.elapsed)s, stall \(longestStall)s / \(continuous.status)")
        continuous.clearPlaylist()
        print("PASS continuous uncached OpenJOC playback through 17s, longest clock stall \(longestStall)s")

        // Delay the real metadata engine while keeping the real PCM decoder
        // intact, proving silence is enforced when PCM arrives first.
        let delayedResources = FileManager.default.temporaryDirectory.appendingPathComponent("ADMReadyGate-\(UUID())")
        defer { try? FileManager.default.removeItem(at: delayedResources) }
        try FileManager.default.createDirectory(at: delayedResources, withIntermediateDirectories: true)
        for item in try FileManager.default.contentsOfDirectory(at: resources, includingPropertiesForKeys: nil) {
            if item.lastPathComponent == "OpenJOC" { continue }
            try FileManager.default.createSymbolicLink(at: delayedResources.appendingPathComponent(item.lastPathComponent), withDestinationURL: item)
        }
        let delayedJOC = delayedResources.appendingPathComponent("OpenJOC")
        try FileManager.default.createDirectory(at: delayedJOC, withIntermediateDirectories: true)
        let originalJOC = resources.appendingPathComponent("OpenJOC")
        for item in try FileManager.default.contentsOfDirectory(at: originalJOC, includingPropertiesForKeys: nil) where item.lastPathComponent != "openjoc" {
            try FileManager.default.createSymbolicLink(at: delayedJOC.appendingPathComponent(item.lastPathComponent), withDestinationURL: item)
        }
        let originalExecutable = originalJOC.appendingPathComponent("openjoc").path.replacingOccurrences(of: "'", with: "'\\''")
        let delayedExecutable = delayedJOC.appendingPathComponent("openjoc")
        // Delay only the whole-file replay. Priority prefixes still execute the
        // real OpenJOC binary, so a seek beyond 15s must use real targeted data.
        try "#!/bin/sh\ncase \"$*\" in *--metadata-progress*) /bin/sleep 12 ;; esac\nexec '\(originalExecutable)' \"$@\"\n".write(to: delayedExecutable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: delayedExecutable.path)
        FileHandle.standardOutput.write(Data("START prioritized seek and engine-switch checks\n".utf8))
        let forwardPlayer = PlaybackModel(resources: delayedResources)
        forwardPlayer.volume = 0; forwardPlayer.files = [input]
        forwardPlayer.select(input, initiallyPaused: true)
        var forwardDeadline = Date().addingTimeInterval(8)
        while (forwardPlayer.isDecoding || !forwardPlayer.playing), Date() < forwardDeadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        try require(forwardPlayer.playing && !forwardPlayer.isDecoding && forwardPlayer.paused,
                    "Initial priority prefix must be playable before delayed full admission")
        forwardPlayer.seek(to: 20)
        forwardDeadline = Date().addingTimeInterval(8)
        while (forwardPlayer.isDecoding || !forwardPlayer.playing), Date() < forwardDeadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        try require(forwardPlayer.playing && !forwardPlayer.isDecoding && forwardPlayer.paused &&
                    abs(forwardPlayer.elapsed - 20) < 0.05 && forwardPlayer.objectPositions.count == 15 &&
                    forwardPlayer.startupTimings["engineReady"] != nil,
                    "Forward seek beyond 15s must prepare matching PCM/ADM before full replay: \(forwardPlayer.status)")
        forwardPlayer.objectRenderer = .cavern
        forwardDeadline = Date().addingTimeInterval(8)
        while (forwardPlayer.isDecoding || !forwardPlayer.playing), Date() < forwardDeadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        try require(forwardPlayer.playing && !forwardPlayer.isDecoding && forwardPlayer.objectPositions.count == 15,
                    "Cavern must be ready at the same paused time")
        forwardPlayer.objectRenderer = .openJOC
        forwardDeadline = Date().addingTimeInterval(30)
        while (forwardPlayer.isDecoding || forwardPlayer.objectPositions.count != 15 ||
               !forwardPlayer.objectPositions.allSatisfy { $0.name.hasPrefix("OpenJOC") }), Date() < forwardDeadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        try require(forwardPlayer.playing && !forwardPlayer.isDecoding && forwardPlayer.paused &&
                    abs(forwardPlayer.elapsed - 20) < 0.05 && forwardPlayer.objectPositions.count == 15 &&
                    forwardPlayer.objectPositions.allSatisfy { $0.name.hasPrefix("OpenJOC") },
                    "Switching Cavern back to OpenJOC after 15s must use a covering OpenJOC prefix: playing=\(forwardPlayer.playing), decoding=\(forwardPlayer.isDecoding), paused=\(forwardPlayer.paused), time=\(forwardPlayer.elapsed), names=\(forwardPlayer.objectPositions.prefix(2).map { $0.name }), status=\(forwardPlayer.status)")
        let beforeReplay = forwardPlayer.objectPositions
        try await Task.sleep(for: .milliseconds(250))
        try require(forwardPlayer.objectPositions == beforeReplay, "Prioritized objects must share the paused PCM clock")
        forwardPlayer.clearPlaylist()
        FileHandle.standardOutput.write(Data("PASS incomplete forward seek at 20s and Cavern/OpenJOC switching: real covering prefix\n".utf8))
        let priorityReplay = ADMVisualizationSession(file: input, renderer: .openJOC, resources: delayedResources, priorityUntil: 22)
        defer { priorityReplay.cancel() }
        var replaySnapshot = priorityReplay.snapshot(at: 20)
        var replayDeadline = Date().addingTimeInterval(8)
        while (replaySnapshot.positions.isEmpty || priorityReplay.audio.snapshot.rate == 0 ||
               Double(priorityReplay.audio.snapshot.frames) / max(1, priorityReplay.audio.snapshot.rate) < 21),
              replaySnapshot.error == nil, Date() < replayDeadline {
            try await Task.sleep(for: .milliseconds(25))
            replaySnapshot = priorityReplay.snapshot(at: 20)
        }
        try require(!replaySnapshot.finished && replaySnapshot.positions.count == 15 &&
                    Double(priorityReplay.audio.snapshot.frames) / max(1, priorityReplay.audio.snapshot.rate) >= 21,
                    "A 22s priority prefix must publish real objects at 20s ahead of full admission")
        let priorityPositions = replaySnapshot.positions
        replayDeadline = Date().addingTimeInterval(60)
        while !replaySnapshot.finished, replaySnapshot.error == nil, Date() < replayDeadline {
            try require(replaySnapshot.positions == priorityPositions,
                        "Full replay must not erase or change admitted future prefix positions: \(replaySnapshot.positions) vs \(priorityPositions)")
            try await Task.sleep(for: .milliseconds(25))
            replaySnapshot = priorityReplay.snapshot(at: 20)
        }
        try require(replaySnapshot.finished && replaySnapshot.error == nil &&
                    replaySnapshot.availableUntil > 160 && replaySnapshot.positions == priorityPositions,
                    "Full replay must complete with the prioritized 20s objects retained")
        priorityReplay.cancel()
        FileHandle.standardOutput.write(Data("PASS covering-prefix metadata remains stable at 20s through completed full replay\n".utf8))
        try "#!/bin/sh\n/bin/sleep 2\nexec '\(originalExecutable)' \"$@\"\n".write(to: delayedExecutable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: delayedExecutable.path)
        let delayedPlayer = PlaybackModel(resources: delayedResources)
        delayedPlayer.objectRenderer = .openJOC
        delayedPlayer.volume = 0
        delayedPlayer.files = [input]
        delayedPlayer.select(input)
        let delayedDeadline = Date().addingTimeInterval(30)
        while delayedPlayer.startupTimings["firstPCM"] == nil, Date() < delayedDeadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        try require(delayedPlayer.startupTimings["firstPCM"] != nil && delayedPlayer.startupTimings["firstADM"] == nil,
                    "Delay fixture must deliver PCM before ADM")
        try await Task.sleep(for: .milliseconds(200))
        try require(delayedPlayer.elapsed == 0 && delayedPlayer.isDecoding && delayedPlayer.outputLevels == [0, 0] &&
                    !delayedPlayer.objectMonitor.isPlaying && delayedPlayer.startupTimings["engineReady"] == nil && delayedPlayer.decodeProgress == 0,
                    "Pending ADM must keep Core Audio silent and clocks frozen")
        while delayedPlayer.elapsed < 0.2, delayedPlayer.playing, Date() < delayedDeadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        try require(delayedPlayer.elapsed >= 0.2 && delayedPlayer.objectPositions.count == 15,
                    "Ready ADM and PCM must start together after the delay")
        delayedPlayer.clearPlaylist()
        delayedPlayer.files = [input]
        delayedPlayer.select(input)
        delayedPlayer.clearPlaylist()
        try await Task.sleep(for: .milliseconds(300))
        try require(!delayedPlayer.playing && delayedPlayer.startupTimings["engineReady"] == nil && delayedPlayer.objectPositions.isEmpty && delayedPlayer.decodeProgress == 0,
                    "Clearing a pending song must not resurrect audio from a stale preparation: playing=\(delayedPlayer.playing), ready=\(String(describing: delayedPlayer.startupTimings["engineReady"])), objects=\(delayedPlayer.objectPositions.count), progress=\(delayedPlayer.decodeProgress), status=\(delayedPlayer.status)")
        print("PASS delayed real ADM: PCM ready first stays silent, synchronized start, pending cancellation")

        // Ordinary PCM remains playable through its channel route; it must not
        // fabricate ADM objects just because OpenJOC is selected.
        let wave = URL(fileURLWithPath: arguments[3])
        player.decoder = .cavernRenderer
        player.objectRenderer = .openJOC
        player.files = [wave]
        player.select(wave)
        let failureDeadline = Date().addingTimeInterval(15)
        while player.status != "播放结束" && Date() < failureDeadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        try require(!player.isADMBWF && player.isChannelAudio && player.channelAudioInfo?.channels == 2 &&
                    !player.playing && player.objectPositions.isEmpty && player.status == "播放结束",
                    "Ordinary WAV must use conventional PCM playback without fabricated ADM objects: \(player.status) / \(player.objectStatus)")
        player.clearPlaylist()
        print("PASS ordinary WAV: conventional PCM playback, no fabricated ADM objects")

        let state = PlaybackPCM(names: ["L", "R"])
        let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 128)!
        buffer.frameLength = 128
        state.render(128, UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList))
        try require(state.frames == 0, "Buffering must not advance the object sample clock")
        try require(state.push(Array(repeating: 0, count: 256)), "PCM fixture")
        state.render(128, UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList))
        try require(state.frames == 128, "Clock must count consumed PCM samples")
        state.render(128, UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList))
        try require(state.frames == 128, "Underflow must freeze the sample clock")
        let objectMix = PlaybackPCM(names: ["Object", "Object"])
        let mixPositions = [ADMObjectPosition(id: "left", name: "left", x: -1, y: 0, z: 0, ordinal: 1),
                            ADMObjectPosition(id: "right", name: "right", x: 1, y: 0.25, z: 0, ordinal: 2)]
        objectMix.lock.withLock { objectMix.setObjects(mixPositions, muted: [], solo: ["left"], rate: 48_000) }
        let mixBuffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 32_768)!
        mixBuffer.frameLength = 32_768
        try require(objectMix.push(Array(repeating: 0.2, count: 65_536)), "Object PCM mixer fixture")
        objectMix.render(32_768, UnsafeMutableAudioBufferListPointer(mixBuffer.mutableAudioBufferList))
        let l = mixBuffer.floatChannelData![0][32_767], r = mixBuffer.floatChannelData![1][32_767]
        try require(l > 0.15 && abs(r) < 0.001, "Object solo must affect the real PCM mix after its smooth gain ramp")
        objectMix.lock.withLock { objectMix.setObjects(mixPositions, muted: ["left", "right"], solo: [], rate: 48_000) }
        try require(objectMix.push(Array(repeating: 0.2, count: 65_536)), "Mute mixer fixture")
        objectMix.render(32_768, UnsafeMutableAudioBufferListPointer(mixBuffer.mutableAudioBufferList))
        try require(abs(mixBuffer.floatChannelData![0][32_767]) < 0.001 && abs(mixBuffer.floatChannelData![1][32_767]) < 0.001,
                    "Object mute must actually silence both device channels")
        print("PASS real ADM PCM object mixer: position panning, solo, mute and smooth ramps")
        let bedState = ADMMonitorState()
        let bedPositions = [ADMObjectPosition(id: "bed", name: "Bed", x: -1, y: 1, z: 0, ordinal: 1),
                            ADMObjectPosition(id: "moving", name: "Moving", x: 0.8, y: 0.2, z: 0.5, ordinal: 2)]
        bedState.updateLevels(bedPositions)
        bedState.muteBedObjects = true
        let visual = bedState.applyingControls(bedPositions)
        try require(visual[0].bedMuted && !visual[1].bedMuted && visual[0].level > 0,
                    "Bed toggle must mark matched balls grey without hiding them or muting moving objects")
        let bedMix = PlaybackPCM(names: ["Object", "Object"])
        bedMix.lock.withLock { bedMix.setObjects(bedPositions, muted: bedState.effectiveMuted(in: bedPositions), solo: [], rate: 48_000) }
        try require(bedMix.push((0..<32_768).flatMap { _ in [Float(0.2), Float(0)] }), "Bed mute PCM fixture")
        bedMix.render(32_768, UnsafeMutableAudioBufferListPointer(mixBuffer.mutableAudioBufferList))
        try require(abs(mixBuffer.floatChannelData![0][32_767]) < 0.001 && abs(mixBuffer.floatChannelData![1][32_767]) < 0.001,
                    "Bed toggle must silence matched object PCM after the gain ramp")
        bedState.muteBedObjects = false
        bedMix.lock.withLock { bedMix.setObjects(bedPositions, muted: bedState.effectiveMuted(in: bedPositions), solo: [], rate: 48_000) }
        try require(bedMix.push((0..<32_768).flatMap { _ in [Float(0.2), Float(0)] }), "Bed restoration PCM fixture")
        bedMix.render(32_768, UnsafeMutableAudioBufferListPointer(mixBuffer.mutableAudioBufferList))
        try require(mixBuffer.floatChannelData![0][32_767] > 0.19 && !bedState.applyingControls(bedPositions)[0].bedMuted,
                    "Disabling bed mute must restore the original PCM and colored sphere")
        bedState.setObject("moving", soloMode: false, enabled: true)
        bedState.muteBedObjects = true; bedState.muteBedObjects = false
        try require(bedState.effectiveMuted(in: bedPositions) == ["moving"],
                    "Bed toggle must preserve manual mute selections")
        print("PASS coordinate bed mute: full 9.1.6 matching, neutral materials, actual PCM mute and restoration")
        let lfeMix = PlaybackPCM(names: ["Object", "Object", "LFE"])
        let lfeSamples = (0..<32_768).flatMap { _ in [Float(0.2), Float(0.3), Float(0.4)] }
        func renderLFE(solo: Set<String>, muted: Set<String>) throws -> (Float, Float) {
            lfeMix.lock.withLock { lfeMix.setObjects(mixPositions, muted: muted, solo: solo, rate: 48_000) }
            try require(lfeMix.push(lfeSamples), "LFE PCM fixture")
            lfeMix.render(32_768, UnsafeMutableAudioBufferListPointer(mixBuffer.mutableAudioBufferList))
            return (mixBuffer.floatChannelData![0][32_767], mixBuffer.floatChannelData![1][32_767])
        }
        let lfeSolo = try renderLFE(solo: [ADMObjectPosition.lfeID], muted: [])
        try require(abs(lfeSolo.0 - 0.2) < 0.001 && abs(lfeSolo.1 - 0.2) < 0.001,
                    "LFE solo must silence objects and send only real LFE samples to both outputs")
        let lfeMute = try renderLFE(solo: [], muted: [ADMObjectPosition.lfeID])
        try require(abs(lfeMute.0 - 0.2) < 0.001 && abs(lfeMute.1 - 0.3) < 0.001,
                    "LFE mute must remove LFE while preserving object samples")
        let objectSolo = try renderLFE(solo: ["left"], muted: [])
        try require(abs(objectSolo.0 - 0.2) < 0.001 && abs(objectSolo.1) < 0.001,
                    "Object solo must also silence LFE")
        let globalBed = ADMMonitorState()
        globalBed.lfe = ADMObjectPosition(id: ADMObjectPosition.lfeID, name: "LFE", x: 0, y: 0, z: 0)
        globalBed.beds = [mixPositions[0]]
        globalBed.muteBedObjects = true
        let silentBed = try renderLFE(solo: [], muted: globalBed.effectiveMuted(in: mixPositions))
        try require(abs(silentBed.0) < 0.001 && abs(silentBed.1 - 0.3) < 0.001,
                    "Global bed mute must silence actual direct bed and LFE PCM, leaving the moving object audible")
        globalBed.muteBedObjects = false
        let restoredBed = try renderLFE(solo: [], muted: globalBed.effectiveMuted(in: mixPositions))
        try require(abs(restoredBed.0 - 0.4) < 0.001 && abs(restoredBed.1 - 0.5) < 0.001,
                    "Disabling global bed mute must restore direct bed and LFE samples")
        print("PASS LFE PCM controls: isolated stereo LFE, mute and object solo exclusion")
        print("PASS consumed-sample clock: buffering and underflow freeze visualization time")
    }
}
