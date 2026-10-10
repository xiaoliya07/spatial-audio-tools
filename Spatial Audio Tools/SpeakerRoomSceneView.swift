import AppKit
import SceneKit
import SwiftUI
import simd

/// SwiftUI owns the orbit state; SceneKit owns projection, depth and rendering.
struct SpeakerRoomSceneView: NSViewRepresentable {
    let yaw: Double
    let pitch: Double
    let zoom: Double
    var onRotate: (Double, Double) -> Void
    var onZoom: (Double) -> Void

    func makeNSView(context: Context) -> SpeakerRoomSceneCanvas {
        SpeakerRoomSceneCanvas(frame: .zero)
    }

    func updateNSView(_ view: SpeakerRoomSceneCanvas, context: Context) {
        view.yaw = yaw
        view.pitch = pitch
        view.zoom = zoom
        view.onRotate = onRotate
        view.onZoom = onZoom
        view.updateCamera()
    }
}

final class SpeakerRoomSceneCanvas: SCNView {
    var yaw = -0.62
    var pitch = 0.38
    var zoom = 1.0
    var onRotate: ((Double, Double) -> Void)?
    var onZoom: ((Double) -> Void)?
    private var dragPosition: NSPoint?
    private let cameraNode = SCNNode()
    private let roomHeight = SpeakerRoomGeometry.height
    private var wallMaterial: SCNMaterial?
    private var floorMaterial: SCNMaterial?
    private var frameMaterial: SCNMaterial?

    private var darkAppearance: Bool {
        effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }

    override init(frame: NSRect, options: [String: Any]? = nil) {
        super.init(frame: frame, options: options)
        let scene = SCNScene()
        scene.background.contents = NSColor.clear
        backgroundColor = .clear
        self.scene = scene
        cameraNode.camera = SCNCamera()
        cameraNode.camera?.usesOrthographicProjection = false
        cameraNode.camera?.fieldOfView = 35
        cameraNode.camera?.zNear = 0.01
        cameraNode.camera?.zFar = 200
        scene.rootNode.addChildNode(cameraNode)
        pointOfView = cameraNode
        antialiasingMode = .multisampling4X
        preferredFramesPerSecond = 60
        rendersContinuously = false
        allowsCameraControl = false
        buildRoom(in: scene)
        setAccessibilityLabel("四乘四乘二点五空间模型，真实透视，仅地面显示十六格网格，墙面无网格线")
    }

    required init?(coder: NSCoder) { fatalError("Use init(frame:options:)") }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        wallMaterial?.diffuse.contents = roomMaterial(columns: 4, height: roomHeight, showGrid: false).diffuse.contents
        floorMaterial?.diffuse.contents = roomMaterial(columns: 4, height: 4, showGrid: true).diffuse.contents
        frameMaterial?.diffuse.contents = NSColor(white: darkAppearance ? 0.60 : 0.40, alpha: 1)
        needsDisplay = true
    }

    override var acceptsFirstResponder: Bool { true }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        dragPosition = convert(event.locationInWindow, from: nil)
    }

    override func mouseDragged(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if let previous = dragPosition {
            onRotate?(Double(point.x - previous.x), Double(previous.y - point.y))
        }
        dragPosition = point
    }

    override func mouseUp(with event: NSEvent) { dragPosition = nil }

    override func magnify(with event: NSEvent) { onZoom?(max(0.1, 1 + Double(event.magnification))) }

    override func scrollWheel(with event: NSEvent) { onZoom?(exp(Double(event.scrollingDeltaY) * 0.015)) }

    override func keyDown(with event: NSEvent) {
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
        updateCamera()
    }

    func updateCamera() {
        guard bounds.width > 0, bounds.height > 0 else { return }
        let aspect = Double(bounds.width / bounds.height)
        let verticalHalfAngle = 35.0 * .pi / 360
        let horizontalHalfAngle = atan(tan(verticalHalfAngle) * aspect)
        let radius = sqrt(2 * 2 + 2 * 2 + roomHeight * roomHeight / 4)
        let distance = max(radius * 1.15, radius / sin(min(verticalHalfAngle, horizontalHalfAngle)) * 1.08 / zoom)
        let target = SCNVector3(0, roomHeight / 2, 0)
        SCNTransaction.begin()
        SCNTransaction.disableActions = true
        cameraNode.position = SCNVector3(distance * sin(yaw) * cos(pitch),
                                       roomHeight / 2 + distance * sin(pitch),
                                       distance * cos(yaw) * cos(pitch))
        cameraNode.look(at: target, up: SCNVector3(0, 1, 0), localFront: SCNVector3(0, 0, -1))
        SCNTransaction.commit()
        needsDisplay = true
    }

    private func buildRoom(in scene: SCNScene) {
        let wallMaterial = roomMaterial(columns: 4, height: roomHeight, showGrid: false)
        let floorMaterial = roomMaterial(columns: 4, height: 4, showGrid: true)
        self.wallMaterial = wallMaterial
        self.floorMaterial = floorMaterial
        let floor = plane(width: 4, height: 4, material: floorMaterial)
        floor.eulerAngles.x = .pi / 2 // Outward normal points down; render its interior.
        scene.rootNode.addChildNode(floor)
        for (x, z, angle) in [(0.0, 2.0, 0.0), (2.0, 0.0, Double.pi / 2),
                               (0.0, -2.0, Double.pi), (-2.0, 0.0, -Double.pi / 2)] {
            let wall = plane(width: 4, height: roomHeight, material: wallMaterial)
            wall.position = SCNVector3(x, roomHeight / 2, z)
            wall.eulerAngles.y = CGFloat(angle)
            scene.rootNode.addChildNode(wall)
        }
        let edgeMaterial = SCNMaterial()
        edgeMaterial.lightingModel = .constant
        edgeMaterial.diffuse.contents = NSColor(white: darkAppearance ? 0.60 : 0.40, alpha: 1)
        frameMaterial = edgeMaterial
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

    private func plane(width: Double, height: Double, material: SCNMaterial) -> SCNNode {
        let plane = SCNPlane(width: width, height: height)
        plane.materials = [material]
        return SCNNode(geometry: plane)
    }

    private func roomMaterial(columns: Int, height: Double, showGrid: Bool) -> SCNMaterial {
        let size = NSSize(width: Double(columns) * 64, height: height * 64)
        let image = NSImage(size: size)
        image.lockFocus()
        NSColor(white: darkAppearance ? 0.24 : 0.84, alpha: 1).setFill()
        NSRect(origin: .zero, size: size).fill()
        NSColor(white: darkAppearance ? 0.43 : 0.62, alpha: 1).setStroke()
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
        let material = SCNMaterial()
        material.lightingModel = .constant
        material.diffuse.contents = image
        material.diffuse.mipFilter = .linear
        // Remove the wall facing the viewer, retaining the far interior walls.
        material.cullMode = .front
        return material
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
