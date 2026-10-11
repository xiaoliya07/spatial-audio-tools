import Foundation

enum PlaybackAudioOutput: String, CaseIterable, Identifiable {
    case speakerLayout = "跟随扬声器布局"
    case admBWF = "跟随ADM BWF"

    /// +10 dB compensation belongs only to the speaker-layout device mix.
    static let speakerLayoutGain = Float(pow(10, 10.0 / 20))
    var id: Self { self }
}

/// Incremental PCM sidecar paired with the admitted ADM timeline. Peak windows
/// use source sample indices, so seeking and pausing do not advance their clock.
final class ADMObjectAudio: @unchecked Sendable {
    struct Snapshot {
        let rate: Double
        let channels: Int
        let frames: Int64
        let hasLFE: Bool
    }
    let url: URL
    private let lock = NSLock()
    private var writer: FileHandle?
    private var rate = 0.0
    private var channels = 0
    private var frames: Int64 = 0
    private var hasLFE = false
    private var windows: [[Float]] = []
    private var pendingPeaks: [Float] = []
    private var pendingFrames = 0
    private var windowFrames = 1

    init(url: URL) { self.url = url }
    var snapshot: Snapshot {
        lock.withLock { Snapshot(rate: rate, channels: channels, frames: frames, hasLFE: hasLFE) }
    }

    func append(_ record: Data, skippingFrames: Int = 0) throws {
        guard record.count >= 16 else { throw CocoaError(.fileReadCorruptFile) }
        let header = record.withUnsafeBytes { raw in
            (0..<4).map { Int(UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: $0 * 4, as: UInt32.self))) }
        }
        let count = header[1] + header[3]
        guard (8000...192000).contains(header[0]), (1...256).contains(header[1]),
              header[3] <= 1, header[2] > 0, record.count == 16 + header[2] * count * 4 else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let skip = min(header[2], max(0, skippingFrames))
        guard skip < header[2] else { return }
        try lock.withLock {
            if writer == nil {
                FileManager.default.createFile(atPath: url.path, contents: nil)
                writer = try FileHandle(forWritingTo: url)
                rate = Double(header[0]); channels = count; hasLFE = header[3] == 1
                windowFrames = max(1, header[0] / 50)
                pendingPeaks = Array(repeating: 0, count: count)
            }
            guard channels == count, rate == Double(header[0]), hasLFE == (header[3] == 1) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            let audio = record.dropFirst(16 + skip * count * 4)
            try writer?.write(contentsOf: audio)
            audio.withUnsafeBytes { raw in
                for frame in 0..<(header[2] - skip) {
                    for channel in pendingPeaks.indices {
                        let value = raw.loadUnaligned(fromByteOffset: (frame * count + channel) * 4, as: Float.self)
                        pendingPeaks[channel] = max(pendingPeaks[channel], value.isFinite ? abs(value) : 0)
                    }
                    pendingFrames += 1
                    if pendingFrames == windowFrames {
                        windows.append(pendingPeaks)
                        pendingPeaks = Array(repeating: 0, count: count); pendingFrames = 0
                    }
                }
            }
            frames += Int64(header[2] - skip)
        }
    }

    func peaks(at seconds: Double, includingLFE: Bool = false) -> [Float] {
        lock.withLock {
            guard rate > 0, seconds >= 0 else { return [] }
            let index = Int(seconds * rate) / windowFrames
            let peaks = windows.indices.contains(index) ? windows[index] : (index == windows.count ? pendingPeaks : [])
            return hasLFE && !includingLFE ? Array(peaks.dropLast()) : peaks
        }
    }

    deinit { try? writer?.close() }
}
