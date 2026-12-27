import SwiftUI

extension View {
    /// The dialogs that Delete and Remove ask first, over the songs face and the folders open on it. While a sheet
    /// covers the face, the sheet asks them instead, since only the view on top can show a dialog.
    func songsDeleteDialogs(state: SongsState, active: Bool = true) -> some View {
        modifier(SongsDeleteDialogs(state: state, active: active))
    }
}

extension SongsState {
    /// The words under the Remove dialog's title.
    static func unshareMessage(count: Int, mac: String) -> String {
        "\(mac) stops sharing this folder. Its \(count == 1 ? "1 song stays" : "\(spacedCount(count)) songs stay") on \(mac)."
    }
}

/// The copies that a Delete leaves, for the lines under its dialog's title: each album has a file of its own for a song,
/// so a song deleted from one album stays in the others.
struct KeptCopies: Equatable {
    /// Where a copy stays: another album, or a device when the copy is in the same album there.
    enum Place: Hashable {
        case album(String)
        case device(String)
    }

    /// The fewest places that hold a copy of every song that has one, the place with the most of them first.
    var places: [Place] = []
    /// How many of the deleted songs have a copy that stays.
    var count = 0
    /// The titles of the deleted songs that stay only as another version, such as a longer upload of the same live song,
    /// and where those are.
    var versions: [String] = []
    var versionPlaces: Set<Place> = []
    /// The titles of the deleted songs that have neither.
    var only: [String] = []

    /// Looks for a copy of each of `songs` among `others`, the songs that stay.
    init(of songs: [Song], among others: [Song], place: (_ copy: Song, _ song: Song) -> Place) {
        var byHash: [String: [Song]] = [:], byLink: [String: [Song]] = [:], byLength: [Int: [Song]] = [:]
        for other in others {
            if let hash = other.contentHash { byHash[hash, default: []].append(other) }
            if let link = other.sourceLink, !link.isEmpty { byLink[link, default: []].append(other) }
            if other.duration > 0 { byLength[Int(other.duration), default: []].append(other) }
        }
        var left: [Set<Place>] = []
        var rest: [Song] = []
        for song in songs {
            var near = song.contentHash.flatMap { byHash[$0] } ?? []
            if let link = song.sourceLink { near += byLink[link] ?? [] }
            if song.duration > 0 { for length in Int(song.duration) - 1 ... Int(song.duration) + 1 { near += byLength[length] ?? [] } }
            let found = Set(near.filter { Self.sameRecording(song, $0) }.map { place($0, song) })
            if found.isEmpty { rest.append(song) } else { left.append(found) }
        }
        count = left.count
        while !left.isEmpty {
            let songs = Dictionary(left.flatMap { $0 }.map { ($0, 1) }, uniquingKeysWith: +)
            guard let best = songs.max(by: { $0.value == $1.value ? Self.name($0.key) > Self.name($1.key) : $0.value < $1.value })?.key else { break }
            places.append(best)
            left.removeAll { $0.contains(best) }
        }
        // Every title of the library is cleaned up for this, so only when the dialog says something about copies. The
        // places that it names already come first.
        guard count > 0, !rest.isEmpty else {
            only = rest.map(\.title)
            return
        }
        let named = others.filter { places.contains(place($0, rest[0])) }
        let lists = [named, others].map { list in (songs: list, known: AlbumNames.Known(list.map { ($0.title, $0.artist) })) }
        for song in rest {
            let version = lists.lazy.compactMap { list in list.known.match((song.title, song.artist)).map { list.songs[$0] } }.first
            if let version {
                versions.append(song.title)
                versionPlaces.insert(place(version, song))
            } else {
                only.append(song.title)
            }
        }
    }

    /// The same recording: the same file, a download of the same page with the same length, or the same title, artist
    /// and length. Two downloads of different pages are different recordings, like a live version of the same song, so
    /// the dialog never promises a song that is only alike. A file that names no page can have the title of the video
    /// that it comes from, so a length that is equal to one frame of audio counts with a word of the title.
    static func sameRecording(_ a: Song, _ b: Song) -> Bool {
        if let hash = a.contentHash, hash == b.contentHash { return true }
        let known = a.duration > 0 && b.duration > 0, apart = abs(a.duration - b.duration)
        if let first = a.sourceLink, !first.isEmpty, let second = b.sourceLink, !second.isEmpty {
            // The songs of an album cut from one video have the same page, and differ by their lengths or titles.
            return first == second && (known && apart <= 2 || !known && AlbumNames.sameSong((a.title, a.artist), (b.title, b.artist)))
        }
        guard known, apart <= 1 else { return false }
        if AlbumNames.sameSong((a.title, a.artist), (b.title, b.artist)) { return true }
        return apart <= 0.025 && LyricsFinder.sameArtist(a.artist, b.artist) && !words(a.title).isDisjoint(with: words(b.title))
    }

    /// The words of a title that can tell songs apart: four letters or more, outside brackets, which hold the version, as in
    /// `(Remastered 1998)`.
    private static func words(_ title: String) -> Set<String> {
        let plain = title.replacing(#/[(\[][^)\]]*[)\]]/#, with: " ").lowercased().folding(options: .diacriticInsensitive, locale: nil)
        let common: Set = ["live", "from", "with", "feat", "video", "audio", "official", "remaster", "remastered", "version", "session", "sessions", "acoustic",
                           "that", "this", "your", "show"]
        return Set(plain.split { !$0.isLetter && $0 != "'" }.map(String.init).filter { $0.count >= 4 && !common.contains($0) })
    }

    private static func name(_ place: Place) -> String {
        switch place {
        case let .album(name), let .device(name): name
        }
    }

    /// `Copies of 11 songs stay in “Road Trip”. “Low Tide” and “Copper Sky” have no other copy.`, or nil when no copy
    /// of any song stays.
    var message: String? {
        guard count > 0 else { return nil }
        let total = count + versions.count + only.count
        let subject = if total == 1 { "Another copy stays" }
        else if count == total { total == 2 ? "Copies of both stay" : "Copies of all \(spacedCount(total)) stay" }
        else if count == 1 { "A copy of 1 song stays" }
        else { "Copies of \(spacedCount(count)) songs stay" }
        let albums = places.compactMap { if case let .album(name) = $0 { "“\(name)”" } else { nil } }
        let devices = places.compactMap { if case let .device(name) = $0 { name } else { nil } }
        let inAlbums = albums.count > 2 ? "in \(albums[0]) and \(albums.count - 1) other albums" : albums.isEmpty ? nil : "in " + albums.joined(separator: " and ")
        let onDevices = devices.isEmpty ? nil : "on " + devices.joined(separator: " and ")
        var lines = ["\(subject) \([inAlbums, onDevices].compactMap { $0 }.joined(separator: " and "))."]
        if !versions.isEmpty {
            let holder = switch versionPlaces.first {
            case let .album(name)? where versionPlaces.count == 1: "“\(name)” has"
            case let .device(name)? where versionPlaces.count == 1: "\(name) has"
            default: "Other albums have"
            }
            lines.append("\(holder) \(versions.count == 1 ? "another version" : "other versions") of \(Self.names(versions) ?? "\(spacedCount(versions.count)) songs").")
        }
        if !only.isEmpty {
            lines.append("\(Self.names(only) ?? "The other \(spacedCount(only.count)) songs") \(only.count == 1 ? "has" : "have") no other copy.")
        }
        return lines.joined(separator: " ")
    }

    /// `“Low Tide” and “Copper Sky”`, or nil for more than two titles.
    private static func names(_ titles: [String]) -> String? {
        titles.count > 2 ? nil : titles.map { "“\($0)”" }.joined(separator: " and ")
    }
}

/// Delete names the count and the places in its dialog, then the albums where a copy of the songs stays, and its button
/// names what goes. Remove says that the files
/// stay on the Mac.
private struct SongsDeleteDialogs: ViewModifier {
    let state: SongsState
    let active: Bool

    private var deleteShown: Binding<Bool> {
        Binding(get: { active && state.pendingDelete != nil }, set: { if !$0 { state.pendingDelete = nil } })
    }

    private var unshareShown: Binding<Bool> {
        Binding(get: { active && state.pendingUnshare != nil }, set: { if !$0 { state.pendingUnshare = nil } })
    }

    func body(content: Content) -> some View {
        content
            .confirmationDialog(state.pendingDelete.map { "Delete “\($0.name)”?" } ?? "", isPresented: deleteShown,
                                titleVisibility: .visible, presenting: state.pendingDelete) { pending in
                Button(SongsState.deleteButton(count: pending.songs.count), role: .destructive) { state.delete(pending) }
                    .accessibilityIdentifier("delete-confirm")
                Button("Cancel", role: .cancel) {}
            } message: { pending in
                let places = state.places(of: pending.songs)
                Text([SongsState.deleteMessage(count: pending.songs.count, iPhone: places.iPhone, macs: places.macs), pending.kept]
                    .compactMap { $0 }.joined(separator: "\n\n"))
            }
            .confirmationDialog(state.pendingUnshare.map { "Remove “\($0.root)”?" } ?? "", isPresented: unshareShown,
                                titleVisibility: .visible, presenting: state.pendingUnshare) { pending in
                Button("Remove Folder", role: .destructive) { state.unshare(pending) }
                    .accessibilityIdentifier("remove-confirm")
                Button("Cancel", role: .cancel) {}
            } message: { pending in
                Text(SongsState.unshareMessage(count: pending.count, mac: state.macName(pending.macID) ?? "The Mac"))
            }
    }
}
