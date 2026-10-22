import Foundation

enum SpecDecoderBoundaryChecks {
    typealias Bits = SpecJOCSmoke.Bits
    static func check(_ value: Bool) { precondition(value) }
    static func reject(_ operation: () throws -> Void) { SpecJOCSmoke.rejects(operation) }

    static func run() throws {
        // Independent bit-at-a-time oracle, including sliced Data with a
        // nonzero startIndex, every origin and width, and exact end bounds.
        let bytes: [UInt8] = [0xa9,0x51,0xfe,0x02,0x83,0x77,0x24,0xc6]
        let storage = Data([0,0,0] + bytes)
        for data in [Data(bytes), storage.dropFirst(3)] {
            for start in 0...64 {
                for width in 0...min(32, 64 - start) {
                    var reader = try BitReader(data, start: start, length: width)
                    let expected = (0..<width).reduce(0) { value, bit in
                        let index = start + bit
                        return (value << 1) | Int((bytes[index / 8] >> (7 - index % 8)) & 1)
                    }
                    check(try reader.read(width) == expected)
                    let position = reader.position
                    reject { _ = try reader.read(1) }
                    reject { try reader.skip(1) }
                    precondition(reader.position == position)
                }
                for count in 0...((64 - start) / 8) {
                    var reader = try BitReader(data, start: start, length: count * 8)
                    let expected = (0..<count).map { byte -> UInt8 in
                        (0..<8).reduce(UInt8(0)) { value, bit in
                            let index = start + byte * 8 + bit
                            return (value << 1) | ((bytes[index / 8] >> (7 - index % 8)) & 1)
                        }
                    }
                    check(try reader.bytes(count) == Data(expected))
                }
            }
        }
        for start in [Int.min, -1, 65, Int.max] { reject { _ = try BitReader(Data(bytes), start: start) } }
        for length in [Int.min, -1, 65, Int.max] { reject { _ = try BitReader(Data(bytes), length: length) } }
        let media = ISOBaseMedia(data: Data([1,2,3,4,5,6,7,8,9]).dropFirst())
        check(try media.u32(0) == 0x02030405 && media.u64(0) == 0x0203040506070809)
        for offset in [Int.min, -1, 9, Int.max] {
            reject { _ = try media.u32(offset) }; reject { _ = try media.u64(offset) }
        }
        let box = ISOBaseMedia.Box(type: "test", payload: 0..<8, whole: 0..<8)
        for stride in [Int.min, -1, 0] { reject { _ = try media.entries(box, stride: stride) } }
        for shape in [(0,1), (17,1), (4,0), (16,9)] {
            var reader = try BitReader(Data(repeating: 0xff, count: 32))
            reject { _ = try OAMDStructure.boundedVariable(&reader, width: shape.0, groups: shape.1) }
        }
        var overflow = try BitReader(Data(repeating: 0xff, count: 32))
        reject { _ = try OAMDStructure.boundedVariable(&overflow, width: 16, groups: 8) }
        try rollbackChecks()
        try oamdMasks()
        try malformedChecks()
        print("PASS exhaustive bounded reads/bytes, sliced Data, extreme integers, malformed parser inputs and JOC failure rollback")
    }

    static func oamdMasks() throws {
        // TS 103 420 semantic Tables 30/31. Start from deliberately asymmetric
        // values so a reversed mask cannot pass by symmetry or default reuse.
        for basic in 0..<4 {
            for render in 0..<16 {
                var body = Bits(); SpecPipelineChecks.timing(&body, blocks: 2)
                SpecPipelineChecks.fullProperties(&body, x: 11)
                body.put(0,1); body.put(3,2); body.put(basic,2)
                if basic & 2 != 0 { body.put(2,2); body.put(20,6) }
                if basic & 1 != 0 { body.put(0,1); body.put(9,5) }
                body.put(3,2); body.put(render,4)
                if render & 8 != 0 {
                    body.put(0,1); body.put(47,6); body.put(19,6); body.put(0,1); body.put(7,4)
                    body.put(1,1); body.put(0,1); body.put(3,4)
                }
                if render & 4 != 0 { body.put(3,3); body.put(0,1) }
                if render & 2 != 0 { body.put(2,2); body.put(3,5); body.put(13,5); body.put(23,5) }
                if render & 1 != 0 { body.put(1,1); body.put(2,3); body.put(3,2) }
                body.put(1,1); body.put(0,1) // snap, no additional data
                var parser = OAMDStateDecoder()
                let decoded = try parser.decode(OAMDStructure(SpecPipelineChecks.payload(object: body)), frameSample: 0)
                let p = decoded.updates[0][1].target
                SpecPipelineChecks.close(p.gain, basic & 2 != 0 ? pow(10, -6.0 / 20) : 1)
                SpecPipelineChecks.close(p.priority, basic & 1 != 0 ? 9.0 / 32 : 1)
                SpecPipelineChecks.close(p.x, Double(render & 8 != 0 ? 47 : 11) / 62)
                SpecPipelineChecks.close(p.y, Double(render & 8 != 0 ? 19 : 31) / 62)
                SpecPipelineChecks.close(p.z, render & 8 != 0 ? -7.0 / 15 : 0)
                precondition(p.distance == (render & 8 != 0 ? 2 : 1))
                precondition(p.zones == (render & 4 != 0 ? 3 : 0) && p.elevation == (render & 4 == 0))
                SpecPipelineChecks.close(p.width, render & 2 != 0 ? 3.0 / 31 : 0)
                SpecPipelineChecks.close(p.depth, render & 2 != 0 ? 13.0 / 31 : 0)
                SpecPipelineChecks.close(p.height, render & 2 != 0 ? 23.0 / 31 : 0)
                precondition(p.screen == (render & 1 != 0) && p.snap)
                SpecPipelineChecks.close(p.screenFactor, render & 1 != 0 ? 3.0 / 8 : 0)
                SpecPipelineChecks.close(p.depthFactor, render & 1 != 0 ? 2 : 1)
            }
        }
        print("PASS all 64 asymmetric OAMD basic/render mask combinations against ETSI Tables 30/31")
    }

    static func twoPoints(_ sequence: Int) throws -> JOCCoefficients {
        var bits = Bits()
        // One object, five inputs, one band, two linear data points.
        bits.put(0,3); bits.put(0,6); bits.put(0,3)
        bits.put(4,3); bits.put(0,5); bits.put(sequence,10)
        bits.put(1,1); bits.put(0,3); bits.put(0,1); bits.put(0,1); bits.put(0,1); bits.put(1,1)
        let codes = SpecJOCSmoke.codes(StandardTables.coarseMatrix)
        for delta in [1,0,0,0,0,2,0,0,0,0] { bits.values += codes[delta]! }
        return try JOCCoefficients(bits.data)
    }

    static func rollbackChecks() throws {
        let first = try JOCCoefficients(SpecJOCSmoke.matrixPayload(sequence: 0))
        let next = try twoPoints(1)
        var subject = JOCInterpolation(), reference = JOCInterpolation()
        _ = try subject.coefficients(first); _ = try reference.coefficients(first)
        reject { _ = try subject.coefficients(next, timeslots: 1) }
        check(try subject.coefficients(next) == reference.coefficients(next))
        // Force a late QMF failure after channels 0...3 have transformed and
        // interpolation has advanced; retry must equal uninterrupted decoding.
        let labels = ["L","R","C","Ls","Rs"]
        var channels = labels.map { _ in Array(repeating: 0.0, count: 1536) }
        channels[0][80] = 0.1; channels[4][1100] = -0.2
        let pcm = EAC3PCMFrame(sampleRate: 48000, labels: labels, channels: channels, skips: [])
        var properties = OAMDProperties(); properties.active = true
        let metadata = OAMDFrameState(identities: [.dynamic(index: 0)], updates: [[OAMDUpdate(sample: 0, rampSamples: 0, target: properties)]], trim: nil)
        var decoder = JOCPCMDecoder(), baseline = JOCPCMDecoder()
        _ = try decoder.decode(pcm: pcm, coefficients: first, metadata: metadata)
        _ = try baseline.decode(pcm: pcm, coefficients: first, metadata: metadata)
        var bad = channels; bad[4][1500] = .nan
        reject { _ = try decoder.decode(pcm: EAC3PCMFrame(sampleRate: 48000, labels: labels, channels: bad, skips: []), coefficients: next, metadata: metadata) }
        check(try decoder.decode(pcm: pcm, coefficients: next, metadata: metadata) == baseline.decode(pcm: pcm, coefficients: next, metadata: metadata))
        check(try decoder.flush(identities: metadata.identities) == baseline.flush(identities: metadata.identities))
        for invalid in [EAC3PCMFrame(sampleRate: 48000, labels: labels, channels: [], skips: []),
                        EAC3PCMFrame(sampleRate: 48000, labels: ["L","L","C","Ls","Rs"], channels: channels, skips: [])] {
            reject { _ = try decoder.decode(pcm: invalid, coefficients: first, metadata: metadata) }
        }
        let invalidMetadata = OAMDFrameState(identities: metadata.identities, updates: [], trim: nil)
        reject { _ = try decoder.decode(pcm: pcm, coefficients: first, metadata: invalidMetadata) }
    }

    static func malformedChecks() throws {
        // Fixed seed makes every parser mutation reproducible. These checks
        // assert safe success/rejection, never force malformed data to pass.
        var seed: UInt64 = 0x51ec0a4d
        func random() -> UInt8 { seed = seed &* 6364136223846793005 &+ 1; return UInt8(truncatingIfNeeded: seed >> 32) }
        for n in 0..<4000 {
            let data = Data((0..<(n % 97)).map { _ in random() })
            _ = try? EAC3Frame(data)
            _ = try? EMDF(frame: data, bitOffset: n % 8)
            _ = try? JOCCoefficients(data)
            if let structure = try? OAMDStructure(data) {
                var decoder = OAMDStateDecoder(trimPolicy: .monitorPreserveReservedWarp)
                _ = try? decoder.decode(structure, frameSample: 0)
            }
            _ = try? ISOBaseMedia(data: data).boxes(in: 0..<data.count)
        }
        let original = SpecPipelineChecks.audioFrame()
        for bit in 0..<(original.count - 2) * 8 {
            var raw = original; raw[bit / 8] ^= 1 << (7 - bit % 8)
            let crc = EAC3CRC.residual(raw.dropLast(2))
            raw[raw.count - 2] = UInt8(crc >> 8); raw[raw.count - 1] = UInt8(crc & 255)
            // A rejected variant must leave the known-good frame decodable.
            var fresh = EAC3PCMDecoder()
            // Accepted variants can have a different valid topology; compare
            // rollback only when rejection actually occurred.
            var rollback = EAC3PCMDecoder()
            do { _ = try rollback.decode(raw) } catch {
                check(try rollback.decode(original).channels == fresh.decode(original).channels)
            }
        }
    }
}
