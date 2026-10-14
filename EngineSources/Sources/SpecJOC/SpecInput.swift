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
        if data.starts(with: [0x0b,0x77]) { samples = [0..<data.count] }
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
                offsets.append(count)
                if header.streamType != 1 { count += Int64(header.samples) }
                cursor += header.bytes
            }
        }
        guard !frames.isEmpty, let rate else { throw SpecError.invalid("empty E-AC-3 input") }
        self.data = data; self.frames = frames; sampleOffsets = offsets; sampleCount = count; sampleRate = rate
    }

    func frame(_ index: Int) -> Data { Data(data[frames[index]]) }

    func frameIndex(at seconds: Double) -> Int {
        let sample = min(Double(sampleCount), max(0, seconds * Double(sampleRate)))
        var low = 0, high = frames.count
        while low < high {
            let mid = (low + high) / 2
            if Double(sampleOffsets[mid]) <= sample { low = mid + 1 } else { high = mid }
        }
        return max(0, low - 1)
    }

    private init(data: Data, frames: [Range<Int>], sampleOffsets: [Int64], sampleCount: Int64, sampleRate: Int) {
        self.data = data; self.frames = frames; self.sampleOffsets = sampleOffsets; self.sampleCount = sampleCount; self.sampleRate = sampleRate
    }

    func prefix(seconds: Double) throws -> Self {
        guard seconds.isFinite, seconds > 0 else { throw SpecError.invalid("priority duration") }
        var count: Int64 = 0, end = 0
        while end < frames.count, Double(count) / Double(sampleRate) < seconds {
            let header = try EAC3Frame(frame(end))
            if header.streamType != 1 { count += Int64(header.samples) }
            end += 1
        }
        return Self(data: data, frames: Array(frames.prefix(end)), sampleOffsets: Array(sampleOffsets.prefix(end)), sampleCount: count, sampleRate: sampleRate)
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
            let raw = input.frame(index), header = try EAC3Frame(raw), pcm = try pcmDecoder.decode(raw)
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
