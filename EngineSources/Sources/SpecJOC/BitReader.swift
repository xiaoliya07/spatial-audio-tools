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
        let count = length ?? (data.count * 8 - start)
        guard start >= 0, count >= 0, start <= data.count * 8,
              count <= data.count * 8 - start else { throw SpecError.invalid("bit range") }
        self.data = data; position = start; end = start + count
    }

    mutating func read(_ bits: Int) throws -> Int {
        guard (0...32).contains(bits) else { throw SpecError.invalid("read width") }
        guard bits <= remaining else { throw SpecError.truncated(position) }
        var result = 0
        for _ in 0..<bits {
            result = (result << 1) | Int((data[data.startIndex + position / 8] >> (7 - position % 8)) & 1)
            position += 1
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
        var result = Data(); result.reserveCapacity(count)
        for _ in 0..<count { result.append(UInt8(try read(8))) }
        return result
    }
}
