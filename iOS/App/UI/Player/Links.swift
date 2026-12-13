import SwiftUI

extension LinkSubject {
    /// The song by its tags. A file without tags is named after its folder, which no other site knows, so it goes by its
    /// title alone.
    static func song(_ song: Song) -> LinkSubject {
        let tagged = song.untagged != true
        return .song(song.title, artist: tagged && !song.artist.isEmpty ? song.artist : nil,
                     album: tagged && song.albumFromFolder != true && !song.album.isEmpty ? song.album : nil,
                     duration: song.duration > 0 ? song.duration : nil, source: song.sourceLink)
    }
}

extension Album {
    /// The link that most of the album's songs keep as their album's. Singles and Live collect several albums.
    var sourceLink: String? { shelf == nil ? SourceLinks.albumSource(songs.map(\.albumSourceLink)) : nil }
}

extension OpenIn {
    /// A song, its album and its artist, by the song's tags. A file without tags is named after its folder, which no
    /// other site knows, so it goes by its title alone, and an album named after the folder gets no section.
    static func song(_ song: Song) -> [LinkSubject] {
        let untagged = song.untagged == true
        return self.song(song.title, artist: song.artist, album: song.albumFromFolder == true ? nil : song.album,
                         duration: song.duration, source: song.sourceLink, albumSource: song.albumSourceLink, untagged: untagged)
    }

    /// An album and its artist. Singles and Live get their artist only, and a folder without tags nothing.
    static func album(_ album: Album) -> [LinkSubject] {
        self.album(album.title, artist: album.artist, source: album.sourceLink, untagged: album.untagged, shelf: album.shelf != nil)
    }
}

/// The ↗ button of a song, an album or an artist: a menu of its links on other sites, in sections named after the
/// song, its album and its artist. Nothing for an item without links.
struct OpenInButton: View {
    enum Style {
        /// A capsule like the More button of a heading.
        case heading
        /// A round glass button like the others of the player's top row.
        case glass
    }

    let subjects: [LinkSubject]
    var style = Style.heading

    var body: some View {
        let sections = OpenIn.sections(subjects)
        if !sections.isEmpty {
            switch style {
            case .heading:
                Menu {
                    OpenInMenuSections(sections: sections)
                } label: {
                    Image(systemName: "arrow.up.right")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(Theme.muted)
                        .frame(width: 34, height: 26)
                        .background(Theme.fill, in: .capsule)
                        .contentShape(.capsule)
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .fixedSize()
                .accessibilityLabel("Open in")
                .accessibilityIdentifier("open-in")
            case .glass:
                Menu {
                    OpenInMenuSections(sections: sections)
                } label: {
                    Image(systemName: "arrow.up.right")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(Theme.muted)
                        .frame(width: 44, height: 44)
                        .contentShape(.circle)
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: .circle)
                .accessibilityLabel("Open in")
                .accessibilityIdentifier("open-in")
            }
        }
    }
}

/// Links in the open dock: the song that plays on other sites, as muted capsules.
struct LinksSection: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL

    var body: some View {
        if let song = model.player.song, !song.title.isEmpty {
            let subject = LinkSubject.song(song)
            let links = OnlineLinks.shared.links(for: subject)
            if !links.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    SectionLabel(text: "Links")
                    HStack(spacing: 6) {
                        ForEach(links) { link in
                            Button { OpenIn.open(link, for: subject, with: openURL) } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: OpenIn.symbol(link))
                                        .font(.system(size: 10, weight: .bold))
                                    Text(link.title)
                                        .font(Theme.font(14, .bold))
                                        .lineLimit(1)
                                }
                                .foregroundStyle(Theme.muted)
                                .padding(.horizontal, 12)
                                .frame(height: 30)
                                .background(Theme.fill, in: .capsule)
                                .contentShape(.capsule)
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("link-\(link.kind.rawValue)")
                        }
                        Spacer(minLength: 0)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}
