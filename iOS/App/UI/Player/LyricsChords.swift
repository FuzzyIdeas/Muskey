import os
import SwiftUI

private let log = Logger(subsystem: "com.lowtechguys.Muskey", category: "Lyrics")

/// The chords over the lyrics of the song that plays, found in its file as the Mac finds them, and kept with the notes
/// screen's beats and chords (`NotesGridStore`), so each song is read once. They are read only while the lyrics show.
/// The Chords pill under the lyrics shows or hides them for every song, and the capo is the one that the notes screen
/// keeps for the song.
@MainActor @Observable
final class LyricsChords {
    private static let shownKey = "lyricsChords"

    private(set) var songID: String?
    private(set) var grid: SongGrid?
    /// The chords show over the lyrics. Hidden chords are still read, so that the pill shows them again at once.
    var shown = UserDefaults.standard.object(forKey: LyricsChords.shownKey) as? Bool ?? true {
        didSet { UserDefaults.standard.set(shown, forKey: Self.shownKey) }
    }

    /// The capo of the song, which moves the chords down by as many semitones.
    var capo = 0 {
        didSet {
            guard capo != oldValue, let songID else { return }
            NotesCapoStore.set(capo, for: songID)
        }
    }

    @ObservationIgnored private var task: Task<Void, Never>?

    /// The chords of `song` with the mode that its key gives each root, whether they show or not. Empty until they are
    /// read, and for another song than the one followed.
    func fitted(for song: Song?) -> [ChordMark] {
        guard let song, song.id == songID, let grid else { return [] }
        let key = song.key.flatMap(MusicKey.init).map { DetectedKey(pitchClass: $0.tonic, minor: $0.minor) }
        return grid.fitted(to: key)
    }

    /// Reads the chords of the song whose lyrics show, from the store or from its file. A song that plays from a Mac
    /// before its copy arrived has no file yet, and gets its chords once the lyrics show again with the copy.
    func follow(_ song: Song?, file: URL?, duration: Double) {
        if song?.id == songID, grid != nil || task != nil { return }
        task?.cancel()
        task = nil
        songID = song?.id
        grid = nil
        guard let song else { return }
        capo = NotesCapoStore.capo(for: song.id)
        if let stored = NotesGridStore.shared.grid(for: song.id) {
            grid = stored
            return
        }
        let recording = PlayerTestHooks.active ? MockCoverShelf.recording : nil
        if PlayerTestHooks.active, recording == nil {
            grid = MockNotesScore.grid(for: .guitar, duration: max(60, duration), bpm: song.bpm ?? 96)
            return
        }
        guard let file = recording ?? file, FileManager.default.fileExists(atPath: file.path) else { return }
        let id = song.id
        task = Task { [weak self] in
            let read = await Task.detached(priority: .utility) { NotesGridStore.read(file, duration: duration) }.value
            guard let self, !Task.isCancelled, songID == id else { return }
            task = nil
            guard let read else { return }
            log.notice("lyrics: \(read.chords.count) chords over \(read.beats.count) beats")
            NotesGridStore.shared.store(read, for: id)
            grid = read
        }
    }

    /// The capo that the notes screen may have changed while the lyrics were away.
    func refreshCapo() {
        guard let songID else { return }
        let stored = NotesCapoStore.capo(for: songID)
        if stored != capo { capo = stored }
    }
}

/// The Chords pill and the capo, under the lyrics between the timing and the source, as on the Mac. The capo stays in
/// its place, dimmed, while the chords are hidden.
struct LyricsChordsGroup: View {
    let chords: LyricsChords
    let ui: PlayerUI

    var body: some View {
        HStack(spacing: 4) {
            Button {
                guard !ui.lyricsJustDragged else { return }
                Haptics.tap()
                withAnimation(.smooth(duration: 0.25)) { chords.shown.toggle() }
            } label: {
                Text("Chords")
                    .font(Theme.font(12, .bold))
                    .foregroundStyle(chords.shown ? Theme.ink : Theme.muted)
                    .padding(.horizontal, 9)
                    .frame(height: 22)
                    .background {
                        if chords.shown { Capsule().fill(Theme.ink.opacity(0.16)).background(.ultraThinMaterial, in: .capsule) }
                    }
                    .overlay(Capsule().strokeBorder(Theme.ink.opacity(chords.shown ? 0 : 0.22), lineWidth: 1))
                    .frame(height: 30)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Chords")
            .accessibilityValue(chords.shown ? "On" : "Off")
            .accessibilityIdentifier("lyricsChords")
            CapoStepper(capo: chords.capo, identifier: "lyricsCapo") { capo in
                guard !ui.lyricsJustDragged else { return }
                chords.capo = capo
            }
            .font(Theme.font(12, .bold))
            .disabled(!chords.shown)
            .opacity(chords.shown ? 1 : 0.4)
        }
        .fixedSize()
    }
}

/// The line between two groups of the row under the lyrics.
struct LyricsRowSeparator: View {
    var body: some View {
        Capsule()
            .fill(Theme.ink.opacity(0.16))
            .frame(width: 1, height: 14)
    }
}
