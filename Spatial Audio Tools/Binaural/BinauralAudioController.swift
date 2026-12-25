import AVFoundation
import Combine
import CoreAudio

final class ImpulseBank: @unchecked Sendable {
  let pointer: OpaquePointer, info: BRInfo, length: Int, path: String, rate: Int
  init(_ path: String, _ rate: Int) throws {
    var info = BRInfo()
    var length: Int32 = 0
    let result: OpaquePointer?
    if path == SystemHRTF.path {
      let samples = try SystemHRTF.responses.get()
      result = brSystemBank(samples, Int32(samples.count), Int32(rate), &info, &length)
    } else {
      result = path.isEmpty ? nil : brLoad(path, Int32(rate), &info, &length)
    }
    guard let bank = result else {
      throw BinauralError("无法读取双耳 FIR SOFA 文件")
    }
    pointer = bank
    self.info = info
    self.length = Int(length)
    self.path = path
    self.rate = rate == 0 ? Int(info.rate) : rate
  }
  func tailFrames(_ config: BinauralSettingsConfig) -> Int {
    let base = length - 1 + Int(ceil(Double(config.lfeDelayMS) * Double(rate) / 1000))
    guard info.taps <= 4096 else { return base }
    let space = config.space
    guard space.enabled else { return base + (config.roomPercent > 0 ? rate / 4 : 0) }
    if space.late > 0 {
      return base + Int(ceil(((config.venue == .hall ? 0.55 : 0.14) + 1.5 * Double(min(3, max(0.1, space.decay)))) * Double(rate)))
    }
    return base + (space.early > 0 ? (config.venue == .hall ? rate / 3 : rate / 10) : 0)
  }
  deinit { brUnload(pointer) }
}

final class BinauralDSPEngine {
  let source: FormatAdapters
  private var roomTail = 0
  private var previousTailEnd: Int64 = 0
  var bank: ImpulseBank {
    willSet {
      previousTailEnd = max(
        previousTailEnd, min(source.frames, cursor + 512) + Int64(bank.length - 1 + roomTail))
    }
  }
  private let dsp: OpaquePointer
  private(set) var cursor: Int64 = 0
  var end: Int64 { max(previousTailEnd, source.frames + Int64(bank.length - 1 + roomTail)) }
  init(_ url: URL, _ config: BinauralSettingsConfig, _ loaded: ImpulseBank? = nil) throws {
    source = try FormatAdapters(url, order: config.order)
    guard source.frames > 0 else { throw BinauralError("音频为空") }
    if let loaded, loaded.rate == source.rate, loaded.path == config.sofa {
      bank = loaded
    } else {
      bank = try ImpulseBank(config.sofa, source.rate)
    }
    roomTail = bank.tailFrames(config) - bank.length + 1
    dsp = brStart(Int32(source.rate), Int32(source.tracks.count))!
  }
  deinit { brEnd(dsp) }
  func next(_ config: BinauralSettingsConfig, speakers: Bool = false, tracking: Bool = false, queuedFrames: Int = 0, motionTime: Double? = nil) throws -> ([Float], [ADMObjectPosition]) {
    roomTail = max(roomTail, bank.tailFrames(config) - bank.length + 1)
    let (pcm, original, active) = try source.block(cursor)
    var positions = original
    if tracking && !speakers, let pose = HeadPose.live.current(
      at: motionTime ?? ProcessInfo.processInfo.systemUptime,
      lead: Double(queuedFrames) / Double(source.rate)
    ) {
      HeadPose.rotate(&positions, by: pose)
    }
    var result = [Float](repeating: 0, count: 1024)
    var controls = config.controls
    controls.speakers = speakers ? 1 : 0
    brRender(dsp, bank.pointer, pcm, positions, controls, &result)
    let valid = min(512, end - cursor)
    cursor += valid
    result.removeLast(1024 - Int(valid) * 2)
    return (result, active)
  }
  func export(_ url: URL, _ config: BinauralSettingsConfig) throws {
    let format = AVAudioFormat(standardFormatWithSampleRate: Double(source.rate), channels: 2)!
    let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 512)!
    var settings = format.settings
    settings[AVLinearPCMIsNonInterleaved] = false
    if url.pathExtension.lowercased() == "wav" && end > 536_870_880 {
      throw BinauralError("输出超过 WAV 容量，请选择 CAF")
    }
    let file = try AVAudioFile(forWriting: url, settings: settings)
    while cursor < end {
      try Task.checkCancellation()
      let (samples, _) = try next(config)
      buffer.frameLength = AVAudioFrameCount(samples.count / 2)
      for i in 0..<samples.count / 2 {
        buffer.floatChannelData![0][i] = samples[2 * i]
        buffer.floatChannelData![1][i] = samples[2 * i + 1]
      }
      try file.write(from: buffer)
    }
  }
}

private final class OutputRing: @unchecked Sendable {
  let pointer = brCreate()!
  deinit { brFree(pointer) }
}

private final class LiveSession: @unchecked Sendable {
  private let lock = NSLock()
  private var config: BinauralSettingsConfig
  private var replacement: ImpulseBank?
  private var stopped = false, paused = false
  init(_ c: BinauralSettingsConfig) { config = c }
  func update(_ c: BinauralSettingsConfig, _ b: ImpulseBank? = nil) {
    lock.withLock {
      config = c
      if let b { replacement = b }
    }
  }
  func pause(_ value: Bool) { lock.withLock { paused = value } }
  func stop() { lock.withLock { stopped = true } }
  func run(
    _ url: URL, _ initial: BinauralSettingsConfig, _ loaded: ImpulseBank?,
    _ report: @Sendable (Double, Float, [ADMObjectPosition], Int) -> Void
  ) throws {
    let renderer = try BinauralDSPEngine(url, initial, loaded)
    let engine = AVAudioEngine()
    let ring = OutputRing()
    let captureRate = Int32(renderer.source.rate)
    let format = AVAudioFormat(
      standardFormatWithSampleRate: Double(renderer.source.rate), channels: 2)!
    let node = AVAudioSourceNode(format: format) { _, _, n, list in
      let buffers = UnsafeMutableAudioBufferListPointer(list)
      guard buffers.count == 2, let a = buffers[0].mData, let b = buffers[1].mData else {
        return kAudio_ParamError
      }
      brMonitorPull(
        ring.pointer, a.assumingMemoryBound(to: Float.self), b.assumingMemoryBound(to: Float.self),
        Int32(n), captureRate)
      return noErr
    }
    engine.attach(node)
    let output = engine.outputNode
    func route(_ id: UInt32) throws {
      var device = id
      if id == 0 {
        var addr = AudioObjectPropertyAddress(
          mSelector: kAudioHardwarePropertyDefaultOutputDevice,
          mScope: kAudioObjectPropertyScopeGlobal, mElement: 0)
        var size: UInt32 = 4
        guard
          AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &device) == 0
        else { throw BinauralError("找不到默认输出") }
      }
      guard let unit = output.audioUnit,
        AudioUnitSetProperty(
          unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &device, 4) == 0
      else { throw BinauralError("无法切换输出设备") }
    }
    var monitor = MonitorRoute()
    var device = initial.device
    if device != 0 { try route(device) }
    engine.connect(node, to: engine.mainMixerNode, format: format)
    engine.prepare()
    // Reserve one device quantum in addition to the requested producer headroom.
    func deviceFrames() -> Int {
      guard let unit = output.audioUnit else { return 512 }
      var device: UInt32 = 0
      var size: UInt32 = 4
      var frames: UInt32 = 0
      var address = AudioObjectPropertyAddress(
        mSelector: kAudioDevicePropertyBufferFrameSize, mScope: kAudioObjectPropertyScopeGlobal,
        mElement: 0)
      guard
        AudioUnitGetProperty(
          unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &device, &size)
          == 0,
        AudioObjectGetPropertyData(device, &address, 0, nil, &size, &frames) == 0
      else { return 512 }
      let rate = output.outputFormat(forBus: 0).sampleRate
      guard rate >= 8000 else { return 512 }
      return Int(ceil(Double(frames) * Double(renderer.source.rate) / rate))
    }
    var quantum = deviceFrames()
    defer { engine.stop() }
    var started = false
    var last = ContinuousClock.now
    var peak: Float = 0
    report(0, 0, [], renderer.source.rate)
    while true {
      let (c, bank, quit, hold) = lock.withLock {
        defer { replacement = nil }
        return (config, replacement, stopped, paused)
      }
      if quit { return }
      if let bank, bank.rate == renderer.source.rate { renderer.bank = bank }
      if hold {
        if started {
          engine.pause()
          started = false
        }
        Thread.sleep(forTimeInterval: 0.01)
        continue
      }
      if device != c.device {
        try route(c.device)
        device = c.device
        quantum = deviceFrames()
      }
      let queued = Int(brCount(ring.pointer))
      if renderer.cursor >= renderer.end && queued == 0 {
        Thread.sleep(forTimeInterval: 0.08)
        return
      }
      let target = min(8192, max(512, c.buffer) + min(4096, quantum))
      if queued >= target || renderer.cursor >= renderer.end {
        if !started || !engine.isRunning {
          try engine.start()
          started = true
        }
        Thread.sleep(forTimeInterval: 0.001)
        continue
      }
      let (samples, active) = try renderer.next(c, speakers: monitor.resolve(c), tracking:true, queuedFrames:queued)
      brPush(ring.pointer, samples, Int32(samples.count / 2))
      for s in samples { peak = max(peak, abs(s)) }
      if last.duration(to: .now) > .milliseconds(40) {
        report(
          Double(renderer.cursor - Int64(samples.count / 2 + queued)) / Double(renderer.end), peak,
          active, renderer.source.rate)
        last = .now
        peak = 0
      }
    }
  }
}

@MainActor final class BinauralAudioController: ObservableObject {
  static let shared = BinauralAudioController()
  @Published var config = BinauralSettingsConfig.restore() {
    didSet {
      config.save()
      BinauralDefaults.update(config)
      session?.update(config)
    }
  }
  @Published private(set) var progress = 0.0
  @Published private(set) var peak: Float = 0
  @Published private(set) var activeObjects: [ADMObjectPosition] = []
  @Published private(set) var playing = false
  @Published private(set) var paused = false
  @Published private(set) var exporting = false
  @Published private(set) var source: URL?
  @Published private(set) var info: BRInfo?
  @Published var message = ""
  private var session: LiveSession?
  private var loaded: ImpulseBank?
  private var rate = 0, revision = 0
  init() {
    if config.sofa != SystemHRTF.path && !FileManager.default.fileExists(atPath: config.sofa) {
      config.sofa = BinauralDefaults.path
    }
    BinauralDefaults.update(config)
    if !config.sofa.isEmpty { loadSOFA(config.sofa) }
  }
  func loadSOFA(_ path: String, applyPreset: Bool = false) {
    revision += 1
    let token = revision
    let r = rate
    Task {
      do {
        let bank = try await Task.detached { try ImpulseBank(path, r) }.value
        guard revision == token else { return }
        if rate != r {
          loadSOFA(path, applyPreset: applyPreset)
          return
        }
        loaded = bank
        info = bank.info
        var next = config
        if applyPreset { next.selectProfile(path) } else { next.sofa = path }
        if ![BinauralSettingsConfig.musicPath, BinauralSettingsConfig.fieldPath, BinauralSettingsConfig.volumePath, BinauralSettingsConfig.moviePath, BinauralDefaults.path, SystemHRTF.path].contains(path) {
          next.history = Array(([path] + next.history.filter { $0 != path }).prefix(10))
        }
        config = next
        session?.update(next, bank)
        message = ""
      } catch { if revision == token { message = error.localizedDescription } }
    }
  }
  func open(_ url: URL) {
    stop()
    source = url
    message = ""
  }
  func stop() {
    session?.stop()
    session = nil
    playing = false
    paused = false
    peak = 0
    progress = 0
    activeObjects = []
  }
  func toggle() {
    if playing {
      paused.toggle()
      session?.pause(paused)
      return
    }
    guard let source else { return }
    let live = LiveSession(config)
    let c = config
    let b = loaded
    session = live
    playing = true
    progress = 0
    message = ""
    Task.detached(priority: .userInitiated) { [self] in
      do {
        try live.run(source, c, b) { p, v, a, r in
          Task { @MainActor in
            guard self.session === live else { return }
            if self.rate != r {
              self.rate = r
              if self.config.sofa != c.sofa { self.loadSOFA(self.config.sofa) }
            }
            self.progress = p
            self.peak = v
            self.activeObjects = a
          }
        }
        await MainActor.run {
          if self.session === live {
            self.stop()
            self.progress = 1
          }
        }
      } catch {
        await MainActor.run {
          if self.session === live {
            self.stop()
            self.message = error.localizedDescription
          }
        }
      }
    }
  }
  func exportJOC(_ input: URL, to destination: URL) {
    guard !exporting, let tools = Bundle.main.resourceURL?.appendingPathComponent("FFmpeg") else { return }
    let snapshot = config
    exporting = true
    message = "正在重建对象并导出双耳 WAV…"
    Task {
      defer { exporting = false }
      do {
        try await Task.detached(priority:.userInitiated) {
          try JOCBinauralExport.render(input,to:destination,config:snapshot,tools:tools)
        }.value
        message = "已导出 " + destination.lastPathComponent
      } catch { message = error.localizedDescription }
    }
  }
  func export(_ destination: URL) {
    guard let source, !exporting else { return }
    exporting = true
    message = ""
    let c = config
    Task {
      defer { exporting = false }
      do {
        try await Task.detached {
          guard destination.resolvingSymlinksInPath() != source.resolvingSymlinksInPath() else {
            throw BinauralError("请选择其他输出文件")
          }
          let temp = destination.deletingLastPathComponent().appendingPathComponent(
            UUID().uuidString + "." + destination.pathExtension)
          defer { try? FileManager.default.removeItem(at: temp) }
          try BinauralDSPEngine(source, c).export(temp, c)
          if FileManager.default.fileExists(atPath: destination.path) {
            _ = try FileManager.default.replaceItemAt(destination, withItemAt: temp)
          } else {
            try FileManager.default.moveItem(at: temp, to: destination)
          }
        }.value
        message = "已导出 " + destination.lastPathComponent
      } catch { message = error.localizedDescription }
    }
  }
}

import CoreMotion
import simd

// ADM axes are right, forward, up. Express the stationary field in the
// listener's current reference frame, never in the offline export.
final class HeadPose: @unchecked Sendable {
  static let live = HeadPose()
  private let lock = NSLock()
  private var center: simd_quatf?
  private var rotation = simd_quatf(real: 1, imag: .zero)
  private var velocity = SIMD3<Float>.zero
  private var timestamp: Double = -.infinity
  private var recovering = false
  private static let hold = 0.15
  private static let timeout = 0.4

  private func heldRotation(_ age: Double) -> simd_quatf {
    guard age > Self.hold else { return rotation }
    let t = Float(min(1, (age - Self.hold)/(Self.timeout - Self.hold)))
    return simd_slerp(rotation, simd_quatf(real:1,imag:.zero), t*t*(3-2*t)).normalized
  }

  func sensorStatus(at time: Double, speakers: Bool) -> String {
    lock.withLock {
      if speakers { return "扬声器模式 · 不应用头部追踪" }
      let age = time - timestamp
      guard timestamp.isFinite, age >= 0 else { return "等待耳机姿态" }
      if age >= Self.timeout { return "姿态已中断 · 固定声场" }
      if age > Self.hold { return "姿态延迟 · 正在回正" }
      if recovering { return "正在恢复追踪" }
      let front = rotation.act(SIMD3<Float>(0,1,0))
      let azimuth = atan2(front.x, front.y) * 180 / Float.pi
      return String(format:"姿态更新中 · 前方声源相对方位 %+.0f°",azimuth)
    }
  }

  func reset() {
    lock.withLock {
      center = nil
      recovering = false
      velocity = .zero
      timestamp = -.infinity
      rotation = simd_quatf(real: 1, imag: .zero)
    }
  }

  func update(_ q: simd_quatf, at time: Double) {
    guard q.length.isFinite, q.length > 0.5, time.isFinite else { return }
    lock.withLock {
      guard time > timestamp else { return }
      let dt = time - timestamp
      if dt >= Self.timeout {
        center = q.normalized
        rotation = simd_quatf(real:1,imag:.zero)
        recovering = false
      } else if dt > Self.hold {
        let heard = heldRotation(dt)
        recovering = recovering || abs(simd_dot(heard.vector, rotation.vector)) < 0.999999
        rotation = heard
      }
      guard let center else { return }
      let target = q.normalized.inverse * center
      var mix = Float(1 - exp(-dt/0.012))
      let resuming = recovering
      if resuming {
        // Resume from the pose actually heard, without extrapolating the gap.
        let angle = 2 * acos(min(1,abs(simd_dot(rotation.vector,target.vector))))
        mix = min(mix, Float(min(dt,0.012))*8 / max(angle,0.00001))
        recovering = angle > 0.01
      }
      let next = simd_slerp(rotation, target, mix).normalized
      velocity = .zero
      if !resuming && dt >= 0.004 && dt <= 0.05 {
        let delta = next * rotation.inverse
        let v = delta.imag * (delta.real < 0 ? -1 : 1)
        let magnitude = simd_length(v)
        if magnitude > 0.00001 {
          let speed = 2 * atan2(magnitude,abs(delta.real)) / Float(dt)
          if speed < 8 { velocity = v * (speed / magnitude) }
        }
      }
      rotation = next
      timestamp = time
    }
  }

  func current(at time: Double = ProcessInfo.processInfo.systemUptime, lead: Double = 0) -> simd_quatf? {
    lock.withLock {
      let age = time - timestamp
      guard age >= 0, age < Self.timeout else { return nil }
      if age > Self.hold { return heldRotation(age) }
      let speed = simd_length(velocity)
      guard lead > 0, speed > 0.01, age < 0.06 else { return rotation }
      // Extrapolate only audio already queued. Avoid guessing Bluetooth latency.
      let confidence = Float(min(1, (0.06-age)/0.04))
      let angle = min(Float.pi/24, speed * Float(min(0.04,lead))) * confidence
      return simd_quatf(angle:angle,axis:velocity/speed) * rotation
    }
  }

  static func rotate(_ points: inout [BRPoint], by pose: simd_quatf) {
    for i in points.indices where points[i].lfe == 0 {
      let p = points[i]
      let v = pose.act(SIMD3(p.x,p.y,p.z))
      points[i].x = v.x
      points[i].y = v.y
      points[i].z = v.z
    }
  }
}

@MainActor final class HeadphoneTracking: ObservableObject {
  static let shared = HeadphoneTracking()
  @Published private(set) var enabled = false
  @Published private(set) var status = "固定声场"
  private var manager: CMHeadphoneMotionManager?
  private var generation = 0

  func setEnabled(_ on: Bool) {
    generation += 1
    manager?.stopDeviceMotionUpdates()
    manager = nil
    HeadPose.live.reset()
    enabled = false
    status = "固定声场"
    guard on else { return }
    guard Bundle.main.object(forInfoDictionaryKey:"NSMotionUsageDescription") != nil else {
      status = "当前构建缺少运动权限说明"
      return
    }
    let motion = CMHeadphoneMotionManager()
    guard motion.isDeviceMotionAvailable else {
      status = "请连接并佩戴支持头部追踪的耳机后重试"
      return
    }
    let token = generation
    manager = motion
    enabled = true
    status = "等待耳机姿态"
    motion.startDeviceMotionUpdates(to:.main) { [weak self] sample, error in
      let detail = error?.localizedDescription
      let pose = sample?.attitude.quaternion
      let time = sample?.timestamp ?? 0
      MainActor.assumeIsolated {
        guard let self, self.generation == token else { return }
        if let detail {
          self.setEnabled(false)
          self.status = detail
          return
        }
        guard let pose else { return }
        HeadPose.live.update(simd_quatf(ix:Float(pose.x), iy:Float(pose.y), iz:Float(pose.z), r:Float(pose.w)), at:time)
        if self.status != "追踪中" { self.status = "追踪中" }
      }
    }
  }
}

enum JOCBinauralExport {
  static func render(_ source: URL, to destination: URL, config: BinauralSettingsConfig,
                     tools: URL) throws {
    let fm = FileManager.default
    let scratch = fm.temporaryDirectory.appendingPathComponent("JOC-\(UUID().uuidString)")
    try fm.createDirectory(at:scratch,withIntermediateDirectories:false)
    defer { try? fm.removeItem(at:scratch) }
    let access = source.startAccessingSecurityScopedResource()
    defer { if access { source.stopAccessingSecurityScopedResource() } }
    let input = scratch.appendingPathComponent("input.ec3")
    let adm = scratch.appendingPathComponent("objects.wav")
    func run(_ name:String, _ args:[String], output: FileHandle = .nullDevice) throws {
      try Task.checkCancellation()
      let process = Process()
      process.executableURL = tools.appendingPathComponent(name)
      process.arguments = args
      process.currentDirectoryURL = scratch
      process.standardOutput = output
      let pipe = Pipe()
      process.standardError = pipe
      try process.run()
      var diagnostic = Data()
      while true {
        let chunk = pipe.fileHandleForReading.availableData
        if chunk.isEmpty { break }
        diagnostic.append(chunk)
        if diagnostic.count > 4096 { diagnostic = diagnostic.suffix(4096) }
      }
      process.waitUntilExit()
      guard process.terminationStatus == 0 else {
        throw BinauralError("无法重建 JOC 对象。请确认音轨为未加密的 E-AC-3 JOC。"+String(decoding:diagnostic.suffix(380),as:UTF8.self))
      }
    }
    if ["eac3","ec3"].contains(source.pathExtension.lowercased()) {
      try run("../SpecJOC/specjoc", ["reconstruct", source.path, adm.path, "--adm-policy", "strict"])
    } else {
      struct Probe: Decodable {
        struct Stream: Decodable {
          let index: Int
          let codec_name: String?
          let profile: String?
        }
        let streams: [Stream]
      }
      let metadata = scratch.appendingPathComponent("streams.json")
      try Data().write(to: metadata)
      let file = try FileHandle(forWritingTo: metadata)
      defer { try? file.close() }
      try run("ffprobe", ["-v","error","-select_streams","a","-show_entries",
                          "stream=index,codec_name,profile","-of","json",source.path], output:file)
      let probe = try JSONDecoder().decode(Probe.self, from: Data(contentsOf:metadata))
      let candidates = probe.streams.filter { $0.codec_name == "eac3" }
      let atmos = candidates.first { stream in
        let profile = stream.profile?.lowercased() ?? ""
        return profile.contains("atmos") || profile.contains("joc")
      }
      guard let stream = atmos ?? candidates.first else {
        throw BinauralError("文件中没有 E-AC-3 音轨，无法导出 JOC 双耳音频。")
      }
      try run("ffmpeg",["-nostdin","-v","error","-i",source.path,"-map","0:\(stream.index)","-c:a","copy","-f","eac3",input.path])
      try run("../SpecJOC/specjoc", ["reconstruct", input.path, adm.path, "--adm-policy", "strict"])
    }
    let output = destination.deletingLastPathComponent().appendingPathComponent(UUID().uuidString+".wav")
    defer { try? fm.removeItem(at:output) }
    guard source.resolvingSymlinksInPath() != destination.resolvingSymlinksInPath() else {
      throw BinauralError("请另选输出路径")
    }
    try BinauralDSPEngine(adm,config).export(output,config)
    if fm.fileExists(atPath:destination.path) {
      _ = try fm.replaceItemAt(destination,withItemAt:output)
    } else { try fm.moveItem(at:output,to:destination) }
  }
}
