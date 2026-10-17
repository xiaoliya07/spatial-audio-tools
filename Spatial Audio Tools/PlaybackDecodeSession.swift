import Foundation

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
    let mpegHLayout: RASpeakerLayout?
    let isAudioVivid: Bool
    private let work: URL
    private let resources: URL
    private let expectedDuration: Double
    private let lock = NSLock()
    private var process: Process?
    private var rangeProcess: Process?
    private var origin: Int64 = 0
    private var requestedUntil = Double.infinity
    private var cancelled = false
    private var rate = 0.0
    private var frames: Int64 = 0
    private var finished = false
    private var failure: String?
    private var diagnostics = Data()
    private var timings: [String: TimeInterval] = [:]
    private let onLog: (@Sendable (String, OutputLogLevel) -> Void)?

    var startupTimings: [String: TimeInterval] { lock.withLock { timings } }

    init(file: URL, decoder: RenderEngine, layout: RenderLayout, duration: Double, resources: URL, startSeconds: Double = 0, mpegHLayout: RASpeakerLayout? = nil, isAudioVivid: Bool = false, onLog: (@Sendable (String, OutputLogLevel) -> Void)? = nil) {
        self.onLog = onLog
        self.isAudioVivid = isAudioVivid
        self.mpegHLayout = mpegHLayout
        self.startSeconds = startSeconds
        self.file = file
        self.decoder = decoder
        self.layout = layout
        self.resources = resources
        expectedDuration = duration
        isIntegerPCM = !isAudioVivid && mpegHLayout == nil && decoder == .dolbyReferencePlayer
        work = FileManager.default.temporaryDirectory.appendingPathComponent("Playback-\(UUID().uuidString)")
        pcmURL = work.appendingPathComponent("audio.pcm")
        DispatchQueue.global(qos: .userInitiated).async { self.decode() }
    }

    var snapshot: Snapshot {
        lock.withLock { Snapshot(rate: rate, origin: origin, frames: origin + frames, finished: finished, error: failure) }
    }

    func requestPlayback(until seconds: Double) {
        lock.withLock { requestedUntil = seconds }
    }

    func cancel() {
        lock.withLock {
            cancelled = true
            if let process, process.isRunning { process.terminate() }
            if let rangeProcess, rangeProcess.isRunning { rangeProcess.terminate() }
        }
    }

    deinit { try? FileManager.default.removeItem(at: work) }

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
            guard RenderEngine.speakerEngines.contains(decoder) else {
                throw NSError(domain: "PlaybackDecodeSession", code: 1,
                              userInfo: [NSLocalizedDescriptionKey: "Dolby 对象引擎用于 ADM 重构，请使用对象音频播放链路。"])
            }
            try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
            guard FileManager.default.createFile(atPath: pcmURL.path, contents: nil) else {
                throw CocoaError(.fileWriteUnknown)
            }
            writer = try FileHandle(forWritingTo: pcmURL)
            let originURL = work.appendingPathComponent("audio-origin.json")
            if isAudioVivid {
                task.executableURL = AudioVividDecoder.executable(in: resources)
                task.arguments = ["stream", file.path, layout.channelOrder]
            } else if let mpegHLayout {
                task.executableURL = resources.appendingPathComponent("MPEGH/ia_mpeghd_testbench")
                task.arguments = ["-ifile:\(file.path)", "-ofile:-", "-pcmsz:24", "-cicp:\(mpegHLayout.cicp)", "-stream:1"]
            } else if isIntegerPCM {
                let input = work.appendingPathComponent("input.\(file.pathExtension)")
                // A symlink avoids copying a large source, including across volumes.
                try FileManager.default.createSymbolicLink(at: input, withDestinationURL: file)
                task.executableURL = resources.appendingPathComponent("eac3dec_helper")
                task.arguments = ["--stream-pcm", "--dolby-root", resources.appendingPathComponent("DRPCore").path,
                                  "--format", "S32LE", input.path, "-", layout.name]
                if startSeconds > 0 || ["eac3", "ec3"].contains(file.pathExtension.lowercased()) {
                    let range = Process(), compressed = Pipe()
                    range.executableURL = resources.appendingPathComponent("SpecJOC/specjoc")
                    range.arguments = ["compressed-range", file.path, String(startSeconds), originURL.path]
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
                task.executableURL = resources.appendingPathComponent("CavernRenderer/CavernRenderer")
                task.arguments = ["-input", file.path, "-output", "-", "-target", layout.name,
                                  "-format", "PCM_LE", "-stream", "true"]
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
            while header.count < 8 {
                let block = try reader.read(upToCount: 8 - header.count) ?? Data()
                if block.isEmpty { break }
                header.append(block)
            }
            guard header.count == 8 else { throw CocoaError(.fileReadCorruptFile) }
            lock.withLock { timings["header"] = Date.timeIntervalSinceReferenceDate }
            let sampleRate = header.withUnsafeBytes { Int32(littleEndian: $0.loadUnaligned(as: Int32.self)) }
            let channels = header.withUnsafeBytes { Int32(littleEndian: $0.loadUnaligned(fromByteOffset: 4, as: Int32.self)) }
            guard (8000...192000).contains(sampleRate), channels == layout.channels else {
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
            var pending = Data()
            var committed: Int64 = 0
            while !lock.withLock({ cancelled }) {
                if lock.withLock({ Double(origin + committed) / Double(sampleRate) >= requestedUntil }) {
                    Thread.sleep(forTimeInterval: 0.01); continue
                }
                let blockFrames = committed == 0 ? 512 : 4096
                let block = try reader.read(upToCount: blockFrames * layout.channels * 4) ?? Data()
                if block.isEmpty { break }
                pending.append(block)
                let size = pending.count / (layout.channels * 4) * (layout.channels * 4)
                guard size > 0 else { continue }
                try writer?.write(contentsOf: pending.prefix(size))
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
