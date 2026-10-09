import Foundation

/// Load the legacy Dolby runtime before a user chooses the first song. The
/// synthetic 64 ms silent sample is discarded; no audio device is opened.
enum PlaybackEngineWarmup {
    static let preparation: Task<Void, Never> = Task.detached(priority: .userInitiated) {
        guard let resources = Bundle.main.resourceURL,
              let sample = Bundle.main.url(forResource: "PlaybackWarmup", withExtension: "ec3") else { return }
        let process = Process()
        process.executableURL = resources.appendingPathComponent("eac3dec_helper")
        process.arguments = ["--stream-pcm", "--dolby-root", resources.appendingPathComponent("DRPCore").path,
                             sample.path, "-", "9.1.6"]
        var environment = ProcessInfo.processInfo.environment
        let registry = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("com.xiaoliya.spatools/PlaybackRegistry")
        do {
            try FileManager.default.createDirectory(at: registry, withIntermediateDirectories: true)
            environment["TMPDIR"] = registry.path
            process.environment = environment
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try process.run()
            process.waitUntilExit()
        } catch { /* Actual playback reports engine errors; preparation is optional. */ }
    }

    static func start() { _ = preparation }
}
