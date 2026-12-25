import AVFoundation
import AudioToolbox

private final class SystemMultichannelRendererPump: @unchecked Sendable {
    private struct Packet {
        let buffer: CMSampleBuffer
        let endFrame: Int64
    }

    private let renderer: AVSampleBufferAudioRenderer
    private let synchronizer: AVSampleBufferRenderSynchronizer
    private let pcm: AVAudioPCMBuffer
    private let interleaved: AVAudioPCMBuffer
    private let timescale: CMTimeScale
    private let maximumBufferedFrames: Int64
    private let mediaQueue = DispatchQueue(label: "com.xiaoliya.spatools.multichannel-renderer", qos: .userInitiated)
    private let stateLock = NSLock()
    private var submittedFrames: Int64 = 0
    private var packets: [Packet] = []
    private var flushObserver: (any NSObjectProtocol)?
    private var mediaRequestActive = false
    private var requestedPause = true
    private var renderBlock: (@Sendable (Int, UnsafeMutableAudioBufferListPointer) -> Int)?
    private var pendingError: Error?

    init(renderer: AVSampleBufferAudioRenderer, synchronizer: AVSampleBufferRenderSynchronizer,
         pcm: AVAudioPCMBuffer, interleaved: AVAudioPCMBuffer, rate: Double) {
        self.renderer = renderer
        self.synchronizer = synchronizer
        self.pcm = pcm
        self.interleaved = interleaved
        timescale = CMTimeScale(rate)
        maximumBufferedFrames = max(1, Int64(rate * 0.25))
        synchronizer.addRenderer(renderer)
        synchronizer.delaysRateChangeUntilHasSufficientMediaData = false
        synchronizer.setRate(0, time: .zero)
        flushObserver = NotificationCenter.default.addObserver(
            forName: .AVSampleBufferAudioRendererWasFlushedAutomatically, object: renderer, queue: nil
        ) { [weak self] _ in
            guard let self else { return }
            self.mediaQueue.async { [weak self] in self?.restoreQueuedAudio() }
        }
    }

    var playedFrames: Int64 {
        let time = synchronizer.currentTime()
        guard time.isNumeric else { return 0 }
        let frame = CMTimeConvertScale(time, timescale: timescale, method: .roundTowardZero).value
        let submitted = stateLock.withLock { submittedFrames }
        return min(submitted, max(0, frame))
    }

    var isDrained: Bool { playedFrames >= stateLock.withLock { submittedFrames } }

    var diagnosticSummary: String {
        let submitted = stateLock.withLock { submittedFrames }
        return "渲染器状态=\(renderer.status)，已提交=\(submitted)帧，已播放=\(playedFrames)帧"
    }

    func pause() {
        stateLock.withLock { requestedPause = true }
        mediaQueue.sync {
            stopRequestingMediaData()
            synchronizer.rate = 0
        }
    }

    func stop() {
        pause()
        mediaQueue.sync {
            if let flushObserver {
                NotificationCenter.default.removeObserver(flushObserver)
                self.flushObserver = nil
            }
            renderer.flush()
            packets.removeAll()
        }
    }

    func update(paused: Bool, render: @escaping @Sendable (Int, UnsafeMutableAudioBufferListPointer) -> Int) throws {
        let error = stateLock.withLock { () -> Error? in
            let error = pendingError
            pendingError = nil
            requestedPause = paused
            renderBlock = render
            return error
        }
        if let error { throw error }
        guard !paused else {
            mediaQueue.sync {
                stopRequestingMediaData()
                synchronizer.rate = 0
            }
            return
        }

        mediaQueue.async { [weak self] in
            guard let self else { return }
            self.requestMediaDataWhenReady()
            self.pumpReadyMediaData()
        }
    }

    private func requestMediaDataWhenReady() {
        guard !mediaRequestActive else { return }
        mediaRequestActive = true
        renderer.requestMediaDataWhenReady(on: mediaQueue) { [weak self] in
            self?.pumpReadyMediaData()
        }
    }

    private func stopRequestingMediaData() {
        guard mediaRequestActive else { return }
        mediaRequestActive = false
        renderer.stopRequestingMediaData()
    }

    /// AVQueuedSampleBufferRendering readiness changes asynchronously. Keep a
    /// request active while the renderer has room so it asks for the next PCM
    /// packet immediately after draining the current queue, instead of relying
    /// on the UI meter timer to notice the ready transition.
    private func pumpReadyMediaData() {
        if renderer.status == .failed {
            stateLock.withLock { pendingError = renderer.error ?? CocoaError(.fileReadUnknown) }
            stopRequestingMediaData()
            return
        }
        guard let renderBlock = stateLock.withLock({ requestedPause ? nil : renderBlock }) else {
            stopRequestingMediaData()
            return
        }
        let submitted = stateLock.withLock { submittedFrames }
        let playhead = playedFrames
        if synchronizer.rate == 0, submitted > playhead {
            synchronizer.setRate(1, time: time(at: playhead))
        }
        var producedAny = false
        while renderer.isReadyForMoreMediaData {
            guard stateLock.withLock({ !requestedPause }) else {
                stopRequestingMediaData()
                break
            }
            let submitted = stateLock.withLock { submittedFrames }
            guard submitted - playedFrames < maximumBufferedFrames else {
                stopRequestingMediaData()
                break
            }
            let playhead = playedFrames
            packets.removeAll { $0.endFrame <= playhead }
            if playhead == submitted {
                synchronizer.setRate(0, time: time(at: submitted))
            }
            pcm.frameLength = pcm.frameCapacity
            let frames = renderBlock(Int(pcm.frameCapacity), UnsafeMutableAudioBufferListPointer(pcm.mutableAudioBufferList))
            guard frames > 0 else {
                stopRequestingMediaData()
                break
            }
            do {
                let buffer = try Self.makePacket(from: pcm, into: interleaved,
                                                 frames: frames, at: time(at: submitted))
                renderer.enqueue(buffer)
                stateLock.withLock { submittedFrames += Int64(frames) }
                packets.append(Packet(buffer: buffer, endFrame: submitted + Int64(frames)))
            } catch {
                stateLock.withLock { pendingError = error }
                stopRequestingMediaData()
                break
            }
            producedAny = true
        }
        if producedAny, synchronizer.rate == 0 {
            synchronizer.setRate(1, time: time(at: playedFrames))
        }
    }

    static func makePacket(from pcm: AVAudioPCMBuffer, into interleaved: AVAudioPCMBuffer,
                           frames: Int, at timestamp: CMTime) throws -> CMSampleBuffer {
        let channels = Int(pcm.format.channelCount)
        interleaved.frameLength = AVAudioFrameCount(frames)
        let source = pcm.floatChannelData!
        let destination = interleaved.floatChannelData![0]
        for channel in 0..<channels {
            for frame in 0..<frames {
                destination[frame * channels + channel] = source[channel][frame]
            }
        }
        var buffer: CMSampleBuffer?
        let status = CMAudioSampleBufferCreateWithPacketDescriptions(
            allocator: kCFAllocatorDefault, dataBuffer: nil, dataReady: false,
            makeDataReadyCallback: nil, refcon: nil, formatDescription: interleaved.format.formatDescription,
            sampleCount: frames, presentationTimeStamp: timestamp,
            packetDescriptions: nil, sampleBufferOut: &buffer
        )
        guard status == noErr, let buffer else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
        let copyStatus = CMSampleBufferSetDataBufferFromAudioBufferList(
            buffer, blockBufferAllocator: kCFAllocatorDefault, blockBufferMemoryAllocator: kCFAllocatorDefault,
            flags: kCMSampleBufferFlag_AudioBufferList_Assure16ByteAlignment, bufferList: interleaved.audioBufferList
        )
        guard copyStatus == noErr else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(copyStatus)) }
        let readyStatus = CMSampleBufferSetDataReady(buffer)
        guard readyStatus == noErr else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(readyStatus)) }
        return buffer
    }

    private func time(at frame: Int64) -> CMTime { CMTime(value: frame, timescale: timescale) }

    private func restoreQueuedAudio() {
        let playhead = playedFrames
        let wasRunning = synchronizer.rate > 0
        synchronizer.setRate(0, time: time(at: playhead))
        renderer.flush()
        let pending = packets.filter { $0.endFrame > playhead }
        for packet in pending { renderer.enqueue(packet.buffer) }
        if wasRunning, !pending.isEmpty { synchronizer.rate = 1 }
    }
}

/// Streams labeled speaker PCM to Apple's system spatial-audio renderer.
@MainActor
final class SystemMultichannelPlayback {
    private let renderer = AVSampleBufferAudioRenderer()
    private let synchronizer = AVSampleBufferRenderSynchronizer()
    private let pump: SystemMultichannelRendererPump

    init?(layout: RenderLayout, rate: Double) {
        guard rate.isFinite, rate >= 1, rate <= Double(Int32.max), rate.rounded() == rate,
              let format = Self.makeFormat(layout, rate: rate),
              let channelLayout = format.channelLayout,
              let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(rate / 50 + 1)),
              let interleaved = AVAudioPCMBuffer(pcmFormat: AVAudioFormat(commonFormat: .pcmFormatFloat32,
                  sampleRate: rate, interleaved: true, channelLayout: channelLayout), frameCapacity: pcm.frameCapacity)
        else { return nil }
        renderer.allowedAudioSpatializationFormats = .multichannel
        pump = SystemMultichannelRendererPump(renderer: renderer, synchronizer: synchronizer,
                                               pcm: pcm, interleaved: interleaved, rate: rate)
    }

    var playedFrames: Int64 { pump.playedFrames }
    var isDrained: Bool { pump.isDrained }
    var diagnosticSummary: String { pump.diagnosticSummary }

    func pause() { pump.pause() }
    func stop() { pump.stop() }

    func update(paused: Bool, render: @escaping @Sendable (Int, UnsafeMutableAudioBufferListPointer) -> Int) throws {
        try pump.update(paused: paused, render: render)
    }

    static func makePacket(from pcm: AVAudioPCMBuffer, into interleaved: AVAudioPCMBuffer,
                           frames: Int, at timestamp: CMTime) throws -> CMSampleBuffer {
        try SystemMultichannelRendererPump.makePacket(from: pcm, into: interleaved,
                                                       frames: frames, at: timestamp)
    }

    static func makeFormat(_ layout: RenderLayout, rate: Double) -> AVAudioFormat? {
        let names = layout.exportChannelNames
        let labels = names.compactMap { name -> AudioChannelLabel? in
            // In a 5.x bed a single surround pair uses the standard Ls/Rs labels.
            if name == "Lrs", !names.contains("Ls"), layout.name.hasPrefix("5.") { return kAudioChannelLabel_LeftSurround }
            if name == "Rrs", !names.contains("Rs"), layout.name.hasPrefix("5.") { return kAudioChannelLabel_RightSurround }
            return speakerLabel(for: name)
        }
        guard labels.count > 2, labels.count == layout.channels, Set(labels).count == labels.count else { return nil }
        let size = MemoryLayout<AudioChannelLayout>.size + (labels.count - 1) * MemoryLayout<AudioChannelDescription>.stride
        let raw = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: MemoryLayout<AudioChannelLayout>.alignment)
        defer { raw.deallocate() }
        let description = raw.assumingMemoryBound(to: AudioChannelLayout.self)
        description.initialize(to: AudioChannelLayout())
        description.pointee.mChannelLayoutTag = kAudioChannelLayoutTag_UseChannelDescriptions
        description.pointee.mNumberChannelDescriptions = UInt32(labels.count)
        let channels = raw.advanced(by: MemoryLayout<AudioChannelLayout>.offset(of: \.mChannelDescriptions)!)
            .assumingMemoryBound(to: AudioChannelDescription.self)
        for (index, label) in labels.enumerated() {
            channels.advanced(by: index).initialize(to: AudioChannelDescription(
                mChannelLabel: label, mChannelFlags: [], mCoordinates: (0, 0, 0)
            ))
        }
        // Prefer Apple's standard tag when it describes the exact channel order.
        var tag: AudioChannelLayoutTag = 0
        var tagSize = UInt32(MemoryLayout<AudioChannelLayoutTag>.size)
        if AudioFormatGetProperty(kAudioFormatProperty_TagForChannelLayout, UInt32(size), description, &tagSize, &tag) == noErr,
           let channelLayout = AVAudioChannelLayout(layoutTag: tag), channelLayout.channelCount == labels.count {
            return AVAudioFormat(standardFormatWithSampleRate: rate, channelLayout: channelLayout)
        }
        return AVAudioFormat(standardFormatWithSampleRate: rate, channelLayout: AVAudioChannelLayout(layout: description))
    }

    private static func speakerLabel(for name: String) -> AudioChannelLabel? {
        if let label = speakerLabels[name] { return label }
        guard let separator = name.firstIndex(of: "_") else { return nil }
        let layer = name[..<separator]
        guard layer == "L" || layer == "R" || layer == "C" else { return nil }
        return speakerLabels[String(name[name.index(after: separator)...])]
    }

    private static let speakerLabels: [String: AudioChannelLabel] = [
        "L": kAudioChannelLabel_Left, "R": kAudioChannelLabel_Right, "C": kAudioChannelLabel_Center,
        "FL": kAudioChannelLabel_Left, "FR": kAudioChannelLabel_Right, "FC": kAudioChannelLabel_Center,
        "LFE": kAudioChannelLabel_LFEScreen, "LFE1": kAudioChannelLabel_LFEScreen, "LFE2": kAudioChannelLabel_LFE2,
        "LFE3": kAudioChannelLabel_LFE3,
        "Ls": kAudioChannelLabel_LeftSurround, "Rs": kAudioChannelLabel_RightSurround,
        "Lrs": kAudioChannelLabel_RearSurroundLeft, "Rrs": kAudioChannelLabel_RearSurroundRight,
        "BL": kAudioChannelLabel_RearSurroundLeft, "BR": kAudioChannelLabel_RearSurroundRight,
        "BLc": kAudioChannelLabel_LeftBackSurround, "BRc": kAudioChannelLabel_RightBackSurround,
        "Lw": kAudioChannelLabel_LeftWide, "Rw": kAudioChannelLabel_RightWide,
        "Lc": kAudioChannelLabel_LeftCenter, "Rc": kAudioChannelLabel_RightCenter,
        "FLc": kAudioChannelLabel_LeftCenter, "FRc": kAudioChannelLabel_RightCenter,
        "Cs": kAudioChannelLabel_CenterSurround, "BC": kAudioChannelLabel_CenterSurround,
        "Lss": kAudioChannelLabel_LeftSideSurround, "Rss": kAudioChannelLabel_RightSideSurround,
        "SiL": kAudioChannelLabel_LeftSideSurround, "SiR": kAudioChannelLabel_RightSideSurround,
        "Lsd": kAudioChannelLabel_LeftSurroundDirect, "Rsd": kAudioChannelLabel_RightSurroundDirect,
        "Ltf": kAudioChannelLabel_LeftTopFront, "Rtf": kAudioChannelLabel_RightTopFront,
        "Ctf": kAudioChannelLabel_CenterTopFront, "TpFL": kAudioChannelLabel_LeftTopFront,
        "TpFR": kAudioChannelLabel_RightTopFront, "TpFC": kAudioChannelLabel_CenterTopFront,
        "Ltm": kAudioChannelLabel_LeftTopMiddle, "Rtm": kAudioChannelLabel_RightTopMiddle,
        "Ts": kAudioChannelLabel_CenterTopMiddle, "TpC": kAudioChannelLabel_CenterTopMiddle,
        "TpSiL": kAudioChannelLabel_LeftTopMiddle, "TpSiR": kAudioChannelLabel_RightTopMiddle,
        "Ltr": kAudioChannelLabel_LeftTopRear, "Rtr": kAudioChannelLabel_RightTopRear,
        "Ctr": kAudioChannelLabel_CenterTopRear, "TpBL": kAudioChannelLabel_LeftTopRear,
        "TpBR": kAudioChannelLabel_RightTopRear, "TpBC": kAudioChannelLabel_CenterTopRear,
        "TpFLc": kAudioChannelLabel_LeftTopFront, "TpFRc": kAudioChannelLabel_RightTopFront,
        "TpBLc": kAudioChannelLabel_LeftTopRear, "TpBRc": kAudioChannelLabel_RightTopRear,
        "Lts": kAudioChannelLabel_LeftTopSurround, "Rts": kAudioChannelLabel_RightTopSurround,
        "Lbf": kAudioChannelLabel_LeftBottom, "Rbf": kAudioChannelLabel_RightBottom, "Cbf": kAudioChannelLabel_CenterBottom,
        "BtFL": kAudioChannelLabel_LeftBottom, "BtFR": kAudioChannelLabel_RightBottom, "BtFC": kAudioChannelLabel_CenterBottom,
        "SiL_screen": kAudioChannelLabel_LeftEdgeOfScreen, "SiR_screen": kAudioChannelLabel_RightEdgeOfScreen
    ]
}
