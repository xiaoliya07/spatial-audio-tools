import AppKit
import Foundation

@main
struct CoreSmoke {
    @MainActor
    static func main() async throws {
        let source = URL(fileURLWithPath: "/tmp/spatial-audio-smoke.wav")
        let output = URL(fileURLWithPath: "/tmp/spatial-audio-model-smoke")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let model = AudioWorkspaceModel()
        model.startMetering()
        model.addFiles([source, source])
        precondition(model.tracks.count == 1, "Duplicate input must not enter queue")
        precondition(model.duration > 7, "Audio must have a real duration")
        model.togglePlayback()
        try await Task.sleep(for: .milliseconds(400))
        precondition(model.isPlaying && model.elapsed > 0, "Playback must advance")
        model.togglePlayback()
        precondition(!model.isPlaying, "Pause must stop playback")
        model.seek(to: 3)
        precondition(abs(model.elapsed - 3) < 0.01, "Seek must reach target")
        model.engine = .cavern
        model.layout = .surround
        model.outputDirectory = output
        model.splitChannels = true
        model.render(page: .render)
        while model.isRendering { try await Task.sleep(for: .milliseconds(100)) }
        precondition(model.completedRenders == 1, "Render must finish: \(model.renderStatus)")
        let result = output.appendingPathComponent("spatial-audio-smoke_5.1.wav")
        precondition(FileManager.default.fileExists(atPath: result.path), "Multichannel output must exist")
        let outputs = try FileManager.default.contentsOfDirectory(atPath: output.path)
        precondition(outputs.filter { $0.hasSuffix(".wav") }.count == 7, "Split output must include all channels")
        model.render(page: .render)
        while model.isRendering { try await Task.sleep(for: .milliseconds(100)) }
        precondition(model.renderStatus.contains("已存在"), "Existing output must not be overwritten")
        model.removeAll()
        precondition(model.currentFile == nil && model.duration == 0, "Clear queue must reset playback")
        print("PASS import, duplicate filtering, playback, pause, seek, 5.1 render, split channels, overwrite protection, clear queue")
    }
}
