import AVFoundation
import simd

@main enum JOCMonitorSmoke {
  @MainActor static func main() async throws {
    let args = CommandLine.arguments
    let source = URL(fileURLWithPath:args[1])
    let resources = URL(fileURLWithPath:args[2])
    let destination = URL(fileURLWithPath:args[3])
    let recorder = MonitorRecorder.shared
    let captureURL = destination.appendingPathComponent("HeadMotion.wav")
    precondition(!FileManager.default.fileExists(atPath: captureURL.path))
    recorder.start(captureURL)
    try await Task.sleep(for: .milliseconds(100))
    let ring = brCreate()!
    defer { brFree(ring) }
    var expected = [Float]()
    var l = [Float](repeating: 0, count: 512), r = l
    let bank = try ImpulseBank(resources.appendingPathComponent("Probe-Music97.sofa").path, 48000)
    let volume = try ImpulseBank(resources.appendingPathComponent("Probe-Volume75.sofa").path, 48000)
    func response(_ x: Float, _ y: Float, _ z: Float, focus: Float = 0, speakers: Bool = false) -> [Float] {
      let probe = brStart(48000, 1)!
      defer { brEnd(probe) }
      var input = [Float](repeating: 0, count: 512)
      input[0] = 1
      var output = [Float](repeating: 0, count: 1024)
      var settings = BRControls()
      settings.wet = 1
      settings.localization = focus
      settings.speakers = speakers ? 1 : 0
      let point = BRPoint(x:x,y:y,z:z,width:0,lfe:0)
      brRender(probe,volume.pointer,input,[point],settings,&output)
      return output
    }
    let corner = response(1.25,0.625,0.375)
    let projected = response(1,0.5,0.3)
    let clipped = response(1,0.625,0.375)
    precondition(zip(corner,projected).allSatisfy { abs($0 - $1) < 0.00001 })
    precondition(zip(corner,clipped).contains { abs($0 - $1) > 0.0001 })
    let inner = response(0.5,0.25,0.15)
    precondition(zip(inner,projected).contains { abs($0 - $1) > 0.0001 })
    print("PASS volume ray projection and interior distance")
    func peak(_ samples:[Float], _ ear:Int) -> Int {
      (0..<512).max { abs(samples[2*$0+ear]) < abs(samples[2*$1+ear]) }!
    }
    for x: Float in [-1,1] {
      let ears = response(x,1,0,focus:0.65)
      let delay = peak(ears,0)-peak(ears,1)
      precondition(Float(delay)*x > 6 && Float(delay)*x < 10)
      precondition(response(x,1,0,speakers:true) == response(x,1,0,focus:0.65,speakers:true))
      print("PASS headphone lateral delay samples", x,delay)
    }
    precondition(response(0,1,0) == response(0,1,0,focus:0.65))
    let dsp = brStart(48000, 1)!
    defer { brEnd(dsp) }
    var controls = BRControls()
    controls.wet = 1
    var rendered = [Float](repeating: 0, count: 1024)
    for i in 0..<600 {
      let motion = simd_quatf(angle: sin(Float(i)*0.02), axis: SIMD3<Float>(0,0,1))
      var points = [BRPoint(x: 0,y: 1,z: 0,width: 0,lfe: 0)]
      HeadPose.rotate(&points, by: motion)
      var samples = [Float](repeating: 0, count: 512)
      samples[0] = 0.1
      brRender(dsp,bank.pointer,samples,points,controls,&rendered)
      let count: Int32 = i == 599 ? 127 : 512
      brPush(ring,rendered,count)
      brMonitorPull(ring,&l,&r,512,48000)
      expected.append(contentsOf: rendered.prefix(Int(count)*2))
      if i % 50 == 0 { try await Task.sleep(for: .milliseconds(40)) }
    }
    recorder.stop()
    for _ in 0..<200 where recorder.running { try await Task.sleep(for: .milliseconds(10)) }
    let recorded = try AVAudioFile(forReading: captureURL)
    precondition(recorded.length * 2 == expected.count && recorded.processingFormat.sampleRate == 48000)
    let check = AVAudioPCMBuffer(pcmFormat: recorded.processingFormat,frameCapacity: UInt32(recorded.length))!
    try recorded.read(into: check)
    precondition(expected.contains { abs($0)>0.001 })
    for i in expected.indices { precondition(check.floatChannelData![i%2][i/2] == expected[i]) }
    print("PASS monitor WAV bit exact, moving head, ring wrap, partial final block", recorded.length)
    if let adm = ProcessInfo.processInfo.environment["JOC_MOTION_ADM"] {
      for (label, bank) in [("Music97", bank), ("Volume", volume)] {
        var config = BinauralSettingsConfig()
        config.sofa = bank.path
        config.diffuseEQ = false
        config.distance = false
        config.gain = 4.8
        config.lfeDelayMS = 4.2
        config.presenceDB = 1
        let engine = try BinauralDSPEngine(URL(fileURLWithPath: adm), config, bank)
        let target = destination.appendingPathComponent(label+"-Turn.wav")
        precondition(!FileManager.default.fileExists(atPath: target.path))
        recorder.start(target)
        try await Task.sleep(for: .milliseconds(100))
        let up = SIMD3<Float>(0,0,1)
        HeadPose.live.reset()
        var blocks = 0
        while engine.cursor < engine.end {
          let t = Double(engine.cursor) / Double(engine.source.rate)
          let phase = max(0,min(1,(t-2)/8))
          let yaw = Float(sin(phase*2*Double.pi)*Double.pi/3)
          HeadPose.live.update(simd_quatf(angle:yaw,axis:up),at:t)
          let (pcm, _) = try engine.next(config, tracking:true, motionTime:t)
          brPush(ring,pcm,Int32(pcm.count/2))
          brMonitorPull(ring,&l,&r,512,Int32(engine.source.rate))
          blocks += 1
          if blocks % 64 == 0 { try await Task.sleep(for:.milliseconds(45)) }
        }
        HeadPose.live.reset()
        recorder.stop()
        for _ in 0..<200 where recorder.running { try await Task.sleep(for:.milliseconds(10)) }
        let saved = try AVAudioFile(forReading:target)
        precondition(saved.length == engine.end)
        print("PASS ADM motion capture",label,saved.length)
      }
    }
    let pose = HeadPose()
    let initial = simd_quatf(angle:0.4,axis:SIMD3<Float>(0,0,1))
    pose.update(initial,at:1)
    pose.update(simd_quatf(angle:Float.pi/2+0.4,axis:SIMD3<Float>(0,0,1)),at:1.2)
    var p = [BRPoint(x:0,y:1,z:0,width:0.1,lfe:0),BRPoint(x:0,y:1,z:0,width:0,lfe:1)]
    HeadPose.rotate(&p,by:pose.current(at:1.21)!)
    precondition(abs(p[0].x-1)<0.001 && abs(p[0].y)<0.001 && p[1].x == 0 && p[0].width == 0.1)
    let front = SIMD3<Float>(0,1,0)
    let halfway = pose.current(at:1.475)!.act(front)
    precondition(abs(halfway.x - 0.707107) < 0.001)
    precondition(pose.sensorStatus(at:1.475,speakers:false).contains("回正"))
    precondition(pose.sensorStatus(at:1.21,speakers:true).contains("不应用"))
    precondition(simd_distance(pose.current(at:1.599)!.act(front),front) < 0.001)
    precondition(pose.current(at:2) == nil)
    let turned = simd_quatf(angle:Float.pi/2+0.4,axis:SIMD3<Float>(0,0,1))
    pose.update(turned,at:1.475)
    precondition(simd_distance(pose.current(at:1.475,lead:0.04)!.act(front),halfway)<0.1)
    for i in 1...25 { pose.update(turned,at:1.475+Double(i)*0.01) }
    precondition(pose.current(at:1.73)!.act(front).x > 0.999)
    pose.update(turned,at:2.3)
    precondition(simd_distance(pose.current(at:2.31)!.act(front),front) < 0.001)
    print("PASS dropout fade, speaker bypass, bounded resume and reconnect")
    pose.reset()
    precondition(pose.current(at:1.21) == nil)
    print("PASS relative rotation, recenter, LFE and stale input")
    let axis = SIMD3<Float>(0,0,1)
    for i in 0...50 {
      let sample = simd_quatf(angle: Float(i)*0.02, axis: axis)
      pose.update(i % 2 == 0 ? sample : simd_quatf(vector: -sample.vector), at: 5+Double(i)*0.01)
    }
    let raw = pose.current(at:5.5)!
    let predicted = pose.current(at:5.5,lead:0.032)!
    let field = SIMD3<Float>(0,1,0)
    let reference = simd_quatf(angle:-1.064,axis:axis).act(field)
    let before = simd_distance(raw.act(field),reference)
    let after = simd_distance(predicted.act(field),reference)
    precondition(after < before * 0.3)
    precondition(simd_distance(pose.current(at:5.57,lead:0.04)!.act(field),raw.act(field)) < 0.00001)
    precondition(pose.current(at:6,lead:0.04) == nil)
    print("PASS queued head motion",before,after)
    let asset = AVURLAsset(url:source)
    let tracks = try await asset.loadTracks(withMediaType:.audio)
    let formats = try await tracks[0].load(.formatDescriptions)
    print("System input:",formats.first?.mediaSubType as Any)
    let item = AVPlayerItem(asset:asset)
    item.allowedAudioSpatializationFormats = .multichannel
    let player = AVQueuePlayer(items:[item])
    player.isMuted = true
    for _ in 0..<100 where item.status == .unknown { try await Task.sleep(for:.milliseconds(50)) }
    precondition(item.status == .readyToPlay)
    player.removeAllItems()
    print("PASS AVQueuePlayer multichannel ready")
    for (name,path) in [("Focus",resources.appendingPathComponent("Probe-Volume75.sofa").path),("ReferenceLevel",resources.appendingPathComponent("Probe-Volume75.sofa").path),("Volume",resources.appendingPathComponent("Probe-Volume75.sofa").path),("Music",resources.appendingPathComponent("Probe-Music.sofa").path),("HRTFHQ",SystemHRTF.path)] {
      var c = BinauralSettingsConfig()
      c.sofa = path
      c.diffuseEQ = false
      c.distance = false
      c.gain = 4.8
      c.lfeDelayMS = 4.2
      c.presenceDB = name == "HRTFHQ" ? 0 : 1
      if name == "Focus" { c.localization = 65 }
      if name == "ReferenceLevel" { c.headroom = 0; c.limit = true }
      let url = destination.appendingPathComponent(name+".wav")
      try JOCBinauralExport.render(source,to:url,config:c,tools:resources.appendingPathComponent("OpenJOC"))
      let wave = try AVAudioFile(forReading:url)
      precondition(wave.processingFormat.channelCount == 2 && wave.length > 48000)
      print("PASS",name,wave.length)
    }
  }
}
