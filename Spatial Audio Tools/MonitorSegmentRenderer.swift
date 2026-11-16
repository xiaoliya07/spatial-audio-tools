import AppKit
import AVFoundation
import SceneKit
import SwiftUI
import os
import Metal
import VideoToolbox

private final class PendingMonitorFrame: @unchecked Sendable {
    let pixel: CVPixelBuffer
    let time: CMTime
    let command: MTLCommandBuffer
    let texture: CVMetalTexture
    let submittedAt: CFTimeInterval

    init(pixel: CVPixelBuffer, time: CMTime, command: MTLCommandBuffer,
         texture: CVMetalTexture, submittedAt: CFTimeInterval) {
        self.pixel = pixel
        self.time = time
        self.command = command
        self.texture = texture
        self.submittedAt = submittedAt
    }

    func waitForCompletion() async {
        await command.completed()
    }
}

/// Created on the main actor, then owned exclusively by one rendering task.
/// All mutable nodes, geometry, materials, lights and cameras are detached.
final class MonitorRenderSegment: @unchecked Sendable {
    let startFrame: Int
    let scene: SCNScene
    let camera: SCNNode
    let frames: [[SCNNode]]
    let antialiasing: SCNAntialiasingMode
    let backgroundComponents: [CGFloat]
    let monitorAspectRatio: Double

    init(startFrame: Int, scene: SCNScene, camera: SCNNode,
         frames: [[SCNNode]], antialiasing: SCNAntialiasingMode,
         backgroundComponents: [CGFloat], monitorAspectRatio: Double) {
        self.startFrame = startFrame
        self.scene = scene
        self.camera = camera
        self.frames = frames
        self.antialiasing = antialiasing
        self.backgroundComponents = backgroundComponents
        self.monitorAspectRatio = monitorAspectRatio
    }

    @concurrent
    func render(to url: URL, width: Int, height: Int, fps: Int) async throws -> URL {
        guard let device = MTLCreateSystemDefaultDevice(),
              let commandQueue = device.makeCommandQueue() else {
            throw NSError(domain: "MonitorVideoExport", code: -12,
                          userInfo: [NSLocalizedDescriptionKey: "当前设备没有可用的 Metal GPU"])
        }
        let renderer = SCNRenderer(device: device, options: nil)
        renderer.scene = scene; renderer.pointOfView = camera
        let ciContext = CIContext(mtlCommandQueue: commandQueue, options: [.cacheIntermediates: false])
        // Sampling an sRGB Metal texture already decodes it to linear RGB.
        // Tell Core Image those samples are linear so it does not decode them
        // twice; the final render encodes to sRGB for the video pixel buffer.
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let sceneColorSpace = CGColorSpace(name: CGColorSpace.linearSRGB) else { throw CocoaError(.fileReadUnknown) }
        let requestedSampleCount = antialiasing == .multisampling4X ? 4 :
            (antialiasing == .multisampling2X ? 2 : 1)
        let maxInFlightFrames = width * height >= 8_000_000 ? 2 : 3
        var renderTextures: [MTLTexture] = []
        for _ in 0..<maxInFlightFrames {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm_srgb,
                width: width, height: height, mipmapped: false)
            descriptor.usage = [.renderTarget, .shaderRead]
            descriptor.storageMode = .shared
            guard let texture = device.makeTexture(descriptor: descriptor) else {
                throw NSError(domain: "MonitorVideoExport", code: -16,
                              userInfo: [NSLocalizedDescriptionKey: "无法分配 sRGB GPU 渲染纹理"])
            }
            renderTextures.append(texture)
        }
        var multisampleTextures: [MTLTexture] = []
        if requestedSampleCount > 1 {
            for _ in 0..<maxInFlightFrames {
                let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm_srgb,
                    width: width, height: height, mipmapped: false)
                descriptor.textureType = .type2DMultisample
                descriptor.sampleCount = requestedSampleCount
                descriptor.usage = .renderTarget
                descriptor.storageMode = .private
                guard let texture = device.makeTexture(descriptor: descriptor) else {
                    multisampleTextures.removeAll()
                    break
                }
                multisampleTextures.append(texture)
            }
        }
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width, AVVideoHeightKey: height,
            AVVideoEncoderSpecificationKey: [
                kVTVideoEncoderSpecification_EnableHardwareAcceleratedVideoEncoder as String: true
            ]
        ])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferMetalCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:]
        ])
        guard writer.canAdd(input) else { throw CocoaError(.fileWriteUnknown) }
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        writer.startSession(atSourceTime: .zero)
        var textureCache: CVMetalTextureCache?
        guard CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, device, nil, &textureCache) == kCVReturnSuccess,
              let textureCache else { throw CocoaError(.fileWriteUnknown) }
        var encodedFrameCount = 0
        var completedGPUSeconds = 0.0
        var pending: [PendingMonitorFrame] = []
        do {
            let extent = CGRect(x: 0, y: 0, width: width, height: height)
            let available = extent
            let outputAspect = available.width / available.height
            let contentRect: CGRect
            if outputAspect > monitorAspectRatio {
                let fittedWidth = available.height * monitorAspectRatio
                contentRect = CGRect(x: available.midX - fittedWidth / 2, y: available.minY,
                                     width: fittedWidth, height: available.height)
            } else {
                let fittedHeight = available.width / monitorAspectRatio
                contentRect = CGRect(x: available.minX, y: available.midY - fittedHeight / 2,
                                     width: available.width, height: fittedHeight)
            }
            let background = CIImage(color: CIColor(red: backgroundComponents[0],
                green: backgroundComponents[1], blue: backgroundComponents[2],
                alpha: backgroundComponents[3])).cropped(to: extent)
            // The room silhouette is static within a segment. Bake its shadow
            // once on the GPU instead of blurring every video frame.
            let shadowDescriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm,
                width: width, height: height, mipmapped: false)
            shadowDescriptor.usage = [.shaderRead, .shaderWrite, .renderTarget]
            guard let shadowTexture = device.makeTexture(descriptor: shadowDescriptor),
                  let shadowCommand = commandQueue.makeCommandBuffer() else { throw CocoaError(.fileWriteUnknown) }
            let shadowPass = MTLRenderPassDescriptor()
            shadowPass.colorAttachments[0].texture = multisampleTextures.first ?? renderTextures[0]
            shadowPass.colorAttachments[0].loadAction = .clear
            shadowPass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0)
            if let multisample = multisampleTextures.first {
                shadowPass.colorAttachments[0].texture = multisample
                shadowPass.colorAttachments[0].resolveTexture = renderTextures[0]
                shadowPass.colorAttachments[0].storeAction = .multisampleResolve
            } else {
                shadowPass.colorAttachments[0].storeAction = .store
            }
            renderer.render(atTime: Double(startFrame) / Double(fps), viewport: contentRect,
                            commandBuffer: shadowCommand, passDescriptor: shadowPass)
            guard let roomImage = CIImage(mtlTexture: renderTextures[0], options: [.colorSpace: sceneColorSpace]) else {
                throw CocoaError(.fileWriteUnknown)
            }
            let logicalScale = CGFloat(height) / 450
            let shadow = roomImage.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: 0, y: 0, z: 0, w: 0),
                "inputGVector": CIVector(x: 0, y: 0, z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: 0, w: 0),
                "inputAVector": CIVector(x: 0, y: 0, z: 0, w: MonitorSurfaceShadowStyle.opacity)
            ]).applyingFilter("CIGaussianBlur", parameters: [
                kCIInputRadiusKey: MonitorSurfaceShadowStyle.radius * logicalScale
            ]).transformed(by: CGAffineTransform(translationX: 0,
                y: -MonitorSurfaceShadowStyle.verticalOffset * logicalScale)).cropped(to: extent)
            ciContext.render(shadow, to: shadowTexture, commandBuffer: shadowCommand,
                             bounds: extent, colorSpace: colorSpace)
            shadowCommand.commit()
            guard let bakedShadow = CIImage(mtlTexture: shadowTexture, options: [.colorSpace: colorSpace]) else {
                throw CocoaError(.fileWriteUnknown)
            }
            let shadowedBackground = bakedShadow.composited(over: background)

            func appendCompleted(_ frame: PendingMonitorFrame) async throws {
                await frame.waitForCompletion()
                completedGPUSeconds += CACurrentMediaTime() - frame.submittedAt
                guard frame.command.status == .completed else {
                    throw frame.command.error ?? CocoaError(.fileWriteUnknown)
                }
                while !input.isReadyForMoreMediaData {
                    guard writer.status == .writing else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
                    try await Task.sleep(for: .milliseconds(2))
                }
                guard adaptor.append(frame.pixel, withPresentationTime: frame.time) else {
                    throw writer.error ?? CocoaError(.fileWriteUnknown)
                }
                encodedFrameCount += 1
            }

            var previous: [SCNNode] = []
            for (offset, nodes) in frames.enumerated() {
                try Task.checkCancellation()
                if pending.count >= maxInFlightFrames, let oldest = pending.first {
                    pending.removeFirst()
                    try await appendCompleted(oldest)
                }
                let pixel: CVPixelBuffer = try autoreleasepool {
                    SCNTransaction.begin()
                    SCNTransaction.disableActions = true
                    for node in previous { node.removeFromParentNode() }
                    for node in nodes { scene.rootNode.addChildNode(node) }
                    previous = nodes
                    SCNTransaction.commit()
                    SCNTransaction.flush()
                    var buffer: CVPixelBuffer?
                    guard let pool = adaptor.pixelBufferPool,
                          CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer) == kCVReturnSuccess,
                          let buffer else { throw CocoaError(.fileWriteUnknown) }
                    var outputTextureReference: CVMetalTexture?
                    guard CVMetalTextureCacheCreateTextureFromImage(kCFAllocatorDefault, textureCache, buffer, nil,
                        .bgra8Unorm, width, height, 0, &outputTextureReference) == kCVReturnSuccess,
                        let outputTextureReference,
                        let outputTexture = CVMetalTextureGetTexture(outputTextureReference),
                        let commandBuffer = commandQueue.makeCommandBuffer() else { throw CocoaError(.fileWriteUnknown) }
                    let pass = MTLRenderPassDescriptor()
                    guard let attachment = pass.colorAttachments[0] else { throw CocoaError(.fileWriteUnknown) }
                    let renderTexture = renderTextures[offset % maxInFlightFrames]
                    let multisampleTexture = multisampleTextures.isEmpty ? nil :
                        multisampleTextures[offset % multisampleTextures.count]
                    attachment.texture = multisampleTexture ?? renderTexture
                    attachment.loadAction = .clear
                    attachment.clearColor = MTLClearColorMake(0, 0, 0, 0)
                    if multisampleTexture != nil {
                        attachment.resolveTexture = renderTexture
                        attachment.storeAction = .multisampleResolve
                    } else {
                        attachment.storeAction = .store
                    }
                    renderer.render(atTime: Double(startFrame + offset) / Double(fps),
                                    viewport: contentRect, commandBuffer: commandBuffer, passDescriptor: pass)
                    guard let source = CIImage(mtlTexture: renderTexture, options: [.colorSpace: sceneColorSpace]) else {
                        throw CocoaError(.fileWriteUnknown)
                    }
                    ciContext.render(source.composited(over: shadowedBackground).cropped(to: extent),
                        to: outputTexture, commandBuffer: commandBuffer, bounds: extent, colorSpace: colorSpace)
                    commandBuffer.commit()
                    pending.append(PendingMonitorFrame(pixel: buffer,
                        time: CMTime(value: Int64(offset), timescale: Int32(fps)), command: commandBuffer,
                        texture: outputTextureReference, submittedAt: CACurrentMediaTime()))
                    return buffer
                }
                _ = pixel
            }
            while let oldest = pending.first {
                pending.removeFirst()
                try await appendCompleted(oldest)
            }
            input.markAsFinished()
            writer.endSession(atSourceTime: CMTime(value: Int64(frames.count), timescale: Int32(fps)))
            await writer.finishWriting()
            guard writer.status == .completed else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
            Logger(subsystem: "com.xiaoliya.spatools", category: "MonitorVideoExport")
                .info("Metal render/encode pipeline: frames=\(encodedFrameCount, privacy: .public), queuedGPUTime=\(completedGPUSeconds, privacy: .public)s, inFlight=\(maxInFlightFrames, privacy: .public)")
            return url
        } catch {
            writer.cancelWriting()
            throw error
        }
    }
}

enum MonitorSegmentRenderer {
    static func decodeEAC3JOCStereoAudio(source: URL, in work: URL) async throws -> URL {
        guard let resources = Bundle.main.resourceURL else { throw CocoaError(.fileReadNoSuchFile) }
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        // The helper selects its container demux path from the file extension.
        // Preserve .m4a/.mp4 here; renaming a container to .eac3 makes it parse
        // the container bytes as a raw elementary stream.
        let sourceExtension = source.pathExtension.isEmpty ? "eac3" : source.pathExtension
        let input = work.appendingPathComponent("source.\(sourceExtension)")
        let wav = work.appendingPathComponent("stereo.wav")
        do { try FileManager.default.linkItem(at: source, to: input) }
        catch { try FileManager.default.copyItem(at: source, to: input) }
        let dolbyRoot = resources.appendingPathComponent("DRPCore")
        try await runTool(resources.appendingPathComponent("eac3dec_helper"), arguments: [
            "--dolby-root", dolbyRoot.path, "--track", "0", "--format", "S32LE",
            input.path, wav.path, "2.0"
        ], workingDirectory: work)
        return wav
    }

    static func muxStereoAudio(_ wav: URL, into silentVideo: URL, to output: URL,
                               duration: Double) async throws {
        guard let resources = Bundle.main.resourceURL else { throw CocoaError(.fileReadNoSuchFile) }
        try await runTool(resources.appendingPathComponent("OpenJOC/ffmpeg"), arguments: [
            "-hide_banner", "-nostdin", "-v", "error", "-y",
            "-i", silentVideo.path, "-i", wav.path,
            "-map", "0:v:0", "-map", "1:a:0", "-c:v", "copy",
            "-af", "apad,atrim=duration=\(duration),asetpts=PTS-STARTPTS",
            "-t", String(duration), "-c:a", "aac", "-b:a", "256k",
            "-movflags", "+faststart", output.path
        ])
    }

    private static func runTool(_ executable: URL, arguments: [String],
                                workingDirectory: URL? = nil) async throws {
        try await Task.detached(priority: .utility) {
            let process = Process()
            process.executableURL = executable
            process.arguments = arguments
            if let workingDirectory { process.currentDirectoryURL = workingDirectory }
            process.standardOutput = FileHandle.nullDevice
            let diagnostics = Pipe()
            process.standardError = diagnostics
            try process.run()
            let diagnosticData = diagnostics.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationReason == .exit, process.terminationStatus == 0 else {
                let details = String(data: diagnosticData, encoding: .utf8)?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let reason: String
                if process.terminationReason == .uncaughtSignal {
                    reason = "收到信号 \(process.terminationStatus)"
                } else {
                    reason = "退出码 \(process.terminationStatus)"
                }
                let message = [
                    "音频解码或封装工具执行失败（\(executable.lastPathComponent)，\(reason)）",
                    details.isEmpty ? nil : details
                ].compactMap { $0 }.joined(separator: "\n")
                throw NSError(domain: "MonitorVideoExport", code: Int(process.terminationStatus),
                    userInfo: [NSLocalizedDescriptionKey: message])
            }
        }.value
    }

    @MainActor
    static func export(player: PlaybackModel, canvas: SpeakerRoomSceneCanvas,
                       duration: Double, width: Int, height: Int, fps: Int, directory: URL,
                       viewpoint: SpeakerMonitorViewpoint.Orbit? = nil,
                       backgroundColor: NSColor? = nil,
                       colorScheme: ColorScheme = .dark,
                       progress: @MainActor (Double, String, Int, Int) -> Void) async throws -> [URL] {
        let originalScheme = canvas.currentColorScheme
        let originalTransparent = canvas.hasTransparentBackground
        let defaultBackground = colorScheme == .light
            ? NSColor(srgbRed: 0.94, green: 0.94, blue: 0.95, alpha: 1)
            : NSColor(srgbRed: 26.0 / 255.0, green: 25.0 / 255.0, blue: 29.0 / 255.0, alpha: 1)
        let resolvedBackground = (backgroundColor ?? defaultBackground).usingColorSpace(.sRGB) ?? defaultBackground
        let backgroundComponents: [CGFloat] = [resolvedBackground.redComponent,
            resolvedBackground.greenComponent, resolvedBackground.blueComponent, resolvedBackground.alphaComponent]
        canvas.updateSurfaceColor(for: colorScheme, transparent: false)
        // A stable logical height keeps framing and number sizes independent
        // of the app window and export resolution, while matching video aspect.
        canvas.setExportViewport(CGSize(width: 450 * Double(width) / Double(height), height: 450))
        if let viewpoint { canvas.prepareExportViewpoint(viewpoint) }
        Logger(subsystem: "com.xiaoliya.spatools", category: "MonitorVideoExport")
            .info("Rendering monitor video at \(width)x\(height), \(fps) fps, duration \(duration, privacy: .public) seconds")
        defer {
            canvas.updateSurfaceColor(for: originalScheme, transparent: originalTransparent)
            canvas.setExportViewport(nil)
        }
        let frameCount = max(1, Int(ceil(duration * Double(fps))))
        let segmentSize = fps * 2
        let segmentCount = (frameCount + segmentSize - 1) / segmentSize
        let workerCount = width * height > 4_000_000
            ? 2
            : min(4, max(2, ProcessInfo.processInfo.activeProcessorCount / 2))
        let origin = CACurrentMediaTime()
        var results: [Int: URL] = [:]
        var completedFrames = 0
        var pending = 0
        var sawObjects = false
        var nonEmptyFrameCount = 0
        var maximumObjectsInFrame = 0
        var firstObjectFrame: Int?
        try await withThrowingTaskGroup(of: (Int, URL, Int).self) { group in
            for start in stride(from: 0, to: frameCount, by: segmentSize) {
                try Task.checkCancellation()
                // Keep the mutable monitor graph on the main actor and bound
                // detached scenes plus concurrent GPU/encoder work.
                if pending >= workerCount, let (index, url, count) = try await group.next() {
                    results[index] = url
                    completedFrames += count
                    pending -= 1
                    progress(Double(completedFrames) / Double(frameCount),
                             "已完成 \(completedFrames) / \(frameCount) 帧",
                             min(segmentCount, (completedFrames + segmentSize - 1) / segmentSize), segmentCount)
                }
                let count = min(segmentSize, frameCount - start)
                let segmentIndex = start / segmentSize + 1
                progress(Double(completedFrames) / Double(frameCount),
                         "正在准备第 \(segmentIndex) / \(segmentCount) 段，\(workerCount) 路并行渲染", segmentIndex, segmentCount)
                let frames = try await player.monitorExportFrames(startFrame: start, count: count, duration: duration, fps: fps)
                sawObjects = sawObjects || frames.contains { !$0.isEmpty }
                for (offset, frame) in frames.enumerated() where !frame.isEmpty {
                    nonEmptyFrameCount += 1
                    maximumObjectsInFrame = max(maximumObjectsInFrame, frame.count)
                    if firstObjectFrame == nil { firstObjectFrame = start + offset }
                }
                Logger(subsystem: "com.xiaoliya.spatools", category: "MonitorVideoExport")
                    .info("Object sample segment=\(start / segmentSize + 1, privacy: .public) frames=\(frames.count, privacy: .public) nonempty=\(frames.filter { !$0.isEmpty }.count, privacy: .public) maxObjects=\(frames.map(\.count).max() ?? 0, privacy: .public)")
                let segment = try await canvas.makeExportSegment(startFrame: start, frames: frames, fps: fps,
                    origin: origin, width: width, height: height,
                    backgroundComponents: backgroundComponents)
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
                progress(Double(completedFrames) / Double(frameCount),
                         "已完成 \(completedFrames) / \(frameCount) 帧",
                         min(segmentCount, (completedFrames + segmentSize - 1) / segmentSize), segmentCount)
            }
        }
        guard sawObjects || player.isAudioVivid || player.isMPEGH || player.isChannelAudio else {
            let firstTime = firstObjectFrame.map { String(format: "%.3f", Double($0) / Double(fps)) } ?? "无"
            let diagnostic = player.monitorExportDiagnostic(duration: duration)
            let details = "\(diagnostic)，总帧数=\(frameCount)，非空帧=\(nonEmptyFrameCount)，单帧最多对象=\(maximumObjectsInFrame)，首个有效帧时间=\(firstTime)s"
            Logger(subsystem: "com.xiaoliya.spatools", category: "MonitorVideoExport")
                .error("No exportable Object data: \(details, privacy: .public)")
            throw NSError(domain: "MonitorVideoExport", code: -8,
                userInfo: [NSLocalizedDescriptionKey: "监视器没有解析出可导出的 Object，已停止以避免生成空视频。\(details)"])
        }
        return results.sorted { $0.key < $1.key }.map(\.value)
    }

    /// Insert in source order regardless of worker completion order. Passthrough
    /// preserves encoded frames and avoids a second full video encode.
    static func assemble(segments: [URL], duration: Double, to output: URL) async throws {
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
        guard let exporter = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough) else {
            throw CocoaError(.fileWriteUnknown)
        }
        exporter.timeRange = CMTimeRange(start: .zero, duration: outputDuration)
        try await exporter.export(to: output, as: .mp4)
    }
}
