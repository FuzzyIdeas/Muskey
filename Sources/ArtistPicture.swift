import CryptoKit
import Foundation

/// The cover of a Singles or Live song without cover art: the artist's picture that Noiseblend named with the artist's
/// genres (`ArtistGenres`). Singles takes the first picture and Live the second, so the two shelves of an artist tell
/// apart on sight when there are two; with one picture, both show it.
///
/// Only with Noiseblend integration on. A picture is downloaded once and kept in `Caches/Muskey/artist-pictures`, by
/// its address, so a new picture for the artist is downloaded again.
enum ArtistPicture {
    private static let maxBytes = 4_000_000
    private static let memory = Memory()

    /// The picture of the artist for the shelf, as image data, or nil without one.
    static func data(artist: String, shelf: AlbumShelf) async -> Data? {
        guard OnlineLinks.allowed else { return nil }
        let pictures = ArtistGenres.shared.pictures(of: artist)
        guard !pictures.isEmpty else { return nil }
        return await data(at: pictures[shelf == .live && pictures.count > 1 ? 1 : 0])
    }

    static func data(at address: String) async -> Data? {
        guard address.hasPrefix("https://"), let url = URL(string: address) else { return nil }
        if let data = await memory.get(address) { return data }
        let file = folder.appending(path: SHA256.hash(data: Data(address.utf8)).map { String(format: "%02x", $0) }.joined() + ".jpg")
        if let data = try? Data(contentsOf: file) {
            await memory.set(address, data)
            return data
        }
        guard let (data, response) = try? await session.data(from: url), (response as? HTTPURLResponse)?.statusCode == 200,
              !data.isEmpty, data.count <= maxBytes else { return nil }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
        await memory.set(address, data)
        return data
    }

    private static var folder: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appending(path: "Muskey/artist-pictures")
    }

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 10
        configuration.timeoutIntervalForResource = 20
        return URLSession(configuration: configuration)
    }()

    /// The pictures read lately, since every song of a shelf asks for the same one.
    private actor Memory {
        private var pictures: [String: Data] = [:]

        func get(_ address: String) -> Data? { pictures[address] }

        func set(_ address: String, _ data: Data) {
            if pictures.count >= 40 { pictures.removeAll() }
            pictures[address] = data
        }
    }
}
