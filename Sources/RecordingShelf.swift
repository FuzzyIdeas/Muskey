import AppKit
import AVFoundation
import Combine
import os
import SwiftUI

// The recordings of the microphone in the library's Recordings tab and in the menu bar's Recordings menu. The Mac's
// own come from the recordings folder, and the iPhone's from the folder that the folder sync writes them to. Each one
// shows as an album of one song with a sleeve of its own, so the riffle shows it like any other album.

private let copiesLog = Logger(subsystem: LOG_SUBSYSTEM, category: "App")

/// A recording on disk, with what the library shows of it.
struct RecordingFile: Hashable, Sendable {
    let url: URL
    /// The name of the file that the New mark goes by: the name of the Mac's recording for its copy in the synced
    /// folder, which may have a number after it, and the file's own name otherwise.
    let key: String
    let name: String
    /// When it was recorded.
    let date: Date
    /// In seconds, 0 when it wasn't read.
    var duration: Double
}

enum RecordingShelf {
    /// The ids of the albums of recordings start with this, which no album of the tags or a folder starts with.
    static let idPrefix = "recording\u{1F}"
    /// Posted on the main queue when a recording was added, recovered or played, for the lists that show them.
    static let changed = Notification.Name("MuskeyRecordingsChanged")
    /// The files that the library lists. The Mac writes Apple Lossless and the iPhone saves the same.
    static let extensions: Set<String> = ["m4a", "wav", "caf", "aif", "aiff", "mp3", "aac"]

    /// Where the folder sync writes the iPhone's recordings on the Mac: ~/Audio/Recordings when the synced folder is the
    /// Music folder or inside it, and the synced folder's own Recordings otherwise. Nil without a synced folder.
    static var phoneFolder: URL? {
        WebSync.recordingsFolder ?? WebSync.folder?.appending(path: WebSync.recordingsName, directoryHint: .isDirectory)
    }

    static func isRecording(_ album: MacAlbum) -> Bool { album.id.hasPrefix(idPrefix) }

    /// The file is a recording that the library lists.
    static func holds(_ path: String) -> Bool {
        let url = URL(fileURLWithPath: path)
        guard extensions.contains(url.pathExtension.lowercased()) else { return false }
        let folder = url.deletingLastPathComponent().standardizedFileURL.path
        return ([RecordingStore.folder] + [phoneFolder].compactMap(\.self)).contains { $0.standardizedFileURL.path == folder }
    }

    /// The recordings, newest first. `durations` reads the length of each file, which the menu bar doesn't show.
    ///
    /// A recording of the Mac has a copy in the synced folder (`RecordingCopies`), and shows once: as its file in the
    /// recordings folder while that is there and the copy is as it was copied, and as the copy once the cache cleanup
    /// deleted the recording, or once the iPhone saved the copy again.
    static func list(durations: Bool = true) -> [RecordingFile] {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.creationDateKey, .contentModificationDateKey, .isRegularFileKey, .fileSizeKey]
        let copies = RecordingCopies.byName()
        var seen = Set<String>()
        var files: [(url: URL, values: URLResourceValues?, mine: Bool)] = []
        for (index, folder) in ([RecordingStore.folder] + [phoneFolder].compactMap(\.self)).enumerated() {
            guard let urls = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]) else { continue }
            for url in urls where extensions.contains(url.pathExtension.lowercased()) {
                // A recording that records now, or one that a crash cut short, which the next launch recovers.
                guard !fm.fileExists(atPath: url.deletingPathExtension().appendingPathExtension("pcm").path),
                      seen.insert(url.standardizedFileURL.path).inserted else { continue }
                let values = try? url.resourceValues(forKeys: Set(keys))
                guard values?.isRegularFile != false else { continue }
                files.append((url, values, index == 0))
            }
        }
        // A copy of a recording that is still in the recordings folder shows in its place only once the iPhone changed it.
        let mine = Set(files.filter(\.mine).map(\.url.lastPathComponent))
        var shadowed = Set<String>(), replaced = Set<String>()
        for file in files where !file.mine {
            guard let copy = copies[file.url.lastPathComponent], mine.contains(copy.original) else { continue }
            if RecordingCopies.unchanged(copy, size: file.values?.fileSize, modified: file.values?.contentModificationDate) {
                shadowed.insert(file.url.lastPathComponent)
            } else {
                replaced.insert(copy.original)
            }
        }
        var found: [RecordingFile] = []
        for file in files {
            let name = file.url.lastPathComponent
            if file.mine ? replaced.contains(name) : shadowed.contains(name) { continue }
            let key = file.mine ? name : copies[name]?.original ?? name
            let base = (key as NSString).deletingPathExtension
            let date = stamp(base)?.date ?? [file.values?.creationDate, file.values?.contentModificationDate].compactMap(\.self).min() ?? .distantPast
            found.append(RecordingFile(url: file.url, key: key, name: Self.name(ofBase: base), date: date, duration: durations ? duration(of: file.url) : 0))
        }
        let sorted = found.sorted { $0.date > $1.date }
        listed.withLock { $0.files = sorted }
        return sorted
    }

    /// The name that the New mark of the recording at `url` goes by, as `RecordingFile.key` gives it.
    static func key(of url: URL) -> String {
        let name = url.lastPathComponent
        guard let phoneFolder, url.deletingLastPathComponent().standardizedFileURL.path == phoneFolder.standardizedFileURL.path else { return name }
        return RecordingCopies.byName()[name]?.original ?? name
    }

    /// The last recordings listed, and whether a list for the menu bar runs now.
    private static let listed = OSAllocatedUnfairLock(initialState: (files: [RecordingFile](), running: false))

    /// The recordings for the menu bar's Recordings menu, which the main thread waits for. The iPhone's folder can be
    /// on a network share that stops answering, so the wait ends after `seconds`, with the last list. A list that still
    /// runs isn't started again.
    static func recent(waiting seconds: Double) -> [RecordingFile] {
        let start = listed.withLock { state -> Bool in
            guard !state.running else { return false }
            state.running = true
            return true
        }
        if start {
            let done = DispatchSemaphore(value: 0)
            DispatchQueue.global(qos: .userInitiated).async {
                _ = list(durations: false)
                listed.withLock { $0.running = false }
                done.signal()
            }
            _ = done.wait(timeout: .now() + seconds)
        }
        return listed.withLock { $0.files }
    }

    /// A recording as an album of one song, which the riffle and the list show.
    static func album(_ recording: RecordingFile) -> MacAlbum {
        let song = MacAlbum.Song(url: recording.url, title: recording.name, track: 0, disc: 1, duration: recording.duration)
        return MacAlbum(id: idPrefix + recording.url.standardizedFileURL.path, title: recording.name, artist: "", songs: [song], untagged: false,
                        added: recording.date)
    }

    /// The Mac names a recording after the second it started, as `Recording 2026-12-15 20.41.03`, with a number after it
    /// when another one started in the same second. The date and the number, or nil for a file named otherwise.
    static func stamp(_ base: String) -> (date: Date, number: Int?)? {
        let prefix = "Recording "
        guard base.hasPrefix(prefix) else { return nil }
        let rest = base.dropFirst(prefix.count)
        guard rest.count >= 19, let date = stampFormatter.date(from: String(rest.prefix(19))) else { return nil }
        let tail = rest.dropFirst(19).trimmingCharacters(in: .whitespaces)
        return (date, tail.isEmpty ? nil : Int(tail))
    }

    private static let stampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH.mm.ss"
        return formatter
    }()

    /// "Recording 20:41" for a recording of the Mac, whose file is named after the second it started, since the date
    /// shows beside the name. Other recordings keep the name of their file, which the iPhone names after the key and the
    /// tempo, or after the name typed for it.
    static func name(of url: URL) -> String {
        name(ofBase: url.deletingPathExtension().lastPathComponent)
    }

    static func name(ofBase base: String) -> String {
        guard let (date, number) = stamp(base) else { return base }
        let time = format("HH:mm", date)
        return number.map { "Recording \(time) (\($0))" } ?? "Recording \(time)"
    }

    /// The length of a recording, read once for each change of its file.
    static func duration(of url: URL) -> Double {
        let path = url.standardizedFileURL.path
        let changed = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
        if let known = durations.withLock({ $0[path] }), known.changed == changed { return known.seconds }
        let seconds = untouched([url]) { () -> Double in
            guard let file = try? AVAudioFile(forReading: url), file.processingFormat.sampleRate > 0 else { return 0 }
            return Double(file.length) / file.processingFormat.sampleRate
        }
        durations.withLock { $0[path] = (changed, seconds) }
        return seconds
    }

    private static let durations = OSAllocatedUnfairLock(initialState: [String: (changed: Date, seconds: Double)]())

    /// Reading a file sets the date it was last opened, which the cache cleanup of the recordings reads as a play.
    /// Listing the recordings and drawing their sleeves aren't plays, so those dates are set back after them.
    static func untouched<T>(_ urls: [URL], _ read: () -> T) -> T {
        let dates = openDates(urls)
        defer { setOpenDates(dates, of: urls) }
        return read()
    }

    static func openDates(_ urls: [URL]) -> [Date?] {
        urls.map { (try? $0.resourceValues(forKeys: [.contentAccessDateKey]))?.contentAccessDate }
    }

    static func setOpenDates(_ dates: [Date?], of urls: [URL]) {
        for (url, date) in zip(urls, dates) {
            guard let date else { continue }
            var values = URLResourceValues()
            values.contentAccessDate = date
            var url = url
            try? url.setResourceValues(values)
        }
    }

    /// "Today", "Yesterday", "12 Dec", or "12 Dec 2025" for a recording of another year.
    static func dateText(_ date: Date, now: Date = Date()) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(date) { return "Today" }
        if calendar.isDateInYesterday(date) { return "Yesterday" }
        let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
        return format(sameYear ? "d MMM" : "d MMM yyyy", date)
    }

    /// "1:06", or "1:02:05" past an hour.
    static func length(_ seconds: Double) -> String {
        let whole = max(0, Int(seconds.rounded()))
        return whole >= 3600 ? String(format: "%d:%02d:%02d", whole / 3600, whole / 60 % 60, whole % 60) : String(format: "%d:%02d", whole / 60, whole % 60)
    }

    /// The date and the length under the front sleeve: "15 Dec · 1:06".
    static func detail(_ album: MacAlbum) -> String {
        let duration = album.songs.first?.duration ?? 0
        return duration > 0 ? "\(dateText(album.added)) · \(length(duration))" : dateText(album.added)
    }

    /// Dates in English with the names of the months, as the rest of Muskey writes them, whatever the Mac's region.
    static func format(_ pattern: String, _ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_GB")
        formatter.dateFormat = pattern
        return formatter.string(from: date)
    }
}

/// Which recordings were played, by the names of their files, for the New mark on the ones that weren't. The name of a
/// file stays the same in every folder it is moved or synced to, unlike its path, and a copy of the Mac's recording
/// goes by the name of the recording (`RecordingFile.key`).
enum RecordingPlays {
    private static let key = "recordingsPlayed"
    private static let most = 3000
    /// The recording that Stop opens in Muskey Player: hearing it back right after it was recorded isn't a play of it.
    @MainActor static var justRecorded: String?

    /// The names of the recordings that weren't played. The first time, every recording on disk counts as played, so
    /// the ones recorded before the New mark existed don't all show it.
    static func unplayed(_ recordings: [RecordingFile]) -> Set<String> {
        let names = recordings.map(\.key)
        guard let played = UserDefaults.standard.stringArray(forKey: key) else {
            UserDefaults.standard.set(Array(names.prefix(most)), forKey: key)
            return []
        }
        let known = Set(played)
        return Set(names.filter { !known.contains($0) })
    }

    @MainActor static func markPlayed(_ url: URL) {
        let name = RecordingShelf.key(of: url)
        // A play before the library listed the recordings once: the recordings on disk count as played, as they do
        // in `unplayed`.
        var played = UserDefaults.standard.stringArray(forKey: key) ?? RecordingShelf.recent(waiting: 0.2).map(\.key)
        guard !played.contains(name) else { return }
        played.append(name)
        if played.count > most { played.removeFirst(played.count - most) }
        UserDefaults.standard.set(played, forKey: key)
        NotificationCenter.default.post(name: RecordingShelf.changed, object: nil)
    }

    /// Muskey Player opened a file: a recording counts as played, unless Stop opened it right after it was recorded.
    @MainActor static func opened(_ path: String) {
        guard RecordingShelf.holds(path) else { return }
        let url = URL(fileURLWithPath: path).standardizedFileURL
        if let justRecorded, URL(fileURLWithPath: justRecorded).standardizedFileURL == url {
            self.justRecorded = nil
            return
        }
        markPlayed(url)
    }
}

/// A recording as `GET /api/recordings` lists it for the Apple TV: the id that `/api/recordings/file?id=` takes, its
/// name, when it was recorded, its length and the extension of its file.
struct WebRecording: Encodable, Sendable {
    let id: String
    let name: String
    /// Seconds since 1970.
    let date: Double
    let duration: Double
    let ext: String

    init(_ file: RecordingFile) {
        id = Self.id(of: file)
        name = file.name
        date = file.date.timeIntervalSince1970
        duration = file.duration
        ext = file.url.pathExtension.lowercased()
    }

    /// The folder and the name of the file: `mac/` for the Mac's recordings folder, and `phone/` for the folder that the
    /// folder sync writes the iPhone's recordings to.
    static func id(of file: RecordingFile) -> String {
        let mine = file.url.deletingLastPathComponent().standardizedFileURL.path == RecordingStore.folder.standardizedFileURL.path
        return (mine ? "mac/" : "phone/") + file.url.lastPathComponent
    }
}

/// The Mac's recordings that were copied into the folder that syncs with the iPhone's Recordings, so they reach the
/// iPhone. A recording is copied once, when its song file is written, so a copy that someone deleted on the iPhone or
/// the Mac never comes back. What is kept of each copy tells `RecordingShelf.list` which file to show.
enum RecordingCopies {
    struct Copy: Codable, Equatable, Sendable {
        /// The name of the copy's file, which has a number after it when the name was taken.
        let name: String
        /// The name of the recording's file in the recordings folder.
        let original: String
        /// The copy's size and date when it was made, which an iPhone that saves it again changes.
        let size: Int
        /// Seconds since 1970.
        let modified: Double
    }

    private static let key = "recordingCopies"
    private static let most = 3000
    /// One copy at a time, since each one reads and writes the list.
    private static let queue = DispatchQueue(label: "muskey.recording-copies", qos: .utility)

    static func all() -> [Copy] {
        UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode([Copy].self, from: $0) } ?? []
    }

    /// By the name of the copy's file.
    static func byName() -> [String: Copy] {
        Dictionary(all().map { ($0.name, $0) }, uniquingKeysWith: { _, newer in newer })
    }

    /// The copy has the size and the date it was made with, give or take the rounding of a date on another disk.
    static func unchanged(_ copy: Copy, size: Int?, modified: Date?) -> Bool {
        size == copy.size && abs((modified?.timeIntervalSince1970 ?? 0) - copy.modified) < 2
    }

    /// Copies a recording whose song file was just written, off the calling thread, since the synced folder can be on a
    /// slow disk. Without a synced folder nothing happens.
    static func add(_ song: URL) {
        queue.async {
            do {
                guard let copy = try WebSync.addRecording(song) else { return }
                let values = try? copy.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
                var copies = all().filter { $0.name != copy.lastPathComponent }
                copies.append(Copy(name: copy.lastPathComponent, original: song.lastPathComponent, size: values?.fileSize ?? 0,
                                   modified: values?.contentModificationDate?.timeIntervalSince1970 ?? 0))
                if copies.count > most { copies.removeFirst(copies.count - most) }
                if let data = try? JSONEncoder().encode(copies) { UserDefaults.standard.set(data, forKey: key) }
                // A list made while the copy was written shows it beside the recording until the next one.
                DispatchQueue.main.async { NotificationCenter.default.post(name: RecordingShelf.changed, object: nil) }
                copiesLog.info("microphone: copied \(song.lastPathComponent, privacy: .public) for the iPhone as \(copy.lastPathComponent, privacy: .public)")
            } catch {
                copiesLog.error("microphone: \(song.lastPathComponent, privacy: .public) wasn't copied for the iPhone: \(error.localizedDescription, privacy: .public)")
            }
        }
    }
}

// MARK: Sleeves

/// The sleeve that a recording gets until it is saved with a cover of its own: one of the styles of the iPhone's
/// session sleeves, picked by the name of its file, so it stays the same from one launch to the next. The Photo style
/// is left out, since a recording on the Mac has no photos.
struct RecordingSleeve: Equatable, Sendable {
    enum Style: CaseIterable, Sendable {
        case stripes, dots, date, lines, record, field
    }

    var style: Style
    /// Each style has three versions.
    var version: Int
    var seed: Int

    /// A recording without what was heard in it, like one from the iPhone, gets the Date style, which needs nothing
    /// else, since the others draw the kinds and the loudness.
    static func pick(for name: String, heard: Bool) -> RecordingSleeve {
        // FNV-1a, a hash that stays the same from launch to launch, unlike `hashValue`.
        var hash: UInt64 = 0xCBF2_9CE4_8422_2325
        for byte in name.utf8 { hash = (hash ^ UInt64(byte)) &* 0x100_0000_01B3 }
        let styles = heard ? Style.allCases : [.date]
        let seed = Int(truncatingIfNeeded: hash >> 1)
        return RecordingSleeve(style: styles[Int(hash % UInt64(styles.count))], version: Int((hash >> 8) % 3), seed: seed)
    }
}

/// What a sleeve draws of a recording, as the iPhone's session sleeves draw it: the kinds and the loudness over the
/// whole length, and its parts.
struct RecordingSleeveSource: Equatable, Sendable {
    struct Part: Equatable, Sendable {
        var range: ClosedRange<Double>
        var kind: SoundKind
    }

    var duration: Double
    /// The kind of each of `count` equal stretches of the recording, empty when nothing is known of it.
    var kinds: [SoundKind]
    /// The loudness of each stretch, 0…1.
    var levels: [Float]
    var parts: [Part]
    var date: Date

    static let count = 240

    var heard: Bool { !kinds.isEmpty }

    var seconds: [SoundKind: Double] {
        parts.reduce(into: [:]) { $0[$1.kind, default: 0] += $1.range.upperBound - $1.range.lowerBound }
    }

    func at(_ fraction: Double) -> (kind: SoundKind, level: Float) {
        guard !kinds.isEmpty else { return (.silence, 0) }
        let i = min(kinds.count - 1, max(0, Int(fraction * Double(kinds.count))))
        return (kinds[i], i < levels.count ? levels[i] : 0)
    }

    /// The kind heard longest in each stretch, music winning a tie, and its loudest quarter second, from decibels to
    /// 0…1: -60 dB and quieter is 0, a full-scale quarter second is 1. Parts of more than 45 seconds, as on the iPhone.
    static func make(_ analysis: RecordingAnalysis?, duration: Double, date: Date) -> RecordingSleeveSource {
        guard let analysis, !analysis.levels.isEmpty else { return RecordingSleeveSource(duration: duration, kinds: [], levels: [], parts: [], date: date) }
        let cells = analysis.kinds()
        let unrecorded = analysis.unrecorded ?? []
        let levels = analysis.levels.indices.map { i -> Float in
            i < unrecorded.count && unrecorded[i] ? 0 : max(0, min(1, (analysis.levels[i] + 60) / 60))
        }
        var kinds: [SoundKind] = [], loud: [Float] = []
        for i in 0 ..< count {
            let from = min(cells.count - 1, i * cells.count / count), to = min(cells.count, max(from + 1, (i + 1) * cells.count / count))
            var counts: [SoundKind: Int] = [:]
            for k in from ..< to { counts[cells[k], default: 0] += 1 }
            kinds.append(counts.max { a, b in a.value != b.value ? a.value < b.value : b.key == .music }?.key ?? .silence)
            loud.append(levels[from ..< to].max() ?? 0)
        }
        let parts = analysis.parts(merging: 45).map { Part(range: $0.range, kind: $0.kind) }
        return RecordingSleeveSource(duration: max(duration, analysis.duration), kinds: kinds, levels: loud, parts: parts, date: date)
    }
}

/// The sleeves of the recordings, drawn once and kept: what was heard in each recording, for its sleeve and the bar of
/// its kinds in the list, and the pictures that the riffle, the list and the menu bar show.
@MainActor final class RecordingSleeves: ObservableObject {
    static let shared = RecordingSleeves()

    /// By the path of the recording.
    @Published private(set) var sources: [String: RecordingSleeveSource] = [:]
    private var reading: [String: Task<RecordingSleeveSource, Never>] = [:]
    private var pictures: [String: CGImage] = [:]

    /// What was heard in a recording, from the file that the Mac writes beside it. The iPhone's recordings reach the Mac
    /// without one.
    func source(for album: MacAlbum) async -> RecordingSleeveSource {
        guard let url = album.songs.first?.url else { return RecordingSleeveSource(duration: 0, kinds: [], levels: [], parts: [], date: album.added) }
        let path = url.standardizedFileURL.path
        if let known = sources[path] { return known }
        if let task = reading[path] { return await task.value }
        let duration = album.songs.first?.duration ?? 0, date = album.added
        let task = Task.detached(priority: .userInitiated) {
            // What was heard is kept beside the song file, under the same name.
            let analysis = RecordingShelf.untouched([url.deletingPathExtension().appendingPathExtension("json")]) { RecordingStore.analysis(forSong: url.path) }
            return RecordingSleeveSource.make(analysis, duration: duration, date: date)
        }
        reading[path] = task
        let made = await task.value
        reading[path] = nil
        if sources.count > 500 { sources.removeAll() }
        sources[path] = made
        return made
    }

    /// For a row of the list as it appears.
    func request(_ album: MacAlbum) {
        guard let url = album.songs.first?.url, sources[url.standardizedFileURL.path] == nil else { return }
        Task { _ = await source(for: album) }
    }

    /// The sleeve at most `pixels` on a side: the cover that the file carries, or the sleeve drawn for it.
    func image(for album: MacAlbum, pixels: Int) async -> CGImage? {
        guard let url = album.songs.first?.url else { return nil }
        let key = "\(url.standardizedFileURL.path)|\(pixels)"
        if let known = pictures[key] { return known }
        let made: CGImage?
        let opened = RecordingShelf.openDates([url])
        let embedded = await TagEdit.cover(of: url)
        RecordingShelf.setOpenDates(opened, of: [url])
        if let data = embedded {
            made = await Task.detached(priority: .userInitiated) { CabinetCovers.small(data, pixels: pixels) }.value
        } else {
            let source = await source(for: album)
            made = Self.draw(source, sleeve: RecordingSleeve.pick(for: url.lastPathComponent, heard: source.heard), name: album.title, pixels: pixels)
        }
        if let made {
            if pictures.count > 300 { pictures.removeAll() }
            pictures[key] = made
        }
        return made
    }

    /// A sleeve `pixels` on a side, drawn at twice its size in points, for Retina screens.
    static func draw(_ source: RecordingSleeveSource, sleeve: RecordingSleeve, name: String, pixels: Int) -> CGImage? {
        let side = CGFloat(pixels) / 2
        let renderer = ImageRenderer(content: RecordingSleeveArt(source: source, sleeve: sleeve, name: name).frame(width: side, height: side))
        renderer.scale = 2
        renderer.isOpaque = true
        return renderer.cgImage
    }

    /// The recordings were read again: the sleeves of the recordings that are gone are dropped.
    func forget(except paths: Set<String>) {
        sources = sources.filter { paths.contains($0.key) }
        pictures = pictures.filter { paths.contains(String($0.key.split(separator: "|").first ?? "")) }
    }
}

/// A recording's sleeve, drawn the way the iPhone draws the sleeves of its sessions.
struct RecordingSleeveArt: View {
    let source: RecordingSleeveSource
    let sleeve: RecordingSleeve
    let name: String

    var body: some View {
        Canvas(rendersAsynchronously: false) { context, size in
            RecordingSleevePainter(source: source, sleeve: sleeve, name: name).draw(&context, side: min(size.width, size.height))
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityHidden(true)
    }
}

/// The colours of the sleeves: fixed, so a sleeve looks the same in light and dark mode, and the same as on the iPhone.
private enum RecordingPaint {
    static let paper = Color(red: 0.98, green: 0.957, blue: 0.94)
    static let ink = Color(red: 0.13, green: 0.078, blue: 0.1)
    static let cream = Color(red: 1, green: 0.969, blue: 0.96)
    static let vinyl = Color(red: 0.067, green: 0.059, blue: 0.063)
    static let honey = Color.oklch(0.84, 0.13, 74)
    static let honeyShades = [Color(red: 0.94, green: 0.706, blue: 0.298), Color(red: 0.914, green: 0.635, blue: 0.227), Color(red: 0.961, green: 0.773, blue: 0.427)]
    static let jam = Color(red: 0.886, green: 0.341, blue: 0.29)

    static func kind(_ kind: SoundKind) -> Color {
        switch kind {
        case .music: honey
        case .speech: Color(red: 0.45, green: 0.72, blue: 0.12)
        case .noise: Color(red: 0.9, green: 0.27, blue: 0.24)
        case .silence: Color(red: 0.35, green: 0.56, blue: 0.82)
        }
    }
}

/// SplitMix64, so a style draws the same version for the same seed.
private struct RecordingSleeveRandom {
    var state: UInt64

    init(_ seed: Int, _ salt: UInt64) { state = UInt64(truncatingIfNeeded: seed) &* 0x9E37_79B9_7F4A_7C15 &+ salt }

    mutating func next() -> Double {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return Double((z ^ (z >> 31)) >> 11) / Double(1 << 53)
    }
}

/// The Mac's copy of the iPhone's session sleeves (SessionSleeve.swift), without the Photo style. The iPhone's file
/// draws with UIKit's images, which the Mac doesn't have, so a change to a style there is made here too.
private struct RecordingSleevePainter {
    let source: RecordingSleeveSource
    let sleeve: RecordingSleeve
    let name: String

    var version: Int { ((sleeve.version % 3) + 3) % 3 }
    var date: String { RecordingShelf.format("d MMMM yyyy", source.date) }
    var shortDate: String { RecordingShelf.format("d MMM yyyy", source.date) }

    func draw(_ context: inout GraphicsContext, side s: CGFloat) {
        context.clip(to: Path(CGRect(x: 0, y: 0, width: s, height: s)))
        switch sleeve.style {
        case .stripes: stripes(&context, s)
        case .dots: dots(&context, s)
        case .date: dateSleeve(&context, s)
        case .lines: lines(&context, s)
        case .record: record(&context, s)
        case .field: field(&context, s)
        }
    }

    /// Text that starts at `point` (its baseline's left end, or its right end with `trailing`), made smaller to fit in
    /// `width`.
    func text(_ context: inout GraphicsContext, _ string: String, _ point: CGPoint, size: CGFloat, weight: Font.Weight, color: Color,
              trailing: Bool = false, width: CGFloat? = nil) {
        var size = size
        var resolved = context.resolve(Text(string).font(.system(size: size, weight: weight, design: .rounded)).foregroundStyle(color))
        if let width {
            let natural = resolved.measure(in: CGSize(width: CGFloat.infinity, height: CGFloat.infinity)).width
            if natural > width, natural > 0 {
                size *= width / natural
                resolved = context.resolve(Text(string).font(.system(size: size, weight: weight, design: .rounded)).foregroundStyle(color))
            }
        }
        context.draw(resolved, at: point, anchor: trailing ? .bottomTrailing : .bottomLeading)
    }

    /// Kind stripes: one band for every part, as long as the part and in the colour of its kind, across, down or on the
    /// diagonal.
    func stripes(_ context: inout GraphicsContext, _ s: CGFloat) {
        context.fill(Path(CGRect(x: 0, y: 0, width: s, height: s)), with: .color(RecordingPaint.paper))
        let area = s * 0.8
        let parts = source.parts.isEmpty ? [RecordingSleeveSource.Part(range: 0 ... max(1, source.duration), kind: .music)] : source.parts
        let total = max(1e-6, parts.reduce(0) { $0 + $1.range.upperBound - $1.range.lowerBound })
        var band = context
        band.clip(to: Path(CGRect(x: 0, y: 0, width: s, height: area)))
        if version == 2 {
            band.translateBy(x: s / 2, y: area / 2)
            band.rotate(by: .degrees(-45))
            band.translateBy(x: -s, y: -s)
        }
        let length = version == 2 ? s * 2 : version == 1 ? s : area
        var at: CGFloat = 0
        for (i, part) in parts.enumerated() {
            let size = CGFloat((part.range.upperBound - part.range.lowerBound) / total) * length
            let color = part.kind == .music ? RecordingPaint.honeyShades[i % 3] : RecordingPaint.kind(part.kind)
            let gap = min(2, size * 0.3)
            let rect = switch version {
            case 1: CGRect(x: at, y: 0, width: max(1, size - gap), height: area)
            case 2: CGRect(x: 0, y: at, width: s * 2, height: max(1, size - gap))
            default: CGRect(x: 0, y: at, width: s, height: max(1, size - gap))
            }
            band.fill(Path(rect), with: .color(color))
            at += size
        }
        text(&context, name, CGPoint(x: s * 0.06, y: s * 0.905), size: s * 0.07, weight: .heavy, color: RecordingPaint.ink, width: s * 0.88)
        text(&context, date, CGPoint(x: s * 0.06, y: s * 0.965), size: s * 0.038, weight: .bold, color: RecordingPaint.ink.opacity(0.62))
    }

    /// Dot field: the loudness of the whole recording in dots, with the music in red.
    func dots(_ context: inout GraphicsContext, _ s: CGFloat) {
        context.fill(Path(CGRect(x: 0, y: 0, width: s, height: s)), with: .color(RecordingPaint.vinyl))
        let columns = [22, 28, 34][version], pitch = s / CGFloat(columns), rows = Int(Double(columns) * 0.84)
        for c in 0 ..< columns {
            let (kind, level) = source.at((Double(c) + 0.5) / Double(columns))
            let lit = CGFloat(level) * CGFloat(rows) * 0.85
            for r in 0 ..< rows {
                let on = abs(CGFloat(r) - CGFloat(rows - 1) / 2) <= max(0.5, lit / 2)
                let color = on ? (kind == .music ? RecordingPaint.jam : RecordingPaint.cream.opacity(0.5)) : RecordingPaint.cream.opacity(0.08)
                let center = CGPoint(x: (CGFloat(c) + 0.5) * pitch, y: s * 0.06 + (CGFloat(r) + 0.5) * pitch)
                context.fill(Path(ellipseIn: CGRect(x: center.x - pitch * 0.32, y: center.y - pitch * 0.32, width: pitch * 0.64, height: pitch * 0.64)),
                             with: .color(color))
            }
        }
        text(&context, name, CGPoint(x: s * 0.06, y: s * 0.95), size: s * 0.065, weight: .heavy, color: RecordingPaint.cream, width: s * 0.6)
        text(&context, shortDate, CGPoint(x: s * 0.94, y: s * 0.95), size: s * 0.042, weight: .bold, color: RecordingPaint.cream.opacity(0.6), trailing: true)
    }

    /// Date: the date set large, with the parts as a thin strip along the bottom.
    func dateSleeve(_ context: inout GraphicsContext, _ s: CGFloat) {
        let palette = [(RecordingPaint.paper, RecordingPaint.ink), (RecordingPaint.honey, RecordingPaint.ink), (RecordingPaint.ink, RecordingPaint.cream)][version]
        context.fill(Path(CGRect(x: 0, y: 0, width: s, height: s)), with: .color(palette.0))
        let calendar = Calendar(identifier: .gregorian)
        text(&context, String(calendar.component(.day, from: source.date)), CGPoint(x: s * 0.04, y: s * 0.56), size: s * 0.56, weight: .heavy, color: palette.1)
        text(&context, RecordingShelf.format("MMMM", source.date), CGPoint(x: s * 0.07, y: s * 0.68), size: s * 0.1, weight: .heavy, color: palette.1)
        text(&context, String(calendar.component(.year, from: source.date)), CGPoint(x: s * 0.07, y: s * 0.79), size: s * 0.1, weight: .medium, color: palette.1)
        text(&context, name, CGPoint(x: s * 0.07, y: s * 0.88), size: s * 0.05, weight: .bold, color: palette.1, width: s * 0.86)
        let total = max(1e-6, source.duration), width = s * 0.86
        var x = s * 0.07
        for part in source.parts {
            let size = CGFloat((part.range.upperBound - part.range.lowerBound) / total) * width
            let color = part.kind == .music ? (version == 1 ? Color(red: 0.48, green: 0.31, blue: 0.07) : RecordingPaint.honey) : RecordingPaint.kind(part.kind)
            context.fill(Path(CGRect(x: x, y: s * 0.92, width: max(1, size - 1.5), height: s * 0.03)), with: .color(color))
            x += size
        }
    }

    /// Lines: the recording as lines of waveform, with the music in honey.
    func lines(_ context: inout GraphicsContext, _ s: CGFloat) {
        let dark = version == 1
        context.fill(Path(CGRect(x: 0, y: 0, width: s, height: s)), with: .color(dark ? RecordingPaint.ink : RecordingPaint.paper))
        let count = version == 2 ? 26 : 13, pad = s * 0.07, width = s - pad * 2, top = s * 0.07, height = s * 0.72
        let lineHeight = height / CGFloat(count), bars = max(1, Int(width / max(1, s * 0.0075)))
        let quiet = dark ? RecordingPaint.cream.opacity(0.3) : RecordingPaint.ink.opacity(0.28)
        for line in 0 ..< count {
            let mid = top + CGFloat(line) * lineHeight + lineHeight / 2
            for b in 0 ..< bars {
                let (kind, level) = source.at((Double(line) + Double(b) / Double(bars)) / Double(count))
                let barHeight = max(0.6, CGFloat(level) * lineHeight * 0.8)
                let x = pad + CGFloat(b) * width / CGFloat(bars)
                context.fill(Path(CGRect(x: x, y: mid - barHeight / 2, width: max(0.6, width / CGFloat(bars) * 0.6), height: barHeight)),
                             with: .color(kind == .music ? RecordingPaint.honey : quiet))
            }
        }
        text(&context, name, CGPoint(x: pad, y: s * 0.915), size: s * 0.07, weight: .heavy, color: dark ? RecordingPaint.cream : RecordingPaint.ink, width: s * 0.86)
        // A recording isn't cut into tracks the way a session is, so its length takes the place of the session's tracks.
        let line = source.duration > 0 ? "\(RecordingShelf.length(source.duration)) · \(date)" : date
        text(&context, line, CGPoint(x: pad, y: s * 0.965), size: s * 0.038, weight: .bold, color: (dark ? RecordingPaint.cream : RecordingPaint.ink).opacity(0.6))
    }

    /// Record: a record half out of a plain sleeve, its grooves coloured by kind.
    func record(_ context: inout GraphicsContext, _ s: CGFloat) {
        let grounds = [Color(red: 0.184, green: 0.239, blue: 0.29), Color(red: 0.49, green: 0.294, blue: 0.227), Color(red: 0.294, green: 0.353, blue: 0.235)]
        context.fill(Path(CGRect(x: 0, y: 0, width: s, height: s)), with: .color(RecordingPaint.paper))
        let radius = s * 0.4, center = CGPoint(x: s * (0.56 + CGFloat(version) * 0.04), y: s * 0.5)
        context.fill(Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)), with: .color(RecordingPaint.vinyl))
        // The grooves from the edge in, as a record plays: the start of the recording on the outside.
        let inner = radius * 0.34, step = max(1.2, s * 0.006)
        var r = radius - step
        while r > inner {
            let (kind, level) = source.at(Double((radius - r) / (radius - inner)))
            let color = RecordingPaint.kind(kind).opacity(0.35 + 0.5 * Double(level))
            context.stroke(Path(ellipseIn: CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2)), with: .color(color), lineWidth: step * 0.45)
            r -= step
        }
        let label = radius * 0.3
        context.fill(Path(ellipseIn: CGRect(x: center.x - label, y: center.y - label, width: label * 2, height: label * 2)), with: .color(RecordingPaint.honey))
        context.fill(Path(ellipseIn: CGRect(x: center.x - s * 0.012, y: center.y - s * 0.012, width: s * 0.024, height: s * 0.024)), with: .color(RecordingPaint.vinyl))
        let cover = CGRect(x: s * 0.08, y: s * 0.1, width: s * 0.46, height: s * 0.8)
        context.fill(Path(cover.offsetBy(dx: s * 0.008, dy: s * 0.008)), with: .color(.black.opacity(0.18)))
        context.fill(Path(cover), with: .color(grounds[version]))
        var printed = context
        printed.clip(to: Path(cover.insetBy(dx: s * 0.03, dy: 0)))
        let words = name.split(separator: " ").map(String.init)
        let half = max(1, (words.count + 1) / 2)
        let first = words.prefix(half).joined(separator: " "), second = words.dropFirst(half).joined(separator: " ")
        text(&printed, first, CGPoint(x: s * 0.12, y: second.isEmpty ? s * 0.85 : s * 0.78), size: s * 0.07, weight: .heavy, color: RecordingPaint.cream, width: s * 0.38)
        if !second.isEmpty {
            text(&printed, second, CGPoint(x: s * 0.12, y: s * 0.85), size: s * 0.07, weight: .heavy, color: RecordingPaint.cream, width: s * 0.38)
        }
    }

    /// Colour field: soft fields of the kind colours, each sized by its share of the recording.
    func field(_ context: inout GraphicsContext, _ s: CGFloat) {
        context.fill(Path(CGRect(x: 0, y: 0, width: s, height: s)), with: .color(Color(red: 0.965, green: 0.937, blue: 0.906)))
        var random = RecordingSleeveRandom(sleeve.seed, 0xF1E1D)
        let seconds = source.seconds, total = max(1e-6, source.duration)
        for kind in [SoundKind.music, .speech, .silence, .noise] {
            let share = (seconds[kind] ?? 0) / total
            guard share > 0.01 else { continue }
            let x = s * CGFloat(0.2 + 0.6 * random.next()), y = s * CGFloat(0.2 + 0.55 * random.next())
            let radius = s * 0.75 * CGFloat(share.squareRoot())
            let color = RecordingPaint.kind(kind)
            context.fill(Path(ellipseIn: CGRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2)),
                         with: .radialGradient(Gradient(stops: [.init(color: color.opacity(0.95), location: 0), .init(color: color.opacity(0.55), location: 0.6),
                                                               .init(color: color.opacity(0), location: 1)]),
                                               center: CGPoint(x: x, y: y), startRadius: 1, endRadius: radius))
        }
        // A fine grain, like printed card.
        for _ in 0 ..< Int(s * s / 90) {
            let light = random.next() < 0.5
            let rect = CGRect(x: s * CGFloat(random.next()), y: s * CGFloat(random.next()), width: 1, height: 1)
            context.fill(Path(rect), with: .color(light ? .white.opacity(0.08) : .black.opacity(0.05)))
        }
        text(&context, name, CGPoint(x: s * 0.06, y: s * 0.94), size: s * 0.06, weight: .heavy, color: RecordingPaint.ink, width: s * 0.88)
    }
}

/// The mark of a recording that wasn't played yet, in the corner of its sleeve and beside its name in the list.
struct NewMark: View {
    var size: CGFloat = 10.5
    @Environment(\.colorScheme) private var scheme

    /// In honey, like the iPhone's mark, since red marks what failed.
    var body: some View {
        let honey = StripColors.solid(.honey, scheme)
        Text("New")
            .font(.system(size: size, weight: .heavy, design: .rounded))
            .foregroundStyle(honey.text)
            .padding(.horizontal, (size * 0.7).rounded())
            .padding(.vertical, (size * 0.2).rounded())
            .background(Capsule().fill(honey.fill))
            .fixedSize()
    }
}
