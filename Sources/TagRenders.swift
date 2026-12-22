import AppKit
import SwiftUI

/// `--tags-render DIR`: the tag editor's screens with invented songs, in light and dark, without starting the app: the
/// tag sheet of an album with changed cells, a selection of several cells and an edit, the sheet while rows are dragged,
/// the Downloads tab with suggestions, the back of the record with the tags of a download, and the review of an album
/// that downloads.
@MainActor func renderTagPreviews(to dir: String) {
    let only = TestFlags.value("--render-only")
    func write(_ view: some View, _ name: String, _ scheme: ColorScheme) {
        let file = "\(name)-\(scheme == .dark ? "dark" : "light")"
        if let only, !file.contains(only) { return }
        let renderer = ImageRenderer(content: view.environment(\.colorScheme, scheme).environment(\.renderingPreview, true))
        renderer.scale = 2
        if let image = renderer.nsImage, let tiff = image.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
            try? png.write(to: URL(fileURLWithPath: dir).appending(path: "\(file).png"))
            print(URL(fileURLWithPath: dir).appending(path: "\(file).png").path)
        }
    }
    func backdrop(_ scheme: ColorScheme) -> Color { scheme == .dark ? Color(white: 0.12) : Color(white: 0.9) }

    let titles = ["Slow Signal", "Low Tide", "Paper Moon", "Lighthouse", "Harbour Lights", "Glass Weather", "Saltwater", "Open Water", "Driftwood",
                  "Northern Line"]
    func albumRows(_ count: Int = 10) -> [TagTableModel.Row] {
        titles.prefix(count).enumerated().map { index, title in
            var tags = TagEdit.Tags()
            tags.title = title
            tags.artist = index == 3 ? "June Harlow feat. Mira Vale" : "June Harlow"
            tags.album = "Harbour"
            tags.albumArtist = "June Harlow"
            tags.track = index + 1
            tags.year = "2019"
            tags.genre = "Folk"
            tags.format = "m4a"
            tags.editable = true
            return TagTableModel.Row(id: "\(index)", url: URL(fileURLWithPath: "/music/June Harlow/Harbour/\(title).m4a"), tags: tags)
        }
    }
    let cover = HUDSample.cover

    for scheme in [ColorScheme.light, .dark] {
        // The sheet of an album: the year typed once for every song, two artists changed, a block of cells selected
        // and a title being typed.
        do {
            let table = TagTableModel(mode: .album, rows: albumRows())
            table.stacked = true
            table.coverImage = cover
            table.set("2020", cells: [TagCell(row: nil, field: .year)])
            table.set("June Harlow", cells: [TagCell(row: 3, field: .artist)])
            table.set("Low Tide (Acoustic)", cells: [TagCell(row: 1, field: .title)])
            table.drag(from: TagCell(row: 4, field: .title), to: TagCell(row: 6, field: .artist))
            let sheet = TagSheetModel(table: table, title: "Harbour")
            write(TagSheetView(sheet: sheet, table: table).frame(width: TagSheet.width + TagSheet.margin * 2, height: TagSheet.height(for: sheet) + TagSheet.margin * 2)
                .background(backdrop(scheme)), "tags-sheet", scheme)

            // The covers of an album whose songs carry several, on the one in use and on another one.
            let several = TagTableModel(mode: .album, rows: albumRows())
            several.stacked = true
            several.covers = [("0", ["0", "1", "2", "4"]), ("3", ["3"]), ("5", ["5", "6", "7", "8", "9"])].enumerated().map { index, group in
                TagTableModel.AlbumCover(id: group.0, rows: group.1, image: index == 0 ? cover ?? CoverPlates.plate(2) : CoverPlates.plate(index))
            }
            several.coverImage = cover
            for start in [0, 1] {
                write(AlbumCoverPicker(table: several, start: start) {}.background(backdrop(scheme)), "tags-covers-\(start)", scheme)
            }
            let severalSheet = TagSheetModel(table: several, title: "Harbour")
            write(TagSheetView(sheet: severalSheet, table: several)
                .frame(width: TagSheet.width + TagSheet.margin * 2, height: TagSheet.height(for: severalSheet) + TagSheet.margin * 2)
                .background(backdrop(scheme)), "tags-covers-sheet", scheme)

            // Typing into a cell, with several cells of the column selected.
            let typing = TagTableModel(mode: .album, rows: albumRows())
            typing.stacked = true
            typing.coverImage = cover
            typing.drag(from: TagCell(row: 2, field: .artist), to: TagCell(row: 5, field: .artist))
            typing.type("M")
            typing.update(draft: "Mira Val")
            let typingSheet = TagSheetModel(table: typing, title: "Harbour")
            write(TagSheetView(sheet: typingSheet, table: typing)
                .frame(width: TagSheet.width + TagSheet.margin * 2, height: TagSheet.height(for: typingSheet) + TagSheet.margin * 2)
                .background(backdrop(scheme)), "tags-sheet-typing", scheme)

            // Two rows dragged to a new place, and the numbers of the songs after an earlier move.
            let dragging = TagTableModel(mode: .album, rows: albumRows())
            dragging.stacked = true
            dragging.coverImage = cover
            dragging.moveRows([8], to: 2)
            dragging.selectRows([5, 6])
            dragging.drag = ([5, 6], 1)
            let dragSheet = TagSheetModel(table: dragging, title: "Harbour")
            write(TagSheetView(sheet: dragSheet, table: dragging)
                .frame(width: TagSheet.width + TagSheet.margin * 2, height: TagSheet.height(for: dragSheet) + TagSheet.margin * 2)
                .background(backdrop(scheme)), "tags-sheet-drag", scheme)

            // Songs of several albums from Recents, one of them a FLAC that can't be written.
            var songs = albumRows(4)
            songs[1].values[.album] = "Night Garden"
            songs[1].original.album = "Night Garden"
            songs[2].editable = false
            songs[2].failure = "FLAC tags can't be edited"
            // A year tag that holds a whole release date, which the Year column shows as its year.
            songs[3].values[.year] = "2023"
            songs[3].original.year = "2023-03-14"
            let few = TagTableModel(mode: .songs, rows: songs)
            few.set("Mira Vale", cells: [TagCell(row: 0, field: .artist)])
            let fewSheet = TagSheetModel(table: few, title: "4 songs")
            write(TagSheetView(sheet: fewSheet, table: few)
                .frame(width: TagSheet.width + TagSheet.margin * 2, height: TagSheet.height(for: fewSheet) + TagSheet.margin * 2)
                .background(backdrop(scheme)), "tags-sheet-songs", scheme)
        }

        // ⌘I's inspector for a recording, for a single downloaded from a video with what its file name and Noiseblend
        // suggest, and for three songs of an album with a lower-case name.
        do {
            func one(_ tags: TagEdit.Tags, alone: Bool) -> TagTableModel {
                var tags = tags
                tags.format = "m4a"
                tags.editable = true
                let row = TagTableModel.Row(id: "one", url: URL(fileURLWithPath: "/music/one.m4a"), tags: tags)
                let table = TagTableModel(mode: .songs, rows: [row], columns: TagEditorApp.inspectorFields)
                table.stacked = true
                if alone { table.alone = [row.id] }
                return table
            }
            func inspect(_ table: TagTableModel, _ suggestions: [TagSuggest.Suggestion], _ name: String) {
                let sheet = TagSheetModel(table: table, title: table.rows.count == 1 ? table.rows[0].value(.title) : "Northern Lines")
                sheet.suggestions = suggestions
                write(TagSheetView(sheet: sheet, table: table)
                    .frame(width: TagSheet.width + TagSheet.margin * 2, height: TagSheet.height(for: sheet) + TagSheet.margin * 2)
                    .background(backdrop(scheme)), name, scheme)
            }

            var recording = TagEdit.Tags()
            recording.artist = "Recordings"
            inspect(one(recording, alone: false), [TagSuggest.Suggestion(source: .fileName, change: TagEdit.Change(title: "Recording 2026-12-12 16.38.05"))],
                  "tags-inspector-recording")

            // Title and Artist hold other values, so they show the tag icon. The year of the page and Noiseblend's differ, so
            // the empty Year shows the split pill.
            var video = TagEdit.Tags()
            video.title = "Ada Vale - Glass Harbour (Live at the Roundhouse) [Official Video]"
            video.artist = "AdaValeVEVO"
            let single = one(video, alone: true)
            single.coverImage = cover
            single.click(TagCell(row: 0, field: .artist))
            inspect(single, [TagSuggest.Suggestion(source: .fileName, change: TagEdit.Change(title: "Glass Harbour (Live at the Roundhouse)", artist: "Ada Vale")),
                           TagSuggest.Suggestion(source: .page, change: TagEdit.Change(title: "Glass Harbour (Live at the Roundhouse)", artist: "Ada Vale", year: "2023")),
                           TagSuggest.Suggestion(source: .noiseblend, change: TagEdit.Change(title: "Glass Harbour (Live at the Roundhouse)", artist: "Ada Vale",
                                                                                             album: "Lantern Days", track: 4, trackCount: 11, year: "2019"))],
                  "tags-inspector-single")

            // The Release menu: its icon alone beside a long album name, and Mixed for songs that differ.
            var long = TagEdit.Tags()
            long.title = "Northbound"
            long.artist = "Mira Vale"
            long.album = "The Long Winding Collection of Every Song Recorded in the Spring Sessions at the Harbour (Deluxe Edition)"
            // A whole release date, which the Year row shows as its year.
            long.year = "2019-03-01"
            inspect(one(long, alone: false), [], "tags-inspector-long-album")
            var mixedRows = albumRows(3)
            mixedRows[0].values[.album] = "Singles"
            let mixed = TagTableModel(mode: .songs, rows: mixedRows)
            mixed.selectRows([0, 1])
            let mixedSheet = TagSheetModel(table: mixed, title: "3 songs")
            write(TagSheetView(sheet: mixedSheet, table: mixed)
                .frame(width: TagSheet.width + TagSheet.margin * 2, height: TagSheet.height(for: mixedSheet) + TagSheet.margin * 2)
                .background(backdrop(scheme)), "tags-release-mixed", scheme)

            let three = ["Tidewater", "Paper Lantern", "Signal Hill"].enumerated().map { index, title in
                var tags = TagEdit.Tags()
                tags.title = title
                tags.artist = index == 1 ? "The Quiet Arcs, Mira Ondes" : "The Quiet Arcs"
                tags.album = "northern lines"
                tags.albumArtist = "The Quiet Arcs"
                tags.track = index + 2
                tags.format = "m4a"
                tags.editable = true
                return TagTableModel.Row(id: "\(index)", url: URL(fileURLWithPath: "/music/The Quiet Arcs/northern lines/\(title).m4a"), tags: tags)
            }
            let album = TagTableModel(mode: .album, rows: three)
            album.stacked = true
            album.coverImage = cover
            inspect(album, [TagSuggest.Suggestion(source: .noiseblend, change: TagEdit.Change(album: "Northern Lines", year: "2021"))], "tags-inspector-album")
        }

        // An album that downloads into the library: six songs done, two downloading, one queued and one that the library
        // has already, with a title typed before its song arrived. Once every song is written, Save takes the typed tags.
        for (name, done) in [("tags-review", false), ("tags-review-done", true)] {
            let rows = albumRows().enumerated().map { index, row in
                var row = row
                row.download = index == 9 ? .skipped : done || index < 6 ? nil : index == 6 ? .downloading(0.62) : index == 7 ? .downloading(0.14) : .queued
                if !done, index >= 6 { row.url = nil }
                row.source = "Spotify"
                return row
            }
            let table = TagTableModel(mode: .album, rows: rows)
            table.coverImage = cover
            table.set("Glass Weather (Demo)", cells: [TagCell(row: 5, field: .title)])
            let sheet = TagSheetModel(table: table, title: "Harbour", kind: .adding("render"))
            sheet.downloaded = done ? 10 : 6
            sheet.total = 10
            sheet.ready = done
            write(TagSheetView(sheet: sheet, table: table).frame(width: TagSheet.width + TagSheet.margin * 2, height: TagSheet.height(for: sheet) + TagSheet.margin * 2)
                .background(backdrop(scheme)), name, scheme)
        }

        // An album whose add ended with two songs that failed: each one shows Retry, and the header has Retry for both.
        do {
            let rows = albumRows().enumerated().map { index, row in
                var row = row
                if index == 4 || index == 8 {
                    row.url = nil
                    row.download = .failed
                } else if index == 9 {
                    row.url = nil
                    row.download = .skipped
                }
                row.source = "YouTube"
                return row
            }
            let table = TagTableModel(mode: .album, rows: rows)
            table.coverImage = cover
            let sheet = TagSheetModel(table: table, title: "Harbour", kind: .adding("render"))
            sheet.downloaded = 8
            sheet.total = 10
            sheet.failed = 2
            sheet.ready = true
            write(TagSheetView(sheet: sheet, table: table).frame(width: TagSheet.width + TagSheet.margin * 2, height: TagSheet.height(for: sheet) + TagSheet.margin * 2)
                .background(backdrop(scheme)), "tags-retry", scheme)
        }

        // An album of one song that downloads into the library, which shows as a single unless Album is picked, and a
        // song alone in its album among songs of Recents.
        do {
            var row = albumRows(1)[0]
            row.values[.title] = "Bright Coast"
            row.original.title = "Bright Coast"
            row.values[.album] = "Bright Coast"
            row.original.album = "Bright Coast"
            row.url = nil
            row.download = .downloading(0.48)
            row.source = "YouTube"
            let table = TagTableModel(mode: .album, rows: [row])
            table.coverImage = cover
            let sheet = TagSheetModel(table: table, title: "Bright Coast", kind: .adding("render"))
            sheet.downloaded = 0
            sheet.total = 1
            write(TagSheetView(sheet: sheet, table: table).frame(width: TagSheet.width + TagSheet.margin * 2, height: TagSheet.height(for: sheet) + TagSheet.margin * 2)
                .background(backdrop(scheme)), "tags-release-adding", scheme)

            let songs = TagTableModel(mode: .songs, rows: albumRows(3))
            songs.alone = [songs.rows[1].id]
            songs.selectRows([1])
            songs.setRelease(.album)
            let songsSheet = TagSheetModel(table: songs, title: "3 songs")
            write(TagSheetView(sheet: songsSheet, table: songs)
                .frame(width: TagSheet.width + TagSheet.margin * 2, height: TagSheet.height(for: songsSheet) + TagSheet.margin * 2)
                .background(backdrop(scheme)), "tags-release-songs", scheme)
        }

        // The Downloads tab, in the library, with the suggestions of each song.
        do {
            let downloads = previewDownloads
            let rows = previewDownloadRows()
            let list = DownloadsList.shared
            list.preview(rows: rows)
            for (index, item) in downloads.enumerated() {
                guard let title = item.3 else { continue }
                var change = TagEdit.Change()
                change.title = title
                change.artist = item.4
                list.table.suggest([TagSuggest.Suggestion(source: .page, change: change)], for: "\(index)")
            }
            list.table.click(TagCell(row: 0, field: .title))
            let hud = HUDModel()
            hud.phase = .idle
            hud.libraryShown = true
            hud.library.previewView(.downloads)
            write(HUDView(model: hud).frame(width: HUDPanel.size.width, height: HUDPanel.size.height).background(backdrop(scheme)), "tags-downloads", scheme)

            // The first song typed into, with its title written and the artist taken from the suggestion.
            // The title typed, ⇥ to the artist, ⇥ again to take its suggestion, and the album being typed.
            list.table.set("Low Tide", cells: [TagCell(row: 0, field: .title)])
            list.table.next(1)
            list.table.next(1, take: true)
            list.table.type("H")
            list.table.update(draft: "Harbo")
            write(HUDView(model: hud).frame(width: HUDPanel.size.width, height: HUDPanel.size.height).background(backdrop(scheme)), "tags-downloads-typed", scheme)

            // The downloads that run, above the songs that wait: an album, one after its ✕, one that failed, the song of
            // the link hotkey, a link that waits for it and a song that failed.
            let active = ActiveDownloads.shared
            previewActiveDownloads()
            write(HUDView(model: hud).frame(width: HUDPanel.size.width, height: HUDPanel.size.height).background(backdrop(scheme)), "tags-downloads-active", scheme)
            list.preview(rows: [])
            write(HUDView(model: hud).frame(width: HUDPanel.size.width, height: HUDPanel.size.height).background(backdrop(scheme)), "tags-downloads-active-only", scheme)
            active.preview()

            write(HUDView(model: hud).frame(width: HUDPanel.size.width, height: HUDPanel.size.height).background(backdrop(scheme)), "tags-downloads-empty", scheme)
        }

        // The back of the record after a link download, in both layouts, and the reminder of the downloads that wait.
        for card in [false, true] {
            let model = HUDSample.model(card: card, relative: true, waveform: (true, .ribbon))
            model.picking = false
            model.shift = 0
            model.track = NowPlaying.Track(title: "June Harlow - Low Tide (Official Video) [4K]", artist: "JuneHarlowVEVO", album: nil, duration: 214,
                                           elapsed: 12, timestamp: HUDSample.track.timestamp, rate: 1, bundleID: FilePlayer.bundleID)
            model.tagsDraft = TagsDraft(id: "render", values: [.track: "", .title: "Low Tide", .artist: "June Harlow", .album: ""],
                                        original: [.track: "", .title: "June Harlow - Low Tide (Official Video) [4K]", .artist: "JuneHarlowVEVO", .album: ""],
                                        source: "YouTube")
            write(HUDView(model: model).frame(width: HUDPanel.size.width, height: HUDPanel.size.height).background(backdrop(scheme)),
                  "tags-record\(card ? "-card" : "")", scheme)
            model.tagsDraft = nil
            model.waitingDownloads = 2
            write(HUDView(model: model).frame(width: HUDPanel.size.width, height: HUDPanel.size.height).background(backdrop(scheme)),
                  "tags-reminder\(card ? "-card" : "")", scheme)
            // A long key title, which starts close to the reminder in the wide layout.
            guard !card else { continue }
            model.key = DetectedKey(pitchClass: 6, minor: false)
            model.waitingDownloads = 12
            write(HUDView(model: model).frame(width: HUDPanel.size.width, height: HUDPanel.size.height).background(backdrop(scheme)), "tags-reminder-long", scheme)
        }
    }
}

/// The songs that wait in Downloads, for the renders and for `--downloads-preview`: the title and the artist of the
/// file, its source, and the title and the artist that the page suggests.
let previewDownloads: [(String, String, String, String?, String?)] = [
    ("June Harlow - Low Tide (Official Video) [4K]", "JuneHarlowVEVO", "YouTube", "Low Tide", "June Harlow"),
    ("Paper Moon", "Mira Vale", "Spotify", nil, nil),
    ("Dorian Sage - Saltwater (Live at the Harbour)", "Dorian Sage Music", "YouTube", "Saltwater (Live at the Harbour)", "Dorian Sage"),
    ("Northern Line", "Ola Brennan", "SoundCloud", nil, nil),
]

@MainActor func previewDownloadRows() -> [TagTableModel.Row] {
    previewDownloads.enumerated().map { index, item in
        var tags = TagEdit.Tags()
        tags.title = item.0
        tags.artist = item.1
        tags.editable = true
        return TagTableModel.Row(id: "\(index)", url: URL(fileURLWithPath: "/downloads/\(index).m4a"), tags: tags, source: item.2)
    }
}

/// The downloads that run, above the songs that wait: two albums, one that failed, the song of the link hotkey, a
/// link that waits for it and a song that failed.
@MainActor func previewActiveDownloads() {
    typealias Album = ActiveDownloads.Album
    ActiveDownloads.shared.preview(albums: [Album(id: "a", title: "Top songs", completed: 112, total: 114, progress: 0.98, failed: 2, finished: 110, queued: false,
                                                  running: true, ending: false, failure: nil),
                                            Album(id: "b", title: "Harbour Lights", completed: 3, total: 12, progress: 0.27, failed: 0, finished: 3, queued: false,
                                                  running: true, ending: false, failure: nil),
                                            Album(id: "c", title: "Northern Line Sessions", completed: 9, total: 9, progress: 1, failed: 2, finished: 7, queued: false,
                                                  running: false, ending: false, failure: "2 songs failed")],
                                   song: ActiveDownloads.Song(name: "Paper Lanterns", progress: 0.45),
                                   queued: ["https://www.youtube.com/watch?v=Hx3kq9TzP1c"], failed: [ActiveDownloads.Failed(link: "x", name: "Saltwater")])
}

/// Two plain covers in other colours, for the renders of an album with several covers.
@MainActor enum CoverPlates {
    static func plate(_ index: Int) -> NSImage {
        NSImage(size: NSSize(width: 400, height: 400), flipped: false) { rect in
            (index == 1 ? NSColor(srgbRed: 0.83, green: 0.77, blue: 0.66, alpha: 1) : NSColor(srgbRed: 0.24, green: 0.33, blue: 0.36, alpha: 1)).setFill()
            rect.fill()
            (index == 1 ? NSColor(srgbRed: 0.56, green: 0.30, blue: 0.24, alpha: 1) : NSColor(srgbRed: 0.76, green: 0.72, blue: 0.58, alpha: 1)).setFill()
            NSBezierPath(ovalIn: rect.insetBy(dx: 110, dy: 110).offsetBy(dx: 0, dy: 40)).fill()
            return true
        }
    }
}
