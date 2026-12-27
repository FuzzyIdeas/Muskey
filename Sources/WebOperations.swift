import Foundation
import os

private let log = Logger(subsystem: LOG_SUBSYSTEM, category: "WebRemote")

/// `GET /api/work`: the long operations of this Mac, for the card on the web remote's home view, like the list behind
/// the pill on the iPhone's songs face. Each one shows whoever started it: the Mac's HUD, the web remote or an iPhone.
/// The page asks every 4 seconds while something runs and every 30 seconds otherwise, so the answer is read from what
/// the app keeps in memory already, without touching the disk.
///
/// The accurate separation comes as `/api/accurate` gives its job, since the page draws it with the state that it keeps
/// for the song that plays (a Retry of its own run, a Stop that an older answer still shows as running). The other
/// operations come as rows with their words: Add Album, the new songs of Sync from YouTube Playlist, Save Song and
/// the model downloads. Short work (a song of the link hotkey, a link that opens) is left out.
@MainActor enum WebOperations {
    struct Answer: Encodable {
        let accurate: WebRemote.WebAccurate.Job?
        let items: [Item]
    }

    struct Item: Encodable, Equatable {
        /// `album`, `playlist`, `save`, `analyze` or `model`.
        let kind: String
        /// The same while the operation lasts: `album:<job>` for an add and the songs of a playlist, `save`, and
        /// `model:<name>`. `POST /api/work` names it.
        let id: String
        let title: String
        let line: String
        /// From 0 to 1, nil while the part done isn't known.
        var progress: Double?
        /// `running` or `failed`.
        var state = "running"
        /// The buttons of the row, in order: `stop`, or `keep` and `delete` behind a Stop menu, or `retry` and `dismiss`.
        var actions: [String] = []
        /// The songs that finished, which Keep keeps.
        var finished: Int?
        /// The glyph inside the ring, one of the symbols that `/api/symbol` draws.
        let symbol: String
    }

    static func answer() -> Answer {
        let items = albums() + [save(), analyze()].compactMap(\.self) + models()
        // Failures first, since they wait for a person, as on the iPhone.
        return Answer(accurate: WebRemote.accurateStatus().job, items: items.filter { $0.state == "failed" } + items.filter { $0.state != "failed" })
    }

    // MARK: Sources

    /// Add Album and the new songs of a synced playlist, from the rows of the library's Downloads view, which has every
    /// add that runs or failed, also the quiet ones of an iPhone.
    private static func albums() -> [Item] {
        ActiveDownloads.shared.albums.compactMap { album -> Item? in
            let sync = AlbumAdder.shared.job(album.id)?.sync
            let kind = sync == nil ? "album" : "playlist"
            let id = "album:\(album.id)"
            let title = sync?.album ?? album.title
            let symbol = sync == nil ? "square.stack" : "arrow.triangle.2.circlepath"
            if let failure = album.failure {
                return Item(kind: kind, id: id, title: title, line: failure, state: "failed", actions: ["retry", "dismiss"], symbol: symbol)
            }
            // A sync reads the playlist in seconds, and only the songs that it finds take long.
            if sync != nil, album.total == 0, !album.ending { return nil }
            let count = album.total > 0 ? "\(album.completed) of \(album.total)" : nil
            let line = if album.ending {
                "Stopping"
            } else if album.queued {
                "Queued"
            } else if sync != nil {
                "Downloading new songs · \(count ?? "")"
            } else {
                count.map { "Adding · \($0)" } ?? "Adding"
            }
            // An album that waits shows an empty ring, and one whose songs aren't known yet a turning one.
            let progress = album.queued ? 0 : album.total > 0 ? album.progress : nil
            return Item(kind: kind, id: id, title: title, line: line, progress: progress,
                        actions: album.ending ? [] : ["keep", "delete"], finished: album.finished, symbol: symbol)
        }
    }

    /// Save Song: a render of a song in Muskey Player, or a recording of a song from another player, which takes as long
    /// as the song.
    private static func save() -> Item? {
        guard let saving = WebRemote.shared.saving() else { return nil }
        let line = if let left = saving.left {
            "Recording · \(left)"
        } else {
            saving.progress.map { "Saving · \(Int(($0 * 100).rounded(.down)))%" } ?? "Saving"
        }
        return Item(kind: "save", id: "save", title: saving.name, line: line, progress: saving.progress, actions: ["stop"], symbol: "square.and.arrow.down")
    }

    /// Analyze over the whole library.
    private static func analyze() -> Item? {
        let analyzer = LibraryAnalyzer.shared
        guard analyzer.running, let progress = analyzer.progress, progress.total > 0 else { return nil }
        return Item(kind: "analyze", id: "analyze", title: "Library", line: "Analyzing · \(progress.done) of \(progress.total)",
                    progress: Double(progress.done) / Double(progress.total), actions: ["stop"], symbol: "waveform")
    }

    /// The models that Muskey downloads on the Mac, named as the iPhone app names its own.
    private static let downloads: [(id: String, title: String, model: () -> ModelDownload)] = [
        ("stems", "Instrument separation model", { .stems }),
        ("winds", "Wind instruments model", { .winds }),
        ("dettato", "Note transcription model", { .dettato }),
        ("aligner", "Lyrics timing model", { .aligner }),
        ("sound", "Song analysis model", { .songSound }),
        ("whisper", "Whisper model", { .whisper }),
        ("accurate", "Accurate separation model", { .accurate }),
    ]

    private static func models() -> [Item] {
        downloads.compactMap { entry -> Item? in
            // The download for a separation that the iPhone or the page asked for shows on the separation's row.
            if entry.id == "accurate", WebRemote.accurateModelWait != nil { return nil }
            let model = entry.model(), id = "model:\(entry.id)", title = entry.title
            switch model.state {
            case let .downloading(fraction):
                let total = Double(model.size) / 1_000_000
                return Item(kind: "model", id: id, title: title,
                            line: "Downloading · \(Int((fraction * total).rounded())) of \(Int(total.rounded())) MB",
                            progress: fraction, actions: ["stop"], symbol: "arrow.down")
            case .installing:
                return Item(kind: "model", id: id, title: title, line: "Installing", symbol: "arrow.down")
            case .idle, .failed:
                return nil
            }
        }
    }

    // MARK: Actions

    /// `POST /api/work` with `{"id": …, "action": …}`: an action of a row, as its button on the Mac does. False when
    /// the row is gone or doesn't offer the action, which the page reads as the operation having ended meanwhile.
    static func act(_ id: String, _ action: String) -> Bool {
        let parts = id.split(separator: ":", maxSplits: 1).map(String.init)
        let rest = parts.count == 2 ? parts[1] : ""
        switch parts.first {
        case "analyze":
            guard action == "stop", LibraryAnalyzer.shared.running else { return false }
            LibraryAnalyzer.shared.stop()
            return true
        case "album":
            guard let album = ActiveDownloads.shared.albums.first(where: { $0.id == rest }) else { return false }
            switch action {
            case "keep" where album.failure == nil && !album.ending: ActiveDownloads.shared.keep(rest)
            case "delete" where album.failure == nil && !album.ending: ActiveDownloads.shared.delete(rest)
            case "retry" where album.failure != nil: ActiveDownloads.shared.retry(rest)
            case "dismiss" where album.failure != nil: ActiveDownloads.shared.dismiss(rest)
            default: return false
            }
        case "save":
            guard action == "stop", WebRemote.shared.saving() != nil else { return false }
            WebRemote.shared.cancelSave()
        case "model":
            guard action == "stop", let model = downloads.first(where: { $0.id == rest })?.model(), case .downloading = model.state else { return false }
            model.cancel()
        default:
            return false
        }
        log.info("remote: \(action, privacy: .public) on \(parts.first ?? "", privacy: .public) from the home view")
        return true
    }
}
