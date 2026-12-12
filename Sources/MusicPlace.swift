import AVFoundation
import Foundation

/// The tags that the Music app files a song by, and the place it gives the song inside its media folder. The rules
/// were checked against Music in macOS 27 by adding songs through the Automatically Add folder: the album artist (or
/// the artist) and the album name the folders, the disc and track number start the file's name, and `/\:*?"<>|`
/// become `_`. A name that Music might treat in a way that wasn't checked gives no place, so the song is left alone.
struct MusicPlace: Equatable {
    var title: String?
    var artist: String?
    var albumArtist: String?
    var album: String?
    var track = 0
    var disc = 0
    var discs = 0
    var compilation = false
    /// The app that wrote the file, which Muskey sets on its downloads.
    var encoder: String?

    var fromMuskey: Bool { encoder?.hasPrefix(AlbumNames.encoder) == true }

    /// Characters that Music writes as `_` in file and folder names. Besides the ones that macOS or old file systems
    /// refuse, Music replaces curly quotes, and keeps dashes, ellipses, emoji, symbols and no-break spaces.
    private static let replaced = Set("/\\:*?\"<>|\u{2018}\u{2019}\u{201C}\u{201D}\u{201E}")

    static func read(_ url: URL) async -> MusicPlace? {
        let asset = AVURLAsset(url: url)
        guard let items = try? await asset.load(.metadata) else { return nil }
        var tags = MusicPlace()
        for item in items {
            guard let identifier = item.identifier else { continue }
            switch identifier {
            case .iTunesMetadataSongName, .id3MetadataTitleDescription:
                tags.title = try? await item.load(.stringValue)
            case .iTunesMetadataArtist, .id3MetadataLeadPerformer:
                tags.artist = try? await item.load(.stringValue)
            case .iTunesMetadataAlbumArtist, .id3MetadataBand:
                tags.albumArtist = try? await item.load(.stringValue)
            case .iTunesMetadataAlbum, .id3MetadataAlbumTitle:
                tags.album = try? await item.load(.stringValue)
            case .iTunesMetadataTrackNumber, .id3MetadataTrackNumber:
                (tags.track, _) = await pair(item)
            case .iTunesMetadataDiscNumber, .id3MetadataPartOfASet:
                (tags.disc, tags.discs) = await pair(item)
            case .iTunesMetadataEncodingTool, .id3MetadataEncodedWith:
                tags.encoder = try? await item.load(.stringValue)
            default:
                if identifier.rawValue == "itsk/cpil" || identifier.rawValue == "id3/TCMP" {
                    let number = try? await item.load(.numberValue)
                    let text = try? await item.load(.stringValue)
                    let data = try? await item.load(.dataValue)
                    tags.compilation = number?.intValue == 1 || text == "1" || data?.last == 1
                }
            }
        }
        if tags.title == nil {
            let common = (try? await asset.load(.commonMetadata)) ?? []
            if let item = AVMetadataItem.metadataItems(from: common, filteredByIdentifier: .commonIdentifierTitle).first {
                tags.title = try? await item.load(.stringValue)
            }
        }
        return tags
    }

    /// A number and a count: iTunes keeps them as big-endian 16-bit values after two bytes of padding, ID3 as `3/12`.
    private static func pair(_ item: AVMetadataItem) async -> (Int, Int) {
        if let data = try? await item.load(.dataValue), data.count >= 6, item.identifier?.rawValue.hasPrefix("itsk") == true {
            let bytes = [UInt8](data)
            return (Int(bytes[2]) << 8 | Int(bytes[3]), Int(bytes[4]) << 8 | Int(bytes[5]))
        }
        if let text = try? await item.load(.stringValue) {
            let parts = text.split(separator: "/").map { Int($0.trimmingCharacters(in: .whitespaces)) ?? 0 }
            return (parts.first ?? 0, parts.count > 1 ? parts[1] : 0)
        }
        if let number = try? await item.load(.numberValue) { return (number.intValue, 0) }
        return (0, 0)
    }

    private static func nonEmpty(_ text: String?) -> String? {
        guard let text, !text.isEmpty else { return nil }
        return text
    }

    private static func clean(_ text: String) -> String {
        String(text.map { replaced.contains($0) ? "_" : $0 })
    }

    /// A folder's name as Music writes it: a dot at either end becomes `_`. Spaces at the ends weren't checked.
    private static func folder(_ text: String) -> String? {
        guard text.trimmingCharacters(in: .whitespacesAndNewlines) == text, text.utf8.count <= 150, !text.contains(where: \.isNewline) else { return nil }
        var name = clean(text)
        if name.hasPrefix(".") { name = "_" + name.dropFirst() }
        if name.hasSuffix(".") { name = name.dropLast() + "_" }
        return name
    }

    /// `Album Artist/Album/01 Title.m4a`, `Compilations/Album/1-01 Title.m4a`, or nil when the place isn't certain.
    func place(ext: String) -> String? {
        guard let title = Self.nonEmpty(title), title.trimmingCharacters(in: .whitespacesAndNewlines) == title,
              title.utf8.count <= 150, !title.contains(where: \.isNewline), (0 ... 99).contains(track)
        else { return nil }
        let owner = compilation ? "Compilations" : Self.nonEmpty(albumArtist) ?? Self.nonEmpty(artist) ?? "Unknown Artist"
        guard let artistFolder = Self.folder(owner), let albumFolder = Self.folder(Self.nonEmpty(album) ?? "Unknown Album") else { return nil }
        var number = ""
        if track > 0 {
            if disc > 1 || discs > 1 {
                guard disc > 0 else { return nil }
                number = "\(disc)-" + String(format: "%02d ", track)
            } else {
                number = String(format: "%02d ", track)
            }
        } else if title.hasPrefix(".") {
            return nil
        }
        return artistFolder + "/" + albumFolder + "/" + number + Self.clean(title) + "." + ext
    }
}
