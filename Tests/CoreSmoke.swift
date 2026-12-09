import AppKit
import AVFoundation
import Foundation

struct SmokeFailure: Error, CustomStringConvertible {
    let description: String
}

@main
struct CoreSmoke {
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        Task { @MainActor in
            do {
                try await run()
                print("PASS all original-model integration checks")
                exit(0)
            } catch {
                fputs("FAIL \(error)\n", stderr)
                exit(1)
            }
        }
        app.run()
    }

    @MainActor
    static func require(_ condition: Bool, _ message: String) throws {
        if !condition { throw SmokeFailure(description: message) }
    }

    static func report(_ message: String) {
        print(message)
        fflush(nil)
    }

    @MainActor
    static func wait(_ label: String, timeout: Double = 90, until ready: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !ready() {
            try require(Date() < deadline, "Timeout: \(label)")
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    @MainActor
    static func validateAudio(_ url: URL, channels: Int, duration: Double, requireSignal: Bool = true) throws {
        let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
        try require(file.fileFormat.channelCount == channels, "Wrong channel count in \(url.lastPathComponent)")
        try require(file.fileFormat.sampleRate == 48_000, "Wrong sample rate")
        try require(abs(Double(file.length) / 48_000 - duration) < 0.3, "Wrong output duration: \(url.lastPathComponent)")
        if requireSignal {
            let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 8192)!
            var peak: Float = 0
            while file.framePosition < file.length {
                try file.read(into: buffer)
                for channel in 0..<channels {
                    for frame in 0..<Int(buffer.frameLength) {
                        let value = buffer.floatChannelData![channel][frame]
                        try require(value.isFinite, "Non-finite PCM")
                        peak = max(peak, abs(value))
                    }
                }
            }
            try require(peak > 0.000001, "Silent PCM output")
        }
    }

    @MainActor
    static func run() async throws {
        guard CommandLine.arguments.count == 4 else { throw SmokeFailure(description: "Usage: Smoke input output rejected-pcm") }
        let input = URL(fileURLWithPath: CommandLine.arguments[1])
        let root = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
        let rejected = URL(fileURLWithPath: CommandLine.arguments[3])
        let model = ConversionModel()
        model.outputADM = false
        let routeModel = ConversionModel()
        let rawIMS = root.appendingPathComponent("ims-stream.raw")
        let wrappedIMS = root.appendingPathComponent("ims-stream.wav")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        var rawIMSData = Data()
        for value in [Int32(48_000), Int32(2)] {
            var littleEndian = value.littleEndian
            withUnsafeBytes(of: &littleEndian) { rawIMSData.append(contentsOf: $0) }
        }
        for sample: Float in [0.25, -0.25, 0.5, -0.5, 0.75, -0.75, 1, -1] {
            var littleEndian = sample.bitPattern.littleEndian
            withUnsafeBytes(of: &littleEndian) { rawIMSData.append(contentsOf: $0) }
        }
        try rawIMSData.write(to: rawIMS)
        try ConversionModel.wrapIMSFloatPCM(rawURL: rawIMS, outputURL: wrappedIMS)
        let wrappedAudio = try AVAudioFile(forReading: wrappedIMS)
        try require(wrappedAudio.fileFormat.channelCount == 2 && wrappedAudio.fileFormat.sampleRate == 48_000
                    && wrappedAudio.fileFormat.commonFormat == .pcmFormatFloat32 && wrappedAudio.length == 4,
                    "IMS raw Float32 stream was not wrapped as a stereo 48 kHz WAV")
        try require(RenderEngine.speakerEngines.map(\.title) == ["Dolby Reference Player", "OpenJOC", "Cavernize"], "E-AC-3 JOC speaker engines changed")
        try require(ADMEngineMenuOption.allCases.map(\.rawValue)
                    == ["Cavern", "OpenJOC", "Dolby JOC", "Dolby JOC (兼容模式)", "Dolby A-JOC"]
                    && ADMEngineMenuOption.allCases.map(\.renderEngine)
                    == [.cavernRenderer, .openJOC, .dolbyJOC, .dolbyJOC, .ac4AJOC],
                    "ADM reconstruction choices changed")
        try require(RenderEngine.dolbyJOC.title == "Dolby JOC"
                    && RenderEngine.ac4AJOC.title == "MacindecodeAC4"
                    && RenderEngine.dolbyAC4IMS.title == "MacindecodeAC4"
                    && ADMVisualizationEngine.dolby.rawValue == "Dolby JOC"
                    && ADMVisualizationEngine.cavern.rawValue == "Cavernize"
                    && routeModel.availableADMEngines.map(\.title) == ["Dolby JOC", "Cavernize", "OpenJOC"],
                    "Decoder engine labels changed")
        let imsItem = AudioQueueItem(url: URL(fileURLWithPath: "/tmp/AC4IMS.ac4"))
        var labeledIMS = imsItem
        labeledIMS.ac4MinimalCompatibilityLevel = 0
        routeModel.queueItems = [labeledIMS]
        routeModel.selectedQueueItemID = labeledIMS.id
        routeModel.inputURL = labeledIMS.url
        routeModel.tracks = [AudioTrackSummary(index: 0, channels: 2, codec: "AC-4 IMS")]
        routeModel.outputFolderURL = URL(fileURLWithPath: "/tmp/AC4IMS-output", isDirectory: true)
        routeModel.synchronizeEngineLayout()
        try require(routeModel.isAC4IMSInput && routeModel.engine == .dolbyReferencePlayer
                    && routeModel.outputMode == .speakerLayout && routeModel.layout.name == "2.0"
                    && routeModel.availableSpeakerEngines == [.dolbyAC4IMS]
                    && routeModel.availableADMMenuOptions.isEmpty
                    && routeModel.availableLayouts.map(\.name) == ["2.0"]
                    && routeModel.canRender,
                    "IMS was not constrained to Dolby AC-4 IMS speaker 2.0")
        routeModel.setOutputMode(.admBWFAtmos)
        try require(routeModel.outputMode == .speakerLayout, "IMS changed the saved output mode")
        var labeledL3 = AudioQueueItem(url: URL(fileURLWithPath: "/tmp/AC4L3.mp4"))
        labeledL3.ac4MinimalCompatibilityLevel = 3
        routeModel.queueItems = [labeledL3]
        routeModel.selectedQueueItemID = labeledL3.id
        routeModel.inputURL = labeledL3.url
        routeModel.synchronizeEngineLayout()
        try require(routeModel.isAC4AJOCInput && routeModel.engine == .dolbyReferencePlayer
                    && routeModel.outputMode == .speakerLayout
                    && routeModel.availableSpeakerEngines.isEmpty
                    && routeModel.availableADMEngines == [.ac4AJOC]
                    && routeModel.availableADMMenuOptions == [.macindecodeAC4, .dolbyAJOC] && routeModel.outputMultichannel
                    && routeModel.canRender,
                    "AC-4 L3 was not constrained to Dolby A-JOC ADM BWF")
        routeModel.setOutputMode(.speakerLayout)
        try require(routeModel.outputMode == .speakerLayout, "AC-4 L3 changed the saved output mode")
        var labeledL4 = AudioQueueItem(url: URL(fileURLWithPath: "/tmp/AC4L4.mp4"))
        labeledL4.ac4MinimalCompatibilityLevel = 4
        routeModel.queueItems = [labeledL4]
        routeModel.selectedQueueItemID = labeledL4.id
        routeModel.inputURL = labeledL4.url
        routeModel.synchronizeEngineLayout()
        try require(routeModel.isAC4AJOCInput && routeModel.engine == .dolbyReferencePlayer
                    && routeModel.outputMode == .speakerLayout
                    && routeModel.availableADMEngines == [.ac4AJOC]
                    && routeModel.availableADMMenuOptions == [.macindecodeAC4, .dolbyAJOC] && routeModel.canRender,
                    "AC-4 L4 was not constrained to Dolby A-JOC ADM BWF")
        routeModel.queueItems = []
        routeModel.inputURL = input
        routeModel.synchronizeEngineLayout()
        try require(routeModel.outputMode == .speakerLayout
                    && routeModel.engine == .dolbyReferencePlayer
                    && routeModel.availableSpeakerEngines == RenderEngine.speakerEngines
                    && routeModel.outputMultichannel && routeModel.outputMonoFiles && routeModel.outputADM
                    && !routeModel.selectedMonoIndices.isEmpty
                    && routeModel.availableADMEngines == [.dolbyJOC, .cavernRenderer, .openJOC],
                    "Returning from AC-4 lost E-AC-3 JOC speaker output or export preferences")
        try require(routeModel.availableADMMenuOptions == [.cavern, .openJOC, .dolbyJOC, .dolbyJOCCompatibility],
                    "E-AC-3 JOC ADM choices changed")
        try require(RenderLayout.supported.contains { $0.name == "7.1.4" && $0.channels == 12 }, "Missing 7.1.4")
        try require(RenderLayout.supported.contains { $0.name == "5.1" }, "5.1 label changed")
        model.addInputURLs([input, input, rejected])
        try await wait("JOC inspection") { !model.isFilteringInputs && !model.isBusy }
        try require(model.queueItems.count == 2 && model.renderableQueueItems.count == 1 && model.skippedTaskCount == 1,
                    "JOC retention or duplicate protection failed: \(model.status)")
        try require(model.tracks.first?.codec.contains("E-AC-3") == true, "Missing real input track: \(model.tracks)")
        try require(model.durationSeconds > 10 && model.sampleRate == "48 kHz", "Input metadata failed: \(model.durationSeconds)s / \(model.sampleRate)")
        let duration = model.durationSeconds

        for engine in RenderEngine.speakerEngines {
            model.outputMode = .speakerLayout
            model.engine = engine
            model.layout = RenderLayout.supported.first { $0.name == "7.1.4" }!
            model.synchronizeEngineLayout()
            model.outputMultichannel = true
            model.outputMonoFiles = true
            let folder = root.appendingPathComponent(engine.rawValue)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            model.chooseOutputFolder(folder)
            try require(model.canRender, "Cannot render \(engine.title): \(model.blockReason ?? model.status)")
            model.requestRender()
            try await wait("\(engine.title) rendering", timeout: 180) { !model.canCancelRender }
            try require(model.phase == .finished, "\(engine.title): \(model.phase)\n\(model.outputLog)")
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            try model.outputLog.write(to: root.appendingPathComponent("\(engine.rawValue).log"), atomically: true, encoding: .utf8)
            let result = model.outputURL!
            try validateAudio(result, channels: 12, duration: duration)
            let monoFiles = RenderFileNaming.channelFiles(input: input, layout: model.layout).map { folder.appendingPathComponent($0.lastPathComponent) }
            try require(monoFiles.count == 12, "Missing mono channels")
            for mono in monoFiles { try validateAudio(mono, channels: 1, duration: duration, requireSignal: false) }
            let before = try FileManager.default.attributesOfItem(atPath: result.path)[.modificationDate] as? Date
            model.requestRender()
            try require(model.showOverwriteConfirmation && !model.canCancelRender, "Overwrite protection failed")
            let after = try FileManager.default.attributesOfItem(atPath: result.path)[.modificationDate] as? Date
            try require(before == after, "Existing file changed without confirmation")
            model.showOverwriteConfirmation = false
            report("PASS \(engine.title) real 7.1.4 PCM + 12 mono files + overwrite protection")
        }

        model.engine = .openJOC
        model.layout = RenderLayout.openJOCSupported.first { $0.name == "9.1.6" }!
        model.outputMonoFiles = false
        let cafFolder = root.appendingPathComponent("caf")
        try FileManager.default.createDirectory(at: cafFolder, withIntermediateDirectories: true)
        model.chooseOutputFolder(cafFolder)
        model.requestRender()
        try await wait("OpenJOC CAF", timeout: 180) { !model.canCancelRender }
        try require(model.phase == .finished && model.outputURL?.pathExtension == "caf", "CAF failed: \(model.phase)")
        try validateAudio(model.outputURL!, channels: 16, duration: duration)
        report("PASS OpenJOC 9.1.6 CAF")

        for engine in RenderEngine.admEngines where engine != .ac4AJOC {
            model.setOutputMode(.admBWFAtmos)
            model.engine = engine
            model.synchronizeEngineLayout()
            let folder = root.appendingPathComponent("adm-\(engine.rawValue)")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            model.chooseOutputFolder(folder)
            model.requestRender()
            try await wait("\(engine.title) ADM", timeout: 180) { !model.canCancelRender }
            try model.outputLog.write(to: root.appendingPathComponent("adm-\(engine.rawValue).log"), atomically: true, encoding: .utf8)
            try require(model.phase == .finished, "ADM \(engine.title): \(model.phase)\n\(model.outputLog)")
            let result = model.outputURL!
            let file = try AVAudioFile(forReading: result)
            try validateAudio(result, channels: Int(file.fileFormat.channelCount), duration: duration)
            let data = try Data(contentsOf: result)
            try require(data.range(of: Data("axml".utf8)) != nil && data.range(of: Data("chna".utf8)) != nil, "ADM chunks missing")
            try require(data.range(of: Data("audioBlockFormat".utf8)) != nil, "ADM audio block metadata missing")
            report("PASS \(engine.title) ADM BWF with PCM and axml/chna metadata")
        }

        for decoder in [RenderEngine.dolbyReferencePlayer, .cavernRenderer] {
            let player = PlaybackModel()
            player.decoder = decoder
            player.layout = RenderLayout.supported.first { $0.name == "7.1.4" }!
            player.volume = 0
            player.file = input
            player.duration = duration
            player.play(from: 0)
            do {
                try await wait("\(decoder.title) playback start", timeout: 30) { player.elapsed > 1 && player.levels.contains { $0 > 0.001 } }
                try require(player.playing && player.levels.count == 12, "No multichannel playback")
                player.pause()
                let pausedAt = player.elapsed
                try await Task.sleep(for: .milliseconds(200))
                try require(player.paused && abs(player.elapsed - pausedAt) < 0.1, "Pause advanced PCM")
                player.setChannel(0, soloMode: true, enabled: true)
                player.setChannel(1, soloMode: false, enabled: true)
                try require(player.solo == [0] && player.muted == [1], "Monitor control state failed")
                player.seek(to: 4)
                try await wait("Paused seek") { player.paused && !player.seeking }
                try require(abs(player.elapsed - 4) < 0.1, "Seek failed")
                player.pause()
                try await wait("Resume") { player.elapsed > 4.3 }
                player.stop()
                try require(!player.playing && !player.isDecoding, "Stop failed")
                report("PASS \(decoder.title) real multichannel playback meters, pause, seek, resume, stop")
            } catch {
                let status = player.status
                player.stop()
                throw SmokeFailure(description: "\(error)\nPlayback: \(status)")
            }
        }
        model.clearCompletedTasks()
        try require(model.queueItems.count == 1 && model.skippedTaskCount == 1 && model.inputURL == nil && model.tracks.isEmpty,
                    "Queue clear must retain skipped imports")
        print("PASS original queue lifecycle")
    }
}
