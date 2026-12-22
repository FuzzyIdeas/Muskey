import Foundation
import os
import SwiftUI

private let log = Logger(subsystem: "com.lowtechguys.Muskey", category: "Notes")

/// The views of the notes screen: the Mac notes window's Tab, Sheet and Piano roll, and Chords, the song's chords over
/// its bars.
enum NotesScreenView: String, CaseIterable, Identifiable {
    case tab, sheet, chords, roll

    var id: String { rawValue }

    var name: String {
        switch self {
        case .tab: "Tab"
        case .sheet: "Sheet"
        case .chords: "Chords"
        case .roll: "Piano roll"
        }
    }

    /// The view of the Mac's notes window that draws this one, nil for Chords.
    var drawn: NotesView? {
        switch self {
        case .tab: .tab
        case .sheet: .sheet
        case .roll: .roll
        case .chords: nil
        }
    }

    /// Tab is for guitar and bass only, as on the Mac.
    static func offered(for stem: Stem) -> [NotesScreenView] {
        stem == .guitar || stem == .bass ? allCases : allCases.filter { $0 != .tab }
    }

    private static let key = "notesViews"

    /// The view last picked for the instrument, or the one that the Mac's notes window opens with.
    static func remembered(for stem: Stem) -> NotesScreenView {
        let saved = (UserDefaults.standard.dictionary(forKey: key)?[stem.name] as? String).flatMap(NotesScreenView.init(rawValue:))
        if let saved, offered(for: stem).contains(saved) { return saved }
        switch NotesView.preferred(for: stem) {
        case .tab: return .tab
        case .sheet: return .sheet
        case .roll: return .roll
        }
    }

    static func remember(_ view: NotesScreenView, for stem: Stem) {
        var saved = UserDefaults.standard.dictionary(forKey: key) ?? [:]
        saved[stem.name] = view.rawValue
        UserDefaults.standard.set(saved, forKey: key)
    }
}

/// The notes of one instrument laid out for the notes screen: the score on the song's beats, moved by the key change and
/// named in the key that plays, the chords of the song, the capo and the view. The song's beats and chords are read once
/// for each song (`NotesGridStore`), and the score is built again only when the key, the mode or the capo changes.
@MainActor @Observable
final class NotesBook {
    enum ChordsState: Equatable {
        /// The beats and chords are being read from the song's file.
        case finding
        case ready
        /// The song's file isn't on the iPhone, so neither its beats nor its chords can be read.
        case notCopied
        /// The song holds no chords that Essentia is sure of.
        case none
    }

    let sheet: NotesSheet
    let songID: String?
    let title: String
    let artist: String?
    let duration: Double
    /// The loop that Transcribe heard, when it heard a loop: the bars outside it stay faint.
    let transcribed: ClosedRange<Double>?

    private(set) var chordsState: ChordsState = .finding
    private(set) var grid: SongGrid?
    /// The song's key as it was heard, before the key change.
    private(set) var key: DetectedKey?
    private(set) var shift = 0
    private(set) var relative = false
    /// The BPM from the song's tags or analysis, used until the beats are read.
    private var taggedBPM: Double?

    var view: NotesScreenView {
        didSet { if view != oldValue { NotesScreenView.remember(view, for: sheet.stem) } }
    }
    /// The capo for the tab and the chords, kept for each song.
    var capo = 0 {
        didSet {
            guard capo != oldValue else { return }
            if let songID { NotesCapoStore.set(capo, for: songID) }
            rebuild()
        }
    }

    /// Every bar of the song, for the files that Save As writes.
    private(set) var fullScore: Score
    /// The score as the page shows it, with a bar of rest for each run of bars without notes.
    private(set) var score: Score
    /// The notes of each bar of `score`, worked out once for each build.
    private(set) var byBar: [[Score.Note]] = []
    /// Counts the builds of the score, so that a page drawn from an older one draws again.
    private(set) var version = 0

    var hasTab: Bool { sheet.stem == .guitar || sheet.stem == .bass }

    init(sheet: NotesSheet, song: Song?, duration: Double, loop: ClosedRange<Double>?) {
        self.sheet = sheet
        songID = song?.id
        title = song?.title ?? sheet.stem.name
        artist = song?.artist
        self.duration = duration
        taggedBPM = song?.bpm
        key = Self.key(of: song)
        // Transcribe keeps only the notes that start in the loop, so notes that all lie inside the loop came from it.
        if let loop, !sheet.notes.isEmpty,
           sheet.notes.allSatisfy({ $0.start >= loop.lowerBound - 0.06 && $0.start + $0.duration <= loop.upperBound + 0.01 }) {
            transcribed = loop
        } else {
            transcribed = nil
        }
        view = NotesScreenView.remembered(for: sheet.stem)
        capo = song.map { NotesCapoStore.capo(for: $0.id) } ?? 0
        let empty = Score(notes: [], stem: sheet.stem, beats: [], bpm: 120, key: nil, duration: duration)
        fullScore = empty
        score = empty
        rebuild()
    }

    /// The key change and the mode that the player face names the key in. The score is built again when they change.
    func follow(shift: Int, relative: Bool) {
        guard shift != self.shift || relative != self.relative else { return }
        self.shift = shift
        self.relative = relative
        rebuild()
    }

    /// The song's key from its tags or from Analyze, which can arrive after the notes open.
    func follow(song: Song?) {
        let key = Self.key(of: song)
        guard key != self.key else { return }
        self.key = key
        rebuild()
    }

    private static func key(of song: Song?) -> DetectedKey? {
        song?.key.flatMap(MusicKey.init).map { DetectedKey(pitchClass: $0.tonic, minor: $0.minor) }
    }

    /// The key that plays, in the mode that the player face names it.
    var shownKey: DetectedKey? {
        key.map { relative ? $0.transposed(by: shift).relative : $0.transposed(by: shift) }
    }

    var bpm: Double { grid?.bpm ?? taggedBPM ?? 120 }

    /// Reads the song's beats and chords, or takes them from the store.
    func loadGrid(file: URL?, mock: Bool) async {
        guard grid == nil else { return }
        if let songID, let stored = NotesGridStore.shared.grid(for: songID) {
            return apply(stored)
        }
        let recording = mock ? MockCoverShelf.recording : nil
        if mock, recording == nil {
            return apply(MockNotesScore.grid(for: sheet.stem, duration: duration, bpm: taggedBPM ?? 96))
        }
        guard let file = recording ?? file, FileManager.default.fileExists(atPath: file.path) else {
            chordsState = .notCopied
            return
        }
        chordsState = .finding
        let duration = duration
        let started = Date()
        let read = await Task.detached(priority: .userInitiated) { NotesGridStore.read(file, duration: duration) }.value
        guard !Task.isCancelled else { return }
        log.notice("notes: \(read?.beats.count ?? 0) beats and \(read?.chords.count ?? 0) chords in \(String(format: "%.1f", Date().timeIntervalSince(started)), privacy: .public) s")
        guard let read else {
            chordsState = .none
            return
        }
        if let songID { NotesGridStore.shared.store(read, for: songID) }
        apply(read)
    }

    private func apply(_ grid: SongGrid) {
        self.grid = grid
        chordsState = grid.chords.isEmpty ? .none : .ready
        rebuild()
    }

    /// The chords as the Chords view names them: fitted to the song's key, and moved by the key change and down by the
    /// capo, as the Mac's chords over the lyrics are.
    var chords: [ChordMark] { grid?.fitted(to: key) ?? [] }
    var chordMove: Int { shift - (hasTab ? capo : 0) }

    private func rebuild() {
        let program = sheet.stem.program
        let moved = sheet.notes.map {
            TranscribedNote(start: $0.start, end: $0.start + $0.duration, pitch: $0.pitch + shift, program: program, drum: false)
        }
        fullScore = Score(notes: moved, stem: sheet.stem, beats: grid?.beats ?? [], bpm: bpm, key: shownKey, duration: duration,
                          capo: hasTab ? capo : 0)
        score = moved.isEmpty ? fullScore : fullScore.collapsingRests()
        byBar = score.notesByBar
        version += 1
    }

    // MARK: Files

    /// "Paper Lanterns Guitar.musicxml": the song and the instrument, as the Mac's Save As names them.
    func fileName(_ ext: String) -> String {
        let clean = title.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        return "\(clean) \(sheet.stem.name).\(ext)"
    }

    /// Writes the notes in a format to a file in a folder of their own in the temporary folder, for the share sheet.
    func write(_ format: NotesExport) throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Notes", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(fileName(format.fileExtension))
        try? FileManager.default.removeItem(at: url)
        switch format {
        case .musicXML: try fullScore.musicXML(title: title).write(to: url, atomically: true, encoding: .utf8)
        case .midi: try fullScore.midi.write(to: url)
        case .textTab: try fullScore.textTab.write(to: url, atomically: true, encoding: .utf8)
        case .pdf:
            // The view on the page, or for Chords and the scrolling roll, the view that the Mac prints for the instrument.
            let drawn = view.drawn.flatMap { $0 == .roll ? nil : $0 } ?? (hasTab ? .tab : .sheet)
            try NotesPDF.write(fullScore.collapsingRests(), title: title, artist: artist, view: drawn, to: url)
        }
        return url
    }
}

/// The formats of Save As: the Mac's, and PDF, which the Mac's `muskey --notes` writes.
enum NotesExport: String, CaseIterable, Identifiable {
    case musicXML, midi, textTab, pdf

    var id: String { rawValue }

    var name: String {
        switch self {
        case .musicXML: NotesFormat.musicXML.name
        case .midi: NotesFormat.midi.name
        case .textTab: NotesFormat.textTab.name
        case .pdf: "PDF"
        }
    }

    var fileExtension: String {
        switch self {
        case .musicXML: NotesFormat.musicXML.fileExtension
        case .midi: NotesFormat.midi.fileExtension
        case .textTab: NotesFormat.textTab.fileExtension
        case .pdf: "pdf"
        }
    }

    static func offered(tab: Bool) -> [NotesExport] { tab ? allCases : allCases.filter { $0 != .textTab } }
}

/// The capo of each song's notes, kept between launches.
enum NotesCapoStore {
    private static let key = "notesCapo"
    static let highest = 11

    static func capo(for songID: String) -> Int {
        (UserDefaults.standard.dictionary(forKey: key)?[songID] as? Int) ?? 0
    }

    static func set(_ capo: Int, for songID: String) {
        var saved = UserDefaults.standard.dictionary(forKey: key) ?? [:]
        saved[songID] = capo == 0 ? nil : capo
        UserDefaults.standard.set(saved, forKey: key)
    }
}

/// The beats and chords of the songs whose notes were shown, kept in Caches so that the notes of the same song open with
/// them at once.
@MainActor
final class NotesGridStore {
    static let shared = NotesGridStore()

    private struct Stored: Codable {
        var beats: [Double]
        var bpm: Double
        /// Time, root and 1 for minor, for each chord.
        var chords: [[Double]]
    }

    private var grids: [String: SongGrid] = [:]
    private let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("NotesGrids", isDirectory: true)

    private func file(for songID: String) -> URL {
        // A song's id is its path, which can hold any character, so the file is named by a hash of it.
        var hash: UInt64 = 0xCBF2_9CE4_8422_2325
        for byte in songID.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100_0000_01B3
        }
        return folder.appendingPathComponent(String(hash, radix: 16) + ".json")
    }

    func grid(for songID: String) -> SongGrid? {
        if let grid = grids[songID] { return grid }
        guard let data = try? Data(contentsOf: file(for: songID)), let stored = try? JSONDecoder().decode(Stored.self, from: data) else { return nil }
        let chords = stored.chords.compactMap { $0.count == 3 ? ChordMark(time: $0[0], root: Int($0[1]), minor: $0[2] != 0) : nil }
        let grid = SongGrid(beats: stored.beats, bpm: stored.bpm, chords: chords)
        grids[songID] = grid
        return grid
    }

    func store(_ grid: SongGrid, for songID: String) {
        grids[songID] = grid
        let stored = Stored(beats: grid.beats, bpm: grid.bpm, chords: grid.chords.map { [$0.time, Double($0.root), $0.minor ? 1 : 0] })
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? JSONEncoder().encode(stored).write(to: file(for: songID))
    }

    /// The beats and chords of a song file, the way the Mac reads them for its chords over the lyrics: the whole file
    /// mixed to mono at 44.1 kHz.
    nonisolated static func read(_ url: URL, duration: Double) -> SongGrid? {
        guard let (samples, rate) = EssentiaAnalyzer.mono(url, seconds: max(60, duration + 1)) else { return nil }
        let audio = rate == engineRate ? samples : EssentiaAnalyzer.resample(samples, from: rate, to: engineRate)
        guard audio.count > Int(engineRate * 10) else { return nil }
        let length = Double(audio.count) / engineRate
        return EssentiaAnalyzer.lock.withLock { SongGrid.analyse(audio, duration: length) }
    }
}
