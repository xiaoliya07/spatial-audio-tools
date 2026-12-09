import Foundation

@main
struct AC4AJOCSessionSmoke {
    static func main() throws {
        guard CommandLine.arguments.count == 5,
              let expectedChannels = Int(CommandLine.arguments[2]),
              let expectedObjects = Int(CommandLine.arguments[3]) else {
            throw NSError(domain: "AC4AJOCSessionSmoke", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: "usage: smoke <AC-4 input> <expected channels> <expected objects> <app resources>"])
        }
        let input = URL(fileURLWithPath: CommandLine.arguments[1])
        let resources = URL(fileURLWithPath: CommandLine.arguments[4], isDirectory: true)
        let session = ADMVisualizationSession(file: input, renderer: .macindecodeAC4, resources: resources,
                                              ac4AJOC: true, ac4PresentationIndex: 0)
        defer { session.cancel() }

        // A-JOC playback should stay within the requested horizon rather than
        // decoding the entire source while the user is listening.
        session.requestPlayback(until: 15)
        var result = session.snapshot(at: 1)
        var reachedStreamingHorizon = false
        for _ in 0..<18_000 where !reachedStreamingHorizon && result.error == nil {
            Thread.sleep(forTimeInterval: 0.01)
            result = session.snapshot(at: 1)
            reachedStreamingHorizon = result.availableUntil >= 15 && !result.finished
        }
        guard reachedStreamingHorizon else {
            throw NSError(domain: "AC4AJOCSessionSmoke", code: 7, userInfo: [NSLocalizedDescriptionKey:
                "A-JOC did not reach the requested playback horizon: available=\(result.availableUntil), error=\(result.error ?? "none")"])
        }
        let boundedHorizon = result.availableUntil
        Thread.sleep(forTimeInterval: 0.5)
        result = session.snapshot(at: 1)
        guard !result.finished && result.availableUntil <= boundedHorizon + 2.1 else {
            throw NSError(domain: "AC4AJOCSessionSmoke", code: 8, userInfo: [NSLocalizedDescriptionKey:
                "A-JOC decoded beyond its requested playback horizon: requested=15, available=\(result.availableUntil), finished=\(result.finished)"])
        }
        session.requestPlayback(until: 120)
        for _ in 0..<18_000 where !result.finished && result.error == nil {
            Thread.sleep(forTimeInterval: 0.01)
            result = session.snapshot(at: 1)
        }
        let audio = session.audio.snapshot
        var activePCM = false
        for sample in 0...1080 where !activePCM {
            activePCM = session.audioPeaks(at: Double(sample) / 10).contains { $0 > 0.000_001 }
        }
        guard result.finished, result.error == nil,
              audio.rate == 48_000,
              audio.channels == expectedChannels,
              audio.frames >= 4_800_000,
              activePCM,
              result.objectCount == expectedObjects,
              !result.positions.isEmpty,
              !result.beds.isEmpty,
              result.availableUntil > 100,
              reachedStreamingHorizon else {
            throw NSError(domain: "AC4AJOCSessionSmoke", code: 3, userInfo: [NSLocalizedDescriptionKey:
                "session failed: done=\(result.finished), error=\(result.error ?? "none"), rate=\(audio.rate), channels=\(audio.channels), frames=\(audio.frames), activePCM=\(activePCM), objects=\(result.objectCount), beds=\(result.beds.count), duration=\(result.availableUntil), streamedBeforeEOF=\(reachedStreamingHorizon)"])
        }
        var previousPositions: [String: ADMObjectPosition] = [:]
        var observedMotion = false
        for seconds in [2.0, 4.0, 5.3, 10.0, 10.4, 15.5, 60.0, 75.0, 100.0] {
            let frame = session.snapshot(at: seconds)
            let distinctPositions = Set(frame.positions.map {
                String(format: "%.3f,%.3f,%.3f", $0.x, $0.y, $0.z)
            }).count
            guard frame.positions.count == expectedObjects, distinctPositions > 1 else {
                throw NSError(domain: "AC4AJOCSessionSmoke", code: 5, userInfo: [NSLocalizedDescriptionKey:
                    "AC-4 windowed OAMD collapsed at \(seconds)s: objects=\(frame.positions.count), distinctPositions=\(distinctPositions)"])
            }
            for point in frame.positions {
                if let previous = previousPositions[point.id],
                   abs(point.x - previous.x) + abs(point.y - previous.y) + abs(point.z - previous.z) > 0.001 {
                    observedMotion = true
                }
                previousPositions[point.id] = point
            }
            print("PASS A-JOC OAMD remains spatially distinct at \(seconds)s: \(distinctPositions) positions")
        }
        guard observedMotion else {
            throw NSError(domain: "AC4AJOCSessionSmoke", code: 6, userInfo: [NSLocalizedDescriptionKey:
                "AC-4 windowed OAMD objects remained stationary across playback windows"])
        }
        print("PASS app A-JOC session \(input.lastPathComponent): incremental windows reached 15s before EOF; \(audio.channels) PCM channels, \(audio.frames) frames, \(result.objectCount) objects, \(result.beds.count) beds, \(result.availableUntil)s OAMD timeline")

        for target in [60.0, 75.0] {
            let seekSession = ADMVisualizationSession(file: input, renderer: .macindecodeAC4, resources: resources,
                                                       startSeconds: target, ac4AJOC: true, ac4PresentationIndex: 0)
            defer { seekSession.cancel() }
            var seek = seekSession.snapshot(at: target)
            for _ in 0..<6_000 where (seek.availableUntil < target + 0.2 || seekSession.audio.snapshot.rate <= 0) && seek.error == nil {
                Thread.sleep(forTimeInterval: 0.01)
                seek = seekSession.snapshot(at: target)
            }
            let seekAudio = seekSession.audio.snapshot
            let distinctAtTarget = Set(seek.positions.map {
                String(format: "%.3f,%.3f,%.3f", $0.x, $0.y, $0.z)
            }).count
            let later = seekSession.snapshot(at: target + 1)
            let positionsChanged = zip(seek.positions, later.positions).contains { before, after in
                before.id == after.id && abs(before.x - after.x) + abs(before.y - after.y) + abs(before.z - after.z) > 0.001
            }
            guard seek.error == nil, seek.availableUntil > target + 0.2,
                  seekAudio.rate == 48_000, Double(seekAudio.origin) / seekAudio.rate <= target - 4.5,
                  seekAudio.channels == expectedChannels,
                  seek.positions.count == expectedObjects, distinctAtTarget > 1, positionsChanged else {
                throw NSError(domain: "AC4AJOCSessionSmoke", code: 4, userInfo: [NSLocalizedDescriptionKey:
                    "seek OAMD failed at \(target)s: error=\(seek.error ?? "none"), origin=\(Double(seekAudio.origin) / max(1, seekAudio.rate)), available=\(seek.availableUntil), objects=\(seek.positions.count), distinct=\(distinctAtTarget), moving=\(positionsChanged)"])
            }
            print("PASS app A-JOC seek OAMD \(input.lastPathComponent) at \(target)s: \(distinctAtTarget) positions and motion from \(Double(seekAudio.origin) / seekAudio.rate)s")
        }
    }
}
