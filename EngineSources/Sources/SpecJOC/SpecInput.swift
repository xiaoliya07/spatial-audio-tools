import Foundation

struct SpecEAC3Input {
    let data: Data
    let frames: [Range<Int>]
    let sampleOffsets: [Int64]
    let sampleCount: Int64
    let sampleRate: Int

    init(_ url: URL) throws {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        let samples: [Range<Int>]
        let burst = data.starts(with: [1, 16, 0, 1])
        if burst || (data.starts(with: [11,119]) && data.count >= 6 && data[5] >> 3 <= 10) {
            try self.init(disc: data, wrapped: burst)
            return
        }
        if data.starts(with: [11,119]) { samples = [0..<data.count] }
        else { samples = try ISOBaseMedia(data: data).eac3Track().samples.map(\.range) }
        var frames: [Range<Int>] = [], offsets: [Int64] = [], count: Int64 = 0, rate: Int?
        for sample in samples {
            var cursor = sample.lowerBound
            while cursor < sample.upperBound {
                // Read the syncframe's 11-bit frmsiz before copying. Copying the
                // entire remaining raw stream here made indexing quadratic.
                guard sample.upperBound - cursor >= 4 else { throw SpecError.invalid("truncated syncframe header") }
                let length = ((Int(data[cursor + 2] & 7) << 8 | Int(data[cursor + 3])) + 1) * 2
                guard length <= sample.upperBound - cursor else { throw SpecError.invalid("sample/syncframe boundary") }
                let header = try EAC3Frame(Data(data[cursor..<cursor + length]))
                guard header.bytes <= sample.upperBound - cursor else { throw SpecError.invalid("sample/syncframe boundary") }
                guard rate == nil || rate == header.sampleRate else { throw SpecError.unsupported("mixed sample rates") }
                rate = header.sampleRate
                frames.append(cursor..<cursor + header.bytes)
                if header.streamType == 1 {
                    guard let offset = offsets.last else { throw SpecError.invalid("dependent frame before independent frame") }
                    offsets.append(offset)
                } else { offsets.append(count) }
                if header.streamType != 1 { count += Int64(header.samples) }
                cursor += header.bytes
            }
        }
        guard !frames.isEmpty, let rate else { throw SpecError.invalid("empty E-AC-3 input") }
        self.init(data: data, frames: frames, sampleOffsets: offsets, sampleCount: count, sampleRate: rate)
    }

    func frame(_ index: Int) -> Data { Data(data[frames[index]]) }

    func accessUnit(_ index: Int) -> Data {
        let range = frames[index]
        return Data(data[(range.lowerBound - coreBytes)..<range.upperBound])
    }

    func frameIndex(at seconds: Double) -> Int {
        let sample = min(Double(sampleCount), max(0, seconds * Double(sampleRate)))
        var low = 0, high = frames.count
        while low < high {
            let mid = (low + high) / 2
            if Double(sampleOffsets[mid]) <= sample { low = mid + 1 } else { high = mid }
        }
        var index = max(0, low - 1)
        while index > 0 && sampleOffsets[index] == sampleOffsets[index - 1] { index -= 1 }
        return index
    }

    let coreBytes: Int

    private init(disc data: Data, wrapped: Bool) throws {
        var ranges: [Range<Int>] = [], cursor = 0, coreSize = 0
        while cursor < data.count {
            let start = cursor
            if wrapped {
                guard data[cursor...].starts(with: [1,16,0,1]) else { throw SpecError.invalid("EB3 header") }
                cursor += 16
            }
            guard data.count - cursor >= 6, data[cursor...].starts(with: [11,119]),
                  data[cursor+4] >> 6 == 0, data[cursor+5] >> 3 == 6 else {
                throw SpecError.unsupported("expected 48 kHz Blu-ray AC-3 core")
            }
            let code = Int(data[cursor+4] & 63) / 2
            let rates = [32,40,48,56,64,80,96,112,128,160,192,224,256,320,384,448,512,576,640]
            guard code < rates.count else { throw SpecError.invalid("AC-3 frame size") }
            let bytes = rates[code] * 4
            guard (coreSize == 0 || coreSize == bytes), data.count - cursor >= bytes + 6,
                  EAC3CRC.residual(Data(data[cursor..<cursor+bytes])) == 0 else {
                throw SpecError.invalid("AC-3 core length or CRC")
            }
            coreSize = bytes
            cursor += bytes
            let length = ((Int(data[cursor+2] & 7) << 8 | Int(data[cursor+3])) + 1) * 2
            guard length <= data.count - cursor else { throw SpecError.invalid("truncated dependent frame") }
            let range = cursor..<cursor+length
            let header = try EAC3Frame(Data(data[range]))
            guard header.streamType == 1, header.substreamID == 0, header.samples == 1536,
                  header.sampleRate == 48000, header.channelMap == 0xa010, !wrapped || range.upperBound - start == 4624 else {
                throw SpecError.invalid("Blu-ray substream pairing")
            }
            ranges.append(range)
            cursor = range.upperBound
        }
        self.init(data: data, frames: ranges, sampleOffsets: ranges.indices.map { Int64($0)*1536 },
                  sampleCount: Int64(ranges.count)*1536, sampleRate: 48000, coreBytes: coreSize)
    }

    private init(data: Data, frames: [Range<Int>], sampleOffsets: [Int64], sampleCount: Int64, sampleRate: Int, coreBytes: Int = 0) {
        self.coreBytes = coreBytes
        self.data = data; self.frames = frames; self.sampleOffsets = sampleOffsets; self.sampleCount = sampleCount; self.sampleRate = sampleRate
    }

    func prefix(seconds: Double) throws -> Self {
        guard seconds.isFinite, seconds > 0 else { throw SpecError.invalid("priority duration") }
        var count: Int64 = 0, end = 0
        while end < frames.count, Double(count) / Double(sampleRate) < seconds {
            let header = try EAC3Frame(frame(end))
            if coreBytes > 0 || header.streamType != 1 { count += Int64(header.samples) }
            end += 1
        }
        while end < frames.count && sampleOffsets[end] < count { end += 1 }
        return Self(data: data, frames: Array(frames.prefix(end)), sampleOffsets: Array(sampleOffsets.prefix(end)), sampleCount: count, sampleRate: sampleRate, coreBytes: coreBytes)
    }
}

struct OAMDTrimUpdate: Encodable {
    let sample: Int64
    let trim: OAMDTrim
}

struct SpecOAMDRecording: Encodable {
    let implementation = "Independent Swift public-spec implementation"
    let carrier = "E-AC-3 audio-block skip fields, CRC verified"
    let sampleRate: Int
    let sampleCount: Int64
    let identities: [OAMDIdentity]
    let updates: [[OAMDUpdate]]
    let trimUpdates: [OAMDTrimUpdate]
    let payloadRestrictionIssues: [String]
    let emdfAuthenticationVerified = false
}

enum SpecOAMDExtraction {
    static func extract(_ input: SpecEAC3Input, trimPolicy: OAMDStateDecoder.TrimPolicy = .strict) throws -> SpecOAMDRecording {
        var pcmDecoder = EAC3PCMDecoder(), metadataDecoder = OAMDStateDecoder(trimPolicy: trimPolicy)
        var sample: Int64 = 0, identities: [OAMDIdentity] = [], updates: [[OAMDUpdate]] = [], issues: Set<String> = []
        var trimUpdates: [OAMDTrimUpdate] = []
        for index in input.frames.indices {
            let raw = input.frame(index), header = try EAC3Frame(raw), pcm = try pcmDecoder.metadata(raw)
            guard header.samples == 1536 else { throw SpecError.unsupported("JOC/OAMD requires six-block frames") }
            let carrier = try EMDF.objectCarrier(in: raw, skips: pcm.skips), pair = try carrier.objectPair()
            issues.formUnion(try carrier.objectRestrictionViolations())
            guard pair.oamd.config.sampleOffset == nil else { throw SpecError.unsupported("offset OAMD carrier timing") }
            let frame = try metadataDecoder.decode(OAMDStructure(pair.oamd.data), frameSample: sample)
            if identities.isEmpty { identities = frame.identities; updates = identities.map { _ in [] } }
            guard identities == frame.identities else { throw SpecError.unsupported("changing OAMD topology") }
            // Extraction retains renderer metadata even when ADM conversion cannot
            // represent it. Admission belongs to the conversion stage, not parsing.
            if let trim = frame.trim, trimUpdates.last?.trim != trim {
                trimUpdates.append(OAMDTrimUpdate(sample: sample, trim: trim))
            }
            for track in updates.indices { updates[track] += frame.updates[track] }
            sample += Int64(header.samples)
        }
        guard sample == input.sampleCount else { throw SpecError.invalid("OAMD/audio sample count mismatch") }
        for track in updates { _ = try OAMDTimeline(updates: track) }
        return SpecOAMDRecording(sampleRate: input.sampleRate, sampleCount: sample, identities: identities, updates: updates, trimUpdates: trimUpdates, payloadRestrictionIssues: issues.sorted())
    }
}
