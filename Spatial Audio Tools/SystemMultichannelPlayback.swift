import AVFoundation
import AudioToolbox

/// Streams the speaker bed to AVFoundation's system audio renderer.
@MainActor
final class SystemMultichannelPlayback {
    private struct Packet {
        let buffer: CMSampleBuffer
        let endFrame: Int64
    }

    private let renderer = AVSampleBufferAudioRenderer()
    private let synchronizer = AVSampleBufferRenderSynchronizer()
    private let pcm: AVAudioPCMBuffer
    private let interleaved: AVAudioPCMBuffer
    private let timescale: CMTimeScale
    /// Keep the system renderer close to real time. A large AVFoundation
    /// queue makes pause/seek feel delayed even though audio is continuous.
    private let maximumBufferedFrames: Int64
    private var submittedFrames: Int64 = 0
    private var packets: [Packet] = []
    private var flushObserver: (any NSObjectProtocol)?
    private var mediaRequestActive = false
    private var requestedPause = true
    private var renderBlock: ((Int, UnsafeMutableAudioBufferListPointer) -> Int)?
    private var pendingError: Error?

    init?(layout: RenderLayout, rate: Double) {
        guard rate.isFinite, rate >= 1, rate <= Double(Int32.max), rate.rounded() == rate,
              let format = Self.makeFormat(layout, rate: rate),
              let channelLayout = format.channelLayout,
              let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(rate / 50 + 1)),
              let interleaved = AVAudioPCMBuffer(pcmFormat: AVAudioFormat(commonFormat: .pcmFormatFloat32,
                  sampleRate: rate, interleaved: true, channelLayout: channelLayout), frameCapacity: pcm.frameCapacity)
        else { return nil }
        self.pcm = pcm
        self.interleaved = interleaved
        timescale = CMTimeScale(rate)
        maximumBufferedFrames = max(1, Int64(rate * 0.08))
        renderer.allowedAudioSpatializationFormats = .multichannel
        synchronizer.addRenderer(renderer)
        // The app maintains its own bounded preroll. Letting the synchronizer
        // impose a second, opaque preroll threshold can deadlock startup: the
        // app stops at its 80 ms high-water mark while the synchronizer waits
        // for more queued media before advancing its timebase.
        synchronizer.delaysRateChangeUntilHasSufficientMediaData = false
        synchronizer.setRate(0, time: .zero)
        flushObserver = NotificationCenter.default.addObserver(
            forName: .AVSampleBufferAudioRendererWasFlushedAutomatically, object: renderer, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.restoreQueuedAudio() }
        }
    }

    var playedFrames: Int64 {
        let time = synchronizer.currentTime()
        guard time.isNumeric else { return 0 }
        let frame = CMTimeConvertScale(time, timescale: timescale, method: .roundTowardZero).value
        return min(submittedFrames, max(0, frame))
    }

    var isDrained: Bool { playedFrames >= submittedFrames }

    func pause() {
        requestedPause = true
        stopRequestingMediaData()
        synchronizer.rate = 0
    }

    func stop() {
        if let flushObserver {
            NotificationCenter.default.removeObserver(flushObserver)
            self.flushObserver = nil
        }
        pause()
        renderer.flush()
        packets.removeAll()
    }

    func update(paused: Bool, render: @escaping (Int, UnsafeMutableAudioBufferListPointer) -> Int) throws {
        if let pendingError {
            self.pendingError = nil
            throw pendingError
        }
        if renderer.status == .failed { throw renderer.error ?? CocoaError(.fileReadUnknown) }
        requestedPause = paused
        renderBlock = render
        guard !paused else {
            stopRequestingMediaData()
            synchronizer.rate = 0
            return
        }

        requestMediaDataWhenReady()
        try pumpReadyMediaData()
    }

    private func requestMediaDataWhenReady() {
        guard !mediaRequestActive else { return }
        mediaRequestActive = true
        renderer.requestMediaDataWhenReady(on: .main) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                do {
                    try self.pumpReadyMediaData()
                } catch {
                    self.pendingError = error
                    self.stopRequestingMediaData()
                }
            }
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
    private func pumpReadyMediaData() throws {
        guard !requestedPause, let renderBlock else {
            stopRequestingMediaData()
            return
        }
        var producedAny = false
        while renderer.isReadyForMoreMediaData {
            guard submittedFrames - playedFrames < maximumBufferedFrames else {
                // AVFoundation may remain ready while our smaller latency cap
                // is full. Stop its callback explicitly; update() will request
                // again after playback has drained enough of this queue.
                stopRequestingMediaData()
                break
            }
            let playhead = playedFrames
            packets.removeAll { $0.endFrame <= playhead }
            if playhead == submittedFrames {
                synchronizer.setRate(0, time: time(at: submittedFrames))
            }
            pcm.frameLength = pcm.frameCapacity
            let frames = renderBlock(Int(pcm.frameCapacity), UnsafeMutableAudioBufferListPointer(pcm.mutableAudioBufferList))
            guard frames > 0 else {
                // The decoder can temporarily run out of PCM while AVFoundation
                // is still ready. Retry on the next model tick, when new PCM may
                // have arrived, instead of spinning on the main queue.
                stopRequestingMediaData()
                break
            }
            let buffer = try Self.makePacket(from: pcm, into: interleaved, frames: frames, at: time(at: submittedFrames))
            renderer.enqueue(buffer)
            submittedFrames += Int64(frames)
            packets.append(Packet(buffer: buffer, endFrame: submittedFrames))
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

    static func makeFormat(_ layout: RenderLayout, rate: Double) -> AVAudioFormat? {
        let names = layout.exportChannelNames
        let labels = names.compactMap { name -> AudioChannelLabel? in
            // In a 5.x bed a single surround pair uses the standard Ls/Rs labels.
            if name == "Lrs", !names.contains("Ls"), layout.name.hasPrefix("5.") { return kAudioChannelLabel_LeftSurround }
            if name == "Rrs", !names.contains("Rs"), layout.name.hasPrefix("5.") { return kAudioChannelLabel_RightSurround }
            return speakerLabels[name]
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

    private static let speakerLabels: [String: AudioChannelLabel] = [
        "L": kAudioChannelLabel_Left, "R": kAudioChannelLabel_Right, "C": kAudioChannelLabel_Center,
        "LFE": kAudioChannelLabel_LFEScreen, "LFE1": kAudioChannelLabel_LFEScreen, "LFE2": kAudioChannelLabel_LFE2,
        "Ls": kAudioChannelLabel_LeftSurround, "Rs": kAudioChannelLabel_RightSurround,
        "Lrs": kAudioChannelLabel_RearSurroundLeft, "Rrs": kAudioChannelLabel_RearSurroundRight,
        "BL": kAudioChannelLabel_RearSurroundLeft, "BR": kAudioChannelLabel_RearSurroundRight,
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
        "Lts": kAudioChannelLabel_LeftTopSurround, "Rts": kAudioChannelLabel_RightTopSurround,
        "Lbf": kAudioChannelLabel_LeftBottom, "Rbf": kAudioChannelLabel_RightBottom, "Cbf": kAudioChannelLabel_CenterBottom,
        "BtFL": kAudioChannelLabel_LeftBottom, "BtFR": kAudioChannelLabel_RightBottom, "BtFC": kAudioChannelLabel_CenterBottom
    ]
}
