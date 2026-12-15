import AVFoundation
@testable import Muskey
import XCTest

/// The instruments of a recording: which are heard in a window, where one comes in after a long stretch without it,
/// which windows are separated, and how a lane places the windows of its clips.
final class RecordingInstrumentsTests: XCTestCase {
    /// A window at `start` where the given instruments play at -20 dBFS and the rest are silent.
    private func window(_ start: Double, _ playing: Set<Stem>, length: Double = 4.5) -> InstrumentWindow {
        InstrumentWindow(start: start, length: length, levels: Stem.allCases.map { playing.contains($0) ? -20 : -110 })
    }

    /// Windows every 20 s (closer than the app places them) from `from` to `to`, with the instruments that `playing` gives for each start.
    private func windows(_ from: Double, _ to: Double, _ playing: (Double) -> Set<Stem>) -> [InstrumentWindow] {
        stride(from: from, to: to, by: 20).map { window($0, playing($0)) }
    }

    func testHeardNeedsLevelAndCloseToTheLoudest() {
        var levels = Stem.allCases.map { _ in Float(-110) }
        levels[Stem.drums.rawValue] = -12
        levels[Stem.bass.rawValue] = -25
        levels[Stem.guitar.rawValue] = -40
        levels[Stem.piano.rawValue] = -55
        let w = InstrumentWindow(start: 0, length: 4.5, levels: levels)
        XCTAssertTrue(InstrumentHearing.heard(.drums, in: w))
        XCTAssertTrue(InstrumentHearing.heard(.bass, in: w))
        // 28 dB under the drums.
        XCTAssertFalse(InstrumentHearing.heard(.guitar, in: w))
        // Under the floor.
        XCTAssertFalse(InstrumentHearing.heard(.piano, in: w))
        XCTAssertFalse(InstrumentHearing.heard(.vocals, in: w))
    }

    func testOtherIsNeverNamedOrTheLoudest() {
        var levels = Stem.allCases.map { _ in Float(-110) }
        levels[Stem.other.rawValue] = -5
        levels[Stem.guitar.rawValue] = -30
        let w = InstrumentWindow(start: 0, length: 4.5, levels: levels)
        // A loud Other doesn't hide the guitar.
        XCTAssertTrue(InstrumentHearing.heard(.guitar, in: w))
        XCTAssertFalse(InstrumentHearing.shown.contains(.other))
    }

    func testEntranceAfterALongStretch() {
        // Drums all along; guitar from 0 to 100, gone until 200, back from 200; vocals only from 300.
        let all = windows(0, 400) { t in
            var set: Set<Stem> = [.drums]
            if t < 100 || t >= 200 { set.insert(.guitar) }
            if t >= 300 { set.insert(.vocals) }
            return set
        }
        let found = InstrumentHearing.entrances(all, partStarts: [0])
        XCTAssertEqual(found, [InstrumentEntrance(stem: .guitar, time: 200), InstrumentEntrance(stem: .vocals, time: 300)])
    }

    func testShortBreakIsNoEntrance() {
        // The guitar stops for 40 s, under the 60 s that count as a long stretch.
        let all = windows(0, 300) { t in t >= 100 && t < 140 ? [.drums] : [.drums, .guitar] }
        XCTAssertEqual(InstrumentHearing.entrances(all, partStarts: [0]), [])
    }

    func testEntranceAtThePartStartIsLeftToThePart() {
        // A song, two minutes of talk that nothing separated, then a second song where everything comes back at its
        // start and the vocals come in 40 s later.
        var all = windows(0, 200) { _ in [.drums, .bass, .vocals] }
        all += windows(320, 600) { t in t < 360 ? [.drums, .bass] : [.drums, .bass, .vocals] }
        let found = InstrumentHearing.entrances(all, partStarts: [0, 320])
        XCTAssertEqual(found, [InstrumentEntrance(stem: .vocals, time: 360)])
    }

    func testAWindowThatHearsItAloneIsAMistake() {
        // Winds in one window in the middle of a long stretch without them.
        let all = windows(0, 300) { t in t == 120 ? [.drums, .winds] : [.drums] }
        XCTAssertEqual(InstrumentHearing.entrances(all, partStarts: [0]), [])
        XCTAssertEqual(InstrumentHearing.heard(in: 0 ... 300, windows: all), [.drums])
    }

    func testTheFirstMinuteIsNoEntrance() {
        // The bass comes in 30 s after the recording starts, before the stretch counts as long.
        let all = windows(0, 200) { t in t >= 30 ? [.drums, .bass] : [.drums] }
        XCTAssertEqual(InstrumentHearing.entrances(all, partStarts: []), [])
        // 80 s in, it counts.
        let late = windows(0, 200) { t in t >= 80 ? [.drums, .bass] : [.drums] }
        XCTAssertEqual(InstrumentHearing.entrances(late, partStarts: []), [InstrumentEntrance(stem: .bass, time: 80)])
    }

    func testHeardInAPart() {
        let all = windows(0, 200) { t in t < 100 ? [.drums, .guitar] : [.drums, .piano] }
        XCTAssertEqual(InstrumentHearing.heard(in: 0 ... 99, windows: all), [.drums, .guitar])
        XCTAssertEqual(InstrumentHearing.heard(in: 100 ... 200, windows: all), [.drums, .piano])
        XCTAssertEqual(InstrumentHearing.heard(in: 0 ... 200, windows: all), [.drums, .guitar, .piano])
        XCTAssertEqual(InstrumentHearing.heard(in: 500 ... 600, windows: all), [])
    }

    func testPlanSkipsWhatIsntMusic() {
        // Music from 0 to 60 and from 120 to 200.
        let starts = InstrumentHearing.plan(duration: 200, length: 4.5) { range in
            range.upperBound <= 60 || range.lowerBound >= 120
        }
        XCTAssertEqual(starts, [0, 30, 120, 150, 180])
        XCTAssertEqual(InstrumentHearing.plan(duration: 3, length: 4.5) { _ in true }, [0])
    }

    func testRefinementBetweenWindowsThatDisagree() {
        let all = [window(0, [.drums]), window(30, [.drums]), window(60, [.drums, .bass]), window(90, [.drums, .bass])]
        XCTAssertEqual(InstrumentHearing.refinement(all), [40, 50])
        // The windows that it adds aren't split again.
        let refined = (all + [window(40, [.drums]), window(50, [.drums, .bass])]).sorted { $0.start < $1.start }
        XCTAssertEqual(InstrumentHearing.refinement(refined), [])
        // Windows far apart, with talk between them, aren't refined.
        XCTAssertEqual(InstrumentHearing.refinement([window(0, [.drums]), window(200, [.bass])]), [])
    }

    func testLanePlacesClipWindowsInTheRecordingsTime() {
        let rate = 48000.0
        // A clip whose first 10 s are trimmed, placed 100 s into the recording.
        let piece = LanePiece(clip: UUID(), file: "a.f32", start: Int64(100 * rate), offset: Int64(10 * rate), frames: Int64(60 * rate), fresh: false)
        let clip = ClipInstruments(windows: [window(0, [.drums]), window(20, [.bass]), window(40, [.guitar]), window(80, [.piano])])
        let placed = StudioInstruments.lane([piece], rate: rate) { $0 == "a.f32" ? clip : nil }
        // The window at 0 is in the trimmed part, and the one at 80 is after the piece ends at 70 s of the file.
        XCTAssertEqual(placed.map(\.start), [110, 130])
        XCTAssertTrue(InstrumentHearing.heard(.bass, in: placed[0]))
    }

    func testSidecarRoundTrip() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "instruments-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let clip = folder.appending(path: "clip.f32")
        let saved = ClipInstruments(windows: [window(0, [.drums]), window(20, [.bass])])
        StudioInstruments.save(saved, for: clip)
        XCTAssertEqual(StudioInstruments.url(clip).lastPathComponent, "clip.instruments.json")
        XCTAssertEqual(StudioInstruments.load(clip), saved)
        XCTAssertTrue(saved.has(20.2))
        XCTAssertFalse(saved.has(10))
    }

    /// The file of windows that a Mac separates holds each window whole, at the model's rate, so the Mac finds them by
    /// their length.
    func testWindowsFileHoldsEachWindowWhole() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let rate = 48000.0
        let samples = (0 ..< Int(rate * 20)).map { Float(sin(Double($0) * 2 * .pi * 440 / rate) * 0.5) }
        let clip = folder.appendingPathComponent("clip.pcm")
        try samples.withUnsafeBufferPointer { Data(buffer: $0) }.write(to: clip)
        let jobs = [0.0, 10.0].map { InstrumentListener.Job(file: "clip.pcm", url: clip, channels: 1, rate: rate, start: $0) }
        let missing = InstrumentListener.Job(file: "gone.pcm", url: folder.appendingPathComponent("gone.pcm"), channels: 1, rate: rate, start: 0)
        let out = folder.appendingPathComponent("windows.m4a")
        let written = try InstrumentListener.write(jobs + [missing], to: out)
        XCTAssertEqual(written, jobs)
        let file = try AVAudioFile(forReading: out, commonFormat: .pcmFormatFloat32, interleaved: false)
        XCTAssertEqual(file.processingFormat.sampleRate, InstrumentListener.modelRate)
        XCTAssertEqual(file.processingFormat.channelCount, 2)
        XCTAssertEqual(file.length, AVAudioFramePosition(2 * StemModelRunner.chunk))
    }

    /// The names that are plural take "come in", and so does a list of names.
    @MainActor
    func testComesInAgreesWithTheNames() {
        XCTAssertEqual(SessionEntranceMark.comesIn([.guitar]), "Guitar comes in")
        XCTAssertEqual(SessionEntranceMark.comesIn([.drums]), "Drums come in")
        XCTAssertEqual(SessionEntranceMark.comesIn([.vocals]), "Vocals come in")
        XCTAssertEqual(SessionEntranceMark.comesIn([.bass, .piano]), "Bass and Piano come in")
    }
}
