import AVFoundation
import CryptoKit
import ImageIO
import UIKit
import UniformTypeIdentifiers

/// Where the covers come from: the files of the Muskey folder and the paired Macs on the iPhone (PhoneCoverSources), and
/// the paired Mac on the Apple TV (TVLibrary). The store keeps, trims and styles them the same way on both.
@MainActor protocol CoverSources: AnyObject {
    /// The encoded cover of a song: from its file's tags, or from its Mac. Nil when it has none. Throws when the Mac didn't
    /// answer, so the song may have one.
    func coverData(for song: Song) async throws -> Data?
    /// The cover's source was asked: the song's file, or a Mac that answers. A cover of a Mac that doesn't answer isn't
    /// counted as missing, so it is asked again once the Mac answers.
    func asked(_ song: Song) -> Bool
    /// The Singles or Live that lists the song, whose songs without cover art show the artist's picture.
    func shelf(of song: Song) -> AlbumShelf?
    /// The artist's picture for a song of a shelf.
    func pictureData(of song: Song, shelf: AlbumShelf) async -> Data?
    /// Artists' pictures may show, which Noiseblend integration allows.
    var picturesAllowed: Bool { get }
}

/// Cover art of songs and albums: read from the file's tags for iPhone songs, asked from the Mac for Mac songs.
///
/// A cover is decoded, trimmed of black bars (see CoverTrim) and scaled to the size that the screen shows once per album,
/// away from the main thread, never kept at the size of the scan in the file (a 3000 px cover takes 36 MB once drawn).
/// Two sizes stay in memory under a cost limit, and the large one is written to Caches, so a cover is read from a
/// song's tags or asked from the Mac once, not on every launch.
@MainActor
final class ArtworkStore {
    /// The longest side of a cover in pixels: the record on the largest iPhone, the lock screen and CarPlay.
    nonisolated static let largePixels = 1024
    /// Song rows, album sleeves and the mini player, up to about 130 points wide.
    nonisolated static let smallPixels = 400

    private let large = ArtworkStore.cache(megabytes: 48)
    private let small = ArtworkStore.cache(megabytes: 24)
    /// Small covers of the riffle with their sleeve's styles drawn in, about as many as the riffle shows at once.
    private let worn = ArtworkStore.cache(megabytes: 24)
    /// The front sleeve's cover at full size with its styles drawn in: the one before and after it, while it turns.
    private let wornLarge = ArtworkStore.cache(megabytes: 16)
    private var missing: Set<String> = []
    /// Covers whose Mac didn't answer, also after the pauses. They aren't missing, and are asked for the next time.
    private var unanswered: Set<String> = []
    /// The pauses before a cover is asked for again from a Mac that didn't answer, as a busy one.
    var retryPauses: [Duration] = [.seconds(1), .seconds(3), .seconds(8), .seconds(20)]
    private var pending: [String: Task<UIImage?, Never>] = [:]
    private var pendingSmall: [String: Task<UIImage?, Never>] = [:]
    private var pendingWorn: [String: Task<UIImage?, Never>] = [:]
    private var pendingWornLarge: [String: Task<UIImage?, Never>] = [:]
    /// The files and the Macs that the covers come from, and the shelves whose songs without cover art show the
    /// artist's picture (`ArtistPicture`).
    var sources: CoverSources?
    /// The artists' pictures at both sizes, by shelf and artist: every song of a shelf without cover art shows the same
    /// one, so it is decoded once and kept in the covers' caches at no cost.
    private var pictures: [String: (large: UIImage, small: UIImage)] = [:]
    /// Covers given for songs that have no file or Mac to read one from, the tour's made-up albums, by cover id. They
    /// stay for as long as the store, and nothing is written to disk for them.
    private var given: [String: UIImage] = [:]

    init() {
        Task.detached(priority: .background) { Self.sweepDisk() }
    }

    private static func cache(megabytes: Int) -> NSCache<NSString, UIImage> {
        let cache = NSCache<NSString, UIImage>()
        cache.totalCostLimit = megabytes << 20
        return cache
    }

    private static func cost(of image: UIImage) -> Int {
        image.cgImage.map { $0.bytesPerRow * $0.height } ?? 0
    }

    /// How often the cover of each id was forgotten, so what is drawn from a cover is drawn again.
    private(set) var edits: [String: Int] = [:]

    /// Forgets a cover, in memory and on disk, after a new cover was written into the songs of `key`.
    func forget(_ key: String) {
        large.removeObject(forKey: key as NSString)
        small.removeObject(forKey: key as NSString)
        // The styled covers are kept by the cover and the sleeve's styles together.
        worn.removeAllObjects()
        wornLarge.removeAllObjects()
        missing.remove(key)
        edits[key, default: 0] += 1
        try? FileManager.default.removeItem(at: Self.file(for: key))
    }

    /// The large cover, when it is in memory already.
    func cached(_ song: Song) -> UIImage? {
        forgetPicturesIfOff()
        return given(song) ?? large.object(forKey: song.coverID as NSString)
    }

    /// A song that shows its own cover may have been given its album's.
    private func given(_ song: Song) -> UIImage? {
        given[song.coverID] ?? (song.ownCover == true ? given[song.albumID] : nil)
    }

    /// Gives the songs of `song`'s cover id this cover, in place of one read from a file or a Mac.
    func give(_ image: UIImage, for song: Song) {
        given[song.coverID] = image
        missing.remove(song.coverID)
    }

    /// The small cover, or the large one, when either is in memory already.
    func cachedThumbnail(_ song: Song) -> UIImage? {
        small.object(forKey: song.coverID as NSString) ?? cached(song)
    }

    /// The cover at up to `largePixels`, for the record, the lock screen and CarPlay.
    func image(for song: Song) async -> UIImage? {
        forgetPicturesIfOff()
        let key = song.coverID
        if let image = given(song) ?? large.object(forKey: key as NSString) { return image }
        if missing.contains(key) { return nil }
        if let task = pending[key] { return await task.value }
        let task = Task { [sources, shelf = sources?.shelf(of: song)] () -> UIImage? in
            if let image = await Self.fromDisk(key: key, pixels: Self.largePixels) { return image }
            if let data = await self.coverData(for: song, from: sources) {
                return await Task.detached(priority: .userInitiated) { () -> UIImage? in
                    guard let image = Self.prepared(data) else { return nil }
                    Self.writeToDisk(image, key: key)
                    return image
                }.value
            }
            // The artist's picture isn't written to disk as the song's cover (see `forgetPicturesIfOff`).
            guard let shelf else { return nil }
            return await self.picture(of: song, shelf: shelf)?.large
        }
        pending[key] = task
        let image = await task.value
        pending[key] = nil
        if let image {
            large.setObject(image, forKey: key as NSString, cost: picture(image) == nil ? Self.cost(of: image) : 0)
        } else if unanswered.remove(key) == nil, asked(song) {
            missing.insert(key)
        }
        return image
    }

    /// The encoded cover, asked for again after each pause while the Mac doesn't answer.
    private func coverData(for song: Song, from sources: CoverSources?) async -> Data? {
        guard let sources else { return nil }
        for pause in retryPauses + [nil] {
            do { return try await sources.coverData(for: song) } catch {
                guard let pause else { break }
                try? await Task.sleep(for: pause)
            }
        }
        unanswered.insert(song.coverID)
        return nil
    }

    /// Writes the covers of these songs' albums that aren't on disk yet, one at a time in the background, so that the vinyl
    /// cabinet has them before a riffle reaches them. New tags in the files drop their covers from the disk (`forget`).
    func warm(_ songs: [Song]) {
        warming?.cancel()
        let songs = Dictionary(songs.map { ($0.coverID, $0) }, uniquingKeysWith: { first, _ in first })
        warming = Task(priority: .utility) { [weak self] in
            let absent = await Task.detached(priority: .utility) { songs.keys.filter { !FileManager.default.fileExists(atPath: Self.file(for: $0).path) } }.value
            for key in absent {
                guard !Task.isCancelled, let self, let song = songs[key] else { return }
                guard given(song) == nil, !missing.contains(key), pending[key] == nil else { continue }
                let edit = edits[key]
                guard let data = try? await sources?.coverData(for: song),
                      let image = await Task.detached(priority: .utility, operation: { Self.prepared(data) }).value,
                      // Forgotten while it was read, so this may be the old cover.
                      edits[key] == edit, pending[key] == nil else { continue }
                await Task.detached(priority: .utility) { Self.writeToDisk(image, key: key) }.value
            }
        }
    }

    private var warming: Task<Void, Never>?

    /// The covers that were missing are asked for again: the artists' pictures came.
    func retryMissing() { missing.removeAll() }

    /// Noiseblend integration was turned off: the songs that showed an artist's picture show none.
    private func forgetPicturesIfOff() {
        guard !pictures.isEmpty, sources?.picturesAllowed != true else { return }
        pictures.removeAll()
        large.removeAllObjects()
        small.removeAllObjects()
        worn.removeAllObjects()
        wornLarge.removeAllObjects()
    }

    /// The artist's picture for a song of a shelf, at both sizes.
    private func picture(of song: Song, shelf: AlbumShelf) async -> (large: UIImage, small: UIImage)? {
        let key = shelf.rawValue + "|" + song.artist.lowercased()
        if let made = pictures[key] { return made }
        guard let data = await sources?.pictureData(of: song, shelf: shelf),
              let made = await Task.detached(priority: .userInitiated, operation: { () -> (large: UIImage, small: UIImage)? in
                  guard let large = Self.prepared(data), let cg = large.cgImage else { return nil }
                  return (large, UIImage(cgImage: Self.scaled(cg, to: Self.smallPixels, redraw: false)))
              }).value
        else { return nil }
        if pictures.count >= 40 { pictures.removeAll() }
        pictures[key] = made
        return made
    }

    /// The artist's picture that the large image is, if it is one.
    private func picture(_ image: UIImage) -> (large: UIImage, small: UIImage)? {
        pictures.values.first { $0.large === image }
    }

    private func asked(_ song: Song) -> Bool {
        sources?.asked(song) ?? (song.macID == nil)
    }

    /// The cover at up to `smallPixels`, for song rows, album sleeves and the mini player.
    func thumbnail(for song: Song) async -> UIImage? {
        forgetPicturesIfOff()
        let key = song.coverID
        if let image = small.object(forKey: key as NSString) { return image }
        if missing.contains(key) { return nil }
        if let task = pendingSmall[key] { return await task.value }
        let task = Task { () -> UIImage? in
            if let image = await Self.fromDisk(key: key, pixels: Self.smallPixels) { return image }
            // Not on disk yet: the large cover is made first, which writes it there. An artist's picture has its own small one.
            guard let large = await self.image(for: song) else { return nil }
            if let picture = self.picture(large) { return picture.small }
            return await Self.fromDisk(key: key, pixels: Self.smallPixels) ?? large
        }
        pendingSmall[key] = task
        let image = await task.value
        pendingSmall[key] = nil
        if let image {
            let shared = pictures.values.contains { $0.small === image }
            small.setObject(image, forKey: key as NSString, cost: shared ? 0 : Self.cost(of: image))
        }
        return image
    }

    /// The small cover with the styles of its album's sleeve drawn in, when it is in memory already.
    func cachedWorn(_ song: Song, wear: SleeveWear) -> UIImage? {
        worn.object(forKey: Self.wornKey(song, wear) as NSString)
    }

    /// The small cover with the styles of its album's sleeve drawn in, for the riffle. The styles are drawn once,
    /// away from the main thread, and the riffle then only moves the picture.
    func wornThumbnail(for song: Song, wear: SleeveWear) async -> UIImage? {
        let key = Self.wornKey(song, wear)
        if let image = worn.object(forKey: key as NSString) { return image }
        if let task = pendingWorn[key] { return await task.value }
        let task = Task { () -> UIImage? in
            guard let plain = await self.thumbnail(for: song) else { return nil }
            guard let cover = plain.cgImage else { return plain }
            return await Task.detached(priority: .userInitiated) { () -> UIImage? in
                SleeveStyleDrawing.draw(cover, wear: wear, pixels: Self.smallPixels).map { UIImage(cgImage: $0) }
            }.value ?? plain
        }
        pendingWorn[key] = task
        let image = await task.value
        pendingWorn[key] = nil
        if let image { worn.setObject(image, forKey: key as NSString, cost: Self.cost(of: image)) }
        return image
    }

    /// The cover at `largePixels` with the styles of its album's sleeve drawn in, for the sleeve in front of the riffle,
    /// which shows larger than the small cover's pixels.
    func wornImage(for song: Song, wear: SleeveWear) async -> UIImage? {
        let key = Self.wornKey(song, wear)
        if let image = wornLarge.object(forKey: key as NSString) { return image }
        if let task = pendingWornLarge[key] { return await task.value }
        let task = Task { () -> UIImage? in
            guard let plain = await self.image(for: song) else { return nil }
            guard let cover = plain.cgImage else { return plain }
            return await Task.detached(priority: .userInitiated) { () -> UIImage? in
                SleeveStyleDrawing.draw(cover, wear: wear, pixels: Self.largePixels).map { UIImage(cgImage: $0) }
            }.value ?? plain
        }
        pendingWornLarge[key] = task
        let image = await task.value
        pendingWornLarge[key] = nil
        if let image { wornLarge.setObject(image, forKey: key as NSString, cost: Self.cost(of: image)) }
        return image
    }

    private static func wornKey(_ song: Song, _ wear: SleeveWear) -> String { song.coverID + "\u{1F}" + wear.id }

    nonisolated static func embeddedData(in file: URL) async -> Data? {
        let asset = AVURLAsset(url: file)
        guard let items = try? await asset.load(.commonMetadata) else { return nil }
        for item in items where item.commonKey == .commonKeyArtwork {
            if let data = try? await item.load(.dataValue) { return data }
        }
        // A FLAC's picture is only among the items of `metadata`, as `vorb/METADATA_BLOCK_PICTURE`, with the image as its data.
        guard file.pathExtension.lowercased() == "flac" else { return nil }
        for item in (try? await asset.load(.metadata)) ?? [] where item.commonKey == .commonKeyArtwork {
            if let data = try? await item.load(.dataValue), !data.isEmpty { return data }
        }
        return nil
    }

    /// The cover upright, without the black bars of a video thumbnail and cropped to a square, so the songs face, the
    /// record, CarPlay and the Lock Screen all show it filled, at no more than `largePixels` and already decoded.
    nonisolated static func prepared(_ data: Data) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              // Twice the final size, so a 16:9 thumbnail still has enough pixels once its bars are cropped.
              let decoded = thumbnail(of: source, pixels: largePixels * 2)
        else { return nil }
        let trimmed = CoverTrim.filled(decoded)
        return UIImage(cgImage: scaled(trimmed ?? decoded, to: largePixels, redraw: trimmed != nil))
    }

    /// Scales the image down to `pixels` on its longest side. A crop shares the memory of the whole image, so a cropped
    /// image is drawn into its own bitmap even when it is small enough.
    private nonisolated static func scaled(_ image: CGImage, to pixels: Int, redraw: Bool) -> CGImage {
        let longest = max(image.width, image.height)
        guard longest > pixels || redraw else { return image }
        let scale = min(1, Double(pixels) / Double(longest))
        let width = max(1, Int((Double(image.width) * scale).rounded())), height = max(1, Int((Double(image.height) * scale).rounded()))
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return image }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage() ?? image
    }

    private nonisolated static func thumbnail(of source: CGImageSource, pixels: Int) -> CGImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: pixels,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    // MARK: Disk

    /// Covers on disk, trimmed and at `largePixels`, as JPEG. In Caches, so iOS may empty it when storage runs low.
    private nonisolated static let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Covers", isDirectory: true)
    /// The disk cache stays under this size; the covers used longest ago go first.
    private nonisolated static let diskLimit = 120 << 20

    nonisolated static func file(for key: String) -> URL {
        let name = SHA256.hash(data: Data(key.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
        return folder.appendingPathComponent(name + ".jpg")
    }

    private nonisolated static func fromDisk(key: String, pixels: Int) async -> UIImage? {
        await Task.detached(priority: .userInitiated) { () -> UIImage? in
            let url = file(for: key)
            guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
                  let image = thumbnail(of: source, pixels: pixels)
            else { return nil }
            // Marks it as used, for the sweep.
            try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
            return UIImage(cgImage: image)
        }.value
    }

    private nonisolated static func writeToDisk(_ image: UIImage, key: String) {
        guard let cg = image.cgImage else { return }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        guard let destination = CGImageDestinationCreateWithURL(file(for: key) as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(destination, cg, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        CGImageDestinationFinalize(destination)
    }

    /// Keeps the disk cache under `diskLimit`, once per launch, at background priority.
    private nonisolated static func sweepDisk() {
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey]
        guard let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys) else { return }
        let entries = files.compactMap { url -> (url: URL, size: Int, used: Date)? in
            guard let values = try? url.resourceValues(forKeys: Set(keys)) else { return nil }
            return (url, values.fileSize ?? 0, values.contentModificationDate ?? .distantPast)
        }.sorted { $0.used > $1.used }
        var total = 0
        for entry in entries {
            total += entry.size
            if total > diskLimit { try? FileManager.default.removeItem(at: entry.url) }
        }
    }
}
