import Foundation

/// Signal tests independent of the production FFT and filter state.
enum SpecAudioChecks {
    static func run() throws {
        var synthesis = EAC3Synthesis(), delay = Array(repeating: 0.0, count: 256)
        for (block, short) in [false, false, true, true, false, true].enumerated() {
            let input = (0..<256).map { sin(Double($0 * 17 + block * 31)) * 0.0001 }
            let expected = reference(input, short: short)
            let actual = try synthesis.pcm(input, short: short)
            for n in 0..<256 {
                SpecPipelineChecks.close(actual[n], 2 * (expected[n] + delay[n]), 1e-12)
                delay[n] = expected[256 + n]
            }
        }
        print("PASS long/short IMDCT, mixed block transitions and overlap history versus direct DFT equations")

        var maximumGainError = 0.0, worstResidual = -Double.infinity
        for hz in [100.0, 1000, 4000, 8000, 12000, 16000, 20000, 23000] {
            var analysis = QMFAnalysis(), synthesis = QMFSynthesis(), output: [Double] = []
            let input = (0..<8192).map { 0.1 * sin(2 * Double.pi * hz * Double($0) / 48000) }
            for n in stride(from: 0, to: input.count, by: 64) {
                output += try synthesis.transform(analysis.transform(Array(input[n..<n + 64])))
            }
            var signal = 0.0, reconstructed = 0.0, error = 0.0
            for n in 2048..<7000 {
                let x = input[n], y = output[n + 577]
                signal += x * x; reconstructed += y * y; error += (y - x) * (y - x)
            }
            let gain = 10 * log10(reconstructed / signal), residual = 10 * log10(error / signal)
            maximumGainError = max(maximumGainError, abs(gain)); worstResidual = max(worstResidual, residual)
            precondition(abs(gain) < 0.002 && residual < -74, "QMF response at \(hz) Hz: \(gain) dB, residual \(residual) dB")
        }
        print(String(format: "PASS QMF 100 Hz–23 kHz: gain error ≤%.4f dB, reconstruction residual ≤%.2f dB", maximumGainError, worstResidual))
        try jocSignalChecks()
    }

    private static func jocSignalChecks() throws {
        // Independent +90-degree encoded surround, corrected back to the front
        // sine before summation. Evaluate against time-domain analytic signals,
        // not the production complex rotation formula.
        for hz in [1000.0, 8000, 20000] {
            var front = QMFAnalysis(), surround = QMFAnalysis()
            var corrected = QMFSynthesis(), plain = QMFSynthesis()
            var correctedPCM: [Double] = [], plainPCM: [Double] = []
            let sine = (0..<8192).map { 0.1 * sin(2 * Double.pi * hz * Double($0) / 48000) }
            let cosine = (0..<8192).map { 0.1 * cos(2 * Double.pi * hz * Double($0) / 48000) }
            let silent = Array(repeating: ComplexSample(real: 0, imaginary: 0), count: 64)
            let weights = [1.0, 0, 0, 1, 0].map { Array(repeating: $0, count: 64) }
            for n in stride(from: 0, to: sine.count, by: 64) {
                let l = try front.transform(Array(sine[n..<n + 64]))
                let ls = try surround.transform(Array(cosine[n..<n + 64]))
                var ordinary = [l, silent, silent, ls, silent], shifted = ordinary
                try JOCQMFMatrix.prepare(&ordinary, downmixConfiguration: 0)
                try JOCQMFMatrix.prepare(&shifted, downmixConfiguration: 3)
                correctedPCM += try corrected.transform(JOCQMFMatrix.mix(channels: shifted, coefficients: weights))
                plainPCM += try plain.transform(JOCQMFMatrix.mix(channels: ordinary, coefficients: weights))
            }
            var correctedError = 0.0, plainError = 0.0, energy = 0.0
            for n in 2048..<7000 {
                let expected = 2 * sine[n], sum = sine[n] + cosine[n]
                correctedError += pow(correctedPCM[n + 577] - expected, 2)
                plainError += pow(plainPCM[n + 577] - sum, 2)
                energy += expected * expected
            }
            precondition(10 * log10(correctedError / energy) < -74)
            precondition(10 * log10(plainError / energy) < -74)
        }
        print("PASS configuration 3 quadrature surround compensation and unchanged configuration 0 versus analytic 1/8/20 kHz signals")

        // The published [1, 8.75] range distinguishes ETSI's formula from
        // (1 + Y/32) * 2^(X-4), which incorrectly yields 0.0625...15.75.
        for x in 0..<8 {
            for y in 0..<32 {
                let side = try JOCSideInfo(SpecJOCSmoke.matrixPayload(sequence: 0, clipX: x, clipY: y))
                precondition((1...8.75).contains(side.clipGain))
            }
        }
        SpecPipelineChecks.close(try JOCSideInfo(SpecJOCSmoke.matrixPayload(sequence: 0, clipX: 0, clipY: 0)).clipGain, 1)
        SpecPipelineChecks.close(try JOCSideInfo(SpecJOCSmoke.matrixPayload(sequence: 0, clipX: 7, clipY: 31)).clipGain, 8.75)
        // End-to-end clip gain and phase preparation, including the synthesis
        // tail and the independent LFE bypass. Put energy near both boundaries.
        var properties = OAMDProperties(); properties.active = true; properties.gain = 1
        let metadata = OAMDFrameState(identities: [.bed(instance: 0, label: "RC_LFE"), .dynamic(index: 0)],
                                      updates: [[], [OAMDUpdate(sample: 0, rampSamples: 0, target: properties)]], trim: nil)
        let labels = ["L", "R", "C", "Ls", "Rs", "LFE"]
        var channels = labels.map { _ in Array(repeating: 0.0, count: 1536) }
        for n in 0..<1536 {
            channels[3][n] = 0.05 * cos(2 * Double.pi * 1000 * Double(n) / 48000)
            channels[5][n] = 0.02 * sin(2 * Double.pi * 100 * Double(n) / 48000)
        }
        let pcm = EAC3PCMFrame(sampleRate: 48000, labels: labels, channels: channels, skips: [])
        var unit = JOCPCMDecoder(), gained = JOCPCMDecoder()
        let deltas = [0,0,0,5,0]
        let normal = try JOCCoefficients(SpecJOCSmoke.matrixPayload(sequence: 0, downmixConfiguration: 3, deltas: deltas))
        let loud = try JOCCoefficients(SpecJOCSmoke.matrixPayload(sequence: 0, downmixConfiguration: 3, clipX: 5, clipY: 16, deltas: deltas))
        var a = try unit.decode(pcm: pcm, coefficients: normal, metadata: metadata)
        var b = try gained.decode(pcm: pcm, coefficients: loud, metadata: metadata)
        let aTail = try unit.flush(identities: metadata.identities), bTail = try gained.flush(identities: metadata.identities)
        for channel in a.indices { a[channel] += aTail[channel]; b[channel] += bTail[channel] }
        for n in a[0].indices {
            SpecPipelineChecks.close(a[0][n], b[0][n]) // clip gain never affects bypassed LFE
            SpecPipelineChecks.close(2 * a[1][n], b[1][n], 1e-12)
        }
        precondition(a[1].suffix(640).contains { abs($0) > 0.001 })
        print("PASS all clip-gain codes within ETSI range; non-unity object gain including QMF tail, unchanged LFE bypass")
    }

    /// TS 102 366 6.9.4 evaluated with defining complex sums (no FFT).
    private static func reference(_ input: [Double], short: Bool) -> [Double] {
        func transform(_ input: [Double]) -> [ComplexSample] {
            let count = input.count / 2, denominator = short ? 2048.0 : 4096.0
            func phase(_ n: Int) -> ComplexSample {
                let angle = 2 * Double.pi * Double(8 * n + 1) / denominator
                return ComplexSample(real: -cos(angle), imaginary: -sin(angle))
            }
            var pre = [ComplexSample]()
            for n in 0..<count {
                let p = phase(n), re = input[2 * count - 2 * n - 1], im = input[2 * n]
                pre.append(ComplexSample(real: re * p.real - im * p.imaginary, imaginary: im * p.real + re * p.imaginary))
            }
            return (0..<count).map { n in
                var re = 0.0, im = 0.0
                for k in 0..<count {
                    let angle = 2 * Double.pi * Double(k * n) / Double(count)
                    re += pre[k].real * cos(angle) - pre[k].imaginary * sin(angle)
                    im += pre[k].real * sin(angle) + pre[k].imaginary * cos(angle)
                }
                let p = phase(n)
                return ComplexSample(real: re * p.real - im * p.imaginary, imaginary: im * p.real + re * p.imaginary)
            }
        }
        var x = Array(repeating: 0.0, count: 512)
        let w = EAC3Tables.window
        if short {
            let a = transform(stride(from: 0, to: 256, by: 2).map { input[$0] })
            let b = transform(stride(from: 1, to: 256, by: 2).map { input[$0] })
            for n in 0..<64 {
                x[2*n] = -a[n].imaginary * w[2*n]; x[2*n+1] = a[63-n].real * w[2*n+1]
                x[128+2*n] = -a[n].real * w[128+2*n]; x[129+2*n] = a[63-n].imaginary * w[129+2*n]
                x[256+2*n] = -b[n].real * w[255-2*n]; x[257+2*n] = b[63-n].imaginary * w[254-2*n]
                x[384+2*n] = b[n].imaginary * w[127-2*n]; x[385+2*n] = -b[63-n].real * w[126-2*n]
            }
        } else {
            // Defining cosine form, independently of FFT pre/post rotations.
            for n in 0..<512 {
                var sum = 0.0
                for k in 0..<256 { sum -= input[k] * cos(Double.pi / 256 * (Double(n) + 128.5) * (Double(k) + 0.5)) }
                x[n] = sum * w[n < 256 ? n : 511 - n]
            }
        }
        return x
    }
}
