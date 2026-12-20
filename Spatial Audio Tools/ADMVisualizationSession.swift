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
    @Published var coreMuted: Set<String> = []
    @Published var coreSolo: Set<String> = []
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
        var automatic = Set(positions.filter(\.matchesSpeakerBed).map(\.id))
        if lfe != nil { automatic.insert(ADMObjectPosition.lfeID) }
        return muted.union(automatic)
    }

    func isAutomaticallyMuted(_ id: String) -> Bool {
        muteBedObjects && (id == ADMObjectPosition.lfeID && lfe != nil ||
            (positions + beds).contains { $0.id == id && $0.matchesSpeakerBed })
    }

    func controlIsActive(_ id: String, soloMode: Bool) -> Bool {
        if isAutomaticallyMuted(id) { return !soloMode }
        return (soloMode ? solo : muted).contains(id)
    }

    func updateLevels(_ positions: [ADMObjectPosition], beds: [ADMObjectPosition] = [], lfe: ADMObjectPosition? = nil,
                      interval: TimeInterval? = nil) {
        let now = Date.timeIntervalSinceReferenceDate
        let dt = min(0.1, max(0.001, interval ?? (now - lastLevelUpdate))); lastLevelUpdate = now
        var next: [String: Float] = [:]
        var nextVisibility: [String: Float] = [:]
        var automaticallyMutedObjectIDs = muteBedObjects
            ? Set((positions + beds + (lfe.map { [$0] } ?? [])).filter(\.matchesSpeakerBed).map(\.id)) : []
        if muteBedObjects, lfe != nil { automaticallyMutedObjectIDs.insert(ADMObjectPosition.lfeID) }
        for object in positions + beds + (lfe.map { [$0] } ?? []) {
            let bedMuted = automaticallyMutedObjectIDs.contains(object.id)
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
        positions = []; beds = []; lfe = nil; coreMuted = []; coreSolo = []; displayLevels = [:]; displayVisibility = [:]; muted = []; solo = []
    }
}

enum ADMVisualizationEngine: String, CaseIterable, Identifiable, Sendable {
    case cavern = "Cavernize"
    case openJOC = "OpenJOC"
    case dolby = "Dolby JOC"
    case macindecodeAC4 = "MacindecodeAC4"
    case dolbyAJOC = "Dolby A-JOC"
    var id: Self { self }

    var help: String {
        switch self {
        case .dolby: return "依据公开 Dolby / ETSI 规范自行实现的 Dolby JOC 实验引擎。"
        case .dolbyAJOC: return "Dolby AC-4 A-JOC 解码引擎，支持边播边解和跳转预卷。"
        case .macindecodeAC4: return "MacindecodeAC4 分段 AC-4 A-JOC 解码引擎。"
        default: return rawValue
        }
    }
}

/// Independent ADM reconstruction with object PCM sidecar. No audio device output.
/// All file parsing happens on the worker. The UI only binary-searches committed
/// position blocks using its consumed PCM sample clock.
final class ADMVisualizationSession: @unchecked Sendable {
    static let priorityDuration = 15.0
    private static let dolbyAJOCStartupDuration = 0.5
    private static let dolbyAJOCStartupRefillDuration = 5.0
    static let ac4AJOCPriorityDuration = 0.2
    static let ac4AJOCPlaybackLookahead = 5.0
    static let ac4AJOCSeekPrerollDuration = 5.0
    static let ac4AJOCWindowDuration = 2.0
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
    let jocOrdinal: Int
    private let sourceDuration: Double
    private let researchCompatibility: Bool
    private let forceForgeADM: Bool
    private let allowsForgeADMOnFailure: Bool
    let ac4AJOC: Bool
    let ac4PresentationIndex: Int
    private let work = FileManager.default.temporaryDirectory.appendingPathComponent("ADMMonitor-\(UUID().uuidString)")
    private let lock = NSLock()
    private var process: Process?
    private var prefixProcess: Process?
    private var cancelled = false
    private var finished = false
    private var failure: String?
    private var interrupted = false
    private var trimNotice: String?
    private var needsResearchCompatibility = false
    private var tracks: [ADMObjectTrack] = []
    private var bedTracks: [ADMObjectTrack] = []
    private var directADMPlaybackSource: ADMBWFInput.Prepared?
    private var trackIndices: [String: Int] = [:]
    private var availableUntil = 0.0
    private var processedUntil = 0.0
    private var lastDemand = -Double.infinity
    private var playbackDemand = 0.0
    private var monitorExportDemand: Double?
    private var requestedUntil = 0.0

    var admBWFPlaybackSource: ADMBWFInput.Prepared? { lock.withLock { directADMPlaybackSource } }
    var wasInterrupted: Bool { lock.withLock { interrupted } }
    var isCancelled: Bool { lock.withLock { cancelled } }

    init(file: URL, renderer: ADMVisualizationEngine, resources: URL, priorityUntil: Double = priorityDuration,
         sourceDuration: Double = 0,
         researchCompatibility: Bool = false, startSeconds: Double = 0, ac4AJOC: Bool = false,
         jocOrdinal: Int = 0, forceForgeADM: Bool = false, allowsForgeADMOnFailure: Bool = false,
         ac4PresentationIndex: Int = 0, qualityOfService: DispatchQoS.QoSClass = .userInitiated) {
        self.startSeconds = startSeconds
        self.jocOrdinal = jocOrdinal
        self.file = file; self.renderer = renderer; self.resources = resources
        self.priorityUntil = priorityUntil.isFinite
            ? (ac4AJOC ? max(Self.ac4AJOCPriorityDuration, priorityUntil) : max(Self.priorityDuration, priorityUntil))
            : Self.priorityDuration
        requestedUntil = startSeconds + self.priorityUntil
        self.sourceDuration = sourceDuration.isFinite ? max(0, sourceDuration) : 0
        self.researchCompatibility = researchCompatibility
        self.forceForgeADM = forceForgeADM
        self.allowsForgeADMOnFailure = allowsForgeADMOnFailure
        self.ac4AJOC = ac4AJOC
        self.ac4PresentationIndex = min(512, max(0, ac4PresentationIndex))
        audio = ADMObjectAudio(url: work.appendingPathComponent("objects.pcm"))
        DispatchQueue.global(qos: qualityOfService).async { self.reconstruct() }
    }

    private var dolbyWindowTracks: [DolbyAJOCWindow.Track] = []

    var waveformStreamIDs: [String] {
        lock.withLock {
            dolbyWindowTracks.map { track in
                track.group.map { "\($0):\(track.substream)" } ?? ""
            }
        }
    }

    var waveformTracks: [ADMObjectTrack] { lock.withLock { tracks + bedTracks } }

    // Producer-only lookup. Keep original PCM ordinals even across metadata gaps.
    func binauralPositions(at time: Double) -> [ADMObjectPosition]? {
        lock.withLock {
            guard !cancelled, failure == nil, time <= availableUntil + 0.00002 else { return nil }
            var result: [ADMObjectPosition] = []
            result.reserveCapacity(tracks.count + bedTracks.count)
            for (offset, group) in [(0, tracks), (tracks.count, bedTracks)] {
                for (index, track) in group.enumerated() {
                    guard var p = track.position(at: time) else { continue }
                    p.ordinal = offset + index + 1
                    result.append(p)
                }
            }
            return result
        }
    }

    func snapshot(at time: Double) -> Snapshot {
        lock.withLock {
            let ready = failure == nil && !cancelled && time <= availableUntil + 0.00002
            let peaks = audio.peaks(at: time)
            let positions = ready ? tracks.enumerated().compactMap { index, track -> ADMObjectPosition? in
                guard var point = track.position(at: time) else { return nil }
                point.ordinal = index + 1
                if dolbyWindowTracks.indices.contains(index) {
                    let source = dolbyWindowTracks[index]
                    point.sourceStream = [source.group.map { "组 \($0)" }, "子流 \(source.substream)"]
                        .compactMap { $0 }.joined(separator: " · ")
                }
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
        guard seconds.isFinite else { return }
        lock.withLock {
            playbackDemand = max(0, seconds)
            writeDemandLocked()
        }
    }

    /// A paused player's maintenance timer still requests its short lookahead.
    /// Hold the export watermark until export finishes, without changing the
    /// playback position or leaving unbounded decoding enabled afterwards.
    func reserveMonitorExport(until seconds: Double?) {
        lock.withLock {
            monitorExportDemand = seconds
            writeDemandLocked()
        }
    }

    private func writeDemandLocked() {
        let seconds = max(playbackDemand, monitorExportDemand ?? 0)
        if ac4AJOC || forceForgeADM {
            requestedUntil = max(startSeconds + priorityUntil, seconds)
            return
        }
        guard renderer == .dolby, !ADMBWFInput.containsADM(file) else { return }
        guard abs(seconds - lastDemand) >= 1 else { return }
        lastDemand = seconds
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
            if ac4AJOC && mergingReplay {
                for trackIndex in tracks.indices {
                    let blockCount = tracks[trackIndex].blocks.count
                    guard blockCount > 0 else { continue }
                    for blockIndex in 0..<(blockCount - 1) {
                        let current = tracks[trackIndex].blocks[blockIndex]
                        let next = tracks[trackIndex].blocks[blockIndex + 1]
                        let currentEnd = current.start + current.duration
                        if current.duration.isFinite, currentEnd + 0.000_02 < next.start {
                            tracks[trackIndex].blocks[blockIndex].duration = next.start - current.start
                        }
                    }
                    if let last = tracks[trackIndex].blocks.last,
                       last.duration.isFinite,
                       last.start + last.duration + 0.000_02 < availableUntil {
                        tracks[trackIndex].blocks[blockCount - 1].duration = availableUntil - last.start
                    }
                }
            }
        }
    }

    private func commitBeds(_ incoming: [ADMObjectTrack]) {
        lock.withLock {
            for track in incoming {
                guard let index = bedTracks.firstIndex(where: { $0.id == track.id }) else {
                    bedTracks.append(track)
                    continue
                }
                let existing = bedTracks[index].blocks
                var merged: [ADMObjectBlock] = []
                merged.reserveCapacity(existing.count + track.blocks.count)
                var old = 0, new = 0
                while old < existing.count && new < track.blocks.count {
                    if existing[old].start < track.blocks[new].start {
                        merged.append(existing[old]); old += 1
                    } else {
                        // Prefer the newest window when it republishes a block
                        // at the same timestamp, matching object OAMD merging.
                        if existing[old].start == track.blocks[new].start { old += 1 }
                        merged.append(track.blocks[new]); new += 1
                    }
                }
                merged.append(contentsOf: existing.dropFirst(old))
                merged.append(contentsOf: track.blocks.dropFirst(new))
                bedTracks[index].blocks = merged
            }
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
                try loadDirectADM(input)
                return
            }
            if forceForgeADM {
                try reconstructForgeADM()
                return
            }
            if ac4AJOC && renderer == .dolbyAJOC {
                try reconstructDolbyAJOC()
                return
            }
            if ac4AJOC {
                guard renderer == .macindecodeAC4 else {
                    throw NSError(domain: "AC4AJOC", code: -10, userInfo: [NSLocalizedDescriptionKey: "AC-4 A-JOC 需要 Dolby A-JOC 或 MacindecodeAC4。"])
                }
                if startSeconds == 0 {
                    try reconstructAC4Windows()
                    return
                }
                let (prefixURL, prefixOrigin) = try decodeAC4SeekWindow()
                guard let prefix = try ADMBWFInput(url: prefixURL) else {
                    throw NSError(domain: "AC4AJOC", code: -1, userInfo: [NSLocalizedDescriptionKey:
                        "A-JOC 优先时间段没有生成可读取的 ADM BWF PCM。"])
                }
                let originSeconds = try readAC4Origin(prefixOrigin)
                try prefix.load(cancelled: { self.lock.withLock { self.cancelled } },
                                originSeconds: originSeconds,
                                setPCMOrigin: { try self.audio.setOrigin($0) },
                                commit: { timeline, beds in
                    self.lock.withLock { self.bedTracks = Self.offset(beds, by: originSeconds) }
                    self.commit(Self.offset(timeline, by: originSeconds))
                }, append: { try self.audio.append($0) })
                if lock.withLock({ cancelled }) { throw CancellationError() }
                // Keep the direct-seek prefix short, then advance with bounded
                // windows instead of replaying the whole file from the random
                // access point before the requested time.
                try reconstructAC4Windows(firstWindow: false)
                return
            }
            let metadata = work.appendingPathComponent(renderer == .cavern ? "objects.admstream" : "objects.xml")
            let logURL = work.appendingPathComponent("engine.log")
            FileManager.default.createFile(atPath: logURL.path, contents: nil)
            log = try FileHandle(forWritingTo: logURL)
            task.standardOutput = log; task.standardError = log
            let source = try selectedJOCSource()
            if renderer == .dolby {
                task.executableURL = resources.appendingPathComponent("SpecJOC/specjoc")
                task.arguments = ["monitor", source.path, work.path, String(priorityUntil)]
                if startSeconds > 0 { task.arguments?.append(contentsOf: ["--start-seconds", String(startSeconds)]) }
                if researchCompatibility { task.arguments?.append("--research-allow-missing-codecdata") }
            } else if renderer == .cavern {
                task.executableURL = resources.appendingPathComponent("CavernRenderer/CavernRenderer")
                task.arguments = ["-input", source.path, "-output", metadata.path, "-format", "ADM_BWF", "-metadata-only", "true", "-object-pcm", "true"]
            } else {
                task.executableURL = resources.appendingPathComponent("OpenJOC/openjoc")
                task.arguments = ["export-adm", source.path, "-o", metadata.path, "--adm-policy", "strict", "--metadata-only", "--metadata-progress", "--monitor-stream", work.appendingPathComponent("objects.admstream").path, "--no-progress"]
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
                try? reconstructPrefix(source: source)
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
                    commit(try ADMObjectTimeline.read(xml: metadata, sampleRate: Int(audio.snapshot.rate)))
                }
            }
            task.waitUntilExit()
            if !lock.withLock({ cancelled }), task.terminationStatus != 0 {
                lock.withLock { interrupted = task.terminationReason == .uncaughtSignal }
                let diagnostics = String(decoding: (try? Data(contentsOf: logURL).suffix(8192)) ?? Data(), as: UTF8.self)
                let compatible = renderer == .dolby && !researchCompatibility && Self.onlyMissingCodecData(diagnostics)
                lock.withLock { needsResearchCompatibility = compatible }
                let retainedLog = FileManager.default.temporaryDirectory
                    .appendingPathComponent("SpatialDecoderFailure-\(UUID().uuidString).log")
                try? FileManager.default.copyItem(at: logURL, to: retainedLog)
                let message = compatible
                    ? "此文件的 JOC/OAMD 缺少 codecdatae。请开启兼容模式并重试；此模式仅允许这一已知差异。"
                    : Self.decoderFailure(engine: renderer.rawValue, status: task.terminationStatus,
                        signalled: task.terminationReason == .uncaughtSignal, diagnostics: diagnostics,
                        logURL: FileManager.default.fileExists(atPath: retainedLog.path) ? retainedLog : logURL)
                throw NSError(domain: "ADMMonitor", code: Int(task.terminationStatus), userInfo: [NSLocalizedDescriptionKey:
                    message])
            }
            if !lock.withLock({ cancelled }), lock.withLock({ availableUntil <= 0 }) {
                throw NSError(domain: "ADMMonitor", code: -1, userInfo: [NSLocalizedDescriptionKey: "引擎没有输出有效的 ADM 时间线。"])
            }
        } catch {
            let canUseForge = !forceForgeADM && allowsForgeADMOnFailure && renderer == .dolby && audio.snapshot.frames == 0
            if canUseForge, !lock.withLock({ cancelled }) {
                if task.isRunning { task.terminate(); task.waitUntilExit() }
                do {
                    try reconstructForgeADM()
                    return
                } catch {
                    lock.withLock {
                        if !cancelled { failure = error.localizedDescription; tracks = []; trackIndices = [:] }
                    }
                    return
                }
            }
            lock.withLock {
                if task.isRunning { task.terminate() }
                if !cancelled { failure = error.localizedDescription; tracks = []; trackIndices = [:] }
            }
            if task.isRunning { task.waitUntilExit() }
        }
    }

    private func selectedJOCSource() throws -> URL {
        if jocOrdinal > 0 {
            return try JOCTrackInput.extract(file, ordinal: jocOrdinal, resources: resources, work: work)
        }
        return try EB3Burst.decoderInput(file, in: work)
    }

    private func reconstructForgeADM() throws {
        try Task.checkCancellation()
        if let duration = PlaybackMetadataReader.eb3Duration(file) {
            try reconstructEB3(burstCount: Int((duration / 0.032).rounded()))
        } else {
            try decodeForge(source: selectedJOCSource())
        }
    }

    private func reconstructEB3(burstCount: Int) throws {
        let source = work.appendingPathComponent("window.ec3")
        let first = Int(startSeconds / 0.032)
        var cursor = first
        while cursor < burstCount {
            let target = Double(cursor) * 0.032
            while !lock.withLock({ cancelled || requestedUntil > target }) {
                Thread.sleep(forTimeInterval: 0.05)
            }
            if isCancelled { throw CancellationError() }
            // Warm the JOC filters and OAMD state before each splice.
            let origin = max(0, cursor - 32)
            let end = min(burstCount, cursor + Int(ceil(Self.priorityDuration / 0.032)))
            try EB3Burst.unwrap(file, to: source, bursts: origin..<end)
            try decodeForge(source: source, origin: Double(origin) * 0.032,
                            skip: (cursor - origin) * 1536)
            guard audio.snapshot.frames == Int64(end) * 1536 else {
                throw CocoaError(.fileReadCorruptFile)
            }
            cursor = end
        }
    }

    private func decodeForge(source: URL, origin: Double = 0, skip: Int = 0) throws {
        let output = work.appendingPathComponent("forge-adm.wav")
        defer { try? FileManager.default.removeItem(at: output) }
        let objects = work.appendingPathComponent("forge-objects")
        let logURL = work.appendingPathComponent("forge.log")
        try FileManager.default.createDirectory(at: objects, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: logURL.path, contents: nil)
        let log = try FileHandle(forWritingTo: logURL)
        defer { try? log.close() }

        let task = Process()
        task.executableURL = resources.appendingPathComponent("SpecAC4/forge")
        task.arguments = ["decode", source.path, "-", "", output.path]
        if ac4AJOC { task.arguments?.append("presentation=\(ac4PresentationIndex)") }
        task.arguments?.append("strict")
        task.standardOutput = FileHandle.nullDevice
        task.standardError = log
        task.qualityOfService = .utility
        try lock.withLock {
            if cancelled { throw CancellationError() }
            try task.run()
            process = task
        }
        while task.isRunning, !lock.withLock({ cancelled }) {
            Thread.sleep(forTimeInterval: 0.02)
        }
        if task.isRunning { task.terminate() }
        task.waitUntilExit()
        lock.withLock { if process === task { process = nil } }
        try Task.checkCancellation()
        guard task.terminationStatus == 0 else {
            let details = String(decoding: (try? Data(contentsOf: logURL).suffix(4096)) ?? Data(),
                                 as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            throw NSError(domain: "ForgeADM", code: Int(task.terminationStatus),
                          userInfo: [NSLocalizedDescriptionKey: details.isEmpty
                            ? "Forge ADM 解码失败，退出码 \(task.terminationStatus)" : details])
        }
        guard let input = try ADMBWFInput(url: output) else {
            throw NSError(domain: "ForgeADM", code: -1,
                          userInfo: [NSLocalizedDescriptionKey: "Forge 没有生成可读取的 ADM BWF。"])
        }
        // Generated JOC needs persistent peak windows even during system passthrough,
        // where there is no local audio callback to populate the direct-source meters.
        let first = audio.snapshot.rate == 0
        var remaining = skip
        try input.load(cancelled: { self.isCancelled }, originSeconds: origin,
                       setPCMOrigin: first ? { try self.audio.setOrigin($0 + Int64(skip)) } : nil,
                       commit: { timeline, beds in
            self.commitBeds(Self.offset(beds, by: origin))
            self.commit(Self.offset(timeline, by: origin), mergingReplay: !first)
        }, append: { record in
            let frames = record.withUnsafeBytes {
                Int(UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: 8, as: UInt32.self)))
            }
            let overlap = min(remaining, frames)
            try self.audio.append(record, skippingFrames: overlap)
            remaining -= overlap
        })
    }

    private func loadDirectADM(_ input: ADMBWFInput) throws {
        let prepared = try input.preparePlayback()
        guard !lock.withLock({ cancelled }) else { throw CancellationError() }
        audio.configureDirectSource(rate: prepared.sampleRate, channels: prepared.channels,
                                     frames: prepared.frameCount, hasLFE: prepared.hasLFE)
        lock.withLock {
            directADMPlaybackSource = prepared
            bedTracks = prepared.beds
        }
        commit(prepared.timeline)
    }

    private struct DolbyAJOCWindow: Decodable {
        struct Track: Decodable, Equatable {
            let name: String
            let substream: Int
            let signal: Int
            let group: Int?
        }
        let originSeconds: Double?
        let eof: Bool
        let tracks: [Track]?
    }

    private func reconstructDolbyAJOC() throws {
        let output = work.appendingPathComponent("dolby-ajoc-window.wav")
        var expectedTracks: [DolbyAJOCWindow.Track]?
        while !lock.withLock({ cancelled }) {
            let pcm = audio.snapshot
            let first = pcm.rate == 0
            let target = first ? startSeconds : Double(pcm.frames) / pcm.rate
            if !first {
                while !lock.withLock({ cancelled || requestedUntil > target }) {
                    Thread.sleep(forTimeInterval: 0.02)
                }
                if lock.withLock({ cancelled }) { throw CancellationError() }
            }

            // Publish enough PCM to start, then fill the normal playback horizon.
            let windowDuration: Double
            if first {
                windowDuration = Self.dolbyAJOCStartupDuration
            } else if target - startSeconds < Self.dolbyAJOCStartupRefillDuration {
                windowDuration = Self.dolbyAJOCStartupRefillDuration
            } else {
                windowDuration = Self.priorityDuration
            }
            let end = target + windowDuration
            let window = try decodeDolbyAJOC(to: output, start: target, end: end)
            if let origin = window.originSeconds, let input = try ADMBWFInput(url: output),
               let windowTracks = window.tracks {
                defer { try? FileManager.default.removeItem(at: output) }
                guard first || (expectedTracks == windowTracks && origin <= target) else {
                    throw NSError(domain: "AC4AJOC", code: -11, userInfo: [NSLocalizedDescriptionKey:
                        "Dolby A-JOC 窗口的对象轨道或 PCM 位置与前一段不一致。"])
                }
                expectedTracks = windowTracks
                if first { lock.withLock { dolbyWindowTracks = windowTracks } }
                var overlap = first ? 0 : Int(pcm.frames - Int64((origin * pcm.rate).rounded()))
                try input.load(cancelled: { self.lock.withLock { self.cancelled } },
                               originSeconds: origin,
                               setPCMOrigin: first ? { try self.audio.setOrigin($0) } : nil,
                               commit: { timeline, beds in
                    self.commitBeds(Self.offset(beds, by: origin))
                    let timeline = Self.offset(timeline, by: origin)
                    self.commit(first ? timeline : self.inheritingAC4WindowBaseline(timeline), mergingReplay: !first)
                }, append: { record in
                    let count = record.withUnsafeBytes {
                        Int(UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: 8, as: UInt32.self)))
                    }
                    let skip = min(overlap, count)
                    try self.audio.append(record, skippingFrames: skip)
                    overlap -= skip
                })
                guard audio.snapshot.frames > pcm.frames else {
                    throw NSError(domain: "AC4AJOC", code: -6, userInfo: [NSLocalizedDescriptionKey:
                        "Dolby A-JOC 分段解码没有推进 PCM 时间线。"])
                }
            } else if first || !window.eof || window.originSeconds != nil {
                throw NSError(domain: "AC4AJOC", code: -8, userInfo: [NSLocalizedDescriptionKey:
                    "Dolby A-JOC 在此位置没有生成有效 ADM BWF。"])
            }
            if window.eof { return }
        }
    }

    private func decodeDolbyAJOC(to output: URL, start: Double, end: Double) throws -> DolbyAJOCWindow {
        let runtime = resources.appendingPathComponent("SpecAC4")
        let python = resources.appendingPathComponent("ADMOptimizer/run-python")
        let script = runtime.appendingPathComponent("specac4.py")
        guard FileManager.default.isExecutableFile(atPath: python.path),
              FileManager.default.fileExists(atPath: script.path) else {
            throw NSError(domain: "AC4AJOC", code: -9, userInfo: [NSLocalizedDescriptionKey: "Dolby A-JOC 运行时缺失。"])
        }
        let task = Process(); task.executableURL = python
        task.arguments = [script.path, "playback-window", file.path, output.path,
                          "--presentation", String(ac4PresentationIndex), "--start", String(start),
                          "--end", String(end), "--preroll", String(Self.ac4AJOCSeekPrerollDuration)]
        var environment = ProcessInfo.processInfo.environment
        environment["SPECAC4_FORGE"] = runtime.appendingPathComponent("forge").path
        task.environment = environment
        let log = work.appendingPathComponent("dolby-ajoc.log")
        FileManager.default.createFile(atPath: log.path, contents: nil)
        let handle = try FileHandle(forWritingTo: log); defer { try? handle.close() }
        try handle.truncate(atOffset: 0)
        let result = work.appendingPathComponent("dolby-ajoc-window.json")
        FileManager.default.createFile(atPath: result.path, contents: nil)
        let stdout = try FileHandle(forWritingTo: result); defer { try? stdout.close() }
        try stdout.truncate(atOffset: 0)
        task.standardOutput = stdout; task.standardError = handle
        try lock.withLock { if cancelled { throw CancellationError() }; try task.run(); process = task }
        task.waitUntilExit(); lock.withLock { process = nil }
        if lock.withLock({ cancelled }) { throw CancellationError() }
        guard task.terminationStatus == 0 else {
            let detail = (try? String(contentsOf: log, encoding: .utf8)) ?? ""
            throw NSError(domain: "AC4AJOC", code: Int(task.terminationStatus), userInfo: [NSLocalizedDescriptionKey: "Dolby A-JOC 解码失败：\(detail.suffix(1200))"])
        }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(DolbyAJOCWindow.self, from: Data(contentsOf: result))
    }

    static func decoderFailure(engine: String, status: Int32, signalled: Bool,
                               diagnostics: String, logURL: URL) -> String {
        // Progress and renderer notices are not the cause of a failed process.
        // A signal termination can leave only those records in the log.
        let details = diagnostics.components(separatedBy: .newlines).filter {
            !$0.isEmpty && !$0.hasPrefix("metadata_seconds=") &&
            !$0.hasPrefix("metadata_scan_seconds=") && !$0.hasPrefix("monitor_trim_notice=")
        }.suffix(8).joined(separator: "\n")
        let reason = signalled ? "解码进程被信号 \(status) 终止" : "解码进程退出，错误码 \(status)"
        return "\(engine) \(reason)。" + (details.isEmpty ? "" : "\n\(details)") + "\n诊断日志：\(logURL.path)"
    }

    /// Some MP4 sync samples are marked random-access but cannot initialize
    /// A-JOC state. Use the same earlier-sync fallback as continuous windows
    /// when playback starts directly at a seek position.
    private func decodeAC4SeekWindow() throws -> (URL, URL) {
        let output = work.appendingPathComponent("ac4-ajoc-prefix.wav")
        let log = work.appendingPathComponent("ac4-ajoc-prefix.log")
        let origin = work.appendingPathComponent("ac4-ajoc-prefix-origin.txt")
        let targetEnd = startSeconds + priorityUntil
        // A random-access sample can decode PCM successfully while its first
        // OAMD state is still the synthetic all-centre scene. Decode enough
        // preceding history to restore positions before publishing the seek.
        var decodeStart = max(0, startSeconds - Self.ac4AJOCSeekPrerollDuration)
        var lastError: Error?
        for retry in 0..<8 {
            try? FileManager.default.removeItem(at: output)
            try? FileManager.default.removeItem(at: log)
            try? FileManager.default.removeItem(at: origin)
            var arguments = ["export-full-adm-bwf", "--presentation", String(ac4PresentationIndex),
                             "--duration-seconds", String(targetEnd - decodeStart),
                             "--origin-output", origin.path, "--output", output.path]
            if decodeStart > 0 { arguments.append(contentsOf: ["--start-seconds", String(decodeStart)]) }
            arguments.append(file.path)
            do {
                try runAC4Export(arguments: arguments, logURL: log)
                return (output, origin)
            } catch {
                lastError = error
                guard retry < 7 else { break }
                decodeStart = max(0, decodeStart - Double(retry + 1) * 1.024)
            }
        }
        throw lastError ?? NSError(domain: "AC4AJOC", code: -7,
                                   userInfo: [NSLocalizedDescriptionKey: "A-JOC 跳转窗口无法从有效随机接入点开始。"])
    }

    @discardableResult
    private func runAC4Export(arguments: [String], logURL: URL, allowingEmptyWindow: Bool = false) throws -> Bool {
        let task = Process()
        let executable = resources.appendingPathComponent("MacinDecodeAC4/macinac4")
        guard FileManager.default.isExecutableFile(atPath: executable.path) else {
            throw NSError(domain: "AC4AJOC", code: -3, userInfo: [NSLocalizedDescriptionKey: "内置 AC-4 A-JOC 解码器缺失。"])
        }
        FileManager.default.createFile(atPath: logURL.path, contents: nil)
        let handle = try FileHandle(forWritingTo: logURL)
        defer { try? handle.close() }
        task.executableURL = executable
        task.arguments = arguments
        task.standardOutput = handle
        task.standardError = handle
        try lock.withLock {
            if cancelled { throw CancellationError() }
            try task.run()
            process = task
        }
        task.waitUntilExit()
        try? handle.close()
        lock.withLock { if process === task { process = nil } }
        if lock.withLock({ cancelled }) { throw CancellationError() }
        guard task.terminationStatus == 0 else {
            let diagnostics = String(decoding: (try? Data(contentsOf: logURL).suffix(8192)) ?? Data(), as: UTF8.self)
            if allowingEmptyWindow, diagnostics.contains("Requested AC-4 window is empty") { return false }
            throw NSError(domain: "AC4AJOC", code: Int(task.terminationStatus), userInfo: [NSLocalizedDescriptionKey:
                "AC-4 A-JOC 解码失败：\(diagnostics)"])
        }
        return true
    }

    /// Publish a tiny first A-JOC window, then keep decoding overlapping
    /// random-access windows in the background. Each following window skips
    /// samples already committed to the PCM sidecar, while its OAMD timeline
    /// replaces overlapping blocks and extends the available metadata range.
    private func reconstructAC4Windows(firstWindow initialFirstWindow: Bool = true) throws {
        var firstWindow = initialFirstWindow
        var windowIndex = 0
        while !lock.withLock({ cancelled }) {
            let audioSnapshot = audio.snapshot
            if !firstWindow, audioSnapshot.rate <= 0 {
                throw NSError(domain: "AC4AJOC", code: -5,
                              userInfo: [NSLocalizedDescriptionKey: "AC-4 首段没有生成对象 PCM。"])
            }
            let targetSeconds = firstWindow ? 0 : Double(audioSnapshot.frames) / audioSnapshot.rate
            if !firstWindow, sourceDuration > 0, targetSeconds + 1 / audioSnapshot.rate >= sourceDuration { return }
            if !firstWindow {
                // AC-4 A-JOC export is substantially heavier than reading the
                // already decoded PCM in an ADM BWF. Keep only a short playback
                // horizon decoded so long files cannot saturate the machine in
                // the background. Playback advances this demand from its clock.
                while !lock.withLock({ cancelled || targetSeconds + 1 / audioSnapshot.rate < requestedUntil }) {
                    Thread.sleep(forTimeInterval: 0.02)
                }
                if lock.withLock({ cancelled }) { throw CancellationError() }
            }

            let window = work.appendingPathComponent("ac4-ajoc-window-\(windowIndex).wav")
            let log = work.appendingPathComponent("ac4-ajoc-window-\(windowIndex).log")
            let originFile = work.appendingPathComponent("ac4-ajoc-window-\(windowIndex)-origin.txt")
            let windowDuration = firstWindow ? Self.ac4AJOCPriorityDuration : Self.ac4AJOCWindowDuration
            var decodeStart = targetSeconds
            var didDecode = false
            var lastError: Error?
            // A few MP4 sync samples in real A-JOC streams are marked random
            // access but cannot initialize the full state on their own. Retry
            // from earlier sync intervals; ADMBWFInput will discard the
            // overlapping PCM while the timeline merge keeps only new OAMD.
            for retry in 0..<8 {
                try? FileManager.default.removeItem(at: window)
                try? FileManager.default.removeItem(at: originFile)
                let requestedDuration = windowDuration + max(0, targetSeconds - decodeStart)
                var arguments = ["export-full-adm-bwf", "--presentation", String(ac4PresentationIndex),
                                 "--duration-seconds", String(requestedDuration),
                                 "--origin-output", originFile.path, "--output", window.path]
                if !firstWindow { arguments.append(contentsOf: ["--start-seconds", String(max(0, decodeStart))]) }
                arguments.append(file.path)
                do {
                    guard try runAC4Export(arguments: arguments, logURL: log, allowingEmptyWindow: !firstWindow) else { return }
                    didDecode = true
                    break
                } catch {
                    lastError = error
                    guard !firstWindow else { throw error }
                    decodeStart = max(0, targetSeconds - Double(retry + 1) * 1.024)
                }
            }
            guard didDecode else { throw lastError ?? NSError(domain: "AC4AJOC", code: -7, userInfo: [NSLocalizedDescriptionKey: "A-JOC 窗口无法从有效随机接入点开始。"]) }
            if lock.withLock({ cancelled }) { throw CancellationError() }
            guard let input = try ADMBWFInput(url: window) else {
                throw NSError(domain: "AC4AJOC", code: -1, userInfo: [NSLocalizedDescriptionKey:
                    "A-JOC 分段窗口没有生成可读取的 ADM BWF PCM。"])
            }
            let originSeconds = try readAC4Origin(originFile)
            let originFrame = firstWindow ? 0 : Int64((originSeconds * audioSnapshot.rate).rounded())
            var skipFrames = firstWindow ? 0 : Int(max(0, audioSnapshot.frames - originFrame))
            let framesBefore = audioSnapshot.frames
            try input.load(cancelled: { self.lock.withLock { self.cancelled } },
                           originSeconds: originSeconds,
                           setPCMOrigin: firstWindow ? { try self.audio.setOrigin($0) } : nil,
                           commit: { timeline, beds in
                self.commitBeds(Self.offset(beds, by: originSeconds))
                let timeline = Self.offset(timeline, by: originSeconds)
                let continuousTimeline = firstWindow ? timeline : self.inheritingAC4WindowBaseline(timeline)
                self.commit(continuousTimeline, mergingReplay: !firstWindow)
            }, append: { record in
                let blockFrames = record.withUnsafeBytes {
                    Int(UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: 8, as: UInt32.self)))
                }
                let skip = min(blockFrames, skipFrames)
                try self.audio.append(record, skippingFrames: skip)
                skipFrames -= skip
            })
            if lock.withLock({ cancelled }) { throw CancellationError() }
            guard audio.snapshot.frames > framesBefore else {
                throw NSError(domain: "AC4AJOC", code: -6, userInfo: [NSLocalizedDescriptionKey:
                    "AC-4 分段解码没有推进 PCM 时间线。"])
            }
            try? FileManager.default.removeItem(at: window)
            try? FileManager.default.removeItem(at: log)
            try? FileManager.default.removeItem(at: originFile)
            firstWindow = false
            windowIndex += 1
        }
    }

    /// A ranged AC-4 export can begin with a synthetic all-centre OAMD state
    /// until its first post-random-access metadata update. Keep the prior
    /// continuous state through that preroll so the scene does not collapse
    /// every object onto one point at each decoder-window boundary.
    private func inheritingAC4WindowBaseline(_ timeline: ADMObjectTimeline) -> ADMObjectTimeline {
        lock.withLock {
            guard let first = timeline.tracks.first?.blocks.first else { return timeline }
            let startsAtSamePoint = timeline.tracks.allSatisfy { track in
                guard let block = track.blocks.first else { return false }
                return abs(block.start - first.start) < 0.000_02
                    && abs(block.x) < 0.000_001
                    && abs(block.y) < 0.000_001
                    && abs(block.z) < 0.000_001
            }
            guard startsAtSamePoint else { return timeline }

            var inherited = timeline
            for index in inherited.tracks.indices {
                let incoming = inherited.tracks[index]
                guard let firstBlock = incoming.blocks.first,
                      let previousIndex = trackIndices[incoming.id],
                      let previous = Self.retainedAC4Position(in: tracks[previousIndex], at: firstBlock.start) else { continue }
                inherited.tracks[index].blocks[0] = ADMObjectBlock(
                    start: firstBlock.start,
                    duration: firstBlock.duration,
                    interpolation: firstBlock.interpolation,
                    x: previous.x,
                    y: previous.y,
                    z: previous.z,
                    extent: previous.extent)
            }
            return inherited
        }
    }

    private static func retainedAC4Position(in track: ADMObjectTrack, at seconds: Double) -> ADMObjectPosition? {
        if let position = track.position(at: seconds) { return position }
        var low = 0, high = track.blocks.count
        while low < high {
            let middle = (low + high) / 2
            if track.blocks[middle].start <= seconds { low = middle + 1 } else { high = middle }
        }
        guard low > 0 else { return nil }
        let block = track.blocks[low - 1]
        let sampleTime: Double
        if block.duration.isFinite, block.duration > 0 {
            sampleTime = max(block.start, min(seconds, block.start + block.duration - 0.000_03))
        } else {
            sampleTime = block.start
        }
        return track.position(at: sampleTime)
    }

    private func readAC4Origin(_ url: URL) throws -> Double {
        guard let text = try? String(contentsOf: url, encoding: .utf8),
              let seconds = Double(text.trimmingCharacters(in: .whitespacesAndNewlines)),
              seconds.isFinite, seconds >= 0 else {
            throw NSError(domain: "AC4AJOC", code: -4, userInfo: [NSLocalizedDescriptionKey: "AC-4 解码器未返回有效的随机接入时间。"])
        }
        return seconds
    }

    private static func offset(_ timeline: ADMObjectTimeline, by seconds: Double) -> ADMObjectTimeline {
        ADMObjectTimeline(tracks: offset(timeline.tracks, by: seconds), availableUntil: timeline.availableUntil + seconds)
    }

    private static func offset(_ tracks: [ADMObjectTrack], by seconds: Double) -> [ADMObjectTrack] {
        guard seconds > 0 else { return tracks }
        return tracks.map { track in
            ADMObjectTrack(id: track.id, name: track.name, blocks: track.blocks.map {
                ADMObjectBlock(start: $0.start + seconds, duration: $0.duration,
                               interpolation: $0.interpolation, x: $0.x, y: $0.y, z: $0.z, extent: $0.extent)
            })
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

    private func reconstructPrefix(source: URL) throws {
        let input = work.appendingPathComponent("prefix.ec3")
        let extract = Process()
        extract.executableURL = resources.appendingPathComponent("OpenJOC/ffmpeg")
        extract.arguments = ["-v", "error", "-nostdin", "-y", "-i", source.path,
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
                    commit(try ADMObjectTimeline.read(data: xml, sampleRate: Int(audio.snapshot.rate)), mergingReplay: replayFrames >= 0)
                }
                consumed += 4 + length
            }
            if consumed > 0 { pending.removeFirst(consumed) }
            return data.count
    }

    deinit { try? FileManager.default.removeItem(at: work) }
}
