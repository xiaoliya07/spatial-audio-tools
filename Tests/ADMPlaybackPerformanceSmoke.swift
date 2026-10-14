import Foundation

@main struct ADMPlaybackPerformanceSmoke {
    @MainActor static func require(_ condition: Bool, _ message: String) throws {
        if !condition { throw NSError(domain: "ADMPlaybackPerformance", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
    }
    @MainActor static func ready(_ player: PlaybackModel) async throws {
        let deadline = Date().addingTimeInterval(15)
        while player.isDecoding && player.playing && Date() < deadline { try await Task.sleep(for: .milliseconds(10)) }
        try require(player.playing && !player.isDecoding, "ADM readiness: \(player.status)")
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
        try await ready(player)
        try require(player.isADMBWF, "Must exercise direct ADM BWF playback")
        report("READY direct ADM BWF in \(Date.timeIntervalSinceReferenceDate - start)s")
        try await measure(player, seconds: 36)
        for target in [60.0, 10.0] {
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
