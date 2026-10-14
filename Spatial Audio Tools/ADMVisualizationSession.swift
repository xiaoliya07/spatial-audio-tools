import Foundation
import Combine

@MainActor
final class ADMMonitorState: ObservableObject {
    @Published var positions: [ADMObjectPosition] = []
    @Published var lfe: ADMObjectPosition?
    @Published var beds: [ADMObjectPosition] = []
    var bedRows: [ADMObjectPosition] {
        var rows = beds
        if let lfe { rows.insert(lfe, at: min(3, rows.count)) }
        return ADMObjectPosition.orderedBedChannels(rows)
    }
    var controlRows: [ADMObjectPosition] { bedRows + positions }
    @Published var muteBedObjects = false {
        didSet { if muteBedObjects != oldValue { onControlsChanged?() } }
    }
    @Published var status = "添加音频后显示 ADM 对象运动"
    @Published var requiresDolbyCompatibility = false
    @Published var frameProvider: (() -> [ADMObjectPosition])?
    @Published var isPlaying = false
    @Published private(set) var seekRevision = 0
    @Published var isPreparingSeek = false
    @Published var muted: Set<String> = []
    @Published var solo: Set<String> = []
    @Published private(set) var displayLevels: [String: Float] = [:]
    private var displayVisibility: [String: Float] = [:]
    /// Match the meter's -60 dBFS display floor; decoder residue is not an
    /// active object signal. This gate affects Renderer visuals, never PCM.
    nonisolated static let objectSignalFloor: Float = 0.001
    nonisolated static func visibleSignal(_ level: Float) -> Float {
        level.isFinite && level > objectSignalFloor ? level : 0
    }
    private var lastLevelUpdate = Date.timeIntervalSinceReferenceDate
    var onControlsChanged: (() -> Void)?

    func beginSeek() {
        seekRevision += 1
        isPreparingSeek = true
    }

    func setObject(_ id: String, soloMode: Bool, enabled: Bool) {
        guard !isAutomaticallyMuted(id) else { return }
        if soloMode {
            if enabled { solo.insert(id); muted.remove(id) } else { solo.remove(id) }
        } else {
            if enabled { muted.insert(id); solo.remove(id) } else { muted.remove(id) }
        }
        onControlsChanged?()
    }

    func applyingControls(_ positions: [ADMObjectPosition]) -> [ADMObjectPosition] {
        positions.map {
            var object = $0
            object.signalLevel = muted.contains(object.id) || (!solo.isEmpty && !solo.contains(object.id)) ? 0 : Self.visibleSignal(object.level)
            object.level = displayLevels[object.id] ?? 0
            object.visibility = displayVisibility[object.id] ?? 0
            object.bedMuted = muteBedObjects && object.matchesSpeakerBed
            return object
        }
    }

    func effectiveMuted(in positions: [ADMObjectPosition]) -> Set<String> {
        guard muteBedObjects else { return muted }
        return muted.union(bedRows.map(\.id)).union([ADMObjectPosition.lfeID])
            .union(positions.filter(\.matchesSpeakerBed).map(\.id))
    }

    func isAutomaticallyMuted(_ id: String) -> Bool {
        muteBedObjects && (id == ADMObjectPosition.lfeID || bedRows.contains { $0.id == id } ||
                           positions.contains { $0.id == id && $0.matchesSpeakerBed })
    }

    func controlIsActive(_ id: String, soloMode: Bool) -> Bool {
        if isAutomaticallyMuted(id) { return !soloMode }
        return (soloMode ? solo : muted).contains(id)
    }

    func updateLevels(_ positions: [ADMObjectPosition], beds: [ADMObjectPosition] = [], lfe: ADMObjectPosition? = nil) {
        let now = Date.timeIntervalSinceReferenceDate
        let dt = min(0.1, max(0.001, now - lastLevelUpdate)); lastLevelUpdate = now
        var next: [String: Float] = [:]
        var nextVisibility: [String: Float] = [:]
        let bedIDs = Set(beds.map(\.id) + (lfe.map { [$0.id] } ?? []))
        for object in positions + beds + (lfe.map { [$0] } ?? []) {
            let bedMuted = muteBedObjects && bedIDs.contains(object.id)
            let target: Float = bedMuted || muted.contains(object.id) || (!solo.isEmpty && !solo.contains(object.id)) ? 0 : object.level
            let previous = displayLevels[object.id] ?? 0
            let blend = Float(1 - exp(-dt / (target > previous ? 0.045 : 0.12)))
            let level = previous + (target - previous) * blend
            next[object.id] = level < 0.0001 ? 0 : level
            let visibleTarget: Float = Self.visibleSignal(target) > 0 ? 1 : 0
            let previousVisibility = displayVisibility[object.id] ?? 0
            let visibilityBlend = Float(1 - exp(-dt / (visibleTarget > previousVisibility ? 0.045 : 0.24)))
            nextVisibility[object.id] = previousVisibility + (visibleTarget - previousVisibility) * visibilityBlend
        }
        displayVisibility = nextVisibility
        displayLevels = next
    }

    func clear() {
        requiresDolbyCompatibility = false
        isPreparingSeek = false
        positions = []; beds = []; lfe = nil; displayLevels = [:]; displayVisibility = [:]; muted = []; solo = []
    }
}

enum ADMVisualizationEngine: String, CaseIterable, Identifiable, Sendable {
    case cavern = "Cavern"
    case openJOC = "OpenJOC"
    case dolby = "Dolby"
    var id: Self { self }
    var help: String {
        self == .dolby ? "依据公开 Dolby / ETSI 规范自行实现的实验引擎，非杜比官方 SDK 或认证实现；不调用其他 ADM 引擎。" : rawValue
    }
}

/// Independent ADM reconstruction with object PCM sidecar. No audio device output.
/// All file parsing happens on the worker. The UI only binary-searches committed
/// position blocks using its consumed PCM sample clock.
final class ADMVisualizationSession: @unchecked Sendable {
    static let priorityDuration = 15.0
    struct Snapshot {
        let positions: [ADMObjectPosition]
        let mixPositions: [ADMObjectPosition]
        let beds: [ADMObjectPosition]
        let lfe: ADMObjectPosition?
        let availableUntil: Double
        let processedUntil: Double
        let finished: Bool
        let error: String?
        let trimNotice: String?
        let requiresResearchCompatibility: Bool
        let objectCount: Int
    }
    let file: URL
    let startSeconds: Double
    let renderer: ADMVisualizationEngine
    let audio: ADMObjectAudio
    private let resources: URL
    private let priorityUntil: Double
    private let researchCompatibility: Bool
    private let work = FileManager.default.temporaryDirectory.appendingPathComponent("ADMMonitor-\(UUID().uuidString)")
    private let lock = NSLock()
    private var process: Process?
    private var prefixProcess: Process?
    private var cancelled = false
    private var finished = false
    private var failure: String?
    private var trimNotice: String?
    private var needsResearchCompatibility = false
    private var tracks: [ADMObjectTrack] = []
    private var bedTracks: [ADMObjectTrack] = []
    private var trackIndices: [String: Int] = [:]
    private var availableUntil = 0.0
    private var processedUntil = 0.0
    private var lastDemand = -Double.infinity

    init(file: URL, renderer: ADMVisualizationEngine, resources: URL, priorityUntil: Double = priorityDuration,
         researchCompatibility: Bool = false, startSeconds: Double = 0) {
        self.startSeconds = startSeconds
        self.file = file; self.renderer = renderer; self.resources = resources
        self.priorityUntil = priorityUntil.isFinite ? max(Self.priorityDuration, priorityUntil) : Self.priorityDuration
        self.researchCompatibility = researchCompatibility
        audio = ADMObjectAudio(url: work.appendingPathComponent("objects.pcm"))
        DispatchQueue.global(qos: .userInitiated).async { self.reconstruct() }
    }

    func snapshot(at time: Double) -> Snapshot {
        lock.withLock {
            let ready = failure == nil && !cancelled && time <= availableUntil + 0.00002
            let peaks = audio.peaks(at: time)
            let positions = ready ? tracks.enumerated().compactMap { index, track -> ADMObjectPosition? in
                guard var point = track.position(at: time) else { return nil }
                point.ordinal = index + 1
                point.level = peaks.indices.contains(index) ? peaks[index] : 0
                return point
            } : []
            let lfe: ADMObjectPosition? = ready && audio.snapshot.hasLFE ?
                ADMObjectPosition(id: ADMObjectPosition.lfeID, name: "LFE", x: 0, y: 0, z: 0,
                                  level: audio.peaks(at: time, includingLFE: true).last ?? 0) : nil
            let beds: [ADMObjectPosition] = ready ? bedTracks.enumerated().compactMap { index, track in
                guard var point = track.position(at: time) else { return nil }
                point.ordinal = tracks.count + index + 1
                point.level = peaks.indices.contains(point.ordinal - 1) ? peaks[point.ordinal - 1] : 0
                return point
            } : []
            return Snapshot(positions: positions,
                            mixPositions: positions + beds, beds: beds,
                            lfe: lfe,
                            availableUntil: availableUntil, processedUntil: max(processedUntil, availableUntil), finished: finished,
                            error: failure, trimNotice: trimNotice, requiresResearchCompatibility: needsResearchCompatibility, objectCount: tracks.count)
        }
    }

    func requestPlayback(until seconds: Double) {
        guard renderer == .dolby, !ADMBWFInput.containsADM(file) else { return }
        let changed = lock.withLock { () -> Bool in
            guard abs(seconds - lastDemand) >= 1 else { return false }
            lastDemand = seconds; return true
        }
        guard changed else { return }
        // Write a bounded lookahead demand, so long recordings do not eagerly
        // turn tens of gigabytes of compressed audio into unused PCM caches.
        try? FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        try? JSONSerialization.data(withJSONObject: ["untilSeconds": seconds])
            .write(to: work.appendingPathComponent("playback-demand.json"), options: .atomic)
    }

    func audioPeaks(at time: Double) -> [Float] { audio.peaks(at: time) }

    func cancel() {
        lock.withLock {
            cancelled = true
            if process?.isRunning == true { process?.terminate() }
            if prefixProcess?.isRunning == true { prefixProcess?.terminate() }
        }
    }

    private func commit(_ timeline: ADMObjectTimeline, mergingReplay: Bool = false) {
        lock.withLock {
            guard !cancelled else { return }
            for incoming in timeline.tracks {
                if let index = trackIndices[incoming.id] {
                    if mergingReplay {
                        // The full replay overlaps a priority prefix. Keep its
                        // future blocks available during handover and replace
                        // duplicate timestamps with authoritative full blocks.
                        if let first = incoming.blocks.first, let last = tracks[index].blocks.last,
                           first.start >= last.start {
                            // Continuous windows only overlap the final block.
                            if first.start == last.start {
                                tracks[index].blocks[tracks[index].blocks.count - 1] = first
                                tracks[index].blocks.append(contentsOf: incoming.blocks.dropFirst())
                            } else { tracks[index].blocks.append(contentsOf: incoming.blocks) }
                        } else {
                            // Merge a full admitted timeline with its prefix in
                            // linear time; per-block insertions shift the whole array.
                            let existing = tracks[index].blocks
                            var merged: [ADMObjectBlock] = []
                            merged.reserveCapacity(existing.count + incoming.blocks.count)
                            var old = 0, new = 0
                            while old < existing.count && new < incoming.blocks.count {
                                if existing[old].start < incoming.blocks[new].start {
                                    merged.append(existing[old]); old += 1
                                } else {
                                    if existing[old].start == incoming.blocks[new].start { old += 1 }
                                    merged.append(incoming.blocks[new]); new += 1
                                }
                            }
                            merged.append(contentsOf: existing.dropFirst(old))
                            merged.append(contentsOf: incoming.blocks.dropFirst(new))
                            tracks[index].blocks = merged
                        }
                    } else { tracks[index].blocks.append(contentsOf: incoming.blocks) }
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
            // Identify retained scratch caches when diagnosing a long recording.
            try Data(file.path.utf8).write(to: work.appendingPathComponent("source-url.txt"), options: .atomic)
            if let input = try ADMBWFInput(url: file) {
                try input.load(cancelled: { self.lock.withLock { self.cancelled } }, commit: { timeline, beds in
                    self.lock.withLock { self.bedTracks = beds }
                    self.commit(timeline)
                }, append: { try self.audio.append($0) })
                return
            }
            let metadata = work.appendingPathComponent(renderer == .cavern ? "objects.admstream" : "objects.xml")
            let logURL = work.appendingPathComponent("engine.log")
            FileManager.default.createFile(atPath: logURL.path, contents: nil)
            log = try FileHandle(forWritingTo: logURL)
            task.standardOutput = log; task.standardError = log
            if renderer == .dolby {
                task.executableURL = resources.appendingPathComponent("SpecJOC/specjoc")
                task.arguments = ["monitor", file.path, work.path, String(priorityUntil)]
                if startSeconds > 0 { task.arguments?.append(contentsOf: ["--start-seconds", String(startSeconds)]) }
                if researchCompatibility { task.arguments?.append("--research-allow-missing-codecdata") }
            } else if renderer == .cavern {
                task.executableURL = resources.appendingPathComponent("CavernRenderer/CavernRenderer")
                task.arguments = ["-input", file.path, "-output", metadata.path, "-format", "ADM_BWF", "-metadata-only", "true", "-object-pcm", "true"]
            } else {
                task.executableURL = resources.appendingPathComponent("OpenJOC/openjoc")
                task.arguments = ["export-adm", file.path, "-o", metadata.path, "--adm-policy", "strict", "--metadata-only", "--metadata-progress", "--monitor-stream", work.appendingPathComponent("objects.admstream").path, "--no-progress"]
                var environment = ProcessInfo.processInfo.environment
                environment["PATH"] = resources.appendingPathComponent("OpenJOC").path + ":" + (environment["PATH"] ?? "/usr/bin:/bin")
                task.environment = environment
            }
            try lock.withLock {
                if cancelled { throw CancellationError() }
                try task.run(); process = task
            }
            if renderer == .dolby { try readDolby(task: task, logURL: logURL) }
            else if renderer == .cavern { try readCavern(metadata, task: task) }
            else {
                // Full-file admission runs concurrently with a short prefix.
                // The prefix publishes exact initial samples and positions;
                // the full replay skips those samples instead of duplicating them.
                try? reconstructPrefix()
                let progressReader = try FileHandle(forReadingFrom: logURL)
                defer { try? progressReader.close() }
                var pending = Data()
                var stream: FileHandle?
                var streamPending = Data()
                var replayFrames: Int64 = 0
                defer { try? stream?.close() }
                while task.isRunning, !lock.withLock({ cancelled }) {
                    try readProgress(progressReader, pending: &pending)
                    // Drain available records before sleeping. A fixed 256 KiB
                    // per 25 ms throttled object PCM and long-seek readiness.
                    while !lock.withLock({ cancelled }),
                          try readRecords(work.appendingPathComponent("objects.admstream"), reader: &stream, pending: &streamPending, replayFrames: &replayFrames) > 0 { }
                    Thread.sleep(forTimeInterval: 0.025)
                }
                try readProgress(progressReader, pending: &pending)
                while try readRecords(work.appendingPathComponent("objects.admstream"), reader: &stream, pending: &streamPending, replayFrames: &replayFrames) > 0 { }
                task.waitUntilExit()
                if !lock.withLock({ cancelled }), task.terminationStatus == 0, lock.withLock({ tracks.isEmpty }) {
                    commit(try ADMObjectTimeline.read(xml: metadata))
                }
            }
            task.waitUntilExit()
            if !lock.withLock({ cancelled }), task.terminationStatus != 0 {
                let diagnostics = String(decoding: (try? Data(contentsOf: logURL).suffix(8192)) ?? Data(), as: UTF8.self)
                let compatible = renderer == .dolby && !researchCompatibility && Self.onlyMissingCodecData(diagnostics)
                lock.withLock { needsResearchCompatibility = compatible }
                let message = compatible
                    ? "此文件的 JOC/OAMD 缺少 codecdatae。请开启兼容模式并重试；此模式仅允许这一已知差异。"
                    : "\(renderer.rawValue) 无法解析此文件的 ADM 对象：\(diagnostics)"
                throw NSError(domain: "ADMMonitor", code: Int(task.terminationStatus), userInfo: [NSLocalizedDescriptionKey:
                    message])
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

    static func onlyMissingCodecData(_ diagnostics: String) -> Bool {
        let prefix = "EMDF configuration does not meet TS 103 420 Table 56: "
        guard let start = diagnostics.range(of: prefix),
              let end = diagnostics.range(of: ". Research mode is explicit", range: start.upperBound..<diagnostics.endIndex) else { return false }
        let issues = diagnostics[start.upperBound..<end.lowerBound].split(separator: ";").map {
            $0.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return !issues.isEmpty && issues.allSatisfy { ["JOC: codecdatae must be 1", "OAMD: codecdatae must be 1"].contains($0) }
    }

    private func readDolby(task: Process, logURL: URL) throws {
        let progress = try FileHandle(forReadingFrom: logURL)
        var prefixReader: FileHandle?, fullReader: FileHandle?
        var progressPending = Data(), prefixPending = Data(), fullPending = Data()
        var replayFrames: Int64 = 0
        var originRead = startSeconds == 0
        defer { try? progress.close(); try? prefixReader?.close(); try? fullReader?.close() }
        let prefixURL = work.appendingPathComponent("prefix.admstream")
        let fullURL = work.appendingPathComponent("objects.admstream")
        while !lock.withLock({ cancelled }) {
            try readProgress(progress, pending: &progressPending)
            if !originRead {
                let originURL = work.appendingPathComponent("audio-origin.json")
                if let data = try? Data(contentsOf: originURL),
                   let origin = try JSONSerialization.jsonObject(with: data) as? [String: NSNumber],
                   let sample = origin["originFrames"]?.int64Value {
                    try audio.setOrigin(sample); replayFrames = sample; originRead = true
                } else if task.isRunning { Thread.sleep(forTimeInterval: 0.005); continue }
            }
            // Drain the published prefix before processing overlapping full PCM.
            while try readRecords(prefixURL, reader: &prefixReader, pending: &prefixPending) > 0 { }
            while try readRecords(fullURL, reader: &fullReader, pending: &fullPending, replayFrames: &replayFrames) > 0 { }
            if !task.isRunning {
                // Process completion may race the preceding read. Drain once more.
                while try readRecords(prefixURL, reader: &prefixReader, pending: &prefixPending) > 0 { }
                while try readRecords(fullURL, reader: &fullReader, pending: &fullPending, replayFrames: &replayFrames) > 0 { }
                if task.terminationStatus == 0 {
                    guard prefixPending.isEmpty, fullPending.isEmpty, audio.snapshot.frames > 0 else {
                        throw CocoaError(.fileReadCorruptFile)
                    }
                }
                break
            }
            Thread.sleep(forTimeInterval: 0.025)
        }
    }

    private func readProgress(_ reader: FileHandle, pending: inout Data) throws {
        pending.append(try reader.read(upToCount: 65_536) ?? Data())
        while let newline = pending.firstIndex(of: 10) {
            let line = String(decoding: pending[..<newline], as: UTF8.self)
            pending.removeSubrange(...newline)
            if (line.hasPrefix("metadata_seconds=") || line.hasPrefix("metadata_scan_seconds=")),
               let value = line.split(separator: "=", maxSplits: 1).last,
               let seconds = Double(value), seconds.isFinite, seconds >= 0 {
                lock.withLock { processedUntil = max(processedUntil, seconds) }
            } else if line.hasPrefix("monitor_trim_notice=") {
                let notice = String(line.dropFirst("monitor_trim_notice=".count))
                lock.withLock { trimNotice = notice }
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
            let count = try readRecords(url, reader: &reader, pending: &pending)
            if count == 0 {
                if !task.isRunning {
                    guard pending.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
                    break
                }
                Thread.sleep(forTimeInterval: 0.025)
            }
        }
    }

    private func reconstructPrefix() throws {
        let input = work.appendingPathComponent("prefix.ec3")
        let extract = Process()
        extract.executableURL = resources.appendingPathComponent("OpenJOC/ffmpeg")
        extract.arguments = ["-v", "error", "-nostdin", "-y", "-i", file.path,
                             "-t", String(priorityUntil), "-map", "0:a:0", "-c:a", "copy", "-f", "eac3", input.path]
        extract.standardOutput = FileHandle.nullDevice
        extract.standardError = FileHandle.nullDevice
        try lock.withLock {
            if cancelled { throw CancellationError() }
            try extract.run(); prefixProcess = extract
        }
        extract.waitUntilExit()
        guard extract.terminationStatus == 0 else { return }
        let task = Process()
        task.executableURL = resources.appendingPathComponent("OpenJOC/openjoc")
        let streamURL = work.appendingPathComponent("prefix.admstream")
        task.arguments = ["export-adm", input.path, "-o", work.appendingPathComponent("prefix.xml").path,
                          "--adm-policy", "strict", "--metadata-only", "--monitor-stream", streamURL.path, "--no-progress"]
        task.standardOutput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        try lock.withLock {
            if cancelled { throw CancellationError() }
            try task.run(); prefixProcess = task
        }
        var reader: FileHandle?, pending = Data()
        defer { try? reader?.close(); lock.withLock { prefixProcess = nil } }
        while task.isRunning, !lock.withLock({ cancelled }) {
            try readRecords(streamURL, reader: &reader, pending: &pending)
            Thread.sleep(forTimeInterval: 0.01)
        }
        while try readRecords(streamURL, reader: &reader, pending: &pending) > 0 { }
        task.waitUntilExit()
    }

    @discardableResult private func readRecords(_ url: URL, reader: inout FileHandle?, pending: inout Data) throws -> Int {
        var replayFrames: Int64 = -1
        return try readRecords(url, reader: &reader, pending: &pending, replayFrames: &replayFrames)
    }

    @discardableResult private func readRecords(_ url: URL, reader: inout FileHandle?, pending: inout Data,
                                                replayFrames: inout Int64) throws -> Int {
            if reader == nil, FileManager.default.fileExists(atPath: url.path) { reader = try FileHandle(forReadingFrom: url) }
            let data = try reader?.read(upToCount: 262_144) ?? Data()
            pending.append(data)
            var consumed = 0
            while pending.count - consumed >= 4 {
                let header = pending.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: consumed, as: UInt32.self)) }
                let isPCM = header & 0x80000000 != 0
                let length = Int(header & 0x7fffffff)
                guard length > 0, length <= 1_073_741_824 else { throw CocoaError(.fileReadCorruptFile) }
                guard pending.count - consumed - 4 >= length else { break }
                // Data.removeFirst preserves a nonzero collection startIndex.
                // Unsafe-buffer offsets are relative; subdata ranges are not.
                let first = pending.startIndex + consumed + 4
                let xml = pending.subdata(in: first..<(first + length))
                if isPCM {
                    guard xml.count >= 16 else { throw CocoaError(.fileReadCorruptFile) }
                    let frames = xml.withUnsafeBytes { Int64(UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: 8, as: UInt32.self))) }
                    let skip = replayFrames >= 0 ? max(0, audio.snapshot.frames - replayFrames) : 0
                    try audio.append(xml, skippingFrames: Int(min(frames, skip)))
                    if replayFrames >= 0 { replayFrames += frames }
                } else {
                    commit(try ADMObjectTimeline.read(data: xml), mergingReplay: replayFrames >= 0)
                }
                consumed += 4 + length
            }
            if consumed > 0 { pending.removeFirst(consumed) }
            return data.count
    }

    deinit { try? FileManager.default.removeItem(at: work) }
}
