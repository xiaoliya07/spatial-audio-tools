import Foundation

enum SpecPipelineChecks {
    typealias Bits = SpecJOCSmoke.Bits
    static func reject(_ operation: () throws -> Void) { SpecJOCSmoke.rejects(operation) }
    static func close(_ a: Double, _ b: Double, _ tolerance: Double = 1e-10) { precondition(abs(a - b) < tolerance, "\(a) != \(b)") }

    static func fullProperties(_ bits: inout Bits, x: Int, y: Int = 31, gain: Int = 0, gainCode: Int = 0) {
        bits.put(0, 1) // active
        bits.put(gain, 2); if gain == 2 { bits.put(gainCode, 6) }
        bits.put(1, 1) // priority 1
        bits.put(x, 6); bits.put(y, 6); bits.put(1, 1); bits.put(0, 4)
        bits.put(0, 1); bits.put(0, 3); bits.put(1, 1); bits.put(0, 2); bits.put(0, 1); bits.put(0, 1)
        bits.put(0, 1) // additional table absent
    }
    static func variable(_ bits: inout Bits, _ value: Int) {
        if value < 16 { bits.put(value, 4); bits.put(0, 1) }
        else { precondition(value < 272); bits.put((value - 16) >> 4, 4); bits.put(1, 1); bits.put((value - 16) & 15, 4); bits.put(0, 1) }
    }
    static func payload(objects: Int = 1, object: Bits, extensionData: Bits? = nil, trimData: Bits? = nil) -> Data {
        var bits = Bits()
        bits.put(0, 2); bits.put(objects - 1, 5); bits.put(1, 1); bits.put(0, 1)
        bits.put(0, 1); bits.put(1 + (extensionData == nil ? 0 : 1) + (trimData == nil ? 0 : 1), 4)
        for (id, content) in [(1, Optional(object)), (2, trimData), (5, extensionData)] {
            guard var body = content else { continue }
            // The element's discard bit is included in its declared byte size.
            body.values.insert(0, at: 0)
            bits.put(id, 4); variable(&bits, body.data.count - 1); bits.bytes(body.data)
        }
        return bits.data
    }
    static func timing(_ bits: inout Bits, blocks: Int = 1) {
        bits.put(0, 2); bits.put(blocks - 1, 3)
        for block in 0..<blocks { bits.put(block * 16, 6); bits.put(block == 0 ? 0 : 1, 2) }
        bits.put(1, 1) // no reserved field
    }

    static func trimPresence(_ bits: inout Bits, _ mask: Int) {
        for index in 0..<5 { bits.put((mask >> index) & 1, 1) }
    }

    static func trimChecks() throws {
        var object = Bits(); timing(&object); fullProperties(&object, x: 31)
        func global(_ mode: Int, warp: Int = 0) -> Bits {
            var bits = Bits(); bits.put(warp, 2); bits.put(0, 2); bits.put(mode, 2); return bits
        }
        // Exercise every asymmetric presence combination. An all-fields mask
        // alone cannot detect a reversal of the transmitted flag order.
        for mask in 0..<32 {
            var body = global(2)
            body.put(0, 1); body.put(0, 1); trimPresence(&body, mask)
            if mask & 16 != 0 { body.put(1, 4) }
            if mask & 8 != 0 { body.put(7, 4) }
            if mask & 4 != 0 { body.put(8, 4) }
            if mask & 2 != 0 { body.put(0, 1); body.put(2, 4) }
            if mask & 1 != 0 { body.put(1, 1); body.put(4, 4) }
            for _ in 1..<9 { body.put(1, 1) }
            body.put(0, 1)
            var parser = OAMDStateDecoder()
            let trim = try parser.decode(OAMDStructure(payload(object: object, trimData: body)), frameSample: 0).trim!
            let config = trim.configurations[0]
            precondition(config.centre == (mask & 16 != 0 ? 1 : nil))
            precondition(config.surround == (mask & 8 != 0 ? 7 : nil))
            precondition(config.height == (mask & 4 != 0 ? 8 : nil))
            precondition(config.topBottomBalance == (mask & 2 != 0 ? -3 : nil))
            precondition(config.listenerBalance == (mask & 1 != 0 ? 5 : nil))
            precondition(trim.configurations.dropFirst().allSatisfy { $0.defaultTrim })
            precondition(trim.disabledObjects == [false])
        }
        // Exact 47 renderer-control bits from Cruel Summer's first trim body.
        // This previously exhausted the bounded element at payload bit 571.
        var songTrim = Bits()
        for bit in "01001010000110011110001100001100110011011110000" { songTrim.put(bit == "1" ? 1 : 0, 1) }
        var songObjects = Bits(); timing(&songObjects)
        for _ in 0..<16 { fullProperties(&songObjects, x: 31) }
        var songParser = OAMDStateDecoder(), baselineParser = OAMDStateDecoder()
        let song = try songParser.decode(OAMDStructure(payload(objects: 16, object: songObjects, trimData: songTrim)), frameSample: 0)
        let baseline = try baselineParser.decode(OAMDStructure(payload(objects: 16, object: songObjects)), frameSample: 0)
        let songControl = song.trim!
        precondition(songControl.warp == 1 && songControl.mode == 2 && songControl.configurations.count == 9)
        precondition(songControl.configurations[1].surround == 7 && songControl.configurations[1].height == 8)
        precondition(songControl.configurations[4].surround == 6 && songControl.configurations[4].height == 6)
        precondition(songControl.disabledObjects == Array(repeating: false, count: 16))
        precondition(songControl.originalElementBody == songTrim.data)
        precondition(songControl.originalElementBodyBitCount == songTrim.values.count)
        precondition(song.identities == baseline.identities && song.updates == baseline.updates)
        try songControl.validateObjectMonitor(sample: 0)
        reject { try songControl.validateADMConversion(sample: 0) }
        let songReuse = try songParser.decode(OAMDStructure(payload(objects: 16, object: songObjects)), frameSample: 1536)
        precondition(songReuse.trim == songControl)
        print("PASS all 32 trim presence masks and Cruel Summer's exact bounded trim: correct values, unchanged object essence, state reuse and strict export rejection")

        var defaults = global(2)
        for _ in 0..<9 { defaults.put(1, 1) } // b_default_trim overrides global custom
        defaults.put(0, 1)
        var state = OAMDStateDecoder()
        let allDefault = try state.decode(OAMDStructure(payload(object: object, trimData: defaults)), frameSample: 0).trim!
        precondition(allDefault.configurations.count == 9 && allDefault.configurations.allSatisfy { $0.defaultTrim })
        try allDefault.validateADMConversion(sample: 0) // formerly falsely rejected

        var custom = global(2)
        custom.put(0, 1); custom.put(0, 1); trimPresence(&custom, 31)
        custom.put(0, 4); custom.put(8, 4); custom.put(15, 4)
        custom.put(0, 1); custom.put(0, 4) // front, 1/16
        custom.put(1, 1); custom.put(15, 4) // back, 16/16
        for _ in 1..<9 { custom.put(1, 1) }
        custom.put(1, 1); custom.put(1, 1) // per-object override
        let decoded = try state.decode(OAMDStructure(payload(object: object, trimData: custom)), frameSample: 1536).trim!
        let config = decoded.configurations[0]
        precondition(config.mode == 2 && config.centre == 0 && config.surround == 8 && config.height == 15)
        close(OAMDTrim.Configuration.decibels[config.centre!], 6)
        close(OAMDTrim.Configuration.decibels[config.surround!], -6)
        close(OAMDTrim.Configuration.decibels[config.height!], -36)
        close(Double(config.topBottomBalance!) / 16, -0.0625)
        close(Double(config.listenerBalance!) / 16, 1)
        precondition(decoded.disabledObjects == [true])
        reject { try decoded.validateADMConversion(sample: 1536) }
        try decoded.validateObjectMonitor(sample: 1536) // custom renderer trim does not change object essence
        precondition(decoded.requiresRendererProcessing)
        let reused = try state.decode(OAMDStructure(payload(object: object)), frameSample: 3072).trim
        precondition(reused == decoded) // absent trim element retains the last state

        var disabled = global(1); disabled.put(0, 1)
        let off = try state.decode(OAMDStructure(payload(object: object, trimData: disabled)), frameSample: 4608).trim!
        precondition(off.mode == 1 && off.configurations.isEmpty && off.disabledObjects == [false])
        reject { try off.validateADMConversion(sample: 4608) } // not accidentally treated as default
        try off.validateObjectMonitor(sample: 4608) // disabled renderer trim is not object mute

        var mixedDisabled = global(2)
        mixedDisabled.put(0, 1); mixedDisabled.put(1, 1) // configuration 0: disabled
        mixedDisabled.put(0, 1); mixedDisabled.put(1, 1) // configuration 1: disabled
        for _ in 2..<9 { mixedDisabled.put(1, 1) }
        mixedDisabled.put(0, 1)
        let disabledConfigurations = try state.decode(
            OAMDStructure(payload(object: object, trimData: mixedDisabled)), frameSample: 6144).trim!
        precondition(disabledConfigurations.configurations[0].disabled && disabledConfigurations.configurations[1].disabled)
        try disabledConfigurations.validateObjectMonitor(sample: 6144)
        reject { try disabledConfigurations.validateADMConversion(sample: 6144) }
        var individual = OAMDTrim(); individual.disabledObjects = [true]
        try individual.validateObjectMonitor(sample: 0)
        reject { try individual.validateADMConversion(sample: 0) }

        var reset = global(0); reset.put(0, 1)
        let normal = try state.decode(OAMDStructure(payload(object: object, trimData: reset)), frameSample: 7680).trim!
        try normal.validateADMConversion(sample: 7680)

        var emptyCustom = global(2)
        emptyCustom.put(0, 1); emptyCustom.put(0, 1); trimPresence(&emptyCustom, 0)
        for _ in 1..<9 { emptyCustom.put(1, 1) }; emptyCustom.put(0, 1)
        let empty = try state.decode(OAMDStructure(payload(object: object, trimData: emptyCustom)), frameSample: 9216).trim!
        precondition(empty.configurations[0].mode == 2)
        reject { try empty.validateADMConversion(sample: 9216) } // no invented default flag
        try empty.validateObjectMonitor(sample: 9216)
        for (mask, code) in [(8, 3), (4, 0)] {
            var invalid = global(2); invalid.put(0, 1); invalid.put(0, 1); trimPresence(&invalid, mask); invalid.put(code, 4)
            for _ in 1..<9 { invalid.put(1, 1) }; invalid.put(0, 1)
            reject { _ = try state.decode(OAMDStructure(payload(object: object, trimData: invalid)), frameSample: 10752) }
        }
        // Reserved-code failures must leave the complete trim state unchanged.
        let retained = try state.decode(OAMDStructure(payload(object: object)), frameSample: 10752).trim
        precondition(retained == empty)
        var warped = global(0, warp: 1); warped.put(0, 1)
        let warp = try state.decode(OAMDStructure(payload(object: object, trimData: warped)), frameSample: 12288).trim!
        reject { try warp.validateADMConversion(sample: 12288) }
        try warp.validateObjectMonitor(sample: 12288) // raw position + warp state retained separately
        precondition(warp.requiresRendererProcessing)
        for code in [2, 3] {
            let invalid = global(0, warp: code)
            do {
                _ = try state.decode(OAMDStructure(payload(object: object, trimData: invalid)), frameSample: 13824)
                fatalError("Reserved warp was accepted")
            } catch let error as SpecError {
                precondition(error.description.contains("code \(code) at sample 13824"))
            }
            var unknownBody = global(3, warp: code)
            unknownBody.put(1, 1); unknownBody.put(0b11010110, 8) // deliberately uninterpretable remainder
            var monitor = OAMDStateDecoder(trimPolicy: .monitorPreserveReservedWarp)
            let opaque = try monitor.decode(OAMDStructure(payload(object: object, trimData: unknownBody)), frameSample: 0).trim!
            precondition(opaque.warp == code && opaque.mode == nil && opaque.configurations.isEmpty && opaque.disabledObjects.isEmpty)
            let raw = opaque.uninterpretedElement!
            precondition(raw.reason.contains("code \(code)"))
            var rawReader = try BitReader(raw.body, length: raw.bitCount)
            for bit in unknownBody.values { let stored = try rawReader.read(1); precondition(stored == Int(bit)) }
            while rawReader.remaining > 0 { let stored = try rawReader.read(1); precondition(stored == 0) }
            let roundTrip = try JSONDecoder().decode(OAMDTrim.self, from: JSONEncoder().encode(opaque))
            precondition(roundTrip == opaque)
            try opaque.validateObjectMonitor(sample: 0)
            reject { try opaque.validateADMConversion(sample: 0) }
            let retainedOpaque = try monitor.decode(OAMDStructure(payload(object: object)), frameSample: 1536).trim
            precondition(retainedOpaque == opaque)
            var repeated = OAMDStateDecoder(trimPolicy: .monitorPreserveReservedWarp)
            _ = try repeated.decode(OAMDStructure(payload(object: object, trimData: unknownBody)), frameSample: 0)
            let sameBody = try repeated.decode(OAMDStructure(payload(object: object, trimData: unknownBody)), frameSample: 1536).trim
            precondition(sameBody == opaque) // timestamps do not create fake state changes
            // Only reserved warp permits an opaque body; malformed known
            // syntax / other unsupported controls still fail transactionally.
            let invalidMode = global(3, warp: 0)
            reject { _ = try monitor.decode(OAMDStructure(payload(object: object, trimData: invalidMode)), frameSample: 3072) }
            let afterFailure = try monitor.decode(OAMDStructure(payload(object: object)), frameSample: 3072).trim
            precondition(afterFailure == opaque)
            let resetOpaque = try monitor.decode(OAMDStructure(payload(object: object, trimData: reset)), frameSample: 4608).trim!
            precondition(resetOpaque.uninterpretedElement == nil && resetOpaque.warp == 0 && resetOpaque.mode == 0)
        }
        print("PASS reserved warp 2/3: strict rejection, monitor-only opaque bit-exact retention/JSON/reuse/reset and transactional error isolation")
        print("PASS OAMD trim defaults/custom/disabled/warp admission for object essence, state reuse, reserved-code rejection and strict ADM limits")
    }

    /// A complete mono E-AC-3 frame, independently constructed from the syntax.
    /// Explicit D15 exponents=0 and maximum SNR allocate 16 bits to all 73 bins.
    static func audioFrame() -> Data {
        var bits = Bits()
        bits.put(0x0b77, 16); bits.put(0, 2); bits.put(0, 3); bits.put(0, 11) // patch frame size
        bits.put(0, 2); bits.put(0, 2); bits.put(1, 3); bits.put(0, 1); bits.put(16, 5)
        bits.put(31, 5); bits.put(0, 1); bits.put(0, 1); bits.put(0, 1); bits.put(0, 1); bits.put(0, 1)
        bits.put(0, 2) // SNR strategy 0
        for flag in [0,0,1,0,0,0,0,0] { bits.put(flag, 1) } // dither flag syntax enabled
        bits.put(1, 2) // D15
        bits.put(0, 1) // converter exponents absent
        bits.put(63, 6); bits.put(15, 4)
        bits.put(0, 1) // dithflag = off
        bits.put(0, 1) // dynrng absent
        bits.put(0, 1) // SPX off
        bits.put(0, 6) // bandwidth 73 bins
        bits.put(0, 4) // absolute exponent
        for _ in 0..<24 { bits.put(62, 7) } // three zero differential exponents
        bits.put(0, 2); bits.put(0, 1) // gain range; converter SNR absent
        for bin in 0..<73 { bits.put(bin == 5 ? 32 : 0, 16) }
        let byteCount = ((bits.values.count + 18 + 15) / 16) * 2
        while bits.values.count < byteCount * 8 - 18 { bits.put(0, 1) }
        bits.put(0, 1); bits.put(0, 1); bits.put(0, 16) // auxdatae/encinfo/CRC
        var data = bits.data
        let words = data.count / 2 - 1
        data[2] = UInt8(words >> 8); data[3] = UInt8(words & 255)
        // CRC continuation with the two zero CRC bytes removed.
        let crc = EAC3CRC.residual(data.dropLast(2))
        data[data.count - 2] = UInt8(crc >> 8); data[data.count - 1] = UInt8(crc & 255)
        precondition(EAC3CRC.residual(data) == 0)
        return data
    }

    static func run() throws {
        try trimChecks()
        var body = Bits(); timing(&body, blocks: 3)
        fullProperties(&body, x: 10)
        // Second block: full basic reuse; mixed render update of position only.
        body.put(0, 1); body.put(2, 2); body.put(3, 2); body.put(8, 4)
        body.put(1, 1); body.put(2, 3); body.put(7, 3); body.put(1, 3)
        body.put(0, 1); body.put(0, 1); body.put(0, 1)
        // Third block inactive: defaults, not the previous object's coordinates.
        body.put(1, 1); body.put(0, 1)
        var state = OAMDStateDecoder()
        let decoded = try state.decode(OAMDStructure(payload(object: body)), frameSample: 0)
        precondition(decoded.updates[0].map(\.sample) == [0,512,1024])
        close(decoded.updates[0][0].target.x, 10.0 / 62)
        close(decoded.updates[0][1].target.x, 12.0 / 62)
        close(decoded.updates[0][1].target.y, 30.0 / 62)
        close(decoded.updates[0][1].target.z, 1.0 / 15)
        close(decoded.updates[0][2].target.gain, 0); close(decoded.updates[0][2].target.x, 0.5)
        reject { _ = try state.decode(OAMDStructure(payload(object: body)), frameSample: 3072) }
        // Failed parse must not advance the transaction's state.
        _ = try state.decode(OAMDStructure(payload(object: body)), frameSample: 1536)
        var copied = Bits(); timing(&copied)
        fullProperties(&copied, x: 0, gain: 2, gainCode: 20)
        fullProperties(&copied, x: 62, gain: 3)
        var gainState = OAMDStateDecoder()
        let gains = try gainState.decode(OAMDStructure(payload(objects: 2, object: copied)), frameSample: 0)
        close(gains.updates[0][0].target.gain, pow(10, -6.0 / 20)); close(gains.updates[1][0].target.gain, gains.updates[0][0].target.gain)
        var precisionBody = Bits(); timing(&precisionBody); fullProperties(&precisionBody, x: 31)
        var ext = Bits(); ext.put(0, 1); ext.put(1, 1); ext.put(1, 1); ext.put(4, 3); ext.put(1, 2)
        var precisionState = OAMDStateDecoder()
        let precision = try precisionState.decode(OAMDStructure(payload(object: precisionBody, extensionData: ext)), frameSample: 0)
        close(precision.updates[0][0].target.x, 0.5 + 2.0 / 310)
        precondition(!precision.requiresPreviousDivergence)
        var inherited = Bits(); inherited.put(1, 1); inherited.put(1, 1); inherited.put(1, 2); inherited.put(0, 1)
        let dependent = try precisionState.decode(OAMDStructure(payload(object: precisionBody, extensionData: inherited)), frameSample: 1536)
        precondition(dependent.requiresPreviousDivergence)
        reject { _ = try OAMDStructure(payload(object: body).dropLast()) }
        let timeline = try OAMDTimeline(updates: decoded.updates[0])
        close(timeline.properties(at: 768).x, 11.0 / 62)
        close(timeline.properties(at: 512).x, 10.0 / 62)
        close(timeline.properties(at: 1024).gain, 1)
        close(timeline.properties(at: 1536).gain, 0)
        // Interrupt a ramp halfway; a subsequent ramp starts at the evaluated value.
        var p0 = OAMDProperties(); p0.active = true; p0.gain = 1; p0.x = 0
        var p1 = p0; p1.x = 1
        let interrupted = try OAMDTimeline(updates: [OAMDUpdate(sample: 0, rampSamples: 0, target: p0), OAMDUpdate(sample: 100, rampSamples: 100, target: p1), OAMDUpdate(sample: 150, rampSamples: 100, target: p0)])
        close(interrupted.properties(at: 150).x, 0.5); close(interrupted.properties(at: 200).x, 0.25)
        close(interrupted.properties(at: 0).x, 0)
        reject { _ = try OAMDTimeline(updates: [OAMDUpdate(sample: 1, rampSamples: 0, target: p0), OAMDUpdate(sample: 1, rampSamples: 0, target: p1)]) }
        print("PASS OAMD absolute/differential/reuse/default/copy gain, precision, sample ramps, interrupted ramps, random lookup and transactional failure")

        var allocation = EAC3Allocation(); allocation.coarseSNR = 63
        let baps = try allocation.pointers(exponents: Array(repeating: 0, count: 256), start: 0, end: 73, rateCode: 0, fineSNR: 15, fastGain: 4)
        precondition(baps[0..<73].allSatisfy { $0 == 15 })
        var decoder = EAC3PCMDecoder()
        let raw = audioFrame(), pcm = try decoder.decode(raw)
        precondition(pcm.labels == ["C"] && pcm.channels[0].count == 256)
        precondition(pcm.channels[0].contains { abs($0) > 0.0001 })
        var spectral = Array(repeating: 0.0, count: 256); spectral[5] = 32.0 / 32768
        var reference = EAC3Synthesis()
        let expected = try reference.pcm(spectral)
        for (a, b) in zip(pcm.channels[0], expected) { close(a, b) }
        var corrupt = raw; corrupt[15] ^= 1
        reject { _ = try decoder.decode(corrupt) }
        // Verify radix-2 FFT against independently evaluated defining DFT sums.
        let input = (0..<128).map { ComplexSample(real: sin(Double($0)), imaginary: cos(Double($0) / 3)) }
        let fft = try EAC3Synthesis.inverseFFT(input)
        for n in 0..<128 {
            var re = 0.0, im = 0.0
            for k in 0..<128 {
                let angle = 2 * Double.pi * Double(k * n) / 128
                re += input[k].real * cos(angle) - input[k].imaginary * sin(angle)
                im += input[k].real * sin(angle) + input[k].imaginary * cos(angle)
            }
            close(fft[n].real, re, 1e-10); close(fft[n].imaginary, im, 1e-10)
        }
        var quantizer = EAC3Mantissas(), q = try BitReader(Data([0b00111000]), length: 5) // triple [0,2,1]
        close(try quantizer.value(&q, bap: 1, exponent: 0, dither: false), -2.0 / 3)
        close(try quantizer.value(&q, bap: 1, exponent: 0, dither: false), 2.0 / 3)
        close(try quantizer.value(&q, bap: 1, exponent: 0, dither: false), 0)
        precondition(q.remaining == 0)
        print("PASS complete nonzero E-AC-3 frame -> PCM, CRC rejection, maximum-SNR allocation, grouped mantissas and IFFT versus defining DFT")

        var analysis = QMFAnalysis(), synthesis = QMFSynthesis(), impulseOutput: [Double] = []
        for block in 0..<40 {
            var input = Array(repeating: 0.0, count: 64); if block == 10 { input[0] = 1 }
            impulseOutput += try synthesis.transform(analysis.transform(input))
        }
        let peak = impulseOutput.enumerated().max { abs($0.element) < abs($1.element) }!
        precondition(peak.offset == 640 + 577); close(peak.element, 1, 1e-6)
        for (index, value) in impulseOutput.enumerated() where index != peak.offset { precondition(abs(value) < 0.0002) }
        // Exercise LFE bypass + shared latency and a real nonzero JOC matrix.
        var objectBody = Bits(); timing(&objectBody)
        // LFE basic info first, with no dynamic render fields.
        objectBody.put(0,1); objectBody.put(0,2); objectBody.put(1,1); objectBody.put(0,1)
        fullProperties(&objectBody, x: 31)
        var metadataBits = Bits(); metadataBits.put(0,2); metadataBits.put(1,5); metadataBits.put(1,1); metadataBits.put(1,1); metadataBits.put(0,1); metadataBits.put(1,4)
        objectBody.values.insert(0, at: 0)
        metadataBits.put(1,4); variable(&metadataBits, objectBody.data.count - 1); metadataBits.bytes(objectBody.data)
        var mdDecoder = OAMDStateDecoder()
        let md = try mdDecoder.decode(OAMDStructure(metadataBits.data), frameSample: 0)
        var channels = Array(repeating: Array(repeating: 0.0, count: 1536), count: 6)
        channels[0][640] = 0.1; channels[5][640] = 0.2
        var joc = JOCPCMDecoder()
        let objects = try joc.decode(pcm: EAC3PCMFrame(sampleRate: 48_000, labels: ["L","R","C","Ls","Rs","LFE"], channels: channels, skips: []), coefficients: JOCCoefficients(SpecJOCSmoke.matrixPayload(sequence: 0)), metadata: md)
        close(objects[0][1217], 0.2); precondition(objects[1].contains { abs($0) > 0.01 })
        close(try JOCSideInfo(SpecJOCSmoke.matrixPayload(sequence: 0)).clipGain, 1)
        print("PASS QMF nonzero impulse: unit amplitude, 577-sample delay, residual alias <0.0002; JOC object signal and LFE time alignment")
        try writerChecks()
    }

    static func writerChecks() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("specjoc-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        var p = OAMDProperties(); p.active = true; p.gain = 1; p.x = 0; p.y = 0; p.z = 0.5
        let start = OAMDUpdate(sample: 0, rampSamples: 0, target: p)
        let document = SpecADMDocument(sampleRate: 48_000, sampleCount: 3, title: "A & B <test>", tracks: [SpecADMTrack(identity: .dynamic(index: 0), updates: [start])])
        for rf64 in [false,true] {
            let output = directory.appendingPathComponent(rf64 ? "rf64.wav" : "riff.wav")
            let writer = try SpecADMBWFWriter(destination: output, document: document)
            reject { try writer.finish() }
            reject { try writer.append([[.nan]]) }
            precondition(writer.writtenSamples == 0)
            try writer.append([[0.5,-1,1]]); try writer.finish(forceRF64: rf64)
            let data = try Data(contentsOf: output)
            func le(_ offset: Int, _ count: Int) -> UInt64 { (0..<count).reduce(0) { $0 | (UInt64(data[offset + $1]) << ($1 * 8)) } }
            precondition(String(data: data[0..<4], encoding: .ascii) == (rf64 ? "RF64" : "RIFF"))
            if rf64 { precondition(le(20,8) == data.count - 8 && le(28,8) == 9 && le(36,8) == 3) }
            else { precondition(le(4,4) == data.count - 8) }
            var offset = 12, chunks: [String: Data] = [:], chunkOrder: [String] = []
            while offset < data.count {
                let id = String(data: data[offset..<offset + 4], encoding: .ascii)!
                chunkOrder.append(id)
                let declared = Int(le(offset + 4,4)), size = rf64 && id == "data" ? 9 : declared
                chunks[id] = Data(data[offset + 8..<offset + 8 + size]); offset += 8 + size + size % 2
            }
            precondition(offset == data.count)
            precondition(chunkOrder.firstIndex(of: "chna")! < chunkOrder.firstIndex(of: "data")!)
            precondition(chunks["data"] == Data([0,0,0x40,0,0,0x80,0xff,0xff,0x7f]))
            precondition(chunks["chna"]?.count == 44 && chunks["fmt "]?.count == 16 && chunks["bext"]?.count == 602)
            precondition(chunks["fmt "]?.prefix(2) == Data([1, 0])) // WAVE_FORMAT_PCM
            let xml = try XMLDocument(data: chunks["axml"]!, options: [])
            let channels = try xml.nodes(forXPath: "//*[local-name()='audioChannelFormat']")
            precondition(channels.count == 1)
            let pos = try xml.nodes(forXPath: "//*[local-name()='position']")
            let jumps = try xml.nodes(forXPath: "//*[local-name()='jumpPosition']/@interpolationLength")
            precondition(jumps.count == 1 && Double(jumps[0].stringValue!) == 0)
            precondition(pos.map(\.stringValue) == ["-1.000000000","1.000000000","0.500000000"])
            let programmes = try xml.nodes(forXPath: "//*[local-name()='audioProgramme']")
            precondition((programmes[0] as! XMLElement).attribute(forName: "audioProgrammeName")?.stringValue == "A & B <test>")
            reject { _ = try SpecADMBWFWriter(destination: output, document: document) }
            reject { try writer.append([[0]]) }
        }
        let lfe = SpecADMTrack(identity: .bed(instance: 0, label: "RC_LFE"), updates: [start])
        let layout = SpecADMExportLayout(tracks: [lfe] + document.tracks)
        precondition(layout.tracks.map { $0.identity.name } == ["RC_L", "RC_R", "RC_C", "RC_LFE", "RC_LS", "RC_RS", "Object 01"])
        precondition(layout.sourceIndices == [nil, nil, nil, 0, nil, nil, 1])
        let bedDocument = SpecADMDocument(sampleRate: 48_000, sampleCount: 3, title: "5.1 bed", tracks: layout.tracks)
        let bedXML = try XMLDocument(data: bedDocument.xml(), options: [])
        let bedPacks = try bedXML.nodes(forXPath: "//*[local-name()='audioPackFormat'][@typeDefinition='DirectSpeakers']")
        precondition(bedPacks.count == 1)
        let bedChannels = try bedPacks[0].nodes(forXPath: "*[local-name()='audioChannelFormatIDRef']")
        precondition(bedChannels.count == 6)
        let bedObjects = try bedXML.nodes(forXPath: "//*[local-name()='audioObject']")
        precondition(bedObjects.count == 2)
        let bedUIDs = try bedObjects[0].nodes(forXPath: "*[local-name()='audioTrackUIDRef']")
        precondition(bedUIDs.count == 6)
        let bedOutput = directory.appendingPathComponent("complete-bed.wav")
        let bedWriter = try SpecADMBWFWriter(destination: bedOutput, document: bedDocument)
        let sourcePCM = [[0.25, 0.5, -0.25], [0.5, -1, 1.0]]
        try bedWriter.append(layout.sourceIndices.map { index in index.map { sourcePCM[$0] } ?? [0, 0, 0] })
        try bedWriter.finish()
        let bedData = try Data(contentsOf: bedOutput)
        var chunkOffset = 12
        while chunkOffset + 8 <= bedData.count {
            let identifier = String(data: bedData[chunkOffset..<chunkOffset + 4], encoding: .ascii)!
            if identifier == "data" { break }
            let size = (0..<4).reduce(0) { $0 | (Int(bedData[chunkOffset + 4 + $1]) << (8 * $1)) }
            chunkOffset += 8 + size + size % 2
        }
        guard chunkOffset + 8 <= bedData.count,
              String(data: bedData[chunkOffset..<chunkOffset + 4], encoding: .ascii) == "data" else {
            throw SpecError.invalid("ADM BWF is missing its data chunk")
        }
        let marker = chunkOffset + 8
        let pcmBytes = bedData[marker..<marker + 3 * 7 * 3]
        for frame in 0..<3 {
            for channel in [0, 1, 2, 4, 5] {
                let offset = marker + (frame * 7 + channel) * 3
                precondition(bedData[offset..<offset + 3].allSatisfy { $0 == 0 })
            }
        }
        precondition(pcmBytes.contains { $0 != 0 })
        let monitorLayout = SpecADMExportLayout(tracks: [lfe] + document.tracks, completeBed: false)
        precondition(monitorLayout.sourceIndices == [0, 1])
        print("PASS complete 5.1 bed pack/object, six physical PCM/CHNA tracks, silent placeholders and preserved LFE/object mapping")
        var unfinished: SpecADMBWFWriter? = try SpecADMBWFWriter(destination: directory.appendingPathComponent("incomplete.wav"), document: document)
        try unfinished?.append([[0.1]]); unfinished = nil
        precondition(!FileManager.default.fileExists(atPath: directory.appendingPathComponent("incomplete.wav").path))
        SpecJOCSmoke.check(try FileManager.default.contentsOfDirectory(atPath: directory.path).allSatisfy { !$0.hasSuffix(".partial") })
        let file = directory.appendingPathComponent("new.json"); try SpecOutput.writeNew(Data("test".utf8), to: file)
        reject { try SpecOutput.writeNew(Data("replace".utf8), to: file) }
        SpecJOCSmoke.check(try Data(contentsOf: file) == Data("test".utf8))
        let ec3 = directory.appendingPathComponent("signal.ec3"), conventional = directory.appendingPathComponent("signal.wav")
        try audioFrame().write(to: ec3)
        let result = try EAC3PCMOutput.write(SpecEAC3Input(ec3), destination: conventional)
        precondition(result["pcm_samples"] as? Int64 == 256)
        let wave = try Data(contentsOf: conventional)
        precondition(wave.count == 94 + 256 * 4)
        let riffSize = (0..<4).reduce(UInt64(0)) { $0 | (UInt64(wave[4 + $1]) << ($1 * 8)) }
        precondition(riffSize == wave.count - 8)
        precondition(String(data: wave[86..<90], encoding: .ascii) == "data")
        reject { _ = try EAC3PCMOutput.write(SpecEAC3Input(ec3), destination: conventional) }
        print("PASS 24-bit BWF sample bytes, RIFF/RF64 sizes and padding, ADM XML/CHNA identity, escaping, incomplete-write cleanup and no overwrite")
    }
}
