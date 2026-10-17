import OSLog
import QuartzCore

/// Opt-in measurements of delivered callbacks, including work elsewhere on
/// the main thread. CPU-only raster benchmarks cannot detect missed refreshes.
struct PlaybackLyricsFrameMetrics {
    private static let logger = Logger(subsystem: "com.xiaoliya.spatools", category: "LyricsFrames")
    private let enabled = ProcessInfo.processInfo.environment["SPATIAL_LYRICS_FRAME_METRICS"] == "1"
    private var started: TimeInterval = 0
    private var previous: TimeInterval = 0
    private var intervals: [Double] = []

    mutating func record(at now: TimeInterval) {
        guard enabled else { return }
        if previous == 0 || now - previous > 0.5 {
            started = now
            intervals.removeAll(keepingCapacity: true)
        } else {
            intervals.append(now - previous)
        }
        previous = now
        guard now - started >= 5, !intervals.isEmpty else { return }
        let fps = Double(intervals.count) / (now - started)
        let ordered = intervals.sorted()
        let p95 = ordered[Int(Double(ordered.count - 1) * 0.95)] * 1000
        Self.logger.info("Delivered lyric callbacks: \(fps, format: .fixed(precision: 1)) fps; interval p95 \(p95, format: .fixed(precision: 2)) ms")
        started = now
        intervals.removeAll(keepingCapacity: true)
    }
}
