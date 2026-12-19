import AVFoundation
@testable import Muskey
import XCTest

/// The smart shuffle, the loudness meter and the tags that Analyze saves, which the iPhone shares with the Mac.
final class PlaybackOrderTests: XCTestCase {
    func testSmartShuffleRules() {
        var failures: [String] = []
        SmartShuffle.selfTest { ok, line in if !ok { failures.append(line) } }
        XCTAssertEqual(failures, [])
    }

    /// A long album or playlist reads in hours and days, not in thousands of minutes.
    func testListLengths() {
        var failures: [String] = []
        ListLength.selfTest { ok, line in if !ok { failures.append(line) } }
        XCTAssertEqual(failures, [])
    }

    func testLoudnessMeterMatchesEBUSines() {
        XCTAssertTrue(ReplayGain.selfTest())
    }

    func testKeyNotations() {
        XCTAssertTrue(AnalysisTags.selfTest())
        XCTAssertEqual(MusicKey(AnalysisTags.keyText((10, true)))?.shortName, MusicKey("B♭m")?.shortName)
    }

    /// A song louder than the common level plays quieter, and a quiet one louder only as far as its peak allows.
    func testPlaybackGain() {
        XCTAssertEqual(ReplayGain.playbackGain(loudness: -8, peak: 1), -6, accuracy: 0.001)
        XCTAssertEqual(ReplayGain.playbackGain(loudness: -30, peak: nil), ReplayGain.mostBoost, accuracy: 0.001)
        XCTAssertEqual(ReplayGain.playbackGain(loudness: -20, peak: 0.5), -1 - 20 * log10(0.5), accuracy: 0.001)
        XCTAssertEqual(ReplayGain.playbackGain(loudness: -20, peak: 0.9), 0, accuracy: 0.001, "a quiet song never plays quieter")
    }

    /// The tags of a file of the Muskey folder read back as a song's key, tempo and loudness.
    func testSongTakesAnalysisFromTags() async throws {
        let values = AnalysisTags.Values(key: "Bb", bpm: 72, loudness: -11.5, peak: 0.9)
        let song = Song(id: "local:a.m4a", source: .local(path: "a.m4a"), title: "A", artist: "B", album: "C", trackNumber: 1, discNumber: 1,
                        duration: 200, size: 1).with(values)
        XCTAssertEqual(song.key, "B♭")
        XCTAssertEqual(song.bpm, 72)
        XCTAssertEqual(song.loudness ?? 0, -11.5, accuracy: 0.001)
        XCTAssertEqual(song.shuffleItem.key?.tonic, 10)
    }
}
