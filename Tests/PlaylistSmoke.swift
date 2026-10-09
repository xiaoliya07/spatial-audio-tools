import AppKit
import Foundation

@main
struct PlaylistSmoke {
    static func main() {
        NSApplication.shared.setActivationPolicy(.prohibited)
        Task { @MainActor in
            do {
                try await run()
                print("PASS real playlist metadata, track transport, volume bounds, removal, source preservation, pending-load invalidation")
                exit(0)
            } catch {
                fputs("FAIL \(error)\n", stderr)
                exit(1)
            }
        }
        NSApplication.shared.run()
    }

    struct Failure: Error { let message: String }

    @MainActor
    static func check(_ condition: Bool, _ message: String) throws {
        if !condition { throw Failure(message: message) }
    }

    @MainActor
    static func wait(until condition: () -> Bool) async throws {
        let end = Date().addingTimeInterval(30)
        while !condition() {
            try check(Date() < end, "Metadata import timed out")
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    @MainActor
    static func run() async throws {
        let source = URL(fileURLWithPath: CommandLine.arguments[1])
        let duplicate = URL(fileURLWithPath: CommandLine.arguments[2])
        let player = PlaybackModel()
        for detent in PlaybackSliderValues.volumeDetents {
            try check(PlaybackSliderValues.snappedVolume(detent + 0.04) == detent, "Volume should snap just above \(detent)")
            try check(PlaybackSliderValues.snappedVolume(detent - 0.04) == detent, "Volume should snap just below \(detent)")
        }
        try check(PlaybackSliderValues.snappedVolume(1.5) == 1.5, "Volume must remain continuous between detents")
        try check(PlaybackSliderValues.snappedVolume(.nan) == 1, "Invalid slider value must recover")
        try check(player.volume == 1, "Default volume must be 100%")
        player.volume = 4
        try check(player.volume == 4, "400% gain is unavailable")
        player.volume = 5
        try check(player.volume == 4, "Volume exceeded 400%")
        player.volume = -1
        try check(player.volume == 0, "Volume fell below 0%")
        player.volume = .nan
        try check(player.volume == 1, "Non-finite volume must recover to 100%")
        player.volume = 0
        player.addFiles([source, source, duplicate])
        try await wait { !player.isImporting }
        player.stop()
        try check(player.files.count == 2, "Duplicate URLs entered queue")
        for url in [source, duplicate] {
            let info = player.metadata[url]!
            try check(info.title == "EASY", "Title must come from tags, not filename: \(info.title)")
            try check(info.artist == "LE SSERAFIM" && info.album == "EASY - EP", "Artist or album metadata missing")
            try check(info.duration > 164 && info.duration < 165 && info.durationText == "2:44", "Wrong real duration")
            try check(player.artwork[url] != nil && info.artworkData != nil, "Embedded album cover missing")
        }
        print("PASS EASY / LE SSERAFIM / EASY - EP / 2:44 / embedded artwork")
        player.select(duplicate)
        try await wait { player.elapsed > 0.3 }
        try check(player.playing && player.duration > 164, "Selecting cached metadata broke real playback")
        try check(player.outputLevels.allSatisfy { $0 == 0 }, "0% volume must silence the real PCM output")
        player.pause()
        player.previousTrack()
        try check(player.file == source && player.playing && player.paused, "Previous track lost queue order or paused state")
        player.nextTrack()
        try check(player.file == duplicate && player.playing && player.paused, "Next track lost queue order or paused state")
        try check(!player.canPlayNext, "Last track should disable Next")
        player.nextTrack()
        try check(player.file == duplicate && player.paused, "Next must not loop at queue end")
        player.stop()
        player.elapsed = 5
        player.previousTrack()
        try check(player.file == duplicate && player.elapsed == 0 && !player.playing, "Previous after 3 seconds must restart current track without starting stopped playback")
        player.previousTrack()
        try check(player.file == source && !player.playing, "Stopped previous should select previous without autoplay")
        player.previousTrack()
        try check(player.file == source && player.elapsed == 0, "Previous at queue start must not wrap")
        player.nextTrack()
        try check(player.file == duplicate && !player.playing, "Stopped next should not autoplay")
        player.play(initiallyPaused: true)
        let current = player.file!
        player.remove(current)
        try check(!player.files.contains(current) && player.metadata[current] == nil, "Remove did not clear queue/cache")
        try check(FileManager.default.fileExists(atPath: current.path), "Source audio was deleted")
        try await wait { player.paused && !player.isDecoding }
        try check(player.paused, "Removing a paused track must preserve the paused state")
        player.clearPlaylist()
        try check(player.files.isEmpty && player.file == nil && player.metadata.isEmpty, "Clear left queue state behind")
        player.addFiles([source])
        player.clearPlaylist()
        try await wait { !player.isImporting }
        try check(player.files.isEmpty && player.metadata.isEmpty && player.file == nil, "Pending import resurrected cleared queue")
        // Remove after file discovery but while metadata is still in flight.
        player.addFiles([source])
        try await wait { !player.files.isEmpty }
        player.remove(source)
        try await wait { !player.isImporting }
        try check(player.files.isEmpty && player.metadata.isEmpty && player.artwork.isEmpty, "Stale metadata resurrected a removed row")
        try check(FileManager.default.fileExists(atPath: source.path), "Remove must keep source")
        player.stop()
    }
}
