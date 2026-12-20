import SwiftUI

/// One long operation for the songs face's pill: something that takes minutes, on this iPhone or on a paired Mac, and
/// that is otherwise shown only on the screen where it started (the player, the search results, an album's page, the
/// recording screen or Settings). Work that runs by itself on the song that plays, like its live stems or the timing of
/// its lyrics, is left out, since it starts again with every song.
struct SongsWork: Identifiable, Equatable {
    enum Kind: Hashable {
        /// Run More Accurate Stem Separation on a Mac.
        case separation
        /// Add Album of a pasted link, on the iPhone or a Mac.
        case album
        /// The song of a pasted or copied link, which only the downloads under Add a Link list: it takes seconds.
        case song
        /// New songs of a synced YouTube playlist, by its link.
        case playlist(String)
        /// The synced folder copied to or from the Mac, while the sync is large.
        case sync
        /// Analyze, over every list that it was asked for.
        case analyze
        case model(ModelKind)
        /// Transcribe in the player, by song id.
        case notes(String)
        /// Detecting instruments after a recording stopped.
        case instruments
    }

    /// The button at the end of the row.
    enum Control: Equatable {
        case none
        case stop
        /// The library sync's Pause, which holds the syncs until Resume.
        case pause
        /// The album add's Stop, a menu with Keep and Delete.
        case albumStop(finished: Int)
        case resume
        case retry
    }

    let kind: Kind
    var id: Kind { kind }
    /// The song, album or model that the work is about.
    var title: String
    /// The step and how far it got: `Adding on Studio · 3 of 12`.
    var line: String
    /// From 0 to 1, nil while the part done isn't known.
    var progress: Double?
    var failed = false
    var paused = false
    var control: Control = .none
    /// The song whose record stands for the work, else `symbol` on a disc.
    var song: Song?
    /// The cover of the pasted list that an album add downloads, shown as a disc.
    var cover: URL?
    var symbol = "ellipsis"
    /// The ✕ in the row's menu: the failure goes away.
    var dismissable = false

    /// What a swipe on the pill hides: the work while it runs, or its failure. A failure of work that was swept away
    /// while it ran shows again, and so does the next run once this one ended.
    struct Swept: Hashable {
        let kind: Kind
        let failed: Bool
        /// A paused sync that was swept away doesn't hide the sync once it runs again.
        var paused = false
    }

    var swept: Swept { Swept(kind: kind, failed: failed, paused: paused) }

    /// The work in the songs face's pill: all of it, less what a swipe hid.
    @MainActor static func pill(_ model: AppModel, _ state: SongsState) -> [SongsWork] {
        collect(model, state).filter { !state.sweptWork.contains($0.swept) }
    }

    /// Failures first, since they wait for a person, then the work in the order of `Kind`.
    @MainActor static func collect(_ model: AppModel, _ state: SongsState) -> [SongsWork] {
        var items: [SongsWork] = []
        if let separation = separation(model) { items.append(separation) }
        if let album = album(state) { items.append(album) }
        items += playlists(model)
        if let sync = sync() { items.append(sync) }
        if let analyze = analyze(model) { items.append(analyze) }
        items += models(model)
        items += notes(model)
        if let instruments = instruments(model) { items.append(instruments) }
        return items.filter(\.failed) + items.filter { !$0.failed }
    }

    /// The downloads under Add a Link: the song of a link, an album that is being added and the new songs of synced
    /// playlists, failures first.
    @MainActor static func downloads(_ model: AppModel, _ state: SongsState) -> [SongsWork] {
        var items: [SongsWork] = []
        if let song = song(state) { items.append(song) }
        if let album = album(state) { items.append(album) }
        items += playlists(model)
        return items.filter(\.failed) + items.filter { !$0.failed }
    }

    /// The sections of the Activity tab in the iPad's sidebar, in this order.
    enum ActivityGroup: String, CaseIterable, Identifiable {
        case downloads = "Downloads"
        case analyze = "Analyze"
        case separation = "Instrument separation"
        case playlists = "Playlist sync"
        case sync = "Library sync"
        case notes = "Transcribe"
        var id: Self { self }
    }

    var group: ActivityGroup {
        switch kind {
        case .song, .album, .model: .downloads
        case .analyze: .analyze
        case .separation, .instruments: .separation
        case .playlist: .playlists
        case .sync: .sync
        case .notes: .notes
        }
    }

    /// Every long operation, for the Activity tab of the iPad's sidebar: the pill's work, also what a swipe took off the
    /// pill, and the song of a link, which only the downloads under Add a Link list otherwise.
    @MainActor static func activity(_ model: AppModel, _ state: SongsState) -> [SongsWork] {
        (song(state).map { [$0] } ?? []) + collect(model, state)
    }

    /// The Activity tab's work under the name of its kind, failures first in each section.
    @MainActor static func activityGroups(_ model: AppModel, _ state: SongsState) -> [(group: ActivityGroup, items: [SongsWork])] {
        let items = activity(model, state)
        return ActivityGroup.allCases.compactMap { group in
            let matching = items.filter { $0.group == group }
            return matching.isEmpty ? nil : (group, matching.filter(\.failed) + matching.filter { !$0.failed })
        }
    }

    // MARK: Sources

    @MainActor private static func song(_ state: SongsState) -> SongsWork? {
        guard let link = state.link else { return nil }
        let title = link.title ?? link.url.host() ?? "Song"
        var work = SongsWork(kind: .song, title: title, line: "", progress: link.progress, symbol: SongsFloatingControls.linkSymbol)
        if link.failed {
            (work.line, work.control, work.failed, work.dismissable) = ("Download failed", .retry, true, true)
        } else {
            work.line = link.progress.map { "Downloading · \(Self.percent($0))" } ?? "Downloading"
            work.control = .stop
        }
        return work
    }

    @MainActor private static func separation(_ model: AppModel) -> SongsWork? {
        let accurate = model.accurate
        guard let request = accurate.request, let phase = accurate.phase else { return nil }
        if case .busy = phase { return nil }
        let mac = accurate.requestMac?.name ?? "the Mac"
        let percent = Self.percent(phase.progress)
        var work = SongsWork(kind: .separation, title: request.title, line: "", progress: phase.progress, song: accurate.requestSong)
        switch phase {
        case .sending: (work.line, work.control) = ("Sending to \(mac) · \(percent)", .stop)
        case .model: (work.line, work.control) = ("Downloading the model on \(mac) · \(percent)", .stop)
        case let .separating(_, seconds?): (work.line, work.control) = ("Separating on \(mac) · \(AccurateTime.words(seconds)) left", .stop)
        case .separating: (work.line, work.control) = ("Separating on \(mac) · \(percent)", .stop)
        case .waiting: (work.line, work.control) = ("Waiting on \(mac) · \(percent)", .stop)
        case .paused: (work.line, work.control, work.paused) = ("Separation paused at \(percent)", .resume, true)
        case .downloading: (work.line, work.control) = ("Downloading \(AccurateStems.instruments) instruments · \(percent)", .stop)
        case .failed: (work.line, work.control, work.failed, work.dismissable) = ("Separation failed", .retry, true, true)
        case .busy: return nil
        }
        if accurate.unreachable, !work.failed {
            work.line = "\(mac) not reachable"
            work.control = .none
        }
        return work
    }

    @MainActor private static func album(_ state: SongsState) -> SongsWork? {
        guard let adding = state.addingAlbum, !adding.added else { return nil }
        let title = adding.status?.title ?? adding.details?.title ?? adding.url.host() ?? "Album"
        var work = SongsWork(kind: .album, title: title, line: "", progress: adding.status?.progress,
                             cover: adding.details?.cover.flatMap(URL.init(string:)), symbol: "square.stack")
        if adding.failed {
            work.line = adding.failure
            work.failed = !adding.stopped
            work.paused = adding.stopped
            work.control = adding.details == nil ? .none : adding.stopped ? .resume : .retry
            work.dismissable = true
        } else if state.albumEnding(adding.url) {
            work.line = "Stopping"
        } else {
            let place = adding.place == .mac ? "Adding on \(adding.mac ?? "the Mac")" : "Adding on this iPhone"
            work.line = adding.count.map { "\(place) · \($0)" } ?? place
            work.control = .albumStop(finished: adding.status?.added ?? 0)
        }
        return work
    }

    @MainActor private static func playlists(_ model: AppModel) -> [SongsWork] {
        let syncs = PlaylistSyncs.shared
        let albums = model.library.artists.flatMap(\.albums)
        return syncs.store.playlists.compactMap { entry in
            let link = entry.link
            var work = SongsWork(kind: .playlist(link), title: entry.album, line: "", symbol: playlistSyncSymbol)
            switch syncs.activity[link] {
            case let .adding(completed, total)?:
                work.line = "Downloading new songs · \(completed) of \(total)"
                work.progress = total > 0 ? Double(completed) / Double(total) : nil
            case .checking?:
                // A check reads the playlist in seconds, and only the songs that it finds take long.
                return nil
            case nil:
                guard let failure = syncs.failure(link) else { return nil }
                work.line = failure
                work.failed = true
                work.dismissable = true
                work.control = albums.contains { syncs.playlist(for: $0)?.link == link } ? .retry : .none
            }
            return work
        }
    }

    /// The folder sync shows once it is large (the first sync with a Mac, many files or a long run), and after a large or
    /// manual sync failed. The small syncs that run every few minutes stay out of sight.
    @MainActor private static func sync() -> SongsWork? {
        let activity = SyncActivity.shared
        if let run = activity.run {
            guard run.large else { return nil }
            let line = run.total > 0 ? "\(run.mac) · \(syncFiles(run)) files" : "\(run.mac) · Comparing folders"
            return SongsWork(kind: .sync, title: syncTitle, line: line, progress: syncProgress(run), control: .pause, symbol: syncSymbol)
        }
        if let run = activity.paused {
            let line = run.total > 0 ? "Paused · \(syncFiles(run)) files" : "Paused"
            return SongsWork(kind: .sync, title: syncTitle, line: line, progress: syncProgress(run), paused: true, control: .resume,
                             symbol: syncSymbol)
        }
        guard let failure = activity.failure else { return nil }
        return SongsWork(kind: .sync, title: syncTitle, line: failure, failed: true, control: .retry, symbol: syncSymbol, dismissable: true)
    }

    static let syncTitle = "Syncing library"
    static let syncSymbol = "arrow.triangle.2.circlepath"

    /// `120 of 480`, the files of the sync's plan that are done.
    static func syncFiles(_ run: SyncActivity.Run) -> String {
        "\(spacedCount(run.done)) of \(spacedCount(run.total))"
    }

    /// The part of the sync that is done, by bytes when they are known. Nil while the folders are compared.
    static func syncProgress(_ run: SyncActivity.Run) -> Double? {
        guard run.total > 0 else { return nil }
        return run.bytesTotal > 0 ? Double(run.bytesDone) / Double(run.bytesTotal) : Double(run.done) / Double(run.total)
    }

    @MainActor private static func analyze(_ model: AppModel) -> SongsWork? {
        let keys = model.keys
        guard let progress = keys.batchProgress, progress.total > 0 else { return nil }
        let songs = keys.batch.count
        return SongsWork(kind: .analyze, title: keys.batchAlbum ?? (songs == 1 ? "1 song" : "\(spacedCount(songs)) songs"),
                         line: "Analyzing keys · \(progress.done) of \(progress.total)",
                         progress: Double(progress.done) / Double(progress.total), control: .stop, symbol: "pianokeys")
    }

    @MainActor private static func models(_ model: AppModel) -> [SongsWork] {
        guard let store = model.models else { return [] }
        return ModelKind.allCases.compactMap { kind in
            guard let progress = store.downloading[kind] else { return nil }
            let total = Double(kind.size) / 1_000_000
            return SongsWork(kind: .model(kind), title: "\(kind.name) model",
                             line: "Downloading · \(Int((progress * total).rounded())) of \(Int(total.rounded())) MB",
                             progress: progress, control: .stop, symbol: "arrow.down")
        }
    }

    @MainActor private static func notes(_ model: AppModel) -> [SongsWork] {
        model.background.jobs.filter { $0.kind == .notes }.map { job in
            SongsWork(kind: .notes(job.key), title: job.song, line: "\(job.step) · \(percent(job.progress))", progress: job.progress,
                      song: model.library.song(id: job.key))
        }
    }

    @MainActor private static func instruments(_ model: AppModel) -> SongsWork? {
        guard let studio = model.studio, case let .listening(fraction) = studio.instrumentListening else { return nil }
        return SongsWork(kind: .instruments, title: studio.name, line: "Detecting instruments · \(percent(fraction))",
                         progress: fraction, symbol: "waveform")
    }

    static func percent(_ progress: Double) -> String { "\(Int((min(1, max(0, progress)) * 100).rounded(.down)))%" }
}
