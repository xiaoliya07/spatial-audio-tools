import Foundation

/// Identical gain ramps, range validation and quantization for export and live PCM.
enum SpecPCM24 {
    static func encode(_ channels: [[Double]], timelines: [OAMDTimeline], sample origin: Int64) throws -> Data {
        guard let count = channels.first?.count, count > 0, channels.count == timelines.count,
              channels.allSatisfy({ $0.count == count }) else { throw SpecError.invalid("PCM block shape") }
        var bytes = Data(); bytes.reserveCapacity(count * channels.count * 3)
        for sample in 0..<count {
            for channel in channels.indices {
                let value = channels[channel][sample] * timelines[channel].properties(at: origin + Int64(sample)).gain
                guard channels[channel][sample].isFinite, value.isFinite, value >= -1, value <= 1 else { throw SpecError.invalid("nonfinite or overflowing BWF PCM; refusing silent clipping") }
                let integer = Int32(max(-8_388_608, min(8_388_607, (value * 8_388_608).rounded())))
                let raw = UInt32(bitPattern: integer)
                bytes.append(UInt8(truncatingIfNeeded: raw)); bytes.append(UInt8(truncatingIfNeeded: raw >> 8)); bytes.append(UInt8(truncatingIfNeeded: raw >> 16))
            }
        }
        return bytes
    }
}
