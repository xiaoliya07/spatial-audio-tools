import SwiftUI
import AppKit
import UniformTypeIdentifiers
import AVFoundation
import SceneKit

/// Encode frames from the live monitor using its current appearance and camera.
struct MonitorVideoExportView: View {
    @ObservedObject var player: PlaybackModel
    let canvasReference: MonitorCanvasReference
    @Environment(\.dismiss) private var dismiss
    @State private var resolution = "1920 × 1080"
    @State private var frameRate = "60 fps"
    @State private var destination: URL?
    @State private var status = ""
    @State private var progress = 0.0
    @State private var isExporting = false

    init(player: PlaybackModel, canvasReference: MonitorCanvasReference) {
        self.player = player
        self.canvasReference = canvasReference
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("导出监视器视频").font(.title3.weight(.semibold))
            Form {
                Text("沿用当前监视器的视角和 Object 设置，使用深色样式与默认背景色，按视频比例渲染。")
                    .foregroundStyle(.secondary)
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
                Button("关闭") { dismiss() }.disabled(isExporting)
                Button("导出完整歌曲") { beginExport() }
                    .buttonStyle(.borderedProminent)
                    .disabled(destination == nil || isExporting)
            }
        }
        .interactiveDismissDisabled(isExporting)
        .padding(24)
        .frame(width: 520)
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
        let resumePlaybackAfterExport = player.playing && !player.paused
        Task { @MainActor in
            if resumePlaybackAfterExport { player.pause() }
            defer {
                if resumePlaybackAfterExport && player.playing && player.paused { player.pause() }
            }
            let workingURL = destination.deletingLastPathComponent()
                .appendingPathComponent(".monitor-video-\(UUID().uuidString).mp4")
            do {
                let canvas = try canvasReference.resolve()
                let originalObjects = canvas.currentObjects
                let originalStyle = canvas.currentMonitorStyle
                let originalColors = canvas.showsObjectColors
                let originalNumbers = canvas.showsObjectNumbers
                let originalSmooth = canvas.smoothsObjectMotion
                let originalProvider = canvas.objectFrameProvider
                let originalAnimating = canvas.objectsAnimating
                let originalYaw = canvas.yaw
                let originalPitch = canvas.pitch
                let originalZoom = canvas.zoom
                defer {
                    canvas.updateMonitorStyle(originalStyle)
                    canvas.showsObjectColors = originalColors
                    canvas.showsObjectNumbers = originalNumbers
                    canvas.smoothsObjectMotion = originalSmooth
                    canvas.objectFrameProvider = originalProvider
                    canvas.objectsAnimating = originalAnimating
                    canvas.synchronizeOrbit(yaw: originalYaw, pitch: originalPitch, zoom: originalZoom, animating: false)
                    canvas.objectsAnimating = false
                    canvas.updateObjects(originalObjects)
                    canvas.objectsAnimating = originalAnimating
                    canvas.endExportPresentation()
                    player.endMonitorExport()
                    canvas.updateCamera()
                    canvas.needsDisplay = true
                    canvas.displayIfNeeded()
                }
                self.status = "正在暂停播放并启动 Object 自动化解码…"
                try player.beginMonitorExportDecode(duration: duration)
                let segmentDirectory = FileManager.default.temporaryDirectory
                    .appendingPathComponent("MonitorVideoSegments-\(UUID().uuidString)", isDirectory: true)
                try FileManager.default.createDirectory(at: segmentDirectory, withIntermediateDirectories: true)
                defer { try? FileManager.default.removeItem(at: segmentDirectory) }
                canvas.beginExportPresentation()
                canvas.objectsAnimating = originalSmooth
                let segments = try await MonitorSegmentRenderer.export(player: player, canvas: canvas,
                    duration: duration, width: parts[0], height: parts[1], fps: fps, directory: segmentDirectory) { fraction, message in
                    self.progress = fraction * 0.9
                    self.status = message
                }
                self.status = "正在按顺序拼接视频并合并音轨…"
                self.progress = 0.92
                try await MonitorSegmentRenderer.assemble(segments: segments, source: player.file,
                    duration: duration, to: workingURL)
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

}
