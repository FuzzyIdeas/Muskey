import AVFoundation
import Foundation

/// What Analyze finds in a song, kept in its file's tags so that a tagged song never has to be analysed again, on the
/// Mac, on the iPhone or in another app: the key (TKEY in an MP3, the `initialkey` freeform atom in an M4A, the names
/// that DJ apps use), the tempo (TBPM, `tmpo`) and ReplayGain 2.0's track gain and peak, from which the loudness is
/// worked out again. How the song sounds (`SongSound`) goes in a tag of Muskey's. Analyze only fills the fields that a file lacks, so values that another app wrote stay.
enum AnalysisTags {
    struct Values: Equatable, Sendable {
        /// As tags write a key: `F#m`, `Bb`.
        var key: String?
        var bpm: Double?
        /// Integrated loudness in LUFS.
        var loudness: Double?
        /// Sample peak, 1 at full scale.
        var peak: Double?
        var sound: SongSound?

        var isEmpty: Bool { key == nil && bpm == nil && loudness == nil && sound == nil }
    }

    // MARK: Reading

    /// The values in the metadata of a file: M4A atoms, ID3 frames or Vorbis comments.
    static func read(_ items: [AVMetadataItem]) async -> Values {
        var values = Values()
        var gain: Double?
        for item in items {
            guard let id = item.identifier?.rawValue else { continue }
            let lower = id.lowercased()
            if id == "itlk/" + TagEdit.soundKey {
                values.sound = SongSound(text: try? await item.load(.stringValue)) ?? values.sound
                continue
            }
            switch lower {
            case "id3/tkey", "itlk/" + TagEdit.initialKeyKey.lowercased(), "vorb/initialkey", "vorb/key":
                if values.key == nil, let text = try? await item.load(.stringValue), let key = parseKey(text) { values.key = keyText(key) }
            case "itsk/tmpo", "id3/tbpm", "vorb/bpm", "vorb/tempo":
                if values.bpm == nil, let beats = await TagEdit.beats(item) { values.bpm = Double(beats) }
            case "itlk/" + TagEdit.trackGainKey.lowercased(), "vorb/" + TagEdit.trackGainName:
                if let text = try? await item.load(.stringValue) { gain = ReplayGain.parseGain(text) ?? gain }
            case "itlk/" + TagEdit.trackPeakKey.lowercased(), "vorb/" + TagEdit.trackPeakName:
                if let text = try? await item.load(.stringValue) { values.peak = ReplayGain.parsePeak(text) ?? values.peak }
            case "id3/txxx":
                let written = await TagEdit.userTextName(item)
                let name = written?.lowercased()
                guard let text = try? await item.load(.stringValue) else { continue }
                if written == TagEdit.soundKey { values.sound = SongSound(text: text) ?? values.sound }
                if name == TagEdit.trackGainName { gain = ReplayGain.parseGain(text) ?? gain }
                if name == TagEdit.trackPeakName { values.peak = ReplayGain.parsePeak(text) ?? values.peak }
            default: break
            }
        }
        values.loudness = gain.map { ReplayGain.reference - $0 }
        return values
    }

    // MARK: Keys

    /// A key in the notation of tags: `F#m`, `Bb`. Sharps for the minor keys that chord charts write with a sharp.
    static func keyText(_ key: (tonic: Int, minor: Bool)) -> String {
        let major = ["C", "Db", "D", "Eb", "E", "F", "F#", "G", "Ab", "A", "Bb", "B"]
        let minor = ["C", "C#", "D", "Eb", "E", "F", "F#", "G", "G#", "A", "Bb", "B"]
        let tonic = ((key.tonic % 12) + 12) % 12
        return key.minor ? minor[tonic] + "m" : major[tonic]
    }

    /// A key as Muskey and other apps write it: `F#m`, `Bbm`, `B♭`, `A minor`, `Amin`, `Cmaj`, a Camelot code like
    /// `8A`, or an Open Key code like `1d`.
    static func parseKey(_ text: String) -> (tonic: Int, minor: Bool)? {
        let s = text.trimmingCharacters(in: .whitespaces)
        guard let first = s.first else { return nil }
        if first.isNumber {
            let digits = s.prefix { $0.isNumber }
            guard let number = Int(digits), (1 ... 12).contains(number), let letter = s.dropFirst(digits.count).first?.uppercased() else { return nil }
            switch letter {
            // Camelot: 8B is C major, 8A its relative A minor, and the numbers go round by fifths.
            case "A", "B":
                let major = ((number - 8 + 12) % 12) * 7 % 12
                return letter == "B" ? (major, false) : ((major + 9) % 12, true)
            // Open Key: 1d is C major, 1m A minor.
            case "D", "M":
                let major = (number - 1) * 7 % 12
                return letter == "D" ? (major, false) : ((major + 9) % 12, true)
            default: return nil
            }
        }
        guard let natural = ["C": 0, "D": 2, "E": 4, "F": 5, "G": 7, "A": 9, "B": 11][first.uppercased()] else { return nil }
        var rest = s.dropFirst()
        var tonic = natural
        if let accidental = rest.first, "#♯b♭".contains(accidental) {
            tonic += "#♯".contains(accidental) ? 1 : -1
            rest = rest.dropFirst()
        }
        let mode = rest.trimmingCharacters(in: .whitespaces).lowercased()
        let minor: Bool
        if mode.isEmpty || mode.hasPrefix("maj") || mode == "dur" {
            minor = false
        } else if mode.hasPrefix("m") || mode == "moll" {
            minor = true
        } else {
            return nil
        }
        return ((tonic + 12) % 12, minor)
    }

    // MARK: Writing

    /// The change that adds the values that `tags` lack, or nil when the file has them all.
    static func change(_ values: Values, over tags: TagEdit.Tags) -> TagEdit.Change? {
        var change = TagEdit.Change()
        if tags.key == nil, let key = values.key.flatMap(parseKey) { change.key = keyText(key) }
        if tags.bpm == nil, let bpm = values.bpm, bpm > 0 { change.bpm = Int(bpm.rounded()) }
        if tags.trackGain == nil, let loudness = values.loudness, loudness.isFinite {
            change.trackGain = ReplayGain.gainText(ReplayGain.gain(forLoudness: loudness))
            if tags.trackPeak == nil, let peak = values.peak, peak > 0 { change.trackPeak = ReplayGain.peakText(peak) }
        }
        // Measures of an older version are replaced, and so are ones without the instruments.
        if let sound = values.sound {
            let written = SongSound(text: tags.sound)
            if written == nil || written?.stems == nil && sound.stems != nil { change.sound = sound.text }
        }
        return change.isEmpty ? nil : change
    }

    /// Writes the values that the file at `url` lacks into its tags, in place, without an undo step. False when
    /// nothing was written: a format that isn't written, a file that has them all, or a write that failed.
    static func write(_ values: Values, to url: URL) async -> Bool {
        guard TagEdit.writable.contains(url.pathExtension.lowercased()), !values.isEmpty,
              let tags = try? await TagEdit.read(url), tags.editable, let change = change(values, over: tags)
        else { return false }
        let result = await TagEdit.apply([TagEdit.Edit(url: url, change: change)], move: false, undoable: false)
        return result.failed.isEmpty && !result.done.isEmpty
    }

    /// Checks the key notations, for `--selftest`.
    static func selfTest() -> Bool {
        let cases: [(String, Int, Bool)] = [("F#m", 6, true), ("Bbm", 10, true), ("B♭", 10, false), ("A minor", 9, true), ("Amin", 9, true),
                                            ("Cmaj", 0, false), ("E", 4, false), ("8A", 9, true), ("8B", 0, false), ("1B", 11, false),
                                            ("12A", 1, true), ("1d", 0, false), ("1m", 9, true), ("2d", 7, false)]
        for (text, tonic, minor) in cases {
            guard let key = parseKey(text), key.tonic == tonic, key.minor == minor else { return false }
        }
        return parseKey("o") == nil && parseKey("") == nil && keyText((6, true)) == "F#m" && keyText((10, false)) == "Bb"
            && keyText((8, true)) == "G#m"
    }
}
