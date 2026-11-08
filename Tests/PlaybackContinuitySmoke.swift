import Foundation

@main struct PlaybackContinuitySmoke {
    @MainActor static func require(_ value: Bool, _ message: String) throws {
        if !value { throw NSError(domain: "PlaybackContinuity", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
    }
    static func report(_ text: String) { FileHandle.standardOutput.write(Data((text + "\n").utf8)) }
    @MainActor static func ready(_ player: PlaybackModel, timeout: Double = 45) async throws -> Double {
        let started = Date()
        while (!player.playing || player.isDecoding) && Date().timeIntervalSince(started) < timeout {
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
        report(String(format: "PASS Dolby startup %.2fs, %@, %@", startup, player.layout.name, player.inputFormat ?? "unknown format"))
        let requestedAt = player.startupTimings["requested"] ?? Date.timeIntervalSinceReferenceDate
        for key in ["processLaunch", "processLaunched", "header", "firstPCM", "firstADM", "engineReady", "firstOutput"] {
            if let value = player.startupTimings[key] {
                report(String(format: "TIMING %@ %.3fs", key, value - requestedAt))
            }
        }
        try require(player.layout.name == "9.1.6" && player.inputFormat == "E-AC-3 JOC",
                    "Continuity must exercise the full 9.1.6 JOC decoder")
        // Consume real Core Audio samples through the old 15-second boundary.
        let playbackStarted = Date(), initialElapsed = player.elapsed
        let deadline = Date().addingTimeInterval(24)
        var previous = player.elapsed, lastAdvanced = Date()
        while player.elapsed < 19 && Date() < deadline {
            try await Task.sleep(for: .milliseconds(50))
            try require(player.playing, "Playback stopped: \(player.status)")
            if player.elapsed > previous { previous = player.elapsed; lastAdvanced = Date() }
            try require(Date().timeIntervalSince(lastAdvanced) < 0.2, "PCM starvation near \(player.elapsed)s")
            let wall = Date().timeIntervalSince(playbackStarted)
            try require(wall - (player.elapsed - initialElapsed) < 0.25,
                        "PCM falling behind real time: wall=\(wall)s, audio=\(player.elapsed - initialElapsed)s")
        }
        try require(player.elapsed >= 19 && player.objectPositions.count == 15,
                    "Continuous PCM and metadata past 15 seconds: elapsed=\(player.elapsed), objects=\(player.objectPositions.count), status=\(player.status)")
        report(String(format: "PASS 9.1.6 Core Audio: %.2fs of audio in %.2fs through the 15–19 second boundary",
                      player.elapsed - initialElapsed, Date().timeIntervalSince(playbackStarted)))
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
            player.pause()
            let playStart = Date(), audioStart = player.elapsed
            var previousElapsed = audioStart, lastAdvanced = playStart
            while player.elapsed < audioStart + 2 && Date().timeIntervalSince(playStart) < 3 {
                try await Task.sleep(for: .milliseconds(25))
                try require(player.playing && !player.paused, "Playback stopped after \(renderer) seek: \(player.status)")
                if player.elapsed > previousElapsed { previousElapsed = player.elapsed; lastAdvanced = Date() }
                try require(Date().timeIntervalSince(lastAdvanced) < 0.25,
                            "PCM starvation after \(renderer) seek at \(player.elapsed)s")
            }
            try require(player.elapsed >= audioStart + 1.9,
                        "Seek PCM did not continue: \(renderer) advanced \(player.elapsed - audioStart)s")
            report(String(format: "PASS %@ seek playback continued %.2fs", renderer.rawValue, player.elapsed - audioStart))
            player.pause()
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
