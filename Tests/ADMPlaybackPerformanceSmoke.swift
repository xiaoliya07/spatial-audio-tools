import Foundation

@main struct ADMPlaybackPerformanceSmoke {
    @MainActor static func require(_ condition: Bool, _ message: String) throws {
        if !condition { throw NSError(domain: "ADMPlaybackPerformance", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
    }
    @MainActor static func ready(_ player: PlaybackModel, requireOutput: Bool = false) async throws {
        let deadline = Date().addingTimeInterval(15)
        while player.playing && Date() < deadline && (player.isDecoding || (requireOutput && player.startupTimings["firstOutput"] == nil)) {
            try await Task.sleep(for: .milliseconds(10))
        }
        try require(player.playing && !player.isDecoding, "ADM readiness: \(player.status)")
        if requireOutput { try require(player.startupTimings["firstOutput"] != nil, "ADM first audio output missing") }
    }
    static func report(_ message: String) { FileHandle.standardOutput.write(Data((message + "\n").utf8)) }
    @MainActor static func measure(_ player: PlaybackModel, seconds: Double) async throws {
        let wall = Date.timeIntervalSinceReferenceDate, origin = player.elapsed
        var worst = 0.0
        while Date.timeIntervalSinceReferenceDate - wall < seconds {
            try await Task.sleep(for: .milliseconds(50))
            try require(player.playing && !player.paused, "Stopped: \(player.status)")
            let gap = Date.timeIntervalSinceReferenceDate - wall - (player.elapsed - origin)
            worst = max(worst, gap)
        }
        try require(worst < 0.25, "PCM clock fell behind wall time by \(worst) seconds")
        report("PASS real ADM clock for \(seconds)s; worst lag \(worst * 1000) ms")
    }
    @MainActor static func main() async throws {
        let input = URL(fileURLWithPath: CommandLine.arguments[1])
        let player = PlaybackModel(resources: FileManager.default.temporaryDirectory)
        player.volume = 0; player.files = [input]
        defer { player.clearPlaylist() }
        let start = Date.timeIntervalSinceReferenceDate
        player.select(input)
        try await ready(player, requireOutput: true)
        try require(player.isADMBWF, "Must exercise direct ADM BWF playback")
        let firstOutput = player.startupTimings["firstOutput"]! - (player.startupTimings["requested"] ?? start)
        report(String(format: "READY direct ADM BWF first output %.3fs (selection to ready %.3fs)",
                      firstOutput, Date.timeIntervalSinceReferenceDate - start))
        for (stage, time) in player.startupTimings.sorted(by: { $0.value < $1.value }) {
            report(String(format: "  %@: %.3fs", stage, time - start))
        }
        try require(player.duration > 3, "ADM test source is too short: \(player.duration)s")
        let defaultPlaybackDuration = min(100, player.duration - 3)
        let requestedPlaybackDuration = ProcessInfo.processInfo.environment["ADM_PERFORMANCE_SECONDS"].flatMap(Double.init)
        try await measure(player, seconds: max(0.1, min(defaultPlaybackDuration, requestedPlaybackDuration ?? defaultPlaybackDuration)))
        for target in [min(60, player.duration * 0.7), min(10, player.duration * 0.25)] {
            let start = Date.timeIntervalSinceReferenceDate
            player.seek(to: target)
            try await ready(player)
            try require(abs(player.elapsed - target) < 0.25, "Seek sample origin")
            report("READY seek \(target)s in \(Date.timeIntervalSinceReferenceDate - start)s")
            try await measure(player, seconds: 3)
        }
        player.pause()
        let positions = player.objectPositions
        let frozen = player.elapsed
        try await Task.sleep(for: .seconds(1))
        try require(player.elapsed == frozen && player.objectPositions == positions, "ADM and PCM must freeze together on pause")
        player.pause()
        try await measure(player, seconds: 3)
    }
}
