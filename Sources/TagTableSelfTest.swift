import AppKit
import AVFoundation
import Foundation

/// `--tags-ui-selftest`: the tag table's model and the list of waiting downloads, on songs made in a temporary folder.
/// It never reads or writes the app's own list of downloads or its settings.
enum TagTableSelfTest {
    @MainActor static func run() -> Int32 {
        let report = TagEditSelfTest.Report()
        final class Flag: @unchecked Sendable { var done = false }
        let flag = Flag()
        Task { @MainActor in
            let root = FileManager.default.temporaryDirectory.appending(path: "muskey-tags-ui-selftest-\(UUID().uuidString.prefix(8))")
            defer { try? FileManager.default.removeItem(at: root) }
            model(report)
            shelfSheet(report)
            releaseMenu(report)
            inspector(report)
            years(report)
            covers(report)
            suggestedValues(report)
            await cleanup(report)
            do {
                try await files(root, report)
                try await waiting(root, report)
            } catch {
                report.check(false, "self-test stopped: \(error)")
            }
            flag.done = true
        }
        let deadline = Date().addingTimeInterval(240)
        while !flag.done, Date() < deadline { RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.05)) }
        if !flag.done { report.check(false, "self-test didn't finish in 4 minutes") }
        print(report.failures == 0 ? "tag table: every check passed" : "tag table: \(report.failures) checks failed")
        return report.failures
    }

    /// The picker of an album's cover: the pick is a change of two rows and one step of Undo, and it replaces a new image.
    @MainActor private static func covers(_ report: TagEditSelfTest.Report) {
        let rows = (0 ..< 4).map { index in
            var tags = tags("Song \(index)", "Ada Vale", track: index + 1)
            tags.editable = true
            tags.format = "m4a"
            tags.albumCover = index == 0 ? true : nil
            return TagTableModel.Row(id: "\(index)", url: URL(fileURLWithPath: "/music/\(index).m4a"), tags: tags)
        }
        let table = TagTableModel(mode: .album, rows: rows)
        report.check(table.albumCover == nil, "covers: nothing to pick before the covers are read")
        table.covers = [TagTableModel.AlbumCover(id: "0", rows: ["0", "3"], image: NSImage()), TagTableModel.AlbumCover(id: "1", rows: ["1", "2"], image: NSImage())]
        report.check(table.albumCover?.id == "0" && !table.rows.contains { $0.changed }, "covers: the marked song's cover is the album's")
        table.pickCover(table.covers[1])
        report.check(table.albumCover?.id == "1" && table.change(of: 0).albumCover == false && table.change(of: 1).albumCover == true
            && table.change(of: 2).albumCover == nil, "covers: a pick moves the mark")
        table.undo()
        report.check(table.albumCover?.id == "0" && !table.rows.contains { $0.changed }, "covers: undo takes the pick back in one step")

        // Singles as a whole: its mark is another one, and a new image leaves the covers of its songs alone.
        let picture = NSImage(size: NSSize(width: 40, height: 40), flipped: false) { rect in
            NSColor.brown.setFill()
            rect.fill()
            return true
        }.tiffRepresentation ?? Data()
        let shelf = TagTableModel(mode: .songs, rows: rows)
        shelf.from = .singles
        report.check(!shelf.rows.contains { $0.albumCover || $0.changed }, "covers: a shelf doesn't show a song that was picked for its album")
        shelf.setCover(picture)
        report.check(shelf.cover == nil && shelf.hasPicture && shelf.change(of: 0).shelfCover == true && shelf.change(of: 0).albumPicture?.isEmpty == false
            && shelf.change(of: 0).cover == nil && shelf.change(of: 1).isEmpty, "covers: a new image for a shelf goes into one song, beside its cover")
        shelf.covers = table.covers
        shelf.pickCover(shelf.covers[1])
        report.check(!shelf.hasPicture && shelf.change(of: 0).isEmpty && shelf.change(of: 1).shelfCover == true && shelf.change(of: 1).albumPicture == nil,
                     "covers: a song's cover takes the place of the new image")
    }

    private static func tags(_ title: String, _ artist: String, track: Int?) -> TagEdit.Tags {
        var tags = TagEdit.Tags()
        tags.title = title
        tags.artist = artist
        tags.album = "Harbour"
        tags.albumArtist = "June Harlow"
        tags.track = track
        tags.year = "2014"
        tags.format = "m4a"
        tags.editable = true
        return tags
    }

    @MainActor private static func sample(_ mode: TagTableModel.Mode = .album) -> TagTableModel {
        let rows = [("Slow Signal", "June Harlow", 1), ("Low Tide", "June Harlow", 2), ("Paper Moon", "Mira Vale", 3), ("Lighthouse", "Dorian Sage", 4)]
            .map { TagTableModel.Row(id: $0.0, url: URL(fileURLWithPath: "/music/\($0.0).m4a"), tags: tags($0.0, $0.1, track: $0.2)) }
        return TagTableModel(mode: mode, rows: rows)
    }

    // MARK: Cleanup

    /// A cleanup keeps each value that it replaced, which the cell shows and its arrow puts back, and a cleanup that
    /// changes nothing keeps nothing. Self-tests run without the language model, so the rules clean up the title.
    @MainActor private static func cleanup(_ report: TagEditSelfTest.Report) async {
        let model = sample(.album)
        let messy = TagCell(row: 0, field: .title)
        let tidy = TagCell(row: 1, field: .title)
        let video = "June Harlow - Slow Signal (Official Video)"
        model.set(video, cells: [messy])
        await model.clean([.title], rows: [0, 1])
        report.check(model.value(messy) == "Slow Signal", "a cleanup tidies a video's title (\(model.value(messy)))")
        report.check(model.cleanedOriginal(messy) == video, "a cleaned cell keeps the title from before the cleanup")
        report.check(model.cleanedOriginal(tidy) == nil, "a title that the cleanup left alone keeps no original")
        report.check(model.cleanedOriginal(TagCell(row: nil, field: .title)) == video, "the album's field shows the one original of its rows")
        model.set("Slow Signal (Live)", cells: [messy])
        report.check(model.cleanedOriginal(messy) == video, "the original stays while the cell is edited")
        model.restoreCleaned([messy])
        report.check(model.value(messy) == video && model.cleanedOriginal(messy) == nil, "the arrow puts the original back (\(model.value(messy)))")
        model.undo()
        report.check(model.value(messy) == "Slow Signal (Live)" && model.cleanedOriginal(messy) == video, "⌘Z takes back the restore")
        model.undo()
        model.undo()
        report.check(model.value(messy) == video && model.cleanedOriginal(messy) == nil, "⌘Z takes back the cleanup with its original")
    }

    // MARK: The inspector

    /// ⌘I's inspector: the arrows step through fields that stand in a column, and Use of a suggestion fills them in as
    /// one step of ⌘Z.
    @MainActor private static func inspector(_ report: TagEditSelfTest.Report) {
        let fields = TagEditorApp.inspectorFields
        let row = TagTableModel.Row(id: "one", url: URL(fileURLWithPath: "/music/one.m4a"), tags: tags("Ada Vale - Glass Harbour", "AdaValeVEVO", track: nil))
        let one = TagTableModel(mode: .songs, rows: [row], columns: fields)
        one.stacked = true
        report.check(one.active == TagCell(row: 0, field: .title), "inspector: one song starts on its title")
        one.move(0, 1)
        one.move(0, 1)
        report.check(one.active == TagCell(row: 0, field: .artist), "inspector: ↓ steps down the fields of one song")
        one.move(1, 0)
        report.check(one.active == TagCell(row: 0, field: .artist), "inspector: → leaves the field alone")
        for _ in 0 ..< 5 { one.move(0, -1) }
        report.check(one.active == TagCell(row: 0, field: .title), "inspector: ↑ stops at the first field")
        one.next()
        report.check(one.active == TagCell(row: 0, field: .track), "inspector: ⇥ goes to the next field")

        let suggestion = TagEdit.Change(title: "Glass Harbour", artist: "Ada Vale", album: "Lantern Days", track: 4)
        report.check(one.offers(suggestion), "inspector: a suggestion with other values is offered")
        one.accept(suggestion)
        report.check(one.rows[0].value(.title) == "Glass Harbour" && one.rows[0].value(.artist) == "Ada Vale" && one.rows[0].value(.album) == "Lantern Days"
            && one.rows[0].value(.track) == "4" && one.rows[0].value(.year) == "2014", "inspector: Use fills in the suggested fields and keeps the others")
        report.check(!one.offers(suggestion), "inspector: a suggestion that was used offers nothing more")
        one.undo()
        report.check(one.rows[0].value(.title) == "Ada Vale - Glass Harbour" && one.rows[0].value(.artist) == "AdaValeVEVO" && one.edits().isEmpty,
                     "inspector: one ⌘Z takes back the whole suggestion")

        let album = sample()
        album.stacked = true
        album.click(TagCell(row: nil, field: .album))
        album.move(0, 1)
        report.check(album.active == TagCell(row: nil, field: .year), "inspector: ↓ steps down the album's fields")
        album.move(0, 1)
        report.check(album.active == TagCell(row: 0, field: .title), "inspector: ↓ from the last album field goes to the first song's title")
        album.move(0, -1)
        report.check(album.active == TagCell(row: nil, field: .year), "inspector: ↑ from the first song goes to the last album field")
        album.click(TagCell(row: 1, field: .artist))
        album.move(0, 1)
        report.check(album.active == TagCell(row: 2, field: .artist), "inspector: the songs' table keeps its arrows")
        album.accept(TagEdit.Change(title: "Not for an album", album: "Harbour (Deluxe)", year: "2015"))
        report.check(album.rows.allSatisfy { $0.value(.album) == "Harbour (Deluxe)" && $0.value(.year) == "2015" } && album.rows[0].value(.title) == "Slow Signal",
                     "inspector: Use on an album fills in only the album's fields, in every song")
        album.undo()
        report.check(album.rows.allSatisfy { $0.value(.album) == "Harbour" && $0.value(.year) == "2014" }, "inspector: one ⌘Z takes back the album's suggestion")

        // Noiseblend's cover arrives after Use and joins its step, unless something changed in between.
        let picture = TagEditSelfTest.picture(width: 64, height: 64, png: true)
        let step = album.accept(TagEdit.Change(album: "Harbour (Deluxe)"))
        report.check(album.setCover(picture, joining: step) && album.cover != nil, "inspector: the suggestion's cover is set")
        album.undo()
        report.check(album.cover == nil && album.rows.allSatisfy { $0.value(.album) == "Harbour" } && !album.canUndo,
                     "inspector: one ⌘Z takes back the suggestion's fields and its cover")
        let late = album.accept(TagEdit.Change(album: "Harbour (Deluxe)"))
        album.click(TagCell(row: 0, field: .title))
        album.paste("Slow Signal (Live)")
        _ = album.setCover(picture, joining: late)
        album.undo()
        report.check(album.cover == nil && album.rows[0].value(.title) == "Slow Signal (Live)", "inspector: a cover that arrives after another change is a step of its own")
        report.check(album.accept(TagEdit.Change(album: "Harbour (Deluxe)")) == nil, "inspector: Use that changes nothing makes no step")
    }

    // MARK: Years

    /// A date tag shows its year and saves nothing until another year is picked. A year is picked from a menu and never
    /// typed, goes into every selected year cell as one step of ⌘Z, and keeps only its four digits when pasted.
    @MainActor private static func years(_ report: TagEditSelfTest.Report) {
        let year = { (row: Int) in TagCell(row: row, field: .year) }
        var dated = tags("Slow Signal", "June Harlow", track: 1)
        dated.year = "2019-03-01"
        dated.genre = "Folk"
        let one = TagTableModel(mode: .songs, rows: [TagTableModel.Row(id: "a", url: URL(fileURLWithPath: "/music/a.m4a"), tags: dated)])
        report.check(one.value(year(0)) == "2019" && !one.changed(year(0)) && one.edits().isEmpty, "years: a whole date shows its year and leaves no change")
        one.click(year(0))
        one.pickYear("2019", at: year(0))
        report.check(one.edits().isEmpty && !one.canUndo, "years: picking the year that the date holds writes nothing")
        one.beginEdit()
        report.check(one.editing == nil && one.yearMenu == year(0), "years: Return opens the menu of years, never a text field")
        one.click(year(0))
        one.type("2")
        report.check(one.editing == nil && one.yearMenu == year(0), "years: a typed key opens the menu of years")
        one.closedYearMenu()
        let (menu, positioned) = TagYearMenu.menu(one, cell: year(0))
        let years = TagEdit.pickableYears(with: "2019")
        report.check(menu.items.first?.title == "None" && menu.items.count == years.count + 2 && menu.items[2].title == years[0]
            && menu.items.filter { $0.state == .on }.map(\.title) == ["2019"] && positioned.title == "2019",
            "years: the menu lists None and the years, with a checkmark on the cell's year, which opens over the cell")
        (menu.items.first { $0.title == "2021" } as? TagMenuItem)?.run()
        report.check(one.value(year(0)) == "2021" && one.edits().first?.change.year == "2021" && one.edits().first?.change.genre == nil,
                     "years: a picked year is written as four digits, and the file's genre stays as it is")

        let m = sample(.songs)
        m.set("2016", cells: [year(1)])
        m.drag(from: year(0), to: year(2))
        report.check(m.year(at: year(0)) == nil && TagYearMenu.menu(m, cell: year(0)).0.items.allSatisfy { $0.state == .off },
                     "years: no checkmark while the selected years differ")
        m.pickYear("2021", at: year(1))
        report.check((0 ... 2).allSatisfy { m.rows[$0].value(.year) == "2021" } && m.rows[3].value(.year) == "2014" && m.year(at: year(0)) == "2021",
                     "years: a picked year goes into every selected year cell")
        m.undo()
        report.check(m.rows.map { $0.value(.year) } == ["2014", "2016", "2014", "2014"], "years: one ⌘Z takes back the picked year in every cell")
        m.pickYear("2014", at: year(0))
        report.check((0 ... 2).allSatisfy { m.rows[$0].value(.year) == "2014" },
                     "years: the year that the clicked cell holds still goes into the other selected cells")
        m.pickYear("", at: year(0))
        report.check((0 ... 2).allSatisfy { m.rows[$0].value(.year).isEmpty } && m.edits().first?.change.year == "", "years: None removes the year")

        let pasted = sample(.songs)
        pasted.click(year(0))
        pasted.paste("abc")
        report.check(pasted.rows[0].value(.year) == "2014" && !pasted.canUndo, "years: a paste without a year in it is refused")
        pasted.paste("2019-03-01")
        report.check(pasted.rows[0].value(.year) == "2019" && pasted.edits().first?.change.year == "2019", "years: a pasted date keeps only its year")
        pasted.type("1")
        report.check(pasted.editing == nil, "years: typing never opens a text field in a year cell")

        let album = sample()
        album.set("2016", cells: [year(1)])
        let albumYear = TagCell(row: nil, field: .year)
        report.check(album.mixed(albumYear) && album.year(at: albumYear) == nil, "years: the album's Year shows Mixed for songs that differ")
        album.pickYear("2020", at: albumYear)
        report.check(album.rows.allSatisfy { $0.value(.year) == "2020" }, "years: a year picked in the album's Year goes into every song")
    }

    // MARK: Suggested values

    /// The suggested values of a field: listed once each in the order of Noiseblend, the web page and the file name,
    /// with Use in an empty field, and the tag icon on a field that holds another value.
    @MainActor private static func suggestedValues(_ report: TagEditSelfTest.Report) {
        var song = tags("Ada Vale - Glass Harbour", "AdaValeVEVO", track: nil)
        song.year = nil
        song.album = nil
        let table = TagTableModel(mode: .songs, rows: [TagTableModel.Row(id: "one", url: URL(fileURLWithPath: "/music/one.m4a"), tags: song)],
                                  columns: TagEditorApp.inspectorFields)
        table.stacked = true
        let sheet = TagSheetModel(table: table, title: "Glass Harbour")
        // In the order that TagEditorApp gives them, the file name first.
        sheet.suggestions = [
            TagSuggest.Suggestion(source: .fileName, change: TagEdit.Change(title: "Glass Harbour", artist: "Ada Vale")),
            TagSuggest.Suggestion(source: .page, change: TagEdit.Change(title: "Glass Harbour (Live)", artist: "Ada Vale", year: "2023-05-04")),
            TagSuggest.Suggestion(source: .noiseblend, change: TagEdit.Change(title: "Glass Harbour (Live at the Roundhouse)", artist: "Ada Vale",
                                                                             album: "Lantern Days", year: "2019")),
        ]
        let cell = { (field: TagField) in TagCell(row: 0, field: field) }
        let titles = sheet.alternatives(cell(.title))
        report.check(titles.map(\.text) == ["Glass Harbour (Live at the Roundhouse)", "Glass Harbour (Live)", "Glass Harbour"]
            && titles.map(\.sourceNames) == ["Noiseblend", "Web page", "File name"],
            "suggested values: three sources are listed in the order Noiseblend, web page, file name")
        let artists = sheet.alternatives(cell(.artist))
        report.check(artists.map(\.text) == ["Ada Vale"] && artists.first?.sourceNames == "Noiseblend · Web page · File name",
                     "suggested values: sources that agree share one item")
        report.check(sheet.alternatives(cell(.year)).map(\.text) == ["2019", "2023"], "suggested values: a suggested date offers its year")
        report.check(sheet.offer(cell(.title)) == .others && sheet.offer(cell(.artist)) == .others, "suggested values: a field that holds another value shows the tag icon")
        report.check(sheet.offer(cell(.year)) == .use(TagSuggest.Alternative(text: "2019", sources: [.noiseblend]), more: true),
                     "suggested values: an empty field with two values shows the surest with the split pill")
        report.check(sheet.offer(cell(.album)) == .use(TagSuggest.Alternative(text: "Lantern Days", sources: [.noiseblend]), more: false),
                     "suggested values: an empty field with one value shows Use alone")

        let menu = TagSheetView.suggestionsMenu(sheet: sheet, table: table, cell: cell(.title))
        report.check(menu.items.map(\.title) == titles.map(\.text) && menu.items.map(\.subtitle) == ["Noiseblend", "Web page", "File name"]
            && menu.items.allSatisfy { $0.state == .off }, "suggested values: the menu lists each value with its sources")
        (menu.items[1] as? TagMenuItem)?.run()
        report.check(table.value(cell(.title)) == "Glass Harbour (Live)" && table.changed(cell(.title)), "suggested values: a pick from the menu fills the field")
        report.check(TagSheetView.suggestionsMenu(sheet: sheet, table: table, cell: cell(.title)).items.map { $0.state == .on } == [false, true, false],
                     "suggested values: the menu has a checkmark on the value that the field holds")
        table.set("Ada Vale", cells: [cell(.artist)])
        report.check(sheet.offer(cell(.artist)) == .none, "suggested values: a field that holds the only suggested value offers nothing")
        table.click(cell(.title))
        table.beginEdit()
        report.check(sheet.offer(cell(.title)) == .none, "suggested values: a field being typed into offers nothing")
        table.cancelEdit()
    }

    // MARK: The sheet of a shelf

    /// The songs of Singles, which sit there because each is alone in its album: the Singles pill shows them on it, and
    /// taking them off gives them the Album mark and keeps their album tags.
    @MainActor private static func shelfSheet(_ report: TagEditSelfTest.Report) {
        let rows = [("Paper Kite", "Paper Kite"), ("Salt Road", "Salt Road")].map { title, album in
            var tags = tags(title, "June Harlow", track: nil)
            tags.album = album
            return TagTableModel.Row(id: title, url: URL(fileURLWithPath: "/music/\(title).m4a"), tags: tags)
        }
        let m = TagTableModel(mode: .songs, rows: rows)
        m.click(TagCell(row: 0, field: .album))
        m.click(TagCell(row: 1, field: .album), shift: true)
        report.check(!m.onShelf(.singles), "shelf sheet: without the shelf, no album tag names Singles")
        m.from = .singles
        report.check(m.onShelf(.singles) && !m.onShelf(.live), "shelf sheet: the songs of Singles show on Singles")
        m.toggleShelf(.singles)
        report.check(m.rows.map(\.shelf) == [.album, .album] && m.rows.map { $0.value(.album) } == ["Paper Kite", "Salt Road"],
                     "shelf sheet: taking them off marks them Album and keeps their albums")
        report.check(!m.onShelf(.singles), "shelf sheet: off Singles after the pill")
        m.undo()
        report.check(m.onShelf(.singles) && m.rows.allSatisfy { $0.shelf == nil }, "shelf sheet: ⌘Z puts them back")
        m.toggleShelf(.live)
        report.check(m.onShelf(.live) && m.rows.allSatisfy { $0.value(.album) == "Live" }, "shelf sheet: Live moves them to Live")
    }

    // MARK: The Release menu

    /// The menu at the end of the Album field: it names where the library shows the songs, and a pick writes what the
    /// Singles, Live and Release pills wrote.
    @MainActor private static func releaseMenu(_ report: TagEditSelfTest.Report) {
        let album = sample()
        report.check(album.offersRelease && album.release == .album && !album.releaseOfOne, "release menu: an album's songs show as Album")
        album.pickRelease(.single)
        report.check(album.rows.allSatisfy { $0.value(.album) == "Singles" } && album.release == .single
            && TagReleaseMenu.title(.single, one: album.releaseOfOne) == "Singles", "release menu: Singles names the album of every song")
        album.pickRelease(.album)
        report.check(album.rows.allSatisfy { $0.value(.album) == "Harbour" } && album.release == .album, "release menu: Album gives the songs their album back")
        album.undo()
        report.check(album.rows.allSatisfy { $0.value(.album) == "Singles" }, "release menu: one ⌘Z takes back Album")
        album.pickRelease(.live)
        report.check(album.rows.allSatisfy { $0.value(.album) == "Live" } && album.release == .live, "release menu: Live names the album of every song")

        // Songs that differ show Mixed.
        var single = tags("Paper Kite", "June Harlow", track: nil)
        single.album = "Singles"
        let mixed = TagTableModel(mode: .songs, rows: [
            TagTableModel.Row(id: "a", url: URL(fileURLWithPath: "/music/a.m4a"), tags: single),
            TagTableModel.Row(id: "b", url: URL(fileURLWithPath: "/music/b.m4a"), tags: tags("Low Tide", "June Harlow", track: 2)),
        ])
        mixed.click(TagCell(row: 0, field: .album))
        mixed.click(TagCell(row: 1, field: .album), shift: true)
        report.check(mixed.release == nil, "release menu: Singles beside an album shows Mixed")

        // A file named Singles has no album to go back to, so Album opens the field for a name and the menu keeps Singles.
        let named = TagTableModel(mode: .songs, rows: [TagTableModel.Row(id: "a", url: URL(fileURLWithPath: "/music/a.m4a"), tags: single)],
                                  columns: [.title, .artist, .album])
        named.stacked = true
        named.click(TagCell(row: 0, field: .album))
        report.check(named.release == .single && named.releaseOfOne, "release menu: a song named Singles shows as Single")
        let opened = named.pickRelease(.album)
        report.check(opened && named.editing == TagCell(row: 0, field: .album) && named.rows[0].value(.album).isEmpty && named.release == .single,
                     "release menu: Album without an album name opens the Album field and keeps Single")
        named.endEditing()

        // A song without an album shows on Singles, as the library groups it.
        var loose = tags("Glass Harbour (Live at Leeds)", "June Harlow", track: nil)
        loose.album = nil
        let empty = TagTableModel(mode: .songs, rows: [TagTableModel.Row(id: "a", url: URL(fileURLWithPath: "/music/a.m4a"), tags: loose)])
        empty.click(TagCell(row: 0, field: .album))
        report.check(empty.release == .live, "release menu: a live song without an album shows as Live")

        // The only song of an album takes the marks.
        let alone = TagTableModel(mode: .album, rows: [TagTableModel.Row(id: "a", url: URL(fileURLWithPath: "/music/a.m4a"), tags: tags("Paper Kite", "June Harlow", track: 1))])
        report.check(alone.release == .single, "release menu: an album's only song shows as Single")
        alone.pickRelease(.album)
        report.check(alone.rows[0].shelf == .album && alone.release == .album && alone.rows[0].value(.album) == "Harbour",
                     "release menu: Album marks the only song and keeps its album")
        alone.pickRelease(.live)
        report.check(alone.rows[0].shelf == .live && alone.release == .live, "release menu: Live marks the only song")
    }

    // MARK: The model

    @MainActor private static func model(_ report: TagEditSelfTest.Report) {
        let title = { (row: Int) in TagCell(row: row, field: .title) }
        let artist = { (row: Int) in TagCell(row: row, field: .artist) }

        // Selection
        var m = sample()
        report.check(m.active == title(0) && m.selection == [title(0)], "selection: starts on the first title")
        m.click(artist(1))
        m.click(title(3), shift: true)
        report.check(m.selection == Set([title(1), title(2), title(3), artist(1), artist(2), artist(3)]), "selection: shift-click selects the block")
        m.click(artist(0), command: true)
        report.check(m.selection.count == 7 && m.active == artist(0), "selection: ⌘-click adds a cell")
        m.click(artist(0), command: true)
        report.check(m.selection.count == 6 && !m.selection.contains(artist(0)), "selection: ⌘-click takes it away again")
        m.drag(from: title(0), to: artist(2))
        report.check(m.selection == Set([title(0), title(1), title(2), artist(0), artist(1), artist(2)]), "selection: a drag across cells selects the block")
        m.click(title(1))
        m.move(1, 0)
        m.move(0, 1, extend: true)
        report.check(m.active == artist(2) && m.selection == Set([artist(1), artist(2)]), "selection: arrows move, shift-arrows grow the block")
        m.click(title(0))
        m.move(0, -1)
        report.check(m.active?.row == nil, "selection: ↑ from the first row goes to the album's fields")
        m.move(0, 1)
        report.check(m.active?.row == 0, "selection: ↓ from the album's fields goes back to the rows")

        // Typing once for all of a column
        m = sample()
        m.drag(from: artist(0), to: artist(2))
        m.type("O")
        report.check(m.editing == artist(2) && m.draft == "O", "typing: a key starts an edit that replaces the cell")
        m.commit("Ola Brennan")
        report.check((0 ... 2).allSatisfy { m.rows[$0].value(.artist) == "Ola Brennan" } && m.rows[3].value(.artist) == "Dorian Sage",
                     "typing: the text goes into every selected cell of the column")
        report.check(m.changed(artist(0)) && m.changed(artist(1)) && m.changed(artist(2)) && !m.changed(artist(3)) && !m.changed(title(0)),
                     "tint: the changed cells show as changed, the others don't")
        report.check(m.edits().count == 3 && m.edits().allSatisfy { $0.change.artist == "Ola Brennan" && $0.change.title == nil },
                     "save: one edit for each changed song, with only the changed field")
        m.click(title(0))
        m.type("7")
        m.cancelEdit()
        report.check(m.rows[0].value(.title) == "Slow Signal", "typing: escape keeps the cell's text")
        m.click(TagCell(row: 0, field: .track))
        m.type("x")
        report.check(m.editing == nil, "typing: a letter doesn't start an edit of the track number")
        m.undo()
        report.check(m.rows[0].value(.artist) == "June Harlow" && m.edits().isEmpty, "undo: ⌘Z takes the typed text back")
        let unchanged = TagSheetModel(table: m, title: "Harbour")
        report.check(unchanged.canSave && unchanged.saveTitle == "Save", "save: Save works without edits, and closes the sheet then")
        let adding = TagSheetModel(table: m, title: "Harbour", kind: .adding("test"))
        report.check(!adding.canSave, "save: an album that downloads saves once its add ended")
        adding.ready = true
        report.check(adding.canSave, "save: an album whose add ended saves without edits")
        var known = TagEdit.Tags()
        known.title = "Low Tide"
        known.album = "Harbour"
        let skipped = TagTableModel(mode: .album, rows: [TagTableModel.Row(id: "job-0", url: nil, tags: known, download: .queued)])
        skipped.setDownload("job-0", .skipped)
        skipped.set("Harbour (Deluxe)", cells: [TagCell(row: nil, field: .album)])
        report.check(!skipped.editable(TagCell(row: 0, field: .title)) && !skipped.hasChanges,
                     "save: a song that the library has already can't be typed into, so Save loses nothing")

        // The album's fields
        m = sample()
        report.check(m.albumValue(.album) == "Harbour" && !m.mixed(TagCell(row: nil, field: .album)), "album fields: a value that every song shares")
        m.set("Open Water", cells: [TagCell(row: nil, field: .album)])
        report.check(m.rows.allSatisfy { $0.value(.album) == "Open Water" } && m.edits().count == 4, "album fields: typed once, written into every song")
        m.set("Low Tide (Live)", cells: [title(1)])
        m.set("Night Garden", cells: [TagCell(row: 2, field: .album)])
        report.check(m.mixed(TagCell(row: nil, field: .album)), "album fields: different albums show as mixed")

        // Copy and paste
        m = sample()
        m.drag(from: artist(0), to: artist(1))
        let copied = m.copy()
        report.check(copied == "June Harlow\nJune Harlow", "copy: a column of cells, one per line")
        m.drag(from: artist(2), to: artist(3))
        let swapped = m.copy()
        m.drag(from: title(2), to: title(3))
        m.paste(swapped)
        report.check(m.rows[2].value(.title) == "Mira Vale" && m.rows[3].value(.title) == "Dorian Sage", "paste: values of one column into another column")
        m.undo()
        m.drag(from: title(0), to: artist(1))
        let block = m.copy()
        report.check(block == "Slow Signal\tJune Harlow\nLow Tide\tJune Harlow", "copy: a block as rows with tabs")
        m.click(title(2))
        m.paste(block)
        report.check(m.rows[2].value(.title) == "Slow Signal" && m.rows[3].value(.artist) == "June Harlow" && m.rows[3].value(.title) == "Low Tide",
                     "paste: a block from the cell selected alone")
        m.click(artist(0))
        m.click(title(3), command: true)
        m.click(TagCell(row: 1, field: .track), command: true)
        m.paste("Sea")
        report.check(m.rows[0].value(.artist) == "Sea" && m.rows[3].value(.title) == "Sea" && m.rows[1].value(.track) == "2",
                     "paste: one value into many cells, and a word never into a track number")
        m.click(TagCell(row: 0, field: .track))
        m.paste("12")
        report.check(m.rows[0].value(.track) == "12", "paste: a number into a track number")

        // Order
        m = sample()
        m.moveRows([2], to: 0)
        report.check(m.rows.map(\.id) == ["Paper Moon", "Slow Signal", "Low Tide", "Lighthouse"], "order: a dragged row goes to its new place")
        report.check(m.rows.map { $0.value(.track) } == ["1", "2", "3", "4"] && m.reordered, "order: the rows are numbered 1 to 4 by themselves")
        let ordered = m.edits()
        report.check(ordered.count == 4 && ordered.allSatisfy { $0.change.trackCount == 4 } && ordered[0].change.track == 1 && ordered[0].url.lastPathComponent == "Paper Moon.m4a",
                     "order: the save numbers every song with the count")
        m.moveRows([0, 1], to: 4)
        report.check(m.rows.map(\.id) == ["Low Tide", "Lighthouse", "Paper Moon", "Slow Signal"], "order: two rows dragged together to the end")
        m.undo()
        m.undo()
        report.check(m.rows.map(\.id) == ["Slow Signal", "Low Tide", "Paper Moon", "Lighthouse"] && !m.reordered, "order: ⌘Z puts the old order back")
        let songs = sample(.songs)
        songs.moveRows([2], to: 0)
        report.check(songs.rows.first?.id == "Slow Signal", "order: songs of several albums keep their order")

        // Suggestions and ⇥
        m = sample(.downloads)
        var change = TagEdit.Change()
        change.title = "Babylon"
        change.artist = "Bosquito"
        m.suggest([TagSuggest.Suggestion(source: .page, change: change)], for: "Slow Signal")
        report.check(m.suggestion(title(0)) == "Babylon" && m.suggestion(artist(0)) == "Bosquito", "suggestions: dimmed values for the row")
        m.next()
        report.check(m.rows[0].value(.title) == "Babylon" && m.active == artist(0), "suggestions: ⇥ takes the suggestion and moves to the next cell")
        m.next(-1)
        report.check(m.active == title(0), "keys: ⇧⇥ goes back a cell")

        // Saving
        m = sample()
        m.set("Ola Brennan", cells: [artist(0)])
        let done = TagEdit.Done(from: URL(fileURLWithPath: "/music/Slow Signal.m4a"), to: URL(fileURLWithPath: "/music/Ola Brennan/Harbour/01 Slow Signal.m4a"),
                                before: m.rows[0].original, after: { var t = m.rows[0].original; t.artist = "Ola Brennan"; return t }(), oldSize: 0,
                                oldModified: Date(), oldHash: nil, newHash: nil, undo: false)
        m.saved(TagEdit.Result(done: [done], failed: [TagEdit.Failed(url: URL(fileURLWithPath: "/music/Low Tide.m4a"), failure: .format("FLAC"))]))
        report.check(m.rows[0].url?.lastPathComponent == "01 Slow Signal.m4a" && !m.changed(artist(0)), "save: the row takes the moved file and loses its tint")
        report.check(m.rows[1].failure == "FLAC tags can't be edited", "save: a song that wasn't written shows why")
    }

    // MARK: Files

    /// A save of the table's edits writes the files, as ⌘↩ does.
    @MainActor private static func files(_ folder: URL, _ report: TagEditSelfTest.Report) async throws {
        let fm = FileManager.default
        let root = folder.appending(path: "Music")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        let plain = folder.appending(path: "plain.m4a")
        try TagEditSelfTest.makeSong(plain, format: kAudioFormatMPEG4AAC, seconds: 1)
        var urls: [URL] = []
        for (index, title) in ["Slow Signal", "Low Tide", "Paper Moon"].enumerated() {
            let url = root.appending(path: "June Harlow/Harbour/0\(index + 1) \(title).m4a")
            try await TagEditSelfTest.tag(plain, into: url, title: title, artist: "June Harlow", album: "Harbour", track: index + 1, count: 3)
            urls.append(url)
        }
        let realRoot = TagEdit.resolved(root)
        TagEdit.host = TagEdit.Host(roots: { [realRoot] })
        var songs: [(url: URL, tags: TagEdit.Tags)] = []
        for url in urls { songs.append((url, try await TagEdit.read(url))) }
        let m = TagTableModel(mode: .album, rows: TagTableModel.rows(songs.reversed(), mode: .album))
        report.check(m.rows.map { $0.value(.track) } == ["1", "2", "3"], "files: an album's rows in the order of their numbers")
        m.set("2015", cells: [TagCell(row: nil, field: .year)])
        m.moveRows([2], to: 0)
        let result = await TagEdit.apply(m.edits())
        m.saved(result)
        report.check(result.failed.isEmpty && result.done.count == 3, "files: ⌘↩ writes every song")
        guard let paperURL = m.rows[0].url, let paper = try? await TagEdit.read(paperURL) else {
            let moves = result.done.map { "\($0.from.lastPathComponent) → \($0.to.path)" }.joined(separator: ", ")
            report.check(false, "files: the first row has no file at \(m.rows[0].url?.path ?? "nil") after \(moves)")
            return
        }
        report.check(paper.title == "Paper Moon" && paper.track == 1 && paper.trackCount == 3 && paper.year == "2015", "files: the new order and the year are in the file")
        report.check(m.rows[0].url?.lastPathComponent == "01 Paper Moon.m4a" && !m.hasChanges, "files: the rows follow the moved files and lose their tint")
    }

    // MARK: Waiting downloads

    @MainActor private static func waiting(_ folder: URL, _ report: TagEditSelfTest.Report) async throws {
        let fm = FileManager.default
        let staging = folder.appending(path: "Waiting")
        let library = folder.appending(path: "Library")
        try fm.createDirectory(at: library, withIntermediateDirectories: true)
        TagEdit.host = TagEdit.Host(roots: { [TagEdit.resolved(library)] })
        let plain = folder.appending(path: "plain.m4a")
        try TagEditSelfTest.makeSong(plain, format: kAudioFormatMPEG4AAC, seconds: 1)

        let store = WaitingDownloads(folder: staging)
        store.trash = { try FileManager.default.removeItem(at: $0) }
        store.load()
        let file = store.newSongFolder().appending(path: "June Harlow - Low Tide (Official Video).m4a")
        try await TagEditSelfTest.tag(plain, into: file, title: "Low Tide (Official Video)", artist: "JuneHarlowVEVO", album: "", track: 0, count: 0)
        let song = store.add(file, link: "https://www.youtube.com/watch?v=lowtide", site: "YouTube", pageTitle: "June Harlow - Low Tide (Official Video)",
                             channel: "JuneHarlowVEVO")
        report.check(song != nil && store.songs.count == 1 && store.holds(file), "waiting: a download waits in its own folder")
        store.setTyped(song!.id, [.title: "Low Tide", .artist: "June Harlow"])
        let other = store.newSongFolder().appending(path: "Mira Vale - Paper Moon.m4a")
        try await TagEditSelfTest.tag(plain, into: other, title: "Paper Moon", artist: "Mira Vale", album: "", track: 0, count: 0)
        store.add(other, link: "https://www.youtube.com/watch?v=paper", site: "YouTube", pageTitle: nil, channel: nil)

        let relaunched = WaitingDownloads(folder: staging)
        relaunched.load()
        let back = relaunched.song(song!.id)
        report.check(relaunched.songs.count == 2 && back?.typedFields[.title] == "Low Tide" && back?.page?.title == "June Harlow - Low Tide (Official Video)",
                     "waiting: the list and the typed values survive a relaunch")
        report.check(relaunched.song(link: "https://www.youtube.com/watch?v=lowtide")?.id == song!.id, "waiting: the same link finds the song that waits")

        var moved: [(URL, URL)] = []
        relaunched.onMoved = { moved.append(($0, $1)) }
        let kept = await relaunched.keep([song!.id], into: library)
        let target = library.appending(path: "June Harlow - Low Tide.m4a")
        report.check(kept.kept.count == 1 && fm.fileExists(atPath: target.path) && !fm.fileExists(atPath: file.path), "keep: the song moves into the library by its new name")
        let keptTags = try await TagEdit.read(target)
        report.check(keptTags.title == "Low Tide" && keptTags.artist == "June Harlow" && keptTags.encoder?.hasPrefix("Muskey") != false,
                     "keep: the typed tags are in the file")
        report.check(moved.count == 1 && relaunched.songs.map(\.id) != [song!.id] && relaunched.songs.count == 1, "keep: the song leaves the list")
        report.check(!fm.fileExists(atPath: file.deletingLastPathComponent().path), "keep: the song's empty folder goes")
        // ⌘Z right after Keep takes the typed tags back in the library, never at the place in Downloads that the song left.
        let undone = await TagEdit.undo()
        report.check(undone?.failed.isEmpty == true && undone?.done.first.map { TagTableModel.same($0.to, target) } == true
            && fm.fileExists(atPath: target.path) && !fm.fileExists(atPath: file.path),
            "keep: undo after Keep works on the song in the library, not on its old place in Downloads")
        let undoneTags = try await TagEdit.read(target)
        report.check(undoneTags.title == "Low Tide (Official Video)" && undoneTags.artist == "JuneHarlowVEVO", "keep: undo after Keep puts the old tags back")

        let third = WaitingDownloads(folder: staging)
        third.trash = { try FileManager.default.removeItem(at: $0) }
        third.load()
        report.check(third.songs.count == 1 && third.songs.first?.file.hasSuffix("Paper Moon.m4a") == true, "keep: a relaunch lists only the song that still waits")
        // A song whose tags were written in Downloads and that was removed takes its undo step along.
        var change = TagEdit.Change()
        change.title = "Paper Moon (Edit)"
        let written = await TagEdit.apply([TagEdit.Edit(url: third.url(of: third.songs[0]), change: change)], move: false)
        let steps = await TagEditActor.shared.stepCount
        third.remove([third.songs[0].id])
        var left = steps
        for _ in 0 ..< 40 {
            left = await TagEditActor.shared.stepCount
            if left < steps { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        report.check(written.failed.isEmpty && steps > 0 && left == steps - 1, "remove: the undo step of a removed song goes with it")
        let fourth = WaitingDownloads(folder: staging)
        fourth.load()
        report.check(fourth.songs.isEmpty && !fm.fileExists(atPath: other.path), "remove: the file goes and the list is empty after a relaunch")

        var albumTags = TagEdit.Tags()
        albumTags.title = "Slow Signal"
        albumTags.artist = "June Harlow"
        albumTags.album = "Harbour"
        albumTags.track = 3
        report.check(WaitingDownloads.place(for: albumTags, file: URL(fileURLWithPath: "/x/a.m4a"), inAlbum: true) == "June Harlow/Harbour/03 Slow Signal.m4a",
                     "keep: a song of an album goes into its album's folder")
        report.check(WaitingDownloads.place(for: albumTags, file: URL(fileURLWithPath: "/x/a.m4a"), inAlbum: false) == "June Harlow - Slow Signal.m4a",
                     "keep: a song alone goes to the top as Artist - Title")
    }
}
