import AVFoundation
import Accelerate

enum BinauralPlaybackSource: String, CaseIterable, Sendable {
    case core = "基础层"
    case objects = "对象解码"
    case rendered = "扬声器布局渲染"
}

struct PlaybackGainTest: Sendable {
    static let playbackDefaults: Self = {
        var settings = Self(enabled: true)
        settings[.core] = 3.5
        settings[.objects] = 3
        settings[.rendered] = 14
        return settings
    }()

    var enabled: Bool
    init(enabled: Bool = false) { self.enabled = enabled }
    private var levels: [BinauralPlaybackSource: Double] = [:]

    subscript(source: BinauralPlaybackSource) -> Double {
        get { levels[source] ?? 0 }
        set { levels[source] = newValue.isFinite ? min(18, max(-18, newValue)) : 0 }
    }

    func gain(for source: BinauralPlaybackSource?) -> Float {
        guard enabled, let source else { return 1 }
        return Float(pow(10, self[source] / 20))
    }
}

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
    var coreDisabledChannels: Set<Int> = []
    private var leftWeights: [Float]
    private var rightWeights: [Float]
    var peaks: [Float]
    var paused = false
    var stopped = false
    var ended = false
    var frames: Int64 = 0
    var volume: Float = 1
    var outputGain: Float = 1
    var fadeInFrames = 0
    var fadeInRemaining = 0

    // The render callback owns the ramp once the engine starts.
    func applyPlaybackFade(to buffers: UnsafeMutableAudioBufferListPointer, frames: Int, source: PlaybackPCM) {
        guard fadeInRemaining > 0, !source.lock.withLock({ source.paused }) else { return }
        let count = min(frames, fadeInRemaining)
        let offset = fadeInFrames - fadeInRemaining
        for buffer in buffers {
            guard let samples = buffer.mData?.assumingMemoryBound(to: Float.self) else { continue }
            for frame in 0..<min(count, Int(buffer.mDataByteSize) / MemoryLayout<Float>.stride) {
                samples[frame] *= Float(offset + frame) / Float(fadeInFrames)
            }
        }
        fadeInRemaining -= count
    }

    var outputPeaks: [Float] = [0, 0]
    var outputMuted: Set<Int> = []
    var outputSolo: Set<Int> = []
    var outputAlarms: Set<Int> = []
    var followsADM = false
    #if BINAURAL_APP
    var binauralPending = false
    // Set once before publishing this stream. Called on the FFT producer, outside the PCM lock.
    var binauralTimeline: (@Sendable (Int64) -> [ADMObjectPosition]?)?
    private var objectMuted: Set<String> = []
    private var objectSolo: Set<String> = []
    private var binauralPositions: [ADMObjectPosition] = []
    private var convolver: PlayerConvolver?
    #endif
    private var smoothWeights = false
    private var currentLeft: [Float]
    private var currentRight: [Float]
    private var weightStep: Float = 1
    var drained: Bool { queued == 0 }
    var availableFrames: Int { lock.withLock { queued / channels } }

    private var testGain: Float = 1
    func applyGainTest(_ settings: PlaybackGainTest) {
        let gain = settings.gain(for: playbackSource)
        lock.withLock { testGain = gain }
    }
    let playbackSource: BinauralPlaybackSource?
    init(names: [String], playbackSource: BinauralPlaybackSource? = nil) {
        self.playbackSource = playbackSource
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
        #if BINAURAL_APP
        binauralPositions = objects
        objectMuted = muted
        objectSolo = solo
        #endif
        smoothWeights = spatialPan
        weightStep = Float(1 - exp(-1 / (rate * 0.08)))
        let gain = Float(1 / sqrt(Double(max(1, objects.count / 2))))
        // 先把所有通道清零：本帧没有位置信息的通道必须静音。
        // 否则它们会停在构造时的 baseLeft/baseRight（ADM 对象通道名是
        // "Object"，匹配不到 L/R，两者都是 0.707），表现为声音全在中间。
        for index in 0..<channels {
            leftWeights[index] = 0
            rightWeights[index] = 0
        }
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

    private var disabledSpeakerChannels: Set<Int> = []

    // Caller holds lock.
    func setChannels(muted: Set<Int>, solo: Set<Int>) {
        disabledSpeakerChannels = Set(names.indices.filter { muted.contains($0) || (!solo.isEmpty && !solo.contains($0)) })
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
    func renderMultichannel(_ count: Int, _ buffers: UnsafeMutableAudioBufferListPointer, map: [Int], offset: Int = 0) -> Int {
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
        // 显示口径与出声口径分开：
        // - 设备电平表只反映用户音量，读到的是补偿前的原始电平；
        // - 输出补偿（模式增益）单独施加，只用于出声与过载判定。
        // 这样补偿把 −20 抬到 −7 时，表上仍然显示 −20。
        let gain = volume

        for out in 0..<buffers.count {
            guard let data = buffers[out].mData else { continue }
            let destination = data.assumingMemoryBound(to: Float.self).advanced(by: offset)
            let source = map.indices.contains(out) ? map[out] : -1
            guard (0..<channels).contains(source), outEnabled[out],
                  !disabledSpeakerChannels.contains(source), !coreDisabledChannels.contains(source) else {
                vDSP_vclr(destination, 1, vDSP_Length(available))
                continue
            }
            // 从环形缓冲取出一段连续数据（可能跨尾到头）。
            let first = min(available, (capacity - readIndex) / channels)
            let base = samples.withUnsafeBufferPointer { $0.baseAddress! + readIndex }
            let tailStart = samples.withUnsafeBufferPointer { $0.baseAddress! }
            // Each ring segment is interleaved. Gather the selected channel
            // from both sides of the wrap directly into the output buffer;
            // copying `first` floats to a frame-sized scratch buffer would
            // lose the channel stride and read past that buffer.
            if first < available {
                vDSP_vsmul(base.advanced(by: source), vDSP_Stride(channels), [gain],
                           destination, 1, vDSP_Length(first))
                vDSP_vsmul(tailStart.advanced(by: source), vDSP_Stride(channels), [gain],
                           destination.advanced(by: first), 1, vDSP_Length(available - first))
            } else {
                // 通道在交错数据里步长为 channels。
                vDSP_vsmul(base.advanced(by: source), channels, [gain],
                           destination, 1, vDSP_Length(available))
            }
            // 峰值：补偿前。
            var peak: Float = 0
            vDSP_maxmgv(destination, 1, &peak, vDSP_Length(available))
            if out < outputPeaks.count, peak > outputPeaks[out] { outputPeaks[out] = peak }

            // 再过输出补偿，过载按真实输出判定。
            var outPeak = peak
            if outputGain != 1 {
                var compensation = outputGain
                vDSP_vsmul(destination, 1, &compensation, destination, 1, vDSP_Length(available))
                vDSP_maxmgv(destination, 1, &outPeak, vDSP_Length(available))
                Self.softClip(destination, count: available)
            }
            if outPeak >= 1 { outputAlarms.insert(out) }
        }

        // 更新源峰值（电平表用），按通道取最大绝对值。
        for ch in 0..<channels {
            let first = min(available, (capacity - readIndex) / channels)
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

    func render(_ count: Int, _ buffers: UnsafeMutableAudioBufferListPointer, offset: Int = 0) {
        lock.lock(); defer { lock.unlock() }
        guard !paused, !stopped, buffers.count >= 2 else {
            if offset == 0 {
                for buffer in buffers { if let data = buffer.mData { memset(data, 0, Int(buffer.mDataByteSize)) } }
            }
            return
        }
        let available = min(count, queued / channels)
        guard available > 0 else {
            if offset == 0 {
                for buffer in buffers { if let data = buffer.mData { memset(data, 0, Int(buffer.mDataByteSize)) } }
            }
            return
        }
        let left = buffers[0].mData!.assumingMemoryBound(to: Float.self).advanced(by: offset)
        let right = buffers[1].mData!.assumingMemoryBound(to: Float.self).advanced(by: offset)
        vDSP_vclr(left, 1, vDSP_Length(available))
        vDSP_vclr(right, 1, vDSP_Length(available))

        let leftEnabled = !outputMuted.contains(0) && (outputSolo.isEmpty || outputSolo.contains(0))
        let rightEnabled = !outputMuted.contains(1) && (outputSolo.isEmpty || outputSolo.contains(1))
        // 混音阶段只乘用户音量：这一层的电平才是电平表要显示的原始值。
        // 输出补偿在测完峰值之后再施加。
        let gain = volume

        // 逐通道整段混音：先把该通道连续取出（可能跨环），再加权累加到左右。
        // 相比 16×512 的逐样本双层循环，这是数量级的提速。
        // capacity 与 readIndex 都是「样本」单位，转成帧必须除以 channels，
        // 否则跨环判断错误、vDSP 会读到缓冲之外（EXC_BAD_ACCESS）。
        let first = min(available, (capacity - readIndex) / channels)
        for channel in 0..<channels {
            // 平滑权重必须在这里推进，且步长要按块长补偿。
            // 原实现是逐样本更新（每帧推进一次 weightStep），改成分块渲染后
            // 一个块内只推进一次；若不补偿，权重会几乎不动——currentLeft /
            // currentRight 长期停在构造值 0.707，表现为声音全挤在中间。
            // 这里用「块内等效步长」一次推到块末，结果与逐样本一致。
            if smoothWeights {
                let steps = Float(available)
                let blockStep = 1 - pow(1 - weightStep, steps)
                currentLeft[channel] += (leftWeights[channel] - currentLeft[channel]) * blockStep
                currentRight[channel] += (rightWeights[channel] - currentRight[channel]) * blockStep
            }
            let lw = smoothWeights ? currentLeft[channel] : leftWeights[channel]
            let rw = smoothWeights ? currentRight[channel] : rightWeights[channel]

            samples.withUnsafeBufferPointer { buffer in
                let base = buffer.baseAddress!.advanced(by: readIndex + channel)
                // 峰值
                var peak: Float = 0
                vDSP_maxmgv(base, channels, &peak, vDSP_Length(first))
                if first < available {
                    var tail: Float = 0
                    vDSP_maxmgv(buffer.baseAddress!.advanced(by: channel), channels,
                                &tail, vDSP_Length(available - first))
                    peak = max(peak, tail)
                }
                if peak > peaks[channel] { peaks[channel] = peak }

                var lwf = lw, rwf = rw
                if leftEnabled, lw != 0 {
                    // D = A*B + C：把该通道以步长 channels 加到 left 上。
                    vDSP_vsma(base, vDSP_Stride(channels), &lwf, left, 1,
                              left, 1, vDSP_Length(first))
                    if first < available {
                        vDSP_vsma(buffer.baseAddress!.advanced(by: channel), vDSP_Stride(channels),
                                  &lwf, left.advanced(by: first), 1,
                                  left.advanced(by: first), 1, vDSP_Length(available - first))
                    }
                }
                if rightEnabled, rw != 0 {
                    vDSP_vsma(base, vDSP_Stride(channels), &rwf, right, 1,
                              right, 1, vDSP_Length(first))
                    if first < available {
                        vDSP_vsma(buffer.baseAddress!.advanced(by: channel), vDSP_Stride(channels),
                                  &rwf, right.advanced(by: first), 1,
                                  right.advanced(by: first), 1, vDSP_Length(available - first))
                    }
                }
            }
        }

        // 整体增益、电平测量与软限幅。
        //
        // 顺序很关键：先按用户音量乘，再读峰值写进电平表，最后才施加输出
        // 补偿。表显示的是补偿前的原始电平（−20 补偿到 −7 时仍显示 −20），
        // 补偿只影响实际出声与过载判定。
        var g = gain
        vDSP_vsmul(left, 1, &g, left, 1, vDSP_Length(available))
        vDSP_vsmul(right, 1, &g, right, 1, vDSP_Length(available))

        var lp: Float = 0, rp: Float = 0
        vDSP_maxmgv(left, 1, &lp, vDSP_Length(available))
        vDSP_maxmgv(right, 1, &rp, vDSP_Length(available))
        if lp > outputPeaks[0] { outputPeaks[0] = lp }
        if rp > outputPeaks[1] { outputPeaks[1] = rp }

        // 硬裁剪会把大量样本切平产生刺耳失真；这里用 tanh 形状的软饱和，
        // 超过 0.7 后逐渐压缩，峰值仍限制在 1。
        var compensation = outputGain
        if compensation != 1 {
            vDSP_vsmul(left, 1, &compensation, left, 1, vDSP_Length(available))
            vDSP_vsmul(right, 1, &compensation, right, 1, vDSP_Length(available))
        }
        if channels > 2 || followsADM || compensation * gain > 1 {
            Self.softClip(left, count: available)
            Self.softClip(right, count: available)
        }

        var outL: Float = 0, outR: Float = 0
        vDSP_maxmgv(left, 1, &outL, vDSP_Length(available))
        vDSP_maxmgv(right, 1, &outR, vDSP_Length(available))
        if outL >= 1 { outputAlarms.insert(0) }
        if outR >= 1 { outputAlarms.insert(1) }

        readIndex = (readIndex + available * channels) % capacity
        queued -= available * channels
        frames += Int64(available)
    }

    /// 软饱和限幅：|x| <= 0.7 时近似线性，超过后平滑压缩到 1。
    /// 避免高增益下的硬裁剪失真，同时保证不越界。
    static func softClip(_ buffer: UnsafeMutablePointer<Float>, count: Int) {
        for index in 0..<count {
            let x = buffer[index]
            if x > 0.7 {
                buffer[index] = 0.7 + 0.3 * tanh((x - 0.7) / 0.3)
            } else if x < -0.7 {
                buffer[index] = -0.7 - 0.3 * tanh((-x - 0.7) / 0.3)
            }
        }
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

#if BINAURAL_APP
extension PlaybackPCM {
    // Only the producer touches the FFT state. Release the PCM lock before convolution.
    func binauralBlock(_ count:Int, bank:ImpulseBank, config:BinauralSettingsConfig, speakers:Bool = false, queuedFrames:Int = 0)->[Float]? {
        if convolver==nil {convolver=PlayerConvolver(names:names,rate:bank.rate,order:config.order)}
        guard let processor=convolver else{return nil}
        if processor.order != config.order {
            processor.points=PlayerConvolver.speakers(names,config.order)
            processor.order=config.order
        }
        let timed = count > 0 ? binauralTimeline?(lock.withLock { frames }) : nil
        lock.lock()
        guard !paused,!stopped,queued>=count*channels else{lock.unlock();return nil}
        // One block ramp prevents clicks during live A/B changes.
        let target = testGain
        let previous = processor.previousPlaybackGain ?? target
        let step = (target - previous) / Float(max(count, 1))
        if timed != nil {
            for i in 0..<channels { processor.active[i] = false }
            if let lfeIndex {
                let id = ADMObjectPosition.lfeID
                processor.active[lfeIndex] = !objectMuted.contains(id) && (objectSolo.isEmpty || objectSolo.contains(id))
            }
        }
        for p in (timed ?? binauralPositions) where p.ordinal>0 && p.ordinal<=channels {
            let index=p.ordinal-1
            if timed != nil {
                processor.active[index] = !objectMuted.contains(p.id) && (objectSolo.isEmpty || objectSolo.contains(p.id))
            }
            processor.points[index]=BRPoint(x:Float(p.x),y:Float(p.y),z:Float(p.z),width:Float(p.extent.x),lfe:names[index].hasPrefix("LFE") ? 1:0)
        }
        // Legacy outputGain is only a mute gate. Apply test gain once before the linked limiter.
        let scale: Float = outputGain == 0 ? 0 : volume
        for c in 0..<channels {
            let audible = timed != nil ? processor.active[c] : (leftWeights[c] != 0 || rightWeights[c] != 0)
            let enabled = audible && !disabledSpeakerChannels.contains(c) && !coreDisabledChannels.contains(c)
            var peak:Float=0
            for i in 0..<count {
                let value=samples[(readIndex+i*channels+c)%capacity]
                peak=max(peak,abs(value))
                processor.input[i*channels+c] = enabled ? value * scale * (previous + Float(i+1) * step) : 0
            }
            processor.roomLevels[c] = enabled ? peak * abs(scale) : 0
            peaks[c]=max(peaks[c],peak)
        }
        if count > 0 { processor.previousPlaybackGain = target }
        if count<512 {for i in count*channels..<processor.input.count {processor.input[i]=0}}
        readIndex=(readIndex+count*channels)%capacity
        queued-=count*channels
        frames+=Int64(count)
        let muted=outputMuted,solo=outputSolo
        let fade=fadeInRemaining,total=max(1,fadeInFrames)
        fadeInRemaining=max(0,fade-count)
        lock.unlock()
        var out=[Float](repeating:0,count:1024)
        var controls = config.controls
        controls.speakers = speakers ? 1 : 0
        var renderedPoints = processor.points
        if !speakers, let pose = HeadPose.live.current(lead: Double(queuedFrames)/Double(bank.rate)) {
            HeadPose.rotate(&renderedPoints, by:pose)
        }
        brRender(processor.dsp,bank.pointer,processor.input,renderedPoints,controls,&out)
        RoomFeed.publish(renderedPoints, processor.roomLevels, brRoomLevels(processor.dsp), bank.info.taps <= 4096, config: config)
        processor.lastBank=bank
        for ear in 0..<2 {
            let enabled = !muted.contains(ear) && (solo.isEmpty || solo.contains(ear))
            var peak:Float=0
            for i in 0..<512 {
                let index=i*2+ear
                if !enabled {out[index]=0}
                else if i<fade {out[index]*=Float(total-fade+i)/Float(total)}
                peak=max(peak,abs(out[index]))
            }
            lock.withLock{
                outputPeaks[ear]=max(outputPeaks[ear],peak)
                if peak>=1 {outputAlarms.insert(ear)}
            }
        }
        return out
    }
}
#endif
