import Foundation

/// TS 103 420 clauses 6/7: QMF matrix reconstruction, no speaker rendering.
/// Output has a 577-sample filter-bank delay. The export pipeline removes it
/// only after flushing the filter state, with LFE delayed by the same amount.
struct JOCPCMDecoder {
    static let delaySamples = 577
    private var analysis: [QMFAnalysis] = []
    private var synthesis: [QMFSynthesis] = []
    private var interpolation = JOCInterpolation()
    private var lastMatrices: [[[Double]]] = []
    private var lastClipGain = 1.0
    private var lastDownmixConfiguration = 0
    private var lfeHistory = Array(repeating: 0.0, count: delaySamples)
    private var lfeCursor = 0
    private var configuration: (Int, Int)?

    mutating func decode(pcm: EAC3PCMFrame, coefficients: JOCCoefficients, metadata: OAMDFrameState) throws -> [[Double]] {
        var candidate = self
        let result = try candidate.reconstruct(pcm: pcm, coefficients: coefficients, metadata: metadata)
        self = candidate
        return result
    }

    private mutating func reconstruct(pcm: EAC3PCMFrame, coefficients: JOCCoefficients, metadata: OAMDFrameState) throws -> [[Double]] {
        let side = coefficients.side
        let clipGain = side.clipGain
        guard pcm.channels.count == pcm.labels.count,
              Set(pcm.labels).count == pcm.labels.count,
              pcm.channels.allSatisfy({ $0.count == 1536 }) else { throw SpecError.unsupported("non-six-block JOC PCM") }
        guard [0, 2, 3, 4].contains(side.downmixConfiguration) else { throw SpecError.unsupported("seven-channel JOC input assembly") }
        let order = ["L","R","C","Ls","Rs"] + (side.inputChannels == 7 ? ["Tfl","Tfr"] : [])
        let inputIndices = try order.map { label in
            guard let index = pcm.labels.firstIndex(of: label) else { throw SpecError.invalid("missing JOC input channel \(label)") }; return index
        }
        let lfeIndex = pcm.labels.firstIndex(of: "LFE")
        let bedIndices = metadata.identities.indices.filter {
            if case .bed(_, "RC_LFE") = metadata.identities[$0] { return true }; return false
        }
        guard bedIndices.count == (lfeIndex == nil ? 0 : 1),
              metadata.identities.count == side.objectCount + bedIndices.count,
              metadata.updates.count == metadata.identities.count else { throw SpecError.unsupported("JOC/OAMD entity binding") }
        if let configuration, configuration.0 != side.inputChannels || configuration.1 != side.objectCount { throw SpecError.unsupported("JOC topology changed") }
        if analysis.isEmpty {
            configuration = (side.inputChannels, side.objectCount)
            analysis = order.map { _ in QMFAnalysis() }; synthesis = (0..<side.objectCount).map { _ in QMFSynthesis() }
            lastMatrices = Array(repeating: Array(repeating: Array(repeating: 0, count: 64), count: side.inputChannels), count: side.objectCount)
        }
        let matrices = try interpolation.coefficients(coefficients)
        let objectIndices = metadata.identities.indices.filter { !bedIndices.contains($0) }
        for object in matrices.indices where matrices[object] == nil {
            guard metadata.updates[objectIndices[object]].allSatisfy({ !$0.target.active }) else { throw SpecError.unsupported("active OAMD entity without JOC coefficients") }
        }
        var output = metadata.identities.map { _ in [Double]() }
        for slot in 0..<24 {
            let range = slot * 64..<slot * 64 + 64
            var input = try inputIndices.enumerated().map { channel, index in try analysis[channel].transform(Array(pcm.channels[index][range])) }
            try JOCQMFMatrix.prepare(&input, downmixConfiguration: side.downmixConfiguration)
            for object in matrices.indices {
                let matrix = matrices[object]?[slot] ?? Array(repeating: Array(repeating: 0, count: 64), count: side.inputChannels)
                let spectrum = try JOCQMFMatrix.mix(channels: input, coefficients: matrix).map {
                    ComplexSample(real: $0.real * clipGain, imaginary: $0.imaginary * clipGain)
                }
                output[objectIndices[object]] += try synthesis[object].transform(spectrum)
                if slot == 23 { lastMatrices[object] = matrix }
            }
            if let lfeIndex, let bedIndex = bedIndices.first {
                for sample in pcm.channels[lfeIndex][range] {
                    output[bedIndex].append(lfeHistory[lfeCursor]); lfeHistory[lfeCursor] = sample
                    lfeCursor = (lfeCursor + 1) % Self.delaySamples
                }
            }
        }
        lastClipGain = clipGain
        lastDownmixConfiguration = side.downmixConfiguration
        return output
    }

    mutating func flush(identities: [OAMDIdentity]) throws -> [[Double]] {
        guard !analysis.isEmpty else { throw SpecError.invalid("flush before JOC PCM") }
        let bedIndex = identities.firstIndex { if case .bed(_, "RC_LFE") = $0 { true } else { false } }
        let objectIndices = identities.indices.filter { $0 != bedIndex }
        guard objectIndices.count == synthesis.count else { throw SpecError.invalid("JOC flush topology") }
        var output = identities.map { _ in [Double]() }
        // 640 samples exceed the 577 delay and allow exact output length trimming.
        for _ in 0..<10 {
            var input = try analysis.indices.map { try analysis[$0].transform(Array(repeating: 0, count: 64)) }
            try JOCQMFMatrix.prepare(&input, downmixConfiguration: lastDownmixConfiguration)
            for object in synthesis.indices {
                let spectrum = try JOCQMFMatrix.mix(channels: input, coefficients: lastMatrices[object]).map {
                    ComplexSample(real: $0.real * lastClipGain, imaginary: $0.imaginary * lastClipGain)
                }
                output[objectIndices[object]] += try synthesis[object].transform(spectrum)
            }
            if let bedIndex {
                for _ in 0..<64 { output[bedIndex].append(lfeHistory[lfeCursor]); lfeHistory[lfeCursor] = 0; lfeCursor = (lfeCursor + 1) % Self.delaySamples }
            }
        }
        return output
    }
}

extension JOCSideInfo {
    /// 6.3.3.2: 1 + (Y/32)*2^(X-4); the term 1 is outside the power-scaled part.
    var clipGain: Double { 1 + Double(clipGainY) / 32 * pow(2, Double(clipGainX - 4)) }
}

enum SpecADMReconstruction {
    enum Purpose { case admExport, compatibilityADMExport, objectMonitor }

    private struct RendererControlSidecar: Encodable {
        let format = "spatial-audio-tools-oamd-renderer-controls-v1"
        let notice = "This ADM BWF contains reconstructed object PCM and dynamic positions. OAMD warp/trim controls are preserved here but are not applied to the ADM; standard ADM renderers will not apply these renderer controls."
        let rendererControlsAppliedToADM = false
        let sampleRate: Int
        let sampleCount: Int64
        let updates: [OAMDTrimUpdate]
    }

    static func write(input: SpecEAC3Input, destination: URL, title: String, research: Bool = false,
                      purpose: Purpose = .admExport,
                      onDocument: ((SpecADMDocument) throws -> Void)? = nil,
                      onPCM24: ((Data) throws -> Void)? = nil,
                      progress: (Int, Int) -> Void = { _, _ in }) throws -> [String: Any] {
        let preservesRendererControls = purpose == .compatibilityADMExport || purpose == .objectMonitor
        let trimPolicy: OAMDStateDecoder.TrimPolicy = preservesRendererControls ? .monitorPreserveReservedWarp : .strict
        let recording = try SpecOAMDExtraction.extract(input, trimPolicy: trimPolicy)
        let allowedIssues = ["JOC: codecdatae must be 1", "OAMD: codecdatae must be 1"]
        guard recording.payloadRestrictionIssues.isEmpty || (research && recording.payloadRestrictionIssues.allSatisfy({ allowedIssues.contains($0) })) else {
            throw SpecError.unsupported("EMDF configuration does not meet TS 103 420 Table 56: \(recording.payloadRestrictionIssues.joined(separator: "; ")). Research mode is explicit; production export is refused.")
        }
        for update in recording.trimUpdates {
            switch purpose {
            case .admExport: try update.trim.validateADMConversion(sample: update.sample)
            case .compatibilityADMExport: try update.trim.validateObjectMonitor(sample: update.sample)
            case .objectMonitor: try update.trim.validateObjectMonitor(sample: update.sample)
            }
        }
        if purpose == .objectMonitor {
            // Keep every trim change, including absent-element state reuse,
            // alongside the temporary object transport. Never bake renderer
            // trim into object PCM or label this as a complete ADM conversion.
            let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try SpecOutput.writeNew(encoder.encode(recording.trimUpdates),
                                    to: destination.appendingPathExtension("trim.json"))
            let unknownWarpCodes = Set(recording.trimUpdates.filter { $0.trim.uninterpretedElement != nil }.map { $0.trim.warp }).sorted()
            if !unknownWarpCodes.isEmpty {
                let codes = unknownWarpCodes.map(String.init).joined(separator: ",")
                FileHandle.standardError.write(Data("monitor_trim_notice=warp_mode=\(codes) 为保留值；原始 trim 已保存，对象监听未应用布局修剪与位置变形\n".utf8))
            } else if recording.trimUpdates.contains(where: { $0.trim.requiresRendererProcessing }) {
                FileHandle.standardError.write(Data("monitor_trim_notice=布局 trim / warp 已保留；当前对象监听未应用布局修剪与位置变形\n".utf8))
            }
        }
        let sourceTracks = zip(recording.identities, recording.updates).map { SpecADMTrack(identity: $0.0, updates: $0.1) }
        // Monitor transport retains the transmitted order; file export adds a
        // complete 5.1 bed without duplicating the reconstructed object audio.
        let layout = SpecADMExportLayout(tracks: sourceTracks, completeBed: purpose != .objectMonitor)
        let document = SpecADMDocument(sampleRate: recording.sampleRate, sampleCount: recording.sampleCount, title: title,
                                      tracks: layout.tracks)
        let writer = try SpecADMBWFWriter(destination: destination, document: document, onPCM24: onPCM24)
        try onDocument?(document)
        var pcmDecoder = EAC3PCMDecoder(), metadataDecoder = OAMDStateDecoder(trimPolicy: trimPolicy), jocDecoder = JOCPCMDecoder()
        let disc = try input.coreBytes > 0 ? DiscPCM(input) : nil
        var sample: Int64 = 0, skip = JOCPCMDecoder.delaySamples
        var peaks = Array(repeating: 0.0, count: document.tracks.count)
        func emit(_ channels: [[Double]]) throws {
            let drop = min(skip, channels[0].count); skip -= drop
            let count = min(channels[0].count - drop, Int(recording.sampleCount - writer.writtenSamples))
            if count > 0 {
                let trimmed = layout.sourceIndices.map { index in
                    index.map { Array(channels[$0][drop..<drop + count]) } ?? Array(repeating: 0.0, count: count)
                }
                for track in peaks.indices { peaks[track] = max(peaks[track], trimmed[track].map(abs).max() ?? 0) }
                try writer.append(trimmed)
            }
        }
        for index in input.frames.indices {
            let raw = input.frame(index)
            let pcm = try DiscPCM.read(raw, decoder: &pcmDecoder, disc: disc)
            let pair = try EMDF.objectCarrier(in: raw, skips: pcm.skips).objectPair()
            let metadata = try metadataDecoder.decode(OAMDStructure(pair.oamd.data), frameSample: sample)
            let output = try jocDecoder.decode(pcm: pcm, coefficients: JOCCoefficients(pair.joc.data), metadata: metadata)
            try emit(output); sample += 1536
            if index % 128 == 0 || index + 1 == input.frames.count { progress(index + 1, input.frames.count) }
        }
        try emit(jocDecoder.flush(identities: recording.identities))
        try writer.finish()
        if purpose == .compatibilityADMExport {
            let sidecarURL = destination.deletingPathExtension().appendingPathExtension("oamd-controls.json")
            let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let sidecar = RendererControlSidecar(sampleRate: recording.sampleRate,
                                                 sampleCount: recording.sampleCount,
                                                 updates: recording.trimUpdates)
            try SpecOutput.writeNew(encoder.encode(sidecar), to: sidecarURL)
            FileHandle.standardError.write(Data("renderer_control_notice=ADM 已保留重构对象 PCM 和动态位置；原始 OAMD warp/trim 已写入 \(sidecarURL.lastPathComponent)，普通 ADM 渲染器不会自动应用这些控制。\n".utf8))
        }
        return ["implementation": "Independent Swift public-spec implementation", "sample_rate": recording.sampleRate,
                "pcm_samples": writer.writtenSamples, "track_count": document.tracks.count,
                "dynamic_object_count": recording.identities.filter(\.isDynamic).count,
                "track_names": document.tracks.map { $0.identity.name },
                "silent_bed_placeholder_tracks": zip(document.tracks, layout.sourceIndices).filter { $0.1 == nil }.map { $0.0.identity.name }, "object_pcm_decoded": true,
                "frame_crc_verified": true, "carrier_anchored_to_audio_blocks": true,
                "qmf_delay_removed_samples": JOCPCMDecoder.delaySamples,
                "joc_clip_gain_applied": true, "quadrature_surround_compensation": "QMF -i for downmix configurations 3 and 4",
                "raw_track_peak_amplitudes": peaks, "payload_restriction_issues": recording.payloadRestrictionIssues,
                "oamd_trim_state_changes": recording.trimUpdates.count,
                "purpose": purpose == .admExport ? "adm_export" : (purpose == .compatibilityADMExport ? "adm_export_with_renderer_control_sidecar" : "object_monitor"),
                "renderer_trim_applied": false,
                "renderer_warp_applied": false,
                "renderer_trim_preserved_in_sidecar": preservesRendererControls,
                "disabled_renderer_trim_present": recording.trimUpdates.contains(where: { $0.trim.hasDisabledTrim }),
                "uninterpreted_renderer_trim_present": recording.trimUpdates.contains(where: { $0.trim.uninterpretedElement != nil }),
                "research_mode": research, "emdf_authentication_verified": false,
                "dolby_certified": false, "dolby_adm_profile_compliant": false, "original_master_recovered": false,
                "existing_decoders_used": disc == nil ? [] : ["FFmpeg AC-3/E-AC-3 PCM"], "installed_apps_used": []]
    }
}

/// Physical output order and source mapping. Missing bed speakers have real,
/// silent PCM tracks, not zero/absent audioTrackUID references.
struct SpecADMExportLayout {
    let tracks: [SpecADMTrack]
    let sourceIndices: [Int?]

    init(tracks source: [SpecADMTrack], completeBed: Bool = true) {
        guard completeBed else {
            tracks = source; sourceIndices = source.indices.map { Optional($0) }; return
        }
        let labels = ["RC_L", "RC_R", "RC_C", "RC_LFE", "RC_LS", "RC_RS"]
        let bedInstance = source.compactMap { track -> Int? in
            if case .bed(let instance, _) = track.identity { return instance }; return nil
        }.first ?? 0
        let bed = labels.map { OAMDIdentity.bed(instance: bedInstance, label: $0) }
        let identities = bed + source.map(\.identity).filter { !bed.contains($0) }
        sourceIndices = identities.map { identity in source.firstIndex { $0.identity == identity } }
        tracks = zip(identities, sourceIndices).map { identity, index in
            index.map { source[$0] } ?? SpecADMTrack(identity: identity, updates: [OAMDUpdate(sample: 0, rampSamples: 0, target: OAMDProperties())])
        }
    }
}
