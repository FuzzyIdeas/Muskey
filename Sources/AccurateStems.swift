import Accelerate
import AVFoundation
import CoreML
import Foundation
import os

private let log = Logger(subsystem: LOG_SUBSYSTEM, category: "AccurateStems")

/// DeFormer-S, the model of the accurate separation: twelve stems from a window of 4 seconds, many times slower than
/// the live stems, so a song is separated once on request and its stems are kept in the cache.
///
/// The Core ML model holds only the network. It takes the spectrogram of a window and gives back the spectrograms of
/// the twelve stems, and the STFT, the inverse STFT and the overlap-add of the windows happen here, the way DeFormer's
/// `Separator` does them: a rectangular window of 4096 samples every 1024, normalised by √4096, and the windows of
/// the song weighted by a Hann window that never goes under 0.01.
final class AccurateModel {
    static let file = "DeFormerS"
    static let sampleRate = 44100.0
    /// The samples of a window, 4 seconds.
    static let window = 176_400
    static let size = 4096
    static let hop = 1024
    static let bins = size / 2 + 1
    static let frames = 174
    /// The zeros added after a window, so that it makes the 174 frames that the model takes.
    static let tail = 752
    /// The share of each window that the next one covers again.
    static let overlap = 0.25

    /// The stems of the model in its order.
    static let order: [Stem] = [.drums, .bass, .vocals, .piano, .acousticGuitar, .electricGuitar, .winds, .mallets, .keys, .sitar, .effects, .strings]

    static var url: URL { StemModel.folder.appending(path: "\(file).mlmodelc") }
    static var installed: Bool { FileManager.default.fileExists(atPath: url.appending(path: "coremldata.bin").path) }

    /// The date of the installed model, which the name of a song's accurate stems includes, so that a new model makes
    /// them again.
    static var stamp: String {
        let changed = (try? FileManager.default.attributesOfItem(atPath: url.appending(path: "coremldata.bin").path))?[.modificationDate] as? Date
        return "\(file)@\(changed?.timeIntervalSince1970 ?? 0)"
    }

    private let model: MLModel
    private let dsp = AccurateDSP()

    init(url: URL = AccurateModel.url) throws {
        guard FileManager.default.fileExists(atPath: url.path) else { throw SaveError(message: "The accurate separation model is not installed") }
        let configuration = MLModelConfiguration()
        // The Neural Engine's compiler doesn't finish with this model in any reasonable time.
        configuration.computeUnits = .cpuAndGPU
        model = try MLModel(contentsOf: url, configuration: configuration)
    }

    /// The stems of one window of `window` samples of each channel, as [stem in `order`][channel][sample].
    func separate(_ left: UnsafePointer<Float>, _ right: UnsafePointer<Float>) throws -> [[[Float]]] {
        let spec = try MLMultiArray(shape: [1, 4, NSNumber(value: Self.bins), NSNumber(value: Self.frames)], dataType: .float32)
        let pointer = spec.dataPointer.assumingMemoryBound(to: Float.self)
        let strides = spec.strides.map(\.intValue)
        for (c, channel) in [left, right].enumerated() {
            dsp.spectrogram(channel, into: pointer + c * 2 * strides[1], imaginaryOffset: strides[1], binStride: strides[2], frameStride: strides[3])
        }
        let output = try model.prediction(from: MLDictionaryFeatureProvider(dictionary: ["spec": MLFeatureValue(multiArray: spec)]))
        guard let stems = output.featureValue(for: "stems")?.multiArrayValue, stems.shape.count == 4, stems.shape[0].intValue == Self.order.count else {
            throw SaveError(message: "The accurate separation model gave nothing back")
        }
        let s = stems.strides.map(\.intValue)
        return try stems.withUnsafeBufferPointer(ofType: Float.self) { buffer in
            try Self.order.indices.map { k in
                try (0 ..< 2).map { c in
                    let base = buffer.baseAddress! + k * s[0] + c * 2 * s[1]
                    let wave = dsp.signal(real: base, imaginary: base + s[1], binStride: s[2], frameStride: s[3])
                    // Masks that aren't numbers, which a GPU can give back, would write noise over the whole song.
                    guard wave.allSatisfy(\.isFinite) else { throw SaveError(message: "The accurate separation model gave back noise") }
                    return wave
                }
            }
        }
    }
}

/// The STFT and the inverse STFT around the accurate model, which `--accurate-dsp-check` compares with DeFormer's.
final class AccurateDSP {
    private let forward = vDSP_DFT_zop_CreateSetup(nil, vDSP_Length(AccurateModel.size), .FORWARD)!
    private let inverse = vDSP_DFT_zop_CreateSetup(nil, vDSP_Length(AccurateModel.size), .INVERSE)!

    deinit {
        vDSP_DFT_DestroySetup(forward)
        vDSP_DFT_DestroySetup(inverse)
    }

    /// The window padded with `tail` zeros and reflected by half a frame on each side, cut into 174 frames with no
    /// window function, each one's bins scaled by 1/√4096, written to the real and the imaginary planes of the input.
    func spectrogram(_ signal: UnsafePointer<Float>, into real: UnsafeMutablePointer<Float>, imaginaryOffset: Int, binStride: Int, frameStride: Int) {
        let n = AccurateModel.size, half = n / 2, count = AccurateModel.window + AccurateModel.tail
        var padded = [Float](repeating: 0, count: count + n)
        padded.withUnsafeMutableBufferPointer { p in
            (p.baseAddress! + half).update(from: signal, count: AccurateModel.window)
            // Reflected without repeating the edge sample, as numpy's and torch's `reflect` do. The end reflects the
            // zeros of the tail.
            for i in 0 ..< half {
                p[half - 1 - i] = signal[i + 1]
                p[half + count + i] = p[half + count - 2 - i]
            }
        }
        var inReal = [Float](repeating: 0, count: n), inImaginary = [Float](repeating: 0, count: n)
        var outReal = [Float](repeating: 0, count: n), outImaginary = [Float](repeating: 0, count: n)
        var scale = 1 / Float(n).squareRoot()
        for frame in 0 ..< AccurateModel.frames {
            padded.withUnsafeBufferPointer { source in
                inReal.withUnsafeMutableBufferPointer { $0.baseAddress!.update(from: source.baseAddress! + frame * AccurateModel.hop, count: n) }
            }
            vDSP_DFT_Execute(forward, inReal, inImaginary, &outReal, &outImaginary)
            vDSP_vsmul(outReal, 1, &scale, &outReal, 1, vDSP_Length(AccurateModel.bins))
            vDSP_vsmul(outImaginary, 1, &scale, &outImaginary, 1, vDSP_Length(AccurateModel.bins))
            let target = real + frame * frameStride
            for f in 0 ..< AccurateModel.bins {
                target[f * binStride] = outReal[f]
                target[imaginaryOffset + f * binStride] = outImaginary[f]
            }
        }
    }

    /// The samples of the window back from a stem's bins: each frame's full spectrum from its 2049 bins, an inverse
    /// DFT, the frames added up 1024 apart and divided by how many covered each sample, and the half frame of the
    /// centring cut off. The √4096 of the normalisation and the 1/4096 of the inverse DFT make 1/64.
    func signal(real: UnsafePointer<Float>, imaginary: UnsafePointer<Float>, binStride: Int, frameStride: Int) -> [Float] {
        let n = AccurateModel.size, total = n + AccurateModel.hop * (AccurateModel.frames - 1)
        var sum = [Float](repeating: 0, count: total)
        var inReal = [Float](repeating: 0, count: n), inImaginary = [Float](repeating: 0, count: n)
        var outReal = [Float](repeating: 0, count: n), outImaginary = [Float](repeating: 0, count: n)
        for frame in 0 ..< AccurateModel.frames {
            let r = real + frame * frameStride, i = imaginary + frame * frameStride
            for f in 0 ..< AccurateModel.bins {
                inReal[f] = r[f * binStride]
                inImaginary[f] = i[f * binStride]
            }
            // The bins above Nyquist mirror the ones under it, conjugated, so the inverse is real.
            for f in 1 ..< n / 2 {
                inReal[n - f] = inReal[f]
                inImaginary[n - f] = -inImaginary[f]
            }
            inImaginary[0] = 0
            inImaginary[n / 2] = 0
            vDSP_DFT_Execute(inverse, inReal, inImaginary, &outReal, &outImaginary)
            sum.withUnsafeMutableBufferPointer { s in
                vDSP_vadd(s.baseAddress! + frame * AccurateModel.hop, 1, outReal, 1, s.baseAddress! + frame * AccurateModel.hop, 1, vDSP_Length(n))
            }
        }
        let start = n / 2
        var out = [Float](repeating: 0, count: AccurateModel.window)
        for j in 0 ..< AccurateModel.window {
            let at = start + j
            // Frames that cover the sample: 4 in the middle, fewer at the ends.
            let first = at < n ? 0 : (at - n) / AccurateModel.hop + 1, last = min(AccurateModel.frames - 1, at / AccurateModel.hop)
            out[j] = sum[at] / Float(max(1, last - first + 1)) / 64
        }
        return out
    }
}

/// Separates the whole song that Muskey Player plays with the accurate model, in the background and once: the stems go
/// to the cache, which `StemsCache.open(for:)` gives before the live stems from then on. One song at a time. Main
/// thread only, apart from the separation itself.
final class AccurateSeparation {
    static let shared = AccurateSeparation()

    /// The song separated now, and the part done, from 0 to 1.
    private(set) var path: String?
    /// The song separated last, which Retry separates again.
    private(set) var lastPath: String?
    private(set) var fraction = 0.0
    var progress: (Double) -> Void = { _ in }
    /// The song at the path has its accurate stems, or they couldn't be made: with the error, or nil once stopped.
    var onDone: (String, Error?) -> Void = { _, _ in }
    /// The live stems play from the separation of the song as it plays, which takes the GPU first: any thread.
    var live: () -> Bool = { false }
    private var job: Job?

    private final class Job: @unchecked Sendable {
        private let lock = NSLock()
        private var stopped = false
        var cancelled: Bool { lock.withLock { stopped } }
        func cancel() { lock.withLock { stopped = true } }
    }

    var running: Bool { job != nil }

    func start(_ path: String) {
        guard job == nil else { return }
        let job = Job()
        self.job = job
        self.path = path
        lastPath = path
        fraction = 0
        let live = self.live
        log.notice("accurate stems: separating \(path, privacy: .public)")
        DispatchQueue.global(qos: .utility).async { [weak self] in
            var failure: Error?
            let started = Date()
            do {
                guard let url = StemsCache.accurateURL(for: path) else { throw SaveError(message: "The song can't be read") }
                try Self.build(path, to: url, live: live, going: { !job.cancelled }) { part in
                    DispatchQueue.main.async {
                        guard let self, self.job === job else { return }
                        self.fraction = part
                        self.progress(part)
                    }
                }
                StemsCache.trimAccurate(keeping: url)
                log.notice("accurate stems: done in \(String(format: "%.0f", Date().timeIntervalSince(started)), privacy: .public) s")
            } catch is CancellationError {
                failure = CancellationError()
                log.notice("accurate stems: stopped")
            } catch {
                failure = error
                log.error("accurate stems: failed: \(error.localizedDescription, privacy: .public)")
            }
            DispatchQueue.main.async {
                guard let self, self.job === job else { return }
                self.job = nil
                self.path = nil
                self.onDone(path, failure)
            }
        }
    }

    func cancel() {
        job?.cancel()
    }

    /// Reads the song a window at a time at 44 100 Hz, separates each window, and adds up the windows weighted by a
    /// Hann window that never goes under 0.01, divided by the weights that covered each sample. The samples before the
    /// next window's start are final, so they go to the file as soon as each window is done, with Other as what the
    /// twelve stems leave out of the song. Waits between windows while `live` is true.
    static func build(_ path: String, to url: URL, live: () -> Bool, going: () -> Bool, progress: (Double) -> Void) throws {
        let model = try AccurateModel(url: TestFlags.value("--accurate-model").map { URL(fileURLWithPath: $0) } ?? AccurateModel.url)
        let reader = try SongFileReader(URL(fileURLWithPath: path), rate: AccurateModel.sampleRate)
        let n = reader.frames
        guard n > 0 else { throw SaveError(message: "The song is empty") }
        let size = AccurateModel.window, padded = max(n, size)
        let hop = max(1, Int((Double(size) * (1 - AccurateModel.overlap)).rounded()))
        var starts = Array(stride(from: 0, through: padded - size, by: hop))
        if let last = starts.last, last + size < padded { starts.append(padded - size) }

        let stems = Stem.accurate
        let out = try StemsCacheFile(url: url, frames: n, stems: stems)
        let weight = (0 ..< size).map { max(0.01, 0.5 - 0.5 * cos(2 * Float.pi * Float($0) / Float(size))) }
        // The song from `inputStart` on, and the weighted stems and weights from `flushed` on, in the model's order.
        var input: [[Float]] = [[], []], inputStart = 0, ended = false
        var sums = Array(repeating: Array(repeating: [Float](), count: 2), count: AccurateModel.order.count)
        var norm = [Float](), flushed = 0
        let levels = LevelCounter(stems: stems)
        let slot = AccurateModel.order.map { stems.firstIndex(of: $0)! }
        let other = stems.firstIndex(of: .other)!

        func read(through end: Int) throws {
            while inputStart + input[0].count < end {
                guard !ended, let block = try reader.read() else {
                    ended = true
                    let missing = end - inputStart - input[0].count
                    input[0] += [Float](repeating: 0, count: missing)
                    input[1] += [Float](repeating: 0, count: missing)
                    return
                }
                input[0] += block[0]
                input[1] += block[1]
            }
        }

        /// Writes the final samples up to `end`, and the song under them, then lets them go.
        func flush(to end: Int) throws {
            let count = min(end, n) - flushed
            guard count > 0 else { return }
            var block = Array(repeating: Array(repeating: [Float](repeating: 0, count: count), count: 2), count: stems.count)
            var divisor = Array(norm[0 ..< count])
            var least: Float = 1e-8
            vDSP_vthr(divisor, 1, &least, &divisor, 1, vDSP_Length(count))
            let mix = (0 ..< 2).map { c in Array(input[c][(flushed - inputStart) ..< (flushed - inputStart + count)]) }
            for c in 0 ..< 2 {
                var rest = mix[c]
                for k in AccurateModel.order.indices {
                    let samples = vDSP.divide(sums[k][c][0 ..< count], divisor)
                    vDSP.subtract(rest, samples, result: &rest)
                    block[slot[k]][c] = samples
                }
                block[other][c] = rest
            }
            levels.add(block, mix: mix)
            try out.write(block, at: flushed)
            for k in sums.indices { for c in 0 ..< 2 { sums[k][c].removeFirst(count) } }
            norm.removeFirst(count)
            flushed += count
        }

        do {
            for (w, start) in starts.enumerated() {
                guard going() else { throw CancellationError() }
                // The live stems keep the GPU while they separate a song as it plays.
                while live() {
                    guard going() else { throw CancellationError() }
                    Thread.sleep(forTimeInterval: 0.5)
                }
                try read(through: start + size)
                // The song before this window is in the file, and isn't read again.
                let drop = min(input[0].count, max(0, min(start, flushed) - inputStart))
                if drop > 0 {
                    input[0].removeFirst(drop)
                    input[1].removeFirst(drop)
                    inputStart += drop
                }
                let at = start - inputStart
                let window = try input[0].withUnsafeBufferPointer { l in
                    try input[1].withUnsafeBufferPointer { r in try model.separate(l.baseAddress! + at, r.baseAddress! + at) }
                }
                // The sums reach the end of this window.
                let reach = start + size - flushed
                if norm.count < reach {
                    let more = reach - norm.count
                    norm += [Float](repeating: 0, count: more)
                    for k in sums.indices { for c in 0 ..< 2 { sums[k][c] += [Float](repeating: 0, count: more) } }
                }
                let offset = start - flushed
                for k in window.indices {
                    for c in 0 ..< 2 {
                        sums[k][c].withUnsafeMutableBufferPointer { s in
                            vDSP_vma(window[k][c], 1, weight, 1, s.baseAddress! + offset, 1, s.baseAddress! + offset, 1, vDSP_Length(size))
                        }
                    }
                }
                norm.withUnsafeMutableBufferPointer { s in
                    vDSP_vadd(s.baseAddress! + offset, 1, weight, 1, s.baseAddress! + offset, 1, vDSP_Length(size))
                }
                try flush(to: w + 1 < starts.count ? starts[w + 1] : padded)
                progress(Double(w + 1) / Double(starts.count))
            }
            let (loudness, audible) = levels.result()
            try out.writeLevels(loudness, audible: audible)
            try out.finish()
        } catch {
            out.discard()
            throw error
        }
    }
}

/// How loud each stem is over the whole song next to the song, and for how many seconds it is within 20 dB of it, a
/// second at a time. A stem that the model fills with a little of the others stays more than 20 dB under the song
/// nearly everywhere, so the seconds tell an instrument that plays from one that only leaks.
private final class LevelCounter {
    private let stems: [Stem]
    private var energy: [Double], mixEnergy = 0.0
    private var second: [Double], mixSecond = 0.0, filled = 0
    private var audible: [Double]
    private let length = Int(AccurateModel.sampleRate)

    init(stems: [Stem]) {
        self.stems = stems
        energy = Array(repeating: 0, count: stems.count)
        second = energy
        audible = energy
    }

    /// A block of the song: each stem's channels in `stems` order, and the song's channels.
    func add(_ block: [[[Float]]], mix: [[Float]]) {
        var i = 0
        let count = mix[0].count
        while i < count {
            let n = min(count - i, length - filled)
            for c in 0 ..< 2 {
                let m = Double(vDSP.sumOfSquares(mix[c][i ..< i + n]))
                mixEnergy += m
                mixSecond += m
                for s in stems.indices {
                    let e = Double(vDSP.sumOfSquares(block[s][c][i ..< i + n]))
                    energy[s] += e
                    second[s] += e
                }
            }
            filled += n
            i += n
            if filled == length { close() }
        }
    }

    private func close() {
        // A second that is nearly silent in the song counts for no stem.
        if mixSecond > Double(length * 2) * 1e-6 {
            for s in stems.indices where second[s] > mixSecond * 0.01 { audible[s] += 1 }
        }
        mixSecond = 0
        second = Array(repeating: 0, count: stems.count)
        filled = 0
    }

    func result() -> ([Stem: Float], [Stem: Float]) {
        var levels: [Stem: Float] = [:], seconds: [Stem: Float] = [:]
        for (s, stem) in stems.enumerated() {
            levels[stem] = mixEnergy > 0 && energy[s] > 0 ? Float(10 * log10(energy[s] / mixEnergy)) : -120
            seconds[stem] = Float(audible[s])
        }
        return (levels, seconds)
    }
}

/// `--accurate-stems PATH` separates a song with the accurate model into its cache the way Run More Accurate Stem
/// Separation does, prints how long each window took and the level of each stem, writes the stems as WAVs to the folder
/// that `--accurate-out` names, and quits.
enum AccurateStemsTest {
    static func run(_ path: String) {
        DispatchQueue.global().async {
            do {
                guard let url = StemsCache.accurateURL(for: path) else { throw SaveError(message: "The song can't be read") }
                let started = Date()
                var last = -1
                try AccurateSeparation.build(path, to: url, live: { false }, going: { true }) { part in
                    let percent = Int(part * 100)
                    guard percent != last else { return }
                    last = percent
                    print(String(format: "%d%% after %.0f s", percent, Date().timeIntervalSince(started)))
                }
                print(String(format: "separated in %.1f s", Date().timeIntervalSince(started)))
                let cache = try StemsCache(url: url)
                for stem in cache.held {
                    print(String(format: "%@: %.1f dB under the song, audible for %.0f s", stem.name, -(cache.levels[stem] ?? -120), cache.audible[stem] ?? 0))
                }
                print("shown: \(AppDelegate.audibleStems(cache).map(\.name).joined(separator: ", "))")
                if let folder = TestFlags.value("--accurate-out") {
                    try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
                    for stem in cache.held {
                        var samples = [Float](repeating: 0, count: cache.frames * 2)
                        samples.withUnsafeMutableBufferPointer { cache.copy([stem.rawValue * 2, stem.rawValue * 2 + 1], from: 0, count: cache.frames, into: $0.baseAddress!) }
                        try writeWAV(samples, frames: cache.frames, to: URL(fileURLWithPath: folder).appending(path: "\(stem.name.lowercased()).wav"))
                    }
                }
                exit(0)
            } catch {
                print("accurate stems failed: \(error)")
                exit(1)
            }
        }
    }

    /// Two planes, left then right, as a 32-bit float WAV at 44 100 Hz.
    private static func writeWAV(_ planes: [Float], frames: Int, to url: URL) throws {
        guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: AccurateModel.sampleRate, channels: 2, interleaved: false),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames))
        else { throw SaveError(message: "The stems can't be written") }
        buffer.frameLength = AVAudioFrameCount(frames)
        planes.withUnsafeBufferPointer { p in
            buffer.floatChannelData![0].update(from: p.baseAddress!, count: frames)
            buffer.floatChannelData![1].update(from: p.baseAddress! + frames, count: frames)
        }
        let file = try AVAudioFile(forWriting: url, settings: format.settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        try file.write(from: buffer)
    }
}

/// `--accurate-dsp-check DIR` compares the STFT and the inverse STFT with DeFormer's, on one window that DIR holds as
/// raw floats: `wav_in.bin` [2, 176400], `spec_in.bin` [1, 4, 2049, 174], `spec_out.bin` [12, 4, 2049, 174] and
/// `wav_out.bin` [12, 2, 176400]. Prints how far under each reference the difference is, and quits.
enum AccurateDSPCheck {
    static func run(_ folder: String) {
        func load(_ name: String) -> [Float] {
            let data = (try? Data(contentsOf: URL(fileURLWithPath: folder).appending(path: name))) ?? Data()
            return data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        }
        func snr(_ a: [Float], _ b: [Float]) -> Double {
            let error = zip(a, b).reduce(0.0) { $0 + Double(($1.0 - $1.1) * ($1.0 - $1.1)) }
            let power = b.reduce(0.0) { $0 + Double($1 * $1) }
            return 10 * log10(power / max(error, 1e-30))
        }
        let dsp = AccurateDSP()
        let n = AccurateModel.window, bins = AccurateModel.bins, frames = AccurateModel.frames
        let wavIn = load("wav_in.bin"), specIn = load("spec_in.bin"), specOut = load("spec_out.bin"), wavOut = load("wav_out.bin")
        guard wavIn.count == 2 * n, specIn.count == 4 * bins * frames, specOut.count == 12 * 4 * bins * frames, wavOut.count == 12 * 2 * n else {
            print("wrong sizes: \(wavIn.count) \(specIn.count) \(specOut.count) \(wavOut.count)")
            exit(1)
        }
        var spec = [Float](repeating: 0, count: 4 * bins * frames)
        spec.withUnsafeMutableBufferPointer { out in
            wavIn.withUnsafeBufferPointer { input in
                for c in 0 ..< 2 {
                    dsp.spectrogram(input.baseAddress! + c * n, into: out.baseAddress! + c * 2 * bins * frames, imaginaryOffset: bins * frames, binStride: frames, frameStride: 1)
                }
            }
        }
        print(String(format: "STFT: %.1f dB under the reference", snr(spec, specIn)))
        var worst = Double.infinity
        specOut.withUnsafeBufferPointer { p in
            for k in 0 ..< 12 {
                for c in 0 ..< 2 {
                    let base = p.baseAddress! + k * 4 * bins * frames + c * 2 * bins * frames
                    let wave = dsp.signal(real: base, imaginary: base + bins * frames, binStride: frames, frameStride: 1)
                    let reference = Array(wavOut[(k * 2 + c) * n ..< (k * 2 + c + 1) * n])
                    worst = min(worst, snr(wave, reference))
                }
            }
        }
        print(String(format: "inverse STFT: %.1f dB under the reference at worst", worst))
        exit(0)
    }
}
