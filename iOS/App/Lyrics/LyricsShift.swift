import Foundation

/// How far the lines of a song's lyrics are moved, in seconds: later above 0 and earlier below it. Each device keeps
/// the shift of every song that it was set on, and the iPhone and the TV that it drives give each other theirs.
enum LyricsShift {
    /// How far one press moves the lines.
    static let step = 0.25
    static let limit = 30.0
    private static let storeKey = "lyricsShifts"

    /// Names the times that a shift belongs to. The same song can get lyrics with other times later, from another
    /// source or timed by ear, and the shift of the old times would be wrong for them.
    static func mark(of lines: [LyricLine], shift: Double = 0) -> String {
        guard let first = lines.first, let last = lines.last else { return "" }
        return "\(lines.count)/\(Int((first.time - shift).rounded()))/\(Int((last.time - shift).rounded()))"
    }

    /// The shift kept for a song's lyrics, 0 after it was reset, and nil when none was ever set.
    static func kept(for song: String, mark: String, in defaults: UserDefaults = .standard) -> Double? {
        guard let entry = defaults.dictionary(forKey: storeKey)?[song] as? [String: Any], entry["mark"] as? String == mark else { return nil }
        return entry["shift"] as? Double
    }

    static func keep(_ shift: Double, for song: String, mark: String, in defaults: UserDefaults = .standard) {
        var all = defaults.dictionary(forKey: storeKey) ?? [:]
        all[song] = ["mark": mark, "shift": shift]
        defaults.set(all, forKey: storeKey)
    }

    static func clamped(_ shift: Double) -> Double {
        max(-limit, min(limit, (shift / step).rounded() * step))
    }

    static func moved(_ lines: [LyricLine], by seconds: Double) -> [LyricLine] {
        guard seconds != 0 else { return lines }
        return lines.map { line in
            var line = line
            line.time += seconds
            return line
        }
    }

    /// "+0.25 s", "−1.5 s" or "0 s".
    static func label(_ shift: Double) -> String {
        guard shift != 0 else { return "0 s" }
        var digits = String(format: "%.2f", abs(shift))
        while digits.hasSuffix("0") { digits.removeLast() }
        if digits.hasSuffix(".") { digits.removeLast() }
        return (shift < 0 ? "−" : "+") + digits + " s"
    }
}
