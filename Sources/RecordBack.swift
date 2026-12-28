import AppKit
import SwiftUI

/// How the record turns over to its back (the queue, the album or Recents) and back again. Q turns it sideways like a
/// sleeve, and a swipe turns it up and down under the fingers, which hold it part of the way until they lift. A swipe
/// either way turns it over, and either way turns it back, and the record turns the way that the fingers go.
final class RecordTurn: ObservableObject {
    enum Axis { case sideways, upDown }

    /// The swipe that the hints and the shortcuts name for turning the record over, as a slide up turns the iPhone's
    /// record over to its track list, and the one that they name for turning it back. The other way works too, for the
    /// people who learned it before.
    static let openSwipe = "swipe ↑"
    static let closeSwipe = "swipe ↓"

    @Published var axis = Axis.sideways
    /// Up and down, the record turns over with its bottom edge coming up towards the eye, as fingers going up turn it,
    /// or with its top edge coming down when this is false. A turn back runs the same way backwards.
    @Published var rises = true
    /// How far the fingers of a swipe hold the record turned, from 0 for the front to 1 for the back, until they lift.
    @Published var held: Double?
    /// The spring that finishes a swipe at the speed of the fingers, while it runs.
    @Published var release: Animation?
    /// Counts the releases, so that only the last one clears `release` when its spring is done.
    var releases = 0
}

/// What a swipe on the record turns it over to.
enum RecordBackSide: String {
    case queue
    case album
}

/// The gestures and keys of the record, which its hints list while the pointer rests on it.
struct RecordHints: Equatable {
    /// What a swipe shows on the back of the record ("queue", "album" or "recents"), nil with nothing there.
    var back: String?
    /// The arrows and the numbers move the song.
    var seek = false
    /// A double click and 0 start the song over.
    var restart = false
}

/// The album of a song that was opened alone: the songs in the song's folder that carry the same album name. The back
/// of the record shows them in place of a queue of one song, as the iPhone's record shows the album of a song played
/// on its own.
struct SongAlbum: Equatable {
    var name: String
    var artist: String?
    var folder: URL
    var songs: [QueueItem]
    /// The file of the song that the album was found for.
    var file: URL
    /// The artist's Singles or Live, whose songs come from several albums.
    var shelf: AlbumShelf? = nil

    /// The album of `file`. A song of the music folders in Settings > Library gets its album as Albums groups it, by its
    /// tags and in the order of its tracks. Any other song gets the audio files beside it with the same album name, in
    /// Finder's order. Nil for a song without an album name or alone in its album, and for more than 60 songs, which
    /// is a collection rather than an album.
    static func find(for file: URL) async -> SongAlbum? {
        guard file.isFileURL else { return nil }
        // A song whose tags weren't read yet is grouped under its folder's name, or alone while the tags of the rest of
        // its album aren't read, and its folder is read instead.
        if let album = await MacAlbums.album(of: file), !album.untagged, album.songs.count > 1 {
            guard album.songs.count <= 60 else { return nil }
            let opened = realPath(file.path)
            var items: [QueueItem] = []
            for song in album.songs {
                // The song that plays keeps the path it was opened by, which can go through a link to the folder.
                let url = realPath(song.url.path) == opened ? file : song.url
                var item = QueueItem(url: url, cached: nil, folder: url.deletingLastPathComponent())
                item.apply(await QueueItem.details(url))
                items.append(item)
            }
            return SongAlbum(name: album.title, artist: album.artist, folder: file.deletingLastPathComponent(), songs: items, file: file,
                             shelf: album.shelf)
        }
        let folder = file.deletingLastPathComponent()
        let keys: [URLResourceKey] = [.isRegularFileKey, .contentTypeKey]
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])) ?? []
        let songs = files.filter { url in
            guard let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true, let type = values.contentType else { return false }
            return type.conforms(to: .audio) || type.conforms(to: .movie)
        }
        .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        guard songs.count > 1, songs.count <= 60, let mine = await QueueItem.details(file), let name = mine.album else { return nil }
        var items: [QueueItem] = []
        for song in songs {
            guard let details = song == file ? mine : await QueueItem.details(song), details.album == name else { continue }
            var item = QueueItem(url: song, cached: nil, folder: folder)
            item.apply(details)
            items.append(item)
        }
        guard items.count > 1 else { return nil }
        return SongAlbum(name: name, artist: mine.artist, folder: folder, songs: items, file: file)
    }

    static func == (a: SongAlbum, b: SongAlbum) -> Bool {
        a.name == b.name && a.artist == b.artist && a.file == b.file && a.songs.map(\.url) == b.songs.map(\.url)
    }
}

/// The album of a song opened alone, on the back of the record: its name and the songs in it, with the one that plays
/// in honey. A click plays the album from that song and turns the record back, as a tap on the iPhone's track list
/// does. ↑ and ↓ move the highlight and Return plays it.
struct AlbumView: View {
    let album: SongAlbum
    /// The file that plays.
    let current: URL?
    /// The song that Return plays.
    var selection: UUID?
    let palette: Palette
    var compact = false
    let play: (Int) -> Void
    let close: () -> Void
    /// Where the list is in the window, or nil once it is gone.
    var frame: (CGRect?) -> Void = { _ in }
    /// Room at the start of the title row, for the ✕ of the card in its corner.
    var headerInset: CGFloat = 0
    /// Edit Tags… in a song's menu: the song alone, or Edit Album Tags… for every song of the album.
    var editTags: ((Int?) -> Void)? = nil

    @Environment(\.renderingPreview) private var renderingPreview
    @Environment(\.cornerLabelsShown) private var labelsShown
    @State private var closeHovered = false
    @State private var hovered: UUID?

    private var summary: String {
        let minutes = Int((album.songs.compactMap(\.duration).reduce(0, +) / 60).rounded())
        return "\(album.songs.count) songs" + (minutes > 0 ? " · \(minutes) min" : "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(album.name)
                    .font(.system(size: 14, weight: .bold, design: .rounded))
                    .foregroundStyle(palette.ink)
                    .lineLimit(1)
                    // Beside the record, the pill of Close album is as wide as the list, and the name steps aside too.
                    .opacity(compact && (closeHovered || labelsShown) ? 0 : 1)
                    .animation(.easeOut(duration: 0.15), value: closeHovered || labelsShown)
                Text(summary)
                    .font(.system(size: 11, weight: .medium, design: .rounded))
                    .foregroundStyle(palette.muted)
                    .monospacedDigit()
                    .lineLimit(1)
                    .fixedSize()
                    // The pill of Close album opens over the count, which steps aside while it shows.
                    .opacity(closeHovered || labelsShown ? 0 : 1)
                    .animation(.easeOut(duration: 0.15), value: closeHovered || labelsShown)
                Spacer(minLength: 0)
                // The album and its artist on other sites, which the pill of Close album covers too.
                if !albumSubjects.isEmpty {
                    OpenInButton(palette: palette, library: true) { albumSubjects }
                        .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }
                        .opacity(closeHovered || labelsShown ? 0 : 1)
                        .animation(.easeOut(duration: 0.15), value: closeHovered || labelsShown)
                }
                Color.clear.frame(width: 20, height: 20)
            }
            .overlay(alignment: .trailing) {
                RoundButton(symbol: "xmark", help: "Close the album (esc)", label: "Close album", key: "esc", gesture: RecordTurn.closeSwipe,
                            palette: palette, action: close)
                    .onHover { closeHovered = $0 }
            }
            .padding(.horizontal, 4)
            .padding(.leading, headerInset)
            if renderingPreview {
                // ImageRenderer draws no list, so `--render` gets the rows stacked.
                VStack(spacing: 0) { ForEach(Array(album.songs.prefix(compact ? 6 : 8).enumerated()), id: \.element.id) { row($1, at: $0) } }
                    .frame(maxHeight: .infinity, alignment: .top)
            } else {
                ScrollViewReader { reader in
                    List {
                        ForEach(Array(album.songs.enumerated()), id: \.element.id) { index, song in
                            row(song, at: index)
                                .id(song.id)
                                .listRowInsets(EdgeInsets())
                                .listRowSeparator(.hidden)
                        }
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                    .environment(\.defaultMinListRowHeight, 20)
                    .onAppear {
                        if let playing = album.songs.first(where: { $0.url == current })?.id { reader.scrollTo(playing, anchor: .center) }
                    }
                    .onChange(of: selection) { _, id in
                        guard let id else { return }
                        withAnimation(.easeOut(duration: 0.15)) { reader.scrollTo(id) }
                    }
                }
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame($0) }
                .onDisappear { frame(nil) }
            }
            if editTags != nil { keys.padding(.horizontal, 4) }
        }
    }

    /// The keys of the list, with ⌘I for the tags of the highlighted song, or of the album with none highlighted.
    private var keys: some View {
        HStack(spacing: 4) {
            Keycap(text: "↩", palette: palette, small: true)
            Text("play").padding(.trailing, 4)
            Keycap(text: "⌘", palette: palette, small: true)
            Keycap(text: "I", palette: palette, small: true)
            Text("edit tags")
        }
        .font(.system(size: 10.5, weight: .medium, design: .rounded))
        .foregroundStyle(palette.muted)
        .fixedSize()
    }

    /// The album and its artist, for Open in. Singles and Live are Muskey's own shelves, which have only their artist.
    private var albumSubjects: [LinkSubject] {
        OpenIn.album(album.name, artist: album.artist ?? "", shelf: album.shelf != nil)
    }

    private func row(_ song: QueueItem, at index: Int) -> some View {
        let lit = hovered == song.id
        let openIn = lit && !OpenIn.item(song).isEmpty
        return Button { play(index) } label: {
            SongRow(song: song, playing: song.url == current, compact: compact, accessoryHidden: openIn, accessoryWidth: 20, palette: palette)
                .padding(.vertical, 1)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(palette.ink.opacity(song.id == selection ? (lit ? 0.16 : 0.12) : lit ? 0.07 : 0)))
        }
        .buttonStyle(.plain)
        .overlay(alignment: .trailing) {
            if openIn {
                OpenInButton(file: song.file, palette: palette, library: true) { OpenIn.item(song) }
                    .padding(.trailing, 4)
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.12), value: openIn)
        .onHover { inside in
            hovered = inside ? song.id : (hovered == song.id ? nil : hovered)
            // The links that the file keeps, for the right-click menu.
            if inside, let file = song.file?.path { Task.detached(priority: .utility) { _ = await SourceLinkFiles.shared.read(file) } }
        }
        .contextMenu {
            Button("Play") { play(index) }
            let openIn = OpenIn.item(song)
            if !openIn.isEmpty {
                Divider()
                OpenInLibraryMenu { OutLinkMenu.places(openIn, song.file) }
                OpenInMenu(subjects: openIn, places: { OutLinkMenu.places(openIn, song.file) })
            }
            if let editTags, song.file != nil {
                Divider()
                Button("Edit Tags…") { editTags(index) }
                Button("Edit Album Tags…") { editTags(nil) }
            }
        }
    }
}

/// The side of the HUD that turns over to the back of the record, turned the way that `turn` says and held by the
/// fingers of a swipe. Only this view follows the swipe, so the rest of the HUD isn't drawn again while it goes on.
struct RecordFlip<Front: View, Back: View>: View {
    @ObservedObject var turn: RecordTurn
    let flipped: Bool
    /// Where the side is, in the window, for the swipes that start over it.
    var frame: (CGRect?) -> Void = { _ in }
    @ViewBuilder var front: Front
    @ViewBuilder var back: Back

    var body: some View {
        FlipCard(flipped: flipped, axis: turn.axis, rises: turn.rises, held: turn.held, release: turn.release) { front } back: { back }
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame($0) }
            .onDisappear { frame(nil) }
    }
}

extension NSScrollView {
    /// The content can move further towards its end, or towards its start, which a swipe that turns the record back
    /// waits for.
    func canScroll(towardsEnd: Bool) -> Bool {
        guard let document = documentView else { return false }
        let visible = contentView.bounds
        let height = document.frame.height
        // A flipped document starts at its top, where its y is 0. A list can rest a few points from its edge.
        let slack: CGFloat = 4
        let start = document.isFlipped ? visible.minY > -contentInsets.top + slack : visible.maxY < height + contentInsets.top - slack
        let end = document.isFlipped ? visible.maxY < height + contentInsets.bottom - slack : visible.minY > -contentInsets.bottom + slack
        return towardsEnd ? end : start
    }
}
