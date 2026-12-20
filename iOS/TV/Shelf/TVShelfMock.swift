import os
import TVServices
import UIKit

private let log = Logger(subsystem: "com.lowtechguys.Muskey", category: "TVShelf")

/// Test flags of the Top Shelf, for the simulator:
///
/// - `--mock-shelf` fills the shelf with made-up albums and playlists of a Mac named "mock", with drawn covers.
/// - `--shelf-dump` writes the sections that the extension returns to `TopShelf/dump.txt` in the App Group, and
///   prints them.
@MainActor
enum TVShelfMock {
    static func setUp() {
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("--mock-shelf") { fill() }
        if arguments.contains("--shelf-dump") { dump() }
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

    /// A drawn cover: two muted hues and a pattern of rings, stripes, a sun or waves.
    private static func cover(_ hues: (Double, Double), pattern: Int) -> String? {
        let side = 600.0
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let first = UIColor(hue: hues.0, saturation: 0.38, brightness: 0.62, alpha: 1)
        let second = UIColor(hue: hues.1, saturation: 0.3, brightness: 0.3, alpha: 1)
        let light = UIColor(hue: hues.0, saturation: 0.18, brightness: 0.9, alpha: 1)
        let data = UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).jpegData(withCompressionQuality: 0.9) { context in
            let cg = context.cgContext
            if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: [first.cgColor, second.cgColor] as CFArray, locations: [0, 1]) {
                cg.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: side, y: side), options: [])
            }
            light.withAlphaComponent(0.75).setStroke()
            light.withAlphaComponent(0.8).setFill()
            switch pattern {
            case 0:
                for ring in 0 ..< 6 {
                    let inset = 60 + Double(ring) * 34
                    cg.setLineWidth(6)
                    cg.strokeEllipse(in: CGRect(x: inset, y: inset, width: side - inset * 2, height: side - inset * 2))
                }
            case 1:
                for stripe in 0 ..< 7 {
                    cg.fill(CGRect(x: 0, y: 90 + Double(stripe) * 64, width: side, height: 22 - Double(stripe) * 2))
                }
            case 2:
                cg.fillEllipse(in: CGRect(x: side * 0.3, y: side * 0.22, width: side * 0.4, height: side * 0.4))
                second.withAlphaComponent(0.9).setFill()
                cg.fill(CGRect(x: 0, y: side * 0.62, width: side, height: side * 0.38))
            default:
                cg.setLineWidth(8)
                for wave in 0 ..< 5 {
                    let y = 150 + Double(wave) * 70
                    cg.move(to: CGPoint(x: 0, y: y))
                    for x in stride(from: 0.0, through: side, by: 10) {
                        cg.addLine(to: CGPoint(x: x, y: y + sin(x / 48 + Double(wave)) * 22))
                    }
                    cg.strokePath()
                }
            }
        }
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
