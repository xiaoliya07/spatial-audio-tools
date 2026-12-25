import Foundation

@main struct SpecJOCSmoke {
    struct Bits {
        var values: [UInt8] = []
        mutating func put(_ value: Int, _ width: Int) {
            for shift in (0..<width).reversed() { values.append(UInt8((value >> shift) & 1)) }
        }
        mutating func bytes(_ data: Data) { for byte in data { put(Int(byte), 8) } }
        var data: Data {
            var result = Data(repeating: 0, count: (values.count + 7) / 8)
            for (index, value) in values.enumerated() { result[index / 8] |= value << (7 - index % 8) }
            return result
        }
    }
    static func frame(blockCode: Int, halfRate: Int? = nil, stream: Int = 0) -> Data {
        var b = Bits()
        b.put(0x0b77, 16); b.put(stream, 2); b.put(0, 3); b.put(31, 11)
        b.put(halfRate == nil ? 0 : 3, 2); b.put(halfRate ?? blockCode, 2)
        b.put(7, 3); b.put(1, 1); b.put(16, 5); b.put(31, 5); b.put(0, 1)
        if stream == 1 { b.put(0, 1) }
        b.put(0, 1); b.put(0, 1)
        if stream == 0 && halfRate == nil && blockCode != 3 { b.put(0, 1) }
        b.put(1, 1); b.put(1, 6); b.put(1, 8); b.put(16, 8)
        return b.data + Data(repeating: 0, count: 64 - b.data.count)
    }
    static func metadata(codecData: Bool = true) -> Data {
        var joc = Bits()
        joc.put(3, 3); joc.put(14, 6); joc.put(0, 3)
        joc.put(4, 3); joc.put(0, 5); joc.put(0, 10)
        for _ in 0..<15 { joc.put(0, 1) }
        var body = Bits(); body.put(0, 2); body.put(0, 3)
        for (id, payload) in [(11, Data([0x1e])), (14, joc.data)] {
            body.put(id, 5)
            body.put(0, 1); body.put(0, 1); body.put(1, 1); body.put(0, 3)
            body.put(codecData ? 1 : 0, 1)
            if codecData { body.put(0, 8) }
            body.put(0, 1); body.put(1, 1); body.put(0, 2); body.put(0, 5); body.put(0, 2)
            body.put(payload.count, 8); body.put(0, 1); body.bytes(payload)
        }
        body.put(0, 5); body.put(1, 2); body.put(0, 2); body.put(0, 8)
        var sync = Bits(); sync.put(0x5838, 16); sync.put(body.data.count, 16); sync.bytes(body.data)
        return sync.data
    }
    static func codes(_ tree: [[Int]]) -> [Int: [UInt8]] {
        var result: [Int: [UInt8]] = [:]
        func visit(_ node: Int, _ path: [UInt8]) {
            for bit in 0..<2 {
                let next = tree[node][bit], code = path + [UInt8(bit)]
                if next <= 0 { result[-next - 1] = code }
                else { visit(next, code) }
            }
        }
        visit(0, [])
        return result
    }
    static func matrixPayload(sequence: Int, downmixConfiguration: Int = 0,
                              clipX: Int = 4, clipY: Int = 0, deltas: [Int] = [5,0,0,0,0]) -> Data {
        precondition(deltas.count == 5)
        var b = Bits()
        b.put(downmixConfiguration, 3); b.put(0, 6); b.put(0, 3)
        b.put(clipX, 3); b.put(clipY, 5); b.put(sequence, 10)
        b.put(1, 1); b.put(0, 3); b.put(0, 1); b.put(0, 1); b.put(0, 1); b.put(0, 1)
        let table = codes(StandardTables.coarseMatrix)
        for delta in deltas { b.values += table[delta]! }
        return b.data
    }
    static func check(_ condition: Bool) { precondition(condition) }
    static func rejects(_ operation: () throws -> Void) {
        do { try operation(); fatalError("Expected rejection") } catch { }
    }
    static func main() throws {
        try SpecDecoderBoundaryChecks.run()
        try SpecPipelineChecks.run()
        try SpecAudioChecks.run()
        var reader = try BitReader(Data([0xa5, 0x5a]), start: 3, length: 10)
        check(try reader.read(5) == 5)
        check(try reader.read(5) == 11)
        rejects { _ = try reader.read(1) }
        rejects { _ = try BitReader(Data([0]), start: -1) }
        rejects { _ = try BitReader(Data([0]), start: 4, length: 5) }
        var variable = try BitReader(Data([0x20])) // n=2: 00 1 00 0 -> 4
        check(try variable.variable(2) == 4)
        var single = try BitReader(Data([0x80])) // n=2: 10 0 -> 2
        check(try single.variable(2) == 2)
        var unaligned = try BitReader(Data([0xab, 0xcd, 0xe0]), start: 4, length: 16)
        check(try unaligned.bytes(2) == Data([0xbc, 0xde]))
        rejects { _ = try ISOBaseMedia(data: Data([0,0,0,7,0x66,0x72,0x65,0x65])).boxes(in: 0..<8) }
        rejects { _ = try ISOBaseMedia(data: Data([0,0,0,16,0x66,0x72,0x65,0x65])).boxes(in: 0..<8) }
        let box = try ISOBaseMedia(data: Data([0,0,0,0,0x66,0x72,0x65,0x65])).boxes(in: 0..<8)
        precondition(box.count == 1 && box[0].type == "free" && box[0].payload.isEmpty)
        rejects { _ = try EAC3Frame(Data(repeating: 0, count: 20)) }
        precondition(EMDF.candidates(in: Data([1,2,3,4]), startingAt: 80).isEmpty)
        rejects { _ = try JOCSideInfo(Data([0xe0,0,0,0])) } // reserved downmix
        rejects { _ = try JOCSideInfo(Data()) }
        for code in 0..<4 {
            let parsed = try EAC3Frame(frame(blockCode: code))
            precondition(parsed.blocks == [1,2,3,6][code] && parsed.sampleRate == 48_000)
            precondition(parsed.extensionTypeA && parsed.complexity == 16)
        }
        for half in 0..<3 {
            let parsed = try EAC3Frame(frame(blockCode: 3, halfRate: half))
            precondition(parsed.blocks == 6 && parsed.sampleRate == [24_000,22_050,16_000][half])
        }
        rejects { _ = try EAC3Frame(frame(blockCode: 3, halfRate: 3)) }
        let dependent = try EAC3Frame(frame(blockCode: 3, stream: 1))
        precondition(dependent.streamType == 1 && dependent.extensionTypeA)
        let valid = try EMDF(frame: metadata(), bitOffset: 0)
        check(try valid.objectRestrictionViolations().isEmpty)
        let pair = try valid.objectPair(), parsedJOC = try JOCSideInfo(pair.joc.data)
        precondition(parsedJOC.objectCount == 15 && parsedJOC.inputChannels == 5 && parsedJOC.objects.allSatisfy { $0 == nil })
        let incompatible = try EMDF(frame: metadata(codecData: false), bitOffset: 0)
        check(try incompatible.objectRestrictionViolations().count == 2)
        rejects { _ = try EMDF(frame: metadata().dropLast(), bitOffset: 0) }
        var shifted = Bits(); shifted.put(0, 3); shifted.bytes(metadata())
        let candidates = EMDF.candidates(in: shifted.data, startingAt: 0)
        precondition(candidates.count == 1 && candidates[0].bitOffset == 3)
        for tree in [StandardTables.coarseMatrix, StandardTables.fineMatrix, StandardTables.coarseVector,
                     StandardTables.fineVector, StandardTables.fiveChannelIndex, StandardTables.sevenChannelIndex] {
            for (symbol, code) in codes(tree) {
                let bits = Bits(values: code)
                var reader = try BitReader(bits.data, length: code.count)
                check(try JOCCoefficients.huffman(&reader, tree: tree) == symbol)
                precondition(reader.remaining == 0)
                var short = try BitReader(bits.data, length: code.count - 1)
                rejects { _ = try JOCCoefficients.huffman(&short, tree: tree) }
            }
        }
        check(try JOCCoefficients.band(for: 24, count: 15) == 13) // normative example
        check(try JOCCoefficients.band(for: 63, count: 23) == 22)
        for count in [1,3,5,7,9,12,15,23] {
            let bands = try (0..<64).map { try JOCCoefficients.band(for: $0, count: count) }
            precondition(Set(bands).count == count && bands.sorted() == bands)
        }
        let coefficients = try JOCCoefficients(matrixPayload(sequence: 0))
        let target = 5.0 * 820 / 4096
        precondition(abs(coefficients.objects[0]!.values[0][0][0] - target) < 1e-12)
        precondition(coefficients.objects[0]!.values[0].dropFirst().allSatisfy { $0 == [0] })
        var interpolator = JOCInterpolation()
        let interpolated = try interpolator.coefficients(coefficients)[0]!
        precondition(abs(interpolated[0][0][0] - target / 24) < 1e-12)
        precondition(abs(interpolated[23][0][63] - target) < 1e-12)
        let held = try interpolator.coefficients(JOCCoefficients(matrixPayload(sequence: 1)))[0]!
        precondition(abs(held[0][0][0] - target) < 1e-12)
        rejects { _ = try interpolator.coefficients(JOCCoefficients(matrixPayload(sequence: 3))) }
        let a = Array(repeating: ComplexSample(real: 1, imaginary: 2), count: 64)
        let b = Array(repeating: ComplexSample(real: -2, imaginary: 1), count: 64)
        let mixed = try JOCQMFMatrix.mix(channels: [a,b], coefficients: [Array(repeating: 3, count: 64), Array(repeating: 2, count: 64)])
        precondition(mixed.allSatisfy { $0.real == -1 && $0.imaginary == 8 })
        var analysis = QMFAnalysis(), synthesis = QMFSynthesis()
        for _ in 0..<30 {
            let spectrum = try analysis.transform(Array(repeating: 0, count: 64))
            let pcm = try synthesis.transform(spectrum)
            precondition(spectrum.allSatisfy { $0.real == 0 && $0.imaginary == 0 } && pcm.allSatisfy { $0 == 0 })
        }
        rejects { _ = try analysis.transform(Array(repeating: .nan, count: 64)) }
        rejects { _ = try synthesis.transform([]) }
        print("PASS bounded bit reads, continuation bias, non-byte-aligned bytes, malformed boxes and reserved JOC profiles")
        print("PASS E-AC-3 block/half-rate/dependent headers; EMDF boundaries, unaligned carrier and strict configuration diagnostics")
        print("PASS complete Huffman leaves/truncation, normative band example, coefficient dequantization/interpolation, complex matrix and QMF silence")
        if CommandLine.arguments.count == 2 {
            let report = try SpecInspector.inspect(URL(fileURLWithPath: CommandLine.arguments[1]))
            precondition(report["joc_object_counts"] as? [Int] == [15])
            precondition(report["oamd_object_counts"] as? [Int] == [16])
            precondition(report["paired_emdf_candidates"] as? Int == 5144)
            precondition(report["extension_type_a_frames"] as? Int == 5144)
            precondition(report["independent_samples"] as? Int == 7_901_184)
            precondition((report["candidate_failures"] as? [[String: Any]])?.isEmpty == true)
            precondition(report["object_payload_restriction_violation_frames"] as? Int == 5144)
            precondition(report["object_payload_restriction_violations"] as? [String] == ["JOC: codecdatae must be 1", "OAMD: codecdatae must be 1"])
            precondition(report["normative_decode_admitted"] as? Bool == false)
            precondition(report["joc_coefficient_frames_decoded"] as? Int == 5144)
            precondition((report["joc_coefficient_failures"] as? [[String: Any]])?.isEmpty == true)
            precondition(report["oamd_structure_frames_parsed"] as? Int == 5144)
            precondition((report["oamd_structure_failures"] as? [[String: Any]])?.isEmpty == true)
            precondition(report["oamd_dynamic_object_counts"] as? [Int] == [15])
            precondition(report["oamd_bed_label_sets"] as? [String] == ["RC_LFE"])
            precondition(report["oamd_property_frames_decoded"] as? Int == 5144)
            precondition(report["oamd_property_updates"] as? Int == 82304)
            precondition((report["oamd_property_failures"] as? [[String: Any]])?.isEmpty == true)
            precondition(report["dynamic_positions_decoded"] as? Bool == true)
            precondition(report["eac3_pcm_frames_decoded"] as? Int == 5144)
            precondition(report["eac3_pcm_samples_decoded"] as? Int == 7_901_184)
            precondition(report["audio_block_anchored_emdf_frames"] as? Int == 5144)
            precondition(report["frame_crc_verified"] as? Bool == true)
            precondition((report["eac3_pcm_failures"] as? [[String: Any]])?.isEmpty == true)
            print("PASS EASY: all 5144 E-AC-3 PCM/CRC frames, audio-block-anchored EMDF and all 82304 OAMD property updates")
        }
    }
}
