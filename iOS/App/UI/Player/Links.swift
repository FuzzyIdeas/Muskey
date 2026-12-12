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

enum OutLinkOpener {
    /// Opens the link, or the page that Noiseblend names for a Spotify search with Online key lookup on the Mac.
    @MainActor static func open(_ link: OutLink, for subject: LinkSubject, with openURL: OpenURLAction) {
        Task { @MainActor in
            let address = await OnlineLinks.shared.open(link, for: subject)
            if let url = URL(string: address) { openURL(url) }
        }
    }

    static func symbol(_ link: OutLink) -> String { SourceLinks.isSearch(link) ? "magnifyingglass" : "arrow.up.right" }
}

/// A section of a menu with the links of a song, an album or an artist: the page that it was downloaded from, YouTube,
/// Spotify and Noiseblend.
struct OutLinkMenuSection: View {
    let subject: LinkSubject
    let header: String
    @Environment(\.openURL) private var openURL

    var body: some View {
        let links = OnlineLinks.shared.links(for: subject)
        if !links.isEmpty {
            Section(header) {
                ForEach(links) { link in
                    Button { OutLinkOpener.open(link, for: subject, with: openURL) } label: {
                        Label(link.title, systemImage: OutLinkOpener.symbol(link))
                    }
                }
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
                            Button { OutLinkOpener.open(link, for: subject, with: openURL) } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: OutLinkOpener.symbol(link))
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
