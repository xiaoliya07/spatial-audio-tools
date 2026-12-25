import Foundation

enum SpecError: Error, CustomStringConvertible {
    case invalid(String)
    case unsupported(String)
    case truncated(Int)

    var description: String {
        switch self {
        case .invalid(let text): "Invalid bitstream: \(text)"
        case .unsupported(let text): "Unsupported: \(text)"
        case .truncated(let bit): "Truncated bitstream at bit \(bit)"
        }
    }
}

/// MSB-first bounded reads; every child reader has its own payload boundary.
struct BitReader {
    let data: Data
    let end: Int
    private(set) var position: Int
    var remaining: Int { end - position }

    init(_ data: Data, start: Int = 0, length: Int? = nil) throws {
        let total = data.count * 8
        // Validate the origin before subtracting it.  This keeps malformed
        // API input such as Int.min from overflowing while constructing the
        // error path itself.
        guard start >= 0, start <= total else { throw SpecError.invalid("bit range") }
        let available = total - start
        let count = length ?? available
        guard count >= 0, count <= available else { throw SpecError.invalid("bit range") }
        self.data = data; position = start; end = start + count
    }

    mutating func read(_ bits: Int) throws -> Int {
        guard (0...32).contains(bits) else { throw SpecError.invalid("read width") }
        guard bits <= remaining else { throw SpecError.truncated(position) }
        var result = 0
        var left = bits
        while left > 0 {
            let offset = position & 7, count = min(left, 8 - offset)
            let byte = Int(data[data.startIndex + position / 8])
            result = (result << count) | ((byte >> (8 - offset - count)) & ((1 << count) - 1))
            position += count; left -= count
        }
        return result
    }

    mutating func flag() throws -> Bool { try read(1) != 0 }
    mutating func skip(_ bits: Int) throws {
        guard bits >= 0, bits <= remaining else { throw SpecError.truncated(position) }
        position += bits
    }

    /// ETSI TS 102 366 V1.4.1 H.2.1.2.1, including the continuation bias.
    mutating func variable(_ width: Int) throws -> Int {
        guard (1...16).contains(width) else { throw SpecError.invalid("variable width") }
        var value = 0
        for _ in 0..<8 {
            let part = try read(width)
            guard value <= Int.max - part else { throw SpecError.invalid("variable overflow") }
            value += part
            if try !flag() { return value }
            guard value <= (Int.max >> width) - 1 else { throw SpecError.invalid("variable overflow") }
            value = (value + 1) << width
        }
        throw SpecError.invalid("variable field exceeds bounded integer")
    }

    mutating func bytes(_ count: Int) throws -> Data {
        guard count >= 0, count <= remaining / 8 else { throw SpecError.truncated(position) }
        let start = position
        position += count * 8
        if start & 7 == 0 {
            return Data(data[(data.startIndex + start / 8)..<(data.startIndex + start / 8 + count)])
        }
        var result = Data(count: count)
        let shift = start & 7
        result.withUnsafeMutableBytes { output in
            data.withUnsafeBytes { source in
                for index in 0..<count {
                    let byte = start / 8 + index
                    output[index] = UInt8(truncatingIfNeeded: (Int(source[byte]) << shift) | (Int(source[byte + 1]) >> (8 - shift)))
                }
            }
        }
        return result
    }
}
