import Foundation

/// For `--selftest` and `--open-in-selftest`: what the Open in menus offer for songs, albums, artists and links, and with
/// `--open-in-selftest` the answers of the web remote's `/api/links`. Noiseblend integration stays off and nothing goes to
/// the network.
enum OpenInSelfTest {
    /// `--open-in-selftest`: these checks and the web remote's answers, then quits.
    static func runAll() -> Never {
        var arguments = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
        arguments[OnlineLinks.allowedKey] = false
        UserDefaults.standard.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
        Task { @MainActor in
            var failed = 0
            let report = { (ok: Bool, line: String) in
                print("\(ok ? "ok  " : "FAIL") \(line)")
                if !ok { failed += 1 }
            }
            run(report: report)
            await web(report: report)
            exit(failed == 0 ? 0 : 1)
        }
        RunLoop.main.run(until: Date().addingTimeInterval(60))
        exit(2)
    }

    /// The links without Noiseblend integration and without the answers that Noiseblend gave before on this Mac.
    static let offline: @Sendable (LinkSubject) -> [OutLink] = { SourceLinks.links(for: $0, lookups: false) }

    static func run(report: (Bool, String) -> Void) {
        func headers(_ subjects: [LinkSubject]) -> [String] { OpenIn.sections(subjects, links: offline).map(\.header) }

        // A song has its album and its artist, an album its artist.
        let song = OpenIn.song("Lantern Song", artist: "Mira Vale", album: "Harbour Lights", duration: 214)
        let album = OpenIn.album("Harbour Lights", artist: "Mira Vale")
        report(headers(song) == ["Open “Lantern Song” in…", "Open “Harbour Lights” in…", "Open “Mira Vale” in…"] && song.map(\.kind) == [.song, .album, .artist]
            && headers(album) == ["Open “Harbour Lights” in…", "Open “Mira Vale” in…"] && headers(OpenIn.artist("Mira Vale")) == ["Open “Mira Vale” in…"],
            "open in names    \(headers(song)) \(headers(album))")

        // A single named like its album, and a song named after its artist.
        let single = headers(OpenIn.song("Harbour Lights", artist: "Mira Vale", album: "Harbour Lights"))
        let named = headers(OpenIn.song("Mira Vale", artist: "Mira Vale", album: nil))
        report(single == ["Open “Harbour Lights” in…", "Open album in…", "Open “Mira Vale” in…"] && named == ["Open “Mira Vale” in…", "Open artist in…"],
               "open in twice    \(single) \(named)")

        // A song without an artist is searched by its title alone, and a song without tags too.
        let alone = OpenIn.song("Lantern Song", artist: " ", album: "Harbour Lights")
        let untagged = OpenIn.song("Lantern Song", artist: "Field Notes", album: "Field Notes", untagged: true)
        let query = alone.first.map(SourceLinks.query) ?? ""
        report(alone.count == 1 && untagged.count == 1 && untagged[0].artist == nil && untagged[0].album == nil && query == "Lantern Song",
               "open in alone    \(alone.count) \(untagged.count) \(query)")

        // A folder without tags has nothing, Singles and Live only their artist, a nameless artist nothing.
        // The Library rows: each in the section of its kind, and a playlist and a shelf in sections of their own.
        func row(_ kind: LibraryPlace.Kind, _ title: String) -> LibraryPlace { LibraryPlace(kind: kind, title: title) {} }
        let groups = OpenIn.groups(OpenIn.sections(song, links: offline), places: [row(.song, "Lantern Song"), row(.album, "Harbour Lights"), row(.playlist, "Evenings"), row(.artist, "Mira Vale")])
        let singles = OpenIn.groups(OpenIn.sections(OpenIn.album("Singles", artist: "Mira Vale", shelf: true), links: offline), places: [row(.album, "Singles"), row(.artist, "Mira Vale")])
        report(groups.map(\.header) == ["Open “Lantern Song” in…", "Open “Harbour Lights” in…", "Open “Evenings” in…", "Open “Mira Vale” in…"]
            && groups.allSatisfy { $0.place != nil } && groups[2].section == nil && singles.map(\.header) == ["Open “Singles” in…", "Open “Mira Vale” in…"],
            "open in          the library has a row for the song, its album, its playlist and its artist (\(groups.map(\.header)))")
        func made(_ title: String, _ songs: [(String, String)], source: String? = nil) -> MacAlbum {
            let files = songs.enumerated().map { i, song in
                MacAlbum.Song(url: URL(fileURLWithPath: "/music/\(title)/\(i) \(song.0).m4a"), title: song.0, track: i + 1, disc: 1, duration: 200, keyName: [song.0, song.1, title])
            }
            let artist = source == nil ? songs[0].1 : "Various"
            return MacAlbum(id: MacAlbum.id(artist: artist, album: title), title: title, artist: artist, songs: files, untagged: false, added: .distantPast, source: source)
        }
        let library = [made("Evenings", [("Paper Boats", "June Harlow"), ("Lantern Song", "Mira Vale")], source: "https://www.youtube.com/playlist?list=PLmuskeyselftest02"),
                       made("Harbour Lights", [("Harbour Lights", "Mira Vale"), ("Lantern Song", "Mira Vale")]), made("Open Water", [("Low Tide", "Mira Vale")])]
        func find(_ subjects: [LinkSubject], _ file: String? = nil) -> LibraryPlaces.Found {
            LibraryPlaces.find(song: subjects.first { $0.kind == .song }, album: subjects.first { $0.kind == .album }, artist: subjects.first { $0.kind == .artist },
                               file: file.map { URL(fileURLWithPath: $0) }, in: library)
        }
        let byNames = find(song), filed = find(song, "/music/Evenings/1 Lantern Song.m4a"), whole = find(OpenIn.album("open water", artist: "Mira Vale"))
        let missing = find(OpenIn.song("Unknown", artist: "Nobody", album: "Nothing"))
        report(byNames.albums.map(\.title) == ["Harbour Lights", "Evenings"] && byNames.song?.url.path == "/music/Harbour Lights/1 Lantern Song.m4a" && byNames.artist == "Mira Vale"
            && filed.albums.first?.title == "Evenings" && filed.song?.url.path == "/music/Evenings/1 Lantern Song.m4a" && whole.albums.map(\.title) == ["Open Water"] && whole.song == nil
            && missing.albums.isEmpty && missing.song == nil && missing.artist == nil,
            "open in          a song is found in the library by its file or by its names, in its album and in its playlists")

        let folder = OpenIn.album("Field Notes", artist: "Field Notes", untagged: true)
        let shelf = OpenIn.album("Singles", artist: "Mira Vale", shelf: true)
        report(folder.isEmpty && shelf == [.artist("Mira Vale")] && OpenIn.artist("  ").isEmpty && OpenIn.song(" ", artist: "Mira Vale", album: nil).isEmpty,
               "open in none     \(folder.count) \(shelf.map(\.kind)) ")

        // A link that isn't downloaded offers itself only.
        let link = OpenIn.sections(OpenIn.link("https://www.youtube.com/watch?v=abc123&si=x"), links: offline)
        let item = OpenIn.item(QueueItem(url: URL(string: "https://youtu.be/abc123")!, cached: nil))
        let recentsFolder = URL(fileURLWithPath: "/users/alex/Music/Field Notes", isDirectory: true)
        let folderRow = OpenIn.item(QueueItem(url: recentsFolder, cached: nil, folder: recentsFolder))
        let file = OpenIn.item(QueueItem(url: URL(fileURLWithPath: "/users/alex/Music/Lantern Song.m4a"), cached: nil))
        report(link.count == 1 && link[0].header == "Open link in…" && link[0].links.map(\.kind) == [.source] && link[0].links[0].url == "https://www.youtube.com/watch?v=abc123"
            && item.count == 1 && item[0].source == "https://youtu.be/abc123" && folderRow.isEmpty && file.map(\.kind) == [.song] && file.first?.title == "Lantern Song",
            "open in links    \(link.map(\.header)) \(item.count) \(folderRow.count) \(file.map(\.title))")

        // The searches are always there. A Spotify search that Noiseblend may name, and Noiseblend's placeholder, stay
        // out of the phone's links until the page is known.
        let searches = OpenIn.sections(song, links: offline)
        let online = OpenIn.sections(song, links: { SourceLinks.links(for: $0, lookups: true) })
        let phone = WebOpenIn.phoneLinks(online.first?.links ?? [])
        report(searches.allSatisfy { $0.links.map(\.kind) == [.youtube, .spotify] && $0.links.allSatisfy(\.search) }
            && online.first?.links.contains { $0.kind == .noiseblend && $0.resolvable } == true
            && phone.map(\.kind) == [.youtube, .spotify] && !phone.contains(where: \.resolvable),
            "open in searches \(searches.map { $0.links.map(\.title) }) phone \(phone.map(\.title))")

        // Once Noiseblend named the album, its Spotify and Noiseblend pages take the place of the searches.
        let found = OpenIn.sections(album, links: { SourceLinks.links(for: $0, found: $0.kind == .album ? "1a2B3c4D5e6F7g8H9i0J1k" : nil, lookups: true) })
        let pages = found.first?.links.filter { !$0.search }.map(\.url) ?? []
        report(pages == ["https://open.spotify.com/album/1a2B3c4D5e6F7g8H9i0J1k", "https://www.noiseblend.com/album/1a2B3c4D5e6F7g8H9i0J1k"],
               "open in pages    \(pages)")
    }

    /// The answers of `/api/links`, from the sections to the JSON that the page reads.
    @MainActor static func web(report: (Bool, String) -> Void) async {
        let song = OpenIn.song("Lantern Song", artist: "Mira Vale", album: "Harbour Lights", duration: 214)
        let answer = await WebOpenIn.answer(for: song, links: offline)
        let json = (try? JSONEncoder().encode(answer)).map { String(decoding: $0, as: UTF8.self) } ?? ""
        report(!answer.pending && answer.sections.map(\.title) == ["Open “Lantern Song” in…", "Open “Harbour Lights” in…", "Open “Mira Vale” in…"]
            && answer.sections.map(\.kind) == [.song, .album, .artist] && json.contains("\"pending\":false") && json.contains("\"kind\":\"album\""),
            "open in web      \(answer.sections.map(\.title)) pending \(answer.pending)")

        let unknown = await [WebOpenIn.subjects(["kind": "playlist", "id": "1"]), WebOpenIn.subjects(["kind": "song"]), WebOpenIn.subjects(["kind": "album", "id": ""])]
        report(unknown.allSatisfy { $0 == nil }, "open in asks     \(unknown.map { $0.map { "\($0.count)" } ?? "none" })")

        // The switches in the phone's Settings change Noiseblend integration with `{onlineKeys}` as a Boolean, and a body
        // without it, or with another type, is refused. The setting itself isn't changed here, because a build made
        // with `make` shares its defaults with the Muskey that is installed.
        let on = WebSettings.change(Data(#"{"onlineKeys":true}"#.utf8))
        let off = WebSettings.change(Data(#"{"onlineKeys":false,"other":1}"#.utf8))
        let refused = [#"{}"#, #"{"onlineKeys":"yes"}"#, #"{"onlineKeys":null}"#, "on"].map { WebSettings.change(Data($0.utf8)) }
        let encoded = (try? JSONEncoder().encode(WebSettings(onlineKeys: false))).map { String(decoding: $0, as: UTF8.self) } ?? ""
        report(on?.onlineKeys == true && off?.onlineKeys == false && refused.allSatisfy { $0 == nil } && encoded == #"{"onlineKeys":false}"#,
               "settings change  \(on?.onlineKeys.map(String.init) ?? "nil") \(off?.onlineKeys.map(String.init) ?? "nil") refused \(refused.filter { $0 == nil }.count)/4 \(encoded)")
    }
}
