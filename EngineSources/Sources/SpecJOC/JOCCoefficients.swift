import Foundation

/// TS 103 420 6.2.5 / 6.6.2–6.6.4. Decodes coefficient data only.
/// No E-AC-3 PCM, spatial identities, or renderer output are inferred here.
struct JOCCoefficients {
    struct Object {
        let info: JOCSideInfo.Object
        /// [data point][input channel][parameter band].
        let values: [[[Double]]]
    }
    let side: JOCSideInfo
    let objects: [Object?]

    static func huffman(_ reader: inout BitReader, tree: [[Int]]) throws -> Int {
        var node = 0
        for _ in 0..<tree.count {
            guard (0..<tree.count).contains(node), tree[node].count == 2 else { throw SpecError.invalid("Huffman tree") }
            node = tree[node][try reader.read(1)]
            if node <= 0 { return -node - 1 }
        }
        throw SpecError.invalid("cyclic Huffman code")
    }

    init(_ payload: Data) throws {
        side = try JOCSideInfo(payload)
        var r = try BitReader(payload, start: side.coefficientBitOffset)
        var decoded: [Object?] = []
        for info in side.objects {
            guard let info else { decoded.append(nil); continue }
            let fine = info.quantization == 192
            let quantOffset = info.sparse ? (fine ? 100 : 50) : info.quantization / 2
            let coefficientTree = info.sparse
                ? (fine ? StandardTables.fineVector : StandardTables.coarseVector)
                : (fine ? StandardTables.fineMatrix : StandardTables.coarseMatrix)
            let indexTree = side.inputChannels == 5 ? StandardTables.fiveChannelIndex : StandardTables.sevenChannelIndex
            var points: [[[Double]]] = []
            for _ in 0..<info.points {
                var quantized = Array(repeating: Array(repeating: quantOffset, count: info.bands), count: side.inputChannels)
                if info.sparse {
                    var indices = [try r.read(3)]
                    guard indices[0] < side.inputChannels else { throw SpecError.invalid("sparse input channel") }
                    for _ in 1..<info.bands { indices.append(try Self.huffman(&r, tree: indexTree)) }
                    var symbols: [Int] = []
                    for _ in 0..<info.bands { symbols.append(try Self.huffman(&r, tree: coefficientTree)) }
                    for band in 0..<info.bands {
                        // Literal differential index expression in Pseudocode 2.
                        let channel = band == 0 ? indices[0] : (indices[band - 1] + indices[band]) % side.inputChannels
                        quantized[channel][band] = ((band == 0 ? quantOffset : quantized[channel][band - 1]) + symbols[band]) % info.quantization
                    }
                } else {
                    for channel in 0..<side.inputChannels {
                        for band in 0..<info.bands {
                            let delta = try Self.huffman(&r, tree: coefficientTree)
                            quantized[channel][band] = ((band == 0 ? quantOffset : quantized[channel][band - 1]) + delta) % info.quantization
                        }
                    }
                }
                let scale = 820.0 / (4096 * (fine ? 2.0 : 1.0))
                points.append(quantized.map { $0.map { Double($0 - info.quantization / 2) * scale } })
            }
            decoded.append(Object(info: info, values: points))
        }
        guard r.remaining < 8, try r.read(r.remaining) == 0 else { throw SpecError.invalid("JOC trailing padding") }
        objects = decoded
    }

    /// TS 103 420 6.5 Table 54, compacted by contiguous subband ranges.
    static func band(for subband: Int, count: Int) throws -> Int {
        guard (0..<64).contains(subband), let bands = bandMaps[count] else { throw SpecError.invalid("JOC band mapping") }
        return bands[subband]
    }

    private static let bandMaps: [Int: [Int]] = {
        let starts = [0,1,2,3,4,5,6,7,8,9,10,11,12,14,16,18,20,23,26,30,35,41,48]
        let rows = [
            [0,0,0,0,0,0,0,0], [1,1,1,1,1,1,0,0], [2,2,2,2,2,1,0,0],
            [3,3,3,3,2,2,1,0], [4,4,4,3,3,2,1,0], [5,5,4,4,3,2,1,0],
            [6,6,5,4,3,2,1,0], [7,7,5,5,3,2,1,0], [8,8,6,5,4,2,1,0],
            [9,9,6,6,4,3,1,0], [10,9,6,6,4,3,1,0], [11,10,7,6,4,3,1,0],
            [12,10,7,6,4,3,1,0], [13,11,8,7,5,3,2,0], [14,11,8,7,5,3,2,0],
            [15,12,9,7,5,3,2,0], [16,12,9,7,5,3,2,0], [17,13,10,8,6,4,2,0],
            [18,13,10,8,6,4,2,0], [19,13,10,8,6,4,2,0], [20,14,11,8,6,4,2,0],
            [21,14,11,8,6,4,2,0], [22,14,11,8,6,4,2,0]
        ]
        return [23,15,12,9,7,5,3,1].enumerated().reduce(into: [Int: [Int]]()) { table, entry in
            table[entry.element] = (0..<64).map { subband in rows[starts.lastIndex(where: { $0 <= subband })!][entry.offset] }
        }
    }()
}

/// TS 103 420 6.6.5. Stateful matrix interpolation, before QMF audio mixing.
/// Absent objects are returned as nil; their policy is not silently invented.
struct JOCInterpolation {
    private var previous: [[[Double]]] = []
    private var configuration: (objects: Int, channels: Int)?
    private var lastSequence: Int?

    mutating func coefficients(_ frame: JOCCoefficients, timeslots: Int = 24) throws -> [[[[Double]]]?] {
        var candidate = self
        let result = try candidate.interpolate(frame, timeslots: timeslots)
        self = candidate
        return result
    }

    private mutating func interpolate(_ frame: JOCCoefficients, timeslots: Int) throws -> [[[[Double]]]?] {
        guard timeslots > 0, timeslots <= 32 else { throw SpecError.invalid("QMF timeslot count") }
        let objects = frame.side.objectCount, channels = frame.side.inputChannels
        if let configuration, configuration.objects != objects || configuration.channels != channels {
            throw SpecError.unsupported("JOC topology change requires a new decoder state")
        }
        if previous.isEmpty {
            configuration = (objects, channels)
            previous = Array(repeating: Array(repeating: Array(repeating: 0, count: 64), count: channels), count: objects)
        }
        // Splice indication is explicit; an arbitrary seek must create/reset this state.
        if frame.side.sequence == 0 {
            previous = previous.map { $0.map { $0.map { _ in 0 } } }
        } else if let lastSequence {
            guard frame.side.sequence == (lastSequence == 1023 ? 1 : lastSequence + 1) else {
                throw SpecError.invalid("JOC sequence discontinuity; reset decoder at seek/splice")
            }
        }
        lastSequence = frame.side.sequence
        var result: [[[[Double]]]?] = []
        for (index, object) in frame.objects.enumerated() {
            guard let object else { result.append(nil); continue }
            let info = object.info
            guard info.points > 0, object.values.count == info.points,
                  object.values.allSatisfy({ $0.count == channels && $0.allSatisfy { $0.count == info.bands } }) else {
                throw SpecError.invalid("JOC coefficient point shape")
            }
            var matrix = Array(repeating: Array(repeating: Array(repeating: 0.0, count: 64), count: channels), count: timeslots)
            for channel in 0..<channels {
                for subband in 0..<64 {
                    let band = try JOCCoefficients.band(for: subband, count: info.bands)
                    let before = previous[index][channel][subband], first = object.values[0][channel][band]
                    let last = object.values[info.points - 1][channel][band]
                    for slot in 0..<timeslots {
                        let value: Double
                        if info.steep {
                            if slot < info.offsets[0] { value = before }
                            else if info.points == 1 || slot < info.offsets[1] { value = first }
                            else { value = last }
                        } else if info.points == 1 {
                            value = before + Double(slot + 1) * (first - before) / Double(timeslots)
                        } else {
                            let split = timeslots / 2
                            guard split > 0 else { throw SpecError.invalid("two-point interpolation window") }
                            value = slot < split
                                ? before + Double(slot + 1) * (first - before) / Double(split)
                                : first + Double(slot - split + 1) * (last - first) / Double(timeslots - split)
                        }
                        matrix[slot][channel][subband] = value
                    }
                    previous[index][channel][subband] = last
                }
            }
            result.append(matrix)
        }
        return result
    }
}
