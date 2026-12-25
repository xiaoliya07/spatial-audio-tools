import AppKit
import AVFoundation
import Foundation
import Combine

@main struct MPEGHPlaybackSmoke {
    static func require(_ condition: Bool, _ message: String) throws {
        if !condition { throw NSError(domain: "MPEGHPlayback", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
    }
    @MainActor static func wait(_ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(30)
        while !condition() {
            try require(Date() < deadline, "MPEG-H playback timed out")
            try await Task.sleep(for: .milliseconds(10))
        }
    }
    static func main() {
        NSApplication.shared.setActivationPolicy(.prohibited)
        Task { @MainActor in
            do { try await run(); print("PASS MPEG-H streaming PCM, format recognition, pause, seek, CICP changes and automatic next track"); exit(0) }
            catch { print("FAIL \(error.localizedDescription)"); exit(1) }
        }
        NSApplication.shared.run()
    }
    @MainActor static func run() async throws {
        #if LEGACY_METER_CANVAS
        try verifyMeterRendering()
        #endif
        let suite = URL(fileURLWithPath: CommandLine.arguments[1])
        let resources = Bundle.main.resourceURL!
        let mp4 = suite.appendingPathComponent("inp/sine_1khz_cicp6.mp4")
        let mhas = suite.appendingPathComponent("inp/sine_1khz_cicp6.mhas")
        let layout = RASpeakerLayout.all.first { $0.cicp == 6 }!
        let session = PlaybackDecodeSession(file: mhas, decoder: .dolbyReferencePlayer,
            layout: layout.playbackLayout, duration: 0, resources: resources, mpegHLayout: layout, mpegHEngine: .mpegh3ddc)
        defer { session.cancel() }
        session.requestPlayback(until: 0.1)
        try await wait { session.snapshot.frames > 0 || session.snapshot.error != nil }
        try require(session.snapshot.error == nil && !session.isIntegerPCM, session.snapshot.error ?? "Expected F32 PCM")
        try require(!session.snapshot.finished, "Playback waited for the complete file")
        session.requestPlayback(until: .infinity)
        try await wait { session.snapshot.finished }
        try require(session.snapshot.error == nil, session.snapshot.error ?? "Stream failed")
        let reference = try AVAudioFile(forReading: suite.appendingPathComponent("ref/sine_1khz_cicp6.wav"),
                                        commonFormat: .pcmFormatFloat32, interleaved: false)
        let buffer = AVAudioPCMBuffer(pcmFormat: reference.processingFormat, frameCapacity: 16384)!
        try reference.read(into: buffer)
        let bytes = try Data(contentsOf: session.pcmURL)
        try require(bytes.count == Int(session.snapshot.frames) * 6 * 4, "Incomplete streaming PCM")
        let samples = bytes.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        for frame in 0..<Int(buffer.frameLength) {
            for channel in 0..<6 {
                try require(abs(samples[frame * 6 + channel] - buffer.floatChannelData![channel][frame]) <= 2 / 32768,
                            "Streaming PCM differs from upstream reference")
            }
        }
        print("PASS real native stream, header, F32 sample values and early prefix")
        let info = await PlaybackMetadataReader.read(mp4)
        let rawInfo = await PlaybackMetadataReader.read(mhas)
        try require(info.audioFormat == "MPEG-H 3D" && rawInfo.audioFormat == "MPEG-H 3D", "MPEG-H input format not recognized")
        let player = PlaybackModel()
        player.mpegHEngine = .mpegh3ddc
        var pageChanges = 0, meterChanges = 0
        let pageObserver = player.objectWillChange.sink { pageChanges += 1 }
        let meterObserver = player.meters.objectWillChange.sink { meterChanges += 1 }
        player.levels = [0.25]; player.heldPeaks = [0.5]; player.outputLevels = [0.1, 0.2]
        try require(pageChanges == 0 && meterChanges == 3,
                    "Meter samples invalidated the whole playback page")
        pageObserver.cancel(); meterObserver.cancel()
        player.levels = []; player.heldPeaks = []; player.outputLevels = [0, 0]
        print("PASS meter samples publish only to the isolated meter state")
        player.volume = 0 // Exercise Core Audio without emitting the sine test into the user's room.
        try require(player.mpegHLayout.cicp == 13 && player.meterNames(for360RA: true).count == 24,
                    "Idle 360RA meters must default to CICP 13")
        for dolbyLayout in RenderLayout.supported {
            player.layout = dolbyLayout
            try require(player.meterLayout(for360RA: false) == dolbyLayout &&
                        player.meterNames(for360RA: false).count == dolbyLayout.channels,
                        "Dolby meters lost their selected layout")
            try require(player.meterLayout(for360RA: true).channels == 24 && player.mpegHLayout.cicp == 13,
                        "Dolby layout changed 360RA meters")
        }
        player.files = [mp4, mhas]
        player.mpegHLayout = layout
        try require(player.meterNames(for360RA: false).count == 16,
                    "360RA CICP selection replaced Dolby's 9.1.6 meters")
        defer { player.stop(); player.cancelDecodedSessions(); player.cancelObjectSessions() }
        let cancelledProbe = PlaybackModel()
        cancelledProbe.volume = 0
        cancelledProbe.select(mp4)
        try require(cancelledProbe.isClassifyingInput, "Expected async input classification")
        cancelledProbe.stop()
        try await Task.sleep(for: .milliseconds(200))
        try require(!cancelledProbe.playing && !cancelledProbe.isClassifyingInput, "Stopped input probe restarted playback")
        player.select(mp4, autoplay: false)
        try require(player.isClassifyingInput, "Expected fresh input classification")
        player.play(initiallyPaused: true)
        try await wait { !player.isClassifyingInput && player.playing && !player.isDecoding }
        try require(player.isMPEGH && player.paused, "Playback request during classification was lost")
        player.select(mp4)
        try await wait { !player.isClassifyingInput && !player.isDecoding && player.elapsed > 0.1 }
        try require(player.isMPEGH && player.inputFormat == "MPEG-H 3D" && player.levels.count == 6,
                    "MPEG-H did not use its own PCM/meter path: \(player.status)")
        try require(player.levels.contains { $0 > 0.001 }, "Speaker meters have no actual PCM signal")
        try require(player.meterSourceMatches(for360RA: true) && !player.meterSourceMatches(for360RA: false),
                    "MPEG-H signal leaked into the Dolby meter module")
        player.pause()
        let raStatus = player.status
        player.layout = RenderLayout.supported.first { $0.name == "2.0" }!
        player.decoder = .cavernRenderer
        try require(player.paused && !player.isDecoding && player.status == raStatus &&
                    player.meterNames(for360RA: true).count == 6 && player.meterNames(for360RA: false) == ["L", "R"],
                    "Editing Dolby meters restarted or replaced MPEG-H playback")
        let pausedAt = player.elapsed
        try await Task.sleep(for: .milliseconds(180))
        try require(abs(player.elapsed - pausedAt) < 0.02, "Paused sample clock advanced")
        player.seek(to: 6)
        try await wait { !player.isDecoding && !player.seeking }
        try require(player.paused && abs(player.elapsed - 6) < 0.05, "Paused seek did not land at sample position")
        player.mpegHLayout = RASpeakerLayout.all.first { $0.cicp == 2 }!
        try await wait { !player.isDecoding && player.levels.count == 2 }
        try require(player.paused && player.isMPEGH, "CICP change lost pause/input state")
        player.pause()
        try await wait { player.elapsed > 6.1 }
        player.seek(to: 9.8)
        try await wait { player.file == mhas && !player.isDecoding && player.elapsed > 0.05 }
        try require(player.playing && player.isMPEGH, "Automatic next-track playback failed")
        player.clearPlaylist()
        try require(player.file == nil && !player.playing && !player.isMPEGH && player.outputHeldPeaks == [0, 0], "Clearing MPEG-H did not reset playback/meters")
        try require(player.meterNames(for360RA: true).count == 2 && player.meterLayout(for360RA: false).name == "2.0",
                    "Removing the source changed module layout selections")
        print("PASS separate Dolby and 360RA meter layouts, defaults and signal routing")
    }

    // Kept for builds with the old AppKit meter. Current SwiftUI rows are
    // exercised through the live PlaybackMeterState checks above.
    #if LEGACY_METER_CANVAS
    @MainActor static func verifyMeterRendering() throws {
        try require(PlaybackMeterBarsCanvas.fraction(0) == 0 &&
                    PlaybackMeterBarsCanvas.fraction(.nan) == 0 &&
                    PlaybackMeterBarsCanvas.fraction(0.001) == 0 &&
                    abs(PlaybackMeterBarsCanvas.fraction(0.1) - 2 / 3) < 0.00001 &&
                    PlaybackMeterBarsCanvas.fraction(1) == 1,
                    "Meter dBFS scale or invalid-signal handling changed")
        let names = RASpeakerLayout.standard22Point2.channelLabels
        let enabled = Array(repeating: true, count: 24)
        let canvas = PlaybackMeterBarsCanvas(frame: NSRect(x: 0, y: 0, width: 860, height: 202))
        let window = NSWindow(contentRect: canvas.bounds, styleMask: [], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = canvas
        defer { canvas.stopDisplayLink(); window.close() }
        let silent = Array(repeating: Float(0), count: 24)
        canvas.update(names: names, levels: silent, peaks: silent, alarms: [], enabled: enabled,
                      device: false, meterHeight: 170, animates: true)
        let signal = Array(repeating: Float(0.1), count: 24)
        canvas.update(names: names, levels: signal, peaks: signal, alarms: [0], enabled: enabled,
                      device: false, meterHeight: 170, animates: true)
        canvas.displayFrame(at: 1)
        try require(canvas.displayed.allSatisfy { $0 > 0 && $0 < 2 / 3 }, "Meter jumped directly to its next sample")
        for frame in 1...60 { canvas.displayFrame(at: 1 + Double(frame) / 60) }
        try require(canvas.displayed.allSatisfy { abs($0 - 2 / 3) < 0.0001 }, "Meter interpolation never reached its signal target")
        let bitmap = canvas.bitmapImageRepForCachingDisplay(in: canvas.bounds)!
        var draws: [Double] = []
        for _ in 0..<120 {
            let start = ProcessInfo.processInfo.systemUptime
            canvas.cacheDisplay(in: canvas.bounds, to: bitmap)
            draws.append(ProcessInfo.processInfo.systemUptime - start)
        }
        let median = draws.sorted()[draws.count / 2] * 1000
        try require(median < 16.7, "24-channel drawing exceeds a 60 fps frame budget: \(median) ms")
        canvas.update(names: names, levels: silent, peaks: silent, alarms: [], enabled: enabled,
                      device: false, meterHeight: 170, animates: true)
        for frame in 0...90 { canvas.displayFrame(at: 3 + Double(frame) / 60) }
        try require(canvas.displayed.allSatisfy { $0 == 0 }, "Silent channels never fell to zero")
        canvas.update(names: ["左", "右"], levels: [1, 0], peaks: [1, 0], alarms: [], enabled: [true, false],
                      device: true, meterHeight: 170, animates: false)
        try require(canvas.displayed == [1, 0], "Channel-count changes or reduced-motion updates failed")
        print(String(format: "PASS 24-channel retained drawing %.3f ms/frame median, smooth attack/release, silence, layout changes and reduced motion", median))
    }
    #endif
}
