import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import Observation
import os
import UniformTypeIdentifiers

private let log = Logger(subsystem: "com.lowtechguys.Muskey", category: "PresetArt")

extension SongPreset {
    /// The painted picture under the grooves of a preset's cover. The preset holds only its id, and the picture is a file
    /// that the devices get from each other (`PresetArt`), since the whole list of presets is sent with every change.
    struct Art: Codable, Equatable, Hashable, Sendable {
        /// The start of the picture's SHA-256.
        var id: String
        /// The kinds of sleeve of this picture and of the ones before it (`RecordSleeve`), and what they showed, the latest
        /// first. The next picture is asked to be another idea on another kind of sleeve.
        var styles: [String] = []
        var ideas: [String] = []
        /// The family of its colours, which the pictures of other presets stay away from.
        var colours: String?
    }
}

/// The files of the painted pictures, the same on every device: JPEGs named by the hash of their content.
enum PresetArt {
    static let side = 1024
    /// The Mac's server takes requests of 1 MB, and the picture goes there as Base64.
    static let mostBytes = 600_000

    /// A picture came, from Gemini or from another device. The covers that wait for it are drawn again.
    static let arrived = Notification.Name("com.lowtechguys.Muskey.presetArtArrived")
    private static let count = OSAllocatedUnfairLock(initialState: 0)
    /// Grows with every picture that came, for the caches of what is drawn from them.
    static var arrivals: Int { count.withLock { $0 } }

    /// Self-tests and renders keep theirs somewhere else.
    nonisolated(unsafe) static var testFolder: URL?

    static var folder: URL {
        if let testFolder { return testFolder }
        #if os(tvOS)
            return FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appending(path: "PresetArt", directoryHint: .isDirectory)
        #elseif os(macOS)
            return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appending(path: "Muskey/PresetArt", directoryHint: .isDirectory)
        #else
            return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appending(path: "PresetArt", directoryHint: .isDirectory)
        #endif
    }

    /// Nil for anything but an id, since ids also come from other devices and end up in a path.
    static func url(_ id: String) -> URL? {
        guard id.count == 24, id.allSatisfy({ $0.isHexDigit && !$0.isUppercase }) else { return nil }
        return folder.appending(path: "\(id).jpg")
    }

    static func has(_ id: String) -> Bool { url(id).map { FileManager.default.fileExists(atPath: $0.path) } ?? false }

    static func data(_ id: String) -> Data? { url(id).flatMap { try? Data(contentsOf: $0) } }

    /// The pictures on this device.
    static var all: [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { $0.hasSuffix(".jpg") }.map { String($0.dropLast(4)) }.filter { url($0) != nil }
    }

    static func id(of data: Data) -> String { SHA256.hash(data: data).prefix(12).map { String(format: "%02x", $0) }.joined() }

    /// Keeps a picture and gives its id. Nil when it isn't a picture, or not the one that `expected` names.
    @discardableResult
    static func keep(_ data: Data, expected: String? = nil) -> String? {
        let id = id(of: data)
        guard expected == nil || expected == id, data.count <= mostBytes, let url = url(id), let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetType(source).map({ UTType($0 as String) == .jpeg }) == true, CGImageSourceGetCount(source) > 0 else { return nil }
        if !has(id) {
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try data.write(to: url, options: .atomic)
            } catch {
                log.error("a picture wasn't kept: \(error.localizedDescription, privacy: .public)")
                return nil
            }
        }
        count.withLock { $0 += 1 }
        DispatchQueue.main.async { NotificationCenter.default.post(name: arrived, object: id) }
        return id
    }

    /// Deletes the pictures that no preset uses any more. The recent ones stay, since a preset with one may still be on its
    /// way from another device.
    static func tidy(keeping list: SongPresetList, now: Date = Date()) {
        let used = Set(list.presets.values.compactMap { $0.art?.id })
        for id in all where !used.contains(id) {
            guard let url = url(id), let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate,
                  now.timeIntervalSince(date) > 30 * 86400 else { continue }
            try? FileManager.default.removeItem(at: url)
        }
    }

    /// The picture at about the size that it is drawn at.
    static func image(_ id: String, pixels: Int) -> CGImage? {
        guard let url = url(id), let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: min(max(pixels, 64), side),
        ] as CFDictionary)
    }

    /// A picture in any format as the square JPEG that is kept, small enough to be sent.
    static func jpeg(_ data: Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), let whole = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        let short = min(whole.width, whole.height), pixels = min(short, side)
        guard short >= 256, let square = whole.cropping(to: CGRect(x: (whole.width - short) / 2, y: (whole.height - short) / 2, width: short, height: short)),
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.draw(square, in: CGRect(x: 0, y: 0, width: pixels, height: pixels))
        guard let image = context.makeImage() else { return nil }
        // Paper grain makes a large file, which a little less quality brings down without a visible change under the grooves.
        for quality in [0.84, 0.74, 0.62, 0.5, 0.35] {
            let out = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
            CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
            guard CGImageDestinationFinalize(destination) else { return nil }
            if out.length <= mostBytes { return out as Data }
        }
        return nil
    }

    /// What a Mac answers about its pictures, so that a device sends the ones that it lacks and fetches the others.
    struct Listing: Codable, Sendable {
        var ids: [String]
        /// The Mac can paint, for a device that has no key itself.
        var paints: Bool
    }
}

/// The covers that are painted now, for the editors and the grids. One picture at a time for each preset.
@MainActor @Observable
final class PresetPainting {
    static let shared = PresetPainting()

    private(set) var running: Set<String> = []
    /// Why the last try of a preset gave no picture, until the next one.
    private(set) var failures: [String: String] = [:]
    @ObservationIgnored private var receivers: [String: (SongPreset.Art) -> Void] = [:]
    @ObservationIgnored private var tasks: [String: Task<Void, Never>] = [:]

    /// Paints a cover, and gives it to `done`, or to the receiver that took its place.
    func start(_ id: String, _ paint: @escaping @Sendable () async throws -> SongPreset.Art, done: @escaping (SongPreset.Art) -> Void) {
        guard running.insert(id).inserted else { return }
        failures[id] = nil
        receivers[id] = done
        tasks[id] = Task {
            do {
                let art = try await paint()
                if !Task.isCancelled { receivers[id]?(art) }
            } catch {
                if !Task.isCancelled, !(error is CancellationError) {
                    failures[id] = (error as? any PresetPaintingFailure)?.shown ?? "Not reachable"
                    log.notice("no picture: \((error as? any PresetPaintingFailure)?.logged ?? error.localizedDescription, privacy: .public)")
                }
            }
            running.remove(id)
            receivers[id] = nil
            tasks[id] = nil
        }
    }

    /// The editor was saved during the painting, and the picture goes to the saved preset.
    func hand(_ id: String, to receiver: @escaping (SongPreset.Art) -> Void) {
        if running.contains(id) { receivers[id] = receiver }
    }

    func cancel(_ id: String) { tasks[id]?.cancel() }

    /// A failure is forgotten with the editor that showed it.
    func forget(_ id: String) { failures[id] = nil }

    /// Made-up states, for renders.
    func preview(running: Set<String>, failures: [String: String] = [:]) { (self.running, self.failures) = (running, failures) }
}

/// An error that says why there is no picture: in two or three words on the row of the button, and in full in the log.
protocol PresetPaintingFailure: Error {
    var shown: String { get }
    var logged: String { get }
}

#if DEBUG
    extension PresetArt {
        /// `--preset-art=DIR`, for renders and simulators: the presets of `DIR/presets.json` with their pictures in `DIR/art`.
        static func testList() -> SongPresetList? {
            guard let flag = ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix("--preset-art=") }) else { return nil }
            let folder = URL(fileURLWithPath: String(flag.dropFirst(13)))
            testFolder = folder.appending(path: "art")
            return (try? Data(contentsOf: folder.appending(path: "presets.json"))).flatMap { try? JSONDecoder().decode(SongPresetList.self, from: $0) }
        }
    }
#endif
