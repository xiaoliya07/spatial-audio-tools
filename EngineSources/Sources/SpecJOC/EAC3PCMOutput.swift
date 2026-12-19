import Foundation

enum EAC3PCMOutput {
    /// Conventional decoded channels, not JOC objects. IEEE float32 WAVE
    /// preserves normalized PCM; channel ordering is recorded in the side report.
    static func write(_ input: SpecEAC3Input, destination: URL) throws -> [String: Any] {
        guard input.sampleCount <= Int64(UInt32.max) else { throw SpecError.unsupported("float PCM WAVE sample count exceeds fact field") }
        guard !FileManager.default.fileExists(atPath: destination.path) else { throw SpecError.invalid("PCM output already exists") }
        let temporary = destination.deletingLastPathComponent().appendingPathComponent(".specjoc-\(UUID().uuidString).partial")
        guard FileManager.default.createFile(atPath: temporary.path, contents: nil) else { throw SpecError.invalid("cannot create PCM output") }
        let file = try FileHandle(forWritingTo: temporary)
        defer { try? file.close(); try? FileManager.default.removeItem(at: temporary) }
        var decoder = EAC3PCMDecoder(), labels: [String] = [], samples: Int64 = 0, peaks: [Double] = []
        var expectedBytes: UInt64 = 0, rf64 = false
        func u16(_ value: Int, _ data: inout Data) { data.append(UInt8(truncatingIfNeeded: value)); data.append(UInt8(truncatingIfNeeded: value >> 8)) }
        func u32(_ value: UInt64, _ data: inout Data) { for shift in stride(from: 0, to: 32, by: 8) { data.append(UInt8(truncatingIfNeeded: value >> shift)) } }
        func u64(_ value: UInt64, _ data: inout Data) { for shift in stride(from: 0, to: 64, by: 8) { data.append(UInt8(truncatingIfNeeded: value >> shift)) } }
        let disc = try input.coreBytes > 0 ? DiscPCM(input) : nil
        for index in input.frames.indices {
            let pcm = try DiscPCM.read(input.frame(index), decoder: &decoder, disc: disc)
            if index == 0 {
                labels = pcm.labels; peaks = labels.map { _ in 0 }
                expectedBytes = UInt64(input.sampleCount) * UInt64(labels.count * 4)
                let size = expectedBytes + 86 // 94-byte header minus RIFF's eight bytes
                rf64 = size > UInt64(UInt32.max)
                var header = Data((rf64 ? "RF64" : "RIFF").utf8)
                u32(rf64 ? UInt64(UInt32.max) : size, &header); header.append(Data("WAVE".utf8))
                header.append(Data((rf64 ? "ds64" : "JUNK").utf8)); u32(28, &header)
                if rf64 { u64(size, &header); u64(expectedBytes, &header); u64(UInt64(input.sampleCount), &header); u32(0, &header) }
                else { header.append(Data(repeating: 0, count: 28)) }
                header.append(Data("fmt ".utf8)); u32(18, &header)
                u16(3, &header); u16(labels.count, &header); u32(UInt64(pcm.sampleRate), &header)
                u32(UInt64(pcm.sampleRate * labels.count * 4), &header); u16(labels.count * 4, &header); u16(32, &header)
                // No speaker mask which might silently reorder AC-3's L,C,R order.
                u16(0, &header)
                header.append(Data("fact".utf8)); u32(4, &header); u32(UInt64(input.sampleCount), &header)
                header.append(Data("data".utf8)); u32(rf64 ? UInt64(UInt32.max) : expectedBytes, &header)
                precondition(header.count == 94)
                try file.write(contentsOf: header)
            }
            guard pcm.labels == labels else { throw SpecError.unsupported("PCM channel order changed") }
            var data = Data(); data.reserveCapacity(pcm.channels[0].count * labels.count * 4)
            for sample in pcm.channels[0].indices {
                for channel in labels.indices {
                    let value = pcm.channels[channel][sample]
                    guard value.isFinite else { throw SpecError.invalid("nonfinite PCM output") }
                    peaks[channel] = max(peaks[channel], abs(value))
                    u32(UInt64(Float(value).bitPattern), &data)
                }
            }
            try file.write(contentsOf: data); samples += Int64(pcm.channels[0].count)
        }
        guard samples == input.sampleCount else { throw SpecError.invalid("incomplete PCM output") }
        try file.synchronize(); try file.close()
        try FileManager.default.moveItem(at: temporary, to: destination)
        return ["implementation": disc == nil ? "Independent Swift public-spec implementation" : "FFmpeg AC-3/E-AC-3 PCM", "sample_rate": input.sampleRate,
                "pcm_samples": samples, "channel_order": labels, "peak_amplitudes": peaks,
                "format": rf64 ? "RF64 IEEE float32" : "WAVE IEEE float32", "frame_crc_verified": true,
                "audio_kind": "conventional E-AC-3 channels, not JOC objects", "dialnorm_applied": false, "drc_applied": false]
    }
}
