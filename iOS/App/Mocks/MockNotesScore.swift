import Foundation

/// Made-up notes of each instrument for the mock song (E major at 96 BPM), with its beats and chords, so the notes
/// screen shows tab, sheet music, chords and the piano roll without a transcription. The song goes round I–vi–IV–V,
/// rests for four bars in its middle, and changes chord within a bar here and there.
enum MockNotesScore {
    /// The first beat, in seconds.
    static let firstBeat = 0.3
    /// Bars without notes, which the page shows as one bar of rest.
    static let silent = 12 ..< 16

    /// The chords of each bar: E, C♯m, A, B, as roots and modes, with a second chord on beat 3 in every fourth bar.
    private static let progression: [(root: Int, minor: Bool)] = [(4, false), (1, true), (9, false), (11, false)]

    private static func bars(duration: Double, bpm: Double) -> Int {
        max(8, min(64, Int((duration - firstBeat) / (60 / bpm * 4))))
    }

    static func notes(for stem: Stem, duration: Double, bpm: Double) -> [Note] {
        if let real = MockCoverShelf.notes(of: stem, in: nil) { return real }
        let beat = 60 / bpm
        var notes: [Note] = []
        func add(_ pitch: Int, bar: Int, at place: Double, length: Double) {
            let start = firstBeat + (Double(bar * 4) + place) * beat
            notes.append(Note(pitch: pitch, start: start, duration: length * beat * 0.92, velocity: 0.8))
        }
        for bar in 0 ..< bars(duration: duration, bpm: bpm) where !silent.contains(bar) {
            let chord = progression[bar % progression.count]
            switch stem {
            case .guitar:
                // Open and barre shapes of E, C♯m, A and B, low string first.
                let shapes: [Int: [Int]] = [4: [40, 47, 52, 56, 59, 64], 1: [49, 56, 61, 64, 68], 9: [45, 52, 57, 61, 64], 11: [47, 54, 59, 63, 66]]
                let shape = shapes[chord.root] ?? [40, 47, 52]
                if bar % 2 == 0 {
                    // Picked eighths: the root, then the higher strings.
                    for (index, string) in [0, 2, 3, 4, 3, 5, 3, 4].enumerated() {
                        add(shape[min(string, shape.count - 1)], bar: bar, at: Double(index) * 0.5, length: 0.5)
                    }
                } else {
                    // Strummed on each beat, with a pair of eighths at the end.
                    for place in [0.0, 1, 2] { shape.forEach { add($0, bar: bar, at: place, length: 1) } }
                    shape.suffix(3).forEach { add($0, bar: bar, at: 3, length: 0.5) }
                    shape.suffix(3).forEach { add($0, bar: bar, at: 3.5, length: 0.5) }
                }
            case .bass:
                let root = 28 + (chord.root - 4 + 12) % 12
                for (index, step) in [0, 0, 7, 12].enumerated() { add(root + step, bar: bar, at: Double(index), length: 1) }
            case .piano:
                let root = 48 + chord.root
                add(root - 12, bar: bar, at: 0, length: 2)
                add(root - 12 + 7, bar: bar, at: 2, length: 2)
                let triad = [0, chord.minor ? 3 : 4, 7].map { root + 12 + $0 }
                for place in [0.0, 1, 2, 3] { triad.forEach { add($0, bar: bar, at: place, length: 1) } }
            default:
                // A tune on the notes of the scale of E major.
                let scale = [64, 66, 68, 69, 71, 73, 75, 76]
                for (index, step) in [0, 2, 4, 2, 5, 4, 2, 1].enumerated() where index % 3 != 2 || bar % 2 == 0 {
                    add(scale[(step + bar) % scale.count], bar: bar, at: Double(index) * 0.5, length: index == 7 ? 0.5 : 0.5)
                }
            }
        }
        return notes
    }

    /// The beats from the first beat to the end of the song, and one chord a bar, with a second chord in every fourth
    /// bar, so the Chords view has a change in the middle of a bar.
    static func grid(for stem: Stem, duration: Double, bpm: Double) -> SongGrid {
        let beat = 60 / bpm
        let count = Int((duration - firstBeat) / beat)
        let beats = (0 ..< max(8, count)).map { firstBeat + Double($0) * beat }
        var chords: [ChordMark] = []
        for bar in 0 ..< bars(duration: duration, bpm: bpm) {
            let chord = progression[bar % progression.count]
            chords.append(ChordMark(time: firstBeat + Double(bar * 4) * beat, root: chord.root, minor: chord.minor))
            if bar % 4 == 3 {
                // E over the last two beats of the bar of B.
                chords.append(ChordMark(time: firstBeat + (Double(bar * 4) + 2) * beat, root: 4, minor: false))
            }
        }
        return SongGrid(beats: beats, bpm: bpm, chords: chords)
    }
}
