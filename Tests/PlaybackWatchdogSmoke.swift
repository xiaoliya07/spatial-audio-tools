import Foundation

@main struct PlaybackWatchdogSmoke {
    @MainActor static func require(_ value: Bool, _ message: String) throws {
        if !value { throw NSError(domain: "PlaybackWatchdog", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
    }
    static func report(_ message: String) { FileHandle.standardOutput.write(Data((message + "\n").utf8)) }
    @MainActor static func ready(_ player: PlaybackModel) async throws {
        let deadline = Date().addingTimeInterval(30)
        while player.isDecoding && player.playing && Date() < deadline { try await Task.sleep(for: .milliseconds(25)) }
        try require(player.playing && !player.isDecoding, "Readiness: \(player.status)")
    }
    @MainActor static func main() async throws {
        let input = URL(fileURLWithPath: CommandLine.arguments[1])
        let player = PlaybackModel(resources: CommandLine.arguments.count > 2
            ? URL(fileURLWithPath: CommandLine.arguments[2]) : FileManager.default.temporaryDirectory)
        let target = CommandLine.arguments.count > 3 ? Double(CommandLine.arguments[3])! : 36
        player.volume = 0; player.files = [input]; player.select(input)
        defer { player.clearPlaylist() }
        try await ready(player)
        report("READY actual Core Audio playback")
        let deadline = Date().addingTimeInterval(target + 15)
        while player.elapsed < target && Date() < deadline {
            try await Task.sleep(for: .milliseconds(50))
            try require(player.playing && !player.paused,
                        "Unexpected stop at \(player.elapsed)s: \(player.status)")
        }
        try require(player.elapsed >= target, "Playback stalled")
        report("PASS real PCM playback to \(target)s without restarting")
        // Fully decoded paused buffers must not be counted as a decoder stall.
        player.pause()
        let frozen = player.elapsed
        try await Task.sleep(for: .seconds(32))
        try require(player.playing && player.paused && player.elapsed == frozen, "Paused buffer is not a decoder failure")
        player.pause()
        let resumed = Date().addingTimeInterval(5)
        while player.elapsed < frozen + 2 && Date() < resumed {
            try await Task.sleep(for: .milliseconds(25))
            try require(player.playing, "Resume stopped: \(player.status)")
        }
        try require(player.elapsed >= frozen + 2, "Resume must consume cached audio automatically")
        report("PASS 32-second pause followed by automatic cached continuation")
    }
}
