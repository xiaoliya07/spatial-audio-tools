import AVFoundation
import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers

enum RAExportLayout: String, CaseIterable, Identifiable {
    case multichannel = "单个多声道 WAV"
    case splitChannels = "按声道拆分为单声道"
    var id: String { rawValue }
}

struct RASpeakerLayout: Identifiable, Hashable {
    let cicp: Int
    let title: String
    let channelLabels: [String]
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
        guard !sources.isEmpty else { return [vividLayouts[0]] }
        return vividLayouts.filter { layout in sources.allSatisfy { $0.supports(layout.channelLabels) } }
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
            if format == .audioVivid, !availableLayouts.contains(speakerLayout) {
                selectVividLayoutAutomatically(availableLayouts.max { $0.channelLabels.count < $1.channelLabels.count }!)
            }
        }
    }
    @Published var isDropTargeted = false
    @Published var isProcessing = false
    @Published var skippedImports: [RASkippedImport] = []
    @Published var showsSkippedImportList = false
    @Published var exportLocation: RAExportLocation = .besideSource
    @Published var customFolder: URL?
    @Published var exportLayouts: Set<RAExportLayout> = [.multichannel]
    @Published var speakerLayout: RASpeakerLayout = RASpeakerLayout.standard22Point2 {
        didSet { if format == .audioVivid { preferredVividLayout = speakerLayout } }
    }
    @Published var workerCount = 2
    @Published var scanMessage: String?
    private var reservedOutputPaths = Set<String>()
    private var processedFiles: Set<RAProcessedFile> = []
    private var batchCancellation: RAProcessCancellationController?
    private var preferredVividLayout: RASpeakerLayout?
    let format: SpatialDecodeFormat
    @Published private var vividSources: [URL: AudioVividDecoder.Info] = [:]
    var availableLayouts: [RASpeakerLayout] {
        guard format == .audioVivid else { return RASpeakerLayout.all }
        let pending = jobs.filter { if case .completed = $0.state { false } else { true } }
        let sources = (pending.isEmpty ? jobs : pending).compactMap { vividSources[$0.inputURL] }
        return RASpeakerLayout.vividLayouts(for: sources)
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
        let preferred = preferredVividLayout
        speakerLayout = layout
        preferredVividLayout = preferred
    }

    var pendingCount: Int { jobs.filter { if case .queued = $0.state { true } else { false } }.count }
    var completedCount: Int { jobs.filter { if case .completed = $0.state { true } else { false } }.count }
    var activeCount: Int { jobs.filter { if case .decoding = $0.state { true } else if case .arranging = $0.state { true } else { false } }.count }
    var overallProgress: Double? {
        guard !jobs.isEmpty else { return nil }
        var aggregate = 0.0
        for job in jobs {
            switch job.state {
            case .completed, .failed: aggregate += 1
            case .decoding:
                guard let value = job.progress else { return nil }
                aggregate += value
            case .arranging: aggregate += 0.95
            case .queued: break
            }
        }
        return aggregate / Double(jobs.count)
    }

    func chooseAudioOrFolder() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.prompt = "添加"
        panel.message = "选择 \(format.title) 文件或文件夹；其他编码会自动过滤"
        if panel.runModal() == .OK { importAudioOrFolders(panel.urls) }
    }

    func chooseCustomFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.message = "选择 WAV 导出文件夹"
        if panel.runModal() == .OK, let url = panel.url { customFolder = url }
    }

    func acceptDrop(_ providers: [NSItemProvider]) -> Bool {
        guard !isProcessing else { return false }
        let accepted = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
        guard !accepted.isEmpty else { return false }
        for provider in accepted {
            _ = provider.loadObject(ofClass: NSURL.self) { [weak self] object, _ in
                guard let url = object as? URL else { return }
                Task { @MainActor in self?.addDroppedURL(url) }
            }
        }
        return true
    }

    func addDroppedURL(_ url: URL) {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        importAudioOrFolders([url])
    }

    private func importAudioOrFolders(_ locations: [URL]) {
        guard !locations.isEmpty else { return }
        skippedImports = []
        scanMessage = "正在检查 \(format.title) 音轨…"
        let model = self
        let format = format
        Task.detached(priority: .userInitiated) {
            let result = await Self.mpegHAudioFiles(in: locations, format: format)
            await model.finishImport(result)
        }
    }

    private func finishImport(_ result: (matches: [URL], inspectedCount: Int, duplicates: [URL], vividSources: [URL: AudioVividDecoder.Info])) {
        let hadVividSources = jobs.contains { vividSources[$0.inputURL] != nil }
        vividSources.merge(result.vividSources) { _, new in new }
        let added = addVerifiedFiles(result.matches)
        if format == .audioVivid, !hadVividSources, added > 0 {
            let preferred = preferredVividLayout.flatMap { availableLayouts.contains($0) ? $0 : nil }
            selectVividLayoutAutomatically(preferred ?? availableLayouts.max { $0.channelLabels.count < $1.channelLabels.count }!)
        }
        var listedPaths = Set(skippedImports.map { $0.url.standardizedFileURL.path })
        for url in result.duplicates {
            if listedPaths.insert(url.standardizedFileURL.path).inserted {
                skippedImports.append(RASkippedImport(url: url, reason: "本次选择中重复出现", canClearRecord: false))
            }
        }
        let rejected = result.inspectedCount - result.matches.count
        if result.matches.isEmpty {
            scanMessage = result.inspectedCount == 0
                ? "所选位置中没有可导入的文件。"
                : "未找到 \(format.title) 文件；已过滤 \(rejected) 个其他文件。"
            return
        }
        var messages = [added > 0 ? "已添加 \(added) 个 \(format.title) 文件" : "没有新文件加入队列"]
        if rejected > 0 { messages.append("自动过滤 \(rejected) 个其他编码文件") }
        if !skippedImports.isEmpty { messages.append("跳过 \(skippedImports.count) 个重复或已处理文件") }
        scanMessage = messages.joined(separator: "；")
    }

    @discardableResult
    private func addVerifiedFiles(_ urls: [URL]) -> Int {
        let existingByPath = Dictionary(jobs.map { ($0.inputURL.standardizedFileURL.path, $0) }, uniquingKeysWith: { first, _ in first })
        var seen = Set<String>()
        var additions: [RAAudioJob] = []
        var skipped: [RASkippedImport] = []
        var reportedPaths = Set<String>()

        func recordSkip(_ url: URL, reason: String, canClearRecord: Bool = false) {
            let path = url.standardizedFileURL.path
            guard reportedPaths.insert(path).inserted else { return }
            skipped.append(RASkippedImport(url: url, reason: reason, canClearRecord: canClearRecord))
        }

        for url in urls where url.isFileURL && FileManager.default.fileExists(atPath: url.path) {
            let path = url.standardizedFileURL.path
            if let existingJob = existingByPath[path] {
                let reason: String
                switch existingJob.state {
                case .queued: reason = "已在队列等待"
                case .decoding, .arranging: reason = "正在处理中"
                case .completed: reason = "本次运行已处理完成"
                case .failed: reason = "本次运行处理失败，可在队列中重试"
                }
                recordSkip(url, reason: reason)
                continue
            }
            guard seen.insert(path).inserted else {
                recordSkip(url, reason: "本次导入中重复出现")
                continue
            }
            if wasProcessed(url) {
                recordSkip(url, reason: "此前已处理过，或已存在导出文件", canClearRecord: true)
                continue
            }
            additions.append(RAAudioJob(inputURL: url))
        }
        skippedImports = skipped
        guard !additions.isEmpty else { return 0 }
        enqueue(additions)
        return additions.count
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
        let job = RAAudioJob(inputURL: skipped.url)
        enqueue([job])
        skippedImports.removeAll { $0.id == skipped.id }
        scanMessage = "已清除记录并重新加入：\(skipped.url.lastPathComponent)"
        if skippedImports.isEmpty { showsSkippedImportList = false }
    }

    private func enqueue(_ additions: [RAAudioJob]) {
        jobs.append(contentsOf: additions)
        let ids = Set(additions.map(\.id))
        Task.detached(priority: .utility) {
            for job in additions {
                let cover = await Self.readArtwork(from: job.inputURL)
                await MainActor.run {
                    guard let index = self.jobs.firstIndex(where: { ids.contains($0.id) && $0.id == job.id }) else { return }
                    self.jobs[index].artwork = cover
                }
            }
        }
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

    func startBatch() {
        guard !isProcessing, pendingCount > 0 else { return }
        guard format != .audioVivid || availableLayouts.contains(speakerLayout) else {
            scanMessage = "所选布局包含音源中不存在的扬声器，请选择可用布局。"
            outputLog.append(scanMessage!, module: format.title, level: .error)
            return
        }
        guard !exportLayouts.isEmpty else {
            scanMessage = "至少勾选一种 WAV 输出方式。"
            return
        }
        guard exportLocation != .custom || customFolder != nil else {
            scanMessage = "请先选择自定义导出文件夹。"
            return
        }
        let ffmpeg = Self.findFFmpeg()
        if ffmpeg == nil {
            scanMessage = "内置 FFmpeg 缺失，请重新安装完整 App。"
            return
        }
        let decoder = Bundle.main.resourceURL!.appendingPathComponent(format == .audioVivid ? "AudioVivid/vivid" : "MPEGH/ia_mpeghd_testbench")
        guard FileManager.default.isExecutableFile(atPath: decoder.path) else {
            scanMessage = "内置 \(format.title) 解码器缺失，请重新安装完整 App。"
            return
        }
        isProcessing = true
        scanMessage = nil
        let cancellation = RAProcessCancellationController()
        batchCancellation = cancellation
        let concurrency = workerCount
        let layouts = exportLayouts
        let speakerLayout = speakerLayout
        Task { [weak self] in
            guard let self else { return }
            let queuedIDs = self.jobs.filter { if case .queued = $0.state { true } else { false } }.map(\.id)
            await withTaskGroup(of: Void.self) { group in
                var nextIndex = 0
                for _ in 0..<min(concurrency, queuedIDs.count) {
                    let id = queuedIDs[nextIndex]
                    nextIndex += 1
                    group.addTask { await self.process(id: id, decoder: decoder, ffmpeg: ffmpeg, layouts: layouts, speakerLayout: speakerLayout, cancellation: cancellation) }
                }
                while await group.next() != nil {
                    if !cancellation.isCancelled, nextIndex < queuedIDs.count {
                        let id = queuedIDs[nextIndex]
                        nextIndex += 1
                        group.addTask { await self.process(id: id, decoder: decoder, ffmpeg: ffmpeg, layouts: layouts, speakerLayout: speakerLayout, cancellation: cancellation) }
                    }
                }
            }
            self.isProcessing = false
            self.batchCancellation = nil
            self.scanMessage = cancellation.isCancelled
                ? "已取消队列；未完成的文件保留在队列中。"
                : "批量处理完成：成功 \(self.completedCount) 个，失败 \(self.jobs.filter { if case .failed = $0.state { true } else { false } }.count) 个。"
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

    private func process(id: UUID, decoder: URL, ffmpeg: URL?, layouts: Set<RAExportLayout>, speakerLayout: RASpeakerLayout, cancellation: RAProcessCancellationController) async {
        guard !cancellation.isCancelled else { return }
        guard let index = jobs.firstIndex(where: { $0.id == id }) else { return }
        let job = jobs[index]
        let destination = exportLocation == .custom ? customFolder! : job.inputURL.deletingLastPathComponent()
        let stem = job.inputURL.deletingPathExtension().lastPathComponent
        let keepMultichannel = layouts.contains(.multichannel)
        let splitChannels = layouts.contains(.splitChannels)
        let intermediate = reserveURL(in: destination, name: "\(stem)_\(speakerLayout.fileTag)_working", extension: "wav")
        let multichannelOutput = keepMultichannel ? reserveURL(in: destination, name: "\(stem)_\(speakerLayout.fileTag)", extension: "wav") : nil
        let channelFolder = splitChannels ? reserveURL(in: destination, name: "\(stem)_\(speakerLayout.fileTag)_channels", extension: nil) : nil
        jobs[index].state = .decoding
        jobs[index].detail = nil

        let module = "\(format.title) · \(job.inputURL.lastPathComponent)"
        outputLog.append("输入：\(job.inputURL.path)\n目标布局：\(speakerLayout.title)；声道顺序：\(speakerLayout.channelLabels.joined(separator: ", "))", module: module)

        let result = await Self.runDecoder(input: job.inputURL, output: intermediate, decoder: decoder, cicp: speakerLayout.cicp, channelOrder: speakerLayout.channelLabels.joined(separator: ","), cancellation: cancellation, log: { [weak self] text, level in
            await self?.outputLog.append(text, module: module, level: level)
        }) { [weak self] frames, total in
            await self?.update(id: id, frames: frames, total: total)
        }
        if cancellation.isCancelled {
            try? FileManager.default.removeItem(at: intermediate)
            if let multichannelOutput { try? FileManager.default.removeItem(at: multichannelOutput) }
            if let channelFolder { try? FileManager.default.removeItem(at: channelFolder) }
            restoreQueuedJob(id)
            outputLog.append("已取消；已清理未完成输出", module: module, level: .warning)
            return
        }
        guard let freshIndex = jobs.firstIndex(where: { $0.id == id }) else { return }
        guard result.status == 0, result.outputBytes > 44 else {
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
            let outputs = try await Self.exportWAVs(
                from: intermediate,
                sourceName: stem,
                multichannelOutput: multichannelOutput,
                channelFolder: channelFolder,
                ffmpeg: ffmpeg,
                layout: speakerLayout,
                cancellation: cancellation,
                log: { [weak self] text, level in
                    await self?.outputLog.append(text, module: "FFmpeg · \(job.inputURL.lastPathComponent)", level: level)
                }
            )
            if cancellation.isCancelled {
                try? FileManager.default.removeItem(at: intermediate)
                if let multichannelOutput { try? FileManager.default.removeItem(at: multichannelOutput) }
                if let channelFolder { try? FileManager.default.removeItem(at: channelFolder) }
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

    nonisolated private static func mpegHAudioFiles(in locations: [URL], format: SpatialDecodeFormat = .mpegH) async -> (matches: [URL], inspectedCount: Int, duplicates: [URL], vividSources: [URL: AudioVividDecoder.Info]) {
        var candidates: [URL] = []
        var duplicates: [URL] = []
        var seen = Set<String>()
        for location in locations {
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: location.path, isDirectory: &isDirectory) else { continue }
            let files = isDirectory.boolValue ? regularFiles(in: location) : [location]
            for file in files {
                if seen.insert(file.standardizedFileURL.path).inserted {
                    candidates.append(file)
                } else {
                    duplicates.append(file)
                }
            }
        }
        var matches: [URL] = []
        var vividSources: [URL: AudioVividDecoder.Info] = [:]
        for url in candidates {
            if format == .audioVivid {
                if AudioVividDecoder.isCandidate(url) {
                    matches.append(url)
                    vividSources[url] = AudioVividDecoder.inspect(url)
                }
            } else if await isMPEGHAudio(url) { matches.append(url) }
        }
        let matchPaths = Set(matches.map { $0.standardizedFileURL.path })
        let matchingDuplicates = duplicates.filter { matchPaths.contains($0.standardizedFileURL.path) }
        let sorted = matches.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        return (sorted, candidates.count, matchingDuplicates, vividSources)
    }

    nonisolated private static func regularFiles(in folder: URL) -> [URL] {
        guard let enumerator = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey, .isHiddenKey], options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
        var files: [URL] = []
        for case let url as URL in enumerator {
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

    nonisolated private static func exportWAVs(from input: URL, sourceName: String, multichannelOutput: URL?, channelFolder: URL?, ffmpeg: URL, layout: RASpeakerLayout, cancellation: RAProcessCancellationController, log: @escaping @Sendable (String, OutputLogLevel) async -> Void) async throws -> [URL] {
        let labels = layout.channelLabels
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
            let assignments = sourceChannels.enumerated().map { "c\($0.offset)=c\($0.element)" }.joined(separator: "|")
            filters.append("[0:a]pan=\(labels.count)C|\(assignments)[ordered]")
        }
        if channelFolder != nil {
            for channel in labels.indices {
                filters.append("[0:a]pan=mono|c0=c\(sourceChannels[channel])[mono\(channel)]")
            }
        }
        if !filters.isEmpty { arguments += ["-filter_complex", filters.joined(separator: ";")] }

        if let multichannelOutput {
            arguments += ["-map", "[ordered]", "-c:a", layout.cicp < 0 ? "pcm_f32le" : "pcm_s24le", "-rf64", "auto",
                          "-metadata", "comment=\(layout.cicp < 0 ? "Audio Vivid " + layout.title : "CICP \(layout.cicp)"); channel order: \(labels.joined(separator: ", "))", multichannelOutput.path]
        }
        if let channelFolder {
            try FileManager.default.createDirectory(at: channelFolder, withIntermediateDirectories: false)
            for channel in labels.indices {
                let number = String(format: "%02d", channel + 1)
                let output = channelFolder.appendingPathComponent("\(sourceName)_\(layout.fileTag)_\(number).\(labels[channel]).wav")
                arguments += ["-map", "[mono\(channel)]", "-c:a", layout.cicp < 0 ? "pcm_f32le" : "pcm_s24le", "-rf64", "auto", output.path]
            }
        }

        let result = await Task.detached(priority: .utility) {
            let process = Process()
            process.executableURL = ffmpeg
            process.arguments = arguments
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = pipe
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
                process.waitUntilExit()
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
            guard outputURLs.count == labels.count else { throw RAWAVError.write("FFmpeg 未生成完整的 \(labels.count) 个声道文件。\(result.1.suffix(300))") }
        }
        return [multichannelOutput, channelFolder].compactMap { $0 }
    }

    nonisolated private static func runDecoder(input: URL, output: URL, decoder: URL, cicp: Int, channelOrder: String, cancellation: RAProcessCancellationController, log: @escaping @Sendable (String, OutputLogLevel) async -> Void, progress: @escaping @Sendable (Int, Int) async -> Void) async -> RADecodeResult {
        await Task.detached(priority: .userInitiated) {
            let scoped = input.startAccessingSecurityScopedResource()
            defer { if scoped { input.stopAccessingSecurityScopedResource() } }
            let process = Process()
            process.executableURL = decoder
            process.arguments = cicp < 0 ? ["decode", input.path, channelOrder, output.path] : ["-ifile:\(input.path)", "-ofile:\(output.path)", "-pcmsz:24", "-cicp:\(cicp)"]
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = pipe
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
                process.waitUntilExit()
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
