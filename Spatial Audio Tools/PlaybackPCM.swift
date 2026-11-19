import AVFoundation
import Accelerate

/// Fixed-capacity ring buffer. The audio callback never grows or compacts arrays,
/// and speaker weights are computed when controls change, not per sample.
final class PlaybackPCM: @unchecked Sendable {
    let lock = NSLock()
    let channels: Int
    /// 源通道名，供多声道输出时按名字匹配到布局扬声器。
    let names: [String]
    private let capacity: Int
    private var samples: [Float]
    private var readIndex = 0
    private var writeIndex = 0
    private var queued = 0
    private let baseLeft: [Float]
    private let baseRight: [Float]
    private let lfeIndex: Int?
    private var leftWeights: [Float]
    private var rightWeights: [Float]
    var peaks: [Float]
    var paused = false
    var stopped = false
    var ended = false
    var frames: Int64 = 0
    var volume: Float = 1
    var outputGain: Float = 1
    var outputPeaks: [Float] = [0, 0]
    var outputMuted: Set<Int> = []
    var outputSolo: Set<Int> = []
    var outputAlarms: Set<Int> = []
    var followsADM = false
    private var smoothWeights = false
    private var currentLeft: [Float]
    private var currentRight: [Float]
    private var weightStep: Float = 1
    var drained: Bool { queued == 0 }
    var availableFrames: Int { lock.withLock { queued / channels } }

    init(names: [String]) {
        self.names = names
        channels = names.count
        lfeIndex = names.firstIndex(of: "LFE")
        capacity = names.count * 96_000
        samples = Array(repeating: 0, count: capacity)
        peaks = Array(repeating: 0, count: names.count)
        let gain = Float(1 / sqrt(Double(max(1, names.count / 2))))
        baseLeft = names.map { $0.hasPrefix("LFE") ? gain * 0.5 : ($0.hasPrefix("L") ? gain : ($0.hasPrefix("R") ? 0 : gain * 0.707)) }
        baseRight = names.map { $0.hasPrefix("LFE") ? gain * 0.5 : ($0.hasPrefix("R") ? gain : ($0.hasPrefix("L") ? 0 : gain * 0.707)) }
        leftWeights = baseLeft
        rightWeights = baseRight
        currentLeft = baseLeft
        currentRight = baseRight
    }

    // Caller holds lock; positions are ordered by the admitted ADM track map.
    func setObjects(_ objects: [ADMObjectPosition], muted: Set<String>, solo: Set<String>, rate: Double,
                    spatialPan: Bool = true) {
        smoothWeights = spatialPan
        weightStep = Float(1 - exp(-1 / (rate * 0.08)))
        let gain = Float(1 / sqrt(Double(max(1, objects.count / 2))))
        for object in objects {
            let index = object.ordinal - 1
            guard (0..<channels).contains(index) else { continue }
            let enabled = !muted.contains(object.id) && (solo.isEmpty || solo.contains(object.id))
            if spatialPan {
                let pan = Float(min(1, max(0, (object.x + 1) / 2)))
                leftWeights[index] = enabled ? sqrt(1 - pan) * gain : 0
                rightWeights[index] = enabled ? sqrt(pan) * gain : 0
            } else {
                leftWeights[index] = enabled ? baseLeft[index] : 0
                rightWeights[index] = enabled ? baseRight[index] : 0
            }
        }
        if let index = lfeIndex {
            let enabled = !muted.contains(ADMObjectPosition.lfeID) && (solo.isEmpty || solo.contains(ADMObjectPosition.lfeID))
            leftWeights[index] = enabled ? baseLeft[index] : 0
            rightWeights[index] = enabled ? baseRight[index] : 0
        }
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
            samples.withUnsafeMutableBufferPointer { destination in
                values.withUnsafeBufferPointer { source in
                    guard let input = source.baseAddress, let output = destination.baseAddress else { return }
                    let first = min(values.count, capacity - writeIndex)
                    output.advanced(by: writeIndex).update(from: input, count: first)
                    if first < values.count {
                        output.update(from: input.advanced(by: first), count: values.count - first)
                    }
                }
            }
            writeIndex = (writeIndex + values.count) % capacity
            queued += values.count
            return true
        }
    }

    /// 多声道渲染：把每个源通道按其所属扬声器直接写到对应输出缓冲。
    /// 用于「按所选布局输出」（如 9.1.6 的 16 路），而不是下混成双声道。
    /// 多声道渲染：按 map 把源通道送到对应输出缓冲。
    /// 用 vDSP 逐通道整段拷贝，避免 16×512 的双层逐样本循环
    /// （那是解码变慢、实时回调超时的直接原因）。
    @discardableResult
    func renderMultichannel(_ count: Int, _ buffers: UnsafeMutableAudioBufferListPointer, map: [Int]) -> Int {
        lock.lock(); defer { lock.unlock() }
        guard !paused, !stopped else { return 0 }
        let available = min(count, queued / channels)
        guard available > 0 else { return 0 }

        // 预先把静音/独奏判断提到循环外，避免每样本查 Set。
        var outEnabled = [Bool](repeating: true, count: buffers.count)
        for out in 0..<buffers.count {
            outEnabled[out] = !outputMuted.contains(out)
                && (outputSolo.isEmpty || outputSolo.contains(out))
        }
        let gain = volume * outputGain
        var scratch = [Float](repeating: 0, count: available)

        for out in 0..<buffers.count {
            guard let data = buffers[out].mData else { continue }
            let destination = data.assumingMemoryBound(to: Float.self)
            let source = map.indices.contains(out) ? map[out] : -1
            guard (0..<channels).contains(source), outEnabled[out] else {
                vDSP_vclr(destination, 1, vDSP_Length(available))
                continue
            }
            // 从环形缓冲取出一段连续数据（可能跨尾到头）。
            let first = min(available, capacity - readIndex)
            let base = samples.withUnsafeBufferPointer { $0.baseAddress! + readIndex }
            let tailStart = samples.withUnsafeBufferPointer { $0.baseAddress! }
            // 跨环时先拼到 scratch，再整段处理。
            if first < available {
                scratch.withUnsafeMutableBufferPointer { dst in
                    dst.baseAddress!.update(from: base, count: first)
                    dst.baseAddress!.advanced(by: first).update(from: tailStart, count: available - first)
                }
                scratch.withUnsafeBufferPointer { src in
                    vDSP_vsmul(src.baseAddress!.advanced(by: source),
                               1, [gain], destination, 1, vDSP_Length(available))
                }
            } else {
                // 通道在交错数据里步长为 channels。
                vDSP_vsmul(base.advanced(by: source), channels, [gain],
                           destination, 1, vDSP_Length(available))
            }
            // 峰值
            var peak: Float = 0
            vDSP_maxmgv(destination, 1, &peak, vDSP_Length(available))
            if abs(peak) >= 1 { outputAlarms.insert(out) }
            if out < outputPeaks.count, peak > outputPeaks[out] { outputPeaks[out] = peak }
        }

        // 更新源峰值（电平表用），按通道取最大绝对值。
        for ch in 0..<channels {
            let first = min(available, capacity - readIndex)
            var peak: Float = 0
            samples.withUnsafeBufferPointer { p in
                vDSP_maxmgv(p.baseAddress!.advanced(by: readIndex + ch), channels,
                            &peak, vDSP_Length(first))
                if first < available {
                    var tailPeak: Float = 0
                    vDSP_maxmgv(p.baseAddress!.advanced(by: ch), channels,
                                &tailPeak, vDSP_Length(available - first))
                    peak = max(peak, tailPeak)
                }
            }
            if peak > peaks[ch] { peaks[ch] = peak }
        }

        readIndex = (readIndex + available * channels) % capacity
        queued -= available * channels
        frames += Int64(available)
        return available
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
                if smoothWeights {
                    currentLeft[channel] += (leftWeights[channel] - currentLeft[channel]) * weightStep
                    currentRight[channel] += (rightWeights[channel] - currentRight[channel]) * weightStep
                }
                l += value * (smoothWeights ? currentLeft[channel] : leftWeights[channel])
                r += value * (smoothWeights ? currentRight[channel] : rightWeights[channel])
            }
            readIndex += channels
            if readIndex == capacity { readIndex = 0 }
            l = leftEnabled ? l * volume * outputGain : 0
            r = rightEnabled ? r * volume * outputGain : 0
            if abs(l) >= 1 { outputAlarms.insert(0) }
            if abs(r) >= 1 { outputAlarms.insert(1) }
            left[frame] = max(-1, min(1, l))
            right[frame] = max(-1, min(1, r))
            outputPeaks[0] = max(outputPeaks[0], abs(left[frame]))
            outputPeaks[1] = max(outputPeaks[1], abs(right[frame]))
        }
        queued -= available * channels
        frames += Int64(available)
    }

    /// Advance the non-selected source ring by the same number of frames so
    /// switching output modes never introduces a timing jump.
    func discard(_ count: Int) {
        lock.lock(); defer { lock.unlock() }
        guard !paused, !stopped else { return }
        let available = min(count, queued / channels)
        guard available > 0 else { return }
        for _ in 0..<available {
            for channel in 0..<channels {
                peaks[channel] = max(peaks[channel], abs(samples[readIndex + channel]))
            }
            readIndex += channels
            if readIndex == capacity { readIndex = 0 }
        }
        queued -= available * channels
        frames += Int64(available)
    }
}
