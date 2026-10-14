import Foundation

/// App transport: length-prefixed ADM XML followed by float32 PCM records.
/// PCM shares the BWF writer's gain ramps and 24-bit quantization, so
/// monitor peaks, playback and exported ADM essence use identical samples.
final class SpecMonitorStream {
    private let file: FileHandle
    private var document: SpecADMDocument?
    private var channelOrder: [Int] = []
    private var hasLFE = false

    init(url: URL) throws {
        guard !FileManager.default.fileExists(atPath: url.path),
              FileManager.default.createFile(atPath: url.path, contents: nil) else {
            throw SpecError.invalid("monitor stream already exists or cannot be created")
        }
        file = try FileHandle(forWritingTo: url)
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
        if let previous = self.document {
            guard previous.sampleRate == document.sampleRate,
                  previous.tracks.map(\.identity) == document.tracks.map(\.identity) else {
                throw SpecError.unsupported("monitor topology changed")
            }
        }
        let lfe = document.tracks.indices.filter {
            if case .bed(_, "RC_LFE") = document.tracks[$0].identity { return true }; return false
        }
        let objects = document.tracks.indices.filter { document.tracks[$0].identity.isDynamic }
        guard lfe.count <= 1, objects.count + lfe.count == document.tracks.count, !objects.isEmpty else {
            throw SpecError.unsupported("monitor requires dynamic objects and at most one LFE bed")
        }
        channelOrder = objects + lfe; hasLFE = !lfe.isEmpty
        try record(document.xml(includeInitialState: self.document == nil), pcm: false)
        self.document = document
    }

    func append(_ pcm24: Data) throws {
        guard let document, pcm24.count % (channelOrder.count * 3) == 0 else {
            throw SpecError.invalid("monitor PCM before metadata or invalid shape")
        }
        let frames = pcm24.count / (channelOrder.count * 3)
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
    }

    /// One continuous decoder owns PCM, QMF and OAMD state. Validate each
    /// admitted window before publishing, without a second whole-file preflight.
    /// Strict, atomic ADM export remains a separate two-pass operation.
    static func run(input url: URL, directory: URL, prioritySeconds: Double, research: Bool) throws {
        guard prioritySeconds.isFinite, prioritySeconds > 0 else { throw SpecError.invalid("priority duration") }
        let input = try SpecEAC3Input(url)
        let stream = try SpecMonitorStream(url: directory.appendingPathComponent("objects.admstream"))
        var pcmDecoder = EAC3PCMDecoder()
        var metadataDecoder = OAMDStateDecoder(trimPolicy: .monitorPreserveReservedWarp)
        var jocDecoder = JOCPCMDecoder()
        var identities: [OAMDIdentity] = []
        var updates: [[OAMDUpdate]] = []
        var timelines: [OAMDTimeline] = []
        var published: [Int] = []
        var priorities: [Double?] = []
        var trimUpdates: [OAMDTrimUpdate] = []
        var issues: Set<String> = []
        var sample: Int64 = 0, written: Int64 = 0
        var skip = JOCPCMDecoder.delaySamples
        var pendingPCM = Data()
        let allowedIssues = ["JOC: codecdatae must be 1", "OAMD: codecdatae must be 1"]

        func emit(_ channels: [[Double]]) throws {
            let drop = min(skip, channels[0].count); skip -= drop
            let count = min(channels[0].count - drop, Int(input.sampleCount - written))
            guard count > 0 else { return }
            let trimmed = channels.map { Array($0[drop..<drop + count]) }
            pendingPCM.append(try SpecPCM24.encode(trimmed, timelines: timelines, sample: written))
            written += Int64(count)
        }

        func publish() throws {
            guard !pendingPCM.isEmpty else { return }
            let end = min(sample, input.sampleCount)
            var tracks: [SpecADMTrack] = []
            for index in identities.indices {
                let eligible = updates[index].prefix { $0.sample < end }.count
                // Repeat the previous final block to extend its duration; no
                // synthetic state at zero is inserted into continuation records.
                let begin = max(0, published[index] - 1)
                let window = eligible == 0
                    ? [OAMDUpdate(sample: 0, rampSamples: 0, target: OAMDProperties())]
                    : Array(updates[index][begin..<eligible])
                tracks.append(SpecADMTrack(identity: identities[index], updates: window))
                published[index] = eligible
            }
            let document = SpecADMDocument(sampleRate: input.sampleRate, sampleCount: end,
                                           title: url.deletingPathExtension().lastPathComponent, tracks: tracks)
            try stream.commit(document)
            try stream.append(pendingPCM)
            pendingPCM.removeAll(keepingCapacity: true)
            FileHandle.standardError.write(Data("metadata_seconds=\(Double(written) / Double(input.sampleRate))\n".utf8))
        }

        for index in input.frames.indices {
            let raw = input.frame(index), header = try EAC3Frame(raw)
            guard header.samples == 1536 else { throw SpecError.unsupported("JOC/OAMD requires six-block frames") }
            let pcm = try pcmDecoder.decode(raw)
            let carrier = try EMDF.objectCarrier(in: raw, skips: pcm.skips)
            let pair = try carrier.objectPair()
            issues.formUnion(try carrier.objectRestrictionViolations())
            guard issues.isEmpty || (research && issues.allSatisfy({ allowedIssues.contains($0) })) else {
                throw SpecError.unsupported("EMDF configuration does not meet TS 103 420 Table 56: \(issues.sorted().joined(separator: "; ")). Research mode is explicit; production export is refused.")
            }
            guard pair.oamd.config.sampleOffset == nil else { throw SpecError.unsupported("offset OAMD carrier timing") }
            let metadata = try metadataDecoder.decode(OAMDStructure(pair.oamd.data), frameSample: sample)
            if identities.isEmpty {
                identities = metadata.identities
                updates = identities.map { _ in [] }
                timelines = try identities.map { _ in try OAMDTimeline(updates: []) }
                published = identities.map { _ in 0 }
                priorities = identities.map { _ in nil }
            }
            guard identities == metadata.identities else { throw SpecError.unsupported("changing OAMD topology") }
            if let trim = metadata.trim {
                try trim.validateObjectMonitor(sample: sample)
                if trimUpdates.last?.trim != trim {
                    trimUpdates.append(OAMDTrimUpdate(sample: sample, trim: trim))
                    if trim.uninterpretedElement != nil {
                        FileHandle.standardError.write(Data("monitor_trim_notice=warp_mode=\(trim.warp) 为保留值；原始 trim 已保存，对象监听未应用布局修剪与位置变形\n".utf8))
                    } else if trim.requiresRendererProcessing {
                        FileHandle.standardError.write(Data("monitor_trim_notice=布局 trim / warp 已保留；当前对象监听未应用布局修剪与位置变形\n".utf8))
                    }
                }
            }
            for track in updates.indices {
                for update in metadata.updates[track] where update.target.active {
                    if let priority = priorities[track], priority != update.target.priority {
                        throw SpecError.unsupported("time-varying ADM pack importance")
                    }
                    priorities[track] = update.target.priority
                }
                try timelines[track].append(metadata.updates[track])
                updates[track] += metadata.updates[track]
            }
            try emit(jocDecoder.decode(pcm: pcm, coefficients: JOCCoefficients(pair.joc.data), metadata: metadata))
            sample += Int64(header.samples)
            // First audio is immediate; continuation commits roughly every ¼s.
            if index == 0 || index % 8 == 7 { try publish() }
        }
        guard sample == input.sampleCount else { throw SpecError.invalid("OAMD/audio sample count mismatch") }
        try emit(jocDecoder.flush(identities: identities))
        try publish()
        guard written == input.sampleCount else { throw SpecError.invalid("monitor PCM incomplete") }
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try SpecOutput.writeNew(encoder.encode(trimUpdates), to: directory.appendingPathComponent("objects.wav.trim.json"))
    }
}
