import AppKit
import simd
import SceneKit
@main struct Check {
 @MainActor static func main() throws {
  _ = NSApplication.shared
  let m = VirtualListeningScene()
  let v = OrbitRoomHost(frame:NSRect(x:0,y:0,width:820,height:560),options:nil)
  v.model = m
  v.pointOfView = m.camera
  v.antialiasingMode = .multisampling4X
  m.orbit(viewport:v.bounds.size)
  let corner = m.scene.rootNode.childNode(withName:"VinylCorner",recursively:true)!
  for area:Float in [0,10,16,24,32,40,65,100,180,200,0] {
    m.configureRoom(area:area,distance:1)
    precondition(Float(corner.boundingBox.max.y)*corner.simdScale.y <= 1.1)
    precondition(m.scene.rootNode.childNode(withName:"SofaNode",recursively:true)!.simdPosition == .zero)
  }
  m.configureRoom(area:40,distance:1.6)
  let pose = m.camera.simdTransform
  let radius = m.referenceDistance
  for venue in VirtualListeningScene.Venue.allCases + [.mix,.home] {
    m.configureRoom(area:40,distance:1.6,venue:venue)
    m.orbit()
    precondition(m.venue == venue && m.camera.simdTransform == pose && m.referenceDistance == radius)
    let root = m.scene.rootNode
    precondition(root.childNodes.filter { $0.name?.hasPrefix("Venue-") == true }.count == (venue == .home ? 0 : 1))
  }
  let marker = m.scene.rootNode.childNode(withName:"Object-0",recursively:true)!
  for preset in RoomPreset.allCases + [.near] {
    let start = simd_length(m.camera.simdPosition)
    m.setPreset(preset,distance:preset.baseDistance)
    precondition(abs(simd_length(m.camera.simdPosition)-start)<0.0001)
    RunLoop.main.run(until:Date().addingTimeInterval(0.53))
    precondition(m.camera.camera!.zNear == 0.05)
    precondition(m.scene.rootNode.childNode(withName:"Object-0",recursively:true) === marker)
    precondition(m.camera.simdPosition.z < preset.size.z*0.54)
    m.demoFrame(seconds:0.5)
  }
  m.configureRoom(area:0,distance:1)
  m.orbit()
  let initial = m.camera.simdPosition
  precondition(m.scene.rootNode.childNode(withName:"SpeakerArrayNode",recursively:true) == nil)
  for i in 0..<360 {
    m.orbit(dx:Float.pi/180,dy:i < 180 ? 0.012 : -0.012)
    let p = m.camera.simdPosition
    precondition(abs(p.x)<3.34 && abs(p.z)<3.34 && p.y > -1.2)
    precondition(abs(simd_length(p)-2.98)<0.001)
  }
  m.orbit(reset:true)
  precondition(simd_distance(initial,m.camera.simdPosition)<0.0001)
  func send(_ type:NSEvent.EventType,_ x:Int,_ y:Int,_ clicks:Int = 1) {
    let event = NSEvent.mouseEvent(with:type,location:NSPoint(x:x,y:y),modifierFlags:[],
        timestamp:0,windowNumber:0,context:nil,eventNumber:1,clickCount:clicks,pressure:1)!
    switch type {
    case .leftMouseDown: v.mouseDown(with:event)
    case .leftMouseDragged: v.mouseDragged(with:event)
    default: v.mouseUp(with:event)
    }
  }
  for size in [CGSize(width:480,height:310),CGSize(width:1200,height:760)] {
    v.setFrameSize(size)
    m.orbit(viewport:size,reset:true)
    send(.leftMouseDown,200,180)
    for step in 1...100 {
      send(.leftMouseDragged,201+step,180)
      precondition(m.camera.simdPosition.x < 0)
      precondition(abs(m.camera.simdWorldRight.y)<0.0001)
      precondition(simd_dot(m.camera.simdWorldFront,simd_normalize(-m.camera.simdPosition)) > 0.9999)
    }
    let end = m.camera.simdPosition
    send(.leftMouseDragged,200,1600)
    send(.leftMouseDragged,200,-1600)
    send(.leftMouseDragged,200,180)
    precondition(simd_distance(initial,m.camera.simdPosition)<0.0001)
    send(.leftMouseUp,301,180)
    send(.leftMouseDragged,500,300)
    precondition(simd_distance(end,m.camera.simdPosition)<0.0001)
    send(.leftMouseDown,300,180,2)
    precondition(simd_distance(end,m.camera.simdPosition)<0.0001)
    send(.leftMouseUp,300,180,2)
    precondition(simd_distance(initial,m.camera.simdPosition)<0.0001)
    print("PASS drag",size)
  }
  m.updateObjectPosition(id:0,azimuth:0,elevation:0,radius:1,activeLevel:0)
  m.updateObjectPosition(id:0,azimuth:90,elevation:0,radius:1,activeLevel:1)
  let n = m.scene.rootNode.childNode(withName:"Object-0",recursively:true)!
  precondition(abs(n.simdPosition.x+1)<0.001)
  for (area,expected): (Float,Float) in [(16,0.70710678),(32,1),(65,1.4252193),(100,1.767767),(200,2.5)] {
    m.configureRoom(area:area,distance:1)
    for _ in 0..<40 { m.updateObjectPosition(id:0,azimuth:0,elevation:0,radius:1,activeLevel:1) }
    precondition(abs(n.simdPosition.z+expected)<0.0001)
    print("Room",area,"distance",-n.simdPosition.z)
  }
  m.configureRoom(area:128,distance:1)
  for r:Float in [0.25,0.5,1,1.5] {
    for _ in 0..<40 { m.updateObjectPosition(id:0,azimuth:0,elevation:0,radius:r,activeLevel:1) }
    precondition(abs(n.simdPosition.z+2*r)<0.0001)
    print("Radius",r,"metres",-n.simdPosition.z)
  }
  for _ in 0..<40 { m.updateObjectPosition(id:0,azimuth:0,elevation:-90,radius:2,activeLevel:1) }
  precondition(-n.simdPosition.y < 0.90 && -n.simdPosition.y > 0.60)
  m.configureRoom(area:200,distance:5)
  var lastRadius:Float = 0
  for r:Float in [0.25,0.5,1,1.5,2] {
    for _ in 0..<40 { m.updateObjectPosition(id:0,azimuth:90,elevation:0,radius:r,activeLevel:1) }
    let metres = -n.simdPosition.x
    precondition(metres > lastRadius && metres < 0.75*sqrt(200.0/1.35)/2)
    print("Side radius",r,"distance",metres)
    lastRadius = metres
  }
  m.configureRoom(area:0,distance:2)
  for i in 0..<90 { m.demoFrame(seconds:Double(i)/30) }
  precondition(n.parent!.childNodes.filter { !$0.isHidden && $0.name != nil }.count == 24)
  if CommandLine.arguments.contains("--movie") {
   m.applyTheme(isDarkMode:true)
   for i in 0..<150 {
    autoreleasepool {
     m.demoFrame(seconds:3+Double(i)/30)
     let img = v.snapshot()
     let file = String(format:"build/RoomProbe/frames/%03d.png",i)
     try! NSBitmapImageRep(data:img.tiffRepresentation!)!.representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:file))
    }
   }
  }
  for dark in [true,false] {
   m.applyTheme(isDarkMode:dark)
   let img = v.snapshot()
   try NSBitmapImageRep(data:img.tiffRepresentation!)!.representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:"build/RoomProbe/InteriorDemo-\(dark).png"))
  }
 }
}
