import AppKit
import SceneKit
import SwiftUI
import simd

/// SwiftUI owns the orbit state; SceneKit owns projection, depth and rendering.
struct SpeakerRoomSceneView: NSViewRepresentable {
    @Environment(\.colorScheme) private var colorScheme
    let yaw: Double
    let pitch: Double
    let zoom: Double
    let speakers: SpeakerMonitorLayout
    var onRotate: (Double, Double) -> Void
    var onZoom: (Double) -> Void
    var onInteractionBegan: () -> Void

    func makeNSView(context: Context) -> SpeakerRoomSceneHost {
        let host = SpeakerRoomSceneHost(frame: .zero)
        host.canvas.updateSurfaceColor(for: colorScheme)
        return host
    }

    func updateNSView(_ host: SpeakerRoomSceneHost, context: Context) {
        let view = host.canvas
        view.updateSurfaceColor(for: colorScheme)
        view.yaw = yaw
        view.pitch = pitch
        view.zoom = zoom
        view.onRotate = onRotate
        view.onZoom = onZoom
        view.onInteractionBegan = onInteractionBegan
        view.updateSpeakers(speakers)
        view.updateCamera()
    }
}

/// Hold a complete frame while AppKit resizes the Metal drawable. SwiftUI's
/// offscreen clipping and intermediate drawable sizes must not reach the screen.
final class SpeakerRoomSceneHost: NSView {
    let canvas = SpeakerRoomSceneCanvas(frame: .zero)
    private let resizeImage = NSImageView(frame: .zero)
    private var resizePending = false
    private var resizeRevision = 0

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 16
        layer?.maskedCorners = [.layerMinXMaxYCorner, .layerMaxXMaxYCorner]
        layer?.masksToBounds = true
        addSubview(canvas)
        resizeImage.imageScaling = .scaleProportionallyUpOrDown
        resizeImage.imageAlignment = .alignCenter
        resizeImage.isHidden = true
        addSubview(resizeImage)
    }

    required init?(coder: NSCoder) { fatalError("Use init(frame:)") }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self)
        guard let window else { return }
        NotificationCenter.default.addObserver(self, selector: #selector(windowWillResize),
                                               name: NSWindow.willStartLiveResizeNotification, object: window)
        NotificationCenter.default.addObserver(self, selector: #selector(windowDidResize),
                                               name: NSWindow.didEndLiveResizeNotification, object: window)
    }

    @objc private func windowWillResize(_ notification: Notification) { beginResizePresentation() }
    @objc private func windowDidResize(_ notification: Notification) { scheduleResizeCompletion() }

    var isShowingResizeFrame: Bool { !resizeImage.isHidden && resizeImage.image != nil }

    override func setFrameSize(_ newSize: NSSize) {
        if newSize != frame.size { beginResizePresentation() }
        super.setFrameSize(newSize)
        layoutScene()
        scheduleResizeCompletion()
    }

    override func layout() {
        super.layout()
        layoutScene()
    }

    private func layoutScene() {
        canvas.frame = bounds
        resizeImage.frame = bounds
        layer?.backgroundColor = canvas.backgroundColor.cgColor
    }

    func beginResizePresentation() {
        guard !resizePending, canvas.bounds.width > 0, canvas.bounds.height > 0 else { return }
        canvas.updateCamera()
        resizeImage.image = canvas.snapshot()
        resizeImage.isHidden = false
        canvas.isHidden = true
        canvas.rendersContinuously = false
        resizePending = true
    }

    private func scheduleResizeCompletion() {
        resizeRevision += 1
        let revision = resizeRevision
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
            guard let self, self.resizeRevision == revision else { return }
            if self.window?.inLiveResize == true { return }
            self.finishResizePresentation()
        }
    }

    func finishResizePresentation() {
        guard resizePending else { return }
        canvas.updateCamera()
        SCNTransaction.flush()
        resizeImage.image = canvas.snapshot()
        canvas.isHidden = false
        canvas.needsDisplay = true
        canvas.displayIfNeeded()
        let revision = resizeRevision
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            guard let self, self.resizeRevision == revision, self.window?.inLiveResize != true else { return }
            self.resizeImage.isHidden = true
            self.resizeImage.image = nil
            self.resizePending = false
        }
    }
}

final class SpeakerRoomSceneCanvas: SCNView {
    static let surfaceColor = NSColor(calibratedRed: 0.09, green: 0.12, blue: 0.16, alpha: 1)
    private static let lightSurfaceColor = NSColor(calibratedRed: 0.94, green: 0.95, blue: 0.96, alpha: 1)
    private var displayedColorScheme = ColorScheme.dark
    private struct MaterialAppearance {
        let material: SCNMaterial
        let light: Any
        let dark: Any
    }
    private var materialAppearances: [MaterialAppearance] = []

    static func surfaceColor(for colorScheme: ColorScheme) -> NSColor {
        colorScheme == .light ? lightSurfaceColor : surfaceColor
    }

    func updateSurfaceColor(for colorScheme: ColorScheme) {
        let color = Self.surfaceColor(for: colorScheme)
        guard displayedColorScheme != colorScheme else { return }
        displayedColorScheme = colorScheme
        SCNTransaction.begin()
        SCNTransaction.disableActions = true
        scene?.background.contents = color
        backgroundColor = color
        layer?.backgroundColor = color.cgColor
        for appearance in materialAppearances {
            appearance.material.diffuse.contents = colorScheme == .light ? appearance.light : appearance.dark
        }
        SCNTransaction.commit()
        SCNTransaction.flush()
        needsDisplay = true
    }

    private func configureAppearance(_ material: SCNMaterial, light: Any, dark: Any) {
        materialAppearances.append(.init(material: material, light: light, dark: dark))
        material.diffuse.contents = dark
    }
    var yaw = SpeakerMonitorViewpoint.angleYaw
    var pitch = SpeakerMonitorViewpoint.anglePitch {
        didSet { pitch = SpeakerMonitorViewpoint.boundedPitch(pitch) }
    }
    var zoom = 1.0
    var onRotate: ((Double, Double) -> Void)?
    var onZoom: ((Double) -> Void)?
    var onInteractionBegan: (() -> Void)?
    private var dragPosition: NSPoint?
    private var pressedSpeaker: String?
    private var hoveredSpeaker: String?
    private var selectedSpeaker: String?
    private var trackingArea: NSTrackingArea?
    private let cameraNode = SCNNode()
    private let roomHeight = SpeakerRoomGeometry.height
    private var speakerNodes: [String: SCNNode] = [:]
    private var displayedSpeakers: SpeakerMonitorLayout?
    private var lastCameraInput: CameraInput?
    private var resizeCameraUpdateScheduled = false

    private struct CameraInput: Equatable {
        let size: CGSize
        let yaw: Double
        let pitch: Double
        let zoom: Double
    }

    override init(frame: NSRect, options: [String: Any]? = nil) {
        super.init(frame: frame, options: options)
        let scene = SCNScene()
        let background = Self.surfaceColor
        scene.background.contents = background
        backgroundColor = background
        layer?.backgroundColor = background.cgColor
        self.scene = scene
        cameraNode.camera = SCNCamera()
        cameraNode.camera?.usesOrthographicProjection = false
        cameraNode.camera?.fieldOfView = 35
        cameraNode.camera?.projectionDirection = .vertical
        cameraNode.camera?.zNear = 0.01
        cameraNode.camera?.zFar = 200
        scene.rootNode.addChildNode(cameraNode)
        pointOfView = cameraNode
        antialiasingMode = .multisampling4X
        preferredFramesPerSecond = 60
        rendersContinuously = false
        allowsCameraControl = false
        buildRoom(in: scene)
        buildForwardArrow(in: scene)
        buildSpeakers(in: scene)
        setAccessibilityLabel("3D 对象监视器，可拖动旋转和缩放")
    }

    required init?(coder: NSCoder) { fatalError("Use init(frame:options:)") }

    override var isOpaque: Bool { true }

    override var acceptsFirstResponder: Bool { true }

    override func mouseDown(with event: NSEvent) {
        onInteractionBegan?()
        window?.makeFirstResponder(self)
        let point = convert(event.locationInWindow, from: nil)
        dragPosition = point
        pressedSpeaker = speakerName(at: point)
    }

    override func mouseDragged(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if let previous = dragPosition {
            onRotate?(Double(point.x - previous.x), Double(previous.y - point.y))
        }
        dragPosition = point
    }

    override func mouseUp(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if let pressedSpeaker, pressedSpeaker == speakerName(at: point),
           let dragPosition, hypot(point.x - dragPosition.x, point.y - dragPosition.y) < 4 {
            selectedSpeaker = pressedSpeaker
            updateSpeakerHighlight()
        } else if speakerName(at: point) == nil {
            selectedSpeaker = nil
            updateSpeakerHighlight()
        }
        dragPosition = nil
        pressedSpeaker = nil
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: bounds,
                                  options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow, .inVisibleRect],
                                  owner: self)
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseMoved(with event: NSEvent) {
        let name = speakerName(at: convert(event.locationInWindow, from: nil))
        if name != hoveredSpeaker {
            hoveredSpeaker = name
            updateSpeakerHighlight()
        }
    }

    override func mouseExited(with event: NSEvent) {
        hoveredSpeaker = nil
        updateSpeakerHighlight()
    }

    override func magnify(with event: NSEvent) {
        onInteractionBegan?()
        onZoom?(max(0.1, 1 + Double(event.magnification)))
    }

    override func scrollWheel(with event: NSEvent) {
        onInteractionBegan?()
        onZoom?(exp(Double(event.scrollingDeltaY) * 0.015))
    }

    override func keyDown(with event: NSEvent) {
        onInteractionBegan?()
        switch event.keyCode {
        case 123: onRotate?(-12.5, 0)
        case 124: onRotate?(12.5, 0)
        case 125: onRotate?(0, 16.7)
        case 126: onRotate?(0, -16.7)
        default: super.keyDown(with: event)
        }
    }

    override func layout() {
        super.layout()
        scheduleCameraUpdate()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        scheduleCameraUpdate()
    }

    override func viewWillStartLiveResize() {
        super.viewWillStartLiveResize()
        // Keep presenting complete Metal frames while the drawable size changes.
        rendersContinuously = true
    }

    override func viewDidEndLiveResize() {
        super.viewDidEndLiveResize()
        updateCamera()
        rendersContinuously = false
        needsDisplay = true
    }

    private func scheduleCameraUpdate() {
        guard !resizeCameraUpdateScheduled else { return }
        resizeCameraUpdateScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.resizeCameraUpdateScheduled = false
            guard !self.inLiveResize else { return }
            self.updateCamera()
        }
    }

    func updateCamera() {
        guard bounds.width > 0, bounds.height > 0 else { return }
        let input = CameraInput(size: bounds.size, yaw: yaw, pitch: pitch, zoom: zoom)
        guard input != lastCameraInput else { return }
        lastCameraInput = input
        let aspect = Double(bounds.width / bounds.height)
        let verticalHalfAngle = 35.0 * .pi / 360
        let horizontalHalfAngle = atan(tan(verticalHalfAngle) * aspect)
        let radius = sqrt(2 * 2 + 2 * 2 + roomHeight * roomHeight / 4)
        let distance = max(radius * 1.15, radius / sin(min(verticalHalfAngle, horizontalHalfAngle)) * 1.08 / zoom)
        let target = SCNVector3(0, roomHeight / 2, 0)
        let cameraYaw = SpeakerMonitorViewpoint.cameraYaw(for: yaw)
        SCNTransaction.begin()
        SCNTransaction.disableActions = true
        cameraNode.position = SCNVector3(distance * sin(cameraYaw) * cos(pitch),
                                       roomHeight / 2 + distance * sin(pitch),
                                       distance * cos(cameraYaw) * cos(pitch))
        cameraNode.look(at: target, up: SCNVector3(0, 1, 0), localFront: SCNVector3(0, 0, -1))
        SCNTransaction.commit()
        // SceneKit presents the completed transaction on its next render pass.
        if !inLiveResize { needsDisplay = true }
    }

    private func buildRoom(in scene: SCNScene) {
        let wallMaterial = roomMaterial(columns: 4, height: roomHeight, showGrid: false)
        // Cull the near exterior wall to keep the interior and its floor grid visible.
        wallMaterial.cullMode = .front
        let floorMaterial = roomMaterial(columns: 4, height: 4, showGrid: true)
        floorMaterial.isDoubleSided = true
        let floor = plane(width: 4, height: 4, material: floorMaterial)
        floor.name = "roomFloor"
        floor.eulerAngles.x = .pi / 2
        scene.rootNode.addChildNode(floor)
        for (name, x, z, angle) in [("roomRearWall", 0.0, 2.0, 0.0),
                                   ("roomRightWall", 2.0, 0.0, Double.pi / 2),
                                   ("roomFrontWall", 0.0, -2.0, Double.pi),
                                   ("roomLeftWall", -2.0, 0.0, -Double.pi / 2)] {
            let wall = plane(width: 4, height: roomHeight, material: wallMaterial)
            wall.name = name
            wall.position = SCNVector3(x, roomHeight / 2, z)
            wall.eulerAngles.y = CGFloat(angle)
            scene.rootNode.addChildNode(wall)
        }
        // The underside matches the solid interior walls at eye level. The exterior
        // stays translucent so the floor remains visible from the overhead view.
        // Opposite cull modes select one side each, avoiding overlapping coplanar fills.
        let ceilingMaterial = roomMaterial(columns: 4, height: 4, showGrid: false)
        ceilingMaterial.cullMode = .front
        let ceiling = plane(width: 4, height: 4, material: ceilingMaterial)
        ceiling.name = "roomCeiling"
        ceiling.position.y = CGFloat(roomHeight)
        ceiling.eulerAngles.x = -.pi / 2
        let exteriorMaterial = roomMaterial(columns: 4, height: 4, showGrid: false)
        exteriorMaterial.transparency = 0.20
        exteriorMaterial.writesToDepthBuffer = false
        let exterior = plane(width: 4, height: 4, material: exteriorMaterial)
        exterior.name = "roomCeilingExterior"
        exterior.renderingOrder = 10
        ceiling.addChildNode(exterior)
        scene.rootNode.addChildNode(ceiling)
        let edgeMaterial = SCNMaterial()
        edgeMaterial.lightingModel = .constant
        configureAppearance(edgeMaterial,
                            light: NSColor(calibratedRed: 0.48, green: 0.56, blue: 0.63, alpha: 1),
                            dark: NSColor(calibratedRed: 0.32, green: 0.43, blue: 0.55, alpha: 1))
        for height in [0.0, roomHeight] {
            for index in SpeakerRoomGeometry.corners.indices {
                let a = SpeakerRoomGeometry.corners[index]
                let b = SpeakerRoomGeometry.corners[(index + 1) % 4]
                addEdge(from: SIMD3(Float(a.x), Float(height), Float(a.y)),
                        to: SIMD3(Float(b.x), Float(height), Float(b.y)), material: edgeMaterial, in: scene)
            }
        }
        for point in SpeakerRoomGeometry.corners {
            addEdge(from: SIMD3(Float(point.x), 0, Float(point.y)),
                    to: SIMD3(Float(point.x), Float(roomHeight), Float(point.y)), material: edgeMaterial, in: scene)
        }
    }

    private func buildForwardArrow(in scene: SCNScene) {
        // Anchor the tail at monitor (0, 0, 0). +Y toward C is -Z in SceneKit.
        let vertices = [
            SCNVector3(-0.045, 0, 0), SCNVector3(0.045, 0, 0),
            SCNVector3(0.045, 0, -0.55), SCNVector3(0.18, 0, -0.55),
            SCNVector3(0, 0, -0.90), SCNVector3(-0.18, 0, -0.55),
            SCNVector3(-0.045, 0, -0.55)
        ]
        let geometry = SCNGeometry(sources: [SCNGeometrySource(vertices: vertices)],
                                   elements: [SCNGeometryElement(indices: [Int32(0), 1, 2, 0, 2, 6, 5, 3, 4],
                                                                 primitiveType: .triangles)])
        let material = SCNMaterial()
        material.lightingModel = .constant
        configureAppearance(material,
                            light: NSColor(calibratedRed: 0.31, green: 0.44, blue: 0.55, alpha: 1),
                            dark: NSColor(calibratedRed: 0.75, green: 0.88, blue: 1, alpha: 1))
        material.isDoubleSided = true
        material.readsFromDepthBuffer = false
        material.writesToDepthBuffer = false
        geometry.materials = [material]
        let arrow = SCNNode(geometry: geometry)
        arrow.name = "frontDirectionArrow"
        arrow.renderingOrder = 50
        scene.rootNode.addChildNode(arrow)
    }

    func updateSpeakers(_ layout: SpeakerMonitorLayout) {
        guard displayedSpeakers != layout else { return }
        displayedSpeakers = layout
        let names = Set(layout.visibleSpeakers.map(\.name))
        SCNTransaction.begin()
        SCNTransaction.disableActions = true
        for (name, node) in speakerNodes { node.isHidden = !names.contains(name) }
        SCNTransaction.commit()
        updateSpeakerHighlight()
        setAccessibilityValue("\(layout.groundCount).\(layout.lfeCount).\(layout.topCount)，显示 \(names.count) 个扬声器")
        needsDisplay = true
    }

    private func buildSpeakers(in scene: SCNScene) {
        // Build once. Orbit changes never recreate meshes or label textures.
        for speaker in SpeakerMonitorLayout().configuredSpeakers {
            let node = SCNNode()
            node.name = speaker.name
            let p = speaker.position
            // One conversion from monitor coordinates. Grid subdivisions do not enter this mapping.
            // Rotate Z-up to Y-up: (X, Y, Z) -> (X, Z, -Y), preserving handedness.
            node.position = SCNVector3(p.x / 100 * 2, p.z / 100 * roomHeight, -p.y / 100 * 2)

            let sphere = SCNSphere(radius: 0.075)
            sphere.segmentCount = 16
            let material = SCNMaterial()
            material.lightingModel = .constant
            configureAppearance(material,
                                light: NSColor(calibratedRed: 0.30, green: 0.34, blue: 0.38, alpha: 1),
                                dark: NSColor(calibratedRed: 0.55, green: 0.80, blue: 1, alpha: 1))
            // Boundary markers must stay visible at their exact positions on walls and floor.
            material.readsFromDepthBuffer = false
            material.writesToDepthBuffer = false
            sphere.materials = [material]
            let markerNode = SCNNode(geometry: sphere)
            markerNode.name = "speakerMarker"
            markerNode.renderingOrder = 100
            node.addChildNode(markerNode)

            let label = SCNPlane(width: 0.48, height: 0.24)
            let labelMaterial = SCNMaterial()
            labelMaterial.lightingModel = .constant
            configureAppearance(labelMaterial,
                                light: speakerLabel(speaker.name, color: NSColor(calibratedWhite: 0.14, alpha: 1)),
                                dark: speakerLabel(speaker.name, color: .white))
            labelMaterial.isDoubleSided = true
            labelMaterial.readsFromDepthBuffer = false
            labelMaterial.writesToDepthBuffer = false
            label.materials = [labelMaterial]
            let labelNode = SCNNode(geometry: label)
            labelNode.position.y = 0.20
            labelNode.renderingOrder = 101
            labelNode.constraints = [SCNBillboardConstraint()]
            node.addChildNode(labelNode)
            scene.rootNode.addChildNode(node)
            speakerNodes[speaker.name] = node
        }
    }

    private func speakerName(at point: NSPoint) -> String? {
        for result in hitTest(point, options: [.boundingBoxOnly: false]) {
            var node: SCNNode? = result.node
            while let current = node {
                if let name = current.name, speakerNodes[name] != nil { return name }
                node = current.parent
            }
        }
        return nil
    }

    private func updateSpeakerHighlight() {
        let active = hoveredSpeaker ?? selectedSpeaker
        SCNTransaction.begin()
        SCNTransaction.disableActions = true
        for (name, node) in speakerNodes {
            guard let marker = node.childNode(withName: "speakerMarker", recursively: false) else { continue }
            let isHighlighted = name == active && !node.isHidden
            marker.scale = isHighlighted ? SCNVector3(1.45, 1.45, 1.45) : SCNVector3(1, 1, 1)
            marker.geometry?.firstMaterial?.emission.contents = isHighlighted
                ? NSColor(calibratedRed: 1, green: 0.70, blue: 0.16, alpha: 1)
                : NSColor.clear
        }
        SCNTransaction.commit()
        needsDisplay = true
    }

    private func speakerLabel(_ name: String, color: NSColor) -> NSImage {
        let size = NSSize(width: 96, height: 48)
        let image = NSImage(size: size)
        image.lockFocus()
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 26, weight: .semibold),
            .foregroundColor: color
        ]
        let text = name as NSString
        let textSize = text.size(withAttributes: attributes)
        text.draw(at: NSPoint(x: (size.width - textSize.width) / 2,
                              y: (size.height - textSize.height) / 2), withAttributes: attributes)
        image.unlockFocus()
        return image
    }

    private func plane(width: Double, height: Double, material: SCNMaterial) -> SCNNode {
        let plane = SCNPlane(width: width, height: height)
        plane.materials = [material]
        return SCNNode(geometry: plane)
    }

    private func roomMaterial(columns: Int, height: Double, showGrid: Bool) -> SCNMaterial {
        let material = SCNMaterial()
        material.lightingModel = .constant
        configureAppearance(material,
                            light: roomTexture(columns: columns, height: height, showGrid: showGrid, isLight: true),
                            dark: roomTexture(columns: columns, height: height, showGrid: showGrid, isLight: false))
        material.diffuse.mipFilter = .linear
        return material
    }

    private func roomTexture(columns: Int, height: Double, showGrid: Bool, isLight: Bool) -> NSImage {
        let size = NSSize(width: Double(columns) * 64, height: height * 64)
        let image = NSImage(size: size)
        image.lockFocus()
        let baseColor = isLight
            ? NSColor(calibratedRed: 0.82, green: 0.86, blue: 0.89, alpha: 1)
            : NSColor(calibratedRed: 0.14, green: 0.21, blue: 0.29, alpha: 1)
        let gridColor = isLight
            ? NSColor(calibratedRed: 0.65, green: 0.71, blue: 0.76, alpha: 1)
            : NSColor(calibratedRed: 0.29, green: 0.39, blue: 0.49, alpha: 1)
        baseColor.setFill()
        NSRect(origin: .zero, size: size).fill()
        gridColor.setStroke()
        let grid = NSBezierPath()
        grid.lineWidth = 0.7
        for column in 0...columns {
            grid.move(to: NSPoint(x: column * 64, y: 0))
            grid.line(to: NSPoint(x: CGFloat(column * 64), y: size.height))
        }
        for row in 0...Int(height) {
            grid.move(to: NSPoint(x: 0, y: row * 64))
            grid.line(to: NSPoint(x: columns * 64, y: row * 64))
        }
        grid.move(to: NSPoint(x: 0, y: size.height))
        grid.line(to: NSPoint(x: size.width, y: size.height))
        if showGrid { grid.stroke() }
        image.unlockFocus()
        return image
    }

    private func addEdge(from start: SIMD3<Float>, to end: SIMD3<Float>, material: SCNMaterial, in scene: SCNScene) {
        let delta = end - start
        let edge = SCNCylinder(radius: 0.009, height: CGFloat(simd_length(delta)))
        edge.radialSegmentCount = 6
        edge.materials = [material]
        let node = SCNNode(geometry: edge)
        node.simdPosition = (start + end) / 2
        node.simdOrientation = simd_quatf(from: SIMD3(0, 1, 0), to: simd_normalize(delta))
        scene.rootNode.addChildNode(node)
    }
}
