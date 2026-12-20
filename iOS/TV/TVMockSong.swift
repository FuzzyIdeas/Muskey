import AVFoundation
import Foundation

/// The song of `--mock-now-playing`: 20 seconds of four chords at 96 BPM, with a bass line, a kick on every beat and a
/// hi-hat between the beats, so every band of the levels moves. Written once into the caches.
enum TVMockSong {
    static func make() -> URL? {
        let url = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("Night Ferry.caf")
        if FileManager.default.fileExists(atPath: url.path) { return url }
        let rate = engineRate
        let beat = 60.0 / 96
        let frames = Int(beat * 32 * rate)
        guard let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)),
              let left = buffer.floatChannelData?[0], let right = buffer.floatChannelData?[1]
        else { return nil }
        buffer.frameLength = AVAudioFrameCount(frames)
        // C, A minor, F and G, two bars each, as MIDI notes: the root for the bass, then the chord.
        let chords: [[Double]] = [[36, 60, 64, 67], [33, 57, 60, 64], [29, 57, 60, 65], [31, 59, 62, 67]]
        func hertz(_ note: Double) -> Double { 440 * pow(2, (note - 69) / 12) }
        var noise: UInt32 = 22222
        for i in 0 ..< frames {
            let t = Double(i) / rate
            let beats = t / beat
            let inBeat = (beats - beats.rounded(.down)) * beat
            let chord = chords[min(3, Int(beats / 8))]
            var pad = 0.0
            for note in chord.dropFirst() {
                pad += sin(2 * .pi * hertz(note) * t)
            }
            pad *= 0.06 * (0.7 + 0.3 * sin(2 * .pi * t / (beat * 8)))
            let bass = 0.32 * sin(2 * .pi * hertz(chord[0]) * t) * exp(-inBeat * 3)
            // A kick that falls from 120 Hz to 50 Hz.
            let kickPhase = 2 * .pi * (50 * inBeat + 70 * (1 - exp(-inBeat * 30)) / 30)
            let kick = 0.5 * sin(kickPhase) * exp(-inBeat * 18)
            // A hi-hat of noise, half a beat after each kick.
            let afterHalf = inBeat - beat / 2
            noise = noise &* 1_664_525 &+ 1_013_904_223
            let white = Double(noise >> 8) / Double(1 << 24) * 2 - 1
            let hat = afterHalf >= 0 ? 0.12 * white * exp(-afterHalf * 60) : 0
            let sample = pad + bass + kick
            left[i] = Float(sample + hat * 0.8)
            right[i] = Float(sample + hat)
        }
        do {
            let file = try AVAudioFile(forWriting: url, settings: format.settings)
            try file.write(from: buffer)
            return url
        } catch {
            return nil
        }
    }
}
