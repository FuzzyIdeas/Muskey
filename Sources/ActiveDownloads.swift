import SwiftUI
import os

private let log = Logger(subsystem: LOG_SUBSYSTEM, category: "Downloads")

/// The downloads that run, for the top of the library's Downloads view: the albums that are being added and the ones
/// that ended with failed songs, the song of the link hotkey with the links that wait for it, and its songs that
/// failed. Each one stops, keeps or deletes the way its pill does, and the pill's Keep and Delete choice is kept here
/// for both.
@MainActor final class ActiveDownloads: ObservableObject {
    static let shared = ActiveDownloads()

    struct Album: Identifiable, Equatable {
        let id: String
        /// What Retry adds again, also after the add's job was forgotten.
        var link = ""
        var into: URL?
        var library = false
        var review = false
        var title: String
        var completed: Int
        var total: Int
        var progress: Double?
        var failed: Int
        /// Songs that finished downloading, which Keep keeps.
        var finished: Int
        /// It waits for the album before it.
        var queued: Bool
        var running: Bool
        /// Keep or Delete ends it.
        var ending: Bool
        /// It ended with songs that failed, or before any song, and Retry adds it again.
        var failure: String?
        /// The work folder of an add from before the launch, whose saved record the row was read from: no job runs it,
        /// and Retry starts one.
        var savedFolder: URL?
        var restored: Bool { savedFolder != nil }
    }

    struct Song: Equatable {
        var name: String
        var progress: Double?
    }

    struct Failed: Identifiable, Equatable {
        var id: String { link }
        let link: String
        let name: String
    }

    @Published private(set) var albums: [Album] = []
    @Published private(set) var song: Song?
    @Published private(set) var queued: [String] = []
    @Published private(set) var failedSongs: [Failed] = []

    /// Keep or Delete was picked in the Stop menu of that album.
    var onChoice: (String) -> Void = { _ in }
    /// Retry of an album that ended with failed songs.
    var onRetryAlbum: (Album) -> Void = { _ in }
    /// The ✕ of an album that ended with failed songs, which the pill drops too.
    var onDismissAlbum: (String) -> Void = { _ in }

    var isEmpty: Bool { albums.isEmpty && song == nil && queued.isEmpty && failedSongs.isEmpty }
    /// The rows that the view shows.
    var count: Int { albums.count + (song == nil ? 0 : 1) + queued.count + failedSongs.count }

    // MARK: Albums

    /// The album's job changed.
    func update(_ job: AlbumJob) {
        // A new add of an album from before the launch takes the place of its row.
        albums.removeAll { $0.restored && $0.link == job.link && $0.into?.path == job.into?.path }
        let s = job.status
        // `muskey --add` stopped with Ctrl-C, and Keep and Delete, end without a row.
        if s.done, job.cancelled || s.error == nil {
            albums.removeAll { $0.id == job.id }
            return
        }
        let failure: String? = s.done && s.error != nil ? Self.failure(failed: s.failed) : nil
        let album = Album(id: job.id, link: job.link, into: job.into, library: job.library, review: job.review,
                          title: s.title ?? LinkParse.siteName(job.link), completed: s.completed, total: s.total, progress: s.progress,
                          failed: s.failed, finished: s.added, queued: !job.started, running: !s.done, ending: job.ending != nil, failure: failure)
        if let at = albums.firstIndex(where: { $0.id == job.id }) {
            if albums[at] != album { albums[at] = album }
        } else {
            albums.insert(album, at: 0)
        }
    }

    /// Keep of the Stop menu: the add ends, and the songs that finished stay in the album.
    func keep(_ id: String) {
        AlbumAdder.shared.finish(id, keep: true)
        onChoice(id)
    }

    /// Delete of the Stop menu, and the ✕ of an album that waits: the add ends, and every song that it wrote is deleted.
    func delete(_ id: String) {
        AlbumAdder.shared.finish(id, keep: false)
        onChoice(id)
    }

    /// Retry of an album with songs that failed: they download again into the same add, which keeps the songs that are
    /// done and the rows of its tag sheet. An add from before a restart is added again from its link, and goes on with
    /// the songs that it downloaded.
    func retry(_ id: String) {
        guard let album = albums.first(where: { $0.id == id }) else { return }
        if !album.restored, AlbumAdder.shared.retry(id) { return }
        albums.removeAll { $0.id == id }
        onRetryAlbum(album)
    }

    /// Retry of the songs that failed while the album still downloads.
    func retrySongs(_ id: String) {
        AlbumAdder.shared.retry(id)
    }

    /// The ✕ of an album that ended with failed songs, which also keeps it away after a restart.
    func dismiss(_ id: String) {
        if let album = albums.first(where: { $0.id == id }) {
            if let folder = album.savedFolder { AlbumAdder.forgetSaved(in: folder) }
            AlbumAdder.forgetSaved(link: album.link, into: album.into)
        }
        forget(id)
        onDismissAlbum(id)
    }

    private static func failure(failed: Int) -> String {
        failed > 0 ? "\(failed) \(failed == 1 ? "song" : "songs") failed" : "Adding failed"
    }

    /// The adds from before the launch that didn't finish: the ones that Muskey quit during, and the ones that ended
    /// with songs that failed. Each one gets a row with Retry, which goes on with the songs that it downloaded.
    func restore() {
        let rows = Self.rows(AlbumAdder.savedAdds()).filter { row in
            !albums.contains { $0.link == row.link && $0.into?.path == row.into?.path }
        }
        if !rows.isEmpty { log.info("downloads: \(rows.count, privacy: .public) album adds from before the launch") }
        albums += rows
    }

    static func rows(_ saved: [(folder: URL, saved: AlbumAdder.Saved, downloaded: Int)]) -> [Album] {
        saved.map { folder, add, downloaded in
            Album(id: "saved-" + folder.lastPathComponent, link: add.link, into: add.intoURL, library: add.library, review: add.review,
                  title: add.title ?? LinkParse.siteName(add.link), completed: downloaded, total: add.total, progress: nil,
                  failed: add.failed ?? 0, finished: downloaded, queued: false, running: false, ending: false,
                  failure: add.error == nil ? "Interrupted" : failure(failed: add.failed ?? 0), savedFolder: folder)
        }
    }

    /// Drops the row of an album whose failure was dismissed in the pill.
    func forget(_ id: String) {
        albums.removeAll { $0.id == id }
    }

    /// Rows for renders, without any download.
    func preview(albums: [Album] = [], song: Song? = nil, queued: [String] = [], failed: [Failed] = []) {
        self.albums = albums
        self.song = song
        self.queued = queued
        failedSongs = failed
    }

    // MARK: Songs of the link hotkey

    /// The song of the link hotkey, its queue or its failures changed.
    func refreshLinks() {
        let adder = LinkAdder.shared
        let song = adder.downloading ? Song(name: adder.name, progress: adder.progress) : nil
        if self.song != song { self.song = song }
        if queued != adder.queue { queued = adder.queue }
        let failed = adder.failedSongs.map { Failed(link: $0.link, name: $0.name) }
        if failedSongs != failed { failedSongs = failed }
    }
}

// MARK: The rows

/// The downloads that run, above the songs that wait in the Downloads view.
struct ActiveDownloadsView: View {
    @ObservedObject var active: ActiveDownloads
    @Environment(\.renderingPreview) private var renderingPreview
    let palette: Palette
    let width: CGFloat
    /// The most height that the rows take before they scroll.
    let maxHeight: CGFloat

    static let rowHeight: CGFloat = 32
    static let headerHeight: CGFloat = 26

    /// The height that the rows take, which the songs that wait leave to them.
    static func height(rows: Int, max: CGFloat) -> CGFloat {
        rows == 0 ? 0 : min(max, headerHeight + CGFloat(rows) * rowHeight + 6)
    }

    var body: some View {
        let height = Self.height(rows: active.count, max: maxHeight)
        VStack(alignment: .leading, spacing: 0) {
            DownloadsSectionTitle(title: "Downloading", palette: palette)
            // Rows that fit show as they are, and only more rows than fit scroll. ImageRenderer draws nothing inside a
            // scroll view.
            Group {
                if renderingPreview || Self.height(rows: active.count, max: .infinity) <= maxHeight {
                    rows
                } else {
                    ScrollView(.vertical) { rows }
                        .scrollIndicators(.automatic)
                }
            }
            .frame(height: max(0, height - Self.headerHeight - 6), alignment: .top)
            .modifier(DownloadsCard(palette: palette))
            .padding(.horizontal, 8)
        }
        .frame(width: width, height: height, alignment: .top)
    }

    /// Every row but the last has a line under it, which the card's border takes the place of.
    private func last(_ index: Int) -> Bool { index == active.count - 1 }

    private var rows: some View {
        let albums = active.albums.count
        let song = active.song == nil ? 0 : 1
        return VStack(spacing: 0) {
            ForEach(Array(active.albums.enumerated()), id: \.element.id) { index, album in
                AlbumDownloadRow(album: album, active: active, palette: palette, line: !last(index))
            }
            if let song = active.song {
                row(song.name, line: !last(albums)) {
                    if let progress = song.progress {
                        // Rounded down, as on the pill, so it never reads 100% before the end.
                        DownloadPill(text: "\(Int((progress * 100).rounded(.down)))%", palette: palette)
                    }
                    ProgressBar(progress: song.progress, palette: palette)
                    RowClose(help: "Stop and delete the download", palette: palette) { LinkAdder.shared.cancelSong() }
                }
            }
            ForEach(Array(active.queued.enumerated()), id: \.element) { index, link in
                row(Self.shortLink(link), muted: true, line: !last(albums + song + index)) {
                    DownloadPill(text: "Queued", palette: palette)
                    RowClose(help: "Drop the link", palette: palette) { LinkAdder.shared.drop(link) }
                }
            }
            ForEach(Array(active.failedSongs.enumerated()), id: \.element.id) { index, failed in
                row(failed.name, line: !last(albums + song + active.queued.count + index)) {
                    DownloadPill(text: "Failed", palette: palette, red: true)
                    DownloadButton(title: "Retry", palette: palette) { LinkAdder.shared.retry(link: failed.link) }
                    RowClose(help: "Dismiss", palette: palette) { LinkAdder.shared.dismissFailure(link: failed.link) }
                }
            }
        }
    }

    /// A link without its scheme and `www.`, as people say it.
    static func shortLink(_ link: String) -> String {
        var text = link
        for prefix in ["https://", "http://", "www."] where text.hasPrefix(prefix) { text = String(text.dropFirst(prefix.count)) }
        return text
    }

    private func row(_ title: String, muted: Bool = false, line: Bool, @ViewBuilder trailing: @escaping () -> some View) -> some View {
        DownloadRow(title: title, muted: muted, line: line, palette: palette, trailing: trailing)
    }
}

/// An album that is being added, with its Stop menu, or its failure with Retry.
private struct AlbumDownloadRow: View {
    let album: ActiveDownloads.Album
    let active: ActiveDownloads
    let palette: Palette
    let line: Bool

    var body: some View {
        DownloadRow(title: album.title, muted: false, line: line, palette: palette) {
            if let failure = album.failure {
                DownloadPill(text: failure, palette: palette, red: true)
                DownloadButton(title: "Retry", palette: palette) { active.retry(album.id) }
                RowClose(help: "Dismiss", palette: palette) { active.dismiss(album.id) }
            } else if album.queued {
                DownloadPill(text: "Queued", palette: palette)
                RowClose(help: "Stop adding the album", palette: palette) { active.delete(album.id) }
            } else {
                if album.total > 0 { DownloadPill(text: "\(album.completed) of \(album.total)", palette: palette) }
                ProgressBar(progress: album.total > 0 ? album.progress : nil, palette: palette)
                if album.failed > 0 {
                    DownloadPill(text: "\(album.failed) failed", palette: palette, red: true)
                    DownloadButton(title: "Retry", palette: palette) { active.retrySongs(album.id) }
                        .help("Download the failed songs again")
                }
                // Keep and Delete end it, which takes a moment, and its Stop menu has nothing more to stop.
                AlbumStopMenu(finished: album.finished, keep: { active.keep(album.id) }, delete: { active.delete(album.id) },
                              label: StopMenuLabel(palette: palette))
                    .menuStyle(.button)
                    .buttonStyle(.plain)
                    .menuIndicator(.hidden)
                    .focusable(false)
                    .opacity(album.ending ? 0 : 1)
                    .disabled(album.ending)
            }
        }
    }
}

private struct DownloadRow<Trailing: View>: View {
    let title: String
    let muted: Bool
    let line: Bool
    let palette: Palette
    @ViewBuilder let trailing: () -> Trailing

    var body: some View {
        HStack(spacing: 8) {
            Text(title)
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .foregroundStyle(muted ? palette.muted : palette.ink)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 8)
            trailing()
        }
        .padding(.leading, 12)
        .padding(.trailing, 8)
        .frame(height: ActiveDownloadsView.rowHeight)
        .background(alignment: .bottom) {
            if line { Rectangle().fill(palette.ink.opacity(0.1)).frame(height: 1) }
        }
    }
}

/// The title of a section of the Downloads view, above its card.
struct DownloadsSectionTitle: View {
    let title: String
    let palette: Palette

    var body: some View {
        Text(title)
            .font(.system(size: 11, weight: .semibold, design: .rounded))
            .foregroundStyle(palette.muted)
            .padding(.horizontal, 14)
            .padding(.bottom, 5)
            .frame(height: ActiveDownloadsView.headerHeight, alignment: .bottomLeading)
    }
}

/// A section of the Downloads view: a faint fill and a border around its rows, which sets it apart from the glass and
/// from the section above or below it.
struct DownloadsCard: ViewModifier {
    let palette: Palette
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        content
            .clipShape(shape)
            .background(shape.fill(palette.ink.opacity(colorScheme == .light ? 0.05 : 0.07)))
            .overlay(shape.strokeBorder(palette.ink.opacity(colorScheme == .light ? 0.1 : 0.12), lineWidth: 1))
    }
}

/// The ✕ of a row, the same as the ✕ of the downloads that wait below.
private struct RowClose: View {
    let help: String
    let palette: Palette
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(palette.muted)
                .frame(width: 22, height: 22)
                .background(Circle().fill(palette.ink.opacity(0.06)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .help(help)
        .accessibilityLabel(help)
    }
}

private struct DownloadPill: View {
    let text: String
    let palette: Palette
    var red = false
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .semibold, design: .rounded))
            .monospacedDigit()
            .foregroundStyle(red ? StripColors.text(.red, colorScheme) : palette.muted)
            .padding(.horizontal, 8)
            .frame(height: 20)
            .background(Capsule().fill(red ? StripColors.tint(.red, strong: false, colorScheme) : palette.ink.opacity(0.07)))
            .fixedSize()
    }
}

/// The label of an album's Stop menu in the list, in the look of the list's buttons.
private struct StopMenuLabel: View {
    let palette: Palette

    var body: some View {
        HStack(spacing: 4) {
            Text("Stop")
            Image(systemName: "chevron.down")
                .font(.system(size: 8, weight: .bold))
        }
        .font(.system(size: 11, weight: .semibold, design: .rounded))
        .foregroundStyle(palette.ink)
        .padding(.horizontal, 10)
        .frame(height: 22)
        .background(Capsule().fill(palette.ink.opacity(0.08)))
        .contentShape(Capsule())
        .fixedSize()
    }
}

private struct DownloadButton: View {
    let title: String
    let palette: Palette
    var red = false
    let action: () -> Void
    @State private var hovering = false
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .foregroundStyle(red ? StripColors.text(.red, colorScheme) : palette.ink)
                .padding(.horizontal, 10)
                .frame(height: 22)
                .background(Capsule().fill(palette.ink.opacity(hovering ? 0.14 : 0.08)))
                .contentShape(Capsule())
                .fixedSize()
        }
        .buttonStyle(.plain)
        .focusable(false)
        .onHover { hovering = $0 }
    }
}

/// The part done as a short bar, and a piece that travels while it isn't known.
private struct ProgressBar: View {
    let progress: Double?
    let palette: Palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.renderingPreview) private var renderingPreview

    private static let width: CGFloat = 90

    var body: some View {
        ZStack(alignment: .leading) {
            Capsule().fill(palette.ink.opacity(0.1))
            if let progress {
                Capsule()
                    .fill(palette.accent)
                    .frame(width: max(3, Self.width * min(1, max(0, progress))))
                    .animation(.linear(duration: 0.2), value: progress)
            } else {
                TimelineView(.animation(minimumInterval: 1 / 30, paused: reduceMotion || renderingPreview)) { context in
                    let turn = renderingPreview || reduceMotion ? 0.35 : context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.4) / 1.4
                    Capsule()
                        .fill(palette.accent)
                        .frame(width: 24)
                        .offset(x: (Self.width + 24) * turn - 24)
                }
            }
        }
        .frame(width: Self.width, height: 3)
        .clipShape(Capsule())
    }
}
