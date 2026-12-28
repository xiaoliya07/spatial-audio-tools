import Foundation

struct AudioVividPlaybackFrame: Sendable {
    let beds: [ADMObjectPosition]
    let objects: [ADMObjectPosition]
    /// Source-channel order used by the raw PCM sidecar. Display rows keep
    /// independent bed/object ordinals, while this list uses one global index.
    let mixPositions: [ADMObjectPosition]

    /// Dolby's object monitor shows objects as the primary moving layer. A
    /// pure sound-bed AV3A stream still gets a useful spatial view by showing
    /// its admitted bed channels in that layer.
    var visible: [ADMObjectPosition] { objects.isEmpty ? beds : objects }
}

/// Reads the append-only AVS3 playback sidecar without blocking the decoder.
/// The native helper commits one metadata record for every decoded 1024-sample
/// frame, so a partial record simply remains unavailable until the next tick.
final class AudioVividPlaybackTimeline: @unchecked Sendable {
    private struct Header {
        let rate: Double
        let bedChannels: Int
        let objectChannels: Int
        let config: Int
        let frameLength: Int
    }

    private static let magic: UInt32 = 0x314d5656 // "VVM1" in little endian
    private let url: URL
    private let lock = NSLock()
    private var handle: FileHandle?
    private var header: Header?

    init(url: URL) { self.url = url }

    deinit { try? handle?.close() }

    var sourceChannelNames: [String] {
        lock.withLock {
            guard let header = readHeader() else { return [] }
            return Self.channelNames(for: header)
        }
    }

    var sourceChannelCount: Int { sourceChannelNames.count }

    func frame(at seconds: Double) -> AudioVividPlaybackFrame? {
        lock.withLock {
            guard let header = readHeader() else { return nil }
            guard seconds.isFinite, seconds >= 0, header.rate > 0 else { return nil }
            let frameIndex = Int64(floor(seconds * header.rate / Double(header.frameLength)))
            let channels = header.bedChannels + header.objectChannels
            guard channels > 0 else { return nil }
            let recordBytes = channels * 5 * MemoryLayout<Float>.size
            let offset = 24 + UInt64(max(0, frameIndex)) * UInt64(recordBytes)
            do {
                guard let handle else { return nil }
                let end = try handle.seekToEnd()
                guard end >= offset + UInt64(recordBytes) else { return nil }
                try handle.seek(toOffset: offset)
                guard let data = try handle.read(upToCount: recordBytes), data.count == recordBytes else { return nil }

                var beds: [ADMObjectPosition] = []
                var objects: [ADMObjectPosition] = []
                var mixPositions: [ADMObjectPosition] = []
                beds.reserveCapacity(header.bedChannels)
                objects.reserveCapacity(header.objectChannels)
                mixPositions.reserveCapacity(channels)
                let names = Self.channelNames(for: header)
                for channel in 0..<channels {
                    let base = channel * 5 * MemoryLayout<Float>.size
                    let x = clamp(float(in: data, at: base), lower: -1, upper: 1)
                    let y = clamp(float(in: data, at: base + 4), lower: -1, upper: 1)
                    let z = clamp(float(in: data, at: base + 8), lower: 0, upper: 1)
                    let peak = max(0, finite(float(in: data, at: base + 12)))
                    let isObject = channel >= header.bedChannels
                    let index = isObject ? channel - header.bedChannels : channel
                    var position = ADMObjectPosition(
                        id: "AudioVivid.\(isObject ? "Object" : "Bed").\(index)",
                        name: names.indices.contains(channel) ? names[channel] : "\(isObject ? "Object" : "Bed") \(index + 1)",
                        x: x, y: y, z: z, level: peak, signalLevel: peak,
                        ordinal: index + 1)
                    if isObject {
                        objects.append(position)
                    } else {
                        beds.append(position)
                    }
                    position.ordinal = channel + 1
                    mixPositions.append(position)
                }
                return AudioVividPlaybackFrame(beds: beds, objects: objects, mixPositions: mixPositions)
            } catch {
                return nil
            }
        }
    }

    private func readHeader() -> Header? {
        if let header { return header }
        do {
            if handle == nil { handle = try FileHandle(forReadingFrom: url) }
            guard let handle else { return nil }
            try handle.seek(toOffset: 0)
            guard let data = try handle.read(upToCount: 24), data.count == 24 else { return nil }
            guard uint32(in: data, at: 0) == Self.magic else { return nil }
            let rate = Double(uint32(in: data, at: 4))
            let bedChannels = Int(uint32(in: data, at: 8))
            let objectChannels = Int(uint32(in: data, at: 12))
            let config = Int(uint32(in: data, at: 16))
            let frameLength = Int(uint32(in: data, at: 20))
            guard (8_000...192_000).contains(Int(rate)), (0...32).contains(bedChannels),
                  (0...32).contains(objectChannels), (1...16_384).contains(frameLength),
                  bedChannels + objectChannels > 0 else { return nil }
            let value = Header(rate: rate, bedChannels: bedChannels,
                               objectChannels: objectChannels, config: config,
                               frameLength: frameLength)
            header = value
            return value
        } catch {
            return nil
        }
    }

    private static func channelNames(for header: Header) -> [String] {
        let known: [String]
        switch header.config {
        case 0: known = ["C"]
        case 1: known = ["L", "R"]
        case 2: known = ["L", "R", "C", "LFE", "Ls", "Rs"]
        case 3: known = ["L", "R", "C", "LFE", "Ls", "Rs", "Lrs", "Rrs"]
        case 6: known = ["L", "R", "Ls", "Rs"]
        case 7: known = ["L", "R", "C", "LFE", "Ls", "Rs", "Ltm", "Rtm"]
        case 8: known = ["L", "R", "C", "LFE", "Ls", "Rs", "Ltf", "Rtf", "Ltr", "Rtr"]
        case 9: known = ["L", "R", "C", "LFE", "Ls", "Rs", "Lrs", "Rrs", "Ltf", "Rtf"]
        case 10: known = ["L", "R", "C", "LFE", "Ls", "Rs", "Lrs", "Rrs", "Ltf", "Rtf", "Ltr", "Rtr"]
        default: known = []
        }
        let beds = (0..<header.bedChannels).map { index in
            known.indices.contains(index) && !known[index].isEmpty ? known[index] : "Bed \(index + 1)"
        }
        return beds + (0..<header.objectChannels).map { "Object \($0 + 1)" }
    }

    private func float(in data: Data, at offset: Int) -> Float {
        data.withUnsafeBytes { raw in
            raw.loadUnaligned(fromByteOffset: offset, as: Float.self)
        }
    }

    private func uint32(in data: Data, at offset: Int) -> UInt32 {
        data.withUnsafeBytes { raw in
            UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: offset, as: UInt32.self))
        }
    }

    private func finite(_ value: Float) -> Float { value.isFinite ? value : 0 }

    private func clamp(_ value: Float, lower: Float, upper: Float) -> Double {
        Double(min(upper, max(lower, finite(value))))
    }
}

/// Decodes ahead into a temporary PCM file. Playback reads only committed frames,
/// so starting and seeking never wait for the whole song to finish decoding.
final class PlaybackDecodeSession: @unchecked Sendable {
    struct Snapshot {
        let rate: Double
        var origin: Int64 = 0
        let frames: Int64
        let finished: Bool
        let error: String?
    }

    let file: URL
    let startSeconds: Double
    let decoder: RenderEngine
    let layout: RenderLayout
    let pcmURL: URL
    let isIntegerPCM: Bool
    let trueHDAtmos: Bool
    let audioTrackIndex: Int
    private var objectSelection: (Set<String>,Set<String>) = ([],[])
    func setNativeObjects(muted: Set<String>, solo: Set<String>) {
        lock.withLock { objectSelection = (muted,solo) }
    }
    var selectedObjects: (Set<String>,Set<String>) { lock.withLock { objectSelection } }
    let mpegHEngine: MPEGHEngine
    let mpegHLayout: RASpeakerLayout?
    let isAudioVivid: Bool
    let rawAudioVividSource: Bool
    let isAC4IMS: Bool
    // AC-4 renderers write float32 WAVE or RF64. Leave the reader at the PCM.
    private static func readAC4WaveHeader(_ reader: FileHandle) throws -> Data {
        func read(_ count: Int) throws -> Data {
            var data = Data()
            while data.count < count {
                guard let block = try reader.read(upToCount: count - data.count), !block.isEmpty else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                data.append(block)
            }
            return data
        }
        let riff = try read(12)
        guard ["RIFF", "RF64"].contains(String(decoding: riff.prefix(4), as: UTF8.self)),
              riff.suffix(4) == Data("WAVE".utf8) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        var pcmHeader: Data?
        while true {
            let chunk = try read(8)
            let kind = String(decoding: chunk.prefix(4), as: UTF8.self)
            if kind == "data", let pcmHeader { return pcmHeader }
            let size = Int(chunk.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: 4, as: UInt32.self)) })
            guard size <= 1_048_576, kind != "data" else { throw CocoaError(.fileReadCorruptFile) }
            let body = try read(size + size % 2)
            if kind == "fmt ", size >= 16 {
                let fields = body.withUnsafeBytes { bytes in
                    (UInt16(littleEndian: bytes.loadUnaligned(as: UInt16.self)),
                     UInt16(littleEndian: bytes.loadUnaligned(fromByteOffset: 2, as: UInt16.self)),
                     UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: 4, as: UInt32.self)),
                     UInt16(littleEndian: bytes.loadUnaligned(fromByteOffset: 14, as: UInt16.self)),
                     size >= 40 ? UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: 24, as: UInt32.self)) : 0)
                }
                guard fields.3 == 32, fields.0 == 3 || (fields.0 == 0xfffe && fields.4 == 3) else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                var header = Data()
                for value in [fields.2, UInt32(fields.1)] {
                    var word = value.littleEndian
                    withUnsafeBytes(of: &word) { header.append(contentsOf: $0) }
                }
                pcmHeader = header
            }
        }
    }

    let ac4OutputConfig: String?
    let ac4SpeakerRenderer: AC4SpeakerRenderer
    // Forge writes WAV speaker order, while playback uses the selected layout order.
    private var ac4PCMChannelOrder: [Int]? {
        guard channelAudioInfo == nil else { return nil }
        switch ac4OutputConfig {
        case "7.1": return [0, 1, 2, 3, 6, 7, 4, 5]
        case "7.1.2": return [0, 1, 2, 3, 6, 7, 4, 5, 8, 9]
        case "7.1.4": return [0, 1, 2, 3, 6, 7, 4, 5, 8, 9, 10, 11]
        case "9.1.6": return [0, 1, 2, 3, 6, 7, 4, 5, 14, 15, 9, 12, 10, 13, 11, 8]
        default: return nil
        }
    }

    private var usesForgeAC4PCM: Bool {
        isAC4IMS || ac4OutputConfig != nil
    }
    let ac4PresentationIndex: Int
    let channelAudioInfo: ChannelAudioInfo?
    let vividTimeline: AudioVividPlaybackTimeline?
    let mpegHObjectTimeline: MPEGHObjectTimeline?
    private let work: URL
    private let vividTimelineURL: URL?
    let vividSourcePCMURL: URL?
    private let resources: URL
    private let expectedDuration: Double
    private let lock = NSLock()
    private let meterLock = NSLock()
    private var meterReader: FileHandle?
    private var meterWindow: (start: Int64, end: Int64, peaks: [Float])?
    private var process: Process?
    private var rangeProcess: Process?
    private var origin: Int64 = 0
    private var requestedUntil = Double.infinity
    private var waveformRequestedUntil = 0.0
    private var cancelled = false
    private var rate = 0.0
    private var frames: Int64 = 0
    private var finished = false
    private var failure: String?
    private var diagnostics = Data()
    private var activeAC4SpeakerRenderer: AC4SpeakerRenderer?
    private var timings: [String: TimeInterval] = [:]
    private let onLog: (@Sendable (String, OutputLogLevel) -> Void)?

    var startupTimings: [String: TimeInterval] { lock.withLock { timings } }
    var ac4SpeakerRendererInUse: AC4SpeakerRenderer? { lock.withLock { activeAC4SpeakerRenderer } }

    init(file: URL, decoder: RenderEngine, layout: RenderLayout, duration: Double, resources: URL, startSeconds: Double = 0, mpegHLayout: RASpeakerLayout? = nil, mpegHEngine: MPEGHEngine = .mpegh3ddc, isAudioVivid: Bool = false, rawAudioVividSource: Bool = false, isAC4IMS: Bool = false, ac4OutputConfig: String? = nil, ac4SpeakerRenderer: AC4SpeakerRenderer = .dolbyAC4, ac4PresentationIndex: Int = 0, channelAudioInfo: ChannelAudioInfo? = nil, trueHDAtmos: Bool = false, audioTrackIndex: Int = 0, qualityOfService: DispatchQoS.QoSClass = .userInitiated, onLog: (@Sendable (String, OutputLogLevel) -> Void)? = nil) {
        requestedUntil = startSeconds + 15
        self.trueHDAtmos = trueHDAtmos
        self.audioTrackIndex = audioTrackIndex
        self.onLog = onLog
        self.channelAudioInfo = channelAudioInfo
        self.isAC4IMS = isAC4IMS
        self.ac4OutputConfig = ac4OutputConfig
        self.ac4SpeakerRenderer = ac4SpeakerRenderer
        self.ac4PresentationIndex = ac4PresentationIndex
        self.isAudioVivid = isAudioVivid
        self.rawAudioVividSource = rawAudioVividSource
        self.mpegHEngine = mpegHEngine
        self.mpegHLayout = mpegHLayout
        self.startSeconds = startSeconds
        self.file = file
        self.decoder = decoder
        self.layout = layout
        self.resources = resources
        expectedDuration = duration
        isIntegerPCM = decoder != .dolbyTrueHD && !trueHDAtmos && channelAudioInfo == nil && !isAudioVivid && !isAC4IMS && ac4OutputConfig == nil &&
            mpegHLayout == nil && decoder == .dolbyReferencePlayer
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("Playback-\(UUID().uuidString)")
        self.work = work
        pcmURL = work.appendingPathComponent("audio.pcm")
        mpegHObjectTimeline = mpegHLayout.map { _ in MPEGHObjectTimeline(url: work.appendingPathComponent("objects.csv")) }
        vividTimelineURL = isAudioVivid ? work.appendingPathComponent("vivid.timeline") : nil
        vividSourcePCMURL = isAudioVivid ? work.appendingPathComponent("vivid-source.pcm") : nil
        vividTimeline = vividTimelineURL.map(AudioVividPlaybackTimeline.init(url:))
        DispatchQueue.global(qos: qualityOfService).async { self.decode() }
    }

    var snapshot: Snapshot {
        lock.withLock { Snapshot(rate: rate, origin: origin, frames: origin + frames, finished: finished, error: failure) }
    }

    var isCancelled: Bool { lock.withLock { cancelled } }

    /// Measures the decoded layout PCM in the requested playback window.
    /// Values are taken before playback volume and output compensation.
    func peakLevels(endingAt seconds: Double, windowDuration: Double) -> [Float]? {
        let state = snapshot
        let channels = layout.channels
        guard state.rate > 0, channels > 0,
              seconds.isFinite, seconds >= 0,
              windowDuration.isFinite, windowDuration > 0 else { return nil }
        let requestedEnd = seconds * state.rate
        let requestedWindow = windowDuration * state.rate
        guard requestedEnd < Double(Int64.max), requestedWindow < Double(Int64.max) else { return nil }

        let endFrame = Int64(requestedEnd.rounded(.down))
        guard endFrame <= state.frames, endFrame > state.origin else { return nil }
        let windowFrames = max(1, Int64(requestedWindow.rounded(.up)))
        let startFrame = max(state.origin, endFrame - windowFrames)
        let frameCount = endFrame - startFrame
        guard frameCount > 0 else { return nil }

        let frameOffset = startFrame - state.origin
        let byteOffset = UInt64(frameOffset * Int64(channels * MemoryLayout<Float>.size))
        let byteCount = Int(frameCount) * channels * MemoryLayout<Float>.size
        return meterLock.withLock {
            if let meterWindow, meterWindow.start == startFrame, meterWindow.end == endFrame {
                return meterWindow.peaks
            }
            do {
                if meterReader == nil { meterReader = try FileHandle(forReadingFrom: pcmURL) }
                guard let handle = meterReader else { return nil }
                try handle.seek(toOffset: byteOffset)
                guard let data = try handle.read(upToCount: byteCount), data.count == byteCount else { return nil }

                var peaks = Array(repeating: Float(0), count: channels)
                data.withUnsafeBytes { bytes in
                    for frame in 0..<Int(frameCount) {
                        let frameOffset = frame * channels
                        for channel in 0..<channels {
                            let sampleOffset = (frameOffset + channel) * MemoryLayout<Float>.size
                            let value: Float
                            if isIntegerPCM {
                                let integer = bytes.loadUnaligned(fromByteOffset: sampleOffset, as: Int32.self)
                                value = Float(Int32(littleEndian: integer)) / 2_147_483_648
                            } else {
                                value = bytes.loadUnaligned(fromByteOffset: sampleOffset, as: Float.self)
                            }
                            if value.isFinite { peaks[channel] = max(peaks[channel], abs(value)) }
                        }
                    }
                }
                meterWindow = (startFrame, endFrame, peaks)
                return peaks
            } catch {
                return nil
            }
        }
    }

    func requestPlayback(until seconds: Double) {
        lock.withLock { requestedUntil = seconds }
    }

    func requestWaveform(until seconds: Double) {
        lock.withLock { waveformRequestedUntil = seconds }
    }

    func cancel() {
        lock.withLock {
            cancelled = true
            if let process, process.isRunning { process.terminate() }
            if let rangeProcess, rangeProcess.isRunning { rangeProcess.terminate() }
        }
    }

    deinit {
        try? meterReader?.close()
        try? FileManager.default.removeItem(at: work)
    }

    /// Returns false when the first window requires the Forge speaker renderer.
    private func decodeAJOCTest(to writer: FileHandle) throws -> Bool {
        let output = work.appendingPathComponent("ajoctest-window.wav")
        let sampleRate = 48_000.0
        let stride = Int64(layout.channels * MemoryLayout<Float>.size)
        var cursor: Int64?
        while !isCancelled {
            let target = cursor.map { Double($0) / sampleRate } ?? startSeconds
            if cursor != nil {
                while !lock.withLock({ cancelled || max(requestedUntil, waveformRequestedUntil) > target }) {
                    Thread.sleep(forTimeInterval: 0.02)
                }
                if isCancelled { break }
            }
            // Keep enough audio buffered for the next renderer launch and its preroll.
            let windowDuration = cursor == nil ? 2.0 : target - startSeconds < 5 ? 4.0 : ADMVisualizationSession.priorityDuration
            let end = target + windowDuration
            let window = try DolbyAJOCWindow.decode(file: file, resources: resources, to: output,
                                                   presentation: ac4PresentationIndex, start: target,
                                                   end: end, renderSpeakers: true) { task in
                try lock.withLock {
                    if cancelled { throw CancellationError() }
                    try task.run()
                    process = task
                }
                task.waitUntilExit()
                try lock.withLock {
                    process = nil
                    if cancelled { throw CancellationError() }
                }
            }
            if let reason = window.unsupportedScene {
                guard cursor == nil else {
                    throw NSError(domain: "AC4AJOC", code: -12, userInfo: [NSLocalizedDescriptionKey:
                        "ajoctest 无法继续渲染当前声场：\(reason)"])
                }
                onLog?("ajoctest 不支持当前声场（\(reason)），改用 Dolby AC-4。", .warning)
                return false
            }
            if window.eof, window.originSeconds == nil, cursor != nil { return true }
            guard let seconds = window.originSeconds, let count = window.frames, count > 0 else {
                throw CocoaError(.fileReadCorruptFile)
            }
            let windowStart = Int64((seconds * sampleRate).rounded())
            let windowEnd = windowStart + count
            let nextFrame = cursor ?? max(windowStart, Int64((startSeconds * sampleRate).rounded(.down)))
            guard windowStart <= nextFrame, nextFrame < windowEnd else {
                throw NSError(domain: "AC4AJOC", code: -13, userInfo: [NSLocalizedDescriptionKey:
                    "ajoctest 分段 PCM 与播放时间线不连续。"])
            }
            let reader = try FileHandle(forReadingFrom: output)
            defer {
                try? reader.close()
                try? FileManager.default.removeItem(at: output)
            }
            let header = try Self.readAC4WaveHeader(reader)
            let (rate, channels) = header.withUnsafeBytes {
                (UInt32(littleEndian: $0.loadUnaligned(as: UInt32.self)),
                 UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: 4, as: UInt32.self)))
            }
            let dataOffset = try reader.offset()
            guard Double(rate) == sampleRate, channels == layout.channels,
                  try reader.seekToEnd() == dataOffset + UInt64(count * stride) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            try reader.seek(toOffset: dataOffset + UInt64((nextFrame - windowStart) * stride))
            if cursor == nil {
                lock.withLock {
                    origin = nextFrame
                    self.rate = sampleRate
                    activeAC4SpeakerRenderer = .ajoctest
                }
                onLog?("ajoctest 扬声器渲染 · 9.1.6", .info)
            }
            var frame = nextFrame
            while frame < windowEnd, !isCancelled {
                let chunk = min(4096, windowEnd - frame)
                guard let pcm = try reader.read(upToCount: Int(chunk * stride)), pcm.count == Int(chunk * stride) else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                // ajoctest has already put PCM in RenderLayout order.
                try writer.write(contentsOf: pcm)
                frame += chunk
                lock.withLock { frames = frame - origin }
            }
            cursor = frame
            if window.eof { return true }
        }
        throw CancellationError()
    }

    private func decode() {
        lock.withLock { timings["decodeWorker"] = Date.timeIntervalSinceReferenceDate }
        let task = Process(), output = Pipe(), errors = Pipe()
        var diagnosticReader: DispatchGroup?
        var reportedExit = false
        var writer: FileHandle?
        defer {
            if task.isRunning { task.terminate(); task.waitUntilExit() }
            if let range = lock.withLock({ rangeProcess }), range.isRunning { range.terminate(); range.waitUntilExit() }
            diagnosticReader?.wait()
            try? writer?.close()
            if lock.withLock({ cancelled }) {
                onLog?(task.processIdentifier > 0 ? "解码已取消；进程退出，退出码 \(task.terminationStatus)" : "解码已取消", .warning)
            }
            lock.withLock {
                process = nil; finished = true
                if rangeProcess?.isRunning == true { rangeProcess?.terminate() }
                rangeProcess = nil
            }
        }
        do {
            guard mpegHLayout != nil || decoder == .dolbyTrueHD || RenderEngine.speakerEngines.contains(decoder) else {
                throw NSError(domain: "PlaybackDecodeSession", code: 1,
                              userInfo: [NSLocalizedDescriptionKey: "Dolby JOC 对象引擎用于 ADM 重构，请使用对象音频播放链路。"])
            }
            try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
            guard FileManager.default.createFile(atPath: pcmURL.path, contents: nil) else {
                throw CocoaError(.fileWriteUnknown)
            }
            let pcmWriter = try FileHandle(forWritingTo: pcmURL)
            writer = pcmWriter
            let originURL = work.appendingPathComponent("audio-origin.json")
            let source = try isIntegerPCM && audioTrackIndex > 0
                ? JOCTrackInput.extract(file, ordinal: audioTrackIndex, resources: resources, work: work)
                : EB3Burst.decoderInput(file, in: work)
            if usesForgeAC4PCM {
                if ac4SpeakerRenderer == .ajoctest, try decodeAJOCTest(to: pcmWriter) { return }
                lock.withLock { activeAC4SpeakerRenderer = .dolbyAC4 }
                task.executableURL = resources.appendingPathComponent("SpecAC4/forge")
                let outputConfig = isAC4IMS ? "2.0" : (ac4OutputConfig ?? layout.name)
                let outputOption = outputConfig == "2.0" ? "channels=2" : "speakers=\(outputConfig)"
                task.arguments = ["decode", source.path, "-", "presentation=\(ac4PresentationIndex)",
                                  "strict", "drcmode=off", outputOption]
                onLog?("Dolby AC-4 解码 · \(layout.name)", .info)
            } else if let channelAudioInfo {
                task.executableURL = resources.appendingPathComponent("FFmpeg/ffmpeg")
                task.arguments = ["-hide_banner", "-nostdin", "-v", "info", "-guess_layout_max", "0"]
                    + TrueHDInput.rawDemuxerArguments(for: file)
                    + ["-i", source.path, "-map", "0:a:\(audioTrackIndex)", "-vn", "-sn", "-dn", "-c:a", "pcm_f32le", "-f", "f32le", "pipe:1"]
                onLog?("按源声道播放：\(channelAudioInfo.sourceLayout ?? "未声明布局") · \(layout.channelOrder)；\(channelAudioInfo.sampleRate) Hz", .info)
            } else if isAudioVivid {
                task.executableURL = AudioVividDecoder.executable(in: resources)
                task.arguments = ["stream", source.path, rawAudioVividSource ? "source" : layout.channelNames.joined(separator: ","),
                                  vividTimelineURL?.path ?? work.appendingPathComponent("vivid.timeline").path,
                                  vividSourcePCMURL?.path ?? work.appendingPathComponent("vivid-source.pcm").path]
            } else if let mpegHLayout, mpegHEngine == .mpegh3ddc, let mpegHObjectTimeline {
                task.executableURL = resources.appendingPathComponent(mpegHEngine.executable)
                task.arguments = [source.path, "--layout", String(mpegHLayout.cicp),
                                  "--timeline", mpegHObjectTimeline.url.path,
                                  "--objects", work.appendingPathComponent("objects.f32").path]
            } else if isIntegerPCM || decoder == .dolbyTrueHD {
                let input = work.appendingPathComponent("input.\(source.pathExtension)")
                // A symlink avoids copying a large source, including across volumes.
                try FileManager.default.createSymbolicLink(at: input, withDestinationURL: source)
                let executableName = decoder == .dolbyTrueHD ? TrueHDInput.decoderExecutableName : "eac3dec_helper"
                task.executableURL = resources.appendingPathComponent(executableName)
                task.arguments = ["--stream-pcm", "--dolby-root", resources.appendingPathComponent("DRPCore").path,
                                  "--format", decoder == .dolbyTrueHD ? "F32LE" : "S32LE", input.path, "-", layout.name]
                if decoder == .dolbyTrueHD {
                    task.arguments?.insert(contentsOf: [trueHDAtmos ? "--truehd-atmos" : "--truehd", "--track", String(audioTrackIndex)], at: 0)
                }
                // Random access needs the indexed syncframe preroll. Starting
                // at zero can stream raw E-AC-3 directly through the helper;
                // indexing a multi-gigabyte source first only delays playback.
                if isIntegerPCM && startSeconds > 0 {
                    let range = Process(), compressed = Pipe()
                    range.executableURL = resources.appendingPathComponent("SpecJOC/specjoc")
                    range.arguments = ["compressed-range", source.path, String(startSeconds), originURL.path]
                    // Two processes share the diagnostic descriptor. Passing
                    // the Pipe itself twice lets the first launch close its
                    // write handle before the second launch duplicates it.
                    range.standardOutput = compressed; range.standardError = errors.fileHandleForWriting
                    task.standardInput = compressed
                    task.arguments?.insert("--stdin-eac3", at: 0)
                    try lock.withLock {
                        if cancelled { throw CancellationError() }
                        try range.run(); rangeProcess = range
                    }
                }
                var environment = ProcessInfo.processInfo.environment
                // Reuse GStreamer's registry instead of rescanning every plugin on
                // every selection. The helper writes its registry atomically.
                let registry = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
                    .appendingPathComponent("com.xiaoliya.spatools/PlaybackRegistry")
                try FileManager.default.createDirectory(at: registry, withIntermediateDirectories: true)
                environment["TMPDIR"] = registry.path
                task.environment = environment
            } else {
                throw NSError(domain: "PlaybackDecodeSession", code: 3,
                              userInfo: [NSLocalizedDescriptionKey: "当前播放路径没有可用的解码器。"])
            }
            task.standardOutput = output
            task.standardError = errors
            onLog?("输入：\(file.path)\n启动：\(task.executableURL?.path ?? "")\n参数：\(task.arguments ?? [])", .info)
            try lock.withLock {
                if cancelled { throw CancellationError() }
                timings["processLaunch"] = Date.timeIntervalSinceReferenceDate
                try task.run()
                timings["processLaunched"] = Date.timeIntervalSinceReferenceDate
                process = task
            }
            let drain = DispatchGroup()
            drain.enter(); diagnosticReader = drain
            DispatchQueue.global(qos: .utility).async { [weak self] in
                defer { drain.leave() }
                let stream = EngineLogStream()
                while true {
                    let data = errors.fileHandleForReading.availableData
                    self?.lock.withLock {
                        self?.diagnostics.append(data)
                        // The upstream native testbench can report fatal errors
                        // without a failing exit code, including raw MHAS inputs.
                        if self?.mpegHLayout != nil, let self, self.failure == nil,
                           let range = String(decoding: self.diagnostics, as: UTF8.self).range(of: "\nfatal error:") {
                            self.failure = String(String(decoding: self.diagnostics, as: UTF8.self)[range.lowerBound...])
                        }
                        if let count = self?.diagnostics.count, count > 8192 {
                            self?.diagnostics.removeFirst(count - 8192)
                        }
                    }
                    let lines = stream.consume(data, final: data.isEmpty)
                    if !lines.isEmpty { self?.onLog?(lines.joined(separator: "\n"), .info) }
                    if data.isEmpty { break }
                }
            }
            let reader = output.fileHandleForReading
            var header = Data()
            if usesForgeAC4PCM {
                header = try Self.readAC4WaveHeader(reader)
            } else if let channelAudioInfo, !isAC4IMS, ac4OutputConfig == nil {
                // FFmpeg emits raw float PCM, with the input's channel count,
                // rate and order. No -ac, pan, upmix or target layout is applied.
                for value in [Int32(channelAudioInfo.sampleRate), Int32(channelAudioInfo.channels)] {
                    var word = value.littleEndian
                    withUnsafeBytes(of: &word) { header.append(contentsOf: $0) }
                }
            }
            while header.count < 8 {
                let block = try reader.read(upToCount: 8 - header.count) ?? Data()
                if block.isEmpty { break }
                header.append(block)
            }
            guard header.count == 8 else { throw CocoaError(.fileReadCorruptFile) }
            lock.withLock { timings["header"] = Date.timeIntervalSinceReferenceDate }
            let sampleRate = header.withUnsafeBytes { Int32(littleEndian: $0.loadUnaligned(as: Int32.self)) }
            let channels = header.withUnsafeBytes { Int32(littleEndian: $0.loadUnaligned(fromByteOffset: 4, as: Int32.self)) }
            guard (8000...(channelAudioInfo == nil ? 192000 : 768000)).contains(sampleRate), channels == layout.channels else {
                throw CocoaError(.fileReadCorruptFile)
            }
            onLog?("PCM header rate=\(sampleRate) channels=\(channels)", .info)
            if lock.withLock({ rangeProcess != nil }), isIntegerPCM {
                // The wrapper emits its header before reading compressed input.
                // Wait for the exact indexed source origin, never guess -ss PTS.
                while !FileManager.default.fileExists(atPath: originURL.path) {
                    if lock.withLock({ cancelled }) { return }
                    guard lock.withLock({ rangeProcess?.isRunning == true }) else { throw CocoaError(.fileReadCorruptFile) }
                    Thread.sleep(forTimeInterval: 0.005)
                }
                let info = try JSONSerialization.jsonObject(with: Data(contentsOf: originURL)) as? [String: NSNumber]
                guard let sourceOrigin = info?["originFrames"]?.doubleValue,
                      let sourceRate = info?["sampleRate"]?.doubleValue, sourceRate > 0 else { throw CocoaError(.fileReadCorruptFile) }
                lock.withLock { origin = Int64((sourceOrigin / sourceRate * Double(sampleRate)).rounded()) }
            }
            lock.withLock { rate = Double(sampleRate) }
            let ac4PCMChannelOrder = self.ac4PCMChannelOrder
            var pending = Data()
            var committed: Int64 = 0
            while !lock.withLock({ cancelled }) {
                if lock.withLock({ Double(origin + committed) / Double(sampleRate) >= max(requestedUntil, waveformRequestedUntil) }) {
                    Thread.sleep(forTimeInterval: 0.01); continue
                }
                let blockFrames = committed == 0 ? 512 : 4096
                let block = try reader.read(upToCount: blockFrames * layout.channels * 4) ?? Data()
                if block.isEmpty { break }
                pending.append(block)
                let size = pending.count / (layout.channels * 4) * (layout.channels * 4)
                guard size > 0 else { continue }
                if let channelOrder = ac4PCMChannelOrder {
                    let samples = pending.withUnsafeBytes { bytes -> [UInt32] in
                        var ordered = [UInt32]()
                        ordered.reserveCapacity(size / 4)
                        for frame in stride(from: 0, to: size, by: layout.channels * 4) {
                            for channel in channelOrder {
                                ordered.append(bytes.loadUnaligned(fromByteOffset: frame + channel * 4, as: UInt32.self))
                            }
                        }
                        return ordered
                    }
                    try writer?.write(contentsOf: samples.withUnsafeBytes { Data($0) })
                } else {
                    try writer?.write(contentsOf: pending.prefix(size))
                }
                pending.removeFirst(size)
                committed += Int64(size / (layout.channels * 4))
                lock.withLock { frames = committed }
            }
            if lock.withLock({ cancelled }) { return }
            task.waitUntilExit()
            diagnosticReader?.wait()
            onLog?("进程退出，退出码 \(task.terminationStatus)", task.terminationStatus == 0 ? .info : .error)
            reportedExit = true
            let seconds = Double(committed + origin) / Double(sampleRate)
            guard task.terminationStatus == 0, pending.isEmpty, committed > 0 else {
                throw NSError(domain: "PlaybackDecoder", code: Int(task.terminationStatus),
                              userInfo: [NSLocalizedDescriptionKey: "解码失败（退出码 \(task.terminationStatus)）。"])
            }
            if expectedDuration > 0, seconds + 0.25 < expectedDuration {
                throw NSError(domain: "PlaybackDecoder", code: -1, userInfo: [NSLocalizedDescriptionKey:
                    String(format: "解码不完整：源文件 %.3f 秒，PCM 仅 %.3f 秒。", expectedDuration, seconds)])
            }
        } catch {
            if task.isRunning { task.terminate(); task.waitUntilExit() }
            if let range = lock.withLock({ rangeProcess }), range.isRunning { range.terminate(); range.waitUntilExit() }
            diagnosticReader?.wait()
            if task.processIdentifier > 0, !reportedExit, !lock.withLock({ cancelled }) {
                onLog?("进程退出，退出码 \(task.terminationStatus)", .error)
            }
            lock.withLock {
                if !cancelled {
                    failure = error.localizedDescription + "\n" + String(decoding: diagnostics, as: UTF8.self)
                }
            }
            if !lock.withLock({ cancelled }) {
                onLog?(lock.withLock { failure } ?? error.localizedDescription, .error)
            }
        }
    }
}

/// Incrementally indexes native OAM updates in core sample time.
final class MPEGHObjectTimeline: @unchecked Sendable {
    private struct Keyframe {
        let sample: Int64
        let position: SIMD3<Double>
        let peak: Float
    }

    let url: URL
    private let lock = NSLock()
    private var offset: UInt64 = 0
    private var rate = 0.0
    private var nativeOAM = false
    private var hasPeaks = false
    private var containsBed = false
    var hasBed: Bool { lock.withLock { containsBed } }
    private var tracks: [[Keyframe]] = []

    init(url: URL) { self.url = url }

    func positions(at seconds: Double) -> [ADMObjectPosition] {
        lock.withLock {
            guard seconds.isFinite, seconds >= 0 else { return [] }
            readUpdates()
            guard rate > 0, seconds * rate < Double(Int64.max) else { return [] }
            let sample = Int64(seconds * rate)
            return tracks.enumerated().compactMap { index, track -> ADMObjectPosition? in
                guard let first = track.first, first.sample <= sample else { return nil }
                var low = 0
                var high = track.count
                while low < high {
                    let middle = (low + high) / 2
                    if track[middle].sample <= sample { low = middle + 1 } else { high = middle }
                }
                let current = track[low - 1]
                var position = current.position
                if low < track.count {
                    let next = track[low]
                    let fraction = Double(sample - current.sample) / Double(next.sample - current.sample)
                    position += (next.position - position) * fraction
                }
                let number = index + 1
                return ADMObjectPosition(id: "mpegH.\(number)", name: "Object \(number)",
                    x: position.x, y: position.y, z: position.z, level: current.peak, ordinal: number, roomHeightIsAbsolute: true)
            }
        }
    }

    private func readUpdates() {
        guard let file = try? FileHandle(forReadingFrom: url) else { return }
        defer { try? file.close() }
        do {
            try file.seek(toOffset: offset)
            while let bytes = try file.read(upToCount: 65_536), !bytes.isEmpty,
                  let lastNewline = bytes.lastIndex(of: 10) {
                let length = bytes.distance(from: bytes.startIndex, to: lastNewline) + 1
                offset += UInt64(length)
                for line in String(decoding: bytes.prefix(length), as: UTF8.self).split(separator: "\n") {
                    let fields = line.split(separator: ",")
                    if fields.first == "BED", fields.count == 2 { containsBed = (Int(fields[1]) ?? 0) > 0; continue }
                    if rate == 0 {
                        guard fields.count == 4, fields[0] == "MPEGH-OAM", ["1","2","3"].contains(fields[1]),
                              let rate = Double(fields[2]), rate.isFinite, rate > 0,
                              let count = Int(fields[3]), (1...128).contains(count) else { return }
                        nativeOAM = fields[1] != "1"
                        hasPeaks = fields[1] == "3"
                        self.rate = rate
                        tracks = Array(repeating: [], count: count)
                        continue
                    }
                    guard fields.count == (hasPeaks ? 11 : nativeOAM ? 10 : 6), let sample = Int64(fields[0]), sample >= 0,
                          let object = Int(fields[1]), (1...tracks.count).contains(object),
                          let azimuth = Double(fields[2]), let elevation = Double(fields[3]),
                          let radius = Double(fields[4]), azimuth.isFinite, elevation.isFinite,
                          radius.isFinite, radius > 0 else { continue }
                    let az = azimuth * .pi / 180
                    let el = elevation * .pi / 180
                    let distance = nativeOAM ? radius : radius / 16
                    let position = SIMD3(-sin(az) * cos(el), cos(az) * cos(el), sin(el)) * distance
                    let index = object - 1
                    if tracks[index].last.map({ $0.sample < sample }) ?? true {
                        tracks[index].append(Keyframe(sample: sample, position: position, peak: hasPeaks ? Float(fields[10]) ?? 0 : 1))
                    }
                }
                if bytes.count < 65_536 { break }
                try file.seek(toOffset: offset)
            }
        } catch {}
    }
}

extension PlaybackDecodeSession {
    /// Work on the feeder queue. A published PCM range always has matching
    /// object samples and the next interpolation endpoint on disk.
    func applyObjectControls(_ mix: inout [Float], at start: Int64,
                             muted: Set<String>, solo: Set<String>) throws {
        guard mpegHEngine == .mpegh3ddc, mpegHLayout != nil,
              !muted.isEmpty || !solo.isEmpty else { return }
        let data = try Data(contentsOf: work.appendingPathComponent("objects.gains"), options: .alwaysMapped)
        let channels = layout.channels
        let frames = mix.count / channels
        guard data.count >= 8, start >= 0 else { throw CocoaError(.fileReadCorruptFile) }
        try data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            let count = Int(bytes.loadUnaligned(as: UInt32.self))
            let stride = 8 + count * channels * 4
            let records = (bytes.count - 8) / stride
            guard (1...128).contains(count), bytes.loadUnaligned(fromByteOffset: 4, as: UInt32.self) == channels,
                  records > 0 else { throw CocoaError(.fileReadCorruptFile) }
            let chosen = (0..<count).filter { index in
                let id = "mpegH.\(index+1)"
                return solo.isEmpty ? muted.contains(id) : solo.contains(id) && !muted.contains(id)
            }
            func sample(_ i: Int) -> Int64 {
                bytes.loadUnaligned(fromByteOffset: 8 + i * stride, as: Int64.self)
            }
            var lo = 0, hi = records
            while lo < hi {
                let mid = (lo + hi) / 2
                if sample(mid) <= start { lo = mid + 1 } else { hi = mid }
            }
            guard lo > 0 else { throw CocoaError(.fileReadCorruptFile) }
            let file = try FileHandle(forReadingFrom: work.appendingPathComponent("objects.f32"))
            defer { try? file.close() }
            try file.seek(toOffset: UInt64(start) * UInt64(count * 4))
            let pcm = try file.read(upToCount: frames * count * 4) ?? Data()
            guard pcm.count == frames * count * 4 else { throw CocoaError(.fileReadCorruptFile) }
            if !solo.isEmpty { mix = Array(repeating: 0, count: mix.count) }
            let sign: Float = solo.isEmpty ? -1 : 1
            let gains = bytes.bindMemory(to: Float.self)
            try pcm.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
                let values = raw.bindMemory(to: Float.self)
                var offset = 0
                while offset < frames {
                    let first = sample(lo-1)
                    let next = lo < records ? sample(lo) : start + Int64(frames)
                    let end = Int(min(next-start,Int64(frames)))
                    guard end > offset, next > first else { throw CocoaError(.fileReadCorruptFile) }
                    for object in chosen {
                        let a = (16 + (lo-1)*stride)/4 + object*channels
                        let b = lo < records ? a + stride/4 : a
                        for channel in 0..<channels {
                            let gain = gains[a+channel]
                            let step = (gains[b+channel]-gain) / Float(next-first)
                            if gain == 0 && step == 0 { continue }
                            for i in offset..<end {
                                let g = gain + step * Float(start-first+Int64(i))
                                mix[i*channels+channel] += sign * values[i*count+object] * g
                            }
                        }
                    }
                    offset = end
                    lo += 1
                }
            }
        }
    }
}
