import AppKit
import SceneKit
import SwiftUI
import simd
import QuartzCore
import CoreVideo
import os

enum MonitorSurfaceShadowStyle {
    // Keep this in lockstep with FullWindowMonitorStage's monitor shadow.
    static let opacity = 0.32
    static let radius: CGFloat = 16
    static let verticalOffset: CGFloat = 10
}

enum ObjectMonitorStyle: String, CaseIterable, Identifiable {
    case logicPro = "Logic Pro"
    case dolbyAtmosRenderer = "Dolby Atmos Renderer"
    case dolbyReferencePlayerPerson = "Dolby Atmos Renderer - Person"
    var id: Self { self }
    var usesRendererRoom: Bool { self != .logicPro }

    /// Input object Z is normalized to 0...1; Person uses only the upper half.
    func roomZ(_ z: Double, absolute: Bool = false) -> Double {
        // Logic Pro's monitor floor is 15 cm above the room origin. Keep
        // objects authored at z=0 on that reference plane as well.
        let bounded = min(1, max(self == .logicPro ? 0.15 : 0, z))
        return self == .dolbyReferencePlayerPerson && !absolute ? 0.5 + bounded * 0.5 : bounded
    }
    var displayName: String {
        switch self {
        case .logicPro: "Logic Pro"
        case .dolbyAtmosRenderer: "Dolby Reference Player - Room"
        case .dolbyReferencePlayerPerson: "Dolby Atmos Renderer - Person"
        }
    }
}

/// Keep the handoff live across SwiftUI updates and sheet creation. Registering
/// an AppKit view must not mutate SwiftUI State during make/updateNSView.
@MainActor
final class MonitorCanvasReference {
    // The reference is shared by the playback and export pages. Keep the
    // current canvas alive while SwiftUI swaps page content; the canvas does
    // not retain this reference, so this does not create a cycle.
    var canvas: SpeakerRoomSceneCanvas?

    func resolve() throws -> SpeakerRoomSceneCanvas {
        guard let canvas else {
            throw NSError(domain: "MonitorVideoExport", code: -7,
                          userInfo: [NSLocalizedDescriptionKey: "监视器尚未初始化，请先打开播放页面"])
        }
        guard canvas.scene != nil else {
            throw NSError(domain: "MonitorVideoExport", code: -7,
                          userInfo: [NSLocalizedDescriptionKey: "监视器场景尚未准备好"])
        }
        return canvas
    }
}

/// SwiftUI owns the orbit state; SceneKit owns projection, depth and rendering.
struct SpeakerRoomSceneView: NSViewRepresentable {
    @Environment(\.colorScheme) private var colorScheme
    let yaw: Double
    let pitch: Double
    let zoom: Double
    let speakers: SpeakerMonitorLayout
    let highlightedSpeaker: String?
    var showsSpeakers = true
    var objects: [ADMObjectPosition] = []
    var transparentBackground = false
    var roundsBottomCorners = false
    var objectFrameProvider: (() -> [ADMObjectPosition])?
    var objectsAnimating = false
    var smoothsObjectMotion = true
    var monitorStyle: ObjectMonitorStyle = .logicPro
    var logicScale = SpeakerMonitorViewpoint.logicDefaultScale
    var showsObjectNumbers = false
    var showsObjectColors = false
    var objectSeekRevision = 0
    var objectsPreparingSeek = false
    var orbitTransition: SpeakerMonitorViewpoint.Transition?
    var onOrbitChanged: ((SpeakerMonitorViewpoint.Orbit, Bool) -> Void)?
    var onRotate: (Double, Double) -> Void
    var onZoom: ((Double) -> Void)?
    var onInteractionBegan: () -> Void
    var cameraInteractionEnabled = true
    var onSpeakerHover: ((String?) -> Void)? = nil
    var sceneInteractionEnabled = true
    var onObjectClick: ((String) -> Void)? = nil
    var soloObjectIDs: (() -> Set<String>)? = nil
    var onCanvasReady: ((SpeakerRoomSceneCanvas) -> Void)? = nil

    func makeNSView(context: Context) -> SpeakerRoomSceneHost {
        let host = SpeakerRoomSceneHost(frame: .zero)
        host.canvas.updateMonitorStyle(monitorStyle)
        host.canvas.updateSurfaceColor(for: colorScheme, transparent: transparentBackground)
        onCanvasReady?(host.canvas)
        return host
    }

    func updateNSView(_ host: SpeakerRoomSceneHost, context: Context) {
        host.layer?.maskedCorners = roundsBottomCorners
            ? [.layerMinXMinYCorner, .layerMaxXMinYCorner, .layerMinXMaxYCorner, .layerMaxXMaxYCorner]
            : [.layerMinXMaxYCorner, .layerMaxXMaxYCorner]
        let view = host.canvas
        onCanvasReady?(view)
        guard !view.isExportingPresentation else { return }
        view.updateSurfaceColor(for: colorScheme, transparent: transparentBackground)
        view.updateMonitorStyle(monitorStyle)
        view.logicScale = logicScale
        view.smoothsObjectMotion = smoothsObjectMotion
        view.updateObjectSeek(revision: objectSeekRevision, preparing: objectsPreparingSeek)
        view.showsObjectNumbers = showsObjectNumbers
        view.showsObjectColors = showsObjectColors
        view.synchronizeOrbit(yaw: yaw, pitch: pitch, zoom: zoom, animating: orbitTransition != nil)
        view.highlightedSpeaker = highlightedSpeaker
        view.onRotate = onRotate
        view.onOrbitChanged = onOrbitChanged
        view.onZoom = onZoom
        view.onInteractionBegan = onInteractionBegan
        view.cameraInteractionEnabled = cameraInteractionEnabled
        view.onSpeakerHover = onSpeakerHover
        view.onObjectClick = onObjectClick
        view.soloObjectIDs = soloObjectIDs
        view.sceneInteractionEnabled = sceneInteractionEnabled
        view.objectFrameProvider = objectFrameProvider
        view.objectsAnimating = objectsAnimating
        view.updateOrbitTransition(orbitTransition)
        view.updateSpeakers(speakers, visible: showsSpeakers)
        view.updateObjects(objectFrameProvider?() ?? objects)
        view.updateCamera()
        view.updateDisplayLink()
    }

    static func dismantleNSView(_ host: SpeakerRoomSceneHost, coordinator: ()) {
        host.tearDown()
    }
}

/// CADisplayLink retains its target. Keep the view weak so removing a monitor
/// cannot leave its scene, playback provider or display link alive.
@MainActor
private final class MonitorDisplayLinkTarget: NSObject {
    weak var canvas: SpeakerRoomSceneCanvas?

    init(canvas: SpeakerRoomSceneCanvas) { self.canvas = canvas }

    @objc func tick(_ link: CADisplayLink) {
        guard let canvas else { link.invalidate(); return }
        canvas.displayFrame(at: link.targetTimestamp)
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
        resizeImage.imageScaling = .scaleAxesIndependently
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
        guard let window else {
            resetResizePresentation()
            canvas.stopDisplayLink()
            return
        }
        NotificationCenter.default.addObserver(self, selector: #selector(windowWillResize),
                                               name: NSWindow.willStartLiveResizeNotification, object: window)
        NotificationCenter.default.addObserver(self, selector: #selector(windowDidResize),
                                               name: NSWindow.didEndLiveResizeNotification, object: window)
    }

    @objc private func windowWillResize(_ notification: Notification) { beginResizePresentation() }
    @objc private func windowDidResize(_ notification: Notification) { scheduleResizeCompletion() }

    var isShowingResizeFrame: Bool { !resizeImage.isHidden && resizeImage.image != nil }

    override func setFrameSize(_ newSize: NSSize) {
        // Page replacement and disclosure layout are not live resizing. Taking
        // snapshots there captures temporary drawable sizes and leaves stale
        // scene rectangles visible over the next page.
        if newSize != frame.size, window?.inLiveResize == true { beginResizePresentation() }
        super.setFrameSize(newSize)
        layoutScene()
        if resizePending { scheduleResizeCompletion() }
    }

    override func layout() {
        super.layout()
        layoutScene()
    }

    private func layoutScene() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        canvas.frame = bounds
        resizeImage.frame = bounds
        layer?.backgroundColor = canvas.backgroundColor.cgColor
        CATransaction.commit()
    }

    func beginResizePresentation() {
        guard window != nil, !resizePending, canvas.bounds.width > 0, canvas.bounds.height > 0 else { return }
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
            guard let self, self.window != nil, self.resizeRevision == revision else { return }
            if self.window?.inLiveResize == true { return }
            self.finishResizePresentation()
        }
    }

    func finishResizePresentation() {
        guard window != nil, resizePending else { return }
        canvas.updateCamera()
        SCNTransaction.flush()
        resizeImage.image = canvas.snapshot()
        canvas.isHidden = false
        canvas.needsDisplay = true
        canvas.displayIfNeeded()
        let revision = resizeRevision
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            guard let self, self.window != nil, self.resizeRevision == revision, self.window?.inLiveResize != true else { return }
            self.resizeImage.isHidden = true
            self.resizeImage.image = nil
            self.resizePending = false
        }
    }

    private func resetResizePresentation() {
        resizeRevision += 1
        resizePending = false
        resizeImage.isHidden = true
        resizeImage.image = nil
        canvas.isHidden = false
        canvas.rendersContinuously = false
    }

    func tearDown() {
        resetResizePresentation()
        canvas.stopDisplayLink()
        canvas.objectFrameProvider = nil
        canvas.updateOrbitTransition(nil)
        canvas.onRotate = nil
        canvas.onOrbitChanged = nil
        canvas.onZoom = nil
        canvas.onInteractionBegan = nil
        canvas.isHidden = true
        canvas.scene = nil
    }
}

final class SpeakerRoomSceneCanvas: SCNView {
    private static let lightEdgeColor = NSColor(calibratedRed: 0.48, green: 0.56, blue: 0.63, alpha: 1)
    private static let darkEdgeColor = NSColor(srgbRed: 74.0 / 255, green: 103.0 / 255, blue: 128.0 / 255, alpha: 1)
    static let surfaceColor = NSColor(srgbRed: 22.0 / 255, green: 31.0 / 255, blue: 41.0 / 255, alpha: 1)
    // Dolby's dark canvas matches the neutral charcoal reference (#19191D).
    private static let rendererSurfaceColor = NSColor(srgbRed: 25.0 / 255, green: 25.0 / 255,
                                                     blue: 29.0 / 255, alpha: 1)
    private static let rendererLightSurfaceColor = NSColor(srgbRed: 236.0 / 255, green: 236.0 / 255,
                                                          blue: 238.0 / 255, alpha: 1)
    private static let lightSurfaceColor = NSColor.controlBackgroundColor
    private var displayedColorScheme = ColorScheme.dark
    private var monitorStyle = ObjectMonitorStyle.logicPro
    var currentMonitorStyle: ObjectMonitorStyle { monitorStyle }
    var currentColorScheme: ColorScheme { displayedColorScheme }
    var hasTransparentBackground: Bool { transparentSurface }
    private var exportViewport: CGSize?
    private var exportCameraLocked = false
    private var lastValidCanvasSize = CGSize(width: 16, height: 9)
    private var presentationSize: CGSize {
        if let exportViewport, exportViewport.width > 0, exportViewport.height > 0 { return exportViewport }
        if bounds.width > 0, bounds.height > 0 { return bounds.size }
        return lastValidCanvasSize
    }
    private(set) var isExportingPresentation = false
    var currentObjects: [ADMObjectPosition] { displayedObjects }
    private struct MaterialAppearance {
        let material: SCNMaterial
        let light: Any
        let dark: Any
    }
    private var materialAppearances: [MaterialAppearance] = []
    private enum RoomMaterialRole { case surface, frontWall, floor, ceilingExterior, edge }
    private var roomMaterials: [(SCNMaterial, RoomMaterialRole)] = []
    private var roomTransforms: [(SCNNode, simd_float4x4)] = []
    private var roomFrameEdges: [SCNNode] = []
    private var rendererScreen: SCNNode?
    private var headMaterial: SCNMaterial?
    private var originalListenerNodes: [SCNNode] = []
    private var logicListenerNodes: [SCNNode] = []
    private struct RoomIllumination {
        let light: NSImage
        let dark: NSImage
    }
    private var rendererIlluminationTextures: [ObjectIdentifier: RoomIllumination] = [:]
    private var numberKeys: [String: String] = [:]
    /// Dolby Atmos Renderer room proportions are X:Y:Z = 3:4:2.
    private static let rendererRoomWidth = 3.0
    private static let rendererRoomDepth = 4.0
    private static let rendererRoomHeight = 2.0
    // Calibrated against the reference room silhouette at 315° / 15°. Keep the orbit
    // distance fixed when resizing; fit the lens instead of changing perspective.
    private static let rendererRoomCameraDistance = 7.170842588323703
    // Fit to the Logic reference's eight red frame corners. The room remains 4×4×2.5.
    private var logicCameraDistance: Double { SpeakerMonitorViewpoint.logicDistance(pitch: pitch) }
    private var logicCameraTargetHeight: Double { SpeakerMonitorViewpoint.logicTargetHeight(pitch: pitch) }
    private var roomHalfWidth: Double { monitorStyle.usesRendererRoom ? Self.rendererRoomWidth / 2 : 2 }
    private var roomHalfDepth: Double { monitorStyle.usesRendererRoom ? Self.rendererRoomDepth / 2 : 2 }

    static func surfaceColor(for colorScheme: ColorScheme, style: ObjectMonitorStyle = .logicPro) -> NSColor {
        if style.usesRendererRoom {
            return colorScheme == .light ? rendererLightSurfaceColor : rendererSurfaceColor
        }
        guard colorScheme == .light else { return surfaceColor }
        // Resolve the semantic surface for this viewport's appearance. Offscreen
        // scenes and newly inserted pages may precede the window's appearance
        // propagation; using a dynamic NSColor there can show one dark frame.
        var resolved = lightSurfaceColor
        NSAppearance(named: .aqua)?.performAsCurrentDrawingAppearance {
            resolved = NSColor(cgColor: lightSurfaceColor.cgColor) ?? .white
        }
        return resolved
    }

    private var transparentSurface = false

    func updateSurfaceColor(for colorScheme: ColorScheme, transparent: Bool = false) {
        let color = transparent ? NSColor.clear : Self.surfaceColor(for: colorScheme, style: monitorStyle)
        guard displayedColorScheme != colorScheme || transparentSurface != transparent else { return }
        transparentSurface = transparent
        displayedColorScheme = colorScheme
        SCNTransaction.begin()
        SCNTransaction.disableActions = true
        scene?.background.contents = color
        backgroundColor = color
        layer?.backgroundColor = color.cgColor
        let styledMaterials = Set(roomMaterials.map { ObjectIdentifier($0.0) })
        for appearance in materialAppearances where !styledMaterials.contains(ObjectIdentifier(appearance.material))
            && appearance.material !== headMaterial {
            appearance.material.diffuse.contents = colorScheme == .light ? appearance.light : appearance.dark
        }
        updateRoomAppearance()
        numberKeys.removeAll()
        updateObjectColors(force: true)
        updateObjectNumbers()
        SCNTransaction.commit()
        SCNTransaction.flush()
        needsDisplay = true
    }

    private func configureAppearance(_ material: SCNMaterial, light: Any, dark: Any) {
        materialAppearances.append(.init(material: material, light: light, dark: dark))
        material.diffuse.contents = displayedColorScheme == .light ? light : dark
    }

    /// An export canvas freezes its camera for per-frame worker updates. Object
    /// toggles still have to take effect on it, so expose one explicit refresh
    /// that does not depend on the camera cache being primed.
    func refreshExportObjectAppearance() {
        SCNTransaction.begin()
        SCNTransaction.disableActions = true
        numberKeys.removeAll()
        updateObjectColors(force: true)
        updateObjectNumbers()
        SCNTransaction.commit()
        SCNTransaction.flush()
        needsDisplay = true
    }

    func updateMonitorStyle(_ style: ObjectMonitorStyle) {
        guard style != monitorStyle else { return }
        cancelOrbitTransition()
        orbitRequestID = nil
        monitorStyle = style
        antialiasingMode = style == .logicPro ? .multisampling4X : .multisampling2X
        SCNTransaction.begin()
        SCNTransaction.disableActions = true
        // Keep the native scene and its meshes alive across style changes.
        // Renderer's axes are 3 wide, 4 deep and 2 high; only room geometry
        // receives the proportion transform, so object meshes remain true spheres.
        var proportion = matrix_identity_float4x4
        proportion.columns.0.x = Float(roomHalfWidth / 2)
        proportion.columns.1.y = Float(roomHeight / SpeakerRoomGeometry.height)
        for (node, original) in roomTransforms { node.simdTransform = proportion * original }
        for (node, _) in roomTransforms where node.name == "roomFrameEdge" {
            (node.geometry as? SCNCylinder)?.radius = CGFloat(style.usesRendererRoom ? Self.rendererFrameRadius : Self.frameRadius)
        }
        seekOrigins.removeAll()
        seekStartedAt = nil
        objectMotion.removeAll()
        objectMotionTimestamp = nil
        lastLayerObjects.removeAll()
        objectLayerStacks.removeAll()
        scene?.rootNode.childNode(withName: "roomFloorGrid", recursively: false)?.isHidden = style.usesRendererRoom
        if let head = scene?.rootNode.childNode(withName: "FBHead", recursively: false) {
            head.isHidden = style == .dolbyAtmosRenderer
            head.position = SCNVector3(0, style == .dolbyReferencePlayerPerson ? roomHeight / 2 : SpeakerRoomGeometry.height * 0.15, 0)
        }
        for speaker in SpeakerMonitorLayout().configuredSpeakers {
            speakerNodes[speaker.name]?.position.x = CGFloat(speaker.position.x / 100 * roomHalfWidth)
            let z = style == .logicPro && abs(speaker.position.z) < 0.001 ? 15.0 : speaker.position.z
            speakerNodes[speaker.name]?.position.y = CGFloat(style.roomZ(z / 100) * roomHeight)
        }
        if let layout = displayedSpeakers, layout.usesReferencePlacement {
            for speaker in layout.configuredSpeakers {
                let p = speaker.position
                let z = style == .logicPro && abs(p.z) < 0.001 ? 15.0 : p.z
                speakerNodes[speaker.name]?.position = SCNVector3(p.x / 100 * roomHalfWidth,
                    style.roomZ(z / 100) * roomHeight, -p.y / 100 * 2)
            }
        }
        updateRoomAppearance()
        for node in objectNodes.values {
            if let sphere = node.childNode(withName: "ADMObjectSphere", recursively: false)?.geometry as? SCNSphere {
                sphere.radius = CGFloat(Self.objectRadius(for: style))
                guard let material = sphere.firstMaterial else { continue }
                configureObjectMaterial(material)
            }
        }
        objectColorKeys.removeAll()
        numberKeys.removeAll()
        lastCameraInput = nil
        let objects = displayedObjects
        displayedObjects = []
        updateObjects(objects)
        updateCamera()
        SCNTransaction.commit()
        needsDisplay = true
    }

    private func updateRoomAppearance() {
        let surface = transparentSurface ? NSColor.clear : Self.surfaceColor(for: displayedColorScheme, style: monitorStyle)
        scene?.background.contents = surface
        backgroundColor = surface
        layer?.backgroundColor = surface.cgColor
        superview?.layer?.backgroundColor = surface.cgColor
        for (material, role) in roomMaterials {
            if monitorStyle == .logicPro {
                material.lightingModel = .constant
                material.shaderModifiers = nil
                // Assign only the final contents. Replacing a texture with a
                // color repeatedly in one SceneKit transaction can retain the
                // intermediate texture when an offscreen canvas changes theme.
                if displayedColorScheme == .dark, role == .frontWall {
                    material.diffuse.contents = NSColor(srgbRed: 40.0 / 255, green: 63.0 / 255, blue: 86.0 / 255, alpha: 1)
                } else if let appearance = materialAppearances.first(where: { $0.material === material }) {
                    material.diffuse.contents = displayedColorScheme == .light ? appearance.light : appearance.dark
                }
                // Logic has an open top: no translucent lid washing out the room.
                material.transparency = role == .ceilingExterior ? 0 : 1
            } else {
                material.shaderModifiers = nil
                let light = displayedColorScheme == .light
                switch role {
                case .edge:
                    material.diffuse.contents = NSColor(srgbRed: light ? 0.25 : 0.10,
                        green: light ? 0.25 : 0.10, blue: light ? 0.25 : 0.115, alpha: 1)
                    material.transparency = 1
                    material.lightingModel = .constant
                case .floor:
                    material.diffuse.contents = rendererIlluminationTextures[ObjectIdentifier(material)].map { light ? $0.light : $0.dark }
                    material.transparency = 1
                    material.lightingModel = .constant
                case .surface, .frontWall, .ceilingExterior:
                    material.diffuse.contents = rendererIlluminationTextures[ObjectIdentifier(material)].map { light ? $0.light : $0.dark }
                    material.transparency = role == .ceilingExterior ? 0.16 : 1
                    material.lightingModel = .constant
                }
            }
        }
        headMaterial?.diffuse.contents = monitorStyle == .dolbyReferencePlayerPerson
            ? NSColor(calibratedWhite: 0.55, alpha: 1)
            : (displayedColorScheme == .light ? Self.lightEdgeColor : NSColor(srgbRed: 78.0 / 255, green: 110.0 / 255, blue: 143.0 / 255, alpha: 1))
        headMaterial?.lightingModel = .constant
        headMaterial?.shaderModifiers = [.surface: monitorStyle == .logicPro
            ? Self.logicListenerSurface : Self.rendererListenerSurface]
        for node in originalListenerNodes { node.isHidden = monitorStyle == .logicPro && !logicListenerNodes.isEmpty }
        for node in logicListenerNodes { node.isHidden = monitorStyle != .logicPro }
        rendererScreen?.isHidden = monitorStyle != .dolbyAtmosRenderer
        updateRoomEdgeVisibility()
    }
    var yaw = SpeakerMonitorViewpoint.angleYaw
    var pitch = SpeakerMonitorViewpoint.anglePitch {
        didSet { pitch = SpeakerMonitorViewpoint.boundedPitch(pitch) }
    }
    var zoom = 1.0
    var logicScale = SpeakerMonitorViewpoint.logicDefaultScale
    var cameraInteractionEnabled = true
    var onRotate: ((Double, Double) -> Void)?
    var onZoom: ((Double) -> Void)?
    var onInteractionBegan: (() -> Void)?
    var objectFrameProvider: (() -> [ADMObjectPosition])?
    var objectsAnimating = false
    var smoothsObjectMotion = true {
        didSet {
            guard smoothsObjectMotion != oldValue, !smoothsObjectMotion else { return }
            objectMotion.removeAll()
            objectMotionTimestamp = nil
            seekOrigins.removeAll()
            seekStartedAt = nil
            let objects = displayedObjects
            displayedObjects = []
            updateObjects(objects)
            updateDisplayLink()
        }
    }
    private var cameraTransition: MonitorCameraTransition?
    private var orbitRequestID: UUID?
    private var lastOrbitNotification = 0.0
    var onOrbitChanged: ((SpeakerMonitorViewpoint.Orbit, Bool) -> Void)?
    private var frameLink: CADisplayLink?
    private lazy var frameTarget = MonitorDisplayLinkTarget(canvas: self)
    private var dragPosition: NSPoint?
    private var pressedObjectID: String?
    private var objectHoverPoint: NSPoint?
    private var hoveredObjectID: String?
    var onObjectClick: ((String) -> Void)? = nil
    var soloObjectIDs: (() -> Set<String>)? = nil
    var onSpeakerHover: ((String?) -> Void)?
    private var speakerTrackingArea: NSTrackingArea?
    private var hoveredSpeaker: String?
    var sceneInteractionEnabled = true {
        didSet {
            guard sceneInteractionEnabled != oldValue else { return }
            if !sceneInteractionEnabled {
                hoveredSpeaker = nil
                dragPosition = nil
                pressedObjectID = nil
                objectHoverPoint = nil
                updateHoveredObject()
            }
        }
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
            var node: SCNNode? = hit.node
            while let current = node {
                if let name = current.name, speakerNodes[name] === current, !current.isHidden { return name }
                node = current.parent
            }
        }
        return nil
    }

    override func mouseMoved(with event: NSEvent) {
        guard sceneInteractionEnabled, dragPosition == nil else { return }
        let point = convert(event.locationInWindow, from: nil)
        objectHoverPoint = point
        updateHoveredObject()
        let name = speakerName(at: point)
        hoveredSpeaker = name
        onSpeakerHover?(name)
    }

    override func mouseEntered(with event: NSEvent) {
        mouseMoved(with: event)
    }

    override func mouseExited(with event: NSEvent) {
        objectHoverPoint = nil
        updateHoveredObject()
        guard sceneInteractionEnabled else { return }
        hoveredSpeaker = nil
        onSpeakerHover?(nil)
    }
    var highlightedSpeaker: String? = nil {
        didSet {
            if highlightedSpeaker != oldValue { updateSpeakerHighlight() }
        }
    }
    private var cameraNode = SCNNode()
    private let projectionCamera = SCNCamera()
    private var roomHeight: Double { monitorStyle.usesRendererRoom ? Self.rendererRoomHeight : SpeakerRoomGeometry.height }
    private var speakerNodes: [String: SCNNode] = [:]
    private var displayedReferencePlacement = false
    private var displayedSpeakers: SpeakerMonitorLayout?
    private var showsSpeakers = true
    private var objectNodes: [String: SCNNode] = [:]
    private var displayedObjects: [ADMObjectPosition] = []
    private var objectSeekRevision = 0
    private var objectsPreparingSeek = false
    private var seekOrigins: [String: SIMD3<Float>] = [:]
    private var seekStartedAt: TimeInterval?
    private static let seekAnimationDuration = 0.30
    private struct ObjectMotion {
        let origin: SIMD3<Float>
        let target: SIMD3<Float>
        let start: TimeInterval
        func position(at time: TimeInterval) -> SIMD3<Float> {
            let fraction = Float(min(1, max(0, (time - start) / 0.05)))
            return origin + (target - origin) * fraction
        }
    }
    private var objectMotion: [String: ObjectMotion] = [:]
    private var objectMotionTimestamp: TimeInterval?
    private struct ObjectColorKey: Equatable {
        let ordinal: Int
        let muted: Bool
        let signal: Int
    }
    private var objectColorKeys: [String: ObjectColorKey] = [:]
    var showsObjectColors = false {
        didSet {
            guard showsObjectColors != oldValue else { return }
            SCNTransaction.begin()
            SCNTransaction.disableActions = true
            updateObjectColors(force: true)
            SCNTransaction.commit()
            needsDisplay = true
        }
    }
    var showsObjectNumbers = false {
        didSet {
            guard showsObjectNumbers != oldValue else { return }
            SCNTransaction.begin()
            SCNTransaction.disableActions = true
            if showsObjectNumbers {
                updateObjectNumbers()
            } else {
                for node in objectNodes.values {
                    node.childNode(withName: "ADMObjectNumber", recursively: false)?.isHidden = true
                }
            }
            SCNTransaction.commit()
            needsDisplay = true
        }
    }
    private var lastCameraInput: CameraInput?
    private var lastProjectionInput: ProjectionInput?
    private struct ProjectionInput: Equatable {
        let size: CGSize
        let zoom: Double
        let logicScale: Double
        let style: ObjectMonitorStyle
        let logicYaw: Double
        let logicPitch: Double
    }
    private var resizeCameraUpdateScheduled = false
    private var batchesObjectPresentation = false
    private var objectPresentationPending = false

    private struct CameraInput: Equatable {
        let size: CGSize
        let yaw: Double
        let pitch: Double
        let zoom: Double
        let logicScale: Double
    }

    override init(frame: NSRect, options: [String: Any]? = nil) {
        super.init(frame: frame, options: options)
        if frame.width > 0, frame.height > 0 { lastValidCanvasSize = frame.size }
        let scene = SCNScene()
        let background = Self.surfaceColor
        scene.background.contents = background
        backgroundColor = background
        layer?.backgroundColor = background.cgColor
        self.scene = scene
        layer?.masksToBounds = true
        cameraNode.camera = SCNCamera()
        cameraNode.camera?.usesOrthographicProjection = false
        cameraNode.camera?.fieldOfView = 35
        cameraNode.camera?.projectionDirection = .vertical
        cameraNode.camera?.zNear = 0.01
        cameraNode.camera?.zFar = 200
        scene.rootNode.addChildNode(cameraNode)
        pointOfView = cameraNode
        // Keep sphere edges smooth while leaving GPU time for the full room.
        antialiasingMode = .multisampling4X
        preferredFramesPerSecond = 60
        rendersContinuously = false
        allowsCameraControl = false
        buildRoom(in: scene)
        buildHead(in: scene)
        buildObjectLights(in: scene)
        buildSpeakers(in: scene)
        updateRoomAppearance()
        setAccessibilityLabel("3D 对象监视器，可拖动旋转和缩放")
    }

    required init?(coder: NSCoder) { fatalError("Use init(frame:options:)") }

    override var isOpaque: Bool { !transparentSurface }

    override var acceptsFirstResponder: Bool { cameraInteractionEnabled }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateDisplayLink()
    }

    func updateDisplayLink() {
        guard !isExportingPresentation else { stopDisplayLink(); return }
        let needed = dragPosition != nil || (objectsAnimating && objectFrameProvider != nil) || cameraTransition != nil ||
            (!objectsPreparingSeek && (!seekOrigins.isEmpty || !objectMotion.isEmpty))
        guard window != nil, needed else { stopDisplayLink(); return }
        isPlaying = true
        guard frameLink == nil else { return }
        let rate = Float(SpatialAudioRefresh.framesPerSecond)
        preferredFramesPerSecond = Int(rate)
        let link = displayLink(target: frameTarget, selector: #selector(MonitorDisplayLinkTarget.tick(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: rate, maximum: rate, preferred: rate)
        link.add(to: .main, forMode: .common)
        frameLink = link
    }

    func stopDisplayLink() {
        frameLink?.invalidate()
        frameLink = nil
        isPlaying = false
    }

    func displayFrame(at timestamp: TimeInterval) {
        guard !isExportingPresentation else { return }
        SCNTransaction.begin()
        SCNTransaction.disableActions = true
        batchesObjectPresentation = true
        if let transition = cameraTransition {
            let sample = transition.sample
            yaw = sample.orbit.yaw; pitch = sample.orbit.pitch; zoom = sample.orbit.zoom
            if sample.finished {
                cameraNode.removeAction(forKey: "monitorOrbit")
                cameraTransition = nil
            }
            updateCamera()
            if sample.finished || timestamp - lastOrbitNotification >= 0.1 {
                lastOrbitNotification = timestamp
                onOrbitChanged?(sample.orbit, sample.finished)
            }
        }
        if dragPosition != nil { updateCamera() }
        if let objectFrameProvider { updateObjects(objectFrameProvider(), at: timestamp) }
        else if !seekOrigins.isEmpty || !objectMotion.isEmpty { updateObjects(displayedObjects, at: timestamp) }
        batchesObjectPresentation = false
        if objectPresentationPending {
            objectPresentationPending = false
            updateObjectLayers()
            updateObjectNumbers()
        }
        SCNTransaction.commit()
        updateDisplayLink()
    }

    private func objectID(at point: NSPoint) -> String? {
        let hits = hitTest(point, options: [.categoryBitMask: 4,
                                            .searchMode: SCNHitTestSearchMode.all.rawValue,
                                            .ignoreHiddenNodes: true])
        for hit in hits where hit.node.name == "ADMObjectSphere" && !hit.node.isHidden {
            if let id = objectNodes.first(where: { $0.value === hit.node.parent })?.key { return id }
        }
        return nil
    }

    private func updateHoveredObject() {
        let candidate = objectHoverPoint.flatMap { point in
            sceneInteractionEnabled && onObjectClick != nil && bounds.contains(point)
                ? objectID(at: point) : nil
        }
        guard candidate != hoveredObjectID else { return }
        let previous = hoveredObjectID
        hoveredObjectID = candidate
        let selectedIDs = soloObjectIDs?() ?? []
        SCNTransaction.begin()
        SCNTransaction.disableActions = true
        for id in [previous, candidate].compactMap({ $0 }) {
            if let marker = objectNodes[id]?.childNode(withName: "ADMObjectSphere", recursively: false) {
                updateObjectEmission(marker, id: id, isSolo: selectedIDs.contains(id))
            }
        }
        SCNTransaction.commit()
        needsDisplay = true
    }

    private func updateObjectEmission(_ marker: SCNNode, id: String, isSolo: Bool) {
        let color: NSColor
        if id == hoveredObjectID {
            color = isSolo ? .systemYellow : .white
        } else {
            color = isSolo ? .systemYellow.withAlphaComponent(0.65) : .clear
        }
        marker.geometry?.firstMaterial?.emission.contents = color
    }

    override func mouseDown(with event: NSEvent) {
        guard sceneInteractionEnabled else { return }
        let point = convert(event.locationInWindow, from: nil)
        pressedObjectID = onObjectClick == nil ? nil : objectID(at: point)
        guard cameraInteractionEnabled else { return }
        hoveredSpeaker = nil
        onSpeakerHover?(nil)
        cancelOrbitTransition()
        dragPosition = convert(event.locationInWindow, from: nil)
        onOrbitChanged?(SpeakerMonitorViewpoint.Orbit(yaw: yaw, pitch: pitch, zoom: zoom), true)
        onInteractionBegan?()
        window?.makeFirstResponder(self)
        updateDisplayLink()
    }

    override func mouseDragged(with event: NSEvent) {
        objectHoverPoint = nil
        updateHoveredObject()
        pressedObjectID = nil
        guard cameraInteractionEnabled else { return }
        let point = convert(event.locationInWindow, from: nil)
        if let previous = dragPosition {
            yaw -= Double(point.x - previous.x) * 0.008
            pitch += Double(previous.y - point.y) * 0.006
            onOrbitChanged?(SpeakerMonitorViewpoint.Orbit(yaw: yaw, pitch: pitch, zoom: zoom), false)
        }
        dragPosition = point
        // Apply every mouse event immediately, as the 360RA monitor does.
        // Waiting for the next main-run-loop display callback adds drag latency.
        updateCamera()
    }

    override func mouseUp(with event: NSEvent) {
        defer {
            if sceneInteractionEnabled {
                objectHoverPoint = convert(event.locationInWindow, from: nil)
                updateHoveredObject()
            }
        }
        let clickedID = pressedObjectID
        pressedObjectID = nil
        if sceneInteractionEnabled, let clickedID, bounds.contains(convert(event.locationInWindow, from: nil)) {
            onObjectClick?(clickedID)
            if let objectFrameProvider { updateObjects(objectFrameProvider()) }
        }
        guard cameraInteractionEnabled else { return }
        dragPosition = nil
        updateCamera()
        onOrbitChanged?(SpeakerMonitorViewpoint.Orbit(yaw: yaw, pitch: pitch, zoom: zoom), true)
        updateDisplayLink()
    }

    func synchronizeOrbit(yaw: Double, pitch: Double, zoom: Double, animating: Bool) {
        // SwiftUI angle labels intentionally lag the native camera by up to
        // 100 ms. Never feed that sampled value back into an active drag/tween.
        guard dragPosition == nil, cameraTransition == nil, !animating else { return }
        self.yaw = yaw; self.pitch = pitch; self.zoom = zoom
    }

    func updateOrbitTransition(_ request: SpeakerMonitorViewpoint.Transition?) {
        guard request?.id != orbitRequestID else { return }
        cancelOrbitTransition()
        orbitRequestID = request?.id
        guard let request else { return }
        updateCamera()
        let transition = MonitorCameraTransition(start: .init(yaw: yaw, pitch: pitch, zoom: zoom),
            request: request,
            distance: monitorStyle.usesRendererRoom ? Self.rendererRoomCameraDistance : logicCameraDistance,
            height: monitorStyle.usesRendererRoom ? roomHeight / 2 : logicCameraTargetHeight,
            tracksLogicCalibration: monitorStyle == .logicPro)
        cameraTransition = transition
        cameraNode.runAction(transition.action(), forKey: "monitorOrbit")
        updateDisplayLink()
    }

    private func cancelOrbitTransition() {
        guard let transition = cameraTransition else { return }
        let orbit = transition.sample.orbit
        cameraNode.removeAction(forKey: "monitorOrbit")
        cameraTransition = nil
        yaw = orbit.yaw; pitch = orbit.pitch; zoom = orbit.zoom
        lastCameraInput = nil
        updateCamera()
    }

    override func magnify(with event: NSEvent) {
        guard cameraInteractionEnabled, let onZoom else { return }
        onInteractionBegan?()
        onZoom(max(0.1, 1 + Double(event.magnification)))
    }

    override func scrollWheel(with event: NSEvent) {
        guard cameraInteractionEnabled, let onZoom else { return }
        onInteractionBegan?()
        onZoom(exp(Double(event.scrollingDeltaY) * 0.015))
    }

    override func keyDown(with event: NSEvent) {
        guard cameraInteractionEnabled else { super.keyDown(with: event); return }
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
        if newSize.width > 0, newSize.height > 0 { lastValidCanvasSize = newSize }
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
        let size = presentationSize
        guard size.width > 0, size.height > 0 else { return }
        if exportCameraLocked {
            let overhead = pitch > 70.0 * .pi / 180
            scene?.rootNode.childNode(withName: "roomCeiling", recursively: false)?.isHidden = overhead
            scene?.rootNode.childNode(withName: "roomCeilingExterior", recursively: false)?.isHidden = overhead
            updateRoomEdgeVisibility()
            updateObjectPresentation()
            needsDisplay = true
            return
        }
        let input = CameraInput(size: size, yaw: yaw, pitch: pitch, zoom: zoom, logicScale: logicScale)
        guard input != lastCameraInput else { return }
        lastCameraInput = input
        SCNTransaction.begin()
        SCNTransaction.disableActions = true
        let projectionInput = ProjectionInput(size: size, zoom: zoom, logicScale: logicScale, style: monitorStyle,
            logicYaw: monitorStyle == .logicPro ? yaw : 0, logicPitch: monitorStyle == .logicPro ? pitch : 0)
        if lastProjectionInput != projectionInput {
            configureProjection()
            lastProjectionInput = projectionInput
        }
        let targetHeight = monitorStyle.usesRendererRoom ? roomHeight / 2 : logicCameraTargetHeight
        let distance = monitorStyle.usesRendererRoom ? Self.rendererRoomCameraDistance : logicCameraDistance
        if cameraTransition == nil {
            MonitorCameraTransition.placeCamera(cameraNode, orbit: .init(yaw: yaw, pitch: pitch, zoom: zoom),
                                                distance: distance, height: targetHeight)
        }
        // An overhead monitor looks into the room. Hide the ceiling before
        // cloning the scene for export so the floor and Object positions remain
        // visible in the top-view movie.
        let overhead = pitch > 70.0 * .pi / 180
        scene?.rootNode.childNode(withName: "roomCeiling", recursively: false)?.isHidden = overhead
        scene?.rootNode.childNode(withName: "roomCeilingExterior", recursively: false)?.isHidden = overhead
        updateRoomEdgeVisibility()
        updateObjectPresentation()
        SCNTransaction.commit()
        // SceneKit presents the completed transaction on its next render pass.
        if !inLiveResize { needsDisplay = true }
    }

    func prepareExportViewpoint(_ orbit: SpeakerMonitorViewpoint.Orbit) {
        cancelOrbitTransition()
        dragPosition = nil
        synchronizeOrbit(yaw: orbit.yaw, pitch: orbit.pitch, zoom: orbit.zoom, animating: false)
        lastCameraInput = nil
        // Freeze the camera for per-frame worker updates, but a requested
        // export viewpoint must still move it once. Unlock for this call so
        // updateCamera actually places the camera at the requested orbit.
        let wasCameraLocked = exportCameraLocked
        exportCameraLocked = false
        updateCamera()
        exportCameraLocked = wasCameraLocked
        SCNTransaction.begin()
        SCNTransaction.disableActions = true
        configureProjection(calibratingFor: orbit)
        SCNTransaction.commit()
        SCNTransaction.flush()
        let logger = Logger(subsystem: "com.xiaoliya.spatools", category: "MonitorVideoExport")
        logger.info("Prepared export camera yaw=\(orbit.yaw, privacy: .public) pitch=\(orbit.pitch, privacy: .public) zoom=\(orbit.zoom, privacy: .public) position=(\(self.cameraNode.position.x, privacy: .public), \(self.cameraNode.position.y, privacy: .public), \(self.cameraNode.position.z, privacy: .public))")
    }

    /// Logic fits its calibrated room at each orbit; Dolby retains its fixed
    /// reference lens unless export explicitly requests a fitted viewpoint.
    private func configureProjection(calibratingFor requestedOrbit: SpeakerMonitorViewpoint.Orbit? = nil) {
        if monitorStyle == .logicPro {
            configureLogicProjection(orbit: requestedOrbit ?? .init(yaw: yaw, pitch: pitch, zoom: zoom))
            return
        }
        let size = presentationSize
        let aspect = Double(size.width / size.height)
        let targetHeight = monitorStyle.usesRendererRoom ? roomHeight / 2 : logicCameraTargetHeight
        let verticalScale = monitorStyle.usesRendererRoom ? 1 : SpeakerMonitorViewpoint.logicVerticalScale(pitch: pitch)
        let verticalExtent = max(targetHeight, roomHeight - targetHeight)
        let radius = sqrt(roomHalfWidth * roomHalfWidth + roomHalfDepth * roomHalfDepth + verticalExtent * verticalExtent)
            + (monitorStyle.usesRendererRoom ? Self.objectRadius(for: monitorStyle) : 0)
        // The live monitor keeps one conservative lens for its default angle.
        // Exports can request a side orbit, where the room's projected width is
        // much smaller than its 3D diagonal. Fit the actual projected corners so
        // rear/left/right videos use the canvas instead of shrinking into it.
        let distance = monitorStyle.usesRendererRoom ? Self.rendererRoomCameraDistance : logicCameraDistance
        let fieldOfView: Double
        if let requestedOrbit {
            let reference = SCNNode()
            MonitorCameraTransition.placeCamera(reference, orbit: requestedOrbit,
                                                distance: distance, height: targetHeight)
            let worldToCamera = simd_inverse(reference.simdWorldTransform)
            let objectMargin = Self.objectRadius(for: monitorStyle) * 1.8
            let fittedHalfWidth = roomHalfWidth + objectMargin
            let fittedHalfDepth = roomHalfDepth + objectMargin
            let fittedBottom = -objectMargin
            let fittedTop = roomHeight + objectMargin
            var horizontalHalfAngle = 0.0
            var verticalHalfAngle = 0.0
            for x in [-fittedHalfWidth, fittedHalfWidth] {
                for y in [fittedBottom, fittedTop] {
                    for z in [-fittedHalfDepth, fittedHalfDepth] {
                        let point = worldToCamera * SIMD4<Float>(Float(x), Float(y), Float(z), 1)
                        let depth = max(0.01, Double(-point.z))
                        horizontalHalfAngle = max(horizontalHalfAngle,
                            atan2(abs(Double(point.x)), depth))
                        verticalHalfAngle = max(verticalHalfAngle,
                            atan2(abs(Double(point.y)), depth))
                    }
                }
            }
            let horizontalAsVertical = atan(tan(horizontalHalfAngle) / max(0.1, aspect))
            // Leave room for boundary objects and their labels, which can sit
            // just outside the wall corners in the monitor layout.
            let halfAngle = min(1.2, max(0.08, max(verticalHalfAngle, horizontalAsVertical) * 1.20))
            fieldOfView = 2 * halfAngle * 180 / .pi
        } else {
            let fitHalfAngle = asin(min(0.95, radius * 1.01 / (distance * zoom)))
            fieldOfView = 2 * atan(tan(fitHalfAngle) / min(1, aspect)) * 180 / .pi
        }
        // Generate a fresh native perspective matrix so a style switch cannot
        // reuse the previous style's custom lens. Correction applies only to Logic.
        projectionCamera.fieldOfView = fieldOfView
        projectionCamera.zNear = cameraNode.camera?.zNear ?? 0.01
        projectionCamera.zFar = cameraNode.camera?.zFar ?? 200
        var projection = simd_float4x4(projectionCamera.projectionTransform(withViewportSize: size))
        projection.columns.1.y *= Float(verticalScale)
        cameraNode.camera?.fieldOfView = 2 * atan(tan(fieldOfView * .pi / 360) / verticalScale) * 180 / .pi
        // Calibrate the lens shift at the reference angle, then keep the orbit
        // pivot fixed on screen. Re-centering every frame makes rotation translate.
        // An off-axis lens shift translates the image without changing the
        // calibrated perspective, edge slopes, or relative edge lengths.
        let referenceOrbit = requestedOrbit ?? SpeakerMonitorViewpoint.anglePreset(for: monitorStyle)
        let reference = SCNNode()
        MonitorCameraTransition.placeCamera(reference, orbit: referenceOrbit, distance: distance, height: targetHeight)
        let worldToClip = projection * simd_inverse(reference.simdWorldTransform)
        var minimum = SIMD2<Float>(repeating: .greatestFiniteMagnitude)
        var maximum = SIMD2<Float>(repeating: -.greatestFiniteMagnitude)
        for x in [-roomHalfWidth, roomHalfWidth] {
            for y in [0.0, roomHeight] {
                for z in [-roomHalfDepth, roomHalfDepth] {
                    let clip = worldToClip * SIMD4<Float>(Float(x), Float(y), Float(z), 1)
                    let point = SIMD2(clip.x, clip.y) / clip.w
                    minimum = simd_min(minimum, point)
                    maximum = simd_max(maximum, point)
                }
            }
        }
        let center = (minimum + maximum) / 2
        projection.columns.2.x += center.x
        projection.columns.2.y += center.y
        if monitorStyle.usesRendererRoom {
            // Translate the complete projection and its orbit pivot together.
            // Use points so both Dolby styles move by the same amount on resize.
            projection.columns.2.y += Float(2 * 22 / size.height)
        } else {
            projection.columns.2.y += Float(2 * 4 / size.height)
        }
        cameraNode.camera?.projectionTransform = SCNMatrix4(projection)
    }

    /// Keep one projection calibrated to the default Logic angle. Orbit changes
    /// move only the camera; zoom changes come exclusively from the zoom control.
    private func configureLogicProjection(orbit: SpeakerMonitorViewpoint.Orbit) {
        let size = presentationSize
        let reference = SCNNode()
        let calibrationOrbit = SpeakerMonitorViewpoint.anglePreset(for: .logicPro)
        MonitorCameraTransition.placeCamera(reference, orbit: calibrationOrbit,
            distance: SpeakerMonitorViewpoint.logicDistance(pitch: calibrationOrbit.pitch),
            height: SpeakerMonitorViewpoint.logicTargetHeight(pitch: calibrationOrbit.pitch))
        let worldToCamera = simd_inverse(reference.simdWorldTransform)
        let verticalScale = SpeakerMonitorViewpoint.logicVerticalScale(pitch: calibrationOrbit.pitch)
        var minimum = SIMD2<Float>(repeating: .greatestFiniteMagnitude)
        var maximum = SIMD2<Float>(repeating: -.greatestFiniteMagnitude)
        for x in [-2.0, 2] { for y in [0.0, roomHeight] { for z in [-2.0, 2] {
            let p = worldToCamera * SIMD4<Float>(Float(x), Float(y), Float(z), 1)
            let projected = SIMD2(p.x, p.y * Float(verticalScale)) / -p.z
            minimum = simd_min(minimum, projected)
            maximum = simd_max(maximum, projected)
        } } }
        let span = maximum - minimum
        let focal = min(Float(size.width) * 0.88 / span.x, Float(size.height) * 0.88 / span.y)
            * Float(logicScale * orbit.zoom)
        let center = (minimum + maximum) / 2
        projectionCamera.zNear = 0.01
        projectionCamera.zFar = 200
        var projection = simd_float4x4(projectionCamera.projectionTransform(withViewportSize: size))
        projection.columns.0.x = 2 * focal / Float(size.width)
        projection.columns.1.y = 2 * focal * Float(verticalScale) / Float(size.height)
        projection.columns.2.x = 2 * focal * center.x / Float(size.width)
        projection.columns.2.y = 2 * focal * center.y / Float(size.height)
        cameraNode.camera?.fieldOfView = 2 * atan(Double(size.height) / (2 * Double(focal) * verticalScale)) * 180 / .pi
        cameraNode.camera?.projectionTransform = SCNMatrix4(projection)
    }

    private func buildRoom(in scene: SCNScene) {
        let existingNodes = Set(scene.rootNode.childNodes.map(ObjectIdentifier.init))
        // Keep independent, cached screen illumination on each interior face.
        let floorMaterial = roomMaterial(columns: 4, height: 4, showGrid: false)
        roomMaterials.append((floorMaterial, .floor))
        floorMaterial.writesToDepthBuffer = false
        // Render the floor as a solid top surface. Back-face culling prevents it
        // from covering the head when the camera is below the floor plane.
        floorMaterial.isDoubleSided = false
        floorMaterial.cullMode = .back
        let floor = plane(width: 4, height: 4, material: floorMaterial)
        floor.categoryBitMask = 8
        floor.name = "roomFloor"
        floor.renderingOrder = -20
        floor.eulerAngles.x = -.pi / 2
        scene.rootNode.addChildNode(floor)
        cacheRendererIllumination(for: floor, width: 4, height: 4, inwardNormal: SIMD3(0, 1, 0))

        // Real cylinders retain their thickness at grazing angles. A thin
        // transparent texture was filtered away when viewed from above.
        let gridMaterial = SCNMaterial()
        gridMaterial.lightingModel = .constant
        gridMaterial.readsFromDepthBuffer = true
        gridMaterial.writesToDepthBuffer = false
        gridMaterial.shaderModifiers = nil
        configureAppearance(gridMaterial,
                            light: NSColor(calibratedRed: 0.53, green: 0.61, blue: 0.68, alpha: 1),
                            dark: NSColor(srgbRed: 61.0 / 255, green: 86.0 / 255, blue: 109.0 / 255, alpha: 1))
        let grid = SCNNode()
        grid.name = "roomFloorGrid"
        for boundary in SpeakerRoomGeometry.horizontalBoundaries where abs(boundary) < 2 {
            let coordinate = Float(boundary)
            addEdge(from: SIMD3(coordinate, 0, -2), to: SIMD3(coordinate, 0, 2),
                    material: gridMaterial, in: scene, parent: grid)
            addEdge(from: SIMD3(-2, 0, coordinate), to: SIMD3(2, 0, coordinate),
                    material: gridMaterial, in: scene, parent: grid)
        }
        scene.rootNode.addChildNode(grid)
        let wallSpecifications: [(String, Double, Double, Double)] = [
            ("roomRearWall", 0, 2, 0), ("roomRightWall", 2, 0, .pi / 2),
            ("roomFrontWall", 0, -2, .pi), ("roomLeftWall", -2, 0, -.pi / 2)
        ]
        var frontWall: SCNNode?
        for (name, x, z, angle) in wallSpecifications {
            let wallMaterial = roomMaterial(columns: 4, height: roomHeight, showGrid: false)
            roomMaterials.append((wallMaterial, name == "roomFrontWall" ? .frontWall : .surface))
            wallMaterial.writesToDepthBuffer = false
            // Cull the near exterior wall to keep the room interior visible.
            wallMaterial.cullMode = .front
            let wall = plane(width: 4, height: roomHeight, material: wallMaterial)
            wall.name = name
            wall.categoryBitMask = 8
            wall.position = SCNVector3(x, roomHeight / 2, z)
            wall.eulerAngles.y = CGFloat(angle)
            scene.rootNode.addChildNode(wall)
            let normal = wall.simdTransform.columns.2
            let inward = -simd_normalize(SIMD3<Float>(normal.x, normal.y, normal.z))
            cacheRendererIllumination(for: wall, width: 4, height: roomHeight, inwardNormal: inward)
            if name == "roomFrontWall" { frontWall = wall }
        }
        if let frontWall { addRendererScreen(to: frontWall) }
        // The underside matches the solid interior walls at eye level. The exterior
        // stays translucent so the floor remains visible from the overhead view.
        // Opposite cull modes select one side each, avoiding overlapping coplanar fills.
        let ceilingMaterial = roomMaterial(columns: 4, height: 4, showGrid: false)
        roomMaterials.append((ceilingMaterial, .surface))
        ceilingMaterial.writesToDepthBuffer = false
        ceilingMaterial.cullMode = .front
        let ceiling = plane(width: 4, height: 4, material: ceilingMaterial)
        ceiling.categoryBitMask = 8
        ceiling.name = "roomCeiling"
        ceiling.position.y = CGFloat(roomHeight)
        ceiling.eulerAngles.x = -.pi / 2
        let exteriorMaterial = roomMaterial(columns: 4, height: 4, showGrid: false)
        roomMaterials.append((exteriorMaterial, .ceilingExterior))
        exteriorMaterial.transparency = 0.20
        exteriorMaterial.writesToDepthBuffer = false
        let exterior = plane(width: 4, height: 4, material: exteriorMaterial)
        exterior.categoryBitMask = 8
        exterior.name = "roomCeilingExterior"
        exterior.renderingOrder = 10
        ceiling.addChildNode(exterior)
        scene.rootNode.addChildNode(ceiling)
        cacheRendererIllumination(for: ceiling, width: 4, height: 4, inwardNormal: SIMD3(0, -1, 0))
        rendererIlluminationTextures[ObjectIdentifier(exteriorMaterial)] = rendererIlluminationTextures[ObjectIdentifier(ceilingMaterial)]
        let edgeMaterial = SCNMaterial()
        roomMaterials.append((edgeMaterial, .edge))
        edgeMaterial.lightingModel = .constant
        edgeMaterial.writesToDepthBuffer = false
        configureAppearance(edgeMaterial,
                            light: Self.lightEdgeColor,
                            dark: Self.darkEdgeColor)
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
        roomTransforms = scene.rootNode.childNodes.filter { !existingNodes.contains(ObjectIdentifier($0)) }
            .map { ($0, $0.simdTransform) }
    }

    private func addRendererScreen(to frontWall: SCNNode) {
        let screenGroup = SCNNode()
        screenGroup.name = "rendererScreenGroup"
        // Screen center is matched to the red overlay: slightly left of center
        // and almost at the room's mid-height, viewed from the room interior.
        // Keep the screen flush with the wall. A depth offset introduces
        // visible parallax in the top and side views. Rendering order separates
        // these surfaces, so moving the screen into the room is unnecessary.
        screenGroup.position = SCNVector3(0.01626, 0.01234, 0)
        frontWall.addChildNode(screenGroup)

        let screenMaterial = SCNMaterial()
        screenMaterial.lightingModel = .constant
        screenMaterial.cullMode = .front
        let lightScreenColor = NSColor(srgbRed: 0xF7 / 255, green: 0xF7 / 255,
                                       blue: 0xF9 / 255, alpha: 1)
        let darkScreenColor = rendererScreenTexture()
        configureAppearance(screenMaterial, light: lightScreenColor, dark: darkScreenColor)
        screenMaterial.emission.contents = NSColor.black
        screenMaterial.transparency = 1
        // The screen is a room surface, never an object occluder. Objects draw
        // later and still depth-test against the listener's opaque geometry.
        screenMaterial.writesToDepthBuffer = false
        // The room transform scales X by 3/4 and height by 2/2.5. These local
        // Match the red reference rectangle's 1.475 × 0.873 room-space bounds.
        let screen = plane(width: 1.47462 / 0.75, height: 0.87293 / 0.8, material: screenMaterial)
        screen.name = "rendererScreen"
        screen.renderingOrder = 12
        screen.categoryBitMask = 8
        screenGroup.addChildNode(screen)
        // Render the exterior independently: 10% opaque when viewed from
        // the front, while the room-facing side keeps the specified gray.
        let exteriorMaterial = screenMaterial.copy() as! SCNMaterial
        configureAppearance(exteriorMaterial, light: lightScreenColor, dark: darkScreenColor)
        exteriorMaterial.cullMode = .back
        exteriorMaterial.transparency = 0.10
        let exterior = plane(width: 1.47462 / 0.75, height: 0.87293 / 0.8, material: exteriorMaterial)
        exterior.name = "rendererScreenExterior"
        exterior.renderingOrder = 12
        exterior.categoryBitMask = 8
        screenGroup.addChildNode(exterior)
        rendererScreen = screenGroup
        screenGroup.isHidden = true
    }

    private func rendererScreenTexture() -> NSImage {
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 128, pixelsHigh: 128,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        let bytes = bitmap.bitmapData!
        for row in 0..<128 {
            for column in 0..<128 {
                // A restrained luminance ramp gives the matte screen the same
                // soft falloff as the adjacent walls, without a luminous border.
                let u = Double(column) / 127
                let v = Double(row) / 127
                // The interior is the back face of this plane, so its U axis
                // runs from the viewer's right to left.
                let luminance = 0.585 - 0.09 * (1 - u) - 0.02 * v
                let offset = row * bitmap.bytesPerRow + column * 4
                bytes[offset] = UInt8(luminance * 255)
                bytes[offset + 1] = UInt8(luminance * 255)
                bytes[offset + 2] = UInt8((luminance + 0.008) * 255)
                bytes[offset + 3] = 255
            }
        }
        let image = NSImage(size: NSSize(width: 128, height: 128))
        image.addRepresentation(bitmap)
        return image
    }

    /// Bake a soft rectangular emitter once, in room coordinates. Reusing these
    /// small textures gives every view the same front-to-rear light falloff,
    /// without per-frame lighting/shadow passes or changes to object materials.
    private func cacheRendererIllumination(for node: SCNNode, width: Double, height: Double,
                                           inwardNormal: SIMD3<Float>) {
        func makeBitmap() -> NSBitmapImageRep? {
            NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 128, pixelsHigh: 128,
                             bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                             isPlanar: false, colorSpaceName: .deviceRGB,
                             bytesPerRow: 0, bitsPerPixel: 0)
        }
        guard let material = node.geometry?.firstMaterial,
              let bitmap = makeBitmap(), let lightBitmap = makeBitmap(),
              let bytes = bitmap.bitmapData, let lightBytes = lightBitmap.bitmapData else { return }
        for row in 0..<128 {
            for column in 0..<128 {
                let local = SIMD4<Float>((Float(column) / 127 - 0.5) * Float(width),
                                         (0.5 - Float(row) / 127) * Float(height), 0, 1)
                let original = node.simdWorldTransform * local
                let point = SIMD3<Float>(original.x * 0.75, original.y * 0.8, original.z)
                var illumination: Float = 0
                for sx: Float in [-0.6, 0, 0.6] {
                    for sy: Float in [-0.32, 0, 0.32] {
                        let delta = SIMD3<Float>(sx - 0.0122, 1.00987 + sy, -1.94) - point
                        let distanceSquared = max(0.01, simd_length_squared(delta))
                        let direction = delta / sqrt(distanceSquared)
                        // The front emitter radiates into the room (+Z), not back
                        // onto its mounting wall, where discrete samples formed stripes.
                        let emission = max(0, -direction.z)
                        illumination += max(0, simd_dot(inwardNormal, direction)) * emission /
                            (1 + distanceSquared * 0.5)
                    }
                }
                // A broad diffuse pool spans adjacent faces without seams. Its
                // longitudinal falloff keeps the rear floor charcoal rather
                // than lifting the entire room to the screen-wall brightness.
                let lightOffset = (point - SIMD3<Float>(-0.28, 0.93, -1.14))
                    / SIMD3<Float>(3.11, 2.28, 1.72)
                let floorBounce: Float = inwardNormal.y > 0.5
                    ? 0.055 * exp(-pow((point.z + 1.55) / 0.8, 2)) : 0
                let rearBounce: Float = inwardNormal.z < -0.5 ? 0.045 : 0
                // Match the Dolby reference's charcoal room and soft grey falloff.
                let brightness = 0.175 + 0.197 * exp(-simd_length_squared(lightOffset))
                    + floorBounce + rearBounce
                let offset = row * bitmap.bytesPerRow + column * 4
                bytes[offset] = UInt8(brightness * 255)
                bytes[offset + 1] = UInt8(brightness * 255)
                bytes[offset + 2] = UInt8(min(1, brightness + 0.018) * 255)
                bytes[offset + 3] = 255
                // Retain the same emitter and falloff, with a pale grey base in light mode.
                let lightBrightness = min(0.94, 0.73 + illumination / 9 * 0.26)
                let lightPixelOffset = row * lightBitmap.bytesPerRow + column * 4
                lightBytes[lightPixelOffset] = UInt8(lightBrightness * 255)
                lightBytes[lightPixelOffset + 1] = UInt8(lightBrightness * 255)
                lightBytes[lightPixelOffset + 2] = UInt8(min(1, lightBrightness * 1.015) * 255)
                lightBytes[lightPixelOffset + 3] = 255
            }
        }
        let image = NSImage(size: NSSize(width: 128, height: 128))
        image.addRepresentation(bitmap)
        let lightImage = NSImage(size: NSSize(width: 128, height: 128))
        lightImage.addRepresentation(lightBitmap)
        rendererIlluminationTextures[ObjectIdentifier(material)] = RoomIllumination(light: lightImage, dark: image)
    }

    private func updateRoomEdgeVisibility() {
        guard !roomFrameEdges.isEmpty else { return }
        guard monitorStyle.usesRendererRoom else {
            for edge in roomFrameEdges { edge.opacity = 1 }
            return
        }
        let cameraPosition = cameraNode.simdWorldPosition
        let roomCenter = SIMD3<Float>(0, Float(roomHeight / 2), 0)
        let viewOutward = simd_normalize(cameraPosition - roomCenter)
        let depths = roomFrameEdges.map { simd_dot($0.simdWorldPosition - roomCenter, viewOutward) }
        let minimumDepth = depths.min() ?? 0
        let maximumDepth = depths.max() ?? 1
        let span = max(0.001, maximumDepth - minimumDepth)
        for (edge, depth) in zip(roomFrameEdges, depths) {
            let normalizedDepth = min(1, max(0, (depth - minimumDepth) / span))
            edge.opacity = CGFloat(0.24 + pow(1 - normalizedDepth, 1.5) * 0.66)
        }
    }

    private func buildHead(in scene: SCNScene) {
        guard let url = Bundle.main.url(forResource: "FBHead", withExtension: "obj"),
              let imported = try? SCNScene(url: url, options: [.checkConsistency: true]) else {
            return
        }

        let head = SCNNode()
        head.name = "FBHead"
        // Monitor coordinates are -100...100; y = +15 maps to the room's upper side.
        head.position = SCNVector3(0, roomHeight * 15 / 100, 0)
        head.scale = SCNVector3(0.224, 0.224, 0.224)
        head.eulerAngles.y = .pi
        let material = SCNMaterial()
        material.lightingModel = .lambert
        material.isDoubleSided = true
        configureAppearance(material,
                            light: Self.lightEdgeColor,
                            dark: Self.darkEdgeColor)
        imported.rootNode.enumerateChildNodes { node, _ in
            node.categoryBitMask = 2
            if let geometry = node.geometry {
                geometry.materials = [material]
            }
        }
        originalListenerNodes = imported.rootNode.childNodes
        for node in originalListenerNodes { head.addChildNode(node) }
        if let listenerURL = Bundle.main.url(forResource: "LogicListener", withExtension: "obj"),
           let listener = try? SCNScene(url: listenerURL, options: [.checkConsistency: true]) {
            listener.rootNode.enumerateChildNodes { node, _ in
                node.categoryBitMask = 2
                node.geometry?.materials = [material]
            }
            logicListenerNodes = listener.rootNode.childNodes
            for node in logicListenerNodes {
                node.scale = SCNVector3(0.216 / 0.224, 0.216 / 0.224, 0.216 / 0.224)
                head.addChildNode(node)
            }
        }
        headMaterial = material

        scene.rootNode.addChildNode(head)

        // Dedicated lights reveal the head's contours without changing the room materials.
        let ambient = SCNNode()
        ambient.name = "headAmbientLight"
        ambient.light = SCNLight()
        ambient.light?.type = .ambient
        ambient.light?.intensity = 350
        ambient.light?.categoryBitMask = 2
        scene.rootNode.addChildNode(ambient)
        let key = SCNNode()
        key.name = "headKeyLight"
        key.light = SCNLight()
        key.light?.type = .directional
        key.light?.intensity = 850
        key.light?.categoryBitMask = 2
        key.eulerAngles = SCNVector3(-0.6, -0.7, 0)
        scene.rootNode.addChildNode(key)
    }

    func updateSpeakers(_ layout: SpeakerMonitorLayout, visible: Bool = true) {
        guard displayedSpeakers != layout || showsSpeakers != visible else { return }
        displayedSpeakers = layout
        showsSpeakers = visible
        if let scene { buildSpeakers(in: scene, speakers: layout.configuredSpeakers) }
        let names = Set(layout.visibleSpeakers.map(\.name))
        SCNTransaction.begin()
        SCNTransaction.disableActions = true
        for (name, node) in speakerNodes { node.isHidden = !visible || !names.contains(name) }
        if layout.usesReferencePlacement || displayedReferencePlacement {
            for speaker in layout.configuredSpeakers {
                let p = speaker.position
                let z = monitorStyle == .logicPro && abs(p.z) < 0.001 ? 15.0 : p.z
                speakerNodes[speaker.name]?.position = SCNVector3(p.x / 100 * roomHalfWidth,
                    monitorStyle.roomZ(z / 100) * roomHeight, -p.y / 100 * 2)
            }
        }
        displayedReferencePlacement = layout.usesReferencePlacement
        SCNTransaction.commit()
        updateSpeakerHighlight()
        setAccessibilityValue("\(layout.groundCount).\(layout.lfeCount).\(layout.topCount)，显示 \(names.count) 个扬声器")
        needsDisplay = true
    }

    func updateObjectSeek(revision: Int, preparing: Bool) {
        if revision != objectSeekRevision {
            objectMotion.removeAll()
            objectMotionTimestamp = nil
            objectSeekRevision = revision
            seekOrigins = !smoothsObjectMotion || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? [:] :
                objectNodes.mapValues(\.simdPosition)
            seekStartedAt = nil
        }
        objectsPreparingSeek = preparing
    }

    /// Switch the live monitor canvas to deterministic, exporter-owned frames.
    /// A seek can leave the SwiftUI canvas in `preparing` state; in that state
    /// normal monitor updates are intentionally deferred, but export frames
    /// must be accepted immediately.
    func beginExportPresentation() {
        isExportingPresentation = true
        stopDisplayLink()
        objectFrameProvider = nil
        objectsAnimating = false
        objectsPreparingSeek = false
        seekOrigins.removeAll()
        seekStartedAt = nil
        objectMotion.removeAll()
        objectMotionTimestamp = nil
    }

    @MainActor func captureExportFrame(
                                                       pixelBufferPool: CVPixelBufferPool?,
                                                       width: Int, height: Int) -> CVPixelBuffer? {
        var pixel: CVPixelBuffer?
        let status: CVReturn
        if let pixelBufferPool {
            status = CVPixelBufferPoolCreatePixelBuffer(nil, pixelBufferPool, &pixel)
        } else {
            status = CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, nil, &pixel)
        }
        guard status == kCVReturnSuccess, let pixel else { return nil }
        SCNTransaction.flush()
        guard let image = snapshot().cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        CVPixelBufferLockBaseAddress(pixel, [])
        defer { CVPixelBufferUnlockBaseAddress(pixel, []) }
        guard let base = CVPixelBufferGetBaseAddress(pixel),
              let context = CGContext(data: base, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: CVPixelBufferGetBytesPerRow(pixel),
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue |
                                          CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        context.setFillColor(backgroundColor.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return pixel
    }

    func endExportPresentation() {
        setExportViewport(nil)
        isExportingPresentation = false
        updateDisplayLink()
    }

    func setExportViewport(_ size: CGSize?) {
        exportViewport = size
        lastCameraInput = nil
        lastProjectionInput = nil
        let wasCameraLocked = exportCameraLocked
        // The camera pose comes from the playback page, but the projection
        // matrix must be rebuilt for the video's actual viewport. Reusing a
        // matrix calibrated for the window aspect compresses the room vertically.
        exportCameraLocked = false
        updateCamera()
        exportCameraLocked = wasCameraLocked
    }

    func exportCameraPoseMatches(_ other: SpeakerRoomSceneCanvas) -> Bool {
        simd_distance(cameraNode.simdWorldPosition, other.cameraNode.simdWorldPosition) < 0.0001
            && simd_length(cameraNode.simdWorldOrientation.vector - other.cameraNode.simdWorldOrientation.vector) < 0.0001
    }

    /// Build a private canvas for video export. Rendering and frame updates must
    /// not mutate the visible playback monitor or require its window to remain
    /// on screen while the export runs.
    func makeExportCanvas() -> SpeakerRoomSceneCanvas {
        let sourceSize = presentationSize.width > 0 && presentationSize.height > 0
            ? presentationSize : CGSize(width: 16, height: 9)
        let copy = SpeakerRoomSceneCanvas(frame: NSRect(origin: .zero, size: sourceSize))
        copy.updateMonitorStyle(monitorStyle)
        copy.updateSurfaceColor(for: displayedColorScheme, transparent: transparentSurface)
        // Use the same registered materials as playback. Replacing geometry
        // materials with live copies disconnects later style/appearance updates.
        // Worker snapshots detach resources only after settings are finalized.
        copy.logicScale = logicScale
        copy.showsObjectColors = showsObjectColors
        copy.showsObjectNumbers = showsObjectNumbers
        copy.smoothsObjectMotion = smoothsObjectMotion
        if let displayedSpeakers {
            copy.updateSpeakers(displayedSpeakers, visible: showsSpeakers)
        }
        copy.highlightedSpeaker = highlightedSpeaker
        if let scene {
            let exportScene = SCNScene()
            exportScene.background.contents = scene.background.contents
            exportScene.lightingEnvironment.contents = scene.lightingEnvironment.contents
            exportScene.lightingEnvironment.intensity = scene.lightingEnvironment.intensity

            var nodeCopies: [ObjectIdentifier: SCNNode] = [:]
            var materialCopies: [ObjectIdentifier: SCNMaterial] = [:]
            func indexCopies(_ source: SCNNode, _ target: SCNNode) {
                nodeCopies[ObjectIdentifier(source)] = target
                if let sourceGeometry = source.geometry, let targetGeometry = target.geometry {
                    var materials = targetGeometry.materials
                    for index in sourceGeometry.materials.indices where index < materials.count {
                        let sourceMaterial = sourceGeometry.materials[index]
                        let key = ObjectIdentifier(sourceMaterial)
                        if let existing = materialCopies[key] {
                            materials[index] = existing
                        } else {
                            materialCopies[key] = materials[index]
                        }
                    }
                    targetGeometry.materials = materials
                }
                for (oldChild, newChild) in zip(source.childNodes, target.childNodes) {
                    indexCopies(oldChild, newChild)
                }
            }
            for node in scene.rootNode.childNodes {
                let nodeCopy = Self.copyExportNode(node)
                exportScene.rootNode.addChildNode(nodeCopy)
                indexCopies(node, nodeCopy)
            }
            copy.scene = exportScene
            if let clonedCamera = nodeCopies[ObjectIdentifier(cameraNode)] {
                copy.cameraNode = clonedCamera
                copy.pointOfView = clonedCamera
            }
            copy.objectNodes = objectNodes.compactMapValues { nodeCopies[ObjectIdentifier($0)] }
            copy.speakerNodes = speakerNodes.compactMapValues { nodeCopies[ObjectIdentifier($0)] }
            copy.roomMaterials = roomMaterials.compactMap { material, role in
                materialCopies[ObjectIdentifier(material)].map { ($0, role) }
            }
            copy.materialAppearances = materialAppearances.compactMap { appearance in
                materialCopies[ObjectIdentifier(appearance.material)].map {
                    .init(material: $0, light: appearance.light, dark: appearance.dark)
                }
            }
            copy.roomTransforms = roomTransforms.compactMap { node, transform in
                nodeCopies[ObjectIdentifier(node)].map { ($0, transform) }
            }
            copy.roomFrameEdges = roomFrameEdges.compactMap { nodeCopies[ObjectIdentifier($0)] }
            copy.rendererScreen = rendererScreen.flatMap { nodeCopies[ObjectIdentifier($0)] }
            copy.headMaterial = headMaterial.flatMap { materialCopies[ObjectIdentifier($0)] }
            copy.originalListenerNodes = originalListenerNodes.compactMap { nodeCopies[ObjectIdentifier($0)] }
            copy.logicListenerNodes = logicListenerNodes.compactMap { nodeCopies[ObjectIdentifier($0)] }
            copy.rendererIlluminationTextures = Dictionary(uniqueKeysWithValues:
                rendererIlluminationTextures.compactMap { sourceID, textures in
                    guard let sourceMaterial = roomMaterials.first(where: { ObjectIdentifier($0.0) == sourceID })?.0,
                          let targetMaterial = materialCopies[ObjectIdentifier(sourceMaterial)] else { return nil }
                    return (ObjectIdentifier(targetMaterial), textures)
                })
            copy.displayedObjects = displayedObjects
        }
        copy.exportViewport = sourceSize
        copy.exportCameraLocked = true
        return copy
    }

    /// Freeze the actual monitor graph, including its calibrated projection,
    /// meshes, materials, labels and lights. Workers never access the NSView or
    /// share mutable SceneKit resources with the monitor or another worker.
    func makeExportSegment(startFrame: Int, frames: [[ADMObjectPosition]], fps: Int,
                           origin: TimeInterval,
                           width: Int, height: Int,
                           backgroundComponents: [CGFloat] = [26.0 / 255.0, 25.0 / 255.0, 29.0 / 255.0, 1]) async throws -> MonitorRenderSegment {
        guard let scene else { throw CocoaError(.fileReadUnknown) }
        SCNTransaction.begin()
        SCNTransaction.disableActions = true
        defer { SCNTransaction.commit() }
        let detached = SCNScene()
        detached.background.contents = NSColor.clear
        detached.lightingEnvironment.contents = scene.lightingEnvironment.contents
        detached.lightingEnvironment.intensity = scene.lightingEnvironment.intensity
        let objectIDs = Set(objectNodes.values.map(ObjectIdentifier.init))
        var camera: SCNNode?
        for node in scene.rootNode.childNodes where !objectIDs.contains(ObjectIdentifier(node)) {
            let copy = Self.copyExportNode(node)
            detached.rootNode.addChildNode(copy)
            if node === cameraNode { camera = copy }
        }
        guard let camera else { throw CocoaError(.fileReadUnknown) }
        var frozenFrames: [[SCNNode]] = []
        var objectGeometryCache: [ExportObjectGeometryKey: SCNGeometry] = [:]
        for (offset, objects) in frames.enumerated() {
            try Task.checkCancellation()
            updateObjects(objects, at: origin + Double(startFrame + offset) / Double(fps))
            updateCamera()
            frozenFrames.append(objects.compactMap { objectNodes[$0.id] }.map {
                Self.copyExportNode($0, objectGeometryCache: &objectGeometryCache)
            })
            await Task.yield()
        }
        return MonitorRenderSegment(startFrame: startFrame, scene: detached, camera: camera,
                                    frames: frozenFrames, antialiasing: antialiasingMode,
                                    backgroundComponents: backgroundComponents,
                                    monitorAspectRatio: Double(presentationSize.width / presentationSize.height))
    }

    private static func copyExportNode(_ node: SCNNode) -> SCNNode {
        var cache: [ExportObjectGeometryKey: SCNGeometry] = [:]
        return copyExportNode(node, objectGeometryCache: &cache)
    }

    private struct ExportObjectGeometryKey: Hashable {
        let geometry: ObjectIdentifier
        let diffuse: [AnyHashable]
        let coreLift: [Double]
    }

    private static func copyExportNode(_ node: SCNNode,
        objectGeometryCache: inout [ExportObjectGeometryKey: SCNGeometry]) -> SCNNode {
        let copy = node.clone()
        func detach(_ source: SCNNode, _ target: SCNNode) {
            target.removeAllAnimations()
            target.removeAllActions()
            if let sourceGeometry = source.geometry {
                // Only frame transforms/opacity change when this key matches.
                // Reuse immutable meshes within this worker to keep SceneKit
                // from rebuilding identical GPU resources for every frame.
                let reusable = source.name == "ADMObjectSphere" || source.name == "ADMObjectNumber"
                let key = ExportObjectGeometryKey(geometry: ObjectIdentifier(sourceGeometry),
                    diffuse: sourceGeometry.materials.map { ($0.diffuse.contents as? NSObject).map(AnyHashable.init) ?? AnyHashable(0) },
                    coreLift: sourceGeometry.materials.map {
                        $0.shaderModifiers?[.surface]?.contains("logicCoreLift") == true
                            ? ($0.value(forKey: "logicCoreLift") as? NSNumber)?.doubleValue ?? 0 : 0
                    })
                if reusable, let geometry = objectGeometryCache[key] {
                    target.geometry = geometry
                } else if let geometry = sourceGeometry.copy() as? SCNGeometry {
                    geometry.materials = sourceGeometry.materials.map { $0.copy() as! SCNMaterial }
                    target.geometry = geometry
                    if reusable { objectGeometryCache[key] = geometry }
                }
            }
            target.camera = source.camera?.copy() as? SCNCamera
            if let camera = source.camera {
                // SCNCamera's copy can regenerate its default lens; preserve
                // the live monitor's custom off-axis projection explicitly.
                target.camera?.projectionTransform = camera.projectionTransform
            }
            target.light = source.light?.copy() as? SCNLight
            target.constraints = source.constraints?.compactMap { $0.copy() as? SCNConstraint }
            for (old, new) in zip(source.childNodes, target.childNodes) { detach(old, new) }
        }
        detach(node, copy)
        return copy
    }

    func updateObjects(_ objects: [ADMObjectPosition], at timestamp: TimeInterval = CACurrentMediaTime()) {
        // Seeking may need more ADM/PCM before admission. Retain the complete
        // pre-seek frame instead of removing and recreating its sphere meshes.
        guard !objectsPreparingSeek else { return }
        guard displayedObjects != objects || !seekOrigins.isEmpty || !objectMotion.isEmpty else { return }
        if objects.isEmpty { seekOrigins.removeAll(); seekStartedAt = nil; objectMotion.removeAll() }
        let seeking = !seekOrigins.isEmpty
        // Display-link timestamps can precede a SwiftUI update's completion.
        // Never rewind an in-flight presentation tween between these callbacks.
        let motionTimestamp = max(timestamp, objectMotionTimestamp ?? timestamp)
        objectMotionTimestamp = objectsAnimating && !seeking && !objects.isEmpty ? motionTimestamp : nil
        let smoothMotion = smoothsObjectMotion && objectsAnimating && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if !seekOrigins.isEmpty && seekStartedAt == nil { seekStartedAt = timestamp }
        let progress = seekStartedAt.map { min(1, max(0, (timestamp - $0) / Self.seekAnimationDuration)) } ?? 1
        let blend = Float(progress * progress * (3 - 2 * progress))
        displayedObjects = objects
        let ids = Set(objects.map(\.id))
        SCNTransaction.begin()
        SCNTransaction.disableActions = true
        // Reuse geometry/materials while playing. Discard departed tracks on
        // song changes, so repeated playback cannot accumulate scene resources.
        for id in Array(objectNodes.keys) where !ids.contains(id) {
            if let removed = objectNodes.removeValue(forKey: id) {
                objectMotion[id] = nil
                objectColorKeys[id] = nil
                numberKeys[id] = nil
                for child in removed.childNodes {
                    if let material = child.geometry?.firstMaterial {
                        materialAppearances.removeAll { $0.material === material }
                    }
                }
                removed.removeFromParentNode()
            }
        }
        let selectedIDs = soloObjectIDs?() ?? []
        for object in objects {
            let node: SCNNode
            let existed = objectNodes[object.id] != nil
            if let existing = objectNodes[object.id] { node = existing }
            else {
                let sphere = SCNSphere(radius: CGFloat(Self.objectRadius(for: monitorStyle)))
                sphere.segmentCount = 32
                let material = SCNMaterial()
                configureObjectMaterial(material)
                configureAppearance(material,
                                    light: ADMObjectColors.color(object.ordinal, dark: false),
                                    dark: ADMObjectColors.color(object.ordinal, dark: true))
                // Read the opaque listener's depth, while sphere-to-sphere
                // overlap follows our depth/level ordering below.
                material.cullMode = .back
                material.readsFromDepthBuffer = true
                material.writesToDepthBuffer = false
                sphere.materials = [material]
                let marker = SCNNode(geometry: sphere)
                marker.name = "ADMObjectSphere"
                marker.categoryBitMask = 4
                marker.renderingOrder = 100
                node = SCNNode()
                node.addChildNode(marker)
                node.name = object.name
                node.renderingOrder = 100
                scene?.rootNode.addChildNode(node)
                objectNodes[object.id] = node
            }
            let target = SIMD3<Float>(Float(min(1, max(-1, object.x)) * roomHalfWidth),
                                      Float(monitorStyle.roomZ(object.z, absolute: object.roomHeightIsAbsolute) * roomHeight),
                                      Float(-min(1, max(-1, object.y)) * roomHalfDepth))
            let origin = seekOrigins[object.id] ?? target
            if seeking {
                node.simdPosition = progress >= 1 ? target : origin + (target - origin) * blend
            } else if smoothMotion && existed {
                // Presentation-only intermediate coordinates. A short bounded
                // tween fills sparse metadata updates without changing ADM/PCM.
                // Retarget from the current rendered position to avoid jumps.
                if let motion = objectMotion[object.id] { node.simdPosition = motion.position(at: motionTimestamp) }
                if objectMotion[object.id]?.target != target && node.simdPosition != target {
                    objectMotion[object.id] = ObjectMotion(origin: node.simdPosition, target: target, start: motionTimestamp)
                }
                if let motion = objectMotion[object.id] {
                    node.simdPosition = motion.position(at: motionTimestamp)
                    if motionTimestamp - motion.start >= 0.05 { objectMotion[object.id] = nil }
                }
            } else {
                objectMotion[object.id] = nil
                node.simdPosition = target
            }
            // Logic avoids its frame/grid. Renderer keeps the exact object
            // center, including boundary coordinates that overlap the frame.
            if let marker = node.childNode(withName: "ADMObjectSphere", recursively: false) {
                marker.simdPosition = Self.clearanceCenter(node.simdPosition, style: monitorStyle) - node.simdPosition
                let db = object.level > 0 ? Double(20 * log10(object.level)) : -100
                var opacity = monitorStyle.usesRendererRoom
                    ? Double(object.visibility ?? (ADMMonitorState.visibleSignal(object.signalLevel ?? object.level) > 0 ? 1 : 0))
                    : min(1, max(0, (db + 65) / 40))
                if object.roomHeightIsAbsolute { opacity *= Double(object.visibility ?? 1) }
                if selectedIDs.contains(object.id) { opacity = max(opacity, 0.8) }
                marker.opacity = CGFloat(opacity)
                updateObjectEmission(marker, id: object.id, isSolo: selectedIDs.contains(object.id))
                marker.isHidden = opacity <= 0.001
                updateObjectExtent(object, node: node, marker: marker)
            }
        }
        updateObjectColors()
        updateObjectPresentation()
        SCNTransaction.commit()
        updateHoveredObject()
        if progress >= 1 { seekOrigins.removeAll(); seekStartedAt = nil }
        if !showsSpeakers { setAccessibilityValue("\(objects.count) 个 ADM 对象，跟随 PCM 播放进度") }
        needsDisplay = true
    }

    private static func objectRadius(for style: ObjectMonitorStyle) -> Double {
        0.098 * (style == .logicPro ? 1.0815 : 1)
    }

    /// Keep the small position marker and show ADM size as a translucent,
    /// camera-facing circle. It follows the marker's center, visibility and tint.
    private func updateObjectExtent(_ object: ADMObjectPosition, node: SCNNode, marker: SCNNode) {
        let extent = object.extent
        let visible = monitorStyle.usesRendererRoom && extent != .zero && !marker.isHidden
        var overlay = node.childNode(withName: "ADMObjectExtentOverlay", recursively: false)
        if visible && overlay == nil {
            let createdOverlay = SCNNode()
            createdOverlay.name = "ADMObjectExtentOverlay"
            node.addChildNode(createdOverlay)

            // A camera-facing 2D disc stays circular as the room orbits. A
            // sphere looks volume-shaped and can be cut by the room geometry.
            let segmentCount = 96
            // Extend beneath the torus so the translucent fill meets the rim
            // without a dark seam, even at antialiased circle edges.
            let radius: Float = 0.985
            var vertices = [SCNVector3(0, 0, 0)]
            var textureCoordinates = [CGPoint(x: 0.5, y: 0.5)]
            vertices.reserveCapacity(segmentCount + 1)
            textureCoordinates.reserveCapacity(segmentCount + 1)
            for segment in 0..<segmentCount {
                let angle = 2 * Double.pi * Double(segment) / Double(segmentCount)
                let x = cos(angle), y = sin(angle)
                vertices.append(SCNVector3(radius * Float(x), radius * Float(y), 0))
                textureCoordinates.append(CGPoint(x: 0.5 + x * 0.5, y: 0.5 + y * 0.5))
            }
            var indices: [Int32] = []
            indices.reserveCapacity(segmentCount * 3)
            for segment in 0..<segmentCount {
                indices.append(contentsOf: [0, Int32(segment + 1), Int32((segment + 1) % segmentCount + 1)])
            }
            let disc = SCNGeometry(sources: [SCNGeometrySource(vertices: vertices),
                                            SCNGeometrySource(textureCoordinates: textureCoordinates)],
                                   elements: [SCNGeometryElement(indices: indices, primitiveType: .triangles)])
            let material = SCNMaterial()
            material.lightingModel = .constant
            material.shaderModifiers = [.surface: Self.extentGradientSurface]
            // The fill and rim are one camera-facing overlay. Room geometry
            // must not depth-clip one part independently of the other.
            material.readsFromDepthBuffer = false
            material.writesToDepthBuffer = false
            material.blendMode = .alpha
            material.transparencyMode = .dualLayer
            material.transparency = 0.13
            disc.materials = [material]
            let fillNode = SCNNode(geometry: disc)
            fillNode.name = "ADMObjectExtent"
            fillNode.renderingOrder = 50
            createdOverlay.addChildNode(fillNode)

            let torus = SCNTorus(ringRadius: 0.962, pipeRadius: 0.018)
            torus.ringSegmentCount = 96
            torus.pipeSegmentCount = 12
            let rimMaterial = SCNMaterial()
            rimMaterial.lightingModel = .constant
            rimMaterial.blendMode = .alpha
            rimMaterial.transparencyMode = .dualLayer
            rimMaterial.transparency = 0.11
            rimMaterial.readsFromDepthBuffer = false
            rimMaterial.writesToDepthBuffer = false
            torus.materials = [rimMaterial]
            let rimNode = SCNNode(geometry: torus)
            rimNode.name = "ADMObjectExtentRim"
            rimNode.simdOrientation = Self.extentRimPlaneCorrection
            rimNode.renderingOrder = 60
            createdOverlay.addChildNode(rimNode)
            overlay = createdOverlay
        }

        guard let overlay,
              let volume = overlay.childNode(withName: "ADMObjectExtent", recursively: false),
              let rim = overlay.childNode(withName: "ADMObjectExtentRim", recursively: false) else { return }
        overlay.isHidden = !visible
        guard visible else { return }

        // A planar circle cannot show three different axes. Use the largest
        // ADM extent uniformly so its outline stays a circle from every view.
        let diameter = Float(max(0.001, min(1, max(extent.x, max(extent.y, extent.z)))))
        overlay.simdScale = SIMD3(repeating: diameter)
        overlay.simdWorldOrientation = cameraNode.simdWorldOrientation
        overlay.opacity = marker.opacity
        volume.geometry?.firstMaterial?.diffuse.contents = marker.geometry?.firstMaterial?.diffuse.contents
        let tint = marker.geometry?.firstMaterial?.diffuse.contents
        rim.geometry?.firstMaterial?.diffuse.contents = tint
    }

    // SceneKit's torus lies in local XZ, while the camera-facing plane is XY.
    private static let extentRimPlaneCorrection = simd_quatf(angle: .pi / 2, axis: SIMD3<Float>(1, 0, 0))

    /// Keep the ADM tint subdued while making its center gently darker than its edge.
    private static let extentGradientSurface = """
    #pragma body
    float radialPosition = clamp(length(_surface.diffuseTexcoord - float2(0.5, 0.5)) * 2.0, 0.0, 1.0);
    float edgeLight = smoothstep(0.0, 1.0, radialPosition);
    _surface.diffuse.rgb *= mix(0.76, 1.0, edgeLight);
    """

    /// Logic's soft shaded core and luminous rim stay stable as the room rotates.
    /// Shade the real sphere in view space in one pass; retain listener occlusion,
    /// level-driven opacity and the selected blue/rainbow/grey diffuse tint.
    private func configureObjectMaterial(_ material: SCNMaterial) {
        if monitorStyle == .logicPro {
            material.lightingModel = .constant
            material.specular.contents = NSColor.black
            material.shaderModifiers = [.surface: Self.logicObjectSurface]
            material.setValue(0.0, forKey: "logicCoreLift")
        } else {
            material.lightingModel = .blinn
            // Keep the renderer sphere shaded, but prevent its highlight from
            // turning a low-level gray object white against the room surface.
            material.specular.contents = NSColor(calibratedWhite: 0.08, alpha: 1)
            material.shininess = 24
            material.shaderModifiers = nil
        }
    }

    /// A broad camera-relative key keeps the listener legible in every preset,
    /// without changing the flat colors of the room or the audio objects.
    private static let rendererListenerSurface = """
    #pragma body
    float3 normal = normalize(_surface.normal);
    float3 light = normalize(float3(-0.45, 0.75, 0.35));
    float diffuse = max(0.0, dot(normal, light));
    _surface.diffuse.rgb *= 0.74 + 0.18 * diffuse;
    """

    private static let logicListenerSurface = """
    #pragma body
    float3 normal = normalize(_surface.normal);
    float3 light = normalize(float3(-0.30, 0.55, 1.0));
    float diffuse = max(0.0, dot(normal, light));
    float3 halfVector = normalize(light + normalize(_surface.view));
    float highlight = pow(max(0.0, dot(normal, halfVector)), 18.0);
    _surface.diffuse.rgb *= 0.25 + 0.60 * diffuse + 0.15 * highlight;
    """

    private static let logicObjectSurface = """
    #pragma arguments
    float logicCoreLift;
    #pragma body
    float3 normal = normalize(_surface.normal);
    float facing = clamp(abs(dot(normal, normalize(_surface.view))), 0.0, 1.0);
    float rim = pow(1.0 - facing, 1.3);
    float softLight = max(0.0, dot(normal, normalize(float3(-0.55, 0.65, 0.52))));
    float silhouette = 1.0 - smoothstep(0.0, 0.14, facing);
    _surface.diffuse.rgb *= 0.29 + 0.12 * softLight + 0.58 * rim + 0.14 * silhouette + logicCoreLift * (1.0 - rim);
    """

    /// Nearby objects form a local stack with louder spheres on top. Elsewhere
    /// draw back to front, preserving perspective without moving ADM positions.
    private func updateObjectPresentation() {
        updateObjectExtentBillboardOrientations()
        if batchesObjectPresentation { objectPresentationPending = true; return }
        updateObjectLayers()
        updateObjectNumbers()
    }

    private func updateObjectExtentBillboardOrientations() {
        for object in displayedObjects {
            guard let node = objectNodes[object.id] else { continue }
            node.childNode(withName: "ADMObjectExtentOverlay", recursively: false)?.simdWorldOrientation =
                cameraNode.simdWorldOrientation
        }
    }

    private struct LayerObjectKey: Equatable {
        let id: String
        let ordinal: Int
        let level: Float
        let center: SIMD3<Float>
    }
    private struct ObjectLayerStack {
        let markers: [SCNNode]
        let center: SIMD3<Float>
        let id: String
    }
    private var lastLayerObjects: [LayerObjectKey] = []
    private var objectLayerStacks: [ObjectLayerStack] = []

    private func updateObjectLayers() {
        let forward = -cameraNode.simdWorldTransform.columns.2
        let cameraForward = SIMD3<Float>(forward.x, forward.y, forward.z)
        let objects = displayedObjects.compactMap { object -> (id: String, ordinal: Int, level: Float, center: SIMD3<Float>, marker: SCNNode)? in
            guard let node = objectNodes[object.id],
                  let marker = node.childNode(withName: "ADMObjectSphere", recursively: false),
                  !marker.isHidden else { return nil }
            let audibleLevel = object.signalLevel ?? object.level
            return (object.id, object.ordinal, audibleLevel.isFinite ? max(0, audibleLevel) : 0,
                    marker.simdWorldPosition, marker)
        }
        let keys = objects.map { LayerObjectKey(id: $0.id, ordinal: $0.ordinal, level: $0.level, center: $0.center) }
        if keys != lastLayerObjects {
            lastLayerObjects = keys
            var parents = Array(objects.indices)
            func root(_ index: Int) -> Int {
                var result = index
                while parents[result] != result { result = parents[result] }
                return result
            }
            let proximitySquared = Float(pow(Self.objectRadius(for: monitorStyle) * 2, 2))
            for i in objects.indices {
                for j in (i + 1)..<objects.count {
                    if simd_length_squared(objects[i].center - objects[j].center) <= proximitySquared {
                        parents[root(j)] = root(i)
                    }
                }
            }
            var groups: [Int: [Int]] = [:]
            for index in objects.indices { groups[root(index), default: []].append(index) }
            objectLayerStacks = groups.values.map { indices in
                let center = indices.reduce(SIMD3<Float>.zero) { $0 + objects[$1].center } / Float(indices.count)
                let ordered = indices.sorted { first, second in
                    let a = objects[first], b = objects[second]
                    if a.level != b.level { return a.level < b.level }
                    if a.ordinal != b.ordinal { return a.ordinal < b.ordinal }
                    return a.id < b.id
                }
                return ObjectLayerStack(markers: ordered.map { objects[$0].marker }, center: center,
                                        id: indices.map { objects[$0].id }.min() ?? "")
            }
        }
        // Orbit motion changes depth ordering only. Nearby groups and loudness
        // order are retained until actual object coordinates or levels change.
        let stacks = objectLayerStacks.sorted { first, second in
            let a = simd_dot(first.center, cameraForward), b = simd_dot(second.center, cameraForward)
            return a == b ? first.id < second.id : a > b
        }
        var order = 100
        for stack in stacks {
            for marker in stack.markers {
                if marker.renderingOrder != order { marker.renderingOrder = order }
                order += 2
            }
        }
    }

    private func updateObjectColors(force: Bool = false) {
        for object in displayedObjects {
            let peak = monitorStyle.usesRendererRoom ? ADMMonitorState.visibleSignal(object.signalLevel ?? object.level) : object.level
            let signal = monitorStyle.usesRendererRoom
                ? (showsObjectColors ? (peak > 0 ? 1 : 0) : ADMObjectColors.rendererLevelBand(peak)) : -1
            let key = ObjectColorKey(ordinal: object.ordinal, muted: object.bedMuted, signal: signal)
            guard force || objectColorKeys[object.id] != key else { continue }
            guard let material = objectNodes[object.id]?.childNode(withName: "ADMObjectSphere", recursively: false)?.geometry?.firstMaterial else { continue }
            material.diffuse.contents = ADMObjectColors.monitorColor(object.ordinal,
                rendererRoom: monitorStyle.usesRendererRoom, rainbow: showsObjectColors,
                level: peak, muted: object.bedMuted, dark: displayedColorScheme == .dark)
            objectNodes[object.id]?
                .childNode(withName: "ADMObjectExtentOverlay", recursively: false)?
                .childNode(withName: "ADMObjectExtent", recursively: false)?
                .geometry?.firstMaterial?.diffuse.contents = material.diffuse.contents
            objectNodes[object.id]?
                .childNode(withName: "ADMObjectExtentOverlay", recursively: false)?
                .childNode(withName: "ADMObjectExtentRim", recursively: false)?
                .geometry?.firstMaterial?.diffuse.contents = material.diffuse.contents
            if monitorStyle == .logicPro {
                // Refresh the uniform with the tint on appearance changes, without
                // recompiling shaders or changing rainbow/muted sphere shading.
                let lift = object.bedMuted ? 0.0 : (displayedColorScheme == .light ? 0.36 : (showsObjectColors ? 0.0 : 0.13))
                material.setValue(lift, forKey: "logicCoreLift")
            }
            objectColorKeys[object.id] = key
        }
    }

    /// Place labels in camera space, not along room height: overhead and low
    /// views keep Logic labels above, Renderer labels below the sphere.
    private func updateObjectNumbers() {
        guard showsObjectNumbers else { return }
        let size = presentationSize
        // An export canvas keeps its camera locked, so updateCamera never primes
        // lastCameraInput there. Labels are positioned from the live camera
        // transform below, which is valid as soon as the canvas has a size.
        guard size.width > 0, size.height > 0, lastCameraInput != nil || isExportingPresentation else { return }
        let cameraPosition = cameraNode.simdWorldPosition
        let cameraTransform = cameraNode.simdWorldTransform
        let up = SIMD3(cameraTransform.columns.1.x, cameraTransform.columns.1.y, cameraTransform.columns.1.z)
        let forward = -SIMD3(cameraTransform.columns.2.x, cameraTransform.columns.2.y, cameraTransform.columns.2.z)
        let fieldOfView = cameraNode.camera?.fieldOfView ?? 35
        let pixelAngle = Float(2 * tan(fieldOfView * .pi / 360)) / Float(size.height)
        for object in displayedObjects {
            guard let node = objectNodes[object.id],
                  let marker = node.childNode(withName: "ADMObjectSphere", recursively: false) else { continue }
            var label = node.childNode(withName: "ADMObjectNumber", recursively: false)
            if showsObjectNumbers && label == nil {
                let plane = SCNPlane(width: 0.32, height: 0.16)
                let material = SCNMaterial()
                material.lightingModel = .constant
                configureAppearance(material,
                                    light: NSColor.clear, dark: NSColor.clear)
                material.isDoubleSided = true
                // Renderer labels sit below each sphere in screen space. Depth
                // testing clips their upper glyphs against the sphere.
                material.readsFromDepthBuffer = false
                material.writesToDepthBuffer = false
                plane.materials = [material]
                let number = SCNNode(geometry: plane)
                number.name = "ADMObjectNumber"
                number.renderingOrder = 101
                node.addChildNode(number)
                label = number
            }
            guard let label else { continue }
            label.renderingOrder = marker.renderingOrder + 1
            let text = object.id.hasPrefix("ac4.channel.") ? object.name : Self.objectNumber(object.ordinal, style: monitorStyle)
            let numberKey = "\(monitorStyle.rawValue):\(displayedColorScheme):\(text)"
            if numberKeys[object.id] != numberKey {
                label.geometry?.firstMaterial?.diffuse.contents = speakerLabel(text,
                    color: displayedColorScheme == .light ? NSColor(calibratedWhite: 0.14, alpha: 1) : .white, fontSize: 32)
                numberKeys[object.id] = numberKey
            }
            label.isHidden = !showsObjectNumbers || marker.isHidden
            label.opacity = marker.opacity
            guard !label.isHidden else { continue }
            let center = marker.simdWorldPosition
            // Compute directly from the current camera transform. SceneKit's
            // projectPoint can still refer to the previous presentation matrix
            // while an orbit transaction is being committed.
            let depth = max(0.01, simd_dot(center - cameraPosition, forward))
            let pixelScale = depth * pixelAngle
            let direction: Float = monitorStyle.usesRendererRoom ? -1 : 1
            label.simdWorldPosition = center + up * direction * (Float(Self.objectRadius(for: monitorStyle)) + pixelScale * 9)
            label.simdWorldOrientation = cameraNode.simdWorldOrientation
            label.simdScale = SIMD3(repeating: pixelScale * 100)
        }
    }

    static func objectNumber(_ ordinal: Int, style: ObjectMonitorStyle) -> String {
        let digits = String(format: "%02d", ordinal)
        guard style.usesRendererRoom else { return digits }
        return String(digits.unicodeScalars.map { Character(UnicodeScalar($0.value + 0xFEE0)!) })
    }

    private static let frameRadius: Float = 0.009
    private static let rendererFrameRadius: Float = 0.004
    private static let frameSegments: [(SIMD3<Float>, SIMD3<Float>)] = SpeakerRoomGeometry.segments.map {
        (SIMD3(Float($0.start.x), Float($0.start.z), Float(-$0.start.y)),
         SIMD3(Float($0.end.x), Float($0.end.z), Float(-$0.end.y)))
    }

    /// Room faces contain the sphere itself. Only actual finite frame/grid lines
    /// add their cylinder radius; applying that radius to every face creates gaps.
    static func clearanceCenter(_ source: SIMD3<Float>, style: ObjectMonitorStyle = .logicPro) -> SIMD3<Float> {
        guard style == .logicPro else { return source }
        let radius = Float(objectRadius(for: style))
        let clearance = radius + frameRadius + 0.00001
        let height = Float(SpeakerRoomGeometry.height)
        var center = source
        // Contain the entire sphere, even where perspective exposes a corner.
        center.x = min(2 - radius, max(-2 + radius, center.x))
        center.z = min(2 - radius, max(-2 + radius, center.z))
        center.y = min(height - radius, max(radius, center.y))
        for _ in 0..<2 {
            for (a, b) in frameSegments {
                let axis = b - a
                let t = min(1, max(0, simd_dot(center - a, axis) / simd_length_squared(axis)))
                let closest = a + axis * t
                let delta = center - closest
                let distance = simd_length(delta)
                guard distance < clearance else { continue }
                var direction = delta
                if distance < 0.00001 {
                    direction = SIMD3<Float>(0, height / 2, 0) - closest
                    direction -= axis * (simd_dot(direction, axis) / simd_length_squared(axis))
                }
                center += simd_normalize(direction) * (clearance - distance)
            }
        }
        return center
    }

    private func buildObjectLights(in scene: SCNScene) {
        let ambient = SCNNode()
        ambient.light = SCNLight()
        ambient.light?.type = .ambient
        ambient.light?.intensity = 300
        ambient.light?.categoryBitMask = 4
        scene.rootNode.addChildNode(ambient)

        let key = SCNNode()
        key.light = SCNLight()
        key.light?.type = .directional
        key.light?.intensity = 850
        key.light?.categoryBitMask = 4
        key.eulerAngles = SCNVector3(-0.45, -0.6, 0)
        cameraNode.addChildNode(key)

        let fill = SCNNode()
        fill.light = SCNLight()
        fill.light?.type = .directional
        fill.light?.intensity = 240
        fill.light?.categoryBitMask = 4
        fill.eulerAngles = SCNVector3(0.5, 0.9, 0)
        cameraNode.addChildNode(fill)
    }

    private func buildSpeakers(in scene: SCNScene, speakers: [SpeakerMonitorLayout.Speaker] = SpeakerMonitorLayout().configuredSpeakers) {
        // Keep meshes and label textures alive; guide previews may add extra channels.
        for speaker in speakers {
            guard speakerNodes[speaker.name] == nil else { continue }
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

    private func updateSpeakerHighlight() {
        let active = highlightedSpeaker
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

    private func speakerLabel(_ name: String, color: NSColor, fontSize: CGFloat = 26) -> NSImage {
        let size = NSSize(width: 96, height: 48)
        let image = NSImage(size: size)
        image.lockFocus()
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: fontSize, weight: .semibold),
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
            ? NSColor(calibratedRed: 0.92, green: 0.94, blue: 0.96, alpha: 1)
            : NSColor(srgbRed: 32.0 / 255, green: 52.0 / 255, blue: 72.0 / 255, alpha: 1)
        let gridColor = isLight
            ? NSColor(calibratedRed: 0.74, green: 0.79, blue: 0.83, alpha: 1)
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

    private func addEdge(from start: SIMD3<Float>, to end: SIMD3<Float>, material: SCNMaterial, in scene: SCNScene, parent: SCNNode? = nil) {
        let delta = end - start
        let radius = parent == nil ? (monitorStyle.usesRendererRoom ? Self.rendererFrameRadius : Self.frameRadius) : (monitorStyle == .logicPro ? 0.008 : Self.rendererFrameRadius)
        let edge = SCNCylinder(radius: CGFloat(radius), height: CGFloat(simd_length(delta)))
        edge.radialSegmentCount = 24
        edge.materials = [material]
        let node = SCNNode(geometry: edge)
        node.name = "roomFrameEdge"
        if parent == nil { roomFrameEdges.append(node) }
        node.renderingOrder = 20
        node.simdPosition = (start + end) / 2
        node.simdOrientation = simd_quatf(from: SIMD3(0, 1, 0), to: simd_normalize(delta))
        (parent ?? scene.rootNode).addChildNode(node)
    }
}
