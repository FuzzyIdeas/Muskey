import os
import TVServices
import UIKit

private let log = Logger(subsystem: "com.lowtechguys.Muskey", category: "TVShelf")

/// Test flags of the Top Shelf, for the simulator:
///
/// - `--mock-shelf` fills the shelf with made-up albums and playlists of a Mac named "mock", with drawn covers.
/// - `--shelf-dump` writes the sections that the extension returns to `Library/Caches/TopShelf/dump.txt` in the App Group, and
///   prints them.
/// - `--shelf-link=<muskey://tv/… link>` opens the link as an item of the Top Shelf does. `simctl openurl` asks
///   "Open in Muskey?" first, and the simulator takes no remote presses to answer it.
@MainActor
enum TVShelfMock {
    static func setUp() {
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("--mock-shelf") { fill() }
        if arguments.contains("--shelf-dump") { dump() }
        if let link = arguments.first(where: { $0.hasPrefix("--shelf-link=") }).flatMap({ URL(string: String($0.dropFirst("--shelf-link=".count))) }) {
            TVShelfLinks.handle(url: link)
        }
    }

    private static let albums: [(album: String, artist: String, hues: (Double, Double), pattern: Int)] = [
        ("Harbour Lights", "Fen Ashby", (0.58, 0.08), 0),
        ("Paper Lanterns", "The Quiet Hours", (0.07, 0.12), 1),
        ("Salt and Cedar", "Mara Quill", (0.33, 0.12), 2),
        ("Low Tide Radio", "Orrin Vale", (0.52, 0.62), 3),
        ("Glass Orchard", "Juniper Static", (0.86, 0.95), 1),
        ("Northbound", "Ellis Marrow", (0.62, 0.7), 2),
        ("Velvet Hours", "Nadia Corve", (0.97, 0.05), 0),
    ]

    private static let playlists: [(album: String, hues: (Double, Double), pattern: Int)] = [
        ("Road Trip", (0.1, 0.55), 3),
        ("Sunday Morning", (0.14, 0.3), 0),
        ("Ballads to Practise", (0.75, 0.6), 2),
        ("Late Night", (0.66, 0.8), 1),
    ]

    /// Three albums and a playlist that played, newest first, and four playlists of the Mac.
    private static func fill() {
        let recorder = TVShelfRecorder.shared
        let mac = "mock"
        var playlistEntries: [TVShelfEntry] = []
        for (index, playlist) in playlists.enumerated() {
            var entry = TVShelfEntry(mac: mac, kind: .playlist, album: playlist.album, artist: "Various Artists",
                                     playlist: "https://www.youtube.com/playlist?list=mock\(index)")
            entry.cover = cover(playlist.hues, pattern: playlist.pattern)
            playlistEntries.append(entry)
        }
        var recent: [TVShelfEntry] = []
        let now = Date()
        for (index, album) in albums.enumerated() {
            var entry = TVShelfEntry(mac: mac, kind: .album, album: album.album, artist: album.artist)
            entry.played = now.addingTimeInterval(-Double(index + 1) * 3600)
            entry.cover = cover(album.hues, pattern: album.pattern)
            recent.append(entry)
        }
        // The second playlist played between the first and the second album.
        var played = playlistEntries[1]
        played.played = now.addingTimeInterval(-1800)
        recent.insert(played, at: 1)
        recorder.change { state in
            state = TVShelfState(recent: recent, playlists: playlistEntries, playlistsMac: mac, playlistsChecked: now)
        }
        log.notice("mock shelf: \(recent.count) recently played, \(playlistEntries.count) playlists")
    }

    /// A drawn cover, written as the recorder writes covers.
    private static func cover(_ hues: (Double, Double), pattern: Int) -> String? {
        let data = TVShelfArt.drawn(hues: hues, pattern: pattern)
        let name = TVShelfRecorder.coverName(data)
        guard TVShelfRecorder.writeCover(data, name: name, side: TVShelfRecorder.coverSide) else { return nil }
        return name
    }

    /// The sections and items that the extension returns for the state that is saved now.
    private static func dump() {
        var lines: [String] = []
        guard let content = TVShelfStore.content() as? TVTopShelfSectionedContent else {
            lines.append("no content: the static Top Shelf image shows")
            write(lines)
            return
        }
        lines.append("square image size: \(TVTopShelfSectionedContent.imageSize(for: .square))")
        for section in content.sections {
            lines.append("section: \(section.title ?? "")")
            for item in section.items {
                let image = item.imageURL(for: .screenScale2x)
                let exists = image.map { FileManager.default.fileExists(atPath: $0.path) } ?? false
                lines.append("  item: \(item.title ?? "") [\(item.identifier)]")
                lines.append("    image: \(image?.lastPathComponent ?? "none")\(exists ? "" : " (missing)")")
                lines.append("    play: \(item.playAction?.url.absoluteString ?? "none")")
                lines.append("    show: \(item.displayAction?.url.absoluteString ?? "none")")
            }
        }
        write(lines)
    }

    private static func write(_ lines: [String]) {
        let text = lines.joined(separator: "\n") + "\n"
        print(text)
        if let file = TVShelfStore.folder?.appending(path: "dump.txt") {
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? Data(text.utf8).write(to: file, options: .atomic)
        }
        log.notice("shelf dump:\n\(text, privacy: .public)")
    }
}
