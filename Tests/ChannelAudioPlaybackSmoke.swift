import AppKit
import AVFoundation

@main struct ChannelAudioPlaybackSmoke {
    static func require(_ value: Bool, _ message: String) throws {
        if !value { throw NSError(domain: "ChannelAudio", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
    }

    @MainActor static func wait(_ message: String, until condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(30)
        while !condition() {
            try require(Date() < deadline, message)
            try await Task.sleep(for: .milliseconds(15))
        }
    }

    @MainActor static func run() async throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1])
        let resources = Bundle.main.resourceURL!
        for layouts in [RenderLayout.supported, RenderLayout.openJOCSupported] {
            for layout in layouts where layout.name == "5.1" || layout.name.hasPrefix("5.1.") {
                try require(Array(layout.exportChannelNames[4...5]) == ["Lrs", "Rrs"],
                            "Five-speaker targets must label the surround pair Lrs/Rrs")
                try require(layout.channelNames[4...5] == ["Ls", "Rs"], "Decoder channel protocol changed")
                let outputs = RenderFileNaming.channelFiles(input: root.appendingPathComponent("song.ec3"), layout: layout)
                try require(outputs[4].lastPathComponent == "song_05.Lrs.wav" && outputs[5].lastPathComponent == "song_06.Rrs.wav",
                            "Surround export names changed PCM indices")
            }
            let seven = layouts.first { $0.name == "7.1" }!
            try require(Set(seven.exportChannelNames).isSuperset(of: ["Ls", "Rs", "Lrs", "Rrs"]),
                        "Seven-speaker target lost its independent side and rear pairs")
        }
        let renderPlayer = PlaybackModel()
        renderPlayer.layout = RenderLayout.supported.first { $0.name == "5.1" }!
        try require(renderPlayer.names == ["L", "R", "C", "LFE", "Lrs", "Rrs"], "Rendered meter names differ from exports")
        let selection = ConversionModel()
        selection.layout = renderPlayer.layout
        selection.selectAllMonoChannels(false)
        selection.setMonoChannel("Lrs", selected: true)
        try require(selection.selectedMonoIndices == [4], "Lrs selects the wrong PCM channel")
        selection.setMonoChannel("Rrs", selected: true)
        try require(selection.selectedMonoIndices == [4, 5], "Surround pair does not preserve PCM indices")
        print("PASS 5.1/5.1.x render labels, export filenames and selected PCM indices; 7.1 retains both surround pairs")
        let cases: [(String, [String], Bool)] = [
            ("stereo.wav", ["L", "R"], true), ("stereo.flac", ["L", "R"], true),
            ("stereo.aiff", ["L", "R"], true), ("stereo.caf", ["L", "R"], true),
            ("stereo.m4a", ["L", "R"], false), ("stereo.mp3", ["L", "R"], false),
            ("back.wav", ["L", "R", "C", "LFE", "Lrs", "Rrs"], true),
            ("side.wav", ["L", "R", "C", "LFE", "Ls", "Rs"], true),
            ("seven.wav", ["L", "R", "C", "LFE", "Lrs", "Rrs", "Ls", "Rs"], true),
            ("height.wav", ["L", "R", "C", "LFE", "Ls", "Rs", "Ltf", "Rtf", "Ltr", "Rtr"], true),
            ("unknown.wav", ["Ch1", "Ch2", "Ch3"], true),
            ("stereo.ec3", ["L", "R"], false),
            ("seven.flac", ["L", "R", "C", "LFE", "Lrs", "Rrs", "Ls", "Rs"], true),
            ("custom.wav", ["L", "R", "Ltf"], true)
        ]
        for (name, names, exact) in cases {
            let file = root.appendingPathComponent(name)
            let metadata = await PlaybackMetadataReader.read(file)
            guard let info = metadata.channelAudioInfo else { throw CocoaError(.fileReadCorruptFile) }
            try require(info.names == names, "\(name): \(info.names) != \(names)")
            if name == "unknown.wav" {
                try require(info.layout.sourceSpeakerPositions.isEmpty, "Invented positions for an unlabelled source")
            }
            let session = PlaybackDecodeSession(file: file, decoder: .dolbyReferencePlayer, layout: info.layout,
                duration: metadata.duration, resources: resources, channelAudioInfo: info)
            session.requestPlayback(until: .infinity)
            try await wait("Decode timeout: \(name)") { session.snapshot.finished }
            try require(session.snapshot.error == nil && !session.isIntegerPCM, "\(name): \(session.snapshot.error ?? "wrong PCM type")")
            try require(session.snapshot.rate == Double(info.sampleRate), "Sample rate changed")
            let data = try Data(contentsOf: session.pcmURL)
            try require(data.count == Int(session.snapshot.frames) * names.count * 4 && !data.isEmpty, "Channel count changed")
            if exact {
                let stem = name.hasPrefix("stereo.") ? "stereo" : file.deletingPathExtension().lastPathComponent
                let expected = try Data(contentsOf: root.appendingPathComponent(stem + ".pcm"))
                try require(data == expected, "\(name): PCM channels were changed or reordered")
            } else {
                // Lossy codecs must still preserve the two independent tones.
                let samples = data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
                for channel in 0..<2 {
                    var real = 0.0, imaginary = 0.0, other = 0.0
                    let count = min(samples.count / 2, info.sampleRate)
                    for frame in 0..<count {
                        let value = Double(samples[frame * 2 + channel])
                        let phase = 2 * Double.pi * Double(frame) / Double(info.sampleRate)
                        real += value * cos(phase * Double(220 + channel * 110))
                        imaginary += value * sin(phase * Double(220 + channel * 110))
                        other += value * sin(phase * Double(330 - channel * 110))
                    }
                    try require(hypot(real, imaginary) > Double(count) * 0.02 && abs(other) < Double(count) * 0.01,
                                "\(name): left/right mixed or swapped")
                }
            }
            session.cancel()
            print("PASS \(name): \(info.sourceLayout ?? "unlabelled") → \(names.joined(separator: ", "))")
        }

        if CommandLine.arguments.count > 2 {
            let atmos = URL(fileURLWithPath: CommandLine.arguments[2])
            let info = await PlaybackMetadataReader.read(atmos)
            try require(info.audioFormat == "E-AC-3 JOC" && info.channelAudioInfo == nil, "Atmos misclassified as conventional audio")
            let classification = PlaybackModel()
            classification.select(atmos, autoplay: false)
            try await wait("Atmos classification timed out") { !classification.isClassifyingInput }
            try require(!classification.isSpeakerOnly, "Atmos object decoder was bypassed")
            classification.clearPlaylist()
            print("PASS real Dolby Atmos retains object decoding")
        }

        // The stereo device monitor must be a sample-exact L/R passthrough.
        let pcm = PlaybackPCM(names: ["L", "R"])
        let format = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 2)!
        let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 2)!
        output.frameLength = 2
        try require(pcm.push([0.125, -0.25, 0.375, -0.5]), "PCM push failed")
        pcm.render(2, UnsafeMutableAudioBufferListPointer(output.mutableAudioBufferList))
        try require(output.floatChannelData![0][0] == 0.125 && output.floatChannelData![1][0] == -0.25 &&
                    output.floatChannelData![0][1] == 0.375 && output.floatChannelData![1][1] == -0.5, "Stereo monitor changed samples")
        print("PASS stereo device output preserves L/R samples and gain")

        let player = PlaybackModel()
        player.volume = 0
        player.audioOutput = .admBWF // A previous Atmos setting must not gate ordinary audio.
        defer { player.stop(); player.cancelDecodedSessions(); player.cancelObjectSessions() }
        player.select(root.appendingPathComponent("seven.wav"), autoplay: false)
        try await wait("Initial classification timed out") { !player.isClassifyingInput }
        try require(player.isChannelAudio && player.isSpeakerOnly && player.names == cases[8].1 && player.meterNames == player.names,
                    "Fresh file used the Atmos target layout")
        player.layout = RenderLayout.supported.last!
        try require(player.names == cases[8].1 && player.availableSpeakerLayouts == [player.meterLayout], "Target selection remapped source")
        player.play(initiallyPaused: true)
        try await wait("Playback failed: \(player.status)") { !player.isDecoding }
        try require(player.playing && player.paused && player.levels.count == 8 && player.objectMonitor.positions.isEmpty, player.status)
        player.toggle(4, soloMode: true)
        try require(player.channelEnabled(4) && !player.channelEnabled(6), "Source channel solo failed")
        player.seek(to: 0.6)
        try await wait("Paused seek timed out") { !player.isDecoding }
        try require(player.paused && abs(player.elapsed - 0.6) < 0.05 && player.solo == [4], "Seek lost position or controls")
        player.pause()
        try await wait("Playback did not advance") { player.elapsed > 0.8 }
        player.clearPlaylist()
        try require(!player.isChannelAudio, "Clear retained source layout")
        player.addFiles([root.appendingPathComponent("stereo.wav"), root.appendingPathComponent("side.wav")])
        try await wait("Playlist import timed out") { !player.isImporting && player.playing && !player.isDecoding }
        let first = player.file
        try await wait("Automatic next track timed out") { player.file != first && player.playing && !player.isDecoding }
        try require(player.isChannelAudio && player.names.count != (first?.lastPathComponent == "stereo.wav" ? 2 : 6), "Next track retained old layout")
        try require(player.outputLog.text.contains("ffmpeg"), "Missing actual decoder output")
        print("PASS uncached classification, original layout, paused seek, solo, playback, clear, automatic next and real logs")

        player.clearPlaylist()
        let queue = ConversionModel()
        let alac = root.appendingPathComponent("alac.m4a")
        queue.loadInput(alac)
        try await wait("Queue ALAC inspection timed out") { !queue.isFilteringInputs && !queue.isBusy }
        guard let item = queue.queueItems.first else { throw CocoaError(.fileReadUnknown) }
        try require(item.skipReason == "ALAC（非杜比全景声音频）", "ALAC render rejection is inaccurate")
        let provider = AtmosQueueReordering.dragProvider(itemID: item.id, url: item.url)
        let transferred = await withCheckedContinuation { (continuation: CheckedContinuation<URL?, Never>) in
            _ = provider.loadObject(ofClass: URL.self) { url, _ in continuation.resume(returning: url) }
        }
        guard let transferred else { throw CocoaError(.fileReadUnknown) }
        player.addFiles([transferred])
        try await wait("Queue transfer did not play: \(player.status)") {
            !player.isImporting && player.playing && !player.isDecoding && player.elapsed > 0.15
        }
        try require(player.files == [alac] && player.isChannelAudio && player.names == ["L", "R"],
                    "Queue ALAC did not play as ordinary L/R audio")
        queue.clearQueue()
        try require(player.files == [alac] && player.playing && FileManager.default.fileExists(atPath: alac.path),
                    "Clearing processing queue altered playback or source audio")
        player.clearPlaylist()
        print("PASS queue ALAC file-URL transfer → playlist import → actual L/R playback; clearing queue preserves playlist and source")

        for (format, filename, type) in [(SpatialDecodeFormat.mpegH, "transfer.mhas", "com.xiaoliya.spatools.mpegh-queue-item"),
                                          (.audioVivid, "transfer.av3a", "com.xiaoliya.spatools.vivid-queue-item")] {
            let decoder = RADecoderModel(format: format)
            let source = root.appendingPathComponent(filename)
            decoder.addDroppedURL(source)
            try await wait("Spatial decoder import timeout") { !decoder.isImporting }
            guard let item = decoder.renderableJobs.first else { throw CocoaError(.fileReadUnknown) }
            let provider = DecodeQueueReordering.dragProvider(itemID: item.id, url: item.inputURL, typeIdentifier: type)
            let transferred = await withCheckedContinuation { (continuation: CheckedContinuation<URL?, Never>) in
                _ = provider.loadObject(ofClass: URL.self) { url, _ in continuation.resume(returning: url) }
            }
            guard let transferred else { throw CocoaError(.fileReadUnknown) }
            player.addFiles([transferred])
            try await wait("Spatial queue transfer did not play: \(player.status)") {
                !player.isImporting && player.playing && !player.isDecoding && player.elapsed > 0.05
            }
            try require(player.files == [source] && (format == .audioVivid ? player.isAudioVivid : player.isMPEGH),
                        "Spatial queue transfer selected the wrong playback engine")
            decoder.clearQueue()
            try require(player.files == [source] && player.playing, "Clearing spatial decode queue changed playlist")
            player.clearPlaylist()
            print("PASS \(format.title) queue file-URL transfer → actual native playback; clearing queue preserves playlist")
        }
    }

    static func main() {
        NSApplication.shared.setActivationPolicy(.prohibited)
        Task { @MainActor in
            do { try await run(); exit(0) }
            catch { print("FAIL \(error.localizedDescription)"); exit(1) }
        }
        NSApplication.shared.run()
    }
}
