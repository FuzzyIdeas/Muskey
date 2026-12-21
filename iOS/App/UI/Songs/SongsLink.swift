import SwiftUI
import UIKit

/// The covers of links' songs and lists, loaded from their addresses once and kept while the app runs.
@MainActor
final class LinkCovers {
    static let shared = LinkCovers()
    private let cache = NSCache<NSString, UIImage>()
    private let session: URLSession = {
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 20
        return URLSession(configuration: configuration)
    }()

    func image(_ address: String?) async -> UIImage? {
        guard let address, let url = URL(string: address) else { return nil }
        if let kept = cache.object(forKey: address as NSString) { return kept }
        guard let (data, _) = try? await session.data(from: url), data.count < 10_000_000, let image = UIImage(data: data) else { return nil }
        let thumbnail = await image.byPreparingThumbnail(ofSize: CGSize(width: 240, height: 240 * image.size.height / max(1, image.size.width))) ?? image
        cache.setObject(thumbnail, forKey: address as NSString)
        return thumbnail
    }

    func cached(_ address: String?) -> UIImage? {
        address.flatMap { cache.object(forKey: $0 as NSString) }
    }
}

/// The cover of a link's song or list, or the empty cover of the library's songs while it loads or when it has none.
struct SongsLinkCover: View {
    let address: String?
    var size: CGFloat = 44
    var radius: CGFloat = 10
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            if let image = image ?? LinkCovers.shared.cached(address) {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Theme.fill
                Image(systemName: "music.note")
                    .font(.system(size: size * 0.42, weight: .semibold))
                    .foregroundStyle(Theme.muted.opacity(0.55))
            }
        }
        .frame(width: size, height: size)
        .clipShape(.rect(cornerRadius: radius, style: .continuous))
        .task(id: address) { image = await LinkCovers.shared.image(address) }
        .accessibilityHidden(true)
    }
}

/// The rows of a link in the search bar: the link row while the Mac or the iPhone reads it or after a failed read,
/// then the song, or the list with Play all and its songs. The iPhone reads and downloads links while no Mac answers.
/// Without a paired Mac and without yt-dlp on the iPhone, the link row pairs one.
struct SongsLinkSections: View {
    let url: URL
    let state: SongsState
    @Environment(AppModel.self) private var model

    var body: some View {
        let _ = state.version
        let downloader = state.linkDownloader
        // A Spotify link is read through Noiseblend, so its songs show without a Mac too.
        if downloader != nil || LinkFinder.isSpotify(url) {
            switch state.lookup {
            case let .ready(details):
                if downloader == nil, model.mac != nil {
                    Section {
                        SongsLinkPairRow(url: url, state: state)
                    }
                }
                // The search bar names the site and what the link holds, so the section has no header. A list's head and
                // its buttons are one card, and its songs are a second card close under it.
                Section {
                    if let song = details.song {
                        SongsLinkEntryRow(entry: song, details: details, pasted: url, state: state)
                    } else {
                        SongsLinkListHeader(url: url, details: details, state: state)
                        #if !APPSTORE
                            if PlaylistFeed.playlistID(of: url.absoluteString) != nil, state.canAddAlbum(url) {
                                SongsLinkSyncRow(url: url, state: state)
                            }
                        #endif
                    }
                }
                .listSectionSpacing(.custom(details.song == nil ? 8 : 14))
                if details.song == nil, let entries = details.entries, !entries.isEmpty {
                    Section {
                        ForEach(Array(entries.enumerated()), id: \.offset) { index, entry in
                            SongsLinkEntryRow(entry: entry, details: details, number: index + 1, list: url, state: state)
                        }
                    }
                }
            case let read:
                Section {
                    SongsLinkRow(url: url, downloader: downloader, read: read, state: state)
                }
            }
        } else if model.mac != nil {
            Section {
                SongsLinkPairRow(url: url, state: state)
            }
        }
    }
}

/// A row's fill while its song downloads, as the web remote's `.working`, and its red tint after a failure.
private struct SongsLinkFill: View {
    let progress: Double?
    let failed: Bool

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                failed ? Theme.redTint.opacity(0.4) : Theme.card
                if let progress {
                    Theme.honeyTint.frame(width: proxy.size.width * progress)
                        .animation(.linear(duration: 0.2), value: progress)
                }
            }
        }
    }
}

/// The progress of an album add along the bottom edge of its card, with a faint glow over the line above it that is
/// as wide as the part that is done.
private struct SongsAlbumEdge: View {
    let progress: Double

    var body: some View {
        GeometryReader { proxy in
            let done = proxy.size.width * progress
            ZStack(alignment: .bottomLeading) {
                LinearGradient(colors: [Theme.honeyBar.opacity(0.22), Theme.honeyBar.opacity(0)], startPoint: .bottom, endPoint: .top)
                    .frame(width: done, height: Self.glow)
                    .mask(LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black, location: 0.75), .init(color: .clear, location: 1)],
                                         startPoint: .leading, endPoint: .trailing))
                Theme.honeyTint.frame(height: Self.bar)
                Theme.honeyBar.frame(width: done, height: Self.bar)
            }
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .bottomLeading)
            .animation(.linear(duration: 0.3), value: progress)
        }
        .accessibilityHidden(true)
    }

    static let bar: CGFloat = 5
    static let glow: CGFloat = 40
}

/// `On Studio Mac` beside `Safe to leave`, or `On this iPhone` beside `Keep Muskey open` in honey, under the buttons of
/// an album that is being added.
private struct SongsAlbumPlace: View {
    let album: AlbumAdding

    var body: some View {
        HStack(spacing: 8) {
            Label {
                Text(album.placeName).lineLimit(1)
            } icon: {
                Image(systemName: album.place == .mac ? "desktopcomputer" : "iphone")
                    .font(.system(size: 12, weight: .semibold))
            }
            .labelStyle(SongsTightLabel())
            .font(Theme.font(13, .semibold))
            .foregroundStyle(Theme.ink.opacity(0.85))
            Spacer(minLength: 8)
            Text(album.placeAdvice)
                .font(Theme.font(13, album.place == .iPhoneOpen ? .semibold : .regular))
                .foregroundStyle(album.place == .iPhoneOpen ? Theme.honeyText : Theme.muted.opacity(0.65))
                .lineLimit(1)
                .layoutPriority(1)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(album.placeLine)
        .accessibilityIdentifier("link-album-place")
    }
}

/// A label with its symbol 5 points from its text.
private struct SongsTightLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 5) {
            configuration.icon
            configuration.title
        }
    }
}

/// A download symbol whose arrow keeps dropping onto its line while songs download. The arrow stands still with
/// Reduce Motion.
struct SongsDownloadArrow: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 1.5) {
            TimelineView(.animation(minimumInterval: 1 / 30, paused: reduceMotion)) { context in
                // Two arrows a step apart move down together, so one comes in from the top as the other leaves.
                let phase = reduceMotion ? 0 : context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: Self.period) / Self.period
                let eased = phase < 0.5 ? 2 * phase * phase : 1 - pow(-2 * phase + 2, 2) / 2
                ZStack {
                    arrow.offset(y: eased * Self.step)
                    arrow.offset(y: (eased - 1) * Self.step)
                }
            }
            .frame(width: 12, height: 11)
            .clipped()
            Capsule().frame(width: 10, height: 2)
        }
        .accessibilityHidden(true)
    }

    private var arrow: some View {
        Image(systemName: "arrow.down").font(.system(size: 10, weight: .bold))
    }

    private static let period = 1.1
    private static let step: CGFloat = 13
}

/// The percent of a download, in place of a row's length or button.
private struct SongsLinkProgress: View {
    let progress: Double
    var height: CGFloat?
    var fill = false
    var radius: CGFloat?

    var body: some View {
        Pill(text: "\(Int((progress * 100).rounded()))%", tint: Theme.honeyTint, textColor: Theme.honeyText, height: height, fill: fill, radius: radius)
            .accessibilityIdentifier("link-progress")
    }
}

/// Where a song of an album that is being added got to: Waiting, its percent while it downloads (Slow when it hasn't
/// moved for a while), Added, In library or Failed. A song that waits after an add stopped shows the part that is kept.
struct SongsAlbumTrackPill: View {
    let track: AlbumTrack

    var body: some View {
        pill
            .animation(.easeOut(duration: 0.2), value: track.state)
            .accessibilityIdentifier("link-track")
    }

    @ViewBuilder private var pill: some View {
        let percent = track.progress.map { "\(Int(($0 * 100).rounded()))%" }
        switch track.state {
        case .waiting:
            Pill(text: percent ?? "Waiting", textColor: Theme.muted)
        case .downloading:
            Pill(text: track.slow == true ? "Slow · \(percent ?? "0%")" : percent ?? "0%", tint: Theme.honeyTint, textColor: Theme.honeyText)
        case .done:
            Pill(text: "Added", tint: Theme.sageTint, textColor: Theme.sageText)
        case .skipped:
            Pill(text: "In library")
        case .failed:
            Pill(text: "Failed", tint: Theme.redTint, textColor: Theme.redText)
        }
    }
}

/// "Download on Studio Mac" or "Download on iPhone", while the link is read and after a read that failed: the Mac or
/// the iPhone downloads the link as it is, and it plays. A failed read or download turns the row red, with Retry and
/// an ✕.
private struct SongsLinkRow: View {
    let url: URL
    /// The Mac or the iPhone that downloads the link, or nil for a Spotify link read without either.
    let downloader: String?
    let read: LinkLookup?
    let state: SongsState

    var body: some View {
        let job = state.link?.url == url ? state.link : nil
        let downloadFailed = job?.failed == true
        let readFailure: SongsFailure? = if case let .failed(failure) = read { failure } else { nil }
        let failure = downloadFailed ? SongsFailure.downloadFailed : readFailure
        let reading = read == nil || read == .reading
        HStack(spacing: 8) {
            Button { state.download(url) } label: {
                HStack(spacing: 12) {
                    Image(systemName: "arrow.down.circle.fill")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(failure != nil ? Theme.failedText : Theme.honeyText)
                        .frame(width: 24)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(downloader.map { "Download on \($0)" } ?? "Spotify")
                            .font(Theme.font(16, .semibold))
                            .foregroundStyle(failure != nil ? Theme.failedText : Theme.ink)
                            .lineLimit(2)
                        // The red pill takes the site's place, so the title keeps its width beside Retry and the ✕.
                        if let failure {
                            Pill(text: failure.text, tint: Theme.redTint, textColor: Theme.redText)
                                .accessibilityIdentifier("link-failure")
                        } else {
                            Text(url.host() ?? url.absoluteString)
                                .font(Theme.font(14))
                                .foregroundStyle(Theme.muted.opacity(0.8))
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: 6)
                    if let progress = job?.progress {
                        SongsLinkProgress(progress: progress)
                    } else if reading, failure == nil {
                        ProgressView()
                            .controlSize(.small)
                            .accessibilityLabel("Reading")
                            .accessibilityIdentifier("link-reading")
                    }
                }
                .frame(minHeight: 48)
            }
            .buttonStyle(SongsPressStyle())
            // A Spotify link downloads from the YouTube search that is found for it, once the link is read.
            .disabled(downloader == nil || job != nil || failure != nil || (reading && LinkFinder.isSpotify(url)))
            .accessibilityIdentifier("link-row")
            if let failure {
                if failure != .pairAgain {
                    SongsCapsuleButton(title: "Retry", tint: Theme.redTint, textColor: Theme.redText) {
                        if downloadFailed { state.download(url) } else { state.retryLink() }
                    }
                }
                SongsDismissButton {
                    if downloadFailed { state.link = nil } else { state.dismissLinkFailure() }
                }
            } else if job != nil {
                SongsDismissButton(label: "Stop the download") { state.stopLink() }
                    .accessibilityIdentifier("link-stop")
            }
        }
        .listRowBackground(SongsLinkFill(progress: job?.progress, failed: failure != nil))
    }
}

/// A song of a link: its cover, or its number in a list, its title, artist and length. A tap downloads it through the
/// Mac or on the iPhone and plays it, with the progress as a fill of the row.
private struct SongsLinkEntryRow: View {
    let entry: MacWire.LinkDetails.Entry
    let details: MacWire.LinkDetails
    var number: Int?
    /// The link in the search bar, for a song link: a download started from the link row before the link was read
    /// goes on here, and the song's own link can differ from it, like a short `youtu.be` link.
    var pasted: URL?
    /// The pasted list that the song is part of, whose Add Album shows each song's progress on its row.
    var list: URL?
    let state: SongsState

    /// The height of a title of 16 points over an artist of 14 points, 2 points apart.
    private static let numberSize: CGFloat = 38

    var body: some View {
        let url = URL(string: entry.link)
        let job = state.link.flatMap { $0.url == url || $0.url == pasted ? $0 : nil }
        let failed = job?.failed == true
        let inLibrary = state.librarySong(for: entry)
        let adding = list.flatMap { state.addingAlbum?.url == $0 ? state.addingAlbum : nil }
        let track = number.flatMap { adding?.track(for: entry, at: $0 - 1) }
        let downloading = track?.state == .downloading
        // A song that the album add hasn't brought into the library yet waits for the add, rather than downloading a
        // second time on its own and landing in Singles.
        let waitsForAdd = adding?.running == true && track != nil && inLibrary == nil
        // Without a Mac and without yt-dlp on the iPhone, only the songs that are in the library can play.
        let blocked = !state.canPlay(entry)
        HStack(spacing: 8) {
            Button {
                if let inLibrary { state.playFromLibrary(inLibrary) } else { download() }
            } label: {
                HStack(spacing: 12) {
                    if let number {
                        // A tile as tall as the title and the artist beside it, so the number lines up with both lines.
                        Text("\(number)")
                            .font(Theme.font(15, .semibold))
                            .monospacedDigit()
                            .minimumScaleFactor(0.7)
                            .lineLimit(1)
                            .foregroundStyle(Theme.muted.opacity(0.7))
                            .frame(width: Self.numberSize, height: Self.numberSize)
                            .background(Theme.fill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    } else {
                        SongsLinkCover(address: entry.cover)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        let title = Text(entry.title)
                            .font(Theme.font(16, .semibold))
                            .foregroundStyle(failed ? Theme.failedText : Theme.ink)
                        // A song of an album has one line, cut at its end: nothing plays from this list, and a whole list of
                        // long titles that scroll at once is hard to look at.
                        if number == nil {
                            title.lineLimit(2)
                        } else {
                            title.lineLimit(1)
                        }
                        if failed {
                            Pill(text: SongsFailure.downloadFailed.text, tint: Theme.redTint, textColor: Theme.redText)
                                .accessibilityIdentifier("link-failure")
                        } else if let artist = entry.artist, !artist.isEmpty {
                            Text(artist)
                                .font(Theme.font(14))
                                .foregroundStyle(Theme.muted.opacity(0.8))
                                .lineLimit(1)
                        }
                    }
                    .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
                    Spacer(minLength: 6)
                    if let progress = job?.progress {
                        SongsLinkProgress(progress: progress)
                    } else if !failed, let track, track.state != .skipped || inLibrary == nil {
                        SongsAlbumTrackPill(track: track)
                    } else if !failed, inLibrary != nil {
                        Pill(text: "In library").accessibilityIdentifier("link-in-library")
                    } else if !failed, let duration = entry.duration, duration > 0 {
                        Pill(text: timeText(duration))
                    }
                }
                .frame(minHeight: number == nil ? 52 : 44)
                .opacity(blocked ? 0.45 : 1)
            }
            .buttonStyle(SongsPressStyle())
            .disabled(job != nil || blocked || downloading || waitsForAdd)
            .accessibilityIdentifier(number == nil ? "link-song" : "link-entry.\(entry.title)")
            if failed {
                SongsCapsuleButton(title: "Retry", tint: Theme.redTint, textColor: Theme.redText) { download() }
                SongsDismissButton { state.link = nil }
            } else if job != nil {
                SongsDismissButton(label: "Stop the download") { state.stopLink() }
                    .accessibilityIdentifier("link-stop")
            }
        }
        .listRowBackground(SongsLinkFill(progress: job?.progress ?? (downloading ? track?.progress ?? 0 : nil), failed: failed))
    }

    private func download() {
        guard let url = URL(string: entry.link) else { return }
        state.download(url, names: .download(entry, in: details))
    }
}

/// The head of a pasted playlist or album: its cover, name, owner and count, Play all, which plays its first song
/// once it downloads and queues the rest, and Add Album under it for an album or a playlist that the library can keep.
private struct SongsLinkListHeader: View {
    let url: URL
    let details: MacWire.LinkDetails
    let state: SongsState
    /// The sheet of the reasons why the unavailable songs can't be played, from their count.
    @State private var showsReasons = false

    var body: some View {
        let job = state.playingAll?.url == url ? state.playingAll : nil
        let failed = job?.failed == true
        let album = state.addingAlbum?.url == url ? state.addingAlbum : nil
        let albumFailed = album?.failed == true
        VStack(alignment: .leading, spacing: 12) {
            head(failed: failed || albumFailed)
            // The buttons take the whole width under the head, which leaves the title the whole width beside the cover.
            // Each button and pill takes an equal share of the line, and the ✕ and Stop keep their own width.
            HStack(spacing: 8) {
                playControls(job: job, failed: failed)
                albumControl(album)
            }
            // What failed, where the add runs and where its songs went go on their own lines under the buttons.
            if failed {
                Pill(text: SongsFailure.downloadFailed.text, tint: Theme.redTint, textColor: Theme.redText, height: Self.buttonHeight, fill: true,
                     radius: Self.buttonRadius)
                    .accessibilityIdentifier("link-failure")
            } else if let album, albumFailed {
                Pill(text: album.failure, tint: Theme.redTint, textColor: Theme.redText, height: Self.buttonHeight, fill: true, radius: Self.buttonRadius)
                    .accessibilityIdentifier("link-album-failure")
            }
            // Where the add runs on the left, and whether it keeps going when Muskey leaves the screen on the right. It
            // sits close above the progress bar along the card's bottom edge.
            if let album, album.running {
                SongsAlbumPlace(album: album)
            }
            // A Mac without a synced folder keeps the album in its Downloads folder, which the iPhone doesn't get.
            if let album, album.added, album.status?.synced == false {
                Pill(text: "In Downloads on \(album.mac ?? "the Mac")", tint: Theme.honeyTint, textColor: Theme.honeyText, height: Self.buttonHeight,
                     fill: true, radius: Self.buttonRadius)
                    .accessibilityIdentifier("link-album-downloads")
            }
        }
        .padding(.top, 6)
        // The row's inset under the status line is cut down, so the line sits close above the bar on the edge.
        .padding(.bottom, album?.running == true ? -5 : 6)
        .listRowBackground(
            ZStack {
                SongsLinkFill(progress: job?.progress, failed: failed || albumFailed)
                if let album, album.running { SongsAlbumEdge(progress: album.fraction) }
            }
        )
        .listRowSeparator(album?.running == true ? .hidden : .automatic, edges: .bottom)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("link-list")
        .sheet(isPresented: $showsReasons) {
            SongsUnavailableSheet(details: details, state: state)
        }
    }

    private static let coverSize: CGFloat = 64
    private static let coverSpacing: CGFloat = 12
    /// The height of Play all, Add to Library, Stop, the ✕ and the pills beside them.
    private static let buttonHeight: CGFloat = 40
    /// The cover's corner radius, which the buttons under it share.
    private static let buttonRadius: CGFloat = 12

    /// The cover beside the title and a line with the artist, the count of songs and the length. Two lines of text,
    /// or three with a title on two lines, stay as tall as the cover or shorter, centred beside it.
    private func head(failed: Bool) -> some View {
        HStack(alignment: .center, spacing: Self.coverSpacing) {
            SongsLinkCover(address: details.cover, size: Self.coverSize, radius: Self.buttonRadius)
            VStack(alignment: .leading, spacing: 3) {
                title.foregroundStyle(failed ? Theme.failedText : Theme.ink)
                subline
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// The forms of the count, from the longest to the shortest: `6 songs · 2 unavailable · 24 minutes`,
    /// `6 songs · 2 unavailable · 24m`, `6 songs · 2 unavailable`, `6 songs` and a note with `6`.
    private enum CountForm: CaseIterable { case full, shortLength, songsUnavailable, songs, note }

    /// The artist, with the count of songs and the length on its right on the same line. The count gets shorter, one
    /// form at a time, until the whole artist fits, and the artist is cut only beside the shortest form.
    @ViewBuilder private var subline: some View {
        let forms = CountForm.allCases.filter {
            (length != nil || ($0 != .full && $0 != .shortLength)) && (unavailable != nil || $0 != .songsUnavailable)
        }
        if let artist = details.artist, !artist.isEmpty {
            ViewThatFits(in: .horizontal) {
                ForEach(forms, id: \.self) { form in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        artistText(artist).fixedSize()
                        Spacer(minLength: 0)
                        countText(form).fixedSize()
                    }
                }
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Marquee { artistText(artist) }
                    countText(.note).fixedSize()
                }
            }
        } else {
            ViewThatFits(in: .horizontal) {
                ForEach(forms, id: \.self) { countText($0).fixedSize() }
            }
        }
    }

    private func artistText(_ artist: String) -> some View {
        Text(artist)
            .font(Theme.font(14))
            .foregroundStyle(Theme.muted.opacity(0.8))
            .lineLimit(1)
    }

    /// The count in one of its forms. The unavailable songs are a button of their own in the line, which opens the
    /// reasons that the site gives for them.
    @ViewBuilder private func countText(_ form: CountForm) -> some View {
        let named = [.full, .shortLength, .songsUnavailable].contains(form) ? unavailable : nil
        let trail = form == .full ? length : form == .shortLength ? shortLength : nil
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            Group {
                if form == .note {
                    HStack(spacing: 3) {
                        Image(systemName: "music.note").font(.system(size: 11, weight: .semibold))
                        Text(countNumber)
                    }
                } else {
                    Text(count)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel([count, named == nil ? unavailable : nil, length].compactMap { $0 }.joined(separator: ", "))
            .accessibilityIdentifier("link-count")
            if let named {
                Text(verbatim: " · ").accessibilityHidden(true)
                unavailableButton(named)
            }
            if let trail {
                Text(verbatim: " · " + trail).accessibilityHidden(true)
            }
        }
        .font(Theme.font(13))
        .monospacedDigit()
        .foregroundStyle(Theme.muted.opacity(0.7))
        .lineLimit(1)
    }

    /// `8 unavailable ⓘ`, which opens the reasons. Its target is taller than the line, which keeps its height.
    private func unavailableButton(_ text: String) -> some View {
        Button { showsReasons = true } label: {
            Text("\(text) \(Image(systemName: "info.circle"))")
                .padding(.vertical, 8)
                .contentShape(.rect)
                .padding(.vertical, -8)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(text)
        .accessibilityIdentifier("link-unavailable")
    }

    /// `6`, or `100 of 150` when the site lists only part of the list.
    private var countNumber: String {
        let songs = details.songCounts
        return songs.playable > songs.listed ? "\(spacedCount(songs.listed)) of \(spacedCount(songs.playable))" : spacedCount(songs.listed)
    }

    /// `8 unavailable` for the songs that the site lists and that can't be played, like the videos of a YouTube
    /// playlist that were taken down. Nil when every song can be played.
    private var unavailable: String? {
        let count = details.songCounts.unavailable
        return count > 0 ? "\(spacedCount(count)) unavailable" : nil
    }

    /// The title at 21 points, smaller down to 16 to stay on one line, and on two lines at 16 when even that is too wide.
    private var title: some View {
        ViewThatFits(in: .horizontal) {
            titleLine(21)
            titleLine(20)
            titleLine(19)
            titleLine(18)
            titleLine(17)
            titleLine(16)
            Text(details.title)
                .font(Theme.font(16, .bold))
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func titleLine(_ size: CGFloat) -> some View {
        Text(details.title).font(Theme.font(size, .bold)).lineLimit(1).fixedSize()
    }

    /// The length of the whole list in minutes, left out while some songs have none, or the site lists part of the
    /// list.
    private var minutes: Int? {
        let entries = details.entries ?? []
        guard !entries.isEmpty, details.songCounts.playable <= entries.count else { return nil }
        let durations = entries.compactMap(\.duration)
        guard durations.count == entries.count else { return nil }
        return Int((durations.reduce(0, +) / 60).rounded())
    }

    /// `47 minutes`, `1 hour 5 minutes` or `2 days 3 hours`.
    private var length: String? { minutes.map(ListLength.words(minutes:)) }

    /// `47m`, `1h 5m` or `2d 3h`.
    private var shortLength: String? { minutes.map(ListLength.abbreviated(minutes:)) }

    /// Play all, or its progress, or Retry and an ✕ after it failed. The views go straight into the line of buttons.
    @ViewBuilder private func playControls(job: LinkJob?, failed: Bool) -> some View {
        if failed {
            SongsCapsuleButton(title: "Retry", tint: Theme.redTint, textColor: Theme.redText, height: Self.buttonHeight, fill: true,
                               radius: Self.buttonRadius, textSize: 15) { state.playAll(details, from: url) }
            SongsDismissButton(size: Self.buttonHeight, radius: Self.buttonRadius) { state.playingAll = nil }
        } else if let progress = job?.progress {
            SongsLinkProgress(progress: progress, height: Self.buttonHeight, fill: true, radius: Self.buttonRadius)
            SongsDismissButton(label: "Stop the download", size: Self.buttonHeight, radius: Self.buttonRadius) { state.stopPlayAll() }
                .accessibilityIdentifier("link-play-all-stop")
        } else {
            SongsCapsuleButton(title: "Play all", systemImage: "play.fill", tint: Theme.honeyTint, textColor: Theme.honeyText, height: Self.buttonHeight,
                               fill: true, radius: Self.buttonRadius, textSize: 15) {
                state.playAll(details, from: url)
            }
            .disabled(!(details.entries ?? []).contains(where: state.canPlay))
            .accessibilityIdentifier("link-play-all")
        }
    }

    /// Add to Library, then `3 of 12` while the songs download, then Added. A failure gives Retry, which adds the songs
    /// that are still missing, and an ✕. The views go straight into the line of buttons, which shares its width between
    /// them.
    @ViewBuilder private func albumControl(_ album: AlbumAdding?) -> some View {
        let fill = true
        if let album {
            if album.failed {
                SongsCapsuleButton(title: album.stopped ? "Resume" : "Retry", tint: Theme.redTint, textColor: Theme.redText, height: Self.buttonHeight,
                                   fill: fill, radius: Self.buttonRadius, textSize: 15) {
                    state.addAlbum(details, from: url)
                }
                .accessibilityIdentifier(album.stopped ? "link-album-resume" : "link-album-retry")
                SongsDismissButton(size: Self.buttonHeight, radius: Self.buttonRadius) { state.dismissAlbum() }
            } else if album.added {
                let kept = album.keptSongs
                Pill(text: kept.map { $0 == 1 ? "1 song added" : "\(spacedCount($0)) songs added" } ?? "Added", tint: Theme.sageTint, textColor: Theme.sageText,
                     height: Self.buttonHeight, fill: fill, radius: Self.buttonRadius)
                    .accessibilityIdentifier("link-album-added")
            } else {
                if let count = album.count {
                    HStack(spacing: 6) {
                        SongsDownloadArrow()
                        Text(count).monospacedDigit().themeFont(13, .semibold)
                    }
                    .foregroundStyle(Theme.honeyText)
                    .fixedSize()
                    .padding(.horizontal, 12)
                    .frame(maxWidth: .infinity, minHeight: Self.buttonHeight)
                    .background(Theme.honeyTint, in: buttonShape(Self.buttonRadius))
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Adding album, \(count)")
                    .accessibilityIdentifier("link-album-progress")
                } else {
                    ProgressView()
                        .controlSize(.small)
                        .frame(maxWidth: fill ? .infinity : nil)
                        .frame(height: Self.buttonHeight)
                        .accessibilityLabel("Adding album")
                        .accessibilityIdentifier("link-album-progress")
                }
                // Keep ends the add with the songs that finished, Delete deletes what it downloaded, and closing the menu
                // leaves it running. Keep or Delete hides it while the add ends.
                if !state.albumEnding(url) {
                    let finished = album.status?.added ?? 0
                    Menu {
                        Button("Keep currently downloaded songs (\(spacedCount(finished)))") { state.endAlbum(keep: true) }
                            .disabled(finished == 0)
                        Button("Delete downloaded songs", role: .destructive) { state.endAlbum(keep: false) }
                    } label: {
                        HStack(spacing: 5) {
                            Text("Stop").font(Theme.font(14, .bold))
                            Image(systemName: "chevron.down").font(.system(size: 11, weight: .bold))
                        }
                        .fixedSize()
                        .foregroundStyle(Theme.ink)
                        .padding(.horizontal, 14)
                        .frame(height: Self.buttonHeight)
                        .background(Theme.fill, in: buttonShape(Self.buttonRadius))
                        .contentShape(buttonShape(Self.buttonRadius))
                    }
                    .fixedSize()
                    .accessibilityLabel("Stop adding the album")
                    .accessibilityIdentifier("link-album-stop")
                }
            }
        } else if state.canAddAlbum(url) {
            #if !APPSTORE
                SongsCapsuleButton(title: "Add to Library", systemImage: "plus", height: Self.buttonHeight, fill: true, radius: Self.buttonRadius,
                                   textSize: 15) { state.addAlbum(details, from: url) }
                    .accessibilityIdentifier("link-add-album")
            #endif
        }
    }

    /// `13 songs`, or `100 of 150 songs` when the site lists only part of the list. The songs that can't be played
    /// aren't counted.
    private var count: String {
        let songs = details.songCounts
        if songs.playable > songs.listed { return "\(spacedCount(songs.listed)) of \(spacedCount(songs.playable)) songs" }
        return songs.listed == 1 ? "1 song" : "\(spacedCount(songs.listed)) songs"
    }
}

/// A link in the search bar of an iPhone that no Mac was paired with and that has no yt-dlp, so only a Mac downloads
/// it.
private struct SongsLinkPairRow: View {
    let url: URL
    let state: SongsState

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "link")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Theme.muted.opacity(0.7))
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(url.host() ?? url.absoluteString)
                    .font(Theme.font(16, .semibold))
                    .foregroundStyle(Theme.ink)
                    .lineLimit(1)
                Text(url.absoluteString)
                    .font(Theme.font(14))
                    .foregroundStyle(Theme.muted.opacity(0.8))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 6)
            SongsCapsuleButton(title: "Pair a Mac", tint: Theme.honeyTint, textColor: Theme.honeyText) { state.showPairing = true }
                .accessibilityIdentifier("link-pair")
        }
        .frame(minHeight: 48)
        .listRowBackground(Theme.card)
    }
}
