import AppKit
import Foundation
import os

private let log = Logger(subsystem: LOG_SUBSYSTEM, category: "Tags")

/// What the app does for the tag editor's screens: reads the songs for the tag sheet, sets the cover dropped on a
/// sleeve, carries a kept download's place in the player, Recents and caches along, and shows the songs of an album
/// that downloads from the Mac in the tag sheet.
@MainActor enum TagEditorApp {
    // MARK: The tag sheet

    /// The sheet for the songs of an album, by their order, or for songs of any album, like those of Singles or Live,
    /// which a save never numbers.
    static func sheet(for urls: [URL], title: String, album: Bool, shelf: AlbumShelf? = nil) async -> TagSheetModel {
        var songs: [(url: URL, tags: TagEdit.Tags)] = []
        for url in urls {
            var tags = (try? await TagEdit.read(url)) ?? TagEdit.Tags()
            if (try? url.checkResourceIsReachable()) != true { tags.editable = false }
            songs.append((url, tags))
        }
        let mode: TagTableModel.Mode = album && urls.count > 1 ? .album : .songs
        // One song shows every field in the sheet's inspector, and an album its shared fields there.
        let one = mode == .songs && urls.count == 1
        let table = TagTableModel(mode: mode, rows: TagTableModel.rows(songs, mode: mode), columns: one ? inspectorFields : nil)
        table.stacked = one || mode == .album
        table.from = shelf
        // The songs that are the only one of their album offer Single, Live and Album.
        if mode == .songs {
            let index = await WebRemote.shared.folderIndex()
            let alone = MacAlbums.alone(urls, index: index, tags: await WebLibrary.shared.albumTags(index).tags)
            table.alone = Set(table.rows.filter { row in row.url.map { alone.contains(realPath($0.path)) } ?? false }.map(\.id))
        }
        if mode == .album || one, let first = urls.first, let cover = await TagEdit.cover(of: first) { table.coverImage = NSImage(data: cover) }
        // One song is named by its title. Several songs that aren't an album are the songs of Singles or Live, named by
        // their shelf.
        let name = mode == .album || urls.count > 1 ? title : songs.first?.tags.title ?? title
        let sheet = TagSheetModel(table: table, title: name)
        Task { @MainActor in await table.readCovers() }
        if table.stacked, let first = songs.first(where: \.tags.editable) { suggest(sheet, for: first.url, tags: first.tags) }
        return sheet
    }

    /// The fields of one song in the tag sheet's inspector, in the order of the iPhone's and the web remote's.
    static let inspectorFields: [TagField] = [.title, .track, .artist, .album, .year]

    /// The suggestions of the file name, the page and Noiseblend for the sheet's inspector, read after the sheet shows,
    /// since Noiseblend can take a second to answer. An album gets those of its first song, for its shared fields.
    private static func suggest(_ sheet: TagSheetModel, for url: URL, tags: TagEdit.Tags) {
        Task { @MainActor in
            let found = await TagSuggest.suggest(for: url, tags: tags, online: Preferences.shared.onlineKeys)
            show(found, in: sheet)
            // The language model's names come a second or so after the others.
            let modelled = await TagSuggest.addingModel(found, for: url, tags: tags, page: nil)
            if modelled != found { show(modelled, in: sheet) }
        }
    }

    private static func show(_ found: [TagSuggest.Suggestion], in sheet: TagSheetModel) {
        sheet.suggestions = found.filter { sheet.table.offers($0.change) }.sorted { rank($0.source) > rank($1.source) }
        if !sheet.suggestions.isEmpty, TagSheet.shared.sheet === sheet { TagSheet.shared.resize() }
        log.info("tags: \(sheet.suggestions.count) suggestions for the tag sheet")
    }

    /// An image dropped or pasted on a sleeve: the cover of every song of the album, as one change that ⌘Z in the tag
    /// sheet takes back.
    static func setCover(_ image: Data, of urls: [URL]) async -> TagEdit.Result? {
        guard let jpeg = TagEdit.cover(from: image) else {
            log.notice("tags: a dropped image can't be read")
            return nil
        }
        var change = TagEdit.Change()
        change.cover = jpeg
        return await TagEdit.apply(urls.filter(\.isFileURL).map { TagEdit.Edit(url: $0, change: change) }, move: false)
    }

    // MARK: Waiting downloads

    /// A kept download moved into the library: Muskey Player, Recents, the plays and the caches named by its path
    /// follow it, and the library reads it.
    static func moved(from: URL, to: URL) {
        TagEditMac.followed(from: from, to: to)
        let attributes = try? FileManager.default.attributesOfItem(atPath: to.path)
        let size = (attributes?[.size] as? NSNumber)?.int64Value ?? 0
        let date = attributes?[.modificationDate] as? Date ?? Date()
        let tags = TagEdit.Tags()
        TagEditMac.Caches.carry(TagEdit.Done(from: from, to: to, before: tags, after: tags, oldSize: size, oldModified: date, oldHash: nil, newHash: nil,
                                             undo: false))
        WebRemote.shared.forgetFolderIndex()
        NotificationCenter.default.post(name: TagEditMac.changed, object: [TagEdit.Done]())
    }

    /// The tags of a waiting song for the back of the record.
    static func draft(for song: WaitingSong) async -> TagsDraft? {
        let url = WaitingDownloads.shared.url(of: song)
        guard let tags = try? await TagEdit.read(url) else { return nil }
        let fields: [TagField] = [.title, .track, .artist, .album]
        let original = Dictionary(uniqueKeysWithValues: fields.map { ($0, $0.value(of: tags)) })
        var values = original
        for (field, value) in song.typedFields where fields.contains(field) { values[field] = value }
        // The suggestion of the page or of Noiseblend fills an empty field, which ⇥ in Downloads would take too.
        let suggestions = await TagSuggest.suggest(for: url, tags: tags, page: song.page, online: Preferences.shared.onlineKeys)
        if let best = suggestions.sorted(by: { rank($0.source) < rank($1.source) }).first {
            for field in fields where values[field]?.isEmpty != false {
                if let value = field.value(of: best.change), !value.isEmpty { values[field] = value }
            }
            // A title read from a video's page, like `Artist - Title (Official Video)`, is offered cleaned up.
            if let title = best.change.title, values[.title] == original[.title] { values[.title] = title }
            if let artist = best.change.artist, values[.artist] == original[.artist] { values[.artist] = artist }
        }
        return TagsDraft(id: song.id, values: values, original: original, source: song.site)
    }

    private static func rank(_ source: TagSuggest.Suggestion.Source) -> Int {
        source.rank
    }

    // MARK: Albums that download

    /// The sheet of each album that downloads from the Mac, by the id of its job: into the library, or into the list of
    /// waiting downloads for an album that an older version started.
    private static var reviews: [String: TagSheetModel] = [:]

    /// The sheet of an album that downloads, for the self-tests.
    static func review(_ id: String) -> TagSheetModel? { reviews[id] }

    static func forgetReview(_ id: String) { reviews[id] = nil }

    /// An album that downloads into the list of waiting downloads, which an older version started, and that waits for
    /// Keep.
    private static func waits(_ job: AlbumJob) -> Bool {
        job.into.map { WaitingDownloads.shared.holds($0) } ?? false
    }

    /// The album's job changed. An album added from the Mac opens the tag sheet as soon as its page names its songs,
    /// and each row shows how its song downloads. True for an album that waits for Keep.
    @discardableResult
    static func albumChanged(_ job: AlbumJob, over window: NSWindow?) -> Bool {
        let waits = waits(job)
        guard waits || job.review else { return false }
        // A sheet is made once, while the album downloads, and never again for an album that ended, also when a retry
        // downloads its failed songs.
        if reviews[job.id] == nil, job.retries == 0, let plan = job.plan, !job.cancelled, !job.status.done, job.status.error == nil {
            let site = LinkParse.siteName(job.link)
            let rows = plan.songs.enumerated().map { index, song in
                var tags = TagEdit.Tags()
                tags.title = song.tags.title
                tags.artist = song.tags.artist ?? plan.artist
                tags.album = plan.title
                tags.albumArtist = plan.artist
                tags.track = song.tags.track
                tags.trackCount = song.tags.tracks
                tags.disc = song.tags.disc
                tags.year = song.tags.year.map(String.init)
                tags.editable = true
                return TagTableModel.Row(id: "\(job.id)-\(index)", url: nil, tags: tags, download: .queued, source: site)
            }
            let table = TagTableModel(mode: .album, rows: rows)
            let sheet = TagSheetModel(table: table, title: plan.title, kind: waits ? .review(job.id) : .adding(job.id))
            reviews[job.id] = sheet
            Task { @MainActor in
                if let cover = await AlbumReader.cover(plan.covers) { table.coverImage = NSImage(data: cover) }
            }
            if !job.quiet { TagSheet.shared.show(sheet, over: window) }
            log.info("tags: the sheet of an album of \(rows.count) songs that downloads")
        }
        guard let sheet = reviews[job.id] else { return waits }
        let status = job.status
        for (index, track) in (status.tracks ?? []).enumerated() {
            let id = "\(job.id)-\(index)"
            guard sheet.table.rows.contains(where: { $0.id == id && $0.url == nil }) else { continue }
            switch track.state {
            case .waiting: sheet.table.setDownload(id, .queued)
            case .downloading: sheet.table.setDownload(id, .downloading(track.progress ?? 0))
            case .failed: sheet.table.setDownload(id, .failed)
            // Downloaded, and written into the album at the end, or already in the library.
            case .done: sheet.table.setDownload(id, .downloading(1))
            case .skipped: sheet.table.setDownload(id, .skipped)
            }
        }
        // Songs that failed count apart, beside Retry.
        sheet.downloaded = status.added + status.skipped
        sheet.total = status.total
        sheet.failed = status.failed
        // Save waits for every song to be tried, also when the library had them all, and Keep for a song to keep.
        sheet.ready = status.done && (!waits || !job.files.isEmpty)
        if status.done {
            if TagSheet.shared.sheet === sheet { TagSheet.shared.resize() }
            // An album in the library whose sheet was closed needs it no more, and one that wrote nothing has nothing
            // to keep. A sheet that shows stays, for its Save, and so does one with songs that failed, for a Retry.
            if TagSheet.shared.sheet !== sheet, status.failed == 0, job.files.isEmpty || !waits { reviews[job.id] = nil }
        }
        return waits
    }

    /// The songs of an album were written, into the library or into the list of waiting downloads where they wait for
    /// Keep. The sheet's rows get their files, keeping what was typed into them.
    static func albumWritten(_ job: AlbumJob) {
        if waits(job) {
            let files = job.files.keys.sorted().compactMap { job.files[$0] }
            WaitingDownloads.shared.addAlbum(files, job: job.id, link: job.link, title: job.plan?.title)
        }
        // The library lists the album's new songs at its next read, rather than a minute later.
        if !job.files.isEmpty { WebRemote.shared.forgetFolderIndex() }
        guard let sheet = reviews[job.id] else { return }
        Task { @MainActor in
            // A retry writes more songs into the album, and the rows that have their files already stay as they are.
            for (index, url) in job.files where sheet.table.rows.contains(where: { $0.id == "\(job.id)-\(index)" && $0.url == nil }) {
                guard let tags = try? await TagEdit.read(url) else { continue }
                sheet.table.arrived("\(job.id)-\(index)", url: url, tags: tags)
            }
            // The count of the header stays every song of the album, also when the library had them all.
            sheet.written = job.files.count
        }
    }
}
