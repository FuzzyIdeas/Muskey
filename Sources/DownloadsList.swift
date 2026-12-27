import AppKit
import Combine
import SwiftUI
import os

private let log = Logger(subsystem: LOG_SUBSYSTEM, category: "Downloads")

/// The Downloads tab of the library: the songs of links that wait for Keep, in a tag table with the suggestions of each
/// song. The newest song starts with its Title selected, typing replaces it, Return moves on to the next field, ⌘↩ keeps
/// the songs whose rows are selected and ⌘⌫ removes them.
@MainActor final class DownloadsList: ObservableObject {
    static let shared = DownloadsList(store: .shared)

    let store: WaitingDownloads
    let table = TagTableModel(mode: .downloads, rows: [])
    /// Songs wait, for the tab's count and the HUD's reminder.
    @Published private(set) var count = 0
    /// A Keep runs.
    @Published private(set) var keeping = false
    /// The library folder that Keep moves the songs into.
    var library: () -> URL? = { LinkAdder.library()?.root }
    /// Songs were kept, with their places in the library.
    var onKept: ([URL]) -> Void = { _ in }
    /// No library folder to keep songs in.
    var onNoLibrary: () -> Void = {}
    /// The view that shows the list wants the keyboard.
    var focus: () -> Void = {}

    private var tags: [String: TagEdit.Tags] = [:]
    private var suggested: Set<String> = []
    private var watching: AnyCancellable?
    private var reading: Task<Void, Never>?

    init(store: WaitingDownloads) {
        self.store = store
        table.log = { log.info("\($0, privacy: .public)") }
        table.onChange = { [weak self] in self?.keepTyped() }
        watching = store.$songs.dropFirst().receive(on: RunLoop.main).sink { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }

    /// Reads the list and the tags of new songs.
    func refresh() {
        store.load()
        count = store.songs.count
        reading?.cancel()
        let songs = store.songs
        reading = Task { @MainActor [weak self] in
            guard let self else { return }
            for song in songs where tags[song.id] == nil {
                tags[song.id] = (try? await TagEdit.read(store.url(of: song))) ?? TagEdit.Tags()
            }
            guard !Task.isCancelled else { return }
            show(songs)
        }
    }

    /// Shows the songs, with the fields typed for them, except for the songs in `fresh`, whose files were just written.
    private func show(_ songs: [WaitingSong], fresh: Set<String> = []) {
        let typed = table.typed
        let rows = songs.map { song -> TagTableModel.Row in
            var row = TagTableModel.Row(id: song.id, url: store.url(of: song), tags: tags[song.id] ?? TagEdit.Tags(), source: song.site)
            // The fields typed before, here or before a relaunch.
            if !fresh.contains(song.id) {
                for (field, value) in typed[song.id] ?? song.typedFields { row.values[field] = value }
            }
            if let old = table.rows.first(where: { $0.id == song.id }) {
                row.suggestion = old.suggestion
                row.failure = old.failure
            }
            return row
        }
        let first = table.rows.isEmpty
        // A song that was kept or removed never comes back with ⌘Z, at the place it left.
        if !Set(table.rows.map(\.id)).isSubset(of: Set(rows.map(\.id))) { table.forgetHistory() }
        table.replace(rows: rows)
        // The newest song starts with its Title selected, ready to be typed over.
        if first, !rows.isEmpty { table.click(TagCell(row: 0, field: .title)) }
        for song in songs where !suggested.contains(song.id) {
            suggested.insert(song.id)
            let url = store.url(of: song)
            let tags = tags[song.id] ?? TagEdit.Tags()
            let store = store
            Task { @MainActor [weak self] in
                let suggestions = await TagSuggest.suggest(for: url, tags: tags, page: song.page, online: Preferences.shared.onlineKeys)
                self?.table.suggest(suggestions, for: song.id)
                // The language model's names come after the others, one song at a time.
                let modelled = await TagSuggest.addingModel(suggestions, for: url, tags: tags, page: song.page)
                if modelled != suggestions { self?.table.suggest(modelled, for: song.id) }
                // A song that waited before Muskey kept the page's year has its page read, one song at a time, and its
                // suggestions come again with the year.
                guard var page = song.page, let year = await store.readYear(of: song, tags: tags) else { return }
                page.year = year
                let dated = await TagSuggest.suggest(for: url, tags: tags, page: page, online: Preferences.shared.onlineKeys)
                self?.table.suggest(dated + modelled.filter { $0.source == .model || $0.source == .cleaned }, for: song.id)
            }
        }
    }

    /// The count of the Downloads tab, for renders.
    func preview(count: Int) { self.count = count }

    /// Rows for renders, without the list on disk.
    func preview(rows: [TagTableModel.Row]) {
        table.replace(rows: rows)
        count = rows.count
    }

    /// Keeps the fields typed into the rows, for Keep and for the next launch. A song without a row yet keeps what it had.
    private func keepTyped() {
        let typed = table.typed
        for row in table.rows { store.setTyped(row.id, typed[row.id] ?? [:]) }
    }

    /// The songs that the keys act on: the rows with a selected cell.
    var selectedIDs: [String] { table.selectedRows.map { table.rows[$0].id } }

    /// Keep: the typed tags go into the songs, and the songs move into the library.
    func keep(_ ids: [String]) {
        table.endEditing()
        keepTyped()
        guard !ids.isEmpty, !keeping else { return }
        log.info("downloads: keeping \(ids.count) songs")
        guard let root = library() else { return onNoLibrary() }
        keeping = true
        table.busy = true
        Task { @MainActor in
            let result = await store.keep(ids, into: root)
            for failed in result.failed {
                table.setFailure(failed.id, failed.message)
            }
            keeping = false
            table.busy = false
            for kept in result.kept {
                tags[kept.id] = nil
                suggested.remove(kept.id)
            }
            if !result.kept.isEmpty { onKept(result.kept.map(\.url)) }
        }
    }

    func keepAll() { keep(store.songs.map(\.id)) }

    /// The tags typed on the back of the record: written into the waiting song, which then moves into the library with
    /// `keep`.
    func write(_ id: String, values: [TagField: String], keep: Bool) {
        guard let song = store.song(id) else { return }
        let url = store.url(of: song)
        Task { @MainActor in
            let tags = (try? await TagEdit.read(url)) ?? TagEdit.Tags()
            var change = TagEdit.Change()
            for (field, value) in values where TagEdit.clean(value) != field.value(of: tags) { field.set(value, in: &change) }
            if !change.isEmpty {
                let result = await TagEdit.apply([TagEdit.Edit(url: url, change: change)], move: false)
                if let failed = result.failed.first {
                    table.setFailure(id, failed.failure.message)
                    return
                }
                log.info("downloads: wrote the tags typed on the record")
                self.tags[id] = result.done.first?.after
                store.setTyped(id, [:])
                show(store.songs, fresh: [id])
            }
            if keep { self.keep([id]) }
        }
    }

    /// Remove: the songs go to the Trash.
    func remove(_ ids: [String]) {
        table.cancelEdit()
        store.remove(ids)
        for id in ids {
            tags[id] = nil
            suggested.remove(id)
        }
    }

    /// Selects the row of a song, for Show in Downloads.
    func select(_ url: URL) {
        guard let song = store.song(at: url), let row = table.rows.firstIndex(where: { $0.id == song.id }) else { return }
        table.click(TagCell(row: row, field: .title))
    }

    var actions: TagGridActions {
        TagGridActions(
            save: { [weak self] in guard let self else { return }; keep(selectedIDs) },
            escape: { [weak self] in self?.table.cancelEdit() },
            remove: { [weak self] in guard let self else { return }; remove(selectedIDs) },
            undoSaved: {}
        )
    }

    /// What a key in the library window does while Downloads shows.
    enum KeyResult {
        /// The list used the key.
        case used
        /// The field of a cell that is edited takes it.
        case field
        /// The library's own keys take it.
        case library
    }

    /// The key codes of the number keys 1 to 7, read by their place on the keyboard as the library reads them.
    private static let viewDigits: [Int: String] = [18: "1", 19: "2", 20: "3", 21: "4", 23: "5", 22: "6", 26: "7"]

    func handle(_ event: NSEvent, in window: NSWindow) -> KeyResult {
        let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
        let code = Int(event.keyCode)
        // ⌘W, ⌘L and ⌘M close or fold the library from here too.
        if flags == .command, [13, 37, 46].contains(code) { return .library }
        if window.firstResponder is NSTextView { return .field }
        if flags.isEmpty, code == 53, table.editing == nil { return .library }
        // The number keys of the views pick a view here too, as their keycaps say. A number goes into a cell after
        // Return or a double click starts editing it.
        if flags.isEmpty, let digit = Self.viewDigits[code], LibraryView.allCases.contains(where: { $0.key == digit }) { return .library }
        return TagGridKeys.handle(event, model: table, actions: actions) ? .used : .library
    }
}

// MARK: The tab

/// The list in the library's Downloads tab: the downloads that run, then the songs that wait for Keep.
struct DownloadsView: View {
    @ObservedObject var list: DownloadsList
    @ObservedObject var table: TagTableModel
    @ObservedObject var active = ActiveDownloads.shared
    let palette: Palette
    let width: CGFloat
    let height: CGFloat

    var body: some View {
        // The downloads that run take up to half of the height while songs wait under them.
        let running = ActiveDownloadsView.height(rows: active.count, max: table.rows.isEmpty ? height : height / 2)
        VStack(spacing: 0) {
            if !active.isEmpty {
                ActiveDownloadsView(active: active, palette: palette, width: width, maxHeight: running)
            }
            if table.rows.isEmpty {
                if active.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "arrow.down.circle")
                            .font(.system(size: 26, weight: .light))
                            .foregroundStyle(palette.muted.opacity(0.6))
                        Text("No downloads waiting")
                            .font(.system(size: 13, weight: .medium, design: .rounded))
                            .foregroundStyle(palette.muted)
                    }
                    .frame(width: width, height: height)
                }
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    DownloadsSectionTitle(title: "Downloaded", palette: palette)
                    TagGridView(model: table, palette: palette, width: width - 16,
                                visibleRows: Int((height - running - ActiveDownloadsView.headerHeight - TagGrid.headerHeight - 4) / TagGrid.rowHeight),
                                keep: { list.keep([$0]) }, remove: { list.remove([$0]) }, actions: list.actions)
                        .modifier(DownloadsCard(palette: palette))
                        .padding(.horizontal, 8)
                }
            }
        }
        .frame(width: width, height: height, alignment: .top)
    }
}

/// The gentle reminder beside the HUD's ✕ while link downloads wait for Keep, which opens the library's Downloads tab.
struct DownloadsPill: View {
    let count: Int
    /// The card's circle of keys reaches up to this row, so there it stays a button.
    var compact = false
    let palette: Palette
    let action: () -> Void
    @State private var hovering = false

    private var text: String { "\(count) \(count == 1 ? "download" : "downloads") waiting" }
    /// Beside the ✕ of the wide layout, where a long key title starts close by.
    private var short: String { "\(count) \(count == 1 ? "download" : "downloads")" }

    var body: some View {
        if compact {
            RoundButton(symbol: "arrow.down.circle", help: "Show the downloads that wait for Keep", label: text, labelAfter: true, palette: palette,
                        action: action)
                // The count on the button, since its label shows only on hover.
                .overlay(alignment: .topTrailing) {
                    Text("\(count)")
                        .font(.system(size: 9, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(palette.ink)
                        .padding(.horizontal, 4)
                        .frame(minWidth: 14, minHeight: 14)
                        .background(Capsule().fill(.background).overlay(Capsule().fill(palette.ink.opacity(0.14))))
                        .fixedSize()
                        .offset(x: 6, y: -5)
                        .allowsHitTesting(false)
                }
        } else {
            Button(action: action) {
                HStack(spacing: 4) {
                    Image(systemName: "arrow.down.circle")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(palette.muted)
                    Text(short)
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                        .foregroundStyle(palette.ink)
                }
                .fixedSize()
                .padding(.horizontal, 8)
                .frame(height: 20)
                .background(Capsule().fill(palette.ink.opacity(hovering ? 0.14 : 0.08)))
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .focusable(false)
            .onHover { hovering = $0 }
            .help("Show the \(text)")
            .animation(.easeOut(duration: 0.12), value: hovering)
        }
    }
}
