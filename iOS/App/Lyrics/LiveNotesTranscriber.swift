import Foundation
import os

private let log = Logger(subsystem: "com.lowtechguys.Muskey", category: "Notes")

/// Transcribes notes with Dettato in Core ML, as the Mac's notes window does (Dettato.swift, with its GRUs on
/// Accelerate). One instrument is heard from the song's stems; without an instrument, the whole song is. Drums have no
/// notes. With a range, Dettato hears two more seconds on each side of it, so the notes at its edges are found as they
/// are in the whole song.
struct LiveNotesTranscriber: NotesTranscriber {
    /// The seconds on each side of a range that Dettato hears with it (the Mac's `NotesPipeline.regionContext`).
    static let context = 2.0

    func transcribe(_ audio: URL, stem: Stem?, range: ClosedRange<TimeInterval>?, progress: @Sendable @escaping (Double) -> Void) async throws -> [Note] {
        guard Dettato.installed else { throw NotesError.modelMissing }
        if stem == .drums { return [] }
        let started = Date()
        let work = Task.detached(priority: .userInitiated) { () throws -> (notes: [TranscribedNote], length: TimeInterval, offset: Double) in
            let samples: [Float]
            let heard: ClosedRange<TimeInterval>?
            if let stem {
                let stems: URL
                if let range {
                    guard let found = Self.stems(for: audio, around: range) else { throw NotesError.notSeparated }
                    stems = found.stems
                    heard = found.heard
                } else {
                    guard let found = StemsLookup.file(for: audio) else { throw NotesError.notSeparated }
                    stems = found
                    heard = nil
                }
                samples = try Dettato.resample(StemsFile(url: stems).mono(stem, range: heard), from: StemsFile.rate)
            } else {
                heard = range.map(Self.withContext)
                samples = try SongAudio.mono(audio, rate: Dettato.rate, range: heard)
            }
            try Task.checkCancellation()
            let notes = try Dettato.transcribe(samples, program: stem?.program ?? 0, progress: progress)
            return (notes, Double(samples.count) / Dettato.rate, heard?.lowerBound ?? 0)
        }
        // A stopped Transcribe stops Dettato after the window that runs, which checks for it.
        let (found, length, offset) = try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
        let notes = Self.notes(found, offset: offset, in: range)
        let seconds = Date().timeIntervalSince(started)
        // The planner weighs this speed against a Mac's.
        PhoneWorkSpeed.record(.notes, audio: length, seconds: seconds)
        log.notice("notes: \(notes.count) of the \(stem?.name ?? "song", privacy: .public) in \(String(format: "%.1f", seconds), privacy: .public) s")
        return notes
    }

    /// `range` with `context` seconds on each side.
    static func withContext(_ range: ClosedRange<TimeInterval>) -> ClosedRange<TimeInterval> {
        max(0, range.lowerBound - context) ... range.upperBound + context
    }

    /// The stems that a loop is heard from, with the part of the song that Dettato hears: the loop, and the seconds of
    /// context on each side that are separated too. A loop whose own stems are there is transcribed at once, without
    /// waiting for the separation of the seconds around it.
    static func stems(for audio: URL, around range: ClosedRange<TimeInterval>) -> (stems: URL, heard: ClosedRange<TimeInterval>)? {
        let before = max(0, range.lowerBound - context), after = range.upperBound + context
        for heard in [before ... after, before ... range.upperBound, range.lowerBound ... after, range] {
            if let stems = StemsLookup.file(for: audio, covering: heard) { return (stems, heard) }
        }
        return nil
    }

    /// Notes moved to the song's time. With a range, the notes that start in it, with their ends cut at its end; a
    /// note that starts a moment before the range stays, since a loop set by hand can start just after the attack of its
    /// first note.
    static func notes(_ found: [TranscribedNote], offset: Double, in range: ClosedRange<TimeInterval>?) -> [Note] {
        found.compactMap { note -> Note? in
            // Dettato's onsets are refined between frames, which can put the first note a few milliseconds before 0.
            let start = max(0, note.start + offset)
            var end = note.end + offset
            if let range {
                guard start >= range.lowerBound - 0.05, start < range.upperBound else { return nil }
                end = min(end, range.upperBound)
            }
            // Dettato hears no velocity.
            return Note(pitch: note.pitch, start: start, duration: max(0, end - start), velocity: 1)
        }
    }
}
