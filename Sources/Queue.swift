import AppKit
import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

/// A song in the queue: a file, or a link that is downloaded once it plays.
struct QueueItem: Identifiable, Equatable {
    let id = UUID()
    /// A file moves when its tags are edited, and keeps its place in the queue.
    var url: URL
    var title: String
    var artist: String?
    var album: String?
    var duration: Double?
    var artwork: NSImage?
    /// The key and the tempo, from the keys Muskey remembers or a short listen of the file in the background.
    var key: DetectedKey?
    var bpm: Double?
    /// The details were read from the file, so they aren't read again.
    var read = false
    /// The key and the tempo were looked for.
    var analysed = false
    /// The folder that the song was opened from. In Recents, a row for a whole folder has its own URL here.
    var folder: URL?
    /// Recents shows a folder's song count and artist under its name, in place of the artist.
    var detail: String?

    init(url: URL, cached: FilePlayer.Song?, folder: URL? = nil) {
        self.url = url
        self.folder = folder
        // A link to a file is named by the file, and a page by its site until it is downloaded.
        title = url.isFileURL ? url.deletingPathExtension().lastPathComponent
            : SongName.link(url) ?? (url.host() ?? url.absoluteString).replacingOccurrences(of: "www.", with: "")
        if let cached { apply(cached: cached) }
    }

    /// The file that plays: the file itself, or the download of a link once it is downloaded.
    var file: URL? { url.isFileURL ? url : downloaded.map { URL(fileURLWithPath: $0) } }
    private var downloaded: String?

    mutating func apply(cached song: FilePlayer.Song) {
        downloaded = song.path
        // Without the extension of a media file, as Now Playing's title of the same song is read.
        if let title = song.title { self.title = SongName.title(title) }
        artist = song.artist ?? artist
        album = song.album ?? album
        if artwork == nil, let path = song.artwork { artwork = NSImage(contentsOfFile: path) }
        read = false
    }

    struct Details {
        var title: String?
        var artist: String?
        var album: String?
        var duration: Double?
        var artwork: NSImage?
    }

    mutating func apply(_ details: Details?) {
        read = true
        guard let details else { return }
        title = details.title ?? title
        artist = details.artist ?? artist
        album = details.album ?? album
        duration = details.duration ?? duration
        artwork = artwork ?? details.artwork
    }

    /// A row draws its cover at 30 points, and a queue of a folder holds up to 2000 rows, so each keeps a small copy
    /// of its cover instead of the megabyte that a file can carry, without the black bars of a video thumbnail. The
    /// cover at its full size is read with `cover(of:)`.
    static func thumbnail(_ data: Data) -> NSImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return NSImage(data: data) }
        func decode(_ pixels: Int) -> CGImage? {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: pixels,
                kCGImageSourceCreateThumbnailWithTransform: true,
            ]
            return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        }
        let trimmed = decode(800).flatMap { CoverTrim.filled($0, pixels: 400) }
        guard trimmed != nil || data.count > 60000, let small = trimmed ?? decode(400),
              let jpeg = NSBitmapImageRep(cgImage: small).representation(using: .jpeg, properties: [.compressionFactor: 0.85])
        else { return NSImage(data: data) }
        return NSImage(data: jpeg)
    }

    /// The cover that a file carries, at its full size.
    static func cover(of url: URL) async -> NSImage? {
        guard url.isFileURL else { return nil }
        let items = (try? await AVURLAsset(url: url).load(.commonMetadata)) ?? []
        guard let item = AVMetadataItem.metadataItems(from: items, withKey: AVMetadataKey.commonKeyArtwork, keySpace: .common).first,
              let data = try? await item.load(.dataValue)
        else { return nil }
        return NSImage(data: data)
    }

    /// The title, artist, album, length and cover that a file carries. A link has them once it is downloaded.
    /// A file without a title is named by `name`, or by its file without one: a download is named by its link.
    static func details(_ url: URL, name: String? = nil) async -> Details? {
        guard url.isFileURL else { return nil }
        let asset = AVURLAsset(url: url)
        let items = (try? await asset.load(.commonMetadata)) ?? []
        func string(_ key: AVMetadataKey) async -> String? {
            guard let item = AVMetadataItem.metadataItems(from: items, withKey: key, keySpace: .common).first else { return nil }
            let value = try? await item.load(.stringValue)
            return value?.isEmpty == false ? value : nil
        }
        var details = Details()
        details.title = await string(.commonKeyTitle).map(SongName.title)
        details.artist = await string(.commonKeyArtist)
        details.album = await string(.commonKeyAlbumName)
        if let seconds = try? await asset.load(.duration).seconds, seconds.isFinite, seconds > 0 { details.duration = seconds }
        if let item = AVMetadataItem.metadataItems(from: items, withKey: AVMetadataKey.commonKeyArtwork, keySpace: .common).first,
           let data = try? await item.load(.dataValue)
        {
            details.artwork = thumbnail(data)
        }
        // A file without a title is named after the file, and a name like `Artist - Title` gives both.
        if details.title == nil {
            let named = SongName.split(name ?? url.deletingPathExtension().lastPathComponent)
            if details.artist == nil, let artist = named.artist {
                details.artist = artist
                details.title = named.title
            } else if name != nil {
                details.title = name
            }
        }
        return details
    }

    static func == (a: QueueItem, b: QueueItem) -> Bool {
        a.id == b.id && a.title == b.title && a.artist == b.artist && a.album == b.album && a.duration == b.duration
            && a.artwork === b.artwork && a.key == b.key && a.bpm == b.bpm && a.read == b.read && a.analysed == b.analysed
            && a.detail == b.detail
    }

    /// The key and the tempo of a file, from 30 seconds of it a third of the way in, the part where most songs settle
    /// into their key. The octave of the tempo, which a slow song's eighth notes can double, is chosen from the whole
    /// song (`PerceivedTempo`), since the middle of a song is its loud, busy part and makes it seem faster. Read off the
    /// main thread.
    static func analyse(_ file: URL, duration: Double?) async -> (key: DetectedKey?, bpm: Double?) {
        let length = duration ?? 180
        let from = max(0, length * 0.33 - 5)
        let samples = await LoopSnap.excerpt(file, from: from, to: min(length, from + 30))
        guard samples.count > Int(LoopSnap.rate * 8) else { return (nil, nil) }
        let result = samples.withUnsafeBufferPointer { ek_key($0.baseAddress, UInt32($0.count), LoopSnap.rate, KeyAnalyzer.profile) }
        return (DetectedKey(result), await tempo(of: file, excerpt: samples))
    }

    /// The tempo that people tap along to: Essentia's tempo of the excerpt, at the octave that the whole song gives, or
    /// that the excerpt gives when the file can't be decoded whole.
    static func tempo(of file: URL, excerpt samples: [Float]) async -> Double? {
        guard let detected = TempoDetector.bpm(samples, sourceRate: LoopSnap.rate)?.bpm else { return nil }
        if let felt = await PerceivedTempo.estimate(file: file, detected: detected) { return felt.bpm }
        return PerceivedTempo.estimate(mono: samples, rate: LoopSnap.rate, detected: detected)?.bpm ?? detected
    }
}

/// The queue, on the back of the record side of the wide layout and on the back of the card. A click selects a
/// song, ⌘ and ⇧ add to the selection, a drag moves the selected songs, a double click plays one, ⌫ removes the
/// selection, and a sideways swipe on a song removes it (to the left) or plays it next (to the right).
struct QueueView: View {
    let songs: [QueueItem]
    let current: UUID?
    @Binding var selection: Set<UUID>
    let palette: Palette
    var compact = false
    let play: (UUID) -> Void
    let remove: (Set<UUID>) -> Void
    let move: (Set<UUID>, Int) -> Void
    let playNext: (UUID) -> Void
    let close: () -> Void
    /// Where the list is in the window, or nil once it is gone.
    var frame: (CGRect?) -> Void = { _ in }
    /// Room at the start of the title row, for the ✕ of the card in its corner.
    var headerInset: CGFloat = 0

    @Environment(\.colorScheme) private var scheme
    @Environment(\.renderingPreview) private var renderingPreview
    @Environment(\.cornerLabelsShown) private var labelsShown
    @State private var closeHovered = false
    /// The row under the pointer, which shows its ↗ in place of its key and tempo.
    @State private var hovered: UUID?
    private var closeOpen: Bool { closeHovered || labelsShown }

    private var total: Double { songs.compactMap(\.duration).reduce(0, +) }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("Queue")
                    .font(.system(size: 14, weight: .bold, design: .rounded))
                    .foregroundStyle(palette.ink)
                Text(summary)
                    .font(.system(size: 11, weight: .medium, design: .rounded))
                    .foregroundStyle(palette.muted)
                    .monospacedDigit()
                    .lineLimit(1)
                    .fixedSize()
                    // The pill of Close queue opens over the count, which steps aside while it shows.
                    .opacity(closeOpen ? 0 : 1)
                    .animation(.easeOut(duration: 0.15), value: closeOpen)
                Spacer(minLength: 0)
                Color.clear.frame(width: 20, height: 20)
            }
            .overlay(alignment: .trailing) {
                RoundButton(symbol: "xmark", help: "Close the queue (Q)", label: "Close queue", key: "Q", gesture: RecordTurn.closeSwipe, palette: palette, action: close)
                    .onHover { closeHovered = $0 }
            }
            .padding(.horizontal, 4)
            .padding(.leading, headerInset)
            if songs.isEmpty {
                Text("Drop songs here to add them")
                    .font(.system(size: 12, weight: .medium, design: .rounded))
                    .foregroundStyle(palette.muted)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if renderingPreview {
                // ImageRenderer draws no list, so `--render` gets the rows stacked.
                VStack(spacing: 2) { ForEach(songs) { row($0) } }
                    .frame(maxHeight: .infinity, alignment: .top)
            } else {
                list
            }
        }
    }

    private var summary: String {
        // `12 songs · 47 minutes`, or `300 songs · 18 hours 4 minutes` for a long playlist.
        return "\(songs.count) song\(songs.count == 1 ? "" : "s")" + (total > 0 ? " · \(ListLength.words(minutes: ListLength.minutes(total)))" : "")
    }

    private var list: some View {
        List(selection: $selection) {
            ForEach(songs) { song in
                row(song)
                    .tag(song.id)
                    .listRowInsets(EdgeInsets(top: 1, leading: 2, bottom: 1, trailing: 2))
                    .listRowSeparator(.hidden)
                    .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                        Button(role: .destructive) { remove([song.id]) } label: { Label("Remove", systemImage: "trash") }
                    }
                    .swipeActions(edge: .leading, allowsFullSwipe: true) {
                        Button { playNext(song.id) } label: { Label("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward") }
                            .tint(StripColors.solid(.honey, scheme).fill)
                    }
            }
            .onMove { from, to in
                let ids = Set(from.map { songs[$0].id })
                move(ids, to)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .environment(\.defaultMinListRowHeight, compact ? 34 : 38)
        .contextMenu(forSelectionType: UUID.self) { ids in
            if let id = ids.first, ids.count == 1 {
                Button("Play") { play(id) }
                Button("Play Next") { playNext(id) }
                if let song = songs.first(where: { $0.id == id }) {
                    let openIn = OpenIn.item(song)
                    if !openIn.isEmpty {
                        Divider()
                        OpenInLibraryMenu { OutLinkMenu.places(openIn, song.file) }
                        OpenInMenu(subjects: openIn, places: { OutLinkMenu.places(openIn, song.file) })
                        Divider()
                    }
                }
            }
            Button(ids.count > 1 ? "Remove \(ids.count) Songs" : "Remove", role: .destructive) { remove(ids) }
        } primaryAction: { ids in
            if let id = ids.first { play(id) }
        }
        .onDeleteCommand { remove(selection) }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame($0) }
        .onDisappear { frame(nil) }
    }

    private func row(_ song: QueueItem) -> some View {
        let lit = hovered == song.id && !OpenIn.item(song).isEmpty
        return SongRow(song: song, playing: song.id == current, waiting: !song.analysed, compact: compact, accessoryHidden: lit, accessoryWidth: 20, palette: palette)
            .overlay(alignment: .trailing) {
                if lit {
                    OpenInButton(file: song.file, palette: palette, library: true) { OpenIn.item(song) }
                        .padding(.trailing, 4)
                        .transition(.opacity)
                }
            }
            .animation(.easeOut(duration: 0.12), value: lit)
            .onHover { inside in
                hovered = inside ? song.id : (hovered == song.id ? nil : hovered)
                // The links that the file keeps, for the right-click menu.
                if inside, let file = song.file?.path { Task.detached(priority: .utility) { _ = await SourceLinkFiles.shared.read(file) } }
            }
    }
}

/// A song in the queue or in the recents: the cover, the title and artist, and the key and tempo on the right.
struct SongRow: View {
    let song: QueueItem
    var playing = false
    /// The key and the tempo are still looked for, which a small spinner shows.
    var waiting = false
    var compact = false
    /// The remove button of Recents takes the place of the key and the tempo while the pointer is over the row.
    var accessoryHidden = false
    /// The width that the key and the tempo keep for the buttons that take their place, so the title doesn't run under
    /// them.
    var accessoryWidth: CGFloat = 0
    let palette: Palette
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: 8) {
            ZStack {
                if let artwork = song.artwork {
                    Image(nsImage: artwork).resizable().aspectRatio(contentMode: .fill)
                } else {
                    palette.ink.opacity(0.1)
                    Image(systemName: isFolder ? "folder.fill" : "music.note").font(.system(size: 11, weight: .semibold)).foregroundStyle(palette.muted)
                }
                if isFolder, song.artwork != nil {
                    // A folder's row shows the cover of its first song, marked as a folder in its corner.
                    Image(systemName: "folder.fill")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(2.5)
                        .background(Circle().fill(.black.opacity(0.55)))
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                        .padding(1.5)
                }
                if playing {
                    Color.black.opacity(0.35)
                    Image(systemName: "waveform").font(.system(size: 11, weight: .bold)).foregroundStyle(.white)
                }
            }
            .frame(width: compact ? 28 : 30, height: compact ? 28 : 30)
            .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
            VStack(alignment: .leading, spacing: 1) {
                Text(song.title)
                    .font(.system(size: 12, weight: playing ? .heavy : .bold, design: .rounded))
                    .foregroundStyle(playing ? StripColors.text(.honey, scheme) : palette.ink)
                if let artist = song.detail ?? song.artist {
                    Text(artist)
                        .font(.system(size: 10.5, weight: .medium, design: .rounded))
                        .foregroundStyle(palette.muted)
                }
            }
            .lineLimit(1)
            .truncationMode(.tail)
            Spacer(minLength: 2)
            VStack(alignment: .trailing, spacing: 1) {
                if let key = song.key {
                    Text(key.short)
                        .font(.system(size: 10.5, weight: .heavy, design: .rounded))
                        .foregroundStyle(palette.ink.opacity(0.85))
                }
                if let bpm = song.bpm {
                    Text("\(Int(bpm.rounded()))")
                        .font(.system(size: 9.5, weight: .semibold, design: .rounded))
                        .foregroundStyle(palette.muted)
                        .monospacedDigit()
                } else if waiting {
                    ProgressView().controlSize(.mini).scaleEffect(0.6).frame(width: 12, height: 10)
                }
            }
            .opacity(accessoryHidden ? 0 : 1)
            .frame(minWidth: accessoryWidth, alignment: .trailing)
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 2)
        .contentShape(Rectangle())
        .help(isFolder ? song.url.path : [song.title, song.artist, song.album].compactMap { $0 }.joined(separator: " · "))
    }

    /// A row of Recents for a whole folder, whose URL is the folder itself.
    private var isFolder: Bool { song.folder == song.url }
}

/// The trash that clears Recents, in the title row of the list on the record and of the library's Recents. It takes two
/// clicks: the first turns it red and names what goes, and a second one within three seconds clears the list. A single
/// click on it, next to the ✕ that closes the list, used to clear every song at once.
struct ClearRecentsButton: View {
    let count: Int
    let palette: Palette
    let action: () -> Void
    @State private var armed = false
    @State private var disarm: DispatchWorkItem?

    var body: some View {
        RoundButton(symbol: "trash", help: "Remove every song from Recents",
                    label: armed ? "Clear \(count) \(count == 1 ? "song" : "songs")" : "Clear recents",
                    tint: armed ? .red : nil, palette: palette) {
            disarm?.cancel()
            guard armed else {
                armed = true
                let work = DispatchWorkItem { armed = false }
                disarm = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: work)
                return
            }
            armed = false
            action()
        }
    }
}

/// The songs that Muskey Player played last, on the back of the record while nothing plays. A click plays a song, and
/// so does Return, on the song that ↑ and ↓ highlight. A song is removed by the ✕ that shows over its row, a swipe to
/// the left, or Delete on the highlighted song, and the trash in the title row clears them all.
struct RecentsView: View {
    let songs: [QueueItem]
    /// The song that Return plays.
    var selection: UUID?
    let palette: Palette
    var compact = false
    let play: (QueueItem) -> Void
    let add: (QueueItem) -> Void
    let remove: (QueueItem) -> Void
    let clear: () -> Void
    let close: () -> Void
    /// Where the list is in the window, or nil once it is gone.
    var frame: (CGRect?) -> Void = { _ in }
    /// Room at the start of the title row, for the ✕ of the card in its corner.
    var headerInset: CGFloat = 0
    /// Albums shows the list under its own title row, with the keys in its hints.
    var showsHeader = true
    /// Edit Tags… in a row's menu, for a song with a file.
    var editTags: ((QueueItem) -> Void)? = nil

    @Environment(\.renderingPreview) private var renderingPreview
    @State private var hovered: UUID?
    @State private var removeHovered = false
    /// The row drawn as hovered in `--render`, which has no pointer.
    @MainActor static var previewHover: UUID?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("Recents")
                    .font(.system(size: 14, weight: .bold, design: .rounded))
                    .foregroundStyle(palette.ink)
                    .fixedSize()
                Spacer(minLength: 0)
                // The card has room for the keys of the list where the queue shows its count, but not for Delete, which
                // the ✕ over each row stands in for.
                if !compact {
                    HStack(spacing: 8) {
                        keys(remove: false)
                        tagsKey
                    }
                    .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }
                    .padding(.trailing, 6)
                }
                Color.clear.frame(width: 46, height: 20)
            }
            .overlay(alignment: .trailing) {
                HStack(spacing: 6) {
                    ClearRecentsButton(count: songs.count, palette: palette, action: clear)
                    RoundButton(symbol: "xmark", help: "Close the recents", label: "Close recents", gesture: RecordTurn.closeSwipe, palette: palette, action: close)
                }
            }
            .padding(.horizontal, 4)
            .padding(.leading, headerInset)
            .modifier(ShownIf(shown: showsHeader))
            if renderingPreview {
                // ImageRenderer draws no scroll view, so `--render` gets the rows stacked.
                VStack(spacing: 0) { ForEach(songs.prefix(compact ? 5 : 6)) { row($0) } }
                    .frame(maxHeight: .infinity, alignment: .top)
            } else {
                ScrollViewReader { reader in
                    // A list, for the swipe to the left that removes a song.
                    List {
                        ForEach(songs) { song in
                            row(song)
                                .id(song.id)
                                .listRowInsets(EdgeInsets())
                                .listRowSeparator(.hidden)
                                .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                    Button(role: .destructive) { remove(song) } label: { Label("Remove", systemImage: "trash") }
                                }
                        }
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                    .environment(\.defaultMinListRowHeight, 20)
                    // ↑ and ↓ keep the highlighted song in sight.
                    .onChange(of: selection) { _, id in
                        guard let id else { return }
                        withAnimation(.easeOut(duration: 0.15)) { reader.scrollTo(id) }
                    }
                }
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame($0) }
                .onDisappear { frame(nil) }
            }
            // Beside the record, the column is too narrow for them next to the title, and ⌘I goes on a second row
            // when the first one fills it.
            if compact {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        keys(remove: true)
                        tagsKey
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        keys(remove: true)
                        tagsKey
                    }
                }
                .padding(.horizontal, 4)
            }
        }
    }

    private func keys(remove: Bool) -> some View {
        HStack(spacing: 4) {
            Keycap(text: "↩", palette: palette, small: true)
            Text("play")
            if remove {
                Keycap(text: "⌫", palette: palette, small: true).padding(.leading, 4)
                Text("remove")
            }
        }
        .font(.system(size: 10.5, weight: .medium, design: .rounded))
        .foregroundStyle(palette.muted)
        .fixedSize()
    }

    /// ⌘I, for the tags of the highlighted song.
    @ViewBuilder private var tagsKey: some View {
        if editTags != nil {
            HStack(spacing: 4) {
                Keycap(text: "⌘", palette: palette, small: true)
                Keycap(text: "I", palette: palette, small: true)
                Text("edit tags")
            }
            .font(.system(size: 10.5, weight: .medium, design: .rounded))
            .foregroundStyle(palette.muted)
            .fixedSize()
        }
    }

    private func lit(_ song: QueueItem) -> Bool {
        hovered == song.id || (renderingPreview && Self.previewHover == song.id)
    }

    private func row(_ song: QueueItem) -> some View {
        Button { play(song) } label: {
            SongRow(song: song, compact: compact, accessoryHidden: lit(song), accessoryWidth: OpenIn.item(song).isEmpty ? 20 : 42, palette: palette)
                .padding(.vertical, 1)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(palette.ink.opacity(song.id == selection ? (lit(song) ? 0.16 : 0.12) : lit(song) ? 0.07 : 0)))
        }
        .buttonStyle(.plain)
        // In the place of the key and the tempo, inside the hover of the row so it stays while the pointer is on it.
        .overlay(alignment: .trailing) {
            if lit(song) {
                HStack(spacing: 2) {
                    if !OpenIn.item(song).isEmpty {
                        OpenInButton(file: song.file, palette: palette, library: true) { OpenIn.item(song) }
                    }
                    removeButton(song)
                }
                .padding(.trailing, 7)
                .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.12), value: lit(song))
        .onHover { inside in
            hovered = inside ? song.id : (hovered == song.id ? nil : hovered)
            // The links that the file keeps, for the right-click menu.
            if inside, let file = song.file?.path { Task.detached(priority: .utility) { _ = await SourceLinkFiles.shared.read(file) } }
        }
        .contextMenu {
            Button("Play") { play(song) }
            Button("Add to Queue") { add(song) }
            if let editTags, song.file != nil {
                Button("Edit Tags…") { editTags(song) }
            }
            let openIn = OpenIn.item(song)
            if !openIn.isEmpty {
                Divider()
                OpenInLibraryMenu { OutLinkMenu.places(openIn, song.file) }
                OpenInMenu(subjects: openIn, places: { OutLinkMenu.places(openIn, song.file) })
            }
            Divider()
            Button("Remove from Recents") { remove(song) }
        }
    }

    private func removeButton(_ song: QueueItem) -> some View {
        Button { remove(song) } label: {
            Image(systemName: "xmark")
                .font(.system(size: 8.5, weight: .bold))
                .foregroundStyle(removeHovered ? palette.ink : palette.muted)
                .frame(width: 20, height: 20)
                .background(Circle().fill(palette.ink.opacity(removeHovered ? 0.16 : 0.08)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { removeHovered = $0 }
        .help("Remove from Recents")
    }
}

/// Turns a view over around its vertical axis like a record sleeve: the front until it is edge on, then the back,
/// drawn the right way round. With Reduce Motion on, the two crossfade.
struct FlipCard<Front: View, Back: View>: View {
    let flipped: Bool
    /// Q turns the record sideways, and a swipe turns it up and down.
    var axis = RecordTurn.Axis.sideways
    /// Up and down, the bottom edge comes up towards the eye as the record turns over, or the top edge comes down.
    var rises = true
    /// How far the fingers of a swipe hold the record turned, from 0 for the front to 1 for the back. The record
    /// follows them without an animation, and turns the rest of the way with `release` once they lift.
    var held: Double? = nil
    var release: Animation? = nil
    @ViewBuilder var front: Front
    @ViewBuilder var back: Back
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var progress: Double { held ?? (flipped ? 1 : 0) }

    var body: some View {
        if reduceMotion {
            let backShown = progress > 0.5
            front
                .opacity(backShown ? 0 : 1)
                .overlay { back.opacity(backShown ? 1 : 0) }
                .animation(.easeOut(duration: 0.15), value: backShown)
        } else {
            Turn(angle: progress * 180, axis: axis, rises: rises, front: front, back: back)
                .animation(held != nil ? nil : release ?? FlipCard.turn, value: progress)
        }
    }

    /// The turn of the queue: short, since Q opens it many times, and without a bounce.
    static var turn: Animation { .smooth(duration: 0.38) }
}

/// The turn itself. The front keeps its place in the layout, and the back is laid over it, so both sides have the
/// size of the front.
private struct Turn<Front: View, Back: View>: View, Animatable {
    var angle: Double
    let axis: RecordTurn.Axis
    let rises: Bool
    let front: Front
    let back: Back
    var animatableData: Double {
        get { angle }
        set { angle = newValue }
    }

    var body: some View {
        let backShown = angle > 90
        // At rest neither side is rotated, so the list of the queue takes clicks and scrolls where it is drawn.
        let turning = angle > 0 && angle < 180
        // Sideways the right edge comes towards the eye. Up and down the bottom edge comes up towards the eye, as if the
        // fingers pushed it up, or the top edge comes down. At rest the sign changes nothing, so a turn back can go
        // the other way.
        let around: (x: CGFloat, y: CGFloat, z: CGFloat) = axis == .sideways ? (0, 1, 0) : (1, 0, 0)
        let sign: Double = axis == .upDown && !rises ? -1 : 1
        front
            .opacity(backShown ? 0 : 1)
            .allowsHitTesting(!backShown)
            .overlay {
                back
                    .opacity(backShown ? 1 : 0)
                    .allowsHitTesting(backShown)
                    .rotation3DEffect(.degrees(turning ? 180 : 0), axis: around)
            }
            .rotation3DEffect(.degrees(turning ? sign * angle : 0), axis: around, perspective: 0.4)
    }
}

/// Where a drop lands, from the two zones that a drag of songs over the HUD shows.
enum DropZone: Equatable {
    case playNow
    case add
    /// The add zone with ⌥ held: the songs go right after the song that plays.
    case addNext
}

/// The two zones that cover the HUD while songs are dragged over it: Play Now on the left, which replaces the queue,
/// and Add to Queue on the right, which adds them at its end, or after the song that plays with ⌥ held. With no queue
/// to add to (`zone` nil), Play Now alone covers the HUD.
struct DropZones: View {
    let zone: DropZone?
    let palette: Palette
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: 12) {
            if let zone {
                tile("Play Now", symbol: "play.fill", detail: "replaces the queue", hot: zone == .playNow)
                tile(zone == .addNext ? "Play Next" : "Add to Queue", symbol: zone == .addNext ? "text.line.first.and.arrowtriangle.forward" : "plus",
                     hot: zone == .add || zone == .addNext, hint: true)
            } else {
                tile("Play Now", symbol: "play.fill", hot: true)
            }
        }
        .padding(16)
        .allowsHitTesting(false)
    }

    /// A zone over the blurred HUD: dark and translucent, and amber with the drag over it, so the HUD still shows
    /// through both.
    private func tile(_ title: String, symbol: String, detail: String? = nil, hot: Bool, hint: Bool = false) -> some View {
        let amber = StripColors.solid(.honey, scheme).fill
        // The darker amber of the light scheme's chips reads on the pale zone; the bright one reads on the dark zone.
        let text = hot ? (scheme == .dark ? amber : StripColors.text(.honey, scheme)) : palette.ink
        return VStack(spacing: 7) {
            Image(systemName: symbol)
                .font(.system(size: 24, weight: .bold))
            Text(title)
                .font(.system(size: 16, weight: .heavy, design: .rounded))
            if let detail {
                Text(detail)
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .foregroundStyle(palette.muted)
            }
            if hint {
                HStack(spacing: 4) {
                    Keycap(text: "⌥", palette: palette, small: true)
                    Text("play next")
                }
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .foregroundStyle(palette.muted)
                .opacity(zone == .addNext ? 0 : 1)
            }
        }
        .foregroundStyle(text)
        .shadow(color: .black.opacity(scheme == .dark ? 0.35 : 0), radius: 4)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(hot ? amber.opacity(scheme == .dark ? 0.16 : 0.34) : (scheme == .dark ? Color.black.opacity(0.3) : Color.white.opacity(0.5)))
                .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(hot ? amber.opacity(0.9) : palette.ink.opacity(0.35), style: StrokeStyle(lineWidth: 2, dash: [6, 5])))
        }
        .animation(.easeOut(duration: 0.1), value: hot)
    }
}

/// Songs dragged over the HUD. While the queue has songs, the left half plays them now and the right half adds them
/// to the queue, after the song that plays with ⌥ held. With an empty queue, a drop anywhere plays them.
struct SongDrop: DropDelegate {
    let model: HUDModel
    static let types: [UTType] = [.fileURL, .url, .plainText]

    func validateDrop(info: DropInfo) -> Bool { info.hasItemsConforming(to: Self.types) }

    func dropEntered(info: DropInfo) {
        model.dropTargeted = true
        place(info)
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        place(info)
        return DropProposal(operation: .copy)
    }

    func dropExited(info _: DropInfo) {
        model.dropTargeted = false
        model.dropZone = nil
    }

    func performDrop(info: DropInfo) -> Bool {
        let zone = model.dropZone
        model.dropTargeted = false
        model.dropZone = nil
        let providers = info.itemProviders(for: Self.types)
        guard !providers.isEmpty else { return false }
        let model = model
        Task { @MainActor in
            var urls: [URL] = []
            // In the order they were dragged, which is the order they play in.
            for provider in providers {
                if let song = await Self.load(provider) { urls.append(song.url) }
            }
            guard !urls.isEmpty else { return }
            switch zone {
            case .add: model.onAdd(urls, false)
            case .addNext: model.onAdd(urls, true)
            case .playNow, nil: model.onOpen(urls)
            }
        }
        return true
    }

    private func place(_ info: DropInfo) {
        guard !model.queue.isEmpty, !model.otherPlayer else { return model.dropZone = nil }
        let width = model.glassFrame.width
        model.dropZone = info.location.x < width / 2 ? .playNow : NSEvent.modifierFlags.contains(.option) ? .addNext : .add
    }

    private static func load(_ provider: NSItemProvider) async -> DroppedSong? {
        await withCheckedContinuation { continuation in
            _ = provider.loadTransferable(type: DroppedSong.self) { result in
                continuation.resume(returning: try? result.get())
            }
        }
    }
}
