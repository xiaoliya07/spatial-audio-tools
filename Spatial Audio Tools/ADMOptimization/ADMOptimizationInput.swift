import AppKit
import Foundation
import SwiftUI

struct ADMOptimizationInput: Identifiable, Equatable {
    enum Kind: String {
        case unknown = "待识别"
        case adm = "ADM BWF"
        case joc = "E-AC-3 JOC"
        case ac4 = "AC-4 A-JOC"
        var route: String {
            switch self {
            case .unknown: "等待检查文件类型"
            case .adm: "ADM BWF · 检查后直接处理"
            case .joc: "Atmos 音频 · Dolby JOC 兼容模式解码"
            case .ac4: "Atmos 音频 · Dolby A-JOC 解码"
            }
        }
    }
    enum State: String {
        case waiting = "待准备", checking = "识别中", decoding = "解码中"
        case ready = "已就绪", failed = "准备失败", cancelled = "已取消"
        var active: Bool { self == .checking || self == .decoding }
    }
    let id = UUID()
    let url: URL
    var kind: Kind = .unknown
    var state: State = .waiting
    var progress: Double?
    var message = ""
    var diagnostics = ""
    var preparedURL: URL?
    var cacheDirectory: URL?
}

@MainActor
extension RecoverySession {
    var selectedInput: ADMOptimizationInput? { inputs.first { $0.id == selectedInputID } }
    var inputTitle: String { selectedInput?.url.lastPathComponent ?? source?.lastPathComponent ?? "" }
    var canPrepareInputs: Bool { !working && inputs.contains { $0.preparedURL == nil } }
    var hasSelectedInput: Bool { selectedInput != nil }

    func addInputs(_ urls: [URL]) {
        guard !working else { return }
        var known = Set(inputs.map { $0.url.standardizedFileURL.resolvingSymlinksInPath() })
        let additions = urls.filter { $0.isFileURL && known.insert($0.standardizedFileURL.resolvingSymlinksInPath()).inserted }
            .map { ADMOptimizationInput(url: $0) }
        guard !additions.isEmpty else { return }
        inputs.append(contentsOf: additions)
        selectInput(additions[0].id)
        page = .input
    }

    func selectInput(_ id: UUID) {
        guard !working, inputs.contains(where: { $0.id == id }) else { return }
        guard selectedInputID != id else { return }
        selectedInputID = id
        clearActiveInput()
        if let prepared = selectedInput?.preparedURL {
            source = prepared
            inspect()
        }
    }

    func removeInput(_ id: UUID) {
        guard !working, let item = inputs.first(where: { $0.id == id }) else { return }
        if let cache = item.cacheDirectory { try? FileManager.default.removeItem(at: cache) }
        inputs.removeAll { $0.id == id }
        if selectedInputID == id {
            selectedInputID = nil
            clearActiveInput()
            if let next = inputs.first { selectInput(next.id) }
        }
    }

    func clearInputs() {
        guard !working else { return }
        inputs.removeAll()
        selectedInputID = nil
        clearActiveInput()
        try? FileManager.default.removeItem(at: inputCache)
    }

    private func clearActiveInput() {
        stopAudio()
        source = nil
        inspection = nil
        selectedTarget = nil
        metadata = nil
        organization = nil
        error = nil
        details = ""
        resetReview()
    }

    /// Each file uses its own decoder and transaction directory, allowing a mixed list.
    func prepareInputs(all: Bool = false, advance: Bool = true) {
        guard !working, let selectedID = selectedInputID else { return }
        let ids = all ? inputs.filter { $0.preparedURL == nil }.map(\.id) : [selectedID]
        preparingInputs = true
        working = true
        error = nil
        details = ""
        stage = "正在准备输入"
        inputPreparationTask = Task { [weak self] in
            guard let self else { return }
            var failures = 0
            for (offset, id) in ids.enumerated() {
                if Task.isCancelled { break }
                guard let item = inputs.first(where: { $0.id == id }), item.preparedURL == nil else { continue }
                updateInput(id) { $0.state = .checking; $0.message = "正在读取文件与音轨"; $0.diagnostics = ""; $0.progress = nil }
                stage = "准备 \(offset + 1)/\(ids.count) · \(item.url.lastPathComponent)"
                do {
                    let prepared = try await prepareInput(item)
                    try Task.checkCancellation()
                    updateInput(id) { $0.preparedURL = prepared; $0.state = .ready; $0.progress = nil; $0.message = "可进入下一步" }
                } catch is CancellationError {
                    updateInput(id) { $0.state = .cancelled; $0.progress = nil; $0.message = "准备已停止，可重试" }
                } catch {
                    failures += 1
                    updateInput(id) { $0.state = .failed; $0.progress = nil; $0.message = error.localizedDescription }
                }
                inputDecoder = nil
            }
            let stopped = Task.isCancelled
            inputDecoder = nil
            inputPreparationTask = nil
            preparingInputs = false
            working = false
            stage = nil
            if stopped { return }
            if let selected = selectedInput, let prepared = selected.preparedURL {
                if source != prepared {
                    source = prepared
                    selectedTarget = nil
                    metadata = nil
                    organization = nil
                    resetReview()
                }
                inspect(advanceWhenReady: advance)
            } else if let selected = selectedInput, selected.state == .failed {
                error = selected.message
                details = selected.diagnostics
            } else if failures > 0 {
                error = "\(failures) 个文件准备失败，请查看列表中的原因。"
            }
        }
    }

    private func prepareInput(_ item: ADMOptimizationInput) async throws -> URL {
        let url = item.url
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), !isDirectory.boolValue else {
            throw inputFailure("文件不存在或不是音频文件。")
        }
        let isADM = try await Task.detached(priority: .userInitiated) {
            guard ["wav", "bwf", "bw64", "rf64"].contains(url.pathExtension.lowercased()) else { return false }
            return try ADMBWFInput(url: url) != nil
        }.value
        try Task.checkCancellation()
        if isADM {
            updateInput(item.id) { $0.kind = .adm }
            return url
        }
        if ["wav", "bwf", "bw64", "rf64"].contains(url.pathExtension.lowercased()) {
            throw inputFailure("此 WAV 未包含 ADM 元数据。请导入 ADM BWF 或 Dolby Atmos E-AC-3 JOC / AC-4 A-JOC。")
        }
        let decoder = ConversionModel()
        inputDecoder = decoder
        decoder.outputMultichannel = false
        decoder.outputMonoFiles = false
        decoder.outputADM = true
        decoder.outputMode = .admBWFAtmos
        decoder.admEngine = .dolbyJOC
        decoder.engine = .dolbyJOC
        decoder.dolbyResearchCompatibility = true
        decoder.addInputURLs([url], selectingFirst: true)
        while decoder.isFilteringInputs || decoder.isBusy {
            try await Task.sleep(for: .milliseconds(100))
        }
        try Task.checkCancellation()
        guard let inspected = decoder.queueItems.first else { throw inputFailure("未找到可读取的音轨。") }
        if let level = inspected.ac4MinimalCompatibilityLevel {
            guard level == 3 || level == 4 else {
                throw inputFailure("此 AC-4 为 \(level == 0 ? "IMS" : "声道型")，不能通过 Dolby A-JOC 生成 ADM。请使用 AC-4 A-JOC L3/L4。")
            }
            updateInput(item.id) { $0.kind = .ac4 }
            decoder.admEngine = .dolbyAC4
            decoder.engine = .dolbyAC4
        } else {
            guard inspected.audioTracks.first?.codec == "E-AC-3 JOC", inspected.preferredTrack == 0 else {
                throw inputFailure("检测到 \(inspected.codec)。需要音轨 1 为 E-AC-3 JOC，或输入 AC-4 A-JOC / ADM BWF。")
            }
            updateInput(item.id) { $0.kind = .joc }
        }
        if let reason = inspected.skipReason { throw inputFailure(reason) }
        let directory = inputCache.appendingPathComponent(item.id.uuidString, isDirectory: true)
        try? FileManager.default.removeItem(at: directory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        updateInput(item.id) { $0.cacheDirectory = directory }
        var succeeded = false
        defer { if !succeeded { try? FileManager.default.removeItem(at: directory) } }
        decoder.chooseOutputFolder(directory)
        guard decoder.canRender else { throw inputFailure(decoder.blockReason ?? "无法启动 Dolby Atmos 解码。") }
        updateInput(item.id) { $0.state = .decoding; $0.message = "正在解码为 ADM BWF" }
        decoder.requestRender()
        while decoder.isBusy || decoder.canCancelRender {
            updateInput(item.id) {
                $0.message = decoder.status
                $0.progress = decoder.progressIsDeterminate ? min(1, max(0, decoder.progress)) : nil
            }
            try await Task.sleep(for: .milliseconds(150))
        }
        try Task.checkCancellation()
        guard decoder.phase == .finished, decoder.completedTaskCount == 1,
              let output = decoder.plannedExportURLs(for: url).first(where: { $0.pathExtension == "wav" }),
              ADMBWFInput.containsADM(output) else {
            updateInput(item.id) { $0.diagnostics = decoder.outputLog }
            throw inputFailure(decoder.status.isEmpty ? "Dolby Atmos 解码未生成有效 ADM。" : decoder.status)
        }
        succeeded = true
        return output
    }

    private func updateInput(_ id: UUID, _ update: (inout ADMOptimizationInput) -> Void) {
        guard let index = inputs.firstIndex(where: { $0.id == id }) else { return }
        update(&inputs[index])
    }

    func markInputInspectionFailure(_ message: String) {
        guard let id = selectedInputID, selectedInput?.preparedURL == source else { return }
        updateInput(id) { $0.state = .failed; $0.message = message; $0.preparedURL = nil }
    }

    private func inputFailure(_ message: String) -> Error {
        NSError(domain: "ADMOptimizationInput", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
}
