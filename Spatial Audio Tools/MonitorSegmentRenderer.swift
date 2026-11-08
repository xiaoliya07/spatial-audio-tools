import AppKit
import AVFoundation
import SceneKit

/// Created on the main actor, then owned exclusively by one rendering task.
/// All mutable nodes, geometry, materials, lights and cameras are detached.
final class MonitorRenderSegment: @unchecked Sendable {
    let startFrame: Int
    let scene: SCNScene
    let camera: SCNNode
    let frames: [[SCNNode]]
    let antialiasing: SCNAntialiasingMode
    let renderSize: CGSize

    init(startFrame: Int, scene: SCNScene, camera: SCNNode,
         frames: [[SCNNode]], antialiasing: SCNAntialiasingMode, renderSize: CGSize) {
        self.startFrame = startFrame
        self.scene = scene
        self.camera = camera
        self.frames = frames
        self.antialiasing = antialiasing
        self.renderSize = renderSize
    }

    func render(to url: URL, width: Int, height: Int, fps: Int) async throws -> URL {
        let renderer = SCNRenderer(device: nil, options: nil)
        renderer.scene = scene
        renderer.pointOfView = camera
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width, AVVideoHeightKey: height
        ])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height
        ])
        guard writer.canAdd(input) else { throw CocoaError(.fileWriteUnknown) }
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        writer.startSession(atSourceTime: .zero)
        do {
            var previous: [SCNNode] = []
            for (offset, nodes) in frames.enumerated() {
                try Task.checkCancellation()
                while !input.isReadyForMoreMediaData {
                    guard writer.status == .writing else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
                    try await Task.sleep(for: .milliseconds(2))
                }
                let pixel: CVPixelBuffer = try autoreleasepool {
                    for node in previous { node.removeFromParentNode() }
                    for node in nodes { scene.rootNode.addChildNode(node) }
                    previous = nodes
                    var buffer: CVPixelBuffer?
                    guard let pool = adaptor.pixelBufferPool,
                          CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer) == kCVReturnSuccess,
                          let buffer else { throw CocoaError(.fileWriteUnknown) }
                    let image = renderer.snapshot(atTime: Double(startFrame + offset) / Double(fps),
                        with: renderSize, antialiasingMode: antialiasing)
                    guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
                        throw CocoaError(.fileWriteUnknown)
                    }
                    CVPixelBufferLockBaseAddress(buffer, [])
                    defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
                    guard let context = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: width, height: height,
                        bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue |
                        CGBitmapInfo.byteOrder32Little.rawValue) else { throw CocoaError(.fileWriteUnknown) }
                    context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
                    return buffer
                }
                guard adaptor.append(pixel, withPresentationTime: CMTime(value: Int64(offset), timescale: Int32(fps))) else {
                    throw writer.error ?? CocoaError(.fileWriteUnknown)
                }
            }
            input.markAsFinished()
            writer.endSession(atSourceTime: CMTime(value: Int64(frames.count), timescale: Int32(fps)))
            await writer.finishWriting()
            guard writer.status == .completed else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
            return url
        } catch {
            writer.cancelWriting()
            throw error
        }
    }
}

enum MonitorSegmentRenderer {
    @MainActor
    static func export(player: PlaybackModel, canvas: SpeakerRoomSceneCanvas,
                       duration: Double, width: Int, height: Int, fps: Int, directory: URL,
                       progress: @MainActor (Double, String) -> Void) async throws -> [URL] {
        let frameCount = max(1, Int(ceil(duration * Double(fps))))
        let segmentSize = fps * 2
        let segmentCount = (frameCount + segmentSize - 1) / segmentSize
        let origin = CACurrentMediaTime()
        var results: [Int: URL] = [:]
        var completedFrames = 0
        var pending = 0
        var sawObjects = false
        try await withThrowingTaskGroup(of: (Int, URL, Int).self) { group in
            for start in stride(from: 0, to: frameCount, by: segmentSize) {
                try Task.checkCancellation()
                // Bound scene copies and concurrent GPU/encoder work to two
                // segments. Visibility and motion advance once, in source order.
                if pending == 2, let (index, url, count) = try await group.next() {
                    results[index] = url
                    completedFrames += count
                    pending -= 1
                }
                let count = min(segmentSize, frameCount - start)
                progress(Double(completedFrames) / Double(frameCount),
                         "正在准备第 \(start / segmentSize + 1)/\(segmentCount) 段，后台并行渲染…")
                let frames = try await player.monitorExportFrames(startFrame: start, count: count, duration: duration, fps: fps)
                sawObjects = sawObjects || frames.contains { !$0.isEmpty }
                let segment = try canvas.makeExportSegment(startFrame: start, frames: frames, fps: fps, origin: origin)
                let url = directory.appendingPathComponent("segment-\(start).mp4")
                group.addTask {
                    let output = try await segment.render(to: url, width: width, height: height, fps: fps)
                    return (start, output, count)
                }
                pending += 1
                await Task.yield()
            }
            while let (index, url, count) = try await group.next() {
                results[index] = url
                completedFrames += count
                progress(Double(completedFrames) / Double(frameCount), "正在完成并行渲染…")
            }
        }
        guard sawObjects || player.isAudioVivid || player.isMPEGH else {
            throw NSError(domain: "MonitorVideoExport", code: -8,
                userInfo: [NSLocalizedDescriptionKey: "监视器没有解析出可导出的 Object，已停止以避免生成空视频"])
        }
        return results.sorted { $0.key < $1.key }.map(\.value)
    }

    /// Insert in source order regardless of worker completion order. Passthrough
    /// preserves encoded frames and avoids a second full video encode.
    static func assemble(segments: [URL], source: URL?, duration: Double, to output: URL) async throws {
        let composition = AVMutableComposition()
        guard let video = composition.addMutableTrack(withMediaType: .video,
            preferredTrackID: kCMPersistentTrackID_Invalid) else { throw CocoaError(.fileWriteUnknown) }
        var cursor = CMTime.zero
        for segment in segments {
            let asset = AVURLAsset(url: segment)
            guard let track = try await asset.loadTracks(withMediaType: .video).first else {
                throw CocoaError(.fileReadCorruptFile)
            }
            let range = try await track.load(.timeRange)
            try video.insertTimeRange(range, of: track, at: cursor)
            cursor = CMTimeAdd(cursor, range.duration)
        }
        let outputDuration = CMTimeMinimum(cursor, CMTime(seconds: duration, preferredTimescale: 60_000))
        if let source {
            let asset = AVURLAsset(url: source)
            if let track = try await asset.loadTracks(withMediaType: .audio).first {
                guard let audio = composition.addMutableTrack(withMediaType: .audio,
                    preferredTrackID: kCMPersistentTrackID_Invalid) else { throw CocoaError(.fileWriteUnknown) }
                let range = try await track.load(.timeRange)
                try audio.insertTimeRange(CMTimeRange(start: range.start,
                    duration: CMTimeMinimum(range.duration, outputDuration)), of: track, at: .zero)
            }
        }
        guard let exporter = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough) else {
            throw CocoaError(.fileWriteUnknown)
        }
        exporter.timeRange = CMTimeRange(start: .zero, duration: outputDuration)
        try await exporter.export(to: output, as: .mp4)
    }
}
