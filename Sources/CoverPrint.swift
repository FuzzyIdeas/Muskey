import CoreGraphics
import CryptoKit
import Foundation
import ImageIO

/// Tells the different covers among the songs of an album apart, for the picker of the album's cover. Two songs of one
/// album often carry the same picture at another size or saved again as another JPEG, so the pictures are compared
/// rather than their bytes: each one is shrunk to a small square, without the black bars of a video thumbnail.
struct CoverPrint: Sendable {
    static let side = 16
    /// How far apart two channels may be on average, of 255, in two copies of the same picture.
    static let tolerance = 7.0
    /// How far apart any one channel may be. Two covers of one design, or two dark ones, are close on average and differ
    /// in one place, like the lettering.
    static let peak = 40

    let pixels: [UInt8]

    init?(_ data: Data) {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: 192,
              ] as [CFString: Any] as CFDictionary)
        else { return nil }
        let square = CoverTrim.filled(image) ?? image
        let side = Self.side
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        let drawn = pixels.withUnsafeMutableBytes { bytes -> Bool in
            guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let context = CGContext(data: bytes.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                          space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
            else { return false }
            context.interpolationQuality = .high
            context.draw(square, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard drawn else { return nil }
        self.pixels = pixels
    }

    /// The two prints are of the same picture.
    func matches(_ other: CoverPrint) -> Bool {
        var sum = 0
        for i in pixels.indices where i % 4 != 3 {
            let apart = abs(Int(pixels[i]) - Int(other.pixels[i]))
            guard apart <= Self.peak else { return false }
            sum += apart
        }
        return Double(sum) / Double(Self.side * Self.side * 3) <= Self.tolerance
    }

    /// One picture, and the songs that carry it, in the order they were given.
    struct Group: Sendable {
        var ids: [String]
        let data: Data
    }

    /// Groups found in different places, with those of the same picture joined, in the order of `order`.
    static func merged(_ groups: [Group], order: [String]) async -> [Group] {
        let place = Dictionary(order.enumerated().map { ($1, $0) }) { first, _ in first }
        let first = { (group: Group) in group.ids.compactMap { place[$0] }.min() ?? .max }
        let sorted = groups.filter { !$0.ids.isEmpty }.sorted { first($0) < first($1) }
        return await Self.groups(sorted.enumerated().map { (String($0), $1) }) { $0.data }.map { joined in
            let ids = joined.ids.compactMap(Int.init).flatMap { sorted[$0].ids }
            return Group(ids: ids.sorted { place[$0] ?? .max < place[$1] ?? .max }, data: joined.data)
        }
    }

    /// The different covers of `songs`, in the order that they first come up. Songs without a cover are left out.
    static func groups<Place: Sendable>(_ songs: [(String, Place)], cover: @Sendable (Place) async -> Data?) async -> [Group] {
        var groups: [Group] = [], prints: [CoverPrint] = []
        // Most songs of an album carry the very same bytes, which need no decoding.
        var known: [SHA256.Digest: Int] = [:]
        for (id, place) in songs {
            guard !Task.isCancelled, let data = await cover(place), !data.isEmpty else { continue }
            let digest = SHA256.hash(data: data)
            if let i = known[digest] {
                groups[i].ids.append(id)
                continue
            }
            guard let print = CoverPrint(data) else { continue }
            if let i = prints.firstIndex(where: { $0.matches(print) }) {
                known[digest] = i
                groups[i].ids.append(id)
            } else {
                known[digest] = groups.count
                groups.append(Group(ids: [id], data: data))
                prints.append(print)
            }
        }
        return groups
    }
}
