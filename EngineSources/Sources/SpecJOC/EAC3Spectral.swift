import Foundation

enum EAC3Exponents {
    /// TS 102 366 6.1.3: coupling's absolute exponent seeds the differences
    /// but is not itself an exponent of an encoded mantissa.
    static func decode(_ r: inout BitReader, strategy: Int, start: Int, end: Int, coupling: Bool) throws -> [Int] {
        guard (1...3).contains(strategy), start >= 0, end <= 253, start < end else { throw SpecError.invalid("exponent strategy/range") }
        let repeatCount = 1 << (strategy - 1)
        let groups = coupling ? (end - start) / (3 * repeatCount) : (end - 1 + 3 * (repeatCount - 1)) / (3 * repeatCount)
        var exponent = try r.read(4) * (coupling ? 2 : 1)
        guard exponent <= 24 else { throw SpecError.invalid("absolute exponent") }
        var values = Array(repeating: 0, count: 256), bin = start
        if !coupling { values[0] = exponent; bin = 1 }
        for _ in 0..<groups {
            let code = try r.read(7)
            guard code <= 124 else { throw SpecError.invalid("grouped exponent code") }
            for delta in [code / 25 - 2, (code % 25) / 5 - 2, code % 5 - 2] {
                exponent += delta
                guard (0...24).contains(exponent) else { throw SpecError.invalid("decoded exponent out of range") }
                for _ in 0..<repeatCount { if bin < end { values[bin] = exponent }; bin += 1 }
            }
        }
        guard bin >= end else { throw SpecError.invalid("incomplete exponent coverage") }
        return values
    }
}

struct EAC3Allocation {
    struct Delta { let offset: Int; let length: Int; let code: Int }
    var slowDecay = 2, fastDecay = 1, slowGain = 1, knee = 2, floor = 7
    var coarseSNR = 0
    var couplingFastLeak = 0, couplingSlowLeak = 0
    static let boundaries = Array(0..<28) + [28,31,34,37,40,43,46,49,55,61,67,73,79,85,97,109,121,133,157,181,205,229,253]
    static let band: [Int] = (0..<253).map { bin in boundaries.lastIndex(where: { $0 <= bin })! }

    func pointers(exponents: [Int], start: Int, end: Int, rateCode: Int, fineSNR: Int, fastGain: Int, deltas: [Delta] = [], lfe: Bool = false) throws -> [Int] {
        guard exponents.count == 256, start >= 0, end <= 253, start < end, (0...2).contains(rateCode),
              (0...15).contains(fineSNR), (0...7).contains(fastGain), (0...63).contains(coarseSNR),
              [slowDecay,fastDecay,slowGain,knee].allSatisfy({ (0...3).contains($0) }), (0...7).contains(floor),
              exponents[start..<end].allSatisfy({ (0...24).contains($0) }) else { throw SpecError.invalid("bit allocation inputs") }
        var bap = Array(repeating: 0, count: 256)
        if coarseSNR == 0 && fineSNR == 0 { return bap }
        let sdecay = [0x0f,0x11,0x13,0x15][slowDecay], fdecay = [0x3f,0x53,0x67,0x7b][fastDecay]
        let sgain = [0x540,0x4d8,0x478,0x410][slowGain], fgain = (fastGain + 1) * 0x80
        let dbknee = [0,0x700,0x900,0xb00][knee], floorValue = [0x2f0,0x2b0,0x270,0x230,0x1f0,0x170,0x0f0,-0x800][floor]
        let snr = (((coarseSNR - 15) << 4) + fineSNR) << 2
        let firstBand = Self.band[start], lastBand = Self.band[end - 1] + 1
        var psd = Array(repeating: 0, count: 256), bandPSD = Array(repeating: 0, count: 50)
        for bin in start..<end { psd[bin] = 3072 - (exponents[bin] << 7) }
        for band in firstBand..<lastBand {
            let first = max(start, Self.boundaries[band]), last = min(end, Self.boundaries[band + 1])
            var value = psd[first]
            for bin in (first + 1)..<last { value = max(value, psd[bin]) + EAC3Tables.logAdd[min(abs(value - psd[bin]) >> 1, 255)] }
            bandPSD[band] = value
        }
        var excite = Array(repeating: 0, count: 50)
        var low = 0, fast = (couplingFastLeak << 8) + 768, slow = (couplingSlowLeak << 8) + 768, begin = firstBand
        func lowcomp(_ value: Int, _ a: Int, _ b: Int, _ bin: Int) -> Int {
            if bin < 20 { if a + 256 == b { return bin < 7 ? 384 : 320 }; if a > b { return max(0, value - 64) }; return value }
            return max(0, value - 128)
        }
        if firstBand == 0 {
            guard lastBand >= 7 else { throw SpecError.invalid("too few allocation bands") }
            low = lowcomp(low, bandPSD[0], bandPSD[1], 0); excite[0] = bandPSD[0] - fgain - low
            low = lowcomp(low, bandPSD[1], bandPSD[2], 1); excite[1] = bandPSD[1] - fgain - low
            begin = 7
            for bin in 2..<7 {
                if !lfe || bin != 6 { low = lowcomp(low, bandPSD[bin], bandPSD[bin + 1], bin) }
                fast = bandPSD[bin] - fgain; slow = bandPSD[bin] - sgain; excite[bin] = fast - low
                if (!lfe || bin != 6) && bandPSD[bin] <= bandPSD[bin + 1] { begin = bin + 1; break }
            }
            for bin in begin..<min(lastBand, 22) {
                if !lfe || bin != 6 { low = lowcomp(low, bandPSD[bin], bandPSD[bin + 1], bin) }
                fast = max(fast - fdecay, bandPSD[bin] - fgain); slow = max(slow - sdecay, bandPSD[bin] - sgain)
                excite[bin] = max(fast - low, slow)
            }
            begin = 22
        }
        if begin < lastBand {
            for bin in begin..<lastBand {
                fast = max(fast - fdecay, bandPSD[bin] - fgain); slow = max(slow - sdecay, bandPSD[bin] - sgain)
                excite[bin] = max(fast, slow)
            }
        }
        var mask = Array(repeating: 0, count: 50)
        for band in firstBand..<lastBand {
            if bandPSD[band] < dbknee { excite[band] += (dbknee - bandPSD[band]) >> 2 }
            mask[band] = max(excite[band], EAC3Tables.hearing[rateCode][band])
        }
        var band = 0
        for delta in deltas {
            guard delta.offset >= 0, delta.length >= 0, (0...7).contains(delta.code) else { throw SpecError.invalid("delta allocation segment") }
            band += delta.offset
            guard band + delta.length <= 50 else { throw SpecError.invalid("delta allocation overflow") }
            let amount = (delta.code >= 4 ? delta.code - 3 : delta.code - 4) << 7
            for index in band..<band + delta.length { mask[index] += amount }; band += delta.length
        }
        for band in firstBand..<lastBand {
            let threshold = (max(0, mask[band] - snr - floorValue) & 0x1fe0) + floorValue
            for bin in max(start, Self.boundaries[band])..<min(end, Self.boundaries[band + 1]) {
                bap[bin] = EAC3Tables.bap[min(63, max(0, (psd[bin] - threshold) >> 5))]
            }
        }
        return bap
    }
}

struct EAC3Mantissas {
    // Each code's cached members are shared across all channels of this block.
    private var grouped: [Int: [Int]] = [:]
    var random: UInt32 = 0x13579bdf

    mutating func noise() -> Double {
        random = random &* 1664525 &+ 1013904223
        return (Double(random >> 8) / 8_388_608 - 1) * 0.7071067811865476
    }

    private static let scales = (0...24).map { pow(2.0, -Double($0)) }

    mutating func value(_ r: inout BitReader, bap: Int, exponent: Int, dither: Bool) throws -> Double {
        guard (0...15).contains(bap), (0...24).contains(exponent) else { throw SpecError.invalid("mantissa input") }
        let scale = Self.scales[exponent], value: Double
        if bap == 0 { return dither ? noise() * scale : 0 }
        if bap <= 5 {
            let levels = [0,3,5,7,11,15][bap], code: Int
            if [1,2,4].contains(bap) {
                if grouped[bap]?.isEmpty ?? true {
                    let raw = try r.read(bap == 1 ? 5 : 7), count = bap == 4 ? 2 : 3
                    guard raw < (count == 3 ? levels * levels * levels : levels * levels) else { throw SpecError.invalid("grouped mantissa code") }
                    grouped[bap] = count == 3 ? [raw / (levels * levels), (raw / levels) % levels, raw % levels] : [raw / levels, raw % levels]
                }
                code = grouped[bap]!.removeFirst()
            } else {
                code = try r.read(bap == 3 ? 3 : 4)
                guard code < levels else { throw SpecError.invalid("symmetric mantissa code") }
            }
            value = Double(2 * code - (levels - 1)) / Double(levels)
        } else {
            let bits = [0,0,0,0,0,0,5,6,7,8,9,10,11,12,14,16][bap], raw = try r.read(bits)
            let signed = raw & (1 << (bits - 1)) == 0 ? raw : raw - (1 << bits)
            value = Double(signed) / Double(1 << (bits - 1))
        }
        return value * scale
    }
}

enum EAC3CRC {
    private static let table: [UInt16] = (0..<256).map { byte in
        var value = UInt16(byte) << 8
        for _ in 0..<8 { value = value & 0x8000 == 0 ? value << 1 : (value << 1) ^ 0x8005 }
        return value
    }
    /// Polynomial x^16+x^15+x^2+1; exclude the syncword, include trailing CRC.
    static func residual(_ frame: Data) -> UInt16 {
        frame.withUnsafeBytes { bytes in
            guard bytes.count >= 2 else { return 0 }
            var value: UInt16 = 0
            for index in 2..<bytes.count {
                value = (value << 8) ^ table[Int(value >> 8) ^ Int(bytes[index])]
            }
            return value
        }
    }
}
