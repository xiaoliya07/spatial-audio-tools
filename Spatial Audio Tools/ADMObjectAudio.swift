import Foundation
import Accelerate

enum PlaybackOutputMode: String, CaseIterable {
    case atmosPassthrough = "杜比全景声直通"
    case systemMultichannel = "系统多声道空间音频"
    case binaural = "双耳渲染"

    var title: String { rawValue }

    var segmentTitle: String {
        switch self {
        case .atmosPassthrough: "Atmos"
        case .systemMultichannel: "多声道"
        case .binaural: "双耳"
        }
    }

    static func saved(_ value: String?) -> Self {
        if value == PlaybackAudioOutput.speakerLayout.rawValue { return .systemMultichannel }
        if value == PlaybackAudioOutput.admBWF.rawValue { return .binaural }
        return value.flatMap(Self.init(rawValue:)) ?? .atmosPassthrough
    }

    func route(supportsPassthrough: Bool, objectInput: Bool) -> PlaybackAudioOutput {
        if objectInput { return .admBWF }
        switch self {
        case .atmosPassthrough:
            return supportsPassthrough ? .atmosPassthrough : .binaural
        case .systemMultichannel:
            return .speakerLayout
        case .binaural:
            return .binaural
        }
    }

    var helpText: String {
        switch self {
        case .atmosPassthrough: "E-AC-3 JOC 由 Apple 系统播放器处理。"
        case .systemMultichannel: "将带扬声器布局的多声道 PCM 交给 Apple 系统空间音频播放器。"
        case .binaural: "将扬声器布局或对象渲染为双耳立体声。"
        }
    }
}

// Speaker and object PCM retain their own controls and gain before system or binaural rendering.
enum PlaybackAudioOutput: String, CaseIterable, Identifiable {
    case atmosPassthrough = "杜比全景声直通"
    case speakerLayout = "跟随扬声器布局"
    case binaural = "双耳渲染"
    case admBWF = "跟随ADM BWF"

    var mode: PlaybackOutputMode {
        switch self {
        case .atmosPassthrough: .atmosPassthrough
        case .speakerLayout: .systemMultichannel
        case .binaural, .admBWF: .binaural
        }
    }
    var title: String { mode.title }

    // 输出补偿：每种模式只有「一个」变量，单位 dB，直接换算成线性增益。
    //
    // 过去扬声器布局是 speakerLayoutGain × speakerLayoutCompensation 两个
    // 系数相乘（≈3.1623 × 3.1623 = 10），注释还写着「另有一层 +10 dB」，
    // 但代码里只有一处应用点，两个变量互相解释不清，调一个就得反推另一个，
    // 极易算错。现在每模式只保留一个 dB 常量，改音量就改这一个数。
    //
    // 历史值：扬声器布局总增益 10.0（= +20 dB），ADM BWF 4.0（≈ +12.04 dB）。
    // 本次按听感各下调：扬声器布局 −3 dB，ADM BWF −6 dB。

    /// 扬声器布局的输出补偿（dB）：原 +20 dB，下调 3 dB。
    static let speakerLayoutCompensationDB: Float = 17
    /// ADM BWF 的输出补偿（dB）：原 ≈ +12.04 dB，下调 6 dB。
    static let admBWFCompensationDB: Float = 6
    /// The system multichannel renderer receives speaker bed PCM directly.
    /// Keep its compensation explicit and separate from the other routes.
    static let systemMultichannelCompensationDB: Float = 13

    /// dB → 线性增益。
    static func linearGain(decibel: Float) -> Float {
        Float(pow(10, Double(decibel) / 20))
    }

    /// 按输出模式取增益系数。直通由 AVPlayer + 系统混音器控制，不补偿。
    static func playbackGain(for mode: PlaybackAudioOutput) -> Float {
        switch mode {
        case .speakerLayout: return linearGain(decibel: speakerLayoutCompensationDB)
        case .admBWF: return linearGain(decibel: admBWFCompensationDB)
        case .atmosPassthrough, .binaural: return 1.0
        }
    }
    static var systemMultichannelGain: Float {
        linearGain(decibel: systemMultichannelCompensationDB)
    }
    var id: Self { self }


}

/// Incremental PCM sidecar paired with the admitted ADM timeline. Peak windows
/// use source sample indices, so seeking and pausing do not advance their clock.
final class ADMObjectAudio: @unchecked Sendable {
    struct Snapshot {
        let rate: Double
        let origin: Int64
        let channels: Int
        let frames: Int64
        let hasLFE: Bool
    }
    let url: URL
    private let lock = NSLock()
    // Writers serialize separately; UI snapshots never wait for disk I/O or
    // the per-sample scan of a high-channel-count ADM block.
    private let appendLock = NSLock()
    private var writer: FileHandle?
    private var writerRate = 0
    private var writerChannels = 0
    private var writerHasLFE = false
    private var writerPeaks: [Float] = []
    private var rate = 0.0
    private var channels = 0
    private var frames: Int64 = 0
    private var origin: Int64 = 0
    private var hasLFE = false
    private var windows: [[Float]] = []
    private var liveWindows: [Int64: [Float]] = [:]
    private var liveWindowOrder: [Int64] = []
    private var isDirectSource = false
    private var pendingPeaks: [Float] = []
    private var pendingFrames = 0
    private var windowFrames = 1
    private var writerWindowFrames = 1

    init(url: URL) { self.url = url }
    var snapshot: Snapshot {
        lock.withLock { Snapshot(rate: rate, origin: origin, channels: channels, frames: origin + frames, hasLFE: hasLFE) }
    }

    func waveformWindows() -> (origin: Int64, framesPerWindow: Int, rate: Double, peaks: [[Float]]) {
        let (origin, frames, rate, complete, pending) = lock.withLock {
            (self.origin, windowFrames, self.rate, windows, self.frames % Int64(windowFrames) == 0 ? [] : pendingPeaks)
        }
        return (origin, frames, rate, pending.isEmpty ? complete : complete + [pending])
    }

    func setOrigin(_ sample: Int64) throws {
        try lock.withLock {
            guard sample >= 0, frames == 0 || sample == origin else { throw CocoaError(.fileReadCorruptFile) }
            origin = sample
        }
    }

    /// ADM BWF already contains decoded PCM. Publish its source format and
    /// duration without copying that PCM into a temporary sidecar.
    func configureDirectSource(rate: Int, channels: Int, frames: Int64, hasLFE: Bool) {
        lock.withLock {
            guard self.frames == 0 else { return }
            self.rate = Double(rate); self.channels = channels; self.origin = 0
            self.frames = frames; self.hasLFE = hasLFE
            windowFrames = max(1, rate / 50)
            isDirectSource = true
        }
    }

    /// Keep short-lived level windows for the ADM monitor while direct PCM is
    /// read from the source file. This stores only peaks, never audio samples.
    func updateDirectSourcePeaks(_ samples: [Float], startingAt frame: Int64) {
        lock.withLock {
            guard isDirectSource, channels > 0, frame >= 0,
                  samples.count.isMultiple(of: channels) else { return }
            let count = samples.count / channels
            var cursor = 0
            while cursor < count {
                let absoluteFrame = frame + Int64(cursor)
                let window = absoluteFrame / Int64(windowFrames)
                let offsetInWindow = Int(absoluteFrame % Int64(windowFrames))
                let length = min(windowFrames - offsetInWindow, count - cursor)
                var peak = liveWindows[window] ?? Array(repeating: 0, count: channels)
                for channel in 0..<channels {
                    var value = peak[channel]
                    for index in 0..<length {
                        let sample = samples[(cursor + index) * channels + channel]
                        if sample.isFinite { value = max(value, abs(sample)) }
                    }
                    peak[channel] = value
                }
                if liveWindows[window] == nil { liveWindowOrder.append(window) }
                liveWindows[window] = peak
                cursor += length
            }
            if liveWindowOrder.count > 1200 {
                let removeCount = liveWindowOrder.count - 1000
                for old in liveWindowOrder.prefix(removeCount) { liveWindows[old] = nil }
                liveWindowOrder.removeFirst(removeCount)
            }
        }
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
        try appendLock.withLock {
            if writer == nil {
                FileManager.default.createFile(atPath: url.path, contents: nil)
                writer = try FileHandle(forWritingTo: url)
                writerRate = header[0]; writerChannels = count; writerHasLFE = header[3] == 1
                writerWindowFrames = max(1, header[0] / 50)
                writerPeaks = Array(repeating: 0, count: count)
            }
            guard writerChannels == count, writerRate == header[0], writerHasLFE == (header[3] == 1) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            let audio = record.dropFirst(16 + skip * count * 4)
            try writer?.write(contentsOf: audio)
            var completed: [[Float]] = []
            audio.withUnsafeBytes { raw in
                let samples = raw.bindMemory(to: Float.self).baseAddress!
                var cursor = 0
                while cursor < header[2] - skip {
                    let length = min(writerWindowFrames - pendingFrames, header[2] - skip - cursor)
                    for channel in 0..<count {
                        var peak: Float = 0
                        vDSP_maxmgv(samples + cursor * count + channel, vDSP_Stride(count),
                                    &peak, vDSP_Length(length))
                        if !peak.isFinite {
                            peak = 0
                            for frame in 0..<length {
                                let value = samples[(cursor + frame) * count + channel]
                                if value.isFinite { peak = max(peak, abs(value)) }
                            }
                        }
                        writerPeaks[channel] = max(writerPeaks[channel], peak)
                    }
                    cursor += length; pendingFrames += length
                    if pendingFrames == writerWindowFrames {
                        completed.append(writerPeaks)
                        writerPeaks = Array(repeating: 0, count: count); pendingFrames = 0
                    }
                }
            }
            // Publish only fully written samples and their matching peak windows.
            lock.withLock {
                rate = Double(writerRate); channels = writerChannels; hasLFE = writerHasLFE
                windowFrames = writerWindowFrames
                windows.append(contentsOf: completed)
                pendingPeaks = writerPeaks
                frames += Int64(header[2] - skip)
            }
        }
    }

    func peaks(at seconds: Double, includingLFE: Bool = false) -> [Float] {
        lock.withLock {
            guard rate > 0, seconds >= 0 else { return [] }
            let frame = Int64(seconds * rate) - origin
            guard frame >= 0 else { return [] }
            let index = Int(frame) / windowFrames
            let peaks: [Float]
            if isDirectSource {
                peaks = liveWindows[Int64(index)] ?? []
            } else {
                peaks = windows.indices.contains(index) ? windows[index] : (index == windows.count ? pendingPeaks : [])
            }
            return hasLFE && !includingLFE ? Array(peaks.dropLast()) : peaks
        }
    }

    deinit { try? writer?.close() }
}
