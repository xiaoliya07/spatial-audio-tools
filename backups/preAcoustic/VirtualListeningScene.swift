import AppKit
import Combine
import SceneKit
import simd

private typealias P = SIMD3<Float>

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
    }
    private let media = SCNNode()
    private var sets = [Venue:SCNNode]()
    public private(set) var venue = Venue.home

    private func fitProps() {
        guard let set = sets[venue] else { return }
        let scale = room.simdScale
        for node in set.childNodes where node.name == "Proportional" {
            let limit: Float = venue == .hall ? 1.06 : venue == .live ? 1.22 : 2
            let unit = min(limit,scale.x,scale.y)
            node.simdScale = P(repeating:unit)/scale
        }
    }
    private func selectVenue(_ next:Venue) {
        guard next != venue else { return }
        SCNTransaction.begin()
        SCNTransaction.disableActions = true
        defer { SCNTransaction.commit() }
        sets[venue]?.removeFromParentNode()
        venue = next
        media.isHidden = next != .home && next != .near
        records.isHidden = media.isHidden
        garden.isHidden = media.isHidden
        lamp.intensity = garden.isHidden ? 0 : (dark == true ? 2.2 : 1.6)
        guard next != .home else { return }
        if let node = sets[next] { room.addChildNode(node); return }
        let stage = SCNNode()
        stage.name = "Venue-" + next.rawValue
        sets[next] = stage
        room.addChildNode(stage)
        let oak = material(0xaf815c), walnut = material(0x714b37)
        let iron = material(0x232327,0.45,0.25), felt = material(0x454449,0.96)
        let linen = material(0xb9ad9c,0.96), brass = material(0xd2a570,0.38,0.48)
        let light = material(0xffdfad)
        light.emission.contents = color(0xffba72)
        light.emission.intensity = dark == true ? 1.45 : 0.45
        lamps.append(light)
        func panel(_ x:Float,_ y:Float,_ z:Float,_ w:Float,_ h:Float,_ d:Float,_ m:SCNMaterial) {
            box(stage,P(x,y,z),P(w,h,d),m,CGFloat(min(0.018,min(w,h,d)*0.28)))
        }
        func proportional(_ start:Int, at anchor:P) {
            let group = SCNNode()
            group.name = "Proportional"
            group.simdPosition = anchor
            for child in stage.childNodes.dropFirst(start) {
                child.removeFromParentNode()
                child.simdPosition -= anchor
                group.addChildNode(child)
            }
            stage.addChildNode(group)
        }
        let sides:[Float] = [-1,1]
        for s in sides {
            for j in 0..<(next == .near ? 2 : 5) {
                let z = -2.48+Float(j)*1.14
                let fabric = next == .near ? linen : next == .hall ? oak : felt
                panel(s*3.275,0.28,z,0.12,next == .near ? 1.36 : 2.68,1.02,fabric)
                if next != .near {
                    panel(s*3.195,0.3,z-0.47,0.035,2.52,0.038,next == .mix ? oak : light)
                }
            }
        }
        switch next {
        case .home: break
        case .near:
            for s in sides {
                panel(s*1.787,0.5,-3.26,0.48,1.72,0.11,linen)
                panel(s*1.787,0.5,-3.19,0.026,1.48,0.03,oak)
            }
        case .mix:
            for j in -3...3 {
                panel(Float(j)*0.56,0.52,-3.23,0.52,2.12,0.18,j%2 == 0 ? felt : iron)
            }
            panel(0,-0.44,-2.46,4.34,0.12,1.12,oak)
            panel(0,-0.35,-2.35,3.14,0.08,0.76,iron)
            for s in sides {
                panel(s*1.77,-0.84,-2.48,0.46,0.7,0.83,walnut)
            }
            let desk = stage.childNodes.count
            for s in sides {
                panel(s*0.658,0.26,-2.89,1.29,0.81,0.095,iron)
                for j in 0..<8 {
                    let h = 0.22+0.28*abs(sin(Float(j)*1.72+s))
                    panel(s*(0.14+Float(j)*0.147),0.01+h/2,-2.836,0.102,h,0.012,j%3 == 0 ? brass : displayInk)
                }
                panel(s*1.76,0.072,-2.68,0.48,0.90,0.42,iron)
                for (y,r):(Float,Float) in [(-0.079,0.178),(0.293,0.075)] {
                    oval(stage,P(s*1.76,y,-2.459),P(r,r,0.029),linen)
                    oval(stage,P(s*1.76,y,-2.435),P(r*0.48,r*0.48,0.014),iron)
                }
            }
            for j in -11...11 {
                let x = Float(j)*0.13
                panel(x,-0.297,-2.31,0.018,0.026,0.42,felt)
                panel(x,-0.268,-2.31+sin(Float(j)*2)*0.146,0.076,0.04,0.072,linen)
                panel(x,-0.293,-2.61,0.069,0.04,0.068,j%4 == 0 ? light : displayInk)
            }
            proportional(desk,at:P(0,-0.38,-2.46))
        case .cinema:
            panel(0,0.25,-3.16,6.56,2.86,0.13,iron)
            panel(0,0.39,-3.048,5.58,2.35,0.11,light)
            panel(0,0.39,-3,5.55,2.32,0.13,iron)
            let sky = material(0x61758a)
            sky.emission.contents = color(0x25384d)
            panel(0,0.39,-2.925,5.32,2.1,0.03,sky)
            let moon = stage.childNodes.count
            oval(stage,P(1.12,0.82,-2.89),P(0.32,0.32,0.014),light)
            proportional(moon,at:P(1.12,0.82,-2.89))
            for k in 0..<3 {
                let path = NSBezierPath()
                path.move(to:NSPoint(x:-2.65,y:-0.65))
                for j in 0...60 {
                    let x = Double(j)*5.3/60-2.65
                    let t = Double(k)
                    let y = 0.34-0.28*t+0.18*sin(x*2+t*2)+0.073*cos(4*x+t)
                    path.line(to:NSPoint(x:x,y:y))
                }
                path.line(to:NSPoint(x:2.65,y:-0.65))
                path.close()
                add(stage,SCNShape(path:path,extrusionDepth:0.002),P(0,0,-2.86+Float(k)*0.02),material([0x756f79,0x424958,0x232d3c][k]))
            }
            for s in sides {
                for j in 0..<3 {
                    panel(s*2.98,-1.105,-2.2+Float(j)*1.58,0.68,0.15,1.54,iron)
                    panel(s*2.98,-1.055,-1.426+Float(j)*1.58,0.61,0.025,0.02,light)
                }
            }
        case .live, .hall:
            let concert = next == .hall
            let curtain = material(0x733d3c,0.94)
            panel(0,-1.025,-2.34,6.48,0.32,1.94,walnut)
            panel(0,-0.859,-2.34,6.5,0.045,1.96,oak)
            panel(0,-0.937,-1.362,6.34,0.026,0.022,light)
            panel(0,0.39,-3.19,6.5,2.62,0.12,concert ? walnut : iron)
            if concert {
                for j in -16...16 {
                    let x = Float(j)*0.188
                    let h = 1.28+0.91*abs(cos(x*1.53))
                    panel(x,0.49,-3.028,0.153,h,0.18,j%2 == 0 ? oak : brass)
                }
                for j in -2...2 {
                    panel(Float(j)*1.15,1.577,-2.46,1.067,0.09,1.16,oak)

                }
                for j in -2...2 {
                    let x = Float(j)*0.87
                    let seat = stage.childNodes.count
                    panel(x,-0.772,-2.19,1.21,0.12,0.78,walnut)
                    for s in sides {
                        bar(stage,P(x+s*0.36,-0.71,-2.14),P(x+s*0.36,-0.224,-2.14),0.025,iron)
                    }
                    panel(x,-0.235,-2.14,0.8,0.065,0.37,iron)
                    panel(x,-0.117,-2.31,0.8,0.23,0.055,walnut)
                    bar(stage,P(x,-0.71,-1.91),P(x,-0.054,-1.91),0.015,iron)
                    panel(x,-0.036,-1.91,0.44,0.24,0.028,iron)
                    proportional(seat,at:P(x,-0.83,-2.19))
                }
            } else {
                for s in sides {
                    for j in 0..<9 {
                        panel(s*(1.46+Float(j)*0.198),0.424,-2.985+Float(j%2)*0.067,0.224,2.5,0.23,curtain)
                    }
                    panel(s*1.96,-0.497,-2.03,0.65,0.66,0.4,iron)
                    panel(s*1.96,-0.49,-1.814,0.556,0.54,0.03,felt)
                    panel(s*1.96,-0.266,-1.794,0.42,0.02,0.012,brass)
                }
                for j in -3...3 {
                    panel(Float(j)*0.34,0.714,-3.035,0.038,0.54+0.56*abs(cos(Float(j)*0.7)),0.04,light)
                }
                let band = stage.childNodes.count
                let drum = add(stage,SCNCylinder(radius:0.319,height:0.39),P(-0.46,-0.512,-2.49),walnut)
                drum.simdEulerAngles.x = .pi/2
                oval(stage,P(-0.46,-0.512,-2.285),P(0.301,0.301,0.018),linen)
                for x:Float in [-1.03,0.11] {
                    bar(stage,P(x,-0.83,-2.48),P(x,0.018,-2.48),0.014,iron)
                    oval(stage,P(x,0.022,-2.48),P(0.235,0.024,0.235),brass)
                }
                for x:Float in [-0.72,-0.25] {
                    add(stage,SCNCylinder(radius:0.18,height:0.22),P(x,-0.13,-2.39),walnut)
                    add(stage,SCNCylinder(radius:0.186,height:0.025),P(x,-0.014,-2.39),brass)
                }
                bar(stage,P(0.64,-0.83,-1.72),P(0.64,0.15,-1.72),0.016,iron)
                bar(stage,P(0.64,0.15,-1.72),P(0.4,0.22,-1.74),0.031,iron)
                oval(stage,P(0.39,0.22,-1.74),P(0.06,0.05,0.05),felt)
                proportional(band,at:P(0,-0.83,-2.22))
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
            bar(person,P(s*0.092,-0.653,0),P(s*0.15,-0.652,-0.456),0.092,body)
            bar(person,P(s*0.15,-0.652,-0.456),P(s*0.18,-1.09,-0.535-s*0.05),0.065,body)
            oval(person,P(s*0.18,-1.134,-0.595-s*0.05),P(0.078,0.066,0.141),ceramic)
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
    public func configureRoom(area requested: Float, distance metres: Float, venue: Venue = .home) {
        let changed = self.venue != venue
        selectVenue(venue)
        let value: Float = requested > 0 ? min(200,max(10,requested)) : 0
        referenceDistance = Self.scaledDistance(area:value, metres:metres)
        guard area != value else {
            if changed { fitProps() }
            return
        }
        area = value
        let width: Float = value > 0 ? sqrt(value/1.35) : 6.68
        let depth = value > 0 ? width*1.35 : 6.68
        let height: Float = value > 0 ? 2.4+0.14*width+0.015*value : 3.11
        let offset: Float = value > 0 ? depth*0.04 : 0
        low = P(-width/2,-1.2,offset-depth/2)
        high = P(width/2,height-1.2,offset+depth/2)
        let scale = P(width/6.68,height/3.11,depth/6.68)
        positionCorners()
        room.simdScale = scale
        fitProps()
        room.simdPosition = P(0,1.2*(scale.y-1),offset)
        grid.simdScale = P(repeating:min(1,width/2.7))
        orbit()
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
    public func orbit(dx:Float = 0, dy:Float = 0, magnification:Float = 1,
                      viewport:CGSize? = nil, reset:Bool = false) {
        if let size = viewport, size.height > 0 { aspect = max(0.1,Float(size.width/size.height)) }
        yaw = reset ? 0 : (yaw+dx).truncatingRemainder(dividingBy:2 * .pi)
        tilt = reset ? 0.115 : min(1.49,max(-0.18,tilt+dy))
        zoom = reset ? 1 : min(3.5,max(0.75,zoom*magnification))
        SCNTransaction.begin()
        SCNTransaction.disableActions = true
        let dir = P(sin(yaw)*cos(tilt),sin(tilt),cos(yaw)*cos(tilt))
        var range: Float = area > 0 ? 2.98*sqrt(sqrt(area/32)) : 2.98
        for k in [0,2] where abs(dir[k]) > 0.001 {
            range = min(range, (dir[k] > 0 ? high[k]-0.18 : low[k]+0.18)/dir[k])
        }
        camera.simdPosition = dir*range
        camera.simdOrientation = simd_quatf(angle:yaw,axis:P(0,1,0)) *
            simd_quatf(angle:-tilt,axis:P(1,0,0))
        camera.camera?.fieldOfView = CGFloat(2*atan(max(0.56,0.68/aspect,1.55/range)/zoom)*180/Float.pi)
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
        model?.orbit(viewport:bounds.size)
    }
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
