import Foundation

@main
struct AC4AJOCDecodeSmoke {
    static func main() throws {
        guard CommandLine.arguments.count == 4,
              let expectedChannels = Int(CommandLine.arguments[2]),
              let expectedObjects = Int(CommandLine.arguments[3]) else {
            throw NSError(domain: "AC4AJOCDecodeSmoke", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: "usage: smoke <ADM BWF> <expected PCM channels> <expected object tracks>"])
        }
        let url = URL(fileURLWithPath: CommandLine.arguments[1])
        guard let input = try ADMBWFInput(url: url) else {
            throw NSError(domain: "AC4AJOCDecodeSmoke", code: 3,
                          userInfo: [NSLocalizedDescriptionKey: "A-JOC export is not ADM BWF"])
        }

        var timeline: ADMObjectTimeline?
        var beds: [ADMObjectTrack] = []
        var sampleRate = 0
        var channelCount = 0
        var frames = 0
        var nonzeroSamples = 0
        try input.load(cancelled: { false }, commit: { value, bedTracks in
            timeline = value
            beds = bedTracks
        }, append: { record in
            guard record.count >= 16 else { throw CocoaError(.fileReadCorruptFile) }
            let header = record.withUnsafeBytes { raw in
                (0..<4).map { Int(UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: $0 * 4, as: UInt32.self))) }
            }
            sampleRate = header[0]
            channelCount = header[1] + header[3]
            frames += header[2]
            record.withUnsafeBytes { raw in
                for offset in stride(from: 16, to: record.count, by: 4) {
                    let value = raw.loadUnaligned(fromByteOffset: offset, as: Float.self)
                    if value.isFinite && abs(value) > 0.000_001 { nonzeroSamples += 1 }
                }
            }
        })

        guard let timeline,
              sampleRate == 48_000,
              channelCount == expectedChannels,
              timeline.tracks.count == expectedObjects,
              frames >= 4_800_000,
              nonzeroSamples > 10_000,
              !timeline.tracks.isEmpty,
              beds.count == 9,
              timeline.availableUntil > 100,
              !timeline.tracks.compactMap({ $0.position(at: 1) }).isEmpty else {
            throw NSError(domain: "AC4AJOCDecodeSmoke", code: 4, userInfo: [NSLocalizedDescriptionKey:
                "invalid A-JOC output: rate=\(sampleRate), channels=\(channelCount), frames=\(frames), nonzero=\(nonzeroSamples), objects=\(timeline?.tracks.count ?? 0), beds=\(beds.count), duration=\(timeline?.availableUntil ?? 0)"])
        }
        let tolerance = 1.0 / Double(sampleRate)
        let duration = Double(frames) / Double(sampleRate)
        for track in timeline.tracks {
            guard track.blocks.count > 100,
                  let first = track.blocks.first, abs(first.start) <= tolerance,
                  first.interpolation <= tolerance,
                  let last = track.blocks.last, abs(last.start + last.duration - duration) <= tolerance,
                  track.blocks.allSatisfy({ $0.interpolation.isFinite && $0.interpolation <= $0.duration + tolerance }),
                  zip(track.blocks, track.blocks.dropFirst()).allSatisfy({ before, after in
                      abs(before.start + before.duration - after.start) <= tolerance
                  }) else {
                throw NSError(domain: "AC4AJOCDecodeSmoke", code: 5, userInfo: [NSLocalizedDescriptionKey:
                    "Invalid or missing automation for \(track.name): \(track.blocks.count) blocks, duration=\(duration)"])
            }
        }
        // Check late windows as well as startup: a nonempty timeline can still
        // contain only centre-position fallbacks after a random-access origin.
        for seconds in [2.0, 15.5, 60.0, 75.0, 100.0] {
            let positions = timeline.tracks.compactMap { $0.position(at: seconds) }
            let distinct = Set(positions.map { String(format: "%.3f,%.3f,%.3f", $0.x, $0.y, $0.z) }).count
            let moving = timeline.tracks.contains { track in
                guard let before = track.position(at: seconds), let after = track.position(at: seconds + 1) else { return false }
                return abs(before.x - after.x) + abs(before.y - after.y) + abs(before.z - after.z) > 0.001
            }
            guard positions.count == expectedObjects, distinct > 1, moving else {
                throw NSError(domain: "AC4AJOCDecodeSmoke", code: 6, userInfo: [NSLocalizedDescriptionKey:
                    "Automation collapsed at \(seconds)s: objects=\(positions.count), distinct=\(distinct), moving=\(moving)"])
            }
        }
        print("PASS \(url.lastPathComponent): \(sampleRate) Hz, \(channelCount) PCM tracks, \(frames) frames, \(nonzeroSamples) active samples, \(timeline.tracks.count) objects with continuous automation, \(beds.count) bed tracks, \(timeline.availableUntil)s timeline")
    }
}
