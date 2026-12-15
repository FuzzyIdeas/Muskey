@testable import Muskey
import XCTest

/// The marks of everyday sounds: which windows of the classifier get one, how neighbouring windows become one mark,
/// how a lane moves a clip's marks into the recording's time, and older files that have no marks.
final class RecordingSoundMarksTests: XCTestCase {
    private let rate = 48000.0

    // MARK: Picking a sound

    func testSurestEverydaySoundIsPickedByItsGroup() {
        let picked = RecordingAnalysis.sound([("speech", 0.3), ("dog_bark", 0.86), ("door_bell", 0.81), ("music", 0.1)])
        XCTAssertEqual(picked?.sound, "dog")
        XCTAssertEqual(picked?.confidence ?? 0, 0.86, accuracy: 0.0001)
    }

    func testUnsureSoundsAndOtherLabelsAreLeftOut() {
        XCTAssertNil(RecordingAnalysis.sound([("dog_bark", 0.6)]), "below the confidence for a mark")
        XCTAssertNil(RecordingAnalysis.sound([("speech", 0.95), ("guitar", 0.9)]), "speech and music are kinds, not marks")
        XCTAssertNil(RecordingAnalysis.sound([("chainsaw", 0.99)]), "not one of the everyday sounds")
    }

    func testSoundUnderLouderMusicIsLeftOut() {
        // A drum hit can score as a knock: the knock has to be surer than the music around it.
        XCTAssertNil(RecordingAnalysis.sound([("knock", 0.82), ("drum_kit", 0.9)]))
        XCTAssertEqual(RecordingAnalysis.sound([("knock", 0.92), ("drum_kit", 0.5)])?.sound, "door")
    }

    func testEveryGroupedLabelIsAnEverydaySound() {
        for label in RecordingAnalysis.soundGroups.keys {
            XCTAssertFalse(RecordingAnalysis.musicLabels.contains(label), label)
            XCTAssertFalse(RecordingAnalysis.speechLabels.contains(label), label)
        }
    }

    // MARK: Merging

    func testNeighbouringWindowsOfOneSoundAreOneMark() {
        var analysis = RecordingAnalysis(rate: rate)
        // The middle halves of 1.5 second windows that start every 0.75 seconds.
        analysis.hear("dog", confidence: 0.82, from: 10.375, to: 11.125)
        analysis.hear("dog", confidence: 0.9, from: 11.125, to: 11.875)
        // One window missed in between still joins.
        analysis.hear("dog", confidence: 0.85, from: 12.625, to: 13.375)
        XCTAssertEqual(analysis.sounds, [RecordingAnalysis.Sound(sound: "dog", start: 10.375, end: 13.375, confidence: 0.9)])
    }

    func testOtherSoundsAndFarWindowsAreMarksOfTheirOwn() {
        var analysis = RecordingAnalysis(rate: rate)
        analysis.hear("dog", confidence: 0.9, from: 10, to: 10.75)
        analysis.hear("doorbell", confidence: 0.88, from: 10.75, to: 11.5)
        analysis.hear("dog", confidence: 0.9, from: 11.5, to: 12.25)
        analysis.hear("dog", confidence: 0.9, from: 30, to: 30.75)
        XCTAssertEqual(analysis.sounds?.map(\.sound), ["dog", "doorbell", "dog"])
        XCTAssertEqual(analysis.sounds?.first?.end, 12.25, "the dog around the doorbell is one mark")
        XCTAssertEqual(analysis.sounds?.last?.start, 30)
    }

    func testMergedSortsAndJoinsMarksFromSeveralPlaces() {
        let marks = RecordingAnalysis.merged([
            .init(sound: "cat", start: 40, end: 41, confidence: 0.8),
            .init(sound: "dog", start: 5, end: 6, confidence: 0.8),
            .init(sound: "dog", start: 6.5, end: 7, confidence: 0.95),
        ])
        XCTAssertEqual(marks, [.init(sound: "dog", start: 5, end: 7, confidence: 0.95), .init(sound: "cat", start: 40, end: 41, confidence: 0.8)])
    }

    // MARK: Files

    func testOlderFilesDecodeWithoutMarks() throws {
        let json = """
        {"rate":48000,"levels":[-12,-14],"music":[0.9,0.9],"speech":[0.1,0.1],"silence":[0,0],
         "sensitivity":{"silence":0.5,"noise":0.5,"speech":0.5},"edits":[]}
        """
        let analysis = try JSONDecoder().decode(RecordingAnalysis.self, from: Data(json.utf8))
        XCTAssertNil(analysis.sounds)
        XCTAssertEqual(analysis.levels.count, 2)
    }

    func testMarksSurviveSaving() throws {
        var analysis = RecordingAnalysis(rate: rate)
        analysis.addCell(level: -12)
        analysis.hear("phone", confidence: 0.84, from: 0, to: 0.75)
        let decoded = try JSONDecoder().decode(RecordingAnalysis.self, from: JSONEncoder().encode(analysis))
        XCTAssertEqual(decoded.sounds, analysis.sounds)
    }

    // MARK: Lanes

    func testLaneMovesClipMarksIntoTheRecordingsTime() {
        // The clip's second 20 to 50 plays at 100 to 130 in the recording.
        let piece = LanePiece(clip: UUID(), file: "a.f32", start: Int64(100 * rate), offset: Int64(20 * rate), frames: Int64(30 * rate), fresh: false)
        let marks: [RecordingAnalysis.Sound] = [
            .init(sound: "dog", start: 5, end: 6, confidence: 0.9),
            .init(sound: "door", start: 19, end: 21, confidence: 0.9),
            .init(sound: "cat", start: 30, end: 31, confidence: 0.9),
            .init(sound: "phone", start: 60, end: 61, confidence: 0.9),
        ]
        let moved = StudioSound.sounds(marks, in: piece, rate: rate, until: 200)
        XCTAssertEqual(moved, [.init(sound: "door", start: 100, end: 101, confidence: 0.9), .init(sound: "cat", start: 110, end: 111, confidence: 0.9)])
    }

    func testLaneTakesTheMarksOfEachOfItsClips() {
        var first = RecordingAnalysis(rate: rate), second = RecordingAnalysis(rate: rate)
        for _ in 0 ..< 40 {
            first.addCell(level: -20)
            second.addCell(level: -20)
        }
        first.hear("dog", confidence: 0.9, from: 8, to: 9.5)
        second.hear("dog", confidence: 0.9, from: 0, to: 1)
        second.hear("cat", confidence: 0.9, from: 5, to: 6)
        let pieces = [
            LanePiece(clip: UUID(), file: "a.f32", start: 0, offset: 0, frames: Int64(10 * rate), fresh: false),
            LanePiece(clip: UUID(), file: "b.f32", start: Int64(10 * rate), offset: 0, frames: Int64(10 * rate), fresh: false),
        ]
        let lane = StudioSound.lane(pieces, rate: rate, cells: StudioSound.cells(20), sensitivity: RecordingSensitivity(), edits: []) { file in
            file == "a.f32" ? first : second
        }
        // The dog at the end of the first clip and the one at the start of the second are one mark.
        XCTAssertEqual(lane.sounds, [.init(sound: "dog", start: 8, end: 11, confidence: 0.9), .init(sound: "cat", start: 15, end: 16, confidence: 0.9)])
    }

    func testLaneWithoutMarksHasNone() {
        var clip = RecordingAnalysis(rate: rate)
        for _ in 0 ..< 8 { clip.addCell(level: -20) }
        let piece = LanePiece(clip: UUID(), file: "a.f32", start: 0, offset: 0, frames: Int64(2 * rate), fresh: false)
        let lane = StudioSound.lane([piece], rate: rate, cells: StudioSound.cells(2), sensitivity: RecordingSensitivity(), edits: []) { _ in clip }
        XCTAssertNil(lane.sounds)
    }
}
