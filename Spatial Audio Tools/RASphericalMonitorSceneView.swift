import AppKit
import SceneKit
import SwiftUI
import simd

/// CICP geometry retains azimuth/elevation; remove the room display's height
/// offset before projecting onto a listener-centred sphere.
enum RASphericalGeometry {
    static func position(_ speaker: ADMObjectPosition) -> SIMD3<Float> {
        if speaker.id.hasPrefix("mpegH.") {
            let p = SIMD3(Float(speaker.x), Float(speaker.z), Float(-speaker.y))
            return p * (1.96 / max(1, simd_length(p)))
        }
        let direction = SIMD3<Float>(Float(speaker.x / 0.92),
                                     Float((speaker.z - 0.2) / 0.72),
                                     Float(-speaker.y / 0.92))
        let length = simd_length(direction)
        return length > 0.0001 ? direction / length * 1.96 : .zero
    }
}

struct RASphericalMonitorSceneView: NSViewRepresentable {
    @Environment(\.colorScheme) private var colorScheme
    let positions: [ADMObjectPosition]
    let top: Bool
    let yaw: Double
    let pitch: Double
    let orbitRevision: Int
    let animates: Bool
    let playing: Bool
    var onRotate: (Double, Double) -> Void
    var onOrbitChanged: (Double, Double) -> Void
    var frameProvider: (() -> [ADMObjectPosition])? = nil
    var transparentBackground = false
    var cameraInteractionEnabled = true
    var zoom = 1.0
    var onZoom: ((Double) -> Void)? = nil

    func makeNSView(context: Context) -> RASphericalMonitorHost {
        let host = RASphericalMonitorHost(top: top)
        host.canvas.updateSurfaceColor(for: colorScheme, transparent: transparentBackground)
        return host
    }

    func updateNSView(_ view: RASphericalMonitorHost, context: Context) {
        view.canvas.onRotate = top ? nil : onRotate
        view.canvas.onOrbitChanged = top ? nil : onOrbitChanged
        view.canvas.cameraInteractionEnabled = cameraInteractionEnabled
        view.canvas.zoom = zoom
        view.canvas.onZoom = onZoom
        view.canvas.frameProvider = frameProvider
        view.canvas.updateSurfaceColor(for: colorScheme, transparent: transparentBackground)
        view.canvas.update(frameProvider?() ?? positions, yaw: yaw, pitch: pitch, revision: orbitRevision,
                    animates: animates, playing: playing)
    }

    static func dismantleNSView(_ view: RASphericalMonitorHost, coordinator: ()) {
        view.tearDown()
    }
}

/// Keep the last complete Metal frame visible throughout native live resizing.
/// Page/disclosure changes must never capture a temporary scene rectangle.
final class RASphericalMonitorHost: NSView {
    let canvas: RASphericalMonitorCanvas
    private let resizeImage = NSImageView()
    private var resizeRevision = 0
    private var resizing = false

    init(top: Bool) {
        canvas = RASphericalMonitorCanvas(top: top)
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = canvas.backgroundColor.cgColor
        addSubview(canvas)
        resizeImage.imageScaling = .scaleAxesIndependently
        resizeImage.isHidden = true
        addSubview(resizeImage)
    }

    required init?(coder: NSCoder) { fatalError("Use init(top:)") }
    deinit { NotificationCenter.default.removeObserver(self) }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self)
        guard let window else { resetResize(); return }
        NotificationCenter.default.addObserver(self, selector: #selector(beginResize),
            name: NSWindow.willStartLiveResizeNotification, object: window)
        NotificationCenter.default.addObserver(self, selector: #selector(endResize),
            name: NSWindow.didEndLiveResizeNotification, object: window)
    }

    override func setFrameSize(_ size: NSSize) {
        if size != frame.size, window?.inLiveResize == true { beginResize() }
        super.setFrameSize(size)
        layoutCanvases()
    }

    override func layout() { super.layout(); layoutCanvases() }

    private func layoutCanvases() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        canvas.frame = bounds
        resizeImage.frame = bounds
        CATransaction.commit()
    }

    @objc private func beginResize() {
        guard !resizing, canvas.bounds.width > 0, canvas.bounds.height > 0 else { return }
        resizeRevision += 1
        resizing = true
        resizeImage.image = canvas.snapshot()
        resizeImage.isHidden = false
        canvas.isHidden = true
    }

    @objc private func endResize() {
        guard resizing else { return }
        resizeRevision += 1
        let revision = resizeRevision
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
            guard let self, self.window != nil, self.resizeRevision == revision,
                  self.window?.inLiveResize != true else { return }
            SCNTransaction.flush()
            self.resizeImage.image = self.canvas.snapshot()
            self.canvas.isHidden = false
            self.canvas.needsDisplay = true
            self.canvas.displayIfNeeded()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
                guard let self, self.resizeRevision == revision else { return }
                self.resetResize()
            }
        }
    }

    private func resetResize() {
        resizeRevision += 1
        resizing = false
        resizeImage.isHidden = true
        resizeImage.image = nil
        canvas.isHidden = false
    }

    func tearDown() {
        NotificationCenter.default.removeObserver(self)
        resetResize()
        canvas.onRotate = nil
        canvas.onOrbitChanged = nil
        canvas.onZoom = nil
        canvas.stopSignalUpdates()
        canvas.frameProvider = nil
        canvas.isPlaying = false
        canvas.scene?.rootNode.removeAllActions()
        canvas.scene = nil
    }
}

@MainActor
private final class RASignalDisplayLinkTarget: NSObject {
    weak var canvas: RASphericalMonitorCanvas?
    init(canvas: RASphericalMonitorCanvas) { self.canvas = canvas }
    @objc func tick(_ link: CADisplayLink) {
        guard let canvas else { link.invalidate(); return }
        canvas.refreshSignalFrame()
    }
}

/// A retained scene per pane: audio ticks update materials, never rebuild the
/// sphere, listener, labels or camera. Camera presets animate on the native rig.
final class RASphericalMonitorCanvas: SCNView {
    private struct Marker {
        let node: SCNNode
        let material: SCNMaterial
        let halo: SCNNode
        let haloMaterial: SCNMaterial
        let color: NSColor
        var level: Float = -1
        var muted = false
        var visible = true
    }
    private let top: Bool
    private let rig = SCNNode()
    private let cameraNode = SCNNode()
    private var markers: [String: Marker] = [:]
    private var lastYaw = Double.nan
    private var lastPitch = Double.nan
    private var orbitRevision: Int?
    private var transitionRevision = 0
    private var streaming = false
    private var lastVisibleCount = -1
    private var dragging = false
    private var dragPosition: NSPoint?
    private var lastOrbitNotification = 0.0
    private var lastNotifiedOrbit: SIMD2<Double>?
    private var displayedColorScheme: ColorScheme = .dark
    var onRotate: ((Double, Double) -> Void)?
    var cameraInteractionEnabled = true
    var onOrbitChanged: ((Double, Double) -> Void)?
    var onZoom: ((Double) -> Void)?
    var zoom = 1.0 {
        didSet { if zoom != oldValue { fitCameraToViewport() } }
    }
    var frameProvider: (() -> [ADMObjectPosition])?
    private var signalLink: CADisplayLink?
    private lazy var signalTarget = RASignalDisplayLinkTarget(canvas: self)

    init(top: Bool) {
        self.top = top
        super.init(frame: .zero, options: nil)
        backgroundColor = NSColor(calibratedRed: 0.07, green: 0.07, blue: 0.08, alpha: 1)
        // Keep marker edges clean without spending the full 4x MSAA budget.
        antialiasingMode = .multisampling2X
        preferredFramesPerSecond = 60
        rendersContinuously = false
        autoenablesDefaultLighting = false
        allowsCameraControl = false
        let scene = SCNScene()
        self.scene = scene
        cameraNode.camera = SCNCamera()
        cameraNode.camera?.zNear = 0.1
        cameraNode.camera?.zFar = 30
        cameraNode.camera?.fieldOfView = 40
        cameraNode.camera?.usesOrthographicProjection = true
        cameraNode.camera?.projectionDirection = .vertical
        cameraNode.camera?.orthographicScale = 2.5
        cameraNode.position = SCNVector3(0, 0, 8)
        rig.addChildNode(cameraNode)
        scene.rootNode.addChildNode(rig)
        pointOfView = cameraNode
        buildGrid(scene)
        buildListener(scene)
        addLight(.ambient, intensity: 420, position: SCNVector3(0, 0, 0), scene: scene)
        addLight(.omni, intensity: 850, position: SCNVector3(-3, 4, 5), scene: scene)
        setAccessibilityElement(true)
        setAccessibilityLabel(top ? "扬声器俯视投影" : "扬声器球形监视器，可拖动旋转")
    }

    required init?(coder: NSCoder) { fatalError("Use init(top:)") }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        fitCameraToViewport()
    }

    override func layout() {
        super.layout()
        fitCameraToViewport()
    }

    private func fitCameraToViewport() {
        guard bounds.width > 0, bounds.height > 0, let camera = cameraNode.camera else { return }
        // orthographicScale is the vertical half-span. A tall inspector must
        // expand it so the horizontal span still contains the sphere, halos
        // and labels. Keep the familiar framing for square/wide monitors.
        let scale = 2.5 * max(1, bounds.height / bounds.width) / min(2.2, max(0.6, zoom))
        guard abs(camera.orthographicScale - scale) > 0.0001 else { return }
        SCNTransaction.begin()
        SCNTransaction.disableActions = true
        camera.orthographicScale = scale
        SCNTransaction.commit()
        needsDisplay = true
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateSignalDisplayLink()
    }

    private func updateSignalDisplayLink() {
        guard window != nil, streaming, frameProvider != nil else { stopSignalUpdates(); return }
        guard signalLink == nil else { return }
        let rate = Float(SpatialAudioRefresh.framesPerSecond)
        let link = displayLink(target: signalTarget, selector: #selector(RASignalDisplayLinkTarget.tick(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: rate, maximum: rate, preferred: rate)
        link.add(to: .main, forMode: .common)
        signalLink = link
    }

    func stopSignalUpdates() {
        signalLink?.invalidate()
        signalLink = nil
    }

    func refreshSignalFrame() {
        guard streaming, let frameProvider else { return }
        updateSignal(frameProvider())
    }

    private var transparentSurface = false

    func updateSurfaceColor(for colorScheme: ColorScheme, transparent: Bool = false) {
        guard displayedColorScheme != colorScheme || transparentSurface != transparent || scene?.background.contents == nil else { return }
        transparentSurface = transparent
        displayedColorScheme = colorScheme
        let background = transparent ? NSColor.clear : Self.surfaceColor(for: colorScheme)
        backgroundColor = background
        layer?.backgroundColor = background.cgColor
        scene?.background.contents = background
        superview?.layer?.backgroundColor = background.cgColor
        if let grid = scene?.rootNode.childNode(withName: top ? "WalkMixTopGrid" : "WalkMixSphereGrid", recursively: false),
           let material = grid.geometry?.firstMaterial {
            material.diffuse.contents = Self.gridColor(for: colorScheme, top: top)
        }
        scene?.rootNode.enumerateChildNodes { node, _ in
            if node.name == "WalkMixListener" {
                let material = Self.listenerMaterial(for: colorScheme)
                node.enumerateChildNodes { child, _ in child.geometry?.materials = [material] }
            }
            if let text = node.geometry as? SCNText {
                text.firstMaterial?.diffuse.contents = Self.labelColor(for: colorScheme)
            }
        }
    }

    private static func surfaceColor(for colorScheme: ColorScheme) -> NSColor {
        colorScheme == .light
            ? NSColor(calibratedRed: 0.94, green: 0.95, blue: 0.97, alpha: 1)
            : NSColor(calibratedRed: 0.07, green: 0.07, blue: 0.08, alpha: 1)
    }

    private static func gridColor(for colorScheme: ColorScheme, top: Bool) -> NSColor {
        if colorScheme == .light {
            return NSColor(calibratedWhite: top ? 0.42 : 0.36, alpha: top ? 0.42 : 0.50)
        }
        return top
            ? NSColor(calibratedWhite: 0.4, alpha: 0.35)
            : NSColor(calibratedRed: 0.08, green: 0.49, blue: 0.75, alpha: 0.55)
    }

    private static func labelColor(for colorScheme: ColorScheme) -> NSColor {
        colorScheme == .light ? NSColor(calibratedWhite: 0.16, alpha: 1) : NSColor(calibratedWhite: 0.82, alpha: 1)
    }

    private static func listenerMaterial(for colorScheme: ColorScheme) -> SCNMaterial {
        let material = SCNMaterial()
        material.lightingModel = .lambert
        material.diffuse.contents = NSColor(calibratedWhite: colorScheme == .light ? 0.42 : 0.62, alpha: 1)
        material.isDoubleSided = true
        return material
    }

    override func mouseDown(with event: NSEvent) {
        guard cameraInteractionEnabled, !top else { return }
        window?.makeFirstResponder(self)
        let displayed = rig.presentation.eulerAngles
        rig.removeAllActions()
        transitionRevision += 1
        rig.eulerAngles = displayed
        lastYaw = Double(displayed.y)
        lastPitch = -Double(displayed.x)
        dragging = true
        dragPosition = event.locationInWindow
        isPlaying = true
        notifyOrbit(finished: true)
    }

    override func mouseDragged(with event: NSEvent) {
        guard cameraInteractionEnabled, !top, dragging, let previous = dragPosition else { return }
        let current = event.locationInWindow
        dragPosition = current
        rotateCamera(dx: current.x - previous.x, dy: previous.y - current.y)
    }

    override func mouseUp(with event: NSEvent) {
        guard dragging else { return }
        dragging = false
        dragPosition = nil
        notifyOrbit(finished: true)
        isPlaying = streaming
    }

    override var acceptsFirstResponder: Bool { cameraInteractionEnabled }

    override func magnify(with event: NSEvent) {
        guard cameraInteractionEnabled, let onZoom else { return }
        onZoom(max(0.1, 1 + Double(event.magnification)))
    }

    override func scrollWheel(with event: NSEvent) {
        guard cameraInteractionEnabled, let onZoom else { super.scrollWheel(with: event); return }
        onZoom(exp(Double(event.scrollingDeltaY) * 0.015))
    }

    override func keyDown(with event: NSEvent) {
        guard cameraInteractionEnabled, !top else { super.keyDown(with: event); return }
        switch event.keyCode {
        case 125: rotateCamera(dx: 0, dy: 16.7)
        case 126: rotateCamera(dx: 0, dy: -16.7)
        default: super.keyDown(with: event)
        }
    }

    /// Mouse events update the native rig immediately. SwiftUI receives only
    /// occasional label updates and the exact final orbit after mouse-up.
    func rotateCamera(dx: Double, dy: Double) {
        guard cameraInteractionEnabled, !top else { return }
        lastYaw -= dx * 0.008
        lastPitch = SpeakerMonitorViewpoint.boundedPitch(lastPitch + dy * 0.006)
        SCNTransaction.begin()
        SCNTransaction.disableActions = true
        rig.eulerAngles = SCNVector3(-lastPitch, lastYaw, 0)
        SCNTransaction.commit()
        needsDisplay = true
        notifyOrbit(finished: false)
    }

    private func notifyOrbit(finished: Bool) {
        let now = CACurrentMediaTime()
        guard finished || now - lastOrbitNotification >= 0.1 else { return }
        lastOrbitNotification = now
        lastNotifiedOrbit = SIMD2(lastYaw, lastPitch)
        onOrbitChanged?(lastYaw, lastPitch)
    }

    func update(_ positions: [ADMObjectPosition], yaw: Double, pitch: Double,
                revision: Int, animates: Bool, playing: Bool) {
        streaming = playing
        updateOrbit(yaw: top ? 0 : yaw, pitch: top ? .pi / 2 : pitch,
                    revision: revision, animated: !top && animates)
        updateSignal(positions)
        updateSignalDisplayLink()
    }

    private func updateSignal(_ positions: [ADMObjectPosition]) {
        SCNTransaction.begin()
        SCNTransaction.disableActions = true
        let ids = Set(positions.map(\.id))
        for id in Array(markers.keys) where !ids.contains(id) {
            markers.removeValue(forKey: id)?.node.removeFromParentNode()
        }
        for speaker in positions {
            var marker = markers[speaker.id] ?? makeMarker(speaker)
            let point = RASphericalGeometry.position(speaker)
            // Orthographic top view naturally projects X/Z. Retain elevation
            // for depth so the overhead centre speaker isn't hidden by the head.
            if marker.node.simdPosition != point { marker.node.simdPosition = point }
            let level = min(1, max(0, speaker.level))
            let visible = (speaker.visibility ?? 1) > 0
            if marker.level != level || marker.muted != speaker.bedMuted || marker.visible != visible {
                if marker.muted != speaker.bedMuted {
                    marker.material.diffuse.contents = speaker.bedMuted ? NSColor.gray : marker.color
                }
                marker.halo.opacity = speaker.bedMuted ? 0 : CGFloat(min(0.5, level * 0.8))
                let size = Float(1 + min(1, level) * 0.7)
                marker.halo.simdScale = SIMD3(repeating: size)
                marker.node.opacity = visible ? 1 : 0
                marker.level = level; marker.muted = speaker.bedMuted
                marker.visible = visible
            }
            markers[speaker.id] = marker
        }
        let visibleCount = positions.filter { ($0.visibility ?? 1) > 0 }.count
        if visibleCount != lastVisibleCount {
            lastVisibleCount = visibleCount
            setAccessibilityValue("显示 \(visibleCount) / \(positions.count) 个位置标记")
        }
        if rig.action(forKey: "orbit") == nil { isPlaying = streaming || dragging }
        SCNTransaction.commit()
        needsDisplay = true
    }

    private func updateOrbit(yaw: Double, pitch: Double, revision: Int, animated: Bool) {
        // Audio/meter updates can return the last published (10 Hz) labels.
        // Never use that stale value to rewind the native camera during a drag.
        if orbitRevision == revision,
           dragging || lastNotifiedOrbit == SIMD2(yaw, pitch) { return }
        guard yaw != lastYaw || pitch != lastPitch else { return }
        let shouldAnimate = animated && orbitRevision != nil && orbitRevision != revision
        orbitRevision = revision; lastYaw = yaw; lastPitch = pitch
        let start = rig.presentation.eulerAngles
        let delta = atan2(sin(yaw - Double(start.y)), cos(yaw - Double(start.y)))
        let target = SCNVector3(-pitch, Double(start.y) + delta, 0)
        rig.removeAction(forKey: "orbit")
        transitionRevision += 1
        if shouldAnimate {
            let token = transitionRevision
            let move = SCNAction.customAction(duration: 0.38) { node, elapsed in
                let t = min(1, Double(elapsed) / 0.38)
                let blend = t * t * (3 - 2 * t)
                node.eulerAngles = SCNVector3(Double(start.x) + (Double(target.x) - Double(start.x)) * blend,
                                             Double(start.y) + delta * blend, 0)
            }
            rig.runAction(move, forKey: "orbit")
            isPlaying = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
                guard let self, self.transitionRevision == token else { return }
                self.isPlaying = self.streaming
                self.needsDisplay = true
            }
        } else {
            rig.eulerAngles = target
        }
    }

    private func buildGrid(_ scene: SCNScene) {
        var vertices: [SCNVector3] = [], indices: [UInt16] = []
        func ring(_ points: [SCNVector3]) {
            let start = vertices.count
            vertices.append(contentsOf: points)
            for index in points.indices {
                indices.append(UInt16(start + index))
                indices.append(UInt16(start + (index + 1) % points.count))
            }
        }
        let segments = 128
        if top {
            for radius in [0.5, 1.0, 1.5, 2.0] {
                ring((0..<segments).map { index in
                    let angle = Double(index) * 2 * .pi / Double(segments)
                    return SCNVector3(radius * sin(angle), 0, radius * cos(angle))
                })
            }
            for index in 0..<8 {
                let angle = Double(index) * .pi / 4
                let start = vertices.count
                vertices += [SCNVector3(0, 0, 0), SCNVector3(2 * sin(angle), 0, 2 * cos(angle))]
                indices += [UInt16(start), UInt16(start + 1)]
            }
        } else {
            for latitude in [-60.0, -30.0, 0, 30.0, 60.0] {
                let elevation = latitude * .pi / 180
                ring((0..<segments).map { index in
                    let angle = Double(index) * 2 * .pi / Double(segments)
                    return SCNVector3(2 * cos(elevation) * sin(angle), 2 * sin(elevation),
                                      2 * cos(elevation) * cos(angle))
                })
            }
            for meridian in 0..<4 {
                let azimuth = Double(meridian) * .pi / 4
                ring((0..<segments).map { index in
                    let angle = Double(index) * 2 * .pi / Double(segments)
                    return SCNVector3(2 * sin(angle) * sin(azimuth), 2 * cos(angle),
                                      2 * sin(angle) * cos(azimuth))
                })
            }
            let sphere = SCNSphere(radius: 2)
            sphere.segmentCount = 64
            let material = SCNMaterial()
            material.lightingModel = .lambert
            material.diffuse.contents = NSColor(calibratedWhite: 0.55, alpha: 1)
            material.transparency = 0.075
            material.writesToDepthBuffer = false
            sphere.materials = [material]
            let volume = SCNNode(geometry: sphere)
            volume.renderingOrder = -10
            scene.rootNode.addChildNode(volume)
        }
        let grid = SCNGeometry(sources: [SCNGeometrySource(vertices: vertices)],
                               elements: [SCNGeometryElement(indices: indices, primitiveType: .line)])
        let material = SCNMaterial()
        material.lightingModel = .constant
        material.diffuse.contents = top ? NSColor(calibratedWhite: 0.4, alpha: 0.35)
            : NSColor(calibratedRed: 0.08, green: 0.49, blue: 0.75, alpha: 0.55)
        material.writesToDepthBuffer = false
        material.readsFromDepthBuffer = true
        grid.materials = [material]
        let node = SCNNode(geometry: grid)
        node.name = top ? "WalkMixTopGrid" : "WalkMixSphereGrid"
        scene.rootNode.addChildNode(node)
    }

    private func makeMarker(_ speaker: ADMObjectPosition) -> Marker {
        let colors: [NSColor] = [.systemCyan, .systemBlue, .systemRed, .systemYellow, .systemGreen, .systemPurple]
        let color = colors[max(0, speaker.ordinal - 1) % colors.count]
        let sphere = SCNSphere(radius: top ? 0.075 : 0.085)
        sphere.segmentCount = 24
        let material = SCNMaterial()
        material.lightingModel = .blinn
        material.diffuse.contents = color
        material.specular.contents = NSColor(calibratedWhite: 0.7, alpha: 1)
        material.shininess = 0.65
        sphere.materials = [material]
        let node = SCNNode(geometry: sphere)
        node.name = speaker.id
        node.renderingOrder = 2

        let facing = SCNNode()
        facing.constraints = [SCNBillboardConstraint()]
        node.addChildNode(facing)
        let haloMaterial = SCNMaterial()
        haloMaterial.lightingModel = .constant
        haloMaterial.diffuse.contents = color
        haloMaterial.transparent.contents = Self.haloMask
        haloMaterial.writesToDepthBuffer = false
        haloMaterial.isDoubleSided = true
        let haloGeometry = SCNPlane(width: 0.32, height: 0.32)
        haloGeometry.materials = [haloMaterial]
        let halo = SCNNode(geometry: haloGeometry)
        halo.position.z = -0.015
        halo.renderingOrder = 1
        facing.addChildNode(halo)
        let label = SCNText(string: speaker.name.isEmpty ? "" : "\(speaker.ordinal) \(speaker.name)", extrusionDepth: 0)
        label.font = .systemFont(ofSize: 10)
        label.flatness = 0.2
        let labelMaterial = SCNMaterial()
        labelMaterial.lightingModel = .constant
        labelMaterial.diffuse.contents = Self.labelColor(for: displayedColorScheme)
        label.materials = [labelMaterial]
        let text = SCNNode(geometry: label)
        let bounds = label.boundingBox
        text.pivot = SCNMatrix4MakeTranslation((bounds.min.x + bounds.max.x) / 2, bounds.min.y, 0)
        text.scale = SCNVector3(0.012, 0.012, 0.012)
        text.position = SCNVector3(0, 0.14, 0.1)
        text.renderingOrder = 3
        facing.addChildNode(text)
        scene?.rootNode.addChildNode(node)
        return Marker(node: node, material: material, halo: halo, haloMaterial: haloMaterial, color: color)
    }

    private static let haloMask: NSImage = {
        let image = NSImage(size: NSSize(width: 64, height: 64))
        image.lockFocus()
        NSColor.white.setFill()
        NSBezierPath(ovalIn: NSRect(x: 1, y: 1, width: 62, height: 62)).fill()
        image.unlockFocus()
        return image
    }()

    private func buildListener(_ scene: SCNScene) {
        guard let url = Bundle.main.url(forResource: "FBHead", withExtension: "obj"),
              let imported = try? SCNScene(url: url, options: [.checkConsistency: true]) else { return }
        let bounds = imported.rootNode.boundingBox
        let height = Float(max(0.001, bounds.max.y - bounds.min.y))
        let scale = Float(0.48) / height
        let center = SIMD3<Float>(Float((bounds.min.x + bounds.max.x) / 2),
                                 Float((bounds.min.y + bounds.max.y) / 2),
                                 Float((bounds.min.z + bounds.max.z) / 2))
        let mesh = imported.rootNode
        mesh.simdPosition = -center * scale
        mesh.simdScale = SIMD3(repeating: scale)
        let listener = SCNNode()
        listener.name = "WalkMixListener"
        listener.eulerAngles.y = .pi
        listener.addChildNode(mesh)
        let material = Self.listenerMaterial(for: displayedColorScheme)
        mesh.enumerateChildNodes { node, _ in
            node.geometry?.materials = [material]
            node.renderingOrder = -1
        }
        scene.rootNode.addChildNode(listener)
    }

    private func addLight(_ type: SCNLight.LightType, intensity: CGFloat, position: SCNVector3, scene: SCNScene) {
        let node = SCNNode()
        node.light = SCNLight(); node.light?.type = type; node.light?.intensity = intensity
        node.position = position
        scene.rootNode.addChildNode(node)
    }
}
