import AppKit
import SwiftUI

/// The library as Jump to searches it: the songs of the music folders in Settings > Library, their albums and their
/// artists, with the plays that decide between results that match as well. Hidden albums are left out.
struct JumpLibrary: Sendable {
    /// What a result plays: a song of an album, an album, or the albums of an artist.
    enum Target: Sendable {
        case song(MacAlbum.Song, album: Int)
        case album(Int)
        case artist(id: String, name: String, albums: [Int])
    }

    let albums: [MacAlbum]
    let targets: [Target]
    let index: JumpSearch.Index
    /// Songs whose tags aren't read yet, which count as songs without tags until they are.
    let pending: Int

    /// The library with the plays as they are now. `albums` is called off the main thread.
    @MainActor static func build(pending: Int = 0, albums: @escaping @Sendable () -> [MacAlbum]) async -> JumpLibrary {
        let plays = SongPlays.all
        let played = Dictionary(RecentSongs.load().filter(\.url.isFileURL).map { ($0.url.standardizedFileURL.path, $0.played) }, uniquingKeysWith: max)
        return await Task.detached(priority: .userInitiated) { build(albums: albums(), pending: pending, plays: plays, played: played) }.value
    }

    /// Made off the main thread. `plays` are the plays of each file by its path and `played` when each one played
    /// last, from `SongPlays` and `RecentSongs`.
    static func build(albums: [MacAlbum], pending: Int, plays: [String: Int], played: [String: Date]) -> JumpLibrary {
        var items: [JumpSearch.Item] = []
        var targets: [Target] = []
        var artistOrder: [String] = []
        var artists: [String: (name: String, albums: [Int], plays: Int, played: Date?)] = [:]
        func later(_ a: Date?, _ b: Date?) -> Date? {
            guard let a else { return b }
            guard let b else { return a }
            return max(a, b)
        }
        for (a, album) in albums.enumerated() {
            var albumPlays = 0
            var albumPlayed: Date?
            for song in album.songs {
                let path = song.url.standardizedFileURL.path
                let count = plays[path] ?? 0
                let date = played[path]
                // A song without tags has its folder's name as its artist and its album, which the album names once.
                items.append(JumpSearch.Item(kind: .song, title: song.title, artist: album.untagged ? "" : album.artist, album: album.title,
                                             plays: count, played: date))
                targets.append(.song(song, album: a))
                albumPlays += count
                albumPlayed = later(albumPlayed, date)
            }
            items.append(JumpSearch.Item(kind: .album, title: album.title, artist: album.untagged ? "" : album.artist, plays: albumPlays,
                                         played: albumPlayed))
            targets.append(.album(a))
            guard !album.untagged else { continue }
            let id = album.artist.lowercased()
            if artists[id] == nil {
                artistOrder.append(id)
                artists[id] = (album.artist, [], 0, nil)
            }
            artists[id]!.albums.append(a)
            artists[id]!.plays += albumPlays
            artists[id]!.played = later(artists[id]!.played, albumPlayed)
        }
        for id in artistOrder {
            guard let artist = artists[id] else { continue }
            items.append(JumpSearch.Item(kind: .artist, title: artist.name, plays: artist.plays, played: artist.played))
            targets.append(.artist(id: id, name: artist.name, albums: artist.albums))
        }
        return JumpLibrary(albums: albums, targets: targets, index: JumpSearch.Index(items), pending: pending)
    }

    /// The files that a result plays, in order: the albums of an artist in the order that the library lists them.
    func urls(_ target: Target) -> [URL] {
        switch target {
        case let .song(song, _): [song.url]
        case let .album(a): albums[a].urls
        case let .artist(_, _, list): list.flatMap { albums[$0].urls }
        }
    }

    /// How the songs sound, for the words of a search about it, such as "piano" or "120 bpm".
    @MainActor func sounds(_ presets: LibraryPresets? = nil) -> JumpSearch.Sounds {
        let presets = presets ?? .shared, songs = presets.songs, scales = TagEditMac.bpmScales
        func path(_ item: Int) -> String? { if case let .song(song, _) = targets[item] { song.url.path } else { nil } }
        return JumpSearch.Sounds(library: presets.library, id: path, bpm: { path($0).flatMap { presets.tempo($0, scales: scales) } }, key: { item in
            path(item).flatMap { songs[$0]?.key }.flatMap(AnalysisTags.parseKey)
        })
    }

    /// The album whose cover a result shows: an artist shows the cover of their first album.
    func coverAlbum(_ target: Target) -> MacAlbum? {
        switch target {
        case let .song(_, a): albums[a]
        case let .album(a): albums[a]
        case let .artist(_, _, list): list.first.map { albums[$0] }
        }
    }
}

/// A result of Jump to, as its row shows it.
struct JumpRow: Identifiable, Equatable {
    let id: Int
    let kind: JumpSearch.Kind
    let title: String
    let subtitle: String
    /// The album whose cover the row shows, by its id.
    let cover: String?
    /// What the song's sound has of the search: "Piano 82%", "120 BPM".
    var values = ""

    static func of(_ result: JumpSearch.Result, in library: JumpLibrary) -> JumpRow {
        let target = library.targets[result.index]
        let subtitle: String
        switch target {
        case let .song(_, a):
            let album = library.albums[a]
            subtitle = album.untagged ? album.title : "\(album.artist) · \(album.title)"
        case let .album(a):
            let album = library.albums[a]
            let songs = album.songs.count == 1 ? "1 song" : "\(spaced(album.songs.count)) songs"
            subtitle = album.untagged ? songs : "\(album.artist) · \(songs)"
        case let .artist(_, _, list):
            let songs = list.reduce(0) { $0 + library.albums[$1].songs.count }
            subtitle = "\(list.count == 1 ? "1 album" : "\(list.count) albums") · \(songs == 1 ? "1 song" : "\(spaced(songs)) songs")"
        }
        return JumpRow(id: result.index, kind: result.kind, title: library.index.items[result.index].title, subtitle: subtitle,
                       cover: library.coverAlbum(target)?.id, values: result.values.prefix(3).joined(separator: " · "))
    }

    /// Counts of five digits and more get a narrow space between the thousands.
    static func spaced(_ count: Int) -> String {
        guard count >= 10000 else { return "\(count)" }
        var digits = Array(String(count))
        var i = digits.count - 3
        while i > 0 {
            digits.insert("\u{202F}", at: i)
            i -= 3
        }
        return String(digits)
    }

    var pill: String {
        switch kind {
        case .song: "Song"
        case .album: "Album"
        case .artist: "Artist"
        }
    }
}

/// The search bar of Jump to and its results.
@MainActor final class JumpModel: ObservableObject {
    enum Command { case up, down, play, queue, reveal, openIn, close }
    enum Status { case loading, noFolders, ready }

    @Published var query = "" {
        didSet { if query != oldValue { search() } }
    }
    @Published private(set) var rows: [JumpRow] = []
    /// The rows are the songs played last, before a letter is typed.
    @Published private(set) var showsRecent = false
    /// The highlighted row, which Return plays.
    @Published var selection: Int?
    @Published private(set) var status = Status.loading
    @Published private(set) var pending = 0
    /// Bumped to give the field the keyboard with its text selected.
    @Published var focus = 0
    @Published private(set) var covers: [String: NSImage] = [:]

    private(set) var library: JumpLibrary?
    /// How the songs of the library sound. A preview has sounds of its own.
    var sounds: (JumpLibrary) -> JumpSearch.Sounds = { $0.sounds() }
    /// Searches by sound to click while the search bar is empty, once songs were measured.
    var examples: [String] { showsRecent && library.map { sounds($0).library != nil } == true ? SoundQuery.examples : [] }
    private var requested: Set<String> = []
    /// Where the pointer was when a row was last highlighted by it. Rows that move under a pointer that stays still
    /// don't take the highlight.
    private var pointer: NSPoint?

    var play: (JumpLibrary.Target, JumpLibrary) -> Void = { _, _ in }
    var queue: (JumpLibrary.Target, JumpLibrary) -> Void = { _, _ in }
    var reveal: (JumpLibrary.Target, JumpLibrary) -> Void = { _, _ in }
    /// ⇧↩: the highlighted result's Open in menu, beside its row, while the search bar stays open.
    var openIn: (JumpLibrary.Target, JumpLibrary) -> Void = { _, _ in }
    var close: () -> Void = {}
    /// Where each row is in the panel, for the Open in menu that ⇧↩ opens beside the highlighted one.
    var rowFrames: [Int: CGRect] = [:]

    /// The highlighted row's result, which the list scrolls to.
    var selectedID: Int? { selection.flatMap { rows.indices.contains($0) ? rows[$0].id : nil } }

    /// The row is the first of its kind, so its section's title goes above it.
    func startsSection(_ row: Int) -> Bool {
        !showsRecent && (row == 0 || rows[row].kind != rows[row - 1].kind)
    }

    func reset() {
        query = ""
        pointer = NSEvent.mouseLocation
        search()
        focus += 1
    }

    func set(_ library: JumpLibrary?, status: Status) {
        self.library = library
        self.status = status
        pending = library?.pending ?? 0
        search(keepSelection: true)
    }

    /// For renders, which show covers without reading files.
    func setCovers(_ covers: [String: NSImage]) {
        self.covers = covers
        requested = Set(covers.keys)
    }

    private func search(keepSelection: Bool = false) {
        guard let library else {
            rows = []
            selection = nil
            return
        }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let selected = selection.flatMap { rows.indices.contains($0) ? rows[$0].id : nil }
        showsRecent = trimmed.isEmpty
        let (results, best) = showsRecent ? (library.index.recent(limit: 8), nil) : JumpSearch.sections(library.index.search(trimmed, sounds: sounds(library)), kind: \.kind)
        rows = results.map { JumpRow.of($0, in: library) }
        if keepSelection, let selected, let at = rows.firstIndex(where: { $0.id == selected }) {
            selection = at
        } else {
            selection = best
        }
        requestCovers()
    }

    private func requestCovers() {
        guard let library else { return }
        for row in rows.prefix(12) {
            guard let id = row.cover, !requested.contains(id), let album = library.coverAlbum(library.targets[row.id]) else { continue }
            requested.insert(id)
            Task { @MainActor [weak self] in
                guard let data = await WebLibrary.shared.cover(of: album),
                      let image = await Task.detached(priority: .userInitiated, operation: { CabinetCovers.small(data, pixels: 96) }).value
                else { return }
                self?.covers[id] = CabinetCovers.image(image)
            }
        }
    }

    /// The keys that the field passes on.
    func command(_ command: Command) -> Bool {
        switch command {
        case .down:
            guard !rows.isEmpty else { return false }
            selection = min((selection ?? -1) + 1, rows.count - 1)
        case .up:
            guard let selection else { return false }
            self.selection = selection == 0 ? (showsRecent ? nil : 0) : selection - 1
        case .openIn:
            guard let selection, rows.indices.contains(selection), let library else { return true }
            openIn(library.targets[rows[selection].id], library)
        case .play, .queue, .reveal:
            guard let selection, rows.indices.contains(selection), let library else { return true }
            let target = library.targets[rows[selection].id]
            close()
            switch command {
            case .queue: queue(target, library)
            case .reveal: reveal(target, library)
            default: play(target, library)
            }
        case .close:
            close()
        }
        return true
    }

    /// A click on a row plays it.
    func click(_ row: Int) {
        selection = row
        _ = command(.play)
    }

    /// The pointer moved over a row.
    func hover(_ row: Int) {
        let location = NSEvent.mouseLocation
        guard location != pointer else { return }
        pointer = location
        if selection != row { selection = row }
    }
}

/// Jump to: a search bar in a glass like the HUD's, over the HUD, over the library window when that is in front, or near
/// the top of the screen. Its results are the library's songs, albums and artists, and Return plays the highlighted
/// one. It closes when another window is clicked, and the app that was in front gets the keyboard back.
@MainActor final class JumpPanel: NSObject, NSWindowDelegate {
    var onClose: () -> Void = {}
    var onLog: (String) -> Void = { _ in }

    static let size = CGSize(width: JumpView.width + JumpView.margin * 2, height: JumpView.height + JumpView.margin * 2)
    let model = JumpModel()
    /// The last library read, shown at once on the next open while it is read again.
    private var library: JumpLibrary?
    private var reading: Task<Void, Never>?

    private lazy var panel: JumpKeyPanel = {
        let panel = JumpKeyPanel(contentRect: NSRect(origin: .zero, size: Self.size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
                                 defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .statusBar
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.delegate = self
        panel.onReveal = { [weak self] in _ = self?.model.command(.reveal) }
        panel.onOpenIn = { [weak self] in _ = self?.model.command(.openIn) }
        model.openIn = { [weak self] target, library in self?.openIn(target, library) }
        panel.contentView = FirstClickHostingView(rootView: JumpView(model: model))
        return panel
    }()

    var isShown: Bool { panel.isVisible }

    /// Shows the search bar over the library window when `window` is given, above the HUD's glass when `glass` is,
    /// and near the top of the screen with the pointer otherwise.
    func show(over window: NSWindow?, above glass: NSRect?) {
        model.set(library, status: Preferences.shared.remoteFolders.isEmpty ? .noFolders : library == nil ? .loading : .ready)
        model.reset()
        let size = Self.size
        let margin = JumpView.margin
        var origin: NSPoint
        let screen: NSScreen?
        if let window {
            // Under the library's title bar, over the vinyl cabinet.
            screen = window.screen
            origin = NSPoint(x: window.frame.midX - size.width / 2, y: window.frame.maxY - 64 - size.height + margin)
        } else if let glass {
            // Its glass ends a little above the HUD's.
            screen = NSScreen.screens.first { $0.frame.intersects(glass) } ?? NSScreen.main
            origin = NSPoint(x: glass.midX - size.width / 2, y: glass.maxY + 8 - margin)
        } else {
            let mouse = NSEvent.mouseLocation
            screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
            let visible = screen?.visibleFrame ?? .zero
            origin = NSPoint(x: visible.midX - size.width / 2, y: visible.maxY - visible.height * 0.16 - size.height)
        }
        if let visible = screen?.visibleFrame {
            origin.x = min(max(origin.x, visible.minX - margin), visible.maxX - size.width + margin)
            origin.y = min(max(origin.y, visible.minY - margin), visible.maxY - size.height + margin)
        }
        panel.setFrame(NSRect(origin: origin, size: size), display: false)
        panel.alphaValue = 1
        // macOS gives the keyboard to a panel of an app in the background only right after a click in that app, so
        // Muskey comes in front while the panel is open.
        NSApp.takeFocus()
        panel.makeKeyAndOrderFront(nil)
        read()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [self] in
            onLog("jump to: key \(panel.isKeyWindow), Muskey in front \(NSApp.isActive), first responder \(panel.firstResponder.map { String(describing: type(of: $0)) } ?? "none")")
        }
    }

    /// The Open in menu of a result beside its row on the right, level with the row's top, so it covers none of the
    /// other results. Under the search bar while the row isn't known.
    private func openIn(_ target: JumpLibrary.Target, _ library: JumpLibrary) {
        guard let view = panel.contentView else { return }
        let point: NSPoint
        if let row = model.selection.flatMap({ model.rowFrames[$0] }) {
            point = NSPoint(x: row.maxX + 10, y: view.isFlipped ? row.minY : view.bounds.height - row.minY)
        } else {
            let bottom = JumpView.margin + JumpView.fieldHeight
            point = NSPoint(x: JumpView.margin + 18, y: view.isFlipped ? bottom : view.bounds.height - bottom)
        }
        OutLinkMenu.popUp(OpenIn.target(target, in: library), places: OutLinkMenu.places(target, in: library), at: point, in: view)
    }

    func close() {
        guard panel.isVisible, !closing else { return }
        closing = true
        reading?.cancel()
        NSAnimationContext.runAnimationGroup({ $0.duration = 0.1; panel.animator().alphaValue = 0 }) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.panel.orderOut(nil)
                self.closing = false
                self.onClose()
            }
        }
    }

    private var closing = false

    func windowDidResignKey(_: Notification) {
        onLog("jump to: lost the keyboard to \(NSApp.keyWindow.map { String(describing: type(of: $0)) } ?? "another app")")
        close()
    }

    /// Reads the library, and reads it again every two seconds while the tags of new files are read and the search
    /// bar shows.
    private func read() {
        reading?.cancel()
        reading = Task { @MainActor [weak self] in
            var reads = 0
            while let self, !Task.isCancelled {
                guard !Preferences.shared.remoteFolders.isEmpty else { return model.set(nil, status: .noFolders) }
                let index = await WebRemote.shared.folderIndex()
                let read = await WebLibrary.shared.albumTags(index)
                let hidden = HiddenAlbums.all
                let built = await JumpLibrary.build(pending: read.pending) { MacAlbums.group(index, tags: read.tags).filter { hidden[$0.id] == nil } }
                guard !Task.isCancelled else { return }
                library = built
                model.set(built, status: .ready)
                if reads == 0 { onLog("jump to: \(built.albums.count) albums, \(built.targets.count) results to search, \(built.pending) songs to read") }
                reads += 1
                guard built.pending > 0, reads < 60 else { return }
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }
}

/// Takes the keyboard as a borderless panel, gives the field the editing shortcuts in case the main menu doesn't
/// answer them, and shows the highlighted result in the library on ⌘↩.
final class JumpKeyPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    var onReveal: () -> Void = {}
    var onOpenIn: () -> Void = {}

    /// ⇧↩ opens the highlighted result's Open in menu. Taken before the field, which reads it as Return.
    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, event.keyCode == 36 || event.keyCode == 76,
           event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.numericPad, .function]) == .shift
        {
            onOpenIn()
            return
        }
        super.sendEvent(event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.isCommandReturn {
            onReveal()
            return true
        }
        if let action = event.editingAction, NSApp.sendAction(action, to: nil, from: self) { return true }
        return super.performKeyEquivalent(with: event)
    }
}

struct JumpView: View {
    @ObservedObject var model: JumpModel
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.renderingPreview) private var renderingPreview

    static let width: CGFloat = 560
    /// Room for the glass's shadow around it.
    static let margin: CGFloat = 20
    static let rowHeight: CGFloat = 46
    static let visibleRows = 8
    static let fieldHeight: CGFloat = 56
    static let hintsHeight: CGFloat = 38
    /// The list keeps its height whatever it holds, so the bar doesn't move while the results change.
    static let listHeight = rowHeight * CGFloat(visibleRows) + 16
    static let height = fieldHeight + 1 + listHeight + 1 + hintsHeight

    private var palette: Palette { Palette.of(colorScheme) }
    /// The row under the pointer, which shows its ↗.
    @State private var pointerRow: Int?

    var body: some View {
        VStack(spacing: 0) {
            field
            Rectangle().fill(palette.ink.opacity(0.08)).frame(height: 1)
            list.frame(height: Self.listHeight)
            Rectangle().fill(palette.ink.opacity(0.08)).frame(height: 1)
            hints
        }
        .frame(width: Self.width, height: Self.height)
        .modifier(HUDBackground(tint: .current, scheme: colorScheme))
        .padding(Self.margin)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private var field: some View {
        HStack(spacing: 11) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(palette.muted)
            Group {
                if renderingPreview {
                    // ImageRenderer draws no AppKit view, so a preview shows the text the field would hold.
                    Text(model.query.isEmpty ? "Song, album or artist" : model.query)
                        .font(.system(size: 17, weight: .medium, design: .rounded))
                        .foregroundStyle(model.query.isEmpty ? palette.muted.opacity(0.6) : palette.ink)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    JumpField(text: $model.query, focus: model.focus, palette: palette, command: model.command)
                }
            }
            if model.pending > 0 {
                Text("Reading tags")
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .foregroundStyle(palette.muted)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(palette.ink.opacity(0.07)))
                    .fixedSize()
            }
        }
        .padding(.horizontal, 18)
        .frame(height: Self.fieldHeight)
    }

    @ViewBuilder private var list: some View {
        if model.rows.isEmpty, !model.examples.isEmpty {
            examples.padding(8).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        } else if model.rows.isEmpty {
            Text(emptyText)
                .font(.system(size: 13, weight: .medium, design: .rounded))
                .foregroundStyle(palette.muted)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            if renderingPreview {
                // ImageRenderer draws nothing inside a scroll view.
                Color.clear.overlay(alignment: .top) { rowsStack }.clipped()
            } else {
                ScrollViewReader { reader in
                    ScrollView(.vertical, showsIndicators: false) { rowsStack }
                        .onChange(of: model.selectedID) { _, id in
                            if let id { reader.scrollTo(id) }
                        }
                }
            }
        }
    }

    private var rowsStack: some View {
        VStack(alignment: .leading, spacing: 2) {
            if !model.examples.isEmpty { examples.padding(.bottom, 6) }
            if model.showsRecent { sectionTitle("Recent") }
            ForEach(Array(model.rows.enumerated()), id: \.element.id) { index, row in
                // The title belongs to the first row of its section, so scrolling to that row shows both.
                VStack(alignment: .leading, spacing: 2) {
                    if model.startsSection(index) {
                        sectionTitle(row.kind.section, kind: row.kind).padding(.top, index == 0 ? 0 : 6)
                    }
                    self.row(row, highlighted: model.selection == index, pointer: pointerRow == index)
                        .contentShape(Rectangle())
                        .onTapGesture { model.click(index) }
                        .onContinuousHover { phase in
                            switch phase {
                            case .active:
                                model.hover(index)
                                pointerRow = index
                            case .ended:
                                if pointerRow == index { pointerRow = nil }
                            }
                        }
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { model.rowFrames[index] = $0 }
                        .accessibilityElement(children: .combine)
                        .accessibilityAddTraits(.isButton)
                        .accessibilityAction { model.click(index) }
                }
                .id(row.id)
            }
        }
        .padding(8)
    }

    /// Searches by sound, which fill the search bar when they are clicked.
    private var examples: some View {
        VStack(alignment: .leading, spacing: 4) {
            sectionTitle("Sound, tempo and key")
            HStack(spacing: 6) {
                ForEach(model.examples, id: \.self) { example in
                    Button(example) {
                        model.query = example
                        model.focus += 1
                    }
                    .buttonStyle(PillButtonStyle(palette: palette))
                    .focusable(false)
                }
            }
            .padding(.horizontal, 10)
        }
    }

    /// The title above the rows of a kind, with the kind's symbol in the colour of its pill.
    private func sectionTitle(_ title: String, kind: JumpSearch.Kind? = nil) -> some View {
        HStack(spacing: 5) {
            if let kind {
                Image(systemName: kind.symbol)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(hue(kind).mix(with: palette.muted, by: 0.3))
                    // The symbols differ in width, and the titles start at one place.
                    .frame(width: 13)
            }
            Text(title)
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .foregroundStyle(palette.muted.opacity(0.8))
        }
        .padding(.horizontal, 10)
        .padding(.top, 4)
        .padding(.bottom, 3)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    /// The colour that tells a kind of result from the others, the same hues as on the iPhone and in the web remote.
    private func hue(_ kind: JumpSearch.Kind) -> Color {
        let hue: SidebarHue = switch kind {
        case .artist: .plum
        case .album: .dustyBlue
        case .song: .sage
        }
        return hue.color(for: colorScheme)
    }

    private var emptyText: String {
        switch model.status {
        case .noFolders: "Add a music folder in Settings > Library"
        case .loading: "Reading the library"
        case .ready: model.query.trimmingCharacters(in: .whitespaces).isEmpty ? "" : "No songs, albums or artists match"
        }
    }

    /// The song, album or artist of a row, for its Open in menu.
    private func subjects(_ row: JumpRow) -> [LinkSubject] {
        guard let library = model.library, library.targets.indices.contains(row.id) else { return [] }
        return OpenIn.target(library.targets[row.id], in: library)
    }

    private func places(_ row: JumpRow) -> [LibraryPlace] {
        guard let library = model.library, library.targets.indices.contains(row.id) else { return [] }
        return OutLinkMenu.places(library.targets[row.id], in: library)
    }

    private func row(_ row: JumpRow, highlighted: Bool, pointer: Bool) -> some View {
        HStack(spacing: 10) {
            cover(row)
            VStack(alignment: .leading, spacing: 1) {
                Text(row.title)
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .foregroundStyle(palette.ink)
                Text(row.subtitle)
                    .font(.system(size: 11, weight: .medium, design: .rounded))
                    .foregroundStyle(palette.muted)
            }
            .lineLimit(1)
            Spacer(minLength: 8)
            if pointer, !subjects(row).isEmpty {
                OpenInButton(palette: palette, places: { places(row) }) { subjects(row) }
            }
            if !row.values.isEmpty {
                Text(row.values)
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(palette.ink.opacity(0.75))
                    .lineLimit(1)
                    .fixedSize()
            }
            Text(row.pill)
                .font(.system(size: 10, weight: .semibold, design: .rounded))
                .foregroundStyle(hue(row.kind).mix(with: palette.ink, by: 0.25))
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Capsule().fill(hue(row.kind).opacity(colorScheme == .dark ? 0.22 : 0.15)))
                .fixedSize()
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .frame(height: Self.rowHeight - 2)
        .background(RoundedRectangle(cornerRadius: 10).fill(palette.ink.opacity(highlighted ? 0.09 : 0)))
    }

    /// The album's cover, round for an artist.
    private func cover(_ row: JumpRow) -> some View {
        let shape = row.kind == .artist ? AnyShape(Circle()) : AnyShape(RoundedRectangle(cornerRadius: 6))
        return Group {
            if let id = row.cover, let image = model.covers[id] {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
            } else {
                ZStack {
                    palette.ink.opacity(0.08)
                    Image(systemName: row.kind.symbol)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(palette.muted.opacity(0.7))
                }
            }
        }
        .frame(width: 34, height: 34)
        .clipShape(shape)
    }

    private var hints: some View {
        HStack(spacing: 13) {
            hint(["↩"], "play")
            hint(["⌘", "↩"], "show in library")
            hint(["⌥", "↩"], "add to queue")
            hint(["⇧", "↩"], "open in")
            Spacer(minLength: 0)
        }
        .opacity(0.62)
        .padding(.horizontal, 18)
        .frame(height: Self.hintsHeight)
    }

    private func hint(_ keys: [String], _ name: String) -> some View {
        HStack(spacing: 5) {
            HStack(spacing: 3) { ForEach(keys, id: \.self) { Keycap(text: $0, palette: palette) } }
            Text(name)
                .font(.system(size: 11, weight: .medium, design: .rounded))
                .foregroundStyle(palette.muted)
                .fixedSize()
        }
    }
}

/// The text field of Jump to. An AppKit field, since its field editor reports the arrows, Return with and without
/// Option, and Esc.
private struct JumpField: NSViewRepresentable {
    @Binding var text: String
    let focus: Int
    let palette: Palette
    let command: (JumpModel.Command) -> Bool

    static let font: NSFont = {
        let base = NSFont.systemFont(ofSize: 17, weight: .medium)
        return base.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: 17) } ?? base
    }()

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> FocusingField {
        let field = FocusingField(string: text)
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.usesSingleLineMode = true
        field.lineBreakMode = .byClipping
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.font = Self.font
        field.delegate = context.coordinator
        field.setAccessibilityLabel("Jump to")
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return field
    }

    func updateNSView(_ field: FocusingField, context: Context) {
        context.coordinator.parent = self
        if field.stringValue != text { field.stringValue = text }
        field.textColor = NSColor(palette.ink)
        field.placeholderAttributedString = NSAttributedString(
            string: "Song, album or artist",
            attributes: [.font: Self.font, .foregroundColor: NSColor(palette.muted).withAlphaComponent(0.55)]
        )
        guard context.coordinator.focused != focus else { return }
        context.coordinator.focused = focus
        field.focus()
    }

    /// Takes the keyboard once it is in the panel: on the first open, SwiftUI makes the field before it puts it in the
    /// window.
    final class FocusingField: NSTextField {
        private var wantsFocus = false

        func focus() {
            wantsFocus = true
            DispatchQueue.main.async { [weak self] in self?.focusInWindow() }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            focusInWindow()
        }

        private func focusInWindow() {
            guard wantsFocus, let window else { return }
            wantsFocus = false
            window.makeFirstResponder(self)
            currentEditor()?.selectAll(nil)
        }
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: JumpField
        var focused = 0

        init(_ parent: JumpField) { self.parent = parent }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            parent.text = field.stringValue
        }

        func control(_: NSControl, textView _: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.moveUp(_:)): parent.command(.up)
            case #selector(NSResponder.moveDown(_:)): parent.command(.down)
            case #selector(NSResponder.insertNewline(_:)): parent.command(.play)
            // ⌥↩
            case #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)): parent.command(.queue)
            case #selector(NSResponder.cancelOperation(_:)): parent.command(.close)
            default: false
            }
        }
    }
}

/// `--jump-render DIR`: Jump to with invented songs, empty, with results and with nothing found, in light and dark,
/// without starting the app.
@MainActor func renderJumpPreviews(to dir: String) {
    let songs: [(String, String, String, Int, Double?)] = [
        ("Paper Moon", "Mira Vale", "Night Garden", 4, 1), ("Lighthouse", "Mira Vale", "Night Garden", 2, 3),
        ("Paper Moon (Live)", "Mira Vale", "Live at the Harbour", 0, nil), ("Lighthouse", "June Harlow", "Forest Lights", 0, nil),
        ("Love Yourself Slowly", "June Harlow", "Forest Lights", 1, 6), ("Blue Delta Fever", "Dorian Sage", "Rivers", 0, nil),
        ("Valerie Street", "Dorian Sage", "Rivers", 0, nil), ("Summer Rain (feat. Ola Brennan)", "June Harlow", "Forest Lights", 0, nil),
    ]
    var albums: [MacAlbum] = []
    for (title, artist, album, _, _) in songs {
        let url = URL(fileURLWithPath: "/music/\(artist)/\(album)/\(title).m4a")
        let song = MacAlbum.Song(url: url, title: title, track: 0, disc: 1, duration: 200)
        if let at = albums.firstIndex(where: { $0.title == album && $0.artist == artist }) {
            let old = albums[at]
            albums[at] = MacAlbum(id: old.id, title: old.title, artist: old.artist, songs: old.songs + [song], untagged: false, added: old.added)
        } else {
            albums.append(MacAlbum(id: MacAlbum.id(artist: artist, album: album), title: album, artist: artist, songs: [song], untagged: false,
                                   added: Date()))
        }
    }
    albums.sort { ($0.artist, $0.title) < ($1.artist, $1.title) }
    var plays: [String: Int] = [:], played: [String: Date] = [:]
    for (title, artist, album, count, days) in songs {
        let path = URL(fileURLWithPath: "/music/\(artist)/\(album)/\(title).m4a").standardizedFileURL.path
        plays[path] = count
        if let days { played[path] = Date().addingTimeInterval(-days * 86400) }
    }
    let library = JumpLibrary.build(albums: albums, pending: 0, plays: plays, played: played)
    // Flat colours stand in for covers.
    let tones: [NSColor] = [.systemBrown, .systemGray, .systemTeal.blended(withFraction: 0.6, of: .gray) ?? .gray, .systemIndigo.blended(withFraction: 0.6, of: .gray) ?? .gray]
    var covers: [String: NSImage] = [:]
    for (i, album) in albums.enumerated() {
        covers[album.id] = NSImage(size: NSSize(width: 68, height: 68), flipped: false) { rect in
            tones[i % tones.count].setFill()
            rect.fill()
            return true
        }
    }
    for (name, query, selection) in [("jump-recent", "", 1), ("jump-results", "mira", 0), ("jump-typed", "lighthuose", 1), ("jump-none", "qqq", 0)] {
        for (scheme, backdrop) in [("light", Color(white: 0.85)), ("dark", Color(white: 0.12))] {
            let model = JumpModel()
            model.setCovers(covers)
            model.set(library, status: .ready)
            model.query = query
            if !model.rows.isEmpty { model.selection = selection }
            let view = JumpView(model: model)
                .frame(width: JumpPanel.size.width, height: JumpPanel.size.height)
                .background(backdrop)
                .environment(\.colorScheme, scheme == "dark" ? .dark : .light)
                .environment(\.renderingPreview, true)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 2
            if let image = renderer.nsImage, let tiff = image.tiffRepresentation,
               let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
                try? png.write(to: URL(fileURLWithPath: dir).appending(path: "\(name)-\(scheme).png"))
            }
        }
    }
}
