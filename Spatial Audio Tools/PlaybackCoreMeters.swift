import Accelerate
import AVFoundation
import Combine
import SwiftUI

struct PlaybackCoreMeters: View {
    @ObservedObject var player: PlaybackModel
    let file: URL
    let presentation: Int?
    let clock: PlaybackClockState
    let seek: (Double) -> Void
    let active: Bool
    @ObservedObject var objectState: ADMMonitorState
    @StateObject private var meters = PlaybackMeterState()
    @State private var failure: String?

    private var decoded: CoreMeterSamples? {
        player.cachedCore(file: file, presentation: presentation) ?? player.coreMeterPreview(file: file, presentation: presentation)
    }

    private struct Source: Equatable {
        let active: Bool
        let core: PlaybackModel.CoreSource
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if player.isTrueHDAtmos {
                Picker("兼容呈现", selection: Binding(
                    get: { player.trueHDCompatibilityLayout },
                    set: { player.trueHDCompatibilityLayout = $0 }
                )) {
                    ForEach(["2.0", "5.1", "7.1"], id: \.self) { Text($0).tag($0) }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .fixedSize()
            }
            if active, player.cachedCore(file: file, presentation: presentation) == nil {
                Text(failure ?? "正在解码基础层…").font(.callout).foregroundStyle(.secondary)
            }
            if let decoded {
                VStack(alignment: .leading, spacing: 6) {
                    Group {
                        PlaybackMeterBarsView(state: meters, names: decoded.names,
                            enabled: decoded.names.indices.map { isEnabled($0, names: decoded.names) },
                            matches: true, device: false,
                            muted: Set(decoded.names.indices.filter { objectState.coreMuted.contains(channelID($0, names: decoded.names)) }),
                            solo: Set(decoded.names.indices.filter { objectState.coreSolo.contains(channelID($0, names: decoded.names)) }),
                            controlsEnabled: true,
                            onMute: { toggleCoreChannel($0, solo: false, names: decoded.names) },
                            onSolo: { toggleCoreChannel($0, solo: true, names: decoded.names) },
                            waveformContext: PlaybackWaveformContext(
                                overview: decoded.overview,
                                clock: clock, active: active, seek: seek))
                    }
                }
            }
        }
        .frame(maxWidth: .infinity)
        .task(id: Source(active: active, core: player.coreSource(file: file, presentation: presentation)), priority: .utility) {
            failure = nil
            meters.levels = []
            meters.heldPeaks = []
            meters.alarms = []
            update(at: clock.elapsed)
            guard active else { return }
            do {
                _ = try await player.loadCore(file: file, presentation: presentation)
                try Task.checkCancellation()
                update(at: clock.elapsed)
            } catch is CancellationError {
                return
            } catch {
                failure = "基础层解码失败：\(error.localizedDescription)"
            }
        }
        .onReceive(player.$coreMeterPreviews.receive(on: RunLoop.main)) { _ in
            if active { update(at: clock.elapsed) }
        }
        .onReceive(clock.$elapsed) { update(at: $0) }
        .onChange(of: objectState.coreMuted) { _, _ in update(at: clock.elapsed) }
        .onChange(of: objectState.coreSolo) { _, _ in update(at: clock.elapsed) }
    }

    private func channelID(_ channel: Int, names: [String]) -> String {
        let name = names.indices.contains(channel) ? names[channel] : "Ch\(channel + 1)"
        return name == "LFE" ? ADMObjectPosition.lfeID : "CoreMeter.\(name)"
    }

    private func isEnabled(_ channel: Int, names: [String]) -> Bool {
        let id = channelID(channel, names: names)
        return !objectState.coreMuted.contains(id) && (objectState.coreSolo.isEmpty || objectState.coreSolo.contains(id))
    }

    private func toggleCoreChannel(_ channel: Int, solo: Bool, names: [String]) {
        let id = channelID(channel, names: names)
        if solo {
            if objectState.coreSolo.contains(id) { objectState.coreSolo.remove(id) }
            else { objectState.coreSolo.insert(id); objectState.coreMuted.remove(id) }
        } else {
            if objectState.coreMuted.contains(id) { objectState.coreMuted.remove(id) }
            else { objectState.coreMuted.insert(id); objectState.coreSolo.remove(id) }
        }
        player.applyCoreMonitoring()
    }

    private func update(at seconds: Double) {
        guard let decoded, seconds.isFinite, seconds >= 0 else { return }
        let index = min(decoded.peaks.count, Int(seconds / decoded.interval))
        var levels = decoded.peaks.indices.contains(index) ? decoded.peaks[index] : Array(repeating: 0, count: decoded.names.count)
        for channel in levels.indices where !isEnabled(channel, names: decoded.names) { levels[channel] = 0 }
        guard levels != meters.levels else { return }
        meters.levels = levels
        meters.heldPeaks = levels.enumerated().map { index, value in
            max(value, meters.heldPeaks.indices.contains(index) ? meters.heldPeaks[index] : 0)
        }
        meters.alarms.formUnion(levels.indices.filter { levels[$0] >= 1 })
    }

    nonisolated static func decode(file: URL, presentation: Int?, trueHDTrack: Int? = nil, trueHDLayout: String? = nil,
                                   resources: URL? = Bundle.main.resourceURL,
                                   duration: Double = 0,
                                   onProgress: (@Sendable (CoreMeterSamples) -> Void)? = nil) async throws -> CoreMeterSamples {
        guard let resources else { throw CocoaError(.fileNoSuchFile) }
        let executable: URL
        let arguments: [String]
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("CoreMeter-\(UUID())")
        let isEB3 = file.pathExtension.lowercased() == "eb3"
        defer { if isEB3 { try? FileManager.default.removeItem(at: scratch) } }
        let input: URL
        if isEB3 {
            input = try await Task.detached(priority: .utility) {
                try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
                return try EB3Burst.decoderInput(file, in: scratch)
            }.value
        } else { input = file }
        if let trueHDTrack, let trueHDLayout {
            executable = resources.appendingPathComponent(TrueHDInput.decoderExecutableName)
            arguments = ["--truehd", "--stream-pcm", "--format", "F32LE",
                         "--dolby-root", resources.appendingPathComponent("DRPCore").path,
                         "--track", String(trueHDTrack), file.path, "-", trueHDLayout]
        } else if let presentation {
            executable = resources.appendingPathComponent("SpecAC4/forge")
            arguments = ["decode", file.path, "-", "presentation=\(presentation)", "strict", "drcmode=off", "decoding=core"]
        } else {
            executable = resources.appendingPathComponent("OpenJOC/ffmpeg")
            arguments = ["-nostdin", "-v", "error", "-c:a", "eac3", "-i", input.path,
                         "-map", "0:a:0", "-f", "wav", "-acodec", "pcm_f32le", "-"]
        }
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.qualityOfService = .utility
        let output = Pipe()
        let errors = Pipe()
        process.standardOutput = output
        process.standardError = errors
        return try await withTaskCancellationHandler {
            try process.run()
            let errorText = Task.detached(priority: .utility) {
                String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }
            do {
                let result = try await Task.detached(priority: .utility) {
                    if let trueHDLayout {
                        return try CoreMeterSamples.readTrueHDCompatibility(output.fileHandleForReading, layout: trueHDLayout,
                                                                         duration: duration, onProgress: onProgress)
                    }
                    return try CoreMeterSamples.readWAV(output.fileHandleForReading, eb3: input != file,
                                                        duration: duration, onProgress: onProgress)
                }.value
                process.waitUntilExit()
                let details = await errorText.value
                guard process.terminationStatus == 0 else {
                    throw CoreMeterDecodeError.decoder(details.isEmpty ? "解码器退出码 \(process.terminationStatus)" : details)
                }
                return result
            } catch {
                if process.isRunning { process.terminate() }
                process.waitUntilExit()
                _ = await errorText.value
                throw error
            }
        } onCancel: {
            if process.isRunning { process.terminate() }
        }
    }
}

private enum CoreMeterDecodeError: LocalizedError {
    case decoder(String)

    var errorDescription: String? {
        switch self {
        case .decoder(let details): details
        }
    }
}

final class CorePCMFile: Sendable {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pcm")
    deinit { try? FileManager.default.removeItem(at: url) }
}

struct CoreMeterSamples: Sendable {
    let pcm: CorePCMFile
    let sampleRate: Double
    let names: [String]
    let interval: Double
    let peaks: [[Float]]
    let overview: PlaybackWaveformOverview

    static func readWAV(_ handle: FileHandle, eb3: Bool = false, duration: Double = 0,
                        onProgress: (@Sendable (Self) -> Void)? = nil) throws -> Self {
        let prefix = try readExactly(handle, count: 12)
        guard prefix.count == 12,
              String(decoding: prefix[0..<4], as: UTF8.self) == "RIFF",
              String(decoding: prefix[8..<12], as: UTF8.self) == "WAVE" else {
            throw CocoaError(.fileReadCorruptFile)
        }
        var channels = 0
        var rate = 0
        var format = 0
        var bits = 0
        while true {
            let chunkHeader = try readExactly(handle, count: 8)
            guard chunkHeader.count == 8 else { throw CocoaError(.fileReadCorruptFile) }
            let chunkID = String(decoding: chunkHeader[0..<4], as: UTF8.self)
            let size = Int(chunkHeader.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: 4, as: UInt32.self)) })
            guard size >= 0 else { throw CocoaError(.fileReadCorruptFile) }
            if chunkID == "fmt " {
                let fmt = try readExactly(handle, count: min(size, 64))
                guard fmt.count >= 16 else { throw CocoaError(.fileReadCorruptFile) }
                format = Int(fmt.withUnsafeBytes { UInt16(littleEndian: $0.loadUnaligned(fromByteOffset: 0, as: UInt16.self)) })
                channels = Int(fmt.withUnsafeBytes { UInt16(littleEndian: $0.loadUnaligned(fromByteOffset: 2, as: UInt16.self)) })
                rate = Int(fmt.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: 4, as: UInt32.self)) })
                bits = Int(fmt.withUnsafeBytes { UInt16(littleEndian: $0.loadUnaligned(fromByteOffset: 14, as: UInt16.self)) })
                if format == 0xFFFE {
                    let floatSubtypeTail: [UInt8] = [0x00, 0x00, 0x10, 0x00, 0x80, 0x00, 0x00, 0xAA, 0x00, 0x38, 0x9B, 0x71]
                    let isFloat = fmt.count >= 40 &&
                        UInt32(littleEndian: fmt.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 24, as: UInt32.self) }) == 3 &&
                        Array(fmt[28..<40]) == floatSubtypeTail
                    format = isFloat ? 3 : 0
                }
                if size > fmt.count { _ = try readExactly(handle, count: size - fmt.count) }
            } else if chunkID == "data" {
                guard channels > 0, rate > 0, format == 3, bits == 32 else { throw CocoaError(.fileReadCorruptFile) }
                let names = eb3 && channels == 8
                    ? ["L", "R", "C", "LFE", "Ls", "Rs", "Ltf", "Rtf"]
                    : channelNames(channels)
                return try readRaw(handle, sampleRate: rate, channels: channels, names: names, remainingBytes: size, duration: duration, onProgress: onProgress)
            } else {
                _ = try readExactly(handle, count: size)
            }
            if size % 2 == 1 { _ = try readExactly(handle, count: 1) }
        }
    }

    static func readTrueHDCompatibility(_ input: FileHandle, layout: String, duration: Double = 0,
                                        onProgress: (@Sendable (Self) -> Void)? = nil) throws -> Self {
        let header = try readExactly(input, count: 8)
        guard header.count == 8,
              let target = RenderLayout.supported.first(where: { $0.name == layout }) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let rate = Int(header.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(as: UInt32.self)) })
        let channels = Int(header.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: 4, as: UInt32.self)) })
        guard rate > 0, channels == target.channels else { throw CocoaError(.fileReadCorruptFile) }
        // The helper's raw compatibility stream retains TrueHD presentation
        // order, with side surrounds before rear surrounds in 7.1.
        let names = TrueHDInput.baseChannelNames(target)
        return try readRaw(input, sampleRate: rate, channels: channels, names: names,
                           remainingBytes: Int.max, duration: duration, onProgress: onProgress)
    }

    static func readTrueHDElements(_ url: URL, channelCount: Int) throws -> Self {
        let sourceChannels = 16
        guard (1...sourceChannels).contains(channelCount) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }
        let bytes = try input.seekToEnd()
        try input.seek(toOffset: 0)
        guard bytes > 0, bytes.isMultiple(of: UInt64(sourceChannels * MemoryLayout<Int32>.size)) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return try readRaw(input, sampleRate: 48_000, channels: channelCount,
                           names: (1...channelCount).map { "元素通道 \($0)" },
                           remainingBytes: Int(bytes), integerPCM: true,
                           sourceChannels: sourceChannels)
    }

    private static func readRaw(_ handle: FileHandle, sampleRate: Int, channels: Int, names: [String],
                                remainingBytes: Int, integerPCM: Bool = false,
                                sourceChannels: Int? = nil, duration: Double = 0,
                                onProgress: (@Sendable (Self) -> Void)? = nil) throws -> Self {
        let inputChannels = sourceChannels ?? channels
        guard channels > 0, inputChannels >= channels, names.count == channels else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let framesPerWindow = max(1, sampleRate / 50)
        let bytesPerFrame = inputChannels * MemoryLayout<Int32>.size
        let byteFrames = framesPerWindow * bytesPerFrame
        var remaining = remainingBytes
        let pcm = CorePCMFile()
        guard FileManager.default.createFile(atPath: pcm.url.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
        let writer = try FileHandle(forWritingTo: pcm.url)
        defer { try? writer.close() }
        var peaks: [[Float]] = []
        var totalFrames = 0
        var nextPreviewFrame = max(1, sampleRate / 2)
        var nextYieldFrame = sampleRate * 15
        let interval = Double(framesPerWindow) / Double(sampleRate)

        func snapshot(includingUndecodedTail: Bool) -> Self {
            let decodedDuration = Double(totalFrames) / Double(sampleRate)
            let timelineDuration = includingUndecodedTail ? max(duration, decodedDuration) : decodedDuration
            let columns = min(900, peaks.count)
            var waveform = Array(repeating: Array(repeating: Float.zero, count: columns), count: channels)
            if columns > 0 {
                for (index, values) in peaks.enumerated() {
                    let column = min(columns - 1, Int(Double(index) * interval / timelineDuration * Double(columns)))
                    for channel in values.indices {
                        waveform[channel][column] = max(waveform[channel][column], values[channel])
                    }
                }
            }
            return Self(pcm: pcm, sampleRate: Double(sampleRate), names: names, interval: interval,
                        peaks: peaks, overview: PlaybackWaveformOverview(names: names, peaks: waveform, duration: timelineDuration))
        }

        while remaining > 0 {
            try Task.checkCancellation()
            let request = min(byteFrames, remaining)
            let data = try readExactly(handle, count: request)
            if data.isEmpty { break }
            remaining -= data.count
            let frames = data.count / bytesPerFrame
            guard frames > 0 else { break }
            totalFrames += frames
            var block = data.prefix(frames * bytesPerFrame)
            if integerPCM {
                let sourceSampleCount = frames * inputChannels
                var sourceFloats = [Float](repeating: 0, count: sourceSampleCount)
                block.withUnsafeBytes { bytes in
                    let integers = bytes.bindMemory(to: Int32.self)
                    vDSP_vflt32(integers.baseAddress!, 1, &sourceFloats, 1,
                                vDSP_Length(sourceSampleCount))
                }
                var scale: Float = 1 / 2_147_483_648
                sourceFloats.withUnsafeMutableBufferPointer { values in
                    let base = values.baseAddress!
                    vDSP_vsmul(base, 1, &scale, base, 1, vDSP_Length(sourceSampleCount))
                }
                if inputChannels == channels {
                    block = sourceFloats.withUnsafeBytes { Data($0) }
                } else {
                    var retainedFloats = [Float](repeating: 0, count: frames * channels)
                    for frame in 0..<frames {
                        let sourceStart = frame * inputChannels
                        let retainedStart = frame * channels
                        retainedFloats[retainedStart..<(retainedStart + channels)] =
                            sourceFloats[sourceStart..<(sourceStart + channels)]
                    }
                    block = retainedFloats.withUnsafeBytes { Data($0) }
                }
            }
            try writer.write(contentsOf: block)
            peaks.append(block.withUnsafeBytes { bytes in
                let values = bytes.bindMemory(to: Float.self)
                return (0..<channels).map { channel in
                    var peak: Float = 0
                    if integerPCM {
                        // Converted Int32 samples are always finite.
                        vDSP_maxmgv(values.baseAddress!.advanced(by: channel), vDSP_Stride(channels),
                                    &peak, vDSP_Length(frames))
                    } else {
                        for frame in 0..<frames {
                            let value = values[frame * channels + channel]
                            if value.isFinite { peak = max(peak, abs(value)) }
                        }
                    }
                    return peak
                }
            })
            if let onProgress {
                if totalFrames >= nextPreviewFrame {
                    onProgress(snapshot(includingUndecodedTail: true))
                    nextPreviewFrame = totalFrames < sampleRate * 15
                        ? min(sampleRate * 15, totalFrames + sampleRate * 2)
                        : totalFrames + sampleRate * 2
                }
                if totalFrames >= nextYieldFrame {
                    // Back-pressure the decoder pipe after the first fifteen seconds.
                    // A short pause each decoded second gives playback work a turn.
                    Thread.sleep(forTimeInterval: 0.1)
                    nextYieldFrame += sampleRate
                }
            }
        }
        guard !peaks.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
        if onProgress != nil { return snapshot(includingUndecodedTail: false) }
        let overview = PlaybackWaveformOverview(names: names,
            peaks: names.indices.map { channel in peaks.map { $0[channel] } },
            duration: Double(totalFrames) / Double(sampleRate))
        return Self(pcm: pcm, sampleRate: Double(sampleRate), names: names, interval: interval,
                    peaks: peaks, overview: overview)
    }

    private static func channelNames(_ channels: Int) -> [String] {
        if channels == 8 { return ["L", "R", "C", "LFE", "Lrs", "Rrs", "Ls", "Rs"] }
        if channels == 12 { return ["L", "R", "C", "LFE", "Ls", "Rs", "Lrs", "Rrs", "Ltf", "Rtf", "Ltr", "Rtr"] }
        if channels == 6 { return ["L", "R", "C", "LFE", "Ls", "Rs"] }
        if channels == 2 { return ["L", "R"] }
        return (1...channels).map { "Ch\($0)" }
    }

    private static func readExactly(_ handle: FileHandle, count: Int) throws -> Data {
        var result = Data()
        while result.count < count {
            guard let data = try handle.read(upToCount: count - result.count), !data.isEmpty else { break }
            result.append(data)
        }
        return result
    }
}
