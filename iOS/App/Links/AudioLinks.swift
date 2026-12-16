#if APPSTORE
    import AVFoundation
    import Foundation
    import os
    import UIKit

    private let log = Logger(subsystem: "com.lowtechguys.Muskey", category: "Links")

    /// Downloads a link to an audio file, like `https://example.com/song.mp3`, into the Muskey folder as it is, with the
    /// file's tags.
    @MainActor
    final class AudioLinks: PhoneLinkService {
        static let shared = AudioLinks()

        enum Failure: Error, LocalizedError {
            case notAudio
            case status(Int)

            var errorDescription: String? {
                switch self {
                case .notAudio: "The link isn't an audio file"
                case let .status(code): "The site answered \(code)"
                }
            }
        }

        /// The kinds of audio file that the player opens. Videos, which the library also lists, aren't audio links.
        static let extensions: Set<String> = ["mp3", "m4a", "aac", "wav", "aif", "aiff", "flac", "caf", "alac"]

        static func isAudioFile(_ url: URL) -> Bool {
            guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return false }
            return extensions.contains(url.pathExtension.lowercased())
        }

        /// The file's name without its extension, which the library also shows for a file without a title tag.
        static func title(of url: URL) -> String {
            let name = url.deletingPathExtension().lastPathComponent.trimmingCharacters(in: .whitespaces)
            return name.isEmpty ? url.lastPathComponent : name
        }

        func details(of link: URL) async throws -> MacWire.LinkDetails {
            guard Self.isAudioFile(link) else { throw Failure.notAudio }
            var site = link.host() ?? ""
            if site.hasPrefix("www.") { site.removeFirst(4) }
            return MacWire.LinkDetails(kind: .song, site: site, title: Self.title(of: link), link: link.absoluteString)
        }

        /// Downloads the file into the Muskey folder under its own name and adds it to the library. A file of that name
        /// with the same content is kept as it is, and other content takes the next free name, as for a file opened
        /// from another app. iOS gives the download some time to finish after the app leaves the screen.
        func download(link: URL, names _: MacWire.LinkNames?, progress: @Sendable @escaping (Double) -> Void) async throws -> URL {
            guard Self.isAudioFile(link) else { throw Failure.notAudio }
            let background = UIApplication.shared.beginBackgroundTask(withName: "Download a song") {}
            defer { if background != .invalid { UIApplication.shared.endBackgroundTask(background) } }
            progress(0)
            let watcher = DownloadProgress(progress)
            let (temporary, response) = try await URLSession.shared.download(from: link, delegate: watcher)
            defer { try? FileManager.default.removeItem(at: temporary) }
            let status = (response as? HTTPURLResponse)?.statusCode ?? 200
            guard (200 ..< 300).contains(status) else { throw Failure.status(status) }
            // A page in place of the file, as a site that asks for a login sends.
            if let type = response.mimeType?.lowercased(), type.hasPrefix("text/") { throw Failure.notAudio }

            // The file is checked under its own extension, which tells AVFoundation its kind.
            let named = temporary.deletingLastPathComponent().appending(path: "\(UUID().uuidString).\(link.pathExtension.lowercased())")
            try FileManager.default.moveItem(at: temporary, to: named)
            defer { try? FileManager.default.removeItem(at: named) }
            guard (try? await AVURLAsset(url: named).loadTracks(withMediaType: .audio).isEmpty) == false else { throw Failure.notAudio }

            try FileManager.default.createDirectory(at: Library.folder, withIntermediateDirectories: true)
            // The copy hashes both files, which takes a moment for a long song, so it runs off the main thread.
            let dest = Library.folder.appending(path: Self.fileName(for: link))
            let target = await Task.detached { AppModel.copyIn(named, to: dest) }.value
            guard FileManager.default.fileExists(atPath: target.path) else { throw Failure.notAudio }
            await AppModel.shared?.library.scanLocal()
            progress(1)
            log.notice("downloaded \(target.lastPathComponent, privacy: .public)")
            return target
        }

        func albumLinks(searching _: String) async throws -> [URL] { [] }

        func addAlbum(_: MacWire.LinkDetails, link _: URL, known _: [(title: String, artist: String?, file: URL?)], previous _: AlbumStatus?,
                      sync _: PlaylistAlbumSync?, progress _: @Sendable @escaping (AlbumStatus) -> Void) async throws -> AlbumStatus {
            throw Failure.notAudio
        }

        /// The link's file name, like `Song.mp3`, without characters that a file name can't hold.
        static func fileName(for link: URL) -> String {
            // The last path component comes decoded already, so a name with a % in it keeps it.
            let base = link.deletingPathExtension().lastPathComponent
                .replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
                .trimmingCharacters(in: .whitespaces)
            return "\(base.isEmpty ? "Song" : base).\(link.pathExtension.lowercased())"
        }
    }

    /// Reports the share of the file that came, as URLSession counts it.
    private final class DownloadProgress: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        private let report: @Sendable (Double) -> Void
        private var observation: NSKeyValueObservation?

        init(_ report: @escaping @Sendable (Double) -> Void) {
            self.report = report
        }

        func urlSession(_: URLSession, didCreateTask task: URLSessionTask) {
            observation = task.progress.observe(\.fractionCompleted) { [report] progress, _ in report(progress.fractionCompleted * 0.95) }
        }
    }

    /// A check of AudioLinks and of the Mac's lyrics answer on a simulator, one step per launch, written to
    /// Library/Caches/store-selftest.log and ended with a `DONE` line:
    /// - `--store-selftest=link --store-link=<url>` reads and downloads a link to an audio file
    /// - `--store-selftest=lyrics --store-lyrics=<path>` reads a saved answer of the Mac's `GET /api/lyrics`
    /// - `--store-selftest=maclyrics --store-title=<title> --store-artist=<artist>` asks the paired Mac for lyrics
    @MainActor
    enum StoreSelfTest {
        static func startIfAsked() {
            guard let step = value("--store-selftest=") else { return }
            Task { @MainActor in
                var tries = 0
                while AppModel.shared == nil, tries < 100 {
                    tries += 1
                    try? await Task.sleep(for: .milliseconds(100))
                }
                log("STEP \(step)")
                do {
                    try await run(step)
                } catch {
                    log("FAIL \(error.localizedDescription)")
                }
                log("DONE \(step)")
            }
        }

        private static func run(_ step: String) async throws {
            switch step {
            case "link":
                guard let url = value("--store-link=").flatMap(URL.init(string:)) else { return log("FAIL no --store-link") }
                log("links service \(String(describing: type(of: AppModel.shared?.links as Any)))")
                log("accepted \(AudioLinks.isAudioFile(url))")
                let details = try await AudioLinks.shared.details(of: url)
                log("details kind=\(details.kind.rawValue) site=\(details.site) title=\(details.title)")
                let file = try await AudioLinks.shared.download(link: url, names: nil) { _ in }
                log("file \(file.lastPathComponent)")
                let song = AppModel.shared?.library.localSongs.first { $0.source.path == file.lastPathComponent }
                log("library song \(song.map { "\($0.title) / \($0.artist)" } ?? "none")")
                if let song { log("matched \(AppModel.shared?.library.matches(of: [details.song!]).values.first?.id == song.id)") }
            case "lyrics":
                guard let path = value("--store-lyrics=") else { return log("FAIL no --store-lyrics") }
                let data = try Data(contentsOf: URL(fileURLWithPath: path))
                let answer = try JSONDecoder().decode(MacWire.FoundLyrics.self, from: data).answer
                switch answer {
                case let .found(lyrics):
                    log("found \(lyrics.lines.count) lines, synced \(lyrics.timing == .synced), first \(lyrics.lines.first?.text ?? "")")
                default: log("answer \(answer)")
                }
            case "maclyrics":
                let title = value("--store-title=") ?? "Yesterday"
                let artist = value("--store-artist=") ?? "The Beatles"
                log("paired \(AppModel.shared?.macLink?.current != nil)")
                let answer = await LiveLyricsService.macLyrics((title: title, artist: artist, album: nil, duration: nil))
                switch answer {
                case let .found(lyrics):
                    log("found \(lyrics.lines.count) lines, synced \(lyrics.timing == .synced), first \(lyrics.lines.first?.text ?? "")")
                default: log("answer \(answer)")
                }
            default: log("FAIL unknown step")
            }
        }

        private static func value(_ prefix: String) -> String? {
            ProcessInfo.processInfo.arguments.first { $0.hasPrefix(prefix) }.map { String($0.dropFirst(prefix.count)) }
        }

        private static func log(_ line: String) {
            let file = URL.cachesDirectory.appending(path: "store-selftest.log")
            let text = line + "\n"
            if let handle = try? FileHandle(forWritingTo: file) {
                handle.seekToEndOfFile()
                handle.write(Data(text.utf8))
                try? handle.close()
            } else {
                try? Data(text.utf8).write(to: file)
            }
        }
    }

    extension LiveServices {
        static func links() -> PhoneLinkService? {
            AudioLinks.shared
        }
    }
#endif
