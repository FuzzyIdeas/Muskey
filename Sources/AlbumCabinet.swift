import AppKit
import Carbon.HIToolbox
import Combine
import CoreImage
import ImageIO
import SwiftUI

// MARK: Glass

/// Albums: the albums of the music folders in Settings > Library as a row of vinyl sleeves, the riffle of the iPhone's
/// vinyl cabinet, in the HUD's glass in place of the record and its keys. A drag or a two-finger scroll riffles through
/// the sleeves, ← and → step one album, and a click on the front sleeve or Return plays its album. A click on another
/// sleeve brings it to the front, and a right-click on a sleeve opens what else can be done with its album.
///
/// The glass grows to this size in both layouts, from where each layout keeps its glass: the wide glass grows down
/// from its top and the card grows up from its bottom. Escape or the ✕ closes Albums, and the glass shrinks back.
enum AlbumsGlass {
    /// As wide as the wide glass of Nothing playing, inside the HUD's panel.
    static let width: CGFloat = 880
    /// The row of the title, level with the HUD's ✕ in the top left corner.
    static let header: CGFloat = 38
    static let hints: CGFloat = 41
    static var height: CGFloat { header + CabinetLayout.height + 1 + hints }
    /// Room at the start of the title row for the HUD's ✕.
    static let closeInset: CGFloat = 40
    /// The space between the traffic lights of the library window and its title row.
    static let trafficLightsGap: CGFloat = 12
    /// The list of the artists in Artists, beside the riffle of the picked artist's albums, wide enough for a shelf of
    /// spines beside each name.
    static let artists: CGFloat = 290
    /// The column on the right of the grid, which keeps the rest: the songs of the album picked in Albums, and the
    /// upright riffle of the picked artist's albums in Artists.
    static let gridColumn: CGFloat = 260
    /// The list of Recents, in the middle of the glass.
    static let recents: CGFloat = 600
}

// MARK: Model

/// What Albums shows: every album in a riffle, the artists in a list beside a riffle of the picked artist's albums, the
/// songs that Muskey Player played last, the downloads that wait for Keep, the recordings of the microphone, the
/// albums hidden from the others, or the presets. 1 to 7 pick one, and Albums opens on the one that showed last. Hidden is
/// a tab only while an album is hidden. Presets comes after it, so the keys of the tabs go up from left to right.
enum LibraryView: String, CaseIterable, Identifiable {
    case albums, artists, recents, downloads, recordings, hidden, presets

    var id: String { rawValue }

    var title: String {
        switch self {
        case .albums: "Albums"
        case .artists: "Artists"
        case .recents: "Recents"
        case .downloads: "Downloads"
        case .recordings: "Recordings"
        case .hidden: "Hidden"
        case .presets: "Blends"
        }
    }

    /// The number key that shows it.
    var key: String {
        switch self {
        case .albums: "1"
        case .artists: "2"
        case .recents: "3"
        case .downloads: "4"
        case .recordings: "5"
        case .hidden: "6"
        case .presets: "7"
        }
    }

    /// The next one of `tabs` for Tab, and the one before for Shift-Tab.
    func next(_ by: Int, in tabs: [LibraryView] = allCases) -> LibraryView {
        guard let at = tabs.firstIndex(of: self) else { return tabs.first ?? self }
        return tabs[((at + by) % tabs.count + tabs.count) % tabs.count]
    }

    /// The riffle shows albums of the music folders: in Albums, in Artists and in Hidden.
    var albums: Bool { self == .albums || self == .artists || self == .hidden }
}

/// How Albums and Artists show the albums: a riffle of sleeves, or a grid of covers that scrolls. S switches it, as it
/// switches the HUD between Wide and Card, and the vinyl cabinet opens on the one that showed last.
enum LibraryLayout: String, CaseIterable, Identifiable {
    case riffle, grid

    var id: String { rawValue }

    var title: String {
        switch self {
        case .riffle: "Riffle"
        case .grid: "Grid"
        }
    }

    var symbol: String {
        switch self {
        case .riffle: "rectangle.stack"
        case .grid: "square.grid.3x3"
        }
    }

    /// Recordings show as a list where the albums show as a grid, so the grid's button names the list there.
    func symbol(in view: LibraryView) -> String { self == .grid && view == .recordings ? "list.bullet" : symbol }
    func title(in view: LibraryView) -> String { self == .grid && view == .recordings ? "List" : title }

    var other: LibraryLayout { self == .riffle ? .grid : .riffle }
}

/// The size of the grid's tiles. Five columns of covers or records fill the glass beside the column on its right, the
/// same in Albums and Artists, and ↑ and ↓ step a whole row.
enum CabinetGrid {
    static let columns = 5
    /// The side of a cover, and of the record of an artist.
    static let cover: CGFloat = 100
    /// Room around a tile for its highlight.
    static let inset: CGFloat = 6
    static var cell: CGFloat { cover + 2 * inset }
    static let spacing: CGFloat = 6
    static let rowSpacing: CGFloat = 10
}

/// The order of the riffle of every album: the orders that the tags and files give, the iPhone's Smart order of
/// familiar and new albums, and Random. S goes to the next one.
enum LibraryOrder: String, CaseIterable, Identifiable {
    case artist, title, added, smart, random

    var id: String { rawValue }

    var title: String {
        switch self {
        case .artist: "Artist"
        case .title: "Title"
        case .added: "Recently added"
        case .smart: "Smart"
        case .random: "Random"
        }
    }

    var next: LibraryOrder {
        let all = Self.allCases
        return all[(all.firstIndex(of: self)! + 1) % all.count]
    }
}

/// The order of the artists in the Artists view. S goes to the next one there.
enum ArtistOrder: String, CaseIterable, Identifiable {
    case name, albums, plays

    var id: String { rawValue }

    var title: String {
        switch self {
        case .name: "Name"
        case .albums: "Albums"
        case .plays: "Most played"
        }
    }

    var next: ArtistOrder {
        let all = Self.allCases
        return all[(all.firstIndex(of: self)! + 1) % all.count]
    }
}

/// An artist of the music folders with their albums by title. A folder of songs without tags is an artist of its own,
/// named after the folder, as on the iPhone.
struct LibraryArtist: Identifiable, Equatable {
    /// The name in lower case, as `MacAlbum.id` starts with it.
    let id: String
    let name: String
    let albums: [MacAlbum]
    /// How many times Muskey Player started the songs of the artist's albums (`SongPlays`), counted for Most played.
    var plays = 0
    /// The plays of each album, in the order of `albums`, counted for Most played.
    var albumPlays: [Int] = []
}

/// The album in front of the riffle, for the artist list, which only redraws the picked artist's record and shelf when
/// it changes, and not on each frame of the flow.
@MainActor final class PickedFront: ObservableObject {
    @Published private(set) var index = 0

    func set(_ index: Int) {
        if index != self.index { self.index = index }
    }
}

/// The albums of Albums, read from the music folders each time it opens, and read again while the tags of new files
/// are read, with the flow that riffles through them and their covers.
@MainActor final class AlbumCabinetModel: ObservableObject {
    enum Status: Equatable {
        case loading, noFolders, noSongs, ready
    }

    /// Every album that isn't hidden, by artist and then by title.
    @Published private(set) var albums: [MacAlbum] = []
    /// The albums hidden on this Mac, newest first, which Hidden shows and the other views leave out.
    @Published private(set) var hiddenAlbums: [MacAlbum] = []
    /// Every album read, the hidden ones included.
    private var allAlbums: [MacAlbum] = []
    /// The albums made from a YouTube playlist, by title, which Add to Playlist offers.
    private var playlistAlbums: [MacAlbum] = []
    /// When each hidden album was hidden, by its id.
    private var hiddenIDs = HiddenAlbums.all
    /// When each album of the top shelf was put there, by its id, from the lists that the iPhones, iPads and Apple TVs
    /// share (`AlbumMarks`).
    private var topIDs = AlbumMarks.marks.topTimes
    /// The same for the bottom shelf.
    private var bottomIDs = AlbumMarks.marks.bottomTimes
    /// The albums at the start of Albums that stand on the top shelf, behind the soft stop before the first album.
    @Published private(set) var shelfCount = 0
    /// Albums on a shelf or hidden whose songs a tag edit moved, by the path of a song after the edit, with the
    /// album's id before the edit. The album that holds that song after the next read takes its place on the shelf or
    /// among the hidden albums.
    private var markMoves: [String: String] = [:]
    /// An album put on a shelf, taken off it or shown again, which the riffle brings to the front where it went.
    private var revealingID: String?
    private var marksObserver: NSObjectProtocol?
    /// The albums of the riffle: every album in the order picked, or the albums of the artist picked.
    @Published private(set) var shown: [MacAlbum] = []
    @Published private(set) var artists: [LibraryArtist] = []
    /// The recordings of Recordings as albums of one song, newest first, read each time the library opens and when one
    /// is added or played.
    @Published private(set) var recordings: [MacAlbum] = []
    /// The ids of the recordings that weren't played yet, which are marked New.
    @Published private(set) var newRecordings: Set<String> = []
    /// The recordings were read once, so an empty Recordings says so instead of showing nothing while they're read.
    @Published private(set) var recordingsRead = false
    /// The id of the artist whose albums the Artists view shows.
    @Published private(set) var artist: String?
    @Published private(set) var status: Status = .loading
    /// Songs whose tags aren't read yet.
    @Published private(set) var pending = 0
    /// The front cover of the riffle is turned over to its songs, or on its way there or back, for the hints. Published
    /// only when it changes, unlike the turn itself, which the flow publishes on every frame.
    @Published private(set) var turned = false
    /// The file that Muskey Player plays, which the back of a turned cover marks.
    @Published var playing: URL?
    /// Muskey Player plays, and isn't paused: the bars on the song that plays move.
    @Published var playerPlays = false
    /// The songs that Muskey Player has, in the order it plays them: the path of each file, or the address of a link.
    /// While they are the songs of one album and no others, the back of its turned cover lists them in this order.
    @Published var playOrder: [String] = [] {
        didSet {
            // The same songs in another order, like a shuffle from the web remote: a save of the order before, or its
            // failure, no longer stands for the order that plays.
            guard playOrder != oldValue, Set(playOrder) == Set(oldValue), orderSaves.values.contains(where: { $0 != .saving }) else { return }
            orderSaves = orderSaves.filter { $0.value == .saving }
        }
    }
    /// The preset whose songs Muskey Player plays, by its id, which Presets marks.
    @Published var playingPreset: String?
    /// The preset that the arrows picked or that was clicked last, by its id, which Return plays and ⌘I edits.
    @Published var pickedPreset: String?
    /// The presets of this library. Renders and self-tests have their own.
    var presets = LibraryPresets.shared { didSet { watchPresets() } }
    private var presetsChange: AnyCancellable?
    /// Save order of an album, by its id: while it writes the order, once it wrote it, or after the write failed.
    @Published private(set) var orderSaves: [String: OrderSave] = [:]
    /// The song highlighted on the back of the turned cover, which ↑ and ↓ move and Return plays, or in the column of
    /// songs beside the grid of Albums, where ⌥↑ and ⌥↓ move it.
    @Published private(set) var backSelection: Int? {
        didSet {
            guard backSelection == nil, !backPicked.isEmpty || backAnchor != nil else { return }
            backPicked = []
            backAnchor = nil
        }
    }
    /// The songs picked with ⌘-click, ⇧-click or ⇧ and the arrows, which Take Out of Playlist and Add to Playlist act
    /// on. Empty while only the highlighted song is picked.
    @Published private(set) var backPicked: Set<Int> = []
    /// The song that ⇧-click and ⇧ with the arrows pick from.
    private var backAnchor: Int?
    /// Counts the keys heard for songs, so the back of a turned cover shows a key found while it shows.
    @Published private(set) var keysHeard = 0
    /// Counts the times that Jump to, Show in Library or a song that a person played picked an album or an artist, so
    /// the grids and the list of artists bring it to their middle, also when it was picked already and scrolled away.
    @Published private(set) var revealed = 0
    @Published var view = LibraryView(rawValue: UserDefaults.standard.string(forKey: "libraryView") ?? "") ?? .albums {
        didSet {
            guard view != oldValue else { return }
            flow.unflip()
            backSelection = nil
            if remembers { UserDefaults.standard.set(view.rawValue, forKey: "libraryView") }
            // The album in front stays in front: Artists opens on its artist.
            if view == .artists, oldValue == .albums, let album = frontAlbum { artist = Self.artistID(album) }
            if view == .recordings { readRecordings() }
            arrange(switching: true)
            log("albums: \(view.title) shown")
        }
    }
    @Published var layout = LibraryLayout(rawValue: UserDefaults.standard.string(forKey: "libraryLayout") ?? "") ?? .riffle {
        didSet {
            guard layout != oldValue else { return }
            // Another stage shows, with the cover in front on its front.
            flow.unflip()
            backSelection = nil
            if remembers { UserDefaults.standard.set(layout.rawValue, forKey: "libraryLayout") }
            // A riffle that still coasts stops where it would have settled, which the grid shows as the album picked.
            if !shown.isEmpty { flow.jump(to: flow.front) }
            if riffles { covers.request(shown, around: flow.front) }
            log("albums: \(layout.title) layout")
        }
    }
    @Published private(set) var order = LibraryOrder(rawValue: UserDefaults.standard.string(forKey: "libraryOrder") ?? "") ?? .artist
    @Published private(set) var artistOrder = ArtistOrder(rawValue: UserDefaults.standard.string(forKey: "artistOrder") ?? "") ?? .name
    /// The most plays of one album, which the tallest spine on the shelves of Most played stands for.
    private(set) var mostAlbumPlays = 1
    let pickedFront = PickedFront()
    let flow = CabinetFlow()
    let covers = CabinetCovers()
    /// The ids of the albums in the order of the last draw of Random, which holds while the tags of new files are read
    /// and until Random is picked again.
    private var drawn: [String] = []
    private var drawnAt = Date.distantPast
    /// The view and the order are kept for the next time, except in renders.
    fileprivate var remembers = true
    /// The album in front of the last riffle that showed.
    private var keptFront: String?
    /// Show in Library: the path of a song or an album folder whose album comes to the front once it is read.
    private var revealing: String?
    /// Show in Library for an artist of Jump to: the artist that Artists picks once the albums are read.
    private var pendingArtist: String?

    var play: (MacAlbum) -> Void = { _ in }
    /// Shuffle in an album's menu and on the back of its turned cover: the album plays in a smart shuffle
    /// (`SmartShuffle`). An album that Muskey Player plays already is shuffled from the song that plays, which plays on.
    var shuffle: (MacAlbum) -> Void = { _ in }
    /// Play in order on the back's Shuffle: the album that Muskey Player plays shuffled goes back to its own order, and
    /// the song that plays plays on.
    var playInOrder: (MacAlbum) -> Void = { _ in }
    /// A song on the back of a turned cover: the album plays from it.
    var playSong: (MacAlbum, Int) -> Void = { _, _ in }
    /// The key known for a song of an album, which the back of a turned cover shows beside it.
    var songKey: (MacAlbum, MacAlbum.Song) -> DetectedKey? = { _, _ in nil }
    /// The tempo known for a song of an album, which the back of a turned cover shows under it beside its length.
    var songTempo: (MacAlbum, MacAlbum.Song) -> Double? = { _, song in song.bpm }
    var queue: (MacAlbum, Bool) -> Void = { _, _ in }
    var queueable: () -> Bool = { false }
    var playPreset: (SongPreset) -> Void = { _ in }
    /// New preset, Edit preset, or songs added to a preset that aren't measured yet.
    var onEditPreset: (PresetSheetModel) -> Void = { _ in }
    /// What Add to preset did, for the pill.
    var onPresetNote: (String) -> Void = { _ in }
    var close: () -> Void = {}
    var openSettings: () -> Void = {}
    /// Take Out of Playlist (no playlist) and Add to Playlist on songs of an album.
    var onMoveSongs: (_ files: [URL], _ names: [String], _ from: MacAlbum, _ to: MacAlbum?, _ action: PlaylistSongs.Action) -> Void = { _, _, _, _, _ in }
    /// A menu of Albums opens or closes. While it shows, the keys over the HUD are let go, so Escape closes the menu
    /// instead of waiting for it to close and then closing Albums.
    var menuShown: (Bool) -> Void = { _ in }
    var log: (String) -> Void = { _ in }
    /// Edit Tags… on a sleeve: the tag sheet for the album's songs.
    var editTags: (MacAlbum) -> Void = { _ in }
    /// An image dropped or pasted on a sleeve: the cover of every song of the album.
    var setCover: (MacAlbum, Data) -> Void = { _, _ in }
    /// The albums are read while the library shows, and read again after a tag edit.
    private var isOpen = false
    static let redrawAfter: TimeInterval = 30 * 60
    private var tagsObserver: NSObjectProtocol?
    private var recordingsObserver: NSObjectProtocol?
    private var readingRecordings: Task<Void, Never>?

    /// Bumped on each open and close, so a read that started before stops.
    private var generation = 0
    private var reading: Task<Void, Never>?
    /// Albums whose covers may have changed since they were drawn.
    private var coversDue: Set<String> = []
    private var coversObserver: NSObjectProtocol?

    init() {
        // A tag edit renames albums and moves songs, so the albums are read again, with the album that was edited in
        // front under its new name.
        tagsObserver = NotificationCenter.default.addObserver(forName: TagEditMac.changed, object: nil, queue: .main) { [weak self] note in
            let done = note.object as? [TagEdit.Done] ?? []
            let moved = done.first?.to
            MainActor.assumeIsolated {
                self?.keepMarks(done)
                guard let self else { return }
                self.coversDue.formUnion(done.map { MacAlbum.id(artist: $0.after.albumArtist ?? $0.after.artist ?? "", album: $0.after.album ?? "") })
                // The tags of a song in Singles or Live name another album, so the shelf is found by its files.
                let edited = Set(done.flatMap { [$0.from.standardizedFileURL.path, $0.to.standardizedFileURL.path] })
                self.coversDue.formUnion(self.allAlbums.filter { $0.urls.contains { edited.contains($0.standardizedFileURL.path) } }.map(\.id))
                guard self.isOpen else { return }
                if let moved, self.view.albums { self.revealing = moved.standardizedFileURL.path }
                self.log("albums: read again after a tag edit")
                self.open()
            }
        }
        // An edit made on another device came with a sync and gave an album another cover.
        coversObserver = NotificationCenter.default.addObserver(forName: WebLibrary.coversChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.coversDue.formUnion(self.allAlbums.map(\.id))
                if self.isOpen { self.open() }
            }
        }
        // A recording that was added, recovered or played: Recordings lists it, or drops its New mark.
        recordingsObserver = NotificationCenter.default.addObserver(forName: RecordingShelf.changed, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isOpen else { return }
                self.readRecordings()
            }
        }
        // An iPhone, an iPad or an Apple TV put an album on a shelf, took one off, hid one or showed one again.
        marksObserver = NotificationCenter.default.addObserver(forName: AlbumMarks.changed, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.log("albums: the shelves or the hidden albums changed on another device")
                self.marksChanged()
            }
        }
        watchPresets()
        flow.onFront = { [weak self] front in self?.frontChanged(front) }
        flow.onFlip = { [weak self] id in self?.flipChanged(id) }
        covers.onReset = { [weak self] in
            guard let self, !shown.isEmpty, riffles else { return }
            covers.request(shown, around: flow.front)
        }
    }

    /// The tab, its count and the menus of the song lists show the presets, so they change with them.
    private func watchPresets() {
        presetsChange = presets.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }
    }

    /// Reads the albums, and reads them again every few seconds while tags of new files are read, for at most four
    /// minutes, or until Albums closes.
    func open() {
        isOpen = true
        readRecordings()
        // Smart draws again when the library opens after a while, with the first album of the draw in front, so the
        // albums added and played since then come up.
        let sinceDraw = Date().timeIntervalSince(drawnAt)
        if order == .smart, !drawn.isEmpty, sinceDraw > Self.redrawAfter {
            drawn = []
            arrange(switching: true, fromTop: true)
            log("albums: Smart drawn again after \(Int(sinceDraw / 60)) minutes")
        }
        generation += 1
        let generation = generation
        reading?.cancel()
        reading = Task { @MainActor [weak self] in
            var reads = 0
            while let self, generation == self.generation, !Task.isCancelled {
                guard !Preferences.shared.remoteFolders.isEmpty else {
                    apply([], pending: 0, noFolders: true)
                    return
                }
                let index = await WebRemote.shared.folderIndex()
                let read = await WebLibrary.shared.albumTags(index)
                let grouped = await Task.detached(priority: .userInitiated) { MacAlbums.group(index, tags: read.tags) }.value
                guard generation == self.generation else { return }
                apply(grouped, pending: read.pending, noFolders: false)
                refreshCovers()
                reads += 1
                guard read.pending > 0, reads < 120 else { return }
                try? await Task.sleep(for: .seconds(reads < 6 ? 0.5 : 2))
            }
        }
    }

    /// Reads the recordings off the main thread, with the ones that weren't played yet.
    func readRecordings() {
        readingRecordings?.cancel()
        readingRecordings = Task { @MainActor [weak self] in
            let (files, unplayed) = await Task.detached(priority: .userInitiated) { () -> ([RecordingFile], Set<String>) in
                let files = RecordingShelf.list()
                return (files, RecordingPlays.unplayed(files))
            }.value
            guard let self, !Task.isCancelled else { return }
            applyRecordings(files, unplayed: unplayed)
        }
    }

    /// New recordings keep the one in front where the flow stands still, as new albums do.
    private func applyRecordings(_ files: [RecordingFile], unplayed: Set<String>) {
        let read = files.map(RecordingShelf.album)
        let fresh = Set(files.filter { unplayed.contains($0.key) }.map { RecordingShelf.album($0).id })
        let first = !recordingsRead
        if first { recordingsRead = true }
        if fresh != newRecordings { newRecordings = fresh }
        guard read != recordings else {
            if view == .recordings, shown != read { arrange(switching: false) }
            return
        }
        RecordingSleeves.shared.forget(except: Set(files.map(\.url.standardizedFileURL.path)))
        let added = read.count - recordings.count
        recordings = read
        log("albums: \(read.count) recordings\(!first && added > 0 ? ", \(added) new" : "")")
        if view == .recordings { arrange(switching: false) }
    }

    /// Show in Library: Albums shows the album of a song or of an album folder, in front, once the tags of its songs
    /// are read.
    func reveal(_ url: URL) {
        revealing = url.standardizedFileURL.path
        if view != .albums { view = .albums }
        revealIfRead()
    }

    /// Show in Library for an artist of Jump to: Artists opens on the artist, once the albums are read, and the grid or
    /// the list of the artists shows them.
    func revealArtist(_ id: String) {
        pendingArtist = id
        if view != .artists { view = .artists } else { arrange(switching: true) }
    }

    /// Save in the tag sheet of an album that downloaded: the open view shows the album, by a file of it, or by its name
    /// when the library had every song of it. Albums and Artists keep their view, and Recents and Downloads, which never
    /// list the album, switch to Albums.
    func showSaved(_ file: URL?, album: String, artist: String, titles: [String]) {
        guard isOpen else { return }
        guard let path = file?.standardizedFileURL.path ?? MacAlbums.album(named: album, artist: artist, titles: titles, in: albums)?.songs.first?.url.standardizedFileURL.path
        else { return log("albums: \(album) isn't in the library to show after Save") }
        revealing = path
        if !view.albums { view = .albums } else { revealIfRead() }
        // An album that the library hasn't read yet shows once it is read.
        if revealing != nil, file != nil { open() }
    }

    /// A person played a song or an album (from Jump to, Recents, the phone or the tool): the riffle moves to its album
    /// as a click on its sleeve moves it, turning a turned cover back on the way, and the grid picks it and scrolls to it,
    /// also when it was picked already. The view stays as it is, so an album that it doesn't show (in Artists under
    /// another artist, or in Recents) leaves the library where it was. A turned cover of the same album stays turned,
    /// with the song that plays marked on it.
    func follow(_ url: URL) {
        guard isOpen, view.albums || view == .recordings else { return }
        let path = url.standardizedFileURL.path
        // A song of another artist: Artists picks that artist, as a click on their record does, and then the album.
        var switched = false
        if view == .artists, shownIndex(of: path) == nil, let other = albums.first(where: { Self.holds($0, path) }),
           artists.contains(where: { $0.id == Self.artistID(other) })
        {
            selectArtist(Self.artistID(other))
            switched = true
            log("albums: \(other.artist) picked for the song that plays")
        }
        guard let index = shownIndex(of: path) else {
            let place = switch view {
            case .albums: "Albums"
            case .recordings: "Recordings"
            case .hidden: "Hidden"
            default: "this artist's albums"
            }
            return log("albums: the album that plays isn't in \(place), so the library stays")
        }
        let album = shown[index]
        revealed &+= 1
        guard riffles else {
            log("albums: \(album.title) picked in the grid for the song that plays")
            return select(index)
        }
        // Another artist's riffle starts at its album, with nothing to glide through.
        if switched { return flow.jump(to: index) }
        // In front and standing still: nothing moves. A flow on its way to another album comes back to it.
        guard index != flow.front || flow.motion.mode != .idle else { return }
        log("albums: \(album.title) brought to the front for the song that plays")
        if flow.flippedID != album.id { flow.unflip(animated: true) }
        flow.goTo(index)
    }

    /// Jump to played an artist's songs: Artists picks the artist, as a click on their record does, and the grid or the
    /// list of the artists scrolls to them, also when they were picked already. Albums stays where it was, since an
    /// artist's songs span many albums.
    func followArtist(_ id: String) {
        guard isOpen, view == .artists, let artist = artists.first(where: { $0.id == id }) else { return }
        selectArtist(id)
        revealed &+= 1
        log("albums: \(artist.name) picked for the songs that play")
    }

    /// The album in `shown` of a song, or of an album folder, by its path, as Show in Library and Jump to find it.
    private func shownIndex(of path: String) -> Int? {
        shown.firstIndex { Self.holds($0, path) }
    }

    /// The album has the song, or songs inside the album folder, at `path`.
    private static func holds(_ album: MacAlbum, _ path: String) -> Bool {
        let folder = path.hasSuffix("/") ? path : path + "/"
        return album.songs.contains { let song = $0.url.standardizedFileURL.path; return song == path || song.hasPrefix(folder) }
    }

    private func revealIfRead() {
        guard let path = revealing, view.albums else { return }
        // A hidden album shows in Hidden, and an album shown again in Albums.
        if view != .artists, shownIndex(of: path) == nil {
            if view == .albums, hiddenAlbums.contains(where: { Self.holds($0, path) }) { return view = .hidden }
            if view == .hidden, albums.contains(where: { Self.holds($0, path) }) { return view = .albums }
        }
        // Artists picks the album's artist first, which arranges the riffle and comes back here.
        if view == .artists, shownIndex(of: path) == nil,
           let album = albums.first(where: { Self.holds($0, path) }), Self.artistID(album) != artist {
            return selectArtist(Self.artistID(album))
        }
        guard let index = shownIndex(of: path) else { return }
        revealing = nil
        revealed &+= 1
        log("albums: \(shown[index].title) shown from the library")
        if index != flow.front { flow.jump(to: index) }
    }

    func closed() {
        isOpen = false
        revealing = nil
        pendingArtist = nil
        generation += 1
        reading?.cancel()
        reading = nil
        flow.stop()
        flow.unflip()
    }

    /// The covers of albums that an edit changed are read again, once the albums hold the files as the edit left them.
    private func refreshCovers() {
        guard !coversDue.isEmpty else { return }
        covers.forget(coversDue)
        coversDue = []
        for album in shown where covers.showsTile(album.id) { covers.requestTile(album) }
        if riffles { covers.request(shown, around: flow.front) }
    }

    /// New albums keep the album in front where the flow stands still, and the new ones fill in around it.
    private func apply(_ grouped: [MacAlbum], pending: Int, noFolders: Bool) {
        let changed = grouped.map(\.id) != allAlbums.map(\.id)
        if pending < self.pending { covers.retryMissing() }
        self.pending = pending
        status = noFolders ? .noFolders : grouped.isEmpty ? (pending > 0 ? .loading : .noSongs) : .ready
        guard changed || grouped != allAlbums else { return }
        allAlbums = grouped
        playlistAlbums = MacPlaylistSongs.playlists(grouped)
        moveMarks()
        // The genres of new artists, for the Smart order's albums like the music played lately.
        if changed {
            let artists = grouped.filter { !$0.untagged }.map(\.artist)
            Task { @MainActor [weak self] in
                // Artists that came with a picture give their shelves without cover art a cover.
                guard await ArtistGenres.shared.fill(artists) > 0, let self else { return }
                covers.retryShelves(shown, around: flow.front, riffles: riffles)
            }
        }
        splitHidden()
        if changed { log("albums: \(grouped.count) albums, \(artists.count) artists, \(hiddenAlbums.count) hidden, \(pending) songs to read") }
        holdTurnForScreenshots()
    }

    /// The albums read, split into the ones that the views show and the hidden ones, with the artists of the first.
    /// Hidden goes back to Albums once nothing is hidden: at once after Unhide Album, and after a read only once every
    /// tag is read, since a hidden album can come with the tags of its songs.
    private func splitHidden(unhid: Bool = false) {
        let ids = hiddenIDs
        let visible = ids.isEmpty ? allAlbums : allAlbums.filter { ids[$0.id] == nil }
        let hidden = ids.isEmpty ? [] : allAlbums.filter { ids[$0.id] != nil }.sorted { ids[$0.id] ?? 0 > ids[$1.id] ?? 0 }
        if visible != albums { albums = visible }
        if hidden != hiddenAlbums { hiddenAlbums = hidden }
        setArtists(Self.sorted(Self.artists(of: visible), by: artistOrder))
        if view == .hidden, hidden.isEmpty, unhid || pending == 0 && status != .loading { return view = .albums }
        arrange(switching: false)
    }

    /// The views that show as tabs: every one, with Hidden only while an album is hidden or while it shows.
    var tabs: [LibraryView] {
        hiddenAlbums.isEmpty && view != .hidden ? LibraryView.allCases.filter { $0 != .hidden } : LibraryView.allCases
    }

    /// Hide Album and Unhide Album on a sleeve. An album shown again comes to the front of Albums when it was the last
    /// one in Hidden, and Hidden stays open on the next hidden album otherwise. In Albums, an album shown again comes
    /// into view where it went.
    func setHidden(_ album: MacAlbum, _ hidden: Bool) {
        HiddenAlbums.set(album.id, hidden: hidden, title: album.title, artist: album.artist)
        hiddenIDs = HiddenAlbums.all
        log("albums: \(album.title) \(hidden ? "hidden" : "shown again")")
        if !hidden, !allAlbums.contains(where: { hiddenIDs[$0.id] != nil }) {
            revealing = album.songs.first?.url.standardizedFileURL.path
        } else if !hidden, view == .albums {
            revealingID = album.id
        }
        splitHidden(unhid: !hidden)
    }

    /// The album hides an album of the music folders on this Mac.
    func isHidden(_ album: MacAlbum) -> Bool { hiddenIDs[album.id] != nil }

    /// Add to top shelf and Remove from top shelf on a sleeve: the album stands before the first album of Albums, newest
    /// next to the albums, or goes back among them, and the riffle brings it into view where it went.
    func setShelved(_ album: MacAlbum, _ on: Bool) {
        guard isShelved(album) != on else { return }
        AlbumMarks.change { $0.setTop(album.id, on, title: album.title, artist: album.artist) }
        moved(album, "\(on ? "put on" : "taken off") the top shelf")
    }

    /// Add to bottom shelf and Remove from bottom shelf, the same way after the last album of Albums.
    func setLowered(_ album: MacAlbum, _ on: Bool) {
        guard isLowered(album) != on else { return }
        AlbumMarks.change { $0.setBottom(album.id, on, title: album.title, artist: album.artist) }
        moved(album, "\(on ? "put on" : "taken off") the bottom shelf")
    }

    private func moved(_ album: MacAlbum, _ what: String) {
        topIDs = AlbumMarks.marks.topTimes
        bottomIDs = AlbumMarks.marks.bottomTimes
        log("albums: \(album.title) \(what)")
        if view == .albums { revealingID = album.id }
        arrange(switching: false)
    }

    /// The album stands on the top shelf of Albums.
    func isShelved(_ album: MacAlbum) -> Bool { topIDs[album.id] != nil }

    /// The album stands on the bottom shelf of Albums.
    func isLowered(_ album: MacAlbum) -> Bool { bottomIDs[album.id] != nil }

    /// Another device changed the shelves or the hidden albums: the views show them as they are now.
    func marksChanged() {
        let marks = AlbumMarks.marks
        let (top, bottom, hidden) = (marks.topTimes, marks.bottomTimes, marks.hiddenTimes)
        guard top != topIDs || bottom != bottomIDs || hidden != hiddenIDs else { return }
        let unhid = hiddenIDs.keys.contains { hidden[$0] == nil }
        topIDs = top
        bottomIDs = bottom
        hiddenIDs = hidden
        splitHidden(unhid: unhid)
    }

    /// A tag edit can give an album on a shelf or a hidden album another id, by its title or its artist, so the
    /// album that holds its songs after the edit takes its place once the albums are read again.
    private func keepMarks(_ done: [TagEdit.Done]) {
        guard !hiddenIDs.isEmpty || !topIDs.isEmpty || !bottomIDs.isEmpty else { return }
        for edit in done {
            let from = edit.from.standardizedFileURL.path
            guard let album = allAlbums.first(where: { Self.holds($0, from) }),
                  hiddenIDs[album.id] != nil || topIDs[album.id] != nil || bottomIDs[album.id] != nil
            else { continue }
            markMoves[edit.to.standardizedFileURL.path] = album.id
        }
    }

    private func moveMarks() {
        guard !markMoves.isEmpty else { return }
        for (path, old) in markMoves {
            guard let album = allAlbums.first(where: { Self.holds($0, path) }) else { continue }
            markMoves[path] = nil
            guard album.id != old else { continue }
            let keepOld = allAlbums.contains { $0.id == old }
            AlbumMarks.change { $0.carry(from: old, to: album.id, keepOld: keepOld) }
            log("albums: \(album.title) stays where it was after a tag edit")
        }
        let marks = AlbumMarks.marks
        hiddenIDs = marks.hiddenTimes
        topIDs = marks.topTimes
        bottomIDs = marks.bottomTimes
    }

    /// `--cover-flipped` holds the riffle's front cover turned over to its songs once the albums are read, and
    /// `--cover-flipped 0.4` holds it that share of the way over, for screenshots of the library window.
    private static let heldTurn: Double? = TestFlags.has("--cover-flipped")
        ? TestFlags.value("--cover-flipped").flatMap(Double.init) ?? 1 : nil
    private var turnHeld = false

    private func holdTurnForScreenshots() {
        guard let share = Self.heldTurn, !turnHeld, turns, let album = frontAlbum else { return }
        turnHeld = true
        flow.holdFlip(id: album.id, at: share)
        log(String(format: "albums: %@ held %.0f%% of the way over for --cover-flipped", album.title, share * 100))
    }

    /// The riffle gets the albums of the view, in its order. The album in front stays in front where it can: always
    /// after a switch of the view, the order or the artist, and only while the flow stands still after a read, so a
    /// riffle that goes on isn't moved under the pointer.
    private func arrange(switching: Bool, fromTop: Bool = false) {
        defer { revealIfRead() }
        // Recents has no riffle, and the album that was in front before it comes back after it. A recording or a hidden
        // album in front isn't kept for Albums, and Recordings and Hidden open on the newest one.
        let front = frontAlbum.map { (id: $0.id, shelf: shelf(of: $0)) }
        let here = view == .recordings || view == .hidden ? view : .albums
        if let front, front.shelf == .albums { keptFront = front.id }
        let current = front.flatMap { $0.shelf == here ? $0.id : nil }
        let frontID = fromTop ? nil : current ?? (switching && here == .albums ? keptFront : nil)
        if view == .artists, let id = pendingArtist, artists.contains(where: { $0.id == id }) {
            pendingArtist = nil
            artist = id
            revealed &+= 1
            log("albums: artist \(id) shown from Jump to")
        }
        if view == .artists, artist == nil || !artists.contains(where: { $0.id == artist }) { artist = artists.first?.id }
        // The albums of the top shelf stand before the others in Albums, oldest first, and the ones of the bottom shelf after
        // them, newest first, each behind a soft stop.
        let onShelf = view == .albums ? topShelf() : [], below = view == .albums ? bottomShelf() : []
        let next: [MacAlbum] = switch view {
        case .albums:
            onShelf + ordered(onShelf.isEmpty && below.isEmpty ? albums : albums.filter { topIDs[$0.id] == nil && bottomIDs[$0.id] == nil }) + below
        case .artists: artists.first { $0.id == artist }?.albums ?? []
        case .recordings: recordings
        case .hidden: hiddenAlbums
        case .recents, .downloads, .presets: []
        }
        if onShelf.count != shelfCount { shelfCount = onShelf.count }
        flow.setSoftStops(start: onShelf.count, end: below.count)
        // An album that moved to a shelf or back among the albums comes into view where it went.
        let reveal = revealingID.flatMap { id in next.firstIndex { $0.id == id } }
        if reveal != nil { revealingID = nil }
        let changed = next.map(\.id) != shown.map(\.id)
        guard changed || next != shown else { return }
        shown = next
        flow.setCount(next.count)
        if let reveal {
            flow.unflip(animated: true)
            if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion || !riffles { flow.jump(to: reveal) } else { flow.goTo(reveal, omega: 7) }
        } else if changed, switching || flow.idle {
            if let frontID, let index = next.firstIndex(where: { $0.id == frontID }) {
                if index != flow.front { flow.jump(to: index) }
            } else if switching, flow.front != start {
                flow.jump(to: start)
            }
        }
        // Another album where the turned one was, or the turned one gone: the front shows its cover.
        flow.unflip(unless: frontAlbum?.id)
        // The grid asks for its own covers, tile by tile.
        if riffles { covers.request(shown, around: flow.front) }
    }

    /// The albums of the top shelf that Albums shows, in the order that they were put there, the newest next to the
    /// albums.
    private func topShelf() -> [MacAlbum] {
        guard !topIDs.isEmpty else { return [] }
        return albums.filter { topIDs[$0.id] != nil }.sorted { topIDs[$0.id] ?? 0 < topIDs[$1.id] ?? 0 }
    }

    /// The albums of the bottom shelf that Albums shows, the newest next to the albums.
    private func bottomShelf() -> [MacAlbum] {
        guard !bottomIDs.isEmpty else { return [] }
        return albums.filter { bottomIDs[$0.id] != nil }.sorted { bottomIDs[$0.id] ?? 0 > bottomIDs[$1.id] ?? 0 }
    }

    /// The first album after the top shelf, where Albums starts.
    var start: Int { view == .albums ? shelfCount : 0 }

    /// Where an album stands: in Recordings, in Hidden, or with the albums of Albums and Artists.
    private func shelf(of album: MacAlbum) -> LibraryView {
        RecordingShelf.isRecording(album) ? .recordings : isHidden(album) ? .hidden : .albums
    }

    /// The albums show in a riffle: in the riffle layout, and beside the grid of Artists, whose riffle stands upright.
    var riffles: Bool { layout == .riffle || view == .artists }

    /// The albums in the order picked. The albums of both shelves stay out of the draws, so they only come up from their
    /// shelf.
    private func ordered(_ albums: [MacAlbum]) -> [MacAlbum] {
        switch order {
        case .artist:
            return albums
        case .title:
            return albums.sorted { a, b in
                let titles = a.title.localizedStandardCompare(b.title)
                return titles != .orderedSame ? titles == .orderedAscending : a.artist.localizedStandardCompare(b.artist) == .orderedAscending
            }
        case .added:
            return albums.sorted { $0.added > $1.added }
        case .smart, .random:
            if drawn.isEmpty {
                drawnAt = Date()
                if order == .smart {
                    let recents = SongPlays.recentDates(), now = Date()
                    drawn = SmartOrder.arrange(albums, signals: { SongPlays.signals(of: $0, recents: recents, now: now) }, now: now).map(\.id)
                } else {
                    drawn = albums.shuffled().map(\.id)
                }
            }
            // Albums that the draw didn't have, as while tags are read, come after it.
            let byID = Dictionary(albums.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let known = Set(drawn)
            return drawn.compactMap { byID[$0] } + albums.filter { !known.contains($0.id) }
        }
    }

    /// Picks an order of the riffle, kept for the next time. Smart and Random draw again each time they are picked.
    func setOrder(_ order: LibraryOrder) {
        let draws = order == .smart || order == .random
        if draws { drawn = [] }
        let changed = order != self.order
        self.order = order
        if remembers { UserDefaults.standard.set(order.rawValue, forKey: "libraryOrder") }
        log("albums: ordered by \(order.title)")
        arrange(switching: true)
        // A new draw puts another album in front.
        if !changed || draws, flow.front != start { flow.jump(to: start) }
    }

    /// Picks an order of the artists, kept for the next time. The artist picked stays picked, and the list keeps it in
    /// sight.
    func setArtistOrder(_ order: ArtistOrder) {
        artistOrder = order
        if remembers { UserDefaults.standard.set(order.rawValue, forKey: "artistOrder") }
        log("albums: artists ordered by \(order.title)")
        setArtists(Self.sorted(artists, by: order))
    }

    private func setArtists(_ list: [LibraryArtist]) {
        mostAlbumPlays = max(1, list.lazy.flatMap(\.albumPlays).max() ?? 1)
        artists = list
    }

    /// Picks the artist, when another one is picked, and brings their album at `index` to the front, for a click on a
    /// spine of a shelf.
    func showAlbum(_ index: Int, of id: String) {
        if id != artist { selectArtist(id) }
        guard view == .artists, shown.indices.contains(index), index != flow.front else { return }
        flow.jump(to: index)
    }

    /// Plays of each album for renders, which have no plays to count.
    static var renderPlays: ((MacAlbum) -> Int)?

    /// The artists in `order`, with their plays counted again for Most played.
    static func sorted(_ artists: [LibraryArtist], by order: ArtistOrder) -> [LibraryArtist] {
        let byName = { (a: LibraryArtist, b: LibraryArtist) in a.name.localizedStandardCompare(b.name) == .orderedAscending }
        switch order {
        case .name:
            return artists.sorted(by: byName)
        case .albums:
            return artists.sorted { $0.albums.count != $1.albums.count ? $0.albums.count > $1.albums.count : byName($0, $1) }
        case .plays:
            let recents = SongPlays.recentPaths()
            let counted = artists.map { artist in
                var artist = artist
                artist.albumPlays = artist.albums.map { renderPlays?($0) ?? SongPlays.of($0, recents: recents) }
                artist.plays = artist.albumPlays.reduce(0, +)
                return artist
            }
            return counted.sorted { $0.plays != $1.plays ? $0.plays > $1.plays : byName($0, $1) }
        }
    }

    /// The orders in a menu under the button of the order, at `frame` in the window, with a check on the one in use:
    /// the orders of the artists in the Artists view, the orders of the albums elsewhere.
    /// The frame of the order button in its window, where the menu of the orders opens for O.
    var orderFrame: CGRect?

    func orderMenu(under frame: CGRect?, in host: NSView? = nil) {
        guard let view = host ?? NSApp.currentEvent?.window?.contentView else { return }
        let menu = NSMenu()
        menu.autoenablesItems = false
        // The number keys pick an order while the menu is open, shown as keycaps on the right of the items.
        if self.view == .artists {
            for (index, order) in ArtistOrder.allCases.enumerated() {
                let item = NSMenuItem(title: order.title, action: #selector(CabinetOrderTarget.pick(_:)), keyEquivalent: "\(index + 1)")
                item.keyEquivalentModifierMask = []
                let target = CabinetOrderTarget(artistOrder: order, model: self)
                item.target = target
                item.representedObject = target
                item.state = order == artistOrder ? .on : .off
                menu.addItem(item)
            }
        }
        for (index, order) in LibraryOrder.allCases.enumerated() where self.view != .artists {
            let item = NSMenuItem(title: order.title, action: #selector(CabinetOrderTarget.pick(_:)), keyEquivalent: "\(index + 1)")
            item.keyEquivalentModifierMask = []
            let target = CabinetOrderTarget(order: order, model: self)
            item.target = target
            item.representedObject = target
            item.state = order == self.order ? .on : .off
            menu.addItem(item)
        }
        let at = frame.map { NSPoint(x: $0.minX, y: view.isFlipped ? $0.maxY + 4 : view.bounds.height - $0.maxY - 4) } ?? view.convert(NSApp.currentEvent?.locationInWindow ?? .zero, from: nil)
        menuShown(true)
        menu.popUp(positioning: nil, at: at, in: view)
        menuShown(false)
    }

    func selectArtist(_ id: String) {
        guard id != artist, let picked = artists.first(where: { $0.id == id }) else { return }
        artist = id
        log("albums: artist \(picked.name) with \(picked.albums.count) albums")
        arrange(switching: true)
    }

    /// The artist before or after the one picked, for ↑ and ↓.
    func stepArtist(_ by: Int) {
        guard !artists.isEmpty else { return }
        let at = artists.firstIndex { $0.id == artist } ?? 0
        selectArtist(artists[min(max(at + by, 0), artists.count - 1)].id)
    }

    static func artistID(_ album: MacAlbum) -> String { album.artist.lowercased() }

    /// The artists of the albums, in the order of the albums, which is by artist.
    static func artists(of albums: [MacAlbum]) -> [LibraryArtist] {
        var order: [String] = []
        var byID: [String: (name: String, albums: [MacAlbum])] = [:]
        for album in albums {
            let id = artistID(album)
            if byID[id] == nil {
                order.append(id)
                byID[id] = (album.artist, [])
            }
            byID[id]?.albums.append(album)
        }
        return order.compactMap { id in byID[id].map { LibraryArtist(id: id, name: $0.name, albums: $0.albums) } }
    }

    private func frontChanged(_ front: Int) {
        pickedFront.set(front)
        flow.unflip(unless: frontAlbum?.id)
        // The column of songs beside the grid shows another album, with no song highlighted.
        if listsSongs, backSelection != nil { backSelection = nil }
        if riffles { covers.request(shown, around: front) }
        if let album = frontAlbum { log("albums: \(album.title) in front, \(front + 1) of \(shown.count)") }
    }

    var frontAlbum: MacAlbum? { shown.indices.contains(flow.front) ? shown[flow.front] : nil }

    func step(_ by: Int) {
        // The turned cover turns back while the flow moves on.
        flow.unflip(animated: true)
        flow.step(by, reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    }

    /// A click on a sleeve that isn't in front brings it there, and turns a turned cover back on the way.
    func bringToFront(_ index: Int) {
        guard shown.indices.contains(index), index != flow.front else { return }
        flow.unflip(animated: true)
        flow.goTo(index)
    }

    // MARK: Turning the front cover

    /// The front cover of a riffle turns over to its album's songs: in the row of the riffle layout with a swipe up or
    /// down, and in the upright riffle beside the grid of Artists with a swipe left or right. The grid of Albums has no
    /// riffle.
    var turns: Bool { ((view == .albums || view == .hidden) && layout == .riffle) || view == .artists }

    /// What a press or a swipe that starts at `p` on a stage of `layout` can do, as on the iPhone: turn the front cover
    /// over while the flow stands on it, turn the turned cover back from its heading, scroll or play the list under that
    /// heading, or riffle from the stacks. A cover still on its way over can be caught anywhere, since its list doesn't
    /// take clicks yet.
    func zone(at p: CGPoint, in layout: CabinetLayout) -> SleeveFlowZone {
        guard turns else { return .outside }
        let rect = layout.front
        guard rect.contains(p) else { return .outside }
        if flippedAlbum != nil {
            let inside = CGPoint(x: p.x - rect.minX, y: p.y - rect.minY)
            // The buttons of the heading take their own clicks, as the list under it does.
            if flow.backReady, flow.backButtons.values.contains(where: { $0.insetBy(dx: -2, dy: -2).contains(inside) }) { return .back }
            return !flow.backReady || inside.y < flow.backHeading ? .backHeading : .back
        }
        return abs(flow.pos - Double(flow.front)) < 0.3 ? .front : .outside
    }

    /// The album whose cover is turned over, while it is the album in front.
    var flippedAlbum: MacAlbum? {
        guard let id = flow.flippedID, let album = frontAlbum, album.id == id else { return nil }
        return album
    }

    /// T turns the front cover over to its songs, and back to its cover. False where covers don't turn.
    @discardableResult
    func toggleBack() -> Bool {
        guard turns, let album = frontAlbum else { return false }
        if flippedAlbum != nil, flow.headsToBack {
            flow.showBack(false, id: nil)
        } else {
            flow.settle()
            flow.showBack(true, id: album.id)
        }
        return true
    }

    /// The keys of a turned cover: Escape and T turn it back, ↑ and ↓ move the highlight on its songs, and Return plays
    /// the album from the highlighted song. Returns false for the other keys, and for every key while no cover is turned.
    /// Beside the grid of Albums, the keys of its column of songs.
    /// With `extend`, ⇧↑ and ⇧↓ pick every song from the one picked first to the highlighted one.
    func handleBackKey(_ code: Int, extend: Bool = false) -> Bool {
        if listsSongs { return extend ? false : handleSongsKey(code) }
        guard let album = flippedAlbum, flow.headsToBack else { return false }
        if extend, code != kVK_UpArrow, code != kVK_DownArrow { return false }
        switch code {
        case kVK_Escape, kVK_ANSI_T:
            flow.showBack(false, id: nil)
        case kVK_UpArrow, kVK_DownArrow:
            guard !album.songs.isEmpty else { return true }
            moveHighlight(code == kVK_DownArrow ? 1 : -1, in: album, extend: extend)
        case kVK_Return, kVK_ANSI_KeypadEnter:
            // With no song highlighted, Return plays the album, as it does on the cover.
            guard let index = backSelection else { return false }
            playBackSong(index)
        default:
            return false
        }
        return true
    }

    /// The grid of Albums lists the songs of the album picked in a column on its right.
    var listsSongs: Bool { (view == .albums || view == .hidden) && layout == .grid }

    /// The album whose songs show: on the back of the turned cover, or in the column beside the grid of Albums.
    var songsAlbum: MacAlbum? { listsSongs ? frontAlbum : flippedAlbum }

    /// ⌥↑ and ⌥↓ beside the grid of Albums, whose ↑ and ↓ step its rows: the highlight moves on the songs of the album
    /// picked, from the first or the last song while none is highlighted.
    /// With `extend`, ⌥⇧↑ and ⌥⇧↓ pick every song from the one picked first to the highlighted one.
    func stepSong(_ by: Int, extend: Bool = false) {
        guard listsSongs, let album = frontAlbum, !album.songs.isEmpty else { return }
        moveHighlight(by, in: album, extend: extend)
    }

    /// The highlight moves on the songs of `album`, from the first or the last song while none is highlighted. With
    /// `extend` the songs from the one picked first to the highlighted one are picked, and without it only the
    /// highlighted one.
    /// The highlight follows the rows as they are listed, which is the order that Muskey Player plays a shuffled album
    /// in.
    private func moveHighlight(_ by: Int, in album: MacAlbum, extend: Bool) {
        let rows = listedOrder(of: album)
        let at = backSelection.flatMap { rows.firstIndex(of: $0) } ?? (by > 0 ? -1 : rows.count)
        let next = rows[min(max(at + by, 0), rows.count - 1)]
        let anchor = extend ? backAnchor ?? backSelection ?? next : nil
        backSelection = next
        backAnchor = anchor
        backPicked = anchor.map { Self.span(from: $0, to: next, in: rows) } ?? []
    }

    /// The songs listed from `a` to `b`, both included, by their places in the album.
    private static func span(from a: Int, to b: Int, in rows: [Int]) -> Set<Int> {
        guard let i = rows.firstIndex(of: a), let j = rows.firstIndex(of: b) else { return [b] }
        return Set(rows[min(i, j) ... max(i, j)])
    }

    /// The songs that the menu of the song list acts on: the ones picked, or the highlighted one.
    var pickedSongs: Set<Int> { backPicked.isEmpty ? backSelection.map { [$0] } ?? [] : backPicked }

    /// ⌘-click picks a song or takes it out of the songs picked, ⇧-click picks every song from the last one clicked to
    /// it, and ⇧⌘-click adds those to the songs picked. Neither plays.
    func pickSong(_ index: Int, toggle: Bool, range: Bool) {
        guard let album = songsAlbum, album.songs.indices.contains(index) else { return }
        var picked = pickedSongs
        var anchor = index
        if range {
            anchor = backAnchor ?? backSelection ?? index
            let span = Self.span(from: anchor, to: index, in: listedOrder(of: album))
            picked = toggle ? picked.union(span) : span
        } else if picked.contains(index) {
            picked.remove(index)
        } else {
            picked.insert(index)
        }
        guard !picked.isEmpty else {
            backSelection = nil
            return
        }
        backSelection = index
        backPicked = picked
        backAnchor = anchor
        log("albums: \(picked.count) songs of \(album.title) picked")
    }

    /// The songs that a right-click on `index` acts on: the songs picked when it is one of them, else that song alone.
    func songsFor(menuAt index: Int) -> [Int] {
        let picked = pickedSongs
        return picked.contains(index) ? picked.sorted() : [index]
    }

    /// The albums made from a YouTube playlist that Add to Playlist offers for the songs of `album`, without the hidden ones.
    func playlists(except album: MacAlbum) -> [MacAlbum] { playlistAlbums.filter { $0.id != album.id && !isHidden($0) } }

    /// Take Out of Playlist (with no `to`), Add to Playlist or Move to Playlist, on songs of the album whose songs show.
    func moveSongs(_ indices: [Int], of album: MacAlbum, to playlist: MacAlbum?, action: PlaylistSongs.Action) {
        let songs = indices.filter(album.songs.indices.contains).map { album.songs[$0] }
        guard !songs.isEmpty else { return }
        log("albums: \(songs.count) songs of \(album.title): \(action.rawValue) \(playlist?.title ?? "")")
        onMoveSongs(songs.map(\.url), songs.map(\.title), album, playlist, action)
        if action != .add { backSelection = nil }
    }

    /// Every album of the library, the hidden ones too, which Take Out of Playlist looks through for another copy.
    var libraryAlbums: [MacAlbum] { allAlbums }

    /// The keys of the column of songs beside the grid of Albums while a song is highlighted: Return plays the album
    /// from it, and Escape takes the highlight away. Without a highlight, Return plays the album, as in the grid.
    private func handleSongsKey(_ code: Int) -> Bool {
        guard let index = backSelection else { return false }
        switch code {
        case kVK_Return, kVK_ANSI_KeypadEnter: playBackSong(index)
        case kVK_Escape: backSelection = nil
        default: return false
        }
        return true
    }

    /// A key was heard for a song, which the back of a turned cover lists.
    func keyHeard() { keysHeard &+= 1 }

    /// A song on the back of the turned cover, or in the column beside the grid of Albums, plays its album from it.
    func playBackSong(_ index: Int) {
        guard let album = songsAlbum, album.songs.indices.contains(index) else { return }
        backSelection = index
        backPicked = []
        backAnchor = index
        log("albums: song \(index + 1) of \(album.title) plays from \(listsSongs ? "the column beside the grid" : "the back of its cover")")
        playSong(album, index)
    }

    // MARK: Shuffle

    /// What Save order shows: offered while the album plays shuffled, then while it writes, or after the write failed.
    /// `saved` hides it from the write until the album is read again with its new order.
    enum OrderSave: Equatable {
        case offered, saving, saved, failed
    }

    /// The places in `album.songs` in the order that Muskey Player plays them, while it has the album's songs and no
    /// others. Nil for an album of one song.
    func playOrder(of album: MacAlbum) -> [Int]? {
        Self.order(of: album.songs.map(\.url), playing: playOrder)
    }

    /// The order that Muskey Player plays the album in, while it differs from the album's own.
    func shuffledOrder(of album: MacAlbum) -> [Int]? {
        guard let order = playOrder(of: album), order != Array(order.indices) else { return nil }
        return order
    }

    /// The places in `album.songs` in the order that its rows are listed: the order of a shuffle that plays, or the
    /// album's own.
    func listedOrder(of album: MacAlbum) -> [Int] {
        shuffledOrder(of: album) ?? Array(album.songs.indices)
    }

    /// The places of `urls` in the order of `playing`, which holds the path of each file that Muskey Player has. Nil
    /// unless it holds each of them once and nothing else, or for fewer than two songs.
    nonisolated static func order(of urls: [URL], playing: [String]) -> [Int]? {
        guard urls.count > 1, playing.count == urls.count else { return nil }
        var at: [String: Int] = [:]
        for (i, url) in urls.enumerated() { at[url.standardizedFileURL.path] = i }
        guard at.count == urls.count else { return nil }
        var seen = Set<Int>()
        var order: [Int] = []
        for path in playing {
            guard let i = at[path], seen.insert(i).inserted else { return nil }
            order.append(i)
        }
        return order
    }

    /// The album has songs to shuffle: two or more, and it isn't a recording.
    func shuffles(_ album: MacAlbum) -> Bool { album.songs.count > 1 && !RecordingShelf.isRecording(album) }

    /// Save order beside the artist on the back of a turned cover: only for an album of the tags or of a folder that
    /// plays in a shuffled order, never for Singles and Live, whose songs belong to different albums, or a recording.
    func orderSave(_ album: MacAlbum) -> OrderSave? {
        guard album.shelf == nil, shuffles(album), shuffledOrder(of: album) != nil else { return nil }
        switch orderSaves[album.id] {
        case .saved?: return nil
        case let state?: return state
        case nil: return .offered
        }
    }

    /// Shuffle, from an album's menu or the back of its turned cover: a new smart shuffle each time. The order lasts
    /// while it plays and is never saved, unless Save order writes it into the album.
    func shuffleSongs(of album: MacAlbum) {
        guard shuffles(album) else { return }
        orderSaves[album.id] = nil
        shuffle(album)
    }

    /// Play in order on the back's Shuffle: the album plays in its own order again, from the song that plays.
    func playSongsInOrder(of album: MacAlbum) {
        guard shuffledOrder(of: album) != nil else { return }
        orderSaves[album.id] = nil
        log("albums: \(album.title) plays in its own order again")
        playInOrder(album)
    }

    /// Save order: the order that the album plays in becomes its own, written into its songs as track numbers 1…n.
    /// Songs of several discs all go on disc 1, or the discs would keep their order. The library reads the album again
    /// after the write, in its new order, and the queue follows the songs that a new track number moved.
    func saveOrder(of album: MacAlbum) {
        guard let state = orderSave(album), state != .saving, let order = shuffledOrder(of: album) else { return }
        let urls = order.map { album.songs[$0].url }
        let discs = Set(album.songs.map(\.disc)).count > 1
        orderSaves[album.id] = .saving
        log("albums: saving the shuffled order of \(album.title) (\(urls.count) songs\(discs ? ", on one disc" : ""))")
        Task { @MainActor [weak self] in
            let result = await TagEdit.apply(TagEdit.order(urls, oneDisc: discs))
            guard let self, orderSaves[album.id] == .saving else { return }
            orderSaves[album.id] = result.failed.isEmpty ? .saved : .failed
            log(result.failed.isEmpty ? "albums: the order of \(album.title) was saved"
                : "albums: saving the order of \(album.title) failed for \(result.failed.count) of \(urls.count) songs")
        }
    }

    private func flipChanged(_ id: String?) {
        backSelection = nil
        if turned != (id != nil) { turned = id != nil }
        if let id, let album = shown.first(where: { $0.id == id }) {
            log("albums: \(album.title) turned over to its songs")
        } else if id == nil {
            log("albums: the cover is back on its front")
        }
    }

    func playFront() {
        guard let album = frontAlbum else { return }
        play(album)
    }

    /// The grid's selection is the album in front, so Return, Show in Library and a switch back to the riffle keep it.
    func select(_ index: Int) {
        guard shown.indices.contains(index), index != flow.front else { return }
        flow.jump(to: index)
    }

    /// A click on a tile picks its album, and a click on the album picked plays it, as on the riffle's front sleeve.
    func gridClick(_ index: Int) {
        guard shown.indices.contains(index) else { return }
        if index == flow.front { return playFront() }
        log("albums: click picks album \(index + 1) in the grid")
        select(index)
    }

    /// ← and → in the grid step one album, ↑ and ↓ a row.
    func gridStep(_ by: Int) {
        guard !shown.isEmpty else { return }
        select(min(max(flow.front + by, 0), shown.count - 1))
    }

    /// What else can be done with an album, on a right-click on its sleeve.
    func menu(for index: Int, event: NSEvent, in view: NSView) {
        guard shown.indices.contains(index) else { return }
        let album = shown[index]
        let menu = NSMenu()
        menu.autoenablesItems = false
        let target = CabinetMenuTarget(album: album, model: self)
        func item(_ title: String, _ action: Selector) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = target
            item.representedObject = target
            menu.addItem(item)
        }
        item("Play", #selector(CabinetMenuTarget.play))
        if album.songs.count > 1, !RecordingShelf.isRecording(album) { item("Shuffle", #selector(CabinetMenuTarget.shuffle)) }
        if queueable() {
            item("Play Next", #selector(CabinetMenuTarget.playNext))
            item("Add to Queue", #selector(CabinetMenuTarget.addToQueue))
        }
        menu.addItem(.separator())
        // A recording has no tags or links of an album to edit or open.
        let recording = RecordingShelf.isRecording(album)
        if !recording {
            item("Edit Tags…", #selector(CabinetMenuTarget.editTags))
            menu.items.last?.keyEquivalent = "i"
            menu.items.last?.keyEquivalentModifierMask = .command
        }
        item("Show in Finder", #selector(CabinetMenuTarget.showInFinder))
        // An album added from a playlist link can get the songs added to the playlist later.
        if !recording, let link = album.source, PlaylistFeed.playlistID(of: link) != nil,
           PlaylistSyncer.relativeFolder(of: album.songs.map(\.url)) != nil
        {
            let syncer = PlaylistSyncer.shared
            menu.addItem(.separator())
            item("Sync from YouTube Playlist", #selector(CabinetMenuTarget.toggleSync))
            menu.items.last?.state = syncer.playlist(link) != nil ? .on : .off
            if syncer.playlist(link) != nil {
                item("Sync Now", #selector(CabinetMenuTarget.syncNow))
                menu.items.last?.isEnabled = !syncer.isSyncing(link)
            }
        }
        if !recording {
            menu.addItem(.separator())
            menu.addItem(presetItem(for: album))
            let subjects = OpenIn.album(album)
            if let openIn = OutLinkMenu.item(subjects, places: OutLinkMenu.places(subjects, besides: album)) { menu.addItem(openIn) }
        }
        // A hidden album leaves Albums and Artists for Hidden, until it is shown again, and only Unhide Album takes it
        // from there.
        if !recording {
            menu.addItem(.separator())
            if !isHidden(album) {
                item(isShelved(album) ? "Remove from top shelf" : "Add to top shelf", #selector(CabinetMenuTarget.toggleShelved))
                item(isLowered(album) ? "Remove from bottom shelf" : "Add to bottom shelf", #selector(CabinetMenuTarget.toggleLowered))
            }
            item(isHidden(album) ? "Unhide Album" : "Hide Album", #selector(CabinetMenuTarget.toggleHidden))
        }
        menuShown(true)
        NSMenu.popUpContextMenu(menu, with: event, for: view)
        menuShown(false)
    }
}

/// The target of an item of the order menu, kept alive by its item.
private final class CabinetOrderTarget: NSObject {
    let order: LibraryOrder?
    let artistOrder: ArtistOrder?
    weak var model: AlbumCabinetModel?

    init(order: LibraryOrder, model: AlbumCabinetModel) {
        self.order = order
        artistOrder = nil
        self.model = model
    }

    init(artistOrder: ArtistOrder, model: AlbumCabinetModel) {
        order = nil
        self.artistOrder = artistOrder
        self.model = model
    }

    @objc func pick(_: Any?) {
        MainActor.assumeIsolated {
            if let order { model?.setOrder(order) }
            if let artistOrder { model?.setArtistOrder(artistOrder) }
        }
    }
}

/// The target of the items of a sleeve's menu, kept alive by the items that point at it.
private final class CabinetMenuTarget: NSObject {
    let album: MacAlbum
    weak var model: AlbumCabinetModel?

    init(album: MacAlbum, model: AlbumCabinetModel) {
        self.album = album
        self.model = model
    }

    @objc func play() { MainActor.assumeIsolated { model?.play(album) } }
    @objc func shuffle() { MainActor.assumeIsolated { model?.shuffleSongs(of: album) } }
    @objc func playNext() { MainActor.assumeIsolated { model?.queue(album, true) } }
    @objc func addToQueue() { MainActor.assumeIsolated { model?.queue(album, false) } }
    @objc func showInFinder() { NSWorkspace.shared.activateFileViewerSelecting(Array(album.urls.prefix(1))) }
    @objc func editTags() { MainActor.assumeIsolated { model?.editTags(album) } }
    @objc func toggleHidden() {
        MainActor.assumeIsolated {
            guard let model else { return }
            model.setHidden(album, !model.isHidden(album))
        }
    }

    @objc func toggleShelved() {
        MainActor.assumeIsolated {
            guard let model else { return }
            model.setShelved(album, !model.isShelved(album))
        }
    }

    @objc func toggleLowered() {
        MainActor.assumeIsolated {
            guard let model else { return }
            model.setLowered(album, !model.isLowered(album))
        }
    }

    @objc func toggleSync() {
        MainActor.assumeIsolated {
            guard let link = album.source, let folder = PlaylistSyncer.relativeFolder(of: album.songs.map(\.url)) else { return }
            if PlaylistSyncer.shared.playlist(link) != nil {
                PlaylistSyncer.shared.disable(link: link)
            } else {
                PlaylistSyncer.shared.enable(link: link, album: album.title, artist: album.artist, folder: folder, shown: true)
            }
        }
    }

    @objc func syncNow() {
        MainActor.assumeIsolated {
            guard let link = album.source else { return }
            PlaylistSyncer.shared.sync(link, shown: true)
        }
    }
}

// MARK: Flow

/// The flow's position, moved by the pointer and by a display link while it coasts or springs, with a tick of the
/// trackpad for each sleeve that passes the front, and the turn of the front cover over to its album's songs, which the
/// same display link springs.
@MainActor final class CabinetFlow: ObservableObject {
    @Published private(set) var pos: Double = 0
    @Published private(set) var front = 0
    /// The album whose front cover is turned over to its songs, or on its way there or back.
    @Published private(set) var flippedID: String?
    /// The turn of that cover in degrees, which the sleeves read on every frame of it: 0 for its front, 180 or -180 for
    /// its back.
    @Published private(set) var turn: Double = 0
    /// The back of the turned cover has landed facing the eye, where its list scrolls and its songs play.
    @Published private(set) var backReady = false
    /// The height of the heading on the back, where a swipe or a drag across the cover turns it back to its front.
    var backHeading: CGFloat = 0
    /// Where Shuffle and Save order are in the heading on the back, from the back's top left corner, by their names.
    /// They take their own clicks, where the rest of the heading takes swipes.
    var backButtons: [String: CGRect] = [:]
    /// The turned album changed, or the cover came back to its front (nil).
    var onFlip: (String?) -> Void = { _ in }
    private(set) var flip = CoverFlipMotion()
    private(set) var motion = SleeveFlowMotion(count: 0)
    /// The last press or touch caught the flow while it moved, so letting go only lets it settle.
    private(set) var caught = false
    /// The view whose screen paces the frames.
    weak var host: NSView?
    var onFront: (Int) -> Void = { _ in }
    private var link: CADisplayLink?
    private var lastFrame: CFTimeInterval = 0
    private var lastTick: CFTimeInterval = 0

    /// Ticks at most this often, so a fast riffle doesn't buzz.
    static let tickInterval: CFTimeInterval = 0.04

    var count: Int { motion.count }
    var idle: Bool { motion.mode == .idle }

    func setCount(_ n: Int) {
        guard n != motion.count else { return }
        motion.setCount(n)
        sync(tick: false)
    }

    /// The albums of the two shelves stand behind soft stops, before the first album and after the last one, as on the
    /// iPhone.
    func setSoftStops(start: Int, end: Int) {
        if start != motion.softStart { motion.softStart = start }
        if end != motion.softEnd { motion.softEnd = end }
    }

    func touchDown(at time: TimeInterval, screenLength: Double, pointsPerAlbum: Double) {
        motion.screenLength = screenLength
        motion.pointsPerAlbum = pointsPerAlbum
        caught = motion.touchDown(at: time)
        sync()
        run()
    }

    func start(after travel: Double, at time: TimeInterval) {
        motion.start(after: travel, at: time)
    }

    func drag(_ travel: Double, at time: TimeInterval) {
        motion.drag(travel, at: time)
        sync()
    }

    func release(at time: TimeInterval) {
        motion.release(at: time)
        sync()
        run()
    }

    /// After a press or a touch that didn't riffle: the flow settles on the nearest sleeve.
    func settle() {
        guard motion.mode == .drag else { return }
        motion.release(velocity: 0)
        run()
    }

    func goTo(_ index: Int, omega: Double = 10) {
        motion.goTo(index, omega: omega)
        run()
    }

    /// Steps from the album that the flow is on its way to, so quick presses add up, with a spring stiffer than a
    /// click's, since keys repeat.
    func step(_ by: Int, reduceMotion: Bool) {
        guard motion.count > 0 else { return }
        let from = motion.mode == .idle ? front : Int(min(max(motion.target, 0), Double(motion.count - 1)).rounded())
        let to = min(max(from + by, 0), motion.count - 1)
        if reduceMotion { return jump(to: to) }
        goTo(to, omega: 16)
    }

    func jump(to index: Int) {
        stop()
        landFlip()
        motion.jump(to: index)
        sync(tick: false)
    }

    /// Stands still between two albums, for renders of a riffle in the middle.
    func stand(at position: Double) {
        stop()
        landFlip()
        motion.stand(at: position)
        sync(tick: false)
    }

    // MARK: Turning the front cover

    /// The cover shows its back, or more of its back than of its front mid-turn.
    var showsBack: Bool { flippedID != nil && cos(turn * .pi / 180) < 0 }

    /// The cover is turned over, or on its way over, rather than on its way back to its front. A drag counts by the
    /// face that shows.
    var headsToBack: Bool {
        guard flippedID != nil else { return false }
        if flip.dragging { return showsBack }
        return abs(remainder(flip.target, 360)) == 180
    }

    /// The fingers or the pointer catch the front cover of `id` to turn it, or the turned cover to turn it back.
    func beginFlip(id: String, at time: TimeInterval) {
        if flippedID != id {
            flip.set(0)
            setFlipped(id)
        }
        flip.begin(at: time)
        syncFlip()
        run()
    }

    /// The fingers or the pointer moved `share` of the cover's side across it since they caught the cover.
    func dragFlip(_ share: Double, at time: TimeInterval) {
        flip.drag(share, at: time)
        syncFlip()
    }

    func releaseFlip(at time: TimeInterval) {
        flip.release(at: time)
        syncFlip()
        run()
    }

    /// A turn that was cancelled before the fingers lifted settles on the nearest face.
    func releaseFlip() {
        guard flip.dragging else { return }
        flip.release(velocity: 0)
        syncFlip()
        run()
    }

    /// Turns the front cover of `id` over to its songs, or back to its front, with the spring, as T and VoiceOver's
    /// actions do.
    func showBack(_ back: Bool, id: String?) {
        if back {
            guard let id else { return }
            if flippedID != id {
                flip.set(0)
                setFlipped(id)
            }
        } else if flippedID == nil {
            return
        }
        flip.turn(toBack: back)
        syncFlip()
        run()
    }

    /// The cover turns back to its front at once, or with the spring.
    func unflip(animated: Bool = false) {
        guard flippedID != nil else { return }
        if animated { return showBack(false, id: nil) }
        flip.set(0)
        syncFlip()
    }

    /// Only the front cover shows its back. A cover that already turns back while its album leaves the front goes on
    /// turning, and one that rests turned or is held turns back at once.
    func unflip(unless frontID: String?) {
        guard let id = flippedID, id != frontID else { return }
        if flip.moving, !flip.dragging, remainder(flip.target, 360) == 0 { return }
        unflip()
    }

    /// Holds the front cover of `id` part of the way over, for renders and screenshots: 1 shows its back.
    func holdFlip(id: String, at share: Double) {
        if flippedID != id { setFlipped(id) }
        flip.set(min(max(share, 0), 1) * 180)
        syncFlip()
    }

    /// A turn that the spring still finishes lands where it was going, for a flow that stops its frames.
    private func landFlip() {
        guard flip.moving else { return }
        flip.set(remainder(flip.target, 360))
        syncFlip()
    }

    private func setFlipped(_ id: String?) {
        flippedID = id
        onFlip(id)
    }

    private func syncFlip() {
        if turn != flip.angle { turn = flip.angle }
        let ready = flippedID != nil && flip.landedOnBack
        if backReady != ready { backReady = ready }
        if flip.restsOnFront, flippedID != nil { setFlipped(nil) }
    }

    private func sync(tick: Bool = true) {
        if pos != motion.pos { pos = motion.pos }
        let now = motion.front
        guard now != front else { return }
        front = now
        onFront(now)
        guard tick, motion.mode != .idle else { return }
        let time = CACurrentMediaTime()
        guard time - lastTick >= Self.tickInterval else { return }
        lastTick = time
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
    }

    private func run() {
        guard link == nil else { return }
        guard let host, host.window != nil else {
            // Without a view on screen there are no frames, so the flow and a turning cover go straight to where they
            // would settle.
            if motion.moving { motion.jump(to: Int(min(max(motion.target, 0), Double(max(motion.count - 1, 0))).rounded())) }
            landFlip()
            return sync(tick: false)
        }
        let link = host.displayLink(target: CabinetTicker { [weak self] link in self?.frame(link) }, selector: #selector(CabinetTicker.fire))
        link.add(to: .main, forMode: .common)
        self.link = link
        lastFrame = CACurrentMediaTime()
    }

    func stop() {
        link?.invalidate()
        link = nil
    }

    private func frame(_ link: CADisplayLink) {
        let now = link.timestamp
        let dt = min(0.05, max(0, now - lastFrame))
        lastFrame = now
        let moving = motion.step(dt)
        let turning = flip.step(dt)
        sync()
        if flippedID != nil { syncFlip() }
        // The link keeps running while the fingers or the pointer hold the flow or the cover.
        if !moving, !turning, motion.mode != .drag, !flip.dragging { stop() }
    }
}

/// The display link's target, which holds the flow weakly, since a display link holds its target.
private final class CabinetTicker: NSObject {
    let tick: @MainActor (CADisplayLink) -> Void

    init(_ tick: @escaping @MainActor (CADisplayLink) -> Void) {
        self.tick = tick
    }

    @objc func fire(_ link: CADisplayLink) {
        MainActor.assumeIsolated { tick(link) }
    }
}

// MARK: Covers

/// The covers of the albums near the front, made small off the main thread from the covers that the iPhone gets too.
/// The sleeves show each cover with the worn styles of its sleeve drawn in, the same styles that the album's sleeve has
/// on the iPhone. The record's label and the list of artists show the clean cover.
@MainActor final class CabinetCovers: ObservableObject {
    @Published private(set) var images: [String: NSImage] = [:]
    @Published private(set) var clean: [String: NSImage] = [:]
    /// Tiny covers that the spines on the artists' shelves are cut from, kept apart from the sleeves since an artist list
    /// shows many more albums than the riffle.
    @Published private(set) var spines: [String: NSImage] = [:]
    private var spinesAsked: Set<String> = []
    /// Clean covers for the tiles of the grid, kept apart from the sleeves, whose cache only holds the albums near the
    /// front of the riffle, while a grid scrolls through all of them.
    @Published private(set) var tiles: [String: NSImage] = [:]
    private var tilesAsked: Set<String> = []
    private var tilesMissing: Set<String> = []
    /// The tiles on screen, which stay when the cache is trimmed.
    private var tilesShown: Set<String> = []
    /// Tiles that appeared since the last batch of covers was made, made together and shown together.
    private var tilesWanted: [MacAlbum] = []
    /// Settings > Library > Worn sleeves. Off, the sleeves show the clean cover and no shrink wrap sheen.
    @Published private(set) var worn = Preferences.shared.wornSleeves
    private var asked: Set<String> = []
    /// Albums without a cover, or whose tags weren't read when it was asked for.
    private var missing: Set<String> = []
    /// Covers asked for before the setting changed are dropped when they arrive.
    private var generation = 0
    private var wornChange: AnyCancellable?

    init() {
        // The covers are drawn again, worn or clean, the next time the flow asks for them.
        wornChange = Preferences.shared.$wornSleeves.dropFirst().removeDuplicates().sink { [weak self] worn in
            Task { @MainActor [weak self] in self?.reset(worn: worn) }
        }
    }

    /// The longest side of a cover, in pixels: twice the front sleeve, for Retina screens.
    nonisolated static let pixels = 2 * Int(CabinetLayout.side)
    /// The longest side of a clean cover, for the record's label.
    nonisolated static let cleanPixels = 2 * Int(CabinetLayout.side * CabinetRecord.label)
    static let reach = 14

    func request(_ albums: [MacAlbum], around front: Int) {
        guard !albums.isEmpty else { return }
        let lo = max(0, front - Self.reach), hi = min(albums.count - 1, front + Self.reach)
        guard lo <= hi else { return }
        // The front album first, then outwards.
        let order = (lo ... hi).sorted { abs($0 - front) < abs($1 - front) }
        for i in order {
            let album = albums[i]
            guard images[album.id] == nil || stale.contains(album.id), !asked.contains(album.id), !missing.contains(album.id) else { continue }
            asked.insert(album.id)
            let generation = generation
            Task { @MainActor [weak self] in
                let wear = (self?.worn ?? true) ? SleeveWear.of(album: album.id) : nil
                let made: (NSImage, NSImage)?
                if RecordingShelf.isRecording(album) {
                    made = await Self.recordingSleeve(album, wear: wear)
                } else {
                    let data = await WebLibrary.shared.cover(of: album)
                    made = await Task.detached(priority: .userInitiated) { () -> (NSImage, NSImage)? in
                        guard let data, let cover = Self.small(data, pixels: Self.pixels), let label = Self.small(data, pixels: Self.cleanPixels)
                        else { return nil }
                        return (wear.map { Self.worn(cover, wear: $0) } ?? Self.image(cover), Self.image(label))
                    }.value
                }
                guard let self, generation == self.generation else { return }
                asked.remove(album.id)
                if let (sleeve, label) = made {
                    keep(sleeve, label, for: album.id)
                } else {
                    missing.insert(album.id)
                }
            }
        }
    }

    /// A recording's sleeve and the label of its record: the cover that its file carries, or the sleeve drawn for it.
    private static func recordingSleeve(_ album: MacAlbum, wear: SleeveWear?) async -> (NSImage, NSImage)? {
        guard let cover = await RecordingSleeves.shared.image(for: album, pixels: pixels),
              let label = await RecordingSleeves.shared.image(for: album, pixels: cleanPixels) else { return nil }
        let sleeve = await Task.detached(priority: .userInitiated) { wear.map { Self.worn(cover, wear: $0) } ?? Self.image(cover) }.value
        return (sleeve, image(label))
    }

    /// The longest side of a cover for a spine, in pixels.
    nonisolated static let spinePixels = 48

    /// Asks for the covers of an artist's spines, made together and shown together, so a row's shelf fills at once.
    func requestSpines(_ albums: some Collection<MacAlbum>) {
        let wanted = albums.filter { spines[$0.id] == nil && !spinesAsked.contains($0.id) }
        guard !wanted.isEmpty else { return }
        spinesAsked.formUnion(wanted.map(\.id))
        Task { @MainActor [weak self] in
            var made: [String: NSImage] = [:]
            for album in wanted {
                guard let data = await WebLibrary.shared.cover(of: album) else { continue }
                let image = await Task.detached(priority: .utility) { Self.small(data, pixels: Self.spinePixels).map(Self.image) }.value
                if let image { made[album.id] = image }
            }
            guard let self, !made.isEmpty else { return }
            if spines.count > 4000 { spines.removeAll() }
            spines.merge(made) { $1 }
        }
    }

    /// The longest side of a tile's cover, in pixels: twice the tile, for Retina screens.
    nonisolated static let tilePixels = 2 * Int(CabinetGrid.cover)
    /// Beyond this many covers, the ones that aren't on screen are dropped.
    static let tileLimit = 400

    /// A tile of the grid appeared: its cover is made with the others that appeared in the same turn.
    func requestTile(_ album: MacAlbum) {
        tilesShown.insert(album.id)
        guard tiles[album.id] == nil || staleTiles.contains(album.id), !tilesAsked.contains(album.id), !tilesMissing.contains(album.id) else { return }
        tilesAsked.insert(album.id)
        tilesWanted.append(album)
        guard tilesWanted.count == 1 else { return }
        Task { @MainActor [weak self] in await self?.makeTiles() }
    }

    func tileGone(_ id: String) { tilesShown.remove(id) }

    private func makeTiles() async {
        let wanted = tilesWanted
        tilesWanted = []
        var made: [String: NSImage] = [:]
        for album in wanted {
            if RecordingShelf.isRecording(album) {
                if let cover = await RecordingSleeves.shared.image(for: album, pixels: Self.tilePixels) { made[album.id] = Self.image(cover) } else { tilesMissing.insert(album.id) }
                continue
            }
            guard let data = await WebLibrary.shared.cover(of: album),
                  let image = await Task.detached(priority: .userInitiated, operation: { Self.small(data, pixels: Self.tilePixels).map(Self.image) }).value
            else {
                tilesMissing.insert(album.id)
                continue
            }
            made[album.id] = image
        }
        tilesAsked.subtract(wanted.map(\.id))
        guard !made.isEmpty else { return }
        if tiles.count + made.count > Self.tileLimit {
            for id in tiles.keys where !tilesShown.contains(id) { tiles[id] = nil }
        }
        tiles.merge(made) { $1 }
        staleTiles.subtract(made.keys)
    }

    /// Asks for the covers around the front again, for an open vinyl cabinet.
    var onReset: () -> Void = {}

    private func reset(worn: Bool) {
        generation += 1
        self.worn = worn
        images.removeAll()
        clean.removeAll()
        asked.removeAll()
        missing.removeAll()
        onReset()
    }

    /// Covers that an edit may have changed: the old ones show until the new ones are drawn.
    private var stale: Set<String> = []
    private var staleTiles: Set<String> = []

    func showsTile(_ id: String) -> Bool { tilesShown.contains(id) }

    func forget(_ ids: Set<String>) {
        generation += 1
        asked.removeAll()
        missing.subtract(ids)
        tilesMissing.subtract(ids)
        spinesAsked.subtract(ids)
        stale.formUnion(ids.filter { images[$0] != nil })
        staleTiles.formUnion(ids.filter { tiles[$0] != nil })
        for id in ids where spines[id] != nil { spines[id] = nil }
    }

    /// Covers that were missing are asked for again once more tags were read.
    func retryMissing() {
        missing.removeAll()
        tilesMissing.removeAll()
    }

    /// The artists' pictures came, which give Singles and Live without cover art a cover: their sleeves and tiles on screen
    /// are made again, and their spines the next time they show.
    func retryShelves(_ albums: [MacAlbum], around front: Int, riffles: Bool) {
        retryMissing()
        let shelves = albums.filter { $0.shelf != nil && !$0.untagged }
        for album in shelves {
            if spines[album.id] == nil { spinesAsked.remove(album.id) }
            if tilesShown.contains(album.id), tiles[album.id] == nil { requestTile(album) }
        }
        if riffles { request(albums, around: front) }
    }

    private func keep(_ sleeve: NSImage, _ label: NSImage, for id: String) {
        if images.count > 240 {
            images.removeAll()
            clean.removeAll()
        }
        stale.remove(id)
        images[id] = sleeve
        clean[id] = label
    }

    /// The cover at most `pixels` on a side, without the black bars of a video thumbnail.
    nonisolated static func small(_ data: Data, pixels: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        func decode(_ pixels: Int) -> CGImage? {
            CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: pixels,
                kCGImageSourceCreateThumbnailWithTransform: true,
            ] as CFDictionary)
        }
        guard let large = decode(pixels * 2) else { return nil }
        return CoverTrim.filled(large, pixels: pixels) ?? decode(pixels)
    }

    /// The cover with the styles of its sleeve drawn in, or the clean cover when they can't be drawn.
    nonisolated static func worn(_ cover: CGImage, wear: SleeveWear) -> NSImage {
        image(SleeveStyleDrawing.draw(cover, wear: wear, pixels: pixels) ?? cover)
    }

    nonisolated static func image(_ cg: CGImage) -> NSImage { NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height)) }

    /// Covers for renders, which have no files to read.
    func set(_ image: NSImage, for id: String) {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
        keep(worn ? Self.worn(cg, wear: SleeveWear.of(album: id)) : image, image, for: id)
        spines[id] = image
        tiles[id] = image
    }
}

// MARK: Layout

/// Where the flow stands in the glass: the front sleeve a little left of the middle, with its record peeking out on its
/// right and its title under it, and stacks that reach both edges of the glass. A stack of a few albums spreads them
/// apart to reach its edge as well.
///
/// Beside the grid of Artists the flow stands upright, as in the iPhone's column: the front sleeve in the middle of the
/// column with its title over its lower edge, no record, and stacks that reach the top and the bottom.
struct CabinetLayout: Equatable {
    let size: CGSize
    let vertical: Bool
    /// The side of the front sleeve.
    let side: CGFloat
    let centre: CGPoint
    let step: Double
    let range: Double
    /// How far the stacks reach past the front sleeve: on its left and on its right, or above and under it.
    let reachBefore: CGFloat
    let reachAfter: CGFloat

    static let side: CGFloat = 288
    /// The share of the sleeve that its record peeks out by.
    static let peek: CGFloat = 0.08
    /// The widest spacing of a stack of a few albums, as a share of the side.
    static let maxSpread = 0.45
    /// How far inside the edge of the glass a stack of a few albums ends, where the stacks start fading out.
    static let spreadInset: CGFloat = 24
    /// The room above the front sleeve, and under it for its title and artist.
    static let top: CGFloat = 22
    static let caption: CGFloat = 58
    static var height: CGFloat { top + side + caption }
    /// The space between the upright flow's front sleeve and the sides of its column, at the most.
    static let columnMargin: CGFloat = 12

    init(width: CGFloat) {
        size = CGSize(width: width, height: Self.height)
        vertical = false
        let side = Self.side
        self.side = side
        centre = CGPoint(x: (width / 2 - side * Self.peek / 2).rounded(), y: Self.top + side / 2)
        reachBefore = centre.x - side / 2
        reachAfter = width - centre.x - side / 2
        (step, range) = Self.stack(side: side, vertical: false, reach: max(reachBefore, reachAfter))
    }

    /// The upright flow in a column, with the iPhone's portrait proportions: a sleeve 0.6 of the column's height, which
    /// leaves the stacks above and under it a strip of each cover.
    init(column size: CGSize) {
        self.size = size
        vertical = true
        let side = max(40, min(size.width - 2 * Self.columnMargin, size.height * 0.6).rounded())
        self.side = side
        centre = CGPoint(x: (size.width / 2).rounded(), y: (size.height / 2).rounded())
        reachBefore = centre.y - side / 2
        reachAfter = size.height - centre.y - side / 2
        (step, range) = Self.stack(side: side, vertical: true, reach: max(reachBefore, reachAfter))
    }

    var geometry: SleeveFlowGeometry { SleeveFlowGeometry(side: side, vertical: vertical, range: range, step: step) }

    /// The flow on each side of the front sleeve, with the flow at `pos` among `count` albums. Each side holds the albums
    /// up to the end of the list, and a side with fewer albums than its stack reaches the edge with spreads them out.
    func sides(pos: Double, count: Int) -> (before: SleeveFlowGeometry, after: SleeveFlowGeometry) {
        var before = geometry, after = geometry
        before.step = spread(pos, reach: reachBefore)
        after.step = spread(Double(count - 1) - pos, reach: reachAfter)
        return (before, after)
    }

    /// The spacing that ends a stack of `n` albums `reach` points past the front sleeve, never closer than `step`. The
    /// first album of a stack stands where it always does, so the spacing grows with the albums after it, as the flow
    /// moves, and the stack never jumps.
    func spread(_ n: Double, reach: CGFloat) -> Double {
        guard n > 1 else { return step }
        let none = Self.end(side: side, vertical: vertical, step: 0, d: n)
        let tenth = Self.end(side: side, vertical: vertical, step: 0.1, d: n)
        guard tenth > none else { return step }
        let spread = 0.1 * Double(reach - Self.spreadInset - none) / Double(tenth - none)
        return min(max(step, spread), max(step, Self.maxSpread))
    }
    var front: CGRect { CGRect(x: centre.x - side / 2, y: centre.y - side / 2, width: side, height: side) }
    /// As round as the iPhone's sleeves.
    var radius: CGFloat { (side * 0.025).rounded() }
    var pointsPerAlbum: Double { SleeveFlowMotion.pointsPerAlbum(side: Double(side)) }
    var screenLength: Double { Double(vertical ? size.height : size.width) }
    /// The front sleeve and its record, which a click counts as part of it.
    var frontWidth: CGFloat { vertical ? side : side * (1 + Self.peek) }

    /// A movement of `dx` and `dy` points goes across the flow rather than along it: up or down in a row, and left or
    /// right in a column. Across the front cover, it turns the cover.
    func across(dx: CGFloat, dy: CGFloat) -> Bool { vertical ? abs(dx) > abs(dy) : abs(dy) > abs(dx) }

    /// The spacing and the number of stacked sleeves that make a stack end at `reach` points past the front sleeve,
    /// as the iPhone's row does: the sleeve before the last, half faded, ends at the edge.
    static func stack(side: CGFloat, vertical: Bool, reach: CGFloat) -> (step: Double, range: Double) {
        var range = SleeveFlowGeometry.screenRange
        while true {
            let d = range - 1
            let none = end(side: side, vertical: vertical, step: 0, d: d)
            let tenth = end(side: side, vertical: vertical, step: 0.1, d: d)
            let step = tenth > none ? 0.1 * Double(reach - none) / Double(tenth - none) : 0.05
            if step <= 0.07 || range >= SleeveFlowGeometry.maxScreenRange { return (min(max(step, 0.03), 0.12), range) }
            range += 1
        }
    }

    private static func end(side: CGFloat, vertical: Bool, step: Double, d: Double) -> CGFloat {
        let m = SleeveFlowGeometry(side: side, vertical: vertical, step: step).place(d).transform
        let corners = [CGPoint(x: 0, y: 0), CGPoint(x: side, y: 0), CGPoint(x: side, y: side), CGPoint(x: 0, y: side)]
        let far = corners.map { SleeveFlowGeometry.project($0, m) }.map { vertical ? $0.y : $0.x }.max() ?? side
        return far - side
    }

    /// The sleeve under a point of the stage, the nearest to the eye where several overlap. The front sleeve's record
    /// counts as part of it.
    func sleeve(at point: CGPoint, pos: Double, count: Int) -> Int? {
        guard count > 0 else { return nil }
        let local = CGPoint(x: point.x - front.minX, y: point.y - front.minY)
        let geometry = geometry
        let sides = sides(pos: pos, count: count)
        let lo = max(0, Int((pos - geometry.range).rounded(.up)))
        let hi = min(count - 1, Int((pos + geometry.range).rounded(.down)))
        guard lo <= hi else { return nil }
        let front = min(max(Int(pos.rounded()), 0), count - 1)
        var best: (index: Int, z: Double)?
        for i in lo ... hi {
            let d = Double(i) - pos
            let placement = (d < 0 ? sides.before : sides.after).place(d)
            let width = i == front ? frontWidth : side
            guard SleeveFlowGeometry.contains(local, placement.transform, width: width, height: side) else { continue }
            if best == nil || placement.zIndex > best!.z { best = (i, placement.zIndex) }
        }
        return best?.index
    }
}

// MARK: Views

/// A button at the right of the title row of the library window: the ways to open a song, which the sources of the HUD
/// offer too.
struct CabinetAction: Identifiable {
    let symbol: String
    let label: String
    var key: String?
    let action: () -> Void
    var id: String { label }
    var help: String { key.map { "\(label) (\($0))" } ?? label }
}

/// A round button of the title row. Its name and key open to its left over the controls there, so the row keeps its width,
/// and the pointer still reaches the buttons under them.
private struct TitleRowButton: View {
    let action: CabinetAction
    let palette: Palette
    @State private var hovering = false
    @Environment(\.cornerLabelsShown) private var labelsShown

    var body: some View {
        RoundButton(symbol: action.symbol, help: action.help, key: action.key, tooltip: false, palette: palette, action: action.action)
            .onHover { hovering = $0 }
            .environment(\.cornerLabelsShown, false)
            .overlay(alignment: .trailing) {
                if hovering || labelsShown {
                    RoundButton(symbol: action.symbol, help: action.help, label: action.label, key: action.key, palette: palette) {}
                        .environment(\.cornerLabelsShown, true)
                        .fixedSize()
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                        .transition(.opacity)
                }
            }
            .animation(.easeOut(duration: 0.15), value: hovering)
    }
}

/// Albums in the HUD's glass, which the HUD draws around it: every album, the artists, or the songs that Muskey Player
/// played last, which the HUD gives as `recents`.
struct AlbumCabinetView<Recents: View>: View {
    @ObservedObject var model: AlbumCabinetModel
    /// The downloads that wait for Keep, in the Downloads tab.
    @ObservedObject var downloads: DownloadsList = .shared
    /// The table of Downloads, whose hints change while a cell is typed into.
    @ObservedObject var downloadsTable: TagTableModel = DownloadsList.shared.table
    let recentsCount: Int
    var clearRecents: () -> Void = {}
    /// The buttons of the library window, which shows the vinyl cabinet under its traffic lights instead of in the HUD,
    /// and has no ✕ of its own. Nil in the HUD.
    var window: [CabinetAction]? = nil
    @ViewBuilder let recents: () -> Recents
    @Environment(\.colorScheme) private var colorScheme
    @State private var orderFrame: CGRect?

    private var palette: Palette { Palette.of(colorScheme) }
    private var presets: LibraryPresets { model.presets }

    var body: some View {
        VStack(spacing: 0) {
            // The grids scroll under the title row, which blurs them.
            content
                .overlayPreferenceValue(RowsUnderTitleRow.self, alignment: .top) { under in
                    TitleRowBlur()
                        .ignoresSafeArea()
                        .opacity(under ? 1 : 0)
                        .animation(.easeOut(duration: 0.15), value: under)
                }
                .safeAreaInset(edge: .top, spacing: 0) { header }
                .frame(height: AlbumsGlass.header + CabinetLayout.height)
            Rectangle().fill(palette.ink.opacity(0.08)).frame(height: 1)
            hints
        }
        .frame(width: AlbumsGlass.width, height: AlbumsGlass.height, alignment: .top)
    }

    @ViewBuilder private var content: some View {
        if model.view == .recordings {
            // Recordings don't need music folders, so they show whatever the folders' status is.
            if model.recordings.isEmpty {
                if model.recordingsRead { empty(symbol: "mic", "No recordings", settings: false) }
            } else if model.layout == .grid {
                RecordingList(model: model, covers: model.covers, sleeves: .shared, picked: model.pickedFront, palette: palette)
            } else {
                CabinetStage(model: model, flow: model.flow, covers: model.covers, palette: palette, layout: CabinetLayout(width: AlbumsGlass.width))
            }
        } else if model.view == .presets {
            PresetGrid(model: model, palette: palette)
        } else if model.view == .downloads {
            DownloadsView(list: downloads, table: downloads.table, palette: palette, width: AlbumsGlass.width, height: CabinetLayout.height)
        } else if model.view == .recents {
            if recentsCount == 0 {
                empty(symbol: "clock", "No recent songs", settings: false)
            } else {
                recents()
                    .frame(width: AlbumsGlass.recents)
                    .keepsDrag()
                    .padding(.top, 4)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
        } else {
            switch model.status {
            case .noFolders: empty(symbol: "square.stack", "Add your music folders in Settings > Library", settings: true)
            case .noSongs: empty(symbol: "square.stack", "No songs in the music folders", settings: true)
            case .loading, .ready:
                if model.layout == .grid {
                    CabinetGridView(model: model, palette: palette)
                } else if model.view != .artists {
                    CabinetStage(model: model, flow: model.flow, covers: model.covers, palette: palette, layout: CabinetLayout(width: AlbumsGlass.width))
                } else {
                    HStack(spacing: 0) {
                        ArtistList(model: model, covers: model.covers, palette: palette)
                            .frame(width: AlbumsGlass.artists)
                            .keepsDrag()
                        CabinetStage(model: model, flow: model.flow, covers: model.covers, palette: palette,
                                     layout: CabinetLayout(width: AlbumsGlass.width - AlbumsGlass.artists))
                    }
                }
            }
        }
    }

    private var header: some View {
        // The tabs and the buttons at the end keep one width whichever tab shows and wherever the pointer is. The controls
        // of the view get what is left between them. They leave out the name of the order first, then their keys, and last the
        // arrow of the order.
        HStack(alignment: .center, spacing: 8) {
            tabs
            ViewThatFits(in: .horizontal) {
                ForEach(HeaderFit.allCases, id: \.self) { controls($0) }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
            buttons
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        // Level with the HUD's ✕ in the top left corner, which closes the HUD, or after the traffic lights of the window.
        .padding(.leading, window == nil ? AlbumsGlass.closeInset : LibraryWindow.trafficLightsEnd + AlbumsGlass.trafficLightsGap - LibraryWindow.inset)
        // In the window, the last button is as far from the right edge as the traffic lights are from the left one.
        // That is less than the window's inset, so the padding can be negative.
        .padding(.trailing, window == nil ? 12 : LibraryWindow.trafficLightsLeading - LibraryWindow.inset)
        .frame(height: AlbumsGlass.header)
        // Takes the clicks between the tabs and the buttons, so they don't reach the blurred rows under the title row,
        // and in the library window a drag there moves the window.
        .background {
            if window != nil {
                Color.clear.contentShape(Rectangle()).gesture(WindowDragGesture())
            } else {
                Color.clear.contentShape(Rectangle())
            }
        }
    }

    /// How much of the view's controls shows in the title row, from all of it to the least.
    private enum HeaderFit: Int, CaseIterable, Comparable {
        case full, compact, keyless, bare

        static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
    }

    /// The layout and the order, Keep All, the trash of Recents or New preset.
    private func controls(_ fit: HeaderFit) -> some View {
        HStack(alignment: .center, spacing: 8) {
            if model.view == .albums || model.view == .artists, model.status == .ready {
                layoutSwitch(fit)
                order(fit)
            }
            // Hidden albums and recordings are always newest first, so they have no order. The switch shows its key only
            // where it also has room for it beside an order.
            if model.view == .hidden && !model.hiddenAlbums.isEmpty || model.view == .recordings && !model.recordings.isEmpty {
                ZStack(alignment: .trailing) {
                    HStack(spacing: 8) {
                        layoutSwitch(fit)
                        orderLabel(fit)
                    }
                    .hidden()
                    layoutSwitch(fit)
                }
            }
            if model.view == .downloads, downloads.count > 1 {
                titleButton("Keep All") { downloads.keepAll() }
                    .help("Keep every download in the library")
            }
            if model.view == .presets, presets.ready { titleButton("New blend") { model.newPreset() } }
            if model.view == .recents, recentsCount > 0 {
                ClearRecentsButton(count: recentsCount, palette: palette, action: clearRecents)
            }
        }
    }

    /// The ways to open a song in the library window, or the HUD's ✕.
    @ViewBuilder private var buttons: some View {
        if let window {
            // The controls of the view and the ways to open a song are set apart.
            if viewControls {
                Rectangle()
                    .fill(palette.ink.opacity(0.16))
                    .frame(width: 1, height: 18)
                    .padding(.horizontal, 1)
            }
            HStack(spacing: 5) {
                ForEach(window) { TitleRowButton(action: $0, palette: palette) }
            }
        } else {
            TitleRowButton(action: CabinetAction(symbol: "xmark", label: "Close library", key: "esc", action: model.close), palette: palette)
        }
    }

    /// A button of the view in the title row.
    private func titleButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .foregroundStyle(palette.ink)
                .padding(.horizontal, 10)
                .frame(height: 20)
                .background(Capsule().strokeBorder(palette.ink.opacity(0.22), lineWidth: 1))
                .contentShape(Capsule())
                .fixedSize()
        }
        .buttonStyle(.plain)
        .focusable(false)
    }

    /// The view shows controls of its own in the title row: the layout and the order, Keep All, the trash of Recents or New
    /// preset.
    private var viewControls: Bool {
        switch model.view {
        case .albums, .artists: model.status == .ready
        case .downloads: downloads.count > 1
        case .recents: recentsCount > 0
        case .recordings: !model.recordings.isEmpty
        case .hidden: !model.hiddenAlbums.isEmpty
        case .presets: presets.ready
        }
    }

    /// Albums, Artists, Recents, Downloads, Recordings, Hidden and Presets, each with its number key in a keycap after the
    /// name, and the one that shows filled in. They have one size, which leaves room for the controls of Albums in the
    /// library window with Hidden shown, so they stay where they are when another tab is picked.
    private var tabs: some View {
        HStack(spacing: 1) {
            ForEach(model.tabs) { view in
                let on = model.view == view
                Button { model.view = view } label: {
                    HStack(spacing: 4) {
                        Text(view.title)
                        // The downloads that wait, without a shape around the number, so only the keys are in one.
                        if view == .downloads, downloads.count > 0 {
                            Text("\(downloads.count)")
                                .font(.system(size: 11, weight: .bold, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(palette.ink.opacity(0.6))
                        }
                        controlKey(view.key)
                    }
                        .font(.system(size: 12, weight: .semibold, design: .rounded))
                        .foregroundStyle(on ? palette.ink : palette.muted)
                        // The keycap is as far from the end of the tab as from its top and bottom.
                        .padding(.leading, 6)
                        .padding(.trailing, 4.5)
                        .frame(height: 22)
                        .background(Capsule().fill(palette.ink.opacity(on ? 0.12 : 0)))
                        .contentShape(Capsule())
                        .fixedSize()
                }
                .buttonStyle(.plain)
                .focusable(false)
                .help("\(view.title) (\(view.key))")
                .accessibilityLabel(view == .downloads && downloads.count > 0 ? "\(view.title), \(downloads.count)" : view.title)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(2)
        .background(Capsule().strokeBorder(palette.ink.opacity(0.14), lineWidth: 1))
        .fixedSize()
    }

    /// Riffle and Grid, with the one that shows filled in.
    private func layoutSwitch(_ fit: HeaderFit) -> some View {
        HStack(spacing: 2) {
            ForEach(LibraryLayout.allCases) { layout in
                let on = model.layout == layout
                Button { model.layout = layout } label: {
                    Image(systemName: layout.symbol(in: model.view))
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(on ? palette.ink : palette.muted)
                        .frame(width: 24, height: 16)
                        .background(Capsule().fill(palette.ink.opacity(on ? 0.12 : 0)))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .focusable(false)
                .help("\(layout.title(in: model.view)) (S)")
                .accessibilityLabel(layout.title(in: model.view))
                .accessibilityAddTraits(on ? .isSelected : [])
            }
            if fit < .keyless { controlKey("S").padding(.horizontal, 5) }
        }
        .padding(2)
        .background(Capsule().strokeBorder(palette.ink.opacity(0.22), lineWidth: 1))
    }

    /// The key of a control, in a keycap after its name, like the keys in the hints under the cabinet.
    private func controlKey(_ key: String) -> some View {
        Keycap(text: key, palette: palette, small: true)
    }

    /// The order of the riffle, which opens a menu of the orders under it. Compact, it leaves the name of the order to
    /// its menu and its tooltip.
    private func order(_ fit: HeaderFit) -> some View {
        Button { model.orderMenu(under: orderFrame) } label: { orderLabel(fit) }
        .buttonStyle(.plain)
        .focusable(false)
        .help("\(model.view == .artists ? "Order of the artists" : "Order of the albums")\(fit == .full ? "" : ": \(orderTitle)") (O)")
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: {
            orderFrame = $0
            model.orderFrame = $0
        }
    }

    private var orderTitle: String { model.view == .artists ? model.artistOrder.title : model.order.title }

    private func orderLabel(_ fit: HeaderFit) -> some View {
        HStack(spacing: 5) {
            Image(systemName: "arrow.up.arrow.down").font(.system(size: 9, weight: .bold))
            if fit == .full { Text(orderTitle).font(.system(size: 11, weight: .semibold, design: .rounded)) }
            if fit < .bare { Image(systemName: "chevron.down").font(.system(size: 7, weight: .heavy)).foregroundStyle(palette.muted) }
            if fit < .keyless { controlKey("O").padding(.leading, 2) }
        }
        .foregroundStyle(palette.ink)
        .padding(.horizontal, fit < .keyless ? 9 : 7)
        .frame(height: 20)
        .background(Capsule().strokeBorder(palette.ink.opacity(0.22), lineWidth: 1))
        .contentShape(Capsule())
        .fixedSize()
    }

    /// The albums, the artists or the recent songs, or the songs whose tags are read while there are no albums yet.
    private var count: String? {
        func count(_ n: Int, _ one: String, _ many: String) -> String { "\(FeedbackKit.spaced(n)) \(n == 1 ? one : many)" }
        switch model.view {
        case .recents:
            return recentsCount == 0 ? nil : count(recentsCount, "song", "songs")
        case .downloads:
            return downloads.count == 0 ? nil : count(downloads.count, "download", "downloads")
        case .recordings:
            return model.recordings.isEmpty ? nil : count(model.recordings.count, "recording", "recordings")
        case .hidden:
            return model.hiddenAlbums.isEmpty ? nil : count(model.hiddenAlbums.count, "album", "albums")
        case .presets:
            return presets.shown.isEmpty ? nil : count(presets.shown.count, "blend", "blends")
        case .albums, .artists:
            if model.pending > 0 { return "Reading \(count(model.pending, "song", "songs"))" }
            guard model.status == .ready else { return nil }
            return model.view == .albums ? count(model.albums.count, "album", "albums") : count(model.artists.count, "artist", "artists")
        }
    }

    private func empty(symbol: String, _ text: String, settings: Bool) -> some View {
        VStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 30, weight: .regular))
                .foregroundStyle(palette.muted.opacity(0.6))
            Text(text)
                .font(.system(size: 14, weight: .medium, design: .rounded))
                .foregroundStyle(palette.muted)
            if settings {
                Button("Open Settings", action: model.openSettings)
                    .controlSize(.large)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var hints: some View {
        HStack(spacing: 13) {
            keys
                .opacity(0.62)
            Spacer(minLength: 0)
            if let count {
                Text(count)
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .foregroundStyle(palette.muted)
                    .padding(.horizontal, 8)
                    .frame(height: 20)
                    .background(Capsule().fill(palette.ink.opacity(0.07)))
                    .fixedSize()
            }
        }
        .padding(.horizontal, 20)
        .frame(maxHeight: .infinity)
    }

    @ViewBuilder private var keys: some View {
        HStack(spacing: 13) {
            switch model.view {
            case .recordings where model.recordings.isEmpty:
                EmptyView()
            case .recordings where model.layout == .grid:
                hint(["↑", "↓"], "recording")
                hint(["↩"], "play")
            case .recordings:
                hint(["↩"], "play")
                riffle
            case .hidden where model.hiddenAlbums.isEmpty:
                EmptyView()
            case .albums where model.layout == .grid, .hidden where model.layout == .grid:
                hint(["↩"], "play")
                hint(["⌥", "↑", "↓"], "song")
            case .artists where model.layout == .grid:
                hint(["⌥", "↑", "↓"], "album")
                hint(["↩"], "play")
                turn(sideways: true)
            case .albums, .hidden:
                hint(["↩"], "play")
                riffle
                turn(sideways: false)
                hint(["⌘", "I"], "edit tags")
            case .artists:
                hint(["↩"], "play")
                riffle
                turn(sideways: false)
                hint(["⌘", "I"], "edit tags")
            case .recents:
                // An empty Recents has nothing to select, play or remove.
                if recentsCount > 0 {
                    hint(["↩"], "play")
                    hint(["⌫"], "remove")
                    hint(["⌘", "I"], "edit tags")
                }
            case .presets:
                if !presets.shown.isEmpty {
                    hint(["↩"], "play")
                    hint(["⌘", "I"], "edit blend")
                }
            case .downloads:
                // The keys of a table (arrows, Return, Tab, Escape, copy, paste, undo) get no hints.
                if downloads.count > 0, downloadsTable.editing != nil {
                    hint(["⌘", "↩"], "keep")
                } else if downloads.count > 0 {
                    hint(["⌘", "↩"], "keep")
                    hint(["⌘", "⌫"], "remove")
                }
            }
            // The view keys show in the view selector, and S and O on the controls they work.
            // The mini player's key shows beside the keys of the view, never alone in an empty Downloads.
            if window != nil, model.view != .downloads || downloads.count > 0 { hint(["⌘", "M"], "mini player") }
            if model.view != .downloads { hint(["J"], "jump to") }
            if window != nil, model.view != .downloads, model.playing?.isFileURL == true { hint(["⌘", "↩"], "show in library") }
        }
    }

    private var riffle: some View {
        HStack(spacing: 5) {
            HStack(spacing: 3) {
                GestureCap(symbol: "hand.draw", text: "drag", palette: palette)
                GestureCap(symbol: "arrow.left.and.right", text: "scroll", palette: palette)
            }
            Text("riffle")
                .font(.system(size: 11, weight: .medium, design: .rounded))
                .foregroundStyle(palette.muted)
                .fixedSize()
        }
    }

    /// A swipe across the front cover, or T, turns it over to its album's songs, and back: up or down in a row, and left
    /// or right in the upright riffle beside the grid of Artists. On the back the hint names what the same swipe and key
    /// close.
    private func turn(sideways: Bool) -> some View {
        HStack(spacing: 5) {
            HStack(spacing: 3) {
                GestureCap(symbol: sideways ? "arrow.left.and.right" : "arrow.up.and.down", text: "swipe", palette: palette)
                Keycap(text: "T", palette: palette)
            }
            Text(model.turned ? "close tracks" : "tracks")
                .font(.system(size: 11, weight: .medium, design: .rounded))
                .foregroundStyle(palette.muted)
                .fixedSize()
        }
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

/// The artists of Artists, one row each with the cover of their first album, and the one whose albums show filled in.
private struct ArtistList: View {
    @ObservedObject var model: AlbumCabinetModel
    @ObservedObject var covers: CabinetCovers
    let palette: Palette
    @Environment(\.renderingPreview) private var renderingPreview
    @State private var hovered: String?

    var body: some View {
        Group {
            if renderingPreview {
                // ImageRenderer draws no scroll view, so `--render` gets the rows from the picked one down.
                let at = model.artists.firstIndex { $0.id == model.artist } ?? 0
                VStack(spacing: 2) { ForEach(model.artists[max(0, at - 2)...].prefix(8)) { row($0) } }
                    .frame(maxHeight: .infinity, alignment: .top)
            } else {
                ScrollViewReader { reader in
                    ScrollView(.vertical) {
                        LazyVStack(spacing: 2) { ForEach(model.artists) { row($0).id($0.id) } }
                    }
                    .onAppear { if let id = model.artist { centre(reader, on: id) } }
                    // ↑ and ↓ keep the picked artist in sight, and Jump to brings them to the middle.
                    .onChange(of: ScrollTarget(value: model.artist, revealed: model.revealed)) { old, new in
                        guard let id = new.value else { return }
                        scroll(reader, to: id, revealed: new.revealed != old.revealed)
                    }
                    // A new order moves the picked artist, and the list follows it.
                    .onChange(of: model.artistOrder) { _, _ in
                        guard let id = model.artist else { return }
                        reader.scrollTo(id, anchor: .center)
                    }
                }
            }
        }
        .padding(.leading, 12)
        .padding(.vertical, 6)
    }

    private func row(_ artist: LibraryArtist) -> some View {
        let on = artist.id == model.artist
        return HStack(spacing: 10) {
            ArtistRecord(artist: artist, picked: on, front: model.pickedFront, covers: covers)
            VStack(alignment: .leading, spacing: 1) {
                Text(artist.name)
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .foregroundStyle(palette.ink)
                Text(detail(artist))
                    .font(.system(size: 11, weight: .medium, design: .rounded))
                    .foregroundStyle(palette.muted)
            }
            .lineLimit(1)
            .truncationMode(.tail)
            Spacer(minLength: 4)
            ZStack {
                if hovered == artist.id, !renderingPreview, !OpenIn.artist(artist).isEmpty {
                    OpenInButton(palette: palette) { OpenIn.artist(artist) }
                }
            }
            .frame(width: 20)
            ArtistShelf(artist: artist, picked: on, plays: model.artistOrder == .plays ? model.mostAlbumPlays : nil,
                        front: model.pickedFront, covers: covers, palette: palette) { model.showAlbum($0, of: artist.id) }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(palette.ink.opacity(on ? 0.12 : hovered == artist.id ? 0.06 : 0)))
        .contentShape(Rectangle())
        .onTapGesture { model.selectArtist(artist.id) }
        .onHover { hovered = $0 ? artist.id : hovered == artist.id ? nil : hovered }
        .overlay { if !renderingPreview { RightClick { event, view in
            model.selectArtist(artist.id)
            OutLinkMenu.popUpContextMenu(OpenIn.artist(artist), with: event, for: view)
        } } }
        .onAppear {
            covers.request([artist.albums[0]], around: 0)
            covers.requestSpines(artist.albums.prefix(ArtistShelf.most))
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
    }

    private func detail(_ artist: LibraryArtist) -> String { ArtistList.detail(artist, order: model.artistOrder) }

    /// A folder of songs without tags counts its songs, an artist their albums, and Most played the plays.
    static func detail(_ artist: LibraryArtist, order: ArtistOrder) -> String {
        func count(_ n: Int, _ one: String, _ many: String) -> String { "\(FeedbackKit.spaced(n)) \(n == 1 ? one : many)" }
        if order == .plays { return count(artist.plays, "play", "plays") }
        if artist.albums.count == 1, artist.albums[0].untagged { return count(artist.albums[0].songs.count, "song", "songs") }
        return count(artist.albums.count, "album", "albums")
    }
}

// MARK: Grid

/// The grid in place of the riffle, with a column on its right that keeps the glass as wide as it is in the other
/// views: the albums of Albums beside the songs of the album picked, or the artists of Artists beside an upright riffle
/// of the picked artist's albums. Both grids and both columns have the same widths, so a switch between the views moves
/// nothing.
private struct CabinetGridView: View {
    @ObservedObject var model: AlbumCabinetModel
    let palette: Palette

    var body: some View {
        let column = CabinetLayout(column: CGSize(width: AlbumsGlass.gridColumn, height: CabinetLayout.height))
        HStack(spacing: 0) {
            if model.view == .artists {
                ArtistGrid(model: model, covers: model.covers, palette: palette)
                    .frame(width: AlbumsGlass.width - AlbumsGlass.gridColumn)
                CabinetStage(model: model, flow: model.flow, covers: model.covers, palette: palette, layout: column)
            } else {
                AlbumGrid(model: model, covers: model.covers, picked: model.pickedFront, palette: palette)
                    .frame(width: AlbumsGlass.width - AlbumsGlass.gridColumn)
                AlbumSongs(model: model, covers: model.covers, picked: model.pickedFront, layout: column)
            }
        }
    }
}

/// The songs of the album picked in the grid of Albums, in the column on its right, drawn like the back of a turned
/// cover, as wide as the front cover of the upright riffle that the same column holds in Artists. A click on a song
/// plays the album from it, ⌥↑ and ⌥↓ move the highlight, and Return plays from the highlighted song.
private struct AlbumSongs: View {
    @ObservedObject var model: AlbumCabinetModel
    @ObservedObject var covers: CabinetCovers
    @ObservedObject var picked: PickedFront
    let layout: CabinetLayout

    var body: some View {
        let width = layout.side
        // As far from the top and the bottom of the column as from its sides.
        let margin = ((layout.size.width - width) / 2).rounded()
        let album = model.shown.indices.contains(picked.index) ? model.shown[picked.index] : nil
        ZStack {
            if let album {
                // The grid has the album's cover as a tile, and the riffle as a sleeve when it showed it last.
                CabinetBackContent(album: album, cover: covers.tiles[album.id] ?? covers.clean[album.id], side: width,
                                   height: layout.size.height - 2 * margin, radius: layout.radius,
                                   playing: model.playing?.standardizedFileURL.path, selection: model.backSelection, picked: model.backPicked,
                                   keysHeard: model.keysHeard, menu: SongListMenu(model: model, album: album),
                                   order: model.shuffledOrder(of: album), shuffles: model.shuffles(album), save: model.orderSave(album),
                                   plays: model.playerPlays, key: { [model] in model.songKey(album, $0)?.short },
                                   tempo: { [model] in model.songTempo(album, $0) },
                                   play: { [model] in model.playBackSong($0) }, heading: { _ in },
                                   shuffle: { [model] in model.shuffleSongs(of: album) }, playInOrder: { [model] in model.playSongsInOrder(of: album) },
                                   saveOrder: { [model] in model.saveOrder(of: album) })
                    .equatable()
                    // Each album gets a list of its own, which starts at its top or at the song that plays, and the
                    // lists cross-fade, in a card that keeps its size.
                    .id(album.id)
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.15), value: album?.id)
        .frame(width: layout.size.width, height: layout.size.height)
        // A press here scrolls the list or plays a song, and doesn't move the HUD.
        .keepsDrag()
    }
}

/// The rows of tiles, as many as fit, around the one picked, without a scroll view, which ImageRenderer doesn't draw.
private func gridRows(count: Int, picked: Int, columns: Int, height: CGFloat, rowHeight: CGFloat) -> Range<Int> {
    let rows = max(1, Int(height / rowHeight) + 1)
    let first = max(0, min(picked / columns, (count - 1) / columns - rows + 2))
    return first * columns ..< min(count, (first + rows) * columns)
}

func gridColumns(_ count: Int) -> [GridItem] {
    Array(repeating: GridItem(.fixed(CabinetGrid.cell), spacing: CabinetGrid.spacing), count: count)
}

/// What moves a grid or the list of the artists: the album or the artist picked, and `AlbumCabinetModel.revealed`, which
/// changes each time that Jump to, Show in Library or a song played elsewhere picks one, also the one picked already.
private struct ScrollTarget<Value: Equatable>: Equatable {
    let value: Value
    let revealed: Int
}

/// Scrolls to the album or the artist picked. One that Jump to, Show in Library or a song played elsewhere picked comes
/// to the middle, after the rows that changed with it are laid out. One that a key or a click picked comes into sight
/// with the least scrolling. Both glide, so the grid never jumps under the pointer.
@MainActor func scroll(_ reader: ScrollViewProxy, to id: some Hashable, revealed: Bool) {
    if revealed {
        DispatchQueue.main.async { withAnimation(.easeInOut(duration: 0.3)) { reader.scrollTo(id, anchor: .center) } }
    } else {
        withAnimation(.easeOut(duration: 0.15)) { reader.scrollTo(id) }
    }
}

/// Brings `id` to the middle of a grid or a list that appears, and again once it has laid out its rows, which a lazy grid
/// may not have done yet when it appears.
@MainActor private func centre(_ reader: ScrollViewProxy, on id: some Hashable) {
    reader.scrollTo(id, anchor: .center)
    DispatchQueue.main.async { reader.scrollTo(id, anchor: .center) }
}

extension EnvironmentValues {
    /// The radius of the glass's corners around the vinyl cabinet: the whole corner in the HUD, whose glass is as wide
    /// as the cabinet, and less in the library window, whose glass leaves room around it.
    @Entry var libraryCorner: CGFloat = 26
}

/// Whether a grid's rows sit under the title row, which then shows TitleRowBlur behind its tabs and buttons.
private struct RowsUnderTitleRow: PreferenceKey {
    static let defaultValue = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) { value = value || nextValue() }
}

/// Tells the title row whether the grid has rows under it.
struct ReportsRowsUnderTitleRow: ViewModifier {
    @State private var scrolled = false

    func body(content: Content) -> some View {
        content
            .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y + $0.contentInsets.top > 0.5 } action: { _, now in scrolled = now }
            .preference(key: RowsUnderTitleRow.self, value: scrolled)
    }
}

/// A blur behind the title row while a grid's rows sit under it, across the whole row, like the blur under a toolbar
/// in macOS 27: the rows blur more the closer they get to the top edge and turn sharp again a little below the row,
/// under a light tint of the glass that keeps the tabs and buttons readable. SwiftUI's edge effect under a bar ends in
/// a hard line on macOS, whatever its style, and a material blurs evenly, which left a band.
private struct TitleRowBlur: View {
    @Environment(\.libraryCorner) private var corner
    @Environment(\.colorScheme) private var colorScheme

    static var height: CGFloat { AlbumsGlass.header + 20 }

    var body: some View {
        let dark = colorScheme == .dark
        ZStack(alignment: .top) {
            VariableBlur(radius: 12)
            LinearGradient(stops: [.init(color: tint(dark).opacity(dark ? 0.45 : 0.6), location: 0),
                                   .init(color: tint(dark).opacity(dark ? 0.25 : 0.35), location: 0.45),
                                   .init(color: tint(dark).opacity(0), location: 1)],
                           startPoint: .top, endPoint: .bottom)
        }
        .frame(height: Self.height)
        .clipShape(UnevenRoundedRectangle(topLeadingRadius: corner, topTrailingRadius: corner, style: .continuous))
        .allowsHitTesting(false)
    }

    /// The colour of the glass: warm white in light mode, near black in dark mode.
    private func tint(_ dark: Bool) -> Color {
        dark ? Color(red: 0.08, green: 0.05, blue: 0.06) : Color(red: 0.99, green: 0.95, blue: 0.93)
    }
}

/// A blur whose radius grows from nothing at the bottom to `radius` at the top, through Core Animation's variable blur
/// filter on a backdrop layer, which blurs what the window draws behind it. Both are private, so without them the
/// view draws nothing and the title row only has its tint.
private struct VariableBlur: NSViewRepresentable {
    let radius: CGFloat

    func makeNSView(context _: Context) -> VariableBlurView { VariableBlurView(radius: radius) }

    func updateNSView(_: VariableBlurView, context _: Context) {}
}

final class VariableBlurView: NSView {
    init(radius: CGFloat) {
        super.init(frame: .zero)
        wantsLayer = true
        guard let backdropClass = NSClassFromString("CABackdropLayer") as? CALayer.Type,
              let filterClass = NSClassFromString("CAFilter") as? NSObject.Type,
              filterClass.responds(to: NSSelectorFromString("filterWithType:")),
              let filter = filterClass.perform(NSSelectorFromString("filterWithType:"), with: "variableBlur")?.takeUnretainedValue() as? NSObject
        else { return }
        filter.setValue(radius, forKey: "inputRadius")
        filter.setValue(Self.mask, forKey: "inputMaskImage")
        filter.setValue(true, forKey: "inputNormalizeEdges")
        let backdrop = backdropClass.init()
        backdrop.filters = [filter]
        layer?.addSublayer(backdrop)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.sublayers?.first?.frame = bounds
        CATransaction.commit()
    }

    override func hitTest(_: NSPoint) -> NSView? { nil }

    /// Full blur over the top third, then an eased fall to none at the bottom, so no edge shows where it ends.
    private static let mask: CGImage? = {
        let height = 128
        guard let context = CGContext(data: nil, width: 1, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(),
                                      bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue)
        else { return nil }
        for row in 0 ..< height {
            // CoreGraphics counts rows up from the bottom.
            let fromTop = 1 - (Double(row) + 0.5) / Double(height)
            let t = min(1, max(0, (fromTop - 0.3) / 0.7))
            let alpha = 1 - t * t * (3 - 2 * t)
            context.setFillColor(CGColor(gray: 0, alpha: alpha))
            context.fill(CGRect(x: 0, y: row, width: 1, height: 1))
        }
        return context.makeImage()
    }()
}

/// A tile of a grid of covers: the cover, the names under it, and a fill behind both while the tile is picked or under the
/// pointer.
struct CabinetTile<Cover: View, Corner: View, Names: View>: View {
    let on: Bool
    let over: Bool
    /// The next click plays it, which a play button in the middle of the cover says.
    let plays: Bool
    let palette: Palette
    @ViewBuilder let cover: Cover
    @ViewBuilder let corner: Corner
    @ViewBuilder let names: Names

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            cover
                .frame(width: CabinetGrid.cover, height: CabinetGrid.cover)
                .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                .shadow(color: .black.opacity(0.22), radius: 3, y: 1.5)
                .overlay(alignment: .topTrailing) { corner.padding(5) }
                .overlay {
                    if plays {
                        Image(systemName: "play.fill")
                            .font(.system(size: 15, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 36, height: 36)
                            .background(Circle().fill(.black.opacity(0.45)))
                    }
                }
                .padding(.bottom, 4)
            names
        }
        .lineLimit(1)
        .truncationMode(.tail)
        .frame(width: CabinetGrid.cover, alignment: .leading)
        .padding(CabinetGrid.inset)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(palette.ink.opacity(on ? 0.12 : over ? 0.06 : 0)))
        .contentShape(Rectangle())
    }
}

/// The albums as covers in rows, the album picked filled in. A click on a cover picks its album, a click on the album
/// picked plays it, and a right-click opens the same menu as on a sleeve.
private struct AlbumGrid: View {
    @ObservedObject var model: AlbumCabinetModel
    @ObservedObject var covers: CabinetCovers
    @ObservedObject var picked: PickedFront
    let palette: Palette
    @Environment(\.renderingPreview) private var renderingPreview
    @State private var hovered: String?

    /// A cover with the title and the artist under it.
    static let rowHeight = CabinetGrid.cell + 34

    var body: some View {
        let albums = model.shown
        Group {
            if renderingPreview {
                let range = gridRows(count: albums.count, picked: picked.index, columns: CabinetGrid.columns, height: CabinetLayout.height,
                                     rowHeight: Self.rowHeight)
                LazyVGrid(columns: gridColumns(CabinetGrid.columns), spacing: CabinetGrid.rowSpacing) {
                    ForEach(Array(range), id: \.self) { tile(albums[$0], index: $0) }
                }
                .padding(.vertical, 10)
                // Both bounds, so the frame keeps the height of the glass instead of growing to the rows.
                .frame(minHeight: 0, maxHeight: .infinity, alignment: .top)
                .clipped()
            } else {
                ScrollViewReader { reader in
                    ScrollView(.vertical) {
                        LazyVGrid(columns: gridColumns(CabinetGrid.columns), spacing: CabinetGrid.rowSpacing) {
                            ForEach(Array(albums.enumerated()), id: \.element.id) { index, album in tile(album, index: index).id(album.id) }
                        }
                        .padding(.vertical, 10)
                    }
                    .modifier(ReportsRowsUnderTitleRow())
                    .onAppear { if albums.indices.contains(picked.index) { centre(reader, on: albums[picked.index].id) } }
                    // The keys keep the album picked in sight, Jump to and Show in Library bring it to the middle, and a
                    // new order moves the grid to it.
                    .onChange(of: ScrollTarget(value: picked.index, revealed: model.revealed)) { old, new in
                        guard model.shown.indices.contains(new.value) else { return }
                        scroll(reader, to: model.shown[new.value].id, revealed: new.revealed != old.revealed)
                    }
                    .onChange(of: albums.map(\.id)) { _, ids in
                        if ids.indices.contains(picked.index) { reader.scrollTo(ids[picked.index], anchor: .center) }
                    }
                }
                .keepsDrag()
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func tile(_ album: MacAlbum, index: Int) -> some View {
        let on = index == picked.index
        let over = hovered == album.id
        return CabinetTile(on: on, over: over, plays: on && over, palette: palette) {
            cover(album)
        } corner: {
            if over, !renderingPreview, !OpenIn.album(album).isEmpty {
                OpenInButton(palette: palette, size: 24, overCover: true, places: { OutLinkMenu.places(OpenIn.album(album), besides: album) }) { OpenIn.album(album) }
            }
        } names: {
            Text(album.title)
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .foregroundStyle(palette.ink)
            Text(album.artist)
                .font(.system(size: 11, weight: .medium, design: .rounded))
                .foregroundStyle(palette.muted)
        }
        .onTapGesture { model.gridClick(index) }
        // The pointer can enter and leave a tile before the grid draws again, so the leave reads what is hovered now
        // instead of `over`, which the last drawing captured.
        .onHover { hovered = $0 ? album.id : hovered == album.id ? nil : hovered }
        .overlay { if !renderingPreview { RightClick { event, view in
            model.select(index)
            model.menu(for: index, event: event, in: view)
        } } }
        .onAppear { covers.requestTile(album) }
        .onDisappear { covers.tileGone(album.id) }
        .help(album.title)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction(named: "Play") { model.select(index); model.playFront() }
    }

    @ViewBuilder private func cover(_ album: MacAlbum) -> some View {
        if let image = covers.tiles[album.id] ?? covers.clean[album.id] {
            Image(nsImage: image).resizable().interpolation(.high).aspectRatio(contentMode: .fill)
        } else {
            ZStack {
                palette.ink.opacity(0.08)
                Image(systemName: "music.note")
                    .font(.system(size: 26, weight: .regular))
                    .foregroundStyle(palette.muted.opacity(0.5))
            }
        }
    }
}

/// The recordings as a list in place of the riffle while the style is Grid: each one with its sleeve, its name, its date,
/// its length and a bar of the kinds heard in it, newest first. A click picks a recording and a click on the one picked
/// plays it, as in the grid, ↑ and ↓ move between them, and Return plays the one picked.
private struct RecordingList: View {
    @ObservedObject var model: AlbumCabinetModel
    @ObservedObject var covers: CabinetCovers
    @ObservedObject var sleeves: RecordingSleeves
    @ObservedObject var picked: PickedFront
    let palette: Palette
    @Environment(\.renderingPreview) private var renderingPreview
    @State private var hovered: String?

    static let thumb: CGFloat = 40
    static let dateWidth: CGFloat = 92
    static let lengthWidth: CGFloat = 70
    static let soundWidth: CGFloat = 120
    static let spacing: CGFloat = 12

    var body: some View {
        let recordings = model.shown
        VStack(spacing: 0) {
            columns
            if renderingPreview {
                // ImageRenderer draws no scroll view, so `--render` gets the rows around the one picked.
                let first = max(0, min(picked.index - 2, recordings.count - 7))
                VStack(spacing: 2) {
                    ForEach(Array(recordings.enumerated().dropFirst(first).prefix(7)), id: \.element.id) { item in row(item.element, index: item.offset) }
                }
                .frame(maxHeight: .infinity, alignment: .top)
                .clipped()
            } else {
                ScrollViewReader { reader in
                    ScrollView(.vertical) {
                        LazyVStack(spacing: 2) {
                            ForEach(Array(recordings.enumerated()), id: \.element.id) { index, recording in row(recording, index: index).id(recording.id) }
                        }
                        .padding(.bottom, 10)
                    }
                    .onAppear { if recordings.indices.contains(picked.index) { centre(reader, on: recordings[picked.index].id) } }
                    // The keys keep the recording picked in sight, and a song played elsewhere brings it to the middle.
                    .onChange(of: ScrollTarget(value: picked.index, revealed: model.revealed)) { old, new in
                        guard model.shown.indices.contains(new.value) else { return }
                        scroll(reader, to: model.shown[new.value].id, revealed: new.revealed != old.revealed)
                    }
                }
                .keepsDrag()
            }
        }
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    /// The names of the columns, over the rows, which scroll under them.
    private var columns: some View {
        HStack(spacing: Self.spacing) {
            Color.clear.frame(width: Self.thumb, height: 1)
            Text("Name").frame(maxWidth: .infinity, alignment: .leading)
            Text("Date").frame(width: Self.dateWidth, alignment: .leading)
            Text("Length").frame(width: Self.lengthWidth, alignment: .leading)
            Text("Sound").frame(width: Self.soundWidth, alignment: .leading)
        }
        .font(.system(size: 11.5, weight: .semibold, design: .rounded))
        .foregroundStyle(palette.muted)
        .padding(.horizontal, 6)
        .padding(.top, 4)
        .padding(.bottom, 6)
        .accessibilityHidden(true)
    }

    private func row(_ recording: MacAlbum, index: Int) -> some View {
        let on = index == picked.index
        let over = hovered == recording.id
        let duration = recording.songs.first?.duration ?? 0
        let source = recording.songs.first.flatMap { sleeves.sources[$0.url.standardizedFileURL.path] }
        return HStack(spacing: Self.spacing) {
            thumbnail(recording)
                .frame(width: Self.thumb, height: Self.thumb)
                .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                .shadow(color: .black.opacity(0.18), radius: 2, y: 1)
                // The recording picked plays on the next click.
                .overlay {
                    if on, over {
                        Image(systemName: "play.fill")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 26, height: 26)
                            .background(Circle().fill(.black.opacity(0.45)))
                    }
                }
            HStack(spacing: 6) {
                Text(recording.title)
                    .font(.system(size: 13.5, weight: .semibold, design: .rounded))
                    .foregroundStyle(palette.ink)
                    .truncationMode(.tail)
                if model.newRecordings.contains(recording.id) { NewMark() }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(RecordingShelf.dateText(recording.added))
                .frame(width: Self.dateWidth, alignment: .leading)
            Text(duration > 0 ? RecordingShelf.length(duration) : "")
                .monospacedDigit()
                .frame(width: Self.lengthWidth, alignment: .leading)
            KindBar(source: source, palette: palette)
                .frame(width: Self.soundWidth, height: 6)
        }
        .font(.system(size: 12, weight: .medium, design: .rounded))
        .foregroundStyle(palette.muted)
        .lineLimit(1)
        .padding(6)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(palette.ink.opacity(on ? 0.12 : over ? 0.06 : 0)))
        .contentShape(Rectangle())
        .onTapGesture { model.gridClick(index) }
        // The pointer can enter and leave a row before the list draws again, so the leave reads what is hovered now.
        .onHover { hovered = $0 ? recording.id : hovered == recording.id ? nil : hovered }
        .overlay { if !renderingPreview { RightClick { event, view in
            model.select(index)
            model.menu(for: index, event: event, in: view)
        } } }
        .onAppear {
            covers.requestTile(recording)
            sleeves.request(recording)
        }
        .onDisappear { covers.tileGone(recording.id) }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction(named: "Play") {
            model.select(index)
            model.playFront()
        }
    }

    @ViewBuilder private func thumbnail(_ recording: MacAlbum) -> some View {
        if let image = covers.tiles[recording.id] ?? covers.clean[recording.id] {
            Image(nsImage: image).resizable().interpolation(.high).aspectRatio(contentMode: .fill)
        } else {
            ZStack {
                palette.ink.opacity(0.08)
                Image(systemName: "mic")
                    .font(.system(size: 14, weight: .regular))
                    .foregroundStyle(palette.muted.opacity(0.5))
            }
        }
    }
}

/// The kinds heard in a recording from its start to its end, each run in the colour of its kind, as the strip under a
/// recording's waveform colours them. A recording without what was heard in it, like one from the iPhone, has a plain
/// bar.
private struct KindBar: View {
    let source: RecordingSleeveSource?
    let palette: Palette
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Canvas { context, size in
            let shape = Path(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: size.height / 2)
            context.clip(to: shape)
            guard let kinds = source?.kinds, !kinds.isEmpty else {
                context.fill(shape, with: .color(palette.ink.opacity(0.12)))
                return
            }
            var start = 0
            while start < kinds.count {
                var end = start
                while end < kinds.count, kinds[end] == kinds[start] { end += 1 }
                let from = size.width * CGFloat(start) / CGFloat(kinds.count), to = size.width * CGFloat(end) / CGFloat(kinds.count)
                context.fill(Path(CGRect(x: from, y: 0, width: to - from, height: size.height)), with: .color(kinds[start].color(palette, colorScheme)))
                start = end
            }
        }
        .accessibilityHidden(true)
    }
}

/// The artists as their records in rows, the artist picked filled in, with their record turning. A click on an artist
/// picks them, and the riffle beside the grid shows their albums.
private struct ArtistGrid: View {
    @ObservedObject var model: AlbumCabinetModel
    @ObservedObject var covers: CabinetCovers
    let palette: Palette
    @Environment(\.renderingPreview) private var renderingPreview
    @State private var hovered: String?

    static let rowHeight = CabinetGrid.cell + 32

    var body: some View {
        let artists = model.artists
        let picked = artists.firstIndex { $0.id == model.artist } ?? 0
        Group {
            if renderingPreview {
                let range = gridRows(count: artists.count, picked: picked, columns: CabinetGrid.columns, height: CabinetLayout.height,
                                     rowHeight: Self.rowHeight)
                LazyVGrid(columns: gridColumns(CabinetGrid.columns), spacing: CabinetGrid.rowSpacing) {
                    ForEach(Array(range), id: \.self) { tile(artists[$0]) }
                }
                .padding(.vertical, 10)
                // Both bounds, so the frame keeps the height of the glass instead of growing to the rows.
                .frame(minHeight: 0, maxHeight: .infinity, alignment: .top)
                .clipped()
            } else {
                ScrollViewReader { reader in
                    ScrollView(.vertical) {
                        LazyVGrid(columns: gridColumns(CabinetGrid.columns), spacing: CabinetGrid.rowSpacing) {
                            ForEach(artists) { tile($0).id($0.id) }
                        }
                        .padding(.vertical, 10)
                    }
                    .modifier(ReportsRowsUnderTitleRow())
                    .onAppear { if let id = model.artist { centre(reader, on: id) } }
                    .onChange(of: ScrollTarget(value: model.artist, revealed: model.revealed)) { old, new in
                        guard let id = new.value else { return }
                        scroll(reader, to: id, revealed: new.revealed != old.revealed)
                    }
                    .onChange(of: model.artistOrder) { _, _ in
                        guard let id = model.artist else { return }
                        reader.scrollTo(id, anchor: .center)
                    }
                }
                .keepsDrag()
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func tile(_ artist: LibraryArtist) -> some View {
        let on = artist.id == model.artist
        let over = hovered == artist.id
        return VStack(spacing: 2) {
            ArtistRecord(artist: artist, picked: on, front: model.pickedFront, covers: covers, size: CabinetGrid.cover - 8)
                .frame(width: CabinetGrid.cover, height: CabinetGrid.cover)
                .overlay(alignment: .topTrailing) {
                    if over, !renderingPreview, !OpenIn.artist(artist).isEmpty {
                        OpenInButton(palette: palette, size: 24) { OpenIn.artist(artist) }
                    }
                }
                .padding(.bottom, 4)
            Text(artist.name)
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .foregroundStyle(palette.ink)
            Text(ArtistList.detail(artist, order: model.artistOrder))
                .font(.system(size: 11, weight: .medium, design: .rounded))
                .foregroundStyle(palette.muted)
        }
        .lineLimit(1)
        .truncationMode(.tail)
        .frame(width: CabinetGrid.cover)
        .padding(CabinetGrid.inset)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(palette.ink.opacity(on ? 0.12 : over ? 0.06 : 0)))
        .contentShape(Rectangle())
        .onTapGesture { model.selectArtist(artist.id) }
        .onHover { hovered = $0 ? artist.id : hovered == artist.id ? nil : hovered }
        .overlay { if !renderingPreview { RightClick { event, view in
            model.selectArtist(artist.id)
            OutLinkMenu.popUpContextMenu(OpenIn.artist(artist), with: event, for: view)
        } } }
        .onAppear { covers.requestTile(artist.albums[0]) }
        .onDisappear { covers.tileGone(artist.albums[0].id) }
        .help(artist.name)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
    }
}

/// Takes only right-clicks, for the menu of a tile, and lets the other clicks through to the tile under it.
struct RightClick: NSViewRepresentable {
    let action: (NSEvent, NSView) -> Void

    func makeNSView(context _: Context) -> RightClickView { RightClickView() }

    func updateNSView(_ view: RightClickView, context _: Context) { view.action = action }
}

final class RightClickView: NSView {
    fileprivate var action: (NSEvent, NSView) -> Void = { _, _ in }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let type = NSApp.currentEvent?.type, type == .rightMouseDown || type == .rightMouseUp else { return nil }
        return super.hitTest(point)
    }

    override func acceptsFirstMouse(for _: NSEvent?) -> Bool { true }

    override func rightMouseDown(with event: NSEvent) { action(event, self) }
}

/// An artist's record in the list: black vinyl with a few grooves catching the light, like the record behind the front
/// sleeve, the cover on its label, or the artist's initials when there is no cover. The picked artist's record turns,
/// with the album in front on its label.
private struct ArtistRecord: View {
    let artist: LibraryArtist
    let picked: Bool
    @ObservedObject var front: PickedFront
    @ObservedObject var covers: CabinetCovers
    /// The side of the record: small in the list, large in the grid.
    var size: CGFloat = Self.listSize
    static let listSize: CGFloat = 40
    @Environment(\.renderingPreview) private var renderingPreview
    @Environment(\.displayScale) private var displayScale

    /// Seconds for one turn.
    static let turn: Double = 3.4
    /// The label's share of the record, larger than a real label's, so the artist's cover reads in a small record.
    static let label: CGFloat = 0.56

    var body: some View {
        let turns = picked && !renderingPreview && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        Group {
            if turns {
                // Core Animation turns a picture of the record, so the app draws nothing on each frame of the turn,
                // which SwiftUI would draw again and again.
                TurningRecord(image: picture, turn: Self.turn)
            } else {
                disc
            }
        }
        // The light on the vinyl stays still while the record turns under it.
        .overlay(Circle().fill(AngularGradient(colors: [.white.opacity(0), .white.opacity(0.09), .white.opacity(0), .white.opacity(0.07), .white.opacity(0)],
                                               center: .center, angle: .degrees(20))))
        .frame(width: size, height: size)
        .shadow(color: .black.opacity(0.3), radius: max(1.5, size / 30), y: max(1, size / 40))
    }

    /// The record drawn once, for Core Animation to turn.
    private var picture: CGImage? {
        let renderer = ImageRenderer(content: disc.frame(width: size, height: size))
        renderer.scale = displayScale
        return renderer.cgImage
    }

    private var disc: some View {
        ZStack {
            Canvas { context, size in
                let r = size.width / 2
                func circle(_ radius: CGFloat) -> Path { Path(ellipseIn: CGRect(x: r - radius, y: r - radius, width: 2 * radius, height: 2 * radius)) }
                context.fill(circle(r), with: .color(Color(white: 0.09)))
                // The same grooves on every record, evenly between the label and the rim, whatever the artist's albums.
                let inner = r * (Self.label + 0.035), outer = r * 0.93
                context.stroke(circle(inner), with: .color(.white.opacity(0.1)), lineWidth: 0.5)
                let grooves = 4
                for groove in 1 ... grooves {
                    let radius = inner + (outer - inner) * CGFloat(groove) / CGFloat(grooves)
                    context.stroke(circle(radius), with: .color(.white.opacity(groove % 2 == 0 ? 0.06 : 0.035)), lineWidth: 0.6)
                }
            }
            label
                .frame(width: size * Self.label, height: size * Self.label)
                .clipShape(Circle())
            Circle().fill(Color(white: 0.02)).frame(width: max(2.4, size * 0.04), height: max(2.4, size * 0.04))
        }
    }

    @ViewBuilder private var label: some View {
        let album = picked && artist.albums.indices.contains(front.index) ? artist.albums[front.index] : artist.albums[0]
        if let cover = covers.clean[album.id] ?? covers.tiles[album.id] ?? covers.spines[album.id] {
            Image(nsImage: cover).resizable().interpolation(.high).aspectRatio(contentMode: .fill)
        } else {
            ZStack {
                Color(white: 0.32)
                // Under the spindle hole, in the lower half of the label.
                Text(initials)
                    .font(.system(size: size * Self.label * 0.34, weight: .heavy, design: .rounded))
                    .foregroundStyle(.white.opacity(0.85))
                    .offset(y: size * Self.label * 0.18)
            }
        }
    }

    private var initials: String {
        String(artist.name.split(separator: " ").prefix(2).compactMap(\.first)).uppercased()
    }
}

/// A picture turning clockwise in a layer, at one turn each `turn` seconds.
private struct TurningRecord: NSViewRepresentable {
    let image: CGImage?
    let turn: Double

    func makeNSView(context _: Context) -> TurningRecordView {
        TurningRecordView(turn: turn)
    }

    func updateNSView(_ view: TurningRecordView, context _: Context) {
        view.disc.contents = image
    }
}

final class TurningRecordView: NSView {
    init(turn: Double) {
        self.turn = turn
        super.init(frame: .zero)
        wantsLayer = true
        disc.contentsGravity = .resizeAspect
        layer?.addSublayer(disc)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError() }

    let disc = CALayer()

    /// Clicks go to the row under the record.
    override func hitTest(_: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        disc.bounds = bounds
        disc.position = CGPoint(x: bounds.midX, y: bounds.midY)
        CATransaction.commit()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        disc.contentsScale = window?.backingScaleFactor ?? 2
        guard window != nil, disc.animation(forKey: "turn") == nil else { return }
        let spin = CABasicAnimation(keyPath: "transform.rotation.z")
        spin.fromValue = 0
        spin.toValue = -2 * Double.pi
        spin.duration = turn
        spin.repeatCount = .infinity
        spin.isRemovedOnCompletion = false
        disc.add(spin, forKey: "turn")
    }

    private let turn: Double
}

/// An artist's albums as spines on a shelf, on the right of their row, with the album in front of the riffle raised.
/// Under Most played, the height of a spine stands for the album's plays. A click on a spine brings that album to the
/// front.
private struct ArtistShelf: View {
    let artist: LibraryArtist
    let picked: Bool
    /// The most plays of one album, under Most played.
    let plays: Int?
    @ObservedObject var front: PickedFront
    @ObservedObject var covers: CabinetCovers
    let palette: Palette
    let pick: (Int) -> Void

    /// The spines that a shelf shows at most.
    static let most = 16
    /// The width that the spines of a long shelf share.
    static let room: CGFloat = 90

    var body: some View {
        let albums = Array(artist.albums.prefix(Self.most))
        let width = max(3, min(7, Self.room / CGFloat(albums.count) - 1.5))
        HStack(alignment: .bottom, spacing: 1.5) {
            ForEach(Array(albums.enumerated()), id: \.element.id) { index, album in
                spine(album, index: index, width: width)
            }
        }
        .padding(.horizontal, 3)
        .padding(.bottom, 3)
        .background(alignment: .bottom) {
            RoundedRectangle(cornerRadius: 1.5).fill(palette.ink.opacity(0.14)).frame(height: 3).padding(.horizontal, -3)
        }
        .frame(height: ArtistRecord.listSize, alignment: .bottom)
        .animation(.easeOut(duration: 0.2), value: picked ? front.index : -1)
    }

    private func spine(_ album: MacAlbum, index: Int, width: CGFloat) -> some View {
        let raised = picked && index == front.index
        let shape = UnevenRoundedRectangle(topLeadingRadius: 1.5, topTrailingRadius: 1.5)
        return Group {
            if let cover = covers.spines[album.id] ?? covers.clean[album.id] {
                Image(nsImage: cover).resizable().interpolation(.medium).aspectRatio(contentMode: .fill)
            } else {
                palette.ink.opacity(0.22)
            }
        }
        .frame(width: width, height: height(album, index: index))
        .clipShape(shape)
        // The band of a label near the top of the spine.
        .overlay(alignment: .top) { Rectangle().fill(.white.opacity(0.55)).frame(height: 1.5).padding(.horizontal, width > 4 ? 1 : 0).padding(.top, 4) }
        .offset(y: raised ? -4 : 0)
        .contentShape(shape)
        .onTapGesture { pick(index) }
        .help(album.title)
    }

    /// The same height for an album each time, from its name, or its share of the plays under Most played.
    private func height(_ album: MacAlbum, index: Int) -> CGFloat {
        if let plays {
            let share = artist.albumPlays.indices.contains(index) ? Double(artist.albumPlays[index]) / Double(max(plays, 1)) : 0
            return 8 + 24 * sqrt(share)
        }
        let seed = album.id.utf8.reduce(0) { ($0 &* 31 &+ Int($1)) & 0xFFFF }
        return 22 + CGFloat(seed % 9)
    }
}

/// A gesture in the hints, drawn like a keycap with a symbol and its word.
private struct GestureCap: View {
    let symbol: String
    let text: String
    let palette: Palette

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: symbol).font(.system(size: 8.5, weight: .semibold))
            Text(text).font(.system(size: 10, weight: .semibold, design: .rounded))
        }
        .foregroundStyle(palette.ink.opacity(0.8))
        .padding(.horizontal, 4)
        .frame(minHeight: 16)
        .background(RoundedRectangle(cornerRadius: 4).fill(palette.ink.opacity(0.07)))
        .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(palette.ink.opacity(0.18), lineWidth: 0.5))
        .fixedSize()
    }
}

/// The sleeves near the front, drawn on every frame of a riffle with transforms, opacity and order only, the title of
/// the front album under it, or over it in an upright riffle, and the view that takes the pointer over them. The front
/// cover turns over to its album's songs, which `CabinetBackContent` draws on its back.
private struct CabinetStage: View {
    @ObservedObject var model: AlbumCabinetModel
    @ObservedObject var flow: CabinetFlow
    @ObservedObject var covers: CabinetCovers
    let palette: Palette
    let layout: CabinetLayout
    @Environment(\.renderingPreview) private var renderingPreview
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The place in `shown` of the album whose cover turns.
    private var flipped: Int? {
        guard let id = flow.flippedID else { return nil }
        return model.shown.firstIndex { $0.id == id }
    }

    var body: some View {
        let flipped = flipped
        ZStack(alignment: .topLeading) {
            sleeves(layout, flipped: flipped)
                // The stacks fade out at both ends of the glass, or at the top and the bottom of the column.
                .mask {
                    LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.06),
                                           .init(color: .black, location: 0.94), .init(color: .clear, location: 1)],
                                   startPoint: layout.vertical ? .top : .leading, endPoint: layout.vertical ? .bottom : .trailing)
                }
            if let flipped {
                // Under the view that takes the pointer, which lets the clicks and scrolls over the list through to it.
                back(model.shown[flipped], index: flipped)
            }
            if layout.vertical {
                overCaption(layout)
            } else {
                // The back of a turned cover has the title.
                caption(layout)
                    .opacity(flow.flippedID == nil ? 1 : 0)
                    .animation(.easeOut(duration: 0.2), value: flow.flippedID == nil)
            }
            if !renderingPreview {
                CabinetInput(model: model, layout: layout)
                    .accessibilityElement()
                    .accessibilityLabel(model.view == .recordings ? "Recordings" : "Albums")
                    .accessibilityValue(accessibilityValue)
                    .accessibilityAdjustableAction { direction in
                        switch direction {
                        case .increment: model.step(1)
                        case .decrement: model.step(-1)
                        @unknown default: break
                        }
                    }
                    .accessibilityAction(named: "Play") { model.playFront() }
                    // The swipe across the front cover and T, which turn it over to its songs and back.
                    .accessibilityActions {
                        if model.turns {
                            Button(model.turned ? "Close tracks" : "Tracks") { model.toggleBack() }
                        }
                    }
            }
        }
        .frame(width: layout.size.width, height: layout.size.height, alignment: .topLeading)
    }

    /// The back of the turned cover, with the same turn and place as its front, which the sleeves draw.
    private func back(_ album: MacAlbum, index: Int) -> some View {
        let side = layout.side
        let angle = flow.turn
        let radians = angle * .pi / 180
        let d = Double(index) - flow.pos
        let sides = layout.sides(pos: flow.pos, count: model.shown.count)
        let placement = (d < 0 ? sides.before : sides.after).place(d)
        let shows = cos(radians) < 0
        let ready = flow.backReady
        // Landed on its back in front, the list is drawn where it lies, with no transform at all, so it takes clicks and
        // scrolls there. With Reduce Motion the back fades in over the cover instead of turning.
        let transform = if ready, abs(d) < 0.001 {
            CATransform3DIdentity
        } else if reduceMotion {
            placement.transform
        } else {
            CATransform3DConcat(layout.geometry.turn(angle - 180), placement.transform)
        }
        return CabinetBackContent(album: album, cover: covers.clean[album.id] ?? covers.images[album.id], side: side, radius: layout.radius,
                                  playing: model.playing?.standardizedFileURL.path, selection: model.backSelection, picked: model.backPicked,
                                  keysHeard: model.keysHeard, menu: SongListMenu(model: model, album: album),
                                  order: model.shuffledOrder(of: album), shuffles: model.shuffles(album), save: model.orderSave(album),
                                  plays: model.playerPlays, key: { [model] in model.songKey(album, $0)?.short },
                                  tempo: { [model] in model.songTempo(album, $0) },
                                  play: { [model] in model.playBackSong($0) }, heading: { [flow] in flow.backHeading = $0 },
                                  shuffle: { [model] in model.shuffleSongs(of: album) }, playInOrder: { [model] in model.playSongsInOrder(of: album) },
                                  saveOrder: { [model] in model.saveOrder(of: album) },
                                  // The riffle's view over the stage lets the clicks on these buttons through.
                                  button: { [flow] name, rect in flow.backButtons[name] = rect })
            .equatable()
            .overlay {
                // Shaded as it turns edge-on, like the front.
                if !reduceMotion, !ready {
                    RoundedRectangle(cornerRadius: layout.radius, style: .continuous)
                        .fill(.black.opacity(abs(sin(radians)) * 0.35 + placement.shade))
                        .allowsHitTesting(false)
                }
            }
            .projectionEffect(ProjectionTransform(transform))
            .opacity(reduceMotion ? (1 - cos(radians)) / 2 * placement.opacity : shows ? placement.opacity : 0)
            // The list scrolls and its songs play once the cover stands still on its back.
            .allowsHitTesting(ready)
            .accessibilityHidden(!shows)
            .frame(width: side, height: side)
            .offset(x: layout.front.minX, y: layout.front.minY)
            .frame(width: layout.size.width, height: layout.size.height, alignment: .topLeading)
    }

    private var accessibilityValue: String {
        guard let album = model.frontAlbum else { return "" }
        return "\(album.title), \(Self.subtitle(album)), \(FeedbackKit.spaced(flow.front + 1)) of \(FeedbackKit.spaced(model.shown.count))"
    }

    /// The artist, or for a folder of songs without tags (named after the folder, like its artist), its song count. A
    /// recording has its date and its length.
    static func subtitle(_ album: MacAlbum) -> String {
        if RecordingShelf.isRecording(album) { return RecordingShelf.detail(album) }
        guard album.untagged else { return album.artist }
        return album.songs.count == 1 ? "1 song" : "\(FeedbackKit.spaced(album.songs.count)) songs"
    }

    private func sleeves(_ layout: CabinetLayout, flipped: Int?) -> some View {
        let albums = model.shown
        let pos = flow.pos
        let count = albums.count
        let side = layout.side
        let geometry = layout.geometry
        let sides = layout.sides(pos: pos, count: count)
        let lo = max(0, Int((pos - geometry.range).rounded(.up)))
        let hi = min(count - 1, Int((pos + geometry.range).rounded(.down)))
        // Read only while a cover turns, so a riffle doesn't redraw for it.
        let turn = flipped == nil ? 0 : flow.turn
        let radians = turn * .pi / 180
        return ZStack {
            if lo <= hi {
                ForEach(Array(albums[lo ... hi].enumerated()), id: \.element.id) { offset, album in
                    let d = Double(lo + offset) - pos
                    let placement = (d < 0 ? sides.before : sides.after).place(d)
                    let cover = covers.images[album.id]
                    let turned = lo + offset == flipped
                    // Its front faces the eye until the turn passes edge-on. With Reduce Motion it fades instead.
                    let face = !turned ? 1 : reduceMotion ? (1 + cos(radians)) / 2 : cos(radians) >= 0 ? 1.0 : 0
                    let shade = turned && !reduceMotion ? abs(sin(radians)) * 0.35 : 0
                    CabinetSleeve(album: album, cover: cover, side: side, radius: layout.radius, palette: palette,
                                  isNew: model.newRecordings.contains(album.id))
                        .equatable()
                        .overlay {
                            // The shrink wrap's sheen, which slides as the sleeve tilts. A sleeve without a cover has no styles.
                            if cover != nil, covers.worn, let sheen = SleeveWear.of(album: album.id).sheen {
                                SleeveSheenBands(shape: sheen, side: side, radius: layout.radius, offset: d, vertical: layout.vertical)
                            }
                        }
                        .overlay {
                            RoundedRectangle(cornerRadius: layout.radius, style: .continuous).fill(.black.opacity(placement.shade + shade))
                        }
                        .projectionEffect(ProjectionTransform(turned && !reduceMotion
                                ? CATransform3DConcat(geometry.turn(turn), placement.transform) : placement.transform))
                        .opacity(placement.opacity * face)
                        .zIndex(placement.zIndex)
                }
                // The column of an upright riffle has no room for a record beside the sleeve, as on the iPhone.
                if !layout.vertical {
                    let front = min(max(Int(pos.rounded()), 0), count - 1)
                    let placement = geometry.place(Double(front) - pos)
                    let record = side * 0.92
                    // One record for whichever sleeve is in front, behind it, so the records don't pile up in the stacks.
                    CabinetRecord(cover: covers.clean[albums[front].id], size: record)
                        .offset(x: side * (1 + CabinetLayout.peek) - record)
                        .frame(width: side, height: side, alignment: .leading)
                        .projectionEffect(ProjectionTransform(placement.transform))
                        .zIndex(placement.zIndex - 0.5)
                }
            }
        }
        .frame(width: side, height: side)
        .offset(x: layout.front.minX, y: layout.front.minY)
        .frame(width: layout.size.width, height: layout.size.height, alignment: .topLeading)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// The title and artist of the front album, under its sleeve.
    private func caption(_ layout: CabinetLayout) -> some View {
        let sleeve = layout.front
        let width = layout.side * 1.6
        return VStack(spacing: 2) {
            if let album = model.frontAlbum {
                Text(album.title)
                    .font(.system(size: 15, weight: .semibold, design: .rounded))
                    .foregroundStyle(palette.ink)
                Text(Self.subtitle(album))
                    .font(.system(size: 12, weight: .medium, design: .rounded))
                    .foregroundStyle(palette.muted)
            }
        }
        .lineLimit(1)
        .truncationMode(.tail)
        .frame(width: width)
        .offset(x: sleeve.midX - width / 2, y: sleeve.maxY + 12)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// The title and artist of the front album over the lower edge of its sleeve, in white over a shade that darkens
    /// the bottom of the cover, as on the iPhone's column. They tilt with the sleeve and fade out as it leaves the front,
    /// and turn with the cover as if printed on it, hidden while its back shows.
    private func overCaption(_ layout: CabinetLayout) -> some View {
        let side = layout.side
        let inset = (side * 0.07).rounded()
        let front = min(max(Int(flow.pos.rounded()), 0), max(model.shown.count - 1, 0))
        let d = Double(front) - flow.pos
        let turning = model.shown.indices.contains(front) && flow.flippedID == model.shown[front].id
        let angle = turning ? flow.turn : 0
        let radians = angle * .pi / 180
        // As the front cover's face in `sleeves`: hidden past edge-on, or faded with Reduce Motion.
        let face = !turning ? 1 : reduceMotion ? (1 + cos(radians)) / 2 : cos(radians) >= 0 ? 1.0 : 0
        let placement = layout.geometry.place(d).transform
        let transform = turning && !reduceMotion ? CATransform3DConcat(layout.geometry.turn(angle), placement) : placement
        return ZStack(alignment: .bottomLeading) {
            if model.shown.indices.contains(front) {
                let album = model.shown[front]
                LinearGradient(stops: [.init(color: .black.opacity(0), location: 0.45), .init(color: .black.opacity(0.6), location: 1)],
                               startPoint: .top, endPoint: .bottom)
                    .clipShape(RoundedRectangle(cornerRadius: layout.radius, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    // Heavy and semi-condensed, like the type on a sleeve and the iPhone's title.
                    Text(album.title)
                        .font(.system(size: (side * 0.09).rounded(), weight: .heavy).width(Font.Width(-0.1)))
                        .foregroundStyle(.white)
                        .lineLimit(2)
                    Text(Self.subtitle(album))
                        .font(.system(size: 12, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white.opacity(0.85))
                        .lineLimit(1)
                }
                .truncationMode(.tail)
                .shadow(color: .black.opacity(0.45), radius: 6)
                .shadow(color: .black.opacity(0.4), radius: 1.5)
                .padding(inset)
            }
        }
        .frame(width: side, height: side)
        .projectionEffect(ProjectionTransform(transform))
        .offset(x: layout.front.minX, y: layout.front.minY)
        .frame(width: layout.size.width, height: layout.size.height, alignment: .topLeading)
        .opacity(max(0, 1 - abs(d) * 3) * face)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// One sleeve: its album's cover, or a plain sleeve with its title for an album without one. A recording that wasn't
/// played yet has New in its bottom right corner.
struct CabinetSleeve: View, Equatable {
    let album: MacAlbum
    let cover: NSImage?
    let side: CGFloat
    let radius: CGFloat
    let palette: Palette
    var isNew = false

    static func == (a: Self, b: Self) -> Bool {
        a.album.id == b.album.id && a.cover === b.cover && a.side == b.side && a.radius == b.radius && a.isNew == b.isNew
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        ZStack {
            CabinetShadow(side: side, corner: radius, blur: side * 0.035, drop: side * 0.025)
            Group {
                if let cover {
                    Image(nsImage: cover).resizable().interpolation(.high).aspectRatio(contentMode: .fill)
                } else {
                    plain
                }
            }
            .frame(width: side, height: side)
            .clipShape(shape)
            .overlay(shape.strokeBorder(.white.opacity(0.1), lineWidth: 0.5))
            .overlay(alignment: .bottomTrailing) {
                if isNew { NewMark(size: (side * 0.042).rounded()).padding(side * 0.04) }
            }
        }
        .frame(width: side, height: side)
    }

    /// A sleeve of plain card in a muted tone of its own, with the title and the artist in its corner.
    private var plain: some View {
        // A hash that stays the same from launch to launch, unlike `hashValue`.
        let hue = Double(album.id.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xFFFF } % 360) / 360
        return ZStack(alignment: .bottomLeading) {
            Color(hue: hue, saturation: 0.14, brightness: 0.34)
            LinearGradient(colors: [.white.opacity(0.08), .clear, .black.opacity(0.18)], startPoint: .topLeading, endPoint: .bottomTrailing)
            VStack(alignment: .leading, spacing: 3) {
                Text(album.title)
                    .font(.system(size: side * 0.065, weight: .bold, design: .rounded))
                    .foregroundStyle(.white.opacity(0.85))
                    .lineLimit(3)
                Text(album.artist)
                    .font(.system(size: side * 0.048, weight: .medium, design: .rounded))
                    .foregroundStyle(.white.opacity(0.6))
                    .lineLimit(1)
            }
            .padding(side * 0.07)
        }
    }
}

/// The back of the riffle's front cover, turned over, as on the iPhone: the album's title and its artist, and its
/// songs in a list that scrolls inside the cover, over the cover blurred under a veil. A click on a song plays the album
/// from it, and the song that Muskey Player plays has moving bars in place of its number. Its contents change only with
/// the album, the song that plays and the highlight, so a frame of the turn moves them without building the list again.
/// The column of songs beside the grid of Albums draws the same back, taller than wide.
///
/// The songs sit in a well tinted with the cover's colour, with no lines between them, each with its number on a tile
/// as tall as its two lines, as the iPhone's track lists have them. The second line has the length and the tempo in an
/// album of one artist, and the song's artist in an album of several, with the length under the key.
///
/// Shuffle beside the title plays the album in a new smart shuffle on each click, and a right-click on it offers Play in
/// order while the album plays shuffled. While Muskey Player plays the album's songs in another order than the album's,
/// the songs are listed in that order with their own track numbers, Shuffle shows as on, and Save order beside the
/// artist writes that order into the album.
private struct CabinetBackContent: View, Equatable {
    let album: MacAlbum
    let cover: NSImage?
    let side: CGFloat
    /// Taller than `side` in the column beside the grid of Albums, as tall as wide on a cover.
    var height: CGFloat? = nil
    let radius: CGFloat
    /// The path of the file that Muskey Player plays.
    let playing: String?
    let selection: Int?
    /// The songs picked with ⌘-click, ⇧-click or ⇧ and the arrows, which show highlighted in place of `selection`.
    let picked: Set<Int>
    /// Changes when a key is heard for a song, which `key` then finds.
    let keysHeard: Int
    let menu: SongListMenu
    /// The places in `album.songs` in the order that Muskey Player plays them, while that differs from the album's.
    var order: [Int]? = nil
    /// Shuffle shows in the heading, for an album of two songs or more that isn't a recording.
    var shuffles = false
    /// Save order beside the artist, or nil while it isn't offered.
    var save: AlbumCabinetModel.OrderSave? = nil
    /// Muskey Player plays and isn't paused, so the bars on the song that plays move.
    var plays = false
    /// The key known for a song, as the queue writes it.
    let key: (MacAlbum.Song) -> String?
    /// The tempo known for a song.
    var tempo: (MacAlbum.Song) -> Double? = { _ in nil }
    let play: (Int) -> Void
    /// The height of the heading, where a swipe or a drag across turns the cover back.
    let heading: (CGFloat) -> Void
    var shuffle: () -> Void = {}
    var playInOrder: () -> Void = {}
    var saveOrder: () -> Void = {}
    /// Where a button of the heading is, by its name, from the back's top left corner, or nil once it is gone.
    var button: (String, CGRect?) -> Void = { _, _ in }
    @Environment(\.renderingPreview) private var renderingPreview
    @Environment(\.colorScheme) private var colorScheme
    @State private var hovered: Int?

    /// The space that the buttons of the heading are placed in, from the back's top left corner.
    private static let space = "cabinetBack"
    /// The height of Save order, which the row of the artist keeps for an album whose order can be saved.
    private static let buttonHeight: CGFloat = HUDButton.smallHeight

    static func == (a: Self, b: Self) -> Bool {
        a.album == b.album && a.cover === b.cover && a.side == b.side && a.height == b.height && a.radius == b.radius
            && a.playing == b.playing && a.plays == b.plays && a.selection == b.selection && a.picked == b.picked && a.keysHeard == b.keysHeard
            && a.menu == b.menu
            && a.order == b.order && a.shuffles == b.shuffles && a.save == b.save
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let inset = max(14, (side * 0.055).rounded())
        let palette = Palette.of(colorScheme)
        let keys = album.songs.map(key)
        let tall = height ?? side
        let tint = cover.flatMap(CoverListTint.of).map { Color.oklchSRGB(colorScheme == .dark ? 0.77 : 0.5, $0.chroma, $0.hue) }
        // The songs sit in a well tinted with the cover's colour, a little inside the cover's edges.
        let well = RoundedRectangle(cornerRadius: max(0, radius - Self.wellInset), style: .continuous)
        ZStack {
            CabinetShadow(side: side, height: tall, corner: radius, blur: side * 0.035, drop: side * 0.025)
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .top, spacing: 8) {
                        Text(album.title)
                            .font(.system(size: 17, weight: .bold, design: .rounded))
                            .foregroundStyle(palette.ink)
                            .lineLimit(2)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        if shuffles { shuffleButton(palette) }
                    }
                    HStack(spacing: 6) {
                        Text(CabinetStage.subtitle(album))
                            .font(.system(size: 12, weight: .medium, design: .rounded))
                            .foregroundStyle(palette.muted)
                            .lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        if let save { saveControls(save, palette: palette) }
                    }
                    // An album whose order can be saved keeps the height of Save order on the artist's row, so the list
                    // stays where it is when Save order shows.
                    .frame(minHeight: shuffles && album.shelf == nil ? Self.buttonHeight : nil)
                }
                .truncationMode(.tail)
                .padding(.horizontal, inset)
                .padding(.top, inset)
                .padding(.bottom, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                // A swipe or a drag across the heading turns the cover back, since the list under it scrolls.
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { heading($0) }
                songs(keys: keys, palette: palette, tint: tint)
                    .mask {
                        LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.04),
                                               .init(color: .black, location: 0.9), .init(color: .clear, location: 1)],
                                       startPoint: .top, endPoint: .bottom)
                    }
                    .background {
                        well.fill((tint ?? palette.ink).opacity(tint == nil ? 0.04 : 0.08))
                            .overlay { well.strokeBorder((tint ?? palette.ink).opacity(tint == nil ? 0.1 : 0.2), lineWidth: 0.5) }
                    }
                    .padding([.horizontal, .bottom], Self.wellInset)
            }
            .frame(width: side, height: tall)
            .coordinateSpace(.named(Self.space))
            .background { backdrop(tall) }
            .clipShape(shape)
            // The paper edge of the front.
            .overlay { shape.strokeBorder(.white.opacity(0.22), lineWidth: 0.75) }
        }
        .frame(width: side, height: tall)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Tracks")
    }

    @ViewBuilder private func songs(keys: [String?], palette: Palette, tint: Color?) -> some View {
        let digits = String(album.songs.map(\.track).max() ?? 0).count
        let artists = album.songs.contains { $0.artist.map { $0.caseInsensitiveCompare(album.artist) != .orderedSame } ?? false }
        let list = TrackList(digits: digits, artists: artists, tint: tint,
                             widestLength: artists ? album.songs.map { Self.length($0.duration) }.max { $0.count < $1.count } : nil)
        // In the order that Muskey Player plays a shuffled album, each song keeping its place in the album as its id.
        let rows = ForEach(order ?? Array(album.songs.indices), id: \.self) { index in
            row(album.songs[index], at: index, key: keys[index], list: list, palette: palette).id(index)
        }
        if renderingPreview {
            // ImageRenderer draws no scroll view, so `--render` gets the rows stacked, in an overlay that leaves the
            // heading where it is when they don't fit.
            Color.clear
                .overlay(alignment: .top) {
                    VStack(spacing: 0) { rows }
                        .padding(.horizontal, Self.rowInset)
                        .padding(.vertical, 4)
                }
                .clipped()
        } else {
            ScrollViewReader { reader in
                ScrollView(.vertical) {
                    LazyVStack(spacing: 0) { rows }
                        .padding(.horizontal, Self.rowInset)
                        .padding(.vertical, 4)
                        // The rows move to their places in a new shuffle, or back to the album's order.
                        .animation(.snappy(duration: 0.3), value: order)
                }
                .scrollIndicators(.never)
                .onAppear {
                    if let at = album.songs.firstIndex(where: { $0.url.standardizedFileURL.path == playing }) { reader.scrollTo(at, anchor: .center) }
                }
                // A new order keeps the song that plays in sight, which a shuffle puts first.
                .onChange(of: order) {
                    guard let at = album.songs.firstIndex(where: { $0.url.standardizedFileURL.path == playing }) else { return }
                    withAnimation(.snappy(duration: 0.3)) { reader.scrollTo(at, anchor: .center) }
                }
                // ↑ and ↓ keep the highlighted song in sight.
                .onChange(of: selection) { _, at in
                    guard let at else { return }
                    withAnimation(.easeOut(duration: 0.15)) { reader.scrollTo(at) }
                }
            }
        }
    }

    /// Shuffle, on while the album plays shuffled, when a right-click on it offers Play in order.
    private func shuffleButton(_ palette: Palette) -> some View {
        let shuffled = order != nil
        return RoundButton(symbol: "shuffle", help: "Shuffle", isOn: shuffled, palette: palette, action: shuffle)
            .contextMenu {
                if shuffled, !renderingPreview {
                    Button { playInOrder() } label: { Label("Play in order", systemImage: "list.number") }
                        .labelStyle(.titleAndIcon)
                }
            }
            .accessibilityValue(shuffled ? "Shuffled" : "")
            .accessibilityActions {
                if shuffled { Button("Play in order") { playInOrder() } }
            }
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.space)) } action: { button("shuffle", $0) }
            .onDisappear { button("shuffle", nil) }
    }

    /// Save order, or a failed save's state with Retry beside it. A state is coloured text after a dot, and only the
    /// actions are buttons.
    private func saveControls(_ state: AlbumCabinetModel.OrderSave, palette: Palette) -> some View {
        HStack(spacing: 8) {
            if state == .failed {
                HStack(spacing: 5) {
                    Circle()
                        .fill(StripColors.text(.red, colorScheme))
                        .frame(width: 7, height: 7)
                    Text("Save failed")
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                        .foregroundStyle(StripColors.text(.red, colorScheme))
                }
                .fixedSize()
                .accessibilityElement(children: .combine)
                HUDButton(title: "Retry", symbol: "arrow.clockwise", palette: palette, small: true, action: saveOrder)
                    .help("Save the order again")
                    .accessibilityLabel("Save order again")
            } else {
                HUDButton(title: "Save order", symbol: "square.and.arrow.down", palette: palette, small: true, action: saveOrder)
                    .disabled(state == .saving)
                    .opacity(state == .saving ? 0.5 : 1)
                    .help("Number the songs in the order that plays")
            }
        }
        .fixedSize()
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.space)) } action: { button("save", $0) }
        .onDisappear { button("save", nil) }
    }

    /// The sizes of a row, in the proportions of the iPhone's track lists: the title over a second line, the number in a
    /// monospaced font, and the key a little smaller than the title, on the title's line.
    private static let titleSize: CGFloat = 12.5
    private static let lineSize: CGFloat = 10.5
    private static let numberSize: CGFloat = 10
    private static let keySize: CGFloat = 12
    private static let keyModeSize: CGFloat = 8
    private static let lineSpacing: CGFloat = 2
    /// The space between the cover's edges and the well of songs, and between the well's edges and the highlight of a
    /// row, which reaches as far past the row's text.
    private static let wellInset: CGFloat = 6
    private static let rowInset: CGFloat = 6
    private static let rowPadding: CGFloat = 7
    private static let rowRadius: CGFloat = 14
    private static let tileRadius: CGFloat = 8

    private static func rounded(_ size: CGFloat, _ weight: NSFont.Weight) -> NSFont {
        let base = NSFont.systemFont(ofSize: size, weight: weight)
        return NSFont(descriptor: base.fontDescriptor.withDesign(.rounded) ?? base.fontDescriptor, size: size) ?? base
    }

    private static func lineHeight(_ font: NSFont) -> CGFloat { (font.ascender - font.descender + font.leading).rounded(.up) }

    private static let titleLine = lineHeight(rounded(titleSize, .semibold))
    private static let subtitleLine = lineHeight(rounded(lineSize, .medium))
    /// The tile of a number is as tall as the title and the line under it.
    private static let tileSize = titleLine + lineSpacing + subtitleLine

    /// What every row of the list shares.
    private struct TrackList {
        /// The digits of the album's largest track number, which every number is padded to with zeros.
        let digits: Int
        /// The album has songs by several artists: the line under each title names its artist, and the length goes under
        /// the key.
        let artists: Bool
        /// The tint of the tiles and the numbers, from the cover, or nil for a grey cover or none.
        let tint: Color?
        /// The longest length of the album, which the column of lengths under the keys is as wide as.
        let widestLength: String?
    }

    /// A track number with zeros in front, as wide as the list's largest number and two digits at least: 01, 02, 117.
    private static func paddedNumber(_ number: Int, digits: Int) -> String {
        let text = String(number)
        return String(repeating: "0", count: max(0, max(2, digits) - text.count)) + text
    }

    /// A song's length as m:ss, or h:mm:ss from an hour, as the iPhone writes it.
    private static func length(_ seconds: Double) -> String {
        let s = max(0, Int(seconds.rounded(.down)))
        guard s >= 3600 else { return "\(s / 60):" + String(format: "%02d", s % 60) }
        return "\(s / 3600):" + String(format: "%02d:%02d", s / 60 % 60, s % 60)
    }

    /// "3:12 · 92 BPM", leaving out what isn't known.
    private static func lengthLine(_ song: MacAlbum.Song, bpm: Double?) -> String {
        [song.duration > 0 ? length(song.duration) : nil, bpm.flatMap { $0 > 0 ? "\(Int($0.rounded())) BPM" : nil }]
            .compactMap { $0 }.joined(separator: " · ")
    }

    /// The key name that is the widest in the font of the rows. The column of keys takes its width, so that the letter
    /// of every key starts on the same line down the list: C, Cm and C♯m alike.
    private static let widestKey: String = {
        func rounded(_ size: CGFloat) -> NSFont {
            let base = NSFont.systemFont(ofSize: size, weight: .semibold)
            return NSFont(descriptor: base.fontDescriptor.withDesign(.rounded) ?? base.fontDescriptor, size: size) ?? base
        }
        let name = rounded(keySize), mode = rounded(keyModeSize)
        func width(_ key: String) -> CGFloat {
            let tonic = key.hasSuffix("m") ? String(key.dropLast()) : key
            return (tonic as NSString).size(withAttributes: [.font: name]).width
                + (key.hasSuffix("m") ? ("m" as NSString).size(withAttributes: [.font: mode]).width : 0)
        }
        let names = (0 ..< 12).flatMap { [DetectedKey(pitchClass: $0, minor: false).short, DetectedKey(pitchClass: $0, minor: true).short] }
        return names.max { width($0) < width($1) } ?? "G♯m"
    }()

    /// A key name with its sharp or flat faded and a small m for minor, as the HUD writes it.
    private static func keyText(_ key: String) -> Text {
        let minor = key.hasSuffix("m")
        let tonic = minor ? String(key.dropLast()) : key
        let letter = String(tonic.prefix(1)), accidental = String(tonic.dropFirst())
        return Text("\(Text(verbatim: letter))\(Text(verbatim: accidental).foregroundStyle(.secondary))\(Text(verbatim: minor ? "m" : "").font(.system(size: keyModeSize, weight: .semibold, design: .rounded)))")
    }

    private func row(_ song: MacAlbum.Song, at index: Int, key: String?, list: TrackList, palette: Palette) -> some View {
        let current = song.url.standardizedFileURL.path == playing
        let lit = hovered == index
        let highlighted = picked.isEmpty ? index == selection : picked.contains(index)
        // The ↗ takes the place of the key while the pointer rests on the row.
        let openIn = lit && !renderingPreview && !OpenIn.song(song, in: album).isEmpty
        let honey = Color.oklchSRGB(0.84, 0.13, 74)
        let honeyText = StripColors.text(.honey, colorScheme)
        // The song's artist in an album of several artists, and its length and tempo in an album of one artist.
        let second = list.artists ? song.artist ?? "" : Self.lengthLine(song, bpm: tempo(song))
        let card = RoundedRectangle(cornerRadius: Self.rowRadius, style: .continuous)
        return Button {
            // ⌘-click and ⇧-click pick songs for the menu, and only a plain click plays.
            let flags = NSEvent.modifierFlags.intersection([.command, .shift])
            if flags.isEmpty { play(index) } else { menu.pick(index, flags.contains(.command), flags.contains(.shift)) }
        } label: {
            HStack(spacing: 9) {
                // A tile as tall as the title and the line under it, with the number in its middle, or the bars of the
                // song that plays.
                Group {
                    if current {
                        CabinetPlayingBars(playing: plays, color: honeyText)
                    } else {
                        Text(verbatim: song.track > 0 ? Self.paddedNumber(song.track, digits: list.digits) : "·")
                            .font(.system(size: Self.numberSize, weight: .medium, design: .monospaced))
                            .kerning(0.2)
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                            // In the cover's tint, or as faint as the veil over the cover allows.
                            .foregroundStyle(list.tint ?? palette.muted.opacity(0.75))
                    }
                }
                .frame(width: Self.tileSize, height: Self.tileSize)
                .background(current ? honey.opacity(0.22) : list.tint?.opacity(0.14) ?? palette.ink.opacity(colorScheme == .dark ? 0.08 : 0.06),
                            in: RoundedRectangle(cornerRadius: Self.tileRadius, style: .continuous))
                VStack(alignment: .leading, spacing: Self.lineSpacing) {
                    Text(song.title)
                        .font(.system(size: Self.titleSize, weight: .semibold, design: .rounded))
                        .foregroundStyle(current ? honeyText : palette.ink.opacity(0.94))
                        .frame(height: Self.titleLine)
                    if !second.isEmpty {
                        Text(second)
                            .font(.system(size: Self.lineSize, weight: .medium, design: .rounded))
                            .foregroundStyle(palette.muted.opacity(0.75))
                            .frame(height: Self.subtitleLine)
                    }
                }
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
                // The key with no background on the title's line, with the length under it in an album of several
                // artists. The column is as wide as the widest key and the longest length, so the keys of every row
                // start on the same line.
                VStack(alignment: .leading, spacing: Self.lineSpacing) {
                    ZStack(alignment: .leading) {
                        Self.keyText(Self.widestKey).hidden()
                        Self.keyText(key ?? "")
                    }
                    .font(.system(size: Self.keySize, weight: .semibold, design: .rounded))
                    .foregroundStyle(palette.ink.opacity(0.7))
                    .frame(height: Self.titleLine)
                    if let widest = list.widestLength {
                        ZStack(alignment: .leading) {
                            Text(verbatim: widest).hidden()
                            Text(verbatim: song.duration > 0 ? Self.length(song.duration) : "")
                        }
                        .font(.system(size: Self.lineSize, weight: .medium, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(palette.muted.opacity(0.75))
                        .frame(height: Self.subtitleLine)
                    }
                }
                .fixedSize()
                .frame(height: Self.tileSize, alignment: .top)
                .opacity(openIn ? 0 : 1)
            }
            .padding(.horizontal, Self.rowInset)
            .padding(.vertical, Self.rowPadding)
            .background {
                // A honey card behind the song that plays, under the highlight of a row.
                if current { card.fill(honey.opacity(0.1)) }
                card.fill(palette.ink.opacity(highlighted ? (lit ? 0.16 : 0.12) : lit ? 0.07 : 0))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .overlay(alignment: .trailing) {
            if openIn {
                OpenInButton(palette: palette, places: { OutLinkMenu.places(OpenIn.song(song, in: album), file: song.url, besides: album) }) { OpenIn.song(song, in: album) }
                    .padding(.trailing, Self.rowInset)
            }
        }
        .onHover { hovered = $0 ? index : (hovered == index ? nil : hovered) }
        .contextMenu {
            if !renderingPreview {
                // A Mac menu shows a label's icon only with this style.
                Group {
                    menu.items(at: index)
                    let subjects = OpenIn.song(song, in: album)
                    OpenInLibraryMenu { OutLinkMenu.places(subjects, file: song.url, besides: album) }
                    OpenInMenu(subjects: subjects, places: { OutLinkMenu.places(subjects, file: song.url, besides: album) })
                }
                .labelStyle(.titleAndIcon)
            }
        }
        .accessibilityAddTraits(highlighted ? .isSelected : [])
        .accessibilityLabel(song.title)
        .accessibilityValue(key ?? "")
    }

    /// The cover blurred to its colours, under a veil of white or black that keeps the text readable over it, as the
    /// iPhone's back has. Without a cover, the plain colour of the glass.
    private func backdrop(_ tall: CGFloat) -> some View {
        let dark = colorScheme == .dark
        return ZStack {
            Color(white: dark ? 0.16 : 0.9)
            if let cover {
                Image(nsImage: cover)
                    .resizable()
                    .scaledToFill()
                    .frame(width: side, height: tall)
                    .blur(radius: side * 0.08, opaque: true)
                    // The blur darkens the edges; a little larger, they stay outside the sleeve.
                    .scaleEffect(1.15)
            }
            // As strong as the iPhone's veil gets over a bright cover under light text, or a dark one under dark text.
            (dark ? Color.black : Color.white).opacity(0.62)
        }
        .frame(width: side, height: tall)
        .clipped()
        .drawingGroup()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Three bars on the tile of the song that plays, which rise and fall while Muskey Player plays it and stand still while
/// it is paused or Reduce Motion is on, as on the iPhone. Only the row of the song that plays draws them, so the timeline
/// redraws one small view.
struct CabinetPlayingBars: View {
    let playing: Bool
    let color: Color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The height of each bar at rest, and the period and phase of its movement.
    private static let bars: [(rest: Double, period: Double, phase: Double)] = [(0.6, 0.9, 0.3), (1, 0.74, 1.9), (0.45, 1.1, 4.1)]

    var body: some View {
        let moving = playing && !reduceMotion
        TimelineView(.animation(minimumInterval: 1 / 30, paused: !moving)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            HStack(alignment: .bottom, spacing: 2) {
                ForEach(0 ..< Self.bars.count, id: \.self) { i in
                    let bar = Self.bars[i]
                    let level = moving ? 0.3 + 0.35 * (1 + sin(2 * .pi * t / bar.period + bar.phase)) : bar.rest
                    Capsule().frame(width: 2.5, height: 11 * level)
                }
            }
            .frame(height: 11, alignment: .bottom)
        }
        .foregroundStyle(color)
        .accessibilityHidden(true)
    }
}

/// The tint of an album's songs on the back of its cover: the hue of the cover's most colourful tone at a low OKLCH
/// chroma, which the back draws light enough for the numbers in the dark appearance and dark enough in the light one.
/// Nil for a grey cover. The same as the iPhone's track lists and the web remote's.
private enum CoverListTint {
    struct Tint {
        let chroma: Double
        let hue: Double
    }

    final class Saved {
        let tint: Tint?

        init(_ tint: Tint?) { self.tint = tint }
    }

    /// The tints already worked out, by cover image. The image is held weakly, so the entry goes with its cover.
    @MainActor private static let saved = NSMapTable<NSImage, Saved>.weakToStrongObjects()

    @MainActor static func of(_ image: NSImage) -> Tint? {
        if let known = saved.object(forKey: image) { return known.tint }
        let tint = make(image)
        saved.setObject(Saved(tint), forKey: image)
        return tint
    }

    /// The cover drawn down to 16 by 16 pixels, where each pixel counts by the square of its saturation times its
    /// brightness, as the glow behind the iPhone's record weighs them. A grey cover falls back to its average tone.
    private static func make(_ image: NSImage) -> Tint? {
        let side = 16
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil), let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                          space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return false }
            context.interpolationQuality = .medium
            context.draw(cg, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard drawn else { return nil }
        var vivid = (r: 0.0, g: 0.0, b: 0.0, w: 0.0), plain = (r: 0.0, g: 0.0, b: 0.0, n: 0.0)
        for i in stride(from: 0, to: pixels.count, by: 4) {
            let r = Double(pixels[i]), g = Double(pixels[i + 1]), b = Double(pixels[i + 2])
            let high = max(r, g, b), low = min(r, g, b)
            let weight = high > 0 ? pow((high - low) / high, 2) * (high / 255) : 0
            vivid.r += r * weight; vivid.g += g * weight; vivid.b += b * weight; vivid.w += weight
            plain.r += r; plain.g += g; plain.b += b; plain.n += 1
        }
        let tone = vivid.w > 2 ? (vivid.r / vivid.w, vivid.g / vivid.w, vivid.b / vivid.w) : (plain.r / plain.n, plain.g / plain.n, plain.b / plain.n)
        let (chroma, hue) = chromaAndHue(red: tone.0 / 255, green: tone.1 / 255, blue: tone.2 / 255)
        guard chroma > 0.02 else { return nil }
        return Tint(chroma: min(0.06, max(0.035, chroma * 0.5)), hue: hue)
    }

    /// OKLCH's chroma and hue in degrees of an sRGB colour.
    private static func chromaAndHue(red: Double, green: Double, blue: Double) -> (Double, Double) {
        func linear(_ c: Double) -> Double { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        let r = linear(red), g = linear(green), b = linear(blue)
        let l = cbrt(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b)
        let m = cbrt(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b)
        let s = cbrt(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b)
        let A = 1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s
        let B = 0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s
        let hue = atan2(B, A) * 180 / .pi
        return ((A * A + B * B).squareRoot(), hue < 0 ? hue + 360 : hue)
    }
}

/// Take Out of Playlist, Add to Playlist and Add to preset at the top of the menu of a song in a song list, for the songs
/// picked when the song is one of them, or for that song alone.
struct SongListMenu: Equatable {
    let model: AlbumCabinetModel
    let album: MacAlbum
    /// The album is a playlist, whose songs can be taken out.
    let playlist: Bool
    /// The playlists that the songs can be added to.
    let targets: [MacAlbum]
    /// The presets that the songs can be examples of. Nil for a recording, which no preset picks.
    let presets: [SongPreset]?

    @MainActor init(model: AlbumCabinetModel, album: MacAlbum) {
        self.model = model
        self.album = album
        playlist = MacPlaylistSongs.isPlaylist(album) && !album.songs.isEmpty
        targets = model.playlists(except: album)
        presets = RecordingShelf.isRecording(album) ? nil : model.presets.newestFirst
    }

    static func == (a: Self, b: Self) -> Bool {
        a.album.id == b.album.id && a.playlist == b.playlist && a.targets.map(\.id) == b.targets.map(\.id) && a.targets.map(\.title) == b.targets.map(\.title)
            && a.presets?.map(\.id) == b.presets?.map(\.id) && a.presets?.map(\.name) == b.presets?.map(\.name)
    }

    @MainActor func pick(_ index: Int, _ toggle: Bool, _ range: Bool) { model.pickSong(index, toggle: toggle, range: range) }

    @MainActor @ViewBuilder func items(at index: Int) -> some View {
        let songs = model.songsFor(menuAt: index)
        let several = songs.count > 1
        if playlist {
            Button {
                model.moveSongs(songs, of: album, to: nil, action: .takeOut)
            } label: {
                Label(several ? "Take \(songs.count) Songs Out of Playlist" : "Take Out of Playlist",
                      systemImage: PlaylistSongs.Action.takeOut.icon)
            }
        }
        if !targets.isEmpty {
            Menu {
                ForEach(targets) { target in
                    Button(target.title) { model.moveSongs(songs, of: album, to: target, action: .add) }
                }
            } label: {
                Label(several ? "Add \(songs.count) Songs to Playlist" : "Add to Playlist", systemImage: PlaylistSongs.Action.add.icon)
            }
            Menu {
                ForEach(targets) { target in
                    Button(target.title) { model.moveSongs(songs, of: album, to: target, action: .move) }
                }
            } label: {
                Label(several ? "Move \(songs.count) Songs to Playlist" : "Move to Playlist", systemImage: PlaylistSongs.Action.move.icon)
            }
        }
        if let presets {
            let picked = songs.filter(album.songs.indices.contains).map { album.songs[$0] }
            Menu {
                Button { model.newPreset(with: picked) } label: { Label("New blend", systemImage: "plus") }
                if !presets.isEmpty { Divider() }
                ForEach(presets) { preset in
                    // The preset as it is at the click, since the menu only follows the names of the presets.
                    Button(preset.name) { model.add(picked, to: model.presets.list[preset.id] ?? preset) }
                }
            } label: {
                Label(several ? "Add \(songs.count) songs to blend" : "Add to blend", systemImage: "dial.medium")
            }
        }
        if playlist || !targets.isEmpty || presets != nil { Divider() }
    }
}

/// The faint shadow under a sleeve, as on the iPhone, blurred once into a picture that then moves with its sleeve like
/// the cover does. A live shadow would be drawn offscreen again on every frame of a riffle.
private struct CabinetShadow: View {
    let side: CGFloat
    /// Taller than `side` under the column of songs beside the grid of Albums, as tall as wide under a sleeve.
    var height: CGFloat? = nil
    let corner: CGFloat
    /// The blur's standard deviation and the shadow's drop, in points.
    let blur: CGFloat
    let drop: CGFloat
    @Environment(\.colorScheme) private var colorScheme

    @MainActor private static var cache: [String: NSImage] = [:]

    var body: some View {
        let pad = blur * 3 + drop
        let tall = height ?? side
        if let image = Self.image(side: side, height: tall, corner: corner, blur: blur, drop: drop, pad: pad) {
            Image(nsImage: image)
                .resizable()
                .frame(width: side + pad * 2, height: tall + pad * 2)
                // The iPhone's two strengths, on a shadow drawn at full strength.
                .opacity(colorScheme == .dark ? 0.4 : 0.14)
                .allowsHitTesting(false)
        }
    }

    @MainActor private static func image(side: CGFloat, height: CGFloat, corner: CGFloat, blur: CGFloat, drop: CGFloat, pad: CGFloat) -> NSImage? {
        let key = "\(Int(side * 4))|\(Int(height * 4))|\(Int(corner * 4))|\(Int(blur * 4))|\(Int(drop * 4))"
        if let image = cache[key] { return image }
        let scale: CGFloat = 2
        let size = CGSize(width: side + pad * 2, height: height + pad * 2)
        let pixels = (width: Int((size.width * scale).rounded(.up)), height: Int((size.height * scale).rounded(.up)))
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: pixels.width, height: pixels.height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        context.scaleBy(x: scale, y: scale)
        // CoreGraphics counts up from the bottom, so the drop lowers the shape.
        let shape = CGRect(x: pad, y: pad - drop, width: side, height: height)
        context.addPath(CGPath(roundedRect: shape, cornerWidth: corner, cornerHeight: corner, transform: nil))
        context.setFillColor(.black)
        context.fillPath()
        guard let solid = context.makeImage() else { return nil }
        let source = CIImage(cgImage: solid)
        let blurred = source.clampedToExtent().applyingGaussianBlur(sigma: Double(blur * scale)).cropped(to: source.extent)
        guard let cg = CIContext().createCGImage(blurred, from: source.extent) else { return nil }
        let image = NSImage(cgImage: cg, size: size)
        cache[key] = image
        return image
    }
}

/// The record behind the front sleeve: black vinyl with a few grooves catching the light, and the cover on its label.
struct CabinetRecord: View {
    let cover: NSImage?
    let size: CGFloat

    /// The label's share of the record.
    nonisolated static let label: CGFloat = 0.36

    var body: some View {
        ZStack {
            Circle().fill(Color(white: 0.06))
            ForEach(0 ..< 5) { ring in
                Circle()
                    .strokeBorder(.white.opacity(ring % 2 == 0 ? 0.05 : 0.025), lineWidth: 0.6)
                    .padding(size * (0.06 + 0.055 * Double(ring)))
            }
            Circle()
                .fill(AngularGradient(colors: [.white.opacity(0), .white.opacity(0.09), .white.opacity(0), .white.opacity(0.07), .white.opacity(0)],
                                      center: .center))
            Group {
                if let cover {
                    Image(nsImage: cover).resizable().aspectRatio(contentMode: .fill)
                } else {
                    Color(white: 0.3)
                }
            }
            .frame(width: size * Self.label, height: size * Self.label)
            .clipShape(Circle())
            Circle().fill(Color(white: 0.02)).frame(width: size * 0.025, height: size * 0.025)
        }
        .frame(width: size, height: size)
    }
}

// MARK: Input

/// Takes the pointer over the sleeves: a drag riffles through them and a click picks one, a two-finger scroll riffles
/// with the flow's own coast, a notch of a mouse wheel steps one album, and a right-click opens a sleeve's menu. Its
/// screen paces the flow's frames.
private struct CabinetInput: NSViewRepresentable {
    let model: AlbumCabinetModel
    let layout: CabinetLayout

    func makeNSView(context _: Context) -> CabinetInputView {
        let view = CabinetInputView()
        view.model = model
        view.layout = layout
        model.flow.host = view
        return view
    }

    func updateNSView(_ view: CabinetInputView, context _: Context) {
        view.model = model
        view.layout = layout
        if model.flow.host !== view { model.flow.host = view }
    }
}

/// What a press or a two-finger swipe over the riffle does once it has a direction, from where it started.
enum CabinetGesture: Equatable {
    case riffle, turn, none
}

extension SleeveFlowZone {
    /// A drag or a swipe across the flow turns the front cover over, or the turned cover back from its heading. One
    /// along the flow riffles, except on a turned cover, which keeps still under it as on the iPhone. The stacks riffle
    /// whichever way the fingers go, as they always did.
    func gesture(across: Bool) -> CabinetGesture {
        switch self {
        case .front: across ? .turn : .riffle
        case .backHeading: across ? .turn : .none
        case .back: .none
        case .outside: .riffle
        }
    }

    /// Fingers or a press here catch the flow, which stops under them.
    var catchesFlow: Bool { self == .front || self == .outside }
}

final class CabinetInputView: NSView {
    fileprivate var model: AlbumCabinetModel?
    fileprivate var layout = CabinetLayout(width: AlbumsGlass.width)

    /// A press that moves less than this many points is a click.
    static let clickSlop: CGFloat = 10
    /// Fingers on the front cover that moved less than this many points don't yet say whether they riffle or turn it.
    static let swipeDecide: CGFloat = 6

    private var pressed: CGPoint?
    private var dragging = false
    /// Where the press started, and what its drag does once it moved past the click's slop.
    private var pressZone = SleeveFlowZone.outside
    private var dragGesture: CabinetGesture?
    /// Where the pointer was along the flow: across a row, or down a column.
    private var last: CGFloat = 0
    /// Where the pointer was across the flow when a drag started to turn the cover.
    private var turnStart: CGFloat = 0
    /// The axis that a scroll from the trackpad riffles along, picked by its first movement.
    private var scrollAxis: Bool?
    private var scrolling = false
    /// Where the fingers of the scroll touched down, and what the scroll does once it has a direction.
    private var scrollZone = SleeveFlowZone.outside
    private var scrollGesture: CabinetGesture?
    /// How far the fingers went before the scroll had a direction, right and down positive.
    private var scrollTravel = CGSize.zero
    /// How far the fingers went across the flow since the turn started: up a row, or right across a column.
    private var turnTravel: CGFloat = 0

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for _: NSEvent?) -> Bool { true }

    /// The list on the back of a turned cover takes its own clicks, scrolls and hovers, as the tiles of the grid take
    /// theirs through `RightClickView`. The heading over it stays here, where a swipe across turns the cover back.
    override func hitTest(_ point: NSPoint) -> NSView? {
        if let superview, zone(at: convert(point, from: superview)) == .back { return nil }
        return super.hitTest(point)
    }

    private var flow: CabinetFlow? { model?.flow }

    private func point(_ event: NSEvent) -> CGPoint { convert(event.locationInWindow, from: nil) }

    private func along(_ p: CGPoint) -> CGFloat { layout.vertical ? p.y : p.x }

    /// Where the pointer is across the flow, growing up a row, and to the right across a column, the ways that turn the
    /// cover with its bottom or its left edge toward the eye.
    private func across(_ p: CGPoint) -> CGFloat { layout.vertical ? p.x : -p.y }

    private func log(_ text: String) { model?.log(text) }

    private func zone(at p: CGPoint) -> SleeveFlowZone { model?.zone(at: p, in: layout) ?? .outside }

    /// The fingers or the pointer start to turn the front cover, or the turned one back. The flow, which they caught
    /// when they touched down, settles where it stands.
    private func beginTurn(at time: TimeInterval) {
        guard let flow, let model, let id = model.flippedAlbum?.id ?? model.frontAlbum?.id else { return }
        flow.settle()
        flow.beginFlip(id: id, at: time)
    }

    override func mouseDown(with event: NSEvent) {
        guard let flow, flow.count > 0 else { return }
        let p = point(event)
        pressed = p
        dragging = false
        dragGesture = nil
        pressZone = zone(at: p)
        last = along(p)
        if pressZone.catchesFlow {
            flow.touchDown(at: event.timestamp, screenLength: layout.screenLength, pointsPerAlbum: layout.pointsPerAlbum)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let flow, let pressed else { return }
        let p = point(event)
        if !dragging {
            guard hypot(p.x - pressed.x, p.y - pressed.y) >= Self.clickSlop else { return }
            dragging = true
            let gesture = pressZone.gesture(across: layout.across(dx: p.x - pressed.x, dy: p.y - pressed.y))
            dragGesture = gesture
            switch gesture {
            case .riffle:
                // A turned cover turns back while the flow riffles away from it.
                flow.unflip(animated: true)
                // The first points aren't applied, so the flow doesn't jump, but they count for the speed.
                flow.start(after: Double(along(p) - along(pressed)), at: event.timestamp)
                last = along(p)
                log("albums: drag riffles")
            case .turn:
                turnStart = across(p)
                beginTurn(at: event.timestamp)
                log("albums: drag turns the cover")
            case .none:
                break
            }
            return
        }
        switch dragGesture {
        case .riffle?:
            // The sleeves follow the pointer: moving it left, or up a column, brings the next albums to the front.
            flow.drag(-Double(along(p) - last), at: event.timestamp)
            last = along(p)
        case .turn?:
            flow.dragFlip(Double((across(p) - turnStart) / max(layout.side, 1)), at: event.timestamp)
        case .none?, nil:
            break
        }
    }

    override func mouseUp(with event: NSEvent) {
        guard let flow, let pressed else { return }
        self.pressed = nil
        if dragging {
            dragging = false
            let gesture = dragGesture
            dragGesture = nil
            switch gesture {
            case .riffle?:
                flow.release(at: event.timestamp)
                log("albums: drag let go at album \(flow.front + 1)")
            case .turn?:
                flow.releaseFlip(at: event.timestamp)
                log("albums: drag let go of the cover \(flow.headsToBack ? "on its way to its songs" : "on its way to its front")")
            case .none?, nil:
                flow.settle()
            }
            return
        }
        click(at: pressed, flow: flow)
    }

    /// A click on the front sleeve plays its album, and a click on another sleeve brings it to the front. A click that
    /// caught the flow while it coasted only stops it. The heading of a turned cover takes no click, as on the iPhone.
    private func click(at point: CGPoint, flow: CabinetFlow) {
        if pressZone == .backHeading || pressZone == .back { return }
        guard let model, !flow.caught, let index = layout.sleeve(at: point, pos: flow.pos, count: flow.count) else { return flow.settle() }
        if index != flow.front {
            log("albums: click brings album \(index + 1) to the front")
            return model.bringToFront(index)
        }
        flow.settle()
        if abs(flow.pos - Double(index)) < 0.12 { model.playFront() }
    }

    override func rightMouseDown(with event: NSEvent) {
        guard let model, let flow, flow.count > 0 else { return }
        flow.settle()
        guard let index = layout.sleeve(at: point(event), pos: flow.pos, count: flow.count) else { return }
        if index != flow.front { model.bringToFront(index) }
        model.menu(for: index, event: event, in: self)
    }

    override func scrollWheel(with event: NSEvent) {
        guard let flow, flow.count > 0 else { return }
        // The system's momentum after the fingers lift is left out: the flow coasts with its own, which ends on a sleeve,
        // and the cover springs to its nearest face.
        guard event.momentumPhase.isEmpty else { return }
        guard event.hasPreciseScrollingDeltas else { return wheel(event, flow: flow) }
        let phase = event.phase
        if Self.logScroll { log("albums: scroll \(Self.name(phase)) \(String(format: "%.1f %.1f", event.scrollingDeltaX, event.scrollingDeltaY))") }
        // Mice smoothed by apps like Mos or Logi Options+ send precise deltas without phases: their notches are added up.
        guard !phase.isEmpty else { return smooth(event) }
        if phase.contains(.mayBegin) {
            // Fingers resting on the trackpad catch the flow, as a finger on the iPhone's sleeves does. On a turned cover
            // they catch nothing.
            startScroll(event, flow: flow)
            scrolling = false
            return
        }
        if phase.contains(.began) {
            startScroll(event, flow: flow)
            scrolling = true
        }
        if phase.contains(.changed) || phase.contains(.began) {
            if !scrolling {
                scrolling = true
                if scrollZone.catchesFlow, flow.motion.mode != .drag {
                    flow.touchDown(at: event.timestamp, screenLength: layout.screenLength, pointsPerAlbum: layout.pointsPerAlbum)
                }
            }
            // The sleeves follow the fingers whichever way the system scrolls: fingers moving left or up bring the
            // next albums to the front, as with natural scrolling.
            let sign: CGFloat = event.isDirectionInvertedFromDevice ? 1 : -1
            let x = event.scrollingDeltaX * sign, y = event.scrollingDeltaY * sign
            if scrollGesture == nil, !decideScroll(x: x, y: y, at: event.timestamp, flow: flow) { return }
            switch scrollGesture {
            case .riffle?:
                guard let horizontal = scrollAxis else { return }
                flow.drag(-Double(horizontal ? x : y), at: event.timestamp)
            case .turn?:
                turnTravel += layout.vertical ? x : -y
                flow.dragFlip(Double(turnTravel / max(layout.side, 1)), at: event.timestamp)
            case .none?, nil:
                break
            }
            return
        }
        if phase.contains(.ended) || phase.contains(.cancelled) {
            let cancelled = !phase.contains(.ended)
            let gesture = scrollGesture
            scrolling = false
            scrollAxis = nil
            scrollGesture = nil
            switch gesture {
            case .turn?:
                if cancelled { flow.releaseFlip() } else { flow.releaseFlip(at: event.timestamp) }
                log("albums: scroll let go of the cover \(flow.headsToBack ? "on its way to its songs" : "on its way to its front")")
            case .riffle? where !cancelled:
                flow.release(at: event.timestamp)
                log("albums: scroll let go at album \(flow.front + 1)")
            default:
                flow.settle()
            }
        }
    }

    /// The fingers touch down, or start to move without having touched down first.
    private func startScroll(_ event: NSEvent, flow: CabinetFlow) {
        scrollZone = zone(at: point(event))
        scrollAxis = nil
        scrollGesture = nil
        scrollTravel = .zero
        turnTravel = 0
        if scrollZone.catchesFlow, flow.motion.mode != .drag {
            flow.touchDown(at: event.timestamp, screenLength: layout.screenLength, pointsPerAlbum: layout.pointsPerAlbum)
        }
    }

    /// Decides what the scroll does from the fingers' first movement, of `x` and `y` points with right and down
    /// positive. On the stacks it riffles at once, along the axis of that movement, as it always did. On the front
    /// cover the fingers first move a few points, which aren't applied, and the longer axis picks a riffle or a turn.
    /// Returns whether this movement goes on to riffle or turn.
    private func decideScroll(x: CGFloat, y: CGFloat, at time: TimeInterval, flow: CabinetFlow) -> Bool {
        if scrollZone == .outside {
            guard abs(x) + abs(y) > 0 else { return false }
            scrollAxis = abs(x) >= abs(y)
            scrollGesture = .riffle
            flow.unflip(animated: true)
            return true
        }
        scrollTravel.width += x
        scrollTravel.height += y
        guard max(abs(scrollTravel.width), abs(scrollTravel.height)) >= Self.swipeDecide else { return false }
        let gesture = scrollZone.gesture(across: layout.across(dx: scrollTravel.width, dy: scrollTravel.height))
        scrollGesture = gesture
        switch gesture {
        case .riffle:
            scrollAxis = !layout.vertical
            flow.start(after: Double(layout.vertical ? scrollTravel.height : scrollTravel.width), at: time)
            log("albums: scroll riffles")
        case .turn:
            beginTurn(at: time)
            log("albums: scroll turns the cover")
        case .none:
            break
        }
        return false
    }

    /// The points that a smoothed wheel scrolls for one notch, more or less, and the time after which a new roll starts.
    private var smoothed: Double = 0
    private var smoothedAt: TimeInterval = 0

    /// A smoothed wheel steps one album for each notch's worth of points, in the direction of a plain wheel.
    private func smooth(_ event: NSEvent) {
        let delta = Double(event.scrollingDeltaY != 0 ? event.scrollingDeltaY : event.scrollingDeltaX)
        if event.timestamp - smoothedAt > 0.35 || (smoothed != 0 && (smoothed < 0) != (delta < 0)) { smoothed = 0 }
        smoothedAt = event.timestamp
        smoothed += delta
        let notch = 30.0
        guard abs(smoothed) >= notch else { return }
        let notches = min(Int(abs(smoothed) / notch), 4)
        smoothed -= Double(notches) * notch * (smoothed < 0 ? -1 : 1)
        model?.step(delta < 0 ? notches : -notches)
    }

    /// A mouse wheel steps one album for each notch, the way the system scrolls: rolled down, the next albums come.
    private func wheel(_ event: NSEvent, flow _: CabinetFlow) {
        let delta = event.scrollingDeltaY != 0 ? event.scrollingDeltaY : event.scrollingDeltaX
        guard delta != 0 else { return }
        let notches = max(1, min(Int(abs(delta).rounded()), 4))
        model?.step(delta < 0 ? notches : -notches)
    }

    /// `--log-scroll` logs each scroll over the albums with its phase.
    private static let logScroll = TestFlags.has("--log-scroll")

    private static func name(_ phase: NSEvent.Phase) -> String {
        [(NSEvent.Phase.mayBegin, "mayBegin"), (.began, "began"), (.changed, "changed"), (.stationary, "stationary"), (.ended, "ended"),
         (.cancelled, "cancelled")].filter { phase.contains($0.0) }.map(\.1).joined(separator: ",")
    }
}

// MARK: Renders

/// `--render DIR --render-only albums`: Albums in the HUD, in both layouts, with made-up albums, at rest, in the middle of a riffle, at the last
/// album, without covers, empty, with only a few albums, and with the front cover turned over to its songs or part of the
/// way (`albums-flipped`, `albums-flipping`, and `albums-artists-grid-flipped` for the upright riffle), in light and dark.
@MainActor func renderAlbumPreviews(to dir: String) {
    let names = [("Low Tide Radio", "Mira Vale"), ("Northern Lines", "The Field Notes"), ("Salt and Copper", "Ana Ruiz"),
                 ("Paper Lanterns", "Mira Vale"), ("Quiet Machines", "Odd Harbour"), ("Golden Hour", "Lune"), ("Static Bloom", "Kite Theory"),
                 ("Harbour Lights", "June Avery"), ("Glass Weather", "Polar Arcade"), ("Velvet Static", "Sundial"), ("Slow Rivers", "Elm & Ash"),
                 ("Midnight Ferry", "The Lanterns"), ("Second Spring", "Cora Bell"), ("Open Water", "Tall Pines"), ("Dust and Gold", "Rue Marlow"),
                 ("Afterglow", "Night Swim"), ("Blue Hours", "Mira Vale"), ("Wild Orchard", "Fennel"), ("City of Bells", "Atlas Choir"),
                 ("Little Comets", "Pip Harlow"), ("Far Shore", "The Coastals"), ("Echo Park", "Vera Lind"), ("Long Way Home", "Ivy Lane"),
                 ("Tin Roof", "Odd Harbour"), ("Low Ceilings", "Odd Harbour"), ("Moth Light", "Lune"), ("Neon Fields", "Kite Theory"),
                 ("Paper Moons", "Kite Theory"), ("Signal Fires", "Kite Theory"), ("Low Orbit", "Kite Theory"), ("Weathervane", "Kite Theory"),
                 ("Copper Sky", "Kite Theory"), ("Night Garden", "Kite Theory"),
                 ("Field Recordings", "Folder of loose songs")]
    let made: [MacAlbum] = names.enumerated().map { i, pair in
        // `--render-many-songs` gives the album at the front 120 songs, for the columns of numbers and keys.
        let count = TestFlags.has("--render-many-songs") && pair.0 == "Long Way Home" ? 120 : 10
        // `--render-song-artists` gives most songs of that album artists of their own, as on a compilation.
        let guests = TestFlags.has("--render-song-artists") && pair.0 == "Long Way Home"
        let songs = (1 ... count).map { n in
            let artist = guests && n % 3 != 1 ? ["Lune", "Kite Theory", "Cora Bell"][n % 3] : pair.1
            return MacAlbum.Song(url: URL(fileURLWithPath: "/music/\(pair.1)/\(pair.0)/\(n).m4a"), title: "Song \(n)", track: n, disc: 1,
                                 duration: 150 + Double(n * 37 % 160), keyName: ["Song \(n)", artist, pair.0])
        }
        let added = Date(timeIntervalSince1970: 1_700_000_000 + Double(i) * 86400)
        return MacAlbum(id: MacAlbum.id(artist: pair.1, album: pair.0), title: pair.0, artist: pair.1, songs: songs, untagged: i == names.count - 1, added: added)
    }
    // By artist, then by title, as the music folders' albums come.
    let albums = made.sorted { (a: MacAlbum, b: MacAlbum) -> Bool in
        a.artist == b.artist ? a.title < b.title : a.artist.localizedStandardCompare(b.artist) == .orderedAscending
    }
    // Invented covers: two tones in a soft gradient with a shape, in muted colours that differ from album to album.
    func cover(_ i: Int) -> NSImage? {
        let hues = [0.58, 0.07, 0.95, 0.33, 0.12, 0.66, 0.5, 0.02, 0.75, 0.16, 0.45, 0.88]
        let hue = hues[i % hues.count]
        let view = ZStack {
            LinearGradient(colors: [Color(hue: hue, saturation: 0.45, brightness: 0.62), Color(hue: (hue + 0.05).truncatingRemainder(dividingBy: 1), saturation: 0.55, brightness: 0.28)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            Circle().fill(Color(hue: (hue + 0.5).truncatingRemainder(dividingBy: 1), saturation: 0.35, brightness: 0.9).opacity(0.75)).frame(width: 90 + CGFloat(i % 4) * 20)
                .offset(x: CGFloat(i % 3 - 1) * 60, y: CGFloat(i % 2 == 0 ? -40 : 50))
            VStack(alignment: .leading, spacing: 2) {
                Text(names[i].1.uppercased()).font(.system(size: 13, weight: .bold)).kerning(3)
                Text(names[i].0).font(.system(size: 22, weight: .semibold).italic())
            }
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            .padding(18)
        }
        .frame(width: 300, height: 300)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        return renderer.nsImage
    }
    typealias State = (name: String, position: Double?, covered: Bool, status: AlbumCabinetModel.Status, view: LibraryView, order: LibraryOrder)
    let states: [State] = [
        ("rest", 6, true, .ready, .albums, .artist), ("riffle", 9.45, true, .ready, .albums, .artist), ("start", 0, true, .ready, .albums, .artist),
        ("end", Double(names.count - 1), true, .ready, .albums, .artist), ("nocovers", 4, false, .ready, .albums, .artist),
        ("nofolders", nil, false, .noFolders, .albums, .artist), ("nosongs", nil, false, .noSongs, .albums, .artist),
        ("title", 3, true, .ready, .albums, .title), ("artists", 1, true, .ready, .artists, .artist),
        ("artists-albums", 1, true, .ready, .artists, .artist), ("artists-plays", 1, true, .ready, .artists, .artist), ("recents", nil, true, .ready, .recents, .artist),
        ("recents-empty", nil, true, .ready, .recents, .artist),
        ("grid", 9, true, .ready, .albums, .artist), ("grid-nocovers", 2, false, .ready, .albums, .artist),
        ("grid-songs", 9, true, .ready, .albums, .artist),
        ("artists-grid", 3, true, .ready, .artists, .artist), ("artists-grid-riffle", 4.45, true, .ready, .artists, .artist),
        ("artists-grid-few", 1, true, .ready, .artists, .artist), ("artists-grid-one", 0, true, .ready, .artists, .artist),
        ("few", 4, true, .ready, .albums, .artist), ("few-riffle", 4.45, true, .ready, .albums, .artist), ("few-start", 0, true, .ready, .albums, .artist),
        ("five", 2, true, .ready, .albums, .artist), ("three", 1, true, .ready, .albums, .artist),
        ("flipped", 6, true, .ready, .albums, .artist), ("flipping", 6, true, .ready, .albums, .artist),
        ("flipped-nocover", 6, false, .ready, .albums, .artist), ("flipped-picked", 6, true, .ready, .albums, .artist),
        ("artists-flipped", 1, true, .ready, .artists, .artist),
        ("artists-grid-flipped", 3, true, .ready, .artists, .artist), ("artists-grid-flipping", 3, true, .ready, .artists, .artist),
        ("artists-grid-initials", 0, true, .ready, .artists, .artist),
        ("hidden", 1, true, .ready, .hidden, .artist), ("hidden-grid", 1, true, .ready, .hidden, .artist),
        // Muskey Player plays the album in front shuffled, with Save order, or after a save of the order failed.
        ("flipped-shuffled", 6, true, .ready, .albums, .artist), ("flipped-save-failed", 6, true, .ready, .albums, .artist),
        ("grid-songs-shuffled", 9, true, .ready, .albums, .artist),
    ]
    // The front cover turned over to its songs, or held part of the way, as `--cover-flipped` holds it in the window.
    let turned = ["flipped": 1.0, "flipping": 0.4, "flipped-nocover": 1, "flipped-picked": 1, "artists-flipped": 1, "artists-grid-flipped": 1,
                  "artists-grid-flipping": 0.4, "flipped-shuffled": 1, "flipped-save-failed": 1]
    // Libraries of a few albums, whose stacks spread out to reach the edges.
    let counts = ["few": 9, "few-riffle": 9, "few-start": 9, "five": 5, "three": 3]
    // The artist picked in Artists: Mira Vale has three albums, Kite Theory eight and Ana Ruiz one.
    let picked = ["artists-grid": "kite theory", "artists-grid-riffle": "kite theory", "artists-grid-one": "ana ruiz",
                  "artists-grid-flipped": "kite theory", "artists-grid-flipping": "kite theory",
                  // Open Water has no cover, so the record of Tall Pines shows their initials.
                  "artists-grid-initials": "tall pines"]
    let only = TestFlags.value("--render-only")
    // Plays that differ from album to album, for Most played.
    AlbumCabinetModel.renderPlays = { album in album.id.utf8.reduce(7) { ($0 &* 33 &+ Int($1)) % 977 } * 3 }
    for (name, position, covered, status, view, order) in states {
        for layout in ["", "-card"] {
            for scheme in [ColorScheme.light, .dark] {
                let file = "albums-\(name)\(layout)-\(scheme == .dark ? "dark" : "light")"
                if let only, !file.contains(only) { continue }
                // The HUD with Nothing playing under Albums, in the panel, so the glass shows where it grows in each layout.
                let hud = HUDModel()
                hud.phase = .idle
                hud.card = layout == "-card"
                hud.libraryShown = true
                if view == .recents, name != "recents-empty" {
                    hud.recents = HUDSample.queue
                    hud.recentsSelection = hud.recents[1].id
                }
                let model = hud.library
                model.remembers = false
                model.view = view
                model.layout = name.contains("grid") ? .grid : .riffle
                if order != model.order { model.setOrder(order) }
                model.setArtistOrder(name == "artists-plays" ? .plays : name == "artists-albums" ? .albums : .name)
                let shown = counts[name].map { Array(albums.prefix($0)) } ?? albums
                // Three albums hidden, the last one newest, for Hidden and its tab.
                if name.hasPrefix("hidden") {
                    model.previewHidden(Dictionary(uniqueKeysWithValues: shown.suffix(3).enumerated().map { ($0.element.id, Double($0.offset)) }))
                }
                model.preview(albums: status == .ready ? shown : [], status: status)
                if view == .artists { model.selectArtist(picked[name] ?? "mira vale") }
                if covered {
                    for album in albums where album.title != "Open Water" {
                        if let i = names.firstIndex(where: { $0.0 == album.title }), let image = cover(i) { model.covers.set(image, for: album.id) }
                    }
                }
                if let position { model.flow.stand(at: position) }
                // The column beside the grid of Albums lists the songs of the album picked, as the back of a turned cover.
                if turned[name] != nil || name.hasPrefix("grid-songs"), let album = model.frontAlbum {
                    if let share = turned[name] { model.flow.holdFlip(id: album.id, at: share) }
                    // The third song plays, and a few songs have a key known.
                    model.playing = album.songs.dropFirst(2).first?.url
                    model.songKey = { _, song in
                        song.track % 3 == 0 ? nil : DetectedKey(pitchClass: song.track * 5 % 12, minor: song.track % 2 == 0)
                    }
                    // A few songs have a tempo known, and Muskey Player plays rather than pausing.
                    model.songTempo = { _, song in song.track % 4 == 1 ? nil : Double(78 + song.track * 11 % 70) }
                    model.playerPlays = true
                    // Muskey Player plays the album shuffled, from its third song.
                    if name.contains("shuffled") || name.contains("save-failed") {
                        let first = album.songs.count > 99 ? [2, 107, 0, 55, 119, 3, 11, 98, 4, 66] : [2, 7, 0, 5, 9, 3, 1, 8, 4, 6]
                        let order = first + album.songs.indices.filter { !first.contains($0) }
                        model.playOrder = order.filter(album.songs.indices.contains).map { album.songs[$0].url.standardizedFileURL.path }
                        if name.contains("save-failed") { model.previewOrderSave(.failed, for: album) }
                    }
                    // ↓ twice highlights the second song.
                    if name == "flipped-picked" { for _ in 0 ..< 2 { _ = model.handleBackKey(kVK_DownArrow) } }
                    // ⌥↓ twice highlights the second song beside the grid.
                    if name == "grid-songs" { for _ in 0 ..< 2 { model.stepSong(1) } }
                }
                let content = HUDView(model: hud)
                    .frame(width: HUDPanel.size.width, height: HUDPanel.size.height)
                    .background(scheme == .dark ? Color(white: 0.12) : Color(white: 0.93))
                    .environment(\.colorScheme, scheme)
                    .environment(\.renderingPreview, true)
                let renderer = ImageRenderer(content: content)
                renderer.scale = 2
                if let image = renderer.nsImage, let tiff = image.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
                    try? png.write(to: URL(fileURLWithPath: dir).appending(path: "\(file).png"))
                    renderBreathe()
                }
            }
        }
    }
}

extension CabinetInputView {
    /// For the self-test: the view that takes the pointer over a stage of `layout`, without a window, where the flow and
    /// a turning cover land at once.
    static func detached(model: AlbumCabinetModel, layout: CabinetLayout) -> CabinetInputView {
        let view = CabinetInputView(frame: CGRect(origin: .zero, size: layout.size))
        view.model = model
        view.layout = layout
        return view
    }

    /// For the self-test: a press at `start` on the stage, moved by `travel` in 20 steps over half a second, and let go
    /// after resting for a fifth of a second, so it lands on the nearest album or face.
    func drag(from start: CGPoint, by travel: CGSize) {
        // Without a window, the view's window points count up from its bottom edge.
        func send(_ type: NSEvent.EventType, _ p: CGPoint, _ time: TimeInterval) {
            guard let event = NSEvent.mouseEvent(with: type, location: NSPoint(x: p.x, y: bounds.height - p.y), modifierFlags: [], timestamp: time,
                                                 windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
            else { return }
            switch type {
            case .leftMouseDown: mouseDown(with: event)
            case .leftMouseDragged: mouseDragged(with: event)
            default: mouseUp(with: event)
            }
        }
        var time: TimeInterval = 100
        send(.leftMouseDown, start, time)
        for step in 1 ... 20 {
            time += 0.025
            send(.leftMouseDragged, CGPoint(x: start.x + travel.width * CGFloat(step) / 20, y: start.y + travel.height * CGFloat(step) / 20), time)
        }
        send(.leftMouseUp, CGPoint(x: start.x + travel.width, y: start.y + travel.height), time + 0.2)
    }
}

extension AlbumCabinetModel {
    /// Albums for renders, without reading the folders.
    func preview(albums: [MacAlbum], status: Status) {
        // A preview stands for an open library, which Jump to moves.
        isOpen = true
        apply(albums, pending: 0, noFolders: status == .noFolders)
    }

    /// Hidden albums for renders, which aren't kept.
    func previewHidden(_ ids: [String: Double]) {
        hiddenIDs = ids
    }

    /// The state of Save order for an album, for renders.
    func previewOrderSave(_ state: OrderSave?, for album: MacAlbum) {
        orderSaves[album.id] = state
    }

    /// A view for renders, which isn't remembered for the next launch.
    func previewView(_ view: LibraryView) {
        remembers = false
        self.view = view
    }
}

/// The view, or nothing in its place, which a stack lays out without its spacing.
struct ShownIf: ViewModifier {
    let shown: Bool

    func body(content: Content) -> some View {
        if shown { content }
    }
}
