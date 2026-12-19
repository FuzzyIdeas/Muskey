import Foundation

/// The length of a list of songs, such as an album, a playlist or the Queue, the way people read it: minutes and
/// seconds under an hour, then hours and minutes, then days and hours. A long playlist at `668:46` takes a sum to
/// understand, and `11 hours 9 minutes` doesn't. The same on the Mac and on the iPhone.
enum ListLength {
    /// `42:10`, `1 hour 5 minutes`, `11 hours 9 minutes` or `2 days 3 hours`.
    static func text(_ seconds: Double) -> String {
        seconds < 3600 ? clock(seconds) : words(minutes: minutes(seconds))
    }

    /// `42:10`, `1h 5m` or `2d 3h`, for a place with less width.
    static func short(_ seconds: Double) -> String {
        seconds < 3600 ? clock(seconds) : abbreviated(minutes: minutes(seconds))
    }

    /// `47 minutes`, `1 hour 5 minutes` or `2 days 3 hours`, in whole minutes even under an hour.
    static func words(minutes: Int) -> String {
        let (days, hours, rest) = parts(minutes)
        if days > 0 { return [count(days, "day"), hours > 0 ? count(hours, "hour") : nil].compactMap { $0 }.joined(separator: " ") }
        if hours > 0 { return [count(hours, "hour"), rest > 0 ? count(rest, "minute") : nil].compactMap { $0 }.joined(separator: " ") }
        return count(rest, "minute")
    }

    /// `47m`, `1h 5m` or `2d 3h`.
    static func abbreviated(minutes: Int) -> String {
        let (days, hours, rest) = parts(minutes)
        if days > 0 { return hours > 0 ? "\(days)d \(hours)h" : "\(days)d" }
        if hours > 0 { return rest > 0 ? "\(hours)h \(rest)m" : "\(hours)h" }
        return "\(rest)m"
    }

    /// Whole minutes, rounded.
    static func minutes(_ seconds: Double) -> Int { Int((max(0, seconds) / 60).rounded()) }

    /// `42:10`.
    static func clock(_ seconds: Double) -> String {
        let s = max(0, Int(seconds.rounded(.down)))
        return "\(s / 60):" + String(format: "%02d", s % 60)
    }

    /// Days, hours and minutes. From a day up, the minutes are rounded into the hours, which can carry into the days.
    private static func parts(_ minutes: Int) -> (days: Int, hours: Int, minutes: Int) {
        let minutes = max(0, minutes)
        guard minutes >= 24 * 60 else { return (0, minutes / 60, minutes % 60) }
        let hours = Int((Double(minutes) / 60).rounded())
        return (hours / 24, hours % 24, 0)
    }

    private static func count(_ n: Int, _ unit: String) -> String { n == 1 ? "1 \(unit)" : "\(n) \(unit)s" }

    /// The forms of a few lengths, for `--selftest`.
    static func selfTest(report: (Bool, String) -> Void) {
        let cases: [(Double, String, String)] = [
            (0, "0:00", "0:00"),
            (2530, "42:10", "42:10"),
            (3599, "59:59", "59:59"),
            (3600, "1 hour", "1h"),
            (3900, "1 hour 5 minutes", "1h 5m"),
            (668 * 60 + 46, "11 hours 9 minutes", "11h 9m"),
            (7200 + 59, "2 hours 1 minute", "2h 1m"),
            (24 * 3600, "1 day", "1d"),
            (27 * 3600 + 20 * 60, "1 day 3 hours", "1d 3h"),
            (47 * 3600 + 50 * 60, "2 days", "2d"),
        ]
        for (seconds, long, brief) in cases {
            report(text(seconds) == long, "list length \(seconds) s reads \(text(seconds)), expected \(long)")
            report(short(seconds) == brief, "short list length \(seconds) s reads \(short(seconds)), expected \(brief)")
        }
        report(words(minutes: 47) == "47 minutes", "47 minutes in words")
        report(words(minutes: 1) == "1 minute", "1 minute in words")
        report(abbreviated(minutes: 47) == "47m", "47 minutes abbreviated")
    }
}
