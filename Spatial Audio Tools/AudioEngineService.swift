import Foundation

/// Owns one cancellable subprocess. UI and renderer state never enter the audio callback.
@MainActor
final class AudioEngineService {
    private var process: Process?
    private var cancellationRequested = false
    var isRunning: Bool { process != nil }

    static func executable(_ relativePath: String) -> URL? {
        guard let resources = Bundle.main.resourceURL else { return nil }
        let url = resources.appendingPathComponent("AudioEngines").appendingPathComponent(relativePath)
        return FileManager.default.isExecutableFile(atPath: url.path) ? url : nil
    }

    func cancel() {
        cancellationRequested = true
        if let process, process.isRunning { process.terminate() }
    }

    func run(executable: URL, arguments: [String]) async throws {
        guard process == nil else { throw CancellationError() }
        cancellationRequested = false
        let task = Process()
        let pipe = Pipe()
        task.executableURL = executable
        task.arguments = arguments
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = executable.deletingLastPathComponent().path + ":" + (environment["PATH"] ?? "/usr/bin:/bin")
        task.environment = environment
        task.standardOutput = pipe
        task.standardError = pipe
        process = task
        defer { process = nil }
        try task.run()
        let result = await Task.detached(priority: .userInitiated) {
            // Drain the pipe while the engine runs to avoid blocking on a full pipe.
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            task.waitUntilExit()
            return (task.terminationStatus, String(decoding: data.suffix(12_000), as: UTF8.self))
        }.value
        process = nil
        if cancellationRequested { throw CancellationError() }
        if result.0 != 0 {
            throw NSError(domain: "AudioEngine", code: Int(result.0), userInfo: [NSLocalizedDescriptionKey: result.1.isEmpty ? "解码引擎退出：\(result.0)" : result.1])
        }
    }
}
