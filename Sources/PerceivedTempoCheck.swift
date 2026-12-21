import Accelerate
import AVFoundation

/// `--perceived-tempo FILE...` prints, for each file, the tempo that Essentia finds in its first 10 minutes, the octave
/// of that tempo that people tap along to, and how sure that choice is. A second line gives what Analyze keeps: Essentia
/// on 30 seconds a third of the way in, at the octave that the whole song gives. Without files it runs the self-test.
enum PerceivedTempoCheck {
    static func run(_ paths: [String]) -> Int32 {
        var failures: Int32 = 0
        guard !paths.isEmpty else {
            PerceivedTempoSelfTest.run { ok, line in
                if !ok { failures += 1 }
                print((ok ? "PASS  " : "FAIL  ") + line)
            }
            return failures
        }
        for path in paths {
            let name = URL(fileURLWithPath: path).lastPathComponent
            guard let (mono, rate) = mono(path) else {
                print("can't read \(path)")
                failures += 1
                continue
            }
            let started = Date()
            guard let essentia = TempoDetector.bpm(mono, sourceRate: rate) else {
                print("no tempo in \(name)")
                failures += 1
                continue
            }
            let tracked = Date()
            guard let perceived = PerceivedTempo.estimate(mono: mono, rate: rate, detected: essentia.bpm) else {
                print(String(format: "Essentia %6.1f BPM, too short to judge  %@", essentia.bpm, name))
                failures += 1
                continue
            }
            let octaves = perceived.candidates.map { String(format: "%.1f %.2f", $0.bpm, $0.score) }.joined(separator: ", ")
            print(String(format: "Essentia %6.1f BPM  perceived %6.1f BPM  confidence %.2f  speed %5.1f  [%@]  %.2f s + %.2f s  %@", essentia.bpm, perceived.bpm,
                         perceived.confidence, perceived.speed, octaves, tracked.timeIntervalSince(started), Date().timeIntervalSince(tracked), name))
            let analysed = analyse(URL(fileURLWithPath: path), duration: Double(mono.count) / rate)
            print(String(format: "  Analyze: Essentia %6.1f BPM on 30 s, kept %6.1f BPM, confidence %.2f, octave from the whole song in %.2f s",
                         analysed.excerpt ?? 0, analysed.kept?.bpm ?? 0, analysed.kept?.confidence ?? 0, analysed.seconds))
        }
        return failures
    }

    /// What `QueueItem.analyse` keeps for the tempo of the file: Essentia's tempo of its 30-second excerpt, and the
    /// octave of it that the whole song gives, with the time that the octave took.
    private static func analyse(_ url: URL, duration: Double) -> (excerpt: Double?, kept: PerceivedTempo.Result?, seconds: Double) {
        final class Found: @unchecked Sendable {
            var value: (excerpt: Double?, kept: PerceivedTempo.Result?, seconds: Double) = (nil, nil, 0)
        }
        let done = DispatchSemaphore(value: 0)
        let found = Found()
        Task.detached {
            let from = max(0, duration * 0.33 - 5)
            let samples = await LoopSnap.excerpt(url, from: from, to: min(duration, from + 30))
            if let detected = TempoDetector.bpm(samples, sourceRate: LoopSnap.rate)?.bpm {
                let started = Date()
                let kept = await PerceivedTempo.estimate(file: url, detected: detected)
                found.value = (detected, kept, Date().timeIntervalSince(started))
            }
            done.signal()
        }
        done.wait()
        return found.value
    }

    /// The first 10 minutes of the song at `path`, mixed to mono, at the file's rate, as a file is read for its key.
    private static func mono(_ path: String) -> ([Float], Double)? {
        guard let file = try? AVAudioFile(forReading: URL(fileURLWithPath: path)) else { return nil }
        let rate = file.processingFormat.sampleRate
        let total = Int(min(Double(file.length), KeyAnalyzer.fileLimit * rate))
        let chunk: AVAudioFrameCount = 1 << 16
        guard total > 0, let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: chunk) else { return nil }
        var mono = [Float]()
        mono.reserveCapacity(total)
        while mono.count < total {
            let wanted = min(chunk, AVAudioFrameCount(total - mono.count))
            guard (try? file.read(into: buffer, frameCount: wanted)) != nil, buffer.frameLength > 0, let channels = buffer.floatChannelData else { break }
            let count = Int(buffer.frameLength), channelCount = Int(buffer.format.channelCount)
            var mixed = [Float](repeating: 0, count: count)
            for channel in 0 ..< channelCount {
                vDSP_vsma(channels[channel], 1, [1 / Float(channelCount)], mixed, 1, &mixed, 1, vDSP_Length(count))
            }
            mono += mixed
        }
        return mono.isEmpty ? nil : (mono, rate)
    }
}
