import Foundation

@main struct SpecSeekAccuracySmoke {
    static func require(_ value: Bool, _ message: String) throws {
        if !value { throw NSError(domain: "SpecSeekAccuracy", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
    }
    static func report(_ text: String) { FileHandle.standardOutput.write(Data((text + "\n").utf8)) }
    static func main() throws {
        let input = URL(fileURLWithPath: CommandLine.arguments[1])
        let resources = URL(fileURLWithPath: CommandLine.arguments[2])
        guard let reference = try ADMBWFInput(url: URL(fileURLWithPath: CommandLine.arguments[3])) else { fatalError("Reference ADM required") }
        let times = [10.0, 40.0, 80.0, 160.0]
        var timeline: ADMObjectTimeline?
        var cursor: Int64 = 0, expectedSegments = times.map { _ in Data() }
        // Use CHNA-remapped reference records, exactly as actual ADM playback;
        // raw BWF track order has LFE first, monitor transport has LFE last.
        try reference.load(cancelled: { false }, commit: { timeline = $0; precondition($1.isEmpty) }, append: { record in
            let frames = record.withUnsafeBytes { Int($0.loadUnaligned(fromByteOffset: 8, as: UInt32.self)) }
            for (index, time) in times.enumerated() {
                let begin = max(cursor, Int64(time * 48000)), end = min(cursor + Int64(frames), Int64(time * 48000) + 24000)
                if end > begin {
                    let low = 16 + Int(begin - cursor) * 16 * 4, high = 16 + Int(end - cursor) * 16 * 4
                    expectedSegments[index].append(record[low..<high])
                }
            }
            cursor += Int64(frames)
        })
        for (segment, time) in times.enumerated() {
            let session = ADMVisualizationSession(file: input, renderer: .dolby, resources: resources,
                                                 researchCompatibility: true, startSeconds: time)
            session.requestPlayback(until: time + 1)
            defer { session.cancel() }
            let started = Date()
            while session.audio.snapshot.frames < Int64((time + 0.5) * 48000), Date().timeIntervalSince(started) < 30 {
                try require(session.snapshot(at: time).error == nil, session.snapshot(at: time).error ?? "")
                Thread.sleep(forTimeInterval: 0.01)
            }
            let snapshot = session.audio.snapshot
            let points = session.snapshot(at: time).positions
            try require(snapshot.frames >= Int64((time + 0.5) * 48000) && points.count == 15, "Seek readiness")
            for (index, track) in timeline!.tracks.enumerated() {
                let expected = track.position(at: time)!, actual = points[index]
                try require(actual.id == expected.id && actual.name == expected.name &&
                            abs(actual.x - expected.x) < 1e-9 && abs(actual.y - expected.y) < 1e-9 && abs(actual.z - expected.z) < 1e-9,
                            "Seek position at \(time), object \(index + 1)")
            }
            let frames = 24000, channels = snapshot.channels, sample = Int64(time * snapshot.rate)
            let actualReader = try FileHandle(forReadingFrom: session.audio.url)
            defer { try? actualReader.close() }
            try actualReader.seek(toOffset: UInt64((sample - snapshot.origin) * Int64(channels * 4)))
            let actual = try actualReader.read(upToCount: frames * channels * 4)!
            let expected = expectedSegments[segment]
            try require(actual.count == frames * channels * 4 && expected.count == actual.count, "PCM comparison extent")
            var error = 0.0, energy = 0.0, maximum = 0.0, lfeError = 0.0
            actual.withUnsafeBytes { values in
                expected.withUnsafeBytes { bytes in
                    for index in 0..<(frames * channels) {
                        let ref = Double(bytes.loadUnaligned(fromByteOffset: index * 4, as: Float.self))
                        let value = Double(values.loadUnaligned(fromByteOffset: index * 4, as: Float.self))
                        let difference = value - ref
                        error += difference * difference; energy += ref * ref
                        maximum = max(maximum, abs(difference))
                        if index % channels == channels - 1 { lfeError = max(lfeError, abs(difference)) }
                    }
                }
            }
            let residual = 10 * log10(max(error, 1e-30) / max(energy, 1e-30))
            report(String(format: "SEEK %.0fs ready %.2fs, residual %.2fdB, max difference %.9f", time,
                          Date().timeIntervalSince(started), residual, maximum))
            // Independent seeds produce distinct valid quantizer dither. The
            // deterministic DSP regression isolates that difference and requires
            // zero coded-signal error; LFE bypass has no dither and must match.
            try require(residual < -25 && maximum < 0.01 && lfeError <= 1.0 / 8388608,
                        "Seek reconstruction exceeds measured quantizer dither or changes LFE")
            session.cancel()
        }
        report("PASS indexed seek metadata and actual PCM versus full sequential reference")
    }
}
