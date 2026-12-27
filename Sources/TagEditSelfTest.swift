import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// `--tags-selftest`: writes tags into short songs made on the spot, in a temporary folder, and checks that every tag
/// that wasn't edited survives, that the audio stays the same, and the moves, undo, track order and covers.
enum TagEditSelfTest {
    final class Report: @unchecked Sendable {
        var failures: Int32 = 0
        func check(_ ok: Bool, _ line: String) {
            if !ok { failures += 1 }
            print((ok ? "PASS  " : "FAIL  ") + line)
        }
    }

    static func run(extra: ((Report) async -> Void)? = nil) -> Int32 {
        let report = Report()
        final class Flag: @unchecked Sendable { var done = false }
        let flag = Flag()
        Task.detached {
            let root = FileManager.default.temporaryDirectory.appending(path: "muskey-tags-selftest-\(UUID().uuidString.prefix(8))")
            defer { try? FileManager.default.removeItem(at: root) }
            do {
                try await runAll(root, report)
                await extra?(report)
            } catch {
                report.check(false, "self-test stopped: \(error)")
            }
            DispatchQueue.main.async { flag.done = true }
        }
        // The edits ask the main thread for the app's folders, so it keeps running while they wait.
        let deadline = Date().addingTimeInterval(300)
        while !flag.done, Date() < deadline { RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.05)) }
        if !flag.done { report.check(false, "self-test didn't finish in 5 minutes") }
        return report.failures
    }

    private static func runAll(_ folder: URL, _ report: Report) async throws {
        let fm = FileManager.default
        let root = folder.appending(path: "Music")
        let outside = folder.appending(path: "Elsewhere")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        try fm.createDirectory(at: outside, withIntermediateDirectories: true)
        let realRoot = TagEdit.resolved(root)
        final class Changes: @unchecked Sendable { var done: [TagEdit.Done] = []; var moves: [(URL, URL)] = [] }
        let changes = Changes()
        await MainActor.run {
            TagEdit.host = TagEdit.Host(roots: { [realRoot] }, willMove: { changes.moves.append(($0, $1)) }, didChange: { changes.done += $0 })
        }

        // MARK: An M4A with tags of every kind

        let plain = outside.appending(path: "plain.m4a")
        try makeSong(plain, format: kAudioFormatMPEG4AAC)
        let song = root.appending(path: "June Harlow/Harbour/03 Slow Signal.m4a")
        try await tag(plain, into: song, title: "Slow Signal", artist: "June Harlow", album: "Harbour", track: 3, count: 9, cover: true)
        let tags = try await TagEdit.read(song)
        report.check(tags.title == "Slow Signal" && tags.artist == "June Harlow" && tags.album == "Harbour", "read: title, artist and album")
        report.check(tags.track == 3 && tags.trackCount == 9 && tags.disc == 1, "read: track 3 of 9, disc 1")
        var colon = tags
        colon.title = "Harbour Lights: Live"
        report.check(TagSuggest.fromFileName(outside.appending(path: "Harbour Lights_ Live.m4a"), tags: colon) == nil
            && TagSuggest.fromFileName(outside.appending(path: "Harbour Lights Live.m4a"), tags: colon)?.change.title == "Harbour Lights Live",
            "suggest: a file name with _ for a colon is no suggestion, another title is")
        report.check(tags.year == "2014" && tags.genre == "Rock" && tags.hasCover && tags.encoder == AlbumNames.encoder,
                     "read: year, genre from its number, cover and encoder (\(tags.year ?? "-"), \(tags.genre ?? "-"))")
        report.check(tags.editable && tags.format == "m4a" && tags.duration > 2.9, "read: editable M4A of 3 s")

        let inode = fileNumber(song)
        let added = TagWriter.addedDate(song)
        let oldHash = ContentHash.of(song)
        let oldAudio = try decode(song)
        var change = TagEdit.Change()
        change.title = "Slow Signals"
        change.genre = "Soul"
        var result = await TagEdit.apply([TagEdit.Edit(url: song, change: change)])
        let moved = root.appending(path: "June Harlow/Harbour/03 Slow Signals.m4a")
        report.check(result.failed.isEmpty && result.done.count == 1, "write: one song written")
        report.check(result.done.first?.to.path == TagEdit.resolved(moved).path && !fm.fileExists(atPath: song.path),
                     "move: the file was renamed after its new title")
        report.check(fileNumber(moved) == inode, "write: the file keeps its file number")
        report.check(TagWriter.addedDate(moved)?.tv_sec == added?.tv_sec, "move: the file keeps the date it was added")
        report.check(ContentHash.of(moved) != oldHash && result.done.first?.newHash == ContentHash.of(moved), "write: the content hash changed")
        let items = try await AVURLAsset(url: moved).load(.metadata)
        let ids = items.compactMap { $0.identifier?.rawValue }
        report.check(ids.contains("itsk/%A9lyr") && ids.contains("itsk/%A9cmt") && ids.contains("itlk/com.example.test.FLAG") && ids.contains("itsk/covr")
            && ids.contains("itsk/%A9too"), "merge: lyrics, comment, a freeform tag, the cover and the encoder survive")
        report.check(!ids.contains("itsk/gnre") && ids.contains("itsk/%A9gen"), "merge: a text genre replaces the numbered one")
        let links = await SourceLinks.read(file: moved)
        let linkTag = try await TagEdit.read(moved).link
        report.check(links.song == "https://example.com/watch?v=song" && links.album == "https://example.com/album" && linkTag == links.song,
                     "merge: the song's and the album's source links survive, and the source reads as the link")
        let common = try await AVURLAsset(url: moved).load(.commonMetadata)
        let commonTitle = try await common.first { $0.commonKey == .commonKeyTitle }?.load(.stringValue)
        report.check(commonTitle == "Slow Signals", "merge: players read the new title from the common tags")
        let newAudio = try decode(moved)
        report.check(same(newAudio, oldAudio), "write: the decoded audio is the same (\(oldAudio.count) and \(newAudio.count) samples)")
        report.check(changes.done.count == 1 && changes.moves.count == 1, "host: told about the move and the change")

        result = await TagEdit.apply([TagEdit.Edit(url: moved, change: change)])
        report.check(result.done.isEmpty && result.failed.isEmpty, "write: the same change again writes nothing")

        change = TagEdit.Change()
        change.year = "2015"
        change.link = "https://example.com/watch?v=other"
        result = await TagEdit.apply([TagEdit.Edit(url: moved, change: change)])
        let edited = await SourceLinks.read(file: moved)
        report.check(edited.song == "https://example.com/watch?v=other" && edited.album == "https://example.com/album",
                     "write: the link goes into the source atom, and the album's link stays")
        let again = try await AVURLAsset(url: moved).load(.metadata).compactMap { $0.identifier?.rawValue }
        let doubled = Dictionary(grouping: again, by: { $0 }).filter { $0.value.count > 1 }.keys.sorted()
        report.check(result.done.count == 1 && doubled.isEmpty, "write twice: no tag appears twice \(doubled)")
        report.check(try await TagEdit.read(moved).year == "2015" && fm.fileExists(atPath: moved.path), "write: the year, without a move")
        report.check(same(try decode(moved), oldAudio), "write twice: the decoded audio is still the same")

        // MARK: Undo

        var undone = await TagEdit.undo()
        report.check(try await TagEdit.read(moved).year == "2014" && undone?.done.first?.undo == true, "undo: the year is back")
        let linkBack = await SourceLinks.read(file: moved).song
        report.check(linkBack == "https://example.com/watch?v=song", "undo: the link is back")
        undone = await TagEdit.undo()
        let back = try await TagEdit.read(song)
        report.check(fm.fileExists(atPath: song.path) && !fm.fileExists(atPath: moved.path), "undo: the file moved back")
        report.check(back.title == "Slow Signal" && back.genre == "Rock", "undo: the title and genre are back (\(back.genre ?? "-"))")
        report.check(await !TagEdit.canUndo, "undo: nothing left to take back")

        // MARK: Album-wide edits and folder names

        for (number, title) in ["Tide", "Coast"].enumerated() {
            try await tag(plain, into: root.appending(path: "mira vale/Open Water/0\(number + 1) \(title).m4a"), title: title, artist: "mira vale",
                          album: "Open Water", track: number + 1, count: 2)
        }
        let album = ["01 Tide.m4a", "02 Coast.m4a"].map { root.appending(path: "mira vale/Open Water/\($0)") }
        result = await TagEdit.apply(TagEdit.album(album, TagEdit.Change(artist: "Mira Vale", albumArtist: "Mira Vale")))
        let folders = (try? fm.contentsOfDirectory(atPath: root.path)) ?? []
        report.check(result.done.count == 2 && folders.contains("Mira Vale") && !folders.contains("mira vale"),
                     "case: the artist's folder took the new case (\(folders.sorted()))")
        report.check(result.done.allSatisfy { $0.to.path.contains("/Mira Vale/Open Water/") } && result.done.allSatisfy { fm.fileExists(atPath: $0.to.path) },
                     "case: the songs report their new paths")

        // MARK: A place that is taken

        try await tag(plain, into: root.appending(path: "Ada/North/01 Rain.m4a"), title: "Rain", artist: "Ada", album: "North", track: 1, count: 1)
        let other = root.appending(path: "Ada/South/01 Rain.m4a")
        try await tag(plain, into: other, title: "Rain", artist: "Ada", album: "South", track: 1, count: 1)
        result = await TagEdit.apply([TagEdit.Edit(url: other, change: TagEdit.Change(album: "North"))])
        let south = (try? fm.contentsOfDirectory(atPath: root.appending(path: "Ada/South").path)) ?? []
        report.check(result.done.first?.to.lastPathComponent == "01 Rain 2.m4a" && !fm.fileExists(atPath: root.appending(path: "Ada/South").path),
                     "taken: the song gets a numbered name and its empty folder goes (\(result.done.first?.to.lastPathComponent ?? "-"), \(south))")

        // MARK: Track order

        let three = ["One", "Two", "Three"].enumerated().map { root.appending(path: "Ada/Three/0\($0 + 1) \($1).m4a") }
        for (number, url) in three.enumerated() {
            try await tag(plain, into: url, title: ["One", "Two", "Three"][number], artist: "Ada", album: "Three", track: number + 1, count: 0)
        }
        result = await TagEdit.apply(TagEdit.order([three[2], three[0], three[1]]))
        let names = (try? fm.contentsOfDirectory(atPath: root.appending(path: "Ada/Three").path).sorted()) ?? []
        report.check(names == ["01 Three.m4a", "02 One.m4a", "03 Two.m4a"], "order: renumbered 1…3 in the new order \(names)")
        report.check(try await TagEdit.read(root.appending(path: "Ada/Three/02 One.m4a")).trackCount == 3, "order: the track count is 3")

        // MARK: Cover and removing a field

        let cover = TagEdit.cover(from: picture(width: 1200, height: 900, png: true)) ?? Data()
        let tide = result.done.isEmpty ? URL(fileURLWithPath: "/") : root.appending(path: "Mira Vale/Open Water/01 Tide.m4a")
        result = await TagEdit.apply([TagEdit.Edit(url: tide, change: TagEdit.Change(albumArtist: "Mira Vale", cover: cover))])
        let written = await TagEdit.cover(of: tide)
        report.check(written.map(pixels) == 800 && written?.starts(with: [0xFF, 0xD8]) == true, "cover: a square JPEG of 800 pixels")
        result = await TagEdit.apply([TagEdit.Edit(url: tide, change: TagEdit.Change(albumArtist: "", cover: Data()))])
        let removed = try await TagEdit.read(tide)
        report.check(removed.albumArtist == nil && !removed.hasCover, "remove: album artist and cover are gone")

        // MARK: The album artist goes along with the artist

        let glow = root.appending(path: "June/Bright/01 Glow.m4a")
        try await tag(plain, into: glow, title: "Glow", artist: "June", album: "Bright", track: 1, count: 1)
        result = await TagEdit.apply([TagEdit.Edit(url: glow, change: TagEdit.Change(artist: "June Harlow"))])
        let renamed = result.done.first?.to ?? glow
        let carried = try await TagEdit.read(renamed)
        report.check(carried.artist == "June Harlow" && carried.albumArtist == "June Harlow" && renamed.path.contains("/June Harlow/Bright/"),
                     "artist: the album artist took the new artist and the song moved to its folder (\(carried.albumArtist ?? "-"), \(renamed.path))")
        undone = await TagEdit.undo()
        let carriedBack = try? await TagEdit.read(glow)
        report.check(carriedBack?.artist == "June" && carriedBack?.albumArtist == "June", "artist: undo puts the album artist back")
        let mixtape = root.appending(path: "Ada/Mixtape/01 Dune.m4a")
        try await tag(plain, into: mixtape, title: "Dune", artist: "Ada", album: "Mixtape", track: 1, count: 1)
        result = await TagEdit.apply([TagEdit.Edit(url: mixtape, change: TagEdit.Change(albumArtist: "Various Artists"))])
        let various = result.done.first?.to ?? mixtape
        result = await TagEdit.apply([TagEdit.Edit(url: various, change: TagEdit.Change(artist: "Ada Vale"))])
        let kept = try await TagEdit.read(result.done.first?.to ?? various)
        report.check(kept.artist == "Ada Vale" && kept.albumArtist == "Various Artists", "artist: an album of Various Artists keeps its album artist")

        // MARK: Songs that stay where they are

        let mix = root.appending(path: "My Mix/Wave.m4a")
        try await tag(plain, into: mix, title: "Wave", artist: "Ada", album: "Coast", track: 0, count: 0)
        result = await TagEdit.apply([TagEdit.Edit(url: mix, change: TagEdit.Change(artist: "Ada Vale"))])
        report.check(result.done.first?.moved == false && fm.fileExists(atPath: mix.path), "stay: a song in a folder of its own choosing stays")
        let away = outside.appending(path: "Away.m4a")
        try await tag(plain, into: away, title: "Away", artist: "Ada", album: "Coast", track: 0, count: 0)
        result = await TagEdit.apply([TagEdit.Edit(url: away, change: TagEdit.Change(artist: "Ada Vale"))])
        report.check(result.done.first?.moved == false && fm.fileExists(atPath: away.path), "stay: a song outside the music folders stays")

        // MARK: ALAC and MP4

        let alac = root.appending(path: "lossless.m4a")
        try makeSong(alac, format: kAudioFormatAppleLossless)
        let alacAudio = try decode(alac)
        result = await TagEdit.apply([TagEdit.Edit(url: alac, change: TagEdit.Change(title: "Glass", artist: "Ada", album: "Clear"))])
        let placed = root.appending(path: "Ada/Clear/Glass.m4a")
        report.check(fm.fileExists(atPath: placed.path), "ALAC: a loose song moved to its place")
        report.check(try await codec(placed) == kAudioFormatAppleLossless && same(try decode(placed), alacAudio), "ALAC: still lossless, the same audio")

        let mp4 = outside.appending(path: "video-audio.mp4")
        try await export(plain, to: mp4, type: .mp4)
        result = await TagEdit.apply([TagEdit.Edit(url: mp4, change: TagEdit.Change(title: "Clip", year: "2020"))])
        let mp4Tags = try await TagEdit.read(mp4)
        report.check(result.failed.isEmpty && mp4Tags.title == "Clip" && mp4Tags.year == "2020", "MP4: tags written")

        // MARK: MP3

        let mp3 = outside.appending(path: "song.mp3")
        let mp3Data = makeMP3(frames: 120)
        try mp3Data.write(to: mp3)
        let mp3Audio = mp3Data.suffix(from: Int(ID3Tag.audioStart(try FileHandle(forReadingFrom: mp3)) ?? 0))
        result = await TagEdit.apply([TagEdit.Edit(url: mp3, change: TagEdit.Change(title: "New", album: "Coast", track: 2, trackCount: 10, year: "2019"))])
        let mp3Tags = try await TagEdit.read(mp3)
        report.check(result.failed.isEmpty && mp3Tags.title == "New" && mp3Tags.album == "Coast" && mp3Tags.track == 2 && mp3Tags.trackCount == 10,
                     "MP3: title, album and track read back (\(result.failed.first?.failure.message ?? "written"))")
        report.check(mp3Tags.artist == "Ada Vale" && mp3Tags.hasCover && mp3Tags.encoder == AlbumNames.encoder, "MP3: artist, cover and encoder survive")
        let frames = try ID3Tag.parse([UInt8](Data(contentsOf: mp3)))?.frames.map(\.id) ?? []
        report.check(frames.contains("TXXX") && frames.contains("COMM") && !frames.contains("TSOT"), "MP3: other frames survive, the old sort title goes \(frames)")
        let newData = try Data(contentsOf: mp3)
        let newAudio3 = newData.suffix(from: Int(ID3Tag.audioStart(try FileHandle(forReadingFrom: mp3)) ?? 0))
        report.check(newAudio3 == mp3Audio && newData.count == mp3Data.count, "MP3: the audio is the same bytes at the same place")

        // MARK: Formats that aren't written

        let wav = outside.appending(path: "song.wav")
        try makeSong(wav, format: kAudioFormatLinearPCM)
        result = await TagEdit.apply([TagEdit.Edit(url: wav, change: TagEdit.Change(title: "Nope"))])
        report.check(result.failed.first?.failure == .format("WAV") && result.failed.first?.failure.message == "WAV tags can't be edited",
                     "WAV: refused with a message")

        // MARK: A file that has to grow

        let grow = outside.appending(path: "grow.m4a")
        try fm.copyItem(at: mix, to: grow)
        let before = ContentHash.of(grow)
        try TagWriter.lengthen(grow, format: "m4a")
        let grown = try await TagEdit.read(grow)
        report.check(ContentHash.of(grow) != before && grown.title == "Wave" && abs(grown.duration - 3) < 0.1, "grow: still plays, with another hash")

        // MARK: Single, Live or Album

        let single = root.appending(path: "Fen Ashby/Bright Coast/01 Bright Coast.m4a")
        try await tag(plain, into: single, title: "Bright Coast", artist: "Fen Ashby", album: "Bright Coast", track: 1, count: 1)
        report.check(try await TagEdit.read(single).shelf == nil, "mark: a download has none")
        result = await TagEdit.apply([TagEdit.Edit(url: single, change: TagEdit.Change(shelf: AlbumShelfMark.album.rawValue))])
        let marked = try await TagEdit.read(single)
        let markItems = try await AVURLAsset(url: single).load(.metadata)
        let markLinks = await SourceLinks.read(markItems)
        report.check(result.failed.isEmpty && marked.shelf == .album && marked.album == "Bright Coast" && fm.fileExists(atPath: single.path),
                     "mark: Album written, with the album's name and the place unchanged")
        report.check(markItems.contains { $0.identifier?.rawValue == "itlk/com.lowtechguys.Muskey.shelf" } && markLinks.song != nil,
                     "mark: kept as Muskey's freeform atom, next to the links")
        report.check(await TagEdit.shelfMark(markItems) == .album, "mark: the library's reader finds it")
        result = await TagEdit.apply([TagEdit.Edit(url: single, change: TagEdit.Change(shelf: "Live"))])
        report.check(try await TagEdit.read(single).shelf == .live, "mark: Live replaces Album, in any case")
        result = await TagEdit.apply([TagEdit.Edit(url: single, change: TagEdit.Change(shelf: ""))])
        let unmarkedIDs = try await AVURLAsset(url: single).load(.metadata).compactMap { $0.identifier?.rawValue }
        let unmarked = try await TagEdit.read(single).shelf
        report.check(unmarked == nil && !unmarkedIDs.contains("itlk/com.lowtechguys.Muskey.shelf"), "mark: an empty one removes it")
        _ = await TagEdit.undo()
        report.check(try await TagEdit.read(single).shelf == .live, "mark: undo puts it back")
        result = await TagEdit.apply([TagEdit.Edit(url: mp3, change: TagEdit.Change(year: "2020", shelf: "album"))])
        let mp3Read = try await TagEdit.read(mp3)
        report.check(result.failed.isEmpty && mp3Read.year == "2020" && mp3Read.shelf == .album, "mark: an MP3 keeps it in a TXXX frame")
        let mp3Items = (try? await AVURLAsset(url: mp3).load(.metadata)) ?? []
        report.check(await TagEdit.shelfMark(mp3Items) == .album, "mark: the library's reader finds it in an MP3")
        result = await TagEdit.apply([TagEdit.Edit(url: mp3, change: TagEdit.Change(shelf: "Live"))])
        let mp3Frames = try ID3Tag.parse([UInt8](Data(contentsOf: mp3).prefix(1 << 20)))?.frames.filter { $0.id == "TXXX" && ID3Tag.userTextName($0) == TagEdit.shelfKey } ?? []
        report.check(try await TagEdit.read(mp3).shelf == .live && mp3Frames.count == 1, "mark: Live replaces Album in an MP3, in one frame")
        result = await TagEdit.apply([TagEdit.Edit(url: mp3, change: TagEdit.Change(shelf: ""))])
        report.check(try await TagEdit.read(mp3).shelf == nil, "mark: an empty one removes it from an MP3")
        // The mark of the song whose cover its album shows.
        for (file, kind) in [(single, "M4A"), (mp3, "MP3")] {
            let before = try await TagEdit.read(file)
            result = await TagEdit.apply([TagEdit.Edit(url: file, change: TagEdit.Change(albumCover: true))])
            let marked = try await TagEdit.read(file)
            let items = try await AVURLAsset(url: file).load(.metadata)
            report.check(result.failed.isEmpty && marked.albumCover == true && marked.title == before.title && marked.link == before.link,
                         "album cover: an \(kind) keeps the mark and its other tags")
            report.check(await TagEdit.coverMarks(items).album, "album cover: the library's reader finds the mark in an \(kind)")
            result = await TagEdit.apply([TagEdit.Edit(url: file, change: TagEdit.Change(albumCover: false))])
            report.check(try await TagEdit.read(file).albumCover == nil, "album cover: false removes the mark from an \(kind)")
            _ = await TagEdit.undo()
            report.check(try await TagEdit.read(file).albumCover == true, "album cover: undo puts the mark back in an \(kind)")
            result = await TagEdit.apply([TagEdit.Edit(url: file, change: TagEdit.Change(album: "Another Album"))])
            let left = result.done.first?.to ?? file
            report.check(try await TagEdit.read(left).albumCover == nil, "album cover: a song that leaves its album drops the mark of an \(kind)")
            _ = await TagEdit.undo()
            _ = await TagEdit.apply([TagEdit.Edit(url: file, change: TagEdit.Change(albumCover: false))])
        }
        // The mark of Singles or Live, and a picture beside it in place of the song's cover.
        let pictures = [Data((0 ..< 9000).map { UInt8($0 % 251) }), Data((0 ..< 5000).map { UInt8($0 % 13) })]
        for (file, kind) in [(single, "M4A"), (mp3, "MP3")] {
            let before = try await TagEdit.read(file), ownCover = await TagEdit.cover(of: file)
            result = await TagEdit.apply([TagEdit.Edit(url: file, change: TagEdit.Change(shelfCover: true, albumPicture: pictures[0]))])
            let marked = try await TagEdit.read(file)
            report.check(result.failed.isEmpty && marked.shelfCover == true && marked.albumCover == nil && marked.title == before.title
                && marked.albumPicture == TagEdit.pictureName(pictures[0]), "shelf cover: an \(kind) keeps the mark and the picture's name")
            report.check(await TagEdit.albumPicture(of: file) == pictures[0], "shelf cover: the picture is read back from an \(kind)")
            report.check(await TagEdit.cover(of: file) == ownCover, "shelf cover: an \(kind) keeps its own cover")
            report.check(await TagEdit.coverMarks(try await AVURLAsset(url: file).load(.metadata))
                == TagEdit.CoverMarks(shelf: true, picture: TagEdit.pictureName(pictures[0])), "shelf cover: the library's reader finds both in an \(kind)")
            _ = await TagEdit.apply([TagEdit.Edit(url: file, change: TagEdit.Change(albumPicture: pictures[1]))])
            report.check(await TagEdit.albumPicture(of: file) == pictures[1], "shelf cover: another picture takes its place in an \(kind)")
            _ = await TagEdit.undo()
            report.check(await TagEdit.albumPicture(of: file) == pictures[0], "shelf cover: undo puts the first picture back in an \(kind)")
            _ = await TagEdit.apply([TagEdit.Edit(url: file, change: TagEdit.Change(albumCover: true))])
            let moved = try await TagEdit.read(file)
            report.check(moved.albumCover == true && moved.shelfCover == nil && moved.albumPicture == nil,
                         "shelf cover: a pick for the album takes the shelf's mark and picture from an \(kind)")
            _ = await TagEdit.undo()
            let back = try await TagEdit.read(file)
            report.check(back.albumCover == nil && back.shelfCover == true && back.albumPicture == marked.albumPicture, "shelf cover: undo puts both back in an \(kind)")
            _ = await TagEdit.apply([TagEdit.Edit(url: file, change: TagEdit.Change(shelfCover: false))])
            let gone = try await TagEdit.read(file)
            report.check(gone.shelfCover == nil && gone.albumPicture == nil, "shelf cover: the picture goes with the mark in an \(kind)")
        }

        // MARK: What Analyze saves

        let sound = SongSound(features: (0 ..< SongSound.size).map { sinf(Float($0)) * 0.4 }, confidences: ["electric_guitar": 0.52, "singing": 0.01],
                              danceability: 1.234, onsets: 4.5, brightness: 1830, loudness: -9.5, range: 6.2)
        report.check(sound != nil && SongSound(text: sound?.text) == sound && abs((sound?.confidence("electric_guitar") ?? 0) - 0.52) < 0.02
            && (sound?.text.count ?? 0) < 1200 && SongSound(text: sound?.text.replacingOccurrences(of: "\"version\":1,", with: "\"version\":0,")) == nil,
            "analysis: the measures of a song's sound read back from their text")
        let found = AnalysisTags.Values(key: "F#m", bpm: 87.6, loudness: -9.5, peak: 0.97, sound: sound)
        let analysed = outside.appending(path: "analysed.m4a")
        try makeSong(analysed, format: kAudioFormatMPEG4AAC)
        for file in [mp3, analysed] {
            let kind = file.pathExtension.uppercased()
            report.check(await AnalysisTags.write(found, to: file), "analysis: written into an \(kind)")
            let read = try await TagEdit.read(file)
            report.check(read.key == "F#m" && read.bpm == 88 && read.trackGain == "-8.50 dB" && read.trackPeak == "0.970000",
                         "analysis: key, tempo and ReplayGain read back from an \(kind) (\(read.key ?? "-"), \(read.bpm ?? 0), \(read.trackGain ?? "-"))")
            let items = (try? await AVURLAsset(url: file).load(.metadata)) ?? []
            let values = await AnalysisTags.read(items)
            report.check(values.key == "F#m" && values.bpm == 88 && values.loudness.map { abs($0 + 9.5) < 0.01 } == true && values.peak == 0.97
                            && values.sound == sound,
                         "analysis: the libraries read them from an \(kind)")
            report.check(!(await AnalysisTags.write(AnalysisTags.Values(key: "Am", bpm: 120, loudness: -12), to: file)),
                         "analysis: values already in an \(kind) stay")
            let timing = LyricsTiming(shift: -0.75, mark: "24/12/190", at: 1000)
            report.check(await TagEdit.keep(timing, in: file), "lyrics timing: written into an \(kind)")
            let timed = (try? await AVURLAsset(url: file).load(.metadata)) ?? []
            report.check(LyricsTiming(text: await TagEdit.lyricsTiming(timed)) == timing, "lyrics timing: the libraries read it from an \(kind)")
            _ = await TagEdit.keep(LyricsTiming(shift: 3, mark: timing.mark, at: 900), in: file)
            var kept = try await TagEdit.read(file)
            report.check(LyricsTiming(text: kept.lyricsTiming) == timing && kept.key == "F#m", "lyrics timing: an older one leaves an \(kind) as it is")
            _ = await TagEdit.keep(LyricsTiming(shift: 0, mark: timing.mark, at: 1100), in: file)
            kept = try await TagEdit.read(file)
            report.check(LyricsTiming(text: kept.lyricsTiming)?.shift == 0, "lyrics timing: a reset replaces it in an \(kind)")
        }

        try await chapters(plain, root: root, outside: outside, report)
    }

    // MARK: Chapters

    /// A song with chapters like a video that yt-dlp downloads: tags before the audio, a chapter track and the Nero
    /// chapters of `udta/chpl`, and a last chapter that ends after the audio. Edits keep the chapters and the audio as
    /// they were, while the tags grow and shrink. ffmpeg makes the song, so the check needs it installed.
    private static func chapters(_ plain: URL, root: URL, outside: URL, _ report: Report) async throws {
        guard let ffmpeg = ["/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg"].first(where: FileManager.default.isExecutableFile(atPath:)) else {
            print("SKIP  chapters: no ffmpeg to make a song with chapters")
            return
        }
        let song = root.appending(path: "Fen Ashby/Live Set/01 Live Set.m4a")
        try FileManager.default.createDirectory(at: song.deletingLastPathComponent(), withIntermediateDirectories: true)
        let meta = outside.appending(path: "chapters.txt")
        try """
        ;FFMETADATA1
        title=Live Set
        artist=Fen Ashby
        album=Live Set
        [CHAPTER]
        TIMEBASE=1/1000
        START=0
        END=1500
        title=Opening
        [CHAPTER]
        TIMEBASE=1/1000
        START=1500
        END=3300
        title=Closing

        """.write(to: meta, atomically: true, encoding: .utf8)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: ffmpeg)
        process.arguments = ["-v", "error", "-y", "-i", plain.path, "-i", meta.path, "-map", "0:a", "-c", "copy", "-map_metadata", "1",
                             "-map_chapters", "1", "-movflags", "+faststart", "-f", "mp4", song.path]
        try process.run()
        process.waitUntilExit()
        let audio = try decode(song)
        let made = await TagWriter.chapterCount(song)
        report.check(process.terminationStatus == 0 && made == 2 && hasNeroChapters(song), "chapters: a song with two chapters, made by ffmpeg")

        func kept(_ line: String) async throws {
            report.check(await TagWriter.chapterCount(song) == 2 && hasNeroChapters(song), "chapters: \(line), both kinds of chapters kept")
            report.check(same(try decode(song), audio), "chapters: \(line), the same audio")
        }
        var result = await TagEdit.apply([TagEdit.Edit(url: song, change: TagEdit.Change(shelf: "live"))])
        var read = try await TagEdit.read(song)
        report.check(result.failed.isEmpty && read.shelf == .live, "chapters: Live written into a song with chapters")
        try await kept("after Live")
        let long = String(repeating: "Live Set at the Harbour, ", count: 40) + "the end"
        result = await TagEdit.apply([TagEdit.Edit(url: song, change: TagEdit.Change(title: long))])
        read = try await TagEdit.read(song)
        report.check(result.failed.isEmpty && read.title == long,
                     "chapters: a longer title moves the audio after the tags")
        try await kept("after a longer title")
        result = await TagEdit.apply([TagEdit.Edit(url: song, change: TagEdit.Change(title: "Live Set", shelf: ""))])
        read = try await TagEdit.read(song)
        report.check(result.failed.isEmpty && read.shelf == nil, "chapters: shorter tags leave free space before the audio")
        try await kept("after shorter tags")
    }

    /// The song has the Nero chapters that ffmpeg and yt-dlp write in `moov/udta/chpl`.
    private static func hasNeroChapters(_ url: URL) -> Bool {
        guard let data = try? Data(contentsOf: url, options: .alwaysMapped), let top = MPEG4Tags.atoms(data, 0, data.count),
              let moov = top.first(where: { $0.type == "moov" }), let children = MPEG4Tags.atoms(data, moov.body, moov.end),
              let udta = children.first(where: { $0.type == "udta" }), let parts = MPEG4Tags.atoms(data, udta.body, udta.end)
        else { return false }
        return parts.contains { $0.type == "chpl" }
    }

    // MARK: Making songs

    static func makeSong(_ url: URL, format: AudioFormatID, seconds: Double = 3) throws {
        try? FileManager.default.removeItem(at: url)
        var settings: [String: Any] = [AVFormatIDKey: format, AVSampleRateKey: 44100, AVNumberOfChannelsKey: 2]
        if format == kAudioFormatMPEG4AAC { settings[AVEncoderBitRateKey] = 128_000 }
        if format == kAudioFormatAppleLossless { settings[AVEncoderBitDepthHintKey] = 16 }
        if format == kAudioFormatLinearPCM {
            settings[AVLinearPCMBitDepthKey] = 16
            settings[AVLinearPCMIsFloatKey] = false
        }
        let file = try AVAudioFile(forWriting: url, settings: settings)
        let frames = AVAudioFrameCount(seconds * 44100)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frames) else { return }
        buffer.frameLength = frames
        for channel in 0 ..< Int(file.processingFormat.channelCount) {
            for frame in 0 ..< Int(frames) {
                buffer.floatChannelData?[channel][frame] = Float(sin(Double(frame) * 2 * .pi * 440 / 44100) * 0.3)
            }
        }
        try file.write(from: buffer)
    }

    /// Writes `source` at `target` with tags like a download of Muskey, plus lyrics, a comment, a numbered genre and a
    /// freeform tag of another app.
    static func tag(_ source: URL, into target: URL, title: String, artist: String, album: String, track: Int, count: Int, cover: Bool = false) async throws {
        var tags = AlbumTags(title: title, artist: artist, album: album, albumArtist: artist, track: track, tracks: count, year: 2014)
        tags.disc = 1
        var items = AlbumNames.metadata(tags, cover: cover ? TagEdit.cover(from: picture(width: 300, height: 300, png: false)) : nil)
        if track == 0 { items.removeAll { $0.identifier == .iTunesMetadataTrackNumber || $0.identifier == .iTunesMetadataDiscNumber } }
        func add(_ identifier: AVMetadataIdentifier, _ value: any NSCopying & NSObjectProtocol, type: CFString? = nil) {
            let item = AVMutableMetadataItem()
            item.identifier = identifier
            item.value = value
            if let type { item.dataType = type as String }
            items.append(item)
        }
        add(.iTunesMetadataLyrics, "la la la" as NSString)
        add(.iTunesMetadataUserComment, "a comment" as NSString)
        add(.iTunesMetadataPredefinedGenre, Data([0, 18]) as NSData, type: kCMMetadataBaseDataType_RawData)
        for (key, value) in [("com.example.test.FLAG", "1"), ("com.lowtechguys.Muskey.source", "https://example.com/watch?v=song"),
                             ("com.lowtechguys.Muskey.album-source", "https://example.com/album")]
        {
            let freeform = AVMutableMetadataItem()
            freeform.keySpace = AVMetadataKeySpace(rawValue: "itlk")
            freeform.key = key as NSString
            freeform.value = value as NSString
            freeform.dataType = kCMMetadataBaseDataType_UTF8 as String
            items.append(freeform)
        }
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard await AlbumNames.write(source, metadata: items, to: target) == target else { throw TagEdit.Failure.notWritten }
    }

    static func export(_ source: URL, to target: URL, type: AVFileType) async throws {
        try? FileManager.default.removeItem(at: target)
        guard let session = AVAssetExportSession(asset: AVURLAsset(url: source), presetName: AVAssetExportPresetPassthrough) else { return }
        try await session.export(to: target, as: type)
    }

    /// Silent MPEG-1 Layer III frames at 128 kbit/s, after an ID3 v2.3 tag with the frames of other apps.
    static func makeMP3(frames: Int) -> Data {
        func text(_ id: String, _ value: String) -> ID3Tag.Frame { ID3Tag.Frame(id: id, flags: [0, 0], body: ID3Tag.textBody(value, major: 3)) }
        let jpeg = [UInt8](TagEdit.cover(from: picture(width: 64, height: 64, png: false)) ?? Data())
        let tagFrames = [
            text("TIT2", "Old"), text("TSOT", "Old"), text("TPE1", "Ada Vale"), text("TSSE", AlbumNames.encoder),
            ID3Tag.Frame(id: "TXXX", flags: [0, 0], body: [0] + Array("custom".utf8) + [0] + Array("keep".utf8)),
            ID3Tag.Frame(id: "COMM", flags: [0, 0], body: [0] + Array("eng".utf8) + [0] + Array("a comment".utf8)),
            ID3Tag.Frame(id: "APIC", flags: [0, 0], body: [0] + Array("image/jpeg".utf8) + [0, 3, 0] + jpeg),
        ]
        var data = Data(ID3Tag.build(major: 3, frames: tagFrames, room: nil))
        let frame = [UInt8(0xFF), 0xFB, 0x90, 0x00] + [UInt8](repeating: 0, count: 413)
        for _ in 0 ..< frames { data.append(contentsOf: frame) }
        return data
    }

    static func picture(width: Int, height: Int, png: Bool) -> Data {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(CGColor(red: 0.6, green: 0.4, blue: 0.2, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let out = NSMutableData()
        let destination = CGImageDestinationCreateWithData(out, (png ? UTType.png : UTType.jpeg).identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        CGImageDestinationFinalize(destination)
        return out as Data
    }

    static func pixels(_ data: Data) -> Int {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return 0 }
        return image.width == image.height ? image.width : -1
    }

    // MARK: Checks

    static func fileNumber(_ url: URL) -> UInt64? {
        var info = stat()
        return stat(url.path, &info) == 0 ? UInt64(info.st_ino) : nil
    }

    /// The decoded samples of the first channel.
    static func decode(_ url: URL) throws -> [Float] {
        let file = try AVAudioFile(forReading: url)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)) else { return [] }
        try file.read(into: buffer)
        guard let channel = buffer.floatChannelData?[0] else { return [] }
        return Array(UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
    }

    /// The same samples, apart from the rounding of the decoder, which differs by a few ten-millionths between runs.
    static func same(_ a: [Float], _ b: [Float]) -> Bool {
        a.count == b.count && zip(a, b).allSatisfy { abs($0 - $1) < 1e-4 }
    }

    static func codec(_ url: URL) async throws -> AudioFormatID? {
        let track = try await AVURLAsset(url: url).loadTracks(withMediaType: .audio).first
        guard let description = try await track?.load(.formatDescriptions).first else { return nil }
        return CMFormatDescriptionGetMediaSubType(description)
    }
}
