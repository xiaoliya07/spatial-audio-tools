import AVFoundation
import Combine

@MainActor final class MonitorRecorder: ObservableObject {
  static let shared = MonitorRecorder()
  @Published private(set) var running = false
  @Published private(set) var finishing = false
  @Published private(set) var status = ""
  private var writer: MonitorWriter?

  func start(_ url: URL) {
    guard writer == nil else { return }
    let output = MonitorWriter(url)
    writer = output
    running = true
    status = "等待本 App 的监听信号"
    output.begin { [weak self] text, done in
      guard let self else { return }
      self.status = text
      if done {
        self.writer = nil
        self.running = false
        self.finishing = false
      }
    }
  }
  func stop() {
    guard running, !finishing else { return }
    finishing = true
    writer?.stop()
  }
}

// State below is confined to the serial writer queue.
private final class MonitorWriter: @unchecked Sendable {
  private let queue = DispatchQueue(label: "SpatialAudio.MonitorWAV", qos: .utility)
  private let target: URL
  private let scratch: URL
  private var file: AVAudioFile?
  private var buffer: AVAudioPCMBuffer?
  private var timer: DispatchSourceTimer?
  private var frames: Int64 = 0
  private var seconds = -1
  private var report: (@MainActor @Sendable (String, Bool) -> Void)?
  private var left = [Float](repeating: 0, count: 8192)
  private var right = [Float](repeating: 0, count: 8192)

  init(_ url: URL) {
    target = url
    scratch = url.deletingLastPathComponent().appendingPathComponent(".monitor-" + UUID().uuidString + ".wav")
  }

  func begin(_ callback: @escaping @MainActor @Sendable (String, Bool) -> Void) {
    queue.async { [self] in
      report = callback
      brCaptureBegin()
      let source = DispatchSource.makeTimerSource(queue: queue)
      timer = source
      source.schedule(deadline: .now(), repeating: .milliseconds(30))
      source.setEventHandler { [weak self] in self?.tick(false) }
      source.resume()
    }
  }
  func stop() { queue.async { [self] in tick(true) } }
  private func tick(_ stop: Bool) {
    guard let report, timer != nil else { return }
    var finish = stop
    if stop { brCaptureEnd() }
    var message = ""
    do {
      while true {
        var rate: Int32 = 0
        let n = brCaptureRead(&left, &right, 8192, &rate)
        if n == 0 { break }
        if file == nil {
          guard let fmt = AVAudioFormat(standardFormatWithSampleRate: Double(rate), channels: 2),
                let pcm = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: 8192)
          else { throw BinauralError("无法创建录音缓冲") }
          buffer = pcm
          var settings = fmt.settings
          settings[AVLinearPCMIsNonInterleaved] = false
          file = try AVAudioFile(forWriting: scratch, settings: settings)
        }
        guard let file, let buffer, let data = buffer.floatChannelData else {
          throw BinauralError("无法写入录音")
        }
        buffer.frameLength = UInt32(n)
        left.withUnsafeBufferPointer { data[0].update(from: $0.baseAddress!, count: Int(n)) }
        right.withUnsafeBufferPointer { data[1].update(from: $0.baseAddress!, count: Int(n)) }
        try file.write(from: buffer)
        frames += Int64(n)
        let time = Int(frames / Int64(rate))
        if time != seconds {
          seconds = time
          let text = String(format: "录制中 %02d:%02d · %d Hz", time/60, time%60, rate)
          DispatchQueue.main.async { report(text, false) }
        }
        if frames >= 530_000_000 {
          finish = true
          message = "已达 WAV 大小限制，"
          break
        }
      }
      let fault = brCaptureError()
      if fault != 0 {
        finish = true
        message = fault == 2 ? "采样率变化，" : "录制中断，"
        if !stop { brCaptureEnd() }
      }
      guard finish else { return }
      brCaptureEnd()
      file = nil
      if frames == 0 {
        message = "没有收到监听信号，未写入文件"
      } else {
        let fm = FileManager.default
        if fm.fileExists(atPath: target.path) {
          _ = try fm.replaceItemAt(target, withItemAt: scratch)
        } else {
          try fm.moveItem(at: scratch, to: target)
        }
        message += "已保存 " + target.lastPathComponent
      }
    } catch {
      brCaptureEnd()
      file = nil
      message = error.localizedDescription
      if FileManager.default.fileExists(atPath: scratch.path) {
        message += " · 临时文件 " + scratch.path
      }
    }
    timer?.cancel()
    timer = nil
    self.report = nil
    let result = message
    DispatchQueue.main.async { report(result, true) }
  }
}
