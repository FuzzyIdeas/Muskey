import Foundation

/// The shifts of lyrics that this device keeps (`LyricsTiming`), by song, until the song's file has them in its tags,
/// and for songs whose file can't keep one.
enum LyricsShift {
    /// How far one press moves the lines.
    static let step = 0.25
    static let limit = 60.0
    private static let storeKey = "lyricsTimings"

    static func mark(of lines: [LyricLine], shift: Double = 0) -> String {
        LyricsTiming.mark(of: lines.map { ($0.time, $0.text) }, shift: shift)
    }

    /// The timing kept for a song, 0 after it was reset, and nil when none was ever set.
    static func kept(for song: String, in defaults: UserDefaults = .standard) -> LyricsTiming? {
        LyricsTiming(text: entry(song, defaults)?["timing"] as? String)
    }

    /// Keeps a timing. `pending` says that the song's file doesn't have it yet.
    static func keep(_ timing: LyricsTiming, for song: String, pending: Bool, in defaults: UserDefaults = .standard) {
        var all = defaults.dictionary(forKey: storeKey) ?? [:]
        all[song] = ["timing": timing.text, "pending": pending] as [String: Any]
        defaults.set(all, forKey: storeKey)
    }

    /// The timing that still has to be written into the song's file, as after its Mac was away.
    static func pending(for song: String, in defaults: UserDefaults = .standard) -> LyricsTiming? {
        entry(song, defaults)?["pending"] as? Bool == true ? kept(for: song, in: defaults) : nil
    }

    /// The song's file has this timing. One that was set since is still pending.
    static func written(_ timing: LyricsTiming, for song: String, in defaults: UserDefaults = .standard) {
        if kept(for: song, in: defaults) == timing { keep(timing, for: song, pending: false, in: defaults) }
    }

    /// An edit of the song's tags gave it another key.
    static func rekey(from old: String, to new: String, in defaults: UserDefaults = .standard) {
        var all = defaults.dictionary(forKey: storeKey) ?? [:]
        guard old != new, let entry = all.removeValue(forKey: old) else { return }
        all[new] = entry
        defaults.set(all, forKey: storeKey)
    }

    private static func entry(_ song: String, _ defaults: UserDefaults) -> [String: Any]? {
        defaults.dictionary(forKey: storeKey)?[song] as? [String: Any]
    }

    /// A line held until it is sung sets the timing to a twentieth of a second, finer than a press.
    static func clamped(_ shift: Double) -> Double {
        max(-limit, min(limit, (shift * 20).rounded() / 20))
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
