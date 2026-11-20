import AppKit
import Foundation
import AVFoundation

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
        let preparationStart = Date()
        await PlaybackEngineWarmup.preparation.value
        print(String(format: "STARTUP launch preparation %.3fs (silent, no audio device)", Date().timeIntervalSince(preparationStart)))
        let source = URL(fileURLWithPath: CommandLine.arguments[1])
        let duplicate = URL(fileURLWithPath: CommandLine.arguments[2])
        try validateOutputControls()
        try await validateContinuousPlayback()
        let player = PlaybackModel()
        try check(PlaybackSliderValues.seekPosition(x: 0, width: 400, duration: 240) == 0, "Hover at the beginning must show 0:00")
        try check(PlaybackSliderValues.seekPosition(x: 100, width: 400, duration: 240) == 60, "Hover at one quarter must show 1:00")
        try check(PlaybackSliderValues.seekPosition(x: 200, width: 400, duration: 240) == 120, "Hover at the middle must show 2:00")
        try check(PlaybackSliderValues.seekPosition(x: 450, width: 400, duration: 240) == 240, "Hover beyond the end must clamp to the duration")
        try check(PlaybackSliderValues.seekPosition(x: -10, width: 400, duration: 240) == 0, "Hover before the beginning must clamp to zero")
        try check(PlaybackSliderValues.seekPosition(x: 100, width: 0, duration: 240) == 0, "Collapsed tracks must not produce invalid hover times")
        for detent in PlaybackSliderValues.volumeDetents {
            try check(PlaybackSliderValues.snappedVolume(detent + 0.04) == detent, "Volume should snap just above \(detent)")
            try check(PlaybackSliderValues.snappedVolume(detent - 0.04) == detent, "Volume should snap just below \(detent)")
        }
        try check(PlaybackSliderValues.snappedVolume(1.5) == 1.5, "Volume must remain continuous between detents")
        try check(PlaybackSliderValues.snappedVolume(.nan) == 1, "Invalid slider value must recover")
        try check(player.volume == 1, "Default volume must be 100%")
        player.volume = 2
        try check(player.volume == 2, "200% gain is unavailable")
        player.volume = 3
        try check(player.volume == 2, "Volume exceeded 200%")
        player.volume = -1
        try check(player.volume == 0, "Volume fell below 0%")
        player.volume = .nan
        try check(player.volume == 1, "Non-finite volume must recover to default 100%")
        player.volume = 0
        player.addFiles([source, source, duplicate])
        try await wait { !player.isImporting }
        player.stop()
        try check(player.files.count == 2, "Duplicate URLs entered queue")
        player.movePlaylistFile(duplicate, to: source)
        try check(player.files == [duplicate, source], "Playlist row move did not change the visible order")
        player.movePlaylistFile(source, to: duplicate)
        try check(player.files == [source, duplicate], "Playlist row move could not restore the order")
        let selectedBeforeMove = player.file
        player.elapsed = 12
        player.movePlaylistFile(source, to: duplicate, afterTarget: true)
        try check(player.files == [duplicate, source] && player.file == selectedBeforeMove && player.elapsed == 12,
                  "Dropping after the last row must move downward without changing playback")
        player.movePlaylistFile(source, to: duplicate, afterTarget: true)
        try check(player.files == [duplicate, source], "Dropping at the current position must be a no-op")
        player.movePlaylistFile(source, to: duplicate, afterTarget: false)
        try check(player.files == [source, duplicate], "Dropping before the first row must move upward")
        player.elapsed = 0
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
        player.cancelDecodedSessions()
    }

    @MainActor
    static func validateOutputControls() throws {
        let state = PlaybackPCM(names: ["L", "R"])
        let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 128)!
        buffer.frameLength = 128
        func render(_ value: Float = 0.25) throws -> (Float, Float) {
            try check(state.push(Array(repeating: value, count: 256)), "Ring buffer rejected a PCM block")
            state.render(128, UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList))
            return (buffer.floatChannelData![0][0], buffer.floatChannelData![1][0])
        }
        var sample = try render()
        try check(sample.0 == 0.25 && sample.1 == 0.25, "Stereo output changed")
        // 每个模式只有一个 dB 补偿变量，直接验最终 dB。
        try check(PlaybackAudioOutput.speakerLayoutCompensationDB == 17
                  && PlaybackAudioOutput.admBWFCompensationDB == 6,
                  "Output compensation must stay at speaker-layout +17 dB and ADM BWF +6 dB")
        let speakerGain = PlaybackAudioOutput.playbackGain(for: .speakerLayout)
        try check(abs(20 * log10(Double(speakerGain)) - 17) < 0.001,
                  "Speaker-layout compensation is not exactly +17 dB")
        let admGain = PlaybackAudioOutput.playbackGain(for: .admBWF)
        try check(abs(20 * log10(Double(admGain)) - 6) < 0.001,
                  "ADM BWF compensation is not exactly +6 dB")
        try check(PlaybackAudioOutput.playbackGain(for: .atmosPassthrough) == 1,
                  "Passthrough must not receive self-rendered compensation")

        // 补偿后仍要留在线性区（0.05 × 6.8 ≈ 0.34，低于 0.7 的软限幅起点），
        // 否则峰值被压缩，量到的 dB 会小于真实补偿量。
        state.outputGain = speakerGain
        state.lock.withLock { state.outputPeaks = [0, 0]; state.peaks = [0, 0] }
        sample = try render(0.05)
        try check(abs(20 * log10(sample.0 / 0.05) - 17) < 0.01 && sample.0 == sample.1,
                  "Speaker-layout device mix must receive exactly +17 dB")
        try check(abs(state.peaks[0] - 0.05) < 1e-6, "Output compensation must not alter the decoded channel meter")
        // 设备电平表必须显示补偿前的原始电平：0.05 被抬到 ≈0.34 时仍读 0.05。
        try check(abs(state.outputPeaks[0] - 0.05) < 1e-6 && abs(state.outputPeaks[1] - 0.05) < 1e-6,
                  "Device meter must show the pre-compensation level, not the boosted level")
        state.outputGain = admGain
        state.lock.withLock { state.outputPeaks = [0, 0] }
        sample = try render(0.05)
        try check(abs(20 * log10(sample.0 / 0.05) - 6) < 0.01,
                  "ADM BWF device mix must receive exactly +6 dB")
        try check(abs(state.outputPeaks[0] - 0.05) < 1e-6,
                  "ADM device meter must show the pre-compensation level")
        state.outputGain = 1
        state.lock.withLock { state.outputPeaks = [0, 0] }
        sample = try render()
        try check(sample.0 == 0.25 && sample.1 == 0.25, "Unity gain output changed")
        state.lock.withLock { state.outputMuted = [0] }
        sample = try render()
        try check(sample.0 == 0 && sample.1 == 0.25, "Left output M did not silence PCM")
        state.lock.withLock { state.outputMuted = []; state.outputSolo = [0] }
        sample = try render()
        try check(sample.0 == 0.25 && sample.1 == 0, "Left output S did not isolate PCM")
        state.lock.withLock { state.outputMuted = [0]; state.outputSolo = [0] }
        sample = try render()
        try check(sample.0 == 0 && sample.1 == 0, "Output mute must override solo")
        state.lock.withLock { state.outputMuted = []; state.outputSolo = [0, 1] }
        for _ in 0..<1600 {
            sample = try render()
            try check(sample.0 == 0.25 && sample.1 == 0.25, "PCM ring wrap corrupted output")
        }
        state.lock.withLock { state.setChannels(muted: [1], solo: []) }
        sample = try render()
        try check(sample.0 == 0.25 && sample.1 == 0, "Speaker mute stopped affecting output")
        print("PASS actual PCM stereo M/S, mute precedence, ring wrap and speaker controls")
    }

    @MainActor
    static func validateContinuousPlayback() async throws {
        let a = URL(fileURLWithPath: CommandLine.arguments[3])
        let b = URL(fileURLWithPath: CommandLine.arguments[4])
        for decoder in [RenderEngine.dolbyReferencePlayer, .cavernRenderer] {
            let player = PlaybackModel()
            player.decoder = decoder
            player.volume = 0
            player.files = [a, b]
            defer { player.clearPlaylist() }
            let start = Date()
            player.select(a)
            try await wait { !player.isClassifyingInput && (player.elapsed > 0.15 || !player.playing) }
            try check(player.playing, "\(decoder.title) startup failed: \(player.status)")
            let startup = Date().timeIntervalSince(start)
            let baseline = player.startupTimings["requested"] ?? 0
            let timings = player.startupTimings.mapValues { $0 - baseline }
            print("STARTUP \(decoder.title): \(timings)")
            try check(startup < 3, "First uncached selection was slow: \(startup)s / \(timings)")
            try await wait { player.duration > 0 }
            // Pause and jump within the decoded cache. No decoder restart or
            // decoding from the beginning should be required.
            player.pause()
            let seekStart = Date()
            player.seek(to: 2)
            try await wait { !player.seeking }
            let seekSeconds = Date().timeIntervalSince(seekStart)
            try check(player.paused && abs(player.elapsed - 2) < 0.1, "Cached paused seek moved the playback clock: paused=\(player.paused), elapsed=\(player.elapsed), status=\(player.status)")
            try check(seekSeconds < 2, "Cached seek was slow: \(seekSeconds)s")
            player.toggleOutput(0, soloMode: false)
            try check(player.outputMuted == [0], "Model output mute disconnected")
            player.toggleOutput(0, soloMode: false)
            player.pause()
            try await wait { player.file == b || !player.playing }
            try check(player.file == b && player.playing, "End of song did not advance: \(player.status)")
            let transition = Date()
            try await wait { player.elapsed > 0.15 || !player.playing }
            try check(player.playing, "Prepared next song failed: \(player.status)")
            let nextSeconds = Date().timeIntervalSince(transition)
            try check(nextSeconds < 2, "Next song was not prepared: \(nextSeconds)s")
            try await wait { !player.playing }
            try check(player.file == b && player.status == "播放结束", "Last song unexpectedly looped or failed")
            print(String(format: "PASS %@ uncached first selection %.3fs, cached seek %.3fs, prepared next %.3fs, auto advance and queue end", decoder.title, startup, seekSeconds, nextSeconds))
        }
    }
}
