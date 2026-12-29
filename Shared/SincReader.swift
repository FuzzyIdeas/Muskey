import Accelerate
import Foundation

/// Reads a signal at places between its samples with a Kaiser-windowed sinc, like the one that slows songs from other
/// players down. Above a step of 1 the cutoff falls with the step, so a song read faster than its rate doesn't alias, and
/// the kernel grows with it to keep the same slope.
struct SincReader {
    let step: Double
    let half: Int
    private static let phases = 256
    private let table: [Float]

    var taps: Int { half * 2 }

    init(step: Double) {
        self.step = step
        let scale = min(1, 1 / step)
        half = Int((16 / scale).rounded(.up))
        let taps = half * 2, phases = Self.phases
        let cutoff = 0.97 * scale, beta = 8.0
        func bessel(_ x: Double) -> Double {
            var sum = 1.0, term = 1.0
            for k in 1 ..< 30 {
                term *= (x / Double(2 * k)) * (x / Double(2 * k))
                sum += term
            }
            return sum
        }
        var table = [Float](repeating: 0, count: (phases + 1) * taps)
        let width = Double(half)
        for p in 0 ... phases {
            let f = Double(p) / Double(phases)
            for t in 0 ..< taps {
                // Tap t weighs sample `i + t - half + 1` for a read at `i + f`, at distance x from it.
                let x = Double(t - half + 1) - f
                let sinc = abs(x) < 1e-9 ? cutoff : sin(Double.pi * cutoff * x) / (Double.pi * x)
                let window = abs(x) >= width ? 0 : bessel(beta * (1 - (x / width) * (x / width)).squareRoot()) / bessel(beta)
                table[p * taps + t] = Float(sinc * window)
            }
        }
        self.table = table
    }

    /// The first sample that a read from `position` on, `count` values long, weighs, and how many follow it.
    func span(from position: Double, count: Int) -> (first: Int, length: Int) {
        let first = Int(position.rounded(.down)) + 1 - half
        let last = Int((position + Double(max(0, count - 1)) * step).rounded(.down)) + half
        return (first, last - first + 1)
    }

    /// `count` values of each source, from `position` on and `step` apart. Source `s` holds the samples from `origin` on,
    /// `length` of them, and `outs[s]` gets its values.
    func read(_ sources: [UnsafePointer<Float>], origin: Int, length: Int, from position: Double, count: Int,
              into outs: [UnsafeMutablePointer<Float>]) {
        let taps = self.taps, phases = Self.phases
        var weights = [Float](repeating: 0, count: taps)
        table.withUnsafeBufferPointer { kernel in
            weights.withUnsafeMutableBufferPointer { w in
                for j in 0 ..< count {
                    let x = position + Double(j) * step
                    let whole = x.rounded(.down)
                    let scaled = (x - whole) * Double(phases)
                    let p = min(phases - 1, Int(scaled))
                    let mix = Float(scaled - Double(p))
                    let k0 = kernel.baseAddress! + p * taps, k1 = k0 + taps
                    for t in 0 ..< taps { w[t] = k0[t] + (k1[t] - k0[t]) * mix }
                    let first = Int(whole) + 1 - half - origin
                    for (s, source) in sources.enumerated() {
                        var sum: Float = 0
                        if first >= 0, first + taps <= length {
                            vDSP_dotpr(source + first, 1, w.baseAddress!, 1, &sum, vDSP_Length(taps))
                        } else {
                            for t in 0 ..< taps where first + t >= 0 && first + t < length { sum += source[first + t] * w[t] }
                        }
                        outs[s][j] = sum
                    }
                }
            }
        }
    }
}
