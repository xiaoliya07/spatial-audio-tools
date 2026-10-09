import Foundation

/// Decodes ahead into a temporary PCM file. Playback reads only committed frames,
/// so starting and seeking never wait for the whole song to finish decoding.
final class PlaybackDecodeSession: @unchecked Sendable {
    struct Snapshot {
        let rate: Double
        let frames: Int64
        let finished: Bool
        let error: String?
    }

    let file: URL
    let decoder: RenderEngine
    let layout: RenderLayout
    let pcmURL: URL
    let isIntegerPCM: Bool
    private let work: URL
    private let resources: URL
    private let expectedDuration: Double
    private let lock = NSLock()
    private var process: Process?
    private var cancelled = false
    private var rate = 0.0
    private var frames: Int64 = 0
    private var finished = false
    private var failure: String?
    private var diagnostics = Data()
    private var timings: [String: TimeInterval] = [:]

    var startupTimings: [String: TimeInterval] { lock.withLock { timings } }

    init(file: URL, decoder: RenderEngine, layout: RenderLayout, duration: Double, resources: URL) {
        self.file = file
        self.decoder = decoder
        self.layout = layout
        self.resources = resources
        expectedDuration = duration
        isIntegerPCM = decoder == .dolbyReferencePlayer
        work = FileManager.default.temporaryDirectory.appendingPathComponent("Playback-\(UUID().uuidString)")
        pcmURL = work.appendingPathComponent("audio.pcm")
        DispatchQueue.global(qos: .userInitiated).async { self.decode() }
    }

    var snapshot: Snapshot {
        lock.withLock { Snapshot(rate: rate, frames: frames, finished: finished, error: failure) }
    }

    func cancel() {
        lock.withLock {
            cancelled = true
            if let process, process.isRunning { process.terminate() }
        }
    }

    deinit { try? FileManager.default.removeItem(at: work) }

    private func decode() {
        lock.withLock { timings["decodeWorker"] = Date.timeIntervalSinceReferenceDate }
        let task = Process(), output = Pipe(), errors = Pipe()
        var writer: FileHandle?
        defer {
            try? writer?.close()
            errors.fileHandleForReading.readabilityHandler = nil
            lock.withLock { process = nil; finished = true }
        }
        do {
            try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
            guard FileManager.default.createFile(atPath: pcmURL.path, contents: nil) else {
                throw CocoaError(.fileWriteUnknown)
            }
            writer = try FileHandle(forWritingTo: pcmURL)
            if isIntegerPCM {
                let input = work.appendingPathComponent("input.\(file.pathExtension)")
                // A symlink avoids copying a large source, including across volumes.
                try FileManager.default.createSymbolicLink(at: input, withDestinationURL: file)
                task.executableURL = resources.appendingPathComponent("eac3dec_helper")
                task.arguments = ["--stream-pcm", "--dolby-root", resources.appendingPathComponent("DRPCore").path,
                                  "--format", "S32LE", input.path, "-", layout.name]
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
            errors.fileHandleForReading.readabilityHandler = { [weak self] handle in
                let data = handle.availableData
                self?.lock.withLock {
                    self?.diagnostics.append(data)
                    if let count = self?.diagnostics.count, count > 8192 {
                        self?.diagnostics.removeFirst(count - 8192)
                    }
                }
            }
            try lock.withLock {
                if cancelled { throw CancellationError() }
                timings["processLaunch"] = Date.timeIntervalSinceReferenceDate
                try task.run()
                timings["processLaunched"] = Date.timeIntervalSinceReferenceDate
                process = task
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
            lock.withLock { rate = Double(sampleRate) }
            var pending = Data()
            var committed: Int64 = 0
            while !lock.withLock({ cancelled }) {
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
            let seconds = Double(committed) / Double(sampleRate)
            guard task.terminationStatus == 0, pending.isEmpty, committed > 0 else {
                throw NSError(domain: "PlaybackDecoder", code: Int(task.terminationStatus),
                              userInfo: [NSLocalizedDescriptionKey: "解码失败（退出码 \(task.terminationStatus)）。"])
            }
            if expectedDuration > 0, seconds + 0.25 < expectedDuration {
                throw NSError(domain: "PlaybackDecoder", code: -1, userInfo: [NSLocalizedDescriptionKey:
                    String(format: "解码不完整：源文件 %.3f 秒，PCM 仅 %.3f 秒。", expectedDuration, seconds)])
            }
        } catch {
            lock.withLock {
                if task.isRunning { task.terminate() }
                if !cancelled {
                    failure = error.localizedDescription + "\n" + String(decoding: diagnostics, as: UTF8.self)
                }
            }
            if task.isRunning { task.waitUntilExit() }
        }
    }
}
