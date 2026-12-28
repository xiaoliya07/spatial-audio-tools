import AppKit
import Foundation

@main struct AC4PlaybackSmoke {
    @MainActor static func check(_ condition: Bool, _ message: String) throws {
        if !condition { throw NSError(domain: "AC4PlaybackSmoke", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
    }

    @MainActor static func verifyAJOCStartupLatency(_ player: PlaybackModel, format: String) async throws {
        try await wait(player, until: { player.startupTimings["firstOutput"] != nil })
        guard let requested = player.startupTimings["requested"],
              let firstOutput = player.startupTimings["firstOutput"] else {
            throw NSError(domain: "AC4PlaybackSmoke", code: 3,
                          userInfo: [NSLocalizedDescriptionKey: "\(format) 缺少首声计时"])
        }
        let latency = firstOutput - requested
        try check(latency <= 0.5, "\(format) 首声耗时 \(String(format: "%.3f", latency))s，超过 0.5s")
        print(String(format: "PASS %@ first sound %.3fs", format, latency))
    }

    @MainActor static func wait(_ player: PlaybackModel, timeout: TimeInterval = 180,
                                until condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            try check(Date() < deadline, "Timeout: \(player.status), format=\(player.inputFormat ?? "unknown"), duration=\(player.duration)")
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    @MainActor static func verifyContinuousPlayback(_ player: PlaybackModel, seconds: Double = 20) async throws {
        let initial = player.elapsed
        let target = initial + seconds
        var lastElapsed = initial
        var lastAdvance = Date()
        var longestGap = 0.0
        var handoffGap = 0.0
        let deadline = Date().addingTimeInterval(seconds + 10)
        while player.elapsed < target {
            try check(Date() < deadline, "Continuous playback timed out at \(player.elapsed)s: \(player.status)")
            try check(player.playing && !player.isDecoding, "Playback stopped during A-JOC buffering: \(player.status)")
            try await Task.sleep(for: .milliseconds(100))
            let now = Date()
            if player.elapsed > lastElapsed + 0.02 {
                let gap = now.timeIntervalSince(lastAdvance)
                longestGap = max(longestGap, gap)
                if lastElapsed >= 13 && lastElapsed < 17 { handoffGap = max(handoffGap, gap) }
                lastElapsed = player.elapsed
                lastAdvance = now
            } else {
                try check(now.timeIntervalSince(lastAdvance) <= 1.5,
                          "Playback clock stalled near \(player.elapsed)s during A-JOC handoff")
            }
        }
        try check(longestGap <= 1.5, "Playback clock had a \(longestGap)s gap during A-JOC buffering")
        try check(handoffGap <= 0.5, "Playback paused \(handoffGap)s at the A-JOC buffer handoff")
        print(String(format: "PASS continuous AC-4 A-JOC playback %.1fs; longest clock gap %.2fs", player.elapsed - initial, longestGap))
    }

    @MainActor static func verifyImmediateSeek(_ player: PlaybackModel, file: URL, format: String,
                                              seconds: Double) async throws {
        player.clearPlaylist()
        player.addFiles([file])
        try await wait(player, timeout: 120, until: {
            !player.isImporting && player.files.contains(file) && player.isAC4AJOC
                && !player.isClassifyingInput && player.duration > 100
                && player.playing && !player.isDecoding
        })
        player.pause()
        let seekStarted = Date.timeIntervalSinceReferenceDate
        player.seek(to: seconds)
        try await wait(player, timeout: 120, until: {
            player.playing && player.paused && !player.isDecoding && !player.seeking
                && !player.objectPositions.isEmpty
        })
        try check(abs(player.elapsed - seconds) < 0.1 && player.duration > 100,
                  "\(format) 导入后直接跳到 \(seconds) 秒无法播放：elapsed=\(player.elapsed), status=\(player.status), objects=\(player.objectPositions.count)")
        print(String(format: "PASS %@ immediate %ds seek playback %.3fs", format, Int(seconds),
                     Date.timeIntervalSinceReferenceDate - seekStarted))
        if seconds >= 60 {
            player.pause()
            try await verifyContinuousPlayback(player, seconds: 2)
        }
    }

    @MainActor static func run() async throws {
        guard CommandLine.arguments.count == 5 else {
            throw NSError(domain: "AC4PlaybackSmoke", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: "usage: smoke <IMS.ac4> <L3.mp4> <L4.mp4> <app resources>"])
        }
        let ims = URL(fileURLWithPath: CommandLine.arguments[1])
        let l3 = URL(fileURLWithPath: CommandLine.arguments[2])
        let l4 = URL(fileURLWithPath: CommandLine.arguments[3])
        let resources = URL(fileURLWithPath: CommandLine.arguments[4], isDirectory: true)
        let player = PlaybackModel(resources: resources)
        if let source = ProcessInfo.processInfo.environment["AC4_RENDER_TEST_INPUT"] {
            defer { player.clearPlaylist() }
            let input = URL(fileURLWithPath: source)
            player.volume = 0
            player.layout = RenderLayout.supported.first { $0.name == "9.1.6" }!
            player.addFiles([input])
            try await wait(player, timeout: 30, until: {
                player.playing && !player.isDecoding && player.elapsed > 0.5
                    && player.levels.contains(where: { $0 > 0.0001 })
            })
            try check(player.isAC4AJOC && player.levels.count == 16
                      && (0..<16).allSatisfy(player.channelControlsAvailable),
                      "Missing 9.1.6 speaker controls")
            try check(player.meterWaveformSession?.ac4SpeakerRendererInUse == .ajoctest,
                      "9.1.6 playback did not use ajoctest: \(player.status)")
            #if !BINAURAL_APP
            try check(player.outputLayoutNote.contains("系统空间音频"),
                      "ajoctest PCM did not reach system multichannel output: \(player.outputLayoutNote)")
            #endif
            let wide = player.meterNames.firstIndex(of: "Lw")!
            player.toggle(wide, soloMode: false)
            try check(!player.channelEnabled(wide) && player.muted.contains(wide), "Lw mute did not engage")
            player.toggle(wide, soloMode: false)
            try check(player.channelEnabled(wide), "Lw did not unmute")
            player.toggle(wide, soloMode: true)
            try check(player.channelEnabled(wide) && !player.channelEnabled(0), "Lw solo did not engage")
            player.toggle(wide, soloMode: true)
            try check(player.channelEnabled(0), "Clearing Lw solo did not restore L")
            try await verifyContinuousPlayback(player, seconds: 20)
            let target = 60.0
            try check(player.duration > target + 2, "ajoctest seek test requires at least 62 seconds of audio")
            player.pause()
            player.seek(to: target)
            try await wait(player, timeout: 30, until: {
                player.playing && player.paused && !player.isDecoding && !player.seeking
            })
            try check(abs(player.elapsed - target) < 0.1 && !player.objectPositions.isEmpty
                      && player.meterWaveformSession?.ac4SpeakerRendererInUse == .ajoctest
                      && player.meterWaveformSession?.snapshot.origin == 2_880_000,
                      "ajoctest seek did not prepare aligned object and speaker PCM")
            player.pause()
            try await verifyContinuousPlayback(player, seconds: 5)
            player.pause()
            let switchPosition = player.elapsed
            player.ac4SpeakerRenderer = .dolbyAC4
            try await wait(player, timeout: 30, until: {
                player.playing && player.paused && !player.isDecoding && !player.seeking
            })
            try check(abs(player.elapsed - switchPosition) < 0.1
                      && player.meterWaveformSession?.ac4SpeakerRendererInUse == .dolbyAC4,
                      "Changing speaker renderer lost the position or did not reload speaker PCM")
            print("PASS ajoctest 9.1.6 output, Lw mute/solo, random seek and Dolby AC-4 switch")
            return
        }
        player.ac4SpeakerRenderer = .dolbyAC4
        player.volume = 0
        defer { player.clearPlaylist() }
        try await verifyImmediateSeek(player, file: l3, format: "AC-4 L3", seconds: 15)
        try await verifyImmediateSeek(player, file: l3, format: "AC-4 L3", seconds: 60)
        try await verifyImmediateSeek(player, file: l4, format: "AC-4 L4", seconds: 15)
        try await verifyImmediateSeek(player, file: l4, format: "AC-4 L4", seconds: 60)

        // IMS is decoded through the stereo channel path and must be playable,
        // retain its duration, and keep a random seek on that same PCM stream.
        player.clearPlaylist()
        player.addFiles([ims])
        try await wait(player, until: {
            !player.isImporting && player.files.contains(ims) && player.isAC4
                && player.inputFormat == "AC-4 IMS" && !player.isClassifyingInput
                && player.playing && !player.isDecoding
        })
        try check(player.isAC4IMS && !player.isAC4AJOC && player.isSpeakerOnly
                  && player.names == ["L", "R"] && player.duration > 100,
                  "Raw AC-4 IMS import/label failed: \(player.inputFormat ?? "nil")")
        player.pause()
        let seekStarted = Date()
        player.seek(to: 60)
        try await wait(player, timeout: 120, until: {
            player.playing && !player.isDecoding && !player.seeking && abs(player.elapsed - 60) < 0.1
        })
        try check(player.paused && player.duration > 100 && player.names == ["L", "R"],
                  "AC-4 IMS seek lost stereo PCM state or duration: elapsed=\(player.elapsed), duration=\(player.duration)")
        print(String(format: "PASS AC-4 IMS stereo playback and 60s random seek %.2fs", Date().timeIntervalSince(seekStarted)))

        for (url, expectedFormat) in [(l3, "AC-4 L3"), (l4, "AC-4 L4")] {
            player.clearPlaylist()
            player.addFiles([url])
            try await wait(player, until: {
                !player.isImporting && player.files.contains(url) && player.isAC4
                    && player.inputFormat == expectedFormat && !player.isClassifyingInput
                    && player.playing && !player.isDecoding
            })
            try check(player.isAC4AJOC && player.duration > 100 && !player.objectPositions.isEmpty,
                      "\(expectedFormat) did not start from decoded object PCM/OAMD or lost full seek duration: duration=\(player.duration), objects=\(player.objectPositions.count)")
            try await verifyAJOCStartupLatency(player, format: expectedFormat)
            try await verifyContinuousPlayback(player)
            try check(!player.renderMeterUnavailable && player.levels.count == player.meterNames.count && player.levels.contains(where: { $0 > 0 }), "Missing A-JOC meter levels")
            player.pause()
            let seekStarted = Date()
            player.seek(to: 60)
            try await wait(player, timeout: 120, until: { player.playing && !player.isDecoding && !player.seeking })
            let seekLatency = Date().timeIntervalSince(seekStarted)
            try check(player.paused && abs(player.elapsed - 60) < 0.1 && player.duration > 100
                      && !player.objectPositions.isEmpty,
                      "\(expectedFormat) random seek failed: elapsed=\(player.elapsed), duration=\(player.duration), objects=\(player.objectPositions.count)")
            print(String(format: "PASS %@ playback and 60s random seek %.2fs", expectedFormat, seekLatency))
        }

        player.clearPlaylist()
        player.ac4ObjectRenderer = .dolbyAJOC
        player.addFiles([l3])
        try await wait(player, timeout: 180, until: {
            !player.isImporting && player.files.contains(l3) && player.isAC4AJOC
                && !player.isClassifyingInput && player.playing && !player.isDecoding
                && !player.objectPositions.isEmpty
        })
        try check(player.ac4ObjectRenderer == .dolbyAJOC
                  && player.objectStatus.contains("Dolby A-JOC")
                  && player.objectPositions.allSatisfy({ $0.name.hasPrefix("Object ") }),
                  "Dolby A-JOC selection did not create the independent AC-4 ADM session: \(player.objectStatus)")
        try await verifyContinuousPlayback(player, seconds: 5)
        print("PASS Dolby A-JOC independent PCM/OAMD playback")
    }

    static func main() {
        NSApplication.shared.setActivationPolicy(.prohibited)
        Task { @MainActor in
            do { try await run(); exit(0) }
            catch { print("FAIL AC-4 playback: \(error)"); exit(1) }
        }
        NSApplication.shared.run()
    }
}
