import Foundation

/// TS 103 420 V1.2.1 6.2.1–6.2.4. Huffman coefficients are a
/// separate next stage; parsing these headers never produces object PCM.
struct JOCSideInfo {
    struct Object {
        let bands: Int
        let sparse: Bool
        let quantization: Int
        let steep: Bool
        let points: Int
        let offsets: [Int]
    }
    let downmixConfiguration: Int
    let inputChannels: Int
    let objectCount: Int
    let clipGainX: Int
    let clipGainY: Int
    let sequence: Int
    let objects: [Object?]
    let coefficientBitOffset: Int

    init(_ payload: Data) throws {
        var r = try BitReader(payload)
        downmixConfiguration = try r.read(3)
        guard downmixConfiguration < 5 else { throw SpecError.unsupported("reserved JOC downmix") }
        inputChannels = [5, 7, 7, 5, 7][downmixConfiguration]
        objectCount = try r.read(6) + 1
        guard objectCount <= 16 else { throw SpecError.invalid("JOC object count exceeds 16") }
        guard try r.read(3) == 0 else { throw SpecError.unsupported("reserved JOC extension") }
        clipGainX = try r.read(3); clipGainY = try r.read(5); sequence = try r.read(10)
        var parsed: [Object?] = []
        for _ in 0..<objectCount {
            guard try r.flag() else { parsed.append(nil); continue }
            let bands = [1, 3, 5, 7, 9, 12, 15, 23][try r.read(3)]
            let sparse = try r.flag(), quantization = [96, 192][try r.read(1)]
            let steep = try r.flag(), points = try r.read(1) + 1
            let offsets = steep ? try (0..<points).map { _ in try r.read(5) + 1 } : []
            if offsets.count == 2, offsets[0] > offsets[1] { throw SpecError.invalid("JOC data-point order") }
            parsed.append(Object(bands: bands, sparse: sparse, quantization: quantization,
                                 steep: steep, points: points, offsets: offsets))
        }
        objects = parsed; coefficientBitOffset = r.position
    }
}
