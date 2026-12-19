import Foundation

struct EAC3PCMFrame {
    let sampleRate: Int
    let labels: [String]
    let channels: [[Double]]
    let skips: [Range<Int>] // bit ranges, normatively parsed audio-block carriers
}

/// Independent conventional E-AC-3 path, TS 102 366 E.1.2.3/4 and clause 6.
/// AHT, enhanced coupling, SPX and transient pre-noise processing are rejected
/// at their syntax flags, rather than skipped or substituted with other decoders.
struct EAC3PCMDecoder {
    private var synthesis: [EAC3Synthesis] = []
    private var previousLabels: [String] = []
    private var previousRate: Int?
    private var random: UInt32 = 0x13579bdf
    private let ditherEnabled: Bool

    /// Disabling stochastic quantizer fill is only for deterministic DSP
    /// verification. All production callers retain normative dither.
    init(ditherEnabled: Bool = true) { self.ditherEnabled = ditherEnabled }

    mutating func decode(_ raw: Data) throws -> EAC3PCMFrame {
        var candidate = self
        let result = try candidate.parse(raw, metadataOnly: false)
        self = candidate
        return result
    }

    /// Seek-state scan: parse normative skip-field boundaries and verify frame
    /// CRC, without reconstructing PCM that will never be listened to.
    mutating func metadata(_ raw: Data) throws -> EAC3PCMFrame {
        var candidate = self
        let result = try candidate.parse(raw, metadataOnly: true)
        self = candidate
        return result
    }

    private mutating func parse(_ raw: Data, metadataOnly: Bool) throws -> EAC3PCMFrame {
        let frame = try EAC3Frame(raw)
        guard frame.bytes == raw.count, EAC3CRC.residual(raw) == 0 else { throw SpecError.invalid("E-AC-3 CRC or exact frame length") }
        guard (frame.streamType != 1 || metadataOnly), frame.substreamID == 0 else { throw SpecError.unsupported("dependent/multiple E-AC-3 substream PCM assembly") }
        guard frame.sampleRate >= 32_000 else { throw SpecError.unsupported("half-rate bit allocation") }
        let layout = [
            ["Ch1","Ch2"], ["C"], ["L","R"], ["L","C","R"],
            ["L","R","S"], ["L","C","R","S"], ["L","R","Ls","Rs"], ["L","C","R","Ls","Rs"]
        ][frame.channelMode]
        let labels = layout + (frame.hasLFE ? ["LFE"] : []), channels = layout.count, lfe = channels
        guard previousLabels.isEmpty || previousLabels == labels, previousRate == nil || previousRate == frame.sampleRate else { throw SpecError.unsupported("E-AC-3 layout/rate changed; reset required") }
        previousLabels = labels; previousRate = frame.sampleRate
        if synthesis.isEmpty { synthesis = labels.map { _ in EAC3Synthesis() } }
        var r = try BitReader(raw, start: frame.audioFrameBitOffset, length: raw.count * 8 - frame.audioFrameBitOffset - 17)
        let frameExponent = frame.blocks == 6 ? try r.flag() : true
        let aht = frame.blocks == 6 ? try r.flag() : false
        guard !aht else { throw SpecError.unsupported("E-AC-3 AHT") }
        let snrStrategy = try r.read(2)
        guard snrStrategy < 3 else { throw SpecError.unsupported("reserved SNR strategy") }
        let transient = try r.flag(), blockSwitch = try r.flag(), ditherFlag = try r.flag()
        let allocationEnabled = try r.flag(), fastGainEnabled = try r.flag(), deltaEnabled = try r.flag(), skipEnabled = try r.flag(), spxAttenuation = try r.flag()
        guard !transient, !spxAttenuation else { throw SpecError.unsupported("E-AC-3 transient processing / SPX attenuation") }
        var couplingExists = Array(repeating: false, count: frame.blocks), couplingStrategy = couplingExists
        if frame.channelMode > 1 {
            for block in 0..<frame.blocks {
                couplingStrategy[block] = block == 0 ? true : try r.flag()
                couplingExists[block] = couplingStrategy[block] ? try r.flag() : couplingExists[block - 1]
            }
        }
        var exponentStrategies = Array(repeating: Array(repeating: 0, count: channels), count: frame.blocks)
        var couplingExponents = Array(repeating: 0, count: frame.blocks)
        if frameExponent {
            for block in 0..<frame.blocks {
                if couplingExists[block] { couplingExponents[block] = try r.read(2) }
                for channel in 0..<channels { exponentStrategies[block][channel] = try r.read(2) }
            }
        } else {
            if couplingExists.contains(true) {
                let row = try EAC3Tables.frameExponents[r.read(5)]
                couplingExponents = row
            }
            for channel in 0..<channels {
                let row = try EAC3Tables.frameExponents[r.read(5)]
                for block in 0..<frame.blocks { exponentStrategies[block][channel] = row[block] }
            }
        }
        var lfeStrategies = Array(repeating: 0, count: frame.blocks)
        if frame.hasLFE { for block in 0..<frame.blocks { lfeStrategies[block] = try r.read(1) } }
        if frame.streamType == 0 {
            let converter = frame.blocks == 6 ? true : try r.flag()
            if converter { try r.skip(channels * 5) }
        }
        var allocation = EAC3Allocation(), fine = Array(repeating: 0, count: labels.count), couplingFine = 0
        if snrStrategy == 0 {
            allocation.coarseSNR = try r.read(6); let shared = try r.read(4)
            fine = Array(repeating: shared, count: labels.count); couplingFine = shared
        }
        if frame.blocks > 1, try r.flag() {
            let width = 4 + Int(ceil(log2(Double(frame.bytes / 2))))
            try r.skip((frame.blocks - 1) * width)
        }
        var exponents = Array(repeating: [Int](), count: labels.count), cplExp: [Int] = []
        var ends = Array(repeating: 0, count: labels.count)
        if frame.hasLFE { ends[lfe] = 7 }
        var inCoupling = Array(repeating: false, count: channels), firstCoordinates = Array(repeating: true, count: channels)
        var cplStart = 0, cplEnd = 0, bandMap: [Int] = [], cplBands = 0
        var bandStructure = [false,false,false,false,false,false,false,false,true,false,true,true,false,true,true,true,true,true]
        var coordinates = Array(repeating: [Double](), count: channels), phaseUsed = false, phases: [Bool] = []
        var firstLeak = true, rematrix: [Bool] = [], deltas = Array(repeating: [EAC3Allocation.Delta](), count: labels.count), cplDeltas: [EAC3Allocation.Delta] = []
        var output = labels.map { _ in [Double]() }, skips: [Range<Int>] = []
        for channel in output.indices { output[channel].reserveCapacity(frame.samples) }
        for block in 0..<frame.blocks {
            let short = blockSwitch ? try (0..<channels).map { _ in try r.flag() } : Array(repeating: false, count: channels)
            let dither = ditherFlag ? try (0..<channels).map { _ in try r.flag() } : Array(repeating: true, count: channels)
            if try r.flag() { try r.skip(8) } // raw, full-dynamic-range essence: DRC disabled
            if frame.channelMode == 0, try r.flag() { try r.skip(8) }
            let spxStrategy = block == 0 ? true : try r.flag()
            if spxStrategy, try r.flag() { throw SpecError.unsupported("E-AC-3 spectral extension in block \(block)") }
            if couplingStrategy[block] {
                if couplingExists[block] {
                    guard try !r.flag() else { throw SpecError.unsupported("E-AC-3 enhanced coupling in block \(block)") }
                    inCoupling = frame.channelMode == 2 ? [true,true] : try (0..<channels).map { _ in try r.flag() }
                    guard inCoupling.filter({ $0 }).count >= 2 else { throw SpecError.invalid("coupling needs two channels") }
                    phaseUsed = frame.channelMode == 2 ? try r.flag() : false
                    let begin = try r.read(4), end = try r.read(4) + 3
                    guard begin < end, end <= 18 else { throw SpecError.invalid("coupling frequency range") }
                    cplStart = 37 + begin * 12; cplEnd = 37 + end * 12
                    if try r.flag() { for subband in (begin + 1)..<end { bandStructure[subband] = try r.flag() } }
                    bandMap = [0]; cplBands = 1
                    for subband in (begin + 1)..<end {
                        if !bandStructure[subband] { cplBands += 1 }
                        bandMap.append(cplBands - 1)
                    }
                } else {
                    inCoupling = Array(repeating: false, count: channels)
                    firstCoordinates = Array(repeating: true, count: channels); firstLeak = true; phaseUsed = false
                }
            }
            if couplingExists[block] {
                var changed = false
                for channel in 0..<channels {
                    if inCoupling[channel] {
                        let update = firstCoordinates[channel] ? true : try r.flag()
                        firstCoordinates[channel] = false
                        if update {
                            changed = true
                            let master = try r.read(2); var values: [Double] = []
                            for _ in 0..<cplBands {
                                let exp = try r.read(4), mant = try r.read(4)
                                values.append((exp == 15 ? Double(mant) / 16 : Double(mant + 16) / 32) * pow(2, -Double(exp + 3 * master)))
                            }
                            coordinates[channel] = values
                        }
                        guard coordinates[channel].count == cplBands else { throw SpecError.invalid("coupling coordinate reuse shape") }
                    } else { firstCoordinates[channel] = true }
                }
                if phaseUsed && changed { phases = try (0..<cplBands).map { _ in try r.flag() } }
            }
            if frame.channelMode == 2 {
                if try block == 0 || r.flag() {
                    let count = couplingExists[block] ? (cplStart <= 37 ? 2 : cplStart <= 61 ? 3 : 4) : 4
                    rematrix = try (0..<count).map { _ in try r.flag() }
                }
            }
            for channel in 0..<channels where exponentStrategies[block][channel] != 0 {
                if inCoupling[channel] { ends[channel] = cplStart }
                else {
                    let bandwidth = try r.read(6)
                    guard bandwidth <= 60 else { throw SpecError.invalid("channel bandwidth") }
                    ends[channel] = 73 + bandwidth * 3
                }
            }
            if couplingExists[block], couplingExponents[block] != 0 {
                cplExp = try EAC3Exponents.decode(&r, strategy: couplingExponents[block], start: cplStart, end: cplEnd, coupling: true)
            }
            for channel in 0..<channels {
                if exponentStrategies[block][channel] != 0 {
                    exponents[channel] = try EAC3Exponents.decode(&r, strategy: exponentStrategies[block][channel], start: 0, end: ends[channel], coupling: false)
                    try r.skip(2) // gainrng is a fixed-point optimisation; Double uses no prescaling
                }
                guard exponents[channel].count == 256, ends[channel] > 0 else { throw SpecError.invalid("exponent reuse before definition") }
            }
            if frame.hasLFE, lfeStrategies[block] != 0 { exponents[lfe] = try EAC3Exponents.decode(&r, strategy: 1, start: 0, end: 7, coupling: false) }
            if allocationEnabled, try r.flag() {
                allocation.slowDecay = try r.read(2); allocation.fastDecay = try r.read(2)
                allocation.slowGain = try r.read(2); allocation.knee = try r.read(2); allocation.floor = try r.read(3)
            }
            if snrStrategy != 0 {
                let exists = block == 0 ? true : try r.flag()
                if exists {
                    allocation.coarseSNR = try r.read(6)
                    if snrStrategy == 1 {
                        let shared = try r.read(4); fine = Array(repeating: shared, count: labels.count); couplingFine = shared
                    } else {
                        if couplingExists[block] { couplingFine = try r.read(4) }
                        for channel in fine.indices { fine[channel] = try r.read(4) }
                    }
                }
            }
            var fast = Array(repeating: 4, count: labels.count), cplFast = 4
            if fastGainEnabled, try r.flag() {
                if couplingExists[block] { cplFast = try r.read(3) }
                for channel in fast.indices { fast[channel] = try r.read(3) }
            }
            if frame.streamType == 0, try r.flag() { try r.skip(10) }
            if couplingExists[block] {
                let update = firstLeak ? true : try r.flag(); firstLeak = false
                if update { allocation.couplingFastLeak = try r.read(3); allocation.couplingSlowLeak = try r.read(3) }
            }
            if deltaEnabled, try r.flag() {
                let cplMode = couplingExists[block] ? try r.read(2) : 2
                let modes = try (0..<channels).map { _ in try r.read(2) }
                if couplingExists[block] { try Self.delta(&r, mode: cplMode, values: &cplDeltas) }
                for channel in 0..<channels { try Self.delta(&r, mode: modes[channel], values: &deltas[channel]) }
            }
            if skipEnabled, try r.flag() {
                let length = try r.read(9) * 8, start = r.position
                try r.skip(length); skips.append(start..<r.position)
                if metadataOnly, (try? EMDF.objectCarrier(in: raw, skips: skips)) != nil {
                    return EAC3PCMFrame(sampleRate: frame.sampleRate, labels: labels, channels: [], skips: skips)
                }
            }
            let rateCode = [48_000,44_100,32_000].firstIndex(of: frame.sampleRate)!
            let baps = try labels.indices.map { channel in
                try allocation.pointers(exponents: exponents[channel], start: 0, end: ends[channel], rateCode: rateCode, fineSNR: fine[channel], fastGain: fast[channel], deltas: deltas[channel], lfe: channel == lfe)
            }
            let cplBap = couplingExists[block] ? try allocation.pointers(exponents: cplExp, start: cplStart, end: cplEnd, rateCode: rateCode, fineSNR: couplingFine, fastGain: cplFast, deltas: cplDeltas) : []
            var mantissas = EAC3Mantissas(random: random)
            var spectra = labels.map { _ in Array(repeating: 0.0, count: 256) }, cplSpectrum = Array(repeating: 0.0, count: 256), gotCoupling = false
            for channel in 0..<channels {
                for bin in 0..<ends[channel] { spectra[channel][bin] = try mantissas.value(&r, bap: baps[channel][bin], exponent: exponents[channel][bin], dither: ditherEnabled && dither[channel]) }
                if couplingExists[block] && inCoupling[channel] && !gotCoupling {
                    for bin in cplStart..<cplEnd { cplSpectrum[bin] = try mantissas.value(&r, bap: cplBap[bin], exponent: cplExp[bin], dither: false) }
                    gotCoupling = true
                }
            }
            if frame.hasLFE { for bin in 0..<7 { spectra[lfe][bin] = try mantissas.value(&r, bap: baps[lfe][bin], exponent: exponents[lfe][bin], dither: false) } }
            if couplingExists[block] {
                for channel in 0..<channels where inCoupling[channel] {
                    for bin in cplStart..<cplEnd {
                        let band = bandMap[(bin - cplStart) / 12]
                        let value = cplBap[bin] == 0 && ditherEnabled && dither[channel] ? mantissas.noise() * pow(2, -Double(cplExp[bin])) : cplSpectrum[bin]
                        let negate = phaseUsed && channel == 1 && phases[band]
                        spectra[channel][bin] = value * coordinates[channel][band] * (negate ? -8 : 8)
                    }
                }
            }
            if frame.channelMode == 2 {
                let boundaries = [13,25,37,61,253], limit = min(ends[0], ends[1])
                for band in rematrix.indices where rematrix[band] {
                    let end = min(boundaries[band + 1], limit)
                    if boundaries[band] < end {
                        for bin in boundaries[band]..<end {
                            let left = spectra[0][bin], right = spectra[1][bin]
                            spectra[0][bin] = left + right; spectra[1][bin] = left - right
                        }
                    }
                }
            }
            random = mantissas.random
            for channel in labels.indices { output[channel] += try synthesis[channel].pcm(spectra[channel], short: channel < channels ? short[channel] : false) }
        }
        return EAC3PCMFrame(sampleRate: frame.sampleRate, labels: labels, channels: output, skips: skips)
    }

    private static func delta(_ r: inout BitReader, mode: Int, values: inout [EAC3Allocation.Delta]) throws {
        switch mode {
        case 0: guard !values.isEmpty else { throw SpecError.invalid("delta allocation reuse before definition") }
        case 1:
            let count = try r.read(3) + 1; values = []
            for _ in 0..<count { values.append(try EAC3Allocation.Delta(offset: r.read(5), length: r.read(4), code: r.read(3))) }
        case 2: values = []
        default: throw SpecError.unsupported("reserved delta allocation mode")
        }
    }
}
