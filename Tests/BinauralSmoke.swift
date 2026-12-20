import AVFoundation

@main enum BinauralSmoke {
  @MainActor static func main() async throws {
    for (raw, duration, expected) in [("250", "0.032", 250.0/48000), ("250", "300", 250.0), ("0.005", "0.032", 0.005)] {
      let xml = """
      <audioChannelFormat typeLabel="0003" audioChannelFormatID="AC_00031007">
        <audioBlockFormat duration="1"><position coordinate="X">0</position><position coordinate="Y">1</position></audioBlockFormat>
        <audioBlockFormat rtime="1" duration="\(duration)"><position coordinate="X">1</position><position coordinate="Y">1</position><jumpPosition interpolationLength="\(raw)">1</jumpPosition></audioBlockFormat>
      </audioChannelFormat>
      """
      let track = try ADMObjectTimeline.read(data: Data(xml.utf8), sampleRate: 48000).tracks[0]
      precondition(abs(track.position(at: 1 + expected / 2)!.x - 0.5) < 1e-8)
    }
    if ProcessInfo.processInfo.environment["BINAURAL_SYSTEM"] == "1" {
      var config = BinauralSettingsConfig()
      config.sofa = SystemHRTF.path
      config.lfeDelayMS = 4.2
      let saved = try JSONEncoder().encode(config)
      let restored = try JSONDecoder().decode(BinauralSettingsConfig.self, from: saved)
      precondition(restored.controls.equalize == 0 && restored.controls.lfeDelayMS == 4.2)
      for rate in [44100, 48000, 96000] {
        let bank = try ImpulseBank(restored.sofa, rate)
        precondition(bank.info.points == 614 && bank.info.taps == 1024)
        let dsp = brStart(Int32(rate), 1)!
        var position = BRPoint(x: -1, y: 0, z: 0, width: 0, lfe: 0)
        var input = [Float](repeating: 0, count: 512)
        input[0] = 0.2
        var out = [Float](repeating: 0, count: 1024)
        brRender(dsp, bank.pointer, input, &position, restored.controls, &out)
        brEnd(dsp)
        let energy = (0..<2).map { ear in
          stride(from: ear, to: 1024, by: 2).reduce(Float(0)) { $0 + out[$1] * out[$1] }
        }
        precondition(energy[0] > energy[1] && energy[1] > 0)
        print("PASS system HRTFHQ", rate, energy)
      }
    }
    let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
    func write(_ url: URL, _ channels: Int) throws {
      let layout = AVAudioChannelLayout(
        layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | UInt32(channels))!
      let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channelLayout: layout)
      var settings = format.settings
      settings[AVLinearPCMIsNonInterleaved] = false
      let f = try AVAudioFile(forWriting: url, settings: settings)
      let b = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1537)!
      b.frameLength = 1537
      for i in 0..<channels { b.floatChannelData![i].initialize(repeating: 0, count: 1537) }
      b.floatChannelData![0][511] = 0.25
      try f.write(from: b)
    }
    let mono = cwd.appendingPathComponent("mono.wav")
    let bed = cwd.appendingPathComponent("bed.wav")
    let json = cwd.appendingPathComponent("objects.json")
    try write(mono, 1)
    try write(bed, 16)
    let keys = [
      ObjectManifest.Track.Key(time: 0, x: -1, y: 0, z: 0, width: 0),
      .init(time: 0.02, x: 1, y: 0, z: 0, width: 0.2),
    ]
    try JSONEncoder().encode(
      ObjectManifest(
        objects: Array(repeating: .init(file: "mono.wav", keys: keys, lfe: false), count: 24))
    ).write(to: json)
    let adm = cwd.appendingPathComponent("large.rf64")
    var header = ADMBWFInputSmoke.fixture(bits: 32, floating: true, container: "RF64")
    let start = header.range(of: Data("data".utf8))!.upperBound + 4
    let extra = UInt64(1) << 32
    header.replaceSubrange(20..<28, with: ADMBWFInputSmoke.word(extra + UInt64(header.count - 8)))
    header.replaceSubrange(28..<36, with: ADMBWFInputSmoke.word(extra + 32))
    header.replaceSubrange(36..<44, with: ADMBWFInputSmoke.word(extra / 8 + 4))
    try header.prefix(start).write(to: adm)
    let sparse = try FileHandle(forWritingTo: adm)
    try sparse.seek(toOffset: extra + UInt64(start))
    try sparse.write(contentsOf: header.dropFirst(start))
    try sparse.close()
    let input = try FormatAdapters(adm, order: 0)
    let (last, objects, _) = try input.block(Int64(extra / 8))
    precondition(last[0] == -1 && last[1] == 0.25 && objects[0].x == 1 && objects[1].lfe == 1)
    print("OK RF64 >4 GiB")
    let ring = brCreate()!
    defer { brFree(ring) }
    var l = [Float](repeating: 0, count: 513)
    var r = l
    let data = (0..<1024).map { Float($0) }
    for _ in 0..<100 {
      brPush(ring, data, 512)
      brPull(ring, &l, &r, 513)
      precondition(l[511] == 1022 && r[511] == 1023 && r[512] == 0 && brCount(ring) == 0)
    }
    print("OK ring")
    let paths = CommandLine.arguments.dropFirst().filter { !$0.isEmpty }
    if paths.count == 2 {
      var settings = BinauralSettingsConfig()
      settings.sofa = paths[paths.startIndex]
      let changing = try BinauralDSPEngine(json, settings)
      let original = changing.bank
      let long = try ImpulseBank(paths.last!, 48000)
      _ = try changing.next(settings)
      changing.bank = long
      settings.pitch = 25
      settings.yaw = 100
      _ = try changing.next(settings)
      changing.bank = original
      while changing.cursor < changing.end {
        let (samples, _) = try changing.next(settings)
        precondition(samples.allSatisfy(\.isFinite))
      }
      print("OK impulse swap", changing.cursor)
    }
    for path in CommandLine.arguments.dropFirst() where !path.isEmpty {
      var c = BinauralSettingsConfig()
      c.sofa = path
      let admRenderer = try BinauralDSPEngine(adm, c)
      let (audio, _) = try admRenderer.next(c)
      precondition(audio.allSatisfy(\.isFinite))
      for u in [bed, json] {
        let renderer = try BinauralDSPEngine(u, c)
        let out = cwd.appendingPathComponent("out.wav")
        try renderer.export(out, c)
        let file = try AVAudioFile(forReading: out)
        precondition(file.length == renderer.end)
        let b = AVAudioPCMBuffer(
          pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))!
        try file.read(into: b)
        for ear in 0..<2 {
          let a = UnsafeBufferPointer(start: b.floatChannelData![ear], count: Int(file.length))
          precondition(a.prefix(511).allSatisfy { abs($0) < 0.00001 })
          precondition(a.allSatisfy { $0.isFinite && abs($0) <= 1 })
          precondition(a.contains { abs($0) > 0.00001 })
          if renderer.bank.length > 4096 {
            precondition(a.dropFirst(511 + 2048).contains { abs($0) > 0.00000001 })
          }
        }
        print("OK", renderer.source.tracks.count, renderer.bank.info, file.length)
      }
    }
    if ProcessInfo.processInfo.environment["BINAURAL_LIVE"] == "1", let path = paths.first {
      let silence = cwd.appendingPathComponent("silence.wav")
      let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 1)!
      var settings = format.settings
      settings[AVLinearPCMIsNonInterleaved] = false
      do {
        let f = try AVAudioFile(forWriting: silence, settings: settings)
        let b = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 48000)!
        b.frameLength = 48000
        b.floatChannelData![0].initialize(repeating: 0, count: 48000)
        try f.write(from: b)
      }
      let silent = ObjectManifest.Track(file: "silence.wav", keys: keys, lfe: false)
      try JSONEncoder().encode(ObjectManifest(objects: Array(repeating: silent, count: 24))).write(
        to: json)
      let controller = BinauralAudioController()
      controller.loadSOFA(path)
      for _ in 0..<200 where controller.info == nil { try await Task.sleep(for: .milliseconds(10)) }
      guard controller.info != nil else { throw BinauralError(controller.message) }
      controller.open(json)
      controller.toggle()
      for _ in 0..<300 where controller.playing && controller.progress < 0.1 {
        try await Task.sleep(for: .milliseconds(10))
      }
      guard controller.progress > 0, controller.playing else {
        throw BinauralError("CoreAudio: " + controller.message)
      }
      controller.toggle()
      try await Task.sleep(for: .milliseconds(80))
      let position = controller.progress
      try await Task.sleep(for: .milliseconds(80))
      precondition(controller.paused && controller.progress == position)
      controller.config.buffer = 2048
      controller.config.yaw = 120
      if let next = paths.last { controller.loadSOFA(next) }
      controller.toggle()
      for _ in 0..<400 where controller.playing { try await Task.sleep(for: .milliseconds(10)) }
      guard controller.progress == 1 && controller.message.isEmpty else {
        throw BinauralError("CoreAudio: " + controller.message)
      }
      print("OK CoreAudio pause/resume and settings")
    }
  }
}
