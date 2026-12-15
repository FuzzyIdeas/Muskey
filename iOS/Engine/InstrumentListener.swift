import Accelerate
import AVFoundation
import Foundation
import os

private let log = Logger(subsystem: "com.lowtechguys.Muskey", category: "Instruments")

/// Separates windows of a recording's clips with the stems model on a thread of its own, for the instruments that the
/// session view shows, and gives back the level of each instrument in each window. The GPU runs the model while the
/// app is in front. In the background the CPU runs it when it has the memory for it, and otherwise the windows wait,
/// as the player's separation does (StemsController). While the player separates a song, the windows wait for it.
final class InstrumentListener: @unchecked Sendable {
    /// A window to separate: `start` seconds into a clip's file.
    struct Job: Sendable, Equatable {
        let file: String
        let url: URL
        let channels: Int
        let rate: Double
        let start: Double
    }

    enum Outcome: Equatable, Sendable {
        case finished
        case stopped
        case modelMissing
        case failed
    }

    /// Set by tests and the simulator: the level of each stem of a window, worked out from its first channel at
    /// `modelRate`, in place of the stems model.
    nonisolated(unsafe) static var fake: (@Sendable ([Float]) -> [Float])?

    /// The rate of the stems model's windows.
    static let modelRate = 44100.0
    /// Seconds of a window.
    static var length: Double { Double(StemModelRunner.chunk) / modelRate }

    private let stopped = Flag()

    /// Stops after the window that runs.
    func stop() { stopped.set() }

    /// Separates `jobs` in order. `heard` gets each window, and `done` how it ended, both on the main actor.
    func start(_ jobs: [Job], heard: @escaping @MainActor (Job, InstrumentWindow) -> Void, done: @escaping @MainActor (Outcome) -> Void) {
        let thread = Thread { [self] in
            let outcome = run(jobs, heard: heard)
            DispatchQueue.main.async { MainActor.assumeIsolated { done(outcome) } }
        }
        thread.qualityOfService = .utility
        thread.name = "Muskey instruments"
        thread.stackSize = 4 << 20
        thread.start()
    }

    private func run(_ jobs: [Job], heard: @escaping @MainActor (Job, InstrumentWindow) -> Void) -> Outcome {
        let fake = Self.fake
        var separator: StemWindowSeparator?
        if fake == nil {
            do {
                let model = try StemModelRunner.shared(.instruments, from: nil)
                separator = StemWindowSeparator(model: model, winds: try? StemModelRunner.shared(.winds, from: nil))
            } catch StemModelError.missing {
                return .modelMissing
            } catch {
                log.error("instruments: the model didn't load: \(error.localizedDescription, privacy: .public)")
                return .failed
            }
        }
        /// The GPU's separator while the CPU one runs, and the count of the GPU's returns when it moved.
        var gpu: StemWindowSeparator?
        var returns = 0
        var clips: [String: ClipData] = [:]
        var i = 0
        let began = Date()
        while i < jobs.count {
            if stopped.isSet { return .stopped }
            if SeparationLimits.mustWait || StemsController.running {
                Thread.sleep(forTimeInterval: 1)
                continue
            }
            if gpu != nil, ModelCompute.gpuReturns != returns {
                separator = gpu
                gpu = nil
            }
            let job = jobs[i]
            if clips[job.file] == nil { clips[job.file] = ClipData(url: job.url, channels: job.channels) }
            guard let data = clips[job.file] else {
                i += 1
                continue
            }
            let window = Self.window(data, rate: job.rate, start: job.start)
            let levels: [Float]
            if let fake {
                levels = fake(window[0])
            } else if let model = separator {
                do {
                    // Core ML hands back its outputs autoreleased, and this thread drains its pool only when it ends.
                    levels = try autoreleasepool { Self.levels(try model.separate(window)) }
                } catch {
                    if SeparationLimits.mustWait { continue }
                    if gpu == nil, SeparationLimits.cpuFits, let cpu = try? StemWindowSeparator(cpuFrom: model) {
                        ModelCompute.movedToCPU("instruments", after: error)
                        returns = ModelCompute.gpuReturns
                        gpu = model
                        separator = cpu
                        continue
                    }
                    log.error("instruments: a window failed: \(error.localizedDescription, privacy: .public)")
                    return .failed
                }
            } else {
                return .failed
            }
            let found = InstrumentWindow(start: job.start, length: Self.length, levels: levels)
            DispatchQueue.main.async { MainActor.assumeIsolated { heard(job, found) } }
            i += 1
        }
        if !jobs.isEmpty {
            log.info("instruments: \(jobs.count) windows in \(Date().timeIntervalSince(began), format: .fixed(precision: 1)) s")
        }
        return .finished
    }

    struct NoBuffer: Error {}

    /// Writes the windows of `jobs` one after the other to an AAC file at `modelRate`, which a Mac separates one window
    /// at a time, and gives the jobs that it wrote: a job whose clip can't be read is left out.
    static func write(_ jobs: [Job], to url: URL) throws -> [Job] {
        let chunk = StemModelRunner.chunk
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: modelRate, AVNumberOfChannelsKey: 2,
                                       AVEncoderBitRateKey: 192_000]
        let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(chunk)),
              let channels = buffer.floatChannelData
        else { throw NoBuffer() }
        var clips: [String: ClipData] = [:]
        var written: [Job] = []
        for job in jobs {
            if clips[job.file] == nil { clips[job.file] = ClipData(url: job.url, channels: job.channels) }
            guard let data = clips[job.file] else { continue }
            let window = Self.window(data, rate: job.rate, start: job.start)
            buffer.frameLength = AVAudioFrameCount(chunk)
            for c in 0 ..< 2 {
                window[c].withUnsafeBufferPointer { channels[c].update(from: $0.baseAddress!, count: chunk) }
            }
            try file.write(from: buffer)
            written.append(job)
        }
        file.close()
        return written
    }

    /// The window of a clip at `start` seconds as the model takes it: stereo at `modelRate`, `StemModelRunner.chunk`
    /// frames, silent past the end of the file. A mono clip plays in both channels.
    static func window(_ data: ClipData, rate: Double, start: Double) -> [[Float]] {
        let chunk = StemModelRunner.chunk
        let ratio = rate / modelRate
        let need = Int((Double(chunk) * ratio).rounded(.up)) + 2
        let first = max(0, Int64(start * rate))
        var input = [[Float]](repeating: [Float](repeating: 0, count: need), count: 2)
        if let samples = data.samples {
            let available = Int(max(0, min(Int64(need), data.frames - first)))
            for c in 0 ..< 2 {
                let source = min(c, data.channels - 1)
                for k in 0 ..< available {
                    input[c][k] = samples[(Int(first) + k) * data.channels + source]
                }
            }
        }
        if abs(ratio - 1) < 1e-9 { return input.map { Array($0.prefix(chunk)) } }
        let indices = (0 ..< chunk).map { Float(Double($0) * ratio) }
        return input.map { channel in
            var out = [Float](repeating: 0, count: chunk)
            vDSP_vlint(channel, indices, 1, &out, 1, vDSP_Length(chunk), vDSP_Length(channel.count))
            return out
        }
    }

    /// The level of each stem in dBFS, by `Stem.rawValue`, over the middle of the window, where the model hears what
    /// comes before and after it too.
    static func levels(_ stems: [[[Float]]]) -> [Float] {
        Stem.allCases.map { stem in
            guard stems.indices.contains(stem.rawValue) else { return -120 }
            let channels = stems[stem.rawValue]
            var sum: Float = 0
            for channel in channels where !channel.isEmpty {
                let from = channel.count / 10, count = channel.count - 2 * from
                var square: Float = 0
                channel.withUnsafeBufferPointer { p in vDSP_measqv(p.baseAddress! + from, 1, &square, vDSP_Length(count)) }
                sum += square
            }
            let mean = sum / Float(max(1, channels.count))
            return mean > 0 ? max(-120, 10 * log10(mean)) : -120
        }
    }
}
