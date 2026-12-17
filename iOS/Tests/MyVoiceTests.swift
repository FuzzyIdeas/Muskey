@testable import Muskey
import XCTest

@MainActor
final class MyVoiceTests: XCTestCase {
    private typealias Range = MyVoice.Range
    private var folder: URL!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "voice-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
    }

    // MARK: Math

    func testSamplesNeedAShiftAndAMelody() {
        let memories: [String: SongMemory] = [
            "a": SongMemory(semitones: -2),
            "b": SongMemory(semitones: 3),
            // Only the tempo changed: nothing about the voice.
            "c": SongMemory(semitones: 0, speed: 0.9),
            // No melody range known.
            "d": SongMemory(semitones: 1),
        ]
        let melodies = ["a": Range(low: 50, high: 62), "b": Range(low: 40, high: 55), "c": Range(low: 45, high: 60)]
        XCTAssertEqual(MyVoice.samples(memories: memories, melodies: melodies), [Range(low: 48, high: 60), Range(low: 43, high: 58)])
    }

    func testDeletedSongsGiveNoSampleAtTheirSavedShift() {
        let memories: [String: SongMemory] = ["a": SongMemory(semitones: -2), "b": SongMemory(semitones: 3)]
        let melodies = ["a": MyVoice.Melody(Range(low: 50, high: 62)), "b": MyVoice.Melody(Range(low: 40, high: 55))]
        XCTAssertEqual(MyVoice.sampled(memories: memories, melodies: melodies, removed: ["a": -2]).map(\.id), ["b"])
        // A shift saved after the song was deleted is a new sample.
        XCTAssertEqual(Set(MyVoice.sampled(memories: memories, melodies: melodies, removed: ["a": 1]).map(\.id)), ["a", "b"])
    }

    func testRangeIsTheMiddleOfAtLeastThreeSamples() {
        XCTAssertNil(MyVoice.range(of: []))
        XCTAssertNil(MyVoice.range(of: [Range(low: 45, high: 60), Range(low: 47, high: 62)]))
        let three = [Range(low: 45, high: 60), Range(low: 50, high: 70), Range(low: 47, high: 62)]
        XCTAssertEqual(MyVoice.range(of: three), Range(low: 47, high: 62))
        // An even count takes the mean of the two in the middle, so one odd song doesn't swing the range.
        XCTAssertEqual(MyVoice.range(of: three + [Range(low: 30, high: 90)]), Range(low: 46, high: 66))
    }

    func testSuggestionIsTheSmallestShiftThatFits() {
        let voice = Range(low: 45, high: 64)
        XCTAssertEqual(MyVoice.suggestion(for: Range(low: 48, high: 60), in: voice), 0)
        XCTAssertEqual(MyVoice.suggestion(for: Range(low: 52, high: 67), in: voice), -3)
        XCTAssertEqual(MyVoice.suggestion(for: Range(low: 41, high: 55), in: voice), 4)
        // Exactly as wide as the voice: one shift fits.
        XCTAssertEqual(MyVoice.suggestion(for: Range(low: 47, high: 66), in: voice), -2)
        // Wider than the voice.
        XCTAssertNil(MyVoice.suggestion(for: Range(low: 44, high: 66), in: voice))
        // Would need more than the ring's shifts: +7 and −7.
        XCTAssertNil(MyVoice.suggestion(for: Range(low: 38, high: 50), in: voice))
        XCTAssertNil(MyVoice.suggestion(for: Range(low: 60, high: 71), in: voice))
        // The ends of the ring.
        XCTAssertEqual(MyVoice.suggestion(for: Range(low: 58, high: 70), in: voice), -6)
        XCTAssertEqual(MyVoice.suggestion(for: Range(low: 40, high: 50), in: voice), 5)
        // Notes compare as the nearest semitone, the way they show.
        XCTAssertEqual(MyVoice.suggestion(for: Range(low: 44.6, high: 64.4), in: voice), 0)
    }

    func testNoteNames() {
        XCTAssertEqual(MyVoice.noteName(45), "A2")
        XCTAssertEqual(MyVoice.noteName(64), "E4")
        XCTAssertEqual(MyVoice.noteName(60), "C4")
        XCTAssertEqual(MyVoice.noteName(61.4), "C#4")
        XCTAssertEqual(MyVoice.noteName(21), "A0")
        XCTAssertEqual(MyVoice.noteName(11), "B-1")
    }

    // MARK: In the app

    private func song(_ name: String, melody: ClosedRange<Double>?) -> Song {
        Song(id: "local:\(name).m4a", source: .local(path: "\(name).m4a"), title: name, artist: "Ada Vale", album: "Low Tide", trackNumber: 1,
             discNumber: 1, duration: 180, size: 0, melodyLow: melody?.lowerBound, melodyHigh: melody?.upperBound)
    }

    func testLearnsFromSavedShiftsAndSuggests() async throws {
        let memory = SongMemoryStore(url: folder.appending(path: "memory.json"))
        let voice = MyVoice(url: folder.appending(path: "melodies.json"))
        let defaults = UserDefaults(suiteName: "voice-tests")!
        let model = AppModel(engine: MockEngine(), mac: nil, lyrics: nil, analyzer: nil, settings: AppSettings(defaults: defaults), memory: memory,
                             voice: voice)
        let a = song("a", melody: 50 ... 62), b = song("b", melody: 52 ... 66), c = song("c", melody: 45 ... 58)
        let d = song("d", melody: 52 ... 63), e = song("e", melody: nil)
        model.library.localSongs = [a, b, c, d, e]
        XCTAssertNil(voice.rangeText)
        XCTAssertEqual(voice.sampleCount, 0)

        memory.save(SongMemory(semitones: -2, saved: Date(timeIntervalSince1970: 1)), for: a)
        memory.save(SongMemory(semitones: -5, saved: Date(timeIntervalSince1970: 2)), for: b)
        voice.refresh()
        XCTAssertNil(voice.rangeText)
        XCTAssertNil(voice.range)
        // The last shift saved first, with the song's title and its range moved by the shift.
        XCTAssertEqual(voice.sampled.map(\.title), ["b", "a"])
        XCTAssertEqual(voice.sampled.first?.range, Range(low: 47, high: 61))
        XCTAssertEqual(voice.sampled.first?.shift, -5)

        memory.save(SongMemory(semitones: 2), for: c)
        voice.refresh()
        // Samples 48–60, 47–61 and 47–60.
        XCTAssertEqual(voice.range, Range(low: 47, high: 60))
        XCTAssertEqual(voice.rangeText, "B2 to C4")

        await model.player.play(d, context: .single)
        XCTAssertEqual(model.suggestedShift, -3)
        // The suggestion never changes the key.
        XCTAssertEqual(model.player.semitones, 0)

        // An iPhone song without a melody range: no suggestion until its vocals are separated.
        memory.save(SongMemory(semitones: 1), for: e)
        await model.player.play(e, context: .single)
        XCTAssertNil(model.suggestedShift)
        model.player.toggleVocals()
        for _ in 0 ..< 50 where voice.sampleCount < 4 { try await Task.sleep(for: .milliseconds(100)) }
        XCTAssertEqual(voice.sampleCount, 4)
        // The mock's vocals sing 52–69, wider than the range.
        XCTAssertEqual(voice.melodies[e.memoryKey]?.range, Range(low: 52, high: 69))
        XCTAssertEqual(voice.melodies[e.memoryKey]?.title, "e")
        XCTAssertNil(model.suggestedShift)

        // The melody range of the iPhone song is kept for the next launch.
        let relaunched = MyVoice(url: folder.appending(path: "melodies.json"))
        XCTAssertEqual(relaunched.melodies[e.memoryKey]?.range, Range(low: 52, high: 69))
    }

    /// A song deleted from the list leaves the range, which is worked out again from the songs that are left, and it
    /// stays out when it plays again and after a relaunch, until a different shift is saved on it.
    func testDeletedSongLeavesTheRange() async throws {
        let melodiesURL = folder.appending(path: "melodies.json"), memoryURL = folder.appending(path: "memory.json")
        let memory = SongMemoryStore(url: memoryURL)
        let voice = MyVoice(url: melodiesURL)
        let defaults = UserDefaults(suiteName: "voice-tests")!
        let model = AppModel(engine: MockEngine(), mac: nil, lyrics: nil, analyzer: nil, settings: AppSettings(defaults: defaults), memory: memory,
                             voice: voice)
        let a = song("a", melody: 50 ... 62), b = song("b", melody: 52 ... 66), c = song("c", melody: 45 ... 58)
        let d = song("d", melody: 52 ... 63)
        model.library.localSongs = [a, b, c, d]
        memory.save(SongMemory(semitones: -2, saved: Date(timeIntervalSince1970: 1)), for: a)
        memory.save(SongMemory(semitones: -5, saved: Date(timeIntervalSince1970: 2)), for: b)
        memory.save(SongMemory(semitones: 2, saved: Date(timeIntervalSince1970: 3)), for: c)
        voice.refresh()
        XCTAssertEqual(voice.range, Range(low: 47, high: 60))
        await model.player.play(d, context: .single)
        XCTAssertEqual(model.suggestedShift, -3)

        let sample = try XCTUnwrap(voice.sampled.first { $0.id == a.memoryKey })
        voice.remove(sample)
        XCTAssertEqual(voice.sampled.map(\.title), ["c", "b"])
        XCTAssertNil(voice.range)
        XCTAssertNil(voice.rangeText)
        XCTAssertNil(model.suggestedShift)
        // The song keeps its saved shift.
        XCTAssertEqual(memory[a]?.semitones, -2)

        // Playing it again and saving its shift again don't bring it back, and it still keeps its melody range.
        await model.player.play(a, context: .single)
        XCTAssertEqual(voice.melodies[a.memoryKey]?.range, Range(low: 50, high: 62))
        XCTAssertEqual(voice.sampleCount, 2)
        memory.save(SongMemory(semitones: -2, speed: 0.9), for: a)
        voice.refresh()
        XCTAssertEqual(voice.sampleCount, 2)

        // Nor does a relaunch.
        let relaunchedMemory = SongMemoryStore(url: memoryURL)
        let relaunched = MyVoice(url: melodiesURL)
        let relaunchedModel = AppModel(engine: MockEngine(), mac: nil, lyrics: nil, analyzer: nil, settings: AppSettings(defaults: defaults),
                                       memory: relaunchedMemory, voice: relaunched)
        relaunchedModel.library.localSongs = [a, b, c, d]
        relaunched.refresh()
        XCTAssertEqual(relaunched.sampled.map(\.title), ["c", "b"])
        XCTAssertNil(relaunched.range)

        // A different shift is a new sample.
        relaunchedMemory.save(SongMemory(semitones: -1), for: a)
        relaunched.refresh()
        XCTAssertEqual(relaunched.sampleCount, 3)
        XCTAssertNil(relaunched.removed[a.memoryKey])
        XCTAssertNotNil(relaunched.range)

        // With every song deleted, nothing is listed.
        for sample in relaunched.sampled { relaunched.remove(sample) }
        XCTAssertTrue(relaunched.sampled.isEmpty)
        XCTAssertNil(relaunched.rangeText)
    }

    /// A file saved before titles were kept holds only the low and high notes: it still decodes, and the song's title,
    /// artist and key are written into it once the song is listed.
    func testOldFileDecodesAndGetsTheSongsDetails() throws {
        let url = folder.appending(path: "melodies.json")
        let song = Song(id: "local:old.m4a", source: .local(path: "old.m4a"), title: "Old Song", artist: "Ada Vale", album: "Low Tide",
                        trackNumber: 1, discNumber: 1, duration: 180, size: 0, key: "F#m")
        try Data(#"{"\#(song.memoryKey)":{"low":50,"high":62}}"#.utf8).write(to: url)
        let memory = SongMemoryStore(url: folder.appending(path: "memory.json"))
        let voice = MyVoice(url: url)
        XCTAssertEqual(voice.melodies[song.memoryKey]?.range, Range(low: 50, high: 62))
        XCTAssertNil(voice.melodies[song.memoryKey]?.title)

        let model = AppModel(engine: MockEngine(), mac: nil, lyrics: nil, analyzer: nil, settings: AppSettings(defaults: UserDefaults(suiteName: "voice-tests")!),
                             memory: memory, voice: voice)
        model.library.localSongs = [song]
        memory.save(SongMemory(semitones: 2), for: song)
        voice.refresh()
        XCTAssertEqual(voice.sampled.first?.title, "Old Song")
        XCTAssertEqual(voice.sampled.first?.key, MusicKey("F#m"))
        XCTAssertEqual(voice.sampled.first?.range, Range(low: 52, high: 64))
        let relaunched = MyVoice(url: url)
        XCTAssertEqual(relaunched.melodies[song.memoryKey]?.artist, "Ada Vale")
    }

    /// A Mac song carries its melody range, and its saved range from an older file gets its title too, so the row
    /// keeps its name while the Mac is away.
    func testSavedMacSongGetsItsTitle() throws {
        let url = folder.appending(path: "melodies.json")
        let song = Song(id: "mac:m:Copper Sky.m4a", source: .mac(macID: "m", songID: "Copper Sky.m4a"), title: "Copper Sky", artist: "The Wending",
                        album: "Field Notes", trackNumber: 1, discNumber: 1, duration: 180, size: 0, key: "G", melodyLow: 55, melodyHigh: 72)
        try Data(#"{"\#(song.memoryKey)":{"low":55,"high":72}}"#.utf8).write(to: url)
        let voice = MyVoice(url: url)
        let model = AppModel(engine: MockEngine(), mac: nil, lyrics: nil, analyzer: nil, settings: AppSettings(defaults: UserDefaults(suiteName: "voice-tests")!),
                             memory: SongMemoryStore(url: folder.appending(path: "memory.json")), voice: voice)
        model.library.macSongs = [song]
        voice.refresh()
        XCTAssertEqual(MyVoice(url: url).melodies[song.memoryKey]?.title, "Copper Sky")
    }
}
