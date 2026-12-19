import Accelerate
import AVFoundation
@testable import Muskey
import XCTest

/// Songs of an album that run into each other: the engine goes on from the last frame of one song into the first frame
/// of the next, rendered by hand so every check reads what the output would play.
@MainActor
final class GaplessTests: XCTestCase {
    let rate = engineRate
    lazy var folder: URL = {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("GaplessTests-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()

    override func tearDown() {
        try? FileManager.default.removeItem(at: folder)
        super.tearDown()
    }

    /// One sine, cut in two files at a frame that no render block ends on: played one after the other, the output is
    /// the sine with no gap and no step at the cut.
    func testNextSongFollowsWithNoGap() async throws {
        let result = try await playAcross(first: 0, second: 0)
        print("gapless: key 0 to 0: \(result.silentMilliseconds) ms silent, largest step \(fmt(Double(result.largestStep)))")
        XCTAssertEqual(result.silentMilliseconds, 0)
        XCTAssertLessThan(result.largestStep, 0.07)
        XCTAssertTrue(result.moved)
        XCTAssertEqual(result.frequencyAfter, 440, accuracy: 2)
    }

    func testShiftedSongsFollowWithNoGap() async throws {
        let result = try await playAcross(first: 2, second: 2)
        print("gapless: key 2 to 2: \(result.silentMilliseconds) ms silent, largest step \(fmt(Double(result.largestStep)))")
        XCTAssertEqual(result.silentMilliseconds, 0)
        XCTAssertTrue(result.moved)
        XCTAssertEqual(result.frequencyAfter, 440 * pow(2, 2.0 / 12), accuracy: 3)
    }

    /// The next song plays in its own key from its first frame, and the ended song keeps its key to its last.
    func testNextSongTakesItsOwnKey() async throws {
        let result = try await playAcross(first: 2, second: 5)
        print("gapless: key 2 to 5: \(result.silentMilliseconds) ms silent, \(fmt(result.frequencyBefore)) Hz then \(fmt(result.frequencyAfter)) Hz")
        XCTAssertEqual(result.silentMilliseconds, 0)
        XCTAssertTrue(result.moved)
        XCTAssertEqual(result.frequencyBefore, 440 * pow(2, 2.0 / 12), accuracy: 3)
        XCTAssertEqual(result.frequencyAfter, 440 * pow(2, 5.0 / 12), accuracy: 3)
    }

    /// From the original key to a shifted one, the next song waits only for the stretcher's start-up delay.
    func testShiftedSongAfterOriginalKey() async throws {
        let result = try await playAcross(first: 0, second: 3)
        print("gapless: key 0 to 3: \(result.silentMilliseconds) ms silent")
        XCTAssertLessThanOrEqual(result.silentMilliseconds, 150)
        XCTAssertTrue(result.moved)
        XCTAssertEqual(result.frequencyAfter, 440 * pow(2, 3.0 / 12), accuracy: 3)
    }

    /// A load drops the queued song: the loaded song ends, and nothing follows it.
    func testLoadDropsTheQueuedSong() async throws {
        let (a, b) = try writeSplitSine(first: 1.2, second: 1)
        let engine = LiveEngine(output: .manual)
        _ = try await engine.load(a)
        engine.queueNext(UpcomingSong(url: b, songID: "b", semitones: 0, speed: 1))
        try await waitForQueue(engine)
        _ = try await engine.load(a)
        await engine.song!.waitUntilFinished()
        var ended = false
        engine.onEnd = { ended = true }
        engine.play()
        _ = engine.core.render(Int(rate * 1.6))
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertTrue(ended)
        XCTAssertEqual(engine.song?.url, a)
    }

    /// An MP3's Xing and LAME tags give its length without the encoder's delay and padding.
    func testMP3LengthFromTheLAMETag() {
        var bytes: [UInt8] = [0xFF, 0xFB, 0x90, 0x64] + [UInt8](repeating: 0, count: 32)
        bytes += Array("Info".utf8) + [0, 0, 0, 0x0F] + [0, 0, 0, 100] + [0, 1, 0, 0] + [UInt8](repeating: 0, count: 100) + [0, 0, 0, 0]
        var lame = Array("LAME3.100".utf8) + [UInt8](repeating: 0, count: 12)
        // 576 frames of delay and 1000 of padding, in two 12-bit numbers.
        lame += [UInt8(576 >> 4), UInt8((576 & 0x0F) << 4 | 1000 >> 8), UInt8(1000 & 0xFF)]
        bytes += lame + [UInt8](repeating: 0, count: 64)
        XCTAssertEqual(MP3Length.parse(bytes, from: 0), 100 * 1152 - 576 - 1000)
        XCTAssertNil(MP3Length.parse([UInt8](repeating: 0, count: 300), from: 0))
    }

    // MARK: Helpers

    private struct Across {
        var silentMilliseconds: Int
        var largestStep: Float
        var frequencyBefore: Double
        var frequencyAfter: Double
        var moved: Bool
    }

    private func playAcross(first: Double, second: Double) async throws -> Across {
        let (a, b) = try writeSplitSine(first: 1.2345, second: 1.5)
        let engine = LiveEngine(output: .manual)
        _ = try await engine.load(a)
        await engine.song!.waitUntilFinished()
        engine.setSemitones(first)
        var moved = false
        engine.onAdvance = { moved = true }
        engine.queueNext(UpcomingSong(url: b, songID: "b", semitones: second, speed: 1))
        try await waitForQueue(engine)
        engine.play()
        let out = engine.core.render(Int(rate * 2.5)).left
        try await Task.sleep(for: .milliseconds(150))
        // The song after the cut, past the start-up delay of a voice, up to the fade at the end of the second file.
        let cut = Int(rate * 1.2345)
        let window = Int(rate * 0.005)
        var silent = 0
        for start in stride(from: cut - Int(rate * 0.3), to: cut + Int(rate * 0.3), by: window) where rms(Array(out[start ..< start + window])) < 0.05 {
            silent += 5
        }
        var step: Float = 0
        for i in cut - Int(rate * 0.2) ..< cut + Int(rate * 0.2) { step = max(step, abs(out[i] - out[i - 1])) }
        return Across(silentMilliseconds: silent, largestStep: step,
                      frequencyBefore: frequency(Array(out[Int(rate * 0.6) ..< Int(rate * 1.1)])),
                      frequencyAfter: frequency(Array(out[cut + Int(rate * 0.3) ..< cut + Int(rate * 0.8)])),
                      moved: moved && engine.song?.url == b)
    }

    private func waitForQueue(_ engine: LiveEngine) async throws {
        for _ in 0 ..< 100 where !engine.hasQueuedSong {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(engine.hasQueuedSong)
    }

    /// A 440 Hz sine at 0.5 that fades in at the start of the first file and out at the end of the second, cut between
    /// them with no fade.
    private func writeSplitSine(first: Double, second: Double) throws -> (URL, URL) {
        let count = Int(rate * (first + second)), fade = Int(rate * 0.005), cut = Int(rate * first)
        let samples = (0 ..< count).map { i -> Float in
            let gain = Float(min(1, Double(min(i, count - 1 - i)) / Double(fade)))
            return 0.5 * gain * sin(2 * .pi * 440 * Float(i) / Float(rate))
        }
        let a = folder.appendingPathComponent("a-\(UUID().uuidString).wav"), b = folder.appendingPathComponent("b-\(UUID().uuidString).wav")
        try write(Array(samples[..<cut]), to: a)
        try write(Array(samples[cut...]), to: b)
        return (a, b)
    }

    private func write(_ samples: [Float], to url: URL) throws {
        let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2)!
        let file = try AVAudioFile(forWriting: url, settings: format.settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count))!
        buffer.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer {
            buffer.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count)
            buffer.floatChannelData![1].update(from: $0.baseAddress!, count: samples.count)
        }
        try file.write(from: buffer)
    }

    private func frequency(_ samples: [Float]) -> Double {
        var crossings: [Double] = []
        for i in 1 ..< samples.count where samples[i - 1] < 0 && samples[i] >= 0 {
            crossings.append(Double(i - 1) + Double(-samples[i - 1] / (samples[i] - samples[i - 1])))
        }
        guard crossings.count > 2 else { return 0 }
        return Double(crossings.count - 1) / ((crossings.last! - crossings.first!) / rate)
    }

    private func rms(_ samples: [Float]) -> Float {
        var value: Float = 0
        vDSP_rmsqv(samples, 1, &value, vDSP_Length(samples.count))
        return value
    }

    private func fmt(_ value: Double) -> String { String(format: "%.3f", value) }
}
