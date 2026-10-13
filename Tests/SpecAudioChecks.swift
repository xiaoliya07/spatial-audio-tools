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
