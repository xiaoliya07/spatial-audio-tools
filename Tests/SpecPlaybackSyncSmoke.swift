import Foundation

@main struct SpecPlaybackSyncSmoke {
    @MainActor static func require(_ value: Bool, _ message: String) throws {
        if !value { throw NSError(domain: "SpecPlaybackSync", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
    }

    @MainActor static func ready(_ player: PlaybackModel) async throws {
        let deadline = Date().addingTimeInterval(30)
        while player.isDecoding, player.playing, Date() < deadline { try await Task.sleep(for: .milliseconds(25)) }
        try require(player.playing && !player.isDecoding, "Readiness failed: \(player.status)")
    }

    @MainActor static func main() async throws {
        let input = URL(fileURLWithPath: CommandLine.arguments[1])
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("SpecPlaybackSync-\(UUID())")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }
        // A stopped compatibility rejection must restart only after the user
        // enables its explicit switch. Empty resources prevent actual decoders
        // from launching in this state-transition regression check.
        let retry = PlaybackModel(resources: work)
        retry.objectRenderer = .dolby; retry.file = work.appendingPathComponent("requires-compatibility.ec3")
        retry.dolbyResearchCompatibility = true
        try require(!retry.playing && !retry.isDecoding, "Enabling compatibility without a rejection cannot start audio")
        retry.dolbyResearchCompatibility = false
        retry.objectMonitor.requiresDolbyCompatibility = true
        retry.dolbyResearchCompatibility = true
        try require(retry.playing && retry.isDecoding && !retry.objectMonitor.requiresDolbyCompatibility,
                    "Explicit compatibility enable after rejection must retry the selected source")
        retry.clearPlaylist()
        try require(!retry.playing && !retry.objectMonitor.requiresDolbyCompatibility, "Clear removes compatibility retry state")
        print("PASS explicit compatibility retry, no unsolicited playback, clear stale error state")
        // No decoder executables are provided. Actual PCM is read directly
        // from the independently reconstructed ADM, then consumed by Core Audio.
        let player = PlaybackModel(resources: work)
        player.volume = 0; player.objectRenderer = .dolby
        player.files = [input]; player.select(input, initiallyPaused: true)
        defer { player.clearPlaylist() }
        try await ready(player)
        try require(player.isADMBWF && player.paused && player.elapsed == 0 && player.objectPositions.count == 15,
                    "Independent ADM must admit audio and 15 objects before starting")
        let before = player.objectPositions
        try await Task.sleep(for: .milliseconds(150))
        try require(player.elapsed == 0 && player.objectPositions == before, "Pause must freeze PCM and metadata together")
        player.seek(to: 40)
        try await ready(player)
        try require(player.paused && abs(player.elapsed - 40) < 0.001 && player.objectPositions.count == 15,
                    "Seek must admit matching metadata and PCM")
        try require(player.objectPositions != before, "Objects must use the requested sample time")
        let object = player.objectPositions[0]
        player.objectMonitor.setObject(object.id, soloMode: true, enabled: true)
        try require(player.audioOutput == .admBWF && player.objectMonitor.solo == [object.id], "Object solo must select actual ADM PCM")
        player.objectMonitor.setObject(object.id, soloMode: false, enabled: true)
        try require(player.objectMonitor.solo.isEmpty && player.objectMonitor.muted == [object.id], "M/S must remain mutually exclusive")
        player.pause()
        let deadline = Date().addingTimeInterval(5)
        while player.elapsed < 40.15, Date() < deadline { try await Task.sleep(for: .milliseconds(25)) }
        try require(player.elapsed >= 40.15 && player.objectMonitor.isPlaying, "Core Audio must advance the shared sample clock")
        player.pause()
        let frozen = player.elapsed
        try await Task.sleep(for: .milliseconds(150))
        try require(player.elapsed == frozen && !player.objectMonitor.isPlaying, "Paused output must stop object animation")
        player.clearPlaylist()
        try await Task.sleep(for: .milliseconds(50))
        try require(!player.playing && player.objectPositions.isEmpty, "Clear must remove actual scene/playback state")
        print("PASS independent ADM Core Audio readiness, paused/shared clock, 40s seek, object M/S and clear; no external decoder")
    }
}
