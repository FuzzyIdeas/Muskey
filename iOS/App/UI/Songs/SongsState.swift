import Foundation
import Observation
import os
import SwiftUI

private let downloadLog = Logger(subsystem: "com.lowtechguys.Muskey", category: "Downloads")

/// A folder that the songs face lists at the end: the iPhone's Muskey folder, or one of the current Mac's folders.
enum FolderRef: Hashable {
    case iPhone
    /// A music folder of a Mac's Settings > Library, by its name as the first part of the Mac's song paths.
    case mac(macID: String, root: String)
}

/// A pill at the bottom of the songs face after an action that can't be seen otherwise: Hidden with Undo, a queued
/// album.
struct SongsToast: Identifiable {
    let id = UUID()
    var text: String
    var actionLabel: String?
    var action: (@MainActor () -> Void)?
    /// Runs once the pill goes away without its action.
    var expire: (@MainActor () -> Void)?
}

/// A control that Delete or Remove was used from, which shows the red pill when the Mac doesn't do it: a song row, the
/// open album's heading for the album or its artist, a folder's heading, or a folder row of the Folders section. Folders
/// go by their place, as `HiddenSet.place` writes it.
enum SongsControl: Hashable {
    case song(String)
    case album(String)
    case artist(String)
    case folder(String)
    case root(String)
}

/// A Delete that waits for its dialog: the songs, the name that the dialog asks about, and the control it came from.
struct PendingDelete: Identifiable {
    let id = UUID()
    var name: String
    var songs: [Song]
    var control: SongsControl
    /// Where copies of the songs stay, and which songs have none (`KeptCopies.message`).
    var kept: String?
}

/// A Remove of a Mac's folder that waits for its dialog.
struct PendingUnshare: Identifiable {
    let id = UUID()
    var macID: String
    var root: String
    var count: Int
}

/// A pasted link that the Mac or the iPhone downloads.
struct LinkJob: Equatable {
    var url: URL
    var progress: Double?
    var failed = false
    /// The song's name, for the downloads under Add a Link, while it is known.
    var title: String?
}

/// A link copied in another app, with what it holds, which the pill at the bottom of the songs face offers to download.
/// The pill shows as soon as the link is found, with the site and the kind that the link itself tells, while what it
/// holds is read over the network.
struct CopiedLink: Equatable {
    var url: URL
    /// What the link holds, nil while it is read.
    var details: MacWire.LinkDetails?
    /// Its download started from the pill, which shows the progress until it ends.
    var started = false

    /// The link of what downloads: the song's own page for a song, the pasted link for a list.
    var target: URL { details?.song.flatMap { URL(string: $0.link) } ?? url }

    /// What the link holds, as the pill names it: from what was read, else from the link.
    var kind: String {
        if details?.kind == .song { return "Track" }
        return Self.kind(of: url, list: details != nil)
    }

    /// The site, as the pill names it while the link is read.
    var site: String { Self.site(of: url) }

    /// What a link holds, from its address alone. A `list` is never a track, which the read already settled.
    static func kind(of url: URL, list: Bool = false) -> String {
        let path = url.path.lowercased()
        if ["mp3", "m4a", "aac", "wav", "aif", "aiff", "flac", "caf", "alac"].contains(url.pathExtension.lowercased()) { return "Track" }
        if LinkFinder.isSpotify(url) {
            if path.contains("/album/") { return "Album" }
            if path.contains("/artist/") { return "Artist" }
            if path.contains("/track/"), !list { return "Track" }
            return "Playlist"
        }
        switch site(of: url) {
        case "SoundCloud":
            // soundcloud.com/artist, soundcloud.com/artist/track and soundcloud.com/artist/sets/name; a short
            // on.soundcloud.com link can be any of them.
            let parts = url.pathComponents.filter { $0 != "/" }
            if parts.contains("sets") { return "Playlist" }
            if parts.count == 1, url.host()?.lowercased() != "on.soundcloud.com" { return "Artist" }
            return list ? "Playlist" : "Track"
        case "Bandcamp":
            if path.hasPrefix("/album/") { return "Album" }
            if path.hasPrefix("/track/") { return list ? "Album" : "Track" }
            return "Artist"
        case "YouTube", "YouTube Music":
            break
        default:
            return list ? "Playlist" : "Track"
        }
        if path.hasPrefix("/@") || path.hasPrefix("/channel/") || path.hasPrefix("/c/") || path.hasPrefix("/user/") { return "Artist" }
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let listID = query.first { $0.name == "list" }?.value
        if listID?.hasPrefix("OLAK5uy_") == true || path.hasPrefix("/browse/mpreb") { return "Album" }
        // A video of a playlist plays as the video: `watch?v=…&list=…` and `youtu.be/…`.
        let video = query.contains { $0.name == "v" } || url.host()?.lowercased() == "youtu.be" || path.hasPrefix("/shorts/")
        if video, !list { return "Track" }
        return "Playlist"
    }

    /// The name of a link's site: YouTube Music, YouTube, Spotify, SoundCloud, Bandcamp, or its host.
    static func site(of url: URL) -> String {
        let host = (url.host() ?? "").lowercased()
        let bare = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        if bare == "music.youtube.com" { return "YouTube Music" }
        if bare == "youtu.be" || bare == "youtube.com" || bare.hasSuffix(".youtube.com") { return "YouTube" }
        if LinkFinder.isSpotify(url) { return "Spotify" }
        if bare == "soundcloud.com" || bare.hasSuffix(".soundcloud.com") || bare == "on.soundcloud.com" { return "SoundCloud" }
        if bare.hasSuffix("bandcamp.com") { return "Bandcamp" }
        return bare
    }
}

/// Where an album is added, which decides whether it keeps going when Muskey leaves the screen.
enum AlbumPlace: String, Codable {
    /// The Mac downloads the songs, whatever the iPhone does meanwhile.
    case mac
    /// The iPhone downloads them, and iOS keeps Muskey running for it in the background.
    case iPhoneBackground
    /// The iPhone downloads them, and iOS refused the background task, so they download while Muskey is open.
    case iPhoneOpen

    var onIPhone: Bool { self != .mac }
}

/// Add Album of a pasted list, while it adds and after it was added, failed or stopped. It is kept in a file, so an
/// add that stopped when Muskey quit shows with Resume after the next launch.
struct AlbumAdding: Equatable, Codable {
    var url: URL
    var status: AlbumStatus?
    var failed = false
    /// The Mac that adds the album, or nil when the iPhone adds it.
    var mac: String?
    /// The list that was read from the link, which Resume adds again.
    var details: MacWire.LinkDetails?
    var place: AlbumPlace = .iPhoneOpen

    /// `3 of 12`, once the songs are known.
    var count: String? {
        guard let status, status.total > 0 else { return nil }
        return "\(status.completed) of \(status.total)"
    }

    var added: Bool { status?.done == true && !failed }
    /// The songs that Keep kept, once the add ended with Keep.
    var keptSongs: Int? { status?.ended == .kept ? status?.added : nil }
    /// It stopped before every song was tried, and Resume goes on from where it stopped.
    var stopped: Bool { failed && status?.stopped == true }
    /// The songs still download.
    var running: Bool { !failed && status?.done != true }

    /// `Stopped at 4 of 12`, `2 songs failed`, or `Adding failed` when no song was the cause.
    var failure: String {
        if stopped, let status { return "Stopped at \(status.completed) of \(status.total)" }
        guard let failedSongs = status?.failed, failedSongs > 0 else { return "Adding failed" }
        return failedSongs == 1 ? "1 song failed" : "\(failedSongs) songs failed"
    }

    /// Where the songs download: `On Studio Mac` or `On this iPhone`.
    var placeName: String { place == .mac ? "On \(mac ?? "the Mac")" : "On this iPhone" }

    /// Whether the add keeps going when Muskey leaves the screen.
    var placeAdvice: String {
        switch place {
        case .mac: "Safe to leave"
        case .iPhoneBackground: "Safe to switch apps"
        case .iPhoneOpen: "Keep Muskey open"
        }
    }

    /// The line under the buttons while the songs download, as VoiceOver reads it.
    var placeLine: String { "\(placeName) · \(placeAdvice)" }

    /// How much of the whole list downloaded, from 0 to 1.
    var fraction: Double {
        guard let status else { return 0 }
        if let progress = status.progress { return min(max(progress, 0), 1) }
        return status.total > 0 ? Double(status.completed) / Double(status.total) : 0
    }

    /// The song of the add that a row of the list is, by its link or its place in the list.
    func track(for entry: MacWire.LinkDetails.Entry, at index: Int) -> AlbumTrack? {
        status?.track(for: entry.link, at: index, title: entry.title)
    }
}

/// The last album that was added, in Application Support, so an add that stopped or that the Mac still runs is
/// found again after Muskey was quit.
enum AlbumAddStore {
    static var url: URL {
        if SongsTestProbe.enabled { return FileManager.default.temporaryDirectory.appending(path: "mock-album-add.json") }
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return support.appending(path: "AlbumAdd.json")
    }

    static func load() -> AlbumAdding? {
        (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(AlbumAdding.self, from: $0) }
    }

    static func save(_ adding: AlbumAdding?) {
        guard let adding else {
            try? FileManager.default.removeItem(at: url)
            return
        }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(adding).write(to: url, options: .atomic)
    }
}

/// What the Mac or the iPhone read from the link in the search bar.
enum LinkLookup: Equatable {
    case reading
    case ready(MacWire.LinkDetails)
    case failed(SongsFailure)
    /// After the ✕ of a failed read: the row downloads the link as it is, as before links were read.
    case plain
}

struct LinkRead: Equatable {
    var url: URL
    var state: LinkLookup
}

/// What the songs face and its sheets show and do. The Mac, the models and per-song memory aren't observable, so
/// `version` is bumped when they change and the views read it.
@MainActor @Observable
final class SongsState {
    let model: AppModel

    var query = ""
    var expandedAlbumID: String? {
        // Select ends with the album that it picks songs of.
        didSet { if albumSelecting != nil, albumSelecting == oldValue, expandedAlbumID != oldValue { stopSelecting() } }
    }
    /// The album ids of the last Smart or Random draw, which the grid keeps until the shuffle button or another order
    /// asks for a new one. Albums added after the draw come after it.
    @ObservationIgnored private var drawnAlbums: [String] = []
    @ObservationIgnored private var drawnAt = Date.distantPast

    /// Smart draws again when the app comes back after half an hour, so the albums added and played since then come up.
    func drawAgainIfStale() {
        guard model.settings.songsAlbums == .smart, !drawnAlbums.isEmpty, Date().timeIntervalSince(drawnAt) > 30 * 60 else { return }
        drawAlbumsAgain()
    }
    /// Bumped after each new draw, so the grid reads the albums again.
    private(set) var draws = 0
    /// Where the sleeve flow of Smart and Random stands, kept here so it stays after the list scrolls it away.
    @ObservationIgnored let albumFlow = SleeveFlowModel()
    /// The songs face read its launch arguments and Setup into this state, which it does once.
    @ObservationIgnored var prepared = false
    /// The row that the list scrolls to the top next, set when an album opens.
    var scrollTarget: String?
    /// Select is on for the Queue, and the rows picked by their place in it.
    var queueSelecting = false
    var queueSelection: Set<Int> = []
    /// Select is on for the songs of this album, and the songs picked by id, in the order that they were picked
    /// (SongsPlaylistSongs.swift).
    var albumSelecting: String?
    var albumPicked: [String] = []
    /// Songs that are being taken out of a playlist album or added to one, which show a spinner.
    var moving: Set<String> = []
    /// Where the song rows of albums sit on screen, for the two-finger drag that picks songs.
    @ObservationIgnored let rowFrames = SongsRowFrames()
    var toast: SongsToast?
    /// The Edit sheet of a song or an album, and the iPad's tag table in a wide window (SongsTagEditing.swift).
    var tagSheet: TagEditor?
    var tagTable: TagEditor?
    /// A shake asks whether to undo the last tag edit.
    var tagShaken = false
    var link: LinkJob?
    var linkRead: LinkRead?
    /// A link copied in another app, read when Muskey came to the front while Copied links is on.
    var copiedLink: CopiedLink?
    /// The clipboard's change count when it was last looked at, so the same copy is read once while Muskey runs.
    @ObservationIgnored private var clipboardCount = -1
    @ObservationIgnored private var checkingClipboard = false
    /// The copied link that was dismissed or downloaded, which doesn't show again while Muskey runs.
    @ObservationIgnored private var dismissedLink: URL?
    /// Play all of a pasted list, while its first song downloads or after it failed. The url is the pasted link.
    var playingAll: LinkJob?
    var addingAlbum: AlbumAdding? {
        didSet {
            guard addingAlbum != oldValue else { return }
            keepAlbum(oldValue)
            AlbumActivity.shared.sync(addingAlbum, ending: addingAlbum.map { albumEnding($0.url) } ?? false)
        }
    }
    /// Playlist links whose Sync from YouTube Playlist was turned on in the link row before the album was added.
    var syncOnAdd: Set<URL> = []
    /// The album that the grid or the vinyl cabinet brings into view next, after it was added.
    var revealAlbumID: String?
    /// The song that Open in library brings into view in its album's list, which it lights for a moment.
    var revealSongID: String?
    var nowPlaying: Song?
    var keeping: Set<String> = []
    /// Songs whose Mac Retry asks whether it answers again, by song id.
    var checking: Set<String> = []
    /// Song rows whose keep or play failed, by song id.
    var rowFailures: [String: SongsRowFailure] = [:]
    /// Pair again in Settings, after a request to the Mac failed because it refused the pairing key.
    var macFailure: SongsFailure?
    /// The Mac whose Not reachable or Pair again pill was dismissed, until it answers again.
    var dismissedUnreachable: String?
    var failedModels: Set<ModelKind> = []
    var pendingDelete: PendingDelete?
    var pendingUnshare: PendingUnshare?
    /// Deletes and Removes that wait for the Mac, by the control they came from, which shows a spinner meanwhile.
    var working: Set<SongsControl> = []
    /// Headings and folder rows whose Delete or Remove failed. A song row's failure is in `rowFailures`.
    var controlFailures: [SongsControl: SongsRowFailure] = [:]
    var version = 0
    var showSettings = false
    var showPairing = false
    /// Setup over the whole screen, on the first launch.
    var showSetup = false
    var path: [FolderRef] = []
    /// The glass button at the bottom right shows its controls.
    var controlsOpen = false
    /// The work that a swipe took out of the songs face's pill, until it ends or fails.
    var sweptWork: Set<SongsWork.Swept> = []
    /// The songs face fills a wide iPad window (`PadMode`), which has room for the glass controls to stay open.
    var wideWindow = false
    /// The songs face fills a wide iPad window that is taller than wide, where the riffle takes the left side and the
    /// front album, or the sidebar, the right side.
    var uprightWindow = false {
        didSet {
            // A search or Add a Link that was open sideways carries on in the sidebar.
            guard uprightWindow, !oldValue, searching, hasAlbums else { return }
            let link = linkMode
            searching = false
            padSidebar = link ? .activity : .search
        }
    }
    /// The sidebar that takes the right side of an upright iPad window, open on one of its tabs, or closed.
    var padSidebar: PadSidebarTab? {
        didSet {
            if let padSidebar { padSidebarLast = padSidebar }
            // Closing the sidebar closes its search, as Home does beside the iPhone's search bar.
            else if oldValue != nil, uprightWindow {
                linkBeforeEdit = nil
                query = ""
            }
        }
    }
    /// The tab that the sidebar showed last, which the sidebar button opens it on again: Queue at first.
    var padSidebarLast: PadSidebarTab = .queue
    /// The album that the right side of an upright iPad window shows: the riffle's front album, or the album picked in
    /// the grid or under the back of its sleeve.
    var padAlbumID: String?
    /// When a sleeve last picked the album, while the riffle still riffles to it.
    @ObservationIgnored var padPickedAt = Date.distantPast

    /// The songs face shows two columns in an upright iPad window: the riffle or the grid on the left, and the front
    /// album or the sidebar on the right, over one row of buttons. On the top level of a library with albums. Search
    /// and Add a Link open in the sidebar there (`searchesInSidebar`), never in the iPhone's search bar.
    var padColumns: Bool {
        uprightWindow && path.isEmpty && hasAlbums
    }

    /// Search and Add a Link open as tabs of the sidebar, since the face shows two columns once they open.
    var searchesInSidebar: Bool { uprightWindow && hasAlbums }

    /// The sidebar button: opens the sidebar on the tab that it showed last, or closes it.
    func toggleSidebar() {
        controlsOpen = false
        padSidebar = padSidebar == nil ? padSidebarLast : nil
    }

    /// Search or Add a Link in an upright iPad window: opens the sidebar on its tab, or closes the sidebar when it shows
    /// that tab already.
    func toggleSidebar(_ tab: PadSidebarTab) {
        controlsOpen = false
        padSidebar = padSidebar == tab ? nil : tab
    }

    /// A sleeve of the grid, or of the albums under the back, picks the album that the right side of an upright iPad
    /// window shows. The riffle comes to it, so the album stays in front when the vinyl cabinet shows.
    func pickPadAlbum(_ album: Album) {
        Haptics.tap()
        padAlbumID = album.id
        padPickedAt = Date()
        guard let index = orderedAlbums().firstIndex(where: { $0.id == album.id }) else { return }
        if showsCabinet { albumFlow.goTo(index) } else { albumFlow.jump(to: index) }
    }

    /// Search, Settings and the album controls show from the start, without a tap on the glass button: in a wide iPad
    /// window, and in a library of so few songs that the songs leave the bottom of the face free. On the top level only,
    /// and not while searching.
    var controlsPinned: Bool {
        path.isEmpty && !searching && (wideWindow || model.library.visibleSongs.count < Self.fewSongs)
    }
    static let fewSongs = 5
    /// The search bar at the bottom is open, which it also is while the query has text.
    var searching = false {
        didSet { if !searching { linkMode = false } }
    }
    /// The search bar is open as Add a Link: it takes a pasted link, and a card above it says what a link adds, in place
    /// of the songs and the results.
    var linkMode = false
    /// The search bar has the keyboard.
    var barEditing = false
    /// The text of the search bar when it started being edited while it held a link. Leaving the bar without a new link
    /// puts it back, and meanwhile a tap outside the bar only ends the editing.
    var linkBeforeEdit: String?
    /// Rows whose swipe buttons show, by row and edge. The record and the glass button at the bottom right fade out
    /// meanwhile, so they don't cover the buttons of a row at their height.
    private(set) var openSwipes: Set<String> = []

    private var toastTask: Task<Void, Never>?
    /// Downloads the songs of a list after its first one, as the Queue needs them.
    private var listTask: Task<Void, Never>?
    /// The adds that run, by their link, which a Resume or the end of a background task stops.
    @ObservationIgnored private var albumTasks: [URL: Task<Void, Never>] = [:]
    /// Keep or Delete of an add, from the press until the add ends, while its Stop menu hides.
    private var albumEndings: [URL: AlbumEnd] = [:]
    /// The adds of a Mac that were told to end, since a Mac that hadn't answered yet is told once it does.
    @ObservationIgnored private var albumEndsSent: Set<URL> = []
    /// The download of the pasted link's song, and of Play all's first song, which their ✕ stops.
    @ObservationIgnored private var linkTask: Task<Void, Never>?
    @ObservationIgnored private var playAllTask: Task<Void, Never>?
    /// The task that keeps an album that the iPhone adds going in the background.
    #if !APPSTORE
        @ObservationIgnored private var albumBackgrounds: [URL: AlbumBackground] = [:]
    #endif
    /// When the add was written to its file last, since its percent changes many times a second.
    @ObservationIgnored private var albumKept = Date.distantPast

    /// The albums of the top shelf, oldest first, the other albums in the order of the songs face, and the albums of the
    /// bottom shelf, newest first. The order of the songs face is by artist in A–Z, newest first in Recently
    /// added, or the order of the last draw, which is made the first time the albums show in Smart or Random. The albums
    /// of both shelves stay out of the draws, so they only come up from their shelf.
    func shelvedAlbums() -> (shelf: [Album], albums: [Album], bottom: [Album]) {
        _ = draws
        let order = model.settings.songsAlbums
        let library = model.library
        let (shelf, albums, bottom) = library.onShelves(library.artists.flatMap(\.albums))
        switch order {
        case .alphabetical:
            return (shelf, albums, bottom)
        case .added:
            return (shelf, AlbumOrder.recentlyAdded(albums), bottom)
        case .smart, .random:
            if drawnAlbums.isEmpty {
                let now = Date()
                drawnAt = now
                drawnAlbums = AlbumOrder.draw(albums, order, signals: { library.smartSignals(of: $0, now: now) })
            }
            return (shelf, AlbumOrder.arrange(albums, drawn: drawnAlbums), bottom)
        }
    }

    /// The albums of the top shelf, the others and the albums of the bottom shelf, as the vinyl cabinet stands them.
    func orderedAlbums() -> [Album] {
        let (shelf, albums, bottom) = shelvedAlbums()
        return shelf + albums + bottom
    }

    /// The albums show as the vinyl cabinet rather than the grid, as the Album view setting picks for the order.
    var showsCabinet: Bool { model.settings.albumView.cabinet(for: model.settings.songsAlbums) }

    /// The library has albums for the vinyl cabinet or the grid to show.
    var hasAlbums: Bool { model.library.artists.contains { !$0.albums.isEmpty } }

    func setAlbumView(_ view: AlbumView) {
        guard view != model.settings.albumView else { return }
        // An album open in the grid would otherwise come up in a sheet over the sleeves, and the other way around.
        expandedAlbumID = nil
        model.settings.albumView = view
    }

    func setAlbumOrder(_ order: AlbumOrder) {
        guard order != model.settings.songsAlbums else { return }
        // An album open in the grid would otherwise come up in a sheet over the sleeves, and the other way around.
        expandedAlbumID = nil
        model.settings.songsAlbums = order
        drawnAlbums = []
        draws += 1
    }

    /// The shuffle button: another Smart or Random order.
    func drawAlbumsAgain() {
        drawnAlbums = []
        draws += 1
    }

    init(model: AppModel) {
        self.model = model
        NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.drawAgainIfStale() }
        }
        // Chained, so another part that listens to the same Mac or models still hears about changes.
        if let mac = model.mac {
            let previous = mac.onChange
            mac.onChange = { [weak self] in
                previous?()
                MainActor.assumeIsolated {
                    guard let self else { return }
                    // A Mac that answers again shows its Not reachable pill the next time it stops answering.
                    if let mac = self.model.mac, let current = mac.current, mac.status(of: current) == .connected,
                       self.dismissedUnreachable == current.id {
                        self.dismissedUnreachable = nil
                    }
                    // Not reachable goes away from the songs whose Mac answers again.
                    for (id, failure) in self.rowFailures where failure.pill == .notReachable {
                        if let song = self.library.song(id: id), self.model.canPlay(song) { self.rowFailures[id] = nil }
                    }
                    self.version += 1
                }
            }
        }
        if let models = model.models {
            let previous = models.onChange
            models.onChange = { [weak self] in
                previous?()
                MainActor.assumeIsolated { self?.version += 1 }
            }
        }
    }

    var library: Library { model.library }

    // MARK: Playing

    /// Plays a song from a list and turns the page back to the record. The page turn plays its own haptic. A song
    /// that doesn't start leaves a red pill on its row, seen once the page turns back. The row of the song that plays
    /// only turns the page back, since a double tap on the record is what starts a song over.
    func play(_ song: Song, _ context: PlaybackContext) {
        if searching, !query.isEmpty { rememberSearch() }
        guard model.canPlay(song) else { return unreachable(song, context) }
        rowFailures[song.id] = nil
        let loaded = model.player.song?.id == song.id && model.player.activity?.failed != true
        model.face = .player
        if loaded { return }
        Task {
            let player = model.player
            await player.play(song, context: context)
            guard player.song?.id == song.id, player.activity?.failed == true else { return }
            let pill = await rowPill(of: nil, for: song) ?? .didntStart
            var retry: (@MainActor () -> Void)?
            if pill != .notOnMac { retry = { [weak self] in self?.play(song, context) } }
            rowFailures[song.id] = SongsRowFailure(pill: pill, retry: retry)
        }
    }

    /// A song that needs a Mac that doesn't answer stays on the songs face: its row says Not reachable at once, and
    /// Retry, or another tap, asks the Mac whether it answers now and plays the song if it does.
    private func unreachable(_ song: Song, _ context: PlaybackContext) {
        if rowFailures[song.id]?.pill == .notReachable { return retryUnreachable(song, context) }
        Haptics.tap()
        rowFailures[song.id] = SongsRowFailure(pill: .notReachable, retry: { [weak self] in self?.retryUnreachable(song, context) })
    }

    private func retryUnreachable(_ song: Song, _ context: PlaybackContext) {
        guard !checking.contains(song.id) else { return }
        Haptics.tap()
        rowFailures[song.id] = nil
        checking.insert(song.id)
        Task {
            if let mac = model.mac, let info = mac.mac(id: song.macID) { _ = await mac.check(info) }
            model.macsChanged()
            checking.remove(song.id)
            if model.canPlay(song) {
                play(song, context)
            } else {
                rowFailures[song.id] = SongsRowFailure(pill: .notReachable, retry: { [weak self] in self?.retryUnreachable(song, context) })
            }
        }
    }

    /// Turns the page back to the record without changing the song, the way the page turned last.
    func flipToPlayer() {
        guard model.player.song != nil else { return }
        model.face = .player
    }

    /// Plays an album from its first song that can play, after a tap on its sleeve. An album that already plays only
    /// turns the page back, as the row of the song that plays does. An album whose songs all wait for a Mac that
    /// doesn't answer opens its songs under `row` instead, where each one says so on a tap.
    func playAlbum(_ album: Album, row: String? = nil) {
        if searching, !query.isEmpty { rememberSearch() }
        if model.player.song.map(library.albumID(of:)) == album.id, model.player.activity?.failed != true {
            flipToPlayer()
            return
        }
        guard let first = album.songs.first(where: model.canPlay) else {
            if let row, expandedAlbumID != album.id { toggleAlbum(album.id, row: row) }
            return
        }
        play(first, .album(id: album.id))
    }

    /// Plays an album in a smart shuffle (`SmartShuffle`), from a random song, or shuffles the album that plays from
    /// the song that plays, which plays on. The album's songs then list in the new order. Shuffle in an album's
    /// heading stays on the songs face to show that order, except on an upright iPad window when it starts another album;
    /// VoiceOver's Shuffle on a sleeve turns the page.
    func shuffleAlbum(_ album: Album, turnsPage: Bool = true) {
        if searching, !query.isEmpty { rememberSearch() }
        let player = model.player
        if player.shuffleTarget == .album(id: album.id) {
            withAnimation(.snappy(duration: 0.35)) { player.shuffleFromButton() }
        } else {
            Haptics.tap()
            Task { await player.shuffle(album.songs, context: .album(id: album.id)) }
        }
        if turnsPage { model.face = .player }
    }

    /// Plays every album of an artist from the first song that can play.
    func playArtist(_ name: String) {
        if searching, !query.isEmpty { rememberSearch() }
        let songs = library.songs(ofArtist: name)
        guard let first = songs.first(where: model.canPlay) ?? songs.first else { return }
        play(first, .artist(name: name))
    }

    /// Opens an album's songs under its row after a long press on its sleeve, or closes them. The list scrolls the
    /// row to the top once it opens, so the songs start on screen even when an album above it just closed. The sleeves
    /// of Smart and Random open the songs in a sheet instead, which needs no scroll.
    func toggleAlbum(_ id: String, row: String) {
        Haptics.tick()
        if expandedAlbumID == id {
            expandedAlbumID = nil
        } else {
            expandedAlbumID = id
            if row != SongsSleeveFlow.rowID { scrollTarget = SongsSleeveRowItems.scrollID(row) }
        }
    }

    /// Opens the songs of another album in place of the ones that show, from the row of the artist's albums, and brings
    /// its sleeve into view.
    func openAlbum(_ album: Album) {
        Haptics.tick()
        expandedAlbumID = album.id
        revealAlbumID = album.id
    }

    // MARK: Queue

    func enqueue(_ songs: [Song]) {
        Haptics.tap()
        library.enqueue(songs)
    }

    func queueAlbum(_ album: Album) {
        Haptics.flip()
        library.enqueue(album.songs)
        show(SongsToast(text: "Album queued"))
    }

    func removeFromQueue(at index: Int) {
        Haptics.tap()
        var ids = library.queue.map(\.id)
        guard ids.indices.contains(index) else { return }
        ids.remove(at: index)
        library.queueIDs = ids
    }

    func moveQueue(from source: IndexSet, to destination: Int) {
        Haptics.tick()
        var ids = library.queue.map(\.id)
        ids.move(fromOffsets: source, toOffset: destination)
        library.queueIDs = ids
        queueSelection = []
    }

    /// Select on the Queue's heading: a tap on a row of the Queue picks it instead of playing it.
    func toggleQueueSelecting() {
        Haptics.tick()
        queueSelecting.toggle()
        queueSelection = []
    }

    /// Picks or unpicks a row of the Queue by its place, since the same song can be queued twice.
    func toggleQueueSelection(_ index: Int) {
        Haptics.tick()
        if queueSelection.contains(index) { queueSelection.remove(index) } else { queueSelection.insert(index) }
    }

    func removeSelectedFromQueue() {
        let before = library.queueIDs
        let ids = library.queue.map(\.id)
        let kept = ids.indices.filter { !queueSelection.contains($0) }.map { ids[$0] }
        let removed = ids.count - kept.count
        guard removed > 0 else { return }
        Haptics.tap()
        library.queueIDs = kept
        queueSelection = []
        queueSelecting = false
        show(SongsToast(text: removed == 1 ? "1 song removed" : "\(spacedCount(removed)) songs removed", actionLabel: "Undo", action: { [weak self] in
            self?.library.queueIDs = before
            Haptics.tap()
        }))
    }

    func clearQueue() {
        let before = library.queueIDs
        guard !before.isEmpty else { return }
        Haptics.flip()
        library.queueIDs = []
        queueSelection = []
        queueSelecting = false
        show(SongsToast(text: "Queue cleared", actionLabel: "Undo", action: { [weak self] in
            self?.library.queueIDs = before
            Haptics.tap()
        }))
    }

    // MARK: Keep and remove

    func isKept(_ song: Song) -> Bool {
        _ = version
        return model.mac?.isKept(song) ?? false
    }

    func isCached(_ song: Song) -> Bool {
        _ = version
        return model.mac?.cachedFile(for: song) != nil
    }

    /// Keeps a Mac song on the iPhone (swipe left).
    func keep(_ song: Song) {
        guard let mac = model.mac else { return }
        Haptics.tap()
        rowFailures[song.id] = nil
        keeping.insert(song.id)
        Task {
            do {
                try await mac.keep(song)
            } catch {
                let pill = await rowPill(of: error, for: song)
                var retry: (@MainActor () -> Void)?
                if pill == .notReachable {
                    // The Mac is asked whether it answers again first, since a Mac that didn't answer isn't asked
                    // by the keep itself.
                    retry = { [weak self] in self?.keepAfterCheck(song) }
                } else if pill != .notOnMac, pill != .pairAgain {
                    retry = { [weak self] in self?.keep(song) }
                }
                rowFailures[song.id] = SongsRowFailure(pill: pill, retry: retry)
            }
            keeping.remove(song.id)
            version += 1
        }
    }

    private func keepAfterCheck(_ song: Song) {
        rowFailures[song.id] = nil
        keeping.insert(song.id)
        Task {
            if let mac = model.mac, let info = mac.mac(id: song.macID) { _ = await mac.check(info) }
            keeping.remove(song.id)
            keep(song)
        }
    }

    /// The pill for a failed keep or play of a song row. A play that failed has no error to read, so a song that the
    /// Mac no longer lists is found by asking for the Mac's songs again. The list keeps the row until its ✕, so the
    /// pill has somewhere to show.
    private func rowPill(of error: Error?, for song: Song) async -> SongsFailure? {
        if let error, let failure = SongsFailure.of(error) {
            if failure == .pairAgain { macFailure = .pairAgain }
            return failure
        }
        if !model.canPlay(song) { return .notReachable }
        guard case .mac = song.source, let mac = model.mac, let songs = try? await mac.songs() else { return nil }
        return songs.contains(where: { $0.id == song.id }) ? nil : .notOnMac
    }

    /// The ✕ of a failed row. A song that isn't on the Mac anymore leaves the list then.
    func dismissRowFailure(_ song: Song) {
        let gone = rowFailures[song.id]?.pill == .notOnMac
        rowFailures[song.id] = nil
        if gone { Task { await loadMacSongs() } }
    }

    // MARK: Hide

    /// Puts an album on the top shelf or takes it off, and brings it into view where it went.
    func setTopShelf(_ album: Album, _ on: Bool) {
        Haptics.tap()
        library.setShelved(album, on)
        revealAlbumID = album.id
    }

    /// The same for the bottom shelf.
    func setBottomShelf(_ album: Album, _ on: Bool) {
        Haptics.tap()
        library.setLowered(album, on)
        revealAlbumID = album.id
    }

    /// Leaves a song, an album, an artist or a folder out of the songs face and CarPlay. Nothing is deleted and the
    /// sync goes on. The hidden songs leave the Queue, and Undo on the Hidden pill puts both back.
    func hide(_ item: HiddenItem) {
        Haptics.tap()
        let queueBefore = library.queueIDs
        // The library still finds a hidden album by its id, which would keep its songs open.
        if item.kind == .album, expandedAlbumID == item.key { expandedAlbumID = nil }
        model.hide(item)
        let queue = library.queueIDs.filter { id in !(library.song(id: id).map(library.hides) ?? false) }
        if queue != library.queueIDs { library.queueIDs = queue }
        closeWhatLeft()
        show(SongsToast(text: "Hidden", actionLabel: "Undo", action: { [weak self] in
            guard let self else { return }
            model.unhide(item)
            library.queueIDs = queueBefore
            Haptics.tap()
        }))
    }

    /// Show in Settings > Hidden.
    func unhide(_ item: HiddenItem) {
        Haptics.tap()
        model.unhide(item)
    }

    /// Hide Album, or Unhide Album on a hidden album, which goes back among the albums and comes into view there.
    func toggleHidden(_ album: Album) {
        guard library.isHidden(album) else { return hide(.album(album)) }
        Haptics.tap()
        model.unhide(.album(album))
        revealAlbumID = album.id
    }

    /// The open album, and the folders open on top of the face, close once nothing of them shows anymore.
    private func closeWhatLeft() {
        if let id = expandedAlbumID, library.album(id: id) == nil { expandedAlbumID = nil }
        let open = path.filter { !library.songs(in: $0).isEmpty || $0 == .iPhone && !library.hidesIPhone }
        if open != path { path = open }
    }

    // MARK: Delete

    /// A Mac syncs its Synced folder with the iPhone's Muskey folder, so deleting an iPhone song moves that Mac's copy to
    /// its Trash too. It is the Mac picked in Settings > Synced folder, which can differ from the Mac that is browsed.
    private var syncsWithMac: Bool {
        model.settings.syncedFolder?.isEmpty == false && model.mac?.syncMac != nil
    }

    private static func onMac(_ song: Song) -> Bool {
        if case .mac = song.source { return true }
        return false
    }

    /// The Macs whose files a Delete moves to their Trash, and whether it deletes files on the iPhone: the Mac that is
    /// browsed for its songs, and the Mac that syncs for its copies of the iPhone songs.
    func places(of songs: [Song]) -> (iPhone: Bool, macs: [String]) {
        let iPhone = songs.contains(where: \.isLocal)
        var macs: [String] = []
        if songs.contains(where: Self.onMac), let name = model.mac?.current?.name { macs.append(name) }
        if iPhone, syncsWithMac, let name = model.mac?.syncMac?.name, !macs.contains(name) { macs.append(name) }
        return (iPhone, macs)
    }

    /// The words under the Delete dialog's title, when the songs and the copies of the iPhone songs are on two Macs.
    static func deleteMessage(count: Int, iPhone: Bool, macs: [String]) -> String {
        guard macs.count > 1 else { return deleteMessage(count: count, iPhone: iPhone, mac: macs.first) }
        let songs = count == 1 ? "1 song" : "\(spacedCount(count)) songs"
        let names = macs.dropLast().joined(separator: ", ") + " and " + (macs.last ?? "")
        return "\(songs) on iPhone, \(names). The Macs move their copies to the Trash."
    }

    /// The words under the Delete dialog's title: how many songs, where they are, and where the Mac's files go.
    static func deleteMessage(count: Int, iPhone: Bool, mac: String?) -> String {
        let songs = count == 1 ? "1 song" : "\(spacedCount(count)) songs"
        guard let mac else { return "\(songs) on iPhone." }
        guard iPhone else { return "\(songs) on \(mac). \(mac) moves \(count == 1 ? "it" : "them") to the Trash." }
        return "\(songs) on iPhone and \(mac). \(mac) moves its copies to the Trash."
    }

    static func deleteButton(count: Int) -> String {
        count == 1 ? "Delete Song" : "Delete \(spacedCount(count)) Songs"
    }

    /// Delete on a row, a heading or a folder: the dialog asks first.
    func askDelete(_ songs: [Song], name: String, from control: SongsControl) {
        let songs = songs.filter { $0.isLocal || Self.onMac($0) }
        guard !songs.isEmpty else { return }
        Haptics.tick()
        pendingDelete = PendingDelete(name: name, songs: songs, control: control, kept: keptCopies(of: songs).message)
    }

    /// The copies of `songs` that a Delete leaves: every other file of the library, without the copies that the Mac that
    /// syncs moves to its Trash with the iPhone's songs.
    func keptCopies(of songs: [Song]) -> KeptCopies {
        var gone = Set(songs.map(\.id))
        if syncsWithMac, let macID = model.mac?.syncMac?.id, let root = model.syncedRoot(macID: macID) {
            gone.formUnion(library.syncedCopies(of: songs.filter(\.isLocal), macID: macID, synced: root).map(\.id))
        }
        let others = library.allSongs.filter { !gone.contains($0.id) && !$0.isStream }
        return KeptCopies(of: songs, among: others) { copy, song in
            if copy.isLocal != song.isLocal, library.albumID(of: copy) == library.albumID(of: song) {
                return .device(copy.isLocal ? "iPhone" : macName(copy.macID) ?? "the Mac")
            }
            return .album(library.album(of: copy)?.title ?? copy.album)
        }
    }

    /// The Delete of the dialog. The Mac moves its files to its Trash first: its songs, and its copies of the iPhone
    /// songs in its Synced folder. Only once it did are the iPhone's files deleted, so a Mac that doesn't answer leaves
    /// everything as it was, with Not reachable and Retry on the control that was used.
    func delete(_ pending: PendingDelete) {
        if pendingDelete?.id == pending.id { pendingDelete = nil }
        clearFailure(pending.control)
        Haptics.tap()
        let songs = pending.songs
        // Songs that are only on the iPhone are deleted at once, while the dialog still closes. A pill that comes in at that
        // moment can stay invisible for all of its 4 seconds, so it waits until the dialog is gone.
        let dialogGone = ContinuousClock.now + .milliseconds(500)
        Task {
            guard await trash(songs, control: pending.control, retry: { [weak self] in self?.delete(pending) }) else { return }
            try? await Task.sleep(until: dialogGone)
            show(SongsToast(text: songs.count == 1 ? "1 song deleted" : "\(spacedCount(songs.count)) songs deleted"))
        }
    }

    /// Moves songs to the Trash, on the Mac for its songs, and on the Mac that syncs for the iPhone's songs with a copy
    /// there. False when the Mac didn't take them, and the control then shows why with `retry`.
    func trash(_ songs: [Song], control: SongsControl, retry: @escaping @MainActor () -> Void) async -> Bool {
        let local = songs.filter(\.isLocal)
        let fromMac = songs.filter(Self.onMac)
        // While another Mac stands in for the one that syncs, the iPhone's songs go here, and the next sync removes them from
        // both Macs.
        let syncs = syncsWithMac && model.mac?.syncStandsIn != true
        var copies: [Song] = []
        if let mac = model.mac, !fromMac.isEmpty || syncs && !local.isEmpty {
            working.insert(control)
            let syncMac = syncs ? mac.syncMac : nil
            if let macID = syncMac?.id, let root = model.syncedRoot(macID: macID) {
                copies = library.syncedCopies(of: local, macID: macID, synced: root)
            }
            do {
                if let syncMac, syncMac.id != mac.current?.id {
                    // The Mac that syncs moves its copies of the iPhone songs to its Trash, and the Mac that is
                    // browsed its own songs.
                    if !local.isEmpty { _ = try await mac.trash(local, on: syncMac) }
                    if !fromMac.isEmpty { _ = try await mac.trash(fromMac, on: nil) }
                } else {
                    _ = try await mac.trash(syncs ? songs : fromMac, on: nil)
                }
            } catch {
                working.remove(control)
                failed(control, error, fallback: .deleteFailed, retry: retry)
                return false
            }
            working.remove(control)
        }
        let fm = FileManager.default
        var removed: [URL] = []
        for song in local {
            guard case let .local(path) = song.source else { continue }
            // To the Trash, as the sync removes files, since the removal syncs to the Mac too.
            let url = Library.folder.appendingPathComponent(path)
            if (try? LocalFolder.recycle(url)) == nil { try? fm.removeItem(at: url) }
            if !fm.fileExists(atPath: url.path) { removed.append(url) }
        }
        SyncJournal.recordRemovals(removed, root: Library.folder)
        let gone = Set(songs.map(\.id) + copies.map(\.id))
        if !local.isEmpty { library.localSongs.removeAll { gone.contains($0.id) } }
        if !fromMac.isEmpty || !copies.isEmpty { library.macSongs.removeAll { gone.contains($0.id) } }
        let queue = library.queueIDs.filter { !gone.contains($0) }
        if queue != library.queueIDs { library.queueIDs = queue }
        closeWhatLeft()
        if !fromMac.isEmpty || syncs && !local.isEmpty { Task { await loadMacSongs() } }
        return true
    }

    // MARK: Remove a Mac's folder

    func askUnshare(macID: String, root: String, count: Int) {
        Haptics.tick()
        pendingUnshare = PendingUnshare(macID: macID, root: root, count: count)
    }

    /// The Remove of the dialog: the Mac takes the folder out of its Settings > Library, and its songs leave the iPhone's
    /// list. No file is deleted.
    func unshare(_ pending: PendingUnshare) {
        if pendingUnshare?.id == pending.id { pendingUnshare = nil }
        guard let mac = model.mac else { return }
        let folder = FolderRef.mac(macID: pending.macID, root: pending.root)
        let control = SongsControl.root(HiddenSet.place(of: folder))
        clearFailure(control)
        working.insert(control)
        Haptics.tap()
        Task {
            do {
                try await mac.unshare(root: pending.root)
            } catch {
                working.remove(control)
                failed(control, error, fallback: .removeFailed) { [weak self] in self?.unshare(pending) }
                return
            }
            working.remove(control)
            library.macSongs.removeAll { $0.macID == pending.macID && Library.macRoot(of: $0) == pending.root }
            closeWhatLeft()
            show(SongsToast(text: "Folder removed"))
            await loadMacSongs()
        }
    }

    /// The red pill on the control that a Delete or a Remove came from, with Retry, which does it again without asking.
    private func failed(_ control: SongsControl, _ error: Error, fallback: SongsFailure, retry: @escaping @MainActor () -> Void) {
        let pill = SongsFailure.of(error) ?? fallback
        if pill == .pairAgain { macFailure = .pairAgain }
        let failure = SongsRowFailure(pill: pill, retry: pill == .pairAgain ? nil : retry)
        if case let .song(id) = control { rowFailures[id] = failure } else { controlFailures[control] = failure }
    }

    func clearFailure(_ control: SongsControl) {
        if case let .song(id) = control { rowFailures[id] = nil } else { controlFailures[control] = nil }
    }

    /// The preset that the preset screen shows.
    var presetDraft: PresetDraft?

    // MARK: Pills

    func show(_ new: SongsToast) {
        toastTask?.cancel()
        toast?.expire?()
        withAnimation(.spring(duration: 0.35)) { toast = new }
        let id = new.id
        toastTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled, let self, self.toast?.id == id else { return }
            self.toast?.expire?()
            withAnimation(.easeOut(duration: 0.25)) { self.toast = nil }
        }
    }

    func runToastAction() {
        guard let toast else { return }
        toastTask?.cancel()
        withAnimation(.easeOut(duration: 0.25)) { self.toast = nil }
        toast.action?()
    }

    // MARK: Links

    /// A link from Muskey in the Share sheet goes into the search bar as a paste would, and is read the same way. The
    /// sheets, a folder and Select of the Queue close, so the link shows at once.
    func takeShared(_ link: URL) {
        showSettings = false
        showPairing = false
        queueSelecting = false
        queueSelection = []
        path = []
        controlsOpen = false
        if showsCabinet { expandedAlbumID = nil }
        query = link.absoluteString
    }

    /// The bottom right corner of the face is cleared of the record and the glass buttons, for a row's swipe buttons or
    /// the Select bar.
    var bottomCleared: Bool { !openSwipes.isEmpty || albumSelecting != nil }

    func swipesShown(_ key: String, _ shown: Bool) {
        if shown { openSwipes.insert(key) } else { openSwipes.remove(key) }
    }

    // MARK: Search

    /// Search in the glass controls: the search bar opens at the bottom, over the songs face's top level, where the
    /// results show.
    func openSearch() {
        controlsOpen = false
        path = []
        linkMode = false
        // An add that stopped shows again with its link, where Resume is.
        if query.isEmpty, let reminder = albumReminder { query = reminder.url.absoluteString }
        if searchesInSidebar { padSidebar = linkInQuery != nil ? .activity : .search } else { searching = true }
    }

    /// Add a Link, from its button beside Search and from the empty library: the search bar opens for a link, without
    /// the keyboard, since the card above it has the Paste button.
    func openLinkBar() {
        controlsOpen = false
        path = []
        query = ""
        if searchesInSidebar { return padSidebar = .activity }
        searching = true
        linkMode = true
    }

    // MARK: History

    /// Searches that played a song, newest first, which show while the search bar is open and empty.
    /// Tests start without them, so one test's searches don't change what the next one sees.
    private(set) var recentSearches: [String] = SongsTestProbe.enabled ? [] : UserDefaults.standard.stringArray(forKey: SongsState.recentSearchesKey) ?? []
    static let recentSearchesKey = "recentSearches"
    static let recentLimit = 12

    /// Keeps the search bar's text in Recent searches, unless it is a link or a single letter.
    func rememberSearch() {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.count >= 2, linkInQuery == nil else { return }
        var searches = recentSearches.filter { $0.caseInsensitiveCompare(text) != .orderedSame }
        searches.insert(text, at: 0)
        setRecentSearches(Array(searches.prefix(Self.recentLimit)))
    }

    func forgetSearch(_ text: String) {
        setRecentSearches(recentSearches.filter { $0 != text })
    }

    func clearSearches() {
        setRecentSearches([])
    }

    func setRecentSearches(_ searches: [String]) {
        recentSearches = searches
        UserDefaults.standard.set(searches, forKey: Self.recentSearchesKey)
    }

    /// A row of Recently downloaded in Add a Link: an album that a list added, or a song of a link.
    enum RecentDownload: Identifiable {
        case song(Song)
        case album(Album)

        var id: String {
            switch self {
            case let .song(song): "song:" + song.id
            case let .album(album): "album:" + album.id
            }
        }
    }

    /// The songs and albums that came from links, newest first: one row for each album that a list added, and one for
    /// each song of a link. Read again when the library changes.
    func recentDownloads() -> [RecentDownload] {
        let generation = library.generation
        if let recentCache, recentCache.generation == generation { return recentCache.rows }
        let songs = library.allSongs
            .filter { $0.sourceLink != nil && playable($0) != nil }
            .sorted { ($0.added ?? .distantPast) > ($1.added ?? .distantPast) }
        var rows: [RecentDownload] = []
        var albums = Set<String>()
        for song in songs {
            if song.albumSourceLink != nil {
                let id = library.albumID(of: song)
                guard albums.insert(id).inserted, let album = library.album(id: id) else { continue }
                rows.append(.album(album))
            } else {
                rows.append(.song(song))
            }
            if rows.count == Self.recentLimit { break }
        }
        recentCache = (generation, rows)
        return rows
    }

    @ObservationIgnored private var recentCache: (generation: Int, rows: [RecentDownload])?

    /// A row of Recently downloaded: its song plays, or its album shows in front, and Add a Link closes.
    func openRecent(_ row: RecentDownload) {
        Haptics.tap()
        switch row {
        case let .song(song):
            closeSearch()
            play(song, .single)
        case let .album(album):
            reveal(album)
        }
    }

    /// The search bar stopped being edited. A bar that held a link and is left empty, or without a link in Add a Link,
    /// gets the link back, so leaving the bar never loses the list that it showed.
    func endBarEditing() {
        barEditing = false
        defer { linkBeforeEdit = nil }
        guard let before = linkBeforeEdit else { return }
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty || linkMode && linkInQuery == nil { query = before }
    }

    /// The search bar's close button, or a tap on the sleeves while it is open and empty: the text goes and the keyboard
    /// with it.
    func closeSearch() {
        linkBeforeEdit = nil
        query = ""
        searching = false
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    /// A link in the search bar, also with words or spaces around it.
    var linkInQuery: URL? {
        if foundLink.query != query {
            #if APPSTORE
                foundLink = (query, LinkFinder.find(in: query).flatMap { AudioLinks.isAudioFile($0) ? $0 : nil })
            #else
                foundLink = (query, LinkFinder.find(in: query))
            #endif
        }
        return foundLink.url
    }

    /// The link found in the search bar's text, which views read several times for each change of the text.
    @ObservationIgnored private var foundLink: (query: String, url: URL?) = ("", nil)

    /// What the Mac read from the link in the search bar, once it is the link that the search bar holds.
    var lookup: LinkLookup? {
        guard let linkRead, linkRead.url == linkInQuery else { return nil }
        return linkRead.state
    }

    /// Reads the link in the search bar on the Mac, or on the iPhone while no Mac answers, a moment after the text stops
    /// changing, since a link typed by hand would otherwise be read at every letter. A Spotify link is read through
    /// Noiseblend. A link that was read already is left as it is.
    func readLink(again: Bool = false) async {
        guard let url = linkInQuery else { return }
        #if APPSTORE
            let spotify = false
        #else
            let spotify = LinkFinder.isSpotify(url)
        #endif
        guard spotify || model.mac?.current != nil || model.links != nil else { return }
        if !again, linkRead?.url == url { return }
        if !again {
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled, linkInQuery == url else { return }
        }
        linkRead = LinkRead(url: url, state: .reading)
        do {
            #if APPSTORE
                let details = try await readDetails(url)
            #else
                let details = try await spotify ? readSpotify(url) : readDetails(url)
            #endif
            guard linkRead?.url == url else { return }
            linkRead?.state = .ready(details)
        } catch {
            // A read that stopped because the search bar changed, or because the songs face was left, leaves no
            // failure behind, and the link is read again when the face shows it again.
            if Task.isCancelled {
                if linkRead?.url == url, linkRead?.state == .reading { linkRead = nil }
                return
            }
            guard linkRead?.url == url else { return }
            let failure = SongsFailure.of(error) ?? .noSongs
            if failure == .pairAgain { macFailure = .pairAgain }
            linkRead?.state = .failed(failure)
        }
    }

    // MARK: Copied links

    /// Looks at the clipboard when Muskey comes to the front, with Detect music links in pasteboard on: a link that
    /// something can read and download is read, and the pill offers it. Asking whether the clipboard holds a link shows
    /// no alert; reading the link shows iOS's Allow Paste alert, unless Muskey's Paste from Other Apps is set to Allow.
    func checkClipboard() async {
        // Screenshots and tests pass the copied text with `--copied-link=`, which skips the clipboard, whose Allow
        // Paste alert would cover the face, and stands for the setting turned on.
        let testText = SongsTestProbe.enabled
            ? ProcessInfo.processInfo.arguments.first { $0.hasPrefix("--copied-link=") }.map { String($0.dropFirst("--copied-link=".count)) }
            : nil
        guard model.settings.copiedLinks || testText != nil else {
            copiedLink = nil
            return
        }
        guard !checkingClipboard else { return }
        checkingClipboard = true
        defer { checkingClipboard = false }
        let text: String
        var count: Int?
        if let testText {
            text = testText
        } else {
            // The clipboard answers only while Muskey is in front: the check at launch waits for the app to be active.
            guard UIApplication.shared.applicationState == .active else { return }
            let board = UIPasteboard.general
            let changeCount = board.changeCount
            // A copy that was dismissed, downloaded or held no link isn't read again after a relaunch, which would
            // show the Allow Paste alert for nothing.
            guard changeCount != clipboardCount, changeCount != UserDefaults.standard.integer(forKey: Self.copiedCountKey) else { return }
            // A detection that failed is tried again the next time Muskey comes to the front.
            guard let hasLink = await Self.clipboardHasLink() else { return }
            clipboardCount = changeCount
            count = changeCount
            guard hasLink, let read = board.hasURLs ? board.url?.absoluteString : board.string else { return settleClipboard(count) }
            text = read
        }
        guard let url = LinkFinder.find(in: text) else { return settleClipboard(count) }
        #if APPSTORE
            guard AudioLinks.isAudioFile(url) else { return settleClipboard(count) }
            let spotify = false
        #else
            let spotify = LinkFinder.isSpotify(url)
        #endif
        guard copiedLink?.url != url, dismissedLink != url else { return }
        // Nothing can read the link now, without a Mac or the iPhone's downloader: it is read after the next launch.
        guard spotify || model.mac?.current != nil || model.links != nil else { return }
        // The pill shows at once with the site and the kind that the link tells, while what it holds is read. The pill
        // shows on the songs face, which Muskey turns to as for a link from the Share sheet, unless a song plays or the
        // recording screen is up.
        withAnimation(.snappy(duration: 0.3)) { copiedLink = CopiedLink(url: url, details: nil) }
        if !model.player.isPlaying, !model.recordingScreen { model.face = .songs }
        // Shots of the pill while the link is read pass `--copied-link-reading`, which keeps it there.
        if testText != nil, ProcessInfo.processInfo.arguments.contains("--copied-link-reading") { return }
        do {
            #if APPSTORE
                let details = try await readDetails(url)
            #else
                let details = try await spotify ? readSpotify(url) : readDetails(url)
            #endif
            // The pill was dismissed meanwhile, or another copy replaced it.
            guard copiedLink?.url == url, copiedLink?.details == nil else { return }
            withAnimation(.snappy(duration: 0.3)) { copiedLink = CopiedLink(url: url, details: details) }
        } catch {
            downloadLog.notice("a copied link couldn't be read: \(error.localizedDescription, privacy: .public)")
            if copiedLink?.url == url, copiedLink?.details == nil { withAnimation(.snappy(duration: 0.3)) { copiedLink = nil } }
            // A link that the network or a Mac that went away kept from being read is read after the next launch.
            if !(error is URLError), !Self.macAway(error) { settleClipboard(count) }
        }
    }

    private static let copiedCountKey = "copiedLinkCount"

    /// The clipboard's copy is done with: it isn't read again, even after a relaunch. Test runs have no count.
    private func settleClipboard(_ count: Int?) {
        guard let count, count >= 0 else { return }
        UserDefaults.standard.set(count, forKey: Self.copiedCountKey)
    }

    /// Whether the clipboard holds a web link, without reading it, or nil when iOS couldn't tell.
    private static func clipboardHasLink() async -> Bool? {
        await withCheckedContinuation { continuation in
            UIPasteboard.general.detectPatterns(for: [.probableWebURL]) { result in
                continuation.resume(returning: (try? result.get()).map { $0.contains(.probableWebURL) })
            }
        }
    }

    /// The pill's tap: a song of the library plays and another song downloads, which plays only while nothing else
    /// plays. A list opens in Add a Link, where Sync from YouTube Playlist can be turned on before Add Album.
    func downloadCopied() {
        guard var copied = copiedLink else { return }
        // Nothing to do until the link was read.
        guard let details = copied.details else { return }
        // What the library has already plays or opens from there, and never downloads again.
        switch copiedInLibrary(copied) {
        case let .song(song):
            playFromLibrary(song)
            return dismissCopied()
        case let .album(album):
            Haptics.tap()
            dismissCopied()
            return reveal(album)
        case nil: break
        }
        guard let song = details.song else { return openCopied() }
        download(copied.target, names: .download(song, in: details), play: !model.player.isPlaying)
        copied.started = true
        copiedLink = copied
        dismissedLink = copied.url
        settleClipboard(clipboardCount)
    }

    /// The context menu's Show in Add a Link: the bar opens with the link, where its songs show.
    func openCopied() {
        guard let copied = copiedLink else { return }
        dismissCopied()
        openLinkBar()
        query = copied.url.absoluteString
    }

    /// A swipe on the pill: the same copy doesn't show again, and a song that downloads keeps downloading, under Add a
    /// Link. The swipe already moved the pill out of sight.
    func sweepCopied() {
        if let copied = copiedLink { dismissedLink = copied.url }
        settleClipboard(clipboardCount)
        copiedLink = nil
    }

    /// The song or the album of the library that a copied link holds, which the pill plays or opens instead of a
    /// download.
    enum CopiedMatch {
        case song(Song)
        case album(Album)
    }

    /// The last match of a copied link, found again whenever the library's songs change.
    @ObservationIgnored private var copiedMatched: (url: URL, songs: Int, match: CopiedMatch?)?

    /// What the library already has of a copied link: its song, by the page that the song was downloaded from or by its
    /// title and artist, or for a list, the album that was added from it or that holds its songs.
    func copiedInLibrary(_ copied: CopiedLink) -> CopiedMatch? {
        guard let details = copied.details else { return nil }
        let songs = library.generation
        if let copiedMatched, copiedMatched.url == copied.url, copiedMatched.songs == songs { return copiedMatched.match }
        var match: CopiedMatch?
        if let entry = details.song {
            match = library.matches(of: [entry])[entry.link].flatMap(playable).map(CopiedMatch.song)
        } else {
            match = libraryAlbum(of: copied.url, entries: details.entries ?? []).map(CopiedMatch.album)
        }
        copiedMatched = (copied.url, songs, match)
        return match
    }

    /// The album that was added from a list's link, or that holds nearly all the list's songs.
    private func libraryAlbum(of url: URL, entries: [MacWire.LinkDetails.Entry]) -> Album? {
        let albums = library.artists.flatMap(\.albums) + library.hiddenAlbums
        if let key = LinkKey.list(url.absoluteString) {
            let added = albums.map { album in (album, album.songs.count { LinkKey.list($0.albumSourceLink) == key }) }
            if let best = added.max(by: { $0.1 < $1.1 }), best.1 > 0 { return best.0 }
        }
        guard entries.count > 1 else { return nil }
        var counts: [String: Int] = [:]
        for song in library.matches(of: entries).values.compactMap(playable) { counts[library.albumID(of: song), default: 0] += 1 }
        guard let best = counts.max(by: { $0.value < $1.value }), Double(best.value) >= Double(entries.count) * 0.8 else { return nil }
        return library.album(id: best.key)
    }

    /// The pill's ✕, or its download once it ended: the same copy doesn't show again. The ✕ of a song that downloads
    /// stops it.
    func dismissCopied() {
        if let copied = copiedLink {
            dismissedLink = copied.url
            if link?.url == copied.target, link?.failed == false { stopLink() }
        }
        settleClipboard(clipboardCount)
        withAnimation(.snappy(duration: 0.3)) { copiedLink = nil }
    }

    // MARK: The Mac or the iPhone

    /// The Mac that reads and downloads links: the current one while it answers. Without yt-dlp on the iPhone, the
    /// current Mac is asked whether it answers or not, and its failure shows.
    private var linkMac: MacService? {
        #if APPSTORE
            return nil
        #else
            guard let mac = model.mac, let current = mac.current else { return nil }
            return model.macAnswers(current.id) || model.links == nil ? mac : nil
        #endif
    }

    /// Who downloads a pasted link now, for the link row: the Mac's name, or iPhone while no Mac answers.
    var linkDownloader: String? {
        if let mac = linkMac, let current = mac.current { return current.name }
        return model.links != nil ? "iPhone" : nil
    }

    /// A failure of the Mac after which the iPhone does the work: the Mac went away, or it has no yt-dlp.
    static func macAway(_ error: Error) -> Bool {
        if let failure = error as? MacLink.Failure {
            switch failure {
            case .unreachable, .noMac, .needsDownloader: return true
            case .refused, .noSyncedFolder, .noSyncMac, .notAMacSong, .gone, .mac: return false
            }
        }
        return false
    }

    /// Reads a link on the Mac while it answers, and with the iPhone's yt-dlp otherwise or once the Mac fails.
    private func readDetails(_ url: URL) async throws -> MacWire.LinkDetails {
        if let mac = linkMac {
            do {
                return try await mac.linkDetails(url)
            } catch where model.links != nil && Self.macAway(error) && !Task.isCancelled {}
        }
        guard let links = model.links else { throw MacLink.Failure.noMac }
        return try await links.details(of: url)
    }

    /// The reasons that the site gives for the songs of a list that can't be played, one group for each reason: asked
    /// by the Mac while it answers, and with the iPhone's yt-dlp otherwise or once the Mac fails. Every song that
    /// `details` counts as unavailable is in a group, and the songs that couldn't be asked about are in the group
    /// without a reason.
    func unavailableReasons(_ details: MacWire.LinkDetails) async -> [UnavailableGroup] {
        let total = details.songCounts.unavailable
        let links = details.unavailableLinks ?? []
        guard !links.isEmpty else { return UnavailableReasons.completed([], total: total) }
        if let mac = linkMac {
            do {
                return UnavailableReasons.completed(try await mac.linkReasons(links), total: total)
            } catch where model.links != nil && Self.macAway(error) && !Task.isCancelled {}
            catch {
                return UnavailableReasons.completed([], total: total)
            }
        }
        let groups = (try? await model.links?.reasons(of: links)) ?? []
        return UnavailableReasons.completed(groups, total: total)
    }

    /// Downloads a link's song on the Mac while it answers, and on the iPhone otherwise or once the Mac fails.
    private func fetch(_ url: URL, names: MacWire.LinkNames?, progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        if let mac = linkMac {
            do {
                return try await mac.download(link: url, names: names, progress: progress)
            } catch where model.links != nil && Self.macAway(error) && !Task.isCancelled {
                progress(0)
            }
        }
        guard let links = model.links else { throw MacLink.Failure.noMac }
        return try await links.download(link: url, names: names, progress: progress)
    }

    /// Whether a link's song can be downloaded now, by a Mac or by the iPhone.
    private var canDownload: Bool { model.links != nil || model.mac?.current != nil }

    #if !APPSTORE
    /// A Spotify link through Noiseblend, and through the Mac when Noiseblend can't be reached.
    private func readSpotify(_ url: URL) async throws -> MacWire.LinkDetails {
        do {
            return try await SpotifyReader.details(of: url)
        } catch SpotifyLinks.Failure.notFound {
            throw SpotifyLinks.Failure.notFound
        } catch {
            guard !Task.isCancelled, let mac = linkMac, mac.current != nil else { throw error }
            return try await mac.linkDetails(url)
        }
    }
    #endif

    /// The matches of the last link that was read, with what they were found from.
    @ObservationIgnored private var matched: (url: URL, songs: Int, added: Int, matches: [String: Song])?

    /// Songs of the library that are the same songs as the read link's songs, by the link of each song. They are found
    /// again whenever the library's songs change, so the songs that an add of the list brought play from the library
    /// instead of downloading again.
    private var linkMatches: [String: Song] {
        guard let linkRead, case let .ready(details) = linkRead.state else { return [:] }
        let url = linkRead.url
        let songs = library.generation
        let adding = addingAlbum?.url == url ? addingAlbum : nil
        let added = adding?.status?.added ?? 0
        if let matched, matched.url == url, matched.songs == songs, matched.added == added { return matched.matches }
        let entries = details.song.map { [$0] } ?? details.entries ?? []
        var matches = library.matches(of: entries)
        // The songs that an add of this list wrote, by their files, which also finds a song whose link names no artist.
        if let adding {
            for (index, entry) in entries.enumerated() where matches[entry.link] == nil {
                if let file = adding.track(for: entry, at: index)?.file, let song = song(atAlbumFile: file) { matches[entry.link] = song }
            }
        }
        matched = (url, songs, added, matches)
        return matches
    }

    /// The song of a file that an add wrote, by its path in the album's folder: the iPhone's copy, which the folder sync
    /// brought, or the current Mac's.
    private func song(atAlbumFile file: String) -> Song? {
        if let local = library.song(id: "local:" + file) { return local }
        let macID = model.mac?.current?.id
        return library.macSongs.first { song in
            guard song.macID == macID, let path = song.source.path else { return false }
            return path == file || path.hasSuffix("/" + file)
        }
    }

    /// The song of the library that a link's song plays as, instead of a download. A song of a Mac's folders counts
    /// while that Mac is the one in use.
    func librarySong(for entry: MacWire.LinkDetails.Entry) -> Song? {
        linkMatches[entry.link].flatMap(playable)
    }

    /// A song of the library that can play: any song of the iPhone, and a song of a Mac's folders while that Mac is the
    /// one in use.
    private func playable(_ song: Song) -> Song? {
        if case let .mac(macID, _) = song.source { return model.mac?.current?.id == macID ? song : nil }
        return song
    }

    /// A link's song that is in the library plays from there.
    func playFromLibrary(_ song: Song) {
        Haptics.tap()
        query = ""
        play(song, .single)
    }

    /// Whether a link's song can play: from the library, or downloaded by a Mac or by the iPhone.
    func canPlay(_ entry: MacWire.LinkDetails.Entry) -> Bool {
        librarySong(for: entry) != nil || canDownload
    }

    /// Retry beside a link that couldn't be read.
    func retryLink() {
        Haptics.tap()
        Task { await readLink(again: true) }
    }

    /// The ✕ beside a link that couldn't be read: the row downloads the link as it is.
    func dismissLinkFailure() {
        guard let url = linkInQuery else { return }
        linkRead = LinkRead(url: url, state: .plain)
    }

    /// Downloads a link's song on the Mac, or on the iPhone while no Mac answers, then plays it. A Spotify song comes
    /// with the names that Spotify gives it, which its file is tagged with.
    func download(_ url: URL, names: MacWire.LinkNames? = nil, play playAfter: Bool = true) {
        guard canDownload else { return }
        Haptics.tap()
        link = LinkJob(url: url, progress: 0, title: names?.title ?? linkTitle(url))
        linkTask = Task {
            do {
                let file = try await fetch(url, names: names) { progress in
                    Task { @MainActor [weak self] in
                        guard let self, self.link?.url == url, self.link?.failed == false else { return }
                        self.link?.progress = progress
                    }
                }
                // A stop that came while the song was written into the folder takes it back.
                if Task.isCancelled { return discardStopped(file) }
                let song = await importFile(file)
                link = nil
                // A copied link's download leaves the playing song and the search bar alone.
                guard playAfter else { return show(SongsToast(text: "Downloaded \(quotedName(song.title))")) }
                query = ""
                play(song, .single)
            } catch {
                // The ✕ stopped it, and the row went back to the link already.
                if Task.isCancelled { return }
                if SongsFailure.of(error) == .pairAgain { macFailure = .pairAgain }
                link = LinkJob(url: url, progress: nil, failed: true, title: link?.title)
            }
        }
    }

    /// The name of a link's song, from what the link holds, while the link was read.
    private func linkTitle(_ url: URL) -> String? {
        if let linkRead, linkRead.url == url, case let .ready(details) = linkRead.state, details.kind == .song { return details.title }
        if let copiedLink, copiedLink.url == url || copiedLink.target == url, let details = copiedLink.details, details.kind == .song { return details.title }
        return nil
    }

    /// The ✕ of a song that downloads: the download stops, and what it wrote goes.
    func stopLink() {
        guard link?.failed == false else { return }
        downloadLog.notice("the download of a pasted link was stopped, nothing kept")
        linkTask?.cancel()
        linkTask = nil
        link = nil
    }

    /// The ✕ of Play all while its first song downloads.
    func stopPlayAll() {
        guard playingAll?.failed == false else { return }
        downloadLog.notice("Play all was stopped while its first song downloaded, nothing kept")
        playAllTask?.cancel()
        playAllTask = nil
        playingAll = nil
    }

    /// A song that finished downloading after its ✕ was pressed.
    private func discardStopped(_ file: URL) {
        try? FileManager.default.removeItem(at: file)
        downloadLog.notice("a stopped download finished as it stopped, its file deleted")
        Task { await library.scanLocal() }
    }

    /// Play all of a pasted playlist or album: its first song downloads and plays, as soon as it arrives, and the songs
    /// after it fill the Queue. The Queue starts again with the list, as it does for an album of the library.
    func playAll(_ details: MacWire.LinkDetails, from list: URL) {
        let entries = (details.entries ?? []).filter(canPlay)
        guard let first = entries.first else { return }
        if let song = librarySong(for: first) {
            Haptics.tap()
            listTask?.cancel()
            query = ""
            library.queueIDs = []
            play(song, .single)
            let rest = Array(entries.dropFirst())
            guard !rest.isEmpty else { return }
            listTask = Task { await queueList(rest, of: details, after: song) }
            return
        }
        guard canDownload, let url = URL(string: first.link) else { return }
        Haptics.tap()
        listTask?.cancel()
        playingAll = LinkJob(url: list, progress: 0)
        playAllTask = Task {
            do {
                let file = try await fetch(url, names: .download(first, in: details)) { progress in
                    Task { @MainActor [weak self] in
                        guard let self, self.playingAll?.url == list, self.playingAll?.failed == false else { return }
                        self.playingAll?.progress = progress
                    }
                }
                if Task.isCancelled { return discardStopped(file) }
                let song = await importFile(file)
                playingAll = nil
                query = ""
                library.queueIDs = []
                play(song, .single)
                let rest = Array(entries.dropFirst())
                guard !rest.isEmpty else { return }
                listTask = Task { await queueList(rest, of: details, after: song) }
            } catch {
                if Task.isCancelled { return }
                if SongsFailure.of(error) == .pairAgain { macFailure = .pairAgain }
                playingAll = LinkJob(url: list, progress: nil, failed: true)
            }
        }
    }

    /// Add Album shows for a link to an album or a playlist of YouTube, YouTube Music or Spotify, while a Mac answers
    /// or the iPhone has yt-dlp. The iPhone adds the album to its Muskey folder, which the folder sync carries to the
    /// Mac.
    func canAddAlbum(_ url: URL) -> Bool {
        guard AlbumNames.kind(of: url.absoluteString) != nil else { return false }
        let macAnswers = model.mac?.current.map { model.macAnswers($0.id) } ?? false
        return macAnswers || model.links != nil
    }

    /// Add Album: the Mac downloads every song of the list into its synced folder, and the folder sync brings them
    /// over. Without a Mac that answers, the iPhone downloads them into its Muskey folder. Retry adds the songs that
    /// are still missing, and Resume goes on from where an add that stopped got to.
    /// `onIPhone` adds it on the iPhone also while a Mac answers, as Full Album does, since the Mac can't skip the
    /// songs that only the iPhone has.
    func addAlbum(_ details: MacWire.LinkDetails, from url: URL, onIPhone: Bool = false) {
        guard canAddAlbum(url), addingAlbum?.url != url || addingAlbum?.failed == true else { return }
        Haptics.tap()
        let previous = addingAlbum?.url == url ? addingAlbum : nil
        albumTasks[url]?.cancel()
        albumTasks[url] = Task { await runAlbum(details, from: url, previous: previous, onIPhone: onIPhone) }
    }

    /// The ✕ beside a failed or stopped add: it is forgotten, with the parts of songs that it kept.
    func dismissAlbum() {
        #if !APPSTORE
            if let adding = addingAlbum, adding.place.onIPhone { try? FileManager.default.removeItem(at: PhoneLinks.albumWork(for: adding.url)) }
        #endif
        addingAlbum = nil
    }

    /// The status of the add of `url`, while it is the one that runs.
    private func albumProgress(_ status: AlbumStatus, url: URL) {
        guard addingAlbum?.url == url, addingAlbum?.running == true else { return }
        addingAlbum?.status = status
        #if !APPSTORE
            albumBackgrounds[url]?.update(status)
        #endif
        // The choice goes once nothing is left to keep.
        // Keep or Delete, pressed before the Mac answered, is sent once it does.
        if let ending = albumEndings[url], addingAlbum?.place == .mac, !status.id.isEmpty { tellMac(url, id: status.id, ending: ending) }
    }

    /// Keep or Delete was pressed, and the add hasn't ended yet.
    func albumEnding(_ url: URL) -> Bool { albumEndings[url] != nil }

    /// Keep or Delete: the songs that download stop. Keep leaves the songs that finished in the album, and Delete
    /// deletes them. The Mac ends an add that it runs, and the iPhone ends its own once its task stops.
    func endAlbum(keep: Bool) {
        guard let adding = addingAlbum, adding.running, albumEndings[adding.url] == nil else { return }
        let url = adding.url
        let ending: AlbumEnd = keep && (adding.status?.added ?? 0) > 0 ? .kept : .deleted
        albumEndings[url] = ending
        downloadLog.notice("adding an album is stopping with \(ending == .kept ? "Keep" : "Delete", privacy: .public) on \(adding.place.onIPhone ? "the iPhone" : "the Mac", privacy: .public)")
        if adding.place.onIPhone {
            albumTasks[url]?.cancel()
        } else if let id = adding.status?.id, !id.isEmpty {
            tellMac(url, id: id, ending: ending)
        }
    }

    private func tellMac(_ url: URL, id: String, ending: AlbumEnd) {
        guard !albumEndsSent.contains(url), let mac = linkMac else { return }
        albumEndsSent.insert(url)
        Task {
            do {
                try await mac.endAlbum(id, keep: ending == .kept)
            } catch {
                // The ✕ shows again, so it can be pressed again.
                downloadLog.error("the Mac couldn't end an album: \(error.localizedDescription, privacy: .public)")
                albumEndsSent.remove(url)
                albumEndings[url] = nil
            }
        }
    }

    /// Keep or Delete ended the add. The Mac ended an add that it ran, so its status says what it kept. The iPhone ends
    /// its own here: Keep leaves the songs that were written into the Muskey folder, Delete deletes them, and both
    /// delete the parts of the songs that didn't finish. Delete forgets the add, so the link shows Add Album again.
    private func ended(_ url: URL, status: AlbumStatus, ending: AlbumEnd) {
        albumEndsSent.remove(url)
        var status = status
        if addingAlbum?.place.onIPhone == true {
            let written = (status.tracks ?? []).indices.filter { status.tracks?[$0].state == .done }
            var deleted = 0
            if ending == .deleted {
                for index in written {
                    guard let file = status.tracks?[index].file else { continue }
                    if (try? FileManager.default.removeItem(at: Library.folder.appending(path: file))) != nil { deleted += 1 }
                }
                if let folder = status.folder {
                    let album = Library.folder.appending(path: folder)
                    if Self.removeIfEmpty(album) { _ = Self.removeIfEmpty(album.deletingLastPathComponent()) }
                }
                status.delete()
            } else {
                status.keep(written: Set(written))
            }
            #if !APPSTORE
                try? FileManager.default.removeItem(at: PhoneLinks.albumWork(for: url))
            #endif
            downloadLog.notice("adding an album on the iPhone was stopped: kept \(ending == .kept ? written.count : 0) songs, deleted \(deleted) songs and the parts of the others")
            Task { await library.scanLocal() }
        }
        if status.ended == .deleted {
            addingAlbum = nil
            return
        }
        addingAlbum?.status = status
        addingAlbum?.failed = false
    }

    /// Removes a folder that holds nothing but Finder's `.DS_Store`, inside the Muskey folder only.
    private static func removeIfEmpty(_ folder: URL) -> Bool {
        guard folder.standardizedFileURL.path.hasPrefix(Library.folder.standardizedFileURL.path + "/"),
              let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path), names.allSatisfy({ $0 == ".DS_Store" })
        else { return false }
        return (try? FileManager.default.removeItem(at: folder)) != nil
    }

    private func runAlbum(_ details: MacWire.LinkDetails, from url: URL, previous: AlbumAdding?, onIPhone: Bool) async {
        let progress: @Sendable (AlbumStatus) -> Void = { status in
            Task { @MainActor [weak self] in self?.albumProgress(status, url: url) }
        }
        // The songs that an earlier add got to show at once, until the new add reports. Its id is left empty, which
        // tells it apart from a status that the Mac sent.
        var shown = previous?.status
        shown?.id = ""
        shown?.done = false
        shown?.stopped = nil
        shown?.error = nil
        var status: AlbumStatus?
        // An album that the iPhone started adding goes on on the iPhone, where its songs and their parts are.
        if !onIPhone, let mac = linkMac, previous?.place.onIPhone != true {
            addingAlbum = AlbumAdding(url: url, status: shown, mac: mac.current?.name, details: details, place: .mac)
            do {
                status = try await mac.addAlbum(link: url, progress: progress)
            } catch {
                // The iPhone adds the album when the Mac went away before it took it. Once the Mac took it, the Mac
                // goes on adding it, and Resume asks the Mac again.
                let taken = addingAlbum?.url == url && addingAlbum?.status?.id.isEmpty == false
                if taken || Task.isCancelled || model.links == nil || !Self.macAway(error) { return endAlbum(url, failure: error) }
            }
        }
        #if APPSTORE
            if status == nil { return endAlbum(url, failure: MacLink.Failure.noMac) }
        #else
        if status == nil {
            guard let links = model.links else { return endAlbum(url, failure: MacLink.Failure.noMac) }
            let background = AlbumBackground.start(album: AlbumNames.albumTitle(details.title)) { [weak self] in self?.albumTasks[url]?.cancel() }
            albumBackgrounds[url] = background
            let resumes = previous?.place.onIPhone == true
            addingAlbum = AlbumAdding(url: url, status: resumes ? shown : nil, details: details, place: background == nil ? .iPhoneOpen : .iPhoneBackground)
            let known = library.allSongs.map { song -> (title: String, artist: String?, file: URL?) in
                guard case let .local(path) = song.source else { return (song.title, song.artist, nil) }
                return (song.title, song.artist, Library.folder.appending(path: path))
            }
            do {
                status = try await links.addAlbum(details, link: url, known: known, previous: resumes ? previous?.status : nil, progress: progress)
            } catch {
                background?.end(success: false)
                albumBackgrounds[url] = nil
                return endAlbum(url, failure: error)
            }
            background?.end(success: status?.error == nil)
            albumBackgrounds[url] = nil
            // The folder sync carries the album to the Mac, except an album that Delete takes back.
            if (status?.added ?? 0) > 0, model.mac?.current != nil, albumEndings[url] != .deleted { try? await model.mac?.sync() }
        }
        #endif
        guard let status else { return }
        endAlbum(url, status: status)
    }

    /// The add couldn't go on. One that had started stops where it got to, with Resume; one that hadn't fails, with
    /// Retry.
    private func endAlbum(_ url: URL, failure error: Error) {
        if SongsFailure.of(error) == .pairAgain { macFailure = .pairAgain }
        guard addingAlbum?.url == url else { return }
        // An add of the iPhone that Keep or Delete stopped.
        if let ending = albumEndings.removeValue(forKey: url), addingAlbum?.place.onIPhone == true, let status = addingAlbum?.status {
            return ended(url, status: status, ending: ending)
        }
        if addingAlbum?.status?.total ?? 0 > 0 {
            addingAlbum?.status?.stop()
            addingAlbum?.status?.error = "Stopped"
        }
        addingAlbum?.failed = true
    }

    private func endAlbum(_ url: URL, status: AlbumStatus) {
        guard addingAlbum?.url == url else { return }
        let ending = albumEndings.removeValue(forKey: url)
        // Keep or Delete, from this iPhone or from the Mac. A Mac that finished the album before it was told to end it
        // ended it as usual.
        if let how = addingAlbum?.place.onIPhone == true ? ending : status.ended { return ended(url, status: status, ending: how) }
        addingAlbum?.status = status
        addingAlbum?.failed = status.error != nil
        guard status.error == nil, status.synced else { return }
        if syncOnAdd.contains(url) { turnOnSync(url, status: status) }
        Task { await showAdded(url, status: status) }
    }

    /// Turns to the albums once the added album is in the library, with it in front. Its songs come with the folder
    /// sync or with the Mac's list of songs, a moment after the add ends. A person who went on to something else
    /// meanwhile is left there.
    private func showAdded(_ url: URL, status: AlbumStatus) async {
        if addingAlbum?.place == .mac { await loadMacSongs() }
        var album: Album?
        for _ in 0 ..< 40 {
            album = addedAlbum(status)
            guard album == nil, !Task.isCancelled else { break }
            try? await Task.sleep(for: .milliseconds(500))
        }
        guard let album, linkInQuery == url || query.isEmpty, path.isEmpty, !showSettings, !showPairing, !showSetup else { return }
        reveal(album)
    }

    /// The album of the library that holds most of the added songs: by the files that the add wrote, by its folder,
    /// or by the songs of the list, when the library had every one of them.
    private func addedAlbum(_ status: AlbumStatus) -> Album? {
        var counts: [String: Int] = [:]
        for file in (status.tracks ?? []).compactMap(\.file) {
            if let song = song(atAlbumFile: file) { counts[library.albumID(of: song), default: 0] += 1 }
        }
        if counts.isEmpty, let folder = status.folder {
            for song in library.allSongs where song.source.path.map({ $0.hasPrefix(folder + "/") || $0.contains("/" + folder + "/") }) == true {
                counts[library.albumID(of: song), default: 0] += 1
            }
        }
        if counts.isEmpty, let entries = addingAlbum?.details?.entries {
            for song in library.matches(of: entries).values { counts[library.albumID(of: song), default: 0] += 1 }
        }
        guard let id = counts.max(by: { $0.value < $1.value })?.key else { return nil }
        return library.album(id: id)
    }

    /// Brings an album into view on the songs face, as the Album view setting shows the albums: first in a Smart or
    /// Random order, in front of the vinyl cabinet, and open under its row in the grid, which scrolls to it.
    func reveal(_ album: Album, song: Song? = nil) {
        query = ""
        searching = false
        path = []
        controlsOpen = false
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        if model.settings.songsAlbums.draws {
            // The draw is made first when none was, so the album goes in front of the albums of that draw.
            _ = orderedAlbums()
            drawnAlbums.removeAll { $0 == album.id }
            drawnAlbums.insert(album.id, at: 0)
            draws += 1
        }
        if padColumns {
            padSidebar = nil
            padAlbumID = album.id
            padPickedAt = Date()
        } else if !showsCabinet {
            expandedAlbumID = album.id
        }
        revealAlbumID = album.id
        revealSongID = nil
        guard let song else { return }
        Task { @MainActor in
            // The sleeve comes to the front, and then its songs open over the vinyl cabinet.
            if showsCabinet, !padColumns {
                try? await Task.sleep(for: .milliseconds(600))
                expandedAlbumID = album.id
            }
            revealSongID = song.id
            try? await Task.sleep(for: .seconds(2.5))
            if revealSongID == song.id { withAnimation(.easeOut(duration: 0.5)) { revealSongID = nil } }
        }
    }

    /// After a launch: an add that the Mac still runs is followed again, and one that the iPhone ran stopped when
    /// Muskey quit, so Resume goes on from where it got to.
    func restoreAlbum() {
        guard addingAlbum == nil, var kept = AlbumAddStore.load() else { return }
        guard kept.running else {
            addingAlbum = kept
            return
        }
        if kept.place == .mac, let mac = model.mac, mac.current?.name == kept.mac, let started = kept.status, !started.id.isEmpty {
            addingAlbum = kept
            let url = kept.url
            albumTasks[url] = Task {
                let progress: @Sendable (AlbumStatus) -> Void = { status in
                    Task { @MainActor [weak self] in self?.albumProgress(status, url: url) }
                }
                do {
                    endAlbum(url, status: try await mac.watchAlbum(started, progress: progress))
                } catch {
                    endAlbum(url, failure: error)
                }
            }
            return
        }
        if kept.status?.total ?? 0 > 0 {
            kept.status?.stop()
            kept.status?.error = "Stopped"
        }
        kept.failed = true
        addingAlbum = kept
    }

    /// Writes the add into its file: at once when a song's state changes, and every few seconds for its percent. An
    /// add that was added is forgotten.
    private func keepAlbum(_ old: AlbumAdding?) {
        guard let adding = addingAlbum, !adding.added else {
            albumKept = .distantPast
            return AlbumAddStore.save(nil)
        }
        let states = { (adding: AlbumAdding?) in adding?.status?.tracks?.map(\.state) }
        let changed = old?.url != adding.url || old?.failed != adding.failed || states(old) != states(adding) || old?.status?.id != adding.status?.id
        guard changed || Date().timeIntervalSince(albumKept) > 3 else { return }
        albumKept = Date()
        AlbumAddStore.save(adding)
    }

    /// The songs face's pill: the add's link back in the search bar, where its songs and Stop show.
    func showAlbumAdd() {
        guard let adding = addingAlbum else { return }
        controlsOpen = false
        path = []
        linkMode = false
        query = adding.url.absoluteString
        if searchesInSidebar { padSidebar = .activity } else { searching = true }
    }

    /// A failed or stopped add whose link isn't in the search bar, which the glass button and Search mark with a red
    /// dot. Search brings its link back, with the add's control.
    var albumReminder: AlbumAdding? {
        guard let adding = addingAlbum, adding.failed, linkInQuery != adding.url else { return nil }
        return adding
    }

    // MARK: Synced playlist albums

    /// The link row's Sync from YouTube Playlist: on for an album that syncs, and for one that will once Add Album added it.
    func linkSyncs(_ url: URL) -> Bool {
        syncOnAdd.contains(url) || PlaylistSyncs.shared.playlist(link: url.absoluteString) != nil
    }

    /// The link row's Sync from YouTube Playlist: sync turns on for the album once it is added, or at once after it was. An album
    /// that an earlier add made of the playlist, also before Muskey last quit, syncs at once as from its More menu.
    func setLinkSync(_ url: URL, on: Bool) {
        Haptics.tick()
        if on {
            if let adding = addingAlbum, adding.url == url, adding.added, let status = adding.status {
                turnOnSync(url, status: status)
                return
            }
            // The toggle stays on while the album's tags are read, and also when the add is still running.
            syncOnAdd.insert(url)
            if addingAlbum?.url != url, let album = addedAlbum(of: url) { PlaylistSyncs.shared.turnOn(album) }
        } else {
            syncOnAdd.remove(url)
            if let entry = PlaylistSyncs.shared.playlist(link: url.absoluteString) { PlaylistSyncs.shared.turnOff(entry.link) }
        }
    }

    /// The album that an earlier Add Album made of a playlist link: the one whose songs keep that playlist as their
    /// album's link.
    private func addedAlbum(of url: URL) -> Album? {
        guard let id = PlaylistFeed.playlistID(of: url.absoluteString) else { return nil }
        return library.artists.lazy.flatMap(\.albums).first { $0.playlistLink.flatMap(PlaylistFeed.playlistID(of:)) == id }
    }

    /// Sync turns on for an album that Add Album added from a playlist, under the names and in the folder that the add
    /// gave it.
    private func turnOnSync(_ url: URL, status: AlbumStatus) {
        syncOnAdd.remove(url)
        guard status.synced, let folder = status.folder, let album = status.title else { return }
        PlaylistSyncs.shared.turnOn(link: url.absoluteString, album: album, artist: status.artist ?? "", folder: folder)
    }

    /// Sync from YouTube Playlist in an album's More menu.
    func setPlaylistSync(_ album: Album, on: Bool) {
        Haptics.tick()
        let syncs = PlaylistSyncs.shared
        if on {
            syncs.turnOn(album)
        } else if let entry = syncs.playlist(for: album) {
            syncs.turnOff(entry.link)
        }
    }

    /// The Sync button beside an album's artist, and its Retry. A pill says how the sync went.
    func syncPlaylist(_ album: Album) {
        guard let entry = PlaylistSyncs.shared.playlist(for: album), PlaylistSyncs.shared.activity[entry.link] == nil else { return }
        Haptics.tap()
        Task {
            guard let text = await PlaylistSyncs.shared.syncNow(entry.link) else { return }
            show(SongsToast(text: text))
        }
    }

    /// Songs that are downloaded ahead of the one that plays. Each one takes seconds to a minute, and a whole playlist
    /// downloaded at once would fill the iPhone with songs that may never be played.
    static let listAhead = 2

    /// Downloads the songs of a list one by one, while fewer than `listAhead` of them wait in the Queue, and adds each
    /// one to the end of the Queue. It stops once the list is left: another song plays and the Queue holds none of the
    /// list's songs, as after Clear or a tap on an album. A song that can't be downloaded is skipped, and three in a
    /// row stop it, since the Mac or the network is then likely gone. A song that is in the library joins the Queue
    /// from there.
    private func queueList(_ entries: [MacWire.LinkDetails.Entry], of details: MacWire.LinkDetails, after first: Song) async {
        var ids: Set<String> = [first.id]
        var pending = entries[...]
        var failures = 0
        // The first song starts playing a moment after the tap.
        for _ in 0 ..< 50 where model.player.song?.id != first.id {
            try? await Task.sleep(for: .milliseconds(200))
        }
        while let entry = pending.first, !Task.isCancelled, failures < 3 {
            let playing = model.player.song?.id
            let waiting = library.queueIDs.filter { ids.contains($0) && $0 != playing }.count
            guard ids.contains(playing ?? "") || waiting > 0 else { break }
            if let song = librarySong(for: entry) {
                pending = pending.dropFirst()
                ids.insert(song.id)
                library.enqueue([song])
                continue
            }
            if waiting >= Self.listAhead {
                try? await Task.sleep(for: .seconds(2))
                continue
            }
            pending = pending.dropFirst()
            guard canDownload, let url = URL(string: entry.link) else { continue }
            do {
                let file = try await fetch(url, names: .download(entry, in: details)) { _ in }
                guard !Task.isCancelled else { return }
                let song = await importFile(file)
                ids.insert(song.id)
                library.enqueue([song])
                failures = 0
            } catch {
                failures += 1
            }
        }
    }

    /// Puts a file into the Muskey folder (if it isn't there already) and into the list of iPhone songs.
    func importFile(_ file: URL) async -> Song {
        await library.importFile(file)
    }

    // MARK: The Mac

    /// Name of a paired Mac, for the folder rows.
    func macName(_ id: String?) -> String? {
        _ = version
        return model.mac?.macs.first { $0.id == id }?.name
    }

    func select(_ mac: MacInfo) {
        guard model.mac?.current?.id != mac.id else { return }
        Haptics.tick()
        macFailure = nil
        model.mac?.current = mac
        // The songs of the Mac that was picked replace the other's, or none while it doesn't answer.
        library.macSongs = []
        nowPlaying = nil
        version += 1
    }

    /// Reads the current Mac's songs, after launch and whenever another Mac is picked.
    func loadMacSongs() async {
        guard let mac = model.mac, let current = mac.current else { return }
        do {
            library.macSongs = try await mac.songs()
            // The songs of the last answer come back while the Mac doesn't answer, so only a Mac that answered
            // clears Pair again.
            if mac.status(of: current) == .connected { macFailure = nil }
            // The shelves and the hidden albums that another device changed meanwhile.
            await model.syncShelves()
        } catch {
            if SongsFailure.of(error) == .pairAgain { macFailure = .pairAgain }
        }
        version += 1
    }

    /// The reminder behind the gear's red dot: Pair again after a refused key, or Not reachable while the Mac doesn't answer.
    var macReminder: SongsFailure? {
        _ = version
        guard let mac = model.mac, let current = mac.current else { return nil }
        if let macFailure { return macFailure }
        guard dismissedUnreachable != current.id else { return nil }
        switch mac.status(of: current) {
        case .unreachable: return .notReachable
        case .refused: return .pairAgain
        case .connected, .connecting: return nil
        }
    }

    /// Retry beside Not reachable: asks the Mac whether it answers now, then for its songs.
    func retryMac() {
        Haptics.tap()
        dismissedUnreachable = nil
        Task {
            if let mac = model.mac, let current = mac.current { _ = await mac.check(current) }
            await loadMacSongs()
        }
    }

    func dismissMacFailure() {
        if macFailure != nil {
            macFailure = nil
        } else {
            dismissedUnreachable = model.mac?.current?.id
        }
    }

    /// Asks the Mac what it plays from another app, every few seconds while the songs face is up. Nothing is asked while
    /// the app is in the background, where a song can keep it running for hours.
    func watchNowPlaying() async {
        guard let mac = model.mac else { return }
        while !Task.isCancelled, model.face == .songs {
            if UIApplication.shared.applicationState != .background {
                nowPlaying = mac.current == nil ? nil : await mac.nowPlaying()
            }
            try? await Task.sleep(for: .seconds(5), tolerance: .seconds(1))
        }
    }
}
