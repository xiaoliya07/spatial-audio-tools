import AppKit
import AVFoundation
import Foundation

@main struct AudioVividIntegrationSmoke {
    static func require(_ condition: Bool, _ message: String) throws {
        if !condition { throw NSError(domain: "AudioVividTest", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
    }
    @MainActor static func wait(timeout: TimeInterval = 45, _ condition: () -> Bool, line: Int = #line) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            try require(Date() < deadline, "Audio Vivid operation timed out at line \(line)")
            try await Task.sleep(for: .milliseconds(10))
        }
    }
    static func main() {
        NSApplication.shared.setActivationPolicy(.prohibited)
        Task { @MainActor in
            do { try await run(); print("PASS Audio Vivid import/metadata, streaming, pause, seek, layouts, M/S, WAV/split export, cancellation and decode failure"); exit(0) }
            catch { print("FAIL \(error.localizedDescription)"); exit(1) }
        }
        NSApplication.shared.run()
    }

    static func transport(_ raw: Data) -> Data {
        var output = Data(), cc = 0
        for frame in stride(from: 0, to: raw.count, by: 1536) {
            let body = raw[frame..<min(frame + 1536, raw.count)]
            let length = body.count + 3
            let pes = Data([0, 0, 1, 0xbd, UInt8(length >> 8), UInt8(length & 255), 0x80, 0, 0]) + body
            for start in stride(from: 0, to: pes.count, by: 184) {
                let block = pes[start..<min(start + 184, pes.count)]
                output.append(contentsOf: [0x47, start == 0 ? 0x41 : 0x01, 0x01, UInt8((block.count == 184 ? 0x10 : 0x30) | cc)])
                if block.count < 184 {
                    output.append(UInt8(183 - block.count))
                    if block.count < 183 { output.append(0); output.append(Data(repeating: 0xff, count: 182 - block.count)) }
                }
                output.append(block); cc = (cc + 1) & 15
            }
        }
        return output
    }

    static func wavePCM(_ url: URL) throws -> [Float] {
        let data = try Data(contentsOf: url)
        var cursor = 12
        while cursor + 8 <= data.count {
            let size = data.withUnsafeBytes { Int(UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: cursor + 4, as: UInt32.self))) }
            if data[cursor..<cursor + 4].elementsEqual("data".utf8) {
                try require(cursor + 8 + size <= data.count && size % 4 == 0, "Truncated float WAV")
                return data[(cursor + 8)..<(cursor + 8 + size)].withUnsafeBytes { bytes in
                    (0..<(size / 4)).map { Float(bitPattern: UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: $0 * 4, as: UInt32.self))) }
                }
            }
            cursor += 8 + size + (size & 1)
        }
        throw CocoaError(.fileReadCorruptFile)
    }

    // Bounded reads also exercise Core Audio's 64-bit seek past the RIFF limit.
    static func readFrames(_ file: AVAudioFile, at position: AVAudioFramePosition, count: AVAudioFrameCount) throws -> [[Float]] {
        let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: count)!
        file.framePosition = position
        var values = Array(repeating: [Float](), count: Int(file.processingFormat.channelCount))
        while values[0].count < Int(count) {
            try file.read(into: buffer, frameCount: count - AVAudioFrameCount(values[0].count))
            try require(buffer.frameLength > 0, "Unexpected end of WAV at \(file.framePosition)")
            for channel in values.indices {
                values[channel].append(contentsOf: UnsafeBufferPointer(start: buffer.floatChannelData![channel], count: Int(buffer.frameLength)))
            }
        }
        return values
    }

    @MainActor static func largeFileExport(raw: Data, work: URL) async throws {
        let input = work.appendingPathComponent("over-4GiB.av3a")
        let repeats = 2232
        let expectedFrames = AVAudioFramePosition(repeats * 48128)
        try require(expectedFrames * 40 > Int64(UInt32.max), "Fixture does not cross 4 GiB")
        FileManager.default.createFile(atPath: input.path, contents: nil)
        let writer = try FileHandle(forWritingTo: input)
        for _ in 0..<repeats { try writer.write(contentsOf: raw) }
        try writer.close()
        let model = RADecoderModel(format: .audioVivid)
        model.exportLocation = .custom; model.customFolder = work
        model.exportLayouts = [.multichannel, .splitChannels]
        model.addDroppedURL(input)
        try await wait { model.jobs.count == 1 }
        model.speakerLayout = model.availableLayouts.first { $0.title == "5.1.4" }!
        let start = Date()
        print("Starting real >4 GiB decode/export: \(expectedFrames) PCM frames; \(work.path)"); fflush(stdout)
        model.startBatch()
        try await wait(timeout: 1800) { !model.isProcessing }
        model.outputLog.flush()
        try require(model.completedCount == 1, "Large export failed: \(model.jobs.map { $0.detail ?? $0.state.title })\n\(model.outputLog.text.suffix(4000))")
        try require(model.outputLog.text.contains("WAV finalized container=RF64"), "Large native output was not RF64")
        let outputs = model.jobs[0].outputURLs
        let multiURL = outputs.first { $0.pathExtension == "wav" }!
        let handle = try FileHandle(forReadingFrom: multiURL)
        let magic = try handle.read(upToCount: 4); try handle.close()
        try require(magic == Data("RF64".utf8), "Large final multichannel output was not RF64")
        let multi = try AVAudioFile(forReading: multiURL, commonFormat: .pcmFormatFloat32, interleaved: false)
        try require(multi.length == expectedFrames && multi.fileFormat.channelCount == 10, "Large multichannel output was truncated")
        let directory = outputs.first { $0.pathExtension != "wav" }!
        let monoURLs = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil).sorted { $0.path < $1.path }
        try require(monoURLs.count == 10, "Missing large split outputs")
        let mono = try monoURLs.map { try AVAudioFile(forReading: $0, commonFormat: .pcmFormatFloat32, interleaved: false) }
        try require(mono.allSatisfy { $0.length == expectedFrames && $0.fileFormat.channelCount == 1 }, "Truncated large mono output")
        let boundary = AVAudioFramePosition(UInt64(UInt32.max) / 40)
        for position in [0, boundary - 512, expectedFrames - 1024] {
            let values = try readFrames(multi, at: position, count: 1024)
            try require(values.allSatisfy { $0.contains { $0 != 0 } }, "Silent large output at \(position)")
            for channel in 0..<10 {
                try require(try readFrames(mono[channel], at: position, count: 1024)[0] == values[channel], "Large mono channel \(channel) differs at \(position)")
            }
        }
        var position: AVAudioFramePosition = 0
        while position < expectedFrames {
            let count = AVAudioFrameCount(min(65536, expectedFrames - position))
            let values = try readFrames(multi, at: position, count: count)
            for channel in 0..<10 {
                try require(try readFrames(mono[channel], at: position, count: count)[0] == values[channel], "Large mono samples differ: channel \(channel), frame \(position)")
            }
            position += AVAudioFramePosition(count)
        }
        let remaining = try FileManager.default.contentsOfDirectory(at: work, includingPropertiesForKeys: nil)
        try require(!remaining.contains { $0.lastPathComponent.contains("working") }, "Large intermediate was not cleaned")
        print("PASS real RF64 multi + 10 mono exports: \(expectedFrames) frames, \(expectedFrames * 40) PCM bytes; full sample equality plus start/boundary/end seeks; \(Date().timeIntervalSince(start)) s"); fflush(stdout)
    }

    @MainActor static func run() async throws {
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("VividSmoke-\(UUID())")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { if ProcessInfo.processInfo.environment["VIVID_KEEP_TEST_OUTPUTS"] == nil { try? FileManager.default.removeItem(at: work) } }
        print("Audio Vivid test work: \(work.path)")
        let raw = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))
        if ProcessInfo.processInfo.environment["VIVID_TEST_LARGE_FILES"] == "1" {
            try await largeFileExport(raw: raw, work: work)
            return
        }
        let short = work.appendingPathComponent("speakers.av3a"), ts = work.appendingPathComponent("speakers.ts")
        let long = work.appendingPathComponent("long.av3a"), renamed = work.appendingPathComponent("audio.data")
        try raw.write(to: short); try transport(raw).write(to: ts); try raw.write(to: renamed)
        try Data((0..<60).flatMap { _ in raw }).write(to: long)
        for url in [short, ts, renamed] {
            try require(AudioVividDecoder.isCandidate(url), "Content detection failed for \(url)")
            let info = await PlaybackMetadataReader.read(url)
            try require(info.audioFormat == "Audio Vivid" && abs(info.duration - 48128.0/48000) < 1e-8, "Metadata/duration incorrect")
        }
        print("PASS raw/TS/renamed format and duration metadata"); fflush(stdout)
        let target = RenderLayout.supported.first { $0.name == "5.1.4" }!
        let streamingLog = DecoderOutputLog()
        let session = PlaybackDecodeSession(file: long, decoder: .dolbyReferencePlayer, layout: target,
            duration: 0, resources: Bundle.main.resourceURL!, isAudioVivid: true, onLog: { text, level in
                Task { @MainActor in streamingLog.append(text, module: "Vivid stream", level: level) }
            })
        defer { session.cancel() }
        session.requestPlayback(until: 0.1)
        try await wait { session.snapshot.frames > 0 || session.snapshot.error != nil }
        try require(session.snapshot.error == nil && !session.isIntegerPCM && !session.snapshot.finished, session.snapshot.error ?? "Expected early F32 stream")
        try await wait { streamingLog.text.contains("source rate=48000 channels=10") && streamingLog.text.contains("PCM header rate=48000 channels=10") }
        try require(!session.snapshot.finished, "Playback log was buffered until the whole song finished")
        session.cancel()
        try await wait { session.snapshot.finished }
        try await wait { streamingLog.text.contains("解码已取消") }

        print("PASS early streaming prefix and native cancellation"); fflush(stdout)
        let player = PlaybackModel()
        player.volume = 0
        defer { player.stop(); player.cancelDecodedSessions(); player.cancelObjectSessions() }
        player.addFiles([renamed, ts])
        try await wait { !player.isImporting && player.files.count == 2 }
        try require(player.files.contains(renamed) && player.isAudioVivid, "Playlist import did not recognize content")
        try await wait { !player.isClassifyingInput }
        try require(player.layout.name == "5.1.4", "Default Atmos layout was not reduced to the source layout")
        let allowed = Set(["单声道", "2.0", "3.1", "4.0", "5.1", "5.1.2", "5.1.4"])
        try require(Set(player.availableSpeakerLayouts.map(\.name)) == allowed, "Playback offers speakers absent from source")
        for name in ["7.1", "7.1.4", "9.1.6"] {
            player.layout = RenderLayout.supported.first { $0.name == name }!
            try require(player.layout.name == "5.1.4", "Programmatic layout change enabled silent padding")
        }
        player.stop(); player.files = [long]
        player.layout = player.availableSpeakerLayouts.first { $0.name == "2.0" }!
        player.select(long, autoplay: true, initiallyPaused: true)
        try await wait { player.playing && !player.isDecoding && player.duration > 0 }
        try require(player.isAudioVivid && !player.isMPEGH && player.paused && player.layout == target && player.meterNames.count == 10 && player.inputFormat == "AV3A", player.status)
        try require(player.waveformObjectSession == nil && !player.audioVividHasObjects, "Speaker input started an ADM object session")
        try await wait { player.outputLog.text.contains("output channels=10") && player.outputLog.text.contains("frames=") }
        player.setChannel(0, soloMode: false, enabled: true)
        try require(player.muted.contains(0), "Mute did not apply")
        player.setChannel(1, soloMode: true, enabled: true)
        try require(player.solo.contains(1) && !player.channelEnabled(0), "Solo did not apply")
        player.seek(to: 0.4)
        try await wait { !player.isDecoding && !player.seeking }
        try require(player.paused && abs(player.elapsed - 0.4) < 0.05, "Paused seek changed position/state")
        player.layout = RenderLayout.supported.first { $0.name == "9.1.6" }!
        try require(player.layout == target && player.paused && !player.isDecoding, "Unavailable layout interrupted playback: \(player.layout.name), paused=\(player.paused), decoding=\(player.isDecoding)")
        for name in ["5.1", "5.1.2", "5.1.4", "2.0", "单声道"] {
            player.layout = player.availableSpeakerLayouts.first { $0.name == name }!
            try await wait { !player.isDecoding && !player.seeking }
            try require(player.playing && player.paused && player.layout.name == name && player.levels.count == player.meterNames.count && player.meterNames.count == 10, "Layout switch failed: \(player.status)")
            let speakers = player.names.filter { $0 != "LFE" }.count
            try require(player.layout.vividSpeakerPositions.count == speakers, "Monitor positions do not match speaker layout")
        }
        player.pause()
        try await wait { player.elapsed > 0.5 }
        player.stop(); player.cancelDecodedSessions()
        player.select(short, autoplay: false)
        try await wait { !player.isClassifyingInput }
        try require(player.layout == target, "Cached Audio Vivid file retained the previous mono layout instead of its highest layout")
        player.files = [short, ts]
        player.select(short)
        try await wait { player.file == ts && !player.isDecoding && player.elapsed > 0.05 }
        try require(player.isAudioVivid, "Automatic next track changed decoder")
        player.stop(); player.cancelDecodedSessions()

        print("PASS playback, pause, seek, layouts, M/S and automatic next track"); fflush(stdout)
        let model = RADecoderModel(format: .audioVivid)
        model.exportLocation = .custom; model.customFolder = work
        model.exportLayouts = [.multichannel, .splitChannels]
        model.workerCount = 2
        model.addDroppedURL(short); model.addDroppedURL(ts)
        try await wait { model.jobs.count == 2 }
        try require(model.jobs.allSatisfy { $0.codec == "AV3A" }, "Audio Vivid queue did not identify the AV3A codec")
        try require(Set(model.availableLayouts.map(\.title)) == allowed && model.speakerLayout.title == "5.1.4", "Export offers padded layouts or chose the wrong default")
        for layout in model.availableLayouts {
            try require(player.availableSpeakerLayouts.contains(layout.vividPlaybackLayout), "Export layout differs from playback: \(layout.title)")
        }
        let stereo = AudioVividDecoder.Info(sampleRate: 48000, channels: 2, frames: 1, duration: 0, channelOrder: "L,R")
        let mono = AudioVividDecoder.Info(sampleRate: 48000, channels: 1, frames: 1, duration: 0, channelOrder: "C")
        let sourceInfo = AudioVividDecoder.inspect(short)!
        try require(RASpeakerLayout.vividLayouts(for: [sourceInfo, stereo]).map(\.title) == ["单声道", "2.0"], "Mixed sources allow padded speakers")
        try require(RASpeakerLayout.vividLayouts(for: [mono]).map(\.title) == ["单声道"], "Mono source allows padded speakers")
        let selected = RADecoderModel(format: .audioVivid)
        selected.speakerLayout = RASpeakerLayout.vividLayouts[0]
        selected.addDroppedURL(short)
        try await wait { selected.jobs.count == 1 }
        try require(selected.speakerLayout.title == "5.1.4", "Import did not select the highest layout supported by the file header")
        model.speakerLayout = RASpeakerLayout.vividLayouts.first { $0.title == "7.1.4" }!
        try require(model.speakerLayout.title == "5.1.4", "Unsupported manual layout was not replaced by automatic recognition")
        model.speakerLayout = model.availableLayouts.first { $0.title == "5.1.4" }!
        model.outputLog.clear()
        model.startBatch()
        try await wait { !model.isProcessing }
        try require(model.completedCount == 2, "Export failed: \(model.jobs.map { $0.detail ?? $0.state.title })")
        model.outputLog.flush()
        try require(model.outputLog.text.contains("source rate=48000 channels=10") && model.outputLog.text.contains("frames=24") && model.outputLog.text.contains("decoded frames=47"), "Export did not forward actual native diagnostics")
        try require(model.outputLog.text.contains("FFmpeg ·") && model.outputLog.text.contains("进程退出，退出码 0") && model.outputLog.text.contains("已保存并校验"), "Export log omitted FFmpeg, exit status or verified outputs")
        model.outputLog.minimumLevel = .error
        try require(model.outputLog.text.isEmpty, "Successful decoder stderr was mislabeled as errors")
        model.outputLog.minimumLevel = .debug
        try require(model.outputLog.text.contains("frames=24"), "Log filtering discarded actual decoder output")
        model.outputLog.clear()
        try require(model.outputLog.text.isEmpty, "Clear log did not clear retained output")
        for job in model.jobs {
            try require(job.outputURLs.count == 2 && job.framesProcessed > 0, "Missing output/progress")
            let multiURL = job.outputURLs.first { $0.pathExtension == "wav" }!
            let multi = try AVAudioFile(forReading: multiURL, commonFormat: .pcmFormatFloat32, interleaved: false)
            try require(multi.length == 48128 && multi.fileFormat.channelCount == 10, "Wrong rendered WAV")
            let samples = try wavePCM(multiURL)
            let directory = job.outputURLs.first { $0.pathExtension != "wav" }!
            let monoURLs = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil).sorted { $0.path < $1.path }
            try require(monoURLs.count == 10, "Missing mono files")
            for (index, url) in monoURLs.enumerated() {
                let mono = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
                try require(mono.length == multi.length && mono.fileFormat.channelCount == 1, "Wrong split WAV")
                let single = try wavePCM(url)
                try require(single == stride(from: index, to: samples.count, by: 10).map { samples[$0] }, "Split channel \(index) differs from multichannel samples")
            }
        }
        let subsetSource = work.appendingPathComponent("selected-channels.av3a")
        try FileManager.default.copyItem(at: short, to: subsetSource)
        let subset = RADecoderModel(format: .audioVivid)
        subset.setMultichannelOutput(true)
        subset.exportLocation = .custom; subset.customFolder = work
        let ordinary = model.jobs[0].outputURLs.first { $0.pathExtension == "wav" }!
        subset.importAudioOrFolders([subsetSource, ordinary])
        try await wait { !subset.isImporting }
        try require(subset.pendingCount == 1 && subset.skippedCount == 1 && subset.scanMessage == nil
                    && subset.speakerLayout.title == "5.1.4", "Rejected audio changed vivid layout or left an import summary")
        try require(subset.jobs.first { !$0.isRenderable }?.skipReason == "PCM（非Audio Vivid音频）", "Rejected vivid row missing accurate codec reason")
        try require(subset.selectedMonoIndices.count == 10, "Vivid mono defaults are not all selected")
        subset.setMonoChannel("Ltf", selected: false)
        try require(!subset.monoChannelSelected("Ltf") && !subset.monoChannelSelected("Rtf"), "Vivid height pair did not turn off together")
        subset.setMonoChannel("Rtf", selected: true)
        try require(!subset.monoChannelSelected("Ltf") && subset.monoChannelSelected("Rtf"), "Vivid single channel could not reopen independently")
        subset.selectAllMonoChannels(false)
        for name in ["R", "LFE", "Rtr"] { subset.setMonoChannel(name, selected: true) }
        subset.startBatch()
        try await wait { !subset.isProcessing }
        try require(subset.completedCount == 1 && subset.skippedCount == 1 && subset.failedCount == 0, "Vivid sparse export or skip handling failed")
        let subsetURLs = subset.renderableJobs[0].outputURLs
        let subsetPCM = try wavePCM(subsetURLs.first { $0.pathExtension == "wav" }!)
        let subsetSingles = try FileManager.default.contentsOfDirectory(at: subsetURLs.first { $0.pathExtension != "wav" }!, includingPropertiesForKeys: nil)
        try require(subsetSingles.count == 3, "Vivid exported unselected mono channels")
        for (name, index) in [("R", 1), ("LFE", 3), ("Rtr", 9)] {
            let samples = try wavePCM(subsetSingles.first { $0.lastPathComponent.hasSuffix(".\(name).wav") }!)
            try require(samples == stride(from: index, to: subsetPCM.count, by: 10).map { subsetPCM[$0] }, "Vivid sparse channel \(name) changed PCM")
        }
        subset.clearFinished()
        try require(subset.jobs.count == 1 && subset.skippedCount == 1, "Vivid clearing completed removed rejected row")
        subset.clearQueue()
        try require(subset.jobs.isEmpty && FileManager.default.fileExists(atPath: subsetSource.path), "Vivid clear queue changed sources")
        print("PASS vivid paired switches, independent mono selection, retained non-vivid rows and sample-exact sparse WAV export"); fflush(stdout)

        let cancel = RADecoderModel(format: .audioVivid)
        cancel.exportLocation = .custom; cancel.customFolder = work
        cancel.addDroppedURL(long)
        try await wait { cancel.jobs.count == 1 }
        cancel.startBatch(); cancel.cancelBatch()
        try await wait { !cancel.isProcessing }
        try require(cancel.pendingCount == 1 && cancel.jobs[0].outputURLs.isEmpty, "Cancellation did not restore queue")
        let bad = work.appendingPathComponent("bad.av3a")
        var damaged = raw; damaged[20] ^= 1; try damaged.write(to: bad)
        let failing = RADecoderModel(format: .audioVivid)
        failing.addDroppedURL(bad)
        try await wait { failing.jobs.count == 1 }
        failing.startBatch()
        try await wait { !failing.isProcessing }
        if case .failed(let message) = failing.jobs[0].state {
            try require(message.contains("CRC"), "CRC diagnostic was lost")
        } else { throw NSError(domain: "AudioVividTest", code: 2, userInfo: [NSLocalizedDescriptionKey: "Damaged source did not fail"]) }
        try require(failing.jobs[0].outputURLs.isEmpty, "Corrupt audio reported successful outputs")
        failing.outputLog.flush()
        try require(failing.outputLog.text.contains("[ERROR]") && failing.outputLog.text.contains("CRC mismatch") && !failing.outputLog.text.contains("已保存并校验"), "Export log lost the native failure or reported a false success")
        player.select(bad)
        try await wait { !player.isClassifyingInput && !player.playing && !player.isDecoding }
        try require(player.status.contains("CRC"), "Playback lost the native CRC diagnostic: \(player.status)")
        try await wait { player.outputLog.text.contains("[ERROR]") && player.outputLog.text.contains("CRC mismatch") }
        let remaining = try FileManager.default.contentsOfDirectory(at: work, includingPropertiesForKeys: nil)
        try require(!remaining.contains { $0.lastPathComponent.contains("working") }, "Cancelled/failed decode left intermediate WAVs")
    }
}
