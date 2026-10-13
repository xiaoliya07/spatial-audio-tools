import Foundation

/// App transport: length-prefixed ADM XML followed by float32 PCM records.
/// PCM is taken from the BWF writer after gain and 24-bit quantization, so
/// monitor peaks, playback and the saved ADM essence share the same samples.
final class SpecMonitorStream {
    private let file: FileHandle
    private var document: SpecADMDocument?
    private var channelOrder: [Int] = []
    private var hasLFE = false
    private let sampleLimit: Int64?
    private var samples: Int64 = 0

    init(url: URL, sampleLimit: Int64? = nil) throws {
        guard !FileManager.default.fileExists(atPath: url.path),
              FileManager.default.createFile(atPath: url.path, contents: nil) else {
            throw SpecError.invalid("monitor stream already exists or cannot be created")
        }
        file = try FileHandle(forWritingTo: url)
        self.sampleLimit = sampleLimit
    }

    deinit { try? file.close() }

    private func record(_ data: Data, pcm: Bool) throws {
        guard !data.isEmpty, data.count < 0x40000000 else { throw SpecError.invalid("monitor record size") }
        var length = UInt32(data.count) | (pcm ? 0x80000000 : 0)
        length = length.littleEndian
        try file.write(contentsOf: withUnsafeBytes(of: length) { Data($0) })
        try file.write(contentsOf: data)
    }

    func commit(_ document: SpecADMDocument) throws {
        guard self.document == nil else { throw SpecError.invalid("duplicate monitor document") }
        let lfe = document.tracks.indices.filter {
            if case .bed(_, "RC_LFE") = document.tracks[$0].identity { return true }; return false
        }
        let objects = document.tracks.indices.filter { document.tracks[$0].identity.isDynamic }
        guard lfe.count <= 1, objects.count + lfe.count == document.tracks.count, !objects.isEmpty else {
            throw SpecError.unsupported("monitor requires dynamic objects and at most one LFE bed")
        }
        channelOrder = objects + lfe; hasLFE = !lfe.isEmpty
        try record(document.xml(), pcm: false)
        self.document = document
    }

    func append(_ pcm24: Data) throws {
        guard let document, pcm24.count % (channelOrder.count * 3) == 0 else {
            throw SpecError.invalid("monitor PCM before metadata or invalid shape")
        }
        let available = pcm24.count / (channelOrder.count * 3)
        let frames = sampleLimit.map { Int(min(Int64(available), max(0, $0 - samples))) } ?? available
        if frames == 0 { return }
        guard frames > 0 else { throw SpecError.invalid("empty monitor PCM") }
        var output = Data(count: 16 + frames * channelOrder.count * 4)
        output.withUnsafeMutableBytes { bytes in
            for (i, value) in [document.sampleRate, channelOrder.count - (hasLFE ? 1 : 0), frames, hasLFE ? 1 : 0].enumerated() {
                bytes.storeBytes(of: UInt32(value).littleEndian, toByteOffset: i * 4, as: UInt32.self)
            }
            pcm24.withUnsafeBytes { source in
                for frame in 0..<frames {
                    for (index, channel) in channelOrder.enumerated() {
                        let offset = (frame * channelOrder.count + channel) * 3
                        let word = UInt32(source[offset]) | UInt32(source[offset + 1]) << 8 | UInt32(source[offset + 2]) << 16
                        let value = Float(Int32(bitPattern: word << 8) >> 8) / 8_388_608
                        bytes.storeBytes(of: value.bitPattern.littleEndian,
                                         toByteOffset: 16 + (frame * channelOrder.count + index) * 4, as: UInt32.self)
                    }
                }
            }
        }
        try record(output, pcm: true)
        samples += Int64(frames)
    }

    /// Two admitted streams use identical track IDs. The app consumes the
    /// prefix immediately and skips overlapping PCM during the full replay.
    static func run(input url: URL, directory: URL, prioritySeconds: Double, research: Bool) throws {
        let input = try SpecEAC3Input(url)
        // The short export's zero-input QMF flush is not the real continuation.
        // Decode enough additional context for 15s and publish only pre-flush
        // samples; full replay supplies the remaining samples exactly once.
        let prefix = try input.prefix(seconds: prioritySeconds + Double(JOCPCMDecoder.delaySamples) / Double(input.sampleRate))
        let title = url.deletingPathExtension().lastPathComponent
        func reconstruct(_ source: SpecEAC3Input, name: String) throws {
            let limit = name == "prefix" && source.frames.count < input.frames.count
                ? source.sampleCount - Int64(JOCPCMDecoder.delaySamples) : nil
            let stream = try SpecMonitorStream(url: directory.appendingPathComponent(name + ".admstream"), sampleLimit: limit)
            let destination = directory.appendingPathComponent(name + ".wav")
            let report = try SpecADMReconstruction.write(input: source, destination: destination, title: title, research: research,
                purpose: .objectMonitor,
                onDocument: { try stream.commit($0) }, onPCM24: { try stream.append($0) }, progress: { done, _ in
                    FileHandle.standardError.write(Data("metadata_seconds=\(Double(done * 1536) / Double(source.sampleRate))\n".utf8))
                })
            try SpecOutput.writeNew(JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]),
                                    to: destination.appendingPathExtension("report.json"))
        }
        try reconstruct(prefix, name: "prefix")
        if prefix.frames.count < input.frames.count { try reconstruct(input, name: "objects") }
    }
}
