import Foundation

@main struct JOCSeekPerformanceSmoke {
    static func report(_ message: String) { FileHandle.standardOutput.write(Data((message + "\n").utf8)) }
    @MainActor static func require(_ value: Bool, _ message: String) throws {
        if !value { throw NSError(domain: "JOCSeekPerformance", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
    }
    @MainActor static func ready(_ player: PlaybackModel) async throws -> Double {
        let begin = Date()
        while (!player.playing || player.isDecoding) && Date().timeIntervalSince(begin) < 120 {
            try await Task.sleep(for: .milliseconds(20))
        }
        try require(player.playing && !player.isDecoding, "Readiness: \(player.status)")
        return Date().timeIntervalSince(begin)
    }
    @MainActor static func clock(_ player: PlaybackModel, seconds: Double) async throws {
        let begin = Date(), origin = player.elapsed
        var worst = 0.0
        while Date().timeIntervalSince(begin) < seconds {
            try await Task.sleep(for: .milliseconds(50))
            try require(player.playing && !player.paused, "Playback stopped: \(player.status)")
            worst = max(worst, Date().timeIntervalSince(begin) - (player.elapsed - origin))
        }
        try require(worst < 0.3, "PCM starvation: \(worst)s")
        try require(!player.objectPositions.isEmpty, "No synchronized objects")
        report(String(format: "PASS actual Core Audio %.1fs, clock lag %.1fms", seconds, worst * 1000))
    }
    @MainActor static func main() async throws {
        let input = URL(fileURLWithPath: CommandLine.arguments[1])
        let resources = URL(fileURLWithPath: CommandLine.arguments[2])
        let runStarted = Date()
        let player = PlaybackModel(resources: resources)
        defer { player.clearPlaylist() }
        player.volume = 0; player.files = [input]
        player.select(input)
        report(String(format: "READY long-file startup %.2fs", try await ready(player)))
        try await clock(player, seconds: 20)
        player.pause()
        func cacheBytes() -> Int64 {
            let manager = FileManager.default
            let directories = (try? manager.contentsOfDirectory(at: manager.temporaryDirectory,
                                    includingPropertiesForKeys: [.creationDateKey])) ?? []
            var total: Int64 = 0
            for directory in directories where directory.lastPathComponent.hasPrefix("Playback-") || directory.lastPathComponent.hasPrefix("ADMMonitor-") {
                guard let created = try? directory.resourceValues(forKeys: [.creationDateKey]).creationDate,
                      created >= runStarted,
                      let files = manager.enumerator(at: directory, includingPropertiesForKeys: [.fileSizeKey, .isSymbolicLinkKey]) else { continue }
                let ownSource: String?
                if directory.lastPathComponent.hasPrefix("Playback-") {
                    ownSource = try? manager.destinationOfSymbolicLink(atPath: directory.appendingPathComponent("input.\(input.pathExtension)").path)
                } else {
                    ownSource = try? String(contentsOf: directory.appendingPathComponent("source-url.txt"), encoding: .utf8)
                }
                guard ownSource == input.path else { continue }
                for case let file as URL in files {
                    guard let values = try? file.resourceValues(forKeys: [.fileSizeKey, .isSymbolicLinkKey]), values.isSymbolicLink != true else { continue }
                    total += Int64(values.fileSize ?? 0)
                }
            }
            return total
        }
        try await Task.sleep(for: .seconds(2))
        let held = cacheBytes()
        try await Task.sleep(for: .seconds(2))
        let growth = cacheBytes() - held
        try require(growth < 1048576, "Paused decoding kept growing unused PCM: \(growth) bytes")
        report("PASS bounded paused lookahead; cache growth \(growth) bytes")
        for target in [0.5, 15.0, 600.0, 1799.5, 1800.0, 3599.5, 7199.5, 7200.0, 8192.0, 10000.0, 12000.0, 1805.0, 0.0] {
            player.seek(to: target)
            let elapsed = try await ready(player)
            try require(player.paused && abs(player.elapsed - target) < 0.01, "Seek origin \(target): \(player.elapsed)")
            report(String(format: "READY long-file seek %.0fs in %.2fs", target, elapsed))
            player.pause()
            try await clock(player, seconds: 3)
            player.pause()
        }
    }
}
