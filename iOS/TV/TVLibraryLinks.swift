import Foundation
import os

private let log = Logger(subsystem: "com.lowtechguys.Muskey", category: "TVShelf")

/// The links of the home screen's Top Shelf on the library: Play/Pause plays the album with its next songs, and a click
/// opens the library on the album. A link that comes at launch waits for the albums of the Mac to load.
@MainActor
enum TVLibraryLinks {
    private static var waiting: Task<Void, Never>?

    static func connect(library: TVLibrary, player: TVPlayer) {
        TVShelfLinks.onPlay = { [weak library, weak player] link in
            guard let library, let player else { return }
            open(link, in: library) { found in
                guard let (album, index) = found else {
                    // A Mac that the library doesn't show, or an album that it doesn't list (yet): its first song plays
                    // as an iPhone hands it over.
                    TVShelfPlay.play(link, on: player)
                    return
                }
                let playing = player.queueAlbumID ?? player.song.flatMap { library.album(of: $0.entry)?.id }
                if playing == album.id, player.phase == .ready || player.phase == .loading {
                    player.control(.play)
                } else {
                    player.play(album, from: index)
                }
            }
        }
        TVShelfLinks.onShow = { [weak library] link in
            guard let library else { return }
            open(link, in: library) { found in
                guard let (album, _) = found else { return }
                library.show(album.id)
            }
        }
    }

    /// Hands the album of the link and the index of its first song to `then`, at once when the albums are there, or once
    /// the Mac answered. Nil when the Mac doesn't list the album, or when it didn't answer within 20 seconds.
    private static func open(_ link: TVShelfLink, in library: TVLibrary, then: @escaping ((Album, Int)?) -> Void) {
        waiting?.cancel()
        if let found = library.album(for: link) {
            then(found)
            return
        }
        // At launch the library asks the Mac for its albums once the first screen shows.
        guard library.phase != .ready, library.phase != .unreachable else {
            then(nil)
            return
        }
        waiting = Task { @MainActor in
            let deadline = Date().addingTimeInterval(20)
            while !Task.isCancelled, Date() < deadline {
                if let found = library.album(for: link) {
                    then(found)
                    return
                }
                if library.phase == .ready || library.phase == .unreachable { break }
                try? await Task.sleep(for: .milliseconds(250))
            }
            guard !Task.isCancelled else { return }
            log.notice("top shelf: the library doesn't list the album")
            then(library.album(for: link))
        }
    }
}

extension TVLibrary {
    /// The album that a Top Shelf link names, with the index of the song to start from: the album of that name whose
    /// artist, or one of whose songs' artists, is the link's artist. A song that sits on Singles or Live starts there.
    func album(for link: TVShelfLink) -> (Album, Int)? {
        guard mac?.id == link.mac, !albums.isEmpty else { return nil }
        let title = link.album.lowercased(), artist = link.artist.lowercased()
        let named = albums.filter { $0.shelf == nil && $0.title.lowercased() == title }
        let byArtist = named.first { album in
            album.artist.lowercased() == artist || album.songs.contains { $0.artist.lowercased() == artist }
        }
        if let album = byArtist ?? (named.count == 1 ? named.first : nil) { return (album, 0) }
        // An album of a song or two lives on Singles or Live, among the songs of other albums.
        for album in albums where album.shelf != nil {
            if let index = album.songs.firstIndex(where: {
                $0.album.lowercased() == title && ($0.albumOwner.lowercased() == artist || $0.artist.lowercased() == artist)
            }) {
                return (album, index)
            }
        }
        return nil
    }
}
