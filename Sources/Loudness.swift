import Accelerate
import AVFoundation
import Foundation

/// The integrated loudness of a song as EBU R128 measures it (ITU-R BS.1770-4): the channels through the K-weighting
/// filter, the mean square in blocks of 400 ms that overlap by 300 ms, then the blocks above -70 LUFS and above the
/// relative gate 10 LU under their mean. The song's sample peak is kept beside it, so that a gain never lifts a
/// song over full scale.
struct LoudnessMeter {
    let rate: Double
    private var filters: [vDSP.Biquad<Float>]
    /// The sum of squares of each channel in the 100 ms that is being filled, and how many frames it holds.
    private var part: [Double]
    private var partFrames = 0
    private let partLength: Int
    /// The summed mean squares of the last four 100 ms parts, which make one block of 400 ms.
    private var recent: [Double] = []
    private var blocks: [Double] = []
    private(set) var peak: Float = 0

    init(rate: Double, channels: Int) {
        self.rate = rate
        let coefficients = Self.kWeighting(rate: rate)
        filters = (0 ..< max(1, channels)).compactMap { _ in
            vDSP.Biquad(coefficients: coefficients, channelCount: 1, sectionCount: 2, ofType: Float.self)
        }
        part = [Double](repeating: 0, count: max(1, channels))
        partLength = max(1, Int((rate * 0.1).rounded()))
    }

    /// Adds frames of each channel, every channel `count` frames long.
    mutating func add(_ channels: [UnsafePointer<Float>], count: Int) {
        guard count > 0, channels.count == filters.count else { return }
        var done = 0
        while done < count {
            let n = min(count - done, partLength - partFrames)
            for c in channels.indices {
                let input = UnsafeBufferPointer(start: channels[c] + done, count: n)
                peak = max(peak, vDSP.maximumMagnitude(input))
                let weighted = filters[c].apply(input: input)
                part[c] += Double(vDSP.sumOfSquares(weighted))
            }
            partFrames += n
            done += n
            if partFrames == partLength { closePart() }
        }
    }

    /// Adds a decoded buffer of the file, every channel of it.
    mutating func add(_ buffer: AVAudioPCMBuffer) {
        guard let data = buffer.floatChannelData, buffer.frameLength > 0 else { return }
        let channels = (0 ..< Int(buffer.format.channelCount)).map { UnsafePointer(data[$0]) }
        add(channels, count: Int(buffer.frameLength))
    }

    /// The loudness and the sample peak of a file, decoded whole, up to `seconds`. Nil when it can't be decoded or holds
    /// near silence.
    static func measure(_ url: URL, seconds: Double = 1200) -> (loudness: Double, peak: Double)? {
        guard let file = try? AVAudioFile(forReading: url) else { return nil }
        let format = file.processingFormat
        let total = AVAudioFramePosition(min(Double(file.length), seconds * format.sampleRate))
        guard total > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1 << 16) else { return nil }
        var meter = LoudnessMeter(rate: format.sampleRate, channels: Int(format.channelCount))
        var read: AVAudioFramePosition = 0
        while read < total {
            let wanted = AVAudioFrameCount(min(AVAudioFramePosition(buffer.frameCapacity), total - read))
            guard (try? file.read(into: buffer, frameCount: wanted)) != nil, buffer.frameLength > 0 else { break }
            meter.add(buffer)
            read += AVAudioFramePosition(buffer.frameLength)
        }
        guard let loudness = meter.integrated else { return nil }
        return (loudness, Double(meter.peak))
    }

    private mutating func closePart() {
        // Each channel weighs 1, as for the left, right and centre channels of BS.1770.
        let power = part.reduce(0, +) / Double(partLength)
        recent.append(power)
        if recent.count > 4 { recent.removeFirst() }
        if recent.count == 4 { blocks.append(recent.reduce(0, +) / 4) }
        for c in part.indices { part[c] = 0 }
        partFrames = 0
    }

    /// The integrated loudness in LUFS, or nil for a song shorter than one block or quieter than the absolute gate.
    var integrated: Double? {
        let absolute = blocks.filter { Self.lufs($0) > -70 }
        guard !absolute.isEmpty else { return nil }
        let relative = Self.lufs(absolute.reduce(0, +) / Double(absolute.count)) - 10
        let gated = absolute.filter { Self.lufs($0) > relative }
        guard !gated.isEmpty else { return nil }
        return Self.lufs(gated.reduce(0, +) / Double(gated.count))
    }

    /// The loudness range in LU, as EBU Tech 3342 measures it: between the quietest tenth and the loudest twentieth of
    /// the windows of 3 seconds, without silence and without the windows 20 LU under the mean.
    var range: Double {
        // A block of 400 ms every 100 ms, so 27 of them span 3 seconds.
        let span = 27
        guard blocks.count >= span else { return 0 }
        var windows: [Double] = []
        for start in stride(from: 0, through: blocks.count - span, by: 10) { windows.append(blocks[start ..< start + span].reduce(0, +) / Double(span)) }
        let absolute = windows.filter { Self.lufs($0) > -70 }
        guard !absolute.isEmpty else { return 0 }
        let relative = Self.lufs(absolute.reduce(0, +) / Double(absolute.count)) - 20
        let levels = absolute.map(Self.lufs).filter { $0 > relative }.sorted()
        guard levels.count > 1 else { return 0 }
        return levels[Int((Double(levels.count - 1) * 0.95).rounded())] - levels[Int((Double(levels.count - 1) * 0.1).rounded())]
    }

    private static func lufs(_ power: Double) -> Double { -0.691 + 10 * log10(max(power, 1e-20)) }

    /// The two stages of the K-weighting filter at any rate: the high shelf for the head, then the high pass, from the
    /// analog prototypes that give the coefficients of BS.1770 at 48 kHz. The form of vDSP: b0, b1, b2, a1, a2 for
    /// each stage.
    static func kWeighting(rate: Double) -> [Double] {
        var k = tan(Double.pi * 1681.974450955533 / rate)
        let q1 = 0.7071752369554196
        let vh = pow(10, 3.999843853973347 / 20)
        let vb = pow(vh, 0.4996667741545416)
        var a0 = 1 + k / q1 + k * k
        let shelf = [(vh + vb * k / q1 + k * k) / a0, 2 * (k * k - vh) / a0, (vh - vb * k / q1 + k * k) / a0,
                     2 * (k * k - 1) / a0, (1 - k / q1 + k * k) / a0]
        k = tan(Double.pi * 38.13547087602444 / rate)
        let q2 = 0.5003270373238773
        a0 = 1 + k / q2 + k * k
        let pass = [1, -2, 1, 2 * (k * k - 1) / a0, (1 - k / q2 + k * k) / a0]
        return shelf + pass
    }
}

/// ReplayGain 2.0 values for the tags, and the gain that a song plays with when loudness normalization is on.
enum ReplayGain {
    /// The loudness that ReplayGain 2.0 gains bring a song to, in LUFS.
    static let reference = -18.0
    /// The loudness that songs play at with normalization on, near what streaming services use. Most songs are louder
    /// than it and play quieter; a quieter one plays louder only as far as its peak allows.
    static let target = -14.0
    /// A quiet song is lifted by at most this many decibels, so a recording of near silence isn't raised to noise.
    static let mostBoost = 12.0
    /// How far a lift may take the peaks of a song past the limiter's ceiling, in decibels. Many quiet songs have a few
    /// peaks at full scale, which the engine's limiter holds, so the rest of the song still comes up.
    static let mostLimited = 6.0

    static func gain(forLoudness loudness: Double) -> Double { reference - loudness }

    /// "-6.20 dB", as ReplayGain tags write a gain.
    static func gainText(_ gain: Double) -> String { String(format: "%+.2f dB", gain) }
    /// "0.988553", as ReplayGain tags write a peak.
    static func peakText(_ peak: Double) -> String { String(format: "%.6f", peak) }

    /// A gain read from a tag, such as "-6.20 dB" or "+1.3".
    static func parseGain(_ text: String) -> Double? {
        let number = text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "dB", with: "", options: .caseInsensitive)
            .trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
        guard let value = Double(number), value.isFinite, abs(value) < 60 else { return nil }
        return value
    }

    static func parsePeak(_ text: String) -> Double? {
        guard let value = Double(text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")),
              value.isFinite, value > 0, value < 100 else { return nil }
        return value
    }

    /// The loudness of an album played in order: the power mean of its songs' loudness, weighed by their lengths. It
    /// stands in for the album gain of ReplayGain, so one song never has to wait for the rest to be written.
    static func albumLoudness(_ songs: [(loudness: Double, seconds: Double)]) -> Double? {
        let known = songs.filter { $0.seconds > 0 && $0.loudness.isFinite }
        let total = known.reduce(0) { $0 + $1.seconds }
        guard total > 0 else { return nil }
        let power = known.reduce(0) { $0 + $1.seconds * pow(10, $1.loudness / 10) } / total
        return 10 * log10(power)
    }

    /// The gain in decibels for a song of `loudness` with this sample peak: down to the target, or up to it as far as
    /// the limiter can hold its peaks, 1 dB under full scale.
    static func playbackGain(loudness: Double, peak: Double?) -> Double {
        var gain = target - loudness
        if gain > 0 {
            gain = min(gain, mostBoost)
            if let peak, peak > 0 { gain = min(gain, max(0, -1 - 20 * log10(peak) + mostLimited)) }
        }
        return gain
    }

    /// Checks the meter against the sines of EBU Tech 3341 and the gain rules, for `--selftest`.
    static func selfTest() -> Bool {
        func sine(_ dbfs: Double, seconds: Double, rate: Double, channels: Int) -> Double? {
            let n = Int(seconds * rate), amplitude = Float(pow(10, dbfs / 20))
            let samples = (0 ..< n).map { amplitude * sin(2 * .pi * 1000 * Float($0) / Float(rate)) }
            var meter = LoudnessMeter(rate: rate, channels: channels)
            samples.withUnsafeBufferPointer { buffer in
                meter.add([UnsafePointer<Float>](repeating: buffer.baseAddress!, count: channels), count: n)
            }
            return meter.integrated
        }
        // Tech 3341 test 1 and 2: a stereo sine of 1 kHz at -23 and -33 dBFS measures -23 and -33 LUFS, within 0.1 LU.
        guard let a = sine(-23, seconds: 20, rate: 48000, channels: 2), abs(a + 23) < 0.1,
              let b = sine(-33, seconds: 20, rate: 44100, channels: 2), abs(b + 33) < 0.1,
              let mono = sine(-20, seconds: 10, rate: 44100, channels: 1), abs(mono + 23.01) < 0.1
        else { return false }
        // Silence is under the absolute gate.
        var quiet = LoudnessMeter(rate: 44100, channels: 2)
        let zeros = [Float](repeating: 0, count: 44100 * 3)
        zeros.withUnsafeBufferPointer { quiet.add([$0.baseAddress!, $0.baseAddress!], count: zeros.count) }
        guard quiet.integrated == nil else { return false }
        guard parseGain("-6.20 dB") == -6.2, parseGain("+1.3") == 1.3, parsePeak("0.988553") == 0.988553,
              playbackGain(loudness: -8, peak: 1) == -6, abs(playbackGain(loudness: -20, peak: 1) - 5) < 0.001,
              let album = albumLoudness([(-10, 100), (-10, 300)]), abs(album + 10) < 0.0001
        else { return false }
        return true
    }
}
