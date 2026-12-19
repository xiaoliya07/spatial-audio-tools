import Foundation
import Accelerate

struct ComplexSample {
    var real: Double
    var imaginary: Double
}

/// Reference implementation of TS 103 420 7.2 / 7.3 (matrix equation N).
/// Tables are prepared once. Accelerated transforms can replace the inner
/// products only after this reference has independent signal verification.
enum QMFModulation {
    static let analysis: [[ComplexSample]] = (0..<64).map { subband in
        (0..<128).map { index in
            let angle = Double.pi * (Double(subband) + 0.5) * (Double(index) - 0.5) / 64
            return ComplexSample(real: cos(angle), imaginary: sin(angle))
        }
    }
    static let synthesis: [[ComplexSample]] = (0..<128).map { index in
        (0..<64).map { subband in
            // Clause 7.3 matrix N: exp(i*pi*(k+.5)*(j-2*n+.5)/n)/n.
            // Pseudocode 14 instead prints (2*j-2*n-1); that expression
            // fails analysis/synthesis identity (two large impulse peaks).
            // The matrix equation yields a unit impulse at delay 577 samples.
            let angle = Double.pi / 256 * Double(2 * subband + 1) * Double(2 * index - 255)
            return ComplexSample(real: cos(angle) / 64, imaginary: sin(angle) / 64)
        }
    }
    // The same normative modulation matrices, laid out once for vector DSP.
    static let analysisReal = analysis.flatMap { $0.map(\.real) }
    static let analysisImaginary = analysis.flatMap { $0.map(\.imaginary) }
    static let synthesisReal = synthesis.flatMap { $0.map(\.real) }
    static let synthesisImaginary = synthesis.flatMap { $0.map { -$0.imaginary } }

}

struct QMFAnalysis {
    private var history = Array(repeating: 0.0, count: 640)

    mutating func transform(_ pcm: [Double]) throws -> [ComplexSample] {
        guard pcm.count == 64, pcm.allSatisfy(\.isFinite) else { throw SpecError.invalid("QMF analysis input") }
        for index in stride(from: 639, through: 64, by: -1) { history[index] = history[index - 64] }
        for index in 0..<64 { history[index] = pcm[63 - index] }
        var polyphase = Array(repeating: 0.0, count: 128)
        for index in 0..<640 { polyphase[index % 128] += history[index] * StandardTables.qmfWindow[index] }
        var real = Array(repeating: 0.0, count: 64)
        var imaginary = real
        vDSP_mmulD(QMFModulation.analysisReal, 1, polyphase, 1, &real, 1, 64, 1, 128)
        vDSP_mmulD(QMFModulation.analysisImaginary, 1, polyphase, 1, &imaginary, 1, 64, 1, 128)
        return (0..<64).map { ComplexSample(real: real[$0], imaginary: imaginary[$0]) }
    }
}

struct QMFSynthesis {
    private var history = Array(repeating: 0.0, count: 1280)

    mutating func transform(_ spectrum: [ComplexSample]) throws -> [Double] {
        guard spectrum.count == 64, spectrum.allSatisfy({ $0.real.isFinite && $0.imaginary.isFinite }) else {
            throw SpecError.invalid("QMF synthesis input")
        }
        for index in stride(from: 1279, through: 128, by: -1) { history[index] = history[index - 128] }
        let real = spectrum.map(\.real), imaginary = spectrum.map(\.imaginary)
        var realOutput = Array(repeating: 0.0, count: 128), imaginaryOutput = realOutput
        vDSP_mmulD(QMFModulation.synthesisReal, 1, real, 1, &realOutput, 1, 128, 1, 64)
        vDSP_mmulD(QMFModulation.synthesisImaginary, 1, imaginary, 1, &imaginaryOutput, 1, 128, 1, 64)
        for index in 0..<128 { history[index] = realOutput[index] + imaginaryOutput[index] }
        var pcm = Array(repeating: 0.0, count: 64)
        for block in 0..<5 {
            for index in 0..<64 {
                pcm[index] += history[256 * block + index] * StandardTables.qmfWindow[128 * block + index]
                pcm[index] += history[256 * block + 192 + index] * StandardTables.qmfWindow[128 * block + 64 + index]
            }
        }
        return pcm
    }
}

enum JOCQMFMatrix {
    /// Table 47 configuration 3 carries quadrature-shifted surrounds.
    /// Undo that shift in the complex QMF domain before the real JOC matrix:
    /// (a + i*b) * -i = b - i*a. Configuration 0 remains unchanged.
    /// The sign is checked by independent sinusoidal reconstruction tests;
    /// this is not an externally certified Dolby reference implementation.
    static func prepare(_ channels: inout [[ComplexSample]], downmixConfiguration: Int) throws {
        guard channels.count == ([2,4].contains(downmixConfiguration) ? 7 : 5), channels.allSatisfy({ $0.count == 64 }) else {
            throw SpecError.invalid("JOC downmix QMF shape")
        }
        switch downmixConfiguration {
        case 0, 2: break
        case 3, 4:
            for channel in 3...4 {
                for band in 0..<64 {
                    let value = channels[channel][band]
                    channels[channel][band] = ComplexSample(real: value.imaginary, imaginary: -value.real)
                }
            }
        default: throw SpecError.unsupported("seven-channel JOC input assembly")
        }
    }

    /// TS 103 420 6.6.6. QMF input/output only, no spatial rendering.
    static func mix(channels: [[ComplexSample]], coefficients: [[Double]]) throws -> [ComplexSample] {
        guard !channels.isEmpty, channels.count == coefficients.count,
              channels.allSatisfy({ $0.count == 64 }), coefficients.allSatisfy({ $0.count == 64 }),
              channels.allSatisfy({ $0.allSatisfy { $0.real.isFinite && $0.imaginary.isFinite } }),
              coefficients.allSatisfy({ $0.allSatisfy(\.isFinite) }) else { throw SpecError.invalid("JOC matrix input shape/value") }
        return (0..<64).map { subband in
            var real = 0.0, imaginary = 0.0
            for channel in channels.indices {
                real += channels[channel][subband].real * coefficients[channel][subband]
                imaginary += channels[channel][subband].imaginary * coefficients[channel][subband]
            }
            return ComplexSample(real: real, imaginary: imaginary)
        }
    }
}
