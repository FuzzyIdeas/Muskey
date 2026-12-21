@testable import Muskey
import XCTest

/// The session view's rules: kinds kept whole, parts that short runs merge into, tracks that Join makes, and playback
/// of only some parts.
@MainActor
final class RecordingSessionTests: XCTestCase {
    private let rate = 48000.0
    private let block = 480
    private var root: URL!
    private var folders: StudioFolders!
    private var savedDefaults: [String: Any] = [:]
    private let defaultsKeys = [LiveRecordingStudio.preRollKey, LiveRecordingStudio.gainKey, LiveRecordingStudio.monitorKey,
                                LiveRecordingStudio.voiceIsolationKey, LiveRecordingStudio.sensitivityKey]

    /// Windows scored by their RMS: music from 0.4, speech from 0.1, then silence.
    private static let byLoudness: @Sendable (UnsafeBufferPointer<Float>) -> WindowScorer.Scores = { samples in
        var squares: Float = 0
        for sample in samples { squares += sample * sample }
        let rms = (squares / Float(max(1, samples.count))).squareRoot()
        if rms >= 0.4 { return (0.95, 0.05, 0) }
        if rms >= 0.1 { return (0.1, 0.9, 0) }
        return (0, 0, 0.9)
    }

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appending(path: "session-tests-\(UUID().uuidString)")
        folders = StudioFolders(projects: root.appending(path: "Projects"), recordings: root.appending(path: "Recordings"))
        try FileManager.default.createDirectory(at: folders.recordings, withIntermediateDirectories: true)
        for key in defaultsKeys { savedDefaults[key] = UserDefaults.standard.object(forKey: key) }
        for key in defaultsKeys { UserDefaults.standard.removeObject(forKey: key) }
        WindowScorer.override = .fake(Self.byLoudness)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
        for key in defaultsKeys { UserDefaults.standard.set(savedDefaults[key], forKey: key) }
        WindowScorer.override = nil
    }

    // MARK: Helpers

    /// A made-up analysis: `runs` of a kind, each `(kind, seconds)`.
    private func analysis(_ runs: [(SoundKind, Double)]) -> RecordingAnalysis {
        var analysis = RecordingAnalysis(rate: rate)
        var i = 0
        for (kind, seconds) in runs {
            for _ in 0 ..< Int(seconds / RecordingAnalysis.cell) {
                analysis.addCell(level: kind == .silence ? -80 : -12)
                let scores: (Float, Float, Float) = switch kind {
                case .music: (0.95, 0.05, 0)
                case .speech: (0.1, 0.9, 0)
                case .noise: (0.1, 0.1, 0)
                case .silence: (0, 0, 0.9)
                }
                analysis.music[i] = scores.0
                analysis.speech[i] = scores.1
                analysis.silence[i] = scores.2
                i += 1
            }
        }
        return analysis
    }

    private func assertRanges(_ ranges: [ClosedRange<Double>], _ expected: [ClosedRange<Double>], accuracy: Double = 0.01,
                              file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(ranges.count, expected.count, "\(ranges)", file: file, line: line)
        for (range, want) in zip(ranges, expected) {
            XCTAssertEqual(range.lowerBound, want.lowerBound, accuracy: accuracy, "\(ranges)", file: file, line: line)
            XCTAssertEqual(range.upperBound, want.upperBound, accuracy: accuracy, "\(ranges)", file: file, line: line)
        }
    }

    private func makeStudio() async -> LiveRecordingStudio {
        let studio = LiveRecordingStudio(output: .manual, folders: folders)
        await studio.startup?.value
        studio.preRoll = 0
        return studio
    }

    /// Records `parts` one after the other, each `(seconds, amplitude)` of a sine.
    private func record(_ studio: LiveRecordingStudio, _ parts: [(Double, Float)]) {
        var bounds: [(end: Int, amplitude: Float)] = []
        var end = 0
        for (seconds, amplitude) in parts {
            end += Int(seconds * rate)
            bounds.append((end, amplitude))
        }
        studio.newRecording()
        studio.record()
        var n = 0
        while n < end {
            let (host, _) = studio.manualRender(block)
            let samples = (0 ..< block).map { k -> Float in
                let amplitude = bounds.first { n + k < $0.end }?.amplitude ?? 0
                return amplitude * Float(sin(2 * .pi * 440 * Double(n + k) / rate))
            }
            studio.manualFeed(samples, host: host)
            n += block
        }
        studio.pause()
        let (host, _) = studio.manualRender(block)
        studio.manualFeed([Float](repeating: 0, count: block), host: host + StudioTransport.ticks(0.2))
    }

    // MARK: Names

    func testTypedNamesStartWithACapital() {
        XCTAssertEqual(RecordingText.capitalized("h", after: ""), "H")
        XCTAssertEqual(RecordingText.capitalized("hallway take", after: ""), "Hallway take")
        // Only the first letter: the rest stays as typed, and a name that starts with a digit or a capital is left alone.
        XCTAssertEqual(RecordingText.capitalized("intro iPhone", after: ""), "Intro iPhone")
        XCTAssertEqual(RecordingText.capitalized("2nd take", after: ""), "2nd take")
        // A letter typed over the whole name starts it again.
        XCTAssertEqual(RecordingText.capitalized("b", after: "Intro"), "B")
        // A lowercase first letter put in front of a name later stays.
        XCTAssertEqual(RecordingText.capitalized("iHallway", after: "Hallway"), "iHallway")
        XCTAssertEqual(RecordingText.capitalized("Hallway t", after: "Hallway "), "Hallway t")
    }

    // MARK: Kinds kept whole

    func testKeptKindsDecideWhatIsKept() {
        var sound = analysis([(.music, 10), (.speech, 10), (.music, 10), (.noise, 10)])
        assertRanges(sound.regions(), [0 ... 10, 20 ... 30])
        sound.keptKinds = [.music, .speech]
        assertRanges(sound.regions(), [0 ... 30])
        // The key is read from the music alone, whatever else is kept.
        assertRanges(sound.musicKept.regions(), [0 ... 10, 20 ... 30])
        sound.keptKinds = []
        XCTAssertTrue(sound.regions().isEmpty)
    }

    func testClearingAKindDropsOnlyTheEditsOverIt() {
        var sound = analysis([(.music, 10), (.speech, 10), (.music, 10)])
        sound.edits = [.init(start: 5, end: 25, include: false)]
        let edits = sound.edits(clearing: .speech)
        XCTAssertEqual(edits.count, 2)
        XCTAssertEqual(edits.first?.start ?? 0, 5, accuracy: 0.01)
        XCTAssertEqual(edits.first?.end ?? 0, 10, accuracy: 0.01)
        XCTAssertEqual(edits.last?.start ?? 0, 20, accuracy: 0.01)
        XCTAssertEqual(edits.last?.end ?? 0, 25, accuracy: 0.01)
        XCTAssertTrue(edits.allSatisfy { !$0.include })
    }

    func testSettingAPartKeepsOrLeavesItOutWhole() {
        var sound = analysis([(.music, 10), (.speech, 10), (.music, 10)])
        sound.set(10 ... 20, included: true)
        assertRanges(sound.regions(), [0 ... 30])
        sound.set(0 ... 10, included: false)
        assertRanges(sound.regions(), [10 ... 30])
    }

    // MARK: Parts

    func testShortRunsMergeIntoThePartsAroundThem() {
        // Speech, a short silence and speech, all left out, are one part of speech.
        let talk = analysis([(.speech, 30), (.silence, 10), (.speech, 30), (.music, 60)])
        let parts = talk.parts(merging: StudioSession.merge)
        XCTAssertEqual(parts.count, 2, "\(parts)")
        XCTAssertEqual(parts.first?.kind, .speech)
        XCTAssertEqual(parts.first?.included, false)
        assertRanges(parts.map(\.range), [0 ... 70, 70 ... 130])

        // A short run between two kept parts stays a part of its own, since it is left out and they are kept.
        let song = analysis([(.music, 60), (.noise, 10), (.music, 60)])
        let songParts = song.parts(merging: StudioSession.merge)
        XCTAssertEqual(songParts.map(\.included), [true, false, true])
        assertRanges(songParts.map(\.range), [0 ... 60, 60 ... 70, 70 ... 130])
    }

    func testASecondTapUndoesTheFirst() throws {
        var song = analysis([(.music, 60), (.noise, 10), (.music, 60)])
        let before = song.included()
        let noise = try XCTUnwrap(song.parts(merging: StudioSession.merge).first { !$0.included })
        song.set(noise.range, included: true)
        // The noise stays a part of its own while it is kept, so the same tap takes it out again, and only it.
        let parts = song.parts(merging: StudioSession.merge)
        XCTAssertEqual(parts.map(\.included), [true, true, true])
        assertRanges(parts.map(\.range), [0 ... 60, 60 ... 70, 70 ... 130])
        song.set(parts[1].range, included: false)
        XCTAssertEqual(song.included(), before)

        // A part kept by a tap is left out by the next one, whole.
        let talk = analysis([(.speech, 30), (.silence, 10), (.speech, 30), (.music, 60)])
        var edited = talk
        edited.set(0 ... 70, included: true)
        XCTAssertEqual(edited.parts(merging: StudioSession.merge).map(\.range), [0 ... 70, 70 ... 130])
        edited.set(0 ... 70, included: false)
        XCTAssertEqual(edited.included(), talk.included())

        // A drag that leaves out the end of a part splits it there.
        var dragged = song
        dragged.set(50 ... 60, included: false)
        let split = dragged.parts(merging: StudioSession.merge)
        assertRanges(split.map(\.range), [0 ... 50, 50 ... 60, 60 ... 70, 70 ... 130])
        XCTAssertEqual(split.map(\.included), [true, false, false, true])
    }

    func testSplitPartCutsAPartInTwoAndEachHalfChangesAlone() {
        var song = analysis([(.music, 60), (.noise, 10), (.music, 60)])
        song.cuts = [StudioSound.cutTime(30.1)]
        let parts = song.parts(merging: StudioSession.merge)
        assertRanges(parts.map(\.range), [0 ... 30, 30 ... 60, 60 ... 70, 70 ... 130])
        XCTAssertEqual(parts.map(\.included), [true, true, false, true])
        // Disabling one half leaves the other half kept.
        song.set(parts[1].range, included: false)
        assertRanges(song.regions(), [0 ... 30, 70 ... 130])
        // Each half is a track of its own, and a cut away from the parts changes nothing.
        let halves = StudioSound.tracks(lanes: [song], kept: [0 ... 60, 70 ... 130], joins: [], splits: [], cuts: [30, 65], names: [])
        XCTAssertEqual(halves.first?.parts, [0 ... 30])
        XCTAssertEqual(halves.dropFirst().first?.parts.first, 30 ... 60)
        XCTAssertEqual(StudioSound.split([0 ... 60, 70 ... 130], at: [30, 65]), [0 ... 30, 30 ... 60, 70 ... 130])
    }

    func testTimeWithNoClipIsNeverKept() {
        var layer = analysis([(.silence, 30)])
        layer.keptKinds = [.music, .silence]
        layer.unrecorded = (0 ..< layer.levels.count).map { $0 < 40 || $0 >= 80 }
        // Only the 10 seconds that were recorded are kept, even with silence kept and a tap over all of it.
        assertRanges(layer.regions(), [10 ... 20])
        layer.set(0 ... 30, included: true)
        assertRanges(layer.regions(), [10 ... 20])
        let main = analysis([(.music, 30)])
        var cut = main
        cut.set(0 ... 15, included: false)
        // The layer doesn't bring back the start that the main lane leaves out.
        assertRanges(StudioSound.kept([cut, layer], in: 0 ... 30), [10 ... 30])
    }

    // MARK: Tracks

    func testJoinMakesOneTrackWithoutTheTimeBetween() {
        let kept: [ClosedRange<Double>] = [0 ... 10, 20 ... 30, 40 ... 50]
        let alone = StudioSound.tracks(kept: kept, joins: [], names: [])
        XCTAssertEqual(alone.map(\.number), [1, 2, 3])
        XCTAssertEqual(alone.map(\.title), ["Track 1", "Track 2", "Track 3"])

        let names = [ProjectName(id: UUID(), time: 45, name: "Solo", track: true),
                     ProjectName(id: UUID(), time: 25, name: "Count-in", track: false)]
        let joined = StudioSound.tracks(kept: kept, joins: [5 ... 25], names: names)
        XCTAssertEqual(joined.count, 2)
        XCTAssertEqual(joined[0].parts, [0 ... 10, 20 ... 30])
        XCTAssertEqual(joined[0].range, 0 ... 30)
        XCTAssertEqual(joined[0].length, 20, accuracy: 0.01)
        XCTAssertTrue(joined[0].joined)
        XCTAssertNil(joined[0].name)
        XCTAssertEqual(joined[1].title, "Solo")
        XCTAssertEqual(joined[1].number, 2)
        // A part's name is only a part's name.
        XCTAssertEqual(StudioSound.partName(20 ... 30, names: names), "Count-in")
        XCTAssertNil(StudioSound.partName(40 ... 50, names: names))
    }

    // MARK: Tracks found in the playing

    /// Makes the quiet cells in `range` (in seconds) a rest inside the playing: under the silence level, with the
    /// classifier still hearing music.
    private func makeRest(_ analysis: inout RecordingAnalysis, _ range: Range<Double>) {
        for i in Int(range.lowerBound / RecordingAnalysis.cell) ..< Int(range.upperBound / RecordingAnalysis.cell) {
            analysis.music[i] = 0.8
            analysis.silence[i] = 0.2
        }
    }

    private func tracks(_ sound: RecordingAnalysis, splits: [Double] = []) -> [StudioTrack] {
        StudioSound.tracks(lanes: [sound], kept: sound.regions(), joins: [], splits: splits, names: [])
    }

    func testRestsInsideThePlayingStayInThePart() {
        var sound = analysis([(.music, 10), (.silence, 5), (.music, 10), (.silence, 5), (.music, 10)])
        assertRanges(sound.regions(), [0 ... 10, 15 ... 25, 30 ... 40])
        // Notes dying away under the silence level, which the classifier still scores as music.
        makeRest(&sound, 10 ..< 15)
        assertRanges(sound.regions(), [0 ... 25, 30 ... 40])
        // The session view's parts are cut from the same rule, so what it shows is what plays.
        XCTAssertEqual(sound.parts(merging: StudioSession.merge).filter(\.included).map(\.range), [0 ... 25, 30 ... 40])
        // Longer than 8 seconds, it is a pause.
        var long = analysis([(.music, 10), (.silence, 10), (.music, 10)])
        makeRest(&long, 10 ..< 20)
        assertRanges(long.regions(), [0 ... 10, 20 ... 30])
        // Talk in it makes it a pause too.
        var talk = analysis([(.music, 10), (.speech, 2), (.silence, 3), (.music, 10)])
        makeRest(&talk, 12 ..< 15)
        assertRanges(talk.regions(), [0 ... 10, 15 ... 25])
    }

    /// Gives the cells in `range` (in seconds) the scores of voices without instruments, which sound like talk and like
    /// music at once.
    private func makeSinging(_ analysis: inout RecordingAnalysis, _ range: Range<Double>, music: Float = 0.4, speech: Float = 0.8) {
        for i in Int(range.lowerBound / RecordingAnalysis.cell) ..< Int(range.upperBound / RecordingAnalysis.cell) {
            analysis.music[i] = music
            analysis.speech[i] = speech
        }
    }

    func testVersesThatSoundLikeTalkStayInTheSong() {
        // Two songs without instruments, with verses that score higher as speech, and talk between the songs.
        var sound = analysis([(.music, 40), (.speech, 6), (.music, 40), (.speech, 12), (.music, 30), (.speech, 10), (.music, 30)])
        makeSinging(&sound, 40 ..< 46)
        makeSinging(&sound, 128 ..< 138)
        assertRanges(sound.regions(), [0 ... 86, 98 ... 168])
        XCTAssertEqual(tracks(sound).map(\.parts.count), [1, 1])
        // Three seconds of plain talk inside a stretch of singing still make it a pause.
        var talk = analysis([(.music, 40), (.speech, 13), (.music, 40)])
        makeSinging(&talk, 40 ..< 45)
        makeSinging(&talk, 48 ..< 53)
        XCTAssertEqual(tracks(talk).count, 2)
    }

    func testTalkOverAQuietInstrumentIsNoSinging() {
        var sound = analysis([(.music, 40), (.speech, 10), (.music, 40)])
        makeSinging(&sound, 40 ..< 50, music: 0.27, speech: 0.95)
        assertRanges(sound.regions(), [0 ... 40, 50 ... 90])
        // A higher Speech takes singing that sounds like talk as talk, and a lower one keeps more of it.
        makeSinging(&sound, 40 ..< 50)
        assertRanges(sound.regions(), [0 ... 90])
        sound.sensitivity.speech = 0.8
        assertRanges(sound.regions(), [0 ... 40, 50 ... 90])
    }

    func testNoiseBetweenPartsIsNoSinging() {
        assertRanges(analysis([(.music, 40), (.noise, 5), (.music, 40)]).regions(), [0 ... 40, 45 ... 85])
    }

    func testTracksBreakOnlyAtRealPauses() {
        // Noodling for 30 seconds, a pause of a few seconds, then a song: two tracks.
        XCTAssertEqual(tracks(analysis([(.music, 30), (.silence, 6), (.music, 70)])).map(\.parts.count), [1, 1])
        // Three seconds of quiet between two halves of a song keep it one track, without the quiet.
        let song = tracks(analysis([(.music, 60), (.silence, 3), (.music, 60)]))
        XCTAssertEqual(song.map(\.parts.count), [2])
        XCTAssertEqual(song[0].length, 120, accuracy: 0.01)
        // Six seconds of handling noise are no pause either.
        XCTAssertEqual(tracks(analysis([(.music, 40), (.noise, 6), (.music, 40)])).count, 1)
        // A few words between takes are.
        XCTAssertEqual(tracks(analysis([(.music, 40), (.speech, 3), (.music, 40)])).count, 2)
    }

    func testNoTrackIsAFewSecondsLong() {
        // An 8 second bit between two songs joins one of them.
        let bit = tracks(analysis([(.music, 40), (.silence, 6), (.music, 8), (.silence, 6), (.music, 40)]))
        XCTAssertEqual(bit.count, 2)
        XCTAssertEqual(bit.map(\.parts.count).reduce(0, +), 3)
        XCTAssertTrue(bit.allSatisfy { $0.length >= StudioSession.shortestTrack }, "\(bit.map(\.length))")
        // A 20 second take joins the song across the shorter pause.
        let take = tracks(analysis([(.music, 60), (.silence, 6), (.music, 20), (.silence, 25), (.music, 60)]))
        XCTAssertEqual(take.map(\.length), [80, 60])
        // Between long silences, it stays a track of its own.
        let alone = tracks(analysis([(.music, 60), (.silence, 25), (.music, 20), (.silence, 25), (.music, 60)]))
        XCTAssertEqual(alone.map(\.length), [60, 20, 60])
        // Many short bits in a row, with pauses between them, make one track rather than many.
        var runs: [(SoundKind, Double)] = []
        for _ in 0 ..< 8 { runs += [(.music, 5), (.silence, 5)] }
        XCTAssertEqual(tracks(analysis(runs)).count, 1)
    }

    func testSplitBreaksAtTheLongestPause() throws {
        let sound = analysis([(.music, 40), (.silence, 3), (.music, 40), (.noise, 2.5), (.music, 40)])
        let track = try XCTUnwrap(tracks(sound).first)
        XCTAssertEqual(track.parts.count, 3)
        let cut = try XCTUnwrap(StudioSound.splitTime(of: track, lanes: [sound]))
        XCTAssertEqual(cut, 41.5, accuracy: 0.01)
        XCTAssertEqual(tracks(sound, splits: [cut]).map(\.parts.count), [1, 2])
    }

    // MARK: Playing some parts

    func testPlayOnlySkipsTheTimeBetweenTheParts() async throws {
        let studio = await makeStudio()
        // Loud, quiet, loud: two seconds each.
        record(studio, [(2, 0.6), (2, 0.2), (2, 0.6)])
        XCTAssertEqual(studio.duration, 6, accuracy: 0.05)

        studio.play(only: [0 ... 2, 4 ... 6], from: nil)
        XCTAssertEqual(studio.state, .playing)
        var peaks: [Float] = []
        var blocks = 0
        while studio.state == .playing, blocks < Int(10 * rate) / block {
            let (_, samples) = studio.manualRender(block)
            peaks.append(samples.map(abs).max() ?? 0)
            blocks += 1
        }
        XCTAssertEqual(studio.state, .paused, "playback stops after the last part")
        let played = Double(peaks.count * block) / rate
        XCTAssertEqual(played, 4, accuracy: 0.1, "only the two loud seconds play")
        // The quiet part between them never plays: every block is loud, or fades at a cut.
        let quiet = peaks.dropFirst(2).dropLast(4).filter { $0 > 0.1 && $0 < 0.35 }
        XCTAssertLessThanOrEqual(quiet.count, 2, "\(quiet)")

        // From a time inside the left-out part, playback starts at the next part.
        studio.play(only: [0 ... 2, 4 ... 6], from: 3)
        XCTAssertEqual(studio.position, 4, accuracy: 0.05)
        studio.pause()
        // Play goes back to the whole recording.
        studio.seek(to: 2.5)
        studio.play()
        for _ in 0 ..< Int(0.5 * rate) / block { _ = studio.manualRender(block) }
        let (_, quietSamples) = studio.manualRender(block)
        XCTAssertEqual(quietSamples.map(abs).max() ?? 0, 0.2, accuracy: 0.05)
        studio.pause()
    }

    /// The loudest sample of each block rendered over `seconds`, while the studio plays.
    private func peaks(_ studio: LiveRecordingStudio, seconds: Double) -> [Float] {
        var peaks: [Float] = []
        for _ in 0 ..< Int(seconds * rate) / block where studio.state == .playing {
            let (_, samples) = studio.manualRender(block)
            peaks.append(samples.map(abs).max() ?? 0)
        }
        return peaks
    }

    /// A recording of three parts told apart by their loudness, with the first and the last kept.
    private func keptRecording() async throws -> (LiveRecordingStudio, UUID) {
        let studio = await makeStudio()
        record(studio, [(2, 0.6), (2, 0.2), (2, 0.35)])
        let lane = try XCTUnwrap(studio.lanes.first?.id)
        studio.setPart(of: lane, 0 ... 6, kept: false)
        studio.setPart(of: lane, 0 ... 2, kept: true)
        studio.setPart(of: lane, 4 ... 6, kept: true)
        assertRanges(studio.kept, [0 ... 2, 4 ... 6])
        return (studio, lane)
    }

    func testAnEndMovedWhilePlayingSkipsTheTimeLeftOut() async throws {
        let (studio, lane) = try await keptRecording()
        studio.playKept(from: 0)
        XCTAssertEqual(studio.state, .playing)
        XCTAssertTrue(peaks(studio, seconds: 1).allSatisfy { $0 > 0.5 }, "the first part plays")
        // The end of the first part moves before the playhead: playback goes on at the next kept part.
        studio.moveEdge(of: lane, part: 0 ... 2, start: false, to: 0.5)
        let after = peaks(studio, seconds: 4)
        XCTAssertEqual(studio.state, .paused, "playback stops after the last part")
        XCTAssertEqual(Double(after.count * block) / rate, 2, accuracy: 0.1, "only the last part plays")
        XCTAssertEqual(after.dropFirst().filter { $0 > 0.5 }.count, 0, "the time left out never plays: \(after.prefix(8))")
    }

    func testASeekIntoTimeLeftOutWhilePlayingGoesOnAtTheNextPart() async throws {
        let (studio, lane) = try await keptRecording()
        studio.playKept(from: 0)
        _ = peaks(studio, seconds: 0.2)
        studio.moveEdge(of: lane, part: 0 ... 2, start: false, to: 1)
        studio.seek(to: 1.5)
        let after = peaks(studio, seconds: 0.5)
        XCTAssertEqual(after.dropFirst().filter { $0 > 0.5 }.count, 0, "the playhead skips 1 to 2 s: \(after.prefix(8))")
        XCTAssertEqual(studio.position, 4.5, accuracy: 0.05)
        studio.pause()
    }

    func testTheLoopPlaysItsKeptTimeOverAndOver() async throws {
        let (studio, lane) = try await keptRecording()
        studio.loop = 1 ... 5
        studio.playKept(from: 0)
        // The kept time inside the loop: 1 to 2 s and 4 to 5 s, again and again.
        let looped = peaks(studio, seconds: 6)
        XCTAssertEqual(studio.state, .playing, "the loop never ends")
        XCTAssertEqual(Double(looped.filter { $0 > 0.5 }.count * block) / rate, 3, accuracy: 0.2, "three passes of 1 to 2 s")
        XCTAssertEqual(looped.filter { $0 > 0.1 && $0 < 0.25 }.count, 0, "the part left out never plays")
        // A loop over time that is all left out plays whole.
        studio.loop = 2.5 ... 3.5
        let middle = peaks(studio, seconds: 2)
        XCTAssertEqual(studio.state, .playing)
        XCTAssertGreaterThan(middle.dropFirst(2).filter { $0 > 0.1 && $0 < 0.25 }.count, middle.count / 2)
        // Without the loop, playback goes on to the end of the kept parts and stops.
        studio.loop = nil
        _ = peaks(studio, seconds: 5)
        XCTAssertEqual(studio.state, .paused)
        // Nothing kept while playing: playback stops.
        studio.playKept(from: 0)
        XCTAssertEqual(studio.state, .playing)
        studio.setPart(of: lane, 0 ... 6, kept: false)
        XCTAssertEqual(studio.state, .paused)
    }

    func testRepeatingRangesWrapAndEmptyOnesEnd() {
        let transport = StudioTransport(rate: rate)
        transport.schedule(StudioProgram(generation: 1, running: true, start: 0, loop: nil, stopAt: 100, ranges: [0 ..< 100], repeats: true,
                                         lanes: [], clips: []))
        transport.render(nil, count: 512, host: 0)
        XCTAssertFalse(transport.position.ended)
        XCTAssertEqual(transport.position.pass, 5)
        XCTAssertEqual(transport.position.frame, 12)
        // Ranges that hold no frames end playback instead of looping forever.
        transport.schedule(StudioProgram(generation: 2, running: true, start: 0, loop: nil, stopAt: 10, ranges: [10 ..< 10], repeats: true,
                                         lanes: [], clips: []))
        transport.render(nil, count: 512, host: 0)
        XCTAssertTrue(transport.position.ended)
        // New ranges that leave out the frame playing: it moves on to the next one, in the same generation.
        transport.schedule(StudioProgram(generation: 3, running: true, start: 0, loop: nil, stopAt: 2000, ranges: [0 ..< 1000], lanes: [],
                                         clips: []))
        transport.render(nil, count: 100, host: 0)
        transport.schedule(StudioProgram(generation: nil, running: true, start: 0, loop: nil, stopAt: 2000, ranges: [0 ..< 50, 500 ..< 1000],
                                         lanes: [], clips: []))
        transport.render(nil, count: 10, host: 0)
        XCTAssertEqual(transport.position.frame, 510)
        XCTAssertEqual(transport.position.generation, 3)
    }

    func testKeptPlayInsideTheLoop() {
        let kept: [ClosedRange<Double>] = [0 ... 2, 4 ... 6]
        XCTAssertEqual(StudioSound.keptPlay(kept: kept, loop: nil).ranges, kept)
        XCTAssertFalse(StudioSound.keptPlay(kept: kept, loop: nil).repeats)
        XCTAssertEqual(StudioSound.keptPlay(kept: kept, loop: 1 ... 5).ranges, [1 ... 2, 4 ... 5])
        XCTAssertTrue(StudioSound.keptPlay(kept: kept, loop: 1 ... 5).repeats)
        XCTAssertEqual(StudioSound.keptPlay(kept: kept, loop: 2.5 ... 3).ranges, [2.5 ... 3], "a loop over time left out plays whole")
    }

    func testKindsJoinsAndNamesAreSaved() async throws {
        let studio = await makeStudio()
        record(studio, [(35, 0.6), (12, 0.2), (35, 0.6)])
        XCTAssertEqual(studio.tracks.count, 2)
        let lane = try XCTUnwrap(studio.lanes.first?.id)
        let id = try XCTUnwrap(studio.recordingID.flatMap(UUID.init(uuidString:)))
        // Each change is written to the project file as it happens, without anything else saving it.
        func saved() throws -> ProjectState { try XCTUnwrap(RecordingProjectFile.load(folders.project(id))).state }

        studio.joinTrack(at: 1)
        XCTAssertEqual(studio.tracks.count, 1)
        XCTAssertEqual(studio.tracks.first?.parts.count, 2)
        XCTAssertEqual(try saved().joins?.count, 1)
        studio.setName("Warm-up", at: 1, track: true)
        XCTAssertEqual(studio.tracks.first?.title, "Warm-up")
        XCTAssertEqual(try saved().names?.first?.name, "Warm-up")
        studio.splitTrack(at: 1)
        XCTAssertEqual(studio.tracks.count, 2)
        XCTAssertEqual(studio.tracks.first?.title, "Warm-up")
        XCTAssertEqual(try saved().joins ?? [], [])
        XCTAssertEqual(try saved().splits?.count, 1)
        XCTAssertEqual(try saved().names?.first?.name, "Warm-up")

        studio.setKept(.speech, true)
        XCTAssertTrue(studio.keptKinds.contains(.speech))
        XCTAssertEqual(studio.tracks.count, 1, "the speech between them is kept too")
        XCTAssertEqual(try saved().keptKinds, [.music, .speech])
        // A tap on the speech leaves it out again, while speech stays kept elsewhere.
        studio.setPart(of: lane, 35 ... 47, kept: false)
        XCTAssertEqual(studio.tracks.count, 2)
        // Turning a kind on or off drops the taps on its parts.
        studio.setKept(.speech, false)
        XCTAssertEqual(try saved().keptKinds, [.music])
        studio.setKept(.speech, true)
        XCTAssertEqual(studio.tracks.count, 1)
        let state = try saved()
        XCTAssertEqual(state.keptKinds, [.music, .speech])
        XCTAssertEqual(state.lanes.first?.edits ?? [], [])
    }

    // MARK: Enabled view

    func testTheEnabledViewClosesTheGaps() {
        let map = SessionMap(enabled: [10 ... 20, 30 ... 45], duration: 60)
        XCTAssertFalse(map.whole)
        XCTAssertEqual(map.duration, 25, accuracy: 0.001)
        XCTAssertEqual(map.gaps.map(\.range), [0 ... 10, 20 ... 30, 45 ... 60])
        XCTAssertEqual(map.gaps.map(\.at), [0, 10, 25])
        XCTAssertEqual(map.shown(15), 5, accuracy: 0.001)
        XCTAssertEqual(map.shown(35), 15, accuracy: 0.001)
        // Disabled time shows at its gap.
        XCTAssertEqual(map.shown(25), 10, accuracy: 0.001)
        XCTAssertEqual(map.shown(50), 25, accuracy: 0.001)
        XCTAssertEqual(map.time(5), 15, accuracy: 0.001)
        XCTAssertEqual(map.time(12), 32, accuracy: 0.001)
        // A line that crosses a gap holds the time on both sides of it.
        let pieces = map.pieces(from: 8, to: 14)
        XCTAssertEqual(pieces.map(\.range), [18 ... 20, 30 ... 34])
        XCTAssertEqual(pieces.map(\.start), [8, 10])
        // With All, every second shows where it is.
        let whole = SessionMap(duration: 60)
        XCTAssertEqual(whole.shown(37), 37)
        XCTAssertEqual(whole.time(37), 37)
        XCTAssertTrue(whole.gaps.isEmpty)
        // Nothing enabled: nothing shows, and the whole recording is one gap.
        let none = SessionMap(enabled: [], duration: 60)
        XCTAssertEqual(none.duration, 0)
        XCTAssertEqual(none.gaps.map(\.range), [0 ... 60])
    }

    // MARK: Next and the loupe

    func testNextGoesToTheNextPartOfAKind() {
        let sound = analysis([(.music, 60), (.speech, 60), (.music, 60), (.speech, 60), (.music, 60)])
        let snapshot = SessionSnapshot(analysis: sound, tracks: [], duration: 300)
        XCTAssertEqual(snapshot.nextPart(of: .speech, after: 0), 60)
        XCTAssertEqual(snapshot.nextPart(of: .speech, after: 60), 180)
        // After the last one, Next starts over at the first.
        XCTAssertEqual(snapshot.nextPart(of: .speech, after: 200), 60)
        XCTAssertNil(snapshot.nextPart(of: .noise, after: 0))
    }

    func testAnEdgeComesToRestOnASilentQuarterSecond() {
        let sound = analysis([(.music, 10), (.silence, 1), (.music, 10)])
        let snapshot = SessionSnapshot(analysis: sound, tracks: [], duration: 21)
        XCTAssertEqual(snapshot.quietEdge(near: 9, reach: 2), 10, accuracy: 0.001)
        XCTAssertEqual(snapshot.quietEdge(near: 10.5, reach: 2), 10.5, accuracy: 0.001)
        // No silence within reach: the edge stays where the finger put it.
        XCTAssertEqual(snapshot.quietEdge(near: 4, reach: 2), 4, accuracy: 0.001)
        XCTAssertEqual(RecordingText.quarters(192.25), "3:12.25")
        XCTAssertEqual(RecordingText.quarters(60), "1:00.00")
    }

    // MARK: Range

    func testARangeKeepsItsEndsInOrder() {
        XCTAssertEqual(SessionState.moved(10 ... 20, start: true, to: 5), 5 ... 20)
        XCTAssertEqual(SessionState.moved(10 ... 20, start: false, to: 30), 10 ... 30)
        // An end dragged past the other one swaps them.
        XCTAssertEqual(SessionState.moved(10 ... 20, start: true, to: 25), 20 ... 25)
        // A range is a quarter second at least.
        XCTAssertEqual(SessionState.moved(10 ... 20, start: true, to: 20), 20 ... 20.25)
    }

    func testARangeEnablesOrDisablesEverythingInIt() {
        var sound = analysis([(.music, 30), (.speech, 30), (.music, 30), (.silence, 30), (.music, 30)])
        assertRanges(sound.regions(), [0 ... 30, 60 ... 90, 120 ... 150])
        // A range across lines and kinds, from the middle of one part to the middle of another.
        sound.set(15 ... 135, included: true)
        assertRanges(sound.regions(), [0 ... 150])
        sound.set(45 ... 105, included: false)
        assertRanges(sound.regions(), [0 ... 45, 105 ... 150])
    }

    // MARK: Markers

    func testAPartShowsTheNameOfItsFirstNamedMarker() {
        let markers = [StudioMarker(id: UUID(), time: 12), StudioMarker(id: UUID(), time: 15, name: "Verse"),
                       StudioMarker(id: UUID(), time: 18, name: "Chorus"), StudioMarker(id: UUID(), time: 40, name: "  ")]
        XCTAssertEqual(StudioSound.markerName(10 ... 30, markers: markers), "Verse")
        XCTAssertNil(StudioSound.markerName(30 ... 50, markers: markers), "an empty name names nothing")
        XCTAssertNil(StudioSound.markerName(0 ... 10, markers: markers))
    }

    func testMarkerNamesAreSaved() async throws {
        let studio = await makeStudio()
        record(studio, [(4, 0.6), (3, 0.2), (4, 0.6)])
        let id = try XCTUnwrap(studio.recordingID.flatMap(UUID.init(uuidString:)))
        func saved() throws -> ProjectState { try XCTUnwrap(RecordingProjectFile.load(folders.project(id))).state }
        let marker = try XCTUnwrap(studio.addMarker(at: 1))
        studio.nameMarker(marker.id, "  Warm-up ")
        XCTAssertEqual(studio.markers.first?.name, "Warm-up")
        XCTAssertEqual(try saved().markers?.first?.name, "Warm-up")
        let part = try XCTUnwrap(studio.tracks.first?.range)
        XCTAssertEqual(StudioSound.markerName(part, markers: studio.markers), "Warm-up")
        studio.nameMarker(marker.id, "")
        XCTAssertNil(studio.markers.first?.name)
        XCTAssertNil(try saved().markers?.first?.name)
    }
}
