import AppKit
import SwiftUI

/// The Open in menu of a song, an album or an artist on the Mac: a section for each of them, with the page that it was
/// downloaded from, YouTube, Spotify and Noiseblend. A search shows a magnifying glass and a page shows an arrow. A
/// Spotify search becomes the page when Noiseblend names it on the click, with Noiseblend integration.
enum OutLinkMenu {
    /// Told when a menu pops up and when it closes, so the keys over the HUD don't take the letters typed in it.
    @MainActor static var shown: (Bool) -> Void = { _ in }

    /// The sections of the subjects at the end of `menu`.
    static func add(_ sections: [OpenInSection], to menu: NSMenu) {
        for section in sections {
            menu.addItem(.sectionHeader(title: section.header))
            for link in section.links {
                let target = OutLinkTarget(link: link, subject: section.subject)
                let item = NSMenuItem(title: link.title, action: #selector(OutLinkTarget.open(_:)), keyEquivalent: "")
                item.target = target
                item.representedObject = target
                item.image = NSImage(systemSymbolName: OpenIn.symbol(link), accessibilityDescription: nil)
                item.toolTip = help(link, section.subject)
                menu.addItem(item)
            }
        }
    }

    /// One subject's links under `header`.
    static func add(_ subject: LinkSubject, header: String, to menu: NSMenu) {
        let links = OnlineLinks.shared.links(for: subject)
        guard !links.isEmpty else { return }
        add([OpenInSection(subject: subject, header: header, links: links)], to: menu)
    }

    /// The menu of the subjects, nil when none has a link.
    static func menu(_ subjects: [LinkSubject]) -> NSMenu? {
        let sections = OpenIn.sections(subjects)
        guard !sections.isEmpty else { return nil }
        let menu = NSMenu()
        menu.autoenablesItems = false
        add(sections, to: menu)
        return menu
    }

    /// The Open in item of a right-click menu, with the subjects' links in its submenu. Nil when none has a link.
    static func item(_ subjects: [LinkSubject]) -> NSMenuItem? {
        guard let submenu = menu(subjects) else { return nil }
        let item = NSMenuItem(title: "Open in", action: nil, keyEquivalent: "")
        item.image = NSImage(systemSymbolName: "arrow.up.right", accessibilityDescription: nil)
        item.submenu = submenu
        return item
    }

    /// Pops up the menu of the subjects at `point` in `view`, or at `screenPoint` on the screen. Returns once it closes.
    @MainActor static func popUp(_ subjects: [LinkSubject], at point: NSPoint, in view: NSView?) {
        guard let menu = menu(subjects) else { return }
        shown(true)
        menu.popUp(positioning: nil, at: point, in: view)
        shown(false)
    }

    /// The menu of the subjects on a right-click, for something that has no other menu.
    @MainActor static func popUpContextMenu(_ subjects: [LinkSubject], with event: NSEvent, for view: NSView) {
        guard let menu = menu(subjects) else { return }
        shown(true)
        NSMenu.popUpContextMenu(menu, with: event, for: view)
        shown(false)
    }

    /// `Search Spotify for Mira Vale Harbour Lights`, or `Open the album on Spotify`.
    static func help(_ link: OutLink, _ subject: LinkSubject) -> String {
        if link.kind == .source { return "Open the \(subject.kind.rawValue)'s link" }
        if SourceLinks.isSearch(link) { return "Search \(link.title) for \(SourceLinks.query(subject))" }
        return "Open the \(subject.kind.rawValue) on \(link.title)"
    }
}

/// The target of a link's item, kept alive by the item.
final class OutLinkTarget: NSObject {
    let link: OutLink
    let subject: LinkSubject

    init(link: OutLink, subject: LinkSubject) {
        self.link = link
        self.subject = subject
    }

    @objc func open(_: Any?) {
        let link = link, subject = subject
        Task {
            let address = await OnlineLinks.shared.open(link, for: subject)
            guard let url = URL(string: address) else { return }
            await MainActor.run { _ = NSWorkspace.shared.open(url) }
        }
    }
}

extension OpenIn {
    /// A song of the library, by its own tags: a song of Singles or Live has no album of its own.
    static func song(_ song: MacAlbum.Song, in album: MacAlbum) -> [LinkSubject] {
        let tags = song.keyName ?? []
        let artist = tags.count > 1 ? tags[1] : nil
        let albumName = tags.count > 2 ? tags[2] : nil
        return self.song(song.title, artist: album.untagged ? nil : artist ?? album.artist, album: album.shelf == nil ? albumName ?? album.title : albumName,
                         duration: song.duration, source: song.source, albumSource: album.shelf == nil ? album.source : nil, untagged: album.untagged)
    }

    static func album(_ album: MacAlbum) -> [LinkSubject] {
        self.album(album.title, artist: album.artist, source: album.source, untagged: album.untagged, shelf: album.shelf != nil)
    }

    /// An artist of the library. A folder of songs without tags is listed as an artist named after the folder, which
    /// no other site knows.
    static func artist(_ artist: LibraryArtist) -> [LinkSubject] {
        artist.albums.allSatisfy(\.untagged) ? [] : self.artist(artist.name)
    }

    /// A result of Jump to.
    static func target(_ target: JumpLibrary.Target, in library: JumpLibrary) -> [LinkSubject] {
        switch target {
        case let .song(song, a): self.song(song, in: library.albums[a])
        case let .album(a): album(library.albums[a])
        case let .artist(_, name, _): artist(name)
        }
    }

    /// A song of the queue or of Recents, with the links that its file keeps once they were read. A link that isn't
    /// downloaded yet offers only itself, and a folder of Recents nothing.
    static func item(_ item: QueueItem) -> [LinkSubject] {
        if item.folder == item.url { return [] }
        guard let file = item.file else { return item.url.isFileURL ? [] : link(item.url.absoluteString) }
        let links = SourceLinkFiles.shared.cached(file.path)
        return song(item.title, artist: item.artist, album: item.album, duration: item.duration, source: links?.song ?? (item.url.isFileURL ? nil : item.url.absoluteString),
                    albumSource: links?.album)
    }
}

/// The ↗ button of an item: its Open in menu, under the pointer. The links that a song's file keeps are read before the
/// menu opens, the first time.
struct OpenInButton: View {
    /// The file of a song, whose links are read before `subjects` is asked.
    var file: URL? = nil
    let palette: Palette
    var size: CGFloat = 20
    /// White on a dark circle, over a cover, like the play button of a tile.
    var overCover = false
    let subjects: () -> [LinkSubject]
    @State private var hovering = false

    var body: some View {
        Button {
            let point = NSEvent.mouseLocation
            // The menu runs a loop of its own until it closes. Opened from a task on the main queue, that loop would
            // hold back every other task of the main actor, such as the web remote's answers, so it opens from the
            // click, or from the run loop once the file's links are read.
            guard let file, file.isFileURL, SourceLinkFiles.shared.cached(file.path) == nil else {
                return OutLinkMenu.popUp(subjects(), at: point, in: nil)
            }
            Task { @MainActor in
                _ = await SourceLinkFiles.shared.read(file.path)
                let subjects = subjects()
                RunLoop.main.perform(inModes: [.common]) { MainActor.assumeIsolated { OutLinkMenu.popUp(subjects, at: point, in: nil) } }
            }
        } label: {
            Image(systemName: "arrow.up.right")
                .font(.system(size: size * 0.45, weight: .bold))
                .foregroundStyle(overCover ? .white : hovering ? palette.ink : palette.muted)
                .frame(width: size, height: size)
                .background(Circle().fill(overCover ? .black.opacity(hovering ? 0.6 : 0.45) : palette.ink.opacity(hovering ? 0.12 : 0)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("Open in")
        .accessibilityLabel("Open in")
    }
}
