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

    /// An iPhone and a TV of different versions read each other's messages.
    func testTVListIsOptional() throws {
        var lines = TVHandoff.Lines()
        let old = #"{"version":1,"queue":{"hasPrevious":false,"hasNext":true,"canShuffle":true,"shuffled":false}}"# + "\n"
        XCTAssertNil(try XCTUnwrap(lines.append(Data(old.utf8))?.first?.queue).next)
        var queue = TVHandoff.Queue(hasNext: true)
        queue.entry = "1"
        queue.next = [TVHandoff.Following(id: "b", song: TVHandoff.Song(entry: "2", title: "B", artist: "", album: "", duration: 3, ext: nil, cover: nil, key: nil, bpm: nil))]
        let sent = try XCTUnwrap(TVHandoff.encode(TVHandoff.Message(queue: queue)))
        XCTAssertEqual(lines.append(sent)?.first?.queue, queue)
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
        XCTAssertEqual(ReplayGain.playbackGain(loudness: -20, peak: 0.5), 6, accuracy: 0.001)
        XCTAssertEqual(ReplayGain.playbackGain(loudness: -22, peak: 1), ReplayGain.mostLimited - 1, accuracy: 0.001, "the limiter holds only so much")
        XCTAssertEqual(ReplayGain.playbackGain(loudness: -20, peak: 3), 0, accuracy: 0.001, "a quiet song never plays quieter")
    }

    /// One artist's album keeps the levels that it was mastered at, and each song of a mix gets its own.
    func testSongsMasteredTogether() {
        func song(_ artist: String) -> Song {
            Song(id: "local:\(artist).m4a", source: .local(path: "\(artist).m4a"), title: "A", artist: artist, album: "Summer mix", trackNumber: 1,
                 discNumber: 1, duration: 200, size: 1)
        }
        func album(_ artists: String..., shelf: AlbumShelf? = nil) -> Album {
            Album(id: "a", title: "Summer mix", artist: "Mara Lind", songs: artists.map(song), shelf: shelf)
        }
        XCTAssertTrue(album("Mara Lind", "Mara Lind feat. Ada Quill").masteredTogether)
        XCTAssertFalse(album("Mara Lind", "Hollis Reed").masteredTogether)
        XCTAssertFalse(album("Mara Lind", shelf: .singles).masteredTogether)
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
