import Accelerate
import AVFoundation
import Foundation

/// The tempo that people tap along to, chosen among the tempo that Essentia's RhythmExtractor2013 found, its half and its
/// double. A beat tracker counts the strongest periodic level of a song, which in a slow ballad is often its eighth notes
/// (a 60 BPM ballad read as 120), and in fast rock sometimes its half notes. Which of those levels a listener feels as the
/// beat is a perceptual question, and the periodicity alone can't answer it.
///
/// The method follows the fast/slow classification of Hockman and Fujinaga (2010) and the perceived speed regression of
/// Elowsson and Friberg (2013): a song's perceived speed is estimated from features of the signal that don't depend on
/// the detected tempo, and the octave whose tempo lies nearest to that speed wins. The speed starts near 90 BPM, where
/// listeners prefer to tap when nothing else decides it (Moelants's resonance tempo, lowered for the many ballads that a
/// music library holds), and these features move it:
/// - Spectral flux, how much the spectrum changes from moment to moment: low in ballads, high in busy, percussive
///   music. It was the strongest feature in the fast/slow studies.
/// - Loudness over the parts that aren't silent. Ballads and older recordings sit lower even after mastering.
/// - Metrical evidence for the two neighbour levels. The onset envelope is folded on twice the beat period: when every
///   beat is as strong as the next, nothing points to a slower beat. Folded on the beat period: when events as strong
///   as the beats fall halfway between them, the music is busy at that level, which happens in fast songs. In a slow
///   song counted twice too fast, the beats are already its eighth notes and nothing falls between them.
///
/// The detected tempo is first moved by octaves into 90 to 180 BPM (`base`), and the beats above are the beats of that
/// tempo. The choice then depends only on the song and the octave class of the tempo, so a tempo stored at another
/// octave (a listen's, or an older Analyze's) is judged the same as Essentia's own, and judging it again changes
/// nothing.
///
/// The features need the whole song, or a long listen. A short excerpt from the middle of a song is its loud, busy part,
/// and its speed comes out higher than the song's.
///
/// A regression on the tempo itself (Peeters, Schreiber and Müller) needs far more labelled songs than a small table of
/// weights, and Böck's TCN needs a model file. The weights in `Weights` were fitted on songs whose felt tempo is known,
/// by maximum likelihood over the three octaves, and checked on songs that the fit never saw. Thirds (2/3 and 3/2) are
/// left out until there are labelled songs to fit them on.
///
/// The confidence is the gap between the probabilities of the two most likely octaves: near 0 when the speed sits
/// between them, 1 when one octave clearly fits.
enum PerceivedTempo {
    struct Features: Equatable, Sendable {
        /// Mean rise of the log spectrum per frame, over the frames that aren't silent.
        var flux: Double
        /// Mean RMS level in dBFS over the same frames.
        var loudness: Double
        /// Folded on twice the period of the `base` tempo, the position halfway between two strong beats against the
        /// strongest one: low when the beats alternate between strong and weak, near 1 when they are all alike.
        var slowerOffBeats: Double
        /// The same, folded on the period of the `base` tempo: near 1 when events as strong as the beats fall between
        /// them.
        var fasterOffBeats: Double
        /// How far the strongest position of the fold on the period of the `base` tempo stands out from the mean,
        /// relative to the mean: low in rubato and in songs without a steady pulse, whose detected tempo is less
        /// reliable.
        var clarity: Double
    }

    struct Candidate: Equatable, Sendable {
        var bpm: Double
        /// The probability of this octave, from 0 to 1, the candidates summing to 1.
        var score: Double
    }

    struct Result: Equatable, Sendable {
        var bpm: Double
        var confidence: Double
        var candidates: [Candidate]
        var features: Features
        /// The perceived speed that the octaves were compared with, in BPM.
        var speed: Double
    }

    /// The perceived speed is `100 * 2^s` BPM, with `s` the weighted sum of the features, each scaled to a typical
    /// spread around a typical value.
    ///
    /// Fitted again on 93 songs of a music library whose felt tempo is plain from their genre and from published tempos
    /// (ballads, jazz, hip hop, pop, rock and dance), with the octave moved into 90 to 180 BPM first. 92 of them get the
    /// tempo that people tap (89 when each song is left out of its own fit), against 90 with the first weights, which
    /// leaned on loudness. Loudness tells old
    /// recordings and loud modern ballads apart from fast songs less well than the off-beats do: a slow song counted in
    /// eighth notes has nothing between its eighths, and a fast song has.
    enum Weights {
        static let intercept = -0.156
        static let flux = 0.267, fluxCentre = 0.24, fluxScale = 0.04
        static let loudness = 0.064, loudnessCentre = -16.0, loudnessScale = 5.0
        static let slower = 0.050, slowerCentre = 0.6, slowerScale = 0.17
        static let faster = 0.125, fasterCentre = 0.45, fasterScale = 0.17
        /// The spread of the felt tempo around the speed, in octaves, which turns distances into probabilities.
        static let spread = 0.35
        static let slowestSpeed = 55.0, fastestSpeed = 170.0
        /// Listeners rarely tap a beat slower than this, and subdivide it instead, so a half below it is never the
        /// choice. Without it, a song whose tempo sits just above 90 BPM and whose speed comes out low went to 45 BPM,
        /// which moved a tenth of a music library below 60 BPM, while one song in fifty sits there.
        static let slowestTempo = 58.0
    }

    /// The perceived tempo of mono `samples` at `rate`, from the tempo that Essentia found in them. Nil when the
    /// audio is shorter than a few seconds or silent.
    static func estimate(mono samples: [Float], rate: Double, detected: Double) -> Result? {
        guard detected > 0, detected.isFinite else { return nil }
        let tempo = base(detected)
        guard let features = features(mono: samples, rate: rate, detected: tempo) else { return nil }
        return decide(features, detected: tempo)
    }

    /// The lowest tempo of the octave that the features are read at.
    static let baseLow = 90.0

    /// `detected` halved or doubled into `baseLow` to twice that, where Essentia puts most songs.
    static func base(_ detected: Double) -> Double {
        var tempo = detected
        while tempo < baseLow { tempo *= 2 }
        while tempo >= 2 * baseLow { tempo /= 2 }
        return tempo
    }

    /// The octave of `detected` that lies nearest to the perceived speed of `f`. `estimate` passes the `base` tempo,
    /// which the features were read at.
    static func decide(_ f: Features, detected: Double) -> Result {
        typealias W = Weights
        // A feature far outside the range of real songs (a bare test tone, clicks over silence) is held at three spreads
        // from its centre, and the speed stays in the range where listeners tap a beat.
        func z(_ value: Double, _ centre: Double, _ scale: Double) -> Double { min(3, max(-3, (value - centre) / scale)) }
        let sum = W.intercept + W.flux * z(f.flux, W.fluxCentre, W.fluxScale) + W.loudness * z(f.loudness, W.loudnessCentre, W.loudnessScale)
            + W.slower * z(f.slowerOffBeats, W.slowerCentre, W.slowerScale) + W.faster * z(f.fasterOffBeats, W.fasterCentre, W.fasterScale)
        let s = min(log2(W.fastestSpeed / 100), max(log2(W.slowestSpeed / 100), sum))
        var octaves = [detected / 2, detected, detected * 2].filter { (W.slowestTempo ... 300).contains($0) }
        if octaves.isEmpty { octaves = [detected] }
        let logits = octaves.map { bpm -> Double in
            let distance = log2(bpm / 100) - s
            return -distance * distance / (2 * W.spread * W.spread)
        }
        let top = logits.max() ?? 0
        let weights = logits.map { exp($0 - top) }
        let total = weights.reduce(0, +)
        let candidates = zip(octaves, weights).map { Candidate(bpm: $0, score: $1 / total) }
        let ranked = candidates.sorted { $0.score > $1.score }
        let margin = ranked[0].score - (ranked.count > 1 ? ranked[1].score : 0)
        return Result(bpm: ranked[0].bpm, confidence: max(0, min(1, margin)), candidates: candidates, features: f, speed: 100 * exp2(s))
    }

    // MARK: Files

    /// The longest part of a song that the octave is chosen from, from its start, as the key of a file is read.
    static let longest = 600.0

    /// The perceived tempo of the song at `url`, judged over the whole song (up to 10 minutes) from `detected`, which
    /// Essentia may have found in a shorter part of it, or which a listen or an older Analyze stored. Nil when the file
    /// can't be decoded or holds too little audio.
    ///
    /// The song is decoded straight to `analysisRate`, which costs about as much as decoding it at its own rate.
    static func estimate(file url: URL, detected: Double) async -> Result? {
        guard let audio = await audio(of: url) else { return nil }
        return estimate(mono: audio, rate: analysisRate, detected: detected)
    }

    /// Up to `longest` seconds of the file at `url` at `analysisRate`, its two channels averaged into one. The decoder's
    /// own mix to mono reads 3 dB louder than the average, and the weights were fitted on the average.
    static func audio(of url: URL) async -> [Float]? {
        let asset = AVURLAsset(url: url)
        guard let track = try? await asset.loadTracks(withMediaType: .audio).first, let reader = try? AVAssetReader(asset: asset) else { return nil }
        let format = (try? await track.load(.formatDescriptions))?.first.flatMap { CMAudioFormatDescriptionGetStreamBasicDescription($0)?.pointee }
        let channels = (format?.mChannelsPerFrame ?? 2) == 1 ? 1 : 2
        reader.timeRange = CMTimeRange(start: .zero, duration: CMTime(seconds: longest, preferredTimescale: 600))
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: false,
            AVLinearPCMIsBigEndianKey: false, AVNumberOfChannelsKey: channels, AVSampleRateKey: analysisRate,
        ])
        guard reader.canAdd(output) else { return nil }
        reader.add(output)
        guard reader.startReading() else { return nil }
        var samples: [Float] = []
        samples.reserveCapacity(Int(analysisRate * 300))
        while let buffer = output.copyNextSampleBuffer() {
            guard let block = CMSampleBufferGetDataBuffer(buffer) else { continue }
            var size = 0
            var pointer: UnsafeMutablePointer<CChar>?
            guard CMBlockBufferGetDataPointer(block, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: &size, dataPointerOut: &pointer) == noErr,
                  let pointer else { continue }
            let frames = size / 4 / channels
            pointer.withMemoryRebound(to: Float.self, capacity: frames * channels) { interleaved in
                guard channels == 2 else { return samples.append(contentsOf: UnsafeBufferPointer(start: interleaved, count: frames)) }
                let start = samples.count
                samples.append(contentsOf: repeatElement(0, count: frames))
                samples.withUnsafeMutableBufferPointer { out in
                    // Left plus right, halved.
                    vDSP_vadd(interleaved, 2, interleaved + 1, 2, out.baseAddress! + start, 1, vDSP_Length(frames))
                    var half: Float = 0.5
                    vDSP_vsmul(out.baseAddress! + start, 1, &half, out.baseAddress! + start, 1, vDSP_Length(frames))
                }
            }
        }
        guard reader.status == .completed, !samples.isEmpty else { return nil }
        return samples
    }

    // MARK: Features

    /// The analysis keeps the spectrum up to `topFrequency`: enough for the onsets of every instrument, at a quarter of
    /// the work of a 44.1 kHz analysis.
    static let analysisRate = 11025.0
    static let topFrequency = 4800.0
    /// Each frame spans the same time at every sample rate, and frames start about 86 times a second, fine enough for
    /// the off-beats of a fast song.
    static let windowSeconds = 0.0464
    static let hopSeconds = 0.0116

    static func features(mono samples: [Float], rate: Double, detected: Double) -> Features? {
        guard rate >= 2 * topFrequency else { return nil }
        let (audio, audioRate) = decimate(samples, rate: rate)
        let hop = max(1, Int((audioRate * hopSeconds).rounded()))
        guard audio.count >= Int(audioRate * windowSeconds) + hop * 64 else { return nil }
        let (flux, level) = spectralFlux(audio, rate: audioRate, hop: hop)
        guard flux.count > 64 else { return nil }
        let framesPerSecond = audioRate / Double(hop)

        // The frames that aren't silent: within 40 dB of the loud parts of the song.
        let sortedLevels = level.sorted()
        let loud = sortedLevels[min(sortedLevels.count - 1, Int(Double(sortedLevels.count) * 0.99))]
        var fluxSum = 0.0, levelSum = 0.0, active = 0
        for i in flux.indices where level[i] > loud - 40 {
            fluxSum += Double(flux[i])
            levelSum += Double(level[i])
            active += 1
        }
        guard active > 0 else { return nil }

        let period = 60 / detected * framesPerSecond
        let slower = fold(flux, period: 2 * period, framesPerSecond: framesPerSecond)
        let faster = fold(flux, period: period, framesPerSecond: framesPerSecond)
        return Features(flux: fluxSum / Double(active), loudness: levelSum / Double(active), slowerOffBeats: slower.offBeats,
                        fasterOffBeats: faster.offBeats, clarity: faster.clarity)
    }

    /// Low-pass filtered below `topFrequency` and decimated by the whole factor that keeps the rate at or above
    /// `analysisRate`.
    static func decimate(_ samples: [Float], rate: Double) -> ([Float], Double) {
        let factor = max(1, Int(rate / analysisRate))
        guard factor > 1 else { return (samples, rate) }
        // A Hann windowed sinc, cut a little above the top frequency so that the analysed bins stay flat.
        let taps = 16 * factor + 1
        let middle = Double(taps - 1) / 2
        let cutoff = min(0.45 / Double(factor), (topFrequency + 300) / rate)
        var filter = (0 ..< taps).map { n -> Float in
            let x = Double(n) - middle
            let sinc = x == 0 ? 2 * cutoff : sin(2 * .pi * cutoff * x) / (.pi * x)
            let window = 0.5 - 0.5 * cos(2 * .pi * Double(n) / Double(taps - 1))
            return Float(sinc * window)
        }
        let sum = filter.reduce(0, +)
        filter = filter.map { $0 / sum }
        let count = (samples.count - taps) / factor + 1
        guard count > 0 else { return ([], rate / Double(factor)) }
        var output = [Float](repeating: 0, count: count)
        vDSP_desamp(samples, vDSP_Stride(factor), filter, &output, vDSP_Length(count), vDSP_Length(taps))
        return (output, rate / Double(factor))
    }

    /// The mean rise of the log magnitude spectrum from 30 Hz to `topFrequency`, frame by frame, and each frame's RMS
    /// level in dBFS. Every frame spans `windowSeconds` and is zero-padded to at least twice its length, and the
    /// magnitudes are scaled so that a full-scale sine reads 1, so the flux reads the same at 44.1 and 48 kHz.
    static func spectralFlux(_ audio: [Float], rate: Double, hop: Int) -> (flux: [Float], level: [Float]) {
        let length = Int((rate * windowSeconds).rounded())
        var n = 256
        while n < 2 * length { n *= 2 }
        let half = n / 2
        let log2n = vDSP_Length(log2(Double(n)))
        guard audio.count >= length, let setup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2)) else { return ([], []) }
        defer { vDSP_destroy_fftsetup(setup) }
        var window = [Float](repeating: 0, count: length)
        vDSP_hann_window(&window, vDSP_Length(length), Int32(vDSP_HANN_NORM))
        // zrip's spectrum is twice the DFT's, so a sine of amplitude A gives A * windowSum in its bin.
        let windowSum = window.reduce(0, +)
        let scale = 1 / windowSum
        let binWidth = rate / Double(n)
        let low = max(1, Int((30 / binWidth).rounded(.up))), high = min(half - 1, Int(topFrequency / binWidth))
        let bins = high - low + 1
        let frames = (audio.count - length) / hop + 1
        var flux = [Float](repeating: 0, count: frames), level = [Float](repeating: -120, count: frames)
        var frame = [Float](repeating: 0, count: n)
        var real = [Float](repeating: 0, count: half), imaginary = [Float](repeating: 0, count: half)
        var magnitude = [Float](repeating: 0, count: half)
        var previous = [Float](repeating: 0, count: bins), current = [Float](repeating: 0, count: bins)
        var rise = [Float](repeating: 0, count: bins)
        let gain: Float = 10000
        var count = Int32(bins)
        audio.withUnsafeBufferPointer { input in
            real.withUnsafeMutableBufferPointer { re in
                imaginary.withUnsafeMutableBufferPointer { im in
                    var split = DSPSplitComplex(realp: re.baseAddress!, imagp: im.baseAddress!)
                    for t in 0 ..< frames {
                        let start = input.baseAddress! + t * hop
                        var meanSquare: Float = 0
                        vDSP_measqv(start + (length - hop) / 2, 1, &meanSquare, vDSP_Length(hop))
                        level[t] = meanSquare > 1e-12 ? 10 * log10(meanSquare) : -120
                        vDSP_vmul(start, 1, window, 1, &frame, 1, vDSP_Length(length))
                        frame.withUnsafeBufferPointer { f in
                            f.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: half) { vDSP_ctoz($0, 2, &split, 1, vDSP_Length(half)) }
                        }
                        vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
                        vDSP_zvabs(&split, 1, &magnitude, 1, vDSP_Length(half))
                        var factor = gain * scale
                        magnitude.withUnsafeBufferPointer { vDSP_vsmul($0.baseAddress! + low, 1, &factor, &current, 1, vDSP_Length(bins)) }
                        vvlog1pf(&current, current, &count)
                        if t > 0 {
                            vDSP_vsub(previous, 1, current, 1, &rise, 1, vDSP_Length(bins))
                            var zero: Float = 0
                            vDSP_vthres(rise, 1, &zero, &rise, 1, vDSP_Length(bins))
                            var mean: Float = 0
                            vDSP_meanv(rise, 1, &mean, vDSP_Length(bins))
                            flux[t] = mean
                        }
                        swap(&previous, &current)
                    }
                }
            }
        }
        return (flux, level)
    }

    /// Folds `envelope` on `period` frames in windows of a few seconds. In each window, the period that gives the
    /// sharpest profile within 3% wins, which follows a tempo that drifts. Gives the in-between position against the
    /// strongest one, and how far the strongest stands out of the mean, both weighted by each window's onsets.
    static func fold(_ envelope: [Float], period: Double, framesPerSecond: Double) -> (offBeats: Double, clarity: Double) {
        let length = max(Int(8 * framesPerSecond), Int(4 * period))
        let step = max(1, length / 2)
        var offSum = 0.0, claritySum = 0.0, weightSum = 0.0
        var start = 0
        while start + length <= envelope.count || (start == 0 && envelope.count > Int(2 * period)) {
            let end = min(envelope.count, start + length)
            var weight: Float = 0
            envelope.withUnsafeBufferPointer { vDSP_sve($0.baseAddress! + start, 1, &weight, vDSP_Length(end - start)) }
            if weight > 1e-6 {
                var best: (contrast: Double, profile: [Double])?
                for trial in 0 ..< 7 {
                    let p = period * (0.97 + 0.01 * Double(trial))
                    let count = max(8, Int(p.rounded()))
                    var sums = [Double](repeating: 0, count: count), hits = [Double](repeating: 0, count: count)
                    // Pointers keep this loop fast in unoptimised builds too.
                    envelope.withUnsafeBufferPointer { e in
                        sums.withUnsafeMutableBufferPointer { s in
                            hits.withUnsafeMutableBufferPointer { h in
                                let bins = Double(count)
                                var offset = 0.0
                                for i in start ..< end {
                                    let bin = Swift.min(count - 1, Int(offset.truncatingRemainder(dividingBy: p) / p * bins))
                                    s[bin] += Double(e[i])
                                    h[bin] += 1
                                    offset += 1
                                }
                            }
                        }
                    }
                    let raw = zip(sums, hits).map { $1 > 0 ? $0 / $1 : 0 }
                    let profile = raw.indices.map { (raw[($0 + count - 1) % count] + 2 * raw[$0] + raw[($0 + 1) % count]) / 4 }
                    let mean = profile.reduce(0, +) / Double(count)
                    let contrast = (profile.max() ?? 0) - mean
                    if best == nil || contrast > best!.contrast { best = (contrast, profile) }
                }
                if let best {
                    let profile = best.profile, count = profile.count
                    let peak = profile.indices.max { profile[$0] < profile[$1] } ?? 0
                    let floor = profile.min() ?? 0
                    let mean = profile.reduce(0, +) / Double(count)
                    let on = profile[peak] - floor
                    let opposite = (peak + count / 2) % count
                    let off = max(profile[opposite], profile[(opposite + 1) % count], profile[(opposite + count - 1) % count]) - floor
                    if on > 1e-9, mean > 1e-9 {
                        offSum += off / on * Double(weight)
                        claritySum += best.contrast / mean * Double(weight)
                        weightSum += Double(weight)
                    }
                }
            }
            if end >= envelope.count { break }
            start += step
        }
        guard weightSum > 0 else { return (1, 0) }
        return (offSum / weightSum, claritySum / weightSum)
    }
}

/// Two made-up songs whose felt tempo is plain, each passed with the octave that a beat tracker gets wrong.
enum PerceivedTempoSelfTest {
    static func run(report: (Bool, String) -> Void) {
        let rate = 44100.0
        let ballad = ballad(rate: rate)
        let dance = dance(rate: rate)
        let cases: [(name: String, audio: [Float], detected: Double, want: Double)] = [
            ("ballad, beat at 60, read as 120", ballad, 120, 60),
            ("ballad, beat at 60, read as 60 ", ballad, 60, 60),
            ("dance, beat at 128, read as 64 ", dance, 64, 128),
            ("dance, beat at 128, read as 128", dance, 128, 128),
            ("ballad, beat at 60, read as 240", ballad, 240, 60),
        ]
        for test in cases {
            let started = Date()
            let found = PerceivedTempo.estimate(mono: test.audio, rate: rate, detected: test.detected)
            report(abs((found?.bpm ?? 0) / test.want - 1) < 0.04,
                   String(format: "perceived tempo  %@: %.1f BPM at confidence %.2f, in %.2fs", test.name, found?.bpm ?? 0, found?.confidence ?? 0,
                          Date().timeIntervalSince(started)))
        }
        // A loud modern ballad counted in eighth notes: its loudness and flux are a dance song's, and only the empty
        // space between its eighths tells that it is slow.
        let loudBallad = PerceivedTempo.Features(flux: 0.267, loudness: -13.5, slowerOffBeats: 0.69, fasterOffBeats: 0.28, clarity: 0.42)
        let found = PerceivedTempo.decide(loudBallad, detected: 152.8)
        report(abs(found.bpm - 76.4) < 0.1 && found.confidence > 0.4,
               String(format: "perceived tempo  loud ballad, beat at 76, read as 153: %.1f BPM at confidence %.2f", found.bpm, found.confidence))
    }

    /// The same noise on every run.
    private struct Noise {
        var state: UInt64 = 0x9E37_79B9_7F4A_7C15
        mutating func next() -> Double {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Double(state >> 11) / Double(1 << 53) * 2 - 1
        }
    }

    /// A quiet chord on a pad that swells and changes every 4 seconds, a soft kick every second and a hi-hat every
    /// other second.
    static func ballad(rate: Double, seconds: Double = 40) -> [Float] {
        var out = [Float](repeating: 0, count: Int(seconds * rate))
        let chords: [[Double]] = [[220, 277.2, 329.6], [196, 246.9, 293.7], [174.6, 220, 261.6], [196, 246.9, 329.6]]
        for i in out.indices {
            let t = Double(i) / rate
            let chord = chords[Int(t / 4) % chords.count]
            let swell = 0.5 + 0.5 * sin(.pi * (t.truncatingRemainder(dividingBy: 4) / 4))
            out[i] = Float(0.03 * swell * chord.reduce(0) { $0 + sin(2 * .pi * $1 * t) })
        }
        var noise = Noise()
        for beat in 0 ..< Int(seconds) {
            let start = Int(Double(beat) * rate)
            for i in 0 ..< Int(0.25 * rate) where start + i < out.count {
                let t = Double(i) / rate
                var sample = 0.25 * sin(2 * .pi * (50 + 40 * exp(-t * 30)) * t) * exp(-t * 10)
                if beat % 2 == 1 { sample += 0.04 * noise.next() * exp(-t * 80) }
                out[start + i] += Float(sample)
            }
        }
        return out
    }

    /// A loud kick on every beat at 128 BPM, a clap on 2 and 4, an open hi-hat between the kicks, a closed one on every
    /// sixteenth, and a bass line on the eighths.
    static func dance(rate: Double, seconds: Double = 40) -> [Float] {
        var out = [Float](repeating: 0, count: Int(seconds * rate))
        var noise = Noise()
        let sixteenth = 60 / 128.0 / 4
        for step in 0 ..< Int(seconds / sixteenth) {
            let start = Int(Double(step) * sixteenth * rate)
            let bass = [55.0, 55, 65.4, 73.4][(step / 16) % 4]
            for i in 0 ..< Int(0.2 * rate) where start + i < out.count {
                let t = Double(i) / rate
                var sample = 0.12 * noise.next() * exp(-t * 150)
                if step % 4 == 0 { sample += 0.9 * sin(2 * .pi * (45 + 90 * exp(-t * 35)) * t) * exp(-t * 14) }
                if step % 8 == 4 { sample += 0.45 * noise.next() * exp(-t * 22) }
                if step % 4 == 2 { sample += 0.25 * noise.next() * exp(-t * 30) }
                if step % 2 == 0, t < sixteenth * 2 { sample += 0.3 * sin(2 * .pi * bass * t) * exp(-t * 6) }
                out[start + i] += Float(sample)
            }
        }
        return out
    }
}
