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
        let square = folder.appendingPathComponent("square_animated_artwork.mp4")
        let tall = folder.appendingPathComponent("tall_animated_artwork.mp4")
        for artwork in [square, tall] { try Data("companion video".utf8).write(to: artwork) }
        let model = ConversionModel()
        model.addInputURLs([folder, folder.appendingPathComponent("a.m4a"), square, tall])
        try await wait(model)
        try check(model.queueItems.count == 8 && model.renderableQueueItems.count == 2 && model.skippedTaskCount == 6,
                  "Mixed imports must retain every unique file: \(model.queueItems)")
        try check(model.waitingTaskCount == 2 && model.failedTaskCount == 0, "Skipped imports counted as pending or failed")
        try check(model.renderableQueueItems.allSatisfy { $0.codec == "E-AC-3 JOC" && $0.durationSeconds > 5 && $0.durationSeconds < 7 },
                  "Real JOC codec/duration metadata")
        try check(model.queueItems.first { $0.url.lastPathComponent == "pcm.ac4" }?.codec == "PCM",
                  "Codec guessed from extension instead of header")
        try check(model.queueItems.first { $0.url.lastPathComponent == "lossless.thd" }?.codec == "Dolby TrueHD",
                  "TrueHD must be identified independently of rendering support")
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
        try check(model.renderableQueueItems.map(\.id) == [b.id, a.id] && model.selectedQueueItemID == selected,
                  "Queue move changed source selection or lost order")
        model.moveQueueItem(skipped.id, to: b.id)
        try check(model.queueItems.first?.id == skipped.id && model.queueItems.count == 8, "Skipped rows must also reorder")
        model.outputMultichannel = true
        model.outputADM = false
        model.selectAllMonoChannels(false)
        model.layout = RenderLayout.supported.first { $0.name == "5.1" }!
        model.chooseOutputFolder(output)
        try check(model.canRender, model.blockReason ?? model.status)
        let order = model.queueItems.map(\.id)
        model.requestRender()
        model.moveQueueItem(a.id, to: b.id)
        model.clearQueue()
        try check(model.queueItems.map(\.id) == order, "A running batch allowed queue changes")
        try await wait(model)
        try check(model.phase == .finished && model.completedTaskCount == 2 && model.skippedTaskCount == 6 && model.failedTaskCount == 0,
                  "Mixed queue did not finish only eligible files: \(model.status)\n\(model.outputLog)")
        let files = try FileManager.default.contentsOfDirectory(at: output, includingPropertiesForKeys: nil)
        try check(files.count == 2, "Skipped input generated an output")
        for file in files {
            let audio = try AVAudioFile(forReading: file)
            try check(audio.fileFormat.channelCount == 6 && audio.length > 48_000, "Invalid actual export")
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
        try check(model.queueItems.count == 6 && model.renderableQueueItems.isEmpty && !model.canRender && !model.hasInput,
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
        print("PASS queue: header codecs (JOC/PCM/AAC/ALAC/TrueHD), duration boundaries, rejected/corrupt retention, no import summaries, dual drag representations, duplicates, reorder, batch lock, real ordered exports, skipped outputs, clear all and pending-import invalidation")
    }

    static func main() {
        NSApplication.shared.setActivationPolicy(.prohibited)
        Task { @MainActor in
            do { try await run(); exit(0) }
            catch { print("FAIL Atmos queue: \(error)"); exit(1) }
        }
        NSApplication.shared.run()
    }
}
