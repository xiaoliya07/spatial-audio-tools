import AppKit
import AVFoundation
import Foundation

@main struct AtmosQueueSmoke {
    static func check(_ condition: Bool, _ message: String) throws {
        if !condition { throw NSError(domain: "AtmosQueueSmoke", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
    }

    @MainActor static func wait(_ model: ConversionModel) async throws {
        let deadline = Date().addingTimeInterval(90)
        while model.isBusy || model.isFilteringInputs || model.canCancelRender {
            try check(Date() < deadline, "Timeout: \(model.status)")
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    @MainActor static func run() async throws {
        let surround = ConversionModel()
        surround.usesDecodeProfiles = true
        var disc = AudioQueueItem(url: URL(fileURLWithPath: "/tmp/disc.eb3"))
        disc.audioTracks = [
            AudioTrackSummary(index: 0, channels: 6, codec: "E-AC-3"),
            AudioTrackSummary(index: 1, channels: 8, codec: "E-AC-3")
        ]
        try check(surround.decodeLayoutName(for: disc) == "5.1", "Unexpected E-AC-3 upmix")
        disc.preferredTrack = 1
        try check(surround.decodeLayoutName(for: disc) == "7.1", "Lost Blu-ray E-AC-3 rear channels")
        surround.decodeProfiles[.eac3] = AtmosDecodeProfile(automaticEAC3Layout: false,
            layout: RenderLayout.supported.first { $0.name == "5.1" }!)
        try check(surround.decodeLayoutName(for: disc) == "5.1", "Ignored explicit E-AC-3 downmix")

        // The order changes on mouseDragged, before mouseUp. Animated geometry
        // must not cause oscillation when the pointer pauses or reverses.
        let sorting = ListReorderState()
        sorting.frames = [
            "a": CGRect(x: 0, y: 0, width: 400, height: 56),
            "b": CGRect(x: 0, y: 64, width: 400, height: 56),
            "c": CGRect(x: 0, y: 128, width: 400, height: 56)
        ]
        var liveOrder = ["a", "b", "c"]
        var moveCount = 0
        let move: (ListReorderState.Destination) -> Void = { target in
            let source = liveOrder.firstIndex(of: "a")!
            let destination = liveOrder.firstIndex(of: target.itemID)!
            let insertion = destination + (target.after ? 1 : 0) - (source < destination ? 1 : 0)
            liveOrder.remove(at: source)
            liveOrder.insert("a", at: insertion)
            moveCount += 1
        }
        sorting.update(sourceID: "a", translation: CGSize(width: 0, height: 45), move: move)
        try check(liveOrder == ["b", "a", "c"] && sorting.drag != nil, "Rows must move before mouseUp")
        // Simulate geometry changing because a and b have animated to new slots.
        sorting.frames["a"] = CGRect(x: 0, y: 64, width: 400, height: 56)
        sorting.frames["b"] = CGRect(x: 0, y: 0, width: 400, height: 56)
        sorting.update(sourceID: "a", translation: CGSize(width: 0, height: 45), move: move)
        try check(moveCount == 1 && liveOrder == ["b", "a", "c"], "Still pointer caused a repeated swap")
        sorting.update(sourceID: "a", translation: CGSize(width: 0, height: 140), move: move)
        try check(liveOrder == ["b", "c", "a"], "Fast movement did not pass multiple rows")
        sorting.update(sourceID: "a", translation: CGSize(width: 0, height: 0), move: move)
        try check(liveOrder == ["a", "b", "c"], "Reversing the drag did not restore the starting position")
        sorting.cancel()
        try check(sorting.drag == nil && liveOrder == ["a", "b", "c"], "Ending the gesture changed the live order")
        sorting.update(sourceID: "deleted", translation: CGSize(width: 0, height: 100), move: move)
        try check(sorting.drag == nil, "Removed source remained draggable")
        let otherList = ListReorderState()
        try check(otherList.drag == nil && sorting.coordinateSpace != otherList.coordinateSpace, "Lists share gesture state")

        let folder = URL(fileURLWithPath: CommandLine.arguments[1])
        let output = URL(fileURLWithPath: CommandLine.arguments[2])
        let ac4Folder = URL(fileURLWithPath: CommandLine.arguments[3], isDirectory: true)
        let square = folder.appendingPathComponent("square_animated_artwork.mp4")
        let tall = folder.appendingPathComponent("tall_animated_artwork.mp4")
        for artwork in [square, tall] { try Data("companion video".utf8).write(to: artwork) }
        let model = ConversionModel()
        model.addInputURLs([folder, folder.appendingPathComponent("a.m4a"), square, tall])
        try await wait(model)
        try check(model.queueItems.count == 8 && model.renderableQueueItems.count == 3 && model.skippedTaskCount == 5,
                  "Mixed imports must retain every unique file: \(model.queueItems)")
        try check(model.waitingTaskCount == 3 && model.failedTaskCount == 0, "Skipped imports counted as pending or failed")
        try check(model.renderableQueueItems.filter { $0.codec != "Dolby TrueHD" }.allSatisfy { $0.codec == "E-AC-3 JOC" && $0.durationSeconds > 5 && $0.durationSeconds < 7 },
                  "Real JOC codec/duration metadata")
        try check(model.queueItems.first { $0.url.lastPathComponent == "pcm.ac4" }?.codec == "PCM",
                  "Codec guessed from extension instead of header")
        let trueHD = model.queueItems.first { $0.url.lastPathComponent == "lossless.thd" }!
        try check(trueHD.codec == "Dolby TrueHD" && trueHD.isRenderable &&
                  trueHD.audioTracks.first?.trueHDDecodeOption == "--truehd",
                  "TrueHD must be identified and routed to the lossless decoder")
        try check(model.queueItems.first { $0.url.lastPathComponent == "aac.m4a" }?.skipReason?.contains("AAC") == true,
                  "Rejected codec missing from the row reason")
        let alac = model.queueItems.first { $0.url.lastPathComponent == "alac.m4a" }!
        try check(alac.codec == "ALAC" && alac.skipReason == "ALAC（非杜比全景声音频）",
                  "Ordinary lossless audio must not be labeled temporarily unsupported")
        try check(model.queueItems.first { $0.url.lastPathComponent == "broken.m4a" }?.skipReason == "无法读取音轨信息",
                  "Corrupt file lost its reason")
        try check(model.status.isEmpty && model.hasInput, "Import left an unwanted summary or no eligible input")

        let drag = AtmosQueueReordering.dragProvider(itemID: alac.id, url: alac.url)
        let droppedURL = await withCheckedContinuation { (continuation: CheckedContinuation<URL?, Never>) in
            _ = drag.loadObject(ofClass: URL.self) { url, _ in continuation.resume(returning: url) }
        }
        try check(droppedURL == alac.url, "Queue drag must supply the URL representation accepted by the playlist")
        let draggedID = await withCheckedContinuation { (continuation: CheckedContinuation<Data?, Never>) in
            drag.loadDataRepresentation(forTypeIdentifier: "com.xiaoliya.spatools.render-queue-item") { data, _ in
                continuation.resume(returning: data)
            }
        }
        try check(draggedID == Data(alac.id.uuidString.utf8), "File URL representation broke queue reordering")

        var durationItem = AudioQueueItem(url: folder)
        for (seconds, expected) in [(1.0, "0分1秒"), (3599.9, "59分59秒"), (3600.0, "1小时0分0秒"), (3661.0, "1小时1分1秒")] {
            durationItem.durationSeconds = seconds
            try check(durationItem.durationText == expected, "Duration boundary: \(durationItem.durationText)")
        }
        durationItem.durationSeconds = .nan
        try check(durationItem.durationText == "时长未知", "Invalid duration")

        let a = model.queueItems.first { $0.url.lastPathComponent == "a.m4a" }!
        let b = model.queueItems.first { $0.url.lastPathComponent == "b.m4a" }!
        let skipped = model.queueItems.first { !$0.isRenderable }!
        let selected = model.selectedQueueItemID
        let originalOrder = model.queueItems.map(\.id)
        let firstID = originalOrder.first!, lastID = originalOrder.last!
        model.moveQueueItem(firstID, to: lastID, afterTarget: true)
        try check(model.queueItems.map(\.id) == Array(originalOrder.dropFirst()) + [firstID], "Drop after last queue row failed")
        model.moveQueueItem(firstID, to: lastID, afterTarget: true)
        try check(model.queueItems.last?.id == firstID, "Drop at the same queue insertion point changed order")
        model.moveQueueItem(firstID, to: originalOrder[1], afterTarget: false)
        try check(model.queueItems.map(\.id) == originalOrder && model.selectedQueueItemID == selected,
                  "Drop before first queue row changed source selection or failed to restore order")
        model.selectQueueItem(skipped.id)
        try check(model.selectedQueueItemID == selected, "Skipped file replaced the eligible render source")
        model.moveQueueItem(b.id, to: a.id)
        try check(model.renderableQueueItems.filter { $0.id != trueHD.id }.map(\.id) == [b.id, a.id] && model.selectedQueueItemID == selected,
                  "Queue move changed source selection or lost order")
        model.moveQueueItem(skipped.id, to: b.id)
        try check(model.queueItems.first?.id == skipped.id && model.queueItems.count == 8, "Skipped rows must also reorder")
        model.outputMultichannel = true
        model.outputADM = false
        model.selectAllMonoChannels(false)
        model.layout = RenderLayout.supported.first { $0.name == "2.0" }!
        model.chooseOutputFolder(output)
        try check(model.canRender, model.blockReason ?? model.status)
        let order = model.queueItems.map(\.id)
        model.requestRender()
        model.moveQueueItem(a.id, to: b.id)
        model.clearQueue()
        try check(model.queueItems.map(\.id) == order, "A running batch allowed queue changes")
        try await wait(model)
        try check(model.phase == .finished && model.completedTaskCount == 3 && model.skippedTaskCount == 5 && model.failedTaskCount == 0,
                  "Mixed queue did not finish only eligible files: \(model.status)\n\(model.outputLog)")
        let files = try FileManager.default.contentsOfDirectory(at: output, includingPropertiesForKeys: nil)
        try check(files.count == 3, "Skipped input generated an output")
        for file in files {
            let audio = try AVAudioFile(forReading: file)
            try check(audio.fileFormat.channelCount == 2 && audio.length > 48_000, "Invalid actual export")
        }
        let first = model.outputLog.range(of: "[准备] b.m4a")
        let second = model.outputLog.range(of: "[准备] a.m4a")
        try check(first != nil && second != nil && first!.lowerBound < second!.lowerBound,
                  "Renderer did not follow reordered eligible rows")
        for item in model.queueItems where !item.isRenderable {
            try check(item.status == "已跳过" && model.outputLog.contains("跳过 \(item.url.lastPathComponent)")
                      && !model.outputLog.contains("[准备] \(item.url.lastPathComponent)"), "Skipped file reached a renderer")
        }
        model.clearCompletedTasks()
        try check(model.queueItems.count == 5 && model.renderableQueueItems.isEmpty && !model.canRender && !model.hasInput,
                  "Clearing completed tasks removed skipped rows or kept a stale source")
        model.clearQueue()
        try check(model.queueItems.isEmpty && model.selectedQueueItemID == nil && model.inputURL == nil
                  && model.outputURL == nil && model.tracks.isEmpty && model.durationSeconds == 0
                  && model.phase == .idle && model.status.isEmpty && !model.canClearQueue,
                  "Clearing all left stale source, metadata or status")
        try check(FileManager.default.fileExists(atPath: alac.url.path), "Clearing the queue deleted source audio")

        let clearing = ConversionModel()
        clearing.addInputURLs([folder])
        try check(clearing.isFilteringInputs && clearing.canClearQueue, "Pending import cannot be cleared")
        clearing.clearQueue()
        clearing.addInputURLs([alac.url])
        try await wait(clearing)
        try check(clearing.queueItems.map(\.url) == [alac.url] && clearing.status.isEmpty,
                  "Cleared asynchronous import repopulated the queue or broke reimport")
        let rejectedOnly = ConversionModel()
        rejectedOnly.loadInput(folder.appendingPathComponent("pcm.ac4"))
        try await wait(rejectedOnly)
        try check(rejectedOnly.queueItems.count == 1 && rejectedOnly.skippedTaskCount == 1 && !rejectedOnly.canRender,
                  "Unsupported-only import must remain visible and disable rendering")
        try check(rejectedOnly.status.isEmpty, "Rejected-only import left an unwanted summary")

        let imsURL = ac4Folder.appendingPathComponent("AC4IMS.ac4")
        let l3URL = ac4Folder.appendingPathComponent("AC4L3.mp4")
        let l4URL = ac4Folder.appendingPathComponent("AC4L4.mp4")
        let ac4Queue = ConversionModel()
        ac4Queue.addInputURLs([imsURL, l3URL, l4URL])
        try await wait(ac4Queue)
        try check(ac4Queue.queueItems.count == 3, "AC-4 samples did not all enter the Atmos queue")
        let ims = ac4Queue.queueItems.first { $0.url == imsURL }!
        let l3 = ac4Queue.queueItems.first { $0.url == l3URL }!
        let l4 = ac4Queue.queueItems.first { $0.url == l4URL }!
        try check(ims.codec == "AC-4 IMS" && ims.ac4MinimalCompatibilityLevel == 0
                  && ims.skipReason == nil && ims.isRenderable,
                  "IMS was not made available on its dedicated Dolby AC-4 IMS route: \(ims)")
        try check(l3.codec == "AC-4 L3" && l3.audioTracks.first?.codec == "AC-4 L3"
                  && l3.ac4MinimalCompatibilityLevel == 3 && l3.isRenderable,
                  "L3 queue/profile label or A-JOC route was lost: \(l3)")
        try check(l4.codec == "AC-4 L4" && l4.audioTracks.first?.codec == "AC-4 L4"
                  && l4.ac4MinimalCompatibilityLevel == 4 && l4.isRenderable,
                  "L4 queue/profile label or A-JOC route was lost: \(l4)")
        try check(ac4Queue.isAC4IMSInput && ac4Queue.engine == .dolbyReferencePlayer
                  && ac4Queue.outputMode == .speakerLayout && ac4Queue.layout.name == "2.0"
                  && ac4Queue.availableSpeakerEngines == [.dolbyAC4IMS]
                  && ac4Queue.availableLayouts.map(\.name) == ["2.0"]
                  && ac4Queue.plannedExportURLs(for: imsURL).count == 1,
                  "IMS engine/output/layout selection was not restricted to Dolby AC-4 IMS 2.0")
        try check(ac4Queue.blockReason?.contains("不同 AC-4 呈现不能混合渲染") == true,
                  "Mixed IMS/L3/L4 queue was not rejected")

        // Exercise the IMS export path and verify that its streamed Float32 PCM
        // becomes an ordinary, two-channel 48 kHz WAV file.
        let imsOnly = ConversionModel()
        imsOnly.addInputURLs([imsURL])
        try await wait(imsOnly)
        let imsOutput = output.appendingPathComponent("ac4-ims", isDirectory: true)
        try FileManager.default.createDirectory(at: imsOutput, withIntermediateDirectories: true)
        imsOnly.chooseOutputFolder(imsOutput)
        try check(imsOnly.canRender, imsOnly.blockReason ?? "AC-4 IMS 2.0 export was disabled")
        imsOnly.requestRender()
        try await wait(imsOnly)
        try check(imsOnly.phase == .finished && imsOnly.completedTaskCount == 1,
                  "AC-4 IMS 2.0 export failed: \(imsOnly.status)\n\(imsOnly.outputLog)")
        let imsFiles = try FileManager.default.contentsOfDirectory(at: imsOutput, includingPropertiesForKeys: nil)
        try check(imsFiles.count == 1, "AC-4 IMS export did not publish exactly one WAV")
        let imsAudio = try AVAudioFile(forReading: imsFiles[0])
        try check(imsAudio.fileFormat.channelCount == 2 && imsAudio.fileFormat.sampleRate == 48_000 && imsAudio.length > 0,
                  "AC-4 IMS export was not stereo 48 kHz PCM")

        // Selecting an L3 source switches the page to ADM-only Dolby A-JOC.
        ac4Queue.outputMultichannel = false
        ac4Queue.selectAllMonoChannels(false)
        ac4Queue.outputADM = true
        ac4Queue.admEngine = .ac4AJOC
        let ac4Output = output.appendingPathComponent("ac4", isDirectory: true)
        try FileManager.default.createDirectory(at: ac4Output, withIntermediateDirectories: true)
        ac4Queue.chooseOutputFolder(ac4Output)
        ac4Queue.removeQueueItem(ims.id)
        ac4Queue.removeQueueItem(l4.id)
        try check(ac4Queue.isAC4AJOCInput && ac4Queue.outputMode == .speakerLayout
                  && ac4Queue.availableSpeakerEngines.isEmpty
                  && ac4Queue.availableADMEngines == [.ac4AJOC],
                  "L3 was not restricted to the Dolby A-JOC ADM route")
        try check(ac4Queue.canRender, ac4Queue.blockReason ?? "AC-4 L3/L4 were not enabled for the A-JOC ADM export")
        try check(ac4Queue.renderableQueueItems.map(\.url) == [l3URL], "AC-4 export did not isolate the selected L3 sample")
        ac4Queue.requestRender()
        try await wait(ac4Queue)
        try check(ac4Queue.phase == .finished && ac4Queue.completedTaskCount == 1 && ac4Queue.failedTaskCount == 0,
                  "Real AC-4 A-JOC queue export failed: \(ac4Queue.status)\n\(ac4Queue.outputLog)")
        let ac4Files = try FileManager.default.contentsOfDirectory(at: ac4Output, includingPropertiesForKeys: nil)
        try check(ac4Files.count == 1 && ac4Files[0].lastPathComponent.contains("AC4L3_AC4_AJOC_ADM"),
                  "AC-4 A-JOC export was not published with its dedicated name")
        let ac4Audio = try AVAudioFile(forReading: ac4Files[0])
        try check(ac4Audio.fileFormat.channelCount >= 24 && ac4Audio.length >= 4_800_000,
                  "AC-4 A-JOC export is missing object PCM: channels=\(ac4Audio.fileFormat.channelCount), frames=\(ac4Audio.length)")
        let ac4ADM = try ADMBWFInput(url: ac4Files[0])
        try check(ac4ADM?.chunks["dbmd"]?.size ?? 0 > 0,
                  "AC-4 A-JOC export is missing Dolby Atmos dbmd metadata")
        try check(ac4Queue.outputLog.contains("不经过 DRP") && ac4Queue.queueItems.first?.status == "已完成",
                  "AC-4 route did not report its independent decoder or successful queue result")
        try check(ac4Queue.outputLog.contains("AC-4 映射告警（warp_mode）")
                  && ac4Queue.outputLog.contains("warp_mode=3")
                  && ac4Queue.outputLog.contains("preserves the original object positions"),
                  "Reserved AC-4 warp_mode was not clearly reported while preserving raw positions: \(ac4Queue.outputLog)")
        print("PASS Atmos queue: AC-4 IMS 2.0 Dolby AC-4 IMS export and L3/L4 Dolby A-JOC ADM routing alongside queue regressions")
    }

    @MainActor static func runTrueHD() async throws {
        let output = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
        let inputs = CommandLine.arguments.dropFirst(3).map { URL(fileURLWithPath: $0) }
        try check(inputs.count == 3, "Provide object-based Atmos, CBI and ordinary TrueHD fixtures")
        for (input, layoutName) in zip(inputs, ["7.1.4", "7.1", "5.1"]) {
            let plain = layoutName == "5.1"
            let cbi = layoutName == "7.1"
            let expectedFormat = plain ? RenderEngine.dolbyTrueHD.title : (cbi ? TrueHDInput.cbiFormat : TrueHDInput.atmosFormat)
            let model = ConversionModel()
            let destination = output.appendingPathComponent(layoutName, isDirectory: true)
            try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
            model.loadInput(input)
            try await wait(model)
            try check(model.renderableQueueItems.first?.codec == expectedFormat,
                      "TrueHD track was misclassified or skipped")
            try check(model.availableSpeakerEngines == [.dolbyTrueHD] && !model.outputADM,
                      "TrueHD did not select the Dolby TrueHD speaker route")
            if cbi {
                try check(model.availableLayouts == TrueHDInput.cbiLayouts, "CBI export showed unsupported layouts")
                model.layout = RenderLayout.supported.first { $0.name == "9.1.6" }!
                try check(!model.canRender, "Unsupported CBI layout could be exported")
            }
            model.outputMultichannel = true
            model.selectAllMonoChannels(cbi)
            model.layout = RenderLayout.supported.first { $0.name == layoutName }!
            model.chooseOutputFolder(destination)
            try check(model.canRender, model.blockReason ?? model.status)
            model.requestRender()
            try await wait(model)
            try check(model.completedTaskCount == 1, "TrueHD export failed: \(model.outputLog)")
            let files = try FileManager.default.contentsOfDirectory(at: destination, includingPropertiesForKeys: nil)
            let monoNames = Set(RenderFileNaming.channelFiles(input: input, layout: model.layout).map(\.lastPathComponent))
            try check(files.count == (cbi ? 9 : 1), "Unexpected number of exported WAVs")
            guard let multichannel = files.first(where: { !monoNames.contains($0.lastPathComponent) }) else {
                throw CocoaError(.fileReadNoSuchFile)
            }
            let audio = try AVAudioFile(forReading: multichannel)
            try check(audio.fileFormat.channelCount == model.layout.channels &&
                      audio.fileFormat.sampleRate == (plain ? 96_000 : 48_000) && audio.length > 0, "Invalid TrueHD WAV")
        }
        print("PASS object-based and CBI TrueHD Atmos conversion queue")
    }

    static func main() {
        NSApplication.shared.setActivationPolicy(.prohibited)
        Task { @MainActor in
            do {
                if CommandLine.arguments.dropFirst().first == "--truehd" { try await runTrueHD() }
                else { try await run() }
                exit(0)
            }
            catch { print("FAIL Atmos queue: \(error)"); exit(1) }
        }
        NSApplication.shared.run()
    }
}
