import AVFoundation
@testable import Muskey
import XCTest

/// The notes screen's model: the files of Save As, the key change and the capo, the views offered and remembered, a
/// transcription of a loop, and the guitar shapes of the chord diagrams.
@MainActor
final class NotesBookTests: XCTestCase {
    private func book(_ stem: Stem, loop: ClosedRange<Double>? = nil, notes: [Note]? = nil) -> NotesBook {
        let notes = notes ?? MockNotesScore.notes(for: stem, duration: 60, bpm: 96)
        return NotesBook(sheet: NotesSheet(stem: stem, notes: notes), song: nil, duration: 60, loop: loop)
    }

    func testSaveAsWritesEachFormat() throws {
        let guitar = book(.guitar)
        let xml = try String(contentsOf: guitar.write(.musicXML), encoding: .utf8)
        XCTAssertTrue(xml.contains("<score-partwise"))
        let midi = try Data(contentsOf: guitar.write(.midi))
        XCTAssertEqual(String(decoding: midi.prefix(4), as: UTF8.self), "MThd")
        let tab = try String(contentsOf: guitar.write(.textTab), encoding: .utf8)
        XCTAssertTrue(tab.contains("e |"), "the high E string is written e")
        let pdf = try Data(contentsOf: book(.piano).write(.pdf))
        XCTAssertEqual(String(decoding: pdf.prefix(4), as: UTF8.self), "%PDF")
        XCTAssertEqual(try guitar.write(.midi).lastPathComponent, "Guitar Guitar.mid", "named after the song and the instrument")
    }

    func testTextTabIsOfferedOnlyWithTab() {
        XCTAssertEqual(NotesExport.offered(tab: true), [.musicXML, .midi, .textTab, .pdf])
        XCTAssertEqual(NotesExport.offered(tab: false), [.musicXML, .midi, .pdf])
    }

    func testKeyChangeMovesTheNotes() {
        let piano = book(.piano)
        let before = piano.fullScore.notes.map(\.pitch)
        piano.follow(shift: 2, relative: false)
        XCTAssertEqual(piano.fullScore.notes.map(\.pitch), before.map { $0 + 2 })
        XCTAssertEqual(piano.shift, 2)
    }

    func testCapoMovesTheChordsAndTheTabOnly() {
        let guitar = book(.guitar)
        guitar.follow(shift: 3, relative: false)
        guitar.capo = 2
        XCTAssertEqual(guitar.chordMove, 1)
        XCTAssertEqual(guitar.fullScore.capo, 2)
        let piano = book(.piano)
        piano.capo = 2
        XCTAssertEqual(piano.chordMove, 0, "a capo is for guitar and bass")
        XCTAssertEqual(piano.fullScore.capo, 0)
    }

    func testRestsCollapseOnThePageButNotInTheFiles() {
        let bass = book(.bass)
        XCTAssertLessThan(bass.score.bars.count, bass.fullScore.bars.count, "the silent bars show as one bar of rest")
    }

    func testTranscribedLoopIsFoundFromTheNotes() {
        let notes = [Note(pitch: 60, start: 10.2, duration: 0.5, velocity: 0.8), Note(pitch: 62, start: 11, duration: 0.5, velocity: 0.8)]
        XCTAssertEqual(book(.piano, loop: 10 ... 12, notes: notes).transcribed, 10 ... 12)
        XCTAssertNil(book(.piano, loop: 10.5 ... 12, notes: notes).transcribed, "a note starts before the loop")
        XCTAssertNil(book(.piano, notes: notes).transcribed)
    }

    func testViewsOfferedAndRemembered() {
        XCTAssertEqual(NotesScreenView.offered(for: .piano), [.sheet, .chords, .roll])
        XCTAssertEqual(NotesScreenView.offered(for: .bass), [.tab, .sheet, .chords, .roll])
        NotesScreenView.remember(.chords, for: .winds)
        XCTAssertEqual(NotesScreenView.remembered(for: .winds), .chords)
        // A view that the instrument doesn't offer falls back to the one that the Mac opens with.
        NotesScreenView.remember(.tab, for: .winds)
        XCTAssertEqual(NotesScreenView.remembered(for: .winds), .sheet)
    }

    /// The beats and chords that the Chords view and the bars come from, read with Essentia from a made-up song: 24
    /// seconds at 120 BPM, a kick on each beat, and C, A minor, F and G for two bars each.
    func testBeatsAndChordsAreReadFromASongFile() throws {
        let rate = 44100.0, seconds = 24.0, beat = 0.5
        let count = Int(rate * seconds)
        var samples = [Float](repeating: 0, count: count)
        let chords: [[Double]] = [[48, 60, 64, 67], [45, 57, 60, 64], [41, 57, 60, 65], [43, 55, 59, 62]]
        for i in 0 ..< count {
            let t = Double(i) / rate
            let chord = chords[Int(t / (beat * 8)) % chords.count]
            var value = 0.0
            for pitch in chord {
                let frequency = 440 * pow(2, (pitch - 69) / 12)
                value += sin(2 * .pi * frequency * t) * 0.12 + sin(4 * .pi * frequency * t) * 0.04
            }
            let sinceBeat = t.truncatingRemainder(dividingBy: beat)
            value += sin(2 * .pi * 55 * sinceBeat) * exp(-sinceBeat * 30) * 0.6
            samples[i] = Float(value)
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("notes-grid-test.wav")
        try? FileManager.default.removeItem(at: url)
        let format = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)))
        buffer.frameLength = AVAudioFrameCount(count)
        samples.withUnsafeBufferPointer { buffer.floatChannelData![0].update(from: $0.baseAddress!, count: count) }
        do {
            let file = try AVAudioFile(forWriting: url, settings: format.settings)
            try file.write(from: buffer)
        }

        let grid = try XCTUnwrap(NotesGridStore.read(url, duration: seconds), "Essentia read the file")
        print("notes grid: \(grid.beats.count) beats at \(grid.bpm) BPM, \(grid.chords.count) chords: \(grid.chords.map { $0.name(moved: 0) })")
        XCTAssertGreaterThan(grid.beats.count, 20)
        XCTAssertFalse(grid.chords.isEmpty, "chords were found")
        XCTAssertTrue(grid.chords.contains { $0.root == 0 && !$0.minor }, "C is among them")
    }

    func testChordShapesPlayTheChordsNotes() {
        let tuning = [40, 45, 50, 55, 59, 64]
        for root in 0 ..< 12 {
            for minor in [false, true] {
                let chord = ChordName(root: root, minor: minor)
                let shape = ChordShape.of(chord)
                XCTAssertEqual(shape.frets.count, 6, chord.short)
                let allowed = Set([0, minor ? 3 : 4, 7].map { (root + $0) % 12 })
                let played = zip(tuning, shape.frets).filter { $0.1 >= 0 }.map { ($0.0 + $0.1) % 12 }
                XCTAssertTrue(played.allSatisfy(allowed.contains), "\(chord.short) plays only its notes")
                XCTAssertEqual(Set(played), allowed, "\(chord.short) plays all three of its notes")
                if let barre = shape.barre { XCTAssertTrue(shape.frets.contains(barre), chord.short) }
                XCTAssertTrue(shape.frets.filter { $0 > 0 }.allSatisfy { $0 - shape.base < 5 }, "\(chord.short) fits in five frets")
            }
        }
    }
}
