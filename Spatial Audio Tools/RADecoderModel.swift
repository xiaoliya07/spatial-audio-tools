import AVFoundation
import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers

enum RAExportLayout: String, CaseIterable, Identifiable {
    case multichannel = "单个多声道 WAV"
    case splitChannels = "按声道拆分为单声道"
    case objects = "音频对象"
    var id: String { rawValue }
}

struct RASpeakerLayout: Identifiable, Hashable {
    let cicp: Int
    let title: String
    let channelLabels: [String]
    var objectCount = 0
    var id: Int { cicp }
    var displayName: String { "CICP \(cicp) · \(title)（\(channelLabels.count) 声道）" }
    static let all: [RASpeakerLayout] = [
        .init(cicp: 1, title: "单声道", channelLabels: ["FC"]),
        .init(cicp: 2, title: "立体声", channelLabels: ["FL", "FR"]),
        .init(cicp: 3, title: "3.0", channelLabels: ["FL", "FR", "FC"]),
        .init(cicp: 4, title: "4.0", channelLabels: ["FL", "FR", "FC", "BC"]),
        .init(cicp: 5, title: "5.0", channelLabels: ["FL", "FR", "FC", "BL", "BR"]),
        .init(cicp: 6, title: "5.1", channelLabels: ["FL", "FR", "FC", "LFE1", "BL", "BR"]),
        .init(cicp: 7, title: "7.1（宽声道）", channelLabels: ["FL", "FR", "FC", "LFE1", "BL", "BR", "FLc", "FRc"]),
        .init(cicp: 9, title: "3.0（后中置）", channelLabels: ["FL", "FR", "BC"]),
        .init(cicp: 10, title: "4.0", channelLabels: ["FL", "FR", "BL", "BR"]),
        .init(cicp: 11, title: "6.1", channelLabels: ["FL", "FR", "FC", "LFE1", "BL", "BR", "BC"]),
        .init(cicp: 12, title: "7.1", channelLabels: ["FL", "FR", "FC", "LFE1", "BL", "BR", "BLc", "BRc"]),
        .init(cicp: 13, title: "22.2", channelLabels: ["FL", "FR", "FC", "LFE1", "BL", "BR", "FLc", "FRc", "BC", "LFE2", "SiL", "SiR", "TpFL", "TpFR", "TpFC", "TpC", "TpBL", "TpBR", "TpSiL", "TpSiR", "TpBC", "BtFC", "BtFL", "BtFR"]),
        .init(cicp: 14, title: "5.1.2", channelLabels: ["FL", "FR", "FC", "LFE1", "BL", "BR", "TpFL", "TpFR"]),
        .init(cicp: 15, title: "7.2.3", channelLabels: ["FL", "FR", "FC", "LFE2", "BLc", "BRc", "LFE3", "SiL", "SiR", "TpFLc", "TpFRc", "TpBC"]),
        .init(cicp: 16, title: "5.1.4", channelLabels: ["FL", "FR", "FC", "LFE1", "BL", "BR", "TpFL", "TpFR", "TpBL", "TpBR"]),
        .init(cicp: 17, title: "5.1.6", channelLabels: ["FL", "FR", "FC", "LFE1", "BL", "BR", "TpFL", "TpFR", "TpFC", "TpBL", "TpBR", "TpC"]),
        .init(cicp: 18, title: "7.1.6", channelLabels: ["FL", "FR", "FC", "LFE1", "BL", "BR", "BLc", "BRc", "TpFL", "TpFR", "TpFC", "TpBL", "TpBR", "TpC"]),
        .init(cicp: 19, title: "7.1.4", channelLabels: ["FL", "FR", "FC", "LFE1", "BLc", "BRc", "SiL", "SiR", "TpFL", "TpFR", "TpBL", "TpBR"]),
        .init(cicp: 20, title: "9.1.4", channelLabels: ["FL", "FR", "FC", "LFE1", "BLc", "BRc", "SiL", "SiR", "TpFLc", "TpFRc", "TpBLc", "TpBRc", "SiL_screen", "SiR_screen"])
    ]

    static let standard22Point2 = all.first { $0.cicp == 13 }!
    var fileTag: String { cicp < 0 ? (cicp == -1 ? "1.0" : title) : (cicp == 13 ? "22.2" : "CICP\(cicp)") }

    func pairedExportChannel(for name: String) -> String? {
        // In 22.2, the center and LFE belong to different layers.
        if cicp == 13 && ["FC", "LFE1"].contains(name) { return nil }
        let centerLFE = channelLabels.first { $0.hasPrefix("LFE") } ?? "LFE1"
        let pairs = [["L", "R"], ["C", "LFE"], ["Ls", "Rs"], ["Lrs", "Rrs"],
                     ["Ltf", "Rtf"], ["Ltm", "Rtm"], ["Ltr", "Rtr"],
                     ["FL", "FR"], ["FC", centerLFE], ["BL", "BR"], ["BLc", "BRc"],
                     ["FLc", "FRc"], ["SiL", "SiR"], ["SiL_screen", "SiR_screen"],
                     ["TpFL", "TpFR"], ["TpBL", "TpBR"], ["TpSiL", "TpSiR"],
                     ["TpFLc", "TpFRc"], ["TpBLc", "TpBRc"], ["BtFL", "BtFR"]]
        let exportableLabels = Array(channelLabels.prefix(max(0, channelLabels.count - objectCount)))
        guard exportableLabels.contains(name), let pair = pairs.first(where: { $0.contains(name) }),
              let partner = pair.first(where: { $0 != name }), exportableLabels.contains(partner) else { return nil }
        return partner
    }

    var exportChannelPairs: [[String]] {
        let exportableLabels = Array(channelLabels.prefix(max(0, channelLabels.count - objectCount)))
        var visited = Set<String>()
        return exportableLabels.compactMap { name in
            guard visited.insert(name).inserted else { return nil }
            if let partner = pairedExportChannel(for: name) {
                visited.insert(partner)
                return [name, partner]
            }
            return [name]
        }
    }

    func exportDisplayName(_ name: String) -> String {
        ["FL": "L", "FR": "R", "FC": "C", "LFE1": "LFE", "BL": "Ls", "BR": "Rs",
         "BLc": "Lrs", "BRc": "Rrs", "TpFL": "Ltf", "TpFR": "Rtf",
         "TpBL": "Ltr", "TpBR": "Rtr", "TpSiL": "Ltm", "TpSiR": "Rtm"][name] ?? name
    }
}

enum SpatialDecodeFormat: Sendable {
    case mpegH, audioVivid
    var title: String { self == .audioVivid ? "Audio Vivid" : "MPEG-H 3D Audio" }
}

extension RASpeakerLayout {
    // Negative IDs distinguish these channel layouts from MPEG-H CICP presets.
    static let vividLayouts: [RASpeakerLayout] = [
        .init(cicp: -1, title: "单声道", channelLabels: ["C"]),
        .init(cicp: -2, title: "2.0", channelLabels: ["L", "R"]),
        .init(cicp: -4, title: "4.0", channelLabels: ["L", "R", "Ls", "Rs"]),
        .init(cicp: -31, title: "3.1", channelLabels: ["L", "R", "C", "LFE"]),
        .init(cicp: -6, title: "5.1", channelLabels: ["L", "R", "C", "LFE", "Ls", "Rs"]),
        .init(cicp: -8, title: "7.1", channelLabels: ["L", "R", "C", "LFE", "Ls", "Rs", "Lrs", "Rrs"]),
        .init(cicp: -512, title: "5.1.2", channelLabels: ["L", "R", "C", "LFE", "Ls", "Rs", "Ltf", "Rtf"]),
        .init(cicp: -10, title: "5.1.4", channelLabels: ["L", "R", "C", "LFE", "Ls", "Rs", "Ltf", "Rtf", "Ltr", "Rtr"]),
        .init(cicp: -712, title: "7.1.2", channelLabels: ["L", "R", "C", "LFE", "Ls", "Rs", "Lrs", "Rrs", "Ltf", "Rtf"]),
        .init(cicp: -12, title: "7.1.4", channelLabels: ["L", "R", "C", "LFE", "Ls", "Rs", "Lrs", "Rrs", "Ltf", "Rtf", "Ltr", "Rtr"])
    ]

    static func vividLayouts(for sources: [AudioVividDecoder.Info]) -> [RASpeakerLayout] {
        guard !sources.isEmpty else { return vividLayouts }
        if sources.contains(where: { ($0.objectCount ?? 0) > 0 }) {
            guard let first = sources.first,
                  (first.objectCount ?? 0) > 0,
                  sources.allSatisfy({
                      ($0.objectCount ?? 0) > 0 && $0.sourceChannelNames == first.sourceChannelNames
                  }) else { return [] }
            let bedCount = first.channels - (first.objectCount ?? 0)
            let bedNames = Array(first.sourceChannelNames.prefix(max(0, bedCount)))
            let bedTitle = vividLayouts.first { $0.channelLabels == bedNames }?.title ?? "AV3A \(bedCount)ch"
            let objectCount = first.objectCount ?? 0
            return [.init(cicp: -10_000 - first.channels * 100 - objectCount,
                          title: bedTitle, channelLabels: first.sourceChannelNames,
                          objectCount: objectCount)]
        }
        return vividLayouts.filter { layout in
            sources.allSatisfy { $0.supports(layout.channelLabels) }
        }
    }
}

enum RAExportLocation: String, CaseIterable, Identifiable {
    case besideSource = "原文件夹"
    case custom = "自定义文件夹"
    var id: String { rawValue }
}

enum RAJobState: Equatable {
    case queued, decoding, arranging, completed, failed(String)
    var title: String {
        switch self {
        case .queued: "等待中"
        case .decoding: "正在解码"
        case .arranging: "正在整理 WAV"
        case .completed: "已完成"
        case .failed: "失败"
        }
    }
}

struct RAAudioJob: Identifiable {
    let id = UUID()
    let inputURL: URL
    var artwork: Data?
    var state: RAJobState = .queued
    var framesProcessed = 0
    var totalFrames = 0
    var outputURLs: [URL] = []
    var detail: String?
    var codec = "编码未知"
    var durationSeconds: Double = 0
    var skipReason: String?
    var canClearRecord = false
    var isRenderable: Bool { skipReason == nil }
    var durationText: String {
        guard durationSeconds.isFinite, durationSeconds > 0 else { return "时长未知" }
        let seconds = Int(durationSeconds)
        let body = "\(seconds / 60 % 60)分\(seconds % 60)秒"
        return seconds >= 3600 ? "\(seconds / 3600)小时" + body : body
    }

    var progress: Double? {
        guard totalFrames > 0 else { return nil }
        return min(1, Double(framesProcessed) / Double(totalFrames))
    }
}

private struct RAProcessedFile: Codable, Hashable {
    let path: String
    let size: Int64
    let modifiedAt: TimeInterval

    init?(url: URL) {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attributes[.size] as? NSNumber,
              let modified = attributes[.modificationDate] as? Date else { return nil }
        path = url.standardizedFileURL.path
        self.size = size.int64Value
        modifiedAt = modified.timeIntervalSince1970
    }
}

private final class RAProcessCancellationController: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private var processes: [ObjectIdentifier: Process] = [:]

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    func register(_ process: Process) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !cancelled else { return false }
        processes[ObjectIdentifier(process)] = process
        return true
    }

    func unregister(_ process: Process) {
        lock.lock()
        processes.removeValue(forKey: ObjectIdentifier(process))
        lock.unlock()
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let activeProcesses = Array(processes.values)
        lock.unlock()
        for process in activeProcesses where process.isRunning {
            process.terminate()
        }
    }
}

struct RASkippedImport: Identifiable {
    let id = UUID()
    let url: URL
    let reason: String
    let canClearRecord: Bool
}

@MainActor
final class RADecoderModel: ObservableObject {
    let outputLog = DecoderOutputLog()
    @Published var jobs: [RAAudioJob] = [] {
        didSet {
            if format == .audioVivid, !availableLayouts.contains(speakerLayout),
               let highest = availableLayouts.max(by: { $0.channelLabels.count < $1.channelLabels.count }) {
                selectVividLayoutAutomatically(highest)
            }
        }
    }
    @Published var isDropTargeted = false
    @Published var isProcessing = false
    @Published var skippedImports: [RASkippedImport] = []
    @Published var showsSkippedImportList = false
    @Published var exportLocation: RAExportLocation = .besideSource
    @Published var customFolder: URL?
    @Published var exportLayouts: Set<RAExportLayout> = [.splitChannels]
    @Published var selectedMonoChannels: Set<String>?
    @Published private(set) var isImporting = false
    private var importGeneration = UUID()
    private var importsInFlight = 0
    private var importTasks: [UUID: Task<Void, Never>] = [:]
    @Published var speakerLayout: RASpeakerLayout = RASpeakerLayout.standard22Point2 {
        didSet {
            if format == .audioVivid, !availableLayouts.contains(speakerLayout), let highest = availableLayouts.max(by: { $0.channelLabels.count < $1.channelLabels.count }) {
                selectVividLayoutAutomatically(highest)
            }
        }
    }
    @Published var mpegHEngine: MPEGHEngine = .mpegh3ddc
    @Published var workerCount = 2
    @Published var scanMessage: String?
    private var reservedOutputPaths = Set<String>()
    private var processedFiles: Set<RAProcessedFile> = []
    private var batchCancellation: RAProcessCancellationController?
    let format: SpatialDecodeFormat
    @Published private var vividSources: [URL: AudioVividDecoder.Info] = [:]
    var availableLayouts: [RASpeakerLayout] {
        guard format == .audioVivid else { return RASpeakerLayout.all }
        let pending = jobs.filter { $0.isRenderable && $0.state != .completed && vividSources[$0.inputURL] != nil }
        let sourceJobs = pending.isEmpty ? jobs.filter { $0.isRenderable && vividSources[$0.inputURL] != nil } : pending
        guard !sourceJobs.isEmpty else { return RASpeakerLayout.vividLayouts }
        let sources = sourceJobs.compactMap { vividSources[$0.inputURL] }
        guard sources.count == sourceJobs.count else { return [] }
        return RASpeakerLayout.vividLayouts(for: sources)
    }
    var hasObjectSources: Bool {
        jobs.contains { $0.isRenderable && (vividSources[$0.inputURL]?.objectCount ?? 0) > 0 }
    }
    var isWaitingForSourceLayout: Bool {
        let renderable = jobs.filter { $0.isRenderable && $0.state == .queued }
        return !renderable.isEmpty && renderable.contains { vividSources[$0.inputURL] == nil }
    }
    private let processedFilesDefaultsKey: String

    init(format: SpatialDecodeFormat = .mpegH) {
        self.format = format
        processedFilesDefaultsKey = format == .audioVivid ? "processedAudioVividFiles.v1" : "processedMPEGHFiles.v1"
        if format == .audioVivid { selectVividLayoutAutomatically(RASpeakerLayout.vividLayouts[0]) }

        if let data = UserDefaults.standard.data(forKey: processedFilesDefaultsKey),
           let saved = try? JSONDecoder().decode([RAProcessedFile].self, from: data) {
            processedFiles = Set(saved)
        }
    }

    private func selectVividLayoutAutomatically(_ layout: RASpeakerLayout) {
        speakerLayout = layout
    }

    var pendingCount: Int { jobs.filter { $0.isRenderable && $0.state == .queued }.count }
    var skippedCount: Int { jobs.filter { !$0.isRenderable }.count }
    var failedCount: Int { jobs.filter { if case .failed = $0.state { true } else { false } }.count }
    var renderableJobs: [RAAudioJob] { jobs.filter(\.isRenderable) }
    var canClearQueue: Bool { (!jobs.isEmpty || isImporting) && !isProcessing }
    var selectedMonoIndices: [Int] {
        guard exportLayouts.contains(.splitChannels) else { return [] }
        return (0..<max(0, speakerLayout.channelLabels.count - speakerLayout.objectCount)).filter { index in
            selectedMonoChannels?.contains(speakerLayout.channelLabels[index]) ?? true
        }
    }
    var selectedObjectIndices: [Int] {
        guard exportLayouts.contains(.objects), speakerLayout.objectCount > 0 else { return [] }
        return Array((speakerLayout.channelLabels.count - speakerLayout.objectCount)..<speakerLayout.channelLabels.count)
    }
    var validOutputSelection: Bool { exportLayouts.contains(.multichannel) || !selectedMonoIndices.isEmpty || !selectedObjectIndices.isEmpty || (format == .mpegH && exportLayouts.contains(.objects)) }
    func monoChannelSelected(_ name: String) -> Bool {
        exportLayouts.contains(.splitChannels) && (selectedMonoChannels?.contains(name) ?? true)
    }
    func setMonoChannel(_ name: String, selected: Bool) {
        guard !isProcessing, speakerLayout.channelLabels.contains(name) else { return }
        var names = Set(selectedMonoIndices.map { speakerLayout.channelLabels[$0] })
        if selected { names.insert(name) }
        else {
            if names.contains(name), let partner = speakerLayout.pairedExportChannel(for: name), names.contains(partner) {
                names.remove(partner)
            }
            names.remove(name)
        }
        selectedMonoChannels = names
        if names.isEmpty { exportLayouts.remove(.splitChannels) } else { exportLayouts.insert(.splitChannels) }
    }
    func selectAllMonoChannels(_ selected: Bool) {
        guard !isProcessing else { return }
        selectedMonoChannels = selected ? nil : []
        if selected { exportLayouts.insert(.splitChannels) } else { exportLayouts.remove(.splitChannels) }
    }
    func setMultichannelOutput(_ selected: Bool) {
        guard !isProcessing else { return }
        if selected { exportLayouts.insert(.multichannel) } else { exportLayouts.remove(.multichannel) }
    }
    func setObjectOutput(_ selected: Bool) {
        guard !isProcessing else { return }
        if selected { exportLayouts.insert(.objects) } else { exportLayouts.remove(.objects) }
    }
    var completedCount: Int { jobs.filter { if case .completed = $0.state { true } else { false } }.count }
    var activeCount: Int { jobs.filter { if case .decoding = $0.state { true } else if case .arranging = $0.state { true } else { false } }.count }
    var overallProgress: Double? {
        guard !renderableJobs.isEmpty else { return nil }
        var aggregate = 0.0
        for job in renderableJobs {
            switch job.state {
            case .completed, .failed: aggregate += 1
            case .decoding:
                guard let value = job.progress else { return nil }
                aggregate += value
            case .arranging: aggregate += 0.95
            case .queued: break
            }
        }
        return aggregate / Double(renderableJobs.count)
    }

    func chooseAudioOrFolder() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.prompt = "添加"
        panel.message = "选择音频文件或文件夹"
        if panel.runModal() == .OK { importAudioOrFolders(panel.urls) }
    }

    func chooseCustomFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.message = "选择 WAV 导出文件夹"
        if panel.runModal() == .OK, let url = panel.url {
            customFolder = url
            exportLocation = .custom
        }
    }

    func acceptDrop(_ providers: [NSItemProvider]) -> Bool {
        guard !isProcessing else { return false }
        let accepted = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
        guard !accepted.isEmpty else { return false }
        Task { @MainActor [weak self] in
            var urls: [URL] = []
            for provider in accepted {
                let url: URL? = await withCheckedContinuation { continuation in
                    _ = provider.loadObject(ofClass: URL.self) { url, _ in
                        continuation.resume(returning: url)
                    }
                }
                if let url, url.isFileURL { urls.append(url) }
            }
            self?.importAudioOrFolders(urls)
        }
        return true
    }

    func addDroppedURL(_ url: URL) {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        importAudioOrFolders([url])
    }

    func importAudioOrFolders(_ locations: [URL]) {
        guard !locations.isEmpty, !isProcessing else { return }
        let generation = importGeneration
        let importID = UUID()
        importsInFlight += 1
        isImporting = true
        scanMessage = "正在读取编码和时长…"
        importTasks[importID] = Task {
            let inspection = Task.detached(priority: .userInitiated) {
                await Self.inspectAudioFiles(in: locations, format: self.format)
            }
            let result = await withTaskCancellationHandler {
                await inspection.value
            } onCancel: { inspection.cancel() }
            guard !Task.isCancelled, generation == importGeneration else { return }
            importTasks[importID] = nil
            finishImport(result)
            importsInFlight -= 1
            isImporting = importsInFlight > 0
            scanMessage = isImporting ? "正在读取编码和时长…" : nil
        }
    }

    private func finishImport(_ result: (items: [RAInspectedInput], duplicates: [URL])) {
        var known = Set(jobs.map { $0.inputURL.standardizedFileURL.path })
        var additions: [RAAudioJob] = []
        var skipped: [RASkippedImport] = []
        for info in result.items {
            guard known.insert(info.url.standardizedFileURL.path).inserted else {
                skipped.append(RASkippedImport(url: info.url, reason: "已在队列中", canClearRecord: false))
                continue
            }
            var job = RAAudioJob(inputURL: info.url)
            job.codec = info.codec
            job.durationSeconds = info.duration
            job.skipReason = info.skipReason
            if format == .audioVivid, job.isRenderable {
                vividSources[info.url] = info.vividSource
                if let diagnostic = info.diagnostic {
                    job.state = .failed(diagnostic)
                    job.detail = diagnostic
                    outputLog.append(diagnostic, module: format.title, level: .error)
                }
            }
            if job.isRenderable && job.state == .queued && wasProcessed(info.url) {
                job.skipReason = "此前已处理过，或已存在导出文件"
                job.canClearRecord = true
                skipped.append(RASkippedImport(url: info.url, reason: job.skipReason!, canClearRecord: true))
            }
            additions.append(job)
        }
        skipped += result.duplicates.map { RASkippedImport(url: $0, reason: "本次选择中重复出现", canClearRecord: false) }
        skippedImports = skipped
        enqueue(additions)
        if format == .audioVivid, additions.contains(where: \.isRenderable),
           let highest = availableLayouts.max(by: { $0.channelLabels.count < $1.channelLabels.count }) {
            selectVividLayoutAutomatically(highest)
        }
    }

    func clearRecordAndRequeue(_ skipped: RASkippedImport) {
        guard skipped.canClearRecord, !isProcessing else { return }
        guard FileManager.default.fileExists(atPath: skipped.url.path) else {
            scanMessage = "文件已不存在，无法重新加入：\(skipped.url.lastPathComponent)"
            return
        }
        let path = skipped.url.standardizedFileURL.path
        processedFiles = Set(processedFiles.filter { $0.path != path })
        saveProcessedFiles()
        if let index = jobs.firstIndex(where: { $0.inputURL.standardizedFileURL.path == path && $0.canClearRecord }) {
            jobs[index].skipReason = nil
            jobs[index].canClearRecord = false
            jobs[index].state = .queued
        }
        skippedImports.removeAll { $0.url.standardizedFileURL.path == path }
        scanMessage = nil
    }

    func requeue(_ job: RAAudioJob) {
        clearRecordAndRequeue(RASkippedImport(url: job.inputURL, reason: job.skipReason ?? "", canClearRecord: job.canClearRecord))
    }

    private func enqueue(_ additions: [RAAudioJob]) {
        jobs.append(contentsOf: additions)
        Task {
            for job in additions {
                let cover = await Self.readArtwork(from: job.inputURL)
                guard let index = jobs.firstIndex(where: { $0.id == job.id }) else { continue }
                jobs[index].artwork = cover
            }
        }
    }

    func clearQueue() {
        guard canClearQueue else { return }
        importGeneration = UUID()
        for task in importTasks.values { task.cancel() }
        importTasks.removeAll()
        importsInFlight = 0
        isImporting = false
        jobs = []
        vividSources = [:]
        skippedImports = []
        scanMessage = nil
        showsSkippedImportList = false
    }

    func moveJob(_ id: UUID, to targetID: UUID) {
        guard !isProcessing, id != targetID,
              let source = jobs.firstIndex(where: { $0.id == id }),
              let target = jobs.firstIndex(where: { $0.id == targetID }) else { return }
        let job = jobs.remove(at: source)
        jobs.insert(job, at: target)
    }

    func moveJob(_ id: UUID, to targetID: UUID, afterTarget: Bool) {
        guard let source = jobs.firstIndex(where: { $0.id == id }),
              let target = jobs.firstIndex(where: { $0.id == targetID }), id != targetID else { return }
        let destination = target + (afterTarget ? 1 : 0) - (source < target ? 1 : 0)
        moveJob(id, to: jobs[destination].id)
    }

    func outputFolder(for job: RAAudioJob) -> URL {
        exportLocation == .custom ? customFolder ?? job.inputURL.deletingLastPathComponent() : job.inputURL.deletingLastPathComponent()
    }

    private func wasProcessed(_ url: URL) -> Bool {
        if let signature = RAProcessedFile(url: url), processedFiles.contains(signature) { return true }
        let stem = url.deletingPathExtension().lastPathComponent
        let directory = url.deletingLastPathComponent()
        let legacyAndCurrentOutputs = [
            "\(stem)_decoded.wav",
            "\(stem)_22.2.wav",
            "\(stem)_22.2_channels",
            "\(stem)_channels"
        ]
        return legacyAndCurrentOutputs.contains { FileManager.default.fileExists(atPath: directory.appendingPathComponent($0).path) }
    }

    func remove(_ job: RAAudioJob) {
        guard !isProcessing else { return }
        jobs.removeAll { $0.id == job.id }
    }

    func retry(_ job: RAAudioJob) {
        guard !isProcessing, let index = jobs.firstIndex(where: { $0.id == job.id }), case .failed = jobs[index].state else { return }
        jobs[index].state = .queued
        jobs[index].framesProcessed = 0
        jobs[index].totalFrames = 0
        jobs[index].outputURLs = []
        jobs[index].detail = nil
    }

    func clearFinished() {
        guard !isProcessing else { return }
        jobs.removeAll { if case .completed = $0.state { true } else { false } }
    }

    var startBlockReason: String? {
        if isImporting { return "正在读取音频，请稍后再开始。" }
        if format == .audioVivid && !availableLayouts.contains(speakerLayout) {
            return isWaitingForSourceLayout ? "正在读取 Audio Vivid 源声道结构，请稍后再开始。"
                : "所选布局不匹配，请按相同源结构分批解码。"
        }
        if !validOutputSelection { return "至少勾选一种 WAV 输出方式。" }
        if exportLocation == .custom && customFolder == nil { return "请先选择自定义导出文件夹。" }
        return nil
    }

    func startBatch(failedOnly: Bool = false) {
        guard !isProcessing, !isImporting else { return }
        let batch = jobs.filter { job in
            guard job.isRenderable else { return false }
            if case .failed = job.state { return failedOnly }
            return !failedOnly && job.state == .queued
        }
        guard !batch.isEmpty else { return }
        if let reason = startBlockReason {
            scanMessage = reason
            outputLog.append(reason, module: format.title, level: .error)
            return
        }
        let ffmpeg = Self.findFFmpeg()
        if ffmpeg == nil {
            scanMessage = "内置 FFmpeg 缺失，请重新安装完整 App。"
            return
        }
        let decoder = Bundle.main.resourceURL!.appendingPathComponent(format == .audioVivid ? "AudioVivid/vivid" : mpegHEngine.executable)
        guard FileManager.default.isExecutableFile(atPath: decoder.path) else {
            scanMessage = "内置 \(format.title) 解码器缺失，请重新安装完整 App。"
            return
        }
        if failedOnly { batch.forEach { retry($0) } }
        let queuedIDs = batch.map(\.id)
        isProcessing = true
        scanMessage = nil
        let cancellation = RAProcessCancellationController()
        batchCancellation = cancellation
        let concurrency = format == .audioVivid ? 1 : workerCount
        let layouts = exportLayouts
        let speakerLayout = speakerLayout
        let monoIndices = selectedMonoIndices
        for job in jobs where !job.isRenderable {
            outputLog.append("跳过 \(job.inputURL.lastPathComponent)：\(job.skipReason ?? "")", module: format.title, level: .warning)
        }
        Task { [weak self] in
            guard let self else { return }
            await withTaskGroup(of: Void.self) { group in
                var nextIndex = 0
                for _ in 0..<min(concurrency, queuedIDs.count) {
                    let id = queuedIDs[nextIndex]
                    nextIndex += 1
                    group.addTask { await self.process(id: id, decoder: decoder, ffmpeg: ffmpeg, layouts: layouts, speakerLayout: speakerLayout, monoIndices: monoIndices, cancellation: cancellation) }
                }
                while await group.next() != nil {
                    if !cancellation.isCancelled, nextIndex < queuedIDs.count {
                        let id = queuedIDs[nextIndex]
                        nextIndex += 1
                        group.addTask { await self.process(id: id, decoder: decoder, ffmpeg: ffmpeg, layouts: layouts, speakerLayout: speakerLayout, monoIndices: monoIndices, cancellation: cancellation) }
                    }
                }
            }
            self.isProcessing = false
            self.batchCancellation = nil
            let ids = Set(queuedIDs)
            let results = self.jobs.filter { ids.contains($0.id) }
            let completed = results.filter { $0.state == .completed }.count
            let failed = results.filter { if case .failed = $0.state { true } else { false } }.count
            self.scanMessage = cancellation.isCancelled
                ? "已取消队列，未完成的文件保留在队列中。"
                : "批量处理完成，成功 \(completed) 个，失败 \(failed) 个。"
        }
    }

    func cancelBatch() {
        if isProcessing { outputLog.append("请求取消解码队列", module: format.title, level: .warning) }
        batchCancellation?.cancel()
    }

    func reveal(_ job: RAAudioJob) {
        guard !job.outputURLs.isEmpty else { return }
        NSWorkspace.shared.activateFileViewerSelecting(job.outputURLs)
    }

    private func process(id: UUID, decoder: URL, ffmpeg: URL?, layouts: Set<RAExportLayout>, speakerLayout: RASpeakerLayout, monoIndices: [Int], cancellation: RAProcessCancellationController) async {
        guard !cancellation.isCancelled else { return }
        guard let index = jobs.firstIndex(where: { $0.id == id }) else { return }
        let job = jobs[index]
        let jobSourceInfo = vividSources[job.inputURL]
        var jobLayout = speakerLayout
        if format == .audioVivid, let jobSourceInfo, (jobSourceInfo.objectCount ?? 0) > 0,
           let sourceLayout = RASpeakerLayout.vividLayouts(for: [jobSourceInfo]).first {
            jobLayout = sourceLayout
        }
        let jobMonoIndices = monoIndices.compactMap { index -> Int? in
            guard speakerLayout.channelLabels.indices.contains(index) else { return nil }
            let name = speakerLayout.channelLabels[index]
            return jobLayout.channelLabels.firstIndex(of: name)
        }
        let destination = outputFolder(for: job)
        let stem = job.inputURL.deletingPathExtension().lastPathComponent
        let keepMultichannel = layouts.contains(.multichannel)
        let splitChannels = !jobMonoIndices.isEmpty
        let jobObjectIndices = layouts.contains(.objects) && jobLayout.objectCount > 0
            ? Array((jobLayout.channelLabels.count - jobLayout.objectCount)..<jobLayout.channelLabels.count) : []
        let intermediate = reserveURL(in: destination, name: "\(stem)_\(jobLayout.fileTag)_working", extension: "wav")
        let multichannelOutput = keepMultichannel ? reserveURL(in: destination, name: "\(stem)_\(jobLayout.fileTag)", extension: "wav") : nil
        let channelFolder = splitChannels ? reserveURL(in: destination, name: "\(stem)_\(jobLayout.fileTag)_channels", extension: nil) : nil
        let captureObjects = format == .mpegH && layouts.contains(.objects)
        let objectTimeline = captureObjects ? reserveURL(in: destination, name: "\(stem)_object_working", extension: "csv") : nil
        let objectPCM = captureObjects ? reserveURL(in: destination, name: "\(stem)_object_working", extension: "pcm") : nil
        defer {
            for url in [objectTimeline, objectPCM].compactMap({ $0 }) { try? FileManager.default.removeItem(at: url) }
        }
        let objectFolder = captureObjects || !jobObjectIndices.isEmpty ? reserveURL(in: destination, name: "\(stem)_objects", extension: nil) : nil
        jobs[index].state = .decoding
        jobs[index].detail = nil

        let module = "\(format.title) · \(job.inputURL.lastPathComponent)"
        let rawSource = format == .audioVivid && (jobSourceInfo?.objectCount ?? 0) > 0
        outputLog.append("输入：\(job.inputURL.path)\n\(rawSource ? "保留源声道" : "目标布局：\(jobLayout.title)")；声道顺序：\(jobLayout.channelLabels.joined(separator: ", "))", module: module)

        let objectsOnly = captureObjects && !keepMultichannel && !splitChannels
        let decoderOutput = objectsOnly ? URL(fileURLWithPath: "/dev/null") : intermediate
        let result = await Self.runDecoder(input: job.inputURL, output: decoderOutput, decoder: decoder, cicp: jobLayout.cicp, channelOrder: jobLayout.channelLabels.joined(separator: ","), rawSource: rawSource, objectTimeline: objectTimeline, objectPCM: objectPCM, cancellation: cancellation, log: { [weak self] text, level in
            await self?.outputLog.append(text, module: module, level: level)
        }) { [weak self] frames, total in
            await self?.update(id: id, frames: frames, total: total)
        }
        if cancellation.isCancelled {
            try? FileManager.default.removeItem(at: intermediate)
            if let multichannelOutput { try? FileManager.default.removeItem(at: multichannelOutput) }
            if let channelFolder { try? FileManager.default.removeItem(at: channelFolder) }
            if let objectFolder { try? FileManager.default.removeItem(at: objectFolder) }
            restoreQueuedJob(id)
            outputLog.append("已取消；已清理未完成输出", module: module, level: .warning)
            return
        }
        guard let freshIndex = jobs.firstIndex(where: { $0.id == id }) else { return }
        guard result.status == 0, objectsOnly || result.outputBytes > 44 else {
            try? FileManager.default.removeItem(at: intermediate)
            let detail = result.error ?? Self.failureMessage(from: result.log)
            jobs[freshIndex].state = .failed(detail)
            jobs[freshIndex].detail = detail
            outputLog.append(detail, module: module, level: .error)
            return
        }

        jobs[freshIndex].state = .arranging
        do {
            guard let ffmpeg else { throw RAWAVError.write("找不到 FFmpeg") }
            var outputs: [URL] = []
            if keepMultichannel || splitChannels || !jobObjectIndices.isEmpty {
                outputs = try await Self.exportWAVs(
                    from: intermediate,
                    sourceName: stem,
                    multichannelOutput: multichannelOutput,
                    channelFolder: channelFolder,
                    objectFolder: captureObjects ? nil : objectFolder,
                    ffmpeg: ffmpeg,
                    layout: jobLayout,
                    monoIndices: jobMonoIndices,
                    objectIndices: jobObjectIndices,
                    cancellation: cancellation,
                    log: { [weak self] text, level in
                        await self?.outputLog.append(text, module: "FFmpeg · \(job.inputURL.lastPathComponent)", level: level)
                    }
                )
            }
            if let objectTimeline, let objectPCM, let objectFolder {
                try await Self.exportMPEGHObjects(timeline: objectTimeline, pcm: objectPCM, folder: objectFolder,
                                                 ffmpeg: ffmpeg, cancellation: cancellation)
                outputs.append(objectFolder)
            }
            if cancellation.isCancelled {
                try? FileManager.default.removeItem(at: intermediate)
                if let multichannelOutput { try? FileManager.default.removeItem(at: multichannelOutput) }
                if let channelFolder { try? FileManager.default.removeItem(at: channelFolder) }
                if let objectFolder { try? FileManager.default.removeItem(at: objectFolder) }
                restoreQueuedJob(id)
                outputLog.append("已取消；已清理未完成输出", module: module, level: .warning)
                return
            }
            try? FileManager.default.removeItem(at: intermediate)
            if let finalIndex = jobs.firstIndex(where: { $0.id == id }) {
                jobs[finalIndex].outputURLs = outputs
                jobs[finalIndex].state = .completed
                markProcessed(jobs[finalIndex].inputURL)
                outputLog.append(outputs.map { "已保存并校验：\($0.path)" }.joined(separator: "\n"), module: module)
                outputLog.flush()
            }
        } catch {
            try? FileManager.default.removeItem(at: intermediate)
            if let multichannelOutput { try? FileManager.default.removeItem(at: multichannelOutput) }
            if let channelFolder { try? FileManager.default.removeItem(at: channelFolder) }
            if let objectFolder { try? FileManager.default.removeItem(at: objectFolder) }
            if cancellation.isCancelled {
                restoreQueuedJob(id)
                outputLog.append("已取消；已清理未完成输出", module: module, level: .warning)
                return
            }
            if let finalIndex = jobs.firstIndex(where: { $0.id == id }) {
                jobs[finalIndex].state = .failed("WAV 输出失败：\(error.localizedDescription)")
                jobs[finalIndex].detail = "WAV 输出失败：\(error.localizedDescription)"
                outputLog.append(jobs[finalIndex].detail!, module: module, level: .error)
            }
        }
    }

    private func restoreQueuedJob(_ id: UUID) {
        guard let index = jobs.firstIndex(where: { $0.id == id }) else { return }
        jobs[index].state = .queued
        jobs[index].framesProcessed = 0
        jobs[index].totalFrames = 0
        jobs[index].outputURLs = []
        jobs[index].detail = nil
    }

    private func update(id: UUID, frames: Int, total: Int) {
        guard let index = jobs.firstIndex(where: { $0.id == id }) else { return }
        if total > 0 { jobs[index].totalFrames = total }
        let limit = jobs[index].totalFrames > 0 ? jobs[index].totalFrames : Int.max
        jobs[index].framesProcessed = min(limit, max(jobs[index].framesProcessed, frames))
    }

    private func markProcessed(_ url: URL) {
        guard let signature = RAProcessedFile(url: url) else { return }
        processedFiles.insert(signature)
        saveProcessedFiles()
    }

    private func saveProcessedFiles() {
        if let data = try? JSONEncoder().encode(Array(processedFiles)) {
            UserDefaults.standard.set(data, forKey: processedFilesDefaultsKey)
        }
    }

    private func reserveURL(in directory: URL, name: String, extension ext: String?) -> URL {
        let fileManager = FileManager.default
        var candidate = directory.appendingPathComponent(name).appendingPathExtensionIfPresent(ext)
        var suffix = 2
        while fileManager.fileExists(atPath: candidate.path) || reservedOutputPaths.contains(candidate.standardizedFileURL.path) {
            candidate = directory.appendingPathComponent("\(name) (\(suffix))").appendingPathExtensionIfPresent(ext)
            suffix += 1
        }
        reservedOutputPaths.insert(candidate.standardizedFileURL.path)
        return candidate
    }

    nonisolated private static func inspectAudioFiles(in locations: [URL], format: SpatialDecodeFormat) async -> (items: [RAInspectedInput], duplicates: [URL]) {
        var candidates: [URL] = []
        var duplicates: [URL] = []
        var seen = Set<String>()
        for location in locations {
            guard !Task.isCancelled else { break }
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: location.path, isDirectory: &isDirectory) else { continue }
            for file in isDirectory.boolValue ? regularFiles(in: location) : [location] {
                guard !AudioImportFiles.isArtworkVideo(file) else { continue }
                let url = file.standardizedFileURL
                if seen.insert(url.path).inserted { candidates.append(url) } else { duplicates.append(url) }
            }
        }
        let sorted = candidates.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        let items = await withTaskGroup(of: (Int, RAInspectedInput).self) { group in
            var results: [Int: RAInspectedInput] = [:]
            var next = 0
            for _ in 0..<min(4, sorted.count) {
                let index = next; next += 1
                group.addTask { (index, await RAInspectedInput.inspect(sorted[index], format: format)) }
            }
            while let (index, info) = await group.next() {
                if Task.isCancelled { group.cancelAll(); break }
                results[index] = info
                if next < sorted.count {
                    let index = next; next += 1
                    group.addTask { (index, await RAInspectedInput.inspect(sorted[index], format: format)) }
                }
            }
            return sorted.indices.compactMap { results[$0] }
        }
        return (items, duplicates)
    }

    nonisolated private static func regularFiles(in folder: URL) -> [URL] {
        guard let enumerator = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey, .isHiddenKey], options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
        var files: [URL] = []
        for case let url as URL in enumerator {
            guard !Task.isCancelled else { break }
            guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isHiddenKey]), values.isRegularFile == true, values.isHidden != true else { continue }
            files.append(url)
        }
        return files
    }

    nonisolated static func isMPEGHAudio(_ url: URL) async -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        let header = handle.readData(ofLength: 32)
        try? handle.close()
        // MHAS sync is a packet header followed by the A5 sync payload.
        if header.starts(with: [0xC0, 0x01, 0xA5]) { return true }
        // AVFoundation can omit unsupported MPEG-H sample descriptions.
        // Probe ISO BMFF audio sample entries with the bundled reader instead.
        if header.count >= 8, ["ftyp", "moov", "mdat", "free", "skip", "wide"].contains(String(decoding: header[4..<8], as: UTF8.self)) {
            guard let executable = Bundle.main.resourceURL?.appendingPathComponent("OpenJOC/ffprobe") else { return false }
            let task = Process(), pipe = Pipe()
            task.executableURL = executable
            task.arguments = ["-v", "error", "-select_streams", "a", "-show_entries", "stream=codec_tag_string", "-of", "json", url.path]
            task.standardOutput = pipe
            task.standardError = FileHandle.nullDevice
            do {
                try task.run()
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                task.waitUntilExit()
                guard task.terminationStatus == 0,
                      let result = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let streams = result["streams"] as? [[String: Any]] else { return false }
                return streams.contains { ["mha1", "mhm1"].contains($0["codec_tag_string"] as? String ?? "") }
            } catch { return false }
        }
        let asset = AVURLAsset(url: url)
        if let tracks = try? await asset.loadTracks(withMediaType: .audio) {
            for track in tracks {
                guard let descriptions = try? await track.load(.formatDescriptions) else { continue }
                for description in descriptions {
                    let subtype = CMFormatDescriptionGetMediaSubType(description)
                    let tag = String(bytes: [UInt8((subtype >> 24) & 255), UInt8((subtype >> 16) & 255), UInt8((subtype >> 8) & 255), UInt8(subtype & 255)], encoding: .ascii)
                    if tag == "mha1" || tag == "mhm1" { return true }
                }
            }
        }
        return false
    }

    nonisolated private static func readArtwork(from url: URL) async -> Data? {
        let asset = AVURLAsset(url: url)
        guard let metadata = try? await asset.load(.commonMetadata),
              let item = metadata.first(where: { $0.commonKey == .commonKeyArtwork }) else { return nil }
        return try? await item.load(.dataValue)
    }

    nonisolated private static func findFFmpeg() -> URL? {
        guard let candidate = Bundle.main.resourceURL?.appendingPathComponent("OpenJOC/ffmpeg"),
              FileManager.default.isExecutableFile(atPath: candidate.path) else { return nil }
        return candidate
    }

    nonisolated private static func exportWAVs(from input: URL, sourceName: String, multichannelOutput: URL?, channelFolder: URL?, objectFolder: URL?, ffmpeg: URL, layout: RASpeakerLayout, monoIndices: [Int], objectIndices: [Int], cancellation: RAProcessCancellationController, log: @escaping @Sendable (String, OutputLogLevel) async -> Void) async throws -> [URL] {
        let labels = layout.channelLabels
        let multichannelLabels = Array(labels.prefix(labels.count - layout.objectCount))
        // The native testbench can return success after falling back from an invalid
        // configuration. Validate its PCM header before assigning output channels.
        let decoded = try AVAudioFile(forReading: input)
        guard decoded.length > 0,
              decoded.fileFormat.channelCount == labels.count,
              (decoded.fileFormat.settings[AVLinearPCMBitDepthKey] as? NSNumber)?.intValue == (layout.cicp < 0 ? 32 : 24) else {
            throw RAWAVError.unsupported("解码结果与所选 \(layout.cicp < 0 ? layout.title : "CICP \(layout.cicp)") 不符：需要 \(labels.count) 声道的 PCM。")
        }
        // CICP 13's native order differs from the user-facing 22.2 order. Other layouts
        // stay in the exact order selected from libmpegh's CICP speaker-set table.
        let sourceChannels = layout.cicp == 13
            ? [6, 7, 2, 3, 4, 5, 0, 1, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22, 23]
            : Array(labels.indices)
        var filters: [String] = []
        // Uppercase C preserves an unordered channel layout. A generic lowercase c
        // would tag, for example, eight height-enabled channels as ordinary 7.1.
        var arguments = ["-hide_banner", "-nostdin", "-y", "-channel_layout", "\(labels.count)C", "-i", input.path]

        if multichannelOutput != nil {
            let assignments = sourceChannels.prefix(multichannelLabels.count).enumerated().map { "c\($0.offset)=c\($0.element)" }.joined(separator: "|")
            filters.append("[0:a]pan=\(multichannelLabels.count)C|\(assignments)[ordered]")
        }
        if channelFolder != nil {
            for channel in monoIndices {
                filters.append("[0:a]pan=mono|c0=c\(sourceChannels[channel])[mono\(channel)]")
            }
        }
        if objectFolder != nil {
            for channel in objectIndices {
                filters.append("[0:a]pan=mono|c0=c\(sourceChannels[channel])[object\(channel)]")
            }
        }
        if !filters.isEmpty { arguments += ["-filter_complex", filters.joined(separator: ";")] }

        if let multichannelOutput {
            arguments += ["-map", "[ordered]", "-c:a", layout.cicp < 0 ? "pcm_f32le" : "pcm_s24le", "-rf64", "auto",
                          "-metadata", "comment=\(layout.cicp < 0 ? "Audio Vivid " + layout.title : "CICP \(layout.cicp)"); channel order: \(multichannelLabels.joined(separator: ", "))", multichannelOutput.path]
        }
        if let channelFolder {
            try FileManager.default.createDirectory(at: channelFolder, withIntermediateDirectories: false)
            for channel in monoIndices {
                let number = String(format: "%02d", channel + 1)
                let output = channelFolder.appendingPathComponent("\(sourceName)_\(layout.fileTag)_\(number).\(labels[channel]).wav")
                arguments += ["-map", "[mono\(channel)]", "-c:a", layout.cicp < 0 ? "pcm_f32le" : "pcm_s24le", "-rf64", "auto", output.path]
            }
        }
        if let objectFolder {
            try FileManager.default.createDirectory(at: objectFolder, withIntermediateDirectories: false)
            for channel in objectIndices {
                let objectNumber = channel - (labels.count - layout.objectCount) + 1
                let output = objectFolder.appendingPathComponent("\(sourceName)_Object_\(String(format: "%02d", objectNumber)).wav")
                arguments += ["-map", "[object\(channel)]", "-c:a", layout.cicp < 0 ? "pcm_f32le" : "pcm_s24le", "-rf64", "auto", output.path]
            }
        }

        let result = await Task.detached(priority: .utility) {
            let process = Process()
            process.executableURL = ffmpeg
            process.arguments = arguments
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = pipe
            // Log callbacks can resume on another thread. Observe exit before
            // launching so the reader never depends on its original run loop.
            let exit = AsyncStream<Void>.makeStream()
            process.terminationHandler = { _ in exit.continuation.finish() }
            do {
                await log("启动：\(ffmpeg.path)\n参数：\(arguments)", .info)
                try process.run()
                guard cancellation.register(process) else {
                    process.terminate()
                    process.waitUntilExit()
                    return (-1, "", Optional("cancelled"))
                }
                defer { cancellation.unregister(process) }
                var captured = ""
                let stream = EngineLogStream()
                while true {
                    let data = pipe.fileHandleForReading.availableData
                    let lines = stream.consume(data, final: data.isEmpty).joined(separator: "\n")
                    if !lines.isEmpty {
                        captured.append(lines + "\n")
                        await log(lines, .info)
                    }
                    if captured.count > 64_000 { captured.removeFirst(captured.count - 64_000) }
                    if data.isEmpty { break }
                }
                for await _ in exit.stream {}
                await log("进程退出，退出码 \(process.terminationStatus)", cancellation.isCancelled ? .warning : (process.terminationStatus == 0 ? .info : .error))
                return (Int(process.terminationStatus), captured, Optional<String>.none)
            } catch {
                await log("无法启动 FFmpeg：\(error.localizedDescription)", .error)
                return (-1, "", Optional(error.localizedDescription))
            }
        }.value

        guard result.0 == 0 else {
            throw RAWAVError.write(result.2 ?? String(result.1.suffix(700)))
        }
        if let multichannelOutput {
            let size = (try? FileManager.default.attributesOfItem(atPath: multichannelOutput.path)[.size] as? NSNumber)?.intValue ?? 0
            guard size > 44 else { throw RAWAVError.write("FFmpeg 生成的多声道 WAV 数据不完整。") }
        }
        if let channelFolder {
            let outputURLs = try FileManager.default.contentsOfDirectory(at: channelFolder, includingPropertiesForKeys: nil)
            guard outputURLs.count == monoIndices.count else { throw RAWAVError.write("FFmpeg 未生成完整的 \(monoIndices.count) 个声道文件。\(result.1.suffix(300))") }
        }
        if let objectFolder {
            let outputURLs = try FileManager.default.contentsOfDirectory(at: objectFolder, includingPropertiesForKeys: nil)
            guard outputURLs.count == objectIndices.count else { throw RAWAVError.write("FFmpeg 未生成完整的 \(objectIndices.count) 个音频对象文件。\(result.1.suffix(300))") }
        }
        return [multichannelOutput, channelFolder, objectFolder].compactMap { $0 }
    }

    nonisolated private static func exportMPEGHObjects(timeline: URL, pcm: URL, folder: URL, ffmpeg: URL,
                                                      cancellation: RAProcessCancellationController) async throws {
        try await Task.detached(priority: .utility) {
            let file = try FileHandle(forReadingFrom: timeline)
            defer { try? file.close() }
            let header = String(decoding: try file.read(upToCount: 128) ?? Data(), as: UTF8.self)
                .split(separator: "\n").first?.split(separator: ",") ?? []
            let size = (try FileManager.default.attributesOfItem(atPath: pcm.path)[.size] as? NSNumber)?.int64Value ?? 0
            guard header.count == 4, header[0] == "MPEGH-OAM", ["1","2"].contains(header[1]),
                  let rate = Int(header[2]), (8_000...192_000).contains(rate),
                  let count = Int(header[3]), (1...128).contains(count),
                  size > 0, size % Int64(count * 4) == 0
            else { throw RAWAVError.unsupported("音源没有可导出的 MPEG-H 对象 PCM。") }

            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            var arguments = ["-hide_banner", "-loglevel", "error", "-nostdin", "-f", "f32le",
                             "-ar", String(rate), "-ac", String(count), "-channel_layout", "\(count)C", "-i", pcm.path]
            for object in 0..<count {
                let output = folder.appendingPathComponent(String(format: "Object_%02d.wav", object + 1))
                arguments += ["-map", "0:a:0", "-af", "pan=mono|c0=c\(object)", "-c:a", "pcm_f32le", "-rf64", "auto", output.path]
            }
            let process = Process()
            let errors = Pipe()
            process.executableURL = ffmpeg
            process.arguments = arguments
            process.standardError = errors
            try process.run()
            guard cancellation.register(process) else {
                process.terminate()
                process.waitUntilExit()
                throw CancellationError()
            }
            defer { cancellation.unregister(process) }
            let diagnostic = errors.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else {
                throw RAWAVError.write(String(decoding: diagnostic.suffix(1000), as: UTF8.self))
            }
            try FileManager.default.copyItem(at: timeline, to: folder.appendingPathComponent("Object_Trajectories.csv"))
        }.value
    }

    nonisolated private static func runDecoder(input: URL, output: URL, decoder: URL, cicp: Int, channelOrder: String, rawSource: Bool, objectTimeline: URL? = nil, objectPCM: URL? = nil, cancellation: RAProcessCancellationController, log: @escaping @Sendable (String, OutputLogLevel) async -> Void, progress: @escaping @Sendable (Int, Int) async -> Void) async -> RADecodeResult {
        await Task.detached(priority: .userInitiated) {
            let scoped = input.startAccessingSecurityScopedResource()
            defer { if scoped { input.stopAccessingSecurityScopedResource() } }
            let process = Process()
            process.executableURL = decoder
            if decoder.lastPathComponent == "mpegh3ddc" {
                process.arguments = [input.path, "--layout", String(cicp), "--wave", output.path]
                if let objectTimeline, let objectPCM {
                    process.arguments?.append(contentsOf: ["--timeline", objectTimeline.path, "--objects", objectPCM.path])
                }
            } else {
                process.arguments = cicp < 0 ? ["decode", input.path, rawSource ? "source" : channelOrder, output.path] : ["-ifile:\(input.path)", "-ofile:\(output.path)", "-pcmsz:24", "-cicp:\(cicp)"]
                if let objectTimeline, let objectPCM {
                    process.arguments?.append(contentsOf: ["-object-timeline:\(objectTimeline.path)", "-object-pcm:\(objectPCM.path)"])
                }
            }
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = pipe
            // Log callbacks can resume on another thread. Observe exit before
            // launching so the reader never depends on its original run loop.
            let exit = AsyncStream<Void>.makeStream()
            process.terminationHandler = { _ in exit.continuation.finish() }
            do {
                await log("启动：\(decoder.path)\n参数：\(process.arguments ?? [])", .info)
                try process.run()
                guard cancellation.register(process) else {
                    process.terminate()
                    process.waitUntilExit()
                    return RADecodeResult(status: -1, outputBytes: 0, log: "", error: "cancelled")
                }
                defer { cancellation.unregister(process) }
                var captured = ""
                var latestFrames = 0
                var latestTotal = 0
                var nativeFailure: String?
                let stream = EngineLogStream()
                while true {
                    let data = pipe.fileHandleForReading.availableData
                    let lines = stream.consume(data, final: data.isEmpty).joined(separator: "\n")
                    if !lines.isEmpty {
                        captured.append(lines + "\n")
                        await log(lines, .info)
                    }
                    if data.isEmpty { break }
                    // The upstream testbench does not propagate every fatal error
                    // through its exit code. Keep the error even as the log rolls.
                    if let range = captured.range(of: "\nfatal error:"), nativeFailure == nil {
                        nativeFailure = String(captured[range.lowerBound...].prefix(500))
                    }
                    if captured.count > 32_000 { captured.removeFirst(captured.count - 32_000) }
                    latestTotal = Self.lastInteger(after: "MPEGH_TOTAL_FRAMES:", in: captured) ?? latestTotal
                    if let parsedFrames = (cicp < 0 ? Self.lastInteger(after: "frames=", in: captured) : Self.lastFrameCount(in: captured)), parsedFrames > latestFrames {
                        latestFrames = latestTotal > 0 ? min(parsedFrames, latestTotal) : parsedFrames
                        await progress(latestFrames, latestTotal)
                    } else if latestTotal > 0 {
                        await progress(latestFrames, latestTotal)
                    }
                }
                for await _ in exit.stream {}
                await log("进程退出，退出码 \(process.terminationStatus)", cancellation.isCancelled ? .warning : (process.terminationStatus == 0 && nativeFailure == nil ? .info : .error))
                let byteCount = (try? FileManager.default.attributesOfItem(atPath: output.path)[.size] as? NSNumber)?.intValue ?? 0
                if latestTotal > 0, latestFrames < latestTotal, nativeFailure == nil {
                    nativeFailure = "音轨未完整解码：\(latestFrames) / \(latestTotal) 帧。"
                }
                return RADecodeResult(status: nativeFailure == nil ? process.terminationStatus : -1,
                                     outputBytes: byteCount, log: captured, error: nativeFailure)
            } catch {
                await log("无法启动解码器：\(error.localizedDescription)", .error)
                return RADecodeResult(status: -1, outputBytes: 0, log: "", error: error.localizedDescription)
            }
        }.value
    }

    nonisolated private static func lastInteger(after marker: String, in text: String) -> Int? {
        guard let range = text.range(of: marker, options: .backwards) else { return nil }
        let digits = text[range.upperBound...].drop(while: { $0.isWhitespace }).prefix(while: { $0.isNumber })
        return Int(digits)
    }

    nonisolated private static func lastFrameCount(in text: String) -> Int? {
        guard let expression = try? NSRegularExpression(pattern: #"Frames Processed\s*:\s*\[\s*(\d+)\s*\]"#) else { return nil }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = expression.matches(in: text, range: range).last,
              let digitsRange = Range(match.range(at: 1), in: text) else { return nil }
        return Int(text[digitsRange])
    }

    nonisolated private static func failureMessage(from log: String) -> String {
        let trimmed = log.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "无法读取 MPEG-H 3D Audio 音轨。请确认内容是受支持的 MP4 或 MHAS。" : String(trimmed.suffix(500))
    }

}

/// Queue labels come from content inspection, independently of renderer eligibility.
private struct RAInspectedInput: Sendable {
    let url: URL
    let codec: String
    let duration: Double
    let skipReason: String?
    let vividSource: AudioVividDecoder.Info?
    let diagnostic: String?

    static func inspect(_ url: URL, format: SpatialDecodeFormat) async -> Self {
        let vividCandidate = AudioVividDecoder.isCandidate(url)
        let inspection = vividCandidate ? AudioVividDecoder.probeResult(url) : nil
        let vivid = inspection?.info
        let mpegH = vividCandidate ? false : await RADecoderModel.isMPEGHAudio(url)
        let metadata = probe(url)
        let codec = vividCandidate ? "AV3A" : mpegH ? "MPEG-H 3D Audio" : metadata.codec
        let matches = format == .audioVivid ? vividCandidate : mpegH
        let reason = matches ? nil : codec == "编码未知" ? "无法读取音轨信息"
            : "\(codec)（非\(format == .audioVivid ? "Audio Vivid" : "360 Reality Audio")音频）"
        let seconds = vivid?.duration ?? metadata.duration
        return Self(url: url, codec: codec, duration: seconds.isFinite && seconds > 0 ? seconds : 0,
                    skipReason: reason, vividSource: vivid, diagnostic: inspection?.error)
    }

    private static func probe(_ url: URL) -> (codec: String, duration: Double) {
        guard let executable = Bundle.main.resourceURL?.appendingPathComponent("OpenJOC/ffprobe") else { return ("编码未知", 0) }
        let process = Process(), pipe = Pipe()
        process.executableURL = executable
        process.arguments = ["-v", "error", "-select_streams", "a", "-show_entries",
                             "stream=codec_name,codec_tag_string,profile,duration:format=duration", "-of", "json", url.path]
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            let timeout = DispatchWorkItem { if process.isRunning { process.terminate() } }
            DispatchQueue.global().asyncAfter(deadline: .now() + 15, execute: timeout)
            defer { timeout.cancel() }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0,
                  let result = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { return ("编码未知", 0) }
            let streams = result["streams"] as? [[String: Any]] ?? []
            let names = streams.compactMap { stream -> String? in
                guard let name = stream["codec_name"] as? String else { return nil }
                switch name {
                case "eac3": return (stream["profile"] as? String)?.lowercased().contains("atmos") == true ? "E-AC-3 JOC" : "E-AC-3"
                case "truehd": return "Dolby TrueHD"
                case "ac4": return "AC-4"
                case let value where value.hasPrefix("pcm_"): return "PCM"
                default: return name.uppercased()
                }
            }
            var seen = Set<String>()
            let codec = names.filter { seen.insert($0).inserted }.joined(separator: " / ")
            let container = result["format"] as? [String: Any]
            let duration = Double(container?["duration"] as? String ?? "")
                ?? streams.compactMap { Double($0["duration"] as? String ?? "") }.max() ?? 0
            return (codec.isEmpty ? "编码未知" : codec, duration)
        } catch { return ("编码未知", 0) }
    }
}

private struct RADecodeResult {
    let status: Int32
    let outputBytes: Int
    let log: String
    let error: String?
}

private enum RAWAVError: LocalizedError {
    case unsupported(String), write(String)
    var errorDescription: String? {
        switch self { case .unsupported(let message), .write(let message): message }
    }
}

private extension URL {
    func appendingPathExtensionIfPresent(_ ext: String?) -> URL {
        guard let ext else { return self }
        return appendingPathExtension(ext)
    }
}

enum MPEGHEngine: String, CaseIterable, Sendable {
    case mpegh3ddc, libmpegh

    var title: String { self == .mpegh3ddc ? "MPEG-H 3D" : "libmpegh" }

    static func menuOptions(showingOtherDecoders: Bool) -> [Self] {
        showingOtherDecoders ? allCases : [.mpegh3ddc]
    }

    var executable: String {
        self == .mpegh3ddc ? "MPEGH3DDC/mpegh3ddc" : "MPEGH/ia_mpeghd_testbench"
    }
}
