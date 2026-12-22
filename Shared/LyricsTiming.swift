import Foundation

// Compiled into the Mac app, the `muskey` tool, the iPhone and iPad app and the Apple TV app.

/// How far the lines of a song's lyrics are moved, as the song's file keeps it in its tags (`TagEdit.Tags.lyricsTiming`),
/// so that every device that has the file or lists the Mac's songs shows the lines moved the same way.
///
/// The newest change wins wherever two are known, such as the one in the file and the one that a device kept while its
/// Mac was away.
struct LyricsTiming: Codable, Equatable, Sendable {
    /// Seconds: later above 0 and earlier below it. 0 after a reset, which wins over an older shift like any change.
    var shift: Double
    /// Names the times that the shift belongs to (`mark(of:)`).
    var mark: String
    /// When it was set, in seconds since 1970.
    var at: Double

    init(shift: Double, mark: String, at: Double = Date().timeIntervalSince1970) {
        self.shift = shift
        self.mark = mark
        self.at = at.rounded()
    }

    /// Reads the tag: the shift, the mark and the time, with spaces between them.
    init?(text: String?) {
        guard let parts = text?.split(separator: " "), parts.count == 3, let shift = Double(parts[0]), let at = Double(parts[2]),
              shift.isFinite, abs(shift) <= 600, at.isFinite
        else { return nil }
        self.init(shift: shift, mark: String(parts[1]), at: at)
    }

    var text: String { String(format: "%.2f %@ %.0f", shift, mark, at) }

    /// Names the times of lyrics: how many lines are sung, and when the first and the last one start. The same song can
    /// get lyrics with other times from another source, and a shift of these would be wrong for them.
    static func mark(of lines: [(time: Double, text: String)], shift: Double = 0) -> String {
        let sung = lines.filter { !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }
        guard let first = sung.first, let last = sung.last else { return "" }
        return "\(sung.count)/\(Int((first.time - shift).rounded()))/\(Int((last.time - shift).rounded()))"
    }

    /// The shift belongs to lyrics with this mark. Times that round to neighbouring seconds are the same ones.
    func fits(_ other: String) -> Bool {
        let mine = mark.split(separator: "/").compactMap { Int($0) }, theirs = other.split(separator: "/").compactMap { Int($0) }
        guard mine.count == 3, theirs.count == 3 else { return false }
        return mine[0] == theirs[0] && abs(mine[1] - theirs[1]) <= 1 && abs(mine[2] - theirs[2]) <= 1
    }

    /// The newer of the two that belong to lyrics with this mark.
    static func newest(_ a: LyricsTiming?, _ b: LyricsTiming?, mark: String) -> LyricsTiming? {
        [a, b].compactMap { $0 }.filter { $0.fits(mark) }.max { $0.at < $1.at }
    }
}
