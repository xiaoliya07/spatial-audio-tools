import Foundation

@main struct PlaybackContinuitySmoke {
    @MainActor static func require(_ value: Bool, _ message: String) throws {
        if !value { throw NSError(domain: "PlaybackContinuity", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
    }
    static func report(_ text: String) { FileHandle.standardOutput.write(Data((text + "\n").utf8)) }
    @MainActor static func ready(_ player: PlaybackModel, timeout: Double = 45) async throws -> Double {
        let started = Date()
        while player.isDecoding && player.playing && Date().timeIntervalSince(started) < timeout {
            try await Task.sleep(for: .milliseconds(20))
        }
        try require(player.playing && !player.isDecoding, "Readiness failed: \(player.status)")
        return Date().timeIntervalSince(started)
    }
    @MainActor static func main() async throws {
        let input = URL(fileURLWithPath: CommandLine.arguments[1])
        let resources = URL(fileURLWithPath: CommandLine.arguments[2])
        let player = PlaybackModel(resources: resources)
        defer { player.clearPlaylist() }
        try require(player.objectRenderer == .dolby && player.dolbyResearchCompatibility, "Requested defaults")
        player.volume = 0; player.files = [input]
        player.select(input)
        let startup = try await ready(player)
        report(String(format: "PASS Dolby startup %.2fs", startup))
        // Consume real Core Audio samples through the old 15-second boundary.
        let deadline = Date().addingTimeInterval(24)
        var previous = player.elapsed, lastAdvanced = Date()
        while player.elapsed < 19 && Date() < deadline {
            try await Task.sleep(for: .milliseconds(50))
            try require(player.playing, "Playback stopped: \(player.status)")
            if player.elapsed > previous { previous = player.elapsed; lastAdvanced = Date() }
            try require(Date().timeIntervalSince(lastAdvanced) < 0.8, "PCM starvation near \(player.elapsed)s")
        }
        try require(player.elapsed >= 19 && player.objectPositions.count == 15, "Continuous PCM and metadata past 15 seconds")
        report("PASS uninterrupted shared Core Audio clock through 15–19 seconds")
        player.stop(); player.files = [input]
        for renderer in [ADMVisualizationEngine.dolby, .cavern, .openJOC] {
            player.stop(); player.cancelObjectSessions(); player.cancelDecodedSessions()
            player.objectRenderer = renderer
            player.select(input, initiallyPaused: true)
            // Seek before the initial PCM/metadata preparation has completed.
            player.seek(to: 40)
            let wait = try await ready(player)
            try require(player.paused && abs(player.elapsed - 40) < 0.01 && !player.objectPositions.isEmpty,
                        "Early forward seek failed for \(renderer): elapsed=\(player.elapsed), duration=\(player.duration), paused=\(player.paused), objects=\(player.objectPositions.count), status=\(player.status)")
            report(String(format: "PASS %@ early 40s seek %.2fs", renderer.rawValue, wait))
            player.seek(to: 25); _ = try await ready(player)
            try require(abs(player.elapsed - 25) < 0.01, "Reverse seek from cache")
        }
        // Reported engine switching while preparation is still in progress.
        player.stop(); player.cancelObjectSessions()
        player.objectRenderer = .openJOC; player.select(input, initiallyPaused: true)
        player.seek(to: 40)
        player.objectRenderer = .cavern; player.objectRenderer = .openJOC
        let wait = try await ready(player)
        try require(player.paused && abs(player.elapsed - 40) < 0.01 && !player.objectPositions.isEmpty, "Engine-switch recovery")
        report(String(format: "PASS OpenJOC → Cavern → OpenJOC during 40s seek %.2fs", wait))
    }
}
