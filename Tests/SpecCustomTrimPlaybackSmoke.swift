import AppKit
import Foundation

/// Real Cruel Summer regression with no Cavern/OpenJOC decoder executable.
@main struct SpecCustomTrimPlaybackSmoke {
    static func main() {
        NSApplication.shared.setActivationPolicy(.prohibited)
        Task { @MainActor in
            do { try await run(); exit(0) }
            catch { fputs("FAIL \(error.localizedDescription)\n", stderr); exit(1) }
        }
        NSApplication.shared.run()
    }

    static func require(_ value: Bool, _ message: String) throws {
        if !value { throw NSError(domain: "SpecCustomTrimPlayback", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
    }

    @MainActor static func wait(_ message: String, timeout: Double = 30, until: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !until() {
            try require(Date() < deadline, message)
            try await Task.sleep(for: .milliseconds(25))
        }
    }

    @MainActor static func ready(_ player: PlaybackModel) async throws {
        try await wait("Playback preparation timeout: \(player.status)") { !player.isClassifyingInput && (!player.isDecoding || !player.playing) }
        try require(player.playing && !player.isDecoding && player.objectPositions.count == 15, player.status)
    }

    @MainActor static func run() async throws {
        let input = URL(fileURLWithPath: CommandLine.arguments[1])
        let resources = Bundle.main.resourceURL!
        try require(!FileManager.default.fileExists(atPath: resources.appendingPathComponent("CavernRenderer/CavernRenderer").path) &&
                    !FileManager.default.fileExists(atPath: resources.appendingPathComponent("OpenJOC/openjoc").path), "Fallback decoders must be absent")
        let player = PlaybackModel(resources: resources)
        defer { player.clearPlaylist() }
        player.volume = 0
        player.objectRenderer = .dolby
        player.dolbyResearchCompatibility = false
        player.audioOutput = .admBWF
        player.files = [input]
        player.select(input, initiallyPaused: true)
        try await wait("Strict admission did not reject missing codecdatae") { player.objectMonitor.requiresDolbyCompatibility }
        try require(!player.playing && player.status.contains("codecdatae"), "Strict configuration admission changed")
        player.dolbyResearchCompatibility = true
        try await ready(player)
        try require(player.paused && player.elapsed == 0 && player.audioOutput == .admBWF, "Compatibility retry lost pause or output state")
        try require(player.objectStatus.contains("trim"), "Custom renderer trim must remain disclosed")
        player.pause()
        try await wait("Core Audio did not advance: \(player.status)") { player.elapsed > 0.2 || !player.playing }
        try require(player.playing && player.elapsed > 0.2 && player.outputLevels.allSatisfy { $0 == 0 }, "Real muted device playback failed")
        player.pause()
        let pausedTime = player.elapsed
        try await Task.sleep(for: .milliseconds(150))
        try require(player.paused && player.elapsed == pausedTime, "Pause did not freeze the sample clock")
        for time in [90.0, 170.0, 10.0] {
            player.seek(to: time)
            try await ready(player)
            try require(player.paused && abs(player.elapsed - time) < 0.001 && player.objectRenderer == .dolby,
                        "Seek lost position, pause or independent engine")
        }
        player.clearPlaylist()
        print("PASS Cruel Summer real Core Audio playback, strict/compatibility retry, pause and 90/170/10s seeks; no fallback decoders")

        let session = ADMVisualizationSession(file: input, renderer: .dolby, resources: resources, researchCompatibility: true)
        defer { session.cancel() }
        let started = Date()
        try await wait("Full independent reconstruction timeout", timeout: 180) {
            session.snapshot(at: 0).finished
        }
        let final = session.snapshot(at: 0), audio = session.audio.snapshot
        try require(final.error == nil, final.error ?? "")
        try require(audio.rate == 48_000 && audio.channels == 16 && audio.hasLFE && audio.origin == 0 && audio.frames == 8_589_312,
                    "Full PCM sample count, channels or LFE changed")
        try require(final.trimNotice?.contains("trim") == true, "Full playback erased renderer trim notice")
        let reader = try FileHandle(forReadingFrom: session.audio.url)
        defer { try? reader.close() }
        let bytes = try FileManager.default.attributesOfItem(atPath: session.audio.url.path)[.size] as! NSNumber
        try require(bytes.int64Value == audio.frames * 16 * 4, "Incomplete PCM sidecar")
        for time in [10.0, 90.0, 170.0] {
            let reference = session.snapshot(at: time)
            try require(reference.positions.count == 15 && reference.lfe != nil, "Missing sequential metadata at \(time)")
            let seek = ADMVisualizationSession(file: input, renderer: .dolby, resources: resources,
                                               researchCompatibility: true, startSeconds: time)
            defer { seek.cancel() }
            seek.requestPlayback(until: time + 1)
            try await wait("Seek PCM readiness at \(time)") {
                seek.audio.snapshot.frames >= Int64((time + 0.5) * 48_000) || seek.snapshot(at: time).error != nil
            }
            let actualState = seek.snapshot(at: time), seekAudio = seek.audio.snapshot
            try require(actualState.error == nil, actualState.error ?? "")
            try require(actualState.positions.count == reference.positions.count, "Seek object count changed")
            for (actual, expected) in zip(actualState.positions, reference.positions) {
                try require(actual.id == expected.id && abs(actual.x - expected.x) < 1e-9 &&
                            abs(actual.y - expected.y) < 1e-9 && abs(actual.z - expected.z) < 1e-9, "Seek coordinates diverged")
            }
            let target = Int64(time * audio.rate), length = 24_000 * 16 * 4
            try reader.seek(toOffset: UInt64(target * 16 * 4))
            let expected = try reader.read(upToCount: length) ?? Data()
            let seekReader = try FileHandle(forReadingFrom: seek.audio.url)
            defer { try? seekReader.close() }
            try seekReader.seek(toOffset: UInt64((target - seekAudio.origin) * 16 * 4))
            let actual = try seekReader.read(upToCount: length) ?? Data()
            try require(actual.count == length && expected.count == length, "Seek PCM extent changed")
            var differenceEnergy = 0.0, signalEnergy = 0.0, maximum = 0.0, lfeError = 0.0
            actual.withUnsafeBytes { values in
                expected.withUnsafeBytes { reference in
                    for index in 0..<(length / 4) {
                        let a = Double(values.loadUnaligned(fromByteOffset: index * 4, as: Float.self))
                        let b = Double(reference.loadUnaligned(fromByteOffset: index * 4, as: Float.self))
                        let difference = a - b
                        differenceEnergy += difference * difference; signalEnergy += b * b
                        maximum = max(maximum, abs(difference))
                        if index % 16 == 15 { lfeError = max(lfeError, abs(difference)) }
                    }
                }
            }
            let residual = 10 * log10(max(differenceEnergy, 1e-30) / max(signalEnergy, 1e-30))
            try require(signalEnergy > 0 && residual < -25 && maximum < 0.01 && lfeError <= 1.0 / 8_388_608,
                        "Seek altered signal beyond independent quantizer dither at \(time): \(residual) dB")
            print(String(format: "PASS %.0fs seek: exact positions, PCM residual %.2f dB, LFE preserved", time, residual))
            seek.cancel()
        }
        print(String(format: "PASS full independent Cruel Summer: 5592 frames, 8589312 samples, 15 objects + LFE, %.2fs reconstruction", Date().timeIntervalSince(started)))
    }
}
