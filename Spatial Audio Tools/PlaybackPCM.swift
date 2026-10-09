import AVFoundation

/// Fixed-capacity ring buffer. The audio callback never grows or compacts arrays,
/// and speaker weights are computed when controls change, not per sample.
final class PlaybackPCM: @unchecked Sendable {
    let lock = NSLock()
    let channels: Int
    private let capacity: Int
    private var samples: [Float]
    private var readIndex = 0
    private var writeIndex = 0
    private var queued = 0
    private let baseLeft: [Float]
    private let baseRight: [Float]
    private var leftWeights: [Float]
    private var rightWeights: [Float]
    var peaks: [Float]
    var paused = false
    var stopped = false
    var ended = false
    var frames: Int64 = 0
    var volume: Float = 1
    var outputPeaks: [Float] = [0, 0]
    var outputMuted: Set<Int> = []
    var outputSolo: Set<Int> = []
    var outputHeldPeaks: [Float] = [0, 0]
    var outputAlarms: Set<Int> = []
    var drained: Bool { queued == 0 }

    init(names: [String]) {
        channels = names.count
        capacity = names.count * 96_000
        samples = Array(repeating: 0, count: capacity)
        peaks = Array(repeating: 0, count: names.count)
        let gain = Float(1 / sqrt(Double(max(1, names.count / 2))))
        baseLeft = names.map { $0 == "LFE" ? gain * 0.5 : ($0.hasPrefix("L") ? gain : ($0.hasPrefix("R") ? 0 : gain * 0.707)) }
        baseRight = names.map { $0 == "LFE" ? gain * 0.5 : ($0.hasPrefix("R") ? gain : ($0.hasPrefix("L") ? 0 : gain * 0.707)) }
        leftWeights = baseLeft
        rightWeights = baseRight
    }

    // Caller holds lock.
    func setChannels(muted: Set<Int>, solo: Set<Int>) {
        for index in 0..<channels {
            let enabled = !muted.contains(index) && (solo.isEmpty || solo.contains(index))
            leftWeights[index] = enabled ? baseLeft[index] : 0
            rightWeights[index] = enabled ? baseRight[index] : 0
        }
    }

    func push(_ values: [Float]) -> Bool {
        lock.withLock {
            guard !stopped, values.count <= capacity - queued else { return false }
            for value in values {
                samples[writeIndex] = value
                writeIndex += 1
                if writeIndex == capacity { writeIndex = 0 }
            }
            queued += values.count
            return true
        }
    }

    func render(_ count: Int, _ buffers: UnsafeMutableAudioBufferListPointer) {
        lock.lock(); defer { lock.unlock() }
        for buffer in buffers { if let data = buffer.mData { memset(data, 0, Int(buffer.mDataByteSize)) } }
        guard !paused, !stopped, buffers.count >= 2 else { return }
        let available = min(count, queued / channels)
        guard available > 0 else { return }
        let left = buffers[0].mData!.assumingMemoryBound(to: Float.self)
        let right = buffers[1].mData!.assumingMemoryBound(to: Float.self)
        let leftEnabled = !outputMuted.contains(0) && (outputSolo.isEmpty || outputSolo.contains(0))
        let rightEnabled = !outputMuted.contains(1) && (outputSolo.isEmpty || outputSolo.contains(1))
        for frame in 0..<available {
            var l: Float = 0, r: Float = 0
            for channel in 0..<channels {
                let value = samples[readIndex + channel]
                peaks[channel] = max(peaks[channel], abs(value))
                l += value * leftWeights[channel]
                r += value * rightWeights[channel]
            }
            readIndex += channels
            if readIndex == capacity { readIndex = 0 }
            l = leftEnabled ? l * volume : 0
            r = rightEnabled ? r * volume : 0
            if abs(l) >= 1 { outputAlarms.insert(0) }
            if abs(r) >= 1 { outputAlarms.insert(1) }
            left[frame] = max(-1, min(1, l))
            right[frame] = max(-1, min(1, r))
            outputPeaks[0] = max(outputPeaks[0], abs(left[frame]))
            outputPeaks[1] = max(outputPeaks[1], abs(right[frame]))
            outputHeldPeaks[0] = max(outputHeldPeaks[0], abs(left[frame]))
            outputHeldPeaks[1] = max(outputHeldPeaks[1], abs(right[frame]))
        }
        queued -= available * channels
        frames += Int64(available)
    }
}
