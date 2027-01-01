import Foundation

/// The iPhone's covers: the tags of the files in the Muskey folder, and the paired Macs for their songs.
@MainActor final class PhoneCoverSources: CoverSources {
    weak var mac: MacService?
    /// The library, whose songs on a Singles or Live shelf show the artist's picture without cover art.
    weak var library: Library?

    init(mac: MacService?, library: Library) {
        self.mac = mac
        self.library = library
    }

    /// The cover is kept for the whole album, so any of its songs asks for the one that stands for the album. A song that
    /// shows its own cover shows the album's when its file has none.
    func coverData(for song: Song) async throws -> Data? {
        if song.ownCover == true, song.coverOfShelf == nil {
            if let data = try await data(for: song) { return data }
            return try await coverData(for: song.withAlbumCover)
        }
        if let picked = song.coverOfShelf != nil ? song : library?.album(id: song.albumID)?.pickedCover, song.coverID == picked.withAlbumCover.coverID,
           let name = picked.albumPicture, let picture = try await picture(name, of: picked) { return picture }
        if song.coverID == song.albumID, let cover = library?.album(id: song.albumID)?.coverSong, cover.id != song.id,
           let data = try await data(for: cover) { return data }
        return try await data(for: song)
    }

    /// The picture that the album or the shelf of `song` shows in place of its cover.
    private func picture(_ name: String, of song: Song) async throws -> Data? {
        if let data = MockCovers.pictures[name] { return data }
        guard case let .local(path) = song.source else { return try await mac?.cover(for: song) }
        return await TagEdit.albumPicture(of: Library.folder.appendingPathComponent(path))
    }

    private func data(for song: Song) async throws -> Data? {
        switch song.source {
        case let .local(path):
            // Mock songs have no files; with `--mock-covers` their covers come from that folder.
            if let data = MockCoverShelf.cover(for: song) ?? MockCovers.data(of: song) { return data }
            return await ArtworkStore.embeddedData(in: Library.folder.appendingPathComponent(path))
        case .mac, .macStream:
            if let file = mac?.cachedFile(for: song), let data = await ArtworkStore.embeddedData(in: file) { return data }
            return try await mac?.cover(for: song)
        }
    }

    func asked(_ song: Song) -> Bool {
        guard let id = song.macID else { return true }
        guard let mac, let info = mac.mac(id: id) else { return false }
        return mac.status(of: info) == .connected
    }

    func shelf(of song: Song) -> AlbumShelf? { library?.shelves[song.id] }

    /// The mock draws an artist's picture for `--artist-pictures`, since tests have no network.
    func pictureData(of song: Song, shelf: AlbumShelf) async -> Data? {
        if ProcessInfo.processInfo.arguments.contains("--artist-pictures") { return MockArtistPicture.data(artist: song.artist, shelf: shelf) }
        return await ArtistPicture.data(artist: song.artist, shelf: shelf)
    }

    var picturesAllowed: Bool { OnlineLinks.allowed }
}
