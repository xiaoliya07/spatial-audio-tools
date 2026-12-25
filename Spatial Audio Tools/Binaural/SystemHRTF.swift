import AVFoundation

enum SystemHRTF {
  static let path = "system://macOS/HRTFHQ"
  // One offline measurement per process. Called only while preparing a bank.
  static let responses: Result<[Float], Error> = Result { try measure() }

  private static func measure() throws -> [Float] {
    let engine = AVAudioEngine()
    let environment = AVAudioEnvironmentNode()
    let source = AVAudioPlayerNode()
    guard let mono = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 1),
      let stereo = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2),
      let input = AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: 4096),
      let output = AVAudioPCMBuffer(pcmFormat: stereo, frameCapacity: 512),
      let impulse = input.floatChannelData?[0], let ears = output.floatChannelData
    else { throw BinauralError("无法创建系统 HRTF 测量缓冲区") }
    engine.attach(source)
    engine.attach(environment)
    engine.connect(source, to: environment, format: mono)
    engine.connect(environment, to: engine.mainMixerNode, format: stereo)
    try engine.enableManualRenderingMode(.offline, format: stereo, maximumFrameCount: 512)
    environment.outputType = .headphones
    environment.reverbParameters.enable = false
    environment.distanceAttenuationParameters.rolloffFactor = 0
    source.renderingAlgorithm = .HRTFHQ
    input.frameLength = 4096
    impulse.initialize(repeating: 0, count: 4096)
    impulse[2048] = 0.25
    try engine.start()
    defer { engine.stop() }
    guard environment.applicableRenderingAlgorithms.contains(NSNumber(value: AVAudio3DMixingRenderingAlgorithm.HRTFHQ.rawValue)),
      source.renderingAlgorithm == .HRTFHQ else { throw BinauralError("本机未提供 HRTFHQ") }
    source.scheduleBuffer(input, at: nil, options: .loops)
    source.play()
    var result = [Float](repeating: 0, count: 614 * 2048)
    var offset = 0
    for elevation in stride(from: -90, through: 90, by: 10) {
      for azimuth in stride(from: 0, to: 360, by: abs(elevation) == 90 ? 360 : 10) {
        let a = Float(azimuth) * .pi / 180, e = Float(elevation) * .pi / 180
        source.position = AVAudio3DPoint(x: -sin(a) * cos(e), y: sin(e), z: -cos(a) * cos(e))
        var peak: Float = 0
        for block in 0..<8 {
          guard try engine.renderOffline(512, to: output) == .success, output.frameLength == 512
          else { throw BinauralError("系统 HRTF 离线测量未完成") }
          let start = max(1984, block * 512), end = min(3008, (block + 1) * 512)
          if start >= end { continue }
          for ear in 0..<2 {
            for frame in start..<end {
              let sample = ears[ear][frame - block * 512] * 4
              guard sample.isFinite else { throw BinauralError("系统响应包含无效采样") }
              result[offset + ear * 1024 + frame - 1984] = sample
              if frame >= 2048 && frame < 2240 { peak = max(peak, abs(sample)) }
            }
          }
        }
        guard peak > 0.0001 else { throw BinauralError("系统 HRTF 响应缺失或延时异常") }
        offset += 2048
      }
    }
    return result
  }
}
