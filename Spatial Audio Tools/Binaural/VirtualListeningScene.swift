import AppKit
import Combine
import SceneKit
import simd

private typealias P = SIMD3<Float>

public enum RoomPreset: String, CaseIterable, Sendable {
    case near = "近场录音棚", mix = "混音棚", cinema = "私人影院", live = "Live House", hall = "音乐厅"
    public var venue: VirtualListeningScene.Venue {
        switch self {
        case .near: return .near
        case .mix: return .mix
        case .cinema: return .cinema
        case .live: return .live
        case .hall: return .hall
        }
    }
    public var size: SIMD3<Float> {
        switch self {
        case .near: return .init(3.6,2.5,3.8)
        case .mix: return .init(6.5,3.5,7.5)
        case .cinema: return .init(5,2.8,6)
        case .live: return .init(8,4.2,10)
        case .hall: return .init(28,18,45)
        }
    }
    public var area: Float { (size.x*size.z*100).rounded()/100 }
    public var baseDistance:Float {
        switch self {
        case .near: return 0.9
        case .mix: return 1.6
        case .cinema: return 2.8
        case .live: return 3.2
        case .hall: return 4.5
        }
    }
    public var ear: Float { self == .live ? 1.65 : 1.2 }
    public func dimensions(_ area:Float) -> SIMD3<Float> {
        let k = sqrt(area/self.area)
        return .init(size.x*k,size.y,size.z*k)
    }
}

@MainActor public final class VirtualListeningScene: ObservableObject {
    public let scene = SCNScene()
    public let camera = SCNNode()
    private let room = SCNNode(), sofa = SCNNode(), person = SCNNode()
    private let objects = SCNNode(), grid = SCNNode()
    private let ambient = SCNLight(), key = SCNLight(), warm = SCNLight(), cool = SCNLight()
    private var ceiling = SCNNode(), balls = [SCNNode]()
    private var lamps = [SCNMaterial]()
    private var dark: Bool?
    private var yaw: Float = 0, tilt: Float = 0.115, zoom: Float = 1
    private var area: Float = 0
    private var low = P(-3.34,-1.2,-3.34), high = P(3.34,1.91,3.34)
    public private(set) var referenceDistance: Float = 0
    private var paths = [SCNNode]()
    private var aspect: Float = 1.6
    private func color(_ c: Int) -> NSColor {
        NSColor(srgbRed: CGFloat(c >> 16)/255, green: CGFloat(c >> 8 & 255)/255,
                blue: CGFloat(c & 255)/255, alpha: 1)
    }
    private func material(_ tint: Int, _ rough: CGFloat = 0.8, _ metal: CGFloat = 0) -> SCNMaterial {
        let m = SCNMaterial()
        m.lightingModel = .physicallyBased
        m.diffuse.contents = color(tint)
        m.roughness.contents = rough
        m.metalness.contents = metal
        return m
    }
    private func texture(_ base: Int, weave: Bool) -> NSImage {
        let size = 256
        let bitmap = NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:size,pixelsHigh:size,
            bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,
            bytesPerRow:size*4,bitsPerPixel:32)!
        var seed: UInt32 = 431
        let data = bitmap.bitmapData!
        for y in 0..<size {
            for x in 0..<size {
                seed = seed &* 1664525 &+ 1013904223
                let noise = Int(seed >> 28)-8
                let wave = sin(Double(y)*0.098175 + 1.6*sin(Double(x)*0.049087))
                let v = noise + (weave ? ((x+y)%2 == 0 ? 9 : -9) : Int(4*wave))
                let offset = (y*size+x)*4
                for k in 0..<3 { data[offset+k] = UInt8(clamping: ((base >> (16-k*8)) & 255)+v) }
                data[offset+3] = 255
            }
        }
        let image = NSImage(size:NSSize(width:size,height:size))
        image.addRepresentation(bitmap)
        return image
    }
    @discardableResult private func add(_ parent: SCNNode, _ g: SCNGeometry, _ p: P, _ m: SCNMaterial) -> SCNNode {
        g.materials = [m]
        let n = SCNNode(geometry:g)
        n.simdPosition = p
        parent.addChildNode(n)
        return n
    }
    @discardableResult private func box(_ root: SCNNode,_ p:P,_ size:P,_ m:SCNMaterial,_ r:CGFloat = 0.008) -> SCNNode {
        let b = SCNBox(width:CGFloat(size.x),height:CGFloat(size.y),length:CGFloat(size.z),chamferRadius:r)
        b.chamferSegmentCount = r > 0.025 ? 5 : 2
        return add(root,b,p,m)
    }
    private func oval(_ root:SCNNode,_ p:P,_ scale:P,_ m:SCNMaterial) {
        let sphere = SCNSphere(radius:1)
        sphere.segmentCount = 24
        add(root,sphere,p,m).simdScale = scale
    }
    private func bar(_ root:SCNNode,_ a:P,_ b:P,_ radius:CGFloat,_ m:SCNMaterial) {
        let g = SCNCapsule(capRadius:radius,height:CGFloat(simd_distance(a,b))+2*radius)
        g.radialSegmentCount = 12
        add(root,g,(a+b)/2,m).simdOrientation = simd_quatf(from:P(0,1,0),to:simd_normalize(b-a))
    }
    public init() {
        let groups = [room,sofa,person,objects]
        let names = ["RoomCutawayNode","SofaNode","ListenerFigureNode","AudioObjectsContainerNode"]
        for (node,name) in zip(groups,names) {
            node.name = name
            scene.rootNode.addChildNode(node)
        }
        room.addChildNode(media)
        buildRoom()
        buildListener()
        furnish()
        buildField()
        let line = material(0x82d8ff)
        line.lightingModel = .constant
        let cylinder = SCNCylinder(radius:1,height:1)
        cylinder.firstMaterial = line
        cylinder.radialSegmentCount = 6
        for _ in 0..<12 {
            let n = SCNNode(geometry:cylinder)
            n.castsShadow = false
            n.isHidden = true
            paths.append(n)
            scene.rootNode.addChildNode(n)
        }
        camera.camera = SCNCamera()
        camera.camera?.usesOrthographicProjection = false
        camera.camera?.zNear = 0.05
        camera.camera?.zFar = 60
        camera.camera?.screenSpaceAmbientOcclusionIntensity = 1.65
        camera.camera?.screenSpaceAmbientOcclusionRadius = 0.19
        scene.rootNode.addChildNode(camera)
        for (lamp,type,p,tint) in [(ambient,SCNLight.LightType.ambient,P.zero,0xffffff),
            (key,.directional,P(3,6,4),0xfff4e8),(warm,.omni,P(-2.45,1,-2.55),0xff9850),
            (cool,.omni,P(2.45,1,-2.55),0x69baff)] {
            lamp.type = type
            lamp.color = color(tint)
            let n = SCNNode()
            n.light = lamp
            n.simdPosition = p
            scene.rootNode.addChildNode(n)
            if type == .directional { n.simdLook(at:.zero) }
        }
        key.castsShadow = true
        key.shadowRadius = 6
        key.shadowSampleCount = 12
        key.shadowMapSize = CGSize(width:1024,height:1024)
        key.orthographicScale = 3.5
        key.shadowColor = NSColor.black.withAlphaComponent(0.32)
        applyTheme(isDarkMode:false)
        orbit()
    }
    public enum Venue: String, Codable, Sendable, CaseIterable {
        case home, near, mix, cinema, live, hall
        public var preset: RoomPreset? { RoomPreset.allCases.first { $0.venue == self } }
    }
    private let media = SCNNode(), legs = SCNNode(), standing = SCNNode()
    private var sets = [Venue:SCNNode]()
    public private(set) var venue = Venue.home
    private var stage = SCNNode()
    private let signs:[Float] = [-1,1]
    private lazy var iron = material(0x292d32,0.43,0.44)
    private lazy var felt = material(0x474a50,0.97)
    private lazy var oak = material(0xc19871)
    private lazy var wood = material(0x815941)
    private lazy var bone = material(0xddd5c4)
    private lazy var gold = material(0xc39b6f,0.42,0.45)
    private lazy var strip = luminous(0xffce91)
    private func luminous(_ rgb:Int) -> SCNMaterial {
        let m = material(rgb)
        m.emission.contents = color(rgb)
        m.emission.intensity = dark == true ? 1.45 : 0.45
        lamps.append(m)
        return m
    }
    @discardableResult private func slab(_ p:P,_ size:P,_ m:SCNMaterial,_ r:CGFloat = 0.012) -> SCNNode {
        box(stage,p,size,m,min(r,CGFloat(min(size.x,size.y,size.z))*0.44))
    }
    private func selectVenue(_ next:Venue) {
        guard next != venue else { return }
        sets[venue]?.removeFromParentNode()
        venue = next
        room.isHidden = next != .home
        for item in [records,garden,sofa] { item.isHidden = room.isHidden }
        legs.isHidden = next == .live || next == .cinema
        standing.isHidden = next != .live
        lamp.intensity = garden.isHidden ? 0 : (dark == true ? 2.2 : 1.6)
        guard let preset = next.preset else { return }
        if let cached = sets[next] {
            stage = cached
        } else {
            stage = SCNNode()
            stage.name = "Venue-" + next.rawValue
            sets[next] = stage
            shell(preset)
            switch preset {
            case .near: buildNearfieldStudio()
            case .mix: buildMixingStage()
            case .cinema: buildHomeTheater()
            case .live: buildLiveHouse()
            case .hall: buildConcertHall()
            }
        }
        scene.rootNode.addChildNode(stage)
    }
    private func shell(_ preset:RoomPreset) {
        let d = preset.size, w = d.x, h = d.y, l = d.z, z = l*0.04
        let plaster = material(preset == .hall ? 0xc5ae95 : preset == .near ? 0xc6c0b6 : 0x77787b)
        let floor = material(0x817d79,0.92)
        floor.diffuse.contents = texture(preset == .cinema ? 0x48464b : preset == .near ? 0xa69d90 : 0x787574,weave:preset != .live)
        slab(P(0,-0.06,z),P(w,0.12,l),floor)
        slab(P(0,h+0.05,z),P(w,0.1,l),preset == .near ? plaster : felt)
        for s in signs {
            let x = s*w/2, end = z+s*l/2
            slab(P(x+s*0.05,h/2,z),P(0.1,h,l),plaster)
            slab(P(0,h/2,end+s*0.05),P(w,h,0.1),plaster)
            slab(P(x-s*0.04,h-0.095,z),P(0.08,0.15,l),wood)
            slab(P(x-s*0.045,h-0.18,z),P(0.038,0.02,l),strip)
            slab(P(0,h-0.09,end-s*0.06),P(w,0.024,0.048),strip)
            slab(P(x-s*0.02,0.055,z),P(0.04,0.11,l),iron)
        }
    }
    private func speaker(_ p:P,_ size:Float,_ target:P) {
        let n = SCNNode()
        stage.addChildNode(n)
        n.simdPosition = p
        n.simdScale = P(repeating:size)
        n.simdOrientation = simd_quatf(from:P(0,0,1),to:simd_normalize(target-p))
        box(n,.zero,P(0.61,1,0.55),iron,0.048)
        for (y,r):(Float,Float) in [(-0.16,0.226),(0.26,0.092)] {
            oval(n,P(0,y,0.281),P(r,r,0.024),felt)
            add(n,SCNTorus(ringRadius:CGFloat(r),pipeRadius:0.012),P(0,y,0.3),gold).simdEulerAngles.x = .pi/2
            oval(n,P(0,y,0.304),P(r*0.43,r*0.43,0.023),iron)
        }
        oval(n,P(0,-0.44,0.28),P(repeating:0.014),strip)
    }
    private func swivel(_ mesh:Bool) {
        let fabric = material(mesh ? 0x424849 : 0x5b4137,mesh ? 0.93 : 0.51)
        if mesh {
            fabric.diffuse.contents = texture(0x44494a,weave:true)
            fabric.transparency = 0.82
        }
        let w:Float = mesh ? 0.55 : 0.68
        contact(stage,P(0,0.009,0),1.18,1.06)
        bar(stage,P(0,0.07,0),P(0,0.41,0),0.043,iron)
        for j in 0..<5 {
            let t = Float(j)*1.256637
            let p = P(cos(t)*0.326,0.074,sin(t)*0.326)
            bar(stage,P(0,0.14,0),p,0.022,iron)
            oval(stage,p-P(0,0.031,0),P(0.045,0.043,0.044),iron)
        }
        slab(P(0,0.406,-0.026),P(w,0.107,0.5),fabric,0.05)
        slab(P(0,0.742,0.204),P(w*0.91,0.636,mesh ? 0.06 : 0.12),fabric,0.056).simdEulerAngles.x = 0.145
        bar(stage,P(0,0.37,0.18),P(0,0.693,0.271),0.025,iron)
        for s in signs {
            bar(stage,P(0,0.692,0.27),P(s*w*0.35,0.874,0.278),0.015,iron)
            bar(stage,P(s*w*0.45,0.43,0.145),P(s*w*0.43,1.002,0.254),0.017,iron)
            bar(stage,P(s*0.287,0.42,0),P(s*0.287,0.622,0),0.018,iron)
            slab(P(s*0.287,0.61,-0.068),P(0.071,0.045,0.315),iron)
        }
    }
    private func buildNearfieldStudio() {
        swivel(true)
        let wash = SCNLight()
        wash.type = .omni
        wash.color = color(0xffc485)
        wash.intensity = 4
        wash.attenuationStartDistance = 0.36
        wash.attenuationEndDistance = 1.76
        let lamp = SCNNode()
        lamp.light = wash
        lamp.simdPosition = P(-1.12,1.653,-1.03)
        stage.addChildNode(lamp)
        let blue = material(0x677683)
        for s in signs {
            for j in 0..<4 {
                let x = s*(0.185+0.365*Float(j))
                slab(P(x,1.38,-1.684),P(0.347,1.81,0.092),j == 2 ? oak : blue,0.03)
                if j == 2 {
                    for i in -3...3 { slab(P(x+Float(i)*0.047,1.38,-1.628),P(0.009,1.78,0.02),wood) }
                }
            }
            slab(P(s*1.605,1.19,-1.55),P(0.51,2.38,0.26),felt,0.08).simdEulerAngles.y = -s*0.785
            for j in 0..<3 { slab(P(s*1.73,1.34,Float(j)*0.86-0.84),P(0.117,1.46,0.793),j == 1 ? blue : bone,0.05) }
            slab(P(s*0.875,0.36,-1.15),P(0.074,0.72,0.648),wood)
            slab(P(s*0.705,0.843,-1.39),P(0.053,0.183,0.24),iron)
            slab(P(s*0.777,0.972,-1.37),P(0.25,0.04,0.25),felt)
            speaker(P(s*0.777,1.184,-1.37),0.38,P(0,1.2,0))
        }
        slab(P(0,0.723,-1.14),P(2.08,0.073,0.795),wood,0.032)
        slab(P(0,0.925,-1.39),P(2.02,0.052,0.31),wood)
        slab(P(0,0.796,-0.959),P(1.15,0.072,0.323),iron)
        for i in 0..<35 {
            let x = Float(i-17)*0.03
            slab(P(x,0.839,-0.917),P(0.028,0.022,0.177),bone)
            if ![2,6].contains(i%7) { slab(P(x+0.015,0.863,-0.953),P(0.016,0.03,0.103),iron) }
        }
        slab(P(0.787,0.807,-1.03),P(0.3,0.09,0.188),iron)
        for i in 0..<4 { oval(stage,P(0.698+Float(i)*0.055,0.81,-0.931),P(repeating:0.016),gold) }
        slab(P(0,1.089,-1.45),P(0.09,0.29,0.058),iron)
        for i in -12...12 {
            let x = Float(i)*0.044, z = -1.416+x*x*0.334
            slab(P(x,1.339,z),P(0.048,0.465,0.035),iron,0.002).simdEulerAngles.y = -atan(0.668*x)
            slab(P(x,1.342,z+0.024),P(0.019,0.035+0.22*abs(cos(x*18)*cos(x*5)),0.012),displayInk)
        }
        add(stage,SCNCone(topRadius:0.166,bottomRadius:0.123,height:0.31),P(-1.429,0.156,-1.035),bone)
        for i in 0..<12 {
            let t = Float(i)*2.4
            let p = P(-1.43+0.18*cos(t),0.64+0.17*sin(3*t),-1+0.18*sin(t))
            bar(stage,P(-1.43,0.27,-1),p,0.007,iron)
            add(stage,SCNSphere(radius:1),p,material(i%2 == 0 ? 0x395d47 : 0x587456)).simdScale = P(0.081,0.17,0.046)
            stage.childNodes.last?.simdEulerAngles = P(sin(t),t,cos(t))
        }
        let axe = SCNNode()
        stage.addChildNode(axe)
        axe.simdPosition = P(-1.433,0.024,-0.37)
        axe.simdEulerAngles = P(-0.08,0.86,0.26)
        oval(axe,P(0,0.163,0),P(0.168,0.161,0.044),wood)
        for s in signs { oval(axe,P(0.098*s,0.318,0),P(0.059,0.137,0.038),wood) }
        box(axe,P(0,0.612,0),P(0.06,0.679,0.042),oak)
        box(axe,P(0,0.978,0),P(0.082,0.144,0.05),wood)
        box(axe,P(0,0.222,0.044),P(0.097,0.159,0.012),bone)
        for j in -2...2 { bar(axe,P(Float(j)*0.009,0.15,0.052),P(Float(j)*0.009,1,0.03),0.001,iron) }
    }
    private func buildMixingStage() {
        swivel(false)
        let graphite = material(0x3c4148)
        let perforated = material(0x55585d)
        let tile = NSImage(size:NSSize(width:128,height:128),flipped:false) { rect in
            NSColor(white:0.34,alpha:1).setFill()
            rect.fill()
            NSColor(white:0.12,alpha:1).setFill()
            for i in 0..<16 { for j in 0..<16 {
                NSBezierPath(ovalIn:NSRect(x:i*8+2,y:j*8+2,width:4,height:4)).fill()
            }}
            return true
        }
        perforated.diffuse.contents = tile
        slab(P(0,1.82,-3.334),P(3.55,1.87,0.16),iron)
        slab(P(0,1.82,-3.245),P(3.41,1.73,0.03),material(0x374754))
        for j in -38...38 {
            let t = Float(j)
            slab(P(t*0.038,1.82,-3.212),P(0.017,0.037+0.77*abs(cos(t*0.23)*sin(t*1.87))*exp(-t*t/630),0.025),displayInk)
        }
        for s in signs {
            for j in 0..<7 {
                let z = Float(j)-2.91
                slab(P(s*3.166,1.63,z),P(0.135,3.08,0.95),perforated)
                slab(P(s*3.06,1.62,z+0.471),P(0.091,3.12,0.041),oak)
            }
            for i in 0..<7 { for j in 0..<17 {
                let depth = 0.046+Float((i*i+j*j)%7)*0.031
                slab(P(s*(1.942+Float(i)*0.17),1.68+Float(j-8)*0.173,-3.43+depth/2),P(0.162,0.165,depth),i%2 == 1 ? wood : oak)
                if j < 9 { slab(P(s*(1.82+Float(i)*0.17),3.47-depth/2,Float(j-4)*0.178),P(0.162,depth,0.168),oak) }
            }}
            slab(P(s*1.6,0.385,-1.498),P(0.31,0.77,0.823),wood)
            bar(stage,P(s*1.55,3.23,-2.92),P(s*1.55,3.23,3.11),0.046,iron)
            for z:Float in [-2.36,0,2.36] { speaker(P(s*1.55,3.012,z),0.432,P(0,1.2,0)) }
            for p in [P(2.01,1.53,-3.005),P(2.8,1.46,-1.56),P(2.867,1.44,0),P(2.22,1.47,3.62)] {
                speaker(P(s*p.x,p.y,p.z),0.604,P(0,1.2,0))
            }
        }
        speaker(P(0,0.623,-3.066),0.521,P(0,1.2,0))
        speaker(P(-1.31,0.373,-3.021),0.74,P(0,1.2,0))
        slab(P(0,0.764,-1.453),P(4.12,0.132,1.245),graphite)
        slab(P(0,0.805,-0.822),P(4.16,0.148,0.112),wood,0.049)
        slab(P(0,1.024,-1.957),P(4.095,0.455,0.205),iron)
        let meter = luminous(0x74bab4)
        for j in -23...23 {
            let x = Float(j)*0.084
            let v = abs(sin(Float(j)*1.738))
            slab(P(x,0.839,-1.228),P(0.012,0.021,0.44),iron)
            slab(P(x,0.86,-1.066-0.34*v),P(0.048,0.035,0.082),bone)
            slab(P(x,0.85,-1.562),P(0.04,0.03,0.043),j%4 == 0 ? strip : meter)
            slab(P(x,0.91+0.105*v,-1.845),P(0.037,0.083+0.21*v,0.018),meter)
        }
    }
    private func buildHomeTheater() {
        let leather = material(0x534441,0.52)
        contact(stage,P(0,0.01,-0.24),2.16,2.39)
        slab(P(0,0.226,0),P(1.28,0.412,0.923),iron,0.13)
        slab(P(0,0.377,-0.079),P(1.06,0.168,0.806),leather,0.08)
        slab(P(0,0.745,0.305),P(1.065,0.878,0.265),leather,0.126).simdEulerAngles.x = 0.185
        slab(P(0,0.394,-0.754),P(0.955,0.168,0.634),leather,0.07).simdEulerAngles.x = -0.14
        slab(P(0,0.077,2.484),P(4.93,0.153,1.41),wood)
        slab(P(0,1.474,-2.692),P(4.46,1.978,0.104),iron)
        let screen = material(0x475c79)
        screen.emission.contents = color(0x242d42)
        slab(P(0,1.474,-2.632),P(4.394,1.91,0.025),screen)
        oval(stage,P(0.91,1.849,-2.607),P(0.205,0.205,0.01),strip)
        for k in 0..<4 {
            let path = NSBezierPath()
            path.move(to:NSPoint(x:-2.19,y:0.52))
            for j in 0...96 {
                let x = Double(j)*4.38/96-2.19, t = Double(k)
                let y = 1.473-0.194*t+0.14*sin(2*x+t*2)+0.06*cos(4*x+t)
                path.line(to:NSPoint(x:x,y:y))
            }
            path.line(to:NSPoint(x:2.19,y:0.52))
            path.close()
            add(stage,SCNShape(path:path,extrusionDepth:0.003),P(0,0,-2.584+Float(k)*0.009),material([0x987b76,0x756f79,0x424958,0x232d3c][k]))
        }
        for s in signs {
            slab(P(s*0.573,0.443,0),P(0.195,0.457,0.931),leather,0.092)
            add(stage,SCNCylinder(radius:0.071,height:0.01),P(s*0.573,0.674,-0.265),iron)
            add(stage,SCNTorus(ringRadius:0.069,pipeRadius:0.006),P(s*0.573,0.679,-0.265),gold)
            bar(stage,P(s*0.092,0.547,0),P(s*0.144,0.551,-0.422),0.092,felt)
            bar(stage,P(s*0.144,0.551,-0.422),P(s*0.17,0.487,-0.911),0.066,felt)
            oval(stage,P(s*0.17,0.537,-0.986),P(0.077,0.129,0.078),bone)
            for j in 0..<5 {
                let z = Float(j)*1.19-2.15
                slab(P(s*2.413,1.342,z),P(0.165,2.579,1.137),felt,0.077)
                slab(P(s*2.314,1.362,z),P(0.046,2.468,0.132),wood)
                slab(P(s*2.282,1.447,z),P(0.021,0.636,0.069),strip)
                if j%2 == 1 { speaker(P(s*2.305,1.61,z+0.328),0.361,P(0,1.2,0)) }
            }
        }
    }
    private func buildLiveHouse() {
        let brick = material(0x895c48)
        brick.diffuse.contents = NSImage(size:NSSize(width:320,height:800),flipped:false) { rect in
            NSColor(white:0.29,alpha:1).setFill()
            rect.fill()
            for j in 0..<40 {
                for i in -1..<8 {
                    let b = CGFloat((i+3*j+12)%5)*0.014
                    NSColor(srgbRed:0.43+b,green:0.295+b,blue:0.235+b,alpha:1).setFill()
                    NSRect(x:i*40+(j%2)*20,y:j*20,width:38,height:18).fill()
                }
            }
            return true
        }
        let deck:Float = 0.6
        slab(P(0,0.299,-3.298),P(7.91,deck,2.584),wood)
        slab(P(0,0.518,-2),P(7.883,0.023,0.018),strip)
        for i in -9...9 {
            slab(P(Float(i)*0.41,2.314,-4.46),P(0.418,3.526,0.191),i%2 == 0 ? felt : iron,0.093)
        }
        for y:Float in [3.39,3.749] { bar(stage,P(-3.74,y,-3.077),P(3.74,y,-3.077),0.039,iron) }
        for i in -11..<11 {
            let x = Float(i)*0.34
            bar(stage,P(x,i%2 == 0 ? 3.39 : 3.749,-3.077),P(x+0.34,i%2 == 0 ? 3.749 : 3.39,-3.077),0.022,iron)
        }
        for s in signs {
            for i in 0..<6 {
                slab(P(s*3.934,2.03,Float(i)*1.62-3.74),P(0.12,3.991,1.595),brick)
                slab(P(s*3.811,2.03,Float(i)*1.62-2.935),P(0.156,4.03,0.114),iron)
            }
            bar(stage,P(s*2.65,0.964,-1.43),P(s*2.65,0.964,2.39),0.029,iron)
            for z:Float in [-1.43,0.48,2.39] { bar(stage,P(s*2.65,0,z),P(s*2.65,0.964,z),0.028,iron) }
            for j in 0..<2 {
                let y = 0.973+Float(j)*0.753
                slab(P(s*2.454,y,-3.682),P(0.881,0.745,0.478),iron,0.044)
                slab(P(s*2.454,y,-3.435),P(0.78,0.633,0.029),felt)
                slab(P(s*2.454,y+0.263,-3.412),P(0.756,0.054,0.021),gold)
            }
            slab(P(s*1.535,0.811,-2.333),P(0.764,0.346,0.496),iron).simdEulerAngles.x = 0.36
            for j in 0..<2 {
                let a = P(s*(1.21+Float(j)*1.657),3.314,-3.063)
                let b = P(s*(Float(j)*2.171-0.52),0.662,-3.735)
                let rgb = s < 0 ? 0x48dfe3 : 0xe568a7
                let fixture = add(stage,SCNCylinder(radius:0.143,height:0.281),a,iron)
                fixture.simdOrientation = simd_quatf(from:P(0,1,0),to:simd_normalize(a-b))
                let spot = SCNLight()
                spot.type = .spot
                spot.color = color(rgb)
                spot.intensity = 115
                spot.spotInnerAngle = 14
                spot.spotOuterAngle = 35
                let source = SCNNode()
                source.light = spot
                stage.addChildNode(source)
                source.simdPosition = a
                source.simdLook(at:b)
                let haze = material(rgb)
                haze.lightingModel = .constant
                haze.blendMode = .add
                haze.writesToDepthBuffer = false
                haze.shaderModifiers = [.fragment:"""
                #pragma transparent
                #pragma body
                float f = saturate(_surface.diffuseTexcoord.y);
                _output.color *= 0.08 * pow(1.0-f, 0.9);
                """]
                let cone = SCNCone(topRadius:0.083,bottomRadius:0.69,height:CGFloat(simd_distance(a,b)))
                let beam = add(stage,cone,(a+b)/2,haze)
                beam.simdOrientation = fixture.simdOrientation
                beam.castsShadow = false
            }
        }
        let kick = add(stage,SCNCylinder(radius:0.353,height:0.487),P(-0.416,0.963,-3.515),wood)
        kick.simdEulerAngles.x = .pi/2
        oval(stage,P(-0.416,0.963,-3.261),P(0.343,0.343,0.014),bone)
        for x:Float in [-1.19,-0.731,-0.154,0.405] {
            let y:Float = abs(x+0.42)>0.5 ? 1.134 : 1.411
            bar(stage,P(x,0.609,-3.554),P(x,y,-3.554),0.017,iron)
            add(stage,SCNCylinder(radius:0.233,height:0.26),P(x,y,-3.554),wood)
            add(stage,SCNCylinder(radius:0.241,height:0.029),P(x,y+0.13,-3.554),gold)
            if y < 1.3 {
                bar(stage,P(x,1.15,-3.714),P(x,1.817,-3.714),0.014,iron)
                oval(stage,P(x,1.819,-3.714),P(0.341,0.023,0.341),gold)
            }
        }
        bar(stage,P(0.726,0.61,-2.58),P(0.726,2.088,-2.58),0.019,iron)
        bar(stage,P(0.726,2.088,-2.58),P(0.467,2.164,-2.61),0.04,iron)
        oval(stage,P(0.436,2.168,-2.61),P(repeating:0.067),felt)
    }
    private func buildConcertHall() {
        let velvet = material(0x814346,0.97)
        let maple = material(0xd1aa80)
        let pipe = material(0xb6aa96,0.29,0.68)
        let wall = SCNNode()
        stage.addChildNode(wall)
        for i in -52...52 {
            let x = Float(i)*0.256
            let z = -20.23+0.212*cos(x*1.38)
            box(wall,P(x,8.95,z),P(0.245,17.86,0.32),i%4 == 0 ? maple : oak,0.067)
        }
        box(wall,P(0,8,-19.84),P(15.74,13.55,0.21),wood)
        for j in -3...3 {
            let x = Float(j)*2.194
            let peak = 8.32+4.12*abs(cos(Float(j)*1.04))
            box(wall,P(x,8.01,-19.61),P(2.098,12.8,0.26),felt)
            for i in -5...5 {
                let h = peak-0.492*Float(abs(i))
                let p = P(x+Float(i)*0.181,1.783+h/2,-19.38)
                let tube = SCNCylinder(radius:0.082,height:CGFloat(h))
                tube.radialSegmentCount = 12
                add(wall,tube,p,pipe)
                box(wall,P(p.x,2.62+0.04*Float(abs(i)),-19.297),P(0.095,0.19,0.012),iron)
            }
            box(wall,P(x,1.71,-19.12),P(2.11,0.055,0.17),strip)
        }
        for s in signs {
            for i in 0..<43 {
                let z = Float(i)*1.04-19.91
                let x = 13.61+0.21*sin(z*1.14)
                box(wall,P(s*x,8.95,z),P(0.31,17.86,1.046),i%3 == 0 ? maple : oak,0.124)
                for level in 0..<3 {
                    let y = 4.28+Float(level)*4.14
                    let t = z*0.32+Float(level)*0.69
                    let lip = 10.33+0.69*cos(t)+Float(level)*0.183
                    let angle = -s*atan(0.221*sin(t))
                    box(wall,P(s*(lip+14)/2,y,z),P(14-lip,0.32,1.053),wood)
                    for (dy,dx,h,m):(Float,Float,Float,SCNMaterial) in [(0.476,0,1.268,maple),(-0.135,0.137,0.054,strip),(1.107,0.034,0.092,wood)] {
                        box(wall,P(s*(lip-dx),y+dy,z),P(0.241,h,1.096),m).simdEulerAngles.y = angle
                    }
                }
            }
        }
        for i in -2...2 { for j in 0..<6 {
            let p = P(Float(i)*4.24,11.41+0.59*Float(abs(i))+Float(j)*0.51,-17.47+Float(j)*5.46)
            box(wall,p,P(4.036,0.222,4.578),bone,0.103).simdEulerAngles.z = Float(i)*0.113
            for s in signs {
                let q = p+P(s*1.362,s*Float(i)*0.154,0)
                bar(wall,q,P(q.x,17.995,q.z),0.018,iron)
            }
        }}
        stage.addChildNode(wall.flattenedClone())
        wall.removeFromParentNode()
        for j in 0..<3 {
            let y = 0.78+Float(j)*0.246
            let front = -16-Float(j)*1.229
            let z = (front-20.56)/2
            slab(P(0,y/2,z),P(21.72,y,front+20.56),wood)
            slab(P(0,y,z),P(21.8,0.066,front+20.56),maple)
            slab(P(0,y-0.121,front),P(21.55,0.029,0.033),strip)
            if j > 0 {
                for i in -9...9 {
                    let p = P(Float(i)*0.974,y,front-0.81+Float(i*i)*0.007)
                    bar(stage,p,p+P(0,0.868,0),0.016,iron)
                    slab(p+P(0,0.956,0),P(0.521,0.345,0.032),iron).simdEulerAngles.x = -0.245
                    add(stage,SCNCylinder(radius:0.159,height:0.056),p+P(0,0.041,0),iron)
                }
            }
        }
        let pianoStart = stage.childNodes.count
        let outline = NSBezierPath()
        outline.move(to:NSPoint(x:-1.12,y:-0.741))
        outline.line(to:NSPoint(x:-1.12,y:0.741))
        outline.curve(to:NSPoint(x:1.119,y:0.35),controlPoint1:NSPoint(x:0.81,y:0.741),controlPoint2:NSPoint(x:1.119,y:0.813))
        outline.curve(to:NSPoint(x:-0.59,y:-0.741),controlPoint1:NSPoint(x:1.119,y:-0.325),controlPoint2:NSPoint(x:-0.27,y:0.131))
        outline.close()
        for lid in [false,true] {
            let shape = SCNShape(path:outline,extrusionDepth:lid ? 0.043 : 0.324)
            add(stage,shape,P(0,lid ? 1.91 : 1.572,-3.797),iron).simdEulerAngles.x = lid ? 1.047 : 1.571
        }
        bar(stage,P(0.622,1.539,-3.421),P(0.622,2.174,-3.421),0.023,iron)
        for p in [P(-0.964,0.638,-4.322),P(-0.964,0.638,-3.274),P(0.848,0.638,-4.101)] {
            bar(stage,p,p+P(0,0.668,0),0.057,iron)
        }
        slab(P(-1.192,1.432,-3.797),P(0.146,0.055,1.384),bone)
        for n in stage.childNodes.dropFirst(pianoStart) { n.simdPosition += P(-1.74,0.17,-12.96) }
        let chair = SCNNode()
        box(chair,P(0,0.392,0),P(0.591,0.12,0.465),velvet,0.054)
        box(chair,P(0,0.683,0.216),P(0.607,0.694,0.126),velvet,0.06).simdEulerAngles.x = 0.115
        for s in signs {
            box(chair,P(s*0.304,0.285,0),P(0.052,0.57,0.28),wood)
            box(chair,P(s*0.304,0.582,0),P(0.077,0.056,0.507),oak)
        }
        let bank = SCNNode()
        for i in -15...15 where abs(i) != 6 && abs(i) != 7 {
            let x = Float(i)*0.721
            let seat = chair.clone()
            seat.simdPosition = P(x,0,0.0094*x*x)
            seat.simdEulerAngles.y = x*0.0188
            bank.addChildNode(seat)
        }
        // Bake each seat transform into the row before instancing it.
        let seats = SCNNode()
        for seat in bank.childNodes {
            for piece in seat.childNodes {
                let part = piece.clone()
                part.geometry = piece.geometry?.copy() as? SCNGeometry
                part.simdTransform = seat.simdTransform * piece.simdTransform
                seats.addChildNode(part)
            }
        }
        let row = seats.flattenedClone()
        for j in -13...19 {
            let z = Float(j)*1.115
            let rise = max(0,Float(j-4)*0.118)
            if rise > 0 { slab(P(0,rise/2,z+0.41),P(23.04,rise,1.981),wood) }
            if abs(j) <= 2 {
                for seat in bank.childNodes {
                    let p = seat.simdPosition+P(0,0,z)
                    if simd_length(p)>2.25 || simd_length(p)<0.01 {
                        let n = seat.clone()
                        n.simdPosition = p
                        stage.addChildNode(n)
                    }
                }
            } else {
                let n = row.clone()
                n.simdPosition = P(0,rise,z)
                stage.addChildNode(n)
            }
        }
    }
    private func buildRoom() {
        let stone = material(0xb9b6af)
        stone.diffuse.contents = texture(0xb9b6af,weave:false)
        let plaster = material(0xd2d0cc)
        let oak = material(0x99775e)
        let shadow = material(0x4c433c)
        let cove = material(0xffe5ba)
        cove.emission.contents = color(0xffd9a6)
        lamps.append(cove)
        box(room,P(0,-1.26,0),P(6.84,0.12,6.84),stone)
        let rug = material(0x989696,0.98)
        rug.roughness.contents = texture(0xebebeb,weave:true)
        rug.diffuse.contents = texture(0x989696,weave:true)
        box(room,P(0,-1.192,-0.3),P(3.55,0.016,3.45),rug,0.007)
        room.addChildNode(ceiling)
        box(ceiling,P(0,1.96,0),P(6.84,0.1,6.84),plaster)
        for i in 0..<4 {
            let wall = SCNNode()
            room.addChildNode(wall)
            wall.simdEulerAngles.y = Float(i)*Float.pi/2
            box(wall,P(0,0.35,-3.39),P(6.84,3.12,0.1),plaster)
            box(wall,P(0,-1.15,-3.325),P(6.68,0.1,0.03),stone)
            box(wall,P(0,1.82,-3.26),P(6.68,0.18,0.16),plaster)
            box(wall,P(0,1.724,-3.24),P(6.58,0.012,0.08),cove,0.003)
            if i%2 == 0 {
                for sign:Float in [-1,1] {
                    let x = sign*2.57
                    box(wall,P(x,0.26,-3.31),P(0.85,2.88,0.05),shadow)
                    for j in -6...6 {
                        box(wall,P(x+Float(j)*0.064,0.26,-3.27),P(0.049,2.88,0.04),oak,0.004)
                    }
                }
            }
        }
        box(media,P(0,0.51,-3.255),P(2.8,1.58,0.09),material(0x171a1e),0.028)
        let glass = material(0x333b49,0.38,0.12)
        glass.emission.contents = color(0x121a24)
        box(media,P(0,0.51,-3.205),P(2.74,1.52,0.012),glass,0.005)
        box(media,P(0,-0.745,-3.045),P(3.73,0.29,0.52),oak,0.024)
        box(media,P(0,-0.9,-3.06),P(3.52,0.013,0.28),cove,0.004)
        for x:Float in [-0.93,0,0.93] {
            box(media,P(x,-0.745,-2.784),P(0.007,0.265,0.004),shadow,0.001)
        }
    }
    private let records = SCNNode(), garden = SCNNode(), lamp = SCNLight()
    private let displayInk = SCNMaterial()
    nonisolated static func scaledDistance(area:Float, metres:Float) -> Float {
        area > 0 ? min(5,max(0.5,metres))*sqrt(area/32) : 0
    }
    private func positionCorners() {
        let half = high.x
        let scale = min(1.24,half/2.34)
        for (root,side) in [(records,Float(1)),(garden,Float(-1))] {
            root.simdScale = P(scale,min(1,scale),scale)
            root.simdPosition = P(side*(half-0.42*scale),-1.2,low.z*0.53)
        }
    }
    private func contact(_ parent:SCNNode,_ p:P,_ width:CGFloat,_ depth:CGFloat) {
        let plane = SCNPlane(width:width,height:depth)
        let mat = SCNMaterial()
        mat.lightingModel = .constant
        mat.diffuse.contents = NSColor.black
        mat.writesToDepthBuffer = false
        mat.shaderModifiers = [.fragment: """
        #pragma transparent
        #pragma body
        float2 xy = abs(_surface.diffuseTexcoord * 2.0 - 1.0);
        float d = length(max(xy - float2(0.38,0.25),float2(0.0)));
        _output.color = float4(0.0,0.0,0.0,0.52*(1.0-smoothstep(0.0,0.62,d)));
        """]
        let n = add(parent,plane,p,mat)
        n.simdEulerAngles.x = -.pi/2
        n.castsShadow = false
    }
    private func furnish() {
        records.name = "VinylCorner"
        garden.name = "ReadingCorner"
        scene.rootNode.addChildNode(records)
        scene.rootNode.addChildNode(garden)
        positionCorners()
        let oak = material(0xc6905e,0.63), edge = material(0x795038)
        let black = material(0x191c21,0.72), brass = material(0xba9161,0.41,0.45)
        let cabinet = SCNNode()
        records.addChildNode(cabinet)
        cabinet.simdPosition.z = -0.17
        cabinet.simdEulerAngles.y = -.pi/2
        contact(cabinet,P(0,0.006,0),2.25,0.85)
        for x:Float in [-0.63,0.63] {
            for z:Float in [-0.15,0.15] {
                box(cabinet,P(x,0.06,z),P(0.052,0.12,0.052),edge)
            }
        }
        box(cabinet,P(0,0.32,-0.203),P(1.54,0.42,0.025),edge)
        for y:Float in [0.12,0.53] { box(cabinet,P(0,y,0),P(1.58,0.044,0.46),oak) }
        for j in 0..<4 {
            box(cabinet,P(Float(j)*0.51-0.765,0.325,0),P(0.035,0.37,0.44),oak)
        }
        let sleeves = [0x394e60,0xd7b57e,0x836251,0xc27558,0xf1dbbd,0x596e63,0x30343a,0xb6b0a2].map { material($0) }
        for section in 0..<3 {
            for i in 0..<17 {
                let x = Float(section-1)*0.51 + Float(i-8)*0.025
                let h:Float = 0.31+Float((i*7+section)%4)*0.007
                let m = sleeves[(i*5+section*3+i/4)%8]
                box(cabinet,P(x,0.142+h/2,0.026),P(0.022,h,0.33),m,0.001)
            }
        }
        box(cabinet,P(0,0.59,0),P(0.61,0.073,0.403),black)
        let platter = SCNCylinder(radius:0.176,height:0.018)
        add(cabinet,platter,P(-0.072,0.637,0),material(0x141418,0.29))
        add(cabinet,SCNCylinder(radius:0.055,height:0.004),P(-0.072,0.648,0),material(0xb96139))
        for r:CGFloat in [0.095,0.129,0.153] {
            add(cabinet,SCNTorus(ringRadius:r,pipeRadius:0.0013),P(-0.072,0.647,0),material(0x393939))
        }
        bar(cabinet,P(0.21,0.66,-0.12),P(0.075,0.66,0.059),0.008,brass)
        let cover = material(0xb3d1e4,0.12)
        cover.lightingModel = .constant
        cover.diffuse.contents = color(0xb3d1e4).withAlphaComponent(0.14)
        cover.isDoubleSided = true
        cover.writesToDepthBuffer = false
        let lid = SCNNode()
        cabinet.addChildNode(lid)
        lid.opacity = 0.28
        lid.simdPosition = P(0,0.634,-0.2)
        lid.simdEulerAngles.x = -1.05
        box(lid,P(0,0.056,0.198),P(0.604,0.008,0.396),cover,0.002).renderingOrder = 1
        let lip = material(0x8d9fa8,0.24)
        for side:Float in [-1,1] {
            box(lid,P(side*0.298,0.031,0.198),P(0.006,0.054,0.396),cover,0.002)
            bar(lid,P(side*0.298,0.056,0),P(side*0.298,0.056,0.393),0.003,lip)
        }
        bar(lid,P(-0.298,0.056,0.393),P(0.298,0.056,0.393),0.004,lip)
        let guitar = SCNNode()
        records.addChildNode(guitar)
        guitar.simdPosition = P(-0.055,0.25,1.04)
        guitar.simdEulerAngles.y = -0.76
        guitar.simdEulerAngles.x = -0.17
        guitar.simdEulerAngles.z = -0.12
        let spruce = material(0xd59a53,0.6)
        for (y,w,h) in [(Float(0),Float(0.188),Float(0.179)),(0.216,0.144,0.139)] {
            oval(guitar,P(0,y,0),P(w,h,0.065),edge)
            oval(guitar,P(0,y,0.027),P(w*0.97,h*0.98,0.049),spruce)
        }
        box(guitar,P(0,0.118,0.028),P(0.21,0.18,0.073),spruce,0.034)
        box(guitar,P(0,0.502,0.048),P(0.055,0.48,0.043),edge)
        box(guitar,P(0,0.753,0.042),P(0.082,0.122,0.042),spruce)
        oval(guitar,P(0,0.16,0.076),P(0.054,0.054,0.006),black)
        box(guitar,P(0,-0.021,0.077),P(0.137,0.026,0.012),edge,0.003)
        for s:Float in [-1,1] {
            bar(guitar,P(s*0.016,-0.02,0.084),P(s*0.016,0.71,0.076),0.0014,brass)
            for j in 0..<3 { oval(guitar,P(s*0.048,0.726+Float(j)*0.03,0.04),P(repeating:0.009),brass) }
            bar(records,P(s*0.17,0.015,1.12),P(0.08,0.43,0.88),0.014,black)
            bar(records,P(s*0.096,0.07,1.13),P(0.08,0.12,0.88),0.014,black)
        }
        contact(records,P(0,0.006,1),0.66,0.76)
        let pot = material(0xe5dbc9,0.91)
        let base = P(Float(0.045),0,0.25)
        contact(garden,base+P(0,0.006,0),0.87,0.86)
        add(garden,SCNCone(topRadius:0.218,bottomRadius:0.156,height:0.4),base+P(0,0.2,0),pot)
        add(garden,SCNCylinder(radius:0.21,height:0.009),base+P(0,0.402,0),edge)
        let greens = [0x215744,0x356b4c,0x244b38].map { material($0,0.67) }
        for i in 0..<9 {
            let a = Float(i)*2.4
            let rad:Float = i%3 == 0 ? 0.11 : 0.27
            let end = base+P(cos(a)*rad,0.78+Float(i%4)*0.134,sin(a)*rad)
            bar(garden,base+P(0,0.4,0),end,0.007,greens[0])
            let path = NSBezierPath()
            let outline:[CGPoint] = [CGPoint(x:0,y:0),CGPoint(x:0.09,y:0.05),CGPoint(x:0.14,y:0),CGPoint(x:0.045,y:-0.08),CGPoint(x:0.145,y:-0.039),CGPoint(x:0.14,y:-0.11),CGPoint(x:0.04,y:-0.16),CGPoint(x:0.117,y:-0.14),CGPoint(x:0.09,y:-0.21),CGPoint(x:0,y:-0.31)]
            path.move(to:.zero)
            for p in outline.dropFirst() { path.line(to:p) }
            for p in outline.reversed().dropFirst() { path.line(to:CGPoint(x:-p.x,y:p.y)) }
            path.close()
            let leaf = add(garden,SCNShape(path:path,extrusionDepth:0.004),end,greens[i%3])
            leaf.simdEulerAngles = P(-0.39-Float(i%3)*0.24,Float.pi/2-a,0.19)
        }
        let foot = P(Float(0),0,-0.65)
        add(garden,SCNCylinder(radius:0.19,height:0.025),foot+P(0,0.016,0),black)
        bar(garden,foot,foot+P(0,1.43,0),0.014,brass)
        let linen = material(0xffedce)
        linen.emission.contents = color(0xffc677)
        lamps.append(linen)
        add(garden,SCNCone(topRadius:0.174,bottomRadius:0.26,height:0.31),foot+P(0,1.43,0),linen)
        let light = SCNNode()
        lamp.type = .omni
        lamp.temperature = 2800
        lamp.color = NSColor.white
        lamp.attenuationStartDistance = 0.65
        lamp.attenuationEndDistance = 2.9
        lamp.attenuationFalloffExponent = 1.5
        light.light = lamp
        light.simdPosition = foot+P(0.07,1.22,0)
        garden.addChildNode(light)
        for sign:Float in [-1,1] {
            let x = sign*1.61
            box(media,P(x,-0.404,-3.025),P(0.24,0.392,0.251),black,0.014)
            for (y,r) in [(Float(-0.467),Float(0.084)),(-0.305,0.037)] {
                oval(media,P(x,y,-2.898),P(r,r,0.018),material(0x34373a))
                add(media,SCNTorus(ringRadius:CGFloat(r),pipeRadius:0.005),P(x,y,-2.89),material(0x686968)).simdEulerAngles.x = .pi/2
                oval(media,P(x,y,-2.878),P(r*0.38,r*0.38,0.006),black)
            }
        }
        displayInk.diffuse.contents = color(0x92a6ac)
        displayInk.emission.contents = color(0xe1b784)
        let wave = NSBezierPath()
        for i in -52...52 {
            let t = Double(i)
            let h = 0.015+0.26*exp(-t*t/880)*abs(sin(t*0.24)*cos(t*0.44))
            wave.appendRoundedRect(NSRect(x:t*0.021-0.007,y:-h,width:0.014,height:2*h),xRadius:0.005,yRadius:0.005)
        }
        add(media,SCNShape(path:wave,extrusionDepth:0.001),P(0,0.54,-3.194),displayInk).castsShadow = false
        contact(sofa,P(0,-1.18,0.04),3.15,1.58)
        for side:Float in [-1,1] {
            let pillow = material(side < 0 ? 0x819080 : 0xb6876e,0.94)
            box(sofa,P(side*0.656,-0.476,0.028),P(0.422,0.49,0.215),pillow,0.101)
                .simdEulerAngles = P(0.15,-side*0.24,-side*0.21)
        }
        let throwMat = material(0xdac2a0,0.96)
        throwMat.diffuse.contents = texture(0xdac2a0,weave:true)
        box(sofa,P(-0.61,-0.296,0.307),P(0.38,0.054,0.29),throwMat,0.025)
        box(sofa,P(-0.61,-0.533,0.448),P(0.38,0.505,0.046),throwMat,0.022)
        box(sofa,P(-0.61,-0.458,0.475),P(0.375,0.349,0.025),throwMat,0.012)
        for i in 0..<21 {
            let x = -0.786+Float(i)*0.0175
            bar(sofa,P(x,-0.78,0.45),P(x,-0.823+Float(i%3)*0.004,0.45),0.003,throwMat)
        }
    }
    private func buildListener() {
        let cloth = material(0x67696d,0.92)
        cloth.diffuse.contents = texture(0x68696e,weave:true)
        box(sofa,P(0,-1.115,0.02),P(1.87,0.16,0.71),material(0x34363b),0.045)
        box(sofa,P(0,-0.99,0.02),P(2.04,0.17,0.86),cloth,0.06)
        for s: Float in [-1,1] {
            box(sofa,P(s*0.426,-0.84,-0.075),P(0.848,0.19,0.69),cloth,0.065)
            box(sofa,P(s*0.426,-0.62,0.31),P(0.846,0.61,0.226),cloth,0.085).simdEulerAngles.x = 0.12
            box(sofa,P(s*0.942,-0.753,0.006),P(0.196,0.51,0.879),cloth,0.078)
        }
        person.addChildNode(legs)
        person.addChildNode(standing)
        standing.isHidden = true
        let ceramic = material(0xe6ded0,0.91,0.015)
        let body = material(0xb7b6b3,0.91)
        let band = material(0x232834,0.35,0.6)
        oval(person,P(0,-0.448,0.012),P(0.196,0.332,0.131),body)
        bar(person,P(0,-0.21,0),P(0,-0.08,0),0.061,ceramic)
        oval(person,.zero,P(0.108,0.143,0.117),ceramic)
        oval(person,P(0,-0.033,-0.032),P(0.092,0.108,0.09),ceramic)
        oval(person,P(0,-0.026,-0.119),P(0.016,0.022,0.014),ceramic)
        for s: Float in [-1,1] {
            bar(person,P(s*0.157,-0.243,0),P(s*0.257,-0.528,0.008),0.065,body)
            bar(person,P(s*0.257,-0.528,0.008),P(s*0.134,-0.55,-0.283),0.044,ceramic)
            oval(person,P(s*0.127,-0.55,-0.313),P(0.046,0.037,0.07),ceramic)
            bar(legs,P(s*0.092,-0.653,0),P(s*0.15,-0.652,-0.456),0.092,body)
            bar(legs,P(s*0.15,-0.652,-0.456),P(s*0.18,-1.09,-0.535-s*0.05),0.065,body)
            oval(legs,P(s*0.18,-1.134,-0.595-s*0.05),P(0.078,0.066,0.141),ceramic)
            bar(standing,P(s*0.092,-0.653,0),P(s*0.132,-1.098,0.014),0.087,body)
            bar(standing,P(s*0.132,-1.098,0.014),P(s*0.165,-1.556,0),0.067,body)
            oval(standing,P(s*0.165,-1.581,-0.068),P(0.084,0.069,0.148),ceramic)
            oval(person,P(s*0.112,0,0),P(0.04,0.078,0.068),band)
            oval(person,P(s*0.145,0,0),P(0.013,0.056,0.048),material(0x66788d,0.34,0.6))
        }
        for j in 0..<18 {
            func arc(_ index:Int) -> P {
                let a = Float(index)*Float.pi/18
                return P(0.125*cos(a),0.161*sin(a),0)
            }
            bar(person,arc(j),arc(j+1),0.012,band)
        }
    }
    public enum Category: Int, CaseIterable { case vocal, instrument, ambience }
    private let aura = SCNMaterial()
    private func buildField() {
        grid.isHidden = true
        objects.addChildNode(grid)
        let ink = material(0x89c4d4)
        ink.lightingModel = .constant
        ink.transparency = 0.24
        ink.writesToDepthBuffer = false
        var vertices = [SCNVector3]()
        var edges = [Int32]()
        for circle in 0..<15 {
            let start = Int32(vertices.count)
            let lat = Float(circle-3)*Float.pi/8
            for i in 0..<80 {
                let a = Float(i)*Float.pi/40
                let p = circle < 7 ? P(cos(a)*cos(lat),sin(lat),sin(a)*cos(lat))
                    : P(cos(a)*cos(lat),sin(a),cos(a)*sin(lat))
                vertices.append(SCNVector3(p*1.2))
                edges.append(start+Int32(i))
                edges.append(start+Int32((i+1)%80))
            }
        }
        let lines = SCNGeometry(sources:[SCNGeometrySource(vertices:vertices)],
                               elements:[SCNGeometryElement(indices:edges,primitiveType:.line)])
        add(grid,lines,.zero,ink).castsShadow = false
        // View-space shading keeps all sources the same hue under both rim lights.
        let core = SCNMaterial()
        core.lightingModel = .constant
        core.diffuse.contents = color(0x59ccff)
        core.shaderModifiers = [.surface: """
        #pragma body
        float3 n = normalize(_surface.normal);
        float facing = saturate(dot(n, normalize(_surface.view)));
        float light = saturate(0.5 + 0.5 * dot(n, normalize(float3(-0.42,0.72,0.56))));
        float3 blue = mix(float3(0.006,0.145,0.40),float3(0.23,0.78,1.0),light*light);
        float glint = pow(saturate(dot(n,normalize(float3(-0.32,0.43,0.88)))),24.0);
        _surface.diffuse.rgb = blue + float3(0.42,0.51,0.54)*glint
            + float3(0.16,0.52,0.64)*pow(1.0-facing,2.2);
        """]
        let sphere = SCNSphere(radius:0.79)
        sphere.segmentCount = 32
        core.readsFromDepthBuffer = false
        core.writesToDepthBuffer = false
        aura.readsFromDepthBuffer = false
        sphere.firstMaterial = core
        let glow = SCNPlane(width:3.4,height:3.4)
        aura.lightingModel = .constant
        let bitmap = NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:96,pixelsHigh:96,
            bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,
            bytesPerRow:384,bitsPerPixel:32)!
        let pixels = bitmap.bitmapData!
        for y in 0..<96 {
            for x in 0..<96 {
                let r = hypot(Double(x)-47.5,Double(y)-47.5)/47.5
                let k = pow(max(0,1-r*r),4)
                let i = (y*96+x)*4
                pixels[i] = UInt8(86*k)
                pixels[i+1] = UInt8(202*k)
                pixels[i+2] = UInt8(255*k)
                pixels[i+3] = UInt8(255*k)
            }
        }
        let image = NSImage(size:NSSize(width:96,height:96))
        image.addRepresentation(bitmap)
        aura.diffuse.contents = image
        aura.writesToDepthBuffer = false
        aura.blendMode = .alpha
        glow.firstMaterial = aura
        for i in 0..<24 {
            let n = SCNNode()
            n.name = "Object-\(i)"
            objects.addChildNode(n)
            let bead = SCNNode(geometry:sphere)
            bead.renderingOrder = 200
            bead.castsShadow = false
            n.addChildNode(bead)
            let halo = SCNNode(geometry:glow)
            halo.constraints = [SCNBillboardConstraint()]
            halo.castsShadow = false
            halo.renderingOrder = 2
            n.addChildNode(halo)
            n.isHidden = true
            balls.append(n)
        }
    }
    public func setCategory(id:Int, category:Category) {
        guard balls.indices.contains(id) else { return }
        balls[id].childNodes[0].name = ["人声","乐器","环境声"][category.rawValue]
    }
    public func applyTheme(isDarkMode darkMode:Bool) {
        guard dark != darkMode else { return }
        dark = darkMode
        scene.background.contents = color(darkMode ? 0x101622 : 0xedeff2)
        lamp.intensity = garden.isHidden ? 0 : (darkMode ? 2.2 : 1.6)
        displayInk.emission.intensity = darkMode ? 0.27 : 0.14
        ambient.intensity = darkMode ? 175 : 570
        key.intensity = darkMode ? 490 : 1120
        warm.intensity = darkMode ? 2 : 0
        cool.intensity = darkMode ? 2.5 : 0
        for m in lamps { m.emission.intensity = darkMode ? 1.45 : 0.45 }
        aura.transparency = darkMode ? 0.35 : 0.18
    }
    public func showReference(grid visible:Bool) {
        grid.isHidden = !visible
    }
    public func setPreset(_ preset:RoomPreset, distance:Float) {
        configureRoom(area:preset.area,distance:distance,venue:preset.venue)
    }
    public func configureRoom(area requested: Float, distance metres: Float, venue: Venue = .home) {
        let value:Float = requested > 0 ? min(venue == .hall ? 1500 : 200,max(10,requested)) : 0
        let next:Venue = value == 0 ? .home : venue
        let changed = self.venue != next
        referenceDistance = Self.scaledDistance(area:value, metres:metres)
        guard value != area || changed else { return }
        selectVenue(next)
        area = value
        let preset = next.preset
        let d = preset?.dimensions(value)
        let width:Float = d?.x ?? (value > 0 ? sqrt(value/1.35) : 6.68)
        let depth:Float = d?.z ?? (value > 0 ? width*1.35 : 6.68)
        let height:Float = d?.y ?? (value > 0 ? 2.4+0.14*width+0.015*value : 3.11)
        let offset:Float = value > 0 ? depth*0.04 : 0
        let ear:Float = preset?.ear ?? 1.2
        low = P(-width/2,-ear,offset-depth/2)
        high = P(width/2,height-ear,offset+depth/2)
        if let preset {
            let k = sqrt(value/preset.area)
            stage.simdScale = P(k,1,k)
            stage.simdPosition = P(0,-ear,0)
        } else {
            positionCorners()
            room.simdScale = P(width/6.68,height/3.11,depth/6.68)
            room.simdPosition = P(0,1.2*(room.simdScale.y-1),offset)
        }
        grid.simdScale = P(repeating:min(1,width/2.7))
        orbit(transition:changed)
    }
    public func showReflections(slot:Int?, amount:Float) {
        guard let slot, balls.indices.contains(slot), area > 0, amount > 0, !balls[slot].isHidden else {
            for n in paths where !n.isHidden { n.isHidden = true }
            return
        }
        let source = simd_clamp(balls[slot].simdPosition,low+0.01,high-0.01)
        for face in 0..<6 {
            let k = face/2
            let wall = face%2 == 0 ? low[k] : high[k]
            var image = source
            image[k] = 2*wall-source[k]
            let hit = image*(wall/image[k])
            for j in 0..<2 {
                let n = paths[2*face+j]
                let origin = j == 0 ? source : P.zero
                let delta = hit-origin
                let length = simd_length(delta)
                n.isHidden = length < 0.001
                if n.isHidden { continue }
                n.simdPosition = (origin+hit)/2
                n.simdOrientation = simd_quatf(from:P(0,1,0),to:delta/length)
                n.simdScale = P(0.0016,length,0.0016)
                n.opacity = CGFloat(min(0.78,amount*(0.4+simd_length(source)/simd_length(image))))
            }
        }
    }
    fileprivate var angles: SIMD2<Float> { SIMD2(yaw,tilt) }
    fileprivate func drag(from initial: SIMD2<Float>, displacement: CGPoint, scale: Float) {
        yaw = (initial.x - Float(displacement.x)*scale).truncatingRemainder(dividingBy:2 * .pi)
        tilt = min(1.42,max(-0.12,initial.y - Float(displacement.y)*scale*0.72))
        orbit()
    }
    private var cameraMove:Task<Void,Never>?
    public func orbit(dx:Float = 0, dy:Float = 0, magnification:Float = 1,
                      viewport:CGSize? = nil, reset:Bool = false, transition:Bool = false) {
        if let size = viewport, size.height > 0 { aspect = max(0.1,Float(size.width/size.height)) }
        yaw = reset ? 0 : (yaw+dx).truncatingRemainder(dividingBy:2 * .pi)
        tilt = reset ? 0.115 : min(1.49,max(-0.18,tilt+dy))
        zoom = reset ? 1 : min(3.5,max(0.75,zoom*magnification))
        SCNTransaction.begin()
        cameraMove?.cancel()
        SCNTransaction.disableActions = true
        let previous = simd_length(camera.simdPosition)
        let oldFOV = camera.camera?.fieldOfView ?? 60
        let dir = P(sin(yaw)*cos(tilt),sin(tilt),cos(yaw)*cos(tilt))
        var range: Float = area > 0 ? 2.98*sqrt(sqrt(area/32)) : 2.98
        for k in [0,2] where abs(dir[k]) > 0.001 {
            range = min(range, (dir[k] > 0 ? high[k]-0.18 : low[k]+0.18)/dir[k])
        }
        if venue != .home && dir.y > 0.001 { range = min(range,(high.y-0.21)/dir.y) }
        let target = range
        let start = previous
        // Clip the rear wall while the orbit moves inside a smaller room.
        camera.camera?.zNear = transition ? max(0.05,Double(start-target)+0.05) : 0.05
        camera.simdPosition = dir*(transition ? start : target)
        camera.simdOrientation = simd_quatf(angle:yaw,axis:P(0,1,0)) *
            simd_quatf(angle:-tilt,axis:P(1,0,0))
        camera.camera?.fieldOfView = CGFloat(2*atan(max(0.56,0.68/aspect,(venue == .home ? 1.55 : 1.05)/range)/zoom)*180/Float.pi)
        if transition, let lens = camera.camera {
            let fov = lens.fieldOfView
            lens.fieldOfView = oldFOV
            cameraMove = Task { @MainActor [weak camera] in
                let clock = ContinuousClock.now
                while let camera, !Task.isCancelled {
                    let elapsed = clock.duration(to:.now).components
                    let t = min(1,Float(elapsed.seconds)*2.5+Float(elapsed.attoseconds)/4e17)
                    let u = t*t*(3-2*t)
                    SCNTransaction.begin()
                    SCNTransaction.disableActions = true
                    let current = start+(target-start)*u
                    camera.simdPosition = dir*current
                    lens.zNear = t >= 1 ? 0.05 : max(0.05,Double(current-target)+0.05)
                    lens.fieldOfView = oldFOV+(fov-oldFOV)*CGFloat(u)
                    SCNTransaction.commit()
                    if t >= 1 { break }
                    try? await Task.sleep(for:.milliseconds(16))
                }
            }
        }
        ceiling.simdPosition.y = max(0,camera.simdPosition.y-high.y+0.5)/room.simdScale.y
        SCNTransaction.commit()
    }
    // Degrees, positive azimuth to the listener's left. Radius in metres.
    public func updateObjectPosition(id:Int, azimuth:Float, elevation:Float, radius:Float, activeLevel:Float) {
        guard balls.indices.contains(id) else { return }
        let n = balls[id]
        guard azimuth.isFinite, elevation.isFinite, radius.isFinite, activeLevel.isFinite,
              activeLevel > 0.0001 else { n.isHidden = true; return }
        let a = azimuth.truncatingRemainder(dividingBy:360)*Float.pi/180
        let e = min(90,max(-90,elevation))*Float.pi/180
        let dir = P(-sin(a)*cos(e),sin(e),-cos(a)*cos(e))
        var r = max(0,radius)
        if referenceDistance > 0 {
            r *= referenceDistance
            var wall = Float.infinity
            for k in 0..<3 where abs(dir[k]) > 0.001 {
                wall = min(wall,(dir[k] > 0 ? high[k] : low[k])/dir[k])
            }
            let knee = wall*0.5, span = wall*0.25
            if r > knee { r = knee + span*(r-knee)/(span+(r-knee)) }
        }
        let p = dir*r
        let level = sqrt(min(1,activeLevel))
        let size = (0.029+0.069*level)*max(1,min(2.6,referenceDistance/1.6))
        n.childNodes[1].opacity = CGFloat(0.25+0.75*level)
        let blend:Float = n.isHidden ? 1 : 0.38
        n.simdPosition += (p-n.simdPosition)*blend
        n.simdScale += (P(repeating:size)-n.simdScale)*blend
        n.isHidden = false
    }
    public func demoFrame(seconds:Double) {
        let t = Float(seconds)
        for i in 0..<24 {
            let a = Float(i)*15
            let phase = a*Float.pi/180
            let el = 31*sin(phase*3+t*0.85)+13*cos(phase*2-t*0.4)
            updateObjectPosition(id:i,azimuth:a+t*22,elevation:el,
                radius:1.08+0.24*cos(t+phase*4),activeLevel:0.47+0.42*sin(t*2+phase*5))
        }
    }
}


@MainActor final class OrbitRoomHost: SCNView {
    var model: VirtualListeningScene? {
        didSet {
            scene = model?.scene
            pointOfView = model?.camera
            allowsCameraControl = false
            preferredFramesPerSecond = 60
            model?.orbit(viewport:bounds.size)
        }
    }
    private struct Drag {
        let start: NSPoint
        let angles: SIMD2<Float>
        let scale: Float
        var moved = false
    }
    private var drag: Drag?
    override func layout() {
        super.layout()
        if previousSize != bounds.size {
            previousSize = bounds.size
            model?.orbit(viewport:bounds.size)
        }
    }
    private var previousSize = CGSize.zero
    override func mouseDown(with event:NSEvent) {
        guard let model else { return }
        let fov = Float(model.camera.camera?.fieldOfView ?? 58) * .pi / 180
        let sensitivity = min(0.0038, 1.5*fov/Float(max(320,bounds.height)))
        drag = Drag(start:event.locationInWindow,angles:model.angles,scale:sensitivity)
    }
    private func move(_ point:NSPoint) {
        guard let d = drag else { return }
        let offset = CGPoint(x:point.x-d.start.x,y:point.y-d.start.y)
        guard d.moved || hypot(offset.x,offset.y) >= 2 else { return }
        drag?.moved = true
        model?.drag(from:d.angles,displacement:offset,scale:d.scale)
        needsDisplay = true
    }
    override func mouseDragged(with event:NSEvent) { move(event.locationInWindow) }
    override func mouseUp(with event:NSEvent) {
        move(event.locationInWindow)
        if drag?.moved == false && event.clickCount == 2 {
            model?.orbit(reset:true)
            needsDisplay = true
        }
        drag = nil
    }
    override func magnify(with event:NSEvent) {
        guard drag == nil else { return }
        model?.orbit(magnification:Float(1+event.magnification))
    }
    override func scrollWheel(with event:NSEvent) {
        guard drag == nil else { return }
        if event.hasPreciseScrollingDeltas && !event.modifierFlags.contains(.option) {
            super.scrollWheel(with:event)
        } else {
            model?.orbit(magnification:exp(Float(event.scrollingDeltaY)*0.05))
        }
    }
}
