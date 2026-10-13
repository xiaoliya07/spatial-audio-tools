import Foundation

/// TS 102 366 6.9.4, unnormalised inverse complex FFT and the published window.
/// No platform audio decoder or external codec is used.
struct EAC3Synthesis {
    private var delay = Array(repeating: 0.0, count: 256)

    static func inverseFFT(_ input: [ComplexSample]) throws -> [ComplexSample] {
        let count = input.count
        guard count > 0, count & (count - 1) == 0,
              input.allSatisfy({ $0.real.isFinite && $0.imaginary.isFinite }) else { throw SpecError.invalid("IFFT input") }
        var output = input, reverse = 0
        for index in 1..<count {
            var bit = count >> 1
            while reverse & bit != 0 { reverse ^= bit; bit >>= 1 }
            reverse ^= bit
            if index < reverse { output.swapAt(index, reverse) }
        }
        var size = 2
        while size <= count {
            let half = size / 2, angle = 2 * Double.pi / Double(size)
            for start in stride(from: 0, to: count, by: size) {
                for bin in 0..<half {
                    let c = cos(angle * Double(bin)), s = sin(angle * Double(bin))
                    let a = output[start + bin], b = output[start + bin + half]
                    let real = b.real * c - b.imaginary * s, imaginary = b.real * s + b.imaginary * c
                    output[start + bin] = ComplexSample(real: a.real + real, imaginary: a.imaginary + imaginary)
                    output[start + bin + half] = ComplexSample(real: a.real - real, imaginary: a.imaginary - imaginary)
                }
            }
            size *= 2
        }
        return output
    }

    private static func transform(_ coefficients: [Double], short: Bool) throws -> [ComplexSample] {
        let size = coefficients.count / 2
        var pre = [ComplexSample](); pre.reserveCapacity(size)
        for bin in 0..<size {
            let angle = 2 * Double.pi * Double(8 * bin + 1) / Double(short ? 2048 : 4096)
            let c = -cos(angle), s = -sin(angle)
            let real = coefficients[2 * size - 2 * bin - 1], imaginary = coefficients[2 * bin]
            pre.append(ComplexSample(real: real * c - imaginary * s, imaginary: imaginary * c + real * s))
        }
        var output = try inverseFFT(pre)
        for bin in output.indices {
            let angle = 2 * Double.pi * Double(8 * bin + 1) / Double(short ? 2048 : 4096)
            let c = -cos(angle), s = -sin(angle), value = output[bin]
            output[bin] = ComplexSample(real: value.real * c - value.imaginary * s, imaginary: value.imaginary * c + value.real * s)
        }
        return output
    }

    mutating func pcm(_ coefficients: [Double], short: Bool = false) throws -> [Double] {
        guard coefficients.count == 256, coefficients.allSatisfy(\.isFinite) else { throw SpecError.invalid("IMDCT coefficients") }
        let w = EAC3Tables.window
        var x = Array(repeating: 0.0, count: 512)
        if short {
            let a = try Self.transform(stride(from: 0, to: 256, by: 2).map { coefficients[$0] }, short: true)
            let b = try Self.transform(stride(from: 1, to: 256, by: 2).map { coefficients[$0] }, short: true)
            for n in 0..<64 {
                x[2*n] = -a[n].imaginary * w[2*n]
                x[2*n+1] = a[63-n].real * w[2*n+1]
                x[128+2*n] = -a[n].real * w[128+2*n]
                x[128+2*n+1] = a[63-n].imaginary * w[128+2*n+1]
                x[256+2*n] = -b[n].real * w[255-2*n]
                x[256+2*n+1] = b[63-n].imaginary * w[254-2*n]
                x[384+2*n] = b[n].imaginary * w[127-2*n]
                x[384+2*n+1] = -b[63-n].real * w[126-2*n]
            }
        } else {
            let y = try Self.transform(coefficients, short: false)
            for n in 0..<64 {
                x[2*n] = -y[64+n].imaginary * w[2*n]
                x[2*n+1] = y[63-n].real * w[2*n+1]
                x[128+2*n] = -y[n].real * w[128+2*n]
                x[128+2*n+1] = y[127-n].imaginary * w[128+2*n+1]
                x[256+2*n] = -y[64+n].real * w[255-2*n]
                x[256+2*n+1] = y[63-n].imaginary * w[254-2*n]
                x[384+2*n] = y[n].imaginary * w[127-2*n]
                x[384+2*n+1] = -y[127-n].real * w[126-2*n]
            }
        }
        var pcm = Array(repeating: 0.0, count: 256)
        for n in 0..<256 { pcm[n] = min(1, max(-1, 2 * (x[n] + delay[n]))); delay[n] = x[256+n] }
        return pcm
    }
}
