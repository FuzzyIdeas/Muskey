import Accelerate
import AVFoundation
import CoreML
import os

private let log = Logger(subsystem: LOG_SUBSYSTEM, category: "Sound")

/// Measures how much of a song each instrument has with the separation model, without separating the song: a dozen short
/// pieces from the whole song are joined into a few windows, and the model separates those. A window of one place says
/// little about a song, whose instruments come and go, and the model takes as long for a window of three places.
final class StemSampler: @unchecked Sendable {
    /// Windows of the model, and the pieces that each one holds.
    static let windows = 4, pieces = 3
    /// The parts of a window that count on their own, about half a second each.
    private static let blocks = 9
    /// A stem this many decibels under the song isn't heard.
    private static let depth: Float = 25

    static var installed: Bool { StemModel.isInstalled(.stems) && StemModel.isInstalled(.winds) }

    /// Models of its own, which the stems that play don't wait for, and which are gone once Analyze is done.
    private let stems: StemModel, winds: StemModel

    init() throws {
        stems = try StemModel(.stems)
        winds = try StemModel(.winds)
    }

    /// The song can't be heard, now or later. A model that fails throws its own error, and the song is tried again.
    enum Failure: Error { case unreadable, silent }

    /// The amounts of the song at `url`, in the order of `SoundHeads.Amount`. `ready` runs before each window, waits while the
    /// GPU is needed for something else, and is false once the work was stopped.
    func amounts(of url: URL, ready: () -> Bool) throws -> [Float] {
        let started = Date()
        var sums = [Float](repeating: 0, count: Stem.live.count), counted = 0
        let windows = try Self.windows(of: url)
        // The parts of the song that are silent next to its loudest part have no instruments to count.
        var energies: [[[Float]]] = []
        for window in windows {
            guard ready() else { throw CancellationError() }
            energies.append(try autoreleasepool { try self.energies(of: window) })
        }
        let loudest = energies.flatMap { $0[Stem.live.count] }.max() ?? 0
        guard loudest > 0 else { throw Failure.silent }
        for window in energies {
            for block in 0 ..< Self.blocks where window[Stem.live.count][block] > loudest * 1e-4 {
                counted += 1
                for s in sums.indices {
                    let level = 10 * log10f(window[s][block] / window[Stem.live.count][block] + 1e-9)
                    sums[s] += min(max(1 + level / Self.depth, 0), 1)
                }
            }
        }
        log.info("heard the instruments of a song in \(Date().timeIntervalSince(started), format: .fixed(precision: 1)) s")
        return sums.map { $0 / Float(counted) }
    }

    /// Stereo windows at 44.1 kHz of pieces from the whole song, or from the ten minutes in the middle of a longer one, as
    /// the listen takes them. The places are always the same, so a song measures the same every time.
    private static func windows(of url: URL) throws -> [[[Float]]] {
        guard let file = try? AVAudioFile(forReading: url), file.length > 0 else { throw Failure.unreadable }
        let format = file.processingFormat, source = format.sampleRate, rate = StemModel.sampleRate
        let limit = min(Double(file.length) / source, SongListener.limit), from = (Double(file.length) / source - limit) / 2
        let count = StemModel.chunk / pieces, seconds = Double(count) / rate, fade = Int(rate / 100)
        guard limit > seconds * 2 else { throw Failure.unreadable }
        var windows = [[[Float]]](repeating: [[Float]](repeating: [Float](repeating: 0, count: StemModel.chunk), count: 2), count: Self.windows)
        let total = Self.windows * pieces
        for i in 0 ..< total {
            let start = from + min(max(limit * (Double(i) + 0.5) / Double(total) - seconds / 2, 0), limit - seconds)
            file.framePosition = AVAudioFramePosition(start * source)
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(seconds * source) + 256),
                  (try? file.read(into: buffer, frameCount: buffer.frameCapacity)) != nil, let data = buffer.floatChannelData, buffer.frameLength > 0
            else { throw Failure.unreadable }
            // The first pieces of the windows come first, so each window has pieces from the start, the middle and the end.
            let window = i % Self.windows, at = i / Self.windows * count
            for channel in 0 ..< 2 {
                let samples = Array(UnsafeBufferPointer(start: data[min(channel, Int(format.channelCount) - 1)], count: Int(buffer.frameLength)))
                let piece = SongListener.resample(samples, from: source, to: rate).prefix(count)
                // Each piece fades in and out in 10 ms, since a hard cut sounds like a drum.
                for (k, sample) in piece.enumerated() { windows[window][channel][at + k] = sample * min(1, Float(min(k, piece.count - 1 - k)) / Float(fade)) }
            }
        }
        return windows
    }

    /// The energy of every stem and then of the song in each block of a window. It is added up from the spectrum, so no stem is
    /// turned back into sound.
    private func energies(of window: [[Float]]) throws -> [[Float]] {
        let frames = StemModel.frames, bins = Spectrogram.bins, width = bins * 4, mix = Stem.live.count
        var found = [[Float]](repeating: [Float](repeating: 0, count: Self.blocks), count: mix + 1)
        guard window.contains(where: { vDSP.maximumMagnitude($0) > 1e-5 }) else { return found }
        let spectra = stems.spectra(of: window)
        let split = try stems.masks(of: spectra), wind = try winds.masks(of: spectra)
        guard split.shape[1].intValue == 6, wind.shape[1].intValue == 2, split.strides[3] == 1, wind.strides[3] == 1 else { throw StemError.noOutput }
        let step = split.strides.map(\.intValue), windStep = wind.strides.map(\.intValue)
        var power = [Float](repeating: 0, count: bins * 2), squares = [Float](repeating: 0, count: width), pairs = power
        var blown = squares, mask = squares
        try split.withUnsafeBufferPointer(ofType: Float.self) { split in
            try wind.withUnsafeBufferPointer(ofType: Float.self) { wind in
                guard let split = split.baseAddress, let wind = wind.baseAddress else { throw StemError.noOutput }
                for frame in 0 ..< frames {
                    let block = min(frame * Self.blocks / frames, Self.blocks - 1)
                    for (c, spectrum) in spectra.enumerated() {
                        for bin in 0 ..< bins {
                            let real = spectrum.real[frame * bins + bin], imaginary = spectrum.imaginary[frame * bins + bin]
                            power[bin * 2 + c] = real * real + imaginary * imaginary
                        }
                    }
                    found[mix][block] += vDSP.sum(power)
                    // The woodwinds and the brass play as one stem, which is taken out of Other.
                    vDSP_vadd(wind + frame * windStep[2], 1, wind + windStep[1] + frame * windStep[2], 1, &blown, 1, vDSP_Length(width))
                    for stem in Stem.live {
                        let row = split + min(stem.rawValue, 5) * step[1] + frame * step[2]
                        switch stem {
                        case .winds: vDSP.square(blown, result: &squares)
                        case .other:
                            vDSP_vsub(blown, 1, row, 1, &mask, 1, vDSP_Length(width))
                            vDSP.square(mask, result: &squares)
                        default: vDSP_vsq(row, 1, &squares, 1, vDSP_Length(width))
                        }
                        // The real and the imaginary part of each bin lie beside each other.
                        squares.withUnsafeBufferPointer { vDSP_vadd($0.baseAddress!, 2, $0.baseAddress! + 1, 2, &pairs, 1, vDSP_Length(bins * 2)) }
                        found[stem.rawValue][block] += vDSP.dot(pairs, power)
                    }
                }
            }
        }
        return found
    }
}

/// The sampler of an Analyze, off the main thread and one song at a time. It loads the models with its first song.
actor InstrumentEar {
    private var sampler: StemSampler?
    /// Something else needs the GPU now, such as the stems of the song that plays.
    private let busy: @Sendable () -> Bool

    init(busy: @escaping @Sendable () -> Bool) { self.busy = busy }

    func amounts(of url: URL) async throws -> [Float] {
        let sampler = try sampler ?? StemSampler()
        self.sampler = sampler
        let work = Task.detached(priority: .utility) { [busy] in
            try sampler.amounts(of: url) {
                while busy(), !Task.isCancelled { Thread.sleep(forTimeInterval: 0.5) }
                return !Task.isCancelled
            }
        }
        // Stop ends the work also while it waits for the song that plays.
        return try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
    }
}
