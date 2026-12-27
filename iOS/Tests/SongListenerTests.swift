import XCTest
@testable import Muskey

/// The listener on the iPhone against what the Mac measured in the same files. It runs only when the environment names a
/// folder with the model and a folder of songs that Analyze tagged on the Mac:
/// `TEST_RUNNER_MUSKEY_MODELS=… TEST_RUNNER_MUSKEY_SONGS=…`.
final class SongListenerTests: XCTestCase {
    func testTheIPhoneMeasuresSongsAsTheMacDoes() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let models = environment["MUSKEY_MODELS"], let songs = environment["MUSKEY_SONGS"] else { throw XCTSkip("no model or songs named") }
        let folder = LiveModelStore.folder
        LiveModelStore.folder = URL(fileURLWithPath: models)
        defer { LiveModelStore.folder = folder }
        XCTAssertTrue(SongListener.installed)
        let files = try FileManager.default.contentsOfDirectory(at: URL(fileURLWithPath: songs), includingPropertiesForKeys: nil).filter { $0.pathExtension == "m4a" }
        let heads = try XCTUnwrap(SoundHeads.shared)
        for file in files.sorted(by: { $0.path < $1.path }).prefix(6) {
            let tags = try await TagEdit.read(file)
            let mac = try XCTUnwrap(tags.sound.flatMap(SongSound.init(text:)))
            let started = Date()
            let here = try SongListener.listen(to: file).sound
            let likeness = zip(heads.read(mac).direction, heads.read(here).direction).reduce(0) { $0 + $1.0 * $1.1 }
            print(String(format: "LISTENED %@: alike %.4f, danceability %.2f and %.2f, onsets %.2f and %.2f, loudness %.1f and %.1f, singing %.2f and %.2f, %.1f s",
                         file.lastPathComponent, likeness, mac.danceability, here.danceability, mac.onsets, here.onsets, mac.loudness, here.loudness,
                         mac.level("singing"), here.level("singing"), Date().timeIntervalSince(started)))
            XCTAssertGreaterThan(likeness, 0.97)
            XCTAssertEqual(mac.danceability, here.danceability, accuracy: 0.03)
            XCTAssertEqual(mac.onsets, here.onsets, accuracy: 0.1)
            XCTAssertEqual(mac.loudness, here.loudness, accuracy: 0.3)
        }
    }
}
