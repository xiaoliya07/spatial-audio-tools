import SwiftUI
import AppKit
import UniformTypeIdentifiers
import AVFoundation
import SceneKit
import Metal

/// Export controls for a complete monitor recording. The rendering job is
/// intentionally kept separate from the playback monitor so changing options
/// cannot interrupt the song currently playing.
struct MonitorVideoExportView: View {
    @ObservedObject var player: PlaybackModel
    let style: RASpatialMonitorStyle
    let initialYaw: Double
    let initialPitch: Double
    let initialZoom: Double
    @Environment(\.dismiss) private var dismiss
    @State private var selectedStyle: RASpatialMonitorStyle
    @State private var showColors: Bool
    @State private var showObjectNumbers: Bool
    @State private var smoothObjects: Bool
    @State private var resolution = "1920 × 1080"
    @State private var frameRate = "60 fps"
    @State private var destination: URL?
    @State private var status = ""
    @State private var progress = 0.0
    @State private var isExporting = false

    init(player: PlaybackModel, style: RASpatialMonitorStyle, yaw: Double = 0, pitch: Double = 0, zoom: Double = 1) {
        self.player = player
        self.style = style
        self.initialYaw = yaw
        self.initialPitch = pitch
        self.initialZoom = zoom
        _selectedStyle = State(initialValue: style)
        let renderer = style.objectStyle?.usesRendererRoom ?? false
        _showColors = State(initialValue: renderer)
        _showObjectNumbers = State(initialValue: renderer)
        _smoothObjects = State(initialValue: true)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("导出监视器视频").font(.title3.weight(.semibold))
            Form {
                Picker("监视器样式", selection: $selectedStyle) {
                    ForEach(RASpatialMonitorStyle.allCases) { Text($0.displayName).tag($0) }
                }
                Toggle("显示颜色", isOn: $showColors)
                Toggle("显示 Object 编号", isOn: $showObjectNumbers)
                Toggle("Object 流畅化", isOn: $smoothObjects)
                Picker("视频分辨率", selection: $resolution) {
                    Text("1920 × 1080").tag("1920 × 1080")
                    Text("2560 × 1440").tag("2560 × 1440")
                    Text("3840 × 2160").tag("3840 × 2160")
                }
                Picker("视频帧率", selection: $frameRate) {
                    Text("30 fps").tag("30 fps")
                    Text("60 fps").tag("60 fps")
                }
                HStack {
                    Text(destination?.path ?? "未选择导出位置").foregroundStyle(.secondary).lineLimit(1)
                    Spacer()
                    Button("选择…") { chooseDestination() }
                }
            }
            if isExporting { ProgressView(value: progress).progressViewStyle(.linear) }
            if !status.isEmpty { Text(status).font(.footnote).foregroundStyle(.secondary) }
            HStack {
                Spacer()
                Button("取消") { dismiss() }
                Button("导出完整歌曲") { beginExport() }
                    .buttonStyle(.borderedProminent)
                    .disabled(destination == nil || isExporting)
            }
        }
        .padding(24)
        .frame(width: 520)
        .onChange(of: selectedStyle) { _, value in applyDefaults(for: value) }
    }

    private func applyDefaults(for value: RASpatialMonitorStyle) {
        let renderer = value.objectStyle?.usesRendererRoom ?? false
        showColors = renderer
        showObjectNumbers = renderer
        smoothObjects = true
    }

    private func chooseDestination() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "monitor-export.mp4"
        panel.allowedContentTypes = [.mpeg4Movie]
        if panel.runModal() == .OK { destination = panel.url }
    }

    private func beginExport() {
        guard let destination else { return }
        let parts = resolution.split(separator: "×").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
        guard parts.count == 2 else { return }
        let fps = frameRate.hasPrefix("30") ? 30 : 60
        let duration = max(1, player.duration)
        status = "正在导出完整歌曲…"
        progress = 0
        isExporting = true
        let colors = showColors
        let numbers = showObjectNumbers
        let smooth = smoothObjects
        let yaw = initialYaw
        let pitch = initialPitch
        let zoom = initialZoom
        Task { @MainActor in
            let workingURL = destination.deletingLastPathComponent()
                .appendingPathComponent(".monitor-video-\(UUID().uuidString).mp4")
            do {
                let writer = try AVAssetWriter(outputURL: workingURL, fileType: .mp4)
                let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
                    AVVideoCodecKey: AVVideoCodecType.h264,
                    AVVideoWidthKey: parts[0], AVVideoHeightKey: parts[1]
                ])
                input.expectsMediaDataInRealTime = false
                let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
                    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                    kCVPixelBufferWidthKey as String: parts[0], kCVPixelBufferHeightKey as String: parts[1]
                ])
                guard writer.canAdd(input) else {
                    throw writer.error ?? CocoaError(.fileWriteUnknown, userInfo: [NSLocalizedDescriptionKey: "无法配置视频编码器"])
                }
                writer.add(input)
                guard writer.startWriting() else {
                    throw writer.error ?? CocoaError(.fileWriteUnknown, userInfo: [NSLocalizedDescriptionKey: "无法启动视频编码器"])
                }
                writer.startSession(atSourceTime: .zero)
                let count = max(1, Int(ceil(duration * Double(fps))))
                let renderStep = 1
                let canvas = SpeakerRoomSceneCanvas(frame: NSRect(x: 0, y: 0, width: parts[0], height: parts[1]))
                canvas.updateMonitorStyle(selectedStyle.objectStyle ?? .dolbyAtmosRenderer)
                canvas.updateSurfaceColor(for: .dark)
                // The export is an Object monitor recording. Speaker beds
                // must never be rendered as moving Object spheres.
                canvas.updateSpeakers(SpeakerMonitorLayout(), visible: false)
                canvas.showsObjectColors = colors
                canvas.showsObjectNumbers = numbers
                canvas.smoothsObjectMotion = smooth
                canvas.rendersContinuously = false
                canvas.isHidden = false
                var lastBuffer: CVPixelBuffer?
                for frame in 0..<count {
                    while !input.isReadyForMoreMediaData {
                        guard writer.status == .writing else {
                            throw writer.error ?? CocoaError(.fileWriteUnknown, userInfo: [NSLocalizedDescriptionKey: "视频编码器已停止"])
                        }
                        try await Task.sleep(for: .milliseconds(2))
                    }
                    if frame % renderStep == 0 || lastBuffer == nil {
                        let seconds = min(duration, Double(frame) / Double(fps))
                        let objects = player.monitorObjects(at: seconds)
                        canvas.synchronizeOrbit(yaw: yaw, pitch: pitch, zoom: zoom, animating: false)
                        canvas.objectsAnimating = smooth
                        canvas.updateObjects(objects, at: CACurrentMediaTime() + seconds)
                        canvas.updateCamera()
                        canvas.needsDisplay = true
                        canvas.displayIfNeeded()
                        lastBuffer = Self.captureMonitorFrame(canvas: canvas, width: parts[0], height: parts[1])
                    }
                    guard let buffer = lastBuffer else {
                        throw CocoaError(.fileWriteUnknown, userInfo: [NSLocalizedDescriptionKey: "监视器画面渲染失败，未生成视频"])
                    }
                    let fraction = Double(frame + 1) / Double(count)
                    self.progress = fraction
                    self.status = "正在导出监视器画面… \(Int(fraction * 100))%"
                    guard adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: CMTimeScale(fps))) else {
                        throw writer.error ?? CocoaError(.fileWriteUnknown, userInfo: [NSLocalizedDescriptionKey: "写入监视器视频帧失败"])
                    }
                    await Task.yield()
                }
                input.markAsFinished()
                await writer.finishWriting()
                guard writer.status == .completed else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
                try await Self.addSourceAudio(to: workingURL, source: player.file)
                try Self.installExport(at: workingURL, to: destination)
                await MainActor.run { self.isExporting = false; self.progress = 1; self.status = "导出完成：\(destination.lastPathComponent)" }
            } catch {
                try? FileManager.default.removeItem(at: workingURL)
                await MainActor.run { self.isExporting = false; self.status = "导出失败：\(error.localizedDescription)" }
            }
        }
    }

    private static func installExport(at stagedURL: URL, to destination: URL) throws {
        let manager = FileManager.default
        if manager.fileExists(atPath: destination.path) {
            _ = try manager.replaceItemAt(destination, withItemAt: stagedURL)
        } else {
            try manager.moveItem(at: stagedURL, to: destination)
        }
    }

    private static func addSourceAudio(to videoURL: URL, source: URL?) async throws {
        guard let source else { return }
        let videoAsset = AVURLAsset(url: videoURL)
        let sourceAsset = AVURLAsset(url: source)
        guard let videoTrack = try await videoAsset.loadTracks(withMediaType: .video).first,
              let audioTrack = try await sourceAsset.loadTracks(withMediaType: .audio).first else { return }
        let composition = AVMutableComposition()
        guard let outVideo = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid),
              let outAudio = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else { return }
        let videoDuration = try await videoAsset.load(.duration)
        try outVideo.insertTimeRange(CMTimeRange(start: .zero, duration: videoDuration), of: videoTrack, at: .zero)
        let audioDuration = try await sourceAsset.load(.duration)
        let duration = CMTimeMinimum(videoDuration, audioDuration)
        try outAudio.insertTimeRange(CMTimeRange(start: .zero, duration: duration), of: audioTrack, at: .zero)
        let temp = videoURL.deletingLastPathComponent().appendingPathComponent(".monitor-audio-\(UUID().uuidString).mp4")
        defer { try? FileManager.default.removeItem(at: temp) }
        guard let exporter = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetHighestQuality) else { return }
        exporter.outputURL = temp
        exporter.outputFileType = .mp4
        try await exporter.export(to: temp, as: .mp4)
        try FileManager.default.replaceItemAt(videoURL, withItemAt: temp)
    }

    @MainActor private static func captureMonitorFrame(canvas: SpeakerRoomSceneCanvas,
                                                       width: Int, height: Int) -> CVPixelBuffer? {
        var pixel: CVPixelBuffer?
        guard CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, nil, &pixel) == kCVReturnSuccess,
              let pixel else { return nil }
        let renderer = SCNRenderer(device: MTLCreateSystemDefaultDevice(), options: nil)
        renderer.scene = canvas.scene
        renderer.pointOfView = canvas.pointOfView
        let image = renderer.snapshot(atTime: CACurrentMediaTime(), with: NSSize(width: width, height: height), antialiasingMode: .multisampling2X)
        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        CVPixelBufferLockBaseAddress(pixel, [])
        defer { CVPixelBufferUnlockBaseAddress(pixel, []) }
        guard let base = CVPixelBufferGetBaseAddress(pixel),
              let ctx = CGContext(data: base, width: width, height: height, bitsPerComponent: 8,
                                  bytesPerRow: CVPixelBufferGetBytesPerRow(pixel), space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
        return pixel
    }
}
