import Foundation
import Combine

@MainActor
final class ADMMonitorState: ObservableObject {
    @Published var positions: [ADMObjectPosition] = []
    @Published var status = "添加音频后显示 ADM 对象运动"
    @Published var frameProvider: (() -> [ADMObjectPosition])?
    @Published var isPlaying = false
}

enum ADMVisualizationEngine: String, CaseIterable, Identifiable, Sendable {
    case cavern = "Cavern"
    case openJOC = "OpenJOC"
    var id: Self { self }
}

/// Independent, silent metadata reconstruction. No AVAudioEngine/PCM output.
/// All file parsing happens on the worker. The UI only binary-searches committed
/// position blocks using its consumed PCM sample clock.
final class ADMVisualizationSession: @unchecked Sendable {
    struct Snapshot {
        let positions: [ADMObjectPosition]
        let availableUntil: Double
        let processedUntil: Double
        let finished: Bool
        let error: String?
        let objectCount: Int
    }
    let file: URL
    let renderer: ADMVisualizationEngine
    private let resources: URL
    private let work = FileManager.default.temporaryDirectory.appendingPathComponent("ADMMonitor-\(UUID().uuidString)")
    private let lock = NSLock()
    private var process: Process?
    private var cancelled = false
    private var finished = false
    private var failure: String?
    private var tracks: [ADMObjectTrack] = []
    private var trackIndices: [String: Int] = [:]
    private var availableUntil = 0.0
    private var processedUntil = 0.0

    init(file: URL, renderer: ADMVisualizationEngine, resources: URL) {
        self.file = file; self.renderer = renderer; self.resources = resources
        DispatchQueue.global(qos: .utility).async { self.reconstruct() }
    }

    func snapshot(at time: Double) -> Snapshot {
        lock.withLock {
            let ready = failure == nil && !cancelled && time <= availableUntil + 0.00002
            return Snapshot(positions: ready ? tracks.compactMap { $0.position(at: time) } : [],
                            availableUntil: availableUntil, processedUntil: max(processedUntil, availableUntil), finished: finished, error: failure, objectCount: tracks.count)
        }
    }

    func cancel() {
        lock.withLock {
            cancelled = true
            if process?.isRunning == true { process?.terminate() }
        }
    }

    private func commit(_ timeline: ADMObjectTimeline) {
        lock.withLock {
            guard !cancelled else { return }
            for incoming in timeline.tracks {
                if let index = trackIndices[incoming.id] {
                    tracks[index].blocks.append(contentsOf: incoming.blocks)
                } else {
                    trackIndices[incoming.id] = tracks.count
                    tracks.append(incoming)
                }
            }
            availableUntil = max(availableUntil, timeline.availableUntil)
        }
    }

    private func reconstruct() {
        let task = Process()
        var log: FileHandle?
        defer {
            try? log?.close()
            lock.withLock { process = nil; finished = true }
        }
        do {
            try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
            let metadata = work.appendingPathComponent(renderer == .cavern ? "objects.admstream" : "objects.xml")
            let logURL = work.appendingPathComponent("engine.log")
            FileManager.default.createFile(atPath: logURL.path, contents: nil)
            log = try FileHandle(forWritingTo: logURL)
            task.standardOutput = log; task.standardError = log
            if renderer == .cavern {
                task.executableURL = resources.appendingPathComponent("CavernRenderer/CavernRenderer")
                task.arguments = ["-input", file.path, "-output", metadata.path, "-format", "ADM_BWF", "-metadata-only", "true"]
            } else {
                task.executableURL = resources.appendingPathComponent("OpenJOC/openjoc")
                task.arguments = ["export-adm", file.path, "-o", metadata.path, "--adm-policy", "strict", "--metadata-only", "--metadata-progress", "--no-progress"]
                var environment = ProcessInfo.processInfo.environment
                environment["PATH"] = resources.appendingPathComponent("OpenJOC").path + ":" + (environment["PATH"] ?? "/usr/bin:/bin")
                task.environment = environment
            }
            try lock.withLock {
                if cancelled { throw CancellationError() }
                try task.run(); process = task
            }
            if renderer == .cavern { try readCavern(metadata, task: task) }
            else {
                let progressReader = try FileHandle(forReadingFrom: logURL)
                defer { try? progressReader.close() }
                var pending = Data()
                while task.isRunning, !lock.withLock({ cancelled }) {
                    try readProgress(progressReader, pending: &pending)
                    Thread.sleep(forTimeInterval: 0.025)
                }
                try readProgress(progressReader, pending: &pending)
                task.waitUntilExit()
                if !lock.withLock({ cancelled }), task.terminationStatus == 0 {
                    commit(try ADMObjectTimeline.read(xml: metadata))
                }
            }
            task.waitUntilExit()
            if !lock.withLock({ cancelled }), task.terminationStatus != 0 {
                let diagnostics = String(decoding: (try? Data(contentsOf: logURL).suffix(8192)) ?? Data(), as: UTF8.self)
                throw NSError(domain: "ADMMonitor", code: Int(task.terminationStatus), userInfo: [NSLocalizedDescriptionKey:
                    "\(renderer.rawValue) 无法解析此文件的 ADM 对象：\(diagnostics)"])
            }
            if !lock.withLock({ cancelled }), lock.withLock({ availableUntil <= 0 }) {
                throw NSError(domain: "ADMMonitor", code: -1, userInfo: [NSLocalizedDescriptionKey: "引擎没有输出有效的 ADM 时间线。"])
            }
        } catch {
            lock.withLock {
                if task.isRunning { task.terminate() }
                if !cancelled { failure = error.localizedDescription; tracks = []; trackIndices = [:] }
            }
            if task.isRunning { task.waitUntilExit() }
        }
    }

    private func readProgress(_ reader: FileHandle, pending: inout Data) throws {
        pending.append(try reader.read(upToCount: 65_536) ?? Data())
        while let newline = pending.firstIndex(of: 10) {
            let line = String(decoding: pending[..<newline], as: UTF8.self)
            pending.removeSubrange(...newline)
            if line.hasPrefix("metadata_seconds="),
               let seconds = Double(line.dropFirst("metadata_seconds=".count)), seconds.isFinite, seconds >= 0 {
                lock.withLock { processedUntil = max(processedUntil, seconds) }
            }
        }
        // Unrelated diagnostic records must not create an unbounded buffer.
        if pending.count > 4096 { pending.removeAll(keepingCapacity: true) }
    }

    private func readCavern(_ url: URL, task: Process) throws {
        var reader: FileHandle?
        defer { try? reader?.close() }
        var pending = Data()
        while !lock.withLock({ cancelled }) {
            if reader == nil, FileManager.default.fileExists(atPath: url.path) { reader = try FileHandle(forReadingFrom: url) }
            let data = try reader?.read(upToCount: 262_144) ?? Data()
            pending.append(data)
            var consumed = 0
            while pending.count - consumed >= 4 {
                let length = pending.withUnsafeBytes { Int(UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: consumed, as: UInt32.self))) }
                guard length > 0, length <= 16_777_216 else { throw CocoaError(.fileReadCorruptFile) }
                guard pending.count - consumed - 4 >= length else { break }
                // Data.removeFirst preserves a nonzero collection startIndex.
                // Unsafe-buffer offsets are relative; subdata ranges are not.
                let first = pending.startIndex + consumed + 4
                let xml = pending.subdata(in: first..<(first + length))
                commit(try ADMObjectTimeline.read(data: xml))
                consumed += 4 + length
            }
            if consumed > 0 { pending.removeFirst(consumed) }
            if data.isEmpty {
                if !task.isRunning {
                    guard pending.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
                    break
                }
                Thread.sleep(forTimeInterval: 0.025)
            }
        }
    }

    deinit { try? FileManager.default.removeItem(at: work) }
}
