import AppKit
import AVFoundation
import Foundation

@main struct DolbyADMExportSmoke {
    static func check(_ condition: Bool, _ message: String) throws {
        if !condition { throw NSError(domain: "DolbyADMExportSmoke", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
    }
    @MainActor static func run() async throws {
        try pairedSelectionChecks()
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
        let rendererControls = output.deletingPathExtension().appendingPathExtension("oamd-controls.json")
        try check(FileManager.default.fileExists(atPath: rendererControls.path), "Missing OAMD renderer-control sidecar")
        let sidecar = try JSONSerialization.jsonObject(with: Data(contentsOf: rendererControls)) as? [String: Any]
        try check(sidecar?["format"] as? String == "spatial-audio-tools-oamd-renderer-controls-v1"
                  && sidecar?["rendererControlsAppliedToADM"] as? Bool == false
                  && (sidecar?["notice"] as? String)?.contains("standard ADM renderers") == true,
                  "Sidecar does not explain unapplied renderer controls")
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
        try check(leftovers.filter { $0.lastPathComponent.hasSuffix(".oamd-controls.json") }.count == 1
                  && !leftovers.contains { ($0.pathExtension == "json" && !$0.lastPathComponent.hasSuffix(".oamd-controls.json"))
                      || $0.lastPathComponent.contains(".rendering") },
                  "Staged output/report leak: \(leftovers.map(\.lastPathComponent))")
        let originalLogLevel = model.minimumLogLevel
        try check(model.hasOutputLogEntries && !model.outputLog.isEmpty, "Real export logs were not retained")
        model.minimumLogLevel = .error
        try check(model.hasOutputLogEntries, "Filtering must not discard retained logs")
        model.clearOutputLog()
        try check(!model.hasOutputLogEntries && model.outputLog.isEmpty, "Clear did not remove retained logs")
        model.minimumLogLevel = .debug
        try check(model.outputLog.isEmpty, "Changing filter restored cleared logs")
        model.minimumLogLevel = originalLogLevel
        print("PASS shared log panel backing: real export output, filter retention, clear and filter change after clear")
        model.setOutputMode(.speakerLayout)
        try check(model.engine == .dolbyReferencePlayer, "Speaker mode fallback selection")
        print("PASS ConversionModel Dolby ADM export: 15 moving objects + LFE, matching PCM timeline, progress, transactional save, sidecar cleanup, mode selection")
        try await combinedExports(model, input: input, root: folder)
    }

    @MainActor static func pairedSelectionChecks() throws {
        let model = ConversionModel()
        try check(model.outputMultichannel && model.outputADM && model.selectedMonoIndices.count == model.layout.channels,
                  "Export defaults must select every option")
        for layout in RenderLayout.supported + RenderLayout.openJOCSupported {
            model.layout = layout
            let names = Set(layout.exportChannelNames)
            let grouped = layout.exportChannelPairs.flatMap { $0 }
            try check(grouped.count == names.count && Set(grouped) == names, "Pair rows lost or duplicated speakers: \(layout.name)")
            for pair in layout.exportChannelPairs {
                for clicked in pair {
                    model.selectAllMonoChannels(true)
                    model.setMonoChannel(clicked, selected: false)
                    let selected = Set(model.selectedMonoIndices.map { layout.exportChannelNames[$0] })
                    try check(selected == names.subtracting(pair), "Turning off \(clicked) must disable its pair and preserve other speakers")
                    model.setMonoChannel(clicked, selected: true)
                    try check(model.monoChannelSelected(clicked), "Clicked speaker did not turn back on")
                    for other in pair where other != clicked {
                        try check(!model.monoChannelSelected(other), "Re-enabling \(clicked) unexpectedly enabled \(other)")
                        model.setMonoChannel(other, selected: true)
                        model.setMonoChannel(other, selected: false)
                        try check(!model.monoChannelSelected(clicked) && !model.monoChannelSelected(other),
                                  "A restored pair must switch off together from either side")
                    }
                }
            }
        }
        for multichannel in [false, true] {
            for adm in [false, true] {
                for selected in [false, true] {
                    model.outputMultichannel = multichannel
                    model.outputADM = adm
                    let monoIndices = model.selectedMonoIndices
                    model.setMultichannelOutput(selected)
                    try check(model.outputMultichannel == selected && model.outputADM == adm,
                              "WAV must change independently of ADM")
                    model.outputMultichannel = multichannel
                    model.setADMOutput(selected)
                    try check(model.outputADM == selected && model.outputMultichannel == multichannel,
                              "ADM must change independently of WAV")
                    try check(model.selectedMonoIndices == monoIndices, "Format selection changed mono channels")
                }
            }
        }
        model.layout = RenderLayout.supported.first { $0.name == "5.1" }!
        model.outputMultichannel = true
        model.admEngine = .dolbyJOC
        model.outputADM = true
        model.selectAllMonoChannels(true)
        model.setMonoChannel("Lrs", selected: false)
        model.setMonoChannel("Rrs", selected: true)
        let planned = model.plannedExportURLs(for: URL(fileURLWithPath: "/tmp/pair-selection.m4a"))
        try check(planned.count == 8 && planned.contains { $0.lastPathComponent.hasSuffix(".Rrs.wav") }
                  && !planned.contains { $0.lastPathComponent.hasSuffix(".Lrs.wav") },
                  "Export plan ignored paired deselection or independent re-enable: \(planned.map(\.lastPathComponent))")
        print("PASS paired speaker defaults, either-side deselection, independent re-enable, all layouts, independent WAV/ADM toggles and actual export plan")
    }

    @MainActor static func waitForExport(_ model: ConversionModel) async throws {
        let deadline = Date().addingTimeInterval(120)
        var previous = 0.0
        while model.canCancelRender {
            try check(Date() < deadline, "Combined export timed out: \(model.status)")
            try check(model.progress + 0.001 >= previous, "Progress moved backwards between export passes")
            previous = model.progress
            try await Task.sleep(for: .milliseconds(25))
        }
    }

    @MainActor static func compareChannel(_ mono: URL, multichannel: URL, index: Int) throws {
        let source = try AVAudioFile(forReading: multichannel, commonFormat: .pcmFormatFloat32, interleaved: false)
        let split = try AVAudioFile(forReading: mono, commonFormat: .pcmFormatFloat32, interleaved: false)
        try check(source.length == split.length && split.fileFormat.channelCount == 1, "Mono length/channels")
        let a = AVAudioPCMBuffer(pcmFormat: source.processingFormat, frameCapacity: 8192)!
        let b = AVAudioPCMBuffer(pcmFormat: split.processingFormat, frameCapacity: 8192)!
        while source.framePosition < source.length {
            try source.read(into: a)
            try split.read(into: b)
            try check(a.frameLength == b.frameLength, "Mono frame count")
            for frame in 0..<Int(a.frameLength) {
                try check(a.floatChannelData![index][frame] == b.floatChannelData![0][frame], "Wrong channel mapping: \(mono.lastPathComponent)")
            }
        }
    }

    @MainActor static func combinedExports(_ model: ConversionModel, input: URL, root: URL) async throws {
        model.layout = RenderLayout.supported.first { $0.name == "5.1" }!
        model.outputMultichannel = true
        model.selectAllMonoChannels(true)
        model.outputADM = true
        model.admEngine = .dolbyJOC
        let folder = root.appendingPathComponent("combined")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        model.chooseOutputFolder(folder)
        try check(model.plannedExportURLs(for: input).count == 9, "5.1 WAV + six mono WAV + ADM + OAMD sidecar should be nine outputs")
        model.selectAllMonoChannels(false)
        for name in ["R", "LFE", "Rrs"] { model.setMonoChannel(name, selected: true) }
        let planned = model.plannedExportURLs(for: input)
        try check(planned.count == 6 && model.selectedMonoIndices == [1, 3, 5], "Selected channel plan")
        model.requestRender()
        try await waitForExport(model)
        try check(model.phase == .finished, "Combined export: \(model.phase)\n\(model.outputLog)")
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        try check(Set(files.map(\.lastPathComponent)) == Set(planned.map(\.lastPathComponent)), "Missing/extra selected outputs or leaked transaction: actual \(files.map(\.lastPathComponent)), expected \(planned.map(\.lastPathComponent))")
        for (mono, index) in zip(planned.dropFirst().dropLast(), [1, 3, 5]) {
            try compareChannel(mono, multichannel: planned[0], index: index)
        }
        let combinedADM = planned.first { $0.lastPathComponent.hasSuffix("_Dolby_ADM.wav") }!
        try check(try ADMBWFInput(url: combinedADM) != nil, "Combined ADM metadata")
        try check(model.outputLog.contains("导出阶段 2/2") && model.outputLog.contains("已保存：")
                  && model.outputLog.contains("普通 ADM 渲染器不会自动应用"), "Real multi-pass export logs and compatibility notice")
        // An existing ADM alone must trigger the same overwrite confirmation.
        for url in planned.dropLast() { try FileManager.default.removeItem(at: url) }
        model.requestRender()
        try check(model.showOverwriteConfirmation && !model.canCancelRender, "ADM overwrite protection")
        model.showOverwriteConfirmation = false
        print("PASS combined 5.1 WAV + selected R/LFE/Rs + ADM, sample-exact mapping, progress and ADM overwrite protection")

        // OpenJOC uses a different 7.1 order. Check rear and side channels by PCM.
        model.outputADM = false
        model.engine = .openJOC
        model.layout = RenderLayout.openJOCSupported.first { $0.name == "7.1" }!
        model.selectAllMonoChannels(false)
        for name in ["Lrs", "Rs"] { model.setMonoChannel(name, selected: true) }
        let openFolder = root.appendingPathComponent("openjoc-selected")
        try FileManager.default.createDirectory(at: openFolder, withIntermediateDirectories: true)
        model.chooseOutputFolder(openFolder)
        try check(model.selectedMonoIndices == [4, 7], "OpenJOC physical speaker indices")
        let openPlanned = model.plannedExportURLs(for: input)
        model.requestRender()
        try await waitForExport(model)
        try check(model.phase == .finished, "OpenJOC selected channels: \(model.phase)\n\(model.outputLog)")
        for (mono, index) in zip(openPlanned.dropFirst(), [4, 7]) {
            try compareChannel(mono, multichannel: openPlanned[0], index: index)
        }
        print("PASS OpenJOC 7.1 rear/side channel selection preserves real PCM indices")

        model.engine = .cavernRenderer
        model.synchronizeEngineLayout()
        let cavernFolder = root.appendingPathComponent("cavern-selected")
        try FileManager.default.createDirectory(at: cavernFolder, withIntermediateDirectories: true)
        model.chooseOutputFolder(cavernFolder)
        let cavernPlanned = model.plannedExportURLs(for: input)
        model.requestRender()
        try await waitForExport(model)
        try check(model.phase == .finished, "Cavern selected channels: \(model.phase)\n\(model.outputLog)")
        for (mono, index) in zip(cavernPlanned.dropFirst(), [5, 6]) {
            try compareChannel(mono, multichannel: cavernPlanned[0], index: index)
        }
        print("PASS Cavern selected 24-bit PCM channels preserve samples and engine order")

        // Force failure in the second pass inside this disposable test bundle.
        let executable = Bundle.main.resourceURL!.appendingPathComponent("SpecJOC/specjoc")
        let backup = executable.appendingPathExtension("test-backup")
        try FileManager.default.moveItem(at: executable, to: backup)
        defer {
            if FileManager.default.fileExists(atPath: backup.path) {
                try? FileManager.default.removeItem(at: executable)
                try? FileManager.default.moveItem(at: backup, to: executable)
            }
        }
        try Data("#!/bin/sh\necho 'forced ADM failure' >&2\nexit 1\n".utf8).write(to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        model.engine = .dolbyReferencePlayer
        model.layout = RenderLayout.supported.first { $0.name == "5.1" }!
        model.outputADM = true
        model.selectAllMonoChannels(false)
        model.setMonoChannel("R", selected: true)
        let failedFolder = root.appendingPathComponent("failed-combined")
        try FileManager.default.createDirectory(at: failedFolder, withIntermediateDirectories: true)
        model.chooseOutputFolder(failedFolder)
        let existing = model.plannedExportURLs(for: input)[0]
        let sentinel = Data("previous export".utf8)
        try sentinel.write(to: existing)
        model.render(replacingExistingFile: true)
        try await waitForExport(model)
        try check(model.failedTaskCount == 1 && model.phase != .finished, "Second pass failure was hidden")
        let leftovers = try FileManager.default.contentsOfDirectory(at: failedFolder, includingPropertiesForKeys: nil)
        try check(leftovers.map(\.lastPathComponent) == [existing.lastPathComponent] && (try Data(contentsOf: existing)) == sentinel, "Failed ADM published partial outputs or changed previous export")

        try Data("#!/bin/sh\nexec /bin/sleep 30\n".utf8).write(to: executable)
        model.render(replacingExistingFile: true)
        let cancelDeadline = Date().addingTimeInterval(60)
        while !model.outputLog.contains("导出阶段 2/2") {
            try check(Date() < cancelDeadline && model.canCancelRender, "Did not reach ADM pass for cancellation")
            try await Task.sleep(for: .milliseconds(25))
        }
        model.cancel()
        try await Task.sleep(for: .milliseconds(100))
        let cancelledFiles = try FileManager.default.contentsOfDirectory(at: failedFolder, includingPropertiesForKeys: nil)
        try check(!model.canCancelRender && cancelledFiles.map(\.lastPathComponent) == [existing.lastPathComponent]
                  && (try Data(contentsOf: existing)) == sentinel, "Cancellation changed previous output or leaked staged files")
        print("PASS cancellation during the ADM pass removes staged speaker outputs and preserves existing files")
        model.outputMultichannel = false
        model.outputADM = false
        model.selectAllMonoChannels(false)
        try check(!model.canRender && !model.validOutputSelection, "Empty export selection accepted")
        model.outputADM = true
        try check(model.canRender && model.plannedExportURLs(for: input).count == 2, "ADM-only unified export selection includes renderer-control sidecar")
        try FileManager.default.removeItem(at: executable)
        try FileManager.default.moveItem(at: backup, to: executable)
        let admFolder = root.appendingPathComponent("unified-adm-only")
        try FileManager.default.createDirectory(at: admFolder, withIntermediateDirectories: true)
        model.chooseOutputFolder(admFolder)
        model.requestRender()
        try await waitForExport(model)
        let admFiles = try FileManager.default.contentsOfDirectory(at: admFolder, includingPropertiesForKeys: nil)
        try check(model.phase == .finished && admFiles.count == 2
                  && admFiles.contains { $0.lastPathComponent.hasSuffix(".oamd-controls.json") }
                  && (try ADMBWFInput(url: admFiles.first { $0.pathExtension == "wav" }!)) != nil,
                  "Unified ADM-only export did not produce a valid ADM BWF and renderer-control sidecar")
        print("PASS failed second pass preserves previous outputs and removes temporary files; empty selection and real ADM-only export + renderer-control sidecar")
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
