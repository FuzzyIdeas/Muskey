import SwiftUI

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
/// song, its album and its artist. Nothing for an item without links. A track of a session album (`song`) gets a button
/// that opens its recording in the session view instead, while the recording is there.
struct OpenInButton: View {
    enum Style {
        /// A capsule like the More button of a heading.
        case heading
        /// A round glass button like the others of the player's top row.
        case glass
    }

    let subjects: [LinkSubject]
    var style = Style.heading
    var song: Song?
    /// Where the item is in the library.
    var places: () -> [LibraryPlace] = { [] }

    var body: some View {
        if let song, song.session != nil || SessionSourceButton.savedName(of: song) != nil {
            SessionSourceButton(song: song, style: style, subjects: subjects, places: places)
        } else {
            links
        }
    }

    @ViewBuilder private var links: some View {
        let sections = OpenIn.sections(subjects)
        if !sections.isEmpty {
            switch style {
            case .heading:
                Menu {
                    OpenInMenuSections(sections: sections, places: places)
                } label: {
                    Self.glyph(.heading)
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .fixedSize()
                .accessibilityLabel("Open in")
                .accessibilityIdentifier("open-in")
            case .glass:
                Menu {
                    OpenInMenuSections(sections: sections, places: places)
                } label: {
                    Self.glyph(.glass)
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .faceGlass(.regular.interactive(), in: .circle)
                .accessibilityLabel("Open in")
                .accessibilityIdentifier("open-in")
            }
        }
    }

    @ViewBuilder static func glyph(_ style: Style) -> some View {
        switch style {
        case .heading:
            Image(systemName: "arrow.up.right")
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(Theme.muted)
                .frame(width: 34, height: 26)
                .background(Theme.fill, in: .capsule)
                .contentShape(.capsule)
        case .glass:
            Image(systemName: "arrow.up.right")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Theme.muted)
                .frame(width: 44, height: 44)
                .contentShape(.circle)
        }
    }
}

/// The ↗ button of a track of a session album: it opens the recording that the track was saved from in the session
/// view, with the track's parts marked. The links of the track take its place once the recording is deleted.
private struct SessionSourceButton: View {
    let song: Song
    let style: OpenInButton.Style
    let subjects: [LinkSubject]
    let places: () -> [LibraryPlace]
    @State private var recording: String?
    @Environment(AppModel.self) private var model

    var body: some View {
        Group {
            if let recording {
                let button = Button {
                    Haptics.tap()
                    // A track of a session album shows where it came from; a saved recording is the whole recording.
                    let track = song.session != nil ? song.source.path.map { ($0 as NSString).lastPathComponent } : nil
                    model.openSession(recording, track: track)
                } label: {
                    OpenInButton.glyph(style)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Open session")
                .accessibilityIdentifier("open-session")
                switch style {
                case .heading: button.fixedSize()
                case .glass: button.faceGlass(.regular.interactive(), in: .circle)
                }
            } else {
                OpenInButton(subjects: subjects, style: style, places: places)
            }
        }
        .task(id: song.id) { recording = await Self.recording(of: song) }
    }

    /// The file name of a song that Save wrote from the recording screen, which has no session tag.
    static func savedName(of song: Song) -> String? {
        guard case .local(let path) = song.source, path.hasPrefix("Recordings/") else { return nil }
        return (path as NSString).lastPathComponent
    }

    /// The id of the recording that the song was saved from, nil once its project is gone.
    static func recording(of song: Song) async -> String? {
        guard let session = song.session else {
            guard let name = savedName(of: song) else { return nil }
            if ProcessInfo.processInfo.arguments.contains("--mock") {
                return name == MockRecordingStudio.sessionRow.name + ".m4a" ? MockRecordingStudio.sessionRow.id : nil
            }
            let projects = StudioFolders.live.projects
            return await Task.detached(priority: .utility) { StudioLibrary.project(savedAs: name, in: projects)?.id.uuidString }.value
        }
        if ProcessInfo.processInfo.arguments.contains("--mock") {
            // The mock's session albums have no project; the one of the mock studio's session opens.
            return session == MockRecordingStudio.sessionRow.id ? session : nil
        }
        guard let id = UUID(uuidString: session) else { return nil }
        let folder = StudioFolders.live.project(id)
        let found = await Task.detached(priority: .utility) { RecordingProjectFile.load(folder) != nil }.value
        return found ? session : nil
    }
}
