import AVFoundation
import AppKit
import simd

@main enum PlayerBinauralSmoke {
  @MainActor static func main() async throws {
    let _ = NSApplication.shared
    precondition(PlaybackOutputOptions.outputs.map(\.title) == ["杜比全景声直通", "双耳渲染"])
    precondition(PlaybackOutputMode.saved(nil) == .atmosPassthrough)
    for route in PlaybackAudioOutput.allCases {
      precondition(PlaybackOutputMode.saved(route.rawValue) == route.mode)
    }
    for mode in PlaybackOutputMode.allCases {
      precondition(mode.route(supportsPassthrough: false, objectInput: false) == .speakerLayout)
      precondition(mode.route(supportsPassthrough: false, objectInput: true) == .admBWF)
      precondition(mode.route(supportsPassthrough: true, objectInput: false).mode == mode)
    }
    print("PASS playback modes, legacy preferences and automatic routing")
    if let folder = ProcessInfo.processInfo.environment["JOC_DUAL_DIR"] {
      let base = URL(fileURLWithPath: folder)
      let file = base.appendingPathComponent("dual.mp4")
      let resources = Bundle.main.resourceURL!
      let selection = PlaybackMetadataReader.audioInput(file)
      let metadata = await PlaybackMetadataReader.read(file)
      precondition(selection.format == "E-AC-3 JOC" && selection.audioTrackIndex == 1)
      precondition(metadata.audioFormat == selection.format && metadata.audioTrackIndex == 1)
      let wrapped = try PlaybackModel.wrapEAC3ForPassthrough(file, ffmpeg:resources.appendingPathComponent("OpenJOC/ffmpeg"), ordinal:1)
      let work = wrapped.deletingLastPathComponent()
      defer { try? FileManager.default.removeItem(at:work) }
      let asset = AVURLAsset(url:wrapped)
      let audio = try await asset.loadTracks(withMediaType:.audio)
      let descriptions = try await audio[0].load(.formatDescriptions)
      precondition(audio.count == 1 && descriptions.first?.mediaSubType.rawValue == kAudioFormatEnhancedAC3)
      let direct = try JOCTrackInput.extract(file, ordinal:1, resources:resources, work:work)
      let system = try JOCTrackInput.extract(wrapped, ordinal:0, resources:resources, work:work)
      precondition(FileManager.default.contentsEqual(atPath:direct.path,andPath:system.path))
      precondition(FileManager.default.contentsEqual(atPath:direct.path,andPath:base.deletingLastPathComponent().appendingPathComponent("test.ec3").path))
      print("PASS AAC + JOC classification, system and object streams bit exact")
      let monitor = ADMVisualizationSession(file:file, renderer:.openJOC, resources:resources,
                                            jocOrdinal:selection.audioTrackIndex)
      defer { monitor.cancel() }
      monitor.requestPlayback(until: 2)
      for _ in 0..<400 {
        if let error = monitor.snapshot(at:1).error { throw BinauralError(error) }
        if monitor.binauralPositions(at:1)?.isEmpty == false { break }
        try await Task.sleep(for:.milliseconds(50))
      }
      let positions = monitor.binauralPositions(at:1) ?? []
      precondition(!positions.isEmpty)
      print("PASS dual track live OpenJOC positions",positions.count)
    }
    let path = CommandLine.arguments[1]
    let bank = try ImpulseBank(path, 48000)
    let controller = BinauralAudioController.shared
    controller.loadSOFA(path)
    var c = BinauralSettingsConfig()
    c.sofa = path
    for (preset, area) in zip(VirtualRoomPreset.allCases, [13.68,48.75,30,80,1260]) {
      var test = c
      test.space = preset.settings
      precondition(test.space.preset == preset && test.controls.area == Float(area))
      precondition(test.controls.listeningDistance == test.space.distance)
      precondition(test.controls.rt60 == test.space.decay)
      precondition(test.controls.roomWidth == preset.size.x && test.controls.roomDepth == preset.size.z)
      precondition(test.controls.earHeight == preset.ear && test.controls.roomHeight == preset.size.y)
      test.space.area += 1
      let restored = try JSONDecoder().decode(BinauralSettingsConfig.self, from: JSONEncoder().encode(test))
      precondition(restored.space.preset == nil && restored.venue == preset.venue)
    }
    if let folder = ProcessInfo.processInfo.environment["JOC_PARITY_DIR"] {
      let base = URL(fileURLWithPath: folder)
      let meta = try ADMObjectTimeline.read(xml:base.appendingPathComponent("stream.xml"),sampleRate:48000)
      for profile in [BinauralSettingsConfig.fieldPath, BinauralSettingsConfig.volumePath] {
        precondition(!profile.isEmpty)
        let live = PlaybackPCM(names:Array(repeating:"Object",count:meta.tracks.count)+["LFE"])
        live.binauralTimeline = { frame in
          meta.tracks.enumerated().compactMap { i, track in
            guard var point = track.position(at:Double(frame)/48000) else { return nil }
            point.ordinal = i+1
            return point
          }
        }
        let input = try FileHandle(forReadingFrom:base.appendingPathComponent("monitor.f32"))
        defer { try? input.close() }
        var config = BinauralSettingsConfig()
        config.selectProfile(profile)
        let offline = try BinauralDSPEngine(base.deletingLastPathComponent().appendingPathComponent("objects.wav"),config)
        var error = 0.0, energy = 0.0
        while offline.cursor < offline.end {
          let count = Int(max(0,min(512,offline.source.frames-offline.cursor)))
          if count > 0 {
            let chunk = try input.read(upToCount:count*live.channels*4)!
            let samples = chunk.withUnsafeBytes { Array($0.bindMemory(to:Float.self)) }
            precondition(samples.count == count*live.channels && live.push(samples))
          }
          let a = live.binauralBlock(count,bank:offline.bank,config:config)!
          let b = try offline.next(config).0
          for i in b.indices {
            error += Double((a[i]-b[i])*(a[i]-b[i]))
            energy += Double(b[i]*b[i])
          }
        }
        print(config.profileName, "JOC monitor / export residual dB",10*log10(error/energy))
        precondition(energy > 0 && error < energy * 1e-8)
      }
    }
    var route = MonitorRoute()
    var speakerConfig = c
    speakerConfig.monitor = .speakers
    precondition(route.resolve(speakerConfig) && speakerConfig.controls.speakers == 0)
    let saved = try JSONDecoder().decode(BinauralSettingsConfig.self, from: JSONEncoder().encode(speakerConfig))
    precondition(saved.monitor == .speakers)
    speakerConfig.monitor = .headphones
    precondition(!route.resolve(speakerConfig))
    for device in BinauralDevice.outputs() where device.name.contains("MacBook") {
      precondition(MonitorRoute.usesSpeakers(device.id))
      print("PASS MacBook speaker recognition")
    }
    let monitorPCM = PlaybackPCM(names:["L","R"])
    speakerConfig.distance = false
    speakerConfig.headroom = 0
    speakerConfig.limit = false
    var signal = [Float](repeating:0,count:1024)
    signal[0] = 0.23
    signal[81] = -0.17
    precondition(monitorPCM.push(signal))
    let direct = monitorPCM.binauralBlock(512,bank:bank,config:speakerConfig,speakers:true)!
    for i in signal.indices { precondition(abs(direct[i]-signal[i]) < 0.0001) }
    for mode in [false,false,false,true,true,true] {
      precondition(monitorPCM.push(signal))
      let switched = monitorPCM.binauralBlock(512,bank:bank,config:speakerConfig,speakers:mode)!
      precondition(switched.allSatisfy { $0.isFinite })
    }
    print("PASS speaker stereo separation, monitor switch and independent export controls")
    let clock = ProcessInfo.processInfo.systemUptime
    let up = SIMD3<Float>(0,0,1)
    HeadPose.live.update(simd_quatf(angle:0,axis:up),at:clock-0.22)
    HeadPose.live.update(simd_quatf(angle:.pi/2,axis:up),at:clock-0.01)
    let headTest = PlaybackPCM(names:["C"])
    for speakers in [false,true,false] {
      precondition(headTest.push([0.15]+Array(repeating:0,count:511)))
      let samples = headTest.binauralBlock(512,bank:bank,config:c,speakers:speakers)!
      let position = RoomFeed.read().samples[0]
      precondition(abs(position.x - (speakers ? 0 : 1)) < 0.001)
      if !speakers && headTest.frames == 512 {
        var energy = SIMD2<Float>.zero
        for i in samples.indices { energy[i%2] += samples[i]*samples[i] }
        precondition(energy.y > energy.x)
      }
    }
    HeadPose.live.reset()
    print("PASS head rotation, right-ear energy, speaker bypass, no accumulated rotation")
    var hallConfig = c
    hallConfig.space = RoomPreset.hall.settings
    hallConfig.space.area = 192
    hallConfig.space.decay = 1.65
    var legacyHall = try JSONSerialization.jsonObject(with: JSONEncoder().encode(hallConfig)) as! [String:Any]
    legacyHall["roomRevision"] = 3
    var upgraded = try JSONDecoder().decode(BinauralSettingsConfig.self, from: JSONSerialization.data(withJSONObject: legacyHall))
    upgraded.migrate()
    precondition(upgraded.space == RoomPreset.hall.settings && upgraded.controls.rt60 == 2.1)
    precondition(bank.tailFrames(upgraded) > 48000*3)
    upgraded.space.late = 0
    precondition(bank.tailFrames(upgraded) > 48000/4)
    for early: Float in [14,15] {
      var test = c
      test.space = VirtualRoomPreset.near.settings
      test.space.area = 16
      test.space.early = early
      var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(test)) as! [String:Any]
      json.removeValue(forKey: "roomRevision")
      var old = try JSONDecoder().decode(BinauralSettingsConfig.self, from: JSONSerialization.data(withJSONObject: json))
      old.migrate()
      precondition(old.space.area == (early == 14 ? 13.68 : 16))
      old.space.area = 16
      old.migrate()
      precondition(old.space.area == 16)
    }
    for names in [
      ["L", "R"], ["L", "R", "C", "LFE", "Ls", "Rs"],
      RASpeakerLayout.standard22Point2.playbackNames,
    ] {
      let pcm = PlaybackPCM(names: names)
      var input = [Float](repeating: 0, count: 512 * names.count)
      input[0] = 0.25
      precondition(pcm.push(input))
      let out = PlayerBinauralOutput.render((pcm, nil), count: 512, bank: bank, config: c)!
      precondition(out.enumerated().contains { $0.offset % 2 == 1 && abs($0.element) > 0.000001 })
      precondition(pcm.frames == 512 && pcm.drained)
      print("PASS stereo FIR crossfeed", names.count)
    }
    let legacy = Data(
      #"{"distance":true,"buffer":512,"limit":true,"order":0,"device":0,"gain":-6,"yaw":0,"pitch":0,"history":[],"wet":1,"low":true,"sofa":"original"}"#
        .utf8)
    let restored = try JSONDecoder().decode(BinauralSettingsConfig.self, from: legacy)
    precondition(
      restored.diffuseEQ && restored.headroom == 6 && restored.buffer == 512
        && restored.sofa == "original")
    var migration = restored
    migration.sofa = "/build/kemar.sofa"
    migration.migrate()
    precondition(!migration.sofa.isEmpty && migration.sofa == BinauralSettingsConfig.musicPath)
    precondition(migration.gain == 4.8 && migration.lfeDelayMS == 4.2 && migration.presenceDB == 1)
    precondition(!migration.distance && !migration.diffuseEQ && migration.buffer == 512)
    for profile in [BinauralSettingsConfig.musicPath, BinauralSettingsConfig.moviePath] {
      migration.selectProfile(profile)
      for rate in [48000, 96000] {
        let builtin = try ImpulseBank(profile, rate)
        precondition(builtin.info.points == 15 && builtin.info.taps == 4096)
        let stereo = PlaybackPCM(names: ["L", "R"])
        let samples = [Float(0.1)] + Array(repeating: Float(0), count: 1023)
        precondition(stereo.push(samples))
        let rendered = PlayerBinauralOutput.render((stereo, nil), count: 512, bank: builtin, config: migration)!
        precondition(rendered.allSatisfy { $0.isFinite } && rendered.contains { abs($0) > 0.0001 })
        print("PASS bundled preset", migration.profileName, rate)
      }
    }
    migration.selectProfile(BinauralSettingsConfig.musicPath)
    let liveBank = try ImpulseBank(migration.sofa, 48000)
    let original = PlaybackPCM(names: ["L", "R"])
    let changed = PlaybackPCM(names: ["L", "R"])
    let neutral = migration
    var delta: Double = 0
    for frame in 0..<80 {
      if frame == 8 {
        migration.space = RoomPreset.hall.settings
      }
      if frame == 45 { migration.space.enabled = false }
      BinauralDefaults.update(migration)
      var samples = [Float](repeating: 0, count: 1024)
      if frame % 5 == 0 { samples[0] = 0.15 }
      precondition(original.push(samples) && changed.push(samples))
      let dry = PlayerBinauralOutput.render((original, nil), count: 512, bank: liveBank, config: neutral)!
      let wet = PlayerBinauralOutput.render((changed, nil), count: 512, bank: liveBank,
        config: BinauralDefaults.current)!
      precondition(RoomFeed.read().config?.space == migration.space)
      if frame < 8 || frame > 46 { precondition(dry == wet) }
      for i in wet.indices {
        let difference = Double(wet[i]) - Double(dry[i])
        delta += difference * difference
      }
    }
    precondition(delta > 1e-7)
    print("PASS live room toggle and return to dry", delta)
    BinauralDefaults.update(controller.config)
    migration.selectProfile(BinauralDefaults.path)
    migration.migrate()
    precondition(migration.sofa == BinauralDefaults.path && migration.diffuseEQ)
    func impulse(_ gain: Float) -> [Float] {
      let pcm = PlaybackPCM(names: ["L", "R"])
      pcm.outputGain = gain
      precondition(pcm.push([0.04] + Array(repeating: 0, count: 1023)))
      return PlayerBinauralOutput.render((pcm, nil), count: 512, bank: bank, config: c)!
    }
    let baseline = impulse(1)
    for mode in [PlaybackAudioOutput.speakerLayout, .admBWF] {
      precondition(impulse(PlaybackAudioOutput.playbackGain(for: mode)) == baseline)
    }
    precondition(impulse(0).allSatisfy { $0 == 0 })
    print("PASS legacy settings, gain bypass and mute")
    var calibrated = BinauralSettingsConfig()
    calibrated.selectProfile(BinauralSettingsConfig.musicPath)
    let musicBank = try ImpulseBank(calibrated.sofa, 48000)
    var testGain = PlaybackGainTest()
    func peak(_ source: BinauralPlaybackSource?, _ amplitude: Float, volume: Float = 1) -> Float {
      let pcm = PlaybackPCM(names: ["L", "R"], playbackSource: source)
      pcm.volume = volume
      pcm.applyGainTest(testGain)
      precondition(pcm.push([amplitude] + Array(repeating: 0, count: 1023)))
      let block = pcm.binauralBlock(512, bank: musicBank, config: calibrated)!
      return block.map { abs($0) }.max()!
    }
    let referencePeak = peak(nil, 0.04)
    precondition(referencePeak > 0)
    testGain = PlaybackModel().gainTest
    for (source, db) in [(BinauralPlaybackSource.core, 3.5), (.objects, 3.0), (.rendered, 14.0)] {
      let measured = 20 * log10(Double(peak(source, 0.04) / referencePeak))
      precondition(abs(measured - db) < 0.01)
      precondition(peak(source, 100) <= 0.9441)
    }
    testGain = PlaybackGainTest(enabled: true)
    precondition(BinauralPlaybackSource.allCases.allSatisfy { testGain.gain(for: $0) == 1 })
    print("PASS playback defaults +3.5/+3/+14 dB and reset")
    testGain[.core] = -3
    testGain[.objects] = 6
    testGain[.rendered] = 1.5
    for (source, db) in [(BinauralPlaybackSource.core, -3.0), (.objects, 6.0), (.rendered, 1.5)] {
      let measured = 20 * log10(Double(peak(source, 0.04) / referencePeak))
      precondition(abs(measured - db) < 0.01)
      precondition(peak(source, 0.04, volume: 0) == 0)
      precondition(peak(source, 100) <= 0.9441)
    }
    testGain.enabled = false
    precondition(peak(.objects, 0.04) == referencePeak)
    testGain.enabled = true
    precondition(testGain[.objects] == 6)
    testGain[.objects] = 22
    precondition(testGain[.objects] == 18)
    print("PASS gain test, bypass, independent trims, mute and linked limiting")
    let state = PlaybackPCM(names: ["L", "R"])
    let object = PlaybackPCM(names: ["Object"])
    object.setObjects(
      [ADMObjectPosition(id: "1", name: "1", x: 1, y: 0, z: 0, ordinal: 1)], muted: [], solo: [],
      rate: 48000)
    state.followsADM = true
    precondition(state.push(Array(repeating: 0, count: 1024)))
    precondition(object.push([0.2] + Array(repeating: 0, count: 511)))
    let out = PlayerBinauralOutput.render((state, object), count: 512, bank: bank, config: c)!
    precondition(out.contains { abs($0) > 0.00001 } && state.frames == object.frames)
    print("PASS object routing")
    let moving = PlaybackPCM(names: ["Object","Object"])
    let stale = ADMObjectPosition(id:"a",name:"a",x:0,y:1,z:0,ordinal:1)
    moving.setObjects([stale],muted:[],solo:[],rate:48000)
    moving.binauralTimeline = { frame in
      let x:Double = frame < 512 ? -1 : 1
      return [ADMObjectPosition(id:"b",name:"b",x:x,y:0,z:0,ordinal:2)]
    }
    let reference = brStart(48000,2)!
    defer { brEnd(reference) }
    for block in 0..<4 {
      if block == 3 { moving.setObjects([stale],muted:["b"],solo:[],rate:48000) }
      var audio = [Float](repeating:0,count:1024)
      audio[0] = 0.34
      audio[1] = 0.19
      precondition(moving.push(audio))
      let result = moving.binauralBlock(512,bank:bank,config:c)!
      audio[0] = 0
      if block == 3 { audio[1] = 0 }
      let direction:Float = block == 0 ? -1 : 1
      var expected = [Float](repeating:0,count:1024)
      let points = [BRPoint(x:0,y:1,z:0,width:0,lfe:0),BRPoint(x:direction,y:0,z:0,width:0,lfe:0)]
      brRender(reference,bank.pointer,audio,points,c.controls,&expected)
      precondition(result == expected)
      precondition(RoomFeed.read().samples[1].x == direction)
      if block == 0 || block == 2 {
        var energy = SIMD2<Float>.zero
        for i in result.indices { energy[i%2] += result[i]*result[i] }
        precondition(block == 0 ? energy.x > energy.y : energy.y > energy.x)
      }
    }
    print("PASS moving objects, sparse ordinals, mute, ear energy and DSP reference")
    for channels in [2, 6, 16, 0] {
      let url = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        .appendingPathComponent("test-\(channels).wav")
      if channels == 0 {
        var data = ADMBWFInputSmoke.fixture(bits: 32, floating: true, container: "RIFF")
        let start = data.range(of: Data("data".utf8))!.upperBound + 4
        data.replaceSubrange(start..<start + 32, with: Data(count: 48000 * 8))
        data.replaceSubrange(start - 4..<start, with: ADMBWFInputSmoke.word(UInt32(48000 * 8)))
        data.replaceSubrange(4..<8, with: ADMBWFInputSmoke.word(UInt32(data.count - 8)))
        try data.write(to: url)
      } else {
        let layout = AVAudioChannelLayout(
          layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | UInt32(channels))!
        let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channelLayout: layout)
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        let block = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 48000)!
        block.frameLength = 48000
        for i in 0..<channels { block.floatChannelData![i].initialize(repeating: 0, count: 48000) }
        try file.write(from: block)
      }
      let player = PlaybackModel()
      player.volume = 0
      player.select(url, autoplay: true)
      for _ in 0..<500 where player.elapsed < 0.1 { try await Task.sleep(for: .milliseconds(10)) }
      guard player.outputLayoutNote.contains("双耳"), player.playing, player.elapsed > 0 else {
        throw BinauralError("\(channels) \(player.status) \(player.outputLayoutNote)")
      }
      player.pause()
      try await Task.sleep(for: .milliseconds(100))
      let at = player.elapsed
      try await Task.sleep(for: .milliseconds(100))
      precondition(abs(at - player.elapsed) < 0.05)
      controller.config.yaw = 45
      player.pause()
      for _ in 0..<400 where player.playing { try await Task.sleep(for: .milliseconds(10)) }
      guard !player.playing else { throw BinauralError("end timeout") }
      print("PASS PlaybackModel", channels, player.audioOutput, player.status)
      player.clearPlaylist()
    }
  }
}
