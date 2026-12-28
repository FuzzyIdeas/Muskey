@testable import Muskey
import XCTest

/// The shelves and the hidden albums that the Mac shares with its iPhones, iPads and Apple TVs: the newest change of
/// each album wins, a device that was away doesn't undo a newer change, the lists kept before they were shared come
/// over, and Settings > Hidden follows the hidden albums.
@MainActor
final class ShelfSyncTests: XCTestCase {
    typealias Mark = ShelfMarks.Mark

    private func song(_ id: String, album: String, artist: String = "Ada Vale", track: Int, session: String? = nil, added: Date? = nil) -> Song {
        var song = Song(id: "local:\(id)", source: .local(path: id), title: id, artist: artist, album: album, trackNumber: track, discNumber: 1,
                        duration: 60, size: 1, untagged: false, albumFromFolder: false)
        song.session = session
        song.added = added
        return song
    }

    /// Two songs of each album, since a song alone goes to its artist's Singles.
    private func songs(_ albums: [String]) -> [Song] {
        albums.flatMap { album in [song("\(album)/1.m4a", album: album, track: 1), song("\(album)/2.m4a", album: album, track: 2)] }
    }

    // MARK: Merge

    func testTheNewestChangeWinsAndAnOlderOneFromADeviceThatWasAwayDoesnt() {
        var mac = ShelfMarks()
        mac.setTop("a", true, at: 100)
        mac.setHidden("b", true, at: 100, title: "Low Tide", artist: "Ada Vale")
        var away = ShelfMarks()
        away.setTop("a", false, at: 50)
        away.setHidden("b", false, at: 150)
        away.setTop("c", true, at: 60)

        var merged = mac
        XCTAssertTrue(merged.merge(away))
        XCTAssertEqual(merged.top["a"], Mark(on: true, at: 100), "an older change doesn't undo a newer one")
        XCTAssertEqual(merged.topTimes["c"], 60)
        XCTAssertEqual(merged.hidden["b"]?.on, false, "a newer Unhide Album wins")
        XCTAssertEqual(merged.hidden["b"]?.title, "Low Tide", "the album keeps its name")
        XCTAssertTrue(merged.hiddenOrder.isEmpty)

        var other = away
        other.merge(mac)
        XCTAssertEqual(other, merged, "both sides end with the same lists")
        XCTAssertFalse(merged.merge(away), "the same changes again change nothing")
    }

    func testListsKeptBeforeComeOverAndLoseToAnyNewChange() {
        let old = ShelfMarks.migrated(top: ["e": 300, "f": 0], hiddenInOrder: [("h", "H", nil), ("i", "I", "Mira Os")])
        XCTAssertEqual(old.topTimes, ["e": 300])
        XCTAssertEqual(old.top["f"]?.on, false, "an album taken off stays off")
        XCTAssertEqual(old.hiddenOrder, ["i", "h"], "the album hidden last comes first")
        var shown = old
        shown.merge(ShelfMarks(hidden: ["h": Mark(on: false, at: 10)]))
        XCTAssertEqual(shown.hiddenOrder, ["i"])
    }

    /// The lists that a version without the bottom shelf keeps or sends.
    func testListsWithoutABottomShelfAreRead() throws {
        let old = #"{"top":{"a":{"on":true,"at":5}},"hidden":{"b":{"on":true,"at":6,"title":"Low Tide"}}}"#
        let marks = try JSONDecoder().decode(ShelfMarks.self, from: Data(old.utf8))
        XCTAssertEqual(marks.topTimes, ["a": 5])
        XCTAssertEqual(marks.hiddenTimes, ["b": 6])
        XCTAssertTrue(marks.bottom.isEmpty)
        var low = marks
        low.setBottom("c", true, at: 7)
        XCTAssertEqual(try JSONDecoder().decode(ShelfMarks.self, from: JSONEncoder().encode(low)), low)
        // An answer from such a Mac doesn't take the bottom shelf away.
        XCTAssertFalse(low.merge(marks))
        XCTAssertEqual(low.bottomTimes, ["c": 7])
    }

    func testAnAlbumStandsOnOneShelf() {
        var marks = ShelfMarks()
        marks.setTop("a", true, at: 10)
        marks.setBottom("a", true, at: 20)
        XCTAssertTrue(marks.topTimes.isEmpty)
        XCTAssertEqual(marks.bottomTimes, ["a": 20])
        // Another device, which didn't know that, put it on the top shelf later.
        marks.merge(ShelfMarks(top: ["a": Mark(on: true, at: 40)]))
        XCTAssertEqual(marks.topTimes, ["a": 40])
        XCTAssertTrue(marks.bottomTimes.isEmpty)
        // And one that was away put it on the bottom shelf before that.
        marks.merge(ShelfMarks(bottom: ["a": Mark(on: true, at: 30)]))
        XCTAssertEqual(marks.topTimes, ["a": 40])
        XCTAssertTrue(marks.bottomTimes.isEmpty)
    }

    func testATagEditCarriesTheMarksToTheNewID() {
        var marks = ShelfMarks(top: ["a": Mark(on: true, at: 100)], bottom: ["c": Mark(on: true, at: 80)], hidden: ["b": Mark(on: true, at: 90)])
        marks.carry(from: "a", to: "a2", at: 500)
        marks.carry(from: "b", to: "b2", keepOld: true, at: 500)
        marks.carry(from: "c", to: "c2", at: 500)
        XCTAssertEqual(marks.bottomTimes, ["c2": 80])
        XCTAssertEqual(marks.topTimes, ["a2": 100])
        XCTAssertEqual(marks.top["a"], Mark(on: false, at: 500))
        XCTAssertEqual(marks.hiddenTimes, ["b": 90, "b2": 90], "an id that an album still has stays")
    }

    // MARK: Settings > Hidden

    func testHiddenItemsFollowTheHiddenAlbums() {
        let lowTide = HiddenItem(kind: .album, key: "ada vale\u{1F}low tide", name: "Low Tide", detail: "Ada Vale")
        let song = HiddenItem(kind: .song, key: "local:x.m4a", name: "X", detail: nil)
        let older = HiddenItem(kind: .album, key: "ada vale\u{1F}older", name: "Older", detail: "Ada Vale")
        let marks: [String: Mark] = [
            lowTide.key: Mark(on: false, at: 300),
            older.key: Mark(on: true, at: 50),
            "mira os\u{1F}northbound": Mark(on: true, at: 400),
            "mira os\u{1F}field notes": Mark(on: true, at: 20, title: "Field Notes", artist: "Mira Os"),
            "kite\u{1F}nameless": Mark(on: true, at: 30),
        ]
        let items = HiddenItem.following([lowTide, song, older], marks) { id in
            id == "mira os\u{1F}northbound" ? ("Northbound", "Mira Os") : nil
        }
        XCTAssertEqual(items.map(\.name), ["X", "Field Notes", "nameless", "Older", "Northbound"],
                       "Low Tide shows again, the song stays, and the albums stand oldest first")
        XCTAssertEqual(items.first { $0.name == "nameless" }?.detail, "kite")
        XCTAssertEqual(HiddenSet(items).albumOrder.first, "mira os\u{1F}northbound", "the album hidden last comes first")
    }

    // MARK: Sessions

    func testSessionAlbumsGoToTheMacOnTheShelfUntilTakenOff() {
        let library = Library(transient: true)
        let saved = Date(timeIntervalSince1970: 1_000)
        library.localSongs = songs(["Abbey"]) + [song("s1", album: "Session", artist: SessionExport.artist, track: 1, session: "x", added: saved)]
        let session = try! XCTUnwrap(library.artists.flatMap(\.albums).first { $0.session })
        XCTAssertEqual(library.sharedShelfMarks().topTimes, [session.id: 1_000])
        library.setShelved(session, false)
        XCTAssertEqual(library.sharedShelfMarks().top[session.id]?.on, false)
    }

    // MARK: Through the Mac

    func testTheIPadsChangesShowAndAnOlderChangeHereDoesntUndoThem() async throws {
        let defaults = UserDefaults.standard
        let kept = defaults.object(forKey: Library.shelfMarksKey)
        defaults.set(try JSONEncoder().encode(ShelfMarks()), forKey: Library.shelfMarksKey)
        defer { defaults.set(kept, forKey: Library.shelfMarksKey) }
        let suite = "shelf-sync-tests"
        UserDefaults().removePersistentDomain(forName: suite)
        defer { UserDefaults().removePersistentDomain(forName: suite) }

        let mac = MockMac()
        let model = AppModel(engine: MockEngine(), mac: mac, lyrics: nil, analyzer: nil, settings: AppSettings(defaults: UserDefaults(suiteName: suite)!),
                             memory: SongMemoryStore(url: FileManager.default.temporaryDirectory.appending(path: "shelf-memory.json")))
        model.library.localSongs = songs(["Abbey", "Backing", "Coda", "Dusk"])
        let albums = model.library.artists.flatMap(\.albums)
        func named(_ title: String) throws -> Album { try XCTUnwrap(albums.first { $0.title == title }) }
        let (abbey, backing, coda, dusk) = (try named("Abbey"), try named("Backing"), try named("Coda"), try named("Dusk"))
        let now = Date().timeIntervalSince1970

        // The iPad put Abbey on the top shelf and Dusk on the bottom one and hid Backing, and this iPhone hides Coda.
        mac.shelfMarks.setTop(abbey.id, true, at: now - 100)
        mac.shelfMarks.setBottom(dusk.id, true, at: now - 100)
        mac.shelfMarks.setHidden(backing.id, true, at: now - 100, title: backing.title, artist: backing.artist)
        model.hide(.album(coda))
        await model.syncShelves()
        try await settle(model)
        XCTAssertEqual(model.library.shelved(abbey), now - 100)
        XCTAssertEqual(model.library.lowered(dusk), now - 100)
        XCTAssertTrue(model.library.isHidden(backing))
        XCTAssertEqual(model.settings.hidden.map(\.name), ["Backing", "Coda"], "Settings > Hidden lists the iPad's hidden album too")
        XCTAssertEqual(mac.shelfMarks.hidden[coda.id]?.on, true, "the Mac gets the iPhone's Hide Album")

        // The iPad took Abbey off the shelf while this iPhone, away, put it there again a moment before, and showed
        // Backing again.
        model.library.shelfMarks.setTop(abbey.id, true, at: now - 50)
        mac.shelfMarks.setTop(abbey.id, false, at: now - 40)
        mac.shelfMarks.setHidden(backing.id, false, at: now - 40)
        await model.syncShelves()
        try await settle(model)
        XCTAssertNil(model.library.shelved(abbey), "the older change from this iPhone doesn't undo the iPad's")
        XCTAssertEqual(mac.shelfMarks.top[abbey.id]?.on, false)
        XCTAssertFalse(model.library.isHidden(backing))
        XCTAssertEqual(model.settings.hidden.map(\.name), ["Coda"])
    }

    /// Waits for an exchange that a change started in the background, for at most two seconds.
    private func settle(_ model: AppModel) async throws {
        let deadline = Date().addingTimeInterval(2)
        while model.shelvesSending, Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertFalse(model.shelvesSending, "the exchange never ended")
    }
}
