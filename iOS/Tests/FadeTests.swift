import Accelerate
import AVFoundation
@testable import Muskey
import XCTest

/// The fades between songs and at a pause, rendered by hand so that every check reads what the output would play.
@MainActor
final class FadeTests: XCTestCase {
    let rate = engineRate
    lazy var folder: URL = {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("FadeTests-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()

    override func tearDown() {
        try? FileManager.default.removeItem(at: folder)
        super.tearDown()
    }

    func testASongFadesOutAndTheNextOneIn() async throws {
        let (engine, player) = try await playing(songs: true, pauses: true)
        let changed = player.samples.count
        _ = try await engine.load(tone(660))
        XCTAssertEqual(engine.song?.duration ?? 0, 6, accuracy: 0.01)
        let swapped = player.samples.count
        engine.play()
        try await Task.sleep(for: .seconds(0.9))
        let out = await player.stop()
        XCTAssertGreaterThan(swapped - changed, Int(rate * 0.45), "the old song fades before it leaves")
        XCTAssertEqual(level(out, at: changed - 4800), 0.35, accuracy: 0.02)
        XCTAssertLessThan(level(out, at: swapped - 2400), 0.03, "silent at the change")
        XCTAssertEqual(level(out, at: out.count - 4800), 0.35, accuracy: 0.02, "at its full level after the fade")
        XCTAssertLessThan(largestStep(out), 0.06, "no click")
        XCTAssertRises(out, from: swapped, seconds: 0.45)
    }

    func testTheFadeCanBeOff() async throws {
        let (engine, player) = try await playing(songs: false, pauses: false)
        _ = try await engine.load(tone(660))
        let swapped = player.samples.count
        engine.play()
        try await Task.sleep(for: .seconds(0.3))
        let out = await player.stop()
        XCTAssertEqual(level(out, at: swapped + Int(rate * 0.1)), 0.35, accuracy: 0.02)
    }

    func testAPausedSongLeavesAtOnceAndTheNextStartsAtFullLevel() async throws {
        let (engine, player) = try await playing(songs: true, pauses: true)
        engine.pause()
        try await Task.sleep(for: .seconds(0.5))
        _ = try await engine.load(tone(660))
        let swapped = player.samples.count
        engine.play()
        try await Task.sleep(for: .seconds(0.3))
        let out = await player.stop()
        XCTAssertEqual(level(out, at: swapped + Int(rate * 0.1)), 0.35, accuracy: 0.02)
    }

    /// A second change in the middle of the fade drops the first one, and the last song is the one heard.
    func testTwoQuickChanges() async throws {
        let (engine, player) = try await playing(songs: true, pauses: true)
        let first = try tone(550), second = try tone(660)
        let dropped = Task { try await engine.load(first) }
        try await Task.sleep(for: .milliseconds(200))
        _ = try await engine.load(second)
        engine.play()
        try await Task.sleep(for: .seconds(0.9))
        let out = await player.stop()
        XCTAssertEqual(engine.song?.url, second)
        XCTAssertEqual(level(out, at: out.count - 4800), 0.35, accuracy: 0.02)
        XCTAssertLessThan(largestStep(out), 0.06)
        do {
            _ = try await dropped.value
            XCTFail("the first change should have been dropped")
        } catch {}
    }

    /// A song that can't be opened brings the old one back.
    func testAFailedSongKeepsTheOldOne() async throws {
        let (engine, player) = try await playing(songs: true, pauses: true)
        let old = engine.song?.url
        do {
            _ = try await engine.load(folder.appendingPathComponent("missing.wav"))
            XCTFail("a missing file opened")
        } catch {}
        try await Task.sleep(for: .seconds(0.8))
        let out = await player.stop()
        XCTAssertEqual(engine.song?.url, old)
        XCTAssertTrue(engine.isPlaying)
        XCTAssertEqual(level(out, at: out.count - 4800), 0.35, accuracy: 0.02)
    }

    /// The old song reaches its end while it fades out, which must not end the song that replaces it.
    func testAnEndDuringTheFadeIsNotHeard() async throws {
        let (engine, player) = try await playing(songs: true, pauses: true)
        var ends = 0
        engine.onEnd = { ends += 1 }
        engine.seek(to: 5.85)
        try await Task.sleep(for: .milliseconds(60))
        _ = try await engine.load(tone(660))
        engine.play()
        try await Task.sleep(for: .seconds(0.5))
        _ = await player.stop()
        XCTAssertEqual(ends, 0)
        XCTAssertTrue(engine.isPlaying)
    }

    func testAPauseFadesOutAndThePlayAfterItIn() async throws {
        let (engine, player) = try await playing(songs: true, pauses: true)
        let paused = player.samples.count
        engine.pause()
        XCTAssertFalse(engine.isPlaying, "the button changes at once")
        try await Task.sleep(for: .seconds(0.5))
        let resumed = player.samples.count
        engine.play()
        try await Task.sleep(for: .seconds(0.6))
        let out = await player.stop()
        XCTAssertGreaterThan(level(out, at: paused + Int(rate * 0.08)), 0.1, "not cut")
        XCTAssertLessThan(level(out, at: paused + Int(rate * 0.35)), 0.001)
        XCTAssertRises(out, from: resumed, seconds: 0.22)
        XCTAssertEqual(level(out, at: out.count - 4800), 0.35, accuracy: 0.02)
        XCTAssertLessThan(largestStep(out), 0.06)
    }

    // MARK: Helpers

    /// Renders in real time, as the output does, and keeps what it rendered.
    @MainActor
    private final class Output {
        private(set) var samples: [Float] = []
        private var task: Task<Void, Never>?

        init(_ engine: LiveEngine) {
            let started = Date()
            task = Task { @MainActor [weak self] in
                while !Task.isCancelled {
                    guard let self else { return }
                    let wanted = Int(Date().timeIntervalSince(started) * engineRate)
                    if wanted > samples.count { samples += engine.core.render(wanted - samples.count).left }
                    try? await Task.sleep(for: .milliseconds(5))
                }
            }
        }

        func stop() async -> [Float] {
            task?.cancel()
            await task?.value
            return samples
        }
    }

    private func playing(songs: Bool, pauses: Bool) async throws -> (LiveEngine, Output) {
        let engine = LiveEngine(output: .manual)
        engine.fadesSongs = { songs }
        engine.fadesPauses = { pauses }
        _ = try await engine.load(tone(440))
        await engine.song!.waitUntilFinished()
        engine.play()
        let output = Output(engine)
        try await Task.sleep(for: .seconds(0.4))
        return (engine, output)
    }

    private func tone(_ hertz: Double) throws -> URL {
        let count = Int(rate * 6)
        let url = folder.appendingPathComponent("\(Int(hertz))-\(UUID().uuidString).wav")
        let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2)!
        let file = try AVAudioFile(forWriting: url, settings: format.settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count))!
        buffer.frameLength = AVAudioFrameCount(count)
        for i in 0 ..< count {
            let sample = Float(0.5 * sin(2 * .pi * hertz * Double(i) / rate))
            buffer.floatChannelData![0][i] = sample
            buffer.floatChannelData![1][i] = sample
        }
        try file.write(from: buffer)
        return url
    }

    /// The RMS of 20 ms from a frame.
    private func level(_ samples: [Float], at frame: Int) -> Float {
        let from = max(0, min(frame, samples.count - 960))
        var value: Float = 0
        samples.withUnsafeBufferPointer { vDSP_rmsqv($0.baseAddress! + from, 1, &value, 960) }
        return value
    }

    private func largestStep(_ samples: [Float]) -> Float { zip(samples, samples.dropFirst()).map { abs($0 - $1) }.max() ?? 0 }

    /// The level climbs from near silence, without a jump on the way.
    private func XCTAssertRises(_ samples: [Float], from start: Int, seconds: Double, line: UInt = #line) {
        let levels = stride(from: start, to: start + Int(rate * seconds), by: 1920).map { level(samples, at: $0) }
        XCTAssertLessThan(levels[0], 0.06, "starts from silence", line: line)
        for (a, b) in zip(levels, levels.dropFirst()) { XCTAssertGreaterThan(b, a - 0.01, line: line) }
        XCTAssertLessThan(levels[levels.count / 2], 0.33, "still below its level halfway", line: line)
    }
}
