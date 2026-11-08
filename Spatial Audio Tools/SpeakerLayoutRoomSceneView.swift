import AppKit
import SceneKit
import SwiftUI

/// SceneKit stays behind a small bridge. SwiftUI owns selection and hover state.
struct SpeakerLayoutRoomSceneView: NSViewRepresentable {
    @Environment(\.colorScheme) private var colorScheme
    let layout: SpeakerRoomLayout.Preset
    let highlightedSpeaker: String?
    var onSpeakerHover: ((String?) -> Void)? = nil
    var interactionEnabled = true

    func makeNSView(context: Context) -> SpeakerLayoutRoomSceneHost {
        let view = SpeakerLayoutRoomSceneHost(frame: .zero)
        view.onSpeakerHover = onSpeakerHover
        view.interactionEnabled = interactionEnabled
        view.update(layout: layout, highlightedSpeaker: highlightedSpeaker)
        view.updateAppearance(dark: colorScheme == .dark)
        return view
    }

    func updateNSView(_ view: SpeakerLayoutRoomSceneHost, context: Context) {
        view.onSpeakerHover = onSpeakerHover
        view.interactionEnabled = interactionEnabled
        view.update(layout: layout, highlightedSpeaker: highlightedSpeaker)
        view.updateAppearance(dark: colorScheme == .dark)
    }
}

final class SpeakerLayoutRoomSceneHost: SCNView {
    var interactionEnabled = true {
        didSet {
            guard interactionEnabled != oldValue else { return }
            if !interactionEnabled {
                hoveredSpeaker = nil
                sofaHovered = false
                updateSofaHighlight()
            }
        }
    }
    var onSpeakerHover: ((String?) -> Void)?
    private var speakerTrackingArea: NSTrackingArea?
    private var hoveredSpeaker: String?
    private var sofaSelected = false
    private var sofaHovered = false
    private lazy var sofaHint: NSVisualEffectView = {
        let hint = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: 132, height: 32))
        hint.material = .popover
        hint.blendingMode = .withinWindow
        hint.state = .active
        hint.wantsLayer = true
        hint.layer?.cornerRadius = 10
        hint.layer?.masksToBounds = true
        hint.setAccessibilityIdentifier("roomSofaHint")
        let text = NSTextField(labelWithString: "这是沙发哦！")
        text.font = .systemFont(ofSize: 12, weight: .medium)
        text.alignment = .center
        text.frame = NSRect(x: 8, y: 8, width: 116, height: 16)
        hint.addSubview(text)
        hint.isHidden = true
        addSubview(hint)
        return hint
    }()

    func isSofa(at point: NSPoint) -> Bool {
        for hit in hitTest(point, options: [.searchMode: SCNHitTestSearchMode.all.rawValue]) {
            if hit.node.name == "room.contactShadow" || hit.node.name == "speakerBeam" { continue }
            return hit.node.name?.hasPrefix("room.sofa") == true
        }
        return false
    }

    private func updateSofaHighlight() {
        let active = sofaHovered || sofaSelected
        for node in roomRoot.childNodes where node.name?.hasPrefix("room.sofa") == true {
            node.geometry?.firstMaterial?.emission.contents = active
                ? NSColor(calibratedRed: 0.45, green: 0.26, blue: 0.08, alpha: 1) : NSColor.black
        }
        sofaHint.isHidden = !active || !interactionEnabled
        positionSofaHint()
        needsDisplay = true
    }

    private func positionSofaHint() {
        let point = projectPoint(SCNVector3(0, 1.05, 4.98))
        sofaHint.setFrameOrigin(NSPoint(x: min(max(8, point.x - 66), max(8, bounds.width - 140)),
                                       y: min(max(8, point.y + 8), max(8, bounds.height - 40))))
    }

    override func layout() {
        super.layout()
        if sofaHovered || sofaSelected { positionSofaHint() }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard speakerTrackingArea == nil else { return }
        let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(area)
        speakerTrackingArea = area
    }

    func speakerName(at point: NSPoint) -> String? {
        for hit in hitTest(point, options: [.searchMode: SCNHitTestSearchMode.all.rawValue]) {
            if hit.node.name == "speakerBeam" || hit.node.name == "room.contactShadow" { continue }
            var node: SCNNode? = hit.node
            while let current = node {
                if let name = current.name, speakerNodes[name] === current { return name }
                node = current.parent
            }
        }
        return nil
    }

    override func mouseMoved(with event: NSEvent) {
        guard interactionEnabled else { return }
        let point = convert(event.locationInWindow, from: nil)
        let overSofa = isSofa(at: point)
        if sofaHovered != overSofa {
            sofaHovered = overSofa
            updateSofaHighlight()
        }
        let name = overSofa ? nil : speakerName(at: point)
        hoveredSpeaker = name
        onSpeakerHover?(name)
    }

    override func mouseExited(with event: NSEvent) {
        guard interactionEnabled else { return }
        sofaHovered = false
        updateSofaHighlight()
        hoveredSpeaker = nil
        onSpeakerHover?(nil)
    }

    override func mouseDown(with event: NSEvent) {
        guard interactionEnabled else { return }
        sofaSelected = isSofa(at: convert(event.locationInWindow, from: nil)) && !sofaSelected
        updateSofaHighlight()
    }
    private let roomRoot = SCNNode()
    private let speakerRoot = SCNNode()
    private var speakerNodes: [String: SCNNode] = [:]
    private var displayedLayoutID: String?
    private var displayedHighlight: String?
    private var darkAppearance = false
    private var presentationInitialized = false
    private var originalSurfaces: [(SCNNode, SCNMaterial, Any?)] = []
    // Scene units compose the supplied room illustration, not measured metres.
    // The acoustic layout and the illustration are independent models.
    private let roomWidth = 10.0
    private let roomDepth = 14.0
    private let roomHeight = 3.4

    override init(frame: NSRect) {
        super.init(frame: frame, options: nil)
        let scene = SCNScene()
        scene.background.contents = Self.referenceGray(225)
        self.scene = scene
        antialiasingMode = .multisampling4X
        preferredFramesPerSecond = 60
        rendersContinuously = false
        allowsCameraControl = false
        cameraControlConfiguration.allowsTranslation = false
        cameraControlConfiguration.autoSwitchToFreeCamera = false

        scene.rootNode.addChildNode(roomRoot)
        scene.rootNode.addChildNode(speakerRoot)
        buildRoom(in: scene)
        installCamera(in: scene)
        installLights(in: scene)
        roomRoot.enumerateChildNodes { node, _ in
            for material in node.geometry?.materials ?? [] {
                self.originalSurfaces.append((node, material, material.diffuse.contents))
            }
        }
        setAccessibilityLabel("固定视角的 3D 扬声器布局房间")
    }

    required init?(coder: NSCoder) { fatalError("Use init(frame:)") }

    func update(layout: SpeakerRoomLayout.Preset, highlightedSpeaker: String?) {
        if displayedLayoutID != layout.id {
            speakerRoot.childNodes.forEach { $0.removeFromParentNode() }
            speakerNodes.removeAll(keepingCapacity: true)
            for speaker in layout.speakers {
                let node = speaker.group == .lfe ? makeSubwoofer(speaker) : makeSpeaker(speaker)
                speakerRoot.addChildNode(node)
                speakerNodes[speaker.name] = node
            }
            if let label = roomRoot.childNode(withName: "room.displayConfiguration", recursively: false),
               let text = label.geometry as? SCNText {
                text.string = layout.configuration
                let box = text.boundingBox
                label.pivot = SCNMatrix4MakeTranslation((box.min.x + box.max.x) / 2,
                                                       (box.min.y + box.max.y) / 2, 0)
            }
            displayedLayoutID = layout.id
            displayedHighlight = nil
        }
        guard displayedHighlight != highlightedSpeaker else { return }
        displayedHighlight = highlightedSpeaker
        for (name, node) in speakerNodes {
            guard let cabinet = node.childNode(withName: "speaker.cabinet", recursively: true) else { continue }
            let selected = name == highlightedSpeaker
            cabinet.scale = selected ? SCNVector3(1.035, 1.035, 1.035) : SCNVector3(1, 1, 1)
            for material in cabinet.geometry?.materials ?? [] {
                material.emission.contents = selected
                    ? NSColor(calibratedRed: 1.0, green: 0.72, blue: 0.05, alpha: 1)
                    : NSColor.black
            }
        }
        needsDisplay = true
    }

    private func buildRoom(in scene: SCNScene) {
        let floor = makeBox(width: roomWidth, height: 0.16, length: 28,
                            color: NSColor(calibratedWhite: 0.985, alpha: 1),
                            roughness: 0.96, position: SCNVector3(0, -0.08, 7))
        floor.name = "room.floor"
        roomRoot.addChildNode(floor)

        let wall = NSColor(calibratedWhite: 0.995, alpha: 1)
        let back = makeBox(width: roomWidth, height: roomHeight, length: 0.16,
                           color: wall, roughness: 0.96,
                           position: SCNVector3(0, roomHeight / 2, -roomDepth / 2))
        back.name = "room.backWall"
        back.geometry?.firstMaterial?.lightingModel = .constant
        roomRoot.addChildNode(back)
        let rear = makeBox(width: roomWidth, height: roomHeight, length: 0.16,
                           color: wall, roughness: 0.96,
                           position: SCNVector3(0, roomHeight / 2, 21))
        rear.name = "room.rearWall"
        roomRoot.addChildNode(rear)
        for x in [-roomWidth / 2, roomWidth / 2] {
            let side = makeBox(width: 0.16, height: roomHeight, length: 28,
                               color: NSColor.white,
                               roughness: 0.97, position: SCNVector3(x, roomHeight / 2, 7))
            side.name = "room.sideWall"
            side.geometry?.firstMaterial?.lightingModel = .constant
            roomRoot.addChildNode(side)
        }
        // The fixed reference camera remains inside the closed room envelope.
        // Draw the inward ceiling face so no exterior shell enters the frame.
        let ceilingGeometry = SCNPlane(width: roomWidth, height: 28)
        ceilingGeometry.materials = [material(Self.referenceGray(225), roughness: 1)]
        ceilingGeometry.firstMaterial?.lightingModel = .constant
        let ceiling = SCNNode(geometry: ceilingGeometry)
        ceiling.eulerAngles.x = .pi / 2
        ceiling.position = SCNVector3(0, roomHeight, 7)
        ceiling.name = "room.ceiling"
        roomRoot.addChildNode(ceiling)

        let rug = SCNPlane(width: 5.4, height: 16)
        let rugMaterial = material(Self.referenceGray(246), roughness: 1)
        rugMaterial.lightingModel = .constant
        rug.materials = [rugMaterial]
        let rugNode = SCNNode(geometry: rug)
        rugNode.name = "room.rug"
        rugNode.eulerAngles.x = -.pi / 2
        rugNode.position = SCNVector3(0, 0.012, 5.6)
        roomRoot.addChildNode(rugNode)
        for x in [-4.88, 4.88] {
            addSoftShadow(to: roomRoot, width: 0.30, height: 28,
                          position: SCNVector3(x, 0.02, 7), opacity: 0.06, floor: true)
        }
        addCornerShadows()
        buildDisplayWall()
        buildSofa()
    }

    private func addCornerShadows() {
        // One-sided gradients fade away from each joint, with no dark outer edge.
        func strip(width: Double, height: Double, position: SCNVector3,
                   rotation: SCNVector3 = SCNVector3Zero, vertical: Bool = false) {
            let size = 128
            let image = NSImage(size: NSSize(width: size, height: size))
            image.lockFocus()
            let gradient = NSGradient(starting: NSColor.black.withAlphaComponent(0.16),
                                      ending: NSColor.black.withAlphaComponent(0))!
            gradient.draw(in: NSRect(x: 0, y: 0, width: size, height: size), angle: vertical ? 90 : 0)
            image.unlockFocus()
            let material = SCNMaterial()
            material.lightingModel = .constant
            material.diffuse.contents = image
            material.isDoubleSided = true
            material.writesToDepthBuffer = false
            let geometry = SCNPlane(width: width, height: height)
            geometry.materials = [material]
            let node = SCNNode(geometry: geometry)
            node.name = "room.cornerShadow"
            node.position = position
            node.eulerAngles = rotation
            node.renderingOrder = 2
            roomRoot.addChildNode(node)
        }
        for side in [-1.0, 1.0] {
            strip(width: 0.55, height: roomHeight,
                  position: SCNVector3(side * 4.62, roomHeight / 2, -6.905),
                  rotation: SCNVector3(0, side > 0 ? Double.pi : 0, 0))
            strip(width: 0.55, height: 28,
                  position: SCNVector3(side * 4.62, 0.018, 7),
                  rotation: SCNVector3(-Double.pi / 2, 0, side > 0 ? Double.pi : 0))
        }
        strip(width: roomWidth, height: 0.55, position: SCNVector3(0, 0.019, -6.62),
              rotation: SCNVector3(-Double.pi / 2, 0, 0), vertical: true)
    }

    private func buildDisplayWall() {
        let frame = makeBox(width: 3.70, height: 2.11, length: 0.16,
                            color: NSColor(calibratedWhite: 0.035, alpha: 1), roughness: 0.36,
                            position: SCNVector3(0, 1.99, -6.28), chamfer: 0.035)
        frame.name = "room.displayFrame"
        roomRoot.addChildNode(frame)
        let screen = makeBox(width: 3.57, height: 1.98, length: 0.035,
                             color: NSColor(calibratedWhite: 0.67, alpha: 1), roughness: 0.62,
                             position: SCNVector3(0, 1.99, -6.16))
        screen.name = "room.display"
        screen.geometry?.firstMaterial?.lightingModel = .constant
        screen.geometry?.firstMaterial?.diffuse.contents = Self.referenceGray(194)
        roomRoot.addChildNode(screen)

        let text = SCNText(string: "", extrusionDepth: 0.001)
        text.font = NSFont.monospacedDigitSystemFont(ofSize: 0.46, weight: .medium)
        text.flatness = 0.08
        text.firstMaterial = material(.white, roughness: 1)
        text.firstMaterial?.lightingModel = .constant
        let label = SCNNode(geometry: text)
        label.name = "room.displayConfiguration"
        label.position = SCNVector3(0, 1.99, -6.12)
        roomRoot.addChildNode(label)

        let cabinet = makeBox(width: 2.05, height: 0.75, length: 0.60,
                              color: NSColor(calibratedRed: 0.98, green: 0.98, blue: 0.99, alpha: 1),
                              roughness: 0.8, position: SCNVector3(0, 0.385, -2.7), chamfer: 0.055)
        cabinet.name = "room.console"
        cabinet.geometry?.firstMaterial?.lightingModel = .constant
        cabinet.geometry?.firstMaterial?.diffuse.contents = Self.recessedPanelTexture
        roomRoot.addChildNode(cabinet)
        addSoftShadow(to: roomRoot, width: 2.4, height: 0.98,
                      position: SCNVector3(0, 0.022, -2.7), opacity: 0.18, floor: true)
    }

    private func buildSofa() {
        let upholstery = NSColor(calibratedWhite: 0.27, alpha: 1)
        let seat = makeBox(width: 2.48, height: 0.26, length: 1.22,
                           color: upholstery, roughness: 1,
                           position: SCNVector3(0, 0.22, 4.98), chamfer: 0.035)
        seat.name = "room.sofaSeat"
        applyUpholstery(to: seat, color: upholstery)
        roomRoot.addChildNode(seat)
        let back = makeBox(width: 2.48, height: 0.66, length: 0.23,
                           color: upholstery, roughness: 1,
                           position: SCNVector3(0, 0.35, 5.53), chamfer: 0.025)
        back.name = "room.sofaBack"
        applyUpholstery(to: back, color: upholstery)
        roomRoot.addChildNode(back)
        for x in [-1.13, 1.13] {
            let arm = makeBox(width: 0.25, height: 0.68, length: 1.28,
                              color: NSColor(calibratedWhite: 0.33, alpha: 1), roughness: 1,
                              position: SCNVector3(x, 0.35, 4.98), chamfer: 0.035)
            arm.name = "room.sofaArm"
            applyUpholstery(to: arm, color: NSColor(calibratedWhite: 0.33, alpha: 1))
            roomRoot.addChildNode(arm)
            let seam = makeBox(width: 0.007, height: 0.62, length: 0.006,
                               color: NSColor(calibratedWhite: 0.38, alpha: 1), roughness: 1,
                               position: SCNVector3(x * 0.94, 0.39, 5.651))
            seam.name = "room.sofaSeam"
            roomRoot.addChildNode(seam)
        }
        addSoftShadow(to: roomRoot, width: 2.95, height: 1.8,
                      position: SCNVector3(0, 0.025, 5.05), opacity: 0.20, floor: true)
    }

    private func installCamera(in scene: SCNScene) {
        let cameraNode = SCNNode()
        let camera = SCNCamera()
        camera.fieldOfView = 30
        camera.zNear = 0.1
        camera.zFar = 100
        camera.wantsHDR = false
        camera.screenSpaceAmbientOcclusionIntensity = 0
        camera.screenSpaceAmbientOcclusionRadius = 0.18
        camera.projectionDirection = .vertical
        cameraNode.camera = camera
        // Fixed reference composition; no input may translate or zoom this camera.
        cameraNode.position = SCNVector3(0, 2.4, 14)
        cameraNode.look(at: SCNVector3(0, 0.8, -1))
        cameraNode.name = "room.camera"
        scene.rootNode.addChildNode(cameraNode)
        pointOfView = cameraNode
    }

    func updateAppearance(dark: Bool) {
        guard darkAppearance != dark || !presentationInitialized else { return }
        darkAppearance = dark
        scene?.background.contents = Self.referenceGray(dark ? 26 : 225)
        for (node, material, original) in originalSurfaces {
            guard dark else { material.diffuse.contents = original; continue }
            let shade: Double?
            switch node.name {
            case "room.floor": shade = 34
            case "room.rug": shade = 45
            case "room.ceiling": shade = 29
            case "room.backWall", "room.sideWall", "room.rearWall": shade = 48
            case "room.console": shade = 64
            case "room.display": shade = 24
            case "room.sofaSeat", "room.sofaBack", "room.sofaArm": shade = 60
            case "room.sofaSeam": shade = 83
            default: shade = nil
            }
            if let shade { material.diffuse.contents = Self.referenceGray(shade) }
        }
        presentationInitialized = true
        needsDisplay = true
    }

    private func installLights(in scene: SCNScene) {
        let ambient = SCNNode()
        ambient.light = SCNLight()
        ambient.light?.type = .ambient
        ambient.light?.intensity = 850
        ambient.light?.color = NSColor(calibratedWhite: 1, alpha: 1)
        scene.rootNode.addChildNode(ambient)

        let key = SCNNode()
        key.light = SCNLight()
        key.light?.type = .directional
        key.light?.intensity = 850
        key.light?.castsShadow = true
        key.light?.shadowRadius = 11
        key.light?.shadowColor = NSColor(calibratedWhite: 0.15, alpha: 0.28)
        key.light?.shadowMapSize = CGSize(width: 1024, height: 1024)
        key.light?.color = NSColor.white
        key.eulerAngles = SCNVector3(-0.82, -0.38, 0)
        scene.rootNode.addChildNode(key)
    }

    private func makeSpeaker(_ speaker: SpeakerRoomLayout.Speaker) -> SCNNode {
        let root = SCNNode()
        root.name = speaker.name
        // This is a reference illustration, fitted to the supplied fixed camera.
        // The acoustic layout model remains independent of this stage composition.
        let position = referencePosition(speaker)
        let x = position.x
        let z = position.z
        let isOverhead = speaker.group.isOverhead

        if isOverhead {
            root.position = position
            let body = makeBox(width: 0.36, height: 0.10, length: 0.29,
                               color: NSColor(calibratedWhite: 0.10, alpha: 1), roughness: 0.9,
                               position: SCNVector3(0, 0, 0), chamfer: 0.005)
            body.name = "speaker.cabinet"
            root.addChildNode(body)
            let driver = SCNCylinder(radius: 0.085, height: 0.015)
            driver.materials = [material(NSColor(calibratedWhite: 0.20, alpha: 1), roughness: 1)]
            let driverNode = SCNNode(geometry: driver)
            driverNode.position.y = -0.07
            root.addChildNode(driverNode)
            addCeilingBeam(to: root)
            if speaker.mounting.isUpfiring {
                if let beam = root.childNode(withName: "speakerBeam", recursively: false) {
                    beam.position.y = 0.60
                    beam.eulerAngles.z = .pi
                }
                driverNode.position.y = 0.07
            }
            return root
        }

        if speaker.mounting == .inWall {
            root.position = SCNVector3(x, 1.1, z)
            let panel = makeBox(width: speaker.group == .center ? 0.48 : 0.28,
                                height: speaker.group == .center ? 0.21 : 0.42, length: 0.06,
                                color: Self.referenceGray(70), roughness: 1,
                                position: SCNVector3(0, 0, 0), chamfer: 0.006)
            panel.name = "speaker.cabinet"
            root.addChildNode(panel)
            return root
        }
        root.position = SCNVector3(x, 0, z)
        root.eulerAngles.y = speaker.group == .center ? 0 : CGFloat(atan2(-Double(x), 5.1 - Double(z)))

        let width: Double
        let height: Double
        let depth: Double
        let bodyY: Double
        switch speaker.group {
        case .front:
            width = 0.28; height = 0.86; depth = 0.24; bodyY = 0.90
            addSpeakerStand(to: root, height: 0.47, width: 0.17)
        case .center:
            width = 0.48; height = 0.21; depth = 0.26; bodyY = 0.105
            root.position.y = 0.76
        case .surround, .rear, .sideRear:
            width = 0.25; height = 0.30; depth = 0.22; bodyY = 1.02
            addSpeakerStand(to: root, height: 0.88, width: 0.26)
        case .wide:
            width = 0.28; height = 0.86; depth = 0.24; bodyY = 0.90
            addSpeakerStand(to: root, height: 0.47, width: 0.17)
        case .topFront, .topMiddle, .topRear, .frontHeight, .rearHeight, .lfe:
            width = 0.62; height = 1.20; depth = 0.48; bodyY = height / 2
        }

        let body = makeBox(width: width, height: height, length: depth,
                           color: NSColor(calibratedRed: 0.045, green: 0.05, blue: 0.058, alpha: 1),
                           roughness: 0.92, position: SCNVector3(0, bodyY, 0), chamfer: 0.008)
        body.name = "speaker.cabinet"
        root.addChildNode(body)
        if speaker.group == .front {
            for offset in [-0.32, -0.08, 0.16, 0.37] {
                addDriver(to: root, radius: offset == 0.37 ? 0.045 : 0.070,
                          y: bodyY + offset, z: depth / 2 + 0.008, depth: depth)
            }
        } else if speaker.group == .center {
            for offset in [-0.16, 0, 0.16] {
                let driver = SCNNode()
                driver.position.x = CGFloat(offset)
                root.addChildNode(driver)
                addDriver(to: driver, radius: offset == 0 ? 0.065 : 0.04,
                          y: bodyY, z: depth / 2 + 0.008, depth: depth)
            }
        } else {
            addDriver(to: root, radius: 0.075, y: bodyY, z: depth / 2 + 0.008, depth: depth)
        }
        return root
    }

    private func makeSubwoofer(_ speaker: SpeakerRoomLayout.Speaker) -> SCNNode {
        let root = SCNNode()
        root.name = speaker.name
        root.position = SCNVector3(-1.35, 0, -2.45)
        let body = makeBox(width: 0.58, height: 0.65, length: 0.58,
                           color: NSColor(calibratedRed: 0.035, green: 0.04, blue: 0.045, alpha: 1),
                           roughness: 0.52, position: SCNVector3(0, 0.325, 0), chamfer: 0.01)
        body.name = "speaker.cabinet"
        root.addChildNode(body)
        addDriver(to: root, radius: 0.20, y: 0.325, z: 0.31, depth: 0.58, ringWhite: 0.10)
        return root
    }

    private func addSpeakerStand(to root: SCNNode, height: Double, width: Double) {
        let pole = SCNCylinder(radius: 0.014, height: height)
        pole.materials = [material(NSColor(calibratedWhite: 0.34, alpha: 1), roughness: 0.72)]
        let poleNode = SCNNode(geometry: pole)
        poleNode.position = SCNVector3(0, height / 2, 0)
        root.addChildNode(poleNode)
        let baseWidth = width * 0.72
        let baseLength = width * 0.48
        let base = makeBox(width: baseWidth, height: 0.018, length: baseLength,
                           color: NSColor(calibratedWhite: 0.36, alpha: 1), roughness: 0.68,
                           position: SCNVector3(0, 0.009, 0), chamfer: 0.003)
        base.name = "speaker.standBase"
        root.addChildNode(base)
        addSoftShadow(to: root, width: baseWidth + 0.035, height: baseLength + 0.035,
                      position: SCNVector3(0, 0.021, 0), opacity: 0.075, floor: true)
    }

    private func addDriver(to parent: SCNNode, radius: Double, y: Double, z: Double, depth: Double,
                           ringWhite: Double = 0.20) {
        let outer = SCNCylinder(radius: radius, height: 0.035)
        outer.radialSegmentCount = 28
        outer.materials = [material(NSColor(calibratedWhite: ringWhite, alpha: 1), roughness: 0.8)]
        let outerNode = SCNNode(geometry: outer)
        outerNode.eulerAngles.x = .pi / 2
        outerNode.position = SCNVector3(0, Float(y), Float(z))
        parent.addChildNode(outerNode)

        let cone = SCNCylinder(radius: radius * 0.66, height: 0.04)
        cone.radialSegmentCount = 24
        cone.materials = [material(NSColor(calibratedRed: 0.075, green: 0.082, blue: 0.09, alpha: 1), roughness: 0.7)]
        let coneNode = SCNNode(geometry: cone)
        coneNode.eulerAngles.x = .pi / 2
        coneNode.position = SCNVector3(0, Float(y), Float(z + min(0.012, depth * 0.03)))
        parent.addChildNode(coneNode)
    }

    private func referencePosition(_ speaker: SpeakerRoomLayout.Speaker) -> SCNVector3 {
        let side: Double = speaker.position.x < 0 ? -1 : 1
        if speaker.mounting == .inWallUpfiring {
            return speaker.position.y > 0.3 ? SCNVector3(side * 2.1, 1.40, -3.0)
                : SCNVector3(side * 1.7, 1.40, 7.0)
        }
        if speaker.mounting.isUpfiring {
            if speaker.position.y > 0.3 { return SCNVector3(side * 1.92, 1.40, -2.6) }
            if speaker.position.y < -0.4 { return SCNVector3(side * 1.20, 1.23, 6.9) }
            return SCNVector3(side * 1.70, 1.23, 6.35)
        }
        if speaker.mounting == .inWall {
            switch speaker.group {
            case .front: return SCNVector3(side * 2.1, 0, -3.0)
            case .center: return SCNVector3(0, 0, -3.0)
            case .surround: return SCNVector3(side * 2.5, 0, 6.35)
            case .rear: return SCNVector3(side * 1.7, 0, 7.0)
            default: break
            }
        }
        switch speaker.group {
        case .front: return SCNVector3(side * 1.92, 0, -2.6)
        case .center: return SCNVector3(0, 0, -2.7)
        case .surround: return SCNVector3(side * 1.70, 0, 6.35)
        case .rear: return SCNVector3(side * 1.20, 0, 6.9)
        case .wide: return SCNVector3(side * 2.7, 0, 1.1)
        case .sideRear: return SCNVector3(side * 2.2, 0, 6.9)
        case .topMiddle: return SCNVector3(side * 1.92, roomHeight - 0.08, 5.1)
        case .topFront: return SCNVector3(side * 1.92, roomHeight - 0.08, -0.8)
        case .topRear: return SCNVector3(side * 1.20, roomHeight - 0.08, 6.8)
        case .frontHeight: return SCNVector3(side * 2.15, roomHeight - 0.22, -4.7)
        case .rearHeight: return SCNVector3(side * 1.90, roomHeight - 0.22, 7.6)
        case .lfe: return SCNVector3(-1.35, 0, -2.45)
        }
    }

    private func addCeilingBeam(to speaker: SCNNode) {
        // A camera-facing light-volume slice avoids hard translucent cone edges.
        // Alpha falls to zero before reaching the furniture or floor.
        let path = NSBezierPath()
        path.move(to: NSPoint(x: -0.16, y: 0.54))
        path.line(to: NSPoint(x: 0.16, y: 0.54))
        path.line(to: NSPoint(x: 0.78, y: -0.54))
        path.line(to: NSPoint(x: -0.78, y: -0.54))
        path.close()
        let plane = SCNShape(path: path, extrusionDepth: 0.002)
        let glow = SCNMaterial()
        glow.lightingModel = .constant
        glow.diffuse.contents = NSColor(calibratedRed: 0.18, green: 0.72, blue: 0.90, alpha: 0.30)
        glow.shaderModifiers = [.surface: Self.beamSurfaceShader]
        glow.isDoubleSided = true
        glow.blendMode = .alpha
        glow.transparency = 0.42
        glow.transparencyMode = .aOne
        glow.writesToDepthBuffer = false
        plane.materials = [glow]
        let node = SCNNode(geometry: plane)
        node.name = "speakerBeam"
        node.position = SCNVector3(0, -0.60, 0.02)
        node.castsShadow = false
        node.renderingOrder = 100
        speaker.addChildNode(node)
    }

    /// Compute beam opacity per fragment. An 8-bit bitmap gradient produces
    /// visible horizontal steps when its alpha ramp is enlarged on screen.
    private static let beamSurfaceShader = """
    #pragma body
    float u = abs(_surface.diffuseTexcoord.x * 2.0 - 1.0);
    float v = clamp(_surface.diffuseTexcoord.y, 0.0, 1.0);
    float radius = mix(0.10, 0.96, v);
    float edge = 1.0 - smoothstep(radius - 0.12, radius, u);
    float startFade = smoothstep(0.0, 0.08, v);
    float endFade = 1.0 - smoothstep(0.80, 1.0, v);
    float lengthFade = pow(max(0.0, 1.0 - v), 1.15);
    _surface.diffuse.a *= edge * startFade * endFade * lengthFade * 0.58;
    """

    private static func referenceGray(_ value: Double) -> NSColor {
        NSColor(srgbRed: value / 255, green: value / 255, blue: value / 255, alpha: 1)
    }

    private static let recessedPanelTexture: NSImage = {
        let size = 256
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: size * 4, bitsPerPixel: 32)!
        let pixels = bitmap.bitmapData!
        for y in 0..<size {
            for x in 0..<size {
                let u = Double(x) / Double(size - 1)
                let v = Double(y) / Double(size - 1)
                let shade = 0.07 * exp(-u / 0.055) + 0.035 * exp(-(1 - u) / 0.055)
                    + 0.025 * exp(-v / 0.05) + 0.05 * exp(-(1 - v) / 0.06)
                let value = UInt8(255 * (1 - shade))
                let offset = y * bitmap.bytesPerRow + x * 4
                pixels[offset] = value; pixels[offset + 1] = value; pixels[offset + 2] = value
                pixels[offset + 3] = 255
            }
        }
        let image = NSImage(size: NSSize(width: size, height: size))
        image.addRepresentation(bitmap)
        return image
    }()

    /// Soft contact shadows keep the white architectural surfaces readable
    /// without ambient-occlusion artifacts around translucent speaker beams.
    private func addSoftShadow(to parent: SCNNode, width: Double, height: Double,
                               position: SCNVector3, opacity: Double, floor: Bool = false) {
        let plane = SCNPlane(width: width, height: height)
        let shadow = SCNMaterial()
        shadow.lightingModel = .constant
        shadow.diffuse.contents = floor ? Self.floorShadowTexture : Self.contactShadowTexture
        shadow.transparency = CGFloat(opacity)
        shadow.blendMode = .alpha
        shadow.transparencyMode = .aOne
        shadow.writesToDepthBuffer = false
        plane.materials = [shadow]
        let node = SCNNode(geometry: plane)
        node.name = "room.contactShadow"
        node.position = position
        node.castsShadow = false
        if floor { node.eulerAngles.x = -.pi / 2 }
        parent.addChildNode(node)
    }

    private static let contactShadowTexture: NSImage = {
        let size = 128
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: size * 4, bitsPerPixel: 32)!
        let pixels = bitmap.bitmapData!
        for y in 0..<size {
            for x in 0..<size {
                let dx = max(0, abs(Double(x) / Double(size - 1) * 2 - 1) - 0.80)
                let dy = max(0, abs(Double(y) / Double(size - 1) * 2 - 1) - 0.80)
                let alpha = exp(-(dx * dx + dy * dy) / 0.009)
                let offset = y * bitmap.bytesPerRow + x * 4
                pixels[offset] = 0; pixels[offset + 1] = 0; pixels[offset + 2] = 0
                pixels[offset + 3] = UInt8(alpha * 255)
            }
        }
        let image = NSImage(size: NSSize(width: size, height: size))
        image.addRepresentation(bitmap)
        return image
    }()

    private static let floorShadowTexture: NSImage = {
        let size = 128
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: size * 4, bitsPerPixel: 32)!
        let pixels = bitmap.bitmapData!
        for y in 0..<size {
            for x in 0..<size {
                let dx = abs(Double(x) / Double(size - 1) * 2 - 1)
                let dy = abs(Double(y) / Double(size - 1) * 2 - 1)
                let alpha = exp(-4 * (pow(dx, 4) + pow(dy, 4)))
                let offset = y * bitmap.bytesPerRow + x * 4
                pixels[offset] = 0; pixels[offset + 1] = 0; pixels[offset + 2] = 0
                pixels[offset + 3] = UInt8(alpha * 255)
            }
        }
        let image = NSImage(size: NSSize(width: size, height: size))
        image.addRepresentation(bitmap)
        return image
    }()

    private func applyUpholstery(to node: SCNNode, color: NSColor) {
        let size = 128
        let rgb = color.usingColorSpace(.sRGB)!
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: size * 4, bitsPerPixel: 32)!
        let pixels = bitmap.bitmapData!
        for y in 0..<size {
            for x in 0..<size {
                let seed = (x &* 374761393) ^ (y &* 668265263)
                let grain = Double((seed ^ (seed >> 13)) & 15) / 15 - 0.5
                let weave = (x % 3 == 0 ? 0.7 : -0.35) + (y % 3 == 0 ? 0.7 : -0.35)
                let value = UInt8(max(0, min(255, rgb.redComponent * 255 + grain * 3 + weave)))
                let offset = y * bitmap.bytesPerRow + x * 4
                pixels[offset] = value; pixels[offset + 1] = value; pixels[offset + 2] = value
                pixels[offset + 3] = 255
            }
        }
        let image = NSImage(size: NSSize(width: size, height: size))
        image.addRepresentation(bitmap)
        node.geometry?.firstMaterial?.diffuse.contents = image
        node.geometry?.firstMaterial?.diffuse.wrapS = .repeat
        node.geometry?.firstMaterial?.diffuse.wrapT = .repeat
        node.geometry?.firstMaterial?.diffuse.contentsTransform = SCNMatrix4MakeScale(4, 2, 1)
    }

    private func makeBox(width: Double, height: Double, length: Double, color: NSColor,
                         roughness: CGFloat, position: SCNVector3, chamfer: CGFloat = 0) -> SCNNode {
        let geometry = SCNBox(width: width, height: height, length: length, chamferRadius: chamfer)
        geometry.materials = [material(color, roughness: roughness)]
        let node = SCNNode(geometry: geometry)
        node.position = position
        return node
    }

    private func material(_ color: NSColor, roughness: CGFloat) -> SCNMaterial {
        let material = SCNMaterial()
        material.lightingModel = .physicallyBased
        material.diffuse.contents = color
        material.roughness.contents = roughness
        material.metalness.contents = 0
        return material
    }
}
