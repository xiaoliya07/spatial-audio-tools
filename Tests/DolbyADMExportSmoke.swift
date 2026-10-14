import AppKit
import AVFoundation
import Foundation

@main struct DolbyADMExportSmoke {
    static func check(_ condition: Bool, _ message: String) throws {
        if !condition { throw NSError(domain: "DolbyADMExportSmoke", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
    }
    @MainActor static func run() async throws {
        let input = URL(fileURLWithPath: CommandLine.arguments[1])
        let folder = URL(fileURLWithPath: CommandLine.arguments[2])
        let model = ConversionModel()
        try check(!RenderEngine.speakerEngines.contains(.dolbyJOC) && RenderEngine.admEngines.contains(.dolbyJOC), "Engine families")
        model.loadInput(input)
        let deadline = Date().addingTimeInterval(60)
        while model.isFilteringInputs || model.isBusy {
            if Date() > deadline { throw CocoaError(.fileReadUnknown) }
            try await Task.sleep(for: .milliseconds(25))
        }
        try check(model.hasInput && model.queueItems.count == 1, "Input: \(model.status)")
        model.setOutputMode(.admBWFAtmos)
        model.engine = .dolbyJOC
        model.setOutputMode(.admBWFAtmos)
        try check(model.engine == .dolbyJOC && model.canProduceAdmBWF, "Dolby selection or bundled executable")
        model.dolbyResearchCompatibility = true
        model.synchronizeEngineLayout()
        model.chooseOutputFolder(folder)
        try check(model.canRender, model.blockReason ?? model.status)
        model.requestRender()
        var reachedProgress = false
        while model.canCancelRender {
            if Date() > deadline { model.cancel(); throw CocoaError(.fileWriteUnknown) }
            reachedProgress = reachedProgress || model.progress > 0
            try await Task.sleep(for: .milliseconds(20))
        }
        try model.outputLog.write(to: folder.appendingPathComponent("export.log"), atomically: true, encoding: .utf8)
        try check(model.phase == .finished, "Export: \(model.phase) \(model.outputLog)")
        let output = model.outputURL!
        try check(output.lastPathComponent.hasSuffix("_Dolby_ADM.wav"), "Output naming")
        guard let adm = try ADMBWFInput(url: output) else { throw CocoaError(.fileReadCorruptFile) }
        let file = try AVAudioFile(forReading: output)
        let pcmDuration = Double(file.length) / file.fileFormat.sampleRate
        try check(file.fileFormat.channelCount == 16 && abs(pcmDuration - model.durationSeconds) < 0.1,
                  "PCM channels/duration: \(file.fileFormat.channelCount), PCM \(pcmDuration), input \(model.durationSeconds)")
        var objectCount = 0, audioBytes = 0, peak: Float = 0
        try adm.load(cancelled: { false }, commit: { timeline, _ in
            objectCount = timeline.tracks.count
            precondition(!timeline.tracks.isEmpty && abs(timeline.availableUntil - pcmDuration) < 0.00003)
        }, append: { data in
            audioBytes += data.count
            data.withUnsafeBytes { bytes in
                for offset in stride(from: 16, to: data.count, by: 4) {
                    let sample = bytes.loadUnaligned(fromByteOffset: offset, as: Float.self)
                    peak = max(peak, abs(sample))
                }
            }
        })
        try check(objectCount == 15 && audioBytes > 0 && peak > 0.000001 && reachedProgress,
                  "Readback: \(objectCount) objects / \(audioBytes) PCM bytes / peak=\(peak) / progress=\(reachedProgress)")
        let leftovers = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        try check(!leftovers.contains { $0.pathExtension == "json" || $0.lastPathComponent.contains(".rendering") }, "Staged output/report leak")
        model.setOutputMode(.speakerLayout)
        try check(model.engine == .dolbyReferencePlayer, "Speaker mode fallback selection")
        print("PASS ConversionModel Dolby ADM export: 15 moving objects + LFE, matching PCM timeline, progress, transactional save, sidecar cleanup, mode selection")
    }

    static func main() {
        NSApplication.shared.setActivationPolicy(.prohibited)
        Task { @MainActor in
            do { try await run(); exit(0) }
            catch { print("FAIL Dolby ADM export: \(error)"); exit(1) }
        }
        NSApplication.shared.run()
    }
}
