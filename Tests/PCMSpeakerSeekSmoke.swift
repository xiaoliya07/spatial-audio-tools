import Foundation

@main struct PCMSpeakerSeekSmoke {
    static func require(_ value: Bool, _ message: String) throws {
        if !value { throw NSError(domain: "PCMSpeakerSeek", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
    }
    static func wait(_ session: PlaybackDecodeSession, until seconds: Double) throws {
        let start = Date()
        while session.snapshot.rate <= 0 || Double(session.snapshot.frames) / session.snapshot.rate < seconds {
            try require(session.snapshot.error == nil, session.snapshot.error ?? "")
            try require(Date().timeIntervalSince(start) < 30, "Speaker decoder readiness timeout")
            Thread.sleep(forTimeInterval: 0.01)
        }
    }
    static func read(_ session: PlaybackDecodeSession, at seconds: Double, channels: Int) throws -> Data {
        let reader = try FileHandle(forReadingFrom: session.pcmURL)
        defer { try? reader.close() }
        try reader.seek(toOffset: UInt64((Int64(seconds * session.snapshot.rate) - session.snapshot.origin) * Int64(channels * 4)))
        return try reader.read(upToCount: 24000 * channels * 4)!
    }
    static func main() throws {
        let file = URL(fileURLWithPath: CommandLine.arguments[1]), resources = URL(fileURLWithPath: CommandLine.arguments[2])
        let layout = RenderLayout.supported.first { $0.name == "9.1.6" }!
        let full = PlaybackDecodeSession(file: file, decoder: .dolbyReferencePlayer, layout: layout, duration: 0, resources: resources)
        full.requestPlayback(until: 41)
        defer { full.cancel() }
        try wait(full, until: 40.5)
        let seek = PlaybackDecodeSession(file: file, decoder: .dolbyReferencePlayer, layout: layout, duration: 0, resources: resources, startSeconds: 40)
        seek.requestPlayback(until: 41)
        defer { seek.cancel() }
        try wait(seek, until: 40.5)
        let expected = try read(full, at: 40, channels: layout.channels), actual = try read(seek, at: 40, channels: layout.channels)
        try require(expected.count == actual.count && !actual.isEmpty, "Speaker PCM extent")
        var error = 0.0, energy = 0.0, maximum = 0.0
        actual.withUnsafeBytes { values in
            expected.withUnsafeBytes { reference in
                for offset in stride(from: 0, to: actual.count, by: 4) {
                    let a = Double(values.loadUnaligned(fromByteOffset: offset, as: Int32.self)) / 2147483648
                    let b = Double(reference.loadUnaligned(fromByteOffset: offset, as: Int32.self)) / 2147483648
                    let delta = a - b
                    maximum = max(maximum, abs(delta)); error += delta * delta; energy += b * b
                }
            }
        }
        let residual = 10 * log10(max(error, 1e-30) / max(energy, 1e-30))
        print("Speaker PCM full/seek residual \(residual)dB, maximum difference \(maximum)")
        try require(residual < -65 && maximum < 0.001, "Speaker seek changed actual PCM")
        print("PASS DRP indexed compressed seek versus full sequential speaker PCM")
    }
}
