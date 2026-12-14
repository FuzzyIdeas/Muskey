import Foundation

/// The key of a song: its tonic as a pitch class from C, and its mode. The Mac and the iPhone app name keys, spell notes
/// and move chords with it.
struct DetectedKey: Equatable {
    /// Each key spelled the way it is usually written, indexed by pitch class from C.
    private static let majorNames = ["C", "D♭", "D", "E♭", "E", "F", "F♯", "G", "A♭", "A", "B♭", "B"]
    private static let minorNames = ["C", "C♯", "D", "E♭", "E", "F", "F♯", "G", "G♯", "A", "B♭", "B"]

    let pitchClass: Int
    let minor: Bool

    init?(_ result: EKResult) {
        guard (0 ..< 12).contains(result.pitchClass) else { return nil }
        pitchClass = Int(result.pitchClass)
        minor = result.minor != 0
    }

    init(pitchClass: Int, minor: Bool) {
        self.pitchClass = pitchClass
        self.minor = minor
    }

    /// Semitones that move this key onto `target`, the shorter way, from six down to five up. A pitch change keeps
    /// the mode, so a target in the other mode is reached through its relative, which has the same notes: from
    /// A major, C minor is E♭ major. A key mistaken for its relative gives the same shift.
    func shift(to target: DetectedKey) -> Int {
        let goal = target.minor == minor ? target : target.relative
        return ((goal.pitchClass - pitchClass + 6) % 12 + 12) % 12 - 6
    }

    var tonic: String { minor ? Self.minorNames[pitchClass] : Self.majorNames[pitchClass] }

    /// The pitch class whose name in this mode is `letter`, plain or with the sharp or flat that the key strip
    /// shows: in C♯ minor, E with an accidental is E♭ and D has none.
    static func pitchClass(letter: Character, accidental: Bool, minor: Bool) -> Int? {
        (minor ? minorNames : majorNames).firstIndex { $0.first == letter && ($0.count == 2) == accidental }
    }
    /// A sharp or flat key, which a letter picks with Shift held.
    var accidental: Bool { (minor ? Self.minorNames : Self.majorNames)[pitchClass].count == 2 }
    var name: String { "\(tonic) \(minor ? "minor" : "major")" }
    /// The name written short, as in the menu bar and the pills under the key: `Cm`, `F♯`, `E♭m`.
    var short: String { tonic + (minor ? "m" : "") }

    /// Same notes, other mode: a minor third up from minor, down from major.
    var relative: DetectedKey { DetectedKey(pitchClass: (pitchClass + (minor ? 3 : 9)) % 12, minor: !minor) }

    /// The key's code on the Camelot wheel that DJs mix by: `8A` is A minor, `8B` is C major, and neighbouring
    /// numbers are a fifth apart.
    var camelot: String {
        let major = minor ? (pitchClass + 3) % 12 : pitchClass
        return "\((major * 7 % 12 + 7) % 12 + 1)\(minor ? "A" : "B")"
    }

    func transposed(by semitones: Int) -> DetectedKey {
        DetectedKey(pitchClass: ((pitchClass + semitones) % 12 + 12) % 12, minor: minor)
    }

    /// A key written like `Cm`, `F#` or `Eb`, for the `--keep` test flag.
    init?(name: String) {
        guard let letter = name.first, letter != " ", let natural = "C D EF G A B".firstIndex(of: letter) else { return nil }
        var pitchClass = "C D EF G A B".distance(from: "C D EF G A B".startIndex, to: natural)
        var rest = name.dropFirst()
        if let accidental = rest.first, "#♯b♭".contains(accidental) {
            pitchClass += "#♯".contains(accidental) ? 1 : -1
            rest = rest.dropFirst()
        }
        guard rest.isEmpty || rest == "m" else { return nil }
        self.init(pitchClass: (pitchClass + 12) % 12, minor: rest == "m")
    }

    /// Stands in for a detected key in the `--pick` and `--shift` test flags.
    static let sample = DetectedKey(pitchClass: 4, minor: true)
}
