import AppKit
import AVFoundation
import SwiftUI

enum WorkspaceToolbar {
    static let height: CGFloat = 36
    static let top: CGFloat = 9
    static let spacing: CGFloat = 8
    static let collapsedInset: CGFloat = 114
}

struct DecodeQueueButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
    }
}

struct ListeningRoomView: View {
    let active: Bool
    var body: some View { EmptyView() }
}

private final class MultichannelTestStream: @unchecked Sendable {
    private let lock = NSLock()
    private var remaining: Int
    private var generatedFrames = 0

    init(frames: Int) { remaining = frames }

    var remainingFrames: Int { lock.withLock { remaining } }

    func render(_ capacity: Int, into buffers: UnsafeMutableAudioBufferListPointer) -> Int {
        lock.withLock {
            let frames = min(capacity, remaining)
            for buffer in buffers {
                guard let data = buffer.mData?.assumingMemoryBound(to: Float.self) else { continue }
                for frame in 0..<frames {
                    let phase = Double(generatedFrames + frame) * 2 * .pi * 440 / 48_000
                    data[frame] = Float(sin(phase)) * 0.1
                }
            }
            generatedFrames += frames
            remaining -= frames
            return frames
        }
    }
}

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
        let expectedGain = Float(pow(10.0, 13.0 / 20.0))
        try require(abs(PlaybackAudioOutput.systemMultichannelGain - expectedGain) < 0.0001,
                    "System multichannel output gain is not +13 dB")
        print("PASS system multichannel output gain is +13 dB")
        for layout in RenderLayout.menuOptions where layout.channels > 2 {
            guard let format = SystemMultichannelPlayback.makeFormat(layout, rate: 48_000) else {
                throw NSError(domain: "ChannelAudio", code: 2,
                              userInfo: [NSLocalizedDescriptionKey: "System spatial renderer rejected \(layout.name)"])
            }
            try require(format.channelCount == layout.channels, "System layout channel count changed")
            let packed = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000,
                                       interleaved: true, channelLayout: format.channelLayout!)
            let input = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 2)!
            let output = AVAudioPCMBuffer(pcmFormat: packed, frameCapacity: 2)!
            input.frameLength = 2
            for channel in 0..<layout.channels {
                input.floatChannelData![channel][0] = Float(channel + 1) / 32
                input.floatChannelData![channel][1] = -Float(channel + 1) / 32
            }
            let packet = try SystemMultichannelPlayback.makePacket(from: input, into: output, frames: 2, at: .zero)
            let block = CMSampleBufferGetDataBuffer(packet)!
            var samples = [Float](repeating: 0, count: layout.channels * 2)
            let status = samples.withUnsafeMutableBytes {
                CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: $0.count, destination: $0.baseAddress!)
            }
            let expected = (1...layout.channels).map { Float($0) / 32 }
            try require(status == noErr && samples == expected + expected.map { -$0 },
                        "\(layout.name): system packet changed PCM samples or speaker order")
            let packetDuration = CMTimeGetSeconds(CMSampleBufferGetDuration(packet))
            try require(abs(packetDuration - 2.0 / 48_000) < 0.0000001,
                        "\(layout.name): system packet duration does not match its PCM frame count")

            if layout.name == "9.1.6" {
                let ring = PlaybackPCM(names: layout.exportChannelNames)
                let warmFrames = 95_997
                var warm = [Float](repeating: 0, count: warmFrames * layout.channels)
                for frame in 0..<warmFrames {
                    for channel in 0..<layout.channels {
                        warm[frame * layout.channels + channel] = Float(channel + 1) / 128
                            + Float(frame % 17) / 4096
                    }
                }
                try require(ring.push(warm), "9.1.6: could not prime the multichannel ring")
                let ringOutput = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 2_048)!
                let identity = Array(0..<layout.channels)
                var consumed = 0
                while consumed < warmFrames {
                    let count = min(Int(ringOutput.frameCapacity), warmFrames - consumed)
                    let rendered = ring.renderMultichannel(
                        count, UnsafeMutableAudioBufferListPointer(ringOutput.mutableAudioBufferList), map: identity
                    )
                    try require(rendered == count, "9.1.6: multichannel ring lost warm-up samples")
                    consumed += rendered
                }
                let wrapFrames = 8
                var tail = [Float](repeating: 0, count: wrapFrames * layout.channels)
                for frame in 0..<wrapFrames {
                    for channel in 0..<layout.channels {
                        tail[frame * layout.channels + channel] = Float(channel + 1) / 64
                            + Float(frame) / 512
                    }
                }
                try require(ring.push(tail), "9.1.6: could not queue the wrapped samples")
                let wrapped = ring.renderMultichannel(
                    wrapFrames, UnsafeMutableAudioBufferListPointer(ringOutput.mutableAudioBufferList), map: identity
                )
                try require(wrapped == wrapFrames, "9.1.6: multichannel ring stopped at its wrap boundary")
                for frame in 0..<wrapFrames {
                    for channel in 0..<layout.channels {
                        let expected = tail[frame * layout.channels + channel]
                        let actual = ringOutput.floatChannelData![channel][frame]
                        try require(actual == expected,
                                    "9.1.6: channel \(channel + 1) changed while reading across the ring boundary")
                    }
                }
                print("PASS 9.1.6 multichannel PCM preserves all channels across the ring boundary")

                let gainPCM = PlaybackPCM(names: layout.exportChannelNames)
                gainPCM.outputGain = expectedGain
                let quiet = [Float](repeating: 0.1, count: layout.channels)
                try require(gainPCM.push(quiet), "9.1.6: could not queue gain verification samples")
                let quietRendered = gainPCM.renderMultichannel(
                    1, UnsafeMutableAudioBufferListPointer(ringOutput.mutableAudioBufferList), map: identity
                )
                let expectedQuiet = 0.1 * expectedGain
                try require(quietRendered == 1 && abs(ringOutput.floatChannelData![0][0] - expectedQuiet) < 0.0001,
                            "9.1.6: +13 dB gain was not applied to the system PCM output")
                let loud = [Float](repeating: 0.5, count: layout.channels)
                try require(gainPCM.push(loud), "9.1.6: could not queue limiter verification samples")
                let loudRendered = gainPCM.renderMultichannel(
                    1, UnsafeMutableAudioBufferListPointer(ringOutput.mutableAudioBufferList), map: identity
                )
                let limited = ringOutput.floatChannelData![0][0]
                try require(loudRendered == 1 && limited > 0.95 && limited < 1,
                            "9.1.6: +13 dB output must use the soft limiter instead of clipping")
                print("PASS 9.1.6 system output applies +13 dB with soft limiting")

                guard let systemOutput = SystemMultichannelPlayback(layout: layout, rate: 48_000) else {
                    throw NSError(domain: "ChannelAudio", code: 3,
                                  userInfo: [NSLocalizedDescriptionKey: "Apple system spatial renderer did not initialize for 9.1.6"])
                }
                let targetFrames: Int64 = 96_000
                let stream = MultichannelTestStream(frames: Int(targetFrames))
                let render: @Sendable (Int, UnsafeMutableAudioBufferListPointer) -> Int = stream.render
                let deadline = Date().addingTimeInterval(12)
                var didVerifyPauseResume = false
                while systemOutput.playedFrames < targetFrames && Date() < deadline {
                    try systemOutput.update(paused: false, render: render)
                    if !didVerifyPauseResume, systemOutput.playedFrames > 2_000, stream.remainingFrames > 0 {
                        systemOutput.pause()
                        let pausedAt = systemOutput.playedFrames
                        try await Task.sleep(for: .milliseconds(80))
                        try require(systemOutput.playedFrames == pausedAt,
                                    "9.1.6: renderer consumed PCM while paused")
                        try systemOutput.update(paused: false, render: render)
                        try await Task.sleep(for: .milliseconds(100))
                        try require(systemOutput.playedFrames > pausedAt,
                                    "9.1.6: system renderer did not resume from the retained PCM position")
                        didVerifyPauseResume = true
                    }
                    try await Task.sleep(for: .milliseconds(12))
                }
                let playedFrames = systemOutput.playedFrames
                let resumeDetails = "resumed=\(didVerifyPauseResume), played=\(playedFrames)/\(targetFrames), remaining=\(stream.remainingFrames)"
                systemOutput.pause()
                try await Task.sleep(for: .milliseconds(35))
                try require(didVerifyPauseResume && playedFrames == targetFrames && stream.remainingFrames == 0
                            && systemOutput.playedFrames == playedFrames,
                            "9.1.6: renderer or pause/resume transport stopped before the 2 s stream completed (\(resumeDetails))")
                print("PASS 9.1.6 Apple system renderer streamed 2 s of non-silent PCM and resumed from the retained position")
                systemOutput.stop()
            }
        }
        for layout in RASpeakerLayout.all where layout.channelLabels.count > 2 {
            guard let format = SystemMultichannelPlayback.makeFormat(layout.playbackLayout, rate: 48_000) else {
                throw NSError(domain: "ChannelAudio", code: 3,
                              userInfo: [NSLocalizedDescriptionKey: "System spatial renderer rejected MPEG-H \(layout.title)"])
            }
            try require(format.channelCount == layout.channelLabels.count,
                        "MPEG-H \(layout.title): system layout channel count changed")
        }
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
        try require(PlaybackOutputMode.systemMultichannel.route(supportsPassthrough: false, objectInput: false) == .speakerLayout,
                    "System multichannel mode did not route the speaker bed")
        try require(PlaybackOutputMode.systemMultichannel.route(supportsPassthrough: false, objectInput: true) == .admBWF,
                    "Object monitor mode did not retain the binaural route")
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
        try require(player.supportsOutputMode(.systemMultichannel) && !player.supportsOutputMode(.atmosPassthrough),
                    "A multichannel PCM source must expose system multichannel while keeping Atmos passthrough disabled")
        player.layout = RenderLayout.supported.last!
        try require(player.names == cases[8].1 && player.availableSpeakerLayouts == [player.meterLayout], "Target selection remapped source")
        player.switchOutput(to: .speakerLayout)
        player.play(initiallyPaused: true)
        try await wait("Playback failed: \(player.status)") { !player.isDecoding }
        try require(player.playing && player.paused && player.levels.count == 8 && player.objectMonitor.positions.isEmpty, player.status)
        try require(player.outputMode == .systemMultichannel && player.outputLayoutNote.contains("系统空间音频"),
                    "Speaker channel playback did not enter Apple's system spatial-audio renderer")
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
        player.defaultAudioOutput = .binaural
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
        try require(player.files == [alac] && player.isChannelAudio && player.names == ["L", "R"] &&
                    player.status.contains("ALAC · 系统解码") && player.outputLog.text.contains("系统播放器已就绪"),
                    "Queue ALAC did not use system decoding for L/R playback")
        queue.clearQueue()
        try require(player.files == [alac] && player.playing && FileManager.default.fileExists(atPath: alac.path),
                    "Clearing processing queue altered playback or source audio")
        player.clearPlaylist()
        print("PASS queue ALAC file-URL transfer → system-decoded L/R playback; clearing queue preserves playlist and source")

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
            if format == .mpegH || !player.audioVividHasObjects {
                try require(player.supportsOutputMode(.systemMultichannel),
                            "(format.title): channel-based output did not expose system multichannel")
            }
            decoder.clearQueue()
            try require(player.files == [source] && player.playing, "Clearing spatial decode queue changed playlist")
            player.clearPlaylist()
            print("PASS \(format.title) queue file-URL transfer → actual native playback; clearing queue preserves playlist")
        }
    }

    @MainActor static func runTrueHD() async throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
        let resources = Bundle.main.resourceURL!
        for (name, layoutName, track) in [("objects.m2ts", "7.1.4", 1), ("objects.mlp", "7.1.4", 0), ("cbi.thd", "7.1", 0)] {
            let file = root.appendingPathComponent(name)
            let metadata = await PlaybackMetadataReader.read(file, resources: resources)
            let expectedFormat = name == "cbi.thd" ? TrueHDInput.cbiFormat : TrueHDInput.atmosFormat
            try require(metadata.audioFormat == expectedFormat && metadata.audioTrackIndex == track &&
                        metadata.channelAudioInfo == nil, "Incorrect TrueHD Atmos classification for \(name)")
            let layout = RenderLayout.supported.first { $0.name == layoutName }!
            let session = PlaybackDecodeSession(file: file, decoder: .dolbyTrueHD, layout: layout,
                duration: metadata.duration, resources: resources, trueHDAtmos: true, audioTrackIndex: metadata.audioTrackIndex)
            defer { session.cancel() }
            session.requestPlayback(until: .infinity)
            try await wait("TrueHD playback decode timeout: \(name)") { session.snapshot.finished }
            try require(session.snapshot.error == nil && !session.isIntegerPCM && session.snapshot.rate == 48_000,
                        "Playback did not decode Float32 TrueHD Atmos: \(session.snapshot.error ?? name)")
            let pcm = try Data(contentsOf: session.pcmURL)
            let reference = try Data(contentsOf: file.appendingPathExtension("pcm"))
            try require(!pcm.isEmpty && pcm.count == Int(session.snapshot.frames) * layout.channels * 4 &&
                        pcm == reference.dropFirst(8), "Playback PCM differs from the direct decode: \(name)")
            let bytesPerFrame = layout.channels * MemoryLayout<Float>.size
            let frameCount = Int(session.snapshot.frames)
            let seekFrame = frameCount / 2
            let windowFrames = min(256, frameCount - seekFrame)
            try require(seekFrame > 0 && windowFrames > 0, "TrueHD seek fixture is too short")
            let start = Double(seekFrame) / session.snapshot.rate
            let seekSession = PlaybackDecodeSession(file: file, decoder: .dolbyTrueHD, layout: layout,
                duration: metadata.duration, resources: resources, startSeconds: start, trueHDAtmos: true,
                audioTrackIndex: metadata.audioTrackIndex)
            defer { seekSession.cancel() }
            // TrueHD retains decoder history from the beginning. The player
            // requests a decoded window and reads at the target PCM offset.
            seekSession.requestPlayback(until: Double(seekFrame + windowFrames + 1) / session.snapshot.rate)
            try await wait("TrueHD seek window timeout: \(name)") {
                let state = seekSession.snapshot
                return state.finished || state.frames >= Int64(seekFrame + windowFrames)
            }
            let seekState = seekSession.snapshot
            try require(seekState.error == nil && seekState.origin == 0 &&
                        seekState.frames >= Int64(seekFrame + windowFrames), "TrueHD seek PCM window unavailable")
            let seekReader = try FileHandle(forReadingFrom: seekSession.pcmURL)
            defer { try? seekReader.close() }
            let offset = seekFrame * bytesPerFrame
            let bytes = windowFrames * bytesPerFrame
            try seekReader.seek(toOffset: UInt64(offset))
            let seekPCM = try seekReader.read(upToCount: bytes)
            try require(seekPCM == pcm.subdata(in: offset..<(offset + bytes)), "TrueHD seek window differs: \(name)")
        }
        let dvdAudio = root.appendingPathComponent("dvd-audio.mlp")
        let dvdAudioMetadata = await PlaybackMetadataReader.read(dvdAudio, resources: resources)
        try require(dvdAudioMetadata.audioFormat == "MLP", "DVD-Audio MLP was mistaken for TrueHD")
        let plainFile = root.appendingPathComponent("plain.mlp")
        let plainMetadata = await PlaybackMetadataReader.read(plainFile, resources: resources)
        guard let source = plainMetadata.channelAudioInfo else { throw CocoaError(.fileReadCorruptFile) }
        try require(plainMetadata.audioFormat == "Dolby TrueHD" && source.sampleRate == 96_000 &&
                    source.channels == 2, "Ordinary TrueHD lost its source format")
        let plain = PlaybackDecodeSession(file: plainFile, decoder: .dolbyTrueHD, layout: source.layout,
            duration: plainMetadata.duration, resources: resources, channelAudioInfo: source,
            audioTrackIndex: plainMetadata.audioTrackIndex)
        defer { plain.cancel() }
        plain.requestPlayback(until: .infinity)
        try await wait("Ordinary TrueHD playback decode timeout") { plain.snapshot.finished }
        let pcm = try Data(contentsOf: plain.pcmURL)
        let reference = try Data(contentsOf: root.appendingPathComponent("plain.pcm"))
        try require(plain.snapshot.error == nil && plain.snapshot.rate == 96_000 &&
                    !pcm.isEmpty && pcm == reference, "Ordinary TrueHD playback PCM differs from source decode")
        let player = PlaybackModel()
        player.volume = 0
        defer { player.clearPlaylist() }
        let rawAtmos = root.appendingPathComponent("objects.mlp")
        player.addFiles([rawAtmos])
        try await wait("TrueHD MLP drop import timed out") { !player.isImporting && !player.isClassifyingInput }
        try require(player.files == [rawAtmos.standardizedFileURL] && player.isTrueHDInput,
                    "TrueHD MLP drop was rejected or misclassified")
        player.stop()
        player.select(rawAtmos, autoplay: false)
        try await wait("TrueHD multichannel classification timed out") { !player.isClassifyingInput }
        try require(player.isTrueHDAtmos && player.layout.name == "9.1.6"
                    && player.supportsOutputMode(.systemMultichannel)
                    && !player.supportsOutputMode(.atmosPassthrough),
                    "TrueHD Atmos 9.1.6 must expose decoded system multichannel output")
        player.outputMode = .systemMultichannel
        try require(player.outputMode == .systemMultichannel,
                    "TrueHD Atmos 9.1.6 did not retain the system multichannel selection")
        player.addFiles([root])
        try await wait("TrueHD directory import timed out") { !player.isImporting }
        try require(player.files.contains(root.appendingPathComponent("cbi.thd").standardizedFileURL) &&
                    player.files.contains(plainFile.standardizedFileURL),
                    "Directory import skipped TrueHD raw streams")
        let cbi = root.appendingPathComponent("cbi.thd").standardizedFileURL
        player.select(cbi, autoplay: false)
        try await wait("TrueHD CBI classification timed out") { !player.isClassifyingInput }
        try require(player.isTrueHDCBI && player.trackPages == [.meters] && player.layout.name == "7.1",
                    "TrueHD CBI did not select the speaker monitor and default 7.1")
        for (layout, count) in [("7.1", 8), ("5.1", 6), ("3.1", 4), ("2.0", 2), ("7.1.4", 12)] {
            guard let selected = player.availableSpeakerLayouts.first(where: { $0.name == layout }) else {
                throw CocoaError(.featureUnsupported)
            }
            player.stop()
            player.layout = selected
            player.play(from: 0)
            try await wait("TrueHD CBI playback did not advance for \(layout)") {
                player.playing && player.clock.elapsed > 0.05 &&
                player.levels.count == count && player.levels.contains { $0 > 0 }
            }
        }
        print("PASS TrueHD CBI speaker routing, default 7.1 and all five playback layouts")
        print("PASS direct drop and directory import of TrueHD raw streams")
        print("PASS ordinary TrueHD playback preserves 96 kHz stereo PCM")
        print("PASS TrueHD Atmos playback sessions, track selection and sample-exact Float32 seek windows")
    }

    @MainActor static func runTrueHDMonitoring() async throws {
        let file = URL(fileURLWithPath: CommandLine.arguments[2]).standardizedFileURL
        let player = PlaybackModel()
        player.volume = 0
        defer { player.clearPlaylist() }
        player.addFiles([file])
        try await wait("TrueHD monitoring import timed out") {
            player.file == file && !player.isImporting && !player.isClassifyingInput
        }
        try require(player.isTrueHDAtmos, "Monitoring fixture is not TrueHD Atmos")
        await player.prepareTrueHDMeterWaveforms()
        let captureStart = ProcessInfo.processInfo.systemUptime
        await player.loadTrueHDSpatialCapture()
        let captureTime = ProcessInfo.processInfo.systemUptime - captureStart
        guard let capture = player.trueHDSpatialCapture, let session = player.meterWaveformSession else {
            throw CocoaError(.fileReadCorruptFile)
        }
        try require(player.duration > 0 && capture.elements.names.count == capture.tracks.count &&
                    capture.elements.names.count == 12,
                    "TrueHD element rows must follow this fixture's 12 OAMD identities")
        let preview = try TrueHDSpatialCapture.read(file: file, track: player.classifiedAudioTrackIndex,
                                                     resources: Bundle.main.resourceURL!, duration: 15)
        try require(preview.elements.overview.duration > 0 && preview.elements.overview.duration <= 15 &&
                    preview.elements.names.count == capture.elements.names.count,
                    "TrueHD object preview exceeded its 15-second priority window or lost the file's OAMD count")
        let paddedPCM = CorePCMFile()
        let sourceSamples = (1...32).map { Int32($0 * 16_777_216) }
        try sourceSamples.withUnsafeBytes { try Data($0).write(to: paddedPCM.url) }
        let thirteenChannels = try CoreMeterSamples.readTrueHDElements(paddedPCM.url, channelCount: 13)
        let compactedPCM = try Data(contentsOf: thirteenChannels.pcm.url)
        let compactedSamples = compactedPCM.withUnsafeBytes { $0.bindMemory(to: Float.self) }
        try require(thirteenChannels.names.count == 13 && compactedSamples.count == 26 &&
                    abs(compactedSamples[12] - Float(13 * 16_777_216) / 2_147_483_648) < 0.000001 &&
                    abs(compactedSamples[13] - Float(17 * 16_777_216) / 2_147_483_648) < 0.000001,
                    "TrueHD element PCM was not compacted to the metadata channel count")
        try require(capture.tracks.contains { !$0.blocks.isEmpty } &&
                    capture.elements.peaks.contains { $0.contains { $0 > 0 } },
                    "TrueHD projections or element levels missing")
        let headphoneFile = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString).appendingPathExtension("caf")
        defer { try? FileManager.default.removeItem(at: headphoneFile) }
        try TrueHDHeadphoneRenderer.render(capture, to: headphoneFile)
        let headphones = try AVAudioFile(forReading: headphoneFile)
        try require(headphones.processingFormat.channelCount == 2 &&
                    abs(Double(headphones.length) / capture.elements.sampleRate - capture.elements.overview.duration) < 0.02,
                    "TrueHD headphone render lost channels or frames")
        let stereo = AVAudioPCMBuffer(pcmFormat: headphones.processingFormat, frameCapacity: 4096)!
        try headphones.read(into: stereo)
        let channels = stereo.floatChannelData!
        try require((0..<Int(stereo.frameLength)).contains { abs(channels[0][$0] - channels[1][$0]) > 0.00001 },
                    "TrueHD headphone render has no spatial stereo signal")
        let lfe = 0
        try require(capture.lfeSlots == [lfe],
                    "The TrueHD object fixture must identify element channel 1 as LFE")
        try require(capture.elementName(at: lfe) == "LFE" &&
                    capture.position(at: 0, slot: lfe) == nil,
                    "TrueHD LFE must have a track label and no projection")
        let bassPCM = CorePCMFile()
        var bassFrames = Array(repeating: Float(0), count: 1024 * capture.elements.names.count)
        for frame in 0..<1024 { bassFrames[frame * capture.elements.names.count + lfe] = 0.125 }
        try bassFrames.withUnsafeBytes { try Data($0).write(to: bassPCM.url) }
        let bassSamples = CoreMeterSamples(pcm: bassPCM, sampleRate: capture.elements.sampleRate,
            names: capture.elements.names, interval: capture.elements.interval, peaks: [],
            overview: capture.elements.overview)
        let bassCapture = TrueHDSpatialCapture(elements: bassSamples, tracks: capture.tracks,
                                               lfeSlots: capture.lfeSlots)
        let bassFile = headphoneFile.deletingPathExtension().appendingPathExtension("bass.caf")
        defer { try? FileManager.default.removeItem(at: bassFile) }
        try TrueHDHeadphoneRenderer.render(bassCapture, to: bassFile)
        let bass = try AVAudioFile(forReading: bassFile)
        try bass.read(into: stereo)
        try require(stereo.frameLength == 1024 && (0..<1024).allSatisfy {
            channels[0][$0] == 0.0625 && channels[1][$0] == 0.0625
        }, "TrueHD headphone LFE was missing, unbalanced or shifted")
        let names = player.meterNames(for360RA: false)
        let reader = MeterPCMReader()
        guard let waveform = try await reader.advance(session, duration: player.duration, names: names) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        try require(waveform.peaks.count == names.count && waveform.peaks.contains { $0.contains { $0 > 0 } },
                    "TrueHD speaker waveform missing")
        for (layout, names) in [
            ("2.0", ["L", "R"]),
            ("5.1", ["L", "R", "C", "LFE", "Ls", "Rs"]),
            ("7.1", ["L", "R", "C", "LFE", "Ls", "Rs", "Lrs", "Rrs"])
        ] {
            player.trueHDCompatibilityLayout = layout
            let compatibility = try await player.loadCore(file: file, presentation: nil)
            try require(compatibility.names == names && compatibility.overview.duration > 0 &&
                        compatibility.peaks.contains { $0.contains { $0 > 0 } },
                        "TrueHD compatibility presentation missing or mislabeled: \(layout)")
        }
        let objectID = capture.tracks[1].id
        player.toggleTrueHDMonitorSolo(objectID)
        try require(player.trueHDElementSolo == [1] && player.trueHDMonitorSoloIDs == [objectID],
                    "TrueHD monitor solo did not select the element")
        let monitorFrame = player.trueHDMonitorFrame()
        try require(monitorFrame.contains { $0.id == objectID && !$0.bedMuted } &&
                    monitorFrame.filter { $0.id != objectID }.allSatisfy { $0.bedMuted && $0.level == 0 },
                    "TrueHD monitor did not reflect the element solo mask")
        try require(monitorFrame.allSatisfy { !capture.lfeSlots.contains($0.ordinal - 1) },
                    "TrueHD monitor displayed an LFE position")
        player.toggleTrueHDElement(1, solo: false)
        try require(player.trueHDElementMuted == [1] && player.trueHDElementSolo.isEmpty,
                    "TrueHD mute did not select the element")
        player.seek(to: min(0.2, player.duration / 2))
        try require(player.clock.elapsed > 0 && !player.trueHDMonitorFrame().isEmpty,
                    "TrueHD playhead or object timeline did not follow seek")
        let start = player.clock.elapsed
        if !player.playing { player.play(from: start, preservingObjects: true) }
        try await wait("TrueHD element monitoring did not advance the playhead") {
            player.playing && player.clock.elapsed > start + 0.05
        }
        player.toggleTrueHDElement(1, solo: false)
        player.stop(preservingObjects: true)
        player.trueHDHeadphoneOutput = true
        let headphoneStart = ProcessInfo.processInfo.systemUptime
        player.play(from: 0)
        try await wait("TrueHD headphone playback did not advance") {
            player.playing && !player.isDecoding && player.clock.elapsed > 0.05
        }
        let startupTime = ProcessInfo.processInfo.systemUptime - headphoneStart
        let playbackWindow = min(2, player.duration / 2)
        let playbackCheckStart = ProcessInfo.processInfo.systemUptime
        try await wait("TrueHD headphone stream stalled") {
            player.playing && player.clock.elapsed >= playbackWindow
        }
        try require(ProcessInfo.processInfo.systemUptime - playbackCheckStart < playbackWindow + 0.35,
                    "TrueHD headphone playhead advanced slower than real time")
        player.pause()
        let seekTarget = player.duration * 0.8
        player.seek(to: seekTarget)
        try await wait("TrueHD headphone paused seek did not render") {
            player.playing && player.paused && !player.isDecoding
        }
        try require(abs(player.clock.elapsed - seekTarget) < 0.03, "TrueHD headphone seek moved the paused playhead")
        player.pause()
        try await wait("TrueHD headphone playback did not resume after seek") {
            player.playing && player.clock.elapsed > seekTarget + 0.05
        }
        print(String(format: "TrueHD %.2f s: element capture %.3f s, warm headphone playback %.3f s to 50 ms playhead",
                     player.duration, captureTime, startupTime))
        print("PASS TrueHD bare-stream duration, elements, OAMD positions, M/S, speaker waveform and streaming headphone playback")
    }

    static func main() {
        NSApplication.shared.setActivationPolicy(.prohibited)
        Task { @MainActor in
            do {
                if CommandLine.arguments.dropFirst().first == "--truehd" { try await runTrueHD() }
                else if CommandLine.arguments.dropFirst().first == "--truehd-monitoring" { try await runTrueHDMonitoring() }
                else { try await run() }
                exit(0)
            }
            catch { print("FAIL \(error.localizedDescription)"); exit(1) }
        }
        NSApplication.shared.run()
    }
}
