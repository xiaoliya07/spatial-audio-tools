import AppKit
import Combine
import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

struct InputInspection: Decodable {
    let elements, beds, channels, rate, frames: Int
    let bits: Int?
    let hasADM: Bool
    let blockers: [String]
}

struct RecoveryObject: Decodable, Identifiable {
    let id, admID, kind: String
    let channel: Int
    let carriers: [String]
    let confidence, evidence, stem: String?
    let spanTimes, held, unknown, path: [[Double]]
    let playbackTimes: [[Double]]?
    let spanCarriers: [String]

    var title: String {
        kind == "residual" ? "残差 · \(carriers.first?.replacingOccurrences(of: "element_", with: "E") ?? "")" : admID
    }

    var type: String {
        switch kind {
        case "dynamic": "动态"
        case "static": "静态"
        default: "残差"
        }
    }

    var tint: Color {
        switch kind {
        case "dynamic": .cyan
        case "static": .mint
        default: .orange
        }
    }

    func coordinate(at time: Double) -> [Double]? {
        guard !unknown.contains(where: { $0[0] <= time && time < $0[1] }) else { return nil }
        var lo = 0
        var hi = path.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if path[mid][0] <= time { lo = mid + 1 } else { hi = mid }
        }
        return lo > 0 ? Array(path[lo - 1].dropFirst()) : nil
    }
}

struct RecoveryReview: Decodable {
    let source: String?
    let folder, audio, container: String
    let frames, rate, channels, beds, bits, clipped: Int
    let valid: Bool
    let errors: [String]
    let objects: [RecoveryObject]
    let exportMode: RecoveryExportMode?
    let objectLimit: Int?
    let mergedStaticTracks: Int?
    let nearbyStaticSpans: Int?
    let bridgedStaticGaps: Int?
    var duration: Double { Double(frames) / Double(rate) }
    var exportReady: Bool { valid && clipped == 0 }
}

struct ADMOrganizationResult: Decodable {
    let source, output: String
    let inputObjectCount, outputObjectCount: Int
    let skippedPositionCount: Int?
    let mergedPositionGroups: [PositionGroup]
    let dynamicObjectsPreserved, unclassifiedObjects: [String]

    struct PositionGroup: Decodable {
        let position: [Double]
        let objects: [String]
        let pairSide: String?

        enum CodingKeys: String, CodingKey {
            case position, objects
            case pairSide = "pair_side"
        }
    }

    var pairedPositionCount: Int {
        mergedPositionGroups.filter { $0.pairSide == "left" }.count
    }

    enum CodingKeys: String, CodingKey {
        case source, output
        case inputObjectCount = "input_object_count"
        case outputObjectCount = "output_object_count"
        case skippedPositionCount = "skipped_position_count"
        case mergedPositionGroups = "merged_position_groups"
        case dynamicObjectsPreserved = "dynamic_objects_preserved"
        case unclassifiedObjects = "unclassified_objects"
    }
}

enum RecoveryExportMode: String, CaseIterable, Identifiable, Decodable {
    case detailed, integrated, compact
    var id: Self { self }
    var title: String {
        switch self {
        case .detailed: "精细 ADM"
        case .integrated: "整合 ADM"
        case .compact: "最多 50 对象"
        }
    }

    var detail: String {
        switch self {
        case .detailed: "保留更多独立声音对象，适合之后逐条编辑；最终对象数会较多。"
        case .integrated: "合并相邻、位置接近的声音片段；对象数量不设 50 条上限。"
        case .compact: "推荐大多数人使用：合并相近片段，并将对象与残差总数限制在 50 条以内。"
        }
    }
}

struct ReferenceCheck: Decodable {
    let delayFrames, strongWindows, masterObjects: Int
    let strongMasterCoverageByKind: [String: Int]
    var hits: Int { strongMasterCoverageByKind.values.reduce(0, +) }
}

enum RecoveryPage: String, CaseIterable, Identifiable {
    case input = "导入素材"
    case target = "选择目标"
    case organize = "整理 ADM"
    case recovery = "恢复与复核"
    case export = "导出 ADM"
    var id: Self { self }
    var icon: String {
        switch self {
        case .input: "waveform"
        case .target: "arrow.right.circle"
        case .organize: "scope"
        case .recovery: "point.3.connected.trianglepath.dotted"
        case .export: "square.and.arrow.up"
        }
    }
}

enum ProcessingTarget: Hashable {
    case organize
    case separate
}

@MainActor
final class RecoverySession: ObservableObject {
    @AppStorage("admOptimizationEngineRoot") var engineRoot = ""
    @AppStorage("admOptimizationPython") var pythonPath = ""
    @AppStorage("admOptimizationOutput") var outputPath = "~/Documents/ADM 优化"

    @Published var page: RecoveryPage? = .input
    @Published var selectedTarget: ProcessingTarget?
    @Published var exportMode: RecoveryExportMode = .detailed
    @Published var source: URL?
    @Published var metadata: URL?
    @Published var master: URL?
    @Published var inspection: InputInspection?
    @Published var organization: ADMOrganizationResult?
    @Published var review: RecoveryReview?
    @Published var reference: ReferenceCheck?
    @Published var stage: LocalizedStringKey?
    @Published var progress: Double?
    @Published var activityDetail: LocalizedStringKey?
    @Published var completionMessage: String?
    @Published var working = false
    @Published var error: String?
    @Published var details = ""
    @Published var exported: URL?
    @Published var selection: String?
    @Published var time = 0.0
    @Published var playing = false
    @Published var auditionError: String?
    @Published var inputs: [ADMOptimizationInput] = []
    @Published var selectedInputID: UUID?
    @Published var preparingInputs = false
    var inputPreparationTask: Task<Void, Never>?
    var inputDecoder: ConversionModel?
    let inputCache = FileManager.default.temporaryDirectory
        .appendingPathComponent("ADMOptimization-\(UUID().uuidString)", isDirectory: true)

    private var process: Process?
    private var stageTimer: Timer?
    private var player: AVAudioPlayer?
    private var audioTimer: Timer?
    private var cancelled = false

    var canCancel: Bool { preparingInputs || (process != nil && !cancelled) }
    var ready: Bool { source != nil && inspection?.hasADM == true && inspection?.blockers.isEmpty == true && !working }
    var canOrganize: Bool { source != nil && inspection?.hasADM == true && !working }
    var canCompare: Bool { source != nil && master != nil && review != nil && !working }
    var currentObject: RecoveryObject? { review?.objects.first { $0.id == selection } }

    func canVisit(_ page: RecoveryPage) -> Bool {
        switch page {
        case .input: true
        case .target: source != nil && inspection?.hasADM == true && !working
        case .organize: source != nil && selectedTarget == .organize
        case .recovery: selectedTarget == .separate
        case .export: selectedTarget == .separate && review != nil
        }
    }

    var root: URL {
        if !engineRoot.isEmpty { return expanded(engineRoot) }
        return ADMOptimizationRuntime.root
    }

    func chooseSource() {
        guard !working else { return }
        let panel = NSOpenPanel()
        panel.title = "选择 Dolby Atmos 音频或 ADM BWF 文件"
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        // Raw AC-4 / BWF extensions are not registered on every Mac. Validate actual contents after import.
        panel.allowedContentTypes = [.data]
        if panel.runModal() == .OK { addInputs(panel.urls) }
    }

    func organizeADM(deleteOriginal: Bool) {
        guard !working, let source else {
            error = "请先在“导入素材”中选择需要整理的 ADM BWF。"
            return
        }
        guard inspection?.hasADM == true else {
            error = "当前素材没有检测到嵌入 ADM。请导入 ADM BWF 后再整理。"
            return
        }
        let original = selectedInput?.url ?? source
        let parent = original.deletingLastPathComponent()
        let stem = original.deletingPathExtension().lastPathComponent
        var destination = parent.appendingPathComponent(stem + " · ADM 整理后.wav")
        while FileManager.default.fileExists(atPath: destination.path) {
            destination = parent.appendingPathComponent(stem + " · ADM 整理后 · " + UUID().uuidString.prefix(8) + ".wav")
        }
        organization = nil
        run(["organize", source.path, "--output", destination.path], status: "正在锁定静态 Object 坐标") { [weak self] (result: ADMOrganizationResult) in
            guard let self else { return }
            self.organization = result
            self.completionMessage = "整理完成，ADM 已保存并通过校验"
            if deleteOriginal {
                do { try FileManager.default.trashItem(at: source, resultingItemURL: nil) }
                catch { self.error = "导出成功，但原文件未能移到废纸篓。"; self.details = error.localizedDescription }
            }
        }
    }

    func setSource(_ url: URL) {
        addInputs([url])
    }

    func chooseMetadata() {
        if let url = pick(title: "选择位置或关联 JSON", type: .json) {
            metadata = url
            resetReview()
            inspect()
        }
    }

    func clearMetadata() {
        metadata = nil
        resetReview()
        inspect()
    }

    func chooseMaster() {
        guard !working, let url = pick(title: "选择原始 ADM BWF", type: .wav) else { return }
        guard !isSameFile(url, source), !isSameFile(url, review.map { URL(fileURLWithPath: $0.audio) }) else {
            error = "请选择原始 ADM BWF 作为母版。"
            return
        }
        master = url
        reference = nil
        error = nil
    }

    func clearMaster() {
        master = nil
        reference = nil
    }

    func prepareRecovery() {
        guard !working else { return }
        selectedTarget = .separate
        exportMode = .detailed
        resetReview()
        page = .recovery
    }

    func chooseTarget(_ target: ProcessingTarget) {
        guard !working else { return }
        selectedTarget = target
        switch target {
        case .organize:
            resetReview()
            page = .organize
        case .separate: prepareRecovery()
        }
    }

    func chooseOutputFolder() {
        if let folder = pick(title: "选择工作文件夹", type: nil, folder: true) { outputPath = folder.path }
    }

    func inspect(advanceWhenReady: Bool = false) {
        guard !working, let source else { return }
        inspection = nil
        let arguments = ["inspect", source.path] + (metadata.map { ["--metadata", $0.path] } ?? [])
        run(arguments, status: "正在读取音频和 ADM 映射") { [weak self] (info: InputInspection) in
            guard let self else { return }
            self.inspection = info
            if advanceWhenReady && info.hasADM { self.page = .target }
            if !info.hasADM {
                let message = "输入未包含有效 ADM，请检查源文件或解码结果。"
                self.error = message
                self.markInputInspectionFailure(message)
            }
        }
    }

    func recover() {
        guard ready, let source else { return }
        let parent = (selectedInput?.url ?? source).deletingLastPathComponent()
        let stem = source.deletingPathExtension().lastPathComponent.prefix(80)
        let label = exportMode == .detailed ? "" : " · \(exportMode.title)"
        let folder = parent.appendingPathComponent("\(stem)\(label) · \(UUID().uuidString.prefix(8))", isDirectory: true)
        resetReview()
        selectedTarget = .separate
        page = .recovery
        let arguments = ["recover", source.path, "--output", folder.path, "--export-mode", exportMode.rawValue]
            + (metadata.map { ["--metadata", $0.path] } ?? [])
        run(arguments, status: "正在启动恢复引擎") { [weak self] (report: RecoveryReview) in
            self?.load(report)
        }
    }

    func openRun() {
        guard !working, let folder = pick(title: "打开 JOTR 恢复结果文件夹", type: nil, folder: true) else { return }
        openRun(folder)
    }

    func openRun(_ folder: URL) {
        run(["review", folder.path], status: "正在加载恢复结果") { [weak self] (report: RecoveryReview) in
            guard let self else { return }
            self.resetReview()
            self.selectedInputID = nil
            self.source = report.source.map { URL(fileURLWithPath: $0) }
            self.inspection = nil
            self.metadata = nil
            if let source = self.source, self.isSameFile(source, self.master) { self.clearMaster() }
            self.load(report)
        }
    }

    func compare() {
        guard canCompare, let source, let master, let review else { return }
        reference = nil
        run(["compare", source.path, "--master", master.path, "--output", review.folder],
            status: "正在对齐并对照原始母版") { [weak self] (result: ReferenceCheck) in
            self?.reference = result
        }
    }

    func cancel() {
        if preparingInputs {
            inputPreparationTask?.cancel()
            inputDecoder?.cancel()
            inputDecoder?.clearQueue()
            stage = "正在停止解码"
            return
        }
        guard let process else { return }
        cancelled = true
        stage = "正在停止"
        process.terminate()
    }

    func reveal(_ url: URL) { NSWorkspace.shared.activateFileViewerSelecting([url]) }

    func saveADM() {
        guard !working, let review, review.exportReady else { return }
        let panel = NSSavePanel()
        panel.directoryURL = expanded(outputPath)
        panel.canCreateDirectories = true
        panel.allowedContentTypes = [.wav]
        panel.title = "保存恢复后的 ADM 文件"
        let version = switch review.exportMode {
        case .compact: "50 对象版"
        case .integrated: "整合"
        default: "恢复"
        }
        panel.nameFieldStringValue = (source?.deletingPathExtension().lastPathComponent ?? "JOTR") + " · \(version).adm.wav"
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        let rendered = URL(fileURLWithPath: review.audio)
        guard ![source, master, rendered, metadata].contains(where: { isSameFile(destination, $0) }) else {
            error = "请选择另一个文件名，以保护输入、母版和工作文件。"
            return
        }
        start("正在保存 ADM BWF")
        let rateSource = source ?? master ?? rendered
        Task {
            let result = await Task.detached(priority: .userInitiated) { () -> Result<Void, Error> in
                let temporary = destination.deletingLastPathComponent().appendingPathComponent(".jotr-\(UUID().uuidString).tmp")
                let manager = FileManager.default
                defer { try? manager.removeItem(at: temporary) }
                do {
                    try manager.copyItem(at: rendered, to: temporary)
                    try await ADMExportMetadata.finalize(temporary, source: rateSource)
                    if manager.fileExists(atPath: destination.path) {
                        _ = try manager.replaceItemAt(destination, withItemAt: temporary)
                    } else {
                        try manager.moveItem(at: temporary, to: destination)
                    }
                    return .success(())
                } catch { return .failure(error) }
            }.value
            finish()
            switch result {
            case .success: exported = destination
            case .failure(let failure): error = "保存失败。\(failure.localizedDescription)"
            }
        }
    }

    func select(_ id: String?) {
        stopAudio()
        selection = id
        auditionError = nil
        time = 0
    }

    func seek(_ value: Double) {
        time = value
        player?.currentTime = value
    }

    func audition() {
        guard let object = currentObject, let path = object.stem else { return }
        if playing {
            player?.pause()
            playing = false
            return
        }
        do {
            let audio = try player ?? AVAudioPlayer(contentsOf: URL(fileURLWithPath: path))
            if time >= audio.duration { time = 0 }
            audio.currentTime = time
            guard audio.play() else { throw CocoaError(.fileReadUnknown) }
            player = audio
            playing = true
            audioTimer?.invalidate()
            audioTimer = Timer.scheduledTimer(withTimeInterval: 0.08, repeats: true) { [weak self] _ in
                Task { @MainActor in
                    guard let self, let audio = self.player, self.playing else { return }
                    self.time = audio.isPlaying ? audio.currentTime : audio.duration
                    self.playing = audio.isPlaying
                    if !audio.isPlaying { self.audioTimer?.invalidate() }
                }
            }
        } catch {
            auditionError = "无法试听该对象。\(error.localizedDescription)"
        }
    }

    func stopAudio() {
        player?.stop()
        player = nil
        audioTimer?.invalidate()
        audioTimer = nil
        playing = false
    }

    func resetReview() {
        select(nil)
        review = nil
        reference = nil
        exported = nil
    }

    private func load(_ report: RecoveryReview) {
        review = report
        selectedTarget = .separate
        select(report.objects.first(where: { $0.kind == "dynamic" })?.id ?? report.objects.first?.id)
        page = .recovery
    }

    private func expanded(_ path: String) -> URL {
        URL(fileURLWithPath: NSString(string: path).expandingTildeInPath)
    }

    private func isSameFile(_ first: URL, _ second: URL?) -> Bool {
        guard let second else { return false }
        return first.standardizedFileURL.resolvingSymlinksInPath() == second.standardizedFileURL.resolvingSymlinksInPath()
    }

    private func pick(title: String, type: UTType?, folder: Bool = false) -> URL? {
        let panel = NSOpenPanel()
        panel.title = title
        panel.canChooseDirectories = folder
        panel.canChooseFiles = !folder
        panel.allowsMultipleSelection = false
        if let type { panel.allowedContentTypes = type == .wav
            ? [.wav, UTType(filenameExtension: "bw64") ?? .data, UTType(filenameExtension: "bwf") ?? .data]
            : [type] }
        return panel.runModal() == .OK ? panel.url : nil
    }

    private func start(_ status: String) {
        working = true
        cancelled = false
        error = nil
        details = ""
        stage = LocalizedStringKey(status)
        progress = nil
        activityDetail = nil
        completionMessage = nil
    }

    private func finish() {
        process = nil
        stageTimer?.invalidate()
        stageTimer = nil
        stage = nil
        progress = nil
        working = false
    }

    private func run<T: Decodable>(_ args: [String], status: String, complete: @escaping @MainActor @Sendable (T) -> Void) {
        guard !working else { return }
        let engine = root
        let resolvedPython = NSString(string: pythonPath).expandingTildeInPath
        let binary = resolvedPython.isEmpty ? ADMOptimizationRuntime.executable
            : (resolvedPython.hasPrefix("/") ? URL(fileURLWithPath: resolvedPython) : engine.appendingPathComponent(resolvedPython))
        guard FileManager.default.isExecutableFile(atPath: binary.path),
              FileManager.default.fileExists(atPath: engine.appendingPathComponent("jotr/workbench.py").path) else {
            error = "找不到恢复引擎。请在“ADM 优化”的引擎设置中检查项目目录和 Python 路径。"
            return
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("jotr-\(UUID().uuidString)")
        let stdout = directory.appendingPathComponent("result.json")
        let stderr = directory.appendingPathComponent("engine.log")
        let child = Process()
        do {
            let manager = FileManager.default
            try manager.createDirectory(at: directory, withIntermediateDirectories: true)
            guard manager.createFile(atPath: stdout.path, contents: nil),
                  manager.createFile(atPath: stderr.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
            let out = try FileHandle(forWritingTo: stdout)
            let err = try FileHandle(forWritingTo: stderr)
            defer { try? out.close(); try? err.close() }
            child.executableURL = binary
            child.currentDirectoryURL = engine
            child.arguments = ["-u", "-m", "jotr.workbench"] + args
            child.standardOutput = out
            child.standardError = err
            child.terminationHandler = { [weak self] child in
                let log = (try? String(contentsOf: stderr, encoding: .utf8)) ?? ""
                let data = (try? Data(contentsOf: stdout)) ?? Data()
                try? FileManager.default.removeItem(at: directory)
                let code = child.terminationStatus
                Task { @MainActor in
                    guard let self else { return }
                    let wasCancelled = self.cancelled
                    self.finish()
                    guard !wasCancelled else { return }
                    let decoder = JSONDecoder()
                    decoder.keyDecodingStrategy = T.self == ReferenceCheck.self ? .convertFromSnakeCase : .useDefaultKeys
                    do {
                        guard code == 0 else {
                            self.details = log
                            self.error = log.split(separator: "\n").last.map(String.init) ?? "恢复引擎退出，代码 \(code)"
                            if args.first == "inspect" { self.markInputInspectionFailure(self.error!) }
                            return
                        }
                        complete(try decoder.decode(T.self, from: data))
                    } catch {
                        self.details = error.localizedDescription
                        self.error = "无法读取恢复引擎返回的结果。"
                        if args.first == "inspect" { self.markInputInspectionFailure(self.error!) }
                    }
                }
            }
            start(status)
            try child.run()
            process = child
            stageTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
                Task { @MainActor in
                    guard let self, !self.cancelled, self.process?.isRunning == true else { return }
                    guard let log = try? String(contentsOf: stderr, encoding: .utf8),
                          let line = log.split(separator: "\n").last(where: { $0.hasPrefix("JOTR_STAGE ") }) else { return }
                    let key = String(line.dropFirst(11))
                    let fields = key.split(separator: " ")
                    if fields.count == 3, let completed = Double(fields[1]),
                       let total = Double(fields[2]), total > 0 {
                        self.progress = min(1, completed / total)
                        self.stage = ["scan": "扫描音轨有效信号与位置片段",
                                      "levels": "测量对象峰值与输出增益",
                                      "pcm": "写入整理后的对象音频"][String(fields[0])] ?? LocalizedStringKey(status)
                        self.activityDetail = "当前阶段 · \(Int(completed)) / \(Int(total)) 帧"
                        return
                    }
                    self.activityDetail = nil
                    self.stage = ["read": "读取载体和坐标", "plan": "分析动态轨迹与静态位置",
                                  "merge": "合并同位置音频片段", "stems": "按原始时间写入对象音频",
                                  "write": "写入 ADM BWF 和混合残差",
                                  "cleanup": "清理空白 Object 并重写音轨，请稍候",
                                  "validate": "校验 ADM 结构"][key] ?? LocalizedStringKey(status)
                    self.progress = nil
                }
            }
        } catch {
            try? FileManager.default.removeItem(at: directory)
            finish()
            self.error = "无法启动恢复引擎。\(error.localizedDescription)"
        }
    }
}
