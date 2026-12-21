#if BINAURAL_APP
  import AVFoundation
  import CoreAudio

  final class PlayerBinauralOutput: @unchecked Sendable {
    let ring = brCreate()!
    private var task: Task<Void, Never>?
    private let lock = NSLock()
    private var pending: ImpulseBank?
    private var requested = ""
    private var bank: ImpulseBank?
    private var draining = 0
    private var previous: PlaybackPCM?
    private let rate: Int
    init(rate: Int) { self.rate = rate }
    deinit { brFree(ring) }
    func cancel() {
      task?.cancel()
      task = nil
    }
    func node(_ format: AVAudioFormat) -> AVAudioSourceNode {
      AVAudioSourceNode(format: format) { [self] _, _, frames, list in
        let buffers = UnsafeMutableAudioBufferListPointer(list)
        guard buffers.count == 2, let l = buffers[0].mData, let r = buffers[1].mData else {
          return kAudio_ParamError
        }
        brMonitorPull(
          ring, l.assumingMemoryBound(to: Float.self), r.assumingMemoryBound(to: Float.self),
          Int32(frames), Int32(rate))
        brScopeFeed(l.assumingMemoryBound(to: Float.self), r.assumingMemoryBound(to: Float.self), Int32(frames))
        return noErr
      }
    }
    @MainActor static func route(_ output: AVAudioOutputNode, _ id: UInt32) throws {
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
      else { throw BinauralError("无法切换双耳输出设备") }
    }
    typealias Source = (state: PlaybackPCM, objects: PlaybackPCM?)
    typealias Sources = @Sendable () -> (Source, Source?)
    func start(sources: @escaping Sources, failure: @escaping @MainActor @Sendable (String) -> Void)
    {
      task = Task.detached(priority: .userInitiated) { [weak self] in
        guard let self else { return }
        do { try self.run(sources) } catch {
          if !Task.isCancelled { await failure(error.localizedDescription) }
        }
      }
    }
    private func run(_ sources: Sources) throws {
      var config = BinauralDefaults.current
      requested = config.sofa
      if !requested.isEmpty { bank = try? ImpulseBank(requested, rate) }
      if bank == nil { bank = try ImpulseBank(BinauralDefaults.path, rate) }
      var monitor = MonitorRoute()
      var active = config
      while !Task.isCancelled {
        config = BinauralDefaults.current
        if requested != config.sofa {
          requested = config.sofa
          let path = requested
          DispatchQueue.global(qos: .userInitiated).async { [weak self, rate] in
            guard let new = try? ImpulseBank(path, rate), let self else { return }
            self.lock.withLock { self.pending = new }
          }
        }
        if let swap = lock.withLock({
          defer { pending = nil }
          return pending
        }), swap.path == requested {
          bank = swap
        }
        guard let bank else { return }
        // Keep the previous tone controls until the new impulse bank is ready.
        if bank.path == config.sofa { active = config } else { config = active }
        let (track, next) = sources()
        let state = track.state
        let queued = Int(brCount(ring))
        if state.lock.withLock({ state.paused || state.stopped })
          || queued >= min(8192, max(512, config.buffer) + 512)
        {
          Thread.sleep(forTimeInterval: 0.001)
          continue
        }
        let ended = state.lock.withLock { state.ended }
        let available = min(state.availableFrames, track.objects?.availableFrames ?? Int.max)
        if available < 512 && !ended {
          Thread.sleep(forTimeInterval: 0.001)
          continue
        }
        if available == 0 && draining == 0 {
          if queued == 0 { state.lock.withLock { state.binauralPending = false } }
          Thread.sleep(forTimeInterval: 0.002)
          continue
        }
        if previous !== state {
          previous = state
          draining = 0
        }
        let speakers = monitor.resolve(config)
        let count = min(512, available)
        if count > 0 { draining = bank.tailFrames(config) }
        let valid = min(512, count + draining)
        guard var out = Self.render(track, count: count, bank: bank, config: config, speakers: speakers, queuedFrames: queued) else {
          continue
        }
        draining -= valid - count
        if ended, let next {
          let fade = max(1, Int(Double(rate) * 0.12))
          let remaining = available - count
          if remaining < fade, next.state.availableFrames >= 512,
            (next.objects?.availableFrames ?? 512) >= 512,
            let incoming = Self.render(next, count: 512, bank: bank, config: config, speakers: speakers, queuedFrames: queued)
          {
            for i in 0..<512 {
              let a = min(1, max(0, Float(fade - available + i + 1) / Float(fade)))
              for ear in 0..<2 {
                let j = i * 2 + ear
                out[j] += (incoming[j] - out[j]) * a
              }
            }
            draining = 0
            brPush(ring, out, 512)
            continue
          }
        }
        brPush(ring, out, Int32(valid))
      }
    }
    static func render(
      _ track: Source, count: Int, bank: ImpulseBank, config: BinauralSettingsConfig, speakers: Bool = false, queuedFrames: Int = 0
    ) -> [Float]? {
      let useObjects = track.objects != nil && track.state.lock.withLock { track.state.followsADM }
      let source = useObjects ? track.objects! : track.state
      let other = useObjects ? track.state : track.objects
      guard let output = source.binauralBlock(count, bank: bank, config: config, speakers: speakers, queuedFrames: queuedFrames) else { return nil }
      if count > 0 { other?.discard(count) }
      return output
    }
  }

  final class PlayerConvolver {
    let dsp: OpaquePointer
    var input: [Float]
    var active: [Bool]
    var roomLevels: [Float]
    var points: [BRPoint]
    var order: Int
    var lastBank: ImpulseBank?
    var previousPlaybackGain: Float?
    init(names: [String], rate: Int, order: Int) {
      self.order = order
      dsp = brStart(Int32(rate), Int32(names.count))!
      input = Array(repeating: 0, count: 512 * names.count)
      active = Array(repeating: false, count: names.count)
      roomLevels = Array(repeating: 0, count: names.count)
      points = Self.speakers(names, order)
    }
    deinit { brEnd(dsp) }
    static func speakers(_ names: [String], _ order: Int) -> [BRPoint] {
      if let layout = RASpeakerLayout.all.first(where: {
        $0.playbackNames == names || $0.channelLabels == names
      }) {
        let positions = layout.speakerPositions
        return names.indices.map { i in
          guard let p = positions.first(where: { $0.ordinal == i + 1 }) else {
            return BRPoint(x: 0, y: 1, z: 0, width: 0, lfe: 1)
          }
          return BRPoint(
            x: Float(p.x / 0.92), y: Float(p.y / 0.92), z: Float((p.z - 0.2) / 0.72), width: 0,
            lfe: 0)
        }
      }
      var labels = names
      if names.count == 16 && names.allSatisfy({ $0.hasPrefix("Ch") }) {
        let middle =
          order == 1
          ? "Lrs Rrs Ls Rs Lw Rw" : order == 2 ? "Lrs Rrs Lw Rw Ls Rs" : "Ls Rs Lrs Rrs Lw Rw"
        labels =
          ("L R C LFE " + middle
          + (order == 2 ? " Ltf Rtf Ltr Rtr Ltm Rtm" : " Ltf Rtf Ltm Rtm Ltr Rtr")).split(
            separator: " "
          ).map(String.init)
      }
      let angles: [String: Double] = [
        "L": 30, "R": -30, "FL": 30, "FR": -30, "Lc": 15, "Rc": -15, "Lw": 60, "Rw": -60, "Ls": 90,
        "Rs": -90, "Lss": 90, "Rss": -90, "Lrs": 135, "Rrs": -135, "Lb": 135, "Rb": -135, "Cs": 180,
        "Ltf": 45, "Rtf": -45, "Ltm": 90, "Rtm": -90, "Ltr": 135, "Rtr": -135, "Ctr": 180,
        "Lts": 90, "Rts": -90, "Lbf": 30, "Rbf": -30,
      ]
      return labels.enumerated().map { i, name in
        let az =
          (angles[name]
            ?? (name.hasPrefix("L")
              ? 30
              : name.hasPrefix("R")
                ? -30 : name.hasPrefix("Ch") && names.count > 1 ? (i % 2 == 0 ? 30 : -30) : 0))
          * Double.pi / 180
        let el =
          (name == "Ts"
            ? 90.0 : name.contains("t") && name != "Object" ? 45 : name.hasSuffix("bf") ? -30 : 0)
          * Double.pi / 180
        return BRPoint(
          x: Float(-sin(az) * cos(el)), y: Float(cos(az) * cos(el)), z: Float(sin(el)), width: 0,
          lfe: name.hasPrefix("LFE") ? 1 : 0)
      }
    }
  }
#endif
