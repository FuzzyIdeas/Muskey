import Foundation
import SwiftUI

/// A section of an Open in menu: the links of a song, an album or an artist, under its name.
struct OpenInSection: Identifiable, Hashable, Sendable {
    let subject: LinkSubject
    /// `Open “Lantern Song” in…`, with the song's or the album's title, or the artist's name.
    let header: String
    let links: [OutLink]

    var id: String { subject.kind.rawValue + "\u{1F}" + header }
}

/// Where a song, its album, its playlist or its artist is in the library, for the Library row of the Open in menus and for
/// Open in library.
struct LibraryPlace: Identifiable {
    /// In the order of the menus.
    enum Kind: Int, Comparable {
        case song, album, playlist, artist

        static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }

        init(_ kind: LinkSubject.Kind) {
            self = switch kind {
            case .song: .song
            case .album: .album
            case .artist: .artist
            }
        }

        var name: String {
            switch self {
            case .song: "Song"
            case .album: "Album"
            case .playlist: "Playlist"
            case .artist: "Artist"
            }
        }

        var symbol: String {
            switch self {
            case .song: "music.note"
            case .album: "square.stack"
            case .playlist: "music.note.list"
            case .artist: "music.mic"
            }
        }
    }

    let kind: Kind
    let title: String
    let open: @MainActor () -> Void

    var id: String { "\(kind.rawValue)\u{1F}\(title)" }
}

/// What the Open in controls offer for each song, album and artist that Muskey lists, on the Mac, the iPhone and the
/// web remote: a song's menu has the song, its album and its artist, an album's menu has the album and its artist, and
/// an artist's menu has the artist. Every rule about what can be searched for is here, so each control only names its
/// item.
///
/// The YouTube and Spotify searches are always there, so a control never waits for a lookup: Noiseblend's pages take
/// their place once it named them, with Noiseblend integration on.
enum OpenIn {
    /// A song by its tags. A song without an artist is searched for by its title alone, and its album and artist get no
    /// section. A song without tags (`untagged`) is named after its file or folder, which goes for its title only.
    static func song(_ title: String?, artist: String?, album: String?, duration: Double? = nil, source: String? = nil,
                     albumSource: String? = nil, untagged: Bool = false) -> [LinkSubject]
    {
        guard let title = trimmed(title) else { return source.map(link) ?? [] }
        let artist = untagged ? nil : trimmed(artist)
        let album = untagged ? nil : trimmed(album)
        var subjects = [LinkSubject.song(title, artist: artist, album: album, duration: duration.flatMap { $0 > 0 ? $0 : nil }, source: source)]
        if let artist {
            if let album { subjects.append(.album(album, artist: artist, source: albumSource)) }
            subjects.append(.artist(artist))
        }
        return subjects
    }

    /// An album and its artist. A folder without tags is named after the folder, which no other site knows, so it gets
    /// nothing. Singles and Live (`shelf`) are Muskey's own shelves, which no other site has as an album, so they get
    /// their artist only.
    static func album(_ title: String, artist: String, source: String? = nil, untagged: Bool = false, shelf: Bool = false) -> [LinkSubject] {
        guard !untagged, let artist = trimmed(artist) else { return [] }
        var subjects: [LinkSubject] = []
        if !shelf, let title = trimmed(title) { subjects.append(.album(title, artist: artist, source: source)) }
        subjects.append(.artist(artist))
        return subjects
    }

    static func artist(_ name: String?) -> [LinkSubject] {
        trimmed(name).map { [.artist($0)] } ?? []
    }

    /// A link that isn't downloaded yet, whose name is only its site's: the link itself, and no search.
    static func link(_ url: String) -> [LinkSubject] {
        guard let clean = SourceLinks.clean(url) else { return [] }
        return [LinkSubject(kind: .song, title: "", source: clean)]
    }

    /// The sections of the subjects, without the ones that have no links, each headed `Open “name” in…`. A name that an
    /// earlier section already shows, like the album of a single named after its song, gives way to its kind (`Open album
    /// in…`), and a link without a title is `Open link in…`. `links` gives the links of each subject: the ones Noiseblend
    /// named before, with Noiseblend integration.
    static func sections(_ subjects: [LinkSubject], links: (LinkSubject) -> [OutLink] = { OnlineLinks.shared.links(for: $0) }) -> [OpenInSection] {
        var sections: [OpenInSection] = []
        var used: Set<String> = []
        for subject in subjects {
            let found = links(subject)
            guard !found.isEmpty else { continue }
            let name = subject.title.isEmpty || used.contains(subject.title.lowercased()) ? nil : subject.title
            if let name { used.insert(name.lowercased()) }
            let header = name.map { "Open “\($0)” in…" }
                ?? (subject.title.isEmpty && subject.source != nil ? "Open link in…" : "Open \(kindName(subject.kind).lowercased()) in…")
            sections.append(OpenInSection(subject: subject, header: header, links: found))
        }
        return sections
    }

    /// A section of a menu with the row that opens its item in the library, when it is there.
    struct Group: Identifiable {
        let header: String
        var section: OpenInSection?
        var place: LibraryPlace?

        var id: String { section?.id ?? place?.id ?? header }
    }

    /// The sections with the places in the library: one with a section of its kind goes into it, and another, such as a
    /// playlist or Singles, gets a section of its own in the order of the kinds.
    static func groups(_ sections: [OpenInSection], places: [LibraryPlace]) -> [Group] {
        var groups = sections.map { Group(header: $0.header, section: $0) }
        var kinds = sections.map { LibraryPlace.Kind($0.subject.kind) }
        var used = Set(sections.filter { !$0.subject.title.isEmpty }.map { $0.subject.title.lowercased() })
        for place in places {
            if let i = kinds.firstIndex(of: place.kind), groups[i].place == nil {
                groups[i].place = place
                continue
            }
            let header = used.insert(place.title.lowercased()).inserted ? "Open “\(place.title)” in…" : "Open \(place.kind.name.lowercased()) in…"
            let at = kinds.firstIndex { $0 > place.kind } ?? groups.count
            groups.insert(Group(header: header, place: place), at: at)
            kinds.insert(place.kind, at: at)
        }
        return groups
    }

    static func kindName(_ kind: LinkSubject.Kind) -> String {
        switch kind {
        case .song: "Song"
        case .album: "Album"
        case .artist: "Artist"
        }
    }

    /// A magnifying glass for a search, an arrow for a page.
    static func symbol(_ link: OutLink) -> String { SourceLinks.isSearch(link) ? "magnifyingglass" : "arrow.up.right" }

    /// Opens the link, or the page that Noiseblend names for a Spotify search with Noiseblend integration.
    @MainActor static func open(_ link: OutLink, for subject: LinkSubject, with openURL: OpenURLAction) {
        Task { @MainActor in
            let address = await OnlineLinks.shared.open(link, for: subject)
            if let url = URL(string: address) { openURL(url) }
        }
    }

    private static func trimmed(_ text: String?) -> String? {
        guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        return text
    }
}

/// The sections of an Open in menu, as the items of a SwiftUI menu.
struct OpenInMenuSections: View {
    let sections: [OpenInSection]
    /// Asked once the menu opens.
    var places: () -> [LibraryPlace] = { [] }
    @Environment(\.openURL) private var openURL

    var body: some View {
        ForEach(OpenIn.groups(sections, places: places())) { group in
            Section(group.header) {
                if let place = group.place {
                    Button(action: place.open) { Label("Library", systemImage: "square.stack") }
                }
                if let section = group.section {
                    ForEach(section.links) { link in
                        Button { OpenIn.open(link, for: section.subject, with: openURL) } label: {
                            Label(link.title, systemImage: OpenIn.symbol(link))
                        }
                    }
                }
            }
        }
    }
}

/// Open in library in a right-click menu or a long-press menu: the place itself, or a submenu of the album, the playlists
/// and the artist of an item that has several. Nothing for an item that the library doesn't have.
struct OpenInLibraryMenu: View {
    /// Asked once the menu opens.
    let places: () -> [LibraryPlace]

    var body: some View {
        // The song's row would lead to the album that has a row of its own.
        let all = places(), places = all.contains { $0.kind == .album || $0.kind == .playlist } ? all.filter { $0.kind != .song } : all
        if places.count == 1, let place = places.first {
            Button(action: place.open) { Label("Open in library", systemImage: "square.stack") }
        } else if !places.isEmpty {
            Menu {
                ForEach(places) { place in
                    Button(action: place.open) {
                        Text(place.title)
                        Text(place.kind.name)
                        Image(systemName: place.kind.symbol)
                    }
                }
            } label: {
                Label("Open in library", systemImage: "square.stack")
            }
        }
    }
}

/// The Open in submenu of a right-click menu or a long-press menu. Nothing for an item without links.
struct OpenInMenu: View {
    let subjects: [LinkSubject]
    var places: () -> [LibraryPlace] = { [] }

    var body: some View {
        let sections = OpenIn.sections(subjects)
        if !sections.isEmpty {
            Menu {
                OpenInMenuSections(sections: sections, places: places)
            } label: {
                Label("Open in", systemImage: "arrow.up.right")
            }
        }
    }
}
