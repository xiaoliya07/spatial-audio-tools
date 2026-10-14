import Foundation

@main struct SpecSeekDSPSmoke {
    static func main() throws {
        let indexedAt = Date.timeIntervalSinceReferenceDate
        let input = try SpecEAC3Input(URL(fileURLWithPath: CommandLine.arguments[1]))
        print("INDEX \(input.frames.count) frames / \(Double(input.sampleCount) / Double(input.sampleRate))s in \(Date.timeIntervalSinceReferenceDate - indexedAt)s")
        for index in [0, input.frames.count / 2, input.frames.count - 1] {
            precondition(input.frameIndex(at: Double(input.sampleOffsets[index]) / Double(input.sampleRate)) == index)
        }
        if CommandLine.arguments.dropFirst(2).contains("--index-only") { return }
        let target = Int(10.0 * Double(input.sampleRate) / 1536)
        var fullPCM = EAC3PCMDecoder(ditherEnabled: false), seekPCM = EAC3PCMDecoder(ditherEnabled: false)
        var fullJOC = JOCPCMDecoder(), seekJOC = JOCPCMDecoder()
        var fullOAMD = OAMDStateDecoder(trimPolicy: .monitorPreserveReservedWarp)
        var seekOAMD = OAMDStateDecoder(trimPolicy: .monitorPreserveReservedWarp)
        var maximum = 0.0, stochasticEnergy = 0.0, signalEnergy = 0.0
        var fullNoisePCM = EAC3PCMDecoder(), seekNoisePCM = EAC3PCMDecoder()
        var fullNoiseJOC = JOCPCMDecoder(), seekNoiseJOC = JOCPCMDecoder()
        for index in 0..<(target + 20) {
            let raw = input.frame(index), pcm = try fullPCM.decode(raw), noisy = try fullNoisePCM.decode(raw)
            let pair = try EMDF.objectCarrier(in: raw, skips: pcm.skips).objectPair()
            let coefficients = try JOCCoefficients(pair.joc.data)
            let metadata = try fullOAMD.decode(OAMDStructure(pair.oamd.data), frameSample: Int64(index) * 1536)
            let full = try fullJOC.decode(pcm: pcm, coefficients: coefficients, metadata: metadata)
            let noiseFull = try fullNoiseJOC.decode(pcm: noisy, coefficients: coefficients, metadata: metadata)
            guard index >= target - 4 else { continue }
            let seekMetadata = try seekOAMD.decode(OAMDStructure(pair.oamd.data), frameSample: Int64(index) * 1536)
            let seek = try seekJOC.decode(pcm: seekPCM.decode(raw), coefficients: coefficients, metadata: seekMetadata)
            let noiseSeek = try seekNoiseJOC.decode(pcm: seekNoisePCM.decode(raw), coefficients: coefficients, metadata: seekMetadata)
            guard index >= target else { continue }
            for channel in full.indices {
                for sample in full[channel].indices {
                    maximum = max(maximum, abs(full[channel][sample] - seek[channel][sample]))
                    let noiseDifference = noiseFull[channel][sample] - noiseSeek[channel][sample]
                    stochasticEnergy += noiseDifference * noiseDifference
                    signalEnergy += noiseFull[channel][sample] * noiseFull[channel][sample]
                }
            }
        }
        print("Deterministic coded signal full/seek maximum error: \(maximum); dither-only residual: \(10 * log10(stochasticEnergy / signalEnergy)) dB")
        precondition(maximum < 1e-10, "Seek altered coded signal, delay or phase")
        print("PASS four-frame preroll preserves deterministic E-AC-3/JOC essence; remaining difference is uncorrelated quantizer dither")
    }
}
