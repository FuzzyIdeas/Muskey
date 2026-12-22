import AppIntents
@testable import Muskey
import XCTest

/// What Siri is asked to play, and the music that Muskey finds for it.
@MainActor
final class VoiceRequestTests: XCTestCase {
    func testWords() {
        for words in ["", "something", "Something", "play something", "some music", "music", "something on Muskey", "Muskey", "a random album"] {
            XCTAssertNil(VoiceRequest(words).name, words)
        }
        XCTAssertEqual(VoiceRequest("Harbour Lights").name, "harbour lights")
        XCTAssertEqual(VoiceRequest("play Harbour Lights on Muskey").name, "harbour lights")
        XCTAssertEqual(VoiceRequest("Harbour Lights").kind, nil)
        XCTAssertEqual(VoiceRequest("songs by Ada Vale"), VoiceRequest("music by ada vale"))
        XCTAssertEqual(VoiceRequest("songs by Ada Vale").kind, .artist)
        XCTAssertEqual(VoiceRequest("the album Harbour Lights").kind, .album)
        XCTAssertEqual(VoiceRequest("my playlist Road Mix").name, "road mix")
        XCTAssertEqual(VoiceRequest("the song Night Ferry").kind, .song)
        XCTAssertEqual(VoiceRequest("Come On").name, "come on", "a title that ends in such a word stays whole")
        XCTAssertEqual(VoiceRequest("Play").name, "play", "a song called Play")
    }

    func testFindsSongsAlbumsAndArtists() {
        let model = makeModel()
        XCTAssertEqual(found(model, "night ferry"), "song Night Ferry")
        XCTAssertEqual(found(model, "harbour lights"), "album Harbour Lights")
        XCTAssertEqual(found(model, "the album harbour lights"), "album Harbour Lights")
        XCTAssertEqual(found(model, "ada vale"), "artist Ada Vale")
        XCTAssertEqual(found(model, "songs by ada vale"), "artist Ada Vale")
        XCTAssertNil(found(model, "zzyzx quartet"))
        XCTAssertTrue(found(model, "something")?.hasPrefix("album ") == true)
    }

    func testPlays() async throws {
        let model = makeModel()
        try await model.play(XCTUnwrap(model.voiceMatch(VoiceRequest("night ferry"))).match)
        XCTAssertEqual(model.player.song?.title, "Night Ferry")
        XCTAssertEqual(model.player.context, .album(id: try XCTUnwrap(model.player.song).albumID), "its album goes on after it")
        XCTAssertTrue(model.player.isPlaying)

        try await model.play(XCTUnwrap(model.voiceMatch(VoiceRequest("harbour lights"))).match)
        XCTAssertEqual(model.player.song?.title, "First Tide")
        XCTAssertNil(model.player.shuffleOrder)

        try await model.play(XCTUnwrap(model.voiceMatch(VoiceRequest("ada vale"))).match)
        XCTAssertEqual(model.player.context, .artist(name: "Ada Vale"))
        XCTAssertNotNil(model.player.shuffleOrder)
        // Asked again, the same artist plays from a new start.
        try await model.play(XCTUnwrap(model.voiceMatch(VoiceRequest("ada vale"))).match)
        XCTAssertEqual(model.player.context, .artist(name: "Ada Vale"))
        XCTAssertTrue(model.player.isPlaying)
    }

    func testPlayNextAndLast() async throws {
        let model = makeModel()
        try await model.play(XCTUnwrap(model.voiceMatch(VoiceRequest("harbour lights"))).match)
        try await model.play(XCTUnwrap(model.voiceMatch(VoiceRequest("night ferry"))).match, place: .last)
        try await model.play(XCTUnwrap(model.voiceMatch(VoiceRequest("low road"))).match, place: .next)
        XCTAssertEqual(model.library.queue.map(\.title), ["Low Road", "Night Ferry"])
        XCTAssertEqual(model.player.song?.title, "First Tide")
    }

    private func found(_ model: AppModel, _ words: String) -> String? {
        switch model.voiceMatch(VoiceRequest(words))?.match {
        case let .song(song): "song \(song.title)"
        case let .album(album): "album \(album.title)"
        case let .artist(name): "artist \(name)"
        case nil: nil
        }
    }

    private func makeModel() -> AppModel {
        let defaults = UserDefaults(suiteName: "siri-tests")!
        defaults.removePersistentDomain(forName: "siri-tests")
        let library = Library(transient: true)
        library.localSongs = [
            ("Ada Vale", "Harbour Lights", ["First Tide", "Second Tide"]), ("Ada Vale", "Paper Boats", ["Night Ferry", "Low Road"]),
            ("Fen Ashby", "Winter Orchard", ["Bare Trees", "Frost"]),
        ].flatMap { artist, album, titles in
            titles.enumerated().map { i, title in
                Song(id: "local:\(album)/\(title).m4a", source: .local(path: "\(album)/\(title).m4a"), title: title, artist: artist, album: album,
                     trackNumber: i + 1, discNumber: 1, duration: 200, size: 1000, untagged: false, albumFromFolder: false,
                     downloadedAlone: nil, shelfMark: nil)
            }
        }
        // The files don't exist, so the songs play in demo fashion from the mock engine.
        return AppModel(engine: MockEngine(), mac: nil, lyrics: nil, analyzer: nil, settings: AppSettings(defaults: defaults), library: library)
    }
}
