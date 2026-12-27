import Accelerate
import AVFoundation
import CoreML
import SoundAnalysis
import os

private let log = Logger(subsystem: "com.lowtechguys.Muskey", category: "Sound")

/// Listens to a song's file and measures how it sounds (`SongSound`): PupuJEPA Small for the fingerprint, the system's
/// sound classifier for the instruments and the voices, and Essentia for the beat and the brightness. The model is
/// PupuJEPA's teacher encoder (spellbrush/PupuJEPA, MIT), converted by `Scripts/traits-model/convert.py`.
enum SongListener {
    static let rate = 44100.0
    /// Of a longer recording, the ten minutes in its middle are measured.
    static let limit = 600.0
    /// Shorter files are jingles and samples, with too little in them to measure.
    static let shortest = 20.0

    static var folder: URL {
        #if os(iOS)
            LiveModelStore.folder.appending(path: "SongSound")
        #else
            StemModel.folder.appending(path: "SongSound")
        #endif
    }

    static var model: URL { folder.appending(path: "SongSound.mlmodelc") }
    static var installed: Bool { FileManager.default.fileExists(atPath: model.path) }

    enum Failure: Error { case unreadable, tooShort, silent, classifier, essentia, model(Error) }

    /// Measures the song at `url`, off the main thread, with its sample peak. The caller runs one at a time.
    static func listen(to url: URL) throws -> (sound: SongSound, peak: Double) {
        let started = Date()
        let song = try decode(url)
        try Task.checkCancellation()
        guard let loudness = song.meter.integrated, vDSP.maximumMagnitude(song.mono) >= 0.0005 else { throw Failure.silent }
        let features = try fingerprint(song.mono)
        try Task.checkCancellation()
        let sounds = try classify(song.mono)
        try Task.checkCancellation()
        let beat = song.mono.withUnsafeBufferPointer { ek_sound($0.baseAddress, UInt32($0.count)) }
        guard beat.found != 0 else { throw Failure.essentia }
        guard let sound = SongSound(features: features, confidences: sounds, danceability: Double(beat.danceability), onsets: Double(beat.onsetRate),
                                    brightness: Double(beat.centroid), loudness: loudness, range: song.meter.range) else { throw Failure.silent }
        log.info("measured \(Double(song.mono.count) / rate, format: .fixed(precision: 0)) s of a song in \(Date().timeIntervalSince(started), format: .fixed(precision: 1)) s")
        return (sound, Double(song.meter.peak))
    }

    // MARK: Decoding

    private static func decode(_ url: URL) throws -> (mono: [Float], meter: LoudnessMeter) {
        guard let file = try? AVAudioFile(forReading: url), file.length > 0 else { throw Failure.unreadable }
        let format = file.processingFormat, source = format.sampleRate
        let length = Double(file.length) / source
        guard length >= shortest else { throw Failure.tooShort }
        if length > limit { file.framePosition = AVAudioFramePosition((length - limit) / 2 * source) }
        let total = AVAudioFramePosition(min(length, limit) * source)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1 << 16) else { throw Failure.unreadable }
        var meter = LoudnessMeter(rate: source, channels: Int(format.channelCount))
        var mono: [Float] = []
        mono.reserveCapacity(Int(total))
        while mono.count < total {
            let wanted = AVAudioFrameCount(min(AVAudioFramePosition(buffer.frameCapacity), total - AVAudioFramePosition(mono.count)))
            guard (try? file.read(into: buffer, frameCount: wanted)) != nil, buffer.frameLength > 0, let data = buffer.floatChannelData else { break }
            meter.add(buffer)
            let count = Int(buffer.frameLength), channels = Int(format.channelCount)
            var sum = Array(UnsafeBufferPointer(start: data[0], count: count))
            for c in 1 ..< max(channels, 1) { vDSP.add(sum, UnsafeBufferPointer(start: data[c], count: count), result: &sum) }
            if channels > 1 { vDSP.multiply(1 / Float(channels), sum, result: &sum) }
            mono += sum
        }
        guard Double(mono.count) / source >= shortest else { throw Failure.unreadable }
        return (source == rate ? mono : resample(mono, from: source, to: rate), meter)
    }

    static func resample(_ samples: [Float], from source: Double, to target: Double) -> [Float] {
        guard source != target, let input = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: source, channels: 1, interleaved: false),
              let output = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: target, channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: input, to: output),
              let from = AVAudioPCMBuffer(pcmFormat: input, frameCapacity: AVAudioFrameCount(samples.count)),
              let to = AVAudioPCMBuffer(pcmFormat: output, frameCapacity: AVAudioFrameCount(Double(samples.count) * target / source) + 1024)
        else { return samples }
        converter.sampleRateConverterQuality = AVAudioQuality.max.rawValue
        from.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { from.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
        var fed = false
        var error: NSError?
        converter.convert(to: to, error: &error) { _, status in
            status.pointee = fed ? .endOfStream : .haveData
            defer { fed = true }
            return fed ? nil : from
        }
        return Array(UnsafeBufferPointer(start: to.floatChannelData![0], count: Int(to.frameLength)))
    }

    // MARK: Fingerprint

    /// The model hears three parts of 10.24 seconds, around the quarter, the middle and the three quarters of the song.
    private static func fingerprint(_ mono: [Float]) throws -> [Float] {
        let length = Double(mono.count) / rate
        var sum = [Float](repeating: 0, count: SongSound.size)
        for share in [0.25, 0.5, 0.75] {
            let start = Int(max(0, min(length * share - 5.12, length - 10.4)) * rate)
            // A little more than the window, whose last samples the resampling takes from.
            let part = Array(mono[start ..< min(mono.count, start + Int(10.4 * rate))])
            var samples = resample(part, from: rate, to: SongSpectrogram.rate)
            samples = Array(samples.prefix(SongSpectrogram.samples)) + [Float](repeating: 0, count: max(0, SongSpectrogram.samples - samples.count))
            vDSP.add(sum, try predict(SongSpectrogram.shared.log(samples)), result: &sum)
        }
        return vDSP.divide(sum, 3)
    }

    private nonisolated(unsafe) static var loaded: (network: MLModel, cpu: Bool)?
    private static let loading = NSLock()

    /// Forgets the model, whose memory a finished Analyze gives back.
    static func unload() { loading.withLock { loaded = nil } }

    private static func network(cpu: Bool) throws -> MLModel {
        try loading.withLock {
            if let loaded, loaded.cpu == cpu { return loaded.network }
            let settings = MLModelConfiguration()
            settings.computeUnits = cpu ? .cpuOnly : .cpuAndGPU
            let network = try MLModel(contentsOf: model, configuration: settings)
            loaded = (network, cpu)
            return network
        }
    }

    /// The features of one spectrogram, on the GPU, or on the CPU after the GPU refused it (`ModelCompute`).
    private static func predict(_ spectrogram: [Float]) throws -> [Float] {
        do {
            let input = try MLMultiArray(shape: [1, 1, SongSpectrogram.frames as NSNumber, SongSpectrogram.bands as NSNumber], dataType: .float32)
            input.withUnsafeMutableBufferPointer(ofType: Float.self) { pointer, _ in _ = pointer.update(from: spectrogram) }
            let features = try MLDictionaryFeatureProvider(dictionary: ["mel": input])
            let result: MLFeatureProvider
            do {
                try ModelCompute.checkGPU()
                result = try network(cpu: false).prediction(from: features)
            } catch {
                ModelCompute.movedToCPU("song sound", after: error)
                result = try network(cpu: true).prediction(from: features)
                unload()
            }
            guard let array = result.featureValue(for: "sound")?.multiArrayValue, array.count == SongSound.size else { throw Failure.essentia }
            return (0 ..< array.count).map { array[$0].floatValue }
        } catch {
            throw Failure.model(error)
        }
    }

    // MARK: Sounds

    private final class Listener: NSObject, SNResultsObserving {
        var count = 0
        var sums: [String: Double] = [:]
        var failure: Error?

        func request(_: SNRequest, didProduce result: SNResult) {
            guard let result = result as? SNClassificationResult else { return }
            count += 1
            for found in result.classifications { sums[found.identifier, default: 0] += found.confidence }
        }

        func request(_: SNRequest, didFailWithError error: Error) { failure = error }
    }

    /// The mean confidence of each sound over the song, from a window every three seconds.
    private static func classify(_ mono: [Float]) throws -> [String: Double] {
        guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false),
              let request = try? SNClassifySoundRequest(classifierIdentifier: .version1) else { throw Failure.classifier }
        request.overlapFactor = 0
        request.windowDuration = CMTime(seconds: 3, preferredTimescale: 48000)
        let analyzer = SNAudioStreamAnalyzer(format: format)
        let listener = Listener()
        do { try analyzer.add(request, withObserver: listener) } catch { throw Failure.classifier }
        let chunk = Int(rate * 3)
        for start in stride(from: 0, to: mono.count, by: chunk) {
            let count = min(chunk, mono.count - start)
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)) else { throw Failure.classifier }
            buffer.frameLength = AVAudioFrameCount(count)
            mono.withUnsafeBufferPointer { buffer.floatChannelData![0].update(from: $0.baseAddress! + start, count: count) }
            analyzer.analyze(buffer, atAudioFramePosition: AVAudioFramePosition(start))
            if listener.failure != nil { break }
        }
        analyzer.completeAnalysis()
        // iOS stops the classifier in the background, and half a song's sounds would count as the whole song's.
        guard listener.failure == nil, listener.count > 0 else { throw Failure.classifier }
        return listener.sums.mapValues { $0 / Double(listener.count) }
    }
}

/// The log-mel spectrogram that the model reads: 24 kHz, a Hann window of 1024 samples every 240, 128 mel bands up to
/// 12 kHz in Slaney's scale and with his weights, as librosa makes them, and the mean and deviation of the model's
/// training music taken out.
struct SongSpectrogram: @unchecked Sendable {
    static let rate = 24000.0
    static let samples = 245_760
    static let frames = 1024
    static let bands = 128
    private static let window = 1024, hop = 240
    private static let mean: Float = -4.089994845986366, deviation: Float = 2.0242277159094813

    static let shared = SongSpectrogram()

    private let fft = vDSP.FFT(log2n: 10, radix: .radix2, ofType: DSPSplitComplex.self)!
    private let hann = (0 ..< window).map { Float(0.5 - 0.5 * cos(2 * Double.pi * Double($0) / Double(window))) }
    /// 128 rows of 513 weights.
    private let filters = melFilters()

    func log(_ samples: [Float]) -> [Float] {
        let half = Self.window / 2, bins = half + 1, pad = (Self.window - Self.hop) / 2
        let padded = (1 ... pad).reversed().map { samples[$0] } + samples + (1 ... pad).map { samples[samples.count - 1 - $0] }
        var magnitudes = [Float](repeating: 0, count: Self.frames * bins)
        var real = [Float](repeating: 0, count: half), imaginary = real
        var frame = [Float](repeating: 0, count: Self.window)
        real.withUnsafeMutableBufferPointer { real in
            imaginary.withUnsafeMutableBufferPointer { imaginary in
                var split = DSPSplitComplex(realp: real.baseAddress!, imagp: imaginary.baseAddress!)
                for f in 0 ..< Self.frames {
                    padded.withUnsafeBufferPointer { vDSP.multiply(UnsafeBufferPointer(rebasing: $0[f * Self.hop ..< f * Self.hop + Self.window]), hann, result: &frame) }
                    frame.withUnsafeBufferPointer { samples in
                        samples.withMemoryRebound(to: DSPComplex.self) { vDSP_ctoz($0.baseAddress!, 2, &split, 1, vDSP_Length(half)) }
                    }
                    fft.forward(input: split, output: &split)
                    // The packed first value holds the first and the last bin, and every value is twice as large.
                    let first = split.realp[0] / 2, last = split.imagp[0] / 2
                    magnitudes[f * bins] = sqrtf(first * first + 1e-9)
                    magnitudes[f * bins + half] = sqrtf(last * last + 1e-9)
                    for k in 1 ..< half {
                        let a = split.realp[k] / 2, b = split.imagp[k] / 2
                        magnitudes[f * bins + k] = sqrtf(a * a + b * b + 1e-9)
                    }
                }
            }
        }
        // frames × bins by bins × bands.
        var mel = [Float](repeating: 0, count: Self.frames * Self.bands)
        vDSP_mmul(magnitudes, 1, filters, 1, &mel, 1, vDSP_Length(Self.frames), vDSP_Length(Self.bands), vDSP_Length(bins))
        return mel.map { (logf(max($0, 1e-5)) - Self.mean) / Self.deviation }
    }

    /// The weights of each band, in columns: bin by bin, the 128 bands.
    private static func melFilters() -> [Float] {
        func mel(_ hertz: Double) -> Double { hertz < 1000 ? hertz * 3 / 200 : 15 + Foundation.log(hertz / 1000) / (Foundation.log(6.4) / 27) }
        func hertz(_ mel: Double) -> Double { mel < 15 ? mel * 200 / 3 : 1000 * exp((mel - 15) * Foundation.log(6.4) / 27) }
        let bins = window / 2 + 1, top = mel(rate / 2)
        let edges = (0 ..< bands + 2).map { hertz(top * Double($0) / Double(bands + 1)) }
        var weights = [Float](repeating: 0, count: bins * bands)
        for bin in 0 ..< bins {
            let frequency = Double(bin) * rate / Double(window)
            for band in 0 ..< bands {
                let low = edges[band], middle = edges[band + 1], high = edges[band + 2]
                let weight = min((frequency - low) / (middle - low), (high - frequency) / (high - middle))
                if weight > 0 { weights[bin * bands + band] = Float(weight * 2 / (high - low)) }
            }
        }
        return weights
    }
}
