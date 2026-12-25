import AppKit
import SceneKit
import SwiftUI

@main
struct SpeakerLayoutControlsSmoke {
    private static func report(_ text: String) {
        FileHandle.standardOutput.write(Data((text + "\n").utf8))
    }

    private static func require(_ condition: @autoclosure () -> Bool, _ message: String = "Assertion failed", line: UInt = #line) throws {
        guard condition() else {
            throw NSError(domain: "SpeakerLayoutControls", code: Int(line), userInfo: [NSLocalizedDescriptionKey: "line \(line): \(message)"])
        }
    }

    @MainActor private static func descendants<T: NSView>(_ view: NSView, as type: T.Type) -> [T] {
        (view as? T).map { [$0] } ?? view.subviews.flatMap { descendants($0, as: type) }
    }

    @MainActor private static func snapshot(_ view: NSView, rect: NSRect? = nil) throws -> Data {
        let rect = rect ?? view.bounds
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: rect) else {
            throw NSError(domain: "SpeakerLayoutControls", code: 1)
        }
        view.cacheDisplay(in: rect, to: bitmap)
        return bitmap.representation(using: .png, properties: [:])!
    }

    @MainActor private static func mouseEvent(_ type: NSEvent.EventType, at point: NSPoint,
                                             in canvas: SpeakerRoomSceneCanvas) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: canvas.convert(point, to: nil), modifierFlags: [],
                           timestamp: ProcessInfo.processInfo.systemUptime,
                           windowNumber: canvas.window!.windowNumber, context: nil,
                           eventNumber: 0, clickCount: 1, pressure: 1)!
    }

    @MainActor private static func drag(_ canvas: SpeakerRoomSceneCanvas, from point: NSPoint,
                                       to target: SpeakerMonitorViewpoint.Orbit) -> NSPoint {
        let destination = NSPoint(x: point.x + (canvas.yaw - target.yaw) / 0.008,
                                  y: point.y - (target.pitch - canvas.pitch) / 0.006)
        canvas.mouseDragged(with: mouseEvent(.leftMouseDragged, at: destination, in: canvas))
        return destination
    }

    @MainActor private static func run() async throws {
        let canonical = Dictionary(uniqueKeysWithValues: SpeakerMonitorLayout().configuredSpeakers.map { ($0.name, $0.position) })
        try require(SpeakerRoomLayout.preset(id: "5.1").earLevelSpeakers.map(\.name) == ["L", "R", "C", "LFE", "Ls", "Rs"],
                     "5.1 list must use standard channel order with LFE fourth")
        let configurations = SpeakerRoomLayout.rendererPresets.map(\.configuration)
        try require(Set(configurations).count == configurations.count, "Renderer must list each configuration only once")
        try require(Set(configurations) == Set(SpeakerRoomLayout.allPresets.map(\.configuration)),
                     "Renderer must retain every available channel configuration")
        for preset in SpeakerRoomLayout.allPresets {
            let renderer = SpeakerMonitorLayout.guideRenderer(preset)
            let standard = SpeakerRoomLayout.rendererPresets.first { $0.configuration == preset.configuration }!
            try require(renderer == SpeakerMonitorLayout.guideRenderer(standard),
                         "Physical mounting variants must produce identical Renderer channels and coordinates")
            try require(renderer.configuredSpeakers.allSatisfy { !$0.name.hasSuffix("d") },
                         "Renderer must display height channels rather than reflected modules")
            try require(renderer.lfeCount == 0 && renderer.configuredSpeakers.allSatisfy { $0.group != .lfe })
            let rendererPreset = SpeakerRoomLayout.rendererPreset(for: preset)
            try require(rendererPreset.earLevelSpeakers.map(\.name).contains("LFE") == (preset.lfe == 1),
                         "Renderer text list must include LFE in the ear-level layer")
            try require(rendererPreset.airLevelSpeakers.count == preset.top,
                         "Renderer text list must group every height channel in the air layer")
            try require(rendererPreset.earLevelSpeakers.allSatisfy { !$0.group.isOverhead }
                        && rendererPreset.airLevelSpeakers.allSatisfy { $0.group.isOverhead })
            try require(renderer.configuredSpeakers.count == preset.ground + preset.top,
                         "Renderer must retain every selected non-LFE channel, including 11.1.8")
            for speaker in renderer.configuredSpeakers {
                if let expected = canonical[speaker.name] {
                    try require(speaker.position == expected, "Guide coordinates must match the 9.1.6 Object bed")
                }
            }
        }
        report("PASS Renderer merges all 39 Room variants by channel configuration, uses canonical Object coordinates and excludes LFE")

        let state = SpeakerLayoutWorkspaceState()
        state.layoutID = "5.1.4-enabled"
        state.mode = .renderer
        try require(state.rendererConfiguration == "5.1.4")
        state.rendererConfiguration = "5.1.4"
        state.mode = .room
        try require(state.layoutID == "5.1.4-enabled", "Switching modes or reselecting a configuration must preserve the Room variant")
        state.rendererConfiguration = "7.1.6"
        try require(SpeakerRoomLayout.preset(id: state.layoutID).configuration == "7.1.6")
        state.layoutID = "5.1.2"
        let host = NSHostingView(rootView: SplitColumnHost(content: SpeakerLayoutWorkspaceView(state: state)))
        let window = NSWindow(contentRect: .init(x: 50, y: 80, width: 1000, height: 850),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        // Synthetic mouse events below must not race with the real pointer's
        // automatic tracking events when the test window appears underneath it.
        window.ignoresMouseEvents = true
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(500))
        let mode = descendants(host, as: StableSegmentedControl.self).first { $0.segmentCount == 2 }!
        let room = descendants(host, as: SpeakerLayoutRoomSceneHost.self).first!
        let renderer = descendants(host, as: SpeakerRoomSceneHost.self).first!
        let initialSize = mode.frame.size
        try require(initialSize == CGSize(width: 244, height: 36))
        try require(renderer.canvas.scene!.rootNode.childNode(withName: "rendererScreenGroup", recursively: true)?.isHidden == false,
                     "Guide Renderer must default to Dolby Atmos Renderer")
        let fullRoot = renderer.canvas.scene!.rootNode
        try require(fullRoot.childNode(withName: "LFE", recursively: false) == nil)
        try require(fullRoot.childNode(withName: "L", recursively: false)!.simdPosition == SIMD3<Float>(-1.5, 0, -2))

        func hoverPoint(in view: SCNView, node: SCNNode, name: String,
                        lookup: (NSPoint) -> String?) throws -> NSPoint {
            let projected = view.projectPoint(node.presentation.worldPosition)
            for dy in stride(from: -24.0, through: 24.0, by: 3) {
                for dx in stride(from: -24.0, through: 24.0, by: 3) {
                    let point = NSPoint(x: Double(projected.x) + dx, y: Double(projected.y) + dy)
                    if view.bounds.contains(point), lookup(point) == name { return point }
                }
            }
            throw NSError(domain: "SpeakerHover", code: 1, userInfo: [NSLocalizedDescriptionKey: "No hit for \(name)"])
        }
        let roomSpeaker = room.scene!.rootNode.childNode(withName: "L", recursively: true)!
        let display = room.scene!.rootNode.childNode(withName: "room.displayConfiguration", recursively: true)!.geometry as! SCNText
        try require(display.string as? String == "5.1.2", "Room screen must show only the selected configuration")
        try require(room.scene!.rootNode.childNode(withName: "room.displayLogo", recursively: true) == nil)
        try require(room.scene!.rootNode.childNode(withName: "room.displaySymbol", recursively: true) == nil)
        try require(room.pointOfView!.camera!.usesOrthographicProjection == false,
                    "Room remains in the fixed perspective view; the Room overhead view has been removed")
        try require(room.scene!.rootNode.childNode(withName: "speaker.heightOutline", recursively: true) == nil,
                    "Room no longer adds overhead-only dashed speaker outlines")
        let roomPoint = try hoverPoint(in: room, node: roomSpeaker.childNode(withName: "speaker.cabinet", recursively: true)!,
                                      name: "L", lookup: room.speakerName)
        let roomEvent = NSEvent.mouseEvent(with: .mouseMoved, location: room.convert(roomPoint, to: nil), modifierFlags: [],
                                          timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                          eventNumber: 0, clickCount: 0, pressure: 0)!
        room.mouseMoved(with: roomEvent)
        try await Task.sleep(for: .milliseconds(100))
        try require(renderer.canvas.highlightedSpeaker == "L", "Room scene hover must reach the shared list selection; actual=\(renderer.canvas.highlightedSpeaker ?? "nil"), hit=\(room.speakerName(at: roomPoint) ?? "nil"), active=\(room.interactionEnabled)")
        let roomCabinet = roomSpeaker.childNode(withName: "speaker.cabinet", recursively: true)!
        let roomStandBase = roomSpeaker.childNode(withName: "speaker.standBase", recursively: true)!
        try require(roomSpeaker.scale.x == 1 && roomCabinet.scale.x > 1,
                    "Room hover must highlight only the speaker cabinet")
        try require(roomStandBase.scale.x == 1,
                    "Hover must not enlarge the speaker stand base")
        try require((roomStandBase.geometry?.firstMaterial?.emission.contents as? NSColor)?.isEqual(to: NSColor.black) != true,
                    "Stand base material must remain outside the highlight effect")
        room.mouseExited(with: roomEvent)
        try await Task.sleep(for: .milliseconds(100))
        try require(renderer.canvas.highlightedSpeaker == nil, "Leaving the scene must clear hover")
        let sofa = room.scene!.rootNode.childNode(withName: "room.sofaSeat", recursively: true)!
        let sofaPoint = room.projectPoint(sofa.worldPosition)
        let sofaLocation = NSPoint(x: sofaPoint.x, y: sofaPoint.y)
        try require(room.isSofa(at: sofaLocation), "The sofa must be selectable from its projected position")
        let sofaEvent = NSEvent.mouseEvent(with: .mouseMoved, location: room.convert(sofaLocation, to: nil), modifierFlags: [],
                                          timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                          eventNumber: 0, clickCount: 1, pressure: 0)!
        room.mouseMoved(with: sofaEvent)
        let sofaHint = descendants(room, as: NSVisualEffectView.self).first { $0.accessibilityIdentifier() == "roomSofaHint" }!
        try require(!sofaHint.isHidden, "Hovering the sofa must show its friendly hint")
        room.mouseDown(with: sofaEvent)
        room.mouseExited(with: sofaEvent)
        try require(!sofaHint.isHidden, "Clicking must retain the sofa selection and hint after leaving")
        room.mouseDown(with: sofaEvent)
        try require(sofaHint.isHidden, "Clicking the sofa again must clear selection")
        report("PASS sofa hover, persistent click selection, friendly hint and deselection")

        for index in 0..<10 {
            // Simulate SwiftUI rewriting the environment size and rapidly reverse
            // selection before the previous page transition has completed.
            mode.controlSize = .mini
            if #available(macOS 26.0, *) {
                try require(mode.controlSize == .extraLarge)
            } else {
                try require(mode.controlSize == .large)
            }
            mode.selectedSegment = index.isMultiple(of: 2) ? 1 : 0
            _ = NSApp.sendAction(mode.action!, to: mode.target, from: mode)
            try await Task.sleep(for: .milliseconds(45))
            try require(mode.frame.size == initialSize, "Native control dimensions must not reset during switching")
            try require(descendants(host, as: SpeakerLayoutRoomSceneHost.self).first === room)
            try require(descendants(host, as: SpeakerRoomSceneHost.self).first === renderer,
                         "Page transitions must retain both native SceneKit views")
        }
        window.setContentSize(.init(width: 880, height: 760))
        try await Task.sleep(for: .milliseconds(200))
        try require(mode.frame.size == initialSize)
        mode.selectedSegment = 1
        _ = NSApp.sendAction(mode.action!, to: mode.target, from: mode)
        try await Task.sleep(for: .milliseconds(350))
        let rendererSpeaker = renderer.canvas.scene!.rootNode.childNode(withName: "R", recursively: false)!
        let rendererPoint = try hoverPoint(in: renderer.canvas, node: rendererSpeaker, name: "R", lookup: renderer.canvas.speakerName)
        let rendererEvent = mouseEvent(.mouseMoved, at: rendererPoint, in: renderer.canvas)
        renderer.canvas.mouseMoved(with: rendererEvent)
        try await Task.sleep(for: .milliseconds(100))
        try require(renderer.canvas.highlightedSpeaker == "R", "Renderer scene hover must reach the shared list selection")
        try require(rendererSpeaker.childNode(withName: "speakerMarker", recursively: false)!.scale.x > 1)
        try require(!room.interactionEnabled && renderer.canvas.sceneInteractionEnabled,
                     "Only the visible page may accept native scene interactions")
        room.mouseMoved(with: roomEvent)
        room.mouseExited(with: roomEvent)
        room.mouseDown(with: sofaEvent)
        try await Task.sleep(for: .milliseconds(100))
        try require(renderer.canvas.highlightedSpeaker == "R",
                     "Hidden Room events must not select its speakers or clear Renderer hover")
        renderer.canvas.mouseExited(with: rendererEvent)
        try await Task.sleep(for: .milliseconds(100))
        try require(renderer.canvas.highlightedSpeaker == nil)
        state.mode = .room
        try await Task.sleep(for: .milliseconds(350))
        let resizedRoomPoint = try hoverPoint(in: room, node: roomSpeaker.childNode(withName: "speaker.cabinet", recursively: true)!,
                                             name: "L", lookup: room.speakerName)
        let resizedRoomEvent = NSEvent.mouseEvent(with: .mouseMoved, location: room.convert(resizedRoomPoint, to: nil), modifierFlags: [],
                                                 timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                                 eventNumber: 0, clickCount: 0, pressure: 0)!
        room.mouseMoved(with: resizedRoomEvent)
        try await Task.sleep(for: .milliseconds(100))
        try require(room.interactionEnabled && !renderer.canvas.sceneInteractionEnabled)
        renderer.canvas.mouseMoved(with: rendererEvent)
        renderer.canvas.mouseExited(with: rendererEvent)
        try await Task.sleep(for: .milliseconds(100))
        try require(renderer.canvas.highlightedSpeaker == "L",
                     "Hidden Renderer events must not change Room hover; actual=\(renderer.canvas.highlightedSpeaker ?? "nil"), roomActive=\(room.interactionEnabled), rendererActive=\(renderer.canvas.sceneInteractionEnabled)")
        room.mouseExited(with: roomEvent)
        state.mode = .renderer
        try await Task.sleep(for: .milliseconds(350))
        report("PASS hidden Room and Renderer scenes cannot receive hover or click events across pages")
        report("PASS both native scenes hit-test speakers, update shared list highlights and clear hover on exit")
        state.rendererStyle = .logicPro
        try await Task.sleep(for: .milliseconds(100))
        try require(renderer.canvas.scene!.rootNode.childNode(withName: "rendererScreenGroup", recursively: true)?.isHidden == true)
        state.rendererStyle = .dolbyAtmosRenderer
        try await Task.sleep(for: .milliseconds(100))
        try require(renderer.canvas.scene!.rootNode.childNode(withName: "rendererScreenGroup", recursively: true)?.isHidden == false)
        report("PASS rapid mode changes and window resize preserve native control size and both scene identities; both monitor styles work")

        // Capture only the Renderer page's left controls, excluding SceneKit,
        // to verify that the vertical buttons also animate automatic matches.
        try await Task.sleep(for: .milliseconds(650))
        let rendererCanvas = renderer.canvas
        let sceneFrame = host.convert(renderer.bounds, from: renderer)
        let controlsRect = NSRect(x: 0, y: sceneFrame.minY, width: sceneFrame.minX, height: sceneFrame.height)
        try require(controlsRect.width > 40, "Renderer viewpoints must remain to the left of the scene")
        let rendererStart = NSPoint(x: rendererCanvas.bounds.midX, y: rendererCanvas.bounds.midY)
        rendererCanvas.mouseDown(with: mouseEvent(.leftMouseDown, at: rendererStart, in: rendererCanvas))
        let rendererFree = drag(rendererCanvas, from: rendererStart, to: .init(yaw: 0.24, pitch: 1.2, zoom: rendererCanvas.zoom))
        try await Task.sleep(for: .milliseconds(350))
        var verticalFrames: Set<Data> = [try snapshot(host, rect: controlsRect)]
        let rendererRear = drag(rendererCanvas, from: rendererFree,
                                to: .init(yaw: SpeakerMonitorViewpoint.rearYaw, pitch: 0, zoom: rendererCanvas.zoom))
        // Sample across the transition instead of depending on two exact
        // frame deadlines while SceneKit and the native glass share the GPU.
        for _ in 0..<12 {
            try await Task.sleep(for: .milliseconds(20))
            verticalFrames.insert(try snapshot(host, rect: controlsRect))
        }
        rendererCanvas.mouseUp(with: mouseEvent(.leftMouseUp, at: rendererRear, in: rendererCanvas))
        try await Task.sleep(for: .milliseconds(450))
        verticalFrames.insert(try snapshot(host, rect: controlsRect))
        try require(verticalFrames.count > 2,
                     "Renderer's vertical viewpoint selection must animate when dragging onto a preset")
        report("PASS Renderer viewpoint selection renders intermediate animation frames during dragging")

        let cameraHost = NSHostingView(rootView: SpeakerObjectMonitorView(speakers: .guideRenderer(SpeakerRoomLayout.preset(id: "9.1.6")), monitorStyle: .dolbyAtmosRenderer, sceneOnly: true))
        let cameraWindow = NSWindow(contentRect: .init(x: 100, y: 100, width: 800, height: 600),
                                    styleMask: [.titled], backing: .buffered, defer: false)
        cameraWindow.isReleasedWhenClosed = false
        cameraWindow.ignoresMouseEvents = true
        cameraWindow.contentView = cameraHost
        cameraWindow.makeKeyAndOrderFront(nil)
        defer { cameraWindow.close() }
        try await Task.sleep(for: .milliseconds(850))
        let cameraControl = descendants(cameraHost, as: StableSegmentedControl.self).first { $0.segmentCount == 6 }!
        let canvas = descendants(cameraHost, as: SpeakerRoomSceneHost.self).first!.canvas
        let initialYaw = canvas.yaw
        cameraControl.selectedSegment = 2
        _ = NSApp.sendAction(cameraControl.action!, to: cameraControl.target, from: cameraControl)
        try await Task.sleep(for: .milliseconds(150))
        try require(cameraControl.selectedSegment == 2, "Camera motion must keep the selected destination highlighted")
        try require(abs(canvas.yaw - initialYaw) > 0.001 && abs(canvas.yaw + .pi / 2) > 0.001,
                     "Camera must pass through intermediate poses rather than jump")
        cameraControl.selectedSegment = 3
        _ = NSApp.sendAction(cameraControl.action!, to: cameraControl.target, from: cameraControl)
        try await Task.sleep(for: .milliseconds(120))
        try require(cameraControl.selectedSegment == 3, "Reversing an active camera transition must preserve its new destination")
        try await Task.sleep(for: .milliseconds(750))
        try require(abs(canvas.yaw - .pi / 2) < 0.012)
        try require(cameraControl.selectedSegment == 3)
        report("PASS camera selection persists during real SceneKit animation, intermediate camera poses and interrupted reversal")

        // Exercise actual mouse events, including entering a preset before the
        // drag ends. The native selection must animate even without a click.
        let start = NSPoint(x: canvas.bounds.midX, y: canvas.bounds.midY)
        canvas.mouseDown(with: mouseEvent(.leftMouseDown, at: start, in: canvas))
        let free = drag(canvas, from: start, to: .init(yaw: 0.24, pitch: 1.2, zoom: canvas.zoom))
        try await Task.sleep(for: .milliseconds(350))
        try require(cameraControl.selectedSegment == 5, "Free dragging must select the custom viewpoint")
        let customImage = try snapshot(cameraControl)
        let overhead = drag(canvas, from: free, to: .init(yaw: 0, pitch: .pi / 2, zoom: canvas.zoom))
        try await Task.sleep(for: .milliseconds(55))
        try require(cameraControl.selectedSegment == 4, "Dragging into overhead must select it before mouse-up")
        let earlyImage = try snapshot(cameraControl)
        try await Task.sleep(for: .milliseconds(80))
        let middleImage = try snapshot(cameraControl)
        canvas.mouseUp(with: mouseEvent(.leftMouseUp, at: overhead, in: canvas))
        try await Task.sleep(for: .milliseconds(450))
        let overheadImage = try snapshot(cameraControl)
        try require(customImage != earlyImage && earlyImage != middleImage && middleImage != overheadImage,
                     "Programmatic native glass selection must render intermediate animation frames")
        try await Task.sleep(for: .milliseconds(120))
        let settledImage = try snapshot(cameraControl)
        try require(settledImage == overheadImage, "Selection must settle after its animation")
        report("PASS real dragging from custom to overhead animates the native glass selection before mouse-up")

        let layoutViewHost = NSHostingView(rootView: SpeakerObjectMonitorView(
            speakers: .guideRenderer(SpeakerRoomLayout.preset(id: "9.1.6")),
            showsOverheadPreset: false, monitorStyle: .dolbyAtmosRenderer, sceneOnly: true))
        let layoutViewWindow = NSWindow(contentRect: .init(x: 100, y: 100, width: 800, height: 600),
                                        styleMask: [.titled], backing: .buffered, defer: false)
        layoutViewWindow.isReleasedWhenClosed = false
        layoutViewWindow.ignoresMouseEvents = true
        layoutViewWindow.contentView = layoutViewHost
        layoutViewWindow.makeKeyAndOrderFront(nil)
        defer { layoutViewWindow.close() }
        try await Task.sleep(for: .milliseconds(350))
        let layoutViewControl = descendants(layoutViewHost, as: StableSegmentedControl.self).first { $0.segmentCount == 5 }
        try require(layoutViewControl?.label(forSegment: 0) == "角度"
                    && layoutViewControl?.label(forSegment: 4) == "自定义",
                    "The speaker layout monitor must omit the overhead preset")
        report("PASS speaker layout monitor exposes five viewpoint choices without a top-down preset")

        let preview = SpeakerLayoutRoomSceneHost(frame: .init(x: 0, y: 0, width: 1000, height: 562))
        let previewWindow = NSWindow(contentRect: preview.frame, styleMask: [.titled], backing: .buffered, defer: false)
        previewWindow.isReleasedWhenClosed = false
        previewWindow.ignoresMouseEvents = true
        previewWindow.contentView = preview
        previewWindow.makeKeyAndOrderFront(nil)
        defer { previewWindow.close() }
        let reflected = SpeakerRoomLayout.preset(id: "5.1.4-enabled")
        preview.update(layout: reflected, highlightedSpeaker: nil)
        preview.updateAppearance(dark: false)
        try await Task.sleep(for: .milliseconds(200))
        try require(!preview.pointOfView!.camera!.usesOrthographicProjection)
        try require(!preview.scene!.rootNode.childNode(withName: "room.ceiling", recursively: true)!.isHidden)
        let frontStand = preview.scene!.rootNode.childNode(withName: "L", recursively: true)!
            .childNode(withName: "speaker.standBase", recursively: true)!
        try require(abs(((frontStand.geometry as? SCNBox)?.width ?? 0) - 0.1224) < 0.0001,
                    "Front speaker stands must use a compact base")
        let frontStandShadow = preview.scene!.rootNode.childNode(withName: "L", recursively: true)!
            .childNode(withName: "room.contactShadow", recursively: true)!
        try require(abs(((frontStandShadow.geometry as? SCNPlane)?.width ?? 0) - 0.1574) < 0.0001,
                    "Front speaker stand shadows must stay close to the base")
        try require(preview.scene!.rootNode.childNode(withName: "speaker.heightOutline", recursively: true) == nil)
        let reflectedName = reflected.overheadSpeakers.first!.name
        let beam = preview.scene!.rootNode.childNode(withName: reflectedName, recursively: true)!
            .childNode(withName: "speakerBeam", recursively: false)!
        let beamMaterial = beam.geometry!.firstMaterial!
        try require(beamMaterial.shaderModifiers?[.surface]?.contains("smoothstep") == true,
                    "Height beam edge and end fades must use a continuous shader")
        try require(beamMaterial.shaderModifiers?[.surface]?.contains("_surface.diffuse.a") == true,
                    "Height beam transparency must not rely on a quantized bitmap gradient")
        preview.updateAppearance(dark: true)
        try await Task.sleep(for: .milliseconds(200))
        preview.updateAppearance(dark: false)
        try require((preview.scene!.rootNode.childNode(withName: "room.floor", recursively: true)!.geometry!.firstMaterial!.diffuse.contents as? NSColor)!.whiteComponent > 0.9)
        report("PASS Room retains perspective, compact stand bases, filtered light beams and reversible light/dark appearance")
    }

    static func main() {
        NSApplication.shared.setActivationPolicy(.regular)
        Task { @MainActor in
            do {
                try await run()
                try "PASS".write(toFile: CommandLine.arguments[1], atomically: true, encoding: .utf8)
                NSApp.terminate(nil)
            } catch {
                report("FAIL speaker layout controls: \(error)")
                exit(1)
            }
        }
        NSApplication.shared.run()
    }
}
