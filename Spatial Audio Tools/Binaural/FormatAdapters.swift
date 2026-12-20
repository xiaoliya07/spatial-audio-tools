import AVFoundation

struct BinauralError: LocalizedError {
  let errorDescription: String?
  init(_ reason: String) { errorDescription = reason }
}

struct ObjectManifest: Codable {
  struct Track: Codable {
    struct Key: Codable {
      let time, x, y, z: Double
      let width: Double?
    }
    let file: String
    let keys: [Key]
    let lfe: Bool?
  }
  let objects: [Track]
}

struct MPEGHPipeline: Sendable {
  struct Stage: Sendable {
    let executable: URL
    let arguments: [String]
  }
  let stages: [Stage]
  func decode(input: URL, directory: URL) async throws -> URL {
    try await Task.detached {
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      let manifest = directory.appendingPathComponent("objects.json")
      guard !FileManager.default.fileExists(atPath: manifest.path) else {
        throw BinauralError("请使用新的解码目录")
      }
      for stage in stages {
        let p = Process()
        p.executableURL = stage.executable
        p.currentDirectoryURL = directory
        p.arguments = stage.arguments.map {
          ["{input}": input.path, "{directory}": directory.path, "{manifest}": manifest.path][$0]
            ?? $0
        }
        try p.run()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else {
          throw BinauralError(stage.executable.lastPathComponent + " 解码失败")
        }
      }
      guard FileManager.default.fileExists(atPath: manifest.path) else {
        throw BinauralError("解码器未输出带对象元数据的 objects.json")
      }
      return manifest
    }.value
  }
}

final class FormatAdapters {
  let rate: Int, frames: Int64, tracks: [ADMObjectTrack], lfe: Set<Int>
  private let readPCM: (Int64, Int) throws -> [Float]
  init(_ url: URL, order: Int) throws {
    if let adm = try ADMBWFInput(url: url)?.preparePlayback() {
      rate = adm.sampleRate
      frames = adm.frameCount
      tracks = adm.orderedChannels.map(\.track)
      lfe = Set(adm.orderedChannels.indices.filter { adm.orderedChannels[$0].lfe })
      readPCM = adm.readFrames
      return
    }
    var files: [AVAudioFile] = []
    if url.pathExtension.lowercased() == "json" {
      let list = try JSONDecoder().decode(ObjectManifest.self, from: Data(contentsOf: url)).objects
      guard (1...24).contains(list.count) else { throw BinauralError("需要 1 至 24 路对象") }
      tracks = try list.enumerated().map { i, t in
        let file = try AVAudioFile(
          forReading: url.deletingLastPathComponent().appendingPathComponent(t.file))
        guard file.processingFormat.channelCount == 1, !t.keys.isEmpty else {
          throw BinauralError("对象需要单声道和坐标")
        }
        files.append(file)
        var blocks: [ADMObjectBlock] = []
        for (j, key) in t.keys.enumerated() {
          let next = t.keys.indices.contains(j + 1) ? t.keys[j + 1] : key
          let d = j + 1 < t.keys.count ? next.time - key.time : Double.infinity
          guard d > 0, key.time >= 0, abs(next.x) < 10000, abs(next.y) < 10000, abs(next.z) < 10000
          else { throw BinauralError("对象坐标或时间无效") }
          func block(_ k: ObjectManifest.Track.Key, _ duration: Double) -> ADMObjectBlock {
            ADMObjectBlock(
              start: key.time, duration: duration, interpolation: duration.isFinite ? duration : 0,
              x: k.x, y: k.y, z: k.z, extent: SIMD3(k.width ?? 0, 0, 0))
          }
          if j == 0 { blocks.append(block(key, 0)) }
          blocks.append(block(next, d))
        }
        return ADMObjectTrack(id: String(i), name: t.file, blocks: blocks)
      }
      lfe = Set(list.indices.filter { list[$0].lfe == true })
    } else {
      let file = try AVAudioFile(forReading: url)
      guard file.processingFormat.channelCount == 16 else {
        throw BinauralError("请选择 16 通道 WAV、ADM 或对象 JSON")
      }
      files = [file]
      lfe = [3]
      let angles: [Double] = [
        30, -30, 0, 0, 90, -90, 135, -135, 60, -60, 45, -45, 90, -90, 135, -135,
      ]
      let indices =
        order == 1
        ? [0, 1, 2, 3, 6, 7, 4, 5, 8, 9, 10, 11, 12, 13, 14, 15]
        : order == 2
          ? [0, 1, 2, 3, 6, 7, 8, 9, 4, 5, 10, 11, 14, 15, 12, 13] : Array(angles.indices)
      tracks = indices.map { i in
        let a = angles[i] * Double.pi / 180
        let e = i < 10 ? 0.0 : Double.pi / 4
        let b = ADMObjectBlock(
          start: 0, duration: .infinity, interpolation: 0, x: -sin(a) * cos(e), y: cos(a) * cos(e),
          z: sin(e))
        return ADMObjectTrack(id: String(i), name: String(i), blocks: [b])
      }
    }
    let first = files[0]
    guard
      files.allSatisfy({
        $0.length == first.length
          && $0.processingFormat.sampleRate == first.processingFormat.sampleRate
      })
    else { throw BinauralError("对象长度和采样率必须一致") }
    frames = first.length
    rate = Int(first.processingFormat.sampleRate)
    let buffers = files.map {
      AVAudioPCMBuffer(pcmFormat: $0.processingFormat, frameCapacity: 512)!
    }
    let count = tracks.count
    readPCM = { start, n in
      var pcm = [Float](repeating: 0, count: n * count)
      for (i, f) in files.enumerated() {
        if f.framePosition != start { f.framePosition = start }
        let b = buffers[i]
        try f.read(into: b, frameCount: AVAudioFrameCount(n))
        guard b.frameLength == n, let data = b.floatChannelData else {
          throw BinauralError("PCM 读取不完整")
        }
        for c in 0..<Int(b.format.channelCount) {
          for j in 0..<n { pcm[j * count + i + c] = data[c][j] }
        }
      }
      return pcm
    }
  }
  func block(_ start: Int64) throws -> ([Float], [BRPoint], [ADMObjectPosition]) {
    let n = max(0, min(512, Int(frames - start)))
    var pcm = n > 0 ? try readPCM(start, n) : []
    pcm.append(contentsOf: repeatElement(0, count: (512 - n) * tracks.count))
    var active: [ADMObjectPosition] = []
    let points = tracks.enumerated().map { i, t in
      let p = t.position(at: Double(start) / Double(rate))
      if let p, n > 0 {
        active.append(p)
      } else if !lfe.contains(i) {
        for j in 0..<n { pcm[j * tracks.count + i] = 0 }
      }
      return BRPoint(
        x: Float(p?.x ?? 0), y: Float(p?.y ?? 1), z: Float(p?.z ?? 0),
        width: Float(p?.extent.x ?? 0), lfe: lfe.contains(i) ? 1 : 0)
    }
    return (pcm, points, active)
  }
}
