import Foundation

/// The recording screen's numbers and dates. Times take a decimal point and dates are written in English, whatever
/// the iPhone's region, as everywhere in Muskey.
enum RecordingText {
    /// "0:04.2": minutes, seconds and tenths.
    static func tenths(_ t: TimeInterval) -> String {
        let clock = clock(t)
        return clock.main + clock.tenths
    }

    /// The clock in two parts, "1:47" and ".3", since the tenths are drawn smaller.
    static func clock(_ t: TimeInterval) -> (main: String, tenths: String) {
        let tenths = max(0, Int((t * 10).rounded(.down)))
        return ("\(tenths / 600):" + String(format: "%02d", tenths / 10 % 60), ".\(tenths % 10)")
    }

    /// A name as it is typed, with its first letter in capitals: the app turns off the keyboard's own capitals
    /// (`QuietTextInput`). Only the first letter typed into an empty field, or a single letter that replaced the whole
    /// name, is raised, so that the caret stays at the end and a lowercase first letter typed later stays.
    static func capitalized(_ typed: String, after old: String) -> String {
        guard old.isEmpty || typed.count == 1, let first = typed.first, first.isLowercase else { return typed }
        return first.uppercased() + typed.dropFirst()
    }

    /// "A minor" for the key name "Am".
    static func key(_ key: String?) -> String? {
        key.flatMap(MusicKey.init)?.longName
    }

    /// "92 BPM".
    static func bpm(_ bpm: Double?) -> String? {
        guard let bpm, bpm > 0 else { return nil }
        return "\(Int(bpm.rounded())) BPM"
    }

    /// "A minor · 92 BPM · 1:42", leaving out what wasn't heard.
    static func details(_ recording: StudioRecording) -> String {
        [key(recording.key), bpm(recording.bpm), timeText(recording.duration)].compactMap { $0 }.joined(separator: " · ")
    }

    /// "6 parts · 3 markers", "1 part", leaving out the markers when there are none.
    static func parts(_ recording: StudioRecording) -> String {
        var text = "\(recording.parts) \(recording.parts == 1 ? "part" : "parts")"
        if recording.markers > 0 { text += " · \(recording.markers) \(recording.markers == 1 ? "marker" : "markers")" }
        return text
    }

    /// "4 · 7:49" or "31 · 11h 9m": how many recordings, and their length together.
    static func count(_ recordings: [StudioRecording]) -> String {
        "\(spacedCount(recordings.count)) · " + ListLength.short(recordings.reduce(0) { $0 + max(0, $1.duration) })
    }

    private static let weekday: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "EEE"
        return formatter
    }()

    private static let monthDay: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "MMM d"
        return formatter
    }()

    /// Today, the day of the week within the last six days ("Sun"), or the date ("Dec 2").
    static func date(_ date: Date, now: Date = Date()) -> String {
        let calendar = Calendar.current
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 0
        if days <= 0 { return "Today" }
        if days < 7 { return weekday.string(from: date) }
        return monthDay.string(from: date)
    }

    /// "+3 dB", "0 dB", "−4 dB", with a real minus sign.
    static func decibels(_ gain: Float) -> String {
        let db = Int(gain.rounded())
        return (db > 0 ? "+\(db)" : db < 0 ? "−\(-db)" : "0") + " dB"
    }

    /// "−6 cents".
    static func cents(_ cents: Double) -> String {
        let c = Int(cents.rounded())
        return (c > 0 ? "+\(c)" : c < 0 ? "−\(-c)" : "0") + " cents"
    }

    /// "80%".
    static func percent(_ value: Float) -> String {
        "\(Int((value * 100).rounded()))%"
    }
}
