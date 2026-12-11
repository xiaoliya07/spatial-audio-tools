import Foundation
import Combine
import AVFoundation

@MainActor
final class SpecAC4Session: ObservableObject {
    enum OutputFormat: String, CaseIterable, Identifiable {
        case pcm, adm

        var id: Self { self }
        var label: String {
            switch self {
            case .pcm: "PCM WAV · Float32"
            case .adm: "ADM WAV · 24 位"
            }
        }
        var suffix: String { self == .pcm ? "PCM" : "ADM" }
    }

    struct Presentation: Decodable, Identifiable {
        let index: Int
        let language: String?
        let name: String?
        let mdCompat: Int?
        let preVirtualized: Bool?
        let selectable: Bool
        let hasCore: Bool?
        let members: [Member]?

        struct Member: Decodable {
            let substream: Int?
            let role: String?
            let group: Int?
            let channels: [String]?
        }

        var id: Int { index }
        var details: String {
            let type: String? = switch mdCompat {
            case 0 where preVirtualized == true: "IMS"
            case 1, 2: "声道型"
            case 3: "L3"
            case 4: "L4"
            default: nil
            }
            return [language, name, type].compactMap { $0 }.filter { !$0.isEmpty }
                .joined(separator: " · ")
        }
        var label: String { details.isEmpty ? "形式 \(index)" : "形式 \(index) · \(details)" }
    }

    struct ObjectReference: Decodable, Identifiable {
        let layer: String
        let substream: Int
        let signal: Int
        let references: [Reference]
        struct Reference: Decodable {
            let presentation: Int
            let name: String
            let group: Int?
        }
        var id: String { "\(layer)-\(substream)-\(signal)" }
    }

    private struct Catalogue: Decodable {
        let presentations: [Presentation]
        let defaultPresentation: Int?
        let container: Container?

        struct Container: Decodable {
            let mp4: MP4?
        }
        struct MP4: Decodable {
            let edits: Int
        }
    }

    private struct Output: Decodable {
        let channels: Int
        let channelLayout: String?
        let sampleRate: Int
        let frames: Int
        let layer: String?
        let objects: [ObjectTrack]?
    }

    struct ObjectTrack: Decodable, Identifiable {
        let name: String
        let substream: Int
        let signal: Int
        var id: String { name }
    }

    @Published private(set) var source: URL?
    @Published private(set) var presentations: [Presentation] = []
    @Published var presentationIndex: Int?
    @Published var coreLayer = false
    @Published var format: OutputFormat = .pcm
    @Published var headroom = 0.0
    @Published var normalizeLevel = false
    @Published private(set) var status: String?
    @Published private(set) var error: String?
    @Published private(set) var output: URL?
    @Published private(set) var hasMP4Edits = false
    @Published private(set) var busy = false
    @Published private(set) var sharedObjects: [ObjectReference] = []
    @Published private(set) var batchDirectory: URL?
    @Published private(set) var batchFailures: [String] = []

    let outputLog = DecoderOutputLog()
    private var process: Process?
    private var cancelled = false

    var runtimeIssue: String? {
        guard #available(macOS 26, *) else { return "Dolby AC-4 需要 macOS 26 或更新版本。" }
        guard let resources = Bundle.main.resourceURL,
              FileManager.default.isExecutableFile(atPath: resources.appendingPathComponent("SpecAC4/forge").path),
              FileManager.default.isExecutableFile(atPath: resources.appendingPathComponent("ADMOptimizer/run-python").path) else {
            return "当前 App 未包含 Dolby AC-4 解码运行时。"
        }
        return nil
    }

    var canExport: Bool { !busy && source != nil && presentationIndex != nil }
    var selectedHasCore: Bool { presentations.contains { $0.index == presentationIndex && $0.hasCore == true } }

    func inspect(_ url: URL) {
        guard !busy else { return }
        source = url
        presentations = []
        presentationIndex = nil
        coreLayer = false
        output = nil
        batchDirectory = nil
        batchFailures = []
        sharedObjects = []
        hasMP4Edits = false
        perform("正在扫描 AC-4 形式…") {
            let catalogue = try await self.run(["presentations", url.path], as: Catalogue.self)
            self.presentations = catalogue.presentations.filter(\.selectable)
            self.presentationIndex = self.presentations.first { $0.index == catalogue.defaultPresentation }?.index
                ?? self.presentations.first?.index
            self.hasMP4Edits = (catalogue.container?.mp4?.edits ?? 0) > 0
            self.status = self.presentations.isEmpty ? "此文件没有可解码的 AC-4 形式。" : nil
        }
    }

    func export(to destination: URL) {
        guard canExport, let source, let presentationIndex else { return }
        guard !FileManager.default.fileExists(atPath: destination.path) else {
            error = "输出文件已存在，请使用其他文件名。"
            return
        }
        output = nil
        var args = ["decode", source.path, destination.path, "--presentation", String(presentationIndex),
                    "--format", format.rawValue, "--layer", coreLayer && selectedHasCore ? "core" : "full"]
        if normalizeLevel { args.append("--output-level=-31") }
        if format == .adm && headroom > 0 { args += ["--adm-headroom-db", String(headroom)] }
        perform("正在解码 \(format.suffix)…") {
            let result = try await self.run(args, as: Output.self)
            self.output = destination
            let audio = result.channelLayout.map { "\($0)（\(result.channels) 声道）" } ?? "\(result.channels) 声道"
            self.status = "已导出 \(audio) · \(result.sampleRate) Hz · \(result.frames) 个采样帧"
        }
    }

    func exportAll(to directory: URL) {
        guard canExport, let source else { return }
        output = nil
        batchDirectory = nil
        batchFailures = []
        sharedObjects = []
        let folderName = "\(source.deletingPathExtension().lastPathComponent)_DolbyAC4_All"
        var destination = directory.appendingPathComponent(folderName, isDirectory: true)
        var serial = 2
        while FileManager.default.fileExists(atPath: destination.path) {
            destination = directory.appendingPathComponent("\(folderName)_\(serial)", isDirectory: true)
            serial += 1
        }
        var args = ["decode-all", source.path, destination.path, "--format", "both",
                    "--adm-headroom-db", String(headroom)]
        if normalizeLevel { args.append("--output-level=-31") }
        perform("正在导出所有可解码形式和基础层…") {
            defer {
                if FileManager.default.fileExists(atPath: destination.path) { self.batchDirectory = destination }
            }
            let result = try await self.run(args, as: BatchOutput.self)
            self.sharedObjects = result.sharedObjects
            self.batchFailures = result.failures.map {
                "P\($0.presentation) · \($0.layer == "core" ? "基础层" : "完整层") · \($0.format.uppercased()) · \($0.error)"
            }
            self.status = "已导出 \(result.outputs.count) 个文件，失败 \(result.failures.count) 个"
        }
    }

    private struct BatchOutput: Decodable {
        let outputs: [Output]
        let failures: [Failure]
        let sharedObjects: [ObjectReference]
        struct Failure: Decodable { let presentation: Int; let layer: String; let format: String; let error: String }
    }

    func cancel() {
        guard busy else { return }
        cancelled = true
        if process?.isRunning == true { process?.terminate() }
    }

    private func perform(_ message: String, operation: @escaping @MainActor () async throws -> Void) {
        error = nil
        status = message
        outputLog.append(message, module: "AC-4 解码 · \(source?.lastPathComponent ?? "未选择文件")")
        busy = true
        cancelled = false
        Task {
            defer { busy = false; process = nil }
            do {
                try await operation()
                outputLog.append(status ?? "操作完成", module: "AC-4 解码")
            } catch is CancellationError {
                status = "已取消"
                outputLog.append("操作取消", module: "AC-4 解码", level: .warning)
            } catch {
                status = nil
                self.error = error.localizedDescription
                outputLog.append(error.localizedDescription, module: "AC-4 解码", level: .error)
            }
        }
    }

    private func run<T: Decodable>(_ args: [String], as type: T.Type) async throws -> T {
        if cancelled { throw CancellationError() }
        if let runtimeIssue { throw DecoderError(message: runtimeIssue) }
        guard let resources = Bundle.main.resourceURL else { throw CocoaError(.fileNoSuchFile) }
        let runtime = resources.appendingPathComponent("SpecAC4")
        let task = Process()
        task.executableURL = resources.appendingPathComponent("ADMOptimizer/run-python")
        task.arguments = [runtime.appendingPathComponent("specac4.py").path] + args
        var environment = ProcessInfo.processInfo.environment
        environment["SPECAC4_FORGE"] = runtime.appendingPathComponent("forge").path
        if args.first == "decode" || args.first == "decode-all" {
            environment["SPECAC4_APP_VERSION"] = ADMExportMetadata.applicationVersion
            let source = URL(fileURLWithPath: args[1])
            environment["SPECAC4_VIDEO_FPS"] = String(await ADMExportMetadata.videoFrameRate(at: source))
        }
        if cancelled { throw CancellationError() }
        task.environment = environment

        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("SpecAC4-\(UUID())")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let stdout = scratch.appendingPathComponent("result.json")
        let stderr = scratch.appendingPathComponent("error.log")
        try Data().write(to: stdout)
        try Data().write(to: stderr)
        let resultHandle = try FileHandle(forWritingTo: stdout)
        defer { try? resultHandle.close() }
        let errorHandle = try FileHandle(forWritingTo: stderr)
        defer { try? errorHandle.close() }
        task.standardOutput = resultHandle
        task.standardError = errorHandle
        process = task
        outputLog.append("启动 Forge · \(args.joined(separator: " "))", module: "AC-4 解码", level: .debug)
        let code: Int32 = try await withCheckedThrowingContinuation { continuation in
            task.terminationHandler = { completed in continuation.resume(returning: completed.terminationStatus) }
            do { try task.run() }
            catch { continuation.resume(throwing: error) }
        }
        let details = (try? String(contentsOf: stderr, encoding: .utf8)) ?? ""
        outputLog.append(details, module: "AC-4 解码", level: code == 0 ? .debug : .error)
        outputLog.append("进程退出，退出码 \(code)", module: "AC-4 解码", level: cancelled ? .warning : code == 0 ? .info : .error)
        if cancelled && code != 0 { throw CancellationError() }
        guard code == 0 else {
            let detail = (try? String(contentsOf: stderr, encoding: .utf8)) ?? ""
            let lastLine = detail.split(whereSeparator: \.isNewline).last.map(String.init)
            throw DecoderError(message: lastLine ?? "Dolby AC-4 解码失败（\(code)）。")
        }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(type, from: Data(contentsOf: stdout))
    }

    private struct DecoderError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }
}
