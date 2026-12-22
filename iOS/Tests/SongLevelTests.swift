@testable import Muskey
import XCTest

final class SongLevelTests: XCTestCase {
    private func song(_ n: Int, _ artist: String, _ loudness: Double?) -> Song {
        Song(id: "\(n)", source: .local(path: "\(n).m4a"), title: "Song \(n)", artist: artist, album: "Low Tide", trackNumber: n, discNumber: 1,
             duration: 200, size: 0, key: nil, bpm: nil, loudness: loudness, peak: 0.5, melodyLow: nil, melodyHigh: nil, contentHash: nil,
             untagged: false, albumFromFolder: false, downloadedAlone: false, added: nil)
    }

    func testAlbumsShareALevelAndMixesDoNot() throws {
        let own = [song(1, "Mara Lind", -8), song(2, "Mara Lind", -12)]
        let mix = [song(1, "Mara Lind", -8), song(2, "Hollis Reed", -12)]
        let record = Album(id: "a", title: "Low Tide", artist: "Mara Lind", songs: own)
        let mixed = Album(id: "b", title: "Low Tide", artist: "Mara Lind", songs: mix)
        XCTAssertEqual(ReplayGain.level(of: own[0], playedIn: record), ReplayGain.level(of: own[1], playedIn: record))
        XCTAssertLessThan(try XCTUnwrap(ReplayGain.level(of: mix[0], playedIn: mixed)), try XCTUnwrap(ReplayGain.level(of: mix[1], playedIn: mixed)))
        XCTAssertEqual(try XCTUnwrap(ReplayGain.level(of: own[0], playedIn: nil)), Float(pow(10, -6.0 / 20)), accuracy: 0.001)
        XCTAssertNil(ReplayGain.level(of: song(3, "Mara Lind", nil), playedIn: nil))
    }

    /// The TV reads the level of a play and of a message, and a message of an older iPhone, which has none.
    func testLevelReachesTheTV() throws {
        let message = TVHandoff.Message(level: TVHandoff.Level(on: true, gain: 0.5))
        let data = try XCTUnwrap(TVHandoff.encode(message))
        XCTAssertEqual(try JSONDecoder().decode(TVHandoff.Message.self, from: data).level, TVHandoff.Level(on: true, gain: 0.5))
        let older = try XCTUnwrap(TVHandoff.encode(TVHandoff.Message(control: .play)))
        XCTAssertNil(try JSONDecoder().decode(TVHandoff.Message.self, from: older).level)
    }
}
