import AppKit
import AVFoundation
import Foundation

@main
struct MPEGHIntegrationSmoke {
    struct Failure: Error { let message: String }

    static func main() {
        NSApplication.shared.setActivationPolicy(.prohibited)
        Task { @MainActor in
            do {
                try await run()
                if !CommandLine.arguments.contains("--reorder-only") {
                    print("PASS 360RA import, native PCM, 24-bit multichannel/split output, parallel naming, cancellation and 22.2 channel order")
                }
                exit(0)
            } catch {
                print("FAIL \(error)")
                exit(1)
            }
        }
        NSApplication.shared.run()
    }

    static func require(_ condition: Bool, _ message: String) throws {
        if !condition { throw Failure(message: message) }
    }

    @MainActor static func wait(_ condition: () -> Bool, line: Int = #line) async throws {
        let deadline = Date().addingTimeInterval(45)
        while !condition() {
            try require(Date() < deadline, "360RA operation timed out at line \(line)")
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    static func pcm(_ url: URL, channels: Int) throws -> AVAudioPCMBuffer {
        let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
        try require(file.fileFormat.channelCount == channels && file.length > 1000, "Invalid channel count or empty PCM: \(url.path)")
        let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(min(file.length, 16_384)))!
        try file.read(into: buffer)
        return buffer
    }

    @MainActor static func outputs(_ model: RADecoderModel, channels: Int) throws {
        try require(model.completedCount == model.jobs.count, "Decode failed: \(model.jobs.map { $0.detail ?? $0.state.title })")
        for job in model.jobs {
            try require(job.outputURLs.count == 2, "Both WAV export modes must complete")
            let multichannel = job.outputURLs.first { $0.pathExtension == "wav" }!
            let file = try AVAudioFile(forReading: multichannel)
            try require((file.fileFormat.settings[AVLinearPCMBitDepthKey] as? NSNumber)?.intValue == 24, "Output must be 24-bit PCM")
            // Height and custom CICP layouts must not receive an unrelated default
            // WAVE speaker mask just because they have the same channel count.
            let header = try Data(contentsOf: multichannel).prefix(4096)
            var offset = 12
            while offset + 8 <= header.count {
                let size = (0..<4).reduce(0) { $0 | (Int(header[offset + 4 + $1]) << ($1 * 8)) }
                if String(decoding: header[offset..<offset + 4], as: UTF8.self) == "fmt ", size >= 40 {
                    try require(offset + 32 <= header.count, "Incomplete WAV format header")
                    try require(header[(offset + 28)..<(offset + 32)].allSatisfy { $0 == 0 }, "Custom CICP PCM incorrectly tagged as a default speaker layout")
                    break
                }
                offset += 8 + size + (size % 2)
            }
            let multi = try pcm(multichannel, channels: channels)
            let folder = job.outputURLs.first { $0.pathExtension != "wav" }!
            let splits = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).sorted { $0.lastPathComponent < $1.lastPathComponent }
            try require(splits.count == channels, "Missing split WAVs")
            for (index, url) in splits.enumerated() {
                let mono = try pcm(url, channels: 1)
                try require(mono.frameLength == multi.frameLength, "Split duration changed")
                for sample in 0..<Int(mono.frameLength) {
                    try require(mono.floatChannelData![0][sample] == multi.floatChannelData![index][sample], "Split channel \(index + 1) differs from multichannel PCM")
                }
            }
            try require(job.framesProcessed > 0, "Real frame progress was not reported")
            if job.inputURL.pathExtension == "mp4" {
                try require(job.totalFrames > 0, "MP4 total-frame progress was not reported")
            }
        }
    }

    @MainActor static func run() async throws {
        for format in [SpatialDecodeFormat.mpegH, .audioVivid] {
            let queue = RADecoderModel(format: format)
            let a = RAAudioJob(inputURL: URL(fileURLWithPath: "/tmp/reorder-a"), codec: "av3a")
            let b = RAAudioJob(inputURL: URL(fileURLWithPath: "/tmp/reorder-b"), state: .completed, codec: "av3a")
            let c = RAAudioJob(inputURL: URL(fileURLWithPath: "/tmp/reorder-c"), skipReason: "不匹配")
            queue.jobs = [a, b, c]
            queue.moveJob(a.id, to: c.id, afterTarget: true)
            try require(queue.jobs.map(\.id) == [b.id, c.id, a.id], "Drop after the last row did not move downward")
            queue.moveJob(a.id, to: c.id, afterTarget: true)
            try require(queue.jobs.map(\.id) == [b.id, c.id, a.id], "Dropping at the current insertion point changed order")
            queue.moveJob(a.id, to: b.id, afterTarget: false)
            try require(queue.jobs.map(\.id) == [a.id, b.id, c.id], "Drop before the first row did not move upward")
            try require(queue.jobs[1].state == .completed && queue.jobs[2].skipReason == c.skipReason,
                        "Reordering changed completed or skipped task state")
            queue.isProcessing = true
            queue.moveJob(a.id, to: c.id, afterTarget: true)
            try require(queue.jobs.map(\.id) == [a.id, b.id, c.id], "Running queue permitted reordering")
        }
        print("PASS 360RA / Audio Vivid before/after insertion, first/last boundaries, no-op, task state and processing lock")
        if CommandLine.arguments.contains("--reorder-only") { return }
        UserDefaults.standard.removeObject(forKey: "processedMPEGHFiles.v1")
        for requestedLayout in RASpeakerLayout.all + RASpeakerLayout.vividLayouts {
            let selection = RADecoderModel(format: requestedLayout.cicp < 0 ? .audioVivid : .mpegH)
            selection.speakerLayout = requestedLayout
            // Vivid constrains the layout to the imported source. Without a
            // source, selection remains at its supported fallback layout.
            let layout = selection.speakerLayout
            try require(selection.availableLayouts.contains(layout), "Export layout escaped the source-supported choices")
            try require(selection.selectedMonoIndices.count == layout.channelLabels.count, "Default must select every mono output")
            let flattened = layout.exportChannelPairs.flatMap { $0 }
            try require(flattened.count == layout.channelLabels.count && Set(flattened) == Set(layout.channelLabels), "Pairing duplicated or lost a speaker")
            for pair in layout.exportChannelPairs where pair.count == 2 {
                selection.selectAllMonoChannels(true)
                selection.setMonoChannel(pair[0], selected: false)
                try require(!selection.monoChannelSelected(pair[0]) && !selection.monoChannelSelected(pair[1]), "Pair did not turn off together")
                selection.setMonoChannel(pair[0], selected: true)
                try require(selection.monoChannelSelected(pair[0]) && !selection.monoChannelSelected(pair[1]), "Reopening a channel enabled its partner")
            }
            selection.selectAllMonoChannels(false)
            selection.setMultichannelOutput(false)
            try require(!selection.validOutputSelection, "Empty export selection remained valid")
            selection.selectAllMonoChannels(true)
            try require(selection.validOutputSelection && !selection.exportLayouts.contains(.multichannel), "Mono selection changed the independent multichannel option")
        }
        let suite = URL(fileURLWithPath: CommandLine.arguments[1])
        let destination = URL(fileURLWithPath: CommandLine.arguments[2])
        let model = RADecoderModel()
        model.exportLocation = .custom
        model.customFolder = destination
        model.exportLayouts = [.multichannel, .splitChannels]
        model.speakerLayout = RASpeakerLayout.all.first { $0.cicp == 6 }!
        let mhas = suite.appendingPathComponent("inp/sine_1khz_cicp6.mhas")
        let mp4 = suite.appendingPathComponent("inp/sine_1khz_cicp6.mp4")
        let retry = RADecoderModel()
        retry.exportLocation = .custom
        let retrySource = destination.appendingPathComponent("retry-source.mhas")
        try FileManager.default.copyItem(at: mhas, to: retrySource)
        retry.jobs = [RAAudioJob(inputURL: retrySource, state: .failed("test")), RAAudioJob(inputURL: mp4)]
        retry.startBatch(failedOnly: true)
        try require(!retry.isProcessing && retry.failedCount == 1, "Missing folder must preserve failed jobs")
        retry.customFolder = destination.appendingPathComponent("retry")
        try FileManager.default.createDirectory(at: retry.customFolder!, withIntermediateDirectories: true)
        retry.speakerLayout = model.speakerLayout
        retry.startBatch(failedOnly: true)
        try await wait { !retry.isProcessing }
        try require(retry.completedCount == 1 && retry.jobs[1].state == .queued,
                    "Retry must leave unrelated pending jobs alone")
        print("PASS failed-only retry and output destination validation")
        model.addDroppedURL(mhas)
        model.addDroppedURL(mp4)
        try await wait { model.jobs.count == 2 }
        model.addDroppedURL(mhas)
        try await wait { !model.skippedImports.isEmpty }
        try require(model.jobs.count == 2, "Duplicate import created another job")
        model.startBatch()
        model.cancelBatch()
        try await wait { !model.isProcessing }
        try require(model.pendingCount == 2, "Cancellation must preserve unprocessed jobs")
        model.startBatch()
        try await wait { !model.isProcessing }
        try outputs(model, channels: 6)
        try require(Set(model.jobs.flatMap(\.outputURLs)).count == 4, "Parallel jobs overwrote outputs with the same stem")
        let rendered = try pcm(model.jobs[0].outputURLs.first { $0.pathExtension == "wav" }!, channels: 6)
        let reference = try pcm(suite.appendingPathComponent("ref/sine_1khz_cicp6.wav"), channels: 6)
        let count = min(Int(reference.frameLength), Int(rendered.frameLength))
        for channel in 0..<6 {
            for sample in 0..<count {
                try require(abs(reference.floatChannelData![channel][sample] - rendered.floatChannelData![channel][sample]) <= 2 / 32768,
                            "Decoded PCM differs from upstream reference")
            }
        }
        let immersive = RADecoderModel()
        immersive.exportLocation = .custom
        immersive.customFolder = destination
        immersive.exportLayouts = [.multichannel, .splitChannels]
        let input = suite.appendingPathComponent("inp/sine_1khz_cicp19.mhas")
        immersive.addDroppedURL(input)
        try await wait { immersive.jobs.count == 1 }
        immersive.startBatch()
        try await wait { !immersive.isProcessing }
        try outputs(immersive, channels: 24)
        let native = destination.appendingPathComponent("native-22.2.wav")
        let task = Process()
        task.executableURL = Bundle.main.resourceURL!.appendingPathComponent("MPEGH/ia_mpeghd_testbench")
        task.arguments = ["-ifile:\(input.path)", "-ofile:\(native.path)", "-pcmsz:24", "-cicp:13"]
        task.standardOutput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        try task.run(); task.waitUntilExit()
        try require(task.terminationStatus == 0, "Native reference render failed")
        let nativePCM = try pcm(native, channels: 24)
        let orderedPCM = try pcm(immersive.jobs[0].outputURLs.first { $0.pathExtension == "wav" }!, channels: 24)
        let mapping = [6,7,2,3,4,5,0,1,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23]
        for (channel, source) in mapping.enumerated() {
            for sample in 0..<Int(orderedPCM.frameLength) {
                try require(orderedPCM.floatChannelData![channel][sample] == nativePCM.floatChannelData![source][sample], "22.2 speaker routing changed")
            }
        }
        for layout in RASpeakerLayout.all where layout.cicp != 6 && layout.cicp != 13 {
            let source = destination.appendingPathComponent("input-layout-\(layout.cicp)")
            try FileManager.default.copyItem(at: input, to: source)
            let configured = RADecoderModel()
            configured.exportLocation = .custom
            configured.customFolder = destination
            configured.exportLayouts = [.multichannel, .splitChannels]
            configured.speakerLayout = layout
            configured.addDroppedURL(source)
            try await wait { configured.jobs.count == 1 }
            configured.startBatch()
            try await wait { !configured.isProcessing }
            try outputs(configured, channels: layout.channelLabels.count)
            print("PASS CICP \(layout.cicp): \(layout.channelLabels.count) channels")
        }
        let folder = destination.appendingPathComponent("recursive-import/subfolder")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let recursiveInput = folder.appendingPathComponent("mpeg-h-without-extension")
        try FileManager.default.copyItem(at: input, to: recursiveInput)
        try Data("Other content must be filtered".utf8).write(to: folder.appendingPathComponent("not-audio.txt"))
        let recursive = RADecoderModel()
        recursive.addDroppedURL(folder.deletingLastPathComponent())
        try await wait { !recursive.isImporting }
        try require(recursive.jobs.count == 2 && recursive.pendingCount == 1 && recursive.skippedCount == 1 && recursive.scanMessage == nil,
                    "Recursive imports must retain filtered rows without an import summary")
        try require(recursive.renderableJobs[0].inputURL.resolvingSymlinksInPath() == recursiveInput.resolvingSymlinksInPath(), "Recursive content recognition failed")
        model.clearFinished()
        model.addDroppedURL(mhas)
        try await wait { model.skippedImports.contains { $0.canClearRecord } }
        let previous = try FileManager.default.contentsOfDirectory(at: destination, includingPropertiesForKeys: nil)
        model.clearRecordAndRequeue(model.skippedImports.first { $0.canClearRecord }!)
        try require(model.jobs.count == 1 && model.pendingCount == 1, "Processed record could not be cleared and requeued")
        try require(Set(try FileManager.default.contentsOfDirectory(at: destination, includingPropertiesForKeys: nil)) == Set(previous),
                    "Requeue changed existing exports")

        let sparseInput = destination.appendingPathComponent("sparse.mhas")
        try FileManager.default.copyItem(at: input, to: sparseInput)
        let sparse = RADecoderModel()
        sparse.setMultichannelOutput(true)
        sparse.exportLocation = .custom; sparse.customFolder = destination; sparse.workerCount = 1
        sparse.importAudioOrFolders([sparseInput, suite.appendingPathComponent("ref/sine_1khz_cicp6.wav")])
        try await wait { !sparse.isImporting }
        try require(sparse.pendingCount == 1 && sparse.skippedCount == 1 && sparse.scanMessage == nil, "Mixed queue eligibility or summary")
        let sourceID = sparse.renderableJobs[0].id
        let rejectedID = sparse.jobs.first { !$0.isRenderable }!.id
        sparse.moveJob(rejectedID, to: sourceID)
        try require(sparse.jobs.first?.id == rejectedID, "Skipped rows cannot reorder")
        sparse.moveJob(rejectedID, to: sourceID, afterTarget: true)
        try require(sparse.jobs.last?.id == rejectedID, "Drop after the final RA row did not move downward")
        sparse.moveJob(rejectedID, to: sourceID, afterTarget: true)
        try require(sparse.jobs.last?.id == rejectedID, "RA drop at the current position changed order")
        sparse.moveJob(rejectedID, to: sourceID, afterTarget: false)
        try require(sparse.jobs.first?.id == rejectedID, "Drop before the first RA row did not move upward")
        sparse.selectAllMonoChannels(false)
        for name in ["FL", "TpFR", "BtFR"] { sparse.setMonoChannel(name, selected: true) }
        sparse.startBatch()
        sparse.clearQueue(); sparse.moveJob(sourceID, to: rejectedID)
        try require(sparse.jobs.count == 2 && sparse.jobs.first?.id == rejectedID, "Running queue allowed clearing or reordering")
        try await wait { !sparse.isProcessing }
        try require(sparse.completedCount == 1 && sparse.skippedCount == 1 && sparse.failedCount == 0, "Skipped files reached a renderer")
        let exported = sparse.renderableJobs[0].outputURLs
        let multi = try pcm(exported.first { $0.pathExtension == "wav" }!, channels: 24)
        let singles = try FileManager.default.contentsOfDirectory(at: exported.first { $0.pathExtension != "wav" }!, includingPropertiesForKeys: nil)
        try require(singles.count == 3, "Sparse selection exported unselected channels")
        for (name, index) in [("FL", 0), ("TpFR", 13), ("BtFR", 23)] {
            let single = try pcm(singles.first { $0.lastPathComponent.hasSuffix(".\(name).wav") }!, channels: 1)
            for sample in 0..<Int(single.frameLength) {
                try require(single.floatChannelData![0][sample] == multi.floatChannelData![index][sample], "Sparse CICP 13 channel mapping changed")
            }
        }
        sparse.outputLog.flush()
        try require(sparse.outputLog.text.contains("跳过 sine_1khz_cicp6.wav"), "Skipped rows missing actual log")
        sparse.clearFinished()
        try require(sparse.jobs.count == 1 && sparse.skippedCount == 1, "Clear completed removed rejected rows")
        sparse.clearQueue()
        try require(sparse.jobs.isEmpty && FileManager.default.fileExists(atPath: sparseInput.path), "Clear all deleted source")
        sparse.importAudioOrFolders([suite])
        sparse.clearQueue()
        sparse.addDroppedURL(sparseInput)
        try await wait { !sparse.isImporting }
        try require(sparse.jobs.count == 1, "Old asynchronous import refilled a cleared queue")
        print("PASS shared paired selection for all layouts, retained skips, reorder/clear locks, sparse 22.2 output with exact original channel samples, clear completed/all and pending-import invalidation")
        try require(try FileManager.default.contentsOfDirectory(at: destination, includingPropertiesForKeys: nil).allSatisfy { !$0.lastPathComponent.contains("working") }, "Temporary PCM was left behind")
    }
}
