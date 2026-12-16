import Foundation

/// The sleeve of an album made of a long recording: one of the styles that Muskey draws, the version that Shuffle drew,
/// and the photo of the session that the Photo style shows.
struct SessionSleeve: Codable, Equatable, Sendable {
    enum Style: String, Codable, CaseIterable, Sendable {
        case stripes, dots, photo, date, lines, record, field
    }

    var style: Style
    var seed: Int
    /// The photo library's id of the photo on a Photo sleeve.
    var photo: String?

    /// The style that a new album gets: a photo of the session when there is one, otherwise one of the drawn styles,
    /// picked by the recording's id so that every session doesn't get the same sleeve.
    static func automatic(id: UUID, photos: [String]) -> SessionSleeve {
        if let first = photos.first { return SessionSleeve(style: .photo, seed: 0, photo: first) }
        let drawn = Style.allCases.filter { $0 != .photo }
        let pick = Int(id.uuid.0) % drawn.count
        return SessionSleeve(style: drawn[pick], seed: Int(id.uuid.1) % 3)
    }
}

/// A track of an album made of a long recording: its file in the album's folder, its name, and the times of the
/// recording that it holds, joined without the time between them.
struct SessionAlbumTrack: Codable, Equatable, Sendable {
    var file: String
    var name: String
    var parts: [ClosedRange<Double>]
    var key: String?
    var bpm: Double?
    /// The kind heard in each second of the track, one letter each (`SessionExport.letter`), for the lines that show
    /// while it plays. Nil for a track written before the kinds were kept.
    var kinds: String?

    var length: Double { parts.reduce(0) { $0 + $1.upperBound - $1.lowerBound } }
}

/// The album that Export made of a long recording. The recording stays as it was, so Edit parts can open it again and
/// Update album writes the tracks again into the same folder.
struct SessionAlbum: Codable, Equatable, Sendable {
    var name: String
    /// The album's folder, relative to the Muskey folder: `Sessions/<name>`.
    var folder: String
    var sleeve: SessionSleeve
    var tracks: [SessionAlbumTrack]
    var exported: Date
    /// Where the session was recorded, read from the place of its photos. Nil without photos that have a place.
    var place: String?
    /// The photo library's ids of the photos taken while the session was recorded.
    var photos: [String]?
    /// The format of the tracks, which Save changes writes them in again. Nil for an album made before it was kept.
    var format: SessionFormat?
}

/// A row of the Export sheet: a track of the recording, which goes in the album while it's on.
struct SessionExportRow: Identifiable, Equatable, Sendable {
    var id: Double { parts.first?.lowerBound ?? 0 }
    var parts: [ClosedRange<Double>]
    var name: String
    var kind: SoundKind
    var on: Bool

    var length: Double { parts.reduce(0) { $0 + $1.upperBound - $1.lowerBound } }
}

/// What Export is asked to write.
struct SessionExportRequest: Sendable {
    var name: String
    var rows: [SessionExportRow]
    var sleeve: SessionSleeve
    /// The square JPEG of the sleeve, from `TagEdit.cover(from:)`.
    var cover: Data?
    var place: String?
    var photos: [String]
    /// The format of the album's tracks. The recording itself stays Apple Lossless.
    var format: SessionFormat
    /// A new album next to the one saved before, which stays as it is. Save changes then writes the new one.
    var separate = false
}

/// What the sleeves draw of a long recording: its kinds and loudness over the whole length, and its parts.
struct SessionSleeveSource: Equatable, Sendable {
    struct Part: Equatable, Sendable {
        var range: ClosedRange<Double>
        var kind: SoundKind
    }

    var duration: Double
    /// The kind of each of `count` equal stretches of the recording.
    var kinds: [SoundKind]
    /// The loudness of each stretch, 0…1.
    var levels: [Float]
    var parts: [Part]
    var tracks: Int
    var date: Date

    static let count = 240

    /// The seconds of each kind, for the Colour field.
    var seconds: [SoundKind: Double] {
        parts.reduce(into: [:]) { $0[$1.kind, default: 0] += $1.range.upperBound - $1.range.lowerBound }
    }

    /// The kind and loudness of the stretch at a fraction of the recording.
    func at(_ fraction: Double) -> (kind: SoundKind, level: Float) {
        guard !kinds.isEmpty else { return (.silence, 0) }
        let i = min(kinds.count - 1, max(0, Int(fraction * Double(kinds.count))))
        return (kinds[i], i < levels.count ? levels[i] : 0)
    }
}

/// The rules of the Export sheet and the album's files.
enum SessionExport {
    /// The rows for the tracks of a recording. Music is on and the other kinds are off, so talk between the jams stays
    /// out of the album unless its row is switched on. When the recording was exported before, the tracks that the
    /// album has stay on and the others off.
    static func rows(_ tracks: [StudioTrack], kind: (ClosedRange<Double>) -> SoundKind, partName: (ClosedRange<Double>) -> String?,
                     album: SessionAlbum?) -> [SessionExportRow] {
        tracks.map { track in
            // The kind heard longest in the parts, without the time between joined parts.
            var seconds: [SoundKind: Double] = [:]
            for part in track.parts { seconds[kind(part), default: 0] += part.upperBound - part.lowerBound }
            let kind = seconds.max { a, b in a.value != b.value ? a.value < b.value : b.key == .music }?.key ?? .music
            let name = track.name ?? partName(track.parts[0]) ?? "Track \(track.number)"
            let on: Bool
            if let album {
                on = album.tracks.contains { done in
                    done.parts.contains { a in track.parts.contains { b in a.lowerBound < b.upperBound && b.lowerBound < a.upperBound } }
                }
            } else {
                on = kind == .music
            }
            return SessionExportRow(parts: track.parts, name: name, kind: kind, on: on)
        }
    }

    /// The kind heard longest over a range, from the kind of each quarter second.
    static func majority(_ kinds: [SoundKind], cell: Double, in range: ClosedRange<Double>) -> SoundKind {
        guard !kinds.isEmpty else { return .silence }
        let from = max(0, Int(range.lowerBound / cell)), to = min(kinds.count, Int((range.upperBound / cell).rounded(.up)))
        guard from < to else { return kinds[min(from, kinds.count - 1)] }
        var counts: [SoundKind: Int] = [:]
        for i in from ..< to { counts[kinds[i], default: 0] += 1 }
        // Music wins a tie, since the album is made for the jams.
        return counts.max { a, b in a.value != b.value ? a.value < b.value : b.key == .music }?.key ?? .silence
    }

    /// A name that a file or a folder can have: without slashes, colons or a dot at the start, and never empty.
    static func safeName(_ name: String, fallback: String) -> String {
        let cleaned = name.components(separatedBy: CharacterSet(charactersIn: "/\\:*?\"<>|").union(.controlCharacters)).joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmed = String(cleaned.drop { $0 == "." }).trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? fallback : String(trimmed.prefix(120))
    }

    /// The file names of the tracks, numbered in order: `01 Name.m4a`, or with the extension of another format. Two
    /// tracks with the same name get different numbers, so they never write over each other.
    static func fileNames(_ names: [String], extension ext: String = "m4a") -> [String] {
        let width = max(2, String(names.count).count)
        return names.enumerated().map { i, name in
            let number = String(i + 1)
            return String(repeating: "0", count: max(0, width - number.count)) + number + " " + safeName(name, fallback: "Track \(i + 1)") + "." + ext
        }
    }

    /// The name of a separate album made of the same recording: "Monday session 2", then "Monday session 3".
    static func nextName(_ name: String) -> String {
        let words = name.split(separator: " ")
        if words.count > 1, let last = words.last, let number = Int(last), number > 0, number < 1000 {
            return words.dropLast().joined(separator: " ") + " \(number + 1)"
        }
        return name + " 2"
    }

    /// The default name of the album: "Session 14 December", as the Mac and the iPhone write dates.
    static func defaultName(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_GB")
        formatter.setLocalizedDateFormatFromTemplate("d MMMM")
        return "Session \(formatter.string(from: date))"
    }

    /// The date as the back of the sleeve and the Date style write it: "14 December 2026".
    static func longDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_GB")
        formatter.setLocalizedDateFormatFromTemplate("d MMMM yyyy")
        return formatter.string(from: date)
    }

    /// The date in short, for a line that has no room for the long one: "14 Dec 2026", or "14 Dec" without the year.
    static func shortDate(_ date: Date, year: Bool) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_GB")
        formatter.setLocalizedDateFormatFromTemplate(year ? "d MMM yyyy" : "d MMM")
        return formatter.string(from: date)
    }

    /// The artist that the tracks of a session are written with, which names their shelf in other players too.
    static let artist = "Sessions"

    /// The letter that stands for a kind in `SessionAlbumTrack.kinds`.
    static func letter(_ kind: SoundKind) -> Character {
        switch kind {
        case .music: "m"
        case .speech: "s"
        case .noise: "n"
        case .silence: "q"
        }
    }

    static func kind(_ letter: Character) -> SoundKind? {
        SoundKind.allCases.first { Self.letter($0) == letter }
    }

    /// The kind heard longest in each second of a track, which plays `parts` of the recording one after the other.
    static func letters(_ kinds: [SoundKind], cell: Double, parts: [ClosedRange<Double>]) -> String {
        var out = ""
        for part in parts {
            var start = part.lowerBound
            while start < part.upperBound - 0.001 {
                let end = min(part.upperBound, start + 1)
                out.append(letter(majority(kinds, cell: cell, in: start ... end)))
                start = end
            }
        }
        return out
    }
}

extension SessionSleeveSource {
    /// The kinds and loudness of each quarter second, gathered into `count` stretches: the kind heard longest in each
    /// and its loudest level.
    static func make(kinds: [SoundKind], levels: [Float], duration: Double, parts: [Part], tracks: Int, date: Date) -> SessionSleeveSource {
        guard !kinds.isEmpty else { return SessionSleeveSource(duration: duration, kinds: [], levels: [], parts: parts, tracks: tracks, date: date) }
        var outKinds: [SoundKind] = [], outLevels: [Float] = []
        for i in 0 ..< count {
            let from = i * kinds.count / count, to = max(from + 1, (i + 1) * kinds.count / count)
            let range = Double(from) * RecordingAnalysis.cell ... Double(min(to, kinds.count)) * RecordingAnalysis.cell
            outKinds.append(SessionExport.majority(kinds, cell: RecordingAnalysis.cell, in: range))
            outLevels.append(levels[min(from, levels.count - 1) ..< min(to, levels.count)].max() ?? 0)
        }
        return SessionSleeveSource(duration: duration, kinds: outKinds, levels: outLevels, parts: parts, tracks: tracks, date: date)
    }
}

/// What the Export sheet asks of the recording screen's studio.
@MainActor
protocol SessionAlbumStudio: AnyObject {
    /// The album that Export made of the open recording, nil before its first export.
    var sessionAlbum: SessionAlbum? { get }
    /// When the open recording was started.
    var recordedAt: Date? { get }
    /// The rows of the Export sheet: one for each track, the jams switched on.
    func exportRows() -> [SessionExportRow]
    /// What the sleeves draw of the open recording.
    func sleeveSource() -> SessionSleeveSource
    /// Writes the rows that are on as the tracks of an album in Muskey/Sessions, tagged with the album's name, their
    /// numbers, the sleeve and the recording's id, and adds them to the library. An album made before is written again
    /// in its folder, and its tracks that are no longer on go. `progress` gets the number of tracks written and the
    /// number to write.
    func exportAlbum(_ request: SessionExportRequest, progress: @escaping @MainActor (Int, Int) -> Void) async throws -> SessionAlbum
    /// Writes the rows that are on as files of `format` for the share sheet, in a folder of the app's temporary files
    /// that the next share empties: one file for each row, or with `joined` one file of all of them named `name`.
    /// `progress` gets the number of files written and the number to write.
    func shareFiles(_ rows: [SessionExportRow], joined: Bool, name: String, format: SessionFormat,
                    progress: @escaping @MainActor (Int, Int) -> Void) async throws -> [URL]
    /// The sample rate and the channels of the open recording, which the sizes of lossless files are estimated from.
    var recordingShape: (rate: Double, channels: Int) { get }
}

extension SessionExport {
    /// The files that Share writes: each row's name, file name and parts, or one file of all of them named `name`.
    static func sharePieces(_ rows: [SessionExportRow], joined: Bool, name: String,
                            extension ext: String = "m4a") -> [(name: String, file: String, parts: [ClosedRange<Double>])] {
        guard joined || rows.count == 1 else {
            return zip(rows, fileNames(rows.map(\.name), extension: ext)).map { ($0.name, $1, $0.parts) }
        }
        let title = joined ? name : rows[0].name
        return [(title, safeName(title, fallback: "Recording") + "." + ext, rows.flatMap(\.parts).sorted { $0.lowerBound < $1.lowerBound })]
    }

    /// Writes the tags of a track that Share or Save wrote: into an M4A or an MP3 through `TagWriter`, and into a FLAC as
    /// Vorbis comments.
    static func tag(_ change: TagEdit.Change, file url: URL, format: SessionFormat) async throws {
        if format.codec == .flac {
            // It copies the whole file, which takes a moment for a long track.
            try await Task.detached(priority: .userInitiated) { try FLACTags.write(change, to: url) }.value
        } else {
            try await TagWriter.write(change, to: url, tags: TagEdit.read(url), playing: false)
        }
    }

    /// The folder that Share writes its files in, emptied each time, since the share sheet copied the earlier ones.
    static func shareFolder() throws -> URL {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent("Share", isDirectory: true)
        try? fm.removeItem(at: folder)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }
}
