import AVFoundation

/// Renders the captured TrueHD elements with the system headphone HRTF.
enum TrueHDHeadphoneRenderer {
    static func render(_ capture: TrueHDSpatialCapture, to destination: URL) throws {
        let format = AVAudioFormat(standardFormatWithSampleRate: capture.elements.sampleRate, channels: 2)!
        let file = try AVAudioFile(forWriting: destination, settings: format.settings)
        try render(capture) { buffer in try file.write(from: buffer) }
    }

    static func render(_ capture: TrueHDSpatialCapture, consume: (AVAudioPCMBuffer) throws -> Void) throws {
        let samples = capture.elements
        guard (capture.tracks.contains(where: { !$0.blocks.isEmpty }) || !capture.lfeSlots.isEmpty),
              capture.lfeSlots.allSatisfy(samples.names.indices.contains),
              capture.tracks.count <= samples.names.count,
              let mono = AVAudioFormat(standardFormatWithSampleRate: samples.sampleRate, channels: 1),
              let stereo = AVAudioFormat(standardFormatWithSampleRate: samples.sampleRate, channels: 2) else {
            throw CocoaError(.fileReadCorruptFile)
        }

        let blockSize: AVAudioFrameCount = 512
        let engine = AVAudioEngine()
        let environment = AVAudioEnvironmentNode()
        try engine.enableManualRenderingMode(.offline, format: stereo, maximumFrameCount: blockSize)
        engine.attach(environment)
        engine.connect(environment, to: engine.mainMixerNode, format: stereo)
        environment.outputType = .headphones
        guard environment.applicableRenderingAlgorithms.contains(
            NSNumber(value: AVAudio3DMixingRenderingAlgorithm.HRTF.rawValue)
        ) else { throw CocoaError(.featureUnsupported) }

        let sources = capture.tracks.enumerated().compactMap { slot, track -> (Int, AVAudioPlayerNode, AVAudioPCMBuffer)? in
            guard !capture.lfeSlots.contains(slot), !track.blocks.isEmpty,
                  let buffer = AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: blockSize) else { return nil }
            let node = AVAudioPlayerNode()
            engine.attach(node)
            engine.connect(node, to: environment, format: mono)
            node.renderingAlgorithm = .HRTF
            return (slot, node, buffer)
        }
        guard let output = AVAudioPCMBuffer(pcmFormat: stereo, frameCapacity: blockSize) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let input = try FileHandle(forReadingFrom: samples.pcm.url)
        defer { try? input.close() }
        try engine.start()
        defer { engine.stop() }
        let bytesPerFrame = samples.names.count * MemoryLayout<Float>.size
        var frame: AVAudioFramePosition = 0
        while true {
            try Task.checkCancellation()
            let data = try input.read(upToCount: Int(blockSize) * bytesPerFrame) ?? Data()
            if data.isEmpty { break }
            guard data.count.isMultiple(of: bytesPerFrame) else { throw CocoaError(.fileReadCorruptFile) }
            let frames = data.count / bytesPerFrame
            let time = Double(frame) / samples.sampleRate
            data.withUnsafeBytes { bytes in
                for (slot, node, buffer) in sources {
                    let position = capture.tracks[slot].position(at: time)
                    if let position {
                        node.position = AVAudio3DPoint(x: Float(position.x), y: Float(position.z),
                                                       z: -Float(position.y))
                    }
                    buffer.frameLength = AVAudioFrameCount(frames)
                    let channel = buffer.floatChannelData![0]
                    for offset in 0..<frames {
                        channel[offset] = position == nil ? 0 : bytes.loadUnaligned(
                            fromByteOffset: offset * bytesPerFrame + slot * MemoryLayout<Float>.size,
                            as: Float.self)
                    }
                    node.scheduleBuffer(buffer)
                }
            }
            if frame == 0 {
                let start = AVAudioTime(sampleTime: 0, atRate: samples.sampleRate)
                for (_, node, _) in sources { node.play(at: start) }
            }
            if sources.isEmpty {
                output.frameLength = AVAudioFrameCount(frames)
                for channel in 0..<2 {
                    output.floatChannelData![channel].update(repeating: 0, count: frames)
                }
            } else {
                guard try engine.renderOffline(AVAudioFrameCount(frames), to: output) == .success,
                      output.frameLength == AVAudioFrameCount(frames) else {
                    throw CocoaError(.fileWriteUnknown)
                }
            }
            // LFE has no direction. Fold it equally into the two headphone
            // channels with 6 dB of attenuation per ear.
            if !capture.lfeSlots.isEmpty {
                let channels = output.floatChannelData!
                data.withUnsafeBytes { bytes in
                    for offset in 0..<frames {
                        var bass: Float = 0
                        for slot in capture.lfeSlots {
                            bass += bytes.loadUnaligned(fromByteOffset: offset * bytesPerFrame + slot * 4,
                                                       as: Float.self)
                        }
                        channels[0][offset] += bass * 0.5
                        channels[1][offset] += bass * 0.5
                    }
                }
            }
            try consume(output)
            frame += AVAudioFramePosition(frames)
        }
    }
}
