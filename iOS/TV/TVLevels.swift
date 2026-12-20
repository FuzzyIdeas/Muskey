import Accelerate
import AVFoundation
import Synchronization

/// How the music that the TV plays sounds at the moment that is heard, for the backdrop behind the record. Each value
/// goes from 0 to 1 and follows the music closely: it rises within a few hundredths of a second, falls over about a
/// fifth of a second, and is 0 while the song is paused. The backdrop smooths it again as its look needs.
struct TVLevels: Equatable, Sendable {
    /// Below 250 Hz: the kick drum and the bass.
    var bass: Float = 0
    /// From 250 Hz to 2 kHz: voices, guitars and keys.
    var mid: Float = 0
    /// From 2 kHz to 12 kHz: cymbals, breath and the edges of notes.
    var high: Float = 0
    /// The loudness of the whole sound, from −48 dBFS or quieter to full scale.
    var loudness: Float = 0

    static let zero = TVLevels()

    var isZero: Bool { bass == 0 && mid == 0 && high == 0 && loudness == 0 }

    /// The largest difference between two readings, which decides whether a new reading is worth drawing.
    func distance(to other: TVLevels) -> Float {
        max(abs(bass - other.bass), abs(mid - other.mid), abs(high - other.high), abs(loudness - other.loudness))
    }
}

/// The last seconds of what the output rendered, as one channel, written by the audio thread and read by the levels
/// analysis. The audio thread only copies samples and moves a counter: no lock, no allocation.
final class TVLevelMeter: @unchecked Sendable {
    /// About six seconds at the engine's rate, enough to look back past the output latency of AirPlay speakers.
    static let capacity = 1 << 18
    private let ring: UnsafeMutablePointer<Float>
    private let written = Atomic<Int>(0)

    init() {
        ring = .allocate(capacity: Self.capacity)
        ring.initialize(repeating: 0, count: Self.capacity)
    }

    deinit { ring.deallocate() }

    /// The audio thread: the mix of the two channels that it rendered.
    func write(_ left: UnsafePointer<Float>, _ right: UnsafePointer<Float>, _ frames: Int) {
        let start = written.load(ordering: .relaxed)
        let mask = Self.capacity - 1
        for i in 0 ..< frames {
            ring[(start + i) & mask] = (left[i] + right[i]) * 0.5
        }
        written.store(start + frames, ordering: .releasing)
    }

    /// Copies the `count` samples that end `delay` samples before the newest one. False while they aren't there.
    func read(into out: UnsafeMutablePointer<Float>, count: Int, delay: Int) -> Bool {
        let end = written.load(ordering: .acquiring) - max(0, delay)
        guard end >= count, count + delay < Self.capacity else { return false }
        let mask = Self.capacity - 1
        for i in 0 ..< count {
            out[i] = ring[(end - count + i) & mask]
        }
        return true
    }
}

/// Turns the samples that are heard into `TVLevels` about 30 times a second: the bands of a short FFT, each against
/// the loudest that it was lately, so a quiet song moves the backdrop as much as a loud one, and the loudness against
/// full scale, so quiet parts stay calm.
@MainActor
final class TVLevelAnalysis {
    nonisolated static let size = 2048
    private nonisolated static let log2n = vDSP_Length(11)
    /// Seconds for a value to move most of the way to a higher reading, and to a lower one.
    static let rise: Float = 0.04
    static let fall: Float = 0.22
    /// The decibels under its recent loudest that a band reads as 0.
    private static let range: Float = 30

    private let fft = vDSP.FFT(log2n: log2n, radix: .radix2, ofType: DSPSplitComplex.self)!
    private let window = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized, count: size, isHalfWindow: false)
    private var samples = [Float](repeating: 0, count: size)
    private var real = [Float](repeating: 0, count: size / 2)
    private var imaginary = [Float](repeating: 0, count: size / 2)
    private var power = [Float](repeating: 0, count: size / 2)
    /// The loudest that each band was lately, in decibels, which falls back slowly when the music gets quieter.
    private var ceilings: [Float] = [-40, -40, -40]
    private(set) var levels = TVLevels.zero

    /// The bins of each band: bass, mid and high.
    private let bands: [Range<Int>] = {
        let width = engineRate / Double(size)
        func bin(_ hertz: Double) -> Int { max(1, min(size / 2, Int((hertz / width).rounded()))) }
        return [bin(20) ..< bin(250), bin(250) ..< bin(2000), bin(2000) ..< bin(12000)]
    }()

    /// The next reading, `seconds` after the last one. `heard` is false while the song is paused, and the values fall
    /// to 0 then.
    func next(meter: TVLevelMeter, heard: Bool, delay: Int, seconds: Float) -> TVLevels {
        var target = TVLevels.zero
        if heard {
            let read = samples.withUnsafeMutableBufferPointer { meter.read(into: $0.baseAddress!, count: Self.size, delay: delay) }
            if read { target = measure(seconds: seconds) }
        }
        let up = 1 - exp(-seconds / Self.rise), down = 1 - exp(-seconds / Self.fall)
        func ease(_ value: Float, _ goal: Float) -> Float {
            let next = value + (goal - value) * (goal > value ? up : down)
            return next < 0.001 ? 0 : next
        }
        levels = TVLevels(bass: ease(levels.bass, target.bass), mid: ease(levels.mid, target.mid), high: ease(levels.high, target.high),
                          loudness: ease(levels.loudness, target.loudness))
        return levels
    }

    private func measure(seconds: Float) -> TVLevels {
        var meanSquare: Float = 0
        vDSP_measqv(samples, 1, &meanSquare, vDSP_Length(Self.size))
        // Decibels from −48 to 0 dBFS, as the iPhone's output meter reads them.
        let loudness = meanSquare > 0 ? max(0, min(1, (10 * log10(meanSquare) + 48) / 48)) : 0
        vDSP.multiply(samples, window, result: &samples)
        real.withUnsafeMutableBufferPointer { re in
            imaginary.withUnsafeMutableBufferPointer { im in
                var split = DSPSplitComplex(realp: re.baseAddress!, imagp: im.baseAddress!)
                samples.withUnsafeBufferPointer { input in
                    input.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: Self.size / 2) {
                        vDSP_ctoz($0, 2, &split, 1, vDSP_Length(Self.size / 2))
                    }
                }
                fft.forward(input: split, output: &split)
                power.withUnsafeMutableBufferPointer { vDSP_zvmags(&split, 1, $0.baseAddress!, 1, vDSP_Length(Self.size / 2)) }
            }
        }
        // The first bin holds the lowest and the highest frequency together, and neither is wanted.
        power[0] = 0
        // The packed FFT reads twice the amplitude, and the window takes half of it: a sine at full scale reads 0 dB.
        let scale = 1 / Float(Self.size / 2)
        var values: [Float] = []
        for (i, band) in bands.enumerated() {
            var sum: Float = 0
            power.withUnsafeBufferPointer { vDSP_sve($0.baseAddress! + band.lowerBound, 1, &sum, vDSP_Length(band.count)) }
            let decibels = sum > 0 ? 10 * log10(sum) + 20 * log10(scale) : -120
            // The ceiling follows a louder band at once and falls 2 dB a second, never under −40 dB, so silence and
            // hiss stay at 0.
            ceilings[i] = max(decibels, max(-40, ceilings[i] - 2 * seconds))
            values.append(max(0, min(1, (decibels - (ceilings[i] - Self.range)) / Self.range)))
        }
        return TVLevels(bass: values[0], mid: values[1], high: values[2], loudness: loudness)
    }
}
