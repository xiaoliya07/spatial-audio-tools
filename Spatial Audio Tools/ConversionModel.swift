import AVFoundation
import Combine
import Foundation
import Darwin

struct RenderLayout: Identifiable, Hashable {
    let name: String
    let channels: Int
    let channelOrder: String
    let hasStandardWaveMask: Bool
    var id: String { name }

    /// Speaker layouts and channel counts supported by the renderer.
    static let supported: [RenderLayout] = [
        .init(name: "2.0", channels: 2, channelOrder: "L, R", hasStandardWaveMask: true),
        .init(name: "3.1", channels: 4, channelOrder: "L, R, C, LFE", hasStandardWaveMask: true),
        .init(name: "5.1", channels: 6, channelOrder: "L, R, C, LFE, Ls, Rs", hasStandardWaveMask: true),
        .init(name: "7.1", channels: 8, channelOrder: "L, R, C, LFE, Ls, Rs, Lrs, Rrs", hasStandardWaveMask: false),
        .init(name: "9.1", channels: 10, channelOrder: "L, R, C, LFE, Ls, Rs, Lrs, Rrs, Lw, Rw", hasStandardWaveMask: false),
        .init(name: "5.1.2", channels: 8, channelOrder: "L, R, C, LFE, Ls, Rs, Ltm, Rtm", hasStandardWaveMask: false),
        .init(name: "5.1.4", channels: 10, channelOrder: "L, R, C, LFE, Ls, Rs, Ltf, Rtf, Ltr, Rtr", hasStandardWaveMask: true),
        .init(name: "7.1.2", channels: 10, channelOrder: "L, R, C, LFE, Ls, Rs, Lrs, Rrs, Ltm, Rtm", hasStandardWaveMask: false),
        .init(name: "7.1.4", channels: 12, channelOrder: "L, R, C, LFE, Ls, Rs, Lrs, Rrs, Ltf, Rtf, Ltr, Rtr", hasStandardWaveMask: false),
        .init(name: "7.1.6", channels: 14, channelOrder: "L, R, C, LFE, Ls, Rs, Lrs, Rrs, Ltf, Rtf, Ltm, Rtm, Ltr, Rtr", hasStandardWaveMask: false),
        .init(name: "9.1.2", channels: 12, channelOrder: "L, R, C, LFE, Ls, Rs, Lrs, Rrs, Lw, Rw, Ltm, Rtm", hasStandardWaveMask: false),
        .init(name: "9.1.4", channels: 14, channelOrder: "L, R, C, LFE, Ls, Rs, Lrs, Rrs, Lw, Rw, Ltf, Rtf, Ltr, Rtr", hasStandardWaveMask: false),
        .init(name: "9.1.6", channels: 16, channelOrder: "L, R, C, LFE, Ls, Rs, Lrs, Rrs, Lw, Rw, Ltf, Rtf, Ltm, Rtm, Ltr, Rtr", hasStandardWaveMask: false)
    ]

    // OpenJOC canonical output order; it differs from the Cavern/Dolby order.
    static let openJOCSupported: [RenderLayout] = [
        .init(name: "2.0", channels: 2, channelOrder: "FL, FR", hasStandardWaveMask: true),
        .init(name: "5.1", channels: 6, channelOrder: "FL, FR, FC, LFE, Ls, Rs", hasStandardWaveMask: true),
        .init(name: "5.1.2", channels: 8, channelOrder: "FL, FR, FC, LFE, Ls, Rs, TFL, TFR", hasStandardWaveMask: true),
        .init(name: "5.1.4", channels: 10, channelOrder: "FL, FR, FC, LFE, Ls, Rs, TFL, TFR, TBL, TBR", hasStandardWaveMask: true),
        .init(name: "7.1", channels: 8, channelOrder: "FL, FR, FC, LFE, Lb, Rb, Ls, Rs", hasStandardWaveMask: true),
        .init(name: "7.1.2", channels: 10, channelOrder: "FL, FR, FC, LFE, Lb, Rb, Ls, Rs, TFL, TFR", hasStandardWaveMask: true),
        .init(name: "7.1.4", channels: 12, channelOrder: "FL, FR, FC, LFE, Lb, Rb, Ls, Rs, TFL, TFR, TBL, TBR", hasStandardWaveMask: true),
        .init(name: "7.1.6", channels: 14, channelOrder: "FL, FR, FC, LFE, Lb, Rb, Ls, Rs, Ltf, Rtf, Ltm, Rtm, Ltr, Rtr", hasStandardWaveMask: false),
        .init(name: "9.1", channels: 10, channelOrder: "FL, FR, FC, LFE, Lb, Rb, Ls, Rs, Lw, Rw", hasStandardWaveMask: false),
        .init(name: "9.1.2", channels: 12, channelOrder: "FL, FR, FC, LFE, Lb, Rb, Ls, Rs, Lw, Rw, Ltm, Rtm", hasStandardWaveMask: false),
        .init(name: "9.1.4", channels: 14, channelOrder: "FL, FR, FC, LFE, Lb, Rb, Ls, Rs, Lw, Rw, Ltf, Rtf, Ltr, Rtr", hasStandardWaveMask: false),
        .init(name: "9.1.6", channels: 16, channelOrder: "FL, FR, FC, LFE, Lb, Rb, Ls, Rs, Lw, Rw, Ltf, Rtf, Ltm, Rtm, Ltr, Rtr", hasStandardWaveMask: false),
        .init(name: "22.2", channels: 24, channelOrder: "FL, FR, FC, LFE1, BL, BR, FLc, FRc, BC, LFE2, SiL, SiR, TpFL, TpFR, TpFC, TpC, TpBL, TpBR, TpSiL, TpSiR, TpBC, BtFC, BtFL, BtFR", hasStandardWaveMask: false)
    ]
}

enum RenderEngine: String, CaseIterable, Identifiable {
    case cavernRenderer
    case dolbyReferencePlayer
    case openJOC
    case dolbyJOC
    static var allCases: [RenderEngine] { speakerEngines + [.dolbyJOC] }
    static let speakerEngines: [RenderEngine] = [.dolbyReferencePlayer, .cavernRenderer, .openJOC]
    static let admEngines: [RenderEngine] = [.dolbyJOC, .cavernRenderer, .openJOC]
    var id: String { rawValue }
    var title: String {
        switch self {
        case .cavernRenderer: "Cavernize"
        case .dolbyReferencePlayer: "Dolby Reference Player"
        case .openJOC: "OpenJOC"
        case .dolbyJOC: "Dolby"
        }
    }
}

enum RenderFileNaming {
    static func channelFiles(input: URL, layout: RenderLayout) -> [URL] {
        let stem = input.deletingPathExtension().lastPathComponent
        let names = layout.channelOrder.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        return names.enumerated().map { index, channel in
            input.deletingLastPathComponent()
                .appendingPathComponent("\(stem)_\(String(format: "%02d", index + 1)).\(channel).wav")
        }
    }
}

struct AudioTrackSummary: Identifiable, Hashable {
    let index: Int
    let channels: Int
    let codec: String
    var id: Int { index }
    var title: String { "音轨 \(index + 1) · \(codec) · \(channels) 声道" }
}

struct AudioQueueItem: Identifiable, Equatable {
    let id: UUID
    let url: URL
    var status: String
    var artworkData: Data?
    init(url: URL, status: String = "待渲染", artworkData: Data? = nil) {
        id = UUID()
        self.url = url
        self.status = status
        self.artworkData = artworkData
    }
}

enum RenderOutputMode: String, CaseIterable, Identifiable {
    case speakerLayout
    case admBWFAtmos
    var id: String { rawValue }
    var title: String {
        switch self {
        case .speakerLayout: "Upmix / Downmix"
        case .admBWFAtmos: "ADM BWF（Dolby Atmos）"
        }
    }
}

enum OutputLocation: String, CaseIterable, Identifiable {
    case sourceFolder
    case customFolder
    var id: String { rawValue }
    var title: String { self == .sourceFolder ? "原文件夹" : "自定义文件夹" }
}

@MainActor
final class ConversionModel: ObservableObject {
    enum Phase: Equatable {
        case idle, inspecting, preparing, rendering, finished, failed(String)
    }

    @Published var inputURL: URL?
    @Published var outputURL: URL?
    @Published var outputFolderURL: URL?
    @Published var outputLocation: OutputLocation = .sourceFolder
    @Published var layout = RenderLayout.supported.first(where: { $0.name == "9.1.6" })!
    @Published var outputMode: RenderOutputMode = .speakerLayout
    @Published var engine: RenderEngine = .dolbyReferencePlayer
    @Published var dolbyResearchCompatibility = true
    @Published var outputMultichannel = false
    @Published var outputMonoFiles = true
    @Published var progress = 0.0
    @Published var selectedTrack = 0
    @Published var tracks: [AudioTrackSummary] = []
    @Published var queueItems: [AudioQueueItem] = []
    @Published var selectedQueueItemID: UUID?
    @Published var sampleRate = ""
    @Published var duration = ""
    @Published var phase: Phase = .idle
    @Published var status = "请选择源音频开始。"
    @Published private(set) var outputLog = ""
    @Published var minimumLogLevel = OutputLogLevel(rawValue: UserDefaults.standard.string(forKey: "minimumLogLevel") ?? "INFO") ?? .info {
        didSet {
            UserDefaults.standard.set(minimumLogLevel.rawValue, forKey: "minimumLogLevel")
            outputLog = logStore.text(minimum: minimumLogLevel)
        }
    }
    private let logStore = OutputLogStore()
    @Published var showOverwriteConfirmation = false
    @Published var durationSeconds: Double = 0

    private let dolbyEngineURL: URL?
    private let cavernEngineURL: URL?
    private let openJOCURL: URL?
    private let specJOCURL: URL?
    private let engineTemporaryDirectoryURL = FileManager.default.temporaryDirectory
        .appendingPathComponent("CavernizeSwift-\(UUID().uuidString)", isDirectory: true)
    private var process: Process?
    private var activeOutputURL: URL?
    private var activeEngineWorkingDirectory: URL?
    private var activeJobID = UUID()
    private var inspectionID = UUID()
    private var activeItemAttempt = 0
    private var activeAttemptNotes: [String] = []
    private var customOutputFolderURL: URL?
    private var filteringInputURLs: Set<URL> = []
    private var batchQueue: [UUID] = []
    private var batchIndex = 0
    private var batchSucceeded = 0
    private var batchFailed: [(name: String, details: String)] = []
    private var batchReplacingExistingFiles = false
    private var isBatchRendering = false
    private var openJOCProgressStart = Date()
    private var openJOCLastLog = Date.distantPast
    private var openJOCExpectedOutputBytes: Int64 = 0

    init() {
        dolbyEngineURL = Bundle.main.resourceURL?.appendingPathComponent("eac3dec_helper")
        cavernEngineURL = Bundle.main.resourceURL?.appendingPathComponent("CavernRenderer/CavernRenderer")
        openJOCURL = Bundle.main.resourceURL?.appendingPathComponent("OpenJOC/openjoc")
        specJOCURL = Bundle.main.resourceURL?.appendingPathComponent("SpecJOC/specjoc")
    }

    /// Keep the engine selection appropriate for the selected output family.
    /// ADM BWF defaults to OpenJOC; speaker-layout rendering defaults to Dolby.
    func setOutputMode(_ mode: RenderOutputMode) {
        if mode == .admBWFAtmos {
            if !RenderEngine.admEngines.contains(engine) { engine = .openJOC }
        } else if engine == .openJOC || engine == .dolbyJOC {
            engine = .dolbyReferencePlayer
        }
        outputMode = mode
        synchronizeEngineLayout()
    }

    var availableLayouts: [RenderLayout] {
        engine == .openJOC ? RenderLayout.openJOCSupported : RenderLayout.supported
    }

    var speakerOutputExtension: String {
        engine == .openJOC && !layout.hasStandardWaveMask && layout.name != "22.2" ? "caf" : "wav"
    }

    var outputFileExtension: String { outputMode == .speakerLayout ? speakerOutputExtension : "wav" }

    func synchronizeEngineLayout() {
        layout = availableLayouts.first(where: { $0.name == layout.name })
            ?? availableLayouts.first(where: { $0.name == "7.1.4" })!
        updateOutputNames()
    }

    /// 当前选中引擎对应的可执行文件。Dolby 内核缺失时明确报告缺失，
    /// 不把 Dolby 选择静默改成另一套渲染参数。
    var activeEngineURL: URL? {
        switch engine {
        case .dolbyReferencePlayer:
            guard let dolbyEngineURL,
                  FileManager.default.isExecutableFile(atPath: dolbyEngineURL.path) else { return nil }
            return dolbyEngineURL
        case .cavernRenderer:
            return cavernEngineURL
        case .openJOC:
            return openJOCURL
        case .dolbyJOC:
            return specJOCURL
        }
    }

    /// ADM reconstruction uses object-capable engines, never the speaker PCM helper.
    var canProduceAdmBWF: Bool {
        guard RenderEngine.admEngines.contains(engine) else { return false }
        guard let engineURL = activeEngineURL else { return false }
        return FileManager.default.isExecutableFile(atPath: engineURL.path)
    }

    var isBusy: Bool { phase == .inspecting || phase == .preparing || phase == .rendering }
    var isFilteringInputs: Bool { !filteringInputURLs.isEmpty }
    var canCancelRender: Bool { isBatchRendering || phase == .preparing || phase == .rendering }
    var failedTaskCount: Int { queueItems.filter { $0.status.contains("失败") }.count }
    var completedTaskCount: Int { queueItems.filter { $0.status == "已完成" }.count }
    var runningTaskCount: Int {
        queueItems.filter { ["渲染中", "重试中", "读取信息…"].contains($0.status) || $0.status.hasPrefix("自动重试") }.count
    }
    var waitingTaskCount: Int { max(0, queueItems.count - completedTaskCount - runningTaskCount - failedTaskCount) }
    var canClearCompletedTasks: Bool { completedTaskCount > 0 && !isBusy }
    var hasInput: Bool { inputURL != nil && !tracks.isEmpty && phase != .inspecting }
    var canRender: Bool {
        hasInput && activeEngineURL != nil && outputFolderURL != nil &&
        !isBusy && !isFilteringInputs && validOutputSelection &&
        !([RenderEngine.openJOC, .dolbyJOC].contains(engine) && selectedTrack != 0) &&
        (outputMode == .admBWFAtmos ? RenderEngine.admEngines : RenderEngine.speakerEngines).contains(engine)
    }
    var validOutputSelection: Bool {
        (outputMode == .admBWFAtmos && canProduceAdmBWF) || outputMultichannel || outputMonoFiles
    }
    var progressIsDeterminate: Bool { phase == .rendering }

    func queueItemProgress(_ item: AudioQueueItem) -> Double {
        if item.status == "已完成" { return 1 }
        guard isBatchRendering, phase == .rendering,
              batchIndex < batchQueue.count,
              batchQueue[batchIndex] == item.id else { return 0 }
        return min(1, max(0, progress * Double(batchQueue.count) - Double(batchIndex)))
    }

    var blockReason: String? {
        if isFilteringInputs { return "正在筛选含 E-AC-3 JOC 音轨的文件。" }
        if inputURL == nil { return "先选择一个音频文件。" }
        if phase == .inspecting { return "正在读取音轨信息。" }
        if tracks.isEmpty { return "没有找到可读取的音轨。请选择 E-AC-3 JOC、ADM BWF、LAF 或 WAV 文件。" }
        if outputMode == .admBWFAtmos && !canProduceAdmBWF {
            return "所选 ADM BWF 引擎缺失。请重新安装完整 App 包。"
        }
        if activeEngineURL == nil {
            let missing = engine == .dolbyReferencePlayer ? "Dolby 解码内核" : "\(engine.title) 引擎"
            return "内置\(missing)缺失。请重新安装完整 App 包。"
        }
        if [RenderEngine.openJOC, .dolbyJOC].contains(engine), selectedTrack != 0 {
            return "\(engine.title) 当前直接读取源文件，暂不支持指定音轨；请选择音轨 1。"
        }
        if outputFolderURL == nil { return "请选择输出文件夹。" }
        if outputMode == .speakerLayout && !validOutputSelection { return "至少选择一种扬声器音频输出。" }
        return nil
    }

    func loadInput(_ url: URL) { addInputURLs([url]) }

    func addInputURLs(_ urls: [URL], selectingFirst: Bool = false) {
        guard !isBusy else { status = "渲染期间不能更改任务列表。"; return }
        let preferredURL = selectingFirst ? urls.first?.standardizedFileURL : nil
        let existingSelection = preferredURL.flatMap { preferred in
            queueItems.first { $0.url.standardizedFileURL == preferred }
        }
        if let existingSelection { selectQueueItem(existingSelection.id) }
        var known = Set(queueItems.map { $0.url.standardizedFileURL })
        known.formUnion(filteringInputURLs)
        let requested = urls.filter { known.insert($0.standardizedFileURL).inserted }
        guard !requested.isEmpty else {
            if existingSelection != nil { return }
            status = "所选音频已全部在任务列表中；重复项已跳过。"
            return
        }
        filteringInputURLs.formUnion(requested.map(\.standardizedFileURL))
        status = "正在扫描文件和文件夹…"
        Task {
            let candidates = await Task.detached(priority: .userInitiated) {
                Self.collectAudioCandidates(from: requested)
            }.value
            filteringInputURLs.subtract(requested.map(\.standardizedFileURL))
            var known = Set(queueItems.map { $0.url.standardizedFileURL })
            known.formUnion(filteringInputURLs)
            let additions = candidates.filter { known.insert($0.standardizedFileURL).inserted }
            guard !additions.isEmpty else {
                status = candidates.isEmpty
                    ? "所选文件夹中没有受支持的音频文件。"
                    : "所选音频已全部在任务列表中；重复项已跳过。"
                return
            }
            filteringInputURLs.formUnion(additions.map(\.standardizedFileURL))
            status = "正在检查 \(additions.count) 个文件，只保留含 E-AC-3 JOC 音轨的音频…"
            let acceptedByURL = await withTaskGroup(of: (URL, Bool).self) { group in
                var results: [URL: Bool] = [:]
                var nextIndex = 0
                let initialCount = min(4, additions.count)
                for _ in 0..<initialCount {
                    let url = additions[nextIndex]
                    nextIndex += 1
                    group.addTask { (url, await Self.containsEAC3Audio(url)) }
                }
                while let (url, accepted) = await group.next() {
                    results[url.standardizedFileURL] = accepted
                    if nextIndex < additions.count {
                        let nextURL = additions[nextIndex]
                        nextIndex += 1
                        group.addTask { (nextURL, await Self.containsEAC3Audio(nextURL)) }
                    }
                }
                return results
            }
            filteringInputURLs.subtract(additions.map(\.standardizedFileURL))
            let accepted = additions.filter { acceptedByURL[$0.standardizedFileURL] == true }
            let rejectedCount = additions.count - accepted.count
            queueItems.append(contentsOf: accepted.map { AudioQueueItem(url: $0) })

            if let preferredURL, let preferred = queueItems.first(where: { $0.url.standardizedFileURL == preferredURL }) {
                selectQueueItem(preferred.id)
            } else if selectedQueueItemID == nil, let first = queueItems.first {
                selectQueueItem(first.id)
            }
            if accepted.isEmpty {
                status = "已过滤 \(rejectedCount) 个非 E-AC-3 JOC 文件，没有新增任务。"
            } else if rejectedCount > 0 {
                status = "已添加 \(accepted.count) 个 E-AC-3 JOC 任务，自动过滤 \(rejectedCount) 个非 E-AC-3 JOC 文件。"
            } else {
                status = "已添加 \(accepted.count) 个 E-AC-3 JOC 任务。"
            }
            for item in accepted {
                let artwork = await Self.audioArtwork(for: item)
                if let index = queueItems.firstIndex(where: { $0.url.standardizedFileURL == item.standardizedFileURL }) {
                    queueItems[index].artworkData = artwork
                }
            }
            if isFilteringInputs { status += " 仍有文件正在筛选。" }
        }
    }

    private nonisolated static func collectAudioCandidates(from urls: [URL]) -> [URL] {
        let extensions: Set<String> = ["m4a", "mp4", "mov", "wav", "wave", "ec3", "eac3", "ac3", "aiff", "aif", "caf"]
        var candidates: [URL] = []
        for url in urls {
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else { continue }
            if isDirectory.boolValue {
                guard let enumerator = FileManager.default.enumerator(
                    at: url,
                    includingPropertiesForKeys: [.isRegularFileKey],
                    options: [.skipsHiddenFiles]
                ) else { continue }
                for case let file as URL in enumerator {
                    guard extensions.contains(file.pathExtension.lowercased()),
                          let values = try? file.resourceValues(forKeys: [.isRegularFileKey]),
                          values.isRegularFile == true else { continue }
                    candidates.append(file)
                }
            } else if extensions.contains(url.pathExtension.lowercased()) {
                candidates.append(url)
            }
        }
        return candidates.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }

    func selectQueueItem(_ id: UUID) {
        guard !isBusy, let item = queueItems.first(where: { $0.id == id }) else { return }
        guard selectedQueueItemID != id else { return }
        selectedQueueItemID = id
        inspectInput(item.url, preserveTaskStatus: inputURL != nil)
    }

    func removeQueueItem(_ id: UUID) {
        guard !isBusy else { return }
        queueItems.removeAll { $0.id == id }
        guard selectedQueueItemID == id else {
            status = "已从任务列表移除该任务。"
            return
        }
        selectedQueueItemID = queueItems.first?.id
        if let next = queueItems.first {
            inspectInput(next.url)
        } else {
            inspectionID = UUID()
            inputURL = nil
            outputURL = nil
            outputFolderURL = nil
            tracks = []
            sampleRate = ""
            duration = ""
            progress = 0
            phase = .idle
            status = "任务列表为空。添加音频或文件夹以开始。"
        }
    }

    func clearCompletedTasks() {
        guard canClearCompletedTasks else { return }
        let selectedCompletedID = queueItems.first(where: { $0.id == selectedQueueItemID && $0.status == "已完成" })?.id
        let removedCount = completedTaskCount
        if let selectedCompletedID {
            queueItems.removeAll { $0.status == "已完成" && $0.id != selectedCompletedID }
            removeQueueItem(selectedCompletedID)
        } else {
            queueItems.removeAll { $0.status == "已完成" }
        }
        status = "已清除 \(removedCount) 个已完成任务。"
    }

    func outputFolder(for item: AudioQueueItem) -> URL {
        outputLocation == .sourceFolder
            ? item.url.deletingLastPathComponent()
            : (customOutputFolderURL ?? item.url.deletingLastPathComponent())
    }

    private func inspectInput(_ url: URL, markQueueAsReading: Bool = false, preserveTaskStatus: Bool = false) {
        inspectionID = UUID()
        let currentID = inspectionID
        inputURL = url
        if outputLocation == .sourceFolder { outputFolderURL = url.deletingLastPathComponent() }
        refreshOutputURL()
        tracks = []
        selectedTrack = 0
        sampleRate = ""
        duration = ""
        if !isBatchRendering { progress = 0 }
        phase = .inspecting
        if !preserveTaskStatus { status = "正在读取音轨…" }
        if markQueueAsReading { updateQueueStatus(for: url, to: "读取信息…") }

        Task {
            let asset = AVURLAsset(url: url)
            do {
                let assetTracks = try await asset.load(.tracks)
                let audioTracks = assetTracks.filter { $0.mediaType == .audio }
                var summaries: [AudioTrackSummary] = []
                var rates: [Int] = []
                for (index, track) in audioTracks.enumerated() {
                    let descriptions = try await track.load(.formatDescriptions)
                    let description = descriptions.first
                    let stream = description.flatMap(CMAudioFormatDescriptionGetStreamBasicDescription)?.pointee
                    let channelCount = Int(stream?.mChannelsPerFrame ?? 0)
                    let code = description.map { Self.fourCC(CMFormatDescriptionGetMediaSubType($0)) } ?? ""
                    let codec = Self.codecName(code)
                    if let rate = stream?.mSampleRate, rate > 0 { rates.append(Int(rate)) }
                    summaries.append(AudioTrackSummary(index: index, channels: channelCount, codec: codec))
                }
                let assetDuration = try await asset.load(.duration)
                let seconds = CMTimeGetSeconds(assetDuration)
                guard currentID == inspectionID else { return }
                tracks = summaries
                sampleRate = rates.first.map { "\($0 / 1000) kHz" } ?? "采样率未知"
                duration = Self.timeString(seconds)
                durationSeconds = seconds.isFinite && seconds > 0 ? seconds : 0
                phase = .idle
                if summaries.isEmpty {
                    updateQueueStatus(for: url, to: "不支持")
                } else if markQueueAsReading {
                    updateQueueStatus(for: url, to: "待渲染")
                }
                if !preserveTaskStatus {
                    status = summaries.isEmpty
                        ? "未发现音轨。请换用受支持的音频文件。"
                        : "已读取 \(summaries.count) 条音轨。选择渲染目标和输出文件。"
                }
                if self.isBatchRendering { self.launchCurrentBatchItem() }
            } catch {
                guard currentID == inspectionID else { return }
                phase = .failed("无法读取此文件的音轨信息。\(error.localizedDescription)")
                updateQueueStatus(for: url, to: "读取失败")
                if !preserveTaskStatus { status = "读取失败：\(error.localizedDescription)" }
                if self.isBatchRendering { self.finishBatchItem(success: false, details: "无法读取音轨信息：\(error.localizedDescription)") }
            }
        }
    }

    func chooseOutputFolder(_ url: URL) {
        outputFolderURL = url
        customOutputFolderURL = url
        outputLocation = .customFolder
        refreshOutputURL()
        status = "输出文件夹已设置。"
    }

    func useSourceFolder() {
        outputLocation = .sourceFolder
        if let inputURL { outputFolderURL = inputURL.deletingLastPathComponent() }
        refreshOutputURL()
    }

    func useCustomFolder() {
        outputLocation = .customFolder
        outputFolderURL = customOutputFolderURL
        refreshOutputURL()
    }

    func selectSourceFile(_ url: URL) { loadInput(url) }

    func updateOutputNames() { refreshOutputURL() }

    private func updateQueueStatus(for url: URL, to value: String) {
        guard let index = queueItems.firstIndex(where: { $0.url.standardizedFileURL == url.standardizedFileURL }) else { return }
        queueItems[index].status = value
    }

    private func refreshOutputURL() {
        guard let inputURL else { outputURL = nil; return }
        let folder = outputFolderURL ?? inputURL.deletingLastPathComponent()
        let suffix = outputSuffix
        outputURL = folder.appendingPathComponent(inputURL.deletingPathExtension().lastPathComponent + suffix + "." + outputFileExtension)
    }

    private var outputSuffix: String {
        if outputMode == .speakerLayout { return "_\(layout.name)" }
        return engine == .dolbyJOC ? "_Dolby_ADM" : (engine == .openJOC ? "_OpenJOC_ADM" : "_Atmos")
    }

    func requestRender() {
        guard canRender else { return }
        guard !queueItems.isEmpty else { status = "任务列表为空。请先添加音频。"; return }
        let planned = queueItems.flatMap { item -> [URL] in
            let target = plannedOutputURL(for: item.url)
            return expectedOutputs(outputURL: target, inputURL: item.url)
        }
        let uniquePaths = Set(planned.map { $0.standardizedFileURL })
        guard uniquePaths.count == planned.count else {
            status = "多个任务会生成同名输出文件。请将输出位置设为原文件夹，或整理源文件名后再渲染。"
            return
        }
        for item in queueItems {
            let outputs = expectedOutputs(outputURL: plannedOutputURL(for: item.url), inputURL: item.url)
            guard !outputs.contains(where: { $0.standardizedFileURL == item.url.standardizedFileURL }) else {
                status = "输出文件与源音频重名：\(item.url.lastPathComponent)。请选择其他输出位置。"
                return
            }
        }
        if planned.contains(where: { FileManager.default.fileExists(atPath: $0.path) }) {
            showOverwriteConfirmation = true
        } else {
            render(replacingExistingFile: false)
        }
    }

    func render(replacingExistingFile: Bool) {
        guard canRender, !queueItems.isEmpty, activeEngineURL != nil else { return }
        batchQueue = queueItems.map(\.id)
        batchIndex = 0
        batchSucceeded = 0
        batchFailed = []
        batchReplacingExistingFiles = replacingExistingFile
        isBatchRendering = true
        logStore.clear()
        outputLog = ""
        status = "准备渲染 \(batchQueue.count) 个任务…"
        beginCurrentBatchItem()
    }

    func retryFailedTasks() {
        guard canRender, activeEngineURL != nil else { return }
        let failedIDs = queueItems.filter { $0.status.contains("失败") }.map(\.id)
        guard !failedIDs.isEmpty else { return }
        batchQueue = failedIDs
        batchIndex = 0
        batchSucceeded = 0
        batchFailed = []
        batchReplacingExistingFiles = true
        isBatchRendering = true
        status = "仅重试 (batchQueue.count) 个失败任务…"
        beginCurrentBatchItem()
    }

    private func beginCurrentBatchItem() {
        guard isBatchRendering else { return }
        guard batchIndex < batchQueue.count,
              let item = queueItems.first(where: { $0.id == batchQueue[batchIndex] }) else {
            finishBatch()
            return
        }
        progress = Double(batchIndex) / Double(max(batchQueue.count, 1))
        activeItemAttempt = 0
        activeAttemptNotes = []
        selectedQueueItemID = item.id
        inspectInput(item.url, markQueueAsReading: true)
        status = "读取任务 \(batchIndex + 1)/\(batchQueue.count)：\(item.url.lastPathComponent)…"
    }

    private func finishBatchItem(success: Bool, details: String = "") {
        guard isBatchRendering else { return }
        appendLog(success ? "任务完成" : "任务失败：\(details)", module: "Queue", level: success ? .info : .error)
        if success { batchSucceeded += 1 }
        else if let item = queueItems.first(where: { $0.id == batchQueue[batchIndex] }) {
            batchFailed.append((item.url.lastPathComponent, details))
        }
        batchIndex += 1
        guard batchIndex < batchQueue.count else { finishBatch(); return }
        beginCurrentBatchItem()
    }

    private func finishBatch() {
        isBatchRendering = false
        progress = 1
        if batchFailed.isEmpty {
            phase = .finished
            status = "全部渲染完成：\(batchSucceeded) 个任务。"
        } else {
            phase = .failed(batchFailed.map { "\($0.name)：\($0.details)" }.joined(separator: "\n\n"))
            status = "渲染结束：成功 \(batchSucceeded) 个，失败 \(batchFailed.count) 个。失败项已保留在列表中，可单独重试。"
        }
    }

    private func launchCurrentBatchItem() {
        // A batch has exactly one renderer process at a time. The next item is
        // launched only after the current process exits and outputs are committed.
        guard process == nil else { return }
        guard isBatchRendering,
              batchIndex < batchQueue.count,
              let inputURL,
              let outputURL,
              let engineURL = activeEngineURL,
              !tracks.isEmpty else {
            if isBatchRendering { finishBatchItem(success: false, details: "无法读取音轨或启动渲染引擎。") }
            return
        }
        if selectedTrack >= tracks.count { selectedTrack = 0 }
        let outputs = expectedOutputs(outputURL: outputURL, inputURL: inputURL)
        // OpenJOC's diagnostic sidecar is not an application output. Remove
        // stale reports before checking destinations so only the ADM BWF WAV
        // participates in overwrite handling.
        if outputMode == .admBWFAtmos && engine == .openJOC {
            try? FileManager.default.removeItem(at: admReportURL(for: outputURL))
        }
        if !batchReplacingExistingFiles, outputs.contains(where: { FileManager.default.fileExists(atPath: $0.path) }) {
            updateQueueStatus(for: inputURL, to: "输出已存在")
            finishBatchItem(success: false, details: "输出文件已存在。")
            return
        }
        phase = .preparing
        progress = Double(batchIndex) / Double(max(batchQueue.count, 1))
        let retryLabel = activeItemAttempt > 0 ? "（自动重试 \(activeItemAttempt)/10）" : ""
        status = "正在渲染任务 \(batchIndex + 1)/\(batchQueue.count)：\(inputURL.lastPathComponent)\(retryLabel)…"
        updateQueueStatus(for: inputURL, to: activeItemAttempt > 0 ? "重试中" : "渲染中")
        appendLog("[准备] \(inputURL.lastPathComponent)：正在启动 \(engine.title)…")
        let task = Process()
        task.executableURL = engineURL
        if engine == .openJOC, let openJOCURL {
            var environment = ProcessInfo.processInfo.environment
            let bundledToolDirectory = openJOCURL.deletingLastPathComponent().path
            environment["PATH"] = "\(bundledToolDirectory):\(environment["PATH"] ?? "/usr/bin:/bin")"
            task.environment = environment
        }
        let stagedOutputURL = stagingURL(for: outputURL)

        let isDolbyEngine = engine == .dolbyReferencePlayer
            && (dolbyEngineURL.map { FileManager.default.isExecutableFile(atPath: $0.path) } ?? false)

        var engineInputURL = inputURL
        var engineOutputURL = stagedOutputURL
        if isDolbyEngine {
            // eac3dec_helper embeds paths in a GStreamer launch string. Give it
            // simple temporary paths so quotes/backslashes in user paths cannot
            // alter the pipeline. The original files remain untouched.
            let workDirectory = engineTemporaryDirectoryURL
                .appendingPathComponent("job-\(UUID().uuidString)", isDirectory: true)
            do {
                try FileManager.default.createDirectory(at: engineTemporaryDirectoryURL, withIntermediateDirectories: true)
                try FileManager.default.createDirectory(at: workDirectory, withIntermediateDirectories: true)
                let extensionName = inputURL.pathExtension.isEmpty ? "audio" : inputURL.pathExtension
                let helperInput = workDirectory.appendingPathComponent("input.\(extensionName)")
                let helperOutput = workDirectory.appendingPathComponent("output.wav")
                do {
                    // GStreamer may treat an M4A reached through a symlink as a
                    // partial stream. A hard link preserves the original bytes
                    // and inode; use a copy when the input is on another volume.
                    try FileManager.default.linkItem(at: inputURL, to: helperInput)
                } catch {
                    try FileManager.default.copyItem(at: inputURL, to: helperInput)
                }
                var environment = ProcessInfo.processInfo.environment
                // eac3dec_helper stores its GStreamer registry under TMPDIR.
                // Isolate every job: reusing one registry across sequential
                // tracks can make later decodes terminate early.
                environment["TMPDIR"] = workDirectory.path
                task.environment = environment
                engineInputURL = helperInput
                engineOutputURL = helperOutput
                activeEngineWorkingDirectory = workDirectory
            } catch {
                try? FileManager.default.removeItem(at: workDirectory)
                phase = .preparing
                finishBatchItem(success: false, details: "无法准备临时渲染路径：\(error.localizedDescription)")
                return
            }
            // Dolby 解码内核：S32LE（32bit 整数）输出。多声道与后续拆分的
            // 单声道文件都保持 32bit，不做位深截断。
            let layoutName = outputMode == .speakerLayout ? layout.name : "7.1.4"
            let expectedBytes = Int64(Double(layout.channels * 48000 * 4) * max(durationSeconds, 0))
            let args: [String] = [
                "--dolby-root", Bundle.main.resourceURL?.appendingPathComponent("DRPCore").path ?? "",
                "--track", String(selectedTrack),
                "--format", "S32LE",
                "--progress-total", String(expectedBytes),
                engineInputURL.path,
                engineOutputURL.path,
                layoutName
            ]
            task.arguments = args
        } else if engine == .dolbyJOC {
            appendLog("[启动 Dolby] 公开规范实验实现，重构对象 PCM 和动态 ADM；非杜比官方 SDK。\n")
            task.arguments = ["reconstruct", inputURL.path, stagedOutputURL.path]
            if dolbyResearchCompatibility { task.arguments?.append("--research-allow-missing-codecdata") }
        } else if engine == .openJOC {
            if outputMode == .admBWFAtmos {
                appendLog("[启动 OpenJOC] export-adm：\(inputURL.lastPathComponent)\n")
                task.arguments = ["export-adm", inputURL.path, "--output", stagedOutputURL.path, "--adm-policy", "strict", "--overwrite"]
                openJOCExpectedOutputBytes = Int64(max(0, durationSeconds) * 21 * 48_000 * 3)
            } else {
                appendLog("[启动 OpenJOC] render-joc：\(layout.name)，\(layout.channels) 声道，32 位浮点 \(speakerOutputExtension.uppercased())\n[声道顺序] \(layout.channelOrder)\n")
                task.arguments = ["render-joc", inputURL.path, "--layout", layout.name,
                                  "--output", stagedOutputURL.path, "--overwrite"]
                openJOCExpectedOutputBytes = Int64(max(0, durationSeconds) * Double(layout.channels) * 48_000 * 4)
            }
        } else {
            task.arguments = [
                "-input", inputURL.path,
                "-track", String(selectedTrack),
                "-target", outputMode == .speakerLayout ? layout.name : "7.1.4",
                "-format", outputMode == .speakerLayout ? "PCM_LE" : "ADM_BWF_Atmos",
                "-output", stagedOutputURL.path
            ]
        }
        let helperOutputURL = engineOutputURL
        let requiresADMMetadata = outputMode == .admBWFAtmos && engine == .cavernRenderer
        let expectedDurationBytes = Double(layout.channels * 48000 * 4) * max(durationSeconds, 0)
        let minimumOutputBytes = isDolbyEngine
            ? Int64(min(expectedDurationBytes * 0.90, max(0, expectedDurationBytes - Double(layout.channels * 48000 * 4))))
            : 0
        let validationChannelCount = layout.channels
        let validationSourceDuration = duration
        let logURL = FileManager.default.temporaryDirectory.appendingPathComponent("CavernizeSwift-\(UUID().uuidString).log")
        FileManager.default.createFile(atPath: logURL.path, contents: nil)
        guard let logHandle = try? FileHandle(forWritingTo: logURL) else {
            phase = .preparing
            finishBatchItem(success: false, details: "无法创建渲染日志。")
            return
        }
        let jobID = UUID()
        activeJobID = jobID
        let logModule = engine.title
        let stdoutLog = EngineLogStream()
        let stderrLog = EngineLogStream()
        let progressPipe = Pipe()
        let errorPipe = Pipe()
        task.standardOutput = progressPipe
        task.standardError = errorPipe
        errorPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else { return }
            try? logHandle.write(contentsOf: data)
            let lines = stderrLog.consume(data)
            Task { @MainActor in
                guard let self, self.activeJobID == jobID else { return }
                self.appendLog(lines.joined(separator: "\n"), module: logModule)
                if self.engine == .dolbyJOC,
                   let percent = lines.reversed().compactMap({ line -> Double? in
                       guard line.hasPrefix("progress=") else { return nil }
                       return Double(line.dropFirst(9))
                   }).first {
                    self.progress = (Double(self.batchIndex) + min(95, max(0, percent)) / 100) / Double(max(self.batchQueue.count, 1))
                    self.status = "Dolby 正在重构对象 PCM 和 ADM BWF… \(Int(percent))%"
                }
            }
        }
        progressPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else { return }
            try? logHandle.write(contentsOf: data)
            let line = stdoutLog.consume(data).joined(separator: "\n")
            Task { @MainActor in
                guard let self else { return }
                guard self.activeJobID == jobID else { return }
                self.appendLog(line, module: logModule)
            }
            let matches = line.split(whereSeparator: \.isNewline).compactMap { row -> Double? in
                guard let marker = row.range(of: "progress=") else { return nil }
                return Double(row[marker.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "%", with: ""))
            }
            guard let latest = matches.last else { return }
            Task { @MainActor in
                guard let self else { return }
                guard self.activeJobID == jobID else { return }
                self.progress = (Double(self.batchIndex) + latest / 100) / Double(max(self.batchQueue.count, 1))
            }
        }
        process = task
        activeOutputURL = stagedOutputURL
        let helperWorkDirectory = activeEngineWorkingDirectory
        let isOpenJOCOutput = engine == .openJOC && outputMode == .admBWFAtmos
        let isOpenJOCSpeaker = engine == .openJOC && outputMode == .speakerLayout
        let isSpecADM = engine == .dolbyJOC && outputMode == .admBWFAtmos
        let speakerDuration = durationSeconds
        task.terminationHandler = { [weak self] process in
            progressPipe.fileHandleForReading.readabilityHandler = nil
            errorPipe.fileHandleForReading.readabilityHandler = nil
            // Drain both pipes after exit. The readability callbacks can still
            // have buffered the final diagnostic line when the process closes.
            let remainingOutput = progressPipe.fileHandleForReading.readDataToEndOfFile()
            let remainingError = errorPipe.fileHandleForReading.readDataToEndOfFile()
            if !remainingOutput.isEmpty { try? logHandle.write(contentsOf: remainingOutput) }
            if !remainingError.isEmpty { try? logHandle.write(contentsOf: remainingError) }
            try? logHandle.close()
            let data = (try? Data(contentsOf: logURL)) ?? Data()
            let engineLog = String(data: data, encoding: .utf8) ?? ""
            try? FileManager.default.removeItem(at: logURL)
            Task.detached(priority: .utility) { [weak self] in
                // ADM metadata is appended only when the renderer closes its
                // writer. Parse it off the UI executor before accepting output.
                let admMetadataIssue = requiresADMMetadata || isSpecADM
                    ? ADMOutputValidator.validationIssue(at: stagedOutputURL, requiresDolbyMetadata: !isSpecADM)
                    : nil
                let specDurationIssue = isSpecADM && process.terminationStatus == 0
                    ? Self.validateADMPCM(at: stagedOutputURL, duration: speakerDuration) : nil
                let openJOCValidationIssue: String?
                if isOpenJOCOutput, process.terminationStatus == 0,
                   FileManager.default.fileExists(atPath: stagedOutputURL.path) {
                    openJOCValidationIssue = Self.validateOpenJOCOutput(executable: engineURL, output: stagedOutputURL)
                } else {
                    openJOCValidationIssue = nil
                }
                let speakerIssue = isOpenJOCSpeaker && process.terminationStatus == 0
                    ? Self.validateSpeakerOutput(at: stagedOutputURL, channels: validationChannelCount, duration: speakerDuration)
                    : nil
                await MainActor.run {
                guard let self else { return }
                guard self.activeJobID == jobID else {
                    self.removeStagedOutput(at: stagedOutputURL)
                    if let helperWorkDirectory { try? FileManager.default.removeItem(at: helperWorkDirectory) }
                    return
                }
                let tail = stdoutLog.consume(remainingOutput, final: true) + stderrLog.consume(remainingError, final: true)
                self.appendLog(tail.joined(separator: "\n"), module: logModule)
                self.appendLog("进程退出，退出码 \(process.terminationStatus)", module: logModule,
                               level: process.terminationStatus == 0 ? .info : .error)
                if isOpenJOCSpeaker, process.terminationStatus == 0, speakerIssue == nil {
                    self.appendLog("[校验 PCM] 声道数、采样率和时长检查通过，正在保存输出…\n")
                }
                self.process = nil
                self.activeOutputURL = nil
                self.activeEngineWorkingDirectory = nil
                if isOpenJOCOutput {
                    self.appendLog("[完成生成] OpenJOC 进程已结束，正在检查 ADM BWF 临时文件…\n")
                }
                let outputExists = FileManager.default.fileExists(atPath: helperOutputURL.path)
                let outputSize = (try? FileManager.default.attributesOfItem(atPath: helperOutputURL.path)[.size] as? NSNumber)?.int64Value ?? 0
                let outputIsComplete = !isDolbyEngine || outputSize >= minimumOutputBytes
                if process.terminationStatus == 0,
                   outputExists,
                   outputSize > 0, outputIsComplete,
                   admMetadataIssue == nil,
                   openJOCValidationIssue == nil, speakerIssue == nil, specDurationIssue == nil {
                    if isDolbyEngine, helperOutputURL != stagedOutputURL {
                        do { try FileManager.default.moveItem(at: helperOutputURL, to: stagedOutputURL) }
                        catch {
                            if let helperWorkDirectory { try? FileManager.default.removeItem(at: helperWorkDirectory) }
                            self.phase = .preparing
                            self.finishBatchItem(success: false, details: "无法准备输出文件：\(error.localizedDescription)")
                            return
                        }
                    }
                    if let helperWorkDirectory { try? FileManager.default.removeItem(at: helperWorkDirectory) }
                    do {
                        if isOpenJOCOutput {
                            self.appendLog("[验证 ADM] RIFF/RF64、AXML、CHNA、DBMD 结构验证通过，正在保存输出…\n")
                        }
                        try self.finishOutputs(stagedURL: stagedOutputURL, outputURL: outputURL)
                        self.phase = .finished
                        self.progress = 1
                        self.updateQueueStatus(for: inputURL, to: "已完成")
                        self.status = "已完成 \(self.batchIndex + 1)/\(self.batchQueue.count)：\(inputURL.lastPathComponent)"
                        self.finishBatchItem(success: true)
                    } catch {
                        self.removeStagedOutput(at: stagedOutputURL)
                        self.phase = .preparing
                        self.updateQueueStatus(for: inputURL, to: "保存失败")
                        self.finishBatchItem(success: false, details: "无法保存输出文件：\(error.localizedDescription)")
                    }
                } else {
                    self.removeStagedOutput(at: stagedOutputURL)
                    if isOpenJOCOutput {
                        let reason = openJOCValidationIssue ?? engineLog
                        self.appendLog("[失败] OpenJOC 输出未通过：\(reason.isEmpty ? "未返回详细错误" : reason)\n")
                    }
                    if let helperWorkDirectory { try? FileManager.default.removeItem(at: helperWorkDirectory) }
                    // The Dolby pipeline can occasionally signal EOS before it
                    // has emitted the full track. Never publish that WAV: rerun
                    // with a fresh helper process/registry and verify again.
                    let actualSeconds = Double(max(0, outputSize - 128)) / Double(validationChannelCount * 48000 * 4)
                    let attemptSummary = String(format: "第 %d 次：退出码 %d，输出约 %.1f 秒", self.activeItemAttempt + 1, process.terminationStatus, actualSeconds)
                    let shouldRetryDolbyRender = isDolbyEngine
                        && self.activeItemAttempt < 10
                        && (process.terminationStatus != 0 || !outputIsComplete)
                    let shouldRetryADMRender = requiresADMMetadata
                        && self.activeItemAttempt < 3
                        && (process.terminationStatus != 0 || admMetadataIssue != nil)
                    if shouldRetryDolbyRender || shouldRetryADMRender {
                        self.activeAttemptNotes.append(attemptSummary)
                        self.activeItemAttempt += 1
                        let maximumAttempts = isDolbyEngine ? 10 : 3
                        self.updateQueueStatus(for: inputURL, to: "自动重试 \(self.activeItemAttempt)/\(maximumAttempts)")
                        let delay = min(0.5 * pow(2.0, Double(self.activeItemAttempt - 1)), 8.0)
                        Task { @MainActor in
                            try? await Task.sleep(for: .seconds(delay))
                            guard self.activeJobID == jobID, self.isBatchRendering else { return }
                            self.launchCurrentBatchItem()
                        }
                        return
                    }
                    let details: String
                    if isSpecADM, let issue = admMetadataIssue ?? specDurationIssue {
                        details = "错误代码：DOLBY_ADM_INVALID（\(issue)）。已丢弃未通过校验的输出。"
                    } else if let speakerIssue {
                        details = "错误代码：OPENJOC_PCM_INVALID（\(speakerIssue)）。已丢弃不完整输出。"
                    } else if self.engine == .openJOC,
                       engineLog.contains("strict ADM export requires a verified audio-to-spatial-metadata binding") {
                        details = "错误代码：OPENJOC_ADM_AUTOMATION_UNAVAILABLE（当前 JOC/OAMD 配置未通过 OpenJOC 动态对象绑定校验）。为避免导出没有运动自动化的静态 ADM，已拒绝并丢弃输出。\n\(engineLog)"
                    } else if self.engine == .openJOC, !outputExists,
                              !engineLog.isEmpty {
                        details = "错误代码：OPENJOC_EXPORT_FAILED（OpenJOC 在生成或校验阶段失败，未留下输出文件）。\n\(engineLog)"
                    } else if !outputExists || outputSize == 0 {
                        let engineDetails = engineLog.isEmpty ? "引擎未提供更多错误信息。" : engineLog
                        let engineName = self.engine.title
                        details = "错误代码：OUTPUT_FILE_MISSING（\(engineName)，进程退出码 \(process.terminationStatus)，退出原因：\(self.terminationReasonText(process.terminationReason))）。渲染进程没有生成输出文件。\n\(engineDetails)"
                    } else if requiresADMMetadata, let admMetadataIssue {
                        details = "错误代码：ADM_METADATA_INCOMPLETE（\(admMetadataIssue)）。渲染进程退出码 \(process.terminationStatus)，退出原因：\(self.terminationReasonText(process.terminationReason))。已丢弃未完成文件。"
                    } else if self.engine == .openJOC, let openJOCValidationIssue {
                        details = "错误代码：OPENJOC_ADM_INVALID（OpenJOC validate-adm 未通过：\(openJOCValidationIssue)）。已丢弃未通过结构校验的文件。"
                    } else if !outputIsComplete {
                        let attempts = (self.activeAttemptNotes + [attemptSummary]).joined(separator: "；")
                        details = String(format: "错误代码：OUTPUT_DURATION_MISMATCH（进程退出码 %d，退出原因：%@）。输出约 %.1f 秒，源音频为 %@。尝试记录：%@。已丢弃不完整文件。", process.terminationStatus, self.terminationReasonText(process.terminationReason), actualSeconds, validationSourceDuration, attempts)
                    } else {
                        let engineDetails = engineLog.isEmpty ? "引擎未提供更多错误信息。" : engineLog
                        details = "错误代码：RENDER_PROCESS_EXIT_\(process.terminationStatus)（退出原因：\(self.terminationReasonText(process.terminationReason))）。\n\(engineDetails)"
                    }
                    self.updateQueueStatus(for: inputURL, to: "渲染失败")
                    self.phase = .preparing
                    self.finishBatchItem(success: false, details: details)
                }
                }
            }
        }
        do {
            try task.run()
            phase = .rendering
            status = engine == .openJOC ? "OpenJOC 正在读取并解析 JOC/OAMD…" : "正在渲染 \(inputURL.lastPathComponent)…"
            if isSpecADM { status = "Dolby 正在重构对象 PCM 和 ADM BWF…" }
            if engine == .openJOC {
                openJOCProgressStart = Date()
                openJOCLastLog = Date.distantPast
                startOpenJOCProgress(jobID: jobID)
            }
        } catch {
            process = nil
            if FileManager.default.fileExists(atPath: stagedOutputURL.path) {
                removeStagedOutput(at: stagedOutputURL)
            }
            if let activeEngineWorkingDirectory {
                try? FileManager.default.removeItem(at: activeEngineWorkingDirectory)
            }
            self.activeEngineWorkingDirectory = nil
            activeOutputURL = nil
            phase = .preparing
            updateQueueStatus(for: inputURL, to: "启动失败")
            let launchLog = outputLog.isEmpty ? "引擎未提供更多错误信息。" : outputLog
            finishBatchItem(success: false, details: "无法启动渲染程序：\(error.localizedDescription)\n\(launchLog)")
        }
    }

    private func startOpenJOCProgress(jobID: UUID) {
        Task { @MainActor in
            while self.activeJobID == jobID, self.process != nil, self.isBatchRendering {
                try? await Task.sleep(for: .milliseconds(400))
                guard self.activeJobID == jobID, self.process != nil, self.isBatchRendering else { return }
                let elapsed = Date().timeIntervalSince(self.openJOCProgressStart)
                let bytes = self.openJOCPartialOutputBytes()
                let outputFraction = self.openJOCExpectedOutputBytes > 0
                    ? min(0.90, Double(bytes) / Double(self.openJOCExpectedOutputBytes) * 0.90)
                    : 0
                let itemFraction = min(0.95, 0.05 + outputFraction)
                self.progress = (Double(self.batchIndex) + itemFraction) / Double(max(self.batchQueue.count, 1))
                let target = self.outputMode == .admBWFAtmos ? "ADM BWF" : self.layout.name
                let stage = bytes > 0 ? "写入 PCM" : "解析输入"
                let now = Date()
                if now.timeIntervalSince(self.openJOCLastLog) >= 2 {
                    self.openJOCLastLog = now
                    let mb = Double(bytes) / 1_048_576.0
                    let percent = Int(itemFraction * 100)
                    self.appendLog(String(format: "[%@] OpenJOC %@，临时文件 %.1f MB，估算进度 %d%%，已运行 %.0f 秒…\n", stage, target, mb, percent, elapsed))
                }
                self.status = "OpenJOC \(stage)：\(target)… \(Int(itemFraction * 100))%"
            }
        }
    }

    private func openJOCPartialOutputBytes() -> Int64 {
        guard let staged = activeOutputURL else { return 0 }
        let directory = staged.deletingLastPathComponent()
        let prefix = ".\(staged.deletingPathExtension().lastPathComponent)"
        let candidates = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        return candidates.filter { $0.lastPathComponent.hasPrefix(prefix) && ($0.lastPathComponent.contains(".partial-") || $0.lastPathComponent.hasSuffix(".openjoc-partial")) }
            .compactMap { (try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) }
            .max() ?? 0
    }

    private func appendLog(_ addition: String, module: String = "Renderer", level: OutputLogLevel = .info) {
        logStore.append(addition, module: module, level: addition.hasPrefix("[失败]") ? .error : level)
        outputLog = logStore.text(minimum: minimumLogLevel)
    }

    /// Independently validate OpenJOC's ADM structure before publishing it.
    private nonisolated static func validateOpenJOCOutput(executable: URL, output: URL) -> String? {
        let validator = Process()
        let pipe = Pipe()
        validator.executableURL = executable
        validator.arguments = ["validate-adm", output.path]
        validator.standardOutput = pipe
        validator.standardError = pipe
        do {
            try validator.run()
            validator.waitUntilExit()
        } catch {
            return "无法启动 OpenJOC ADM 验证：\(error.localizedDescription)"
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        let diagnostics = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard validator.terminationStatus == 0 else {
            return diagnostics.isEmpty ? "OpenJOC validate-adm 退出码 \(validator.terminationStatus)" : diagnostics
        }
        return nil
    }

    private func terminationReasonText(_ reason: Process.TerminationReason) -> String {
        switch reason {
        case .exit: "进程自行退出"
        case .uncaughtSignal: "被信号终止"
        @unknown default: "未知退出原因"
        }
    }

    func cancel() {
        process?.terminate()
        activeJobID = UUID()
        inspectionID = UUID()
        isBatchRendering = false
        batchQueue = []
        process = nil
        if let activeOutputURL, FileManager.default.fileExists(atPath: activeOutputURL.path) {
            try? FileManager.default.removeItem(at: activeOutputURL)
        }
        if let activeEngineWorkingDirectory {
            try? FileManager.default.removeItem(at: activeEngineWorkingDirectory)
        }
        self.activeEngineWorkingDirectory = nil
        self.activeOutputURL = nil
        if let inputURL { updateQueueStatus(for: inputURL, to: "已取消") }
        phase = .idle
        progress = 0
        status = "已取消渲染。"
    }

    private func plannedOutputURL(for inputURL: URL) -> URL {
        let folder = outputLocation == .sourceFolder ? inputURL.deletingLastPathComponent() : (customOutputFolderURL ?? inputURL.deletingLastPathComponent())
        let suffix = outputSuffix
        return folder.appendingPathComponent(inputURL.deletingPathExtension().lastPathComponent + suffix + "." + outputFileExtension)
    }

    private func expectedOutputs(outputURL: URL, inputURL: URL) -> [URL] {
        guard outputMode == .speakerLayout else {
            return [outputURL]
        }
        var urls: [URL] = []
        if outputMultichannel { urls.append(outputURL) }
        if outputMonoFiles { urls += RenderFileNaming.channelFiles(input: inputURL, layout: layout).map { outputURL.deletingLastPathComponent().appendingPathComponent($0.lastPathComponent) } }
        return urls
    }

    private func finishOutputs(stagedURL: URL, outputURL: URL) throws {
        if outputMode == .admBWFAtmos {
            if engine == .dolbyJOC {
                try? FileManager.default.removeItem(at: stagedURL.appendingPathExtension("report.json"))
                try commit(stagedURL, to: outputURL)
                return
            }
            if engine == .cavernRenderer {
                try ADMOutputValidator.normalizeRIFFChunkPadding(at: stagedURL)
                try validateAudioSignal(at: stagedURL)
            } else {
                let stagedReport = admReportURL(for: stagedURL)
                let finalReport = admReportURL(for: outputURL)
                // OpenJOC may create an auxiliary report beside the WAV. The
                // app publishes only the ADM BWF and removes that sidecar.
                try? FileManager.default.removeItem(at: stagedReport)
                try? FileManager.default.removeItem(at: finalReport)
                try commit(stagedURL, to: outputURL)
                try? FileManager.default.removeItem(at: finalReport)
                return
            }
            try commit(stagedURL, to: outputURL)
            return
        }
        guard outputMonoFiles else {
            try commit(stagedURL, to: outputURL)
            return
        }

        let finalMonoURLs = expectedOutputs(outputURL: outputURL, inputURL: inputURL ?? outputURL)
            .filter { $0 != outputURL }
        let transactionDirectory = outputURL.deletingLastPathComponent()
            .appendingPathComponent("CavernizeSwift-outputs-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: transactionDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: transactionDirectory) }

        let temporaryMonoURLs = finalMonoURLs.map { transactionDirectory.appendingPathComponent($0.lastPathComponent) }
        if engine == .openJOC {
            appendLog("[拆分声道] 正在写入 \(layout.channels) 个单声道 WAV…\n")
            try Self.splitOpenJOCPCM(stagedURL, channels: layout.channels, outputs: temporaryMonoURLs)
        } else {
            try splitPCMWAV(stagedURL, channels: layout.channels, outputs: temporaryMonoURLs)
        }

        // Render and split into temporary files first. Commit the set only after
        // every channel has been written, and roll back if any final move fails.
        var operations: [(source: URL, destination: URL)] = []
        if outputMultichannel { operations.append((stagedURL, outputURL)) }
        operations += zip(temporaryMonoURLs, finalMonoURLs).map { ($0, $1) }
        try FileManager.default.createDirectory(at: outputURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        var backups: [(backup: URL, destination: URL)] = []
        var committed: [URL] = []
        do {
            for operation in operations where FileManager.default.fileExists(atPath: operation.destination.path) {
                let backup = transactionDirectory.appendingPathComponent("backup-\(UUID().uuidString)")
                try FileManager.default.moveItem(at: operation.destination, to: backup)
                backups.append((backup, operation.destination))
            }
            for operation in operations {
                try FileManager.default.moveItem(at: operation.source, to: operation.destination)
                committed.append(operation.destination)
            }
        } catch {
            for destination in committed { try? FileManager.default.removeItem(at: destination) }
            for backup in backups { try? FileManager.default.moveItem(at: backup.backup, to: backup.destination) }
            throw error
        }
        if !outputMultichannel { try? FileManager.default.removeItem(at: stagedURL) }
    }

    private func admReportURL(for outputURL: URL) -> URL {
        outputURL.deletingPathExtension().appendingPathExtension("adm-report.json")
    }

    /// ADM BWF is only committed when its decoded PCM essence contains a
    /// measurable non-silent sample. Metadata-only or blank renders are rejected.
    private func validateAudioSignal(at url: URL) throws {
        let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
        let format = file.processingFormat
        guard file.length > 0, format.channelCount > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 8192),
              let channels = buffer.floatChannelData else {
            throw NSError(domain: "CavernizeSwift", code: 1001, userInfo: [NSLocalizedDescriptionKey: "错误代码：ADM_OUTPUT_NO_AUDIO_SIGNAL（ADM 输出没有可读取的音频采样）。已丢弃空白文件。"])
        }
        var peak: Float = 0
        while file.framePosition < file.length {
            try file.read(into: buffer, frameCount: 8192)
            let frames = Int(buffer.frameLength)
            if frames == 0 { break }
            for channel in 0..<Int(format.channelCount) {
                for frame in 0..<frames {
                    let sample = abs(channels[channel][frame])
                    if sample.isFinite, sample > peak { peak = sample }
                }
            }
            if peak > 0.000_000_1 { return }
        }
        throw NSError(domain: "CavernizeSwift", code: 1001, userInfo: [NSLocalizedDescriptionKey: "错误代码：ADM_OUTPUT_NO_AUDIO_SIGNAL（所有音频声道均为静音或接近静音）。已丢弃空白文件。"])
    }

    private nonisolated static func validateSpeakerOutput(at url: URL, channels: Int, duration: Double) -> String? {
        do {
            let file = try AVAudioFile(forReading: url)
            guard file.fileFormat.channelCount == channels, file.length > 0,
                  file.fileFormat.sampleRate == 48_000 else {
                return "输出声道数、采样率或采样数不符合所选布局"
            }
            let actual = Double(file.length) / file.fileFormat.sampleRate
            if duration > 0, abs(actual - duration) > 1 {
                return String(format: "输出时长 %.2f 秒，输入时长 %.2f 秒", actual, duration)
            }
            return nil
        } catch { return "无法读取 OpenJOC PCM：\(error.localizedDescription)" }
    }

    private nonisolated static func validateADMPCM(at url: URL, duration: Double) -> String? {
        do {
            guard let input = try ADMBWFInput(url: url), let axml = input.chunks["axml"],
                  let chna = input.chunks["chna"], axml.size <= 512 * 1024 * 1024 else {
                return "缺少 ADM 对象及声道绑定数据"
            }
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            try handle.seek(toOffset: axml.offset)
            let timeline = try ADMObjectTimeline.read(data: handle.read(upToCount: Int(axml.size)) ?? Data(), includingSpeakers: true)
            let file = try AVAudioFile(forReading: url)
            try handle.seek(toOffset: chna.offset)
            let countBytes = try handle.read(upToCount: 2) ?? Data()
            guard countBytes.count == 2, !timeline.tracks.isEmpty,
                  Int(countBytes[0]) | Int(countBytes[1]) << 8 == Int(file.fileFormat.channelCount),
                  file.length > 0, file.fileFormat.sampleRate > 0 else {
                return "ADM 声道数量与 PCM 不匹配或没有音频采样"
            }
            let seconds = Double(file.length) / file.fileFormat.sampleRate
            if duration > 0 && abs(seconds - duration) > 0.1 {
                return String(format: "ADM 输出 %.3f 秒，源音频 %.3f 秒", seconds, duration)
            }
            if abs(timeline.availableUntil - seconds) > 0.1 { return "ADM 位置时间线与 PCM 时长不匹配" }
            return nil
        } catch { return "无法读取 ADM BWF：\(error.localizedDescription)" }
    }

    /// Read WAV/RF64 or CAF in bounded blocks, preserving OpenJOC's float32
    /// samples and canonical channel order in the named mono WAV files.
    private nonisolated static func splitOpenJOCPCM(_ source: URL, channels: Int, outputs: [URL]) throws {
        let input = try AVAudioFile(forReading: source, commonFormat: .pcmFormatFloat32, interleaved: false)
        guard input.processingFormat.channelCount == channels, outputs.count == channels,
              input.length > 0 else { throw CocoaError(.fileReadCorruptFile) }
        guard input.length <= (Int64(UInt32.max) - 4096) / 4 else {
            throw NSError(domain: "CavernizeSwift", code: 1002, userInfo: [NSLocalizedDescriptionKey:
                "单声道 WAV 将超过 4 GiB，请仅选择多声道输出。"])
        }
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: input.processingFormat.sampleRate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false
        ]
        let writers = try outputs.map {
            try AVAudioFile(forWriting: $0, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        }
        guard let buffer = AVAudioPCMBuffer(pcmFormat: input.processingFormat, frameCapacity: 8192),
              let monoFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32,
                                            sampleRate: input.processingFormat.sampleRate,
                                            channels: 1, interleaved: false),
              let mono = AVAudioPCMBuffer(pcmFormat: monoFormat, frameCapacity: 8192) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        var copied: AVAudioFramePosition = 0
        while copied < input.length {
            try input.read(into: buffer, frameCount: 8192)
            guard buffer.frameLength > 0, let planes = buffer.floatChannelData,
                  let destination = mono.floatChannelData?[0] else { throw CocoaError(.fileReadCorruptFile) }
            mono.frameLength = buffer.frameLength
            for channel in 0..<channels {
                destination.update(from: planes[channel], count: Int(buffer.frameLength))
                try writers[channel].write(from: mono)
            }
            copied += AVAudioFramePosition(buffer.frameLength)
        }
        guard copied == input.length else { throw CocoaError(.fileReadCorruptFile) }
    }

    /// 拆分多声道 WAV 为单声道 WAV，**保留源位深与格式**。
    ///
    /// 支持标准 PCM（format=1）与 Extensible（format=0xFFFE，Dolby 内核输出）
    /// 两种 WAV 头。位深 16 / 24 / 32 位均按原样逐样本拷贝，不做截断：
    ///   - Dolby 内核输出 S32LE（32bit）→ 单声道文件也是 32bit
    ///   - Cavern 输出 Int24（24bit）→ 单声道文件也是 24bit
    /// 32bit 输入若源为 IEEE float（subformat=3）会输出 32bit float WAV。
    private func splitPCMWAV(_ source: URL, channels: Int, outputs: [URL]) throws {
        let data = try Data(contentsOf: source, options: .mappedIfSafe)
        guard data.count >= 44, channels > 0, outputs.count == channels else { throw CocoaError(.fileReadCorruptFile) }
        func u32(_ offset: Int) -> UInt32 { data[offset..<(offset + 4)].enumerated().reduce(0) { $0 | UInt32($1.element) << (8 * $1.offset) } }
        func u16(_ offset: Int) -> UInt16 { UInt16(data[offset]) | UInt16(data[offset + 1]) << 8 }
        guard String(data: data[0..<4], encoding: .ascii) == "RIFF", String(data: data[8..<12], encoding: .ascii) == "WAVE" else { throw CocoaError(.fileReadCorruptFile) }
        var fmtOffset: Int?, audioOffset: Int?, audioSize = 0
        var cursor = 12
        while cursor + 8 <= data.count {
            let id = String(bytes: data[cursor..<(cursor + 4)], encoding: .ascii) ?? ""
            let size = Int(u32(cursor + 4))
            let body = cursor + 8
            if id == "fmt " { fmtOffset = body }
            if id == "data" { audioOffset = body; audioSize = min(size, data.count - body); break }
            cursor = body + size + (size & 1)
        }
        guard let fmtOffset, let audioOffset, audioSize > 0 else { throw CocoaError(.fileReadCorruptFile) }
        let format = u16(fmtOffset)
        let ch = u16(fmtOffset + 2)
        let sampleRate = u32(fmtOffset + 4)
        let bits = u16(fmtOffset + 14)
        guard format == 1 || format == 0xFFFE, ch == channels else { throw CocoaError(.fileReadCorruptFile) }
        guard bits == 16 || bits == 24 || bits == 32 else { throw CocoaError(.fileReadCorruptFile) }

        // Extensible 头里 subformat GUID 前 4 字节判定是否为 IEEE float（3 = PCM 整数，1 = float）。
        var isFloat = false
        if format == 0xFFFE, fmtOffset + 24 <= data.count {
            isFloat = u32(fmtOffset + 24) == 3
        }

        let bytesPerSample = Int(bits / 8)
        let bytesPerFrame = Int(ch) * bytesPerSample
        let frameCount = audioSize / bytesPerFrame
        try FileManager.default.createDirectory(at: outputs[0].deletingLastPathComponent(), withIntermediateDirectories: true)

        for channel in 0..<channels {
            var pcm = Data(capacity: frameCount * bytesPerSample)
            for frame in 0..<frameCount {
                let start = audioOffset + frame * bytesPerFrame + channel * bytesPerSample
                pcm.append(data[start..<(start + bytesPerSample)])
            }
            var wav = Data()
            func appendASCII(_ text: String) { wav.append(contentsOf: text.utf8) }
            func append16(_ value: UInt16) { wav.append(UInt8(value & 0xff)); wav.append(UInt8(value >> 8)) }
            func append32(_ value: UInt32) { for i in 0..<4 { wav.append(UInt8((value >> (8 * i)) & 0xff)) } }
            let blockAlign = UInt16(bytesPerSample)
            let byteRate = sampleRate * UInt32(bytesPerSample)
            appendASCII("RIFF"); append32(UInt32(36 + pcm.count)); appendASCII("WAVEfmt "); append32(16)
            // 单声道不需要 channel mask，统一写标准 PCM 头以获得最大 DAW 兼容性。
            append16(isFloat ? 3 : 1); append16(1); append32(sampleRate)
            append32(byteRate); append16(blockAlign); append16(UInt16(bits))
            appendASCII("data"); append32(UInt32(pcm.count)); wav.append(pcm)
            try wav.write(to: outputs[channel], options: .atomic)
        }
    }

    private func stagingURL(for outputURL: URL) -> URL {
        let name = outputURL.deletingPathExtension().lastPathComponent
        return outputURL.deletingLastPathComponent()
            .appendingPathComponent(".\(name).\(UUID().uuidString).rendering")
            .appendingPathExtension(outputURL.pathExtension.isEmpty ? "wav" : outputURL.pathExtension)
    }

    private func removeStagedOutput(at url: URL) {
        try? FileManager.default.removeItem(at: url)
        try? FileManager.default.removeItem(at: url.appendingPathExtension("report.json"))
        if engine == .openJOC { try? FileManager.default.removeItem(at: admReportURL(for: url)) }
    }

    private func commit(_ stagedURL: URL, to destinationURL: URL) throws {
        let manager = FileManager.default
        guard manager.fileExists(atPath: destinationURL.path) else {
            try manager.moveItem(at: stagedURL, to: destinationURL)
            return
        }
        let backupURL = destinationURL.deletingLastPathComponent()
            .appendingPathComponent(".\(destinationURL.lastPathComponent).\(UUID().uuidString).backup")
        try manager.moveItem(at: destinationURL, to: backupURL)
        do {
            try manager.moveItem(at: stagedURL, to: destinationURL)
            try? manager.removeItem(at: backupURL)
        } catch {
            try? manager.moveItem(at: backupURL, to: destinationURL)
            throw error
        }
    }

    private nonisolated static func timeString(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds > 0 else { return "时长未知" }
        let value = Int(seconds)
        return String(format: "%d:%02d", value / 60, value % 60)
    }

    private nonisolated static func fourCC(_ value: FourCharCode) -> String {
        let bytes = [24, 16, 8, 0].map { UInt8((value >> $0) & 0xFF) }
        return String(bytes: bytes, encoding: .ascii)?.trimmingCharacters(in: .controlCharacters) ?? "Audio"
    }

    private nonisolated static func codecName(_ code: String) -> String {
        switch code {
        case "ec-3": return "E-AC-3 JOC"
        case "ac-3": return "AC-3"
        case "lpcm": return "PCM"
        default: return code.isEmpty ? "音频" : code
        }
    }

    private nonisolated static func containsEAC3Audio(_ url: URL) async -> Bool {
        let asset = AVURLAsset(url: url)
        guard let tracks = try? await asset.load(.tracks) else { return false }
        for track in tracks where track.mediaType == .audio {
            guard let descriptions = try? await track.load(.formatDescriptions) else { continue }
            if descriptions.contains(where: { fourCC(CMFormatDescriptionGetMediaSubType($0)) == "ec-3" }) {
                return true
            }
        }
        return false
    }

    nonisolated static func audioArtwork(for url: URL) async -> Data? {
        let asset = AVURLAsset(url: url)
        guard let metadata = try? await asset.load(.commonMetadata) else { return nil }
        guard let artwork = metadata.first(where: { $0.commonKey == .commonKeyArtwork }) else { return nil }
        return try? await artwork.load(.dataValue)
    }
}

@MainActor
final class WindowState: ObservableObject {
    @Published var isDropTargeted = false
}

private enum ADMOutputValidator {
    private struct Chunk {
        let id: String
        let start: UInt64
        let end: UInt64
        let size: UInt64
    }

    static func normalizeRIFFChunkPadding(at url: URL) throws {
        guard let handle = try? FileHandle(forUpdating: url) else {
            throw NSError(domain: "CavernizeSwift", code: 1002, userInfo: [NSLocalizedDescriptionKey: "无法规范化 ADM WAV 数据块"])
        }
        defer { try? handle.close() }
        var fileSize = (try? handle.seekToEnd()) ?? 0
        guard fileSize >= 12,
              let header = read(handle, offset: 0, count: 12),
              let container = String(data: header.prefix(4), encoding: .ascii),
              ["RIFF", "RF64", "BW64"].contains(container),
              String(data: header.suffix(4), encoding: .ascii) == "WAVE" else { return }

        var offset: UInt64 = 12
        var ds64DataSize: UInt64?
        var ds64RiffSize: UInt64?
        var chunks: [Chunk] = []
        for _ in 0..<128 where offset + 8 <= fileSize {
            var parsedChunk = readChunk(handle, at: offset, fileSize: fileSize, ds64DataSize: ds64DataSize)
            if parsedChunk == nil, offset > 12,
               let recoveredOffset = (offset - 1...offset + 1).first(where: {
                   readChunk(handle, at: $0, fileSize: fileSize, ds64DataSize: ds64DataSize) != nil
               }) {
                offset = recoveredOffset
                parsedChunk = readChunk(handle, at: recoveredOffset, fileSize: fileSize, ds64DataSize: ds64DataSize)
            }
            guard let chunk = parsedChunk else { break }
            chunks.append(chunk)
            if chunk.id == "ds64", chunk.size >= 28,
               let ds64 = read(handle, offset: chunk.start + 8, count: 28) {
                ds64RiffSize = littleEndian64(ds64, at: 0)
                ds64DataSize = littleEndian64(ds64, at: 8)
            }
            guard chunk.end < fileSize else { break }
            let candidates = [chunk.end, chunk.end + 1]
            guard let next = candidates.first(where: {
                readChunk(handle, at: $0, fileSize: fileSize, ds64DataSize: ds64DataSize) != nil
            }) else { break }
            offset = next
        }

        guard chunks.contains(where: { $0.id == "data" }),
              chunks.contains(where: { $0.id == "axml" }),
              chunks.contains(where: { $0.id == "chna" }),
              chunks.contains(where: { $0.id == "dbmd" }) else { return }

        var adjustments: [(offset: UInt64, amount: Int)] = []
        for index in 0..<(chunks.count - 1) {
            let current = chunks[index]
            let next = chunks[index + 1]
            guard next.start >= current.end else { continue }
            let actualGap = next.start - current.end
            guard actualGap <= 1 else { continue }
            let expectedGap = Int(current.size & 1)
            let delta = expectedGap - Int(actualGap)
            if delta != 0 { adjustments.append((current.end, delta)) }
        }

        var totalDelta = 0
        for adjustment in adjustments.reversed() {
            if adjustment.amount > 0 {
                try insertZeroBytes(adjustment.amount, at: adjustment.offset, fileSize: fileSize, in: handle)
            } else {
                try removeBytes(-adjustment.amount, at: adjustment.offset, fileSize: fileSize, in: handle)
            }
            fileSize = UInt64(Int64(fileSize) + Int64(adjustment.amount))
            totalDelta += adjustment.amount
        }
        guard totalDelta != 0 else { return }

        if container == "RIFF" {
            guard let riffSizeData = read(handle, offset: 4, count: 4) else { return }
            let previous = Int64(littleEndian32(riffSizeData, at: 0))
            try writeLittleEndian(UInt64(max(0, previous + Int64(totalDelta))), at: 4, in: handle)
        } else if let ds64RiffSize {
            try writeLittleEndian(UInt64(max(0, Int64(ds64RiffSize) + Int64(totalDelta))), at: 20, in: handle)
        }
    }

    static func validationIssue(at url: URL, requiresDolbyMetadata: Bool = true) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return "无法打开 ADM 临时输出文件" }
        defer { try? handle.close() }
        let fileSize = (try? handle.seekToEnd()) ?? 0
        guard fileSize >= 12,
              let header = read(handle, offset: 0, count: 12),
              let container = String(data: header.prefix(4), encoding: .ascii),
              ["RIFF", "RF64", "BW64"].contains(container),
              String(data: header.suffix(4), encoding: .ascii) == "WAVE" else {
            return "WAV/BW64 文件头不完整"
        }

        var offset: UInt64 = 12
        var ds64DataSize: UInt64?
        var axml: Data?
        var chna: Data?
        var dbmd: Data?
        while offset + 8 <= fileSize {
            guard var chunkHeader = read(handle, offset: offset, count: 8),
                  var chunkID = String(data: chunkHeader.prefix(4), encoding: .ascii) else {
                return "ADM 数据块头不完整"
            }
            if !isKnownChunk(chunkID) {
                // Some existing renderer outputs differ by one byte in RIFF
                // padding around odd-sized chunks. Recover only when the
                // adjacent location contains a known, length-valid chunk.
                let candidates = [offset > 12 ? offset - 1 : offset, offset + 1]
                if let recovered = candidates.first(where: { candidate in
                    guard candidate != offset,
                          let header = read(handle, offset: candidate, count: 8),
                          let id = String(data: header.prefix(4), encoding: .ascii),
                          isKnownChunk(id) else { return false }
                    let length = UInt64(littleEndian32(header, at: 4))
                    if length == UInt64(UInt32.max), id == "data", let ds64DataSize {
                        return candidate + 8 <= fileSize && ds64DataSize <= fileSize - (candidate + 8)
                    }
                    return candidate + 8 <= fileSize && length <= fileSize - (candidate + 8)
                }), let recoveredHeader = read(handle, offset: recovered, count: 8),
                   let recoveredID = String(data: recoveredHeader.prefix(4), encoding: .ascii) {
                    offset = recovered
                    chunkHeader = recoveredHeader
                    chunkID = recoveredID
                } else {
                    return "无法定位 ADM 数据块（\(chunkID)）"
                }
            }
            var chunkSize = UInt64(littleEndian32(chunkHeader, at: 4))
            let payloadOffset = offset + 8
            if chunkID == "ds64", chunkSize >= 28,
               let ds64 = read(handle, offset: payloadOffset, count: 28) {
                ds64DataSize = littleEndian64(ds64, at: 8)
            }
            if chunkSize == UInt64(UInt32.max) {
                guard chunkID == "data", let ds64DataSize else { return "超大 WAV 的数据块长度信息缺失" }
                chunkSize = ds64DataSize
            }
            guard payloadOffset <= fileSize, chunkSize <= fileSize - payloadOffset else {
                return "\(chunkID) 数据块尚未完整写入"
            }
            switch chunkID {
            case "axml":
                guard chunkSize <= 512 * 1024 * 1024,
                      let bytes = read(handle, offset: payloadOffset, count: Int(chunkSize)) else {
                    return "ADM XML 数据块无法读取"
                }
                axml = bytes
            case "chna":
                guard chunkSize <= 64 * 1024 * 1024,
                      let bytes = read(handle, offset: payloadOffset, count: Int(chunkSize)) else {
                    return "声道分配数据块无法读取"
                }
                chna = bytes
            case "dbmd":
                guard chunkSize <= 64 * 1024 * 1024,
                      let bytes = read(handle, offset: payloadOffset, count: Int(chunkSize)) else {
                    return "Dolby 元数据数据块无法读取"
                }
                dbmd = bytes
            default:
                break
            }
            let paddedSize = chunkSize + (chunkSize & 1)
            guard paddedSize <= UInt64.max - payloadOffset else { return "WAV 数据块长度溢出" }
            let paddedOffset = payloadOffset + paddedSize
            let unpaddedOffset = payloadOffset + chunkSize
            let paddedID = readChunkID(at: paddedOffset, in: handle)
            let unpaddedID = readChunkID(at: unpaddedOffset, in: handle)
            if chunkSize & 1 == 1, chunkID == "data",
               paddedID.map(isKnownChunk) != true,
               unpaddedID.map(isKnownChunk) == true {
                // Cavern's ADM writer may append metadata immediately after an
                // odd byte-count PCM payload without a RIFF pad byte. Accept
                // that layout while still requiring all metadata chunks.
                offset = unpaddedOffset
            } else {
                offset = paddedOffset
            }
        }

        guard let axml else { return "缺少 ADM axml 数据块" }
        guard let chna, chna.count >= 4,
              littleEndian16(chna, at: 0) > 0,
              littleEndian16(chna, at: 0) == littleEndian16(chna, at: 2) else {
            return "ADM chna 声道分配数据块不完整"
        }
        if requiresDolbyMetadata {
            guard let dbmd, hasValidDolbyAtmosSegment(dbmd) else {
                return "缺少完整且校验通过的 Dolby Atmos dbmd 元数据"
            }
        }
        guard isCompleteADMXML(axml) else {
            return "ADM axml XML 不完整或缺少必要的 ADM 元素"
        }
        return nil
    }

    private static func isCompleteADMXML(_ data: Data) -> Bool {
        guard let xml = String(data: data, encoding: .utf8),
              xml.contains("<audioFormatExtended"),
              xml.contains("<audioProgramme"),
              xml.contains("<audioObject"),
              xml.contains("</ebuCoreMain>") else { return false }
        let pattern = #"<(/?)([A-Za-z_][A-Za-z0-9_.:-]*)(?:\s[^<>]*?)?(/?)>"#
        guard let expression = try? NSRegularExpression(pattern: pattern) else { return false }
        let range = NSRange(xml.startIndex..., in: xml)
        let matches = expression.matches(in: xml, range: range)
        var stack: [String] = []
        var root: String?
        for match in matches {
            guard let nameRange = Range(match.range(at: 2), in: xml),
                  let slashRange = Range(match.range(at: 1), in: xml),
                  let selfCloseRange = Range(match.range(at: 3), in: xml) else { return false }
            let name = String(xml[nameRange])
            let isClosing = !xml[slashRange].isEmpty
            let isSelfClosing = !xml[selfCloseRange].isEmpty
            if isClosing {
                guard stack.popLast() == name else { return false }
            } else {
                if root == nil { root = name }
                if !isSelfClosing { stack.append(name) }
            }
        }
        return root == "ebuCoreMain" && stack.isEmpty
    }

    private static func hasValidDolbyAtmosSegment(_ data: Data) -> Bool {
        guard data.count >= 10 else { return false }
        var offset = 4
        var hasAtmosSegment = false
        while offset + 4 <= data.count {
            let segmentID = data[offset]
            let length = Int(littleEndian16(data, at: offset + 1))
            let bodyStart = offset + 3
            let checksumIndex = bodyStart + length
            guard length > 0, checksumIndex < data.count else { return false }
            var checksum = UInt32(length) + UInt32(data[checksumIndex])
            for byte in data[bodyStart..<checksumIndex] { checksum += UInt32(byte) }
            guard checksum & 0xFF == 0 else { return false }
            if segmentID == 9 { hasAtmosSegment = true }
            offset = checksumIndex + 1
        }
        // Cavern serializes a zero segment terminator plus one trailing zero
        // byte after the checksummed segments. Those bytes are part of the
        // valid dbmd payload and must not make the Atmos segment look absent.
        let trailingBytes = data[offset...]
        return hasAtmosSegment && trailingBytes.count <= 2 && trailingBytes.allSatisfy { $0 == 0 }
    }

    private static func read(_ handle: FileHandle, offset: UInt64, count: Int) -> Data? {
        guard count >= 0 else { return nil }
        do {
            try handle.seek(toOffset: offset)
            guard let data = try handle.read(upToCount: count), data.count == count else { return nil }
            return data
        } catch { return nil }
    }

    private static func readChunkID(at offset: UInt64, in handle: FileHandle) -> String? {
        guard let bytes = read(handle, offset: offset, count: 4) else { return nil }
        return String(data: bytes, encoding: .ascii)
    }

    private static func readChunk(_ handle: FileHandle, at offset: UInt64, fileSize: UInt64, ds64DataSize: UInt64?) -> Chunk? {
        guard offset + 8 <= fileSize,
              let header = read(handle, offset: offset, count: 8),
              let id = String(data: header.prefix(4), encoding: .ascii),
              isKnownChunk(id) else { return nil }
        var size = UInt64(littleEndian32(header, at: 4))
        if size == UInt64(UInt32.max) {
            guard id == "data", let ds64DataSize else { return nil }
            size = ds64DataSize
        }
        let payloadStart = offset + 8
        guard size <= fileSize - payloadStart else { return nil }
        return Chunk(id: id, start: offset, end: payloadStart + size, size: size)
    }

    private static func insertZeroBytes(_ count: Int, at offset: UInt64, fileSize: UInt64, in handle: FileHandle) throws {
        guard count > 0 else { return }
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(repeating: 0, count: count))
        var cursor = fileSize
        while cursor > offset {
            let length = Int(min(UInt64(4 * 1024 * 1024), cursor - offset))
            let sourceOffset = cursor - UInt64(length)
            guard let bytes = read(handle, offset: sourceOffset, count: length) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            try handle.seek(toOffset: sourceOffset + UInt64(count))
            try handle.write(contentsOf: bytes)
            cursor = sourceOffset
        }
        try handle.seek(toOffset: offset)
        try handle.write(contentsOf: Data(repeating: 0, count: count))
    }

    private static func removeBytes(_ count: Int, at offset: UInt64, fileSize: UInt64, in handle: FileHandle) throws {
        guard count > 0, UInt64(count) <= fileSize - offset else { return }
        var sourceOffset = offset + UInt64(count)
        while sourceOffset < fileSize {
            let length = Int(min(UInt64(4 * 1024 * 1024), fileSize - sourceOffset))
            guard let bytes = read(handle, offset: sourceOffset, count: length) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            try handle.seek(toOffset: sourceOffset - UInt64(count))
            try handle.write(contentsOf: bytes)
            sourceOffset += UInt64(length)
        }
        try handle.truncate(atOffset: fileSize - UInt64(count))
    }

    private static func writeLittleEndian(_ value: UInt64, at offset: UInt64, in handle: FileHandle) throws {
        var littleEndianValue = value.littleEndian
        let data = withUnsafeBytes(of: &littleEndianValue) { Data($0) }
        try handle.seek(toOffset: offset)
        try handle.write(contentsOf: data)
    }

    private static func isKnownChunk(_ id: String) -> Bool {
        ["axml", "chna", "dbmd", "data", "fmt ", "JUNK", "junk", "bext", "iXML", "ds64", "fact", "LIST"].contains(id)
    }

    private static func littleEndian16(_ data: Data, at offset: Int) -> UInt16 {
        UInt16(data[offset]) | UInt16(data[offset + 1]) << 8
    }

    private static func littleEndian32(_ data: Data, at offset: Int) -> UInt32 {
        UInt32(data[offset]) | UInt32(data[offset + 1]) << 8
            | UInt32(data[offset + 2]) << 16 | UInt32(data[offset + 3]) << 24
    }

    private static func littleEndian64(_ data: Data, at offset: Int) -> UInt64 {
        UInt64(littleEndian32(data, at: offset)) | UInt64(littleEndian32(data, at: offset + 4)) << 32
    }
}
