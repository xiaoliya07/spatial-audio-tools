import Foundation

struct SpecInspector {
    static func inspect(_ url: URL) throws -> [String: Any] {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        var ranges: [Range<Int>] = []
        var container: [String: Any] = [:]
        var disc: DiscPCM?
        if data.starts(with: [1,16,0,1]) || (data.starts(with: [11,119]) && data.count >= 6 && data[5] >> 3 <= 10) {
            let input = try SpecEAC3Input(url)
            ranges = input.frames
            disc = try DiscPCM(input)
            container = ["type": "bluray_eac3", "core_bytes": input.coreBytes]
        } else if data.starts(with: [0x0b, 0x77]) {
            var cursor = 0
            while cursor < data.count {
                var header = try BitReader(data, start: cursor * 8)
                guard try header.read(16) == 0x0b77 else { throw SpecError.invalid("raw syncframe boundary") }
                try header.skip(5)
                let bytes = (try header.read(11) + 1) * 2
                guard bytes <= data.count - cursor else { throw SpecError.invalid("raw frame length") }
                let frame = try EAC3Frame(Data(data[cursor..<cursor + bytes]))
                ranges.append(cursor..<cursor + frame.bytes); cursor += frame.bytes
            }
            container = ["type": "raw_eac3"]
        } else {
            let media = ISOBaseMedia(data: data), track = try media.eac3Track()
            ranges = track.samples.map(\.range)
            container = ["type": "iso_bmff", "track_id": track.id, "timescale": track.timescale,
                         "sample_count": track.samples.count,
                         "container_duration_seconds": Double(track.samples.reduce(UInt64(0)) { $0 + UInt64($1.duration) }) / Double(track.timescale)]
        }
        var frames = 0, independentSamples = 0, extensionFrames = 0, pairedCandidates = 0
        var jocCounts: Set<Int> = [], rates: Set<Int> = [], complexities: Set<Int> = [], oamdCounts: Set<Int> = []
        var sequences: [Int] = [], failures: [[String: Any]] = []
        var profiles: Set<Int> = [], oamdVersions: Set<Int> = [], clipGainCodes: Set<String> = []
        var payloadBytes = 0
        var restrictionFrames = 0, restrictionIssues: Set<String> = []
        var coefficientFrames = 0, coefficientFailures: [[String: Any]] = []
        var oamdStructureFrames = 0, oamdStructureFailures: [[String: Any]] = []
        var dynamicCounts: Set<Int> = [], bedSets: Set<String> = [], oamdElementIDs: Set<Int> = []
        var stateDecoder = OAMDStateDecoder(trimPolicy: disc == nil ? .strict : .monitorPreserveReservedWarp), positionFrames = 0, positionUpdates = 0
        var positionFailures: [[String: Any]] = [], positionSample: Int64 = 0
        var lastTrim: OAMDTrim?, trimChanges = 0, trimStates: [[String: Any]] = []
        var pcmDecoder = EAC3PCMDecoder(), pcmFrames = 0, pcmSamples = 0, anchoredFrames = 0
        var pcmFailures: [[String: Any]] = [], pcmPeaks: [String: Double] = [:]
        for (index, sample) in ranges.enumerated() {
            var cursor = sample.lowerBound
            while cursor < sample.upperBound {
                let frameData = Data(data[cursor..<sample.upperBound])
                let frame = try EAC3Frame(frameData)
                let exact = Data(frameData.prefix(frame.bytes))
                frames += 1; rates.insert(frame.sampleRate)
                var anchored: EMDF?
                do {
                    let pcm = try DiscPCM.read(exact, decoder: &pcmDecoder, disc: disc)
                    pcmFrames += 1; pcmSamples += pcm.channels[0].count
                    for channel in pcm.labels.indices { pcmPeaks[pcm.labels[channel]] = max(pcmPeaks[pcm.labels[channel]] ?? 0, pcm.channels[channel].map(abs).max() ?? 0) }
                    if frame.extensionTypeA || disc != nil { anchored = try EMDF.objectCarrier(in: exact, skips: pcm.skips); anchoredFrames += 1 }
                } catch {
                    if pcmFailures.count < 20 { pcmFailures.append(["frame": frames - 1, "reason": String(describing: error)]) }
                }
                if disc != nil || frame.streamType != 1 { independentSamples += frame.samples }
                if frame.extensionTypeA { extensionFrames += 1 }
                if let count = frame.complexity { complexities.insert(count) }
                let containers = anchored.map { [$0] } ?? EMDF.candidates(in: exact, startingAt: frame.audioFrameBitOffset)
                for candidate in containers where candidate.payloads.contains(where: { $0.id == 11 || $0.id == 14 }) {
                    do {
                        let pair = try candidate.objectPair()
                        let violations = try candidate.objectRestrictionViolations()
                        if !violations.isEmpty { restrictionFrames += 1; restrictionIssues.formUnion(violations) }
                        let side = try JOCSideInfo(pair.joc.data)
                        do {
                            let structure = try OAMDStructure(pair.oamd.data)
                            oamdStructureFrames += 1; dynamicCounts.insert(structure.dynamicObjectCount)
                            bedSets.insert(structure.bedLabels.flatMap { $0 }.joined(separator: ","))
                            oamdElementIDs.formUnion(structure.elements.map(\.id))
                            do {
                                let state = try stateDecoder.decode(structure, frameSample: positionSample)
                                positionFrames += 1; positionUpdates += state.updates.reduce(0) { $0 + $1.count }
                                if let trim = state.trim, trim != lastTrim {
                                    trimChanges += 1; lastTrim = trim
                                    if trimStates.count < 20 {
                                        var entry: [String: Any] = ["sample": positionSample,
                                            "state": try JSONSerialization.jsonObject(with: JSONEncoder().encode(trim)),
                                            "configuration_descriptions": trim.configurations.map(\.description)]
                                        do { try trim.validateADMConversion(sample: positionSample); entry["adm_mapping_admitted"] = true }
                                        catch { entry["adm_mapping_admitted"] = false; entry["reason"] = String(describing: error) }
                                        trimStates.append(entry)
                                    }
                                }
                            } catch {
                                if positionFailures.count < 20 { positionFailures.append(["frame": frames - 1, "reason": String(describing: error)]) }
                            }
                        } catch {
                            if oamdStructureFailures.count < 20 { oamdStructureFailures.append(["frame": frames - 1, "reason": String(describing: error)]) }
                        }
                        do {
                            _ = try JOCCoefficients(pair.joc.data)
                            coefficientFrames += 1
                        } catch {
                            if coefficientFailures.count < 20 { coefficientFailures.append(["frame": frames - 1, "reason": String(describing: error)]) }
                        }
                        var oamd = try BitReader(pair.oamd.data)
                        var version = try oamd.read(2)
                        if version == 3 { version += try oamd.read(3) }
                        var count = try oamd.read(5)
                        if count == 31 { count += try oamd.read(7) }
                        // 5.6.0.2: object_count is the coded value + 1.
                        oamdCounts.insert(count + 1); oamdVersions.insert(version)
                        jocCounts.insert(side.objectCount); profiles.insert(side.downmixConfiguration)
                        clipGainCodes.insert("\(side.clipGainX):\(side.clipGainY)")
                        sequences.append(side.sequence); pairedCandidates += 1
                        payloadBytes += pair.oamd.data.count + pair.joc.data.count
                    } catch {
                        if failures.count < 20 { failures.append(["sample": index, "frame": frames - 1, "reason": String(describing: error)]) }
                    }
                }
                cursor += frame.bytes
                if disc != nil || frame.streamType != 1 { positionSample += Int64(frame.samples) }
            }
            guard cursor == sample.upperBound else { throw SpecError.invalid("sample/frame boundary") }
        }
        let rate = rates.count == 1 ? rates.first! : 0
        return [
            "implementation": "Independent Swift public-spec implementation",
            "standards": ["ETSI TS 102 366 V1.4.1 E.1.2 / Annex H", "ETSI TS 103 420 V1.2.1 6.2 / 8.2 / 8.3 / Annex C"],
            "input": url.lastPathComponent, "container": container, "syncframes": frames,
            "sample_rates": rates.sorted(), "independent_samples": independentSamples,
            "decoded_frame_duration_seconds": rate > 0 ? Double(independentSamples) / Double(rate) : 0,
            "extension_type_a_frames": extensionFrames, "complexity_indices": complexities.sorted(),
            "paired_emdf_candidates": pairedCandidates, "emdf_payload_bytes": payloadBytes,
            "joc_object_counts": jocCounts.sorted(), "joc_downmix_configuration_indices": profiles.sorted(),
            "joc_clipgain_codes": clipGainCodes.sorted(),
            "joc_coefficient_frames_decoded": coefficientFrames,
            "joc_coefficient_failures": coefficientFailures,
            "oamd_object_counts": oamdCounts.sorted(), "oamd_versions": oamdVersions.sorted(),
            "oamd_structure_frames_parsed": oamdStructureFrames,
            "oamd_structure_failures": oamdStructureFailures,
            "oamd_dynamic_object_counts": dynamicCounts.sorted(), "oamd_bed_label_sets": bedSets.sorted(),
            "oamd_element_ids": oamdElementIDs.sorted(),
            "oamd_property_frames_decoded": positionFrames, "oamd_property_updates": positionUpdates,
            "oamd_property_failures": positionFailures,
            "oamd_trim_state_changes": trimChanges, "oamd_first_20_trim_states": trimStates,
            "eac3_pcm_frames_decoded": pcmFrames, "eac3_pcm_samples_decoded": pcmSamples,
            "eac3_pcm_failures": pcmFailures, "eac3_pcm_peak_amplitudes": pcmPeaks,
            "eac3_pcm_decoded": pcmFrames == frames && frames > 0,
            "audio_block_anchored_emdf_frames": anchoredFrames,
            "joc_sequence_first": sequences.first ?? -1, "joc_sequence_last": sequences.last ?? -1,
            "candidate_failures": failures,
            "object_payload_restriction_violation_frames": restrictionFrames,
            "object_payload_restriction_violations": restrictionIssues.sorted(),
            "normative_decode_admitted": false,
            "carrier_scope": "Audio-block skip fields verified where PCM decoding succeeds; diagnostic candidates reported separately",
            "emdf_authentication_verified": false, "frame_crc_verified": pcmFrames == frames && frames > 0,
            "object_pcm_decoded": false, "dynamic_positions_decoded": positionFrames == oamdStructureFrames && positionFrames > 0,
            "adm_export_available": false,
            "existing_decoders_used": disc == nil ? [] : ["FFmpeg AC-3/E-AC-3 PCM"], "installed_apps_used": [],
            "remaining_stages": ["E-AC-3 AHT, enhanced coupling, spectral extension, transient processing and dependent substreams", "Seven-channel JOC inputs and external phase-compensation validation", "EMDF configuration discrepancy/authentication and external conformance vectors", "ADM screen/distance/divergence/trim conversion and Dolby profile validation"]
        ]
    }
}
