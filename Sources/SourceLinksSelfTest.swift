import AVFoundation
import Foundation

/// For `--selftest` and `--source-links-selftest`: the links that a page offers, the answers of Noiseblend, and with
/// `--source-links-selftest` the links that every writer of downloaded songs keeps in an M4A, read back as AVFoundation,
/// the Mac's tags and the iPhone read them. Nothing goes to the network.
enum SourceLinksSelfTest {
    /// `--source-links-selftest`: these checks and the files, then quits.
    static func runAll() -> Never {
        Task { @MainActor in
            var failed = 0
            let report = { (ok: Bool, line: String) in
                print("\(ok ? "ok  " : "FAIL") \(line)")
                if !ok { failed += 1 }
            }
            run(report: report)
            await files(report: report)
            exit(failed == 0 ? 0 : 1)
        }
        RunLoop.main.run(until: Date().addingTimeInterval(120))
        exit(2)
    }

    static func run(report: (Bool, String) -> Void) {
        let cleaned = [
            SourceLinks.clean("https://open.spotify.com/track/7ouMYWpwJ422jRcDASZB7P?si=4a1b2c"),
            SourceLinks.clean("spotify:album:1a2B3c4D5e6F7g8H9i0J1k"),
            SourceLinks.clean("https://www.youtube.com/watch?v=dQw4w9WgXcQ&feature=share&utm_source=x"),
            SourceLinks.clean("javascript:alert(1)"),
            SourceLinks.clean("file:///users/alex/song.m4a"),
            SourceLinks.clean("https://example.com/" + String(repeating: "a", count: 3000)),
        ]
        report(cleaned == ["https://open.spotify.com/track/7ouMYWpwJ422jRcDASZB7P", "https://open.spotify.com/album/1a2B3c4D5e6F7g8H9i0J1k",
                           "https://www.youtube.com/watch?v=dQw4w9WgXcQ", nil, nil, nil],
               "source clean     \(cleaned.map { $0 ?? "none" })")

        let search = SourceLinks.Pair(song: "https://www.youtube.com/results?search_query=Mira%20Vale%20Lantern", album: "https://music.youtube.com/search?q=x")
        let names = ["https://music.youtube.com/playlist?list=OLAK5uy_x", "https://youtu.be/abc", "https://soundcloud.com/mira/lantern",
                     "https://mira.bandcamp.com/track/lantern", "https://www.example.org/lantern"].map(SourceLinks.name(of:))
        report(search.isEmpty && names == ["YouTube Music", "YouTube", "SoundCloud", "Bandcamp", "example.org"],
               "source sites     search pages kept: \(!search.isEmpty), names \(names)")

        // A song from YouTube: its video, a search on Spotify, and Noiseblend only with lookups.
        let video = LinkSubject.song("Lantern Song", artist: "Mira Vale", album: "Harbour Lights", duration: 214,
                                     source: "https://www.youtube.com/watch?v=abc123")
        let offline = SourceLinks.links(for: video, lookups: false)
        report(offline.map(\.title) == ["YouTube", "Spotify"] && offline[0].url == "https://www.youtube.com/watch?v=abc123" && !offline[0].search
            && offline[1].url == "https://open.spotify.com/search/Mira%20Vale%20Lantern%20Song" && offline[1].search && !offline[1].resolvable,
            "links offline    \(offline.map { "\($0.title) \($0.url)" })")
        let online = SourceLinks.links(for: video, lookups: true)
        report(online.map(\.title) == ["YouTube", "Spotify", "Noiseblend"] && online[1].resolvable && online[2].resolvable,
               "links online     \(online.map { "\($0.title)\($0.resolvable ? " (resolvable)" : "")" })")
        let found = SourceLinks.links(for: video, found: "4uLU6hMCjMI75M1A2tKUQC", lookups: true)
        report(found.map(\.url) == ["https://www.youtube.com/watch?v=abc123", "https://open.spotify.com/track/4uLU6hMCjMI75M1A2tKUQC",
                                    "https://www.noiseblend.com/t/4uLU6hMCjMI75M1A2tKUQC/albums"] && !found.contains { $0.search },
               "links found      \(found.map(\.url))")

        // An album from Spotify needs no lookup for its Spotify and Noiseblend pages.
        let album = LinkSubject.album("Harbour Lights", artist: "Mira Vale", source: "https://open.spotify.com/album/1a2B3c4D5e6F7g8H9i0J1k?si=q")
        let albumLinks = SourceLinks.links(for: album, lookups: false)
        report(albumLinks.map(\.title) == ["Spotify", "YouTube", "Noiseblend"]
            && albumLinks[1].url == "https://www.youtube.com/results?search_query=Mira%20Vale%20Harbour%20Lights"
            && albumLinks[2].url == "https://www.noiseblend.com/album/1a2B3c4D5e6F7g8H9i0J1k",
            "links album      \(albumLinks.map { "\($0.title) \($0.url)" })")
        let artist = SourceLinks.links(for: .artist("June Harlow & The Tides"), found: "0aB1cD2eF3gH4iJ5kL6mN7", lookups: true)
        report(artist.map(\.url) == ["https://www.youtube.com/results?search_query=June%20Harlow%20%26%20The%20Tides",
                                     "https://open.spotify.com/artist/0aB1cD2eF3gH4iJ5kL6mN7", "https://www.noiseblend.com/artist/0aB1cD2eF3gH4iJ5kL6mN7"],
               "links artist     \(artist.map(\.url))")

        let shared = SourceLinks.albumSource(["https://a.example/1", "https://a.example/1", nil, "https://b.example/2"])
        let split = SourceLinks.albumSource(["https://a.example/1", "https://b.example/2"])
        report(shared == "https://a.example/1" && split == nil, "album source     most songs: \(shared ?? "none"), split: \(split ?? "none")")

        // Noiseblend's answers, and the requests that ask it.
        let song = LinkSubject.song("Lantern Song", artist: "Mira Vale", duration: 214)
        let answers: [(LinkSubject, Int, String?, String, OnlineLinks.Answer)] = [
            (song, 200, nil, #"{"track":{"name":"Lantern Song","id":"4uLU6hMCjMI75M1A2tKUQC","durationMs":213900},"score":1}"#, .found("4uLU6hMCjMI75M1A2tKUQC")),
            (song, 200, nil, #"{"track":{"name":"Lantern Song (Live)","id":"4uLU6hMCjMI75M1A2tKUQC","durationMs":446830},"score":0.8}"#, .unknown),
            (song, 404, nil, #"{"error":"no match"}"#, .unknown),
            (album, 200, nil, #"{"name":"Harbour Lights","id":"1a2B3c4D5e6F7g8H9i0J1k","url":"https://open.spotify.com/album/1a2B3c4D5e6F7g8H9i0J1k"}"#,
             .found("1a2B3c4D5e6F7g8H9i0J1k")),
            (.artist("Mira Vale"), 429, "20", "", .wait(20)),
            (.artist("Mira Vale"), 502, nil, #"{"error":"spotify"}"#, .failed("HTTP 502")),
            (.artist("Mira Vale"), 200, nil, "<html>", .failed("unreadable answer")),
            (.artist("Mira Vale"), 200, nil, #"{"id":"../../etc"}"#, .unknown),
            (.artist("Mira Vale"), 200, nil, #"{"name":"Mira Vale","id":"0aB1cD2eF3gH4iJ5kL6mN7","genres":["indie folk"],"followers":48211}"#,
             .found("0aB1cD2eF3gH4iJ5kL6mN7")),
            // A show or a channel that puts its videos on Spotify: no genres and few followers.
            (.artist("Harbour Sessions TV"), 200, nil, #"{"name":"Harbour Sessions TV","id":"0aB1cD2eF3gH4iJ5kL6mN8","genres":[],"followers":3100}"#,
             .unknown),
        ]
        let wrong = answers.filter { OnlineLinks.answer(for: $0.0, status: $0.1, retryAfter: $0.2, body: Data($0.3.utf8)) != $0.4 }.map { "\($0.1) \($0.3)" }
        report(wrong.isEmpty, "online links     \(answers.count) answers read\(wrong.isEmpty ? "" : ", wrong: " + wrong.joined(separator: "; "))")
        let requests = [OnlineLinks.request(for: song), OnlineLinks.request(for: album), OnlineLinks.request(for: .artist("June Harlow + Co"))].map { $0?.absoluteString ?? "none" }
        report(requests == ["https://www.noiseblend.com/api/v1/match?title=Lantern%20Song&artist=Mira%20Vale&duration=214",
                            "https://www.noiseblend.com/api/v1/album?title=Harbour%20Lights&artist=Mira%20Vale",
                            "https://www.noiseblend.com/api/v1/artist?name=June%20Harlow%20%2B%20Co"],
               "online requests  \(requests)")
        report(OnlineLinks.key(.song("Lantern Song", artist: nil)) == nil && OnlineLinks.key(.artist("Mira Vale")) != nil,
               "online keys      a song without an artist is never asked for")
        let key = OnlineLinks.key(song)
        let asks = [
            OnlineLinks.asks(key: key, entry: nil, allowed: true),
            OnlineLinks.asks(key: key, entry: nil, allowed: false),
            OnlineLinks.asks(key: nil, entry: nil, allowed: true),
            OnlineLinks.asks(key: key, entry: OnlineLinks.Entry(id: nil, date: Date().addingTimeInterval(-3600)), allowed: true),
            OnlineLinks.asks(key: key, entry: OnlineLinks.Entry(id: nil, date: Date().addingTimeInterval(-8 * 86400)), allowed: true),
        ]
        report(asks == [true, false, false, false, true], "online asks      \(asks)")
        report(WebLibrary.staleSelfTest(), "library tags     tags read before the links are read again")

        // A Spotify album's songs keep their pages on Spotify rather than the videos that they download from.
        let spotify = #"{"type":"album","uri":"spotify:album:1a2B3c4D5e6F7g8H9i0J1k","title":"Harbour Lights","owner":"Mira Vale","tracks":[{"uri":"spotify:track:4uLU6hMCjMI75M1A2tKUQC","title":"Lantern Song","artists":["Mira Vale"],"duration":214}]}"#
        let page = (try? JSONDecoder().decode(SpotifyLinks.Answer.self, from: Data(spotify.utf8))).flatMap(AlbumReader.plan(spotify:))?.songs.first?.page
        report(page == "https://open.spotify.com/track/4uLU6hMCjMI75M1A2tKUQC", "album pages      \(page ?? "none")")
        years(report: report)
    }

    // MARK: Years

    /// The year of a downloaded song, from recorded answers of yt-dlp and Noiseblend.
    static func years(report: (Bool, String) -> Void) {
        let dates = { (json: String) in PageDates.read(Data(json.utf8)) }
        // yt-dlp's info: the release year wins over the release date, which wins over the upload date.
        let full = dates(#"{"title":"Lantern Song","release_year":2021,"release_date":"20190305","upload_date":"20230314"}"#)
        let released = dates(#"{"release_date":"20190305","upload_date":"20230314"}"#)
        let uploaded = dates(#"{"upload_date":"20230314","release_year":null,"release_date":null}"#)
        let none = dates(#"{"title":"Lantern Song"}"#)
        report(full?.year == 2021 && released?.year == 2019 && uploaded?.year == 2023 && uploaded?.released == nil && none != nil && none?.year == nil,
               "year order       release_year \(full?.year ?? 0), release_date \(released?.year ?? 0), upload_date \(uploaded?.year ?? 0)")
        // A field of another type is left out, and never loses the others.
        let odd = dates(#"{"release_year":"2018","release_date":["x"],"upload_date":20230314}"#)
        let broken = dates(#"{"release_year":{"y":1},"upload_date":"20230314"}"#)
        report(odd?.year == 2018 && odd?.uploaded == 2023 && broken?.year == 2023, "year types       \(odd?.year ?? 0), \(broken?.year ?? 0)")
        let parsed = ["20230314", "2023-03-14", "2023-03", "2023", " 2023 ", "abcd", "1066", "9999", "202303", "2023/03/14", ""].map { AlbumNames.year(of: $0) ?? 0 }
        report(parsed == [2023, 2023, 2023, 2023, 2023, 0, 0, 0, 0, 0, 0], "year dates       \(parsed)")
        report(LinkYear.pick(own: nil, album: nil, page: uploaded) == "2023", "year written     only the year: \(LinkYear.pick(own: nil, album: nil, page: uploaded) ?? "none")")

        // The year that the file has stays, even as a whole date, over Noiseblend's and the page's.
        let kept = [LinkYear.pick(own: "2011", album: 2015, page: full), LinkYear.pick(own: "2011-04-02", album: nil, page: full),
                    LinkYear.pick(own: " ", album: nil, page: full)]
        report(kept == ["2011", "2011-04-02", "2021"], "year kept        \(kept.map { $0 ?? "none" })")

        // Noiseblend's match of a known album track: its album's year wins over the page's, when the match is sure.
        let match = { (json: String) in try? JSONDecoder().decode(NoiseblendMatch.Match.self, from: Data(json.utf8)) }
        let known = match(#"{"track":{"name":"Lantern Song","id":"4uLU6hMCjMI75M1A2tKUQC","durationMs":214000},"artists":[{"name":"Mira Vale"},{"name":"June Harlow"}],"album":{"name":"Harbour Lights","releaseDate":"2017-06-21","totalTracks":9,"trackNumber":2},"score":0.93}"#)
        let unsure = match(#"{"track":{"name":"Lantern Song","durationMs":214000},"artists":[{"name":"Mira Vale"}],"album":{"releaseDate":"2017-06-21"},"score":0.6}"#)
        let dayless = match(#"{"track":{"name":"Lantern Song","durationMs":214000},"artists":[{"name":"Mira Vale"}],"album":{"releaseDate":"2017"},"score":1}"#)
        let found = [
            known.flatMap { NoiseblendMatch.albumYear($0, artist: "Mira Vale", duration: 215) },
            known.flatMap { NoiseblendMatch.albumYear($0, artist: "June Harlow & The Tides", duration: nil) },
            known.flatMap { NoiseblendMatch.albumYear($0, artist: "Harbour Sessions TV", duration: 215) },
            known.flatMap { NoiseblendMatch.albumYear($0, artist: "Mira Vale", duration: 290) },
            unsure.flatMap { NoiseblendMatch.albumYear($0, artist: "Mira Vale", duration: 215) },
            dayless.flatMap { NoiseblendMatch.albumYear($0, artist: nil, duration: 215) },
        ]
        report(found == [2017, 2017, nil, nil, nil, 2017], "year noiseblend  \(found.map { $0.map(String.init) ?? "none" })")
        let picked = LinkYear.pick(own: nil, album: found[0], page: full)
        let fallback = LinkYear.pick(own: nil, album: found[4], page: uploaded)
        report(picked == "2017" && fallback == "2023", "year match       known track \(picked ?? "none"), unsure match \(fallback ?? "none")")

        // Noiseblend's album, for a Spotify album that is added.
        let album = try? JSONDecoder().decode(NoiseblendMatch.AlbumInfo.self, from: Data(#"{"name":"Harbour Lights (Deluxe)","releaseDate":"2017-06-21","artists":[{"name":"Mira Vale"}]}"#.utf8))
        let albums = [
            album.flatMap { NoiseblendMatch.releaseYear($0, album: "Harbour Lights", artist: "Mira Vale") },
            album.flatMap { NoiseblendMatch.releaseYear($0, album: "Open Water", artist: "Mira Vale") },
            album.flatMap { NoiseblendMatch.releaseYear($0, album: "Harbour Lights", artist: "June Harlow") },
        ]
        report(albums == [2017, nil, nil], "year album       \(albums.map { $0.map(String.init) ?? "none" })")

        // An album's year: release years outvote upload years, which count only when no page has a release year.
        let votes = [
            AlbumNames.albumYear([full, released, released, uploaded, uploaded, uploaded]),
            AlbumNames.albumYear([uploaded, dates(#"{"upload_date":"20220101"}"#), uploaded, nil]),
            AlbumNames.albumYear([none, nil]),
        ]
        report(votes == [2019, 2023, nil], "year album vote  \(votes.map { $0.map(String.init) ?? "none" })")

        // The page's year is suggested only for a file without one.
        var tags = TagEdit.Tags()
        tags.title = "Lantern Song"
        let suggested = TagSuggest.fromPage(TagSuggest.Page(title: "Mira Vale - Lantern Song (Official Video)", channel: "Mira Vale", year: 2023), tags: tags)
        tags.year = "2011"
        let notSuggested = TagSuggest.fromPage(TagSuggest.Page(title: "Mira Vale - Lantern Song", channel: "Mira Vale", year: 2023), tags: tags)
        report(suggested?.change.year == "2023" && notSuggested?.change.year == nil,
               "year suggested   empty: \(suggested?.change.year ?? "none"), with a year: \(notSuggested?.change.year ?? "none")")
    }

    // MARK: Files

    /// Every writer of downloaded songs, with the links read back from the file it wrote.
    @MainActor static func files(report: (Bool, String) -> Void) async {
        let folder = FileManager.default.temporaryDirectory.appending(path: "muskey-source-links-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        guard let aac = tone(folder.appending(path: "tone.m4a"), aac: true), let pcm = tone(folder.appending(path: "tone.caf"), aac: false) else {
            return report(false, "source files     the test tones couldn't be written")
        }
        let cover = AlbumNames.coverJPEG(Self.pixel) ?? Data()
        let links = SourceLinks.Pair(song: "https://music.youtube.com/watch?v=abc123&si=xyz", album: "https://music.youtube.com/playlist?list=OLAK5uy_example")
        let tags = AlbumTags(title: "Lantern Song", artist: "Mira Vale", album: "Harbour Lights", albumArtist: "Mira Vale", track: 2, tracks: 9, year: 2024,
                             links: links)

        // Add Album, from AAC that is copied.
        let album = await describe(AlbumNames.write(aac, tags: tags, cover: cover, to: folder.appending(path: "album.m4a")))
        report(album.links == links && album.encoder == AlbumNames.encoder && album.track && album.disc && album.cover && album.title == "Lantern Song",
               "source album     \(album)")

        // The same tags through the preset that encodes audio again, which the writers use for audio that an M4A can't
        // hold as it is, and for videos.
        var encoded = Read()
        let out = folder.appending(path: "encoded.m4a")
        if let export = AVAssetExportSession(asset: AVURLAsset(url: pcm), presetName: AVAssetExportPresetAppleM4A) {
            export.metadata = AlbumNames.metadata(tags, cover: cover)
            if (try? await export.export(to: out, as: .m4a)) != nil { encoded = await describe(out) }
        }
        report(encoded.links == links && encoded.encoder == AlbumNames.encoder && encoded.track && encoded.cover, "source encoded   \(encoded)")

        // The link hotkey: common tags, then the links.
        let single = SourceLinks.Pair(song: "https://open.spotify.com/track/4uLU6hMCjMI75M1A2tKUQC?si=q")
        let items = LinkAdder.metadata(title: "Lantern Song", artist: "Mira Vale", album: nil, year: "2017", cover: cover) + SourceLinks.items(single)
        let hotkeyFile = await AlbumNames.write(aac, metadata: items, to: folder.appending(path: "hotkey.m4a"))
        let hotkey = await describe(hotkeyFile)
        report(hotkey.links == single && hotkey.encoder == AlbumNames.encoder && hotkey.cover && hotkey.title == "Lantern Song" && !hotkey.track,
               "source hotkey    \(hotkey)")
        let hotkeyYear = await year(of: hotkeyFile)
        report(hotkeyYear == "2017", "year hotkey      \(hotkeyYear ?? "none")")

        // A year that the downloaded file has already is read and written again, rather than replaced.
        let albumFile = folder.appending(path: "album.m4a")
        let own = await LinkAdder.tags(of: albumFile).year
        let ownYear = LinkYear.pick(own: own, album: 2017, page: PageDates(uploadDate: "20230314"))
        let rewritten = await AlbumNames.write(albumFile, metadata: LinkAdder.metadata(title: "Lantern Song", artist: "Mira Vale", album: nil, year: ownYear, cover: nil),
                                               to: folder.appending(path: "kept.m4a"))
        let keptYear = await year(of: rewritten)
        report(own == "2024" && keptYear == "2024", "year own         read \(own ?? "none"), written \(keptYear ?? "none")")

        // A download for the iPhone, with the common key space.
        let phone = SourceLinks.Pair(song: "https://open.spotify.com/track/4uLU6hMCjMI75M1A2tKUQC", album: "https://open.spotify.com/playlist/37i9dQZF1DX0000000000x")
        let phoneOut = folder.appending(path: "phone.m4a")
        let tagged = await CLIWriter.tagged(aac, title: "Lantern Song", artist: "Mira Vale", year: "2023", cover: nil, links: phone, to: phoneOut)
        let cli = await describe(tagged ? phoneOut : nil)
        report(cli.links == phone && cli.encoder == AlbumNames.encoder && cli.title == "Lantern Song", "source cli       \(cli)")
        let cliYear = await year(of: tagged ? phoneOut : nil)
        report(cliYear == "2023", "year cli         \(cliYear ?? "none")")

        // The Mac's tags, as the vinyl cabinet and the iPhone's listing read them.
        let described = await WebLibrary.describe(folder.appending(path: "album.m4a")) ?? ""
        report(described.contains("source https://music.youtube.com/watch?v=abc123,") && described.contains("album source https://music.youtube.com/playlist?list=OLAK5uy_example"),
               "source library   \(described)")
    }

    struct Read: CustomStringConvertible {
        var links = SourceLinks.Pair()
        var encoder: String?
        var title: String?
        var track = false
        var disc = false
        var cover = false

        var description: String {
            "song \(links.song ?? "none"), album \(links.album ?? "none"), encoder \(encoder ?? "none"), title \(title ?? "none")"
                + (track ? ", track" : "") + (disc ? ", disc" : "") + (cover ? ", cover" : "")
        }
    }

    /// The year that the tag editor reads from a file.
    private static func year(of file: URL?) async -> String? {
        guard let file else { return nil }
        return (try? await TagEdit.read(file))?.year
    }

    private static func describe(_ file: URL?) async -> Read {
        guard let file else { return Read() }
        let asset = AVURLAsset(url: file)
        let items = (try? await asset.load(.metadata)) ?? []
        var read = Read(links: await SourceLinks.read(items))
        for item in items {
            switch item.identifier {
            case AVMetadataIdentifier.iTunesMetadataEncodingTool: read.encoder = try? await item.load(.stringValue)
            case AVMetadataIdentifier.iTunesMetadataTrackNumber: read.track = true
            case AVMetadataIdentifier.iTunesMetadataDiscNumber: read.disc = true
            case AVMetadataIdentifier.iTunesMetadataCoverArt, AVMetadataIdentifier.commonIdentifierArtwork: read.cover = true
            default: break
            }
        }
        let common = (try? await asset.load(.commonMetadata)) ?? []
        if let title = AVMetadataItem.metadataItems(from: common, filteredByIdentifier: .commonIdentifierTitle).first {
            read.title = try? await title.load(.stringValue)
        }
        if !read.cover { read.cover = !AVMetadataItem.metadataItems(from: common, filteredByIdentifier: .commonIdentifierArtwork).isEmpty }
        return read
    }

    /// A second of a tone, as AAC in an M4A or as PCM in a CAF.
    private static func tone(_ url: URL, aac: Bool) -> URL? {
        let rate = 44100.0
        guard let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(rate))
        else { return nil }
        buffer.frameLength = buffer.frameCapacity
        for i in 0 ..< Int(buffer.frameLength) { buffer.floatChannelData![0][i] = Float(0.3 * sin(2 * .pi * 440 * Double(i) / rate)) }
        let settings: [String: Any] = aac
            ? [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: rate, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 64000]
            : [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16,
               AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false]
        do {
            let file = try AVAudioFile(forWriting: url, settings: settings)
            try file.write(from: buffer)
        } catch {
            return nil
        }
        return url
    }

    /// A 2×2 PNG, for the cover.
    private static let pixel = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAIAAAACCAIAAAD91JpzAAAAFklEQVR4nGP8z8DAwMDAxMDAwMDAAAANCAEC6tWYbAAAAABJRU5ErkJggg==") ?? Data()
}
