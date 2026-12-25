import AVFoundation
import Foundation

enum ADMExportMetadata {
    nonisolated static var applicationVersion: String? {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
    }

    nonisolated static func videoFrameRate(at source: URL) async -> Float {
        let asset = AVURLAsset(url: source)
        guard let track = try? await asset.loadTracks(withMediaType: .video).first,
              let rate = try? await track.load(.nominalFrameRate) else { return 0 }
        return rate
    }

    nonisolated static func finalize(_ output: URL, source: URL) async throws {
        guard let resources = Bundle.main.resourceURL, let version = applicationVersion else {
            throw CocoaError(.fileNoSuchFile)
        }
        let fps = await videoFrameRate(at: source)
        let task = Process()
        task.executableURL = resources.appendingPathComponent("ADMOptimizer/run-python")
        task.arguments = [resources.appendingPathComponent("SpecAC4/adm_export_metadata.py").path,
                          output.path, source.path, version, String(fps)]
        let diagnostics = Pipe()
        task.standardError = diagnostics
        try task.run()
        let data = diagnostics.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        if task.terminationStatus != 0 {
            let message = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            throw NSError(domain: "ADMExportMetadata", code: Int(task.terminationStatus),
                          userInfo: [NSLocalizedDescriptionKey: "无法写入 Dolby Atmos 元数据（\(message)）"])
        }
    }
}
